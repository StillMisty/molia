#ifndef RUNNER_AUDIO_SESSION_VOLUME_H_
#define RUNNER_AUDIO_SESSION_VOLUME_H_

#include <windows.h>

#include <audioclient.h>
#include <audiopolicy.h>
#include <mmdeviceapi.h>
#include <propsys.h>

#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <deque>
#include <functional>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

// Windows 本进程应用音频会话（WASAPI ISimpleAudioVolume）音量 / 静音同步
// （ADR-0051）。
//
// 用户音量 / 静音的唯一用户层是系统音量合成器里的应用会话：应用滑杆 /
// 快捷键 / 静音写 ISimpleAudioVolume，混音器拖动 / 静音经 IAudioSessionEvents
// 回传；播放器内部增益只承载淡变包络 × duck。未挂接到会话时只记住目标值，
// 等新会话（mpv 起播 / 换设备 / 重建 player）出现时重放。
//
// 线程模型：窗口线程是 STA（main.cpp 的 CoInitializeEx），不能承载需要 MTA
// 的 WASAPI 通知注册，因此对象内部维护一条常驻 COM MTA 工作线程。设备枚举、
// IAudioSessionManager2 创建 / 注册、会话枚举与匹配、ISimpleAudioVolume 读写、
// 通知注册 / 注销全部在这条 worker 线程执行；窗口线程只处理窗口消息与 Flutter
// 通道。COM 回调线程只把事件登记到加锁队列并 PostMessage；窗口线程收到消息
// 后把工作投递给 worker，再把 worker 产出的通知在窗口线程回调 Flutter。
// Stop 先置 stopping / 清空窗口句柄，再交给 worker 注销接口，最后等待活跃
// COM 回调归零才允许析构。
class AudioSessionVolume : public IMMNotificationClient,
                          public IAudioSessionNotification,
                          public IAudioSessionEvents {
 public:
  // 私有窗口消息：COM 回调 / worker 唤醒窗口线程（见 FlutterWindow::MessageHandler）。
  static constexpr UINT kSessionMessage = WM_APP + 0x56;  // 'V'

  AudioSessionVolume();
  // COM 接口没有虚析构；对象由 FlutterWindow 的 unique_ptr 持有，生命周期
  // 不交给 COM。
  ~AudioSessionVolume();

  AudioSessionVolume(const AudioSessionVolume&) = delete;
  AudioSessionVolume& operator=(const AudioSessionVolume&) = delete;

  // 启动常驻 COM MTA worker、注册设备通知并尝试挂接当前会话。失败返回 false
  // （静默降级）。必须在窗口线程、窗口与 Flutter 通道已存在后调用。
  bool Start(HWND window,
             std::function<void(bool attached)> on_attachment_changed,
             std::function<void(double volume, bool muted)> on_volume_changed);

  // 置停止标志、在 worker 上注销通知并释放 COM 接口，等待活跃回调归零。
  // 幂等；必须在引擎 / COM 反初始化与对象析构之前调用。
  void Stop();

  bool attached() const;
  double target_volume() const;
  bool target_muted() const;

  // 当前状态快照（窗口线程）：已挂接时 volume / muted 优先返回
  // ISimpleAudioVolume 的最近真实读数；未挂接时返回保存的目标值。
  void GetState(bool* attached, double* volume, bool* muted) const;

  // Dart → native（窗口线程）：更新目标并交给 worker 写入当前会话；未挂接时
  // 只记住目标。目标无效或已停止时返回 false。
  bool SetVolume(double volume);
  bool SetMuted(bool muted);

  // 窗口线程处理 PostMessage 的待办事件。
  void HandlePlatformMessage();

  // IUnknown
  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void** object) override;
  ULONG STDMETHODCALLTYPE AddRef() override;
  ULONG STDMETHODCALLTYPE Release() override;

  // IMMNotificationClient（默认输出设备变化 / 设备增删）。
  HRESULT STDMETHODCALLTYPE OnDeviceStateChanged(LPCWSTR device_id,
                                                 DWORD new_state) override;
  HRESULT STDMETHODCALLTYPE OnDeviceAdded(LPCWSTR device_id) override;
  HRESULT STDMETHODCALLTYPE OnDeviceRemoved(LPCWSTR device_id) override;
  HRESULT STDMETHODCALLTYPE OnDefaultDeviceChanged(
      EDataFlow flow, ERole role, LPCWSTR default_device_id) override;
  HRESULT STDMETHODCALLTYPE OnPropertyValueChanged(LPCWSTR device_id,
                                                   const PROPERTYKEY key) override;

  // IAudioSessionNotification（新会话出现，如 mpv 起播 / 重建 player）。
  HRESULT STDMETHODCALLTYPE OnSessionCreated(
      IAudioSessionControl* new_session) override;

  // IAudioSessionEvents（外部混音器改动音量 / 静音 / 会话状态）。
  HRESULT STDMETHODCALLTYPE OnDisplayNameChanged(LPCWSTR new_display_name,
                                                 LPCGUID event_context) override;
  HRESULT STDMETHODCALLTYPE OnIconPathChanged(LPCWSTR new_icon_path,
                                              LPCGUID event_context) override;
  HRESULT STDMETHODCALLTYPE OnSimpleVolumeChanged(float new_volume,
                                                  BOOL new_mute,
                                                  LPCGUID event_context) override;
  HRESULT STDMETHODCALLTYPE OnChannelVolumeChanged(
      DWORD channel_count, float new_channel_volumes[],
      DWORD changed_channel, LPCGUID event_context) override;
  HRESULT STDMETHODCALLTYPE OnGroupingParamChanged(
      LPCGUID new_grouping_param, LPCGUID event_context) override;
  HRESULT STDMETHODCALLTYPE OnStateChanged(AudioSessionState new_state) override;
  HRESULT STDMETHODCALLTYPE OnSessionDisconnected(
      AudioSessionDisconnectReason disconnect_reason) override;

 private:
  struct KnownSession {
    IAudioSessionControl* control = nullptr;
    uint64_t sequence = 0;
  };

  enum class DartEventKind { kAttachment, kVolume };

  struct DartEvent {
    DartEventKind kind = DartEventKind::kAttachment;
    bool attached = false;
    double volume = 1.0;
    bool muted = false;
  };

  // worker 线程主循环 / 任务队列。
  void WorkerMain();
  void EnqueueWorkerTask(std::function<void()> task);
  void InitOnWorker();
  void ShutdownOnWorker();
  bool IsStopping() const;

  // 以下全部只在 worker 线程调用（COM 接口也只在 worker 线程创建 / 释放）。
  IMMDevice* DefaultRenderDeviceOnWorker() const;
  void ReleaseAttachedSessionOnWorker();
  void ReleaseSessionManagerOnWorker();
  void ReleaseKnownSessionsOnWorker();
  void PruneKnownSessionsOnWorker();
  bool IsOwnProcessSessionOnWorker(IAudioSessionControl* control) const;
  bool ConsiderSessionOnWorker(IAudioSessionControl* control,
                               bool take_ownership);
  void ProcessPendingOnWorker();
  void RefreshSessionOnWorker();
  void ApplyVolumeOnWorker();
  void ApplyMuteOnWorker();
  void ApplyOrAdoptTargetOnAttachOnWorker();
  bool ReadActualOnWorker(double* volume, bool* muted) const;
  void HandleExternalChangeOnWorker();

  // 窗口线程回调（由窗口消息驱动）。
  void QueueAttachmentEvent(bool attached);
  void QueueVolumeEvent(double volume, bool muted);
  void PostPlatformMessage();
  void PostPlatformMessageLocked();

  std::atomic<ULONG> ref_count_{1};

  // 窗口线程独占：Flutter 回调。
  std::function<void(bool)> on_attachment_changed_;
  std::function<void(double, bool)> on_volume_changed_;
  bool started_ = false;

  // COM 回调生命周期门闩。所有 COM 回调入口在锁内检查 stopping_、登记
  // pending 标志 / 会话队列，并在同一把锁内 PostMessage 到仍然有效的窗口；
  // Stop 在锁内置 stopping_ 并清空 window_，因此迟到的回调不会投递消息。
  mutable std::mutex callback_mutex_;
  std::condition_variable callback_cv_;
  HWND window_ = nullptr;
  bool stopping_ = true;
  int active_callbacks_ = 0;
  bool platform_message_pending_ = false;
  bool pending_refresh_ = false;
  bool pending_volume_ = false;
  bool pending_mute_ = false;
  // OnSessionCreated 的 AddRef 接口队列（见文档：回调返回后接口失效，必须
  // 由消费者持有引用并在 worker 线程 QueryInterface / 判定 PID / 挂接）。
  std::vector<IAudioSessionControl*> pending_sessions_;

  // worker 任务队列。
  std::thread worker_;
  std::mutex task_mutex_;
  std::condition_variable task_cv_;
  std::deque<std::function<void()>> tasks_;
  bool worker_quit_ = false;

  std::mutex init_mutex_;
  std::condition_variable init_cv_;
  bool init_done_ = false;
  bool init_success_ = false;

  std::mutex shutdown_mutex_;
  std::condition_variable shutdown_cv_;
  bool shutdown_done_ = false;

  // 仅 worker 线程访问的 COM / 会话状态。
  IMMDeviceEnumerator* enumerator_ = nullptr;
  IAudioSessionManager2* session_manager_ = nullptr;
  IAudioSessionControl* session_control_ = nullptr;
  ISimpleAudioVolume* simple_volume_ = nullptr;
  std::wstring manager_device_id_;
  std::vector<KnownSession> known_sessions_;
  uint64_t next_session_sequence_ = 0;

  // 跨窗口 / worker 共享的状态快照。
  mutable std::mutex state_mutex_;
  bool attached_ = false;
  double target_volume_ = 1.0;
  bool target_muted_ = false;
  bool volume_target_authoritative_ = false;
  bool muted_target_authoritative_ = false;
  double actual_volume_ = 1.0;
  bool actual_muted_ = false;

  // worker → 窗口线程的 Flutter 通知队列。
  mutable std::mutex dart_event_mutex_;
  std::vector<DartEvent> dart_events_;
};

#endif  // RUNNER_AUDIO_SESSION_VOLUME_H_

#ifndef RUNNER_AUDIO_SESSION_VOLUME_H_
#define RUNNER_AUDIO_SESSION_VOLUME_H_

#include <windows.h>

#include <audiopolicy.h>
#include <mmdeviceapi.h>
#include <propsys.h>

#include <atomic>
#include <functional>
#include <mutex>
#include <string>

// Windows 本进程应用音频会话（WASAPI ISimpleAudioVolume）音量 / 静音同步
// （ADR-0051）。
//
// 用户音量 / 静音的唯一用户层是系统音量合成器里的应用会话：应用滑杆 /
// 快捷键 / 静音写 ISimpleAudioVolume，混音器拖动 / 静音经 IAudioSessionEvents
// 回传；播放器内部增益只承载淡变包络 × duck。未挂接到会话时只记住目标值，
// 等新会话（mpv 起播 / 换设备 / 重建 player）出现时重放。
//
// 线程模型：IMMNotificationClient / IAudioSessionNotification /
// IAudioSessionEvents 回调可能来自任意 COM 线程，只登记待处理标志并
// PostMessage；设备枚举、会话匹配、读写 COM 与 Flutter 通道调用全部在窗口
// 线程（HandlePlatformMessage）。
class AudioSessionVolume : public IMMNotificationClient,
                          public IAudioSessionNotification,
                          public IAudioSessionEvents {
 public:
  // 私有窗口消息：COM 回调唤醒平台线程（见 FlutterWindow::MessageHandler）。
  static constexpr UINT kSessionMessage = WM_APP + 0x56;  // 'V'

  AudioSessionVolume();
  // COM 接口没有虚析构；对象由 FlutterWindow 的 unique_ptr 持有，生命周期
  // 不交给 COM。
  ~AudioSessionVolume();

  AudioSessionVolume(const AudioSessionVolume&) = delete;
  AudioSessionVolume& operator=(const AudioSessionVolume&) = delete;

  // 创建设备枚举器、注册设备 / 会话通知并尝试挂接当前会话。失败返回 false
  // （静默降级）。必须在窗口线程、窗口与 Flutter 通道已存在后调用。
  bool Start(HWND window,
             std::function<void(bool attached)> on_attachment_changed,
             std::function<void(double volume, bool muted)> on_volume_changed);

  // 注销通知并释放 COM 接口。幂等；必须在引擎 / COM 反初始化之前调用。
  void Stop();

  bool attached() const { return attached_; }
  double target_volume() const { return target_volume_; }
  bool target_muted() const { return target_muted_; }

  // Dart → native（窗口线程）：更新目标并写入当前会话；未挂接时只记住目标。
  void SetVolume(double volume);
  void SetMuted(bool muted);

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
      DWORD channel_count, const float new_channel_volumes[],
      DWORD changed_channel, LPCGUID event_context) override;
  HRESULT STDMETHODCALLTYPE OnGroupingParamChanged(
      LPCGUID new_grouping_param, LPCGUID event_context) override;
  HRESULT STDMETHODCALLTYPE OnStateChanged(AudioSessionState new_state) override;
  HRESULT STDMETHODCALLTYPE OnSessionDisconnected(
      AudioSessionDisconnectReason disconnect_reason) override;

 private:
  // 解析默认 render 端点（eMultimedia 优先、回退 eConsole，与
  // AudioOutputWatcher / mpv 一致）。
  IMMDevice* DefaultRenderDevice() const;
  void ReleaseSession();
  void ReleaseSessionManager();
  void RefreshSession();
  void ApplyTargetToSession();
  void HandleExternalChange();
  void NotifyAttachment(bool attached);
  void PostPlatformMessage();

  std::atomic<ULONG> ref_count_{1};

  // Start / Stop 在窗口线程写，COM 回调线程在 PostPlatformMessage 里读：
  // 必须原子，避免 Stop 之后回调把消息投给已销毁的窗口句柄。
  std::atomic<HWND> window_{nullptr};

  // 只在窗口线程读取 / 调用（COM 回调从不直接碰这些成员）。
  std::function<void(bool)> on_attachment_changed_;
  std::function<void(double, bool)> on_volume_changed_;
  IMMDeviceEnumerator* enumerator_ = nullptr;
  IAudioSessionManager2* session_manager_ = nullptr;
  IAudioSessionControl* session_control_ = nullptr;
  ISimpleAudioVolume* simple_volume_ = nullptr;
  std::wstring manager_device_id_;
  bool started_ = false;
  bool attached_ = false;
  double target_volume_ = 1.0;
  bool target_muted_ = false;

  // COM 回调线程写入、窗口线程取走。
  mutable std::mutex pending_mutex_;
  bool pending_refresh_ = false;
  bool pending_volume_ = false;
  bool pending_mute_ = false;
  bool platform_message_pending_ = false;
};

#endif  // RUNNER_AUDIO_SESSION_VOLUME_H_

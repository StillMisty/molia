#include "audio_session_volume.h"

#include <algorithm>
#include <cmath>
#include <utility>

#ifndef AUDCLNT_S_NO_SINGLE_PROCESS
// 某些 SDK / MinGW 头文件未暴露这个成功码；值来自 audioclient.h。
#define AUDCLNT_S_NO_SINGLE_PROCESS _HRESULT_TYPEDEF_(0x0889000DL)
#endif

namespace {

constexpr double kVolumeComparisonEpsilon = 1e-4;

double ClampVolume(double volume) {
  if (!std::isfinite(volume)) return 1.0;
  if (volume < 0.0) return 0.0;
  if (volume > 1.0) return 1.0;
  return volume;
}

std::wstring DeviceId(IMMDevice* device) {
  if (device == nullptr) return std::wstring();
  LPWSTR id = nullptr;
  std::wstring value;
  if (SUCCEEDED(device->GetId(&id)) && id != nullptr) {
    value = id;
    ::CoTaskMemFree(id);
  }
  return value;
}

// COM 身份比较：同一对象的不同接口 QueryInterface(IUnknown) 指针相等。
bool SameComObject(IUnknown* a, IUnknown* b) {
  if (a == nullptr || b == nullptr) return false;
  if (a == b) return true;
  IUnknown* unknown_a = nullptr;
  IUnknown* unknown_b = nullptr;
  bool same = false;
  if (SUCCEEDED(a->QueryInterface(IID_IUnknown,
                                  reinterpret_cast<void**>(&unknown_a))) &&
      unknown_a != nullptr) {
    if (SUCCEEDED(b->QueryInterface(IID_IUnknown,
                                    reinterpret_cast<void**>(&unknown_b))) &&
        unknown_b != nullptr) {
      same = unknown_a == unknown_b;
      unknown_b->Release();
    }
    unknown_a->Release();
  }
  return same;
}

}  // namespace

AudioSessionVolume::AudioSessionVolume() = default;

AudioSessionVolume::~AudioSessionVolume() { Stop(); }

bool AudioSessionVolume::Start(
    HWND window, std::function<void(bool attached)> on_attachment_changed,
    std::function<void(double volume, bool muted)> on_volume_changed) {
  if (started_) return true;
  if (window == nullptr || !on_attachment_changed || !on_volume_changed) {
    return false;
  }

  on_attachment_changed_ = std::move(on_attachment_changed);
  on_volume_changed_ = std::move(on_volume_changed);

  {
    std::lock_guard<std::mutex> lock(callback_mutex_);
    stopping_ = false;
    window_ = window;
    active_callbacks_ = 0;
    platform_message_pending_ = false;
    pending_refresh_ = false;
    pending_volume_ = false;
    pending_mute_ = false;
    // 上一次 Start 失败 / Stop 后不应残留；若残留也在这里释放。
    for (IAudioSessionControl* control : pending_sessions_) {
      if (control != nullptr) control->Release();
    }
    pending_sessions_.clear();
  }
  {
    std::lock_guard<std::mutex> lock(state_mutex_);
    attached_ = false;
    target_volume_ = 1.0;
    target_muted_ = false;
    volume_target_authoritative_ = false;
    muted_target_authoritative_ = false;
    actual_volume_ = 1.0;
    actual_muted_ = false;
  }
  {
    std::lock_guard<std::mutex> lock(dart_event_mutex_);
    dart_events_.clear();
  }
  {
    std::lock_guard<std::mutex> lock(task_mutex_);
    tasks_.clear();
    worker_quit_ = false;
  }
  {
    std::lock_guard<std::mutex> lock(init_mutex_);
    init_done_ = false;
    init_success_ = false;
  }
  {
    std::lock_guard<std::mutex> lock(shutdown_mutex_);
    shutdown_done_ = false;
  }

  worker_ = std::thread(&AudioSessionVolume::WorkerMain, this);
  bool init_ok = false;
  {
    std::unique_lock<std::mutex> lock(init_mutex_);
    init_cv_.wait(lock, [this] { return init_done_; });
    init_ok = init_success_;
  }
  if (!init_ok) {
    {
      std::lock_guard<std::mutex> lock(task_mutex_);
      worker_quit_ = true;
    }
    task_cv_.notify_all();
    if (worker_.joinable()) worker_.join();
    {
      std::lock_guard<std::mutex> lock(callback_mutex_);
      stopping_ = true;
      window_ = nullptr;
    }
    on_attachment_changed_ = nullptr;
    on_volume_changed_ = nullptr;
    return false;
  }

  started_ = true;
  return true;
}

void AudioSessionVolume::Stop() {
  if (!worker_.joinable() && stopping_) {
    // 从未成功 Start 或已 Stop：仅确保回调槽位清空。
    on_attachment_changed_ = nullptr;
    on_volume_changed_ = nullptr;
    return;
  }

  // 先置 stopping / 清空窗口句柄：之后的 COM 回调不会再登记 pending 或
  // PostMessage 到可能已经销毁的窗口。
  {
    std::lock_guard<std::mutex> lock(callback_mutex_);
    stopping_ = true;
    window_ = nullptr;
    platform_message_pending_ = false;
    pending_refresh_ = false;
    pending_volume_ = false;
    pending_mute_ = false;
  }

  if (worker_.joinable()) {
    {
      std::lock_guard<std::mutex> lock(shutdown_mutex_);
      shutdown_done_ = false;
    }
    {
      std::lock_guard<std::mutex> lock(task_mutex_);
      tasks_.push_back([this]() { ShutdownOnWorker(); });
    }
    task_cv_.notify_one();
    {
      std::unique_lock<std::mutex> lock(shutdown_mutex_);
      shutdown_cv_.wait(lock, [this] { return shutdown_done_; });
    }
    {
      std::lock_guard<std::mutex> lock(task_mutex_);
      worker_quit_ = true;
    }
    task_cv_.notify_all();
    worker_.join();
  }

  // 等活跃 COM 回调归零后再允许对象析构。
  {
    std::unique_lock<std::mutex> lock(callback_mutex_);
    callback_cv_.wait(lock, [this] { return active_callbacks_ == 0; });
  }

  started_ = false;
  {
    std::lock_guard<std::mutex> lock(state_mutex_);
    attached_ = false;
    actual_volume_ = target_volume_;
    actual_muted_ = target_muted_;
  }
  {
    std::lock_guard<std::mutex> lock(dart_event_mutex_);
    dart_events_.clear();
  }
  on_attachment_changed_ = nullptr;
  on_volume_changed_ = nullptr;
}

bool AudioSessionVolume::attached() const {
  std::lock_guard<std::mutex> lock(state_mutex_);
  return attached_;
}

double AudioSessionVolume::target_volume() const {
  std::lock_guard<std::mutex> lock(state_mutex_);
  return target_volume_;
}

bool AudioSessionVolume::target_muted() const {
  std::lock_guard<std::mutex> lock(state_mutex_);
  return target_muted_;
}

void AudioSessionVolume::GetState(bool* attached, double* volume,
                                  bool* muted) const {
  std::lock_guard<std::mutex> lock(state_mutex_);
  if (attached != nullptr) *attached = attached_;
  if (volume != nullptr) {
    // 已挂接优先返回真实 ISimpleAudioVolume 的最近读数；未挂接时返回保存
    // 的目标（等新会话出现时重放）。
    *volume = attached_ ? actual_volume_ : target_volume_;
  }
  if (muted != nullptr) {
    *muted = attached_ ? actual_muted_ : target_muted_;
  }
}

// 返回 true 表示目标已被接受并排队交给 worker（不是同步写会话的结果）：
// 当前未挂接时也要记住目标等新会话重放。worker 真正写入失败时不会伪装成
// 成功，而是把 ISimpleAudioVolume 的真实读数经 volumeChanged 回传 Dart 纠偏。
bool AudioSessionVolume::SetVolume(double volume) {
  if (!std::isfinite(volume)) return false;
  if (!started_) return false;
  const double clamped = ClampVolume(volume);
  {
    std::lock_guard<std::mutex> lock(callback_mutex_);
    if (stopping_) return false;
  }
  {
    std::lock_guard<std::mutex> lock(state_mutex_);
    target_volume_ = clamped;
    // Dart 显式写入即成为权威目标：新会话出现时按它重放，也会覆盖启动时
    // 原生会话里的旧值。
    volume_target_authoritative_ = true;
  }
  EnqueueWorkerTask([this]() { ApplyVolumeOnWorker(); });
  return true;
}

// 同 SetVolume：accepted 只表示目标已记录并排队，写入失败会回传真实值。
bool AudioSessionVolume::SetMuted(bool muted) {
  if (!started_) return false;
  {
    std::lock_guard<std::mutex> lock(callback_mutex_);
    if (stopping_) return false;
  }
  {
    std::lock_guard<std::mutex> lock(state_mutex_);
    target_muted_ = muted;
    muted_target_authoritative_ = true;
  }
  EnqueueWorkerTask([this]() { ApplyMuteOnWorker(); });
  return true;
}

void AudioSessionVolume::WorkerMain() {
  const HRESULT co_result = ::CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  if (FAILED(co_result)) {
    {
      std::lock_guard<std::mutex> lock(init_mutex_);
      init_success_ = false;
      init_done_ = true;
    }
    init_cv_.notify_all();
    return;
  }

  InitOnWorker();
  while (true) {
    std::function<void()> task;
    {
      std::unique_lock<std::mutex> lock(task_mutex_);
      task_cv_.wait(lock, [this] { return worker_quit_ || !tasks_.empty(); });
      if (worker_quit_ && tasks_.empty()) break;
      if (tasks_.empty()) continue;
      task = std::move(tasks_.front());
      tasks_.pop_front();
    }
    task();
  }
  ::CoUninitialize();
}

void AudioSessionVolume::InitOnWorker() {
  bool ok = false;
  HRESULT create_result = ::CoCreateInstance(
      __uuidof(MMDeviceEnumerator), nullptr, CLSCTX_INPROC_SERVER,
      IID_PPV_ARGS(&enumerator_));
  if (SUCCEEDED(create_result) && enumerator_ != nullptr) {
    const HRESULT register_result =
        enumerator_->RegisterEndpointNotificationCallback(this);
    if (SUCCEEDED(register_result)) {
      ok = true;
      RefreshSessionOnWorker();
    } else {
      enumerator_->Release();
      enumerator_ = nullptr;
    }
  } else {
    enumerator_ = nullptr;
  }
  {
    std::lock_guard<std::mutex> lock(init_mutex_);
    init_success_ = ok;
    init_done_ = true;
  }
  init_cv_.notify_all();
}

void AudioSessionVolume::ShutdownOnWorker() {
  ReleaseAttachedSessionOnWorker();
  ReleaseSessionManagerOnWorker();
  ReleaseKnownSessionsOnWorker();
  if (enumerator_ != nullptr) {
    enumerator_->UnregisterEndpointNotificationCallback(this);
    enumerator_->Release();
    enumerator_ = nullptr;
  }
  std::vector<IAudioSessionControl*> pending;
  {
    std::lock_guard<std::mutex> lock(callback_mutex_);
    pending.swap(pending_sessions_);
  }
  for (IAudioSessionControl* control : pending) {
    if (control != nullptr) control->Release();
  }
  {
    std::lock_guard<std::mutex> lock(shutdown_mutex_);
    shutdown_done_ = true;
  }
  shutdown_cv_.notify_all();
}

void AudioSessionVolume::EnqueueWorkerTask(std::function<void()> task) {
  {
    std::lock_guard<std::mutex> lock(task_mutex_);
    if (worker_quit_) return;
    tasks_.push_back(std::move(task));
  }
  task_cv_.notify_one();
}

bool AudioSessionVolume::IsStopping() const {
  std::lock_guard<std::mutex> lock(callback_mutex_);
  return stopping_;
}

IMMDevice* AudioSessionVolume::DefaultRenderDeviceOnWorker() const {
  if (enumerator_ == nullptr) return nullptr;
  // 与 AudioOutputWatcher / mpv（ao_wasapi_changenotify）一致：优先
  // eMultimedia，没有该 role 的默认设备才退回 eConsole。
  const auto query_role = [this](ERole role) -> IMMDevice* {
    IMMDevice* device = nullptr;
    const HRESULT result =
        enumerator_->GetDefaultAudioEndpoint(eRender, role, &device);
    return SUCCEEDED(result) ? device : nullptr;
  };
  IMMDevice* device = query_role(eMultimedia);
  if (device == nullptr) device = query_role(eConsole);
  return device;
}

void AudioSessionVolume::ReleaseAttachedSessionOnWorker() {
  if (session_control_ != nullptr) {
    session_control_->UnregisterAudioSessionNotification(this);
  }
  if (simple_volume_ != nullptr) {
    simple_volume_->Release();
    simple_volume_ = nullptr;
  }
  if (session_control_ != nullptr) {
    session_control_->Release();
    session_control_ = nullptr;
  }
}

void AudioSessionVolume::ReleaseSessionManagerOnWorker() {
  if (session_manager_ != nullptr) {
    session_manager_->UnregisterSessionNotification(this);
    session_manager_->Release();
    session_manager_ = nullptr;
  }
  manager_device_id_.clear();
}

void AudioSessionVolume::ReleaseKnownSessionsOnWorker() {
  for (KnownSession& entry : known_sessions_) {
    if (entry.control != nullptr) entry.control->Release();
  }
  known_sessions_.clear();
}

void AudioSessionVolume::PruneKnownSessionsOnWorker() {
  auto it = known_sessions_.begin();
  while (it != known_sessions_.end()) {
    AudioSessionState state = AudioSessionStateExpired;
    const bool alive = SUCCEEDED(it->control->GetState(&state)) &&
                       state != AudioSessionStateExpired;
    if (!alive) {
      it->control->Release();
      it = known_sessions_.erase(it);
    } else {
      ++it;
    }
  }
}

bool AudioSessionVolume::IsOwnProcessSessionOnWorker(
    IAudioSessionControl* control) const {
  if (control == nullptr) return false;
  IAudioSessionControl2* control2 = nullptr;
  if (FAILED(control->QueryInterface(
          __uuidof(IAudioSessionControl2),
          reinterpret_cast<void**>(&control2))) ||
      control2 == nullptr) {
    return false;
  }
  DWORD process_id = 0;
  const HRESULT pid_result = control2->GetProcessId(&process_id);
  control2->Release();
  // 当前只支持进程内 libmpv：它创建单进程归属的音频会话，GetProcessId 返回
  // S_OK 且 pid 等于当前进程。AUDCLNT_S_NO_SINGLE_PROCESS 表示会话不属于
  // 单个进程（系统声音 / 多进程共享），无法确认是本进程，按不匹配处理；
  // 其它失败同样忽略，避免误调别的会话。
  if (pid_result == S_OK) {
    return process_id == ::GetCurrentProcessId();
  }
  if (pid_result == AUDCLNT_S_NO_SINGLE_PROCESS) {
    return false;
  }
  return false;
}

bool AudioSessionVolume::ConsiderSessionOnWorker(
    IAudioSessionControl* control, bool take_ownership) {
  if (control == nullptr) return false;
  if (!IsOwnProcessSessionOnWorker(control)) {
    if (take_ownership) control->Release();
    return false;
  }
  for (const KnownSession& entry : known_sessions_) {
    if (SameComObject(entry.control, control)) {
      if (take_ownership) control->Release();
      return false;
    }
  }
  if (!take_ownership) control->AddRef();
  ++next_session_sequence_;
  known_sessions_.push_back(KnownSession{control, next_session_sequence_});
  return true;
}

void AudioSessionVolume::ProcessPendingOnWorker() {
  std::vector<IAudioSessionControl*> sessions;
  bool refresh = false;
  bool volume_event = false;
  {
    std::lock_guard<std::mutex> lock(callback_mutex_);
    if (stopping_) return;
    sessions.swap(pending_sessions_);
    refresh = pending_refresh_;
    pending_refresh_ = false;
    volume_event = pending_volume_ || pending_mute_;
    pending_volume_ = false;
    pending_mute_ = false;
  }

  bool added = false;
  for (IAudioSessionControl* control : sessions) {
    if (control == nullptr) continue;
    if (ConsiderSessionOnWorker(control, true)) added = true;
  }
  if (added) {
    // OnSessionCreated 带来的新会话不依赖 GetSessionEnumerator 立即可见：
    // 先进入当前会话列表，本轮回合直接参与匹配 / 挂接。
    refresh = true;
  }

  // 同一轮同时挂起外部音量事件与刷新时，先消费外部改动再刷新：否则刷新
  // 会把旧目标重放到会话，覆盖真实外部改动并把它吞成回声。
  if (volume_event) HandleExternalChangeOnWorker();
  if (refresh) RefreshSessionOnWorker();
}

void AudioSessionVolume::RefreshSessionOnWorker() {
  if (IsStopping()) return;
  bool was_attached = false;
  {
    std::lock_guard<std::mutex> lock(state_mutex_);
    was_attached = attached_;
  }

  // 默认输出设备切换时换到新端点上的 IAudioSessionManager2；同一端点复用，
  // 避免每次新会话通知都反注册再注册。
  IMMDevice* device = DefaultRenderDeviceOnWorker();
  const std::wstring device_id = DeviceId(device);
  if (session_manager_ == nullptr || device_id.empty() ||
      device_id != manager_device_id_) {
    ReleaseAttachedSessionOnWorker();
    ReleaseSessionManagerOnWorker();
    ReleaseKnownSessionsOnWorker();
    if (device != nullptr) {
      IAudioSessionManager2* manager = nullptr;
      const HRESULT activate_result = device->Activate(
          __uuidof(IAudioSessionManager2), CLSCTX_ALL, nullptr,
          reinterpret_cast<void**>(&manager));
      if (SUCCEEDED(activate_result) && manager != nullptr) {
        if (SUCCEEDED(manager->RegisterSessionNotification(this))) {
          session_manager_ = manager;
          manager_device_id_ = device_id;
        } else {
          manager->Release();
        }
      }
    }
  }
  if (device != nullptr) device->Release();

  PruneKnownSessionsOnWorker();

  // 枚举只补充当前会话列表；列表保留 OnSessionCreated 提前送来的会话，
  // 不假设枚举器已经能看到刚创建的会话。
  if (session_manager_ != nullptr) {
    IAudioSessionEnumerator* sessions = nullptr;
    if (SUCCEEDED(session_manager_->GetSessionEnumerator(&sessions)) &&
        sessions != nullptr) {
      int count = 0;
      if (SUCCEEDED(sessions->GetCount(&count))) {
        for (int index = 0; index < count; ++index) {
          IAudioSessionControl* control = nullptr;
          if (FAILED(sessions->GetSession(index, &control)) ||
              control == nullptr) {
            continue;
          }
          ConsiderSessionOnWorker(control, false);
          control->Release();
        }
      }
      sessions->Release();
    }
  }

  // 选出最佳候选：优先 Active（mpv 重建 player 时旧会话可能仍在但已
  // inactive），同级取最近加入的会话。
  IAudioSessionControl* selected = nullptr;
  bool selected_active = false;
  uint64_t selected_sequence = 0;
  for (const KnownSession& entry : known_sessions_) {
    AudioSessionState state = AudioSessionStateExpired;
    if (FAILED(entry.control->GetState(&state)) ||
        state == AudioSessionStateExpired) {
      continue;
    }
    const bool active = state == AudioSessionStateActive;
    if (selected == nullptr || (active && !selected_active) ||
        (active == selected_active && entry.sequence > selected_sequence)) {
      selected = entry.control;
      selected_active = active;
      selected_sequence = entry.sequence;
    }
  }

  if (selected != nullptr && selected == session_control_) {
    // 已挂接同一会话：只刷新真实读数，不重放目标（避免覆盖外部改动）。
    double volume = 1.0;
    bool muted = false;
    if (ReadActualOnWorker(&volume, &muted)) {
      std::lock_guard<std::mutex> lock(state_mutex_);
      actual_volume_ = volume;
      actual_muted_ = muted;
    }
    return;
  }

  ReleaseAttachedSessionOnWorker();

  bool attached_now = false;
  if (selected != nullptr) {
    ISimpleAudioVolume* simple_volume = nullptr;
    if (SUCCEEDED(selected->QueryInterface(
            __uuidof(ISimpleAudioVolume),
            reinterpret_cast<void**>(&simple_volume))) &&
        simple_volume != nullptr) {
      if (SUCCEEDED(selected->RegisterAudioSessionNotification(this))) {
        selected->AddRef();
        session_control_ = selected;
        simple_volume_ = simple_volume;
        attached_now = true;
        // 挂接前先把 Dart 已确认的目标写入会话；若 Dart 尚未给出权威目标，
        // 采纳会话当前真实值作为目标（不能拿默认 1.0/false 覆盖已有值）。
        ApplyOrAdoptTargetOnAttachOnWorker();
      } else {
        simple_volume->Release();
      }
    }
  }

  {
    std::lock_guard<std::mutex> lock(state_mutex_);
    attached_ = attached_now;
    if (!attached_now) {
      actual_volume_ = target_volume_;
      actual_muted_ = target_muted_;
    }
  }

  if (attached_now && !was_attached) {
    QueueAttachmentEvent(true);
  } else if (!attached_now && was_attached) {
    QueueAttachmentEvent(false);
  }
}

void AudioSessionVolume::ApplyOrAdoptTargetOnAttachOnWorker() {
  if (simple_volume_ == nullptr) return;
  bool volume_authoritative = false;
  bool muted_authoritative = false;
  double target_volume = 1.0;
  bool target_muted = false;
  double previous_actual_volume = 1.0;
  bool previous_actual_muted = false;
  {
    std::lock_guard<std::mutex> lock(state_mutex_);
    volume_authoritative = volume_target_authoritative_;
    muted_authoritative = muted_target_authoritative_;
    target_volume = target_volume_;
    target_muted = target_muted_;
    previous_actual_volume = actual_volume_;
    previous_actual_muted = actual_muted_;
  }

  bool target_changed = false;
  double adopted_volume = target_volume;
  bool adopted_muted = target_muted;
  bool write_failed = false;

  if (volume_authoritative) {
    const HRESULT result = simple_volume_->SetMasterVolume(
        static_cast<float>(target_volume), nullptr);
    if (FAILED(result)) write_failed = true;
  } else {
    float session_volume = 1.0f;
    if (SUCCEEDED(simple_volume_->GetMasterVolume(&session_volume))) {
      adopted_volume = ClampVolume(static_cast<double>(session_volume));
      if (std::abs(adopted_volume - target_volume) >
          kVolumeComparisonEpsilon) {
        target_changed = true;
      }
    }
  }

  if (muted_authoritative) {
    const HRESULT result =
        simple_volume_->SetMute(target_muted ? TRUE : FALSE, nullptr);
    if (FAILED(result)) write_failed = true;
  } else {
    BOOL session_muted = FALSE;
    if (SUCCEEDED(simple_volume_->GetMute(&session_muted))) {
      adopted_muted = session_muted != FALSE;
      if (adopted_muted != target_muted) target_changed = true;
    }
  }

  double actual_volume = adopted_volume;
  bool actual_muted = adopted_muted;
  const bool read_ok = ReadActualOnWorker(&actual_volume, &actual_muted);
  if (write_failed) {
    // 写入失败不能把目标当成实际值；用真实读数（读不到时用上一次已知
    // 实际值）同时回填目标 / actual 快照并回传 Dart 纠偏。
    const double reported_volume =
        read_ok ? actual_volume : previous_actual_volume;
    const bool reported_muted = read_ok ? actual_muted : previous_actual_muted;
    {
      std::lock_guard<std::mutex> lock(state_mutex_);
      target_volume_ = reported_volume;
      target_muted_ = reported_muted;
      volume_target_authoritative_ = true;
      muted_target_authoritative_ = true;
      actual_volume_ = reported_volume;
      actual_muted_ = reported_muted;
    }
    QueueVolumeEvent(reported_volume, reported_muted);
    return;
  }

  if (!read_ok) {
    actual_volume = adopted_volume;
    actual_muted = adopted_muted;
  }
  {
    std::lock_guard<std::mutex> lock(state_mutex_);
    if (!volume_authoritative) target_volume_ = adopted_volume;
    if (!muted_authoritative) target_muted_ = adopted_muted;
    actual_volume_ = actual_volume;
    actual_muted_ = actual_muted;
  }
  if (target_changed) {
    // 采纳会话已有值时同步通知 Dart；Dart 端口会按最新值更新目标，避免
    // 启动握手再拿默认值覆盖原生目标。
    QueueVolumeEvent(actual_volume, actual_muted);
  }
}

bool AudioSessionVolume::ReadActualOnWorker(double* volume,
                                            bool* muted) const {
  if (simple_volume_ == nullptr) return false;
  float current_volume = 1.0f;
  BOOL current_muted = FALSE;
  if (FAILED(simple_volume_->GetMasterVolume(&current_volume)) ||
      FAILED(simple_volume_->GetMute(&current_muted))) {
    return false;
  }
  if (volume != nullptr) {
    *volume = ClampVolume(static_cast<double>(current_volume));
  }
  if (muted != nullptr) *muted = current_muted != FALSE;
  return true;
}

void AudioSessionVolume::ApplyVolumeOnWorker() {
  if (IsStopping() || simple_volume_ == nullptr) return;
  double target = 1.0;
  {
    std::lock_guard<std::mutex> lock(state_mutex_);
    target = target_volume_;
  }
  const HRESULT result =
      simple_volume_->SetMasterVolume(static_cast<float>(target), nullptr);
  double actual_volume = 1.0;
  bool actual_muted = false;
  const bool read_ok = ReadActualOnWorker(&actual_volume, &actual_muted);
  if (SUCCEEDED(result)) {
    if (read_ok) {
      std::lock_guard<std::mutex> lock(state_mutex_);
      actual_volume_ = actual_volume;
      actual_muted_ = actual_muted;
    }
    return;
  }
  // 写入失败不能把目标当成 actual 快照：能读真实值就按真实值回填目标 /
  // actual 并回传 Dart 纠偏；读不到时回传上一次已知 real 值，避免 UI 误以为
  // 写入已生效。
  double reported_volume = actual_volume;
  bool reported_muted = actual_muted;
  if (read_ok) {
    std::lock_guard<std::mutex> lock(state_mutex_);
    target_volume_ = actual_volume;
    target_muted_ = actual_muted;
    volume_target_authoritative_ = true;
    muted_target_authoritative_ = true;
    actual_volume_ = actual_volume;
    actual_muted_ = actual_muted;
  } else {
    std::lock_guard<std::mutex> lock(state_mutex_);
    reported_volume = actual_volume_;
    reported_muted = actual_muted_;
    target_volume_ = reported_volume;
    target_muted_ = reported_muted;
    volume_target_authoritative_ = true;
    muted_target_authoritative_ = true;
  }
  QueueVolumeEvent(reported_volume, reported_muted);
}

void AudioSessionVolume::ApplyMuteOnWorker() {
  if (IsStopping() || simple_volume_ == nullptr) return;
  bool target = false;
  {
    std::lock_guard<std::mutex> lock(state_mutex_);
    target = target_muted_;
  }
  const HRESULT result =
      simple_volume_->SetMute(target ? TRUE : FALSE, nullptr);
  double actual_volume = 1.0;
  bool actual_muted = false;
  const bool read_ok = ReadActualOnWorker(&actual_volume, &actual_muted);
  if (SUCCEEDED(result)) {
    if (read_ok) {
      std::lock_guard<std::mutex> lock(state_mutex_);
      actual_volume_ = actual_volume;
      actual_muted_ = actual_muted;
    }
    return;
  }
  double reported_volume = actual_volume;
  bool reported_muted = actual_muted;
  if (read_ok) {
    std::lock_guard<std::mutex> lock(state_mutex_);
    target_volume_ = actual_volume;
    target_muted_ = actual_muted;
    volume_target_authoritative_ = true;
    muted_target_authoritative_ = true;
    actual_volume_ = actual_volume;
    actual_muted_ = actual_muted;
  } else {
    std::lock_guard<std::mutex> lock(state_mutex_);
    reported_volume = actual_volume_;
    reported_muted = actual_muted_;
    target_volume_ = reported_volume;
    target_muted_ = reported_muted;
    volume_target_authoritative_ = true;
    muted_target_authoritative_ = true;
  }
  QueueVolumeEvent(reported_volume, reported_muted);
}

void AudioSessionVolume::HandleExternalChangeOnWorker() {
  if (simple_volume_ == nullptr) return;
  if (session_control_ != nullptr) {
    AudioSessionState state = AudioSessionStateExpired;
    if (FAILED(session_control_->GetState(&state)) ||
        state == AudioSessionStateExpired) {
      // 会话已断开 / 过期：交给随后的 RefreshSession 处理，不拿旧会话读数
      // 回传外部变化。
      return;
    }
  }
  double volume = 1.0;
  bool muted = false;
  if (!ReadActualOnWorker(&volume, &muted)) return;

  double target_volume = 1.0;
  bool target_muted = false;
  {
    std::lock_guard<std::mutex> lock(state_mutex_);
    target_volume = target_volume_;
    target_muted = target_muted_;
  }
  // 自己写入触发的 OnSimpleVolumeChanged 也会回到这里：与当前目标一致就
  // 按回声丢弃，只有真正的外部改动才回传 Dart。
  if (std::abs(volume - target_volume) <= kVolumeComparisonEpsilon &&
      muted == target_muted) {
    std::lock_guard<std::mutex> lock(state_mutex_);
    actual_volume_ = volume;
    actual_muted_ = muted;
    return;
  }
  {
    std::lock_guard<std::mutex> lock(state_mutex_);
    target_volume_ = volume;
    target_muted_ = muted;
    // 外部改动成为新的目标，后续新会话按它重放。
    volume_target_authoritative_ = true;
    muted_target_authoritative_ = true;
    actual_volume_ = volume;
    actual_muted_ = muted;
  }
  QueueVolumeEvent(volume, muted);
}

void AudioSessionVolume::QueueAttachmentEvent(bool attached) {
  {
    std::lock_guard<std::mutex> lock(dart_event_mutex_);
    DartEvent event;
    event.kind = DartEventKind::kAttachment;
    event.attached = attached;
    dart_events_.push_back(event);
  }
  PostPlatformMessage();
}

void AudioSessionVolume::QueueVolumeEvent(double volume, bool muted) {
  {
    std::lock_guard<std::mutex> lock(dart_event_mutex_);
    DartEvent event;
    event.kind = DartEventKind::kVolume;
    event.volume = volume;
    event.muted = muted;
    dart_events_.push_back(event);
  }
  PostPlatformMessage();
}

void AudioSessionVolume::PostPlatformMessage() {
  std::lock_guard<std::mutex> lock(callback_mutex_);
  PostPlatformMessageLocked();
}

void AudioSessionVolume::PostPlatformMessageLocked() {
  if (stopping_ || window_ == nullptr || platform_message_pending_) return;
  platform_message_pending_ = true;
  if (::PostMessageW(window_, kSessionMessage, 0, 0) == FALSE) {
    platform_message_pending_ = false;
  }
}

void AudioSessionVolume::HandlePlatformMessage() {
  if (!started_) return;
  bool has_work = false;
  {
    std::lock_guard<std::mutex> lock(callback_mutex_);
    if (stopping_ || window_ == nullptr) return;
    platform_message_pending_ = false;
    has_work = pending_refresh_ || pending_volume_ || pending_mute_ ||
               !pending_sessions_.empty();
  }
  if (has_work) {
    // 所有 COM 查询 / PID 匹配 / 会话挂接都在 worker 线程做；窗口线程只
    // 负责把工作投递过去。
    EnqueueWorkerTask([this]() { ProcessPendingOnWorker(); });
  }

  std::vector<DartEvent> events;
  {
    std::lock_guard<std::mutex> lock(dart_event_mutex_);
    events.swap(dart_events_);
  }
  for (const DartEvent& event : events) {
    if (event.kind == DartEventKind::kAttachment) {
      if (on_attachment_changed_) on_attachment_changed_(event.attached);
    } else {
      if (on_volume_changed_) on_volume_changed_(event.volume, event.muted);
    }
  }
}

HRESULT STDMETHODCALLTYPE AudioSessionVolume::OnDeviceStateChanged(LPCWSTR,
                                                                   DWORD) {
  std::lock_guard<std::mutex> lock(callback_mutex_);
  if (stopping_) return S_OK;
  ++active_callbacks_;
  pending_refresh_ = true;
  PostPlatformMessageLocked();
  --active_callbacks_;
  callback_cv_.notify_all();
  return S_OK;
}

HRESULT STDMETHODCALLTYPE AudioSessionVolume::OnDeviceAdded(LPCWSTR) {
  return S_OK;
}

HRESULT STDMETHODCALLTYPE AudioSessionVolume::OnDeviceRemoved(LPCWSTR) {
  std::lock_guard<std::mutex> lock(callback_mutex_);
  if (stopping_) return S_OK;
  ++active_callbacks_;
  pending_refresh_ = true;
  PostPlatformMessageLocked();
  --active_callbacks_;
  callback_cv_.notify_all();
  return S_OK;
}

HRESULT STDMETHODCALLTYPE AudioSessionVolume::OnDefaultDeviceChanged(
    EDataFlow flow, ERole role, LPCWSTR) {
  if (flow != eRender || (role != eMultimedia && role != eConsole)) {
    return S_OK;
  }
  std::lock_guard<std::mutex> lock(callback_mutex_);
  if (stopping_) return S_OK;
  ++active_callbacks_;
  pending_refresh_ = true;
  PostPlatformMessageLocked();
  --active_callbacks_;
  callback_cv_.notify_all();
  return S_OK;
}

HRESULT STDMETHODCALLTYPE AudioSessionVolume::OnPropertyValueChanged(
    LPCWSTR, const PROPERTYKEY) {
  return S_OK;
}

HRESULT STDMETHODCALLTYPE AudioSessionVolume::OnSessionCreated(
    IAudioSessionControl* new_session) {
  if (new_session == nullptr) return S_OK;
  std::lock_guard<std::mutex> lock(callback_mutex_);
  if (stopping_) return S_OK;
  ++active_callbacks_;
  // 回调返回后接口失效：先 AddRef 保存到线程安全队列，具体 PID 判定与
  // 挂接留给 worker 线程，不假设 GetSessionEnumerator 已经能看到它。
  new_session->AddRef();
  pending_sessions_.push_back(new_session);
  PostPlatformMessageLocked();
  --active_callbacks_;
  callback_cv_.notify_all();
  return S_OK;
}

HRESULT STDMETHODCALLTYPE AudioSessionVolume::OnDisplayNameChanged(
    LPCWSTR, LPCGUID) {
  return S_OK;
}

HRESULT STDMETHODCALLTYPE AudioSessionVolume::OnIconPathChanged(LPCWSTR,
                                                                LPCGUID) {
  return S_OK;
}

HRESULT STDMETHODCALLTYPE AudioSessionVolume::OnSimpleVolumeChanged(
    float, BOOL, LPCGUID) {
  std::lock_guard<std::mutex> lock(callback_mutex_);
  if (stopping_) return S_OK;
  ++active_callbacks_;
  pending_volume_ = true;
  PostPlatformMessageLocked();
  --active_callbacks_;
  callback_cv_.notify_all();
  return S_OK;
}

HRESULT STDMETHODCALLTYPE AudioSessionVolume::OnChannelVolumeChanged(
    DWORD, float[], DWORD, LPCGUID) {
  return S_OK;
}

HRESULT STDMETHODCALLTYPE AudioSessionVolume::OnGroupingParamChanged(LPCGUID,
                                                                     LPCGUID) {
  return S_OK;
}

HRESULT STDMETHODCALLTYPE AudioSessionVolume::OnStateChanged(
    AudioSessionState new_state) {
  if (new_state == AudioSessionStateExpired) {
    std::lock_guard<std::mutex> lock(callback_mutex_);
    if (stopping_) return S_OK;
    ++active_callbacks_;
    pending_refresh_ = true;
    PostPlatformMessageLocked();
    --active_callbacks_;
    callback_cv_.notify_all();
  }
  return S_OK;
}

HRESULT STDMETHODCALLTYPE AudioSessionVolume::OnSessionDisconnected(
    AudioSessionDisconnectReason) {
  std::lock_guard<std::mutex> lock(callback_mutex_);
  if (stopping_) return S_OK;
  ++active_callbacks_;
  pending_refresh_ = true;
  PostPlatformMessageLocked();
  --active_callbacks_;
  callback_cv_.notify_all();
  return S_OK;
}

HRESULT STDMETHODCALLTYPE AudioSessionVolume::QueryInterface(REFIID riid,
                                                             void** object) {
  if (object == nullptr) return E_POINTER;
  if (riid == __uuidof(IUnknown) || riid == __uuidof(IMMNotificationClient)) {
    *object = static_cast<IMMNotificationClient*>(this);
    AddRef();
    return S_OK;
  }
  if (riid == __uuidof(IAudioSessionNotification)) {
    *object = static_cast<IAudioSessionNotification*>(this);
    AddRef();
    return S_OK;
  }
  if (riid == __uuidof(IAudioSessionEvents)) {
    *object = static_cast<IAudioSessionEvents*>(this);
    AddRef();
    return S_OK;
  }
  *object = nullptr;
  return E_NOINTERFACE;
}

ULONG STDMETHODCALLTYPE AudioSessionVolume::AddRef() {
  return ref_count_.fetch_add(1) + 1;
}

ULONG STDMETHODCALLTYPE AudioSessionVolume::Release() {
  // 对象由 FlutterWindow 的 unique_ptr 持有，COM 不调用 AddRef / Release。
  // 即使未来有人调用，也只能递减计数，绝不能在这里 delete（会双重释放）。
  ULONG current = ref_count_.load();
  while (current > 1) {
    if (ref_count_.compare_exchange_weak(current, current - 1)) {
      return current - 1;
    }
  }
  return current;
}

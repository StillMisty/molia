#include "audio_session_volume.h"

#include <cmath>
#include <utility>

namespace {

constexpr double kVolumeComparisonEpsilon = 1e-4;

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
  window_.store(window);
  on_attachment_changed_ = std::move(on_attachment_changed);
  on_volume_changed_ = std::move(on_volume_changed);

  IMMDeviceEnumerator* enumerator = nullptr;
  const HRESULT create_result = ::CoCreateInstance(
      __uuidof(MMDeviceEnumerator), nullptr, CLSCTX_INPROC_SERVER,
      IID_PPV_ARGS(&enumerator));
  if (FAILED(create_result) || enumerator == nullptr) {
    window_.store(nullptr);
    on_attachment_changed_ = nullptr;
    on_volume_changed_ = nullptr;
    return false;
  }
  enumerator_ = enumerator;
  const HRESULT register_result =
      enumerator_->RegisterEndpointNotificationCallback(this);
  if (FAILED(register_result)) {
    enumerator_->Release();
    enumerator_ = nullptr;
    window_.store(nullptr);
    on_attachment_changed_ = nullptr;
    on_volume_changed_ = nullptr;
    return false;
  }
  started_ = true;
  RefreshSession();
  return true;
}

void AudioSessionVolume::Stop() {
  ReleaseSession();
  ReleaseSessionManager();
  if (enumerator_ != nullptr) {
    if (started_) {
      enumerator_->UnregisterEndpointNotificationCallback(this);
    }
    enumerator_->Release();
    enumerator_ = nullptr;
  }
  started_ = false;
  attached_ = false;
  window_.store(nullptr);
  on_attachment_changed_ = nullptr;
  on_volume_changed_ = nullptr;
  std::lock_guard<std::mutex> lock(pending_mutex_);
  pending_refresh_ = false;
  pending_volume_ = false;
  pending_mute_ = false;
  platform_message_pending_ = false;
}

IMMDevice* AudioSessionVolume::DefaultRenderDevice() const {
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

void AudioSessionVolume::ReleaseSession() {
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

void AudioSessionVolume::ReleaseSessionManager() {
  if (session_manager_ != nullptr) {
    session_manager_->UnregisterSessionNotification(this);
    session_manager_->Release();
    session_manager_ = nullptr;
  }
  manager_device_id_.clear();
}

void AudioSessionVolume::RefreshSession() {
  if (!started_ || enumerator_ == nullptr) return;

  // 默认输出设备切换时换到新端点上的 IAudioSessionManager2；同一端点复用，
  // 避免每次新会话通知都反注册再注册。
  IMMDevice* device = DefaultRenderDevice();
  const std::wstring device_id = DeviceId(device);
  if (session_manager_ == nullptr || device_id.empty() ||
      device_id != manager_device_id_) {
    ReleaseSession();
    ReleaseSessionManager();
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

  const bool was_attached = attached_;
  ReleaseSession();

  IAudioSessionControl* matched_control = nullptr;
  if (session_manager_ != nullptr) {
    IAudioSessionEnumerator* sessions = nullptr;
    if (SUCCEEDED(session_manager_->GetSessionEnumerator(&sessions)) &&
        sessions != nullptr) {
      int count = 0;
      if (SUCCEEDED(sessions->GetCount(&count))) {
        const DWORD current_pid = ::GetCurrentProcessId();
        for (int index = 0; index < count; ++index) {
          IAudioSessionControl* control = nullptr;
          if (FAILED(sessions->GetSession(index, &control)) ||
              control == nullptr) {
            continue;
          }
          IAudioSessionControl2* control2 = nullptr;
          DWORD process_id = 0;
          bool matches = false;
          if (SUCCEEDED(control->QueryInterface(
                  __uuidof(IAudioSessionControl2),
                  reinterpret_cast<void**>(&control2))) &&
              control2 != nullptr) {
            if (SUCCEEDED(control2->GetProcessId(&process_id)) &&
                process_id == current_pid) {
              matches = true;
            }
            control2->Release();
          }
          AudioSessionState state = AudioSessionStateExpired;
          if (matches && SUCCEEDED(control->GetState(&state)) &&
              state != AudioSessionStateExpired) {
            // mpv 重建 player 时旧会话可能仍在但已 inactive：优先新的
            // Active 会话，没有再退回任意非过期会话。
            const bool active = state == AudioSessionStateActive;
            if (active || matched_control == nullptr) {
              if (matched_control != nullptr) matched_control->Release();
              matched_control = control;
              matched_control->AddRef();
            }
            control->Release();
            if (active) break;
            continue;
          }
          control->Release();
        }
      }
      sessions->Release();
    }
  }

  bool session_ready = false;
  if (matched_control != nullptr) {
    ISimpleAudioVolume* simple_volume = nullptr;
    const HRESULT volume_result = matched_control->QueryInterface(
        __uuidof(ISimpleAudioVolume),
        reinterpret_cast<void**>(&simple_volume));
    if (SUCCEEDED(volume_result) && simple_volume != nullptr) {
      const HRESULT register_result =
          matched_control->RegisterAudioSessionNotification(this);
      if (SUCCEEDED(register_result)) {
        session_control_ = matched_control;
        simple_volume_ = simple_volume;
        attached_ = true;
        session_ready = true;
        ApplyTargetToSession();
        if (!was_attached) NotifyAttachment(true);
      } else {
        simple_volume->Release();
      }
    }
    if (!session_ready) matched_control->Release();
  }
  if (!session_ready) {
    attached_ = false;
    if (was_attached) NotifyAttachment(false);
  }
}

void AudioSessionVolume::ApplyTargetToSession() {
  if (simple_volume_ == nullptr) return;
  simple_volume_->SetMasterVolume(static_cast<float>(target_volume_), nullptr);
  simple_volume_->SetMute(target_muted_ ? TRUE : FALSE, nullptr);
}

void AudioSessionVolume::SetVolume(double volume) {
  if (!std::isfinite(volume)) return;
  if (volume < 0.0) volume = 0.0;
  if (volume > 1.0) volume = 1.0;
  target_volume_ = volume;
  if (simple_volume_ != nullptr) {
    simple_volume_->SetMasterVolume(static_cast<float>(target_volume_), nullptr);
  }
}

void AudioSessionVolume::SetMuted(bool muted) {
  target_muted_ = muted;
  if (simple_volume_ != nullptr) {
    simple_volume_->SetMute(target_muted_ ? TRUE : FALSE, nullptr);
  }
}

void AudioSessionVolume::HandleExternalChange() {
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
  float volume = 1.0f;
  BOOL mute = FALSE;
  if (FAILED(simple_volume_->GetMasterVolume(&volume)) ||
      FAILED(simple_volume_->GetMute(&mute))) {
    return;
  }
  double next_volume = volume;
  if (next_volume < 0.0) next_volume = 0.0;
  if (next_volume > 1.0) next_volume = 1.0;
  const bool next_muted = mute != FALSE;
  // 自己写入触发的 OnSimpleVolumeChanged 也会回到窗口线程：与当前目标一致
  // 就按回声丢弃，只有真正的外部改动才回传 Dart。
  if (std::abs(next_volume - target_volume_) <= kVolumeComparisonEpsilon &&
      next_muted == target_muted_) {
    return;
  }
  target_volume_ = next_volume;
  target_muted_ = next_muted;
  if (on_volume_changed_) on_volume_changed_(next_volume, next_muted);
}

void AudioSessionVolume::NotifyAttachment(bool attached) {
  if (on_attachment_changed_) on_attachment_changed_(attached);
}

void AudioSessionVolume::PostPlatformMessage() {
  const HWND window = window_.load();
  if (window == nullptr) return;
  {
    std::lock_guard<std::mutex> lock(pending_mutex_);
    if (platform_message_pending_) return;
    platform_message_pending_ = true;
  }
  if (::PostMessageW(window, kSessionMessage, 0, 0) == FALSE) {
    std::lock_guard<std::mutex> lock(pending_mutex_);
    platform_message_pending_ = false;
  }
}

void AudioSessionVolume::HandlePlatformMessage() {
  if (!started_) return;
  bool refresh = false;
  bool volume_event = false;
  {
    std::lock_guard<std::mutex> lock(pending_mutex_);
    platform_message_pending_ = false;
    refresh = pending_refresh_;
    pending_refresh_ = false;
    volume_event = pending_volume_ || pending_mute_;
    pending_volume_ = false;
    pending_mute_ = false;
  }
  // 同一轮同时挂起外部音量事件与刷新时，必须先消费外部改动再刷新：反过来
  // RefreshSession 会把旧 target 重放到会话，覆盖真实外部改动并把它吞成回声。
  if (volume_event) HandleExternalChange();
  if (refresh) RefreshSession();
}

HRESULT STDMETHODCALLTYPE AudioSessionVolume::OnDeviceStateChanged(LPCWSTR,
                                                                   DWORD) {
  {
    std::lock_guard<std::mutex> lock(pending_mutex_);
    pending_refresh_ = true;
  }
  PostPlatformMessage();
  return S_OK;
}

HRESULT STDMETHODCALLTYPE AudioSessionVolume::OnDeviceAdded(LPCWSTR) {
  return S_OK;
}

HRESULT STDMETHODCALLTYPE AudioSessionVolume::OnDeviceRemoved(LPCWSTR) {
  {
    std::lock_guard<std::mutex> lock(pending_mutex_);
    pending_refresh_ = true;
  }
  PostPlatformMessage();
  return S_OK;
}

HRESULT STDMETHODCALLTYPE AudioSessionVolume::OnDefaultDeviceChanged(
    EDataFlow flow, ERole role, LPCWSTR) {
  if (flow != eRender || (role != eMultimedia && role != eConsole)) {
    return S_OK;
  }
  {
    std::lock_guard<std::mutex> lock(pending_mutex_);
    pending_refresh_ = true;
  }
  PostPlatformMessage();
  return S_OK;
}

HRESULT STDMETHODCALLTYPE AudioSessionVolume::OnPropertyValueChanged(
    LPCWSTR, const PROPERTYKEY) {
  return S_OK;
}

HRESULT STDMETHODCALLTYPE AudioSessionVolume::OnSessionCreated(
    IAudioSessionControl* new_session) {
  if (new_session == nullptr) return S_OK;
  // COM 回调线程只做轻量 PID 匹配：别的应用的会话创建不应触发本进程会话
  // 反注册 / 重挂（重挂会重放目标、覆盖潜在的外部改动）。
  IAudioSessionControl2* control2 = nullptr;
  if (FAILED(new_session->QueryInterface(
          __uuidof(IAudioSessionControl2),
          reinterpret_cast<void**>(&control2))) ||
      control2 == nullptr) {
    return S_OK;
  }
  DWORD process_id = 0;
  const HRESULT pid_result = control2->GetProcessId(&process_id);
  control2->Release();
  if (FAILED(pid_result) || process_id != ::GetCurrentProcessId()) {
    return S_OK;
  }
  {
    std::lock_guard<std::mutex> lock(pending_mutex_);
    pending_refresh_ = true;
  }
  PostPlatformMessage();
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
  {
    std::lock_guard<std::mutex> lock(pending_mutex_);
    pending_volume_ = true;
  }
  PostPlatformMessage();
  return S_OK;
}

HRESULT STDMETHODCALLTYPE AudioSessionVolume::OnChannelVolumeChanged(
    DWORD, const float[], DWORD, LPCGUID) {
  return S_OK;
}

HRESULT STDMETHODCALLTYPE AudioSessionVolume::OnGroupingParamChanged(LPCGUID,
                                                                     LPCGUID) {
  return S_OK;
}

HRESULT STDMETHODCALLTYPE AudioSessionVolume::OnStateChanged(
    AudioSessionState new_state) {
  if (new_state == AudioSessionStateExpired) {
    {
      std::lock_guard<std::mutex> lock(pending_mutex_);
      pending_refresh_ = true;
    }
    PostPlatformMessage();
  }
  return S_OK;
}

HRESULT STDMETHODCALLTYPE AudioSessionVolume::OnSessionDisconnected(
    AudioSessionDisconnectReason) {
  {
    std::lock_guard<std::mutex> lock(pending_mutex_);
    pending_refresh_ = true;
  }
  PostPlatformMessage();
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

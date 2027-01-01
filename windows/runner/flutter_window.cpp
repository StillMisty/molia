#include "flutter_window.h"

#include <dwmapi.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <shobjidl.h>

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdint>
#include <iterator>
#include <optional>
#include <string>
#include <utility>
#include <variant>

#include "flutter/generated_plugin_registrant.h"
#include "audio_output_watcher.h"
#include "audio_session_volume.h"
#include "utils.h"

namespace {

// 窗口显示通道：与 Dart 侧 `lib/services/window/window_chrome_io.dart` 成对。
constexpr char kWindowChannelName[] = "top.stillmisty.molia/window";

// 桌面输出丢失通道：与 Dart 侧 `lib/playback/desktop_audio_output_port_io.dart`
// 成对。原生只发 `outputLost`（无参数）。
constexpr char kAudioOutputChannelName[] = "top.stillmisty.molia/audio_output";

// 应用会话音量通道：与 Dart 侧 `desktop_audio_output_port_io.dart` 的
// `desktopAppVolumeChannelName` 成对。Dart→原生 setVolume / setMuted /
// getState；原生→Dart volumeChanged / attachmentChanged。
constexpr char kAppVolumeChannelName[] = "top.stillmisty.molia/app_volume";

bool TryReadEncodableDouble(const flutter::EncodableValue& value,
                            double* out) {
  if (const double* v = std::get_if<double>(&value)) {
    if (!std::isfinite(*v)) return false;
    *out = *v;
    return true;
  }
  if (const int32_t* v = std::get_if<int32_t>(&value)) {
    *out = static_cast<double>(*v);
    return true;
  }
  if (const int64_t* v = std::get_if<int64_t>(&value)) {
    *out = static_cast<double>(*v);
    return true;
  }
  return false;
}

bool TryReadEncodableBool(const flutter::EncodableValue& value, bool* out) {
  if (const bool* v = std::get_if<bool>(&value)) {
    *out = *v;
    return true;
  }
  return false;
}

// 首帧没到达时的恢复兜底：避免 DWM cloak 残留导致窗口一直不可见。
constexpr UINT_PTR kShowFallbackTimerId = 0x4D4F4C49;  // 'MOLI'
constexpr UINT kShowFallbackTimeoutMs = 300;

// 平台通道里请求真正退出后，投递到消息循环再销毁窗口。不能在这个通道
// 回调里直接 DestroyWindow：WM_DESTROY 会同步拆掉正在回调的引擎。
constexpr UINT kDestroyWindowMessage = WM_APP + 0x4D;  // 'M'

#ifndef DWMWA_CLOAK
#define DWMWA_CLOAK 13
#endif

// 虚拟桌面（Windows 10/11）：公开接口只有 IVirtualDesktopManager。窗口不会
// 随 ShowWindow 自动跟到用户当前桌面，托盘恢复必须显式搬过去。
constexpr wchar_t kVirtualDesktopProbeClass[] = L"MOLIA_VIRTUAL_DESKTOP_PROBE";

IVirtualDesktopManager* CreateVirtualDesktopManager() {
  IVirtualDesktopManager* manager = nullptr;
  const HRESULT hr = ::CoCreateInstance(
      CLSID_VirtualDesktopManager, nullptr, CLSCTX_INPROC_SERVER,
      IID_PPV_ARGS(&manager));
  return SUCCEEDED(hr) ? manager : nullptr;
}

// Dart 侧按这个字符串做 SharedPreferences 键：统一去掉大括号并转小写。
std::string DesktopIdToString(const GUID& id) {
  wchar_t buffer[64] = {};
  if (::StringFromGUID2(id, buffer, static_cast<int>(std::size(buffer))) <= 0) {
    return {};
  }
  std::string text = Utf8FromUtf16(buffer);
  text.erase(std::remove(text.begin(), text.end(), '{'), text.end());
  text.erase(std::remove(text.begin(), text.end(), '}'), text.end());
  std::transform(text.begin(), text.end(), text.begin(), [](unsigned char c) {
    return static_cast<char>(std::tolower(c));
  });
  return text;
}

LRESULT CALLBACK ProbeWndProc(HWND window, UINT message, WPARAM wparam,
                              LPARAM lparam) {
  return ::DefWindowProcW(window, message, wparam, lparam);
}

// 当前活动桌面的 ID 只能从「此刻新建的窗口」上读：新窗口会落在当前桌面。
// 探针必须可见（隐藏窗口拿不到桌面 ID），所以用 1×1、屏幕外、不激活的弹窗。
std::optional<GUID> CurrentDesktopId(IVirtualDesktopManager* manager) {
  static bool class_registered = false;
  if (!class_registered) {
    WNDCLASSW window_class{};
    window_class.hInstance = ::GetModuleHandleW(nullptr);
    window_class.lpfnWndProc = ProbeWndProc;
    window_class.lpszClassName = kVirtualDesktopProbeClass;
    // 重复注册失败（类已存在）不影响 CreateWindowExW。
    ::RegisterClassW(&window_class);
    class_registered = true;
  }
  HWND probe = ::CreateWindowExW(
      WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE, kVirtualDesktopProbeClass, L"",
      WS_POPUP, -32000, -32000, 1, 1, nullptr, nullptr,
      ::GetModuleHandleW(nullptr), nullptr);
  if (probe == nullptr) {
    return std::nullopt;
  }
  ::ShowWindow(probe, SW_SHOWNOACTIVATE);
  GUID id{};
  const bool ok = SUCCEEDED(manager->GetWindowDesktopId(probe, &id));
  ::DestroyWindow(probe);
  return ok ? std::optional<GUID>(id) : std::nullopt;
}

std::string WindowDesktopId(HWND window) {
  IVirtualDesktopManager* manager = CreateVirtualDesktopManager();
  if (manager == nullptr) {
    return {};
  }
  GUID id{};
  if (::IsWindow(window) &&
      SUCCEEDED(manager->GetWindowDesktopId(window, &id))) {
    manager->Release();
    return DesktopIdToString(id);
  }
  // 启动恢复发生在首帧显示之前：主窗口还隐藏时 GetWindowDesktopId 可能拿不到
  // （TYPE_E_ELEMENTNOTFOUND），退回探针读取的当前活动桌面。
  const std::optional<GUID> current = CurrentDesktopId(manager);
  manager->Release();
  return current ? DesktopIdToString(*current) : std::string();
}

// 保证主窗口在用户当前所在的虚拟桌面；返回目标桌面 ID 与是否搬过。
// 拿不到桌面信息（旧系统 / 远程桌面 / COM 失败）返回 nullopt，调用方保持原行为。
std::optional<std::pair<std::string, bool>> EnsureOnCurrentDesktop(HWND window) {
  if (!::IsWindow(window)) {
    return std::nullopt;
  }
  IVirtualDesktopManager* manager = CreateVirtualDesktopManager();
  if (manager == nullptr) {
    return std::nullopt;
  }
  BOOL on_current = FALSE;
  if (FAILED(manager->IsWindowOnCurrentVirtualDesktop(window, &on_current))) {
    manager->Release();
    return std::nullopt;
  }
  std::string desktop_id;
  bool moved = false;
  if (on_current) {
    GUID id{};
    if (SUCCEEDED(manager->GetWindowDesktopId(window, &id))) {
      desktop_id = DesktopIdToString(id);
    }
  } else if (const std::optional<GUID> current = CurrentDesktopId(manager)) {
    desktop_id = DesktopIdToString(*current);
    moved = SUCCEEDED(manager->MoveWindowToDesktop(window, *current));
  }
  manager->Release();
  if (desktop_id.empty()) {
    return std::nullopt;
  }
  return std::make_pair(desktop_id, moved);
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());

  // 窗口显示通道：托盘恢复时 Dart 侧调 showAfterFirstFrame，先 cloak 再
  // ShowWindow，首帧光栅化后 uncloak（避免白色空窗闪一下）。
  window_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), kWindowChannelName,
          &flutter::StandardMethodCodec::GetInstance());
  window_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() == "showAfterFirstFrame") {
          ShowAfterFirstFrame(std::move(result));
        } else if (call.method_name() == "showCloaked") {
          ShowCloaked();
          result->Success();
        } else if (call.method_name() == "revealCloaked") {
          RevealCloaked();
          result->Success();
        } else if (call.method_name() == "destroy") {
          if (GetHandle() == nullptr) {
            result->Error("window_unavailable", "窗口尚未就绪");
          } else {
            RequestDestroy();
            result->Success();
          }
        } else if (call.method_name() == "ensureOnCurrentDesktop") {
          const HWND window = GetHandle();
          const std::optional<std::pair<std::string, bool>> info =
              window == nullptr ? std::nullopt
                                : EnsureOnCurrentDesktop(window);
          if (!info) {
            // 旧系统 / COM 失败：返回 null，Dart 按原行为直接显示。
            result->Success();
            return;
          }
          flutter::EncodableMap payload;
          payload[flutter::EncodableValue("desktopId")] =
              flutter::EncodableValue(info->first);
          payload[flutter::EncodableValue("moved")] =
              flutter::EncodableValue(info->second);
          result->Success(flutter::EncodableValue(payload));
        } else if (call.method_name() == "windowDesktopId") {
          result->Success(
              flutter::EncodableValue(WindowDesktopId(GetHandle())));
        } else {
          result->NotImplemented();
        }
      });

  // 默认输出设备丢失：IMMNotificationClient 回调只投递窗口消息，平台线程
  // 再通过本通道通知 Dart（ADR-0036）。注册失败静默降级（不阻塞播放）。
  audio_output_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), kAudioOutputChannelName,
          &flutter::StandardMethodCodec::GetInstance());
  audio_output_watcher_ = std::make_unique<AudioOutputWatcher>();
  if (!audio_output_watcher_->Start(GetHandle(), [this]() {
        if (audio_output_channel_ != nullptr) {
          audio_output_channel_->InvokeMethod("outputLost", nullptr);
        }
      })) {
    audio_output_watcher_.reset();
  }

  // 应用会话音量 / 静音（WASAPI ISimpleAudioVolume，ADR-0051）：Dart 写目标
  // 音量 / 静音，原生把外部混音器改动与挂接状态回传 Dart。失败静默降级。
  app_volume_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), kAppVolumeChannelName,
          &flutter::StandardMethodCodec::GetInstance());
  app_volume_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() == "setVolume") {
          // 写入返回明确成功 / 失败：Dart 侧只有全部成功才提交已挂接状态，
          // 否则回退播放器音量路径。
          bool accepted = false;
          if (audio_session_volume_ != nullptr) {
            const auto* args =
                std::get_if<flutter::EncodableMap>(call.arguments());
            if (args != nullptr) {
              const auto it = args->find(flutter::EncodableValue("volume"));
              double volume = 0.0;
              if (it != args->end() &&
                  TryReadEncodableDouble(it->second, &volume)) {
                accepted = audio_session_volume_->SetVolume(volume);
              }
            }
          }
          result->Success(flutter::EncodableValue(accepted));
        } else if (call.method_name() == "setMuted") {
          bool accepted = false;
          if (audio_session_volume_ != nullptr) {
            const auto* args =
                std::get_if<flutter::EncodableMap>(call.arguments());
            if (args != nullptr) {
              const auto it = args->find(flutter::EncodableValue("muted"));
              bool muted = false;
              if (it != args->end() &&
                  TryReadEncodableBool(it->second, &muted)) {
                accepted = audio_session_volume_->SetMuted(muted);
              }
            }
          }
          result->Success(flutter::EncodableValue(accepted));
        } else if (call.method_name() == "getState") {
          bool attached = false;
          double volume = 1.0;
          bool muted = false;
          if (audio_session_volume_ != nullptr) {
            audio_session_volume_->GetState(&attached, &volume, &muted);
          }
          flutter::EncodableMap payload;
          payload[flutter::EncodableValue("attached")] =
              flutter::EncodableValue(attached);
          payload[flutter::EncodableValue("volume")] =
              flutter::EncodableValue(volume);
          payload[flutter::EncodableValue("muted")] =
              flutter::EncodableValue(muted);
          result->Success(flutter::EncodableValue(payload));
        } else {
          result->NotImplemented();
        }
      });
  audio_session_volume_ = std::make_unique<AudioSessionVolume>();
  if (!audio_session_volume_->Start(
          GetHandle(),
          [this](bool attached) {
            if (app_volume_channel_ != nullptr) {
              flutter::EncodableMap payload;
              payload[flutter::EncodableValue("attached")] =
                  flutter::EncodableValue(attached);
              app_volume_channel_->InvokeMethod(
                  "attachmentChanged",
                  std::make_unique<flutter::EncodableValue>(payload));
            }
          },
          [this](double volume, bool muted) {
            if (app_volume_channel_ != nullptr) {
              flutter::EncodableMap payload;
              payload[flutter::EncodableValue("volume")] =
                  flutter::EncodableValue(volume);
              payload[flutter::EncodableValue("muted")] =
                  flutter::EncodableValue(muted);
              app_volume_channel_->InvokeMethod(
                  "volumeChanged",
                  std::make_unique<flutter::EncodableValue>(payload));
            }
          })) {
    audio_session_volume_.reset();
  }

  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  // 首帧显示由 Dart 侧 `WindowChrome.show()` 统一驱动：Windows 上隐藏标题栏
  // 与恢复几何推迟到首帧后应用（首帧前调用会同步触发约 100ms 的
  // SetWindowPos），Dart 在 post-frame 里配好窗口后再显示。这里只请求一帧，
  // 让窗口在隐藏态完成首帧构建与光栅化。
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::RequestDestroy() {
  HWND window = GetHandle();
  if (window == nullptr) {
    return;
  }
  destroy_pending_ = true;
  ::PostMessageW(window, kDestroyWindowMessage, 0, 0);
}

void FlutterWindow::OnDestroy() {
  // 先注销输出设备通知：COM 回调可能还在 worker 线程上排队，必须在窗口 /
  // 引擎销毁前停掉；Stop 幂等（析构会再调一次）。
  if (audio_output_watcher_ != nullptr) {
    audio_output_watcher_->Stop();
    audio_output_watcher_.reset();
  }
  if (audio_session_volume_ != nullptr) {
    audio_session_volume_->Stop();
    audio_session_volume_.reset();
  }
  // 通道先于引擎销毁，并显式摘掉处理函数：MethodChannel 的析构**不会**注销
  // 注册到 messenger 的回调（句柄归 messenger 所有，见 method_channel.h），
  // 不摘会在退出路径上回调到已析构的窗口。
  if (window_channel_ != nullptr) {
    window_channel_->SetMethodCallHandler(nullptr);
    window_channel_.reset();
  }
  if (audio_output_channel_ != nullptr) {
    audio_output_channel_->SetMethodCallHandler(nullptr);
    audio_output_channel_.reset();
  }
  if (app_volume_channel_ != nullptr) {
    app_volume_channel_->SetMethodCallHandler(nullptr);
    app_volume_channel_.reset();
  }
  if (GetHandle() != nullptr) {
    ::KillTimer(GetHandle(), kShowFallbackTimerId);
  }
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

void FlutterWindow::ShowAfterFirstFrame(
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  HWND window = GetHandle();
  if (window == nullptr || flutter_controller_ == nullptr ||
      flutter_controller_->engine() == nullptr) {
    result->Error("window_unavailable", "窗口尚未就绪");
    return;
  }

  if (::IsWindowVisible(window)) {
    // 启动首帧 / 重复 show：窗口已经可见，不能再 cloak 一次。
    SetWindowCloaked(false);
    ::SetForegroundWindow(window);
    result->Success();
    return;
  }

  if (!SetWindowCloaked(true)) {
    // DWM cloak 不可用：退回直接显示，保留原有行为而不是把窗口藏住。
    ::ShowWindow(window, SW_SHOW);
    ::SetForegroundWindow(window);
    result->Success();
    return;
  }

  flutter_controller_->engine()->SetNextFrameCallback(
      [this]() { FinishShowAfterFirstFrame(); });
  // SW_SHOW 保留当前最大化状态；不要用 Win32Window::Show() 的 SW_SHOWNORMAL，
  // 那会把最大化窗口还原成普通尺寸。
  ::ShowWindow(window, SW_SHOW);
  if (::SetTimer(window, kShowFallbackTimerId, kShowFallbackTimeoutMs,
                 nullptr) == 0) {
    // 定时器都建不起来时至少别把窗口留在 cloak 状态。
    FinishShowAfterFirstFrame();
  }
  result->Success();
}

void FlutterWindow::ShowCloaked() {
  HWND window = GetHandle();
  if (window == nullptr) {
    return;
  }
  // 先 cloak 再映射：Dart 侧在解除前套用标题栏样式与恢复几何。cloak 不可用
  // 时保持隐藏，由 RevealCloaked 直接 ShowWindow，避免闪出未配置的窗口。
  if (SetWindowCloaked(true)) {
    ::ShowWindow(window, SW_SHOW);
  }
}

void FlutterWindow::RevealCloaked() {
  HWND window = GetHandle();
  if (window == nullptr) {
    return;
  }
  SetWindowCloaked(false);
  if (!::IsWindowVisible(window)) {
    ::ShowWindow(window, SW_SHOW);
  }
  ::SetForegroundWindow(window);
}

void FlutterWindow::FinishShowAfterFirstFrame() {
  HWND window = GetHandle();
  if (window == nullptr) {
    return;
  }
  ::KillTimer(window, kShowFallbackTimerId);
  // 等待首帧期间用户可能又把它关到托盘：这时只解除 cloak，不能再 show。
  const bool was_visible = ::IsWindowVisible(window) != FALSE;
  SetWindowCloaked(false);
  if (was_visible) {
    ::ShowWindow(window, SW_SHOW);
    ::SetForegroundWindow(window);
  }
}

bool FlutterWindow::SetWindowCloaked(bool cloak) {
  HWND window = GetHandle();
  if (window == nullptr) {
    return false;
  }
  BOOL value = cloak ? TRUE : FALSE;
  return SUCCEEDED(::DwmSetWindowAttribute(window, DWMWA_CLOAK, &value,
                                           sizeof(value)));
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // 默认输出设备事件已由 COM 回调投递到窗口线程：此刻才能安全枚举设备并
  // 调 Flutter 通道（ADR-0036）。
  if (message == AudioOutputWatcher::kOutputLostMessage) {
    if (audio_output_watcher_ != nullptr) {
      audio_output_watcher_->HandlePlatformMessage();
    }
    return 0;
  }

  // 应用会话事件已由 COM 回调投递到窗口线程：此刻才能安全枚举会话 / 调
  // Flutter 通道（ADR-0051）。
  if (message == AudioSessionVolume::kSessionMessage) {
    if (audio_session_volume_ != nullptr) {
      audio_session_volume_->HandlePlatformMessage();
    }
    return 0;
  }

  // 恢复显示的兜底：引擎极端情况下没出帧也不能让窗口一直 cloak。
  if (message == WM_TIMER && wparam == kShowFallbackTimerId) {
    FinishShowAfterFirstFrame();
    return 0;
  }

  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  // 原生 WM_CLOSE（任务栏「关闭窗口」、外部 CloseMainWindow 等）不经过
  // nativeapi 的 SC_CLOSE 拦截。转发给 Dart 的关闭策略，否则「关闭到
  // 托盘」会被系统直接退出绕过。真正退出时 destroy_pending_ 为真，放行
  // 给默认窗口过程销毁。
  if (message == WM_CLOSE && !destroy_pending_) {
    if (window_channel_ != nullptr) {
      window_channel_->InvokeMethod("closeRequested", nullptr);
      return 0;
    }
  }

  if (message == kDestroyWindowMessage) {
    ::DestroyWindow(hwnd);
    return 0;
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}

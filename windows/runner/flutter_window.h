#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>

#include "audio_output_watcher.h"
#include "audio_session_volume.h"
#include "win32_window.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

  // 真正退出：Dart 的 WindowChrome.quit() 走通道调用。原生投递销毁消息，
  // 避免在平台通道回调里同步销毁引擎。
  void RequestDestroy();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // 窗口显示通道：Dart 侧 `window_chrome_io.dart` 在托盘恢复时先 cloak，
  // ShowWindow 后等首帧光栅化再 uncloak，避免白色空窗闪一下。
  void ShowAfterFirstFrame(
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
  void ShowCloaked();
  void RevealCloaked();
  void FinishShowAfterFirstFrame();
  bool SetWindowCloaked(bool cloak);
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      window_channel_;

  // 桌面输出丢失（Windows 默认 render 设备被移除 / 禁用）：
  // Dart 侧 `desktop_audio_output_port_io.dart` 监听 `outputLost`。
  std::unique_ptr<AudioOutputWatcher> audio_output_watcher_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      audio_output_channel_;

  // 应用会话音量 / 静音同步（WASAPI ISimpleAudioVolume）：
  // Dart 侧 `desktop_audio_output_port_io.dart` 走 `app_volume` 通道。
  std::unique_ptr<AudioSessionVolume> audio_session_volume_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      app_volume_channel_;

  // 已请求真正退出：之后的 WM_CLOSE 不再转发给 Dart 关闭策略，直接交给
  // 默认窗口过程销毁，避免退出路径被「关闭到托盘」再次拦截。
  bool destroy_pending_ = false;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';

/// 桌面音频后端是否可用（media_kit / libmpv）。
bool desktopAudioAvailable = true;

/// 初始化失败原因（用于自测与 UI 提示）。
String? desktopAudioInitError;

bool _prepared = false;
bool _initialized = false;

bool get _usesMediaKit => Platform.isWindows || Platform.isLinux;

/// 首帧前的轻量准备：只注册 just_audio 后端与静态配置，不加载 libmpv。
///
/// 播放栈在首帧前会构造 `AudioPlayer`（构造函数只创建 idle 播放器，
/// 不触发原生后端 `init`），所以后端注册必须早于它；真正的
/// `MediaKit.ensureInitialized()` 会同步 `dlopen` libmpv（本机实测
/// 39–48ms），延后到首帧后（见 [initDesktopAudioIfNeeded]）。
void prepareDesktopAudioIfNeeded() {
  if (!_usesMediaKit || _prepared) return;
  _prepared = true;
  // mpv 解复用缓存上限：just_audio_media_kit 把同一个值同时设给
  // `demuxer-max-bytes` 与 `demuxer-max-back-bytes`，缺省 32 MiB 意味着
  // 一首流播曲目最多占 ~64 MiB 内存。音乐场景 8 MiB（320kbps ≈ 3.3
  // 分钟、无损 ≈ 1 分钟）已足够抗抖动，且只影响「当前流播」的内存缓冲：
  // 下载 / 下一首预取走独立 HTTP 直写磁盘，不受此值影响（见
  // docs/memory.md）。
  JustAudioMediaKit.bufferSize = 8 * 1024 * 1024;
  // Windows 音量合成器 / 音频会话的进程身份：just_audio_media_kit 用这个
  // 静态标题标记会话，默认值是插件名 "JustAudioMediaKit"，用户无法在
  // 混音器里认出 Molia。必须在创建播放器之前设置（ADR-0036）；这是进程
  // 品牌身份，不跟应用内可改的显示名联动。
  JustAudioMediaKit.title = 'Molia';
  JustAudioMediaKit.registerWith();
}

/// Windows / Linux 使用 media_kit 作为 just_audio 的后端。
///
/// Linux 需要系统提供 libmpv（如 `pacman -S mpv` / `apt install libmpv-dev`）；
/// 缺失时不阻塞启动，但本地播放功能不可用。
///
/// macOS 走 just_audio 自带的 AVPlayer 实现（`just_audio` 的 darwin 平台声明
/// 包含 macOS）：不引 `media_kit_libs_macos_audio`，也不装 libmpv。取链请求头
/// 由 `UriAudioSource` 经 `AVURLAssetHTTPHeaderFieldsKey` 透传（B 站直链的
/// Referer / UA 仍有效，见 `docs/media_kit_native_libs.md`）。
///
/// 在首帧提交后的下一事件循环里调用（`app_bootstrap.dart`）：首帧前只需要后端已注册
/// （[prepareDesktopAudioIfNeeded]），恢复会话是纯 Dart 展示态、不会触发
/// 原生播放器 `init`；libmpv 的同步 `dlopen` 因此不占首帧关键路径。
void initDesktopAudioIfNeeded() {
  if (!_usesMediaKit) return;
  prepareDesktopAudioIfNeeded();
  if (_initialized) return;
  _initialized = true;
  try {
    JustAudioMediaKit.ensureInitialized();
    desktopAudioAvailable = true;
    desktopAudioInitError = null;
  } catch (e) {
    desktopAudioAvailable = false;
    desktopAudioInitError = e.toString();
    debugPrint('[Molia] media_kit 初始化失败: $e');
  }
}

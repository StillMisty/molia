/// 系统媒体会话初始化入口：装配后端 / handler，并在首帧门存在时异步激活。
///
/// 拆出 `local_audio_handler.dart`：控制器的状态映射与测试都留在原文件，
/// 这里只放平台后端的创建与生命周期时序。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../app/bootstrap/startup_trace.dart';
import '../services/artwork/artwork_cache.dart';
import '../services/covers/cover_resolution.dart';
import 'local_audio_handler.dart';
import 'local_playback_service.dart';
import 'media_session_backend_factory.dart';
import 'media_session_copy.dart';
import 'media_session_copy_source.dart';
import 'media_session_read_model.dart';
import 'playback_commands.dart';

/// 初始化系统媒体会话（后台播放 + 通知栏/锁屏/耳机键/媒体浮层）。
///
/// 平台不支持或初始化失败时返回 null，播放功能降级为应用内播放，
/// 不阻塞启动。调用点应在 `runApp` 之前（Android / Windows 的媒体会话
/// 需要尽早接管冷启动时的媒体键事件）。
///
/// [commands] 是播放写入口（组合根注入 `PlaybackSessionCoordinator`）：
/// handler 只把系统动作翻译成命令，恢复态路由与落盘时机都由命令面负责。
/// [copy] 是界面文案来源（默认跟随全局语言）；handler 不读全局 locale。
/// [artworkBlocked] 为省流模式封面网关；[artworkCache] 为组合根注入的唯一
/// 封面缓存（带 UA + Referer 落到本地文件后补发，未命中回落远程 URL）。
///
/// [activationGate] 非空时（Android 等首帧；Linux 用已完成 Future 立即
/// 后台激活）：先返回 handler，动作流 / 服务激活在后台推进；
/// `wasStartedInBackground` 仍按原语义立即判定，后台无界面冷启动不等待首帧门。
Future<LocalAudioHandler?> initSystemMediaSession(
  LocalPlaybackService service, {
  required PlaybackCommandPort commands,
  ValueListenable<MediaSessionCopy>? copy,
  bool Function()? artworkBlocked,
  CoverResolver? coverResolver,
  ArtworkCache? artworkCache,
  Future<void>? activationGate,
}) async {
  if (!isSystemMediaSessionSupported) {
    return null;
  }
  try {
    final backend = createSystemMediaSessionBackend();
    if (backend == null) return null;
    final buildWatch = Stopwatch()..start();
    final handler = LocalAudioHandler(
      LocalPlaybackMediaSessionReadModel(service),
      commands: commands,
      copy: copy ?? LocalizedMediaSessionCopy(),
      backend: backend,
      artworkBlocked: artworkBlocked,
      coverResolver: coverResolver,
      artworkCache: artworkCache,
      activationGate: activationGate,
    );
    markStartupStep('sub.mediaSession.build', buildWatch);
    final activateWatch = Stopwatch()..start();
    if (activationGate == null) {
      await handler.activate();
      markStartupStep('sub.mediaSession.activate（handler）', activateWatch);
      return handler;
    }
    // 不等待平台媒体会话激活（Media3 服务创建 / MPRIS D-Bus 往返）：
    // 动作流订阅、启动后台判定和服务激活在后台推进，不阻塞 runApp / 首帧。
    unawaited(
      handler
          .activate()
          .then(
            (_) => markStartupStep(
              'sub.mediaSession.activate（handler）',
              activateWatch,
            ),
          )
          .catchError((Object e, StackTrace stackTrace) {
            markStartupStep(
              'sub.mediaSession.activate（handler）',
              activateWatch,
            );
            debugPrint('[Molia] 系统媒体会话延迟激活失败（继续应用内播放）: $e');
          }),
    );
    return handler;
  } catch (e) {
    debugPrint('[Molia] 系统媒体会话初始化失败，降级为应用内播放: $e');
    return null;
  }
}

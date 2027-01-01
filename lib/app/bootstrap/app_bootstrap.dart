/// 组合根入口：只按顺序调用各阶段，不在本文件持有子系统细节。
///
/// 阶段顺序即启动顺序（见 docs/architecture.md §1）：
/// 平台装配 → 核心栈 → 功能栈 → 尾部栈（含观察者 / 同步 / 更新 / 生命周期）
/// → 读引导标记 → runApp → 首帧回调。所有 `molia.startup` 阶段名保持不变，
/// 便于启动回归对比。
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../playback/desktop_audio_init.dart';
import '../../services/onboarding_store.dart';
import '../../services/playback_session_store.dart';
import '../../services/window/window_chrome.dart';
import '../perf/data_path_scenario.dart';
import '../perf/frame_stats.dart';
import 'app_dependencies.dart';
import 'app_runtime.dart';
import 'build_aux_stacks.dart';
import 'build_core_stacks.dart';
import 'build_feature_stacks.dart';
import 'platform_bootstrap.dart';
import 'post_frame_init.dart';
import 'root_widget.dart';
import 'runtime_providers.dart';
import 'runtime_wiring.dart';
import 'startup_trace.dart';

/// 启动 Molia：平台装配 → 各栈按序构建 → runApp → 首帧收尾。
Future<void> runMoliaApp() async {
  // 恢复会话与偏好 / 栈装配并行预取（Android 生产走短命 isolate 读 SQLite，
  // 不占 UI isolate；未启用恢复时首帧也不等它）。
  PlaybackSessionStore.startStartupPrefetch();
  // 引导标记只决定首帧挂引导还是正常壳层；与平台装配 / 栈构建并行读取，
  // 首帧前 await 一次即可（失败按未完成处理）。
  final onboardingFuture = OnboardingStore().isCompleted();
  final platform = await bootstrapPlatform();
  final core = await buildCoreStacks(platform: platform);
  // Riverpod 容器在功能栈之前创建：主题 / 导航等状态 provider 由容器持有，
  // 组合根只注入启动阶段产出的基础依赖；功能栈通过容器读取同一实例。
  // 登记表是可变对象：核心栈先登记，功能栈 / 尾部栈完成后继续补登记。
  final runtime = AppRuntime();
  wireCoreRuntime(runtime, core);
  final container = ProviderContainer(
    overrides: [
      appRuntimeProvider.overrideWithValue(runtime),
      settingsRegistryProvider.overrideWithValue(core.catalog.settings),
    ],
  );
  final features = await buildFeatureStacks(
    platform: platform,
    core: core,
    container: container,
  );
  wireFeatureRuntime(runtime, features);
  final aux = await buildAuxStacks(
    platform: platform,
    core: core,
    features: features,
    container: container,
  );
  wireAuxRuntime(runtime, platform: platform, aux: aux);
  final dependencies = AppDependencies(
    platform: platform,
    core: core,
    features: features,
    aux: aux,
    container: container,
  );

  // 窗口 chrome 与上面各栈装配并行；runApp 前确保就绪（隐藏标题栏 / 恢复
  // 几何必须在首帧显示前落位），此时通常早已完成，只剩零等待。
  await platform.windowChromeReady;
  markStartupStep('窗口就绪', platform.startup);
  final onboardingCompleted = await onboardingFuture;
  runApp(
    buildRootWidget(
      dependencies: dependencies,
      onboardingCompleted: onboardingCompleted,
    ),
  );

  // 首帧：先亮窗口（内容已画好，用户不再盯空白窗），再做启动尾巴
  // （托盘落地 + 更新准备/自动检查 + 同步启动 + 音源初始化）。
  WidgetsBinding.instance.addPostFrameCallback((_) {
    platform.revealFallback.cancel();
    platform.diagnostics.logSink.resume();
    markStartupStep('首帧', platform.startup);
    FrameStats.instance.reportNow('first-frame');
    platform.markFirstFrame();
    unawaited(WindowChrome.show());
    startMainDatabaseAfterFirstFrame();
    // 诊断历史恢复 / 会话前台标记不参与首帧内容：首帧后再读偏好与包信息。
    unawaited(platform.diagnostics.service.initialize());
    initAfterFirstFrame(
      catalog: core.catalog,
      local: core.local,
      library: core.library,
      scrobble: core.scrobble,
      desktop: features.desktop,
      ai: features.ai,
      update: aux.update,
      sync: aux.sync,
    );
    // 数据链路体检（仅 MOLIA_PERF_SCENARIO_DATA=true 的专用构建；正常包
    // 在编译期折叠为一次 return）。
    unawaited(
      runDataPathScenario(
        catalog: core.catalog,
        playback: core.playback,
        lyrics: features.lyrics,
      ),
    );
    // 首帧已提交后再跑同步原生初始化（libmpv dlopen ~40ms、Linux 窗口图标
    // ~20ms）：首帧前只注册后端（idle 播放器不触发原生 init），这两步用
    // Timer.run 放到下一事件循环，既不占首帧前的装配等待，也不在
    // post-frame 回调里阻断首帧提交；用户真正点播放前已经就绪。
    Timer.run(() {
      final desktopAudioWatch = Stopwatch()..start();
      initDesktopAudioIfNeeded();
      markStartupStep('sub.desktopAudio.init（首帧后）', desktopAudioWatch);
      unawaited(WindowChrome.applyPlatformIconAfterFirstFrame());
    });
  });
}

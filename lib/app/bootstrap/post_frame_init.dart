/// 首帧之后的启动尾巴：桌面外壳（托盘 + 任务栏按钮）落地 + 更新准备/自动检查
/// + 音源初始化与同步启动（两者互不依赖，并行推进）+ 首轮同步。
///
/// 为什么留到首帧：托盘图标资源此时可读；更新读包信息/偏好、调度器电量/
/// 网络探针都不参与首帧内容（见各自 start 的注释）；音源脚本加载与更新检查
/// 同理；同步传输启动要过局域网权限门（Android 系统对话框）并绑套接字，
/// 早于首帧会让窗口等一个用户看不见的对话框。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import 'ai_stack.dart';
import 'catalog_stack.dart';
import 'desktop_stack.dart';
import 'library_stack.dart';
import 'local_data_stack.dart';
import 'scrobble_stack.dart';
import 'startup_trace.dart';
import 'sync_stack.dart';
import 'update_stack.dart';

/// 在 `WidgetsBinding.instance.addPostFrameCallback` 内调用一次。
void initAfterFirstFrame({
  required CatalogStack catalog,
  required LocalDataStack local,
  required LibraryStack library,
  required ScrobbleStack scrobble,
  required DesktopStack desktop,
  required AiStack ai,
  required UpdateStack update,
  required SyncStack sync,
}) {
  // 托盘与 Windows 任务栏按钮在首帧后创建：此时图标资源可读，且不占启动
  // 关键路径。宿主探测预热：关闭策略首次触发时直接读缓存结果（并留下启动日志）。
  desktop.initDesktopSurfaces();
  // 凭据库（B 站账号等）不在首帧前开第二个 SQLite isolate；字幕 / 歌词
  // 消费方经 `BiliSession.ready` 等这次读取完成。
  _runStartupStep('biliAccount.init', catalog.biliAccount.init);

  // AI 配置 / 听歌同步凭据都在本机凭据库（明文 SQLite）：首帧后读；
  // 页面直接打开时也会再调一次（幂等）。
  final aiWatch = Stopwatch()..start();
  _runStartupStep(
    'ai.djProvider.init',
    ai.djProvider.init,
    onFinally: () => markStartupStep('sub.ai.init（首帧后）', aiWatch),
  );
  final scrobbleWatch = Stopwatch()..start();
  _runStartupStep(
    'scrobble.service.init',
    scrobble.service.init,
    onFinally: () => markStartupStep('sub.scrobble.init（首帧后）', scrobbleWatch),
  );

  // 首帧后的本地数据尾巴：省流网络探测 / 下载记录加载 / 音频缓存维护。
  // 这几项都要过平台通道或磁盘，继续留在 runApp 前会把首帧整体推后。
  final dataSaverWatch = Stopwatch()..start();
  _runStartupStep(
    'dataSaver.startMonitoring',
    local.dataSaver.startMonitoring,
    onFinally: () =>
        markStartupStep('sub.dataSaver.monitor（首帧后）', dataSaverWatch),
  );
  final downloadWatch = Stopwatch()..start();
  // 下载初始化 / 封面裁剪 / 首帧后文件夹扫描彼此独立：任一失败只记日志，
  // 后续步骤仍继续，不能因一个可选子系统把尾巴整段截断。
  unawaited(() async {
    await _runStep('downloadService.init', local.downloadService.init);
    await _runStep(
      'localCoverSweep.sweepIfNeeded',
      local.localCoverSweep.sweepIfNeeded,
    );
    await _runStep(
      'localLibrary.startAfterFirstFrame',
      local.localLibrary.startAfterFirstFrame,
    );
    markStartupStep('sub.downloadService.init（首帧后）', downloadWatch);
  }());
  // 半成品清扫只可能清理本进程启动前的残留；放在首帧后不影响下载语义。
  // 清扫同时以目录对账缓存目录：登记旧版本遗留完整文件、移除缺失 /
  // 崩溃遗留的 writing 条目，并通知本地歌曲与本地数据刷新。
  _runStartupStep(
    'cacheService.cleanupAudioPartials',
    local.cacheService.cleanupAudioPartials,
  );
  // 自定义封面索引的逐文件存在性裁剪（首帧前只读了索引）。
  _runStartupStep(
    'customCovers.pruneMissingFiles',
    local.customCovers.pruneMissingFiles,
  );
  // 旧版歌词 prefs 键清理：逐键删除在桌面会反复重写整份偏好文件，首帧后
  // 再执行；没有旧键时只是一次 getKeys 扫描。
  final lyricsPrefsWatch = Stopwatch()..start();
  _runStartupStep(
    'lyricsCache.cleanupLegacyPreferences',
    local.lyricsCache.cleanupLegacyPreferences,
    onFinally: () =>
        markStartupStep('sub.lyricsPrefsCleanup（首帧后）', lyricsPrefsWatch),
  );

  // 设备本地缓存索引：只做最小装载，让收藏页「本地歌曲」退出加载态。
  // 启动不再读历史 / 扫缓存做隐性扫描；旧版本缓存 / 进程被杀丢失的完成
  // 事件由用户在合集 ⋮ 菜单显式「核对本地缓存」补入。
  _runStartupStep('localCacheIndex.init', local.localCacheIndex.init);

  // 资料库启动尾巴：全库最大戳种子 → 统计收尾/裁剪
  // （`startLibraryAfterFirstFrame` 内部会等种子完成再跑统计维护）。
  startLibraryAfterFirstFrame(library);

  // 更新：包信息 / 偏好 / 平台信息在这里读（start 完成前不动更新状态；
  // 设置页此刻也还没机会被打开），读完才启动自动检查——开关与节流都来自
  // 偏好，必须排在 start 之后。可选子系统：初始化失败只记日志。
  final updateWatch = Stopwatch()..start();
  unawaited(() async {
    await _runStep('update.provider.start', update.provider.start);
    await _runStep('update.coordinator.start', update.coordinator.start);
    markStartupStep('sub.update.start/check（首帧后）', updateWatch);
  }());

  // 同步：引擎 init + 调度器启动（电量/网络探针）→ 音源
  // 初始化（音源仓库就绪后脚本适配器才能工作）→ 传输先起（状态面立刻可见）、
  // 再跑首轮；首轮同样受调度器等级约束：省电 / 移动数据暂停时不跑，
  // 移动数据下只同步小类别。
  //
  // 音源初始化只依赖本地脚本仓库，不依赖同步身份 / 口令：搜索与播放入口
  // 要尽快可用，不能被凭据库 / 电池 / 网络探针串在后面。同步仍等戳种子，
  // 传输 / 首轮在音源与同步都就绪后起。
  unawaited(() async {
    final sourceWatch = Stopwatch()..start();
    final sourceReady =
        _runStep('sourceManager.init', catalog.sourceManager.init).whenComplete(
          () => markStartupStep('sub.sourceManager.init（首帧后）', sourceWatch),
        );
    final syncWatch = Stopwatch()..start();
    final syncReady = () async {
      // 同步应用/导出会补 syncId 并取版本戳；先等首帧后的种子完成，避免
      // 在种子前取号（也避免在 DB 事务里等一个还没开始的查询）。
      try {
        await library.syncState.stampSeedReady;
        await startSync(sync);
      } catch (e, stackTrace) {
        debugPrint('[Molia] 同步启动失败（继续启动）: $e\n$stackTrace');
      }
    }().whenComplete(() => markStartupStep('sub.sync.start（首帧后）', syncWatch));
    await Future.wait([sourceReady, syncReady]);
    _runStartupStep('sync.startTransports', sync.provider.startTransports);
    _runStartupStep('sync.startupSync', sync.provider.startupSync);
  }());
}

/// 捕获单个异步步骤的失败并记录日志，保证调用方不会产生未处理异常。
Future<void> _runStep(String label, Future<void> Function() action) async {
  try {
    await action();
  } catch (e, stackTrace) {
    debugPrint('[Molia] $label 失败（继续启动）: $e\n$stackTrace');
  }
}

void _runStartupStep(
  String label,
  Future<void> Function() action, {
  void Function()? onFinally,
}) {
  unawaited(() async {
    try {
      await _runStep(label, action);
    } finally {
      onFinally?.call();
    }
  }());
}

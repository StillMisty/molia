/// 应用与音源更新的自动检查调度：启动时各检查一次，发现更新后发一条
/// 合并提示。
///
/// 为什么独立于 `UpdateProvider`：provider 只编排「检查 → 下载 → 安装」的
/// 应用更新状态机；音源脚本检查与弹窗去重是另一条横切流程，混进去会让
/// 状态机多出与本机安装无关的分支。这里只经 [UpdateCheckHooks] 读两类
/// 偏好并触发检查，不感知 UI 或安装细节。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../domain/models/app_release.dart';
import '../../domain/models/source_script.dart';
import '../../domain/models/update_check_notice.dart';

/// 一个更新域的自动检查策略（应用 / 音源各一份）。
@immutable
class UpdateCheckPolicy {
  const UpdateCheckPolicy({required this.onStartup});

  /// 每次启动时检查。
  final bool onStartup;
}

/// 调度器读取的外部状态与检查入口（组合根接到 `UpdateProvider` 与
/// `SourceManager`；测试直接给假实现）。
class UpdateCheckHooks {
  const UpdateCheckHooks({
    required this.appPolicy,
    required this.sourcePolicy,
    required this.checkApp,
    required this.checkSources,
    this.sourceSettingsReady,
  });

  /// 应用更新的自动检查策略。
  final UpdateCheckPolicy Function() appPolicy;

  /// 音源脚本的自动检查策略。
  final UpdateCheckPolicy Function() sourcePolicy;

  /// 静默检查应用更新；返回刚发现的发布，无更新 / 失败为 null。
  final Future<AppRelease?> Function() checkApp;

  /// 批量检查音源脚本；失败由实现自行吞掉或由调度器兜底。
  final Future<List<SourceScriptUpdate>> Function() checkSources;

  /// 音源更新偏好加载完成（启动检查前等它，避免用默认值判断策略）。
  final Future<void> Function()? sourceSettingsReady;
}

enum _CheckDomain { app, sources }

typedef _DomainOutcome = ({
  AppRelease? appRelease,
  List<SourceScriptUpdate> sourceUpdates,
});

/// 启动时自动检查调度器（每进程一个）。
class UpdateCheckCoordinator {
  UpdateCheckCoordinator({required this.hooks});

  final UpdateCheckHooks hooks;

  /// 启动检查发现更新后的待展示数据；UI 展示完置空。
  final ValueNotifier<UpdateCheckNotice?> notice = ValueNotifier(null);

  bool _started = false;
  bool _appRunning = false;
  bool _sourceRunning = false;

  /// 启动一次：等音源偏好就绪后按两套策略决定是否立即检查。应用与音源
  /// 同时开启时合并成同一条提示。
  Future<void> start() async {
    if (_started) return;
    _started = true;
    try {
      await hooks.sourceSettingsReady?.call();
    } catch (e) {
      debugPrint('[UpdateCheck] 等待音源更新偏好失败: $e');
    }
    final due = _dueDomains();
    if (due.isNotEmpty) {
      await _runDomains(due);
    }
  }

  Future<void> _runDomains(Set<_CheckDomain> domains) async {
    final futures = <Future<_DomainOutcome>>[];
    if (domains.contains(_CheckDomain.app) && !_appRunning) {
      futures.add(_runApp());
    }
    if (domains.contains(_CheckDomain.sources) && !_sourceRunning) {
      futures.add(_runSources());
    }
    if (futures.isEmpty) return;
    final results = await Future.wait(futures);
    AppRelease? appRelease;
    final sourceUpdates = <SourceScriptUpdate>[];
    for (final result in results) {
      appRelease ??= result.appRelease;
      sourceUpdates.addAll(result.sourceUpdates);
    }
    // 本轮全部完成后再写一次：应用与音源同时发现更新时只有一条提示。
    if (appRelease != null || sourceUpdates.isNotEmpty) {
      _publish(appRelease: appRelease, sourceUpdates: sourceUpdates);
    }
  }

  Future<_DomainOutcome> _runApp() async {
    _appRunning = true;
    try {
      return (
        appRelease: await _checkAppSafely(),
        sourceUpdates: const <SourceScriptUpdate>[],
      );
    } finally {
      _appRunning = false;
    }
  }

  Future<_DomainOutcome> _runSources() async {
    _sourceRunning = true;
    try {
      return (appRelease: null, sourceUpdates: await _checkSourcesSafely());
    } finally {
      _sourceRunning = false;
    }
  }

  Future<AppRelease?> _checkAppSafely() async {
    try {
      return await hooks.checkApp();
    } catch (e) {
      debugPrint('[UpdateCheck] 应用更新检查失败: $e');
      return null;
    }
  }

  Future<List<SourceScriptUpdate>> _checkSourcesSafely() async {
    try {
      return await hooks.checkSources();
    } catch (e) {
      debugPrint('[UpdateCheck] 音源更新检查失败: $e');
      return const [];
    }
  }

  Set<_CheckDomain> _dueDomains() {
    final due = <_CheckDomain>{};
    if (hooks.appPolicy().onStartup) due.add(_CheckDomain.app);
    if (hooks.sourcePolicy().onStartup) due.add(_CheckDomain.sources);
    return due;
  }

  /// 把新结果并入当前待展示内容：一个域的提示不会覆盖另一个域尚未展示的
  /// 提示，脚本按 id 去重（同一脚本以最新结果为准）。
  void _publish({
    AppRelease? appRelease,
    List<SourceScriptUpdate>? sourceUpdates,
  }) {
    final current = notice.value;
    final merged = <String, SourceScriptUpdate>{};
    for (final update
        in current?.sourceUpdates ?? const <SourceScriptUpdate>[]) {
      merged[update.id] = update;
    }
    for (final update in sourceUpdates ?? const <SourceScriptUpdate>[]) {
      merged[update.id] = update;
    }
    final next = UpdateCheckNotice(
      appRelease: appRelease ?? current?.appRelease,
      sourceUpdates: List.unmodifiable(merged.values),
    );
    if (next.isEmpty) return;
    notice.value = next;
  }

  /// 标记 [shown] 已经展示：移除其中的应用 / 脚本更新，保留弹窗期间新到的
  /// 内容。应用按 `version + build`、脚本按 `id + latestVersion` 判定，
  /// 重新检查得到的等价对象不会再次提示。
  void acknowledgeNotice(UpdateCheckNotice shown) {
    final current = notice.value;
    if (current == null) return;
    final currentApp = current.appRelease;
    final shownApp = shown.appRelease;
    final keepApp =
        currentApp != null &&
        !(shownApp != null && _sameAppRelease(currentApp, shownApp));
    final shownSources = {
      for (final update in shown.sourceUpdates)
        (update.id, update.latestVersion),
    };
    final remainingSources = [
      for (final update in current.sourceUpdates)
        if (!shownSources.contains((update.id, update.latestVersion))) update,
    ];
    final appUnchanged = keepApp == (currentApp != null);
    if (appUnchanged &&
        remainingSources.length == current.sourceUpdates.length) {
      return;
    }
    if (!keepApp && remainingSources.isEmpty) {
      notice.value = null;
      return;
    }
    notice.value = UpdateCheckNotice(
      appRelease: keepApp ? currentApp : null,
      sourceUpdates: List.unmodifiable(remainingSources),
    );
  }

  bool _sameAppRelease(AppRelease a, AppRelease b) =>
      a.version == b.version && a.build == b.build;

  void dispose() {
    notice.dispose();
  }
}

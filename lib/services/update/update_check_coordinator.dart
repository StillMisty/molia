/// 应用与音源更新的自动检查调度：启动时 / 每日各一次，发现更新后发一条
/// 合并提示。
///
/// 为什么独立于 `UpdateProvider`：provider 只编排「检查 → 下载 → 安装」的
/// 应用更新状态机；音源脚本检查、每日节流与弹窗去重是另一条横切流程，
/// 混进去会让状态机多出与本机安装无关的分支。这里只经 [UpdateCheckHooks]
/// 读两类偏好并触发检查，不感知 UI 或安装细节。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../domain/models/app_release.dart';
import '../../domain/models/source_script.dart';
import '../../domain/models/update_check_notice.dart';

/// 一个更新域的自动检查策略（应用 / 音源各一份）。
@immutable
class UpdateCheckPolicy {
  const UpdateCheckPolicy({
    required this.onStartup,
    required this.daily,
    required this.lastCheckedAt,
  });

  /// 每次启动都检查（不受 [lastCheckedAt] 影响）。
  final bool onStartup;

  /// 两次检查之间至少间隔 24h。
  final bool daily;

  /// 上次检查时间（来自持久化偏好）；null 表示还没检查过。
  final DateTime? lastCheckedAt;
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
    this.settingsListenable,
  });

  /// 应用更新的自动检查策略。
  final UpdateCheckPolicy Function() appPolicy;

  /// 音源脚本的自动检查策略。
  final UpdateCheckPolicy Function() sourcePolicy;

  /// 静默检查应用更新；返回刚发现的发布，无更新 / 失败为 null。
  final Future<AppRelease?> Function() checkApp;

  /// 批量检查音源脚本；失败由实现自行吞掉或由调度器兜底。
  final Future<List<SourceScriptUpdate>> Function() checkSources;

  /// 音源更新偏好加载完成（启动检查前等它，避免用默认值排期）。
  final Future<void> Function()? sourceSettingsReady;

  /// 任一类偏好变化（开关 / 上次检查时间）触发重新排期。
  final Listenable? settingsListenable;
}

enum _CheckDomain { app, sources }

typedef _DomainOutcome = ({
  AppRelease? appRelease,
  List<SourceScriptUpdate> sourceUpdates,
});

/// 自动检查调度器（每进程一个）。
class UpdateCheckCoordinator {
  UpdateCheckCoordinator({
    required this.hooks,
    DateTime Function()? now,
    this.dailyInterval = const Duration(hours: 24),
  }) : _now = now ?? DateTime.now;

  final UpdateCheckHooks hooks;
  final Duration dailyInterval;
  final DateTime Function() _now;

  /// 启动 / 每日检查发现更新后的待展示数据；UI 展示完置空。
  final ValueNotifier<UpdateCheckNotice?> notice = ValueNotifier(null);

  Timer? _dailyTimer;
  bool _started = false;
  bool _appRunning = false;
  bool _sourceRunning = false;

  /// 本进程内各域最近一次尝试时间；失败也记录，避免形成紧密重试循环。
  DateTime? _appLastAttemptAt;
  DateTime? _sourceLastAttemptAt;

  /// 启动一次：等音源偏好就绪后按两套策略决定是否立即检查，并排下一次
  /// 每日检查。应用与音源同时到期时仍合并成同一条提示。
  Future<void> start() async {
    if (_started) return;
    _started = true;
    hooks.settingsListenable?.addListener(_onSettingsChanged);
    try {
      await hooks.sourceSettingsReady?.call();
    } catch (e) {
      debugPrint('[UpdateCheck] 等待音源更新偏好失败: $e');
    }
    final due = _dueDomains(_now(), includeStartup: true);
    if (due.isNotEmpty) {
      await _runDomains(due);
      return;
    }
    _scheduleDaily();
  }

  /// 回前台补一次到期检查；后台期间 Timer 可能被系统冻结。
  ///
  /// 不等待网络：生命周期扇出不应被一次更新检查拖住。
  Future<void> handleAppResumed() async {
    final due = _dueDomains(_now(), includeStartup: false);
    if (due.isEmpty) {
      _scheduleDaily();
      return;
    }
    unawaited(_runDomains(due));
  }

  /// 偏好变化后重新排期（打开每日检查立即按到期时间排，关闭则取消）。
  void refreshSchedule() => _scheduleDaily();

  Future<void> _runDomains(Set<_CheckDomain> domains) async {
    final futures = <Future<_DomainOutcome>>[];
    if (domains.contains(_CheckDomain.app) && !_appRunning) {
      futures.add(_runApp());
    }
    if (domains.contains(_CheckDomain.sources) && !_sourceRunning) {
      futures.add(_runSources());
    }
    if (futures.isEmpty) {
      _scheduleDaily();
      return;
    }
    try {
      final results = await Future.wait(futures);
      AppRelease? appRelease;
      final sourceUpdates = <SourceScriptUpdate>[];
      for (final result in results) {
        appRelease ??= result.appRelease;
        sourceUpdates.addAll(result.sourceUpdates);
      }
      // 本轮全部完成后再写一次：应用与音源同时到期时只有一条提示。
      if (appRelease != null || sourceUpdates.isNotEmpty) {
        _publish(appRelease: appRelease, sourceUpdates: sourceUpdates);
      }
    } finally {
      _scheduleDaily();
    }
  }

  Future<_DomainOutcome> _runApp() async {
    _appRunning = true;
    _appLastAttemptAt = _now();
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
    _sourceLastAttemptAt = _now();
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

  void _onSettingsChanged() => _scheduleDaily();

  Set<_CheckDomain> _dueDomains(DateTime now, {required bool includeStartup}) {
    final due = <_CheckDomain>{};
    if (_isDue(hooks.appPolicy(), _appLastAttemptAt, now, includeStartup)) {
      due.add(_CheckDomain.app);
    }
    if (_isDue(
      hooks.sourcePolicy(),
      _sourceLastAttemptAt,
      now,
      includeStartup,
    )) {
      due.add(_CheckDomain.sources);
    }
    return due;
  }

  bool _isDue(
    UpdateCheckPolicy policy,
    DateTime? attemptAt,
    DateTime now,
    bool includeStartup,
  ) {
    if (includeStartup && policy.onStartup) return true;
    if (!policy.daily) return false;
    final base = _latest(policy.lastCheckedAt, attemptAt);
    return base == null || now.difference(base) >= dailyInterval;
  }

  DateTime? _nextDailyAt(
    UpdateCheckPolicy policy,
    DateTime? attemptAt,
    DateTime now,
  ) {
    if (!policy.daily) return null;
    final base = _latest(policy.lastCheckedAt, attemptAt);
    return base == null ? now : base.add(dailyInterval);
  }

  DateTime? _latest(DateTime? persisted, DateTime? attempt) {
    if (persisted == null) return attempt;
    if (attempt == null) return persisted;
    return persisted.isAfter(attempt) ? persisted : attempt;
  }

  void _scheduleDaily() {
    _dailyTimer?.cancel();
    _dailyTimer = null;
    final now = _now();
    DateTime? earliest;
    void consider(UpdateCheckPolicy policy, DateTime? attemptAt) {
      final due = _nextDailyAt(policy, attemptAt, now);
      if (due == null) return;
      if (earliest == null || due.isBefore(earliest!)) earliest = due;
    }

    consider(hooks.appPolicy(), _appLastAttemptAt);
    consider(hooks.sourcePolicy(), _sourceLastAttemptAt);
    if (earliest == null) return;
    final delay = earliest!.difference(now);
    _dailyTimer = Timer(delay.isNegative ? Duration.zero : delay, () {
      unawaited(_runDueDomains());
    });
  }

  Future<void> _runDueDomains() async {
    final due = _dueDomains(_now(), includeStartup: false);
    if (due.isEmpty) {
      _scheduleDaily();
      return;
    }
    await _runDomains(due);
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
    _dailyTimer?.cancel();
    hooks.settingsListenable?.removeListener(_onSettingsChanged);
    notice.dispose();
  }
}

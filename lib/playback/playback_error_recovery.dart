/// 播放失败恢复策略：失效取链缓存 → 原地重取（保留进度）→ 整首重试一次 →
/// 自动换源。
///
/// **为什么单独成模块**：重试次数、换源守卫与 provenance 只随恢复策略变化，
/// 与 UI 快照投影无关。收进这里之后，策略可以用记录型 [PlaybackCommandPort]
/// 直接测试，不必拉起 facade / 协调者 / 设置 / messenger。
///
/// 恢复过程完全静默：只有链走到终态（自动恢复耗尽 / 不适用）才回调
/// `onUnrecoverableFailure` 一次；成功恢复、切歌或错误变化时旧链静默退出。
///
/// 写入只经 [PlaybackCommandPort]（`reloadCurrentStream` / `playQueueIndex` /
/// `replaceQueueTrack`）：阶段路由与「命令返回前已提交」仍由唯一实现（会话
/// 协调者）负责，这里不持有第二个会话写入口，也不直接碰 facade。
library;

import 'dart:async';

import 'package:logging/logging.dart';

import '../data/catalog/catalog_service.dart';
import '../domain/models/diagnostics.dart'
    show HealthFailure, PlaybackAttemptPhase, PlaybackAttemptRecorder;
import '../domain/models/failure.dart';
import '../domain/models/playback.dart';
import '../domain/models/track.dart';
import '../services/diagnostics/failure_ring_buffer.dart';
import '../services/source_swap/source_swap_settings.dart';
import 'playback_commands.dart';

final _logger = Logger('molia.playback_error_recovery');

/// 自动换源解析器：在其它音源严格找回同一首歌（组合根注入）。
///
/// [excludeSourceKeys] 为已尝试来源（provenance，由 [PlaybackErrorRecovery]
/// 维护）。
typedef AutoSourceSwapResolver = Future<Track?> Function(
  Track track, {
  required Set<String> excludeSourceKeys,
});

/// 自动换源成功后同步曲目级本地数据（如自定义封面）。
typedef AutoSourceSwapTrackHook = Future<void> Function(
  Track oldTrack,
  Track newTrack,
);

/// 恢复耗尽 / 不适用时的终态回调（静默恢复成功不调用）。
///
/// 参数带发起恢复时的曲目与失败；订阅方仍须校验 live 快照仍是同一失败。
typedef PlaybackUnrecoverableCallback = void Function(
  Track track,
  SourceFailure failure,
);

/// 读取当前真实播放快照（重试后判定 / 换源前复查当前曲目）。
typedef PlaybackSnapshotReader = PlaybackSnapshot Function();

/// 一条恢复链的绑定身份：发起时的曲目、失败与代次令牌。
///
/// 每次 await 用代次 + live 快照复核；切歌 / 错误变化 / 新链取代后旧链静默退出。
class _RecoveryRun {
  _RecoveryRun({
    required this.generation,
    required this.track,
    required this.failure,
    required this.failureKey,
  }) : uri = track.id.uri;

  final int generation;
  final Track track;
  final SourceFailure failure;
  final String failureKey;
  final String uri;
}

/// 播放失败恢复：同一曲目按「原地重取 → 整首重试 → 跨源严格找回」逐级升级。
///
/// 状态（已重取 / 已重试曲目、已尝试来源、并发换源集合）与播放器生命周期
/// 一致，由组合根持有的 provider 创建；这里没有订阅，也不需要释放。
class PlaybackErrorRecovery {
  PlaybackErrorRecovery({
    required this._commands,
    required this._readSnapshot,
    required this._onOutcome,
    this._onUnrecoverableFailure,
    this._catalogService,
    this._autoSwapSettings,
    this._autoSwapResolver,
    this._onAutoSourceSwapped,
    this._failures,
    this._channelDisplayName,
    this._attempts,
    this.provenanceCap = 64,
  });

  final PlaybackCommandPort _commands;
  final PlaybackSnapshotReader _readSnapshot;
  final void Function(PlaybackCommandOutcome outcome) _onOutcome;

  /// 自动恢复耗尽 / 不适用时的终态回调；只在 live 仍是同一失败时调用一次。
  final PlaybackUnrecoverableCallback? _onUnrecoverableFailure;

  /// 取链缓存失效入口（播放失败时按 sourceKey 失效，下一次播放重试）。
  final CatalogService? _catalogService;

  /// 自动换源开关（设置 › 播放，默认开）；null = 关闭该能力。
  final SourceSwapSettings? _autoSwapSettings;

  /// 自动换源解析器（组合根注入 `AutoSourceSwapService.findMatch`）。
  final AutoSourceSwapResolver? _autoSwapResolver;

  /// 自动换源成功后的本地数据钩子（自定义封面跟随）。
  final AutoSourceSwapTrackHook? _onAutoSourceSwapped;

  /// 最近失败记录（类型化，不含 message / 响应正文）。
  final FailureRecorder? _failures;
  final String Function(String sourceKey)? _channelDisplayName;

  /// 恢复链的本次运行记录（阶段 / 渠道 / 成败；不含标题、payload、URL）。
  final PlaybackAttemptRecorder? _attempts;

  /// provenance 的条目上限：每个曲目一条已尝试来源集合，防止长期泄漏。
  final int provenanceCap;

  /// 已原地重新取链过的曲目 key（第一步每首只做一次）。
  String? _reloadedTrackKey;

  /// 已整首重试过的曲目 key（第二步每首只做一次，避免失败循环）。
  String? _retriedTrackKey;

  /// 最近一帧快照对应的曲目 uri：切歌（离开再回来）时重置逐曲守卫。
  String? _observedTrackUri;

  /// 当前在途恢复链与代次令牌：同一时刻只有一条链作用于 live 当前曲目。
  _RecoveryRun? _activeRun;
  int _generation = 0;

  /// 已到终态的失败身份（`uri|kind|l10nKey|retryable|message`）。
  ///
  /// 重复相同失败快照不再重搜 / 重通知；错误清空或 resetRetryGuard 后释放。
  String? _terminalFailureKey;

  /// 每个曲目 uri 的**已尝试来源**（含种子源；换源后的候选继承并追加自身
  /// 来源），级联每个来源至多一次、有界；cap 防止长期泄漏。
  final Map<String, Set<String>> _triedSources = {};

  /// 正在自动换源的曲目 uri（防并发重复触发）。
  final Set<String> _swapping = {};

  /// 上一次已写入最近失败的曲目 + 失败身份；同一错误反复通知只记一次。
  String? _lastRecordedFailure;

  /// 处理一帧失败快照：记录失败 → 失效失败曲目取链缓存 → 单条恢复链逐级升级
  /// （原地重取 → 整首重试 → 自动换源）→ 耗尽时终态回调一次。
  ///
  /// 同一曲目 key 每级只做一次（[_reloadedTrackKey] / [_retriedTrackKey] 守卫），
  /// 失败不缓存，下一次播放自然会重新取链，不会形成失败循环。整条链用
  /// [_activeRun] 与代次令牌守卫生命周期：只有链结束 / 被取代才释放，避免
  /// 内层 finally 提前放锁导致并发重入；每个 await 后复核 live 仍为同一曲目
  /// 与同一失败，用户切歌或错误变化时旧链静默退出。
  void onPlaybackError(PlaybackSnapshot snapshot) {
    final failure = snapshot.error;
    final track = snapshot.current;
    final trackUri = track?.id.uri;
    // 切歌即新的失败上下文：上一首的“已重取 / 已重试”守卫不能带到另一首，
    // 也不能在切走又切回同一首时继续压住恢复。
    if (trackUri != _observedTrackUri) {
      _observedTrackUri = trackUri;
      _reloadedTrackKey = null;
      _retriedTrackKey = null;
      _terminalFailureKey = null;
    }
    if (failure == null || track == null) {
      _lastRecordedFailure = null;
      _terminalFailureKey = null;
      // 错误清空且装载已结束（成功起播 / 暂停驻留）才代表这一轮恢复结束，
      // 重置逐曲守卫，下一次瞬时失败仍从原地重取开始；装载中（isLoading）
      // 的短暂 error=null 不能重置，否则恢复链命令内部清错误会造成循环。
      if (track == null || !snapshot.isLoading) {
        _reloadedTrackKey = null;
        _retriedTrackKey = null;
      }
      final active = _activeRun;
      if (active != null && (track == null || active.uri != track.id.uri)) {
        _cancelActiveRun();
      }
      return;
    }
    if (snapshot.currentIndex < 0) return;

    final failureKey = _failureKeyOf(track, failure);

    // 失败即记录一次最近失败（类型化，去重按失败身份；不因终态提示被抑制）。
    if (failureKey != _lastRecordedFailure) {
      _lastRecordedFailure = failureKey;
      _failures?.recordFailure(
        failure: failure,
        channelKey: track.id.sourceKey,
        channelDisplayName:
            _channelDisplayName?.call(track.id.sourceKey) ?? track.id.sourceKey,
      );
    }

    // 用户 / 系统取消不是故障：不恢复、不终态回调、不提示。
    if (failure.kind == FailureKind.cancelled) {
      _cancelRunIfIdentityChanged(track, failureKey);
      return;
    }

    // 音频不可用 / 平台不支持：不碰缓存与恢复命令，直接进入终态提示一次。
    if (failure.kind == FailureKind.playback ||
        failure.kind == FailureKind.unsupported) {
      _cancelRunIfIdentityChanged(track, failureKey);
      _notifyUnrecoverable(track, failure, failureKey);
      return;
    }

    final active = _activeRun;
    if (active != null &&
        active.uri == track.id.uri &&
        active.failureKey == failureKey) {
      // 同一失败的多帧快照不并发推进恢复链。
      return;
    }
    if (_terminalFailureKey == failureKey) return;

    // 失败即失效该曲目的取链缓存（失败本身不入缓存，下次播放重新取链）。
    // 只清这一首：一条过期 URL 不应让同音源其它曲目全部重新取链。
    final catalog = _catalogService;
    if (catalog != null) {
      try {
        catalog.invalidateResolveForTrack(track);
        _recordAttempt(PlaybackAttemptPhase.invalidateCache, track);
      } catch (error) {
        _recordAttempt(
          PlaybackAttemptPhase.invalidateCache,
          track,
          failure: error,
        );
        rethrow;
      }
    }

    final run = _RecoveryRun(
      generation: ++_generation,
      track: track,
      failure: failure,
      failureKey: failureKey,
    );
    _activeRun = run;
    unawaited(_runChain(run));
  }

  /// 切换音质后允许恢复链重新开始：这是一次新的取链动作，不是同一失败的重试
  /// 循环，否则换到坏档位后连一次重试机会都没有。
  void resetRetryGuard() {
    _reloadedTrackKey = null;
    _retriedTrackKey = null;
    _terminalFailureKey = null;
    _cancelActiveRun();
  }

  void _cancelRunIfIdentityChanged(Track track, String failureKey) {
    final active = _activeRun;
    if (active != null &&
        (active.uri != track.id.uri || active.failureKey != failureKey)) {
      _cancelActiveRun();
    }
  }

  void _cancelActiveRun() {
    if (_activeRun == null) return;
    _generation++;
    _activeRun = null;
  }

  /// 唯一恢复链：原地重取 → 整首重试 → 自动换源 → 仍失败则终态回调。
  Future<void> _runChain(_RecoveryRun run) => Future<void>.microtask(() async {
    try {
      if (!_isCurrent(run)) return;
      if (_reloadedTrackKey != run.uri) {
        _reloadedTrackKey = run.uri;
        await _attemptReload(run);
        if (!_isCurrent(run)) return;
      }
      if (!_isCurrent(run)) return;
      if (_retriedTrackKey != run.uri) {
        _retriedTrackKey = run.uri;
        await _attemptRetry(run);
        if (!_isCurrent(run)) return;
      }
      if (!_isCurrent(run)) return;
      final swapped = await _tryAutoSourceSwap(run);
      if (swapped) return;
      if (!_isCurrent(run)) return;
      _notifyUnrecoverable(run.track, run.failure, run.failureKey);
    } finally {
      if (identical(_activeRun, run)) {
        _activeRun = null;
      }
    }
  });

  Future<void> _attemptReload(_RecoveryRun run) async {
    if (!_isCurrent(run)) return;
    try {
      // 重取也是会话命令：阶段路由与「返回前已提交」交给协调者。
      await _commands.reloadCurrentStream();
      _recordAttempt(PlaybackAttemptPhase.reload, run.track);
    } catch (e) {
      _recordAttempt(PlaybackAttemptPhase.reload, run.track, failure: e);
      _logger.severe('播放失败原地重取失败', e);
    }
  }

  /// 整首重试一次（从头播放，新源偏移不可假设）。
  ///
  /// 下标取 live 当前有效值而不是发起恢复时的旧下标，避免队列变更后作用错曲目。
  Future<void> _attemptRetry(_RecoveryRun run) async {
    if (!_isCurrent(run)) return;
    final live = _readSnapshot();
    if (!_matchesFailure(live, run.uri, run.failureKey)) return;
    final index = live.currentIndex;
    if (index < 0 || index >= live.queue.length) return;
    try {
      await _commands.playQueueIndex(index);
      _recordAttempt(PlaybackAttemptPhase.retry, run.track);
    } catch (e) {
      _recordAttempt(PlaybackAttemptPhase.retry, run.track, failure: e);
      _logger.severe('播放失败自动重试失败', e);
    }
  }

  bool _isCurrent(_RecoveryRun run) {
    if (run.generation != _generation || !identical(_activeRun, run)) {
      return false;
    }
    return _matchesFailure(_readSnapshot(), run.uri, run.failureKey);
  }

  bool _matchesFailure(
    PlaybackSnapshot state,
    String trackUri,
    String failureKey,
  ) {
    final current = state.current;
    final failure = state.error;
    if (current == null || failure == null) return false;
    return current.id.uri == trackUri &&
        _failureKeyOf(current, failure) == failureKey;
  }

  /// 终态回调：只在 live 快照仍是同一曲目同一失败且未通知过时调用一次。
  void _notifyUnrecoverable(
    Track track,
    SourceFailure failure,
    String failureKey,
  ) {
    if (_terminalFailureKey == failureKey) return;
    if (!_matchesFailure(_readSnapshot(), track.id.uri, failureKey)) return;
    _terminalFailureKey = failureKey;
    _onUnrecoverableFailure?.call(track, failure);
  }

  /// 自动换源：跨音源严格找回同一首并原地替换队列曲目（静默，对齐 LX）。
  ///
  /// 守卫：
  /// - 开关关闭 / 未注入解析器 / 本地文件 / cancelled·unsupported·playback
  ///   失败 → 跳过；
  /// - provenance（[_triedSources]）记录已尝试来源，候选继承后追加自身来源：
  ///   级联每个来源至多一次、必然收敛；
  /// - [_swapping] 防并发重复；调用命令前与搜索结果落地前复核对齐当前失败曲目。
  ///
  /// 返回是否成功替换了队列曲目；成功时旧失败链直接静默结束。
  Future<bool> _tryAutoSourceSwap(_RecoveryRun run) async {
    final settings = _autoSwapSettings;
    final resolver = _autoSwapResolver;
    final track = run.track;
    final failure = run.failure;
    if (settings == null || resolver == null || !settings.autoEnabled) {
      return false;
    }
    if (track.origin == TrackOrigin.localFile) return false;
    if (failure.kind == FailureKind.cancelled ||
        failure.kind == FailureKind.unsupported ||
        failure.kind == FailureKind.playback) {
      return false;
    }
    if (!_isCurrent(run)) return false;
    final uri = run.uri;
    if (!_swapping.add(uri)) return false;
    try {
      final tried = _triedSources[uri] ?? <String>{};
      tried.add(track.id.sourceKey);
      final match = await resolver(track, excludeSourceKeys: tried);
      // 搜索期间切歌 / 错误变化：结果作废，不写 provenance、不替换队列。
      if (!_isCurrent(run)) return false;
      if (match == null || match.id.uri == uri) {
        _recordAttempt(PlaybackAttemptPhase.autoSwap, track, failure: failure);
        return false;
      }
      _rememberProvenance(match.id.uri, {...tried, match.id.sourceKey});
      // 队列替换是会话命令：live 转发与「返回前已写进会话」由协调者负责。
      final outcome = await _commands.replaceQueueTrack(uri, match);
      if (outcome.hasChanges) {
        // 替换成功会改变 live 当前曲目；这里允许「仍是旧失败」或「已落到候选」，
        // 若用户已切到另一首则视为旧链失效，不再同步旧换源副作用。
        final live = _readSnapshot();
        final landedOnMatch = live.current?.id.uri == match.id.uri;
        final stillOld = _matchesFailure(live, run.uri, run.failureKey);
        if (!landedOnMatch && !stillOld) return false;
        try {
          await _onAutoSourceSwapped?.call(track, match);
        } catch (e) {
          _logger.warning('自动换源后同步本地数据失败: $e');
        }
        _recordAttempt(PlaybackAttemptPhase.autoSwap, track);
        _onOutcome(outcome);
        return true;
      }
      if (!_isCurrent(run)) return false;
      _recordAttempt(PlaybackAttemptPhase.autoSwap, track);
      _onOutcome(outcome);
      return false;
    } catch (e) {
      _recordAttempt(PlaybackAttemptPhase.autoSwap, track, failure: e);
      _logger.warning('自动换源失败: $e');
      return false;
    } finally {
      _swapping.remove(uri);
    }
  }

  /// 失败身份：曲目 + 类型化失败特征（不含响应正文之外的对象）。
  String _failureKeyOf(Track track, SourceFailure failure) =>
      '${track.id.uri}|${failure.kind.name}|${failure.l10nKey}|'
      '${failure.retryable}|${failure.message}';

  /// 记录一次恢复尝试；成功 = 命令 / 查找完成且没有异常或空结果。
  void _recordAttempt(
    PlaybackAttemptPhase phase,
    Track track, {
    Object? failure,
  }) {
    final attempts = _attempts;
    if (attempts == null) return;
    attempts.recordPlaybackAttempt(
      phase: phase,
      sourceKey: track.id.sourceKey,
      succeeded: failure == null,
      failure: failure == null
          ? null
          : HealthFailure.from(SourceFailure.from(failure)),
    );
  }

  void _rememberProvenance(String uri, Set<String> tried) {
    if (_triedSources.length >= provenanceCap) {
      _triedSources.remove(_triedSources.keys.first);
    }
    _triedSources[uri] = tried;
  }
}

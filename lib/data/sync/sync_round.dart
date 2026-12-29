/// 一轮同步的阶段编排：输入 / 每阶段产物都是显式值，阶段之间不共享可变上下文。
///
/// 为什么拆成阶段：[SyncRoundRunner.runRound] 只顺序调用六个阶段并组装报告；
/// 每个阶段返回一个结果值（[SyncRoundCollected] / [SyncRoundPulled] /
/// [SyncRoundConsumed] / [SyncRoundApplied] / [SyncRoundPublished]），下一阶段
/// 只读这些值，不读上一阶段写过的共享字段。阶段入口私有：生产与测试都只经
/// [SyncRoundRunner.runRound] 驱动，测试不能绕过「先 collect 后 apply」。
/// 同步语义（应用成功才推进游标、forced delivery、缺口二次拉取、
/// anti-entropy、入站轮、名册失败记账、报告五态）逐条由阶段实现。
library;

import 'dart:async';

import 'package:logging/logging.dart';

import '../../domain/models/device_sync.dart';
import '../../domain/ports/sync_known_store.dart';
import '../../domain/ports/sync_transport.dart';
import 'publish_ledger.dart';
import 'sync_book.dart';
import 'sync_codec_port.dart';
import 'sync_fingerprint.dart';
import 'sync_journal.dart';
import 'sync_record_pipeline.dart';
import 'sync_round_exchange.dart';
import 'sync_round_ingest.dart';
import 'sync_round_peers.dart';
import 'sync_round_report.dart';
import 'sync_round_snapshot_service.dart';
import 'sync_round_transport_executor.dart';
import 'sync_round_types.dart';
import 'sync_stamp.dart';
import 'sync_transport_runtime.dart';

export 'sync_round_report.dart' show SyncTransportAccumulator;
export 'sync_round_types.dart';

/// 一轮的编排器：拥有名册观测、发布台账与 inbound 队列。
///
/// 引擎（`SyncEngine`）只保留公共门面（调度器宿主 / 服务端语义 / 入站合流 /
/// 公告过滤）；记录层的收集 / 合并 / 登记在 [SyncRecordPipeline]（备份也走
/// 同一份实现），快照应答 / 交换计算 / 传输调用 / 报告投影各有独立模块，
/// 轮次只保留六阶段编排、传输、游标、发布台账与报告。轮次内的阶段只通过
/// 显式输入 / 结果值传递数据，跨轮缓存（快照指纹、发布台账）仍归这个长期对象。
class SyncRoundRunner {
  SyncRoundRunner({
    required SyncRoundState state,
    required this.pipeline,
    required Map<String, SyncTransport> transports,
    required this._stamps,
    this._journal,
    this._fingerprintPort,
    required this._runtime,
    required this._clock,
    Logger? logger,
  }) : _state = state,
       _transports = transports,
       _logger = logger ?? Logger('molia.sync') {
    _snapshots = SyncRoundSnapshotService(
      state: state,
      pipeline: pipeline,
      journal: _journal,
      nowMs: _nowMs,
      fingerprintOf: _fingerprintOf,
      acks: _acks,
      tombstoneRetentionMs: tombstoneRetentionMs,
    );
    _transportExecutor = SyncRoundTransportExecutor(
      transports: transports,
      state: state,
      onPeerSuccess: (deviceId, kind, peerFailures, push) =>
          _touchPeerSuccess(deviceId, kind, peerFailures, push: push),
      onPeerFailure: (deviceId, kind, peerFailures, issue, pull) =>
          _touchPeerFailure(
            deviceId,
            kind,
            peerFailures,
            issue: issue,
            pull: pull,
          ),
    );
    _ingest = SyncRoundPayloadIngest(
      state: state,
      observeVersion: _stamps.observe,
      peerOf: peerOf,
      putPeer: (deviceId, peer) => _peersById[deviceId] = peer,
      fingerprintDiffers: _fingerprintDiffers,
      antiEntropyIntervalMs: antiEntropyIntervalMs,
    );
    // 发布台账由运行时自己建立：阶段测试直接构造 runner 也不会漏门控。
    for (final entry in transports.entries) {
      _publishLedgers[entry.key] = PublishLedger(
        kind: entry.key,
        state: state,
        servesLiveSnapshot: () => entry.value.servesLiveSnapshot,
      );
    }
  }

  /// 推送时丢弃保留期外的墓碑（防止无限膨胀；保留期内复活风险可忽略）。
  static const int tombstoneRetentionMs = 90 * 24 * 60 * 60 * 1000;

  /// anti-entropy 全量兜底的节流间隔（同一对端不频繁重拉；分歧仍会被修复）。
  static const int antiEntropyIntervalMs = 10 * 60 * 1000;

  final SyncRoundState _state;

  /// 记录层的唯一实现（收集 / 合并 / 登记 / 适配器分发）；完整备份共用。
  final SyncRecordPipeline pipeline;

  final Map<String, SyncTransport> _transports;
  final SyncStampIssuer _stamps;
  final SyncJournalStore? _journal;
  final SyncCodecPort? _fingerprintPort;
  final SyncTransportRuntime _runtime;
  final DateTime Function() _clock;
  final Logger _logger;

  late final SyncRoundSnapshotService _snapshots;
  late final SyncRoundTransportExecutor _transportExecutor;
  late final SyncRoundPayloadIngest _ingest;

  /// 上轮本地视图指纹（未注入日志时用于区分「本机没有变化」）。
  String? _localFingerprint;

  /// 上一轮快照指纹与它覆盖的日志头部（空闲轮复用）。
  String? _snapshotFingerprintId;
  int? _snapshotFingerprintHead;

  /// 上一轮开始时的日志头部：与本轮头部比较即「本机有没有变化」。
  int? _localJournalHead;

  /// 每传输的发布台账。
  final Map<String, PublishLedger> _publishLedgers = {};

  /// 入站快照队列（引擎的合流计时器把载荷放进来，轮次消费）。
  final List<SyncEnvelope> _inbound = [];

  /// 在途轮次的对端失败观测：只服务 `forgetPeer` 的轮内移除，阶段经参数
  /// 拿到同一份观测，不从这里读。
  SyncRoundPeerFailures? _activePeerFailures;

  /// 上一次因配置缺失中止的原因码（成功轮清零）。
  ///
  /// 未设置口令时调度器会随生命周期反复唤醒；每轮都写一条 warning 会让
  /// 诊断日志堆满同样的记录。相同原因只告警一次，后续轮次的状态仍由
  /// `lastReport` / UI 持续暴露。
  String? _lastAbortCode;

  /// 内存名册（本轮观测优先；落库状态在 [_allPeers] 里合并进来）。
  final Map<String, SyncPeerState> _peersById = {};

  SyncEnvelope? _lastEnvelope;

  bool get incrementalEnabled => _journal != null;

  SyncEnvelope? get lastEnvelope => _lastEnvelope;

  /// 释放轮次之间可重建的收集 / 快照缓存（托盘隐藏 / 系统低内存）。
  ///
  /// [_lastEnvelope] 是上一轮外发的整份本地快照（含全部记录），记录管道的
  /// 聚合视图与适配器缓存由 [pipeline] 释放；轮次结束后它们只影响「下次少算
  /// 一遍」，置空不改变同步语义（下次 `serveSnapshot` / `collect` 会按需重建）。
  ///
  /// 在途轮次不释放：返回 false，交给下一次触发。轮内清掉会让本轮后续阶段
  /// 读不到已构建的快照 / 聚合结果，且 `serveSnapshot` 可能与本轮 collect
  /// 并发改写同一批列表。幂等：重复调用只做置空。
  bool releaseIdleCaches() {
    if (_activePeerFailures != null) return false;
    _lastEnvelope = null;
    // 适配器自己还持有上一轮记录缓存（列表 / 历史 / 统计 / 封面 base64）：
    // 只清 runner 的聚合视图不会真正释放这些列表，必须让管道统一转告持有者。
    pipeline.releaseCaches();
    return true;
  }

  Map<String, SyncTransport> get transports => _transports;

  int _nowMs() => _clock().millisecondsSinceEpoch;

  Future<String> _fingerprintOf(Map<SyncCategory, List<SyncRecord>> records) =>
      _fingerprintPort?.fingerprint(records) ??
      Future.value(syncFingerprint(records));

  // 入站队列（引擎的合流计时器与轮次共享）

  List<SyncEnvelope> get inbound => _inbound;

  void enqueueInbound(SyncEnvelope envelope) => _inbound.add(envelope);

  List<SyncEnvelope> _takeInbound() {
    final snapshot = List<SyncEnvelope>.of(_inbound);
    _inbound.clear();
    return snapshot;
  }

  void _restoreInbound(List<SyncEnvelope> envelopes) {
    _inbound.insertAll(0, envelopes);
  }

  // 服务端语义（局域网端点 / WebDAV 日志文件）

  Future<SyncEnvelope> serveJournal({required int since}) =>
      _snapshots.serveJournal(since: since, cachedSnapshot: _lastEnvelope);

  Future<SyncEnvelope> serveSnapshot() =>
      _snapshots.serveSnapshot(cachedSnapshot: _lastEnvelope);

  /// 派生状态（日志 / 已知版本登记）随新命名空间重建。
  Future<void> resetDerivedState() async {
    await _journal?.reset();
    await pipeline.resetKnown();
  }

  void dispose() {
    unawaited(_runtime.stopAll());
  }

  void forgetPeer(String deviceId) {
    if (deviceId.isEmpty) return;
    _peersById.remove(deviceId);
    _activePeerFailures?.forget(deviceId);
  }

  SyncPeerState peerOf(String deviceId) {
    final existing = _peersById[deviceId];
    if (existing != null) return existing;
    for (final peer in _state.peers) {
      if (peer.deviceId == deviceId) return peer;
    }
    return SyncPeerState(deviceId: deviceId);
  }

  Iterable<SyncPeerState> _allPeers() {
    for (final peer in _state.peers) {
      _peersById.putIfAbsent(peer.deviceId, () => peer);
    }
    return _peersById.values;
  }

  Future<List<SyncPeerState>> _roster() async {
    final journal = _journal;
    final head = journal == null ? 0 : await journal.headSeq();
    final recent = await mergeSyncRoster(
      peers: _allPeers(),
      journal: journal,
      journalHead: head,
    );
    _peersById
      ..clear()
      ..addEntries(recent.map((peer) => MapEntry(peer.deviceId, peer)));
    return recent;
  }

  Future<SyncRoundReport> runRound({
    required SyncTrigger trigger,
    required bool push,
    required bool antiEntropy,
    Set<SyncCategory>? onlyCategories,
  }) async {
    final startedAt = _nowMs();
    final request = SyncRoundRequest(
      trigger: trigger,
      push: push,
      antiEntropy: antiEntropy,
      onlyCategories: onlyCategories,
      startedAt: startedAt,
    );
    final peerFailures = SyncRoundPeerFailures();
    _activePeerFailures = peerFailures;
    try {
      final collected = await _collectStage(request);
      final pulled = await _pullStage(request, collected, peerFailures);
      final consumed = await _consumeStage(
        request,
        collected,
        pulled,
        peerFailures,
      );
      final applied = await _applyStage(request, collected, pulled, consumed);
      final published = await _publishStage(
        request,
        collected,
        applied,
        peerFailures,
      );
      final report = await _reportStage(
        request,
        collected,
        consumed,
        applied,
        published,
      );
      _lastAbortCode = null;
      _logger.fine(() => '同步一轮完成：$report');
      return report;
    } on _RoundAbort catch (abort) {
      // 用户可行动的明确状态（未设置口令）：不按内部异常处理，同一原因
      // 只告警一次（见 [_lastAbortCode]）。
      final issue = abort.issue;
      if (issue.code != _lastAbortCode) {
        _lastAbortCode = issue.code;
        _logger.warning('同步一轮未完成：$issue');
      }
      return SyncRoundReport(
        trigger: request.trigger,
        startedAt: request.startedAt,
        finishedAt: _nowMs(),
        outcome: SyncOutcome.failed,
        error: abort.issue,
      );
    } catch (e, stackTrace) {
      _logger.warning('同步一轮失败', e, stackTrace);
      return SyncRoundReport(
        trigger: request.trigger,
        startedAt: request.startedAt,
        finishedAt: _nowMs(),
        outcome: SyncOutcome.failed,
        error: SyncIssue(code: SyncIssueCode.internal, detail: '$e'),
      );
    } finally {
      _activePeerFailures = null;
    }
  }

  /// 阶段 1：口令、传输、本地视图、变更判定、名册登记基线。
  Future<SyncRoundCollected> _collectStage(SyncRoundRequest request) async {
    final passphrase = await _state.readPassphrase();
    if (passphrase == null || passphrase.trim().isEmpty) {
      throw const _RoundAbort(SyncIssue(code: SyncIssueCode.noPassphrase));
    }
    await _runtime.ensureRunning();

    final journal = _journal;
    // 日志头部在收集本地视图**之前**读取：本轮快照覆盖到的位置不会漏掉
    // 随后发生的写入（写入的 seq 必然大于它，走下一份增量）。
    final journalHead = journal == null ? 0 : await journal.headSeq();
    final categories = request.onlyCategories ?? _state.enabledCategories;
    final local = await pipeline.collect(
      categories,
      fresh: request.antiEntropy,
    );
    final localChanged = journal == null
        ? (_localFingerprint == null ||
              await _fingerprintOf(local) != _localFingerprint)
        : journalHead != _localJournalHead;

    // 传输运行状态先落进报告：入站轮不拉取，但「开关开着但没在工作」同样
    // 要可见，且「本轮有没有可用传输」的判定不依赖拉取动作。
    final accumulators = {
      for (final kind in _transports.keys)
        kind: SyncTransportAccumulator(
          kind,
          enabled: _state.enabledTransports.contains(kind),
        ),
    };
    for (final entry in _transports.entries) {
      final accumulator = accumulators[entry.key]!;
      if (!accumulator.enabled) continue;
      accumulator
        ..running = entry.value.isRunning
        ..unavailableReason = entry.value.unavailableReason;
      if (!entry.value.isRunning) {
        accumulator.error = SyncIssue(
          code: entry.value.unavailableReason ?? SyncIssueCode.startFailed,
          detail: entry.value.unavailableDetail,
        );
      }
    }
    return SyncRoundCollected(
      journalHead: journalHead,
      categories: categories,
      local: local,
      localChanged: localChanged,
      transports: accumulators,
    );
  }

  /// 阶段 2：anti-entropy 名单 + 一次拉取（入站轮不主动拉）。
  Future<SyncRoundPulled> _pullStage(
    SyncRoundRequest request,
    SyncRoundCollected collected,
    SyncRoundPeerFailures peerFailures,
  ) async {
    // 入站轮只消费收到的快照：不主动拉取任何对端。
    final inboundOnly = request.trigger == SyncTrigger.incoming;
    // 强制发现：启动 / 回前台 / 换网 / 手动轮 / 打开同步页的检查轮要
    // 广播 + 组播 + 单播；其余轮次只对已有候选单播（空闲轮 0 广播）。
    final forceDiscovery = syncRoundForcesDiscovery(request.trigger);

    // anti-entropy：对端内容指纹与本机不一致、且本机没有它的新条目时，
    // 主动取一次全量快照修复静默分歧（LWW 只保证「有新数据时收敛」）。
    final fullFor = request.antiEntropy
        ? await selectAntiEntropyPeers(
            peers: _allPeers(),
            local: collected.local,
            categories: collected.categories,
            nowMs: _nowMs(),
            antiEntropyIntervalMs: antiEntropyIntervalMs,
            tombstoneRetentionMs: tombstoneRetentionMs,
            fingerprintOf: _fingerprintOf,
          )
        : const <String>{};
    final entries = <(String, SyncEnvelope)>[];
    var pullContact = false;
    if (!inboundOnly) {
      pullContact = await _transportExecutor.pull(
        accumulators: collected.transports,
        request: SyncPullRequest(
          plan: buildSyncPullPlan(
            peers: _allPeers(),
            fullPeers: fullFor,
            forceDiscovery: forceDiscovery,
          ),
          window: request.window,
        ),
        out: entries,
        peerFailures: peerFailures,
      );
    }

    // 入站轮同样消费收到的快照；窗口缺口只对被推来「不完整窗口」的对端
    // 做定向 bootstrap，不是全量广播。
    final inboundSnapshot = _takeInbound();
    for (final envelope in inboundSnapshot) {
      entries.add(('', envelope));
    }
    return SyncRoundPulled(
      entries: entries,
      fullFor: fullFor,
      inboundSnapshot: inboundSnapshot,
      pullContact: pullContact,
    );
  }

  /// 阶段 3：消费载荷（游标 / ack / 缺口）+ 缺口二次拉取。
  Future<SyncRoundConsumed> _consumeStage(
    SyncRoundRequest request,
    SyncRoundCollected collected,
    SyncRoundPulled pulled,
    SyncRoundPeerFailures peerFailures,
  ) async {
    // 待提交的游标（应用成功后才落进名册 / ack）：apply 失败时不推进，
    // 下轮按原游标重取，避免「未落地的变更被永久跳过」。
    final remoteRecords = <SyncCategory, List<SyncRecord>>{};
    final forcedDelivery = <SyncKnownKey>{};
    final pendingCursors = <String, int>{};
    final fullPeers = await _ingest.consume(
      payloads: pulled.entries,
      remoteRecords: remoteRecords,
      forcedDelivery: forcedDelivery,
      pendingCursors: pendingCursors,
      requestedFull: pulled.fullFor,
      antiEntropy: request.antiEntropy,
      local: collected.local,
      categories: collected.categories,
      peerFailures: peerFailures,
      nowMs: _nowMs(),
    );
    var pullContact = pulled.pullContact;
    if (fullPeers.isNotEmpty) {
      // 窗口缺口（条目已被对端裁剪 / 载荷不完整）或指纹不一致：同一轮内
      // 立刻改取全量快照（幂等；最多两遍，避免无限往返）。
      final secondEntries = <(String, SyncEnvelope)>[];
      final contacted = await _transportExecutor.pull(
        accumulators: collected.transports,
        request: SyncPullRequest(
          plan: buildSyncPullPlan(peers: _allPeers(), fullPeers: fullPeers),
          window: request.window,
        ),
        out: secondEntries,
        peerFailures: peerFailures,
      );
      pullContact = pullContact || contacted;
      await _ingest.consume(
        payloads: secondEntries,
        remoteRecords: remoteRecords,
        forcedDelivery: forcedDelivery,
        pendingCursors: pendingCursors,
        requestedFull: fullPeers,
        antiEntropy: false,
        local: collected.local,
        categories: collected.categories,
        peerFailures: peerFailures,
        nowMs: _nowMs(),
      );
    }
    return SyncRoundConsumed(
      remoteRecords: remoteRecords,
      forcedDelivery: forcedDelivery,
      pendingCursors: pendingCursors,
      pullContact: pullContact,
    );
  }

  /// 阶段 4：记录管道应用 + 应用成功才提交游标。
  Future<SyncRoundApplied> _applyStage(
    SyncRoundRequest request,
    SyncRoundCollected collected,
    SyncRoundPulled pulled,
    SyncRoundConsumed consumed,
  ) async {
    var applied = 0;
    var applyFailures = 0;
    try {
      final result = await pipeline.apply(
        SyncEnvelope(
          deviceId: _state.deviceId,
          producedAt: request.startedAt,
          records: consumed.remoteRecords,
        ),
        forcedKeys: consumed.forcedDelivery,
        local: collected.local,
        categories: collected.categories,
      );
      applied = result.applied;
      applyFailures = result.applyFailures;
    } catch (e) {
      // 入站快照是对端花网络推过来的：本轮失败不能丢，放回队列下轮消费。
      _restoreInbound(pulled.inboundSnapshot);
      rethrow;
    }

    if (applyFailures > 0) {
      _restoreInbound(pulled.inboundSnapshot);
    }

    // 游标只在**全部落地成功**后提交：失败轮不推进也不 ack（对端据此不会
    // 裁掉未落地的条目），下一轮按原游标重取（幂等）。
    //
    // 这里只改内存名册：轮内的游标 / 台账 / 名册 / 登记一律不落盘，统一由
    // 引擎在 `runRound` 返回后提交一次（UI 命令与传输绑定等生命周期事件仍
    // 可即时提交），避免活跃期 4s 去抖轮反复写整份 sync_state_v2。
    if (applyFailures == 0) {
      for (final entry in consumed.pendingCursors.entries) {
        final peer = _peersById[entry.key];
        if (peer == null) continue;
        _peersById[entry.key] = peer.copyWith(cursorSeq: entry.value);
      }
    }
    return SyncRoundApplied(applied: applied, applyFailures: applyFailures);
  }

  /// 阶段 5：裁日志 + 构建本轮外发视图 + 推送。
  Future<SyncRoundPublished> _publishStage(
    SyncRoundRequest request,
    SyncRoundCollected collected,
    SyncRoundApplied applied,
    SyncRoundPeerFailures peerFailures,
  ) async {
    final journal = _journal;
    var journalBase = 0;
    int? snapshotSeq;
    if (journal != null) {
      final now = _nowMs();
      await journal.compact(
        minAck: minPeerAck(peers: _allPeers(), nowMs: now) ?? 0,
        coverage: journalCoverage(
          ledgers: _publishLedgers.values,
          enabledKinds: _state.enabledTransports,
          journalHead: collected.journalHead,
        ),
        nowMs: now,
      );
      snapshotSeq = await journal.snapshotSeq();
      journalBase = await journal.baseSeq();
      if (snapshotSeq < 0) {
        // 首次构建全量快照：内容覆盖到本轮头部（引擎随后按需发布）。
        await journal.markSnapshotBuilt(collected.journalHead);
        snapshotSeq = collected.journalHead;
      }
    }

    // 推送合并后的本地视图（重新收集，包含刚应用的远端记录）。
    final refreshed = await pipeline.collect(collected.categories);
    final pruned = _envelopeFrom(refreshed).pruneTombstones(
      now: _nowMs(),
      tombstoneRetentionMs: tombstoneRetentionMs,
    );
    // 内容指纹按实际外发的记录集（裁剪墓碑后）计算：对端探测应答与发布
    // 台账的快照门控都拿它与自己已记下的值比较。
    //
    // 复用：日志头部未推进（没有任何本机写入）、本轮没有落地远端记录、
    // 墓碑也没被裁掉时，记录集与上一轮完全相同——`_fingerprint` 是逐条
    // jsonEncode 的 O(全库) 工作，空闲轮不必付。
    final refreshedCount = countSyncRecords(refreshed);
    final prunedCount = countSyncRecords(pruned.records);
    final fingerprintReusable = isSyncSnapshotFingerprintReusable(
      hasJournal: journal != null,
      previousSnapshotId: _snapshotFingerprintId,
      previousSnapshotHead: _snapshotFingerprintHead,
      journalHead: collected.journalHead,
      applied: applied.applied,
      refreshedCount: refreshedCount,
      prunedCount: prunedCount,
    );
    final snapshotId = fingerprintReusable
        ? _snapshotFingerprintId!
        : await _fingerprintOf(pruned.records);
    _snapshotFingerprintId = snapshotId;
    _snapshotFingerprintHead = collected.journalHead;
    _localJournalHead = collected.journalHead;
    // 未注入日志时保留整视图指纹：下一轮的变更判定用它。
    if (journal == null) {
      _localFingerprint = await _fingerprintOf(refreshed);
    }
    final outgoing = SyncEnvelope(
      deviceId: pruned.deviceId,
      deviceName: pruned.deviceName,
      producedAt: pruned.producedAt,
      records: pruned.records,
      journalHead: collected.journalHead,
      baseSeq: journalBase,
      acks: _acks(),
      // 本载荷覆盖的类别（蜂窝小类别轮只含小类别）：anti-entropy 按它
      // 只在双方共享的类别上比对指纹。
      categories: [for (final category in collected.categories) category.name],
    ).withSnapshotId(snapshotId);
    _lastEnvelope = outgoing;

    // 增量窗口：只带变更（对端按自己的游标过滤应用）。窗口为空但 ack
    // 有推进时也要外发：对端据此 compact 自己的日志。
    //
    // 惰性构建：窗口读取 + 逐条 jsonDecode 是 O(窗口条目) 的开销，
    // 入站轮 / 没有可用传输的轮次根本用不到，不预先构建。
    SyncEnvelope? delta;
    var deltaBuilt = false;
    Future<SyncEnvelope?> buildDelta() async {
      if (!deltaBuilt) {
        deltaBuilt = true;
        delta = journal == null
            ? null
            : await buildSyncDeltaEnvelope(journal, outgoing);
      }
      return delta;
    }

    if (!request.push) return const SyncRoundPublished(succeededPushes: 0);
    var succeededPushes = 0;
    for (final entry in _transports.entries) {
      final accumulator = collected.transports[entry.key]!;
      final transport = entry.value;
      if (!transport.isRunning ||
          !_state.enabledTransports.contains(entry.key)) {
        continue;
      }
      final ledger = _publishLedgers[entry.key]!;
      // 1) 全量快照：首次引导 / 日志超硬上限重写时发布；未注入日志时
      //    始终外发全量。内容未变 / 已发布覆盖够到时跳过加密 + 上传。
      if (ledger.plan(outgoing, snapshotSeq: snapshotSeq)) {
        final result = await _transportExecutor.push(
          transport: transport,
          envelope: outgoing,
          accumulator: accumulator,
          window: request.window,
        );
        succeededPushes += result.succeededPeers;
        await ledger.mark(result);
        _transportExecutor.recordPushPeers(result, entry.key, peerFailures);
      }
      // 2) 增量窗口：内容或 ack 有变化才推（对端未变不传、不解密）。
      final deltaEnvelope = await buildDelta();
      if (deltaEnvelope != null && ledger.plan(deltaEnvelope)) {
        final result = await _transportExecutor.push(
          transport: transport,
          envelope: deltaEnvelope,
          accumulator: accumulator,
          window: request.window,
        );
        succeededPushes += result.succeededPeers;
        await ledger.mark(result);
        _transportExecutor.recordPushPeers(result, entry.key, peerFailures);
      }
    }

    // 本地变更但本轮 LAN 推送零对端：单次定向公告，唤醒对端来拉（只单播，
    // 不广播）。失败只记日志：公告是「加速」而不是正确性前提。
    if (collected.localChanged &&
        _state.enabledTransports.contains(SyncTransportKind.lan) &&
        (collected.transports[SyncTransportKind.lan]?.pushed ?? 0) == 0) {
      unawaited(_runtime.announceLocalChange(SyncTransportKind.lan));
    }
    return SyncRoundPublished(succeededPushes: succeededPushes);
  }

  /// 阶段 6：五态判定与报告（不写状态；引擎在 `runRound` 返回后落报告 / 通知）。
  Future<SyncRoundReport> _reportStage(
    SyncRoundRequest request,
    SyncRoundCollected collected,
    SyncRoundConsumed consumed,
    SyncRoundApplied applied,
    SyncRoundPublished published,
  ) async {
    final projection = projectSyncRoundResult(
      accumulators: collected.transports.values,
      remoteRecords: consumed.remoteRecords,
      applied: applied.applied,
      applyFailures: applied.applyFailures,
      succeededPushes: published.succeededPushes,
      localChanged: collected.localChanged,
      pullContact: consumed.pullContact,
    );
    return SyncRoundReport(
      trigger: request.trigger,
      startedAt: request.startedAt,
      finishedAt: _nowMs(),
      outcome: projection.outcome,
      applied: applied.applied,
      applyFailures: applied.applyFailures,
      transports: projection.transports,
      peers: await _roster(),
      remoteRecords: projection.remoteCount,
      error: projection.error,
    );
  }

  Map<String, int> _acks() => syncPeerAcks(_allPeers());

  Future<bool> _fingerprintDiffers({
    required String peerSnapshotId,
    required List<String> peerCategories,
    required Map<SyncCategory, List<SyncRecord>> local,
    required Set<SyncCategory> categories,
  }) => syncFingerprintDiffers(
    peerSnapshotId: peerSnapshotId,
    peerCategories: peerCategories,
    local: local,
    categories: categories,
    nowMs: _nowMs(),
    tombstoneRetentionMs: tombstoneRetentionMs,
    fingerprintOf: _fingerprintOf,
  );

  void _touchPeerSuccess(
    String deviceId,
    String kind,
    SyncRoundPeerFailures peerFailures, {
    bool push = false,
  }) {
    applySyncPeerSuccess(
      peers: _peersById,
      deviceId: deviceId,
      kind: kind,
      peerFailures: peerFailures,
      nowMs: _nowMs,
      push: push,
    );
  }

  void _touchPeerFailure(
    String deviceId,
    String kind,
    SyncRoundPeerFailures peerFailures, {
    required SyncIssue issue,
    bool pull = false,
  }) {
    applySyncPeerFailure(
      peers: _peersById,
      deviceId: deviceId,
      kind: kind,
      peerFailures: peerFailures,
      nowMs: _nowMs,
      issue: issue,
      pull: pull,
    );
  }

  SyncEnvelope _envelopeFrom(Map<SyncCategory, List<SyncRecord>> records) =>
      SyncEnvelope(
        deviceId: _state.deviceId,
        deviceName: _state.deviceName,
        producedAt: _nowMs(),
        records: records,
      );
}

class _RoundAbort implements Exception {
  const _RoundAbort(this.issue);

  final SyncIssue issue;

  @override
  String toString() => 'SyncRoundAbort(${issue.code})';
}

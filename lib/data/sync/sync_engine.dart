import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';

import '../../domain/models/device_sync.dart';
import '../../domain/ports/sync_known_store.dart';
import '../../domain/ports/sync_transport.dart';
import '../../utils/snapshot_source.dart';
import 'sync_adapter.dart';
import 'sync_book.dart';
import 'sync_codec_port.dart';
import 'sync_journal.dart';
import 'sync_known_store.dart';
import 'sync_record_pipeline.dart';
import 'sync_round.dart';
import 'sync_round_queue.dart';
import 'sync_scheduler.dart';
import 'sync_stamp.dart';
import 'sync_state_store.dart';
import 'sync_transport_runtime.dart';

/// 同步引擎：一轮 = 收集本地视图 → 拉取远端快照 → 逐键合并 → 写回本地 →
/// 推送合并后视图 → 记录可观察的一轮结果（[SyncRoundReport]）。
///
/// 引擎是公共门面：轮次执行在 [SyncRoundRunner]（只暴露整轮与服务端动作），UI 面的
/// 身份 / 开关 / 传输状态 / 口令在 `sync_control_plane.dart`，完整备份在
/// `sync_backup.dart`；三者共享同一个 `SyncStateStore` 与同一份适配器 /
/// 传输实例（组合根接线，见 `app/bootstrap/sync_stack.dart`）。
///
/// 成本模型：合并后只把**版本变化**的胜者交给适配器（[SyncKnownStore] 登记
/// 上一轮交付的版本），因此一轮的落地量、日志计数与适配器内部查询
/// ∝ 本轮变更量，不随库大小增长；空闲轮不拉取（传输门控）、不推送
/// （内容指纹未变）、不落地（登记未变）。
///
/// 可观察性契约：
/// - 报告区分五态：`noPeers`（一个对端都没发现）与 `noChanges`（对端可达但
///   没有变化）必须能分开，用户才能自查「同步到底做了什么」；
/// - 计数是**本轮变更量**（落地记录数 / 传输字节 / 失败个数），不是全库规模；
/// - 每传输与每对端都有独立结果，单点失败不会被吞掉；
/// - 失败原因是机器可读的 [SyncIssue]，UI 映射文案，原始细节只进日志与诊断；
/// - 入站快照在本轮失败时放回队列（对端花网络推来的数据不能丢）。
///
/// 形态是「不可变快照 + 通知信号」（ADR-0041「启动期状态对象」）：[state]
/// 只放 UI 关心的低频字段（初始化完成 / 是否在跑 / 最近一轮报告），[changes]
/// 替代 `ChangeNotifier` 的订阅面；轮次 / 队列 / 游标语义不变。
@immutable
class SyncEngineSnapshot {
  const SyncEngineSnapshot({
    required this.initialized,
    required this.syncing,
    required this.lastReport,
  });

  /// 状态存储是否已初始化。
  final bool initialized;

  /// 是否有轮次在跑（含排队补跑）。
  final bool syncing;

  /// 最近一轮的完整结果；null = 本次进程内还没跑过。
  final SyncRoundReport? lastReport;
}

class SyncEngine
    implements SnapshotSource<SyncEngineSnapshot>, SyncSchedulerHost {
  factory SyncEngine({
    required SyncStateStore state,
    required List<SyncAdapter> adapters,
    required Map<String, SyncTransport> transports,
    required SyncStampIssuer stamps,
    SyncKnownStore? known,
    SyncJournalStore? journal,
    SyncCodecPort? fingerprintPort,
    SyncTransportRuntime? runtime,
    DateTime Function()? clock,
    Duration inboundWindow = const Duration(milliseconds: 1500),
  }) {
    // 运行时只解析一次：引擎（轮次 ensure / 释放 stop）与控制面必须共享
    // 同一实例，否则「唯一运行时所有者」又会退化成两份启动循环。
    final resolvedClock = clock ?? DateTime.now;
    final resolvedRuntime =
        runtime ?? SyncTransportRuntime(state: state, transports: transports);
    // 记录管道由引擎持有：备份经 [SyncEngine.recordPipeline] 拿到同一实例，
    // 两条应用路径共用同一份合并 / 登记实现。
    final pipeline = SyncRecordPipeline(
      adapters: adapters,
      known: known ?? InMemorySyncKnownStore(),
      deviceId: () => state.deviceId,
    );
    final runner = SyncRoundRunner(
      state: state,
      pipeline: pipeline,
      transports: transports,
      stamps: stamps,
      journal: journal,
      fingerprintPort: fingerprintPort,
      runtime: resolvedRuntime,
      clock: resolvedClock,
    );
    return SyncEngine._(
      state: state,
      runner: runner,
      inboundWindow: inboundWindow,
      clock: resolvedClock,
    );
  }

  SyncEngine._({
    required this._state,
    required SyncRoundRunner runner,
    required this._inboundWindow,
    required this._clock,
  }) : _runner = runner {
    // 队列由引擎持有：调度器、手动请求与入站轮都经它排队；交付判定与待发
    // 类别台账只在队列里定义一份（调度器不再自己记 `_roundRunning` / 待发）。
    _queue = SyncRoundQueue(
      runRound: _runQueuedRound,
      enabledCategories: () => _state.enabledCategories,
      onChanged: _notify,
    );
    for (final entry in runner.transports.entries) {
      // 引擎只负责订阅入站流；发布台账等轮次状态由 runner 自己持有。
      _incomingSubscriptions.add(
        entry.value.incoming.listen(
          (envelope) => unawaited(onIncomingEnvelope(envelope)),
        ),
      );
      // 发现事件是可选能力（WebDAV 没有）：只订阅实现了窄接口的传输。
      final transport = entry.value;
      if (transport is SyncSightingSource) {
        final source = transport as SyncSightingSource;
        _sightingSubscriptions.add(
          source.sightings.listen(
            _onPeerSighting,
            onError: (Object error) {
              _logger.fine(() => '对端公告流错误: $error');
            },
          ),
        );
      }
    }
  }

  /// 推送时丢弃保留期外的墓碑（防止无限膨胀；保留期内复活风险可忽略）。
  static const int tombstoneRetentionMs = SyncRoundRunner.tombstoneRetentionMs;

  final SyncEngineState _state;
  final SyncRoundRunner _runner;

  /// 轮次排队 / 串行 / 交付台账的唯一实例（调度器共享同一份）。
  late final SyncRoundQueue _queue;

  /// 入站合流窗口：窗口内到达的多个对端推送合并成一轮。
  final Duration _inboundWindow;

  final DateTime Function() _clock;
  final SnapshotSignal _changes = SnapshotSignal();
  bool _disposed = false;
  final List<StreamSubscription<SyncEnvelope>> _incomingSubscriptions = [];
  final List<StreamSubscription<LanPeerSighting>> _sightingSubscriptions = [];
  final Logger _logger = Logger('molia.sync');

  /// 对端公告过滤状态（不写进名册：公告观测不该刷新 `lastSeenAt`）。
  final Map<String, _PeerSightingState> _sightingState = {};

  /// 过滤后的「值得跑一轮」事件流（调度器订阅后去抖 + 冷却）。
  final StreamController<void> _peerSightings =
      StreamController<void>.broadcast();

  Timer? _inboundTimer;

  bool _initialized = false;

  SyncRoundReport? _lastReport;

  /// 「首次连通」通知流：每台设备只在第一次真正交换数据后发一次。
  final StreamController<SyncPeerState> _peerConnected =
      StreamController<SyncPeerState>.broadcast();

  /// 不可变快照：同步页经 `SyncProvider.state` 组合它（每次 [changes] 后重建）。
  @override
  SyncEngineSnapshot get state => SyncEngineSnapshot(
    initialized: _initialized,
    syncing: _queue.running,
    lastReport: _lastReport,
  );

  @override
  Listenable get changes => _changes;

  bool get syncing => _queue.running;

  /// 排队模块（调度器共享：待发类别与「是否已有轮次在跑」都问它）。
  SyncRoundQueue get roundQueue => _queue;

  bool get initialized => _initialized;

  /// 最近一轮的完整结果；null = 本次进程内还没跑过。
  SyncRoundReport? get lastReport => _lastReport;

  /// 最近一轮推送/构建的快照（局域网端点直接返回给对端 GET）。
  SyncEnvelope? get lastEnvelope => _runner.lastEnvelope;

  /// 增量模式是否启用（注入 journal 的前提）。
  ///
  /// 组合根接线契约：`buildSyncStack` 必须传 `library.syncJournal`。
  /// 未注入时引擎仍正确，但整体退化为「每轮全量」——全库指纹、整库加密
  /// 推送、日志只写不裁；这条只读位供组合根冒烟测试守住接线。
  bool get incrementalEnabled => _runner.incrementalEnabled;

  /// 服务端语义（局域网增量端点 / WebDAV 日志文件）：按请求方游标返回
  /// 增量窗口；游标落后于窗口起点（条目已被裁剪）时返回全量快照（bootstrap）。
  Future<SyncEnvelope> serveJournal({required int since}) =>
      _runner.serveJournal(since: since);

  /// 全量快照（局域网 `GET /snapshot` 与 bootstrap 兜底）。
  Future<SyncEnvelope> serveSnapshot() => _runner.serveSnapshot();

  /// 托盘隐藏 / 系统低内存时释放轮次间可重建的收集 / 快照缓存。
  ///
  /// 在途轮次返回 false（本轮仍在使用），下一次触发再清；幂等。
  bool releaseIdleCaches() => _runner.releaseIdleCaches();

  int _nowMs() => _clock().millisecondsSinceEpoch;

  Future<void> init() async {
    if (_initialized) return;
    await _state.init();
    if (_state.freshInstall) {
      // 首次使用新命名空间 = 全新安装：日志与已知版本登记都是可再生的派生
      // 状态，旧命名空间留下的行无法解释（seq / 版本语义已断代），必须清空。
      // 用户数据表与墓碑不在此列；标记在两者都成功后落盘，失败下次启动重试。
      await _runner.resetDerivedState();
      await _state.markFreshHandled();
    }
    _initialized = true;
    _notify();
  }

  /// 从内存名册移除一台设备（用户「从本机移除」）。
  ///
  /// 只清观测，不撤销授权：设备下一轮被探测 / 推送时会重新进入名册。落库侧
  /// 的删除由控制面同步完成；这里先摘掉内存项，避免在途轮次继续引用。
  void forgetPeer(String deviceId) {
    if (deviceId.isEmpty) return;
    _runner.forgetPeer(deviceId);
    _sightingState.remove(deviceId);
  }

  /// 公告「无变化」的去重窗口：同一设备 2 分钟内重复公告不触发轮次。
  static const int peerSightingWindowMs = 2 * 60 * 1000;

  /// 公告过滤状态上限（公共网络里 deviceId 可以无限多，状态必须有界）。
  static const int maxSightingPeers = 64;

  /// 当前公告过滤状态条数（测试 / 诊断用；上限 [maxSightingPeers]）。
  int get sightingStateCount => _sightingState.length;

  /// 过滤认证通过的对端公告：只有真的值得跑一轮时才通知调度器。
  ///
  /// 触发条件：新设备 / bootId 变化（对端重启）/ snapshotId 与本机名册不同 /
  /// head 前进且仍高于本机游标。同一设备 2 分钟内没有变化（且未落后）不触发。
  /// 观测状态独立保存，**不写名册的 lastSeenAt**：公告只说明对端在线，
  /// 真正接触成功由一轮的结果更新名册。
  void _onPeerSighting(LanPeerSighting sighting) {
    final id = sighting.deviceId;
    if (id.isEmpty || id == _state.deviceId) return;
    final now = _nowMs();
    final prev = _sightingState[id];
    final roster = _runner.peerOf(id);
    final head = sighting.journalHead;
    final bootChanged =
        prev != null &&
        sighting.bootId.isNotEmpty &&
        sighting.bootId != prev.bootId;
    final previousSnapshot = prev?.snapshotId ?? roster.snapshotId;
    final snapshotChanged =
        sighting.snapshotId.isNotEmpty &&
        sighting.snapshotId != previousSnapshot;
    final headAdvanced =
        head != null && (prev?.head == null || head > prev!.head!);
    final behind = head != null && head > roster.cursorSeq;
    var notify =
        prev == null ||
        bootChanged ||
        snapshotChanged ||
        (behind && headAdvanced);
    if (!notify &&
        behind &&
        now - prev.lastTriggeredAt >= peerSightingWindowMs) {
      // 仍落后且 2 分钟没有变化：允许再唤醒一次（上一轮失败 / 对端还在
      // 推进时不必等到空闲退避）。
      notify = true;
    }
    _sightingState[id] = _PeerSightingState(
      lastSightingAt: now,
      lastTriggeredAt: notify ? now : (prev?.lastTriggeredAt ?? 0),
      bootId: sighting.bootId,
      head: head,
      snapshotId: sighting.snapshotId.isNotEmpty
          ? sighting.snapshotId
          : (prev?.snapshotId ?? ''),
    );
    _trimSightingState();
    if (notify && !_peerSightings.isClosed) _peerSightings.add(null);
  }

  /// 超过 [maxSightingPeers] 时淘汰最久没再公告的设备。
  void _trimSightingState() {
    while (_sightingState.length > maxSightingPeers) {
      String? oldestId;
      var oldestAt = 1 << 62;
      for (final entry in _sightingState.entries) {
        if (entry.value.lastSightingAt < oldestAt) {
          oldestAt = entry.value.lastSightingAt;
          oldestId = entry.key;
        }
      }
      if (oldestId == null) return;
      _sightingState.remove(oldestId);
    }
  }

  /// 过滤后的对端公告事件（调度器订阅后去抖 + 冷却）。
  Stream<void> get peerSightings => _peerSightings.stream;

  /// 对端主动推送的快照：在合流窗口内合并成一轮。
  ///
  /// 入站轮只消费收到的快照：不拉取全部对端（避免 N 台平方级放大）、不推送
  /// （防止 A 推 B → B 推 A 的乒乓）；需要外发的本地变更由常规触发承担。
  /// 窗口内的多次推送（含多个对端）只触发一轮。
  Future<void> onIncomingEnvelope(SyncEnvelope envelope) async {
    if (!_state.enabled) return;
    _runner.enqueueInbound(envelope);
    if (_queue.running) {
      // 在途轮次不并发：合并成一次补跑（不等待报告，入站轮由轮次链兜底）。
      // 入站轮只消费收到的快照、不推送；若同一补跑里还有手动请求，合并规则
      // 会把手动请求提升为「推送 + 全部类别」。
      _queue.schedule(trigger: SyncTrigger.incoming, push: false);
      return;
    }
    _inboundTimer ??= Timer(_inboundWindow, () {
      _inboundTimer = null;
      if (_runner.inbound.isEmpty) return;
      unawaited(syncNow(trigger: SyncTrigger.incoming, push: false));
    });
  }

  /// 跑一轮同步，返回**这次请求所加入的那一轮**的报告。
  ///
  /// - 没有轮次在跑：自己跑一整段（期间排队的请求会连续补跑），返回最后
  ///   一轮的报告；
  /// - 已有轮次在跑：请求并入下一次补跑，返回**补跑轮**的报告（不是上一轮）；
  ///   同一个在途轮内到达的多个请求仍只补跑一轮，全部等待者收到同一份报告；
  /// - 同步关闭（未启用任何传输）：返回 null（本轮没有真正跑）。
  ///
  /// 排队 / 合并 / 交付判定都在 [SyncRoundQueue]（与调度器共享同一实例）；
  /// 本方法只负责「初始化 + 同步开关」这两道入口判断。
  ///
  /// 同步关闭时任何请求都直接返回 null（即使已有一段轮次链在跑）：关闭后
  /// 不再把请求并入补跑，避免同步已经停了还多跑一轮。
  ///
  /// [onlyCategories] 非空时只处理这些类别（蜂窝小类别策略；适配器的本地
  /// 变化登记照常进行，不受影响）。[antiEntropy] 允许全量兜底（周期性比对
  /// `snapshotId` 修复静默分歧；充电 / Wi-Fi / 前台的唤醒才置位）。
  Future<SyncRoundReport?> syncNow({
    SyncTrigger trigger = SyncTrigger.timer,
    bool push = true,
    bool antiEntropy = false,
    Set<SyncCategory>? onlyCategories,
  }) async {
    final result = await _requestRound(
      trigger: trigger,
      push: push,
      antiEntropy: antiEntropy,
      onlyCategories: onlyCategories,
    );
    return result?.report;
  }

  /// 入口闸门 + 把请求交给队列，拿到该请求所加入那一轮的报告与交付判定。
  Future<SyncRoundResult?> _requestRound({
    required SyncTrigger trigger,
    required bool push,
    required bool antiEntropy,
    Set<SyncCategory>? onlyCategories,
  }) async {
    if (!_initialized) await init();
    if (!_state.enabled) return null;
    if (_queue.running) {
      return _queue.enqueue(
        trigger: trigger,
        push: push,
        antiEntropy: antiEntropy,
        onlyCategories: onlyCategories,
      );
    }
    return _queue.run(
      trigger: trigger,
      push: push,
      antiEntropy: antiEntropy,
      onlyCategories: onlyCategories,
    );
  }

  /// 调度器宿主接口：跑一轮并回传**接触结果**（重连阶梯只看是否碰到对端；
  /// 待发类别由 [SyncRoundQueue] 按同一份交付判定清理）。
  @override
  bool get syncEnabled => _state.enabled;

  @override
  Future<SyncRunOutcome> runSyncRound({
    required SyncTrigger trigger,
    required bool push,
    required bool antiEntropy,
    Set<SyncCategory>? onlyCategories,
  }) async {
    final result = await _requestRound(
      trigger: trigger,
      push: push,
      antiEntropy: antiEntropy,
      onlyCategories: onlyCategories,
    );
    // 未初始化 / 同步关闭：本轮没有真正跑，按「不接触」之外的默认处理
    // （不触发重连阶梯——没有口令 / 传输关闭不是网络问题）。
    if (result == null) return SyncRunOutcome.none;
    // 交付判定与待发类别清理只在队列里做一次；调度器只读本轮结果的接触信息。
    final delivery = result.delivery;
    // 未设置口令是配置状态：重连阶梯解决不了，不能按「零对端 -> 5s 后重试」
    // 处理（否则每次切前后台都多跑几轮必然失败的同步）。
    final retryable = result.report.error?.code != SyncIssueCode.noPassphrase;
    return SyncRunOutcome(
      contacted: delivery.contacted,
      contactedLan: delivery.contactedLan,
      retryable: retryable,
    );
  }

  /// 跑一轮并落日志 / 通知（阶段编排在 [SyncRoundRunner.runRound]）。
  ///
  /// 通知由队列在「是否有轮次在跑」翻转时发出：本方法只更新 `lastReport`
  /// 与提交状态，不再逐轮通知（否则一段补跑链会多出整树重建）。
  Future<SyncRoundReport> _runQueuedRound(SyncQueuedRound round) async {
    final report = await _runner.runRound(
      trigger: round.trigger,
      push: round.push,
      antiEntropy: round.antiEntropy,
      onlyCategories: round.onlyCategories,
    );
    _lastReport = report;
    _state.recordRound(report);
    // 首次连通提示与轮次结果共用同一次提交：一轮只写一份状态 JSON。
    _announceConnectedPeers();
    await _state.commit();
    return report;
  }

  /// 首次连通：名册里「真正交换过数据」的对端，未提示过的各补发一次。
  ///
  /// 判据用 `lastPullAt` / `lastPushAt` 而不是 `lastSeenAt`：探测应答只说明
  /// 「在线」，真正交换过（含入站推送，它按拉取计）才代表口令对得上、数据通了。
  /// 一次性由 [SyncStateStore.markPeerConnectNotified] 的登记保证，随本次轮末
  /// 提交落盘，重启不重发。
  void _announceConnectedPeers() {
    if (_peerConnected.isClosed) return;
    for (final peer in _state.peers) {
      if (peer.deviceId.isEmpty) continue;
      if (peer.lastPullAt <= 0 && peer.lastPushAt <= 0) continue;
      if (_state.isPeerConnectNotified(peer.deviceId)) continue;
      _state.markPeerConnectNotified(peer.deviceId);
      _peerConnected.add(peer);
    }
  }

  /// 记录管道的共享实例：完整备份直接注入它，应用阶段与轮次同一份规则。
  SyncRecordPipeline get recordPipeline => _runner.pipeline;

  /// 首次连通通知流（UI 消费：应用壳弹一次底栏提示）。
  Stream<SyncPeerState> get peerConnectedNotices => _peerConnected.stream;

  void _notify() {
    if (!_disposed) _changes.notify();
  }

  void dispose() {
    _disposed = true;
    _inboundTimer?.cancel();
    _inboundTimer = null;
    for (final subscription in _incomingSubscriptions) {
      unawaited(subscription.cancel());
    }
    for (final subscription in _sightingSubscriptions) {
      unawaited(subscription.cancel());
    }
    unawaited(_peerSightings.close());
    unawaited(_peerConnected.close());
    _runner.dispose();
  }
}

/// 每台对端的公告观测（独立于名册：公告不刷新 `lastSeenAt`）。
class _PeerSightingState {
  const _PeerSightingState({
    required this.lastSightingAt,
    required this.lastTriggeredAt,
    required this.bootId,
    required this.head,
    required this.snapshotId,
  });

  /// 最近一次收到公告的时间（只用于有界淘汰；触发判据见 `_onPeerSighting`）。
  final int lastSightingAt;
  final int lastTriggeredAt;
  final String bootId;
  final int? head;
  final String snapshotId;
}

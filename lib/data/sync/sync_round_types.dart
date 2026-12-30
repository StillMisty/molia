/// 轮次阶段之间的显式值：输入、每阶段产物与本轮对端失败观测。
///
/// 这些类型只承载阶段之间传递的不可变结果（或单轮内显式共享的失败集合），
/// 不持有任何跨轮状态；轮次入口与阶段编排见 `sync_round.dart`。
library;

import '../../domain/models/device_sync.dart';
import '../../domain/ports/sync_known_store.dart';
import '../../domain/ports/sync_transport.dart';
import 'sync_round_report.dart';

/// 一轮同步的输入：只由调用方决定，阶段只读。
class SyncRoundRequest {
  SyncRoundRequest({
    required this.trigger,
    required this.push,
    required this.antiEntropy,
    required this.onlyCategories,
    required this.startedAt,
    SyncRoundWindow? window,
  }) : window = window ?? SyncRoundWindow(startedAt: startedAt);

  final SyncTrigger trigger;
  final bool push;
  final bool antiEntropy;
  final Set<SyncCategory>? onlyCategories;
  final int startedAt;

  /// pull 与 push 共享的显式窗口。
  final SyncRoundWindow window;
}

/// collect 阶段的产物：本轮本地视图、变更判定与逐传输累计器。
class SyncRoundCollected {
  const SyncRoundCollected({
    required this.journalHead,
    required this.categories,
    required this.local,
    required this.localChanged,
    required this.transports,
  });

  /// 收集本地视图**之前**读取的日志头部：本轮快照覆盖到的位置不会漏掉
  /// 随后发生的写入。
  final int journalHead;

  final Set<SyncCategory> categories;
  final Map<SyncCategory, List<SyncRecord>> local;
  final bool localChanged;

  /// 逐传输累计器：本轮 pull / consume / publish 共用同一份计数。
  final Map<String, SyncTransportAccumulator> transports;
}

/// 本轮收到的一份对端载荷及其来源；[transport] 为 null 表示入站合流队列。
class SyncRoundPayload {
  const SyncRoundPayload({required this.envelope, this.transport});

  const SyncRoundPayload.inbound(this.envelope) : transport = null;

  final SyncEnvelope envelope;

  /// 拉取来源的传输标识；入站推送没有传输来源。
  final String? transport;
}

/// pull 阶段的产物：待消费载荷与需要全量兜底的对端。
///
/// 新代码用 [SyncRoundPulled.payloads] 与 [payloads]；旧构造与 [entries]
/// 保留为源兼容入口，把空传输标识还原为入站来源。
class SyncRoundPulled {
  const SyncRoundPulled({
    required this._entries,
    required this.fullFor,
    required this.inboundSnapshot,
    required this.pullContact,
  }) : assert(_entries != null),
       _payloads = null;

  const SyncRoundPulled.payloads({
    required this._payloads,
    required this.fullFor,
    required this.inboundSnapshot,
    required this.pullContact,
  }) : assert(_payloads != null),
       _entries = null;

  final List<(String, SyncEnvelope)>? _entries;
  final List<SyncRoundPayload>? _payloads;

  /// 旧形状（传输标识，空串 = 入站队列）。
  List<(String, SyncEnvelope)> get entries =>
      _entries ??
      [
        for (final payload in _payloads!)
          (payload.transport ?? '', payload.envelope),
      ];

  /// 待消费的载荷；入站队列来源与拉取来源用类型区分。
  List<SyncRoundPayload> get payloads =>
      _payloads ??
      [
        for (final (kind, envelope) in _entries!)
          SyncRoundPayload(
            envelope: envelope,
            transport: kind.isEmpty ? null : kind,
          ),
      ];

  /// anti-entropy / 缺口要求取全量快照的对端。
  final Set<String> fullFor;

  /// 已从入站队列取走的快照：应用失败时放回队列，不能丢对端推来的数据。
  final List<SyncEnvelope> inboundSnapshot;

  /// 本轮是否真的接触过远端（含零快照的目录可读）。
  final bool pullContact;
}

/// consume 阶段的产物：待应用的远端记录、强制交付键与是否接触远端。
class SyncRoundConsumed {
  const SyncRoundConsumed({
    required this.remoteRecords,
    required this.forcedDelivery,
    required this.pullContact,
  });

  final Map<SyncCategory, List<SyncRecord>> remoteRecords;

  /// 请求全量的对端带来的记录：合并时剔除本地同版本记录，让权威视图胜出
  /// （同版本但内容不一致 = 本地被直接改写，不能按「先出现者胜」保留）。
  final Set<SyncKnownKey> forcedDelivery;

  final bool pullContact;
}

/// apply 阶段的产物：本轮落地量与失败数。
class SyncRoundApplied {
  const SyncRoundApplied({required this.applied, required this.applyFailures});

  final int applied;
  final int applyFailures;
}

/// publish 阶段的产物：本轮成功推送的对端数（报告据此判定五态）。
class SyncRoundPublished {
  const SyncRoundPublished({required this.succeededPushes});

  final int succeededPushes;
}

/// 一轮内的对端失败观测：跨 pull / consume / publish 共享。
///
/// 同一轮的所有阶段必须拿到同一个实例，否则「拉取失败压住随后只带回执的
/// 载荷」与「推送失败保留到名册重建」会各自失效。
/// 拉取失败的设备即使随后只带回执也不能算成功接触（否则设备详情会把拉取
/// 失败显示成已连接）；推送失败的设备在名册重建时保留失败状态。
class SyncRoundPeerFailures {
  final Set<String> pushFailures = {};
  final Set<String> pullFailures = {};

  /// 从本机移除设备时同步清掉本轮观测，避免后续载荷把已移除的设备标成失败。
  void forget(String deviceId) {
    pushFailures.remove(deviceId);
    pullFailures.remove(deviceId);
  }
}

/// 一轮内显式共享的台账：对端观测、失败集合、待提交游标与入站队列。
///
/// 每轮由 `SyncRoundRunner.runRound` 创建并传给阶段：阶段之间仍通过结果值
/// 传递数据，只有本轮内必须共享的可变记录集中在这里。跨轮缓存（最近快照、
/// 发布台账、快照 / 本地视图指纹）仍归长期存在的 runner。
class SyncRoundLedger {
  SyncRoundLedger({required this.knownPeers, List<SyncEnvelope>? inbound})
    : inbound = inbound ?? [];

  final Iterable<SyncPeerState> Function() knownPeers;

  /// 本轮观测覆盖层（接触成功 / 失败 / 载荷落地写这里）。
  final Map<String, SyncPeerState> peers = {};

  /// 本轮对端失败观测：跨 pull / consume / publish 共享。
  final SyncRoundPeerFailures failures = SyncRoundPeerFailures();

  /// 待提交游标：应用成功后才落进名册，失败轮下轮按原游标重取。
  final Map<String, int> pendingCursors = {};

  /// 本轮待消费的入站快照；应用失败时放回队列头部。
  final List<SyncEnvelope> inbound;

  SyncPeerState peerOf(String deviceId) {
    final existing = peers[deviceId];
    if (existing != null) return existing;
    for (final peer in knownPeers()) {
      if (peer.deviceId == deviceId) return peer;
    }
    return SyncPeerState(deviceId: deviceId);
  }

  void putPeer(String deviceId, SyncPeerState peer) {
    peers[deviceId] = peer;
  }

  Iterable<SyncPeerState> allPeers() {
    for (final peer in knownPeers()) {
      peers.putIfAbsent(peer.deviceId, () => peer);
    }
    return peers.values;
  }

  void replacePeers(Iterable<SyncPeerState> next) {
    peers
      ..clear()
      ..addEntries(next.map((peer) => MapEntry(peer.deviceId, peer)));
  }

  void forget(String deviceId) {
    peers.remove(deviceId);
    failures.forget(deviceId);
  }

  List<SyncEnvelope> takeInbound() {
    final snapshot = List<SyncEnvelope>.of(inbound);
    inbound.clear();
    return snapshot;
  }

  void restoreInbound(List<SyncEnvelope> envelopes) {
    inbound.insertAll(0, envelopes);
  }
}

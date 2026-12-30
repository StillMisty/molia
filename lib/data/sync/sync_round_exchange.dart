/// 轮次与对端交换的纯计算：外发增量、anti-entropy 指纹比对、拉取计划与
/// 日志裁剪所需的 ack 选择。
///
/// 为什么单独成模块：这些规则由「名册观测 + 日志窗口 + 本机视图」确定性地
/// 推导，不持有轮次状态，也不直接读写传输或名册；集中在这里保证增量窗口
/// 边界、anti-entropy 节流与拉取计划的口径只有一份，轮次只提供显式输入。
library;

import '../../domain/models/device_sync.dart';
import '../../domain/ports/sync_transport.dart';
import 'peer_journal_protocol.dart';
import 'sync_journal.dart';
import 'sync_pull_plan.dart';

/// 记录集指纹读取（生产可注入 worker isolate，测试用同步实现）。
typedef SyncFingerprintLookup = Future<String> Function(
  Map<SyncCategory, List<SyncRecord>> records,
);

/// 比对对端与本机内容指纹（anti-entropy / 静默分歧检测）。
typedef SyncFingerprintDiffers = Future<bool> Function({
  required String peerSnapshotId,
  required List<String> peerCategories,
  required Map<SyncCategory, List<SyncRecord>> local,
  required Set<SyncCategory> categories,
});

/// 从名册游标与全量兜底名单构建本轮类型化拉取计划。
SyncPullPlan buildSyncPullPlan({
  required Iterable<SyncPeerState> peers,
  Set<String> fullPeers = const {},
  bool forceDiscovery = false,
}) {
  final intents = <String, SyncPeerPullIntent>{};
  for (final peer in peers) {
    if (peer.deviceId.isEmpty) continue;
    intents[peer.deviceId] = SyncPeerPullIntent(
      deviceId: peer.deviceId,
      cursor: peer.cursorSeq,
      forceFull: fullPeers.contains(peer.deviceId),
    );
  }
  for (final id in fullPeers) {
    intents.putIfAbsent(
      id,
      () => SyncPeerPullIntent(
        deviceId: id,
        cursor: SyncPullRequest.noCursor,
        forceFull: true,
      ),
    );
  }
  return SyncPullPlan(
    discovery: forceDiscovery
        ? SyncPullDiscovery.full
        : SyncPullDiscovery.knownOnly,
    peers: intents,
  );
}

/// 本轮外发的 ack 回执：只包含已消费过条目（游标 >= 0）的对端。
Map<String, int> syncPeerAcks(Iterable<SyncPeerState> peers) {
  final acks = <String, int>{};
  for (final peer in peers) {
    if (peer.cursorSeq >= 0) acks[peer.deviceId] = peer.cursorSeq;
  }
  return acks;
}

/// 日志裁剪的 minAck：跳过尚未 ack 与已失联的对端。
int? minPeerAck({required Iterable<SyncPeerState> peers, required int nowMs}) {
  int? minAck;
  for (final peer in peers) {
    if (peer.ackedSeq < 0) continue;
    if (peer.isLostAt(nowMs)) continue;
    if (minAck == null || peer.ackedSeq < minAck) minAck = peer.ackedSeq;
  }
  return minAck;
}

/// 从日志窗口构造带窗口边界的 envelope；服务端应答与外发增量共用字段口径。
///
/// 窗口与日志头的读取顺序由这里拥有：先读窗口，再在窗口读取之后取日志头，
/// 保证 `journalHead >= windowEnd`。调用方不传日志头，避免传入在窗口之前
/// 捕获的旧头部拼出窗口尾越过日志头的不一致应答。
Future<SyncEnvelope> buildSyncJournalWindowEnvelope({
  required SyncJournalStore journal,
  required int since,
  required int baseSeq,
  required String deviceId,
  required String deviceName,
  required int producedAt,
  required String snapshotId,
  required Map<String, int> acks,
  required List<String> categories,
}) async {
  final entries = await journal.window(since: since);
  final bounds = journalWindowBounds(entries);
  final journalHead = await journal.headSeq();
  return SyncEnvelope(
    deviceId: deviceId,
    deviceName: deviceName,
    producedAt: producedAt,
    snapshotId: snapshotId,
    journalHead: journalHead,
    baseSeq: baseSeq,
    windowStart: bounds.windowStart,
    windowEnd: bounds.windowEnd,
    journal: entries,
    acks: acks,
    categories: categories,
  );
}

/// 从增量日志与已构建的外发快照构造增量 envelope。
///
/// 沿用外发快照的身份 / ack / 类别字段；日志头由
/// [buildSyncJournalWindowEnvelope] 在窗口读取后重新取得，不沿用外发快照
/// 在 collect 阶段捕获的旧头部。
Future<SyncEnvelope> buildSyncDeltaEnvelope(
  SyncJournalStore journal,
  SyncEnvelope outgoing,
) => buildSyncJournalWindowEnvelope(
  journal: journal,
  since: outgoing.baseSeq,
  baseSeq: outgoing.baseSeq,
  deviceId: outgoing.deviceId,
  deviceName: outgoing.deviceName,
  producedAt: outgoing.producedAt,
  snapshotId: outgoing.snapshotId,
  acks: outgoing.acks,
  categories: outgoing.categories,
);

/// 本机视图与对端声明指纹是否不一致（只在双方共享类别上比较）。
Future<bool> syncFingerprintDiffers({
  required String peerSnapshotId,
  required List<String> peerCategories,
  required Map<SyncCategory, List<SyncRecord>> local,
  required Set<SyncCategory> categories,
  required int nowMs,
  required int tombstoneRetentionMs,
  required SyncFingerprintLookup fingerprintOf,
}) async {
  final peerSet = <SyncCategory>{
    for (final name in peerCategories) ?SyncCategory.tryParse(name),
  };
  if (peerSet.isEmpty) {
    // 对端未声明类别（测试注入的载荷）：按本机类别集合比较。
    peerSet.addAll(categories);
  }
  if (!categories.containsAll(peerSet)) return false;
  final pruned = SyncEnvelope(
    deviceId: '',
    producedAt: nowMs,
    records: local,
  ).pruneTombstones(now: nowMs, tombstoneRetentionMs: tombstoneRetentionMs);
  final subset = <SyncCategory, List<SyncRecord>>{
    for (final entry in pruned.records.entries)
      if (peerSet.contains(entry.key)) entry.key: entry.value,
  };
  final localFingerprint = await fingerprintOf(subset);
  return localFingerprint != peerSnapshotId;
}

/// anti-entropy 全量兜底对端名单：指纹不一致且已过节流间隔。
Future<Set<String>> selectAntiEntropyPeers({
  required Iterable<SyncPeerState> peers,
  required Map<SyncCategory, List<SyncRecord>> local,
  required Set<SyncCategory> categories,
  required int Function() clock,
  required int antiEntropyIntervalMs,
  required int tombstoneRetentionMs,
  required SyncFingerprintLookup fingerprintOf,
}) async {
  final now = clock();
  final selected = <String>[];
  for (final peer in peers) {
    if (peer.snapshotId.isEmpty) continue;
    if (now - peer.fullPulledAt < antiEntropyIntervalMs) continue;
    if (await syncFingerprintDiffers(
      peerSnapshotId: peer.snapshotId,
      peerCategories: peer.categories,
      local: local,
      categories: categories,
      nowMs: clock(),
      tombstoneRetentionMs: tombstoneRetentionMs,
      fingerprintOf: fingerprintOf,
    )) {
      selected.add(peer.deviceId);
    }
  }
  return selected.toSet();
}

/// 内容指纹可复用条件：日志头部未推进、本轮没有落地远端记录、墓碑也没被
/// 裁掉时外发记录集与上轮完全相同，免掉逐条编码的 O(全库) 指纹计算。
bool isSyncSnapshotFingerprintReusable({
  required bool hasJournal,
  required String? previousSnapshotId,
  required int? previousSnapshotHead,
  required int journalHead,
  required int applied,
  required int refreshedCount,
  required int prunedCount,
}) =>
    hasJournal &&
    previousSnapshotId != null &&
    journalHead == previousSnapshotHead &&
    applied == 0 &&
    prunedCount == refreshedCount;

/// 记录数（指纹复用条件用，不改变视图）。
int countSyncRecords(Map<SyncCategory, List<SyncRecord>> records) {
  var total = 0;
  for (final list in records.values) {
    total += list.length;
  }
  return total;
}

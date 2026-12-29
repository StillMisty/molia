/// 轮次内的对端名册计算：落后量合并裁剪与成功 / 失败接触状态迁移。
///
/// 为什么单独成模块：这些都是「已有名册观测 + 一次接触结果 → 新观测」的
/// 纯状态迁移，规则集中后不会被拉取 / 载荷消费 / 推送任一路径写偏；名册
/// `Map` 与跨轮缓存仍由 `SyncRoundRunner` 唯一持有，这里通过参数读写。
library;

import '../../domain/models/device_sync.dart';
import 'sync_book.dart';
import 'sync_journal.dart';
import 'sync_round_types.dart';

/// 用本轮日志头部重算各对端的落后量并裁剪名册。
Future<List<SyncPeerState>> mergeSyncRoster({
  required Iterable<SyncPeerState> peers,
  required SyncJournalStore? journal,
  required int journalHead,
}) async {
  final merged = <SyncPeerState>[];
  for (final peer in peers) {
    if (peer.ackedSeq < 0 || journalHead <= peer.ackedSeq) {
      merged.add(peer.copyWith(clearBehind: true));
      continue;
    }
    final behind = journalHead - peer.ackedSeq;
    var behindBytes = peer.behindBytes;
    if (journal != null) {
      behindBytes = await journal.windowBytes(since: peer.ackedSeq);
    }
    merged.add(peer.copyWith(behindBy: behind, behindBytes: behindBytes));
  }
  return trimPeers(merged, syncPeerLimit);
}

/// 成功接触：刷新最近尝试与成功时间（探测应答 / 未变跳过 / 推送成功）。
///
/// 拉取成功不经过这里：载荷消费在落地时推进 `lastPullAt`。
/// [push] 标记本次是否真的发生了推送（探测应答 / 未变跳过不传）。
void applySyncPeerSuccess({
  required Map<String, SyncPeerState> peers,
  required String deviceId,
  required String kind,
  required SyncRoundPeerFailures peerFailures,
  required int Function() nowMs,
  bool push = false,
}) {
  if (deviceId.isEmpty) return;
  final existing = peers[deviceId] ?? SyncPeerState(deviceId: deviceId);
  final now = nowMs();
  if (push) {
    peerFailures.pushFailures.remove(deviceId);
    // 同一轮已经拉取失败：推送成功只说明「对方能收」，不代表「本机能读」。
    // 不能清 lastError / 推进 lastSuccessAt，否则设备详情会把拉取失败
    // 显示成已连接。lastPushAt 也不推进：本轮只带回执，不代表数据已拉通。
    // 载荷消费侧（sync_round_ingest.dart）对同一失败做另一半保护。
    if (peerFailures.pullFailures.contains(deviceId)) {
      peers[deviceId] = existing.copyWith(transport: kind, lastSeenAt: now);
      return;
    }
  } else {
    // 探测应答 / 未变跳过：一次成功接触，清掉两类失败标记。
    peerFailures.pushFailures.remove(deviceId);
    peerFailures.pullFailures.remove(deviceId);
  }
  peers[deviceId] = existing.copyWith(
    transport: kind,
    lastSeenAt: now,
    lastSuccessAt: now,
    lastPushAt: push ? now : existing.lastPushAt,
    clearLastError: true,
  );
}

/// 失败接触：只刷新最近尝试与失败原因，成功时间保持不变。
///
/// [pull] 决定记进哪个「本轮失败集合」：拉取失败需要压住随后只带回执的
/// 载荷；推送失败要在本轮结束重建名册时保留失败状态。
void applySyncPeerFailure({
  required Map<String, SyncPeerState> peers,
  required String deviceId,
  required String kind,
  required SyncRoundPeerFailures peerFailures,
  required int Function() nowMs,
  required SyncIssue issue,
  bool pull = false,
}) {
  if (deviceId.isEmpty) return;
  final existing = peers[deviceId] ?? SyncPeerState(deviceId: deviceId);
  if (pull) {
    peerFailures.pullFailures.add(deviceId);
  } else {
    peerFailures.pushFailures.add(deviceId);
  }
  peers[deviceId] = existing.copyWith(
    transport: kind,
    lastSeenAt: nowMs(),
    lastPullAt: existing.lastPullAt,
    lastPushAt: existing.lastPushAt,
    lastSuccessAt: existing.lastSuccessAt,
    lastError: issue,
  );
}

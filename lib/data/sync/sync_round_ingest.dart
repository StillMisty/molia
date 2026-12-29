/// 轮次内远端载荷的消费：增量游标 / ack / 缺口判定、强制交付与待提交游标。
///
/// 为什么单独成模块：同一轮可能消费多份载荷（拉取 + 入站推送 + 缺口二次
/// 拉取），把协议消费结果累加到待应用记录与待提交游标是固定规则；跨轮
/// 名册、版本登记与指纹回调由 `SyncRoundRunner` 显式传入，这里不持有
/// 任何跨轮状态，也不在应用成功前提交游标。
library;

import '../../domain/models/device_sync.dart';
import '../../domain/ports/sync_known_store.dart';
import 'peer_journal_protocol.dart';
import 'sync_book.dart';
import 'sync_round_exchange.dart';
import 'sync_round_types.dart';

class SyncRoundPayloadIngest {
  SyncRoundPayloadIngest({
    required this._state,
    required this._observeVersion,
    required this._peerOf,
    required this._putPeer,
    required this._fingerprintDiffers,
    required this._antiEntropyIntervalMs,
  });

  final SyncRoundState _state;
  final void Function(SyncVersion version) _observeVersion;
  final SyncPeerState Function(String deviceId) _peerOf;
  final void Function(String deviceId, SyncPeerState peer) _putPeer;
  final SyncFingerprintDiffers _fingerprintDiffers;
  final int _antiEntropyIntervalMs;

  /// 消费一份或多份载荷，返回本轮发现需要全量兜底的对端集合。
  Future<Set<String>> consume({
    required List<SyncRoundPayload> payloads,
    required Map<SyncCategory, List<SyncRecord>> remoteRecords,
    required Set<SyncKnownKey> forcedDelivery,
    required Map<String, int> pendingCursors,
    required Set<String> requestedFull,
    required bool antiEntropy,
    required Map<SyncCategory, List<SyncRecord>> local,
    required Set<SyncCategory> categories,
    required SyncRoundPeerFailures peerFailures,
    required int nowMs,
  }) async {
    final fullPeers = <String>{};
    final now = nowMs;
    for (final payload in payloads) {
      final envelope = payload.envelope;
      final peerId = envelope.deviceId;
      if (peerId.isEmpty) continue;
      final existing = _peerOf(peerId);
      // 吸收远端版本（含未获胜者与被跳过的载荷）：超前戳让本机下一次写入必胜。
      for (final list in envelope.payloadRecords.values) {
        for (final record in list) {
          _observeVersion(record.version);
        }
      }

      // 本轮已从同一对端接受过载荷时用待提交游标：同一轮里「拉取 + 入站推送」
      // 两份载荷不能各自从旧游标重新判缺口（会误判成缺口而重复全量拉取）。
      final pending = pendingCursors[peerId];
      final cursor = pending != null && pending > existing.cursorSeq
          ? pending
          : existing.cursorSeq;
      var ackedSeq = existing.ackedSeq;
      var fullPulledAt = existing.fullPulledAt;
      var nextCursor = cursor;
      var gap = false;
      if (envelope.isDelta) {
        // 游标语义（-1 夹到 0、连续条目、空窗口不算截断、缺口只推进到已接受
        // 位置）集中在协议模块：这里只把结果落到远端记录与待提交游标。
        final consumed = consumeJournalDelta(
          cursor: cursor,
          baseSeq: envelope.baseSeq,
          windowEnd: envelope.windowEnd,
          entries: envelope.journal ?? const <SyncJournalEntry>[],
        );
        for (final entry in consumed.accepted) {
          remoteRecords.putIfAbsent(entry.category, () => []).add(entry.record);
        }
        nextCursor = consumed.nextCursor;
        if (consumed.gap) {
          gap = true;
          fullPeers.add(peerId);
        }
      } else {
        // 全量快照：记录集整体应用，游标推进到快照覆盖的位置。
        final force = requestedFull.contains(peerId);
        for (final entry in envelope.records.entries) {
          if (entry.value.isEmpty) continue;
          remoteRecords.putIfAbsent(entry.key, () => []).addAll(entry.value);
          if (force) {
            for (final record in entry.value) {
              forcedDelivery.add((category: entry.key, key: record.key));
            }
          }
        }
        // 全量快照 = 权威全量视图：游标落在快照覆盖位置（**不取最大**）。
        // 对端日志重置时它的头部会变小，取最大会让游标悬空——之后 seq 更小
        // 的变更被永久跳过（静默分歧）。回退导致的重取是幂等的。
        nextCursor = envelope.journalHead;
        fullPulledAt = now;
      }
      if (nextCursor != cursor) {
        // 同一轮同一对端可能有多份载荷（拉取 + 入站推送）：以**后处理**的
        // 那份判定为准（全量快照的权威位置覆盖此前的增量推进），因此这里不做
        // 「取最大」——那会让重置后的回退永远提交不出去。
        pendingCursors[peerId] = nextCursor;
      }
      if (!gap) {
        // 对端载荷里的 ack 回执：它已消费本机 journal 到该位置（用于 compact）。
        final ack = envelope.acks[_state.deviceId];
        if (ack != null && ack > ackedSeq) ackedSeq = ack;
        // anti-entropy：对端内容指纹与本机不一致，而它的日志又没有本机缺的
        // 条目（游标已到头部）——静默分歧，取一次全量快照兜底；同一对端按
        // 节流间隔不频繁重拉（分歧仍会被修复）。
        if (antiEntropy &&
            envelope.snapshotId.isNotEmpty &&
            isPeerUpToDate(cursor: cursor, headSeq: envelope.journalHead) &&
            now - fullPulledAt >= _antiEntropyIntervalMs &&
            await _fingerprintDiffers(
              peerSnapshotId: envelope.snapshotId,
              peerCategories: envelope.categories,
              local: local,
              categories: categories,
            )) {
          fullPeers.add(peerId);
        }
      }

      final pullFailed = peerFailures.pullFailures.contains(peerId);
      final failed = peerFailures.pushFailures.contains(peerId) || pullFailed;
      _putPeer(
        peerId,
        existing.copyWith(
          name: envelope.deviceName.isNotEmpty ? envelope.deviceName : null,
          transport: payload.transport,
          lastSeenAt: now,
          // 本轮拉取失败过的设备：即使随后收到只带回执的载荷，也不刷新成功
          // 时间（失败不能伪装成成功接触）；游标 / ack 照常推进。显式传旧值
          // 而不是靠 copyWith 的 null = 保留。与 sync_round_peers.dart 中推送
          // 成功不得清掉拉取失败状态是同一规则的两半。
          lastPullAt: pullFailed ? existing.lastPullAt : now,
          lastSuccessAt: pullFailed ? existing.lastSuccessAt : now,
          lastPushAt: existing.lastPushAt,
          // 成功拉取 = 接触成功：清掉上一次的失败；本轮推送失败 / 拉取失败的
          // 对端保留状态。
          lastError: failed ? existing.lastError : null,
          clearLastError: !failed,
          ackedSeq: ackedSeq,
          snapshotId: envelope.snapshotId.isNotEmpty
              ? envelope.snapshotId
              : null,
          categories: envelope.categories.isNotEmpty
              ? envelope.categories
              : null,
          fullPulledAt: fullPulledAt > 0 ? fullPulledAt : null,
          clockSkewMs: envelope.producedAt > 0
              ? envelope.producedAt - now
              : null,
        ),
      );
    }
    return fullPeers;
  }
}

/// 快照 / 日志服务端语义：按对端游标返回全量快照或增量窗口。
///
/// 为什么单独成模块：快照构建（fresh 收集 → 墓碑裁剪 → 指纹）与日志窗口
/// 边界（游标落后 / 超前回全量、空窗口边界）是协议应答规则，不依赖轮次
/// 阶段结果；`_lastEnvelope` 等跨轮缓存仍归 `SyncRoundRunner`，这里每次
/// 由调用方显式传入可复用的快照，不持有第二份缓存。
library;

import '../../domain/models/device_sync.dart';
import 'peer_journal_protocol.dart';
import 'sync_book.dart';
import 'sync_journal.dart';
import 'sync_record_pipeline.dart';
import 'sync_round_exchange.dart';

/// 共享快照构建结果：外发 / 应答 envelope 与用于变更指纹的原始收集视图。
class SyncRoundSnapshotBuild {
  const SyncRoundSnapshotBuild({
    required this.envelope,
    required this.refreshed,
  });

  final SyncEnvelope envelope;
  final Map<SyncCategory, List<SyncRecord>> refreshed;
}

class SyncRoundSnapshotService {
  SyncRoundSnapshotService({
    required this._state,
    required this._pipeline,
    required this._journal,
    required this._nowMs,
    required this._fingerprintOf,
    required this._acks,
    required this._tombstoneRetentionMs,
  });

  final SyncRoundState _state;
  final SyncRecordPipeline _pipeline;
  final SyncJournalStore? _journal;
  final int Function() _nowMs;
  final Future<String> Function(Map<SyncCategory, List<SyncRecord>> records)
  _fingerprintOf;
  final Map<String, int> Function() _acks;
  final int _tombstoneRetentionMs;

  /// 全量快照（局域网 `GET /snapshot` 与 bootstrap 兜底）。
  ///
  /// [cachedSnapshot] 是取值回调：调用方在真正组装应答时读取缓存，避免在
  /// 等待日志序号期间把旧快照与新日志头拼在一起。
  Future<SyncEnvelope> serveSnapshot({
    required SyncEnvelope? Function() cachedSnapshot,
  }) async =>
      cachedSnapshot() ??
      await _buildLiveSnapshot(categories: _state.enabledCategories);

  /// 按请求游标返回增量窗口；日志缺失或游标落后时回全量快照。
  Future<SyncEnvelope> serveJournal({
    required int since,
    required SyncEnvelope? Function() cachedSnapshot,
  }) async {
    final journal = _journal;
    if (journal == null) {
      return serveSnapshot(cachedSnapshot: cachedSnapshot);
    }
    final baseSeq = await journal.baseSeq();
    if (chooseJournalServeMode(
          since: since,
          baseSeq: baseSeq,
          headSeq: await journal.headSeq(),
        ) ==
        JournalServeMode.fullSnapshot) {
      return serveSnapshot(cachedSnapshot: cachedSnapshot);
    }
    final snapshot =
        cachedSnapshot() ??
        await _buildLiveSnapshot(categories: _state.enabledCategories);
    return buildSyncJournalWindowEnvelope(
      journal: journal,
      since: since,
      baseSeq: baseSeq,
      deviceId: _state.deviceId,
      deviceName: _state.deviceName,
      producedAt: _nowMs(),
      snapshotId: snapshot.snapshotId,
      acks: snapshot.acks,
      categories: snapshot.categories,
    );
  }

  /// 收集 → 墓碑裁剪 → 指纹 → envelope 的唯一组装实现（publish 与 serve 共用）。
  ///
  /// [fresh] 由调用方决定：serve 的全量快照必须拿适配器整份视图（会话等类别
  /// 在增量模式下可能返回不含 tracks 的游标记录，不能作为 bootstrap）；
  /// publish 重新收集时沿用增量缓存。[previousSnapshotId] /
  /// [previousSnapshotHead] / [applied] 只在 publish 传入，用于日志头未推进
  /// 且没有落地远端记录时复用上轮指纹。
  Future<SyncRoundSnapshotBuild> buildSnapshot({
    required Set<SyncCategory> categories,
    required bool fresh,
    required int journalHead,
    required int baseSeq,
    String? previousSnapshotId,
    int? previousSnapshotHead,
    int applied = 0,
  }) async {
    final refreshed = await _pipeline.collect(categories, fresh: fresh);
    final collected = SyncEnvelope(
      deviceId: _state.deviceId,
      deviceName: _state.deviceName,
      producedAt: _nowMs(),
      records: refreshed,
    );
    final pruned = collected.pruneTombstones(
      now: _nowMs(),
      tombstoneRetentionMs: _tombstoneRetentionMs,
    );
    final reusable = isSyncSnapshotFingerprintReusable(
      hasJournal: _journal != null,
      previousSnapshotId: previousSnapshotId,
      previousSnapshotHead: previousSnapshotHead,
      journalHead: journalHead,
      applied: applied,
      refreshedCount: countSyncRecords(refreshed),
      prunedCount: countSyncRecords(pruned.records),
    );
    final snapshotId = reusable
        ? previousSnapshotId!
        : await _fingerprintOf(pruned.records);
    final envelope = SyncEnvelope(
      deviceId: pruned.deviceId,
      deviceName: pruned.deviceName,
      producedAt: pruned.producedAt,
      records: pruned.records,
      journalHead: journalHead,
      baseSeq: baseSeq,
      acks: _acks(),
      categories: [for (final category in categories) category.name],
    ).withSnapshotId(snapshotId);
    return SyncRoundSnapshotBuild(envelope: envelope, refreshed: refreshed);
  }

  Future<SyncEnvelope> _buildLiveSnapshot({
    required Set<SyncCategory> categories,
  }) async {
    final journal = _journal;
    final head = journal == null ? 0 : await journal.headSeq();
    final base = journal == null ? 0 : await journal.baseSeq();
    final build = await buildSnapshot(
      categories: categories,
      fresh: true,
      journalHead: head,
      baseSeq: base,
    );
    return build.envelope;
  }
}

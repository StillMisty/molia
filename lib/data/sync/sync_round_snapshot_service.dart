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
    final entries = await journal.window(since: since);
    final bounds = journalWindowBounds(entries);
    return SyncEnvelope(
      deviceId: _state.deviceId,
      deviceName: _state.deviceName,
      producedAt: _nowMs(),
      snapshotId: snapshot.snapshotId,
      journalHead: await journal.headSeq(),
      baseSeq: baseSeq,
      windowStart: bounds.windowStart,
      windowEnd: bounds.windowEnd,
      journal: entries,
      acks: snapshot.acks,
      categories: snapshot.categories,
    );
  }

  Future<SyncEnvelope> _buildLiveSnapshot({
    required Set<SyncCategory> categories,
  }) async {
    final journal = _journal;
    final head = journal == null ? 0 : await journal.headSeq();
    final base = journal == null ? 0 : await journal.baseSeq();
    // 全量快照必须拿适配器的整份视图：会话等类别在增量模式下可能返回
    // 不含 tracks 的游标记录，不能作为新 / 落后对端的 bootstrap。
    final records = await _pipeline.collect(categories, fresh: true);
    final collected = SyncEnvelope(
      deviceId: _state.deviceId,
      deviceName: _state.deviceName,
      producedAt: _nowMs(),
      records: records,
    );
    final pruned = collected.pruneTombstones(
      now: _nowMs(),
      tombstoneRetentionMs: _tombstoneRetentionMs,
    );
    final snapshotId = await _fingerprintOf(pruned.records);
    return SyncEnvelope(
      deviceId: pruned.deviceId,
      deviceName: pruned.deviceName,
      producedAt: pruned.producedAt,
      records: pruned.records,
      journalHead: head,
      baseSeq: base,
      acks: _acks(),
      categories: [for (final category in categories) category.name],
    ).withSnapshotId(snapshotId);
  }
}

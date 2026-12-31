import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../../domain/models/device_sync.dart';
import '../../../services/ai/ai_recommendation_store.dart';
import '../sync_adapter.dart';
import '../sync_book.dart';
import '../sync_journal.dart';
import '../sync_stamp.dart';

/// AI 推荐历史适配器（`aiDj` 类别）。
///
/// - 记录键 = 批次 id；批次 JSON 不含 LLM 原始返回与提示词（只存内存），
///   含曲目原始 payload，因此单批可达数百 KB、按大类别处理（蜂窝小类别轮
///   不收集）；
/// - 版本 = 内容哈希变化时向发号器现取的版本戳；登记在同步状态里跨轮稳定；
/// - active 指针作为单例记录（[SyncRecordKeys.activeAiBatchKey]），首次为空
///   用零值戳，避免新设备加入时用自己的「空 active」清掉对端；
/// - 删除（本地保留策略 / 用户删除 / 清空）登记墓碑并传播；远端墓碑只删
///   对应批次，不改其它历史；
/// - 远端应用经 [AiRecommendationStore.applySyncedHistory] 一次写索引，并
///   回调 [onApplied] 让 Provider 重读内存索引（不触发本地变更，避免回环）。
class AiDjSyncAdapter implements CategoryScopedSyncAdapter {
  AiDjSyncAdapter({
    required this._store,
    required this._state,
    this._journal,
    this._onApplied,
  });

  final AiRecommendationStore _store;
  final SyncStampLedger _state;

  SyncStampTable get _batches => _state.table(SyncStampTableKind.aiBatches);

  /// 增量日志（可选）：本地变化在 collect 时补写，让已连接的对端不必等
  /// 全量快照。
  final SyncJournalAppender? _journal;
  final Future<void> Function()? _onApplied;

  @override
  Set<SyncCategory> get categories => const {SyncCategory.aiDj};

  @override
  bool get ready => true;

  @override
  Future<Map<SyncCategory, List<SyncRecord>>> collect({bool fresh = false}) =>
      collectForCategories(categories, fresh: fresh);

  @override
  Future<Map<SyncCategory, List<SyncRecord>>> collectForCategories(
    Set<SyncCategory> categories, {
    bool fresh = false,
  }) async {
    if (!categories.contains(SyncCategory.aiDj)) return const {};
    final index = await _store.loadIndex();
    final indexIds = {for (final entry in index.entries) entry.id};
    final current = <String, ({StoredAiBatch batch, String hash})>{};
    for (final entry in index.entries) {
      final batch = await _store.loadBatch(entry.id);
      // 索引有条目但载荷读失败不算删除：瞬时 IO 失败不能把对端的历史也删掉。
      if (batch == null) continue;
      current[entry.id] = (batch: batch, hash: _hashOf(batch));
    }

    final changes = <SyncJournalChange>[];
    final registrations = <String, SyncStamp>{};
    final removedStamps = <String>{};
    final removedTombstones = <String>{};
    final newTombstones = <String, SyncStamp>{};
    final records = <SyncRecord>[];

    // 上轮登记过、本轮索引里也没有 = 本地删除（含保留策略裁剪）。
    for (final id in _batches.stamps.keys.toList()) {
      if (indexIds.contains(id)) continue;
      final version = _state.stampIssuer.next();
      newTombstones[id] = SyncStamp(version: version);
      removedStamps.add(id);
      changes.add((
        category: SyncCategory.aiDj,
        record: SyncRecord.tombstone(
          key: id,
          version: version,
          deletedAt: version.physical,
        ),
      ));
    }

    for (final entry in current.entries) {
      final id = entry.key;
      final stamp = _batches.stamps[id];
      final tombstone = _batches.tombstones[id];
      final unchanged =
          tombstone == null && stamp != null && stamp.hash == entry.value.hash;
      final version = unchanged ? stamp.version : _state.stampIssuer.next();
      if (!unchanged) {
        registrations[id] = SyncStamp(hash: entry.value.hash, version: version);
      }
      if (tombstone != null) removedTombstones.add(id);
      final record = SyncRecord(
        key: id,
        version: version,
        data: entry.value.batch.toJson(),
      );
      records.add(record);
      if (!unchanged) {
        changes.add((category: SyncCategory.aiDj, record: record));
      }
    }

    // 仍然生效的墓碑（当前索引里没有同名批次）。
    for (final entry in {..._batches.tombstones, ...newTombstones}.entries) {
      if (indexIds.contains(entry.key)) continue;
      records.add(
        SyncRecord.tombstone(
          key: entry.key,
          version: entry.value.version,
          deletedAt: entry.value.version.physical,
        ),
      );
    }

    // active 指针：首次为空用零值戳（新设备不能用自己的空值压掉对端）。
    final activeId = index.activeBatchId;
    final activeHash = activeId ?? '';
    final storedActive = _batches.active;
    final SyncStamp effectiveActive;
    var activeChanged = false;
    if (storedActive == null) {
      if (activeId == null) {
        effectiveActive = SyncStamp(hash: '', version: SyncVersion.zero);
      } else {
        effectiveActive = SyncStamp(
          hash: activeHash,
          version: _state.stampIssuer.next(),
        );
        activeChanged = true;
      }
    } else if (storedActive.hash != activeHash) {
      effectiveActive = SyncStamp(
        hash: activeHash,
        version: _state.stampIssuer.next(),
      );
      activeChanged = true;
    } else {
      effectiveActive = storedActive;
    }
    final activeRecord = SyncRecord(
      key: SyncRecordKeys.activeAiBatchKey,
      version: effectiveActive.version,
      data: {'id': activeId},
    );
    records.add(activeRecord);
    if (activeChanged) {
      changes.add((category: SyncCategory.aiDj, record: activeRecord));
    }

    // 先追加日志、后写登记：追加失败时保留旧登记，下一轮仍能检测到变更。
    final journal = _journal;
    if (journal != null && changes.isNotEmpty) {
      await journal.appendAll(changes);
    }
    for (final id in removedStamps) {
      _batches.remove(id);
    }
    for (final id in removedTombstones) {
      _batches.removeTombstone(id);
    }
    for (final entry in registrations.entries) {
      _batches.put(entry.key, entry.value);
    }
    for (final entry in newTombstones.entries) {
      _batches.putTombstone(entry.key, entry.value);
    }
    if (storedActive == null ||
        storedActive.hash != effectiveActive.hash ||
        storedActive.version != effectiveActive.version) {
      _batches.setActive(effectiveActive);
    }
    return {SyncCategory.aiDj: records};
  }

  @override
  Future<SyncApplyOutcome> apply(
    Map<SyncCategory, List<SyncRecord>> records,
  ) async {
    final list = records[SyncCategory.aiDj] ?? const <SyncRecord>[];
    if (list.isEmpty) return SyncApplyOutcome.none;

    final localStamps = <String, SyncStamp>{..._batches.stamps};
    final localTombstones = <String, SyncStamp>{..._batches.tombstones};
    final acceptedBatches = <String, StoredAiBatch>{};
    final deletedKeys = <String>{};
    var skipped = 0;

    var localActive = _batches.active;
    var activeSpecified = false;
    String? activeId;
    SyncVersion? activeVersion;

    for (final record in list) {
      if (record.key == SyncRecordKeys.activeAiBatchKey) {
        final raw = record.deleted ? null : record.data?['id']?.toString();
        final target = raw == null || raw.isEmpty ? null : raw;
        final effective = target ?? '';
        if (localActive != null) {
          if (localActive.version.isNewerThan(record.version)) {
            skipped++;
            continue;
          }
          if (localActive.version == record.version &&
              localActive.hash == effective) {
            skipped++;
            continue;
          }
        }
        localActive = SyncStamp(hash: effective, version: record.version);
        activeSpecified = true;
        activeId = target;
        activeVersion = record.version;
        continue;
      }

      final key = record.key;
      if (record.deleted) {
        // 墓碑 LWW：本地较新（或同版本）的批次 / 墓碑不能被陈旧删除抹掉。
        final stamp = localStamps[key];
        if (stamp != null && !record.version.isNewerThan(stamp.version)) {
          skipped++;
          continue;
        }
        final tombstone = localTombstones[key];
        if (tombstone != null &&
            !record.version.isNewerThan(tombstone.version)) {
          skipped++;
          continue;
        }
        acceptedBatches.remove(key);
        deletedKeys.add(key);
        localTombstones[key] = SyncStamp(version: record.version);
        localStamps.remove(key);
        continue;
      }

      final batch = StoredAiBatch.fromJson(record.data);
      if (batch == null || batch.id.isEmpty || batch.id != record.key) {
        skipped++;
        continue;
      }
      final hash = _hashOf(batch);
      final tombstone = localTombstones[batch.id];
      if (tombstone != null && !record.version.isNewerThan(tombstone.version)) {
        // 本地墓碑不旧于入站批次：旧备份 / 陈旧对端不能复活已删除批次。
        skipped++;
        continue;
      }
      final stamp = localStamps[batch.id];
      if (stamp != null) {
        if (stamp.version.isNewerThan(record.version)) {
          skipped++;
          continue;
        }
        if (stamp.version == record.version && stamp.hash == hash) {
          // 同版本同内容：确认本地实际内容也一致才幂等跳过（文件缺失 /
          // 被直接改写时仍需按权威视图修回）。
          final pending = acceptedBatches[batch.id];
          if (pending != null) {
            if (_hashOf(pending) == hash) {
              skipped++;
              continue;
            }
          } else {
            final current = await _store.loadBatch(batch.id);
            if (current != null && _hashOf(current) == hash) {
              skipped++;
              continue;
            }
          }
        }
      }
      acceptedBatches[batch.id] = batch;
      deletedKeys.remove(batch.id);
      localStamps[batch.id] = SyncStamp(hash: hash, version: record.version);
      localTombstones.remove(batch.id);
    }

    if (acceptedBatches.isEmpty && deletedKeys.isEmpty && !activeSpecified) {
      return SyncApplyOutcome(skipped: skipped);
    }

    final result = await _store.applySyncedHistory(
      batches: acceptedBatches.values.toList(),
      deletedIds: deletedKeys,
      activeSpecified: activeSpecified,
      activeBatchId: activeId,
    );
    if (!result.ok) {
      // 写回失败要让轮次把入站快照放回队列重试，不能登记成「已应用」。
      throw StateError('AI 推荐历史写回失败');
    }

    for (final id in deletedKeys) {
      _batches.remove(id);
      final stamp = localTombstones[id];
      if (stamp != null) _batches.putTombstone(id, stamp);
    }
    for (final id in acceptedBatches.keys) {
      final stamp = localStamps[id];
      if (stamp != null) _batches.put(id, stamp);
      _batches.removeTombstone(id);
    }
    if (activeSpecified && activeVersion != null) {
      // 登记最终 active：远端指向未落地批次时会落到 null，下一轮 collect
      // 用新版本把这个纠正发回去。
      _batches.setActive(
        SyncStamp(hash: result.activeBatchId ?? '', version: activeVersion),
      );
    }
    try {
      await _onApplied?.call();
    } catch (_) {
      // 重载失败只影响本机 UI 新鲜度，不能把已落地的记录变成失败。
    }
    return SyncApplyOutcome(
      applied:
          acceptedBatches.length +
          deletedKeys.length +
          (activeSpecified ? 1 : 0),
      skipped: skipped,
    );
  }

  static String _hashOf(StoredAiBatch batch) =>
      sha1.convert(utf8.encode(jsonEncode(batch.toJson()))).toString();
}

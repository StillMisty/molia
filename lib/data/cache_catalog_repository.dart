/// 设备本地缓存目录仓库（drift `cache_entries` 表）。
///
/// 只做行 ↔ 领域模型映射与批量读写；对账 / 状态迁移 / 内存视图在
/// `CacheCatalog`。该表不参与同步、不写同步日志，也不在
/// `MoliaDatabase.maxSyncVersion()` 的扫描范围内。
library;

import 'package:drift/drift.dart';

import '../domain/models/cache_catalog.dart';
import '../domain/ports/cache_catalog.dart';
import 'molia_database.dart';

class CacheCatalogRepository implements CacheCatalogPersistence {
  /// [databaseProvider] 仅测试注入（内存 drift 库）；生产懒打开主库。
  CacheCatalogRepository({MoliaDatabase Function()? databaseProvider})
    : _databaseProvider = databaseProvider ?? (() => MoliaDatabase.instance);

  final MoliaDatabase Function() _databaseProvider;

  MoliaDatabase get _db => _databaseProvider();

  @override
  Future<List<CacheCatalogEntry>> loadAll() async {
    final rows = await (_db.select(
      _db.cacheEntries,
    )..orderBy([(t) => OrderingTerm.asc(t.partition)])).get();
    return [for (final row in rows) _fromRow(row)];
  }

  @override
  Future<void> upsertAll(List<CacheCatalogEntry> entries) async {
    if (entries.isEmpty) return;
    await _db.transaction(() async {
      for (final entry in entries) {
        await _db
            .into(_db.cacheEntries)
            .insert(
              CacheEntriesCompanion.insert(
                partition: entry.partition,
                fileName: entry.fileName,
                bytes: Value(entry.bytes),
                state: entry.state.name,
                createdAt: entry.createdAt,
                lastAccessAt: entry.lastAccessAt,
                sourceKey: Value(entry.sourceKey ?? ''),
                songId: Value(entry.songId ?? ''),
                quality: Value(entry.quality ?? ''),
              ),
              mode: InsertMode.insertOrReplace,
            );
      }
    });
  }

  @override
  Future<void> removeAll(Iterable<CacheCatalogKey> keys) async {
    final list = keys.toList(growable: false);
    if (list.isEmpty) return;
    await _db.transaction(() async {
      for (final key in list) {
        await (_db.delete(_db.cacheEntries)..where(
              (t) =>
                  t.partition.equals(key.partition) &
                  t.fileName.equals(key.fileName),
            ))
            .go();
      }
    });
  }

  static CacheCatalogEntry _fromRow(CacheEntryRow row) => CacheCatalogEntry(
    partition: row.partition,
    fileName: row.fileName,
    bytes: row.bytes,
    state: row.state == CacheEntryState.ready.name
        ? CacheEntryState.ready
        : CacheEntryState.writing,
    createdAt: row.createdAt,
    lastAccessAt: row.lastAccessAt,
    sourceKey: row.sourceKey.isEmpty ? null : row.sourceKey,
    songId: row.songId.isEmpty ? null : row.songId,
    quality: row.quality.isEmpty ? null : row.quality,
  );
}

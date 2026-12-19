/// 设备本地缓存目录服务：内存视图 + 写串行 + 持久化端口。
///
/// 为什么需要服务层：音频缓存查询（索引 / 单曲占用 / 命中音质）每次都要
/// 读取完整缓存条目，直接打库或每次列举目录都太重；这里在首次使用时装一次
/// 全表到内存，之后查询走内存，写入 / 对账按顺序写穿 [CacheCatalogPersistence]。
/// 对账失败 / 读写失败由调用方（`AudioCacheStore` / `CacheService`）决定
/// 降级策略，本类不偷偷吞掉持久化失败。
library;

import 'dart:async';

import '../domain/models/cache_catalog.dart';
import '../domain/ports/cache_catalog.dart';

class CacheCatalog {
  CacheCatalog({required this._persistence, DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  /// 仅测试 / 无数据库场景使用的内存实现（生产必须注入 drift 仓库）。
  factory CacheCatalog.inMemory({DateTime Function()? clock}) => CacheCatalog(
    persistence: InMemoryCacheCatalogPersistence(),
    clock: clock,
  );

  final CacheCatalogPersistence _persistence;
  final DateTime Function() _clock;

  final Map<String, CacheCatalogEntry> _entries = {};
  bool _loaded = false;
  Future<void>? _loadFuture;
  Future<void> _writeTail = Future<void>.value();

  /// 当前时钟（毫秒），供调用方构造条目。
  int nowMs() => _clock().millisecondsSinceEpoch;

  Future<void> _ensureLoaded() async {
    if (_loaded) return;
    final future = _loadFuture ??= _load();
    try {
      await future;
    } catch (_) {
      // 载入失败不记为已加载：下一次查询 / 写入会重试。
      if (identical(_loadFuture, future)) _loadFuture = null;
      rethrow;
    }
  }

  Future<void> _load() async {
    final rows = await _persistence.loadAll();
    _entries
      ..clear()
      ..addEntries([for (final row in rows) MapEntry(row.key, row)]);
    _loaded = true;
  }

  Future<T> _serialize<T>(Future<T> Function() action) {
    final run = _writeTail.then((_) => action());
    _writeTail = run.then<void>((_) {}, onError: (Object _) {});
    return run;
  }

  /// 全部分区或指定分区的条目快照（按 key 排序）。
  Future<List<CacheCatalogEntry>> entries({
    String? partition,
    CacheEntryState? state,
  }) async {
    await _ensureLoaded();
    final list = [
      for (final entry in _entries.values)
        if ((partition == null || entry.partition == partition) &&
            (state == null || entry.state == state))
          entry,
    ]..sort((a, b) => a.key.compareTo(b.key));
    return list;
  }

  /// 完整就绪条目的 `fileName → bytes` 索引。
  Future<Map<String, int>> readyIndex(String partition) async {
    final rows = await entries(
      partition: partition,
      state: CacheEntryState.ready,
    );
    return {for (final row in rows) row.fileName: row.bytes};
  }

  /// 批量 upsert（按键覆盖）。
  Future<void> upsertAll(Iterable<CacheCatalogEntry> entries) async {
    final list = entries.toList(growable: false);
    if (list.isEmpty) return;
    await _ensureLoaded();
    await _serialize(() async {
      await _persistence.upsertAll(list);
      for (final entry in list) {
        _entries[entry.key] = entry;
      }
    });
  }

  /// 批量删除；不存在的键静默忽略。
  Future<void> removeAll(Iterable<CacheCatalogKey> keys) async {
    final list = keys.toList(growable: false);
    if (list.isEmpty) return;
    await _ensureLoaded();
    await _serialize(() async {
      final existing = [
        for (final key in list)
          if (_entries.containsKey('${key.partition}:${key.fileName}')) key,
      ];
      if (existing.isEmpty) return;
      await _persistence.removeAll(existing);
      for (final key in existing) {
        _entries.remove('${key.partition}:${key.fileName}');
      }
    });
  }

  /// 删除某分区内满足条件的条目。
  Future<void> removeWhere(
    String partition,
    bool Function(CacheCatalogEntry entry) test,
  ) async {
    await _ensureLoaded();
    final keys = [
      for (final entry in _entries.values)
        if (entry.partition == partition && test(entry))
          (partition: entry.partition, fileName: entry.fileName),
    ];
    await removeAll(keys);
  }

  /// 刷新某条目的最近访问时间（不存在时忽略）。
  Future<void> touch(String partition, String fileName, DateTime at) async {
    await _ensureLoaded();
    await _serialize(() async {
      final key = '$partition:$fileName';
      final current = _entries[key];
      if (current == null) return;
      final updated = current.copyWith(lastAccessAt: at.millisecondsSinceEpoch);
      if (updated == current) return;
      await _persistence.upsertAll([updated]);
      _entries[key] = updated;
    });
  }

  /// 以完整扫描结果替换某分区（对账用）：新增 / 变化条目 upsert，缺失条目
  /// remove；无变化时不写库。返回是否发生了变更。
  Future<bool> replacePartition(
    String partition,
    Iterable<CacheCatalogEntry> entries,
  ) async {
    final desired = <String, CacheCatalogEntry>{
      for (final entry in entries) entry.fileName: entry,
    };
    await _ensureLoaded();
    return _serialize(() async {
      final existing = <String, CacheCatalogEntry>{
        for (final entry in _entries.values)
          if (entry.partition == partition) entry.fileName: entry,
      };
      final upserts = <CacheCatalogEntry>[];
      for (final entry in desired.values) {
        final old = existing[entry.fileName];
        if (old == entry) continue;
        upserts.add(entry);
      }
      final removals = <CacheCatalogKey>[
        for (final fileName in existing.keys)
          if (!desired.containsKey(fileName))
            (partition: partition, fileName: fileName),
      ];
      if (upserts.isEmpty && removals.isEmpty) return false;
      if (upserts.isNotEmpty) await _persistence.upsertAll(upserts);
      if (removals.isNotEmpty) await _persistence.removeAll(removals);
      for (final entry in upserts) {
        _entries[entry.key] = entry;
      }
      for (final key in removals) {
        _entries.remove('${key.partition}:${key.fileName}');
      }
      return true;
    });
  }
}

/// 内存缓存目录持久化：无数据库的单测 / 降级场景显式注入。
class InMemoryCacheCatalogPersistence implements CacheCatalogPersistence {
  final Map<String, CacheCatalogEntry> _rows = {};

  @override
  Future<List<CacheCatalogEntry>> loadAll() async => _rows.values.toList();

  @override
  Future<void> upsertAll(List<CacheCatalogEntry> entries) async {
    for (final entry in entries) {
      _rows[entry.key] = entry;
    }
  }

  @override
  Future<void> removeAll(Iterable<CacheCatalogKey> keys) async {
    for (final key in keys) {
      _rows.remove('${key.partition}:${key.fileName}');
    }
  }
}

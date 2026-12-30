import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;
// flutter_cache_manager 是 cached_network_image 的传递依赖；封面缓存门面
// 需要直接使用其元数据仓库接口与对象模型。
// ignore: depend_on_referenced_packages
import 'package:flutter_cache_manager/flutter_cache_manager.dart';

/// 封面缓存元数据仓库代理：读写委托真实仓库，并承担两项封面专用语义：
/// - 禁用 flutter_cache_manager 内部的超容量 / 过期查询（改由
///   CacheService.enforceArtworkPolicy 的 sweep 按运行期策略统一执行）；
/// - 串行化全部写操作，为索引清理提供「按快照内容条件删除」的原子校验。
///
/// 测试入口：按生产装配包装真实仓库，验证「只 touch 不写」策略。
@visibleForTesting
CacheInfoRepository wrapArtworkRepository(CacheInfoRepository repo) =>
    ArtworkCacheMetadataRepository(repo);

class ArtworkCacheMetadataRepository implements CacheInfoRepository {
  ArtworkCacheMetadataRepository(this._inner);

  final CacheInfoRepository _inner;

  /// 底层仓库的打开结果（成功 / 失败都共享同一个 Future）。
  ///
  /// `CacheStore` 构造时才开始 `repo.open()`，而启动 sweep 是 fire-and-forget：
  /// sweep 可能在 open 完成前直接查 `getAllObjects()`。Android 的 SQLite 仓库
  /// 在 open 前 `db` 还是 null，直接查会抛「Null check operator used on a
  /// null value」。所有委托入口先等这份 Future，避免把「尚未打开」当成
  /// 「索引为空 / 损坏」。
  Future<bool>? _opened;

  /// 写操作串行队列尾：所有会修改索引的调用都排队执行，保证条件删除在
  /// 「复读当前对象 → 校验 → 删除」之间不会被同一包装层的刷新写入插队。
  Future<void> _writeTail = Future<void>.value();

  @override
  Future<bool> open() => _opened ??= _inner.open();

  Future<void> _ensureOpen() async {
    await open();
  }

  Future<T> _serialized<T>(Future<T> Function() action) async {
    final previous = _writeTail;
    final gate = Completer<void>();
    _writeTail = gate.future;
    await previous;
    try {
      return await action();
    } finally {
      gate.complete();
    }
  }

  /// 命中缓存时 flutter_cache_manager 会立刻用「只改了 touched」的对象回调
  /// 这里；JSON 元数据仓库每次写都要重写整个文件。内容字段没变就跳过写入，
  /// 直接返回旧对象——封面淘汰按文件 mtime，不依赖 touched。
  @override
  Future<dynamic> updateOrInsert(CacheObject cacheObject) {
    return _serialized(() async {
      await _ensureOpen();
      final existing = await _inner.get(cacheObject.key);
      if (existing != null && _sameContent(existing, cacheObject)) {
        return existing;
      }
      // 条件删除清掉旧行后，排队中的同 key 刷新可能仍带着旧 id；此时按
      // 新对象插入，避免 update 落在已删除的行上丢失索引。
      if (existing == null && cacheObject.id != null) {
        return _inner.updateOrInsert(
          CacheObject(
            cacheObject.url,
            key: cacheObject.key,
            relativePath: cacheObject.relativePath,
            validTill: cacheObject.validTill,
            eTag: cacheObject.eTag,
            length: cacheObject.length,
            touched: cacheObject.touched,
          ),
        );
      }
      return _inner.updateOrInsert(cacheObject);
    });
  }

  static bool _sameContent(CacheObject a, CacheObject b) =>
      a.url == b.url &&
      a.key == b.key &&
      a.relativePath == b.relativePath &&
      a.validTill == b.validTill &&
      a.eTag == b.eTag &&
      a.length == b.length &&
      a.id == b.id;

  /// 仅删除与快照内容完全一致的条目，返回实际删除数。
  ///
  /// 先按 key 复读当前对象并校验 id / relativePath 等内容未变，再批量删除：
  /// 扫描快照之后同 key 被刷新（新文件路径、新 id 或新有效期）时跳过，
  /// 避免误删刚写入的新索引。包装层串行化全部写操作提供了生产路径上的
  /// 原子性；`CacheInfoRepository` 接口本身没有 CAS 原语，若绕过包装层直接
  /// 操作底层仓库，复读与删除之间仍有窄窗口（生产只有该包装层持有 repo）。
  Future<int> deleteUnchanged(Iterable<CacheObject> expected) {
    return _serialized(() async {
      await _ensureOpen();
      // 一次读取当前索引（SQLite 单次查询 / JSON 单次内存遍历），避免逐条
      // get 在大批量失效条目时退化成 O(n²)。
      final currentByKey = <String, CacheObject>{
        for (final object in await _inner.getAllObjects()) object.key: object,
      };
      final ids = <int>[];
      for (final object in expected) {
        final id = object.id;
        if (id == null) continue;
        final current = currentByKey[object.key];
        if (current == null || !_sameContent(current, object)) continue;
        ids.add(id);
      }
      if (ids.isEmpty) return 0;
      return _inner.deleteAll(ids);
    });
  }

  @override
  Future<CacheObject> insert(
    CacheObject cacheObject, {
    bool setTouchedToNow = true,
  }) {
    return _serialized(() async {
      await _ensureOpen();
      return _inner.insert(cacheObject, setTouchedToNow: setTouchedToNow);
    });
  }

  @override
  Future<CacheObject?> get(String key) async {
    await _ensureOpen();
    return _inner.get(key);
  }

  @override
  Future<int> delete(int id) {
    return _serialized(() async {
      await _ensureOpen();
      return _inner.delete(id);
    });
  }

  @override
  Future<int> deleteAll(Iterable<int> ids) {
    return _serialized(() async {
      await _ensureOpen();
      return _inner.deleteAll(ids);
    });
  }

  @override
  Future<int> update(CacheObject cacheObject, {bool setTouchedToNow = true}) {
    return _serialized(() async {
      await _ensureOpen();
      return _inner.update(cacheObject, setTouchedToNow: setTouchedToNow);
    });
  }

  @override
  Future<List<CacheObject>> getAllObjects() async {
    await _ensureOpen();
    return _inner.getAllObjects();
  }

  @override
  Future<List<CacheObject>> getObjectsOverCapacity(int capacity) async =>
      const [];

  @override
  Future<List<CacheObject>> getOldObjects(Duration maxAge) async => const [];

  @override
  Future<bool> close() async {
    await _ensureOpen();
    return _inner.close();
  }

  @override
  Future<bool> exists() async {
    await _ensureOpen();
    return _inner.exists();
  }

  @override
  Future<void> deleteDataFile() async {
    await _ensureOpen();
    await _inner.deleteDataFile();
  }
}

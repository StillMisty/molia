/// 设备本地缓存目录（cache catalog）的持久化端口。
///
/// 只做整表读取 / 批量写入 / 批量删除：对账、状态迁移与失败语义都在
/// `CacheCatalog` 服务里，测试可注入假实现，不依赖真实数据库。
library;

import '../models/cache_catalog.dart';

/// 缓存条目的唯一键（`partition + fileName`）。
typedef CacheCatalogKey = ({String partition, String fileName});

abstract interface class CacheCatalogPersistence {
  /// 全部缓存条目（顺序不敏感）。
  Future<List<CacheCatalogEntry>> loadAll();

  /// 按 `(partition, fileName)` 幂等 upsert。
  Future<void> upsertAll(List<CacheCatalogEntry> entries);

  /// 按键删除；不存在的键静默忽略。
  Future<void> removeAll(Iterable<CacheCatalogKey> keys);
}

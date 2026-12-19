/// 活跃缓存路径租约：写入 / 拷贝期间保护缓存文件不被清理误删。
///
/// 清理策略只看 mtime / `protectAge` 会把刚创建的 `.part` / `.predl`
/// 当成普通文件，也可能把正在拷出的完整缓存删掉；清理前先登记租约，释放后
/// 文件才重新可删。租约按缓存条目路径登记，同名半成品与 MIME 边车随条目
/// 一起受保护。
library;

import 'package:path/path.dart' as p;

import 'cache_types.dart';

/// 规范化缓存路径：租约登记与清理检查必须使用同一套路径写法。
String normalizeCachePath(String path) => p.normalize(path);

/// 去掉已规范化路径上的 `.part` / `.predl` / `.mime` 后缀，得到条目主路径。
String stripCacheSidecarSuffix(String normalizedPath) {
  final lower = normalizedPath.toLowerCase();
  for (final suffix in const [
    audioCachePartSuffix,
    audioCachePredownloadSuffix,
    audioCacheMimeSuffix,
  ]) {
    if (lower.endsWith(suffix)) {
      return normalizedPath.substring(0, normalizedPath.length - suffix.length);
    }
  }
  return normalizedPath;
}

/// 标识缓存条目的主文件路径（去掉 `.part` / `.predl` / `.mime` 后缀）。
String cacheLeaseBasePath(String filePath) =>
    stripCacheSidecarSuffix(normalizeCachePath(filePath));

/// 把受保护路径统一归一化成主路径集合，供批量清理 / isolate 扫描 O(1) 查询。
Set<String> normalizeProtectedCachePaths(Iterable<String> paths) => {
  for (final path in paths) cacheLeaseBasePath(path),
};

/// 判断 [filePath] 是否被已归一化的 [normalizedProtectedBasePaths] 保护。
///
/// [normalizedProtectedBasePaths] 必须来自 [normalizeProtectedCachePaths] /
/// [CacheLeaseRegistry.snapshotProtectedPaths]（已按同一规范去掉边车后缀）；
/// 每个文件只做一次路径规范化与 O(1) 集合查询。可在短命 isolate 中调用：
/// 只依赖传入的基础类型集合与纯路径函数。
bool isCachePathProtectedBy(
  String filePath,
  Set<String> normalizedProtectedBasePaths,
) {
  if (normalizedProtectedBasePaths.isEmpty) return false;
  final normalized = normalizeCachePath(filePath);
  if (normalizedProtectedBasePaths.contains(normalized)) return true;
  final base = stripCacheSidecarSuffix(normalized);
  return base != normalized && normalizedProtectedBasePaths.contains(base);
}

/// 活跃缓存路径租约注册表（可注入 [CacheService] / [AudioCacheStore]）。
///
/// 同一路径允许叠加多个租约（例如播放写入与下载拷贝同时读同一完整文件），
/// 全部释放后才解除保护；租约释放幂等。
class CacheLeaseRegistry implements CachePathProtection {
  /// 当前有未释放租约的条目的路径数（测试 / 诊断用）。
  int get activePathCount => _counts.length;

  /// 当前未释放的租约总数。
  int get activeLeaseCount =>
      _counts.values.fold(0, (total, count) => total + count);

  /// 路径（规范化后）→ 活跃租约数。
  final Map<String, int> _counts = {};

  /// 为 [cacheFilePath] 登记一份租约；调用方必须保证最终释放。
  CacheLease acquire(String cacheFilePath) {
    final path = cacheLeaseBasePath(cacheFilePath);
    _counts[path] = (_counts[path] ?? 0) + 1;
    return CacheLease._(this, path);
  }

  @override
  bool isProtected(String filePath) {
    if (_counts.isEmpty) return false;
    final normalized = normalizeCachePath(filePath);
    if (_counts.containsKey(normalized)) return true;
    final base = stripCacheSidecarSuffix(normalized);
    return base != normalized && _counts.containsKey(base);
  }

  @override
  Set<String> snapshotProtectedPaths() =>
      Set<String>.unmodifiable(normalizeProtectedCachePaths(_counts.keys));

  void _releasePath(String path) {
    final count = _counts[path];
    if (count == null) return;
    if (count <= 1) {
      _counts.remove(path);
    } else {
      _counts[path] = count - 1;
    }
  }
}

/// 一份活跃缓存租约；[release] 可安全重复调用。
class CacheLease {
  CacheLease._(this._registry, this.path);

  final CacheLeaseRegistry _registry;

  /// 规范化后的条目路径。
  final String path;

  bool _released = false;

  bool get isReleased => _released;

  void release() {
    if (_released) return;
    _released = true;
    _registry._releasePath(path);
  }
}

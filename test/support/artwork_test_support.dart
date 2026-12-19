/// 测试用封面缓存：内存 / 离线 CacheManager，不触碰 path_provider、定时器或
/// 网络（onboarding 零网络用例也安全）。
library;

// ignore: depend_on_referenced_packages
import 'dart:typed_data';

import 'package:file/file.dart' as pkg_file;
// ignore: depend_on_referenced_packages
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:molia/services/artwork/artwork_cache.dart';
import 'package:molia/services/cache_service.dart';

import 'memory_cache_storage.dart';

class _NoNetworkFileService extends FileService {
  @override
  Future<FileServiceResponse> get(
    String url, {
    Map<String, String>? headers,
  }) async => throw StateError('测试封面管理器不触网: $url');
}

class _NoopCacheManager extends CacheManager {
  _NoopCacheManager()
    : super(
        Config(
          'molia_artwork_cache_test',
          repo: NonStoringObjectProvider(),
          fileSystem: MemoryCacheSystem(),
          fileService: _NoNetworkFileService(),
        ),
      );

  @override
  Future<FileInfo?> getFileFromCache(
    String key, {
    bool ignoreMemCache = false,
  }) async => null;

  @override
  Stream<FileResponse> getFileStream(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
  }) async* {
    throw StateError('测试封面管理器不触网: $url');
  }

  @override
  Future<pkg_file.File> getSingleFile(
    String url, {
    String? key,
    Map<String, String>? headers,
  }) async => throw StateError('测试封面管理器不触网: $url');

  @override
  Future<pkg_file.File> putFile(
    String url,
    Uint8List fileBytes, {
    String? eTag,
    String fileExtension = '.jpg',
    String? key,
    Duration maxAge = const Duration(days: 7),
  }) async => throw StateError('测试封面管理器不写盘: $url');

  @override
  Future<void> removeFile(String key) async {}

  @override
  Future<void> emptyCache() async {}

  @override
  Future<void> dispose() async {}
}

/// 离线内存 CacheManager：不触网、不落平台目录、不安排清理定时器。
CacheManager testArtworkCacheManager() => _NoopCacheManager();

ArtworkCache testArtworkCache({CacheService? cacheService}) => ArtworkCache(
  cacheService: cacheService ?? CacheService(storage: MemoryCacheStorage()),
  managerOverride: testArtworkCacheManager(),
  repoOverride: NonStoringObjectProvider(),
);

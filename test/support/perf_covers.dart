import 'dart:async';
import 'dart:typed_data';

// ignore: depend_on_referenced_packages
import 'package:file/file.dart' as pkg_file;
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:image/image.dart' as img;
import 'package:molia/app/bootstrap/app_runtime.dart';
import 'package:molia/services/artwork/artwork_cache.dart';
import 'package:molia/services/cache_service.dart';

import 'memory_cache_storage.dart';

/// 性能场景用的封面夹具：内存 CacheManager + 固定延迟 + 真实 JPEG 解码。
///
/// 不走网络也不落平台目录，但完整经过 `CachedNetworkImageProvider` →
/// `CacheManager` → 文件字节 → Flutter 图片解码链路；[requestDelay] 模拟
/// 本机封面请求的往返时间，让并发抓取 / 解码的时序可复现、可跨版本比较。
class PerfCoversFixture {
  PerfCoversFixture({
    Duration requestDelay = const Duration(milliseconds: 60),
    int coverSize = 800,
  }) : _manager = PerfCoversCacheManager(
         coverBytes: _buildCoverJpeg(coverSize),
         requestDelay: requestDelay,
       ) {
    cacheService = CacheService(storage: MemoryCacheStorage());
    artworkCache = ArtworkCache(
      cacheService: cacheService,
      managerOverride: _manager,
      repoOverride: NonStoringObjectProvider(),
    );
  }

  late final CacheService cacheService;
  late final ArtworkCache artworkCache;
  final PerfCoversCacheManager _manager;

  /// 供 `pumpPerfApp(configureRuntime: ...)` 注入真实网络封面缓存。
  void install(AppRuntime runtime) {
    runtime.put<CacheService>(cacheService);
    runtime.put<ArtworkCache>(artworkCache);
  }

  Future<void> dispose() => _manager.dispose();
}

Uint8List _buildCoverJpeg(int size) {
  final image = img.Image(width: size, height: size);
  for (var y = 0; y < size; y++) {
    for (var x = 0; x < size; x++) {
      final r = (x * 255 ~/ size + ((x ^ y) & 0x3f)) & 0xff;
      final g = (y * 255 ~/ size + ((x + y) & 0x3f)) & 0xff;
      final b = ((x * y) >> 9) & 0xff;
      image.setPixelRgb(x, y, r, g, b);
    }
  }
  return Uint8List.fromList(img.encodeJpg(image, quality: 80));
}

class PerfCoversCacheManager extends CacheManager {
  PerfCoversCacheManager({
    required this.coverBytes,
    this.requestDelay = Duration.zero,
  }) : super(
         Config(
           'molia_perf_covers',
           repo: NonStoringObjectProvider(),
           fileSystem: MemoryCacheSystem(),
           fileService: _UnsupportedFileService(),
         ),
       );

  final Uint8List coverBytes;
  final Duration requestDelay;
  late final Future<pkg_file.File> _sharedFile = _createSharedFile();

  Future<pkg_file.File> _createSharedFile() async {
    final file = await config.fileSystem.createFile('cover.jpg');
    await file.writeAsBytes(coverBytes, flush: false);
    return file;
  }

  @override
  Stream<FileResponse> getFileStream(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
  }) async* {
    if (requestDelay > Duration.zero) {
      await Future<void>.delayed(requestDelay);
    }
    final file = await _sharedFile;
    yield FileInfo(
      file,
      FileSource.Cache,
      DateTime.now().add(const Duration(days: 365)),
      url,
    );
  }

  @override
  Future<void> dispose() async {}
}

class _UnsupportedFileService extends FileService {
  @override
  Future<FileServiceResponse> get(String url, {Map<String, String>? headers}) =>
      Future<FileServiceResponse>.error(
        StateError('PerfCoversCacheManager 不走 FileService: $url'),
      );
}

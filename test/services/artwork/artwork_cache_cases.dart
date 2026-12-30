import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:cached_network_image/cached_network_image.dart';
// 测试直接用 flutter_cache_manager 的内存实现（传递依赖，不触网）。
// ignore: depend_on_referenced_packages
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
// CacheManager.getSingleFile 的 File 来自 package:file（传递依赖）。
// ignore: depend_on_referenced_packages
import 'package:file/file.dart' as pkg_file;
import 'package:flutter_test/flutter_test.dart';
import 'package:molia/data/settings/device_settings.dart';
import 'package:molia/services/artwork/artwork_cache.dart';
import 'package:molia/services/cache_service.dart';
import 'package:molia/services/cache_storage_io.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 纯内存 + 永远失败的 CacheManager：测试不触网、不落平台目录。
class _OfflineCacheManager extends CacheManager {
  _OfflineCacheManager({FileSystem? fileSystem})
    : super(
        Config(
          'artwork_cache_test_offline',
          repo: NonStoringObjectProvider(),
          fileSystem: fileSystem ?? MemoryCacheSystem(),
          fileService: HttpFileService(),
        ),
      );

  @override
  Stream<FileResponse> getFileStream(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
  }) async* {
    throw Exception('offline');
  }
}

/// 记录 getSingleFile 调用的内存 CacheManager（系统媒体会话封面本地化）。
class _RecordingCacheManager extends CacheManager {
  _RecordingCacheManager()
    : super(
        Config(
          'artwork_cache_test_recording',
          repo: _MemoryRepo(),
          fileSystem: MemoryCacheSystem(),
          fileService: HttpFileService(),
        ),
      );

  int singleFileCalls = 0;
  Map<String, String>? lastHeaders;

  @override
  Future<pkg_file.File> getSingleFile(
    String url, {
    String? key,
    Map<String, String>? headers,
  }) async {
    singleFileCalls++;
    lastHeaders = headers;
    throw Exception('offline');
  }
}

/// 可注入 `getFileFromCache` 结果的 CacheManager：不读图片字节、不触网，
/// 用来覆盖「未命中 / 文件不存在 / 抛异常」三条元数据分支。
class _StubInfoCacheManager extends CacheManager {
  _StubInfoCacheManager()
    : super(
        Config(
          'artwork_cache_test_info',
          repo: _MemoryRepo(),
          fileSystem: MemoryCacheSystem(),
          fileService: HttpFileService(),
        ),
      );

  /// 非 null 时命中该相对路径（文件是否真实存在由调用方决定）。
  String? hitRelativePath;

  /// 非 null 时 `getFileFromCache` 直接抛出。
  Object? error;

  @override
  Future<FileInfo?> getFileFromCache(
    String key, {
    bool ignoreMemCache = false,
  }) async {
    final error = this.error;
    if (error != null) throw error;
    final relativePath = hitRelativePath;
    if (relativePath == null) return null;
    final file = await config.fileSystem.createFile(relativePath);
    return FileInfo(
      file,
      FileSource.Cache,
      DateTime.now().add(const Duration(days: 1)),
      key,
    );
  }
}

/// 纯内存 repo：putFile / getFileFromCache 全链路可用，不触碰 sqflite。
class _MemoryRepo implements CacheInfoRepository {
  final Map<String, CacheObject> _store = {};

  /// `getAllObjects` 调用次数：`_pruneMissingEntries` 的唯一入口，用来断言
  /// 「这次 sweep 到底有没有扫描索引」。
  int getAllCalls = 0;

  @override
  Future<bool> open() async => true;

  @override
  Future<bool> close() async => true;

  @override
  Future<bool> exists() async => true;

  @override
  Future<CacheObject?> get(String key) async => _store[key];

  @override
  Future<dynamic> updateOrInsert(CacheObject cacheObject) async {
    _store[cacheObject.key] = cacheObject;
  }

  @override
  Future<CacheObject> insert(
    CacheObject cacheObject, {
    bool setTouchedToNow = true,
  }) async {
    _store[cacheObject.key] = cacheObject;
    return cacheObject;
  }

  @override
  Future<int> update(
    CacheObject cacheObject, {
    bool setTouchedToNow = true,
  }) async {
    _store[cacheObject.key] = cacheObject;
    return 1;
  }

  @override
  Future<int> delete(int id) async {
    final before = _store.length;
    _store.removeWhere((_, value) => value.id == id);
    return before - _store.length;
  }

  @override
  Future<int> deleteAll(Iterable<int> ids) async {
    final idSet = ids.toSet();
    final before = _store.length;
    _store.removeWhere((_, value) => idSet.contains(value.id));
    return before - _store.length;
  }

  @override
  Future<List<CacheObject>> getAllObjects() async {
    getAllCalls++;
    return _store.values.toList();
  }

  @override
  Future<List<CacheObject>> getObjectsOverCapacity(int capacity) async =>
      const [];

  @override
  Future<List<CacheObject>> getOldObjects(Duration maxAge) async => const [];

  @override
  Future<void> deleteDataFile() async {}
}

/// 打开完成前访问索引会抛错的 repo：复现 Android SQLite 仓库在 open 前
/// 直接查表导致「Null check operator used on a null value」的启动竞态。
class _LateOpenRepo extends _MemoryRepo {
  final Completer<bool> openGate = Completer<bool>();
  bool _opened = false;

  @override
  Future<bool> open() async {
    final result = await openGate.future;
    _opened = true;
    return result;
  }

  @override
  Future<List<CacheObject>> getAllObjects() async {
    if (!_opened) throw StateError('repo not opened');
    return super.getAllObjects();
  }
}

/// 记录 `updateOrInsert` 调用的内存 repo：验证元数据代理是否真的跳过写入。
class _RecordingRepo extends _MemoryRepo {
  int updateOrInsertCalls = 0;

  void resetCounts() => updateOrInsertCalls = 0;

  @override
  Future<dynamic> updateOrInsert(CacheObject cacheObject) {
    updateOrInsertCalls++;
    return super.updateOrInsert(cacheObject);
  }
}

/// 按路径统计 `createFile` 调用的 FileSystem 包装：`createFile` 是逐条
/// `exists()` 的必经入口，用来验证存活集合内的条目零探测、集合外候选才复核。
class _CountingFileSystem implements FileSystem {
  _CountingFileSystem(this._inner);

  final FileSystem _inner;

  /// 相对路径 → 调用次数。
  final Map<String, int> createFileCounts = {};

  int get createFileCalls =>
      createFileCounts.values.fold(0, (sum, count) => sum + count);

  @override
  Future<pkg_file.File> createFile(String name) {
    createFileCounts.update(name, (count) => count + 1, ifAbsent: () => 1);
    return _inner.createFile(name);
  }
}

Future<void> _waitUntil(
  Future<bool> Function() predicate, {
  Duration timeout = const Duration(seconds: 2),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (await predicate()) return;
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  fail('等待条件超时');
}

/// 返回内存新文件 / 指定状态码的 FileService（覆盖下载写入与 304 信号）。
class _NewByteFileService extends FileService {
  int statusCode = 200;

  @override
  Future<FileServiceResponse> get(
    String url, {
    Map<String, String>? headers,
  }) async => _NewByteFileResponse(statusCode);
}

class _NewByteFileResponse implements FileServiceResponse {
  _NewByteFileResponse(this.statusCode);

  @override
  Stream<List<int>> get content => Stream.value([1, 2, 3]);

  @override
  int? get contentLength => 3;

  @override
  final int statusCode;

  @override
  DateTime get validTill => DateTime.now().add(const Duration(days: 1));

  @override
  String? get eTag => 'v1';

  @override
  String get fileExtension => '.jpg';
}

/// 可阻塞 / 可强制失败的 sweep 存储，用于覆盖在途请求、写入补跑与失败重试。
class _ControlledSweepStorage extends _SweepCountingStorage {
  _ControlledSweepStorage({required super.audioDir, required super.artworkDir});

  /// 下一次 sweep 进入后等待该 future 才返回。
  Completer<void>? block;

  /// 下一次 sweep 进入时完成，供测试确认已处于在途状态。
  Completer<void>? entered;

  /// true 时返回 [CacheSweepResult.failed] 模拟目录不可用 / 执行失败。
  bool fail = false;

  @override
  Future<CacheSweepResult> sweepArtwork(
    String dirPath, {
    required int maxObjects,
    required int staleDays,
  }) async {
    final entered = this.entered;
    if (entered != null) {
      this.entered = null;
      entered.complete();
    }
    final block = this.block;
    if (block != null) {
      this.block = null;
      await block.future;
    }
    if (fail) {
      sweepCalls++;
      return CacheSweepResult.failed;
    }
    return super.sweepArtwork(
      dirPath,
      maxObjects: maxObjects,
      staleDays: staleDays,
    );
  }
}

/// 扫描索引返回快照后立刻模拟同 key 刷新，验证清理不会误删新索引。
class _RefreshingRepo extends _MemoryRepo {
  _RefreshingRepo(this.refreshesOnScan);

  final List<CacheObject> refreshesOnScan;
  bool _refreshed = false;

  @override
  Future<List<CacheObject>> getAllObjects() async {
    final snapshot = await super.getAllObjects();
    if (!_refreshed && refreshesOnScan.isNotEmpty) {
      _refreshed = true;
      for (final refreshed in refreshesOnScan) {
        await super.updateOrInsert(refreshed);
      }
    }
    return snapshot;
  }
}

/// 记录封面 sweep 调用次数的真实存储（临时目录 + 真实删文件）。
class _SweepCountingStorage extends IoCacheStorage {
  _SweepCountingStorage({required String audioDir, required String artworkDir})
    : super(audioDirOverride: audioDir, artworkDirOverride: artworkDir);

  int sweepCalls = 0;
  int deletedFiles = 0;

  @override
  Future<CacheSweepResult> sweepArtwork(
    String dirPath, {
    required int maxObjects,
    required int staleDays,
  }) async {
    final result = await super.sweepArtwork(
      dirPath,
      maxObjects: maxObjects,
      staleDays: staleDays,
    );
    sweepCalls++;
    deletedFiles += result.deleted;
    return result;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SharedPreferences prefs;
  late CacheService cacheService;
  late _OfflineCacheManager manager;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    cacheService = CacheService(
      settings: DeviceSettings(preferences: prefs),
      storage: IoCacheStorage(
        audioDirOverride: '${Directory.systemTemp.path}/unused_audio',
        artworkDirOverride: '${Directory.systemTemp.path}/unused_artwork',
      ),
    );
    manager = _OfflineCacheManager();
  });

  group('headersFor：修复 CDN 403', () {
    test('126.net 带浏览器 UA + 网易云 Referer', () {
      final headers = ArtworkCache.headersFor(
        'https://p1.music.126.net/abc.jpg?param=300y300',
      );
      expect(headers['User-Agent'], ArtworkCache.browserUserAgent);
      expect(headers['User-Agent'], contains('Mozilla/5.0'));
      expect(headers['User-Agent'], contains('Chrome/120'));
      expect(headers['Referer'], 'https://music.163.com/');
    });

    test('qq / kugou / kuwo / migu 映射到各自平台', () {
      expect(
        ArtworkCache.headersFor('https://y.qq.com/music/photo.jpg')['Referer'],
        'https://y.qq.com/',
      );
      expect(
        ArtworkCache.headersFor('https://imge.kugou.com/x.jpg')['Referer'],
        'https://www.kugou.com/',
      );
      expect(
        ArtworkCache.headersFor('https://img2.kuwo.cn/x.jpg')['Referer'],
        'https://www.kuwo.cn/',
      );
      expect(
        ArtworkCache.headersFor('https://img01.1073.cn/x.jpg')['Referer'],
        'https://music.migu.cn/',
      );
    });

    test('未知域名 / 非法 URL 只带 UA', () {
      final unknown = ArtworkCache.headersFor('https://example.com/a.jpg');
      expect(unknown['User-Agent'], ArtworkCache.browserUserAgent);
      expect(unknown.containsKey('Referer'), isFalse);

      final invalid = ArtworkCache.headersFor('not a url');
      expect(invalid['User-Agent'], ArtworkCache.browserUserAgent);
      expect(invalid.containsKey('Referer'), isFalse);
    });
  });

  group('imageProvider', () {
    test('provider 携带统一 headers 与共享 cacheManager', () async {
      final cache = ArtworkCache(
        cacheService: cacheService,
        managerOverride: manager,
      );
      final provider = await cache.imageProvider(
        'https://p1.music.126.net/x.jpg',
        maxWidth: 300,
      ) as CachedNetworkImageProvider;

      expect(provider.headers?['User-Agent'], ArtworkCache.browserUserAgent);
      expect(provider.headers?['Referer'], 'https://music.163.com/');
      expect(provider.cacheManager, same(manager));
      expect(provider.maxWidth, 300);
      expect(provider.minFrameDuration, ArtworkCache.animatedFrameFloor);
    });

    test('managerOrNull 返回同一 Future 实例（FutureBuilder 身份稳定）', () async {
      // 每次 build 新建 Future 会让 FutureBuilder 重置回 waiting 并渲染占位；
      // 切歌动画逐帧重建 = 整段动画深色（「切歌黑图」）。这里锁死身份稳定。
      final cache = ArtworkCache(
        cacheService: cacheService,
        managerOverride: manager,
      );

      final first = cache.managerOrNull();
      final second = cache.managerOrNull();

      expect(identical(first, second), isTrue);
      expect(await first, same(manager));
    });
  });

  group('策略即时生效（监听 CacheService）', () {
    test('修改上限/过期天数后立即 sweep，无需重启', () async {
      final tempRoot = await Directory.systemTemp.createTemp('artwork_sweep_');
      addTearDown(() async {
        if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
      });
      final artworkDir = '${tempRoot.path}/artwork';
      final storage = IoCacheStorage(
        audioDirOverride: '${tempRoot.path}/audio',
        artworkDirOverride: artworkDir,
      );
      final service = CacheService(
        settings: DeviceSettings(preferences: prefs),
        storage: storage,
      );
      // 注册监听（ArtworkCache 构造时挂到传入的 service 上）。
      ArtworkCache(cacheService: service, managerOverride: manager);

      Future<File> write(String name, {required Duration age}) async {
        final file = File('$artworkDir/$name');
        await file.parent.create(recursive: true);
        await file.writeAsBytes(List<int>.filled(10, 0));
        await file.setLastModified(DateTime.now().subtract(age));
        return file;
      }

      final stale = await write('stale.jpg', age: const Duration(days: 400));
      final keep1 = await write('keep1.jpg', age: const Duration(days: 2));
      final keep2 = await write('keep2.jpg', age: const Duration(hours: 1));

      // staleDays=365 → 立即删 stale。
      await service.setArtworkStaleDays(365);
      await _waitUntil(() async => !await stale.exists());

      // maxObjects=1 → 立即再删最旧的 keep1。
      await service.setArtworkMaxObjects(1);
      await _waitUntil(() async => !await keep1.exists());
      expect(await keep2.exists(), isTrue);

      final usage = await service.usage(CachePartition.artwork);
      expect(usage.count, 1);
    });
  });

  group('sweep 触发：纯命中不扫、新增达阈值才扫', () {
    test('只命中已有封面即使超过 5 分钟也不 sweep；满 24 小时才兜底', () async {
      final tempRoot = await Directory.systemTemp.createTemp(
        'artwork_hit_sweep_',
      );
      addTearDown(() async {
        if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
      });
      var now = DateTime(2026, 1, 1, 12);
      final artworkDir = '${tempRoot.path}/artwork';
      await Directory(artworkDir).create(recursive: true);
      final storage = _SweepCountingStorage(
        audioDir: '${tempRoot.path}/audio',
        artworkDir: artworkDir,
      );
      final service = CacheService(
        settings: DeviceSettings(preferences: prefs),
        storage: storage,
      );
      final repo = _MemoryRepo();
      final cache = ArtworkCache(
        cacheService: service,
        repoOverride: repo,
        clock: () => now,
      );
      final manager = await cache.manager;
      await cache.ready;
      expect(storage.sweepCalls, 1, reason: '启动首轮立即 sweep');

      const url = 'https://p1.music.126.net/hit.jpg';
      await manager.putFile(
        url,
        Uint8List.fromList([1, 2, 3]),
        fileExtension: 'jpg',
      );
      expect(storage.sweepCalls, 1, reason: '单次写入未达阈值不 sweep');

      // 超过旧的 5 分钟节流窗口：命中原有缓存不触发目录扫描。
      now = now.add(const Duration(minutes: 6));
      await manager.getFileStream(url).toList();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(storage.sweepCalls, 1, reason: '纯缓存命中不扫描目录');

      // 超过 24 小时后的使用触发兜底 sweep。
      now = now.add(const Duration(hours: 24));
      await manager.getFileStream(url).toList();
      await _waitUntil(() async => storage.sweepCalls == 2);
    });

    test('新增写入累计到阈值触发一次 sweep，并清理过期与超量文件', () async {
      final tempRoot = await Directory.systemTemp.createTemp(
        'artwork_write_sweep_',
      );
      addTearDown(() async {
        if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
      });
      var now = DateTime(2026, 1, 1, 12);
      final artworkDir = '${tempRoot.path}/artwork';
      await Directory(artworkDir).create(recursive: true);
      final storage = _SweepCountingStorage(
        audioDir: '${tempRoot.path}/audio',
        artworkDir: artworkDir,
      );
      final service = CacheService(
        settings: DeviceSettings(preferences: prefs),
        storage: storage,
      );
      // 构造前写入策略：上限 1 张、过期 365 天。
      await service.setArtworkMaxObjects(1);
      await service.setArtworkStaleDays(365);
      final repo = _MemoryRepo();
      final cache = ArtworkCache(
        cacheService: service,
        repoOverride: repo,
        clock: () => now,
      );
      await cache.ready;
      expect(storage.sweepCalls, 1);

      // 启动 sweep 之后才出现的过期文件：等写入阈值触发时一起清掉。
      final stale = File('$artworkDir/nested/stale.jpg');
      await stale.parent.create(recursive: true);
      await stale.writeAsBytes([9]);
      await stale.setLastModified(
        DateTime.now().subtract(const Duration(days: 400)),
      );

      for (var i = 0; i < ArtworkCache.sweepWriteThreshold - 1; i++) {
        await cache.putBytes(
          'https://p1.music.126.net/write_$i.jpg',
          Uint8List.fromList([i]),
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(storage.sweepCalls, 1, reason: '阈值前不 sweep');

      // 越过写入触发最小间隔后才触发阈值 sweep。
      now = now.add(const Duration(minutes: 2));
      await cache.putBytes(
        'https://p1.music.126.net/write_last.jpg',
        Uint8List.fromList([7]),
      );
      await _waitUntil(() async => storage.sweepCalls == 2);
      expect(await stale.exists(), isFalse, reason: 'staleDays 过期仍清理');
      final usage = await service.usage(CachePartition.artwork);
      expect(usage.count, 1, reason: 'maxObjects=1 超量仍淘汰');

      // 后续单次写入不会重复 sweep。
      await cache.putBytes(
        'https://p1.music.126.net/write_after.jpg',
        Uint8List.fromList([8]),
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(storage.sweepCalls, 2);
    });

    test('写入阈值随 maxObjects 缩放；覆盖同一 key 不累计阈值', () async {
      expect(ArtworkCache.sweepWriteThresholdFor(0), 32);
      expect(ArtworkCache.sweepWriteThresholdFor(1), 32);
      expect(ArtworkCache.sweepWriteThresholdFor(256), 32);
      expect(ArtworkCache.sweepWriteThresholdFor(512), 64);
      expect(ArtworkCache.sweepWriteThresholdFor(4096), 256);

      final tempRoot = await Directory.systemTemp.createTemp(
        'artwork_overwrite_sweep_',
      );
      addTearDown(() async {
        if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
      });
      var now = DateTime(2026, 1, 1, 12);
      final artworkDir = '${tempRoot.path}/artwork';
      await Directory(artworkDir).create(recursive: true);
      final storage = _SweepCountingStorage(
        audioDir: '${tempRoot.path}/audio',
        artworkDir: artworkDir,
      );
      final service = CacheService(
        settings: DeviceSettings(preferences: prefs),
        storage: storage,
      );
      await service.setArtworkMaxObjects(1);
      final cache = ArtworkCache(
        cacheService: service,
        repoOverride: _MemoryRepo(),
        clock: () => now,
      );
      await cache.ready;
      expect(storage.sweepCalls, 1);

      const url = 'https://p1.music.126.net/same.jpg';
      await cache.putBytes(url, Uint8List.fromList([1]));
      now = now.add(const Duration(minutes: 2));
      for (var i = 0; i < ArtworkCache.sweepWriteThreshold + 8; i++) {
        // 同一 key 反复覆盖属于刷新 / 派生写入，不应累计触发全目录扫描。
        await cache.putBytes(url, Uint8List.fromList([i]));
      }
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(storage.sweepCalls, 1);
    });

    test('写入信号区分新增 key / 覆盖 / 304，putFileStream 同样上报', () async {
      var used = 0;
      final writtenSignals = <bool>[];
      final fileService = _NewByteFileService();
      final manager = ArtworkCacheManager(
        Config(
          'artwork_write_signal',
          repo: _MemoryRepo(),
          fileSystem: MemoryCacheSystem(),
          fileService: fileService,
        ),
        onUsed: () => used++,
        onWritten: writtenSignals.add,
      );
      addTearDown(manager.dispose);

      const url = 'https://p1.music.126.net/download.jpg';
      final events = await manager.getFileStream(url).toList();
      expect(events.single, isA<FileInfo>());
      expect(writtenSignals, [true], reason: 'Online 新下载计一次新增');
      expect(used, 1);

      // 第二次命中缓存：不计新增写入。
      await manager.getFileStream(url).toList();
      expect(writtenSignals, [true]);
      expect(used, 2);

      // downloadFile / putFile / putFileStream 新 key 均上报新增。
      await manager.downloadFile('https://p1.music.126.net/single.jpg');
      await manager.putFile(
        'https://p1.music.126.net/put.jpg',
        Uint8List.fromList([1, 2, 3]),
        fileExtension: 'jpg',
      );
      await manager.putFileStream(
        'https://p1.music.126.net/stream.jpg',
        Stream.value([4, 5, 6]),
        fileExtension: 'jpg',
      );
      expect(writtenSignals, [true, true, true, true]);

      // 覆盖已有 key 是刷新，不是新增对象。
      await manager.putFile(
        'https://p1.music.126.net/put.jpg',
        Uint8List.fromList([7, 8]),
        fileExtension: 'jpg',
      );
      expect(writtenSignals.last, isFalse);

      // 304 复用旧文件不写盘，不计写入。
      fileService.statusCode = 304;
      await manager.downloadFile(url, force: true);
      expect(writtenSignals, hasLength(5));
    });

    test('在途策略变更补跑：不被当前 sweep 吞掉', () async {
      final tempRoot = await Directory.systemTemp.createTemp(
        'artwork_pending_policy_',
      );
      addTearDown(() async {
        if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
      });
      final artworkDir = '${tempRoot.path}/artwork';
      await Directory(artworkDir).create(recursive: true);
      final storage = _ControlledSweepStorage(
        audioDir: '${tempRoot.path}/audio',
        artworkDir: artworkDir,
      );
      final service = CacheService(
        settings: DeviceSettings(preferences: prefs),
        storage: storage,
      );
      final cache = ArtworkCache(
        cacheService: service,
        repoOverride: _MemoryRepo(),
        clock: () => DateTime(2026, 1, 1, 12),
      );
      await cache.ready;
      expect(storage.sweepCalls, 1);

      final entered = Completer<void>();
      final gate = Completer<void>();
      storage.entered = entered;
      storage.block = gate;
      await service.setArtworkStaleDays(30);
      await entered.future;

      // 第一轮在途时再改策略：pending 标记应在首轮完成后补跑。
      await service.setArtworkMaxObjects(1);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      gate.complete();
      await _waitUntil(() async => storage.sweepCalls == 3);
    });

    test('在途 enforcePolicyNow 保留 forcePrune 语义并在完成后执行', () async {
      final tempRoot = await Directory.systemTemp.createTemp(
        'artwork_pending_force_',
      );
      addTearDown(() async {
        if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
      });
      final artworkDir = '${tempRoot.path}/artwork';
      await Directory(artworkDir).create(recursive: true);
      final storage = _ControlledSweepStorage(
        audioDir: '${tempRoot.path}/audio',
        artworkDir: artworkDir,
      );
      final service = CacheService(
        settings: DeviceSettings(preferences: prefs),
        storage: storage,
      );
      final repo = _MemoryRepo();
      final cache = ArtworkCache(
        cacheService: service,
        repoOverride: repo,
        clock: () => DateTime(2026, 1, 1, 12),
      );
      await cache.ready;
      expect(storage.sweepCalls, 1);

      const url = 'https://p1.music.126.net/missing.jpg';
      await repo.insert(
        CacheObject(
          url,
          relativePath: 'missing.jpg',
          validTill: DateTime.now().add(const Duration(days: 1)),
          id: 1,
        ),
      );

      final entered = Completer<void>();
      final gate = Completer<void>();
      storage.entered = entered;
      storage.block = gate;
      storage.fail = true;
      await service.setArtworkStaleDays(30);
      await entered.future;

      final forceFuture = cache.enforcePolicyNow();
      gate.complete();
      await forceFuture;

      // 启动 + 首轮在途 + pending forcePrune 各一次。
      expect(storage.sweepCalls, 3);
      expect(
        await repo.get(url),
        isNull,
        reason: 'pending forcePrune 即使扫描失败也逐条兜底清掉缺失索引',
      );
    });

    test('扫描期间写入保留计数，越过最小间隔后自动补跑', () async {
      final tempRoot = await Directory.systemTemp.createTemp(
        'artwork_write_during_sweep_',
      );
      addTearDown(() async {
        if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
      });
      var now = DateTime(2026, 1, 1, 12);
      final artworkDir = '${tempRoot.path}/artwork';
      await Directory(artworkDir).create(recursive: true);
      final storage = _ControlledSweepStorage(
        audioDir: '${tempRoot.path}/audio',
        artworkDir: artworkDir,
      );
      final service = CacheService(
        settings: DeviceSettings(preferences: prefs),
        storage: storage,
      );
      await service.setArtworkMaxObjects(1);
      final cache = ArtworkCache(
        cacheService: service,
        repoOverride: _MemoryRepo(),
        clock: () => now,
      );
      await cache.ready;
      expect(storage.sweepCalls, 1);

      final entered = Completer<void>();
      final gate = Completer<void>();
      storage.entered = entered;
      storage.block = gate;
      final firstSweep = cache.enforcePolicyNow();
      await entered.future;

      for (var i = 0; i < ArtworkCache.sweepWriteThreshold; i++) {
        await cache.putBytes(
          'https://p1.music.126.net/during_$i.jpg',
          Uint8List.fromList([i]),
        );
      }
      now = now.add(const Duration(minutes: 2));
      gate.complete();
      await firstSweep;

      // 首轮成功后保留扫描期间写入的阈值计数，满足间隔自动补跑一轮。
      expect(storage.sweepCalls, 3);
      await cache.putBytes(
        'https://p1.music.126.net/after.jpg',
        Uint8List.fromList([1]),
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(storage.sweepCalls, 3, reason: '补跑成功后计数已清零');
    });

    test('sweep 失败不推进日界与写入计数；失败重试受间隔约束', () async {
      final tempRoot = await Directory.systemTemp.createTemp(
        'artwork_failure_retry_',
      );
      addTearDown(() async {
        if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
      });
      var now = DateTime(2026, 1, 1, 12);
      final artworkDir = '${tempRoot.path}/artwork';
      await Directory(artworkDir).create(recursive: true);
      final storage = _ControlledSweepStorage(
        audioDir: '${tempRoot.path}/audio',
        artworkDir: artworkDir,
      );
      final service = CacheService(
        settings: DeviceSettings(preferences: prefs),
        storage: storage,
      );
      final repo = _MemoryRepo();
      final cache = ArtworkCache(
        cacheService: service,
        repoOverride: repo,
        clock: () => now,
      );
      final manager = await cache.manager;
      await cache.ready;
      expect(storage.sweepCalls, 1);

      final hit = File('$artworkDir/hit.jpg');
      await hit.writeAsBytes([1, 2, 3]);
      const hitUrl = 'https://p1.music.126.net/hit.jpg';
      await repo.insert(
        CacheObject(
          hitUrl,
          relativePath: 'hit.jpg',
          validTill: DateTime.now().add(const Duration(days: 1)),
          id: 1,
        ),
      );

      now = now.add(const Duration(hours: 25));
      storage.fail = true;
      await manager.getFileStream(hitUrl).toList();
      await _waitUntil(() async => storage.sweepCalls == 2);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(storage.sweepCalls, 2, reason: '失败后不得紧凑循环重试');

      // 失败不推进日界：仍处于过期状态，但受失败重试间隔约束。
      await manager.getFileStream(hitUrl).toList();
      now = now.add(const Duration(minutes: 4));
      await manager.getFileStream(hitUrl).toList();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(storage.sweepCalls, 2);

      now = now.add(const Duration(minutes: 2));
      storage.fail = false;
      await manager.getFileStream(hitUrl).toList();
      await _waitUntil(() async => storage.sweepCalls == 3);
      await manager.getFileStream(hitUrl).toList();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(storage.sweepCalls, 3, reason: '成功后才推进兜底日界');
    });

    test('失败不冲抵写入计数：恢复后下一笔新增即可补触发', () async {
      final tempRoot = await Directory.systemTemp.createTemp(
        'artwork_failure_writes_',
      );
      addTearDown(() async {
        if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
      });
      var now = DateTime(2026, 1, 1, 12);
      final artworkDir = '${tempRoot.path}/artwork';
      await Directory(artworkDir).create(recursive: true);
      final storage = _ControlledSweepStorage(
        audioDir: '${tempRoot.path}/audio',
        artworkDir: artworkDir,
      );
      final service = CacheService(
        settings: DeviceSettings(preferences: prefs),
        storage: storage,
      );
      await service.setArtworkMaxObjects(1);
      final cache = ArtworkCache(
        cacheService: service,
        repoOverride: _MemoryRepo(),
        clock: () => now,
      );
      await cache.ready;
      expect(storage.sweepCalls, 1);

      now = now.add(const Duration(minutes: 2));
      storage.fail = true;
      for (var i = 0; i < ArtworkCache.sweepWriteThreshold; i++) {
        await cache.putBytes(
          'https://p1.music.126.net/fail_$i.jpg',
          Uint8List.fromList([i]),
        );
      }
      await _waitUntil(() async => storage.sweepCalls == 2);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(storage.sweepCalls, 2);

      // 失败重试间隔内新增写不反复扫；满间隔且恢复后单笔新增即可补扫。
      now = now.add(const Duration(minutes: 4));
      await cache.putBytes(
        'https://p1.music.126.net/fail_extra.jpg',
        Uint8List.fromList([1]),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(storage.sweepCalls, 2);

      now = now.add(const Duration(minutes: 2));
      storage.fail = false;
      await cache.putBytes(
        'https://p1.music.126.net/recover.jpg',
        Uint8List.fromList([2]),
      );
      await _waitUntil(() async => storage.sweepCalls == 3);
    });
  });

  group('封面索引（sweep/clear 联动）', () {
    test('sweep 后清理索引中文件已缺失的条目', () async {
      final repo = _MemoryRepo();
      final fileSystem = manager.config.fileSystem;
      final present = await fileSystem.createFile('present.jpg');
      await present.writeAsBytes([1, 2, 3]);

      Future<void> seed(int id, String relativePath) async {
        await repo.insert(
          CacheObject(
            'https://p1.music.126.net/$relativePath',
            relativePath: relativePath,
            validTill: DateTime.now().add(const Duration(days: 1)),
            id: id,
          ),
        );
      }

      await seed(1, 'present.jpg');
      await seed(2, 'missing.jpg');

      final cache = ArtworkCache(
        cacheService: cacheService,
        managerOverride: manager,
        repoOverride: repo,
      );
      await cache.enforcePolicyNow();

      final remaining = await repo.getAllObjects();
      expect(remaining.map((o) => o.relativePath), ['present.jpg']);
    });

    test('并发同 key 刷新：旧快照按 id/relativePath 复读校验，不误删新索引', () async {
      const keyA = 'https://p1.music.126.net/a.jpg';
      const keyB = 'https://p1.music.126.net/b.jpg';
      const keyC = 'https://p1.music.126.net/c.jpg';
      final validTill = DateTime.now().add(const Duration(days: 1));
      final oldA = CacheObject(
        keyA,
        relativePath: 'a-old.jpg',
        validTill: validTill,
        id: 1,
      );
      final oldB = CacheObject(
        keyB,
        relativePath: 'b-old.jpg',
        validTill: validTill,
        id: 2,
      );
      final oldC = CacheObject(
        keyC,
        relativePath: 'c-old.jpg',
        validTill: validTill,
        id: 4,
      );
      final newA = CacheObject(
        keyA,
        relativePath: 'a-new.jpg',
        validTill: validTill.add(const Duration(minutes: 1)),
        id: 1,
      );
      // 同 key 重建路径时 id 也可能变化。
      final newB = CacheObject(
        keyB,
        relativePath: 'b-old.jpg',
        validTill: validTill.add(const Duration(minutes: 1)),
        id: 3,
      );
      final repo = _RefreshingRepo([newA, newB]);
      await repo.insert(oldA);
      await repo.insert(oldB);
      await repo.insert(oldC);
      final cache = ArtworkCache(
        cacheService: cacheService,
        managerOverride: _OfflineCacheManager(fileSystem: MemoryCacheSystem()),
        repoOverride: repo,
      );

      await cache.enforcePolicyNow();

      expect((await repo.get(keyA))?.relativePath, 'a-new.jpg');
      expect((await repo.get(keyB))?.id, 3);
      expect(await repo.get(keyC), isNull, reason: '真正缺失的旧条目仍被清理');
    });

    test('clean sweep 修复外部删除，只复核快照外候选', () async {
      final tempRoot = await Directory.systemTemp.createTemp('artwork_prune_');
      addTearDown(() async {
        if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
      });
      final artworkDir = '${tempRoot.path}/artwork';
      final storage = _SweepCountingStorage(
        audioDir: '${tempRoot.path}/audio',
        artworkDir: artworkDir,
      );
      // 真实缓存目录只剩 present.jpg：missing.jpg 已被系统 / 其它进程直接删除，
      // 本次 sweep 自己一个文件都没删。
      final present = File('$artworkDir/present.jpg');
      await present.parent.create(recursive: true);
      await present.writeAsBytes([1, 2, 3]);

      final service = CacheService(
        settings: DeviceSettings(preferences: prefs),
        storage: storage,
      );
      final repo = _MemoryRepo();
      Future<void> seed(int id, String relativePath) => repo.insert(
        CacheObject(
          'https://p1.music.126.net/$relativePath',
          relativePath: relativePath,
          validTill: DateTime.now().add(const Duration(days: 1)),
          id: id,
        ),
      );
      await seed(1, 'present.jpg');
      await seed(2, 'missing.jpg');

      final memoryFileSystem = MemoryCacheSystem();
      // 模拟扫描快照之后 manager 才下载并插入的索引：文件真实存在，但不在
      // surviving 集合里（清单一扫完就插入索引的竞态）。
      final fresh = await memoryFileSystem.createFile('fresh.jpg');
      await fresh.writeAsBytes([4, 5, 6]);
      final fileSystem = _CountingFileSystem(memoryFileSystem);
      final manager = _OfflineCacheManager(fileSystem: fileSystem);
      await seed(3, 'fresh.jpg');
      final cache = ArtworkCache(
        cacheService: service,
        managerOverride: manager,
        repoOverride: repo,
      );

      // 策略变更走非强制 sweep，与启动 / 写入阈值触发是同一条 _sweepNow 路径。
      await service.setArtworkStaleDays(30);
      await _waitUntil(
        () async =>
            repo.getAllCalls == 2 &&
            await repo.get('https://p1.music.126.net/missing.jpg') == null,
      );
      // 等策略变更触发的 sweep 落定，再走显式入口。
      await cache.ready;
      expect(storage.deletedFiles, 0, reason: '本次 sweep 没删任何文件');
      expect(repo.getAllCalls, 2, reason: 'clean sweep 对齐索引：快照读取 + 条件删除前复读校验');
      // 只复核不在快照里的条目：外部删除的 missing + 竞态新增的 fresh。
      expect(fileSystem.createFileCounts['missing.jpg'], 1);
      expect(fileSystem.createFileCounts['fresh.jpg'], 1);
      // 快照内的 present 不做任何文件探测。
      expect(fileSystem.createFileCounts['present.jpg'], isNull);
      expect(await repo.get('https://p1.music.126.net/present.jpg'), isNotNull);
      expect(
        await repo.get('https://p1.music.126.net/fresh.jpg'),
        isNotNull,
        reason: '扫描后新写入的索引不能被误删',
      );

      // 显式入口同样只复核快照外候选。
      await seed(4, 'missing2.jpg');
      await cache.enforcePolicyNow();
      expect(storage.sweepCalls, 2);
      expect(repo.getAllCalls, 4);
      expect(fileSystem.createFileCounts['present.jpg'], isNull);
      expect(fileSystem.createFileCounts['fresh.jpg'], 2);
      expect(fileSystem.createFileCounts['missing2.jpg'], 1);
      expect(await repo.get('https://p1.music.126.net/missing2.jpg'), isNull);

      // 分区被 UI 清理（CacheStorage 直删文件，不经过 manager）没有扫描结果，
      // 退回逐条探测，仍要清掉索引。
      await service.clear(CachePartition.artwork);
      await _waitUntil(
        () async =>
            repo.getAllCalls == 6 &&
            await repo.get('https://p1.music.126.net/present.jpg') == null,
      );
      expect(fileSystem.createFileCounts['present.jpg'], 1);
      expect(fileSystem.createFileCounts['fresh.jpg'], 3);
    });

    test('相对路径分隔符归一化：索引的 \\ 与扫描的 / 视为同一文件', () async {
      final tempRoot = await Directory.systemTemp.createTemp('artwork_sep_');
      addTearDown(() async {
        if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
      });
      final artworkDir = '${tempRoot.path}/artwork';
      final storage = _SweepCountingStorage(
        audioDir: '${tempRoot.path}/audio',
        artworkDir: artworkDir,
      );
      // 真实目录用平台分隔符；索引里模拟 Windows 风格的 `\`。
      final present = File('$artworkDir/nested/present.jpg');
      await present.parent.create(recursive: true);
      await present.writeAsBytes([1, 2, 3]);

      final service = CacheService(
        settings: DeviceSettings(preferences: prefs),
        storage: storage,
      );
      final repo = _MemoryRepo();
      await repo.insert(
        CacheObject(
          'https://p1.music.126.net/nested/present.jpg',
          relativePath: 'nested\\present.jpg',
          validTill: DateTime.now().add(const Duration(days: 1)),
          id: 1,
        ),
      );
      final fileSystem = _CountingFileSystem(MemoryCacheSystem());
      final cache = ArtworkCache(
        cacheService: service,
        managerOverride: _OfflineCacheManager(fileSystem: fileSystem),
        repoOverride: repo,
      );

      await cache.enforcePolicyNow();
      expect(
        await repo.get('https://p1.music.126.net/nested/present.jpg'),
        isNotNull,
        reason: '归一化后应命中存活集合，不能被当成缺失',
      );
      expect(fileSystem.createFileCalls, 0, reason: '命中存活集合的条目不该再做文件探测');
    });

    test('扫描不完整且非强制 sweep 不误删索引；显式入口逐条兜底', () async {
      final tempRoot = await Directory.systemTemp.createTemp(
        'artwork_prune_failed_',
      );
      addTearDown(() async {
        if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
      });
      // 封面目录从不创建：sweep 没扫到 ≠ 缓存全空。
      final storage = _SweepCountingStorage(
        audioDir: '${tempRoot.path}/audio',
        artworkDir: '${tempRoot.path}/missing_artwork',
      );
      final service = CacheService(
        settings: DeviceSettings(preferences: prefs),
        storage: storage,
      );
      final repo = _MemoryRepo();
      final present = await manager.config.fileSystem.createFile('present.jpg');
      await present.writeAsBytes([1, 2, 3]);
      await repo.insert(
        CacheObject(
          'https://p1.music.126.net/present.jpg',
          relativePath: 'present.jpg',
          validTill: DateTime.now().add(const Duration(days: 1)),
          id: 1,
        ),
      );
      final cache = ArtworkCache(
        cacheService: service,
        managerOverride: manager,
        repoOverride: repo,
      );

      await service.setArtworkStaleDays(30);
      await _waitUntil(() async => storage.sweepCalls == 1);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(storage.deletedFiles, 0);
      expect(repo.getAllCalls, 0, reason: '没扫到目录不能当成缓存全空');

      // 显式入口：扫描失败时退回逐条 exists()，文件还在就不删索引。
      await cache.enforcePolicyNow();
      expect(storage.sweepCalls, 2);
      expect(repo.getAllCalls, 1);
      expect(await repo.get('https://p1.music.126.net/present.jpg'), isNotNull);
    });
  });

  group('封面元数据：只 touch 时跳过写入', () {
    test('内容字段未变不调用内部写入；validTill / eTag / 新 key 才写', () async {
      final repo = _RecordingRepo();
      final wrapper = wrapArtworkRepository(repo);
      final validTill = DateTime.fromMillisecondsSinceEpoch(1700000000000);
      const url = 'https://p1.music.126.net/touch.jpg';
      final original = CacheObject(
        url,
        key: 'touch-key',
        relativePath: 'touch.jpg',
        validTill: validTill,
        eTag: 'v1',
        id: 1,
        length: 3,
      );
      await repo.insert(original);
      repo.resetCounts();

      // flutter_cache_manager 命中后只改 touched：内容字段全部相同。
      final touchedOnly = CacheObject(
        url,
        key: original.key,
        relativePath: original.relativePath,
        validTill: validTill,
        eTag: 'v1',
        id: 1,
        length: 3,
        touched: DateTime.now(),
      );
      final result = await wrapper.updateOrInsert(touchedOnly);

      expect(repo.updateOrInsertCalls, 0, reason: 'touch 不是内容变化，不该重写元数据文件');
      expect(identical(result, original), isTrue, reason: '直接返回索引里的旧对象');

      await wrapper.updateOrInsert(
        CacheObject(
          url,
          key: original.key,
          relativePath: original.relativePath,
          validTill: validTill.add(const Duration(minutes: 1)),
          eTag: 'v1',
          id: 1,
          length: 3,
          touched: DateTime.now(),
        ),
      );
      expect(repo.updateOrInsertCalls, 1, reason: '有效期变化必须落盘');

      await wrapper.updateOrInsert(
        CacheObject(
          url,
          key: original.key,
          relativePath: original.relativePath,
          validTill: validTill,
          eTag: 'v2',
          id: 1,
          length: 3,
          touched: DateTime.now(),
        ),
      );
      expect(repo.updateOrInsertCalls, 2, reason: 'eTag 变化必须落盘');

      await wrapper.updateOrInsert(
        CacheObject(
          url,
          key: 'new-key',
          relativePath: 'new.jpg',
          validTill: validTill,
          id: 2,
        ),
      );
      expect(repo.updateOrInsertCalls, 3, reason: '新 key 必须走插入');
    });

    test('open 完成前访问索引会等待，不会把未打开当成空索引 / 抛空断言', () async {
      final repo = _LateOpenRepo();
      final wrapper = wrapArtworkRepository(repo);

      final openFuture = wrapper.open();
      final objectsFuture = wrapper.getAllObjects();
      expect(repo.getAllCalls, 0, reason: 'open 未完成前不能直接查底层仓库');

      repo.openGate.complete(true);
      expect(await openFuture, isTrue);
      expect(await objectsFuture, isEmpty);
      expect(repo.getAllCalls, 1);
    });
  });

  group('真实 manager（内存 repo + 临时持久目录）', () {
    test('使用持久目录写入；内部淘汰查询被置空（交给 sweep）', () async {
      final tempRoot = await Directory.systemTemp.createTemp(
        'artwork_manager_',
      );
      addTearDown(() async {
        if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
      });
      final artworkDir = '${tempRoot.path}/artwork';
      final service = CacheService(
        settings: DeviceSettings(preferences: prefs),
        storage: IoCacheStorage(
          audioDirOverride: '${tempRoot.path}/audio',
          artworkDirOverride: artworkDir,
        ),
      );
      final cache = ArtworkCache(
        cacheService: service,
        repoOverride: NonStoringObjectProvider(),
      );

      final manager = await cache.manager;
      await cache.ready;
      expect(manager, isA<ArtworkCacheManager>());
      expect(
        manager.config.repo.getObjectsOverCapacity(0),
        completion(isEmpty),
      );
      expect(
        manager.config.repo.getOldObjects(Duration.zero),
        completion(isEmpty),
      );

      final file = await manager.putFile(
        'https://p1.music.126.net/manager.jpg',
        Uint8List.fromList([1, 2, 3]),
        key: 'manager-key',
        fileExtension: 'jpg',
      );
      expect(file.path, startsWith(artworkDir));
      expect(await file.exists(), isTrue);
    });
  });

  group('系统媒体会话封面本地化（cachedFilePath）', () {
    late _RecordingCacheManager manager;

    setUp(() {
      manager = _RecordingCacheManager();
    });

    tearDown(() => manager.dispose());

    test('命中持久缓存：直接返回本地文件路径', () async {
      final cache = ArtworkCache(
        cacheService: cacheService,
        managerOverride: manager,
      );
      const url = 'https://p1.music.126.net/media-cached.jpg';
      final file = await manager.putFile(
        url,
        Uint8List.fromList([1, 2, 3]),
        fileExtension: 'jpg',
      );

      expect(await cache.cachedFilePath(url), file.path);
      expect(manager.singleFileCalls, 0);
    });

    test('未命中 + 下载：带浏览器 UA 请求头（修复 CDN 403）', () async {
      final cache = ArtworkCache(
        cacheService: cacheService,
        managerOverride: manager,
      );
      const url = 'https://p1.music.126.net/media-miss.jpg';

      expect(await cache.cachedFilePath(url), isNull);
      expect(manager.singleFileCalls, 1);
      expect(manager.lastHeaders?['User-Agent'], ArtworkCache.browserUserAgent);
      expect(manager.lastHeaders?['Referer'], 'https://music.163.com/');
    });

    test('省流网关开启：未命中不触网（getSingleFile 不被调用）', () async {
      final cache = ArtworkCache(
        cacheService: cacheService,
        managerOverride: manager,
      )..networkImageBlocked = () => true;
      const url = 'https://p1.music.126.net/media-blocked.jpg';

      expect(await cache.cachedFilePath(url), isNull);
      expect(manager.singleFileCalls, 0);
    });
  });

  group('省流网关（networkBlocked）', () {
    late ArtworkCacheManager manager;

    setUp(() {
      manager = ArtworkCacheManager(
        Config(
          'artwork_blocked_test',
          repo: _MemoryRepo(),
          fileSystem: MemoryCacheSystem(),
          fileService: HttpFileService(),
        ),
        onUsed: () {},
        networkBlocked: () => true,
      );
    });

    tearDown(() => manager.dispose());

    test('网关开启 + 未缓存：直接报错（不发起网络请求）', () async {
      await expectLater(
        manager.getFileStream('https://p1.music.126.net/not_cached.jpg'),
        emitsError(isA<ArtworkNetworkBlockedException>()),
      );
    });

    test('网关开启 + 已缓存：返回缓存文件（过期也不触发网络刷新）', () async {
      const url = 'https://p1.music.126.net/cached.jpg';
      final file = await manager.putFile(
        url,
        Uint8List.fromList([1, 2, 3]),
        fileExtension: 'jpg',
        maxAge: const Duration(seconds: -1), // 故意过期：省流下仍直接返回
      );
      expect(await file.exists(), isTrue);

      final events = await manager.getFileStream(url).toList();
      expect(events, hasLength(1));
      final info = events.single as FileInfo;
      expect(info.source, FileSource.Cache);
      expect(info.file.path, file.path);
    });
  });

  group('封面元数据（cachedFileInfo）', () {
    test('命中缓存返回文件大小与修改时间（不读字节）', () async {
      final tempRoot = await Directory.systemTemp.createTemp('artwork_info_');
      addTearDown(() async {
        if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
      });
      final service = CacheService(
        settings: DeviceSettings(preferences: prefs),
        storage: IoCacheStorage(
          audioDirOverride: '${tempRoot.path}/audio',
          artworkDirOverride: '${tempRoot.path}/artwork',
        ),
      );
      final cache = ArtworkCache(
        cacheService: service,
        repoOverride: NonStoringObjectProvider(),
      );
      const url = 'https://p1.music.126.net/info.jpg';
      final manager = await cache.manager;
      await cache.ready;
      final file = await manager.putFile(
        url,
        Uint8List.fromList([1, 2, 3, 4, 5]),
        fileExtension: 'jpg',
      );
      final modified = DateTime.fromMillisecondsSinceEpoch(1700000000000);
      await File(file.path).setLastModified(modified);

      expect(await cache.cachedFileInfo(url), (
        sizeBytes: 5,
        modifiedMs: modified.millisecondsSinceEpoch,
      ));
    });

    group('未命中 / 异常', () {
      late _StubInfoCacheManager manager;

      setUp(() => manager = _StubInfoCacheManager());

      tearDown(() => manager.dispose());

      test('未命中返回 null', () async {
        final cache = ArtworkCache(
          cacheService: cacheService,
          managerOverride: manager,
        );

        expect(
          await cache.cachedFileInfo('https://p1.music.126.net/miss.jpg'),
          isNull,
        );
      });

      test('索引命中但文件不存在返回 null', () async {
        final cache = ArtworkCache(
          cacheService: cacheService,
          managerOverride: manager,
        );
        manager.hitRelativePath = 'gone.jpg';

        expect(
          await cache.cachedFileInfo('https://p1.music.126.net/gone.jpg'),
          isNull,
        );
      });

      test('getFileFromCache 抛异常返回 null（不向上传播）', () async {
        final cache = ArtworkCache(
          cacheService: cacheService,
          managerOverride: manager,
        );
        manager.error = StateError('索引不可用');

        expect(
          await cache.cachedFileInfo('https://p1.music.126.net/broken.jpg'),
          isNull,
        );
      });
    });
  });

  group('单曲封面缓存（remove / usageOf）', () {
    test('删除命中缓存的文件并清空占用；未命中返回 false', () async {
      final tempRoot = await Directory.systemTemp.createTemp('artwork_remove_');
      addTearDown(() async {
        if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
      });
      final service = CacheService(
        settings: DeviceSettings(preferences: prefs),
        storage: IoCacheStorage(
          audioDirOverride: '${tempRoot.path}/audio',
          artworkDirOverride: '${tempRoot.path}/artwork',
        ),
      );
      final cache = ArtworkCache(
        cacheService: service,
        repoOverride: NonStoringObjectProvider(),
      );
      const url = 'https://p1.music.126.net/single.jpg';
      final manager = await cache.manager;
      await cache.ready;
      final file = await manager.putFile(
        url,
        Uint8List.fromList([1, 2, 3, 4, 5]),
        fileExtension: 'jpg',
      );
      expect(await file.exists(), isTrue);

      final usage = await cache.usageOf(url);
      expect(usage, const CacheUsage(bytes: 5, count: 1));

      expect(await cache.remove(url), isTrue);
      expect(await file.exists(), isFalse);
      expect(await cache.usageOf(url), CacheUsage.zero);

      // 未缓存再删：false（不是错误）。
      expect(await cache.remove(url), isFalse);
    });
  });
}

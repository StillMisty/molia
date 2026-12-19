import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:molia/data/settings/device_settings.dart';
import 'package:molia/domain/models/download.dart';
import 'package:molia/domain/models/track.dart';
import 'package:molia/services/audio_cache_store.dart';
import 'package:molia/services/cache_service.dart';
import 'package:molia/services/cache_storage.dart';
import 'package:molia/services/download/download_records.dart';
import 'package:molia/services/local_media_lookup.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_download_storage.dart';

/// 本地可直接播放副本解析（LocalMediaLookup）：记录优先、缓存音质回退、
/// 零字节 / 半成品排除、LRU 刷新与记录就绪等待。
void main() {
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  Track makeTrack({
    String sourceKey = 'kw',
    String songId = '1',
    List<AudioQuality> qualities = const [
      AudioQuality(type: '320k'),
      AudioQuality(type: '128k'),
    ],
  }) => Track(
    id: TrackId(sourceKey, songId),
    title: '测试歌曲',
    artists: const [Artist(name: '歌手')],
    album: '专辑',
    duration: const Duration(minutes: 3),
    origin: TrackOrigin.builtin,
    qualities: qualities,
    payload: {'songmid': songId},
  );

  DownloadedTrack makeRecord({
    String originSourceKey = 'kw',
    String originSongId = '1',
    String? filePath,
    bool imported = false,
    String? localKey,
  }) => DownloadedTrack(
    originSourceKey: originSourceKey,
    originSongId: originSongId,
    title: '测试歌曲',
    filePath: filePath,
    imported: imported,
    localKey: localKey,
    downloadedAt: 1,
  );

  CacheService makeCache(CacheStorage storage) => CacheService(
    storage: storage,
    settings: DeviceSettings(preferences: prefs),
  );

  LocalMediaLookup makeLookup({
    DownloadRecords? records,
    FakeDownloadStorage? storage,
    CacheService? cacheService,
    Future<void> Function()? ensureReady,
    String Function()? preferredQuality,
  }) => LocalMediaLookup(
    records: records ?? DownloadRecords(initialized: true),
    ensureReady: ensureReady ?? () async {},
    storage: storage ?? FakeDownloadStorage(),
    cacheService: cacheService,
    preferredQuality: preferredQuality,
  );

  String cacheName(
    String quality, {
    String sourceKey = 'kw',
    String songId = '1',
  }) => AudioCacheStore.key(
    sourceKey: sourceKey,
    songId: songId,
    quality: quality,
  );

  test('下载记录优先：文件存在才命中，缺失回退完整缓存', () async {
    final storage = FakeDownloadStorage();
    storage.files['/downloads/a.mp3'] = [1, 2, 3];
    final cacheStorage = _FakeCacheStorage();
    final name320 = cacheName('320k');
    storage.files['/cache/audio/$name320'] = [7, 7, 7];
    final cacheService = makeCache(cacheStorage);
    final records = DownloadRecords(
      initialized: true,
      records: [makeRecord(filePath: '/downloads/a.mp3')],
    );
    final lookup = makeLookup(
      records: records,
      storage: storage,
      cacheService: cacheService,
    );
    final track = makeTrack();

    final downloaded = await lookup.resolve(track);
    expect(downloaded, isNotNull);
    expect(downloaded!.kind, LocalMediaSourceKind.downloaded);
    expect(downloaded.uri, Uri.file('/downloads/a.mp3'));
    expect(cacheStorage.touched, isEmpty, reason: '记录命中不探测 / 不刷新缓存');

    // 记录文件缺失：回退完整音频缓存。
    storage.files.remove('/downloads/a.mp3');
    final cached = await lookup.resolve(track, quality: '320k');
    expect(cached, isNotNull);
    expect(cached!.kind, LocalMediaSourceKind.cached);
    expect(cached.uri.toFilePath(), '/cache/audio/$name320');
    expect(cacheStorage.touched, contains('/cache/audio/$name320'));
  });

  test('本地导入记录也命中 file URI（来源 imported）', () async {
    final storage = FakeDownloadStorage();
    storage.files['/music/a.mp3'] = [1, 2, 3];
    final imported = makeRecord(
      originSourceKey: kLocalSourceKey,
      originSongId: 'file:abc',
      localKey: 'file:abc',
      imported: true,
      filePath: '/music/a.mp3',
    );
    final lookup = makeLookup(
      records: DownloadRecords(initialized: true, records: [imported]),
      storage: storage,
    );

    final recordHit = await lookup.resolveRecord(imported);
    expect(recordHit, isNotNull);
    expect(recordHit!.kind, LocalMediaSourceKind.imported);
    expect(recordHit.uri, Uri.file('/music/a.mp3'));

    // resolve 的记录优先分支同样保留 imported 来源。
    final importedRecord = makeRecord(imported: true, filePath: '/music/a.mp3');
    final viaResolve = await makeLookup(
      records: DownloadRecords(initialized: true, records: [importedRecord]),
      storage: storage,
    ).resolve(makeTrack());
    expect(viaResolve, isNotNull);
    expect(viaResolve!.kind, LocalMediaSourceKind.imported);
    expect(viaResolve.uri, Uri.file('/music/a.mp3'));

    storage.files.remove('/music/a.mp3');
    expect(await lookup.resolveRecord(imported), isNull);
  });

  test('精确音质优先于偏好与曲目可用音质，未命中按偏好 / 可用音质回退', () async {
    final storage = FakeDownloadStorage();
    final cacheStorage = _FakeCacheStorage();
    final track = makeTrack(
      qualities: const [
        AudioQuality(type: 'flac'),
        AudioQuality(type: '128k'),
      ],
    );
    final nameFlac = cacheName('flac');
    final name128 = cacheName('128k');
    storage.files['/cache/audio/$name128'] = [1, 2, 3];
    storage.files['/cache/audio/$nameFlac'] = [4, 5, 6];
    final lookup = makeLookup(
      storage: storage,
      cacheService: makeCache(cacheStorage),
      preferredQuality: () => '320k',
    );

    // 偏好 320k 不在可用列表 → pickQualityFor 降级为 128k，排在曲目声明顺序前。
    final preferred = await lookup.resolve(track);
    expect(preferred?.kind, LocalMediaSourceKind.cached);
    expect(preferred?.uri.toFilePath(), '/cache/audio/$name128');

    // 显式精确音质 flac 排在偏好 128k 之前。
    final exact = await lookup.resolve(track, quality: 'flac');
    expect(exact?.uri.toFilePath(), '/cache/audio/$nameFlac');

    // 去掉 128k 缓存：偏好候选未命中，回退曲目可用音质 flac。
    storage.files.remove('/cache/audio/$name128');
    final fallback = await lookup.resolve(track);
    expect(fallback?.uri.toFilePath(), '/cache/audio/$nameFlac');
  });

  test('缺省偏好音质为 320k', () async {
    final storage = FakeDownloadStorage();
    final cacheStorage = _FakeCacheStorage();
    final name320 = cacheName('320k');
    final name128 = cacheName('128k');
    storage.files['/cache/audio/$name320'] = [1];
    storage.files['/cache/audio/$name128'] = [2];
    final lookup = makeLookup(
      storage: storage,
      cacheService: makeCache(cacheStorage),
    );

    final hit = await lookup.resolve(makeTrack());
    expect(hit?.uri.toFilePath(), '/cache/audio/$name320');
  });

  test('音质候选去重保序：重复音质只探测一次', () async {
    final storage = _ProbeRecordingDownloadStorage();
    final lookup = makeLookup(
      storage: storage,
      cacheService: makeCache(_FakeCacheStorage()),
      preferredQuality: () => '128k',
    );
    final track = makeTrack(
      qualities: const [
        AudioQuality(type: 'flac'),
        AudioQuality(type: '128k'),
        AudioQuality(type: 'flac'),
        AudioQuality(type: '128k'),
      ],
    );

    expect(await lookup.resolve(track, quality: '128k'), isNull);
    final probed = [
      for (final path in storage.existsCalls)
        if (path.startsWith('/cache/audio/')) path.split('/').last,
    ];
    expect(probed, [cacheName('128k'), cacheName('flac')]);
  });

  test('零字节缓存不命中，继续回退下一音质', () async {
    final storage = FakeDownloadStorage();
    final cacheStorage = _FakeCacheStorage();
    final name320 = cacheName('320k');
    final name128 = cacheName('128k');
    storage.files['/cache/audio/$name320'] = [];
    storage.files['/cache/audio/$name128'] = [1, 2, 3];
    final lookup = makeLookup(
      storage: storage,
      cacheService: makeCache(cacheStorage),
    );

    final hit = await lookup.resolve(makeTrack());
    expect(hit?.kind, LocalMediaSourceKind.cached);
    expect(hit?.uri.toFilePath(), '/cache/audio/$name128');
    expect(cacheStorage.touched, isNot(contains('/cache/audio/$name320')));
    expect(cacheStorage.touched, contains('/cache/audio/$name128'));

    storage.files.remove('/cache/audio/$name128');
    expect(await lookup.resolve(makeTrack()), isNull);
  });

  test('完整缓存命中：音质回退，半成品 .part 不算命中', () async {
    final storage = FakeDownloadStorage();
    final cacheStorage = _FakeCacheStorage();
    final name320 = cacheName('320k');
    final name128 = cacheName('128k');
    final lookup = makeLookup(
      storage: storage,
      cacheService: makeCache(cacheStorage),
    );
    final track = makeTrack();

    expect(await lookup.resolve(track), isNull);

    // 只有 128k 完整缓存：偏好 320k 在前，未命中回退 128k。
    storage.files['/cache/audio/$name128'] = [1, 2, 3];
    final fallback = await lookup.resolve(track);
    expect(fallback?.uri.toFilePath(), '/cache/audio/$name128');

    // 320k 有完整文件但同时有同名 `.part`：半成品不命中，仍回退 128k。
    storage.files['/cache/audio/$name320'] = [7, 7, 7, 7];
    storage.files['/cache/audio/$name320.part'] = [7];
    expect(
      (await lookup.resolve(track))?.uri.toFilePath(),
      '/cache/audio/$name128',
    );

    // 指定音质同样走回退链；精确命中 128k。
    expect(
      (await lookup.resolve(track, quality: '128k'))?.uri.toFilePath(),
      '/cache/audio/$name128',
    );
  });

  test('缓存命中触发 touch 且不等待挂起的 touch Future', () async {
    final storage = FakeDownloadStorage();
    final cacheStorage = _HangingTouchCacheStorage();
    final name320 = cacheName('320k');
    storage.files['/cache/audio/$name320'] = [1, 2, 3];
    final lookup = makeLookup(
      storage: storage,
      cacheService: makeCache(cacheStorage),
    );

    final hit = await lookup
        .resolve(makeTrack(), quality: '320k')
        .timeout(const Duration(seconds: 1));
    expect(hit?.uri.toFilePath(), '/cache/audio/$name320');
    expect(cacheStorage.touchStarted.isCompleted, isTrue);
    cacheStorage.touchGate.complete();
    await pumpEventQueue();
  });

  test('记录未就绪先等待 ensureReady，就绪后不再等待', () async {
    final storage = FakeDownloadStorage();
    storage.files['/downloads/a.mp3'] = [1, 2, 3];
    final gate = Completer<void>();
    var ensureReadyCalls = 0;
    final records = DownloadRecords(
      initialized: false,
      records: [makeRecord(filePath: '/downloads/a.mp3')],
    );
    final lookup = makeLookup(
      records: records,
      storage: storage,
      ensureReady: () {
        ensureReadyCalls++;
        return gate.future;
      },
    );

    var completed = false;
    final future = lookup.resolve(makeTrack()).then((value) {
      completed = true;
      return value;
    });
    await pumpEventQueue();
    expect(ensureReadyCalls, 1);
    expect(completed, isFalse, reason: '记录未就绪时取链必须等待 ready');

    records.markInitialized();
    gate.complete();
    final hit = await future;
    expect(hit?.uri, Uri.file('/downloads/a.mp3'));

    final again = await lookup.resolve(makeTrack());
    expect(again?.uri, Uri.file('/downloads/a.mp3'));
    expect(ensureReadyCalls, 1, reason: '已就绪后直接查记录');
  });

  test('本地曲目与无源曲目返回 null（local 音源由 local source 处理）', () async {
    final storage = FakeDownloadStorage();
    storage.files['/downloads/local.mp3'] = [1, 2, 3];
    final records = DownloadRecords(
      initialized: true,
      records: [
        makeRecord(
          originSourceKey: kLocalSourceKey,
          originSongId: 'kw:1',
          filePath: '/downloads/local.mp3',
        ),
      ],
    );
    var ensureReadyCalls = 0;
    final lookup = makeLookup(
      records: records,
      storage: storage,
      cacheService: makeCache(_FakeCacheStorage()),
      ensureReady: () async {
        ensureReadyCalls++;
      },
    );

    final localTrack = Track(
      id: const TrackId(kLocalSourceKey, 'kw:1'),
      title: '本地副本',
      origin: TrackOrigin.localFile,
      payload: const {'path': '/downloads/local.mp3'},
    );
    expect(await lookup.resolve(localTrack), isNull);
    expect(ensureReadyCalls, 0, reason: '本地曲目直接交给 local 音源');

    final noSource = Track(
      id: const TrackId('', '1'),
      title: '无源曲目',
      origin: TrackOrigin.builtin,
    );
    expect(await lookup.resolve(noSource), isNull);
  });

  test('无记录无缓存返回 null（不触网）', () async {
    final storage = _ProbeRecordingDownloadStorage();
    final cacheStorage = _FakeCacheStorage();
    final lookup = makeLookup(
      storage: storage,
      cacheService: makeCache(cacheStorage),
    );

    expect(await lookup.resolve(makeTrack()), isNull);
    expect(cacheStorage.touched, isEmpty);
    expect(storage.existsCalls, isNotEmpty);

    // 缓存未注入时同样直接回落 null，不产生额外依赖。
    final noCache = makeLookup(storage: storage);
    expect(await noCache.resolve(makeTrack()), isNull);
  });
}

class _FakeCacheStorage implements CacheStorage {
  static const String _audioDir = '/cache/audio';

  /// 命中刷新访问时间的调用记录。
  final List<String> touched = [];

  @override
  Future<String?> audioCacheDir() async => _audioDir;

  @override
  Future<String?> artworkCacheDir() async => null;

  @override
  Future<int?> totalSpaceBytes() async => null;

  @override
  Future<CacheUsage> usage(String dirPath) async => CacheUsage.zero;

  @override
  Future<Map<String, int>> listFiles(String dirPath) async => const {};

  @override
  Future<CacheDeleteResult> deleteWhere(
    String dirPath, {
    required bool Function(String fileName) test,
    CachePathProtection? protection,
  }) async => const CacheDeleteResult();

  @override
  Future<CacheDeleteResult> deleteMatching(
    String dirPath, {
    required String prefix,
    Duration protectAge = Duration.zero,
    CachePathProtection? protection,
  }) async => const CacheDeleteResult();

  @override
  Future<CacheDeleteResult> clear(
    String dirPath, {
    CachePathProtection? protection,
  }) async => const CacheDeleteResult();

  @override
  Future<CacheDeleteResult> enforceAudioLimit(
    String dirPath, {
    required int maxBytes,
    required Duration protectAge,
    CachePathProtection? protection,
  }) async => const CacheDeleteResult();

  @override
  Future<void> touch(String path, {DateTime? modifiedAt}) async {
    touched.add(path);
  }

  @override
  Future<CacheSweepResult> sweepArtwork(
    String dirPath, {
    required int maxObjects,
    required int staleDays,
  }) async => CacheSweepResult.failed;
}

/// 记录 touch 开始并挂起：验证取链返回不等待访问刷新 IO。
class _HangingTouchCacheStorage extends _FakeCacheStorage {
  final Completer<void> touchStarted = Completer<void>();
  final Completer<void> touchGate = Completer<void>();

  @override
  Future<void> touch(String path, {DateTime? modifiedAt}) async {
    if (!touchStarted.isCompleted) touchStarted.complete();
    await touchGate.future;
  }
}

/// 记录文件探测顺序：验证音质候选去重保序。
class _ProbeRecordingDownloadStorage extends FakeDownloadStorage {
  final List<String> existsCalls = [];

  @override
  Future<bool> fileExists(String path) {
    existsCalls.add(path);
    return super.fileExists(path);
  }
}

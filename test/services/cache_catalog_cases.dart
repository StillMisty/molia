import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:molia/data/cache_catalog_repository.dart';
import 'package:molia/data/mapping/track_mapper.dart';
import 'package:molia/domain/models/cache_catalog.dart';
import 'package:molia/services/audio_cache_store.dart';
import 'package:molia/services/cache_catalog.dart';
import 'package:molia/services/cache_service.dart';
import 'package:molia/services/cache_storage_io.dart';
import 'package:molia/sources/source_track.dart';

import '../support/memory_database.dart';

CacheCatalogEntry _entry(
  String fileName, {
  String partition = CacheCatalogPartitions.audio,
  int bytes = 100,
  CacheEntryState state = CacheEntryState.ready,
  int createdAt = 1,
  int lastAccessAt = 1,
  String? sourceKey,
  String? songId,
  String? quality,
}) => CacheCatalogEntry(
  partition: partition,
  fileName: fileName,
  bytes: bytes,
  state: state,
  createdAt: createdAt,
  lastAccessAt: lastAccessAt,
  sourceKey: sourceKey,
  songId: songId,
  quality: quality,
);

void main() {
  group('CacheCatalogRepository', () {
    test('写入 / 读取 / 状态更新 / 删除与字段往返', () async {
      final db = openMemoryDatabase();
      addTearDown(db.close);
      final repository = CacheCatalogRepository(databaseProvider: () => db);

      await repository.upsertAll([
        _entry('a', bytes: 400, sourceKey: 'wy', songId: '1', quality: '320k'),
        _entry('b.part', state: CacheEntryState.writing, bytes: 50),
        _entry('cover.jpg', partition: CacheCatalogPartitions.artwork),
      ]);

      final rows = await repository.loadAll();
      expect(rows, hasLength(3));
      final audio = rows.singleWhere((row) => row.fileName == 'a');
      expect(audio.bytes, 400);
      expect(audio.state, CacheEntryState.ready);
      expect(audio.sourceKey, 'wy');
      expect(audio.songId, '1');
      expect(audio.quality, '320k');
      final writing = rows.singleWhere((row) => row.fileName == 'b.part');
      expect(writing.state, CacheEntryState.writing);
      expect(writing.sourceKey, isNull);
      expect(
        rows.where((row) => row.partition == CacheCatalogPartitions.artwork),
        hasLength(1),
      );

      // 主键 upsert：同键替换状态与字节数。
      await repository.upsertAll([
        _entry('b.part', bytes: 999, state: CacheEntryState.ready),
      ]);
      final updated = await repository.loadAll();
      expect(updated.singleWhere((row) => row.fileName == 'b.part').bytes, 999);
      expect(
        updated.singleWhere((row) => row.fileName == 'b.part').state,
        CacheEntryState.ready,
      );

      await repository.removeAll(const [
        (partition: CacheCatalogPartitions.audio, fileName: 'a'),
      ]);
      expect((await repository.loadAll()).map((row) => row.fileName).toSet(), {
        'b.part',
        'cover.jpg',
      });

      // 缓存目录不是同步真值：不参与 maxSyncVersion 扫描。
      expect(await db.maxSyncVersion(), (physical: 0, counter: 0));
    });
  });

  group('CacheCatalog', () {
    test('内存视图按分区 / 状态过滤，支持 touch 与 replacePartition', () async {
      final persistence = InMemoryCacheCatalogPersistence();
      final catalog = CacheCatalog(
        persistence: persistence,
        clock: () => DateTime.fromMillisecondsSinceEpoch(100),
      );
      await catalog.upsertAll([
        _entry('a', bytes: 10, createdAt: 1, lastAccessAt: 1),
        _entry('b.part', state: CacheEntryState.writing, bytes: 3),
        _entry('x.jpg', partition: CacheCatalogPartitions.artwork, bytes: 7),
      ]);

      expect(await catalog.readyIndex(CacheCatalogPartitions.audio), {'a': 10});
      expect(
        (await catalog.entries(
          partition: CacheCatalogPartitions.audio,
          state: CacheEntryState.writing,
        )).map((entry) => entry.fileName),
        ['b.part'],
      );

      await catalog.touch(
        CacheCatalogPartitions.audio,
        'a',
        DateTime.fromMillisecondsSinceEpoch(50),
      );
      final touched = (await catalog.entries(
        partition: CacheCatalogPartitions.audio,
      )).singleWhere((entry) => entry.fileName == 'a');
      expect(touched.lastAccessAt, 50);
      expect(touched.createdAt, 1);

      // 只替换音频分区：未变化条目跳过写入，缺失条目删除，其它分区保留。
      final changed = await catalog.replacePartition(
        CacheCatalogPartitions.audio,
        [
          _entry('a', bytes: 10, createdAt: 1, lastAccessAt: 50),
          _entry(
            'new',
            bytes: 20,
            createdAt: 1,
            lastAccessAt: 100,
            sourceKey: 'kw',
            songId: '9',
            quality: 'flac',
          ),
        ],
      );
      expect(changed, isTrue);
      expect(await catalog.readyIndex(CacheCatalogPartitions.audio), {
        'a': 10,
        'new': 20,
      });
      expect(
        (await catalog.entries(partition: CacheCatalogPartitions.artwork))
            .map((entry) => entry.fileName),
        ['x.jpg'],
      );
      expect(
        await catalog.replacePartition(CacheCatalogPartitions.audio, [
          _entry('a', bytes: 10, createdAt: 1, lastAccessAt: 50),
          _entry(
            'new',
            bytes: 20,
            createdAt: 1,
            lastAccessAt: 100,
            sourceKey: 'kw',
            songId: '9',
            quality: 'flac',
          ),
        ]),
        isFalse,
      );
      // 写入已落到持久化层。
      expect(persistence.loadAll().then((rows) => rows.length), completion(3));
    });
  });

  group('AudioCacheStore 缓存目录模式', () {
    late Directory tempRoot;
    late _CountingStorage storage;
    late CacheCatalog catalog;
    late AudioCacheStore store;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp('cache_catalog_test_');
      storage = _CountingStorage(
        audioDirOverride: '${tempRoot.path}/audio_cache',
        artworkDirOverride: '${tempRoot.path}/artwork_cache',
      );
      catalog = CacheCatalog(persistence: InMemoryCacheCatalogPersistence());
      store = AudioCacheStore(storage: storage, catalog: catalog);
    });

    tearDown(() async {
      if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
    });

    String audioDir() => '${tempRoot.path}/audio_cache';

    Future<File> writeFile(String name, int sizeBytes) async {
      final file = File('${audioDir()}/$name');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(List<int>.filled(sizeBytes, 0));
      return file;
    }

    test('查询只读 catalog，不再列举整个缓存目录', () async {
      final complete = AudioCacheStore.key(
        sourceKey: 'kw',
        songId: '9',
        quality: '320k',
      );
      await writeFile(complete, 400);
      // 未对账前目录为空（不扫目录，目录模式主查询来源是 catalog）。
      expect(await store.index(), isEmpty);
      expect(
        await store.usageForTrack(sourceKey: 'kw', songId: '9'),
        CacheUsage.zero,
      );

      expect(await store.reconcileCatalog(), isTrue);
      final scans = storage.listFilesCalls;
      expect(scans, greaterThanOrEqualTo(1));

      expect(await store.index(), {complete: 400});
      expect(
        await store.usageForTrack(sourceKey: 'kw', songId: '9'),
        const CacheUsage(bytes: 400, count: 1),
      );
      expect(await store.completeIndexOrNull(), {complete: 400});
      expect(storage.listFilesCalls, scans, reason: '目录查询不应再列举文件系统');
    });

    test('对账登记完整文件、半成品单独统计，并处理外删缺失与崩溃 writing', () async {
      final track = SourceTrack(
        sourceKey: 'kw',
        origin: 'builtin',
        title: 'Song',
        artist: 'Artist',
        album: '',
        qualities: const [
          SourceQuality(type: '320k'),
          SourceQuality(type: 'flac'),
        ],
        raw: const {'songmid': '9'},
      );
      final domain = trackFromSourceTrack(track);
      final complete320 = AudioCacheStore.keyForSource(track, quality: '320k');
      final completeFlac = AudioCacheStore.keyForSource(track, quality: 'flac');
      final part320 = '$complete320$audioCachePartSuffix';
      final mime = '$complete320$audioCacheMimeSuffix';
      await writeFile(complete320, 400);
      await writeFile(part320, 900);
      await writeFile(mime, 7);

      // 预置一条已不存在的崩溃遗留 writing 条目与一条状态滞后的 writing。
      await catalog.upsertAll([
        _entry('crashed.part', state: CacheEntryState.writing, bytes: 12),
        _entry(completeFlac, state: CacheEntryState.writing, bytes: 1),
      ]);
      await writeFile(completeFlac, 200);

      expect(await store.reconcileCatalog(), isTrue);
      expect(await store.index(), {complete320: 400, completeFlac: 200});
      expect(
        await store.usageForTrack(sourceKey: 'kw', songId: '9'),
        const CacheUsage(bytes: 600, count: 2),
      );
      expect(
        await store.writingUsageForTrack(sourceKey: 'kw', songId: '9'),
        const CacheUsage(bytes: 907, count: 2),
      );
      expect(
        AudioCacheStore.cachedQualitiesForTrack(domain, await store.index()),
        ['320k', 'flac'],
      );
      final entries = await catalog.entries(
        partition: CacheCatalogPartitions.audio,
      );
      expect(entries.any((entry) => entry.fileName == 'crashed.part'), isFalse);
      expect(
        entries.singleWhere((entry) => entry.fileName == completeFlac).state,
        CacheEntryState.ready,
      );
      expect(
        entries.singleWhere((entry) => entry.fileName == part320).state,
        CacheEntryState.writing,
      );

      // 外部删文件 / 新文件出现：对账自愈。
      await File('${audioDir()}/$complete320').delete();
      final other = AudioCacheStore.key(sourceKey: 'kw', songId: 'other');
      await writeFile(other, 50);
      expect(await store.index(), contains(complete320));
      expect(await store.reconcileCatalog(), isTrue);
      expect(await store.index(), {completeFlac: 200, other: 50});
    });

    test('写入 / 完成事件定向更新 catalog（不扫目录），失败清 writing', () async {
      var now = DateTime.fromMillisecondsSinceEpoch(1000);
      final catalog = CacheCatalog(
        persistence: InMemoryCacheCatalogPersistence(),
        clock: () => now,
      );
      final store = AudioCacheStore(
        storage: storage,
        catalog: catalog,
        clock: () => now,
      );
      final name = AudioCacheStore.key(
        sourceKey: 'kw',
        songId: '7',
        quality: '320k',
      );
      final path = '${audioDir()}/$name';
      final partPath = '$path$audioCachePartSuffix';
      await writeFile(name, 321);
      await writeFile('$name$audioCachePartSuffix', 10);

      await store.recordWritingPath(
        partPath,
        sourceKey: 'kw',
        songId: '7',
        quality: '320k',
      );
      expect(
        await store.writingUsageForTrack(sourceKey: 'kw', songId: '7'),
        const CacheUsage(bytes: 10, count: 1),
        reason: '写入中条目按实际半成品文件大小实时统计',
      );

      await store.recordReadyPath(
        path,
        sourceKey: 'kw',
        songId: '7',
        quality: '320k',
      );
      final scans = storage.listFilesCalls;
      expect(await store.index(), {name: 321});
      expect(
        await store.writingUsageForTrack(sourceKey: 'kw', songId: '7'),
        CacheUsage.zero,
        reason: '落位后同路径 .part writing 条目应被清掉',
      );
      expect(storage.listFilesCalls, scans, reason: '完成事件按文件 stat 取大小');

      now = now.add(const Duration(minutes: 10));
      await store.touch(path);
      final entry = (await catalog.entries(
        partition: CacheCatalogPartitions.audio,
      )).singleWhere((row) => row.fileName == name);
      expect(entry.lastAccessAt, now.millisecondsSinceEpoch);
      expect(entry.sourceKey, 'kw');
      expect(entry.songId, '7');
      expect(entry.quality, '320k');

      // 失败 / 取消只清 writing。
      await store.recordWritingPath(
        partPath,
        sourceKey: 'kw',
        songId: '7',
        quality: '320k',
      );
      await store.clearWritingPath(path);
      expect(
        await store.writingUsageForTrack(sourceKey: 'kw', songId: '7'),
        CacheUsage.zero,
      );
      expect(await store.index(), {name: 321});

      // 清理操作后目录同步收敛。
      await store.clearForTrack(sourceKey: 'kw', songId: '7');
      expect(await store.index(), isEmpty);
    });
  });

  group('CacheService 缓存目录接线', () {
    test('reconcile / 完成事件 / 清理驱动 catalog 与 revision', () async {
      final tempRoot = await Directory.systemTemp.createTemp(
        'cache_service_catalog_test_',
      );
      addTearDown(() async {
        if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
      });
      final storage = _CountingStorage(
        audioDirOverride: '${tempRoot.path}/audio_cache',
        artworkDirOverride: '${tempRoot.path}/artwork_cache',
      );
      final catalog = CacheCatalog(
        persistence: InMemoryCacheCatalogPersistence(),
      );
      final service = CacheService(
        storage: storage,
        catalog: catalog,
        audioProtectAge: Duration.zero,
      );
      final name = AudioCacheStore.key(
        sourceKey: 'kw',
        songId: '1',
        quality: '320k',
      );
      final file = File('${tempRoot.path}/audio_cache/$name');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(List<int>.filled(64, 0));

      var revision = service.revision.value;
      expect(await service.reconcileAudioCacheCatalog(), isTrue);
      await Future<void>.delayed(Duration.zero);
      expect(service.revision.value, greaterThan(revision));
      revision = service.revision.value;

      expect(await service.audioCacheIndex(), {name: 64});
      expect(
        await service.audioUsageForTrack(sourceKey: 'kw', songId: '1'),
        const CacheUsage(bytes: 64, count: 1),
      );

      final scans = storage.listFilesCalls;
      expect(await service.audioCacheIndex(), {name: 64});
      expect(storage.listFilesCalls, scans);

      await service.markAudioCacheWriting(
        partialPath: '$name$audioCachePartSuffix',
        sourceKey: 'kw',
        songId: '1',
        quality: '320k',
      );
      expect(
        (await service.audioWritingUsageForTrack(
          sourceKey: 'kw',
          songId: '1',
        )).count,
        1,
      );
      await service.markAudioCacheCompleted(
        filePath: '${tempRoot.path}/audio_cache/$name',
        sourceKey: 'kw',
        songId: '1',
        quality: '320k',
      );
      expect(
        (await service.audioWritingUsageForTrack(
          sourceKey: 'kw',
          songId: '1',
        )).count,
        0,
      );
      await Future<void>.delayed(Duration.zero);
      expect(service.revision.value, greaterThan(revision));

      final cleared = await service.clear(CachePartition.audio);
      expect(cleared.deleted.count, 1);
      expect(await service.audioCacheIndex(), isEmpty);
    });
  });
}

class _CountingStorage extends IoCacheStorage {
  _CountingStorage({
    required super.audioDirOverride,
    required super.artworkDirOverride,
  });

  int listFilesCalls = 0;

  @override
  Future<Map<String, int>> listFiles(String dirPath) {
    listFilesCalls++;
    return super.listFiles(dirPath);
  }
}

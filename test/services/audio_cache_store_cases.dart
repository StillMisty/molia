import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:molia/data/mapping/track_mapper.dart';
import 'package:molia/domain/models/track.dart';
import 'package:molia/services/audio_cache_store.dart';
import 'package:molia/services/cache_lease_registry.dart';
import 'package:molia/services/cache_storage_io.dart';
import 'package:path/path.dart' as p;

import '../support/memory_cache_storage.dart';

import 'package:molia/services/cache_types.dart';
import 'package:molia/sources/source_track.dart';

/// 音频缓存目录约定：命名 / 完整性 / 索引 / 命中 / 清扫。
///
/// 只经 [AudioCacheStore] 的接口断言；文件系统用临时目录的真实 IO 实现
/// （无文件系统场景用空实现），命中探测注入真实的存在性判断。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempRoot;
  late IoCacheStorage storage;
  late AudioCacheStore store;

  setUp(() async {
    tempRoot = await Directory.systemTemp.createTemp('audio_cache_store_test_');
    storage = IoCacheStorage(
      audioDirOverride: '${tempRoot.path}/audio_cache',
      artworkDirOverride: '${tempRoot.path}/artwork_cache',
    );
    store = AudioCacheStore(storage: storage);
  });

  tearDown(() async {
    if (await tempRoot.exists()) {
      await tempRoot.delete(recursive: true);
    }
  });

  /// 现算而不是缓存：临时目录每个用例重建。
  String audioDir() => '${tempRoot.path}/audio_cache';

  Future<File> writeFile(
    String name,
    int sizeBytes, {
    Duration age = const Duration(days: 1),
  }) async {
    final file = File('${audioDir()}/$name');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(List<int>.filled(sizeBytes, 0));
    await file.setLastModified(DateTime.now().subtract(age));
    return file;
  }

  Future<bool> fileExists(String path) => File(path).exists();

  Future<List<String>> namesIn(String dir) async {
    final names = Directory(dir)
        .listSync()
        .whereType<File>()
        .map((file) => file.uri.pathSegments.last)
        .toList();
    names.sort();
    return names;
  }

  Track track({
    String sourceKey = 'kw',
    String id = 'a',
    List<AudioQuality> qualities = const [],
  }) => Track(
    id: TrackId(sourceKey, id),
    title: 'Title $id',
    origin: TrackOrigin.lx,
    qualities: qualities,
    payload: const {},
  );

  group('命名', () {
    test('key 用稳定 SHA-256 分组前缀 + 质量后缀；空质量回退 auto', () {
      const wyPrefix =
          'ac_2dd3bc51c986fb674ca649265c0d752c13b40f6ce1de0880f03e327877bcff71_';
      expect(
        AudioCacheStore.key(sourceKey: 'wy', songId: '123'),
        '${wyPrefix}auto',
      );
      expect(
        AudioCacheStore.key(sourceKey: 'wy', songId: '123', quality: '320k'),
        '${wyPrefix}320k',
      );
      expect(
        AudioCacheStore.key(sourceKey: 'wy', songId: '123', quality: '  '),
        '${wyPrefix}auto',
      );
      // 同一身份跨调用稳定，不依赖运行时 String.hashCode。
      expect(
        AudioCacheStore.key(sourceKey: 'wy', songId: '123', quality: '320k'),
        AudioCacheStore.key(sourceKey: 'wy', songId: '123', quality: '320k'),
      );
    });

    test('长 ID / 特殊字符 / 不同身份不碰撞，文件名安全且不截断匹配', () {
      final longA = 'x' * 500;
      final longB = '${'x' * 499}y';
      final keyLongA = AudioCacheStore.key(sourceKey: 'kw', songId: longA);
      final keyLongB = AudioCacheStore.key(sourceKey: 'kw', songId: longB);
      expect(keyLongA, isNot(keyLongB));
      expect(
        AudioCacheStore.keyPrefix(sourceKey: 'kw', songId: longA),
        isNot(AudioCacheStore.keyPrefix(sourceKey: 'kw', songId: longB)),
      );
      expect(keyLongA.length, lessThan(255));
      expect(keyLongA, startsWith('ac_'));
      expect(keyLongA.contains(':'), isFalse);
      expect(keyLongA.contains('/'), isFalse);

      final special = AudioCacheStore.key(sourceKey: 'lx', songId: 'lx:abc/1');
      expect(
        special,
        startsWith(
          AudioCacheStore.keyPrefix(sourceKey: 'lx', songId: 'lx:abc/1'),
        ),
      );
      expect(special.contains(':'), isFalse);
      expect(special.contains('/'), isFalse);
      // 替换前后不同的原串不会映射到同一文件名。
      expect(
        AudioCacheStore.key(sourceKey: 's', songId: 'a:b'),
        isNot(AudioCacheStore.key(sourceKey: 's', songId: 'a_b')),
      );
      // 拼接歧义（sourceKey/songId 边界不同）也使用不同摘要。
      expect(
        AudioCacheStore.keyPrefix(sourceKey: 'a_b', songId: 'c'),
        isNot(AudioCacheStore.keyPrefix(sourceKey: 'a', songId: 'b_c')),
      );
      // 特殊质量同样用安全文件名且互不碰撞。
      final weirdQuality = AudioCacheStore.key(
        sourceKey: 's',
        songId: 'a',
        quality: '320:k/1',
      );
      expect(weirdQuality.contains(':'), isFalse);
      expect(weirdQuality.contains('/'), isFalse);
      expect(
        weirdQuality,
        isNot(
          AudioCacheStore.key(sourceKey: 's', songId: 'a', quality: '320_k_1'),
        ),
      );
    });

    test('keyPrefix 与 key 同源：文件名以前缀开头（含特殊字符路径）', () {
      for (final songId in ['123', 'lx:abc/1']) {
        final prefix = AudioCacheStore.keyPrefix(
          sourceKey: 'lx',
          songId: songId,
        );
        for (final quality in ['auto', '320k', 'flac24bit']) {
          expect(
            AudioCacheStore.key(
              sourceKey: 'lx',
              songId: songId,
              quality: quality,
            ),
            startsWith(prefix),
          );
        }
      }
    });

    test('keyForSource 与 keyForTrack 同名：复合曲目 id 不写进文件名', () {
      // 播放侧只有 SourceTrack，页面侧只有领域 Track；两边必须落在同一文件名上。
      final sourceTrack = SourceTrack(
        sourceKey: 'kw',
        origin: 'builtin',
        title: 'Song',
        artist: 'Singer',
        album: 'Album',
        qualities: const [SourceQuality(type: '320k')],
        raw: const {'songmid': 'a'},
      );
      final domain = trackFromSourceTrack(sourceTrack);

      final written = AudioCacheStore.keyForSource(
        sourceTrack,
        quality: '320k',
      );
      expect(AudioCacheStore.keyForTrack(domain, quality: '320k'), written);
      // 旧命名（把 `SourceTrack.id` 当 songId）会写出带冒号的文件名。
      expect(written.contains(':'), isFalse);
      expect(
        AudioCacheStore.keyPrefixForTrack(domain),
        AudioCacheStore.keyPrefix(sourceKey: 'kw', songId: 'a'),
      );
    });

    test('isCompleteFileName 排除 .part / .predl / .mime（大小写不敏感）', () {
      final name = AudioCacheStore.key(
        sourceKey: 'kw',
        songId: '1',
        quality: '320k',
      );
      expect(AudioCacheStore.isCompleteFileName(name), isTrue);
      expect(AudioCacheStore.isCompleteFileName('$name.mp3'), isTrue);
      for (final suffix in [
        audioCachePartSuffix,
        audioCachePredownloadSuffix,
        audioCacheMimeSuffix,
      ]) {
        expect(AudioCacheStore.isCompleteFileName('$name$suffix'), isFalse);
        expect(
          AudioCacheStore.isCompleteFileName('$name${suffix.toUpperCase()}'),
          isFalse,
        );
      }
    });
  });

  group('索引与占用', () {
    test('files 保留原始列举；index 只含完整文件', () async {
      final complete = AudioCacheStore.key(
        sourceKey: 'kw',
        songId: '9',
        quality: '320k',
      );
      await writeFile(complete, 400);
      await writeFile('$complete$audioCachePartSuffix', 900);
      await writeFile('$complete$audioCacheMimeSuffix', 7);
      final flac = AudioCacheStore.key(
        sourceKey: 'kw',
        songId: '9',
        quality: 'flac',
      );
      await writeFile('$flac$audioCachePredownloadSuffix', 500);

      expect(await store.files(), {
        complete: 400,
        '$complete$audioCachePartSuffix': 900,
        '$complete$audioCacheMimeSuffix': 7,
        '$flac$audioCachePredownloadSuffix': 500,
      });
      expect(await store.index(), {complete: 400});
    });

    test('usageForTrack 只算完整文件；writingUsageForTrack 只算半成品 / 边车', () async {
      final complete = AudioCacheStore.key(
        sourceKey: 'kw',
        songId: '9',
        quality: '320k',
      );
      await writeFile(complete, 400);
      await writeFile('$complete$audioCachePartSuffix', 900);
      await writeFile('$complete$audioCacheMimeSuffix', 7);
      final flac = AudioCacheStore.key(
        sourceKey: 'kw',
        songId: '9',
        quality: 'flac',
      );
      await writeFile('$flac$audioCachePredownloadSuffix', 500);

      expect(
        await store.usageForTrack(sourceKey: 'kw', songId: '9'),
        const CacheUsage(bytes: 400, count: 1),
      );
      expect(
        await store.writingUsageForTrack(sourceKey: 'kw', songId: '9'),
        const CacheUsage(bytes: 1407, count: 3),
      );
      expect(
        await store.usageForTrack(sourceKey: 'kw', songId: 'other'),
        CacheUsage.zero,
      );
    });

    test('目录不可用（无文件系统）：空表与 zero', () async {
      final noFs = AudioCacheStore(storage: MemoryCacheStorage());
      expect(await noFs.directoryPath(), isNull);
      expect(await noFs.files(), isEmpty);
      expect(await noFs.index(), isEmpty);
      expect(
        await noFs.usageForTrack(sourceKey: 'kw', songId: 'a'),
        CacheUsage.zero,
      );
      expect(await noFs.cleanupPartials(), 0);
      expect(
        await noFs.clearForTrack(sourceKey: 'kw', songId: 'a'),
        const CacheDeleteResult(),
      );
    });
  });

  group('命中', () {
    test('完整文件命中；同名 .part 说明还没落成，不算命中', () async {
      final t = track(qualities: const [AudioQuality(type: '320k')]);
      final name = AudioCacheStore.keyForTrack(t, quality: '320k');

      expect(
        await store.hitPathForTrack(t, quality: '320k', fileExists: fileExists),
        isNull,
      );

      await writeFile(name, 400);
      expect(
        await store.hitPathForTrack(t, quality: '320k', fileExists: fileExists),
        '${audioDir()}/$name',
      );

      // 另一个音质没有文件：不串音质命中。
      expect(
        await store.hitPathForTrack(t, quality: 'flac', fileExists: fileExists),
        isNull,
      );

      await writeFile('$name$audioCachePartSuffix', 900);
      expect(
        await store.hitPathForTrack(t, quality: '320k', fileExists: fileExists),
        isNull,
      );
    });

    test('.mime 边车只是元数据，不阻止命中', () async {
      final t = track(qualities: const [AudioQuality(type: '320k')]);
      final name = AudioCacheStore.keyForTrack(t, quality: '320k');
      await writeFile(name, 400);
      await writeFile('$name$audioCacheMimeSuffix', 7);

      expect(
        await store.hitPathForTrack(t, quality: '320k', fileExists: fileExists),
        '${audioDir()}/$name',
      );
    });

    test('存在性走注入的文件系统视图（缓存栈之外的存储也能判命中）', () async {
      final t = track(qualities: const [AudioQuality(type: '320k')]);
      final name = AudioCacheStore.keyForTrack(t, quality: '320k');
      final probed = <String>[];
      Future<bool> probe(String path) async {
        probed.add(path);
        return path == '${audioDir()}/$name';
      }

      expect(
        await store.hitPathForTrack(t, quality: '320k', fileExists: probe),
        '${audioDir()}/$name',
      );
      expect(probed, [
        '${audioDir()}/$name',
        '${audioDir()}/$name$audioCachePartSuffix',
      ]);
    });

    test('目录不可用（无文件系统）：一律不命中', () async {
      final noFs = AudioCacheStore(storage: MemoryCacheStorage());
      final t = track(qualities: const [AudioQuality(type: '320k')]);
      expect(
        await noFs.hitPathForTrack(t, quality: '320k', fileExists: fileExists),
        isNull,
      );
    });
  });

  group('按曲目的已缓存音质', () {
    test('按曲目音质顺序去重，只认有内容的完整文件', () {
      final t = track(
        qualities: const [
          AudioQuality(type: '320k'),
          AudioQuality(type: '320k'),
          AudioQuality(type: ''),
          AudioQuality(type: 'flac'),
          AudioQuality(type: '128k'),
        ],
      );
      final index = {
        AudioCacheStore.keyForTrack(t, quality: '320k'): 400,
        // 空文件不算命中。
        AudioCacheStore.keyForTrack(t, quality: 'flac'): 0,
      };

      expect(AudioCacheStore.cachedQualitiesForTrack(t, index), ['320k']);
    });

    test('原始列举（含 .part）不算命中：未落成的文件不可离线播', () {
      final t = track(qualities: const [AudioQuality(type: '320k')]);
      final name = AudioCacheStore.keyForTrack(t, quality: '320k');

      expect(
        AudioCacheStore.cachedQualitiesForTrack(t, {
          name: 400,
          '$name$audioCachePartSuffix': 900,
        }),
        isEmpty,
      );
    });
  });

  group('清扫与单曲清理', () {
    test('cleanupPartials 删 .part / .predl，保留完整文件与 .mime 边车', () async {
      final complete = AudioCacheStore.key(
        sourceKey: 'kw',
        songId: '9',
        quality: '320k',
      );
      await writeFile(complete, 400);
      await writeFile('$complete$audioCachePartSuffix', 900);
      await writeFile('$complete$audioCacheMimeSuffix', 7);
      final flac = AudioCacheStore.key(
        sourceKey: 'kw',
        songId: '9',
        quality: 'flac',
      );
      await writeFile('$flac$audioCachePredownloadSuffix', 500);

      expect(await store.cleanupPartials(), 2);
      expect(
        await namesIn(audioDir()),
        [complete, '$complete$audioCacheMimeSuffix']..sort(),
      );
    });

    test('clearForTrack 清同曲目所有音质变体，不误伤其它曲目', () async {
      final t = track();
      final key320 = AudioCacheStore.keyForTrack(t, quality: '320k');
      final keyFlac = AudioCacheStore.keyForTrack(t, quality: 'flac');
      final other = AudioCacheStore.key(sourceKey: 'kw', songId: 'b');
      await writeFile(key320, 100);
      await writeFile(keyFlac, 200);
      await writeFile(other, 400);

      final result = await store.clearForTrack(sourceKey: 'kw', songId: 'a');
      expect(result.deleted, const CacheUsage(bytes: 300, count: 2));
      expect(result.skipped, 0);
      expect(await namesIn(audioDir()), [other]);
    });

    test('protectAge 内修改的文件（正在写入）跳过并计数', () async {
      final writing = AudioCacheStore.key(
        sourceKey: 'kg',
        songId: '7',
        quality: '320k',
      );
      final idle = AudioCacheStore.key(
        sourceKey: 'kg',
        songId: '7',
        quality: '128k',
      );
      await writeFile(writing, 100, age: Duration.zero);
      await writeFile(idle, 200);

      final result = await store.clearForTrack(
        sourceKey: 'kg',
        songId: '7',
        protectAge: const Duration(hours: 1),
      );
      expect(result.deleted, const CacheUsage(bytes: 200, count: 1));
      expect(result.skipped, 1);
      expect(await namesIn(audioDir()), [writing]);
    });

    test('clearForTrack 跳过租约保护文件，释放后可清理且不误伤其他曲目', () async {
      final a = track(id: 'a');
      final b = track(id: 'b');
      final keyA320 = AudioCacheStore.keyForTrack(a, quality: '320k');
      final keyAFlac = AudioCacheStore.keyForTrack(a, quality: 'flac');
      final keyB = AudioCacheStore.keyForTrack(b, quality: '320k');
      await writeFile(keyA320, 100);
      await writeFile(keyAFlac, 200);
      await writeFile(keyB, 300);

      final lease = store.leases.acquire('${audioDir()}/$keyA320');
      final blocked = await store.clearForTrack(sourceKey: 'kw', songId: 'a');
      expect(blocked.deleted, const CacheUsage(bytes: 200, count: 1));
      expect(blocked.skipped, 1);
      expect(blocked.protectedSkipped, 1);
      expect(await namesIn(audioDir()), [keyA320, keyB]..sort());

      lease.release();
      final cleared = await store.clearForTrack(sourceKey: 'kw', songId: 'a');
      expect(cleared.deleted, const CacheUsage(bytes: 100, count: 1));
      expect(cleared.skipped, 0);
      expect(await namesIn(audioDir()), [keyB]);
    });

    test('长 ID / 相似前缀曲目按曲目清理互不误删', () async {
      final longA = 'x' * 300;
      final longB = '${'x' * 299}y';
      final keyA = AudioCacheStore.key(sourceKey: 'kw', songId: longA);
      final keyB = AudioCacheStore.key(sourceKey: 'kw', songId: longB);
      await writeFile(keyA, 100);
      await writeFile(keyB, 200);

      final result = await store.clearForTrack(sourceKey: 'kw', songId: longA);
      expect(result.deleted, const CacheUsage(bytes: 100, count: 1));
      expect(result.skipped, 0);
      expect(await namesIn(audioDir()), [keyB]);
      expect(
        await store.usageForTrack(sourceKey: 'kw', songId: longB),
        const CacheUsage(bytes: 200, count: 1),
      );
    });

    test('cleanupPartials 跳过租约保护的活动半成品，保留残留清扫能力', () async {
      final active = AudioCacheStore.key(sourceKey: 'kw', songId: 'active');
      final stalePart = AudioCacheStore.key(
        sourceKey: 'kw',
        songId: 'stale',
        quality: '320k',
      );
      final stalePredl = AudioCacheStore.key(
        sourceKey: 'kw',
        songId: 'stale',
        quality: 'flac',
      );
      await writeFile(
        '$active$audioCachePartSuffix',
        900,
        age: const Duration(days: 1),
      );
      await writeFile(
        '$stalePart$audioCachePartSuffix',
        500,
        age: const Duration(days: 2),
      );
      await writeFile(
        '$stalePredl$audioCachePredownloadSuffix',
        400,
        age: const Duration(days: 2),
      );

      final lease = store.leases.acquire('${audioDir()}/$active');
      final result = await store.cleanupPartialsResult();
      expect(result.deleted, const CacheUsage(bytes: 900, count: 2));
      expect(result.skipped, 1);
      expect(result.protectedSkipped, 1);
      expect(await namesIn(audioDir()), ['$active$audioCachePartSuffix']);

      lease.release();
      expect(await store.cleanupPartials(), 1);
      expect(await namesIn(audioDir()), isEmpty);
    });

    test('leaseHitPathForTrack 先登记租约再探测：未命中释放，命中期间清理跳过', () async {
      final t = track(qualities: const [AudioQuality(type: '320k')]);
      final name = AudioCacheStore.keyForTrack(t, quality: '320k');
      final path = '${audioDir()}/$name';
      final leaseDuringProbe = <bool>[];
      Future<bool> probe(String candidate) async {
        leaseDuringProbe.add(store.leases.isProtected(path));
        return File(candidate).exists();
      }

      final missingTrack = track(
        id: 'missing',
        qualities: const [AudioQuality(type: '320k')],
      );
      expect(
        await store.leaseHitPathForTrack(
          missingTrack,
          quality: '320k',
          fileExists: probe,
        ),
        isNull,
      );
      expect(store.leases.activeLeaseCount, 0, reason: '未命中不持有租约');

      await writeFile(name, 400);
      leaseDuringProbe.clear();
      final hit = await store.leaseHitPathForTrack(
        t,
        quality: '320k',
        fileExists: probe,
      );
      expect(hit, isNotNull);
      expect(hit!.path, path);
      expect(leaseDuringProbe, everyElement(isTrue), reason: '探测前已持租约');
      expect(store.leases.isProtected(path), isTrue);
      expect(store.leases.isProtected('$path$audioCachePartSuffix'), isTrue);
      expect(store.leases.isProtected('$path$audioCacheMimeSuffix'), isTrue);

      final blocked = await store.clearForTrack(sourceKey: 'kw', songId: 'a');
      expect(blocked.deleted.count, 0);
      expect(blocked.skipped, 1);
      expect(blocked.protectedSkipped, 1);
      expect(File(path).existsSync(), isTrue);

      hit.lease.release();
      expect(store.leases.activeLeaseCount, 0);

      // 有同名 .part：不算命中，租约也必须释放。
      await writeFile('$name$audioCachePartSuffix', 100);
      expect(
        await store.leaseHitPathForTrack(
          t,
          quality: '320k',
          fileExists: fileExists,
        ),
        isNull,
      );
      expect(store.leases.activeLeaseCount, 0);
    });

    test('受保护路径归一化：边车后缀与绝对路径差异统一 O(1) 匹配', () {
      final dir = '${tempRoot.path}/audio_cache';
      final base = p.join(dir, 'ac_123');
      final protected = normalizeProtectedCachePaths([
        '$dir//nested/../ac_123.part',
        '$dir/ac_456.mime',
      ]);
      expect(protected, {base, p.join(dir, 'ac_456')});
      expect(isCachePathProtectedBy(base, protected), isTrue);
      expect(
        isCachePathProtectedBy(
          '$dir/./ac_123$audioCachePredownloadSuffix',
          protected,
        ),
        isTrue,
      );
      expect(
        isCachePathProtectedBy('$dir//ac_123$audioCacheMimeSuffix', protected),
        isTrue,
      );
      expect(isCachePathProtectedBy('$dir/ac_456', protected), isTrue);
      expect(isCachePathProtectedBy('$dir/ac_456.predl', protected), isTrue);
      expect(isCachePathProtectedBy('$dir/ac_999', protected), isFalse);

      final registry = CacheLeaseRegistry();
      final lease = registry.acquire('$dir//./ac_123.part');
      expect(registry.isProtected(base), isTrue);
      expect(registry.isProtected('$dir/ac_123$audioCacheMimeSuffix'), isTrue);
      expect(registry.snapshotProtectedPaths(), {base});
      lease.release();
      expect(registry.isProtected(base), isFalse);
    });

    test('写入提交后命中：租约覆盖目标与半成品，释放后完整文件可命中', () async {
      final t = track(qualities: const [AudioQuality(type: '320k')]);
      final name = AudioCacheStore.keyForTrack(t, quality: '320k');
      final target = '${audioDir()}/$name';
      final part = '$target$audioCachePartSuffix';
      final lease = store.leases.acquire(target);

      await writeFile('$name$audioCachePartSuffix', 400, age: Duration.zero);
      expect(store.leases.isProtected(part), isTrue);
      expect(store.leases.isProtected('$target$audioCacheMimeSuffix'), isTrue);
      final blockedCleanup = await store.cleanupPartialsResult();
      expect(blockedCleanup.skipped, 1);
      expect(File(part).existsSync(), isTrue);

      // 写者原子改名落成后释放租约：完整文件可命中。
      await File(part).rename(target);
      lease.release();
      expect(
        await store.hitPathForTrack(t, quality: '320k', fileExists: fileExists),
        target,
      );
      expect(store.leases.isProtected(target), isFalse);
    });
  });

  group('访问刷新（touch）', () {
    test('同一路径在节流窗口内只刷新一次，窗口后可再次刷新', () async {
      var now = DateTime.now();
      final timed = AudioCacheStore(storage: storage, clock: () => now);
      final name = AudioCacheStore.key(sourceKey: 'kw', songId: 'touch');
      final file = await writeFile(name, 100, age: const Duration(days: 2));
      final old = file.lastModifiedSync();

      await timed.touch('${audioDir()}/$name');
      final firstTouch = file.lastModifiedSync();
      expect(firstTouch.isAfter(old), isTrue);

      await file.setLastModified(old);
      now = now.add(const Duration(minutes: 1));
      await timed.touch('${audioDir()}/$name');
      expect(file.lastModifiedSync(), old, reason: '节流窗口内的重复命中不应重复写 mtime');

      now = now.add(const Duration(minutes: 5));
      await timed.touch('${audioDir()}/$name');
      expect(file.lastModifiedSync().isAfter(old), isTrue);
    });

    test('文件不存在 / 存储失败不抛出（不阻塞播放与下载）', () async {
      await store.touch('${audioDir()}/missing');
      final noFs = AudioCacheStore(storage: MemoryCacheStorage());
      await noFs.touch('/missing');
    });
  });
}

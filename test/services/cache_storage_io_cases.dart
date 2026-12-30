import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:molia/services/cache_lease_registry.dart';
import 'package:molia/services/cache_storage_io.dart';
import 'package:molia/services/cache_types.dart';

/// [IoCacheStorage] 的真实文件系统行为：目录扫描（usage / listFiles）。
///
/// 扫描在短命 isolate 中执行，因此这里用真实临时目录断言「跨 isolate 回传的
/// 字节 / 文件数 / 文件名表」与原主 isolate 实现一致，并覆盖目录缺失 / 不可读
/// 的降级路径。
void main() {
  late Directory tempRoot;
  late IoCacheStorage storage;

  setUp(() async {
    tempRoot = await Directory.systemTemp.createTemp('cache_storage_io_test_');
    storage = IoCacheStorage(
      audioDirOverride: '${tempRoot.path}/audio_cache',
      artworkDirOverride: '${tempRoot.path}/artwork_cache',
    );
  });

  tearDown(() async {
    if (await tempRoot.exists()) {
      await tempRoot.delete(recursive: true);
    }
  });

  Future<File> writeFile(
    String relativePath,
    int sizeBytes, {
    Duration age = Duration.zero,
  }) async {
    final file = File('${tempRoot.path}/$relativePath');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(List<int>.filled(sizeBytes, 0));
    if (age > Duration.zero) {
      await file.setLastModified(DateTime.now().subtract(age));
    }
    return file;
  }

  group('usage', () {
    test('递归统计多文件与嵌套目录的字节 / 文件数', () async {
      final dir = '${tempRoot.path}/audio_cache';
      await writeFile('audio_cache/a', 100);
      await writeFile('audio_cache/b.part', 250);
      await writeFile('audio_cache/nested/c', 7);
      await writeFile('audio_cache/nested/deeper/d', 0);

      expect(await storage.usage(dir), const CacheUsage(bytes: 357, count: 4));
    });

    test('目录不存在 / 路径不是目录：zero', () async {
      expect(await storage.usage('${tempRoot.path}/missing'), CacheUsage.zero);

      final file = await writeFile('plain_file', 10);
      expect(await storage.usage(file.path), CacheUsage.zero);
    });

    test('目录不可读：zero（root 无视权限位时跳过）', () async {
      if (Platform.isWindows) return; // Windows 权限模型不同。

      final dir = Directory('${tempRoot.path}/locked')
        ..createSync(recursive: true);
      await writeFile('locked/a', 100);
      final chmod = await Process.run('chmod', ['000', dir.path]);
      addTearDown(() => Process.run('chmod', ['700', dir.path]));
      if (chmod.exitCode != 0) return;

      // root 无视权限位：确认目录确实枚举失败，再断言降级结果。
      try {
        dir.listSync();
        return;
      } catch (_) {
        // 预期不可读。
      }

      expect(await storage.usage(dir.path), CacheUsage.zero);
      expect(await storage.listFiles(dir.path), isEmpty);
    });
  });

  group('listFiles', () {
    test('递归列举嵌套文件：文件名 → 字节数', () async {
      final dir = '${tempRoot.path}/artwork_cache';
      await writeFile('artwork_cache/a.jpg', 100);
      await writeFile('artwork_cache/b.jpg', 250);
      await writeFile('artwork_cache/ab/c.jpg', 7);
      await writeFile('artwork_cache/ab/cd/d.jpg', 0);

      expect(await storage.listFiles(dir), {
        'a.jpg': 100,
        'b.jpg': 250,
        'c.jpg': 7,
        'd.jpg': 0,
      });
    });

    test('目录不存在 / 路径不是目录：空表', () async {
      expect(await storage.listFiles('${tempRoot.path}/missing'), isEmpty);

      final file = await writeFile('plain_file', 10);
      expect(await storage.listFiles(file.path), isEmpty);
    });
  });

  group('enforceAudioLimit', () {
    test('超过上限按 mtime 从旧到新删除，protectAge 内的文件跳过', () async {
      final dir = '${tempRoot.path}/audio_cache';
      final oldest = await writeFile(
        'audio_cache/oldest',
        100,
        age: const Duration(hours: 2),
      );
      final middle = await writeFile(
        'audio_cache/middle',
        100,
        age: const Duration(minutes: 10),
      );
      final fresh = await writeFile('audio_cache/fresh', 100);

      // 300 字节 > 200：只删最旧的 100 字节即可回到上限；fresh 在
      // protectAge 内（正在写入），即使更旧也不能删。
      final result = await storage.enforceAudioLimit(
        dir,
        maxBytes: 200,
        protectAge: const Duration(minutes: 5),
      );

      expect(result.deleted, const CacheUsage(bytes: 100, count: 1));
      expect(result.skipped, 0);
      expect(await oldest.exists(), isFalse);
      expect(await middle.exists(), isTrue);
      expect(await fresh.exists(), isTrue);
    });

    test('未超上限 / 目录不存在 / maxBytes=0：不删除', () async {
      final dir = '${tempRoot.path}/audio_cache';
      final file = await writeFile('audio_cache/a', 100);

      expect(
        await storage.enforceAudioLimit(
          dir,
          maxBytes: 1000,
          protectAge: Duration.zero,
        ),
        const CacheDeleteResult(),
      );
      expect(
        await storage.enforceAudioLimit(
          dir,
          maxBytes: 0,
          protectAge: Duration.zero,
        ),
        const CacheDeleteResult(),
      );
      expect(
        await storage.enforceAudioLimit(
          '${tempRoot.path}/missing',
          maxBytes: 1,
          protectAge: Duration.zero,
        ),
        const CacheDeleteResult(),
      );
      expect(await file.exists(), isTrue);
    });

    test('租约保护的活动文件跳过淘汰；释放后清理；过期残留半成品仍可淘汰', () async {
      final dir = '${tempRoot.path}/audio_cache';
      final protectedTarget = await writeFile(
        'audio_cache/active',
        150,
        age: const Duration(hours: 3),
      );
      await writeFile(
        'audio_cache/active.part',
        50,
        age: const Duration(hours: 3),
      );
      final stalePart = await writeFile(
        'audio_cache/old.part',
        150,
        age: const Duration(hours: 2),
      );
      final idle = await writeFile(
        'audio_cache/idle',
        150,
        age: const Duration(hours: 1),
      );

      final leases = CacheLeaseRegistry();
      final lease = leases.acquire(protectedTarget.path);
      final result = await storage.enforceAudioLimit(
        dir,
        maxBytes: 300,
        protectAge: const Duration(minutes: 5),
        protection: leases,
      );
      expect(result.deleted.count, 2, reason: '删除过期半成品与未受保护的旧文件');
      expect(result.skipped, 2, reason: '目标与 .part 都受租约保护');
      expect(result.protectedSkipped, 2);
      expect(await protectedTarget.exists(), isTrue);
      expect(await File('${protectedTarget.path}.part').exists(), isTrue);
      expect(await stalePart.exists(), isFalse);
      expect(await idle.exists(), isFalse);

      lease.release();
      final afterRelease = await storage.enforceAudioLimit(
        dir,
        maxBytes: 100,
        protectAge: const Duration(minutes: 5),
        protection: leases,
      );
      expect(afterRelease.protectedSkipped, 0);
      expect(await protectedTarget.exists(), isFalse);
    });
  });

  group('路径保护（租约）', () {
    test('clear 跳过受保护条目及其半成品，返回删除与跳过明细', () async {
      final dir = '${tempRoot.path}/audio_cache';
      final complete = await writeFile('audio_cache/a', 100);
      final part = await writeFile('audio_cache/a.part', 50);
      final plain = await writeFile('audio_cache/b', 20);
      final leases = CacheLeaseRegistry();
      final lease = leases.acquire(complete.path);

      final blocked = await storage.clear(dir, protection: leases);
      expect(blocked.deleted, const CacheUsage(bytes: 20, count: 1));
      expect(blocked.skipped, 2);
      expect(blocked.protectedSkipped, 2);
      expect(await complete.exists(), isTrue);
      expect(await part.exists(), isTrue);
      expect(await plain.exists(), isFalse);

      lease.release();
      final cleared = await storage.clear(dir, protection: leases);
      expect(cleared.deleted, const CacheUsage(bytes: 150, count: 2));
      expect(cleared.skipped, 0);
      expect(await complete.exists(), isFalse);
      expect(await part.exists(), isFalse);
    });

    test('deleteWhere 跳过受保护半成品，仍清扫其它残留', () async {
      final dir = '${tempRoot.path}/audio_cache';
      final activePart = await writeFile('audio_cache/a.part', 100);
      final stalePart = await writeFile('audio_cache/b.part', 50);
      final complete = await writeFile('audio_cache/c', 20);
      final leases = CacheLeaseRegistry();
      final lease = leases.acquire(activePart.path.replaceFirst('.part', ''));

      final result = await storage.deleteWhere(
        dir,
        test: (name) => name.endsWith(audioCachePartSuffix),
        protection: leases,
      );
      expect(result.deleted, const CacheUsage(bytes: 50, count: 1));
      expect(result.skipped, 1);
      expect(result.protectedSkipped, 1);
      expect(await activePart.exists(), isTrue);
      expect(await stalePart.exists(), isFalse);
      expect(await complete.exists(), isTrue);

      lease.release();
      final cleaned = await storage.deleteWhere(
        dir,
        test: (name) => name.endsWith(audioCachePartSuffix),
        protection: leases,
      );
      expect(cleaned.deleted, const CacheUsage(bytes: 100, count: 1));
      expect(await activePart.exists(), isFalse);
    });

    test('deleteMatching 跳过受保护文件，protectAge 跳过计入 skipped 但不算租约保护', () async {
      final dir = '${tempRoot.path}/audio_cache';
      final leased = await writeFile(
        'audio_cache/ac_a_320k',
        100,
        age: const Duration(days: 2),
      );
      final fresh = await writeFile(
        'audio_cache/ac_a_128k',
        80,
        age: Duration.zero,
      );
      final old = await writeFile(
        'audio_cache/ac_a_auto',
        60,
        age: const Duration(days: 2),
      );
      final leases = CacheLeaseRegistry();
      final lease = leases.acquire(leased.path);

      final result = await storage.deleteMatching(
        dir,
        prefix: 'ac_a_',
        protectAge: const Duration(hours: 1),
        protection: leases,
      );
      expect(result.deleted, const CacheUsage(bytes: 60, count: 1));
      expect(result.skipped, 2);
      expect(result.protectedSkipped, 1);
      expect(await leased.exists(), isTrue);
      expect(await fresh.exists(), isTrue);
      expect(await old.exists(), isFalse);

      lease.release();
      final afterRelease = await storage.deleteMatching(
        dir,
        prefix: 'ac_a_',
        protectAge: Duration.zero,
        protection: leases,
      );
      expect(afterRelease.deleted, const CacheUsage(bytes: 180, count: 2));
      expect(afterRelease.skipped, 0);
      expect(await leased.exists(), isFalse);
      expect(await fresh.exists(), isFalse);
    });

    test('长度读取失败不阻止 clear / deleteWhere 删除，字节按 0 计', () async {
      final dir = '${tempRoot.path}/audio_cache';
      final complete = await writeFile('audio_cache/a', 100);
      final part = await writeFile('audio_cache/b.part', 50);
      final failing = IoCacheStorage(
        audioDirOverride: dir,
        artworkDirOverride: '${tempRoot.path}/artwork_cache',
        fileLengthReader: (file) async {
          throw FileSystemException('长度读取失败', file.path);
        },
      );

      final whereResult = await failing.deleteWhere(
        dir,
        test: (name) => name.endsWith(audioCachePartSuffix),
      );
      expect(whereResult.deleted, const CacheUsage(bytes: 0, count: 1));
      expect(await part.exists(), isFalse);

      final clearResult = await failing.clear(dir);
      expect(clearResult.deleted, const CacheUsage(bytes: 0, count: 1));
      expect(await complete.exists(), isFalse);
    });

    test('构造时注入的默认保护同样生效', () async {
      final dir = '${tempRoot.path}/audio_cache';
      final file = await writeFile('audio_cache/a', 100);
      final leases = CacheLeaseRegistry();
      final guarded = IoCacheStorage(audioDirOverride: dir, protection: leases);
      final lease = leases.acquire(file.path);
      final result = await guarded.clear(dir);
      expect(result.skipped, 1);
      expect(await file.exists(), isTrue);
      lease.release();
      expect((await guarded.clear(dir)).deleted.count, 1);
    });
  });

  group('touch', () {
    test('按显式 modifiedAt 刷新 mtime；文件缺失不抛出', () async {
      final file = await writeFile(
        'audio_cache/a',
        10,
        age: const Duration(days: 2),
      );
      final target = DateTime(2030, 1, 2, 3, 4, 5);
      await storage.touch(file.path, modifiedAt: target);
      expect(
        file.lastModifiedSync().millisecondsSinceEpoch,
        target.millisecondsSinceEpoch,
      );
      await storage.touch('${tempRoot.path}/missing');
    });
  });

  group('totalSpaceBytes', () {
    test('成功结果只查询一次并缓存', () async {
      var calls = 0;
      final storage = IoCacheStorage(
        totalSpaceReader: () async {
          calls++;
          return 512 * 1024 * 1024;
        },
      );

      expect(await storage.totalSpaceBytes(), 512 * 1024 * 1024);
      expect(await storage.totalSpaceBytes(), 512 * 1024 * 1024);
      expect(calls, 1);
    });

    test('失败不缓存：下次仍重试并可采用成功值', () async {
      var calls = 0;
      final storage = IoCacheStorage(
        totalSpaceReader: () async {
          calls++;
          return calls == 1 ? null : 1024;
        },
      );

      expect(await storage.totalSpaceBytes(), isNull);
      expect(await storage.totalSpaceBytes(), 1024);
      expect(calls, 2);
    });

    test('非 Android 默认 reader 返回 null（不碰 JNI / 通道）', () async {
      if (Platform.isAndroid) return; // 模拟器上由集成冒烟覆盖。
      expect(await IoCacheStorage().totalSpaceBytes(), isNull);
    });
  });

  group('sweepArtwork', () {
    test('先删过期（含嵌套目录），再按 mtime 从旧到新删超量', () async {
      final dir = '${tempRoot.path}/artwork_cache';
      final stale = await writeFile(
        'artwork_cache/nested/stale.jpg',
        10,
        age: const Duration(days: 400),
      );
      final oldest = await writeFile(
        'artwork_cache/oldest.jpg',
        10,
        age: const Duration(days: 3),
      );
      final middle = await writeFile(
        'artwork_cache/middle.jpg',
        10,
        age: const Duration(days: 2),
      );
      final newest = await writeFile(
        'artwork_cache/newest.jpg',
        10,
        age: const Duration(hours: 1),
      );

      // staleDays=365 先删 stale；剩余 3 个，maxObjects=2 再删最旧的 oldest。
      final result = await storage.sweepArtwork(
        dir,
        maxObjects: 2,
        staleDays: 365,
      );
      expect(result.deleted, 2);
      // 存活集合供调用方一次对齐索引（相对缓存目录）。
      expect(result.remainingRelativePaths, {'middle.jpg', 'newest.jpg'});
      expect(await stale.exists(), isFalse);
      expect(await oldest.exists(), isFalse);
      expect(await middle.exists(), isTrue);
      expect(await newest.exists(), isTrue);
    });

    test('目录不存在 / 根目录不可读：未完整扫描（remaining 为 null）', () async {
      final missing = await storage.sweepArtwork(
        '${tempRoot.path}/missing',
        maxObjects: 1,
        staleDays: 1,
      );
      expect(missing.deleted, 0);
      expect(
        missing.remainingRelativePaths,
        isNull,
        reason: '没扫到目录不能当成「缓存全空」清索引',
      );

      if (Platform.isWindows) return; // Windows 权限模型不同。
      final dir = Directory('${tempRoot.path}/locked')
        ..createSync(recursive: true);
      await writeFile('locked/a.jpg', 10);
      final chmod = await Process.run('chmod', ['000', dir.path]);
      addTearDown(() => Process.run('chmod', ['700', dir.path]));
      if (chmod.exitCode != 0) return;
      try {
        dir.listSync();
        return; // root 无视权限位。
      } catch (_) {
        // 预期不可读。
      }

      final locked = await storage.sweepArtwork(
        dir.path,
        maxObjects: 1,
        staleDays: 1,
      );
      expect(locked.deleted, 0);
      expect(locked.remainingRelativePaths, isNull);
    });

    test('两个维度都为 0 不删除，仍返回存活集合', () async {
      final old = await writeFile(
        'artwork_cache/old.jpg',
        10,
        age: const Duration(days: 999),
      );
      final result = await storage.sweepArtwork(
        '${tempRoot.path}/artwork_cache',
        maxObjects: 0,
        staleDays: 0,
      );
      expect(result.deleted, 0);
      expect(result.remainingRelativePaths, {'old.jpg'});
      expect(await old.exists(), isTrue);
    });

    test('嵌套文件相对路径统一用 /（跨平台一致）', () async {
      await writeFile('artwork_cache/keep/a.jpg', 10);
      await writeFile('artwork_cache/keep/deeper/b.jpg', 10);

      final result = await storage.sweepArtwork(
        '${tempRoot.path}/artwork_cache',
        maxObjects: 0,
        staleDays: 0,
      );
      expect(result.remainingRelativePaths, {
        'keep/a.jpg',
        'keep/deeper/b.jpg',
      });
    });

    test('过期清理后未超限跳过排序；超限才排序', () async {
      final dir = '${tempRoot.path}/artwork_cache';
      await writeFile(
        'artwork_cache/stale.jpg',
        10,
        age: const Duration(days: 400),
      );
      await writeFile('artwork_cache/a.jpg', 10);
      await writeFile('artwork_cache/b.jpg', 10);

      var sortCalls = 0;
      final within = sweepArtworkForTest(
        dir,
        maxObjects: 2,
        staleDays: 365,
        onSort: () => sortCalls++,
      );
      expect(within.deleted, 1, reason: '过期维度仍会清理 stale');
      expect(sortCalls, 0, reason: '清理后存活 2 个未超过 maxObjects');
      expect(within.remainingRelativePaths, {'a.jpg', 'b.jpg'});

      await writeFile('artwork_cache/c.jpg', 10);
      sortCalls = 0;
      final over = sweepArtworkForTest(
        dir,
        maxObjects: 2,
        staleDays: 365,
        onSort: () => sortCalls++,
      );
      expect(sortCalls, 1);
      expect(over.deleted, 1);
      expect(over.remainingRelativePaths?.length, 2);
    });
  });
}

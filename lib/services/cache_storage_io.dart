import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../data/files/app_data_directory.dart';
import '../platform/android/system_interop_adapter.dart' as android_interop;
import 'cache_lease_registry.dart';
import 'cache_types.dart';

/// IO 平台（Android/iOS/桌面）缓存存储：`dart:io` + 应用数据目录 helper。
///
/// 音频与封面目录都放在应用数据目录（Windows LocalAppData，其余平台应用
/// 支持目录；持久，系统清理不会触碰）：
/// - `<appSupport>/audio_cache`：just_audio `LockCachingAudioSource` 的
///   cacheFile 落盘位置（LRU 按 mtime 淘汰）；
/// - `<appSupport>/artwork_cache`：flutter_cache_manager 的 FileSystem 根目录
///   （策略 sweep 过期 + 超量 LRU）。
///
/// 测试可注入 [audioDirOverride] / [artworkDirOverride] 指向临时目录，
/// 或注入 [supportDirectory] 替换 path_provider。
class IoCacheStorage implements CacheStorage, CacheFileStatSource {
  IoCacheStorage({
    this._audioDirOverride,
    this._artworkDirOverride,
    Future<Directory> Function()? supportDirectory,
    Future<int?> Function()? totalSpaceReader,
    Future<int> Function(File file)? fileLengthReader,
    CachePathProtection? protection,
  }) : _supportDirectory = supportDirectory ?? appDataDirectory,
       _totalSpaceReader = totalSpaceReader ?? _readDeviceTotalSpace,
       _fileLengthReader = fileLengthReader ?? _readFileLength,
       _defaultProtection = protection;

  static const String audioDirName = 'audio_cache';
  static const String artworkDirName = 'artwork_cache';

  /// 设备存储容量通道（仅 Android 注册；其余平台按不可用处理）。
  static const MethodChannel _deviceStorageChannel = MethodChannel(
    'top.stillmisty.molia/device_storage',
  );

  final String? _audioDirOverride;
  final String? _artworkDirOverride;
  final Future<Directory> Function() _supportDirectory;

  /// 容量读取 seam：默认 Android 走 JNI，失败回退通道；测试注入假 reader。
  final Future<int?> Function() _totalSpaceReader;

  /// 文件长度读取 seam（测试注入失败场景）；删除本身不依赖长度读取成功。
  final Future<int> Function(File file) _fileLengthReader;

  /// 存储实例级默认保护（调用方未显式传 [CachePathProtection] 时使用）。
  final CachePathProtection? _defaultProtection;

  String? _resolvedAudioDir;
  String? _resolvedArtworkDir;
  int? _totalSpaceCache;

  @override
  Future<int?> totalSpaceBytes() async {
    final cached = _totalSpaceCache;
    if (cached != null) return cached;
    final value = await _totalSpaceReader();
    // 只缓存成功结果：查询失败（JNI / 通道时序 / 平台异常）下次仍可重试。
    if (value != null) _totalSpaceCache = value;
    return value;
  }

  /// Android 经原生 StatFs 读内部存储分区总容量；其余平台/失败返回 null
  /// （上层回退固定默认值）。
  ///
  /// 优先 JNI（与通道共用的 Kotlin `SystemInterop.totalBytes()`），失败再回
  /// 退 `device_storage` 通道：JNI 类未初始化 / 引擎早期都能保持旧行为。
  static Future<int?> _readDeviceTotalSpace() async {
    if (!Platform.isAndroid) return null;
    final viaJni = android_interop.readTotalSpaceBytes();
    if (viaJni != null) return viaJni;
    try {
      final bytes = await _deviceStorageChannel.invokeMethod<num>(
        'getTotalBytes',
      );
      final value = bytes?.toInt();
      return (value == null || value <= 0) ? null : value;
    } catch (_) {
      // 通道缺失（测试 / 独立服务）或查询失败：按不可用处理。
      return null;
    }
  }

  @override
  Future<String?> audioCacheDir() async {
    final override = _audioDirOverride;
    if (override != null) return override;
    if (_resolvedAudioDir != null) return _resolvedAudioDir;
    final support = await _supportDirectory();
    return _resolvedAudioDir = _join(support.path, audioDirName);
  }

  @override
  Future<String?> artworkCacheDir() async {
    final override = _artworkDirOverride;
    if (override != null) return override;
    if (_resolvedArtworkDir != null) return _resolvedArtworkDir;
    final support = await _supportDirectory();
    return _resolvedArtworkDir = _join(support.path, artworkDirName);
  }

  static String _join(String base, String name) {
    if (base.endsWith(Platform.pathSeparator)) return '$base$name';
    return '$base${Platform.pathSeparator}$name';
  }

  @override
  Future<CacheUsage> usage(String dirPath) async {
    // 大缓存目录的递归列举 + 逐文件取大小是 O(文件数) 的串行 IO；留在主
    // isolate 会在打开缓存设置页时卡帧，因此整体丢给短命 isolate，主 isolate
    // 只等结果。这里只捕获目录路径，不把存储对象带进子 isolate。
    final scan = await Isolate.run(
      () => _scanCacheDir(dirPath, withFiles: false),
    );
    return CacheUsage(bytes: scan.bytes, count: scan.count);
  }

  @override
  Future<Map<String, int>> listFiles(String dirPath) async {
    // 与 usage 同理：本地歌曲 / 缓存列表一次列举上千个文件，扫描放在子
    // isolate；回传的只有「文件名 → 字节数」基础类型。
    final scan = await Isolate.run(() => _scanCacheDir(dirPath));
    return scan.files;
  }

  @override
  Future<CacheDeleteResult> clear(
    String dirPath, {
    CachePathProtection? protection,
  }) async {
    final files = await _listFiles(dirPath);
    final activeProtection = protection ?? _defaultProtection;
    var bytes = 0;
    var deleted = 0;
    var skipped = 0;
    var protectedSkipped = 0;
    for (final file in files) {
      if (activeProtection?.isProtected(file.path) ?? false) {
        skipped++;
        protectedSkipped++;
        continue;
      }
      var size = 0;
      try {
        size = await _fileLengthReader(file);
      } catch (_) {
        // 长度只用于用量统计：读取失败按 0 计，不能阻止删除。
      }
      try {
        await file.delete();
        bytes += size;
        deleted++;
      } catch (_) {
        // 忽略单个文件删除失败（可能被其它进程占用）。
      }
    }
    return CacheDeleteResult(
      deleted: CacheUsage(bytes: bytes, count: deleted),
      skipped: skipped,
      protectedSkipped: protectedSkipped,
    );
  }

  @override
  Future<CacheDeleteResult> deleteWhere(
    String dirPath, {
    required bool Function(String fileName) test,
    CachePathProtection? protection,
  }) async {
    final files = await _listFiles(dirPath);
    final activeProtection = protection ?? _defaultProtection;
    var bytes = 0;
    var deleted = 0;
    var skipped = 0;
    var protectedSkipped = 0;
    for (final file in files) {
      if (!test(file.uri.pathSegments.last)) continue;
      if (activeProtection?.isProtected(file.path) ?? false) {
        skipped++;
        protectedSkipped++;
        continue;
      }
      var size = 0;
      try {
        size = await _fileLengthReader(file);
      } catch (_) {
        // 长度只用于用量统计：读取失败按 0 计，不能阻止删除。
      }
      try {
        await file.delete();
        bytes += size;
        deleted++;
      } catch (_) {
        // 忽略单个文件失败：占用/提示按实际删除结果计。
      }
    }
    return CacheDeleteResult(
      deleted: CacheUsage(bytes: bytes, count: deleted),
      skipped: skipped,
      protectedSkipped: protectedSkipped,
    );
  }

  @override
  Future<CacheDeleteResult> deleteMatching(
    String dirPath, {
    required String prefix,
    Duration protectAge = Duration.zero,
    CachePathProtection? protection,
  }) async {
    final matches = _matchFiles(await _listFiles(dirPath), prefix);
    if (matches.isEmpty) return const CacheDeleteResult();
    final activeProtection = protection ?? _defaultProtection;
    final now = DateTime.now();
    var bytes = 0;
    var deleted = 0;
    var skipped = 0;
    var protectedSkipped = 0;
    for (final file in matches) {
      if (activeProtection?.isProtected(file.path) ?? false) {
        skipped++;
        protectedSkipped++;
        continue;
      }
      if (protectAge > Duration.zero) {
        try {
          final modified = (await file.stat()).modified;
          if (now.difference(modified) < protectAge) {
            skipped++;
            continue;
          }
        } catch (_) {
          // stat 失败（并发删除等）：跳过该文件，交给下次清理。
          continue;
        }
      }
      var size = 0;
      try {
        size = await _fileLengthReader(file);
      } catch (_) {
        // 长度只用于用量统计：读取失败按 0 计，不能阻止删除。
      }
      try {
        await file.delete();
        bytes += size;
        deleted++;
      } catch (_) {
        // 忽略单个文件失败：占用/提示按实际删除结果计。
      }
    }
    return CacheDeleteResult(
      deleted: CacheUsage(bytes: bytes, count: deleted),
      skipped: skipped,
      protectedSkipped: protectedSkipped,
    );
  }

  /// 文件名前缀匹配（只取文件名，不带目录）。
  List<File> _matchFiles(List<File> files, String prefix) => [
    for (final file in files)
      if (file.uri.pathSegments.last.startsWith(prefix)) file,
  ];

  @override
  Future<CacheDeleteResult> enforceAudioLimit(
    String dirPath, {
    required int maxBytes,
    required Duration protectAge,
    CachePathProtection? protection,
  }) async {
    if (maxBytes <= 0) return const CacheDeleteResult(); // 0 = 不限制
    final activeProtection = protection ?? _defaultProtection;
    // 租约注册表在内存中，只把受保护路径快照作为基础类型带进子 isolate。
    final protectedPaths =
        activeProtection?.snapshotProtectedPaths() ?? const <String>{};
    // 递归列举 + 逐文件 stat / delete 是 O(文件数) 的串行 IO，且每次起播后
    // 都可能触发；和封面 sweep 一样整体丢给短命 isolate，主 isolate 只等
    // 结果（删文件本身也是阻塞调用，没有理由留在 UI 线程）。
    final result = await Isolate.run(
      () => _enforceAudioLimitSync(
        dirPath,
        maxBytes: maxBytes,
        protectAge: protectAge,
        protectedPaths: protectedPaths,
      ),
    );
    return CacheDeleteResult(
      deleted: CacheUsage(bytes: result.deletedBytes, count: result.deleted),
      skipped: result.skipped,
      protectedSkipped: result.protectedSkipped,
    );
  }

  @override
  Future<int?> fileSize(String path) async {
    try {
      final file = File(path);
      if (!await file.exists()) return null;
      return await file.length();
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> touch(String path, {DateTime? modifiedAt}) async {
    try {
      final file = File(path);
      if (!await file.exists()) return;
      await file.setLastModified(modifiedAt ?? DateTime.now());
    } catch (_) {
      // 访问时间刷新只是 LRU 优化：失败不阻塞播放 / 下载。
    }
  }

  @override
  Future<CacheSweepResult> sweepArtwork(
    String dirPath, {
    required int maxObjects,
    required int staleDays,
  }) async {
    // 递归列举 + 逐文件 stat 是 O(文件数) 的串行 IO，封面缓存通常上千个
    // 文件；留在主 isolate 会让启动 sweep 直接卡首帧。整体丢给短命 isolate，
    // 主 isolate 只等删除数与存活文件相对路径。
    return Isolate.run(
      () => _sweepArtworkDir(
        dirPath,
        maxObjects: maxObjects,
        staleDays: staleDays,
      ),
    );
  }

  Future<List<File>> _listFiles(String dirPath) async {
    final dir = Directory(dirPath);
    if (!await dir.exists()) return const [];
    final files = <File>[];
    try {
      await for (final entity in dir.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is File) files.add(entity);
      }
    } catch (_) {
      // 目录权限/并发删除等问题：返回已扫描到的部分。
    }
    return files;
  }
}

/// 目录扫描结果：字节数 / 文件数 / 文件名 → 字节数。
///
/// 只含可跨 isolate 发送的基础类型（`int` + `Map<String, int>`），不在子 isolate
/// 里回传 `File` 等平台对象。
typedef _CacheDirScan = ({int bytes, int count, Map<String, int> files});

/// 递归扫描缓存目录（在短命 isolate 中执行，必须是顶层函数）。
///
/// 为什么不能做成实例方法：`Isolate.run` 的闭包只应捕获目录路径这类可发送
/// 值。捕获 `this` 会连同 method channel / `path_provider` 状态一起带进子
/// isolate，而子 isolate 没有平台通道，调用会直接失败。
///
/// 失败语义：
/// - 目录不存在或不可读：按空结果处理；
/// - 单个文件取大小失败（正被删除 / 替换）：跳过该文件；
/// - 某个子目录不可读：跳过它，保留其它已扫描到的文件。
_CacheDirScan _scanCacheDir(String dirPath, {bool withFiles = true}) {
  final root = Directory(dirPath);
  if (!root.existsSync()) {
    return (bytes: 0, count: 0, files: const <String, int>{});
  }

  final files = _listCacheFilesSync(root).files;

  var bytes = 0;
  final sizes = <String, int>{};
  for (final file in files) {
    try {
      final length = file.lengthSync();
      bytes += length;
      if (withFiles) sizes[file.uri.pathSegments.last] = length;
    } catch (_) {
      // 文件可能正被删除/替换：忽略单个文件错误（仍计入 count）。
    }
  }
  return (bytes: bytes, count: files.length, files: sizes);
}

/// 递归列举 [root] 下的全部文件（在短命 isolate 中执行）。
///
/// 逐目录列举而不是 `listSync(recursive: true)`：子目录不可读时前者能保留
/// 其它已扫描到的文件，不因单个目录失败整体丢弃。
///
/// `rootReadable` 单独标记根目录能否枚举：空目录与「根目录不可读」都返回
/// 空文件表，但后者不能被当作「缓存里一个文件都没有」（否则索引会被全删）。
_CacheFileScan _listCacheFilesSync(Directory root) {
  final files = <File>[];
  var rootReadable = false;
  final pending = <Directory>[root];
  while (pending.isNotEmpty) {
    final dir = pending.removeLast();
    try {
      for (final entity in dir.listSync(followLinks: false)) {
        if (entity is File) {
          files.add(entity);
        } else if (entity is Directory) {
          pending.add(entity);
        }
      }
      if (identical(dir, root)) rootReadable = true;
    } catch (_) {
      // 权限 / 并发删除等问题：跳过该目录，继续扫描其它目录。
    }
  }
  return (files: files, rootReadable: rootReadable);
}

/// `_listCacheFilesSync` 的返回：文件表 + 根目录是否成功枚举。
typedef _CacheFileScan = ({List<File> files, bool rootReadable});

/// 封面缓存相对路径统一用 `/`：Windows 的 `p.relative` 返回 `\`，而索引里的
/// `relativePath` 可能写 `/`；比较前两边都要归一化，否则会误判整份索引缺失。
String _normalizeRelativePath(String path) => path.replaceAll('\\', '/');

class _EnforceAudioLimitResult {
  const _EnforceAudioLimitResult({
    required this.deleted,
    required this.deletedBytes,
    required this.skipped,
    required this.protectedSkipped,
  });

  final int deleted;
  final int deletedBytes;
  final int skipped;
  final int protectedSkipped;
}

/// 音频缓存 LRU（在短命 isolate 中执行，必须是顶层函数）。
///
/// 按 mtime 从旧到新删除，直到总量不超过 [maxBytes]；[protectedPaths] 中的
/// 活跃条目与 [protectAge] 内的文件跳过。`protectAge` 是进程外写入的兜底，
/// 到期后仍可淘汰残留半成品；目录不存在或单文件 stat / 删除失败按「无需
/// 处理 / 跳过该文件」降级。
_EnforceAudioLimitResult _enforceAudioLimitSync(
  String dirPath, {
  required int maxBytes,
  required Duration protectAge,
  required Set<String> protectedPaths,
}) {
  const empty = _EnforceAudioLimitResult(
    deleted: 0,
    deletedBytes: 0,
    skipped: 0,
    protectedSkipped: 0,
  );
  final root = Directory(dirPath);
  if (!root.existsSync()) return empty;

  final protectedBases = normalizeProtectedCachePaths(protectedPaths);
  final entries = <_FileEntry>[];
  var total = 0;
  for (final file in _listCacheFilesSync(root).files) {
    try {
      final stat = file.statSync();
      entries.add(_FileEntry(file, stat.modified, stat.size));
      total += stat.size;
    } catch (_) {
      // 文件可能正被删除 / 替换：不计入总量。
    }
  }
  if (total <= maxBytes) return empty;

  entries.sort((a, b) => a.modified.compareTo(b.modified));
  final now = DateTime.now();
  var deleted = 0;
  var deletedBytes = 0;
  var skipped = 0;
  var protectedSkipped = 0;
  for (final entry in entries) {
    if (total <= maxBytes) break;
    if (isCachePathProtectedBy(entry.file.path, protectedBases)) {
      skipped++;
      protectedSkipped++;
      continue;
    }
    if (now.difference(entry.modified) < protectAge) {
      skipped++;
      continue;
    }
    try {
      entry.file.deleteSync();
      total -= entry.size;
      deleted++;
      deletedBytes += entry.size;
    } catch (_) {
      // 占用 / 权限：交给下次 LRU。
    }
  }
  return _EnforceAudioLimitResult(
    deleted: deleted,
    deletedBytes: deletedBytes,
    skipped: skipped,
    protectedSkipped: protectedSkipped,
  );
}

/// 封面缓存 sweep（在短命 isolate 中执行，必须是顶层函数）。
///
/// 顺序：
/// 1. 删除 mtime 早于 `now - staleDays` 的过期文件；
/// 2. 剩余文件按 mtime 从旧到新删到不超过 [maxObjects]。
/// `staleDays` / `maxObjects` 为 0 表示对应维度不限制。
///
/// 正常扫描时返回删除数 + 扫描后存活文件的相对路径；目录不存在 / 根目录
/// 无法枚举时返回 [CacheSweepResult.failed]（`remainingRelativePaths = null`），
/// 调用方不能把「没扫到」当成「全部缺失」。
///
/// 单个文件 stat / 删除失败（正被写入 / 并发删除）时仍把该文件算作存活：
/// 拿不准就不要让调用方删索引条目。
CacheSweepResult _sweepArtworkDir(
  String dirPath, {
  required int maxObjects,
  required int staleDays,
  void Function()? onSort,
}) {
  final root = Directory(dirPath);
  if (!root.existsSync()) return CacheSweepResult.failed;

  final scan = _listCacheFilesSync(root);
  if (!scan.rootReadable) return CacheSweepResult.failed;

  final files = scan.files;
  final entries = <_FileEntry>[];
  for (final file in files) {
    try {
      final stat = file.statSync();
      entries.add(_FileEntry(file, stat.modified, stat.size));
    } catch (_) {
      // 文件可能正被删除/替换：跳过该文件，但它仍留在 files 里参与存活集合。
    }
  }

  final deletedPaths = <String>{};
  var deleted = 0;

  bool remove(_FileEntry entry) {
    if (deletedPaths.contains(entry.file.path)) return false;
    try {
      entry.file.deleteSync();
      deletedPaths.add(entry.file.path);
      deleted++;
      return true;
    } catch (_) {
      // 删除失败不重试：占用 / 权限问题交给下次 sweep。
      return false;
    }
  }

  // 1) 过期清理。
  if (staleDays > 0) {
    final cutoff = DateTime.now().subtract(Duration(days: staleDays));
    for (final entry in entries) {
      if (entry.modified.isBefore(cutoff)) remove(entry);
    }
  }

  // 2) 超量 LRU 清理（按 mtime 从旧到新）；未超量时跳过收集与排序。
  if (maxObjects > 0 && entries.length - deleted > maxObjects) {
    onSort?.call();
    final remaining =
        entries.where((e) => !deletedPaths.contains(e.file.path)).toList()
          ..sort((a, b) => a.modified.compareTo(b.modified));
    var over = remaining.length - maxObjects;
    for (final entry in remaining) {
      if (over <= 0) break;
      // 删除失败不递减：继续尝试下一个较旧文件，直到真正删够。
      if (remove(entry)) over--;
    }
  }

  final surviving = <String>{
    for (final file in files)
      if (!deletedPaths.contains(file.path))
        _normalizeRelativePath(p.relative(file.path, from: dirPath)),
  };
  return CacheSweepResult(deleted: deleted, remainingRelativePaths: surviving);
}

/// 测试入口：直接在当前 isolate 执行 sweep 目录逻辑，并可观测是否进入排序。
@visibleForTesting
CacheSweepResult sweepArtworkForTest(
  String dirPath, {
  required int maxObjects,
  required int staleDays,
  void Function()? onSort,
}) => _sweepArtworkDir(
  dirPath,
  maxObjects: maxObjects,
  staleDays: staleDays,
  onSort: onSort,
);

class _FileEntry {
  _FileEntry(this.file, this.modified, this.size);

  final File file;
  final DateTime modified;
  final int size;
}

Future<int> _readFileLength(File file) => file.length();

/// 工厂：`cache_storage.dart` 的唯一入口。
CacheStorage createCacheStorage() => IoCacheStorage();

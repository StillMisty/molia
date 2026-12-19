/// 音频缓存目录约定的唯一实现：文件名、完整判据、索引、命中、清扫与访问刷新。
///
/// 为什么单独成模块：命名 / 索引 / 清扫、命中音质与命中探测若分散在
/// `CacheService`、`TrackLocalDataService` 与 `DownloadService` 三处，任何
/// 一处改动都可能让写入侧与读取侧分叉。写入侧若把 `SourceTrack.id`
/// （`{sourceKey}:{songId}` 复合 id）当成 songId 写文件名，读取侧按
/// `TrackId.id`（raw songId）查找，两侧永不同名，「缓存 = 已下载」整条链
/// （信息页状态、下载弹层标记、转存、离线取链、本地歌曲缓存行）会静默失效
/// （见 ADR-0008 背景）。文件名只有 [keyForSource]（写入侧）与
/// [keyForTrack]（读取侧）两个出口，两侧同名是硬约束，由回归测试断言。
///
/// 文件名形如 `ac_<sha256(sourceKey, songId)>_<quality>`：曲目身份摘要
/// 作为分组前缀（与质量无关，清理 / 占用按它精确匹配同一曲目的音质变体），
/// 质量是可变体后缀，不使用截断后的原始前缀匹配。按 ADR-0008 缓存是易失
/// 数据，旧命名不迁移也无法被任何读取路径命中。
///
/// 与 `CacheService` 的分工：本模块只承接磁盘约定，**策略面**（音频开关、
/// 容量上限、`protectAge`、revision 通知、分区用量与清理、封面 / 歌词）留在
/// `CacheService`。平台文件操作走 [CacheStorage] seam（`dart:io` 只在实现
/// 层），因此模块可注入假件单测。
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;

import '../domain/models/cache_catalog.dart';
import '../domain/models/track.dart';
import '../domain/ports/cache_catalog.dart';
import '../sources/source_track.dart';
import 'cache_catalog.dart';
import 'cache_lease_registry.dart';
import 'cache_types.dart';

/// 文件存在探测（[AudioCacheStore.hitPathForTrack] 用）。
///
/// 调用方提供自己的文件系统视图：缓存栈读 [CacheStorage]，下载 / 转存链路读
/// 自己的下载存储——两套 seam 在生产环境指向同一文件系统，在测试里可以
/// 各自独立。
typedef AudioCacheFileProbe = Future<bool> Function(String path);

/// 命中完整缓存且已登记活跃租约的结果；调用方用完后必须释放 [lease]。
class AudioCacheHit {
  const AudioCacheHit({required this.path, required this.lease});

  final String path;
  final CacheLease lease;
}

/// 音频缓存目录约定（`CacheStorage` 之上的唯一磁盘约定实现）。
class AudioCacheStore {
  AudioCacheStore({
    required this._storage,
    this._catalog,
    CacheLeaseRegistry? leases,
    DateTime Function()? clock,
    this._touchMinInterval = defaultTouchMinInterval,
  }) : leases = leases ?? CacheLeaseRegistry(),
       _clock = clock ?? DateTime.now;

  /// 目录解析 / 列举 / 删除的平台实现；目录不可用时返回 null / 空表。
  final CacheStorage _storage;

  /// 设备本地缓存目录；注入后索引 / 单曲占用 / 命中音质直接查目录条目，
  /// 不再每次列举整个缓存目录。未注入（大量无 DB 单测）保留文件系统兼容
  /// 路径，仍按目录列举语义工作。
  final CacheCatalog? _catalog;

  /// 是否由缓存目录驱动查询（生产组合根必须注入）。
  bool get usesCatalog => _catalog != null;

  /// 注入的缓存目录（未注入为 null，走目录列举兼容路径）。
  CacheCatalog? get catalog => _catalog;

  /// 活跃缓存路径租约：清理与访问刷新共用本实例的注册表。
  final CacheLeaseRegistry leases;

  /// 最近访问刷新入口的节流窗口。
  static const Duration defaultTouchMinInterval = Duration(minutes: 5);

  /// 缓存命中刷新最近使用时间的最小间隔。
  final Duration _touchMinInterval;

  final DateTime Function() _clock;

  /// 路径 → 上次成功刷新 mtime 的可控时钟时间。
  final Map<String, DateTime> _lastTouched = {};

  final Logger _logger = Logger('molia.audio_cache_store');

  // 命名（纯函数，无 IO）

  /// 单曲音频缓存文件名（**写入侧唯一入口**）：由 `SourceTrack` 派生。
  ///
  /// `songId` 必须用 [SourceTrack.songId]（与 `TrackId.id` 同源）；用
  /// `SourceTrack.id`（含 sourceKey 的复合 id）写出来的文件没有任何读取
  /// 路径能匹配到，等于没缓存。
  static String keyForSource(SourceTrack track, {String quality = ''}) =>
      key(sourceKey: track.sourceKey, songId: track.songId, quality: quality);

  /// 单曲音频缓存文件名（**读取侧唯一入口**）：由领域 `Track` 派生。
  static String keyForTrack(Track track, {String quality = ''}) =>
      key(sourceKey: track.id.sourceKey, songId: track.id.id, quality: quality);

  /// 单曲音频缓存条目前缀（`ac_<sha256(sourceKey, songId)>_`）。
  ///
  /// 曲目身份先经稳定摘要分组，质量作为可变体后缀；同一曲目的所有音质
  /// 变体共享该前缀，不同曲目的摘要不同，清理范围不会重叠。
  static String keyPrefix({
    required String sourceKey,
    required String songId,
  }) => 'ac_${_trackDigest(sourceKey: sourceKey, songId: songId)}_';

  /// 单曲音频缓存前缀（命中该曲目所有音质变体）：由领域 `Track` 派生。
  static String keyPrefixForTrack(Track track) =>
      keyPrefix(sourceKey: track.id.sourceKey, songId: track.id.id);

  /// 生成音频缓存文件名：`ac_<曲目身份摘要>_<质量>`（quality 未知用 auto）。
  ///
  /// 身份输入是 JSON 数组 `[sourceKey, songId]` 的 UTF-8 字节（JSON 引号 /
  /// 转义给出无歧义边界，避免拼接歧义），摘要使用 SHA-256；质量只用安全
  /// 字符，含特殊字符或过长时改用全摘要后缀，避免不同质量映射到同名文件。
  /// 完整摘要不做截断匹配，长 ID 与带 `:` / `/` 的 ID 都不会碰撞。
  static String key({
    required String sourceKey,
    required String songId,
    String quality = 'auto',
  }) {
    final effectiveQuality = quality.trim().isEmpty ? 'auto' : quality.trim();
    final prefix = keyPrefix(sourceKey: sourceKey, songId: songId);
    return '$prefix${_qualityToken(effectiveQuality)}';
  }

  static String _trackDigest({
    required String sourceKey,
    required String songId,
  }) {
    final bytes = utf8.encode(jsonEncode([sourceKey, songId]));
    return sha256.convert(bytes).toString();
  }

  static final RegExp _safeQualityPattern = RegExp(r'^[A-Za-z0-9._-]{1,32}$');

  static String _qualityToken(String quality) {
    if (_safeQualityPattern.hasMatch(quality)) return quality;
    // `~` 不在安全质量字符集里，保证哈希分支不会与普通质量撞名。
    final digest = sha256.convert(utf8.encode(quality)).toString();
    return '~$digest';
  }

  /// 文件名是否为完整可播放的音频缓存。
  ///
  /// 半成品（[audioCachePartSuffix] / [audioCachePredownloadSuffix]）与 MIME
  /// 边车（[audioCacheMimeSuffix]）不是可播放缓存，一律排除：占用展示、命中
  /// 探测、「缓存曲目」列表共用这一口径，避免出现「缓存页说命中、播放 /
  /// 转存却拿不到文件」的两套答案。
  static bool isCompleteFileName(String name) {
    final lower = name.toLowerCase();
    return !lower.endsWith(audioCachePartSuffix) &&
        !lower.endsWith(audioCachePredownloadSuffix) &&
        !lower.endsWith(audioCacheMimeSuffix);
  }

  // 目录与索引

  /// 音频缓存目录（持久）；目录不可用返回 null。
  Future<String?> directoryPath() => _safeDir(_storage.audioCacheDir);

  /// 音频缓存目录原始列举（含半成品 / 边车）；不可用 / 失败返回空表。
  Future<Map<String, int>> files() async {
    final dir = await directoryPath();
    if (dir == null) return const {};
    try {
      return await _storage.listFiles(dir);
    } catch (e) {
      _logger.warning('音频缓存列举失败: $e');
      return const {};
    }
  }

  /// 音频缓存索引（**只含完整可播放文件**：文件名 → 字节数）。
  ///
  /// 注入缓存目录时只读目录条目（不再全目录列举）；未注入时保留一次目录
  /// 列举的兼容路径，供「缓存曲目」列表（[keyPrefix] 前缀匹配）、单曲占用
  /// 与 [cachedQualitiesForTrack] 复用。
  Future<Map<String, int>> index() async {
    final catalog = _catalog;
    if (catalog != null) {
      try {
        final index = await catalog.readyIndex(CacheCatalogPartitions.audio);
        return {
          for (final entry in index.entries)
            if (isCompleteFileName(entry.key)) entry.key: entry.value,
        };
      } catch (e) {
        _logger.warning('读取音频缓存目录失败，回退目录列举: $e');
      }
    }
    return (await _splitFilesystem()).$1;
  }

  /// 刷新缓存条目的最近访问时间（LRU 用），同一路径在节流窗口内只刷新
  /// 一次；刷新失败静默，不阻塞播放 / 下载。
  Future<void> touch(String path) async {
    final normalized = normalizeCachePath(path);
    final now = _clock();
    final last = _lastTouched[normalized];
    if (last != null && now.difference(last) < _touchMinInterval) return;
    try {
      await _storage.touch(normalized, modifiedAt: now);
      _lastTouched[normalized] = now;
      final catalog = _catalog;
      if (catalog != null) {
        try {
          await catalog.touch(
            CacheCatalogPartitions.audio,
            p.basename(normalized),
            now,
          );
        } catch (e) {
          _logger.fine('刷新缓存目录访问时间失败: $e');
        }
      }
    } catch (e) {
      _logger.fine('刷新音频缓存访问时间失败: $e');
    }
  }

  /// 完整音频缓存索引；目录不可用 / 列举失败返回 null（调用方据此区分
  /// 「空目录」与「读不到目录」，手动核对不能把失败当成缓存全没了）。
  Future<Map<String, int>?> completeIndexOrNull() async {
    final catalog = _catalog;
    if (catalog != null) {
      try {
        final index = await catalog.readyIndex(CacheCatalogPartitions.audio);
        return {
          for (final entry in index.entries)
            if (isCompleteFileName(entry.key)) entry.key: entry.value,
        };
      } catch (e) {
        _logger.warning('读取音频缓存目录失败（对账跳过）: $e');
        return null;
      }
    }
    final dir = await directoryPath();
    if (dir == null) return null;
    try {
      final files = await _storage.listFiles(dir);
      return {
        for (final entry in files.entries)
          if (isCompleteFileName(entry.key)) entry.key: entry.value,
      };
    } catch (e) {
      _logger.warning('音频缓存列举失败（对账跳过）: $e');
      return null;
    }
  }

  /// 一次目录列举（或缓存目录读取），切分完整文件索引与半成品 / 边车索引。
  ///
  /// 批量读曲（[usageForTrackInFiles]）用：一次列举服务多曲，避免逐曲重列
  /// 目录；注入缓存目录后不再触碰文件系统。
  Future<(Map<String, int>, Map<String, int>)> splitIndex() async {
    final catalog = _catalog;
    if (catalog != null) {
      try {
        final entries = await catalog.entries(
          partition: CacheCatalogPartitions.audio,
        );
        final complete = <String, int>{};
        final partials = <String, int>{};
        final statSource = _storage is CacheFileStatSource
            ? _storage as CacheFileStatSource
            : null;
        String? dir;
        for (final entry in entries) {
          if (entry.state == CacheEntryState.ready &&
              isCompleteFileName(entry.fileName)) {
            complete[entry.fileName] = entry.bytes;
            continue;
          }
          var bytes = entry.bytes;
          // 写入中的 .part / .predl 还没有完成事件：单文件 stat 取当前大小，
          // 不为了半成品占用再列整个目录。
          if (bytes == 0 && statSource != null) {
            dir ??= await directoryPath();
            if (dir != null) {
              final size = await statSource.fileSize(
                p.join(dir, entry.fileName),
              );
              if (size != null) bytes = size;
            }
          }
          partials[entry.fileName] = bytes;
        }
        return (complete, partials);
      } catch (e) {
        _logger.warning('读取音频缓存目录失败，回退目录列举: $e');
      }
    }
    return _splitFilesystem();
  }

  Future<(Map<String, int>, Map<String, int>)> _splitFilesystem() async {
    final files = await this.files();
    final complete = <String, int>{};
    final partials = <String, int>{};
    for (final entry in files.entries) {
      (isCompleteFileName(entry.key) ? complete : partials)[entry.key] =
          entry.value;
    }
    return (complete, partials);
  }

  // 缓存目录维护（对账 / 写入与完成事件）

  /// 以文件系统完整列举替换音频分区目录：完整文件登记为 `ready`、半成品与
  /// 边车登记为 `writing`，已消失条目（含崩溃遗留 writing）被移除。
  ///
  /// 目录不可用 / 列举失败返回 false 且完全不动已有目录，供手动核对与
  /// 启动对账区分「空目录」与「读不到目录」。
  Future<bool> reconcileCatalog() async {
    final catalog = _catalog;
    if (catalog == null) return true;
    final dir = await directoryPath();
    if (dir == null) return false;
    final Map<String, int> files;
    try {
      files = await _storage.listFiles(dir);
    } catch (e) {
      _logger.warning('音频缓存对账列举失败: $e');
      return false;
    }
    try {
      final existing = await catalog.entries(
        partition: CacheCatalogPartitions.audio,
      );
      final byName = {for (final entry in existing) entry.fileName: entry};
      final now = _clock().millisecondsSinceEpoch;
      final next = <CacheCatalogEntry>[];
      for (final entry in files.entries) {
        final old = byName[entry.key];
        final state = isCompleteFileName(entry.key)
            ? CacheEntryState.ready
            : CacheEntryState.writing;
        if (old != null) {
          next.add(old.copyWith(bytes: entry.value, state: state));
        } else {
          next.add(
            CacheCatalogEntry(
              partition: CacheCatalogPartitions.audio,
              fileName: entry.key,
              bytes: entry.value,
              state: state,
              createdAt: now,
              lastAccessAt: now,
            ),
          );
        }
      }
      await catalog.replacePartition(CacheCatalogPartitions.audio, next);
      return true;
    } catch (e) {
      _logger.warning('音频缓存目录对账失败: $e');
      return false;
    }
  }

  /// 登记一条 `writing` 物理条目（写者启动时调用，文件名是半成品实际名）。
  Future<void> recordWritingEntry({
    required String fileName,
    String? sourceKey,
    String? songId,
    String? quality,
  }) async {
    final catalog = _catalog;
    if (catalog == null) return;
    final now = _clock().millisecondsSinceEpoch;
    final existing = await catalog.entries(
      partition: CacheCatalogPartitions.audio,
    );
    CacheCatalogEntry? old;
    for (final entry in existing) {
      if (entry.fileName == fileName) {
        old = entry;
        break;
      }
    }
    final entry = CacheCatalogEntry(
      partition: CacheCatalogPartitions.audio,
      fileName: fileName,
      bytes: old?.bytes ?? 0,
      state: CacheEntryState.writing,
      createdAt: old?.createdAt ?? now,
      lastAccessAt: now,
      sourceKey: sourceKey ?? old?.sourceKey,
      songId: songId ?? old?.songId,
      quality: quality ?? old?.quality,
    );
    await catalog.upsertAll([entry]);
  }

  /// 登记一条 `ready` 物理条目：补写完成事件在文件原子落位后调用。
  ///
  /// 同一路径的半成品 `writing` 条目（`.part` / `.predl`）一并清掉，避免
  /// 「完整 + 半成品」并存造成写入中占用残留。
  Future<void> recordReadyEntry({
    required String fileName,
    int? bytes,
    String? sourceKey,
    String? songId,
    String? quality,
    String? absolutePath,
  }) async {
    final catalog = _catalog;
    if (catalog == null) return;
    final resolvedBytes = bytes ?? await _fileSizeFor(fileName, absolutePath);
    final existing = await catalog.entries(
      partition: CacheCatalogPartitions.audio,
    );
    final staleWriting = <CacheCatalogKey>[
      for (final entry in existing)
        if (entry.state == CacheEntryState.writing &&
            (entry.fileName == '$fileName$audioCachePartSuffix' ||
                entry.fileName == '$fileName$audioCachePredownloadSuffix'))
          (partition: entry.partition, fileName: entry.fileName),
    ];
    if (staleWriting.isNotEmpty) {
      await catalog.removeAll(staleWriting);
    }
    CacheCatalogEntry? oldReady;
    for (final entry in existing) {
      if (entry.fileName == fileName) {
        oldReady = entry;
        break;
      }
    }
    final now = _clock().millisecondsSinceEpoch;
    await catalog.upsertAll([
      CacheCatalogEntry(
        partition: CacheCatalogPartitions.audio,
        fileName: fileName,
        bytes: resolvedBytes,
        state: CacheEntryState.ready,
        createdAt: oldReady?.createdAt ?? now,
        lastAccessAt: now,
        sourceKey: sourceKey ?? oldReady?.sourceKey,
        songId: songId ?? oldReady?.songId,
        quality: quality ?? oldReady?.quality,
      ),
    ]);
  }

  /// 写入失败 / 取消 / 超时：移除该目标路径对应的半成品 `writing` 条目。
  Future<void> clearWritingEntries(String targetFileName) async {
    final catalog = _catalog;
    if (catalog == null) return;
    await catalog.removeWhere(
      CacheCatalogPartitions.audio,
      (entry) =>
          entry.state == CacheEntryState.writing &&
          (entry.fileName == targetFileName ||
              entry.fileName == '$targetFileName$audioCachePartSuffix' ||
              entry.fileName == '$targetFileName$audioCachePredownloadSuffix'),
    );
  }

  /// 按绝对 / 相对路径登记半成品条目（取 basename）。
  Future<void> recordWritingPath(
    String path, {
    String? sourceKey,
    String? songId,
    String? quality,
  }) => recordWritingEntry(
    fileName: p.basename(path),
    sourceKey: sourceKey,
    songId: songId,
    quality: quality,
  );

  /// 按绝对 / 相对路径登记完整条目（取 basename）。
  Future<void> recordReadyPath(
    String path, {
    int? bytes,
    String? sourceKey,
    String? songId,
    String? quality,
  }) => recordReadyEntry(
    fileName: p.basename(path),
    bytes: bytes,
    sourceKey: sourceKey,
    songId: songId,
    quality: quality,
    absolutePath: path,
  );

  /// 清除目标路径（最终名）对应的写入中条目。
  Future<void> clearWritingPath(String targetPath) =>
      clearWritingEntries(p.basename(targetPath));

  Future<int> _fileSizeFor(String fileName, String? absolutePath) async {
    final storage = _storage;
    if (storage is CacheFileStatSource) {
      final direct = await (storage as CacheFileStatSource).fileSize(
        absolutePath ?? fileName,
      );
      // IO 存储能直接 stat：缺失时按 0，避免完成事件回退为全目录列举。
      return direct ?? 0;
    }
    final dir = await directoryPath();
    if (dir == null) return 0;
    try {
      final files = await storage.listFiles(dir);
      if (absolutePath != null) {
        final byPath = files[p.basename(absolutePath)];
        if (byPath != null) return byPath;
      }
      return files[fileName] ?? 0;
    } catch (_) {
      return 0;
    }
  }

  /// 单曲音频缓存占用（所有音质变体；只认完整文件）。
  Future<CacheUsage> usageForTrack({
    required String sourceKey,
    required String songId,
  }) async =>
      usageForTrackInFiles(await index(), sourceKey: sourceKey, songId: songId);

  /// 从已列举的文件表统计单曲占用（批量读曲复用同一次列举）。
  static CacheUsage usageForTrackInFiles(
    Map<String, int> files, {
    required String sourceKey,
    required String songId,
  }) => _usageMatching(files, keyPrefix(sourceKey: sourceKey, songId: songId));

  /// 单曲音频缓存「写入中」占用（半成品 / 边车）。
  ///
  /// 只用于占用展示解释（「有占用、但还不能离线播放」）；命中判定不看它。
  Future<CacheUsage> writingUsageForTrack({
    required String sourceKey,
    required String songId,
  }) async => usageForTrackInFiles(
    (await splitIndex()).$2,
    sourceKey: sourceKey,
    songId: songId,
  );

  /// 前缀匹配统计（文件名 → 字节数）。
  static CacheUsage _usageMatching(Map<String, int> files, String prefix) {
    var bytes = 0;
    var count = 0;
    for (final entry in files.entries) {
      if (!entry.key.startsWith(prefix)) continue;
      bytes += entry.value;
      count++;
    }
    return CacheUsage(bytes: bytes, count: count);
  }

  /// 命中完整缓存的音质（按 [Track.qualities] 顺序，去重）。
  ///
  /// [index] 为完整文件索引（`index()` 的输出）：半成品不在其中，所以「还在
  /// 写、尚未落成」不会被算作命中；同名 `.part` 复查兼容按原始列举传入的
  /// 调用方。状态展示与转存 / 离线播放共用这一判据，不会各说各话。
  static List<String> cachedQualitiesForTrack(
    Track track,
    Map<String, int> index,
  ) {
    final result = <String>[];
    for (final quality in track.qualities) {
      final type = quality.type;
      if (type.isEmpty || result.contains(type)) continue;
      final name = keyForTrack(track, quality: type);
      final size = index[name];
      if (size == null || size <= 0) continue;
      if (index.containsKey('$name$audioCachePartSuffix')) continue;
      result.add(type);
    }
    return result;
  }

  /// 完整缓存的命中路径：命中返回 `dir/name`，未命中 / 仍在写入返回 null。
  ///
  /// 命中 = 正式文件存在**且**没有同名 `.part` 半成品：有 `.part` 说明文件
  /// 还没落成（just_audio 边下载边写），现在拷贝 / 播放会读到截断数据。
  /// `.mime` 边车只是元数据，不阻止命中。
  ///
  /// [fileExists] 由调用方给，与随后真正读取该文件的操作同一视图（下载 /
  /// 转存链路的拷贝走自己的下载存储）。本方法不登记租约（播放取链不持有
  /// 长租约）；需要拷贝期间保护源文件时用 [leaseHitPathForTrack]。
  Future<String?> hitPathForTrack(
    Track track, {
    required String quality,
    required AudioCacheFileProbe fileExists,
  }) async {
    final path = await _cachePathForTrack(track, quality: quality);
    if (path == null) return null;
    return await _isCompleteCachePath(path, fileExists) ? path : null;
  }

  /// 先登记租约再探测完整缓存（下载拷贝路径用）：命中返回路径 + 租约，
  /// 调用方负责在拷贝结束后释放；未命中 / 仍在写入时释放租约并返回 null。
  ///
  /// 顺序不能反：先探测命中再登记，淘汰 / 清缓存会在间隙删掉源文件，拷贝
  /// 随即失败。
  Future<AudioCacheHit?> leaseHitPathForTrack(
    Track track, {
    required String quality,
    required AudioCacheFileProbe fileExists,
  }) async {
    final path = await _cachePathForTrack(track, quality: quality);
    if (path == null) return null;
    final lease = leases.acquire(path);
    try {
      if (!await _isCompleteCachePath(path, fileExists)) {
        lease.release();
        return null;
      }
      return AudioCacheHit(path: path, lease: lease);
    } catch (_) {
      lease.release();
      rethrow;
    }
  }

  Future<String?> _cachePathForTrack(
    Track track, {
    required String quality,
  }) async {
    final dir = await directoryPath();
    if (dir == null) return null;
    return p.join(dir, keyForTrack(track, quality: quality));
  }

  Future<bool> _isCompleteCachePath(
    String path,
    AudioCacheFileProbe fileExists,
  ) async {
    if (!await fileExists(path)) return false;
    if (await fileExists('$path$audioCachePartSuffix')) return false;
    return true;
  }

  // 清理

  /// 清理单曲音频缓存（所有音质变体，含半成品）。
  ///
  /// 活跃租约命中的文件无条件跳过（即使 mtime 很旧）；[protectAge] 内修改
  /// 过的文件作为进程外写入的兜底再跳过。结果里的 `skipped` /
  /// `protectedSkipped` 用于区分「本来没缓存」与「播放中暂不能删」。
  Future<CacheDeleteResult> clearForTrack({
    required String sourceKey,
    required String songId,
    Duration protectAge = Duration.zero,
  }) async {
    final dir = await directoryPath();
    if (dir == null) return const CacheDeleteResult();
    try {
      final result = await _storage.deleteMatching(
        dir,
        prefix: keyPrefix(sourceKey: sourceKey, songId: songId),
        protectAge: protectAge,
        protection: leases,
      );
      if (result.deleted.count > 0 && _catalog != null) {
        await reconcileCatalog();
      }
      return result;
    } catch (e) {
      _logger.warning('单曲音频缓存清理失败: $e');
      return const CacheDeleteResult();
    }
  }

  /// 清扫音频缓存目录里的半成品（`.part` / `.predl`），保留受租约保护的
  /// 活动半成品与完整文件和 `.mime` 边车，返回删除与跳过明细。
  ///
  /// 最近仍在写的半成品由租约保护；没有租约的残留（含过期中断产物）直接
  /// 清掉，避免白占 LRU 额度。
  Future<CacheDeleteResult> cleanupPartialsResult() async {
    final dir = await directoryPath();
    if (dir == null) return const CacheDeleteResult();
    try {
      return await _storage.deleteWhere(
        dir,
        test: (name) {
          final lower = name.toLowerCase();
          return lower.endsWith(audioCachePartSuffix) ||
              lower.endsWith(audioCachePredownloadSuffix);
        },
        protection: leases,
      );
    } catch (e) {
      _logger.warning('音频缓存半成品清扫失败: $e');
      return const CacheDeleteResult();
    }
  }

  /// 清扫音频缓存目录里的半成品（`.part` / `.predl`），返回删除数量。
  Future<int> cleanupPartials() async =>
      (await cleanupPartialsResult()).deleted.count;

  /// 目录解析失败（平台通道缺失 / 测试假件）按不可用处理。
  Future<String?> _safeDir(Future<String?> Function() resolve) async {
    try {
      return await resolve();
    } catch (_) {
      return null;
    }
  }
}

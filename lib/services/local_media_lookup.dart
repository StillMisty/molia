/// 本地可直接播放副本的解析：下载 / 导入记录优先，其次完整音频缓存。
///
/// 为什么单独成模块：播放取链只需要回答「这首歌本机有没有现成可播的副本」，
/// 不应依赖下载命令面（队列 / 任务 / 清理 / 发布）。本模块只读记录、文件与
/// 缓存目录，不触网；缓存命中时 fire-and-forget 刷新 LRU 访问时间，不阻塞
/// 取链返回。
library;

import 'dart:async';

import '../data/downloads/download_storage.dart';
import '../data/files/local_locator.dart';
import '../domain/models/download.dart';
import '../domain/models/track.dart';
import '../sources/source_track.dart' show pickQualityFor;
import 'cache_service.dart';
import 'download/download_records.dart';

/// 本地可直接播放副本的来源。
enum LocalMediaSourceKind {
  /// 应用下载目录里的持久副本。
  downloaded,

  /// 就地引用的本地导入记录。
  imported,

  /// 完整音频缓存（易失，可被 LRU / 用户清理）。
  cached,
}

/// 本地可直接播放副本：来源 + 播放器 URI。
class LocalMediaSource {
  const LocalMediaSource({required this.kind, required this.uri});

  final LocalMediaSourceKind kind;
  final Uri uri;
}

/// 本地媒体解析：同一曲目本地可播副本的唯一入口。
///
/// 解析顺序固定：
/// 1. 下载 / 导入记录（文件存在时直接返回 `file://` / `content://`）；
/// 2. 完整音频缓存：显式音质 → 偏好音质（按曲目可用音质降级）→ 曲目可用
///    音质去重保序；零字节文件与半成品（`.part`）不命中；
/// 3. 未命中返回 null。
///
/// 依赖全部经构造注入，不依赖 `DownloadService`；记录就绪由调用方提供的
/// [ensureReady] 等待（首次未初始化时调用，之后直接查记录）。
class LocalMediaLookup {
  LocalMediaLookup({
    required this._records,
    required this._ensureReady,
    required this._storage,
    this._cacheService,
    this._preferredQuality,
  });

  static const String _defaultPreferredQuality = '320k';

  final DownloadRecords _records;
  final Future<void> Function() _ensureReady;
  final DownloadStorage _storage;
  final CacheService? _cacheService;
  final String Function()? _preferredQuality;

  /// 解析 [track] 本地可直接播放的副本。
  ///
  /// 本地曲目（`sourceKey = local`）返回 null——由 `local` 音源自身解析；
  /// 只有歌词 / 封面的分项记录（无音频）不命中记录，继续回退完整缓存。
  /// [quality] 为本次播放实际选择的音质（精确命中优先）。
  Future<LocalMediaSource?> resolve(Track track, {String? quality}) async {
    if (track.id.sourceKey == kLocalSourceKey) return null;
    if (!_records.initialized) await _ensureReady();
    final record = _records.recordFor(track.id.sourceKey, track.id.id);
    if (record != null) {
      final resolved = await resolveRecord(record);
      if (resolved != null) return resolved;
    }
    final cache = _cacheService;
    if (cache == null) return null;
    for (final candidate in _qualityCandidates(track, exactQuality: quality)) {
      final cached = await cache.audioStore.hitPathForTrack(
        track,
        quality: candidate,
        fileExists: _storage.fileExists,
      );
      if (cached == null) continue;
      // 零字节文件不算可播放副本。
      if (await _storage.fileSize(cached) <= 0) continue;
      // 播放命中刷新 LRU 最近使用时间；不等待 IO，失败不阻塞取链。
      unawaited(cache.touchAudioCache(cached).catchError((Object _) {}));
      return LocalMediaSource(
        kind: LocalMediaSourceKind.cached,
        uri: Uri.file(cached),
      );
    }
    return null;
  }

  /// 解析一条已取到的下载 / 导入记录（文件存在时返回本地副本）。
  ///
  /// 供本地数据页等已持有记录的场景复用，不等待记录就绪；文件不存在或
  /// 记录没有音频时返回 null。与 [resolve] 共用同一套来源判定与 locator
  /// 规则，本地导入记录也走这里命中 `file://`。
  Future<LocalMediaSource?> resolveRecord(DownloadedTrack record) async {
    final path = record.filePath;
    if (path == null || path.isEmpty) return null;
    if (!await _storage.fileExists(path)) return null;
    return LocalMediaSource(
      kind: record.imported
          ? LocalMediaSourceKind.imported
          : LocalMediaSourceKind.downloaded,
      uri: playableUriForLocator(path),
    );
  }

  /// 缓存探测的音质顺序：显式音质 → 偏好音质 → 曲目可用音质，去重保序。
  List<String> _qualityCandidates(Track track, {String? exactQuality}) {
    final result = <String>[];
    void add(String? candidate) {
      final type = candidate ?? '';
      if (type.isNotEmpty && !result.contains(type)) result.add(type);
    }

    add(exactQuality);
    add(_pickQuality(track));
    for (final quality in track.qualities) {
      add(quality.type);
    }
    return result;
  }

  /// 偏好音质 × 曲目可用音质（与下载服务的缺省音质选择同一规则）。
  String _pickQuality(Track track) {
    final preferred = _preferredQuality?.call() ?? _defaultPreferredQuality;
    final types = [
      for (final quality in track.qualities)
        if (quality.type.isNotEmpty) quality.type,
    ];
    return pickQualityFor(types, preferred);
  }
}

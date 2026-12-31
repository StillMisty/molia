/// 下载任务执行器：单任务（完整音频 / 独立歌词 / 独立封面）的下载编排。
///
/// 为什么独立成模块：取链、缓存租约拷贝、网络流写入与进度、分项解析、
/// 调用下载事务、失败归一与通知 presenter 的 per-task 启停是单任务生命周期；
/// `DownloadService` 只负责命令入口、队列、记录读取与文件维护。本模块不持有
/// `DownloadService`，所有协作者经构造显式注入，可脱离服务单独测试。
///
/// 关键时序：
/// - 完整缓存命中先登记租约再探测并拷贝，拷贝期间持有源缓存保护，结束后
///   释放并刷新 LRU 访问时间；半成品（`.part`）不算命中，回退网络下载；
/// - 音频写入、sidecar 暂存、标签嵌入、提交清单、rename、落库与公共发布由
///   `DownloadTransaction` 收口；runner 只把字节写进它给的暂存路径；
/// - 歌词 / 封面是 best-effort，失败不阻断音频下载；独立歌词 / 封面任务
///   写失败抛 `downloadFailed`；
/// - 失败 / 取消清理由事务回滚 / 暂存清理负责，统一以 [SourceFailure] 收尾；
/// - 通知只覆盖音频任务，finally 中按 key 收尾，失败 / 取消同样不残留。
library;

import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;

import '../../data/catalog/catalog_service.dart';
import '../../data/downloads/audio_tag_writer.dart';
import '../../data/downloads/download_storage.dart';
import '../../data/http/app_dio.dart';
import '../../domain/models/download.dart';
import '../../domain/models/failure.dart';
import '../../domain/models/track.dart';
import '../artwork/artwork_cache.dart';
import '../audio_cache_store.dart';
import '../cache_service.dart';
import '../covers/cover_bytes_downloader.dart';
import '../covers/cover_image_format.dart';
import '../covers/cover_resolution.dart';
import 'download_file_layout.dart';
import 'download_notification_presenter.dart';
import 'download_public_publisher.dart';
import 'download_queue.dart';
import 'download_record_assembler.dart';
import 'download_record_store.dart';
import 'download_requests.dart' show downloadUnsupportedFailure;
import 'download_settings.dart';
import 'download_task_artifacts.dart';
import 'download_transaction.dart';

/// 下载任务执行器（`DownloadService` 持有；每任务构造产物写入器）。
class DownloadTaskExecutor {
  DownloadTaskExecutor({
    required this._catalog,
    required this._dio,
    required this._storage,
    this._cacheService,
    this._artworkCache,
    this._coverResolver,
    this._lyricsResolver,
    this._artworkResolver,
    this._settings,
    required this._layout,
    required this._assembler,
    required this._recordStore,
    required this._activeOutputs,
    required this._notifications,
    required this._publicPublisher,
    this._clock,
  }) {
    _transaction = DownloadTransaction(
      storage: _storage,
      recordStore: _recordStore,
      assembler: _assembler,
      publicPublisher: _publicPublisher,
      outputs: _activeOutputs,
    );
  }

  final CatalogService _catalog;
  final Dio _dio;
  final DownloadStorage _storage;
  final CacheService? _cacheService;
  final ArtworkCache? _artworkCache;
  final CoverResolver? _coverResolver;
  final Future<DownloadLyrics?> Function(Track track)? _lyricsResolver;
  final Future<String?> Function(Track track)? _artworkResolver;
  final DownloadSettings? _settings;
  final DownloadFileLayout _layout;
  final DownloadRecordAssembler _assembler;
  final DownloadRecordStore _recordStore;
  final DownloadOutputRegistry _activeOutputs;
  final DownloadNotificationPresenter _notifications;
  final DownloadPublicPublisher _publicPublisher;
  final int Function()? _clock;
  late final DownloadTransaction _transaction;

  final Logger _logger = Logger('molia.download_service');

  /// 运行中音频任务的 dio 取消令牌（只给网络下载用；排队取消由队列处理）。
  final Map<String, CancelToken> _tokens = {};

  /// 产物写入器需要的记录端口（记录查询 / 分项 upsert 的适配）。
  late final DownloadArtifactRecords _artifactRecords = _RunnerArtifactRecords(
    recordStore: _recordStore,
    assembler: _assembler,
  );

  /// 队列执行入口：按任务种类路由到对应编排。
  ///
  /// 失败归一为 [SourceFailure]，由队列决定保留还是移除任务。
  Future<void> run(DownloadTask task) => switch (task.kind) {
    DownloadTaskKind.audio => _runAudioTask(task),
    DownloadTaskKind.lyrics => _runLyricsTask(task),
    DownloadTaskKind.cover => _runCoverTask(task),
  };

  /// 取消运行中的音频任务（排队取消由队列处理）。
  void cancelRunning(String key) {
    _tokens[key]?.cancel();
  }

  /// 取消全部运行中任务并清空令牌表（dispose 用）。
  void cancelAll() {
    for (final token in _tokens.values) {
      token.cancel();
    }
    _tokens.clear();
  }

  /// 完整音频下载：取链 / 缓存租约拷贝 / 网络字节交给下载事务提交。
  Future<void> _runAudioTask(DownloadTask task) async {
    final track = task.track;
    final key = task.key;
    final resolvedQuality = task.quality;
    final cancelToken = CancelToken();
    _tokens[key] = cancelToken;
    if (task.batchIndex != null && task.batchTotal != null) {
      _notifications.enterBatch(
        index: task.batchIndex!,
        key: key,
        track: track,
      );
    } else {
      _notifications.startTask(key, track);
    }

    AudioCacheHit? cachedHit;
    try {
      final root = await _requireRoot();
      // 1) 缓存优先：完整缓存文件直接拷贝，不触网。先登记租约再探测命中，
      //    避免并发清缓存 / 淘汰在探测与拷贝之间删掉源文件。
      cachedHit = await _completeAudioCachePathLeased(track, resolvedQuality);
      late final String base;
      late final String filePath;
      late final Future<void> Function(String stagedAudioPath) writeAudio;
      int? partTotal;

      if (cachedHit != null) {
        final hit = cachedHit;
        final extension = DownloadFileLayout.extensionForTrack(
          track,
          resolvedQuality,
        );
        base = await _audioBaseName(root, track, extension);
        filePath = DownloadFileLayout.audioPath(root, base, extension);
        writeAudio = (stagedAudioPath) async {
          try {
            _logger.info('音频缓存命中，直接拷贝: ${hit.path}');
            await _storage.copyFile(hit.path, stagedAudioPath);
            await _cacheService?.touchAudioCache(hit.path);
          } finally {
            hit.lease.release();
          }
        };
      } else {
        // 2) 网络下载（扩展名优先取 URL 后缀，回退音质推断）。
        final stream = await _catalog.resolve(
          track,
          quality: resolvedQuality.isEmpty
              ? null
              : AudioQuality(type: resolvedQuality),
        );
        final url = stream.uri;
        if (url.scheme != 'http' && url.scheme != 'https') {
          throw const SourceFailure(
            kind: FailureKind.unsupported,
            message: '取到的播放地址不是网络直链',
            l10nKey: 'downloadUnsupported',
          );
        }
        final extension = DownloadFileLayout.extensionFor(url, resolvedQuality);
        base = await _audioBaseName(root, track, extension);
        filePath = DownloadFileLayout.audioPath(root, base, extension);
        writeAudio = (stagedAudioPath) async {
          final response = await _dio.get<ResponseBody>(
            url.toString(),
            options: Options(
              responseType: ResponseType.stream,
              headers: stream.headers,
            ),
            cancelToken: cancelToken,
          );
          final status = response.statusCode ?? 0;
          if (status < 200 || status >= 300) {
            throw SourceFailure(
              kind: FailureKind.network,
              message: 'HTTP $status',
              l10nKey: 'downloadFailed',
              retryable: true,
            );
          }
          final total = int.tryParse(
            response.headers.value(Headers.contentLengthHeader) ?? '',
          );
          partTotal = total;
          await _storage.writeStream(
            stagedAudioPath,
            streamBody(response).stream,
            total: total,
            onProgress: (received, expected) =>
                _updateProgress(task, received, expected),
          );
        };
      }

      final record = await _transaction.run(
        input: DownloadTransactionInput(
          track: track,
          quality: resolvedQuality,
          root: root,
          base: base,
          filePath: filePath,
          embedTags: _settings?.embedTags ?? true,
        ),
        writeAudio: writeAudio,
        resolveArtifacts: () async => DownloadResolvedArtifacts(
          lyrics: task.includeLyrics ? await _resolveLyrics(track) : null,
          cover: task.includeCover ? await _resolveCover(track) : null,
        ),
        isCancelled: () => cancelToken.isCancelled,
      );
      _updateProgress(task, record.sizeBytes, partTotal);
      _logger.info('下载完成: $key -> $filePath (${record.sizeLabel})');
    } catch (e) {
      if ((e is DioException && CancelToken.isCancel(e)) ||
          cancelToken.isCancelled) {
        throw downloadCancelledFailure;
      }
      if (e is SourceFailure) rethrow;
      throw SourceFailure.from(e);
    } finally {
      cachedHit?.lease.release();
      _tokens.remove(key);
      // 批量中的当前曲目由批量通知统一表达（presenter 内部按 key 抑制）。
      _notifications.stopTask(key);
    }
  }

  /// 单独下载歌词：与音频共用同一条队列，避免分项记录写库与音频下载并发覆盖。
  Future<void> _runLyricsTask(DownloadTask task) async {
    final track = task.track;
    final artifacts = _newArtifacts();
    try {
      final root = await _requireRoot();
      final lyrics = await _resolveLyrics(track);
      if (lyrics == null || lyrics.lyric.trim().isEmpty) {
        throw const SourceFailure(
          kind: FailureKind.unsupported,
          message: '未找到歌词',
          l10nKey: 'downloadNoLyrics',
        );
      }
      await artifacts.saveLyricsPart(track, root: root, lyrics: lyrics);
    } finally {
      artifacts.close();
    }
  }

  /// 单独下载封面：与音频共用同一条队列。
  Future<void> _runCoverTask(DownloadTask task) async {
    final track = task.track;
    final artifacts = _newArtifacts();
    try {
      final root = await _requireRoot();
      final cover = await _resolveCover(track);
      if (cover == null) {
        throw const SourceFailure(
          kind: FailureKind.unsupported,
          message: '没有封面',
          l10nKey: 'downloadNoArtwork',
        );
      }
      await artifacts.saveCoverPart(track, root: root, cover: cover);
    } finally {
      artifacts.close();
    }
  }

  /// 单个任务的产物写入器：活跃输出 / 布局 / 记录 / 标签端口显式注入。
  DownloadTaskArtifacts _newArtifacts() => DownloadTaskArtifacts(
    outputs: _activeOutputs,
    layout: _layout,
    records: _artifactRecords,
    embedTags: _embedTagsFromFiles,
  );

  Future<String> _requireRoot() async {
    final root = await _storage.downloadsRoot();
    if (root == null) throw downloadUnsupportedFailure;
    return root;
  }

  /// 已有音频时把（sidecar 里的）歌词 / 封面补写进标签。
  Future<void> _embedTagsFromFiles(Track track) async {
    if (!(_settings?.embedTags ?? true)) return;
    final record = _recordStore.records.recordForTrack(track);
    final audioPath = record?.filePath;
    if (record == null || audioPath == null) return;
    String? lyrics;
    final lyricPath = record.lyricPath;
    if (lyricPath != null) lyrics = await _storage.readString(lyricPath);
    Uint8List? coverBytes;
    final coverPath = record.coverPath;
    if (coverPath != null) coverBytes = await _storage.readBytes(coverPath);
    await embedDownloadTags(
      storage: _storage,
      filePath: audioPath,
      title: record.title,
      artist: record.artist,
      album: record.album,
      lyrics: lyrics,
      coverBytes: coverBytes,
      coverMimeType: _mimeTypeForPath(coverPath ?? ''),
    );
  }

  /// 先登记租约再探测完整缓存（下载拷贝用）：命中返回 `path + lease`，
  /// 调用方拷贝结束后释放；未命中 / 仍在写入时由 `AudioCacheStore` 释放租约。
  Future<AudioCacheHit?> _completeAudioCachePathLeased(
    Track track,
    String quality,
  ) async {
    final cache = _cacheService;
    if (cache == null) return null;
    return cache.audioStore.leaseHitPathForTrack(
      track,
      quality: quality,
      fileExists: _storage.fileExists,
    );
  }

  Future<DownloadLyrics?> _resolveLyrics(Track track) async {
    final resolver = _lyricsResolver;
    if (resolver == null) return null;
    try {
      final lyrics = await resolver(track);
      if (lyrics == null || lyrics.lyric.trim().isEmpty) return null;
      return lyrics;
    } catch (e) {
      _logger.warning('取词失败: $e');
      return null;
    }
  }

  /// 封面字节：自定义封面优先；否则曲目主图 + 降级链先查缓存，未命中再
  /// 取图并回填缓存。全局默认封面不参与下载（它只是展示占位）：
  /// [CoverResolver.realOf] 永远不会返回默认封面。
  Future<DownloadResolvedCover?> _resolveCover(Track track) async {
    final covers = _coverResolver;
    final real = covers?.realOf(track);
    if (covers != null && real?.isCustom == true) {
      try {
        final bytes = await covers.readCustomCoverBytes(track);
        if (bytes != null && bytes.isNotEmpty) {
          return DownloadResolvedCover(
            bytes: bytes,
            url: null,
            mimeType: CoverImageFormats.detect(bytes)?.mimeType ?? 'image/jpeg',
          );
        }
      } catch (e) {
        _logger.warning('读取自定义封面失败: $e');
      }
    }
    final artwork = track.artwork;
    // 真实封面只可能是自定义 / 原始；自定义字节读取失败时回到原始封面链，
    // 不把自定义文件地址当网络图去下载。
    final urls = <String>{
      if (real?.isOriginal == true) real!.url!,
      if (artwork != null) artwork.uri.toString(),
      if (artwork != null)
        for (final fallback in artwork.fallbacks) fallback.toString(),
    }.where((url) => url.isNotEmpty).toList();
    final cache = _artworkCache;
    if (cache != null) {
      for (final url in urls) {
        final bytes = await cache.bytesOf(url);
        if (bytes != null && bytes.isNotEmpty) {
          return DownloadResolvedCover(
            bytes: bytes,
            url: url,
            mimeType: _mimeTypeForPath(url),
          );
        }
      }
    }
    final resolver = _artworkResolver;
    if (resolver == null) return null;
    String? url;
    try {
      url = await resolver(track);
    } catch (e) {
      _logger.warning('取图失败: $e');
      return null;
    }
    final effective = (url == null || url.isEmpty) ? null : url;
    if (effective == null) {
      // 没有新图可取：回退到曲目自带的封面地址（可能仍是网络图）。
      if (urls.isEmpty) return null;
      return _downloadCoverBytes(urls.first);
    }
    return _downloadCoverBytes(effective);
  }

  Future<DownloadResolvedCover?> _downloadCoverBytes(String url) async {
    final bytes = await downloadCoverBytes(_dio, url, cache: _artworkCache);
    if (bytes == null) return null;
    return DownloadResolvedCover(
      bytes: bytes,
      url: url,
      mimeType: _mimeTypeForPath(url),
    );
  }

  int _nowMs() => _clock?.call() ?? DateTime.now().millisecondsSinceEpoch;

  /// 进度双通道：系统通知逐分片上报（presenter 自己 500ms 节流）；UI 进度
  /// 只进任务自身并做 100ms 合并——队列与服务都不在进度时通知。
  void _updateProgress(DownloadTask task, int received, int? total) {
    _notifications.reportProgress(task.key, received, total);
    task.reportProgress(received, total, nowMs: _nowMs());
  }

  /// 音频唯一基名：磁盘与下载记录双重查重（命名 / 放置模块）。
  ///
  /// 除音频路径外，其它曲目仅歌词 / 封面记录占用的 sidecar 基名也要保留，
  /// 避免同名曲目覆盖 / 连带删除；当前曲目自己的既有分项允许沿用同基名。
  Future<String> _audioBaseName(String root, Track track, String extension) =>
      _layout.uniqueBaseName(
        root: root,
        desiredBase: _layout.baseNameFor(track),
        extension: extension,
        reservedPaths: [
          for (final record in _recordStore.records.downloads) ...[
            record.filePath,
            if (record.originSourceKey != track.id.sourceKey ||
                record.originSongId != track.id.id) ...[
              record.lyricPath,
              record.coverPath,
            ],
          ],
        ],
      );

  static String _mimeTypeForPath(String path) {
    final ext = p.extension(path).toLowerCase().replaceFirst('.', '');
    return switch (ext) {
      'png' => 'image/png',
      'webp' => 'image/webp',
      'gif' => 'image/gif',
      'bmp' => 'image/bmp',
      _ => 'image/jpeg',
    };
  }
}

/// 记录端口的执行器侧适配：产物写入器只经接口查询记录 / 做分项 upsert。
class _RunnerArtifactRecords implements DownloadArtifactRecords {
  _RunnerArtifactRecords({
    required this._recordStore,
    required this._assembler,
  });

  final DownloadRecordStore _recordStore;
  final DownloadRecordAssembler _assembler;

  @override
  DownloadedTrack? recordForTrack(Track track) =>
      _recordStore.records.recordForTrack(track);

  @override
  Future<void> upsertPart(
    Track track, {
    String? lyricPath,
    String? coverPath,
  }) async {
    final existing = _recordStore.records.recordFor(
      track.id.sourceKey,
      track.id.id,
    );
    final record = _assembler.forPartialDownload(
      track,
      existing: existing,
      lyricPath: lyricPath,
      coverPath: coverPath,
    );
    await _recordStore.save(record);
  }
}

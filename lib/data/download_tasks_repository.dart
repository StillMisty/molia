/// 设备本地下载任务意图仓库（drift `download_tasks` 表）。
///
/// 只做行 ↔ 领域模型映射与单条读写；轨迹快照编码为 JSON 文本（含源脚本
/// `payload` 原样字段），损坏行逐条跳过、不阻断其它行恢复。该表不参与同步、
/// 同步日志、全库最大戳扫描与完整备份。
library;

import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:logging/logging.dart';

import '../domain/models/download_task_intent.dart';
import '../domain/models/track.dart';
import '../domain/ports/download_task_store.dart';
import 'molia_database.dart';

class DownloadTasksRepository implements DownloadTaskStore {
  /// [databaseProvider] 仅测试注入（内存 drift 库）；生产走
  /// [MoliaDatabase.instance]。
  DownloadTasksRepository({MoliaDatabase Function()? databaseProvider})
    : _databaseProvider = databaseProvider ?? (() => MoliaDatabase.instance);

  final MoliaDatabase Function() _databaseProvider;
  final Logger _logger = Logger('molia.download_tasks_repository');

  MoliaDatabase get _db => _databaseProvider();

  @override
  Future<List<DownloadTaskIntent>> loadAll() async {
    final rows =
        await (_db.select(_db.downloadTasks)..orderBy([
              (t) => OrderingTerm.asc(t.updatedAt),
              (t) => OrderingTerm.asc(t.key),
            ]))
            .get();
    final result = <DownloadTaskIntent>[];
    for (final row in rows) {
      final intent = _fromRow(row);
      if (intent != null) result.add(intent);
    }
    return result;
  }

  @override
  Future<void> upsert(DownloadTaskIntent intent) async {
    await _db
        .into(_db.downloadTasks)
        .insert(
          DownloadTasksCompanion.insert(
            key: intent.key,
            kind: intent.kind.name,
            trackJson: jsonEncode(_trackToJson(intent.track)),
            quality: Value(intent.quality),
            includeLyrics: Value(intent.includeLyrics),
            includeCover: Value(intent.includeCover),
            status: intent.status.name,
            updatedAt: Value(intent.updatedAt),
          ),
          mode: InsertMode.insertOrReplace,
        );
  }

  @override
  Future<void> remove(String key) async {
    await (_db.delete(_db.downloadTasks)..where((t) => t.key.equals(key))).go();
  }

  DownloadTaskIntent? _fromRow(DownloadTaskRow row) {
    try {
      if (row.key.isEmpty) return null;
      final kind = DownloadTaskIntentKind.values.byName(row.kind);
      final status = DownloadTaskIntentStatus.values.byName(row.status);
      final decoded = jsonDecode(row.trackJson);
      if (decoded is! Map) return null;
      final track = _trackFromJson(decoded.cast<String, dynamic>());
      if (track.id.sourceKey.isEmpty || track.id.id.isEmpty) return null;
      return DownloadTaskIntent(
        key: row.key,
        kind: kind,
        track: track,
        quality: row.quality,
        includeLyrics: row.includeLyrics,
        includeCover: row.includeCover,
        status: status,
        updatedAt: row.updatedAt,
      );
    } catch (e) {
      _logger.warning('跳过损坏的下载任务记录 ${row.key}: $e');
      return null;
    }
  }

  static Map<String, dynamic> _trackToJson(Track track) => {
    'sourceKey': track.id.sourceKey,
    'id': track.id.id,
    'title': track.title,
    'artists': [
      for (final artist in track.artists)
        {'name': artist.name, if (artist.id != null) 'id': artist.id},
    ],
    'album': track.album,
    'durationMs': track.duration?.inMilliseconds,
    'artwork': track.artwork == null
        ? null
        : {
            'uri': track.artwork!.uri.toString(),
            'fallbacks': [
              for (final fallback in track.artwork!.fallbacks)
                fallback.toString(),
            ],
          },
    'origin': track.origin.name,
    'qualities': [
      for (final quality in track.qualities)
        {
          'type': quality.type,
          if (quality.size != null) 'size': quality.size,
          if (quality.hash != null) 'hash': quality.hash,
          if (quality.container != null) 'container': quality.container,
        },
    ],
    'payload': track.payload,
    'platformPageUrl': track.platformPageUrl,
    'platformAlbumId': track.platformAlbumId,
  };

  static Track _trackFromJson(Map<String, dynamic> json) {
    final artistsJson = json['artists'];
    final qualitiesJson = json['qualities'];
    final artworkJson = json['artwork'];
    final durationMs = json['durationMs'];
    final payload = json['payload'];
    final originName = json['origin'] as String?;
    return Track(
      id: TrackId(
        json['sourceKey'] as String? ?? '',
        json['id'] as String? ?? '',
      ),
      title: json['title'] as String? ?? '',
      artists: [
        if (artistsJson is List)
          for (final artist in artistsJson)
            if (artist is Map)
              Artist(
                name: artist['name'] as String? ?? '',
                id: artist['id'] as String?,
              ),
      ],
      album: json['album'] as String?,
      duration: durationMs is num
          ? Duration(milliseconds: durationMs.toInt())
          : null,
      artwork: _artworkFromJson(artworkJson),
      origin: TrackOrigin.values.firstWhere(
        (origin) => origin.name == originName,
        orElse: () => TrackOrigin.lx,
      ),
      qualities: [
        if (qualitiesJson is List)
          for (final quality in qualitiesJson)
            if (quality is Map)
              AudioQuality(
                type: quality['type'] as String? ?? '',
                size: quality['size'] as String?,
                hash: quality['hash'] as String?,
                container: quality['container'] as String?,
              ),
      ],
      payload: payload is Map
          ? Map<String, Object?>.from(payload)
          : const <String, Object?>{},
      platformPageUrl: json['platformPageUrl'] as String?,
      platformAlbumId: json['platformAlbumId'] as String?,
    );
  }

  static Artwork? _artworkFromJson(Object? raw) {
    if (raw is Map) {
      final uri = raw['uri'] as String?;
      if (uri == null || uri.isEmpty) return null;
      final fallbacks = raw['fallbacks'];
      return Artwork(
        uri: Uri.parse(uri),
        fallbacks: [
          if (fallbacks is List)
            for (final fallback in fallbacks)
              if (fallback is String && fallback.isNotEmpty)
                Uri.parse(fallback),
        ],
      );
    }
    if (raw is String && raw.isNotEmpty) {
      return Artwork(uri: Uri.parse(raw));
    }
    return null;
  }
}

/// 播放会话载荷的纯编解码 / 哈希（可在 worker isolate 中执行）。
///
/// 为什么单独成文件：会话 JSON 含整份队列（大队列下 MB 级），编解码、队列
/// 指纹与整份 `jsonEncode` 都必须在后台 isolate 完成；这里只依赖领域模型与
/// 纯 Dart 库，闭包不捕获 store / provider / logger。
library;

import 'dart:convert';
import 'dart:isolate';

import 'package:crypto/crypto.dart';

import '../domain/models/download.dart' show kLocalSourceKey;
import '../domain/models/track.dart';

/// 会话 payload 解码结果（启动快照 / 数据库读取共用）。
///
/// [error] 非空表示 payload 损坏：调用方记日志并按无会话处理。
typedef DecodedPlaybackSessionSnapshot = ({
  bool handled,
  Map<String, dynamic>? raw,
  String? queueHash,
  String? error,
});

Map<String, dynamic> playbackSessionTrackToJson(Track track) => {
  'sourceKey': track.id.sourceKey,
  'id': track.id.id,
  'title': track.title,
  'artists': [
    for (final artist in track.artists)
      {'name': artist.name, if (artist.id != null) 'id': artist.id},
  ],
  'album': track.album,
  'durationMs': track.duration?.inMilliseconds,
  'artwork': track.artwork?.uri.toString(),
  'origin': track.origin.name,
  'platformPageUrl': track.platformPageUrl,
  'platformAlbumId': track.platformAlbumId,
  'qualities': [
    for (final quality in track.qualities)
      {
        'type': quality.type,
        'size': quality.size,
        'hash': quality.hash,
        if (quality.container != null) 'container': quality.container,
      },
  ],
  'payload': track.payload,
};

Track playbackSessionTrackFromJson(Map<String, dynamic> json) {
  final artistsJson = json['artists'];
  final qualitiesJson = json['qualities'];
  final artworkUrl = json['artwork'] as String?;
  final durationMs = json['durationMs'];
  final payload = json['payload'];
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
    artwork: artworkUrl != null && artworkUrl.isNotEmpty
        ? Artwork(uri: Uri.parse(artworkUrl))
        : null,
    origin: TrackOrigin.values.firstWhere(
      (origin) => origin.name == json['origin'],
      orElse: () => TrackOrigin.lx,
    ),
    platformPageUrl: json['platformPageUrl'] as String?,
    platformAlbumId: json['platformAlbumId'] as String?,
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
    payload: payload is Map ? payload.cast<String, Object?>() : const {},
  );
}

/// 过滤会话里的本地下载曲目（`sourceKey = local`），并按删除数校正下标。
///
/// 无本地曲目时返回原 map；过滤后没有剩余曲目时返回 null（无可同步会话）。
Map<String, dynamic>? withoutLocalPlaybackSessionTracks(
  Map<String, dynamic> raw,
) {
  final tracks = raw['tracks'];
  if (tracks is! List) return raw;
  final index = (raw['index'] as num?)?.toInt() ?? 0;
  final kept = <Object?>[];
  var removedBeforeIndex = 0;
  for (var i = 0; i < tracks.length; i++) {
    final track = tracks[i];
    if (isLocalPlaybackSessionTrack(track)) {
      if (i < index) removedBeforeIndex++;
      continue;
    }
    kept.add(track);
  }
  if (kept.length == tracks.length) return raw;
  if (kept.isEmpty) return null;
  return {
    ...raw,
    'tracks': kept,
    'index': (index - removedBeforeIndex).clamp(0, kept.length - 1),
  };
}

bool isLocalPlaybackSessionTrack(Object? track) =>
    track is Map && track['sourceKey'] == kLocalSourceKey;

/// 队列哈希：过滤掉本地下载曲目后，按身份 + 展示字段做 canonical 编码。
///
/// 为什么不直接 `jsonEncode(track)`：JSON map 的键序取决于来源（本地
/// store / 远端记录 / 旧版本），同一队列在发送端与接收端可能得到不同字节。
/// 只取 `sourceKey` / `id` / `title` / `artists`：前两者是曲目身份，后两者
/// 用于发现同 id 的元数据变化；不取 `payload` / `qualities`——直链和逐曲
/// 元数据会在取链时刷新，纳入哈希会让每次刷新都退化成整份队列重发。
/// 字段用长度前缀编码，避免标题里的分隔符造成拼接歧义。
String playbackSessionQueueHash(Map<String, dynamic> raw) {
  final filtered = withoutLocalPlaybackSessionTracks(raw);
  return playbackSessionQueueHashOfTracks(filtered?['tracks']);
}

String playbackSessionQueueHashOfTracks(Object? tracks) {
  final canonical = StringBuffer();
  if (tracks is! List) {
    canonical.write('no-tracks');
  } else {
    canonical
      ..write('tracks:')
      ..write(tracks.length)
      ..write(';');
    for (final track in tracks) {
      final map = track is Map ? track : const <Object?, Object?>{};
      _writeHashField(canonical, map['sourceKey']);
      _writeHashField(canonical, map['id']);
      _writeHashField(canonical, map['title']);
      final artists = map['artists'];
      final names = <String>[
        if (artists is List)
          for (final artist in artists)
            if (artist is Map && artist['name'] is String)
              artist['name'] as String,
      ];
      canonical
        ..write(names.length)
        ..write(';');
      for (final name in names) {
        _writeHashField(canonical, name);
      }
    }
  }
  return sha256.convert(utf8.encode(canonical.toString())).toString();
}

void _writeHashField(StringBuffer out, Object? value) {
  final text = value is String ? value : '';
  out
    ..write(text.length)
    ..write(':')
    ..write(text)
    ..write(';');
}

/// 生成整份会话 JSON 与队列哈希（纯函数；在 worker isolate 内运行）。
({String json, String queueHash}) encodePlaybackSessionPayload({
  required int savedAt,
  required int index,
  required int positionMs,
  required String mode,
  required Map<String, Object?>? context,
  required List<Track> tracks,
}) {
  final tracksJson = [
    for (final track in tracks) playbackSessionTrackToJson(track),
  ];
  final payload = <String, dynamic>{
    'v': 1,
    'index': index,
    'positionMs': positionMs,
    'mode': mode,
    'context': context,
    'tracks': tracksJson,
    'savedAt': savedAt,
  };
  return (
    json: jsonEncode(payload),
    queueHash: playbackSessionQueueHash(payload),
  );
}

Future<({String json, String queueHash})>
encodePlaybackSessionPayloadInIsolate({
  required int savedAt,
  required int index,
  required int positionMs,
  required String mode,
  required Map<String, Object?>? context,
  required List<Track> tracks,
}) {
  return Isolate.run(
    () => encodePlaybackSessionPayload(
      savedAt: savedAt,
      index: index,
      positionMs: positionMs,
      mode: mode,
      context: context,
      tracks: tracks,
    ),
  );
}

Future<String> encodePlaybackSessionRawJsonInIsolate(Map<String, dynamic> raw) {
  return Isolate.run(() => jsonEncode(raw));
}

Future<String> encodePlaybackSessionDataJsonInIsolate(Object? data) {
  return Isolate.run(() => jsonEncode(data));
}

Future<String> playbackSessionQueueHashInIsolate(Map<String, dynamic> raw) {
  return Isolate.run(() => playbackSessionQueueHash(raw));
}

Future<String> playbackSessionQueueHashOfTracksInIsolate(Object? tracks) {
  return Isolate.run(() => playbackSessionQueueHashOfTracks(tracks));
}

/// 解析启动 / 读取快照并合并 cursor。
///
/// 输入格式：`[handled, payloadJson, updatedAt, cursorIndex, positionMs,
/// savedAt]`（与 `_readStartupDecodedFile` 及数据库读取一致）。纯函数：
/// 在 isolate 内完成整份 `jsonDecode`、cursor 合并与队列哈希。
DecodedPlaybackSessionSnapshot decodePlaybackSessionSnapshot(
  List<Object?> snapshot,
) {
  if (snapshot.isEmpty || snapshot[0] != true) {
    return (handled: false, raw: null, queueHash: null, error: null);
  }
  final jsonText = snapshot[1];
  if (jsonText is! String || jsonText.isEmpty) {
    return (handled: true, raw: null, queueHash: null, error: null);
  }
  final Object? decoded;
  try {
    decoded = jsonDecode(jsonText);
  } catch (e) {
    return (
      handled: true,
      raw: null,
      queueHash: null,
      error: '播放会话 payload 损坏，按无会话处理：$e',
    );
  }
  if (decoded is! Map) {
    return (handled: true, raw: null, queueHash: null, error: null);
  }
  final map = decoded.cast<String, dynamic>();
  final cursorIndex = snapshot[3] as num?;
  if (cursorIndex != null) {
    final updatedAt = (snapshot[2] as num?)?.toInt() ?? 0;
    final contentSavedAt = (map['savedAt'] as num?)?.toInt() ?? updatedAt;
    final savedAt = (snapshot[5] as num?)?.toInt() ?? 0;
    if (savedAt >= contentSavedAt) {
      map['index'] = cursorIndex.toInt();
      map['positionMs'] = (snapshot[4] as num?)?.toInt() ?? 0;
      map['savedAt'] = savedAt;
    }
  }
  return (
    handled: true,
    raw: map,
    queueHash: playbackSessionQueueHash(map),
    error: null,
  );
}

Future<DecodedPlaybackSessionSnapshot> decodePlaybackSessionSnapshotInIsolate(
  List<Object?> snapshot,
) {
  return Isolate.run(() => decodePlaybackSessionSnapshot(snapshot));
}

/// 系统媒体会话的纯映射：歌词覆盖与曲目元数据（不依赖 handler 状态）。
library;

import 'package:flutter_media_session/flutter_media_session.dart';

import '../services/lyrics_display/media_lyric_composer.dart';
import '../sources/source_track.dart';

/// 应用歌词元数据覆盖（纯函数，便于单测）：null 字段保持原值。
///
/// `flutter_media_session` 的 [MediaMetadata] 没有 `displaySubtitle` 字段；
/// 歌词副标题覆盖（[LyricMetadataOverride.displaySubtitle]）在此忽略——
/// 它只用于 Android 通知的副标题，标题 / 歌手 / 专辑覆盖不受影响。
MediaMetadata applyLyricMetadataOverride(
  MediaMetadata metadata,
  LyricMetadataOverride? override,
) {
  if (override == null || override.isEmpty) return metadata;
  return MediaMetadata(
    title: override.title ?? metadata.title,
    artist: override.artist ?? metadata.artist,
    album: override.album ?? metadata.album,
    artworkUri: metadata.artworkUri,
    duration: metadata.duration,
  );
}

/// 构造系统媒体会话用的 [MediaMetadata]（纯函数，便于单测）。
///
/// [artworkUri] 由调用方决定（远程 URL 兜底或本地文件 URI / Windows 路径）；
/// 省流模式传 null。[unknownArtist] 是注入的 l10n 回退文案（不硬编码中文）。
MediaMetadata mediaMetadataForTrack(
  SourceTrack track, {
  required Duration? duration,
  required String? artworkUri,
  required String unknownArtist,
}) {
  return MediaMetadata(
    title: track.title,
    artist: track.artist.isEmpty ? unknownArtist : track.artist,
    album: track.album.isEmpty ? null : track.album,
    duration: duration,
    artworkUri: artworkUri,
  );
}

/// 解析封面地址为媒体元数据封面 URI。
///
/// 空串 / 无 scheme 返回 null；`//host/path` 这类协议相对地址按 https 补全。
Uri? parseArtUri(String? url) {
  if (url == null || url.isEmpty) return null;
  final normalized = url.startsWith('//') ? 'https:$url' : url;
  final uri = Uri.tryParse(normalized);
  if (uri == null || !uri.hasScheme) return null;
  return uri;
}

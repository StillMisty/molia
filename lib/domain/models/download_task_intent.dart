/// 下载任务意图（设备本地持久化）：重启后恢复为可手动恢复的暂停任务。
///
/// 只保存任务意图与曲目自包含快照（含 raw/payload），**不保存**取链得到的
/// 签名直链与已下载字节偏移：重启后从暂停态恢复时重新取链，平台链接过期也
/// 可重试。该模型属于设备本地派生数据，不参与跨设备同步、同步日志与备份。
library;

import 'track.dart';

/// 持久化任务种类（与 `DownloadTaskKind` 同构）。
enum DownloadTaskIntentKind { audio, lyrics, cover }

/// 持久化任务状态。
enum DownloadTaskIntentStatus { queued, running, paused, failed }

/// 一条待恢复的下载任务意图。
class DownloadTaskIntent {
  const DownloadTaskIntent({
    required this.key,
    required this.kind,
    required this.track,
    required this.quality,
    this.includeLyrics = true,
    this.includeCover = true,
    required this.status,
    this.updatedAt = 0,
  });

  /// 任务键（音频 = `track.id.uri`；分项 = `<uri>#lyrics` / `<uri>#cover`）。
  final String key;

  final DownloadTaskIntentKind kind;

  /// 自包含曲目快照（含 payload，离线也能恢复重试）。
  final Track track;

  /// 本次下载音质（分项为空串）。
  final String quality;

  final bool includeLyrics;
  final bool includeCover;
  final DownloadTaskIntentStatus status;

  /// 最近一次状态变化时间（毫秒；恢复排序用）。
  final int updatedAt;

  DownloadTaskIntent copyWith({
    DownloadTaskIntentKind? kind,
    Track? track,
    String? quality,
    bool? includeLyrics,
    bool? includeCover,
    DownloadTaskIntentStatus? status,
    int? updatedAt,
  }) => DownloadTaskIntent(
    key: key,
    kind: kind ?? this.kind,
    track: track ?? this.track,
    quality: quality ?? this.quality,
    includeLyrics: includeLyrics ?? this.includeLyrics,
    includeCover: includeCover ?? this.includeCover,
    status: status ?? this.status,
    updatedAt: updatedAt ?? this.updatedAt,
  );

  @override
  bool operator ==(Object other) =>
      other is DownloadTaskIntent &&
      other.key == key &&
      other.kind == kind &&
      other.track == track &&
      other.quality == quality &&
      other.includeLyrics == includeLyrics &&
      other.includeCover == includeCover &&
      other.status == status &&
      other.updatedAt == updatedAt;

  @override
  int get hashCode => Object.hash(
    key,
    kind,
    track,
    quality,
    includeLyrics,
    includeCover,
    status,
    updatedAt,
  );

  @override
  String toString() => 'DownloadTaskIntent($key, ${kind.name}, ${status.name})';
}

/// 资料库同步批量应用的内存行状态（预读快照 / LWW 比较 / 脏标记）。
library;

import 'package:drift/drift.dart';

import '../../domain/models/device_sync.dart';
import '../molia_database.dart';

/// 同步应用时的内存墓碑状态（LWW 比较用）。
class LibrarySyncTombstoneState {
  const LibrarySyncTombstoneState({
    required this.category,
    required this.key,
    required this.version,
    required this.deletedAt,
  });

  factory LibrarySyncTombstoneState.fromRow(Map<String, Object?> data) =>
      LibrarySyncTombstoneState(
        category: data['category'] as String? ?? '',
        key: data['key'] as String? ?? '',
        version: SyncVersion(
          physical: (data['versionPhysical'] as num?)?.toInt() ?? 0,
          counter: (data['versionCounter'] as num?)?.toInt() ?? 0,
          deviceId: data['deviceId'] as String? ?? '',
        ),
        deletedAt: (data['deletedAt'] as num?)?.toInt() ?? 0,
      );

  final String category;
  final String key;
  final SyncVersion version;
  final int deletedAt;
}

/// 同步应用时的内存播放历史行状态。
class LibrarySyncHistoryState {
  const LibrarySyncHistoryState({
    required this.sourceKey,
    required this.songId,
    required this.title,
    required this.artist,
    required this.album,
    required this.coverUrl,
    required this.durationMs,
    required this.raw,
    required this.playedAt,
    required this.versionPhysical,
    required this.versionCounter,
    required this.deviceId,
  });

  factory LibrarySyncHistoryState.fromRow(Map<String, Object?> data) =>
      LibrarySyncHistoryState(
        sourceKey: data['sourceKey'] as String? ?? '',
        songId: data['songId'] as String? ?? '',
        title: data['title'] as String? ?? '',
        artist: data['artist'] as String? ?? '',
        album: data['album'] as String? ?? '',
        coverUrl: data['coverUrl'] as String?,
        durationMs: (data['durationMs'] as num?)?.toInt(),
        raw: data['raw'] as String? ?? '{}',
        playedAt: (data['playedAt'] as num?)?.toInt() ?? 0,
        versionPhysical: (data['versionPhysical'] as num?)?.toInt() ?? 0,
        versionCounter: (data['versionCounter'] as num?)?.toInt() ?? 0,
        deviceId: data['deviceId'] as String? ?? '',
      );

  factory LibrarySyncHistoryState.fromRecord(PlayHistorySyncRecord entry) =>
      LibrarySyncHistoryState(
        sourceKey: entry.sourceKey,
        songId: entry.songId,
        title: entry.title,
        artist: entry.artist,
        album: entry.album,
        coverUrl: entry.coverUrl,
        durationMs: entry.durationMs,
        raw: entry.raw,
        playedAt: entry.playedAt,
        versionPhysical: entry.version.physical,
        versionCounter: entry.version.counter,
        deviceId: entry.version.deviceId,
      );

  final String sourceKey;
  final String songId;
  final String title;
  final String artist;
  final String album;
  final String? coverUrl;
  final int? durationMs;
  final String raw;
  final int playedAt;
  final int versionPhysical;
  final int versionCounter;
  final String deviceId;

  SyncVersion get version => SyncVersion(
    physical: versionPhysical,
    counter: versionCounter,
    deviceId: deviceId,
  );

  bool matches(PlayHistorySyncRecord entry) =>
      title == entry.title &&
      artist == entry.artist &&
      album == entry.album &&
      coverUrl == entry.coverUrl &&
      durationMs == entry.durationMs &&
      raw == entry.raw &&
      playedAt == entry.playedAt;
}

/// 同步应用时的内存列表头状态。
class LibrarySyncPlaylistState {
  LibrarySyncPlaylistState({
    required this.id,
    required this.syncId,
    required this.name,
    required this.description,
    required this.folder,
    required this.coverKey,
    required this.createdAt,
    required this.versionPhysical,
    required this.versionCounter,
    required this.deviceId,
    required this.isNew,
  }) : changed = false;

  factory LibrarySyncPlaylistState.fromRow(Playlist row) =>
      LibrarySyncPlaylistState(
        id: row.id,
        syncId: row.syncId ?? '',
        name: row.name,
        description: row.description,
        folder: row.folder,
        coverKey: row.coverKey,
        createdAt: row.createdAt,
        versionPhysical: row.versionPhysical,
        versionCounter: row.versionCounter,
        deviceId: row.deviceId,
        isNew: false,
      );

  factory LibrarySyncPlaylistState.fresh({
    required int id,
    required String syncId,
    required String name,
    required String description,
    required String folder,
    required String? coverKey,
    required int createdAt,
    required SyncVersion version,
  }) => LibrarySyncPlaylistState(
    id: id,
    syncId: syncId,
    name: name,
    description: description,
    folder: folder,
    coverKey: coverKey,
    createdAt: createdAt,
    versionPhysical: version.physical,
    versionCounter: version.counter,
    deviceId: version.deviceId,
    isNew: true,
  );

  int id;
  final String syncId;
  String name;
  String description;
  String folder;
  String? coverKey;
  final int createdAt;
  int versionPhysical;
  int versionCounter;
  String deviceId;
  final bool isNew;
  bool changed;

  SyncVersion get version => SyncVersion(
    physical: versionPhysical,
    counter: versionCounter,
    deviceId: deviceId,
  );

  bool matches(
    PlaylistSyncRecord record,
    String syncId,
    String normalizedFolder,
  ) =>
      name == record.name &&
      createdAt == record.createdAt &&
      description == record.description &&
      folder == normalizedFolder &&
      coverKey == record.coverKey &&
      this.syncId == syncId;

  void apply(PlaylistSyncRecord record, String normalizedFolder) {
    name = record.name;
    description = record.description;
    folder = normalizedFolder;
    coverKey = record.coverKey;
    versionPhysical = record.version.physical;
    versionCounter = record.version.counter;
    deviceId = record.version.deviceId;
    changed = true;
  }
}

/// 同步应用时的内存列表曲目状态。
class LibrarySyncPlaylistTrackState {
  LibrarySyncPlaylistTrackState({
    required this.id,
    required this.playlistId,
    required this.sourceKey,
    required this.songId,
    required this.title,
    required this.artist,
    required this.album,
    required this.coverUrl,
    required this.durationMs,
    required this.raw,
    required this.addedAt,
    required this.sortOrder,
    required this.versionPhysical,
    required this.versionCounter,
    required this.deviceId,
    required this.isNew,
  }) : changed = false;

  factory LibrarySyncPlaylistTrackState.fromRow(Map<String, Object?> data) =>
      LibrarySyncPlaylistTrackState(
        id: (data['id'] as num).toInt(),
        playlistId: (data['playlistId'] as num).toInt(),
        sourceKey: data['sourceKey'] as String? ?? '',
        songId: data['songId'] as String? ?? '',
        title: data['title'] as String? ?? '',
        artist: data['artist'] as String? ?? '',
        album: data['album'] as String? ?? '',
        coverUrl: data['coverUrl'] as String?,
        durationMs: (data['durationMs'] as num?)?.toInt(),
        raw: data['raw'] as String? ?? '{}',
        addedAt: (data['addedAt'] as num?)?.toInt() ?? 0,
        sortOrder: (data['sortOrder'] as num?)?.toInt() ?? 0,
        versionPhysical: (data['versionPhysical'] as num?)?.toInt() ?? 0,
        versionCounter: (data['versionCounter'] as num?)?.toInt() ?? 0,
        deviceId: data['deviceId'] as String? ?? '',
        isNew: false,
      );

  factory LibrarySyncPlaylistTrackState.fresh({
    required int playlistId,
    required PlaylistTrackSyncRecord record,
  }) => LibrarySyncPlaylistTrackState(
    id: null,
    playlistId: playlistId,
    sourceKey: record.sourceKey,
    songId: record.songId,
    title: record.title,
    artist: record.artist,
    album: record.album,
    coverUrl: record.coverUrl,
    durationMs: record.durationMs,
    raw: record.raw,
    addedAt: record.addedAt,
    sortOrder: record.sortOrder,
    versionPhysical: record.version.physical,
    versionCounter: record.version.counter,
    deviceId: record.version.deviceId,
    isNew: true,
  );

  int? id;
  int playlistId;
  final String sourceKey;
  final String songId;
  String title;
  String artist;
  String album;
  String? coverUrl;
  int? durationMs;
  String raw;
  final int addedAt;
  int sortOrder;
  int versionPhysical;
  int versionCounter;
  String deviceId;
  final bool isNew;
  bool changed;

  SyncVersion get version => SyncVersion(
    physical: versionPhysical,
    counter: versionCounter,
    deviceId: deviceId,
  );

  bool matches(PlaylistTrackSyncRecord record) =>
      title == record.title &&
      artist == record.artist &&
      album == record.album &&
      coverUrl == record.coverUrl &&
      durationMs == record.durationMs &&
      raw == record.raw &&
      addedAt == record.addedAt &&
      sortOrder == record.sortOrder;

  void apply(PlaylistTrackSyncRecord record) {
    title = record.title;
    artist = record.artist;
    album = record.album;
    coverUrl = record.coverUrl;
    durationMs = record.durationMs;
    raw = record.raw;
    sortOrder = record.sortOrder;
    versionPhysical = record.version.physical;
    versionCounter = record.version.counter;
    deviceId = record.version.deviceId;
    changed = true;
  }

  PlaylistTracksCompanion updateCompanion() => PlaylistTracksCompanion(
    title: Value(title),
    artist: Value(artist),
    album: Value(album),
    coverUrl: Value(coverUrl),
    durationMs: Value(durationMs),
    raw: Value(raw),
    sortOrder: Value(sortOrder),
    versionPhysical: Value(versionPhysical),
    versionCounter: Value(versionCounter),
    deviceId: Value(deviceId),
  );
}

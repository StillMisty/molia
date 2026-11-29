/// Android Auto 媒体库接线：资料库读取 + 播放 provider → 车机浏览树。
///
/// handler 先于曲库 provider 创建，所以在 provider 建好后晚绑定；没有媒体
/// 会话（平台不支持 / 初始化失败）时是空操作。
library;

import '../../../domain/models/library.dart';
import '../../../providers/library_provider.dart';
import '../../../providers/playback_provider.dart';
import '../../../services/cast/car_browse_tree.dart';
import '../../../services/cast/car_media_library.dart';
import '../playback_stack.dart';

/// 把车机媒体库挂到系统媒体会话上。
void wireCarMediaLibrary({
  required PlaybackStack playback,
  required LibraryProvider libraryProvider,
}) {
  final handler = playback.audioHandler;
  if (handler == null) return;
  handler.attachCarMediaLibrary(
    CarMediaLibraryController(
      ProviderCarLibraryData(libraryProvider, playback.playbackProvider),
    ),
  );
}

/// 生产数据端口：队列来自播放快照，收藏 / 历史 / 歌单走 `LibraryProvider`。
class ProviderCarLibraryData implements CarLibraryDataPort {
  ProviderCarLibraryData(this._library, this._playback);

  final LibraryProvider _library;
  final PlaybackProvider _playback;

  @override
  Future<List<CarTrack>> queueTracks() async => [
    for (final track in _playback.snapshot.queue)
      CarTrack(
        stableId: track.id.uri,
        title: track.title,
        artist: track.artistLabel,
      ),
  ];

  @override
  Future<List<CarTrack>> favoriteTracks() async {
    final favorites = await _favorites();
    if (favorites == null) return const [];
    return _tracksOf(favorites.rows);
  }

  @override
  Future<List<CarTrack>> recentTracks() async {
    await _library.refreshHistory();
    return [
      for (final entry in _library.history)
        CarTrack(stableId: entry.key, title: entry.title, artist: entry.artist),
    ];
  }

  @override
  Future<List<CarPlaylist>> playlists() async {
    await _library.refreshPlaylists();
    return [
      for (final playlist in _library.customPlaylists)
        CarPlaylist(id: playlist.id, name: playlist.name),
    ];
  }

  @override
  Future<List<CarTrack>> playlistTracks(int playlistId) async {
    return _tracksOf(await _library.loadPlaylistTracks(playlistId));
  }

  @override
  Future<void> playQueueIndex(int index) => _playback.playQueueIndex(index);

  @override
  Future<void> playFavorite(
    String stableId, {
    required String contextName,
  }) async {
    final favorites = await _favorites();
    if (favorites == null) return;
    final index = favorites.rows.indexWhere((row) => row.key == stableId);
    if (index < 0) return;
    await _library.playPlaylistTracks(
      favorites.rows,
      index,
      contextName: contextName,
    );
  }

  @override
  Future<void> playRecent(
    String stableId, {
    required String contextName,
  }) async {
    await _library.refreshHistory();
    final entries = _library.history;
    final index = entries.indexWhere((entry) => entry.key == stableId);
    if (index < 0) return;
    await _library.playHistory(entries, index, contextName: contextName);
  }

  @override
  Future<void> playPlaylistTrack(int playlistId, int index) async {
    final rows = await _library.loadPlaylistTracks(playlistId);
    if (index < 0 || index >= rows.length) return;
    await _library.playPlaylistTracks(
      rows,
      index,
      contextName: await _playlistName(playlistId),
    );
  }

  Future<({List<PlaylistTrack> rows})?> _favorites() async {
    await _library.refreshPlaylists();
    for (final playlist in _library.playlists) {
      if (!playlist.isFavorites) continue;
      return (rows: await _library.loadPlaylistTracks(playlist.id));
    }
    return null;
  }

  Future<String?> _playlistName(int playlistId) async {
    await _library.refreshPlaylists();
    for (final playlist in _library.playlists) {
      if (playlist.id == playlistId) return playlist.name;
    }
    return null;
  }

  static List<CarTrack> _tracksOf(List<PlaylistTrack> rows) => [
    for (final row in rows)
      CarTrack(stableId: row.key, title: row.title, artist: row.artist),
  ];
}

/// 车机媒体库：把浏览树 / 选中项翻译成资料库读取与播放动作。
///
/// 纯 Dart 控制器只依赖 [CarLibraryDataPort]；生产实现在组合根里用
/// `LibraryProvider` + `PlaybackProvider` 接线，测试注入普通值假实现。
library;

import 'car_browse_tree.dart';

/// 车机侧的数据与播放入口（组合根实现）。
///
/// 集合读取是懒加载：只有车机真的展开某个分组时才查数据库，不在启动期
/// 把收藏 / 历史 / 全部歌单曲目读进内存。
abstract interface class CarLibraryDataPort {
  /// 当前播放队列（按真实队列顺序）。
  Future<List<CarTrack>> queueTracks();

  /// 默认收藏列表的曲目。
  Future<List<CarTrack>> favoriteTracks();

  /// 最近播放（按仓库顺序，最近在前）。
  Future<List<CarTrack>> recentTracks();

  /// 自建歌单清单（不含默认收藏列表）。
  Future<List<CarPlaylist>> playlists();

  /// 指定歌单的曲目。
  Future<List<CarTrack>> playlistTracks(int playlistId);

  Future<void> playQueueIndex(int index);

  Future<void> playFavorite(String stableId, {required String contextName});

  Future<void> playRecent(String stableId, {required String contextName});

  Future<void> playPlaylistTrack(int playlistId, int index);
}

/// 系统媒体库回调（handler 持有）：浏览节点、播放叶子、语音搜索。
abstract interface class CarMediaLibrary {
  /// 返回 [parentId] 的直接子项；[CarBrowseTreeBuilder.rootId] 是顶层。
  Future<List<CarBrowseNode>> children(String parentId, CarBrowseLabels labels);

  /// 执行选中的叶子动作。
  Future<void> play(CarPlayAction action, CarBrowseLabels labels);

  /// 语音请求（如「播放 晴天」）：在队列 / 收藏 / 最近播放 / 歌单名里做
  /// 子串匹配，命中后从该集合起播。
  Future<void> playFromSearch(String query, CarBrowseLabels labels);
}

/// 默认实现：按需读取集合、拼浏览树、把动作翻译回数据端口。
class CarMediaLibraryController implements CarMediaLibrary {
  const CarMediaLibraryController(this._data);

  final CarLibraryDataPort _data;

  @override
  Future<List<CarBrowseNode>> children(
    String parentId,
    CarBrowseLabels labels,
  ) async {
    if (parentId == CarBrowseTreeBuilder.rootId) {
      // 顶层只给四个空分组；真实曲目等展开时再读。
      return CarBrowseTreeBuilder.build(
        labels: labels,
        queue: const [],
        favorites: const [],
        recent: const [],
        playlists: const [],
      );
    }
    if (parentId == CarBrowseTreeBuilder.queueRootId) {
      return CarBrowseTreeBuilder.queueRoot(
        labels: labels,
        queue: await _data.queueTracks(),
      ).children;
    }
    if (parentId == CarBrowseTreeBuilder.favoritesRootId) {
      return CarBrowseTreeBuilder.favoritesRoot(
        labels: labels,
        favorites: await _data.favoriteTracks(),
      ).children;
    }
    if (parentId == CarBrowseTreeBuilder.recentRootId) {
      return CarBrowseTreeBuilder.recentRoot(
        labels: labels,
        recent: await _data.recentTracks(),
      ).children;
    }
    if (parentId == CarBrowseTreeBuilder.playlistsRootId) {
      return CarBrowseTreeBuilder.playlistsRoot(
        labels: labels,
        playlists: await _data.playlists(),
      ).children;
    }
    final playlistId = _playlistIdOf(parentId);
    if (playlistId != null) {
      return CarBrowseTreeBuilder.playlistLeaves(
        playlistId,
        await _data.playlistTracks(playlistId),
      );
    }
    return const [];
  }

  @override
  Future<void> play(CarPlayAction action, CarBrowseLabels labels) async {
    switch (action.kind) {
      case CarPlayActionKind.queueIndex:
        final index = action.queueIndex;
        if (index != null) await _data.playQueueIndex(index);
      case CarPlayActionKind.favorite:
        final trackId = action.trackId;
        if (trackId != null) {
          await _data.playFavorite(trackId, contextName: labels.favorites);
        }
      case CarPlayActionKind.recent:
        final trackId = action.trackId;
        if (trackId != null) {
          await _data.playRecent(trackId, contextName: labels.recent);
        }
      case CarPlayActionKind.playlistTrack:
        final playlistId = action.playlistId;
        final index = action.queueIndex;
        if (playlistId != null && index != null) {
          await _data.playPlaylistTrack(playlistId, index);
        }
    }
  }

  @override
  Future<void> playFromSearch(String query, CarBrowseLabels labels) async {
    final needle = query.trim().toLowerCase();
    if (needle.isEmpty) return;

    final queue = await _data.queueTracks();
    final queueMatch = _match(queue, needle);
    if (queueMatch != null) {
      await _data.playQueueIndex(queue.indexOf(queueMatch));
      return;
    }

    final favorites = await _data.favoriteTracks();
    final favoriteMatch = _match(favorites, needle);
    if (favoriteMatch != null) {
      await _data.playFavorite(
        favoriteMatch.stableId,
        contextName: labels.favorites,
      );
      return;
    }

    final recent = await _data.recentTracks();
    final recentMatch = _match(recent, needle);
    if (recentMatch != null) {
      await _data.playRecent(recentMatch.stableId, contextName: labels.recent);
      return;
    }

    for (final playlist in await _data.playlists()) {
      if (playlist.name.toLowerCase().contains(needle)) {
        await _data.playPlaylistTrack(playlist.id, 0);
        return;
      }
    }
  }

  /// 先找标题完全匹配，再退回标题 / 歌手子串；都没有返回 null。
  static CarTrack? _match(List<CarTrack> tracks, String needle) {
    for (final track in tracks) {
      if (track.title.toLowerCase() == needle) return track;
    }
    for (final track in tracks) {
      if (track.title.toLowerCase().contains(needle) ||
          (track.artist ?? '').toLowerCase().contains(needle)) {
        return track;
      }
    }
    return null;
  }

  /// `playlist:<id>` → id；其它形态返回 null。
  static int? _playlistIdOf(String parentId) {
    if (!parentId.startsWith('playlist:')) return null;
    final parts = parentId.split(':');
    if (parts.length != 2) return null;
    return int.tryParse(parts[1]);
  }
}

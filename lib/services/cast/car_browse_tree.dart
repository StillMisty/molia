/// Android Auto 浏览树（纯 Dart 合同）：队列 / 收藏 / 最近播放 / 歌单。
///
/// 原生媒体库服务只负责渲染这棵树并把点击回传；节点 id、可播叶子与队列
/// 下标映射都在这里测试，不依赖 Media3 / 平台通道。
library;

/// 浏览树里的一首曲目（最小信息；不带 payload）。
class CarTrack {
  const CarTrack({required this.stableId, required this.title, this.artist});

  final String stableId;
  final String title;
  final String? artist;
}

/// 车机里的一个歌单：分组只读 [id] / [name]；曲目按需懒加载。
class CarPlaylist {
  const CarPlaylist({
    required this.id,
    required this.name,
    this.tracks = const [],
  });

  final int id;
  final String name;
  final List<CarTrack> tracks;
}

/// 树节点：四个根固定存在；`isPlayable` 为 true 的叶子可被选中播放，
/// `isBrowsable` 为 true 的分组可继续展开（空分组也要能展开）。
class CarBrowseNode {
  const CarBrowseNode({
    required this.id,
    required this.title,
    this.subtitle,
    this.isPlayable = false,
    this.isBrowsable = false,
    this.queueIndex,
    this.children = const [],
  });

  final String id;
  final String title;
  final String? subtitle;
  final bool isPlayable;
  final bool isBrowsable;

  /// 队列叶子对应的真实队列下标（重复曲目 / 随机顺序时不能按 id 反查）。
  final int? queueIndex;
  final List<CarBrowseNode> children;
}

/// 选中节点后要执行的播放动作（由原生转发给播放命令端口）。
///
/// 收藏 / 最近播放保留来源：同名曲目可能不在同一条集合里，播放入口需要
/// 回到原集合重建队列，而不是只播单曲。
class CarPlayAction {
  const CarPlayAction._(
    this.kind, {
    this.queueIndex,
    this.trackId,
    this.playlistId,
  });

  const CarPlayAction.queueIndex(int index)
    : this._(CarPlayActionKind.queueIndex, queueIndex: index);

  const CarPlayAction.favorite(String trackId)
    : this._(CarPlayActionKind.favorite, trackId: trackId);

  const CarPlayAction.recent(String trackId)
    : this._(CarPlayActionKind.recent, trackId: trackId);

  const CarPlayAction.playlistTrack(int playlistId, int index)
    : this._(
        CarPlayActionKind.playlistTrack,
        playlistId: playlistId,
        queueIndex: index,
      );

  final CarPlayActionKind kind;
  final int? queueIndex;
  final String? trackId;
  final int? playlistId;
}

enum CarPlayActionKind { queueIndex, favorite, recent, playlistTrack }

/// 根分组文案由调用方注入（Dart l10n / 原生车机共用同一份字符串）。
class CarBrowseLabels {
  const CarBrowseLabels({
    required this.queue,
    required this.favorites,
    required this.recent,
    required this.playlists,
  });

  final String queue;
  final String favorites;
  final String recent;
  final String playlists;
}

abstract final class CarBrowseTreeBuilder {
  /// 顶层节点 id；与 `flutter_media_session` 的
  /// `MediaLibraryItem.rootId` 一致（车机第一次请求的就是它的子项）。
  static const String rootId = 'root';
  static const String queueRootId = 'queue';
  static const String favoritesRootId = 'favorites';
  static const String recentRootId = 'recent';
  static const String playlistsRootId = 'playlists';

  /// 构建四个根；空集合也保留根节点（车机显示空分组而不是丢分类）。
  static List<CarBrowseNode> build({
    required CarBrowseLabels labels,
    required List<CarTrack> queue,
    required List<CarTrack> favorites,
    required List<CarTrack> recent,
    required List<CarPlaylist> playlists,
  }) => [
    queueRoot(labels: labels, queue: queue),
    favoritesRoot(labels: labels, favorites: favorites),
    recentRoot(labels: labels, recent: recent),
    playlistsRoot(labels: labels, playlists: playlists),
  ];

  /// 「队列」根：叶子带真实下标，重复曲目也能定位。
  static CarBrowseNode queueRoot({
    required CarBrowseLabels labels,
    required List<CarTrack> queue,
  }) => CarBrowseNode(
    id: queueRootId,
    title: labels.queue,
    isBrowsable: true,
    children: [
      for (var index = 0; index < queue.length; index++)
        CarBrowseNode(
          id: 'queue:$index',
          title: queue[index].title,
          subtitle: queue[index].artist,
          isPlayable: true,
          queueIndex: index,
        ),
    ],
  );

  /// 「收藏」根：曲目来自默认收藏列表。
  static CarBrowseNode favoritesRoot({
    required CarBrowseLabels labels,
    required List<CarTrack> favorites,
  }) => CarBrowseNode(
    id: favoritesRootId,
    title: labels.favorites,
    isBrowsable: true,
    children: [
      for (final track in favorites)
        CarBrowseNode(
          id: 'favorite:${track.stableId}',
          title: track.title,
          subtitle: track.artist,
          isPlayable: true,
        ),
    ],
  );

  /// 「最近播放」根：曲目来自播放历史。
  static CarBrowseNode recentRoot({
    required CarBrowseLabels labels,
    required List<CarTrack> recent,
  }) => CarBrowseNode(
    id: recentRootId,
    title: labels.recent,
    isBrowsable: true,
    children: [
      for (final track in recent)
        CarBrowseNode(
          id: 'recent:${track.stableId}',
          title: track.title,
          subtitle: track.artist,
          isPlayable: true,
        ),
    ],
  );

  /// 歌单叶子：`playlist:<id>:<index>` 对应歌单内真实下标。
  static List<CarBrowseNode> playlistLeaves(
    int playlistId,
    List<CarTrack> tracks,
  ) => [
    for (var index = 0; index < tracks.length; index++)
      CarBrowseNode(
        id: 'playlist:$playlistId:$index',
        title: tracks[index].title,
        subtitle: tracks[index].artist,
        isPlayable: true,
      ),
  ];

  /// 单个歌单分组（可展开，空歌单也保留分组）。
  static CarBrowseNode playlistNode(CarPlaylist playlist) => CarBrowseNode(
    id: 'playlist:${playlist.id}',
    title: playlist.name,
    isBrowsable: true,
    children: playlistLeaves(playlist.id, playlist.tracks),
  );

  /// 「歌单」根：只列自建列表，收藏另有独立根。
  static CarBrowseNode playlistsRoot({
    required CarBrowseLabels labels,
    required List<CarPlaylist> playlists,
  }) => CarBrowseNode(
    id: playlistsRootId,
    title: labels.playlists,
    isBrowsable: true,
    children: [for (final playlist in playlists) playlistNode(playlist)],
  );

  /// 叶子 → 播放命令；分组 / 空节点返回 null。
  static CarPlayAction? actionFor(CarBrowseNode node) {
    if (!node.isPlayable) return null;
    return actionForId(node.id);
  }

  /// 节点 id → 播放命令（媒体库回调只拿得到 id，不持有节点）。
  static CarPlayAction? actionForId(String id) {
    if (id.startsWith('queue:')) {
      final index = int.tryParse(id.substring('queue:'.length));
      return index == null ? null : CarPlayAction.queueIndex(index);
    }
    if (id.startsWith('favorite:')) {
      return CarPlayAction.favorite(id.substring('favorite:'.length));
    }
    if (id.startsWith('recent:')) {
      return CarPlayAction.recent(id.substring('recent:'.length));
    }
    if (id.startsWith('playlist:')) {
      final parts = id.split(':');
      if (parts.length != 3) return null;
      final playlistId = int.tryParse(parts[1]);
      final index = int.tryParse(parts[2]);
      if (playlistId == null || index == null) return null;
      return CarPlayAction.playlistTrack(playlistId, index);
    }
    return null;
  }
}

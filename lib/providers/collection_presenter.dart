/// 收藏页合集的视图投影：合集身份、可见行、行动作构成与列规范只在这里推导。
///
/// 为什么单独一层：用四个布尔值 + 三份可见列表表达「当前合集」时，标题、
/// 列表、多选栏、滚动键各自还要判断一次；合集键 / 落库 id / 列规范的规则
/// 分散后必然出现「标题显示历史、滚动键却是收藏」这类错位。这里页面只拿一个
/// 类型化的 [CollectionView]，消费统一的 [CollectionRow] 行联合，不按
/// [CollectionKind] 分支拼行或挑行动作。
library;

import '../domain/models/download.dart' show kLocalSourceKey;
import '../domain/models/library.dart';
import '../domain/models/library_browse.dart';
import '../utils/collection_row_query.dart';
import 'library_collections.dart';
import 'local_songs_collection.dart';

/// 当前合集的形态（收藏 / 播放历史 / 本地歌曲 / 自建列表 / 智能列表 /
/// 曲库聚合浏览）。
enum CollectionKind {
  favorites,
  history,
  localSongs,
  custom,
  smartList,
  libraryBrowse,
}

/// 合集身份：与「行内容」无关的稳定部分（选中项、落库 id、展示名、键）。
class CollectionIdentity {
  const CollectionIdentity({
    required this.selectedId,
    required this.kind,
    required this.playlistId,
    required this.displayName,
    this.smartListId,
  });

  /// 解析后的选集（哨兵或列表 id），用于持久化与弹层选中态。
  final int selectedId;

  final CollectionKind kind;

  /// 实际落库的列表 id：收藏 = 收藏列表 id；自建列表 = 自身 id；
  /// 历史 / 本地歌曲 = null。
  final int? playlistId;

  final String displayName;

  /// 智能列表 id（`smart:*`；仅 [CollectionKind.smartList] 非空）。
  final String? smartListId;

  bool get isHistory => kind == CollectionKind.history;
  bool get isFavorites => kind == CollectionKind.favorites;
  bool get isLocalSongs => kind == CollectionKind.localSongs;
  bool get isCustom => kind == CollectionKind.custom;
  bool get isSmartList => kind == CollectionKind.smartList;
  bool get isLibraryBrowse => kind == CollectionKind.libraryBrowse;

  /// 当前合集的持久化键：收藏 / 历史 / 本地歌曲 / 曲库用固定键，
  /// 自建列表按 id。滚动偏移与合集顺序共用同一套键。
  String get collectionKey => switch (kind) {
    CollectionKind.history => LibraryCollections.historyOrderKey,
    CollectionKind.localSongs => LibraryCollections.downloadsOrderKey,
    CollectionKind.favorites => LibraryCollections.favoritesOrderKey,
    CollectionKind.libraryBrowse => LibraryCollections.libraryBrowseOrderKey,
    CollectionKind.custom =>
      playlistId == null
          ? LibraryCollections.favoritesOrderKey
          : LibraryCollections.playlistOrderKey(playlistId!),
    CollectionKind.smartList =>
      smartListId ?? LibraryCollections.favoritesOrderKey,
  };
}

/// 合集可见行的统一联合：三种行（列表曲目 / 播放历史 / 本地歌曲）共用同一
/// 套展示字段与身份键，页面按变体取展示与动作载荷，不再拿三份平行列表。
///
/// 稳定 key 保留各合集原有的前缀（历史 `h:`、本地歌曲 `l:`），切换 / 删除 /
/// 导入后列表原地刷新、不整段重建的语义不变。
sealed class CollectionRow {
  const CollectionRow();

  /// 当前列表内的稳定行 key（同一列表内唯一）。
  String get key;

  String get title;
  String get artist;
  String get album;
  int? get durationMs;

  /// 行封面地址（下载 / 导入副本优先本地封面，缓存行用索引快照原图）。
  String? get artworkUrl;

  /// 收藏键（下载副本 = local 音源；缓存行 / 历史 / 曲目 = 原曲键）。
  ({String sourceKey, String songId}) get favoriteKey;

  /// 加入收藏 / 列表用的曲目快照（缓存行还原为原曲身份）。
  PlaylistTrack toPlaylistTrack({required int addedAt});
}

/// 列表曲目行（收藏 / 自建列表）。
final class TrackCollectionRow extends CollectionRow {
  const TrackCollectionRow(this.track);

  final PlaylistTrack track;

  @override
  String get key => '${track.sourceKey}:${track.songId}';

  @override
  String get title => track.title;

  @override
  String get artist => track.artist;

  @override
  String get album => track.album;

  @override
  int? get durationMs => track.durationMs;

  @override
  String? get artworkUrl => track.coverUrl;

  @override
  ({String sourceKey, String songId}) get favoriteKey =>
      (sourceKey: track.sourceKey, songId: track.songId);

  @override
  PlaylistTrack toPlaylistTrack({required int addedAt}) => track;
}

/// 播放历史行。
final class HistoryCollectionRow extends CollectionRow {
  const HistoryCollectionRow(this.entry);

  final PlayHistoryEntry entry;

  /// 行内「播放时间」列的毫秒时间戳。
  int get playedAt => entry.playedAt;

  @override
  String get key => 'h:${entry.sourceKey}:${entry.songId}';

  @override
  String get title => entry.title;

  @override
  String get artist => entry.artist;

  @override
  String get album => entry.album;

  @override
  int? get durationMs => entry.durationMs;

  @override
  String? get artworkUrl => entry.coverUrl;

  @override
  ({String sourceKey, String songId}) get favoriteKey =>
      (sourceKey: entry.sourceKey, songId: entry.songId);

  @override
  PlaylistTrack toPlaylistTrack({required int addedAt}) =>
      PlaylistTrack.fromHistoryEntry(entry, addedAt: addedAt);
}

/// 本地歌曲行（下载 / 导入副本，或命中完整音频缓存的曲目）。
final class LocalSongCollectionRow extends CollectionRow {
  const LocalSongCollectionRow(this.song);

  final CollectionLocalSong song;

  bool get isCached => song.isCached;
  bool get isImported => song.isImported;

  @override
  String get key => 'l:${song.key}';

  @override
  String get title => song.title;

  @override
  String get artist => song.artist;

  @override
  String get album => song.album;

  @override
  int? get durationMs => song.durationMs;

  @override
  String? get artworkUrl => song.artworkUri;

  @override
  ({String sourceKey, String songId}) get favoriteKey => song.favoriteKey;

  @override
  PlaylistTrack toPlaylistTrack({required int addedAt}) =>
      song.toPlaylistTrack(addedAt: addedAt);
}

/// 行动作种类：展示层（图标 / 文案）与流程回调由页面按种类接线，
/// 「这一行有哪些动作」由投影器决定。
enum CollectionRowActionKind {
  addToPlaylist,
  swapSource,
  removeFromPlaylist,
  removeFromFavorite,
  toggleFavorite,
  deleteHistoryEntry,
  deleteLocalSong,
  editLocalTitle,
  locateLocalFile,
  refreshLocalInfo,
}

/// 一条行动作的声明（不含图标 / 文案 / 回调）。
class CollectionRowActionSpec {
  const CollectionRowActionSpec(this.kind, {this.destructive = false});

  final CollectionRowActionKind kind;

  /// 移除类动作（触摸端套 error 配色、桌面端走 error 语义）。
  final bool destructive;

  @override
  bool operator ==(Object other) =>
      other is CollectionRowActionSpec &&
      other.kind == kind &&
      other.destructive == destructive;

  @override
  int get hashCode => Object.hash(kind, destructive);

  @override
  String toString() =>
      'CollectionRowActionSpec($kind, destructive: $destructive)';
}

/// 当前合集的只读视图（build 计算一次，头部 / 列表 / 多选共用）。
class CollectionView {
  const CollectionView({
    required this.identity,
    required this.tracks,
    required this.visibleRows,
    required this.hasItems,
  });

  final CollectionIdentity identity;

  CollectionKind get kind => identity.kind;
  int get selectedId => identity.selectedId;
  int? get playlistId => identity.playlistId;
  String get displayName => identity.displayName;
  String get collectionKey => identity.collectionKey;

  bool get isHistory => identity.isHistory;
  bool get isFavorites => identity.isFavorites;
  bool get isLocalSongs => identity.isLocalSongs;
  bool get isCustom => identity.isCustom;
  bool get isSmartList => identity.isSmartList;
  bool get isLibraryBrowse => identity.isLibraryBrowse;

  /// 全量曲目（历史 / 本地歌曲集合为空）；只用于空态与「调整顺序」入口判定。
  final List<PlaylistTrack> tracks;

  /// 搜索 + 排序后的可见行（可见顺序即播放队列顺序）；三种合集共用一条
  /// 有序列表，行本身携带展示字段与动作载荷。
  final List<CollectionRow> visibleRows;

  final bool hasItems;

  /// 当前合集可见行数（表格表头只在有可见行时显示）。
  int get visibleCount => visibleRows.length;
}

/// 合集投影器：解析选集、投影可见行 / 行动作并缓存排序结果。
///
/// 有状态只是为了复用排序（O(n log n) 与搜索词无关）；身份、过滤与动作构成
/// 都是纯函数，单元测试可以直接构造输入断言，不需要挂页面。
class CollectionPresenter {
  List<PlaylistTrack>? _sortedSource;
  List<PlaylistTrack> _sorted = const [];
  CollectionTrackSort? _sortedSort;

  /// 最近几次完整投影（含可见行）的 LRU 缓存。
  ///
  /// 播放历史写入只会替换 `history` 列表，收藏 / 自建列表的 `tracks` 引用
  /// 不变；此时若重新过滤 + 分配 N 个行对象，1000 首的收藏页每次历史写入都
  /// 要白扔一整份列表。缓存键只包含「该合集实际读取的输入」，历史写入不会
  /// 打进收藏视图。搜索态每帧同时需要带 query 与不带 query 两份视图，单槽
  /// 缓存会来回抖动、每字重算整份未过滤列表；多槽让两份同时命中。
  static const int _viewCacheLimit = 4;
  final List<_CachedCollectionView> _viewCache = [];

  /// 解析选集与合集身份（页面在加载曲目前就需要知道 kind / 落库 id）。
  CollectionIdentity identityFor({
    required int selectedId,
    required List<PlaylistInfo> playlists,
    required int? favoritesId,
    required String favoritesName,
    required String historyName,
    required String localSongsName,
    required String libraryBrowseName,
    Map<String, String> smartListNames = const {},
  }) {
    final selected = LibraryCollections.resolveSelection(
      selected: selectedId,
      playlists: playlists,
      favoritesId: favoritesId,
    );
    final smartListId = LibraryCollections.smartIdFor(selected);
    final kind = smartListId != null
        ? CollectionKind.smartList
        : switch (selected) {
            LibraryCollections.historySentinel => CollectionKind.history,
            LibraryCollections.downloadsSentinel => CollectionKind.localSongs,
            LibraryCollections.favoritesSentinel => CollectionKind.favorites,
            LibraryCollections.libraryBrowseSentinel =>
              CollectionKind.libraryBrowse,
            _ => CollectionKind.custom,
          };
    final playlistId = switch (kind) {
      CollectionKind.history ||
      CollectionKind.localSongs ||
      CollectionKind.smartList ||
      CollectionKind.libraryBrowse => null,
      CollectionKind.favorites => favoritesId,
      CollectionKind.custom => selected,
    };
    final displayName = switch (kind) {
      CollectionKind.history => historyName,
      CollectionKind.localSongs => localSongsName,
      CollectionKind.favorites => favoritesName,
      CollectionKind.custom =>
        _playlistName(playlists, selected) ?? favoritesName,
      CollectionKind.smartList =>
        smartListNames[smartListId] ?? smartListId ?? favoritesName,
      CollectionKind.libraryBrowse => libraryBrowseName,
    };
    return CollectionIdentity(
      selectedId: selected,
      kind: kind,
      playlistId: playlistId,
      displayName: displayName,
      smartListId: smartListId,
    );
  }

  /// 投影当前合集的可见行：只对生效的合集做过滤 / 排序（其余列表给空，
  /// 避免无谓遍历；页面也据此判断空态与加载态）。
  CollectionView viewFor({
    required CollectionIdentity identity,
    required List<PlaylistTrack> tracks,
    required List<PlayHistoryEntry> history,
    required List<CollectionLocalSong> localSongs,
    Map<String, List<CollectionRow>> smartRows = const {},
    required String query,
    required CollectionTrackSort sort,
  }) {
    // 只把该合集真正读取的源列表放进键：收藏页不依赖历史列表，后台写入
    // 历史（列表引用替换）不能让整页可见行失效。
    final smartKey = identity.smartListId;
    final Object source = switch (identity.kind) {
      CollectionKind.history => history,
      CollectionKind.localSongs => localSongs,
      CollectionKind.smartList =>
        smartRows[smartKey] ?? const <CollectionRow>[],
      CollectionKind.favorites || CollectionKind.custom => tracks,
      // 曲库由 LocalLibraryProvider 的聚合索引直接渲染，不经过合集行投影。
      CollectionKind.libraryBrowse => const <CollectionRow>[],
    };
    final key = _CollectionViewKey(
      selectedId: identity.selectedId,
      kind: identity.kind,
      playlistId: identity.playlistId,
      displayName: identity.displayName,
      source: source,
      query: query,
      sort: sort,
    );
    for (var i = 0; i < _viewCache.length; i++) {
      final cached = _viewCache[i];
      if (cached.key != key) continue;
      if (i != 0) {
        _viewCache.removeAt(i);
        _viewCache.insert(0, cached);
      }
      return cached.view;
    }

    final visibleRows = switch (identity.kind) {
      CollectionKind.history => [
        for (final entry in filterRowsByQuery(
          history,
          query: query,
          fields: (entry) => (title: entry.title, artist: entry.artist),
        ))
          HistoryCollectionRow(entry),
      ],
      CollectionKind.localSongs => [
        for (final song in filterRowsByQuery(
          localSongs,
          query: query,
          fields: (song) => (title: song.title, artist: song.artist),
        ))
          LocalSongCollectionRow(song),
      ],
      CollectionKind.favorites || CollectionKind.custom => [
        for (final track in _filterAndSortTracks(
          tracks,
          query: query,
          sort: sort,
        ))
          TrackCollectionRow(track),
      ],
      CollectionKind.smartList => _filterSmartRows(
        smartRows[smartKey] ?? const <CollectionRow>[],
        query,
      ),
      CollectionKind.libraryBrowse => const <CollectionRow>[],
    };
    final hasItems = switch (identity.kind) {
      CollectionKind.history => history.isNotEmpty,
      CollectionKind.localSongs => localSongs.isNotEmpty,
      CollectionKind.smartList =>
        (smartRows[smartKey] ?? const <CollectionRow>[]).isNotEmpty,
      CollectionKind.favorites || CollectionKind.custom => tracks.isNotEmpty,
      CollectionKind.libraryBrowse => false,
    };
    final view = CollectionView(
      identity: identity,
      tracks:
          identity.isHistory ||
              identity.isLocalSongs ||
              identity.isSmartList ||
              identity.isLibraryBrowse
          ? const <PlaylistTrack>[]
          : tracks,
      visibleRows: visibleRows,
      hasItems: hasItems,
    );
    _viewCache.insert(0, _CachedCollectionView(key, view));
    if (_viewCache.length > _viewCacheLimit) _viewCache.removeLast();
    return view;
  }

  /// 一行应有哪些行动作（顺序 / 是否移除类在这里定；图标 / 文案 / 流程由
  /// 页面按种类接线）。页面不再按 [CollectionKind] 挑动作集合。
  List<CollectionRowActionSpec> rowActionsFor(
    CollectionRow row,
    CollectionIdentity identity,
  ) {
    switch (row) {
      case TrackCollectionRow(:final track):
        if (identity.isSmartList) {
          return const [
            CollectionRowActionSpec(CollectionRowActionKind.addToPlaylist),
            CollectionRowActionSpec(CollectionRowActionKind.toggleFavorite),
          ];
        }
        return [
          const CollectionRowActionSpec(CollectionRowActionKind.addToPlaylist),
          if (identity.playlistId != null && track.sourceKey != kLocalSourceKey)
            const CollectionRowActionSpec(CollectionRowActionKind.swapSource),
          if (identity.isCustom && identity.playlistId != null)
            const CollectionRowActionSpec(
              CollectionRowActionKind.removeFromPlaylist,
              destructive: true,
            )
          else if (identity.isFavorites)
            const CollectionRowActionSpec(
              CollectionRowActionKind.removeFromFavorite,
              destructive: true,
            ),
        ];
      case HistoryCollectionRow(:final entry):
        return [
          const CollectionRowActionSpec(CollectionRowActionKind.addToPlaylist),
          const CollectionRowActionSpec(CollectionRowActionKind.toggleFavorite),
          if (entry.sourceKey != kLocalSourceKey)
            const CollectionRowActionSpec(CollectionRowActionKind.swapSource),
          const CollectionRowActionSpec(
            CollectionRowActionKind.deleteHistoryEntry,
            destructive: true,
          ),
        ];
      case LocalSongCollectionRow(:final song) when identity.isSmartList:
        // 智能列表只允许播放 / 收藏 / 加入列表；「文件不见」例外：只提供
        // 重新选择文件与移除记录，不提供播放（避免必然失败）。
        final record = song.record;
        return [
          if (record?.isMissing == true)
            const CollectionRowActionSpec(
              CollectionRowActionKind.locateLocalFile,
            ),
          const CollectionRowActionSpec(
            CollectionRowActionKind.deleteLocalSong,
            destructive: true,
          ),
        ];
      case LocalSongCollectionRow(:final song):
        final record = song.record;
        return [
          const CollectionRowActionSpec(CollectionRowActionKind.addToPlaylist),
          const CollectionRowActionSpec(CollectionRowActionKind.toggleFavorite),
          if (record != null)
            const CollectionRowActionSpec(
              CollectionRowActionKind.editLocalTitle,
            ),
          if (record != null && !record.isMissing)
            const CollectionRowActionSpec(
              CollectionRowActionKind.refreshLocalInfo,
            ),
          if (record?.isMissing == true)
            const CollectionRowActionSpec(
              CollectionRowActionKind.locateLocalFile,
            ),
          const CollectionRowActionSpec(
            CollectionRowActionKind.deleteLocalSong,
            destructive: true,
          ),
        ];
    }
  }

  /// 排序结果记忆化：键 = 源列表身份 + 排序口径。
  ///
  /// 搜索只对已排序列表做一次 O(n) 过滤，按键不重排。
  List<PlaylistTrack> _filterAndSortTracks(
    List<PlaylistTrack> tracks, {
    required String query,
    required CollectionTrackSort sort,
  }) {
    if (!identical(tracks, _sortedSource) || sort != _sortedSort) {
      _sorted = sortCollectionTracks(tracks, sort);
      _sortedSource = tracks;
      _sortedSort = sort;
    }
    return filterRowsByQuery(
      _sorted,
      query: query,
      fields: (track) => (title: track.title, artist: track.artist),
    );
  }

  /// 智能列表行过滤：查询归一化只做一次，逐行只归一化展示字段。
  static List<CollectionRow> _filterSmartRows(
    List<CollectionRow> rows,
    String query,
  ) {
    final q = normalizeBrowseText(query);
    return [
      for (final row in rows)
        if (q.isEmpty ||
            normalizeBrowseText(row.title).contains(q) ||
            normalizeBrowseText(row.artist).contains(q) ||
            normalizeBrowseText(row.album).contains(q))
          row,
    ];
  }

  static String? _playlistName(List<PlaylistInfo> playlists, int id) {
    for (final playlist in playlists) {
      if (playlist.id == id) return playlist.name;
    }
    return null;
  }
}

/// 一次完整投影的缓存键。
///
/// [source] 是当前合集实际读取的列表（收藏 / 自建 = 曲目；历史 = 历史；
/// 本地歌曲 = 本地行）。比较列表引用而不是内容：provider 的列表快照按
/// 「改动即替换」维护，本地歌曲也把 `rows` 组装结果缓存到输入变化为止，
/// 三种源都满足「同一引用即同一内容版本」；内容不同的新列表必然是新引用，
/// 缓存自然失效。
class _CollectionViewKey {
  const _CollectionViewKey({
    required this.selectedId,
    required this.kind,
    required this.playlistId,
    required this.displayName,
    required this.source,
    required this.query,
    required this.sort,
  });

  final int selectedId;
  final CollectionKind kind;
  final int? playlistId;
  final String displayName;
  final Object source;
  final String query;
  final CollectionTrackSort sort;

  @override
  bool operator ==(Object other) =>
      other is _CollectionViewKey &&
      other.selectedId == selectedId &&
      other.kind == kind &&
      other.playlistId == playlistId &&
      other.displayName == displayName &&
      identical(other.source, source) &&
      other.query == query &&
      other.sort == sort;

  @override
  int get hashCode => Object.hash(
    selectedId,
    kind,
    playlistId,
    displayName,
    identityHashCode(source),
    query,
    sort,
  );
}

class _CachedCollectionView {
  const _CachedCollectionView(this.key, this.view);

  final _CollectionViewKey key;
  final CollectionView view;
}

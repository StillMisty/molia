/// 收藏页合集会话：当前合集的身份 / 模式 / 多选 / 加载组合 / 滚动激活的
/// 唯一实现。
///
/// 为什么单独一层：这些状态若散在 `FavoritesPage` 的 build 里——恢复校准
/// 用 post-frame setState、`ensure*` / `sync` 的调用顺序就是正确性、四个
/// loading 布尔值各自判断、多选按可见行下标保存（播放历史在浏览期间前插会
/// 让选择漂移到别的曲目）。会话把「当前合集」收成一个可单测的值：页面每帧
/// 只交一份输入快照、消费一个 [CollectionSessionView]；恢复一次、校准一次、
/// 合集切换、选择失效与滚动键激活都在这里完成。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../domain/models/download.dart' show DownloadedTrack;
import '../domain/models/library.dart';
import '../domain/models/local_cache_index.dart';
import '../domain/models/track.dart';
import '../utils/collection_row_query.dart';
import '../utils/collection_selection.dart';
import 'collection_presenter.dart';
import 'library_collections.dart';
import 'library_outcome.dart';
import 'library_provider.dart';
import 'local_songs_collection.dart';
import 'snapshot_source.dart';

/// 资料库的一帧读取快照。
///
/// 会话只消费值：列表清单、播放历史、两者的读取阶段，以及（给定当前选集时）
/// 该列表的曲目视图。provider 的其余成员不再逐个映射成语义等价的 getter——
/// 接口宽度停在「页面当前帧要显示什么」，而不是「provider 暴露什么」。
class CollectionLibrarySnapshot {
  const CollectionLibrarySnapshot({
    this.playlists = const <PlaylistInfo>[],
    this.history = const <PlayHistoryEntry>[],
    this.playlistsState = const LibraryReadState.loading(),
    this.historyState = const LibraryReadState.loading(),
    this.playlistTracks,
  });

  final List<PlaylistInfo> playlists;
  final List<PlayHistoryEntry> history;

  /// 列表清单 / 历史的读取阶段（failed 时页面给重试态）。
  final LibraryReadState playlistsState;
  final LibraryReadState historyState;

  /// 当前选集列表的曲目视图；未选列表时为 null。
  ///
  /// 加载阶段也在这个值里（未加载成功 = `state.loading`），页面不需要再问
  /// provider「这个 id 到底在不在加载」。
  final PlaylistTracksView? playlistTracks;
}

/// 资料库加载意图：会话只说「要什么」，具体并发 / 去重 / 通知时机留在
/// [LibraryProvider]。
enum CollectionLibraryLoadKind {
  /// 首帧三件事：列表清单、收藏状态、播放历史。
  startup,

  /// 当前选集的列表曲目。
  playlistTracks,

  /// 读取失败后的整页重试（三件事 + 当前列表曲目，全部 force）。
  retry,

  /// 重新进入播放历史 / 本地歌曲：按最近播放重排。
  resortHistory,
}

/// 一条加载意图。
///
/// [force] 只用于失败重试；[playlistId] 只在需要列表曲目的意图上出现。
class CollectionLibraryLoad {
  const CollectionLibraryLoad.startup()
    : kind = CollectionLibraryLoadKind.startup,
      playlistId = null,
      force = false;

  const CollectionLibraryLoad.playlistTracks(int this.playlistId)
    : kind = CollectionLibraryLoadKind.playlistTracks,
      force = false;

  const CollectionLibraryLoad.retry({this.playlistId})
    : kind = CollectionLibraryLoadKind.retry,
      force = true;

  const CollectionLibraryLoad.resortHistory()
    : kind = CollectionLibraryLoadKind.resortHistory,
      playlistId = null,
      force = false;

  final CollectionLibraryLoadKind kind;

  /// 需要读取曲目的列表 id（列表清单类意图为 null）。
  final int? playlistId;

  /// 是否丢弃旧缓存重查（失败重试）。
  final bool force;
}

/// 合集会话读取 / 加载资料库的窄端口。
///
/// 只有两件事加一个转换助手：读一帧快照、发一条加载意图、把历史条目还原成
/// 领域曲目（本地歌曲合集的缓存行判定要用）。`LibraryProvider` 的写入口
/// （收藏 / 列表 CRUD / 播放）不从这里过；测试直接用假实现，不必构造真实
/// provider 与播放器。
abstract interface class CollectionLibrary {
  /// 读取一帧快照。[playlistId] 非空时同时带上该列表的曲目视图。
  CollectionLibrarySnapshot snapshot({int? playlistId});

  /// 请求加载 / 刷新；可在 build 内调用（provider 内部把通知推迟到微任务）。
  void load(CollectionLibraryLoad request);

  /// 历史条目 → 领域曲目。
  Track trackFromHistoryEntry(PlayHistoryEntry entry);
}

/// [CollectionLibrary] 的生产实现：把快照 / 意图映射到 [LibraryProvider]。
///
/// 值（列表 / 历史 / 读取阶段）来自 UI 正在 watch 的 [LibraryState]，命令与
/// 列表曲目视图落在控制器上；两者都指向组合根登记的同一实例。
class LibraryCollectionReader implements CollectionLibrary {
  LibraryCollectionReader(this._state, this._provider);

  final LibraryState _state;
  final LibraryProvider _provider;

  @override
  CollectionLibrarySnapshot snapshot({int? playlistId}) {
    return CollectionLibrarySnapshot(
      playlists: _state.playlists,
      history: _state.history,
      playlistsState: _state.playlistsState,
      historyState: _state.historyState,
      playlistTracks: playlistId == null
          ? null
          : _provider.playlistTracksView(playlistId),
    );
  }

  @override
  void load(CollectionLibraryLoad request) {
    switch (request.kind) {
      case CollectionLibraryLoadKind.startup:
      case CollectionLibraryLoadKind.retry:
        _provider.refreshPlaylists(force: request.force);
        _provider.ensureFavoritesLoaded(force: request.force);
        _provider.refreshHistory(force: request.force);
      case CollectionLibraryLoadKind.playlistTracks:
        break;
      case CollectionLibraryLoadKind.resortHistory:
        _provider.resortHistoryByRecency();
    }
    final playlistId = request.playlistId;
    if (playlistId != null) {
      _provider.ensurePlaylistTracks(playlistId, force: request.force);
    }
  }

  @override
  Track trackFromHistoryEntry(PlayHistoryEntry entry) =>
      _provider.trackFromHistoryEntry(entry);
}

/// 设备本地缓存索引的一帧快照（本地歌曲合集的输入）。
///
/// 用快照而不是 store：会话与单测都不感知索引实现；`initialized=false` 时
/// 本地歌曲显示加载态，避免先闪空态。
class CollectionCacheIndex {
  const CollectionCacheIndex({
    this.entries = const [],
    this.initialized = true,
    this.revision = 0,
  });

  final List<LocalCacheIndexEntry> entries;
  final bool initialized;
  final int revision;
}

/// 下载能力的一帧快照（本地歌曲合集的输入）。
///
/// 用快照而不是 `DownloadRecords`：会话与单测都不感知记录实现。
class CollectionDownloads {
  const CollectionDownloads({
    required this.records,
    required this.supported,
    required this.initialized,
    this.recordsRevision = 0,
  });

  /// 下载 / 导入能力不可用（合集不出现，也不产生缓存行）。
  const CollectionDownloads.unavailable()
    : records = const <DownloadedTrack>[],
      supported = false,
      initialized = true,
      recordsRevision = 0;

  final List<DownloadedTrack> records;
  final bool supported;
  final bool initialized;

  /// 下载记录 revision（记录快照变化的失效信号）。
  final int recordsRevision;
}

/// 合集展示名（l10n 由页面传入；会话不依赖 BuildContext）。
class CollectionNames {
  const CollectionNames({
    required this.favorites,
    required this.history,
    required this.localSongs,
    required this.libraryBrowse,
    this.smartLists = const {},
  });

  final String favorites;
  final String history;
  final String localSongs;
  final String libraryBrowse;

  /// 智能列表 id → 展示名。
  final Map<String, String> smartLists;
}

/// 滚动簿记端口：页面持有 ScrollController 与簿记，会话只发意图。
abstract interface class CollectionScrollPort {
  /// 冷启动注入各合集偏移（只覆盖内存值）。
  void restoreOffsets(Map<String, double> offsets);

  /// 落定当前合集键（保存 / 恢复都只作用于它）。
  void activate(String collectionKey);

  /// 内容就绪后调度一次偏移恢复（帧后执行）。
  void restore();

  /// 切换合集前立即落盘当前偏移。
  void flush();
}

/// 一帧的合集输入快照：页面只读一次 provider / 下载 / 缓存版本。
class CollectionSessionInput {
  const CollectionSessionInput({
    required this.library,
    required this.names,
    required this.query,
    this.downloads = const CollectionDownloads.unavailable(),
    this.cacheIndex = const CollectionCacheIndex(),
    this.cacheRevision = -1,
    this.smartRows = const {},
  });

  final CollectionLibrary library;
  final CollectionNames names;

  /// 当前搜索词（由页面输入框持有）。
  final String query;

  final CollectionDownloads downloads;

  /// 设备本地缓存索引快照（本地歌曲缓存行的唯一候选来源）。
  final CollectionCacheIndex cacheIndex;

  /// 音频缓存 revision（清缓存 / LRU 淘汰后变化）。
  final int cacheRevision;

  /// 智能列表 id → 已投影的行（设备本地虚拟数据，不落库）。
  final Map<String, List<CollectionRow>> smartRows;
}

/// [CollectionSession.sync] 一帧解析出的完整输入。
///
/// 弹层计数 / 失败重试这类命令只读调用方传入的帧：资料库端口、快照、下载 /
/// 缓存输入与落库列表 id 都是同一帧的值，不再依赖「先 sync 一次」留在会话
/// 里的隐藏状态。
@immutable
class CollectionFrame {
  const CollectionFrame({
    required this.library,
    required this.snapshot,
    required this.downloads,
    required this.cacheIndex,
    required this.cacheRevision,
    required this.playlistId,
  });

  final CollectionLibrary library;

  /// 该帧读取的资料库快照（含当前列表的曲目视图）。
  final CollectionLibrarySnapshot snapshot;

  final CollectionDownloads downloads;
  final CollectionCacheIndex cacheIndex;
  final int cacheRevision;

  /// 该帧解析出的落库列表 id（历史 / 本地歌曲为 null）。
  final int? playlistId;
}

/// 合集视图的加载阶段。
enum CollectionViewPhase { loading, ready, failed }

/// 会话每帧交给页面的一个值：视图 + 帧 + 加载态 + 排序态。
class CollectionSessionView {
  const CollectionSessionView({
    required this.view,
    required this.viewWithoutQuery,
    required this.frame,
    required this.phase,
    required this.reorderActive,
    this.error,
  });

  final CollectionView view;

  /// 同合集去掉搜索过滤后的视图：预测返回退出搜索时只用于展示，不改查询词。
  final CollectionView viewWithoutQuery;

  /// 本帧输入；页面把它交回 `ensureLocalSongsReady` / `retry`，命令不读
  /// 会话缓存的上一帧。
  final CollectionFrame frame;

  final CollectionViewPhase phase;
  final bool reorderActive;

  /// 读取失败的原始异常（只用于诊断；UI 展示 l10n 文案 + 重试）。
  final Object? error;

  bool get isLoading => phase == CollectionViewPhase.loading;
  bool get hasFailed => phase == CollectionViewPhase.failed;
}

/// 收藏 / 历史页共用会话的不可变快照。
///
/// 字段名沿用旧 [CollectionSession] 的公开 getter；需要当前视图的命令
/// （`allSelected` / `selectedRows` / `isSelected`）仍落在会话上。
@immutable
class CollectionSessionState {
  const CollectionSessionState({
    required this.selectedId,
    required this.selecting,
    required this.selectedCount,
    required this.searching,
    required this.reordering,
    required this.sort,
    required this.collectionOrder,
    required this.localSongsCount,
    required this.selectionAnchorKey,
  });

  final int selectedId;
  final bool selecting;
  final int selectedCount;
  final bool searching;
  final bool reordering;
  final CollectionTrackSort sort;
  final List<String> collectionOrder;
  final int localSongsCount;
  final String? selectionAnchorKey;
}

/// 把「当前合集」的状态机从页面里拿出来：恢复 / 校准 / 模式 / 选择 / 加载
/// 组合 / 滚动激活只在这里发生。
///
/// 对外形态是「不可变快照 + 会话命令」：页面读 [state]，通知走 [changes]。
class CollectionSession implements SnapshotSource<CollectionSessionState> {
  CollectionSession({
    LibraryCollections? collections,
    CollectionPresenter? presenter,
    this._scroll,
    CachedAudioTrackIdsLookup? loadCachedAudioTrackIds,
  }) : _collections = collections ?? LibraryCollections(),
       _presenter = presenter ?? CollectionPresenter(),
       _localSongs = LocalSongsCollection(
         loadCachedAudioTrackIds:
             loadCachedAudioTrackIds ?? _noCachedAudioTracks,
       ) {
    _selection.changes.addListener(_forwardChange);
    _localSongs.changes.addListener(_forwardChange);
  }

  final LibraryCollections _collections;
  final CollectionPresenter _presenter;
  final CollectionScrollPort? _scroll;
  final LocalSongsCollection _localSongs;

  /// 变更信号（替代 `ChangeNotifier.notifyListeners` 的订阅面）。
  final SnapshotSignal _changes = SnapshotSignal();

  /// 多选状态机（选择按行 key 保存，见 [CollectionSelection]）。
  final CollectionSelection _selection = CollectionSelection();

  int _selectedId = LibraryCollections.unset;
  List<String> _collectionOrder = const <String>[];
  CollectionTrackSort _sort = CollectionTrackSort.added;
  bool _searching = false;
  bool _reordering = false;

  /// 冷启动持久化恢复是否已完成（完成前不跑默认合集校准）。
  bool _restored = false;
  bool _restoreStarted = false;

  /// 恢复的选集是否已按首次加载的合集列表校准过（失效选集只回退一次）。
  bool _calibrated = false;

  /// 首帧加载是否已请求（playlists / favorites / history 只自动触发一次）。
  bool _startupRequested = false;

  bool _disposed = false;

  /// 最近一次 sync 的资料库端口：切换合集 / 页面重新可见的事件意图用它。
  /// 命令（弹层计数 / 重试）不再从这里读快照，只读调用方交回的
  /// [CollectionFrame]。
  CollectionLibrary? _library;

  /// 当前滚动键与是否已为它调度过恢复（同一合集只恢复一次）。
  String? _scrollKey;
  bool _scrollReady = false;

  /// 上一帧投影的视图：identical 时可见行集合没变，选择集无需全量重扫。
  CollectionView? _lastView;

  Future<void>? _restoreFuture;

  /// 多选状态机（测试直接驱动纯选择语义用；生产代码只走本类的选择意图）。
  @visibleForTesting
  CollectionSelection get selection => _selection;

  int get selectedId => _selectedId;
  bool get selecting => _selection.state.isSelecting;
  int get selectedCount => _selection.state.selectedCount;
  bool get searching => _searching;
  bool get reordering => _reordering;
  CollectionTrackSort get sort => _sort;

  /// 不可变快照：View Model / 页面读它，通知走 [changes]。
  @override
  CollectionSessionState get state => CollectionSessionState(
    selectedId: _selectedId,
    selecting: _selection.state.isSelecting,
    selectedCount: _selection.state.selectedCount,
    searching: _searching,
    reordering: _reordering,
    sort: _sort,
    collectionOrder: List.unmodifiable(_collectionOrder),
    localSongsCount: _localSongs.count,
    selectionAnchorKey: _selection.state.anchorKey,
  );

  @override
  Listenable get changes => _changes;

  /// 清空多选（Esc / 关闭多选栏 / 切换合集 / 批量写入成功后）。
  void clearSelection() => _selection.clear();

  /// 选中当前视图的全部可见行（多选栏「全选」）。
  void selectAllVisible(CollectionView view) =>
      _selection.selectAll([for (final row in view.visibleRows) row.key]);

  /// 范围选择（触摸端长按端点 / 桌面 Shift）：选中锚点到 [key] 的闭区间。
  ///
  /// 锚点由上一次普通点击 / 长按落下（见 [selectRow] / [handleRowTap]）；
  /// 没有锚点或目标行不在当前可见列表时不做任何事。
  void selectRangeTo(CollectionView view, String key) => _selection
      .selectRangeTo(key, [for (final row in view.visibleRows) row.key]);

  /// 当前范围锚点；长按第二段手势只在有锚点时解释为区间。
  String? get selectionAnchorKey => _selection.state.anchorKey;

  /// 某一行是否选中（行渲染读取，生产代码不直接碰选择状态机）。
  bool isSelected(String key) => _selection.isSelected(key);

  /// 合集自定义顺序（持久化键 `favorites` / `history` / `downloads` /
  /// `playlist:<id>`）。
  List<String> get collectionOrder => _collectionOrder;

  /// 本地歌曲合集当前行数（合集弹层计数与列表行数同源）。
  int get localSongsCount => _localSongs.count;

  /// 冷启动恢复：合集顺序 + 上次选中的合集 + 各合集滚动位置。
  ///
  /// 三者就绪前 [_restored] 为 false，默认合集回退与失效校准都不会执行——
  /// 否则恢复的选集会被默认解析覆盖。幂等；页面在 initState 调一次即可。
  Future<void> start() => _restoreFuture ??= _restore();

  Future<void> _restore() async {
    _restoreStarted = true;
    final order = await _collections.loadOrder();
    final selection = await _collections.loadSelection();
    final offsets = await _collections.loadScrollOffsets();
    if (_disposed) return;
    _collectionOrder = order;
    if (selection != null) _selectedId = selection;
    _scroll?.restoreOffsets(offsets);
    _restored = true;
    _notify();
  }

  /// 每帧调用一次：解析身份、触发加载、组合加载态并投影可见行。
  ///
  /// 可在 build 内调用：内部触发的 provider 通知都推迟到微任务
  /// （`ensurePlaylistTracks` 自带微任务；启动加载也走微任务）。
  CollectionSessionView sync(CollectionSessionInput input) {
    final library = input.library;
    _library = library;
    _ensureStartupLoads(library);
    if (!_restoreStarted) unawaited(start());

    // 先读不带曲目的一帧：选集身份要由列表清单解析，解析完才知道该读哪个
    // 列表的曲目。两次读取都是同一个同步值，不存在等前一帧的顺序依赖。
    final base = library.snapshot();
    final playlists = base.playlists;
    final favoritesId = LibraryCollections.favoritesPlaylistId(playlists);
    final identity = _identityFor(input, playlists, favoritesId);
    _calibrate(input, identity, base);

    final selectedPlaylistId = identity.playlistId;
    var snapshot = base;
    PlaylistTracksView? tracksView;
    if (selectedPlaylistId != null) {
      library.load(CollectionLibraryLoad.playlistTracks(selectedPlaylistId));
      snapshot = library.snapshot(playlistId: selectedPlaylistId);
      tracksView = snapshot.playlistTracks;
    }
    final frame = CollectionFrame(
      library: library,
      snapshot: snapshot,
      downloads: input.downloads,
      cacheIndex: input.cacheIndex,
      cacheRevision: input.cacheRevision,
      playlistId: selectedPlaylistId,
    );

    if (identity.isLocalSongs) {
      unawaited(_localSongs.sync(_localSongsInput(frame)));
    }
    final localSongs = identity.isLocalSongs
        ? _localSongs.rows
        : const <CollectionLocalSong>[];
    final tracks = tracksView?.tracks ?? const <PlaylistTrack>[];
    final view = _presenter.viewFor(
      identity: identity,
      tracks: tracks,
      history: snapshot.history,
      localSongs: localSongs,
      smartRows: input.smartRows,
      query: input.query,
      sort: _sort,
    );
    final viewWithoutQuery = input.query.trim().isEmpty
        ? view
        : _presenter.viewFor(
            identity: identity,
            tracks: tracks,
            history: snapshot.history,
            localSongs: localSongs,
            smartRows: input.smartRows,
            query: '',
            sort: _sort,
          );

    // 视图落定即校准选择集：被删除 / 被过滤掉的行不再计数，仍在可见列表
    // 里的行（例如历史前插后的旧行）保持选中。
    //
    // 只有视图换了才需要扫描可见行：presenter 对同一输入返回同一份
    // CollectionView（历史写入不影响收藏视图），identical 即「可见行集合
    // 与顺序都没变」；选择 key 都来自可见行，不会因跳过而留下失效项。
    if (!identical(view, _lastView)) {
      if (!_selection.isIdle) {
        _selection.retainKeys(view.visibleRows.map((row) => row.key));
      }
      _lastView = view;
    }

    // 加载组合：首帧列表 / 当前列表曲目 / 历史首载 / 本地歌曲联结，
    // 四个来源合成一个阶段，页面只判断 loading 与否。
    final initialLoading =
        snapshot.playlists.isEmpty && snapshot.playlistsState.isLoading;
    final tracksLoading =
        !identity.isHistory &&
        !identity.isLocalSongs &&
        !identity.isSmartList &&
        selectedPlaylistId != null &&
        (tracksView?.loading ?? false);
    final historyLoading =
        identity.isHistory &&
        snapshot.history.isEmpty &&
        snapshot.historyState.isLoading;
    final localSongsLoading = identity.isLocalSongs && _localSongs.loading;
    final loading =
        initialLoading || tracksLoading || historyLoading || localSongsLoading;
    final failure = loading
        ? null
        : _readFailure(
            snapshot: snapshot,
            identity: identity,
            selectedPlaylistId: selectedPlaylistId,
            tracksView: tracksView,
          );
    final phase = loading
        ? CollectionViewPhase.loading
        : failure != null
        ? CollectionViewPhase.failed
        : CollectionViewPhase.ready;
    final reorderActive =
        _reordering && view.isCustom && !_searching && view.visibleCount >= 2;

    // 恢复完成前不调度滚动：持久化偏移可能还没到，先恢复会错过它。
    _activateScroll(
      view.collectionKey,
      contentReady: phase == CollectionViewPhase.ready && _restored,
    );

    return CollectionSessionView(
      view: view,
      viewWithoutQuery: viewWithoutQuery,
      frame: frame,
      phase: phase,
      reorderActive: reorderActive,
      error: failure,
    );
  }

  /// 当前合集「没有可显示数据」的读取失败；有旧缓存时仍按 ready 展示
  /// 旧值（provider 的读取阶段已按此口径收口）。
  Object? _readFailure({
    required CollectionLibrarySnapshot snapshot,
    required CollectionIdentity identity,
    required int? selectedPlaylistId,
    required PlaylistTracksView? tracksView,
  }) {
    if (identity.isHistory) {
      return snapshot.history.isEmpty && snapshot.historyState.isFailed
          ? snapshot.historyState.error
          : null;
    }
    if (identity.isSmartList || identity.isLibraryBrowse) return null;
    if (identity.isLocalSongs) {
      // 本地歌曲以下载 / 导入记录 + 缓存索引为准，缓存目录列举失败不影响
      // 列表可用。
      return null;
    }
    // 收藏 / 自建列表都要落库 id 才读得到曲目：取不到说明列表清单本身
    // 没加载成功（或选中的列表已不存在）。
    if (selectedPlaylistId == null) {
      return snapshot.playlistsState.isFailed
          ? snapshot.playlistsState.error
          : null;
    }
    if (tracksView != null && tracksView.failed) return tracksView.state.error;
    if (snapshot.playlists.isEmpty && snapshot.playlistsState.isFailed) {
      return snapshot.playlistsState.error;
    }
    return null;
  }

  /// 合集弹层打开前把缓存行重算到当前输入（计数与列表行数同源）。
  ///
  /// 只读传入帧：页面把当前 [CollectionSessionView.frame] 交回来，弹层从
  /// 别的合集打开时也按打开这一帧的下载 / 缓存输入算计数，不看会话里是否
  /// 留下了另一帧。签名未变时 [LocalSongsCollection.sync] 零等待复用上一轮
  /// 结果。
  Future<void> ensureLocalSongsReady(CollectionFrame frame) =>
      _localSongs.sync(_localSongsInput(frame));

  /// 读取失败后的重试：合集清单 / 历史 / 当前列表曲目全部按 force 重查，
  /// 本地歌曲联结也按传入帧重跑。成功路径由 provider / local songs 的
  /// 通知驱动页面重建，这里不额外改状态。
  ///
  /// 只读传入帧：失败态页面把渲染失败那一帧交回来，列表 id 与本地歌曲输入
  /// 不会因为期间又 sync 过别的合集而错位。
  void retry(CollectionFrame frame) {
    if (_disposed) return;
    frame.library.load(
      CollectionLibraryLoad.retry(playlistId: frame.playlistId),
    );
    unawaited(_localSongs.sync(_localSongsInput(frame)));
  }

  /// 多选批量写入：成功（含无变化）才清空选择；失败保留选择，交给页面
  /// 提示并把结果原样返回。
  Future<LibraryMutationOutcome> applySelection(
    CollectionView view,
    Future<LibraryMutationOutcome> Function(List<CollectionRow> rows) write,
  ) async {
    final rows = selectedRows(view);
    if (rows.isEmpty) return const LibraryMutationOutcome.unchanged();
    final outcome = await write(rows);
    if (outcome.isSuccess) _selection.clear();
    return outcome;
  }

  /// 切换到指定合集：落盘旧合集滚动位置 → 选集 → 退出搜索/排序编辑态 →
  /// 持久化选择 → 清空多选。返回是否真的切换了（同一合集为 false）。
  bool selectCollection(int id) {
    if (_disposed || _selectedId == id) return false;
    // 切换前先落盘当前合集的滚动位置（控制器即将换内容）。
    _scroll?.flush();
    _selectedId = id;
    _searching = false;
    _reordering = false;
    _selection.clear();
    unawaited(_collections.saveSelection(id));
    // 重新进入播放历史 / 本地歌曲：顺序按最近播放刷新（停留期间冻结，
    // 见 LibraryProvider 的历史合并策略）。
    if (id == LibraryCollections.historySentinel ||
        id == LibraryCollections.downloadsSentinel) {
      _library?.load(const CollectionLibraryLoad.resortHistory());
    }
    _notify();
    return true;
  }

  /// 合集弹层拖动排序落位。
  void reorderCollections(List<String> keys) {
    _collectionOrder = List<String>.of(keys);
    unawaited(_collections.saveOrder(keys));
    _notify();
  }

  /// 滚动偏移落盘（簿记的持久化回调）：与会话共用同一份合集存储。
  Future<void> persistScrollOffsets(Map<String, double> offsets) =>
      _collections.saveScrollOffsets(offsets);

  void openSearch() {
    if (_disposed || _searching) return;
    _searching = true;
    _notify();
  }

  /// 退出搜索：过滤条件清空后可见列表回到全量，区间锚点失效。
  void exitSearch() {
    if (!_searching) return;
    _searching = false;
    _selection.clearAnchor();
    _notify();
  }

  /// 搜索词变化：可见列表改变，锚点失效（选择保留，由 [sync] 校准）。
  void onQueryChanged() => _selection.clearAnchor();

  /// 排序改变可见顺序：锚点失效。
  void setSort(CollectionTrackSort sort) {
    final changed = _sort != sort;
    _sort = sort;
    _selection.clearAnchor();
    if (changed) _notify();
  }

  /// 进入「调整顺序」：退出搜索、回到自然顺序、清空多选。
  void enterReorder() {
    if (_disposed || _reordering) return;
    _searching = false;
    _sort = CollectionTrackSort.added;
    _reordering = true;
    _selection.clear();
    _notify();
  }

  void exitReorder() {
    if (!_reordering) return;
    _reordering = false;
    _notify();
  }

  /// 页面重新可见（壳层切回本页）：刷新历史顺序。
  void onPageVisible() =>
      _library?.load(const CollectionLibraryLoad.resortHistory());

  /// 长按进入多选。
  void selectRow(String key) => _selection.select(key);

  /// 行点击的选择语义：返回 true = 已被多选接管（调用方不点播）。
  bool handleRowTap(
    String key,
    CollectionView view, {
    bool ctrl = false,
    bool shift = false,
  }) {
    if (_selection.applyModifiers(
      key,
      visibleKeys: [for (final row in view.visibleRows) row.key],
      ctrl: ctrl,
      shift: shift,
    )) {
      return true;
    }
    if (_selection.state.isSelecting) {
      _selection.toggle(key);
      return true;
    }
    return false;
  }

  /// 当前视图内的选中行（可见顺序）。
  List<CollectionRow> selectedRows(CollectionView view) =>
      _selection.selectedFrom(view.visibleRows, keyOf: (row) => row.key);

  /// 全部可见行是否都已选中（表头三态用）。
  bool? allSelected(CollectionView view) =>
      _selection.allSelectedFor(view.visibleRows.map((row) => row.key));

  /// 一行应有哪些行动作（页面只负责把种类接成具体流程）。
  List<CollectionRowActionSpec> rowActionsFor(
    CollectionRow row,
    CollectionView view,
  ) => _presenter.rowActionsFor(row, view.identity);

  CollectionIdentity _identityFor(
    CollectionSessionInput input,
    List<PlaylistInfo> playlists,
    int? favoritesId,
  ) => _presenter.identityFor(
    selectedId: _selectedId,
    playlists: playlists,
    favoritesId: favoritesId,
    favoritesName: input.names.favorites,
    historyName: input.names.history,
    localSongsName: input.names.localSongs,
    libraryBrowseName: input.names.libraryBrowse,
    smartListNames: input.names.smartLists,
  );

  /// 恢复的选集校准：首次合集列表加载完成后，若持久化选集已不存在
  /// （列表被删 / 下载能力不可用）或尚未选择，则采用默认解析结果并落盘。
  ///
  /// 只校准一次——链接导入后新列表尚未进 `playlists` 时不能被误判为失效，
  /// 也不能因为后续列表增删把用户已经切走的选集拉回去。下载能力要等服务
  /// init 完成再判（首帧 supported 恒为 false）。
  void _calibrate(
    CollectionSessionInput input,
    CollectionIdentity identity,
    CollectionLibrarySnapshot snapshot,
  ) {
    if (_calibrated || !_restored) return;
    final playlists = snapshot.playlists;
    if (playlists.isEmpty && snapshot.playlistsState.isLoading) return;
    // 列表清单都没读成功：此时「选中列表不存在」是失败造成的假象，
    // 不能把恢复的选集覆盖成默认值（重试成功后还要按原选集恢复）。
    if (snapshot.playlistsState.isFailed) return;
    if (!input.downloads.initialized) return;
    _calibrated = true;

    final previous = _selectedId;
    final valid =
        previous == LibraryCollections.unset ||
        previous == LibraryCollections.favoritesSentinel ||
        previous == LibraryCollections.historySentinel ||
        previous == LibraryCollections.libraryBrowseSentinel ||
        LibraryCollections.isSmartSentinel(previous) ||
        (previous == LibraryCollections.downloadsSentinel &&
            input.downloads.supported) ||
        playlists.any((playlist) => playlist.id == previous);
    if (!valid || previous == LibraryCollections.unset) {
      // identity 已按默认策略解析：本帧就用它，不需要再来一次 post-frame
      // setState（那会让页面先闪一帧错误的合集）。
      _selectedId = identity.selectedId;
      unawaited(_collections.saveSelection(identity.selectedId));
    }
  }

  void _ensureStartupLoads(CollectionLibrary library) {
    if (_startupRequested) return;
    _startupRequested = true;
    // 首次刷新会同步 notify：推迟到微任务，避免在 build 期通知 provider
    // 的监听者（provider 的 refresh* 在第一个 await 前就通知）。
    unawaited(
      Future<void>.microtask(() {
        if (_disposed) return;
        library.load(const CollectionLibraryLoad.startup());
      }),
    );
  }

  LocalSongsInput _localSongsInput(CollectionFrame frame) {
    return LocalSongsInput(
      indexEntries: frame.cacheIndex.entries,
      indexInitialized: frame.cacheIndex.initialized,
      indexRevision: frame.cacheIndex.revision,
      downloads: frame.downloads.records,
      supported: frame.downloads.supported,
      initialized: frame.downloads.initialized,
      recordsRevision: frame.downloads.recordsRevision,
      cacheRevision: frame.cacheRevision,
    );
  }

  /// 合集键 / 恢复时机由会话决定；簿记只负责实际保存与恢复。
  void _activateScroll(String key, {required bool contentReady}) {
    if (_scrollKey != key) {
      _scrollKey = key;
      _scrollReady = false;
      _scroll?.activate(key);
    }
    if (contentReady && !_scrollReady) {
      _scrollReady = true;
      _scroll?.restore();
    }
  }

  void _forwardChange() => _notify();

  void _notify() {
    if (!_disposed) _changes.notify();
  }

  static Future<Set<TrackId>> _noCachedAudioTracks(List<Track> tracks) async =>
      const <TrackId>{};

  void dispose() {
    _disposed = true;
    _selection.changes.removeListener(_forwardChange);
    _localSongs.changes.removeListener(_forwardChange);
    _localSongs.dispose();
  }
}

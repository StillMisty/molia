/// 曲库聚合读模型：专辑 / 歌手浏览索引、重复组与七个智能列表。
///
/// 输入来自资料库（收藏 + 全部列表）、下载记录、播放历史与统计；一次聚合
/// 读取后在内存里构建，输入 revision 变化防抖 150ms 重建，旧快照保持可见。
/// 只服务 UI，不写数据库、不进入同步。
library;

import 'dart:async';
import 'dart:collection';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../app/perf/data_path_trace.dart';
import '../data/library/favorite_fact.dart';
import '../data/library_repository.dart';
import '../data/play_statistics_repository.dart';
import '../domain/models/download.dart';
import '../domain/models/library.dart';
import '../domain/models/library_browse.dart';
import '../domain/models/play_statistics.dart';
import '../domain/models/smart_lists.dart';
import '../services/download/download_records.dart';
import 'collection_presenter.dart';
import 'library_provider.dart';
import '../app/bootstrap/runtime_providers.dart';
import 'app_providers.dart';
import 'local_songs_collection.dart';

part 'local_library_provider.g.dart';

/// 曲库浏览快照（只含 UI 需要的聚合索引）。
class LibraryBrowseSnapshot {
  const LibraryBrowseSnapshot({required this.index});

  final LibraryBrowseIndex index;
}

/// 曲库聚合读模型对 UI 暴露的不可变快照。
@immutable
class LocalLibraryState {
  const LocalLibraryState({
    required this.snapshot,
    required this.smartRows,
    required this.mostPlayedMetric,
  });

  static const LocalLibraryState empty = LocalLibraryState(
    snapshot: null,
    smartRows: {},
    mostPlayedMetric: SmartListMetric.playCount,
  );

  final LibraryBrowseSnapshot? snapshot;
  final Map<String, List<CollectionRow>> smartRows;
  final SmartListMetric mostPlayedMetric;

  LocalLibraryState copyWith({
    LibraryBrowseSnapshot? snapshot,
    Map<String, List<CollectionRow>>? smartRows,
    SmartListMetric? mostPlayedMetric,
  }) => LocalLibraryState(
    snapshot: snapshot ?? this.snapshot,
    smartRows: smartRows ?? this.smartRows,
    mostPlayedMetric: mostPlayedMetric ?? this.mostPlayedMetric,
  );
}

@Riverpod(keepAlive: true, name: 'localLibraryDebounceProvider')
Duration localLibraryDebounce(Ref ref) => const Duration(milliseconds: 150);

/// 曲库聚合读取的「资料库」输入；测试 / 性能场景可替换为真实内存库。
@Riverpod(keepAlive: true, name: 'localLibraryLibraryProvider')
LibraryProvider localLibraryLibrary(Ref ref) =>
    ref.read(libraryControllerProvider);

@Riverpod(keepAlive: true, name: 'localLibraryIsolateThresholdProvider')
int localLibraryIsolateThreshold(Ref ref) => 2000;

@Riverpod(keepAlive: true, name: 'localLibraryProvider')
class LocalLibraryProvider extends _$LocalLibraryProvider {
  LibraryRepository? repository;
  DownloadRecords? downloads;
  LibraryProvider? library;
  PlayStatisticsRepository? statistics;
  late Duration debounce;

  late int isolateThreshold; // 超过该行数时搬到 isolate 构建（测试注入小值）。
  @override
  LocalLibraryState build() {
    _disposed = false;
    _paused = false;
    repository = ref.read(appRuntimeProvider).maybe<LibraryRepository>();
    downloads = ref.read(downloadRecordsControllerProvider);
    library = ref.read(localLibraryLibraryProvider);
    statistics = ref.read(appRuntimeProvider).maybe<PlayStatisticsRepository>();
    debounce = ref.watch(localLibraryDebounceProvider);
    isolateThreshold = ref.watch(localLibraryIsolateThresholdProvider);
    final repo = repository;
    final stats = statistics;
    final lib = library;
    final dl = downloads;
    if (repo == null || stats == null || lib == null || dl == null) {
      return LocalLibraryState.empty;
    }
    _subscriptions = [
      repo.changes.listen(_onLibraryChange),
      stats.changes.listen((_) => schedule(browse: false, stats: true)),
    ];
    dl.changes.addListener(_onDownloadsChanged);
    lib.changes.addListener(_onLibraryProviderChanged);
    ref.onDispose(() {
      _disposed = true;
      _cacheGeneration++;
      _timer?.cancel();
      for (final subscription in _subscriptions) {
        unawaited(subscription.cancel());
      }
      dl.changes.removeListener(_onDownloadsChanged);
      lib.changes.removeListener(_onLibraryProviderChanged);
    });
    schedule();
    return LocalLibraryState.empty;
  }

  LibraryBrowseSnapshot? get snapshot => state.snapshot;
  Map<String, List<CollectionRow>> get smartRows => state.smartRows;
  SmartListMetric get mostPlayedMetric => _mostPlayedMetric;

  SmartListMetric _mostPlayedMetric = SmartListMetric.playCount;

  /// 「最常播放」指标：设备本地 UI 状态，切换后重建列表。
  void setMostPlayedMetric(SmartListMetric metric) {
    if (_mostPlayedMetric == metric) return;
    _mostPlayedMetric = metric;
    state = state.copyWith(mostPlayedMetric: metric);
    _smartDirtyDeps |= _SmartListDeps.metric;
    unawaited(refresh());
  }

  LibraryBrowseSnapshot? _snapshot;
  Map<String, List<CollectionRow>> _smartRows = const {};
  Timer? _timer;
  bool _running = false;
  bool _again = false;
  bool _disposed = false;

  /// 当前在途 refresh 的完成信号：恢复可见时若要等在途读取结束再立即补跑，
  /// 不能只靠 `_again` + 150ms 防抖。
  Completer<void>? _activeRun;

  /// 应用不可见（移动端退后台 / 桌面托盘或最小化）时暂停重建：事件只置
  /// 失效标记，不排计时器；恢复可见后由 [resumeFromBackground] 合并补一次。
  bool _paused = false;

  /// 暂停代际：每次进入后台递增，即使读取完成前已经恢复可见，后台前开始
  /// 的 refresh 也不能把结果发布出来。
  int _pauseGeneration = 0;

  /// 释放缓存时递增：释放前已开始的读取在 await 落地后作废，不能把旧结果
  /// 或旧缓存写回刚释放的 provider。
  int _cacheGeneration = 0;

  /// 已读入的输入：只有对应部分失效时才重读，其余直接复用。
  LibraryBrowseIndex? _browseIndex;

  /// 上一次构建索引用的输入。单曲收藏切换只改这里的一行后重建，
  /// 不重读 `playlist_tracks`；常驻 ~1 万个小对象，raw 仍是 DB 原串。
  BrowseSource? _browseSource;

  /// 下次 refresh 必须整库重读（批量 / 换源 / 同步 / 导入 / 下载变化）。
  bool _browseNeedsFullReload = true;

  /// 智能列表按依赖失效：历史变化只重建 recentlyPlayed / neverPlayed，
  /// 不为了这一次写入把 neverPlayed 的全库行对象重新分配一遍。
  int _smartDirtyDeps = _SmartListDeps.all;

  /// 首次发布前没有可复用的列表，必须全量构建。
  bool _smartRowsPublished = false;

  /// 诊断 / 测试用：各智能列表真正重建的次数（复用旧列表不计）。
  final Map<String, int> _smartBuildCounts = {};

  List<PlayStatTrackEntry> _stats = const [];
  List<PlayStatTrackEntry> _statsByTime = const [];

  /// 上一次 neverPlayed 真正构建时的已播键集合与浏览索引。
  /// 重复播放已在集合里的曲目 / 统计事件不改变集合时不重建全库行对象。
  Set<String>? _neverPlayedPlayedKeys;
  LibraryBrowseIndex? _neverPlayedIndex;

  /// 上一次聚合时看到的列表清单 / 历史引用，用来过滤资料库 provider 的
  /// 无关通知（加载态、收藏补丁、缓存释放都会 notify，但数据引用没变）。
  List<PlayHistoryEntry>? _seenHistory;
  List<PlaylistInfo>? _seenPlaylists;

  bool _browseDirty = true;
  bool _statsDirty = true;

  List<StreamSubscription<Object?>> _subscriptions = const [];

  /// 测试用：某智能列表自本次 provider 生命周期内真正重建的次数。
  @visibleForTesting
  int debugSmartListBuildCount(String id) => _smartBuildCounts[id] ?? 0;

  /// 按失效范围标记输入并防抖重建；旧快照在完成前保持可见。
  ///
  /// [browse] 是整库浏览索引输入（收藏 + 全部列表 + 下载，需要重读
  /// `playlist_tracks`）；单曲收藏切换走缓存增量，不经过本方法。[stats] 是
  /// 统计榜与已听曲目集合。单条播放历史只影响智能列表行，两者都可以不传，
  /// 但必须通过 [smartDeps] 标明智能列表依赖的输入类别。
  void schedule({bool browse = true, bool stats = true, int smartDeps = 0}) {
    if (_disposed || repository == null || statistics == null) return;
    if (browse) {
      _browseDirty = true;
      _browseNeedsFullReload = true;
      smartDeps |= _SmartListDeps.browse;
    }
    if (stats) {
      _statsDirty = true;
      smartDeps |= _SmartListDeps.stats;
    }
    // 默认不传标志的调用按「所有智能列表输入都可能变了」处理，不静默丢刷新。
    if (!browse && !stats && smartDeps == 0) {
      smartDeps = _SmartListDeps.all;
    }
    _smartDirtyDeps |= smartDeps;
    _armTimer();
  }

  void _armTimer() {
    if (_paused || _disposed) return;
    _timer?.cancel();
    _timer = Timer(debounce, () {
      _timer = null;
      unawaited(refresh());
    });
  }

  /// 应用不可见（退后台 / 托盘隐藏 / 最小化）时暂停聚合重建。
  ///
  /// 只取消待执行的计时器；之后到达的历史 / 统计 / 列表事件仍然记入失效
  /// 标记，但不会排计时器或触发数据库读取。恢复可见时由
  /// [resumeFromBackground] 补一次。
  void pauseForBackground() {
    if (_disposed || _paused) return;
    _paused = true;
    _pauseGeneration++;
    _timer?.cancel();
    _timer = null;
  }

  /// 恢复可见：结束后台暂停；后台期间累积的失效输入合并成一次刷新。
  ///
  /// 若进入后台前已有在途读取，先等它结束（其结果按暂停代际作废并恢复
  /// 失效标记），随后立即补跑一次，而不是只排 150ms 防抖计时器。
  Future<void> resumeFromBackground() async {
    if (_disposed || !_paused) return;
    _paused = false;
    while (_running) {
      final active = _activeRun;
      if (active == null) break;
      await active.future;
    }
    if (_disposed) return;
    if (!_hasPendingWork) return;
    await refresh();
  }

  bool get _hasPendingWork =>
      _browseDirty || _statsDirty || _smartDirtyDeps != 0 || _again;

  /// 释放可重建缓存（托盘隐藏 / 系统低内存时由内存守卫调用）。
  ///
  /// 清空内部浏览输入 / 索引 / 快照 / 智能列表行 / 统计榜，并置全量失效
  /// 标记；保留订阅、_mostPlayedMetric、历史 / 列表观察引用以及仓库 /
  /// 资料库 / 历史真值。重新 [schedule] / [refresh] 后按需重建等价结果。
  /// 前台低内存保留已发布 `state` 直到重建替换，避免可见页面闪空；后台
  /// 暂停中（`_paused`）才一并清空已发布快照。在途读取以代际作废。
  void releaseCaches() {
    if (_disposed) return;
    _cacheGeneration++;
    _timer?.cancel();
    _timer = null;
    _browseSource = null;
    _browseIndex = null;
    _snapshot = null;
    _smartRows = const {};
    _smartRowsPublished = false;
    _stats = const [];
    _statsByTime = const [];
    _neverPlayedPlayedKeys = null;
    _neverPlayedIndex = null;
    _browseDirty = true;
    _browseNeedsFullReload = true;
    _statsDirty = true;
    _smartDirtyDeps = _SmartListDeps.all;
    if (_paused && (state.snapshot != null || state.smartRows.isNotEmpty)) {
      state = LocalLibraryState(
        snapshot: null,
        smartRows: const {},
        mostPlayedMetric: _mostPlayedMetric,
      );
    }
    // 可见时按需重建；后台暂停中不排计时器，等恢复可见后的那一次刷新。
    _armTimer();
  }

  /// [releaseCaches] 的别名；生产 releaser 直接调用 [releaseCaches]，
  /// 保留该命名供测试与外部调用方按内存释放语义使用。
  void releaseMemory() => releaseCaches();

  void _onLibraryChange(LibraryChange change) {
    switch (change) {
      case LibraryHistoryChange():
        // 每一次曲目切换都会写一条历史。浏览索引与统计都不受影响，重读整库
        // 只会把 raw 解码和两次统计榜塞进起播链路，收益为零；智能列表也只
        // 重建依赖历史的 recentlyPlayed / neverPlayed。
        schedule(
          browse: false,
          stats: false,
          smartDeps: _SmartListDeps.history,
        );
      case LibraryImportChange():
        schedule();
      case LibraryFavoritesChange(:final toggle):
        if (toggle != null) {
          _applyFavoriteToggle(toggle);
        } else {
          // 批量 / 换源 / 同步 / 导入：无法用单行表达，整库校准。
          schedule(browse: true, stats: false);
        }
      case LibraryPlaylistsChange():
      case LibraryPlaylistTracksChange():
        schedule(browse: true, stats: false);
    }
  }

  /// 单曲收藏切换：只改缓存的 [BrowseSource] 一行再重建索引，不重读整表。
  ///
  /// 行投影的增删 / 位置交给收藏事实的纯函数：浏览行保留惰性 raw，不能直接
  /// 换成事实里的 `PlaylistTrack`，但排序口径必须与收藏列表完全一致。
  /// 取消收藏只删 favorites 里的键；该曲若仍在下载 / 用户列表里，
  /// 重建时的合并优先级（收藏 → 下载 / 导入 → 自建列表）会把它补回来。
  /// 批量 / 换源 / 同步不带 toggle，仍走整库重读；已有整库重读在排队或进行
  /// 中时不能拿旧缓存增量，否则会丢掉那次重读要校准的数据。
  void _applyFavoriteToggle(FavoriteToggle toggle) {
    final source = _browseSource;
    if (source == null || _browseNeedsFullReload || _running) {
      schedule(browse: true, stats: false);
      return;
    }
    if (toggle.favorite && toggle.track == null) {
      schedule(browse: true, stats: false);
      return;
    }
    final favorites = applyFavoriteToggleToProjection(
      rows: source.favorites,
      toggle: toggle,
      wrap: BrowseTrack.fromPlaylistTrack,
    );
    if (identical(favorites, source.favorites)) return;
    _browseSource = BrowseSource(
      favorites: favorites,
      playlists: source.playlists,
      downloads: source.downloads,
    );
    // 只重建索引，不置整库重读标记。
    _browseDirty = true;
    _smartDirtyDeps |= _SmartListDeps.browse;
    _armTimer();
  }

  void _onDownloadsChanged() =>
      schedule(browse: true, stats: false, smartDeps: _SmartListDeps.downloads);

  /// 资料库 provider 的通知远多于真实数据变化：只有历史引用或列表 id 集合
  /// 变了才需要重新聚合（懒加载完成后的首次数据也靠这条兜底）。收藏计数
  /// 补丁会生成新的 `playlists` 列表引用，但 id 集合不变，不应触发整库重读。
  void _onLibraryProviderChanged() {
    if (_disposed) return;
    final history = library!.history;
    final playlists = library!.playlists;
    final playlistsChanged = _playlistIdsChanged(playlists, _seenPlaylists);
    final historyChanged = !identical(history, _seenHistory);
    if (!playlistsChanged && !historyChanged) return;
    _seenHistory = history;
    _seenPlaylists = playlists;
    schedule(
      browse: playlistsChanged,
      stats: false,
      smartDeps: historyChanged ? _SmartListDeps.history : 0,
    );
  }

  static bool _playlistIdsChanged(
    List<PlaylistInfo> current,
    List<PlaylistInfo>? previous,
  ) {
    if (previous == null || current.length != previous.length) return true;
    for (var i = 0; i < current.length; i++) {
      if (current[i].id != previous[i].id) return true;
    }
    return false;
  }

  Future<void> refresh() async {
    if (_disposed || repository == null || statistics == null) return;
    if (_paused) return;
    if (_running) {
      _again = true;
      return;
    }
    _running = true;
    _again = false;
    final generation = _cacheGeneration;
    final pauseGeneration = _pauseGeneration;
    final run = Completer<void>();
    _activeRun = run;
    var needBrowse = false;
    var needBrowseFull = false;
    var needStats = false;
    var needSmartDeps = 0;
    try {
      needBrowse = _browseDirty;
      needBrowseFull = _browseNeedsFullReload;
      needStats = _statsDirty;
      needSmartDeps = _smartDirtyDeps;
      // 先清标记再读：读取期间到达的变化会重新置位，下一轮不会漏。
      _browseDirty = false;
      _browseNeedsFullReload = false;
      _statsDirty = false;
      _smartDirtyDeps = 0;
      if (needBrowse) {
        if (needBrowseFull || _browseSource == null) {
          await _reloadBrowse(generation, pauseGeneration);
        } else {
          await _rebuildBrowseFromSource(
            generation: generation,
            pauseGeneration: pauseGeneration,
          );
        }
      }
      if (_interrupted(generation, pauseGeneration)) {
        _restorePending(
          needBrowse: needBrowse,
          needBrowseFull: needBrowseFull,
          needStats: needStats,
          needSmartDeps: needSmartDeps,
        );
        return;
      }
      if (needStats) await _reloadStats(generation, pauseGeneration);
      if (_interrupted(generation, pauseGeneration)) {
        _restorePending(
          needBrowse: needBrowse,
          needBrowseFull: needBrowseFull,
          needStats: needStats,
          needSmartDeps: needSmartDeps,
        );
        return;
      }
      if (needSmartDeps != 0 || needBrowse || needStats) {
        _publish(smartDeps: needSmartDeps);
      }
    } catch (e) {
      // 读取失败保留失效标记：下一次事件 / 定时器再试，不留「永久缺一块」
      // 的快照（旧快照仍继续展示）。
      _restorePending(
        needBrowse: needBrowse,
        needBrowseFull: needBrowseFull,
        needStats: needStats,
        needSmartDeps: needSmartDeps,
      );
      debugPrint('[Molia] 曲库聚合读取失败: $e');
    } finally {
      _running = false;
      if (identical(_activeRun, run)) _activeRun = null;
      run.complete();
      if (_again && !_disposed && !_paused) {
        _again = false;
        _armTimer();
      }
    }
  }

  /// 本次读取是否已因暂停 / 释放过期：过期结果不能写回缓存或发布。
  bool _interrupted(int generation, int pauseGeneration) =>
      _disposed ||
      generation != _cacheGeneration ||
      _paused ||
      pauseGeneration != _pauseGeneration;

  void _restorePending({
    required bool needBrowse,
    required bool needBrowseFull,
    required bool needStats,
    required int needSmartDeps,
  }) {
    _browseDirty = _browseDirty || needBrowse;
    _browseNeedsFullReload = _browseNeedsFullReload || needBrowseFull;
    _statsDirty = _statsDirty || needStats;
    var deps = _smartDirtyDeps | needSmartDeps;
    if (needBrowse) deps |= _SmartListDeps.browse;
    if (needStats) deps |= _SmartListDeps.stats;
    _smartDirtyDeps = deps;
  }

  Future<void> _reloadBrowse(int generation, int pauseGeneration) async {
    final browseTracks = await repository!.loadBrowseTracks();
    if (_interrupted(generation, pauseGeneration)) return;
    _browseSource = BrowseSource(
      favorites: browseTracks.favorites,
      playlists: browseTracks.playlists,
      downloads: downloads!.downloads,
    );
    await _rebuildBrowseFromSource(
      sourcePath: 'sql',
      generation: generation,
      pauseGeneration: pauseGeneration,
    );
  }

  /// 只用缓存输入重建索引（单曲收藏切换路径，不查库）。
  Future<void> _rebuildBrowseFromSource({
    String sourcePath = 'incremental',
    required int generation,
    required int pauseGeneration,
  }) async {
    final source = _browseSource;
    if (source == null) return;
    final built = await _buildBrowseIndex(source, sourcePath: sourcePath);
    if (_interrupted(generation, pauseGeneration)) return;
    _browseIndex = built;
  }

  /// 大库把去重 / 分组 / 排序移到 isolate；小库直接同步构建。
  ///
  /// 直接把 [BrowseSource] 送进 isolate：`BrowseTrack` / `DownloadedTrack` 与
  /// 惰性 raw 壳都只含 String / Map 等纯数据，Dart 直接复制对象即可；额外
  /// 构造一层 wire map 反而会在 UI isolate 上多付一次全量分配。若以后这些
  /// 类型里出现不可发送字段（平台对象、闭包等），`Isolate.run` 会抛错并走
  /// 下面的主线程回退，结果仍然可用。
  Future<LibraryBrowseIndex> _buildBrowseIndex(
    BrowseSource source, {
    required String sourcePath,
  }) {
    final rows = _rowCountOf(source);
    final useIsolate = rows > isolateThreshold;
    // path 只看「这一轮实际走哪条」：isolate 优先于 sql / incremental 来源。
    final path = useIsolate ? 'isolate' : sourcePath;
    return DataPathTrace.async('browse.build', () async {
      if (!useIsolate) return buildBrowseIndex(source);
      try {
        return await Isolate.run(() => buildBrowseIndex(source));
      } catch (e) {
        debugPrint('[Molia] 浏览索引 isolate 构建失败，回退主线程: $e');
        return buildBrowseIndex(source);
      }
    }, fields: () => {'rows': rows, 'path': path});
  }

  static int _rowCountOf(BrowseSource source) {
    var count = source.favorites.length + source.downloads.length;
    for (final playlist in source.playlists) {
      count += playlist.tracks.length;
    }
    return count;
  }

  Future<void> _reloadStats(int generation, int pauseGeneration) async {
    try {
      final (stats, statsByTime) = await (
        statistics!.topTracks(limit: 100),
        statistics!.topTracks(limit: 100, byListening: true),
      ).wait;
      if (_interrupted(generation, pauseGeneration)) return;
      _stats = stats;
      _statsByTime = statsByTime;
    } catch (e) {
      if (_interrupted(generation, pauseGeneration)) return;
      debugPrint('[Molia] 读取听歌统计失败（智能列表降级）: $e');
      _stats = const [];
      _statsByTime = const [];
    }
  }

  void _publish({required int smartDeps}) {
    final index = _browseIndex;
    if (_disposed || index == null || downloads == null || library == null) {
      return;
    }
    DataPathTrace.sync(
      'browse.publish',
      () {
        final downloadList = downloads!.downloads;
        final sources = SmartListSources(
          downloads: downloadList,
          history: library!.history,
          stats: _mostPlayedMetric == SmartListMetric.listeningTime
              ? _statsByTime
              : _stats,
          browse: index,
        );
        final previousRows = _smartRows;
        final dirtyDeps = _smartRowsPublished ? smartDeps : _SmartListDeps.all;
        final nextRows = <String, List<CollectionRow>>{};
        var anyListChanged = false;
        for (final id in SmartListIds.all) {
          final old = previousRows[id];
          if (old != null && (dirtyDeps & _smartDepsFor(id)) == 0) {
            nextRows[id] = old;
            continue;
          }
          Set<String>? playedKeys;
          if (id == SmartListIds.neverPlayed &&
              old != null &&
              (dirtyDeps & _SmartListDeps.browse) == 0 &&
              identical(_neverPlayedIndex, index)) {
            playedKeys = _playedKeysOf(sources);
            if (_neverPlayedUnchanged(index, playedKeys)) {
              nextRows[id] = old;
              if (!_samePlayedKeys(_neverPlayedPlayedKeys, playedKeys)) {
                _neverPlayedPlayedKeys = Set.unmodifiable(playedKeys);
              }
              continue;
            }
          }
          final computed = _rowsFor(id, sources, downloadList);
          if (old != null && _sameSmartRows(old, computed)) {
            nextRows[id] = old;
          } else {
            nextRows[id] = UnmodifiableListView(computed);
            anyListChanged = true;
          }
          if (id == SmartListIds.neverPlayed) {
            _neverPlayedPlayedKeys = Set.unmodifiable(
              playedKeys ?? _playedKeysOf(sources),
            );
            _neverPlayedIndex = index;
          }
        }
        final Map<String, List<CollectionRow>> nextMap =
            !anyListChanged && previousRows.length == SmartListIds.all.length
            ? previousRows
            : Map<String, List<CollectionRow>>.unmodifiable(nextRows);
        final previousSnapshot = _snapshot;
        final nextSnapshot = identical(previousSnapshot?.index, index)
            ? previousSnapshot!
            : LibraryBrowseSnapshot(index: index);
        final snapshotChanged = !identical(nextSnapshot, previousSnapshot);
        final rowsChanged = !identical(nextMap, _smartRows);
        _smartRows = nextMap;
        _smartRowsPublished = true;
        _snapshot = nextSnapshot;
        _seenHistory = library!.history;
        _seenPlaylists = library!.playlists;
        if (!snapshotChanged && !rowsChanged) return;
        state = LocalLibraryState(
          snapshot: _snapshot,
          smartRows: _smartRows,
          mostPlayedMetric: _mostPlayedMetric,
        );
      },
      fields: () => {
        'smart_rows': _smartRows.values.fold<int>(
          0,
          (sum, rows) => sum + rows.length,
        ),
        'index_tracks': index.tracks.length,
      },
    );
  }

  static Set<String> _playedKeysOf(SmartListSources sources) => {
    for (final entry in sources.stats) entry.key,
    for (final entry in sources.history) '${entry.sourceKey}:${entry.songId}',
  };

  /// 已播键集合是否仍会得到同一份 neverPlayed：集合没变，或变动的键都
  /// 不在当前浏览索引里（例如历史里一条不属于曲库的曲目）。
  bool _neverPlayedUnchanged(LibraryBrowseIndex index, Set<String> playedKeys) {
    final previous = _neverPlayedPlayedKeys;
    if (previous == null) return false;
    if (_samePlayedKeys(previous, playedKeys)) return true;
    for (final track in index.tracks) {
      if (previous.contains(track.key) != playedKeys.contains(track.key)) {
        return false;
      }
    }
    return true;
  }

  static bool _samePlayedKeys(Set<String>? previous, Set<String> current) =>
      previous != null &&
      previous.length == current.length &&
      previous.containsAll(current);

  List<CollectionRow> _rowsFor(
    String id,
    SmartListSources sources,
    List<DownloadedTrack> downloads,
  ) {
    _smartBuildCounts[id] = (_smartBuildCounts[id] ?? 0) + 1;
    if (id == SmartListIds.missingFiles) {
      final missing = [
        for (final record in downloads)
          if (record.hasAudio && record.isMissing) record,
      ]..sort((a, b) => (b.missingAt ?? 0).compareTo(a.missingAt ?? 0));
      return [
        for (final record in missing)
          LocalSongCollectionRow(CollectionLocalSong.download(record)),
      ];
    }
    return [
      for (final track in buildSmartList(
        id,
        sources,
        metric: _mostPlayedMetric,
      ))
        TrackCollectionRow(
          track.toPlaylistTrack(playlistId: 0, addedAt: track.addedAt),
        ),
    ];
  }

  /// 内容比较：被标脏的列表重建后若结果没变，继续沿用旧行列表引用。
  ///
  /// raw 不逐行比较（惰性壳可能触发解码），按引用比较即可：同一来源对象
  /// 重建出的行共享同一个 raw Map / 惰性壳；真正换了 raw 的新来源会是新引用，
  /// 宁可换新列表也不保留旧 payload。
  static bool _sameSmartRows(
    List<CollectionRow> previous,
    List<CollectionRow> next,
  ) {
    if (identical(previous, next)) return true;
    if (previous.length != next.length) return false;
    for (var i = 0; i < previous.length; i++) {
      if (!_sameSmartRow(previous[i], next[i])) return false;
    }
    return true;
  }

  static bool _sameSmartRow(CollectionRow a, CollectionRow b) {
    if (identical(a, b)) return true;
    if (a.runtimeType != b.runtimeType) return false;
    if (a.key != b.key ||
        a.title != b.title ||
        a.artist != b.artist ||
        a.album != b.album ||
        a.durationMs != b.durationMs ||
        a.artworkUrl != b.artworkUrl ||
        a.favoriteKey != b.favoriteKey) {
      return false;
    }
    if (a is TrackCollectionRow && b is TrackCollectionRow) {
      final left = a.track;
      final right = b.track;
      return left.playlistId == right.playlistId &&
          left.sourceKey == right.sourceKey &&
          left.songId == right.songId &&
          left.addedAt == right.addedAt &&
          left.sortOrder == right.sortOrder &&
          identical(left.raw, right.raw);
    }
    if (a is LocalSongCollectionRow && b is LocalSongCollectionRow) {
      return a.isCached == b.isCached &&
          a.isImported == b.isImported &&
          identical(a.song.record, b.song.record) &&
          identical(a.song.cached, b.song.cached);
    }
    return true;
  }
}

/// 智能列表依赖的输入类别：只重建被影响的列表，其余复用旧引用。
abstract final class _SmartListDeps {
  static const int downloads = 1 << 0;
  static const int history = 1 << 1;
  static const int stats = 1 << 2;
  static const int browse = 1 << 3;
  static const int metric = 1 << 4;

  static const int all = downloads | history | stats | browse | metric;
}

int _smartDepsFor(String id) => switch (id) {
  SmartListIds.recentlyAdded ||
  SmartListIds.localOnly ||
  SmartListIds.downloaded ||
  SmartListIds.missingFiles => _SmartListDeps.downloads,
  SmartListIds.recentlyPlayed =>
    _SmartListDeps.downloads | _SmartListDeps.history,
  SmartListIds.mostPlayed =>
    _SmartListDeps.browse | _SmartListDeps.stats | _SmartListDeps.metric,
  SmartListIds.neverPlayed =>
    _SmartListDeps.browse | _SmartListDeps.stats | _SmartListDeps.history,
  _ => _SmartListDeps.all,
};

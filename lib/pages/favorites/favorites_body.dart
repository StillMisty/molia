/// 收藏页正文：列表 / 表格 / 空态 / 读取失败 / 曲库浏览。
///
/// 行渲染只消费 [FavoritesBodyData]（值 + 回调）；行动作仍由页面接线后
/// 通过 [FavoritesBodyData.rowActionsFor] 注入，本文件不做 provider 读取。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../../domain/models/library_browse.dart';
import '../../domain/models/track.dart';
import '../../l10n/app_localizations.dart';
import '../../providers/local_library_provider.dart';
import '../../providers/collection_actions.dart';
import '../../providers/collection_mode.dart';
import '../../providers/collection_presenter.dart';
import '../../providers/library_provider.dart';
import '../../providers/lyrics_provider.dart';
import '../../services/download/download_records.dart';
import '../../widgets/responsive.dart';
import '../../utils/sync_format.dart';
import '../../widgets/adaptive_layout.dart';
import '../../widgets/app_state_view.dart';
import '../../widgets/collection_mode_switch.dart';
import '../../widgets/collection_track_list.dart';
import '../../widgets/desktop_layout.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/library_browse_view.dart';
import '../../widgets/row_actions.dart';
import '../../widgets/track_row.dart';
import 'favorites_actions.dart';

/// 正文列表 / 表格分支的输入。
class FavoritesBodyData {
  const FavoritesBodyData({
    required this.l10n,
    required this.view,
    required this.rows,
    required this.columnSpec,
    required this.reorderActive,
    required this.selecting,
    required this.controller,
    required this.smartVersionCounts,
    required this.isSelected,
    required this.isMissingRow,
    required this.onToggleSmartVersions,
    required this.onRowTap,
    required this.onRowTapWithModifiers,
    required this.onRowLongPress,
    required this.onReorder,
    required this.rowActionsFor,
    required this.onImportLocal,
    required this.onClearSearch,
    this.previewRetreat = 0,
    this.previewProgress,
  });

  final AppLocalizations l10n;
  final CollectionView view;

  /// 实际渲染的行（智能列表已按重复版本展开）。
  final List<CollectionRow> rows;

  final TrackRowColumnSpec? columnSpec;
  final bool reorderActive;
  final bool selecting;

  final ScrollController controller;

  /// 智能列表重复版本计数（按代表行 key）。
  final Map<String, int> smartVersionCounts;

  final bool Function(String key) isSelected;
  final bool Function(CollectionRow row) isMissingRow;
  final void Function(CollectionRow row) onToggleSmartVersions;
  final void Function(int index) onRowTap;
  final void Function(int index, {required bool ctrl, required bool shift})
  onRowTapWithModifiers;
  final void Function(String key) onRowLongPress;
  final Future<void> Function(int from, int to) onReorder;

  /// 行动作构成：由页面把会话 / 动作端口接好后注入。
  final List<RowAction> Function(BuildContext rowContext, CollectionRow row)
  rowActionsFor;

  final VoidCallback onImportLocal;

  /// 清除合集内搜索过滤（搜索无结果空态的主要脱困动作）。
  final VoidCallback onClearSearch;

  /// 预测返回预览退出当前模式的静态进度（0 = 模式原状，1 = 正常列表）。
  ///
  /// 兼容直接构造数据的调用方；页面内预览改走 [previewProgress]，
  /// 由行内按需订阅进度，避免整张列表随每帧回调重建。
  final double previewRetreat;

  /// 预测返回预览退出当前模式的进度通道；传入后行内按需局部订阅。
  final ValueListenable<double>? previewProgress;
}

/// 列表 / 表格正文。表格列只在内容宽足够时出现（[columnSpec] 非空）。
///
/// [previewProgress] 与 [onRowsReady] 互斥：
/// - 传入 [previewProgress] 时列表不随进度重建，本函数不会调用
///   [onRowsReady]；装配方必须在进度回调里按当前帧门控（仅 progress <= 0
///   时触发），否则行就绪后的页面定位会被静默吞掉或提前消费。
/// - 未传入时保留静态 [previewRetreat] 语义，retreat <= 0 时调用
///   [onRowsReady]。
Widget buildFavoritesCollectionBody(
  BuildContext context, {
  required AppLocalizations l10n,
  required CollectionView view,
  required List<CollectionRow> rows,
  required bool reorderActive,
  required bool selecting,
  required ScrollController controller,
  required Map<String, int> smartVersionCounts,
  required bool Function(String key) isSelected,
  required bool Function(CollectionRow row) isMissingRow,
  required void Function(CollectionRow row) onToggleSmartVersions,
  required void Function(int index) onRowTap,
  required void Function(int index, {required bool ctrl, required bool shift})
  onRowTapWithModifiers,
  required void Function(String key) onRowLongPress,
  required Future<void> Function(int from, int to) onReorder,
  required List<RowAction> Function(BuildContext rowContext, CollectionRow row)
  rowActionsFor,
  required VoidCallback onImportLocal,
  required VoidCallback onClearSearch,
  void Function(List<CollectionRow> rows, TrackRowSurface surface)? onRowsReady,
  double previewRetreat = 0,
  ValueListenable<double>? previewProgress,
}) {
  assert(
    previewProgress == null || onRowsReady == null,
    'previewProgress 路径由装配方在进度回调里门控 onRowsReady，'
    '不能同时传入静态 onRowsReady 回调',
  );
  // 渐进式列档位：完整（720 / 812）→ 精简（652 / 700，隐藏专辑）→ 双行。
  // 收藏页仍不渲染表头（ADR-0028），行内列与行高只消费同一份解析结果。
  final resolvedSurface = _resolveFavoritesRowSurface(context, view);
  final columnSpec = resolvedSurface.columnSpec;
  final rowSurface = resolvedSurface.surface;
  // 静态进度入口按 previewRetreat 语义；动态进度由装配方在构建回调里按
  // 当前帧门控。
  if (previewProgress == null && previewRetreat <= 0) {
    onRowsReady?.call(rows, rowSurface);
  }
  return buildFavoritesBody(
    context,
    FavoritesBodyData(
      l10n: l10n,
      view: view,
      rows: rows,
      columnSpec: columnSpec,
      reorderActive: reorderActive,
      selecting: selecting,
      controller: controller,
      smartVersionCounts: smartVersionCounts,
      isSelected: isSelected,
      isMissingRow: isMissingRow,
      onToggleSmartVersions: onToggleSmartVersions,
      onRowTap: onRowTap,
      onRowTapWithModifiers: onRowTapWithModifiers,
      onRowLongPress: onRowLongPress,
      onReorder: onReorder,
      rowActionsFor: rowActionsFor,
      onImportLocal: onImportLocal,
      onClearSearch: onClearSearch,
      previewRetreat: previewRetreat,
      previewProgress: previewProgress,
    ),
  );
}

/// 合集正文的行表面口径（与 [buildFavoritesCollectionBody] 共用同一解析）。
TrackRowSurface favoritesCollectionRowSurface(
  BuildContext context,
  CollectionView view,
) => _resolveFavoritesRowSurface(context, view).surface;

({TrackRowColumnSpec? columnSpec, TrackRowSurface surface})
_resolveFavoritesRowSurface(BuildContext context, CollectionView view) {
  final spec = view.isHistory
      ? TrackRowColumnSpec.history
      : TrackRowColumnSpec.standard;
  final columnSpec = DesktopLayout.of(context).rowColumnsFor(spec);
  return (
    columnSpec: columnSpec,
    surface: favoritesRowSurface(context, columnSpec),
  );
}

/// 当前窗口的行表面口径：紧凑矮窗口（compact + short viewport）且双行档时
/// 启用密集行（64dp / 40dp 封面 / 12dp 内边距）；表格档不受影响。
TrackRowSurface favoritesRowSurface(
  BuildContext context,
  TrackRowColumnSpec? columnSpec,
) {
  final layout = AdaptiveLayoutScope.of(context);
  final compactShort = layout.isCompact && layout.isShortViewport;
  return TrackRowSurface(
    tableSpec: columnSpec,
    dense: compactShort && columnSpec == null,
  );
}

/// 列表 / 表格正文。表格列只在内容宽足够时出现（[columnSpec] 非空）。
///
/// 收藏页不渲染表头行：歌手 / 专辑 / 时长这些列的内容本身自明，表头只会
/// 多占一条行高。行内列与列宽仍由 [FavoritesBodyData.columnSpec] 决定。
Widget buildFavoritesBody(BuildContext context, FavoritesBodyData data) {
  final rowSurface = favoritesRowSurface(context, data.columnSpec);
  // 窄窗口：简洁双行列表（历史播放时间进副标题）。宽窗口：表格列填满
  // 行中段，避免标题与行尾时长之间留出大片空白。
  return CollectionTrackList<CollectionRow>(
    controller: data.controller,
    rows: data.rows,
    keyOf: (row) => ValueKey<String>(row.key),
    // 合集本身为空 → 合集空态；有内容但被搜索过滤掉 → 搜索空态 + 清除搜索。
    empty: data.view.hasItems
        ? CollectionSearchEmpty(
            message: data.l10n.favoritesSearchEmpty,
            action: M3EButton.text(
              key: const Key('collectionSearchEmptyClear'),
              onPressed: data.onClearSearch,
              child: Text(data.l10n.clearSearch),
            ),
          )
        : buildFavoritesEmptyState(context, data),
    onReorder: data.reorderActive
        ? (from, to) => unawaited(data.onReorder(from, to))
        : null,
    // 行高与行渲染同档（表格 56 / 双行 72）：同一份 surface 同时决定
    // itemExtent 与行内版式，差一档滚动条拇指与拖动定位就落在错误位置。
    surface: rowSurface,
    itemBuilder: (context, row, index) =>
        buildFavoritesRow(context, data, row, index, rowSurface),
  );
}

/// 三种合集共用同一行外壳：展示字段来自行联合，行尾标签 / 拖动把手与
/// 行动作按行变体分派；点播 / 多选 / 排序手势与既有语义一致。
Widget buildFavoritesRow(
  BuildContext context,
  FavoritesBodyData data,
  CollectionRow row,
  int index,
  TrackRowSurface rowSurface,
) {
  final selected = data.isSelected(row.key);
  final progress = data.previewProgress;
  // 只有真正依赖进度的行才订阅：选中行需要跟手更新选择态，多选 / 排序
  // 行需要布尔态或拖动柄透明度；搜索预览等路径保持整行实例稳定。
  final needsProgress =
      progress != null && (selected || data.selecting || data.reorderActive);
  // 始终使用同一包装类型：多选进入 / 退出时 wrapper 的 runtimeType 不变，
  // 下层的 RowActionsBuilder / CollectionTrackRow / CardListSurface 元素
  // 原地复用，不丢圆角 morph、hover / focus 与隐式动画状态。
  return _FavoritesPreviewRow(
    progress: needsProgress ? progress : null,
    staticRetreat: progress == null || needsProgress
        ? data.previewRetreat.clamp(0.0, 1.0)
        : 0,
    selected: selected,
    selecting: data.selecting,
    reorderActive: data.reorderActive,
    builder: (context, retreat) => _buildFavoritesRowContent(
      context,
      data,
      row,
      index,
      rowSurface,
      retreat: retreat,
      previewing: retreat > 0,
      dragHandleProgress: needsProgress && data.reorderActive ? progress : null,
    ),
  );
}

/// 单行进度适配：只有选中行随进度逐帧更新；其余行仅在预览起止 /
/// 排序退场阈值翻转时重建，拖动柄的透明度由更小的包装层单独驱动。
/// 非进度行也走同一组件但不挂进度监听，保证多选切换时子树元素原地复用。
class _FavoritesPreviewRow extends StatefulWidget {
  const _FavoritesPreviewRow({
    required this.progress,
    required this.staticRetreat,
    required this.selected,
    required this.selecting,
    required this.reorderActive,
    required this.builder,
  });

  /// 非空 = 订阅进度（选中行 / 多选 / 排序路径）；null = 静态呈现。
  final ValueListenable<double>? progress;
  final double staticRetreat;
  final bool selected;
  final bool selecting;
  final bool reorderActive;
  final Widget Function(BuildContext context, double retreat) builder;

  @override
  State<_FavoritesPreviewRow> createState() => _FavoritesPreviewRowState();
}

class _FavoritesPreviewRowState extends State<_FavoritesPreviewRow> {
  late double _retreat;
  late bool _previewing;
  late bool _fullyRetreated;

  @override
  void initState() {
    super.initState();
    _sync();
    widget.progress?.addListener(_handleProgress);
  }

  @override
  void didUpdateWidget(covariant _FavoritesPreviewRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.progress != widget.progress) {
      oldWidget.progress?.removeListener(_handleProgress);
      widget.progress?.addListener(_handleProgress);
    }
    _sync();
  }

  @override
  void dispose() {
    widget.progress?.removeListener(_handleProgress);
    super.dispose();
  }

  void _sync() {
    final raw = widget.progress?.value ?? widget.staticRetreat;
    final retreat = raw.clamp(0.0, 1.0);
    _retreat = retreat;
    _previewing = retreat > 0;
    _fullyRetreated = retreat >= 1;
  }

  void _handleProgress() {
    final progress = widget.progress;
    if (progress == null) return;
    final raw = progress.value;
    final retreat = raw.clamp(0.0, 1.0);
    final previewing = retreat > 0;
    final fullyRetreated = retreat >= 1;
    final changed = widget.selected
        ? retreat != _retreat
        : previewing != _previewing ||
              (widget.reorderActive && fullyRetreated != _fullyRetreated);
    _retreat = retreat;
    _previewing = previewing;
    _fullyRetreated = fullyRetreated;
    if (changed) setState(() {});
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _retreat);
}

/// 排序拖拽柄的退场透明度：只重建 Opacity 包装层，图标子树保持稳定。
class _RetreatDragHandle extends StatelessWidget {
  const _RetreatDragHandle({required this.progress, required this.child});

  final ValueListenable<double> progress;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<double>(
      valueListenable: progress,
      child: child,
      builder: (context, raw, child) =>
          Opacity(opacity: 1 - raw.clamp(0.0, 1.0), child: child),
    );
  }
}

Widget _buildFavoritesRowContent(
  BuildContext context,
  FavoritesBodyData data,
  CollectionRow row,
  int index,
  TrackRowSurface rowSurface, {
  required double retreat,
  required bool previewing,
  required ValueListenable<double>? dragHandleProgress,
}) {
  final l10n = data.l10n;
  final hasTimeColumn = data.columnSpec?.hasTimeColumn ?? false;
  final playedAtText = row is HistoryCollectionRow
      ? syncTimeText(row.playedAt)
      : '';
  final versionCount = data.smartVersionCounts[row.key] ?? 0;
  final versionTrailing = versionCount <= 1
      ? null
      : M3EButton.text(
          key: ValueKey('smartVersions-${row.key}'),
          onPressed: () => data.onToggleSmartVersions(row),
          child: Text(l10n.duplicateVersions(versionCount)),
        );
  return RowActionsBuilder(
    // Sliver itemBuilder 里不能直接 select：动作构造放进独立 build。
    actions: (rowContext) =>
        (data.reorderActive || (data.selecting && !previewing))
        ? const <RowAction>[]
        : data.rowActionsFor(rowContext, row),
    builder: (rowContext, actions) {
      final trailing = data.reorderActive
          ? (retreat >= 1
                ? null
                : (dragHandleProgress != null
                      ? _RetreatDragHandle(
                          progress: dragHandleProgress,
                          child: Icon(
                            Icons.drag_handle_rounded,
                            color: Theme.of(rowContext)
                                .colorScheme
                                .onSurfaceVariant,
                          ),
                        )
                      : Opacity(
                          opacity: 1 - retreat,
                          child: Icon(
                            Icons.drag_handle_rounded,
                            color: Theme.of(rowContext)
                                .colorScheme
                                .onSurfaceVariant,
                          ),
                        )))
          : versionTrailing;
      return CollectionTrackRow(
        row: TrackRowModel(
          title: row.title,
          artist: switch (row) {
            LocalSongCollectionRow(:final song) when song.isMissing =>
              row.artist.isEmpty
                  ? l10n.localFileMissing
                  : '${row.artist} · ${l10n.localFileMissing}',
            // 有播放时间列（完整或精简历史档）时歌手与时间各归其列；双行
            // 档把播放时间塞进副标题，信息不丢。
            HistoryCollectionRow() when hasTimeColumn => row.artist,
            HistoryCollectionRow() =>
              row.artist.isEmpty
                  ? playedAtText
                  : '${row.artist} · $playedAtText',
            _ => row.artist,
          },
          coverUrl: row.artworkUrl,
          album: row.album,
          // 播放时间 = 毫秒时间戳的紧凑文案（与同步日志同一格式）；只有
          // 历史表格档渲染这一列，其余合集 / 双行档不读。
          time: playedAtText,
          durationMs: row.durationMs,
          // 收藏键与播放 TrackId 同源（`sourceKey:songId`）；本地下载副本用
          // local 源键，缓存行 / 历史行保留原曲键。
          trackId: TrackId(row.favoriteKey.sourceKey, row.favoriteKey.songId),
          selected: data.isSelected(row.key),
          selectionRetreat: retreat,
        ),
        surface: rowSurface,
        trailing: trailing,
        position: calculateCardPosition(index, data.rows.length),
        onTap: data.reorderActive || data.isMissingRow(row)
            ? null
            : () => data.onRowTap(index),
        onTapWithModifiers: (data.reorderActive || !isDesktopPlatform())
            ? null
            : (ctrl, shift) =>
                  data.onRowTapWithModifiers(index, ctrl: ctrl, shift: shift),
        onLongPress: data.reorderActive
            ? null
            : () => data.onRowLongPress(row.key),
        // 多选时长按 = 选中锚点到这一行的区间；读屏通过自定义动作拿到同一
        // 语义（普通长按进入多选时不给这个动作，避免两种含义混在一起）。
        longPressSemanticLabel: data.selecting && !previewing
            ? l10n.selectionRangeToHere
            : null,
        actions: actions.isEmpty ? null : actions,
      );
    },
  );
}

/// 页面级空态：在可用高度里居中（Center），外边距 24。
Widget buildFavoritesEmptyState(BuildContext context, FavoritesBodyData data) {
  final l10n = data.l10n;
  final view = data.view;
  return Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: EmptyState(
        icon: view.isSmartList
            ? Icons.auto_awesome_rounded
            : view.isHistory
            ? Icons.history_rounded
            : view.isLocalSongs
            ? Icons.library_music_rounded
            : view.isFavorites
            ? Icons.favorite_border_rounded
            : Icons.queue_music_rounded,
        message: view.isSmartList
            ? l10n.smartEmpty
            : view.isHistory
            ? l10n.historyEmpty
            : view.isLocalSongs
            ? l10n.localSongsEmpty
            : view.isFavorites
            ? l10n.favoritesEmpty
            : l10n.playlistTracksEmpty,
        // 主行动只在「本页就能完成」时给：本地歌曲空态 = 导入入口（标题行
        // 按钮之外的第二入口，同一动作）。收藏 / 历史 / 自建列表空态不给
        // 按钮——收藏要先在别处收藏、历史要先有播放、自建列表要先在别处
        // 加入曲目，页内没有对应动作可挂。
        action: view.isLocalSongs
            ? M3EButton.icon(
                style: M3EButtonStyle.tonal,
                icon: const Icon(Icons.audio_file_rounded),
                label: Text(l10n.libraryImportLocalSongs),
                onPressed: data.onImportLocal,
              )
            : null,
      ),
    ),
  );
}

/// 资料库读取失败：页面级统一失败态（错误色图标 + 主重试），不伪装成空资料库。
Widget buildFavoritesReadFailed(
  BuildContext context, {
  required AppLocalizations l10n,
  required VoidCallback onRetry,
}) {
  return AppStateView.failure(
    message: l10n.libraryLoadFailed,
    retryLabel: l10n.retryButton,
    onRetry: onRetry,
  );
}

/// 曲库分组的复用缓存：索引实例 / 模式 / 语言不变时直接复用。
///
/// `LocalLibraryProvider` 的索引是不可变快照（重建时换新实例），因此
/// 引用相等就足以判断分组是否过期。
class FavoritesBrowseGroupsCache {
  LibraryBrowseIndex? _index;
  CollectionMode? _mode;
  String? _locale;
  List<LibraryBrowseGroup> _groups = const [];

  List<LibraryBrowseGroup> groupsFor(
    LibraryBrowseIndex index,
    CollectionMode mode,
    AppLocalizations l10n,
  ) {
    if (identical(_index, index) &&
        _mode == mode &&
        _locale == l10n.localeName) {
      return _groups;
    }
    final groups = mode == CollectionMode.albums
        ? [
            for (final album in index.albums)
              LibraryBrowseGroup(
                key: album.sortKey,
                title: album.album.isEmpty ? l10n.unknownAlbum : album.album,
                subtitle: album.primaryArtist,
                coverUrl: _firstCover(album.tracks),
                tracks: album.tracks,
              ),
          ]
        : [
            for (final artist in index.artists)
              LibraryBrowseGroup(
                key: artist.sortKey,
                title: artist.artist.isEmpty
                    ? l10n.unknownArtist
                    : artist.artist,
                subtitle: '',
                icon: Icons.person_rounded,
                tracks: artist.tracks,
              ),
          ];
    _index = index;
    _mode = mode;
    _locale = l10n.localeName;
    return _groups = groups;
  }

  static String? _firstCover(List<BrowseTrack> tracks) {
    for (final track in tracks) {
      final url = track.coverUrl;
      if (url != null && url.isNotEmpty) return url;
    }
    return null;
  }
}

/// 曲库浏览正文的接线输入：页面只给数据与端口，点播 / 加入曲库 / 换源 /
/// 刷新本地的编排留在本文件，避免页面为五条回调再堆一段。
class FavoritesBrowseData {
  const FavoritesBrowseData({
    required this.l10n,
    required this.query,
    required this.groupsCache,
    required this.shuffleRandom,
    required this.actions,
    required this.downloadRecords,
    required this.lyrics,
    required this.library,
    required this.isActive,
  });

  final AppLocalizations l10n;
  final String query;
  final FavoritesBrowseGroupsCache groupsCache;
  final math.Random? shuffleRandom;
  final CollectionActions actions;
  final DownloadRecords? downloadRecords;
  final LyricsProvider lyrics;
  final LibraryState library;
  final bool Function() isActive;
}

/// 曲库浏览分支（含搜索词与缓存索引状态的接线）。
Widget buildFavoritesBrowseTab(
  BuildContext context,
  WidgetRef ref,
  FavoritesBrowseData data,
) {
  final l10n = data.l10n;
  return buildFavoritesLibraryBrowse(
    context,
    ref,
    l10n: l10n,
    query: data.query,
    groupsCache: data.groupsCache,
    onPlay: (group, tracks, {bool shuffle = false}) =>
        playFavoritesBrowseTracks(
          ref: ref,
          context: context,
          tracks: tracks,
          contextName: group.subtitle.isEmpty
              ? group.title
              : '${group.title} · ${group.subtitle}',
          random: data.shuffleRandom,
          shuffle: shuffle,
        ),
    onPlayTrack: (track) => playFavoritesBrowseTracks(
      ref: ref,
      context: context,
      tracks: [track],
      contextName: track.title,
      random: data.shuffleRandom,
    ),
    onAdd: (tracks) =>
        addFavoritesBrowseToLibrary(context: context, tracks: tracks),
    onToggleFavorite: (track) async {
      await data.actions.toggleFavorite([
        TrackCollectionRow(track.toPlaylistTrack(addedAt: 0)),
      ]);
    },
    onRefreshLocal: (track) => refreshFavoritesBrowseLocal(
      ref: ref,
      context: context,
      l10n: l10n,
      record: findFavoritesLocalRecord(data.downloadRecords, track),
      isActive: data.isActive,
    ),
    onSwap: (track) => swapFavoritesBrowseTrack(
      ref: ref,
      context: context,
      track: track,
      lyrics: data.lyrics,
    ),
    isFavorite: (track) =>
        data.library.isFavorite(track.sourceKey, track.songId),
    canRefreshLocal: (track) =>
        findFavoritesLocalRecord(data.downloadRecords, track) != null,
  );
}

/// 曲库：只在这里出现专辑 / 歌手切换；搜索走页面标题行的搜索态。
///
/// 模式 / 索引订阅是本分支自己的 UI 依赖（只在浏览曲库时建立），因此留在
/// 这里而不是让整个收藏页常驻订阅。
Widget buildFavoritesLibraryBrowse(
  BuildContext context,
  WidgetRef ref, {
  required AppLocalizations l10n,
  required String query,
  required FavoritesBrowseGroupsCache groupsCache,
  required Future<void> Function(
    LibraryBrowseGroup group,
    List<BrowseTrack> tracks, {
    bool shuffle,
  })
  onPlay,
  required Future<void> Function(BrowseTrack track) onPlayTrack,
  required Future<void> Function(List<BrowseTrack> tracks) onAdd,
  required Future<void> Function(BrowseTrack track) onToggleFavorite,
  required Future<void> Function(BrowseTrack track) onRefreshLocal,
  required Future<void> Function(BrowseTrack track) onSwap,
  required bool Function(BrowseTrack track) isFavorite,
  required bool Function(BrowseTrack track) canRefreshLocal,
}) {
  final mode = ref.watch(collectionModeProvider).mode;
  final index = ref.watch(
    localLibraryProvider.select((provider) => provider.snapshot?.index),
  );
  if (index == null) {
    return AppLoadingView(label: l10n.loading);
  }
  final horizontalPadding = context
      .layoutType(ResponsivePageType.browse)
      .horizontalPadding;
  final groups = groupsCache.groupsFor(index, mode, l10n);
  final twoPane = libraryBrowseUsesSplitLayout(
    AdaptiveLayoutScope.of(context).sizeClass,
  );
  return Column(
    children: [
      Padding(
        padding: EdgeInsets.fromLTRB(
          horizontalPadding,
          0,
          horizontalPadding,
          8,
        ),
        child: CollectionModeSwitch(
          mode: mode,
          onChanged: (next) {
            unawaited(ref.read(collectionModeProvider.notifier).setMode(next));
          },
        ),
      ),
      Expanded(
        child: LibraryBrowseView(
          groups: groups,
          modeName: mode.name,
          query: query,
          emptyTitle: l10n.browseEmptyTitle,
          emptyBody: l10n.browseEmptyBody,
          searchEmpty: l10n.browseSearchEmpty,
          selectHint: l10n.browseSelectHint,
          resetSignature: '${mode.name}|$query',
          twoPane: twoPane,
          isFavorite: isFavorite,
          onPlay: onPlay,
          onPlayTrack: onPlayTrack,
          onAdd: onAdd,
          onToggleFavorite: onToggleFavorite,
          canRefreshLocal: canRefreshLocal,
          onRefreshLocal: onRefreshLocal,
          onSwap: onSwap,
        ),
      ),
    ],
  );
}

/// 展开后的显示行在合集可见行里的下标：智能列表会插入重复版本行，
/// 展示下标不能直接当作 `view.visibleRows` 下标（选中 / 起播都以可见行为准）。
int visibleRowIndexOf(List<CollectionRow> visibleRows, CollectionRow row) {
  for (var i = 0; i < visibleRows.length; i++) {
    if (identical(visibleRows[i], row)) return i;
  }
  for (var i = 0; i < visibleRows.length; i++) {
    if (visibleRows[i].key == row.key) return i;
  }
  return -1;
}

/// 点击显示行 [index] → 行本体 + 对应可见行下标；越界 / 对不上返回 null。
({CollectionRow row, int visibleIndex})? favoritesRowTapTarget({
  required List<CollectionRow> displayRows,
  required List<CollectionRow> visibleRows,
  required int index,
}) {
  if (index < 0 || index >= displayRows.length) return null;
  final row = displayRows[index];
  final visibleIndex = visibleRowIndexOf(visibleRows, row);
  if (visibleIndex < 0) return null;
  return (row: row, visibleIndex: visibleIndex);
}

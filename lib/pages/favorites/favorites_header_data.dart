/// 收藏页头部的数据载体：标题行 / 搜索行 / 调整顺序行 / 多选栏共用。
///
/// 所有依赖都由 [FavoritesHeaderData] / [FavoritesSelectionHeaderData] 显式
/// 传入（值 + 回调）：头部文件不认识页面 State，也不从 context 读 provider。
library;

import 'package:material_ui/material_ui.dart';

import '../../domain/models/library.dart';
import '../../domain/models/library_browse.dart';
import '../../l10n/app_localizations.dart';
import '../../providers/collection_presenter.dart';
import '../../utils/collection_row_query.dart';

/// 标题行 / 搜索行 / 调整顺序行需要的值 + 回调。
class FavoritesHeaderData {
  const FavoritesHeaderData({
    required this.l10n,
    required this.view,
    required this.currentPlaylist,
    required this.searching,
    required this.reorderActive,
    required this.sort,
    required this.libraryIndex,
    required this.mostPlayedByTime,
    required this.canDownloadPlaylist,
    required this.searchController,
    required this.searchFocus,
    required this.onOpenPicker,
    required this.onPlayShuffled,
    required this.onOpenSearch,
    required this.onExitSearch,
    required this.onQueryChanged,
    required this.onExitReorder,
    required this.onEnterReorder,
    required this.onSortChanged,
    required this.onToggleMostPlayedMetric,
    required this.onImportLocal,
    required this.onCheckLocalCache,
    required this.onEditDetails,
    required this.onChangeCover,
    required this.onExport,
    required this.onDownloadPlaylist,
    required this.onClearHistory,
    this.previewing = false,
  });

  final AppLocalizations l10n;
  final CollectionView view;

  /// 当前合集对应的落库列表（收藏 / 自建列表）；历史等合集为 null。
  final PlaylistInfo? currentPlaylist;

  final bool searching;
  final bool reorderActive;

  /// 当前排序口径（⋮ 菜单里给选中项打勾）。
  final CollectionTrackSort sort;

  /// 曲库浏览时的专辑 / 歌手索引（其它合集为 null）。
  final LibraryBrowseIndex? libraryIndex;

  /// 智能列表「最多播放」的口径是否为收听时长。
  final bool mostPlayedByTime;

  /// 是否具备批量下载能力（决定 ⋮ 里是否出现「下载全部」）。
  final bool canDownloadPlaylist;

  final TextEditingController searchController;
  final FocusNode searchFocus;

  final VoidCallback onOpenPicker;
  final VoidCallback onPlayShuffled;
  final VoidCallback onOpenSearch;
  final VoidCallback onExitSearch;
  final VoidCallback onQueryChanged;
  final VoidCallback onExitReorder;
  final VoidCallback onEnterReorder;
  final ValueChanged<CollectionTrackSort> onSortChanged;
  final VoidCallback onToggleMostPlayedMetric;
  final VoidCallback onImportLocal;
  final VoidCallback onCheckLocalCache;
  final VoidCallback onEditDetails;
  final VoidCallback onChangeCover;
  final VoidCallback onExport;
  final VoidCallback onDownloadPlaylist;
  final VoidCallback onClearHistory;

  /// 预测返回预览期间为 true：搜索输入只读，且头部控件整体不可交互。
  final bool previewing;

  /// 预测返回预览用的正常标题行数据：只改展示态，不改真实状态。
  FavoritesHeaderData copyWith({
    bool? searching,
    bool? reorderActive,
    bool? previewing,
  }) => FavoritesHeaderData(
    l10n: l10n,
    view: view,
    currentPlaylist: currentPlaylist,
    searching: searching ?? this.searching,
    reorderActive: reorderActive ?? this.reorderActive,
    sort: sort,
    libraryIndex: libraryIndex,
    mostPlayedByTime: mostPlayedByTime,
    canDownloadPlaylist: canDownloadPlaylist,
    searchController: searchController,
    searchFocus: searchFocus,
    onOpenPicker: onOpenPicker,
    onPlayShuffled: onPlayShuffled,
    onOpenSearch: onOpenSearch,
    onExitSearch: onExitSearch,
    onQueryChanged: onQueryChanged,
    onExitReorder: onExitReorder,
    onEnterReorder: onEnterReorder,
    onSortChanged: onSortChanged,
    onToggleMostPlayedMetric: onToggleMostPlayedMetric,
    onImportLocal: onImportLocal,
    onCheckLocalCache: onCheckLocalCache,
    onEditDetails: onEditDetails,
    onChangeCover: onChangeCover,
    onExport: onExport,
    onDownloadPlaylist: onDownloadPlaylist,
    onClearHistory: onClearHistory,
    previewing: previewing ?? this.previewing,
  );
}

/// 多选栏需要的值 + 回调。
class FavoritesSelectionHeaderData {
  const FavoritesSelectionHeaderData({
    required this.l10n,
    required this.view,
    required this.selectedCount,
    required this.allSelected,
    required this.allFavorited,
    required this.hasDownloadable,
    required this.onClose,
    required this.onSelectAll,
    required this.onCopyToPlaylist,
    required this.onRemoveFromPlaylist,
    required this.onDeleteHistory,
    required this.onDeleteLocalSongs,
    required this.onToggleFavorite,
    required this.onDownloadSelected,
  });

  final AppLocalizations l10n;
  final CollectionView view;
  final int selectedCount;
  final bool allSelected;

  /// 选中行是否全部已收藏（收藏开关显示「取消收藏」）。
  final bool allFavorited;

  /// 选中行里是否有现在就能下载的曲目（决定 ⋮ 是否出现）。
  final bool hasDownloadable;

  final VoidCallback onClose;
  final VoidCallback onSelectAll;
  final VoidCallback onCopyToPlaylist;
  final VoidCallback onRemoveFromPlaylist;
  final VoidCallback onDeleteHistory;
  final VoidCallback onDeleteLocalSongs;
  final VoidCallback onToggleFavorite;
  final VoidCallback onDownloadSelected;
}

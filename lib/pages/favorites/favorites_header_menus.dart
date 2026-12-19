/// 收藏页头部溢出菜单：标题行 ⋮ 与多选栏 ⋮ 的唯一条目装配。
///
/// 正常宽度与极窄宽度共用同一份动作 / 禁用 / destructive 语义；极窄宽度只是
/// 把标题行的随机播放与多选栏的批量动作从常驻按钮移到这里，不丢入口。
library;

import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../../domain/models/smart_lists.dart';
import '../../l10n/app_localizations.dart';
import '../../utils/collection_row_query.dart';
import '../../widgets/clamped_menu.dart';
import 'favorites_header_data.dart';

/// 标题行 ⋮：按合集种类组合低频动作；没有动作时返回 null（不占位置）。
///
/// [includeShuffle] 为真时把「随机播放」放到菜单顶部（极窄宽度标题行放不下
/// 常驻随机按钮）；无曲目时条目保留但禁用，与常驻按钮的禁用语义一致。
Widget? buildFavoritesHeaderOverflow(
  FavoritesHeaderData data, {
  required bool includeShuffle,
}) {
  final l10n = data.l10n;
  final view = data.view;
  final currentPlaylist = data.currentPlaylist;
  final byTime = data.mostPlayedByTime;
  final canPlay =
      view.visibleCount > 0 &&
      !(view.isSmartList &&
          view.identity.smartListId == SmartListIds.missingFiles);
  final entries = <M3EMenuEntry>[
    if (includeShuffle)
      M3EMenuEntry(
        label: l10n.shufflePlay,
        value: 'shuffle',
        enabled: canPlay,
        leading: const Icon(Icons.shuffle_rounded, size: 20),
      ),
    if (view.isFavorites || view.isCustom || view.isSmartList)
      for (final sort in CollectionTrackSort.values)
        M3EMenuEntry(
          label: switch (sort) {
            CollectionTrackSort.added => l10n.sortDefaultOrder,
            CollectionTrackSort.title => l10n.sortByTitle,
            CollectionTrackSort.artist => l10n.sortByArtist,
          },
          value: sort,
          leading: data.sort == sort
              ? const Icon(Icons.check_rounded, size: 20)
              : null,
        ),
    if (view.isCustom && view.tracks.length >= 2)
      M3EMenuEntry(
        label: l10n.playlistReorder,
        value: 'reorder',
        leading: const Icon(Icons.drag_handle_rounded, size: 20),
      ),
    if (view.isSmartList &&
        view.identity.smartListId == SmartListIds.mostPlayed)
      M3EMenuEntry(
        label: byTime
            ? l10n.smartMetricPlayCount
            : l10n.smartMetricListeningTime,
        value: 'metric',
        leading: Icon(
          byTime ? Icons.format_list_numbered_rounded : Icons.schedule_rounded,
          size: 20,
        ),
      ),
    if (view.isLocalSongs)
      M3EMenuEntry(
        label: l10n.libraryImportLocalSongs,
        value: 'importLocal',
        leading: const Icon(Icons.audio_file_rounded, size: 20),
      ),
    if (view.isLocalSongs)
      M3EMenuEntry(
        label: l10n.localCacheCheck,
        value: 'checkLocalCache',
        leading: const Icon(Icons.fact_check_rounded, size: 20),
      ),
    if (view.isCustom && currentPlaylist != null)
      M3EMenuEntry(
        label: l10n.playlistEditDetails,
        value: 'details',
        leading: const Icon(Icons.edit_rounded, size: 20),
      ),
    if ((view.isFavorites || view.isCustom) && currentPlaylist != null)
      M3EMenuEntry(
        label: l10n.playlistCoverChange,
        value: 'cover',
        leading: const Icon(Icons.image_rounded, size: 20),
      ),
    if (currentPlaylist != null)
      M3EMenuEntry(
        label: l10n.playlistExport,
        value: 'export',
        leading: const Icon(Icons.file_upload_rounded, size: 20),
      ),
    if (currentPlaylist != null &&
        data.canDownloadPlaylist &&
        view.tracks.isNotEmpty)
      M3EMenuEntry(
        label: l10n.downloadAll,
        value: 'download',
        leading: const Icon(Icons.download_rounded, size: 20),
      ),
    if (view.isHistory)
      M3EMenuEntry(
        label: l10n.historyClear,
        value: 'clearHistory',
        isDestructive: true,
        leading: const Icon(Icons.delete_outline_rounded, size: 20),
      ),
  ];
  if (entries.isEmpty) return null;
  return _menuButton(
    key: const Key('favoritesHeaderOverflow'),
    l10n: l10n,
    entries: entries,
    onSelected: (value) {
      if (value is CollectionTrackSort) {
        data.onSortChanged(value);
        return;
      }
      switch (value) {
        case 'shuffle':
          if (canPlay) data.onPlayShuffled();
        case 'reorder':
          data.onEnterReorder();
        case 'metric':
          data.onToggleMostPlayedMetric();
        case 'importLocal':
          data.onImportLocal();
        case 'checkLocalCache':
          data.onCheckLocalCache();
        case 'details':
          data.onEditDetails();
        case 'cover':
          data.onChangeCover();
        case 'export':
          data.onExport();
        case 'download':
          data.onDownloadPlaylist();
        case 'clearHistory':
          data.onClearHistory();
      }
    },
  );
}

/// 正常宽度多选栏 ⋮：仅下载等低频批量动作，没有可下载项时不占位。
Widget buildFavoritesSelectionOverflow(FavoritesSelectionHeaderData data) {
  if (!data.hasDownloadable) return const SizedBox.shrink();
  return _selectionMenu(
    key: const Key('collectionSelectionOverflow'),
    data: data,
    entries: [
      M3EMenuEntry(
        label: data.l10n.playlistDownloadSelected,
        value: 'download',
        leading: const Icon(Icons.download_rounded),
      ),
    ],
  );
}

/// 极窄宽度多选栏 ⋮：全部批量动作与全选都收在这里，禁用 / destructive 语义
/// 与常驻按钮排布一致。
Widget buildFavoritesSelectionCompactMenu(FavoritesSelectionHeaderData data) {
  final l10n = data.l10n;
  final hasSelection = data.selectedCount > 0;
  final addToPlaylist = M3EMenuEntry(
    label: l10n.addToPlaylist,
    value: 'addToPlaylist',
    enabled: hasSelection,
    leading: const Icon(Icons.playlist_add_rounded, size: 20),
  );
  final entries = <M3EMenuEntry>[
    M3EMenuEntry(
      label: l10n.selectAllItems,
      value: 'selectAll',
      enabled: !data.allSelected,
      leading: const Icon(Icons.select_all_rounded, size: 20),
    ),
    if (data.view.isCustom) ...[
      M3EMenuEntry(
        label: l10n.playlistRemoveTrack,
        value: 'removeFromPlaylist',
        enabled: hasSelection,
        isDestructive: true,
        leading: const Icon(Icons.playlist_remove_rounded, size: 20),
      ),
      addToPlaylist,
    ] else if (data.view.isHistory) ...[
      M3EMenuEntry(
        label: l10n.historyDeleteEntry,
        value: 'deleteHistory',
        enabled: hasSelection,
        isDestructive: true,
        leading: const Icon(Icons.delete_rounded, size: 20),
      ),
      addToPlaylist,
    ] else if (data.view.isLocalSongs) ...[
      M3EMenuEntry(
        label: l10n.delete,
        value: 'deleteLocalSongs',
        enabled: hasSelection,
        isDestructive: true,
        leading: const Icon(Icons.delete_rounded, size: 20),
      ),
      addToPlaylist,
    ] else ...[
      M3EMenuEntry(
        label: data.allFavorited ? l10n.favoriteRemove : l10n.favoriteAdd,
        value: 'toggleFavorite',
        enabled: hasSelection,
        leading: Icon(
          data.allFavorited
              ? Icons.heart_broken_rounded
              : Icons.favorite_border_rounded,
          size: 20,
        ),
      ),
      addToPlaylist,
    ],
    if (data.hasDownloadable)
      M3EMenuEntry(
        label: l10n.playlistDownloadSelected,
        value: 'download',
        enabled: hasSelection,
        leading: const Icon(Icons.download_rounded, size: 20),
      ),
  ];
  return _selectionMenu(
    key: const Key('collectionSelectionOverflow'),
    data: data,
    entries: entries,
  );
}

Widget _selectionMenu({
  required Key key,
  required FavoritesSelectionHeaderData data,
  required List<M3EMenuEntry> entries,
}) {
  return _menuButton(
    key: key,
    l10n: data.l10n,
    entries: entries,
    onSelected: (value) {
      if (data.selectedCount <= 0 && value != 'selectAll') return;
      switch (value) {
        case 'selectAll':
          if (!data.allSelected) data.onSelectAll();
        case 'addToPlaylist':
          data.onCopyToPlaylist();
        case 'removeFromPlaylist':
          data.onRemoveFromPlaylist();
        case 'deleteHistory':
          data.onDeleteHistory();
        case 'deleteLocalSongs':
          data.onDeleteLocalSongs();
        case 'toggleFavorite':
          data.onToggleFavorite();
        case 'download':
          data.onDownloadSelected();
      }
    },
  );
}

/// 菜单锚点：统一走 [ClampedMenuButton]，极窄窗口下把菜单宽度夹进屏幕可用宽。
Widget _menuButton({
  required Key key,
  required AppLocalizations l10n,
  required List<M3EMenuEntry> entries,
  required ValueChanged<Object?> onSelected,
}) {
  return ClampedMenuButton(
    key: key,
    entries: entries,
    onSelected: onSelected,
    semanticLabel: l10n.moreActions,
  );
}

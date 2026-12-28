/// 收藏页头部与预测返回预览的组合装配。
///
/// 从 `favorites_page.dart` 拆出：页面只传入当前状态与回调，头部在
/// [ValueListenableBuilder] 中按返回进度把多选 / 搜索 / 排序界面交叉退场
/// 到正常标题行，不修改选择集、查询词或排序结果。
library;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../domain/models/library.dart';
import '../../l10n/app_localizations.dart';
import '../../providers/collection_presenter.dart';
import '../../providers/collection_session.dart';
import '../../providers/favorites_view_model.dart';
import 'favorites_header.dart';
import 'favorites_page_data.dart';

Widget buildFavoritesPageHeader({
  required BuildContext context,
  required WidgetRef ref,
  required AppLocalizations l10n,
  required FavoritesViewModel viewModel,
  required TextEditingController searchController,
  required FocusNode searchFocus,
  required CollectionView view,
  required List<PlaylistInfo> playlists,
  required int? favoritesId,
  required CollectionFrame frame,
  required bool reorderActive,
  required FavoritesHeaderCallbacks headerCallbacks,
  required FavoritesSelectionCallbacks selectionCallbacks,
  required ValueListenable<double> backProgress,
}) {
  return ValueListenableBuilder<double>(
    valueListenable: backProgress,
    builder: (context, preview, _) {
      final data = buildFavoritesHeaderData(
        context: context,
        ref: ref,
        l10n: l10n,
        viewModel: viewModel,
        searchController: searchController,
        searchFocus: searchFocus,
        view: view,
        playlists: playlists,
        favoritesId: favoritesId,
        frame: frame,
        reorderActive: reorderActive,
        callbacks: headerCallbacks,
      );
      final idle = buildFavoritesIdleHeader(context, data);
      if (preview > 0 && !viewModel.state.selecting) {
        final normalData = data.copyWith(
          searching: false,
          reorderActive: false,
        );
        final normal = buildFavoritesIdleHeader(context, normalData);
        return FavoritesHeaderBlend(
          progress: preview.clamp(0.0, 1.0),
          current: idle,
          target: normal,
        );
      }
      return FavoritesHeaderCrossFade(
        selecting: viewModel.state.selecting,
        previewRetreat: preview.clamp(0.0, 1.0),
        idle: idle,
        selection: viewModel.state.selecting
            ? buildFavoritesSelectionBar(
                context,
                buildFavoritesSelectionHeaderData(
                  l10n: l10n,
                  viewModel: viewModel,
                  view: view,
                  callbacks: selectionCallbacks,
                ),
              )
            : null,
      );
    },
  );
}

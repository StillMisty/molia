/// 收藏页头部与预测返回预览的组合装配。
///
/// 页面只传入当前状态与回调；头部在 [ValueListenableBuilder] 中按返回进度
/// 把多选 / 搜索 / 排序界面交叉退场到正常标题行，不修改选择集、查询词或
/// 排序结果。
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
  // 进度回调只负责重排包装层；表头子树在首次需要时惰性构造并缓存，
  // 预览起止时切换引用而不是逐帧重建，未预览的页面 build 也不白建三套。
  final selecting = viewModel.state.selecting;
  final selectionBar = selecting
      ? buildFavoritesSelectionBar(
          context,
          buildFavoritesSelectionHeaderData(
            l10n: l10n,
            viewModel: viewModel,
            view: view,
            callbacks: selectionCallbacks,
          ),
        )
      : null;
  FavoritesHeaderData? previewData;
  Widget? idle;
  Widget? idlePreview;
  Widget? normalPreview;

  FavoritesHeaderData previewingData() =>
      previewData ??= data.copyWith(previewing: true);

  return ValueListenableBuilder<double>(
    valueListenable: backProgress,
    builder: (context, preview, _) {
      final clamped = preview.clamp(0.0, 1.0);
      if (clamped > 0 && !selecting) {
        final current = idlePreview ??= buildFavoritesIdleHeader(
          context,
          previewingData(),
        );
        final target = normalPreview ??= buildFavoritesIdleHeader(
          context,
          previewingData().copyWith(searching: false, reorderActive: false),
        );
        return FavoritesHeaderBlend(
          progress: clamped,
          current: current,
          target: target,
        );
      }
      final current = clamped > 0
          ? (idlePreview ??= buildFavoritesIdleHeader(
              context,
              previewingData(),
            ))
          : (idle ??= buildFavoritesIdleHeader(context, data));
      return FavoritesHeaderCrossFade(
        selecting: selecting,
        previewRetreat: clamped,
        idle: current,
        selection: selectionBar,
      );
    },
  );
}

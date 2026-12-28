/// 收藏页合集正文与预测返回预览的装配。
///
/// 页面只传 ViewModel、当前合集与滚动控制器；行回调、定位结果和预览层
/// 都在这里组装，避免页面为了一个正文分支再铺几十行。
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../domain/models/smart_lists.dart';
import '../../l10n/app_localizations.dart';
import '../../providers/collection_actions.dart';
import '../../providers/collection_presenter.dart';
import '../../providers/favorites_view_model.dart';
import '../../providers/smart_list_rows.dart';
import '../../widgets/app_message.dart';
import '../../widgets/local_audio_import.dart' show importLocalAudioFilesFlow;
import '../../widgets/track_row.dart';
import 'favorites_actions.dart';
import 'favorites_body.dart';

/// 合集正文（智能列表展开 / 表格列 / 行点击与批量动作接线）。
///
/// 预测返回预览按页面 [_handleBackAction] 的真实优先级展示：多选优先于
/// 排序，排序优先于搜索。多选 / 排序只让当前层的选择 / 排序界面退场；
/// 搜索态保留旧搜索结果层，在其上按进度淡入未过滤的正常列表预览层。
Widget buildFavoritesCollectionTab(
  BuildContext context,
  WidgetRef ref, {
  required AppLocalizations l10n,
  required FavoritesViewModel viewModel,
  required CollectionView view,
  required bool reorderActive,
  required bool selecting,
  required String query,
  required ScrollController controller,
  required CollectionActions actions,
  required bool Function() isActive,
  required VoidCallback onClearSearch,
  required void Function(
    AppLocalizations l10n,
    CollectionView view,
    List<CollectionRow> rows,
    TrackRowSurface surface,
  )
  onRowsReady,
  required ValueListenable<double> backProgress,
  CollectionView? previewView,
}) => _FavoritesCollectionTab(
  ref: ref,
  l10n: l10n,
  viewModel: viewModel,
  view: view,
  reorderActive: reorderActive,
  selecting: selecting,
  query: query,
  controller: controller,
  actions: actions,
  isActive: isActive,
  onClearSearch: onClearSearch,
  onRowsReady: onRowsReady,
  backProgress: backProgress,
  previewView: previewView,
);

class _FavoritesCollectionTab extends StatefulWidget {
  const _FavoritesCollectionTab({
    required this.ref,
    required this.l10n,
    required this.viewModel,
    required this.view,
    required this.reorderActive,
    required this.selecting,
    required this.query,
    required this.controller,
    required this.actions,
    required this.isActive,
    required this.onClearSearch,
    required this.onRowsReady,
    required this.backProgress,
    required this.previewView,
  });

  final WidgetRef ref;
  final AppLocalizations l10n;
  final FavoritesViewModel viewModel;
  final CollectionView view;
  final bool reorderActive;
  final bool selecting;
  final String query;
  final ScrollController controller;
  final CollectionActions actions;
  final bool Function() isActive;
  final VoidCallback onClearSearch;
  final void Function(
    AppLocalizations l10n,
    CollectionView view,
    List<CollectionRow> rows,
    TrackRowSurface surface,
  )
  onRowsReady;
  final ValueListenable<double> backProgress;
  final CollectionView? previewView;

  @override
  State<_FavoritesCollectionTab> createState() =>
      _FavoritesCollectionTabState();
}

class _FavoritesCollectionTabState extends State<_FavoritesCollectionTab> {
  /// 预览层单独一根滚动控制器：搜索预览期间旧结果层与正常列表层同时挂载，
  /// 共用同一控制器会在同帧双挂到两个 ScrollView 上触发断言。
  final ScrollController _previewController = ScrollController();

  @override
  void dispose() {
    _previewController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = widget.l10n;
    final viewModel = widget.viewModel;
    final view = widget.view;
    final rows = view.isSmartList
        ? viewModel.displayRows(view: view, query: widget.query)
        : view.visibleRows;
    final previewView = widget.previewView;
    final SmartListDisplayRows? previewSmart =
        previewView != null && !identical(previewView, view) && view.isSmartList
        ? buildSmartListDisplayRows(previewView.visibleRows, const <String>{})
        : null;
    final List<CollectionRow>? previewRows =
        previewView == null || identical(previewView, view)
        ? null
        : (previewSmart?.rows ?? previewView.visibleRows);
    final previewCounts =
        previewSmart?.versionCounts ?? viewModel.smartVersionCounts;

    return ValueListenableBuilder<double>(
      valueListenable: widget.backProgress,
      builder: (context, rawProgress, _) {
        final double retreat = rawProgress.clamp(0.0, 1.0);
        final bool previewing = retreat > 0;
        // 与页面 _handleBackAction 的优先顺序一致：多选 > 排序 > 搜索。
        // 多选 / 排序预览期间不切到未过滤的搜索预览列表。
        final bool searchPreview =
            previewing &&
            !widget.selecting &&
            !widget.reorderActive &&
            viewModel.state.searching &&
            previewRows != null &&
            previewView != null;

        Widget buildLayer({
          required CollectionView layerView,
          required List<CollectionRow> layerRows,
          required Map<String, int> counts,
          required ScrollController layerController,
        }) {
          return buildFavoritesCollectionBody(
            context,
            l10n: l10n,
            view: layerView,
            rows: layerRows,
            reorderActive: widget.reorderActive,
            selecting: widget.selecting,
            controller: layerController,
            smartVersionCounts: counts,
            isSelected: viewModel.isSelected,
            isMissingRow: (row) =>
                layerView.isSmartList &&
                layerView.identity.smartListId == SmartListIds.missingFiles &&
                row is LocalSongCollectionRow &&
                row.song.isMissing,
            onToggleSmartVersions: viewModel.toggleSmartVersions,
            onRowTap: (index) {
              final target = favoritesRowTapTarget(
                displayRows: layerRows,
                visibleRows: layerView.visibleRows,
                index: index,
              );
              if (target == null) return;
              if (viewModel.handleRowTap(target.row.key, layerView)) return;
              unawaited(
                playFavoritesView(
                  actions: widget.actions,
                  view: layerView,
                  index: target.visibleIndex,
                ),
              );
            },
            onRowTapWithModifiers: (index, {required ctrl, required shift}) {
              final target = favoritesRowTapTarget(
                displayRows: layerRows,
                visibleRows: layerView.visibleRows,
                index: index,
              );
              if (target == null) return;
              if (viewModel.handleRowTap(
                target.row.key,
                layerView,
                ctrl: ctrl,
                shift: shift,
              )) {
                return;
              }
              unawaited(
                playFavoritesView(
                  actions: widget.actions,
                  view: layerView,
                  index: target.visibleIndex,
                ),
              );
            },
            onRowLongPress: (key) {
              if (viewModel.state.selecting &&
                  viewModel.selectionAnchorKey != null) {
                viewModel.selectRangeTo(layerView, key);
                return;
              }
              viewModel.selectRow(key);
            },
            onReorder: (from, to) => reorderFavoritesTracks(
              actions: widget.actions,
              view: layerView,
              from: from,
              to: to,
              reportMutation: (outcome) {
                if (outcome.isFailure && context.mounted) {
                  showAppMessageFor(context, l10n.operationFailed, error: true);
                }
              },
            ),
            rowActionsFor: (rowContext, row) => buildFavoritesRowActions(
              context: rowContext,
              ref: widget.ref,
              l10n: l10n,
              session: viewModel.session,
              view: layerView,
              row: row,
              actions: widget.actions,
              isActive: widget.isActive,
            ),
            onImportLocal: () => unawaited(importLocalAudioFilesFlow(context)),
            onClearSearch: widget.onClearSearch,
            onRowsReady: (displayRows, surface) {
              // 预览期间不触发行就绪后的页面定位消费。
              if (previewing) return;
              widget.onRowsReady(l10n, layerView, displayRows, surface);
            },
            previewRetreat: retreat,
          );
        }

        // 结构恒定：单层与交叉淡化都走同一个 Stack 的第一个子槽，基础层
        // 的元素 / 滚动控制器在预览起止时原地复用，不会同帧出现旧子树还
        // 挂着同一控制器、新子树又挂一次的双挂断言。预览层只在需要时追加。
        final Widget body = Stack(
          fit: StackFit.expand,
          children: [
            buildLayer(
              layerView: view,
              layerRows: rows,
              counts: viewModel.smartVersionCounts,
              layerController: widget.controller,
            ),
            if (searchPreview)
              // 旧搜索结果层保持原样垫在下面；未过滤预览层按进度淡入（取消
              // 时淡出露出原搜索结果），不会在进度刚 > 0 时把旧列表瞬间替换。
              IgnorePointer(
                child: Opacity(
                  opacity: retreat,
                  child: buildLayer(
                    layerView: previewView,
                    layerRows: previewRows,
                    counts: previewCounts,
                    layerController: _previewController,
                  ),
                ),
              ),
          ],
        );
        return IgnorePointer(ignoring: previewing, child: body);
      },
    );
  }
}

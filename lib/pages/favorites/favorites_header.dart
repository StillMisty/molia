/// 收藏页头部：标题行 / 搜索行 / 调整顺序行 / 多选栏，以及两态交叉淡化。
///
/// 所有依赖都由 [FavoritesHeaderData] / [FavoritesSelectionHeaderData] 显式
/// 传入（值 + 回调）：本文件不认识页面 State，也不从 context 读 provider。
/// 极窄宽度策略 / 溢出菜单 / 紧凑尺寸分别拆在同目录的
/// `favorites_compact_policy.dart`、`favorites_header_menus.dart`、
/// `favorites_header_metrics.dart`。
library;

import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../../domain/models/smart_lists.dart';
import '../../services/haptics.dart';
import '../../theme/m3e_context.dart';
import '../../theme/motion_policy.dart';
import '../../widgets/app_card.dart';
import '../../widgets/responsive.dart';
import '../../widgets/channel_search_bar.dart';
import '../../widgets/collection_spine.dart';
import '../../widgets/icon_swap.dart';
import '../../widgets/playlist_cover.dart';
import 'favorites_compact_policy.dart';
import 'favorites_header_data.dart';
import 'favorites_header_menus.dart';
import 'favorites_header_metrics.dart';
import 'favorites_models.dart';

export 'favorites_header_data.dart';

/// 页头三态（常规 / 搜索 / 调整顺序）之一。
Widget buildFavoritesIdleHeader(
  BuildContext context,
  FavoritesHeaderData data,
) {
  if (data.reorderActive) return buildFavoritesReorderHeader(context, data);
  if (data.searching) return buildFavoritesSearchHeader(context, data);
  return buildFavoritesTitleRow(context, data);
}

/// 常驻标题行：合集切换器（弹层）+ 随机 / 搜索 / ⋮（播放暂停在顶栏）。
///
/// 弹层是合集切换与管理的唯一入口：点行切换，弹层内新建 / 重命名 /
/// 删除 / 拖动排序 / 导入收藏都在这里。低频动作全部收进 ⋮。极窄宽度下
/// 随机播放从常驻按钮移进 ⋮ 顶部，仍保留切换器 / 搜索 / ⋮。
Widget buildFavoritesTitleRow(BuildContext context, FavoritesHeaderData data) {
  final l10n = data.l10n;
  final view = data.view;
  final theme = Theme.of(context);
  final metrics = FavoritesHeaderMetrics.of(context);
  final horizontalPadding = context
      .layoutType(ResponsivePageType.browse)
      .horizontalPadding;
  final missingSmartList =
      view.isSmartList &&
      view.identity.smartListId == SmartListIds.missingFiles;
  final canPlay = view.visibleCount > 0 && !missingSmartList;
  final supportingText = libraryBrowseSummary(l10n, data.libraryIndex);
  // 书脊随标题高度缩放（1× 约 40dp；200% 字号不变成一根小短线）。
  final spine = CollectionSpine(height: metrics.heightOf(context) * 0.72);
  final titleStyle =
      (metrics.shortViewport
              ? context.emphasizedTypeScale.titleLarge
              : context.emphasizedTypeScale.headlineSmall)
          .copyWith(letterSpacing: -0.4);
  final coverSize = metrics.shortViewport ? 36.0 : 40.0;
  final coverGap = metrics.isCompactShort ? 8.0 : 12.0;
  return Padding(
    padding: EdgeInsets.fromLTRB(
      horizontalPadding,
      metrics.topPadding,
      horizontalPadding,
      metrics.bottomPadding,
    ),
    child: SizedBox(
      height: metrics.heightOf(context),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final showShuffle =
              !view.isLibraryBrowse &&
              FavoritesCompactPolicy.showTitleShuffle(constraints.maxWidth);
          final overflow = buildFavoritesHeaderOverflow(
            data,
            includeShuffle: !view.isLibraryBrowse && !showShuffle,
          );
          return Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                // 透明交互壳：hover / press 状态、焦点环与 Enter/Space 激活。
                child: AppTapSurface(
                  key: const Key('favoritesTitleSwitcher'),
                  onPressed: () {
                    HapticsService.lightImpact();
                    data.onOpenPicker();
                  },
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      vertical: metrics.isCompactShort ? 0 : 4,
                    ),
                    child: Row(
                      children: [
                        if (data.currentPlaylist != null)
                          PlaylistCover(
                            playlist: data.currentPlaylist!,
                            size: coverSize,
                            borderRadius: M3EShapes.medium,
                            fallback: spine,
                          )
                        else
                          spine,
                        SizedBox(width: coverGap),
                        Expanded(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                view.displayName,
                                // 强调字阶自带字重；字距保持合集标题的收紧口径。
                                style: titleStyle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              if (supportingText != null &&
                                  supportingText.isNotEmpty)
                                Text(
                                  supportingText,
                                  style: context.typeScale.bodySmall.copyWith(
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 2),
                        Icon(
                          Icons.expand_more_rounded,
                          size: 22,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (showShuffle) ...[
                const SizedBox(width: 8),
                M3EIconButton(
                  key: const Key('favoritesShuffleButton'),
                  variant: M3EIconButtonVariant.standard,
                  semanticLabel: l10n.shufflePlay,
                  icon: const Icon(Icons.shuffle_rounded),
                  onPressed: canPlay ? data.onPlayShuffled : null,
                ),
              ],
              const SizedBox(width: 4),
              M3EIconButton(
                key: const Key('favoritesSearchButton'),
                variant: M3EIconButtonVariant.standard,
                semanticLabel: l10n.libraryTabSearch,
                icon: const Icon(Icons.search_rounded),
                onPressed: data.onOpenSearch,
              ),
              if (overflow != null) ...[const SizedBox(width: 4), overflow],
            ],
          );
        },
      ),
    ),
  );
}

/// 搜索行：只有一个输入胶囊（返回键 + 输入 / 清除）；排序 / 调整顺序 /
/// 清空历史已在标题行的 ⋮ 里，搜索态不再挂第二套动作。
Widget buildFavoritesSearchHeader(
  BuildContext context,
  FavoritesHeaderData data,
) {
  final metrics = FavoritesHeaderMetrics.of(context);
  final horizontalPadding = context
      .layoutType(ResponsivePageType.browse)
      .horizontalPadding;
  return Padding(
    padding: EdgeInsets.fromLTRB(
      horizontalPadding,
      metrics.topPadding,
      horizontalPadding,
      metrics.bottomPadding,
    ),
    // 不套固定高度：共享搜索胶囊会随系统文字缩放长高，父级再钉 56 会把
    // hint 压回裁切；搜索态头部允许比标题行高。
    child: ChannelSearchBar(
      controller: data.searchController,
      focusNode: data.searchFocus,
      hintText: data.l10n.favoritesSearchHint,
      readOnly: data.previewing,
      showChannelChip: false,
      leading: M3EIconButton(
        variant: M3EIconButtonVariant.standard,
        semanticLabel: data.l10n.cancel,
        icon: const Icon(Icons.arrow_back_rounded),
        onPressed: data.onExitSearch,
      ),
      onChanged: (_) => data.onQueryChanged(),
    ),
  );
}

/// 排序模式行：标题 + 提示 + 完成。
Widget buildFavoritesReorderHeader(
  BuildContext context,
  FavoritesHeaderData data,
) {
  final theme = Theme.of(context);
  final metrics = FavoritesHeaderMetrics.of(context);
  final horizontalPadding = context
      .layoutType(ResponsivePageType.browse)
      .horizontalPadding;
  final titleStyle =
      (metrics.shortViewport
              ? context.emphasizedTypeScale.titleLarge
              : context.emphasizedTypeScale.headlineSmall)
          .copyWith(letterSpacing: -0.4);
  // 书脊高度与宽度口径与常驻标题行（buildFavoritesTitleRow）保持一致：
  // 默认宽 3、随标题高度缩放，进入排序态不跳宽 / 跳高。
  final spine = CollectionSpine(height: metrics.heightOf(context) * 0.72);
  const spineWidth = 3.0;
  final coverGap = metrics.isCompactShort ? 8.0 : 12.0;
  final leadingInset = spineWidth + coverGap;
  return Padding(
    padding: EdgeInsets.fromLTRB(
      horizontalPadding,
      metrics.topPadding,
      horizontalPadding,
      metrics.bottomPadding,
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Row(
                children: [
                  spine,
                  SizedBox(width: coverGap),
                  Flexible(
                    child: Text(
                      data.view.displayName,
                      style: titleStyle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            M3EIconButton(
              variant: M3EIconButtonVariant.filled,
              semanticLabel: data.l10n.playlistReorderDone,
              icon: const Icon(Icons.done_rounded),
              onPressed: data.onExitReorder,
            ),
          ],
        ),
        Padding(
          padding: EdgeInsets.only(left: leadingInset),
          child: Text(
            data.l10n.playlistReorderHint,
            style: context.typeScale.labelMedium.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    ),
  );
}

/// 多选上下文栏（单行紧凑版）：关闭 / 已选计数 / 全选 / 批量操作。
///
/// 自绘而非 M3ESelectionAppBar：后者在页面内会叠加状态栏安全区，且
/// 「全选」独占一行导致顶栏过高（收藏页顶部已有应用栏，不需要再留安全区）。
/// 配色跟随选中行（`listTheme.item.selectedColor` = secondaryContainer），
/// 不再用 contextualBackground（primaryContainer）：顶部与列表选中态同一
/// 色系；形状按 M3E 上下文栏平铺，不加自绘圆角 / 分隔线。
Widget buildFavoritesSelectionBar(
  BuildContext context,
  FavoritesSelectionHeaderData data,
) {
  final m3e = M3ETheme.of(context);
  final scheme = m3e.colorScheme;
  final background = m3e.listTheme.item.selectedColor(scheme);
  final foreground = scheme.onSecondaryContainer;
  final metrics = FavoritesHeaderMetrics.of(context);
  return ColoredBox(
    key: const Key('favoritesSelectionBar'),
    color: background,
    // 与标题行 / 搜索行同一套垂直留白：进入 / 退出多选头部不跳高。
    child: Padding(
      padding: EdgeInsets.only(
        top: metrics.topPadding,
        bottom: metrics.bottomPadding,
      ),
      child: IconTheme.merge(
        data: IconThemeData(color: foreground),
        child: SizedBox(
          height: metrics.heightOf(context),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final inline = FavoritesCompactPolicy.showInlineSelectionActions(
                constraints.maxWidth,
              );
              return Row(
                children: [
                  const SizedBox(width: 4),
                  M3EIconButton(
                    key: const Key('collectionSelectionClose'),
                    variant: M3EIconButtonVariant.standard,
                    icon: const Icon(Icons.close_rounded),
                    semanticLabel: data.l10n.cancel,
                    onPressed: data.onClose,
                  ),
                  // 计数是纯文本（没有上限，也没有胶囊 / 警告色）。吃掉剩余宽度：
                  // 360dp + 三位数 / 大字号时省略而不是把右侧动作挤出屏幕。
                  Expanded(
                    child: Text(
                      data.l10n.selectionCountSelected(data.selectedCount),
                      key: const Key('collectionSelectionCount'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: m3e.typeScale.titleLarge.copyWith(
                        color: foreground,
                      ),
                    ),
                  ),
                  if (inline) ...[
                    // 全选只负责选中；清空 / 退出只走 ✕。
                    M3EIconButton(
                      key: const Key('collectionSelectionSelectAll'),
                      variant: M3EIconButtonVariant.standard,
                      icon: const Icon(Icons.select_all_rounded),
                      semanticLabel: data.l10n.selectAllItems,
                      onPressed: data.allSelected ? null : data.onSelectAll,
                    ),
                    ..._buildSelectionActions(data),
                    buildFavoritesSelectionOverflow(data),
                  ] else
                    // 极窄宽度：全选与批量动作收进 ⋮，常驻只剩关闭 / 计数 / ⋮。
                    buildFavoritesSelectionCompactMenu(data),
                  const SizedBox(width: 4),
                ],
              );
            },
          ),
        ),
      ),
    ),
  );
}

/// 多选栏只保留两个高频动作（按合集种类定），其余批量动作收进 ⋮。
List<Widget> _buildSelectionActions(FavoritesSelectionHeaderData data) {
  if (data.selectedCount == 0) return const [];
  final l10n = data.l10n;
  final addToPlaylist = M3EIconButton(
    key: const Key('collectionSelectionAddToPlaylist'),
    variant: M3EIconButtonVariant.standard,
    icon: const Icon(Icons.playlist_add_rounded),
    semanticLabel: l10n.addToPlaylist,
    onPressed: data.onCopyToPlaylist,
  );
  if (data.view.isCustom) {
    return [
      M3EIconButton(
        key: const Key('collectionSelectionRemove'),
        variant: M3EIconButtonVariant.standard,
        icon: const Icon(Icons.playlist_remove_rounded),
        semanticLabel: l10n.playlistRemoveTrack,
        onPressed: data.onRemoveFromPlaylist,
      ),
      addToPlaylist,
    ];
  }
  if (data.view.isHistory) {
    return [
      M3EIconButton(
        key: const Key('collectionSelectionDelete'),
        variant: M3EIconButtonVariant.standard,
        icon: const Icon(Icons.delete_rounded),
        semanticLabel: l10n.historyDeleteEntry,
        onPressed: data.onDeleteHistory,
      ),
      addToPlaylist,
    ];
  }
  if (data.view.isLocalSongs) {
    return [
      M3EIconButton(
        key: const Key('collectionSelectionDelete'),
        variant: M3EIconButtonVariant.standard,
        icon: const Icon(Icons.delete_rounded),
        semanticLabel: l10n.delete,
        onPressed: data.onDeleteLocalSongs,
      ),
      addToPlaylist,
    ];
  }
  // 收藏 / 智能列表：收藏开关 + 加入列表（全部已收藏时开关变取消）。
  return [
    M3EIconButton(
      key: const Key('collectionSelectionFavorite'),
      variant: M3EIconButtonVariant.standard,
      icon: IconSwap<bool>(
        value: data.allFavorited,
        builder: (context, allFavorited) => Icon(
          allFavorited
              ? Icons.heart_broken_rounded
              : Icons.favorite_border_rounded,
        ),
      ),
      semanticLabel: data.allFavorited ? l10n.favoriteRemove : l10n.favoriteAdd,
      onPressed: data.onToggleFavorite,
    ),
    addToPlaylist,
  ];
}

/// 预测返回预览中的模式头部交叉淡化（搜索 / 排序 -> 正常标题行）。
class FavoritesHeaderBlend extends StatelessWidget {
  const FavoritesHeaderBlend({
    super.key,
    required this.progress,
    required this.current,
    required this.target,
  });

  final double progress;
  final Widget current;
  final Widget target;

  @override
  Widget build(BuildContext context) {
    if (progress <= 0) return current;
    if (progress >= 1) {
      return IgnorePointer(child: target);
    }
    return Stack(
      alignment: Alignment.topCenter,
      children: [
        IgnorePointer(
          child: Opacity(opacity: 1 - progress, child: current),
        ),
        IgnorePointer(
          child: Opacity(opacity: progress, child: target),
        ),
      ],
    );
  }
}

/// 页头两态（常规 / 多选）交叉淡入淡出。
///
/// 两态高度相同（同一套 [FavoritesHeaderMetrics] 的上下留白 + 行高），避免
/// 切换时头部跳高、列表滚动位置抖动。落定后只挂当前层：隐藏态不参与
/// finder / 焦点 / 点击。
/// 用自绘控制器而不是 `AnimatedSwitcher`（图标切换专用，架构测试会拦），
/// 也不直接用 `AnimatedCrossFade`（隐藏层仍留在树里，测试与焦点会命中原层）。
class FavoritesHeaderCrossFade extends StatefulWidget {
  const FavoritesHeaderCrossFade({
    required this.selecting,
    required this.idle,
    this.selection,
    this.previewRetreat = 0,
    super.key,
  }) : assert(!selecting || selection != null);

  final bool selecting;
  final Widget idle;

  /// 多选栏；非多选态可不传（页面因此不必每帧计算多选表头数据）。
  /// 退场过渡沿用最近一次传入的多选栏，落定后释放。
  final Widget? selection;

  /// 预测返回跟手退出多选的进度（0 = 多选态，1 = 完全回到 idle）。
  final double previewRetreat;

  @override
  State<FavoritesHeaderCrossFade> createState() =>
      _FavoritesHeaderCrossFadeState();
}

class _FavoritesHeaderCrossFadeState extends State<FavoritesHeaderCrossFade>
    with SingleTickerProviderStateMixin {
  static const Duration _duration = M3EMotion.short4;

  late final AnimationController _progress = AnimationController(
    vsync: this,
    value: widget.selecting ? 1 : 0,
  )..addStatusListener(_handleProgressStatus);

  Widget? _lastSelection;

  @override
  void initState() {
    super.initState();
    _lastSelection = widget.selection;
  }

  void _handleProgressStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed) _lastSelection = null;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // effects 时长随系统减弱动效归零（硬切）。
    _progress.duration = effectDurationOf(context, _duration);
  }

  @override
  void didUpdateWidget(covariant FavoritesHeaderCrossFade oldWidget) {
    super.didUpdateWidget(oldWidget);
    final selection = widget.selection;
    if (selection != null) _lastSelection = selection;
    if (oldWidget.selecting == widget.selecting) return;
    final double target = widget.selecting ? 1 : 0;
    if (_progress.duration == Duration.zero) {
      _progress.value = target;
      if (target == 0) _lastSelection = null;
      return;
    }
    _progress.animateTo(target, curve: M3EMotion.emphasizedDecelerate);
  }

  @override
  void dispose() {
    _progress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final double retreat = widget.previewRetreat.clamp(0.0, 1.0);
    return IgnorePointer(
      ignoring: retreat > 0,
      child: AnimatedBuilder(
        animation: _progress,
        builder: (context, _) {
          final double raw = _progress.value;
          final double t = widget.selecting && retreat > 0
              ? (1 - retreat)
              : raw;
          // 落定后只保留当前态：隐藏层不再构建（finder / 键盘焦点 / 语义都
          // 不会命中已经离开的页头）。
          if (t <= 0) {
            return IgnorePointer(
              ignoring: widget.selecting || retreat > 0,
              child: widget.idle,
            );
          }
          final selection = widget.selection ?? _lastSelection;
          if (t >= 1) {
            return IgnorePointer(
              ignoring: !widget.selecting || retreat > 0,
              child: selection ?? widget.idle,
            );
          }
          return Stack(
            alignment: Alignment.topCenter,
            children: [
              IgnorePointer(
                ignoring: widget.selecting || retreat > 0,
                child: Opacity(opacity: 1 - t, child: widget.idle),
              ),
              if (selection != null)
                IgnorePointer(
                  ignoring: !widget.selecting || retreat > 0,
                  child: Opacity(opacity: t, child: selection),
                ),
            ],
          );
        },
      ),
    );
  }
}

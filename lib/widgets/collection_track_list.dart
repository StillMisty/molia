import 'dart:async';

import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../providers/collection_presenter.dart';
import '../theme/motion_policy.dart';
import 'app_scrollbar.dart';
import 'empty_state.dart';
import 'responsive.dart';
import 'row_actions.dart';
import 'track_row.dart';

/// 合集曲目列表脚手架：常显可拖动滚动条 + 固定行高懒加载列表
/// （排序模式换长按重排列表），列表为空时展示调用方给的空态。
///
/// 收藏 / 自建列表 / 播放历史 / 本地歌曲四种合集的列表体共用这一份实现：
/// 滚动条参数、列表内边距、`itemExtent`（行高 + 行距）与行距补白只有这里
/// 一份；调用方只提供可见行、行 key、行内容与空态形状。
class CollectionTrackList<T> extends StatefulWidget {
  const CollectionTrackList({
    super.key,
    required this.controller,
    required this.rows,
    required this.keyOf,
    required this.itemBuilder,
    required this.empty,
    this.onReorder,
    this.surface = const TrackRowSurface(),
  });

  /// 列表上下内边距（水平走页面响应式留白）。
  static const double verticalPadding = 8;

  /// 当前合集的滚动控制器（常显滚动条 + 拖动定位共用）。
  final ScrollController controller;

  /// 可见行：顺序即播放队列顺序。
  final List<T> rows;

  /// 行稳定 key：合集切换 / 删除 / 导入后列表原地刷新，不整段重建、
  /// 不丢滚动位置。同一列表内必须唯一。
  final Key Function(T row) keyOf;

  /// 行内容（点播 / 多选 / 菜单等语义在调用方）；行距由脚手架补齐。
  final Widget Function(BuildContext context, T row, int index) itemBuilder;

  /// 无可见行时的空态：合集为空还是被搜索条件过滤掉，由调用方决定形状。
  final Widget empty;

  /// 非空 = 排序模式：长按行内任意位置拖动落位（`from`/`to` 为
  /// 「直接移动」语义，曲目落在目标下标）。
  final void Function(int from, int to)? onReorder;

  /// 行呈现口径（与 itemBuilder 里行用的同一份 `TrackRowSurface`）：
  /// `itemExtent` 据此取哪一档行高（表格单行 56 / 双行 72 / 紧凑双行 64，
  /// 见 `TrackRow.extentOf(context, surface:)`）；与行渲染差一档会让滚动条
  /// 拇指与拖动定位失准。
  final TrackRowSurface surface;

  @override
  State<CollectionTrackList<T>> createState() => _CollectionTrackListState<T>();

  /// 把第 [index] 行滚到视口中央（长按底栏收藏定位当前播放曲目）。
  ///
  /// 行几何只在这里复刻 `itemExtent` 的口径：`itemExtent` 本身含行距，
  /// 可见判定与居中落点都用「行顶 + 行高」，行距不参与（否则最后一行会
  /// 永远差一个 gap 才算完整可见）。无客户端 / 下标越界时保持空操作；
  /// 已经完整可见时不滚，避免「本来就在眼前却被挪走」。
  static void revealIndex(
    BuildContext context,
    ScrollController controller, {
    required int index,
    required TrackRowSurface surface,
  }) {
    if (index < 0 || !controller.hasClients) return;
    final position = controller.position;
    final double rowHeight = TrackRow.extentOf(context, surface: surface);
    final double top =
        verticalPadding + index * (rowHeight + TrackRow.gapOf(context));
    final double bottom = top + rowHeight;
    final double viewTop = position.pixels;
    final double viewBottom = viewTop + position.viewportDimension;
    if (top >= viewTop && bottom <= viewBottom) return;
    final double target = (top - (position.viewportDimension - rowHeight) / 2)
        .clamp(position.minScrollExtent, position.maxScrollExtent);
    if ((target - position.pixels).abs() < 0.5) return;
    if (reduceMotionOf(context)) {
      controller.jumpTo(target);
      return;
    }
    controller.animateTo(
      target,
      duration: effectDurationOf(context, M3EMotion.medium2),
      curve: M3EMotion.emphasizedDecelerate,
    );
  }
}

class _CollectionTrackListState<T> extends State<CollectionTrackList<T>> {
  /// 排序列表单独用一根控制器：普通列表 ↔ 排序列表切换时，同一控制器不会
  /// 在同一帧短暂挂到两个 ScrollView 上（M3E 滚动条读 position 会断言）。
  ScrollController? _reorderController;

  /// 排序滚动期间共享给父页面 base controller 的同一个 ScrollPosition：
  /// 父页面挂在 base 上的监听、偏移读取与落盘照常生效。
  ScrollController? _bridgedBase;
  ScrollPosition? _bridgedPosition;
  bool _bridgeScheduled = false;

  /// 两种滚动视图共用的 PageStorage 标识：切换时新列表在首帧布局前就恢复
  /// 到最新偏移，不先画旧位置再在帧后跳转。
  final PageStorageKey<Object> _storageKey = PageStorageKey<Object>(Object());

  /// 位于 [_storageKey] 之下的构建上下文，供退出排序瞬间同步写入最新偏移。
  BuildContext? _storageContext;

  @override
  void didUpdateWidget(covariant CollectionTrackList<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.onReorder != null && widget.onReorder == null) {
      final reorder = _reorderController;
      _reorderController = null;
      final double? offset = reorder != null && reorder.hasClients
          ? reorder.offset
          : _bridgedPosition?.pixels;
      _unbridgeBase();
      if (offset != null) _writeStoredOffset(offset);
      if (reorder != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          reorder.dispose();
        });
      }
      return;
    }
    if (oldWidget.controller != widget.controller &&
        _reorderController != null) {
      _unbridgeBase();
      if (widget.onReorder != null && widget.rows.isNotEmpty) {
        _bridgeBase(widget.controller);
      }
    }
  }

  @override
  void dispose() {
    _unbridgeBase();
    final reorder = _reorderController;
    _reorderController = null;
    reorder?.dispose();
    super.dispose();
  }

  ScrollController _reorderControllerFor(ScrollController base) {
    final existing = _reorderController;
    if (existing != null) return existing;
    final offset = base.positions.length == 1 ? base.offset : 0.0;
    return _reorderController = ScrollController(initialScrollOffset: offset);
  }

  void _writeStoredOffset(double offset) {
    final context = _storageContext;
    if (context == null || !offset.isFinite) return;
    final normalized = offset < 0 ? 0.0 : offset;
    PageStorage.maybeOf(context)?.writeState(context, normalized);
  }

  void _scheduleBridge() {
    if (_bridgeScheduled) return;
    _bridgeScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _bridgeScheduled = false;
      if (!mounted || widget.onReorder == null || widget.rows.isEmpty) return;
      _bridgeBase(widget.controller);
    });
  }

  void _bridgeBase(ScrollController base) {
    final reorder = _reorderController;
    if (reorder == null || reorder.positions.length != 1) return;
    final position = reorder.position;
    if (identical(_bridgedBase, base) &&
        identical(_bridgedPosition, position)) {
      return;
    }
    _unbridgeBase();
    // 切换帧里 base 可能还挂着上一个列表的 position；等它在帧末销毁后
    // 由 post-frame 再借接，避免同一帧同一 controller 出现两个 position。
    if (base.positions.isNotEmpty) return;
    base.attach(position);
    _bridgedBase = base;
    _bridgedPosition = position;
  }

  void _unbridgeBase() {
    final base = _bridgedBase;
    final position = _bridgedPosition;
    _bridgedBase = null;
    _bridgedPosition = null;
    if (base == null || position == null) return;
    if (base.positions.contains(position)) {
      base.detach(position);
    }
  }

  Widget _withStorage(Widget child) {
    return KeyedSubtree(
      key: _storageKey,
      child: Builder(
        builder: (context) {
          _storageContext = context;
          return child;
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final rows = widget.rows;
    if (rows.isEmpty) {
      _unbridgeBase();
      return widget.empty;
    }
    final horizontalPadding = context
        .layoutType(ResponsivePageType.browse)
        .horizontalPadding;
    final gap = TrackRow.gapOf(context);
    final itemExtent =
        TrackRow.extentOf(context, surface: widget.surface) + gap;
    final padding = EdgeInsets.fromLTRB(
      horizontalPadding,
      CollectionTrackList.verticalPadding,
      horizontalPadding,
      CollectionTrackList.verticalPadding,
    );
    final onReorder = widget.onReorder;
    if (onReorder == null) {
      return _withStorage(
        AppScrollbar(
          controller: widget.controller,
          child: ListView.builder(
            controller: widget.controller,
            padding: padding,
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            itemExtent: itemExtent,
            itemCount: rows.length,
            itemBuilder: (context, index) => KeyedSubtree(
              key: widget.keyOf(rows[index]),
              child: _buildRow(context, index, gap),
            ),
          ),
        ),
      );
    }
    final reorderController = _reorderControllerFor(widget.controller);
    _scheduleBridge();
    return _withStorage(
      AppScrollbar(
        controller: reorderController,
        child: ReorderableListView.builder(
          scrollController: reorderController,
          padding: padding,
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          itemExtent: itemExtent,
          buildDefaultDragHandles: false,
          itemCount: rows.length,
          onReorderItem: onReorder,
          itemBuilder: (context, index) => ReorderableDelayedDragStartListener(
            key: widget.keyOf(rows[index]),
            index: index,
            child: _buildRow(context, index, gap),
          ),
        ),
      ),
    );
  }

  Widget _buildRow(BuildContext context, int index, double gap) {
    return Padding(
      padding: EdgeInsets.only(bottom: gap),
      child: widget.itemBuilder(context, widget.rows[index], index),
    );
  }
}

/// 合集曲目行：固定行高行 + 多选勾选 + （给了动作时的）管理入口。
///
/// 四种合集的行走同一形状；点播 / 多选 / 动作语义（图标、文案、回调）
/// 都在调用方，这里只组装 [TrackRow]：触摸端动作渲染成行尾 ⋮，桌面端
/// 不渲染 ⋮、行表面右键在落点弹同一组动作的菜单。
class CollectionTrackRow extends StatelessWidget {
  const CollectionTrackRow({
    super.key,
    required this.row,
    required this.position,
    this.surface = const TrackRowSurface(),
    this.trailing,
    this.onTap,
    this.onTapWithModifiers,
    this.onLongPress,
    this.longPressSemanticLabel,
    this.actions,
  });

  /// 行数据（标题 / 歌手 / 时长 / 当前曲目身份 / 多选态）。
  final TrackRowModel row;

  /// 行在列表中的位置（首末外侧大圆角；由 `calculateCardPosition` 算）。
  final M3ECardPosition position;

  /// 列表表面的呈现口径（表格规范 / 封面尺寸 / 勾选策略）。
  final TrackRowSurface surface;

  /// 行尾插槽（排序把手 / 缓存标记等）。
  final Widget? trailing;

  final VoidCallback? onTap;

  /// 桌面「带修饰键的点击」：Ctrl / Shift 在点击瞬间读取后交给调用方解释；
  /// 非空时替代 [onTap]（普通点击同样从这里进，由调用方落回既有语义）。
  /// 只有桌面平台注入（见收藏页），触摸端不注入、行为与 [onTap] 一致。
  final void Function(bool ctrl, bool shift)? onTapWithModifiers;

  final VoidCallback? onLongPress;

  /// 长按动作的无障碍名（多选时 = 「选中到这里」）。
  ///
  /// 读屏没有长按手势，用 [CustomSemanticsAction] 把同一语义暴露成动作；
  /// 非多选态传 null，避免把「进入多选」误读成范围选择。
  final String? longPressSemanticLabel;

  /// 行动作描述；null / 空 = 无动作（多选与排序模式：没有 ⋮，桌面端
  /// 也没有右键菜单）。
  final List<RowAction>? actions;

  @override
  Widget build(BuildContext context) {
    final tapWithModifiers = onTapWithModifiers;
    final rowActions = actions ?? const <RowAction>[];
    // 触摸端行尾 ⋮：与缓存标签并排；桌面端入口是行表面右键。
    final menu = !isDesktopPlatform() && rowActions.isNotEmpty
        ? RowActionMenuButton(
            actions: rowActions,
            semanticLabel: AppLocalizations.of(context)!.trackActionsTooltip,
            compact: true,
          )
        : null;
    final trailingWidget = _mergeTrailing(trailing, menu);
    final rowWidget = TrackRow(
      model: row,
      surface: surface,
      position: position,
      trailing: trailingWidget,
      // 修饰键在点击回调里读：行只在列表数据变化时重建，按下 Ctrl 本身
      // 不会触发重建；build 时读会把「上一次构建」的按键状态固化到点击上。
      onTap: tapWithModifiers == null
          ? onTap
          : () => tapWithModifiers(
              HardwareKeyboard.instance.isControlPressed,
              HardwareKeyboard.instance.isShiftPressed,
            ),
      onLongPress: onLongPress,
      // 桌面端入口是行表面右键：动作编译成同一份菜单，在落点弹出。
      onSecondaryTap: rowActionsAtPointer(context, rowActions),
    );
    final longPressLabel = longPressSemanticLabel;
    // 结构恒定：多选进入 / 退出时语义动作在空与非空之间切换，但外层
    // Semantics 始终在位，避免 TrackRow / CardListSurface 被重挂而丢失
    // 圆角 morph、hover / focus 与隐式动画状态。
    return Semantics(
      customSemanticsActions: longPressLabel == null || onLongPress == null
          ? null
          : {CustomSemanticsAction(label: longPressLabel): onLongPress!},
      child: rowWidget,
    );
  }

  /// 行尾内容按出现顺序并排（缓存标签 / 拖动把手 + ⋮）；都为 null 时整个
  /// 插槽留空，行内网格不变。
  Widget? _mergeTrailing(Widget? trailing, Widget? menu) {
    if (trailing == null) return menu;
    if (menu == null) return trailing;
    return Row(mainAxisSize: MainAxisSize.min, children: [trailing, menu]);
  }
}

/// 搜索无结果空态：合集本身有内容，只是被搜索条件过滤掉。
///
/// 与合集为空共用共享 [EmptyState] 配方；调用方可给「清除搜索」等脱困动作。
class CollectionSearchEmpty extends StatelessWidget {
  const CollectionSearchEmpty({super.key, required this.message, this.action});

  final String message;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: EmptyState(
          icon: Icons.search_off_rounded,
          message: message,
          action: action,
        ),
      ),
    );
  }
}

/// 行动作流程回调：投影器决定一行「有哪些动作」，页面只在这里接上对应流程
/// （加入列表 / 换源 / 移除 / 收藏开关 / 删除）；回调可为异步写入，模块负责
/// fire-and-forget。
class CollectionRowActionWiring {
  const CollectionRowActionWiring({
    this.onCopy,
    this.onSwap,
    this.onRemoveFromPlaylist,
    this.onRemoveFromFavorites,
    this.onToggleFavorite,
    this.onDeleteHistory,
    this.onDeleteLocalSong,
    this.onEditLocalTitle,
    this.onLocateLocalFile,
    this.onRefreshLocalInfo,
    this.isFavorite = false,
    this.localSongCached = false,
    this.localSongImported = false,
  });

  final Future<void> Function()? onCopy;
  final Future<void> Function()? onSwap;
  final Future<void> Function()? onRemoveFromPlaylist;
  final Future<void> Function()? onRemoveFromFavorites;
  final Future<void> Function()? onToggleFavorite;
  final Future<void> Function()? onDeleteHistory;
  final Future<void> Function()? onDeleteLocalSong;
  final Future<void> Function()? onEditLocalTitle;
  final Future<void> Function()? onLocateLocalFile;
  final Future<void> Function()? onRefreshLocalInfo;

  /// 本地歌曲行当前是否已收藏（收藏开关的图标与文案）。
  final bool isFavorite;

  /// 本地歌曲行的来源（删除文案区分清缓存 / 只移出列表 / 删下载）。
  final bool localSongCached;
  final bool localSongImported;
}

/// 把投影器给出的动作声明编译成 [RowAction]（触摸端 ⋮ / 桌面右键菜单
/// 共用）：图标 / 文案 / 移除类配色只有这一份实现。
///
/// 接线缺席 = 动作不存在：宁可少一条，也不生成点了没反应的条目（行上看得到
/// 的动作一定可执行，这是 [RowAction.onPressed] 非空的同一条承诺）。
List<RowAction> buildCollectionRowActions({
  required AppLocalizations l10n,
  required List<CollectionRowActionSpec> specs,
  required CollectionRowActionWiring wiring,
}) {
  final actions = <RowAction>[];
  for (final spec in specs) {
    final action = switch (spec.kind) {
      CollectionRowActionKind.addToPlaylist => _action(
        icon: Icons.playlist_add_rounded,
        label: l10n.addToPlaylist,
        onPressed: wiring.onCopy,
      ),
      CollectionRowActionKind.swapSource => _action(
        icon: Icons.swap_horiz_rounded,
        label: l10n.sourceSwap,
        onPressed: wiring.onSwap,
      ),
      CollectionRowActionKind.removeFromPlaylist => _action(
        icon: Icons.playlist_remove_rounded,
        label: l10n.playlistRemoveTrack,
        destructive: true,
        onPressed: wiring.onRemoveFromPlaylist,
      ),
      CollectionRowActionKind.removeFromFavorite => _action(
        icon: Icons.delete_rounded,
        label: l10n.favoriteRemove,
        destructive: true,
        onPressed: wiring.onRemoveFromFavorites,
      ),
      CollectionRowActionKind.toggleFavorite => _action(
        icon: wiring.isFavorite
            ? Icons.heart_broken_rounded
            : Icons.favorite_border_rounded,
        label: wiring.isFavorite ? l10n.favoriteRemove : l10n.favoriteAdd,
        onPressed: wiring.onToggleFavorite,
      ),
      CollectionRowActionKind.deleteHistoryEntry => _action(
        icon: Icons.delete_rounded,
        label: l10n.historyDeleteEntry,
        destructive: true,
        onPressed: wiring.onDeleteHistory,
      ),
      CollectionRowActionKind.editLocalTitle => _action(
        icon: Icons.edit_rounded,
        label: l10n.localTitleEdit,
        onPressed: wiring.onEditLocalTitle,
      ),
      CollectionRowActionKind.locateLocalFile => _action(
        icon: Icons.find_replace_rounded,
        label: l10n.localFileLocate,
        onPressed: wiring.onLocateLocalFile,
      ),
      CollectionRowActionKind.refreshLocalInfo => _action(
        icon: Icons.sync_rounded,
        label: l10n.localRefreshInfo,
        onPressed: wiring.onRefreshLocalInfo,
      ),
      CollectionRowActionKind.deleteLocalSong => _action(
        icon: Icons.delete_rounded,
        label: wiring.localSongCached
            ? l10n.localSongsCachedRemove
            : wiring.localSongImported
            ? l10n.localSongsRemove
            : l10n.downloadDelete,
        destructive: true,
        onPressed: wiring.onDeleteLocalSong,
      ),
    };
    if (action != null) actions.add(action);
  }
  return actions;
}

/// 单条动作编译：回调缺席返回 null（整条动作不出现）。
RowAction? _action({
  required IconData icon,
  required String label,
  required Future<void> Function()? onPressed,
  bool destructive = false,
}) {
  if (onPressed == null) return null;
  return RowAction(
    icon: icon,
    label: label,
    destructive: destructive,
    onPressed: () => unawaited(onPressed()),
  );
}

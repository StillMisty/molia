import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../providers/app_providers.dart';
import '../providers/discover_provider.dart';
import '../providers/search_assist_controller.dart';
import '../providers/search_provider.dart';
import '../theme/motion_policy.dart';
import 'adaptive_layout.dart';
import 'ai_dj_carousel.dart';
import 'channel_search_bar.dart';
import 'cross_fade_swap.dart';
import 'discover_layout.dart';
import 'empty_state.dart';
import 'search_assist_panel.dart';
import 'search_section.dart';
import 'shell_page_visibility.dart';

AppLocalizations _l10n(BuildContext context) =>
    AppLocalizations.of(context) ?? lookupAppLocalizations(const Locale('zh'));

/// 发现页「搜索」tab：搜索框 + 搜索结果。
class LibrarySearchTab extends ConsumerStatefulWidget {
  const LibrarySearchTab({
    super.key,
    this.controller,
    this.focusNode,
    this.backPreview,
  });

  /// 结果列表滚动控制器（宿主页面注入：重复点击底栏资料库时回顶）；
  /// 为空时由 [SearchSection] 自建。
  final ScrollController? controller;

  /// 搜索输入框焦点节点（宿主页面注入：重复点击「资料库」时聚焦搜索框）。
  ///
  /// 为空时自建；注入时生命周期归宿主，本组件只负责监听焦点。
  final FocusNode? focusNode;

  /// 预测返回退出搜索的跟手进度（0 = 搜索态，1 = 浏览态）。
  final ValueListenable<double>? backPreview;

  @override
  ConsumerState<LibrarySearchTab> createState() => _LibrarySearchTabState();
}

class _LibrarySearchTabState extends ConsumerState<LibrarySearchTab>
    with AutomaticKeepAliveClientMixin {
  final TextEditingController _searchController = TextEditingController();
  late final FocusNode _searchFocusNode;
  late final bool _ownsSearchFocusNode;
  late final SearchInputBinding _searchInput;
  late final SearchProvider _searchProvider;
  late final SearchAssistController _assist;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _ownsSearchFocusNode = widget.focusNode == null;
    _searchFocusNode =
        widget.focusNode ?? FocusNode(debugLabel: 'librarySearchField');
    _searchProvider = ref.read(searchControllerProvider);
    _searchInput = SearchInputBinding(
      session: _searchProvider.session,
      controller: _searchController,
    );
    _assist = SearchAssistController(
      search: _searchProvider,
      hotKeywords: () => ref.read(discoverProvider).hotSearches,
    );
    ref.listenManual(discoverProvider, (previous, next) {
      if (!mounted) return;
      _assist.refreshHotKeywords();
      final channelChanged = previous?.channelKey != next.channelKey;
      final hotSearchTurnedOn =
          next.hotSearchEnabled &&
          !(previous?.hotSearchEnabled ?? false) &&
          _searchFocusNode.hasFocus;
      if (channelChanged || hotSearchTurnedOn) {
        _scheduleLoadHotSearches();
      }
    });
    _scheduleLoadHotSearches();
    _searchFocusNode.addListener(_onFocusChanged);
  }

  /// 热搜加载会写 provider 状态，不能在 build / initState 同步触发：排到帧末。
  void _scheduleLoadHotSearches() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(ref.read(discoverProvider.notifier).loadHotSearches());
    });
  }

  void _onFocusChanged() {
    final focused = _searchFocusNode.hasFocus;
    if (focused) _scheduleLoadHotSearches();
    _assist.setFocused(focused);
  }

  @override
  void dispose() {
    _searchFocusNode.removeListener(_onFocusChanged);
    _assist.dispose();
    _searchInput.dispose();
    _searchController.dispose();
    if (_ownsSearchFocusNode) _searchFocusNode.dispose();
    super.dispose();
  }

  /// 辅助建议可见时接管 ↑↓ / Enter；结果面的键盘模型保持不变。
  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    // 预测返回预览期间输入框只读：连键盘辅助选择一并挡住，提交前不改查询。
    if ((widget.backPreview?.value ?? 0) > 0) return KeyEventResult.handled;
    if (!_assist.value.showSuggestions) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowDown) {
      _assist.moveHighlight(1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      _assist.moveHighlight(-1);
      return KeyEventResult.handled;
    }
    if ((key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter) &&
        !_searchController.value.composing.isValid) {
      if (event is KeyRepeatEvent) return KeyEventResult.handled;
      if (_assist.selectHighlighted()) return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    // 壳层不可见时放弃搜索订阅（见 ShellPageVisibility）；可见时只选
    // isSearchActive，结果 / 预览高亮变化交给 SearchSection 自己重建。
    final visible = ShellPageVisibility.maybeVisibleOf(context) ?? true;
    // Consumer 只订阅搜索会话；AI 开关与 gutter 用 select 单独订阅，避免整页跟随重建。
    return Consumer(
      builder: (context, ref, child) {
        final isSearchActive = visible
            ? ref.watch(searchProvider.select((state) => state.isSearchActive))
            : ref.read(searchProvider).isSearchActive;

        // AI 推歌开启时，下方空占位让位给推荐流（推荐流自身有引导卡 / 骨架 /
        // 错误卡）；关闭时保留「输入关键词搜索歌曲」占位。
        final aiDjEnabled = ref.watch(
          maybeAiDjProvider.select((state) => state?.enabled ?? false),
        );
        // 短横屏（手机横屏）纵向只够「搜索条 + 结果」：AI 推歌轮播固定
        // 198 高，连头带间距 ~256，塞进来会把搜索页挤爆；此时不渲染轮播，
        // AI 内容仍可从 AI 推歌页进入。
        final shortViewport = AdaptiveLayoutScope.of(context).isShortViewport;
        final gutter = discoverGutterOf(context);

        // 稳定的内容子树只在搜索态 / 布局 / AI 开关变化时构造一次；
        // 预测返回进度回调只重排透明度、裁剪与只读包装。
        final Widget normal = Column(
          children: [
            Padding(
              padding: EdgeInsets.symmetric(horizontal: gutter),
              child: SearchAssistPanel(controller: _assist),
            ),
            // 浏览态：AI 推歌推荐流（搜索激活时让位给结果区；短横屏不渲染，
            // 见上方 shortViewport 的纵向预算说明）。
            //
            // 用 AnimatedSize 收起而不是直接拔掉：轮播占 198 + 间距，搜索激活
            // 时整块突然消失会让下方输入区向上跳约 256dp。减弱动效时
            // `effectDurationOf` 归零，等价于原来的硬切。
            if (!shortViewport)
              AnimatedSize(
                duration: effectDurationOf(context, M3EMotion.short4),
                curve: M3EMotion.emphasized,
                alignment: Alignment.topCenter,
                clipBehavior: Clip.hardEdge,
                child: isSearchActive
                    ? const SizedBox(width: double.infinity)
                    : const AiDjCarousel(),
              ),
            Expanded(
              child: RepaintBoundary(
                // 浏览态 ↔ 结果态是整块内容换身份：CrossFadeSwap 保留旧层
                // 做离场，不会出现中间一帧空白。
                child: CrossFadeSwap(
                  value: isSearchActive,
                  child: isSearchActive
                      ? SearchSection(
                          controller: widget.controller,
                          assist: _assist,
                        )
                      : (aiDjEnabled && !shortViewport
                            ? const SizedBox.shrink()
                            : _buildIdle(context)),
                ),
              ),
            ),
          ],
        );
        final backPreview = widget.backPreview;
        final Widget browse = Column(
          children: [
            if (!shortViewport)
              ClipRect(
                child: _PreviewHeightFactor(
                  progress: backPreview,
                  child: const AiDjCarousel(),
                ),
              ),
            Expanded(
              child: RepaintBoundary(
                child: aiDjEnabled && !shortViewport
                    ? const SizedBox.shrink()
                    : _buildIdle(context),
              ),
            ),
          ],
        );
        // 预测预览期间搜索框与结果 / 浏览层都不可交互：不聚焦、不编辑、
        // 不点播；提交前不改查询或会话状态。
        return _PreviewingBuilder(
          progress: backPreview,
          builder: (context, previewing) => IgnorePointer(
            ignoring: previewing,
            child: Focus(
              canRequestFocus: false,
              skipTraversal: true,
              onKeyEvent: _handleKey,
              child: Column(
                children: [
                  Padding(
                    // 与内容栏同一 gutter；条内只放搜索输入，渠道控件由页面顶部
                    // 唯一选择入口承担；搜索 tab 与 Ctrl+F 共用同一条胶囊。
                    padding: EdgeInsets.fromLTRB(
                      gutter,
                      discoverPageTopPadding,
                      gutter,
                      discoverSectionGap,
                    ),
                    child: ChannelSearchBar(
                      controller: _searchController,
                      focusNode: _searchFocusNode,
                      hintText: _l10n(context).searchHint,
                      readOnly: previewing,
                      // 无 chip 变体：胶囊 / 高度 / 清除键 / 焦点环与 Ctrl+F 同源，
                      // 渠道控件留在页面顶部，搜索 tab 切来切去不会多出一个入口。
                      showChannelChip: false,
                      onSubmitted: (value) {
                        if ((widget.backPreview?.value ?? 0) > 0) return;
                        _searchProvider.submitSearch(value);
                        _searchFocusNode.unfocus();
                      },
                    ),
                  ),
                  Expanded(
                    // 结构恒定：预览层只在 progress > 0 时追加，正常内容始终位于
                    // 同一条路径上（搜索列表的滚动控制器不会在子树搬家的一帧里
                    // 挂到两个 scroll view 上）。
                    child: _PreviewContentStack(
                      progress: backPreview,
                      normal: normal,
                      browse: browse,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// 未搜索时的空态：提示输入关键词（共享 EmptyState 配方）。
  ///
  /// 紧凑矮窗 + 大字号下剩余高度可能不够放完整空态：放进可滚动容器，
  /// 内容不满一屏时仍垂直居中，装不下时滚动而不是裁切 / 溢出。
  Widget _buildIdle(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: math.max(0, constraints.maxHeight - 48),
          ),
          child: Center(
            child: EmptyState(
              icon: Icons.search_rounded,
              message: _l10n(context).searchIdleHint,
            ),
          ),
        ),
      ),
    );
  }
}

/// 只在预览状态跨过 0 时重建外层只读 / 屏蔽壳，不跟随每帧进度刷新。
class _PreviewingBuilder extends StatefulWidget {
  const _PreviewingBuilder({required this.progress, required this.builder});

  final ValueListenable<double>? progress;
  final Widget Function(BuildContext context, bool previewing) builder;

  @override
  State<_PreviewingBuilder> createState() => _PreviewingBuilderState();
}

class _PreviewingBuilderState extends State<_PreviewingBuilder> {
  late bool _previewing;

  static bool _read(ValueListenable<double>? progress) =>
      (progress?.value ?? 0) > 0;

  @override
  void initState() {
    super.initState();
    _previewing = _read(widget.progress);
    widget.progress?.addListener(_handleProgress);
  }

  @override
  void didUpdateWidget(covariant _PreviewingBuilder oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.progress != widget.progress) {
      oldWidget.progress?.removeListener(_handleProgress);
      widget.progress?.addListener(_handleProgress);
    }
    _previewing = _read(widget.progress);
  }

  @override
  void dispose() {
    widget.progress?.removeListener(_handleProgress);
    super.dispose();
  }

  void _handleProgress() {
    final next = _read(widget.progress);
    if (next == _previewing) return;
    setState(() => _previewing = next);
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _previewing);
}

/// 两层内容的进度交叉淡化包装；正常的搜索结果与浏览空态子树保持同一实例。
class _PreviewContentStack extends StatelessWidget {
  const _PreviewContentStack({
    required this.progress,
    required this.normal,
    required this.browse,
  });

  final ValueListenable<double>? progress;
  final Widget normal;
  final Widget browse;

  Widget _buildStack(double preview) {
    return Stack(
      fit: StackFit.expand,
      children: [
        Opacity(opacity: 1 - preview, child: normal),
        if (preview > 0)
          IgnorePointer(
            ignoring: true,
            child: Opacity(opacity: preview, child: browse),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final listenable = progress;
    if (listenable == null) return _buildStack(0);
    return ValueListenableBuilder<double>(
      valueListenable: listenable,
      builder: (context, raw, _) => _buildStack(raw.clamp(0.0, 1.0)),
    );
  }
}

/// 浏览层轮播的纵向收裁：只为 heightFactor 订阅进度，轮播子树不重建。
class _PreviewHeightFactor extends StatelessWidget {
  const _PreviewHeightFactor({required this.progress, required this.child});

  final ValueListenable<double>? progress;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final listenable = progress;
    if (listenable == null) {
      return Align(
        alignment: Alignment.topCenter,
        heightFactor: 0,
        child: child,
      );
    }
    return ValueListenableBuilder<double>(
      valueListenable: listenable,
      child: child,
      builder: (context, raw, child) => Align(
        alignment: Alignment.topCenter,
        heightFactor: raw.clamp(0.0, 1.0),
        child: child,
      ),
    );
  }
}

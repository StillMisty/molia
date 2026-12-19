import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../domain/models/discover.dart';
import '../l10n/app_localizations.dart';
import '../pages/discover_tracks_page.dart';
import '../providers/discover_provider.dart';
import '../providers/paged_list_controller.dart';
import '../services/haptics.dart';
import '../theme/m3e_context.dart';
import 'app_scrollbar.dart';
import 'app_search_bar.dart';
import 'cover_hero.dart';
import 'discover_layout.dart';
import 'empty_state.dart';
import 'library_cover.dart';
import 'm3e_page_route.dart';
import 'paged_list_auto_load.dart';
import 'row_extent.dart';
import 'shell_page_visibility.dart';
import 'skeleton.dart';

AppLocalizations _l10n(BuildContext context) =>
    AppLocalizations.of(context) ?? lookupAppLocalizations(const Locale('zh'));

/// 歌单封面共享元素 tag。
///
/// 带上渠道 key：不同平台可能出现相同歌单 id，仅用 id 会在切换渠道后的
/// 过渡帧里撞 tag；同一渠道内 id 唯一，详情页复用同一个值。
String _playlistCoverTag(String channelKey, String playlistId) =>
    'discover-playlist-cover:$channelKey:$playlistId';

/// 资料页「歌单」tab：平台选择 + 歌单搜索 / 标签筛选 / 歌单列表（分页）。
class DiscoverPlaylistsTab extends ConsumerStatefulWidget {
  const DiscoverPlaylistsTab({super.key, this.controller});

  /// 歌单列表滚动控制器（宿主页面注入：重复点击底栏资料库时回顶）；
  /// 为空时自建（独立挂载 / 测试）。
  final ScrollController? controller;

  @override
  ConsumerState<DiscoverPlaylistsTab> createState() =>
      _DiscoverPlaylistsTabState();
}

class _DiscoverPlaylistsTabState extends ConsumerState<DiscoverPlaylistsTab>
    with AutomaticKeepAliveClientMixin {
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();

  /// 自带控制器：宿主未注入时使用（随 State 释放）。
  ScrollController? _ownedController;

  /// 歌单列表滚动控制器（常显滚动条，支持手拖定位）。
  ScrollController get _scrollController =>
      widget.controller ?? (_ownedController ??= ScrollController());

  List<DiscoverTag> _hotTags = const [];
  List<DiscoverTagCategory> _tagCategories = const [];

  /// 标签请求是否在途：数据到达前用同高骨架撑住标签行，避免歌单区下跳。
  bool _tagsLoading = false;

  /// 标签请求代际：切渠道后丢弃在途的旧响应，也不让旧响应提前结束
  /// 新渠道的加载态。
  int _tagRequestId = 0;

  String _selectedTag = '';
  String _query = '';
  late final PagedListController<DiscoverPlaylist> _paged;

  /// 输入防抖：停止输入 300ms 后才提交搜索（与搜索会话同一节奏）。
  ///
  /// 直接每次按键都发请求会把分页控制器打成一串过期代际；回车仍然立即提交。
  Timer? _searchDebounce;

  static const Duration _searchDebounceDelay = Duration(milliseconds: 300);

  /// 当前已加载数据的平台（切换平台时重置并重载）。
  String? _loadedSourceKey;

  /// 本 tab 当前是否可见（壳层隐藏页不发起标签 / 歌单请求）。
  bool _visible = true;

  /// 歌单卡片高度：封面 56 为最小值，标题 / 副标题按系统文字缩放增长；
  /// 加卡片上下内边距 8+8。
  ///
  /// 真实 CJK 字体在 1.3× 下常比 token 行高多 2–4px（TextPainter 的字体
  /// 回退度量），因此内容侧预留 4px 安全余量；1.0× 下仍被 56 的最小值
  /// 覆盖，默认视觉保持 72 + 8 间距不变。
  double _playlistCardHeight(BuildContext context) {
    final m3e = M3ETheme.of(context);
    return scaledRowExtentOf(
      context,
      minExtent: 56,
      styles: [m3e.typeScale.titleSmall, m3e.typeScale.bodySmall],
      stacked: true,
      extra: 2,
      allowance: 4,
      padding: 16,
    );
  }

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _paged = PagedListController<DiscoverPlaylist>(
      fetchPage: _fetchPlaylistPage,
      keyOf: (playlist) => playlist.id,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => _ensureSourceLoaded());
  }

  Future<PagedResult<DiscoverPlaylist>> _fetchPlaylistPage(int page) async {
    final provider = _provider;
    final result = _query.isEmpty
        ? await provider.loadPlaylists(_selectedTag, page)
        : await provider.searchPlaylists(_query, page);
    return PagedResult(
      items: result.playlists,
      // total 可能是平台占位值（mg/tx 为 99999）：以「本页是否满员」判断更多。
      hasMore:
          result.playlists.length >= result.limit &&
          (result.total <= 0 || page * result.limit < result.total),
      total: result.total,
    );
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _paged.dispose();
    _searchController.dispose();
    _searchFocusNode.dispose();
    _ownedController?.dispose();
    super.dispose();
  }

  /// 触底自动加载：统一由 [PagedListAutoLoad] 驱动（失败后不自动重试，
  /// 保留页脚「重试」兜底）。
  DiscoverProvider get _provider => ref.read(discoverProvider.notifier);

  void _ensureSourceLoaded() {
    if (!mounted || !_visible) return;
    final provider = _provider;
    if (!provider.hasDiscoverSource) return;
    if (_loadedSourceKey == provider.channelKey) return;
    _loadedSourceKey = provider.channelKey;
    _searchDebounce?.cancel();
    _hotTags = const [];
    _tagCategories = const [];
    _selectedTag = '';
    _query = '';
    _searchController.clear();
    _paged.reset();
    _loadTags();
    _paged.loadFirstPage();
  }

  Future<void> _loadTags() async {
    final requestId = ++_tagRequestId;
    if (mounted) setState(() => _tagsLoading = true);
    try {
      final result = await _provider.loadTags();
      if (!mounted || requestId != _tagRequestId) return;
      setState(() {
        _hotTags = result.hotTags;
        _tagCategories = result.categories;
        _tagsLoading = false;
      });
    } catch (_) {
      // 标签失败不阻塞「全部」歌单浏览；用户可重试或直接搜索。
      if (!mounted || requestId != _tagRequestId) return;
      setState(() => _tagsLoading = false);
    }
  }

  /// 重试 / 切换筛选条件：使在途请求过期后重新加载首屏。
  Future<void> _reload() async {
    _paged.reset();
    await _paged.loadFirstPage();
  }

  /// 下拉刷新：不清空列表，避免刷新期间闪回骨架 / 空态。
  ///
  /// [PagedListController.loadFirstPage] 成功时整页替换现有项，失败时回到首屏
  /// 失败态；它自身在 `isLoading` 时会早退（重复下拉不会叠加请求）。
  Future<void> _refresh() => Future.wait([_loadTags(), _paged.loadFirstPage()]);

  /// 筛选条件的唯一提交入口：搜索词与标签互斥，chip / 输入框只反映这里
  /// 写入的状态，避免出现「chip 显示标签、列表却是搜索结果」的撒谎。
  void _applyFilters({required String query, required String tagId}) {
    final nextQuery = query.trim();
    if (nextQuery == _query && tagId == _selectedTag) return;
    _searchDebounce?.cancel();
    // 互斥的另一半被清空时输入框也跟着清：选标签后不能还留着一串旧搜索词。
    if (nextQuery.isEmpty && _searchController.text.isNotEmpty) {
      _searchController.clear();
    }
    setState(() {
      _query = nextQuery;
      _selectedTag = tagId;
    });
    _reload();
  }

  void _selectTag(String tagId) {
    if (_selectedTag == tagId) return;
    _applyFilters(query: '', tagId: tagId);
  }

  void _submitSearch(String value) {
    // 提交搜索即放弃标签筛选（两者互斥）。
    _applyFilters(query: value, tagId: '');
  }

  void _clearSearch() {
    _searchDebounce?.cancel();
    _searchController.clear();
    _applyFilters(query: '', tagId: _selectedTag);
  }

  void _openPlaylist(DiscoverPlaylist playlist) {
    HapticsService.lightImpact();
    final provider = _provider;
    Navigator.of(context).push(
      M3EPageRoute<void>(
        builder: (_) => DiscoverTracksPage(
          title: playlist.name,
          coverUrl: playlist.coverUrl,
          coverHeroTag: _playlistCoverTag(provider.channelKey, playlist.id),
          importable: true,
          loader: (page) => provider.loadPlaylistDetail(playlist.id, page),
        ),
      ),
    );
  }

  Future<void> _openLinkDialog() async {
    final l10n = _l10n(context);
    final controller = TextEditingController();
    final input = await M3EDialog.show<String>(
      context,
      dialog: M3EDialog(
        title: l10n.discoverOpenPlaylist,
        content: M3ETextField(
          controller: controller,
          placeholder: l10n.discoverOpenPlaylistHint,
          autofocus: true,
          onSubmitted: (value) => Navigator.of(context).pop(value.trim()),
        ),
        actions: [
          M3EButton.text(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(l10n.cancel),
          ),
          M3EButton.filled(
            onPressed: () => Navigator.of(context).pop(controller.text.trim()),
            child: Text(l10n.discoverOpen),
          ),
        ],
      ),
    );
    if (!mounted || input == null || input.isEmpty) return;
    final provider = _provider;
    Navigator.of(context).push(
      M3EPageRoute<void>(
        builder: (_) => DiscoverTracksPage(
          title: l10n.discoverOpenPlaylist,
          importable: true,
          loader: (page) => provider.loadPlaylistDetail(input, page),
        ),
      ),
    );
  }

  Future<void> _showAllTags() async {
    final l10n = _l10n(context);
    // 空分类只会留下一个没有标签的标题（平台数据不完整时常见），不展示。
    final categories = _tagCategories
        .where((category) => category.tags.isNotEmpty)
        .toList(growable: false);
    final selected = await M3EBottomSheet.show<String>(
      context,
      builder: (sheetContext) {
        final sheetTheme = M3ETheme.of(sheetContext);
        return SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                height: sheetTheme.bottomSheetTheme.fullScreenHeaderHeight,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(
                      l10n.discoverAllTags,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: sheetTheme.typeScale.titleLarge.copyWith(
                        color: sheetTheme.colorScheme.onSurface,
                      ),
                    ),
                  ),
                ),
              ),
              const M3EDivider(),
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 4),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    // 「全部」是清空筛选的唯一出口；返回空串 = 无标签。
                    M3EChip(
                      key: const Key('discoverAllTagsChip'),
                      type: M3EChipType.filter,
                      label: l10n.discoverAll,
                      selected: _selectedTag.isEmpty,
                      onPressed: () => Navigator.of(sheetContext).pop(''),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  children: [
                    for (final category in categories) ...[
                      Padding(
                        padding: const EdgeInsets.only(top: 8, bottom: 4),
                        child: Text(
                          category.name,
                          style: sheetContext.typeScale.titleSmall,
                        ),
                      ),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final tag in category.tags)
                            M3EChip(
                              type: M3EChipType.filter,
                              label: tag.name,
                              selected: _selectedTag == tag.id,
                              onPressed: () =>
                                  Navigator.of(sheetContext).pop(tag.id),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
    if (selected != null) _selectTag(selected);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    // 可见性门控：隐藏的常驻 tab 不订阅、也不排加载（见 ShellPageVisibility）。
    final visible = ShellPageVisibility.maybeVisibleOf(context) ?? true;
    _visible = visible;
    final provider = visible
        ? ref.watch(discoverProvider)
        : ref.read(discoverProvider);
    // 渠道无发现能力时资料页会隐藏本 tab，这里兜底（切换渠道的瞬间）。
    if (!provider.hasDiscoverSource || !provider.supportsPlaylists) {
      return const SizedBox.shrink();
    }
    if (visible && _loadedSourceKey != provider.channelKey) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _ensureSourceLoaded(),
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final gutter = discoverGutterOf(context);
        final contentWidth = discoverContentWidthOf(
          context,
          constraints.maxWidth,
        );
        return ValueListenableBuilder<PagedListState<DiscoverPlaylist>>(
          valueListenable: _paged,
          // 分页状态是不可变值：歌单区按最新快照重建（宿主注入的滚动控制器不变）。
          builder: (context, state, _) {
            final l10n = _l10n(context);
            final theme = Theme.of(context);
            return AppScrollbar(
              controller: _scrollController,
              // 刷新指示器放在滚动条之内：滚动通知从 CustomScrollView 经
              // PagedListAutoLoad 冒泡到它；滚动条轨道仍按视口全高绘制。
              child: M3ERefreshIndicator(
                onRefresh: _refresh,
                child: PagedListAutoLoad(
                  hasMore: state.hasMore,
                  failed: state.failed,
                  isLoadingMore: state.isLoadingMore,
                  loadMoreFailed: state.loadMoreFailed,
                  onLoadMore: () => unawaited(_paged.loadMore()),
                  child: CustomScrollView(
                    controller: _scrollController,
                    slivers: [
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.only(
                            top: discoverPageTopPadding,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Padding(
                                padding: EdgeInsets.symmetric(
                                  horizontal: gutter,
                                ),
                                child: AppSearchBar(
                                  controller: _searchController,
                                  focusNode: _searchFocusNode,
                                  hintText: l10n.discoverPlaylistSearchHint,
                                  // 搜索栏铺满内容栏，不再居中在默认 720 里。
                                  constraints: discoverSearchBarConstraints(
                                    context,
                                  ),
                                  // 空输入时右侧是「打开歌单」，输入后同一位置
                                  // 换成清除键（AppSearchBar 保证互斥）。
                                  trailingWhenEmpty: M3EIconButton(
                                    key: const Key('discoverOpenPlaylist'),
                                    variant: M3EIconButtonVariant.standard,
                                    semanticLabel: l10n.discoverOpenPlaylist,
                                    icon: const Icon(Icons.link_rounded),
                                    onPressed: _openLinkDialog,
                                  ),
                                  onChanged: (value) {
                                    // 输入防抖：停止输入 300ms 后提交；
                                    // 清空（清除键或手动删空）立即回到全部。
                                    _searchDebounce?.cancel();
                                    if (value.trim().isEmpty) {
                                      _clearSearch();
                                      return;
                                    }
                                    _searchDebounce = Timer(
                                      _searchDebounceDelay,
                                      () {
                                        if (!mounted) return;
                                        _submitSearch(value);
                                      },
                                    );
                                  },
                                  onSubmitted: _submitSearch,
                                ),
                              ),
                              const SizedBox(height: discoverSectionGap),
                              _buildTagRow(
                                l10n,
                                gutter,
                                pending:
                                    _tagsLoading ||
                                    _loadedSourceKey != provider.channelKey,
                              ),
                              const SizedBox(height: discoverSectionGap),
                            ],
                          ),
                        ),
                      ),
                      ..._buildPlaylistSlivers(
                        l10n,
                        theme,
                        state,
                        gutter: gutter,
                        contentWidth: contentWidth,
                        channelKey: provider.channelKey,
                      ),
                      const SliverToBoxAdapter(
                        child: SizedBox(height: discoverPageBottomPadding),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  /// 标签行：一个当前筛选 chip + 热门标签。
  ///
  /// 空筛选时 chip 显示「标签」；选中后换成标签名并带 X，点 X 一键清空、
  /// 点 chip 本体打开分类弹层换标签。热门里跳过已选中的标签，避免同屏出现
  /// 两个选中态。没有任何可选标签时整行隐藏：搜索栏已承载「打开歌单」，
  /// 留一个只能弹出「全部」的入口没有意义；[pending] 为真时先用同高骨架
  /// 占位，等标签返回再换真实 chip 行。
  Widget _buildTagRow(
    AppLocalizations l10n,
    double gutter, {
    required bool pending,
  }) {
    final hasCategories = _tagCategories.any((c) => c.tags.isNotEmpty);
    if (_selectedTag.isEmpty && _hotTags.isEmpty && !hasCategories) {
      return pending
          ? _buildTagSkeleton(l10n, gutter)
          : const SizedBox.shrink();
    }
    final selectedName = _selectedTagName;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: gutter),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: M3EChipGroup(
          groupLabel: l10n.discoverHotTags,
          child: Row(
            children: [
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: M3EChip(
                  key: const Key('discoverTagFilter'),
                  type: M3EChipType.filter,
                  label: selectedName ?? l10n.discoverTags,
                  leading: selectedName == null
                      ? const Icon(Icons.category_rounded, size: 18)
                      : null,
                  selected: _selectedTag.isNotEmpty,
                  onPressed: _showAllTags,
                  onDeleted: _selectedTag.isEmpty ? null : () => _selectTag(''),
                ),
              ),
              for (final tag in _hotTags)
                if (tag.id != _selectedTag)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: M3EChip(
                      type: M3EChipType.filter,
                      label: tag.name,
                      selected: false,
                      onPressed: () => _selectTag(tag.id),
                    ),
                  ),
            ],
          ),
        ),
      ),
    );
  }

  /// 标签加载中的占位行：与真实 chip 行同高、同间距、同 gutter。
  ///
  /// 标签数据到达前整行高度为 0，插入 32dp 的 chip 行会把歌单区向下推一截；
  /// 骨架用主题里的 chip 高度 / 圆角占住同一位置，首屏与切渠道时版式不动。
  Widget _buildTagSkeleton(AppLocalizations l10n, double gutter) {
    final chipTheme = M3ETheme.of(context).chipTheme;
    // 宽度只是「长短不一的 chip」示意：真实标签在数据到达前不可知。
    const widths = <double>[72, 56, 72, 48, 64];
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: gutter),
      child: Semantics(
        container: true,
        label: l10n.loading,
        child: ExcludeSemantics(
          child: SkeletonPulse(
            child: SingleChildScrollView(
              key: const Key('discoverTagSkeleton'),
              scrollDirection: Axis.horizontal,
              // 占位不需要滚动：窄屏裁掉尾部即可，不能换成换行（会改变行高）。
              physics: const NeverScrollableScrollPhysics(),
              child: Row(
                children: [
                  for (var i = 0; i < widths.length; i++) ...[
                    if (i > 0) const SizedBox(width: 8),
                    SkeletonBlock(
                      width: widths[i],
                      height: chipTheme.height,
                      radius: chipTheme.cornerRadius,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 当前筛选的展示名：热门或分类里查 id → name，标签未加载时回退 id。
  String? get _selectedTagName {
    if (_selectedTag.isEmpty) return null;
    for (final tag in _hotTags) {
      if (tag.id == _selectedTag) return tag.name;
    }
    for (final category in _tagCategories) {
      for (final tag in category.tags) {
        if (tag.id == _selectedTag) return tag.name;
      }
    }
    return _selectedTag;
  }

  /// 歌单网格的列数 / 间距 / 卡片高度。
  ///
  /// 首屏骨架与真实网格必须共用同一份计算：分两处写时，数据到达的瞬间列宽、
  /// 行高会跳一下。断点数字仍只在 `discover_layout.dart` 维护，这里只做
  /// 「内容宽 → 每列宽 / SliverGrid 参数」的换算。
  ({SliverGridDelegateWithFixedCrossAxisCount delegate, double tileWidth})
  _playlistGridMetrics(double contentWidth) {
    final columns = discoverPlaylistColumns(contentWidth);
    final tileWidth =
        (contentWidth - discoverGridGap * (columns - 1)) / columns;
    return (
      delegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: columns,
        crossAxisSpacing: discoverGridGap,
        mainAxisSpacing: discoverGridGap,
        mainAxisExtent: discoverPlaylistTileExtentOf(context, tileWidth),
      ),
      tileWidth: tileWidth,
    );
  }

  /// 首屏骨架：与真实版式一一对应（宽屏网格 / 窄屏竖列表），列数、间距与卡片
  /// 高度都取同一份计算，加载完成后卡片位置不跳变。
  ///
  /// 窄屏必须走列表骨架：真实版式在 `contentWidth < 600` 时是 56 封面竖列表，
  /// 用网格骨架会在数据到达的瞬间从「两列网格」跳成「单列列表」。
  List<Widget> _buildPlaylistSkeletonSlivers(
    AppLocalizations l10n,
    double contentWidth, {
    required double gutter,
  }) {
    final Widget skeleton;
    if (discoverUsesPlaylistGrid(contentWidth)) {
      final metrics = _playlistGridMetrics(contentWidth);
      final columns = metrics.delegate.crossAxisCount;
      skeleton = SliverPadding(
        padding: EdgeInsets.symmetric(horizontal: gutter),
        // 3 行（最多 8 项）足够铺满常见视口。
        sliver: SliverGrid.builder(
          key: const Key('discoverPlaylistSkeleton'),
          gridDelegate: metrics.delegate,
          itemCount: math.min(columns * 3, 8),
          itemBuilder: (context, index) =>
              SkeletonGridTile(coverSize: metrics.tileWidth - 16),
        ),
      );
    } else {
      skeleton = SliverPadding(
        padding: EdgeInsets.symmetric(horizontal: gutter),
        sliver: SliverFixedExtentList.builder(
          key: const Key('discoverPlaylistSkeletonList'),
          // 与真实列表同一条表达式：卡片高 + 8dp 卡片间距。
          itemExtent: _playlistCardHeight(context) + 8,
          itemCount: 8,
          itemBuilder: (context, index) => Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Center(child: SkeletonRow(gap: 0, coverSize: 56)),
          ),
        ),
      );
    }
    return [
      SliverSemantics(
        container: true,
        label: l10n.loading,
        // 骨架块没有文字内容：读屏只播报「正在加载」，不逐块读占位盒。
        excludeSemantics: true,
        sliver: SliverSkeletonPulse(sliver: skeleton),
      ),
    ];
  }

  List<Widget> _buildPlaylistSlivers(
    AppLocalizations l10n,
    ThemeData theme,
    PagedListState<DiscoverPlaylist> state, {
    required double gutter,
    required double contentWidth,
    required String channelKey,
  }) {
    final items = state.items;
    // page == 0 且未失败 = 本代际还没成功加载过（首帧 / 刚 reset）：
    // 此时也按加载中出骨架，避免首帧先闪「暂无内容」再切骨架。
    final awaitingFirstPage = state.page == 0 && !state.failed;
    if (items.isEmpty && (state.isLoading || awaitingFirstPage)) {
      return _buildPlaylistSkeletonSlivers(l10n, contentWidth, gutter: gutter);
    }
    if (state.failed) {
      return [
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: gutter, vertical: 16),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    l10n.discoverLoadFailed,
                    style: context.typeScale.bodyMedium.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                M3EIconButton(
                  key: const Key('discoverPlaylistsRetry'),
                  variant: M3EIconButtonVariant.standard,
                  icon: const Icon(Icons.refresh_rounded),
                  semanticLabel: l10n.discoverRetry,
                  onPressed: _reload,
                ),
              ],
            ),
          ),
        ),
      ];
    }
    if (items.isEmpty) {
      // 滚动内容里的空态版式：与搜索栏同 gutter；主行动给能立刻脱困的
      // 动作（清搜索 / 回「全部」标签），无筛选时没有可执行动作。
      final searching = _query.isNotEmpty;
      return [
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: gutter, vertical: 16),
            child: EmptyState(
              icon: searching
                  ? Icons.search_off_rounded
                  : Icons.queue_music_rounded,
              message: searching
                  ? l10n.discoverSearchEmpty
                  : l10n.discoverNoContent,
              action: searching || _selectedTag.isNotEmpty
                  ? M3EButton.text(
                      onPressed: searching
                          ? _clearSearch
                          : () => _selectTag(''),
                      child: Text(
                        searching ? l10n.clearSearch : l10n.discoverAll,
                      ),
                    )
                  : null,
            ),
          ),
        ),
      ];
    }
    final grid = discoverUsesPlaylistGrid(contentWidth);
    final footer = state.isLoadingMore || state.loadMoreFailed
        ? SliverToBoxAdapter(
            child: PagedListFooter(
              isLoadingMore: state.isLoadingMore,
              loadMoreFailed: state.loadMoreFailed,
              onRetry: () => unawaited(_paged.loadMore()),
              padding: EdgeInsets.fromLTRB(gutter, 16, gutter, 8),
            ),
          )
        : null;
    if (grid) {
      final metrics = _playlistGridMetrics(contentWidth);
      return [
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: gutter),
          sliver: SliverGrid.builder(
            key: const Key('discoverPlaylistGrid'),
            gridDelegate: metrics.delegate,
            itemCount: items.length,
            itemBuilder: (context, index) => _playlistGridCard(
              theme,
              l10n,
              items[index],
              metrics.tileWidth,
              channelKey,
            ),
          ),
        ),
        ?footer,
      ];
    }
    return [
      SliverPadding(
        padding: EdgeInsets.symmetric(horizontal: gutter),
        sliver: SliverFixedExtentList.builder(
          key: const Key('discoverPlaylistList'),
          // 卡片高度随系统文字缩放；+8 为卡片间距，与 SizedBox 同源。
          itemExtent: _playlistCardHeight(context) + 8,
          itemCount: items.length,
          itemBuilder: (context, index) =>
              _playlistCard(theme, l10n, items[index], channelKey),
        ),
      ),
      ?footer,
    ];
  }

  String _playlistSubtitle(AppLocalizations l10n, DiscoverPlaylist playlist) {
    return [
      if (playlist.author.isNotEmpty) playlist.author,
      if (playlist.trackCount > 0) l10n.playlistTrackCount(playlist.trackCount),
    ].join(' · ');
  }

  Widget _playlistCard(
    ThemeData theme,
    AppLocalizations l10n,
    DiscoverPlaylist playlist,
    String channelKey,
  ) {
    final subtitle = _playlistSubtitle(l10n, playlist);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: SizedBox(
        height: _playlistCardHeight(context),
        child: M3ECard(
          variant: M3ECardVariant.filled,
          onPressed: () => _openPlaylist(playlist),
          padding: const EdgeInsets.all(8),
          child: Row(
            children: [
              CoverHero(
                tag: _playlistCoverTag(channelKey, playlist.id),
                child: LibraryCoverThumb(url: playlist.coverUrl, size: 56),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      playlist.name,
                      style: context.typeScale.titleSmall,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (subtitle.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        style: context.typeScale.bodySmall.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ],
                ),
              ),
              Icon(
                Icons.chevron_right_rounded,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 宽屏封面网格：方形封面（卡片宽 − 16）+ 2 行标题 + 1 行副标题。
  Widget _playlistGridCard(
    ThemeData theme,
    AppLocalizations l10n,
    DiscoverPlaylist playlist,
    double tileWidth,
    String channelKey,
  ) {
    final type = context.typeScale;
    final cover = tileWidth - 16;
    final titleLine = scaledLineHeightOf(context, type.titleSmall);
    final subtitleLine = scaledLineHeightOf(context, type.bodySmall);
    final subtitle = _playlistSubtitle(l10n, playlist);
    return M3ECard(
      variant: M3ECardVariant.filled,
      onPressed: () => _openPlaylist(playlist),
      padding: const EdgeInsets.all(8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox.square(
            dimension: cover,
            child: CoverHero(
              tag: _playlistCoverTag(channelKey, playlist.id),
              child: LibraryCoverThumb(url: playlist.coverUrl, size: cover),
            ),
          ),
          const SizedBox(height: 8),
          // 固定 2 行标题区 + 1 行副标题区：同行卡片文字基线一致，
          // 1 行标题不会把副标题顶到不同高度。
          SizedBox(
            height: titleLine * 2,
            child: Text(
              playlist.name,
              style: type.titleSmall,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(height: 2),
          SizedBox(
            height: subtitleLine,
            child: Text(
              subtitle,
              style: type.bodySmall.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

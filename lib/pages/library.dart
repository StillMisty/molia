import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../domain/models/source.dart' show SourceDescriptor;
import '../l10n/app_localizations.dart';
import '../providers/app_providers.dart';
import '../providers/discover_provider.dart';
import '../services/back_claims.dart';
import '../widgets/predictive_back.dart';
import '../widgets/responsive.dart';
import '../widgets/scroll_to_top.dart';
import '../widgets/discover_layout.dart';
import '../widgets/discover_leaderboards_tab.dart';
import '../widgets/discover_playlists_tab.dart';
import '../widgets/empty_state.dart';
import '../widgets/library_channel_selector.dart';
import '../widgets/library_search_tab.dart';
import '../widgets/shell_page_visibility.dart';
import '../widgets/shell_handoff_tabs_view.dart';
import '../widgets/settings/settings_sheet.dart';
import '../widgets/shell_reselect.dart';

/// 当前渠道是否具备任一搜索能力（单曲 / 歌手 / 按歌词搜歌）。
///
/// 能力位 → 搜索类型的映射在 `SourceCapabilities.searchKinds` 唯一实现；
/// 这里只消费聚合事实。
bool sourceSupportsAnySearch(SourceDescriptor source) =>
    source.capabilities.supportsAnySearch;

/// 此刻系统返回是否由资料库页接管（壳层 `BackClaims` 与页面 `PopScope` 同源）。
///
/// 只有页面可见、搜索激活且当前实际渲染的是搜索 tab 时才接管返回：否则
/// 清掉看不见的搜索只会让返回看起来没有反应。隐藏页不接管（常驻挂载的登记
/// 不能截胡别的页面）。
bool libraryBackClaim({
  required BuildContext context,
  required bool searching,
  required bool searchTabRendered,
}) {
  if (!searching || !searchTabRendered) return false;
  return context
          .getInheritedWidgetOfExactType<ShellPageVisibility>()
          ?.visible !=
      false;
}

/// 发现页 tab 标识（可见性随当前渠道能力变化，不用下标表示）。
enum _LibraryTab { search, leaderboards, playlists }

/// 资料库页：
/// - 「搜索 / 热榜 / 歌单」三个 tab；全局只有一个当前渠道；
/// - 顶部渠道选择在所有 tab（含搜索）左侧常显，同时决定热榜 / 歌单与搜索；
/// - 当前渠道不支持搜索时隐藏搜索 tab；热榜 / 歌单按渠道能力隐藏；
/// - 个人内容（播放历史 / 我的列表 / 导入收藏）在收藏页。
class Library extends ConsumerStatefulWidget {
  const Library({super.key, this.reselect, this.showSearchRequest});

  /// 壳层「重复点击底栏 / 导航轨资料库目的地」的请求通道：
  /// 当前渠道可搜索时切到搜索 tab 并聚焦搜索框（键盘即用），
  /// 没有搜索 tab 时当前渲染 tab 的列表回到顶部。
  final ShellReselectSignal? reselect;

  /// 壳层「顶栏全局搜索要看全部结果」的请求通道：切到搜索 tab 并回到顶部。
  ///
  /// 为什么需要：搜索结果与「热榜 / 歌单」是同一页的三个 tab，顶栏只切目的地
  /// 时页面会停在用户上次停留的 tab（可能看不到刚搜的结果）。
  final ShellReselectSignal? showSearchRequest;

  @override
  ConsumerState<Library> createState() => _LibraryState();
}

class _LibraryState extends ConsumerState<Library> {
  /// 用户选中的 tab（默认搜索）；隐藏是临时的，不覆盖该意图。
  _LibraryTab _tab = _LibraryTab.search;

  /// 当前渲染的 tab（选中项被隐藏时是第一个可见 tab）：重复点击回顶按它取列表。
  /// build 期写入，不触发重建。
  _LibraryTab _renderedTab = _LibraryTab.search;

  /// 当前实际渲染的是否搜索 tab（无渠道 / 无可见 tab 空态为 false）。
  /// build 期写入，供 BackClaims 与 PopScope 判定同源。
  bool _searchTabRendered = false;

  /// 当前渠道是否具备任一搜索能力（build 期写入）：重复点击「资料库」时
  /// 决定「聚焦搜索」还是「列表回顶」。
  bool _currentSupportsSearch = false;

  /// 搜索输入框焦点节点。由页面持有，重复点击「资料库」时跨 tab 请求焦点
  /// （搜索 tab 保持存活，切回来仍能立即打字）。
  final FocusNode _searchFocusNode = FocusNode(
    debugLabel: 'librarySearchField',
  );

  /// 各 tab 列表的滚动控制器。由页面持有（重复点击资料库要按当前 tab 回顶），
  /// 下传给 tab 子组件；子组件在未注入时仍可自建（独立挂载 / 测试）。
  final ScrollController _searchResultsController = ScrollController();
  final ScrollController _leaderboardsController = ScrollController();
  final ScrollController _playlistsController = ScrollController();

  /// 预测返回跟手退出搜索的预览进度（0 = 搜索态，1 = 完整浏览态）。
  /// 只驱动展示，不修改搜索词 / 会话；提交才走 [_exitSearch]。
  final ValueNotifier<double> _backPreview = ValueNotifier<double>(0);

  bool _isTopRoute() => ModalRoute.of(context)?.isCurrent ?? true;

  /// 返回占用判定：壳层 PopScope 收到系统返回时据此让位（搜索态由本页
  /// 自己的 PopScope 处理）。
  bool _backClaim() => libraryBackClaim(
    context: context,
    searching: ref.read(searchProvider).isSearchActive,
    searchTabRendered: _searchTabRendered,
  );

  @override
  void initState() {
    super.initState();
    BackClaims.add(_backClaim);
    widget.reselect?.changes.addListener(_handleReselect);
    widget.showSearchRequest?.changes.addListener(_handleShowSearchRequest);
  }

  @override
  void didUpdateWidget(covariant Library oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.reselect != widget.reselect) {
      oldWidget.reselect?.changes.removeListener(_handleReselect);
      widget.reselect?.changes.addListener(_handleReselect);
    }
    if (oldWidget.showSearchRequest != widget.showSearchRequest) {
      oldWidget.showSearchRequest?.changes.removeListener(
        _handleShowSearchRequest,
      );
      widget.showSearchRequest?.changes.addListener(_handleShowSearchRequest);
    }
  }

  /// 顶栏搜索「查看全部结果」：切到搜索 tab（用户意图明确），并回到列表顶部。
  void _handleShowSearchRequest() {
    if (_tab != _LibraryTab.search) {
      setState(() => _tab = _LibraryTab.search);
    }
    animateScrollToTop(_searchResultsController);
  }

  @override
  void dispose() {
    BackClaims.remove(_backClaim);
    widget.reselect?.changes.removeListener(_handleReselect);
    widget.showSearchRequest?.changes.removeListener(_handleShowSearchRequest);
    _searchResultsController.dispose();
    _leaderboardsController.dispose();
    _playlistsController.dispose();
    _searchFocusNode.dispose();
    _backPreview.dispose();
    super.dispose();
  }

  /// 退出搜索：失焦并清空关键词（返回键先退搜索，不离开资料页）。
  void _exitSearch() {
    _searchFocusNode.unfocus();
    ref.read(searchControllerProvider).clearSearch();
  }

  /// 选中的 tab 切换：切走搜索 tab（或点其它 tab）时释放搜索框焦点，
  /// 避免 M3ETabsView 常驻页把键盘留在隐藏 tab 上。
  void _selectTab(_LibraryTab tab) {
    _searchFocusNode.unfocus();
    setState(() => _tab = tab);
  }

  /// 系统返回作用域：只有「页面可见 + 搜索激活 + 搜索 tab 正在渲染」时
  /// 拦截并先退出搜索。
  Widget _withBackScope({required bool searchActive, required Widget child}) {
    final claimed = libraryBackClaim(
      context: context,
      searching: searchActive,
      searchTabRendered: _searchTabRendered,
    );
    return PredictiveBackRegion(
      canHandle: () =>
          libraryBackClaim(
            context: context,
            searching: ref.read(searchProvider).isSearchActive,
            searchTabRendered: _searchTabRendered,
          ) &&
          _isTopRoute(),
      progress: _backPreview,
      onCommit: () {
        if (!_backClaim()) return;
        _exitSearch();
      },
      child: PopScope(
        canPop: !claimed,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) return;
          if (!_backClaim()) return;
          _exitSearch();
        },
        child: child,
      ),
    );
  }

  /// 壳层重复点击「资料库」目的地：
  /// - 当前渠道可搜索 → 切到搜索 tab 并聚焦搜索框（用户带着键盘来）；
  /// - 没有搜索 tab → 当前渲染 tab 的列表回到顶部（原有语义）。
  void _handleReselect() {
    if (_currentSupportsSearch) {
      _focusSearch();
      return;
    }
    animateScrollToTop(switch (_renderedTab) {
      _LibraryTab.search => _searchResultsController,
      _LibraryTab.leaderboards => _leaderboardsController,
      _LibraryTab.playlists => _playlistsController,
    });
  }

  /// 切到搜索 tab 并把焦点交给搜索框。
  ///
  /// 搜索 tab 在 PageView 里保持存活，但切 tab 的翻页动画 / 首次挂载会让
  /// 同一帧的 requestFocus 落空：逐帧重试到焦点真正落定（同 Ctrl+F 重新
  /// 聚焦的做法）。
  void _focusSearch() {
    if (_tab != _LibraryTab.search) {
      setState(() => _tab = _LibraryTab.search);
    }
    var attempts = 0;
    void requestFocus() {
      if (!mounted) return;
      _searchFocusNode.requestFocus();
      if (_searchFocusNode.hasFocus || ++attempts >= 8) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        requestFocus();
        WidgetsBinding.instance.scheduleFrame();
      });
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      requestFocus();
      WidgetsBinding.instance.scheduleFrame();
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    // 可见性门控：资料页在壳层常驻，隐藏时放弃订阅（见 ShellPageVisibility）。
    final visible = ShellPageVisibility.maybeVisibleOf(context) ?? true;
    final sources = visible
        ? ref.watch(sourcesProvider)
        : ref.read(sourcesProvider);
    final discover = visible
        ? ref.watch(discoverProvider)
        : ref.read(discoverProvider);
    final searchActive = visible
        ? ref.watch(searchProvider.select((state) => state.isSearchActive))
        : ref.read(searchProvider).isSearchActive;

    // 仅启用项可被选中/展示；停用项保留在「音源管理」页以便再次启用。
    final enabledChannels = [
      for (final entry in sources.channels)
        if (entry.enabled) entry,
    ];

    SourceDescriptor? current;
    for (final entry in enabledChannels) {
      if (entry.key == discover.channelKey) {
        current = entry;
        break;
      }
    }

    // 渠道失效（被停用 / 脚本删除）时校正；音源尚未初始化 / 脚本仍在激活时，
    // 保存的脚本渠道暂时不在 enabledChannels 里：此时不能回退，否则会覆盖
    // 用户偏好。规则由 ChannelSelection 统一实现，这里只保留旧触发时机。
    final needsFallback =
        current == null &&
        enabledChannels.isNotEmpty &&
        sources.initialized &&
        !sources.isActivating;
    if (needsFallback) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ref.read(channelSelectionControllerProvider).ensureValid();
      });
    }

    // 全部渠道停用：没有任何可展示的渠道，保留设置引导。
    if (enabledChannels.isEmpty) {
      _currentSupportsSearch = false;
      _searchTabRendered = false;
      return _withBackScope(
        searchActive: searchActive,
        child: ResponsivePageContainer(
          pageType: ResponsivePageType.browse,
          maxWidth: double.infinity,
          alignment: Alignment.topCenter,
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: EmptyState(
                icon: Icons.source_rounded,
                message: l10n.libraryNoChannels,
                action: M3EButton.text(
                  onPressed: () => showSettingsSheet(context),
                  child: Text(l10n.settingsTitle),
                ),
              ),
            ),
          ),
        ),
      );
    }

    // 当前渠道对应的发现能力（渠道不匹配时按降级处理，避免闪现旧渠道数据）。
    final discoverActive =
        current != null &&
        current.discoverable &&
        discover.channelKey == current.key;
    final currentSupportsSearch =
        current != null && sourceSupportsAnySearch(current);
    // 布局期写入（不触发重建）：重复点击「资料库」据此决定聚焦搜索还是回顶。
    _currentSupportsSearch = currentSupportsSearch;
    final visibleTabs = <_LibraryTab>[
      // 搜索 tab 跟随当前渠道：任一搜索能力（单曲 / 歌手 / 歌词）都显示；
      // 完全无搜索能力才隐藏（Ctrl+F 仍可打开并显示 unsupported 空态）。
      if (currentSupportsSearch) _LibraryTab.search,
      if (discoverActive && discover.supportsLeaderboards)
        _LibraryTab.leaderboards,
      if (discoverActive && discover.supportsPlaylists) _LibraryTab.playlists,
    ];

    // 顶部工具行与三个 tab 共用页边距：渠道选择、tab、搜索栏和内容栏
    // 都从同一条 gutter 起排。
    final gutter = discoverGutterOf(context);
    final multiChannel = enabledChannels.length >= 2;
    final showTabBar = visibleTabs.length >= 2;
    final selectedIndex = _indexOf(visibleTabs);

    if (visibleTabs.isEmpty) {
      // 当前渠道既不能搜索也没有发现内容：顶部渠道选择仍保留（可切到其它
      // 渠道），正文只提示当前渠道没有内容，不误报「所有渠道都已停用」。
      _searchTabRendered = false;
      return _withBackScope(
        searchActive: searchActive,
        child: ResponsivePageContainer(
          pageType: ResponsivePageType.browse,
          maxWidth: double.infinity,
          alignment: Alignment.topCenter,
          child: Column(
            children: [
              _topBar(
                l10n: l10n,
                channels: sources.channels,
                selectedKey: discover.channelKey,
                visibleTabs: const [],
                selectedIndex: 0,
                multiChannel: multiChannel,
                showTabBar: false,
                gutter: gutter,
                onSelected: _selectChannel,
              ),
              Expanded(
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: EmptyState(
                      icon: Icons.explore_off_rounded,
                      message: l10n.discoverChannelUnavailable,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    final renderedTab = visibleTabs[selectedIndex];
    // 布局期写入（不触发重建）：重复点击回顶要滚「真正在渲染」的那个列表。
    _renderedTab = renderedTab;
    _searchTabRendered = renderedTab == _LibraryTab.search;

    return _withBackScope(
      searchActive: searchActive,
      child: ResponsivePageContainer(
        pageType: ResponsivePageType.browse,
        // 发现页全宽：browse 版式的 1600 桌面上限不适用。
        maxWidth: double.infinity,
        alignment: Alignment.topCenter,
        child: Column(
          children: [
            _topBar(
              l10n: l10n,
              channels: sources.channels,
              selectedKey: discover.channelKey,
              visibleTabs: visibleTabs,
              selectedIndex: selectedIndex,
              multiChannel: multiChannel,
              showTabBar: showTabBar,
              gutter: gutter,
              onSelected: _selectChannel,
            ),
            Expanded(
              child: showTabBar
                  ? ShellHandoffTabsView(
                      selectedIndex: selectedIndex,
                      onTabSelected: (index) => _selectTab(visibleTabs[index]),
                      children: [
                        for (final tab in visibleTabs)
                          KeyedSubtree(
                            key: ValueKey(tab),
                            child: _tabContent(tab),
                          ),
                      ],
                    )
                  : _tabContent(visibleTabs.first),
            ),
          ],
        ),
      ),
    );
  }

  /// 顶部工具行：渠道选择在所有 tab（含搜索）左侧常显，tab 在右。
  ///
  /// 渠道只有 1 个时触发框不渲染（[LibraryChannelSelector] 自己返回空盒），
  /// 单行布局保持不变。渠道触发框按当前名字自适应，上限扣掉可见 tab 的
  /// 最小槽位，避免长渠道名把 tab 挤成不可点的宽度。
  Widget _topBar({
    required AppLocalizations l10n,
    required List<SourceDescriptor> channels,
    required String selectedKey,
    required List<_LibraryTab> visibleTabs,
    required int selectedIndex,
    required bool multiChannel,
    required bool showTabBar,
    required double gutter,
    required ValueChanged<String> onSelected,
  }) {
    final hasTopBar = multiChannel || showTabBar;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        gutter,
        hasTopBar ? 8 : 0,
        gutter,
        hasTopBar ? 4 : 0,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final selectorWidth = multiChannel
              ? libraryChannelSelectorNaturalWidth(
                  context,
                  channels: channels,
                  selectedKey: selectedKey,
                )
              : 0.0;
          final showLabels =
              showTabBar &&
              discoverTabsShowLabels(
                availableWidth: constraints.maxWidth,
                tabCount: visibleTabs.length,
                hasSelector: multiChannel,
                selectorWidth: selectorWidth,
              );
          final reserved = showTabBar
              ? visibleTabs.length *
                        (showLabels
                            ? discoverTabLabelSlotMinWidth
                            : discoverTabSlotMinWidth) +
                    (multiChannel ? discoverTabGap : 0)
              : 0;
          final pickerMaxWidth = math.max(
            0.0,
            constraints.maxWidth - reserved.toDouble(),
          );
          return Row(
            children: [
              LibraryChannelSelector(
                channels: channels,
                selectedKey: selectedKey,
                onSelected: onSelected,
                maxWidth: pickerMaxWidth,
              ),
              if (showTabBar) ...[
                if (multiChannel) const SizedBox(width: discoverTabGap),
                Expanded(
                  child: M3ETabs(
                    // 次 tab：图标在文案左侧同一行、行高 48；渠道选择与
                    // 内容页共用这一行分组切换（不是顶层导航）。
                    variant: M3ETabsVariant.secondary,
                    // 触摸端 / 桌面都等分铺满渠道选择之后的剩余宽度，tab 栏
                    // 右缘与内容右缘对齐。
                    alignment: M3ETabsAlignment.fill,
                    tabs: [
                      for (final tab in visibleTabs)
                        _tabSpec(l10n, tab, showLabels: showLabels),
                    ],
                    selectedIndex: selectedIndex,
                    onTabSelected: (index) => _selectTab(visibleTabs[index]),
                  ),
                ),
              ] else if (multiChannel)
                const Spacer(),
            ],
          );
        },
      ),
    );
  }

  /// 选中 tab 在可见列表中的下标。
  ///
  /// 用户选中的 tab 被隐藏时先渲染第一个可见 tab，但**不覆盖用户意图**：
  /// 隐藏多是临时的（脚本尚未加载完 / 切到无搜索能力的渠道），条件恢复后
  /// 仍回到选中的 tab（默认「搜索」）。
  int _indexOf(List<_LibraryTab> visibleTabs) {
    final index = visibleTabs.indexOf(_tab);
    return index >= 0 ? index : 0;
  }

  void _selectChannel(String key) {
    if (key.isEmpty) return;
    // 选择直接交给 ChannelSelection：脚本渠道可能在页面 build 之后才加入
    // 列表，用 build 快照查找会静默忽略选择。渠道只有一份状态，发现内容与
    // 搜索都随 ChannelSelection 更新。
    ref.read(channelSelectionControllerProvider).select(key);
  }

  Widget _tabContent(_LibraryTab tab) => switch (tab) {
    _LibraryTab.search => LibrarySearchTab(
      controller: _searchResultsController,
      focusNode: _searchFocusNode,
      backPreview: _backPreview,
    ),
    _LibraryTab.leaderboards => DiscoverLeaderboardsTab(
      controller: _leaderboardsController,
    ),
    _LibraryTab.playlists => DiscoverPlaylistsTab(
      controller: _playlistsController,
    ),
  };

  M3ETab _tabSpec(
    AppLocalizations l10n,
    _LibraryTab tab, {
    required bool showLabels,
  }) => switch (tab) {
    _LibraryTab.search => _buildTab(
      icon: Icons.search_rounded,
      label: l10n.libraryTabSearch,
      showLabel: showLabels,
    ),
    _LibraryTab.leaderboards => _buildTab(
      icon: Icons.leaderboard_rounded,
      label: l10n.libraryTabLeaderboards,
      showLabel: showLabels,
    ),
    _LibraryTab.playlists => _buildTab(
      icon: Icons.queue_music_rounded,
      label: l10n.libraryTabPlaylists,
      showLabel: showLabels,
    ),
  };

  /// 单个 tab：可用宽足够时图标 + 文案，窄可用宽只留图标（文案走无障碍名）。
  ///
  /// 是否显示文案按顶部工具行可用宽判定（见 [discoverTabsShowLabels]），
  /// 不再按桌面 / 触摸平台一刀切：平板 / 横屏 / 桌面都能拿到可读文案，
  /// 极窄窗口（222dp 等）自动退为仅图标紧凑形态。
  M3ETab _buildTab({
    required IconData icon,
    required String label,
    required bool showLabel,
  }) {
    return M3ETab(
      icon: Icon(icon),
      label: showLabel ? label : null,
      semanticLabel: label,
    );
  }
}

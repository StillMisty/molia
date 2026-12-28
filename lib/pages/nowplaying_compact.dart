part of 'nowplaying.dart';

/// 单栏播放页的两种正文版式：
/// - 常规单栏（播放器 + 内容同屏，圆点浮在内容顶部过渡带）；
/// - 小窗聚焦态（默认只显示播放器 / 点圆点后内容占满正文，底部固定圆点条）。
///
/// 小窗聚焦态由正文可用宽高与字号计算（见 `usesPlayerOnlyNowPlayingLayout`），
/// 不再依赖固定窗口高度阈值。单独成 part：版式只消费页面状态与现有展开控制器，
/// 主文件才守得住 800 行棘轮；拖拽、返回与壳层协议仍留在 `nowplaying_gestures.dart`。

extension _NowPlayingCompactLayout on _NowPlayingState {
  /// 单栏播放页入口：按正文实际约束决定走常规单栏还是小窗聚焦态。
  ///
  /// 常规单栏：播放器高度按 [nowPlayingSinglePaneBudget] 给内容保底，剩余
  /// 高度由播放器按封面收缩，圆点浮在内容顶部过渡带。
  /// 小窗聚焦态：只挂播放器，内容页不构建；点圆点后才展开内容。
  Widget _buildSinglePane(BuildContext context, {required bool shellVisible}) {
    final layout = AdaptiveLayoutScope.of(context);
    return Scaffold(
      key: const Key('singlePaneNowPlaying'),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final bool playerOnly =
              _miniCapable &&
              usesPlayerOnlyNowPlayingLayout(
                bodyWidth: constraints.maxWidth,
                bodyHeight: constraints.maxHeight,
                textScaler: MediaQuery.textScalerOf(context),
              );
          // 布局期写入：手势 / 控制器请求 / 圆点条与内容页消费。
          _currentCompactContent = playerOnly;
          _currentPageTopPadding = (playerOnly || layout.isShortViewport)
              ? nowPlayingCompactContentTopPadding
              : _NowPlayingState._dotsBandHeight + 2;
          if (playerOnly) {
            return _buildPlayerOnlyBody(context, shellVisible: shellVisible);
          }
          return _buildSplitSinglePaneBody(
            context,
            shellVisible: shellVisible,
            constraints: constraints,
          );
        },
      ),
    );
  }

  /// 常规单栏：播放器 + 内容同屏。
  Widget _buildSplitSinglePaneBody(
    BuildContext context, {
    required bool shellVisible,
    required BoxConstraints constraints,
  }) {
    final budget = nowPlayingSinglePaneBudget(constraints.maxHeight);
    final double playerMaxHeight = budget.playerMaxHeight;
    // 供播放器区域的跟手拖拽换算行程（布局期写入，不触发重建）。
    _playerMaxHeight = playerMaxHeight;
    return Column(
      children: [
        // 播放器区域：展开态下拉收起（收起态高度为 0，上拉入口在内容区）。
        // 宽版式 / 桌面版式没有收起态，不挂拖拽回调：否则能把高度拖小且
        // 松手后壳层拒绝收起，停在半截。
        GestureDetector(
          onVerticalDragUpdate: _miniCapable ? _handlePlayerDragUpdate : null,
          onVerticalDragEnd: _miniCapable ? _handlePlayerDragEnd : null,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: playerMaxHeight),
            child: Player(
              isLargeScreen: false,
              morph: widget.morph,
              expandAnimation: _expandController,
            ),
          ),
        ),
        Expanded(
          child: Stack(
            children: [
              Positioned.fill(
                child: Listener(
                  // 队列页上滑 = 展开、滑到顶再下滑 = 收起（监听原始
                  // 指针，不与歌词/队列滚动、翻页手势竞争）。
                  onPointerDown: _onContentPointerDown,
                  onPointerMove: _onContentPointerMove,
                  onPointerUp: (_) => _resetContentSwipe(),
                  onPointerCancel: (_) => _resetContentSwipe(),
                  child: RepaintBoundary(
                    child: _buildTopFade(
                      context,
                      // 与两栏版式同一门控：只重建翻页子树。
                      child: ValueListenableBuilder<int>(
                        valueListenable: _visibleTab,
                        builder: (context, visibleTab, _) {
                          if (_pendingPageJump != null) {
                            _schedulePendingPageJump();
                          }
                          return ShellHandoffRegion(
                            child: PageView(
                              controller: _pageController,
                              physics: ShellHandoffScrollPhysics.maybeFor(
                                context,
                              ),
                              onPageChanged: _handleVisiblePageChanged,
                              children: _buildTabPages(
                                context,
                                shellVisible: shellVisible,
                                visibleTab: visibleTab,
                                wide: false,
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: _NowPlayingState._dotsBandHeight,
                child: RepaintBoundary(
                  child: _buildDotsRow(onActiveTap: _toggleExpand, wide: false),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// 小窗聚焦态正文：默认只放播放器，内容页完全不构建；底部固定圆点条。
  ///
  /// 默认展开（`!_isMini`）只挂播放器；点任意圆点记录目标页并请求收起，
  /// 收起动画期间才挂载内容页并在首帧落位。播放器内部仍由
  /// [_expandController] 驱动高度裁剪，两种状态共用同一圆点条位置。
  Widget _buildPlayerOnlyBody(
    BuildContext context, {
    required bool shellVisible,
  }) {
    return Column(
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final double availableHeight = constraints.maxHeight;
              _playerMaxHeight = availableHeight;
              final Widget player = ConstrainedBox(
                constraints: BoxConstraints(maxHeight: availableHeight),
                child: GestureDetector(
                  onVerticalDragUpdate: _miniCapable
                      ? _handlePlayerDragUpdate
                      : null,
                  onVerticalDragEnd: _miniCapable ? _handlePlayerDragEnd : null,
                  child: Player(
                    isLargeScreen: false,
                    compact: true,
                    morph: widget.morph,
                    expandAnimation: _expandController,
                  ),
                ),
              );
              Widget? content;
              return AnimatedBuilder(
                animation: _expandController,
                builder: (context, _) {
                  final double progress = _expandController.value.clamp(
                    0.0,
                    1.0,
                  );
                  final bool showContent = _isMini || progress < 0.999;
                  if (showContent) {
                    content ??= _buildPlayerOnlyContent(
                      context,
                      shellVisible: shellVisible,
                    );
                  }
                  return Column(
                    children: [
                      player,
                      Expanded(
                        child: showContent ? content! : const SizedBox.shrink(),
                      ),
                    ],
                  );
                },
              );
            },
          ),
        ),
        _buildPlayerOnlyDotsFooter(),
      ],
    );
  }

  /// 小窗聚焦态内容区：无圆点浮层 / 过渡带占位，顶部留白使用紧凑值。
  Widget _buildPlayerOnlyContent(
    BuildContext context, {
    required bool shellVisible,
  }) {
    if (_pendingPageJump != null) {
      _schedulePendingPageJump();
    }
    return Listener(
      // 内容区下拉 = 恢复播放器（监听原始指针，不与滚动、翻页手势竞争）。
      onPointerDown: _onContentPointerDown,
      onPointerMove: _onContentPointerMove,
      onPointerUp: (_) => _resetContentSwipe(),
      onPointerCancel: (_) => _resetContentSwipe(),
      child: RepaintBoundary(
        child: ValueListenableBuilder<int>(
          valueListenable: _visibleTab,
          builder: (context, visibleTab, _) {
            if (_pendingPageJump != null) {
              _schedulePendingPageJump();
            }
            return ShellHandoffRegion(
              child: PageView(
                controller: _pageController,
                physics: ShellHandoffScrollPhysics.maybeFor(context),
                onPageChanged: _handleVisiblePageChanged,
                children: _buildTabPages(
                  context,
                  shellVisible: shellVisible,
                  visibleTab: visibleTab,
                  wide: false,
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  /// 小窗聚焦态底部固定圆点条：两种状态同一位置，28–32dp。
  ///
  /// 只显示播放器时内容页未挂载，点击任意圆点都由 [_selectPlayerOnlyPage]
  /// 接管（记录目标页 + 请求收起）；内容态保留「点激活圆点恢复播放器」。
  Widget _buildPlayerOnlyDotsFooter() {
    final bool contentState = _isMini;
    return SizedBox(
      key: const Key('compactNowPlayingDotsFooter'),
      height: nowPlayingCompactDotsFooterHeight,
      child: Center(
        child: ValueListenableBuilder<int>(
          valueListenable: _visibleTab,
          builder: (context, visibleTab, _) => _buildDotsRow(
            wide: false,
            height: nowPlayingCompactDotsFooterHeight,
            selectedPage: visibleTab,
            onPageTap: contentState ? null : _selectPlayerOnlyPage,
            onActiveTap: contentState ? _toggleExpand : null,
          ),
        ),
      ),
    );
  }

  /// 只显示播放器态点圆点：记录目标页并请求收起；内容已挂载时直接切页。
  void _selectPlayerOnlyPage(int index) {
    _visibleTab.value = index;
    widget.controller?.activeTab.value = index;
    if (_pageController.hasClients) {
      if (reduceMotionOf(context)) {
        _pageController.jumpToPage(index);
        _handleVisiblePageChanged(index);
      } else {
        _pageController.animateToPage(
          index,
          duration: M3EMotion.medium2,
          curve: M3EMotion.emphasizedDecelerate,
        );
      }
      return;
    }
    _pendingPageJump = index;
    _pageJumpAttempts = 0;
    _requestExpansion(false);
  }

  /// 内容页挂载后的首帧把 PageController 落到目标页并同步可见页。
  ///
  /// 挂载前不能依赖 animateToPage；重试有上限，避免内容被裁剪时每帧空转。
  /// 待跳页在尚未挂载时保留，下一次内容页构建再续上。
  void _schedulePendingPageJump() {
    if (_pageJumpScheduled || _pendingPageJump == null) return;
    _pageJumpScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pageJumpScheduled = false;
      if (!mounted) return;
      final int? pending = _pendingPageJump;
      if (pending == null) return;
      if (_pageController.hasClients) {
        _pageController.jumpToPage(pending);
        _handleVisiblePageChanged(pending);
        _pendingPageJump = null;
        _pageJumpAttempts = 0;
        return;
      }
      if (_pageJumpAttempts < 8) {
        _pageJumpAttempts++;
        _schedulePendingPageJump();
      } else {
        _pageJumpAttempts = 0;
      }
    });
  }
}

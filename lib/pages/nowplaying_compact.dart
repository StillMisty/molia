part of 'nowplaying.dart';

/// 单栏播放页的两种正文版式：普通单栏（播放器 + 内容同屏）与紧凑矮窗口
/// （只显示播放器 / 内容二选一，底部固定圆点条）。
///
/// 单独成 part：版式只消费页面状态与现有展开控制器，主文件才守得住 800 行
/// 棘轮；拖拽、返回与壳层协议仍留在 `nowplaying_gestures.dart`。

extension _NowPlayingCompactLayout on _NowPlayingState {
  /// 普通单栏：播放器高度按 [nowPlayingSinglePaneBudget] 给内容保底，剩余
  /// 高度由播放器按封面收缩，圆点浮在内容顶部过渡带。
  Widget _buildSinglePane(BuildContext context, {required bool shellVisible}) {
    return Scaffold(
      key: const Key('singlePaneNowPlaying'),
      body: LayoutBuilder(
        builder: (context, constraints) {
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
                onVerticalDragUpdate: _miniCapable
                    ? _handlePlayerDragUpdate
                    : null,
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
                              builder: (context, visibleTab, _) => PageView(
                                controller: _pageController,
                                onPageChanged: _handleVisiblePageChanged,
                                children: _buildTabPages(
                                  context,
                                  shellVisible: shellVisible,
                                  visibleTab: visibleTab,
                                  wide: false,
                                ),
                              ),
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
                        child: _buildDotsRow(
                          onActiveTap: _toggleExpand,
                          wide: false,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  /// 紧凑矮窗口单栏：正文只放播放器或内容页之一，底部固定圆点条。
  ///
  /// 默认展开（`!_isMini`）只挂播放器，不构建 PageView / 歌词内容；点任意
  /// 圆点记录目标页并请求收起，收起动画期间才挂载内容页并在首帧落位。
  /// 播放器内部仍由 [_expandController] 驱动高度裁剪，两种状态共用同一圆点
  /// 条位置，不新建动画系统。
  Widget _buildCompactShortLayout(
    BuildContext context, {
    required bool shellVisible,
  }) {
    return Scaffold(
      key: const Key('singlePaneNowPlaying'),
      body: Column(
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
                    onVerticalDragEnd: _miniCapable
                        ? _handlePlayerDragEnd
                        : null,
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
                      content ??= _buildCompactContent(
                        context,
                        shellVisible: shellVisible,
                      );
                    }
                    return Column(
                      children: [
                        player,
                        Expanded(
                          child: showContent
                              ? content!
                              : const SizedBox.shrink(),
                        ),
                      ],
                    );
                  },
                );
              },
            ),
          ),
          _buildCompactDotsFooter(),
        ],
      ),
    );
  }

  /// 紧凑矮窗口内容区：无圆点浮层 / 过渡带占位，顶部留白使用紧凑值。
  Widget _buildCompactContent(
    BuildContext context, {
    required bool shellVisible,
  }) {
    if (_compactPendingPage != null) {
      _scheduleCompactPageJump();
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
          builder: (context, visibleTab, _) => PageView(
            controller: _pageController,
            onPageChanged: _handleVisiblePageChanged,
            children: _buildTabPages(
              context,
              shellVisible: shellVisible,
              visibleTab: visibleTab,
              wide: false,
            ),
          ),
        ),
      ),
    );
  }

  /// 紧凑矮窗口底部固定圆点条：两种状态同一位置，28–32dp。
  ///
  /// 只显示播放器时内容页未挂载，点击任意圆点都由 [_selectCompactPage]
  /// 接管（记录目标页 + 请求收起）；内容态保留「点激活圆点恢复播放器」。
  Widget _buildCompactDotsFooter() {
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
            onPageTap: contentState ? null : _selectCompactPage,
            onActiveTap: contentState ? _toggleExpand : null,
          ),
        ),
      ),
    );
  }

  /// 只显示播放器态点圆点：记录目标页并请求收起；内容已挂载时直接切页。
  void _selectCompactPage(int index) {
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
    _compactPendingPage = index;
    _compactPageJumpAttempts = 0;
    _requestExpansion(false);
  }

  /// 内容页挂载后的首帧把 PageController 落到目标页并同步可见页。
  ///
  /// 挂载前不能依赖 animateToPage；重试有上限，避免内容被裁剪时每帧空转。
  void _scheduleCompactPageJump() {
    if (_compactPageJumpScheduled || _compactPendingPage == null) return;
    _compactPageJumpScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _compactPageJumpScheduled = false;
      if (!mounted) return;
      final int? pending = _compactPendingPage;
      if (pending == null) return;
      if (!_compactShort) {
        _compactPendingPage = null;
        _compactPageJumpAttempts = 0;
        return;
      }
      if (_pageController.hasClients) {
        _pageController.jumpToPage(pending);
        _handleVisiblePageChanged(pending);
        _compactPendingPage = null;
        _compactPageJumpAttempts = 0;
        return;
      }
      if (_compactPageJumpAttempts < 8 &&
          (_isMini || _expandController.value < 0.999)) {
        _compactPageJumpAttempts++;
        _scheduleCompactPageJump();
      } else {
        _compactPageJumpAttempts = 0;
      }
    });
  }
}

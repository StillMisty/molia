part of 'app_shell.dart';

enum _ShellDragSource { none, outer, handoff }

/// 一次壳层 tab 过渡的会话：目标、方向、是否已确认与共享封面几何。
class _ShellTransition {
  _ShellTransition({
    required this.from,
    required this.to,
    required this.direction,
    required this.source,
    required this.dragging,
  });

  final ShellDestination from;
  ShellDestination to;
  int direction;
  _ShellDragSource source;
  bool dragging;

  bool committed = false;
  int epoch = 0;

  // 共享封面（叠加飞行）状态：只有涉及播放页的过渡才准备。
  bool morphPrepared = false;
  PlayerMorphGeometry? morphGeometry;

  // 确认提交前的可回滚快照：交互式过渡反向取消时恢复选中与副作用。
  ShellDestination? previousBeforeSelection;
  ShellDestination? originalLastDestination;
  bool? originalExpansionTarget;
  bool? originalShellExpanded;
  NowPlayingControllerSnapshot? originalControllerSnapshot;
}

/// 把 [ShellSwipeHandoff] 的调用转发给壳层 State（同一 library 私有协议）。
class _ShellSwipeHandoffBridge implements ShellSwipeHandoff {
  _ShellSwipeHandoffBridge(this._state);

  final _MyAppState _state;

  @override
  bool canHandoff(int direction) => _state._canHandoff(direction);

  @override
  bool get handoffActive => _state._handoffActive;

  @override
  int get handoffDirection => _state._handoffDirection;

  @override
  double get handoffProgress => _state._handoffProgress;

  @override
  double get handoffExtent => _state._handoffExtent;

  @override
  void handoffAdvance({required int direction, required double distancePx}) =>
      _state._handoffAdvance(direction, distancePx);

  @override
  double handoffRetreat({required int direction, required double distancePx}) =>
      _state._handoffRetreat(direction, distancePx);

  @override
  void handoffEnd({required double velocityX}) => _state._handoffEnd(velocityX);

  @override
  void handoffCancel() => _state._handoffCancel();
}

extension _ShellTabTransition on _MyAppState {
  /// 页面正文宿主：底栏骨架挂外层横向拖动 + 交接作用域 + 滚动隐藏监听；
  /// 导航轨 / 桌面骨架不挂任何横滑入口。
  Widget _buildSwipeablePageStack({required bool enableSwipe}) {
    if (!enableSwipe) return _buildPageStack();
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth.isFinite && constraints.maxWidth > 0) {
          _transitionExtent = constraints.maxWidth;
        }
        return ShellSwipeHandoffScope(
          handoff: _swipeHandoff,
          child: NotificationListener<ScrollNotification>(
            onNotification: _onShellScrollNotification,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onHorizontalDragStart: _handleOuterDragStart,
              onHorizontalDragUpdate: _handleOuterDragUpdate,
              onHorizontalDragEnd: _handleOuterDragEnd,
              onHorizontalDragCancel: _handleOuterDragCancel,
              child: _buildPageStack(),
            ),
          ),
        );
      },
    );
  }

  bool get _isRtl => Directionality.of(context) == TextDirection.rtl;

  ShellDestination get _currentDestination =>
      _presentation.state.effectiveDestination;

  double get _dragExtent {
    if (!_transitionExtent.isFinite || _transitionExtent <= 0) return 1;
    return _transitionExtent;
  }

  /// 当前可见顺序里 [from] 的相邻目的地（首尾 / 无邻居返回 null）。
  ShellDestination? _adjacentVisible(ShellDestination from, int direction) =>
      _presentation.adjacentDestination(from, direction);

  int _directionBetween(ShellDestination from, ShellDestination to) {
    final visible = _presentation.state.visibleDestinations;
    final fromIndex = visible.indexOf(from);
    final toIndex = visible.indexOf(to);
    if (fromIndex < 0 || toIndex < 0 || fromIndex == toIndex) return 1;
    return toIndex > fromIndex ? 1 : -1;
  }

  /// 点击底栏 / 导航轨 / 快捷键的统一入口（与滑动共用同一控制器）。
  ///
  /// 返回此次点击是否被接受并实际驱动了过渡动作（调用方据此发一次触感）：
  /// 拖动中重复点同目标等无动作 no-op、提交失败与隐藏目标返回 false。
  bool _startClickTransition(ShellDestination destination) {
    final nav = ref.read(navProvider);
    _presentation.syncVisibility(nav.visibleDestinations);
    if (!_presentation.state.isVisible(destination)) return false;

    final active = _transition;
    if (active != null) {
      if (active.to == destination) {
        // 已在去往同目标的路上：确保最终落定（拖动中则由外层手势继续）。
        if (!active.dragging) {
          if (!active.committed && !_commitTransition(active)) {
            _animateTransitionTo(active, target: 0, velocity: 0);
            return false;
          }
          _animateTransitionTo(active, target: 1, velocity: 0);
          return true;
        }
        return false;
      }
      if (active.from == destination) {
        // 点回原点：立即回滚已确认的选中与副作用，视觉从当前进度平滑退回，
        // 不瞬间跳到旧目标满进度。
        active.dragging = false;
        if (active.committed) _rollbackCommit(active);
        _animateTransitionTo(active, target: 0, velocity: 0);
        return true;
      }
      // 第三目标：沿当前进度连续改道（不先落定旧目标再重置起点）。
      return _retargetTransition(active, destination);
    }

    final from = _currentDestination;
    if (destination == from) return false;
    if (!_presentation.state.isVisible(from)) return false;
    final direction = _directionBetween(from, destination);
    final reduceMotion = reduceMotionOf(context);

    final tr = _beginTransition(
      from: from,
      to: destination,
      direction: direction,
      source: _ShellDragSource.none,
      dragging: false,
    );
    if (!_commitTransition(tr)) {
      _settleTransition(tr, confirmed: false);
      return false;
    }
    if (reduceMotion) {
      _tabTransition.value = 1;
      _settleTransition(tr, confirmed: true);
      return true;
    }
    _animateTransitionTo(tr, target: 1, velocity: 0);
    return true;
  }

  /// 动画中途点击第三个目的地：把同一个过渡会话的目标改到新页，保留当前
  /// 过渡进度作为新目标的起点（旧目标的提交先回滚，再提交新目标）。
  ///
  /// 返回新目标是否真正提交成功；失败时过渡收尾取消，不产生接受反馈。
  bool _retargetTransition(_ShellTransition tr, ShellDestination destination) {
    if (!_presentation.state.isVisible(destination)) return false;
    if (destination == tr.from || destination == tr.to) return false;
    tr.dragging = false;
    tr.source = _ShellDragSource.none;
    tr.epoch++;
    _tabTransition.stop(canceled: true);
    if (tr.committed) _rollbackCommit(tr);
    _completeTransitionMorph(tr, confirmed: false);
    tr.to = destination;
    tr.direction = _directionBetween(tr.from, destination);
    tr.committed = false;
    if (!_commitTransition(tr)) {
      _settleTransition(tr, confirmed: false);
      return false;
    }
    _prepareTransitionMorph(tr);
    if (reduceMotionOf(context)) {
      _tabTransition.value = 1;
      _settleTransition(tr, confirmed: true);
      return true;
    }
    _rebuildShell();
    _animateTransitionTo(tr, target: 1, velocity: 0);
    return true;
  }

  _ShellTransition _beginTransition({
    required ShellDestination from,
    required ShellDestination to,
    required int direction,
    required _ShellDragSource source,
    required bool dragging,
  }) {
    // 清掉可能仍在途的就地展开共享飞行，确保任意时刻只有一条飞行曲线。
    _completeMorph();
    final tr = _ShellTransition(
      from: from,
      to: to,
      direction: direction,
      source: source,
      dragging: dragging,
    );
    _transition = tr;
    _tabTransition.stop(canceled: true);
    _tabTransition.value = 0;
    _rebuildShell();
    _prepareTransitionMorph(tr);
    return tr;
  }

  /// 提交目标：更新选中（底栏指示器走标准动画）并执行一次副作用。
  ///
  /// 只负责状态提交，不发触感：反馈属于被接受的用户意图入口（点击 /
  /// 手势确认），提交后回滚、重新落定或外部重建都不能补发或重复。
  bool _commitTransition(_ShellTransition tr) {
    if (tr.committed) return true;
    if (!_presentation.state.isVisible(tr.to)) return false;
    tr.previousBeforeSelection = _presentation.state.previousDestination;
    tr.originalLastDestination = ref.read(navProvider).lastDestination;
    tr.originalExpansionTarget = _expansionTarget;
    tr.originalShellExpanded = _presentation.state.expanded;
    tr.originalControllerSnapshot = tr.to == ShellDestination.nowPlaying
        ? _nowPlaying.captureSnapshot()
        : null;
    if (!_presentation.select(tr.to)) return false;
    tr.committed = true;

    FocusManager.instance.primaryFocus?.unfocus();
    unawaited(ref.read(navProvider.notifier).recordLastDestination(tr.to));

    final bool enteringPlayer = tr.to == ShellDestination.nowPlaying;
    final bool leavingPlayer = tr.from == ShellDestination.nowPlaying;
    if (enteringPlayer) {
      _expansionTarget = true;
      if (ref.read(navProvider).showLyricsOnEnter) {
        _nowPlaying.showLyricsTab();
      }
      _nowPlaying.expand();
    } else if (leavingPlayer) {
      _expansionTarget = null;
    }
    _showBottomBar();
    _rebuildShell();
    return true;
  }

  void _rollbackCommit(_ShellTransition tr) {
    if (!tr.committed) return;
    tr.committed = false;
    _presentation.restoreSelection(
      selected: tr.from,
      previous: tr.previousBeforeSelection ?? tr.from,
    );
    final snapshot = tr.originalControllerSnapshot;
    if (tr.to == ShellDestination.nowPlaying && snapshot != null) {
      _nowPlaying.restoreSnapshot(snapshot);
    }
    if (tr.originalShellExpanded != null) {
      _presentation.setExpanded(tr.originalShellExpanded!);
    }
    _expansionTarget = tr.originalExpansionTarget;
    unawaited(
      ref
          .read(navProvider.notifier)
          .restoreLastDestinationRecord(tr.originalLastDestination),
    );
    _rebuildShell();
  }

  void _animateTransitionTo(
    _ShellTransition tr, {
    required double target,
    required double velocity,
  }) {
    if (!mounted || _transition != tr) return;
    tr.epoch++;
    final epoch = tr.epoch;
    if (reduceMotionOf(context)) {
      _tabTransition.value = target;
      _settleTransition(tr, confirmed: target >= 0.5);
      return;
    }
    final clampedVelocity = (velocity).clamp(-8.0, 8.0);
    _tabTransition.animateTo(target, withVelocity: clampedVelocity).then<void>((
      _,
    ) {
      if (!mounted || _transition != tr || tr.epoch != epoch || tr.dragging) {
        return;
      }
      _settleTransition(tr, confirmed: target >= 0.5);
    }, onError: (_) {});
  }

  /// 过渡收尾只补执行 / 回滚状态副作用，不负责触感反馈（程序收尾不震动）。
  void _settleTransition(_ShellTransition tr, {required bool confirmed}) {
    if (_transition != tr) return;
    if (confirmed) {
      if (!tr.committed) {
        if (!_commitTransition(tr)) {
          _settleTransition(tr, confirmed: false);
          return;
        }
      }
      _tabTransition.stop(canceled: true);
      _tabTransition.value = 1;
      _completeTransitionMorph(tr, confirmed: true);
    } else {
      if (tr.committed) _rollbackCommit(tr);
      _tabTransition.stop(canceled: true);
      _completeTransitionMorph(tr, confirmed: false);
    }
    _transition = null;
    _tabTransition.stop(canceled: true);
    _scrollHideSession = false;
    _rebuildShell();
  }

  /// 清除在途过渡而不执行新副作用的兜底（可见性变化 / 外部打断）。
  void _abortTransitionForRebuild() {
    final tr = _transition;
    if (tr == null) return;
    _completeTransitionMorph(tr, confirmed: false);
    _transition = null;
    _completeMorph();
  }

  /// 可见集合变化绕过 [_selectDestination] 时，把播放页 morph / 顶栏 / 底栏
  /// 对齐到新的有效目的地（调用时机须在帧后，避免构建期通知控制器）。
  void _applyPresentationVisibilityReset() {
    _abortTransitionForRebuild();
    _completeMorph();
    _expansionTarget = null;
    _morph.setPageHeaderHidden(false);
    _morph.setBarHeaderHidden(!_presentation.state.showsPlayerBar);
    _resetBottomBar();
  }

  void _schedulePresentationVisibilityReset() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _applyPresentationVisibilityReset();
    });
  }

  void _handleOuterDragStart(DragStartDetails details) {
    final tr = _transition;
    if (tr == null) return;
    if (tr.dragging) {
      if (tr.source != _ShellDragSource.outer) return;
      return;
    }
    tr.epoch++;
    _tabTransition.stop(canceled: true);
    tr.dragging = true;
    tr.source = _ShellDragSource.outer;
  }

  void _handleOuterDragUpdate(DragUpdateDetails details) {
    final dx = details.delta.dx;
    if (dx == 0) return;
    var tr = _transition;
    if (tr == null) {
      final from = _currentDestination;
      final direction = shellSwipeDirectionForDelta(dx, isRtl: _isRtl);
      final to = _adjacentVisible(from, direction);
      if (to == null) return;
      tr = _beginTransition(
        from: from,
        to: to,
        direction: direction,
        source: _ShellDragSource.outer,
        dragging: true,
      );
    } else {
      if (tr.source != _ShellDragSource.outer) return;
      if (!tr.dragging) {
        tr.epoch++;
        _tabTransition.stop(canceled: true);
        tr.dragging = true;
        tr.source = _ShellDragSource.outer;
      }
    }
    final advance = shellSwipeAlongNext(dx, isRtl: _isRtl) * tr.direction;
    final next = (_tabTransition.value + advance / _dragExtent).clamp(0.0, 1.0);
    _tabTransition.value = next;
  }

  void _handleOuterDragEnd(DragEndDetails details) {
    final tr = _transition;
    if (tr == null || !tr.dragging || tr.source != _ShellDragSource.outer) {
      return;
    }
    _finishDrag(details.primaryVelocity ?? 0);
  }

  void _handleOuterDragCancel() {
    final tr = _transition;
    if (tr == null || !tr.dragging || tr.source != _ShellDragSource.outer) {
      return;
    }
    _finishDrag(0, forceCancel: true);
  }

  void _finishDrag(double velocityX, {bool forceCancel = false}) {
    final tr = _transition;
    if (tr == null || !tr.dragging) return;
    tr.dragging = false;
    final double progress = _tabTransition.value.clamp(0.0, 1.0);
    final double directedVelocity = shellSwipeDirectedVelocity(
      velocityX,
      isRtl: _isRtl,
      direction: tr.direction,
    );
    final bool confirm =
        !forceCancel &&
        shellSwipeConfirms(
          progress: progress,
          directedVelocity: directedVelocity,
        );
    final double velocity = directedVelocity / _dragExtent;
    if (confirm) {
      if (!tr.committed) {
        if (!_commitTransition(tr)) {
          _animateTransitionTo(tr, target: 0, velocity: 0);
          return;
        }
        // 手势确认提交是用户意图点：只在新提交时给一次；已提交过渡被
        // 再次接管 / 程序重新落定不重复振动，取消 / forceCancel 不经过这里。
        _emitNavigationHaptic();
      }
      _animateTransitionTo(tr, target: 1, velocity: velocity);
    } else {
      _animateTransitionTo(tr, target: 0, velocity: velocity);
    }
  }

  bool _canHandoff(int direction) {
    final tr = _transition;
    if (tr != null) {
      // 动画落定途中也可从内层边界接管：同向推进 / 反向倒退当前过渡，
      // 不另起第二次切页。外层手势正在拖同一过渡时不接受第二路来源。
      if (tr.dragging) {
        return tr.source == _ShellDragSource.handoff &&
            tr.direction == direction;
      }
      return true;
    }
    return _adjacentVisible(_currentDestination, direction) != null;
  }

  /// 外层交接是否仍拥有当前手势（含落定动画可被内层反向接管阶段）。
  bool get _handoffActive => _transition?.source == _ShellDragSource.handoff;

  int get _handoffDirection {
    final tr = _transition;
    if (tr == null) return 0;
    return tr.source == _ShellDragSource.handoff ? tr.direction : 0;
  }

  double get _handoffProgress =>
      _handoffActive ? _tabTransition.value.clamp(0.0, 1.0) : 0;

  double get _handoffExtent => _dragExtent;

  void _handoffAdvance(int direction, double distancePx) {
    var tr = _transition;
    if (tr == null) {
      final from = _currentDestination;
      final to = _adjacentVisible(from, direction);
      if (to == null) return;
      tr = _beginTransition(
        from: from,
        to: to,
        direction: direction,
        source: _ShellDragSource.handoff,
        dragging: true,
      );
      _advanceHandoffProgress(tr, distancePx);
      return;
    }
    if (tr.dragging) {
      if (tr.source != _ShellDragSource.handoff || tr.direction != direction) {
        return;
      }
      _advanceHandoffProgress(tr, distancePx);
      return;
    }
    tr.epoch++;
    _tabTransition.stop(canceled: true);
    tr.dragging = true;
    tr.source = _ShellDragSource.handoff;
    if (direction == tr.direction) {
      _advanceHandoffProgress(tr, distancePx);
    } else {
      _handoffRetreat(direction, distancePx);
    }
  }

  void _advanceHandoffProgress(_ShellTransition tr, double distancePx) {
    final next = (_tabTransition.value + distancePx / _dragExtent).clamp(
      0.0,
      1.0,
    );
    _tabTransition.value = next;
  }

  /// 反向收回外层：先扣外层进度，扣到 0 后多出的像素返还内层；只有内层
  /// 真正拿到剩余位移时才取消外层过渡（避免内层翻页时误确认外层）。
  double _handoffRetreat(int direction, double distancePx) {
    final tr = _transition;
    if (tr == null) return distancePx;
    if (direction == tr.direction) {
      _handoffAdvance(direction, distancePx);
      return 0;
    }
    if (!tr.dragging) {
      if (tr.source != _ShellDragSource.handoff) {
        return distancePx;
      }
      tr.epoch++;
      _tabTransition.stop(canceled: true);
      tr.dragging = true;
    }
    if (tr.source != _ShellDragSource.handoff) {
      return distancePx;
    }
    final double progress = _tabTransition.value.clamp(0.0, 1.0);
    final double nextProgress = progress - distancePx / _dragExtent;
    if (nextProgress > 0) {
      _tabTransition.value = nextProgress;
      return 0;
    }
    final double consumed = progress * _dragExtent;
    final double leftover = distancePx - consumed;
    _tabTransition.value = 0;
    if (leftover > 0.001) {
      _settleTransition(tr, confirmed: false);
      return leftover;
    }
    return 0;
  }

  void _handoffEnd(double velocityX) {
    final tr = _transition;
    if (tr == null || !tr.dragging || tr.source != _ShellDragSource.handoff) {
      return;
    }
    _finishDrag(velocityX);
  }

  void _handoffCancel() {
    final tr = _transition;
    if (tr == null || !tr.dragging || tr.source != _ShellDragSource.handoff) {
      return;
    }
    _finishDrag(0, forceCancel: true);
  }
}

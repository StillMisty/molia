/// 单条路由的 Android 16 官方预测返回呈现与共享 detector（ADR-0049）。
///
/// 程序化 push / pop 使用官方 `FadeForwardsPageTransitionsBuilder`；预测返回靠
/// 按 Navigator 共享的 [PageDeckSession] 接管视觉，对齐 Flutter 参考实现
/// `_PredictiveBackSharedElementPageTransition`：
/// - 跟手：scale 1 → 0.90、xShift 达 `(width/20)-8`、yShift 跟随纵向拖动并
///   clamp、设备圆角 / 32dp 回退圆角、轻量主题投影；提交 400ms
///   `Curves.easeInOutCubicEmphasized` 送出 10% 屏高并淡出；取消平台弹簧回位。
/// - 预测期间通过 ProxyAnimation 把 FadeForwards 的输入冻结在稳态，避免官方
///   程序化过渡与共享会话叠加；取消完成 / 提交路由销毁后无缝交还 FadeForwards。
///
/// 手势钩子只在本共享实现内出现；动画帧只推动 Transform / ClipRRect / Opacity /
/// DecoratedBox 等轻量层，页面内容通过 `child` 复用，不触发布局。
library;

import 'dart:async';
import 'dart:ui' show clampDouble;

import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:flutter/services.dart' show PredictiveBackEvent, SwipeEdge;
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:motor/motor.dart';

import 'motion_policy.dart';
import 'page_deck_motion.dart';
import 'page_deck_session.dart';

class PageDeckRouteTransition extends StatefulWidget {
  const PageDeckRouteTransition({
    super.key,
    required this.route,
    required this.animation,
    required this.secondaryAnimation,
    required this.config,
    required this.session,
    required this.child,
  });

  final PageRoute<dynamic> route;
  final Animation<double> animation;
  final Animation<double> secondaryAnimation;
  final PageDeckTransitionConfig config;
  final PageDeckSession? session;
  final Widget child;

  @override
  State<PageDeckRouteTransition> createState() =>
      PageDeckRouteTransitionState();
}

/// 顶页过渡状态：同时是当前路由的预测返回观察者。
class PageDeckRouteTransitionState extends State<PageDeckRouteTransition>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  /// 拖动期间传给 route 的动画值下界：避免 `secondaryAnimation` 在跟手到 1 时
  /// 变成 `isDismissed` 触发框架的 delegated 过渡回退分支。
  static const double _minFrameworkProgress = 0.0001;

  late final PageDeckSession _session;
  late final ProxyAnimation _fadeTopAnimation;
  late final ProxyAnimation _fadeSecondaryAnimation;
  late Listenable _visualListenable;
  late final SingleMotionController _progressMotion;
  late final SingleMotionController _yShiftMotion;
  late final SingleMotionController _commitMotion;

  bool _handling = false;
  bool _gestureReduceMotion = false;
  bool _drivingSettle = false;
  bool _settleDone = false;
  bool _waitingForRouteCompletion = false;
  bool _disposed = false;
  int _settleId = 0;
  PageDeckPhase _settlePhase = PageDeckPhase.idle;

  int _direction = 1;
  Offset? _startTouch;
  Size _viewportSize = Size.zero;
  double _progressVelocity = 0;
  double _yShiftVelocity = 0;
  Duration? _velocitySampleTime;
  double _velocitySampleProgress = 0;
  double _velocitySampleYShift = 0;

  double get _viewportHeight =>
      _viewportSize.height > 0 ? _viewportSize.height : 1;

  @override
  void initState() {
    super.initState();
    _session = widget.session ?? PageDeckSession();
    _fadeTopAnimation = ProxyAnimation(widget.animation);
    _fadeSecondaryAnimation = ProxyAnimation(widget.secondaryAnimation);
    _visualListenable = Listenable.merge(<Listenable>[
      widget.animation,
      _session.changes,
    ]);
    widget.animation.addListener(_handleRouteAnimationChanged);
    _session.changes.addListener(_handleSessionChanged);
    WidgetsBinding.instance.addObserver(this);
    _syncFadeProxyParents();
    _progressMotion = SingleMotionController(
      motion: SpringMotion(M3EMotion.expressiveSpatialDefault.toDescription()),
      vsync: this,
      initialValue: 0,
    )..addListener(_handleCancelMotionTick);
    _yShiftMotion = SingleMotionController(
      motion: SpringMotion(M3EMotion.expressiveSpatialDefault.toDescription()),
      vsync: this,
      initialValue: 0,
    )..addListener(_handleCancelMotionTick);
    _commitMotion = SingleMotionController(
      motion: const CurvedMotion(
        PageDeckGeometry.commitDuration,
        PageDeckGeometry.commitCurve,
      ),
      vsync: this,
      initialValue: 0,
    )..addListener(_handleCommitMotionTick);
  }

  @override
  void didUpdateWidget(covariant PageDeckRouteTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation != widget.animation) {
      oldWidget.animation.removeListener(_handleRouteAnimationChanged);
      widget.animation.addListener(_handleRouteAnimationChanged);
      _visualListenable = Listenable.merge(<Listenable>[
        widget.animation,
        _session.changes,
      ]);
    }
    if (oldWidget.secondaryAnimation != widget.secondaryAnimation) {
      _syncFadeProxyParents();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _settleId++;
    WidgetsBinding.instance.removeObserver(this);
    widget.animation.removeListener(_handleRouteAnimationChanged);
    _session.changes.removeListener(_handleSessionChanged);
    _drivingSettle = false;
    _progressMotion
      ..stop(canceled: true)
      ..dispose();
    _yShiftMotion
      ..stop(canceled: true)
      ..dispose();
    _commitMotion
      ..stop(canceled: true)
      ..dispose();
    _session.finishOwner(widget.route);
    super.dispose();
  }

  // Begin WidgetsBindingObserver.

  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) {
    final config = widget.config;
    final route = widget.route;
    bool takesGesture =
        !backEvent.isButtonEvent && route.isCurrent && route.popGestureEnabled;
    if (config.scope == PageDeckSurfaceScope.modal) {
      final canPopInner = config.navigatorKey?.currentState?.canPop() ?? false;
      takesGesture =
          takesGesture && canPopInner && (config.sheetRoute?.isCurrent ?? true);
      config.backGate?.beginPredictiveBack(
        canPopInnerRoute: canPopInner,
        handledByInnerRoute: takesGesture,
      );
    }
    if (!takesGesture) return false;

    _handling = true;
    _settleId++;
    _drivingSettle = false;
    _settlePhase = PageDeckPhase.idle;
    _settleDone = false;
    _waitingForRouteCompletion = false;
    _progressMotion.stop(canceled: true);
    _yShiftMotion.stop(canceled: true);
    _commitMotion.stop(canceled: true);

    _direction = backEvent.swipeEdge == SwipeEdge.left ? 1 : -1;
    _startTouch = backEvent.touchOffset;
    _gestureReduceMotion = reduceMotionOf(context);
    _resetVelocitySamples();

    final double progress = backEvent.progress.clamp(0.0, 1.0);
    final double yShift = _yShiftFromEvent(backEvent);
    route.handleStartBackGesture(progress: _frameworkProgress(backEvent));
    if (!_gestureReduceMotion) {
      _session.beginGesture(
        owner: route,
        direction: _direction,
        progress: progress,
        yShift: yShift,
      );
    }
    return true;
  }

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent backEvent) {
    if (!_handling) return;
    final route = widget.route;
    route.handleUpdateBackGestureProgress(
      progress: _frameworkProgress(backEvent),
    );
    final bool reduceMotion = _gestureReduceMotion || reduceMotionOf(context);
    _gestureReduceMotion = reduceMotion;
    if (reduceMotion) {
      if (identical(_session.owner, route)) {
        _session.finishOwner(route);
      }
      return;
    }

    final double progress = backEvent.progress.clamp(0.0, 1.0);
    final double yShift = _yShiftFromEvent(backEvent);
    _updateVelocity(progress: progress, yShift: yShift);
    if (!identical(_session.owner, route) ||
        _session.phase != PageDeckPhase.dragging) {
      _session.beginGesture(
        owner: route,
        direction: _direction,
        progress: progress,
        yShift: yShift,
      );
    } else {
      _session.updateGesture(
        progress: progress,
        yShift: yShift,
        direction: _direction,
      );
    }
  }

  @override
  void handleCommitBackGesture() {
    if (!_handling) return;
    _handling = false;
    final config = widget.config;
    final route = widget.route;
    final bool reduceMotion = _gestureReduceMotion || reduceMotionOf(context);
    if (reduceMotion) {
      route.handleCommitBackGesture();
      config.backGate?.endPredictiveBack();
      _clearGesture(endSession: true);
      return;
    }

    final double progressVelocity = _effectiveProgressVelocity();
    final double yShiftVelocity = _effectiveYShiftVelocity();
    route.handleCommitBackGesture();
    config.backGate?.endPredictiveBack();

    // Pop 被 PopScope 等拒绝时路由仍是 current：退回原位而不是把顶页留在终态。
    if (route.isCurrent) {
      _startCancelSettle(
        progressVelocity: progressVelocity.clamp(-4.0, 2.0).toDouble(),
        yShiftVelocity: yShiftVelocity.clamp(
          -_viewportHeight * 4,
          _viewportHeight * 4,
        ),
      );
      return;
    }
    if (!identical(_session.owner, route)) return;
    _startCommitSettle();
  }

  @override
  void handleCancelBackGesture() {
    if (!_handling) return;
    _handling = false;
    final config = widget.config;
    final route = widget.route;
    final bool reduceMotion = _gestureReduceMotion || reduceMotionOf(context);
    if (reduceMotion) {
      route.handleCancelBackGesture();
      config.backGate?.endPredictiveBack();
      _clearGesture(endSession: true);
      return;
    }

    final double progressVelocity = _effectiveProgressVelocity();
    final double yShiftVelocity = _effectiveYShiftVelocity();
    route.handleCancelBackGesture();
    config.backGate?.endPredictiveBack();
    if (!identical(_session.owner, route)) {
      _clearGesture(endSession: true);
      return;
    }
    _startCancelSettle(
      progressVelocity: progressVelocity.clamp(-4.0, 2.0).toDouble(),
      yShiftVelocity: yShiftVelocity.clamp(
        -_viewportHeight * 4,
        _viewportHeight * 4,
      ),
    );
  }

  // End WidgetsBindingObserver.

  double _frameworkProgress(PredictiveBackEvent backEvent) =>
      clampDouble(1 - backEvent.progress, _minFrameworkProgress, 1);

  double _yShiftFromEvent(PredictiveBackEvent backEvent) {
    final start = _startTouch;
    final current = backEvent.touchOffset;
    if (start == null || current == null) return 0;
    final double height = _viewportSize.height > 0
        ? _viewportSize.height
        : MediaQuery.sizeOf(context).height;
    return PageDeckMotion.yShiftForDrag(
      startY: start.dy,
      currentY: current.dy,
      viewportHeight: height,
    );
  }

  void _resetVelocitySamples() {
    _progressVelocity = 0;
    _yShiftVelocity = 0;
    _velocitySampleTime = null;
    _velocitySampleProgress = 0;
    _velocitySampleYShift = 0;
  }

  void _updateVelocity({required double progress, required double yShift}) {
    final now = SchedulerBinding.instance.currentSystemFrameTimeStamp;
    final last = _velocitySampleTime;
    if (last == null) {
      _velocitySampleTime = now;
      _velocitySampleProgress = progress;
      _velocitySampleYShift = yShift;
      return;
    }
    if (now <= last) return;
    final dt = (now - last).inMicroseconds / 1e6;
    if (dt > 0.25) {
      _velocitySampleTime = now;
      _velocitySampleProgress = progress;
      _velocitySampleYShift = yShift;
      _progressVelocity = 0;
      _yShiftVelocity = 0;
      return;
    }
    if (dt < 0.004) return;
    _progressVelocity = ((progress - _velocitySampleProgress) / dt).clamp(
      -8.0,
      8.0,
    );
    _yShiftVelocity = ((yShift - _velocitySampleYShift) / dt).clamp(
      -_viewportHeight * 12,
      _viewportHeight * 12,
    );
    _velocitySampleTime = now;
    _velocitySampleProgress = progress;
    _velocitySampleYShift = yShift;
  }

  double _effectiveProgressVelocity() {
    final sample = _velocitySampleTime;
    if (sample == null) return 0;
    final age = SchedulerBinding.instance.currentSystemFrameTimeStamp - sample;
    if (age > const Duration(milliseconds: 150)) return 0;
    return _progressVelocity;
  }

  double _effectiveYShiftVelocity() {
    final sample = _velocitySampleTime;
    if (sample == null) return 0;
    final age = SchedulerBinding.instance.currentSystemFrameTimeStamp - sample;
    if (age > const Duration(milliseconds: 150)) return 0;
    return _yShiftVelocity;
  }

  /// 提交：官方 400ms 曲线从松手状态连续送出并淡出；结束时保持终帧直到路由
  /// 销毁（450ms FadeForwards 路由时长）。
  void _startCommitSettle() {
    final int id = ++_settleId;
    _commitMotion
      ..stop(canceled: true)
      ..motion = const CurvedMotion(
        PageDeckGeometry.commitDuration,
        PageDeckGeometry.commitCurve,
      )
      ..value = 0;
    _drivingSettle = true;
    _settlePhase = PageDeckPhase.committing;
    _settleDone = false;
    _waitingForRouteCompletion = false;
    _session.setPhase(PageDeckPhase.committing);
    final MotionFuture future = _commitMotion.animateTo(1);
    unawaited(
      future.then<void>((_) {
        if (_disposed || id != _settleId) return;
        _handleSettled(PageDeckPhase.committing);
      }, onError: (Object _, StackTrace _) {}),
    );
  }

  /// 取消：平台感弹簧把 progress / yShift 从松手状态带回 0，保留速度交接。
  void _startCancelSettle({
    required double progressVelocity,
    required double yShiftVelocity,
  }) {
    final int id = ++_settleId;
    final SpringMotion spring = SpringMotion(
      M3EMotion.expressiveSpatialDefault.toDescription(),
    );
    final double startProgress = _session.progress;
    final double startYShift = _session.yShift;
    _progressMotion
      ..stop(canceled: true)
      ..motion = spring
      ..value = startProgress;
    _yShiftMotion
      ..stop(canceled: true)
      ..motion = spring
      ..value = startYShift;
    _drivingSettle = true;
    _settlePhase = PageDeckPhase.canceling;
    _settleDone = false;
    _waitingForRouteCompletion = false;
    _session.setPhase(PageDeckPhase.canceling);
    final MotionFuture progressFuture = _progressMotion.animateTo(
      0,
      withVelocity: progressVelocity,
    );
    final MotionFuture yShiftFuture = _yShiftMotion.animateTo(
      0,
      withVelocity: yShiftVelocity,
    );
    unawaited(
      Future.wait<void>(<Future<void>>[progressFuture, yShiftFuture])
          .then<void>((_) {
            if (_disposed || id != _settleId) return;
            _handleSettled(PageDeckPhase.canceling);
          }, onError: (Object _, StackTrace _) {}),
    );
  }

  void _handleCancelMotionTick() {
    if (_disposed || !_drivingSettle) return;
    if (_settlePhase != PageDeckPhase.canceling) return;
    if (!identical(_session.owner, widget.route)) return;
    _session.setSettling(
      progress: _progressMotion.value,
      yShift: _yShiftMotion.value,
    );
  }

  void _handleCommitMotionTick() {
    if (_disposed || !_drivingSettle) return;
    if (_settlePhase != PageDeckPhase.committing) return;
    if (!identical(_session.owner, widget.route)) return;
    _session.setCommitFraction(_commitMotion.value);
  }

  void _handleSettled(PageDeckPhase phase) {
    _settleDone = true;
    if (phase == PageDeckPhase.committing) {
      // 提交后等框架 reverse 结束销毁路由；期间保持终帧避免 route.animation
      // 跳变导致顶页回跳 / 父页闪现。
      return;
    }
    if (widget.animation.value >= 1.0) {
      _finishSession();
    } else {
      _waitingForRouteCompletion = true;
    }
  }

  void _handleRouteAnimationChanged() {
    if (_disposed) return;
    if (_settlePhase == PageDeckPhase.canceling &&
        _settleDone &&
        _waitingForRouteCompletion &&
        widget.animation.value >= 1.0) {
      _finishSession();
    }
  }

  void _handleSessionChanged() {
    if (_disposed) return;
    _syncFadeProxyParents();
  }

  /// 预测期间冻结 FadeForwards 的输入：
  /// - 当前会话顶页：把程序化 animation 冻结在 completed（满幅稳态），由外层
  ///   官方 shared-element 视觉接管；
  /// - 会话顶页的正上方父页：把 secondary 冻结在 dismissed（前景稳态），由父页
  ///   0.95→1 / 5% scrim 视觉接管；
  /// - 其余路由保持真实动画（祖父页仍按 FadeForwards 隐藏）。
  void _syncFadeProxyParents() {
    if (_disposed) return;
    final owner = _session.owner;
    final bool owns =
        _session.isActive && owner != null && identical(owner, widget.route);
    final bool parentOfOwner =
        owner != null &&
        _session.isActive &&
        sharesPageDeckAnimationRoot(widget.secondaryAnimation, owner.animation);
    final Animation<double> topParent = owns
        ? kAlwaysCompleteAnimation
        : widget.animation;
    final Animation<double> secondaryParent = parentOfOwner
        ? kAlwaysDismissedAnimation
        : widget.secondaryAnimation;
    if (!identical(_fadeTopAnimation.parent, topParent)) {
      _fadeTopAnimation.parent = topParent;
    }
    if (!identical(_fadeSecondaryAnimation.parent, secondaryParent)) {
      _fadeSecondaryAnimation.parent = secondaryParent;
    }
  }

  void _finishSession() {
    _drivingSettle = false;
    _settlePhase = PageDeckPhase.idle;
    _settleDone = false;
    _waitingForRouteCompletion = false;
    _settleId++;
    _progressMotion.stop(canceled: true);
    _yShiftMotion.stop(canceled: true);
    _commitMotion.stop(canceled: true);
    _session.finishOwner(widget.route);
  }

  void _clearGesture({required bool endSession}) {
    _handling = false;
    _startTouch = null;
    _gestureReduceMotion = false;
    _resetVelocitySamples();
    if (endSession) {
      _drivingSettle = false;
      _settlePhase = PageDeckPhase.idle;
      _settleDone = false;
      _waitingForRouteCompletion = false;
      _settleId++;
      _progressMotion.stop(canceled: true);
      _yShiftMotion.stop(canceled: true);
      _commitMotion.stop(canceled: true);
      _session.finishOwner(widget.route);
    }
  }

  @override
  Widget build(BuildContext context) {
    final config = widget.config;
    final geometry = config.geometry;
    final Widget content = config.backgroundColor == null
        ? widget.child
        : ColoredBox(color: config.backgroundColor!, child: widget.child);
    return LayoutBuilder(
      builder: (context, constraints) {
        final Size size = constraints.biggest;
        _viewportSize = size;
        return ListenableBuilder(
          listenable: _visualListenable,
          child: content,
          builder: (context, child) {
            final Widget page = child!;
            final bool reduceMotion = reduceMotionOf(context);
            final bool owned =
                identical(_session.owner, widget.route) && _session.isActive;
            if (reduceMotion) {
              final bool hidden =
                  widget.animation.status == AnimationStatus.reverse &&
                  (!owned || _session.phase == PageDeckPhase.committing);
              final Widget programmatic = _buildProgrammaticTransition(
                context,
                page,
                reduceMotion: true,
              );
              final Widget visual = _buildTopVisual(
                context,
                frame: PageDeckTopFrame.neutral,
                child: programmatic,
              );
              return _withHitShield(
                hidden
                    ? SizedBox.expand(
                        child: Offstage(offstage: true, child: visual),
                      )
                    : visual,
              );
            }
            final Widget programmatic = _buildProgrammaticTransition(
              context,
              page,
              reduceMotion: false,
            );
            final PageDeckTopFrame frame;
            if (owned) {
              final BorderRadius? deviceCornerRadii =
                  geometry.useDisplayCornerRadii
                  ? MediaQuery.maybeDisplayCornerRadiiOf(context)
                  : null;
              if (_session.phase == PageDeckPhase.committing) {
                frame = PageDeckMotion.commitTopFrame(
                  startProgress: _session.progress,
                  startYShift: _session.yShift,
                  commitFraction: _session.commitProgress,
                  direction: _session.direction,
                  viewport: size,
                  geometry: geometry,
                  deviceCornerRadii: deviceCornerRadii,
                );
              } else {
                frame = PageDeckMotion.topFrame(
                  progress: _session.progress,
                  direction: _session.direction,
                  viewport: size,
                  geometry: geometry,
                  yShift: _session.yShift,
                  deviceCornerRadii: deviceCornerRadii,
                );
              }
            } else {
              frame = PageDeckTopFrame.neutral;
            }
            return _withHitShield(
              _buildTopVisual(context, frame: frame, child: programmatic),
            );
          },
        );
      },
    );
  }

  /// 程序化 push / pop 完全交给官方 FadeForwards builder；预测期间其输入由
  /// ProxyAnimation 冻结在稳态，外层官方 shared-element 包装生效；减弱动效
  /// 传冻结稳态动画直达结果。
  Widget _buildProgrammaticTransition(
    BuildContext context,
    Widget child, {
    required bool reduceMotion,
  }) {
    final FadeForwardsPageTransitionsBuilder fadeForwards =
        FadeForwardsPageTransitionsBuilder(
          backgroundColor: widget.config.backgroundColor,
        );
    return fadeForwards.buildTransitions<dynamic>(
      widget.route,
      context,
      reduceMotion ? kAlwaysCompleteAnimation : _fadeTopAnimation,
      reduceMotion ? kAlwaysDismissedAnimation : _fadeSecondaryAnimation,
      child,
    );
  }

  /// 不绘制像素的全屏命中遮挡：顶页平移 / 缩小后，未覆盖区域由本层吃掉，
  /// 避免下层路由在程序化转换（尤其反向时 route barrier 被忽略）或预览期间
  /// 接到点击。`HitTestBehavior.opaque` 仍先命中顶页自身内容，只兜住空白处。
  Widget _withHitShield(Widget child) =>
      Listener(behavior: HitTestBehavior.opaque, child: child);

  Widget _buildTopVisual(
    BuildContext context, {
    required PageDeckTopFrame frame,
    required Widget child,
  }) {
    final Color shadowColor = Theme.of(context).colorScheme.shadow;
    final BorderRadius radius = frame.cornerRadius;
    final bool hasShadow = frame.shadowOpacity > 0.001;
    final BoxDecoration decoration = hasShadow
        ? BoxDecoration(
            borderRadius: radius,
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: shadowColor.withValues(
                  alpha: frame.shadowOpacity.clamp(0.0, 1.0),
                ),
                blurRadius: PageDeckGeometry.shadowBlurRadius,
                offset: const Offset(0, PageDeckGeometry.shadowOffsetY),
              ),
            ],
          )
        : const BoxDecoration();
    final Clip clip = radius != BorderRadius.zero ? Clip.antiAlias : Clip.none;
    return Transform.scale(
      scale: frame.scale,
      child: Transform.translate(
        offset: Offset(frame.offsetX, frame.offsetY),
        child: Opacity(
          opacity: frame.opacity.clamp(0.0, 1.0),
          child: DecoratedBox(
            decoration: decoration,
            child: ClipRRect(
              clipBehavior: clip,
              borderRadius: radius,
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}

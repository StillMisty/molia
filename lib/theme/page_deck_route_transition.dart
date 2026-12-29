/// 单条路由的酷安式横滑预测返回呈现与共享 detector（ADR-0050）。
///
/// 预测返回与程序化 push / pop 共用同一套横滑模型：
/// - 顶页 `offsetX = direction * width * p` 1:1 整屏横滑（direction 只由
///   `Directionality` 决定，LTR +1 / RTL -1；swipeEdge 只决定 p 从左缘还是右缘
///   归一化），过渡期间恒定裁剪设备显示圆角（不可用时回退 32dp；弹层内子页用
///   作用域上限），无缩放 / 纵向位移 / 整页淡出 / 投影；
/// - 父页视差 `-direction * width * 0.25 * (1 - p)` + 主题 scrim `0.5 * (1 - p)`；
/// - 提交约 300ms `M3EMotion.emphasizedDecelerate` 滑到满宽离场，取消用平台弹簧
///   带速度回 p=0；提交 / 取消由共享 [PageDeckSession] 同帧驱动顶页与父页，不受
///   框架提交时 `route.animation` 跳回影响。
///
/// 手势钩子只在本共享实现内出现；动画帧只推动 Transform / ClipRRect 等轻量层，
/// 页面内容通过 `child` 复用，不触发布局。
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
    required this.config,
    required this.session,
    required this.child,
  });

  final PageRoute<dynamic> route;
  final Animation<double> animation;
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
  late Listenable _visualListenable;
  late final SingleMotionController _progressMotion;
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
  bool _fromRight = false;
  BuildContext? _layoutContext;
  Size _viewportSize = Size.zero;
  double _progressVelocity = 0;
  Duration? _velocitySampleTime;
  double _velocitySampleProgress = 0;

  @override
  void initState() {
    super.initState();
    _session = widget.session ?? PageDeckSession();
    _visualListenable = Listenable.merge(<Listenable>[
      widget.animation,
      _session.changes,
    ]);
    widget.animation.addListener(_handleRouteAnimationChanged);
    WidgetsBinding.instance.addObserver(this);
    _progressMotion = SingleMotionController(
      motion: SpringMotion(M3EMotion.expressiveSpatialDefault.toDescription()),
      vsync: this,
      initialValue: 0,
    )..addListener(_handleCancelMotionTick);
    _commitMotion = SingleMotionController(
      motion: const CurvedMotion(
        PageDeckGeometry.commitDuration,
        PageDeckGeometry.motionCurve,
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
  }

  @override
  void dispose() {
    _disposed = true;
    _layoutContext = null;
    _settleId++;
    WidgetsBinding.instance.removeObserver(this);
    widget.animation.removeListener(_handleRouteAnimationChanged);
    _drivingSettle = false;
    _progressMotion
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
    _commitMotion.stop(canceled: true);

    // 视觉退场方向只由布局方向决定；swipeEdge 只决定进度 p 从哪一侧归一化。
    _fromRight = backEvent.swipeEdge == SwipeEdge.right;
    _direction = PageDeckMotion.visualDirection(Directionality.of(context));
    _gestureReduceMotion = reduceMotionOf(context);
    _resetVelocitySamples();

    final double progress = _progressFromEvent(backEvent);
    route.handleStartBackGesture(progress: _frameworkProgress(backEvent));
    if (!_gestureReduceMotion) {
      _session.beginGesture(
        owner: route,
        direction: _direction,
        progress: progress,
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

    _direction = PageDeckMotion.visualDirection(Directionality.of(context));
    final double progress = _progressFromEvent(backEvent);
    _updateVelocity(progress: progress);
    if (!identical(_session.owner, route) ||
        _session.phase != PageDeckPhase.dragging) {
      _session.beginGesture(
        owner: route,
        direction: _direction,
        progress: progress,
      );
    } else {
      _session.updateGesture(progress: progress, direction: _direction);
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
    route.handleCommitBackGesture();
    config.backGate?.endPredictiveBack();

    // Pop 被 PopScope 等拒绝时路由仍是 current：退回原位而不是把顶页留在终态。
    if (route.isCurrent) {
      _startCancelSettle(
        progressVelocity: progressVelocity.clamp(-4.0, 2.0).toDouble(),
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
    route.handleCancelBackGesture();
    config.backGate?.endPredictiveBack();
    if (!identical(_session.owner, route)) {
      _clearGesture(endSession: true);
      return;
    }
    _startCancelSettle(
      progressVelocity: progressVelocity.clamp(-4.0, 2.0).toDouble(),
    );
  }

  // End WidgetsBindingObserver.

  double _frameworkProgress(PredictiveBackEvent backEvent) =>
      clampDouble(1 - backEvent.progress, _minFrameworkProgress, 1);

  /// 跟手进度按 Android 传入的**物理像素**绝对触摸位置计算，并与路由区域在
  /// 屏幕上的物理左边界对齐（根栈 left=0，宽屏弹层 / 卡片内层由布局后的
  /// RenderBox 全局 left × dpr 得到）；不能用 `touch - startTouch`，也不要用
  /// 系统 progress（真机上手指停住时 progress 仍会缓慢增长）。
  ///
  /// 左边缘：`(touchX - physicalLeft) / physicalWidth`；
  /// 右边缘：`(physicalLeft + physicalWidth - touchX) / physicalWidth`。
  double _progressFromEvent(PredictiveBackEvent backEvent) {
    final Offset? touch = backEvent.touchOffset;
    if (touch == null) return clampDouble(backEvent.progress, 0, 1);
    final double dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0;
    final double logicalWidth = _viewportSize.width > 0
        ? _viewportSize.width
        : MediaQuery.sizeOf(context).width;
    double logicalLeft = 0;
    final RenderObject? renderObject = _layoutContext?.findRenderObject();
    if (renderObject is RenderBox &&
        renderObject.hasSize &&
        renderObject.attached) {
      logicalLeft = renderObject.localToGlobal(Offset.zero).dx;
    }
    return PageDeckMotion.touchProgress(
      touchPhysicalX: touch.dx,
      physicalLeft: logicalLeft * dpr,
      physicalWidth: logicalWidth * dpr,
      fromRight: _fromRight,
    );
  }

  void _resetVelocitySamples() {
    _progressVelocity = 0;
    _velocitySampleTime = null;
    _velocitySampleProgress = 0;
  }

  void _updateVelocity({required double progress}) {
    final now = SchedulerBinding.instance.currentSystemFrameTimeStamp;
    final last = _velocitySampleTime;
    if (last == null) {
      _velocitySampleTime = now;
      _velocitySampleProgress = progress;
      return;
    }
    if (now <= last) return;
    final dt = (now - last).inMicroseconds / 1e6;
    if (dt > 0.25) {
      _velocitySampleTime = now;
      _velocitySampleProgress = progress;
      _progressVelocity = 0;
      return;
    }
    if (dt < 0.004) return;
    _progressVelocity = ((progress - _velocitySampleProgress) / dt).clamp(
      -8.0,
      8.0,
    );
    _velocitySampleTime = now;
    _velocitySampleProgress = progress;
  }

  double _effectiveProgressVelocity() {
    final sample = _velocitySampleTime;
    if (sample == null) return 0;
    final age = SchedulerBinding.instance.currentSystemFrameTimeStamp - sample;
    if (age > const Duration(milliseconds: 150)) return 0;
    return _progressVelocity;
  }

  /// 提交：约 300ms M3 曲线把 p 从松手位置滑到 1（满宽离场），结束后保持终帧
  /// 直到路由销毁（路由总时长 320ms）。
  void _startCommitSettle() {
    final int id = ++_settleId;
    _commitMotion
      ..stop(canceled: true)
      ..motion = const CurvedMotion(
        PageDeckGeometry.commitDuration,
        PageDeckGeometry.motionCurve,
      )
      ..value = clampDouble(_session.progress, 0, 1);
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

  /// 取消：平台弹簧把 p 从松手状态弹回 0，保留速度交接。
  void _startCancelSettle({required double progressVelocity}) {
    final int id = ++_settleId;
    final SpringMotion spring = SpringMotion(
      M3EMotion.expressiveSpatialDefault.toDescription(),
    );
    _progressMotion
      ..stop(canceled: true)
      ..motion = spring
      ..value = clampDouble(_session.progress, 0, 1);
    _drivingSettle = true;
    _settlePhase = PageDeckPhase.canceling;
    _settleDone = false;
    _waitingForRouteCompletion = false;
    _session.setPhase(PageDeckPhase.canceling);
    final MotionFuture progressFuture = _progressMotion.animateTo(
      0,
      withVelocity: progressVelocity,
    );
    unawaited(
      progressFuture.then<void>((_) {
        if (_disposed || id != _settleId) return;
        _handleSettled(PageDeckPhase.canceling);
      }, onError: (Object _, StackTrace _) {}),
    );
  }

  void _handleCancelMotionTick() {
    if (_disposed || !_drivingSettle) return;
    if (_settlePhase != PageDeckPhase.canceling) return;
    if (!identical(_session.owner, widget.route)) return;
    _session.setProgress(_progressMotion.value);
  }

  void _handleCommitMotionTick() {
    if (_disposed || !_drivingSettle) return;
    if (_settlePhase != PageDeckPhase.committing) return;
    if (!identical(_session.owner, widget.route)) return;
    _session.setProgress(_commitMotion.value);
  }

  void _handleSettled(PageDeckPhase phase) {
    _settleDone = true;
    if (phase == PageDeckPhase.committing) {
      // 提交后等框架 reverse 结束销毁路由；期间保持终帧避免 route.animation
      // 跳变导致顶页 / 父页回跳。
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

  void _finishSession() {
    _drivingSettle = false;
    _settlePhase = PageDeckPhase.idle;
    _settleDone = false;
    _waitingForRouteCompletion = false;
    _settleId++;
    _progressMotion.stop(canceled: true);
    _commitMotion.stop(canceled: true);
    _session.finishOwner(widget.route);
  }

  void _clearGesture({required bool endSession}) {
    _handling = false;
    _fromRight = false;
    _gestureReduceMotion = false;
    _resetVelocitySamples();
    if (endSession) {
      _drivingSettle = false;
      _settlePhase = PageDeckPhase.idle;
      _settleDone = false;
      _waitingForRouteCompletion = false;
      _settleId++;
      _progressMotion.stop(canceled: true);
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
    final int programmaticDirection = PageDeckMotion.visualDirection(
      Directionality.of(context),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        _layoutContext = context;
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
              final Widget visual = _buildTopVisual(
                frame: PageDeckTopFrame.neutral,
                child: page,
              );
              return _withHitShield(
                hidden
                    ? SizedBox.expand(
                        child: Offstage(offstage: true, child: visual),
                      )
                    : visual,
              );
            }
            final bool transitioning =
                owned ||
                widget.animation.isAnimating ||
                widget.animation.status == AnimationStatus.forward ||
                widget.animation.status == AnimationStatus.reverse;
            final int direction = owned
                ? _session.direction
                : programmaticDirection;
            final double progress = owned
                ? clampDouble(_session.progress, 0, 1)
                : PageDeckMotion.programmaticProgress(
                    animationValue: widget.animation.value,
                  );
            final BorderRadius? deviceCornerRadii =
                geometry.useDisplayCornerRadii
                ? MediaQuery.maybeDisplayCornerRadiiOf(context)
                : null;
            final PageDeckTopFrame frame = transitioning
                ? PageDeckMotion.topFrame(
                    progress: progress,
                    direction: direction,
                    viewport: size,
                    geometry: geometry,
                    deviceCornerRadii: deviceCornerRadii,
                  )
                : PageDeckTopFrame.neutral;
            return _withHitShield(_buildTopVisual(frame: frame, child: page));
          },
        );
      },
    );
  }

  /// 不绘制像素的全屏命中遮挡：顶页滑出后，未覆盖区域由本层吃掉，避免下层
  /// 路由在程序化转换（尤其反向时 route barrier 被忽略）或预览期间接到点击。
  /// `HitTestBehavior.opaque` 仍先命中顶页自身内容，只兜住空白处。
  Widget _withHitShield(Widget child) =>
      Listener(behavior: HitTestBehavior.opaque, child: child);

  Widget _buildTopVisual({
    required PageDeckTopFrame frame,
    required Widget child,
  }) {
    final BorderRadius radius = frame.cornerRadius;
    final Clip clip = radius != BorderRadius.zero ? Clip.antiAlias : Clip.none;
    return Transform.translate(
      offset: Offset(frame.offsetX, 0),
      child: ClipRRect(clipBehavior: clip, borderRadius: radius, child: child),
    );
  }
}

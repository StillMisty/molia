/// 单条路由的 Page Deck 顶页呈现与预测返回 detector（ADR-0048）。
///
/// 只重建轻量包装层（Transform / ClipRRect / DecoratedBox），页面内容通过
/// `child` 复用，不触发布局、不做整页 Opacity / 模糊 / 快照。detector 把
/// 手势进度 / 位移 / 速度写进按 Navigator 共享的 [PageDeckSession]，提交与
/// 取消由路由自己的 motor 弹簧落定；手势钩子只在本共享实现内出现。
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
  /// 拖动期间传给 route 的动画值下界：保证父页的 `secondaryAnimation` 不会在
  /// 跟手到 1 时变成 `isDismissed` 而被 `_buildFlexibleTransitions` 摘掉
  /// delegated parent 包装（否则父页会在跟手末段闪回前景）。
  static const double _minFrameworkProgress = 0.0001;

  late final PageDeckSession _session;
  late Listenable _visualListenable;
  late final SingleMotionController _progressMotion;
  late final SingleMotionController _offsetMotion;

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
  double _offsetVelocity = 0;
  Duration? _velocitySampleTime;
  double _velocitySampleProgress = 0;
  double _velocitySampleOffset = 0;

  double get _viewportWidth =>
      _viewportSize.width > 0 ? _viewportSize.width : 1;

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
    )..addListener(_handleMotionTick);
    _offsetMotion = SingleMotionController(
      motion: SpringMotion(M3EMotion.expressiveSpatialDefault.toDescription()),
      vsync: this,
      initialValue: 0,
    )..addListener(_handleMotionTick);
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
    _settleId++;
    WidgetsBinding.instance.removeObserver(this);
    widget.animation.removeListener(_handleRouteAnimationChanged);
    _drivingSettle = false;
    _progressMotion
      ..stop(canceled: true)
      ..dispose();
    _offsetMotion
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
    _offsetMotion.stop(canceled: true);

    _direction = backEvent.swipeEdge == SwipeEdge.left ? 1 : -1;
    _startTouch = backEvent.touchOffset;
    _gestureReduceMotion = reduceMotionOf(context);
    _resetVelocitySamples();

    final double width = _viewportWidth;
    final double progress = backEvent.progress.clamp(0.0, 1.0);
    final double offsetX = _offsetFromEvent(
      backEvent,
      direction: _direction,
      width: width,
      progress: progress,
    );
    route.handleStartBackGesture(progress: _frameworkProgress(backEvent));
    if (!_gestureReduceMotion) {
      _session.beginGesture(
        owner: route,
        direction: _direction,
        progress: progress,
        offsetX: offsetX,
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

    final double width = _viewportWidth;
    final double progress = backEvent.progress.clamp(0.0, 1.0);
    final double offsetX = _offsetFromEvent(
      backEvent,
      direction: _direction,
      width: width,
      progress: progress,
    );
    _updateVelocity(progress: progress, offsetX: offsetX, width: width);
    if (!identical(_session.owner, route) ||
        _session.phase != PageDeckPhase.dragging) {
      _session.beginGesture(
        owner: route,
        direction: _direction,
        progress: progress,
        offsetX: offsetX,
      );
    } else {
      _session.updateGesture(
        progress: progress,
        offsetX: offsetX,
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

    final double width = _viewportWidth;
    final double progressVelocity = _effectiveProgressVelocity();
    final double offsetVelocity = _effectiveOffsetVelocity();
    final int direction = _direction;
    route.handleCommitBackGesture();
    config.backGate?.endPredictiveBack();

    // Pop 被 PopScope 等拒绝时路由仍是 current：退回原位而不是把顶页留在屏外。
    if (route.isCurrent) {
      _startSettle(
        isCommit: false,
        targetProgress: 0,
        targetOffset: 0,
        progressVelocity: progressVelocity.clamp(-4.0, 2.0).toDouble(),
        offsetVelocity: offsetVelocity.clamp(-width * 4, width * 4).toDouble(),
      );
      return;
    }
    if (!identical(_session.owner, route)) return;

    final double alongVelocity = offsetVelocity * direction;
    final double commitProgressVelocity = progressVelocity < 0
        ? 0.0
        : progressVelocity.clamp(0.0, 5.0).toDouble();
    final double commitOffsetVelocity =
        (alongVelocity < 0 ? 0.0 : alongVelocity.clamp(0.0, width * 6))
            .toDouble() *
        direction;
    _startSettle(
      isCommit: true,
      targetProgress: 1,
      targetOffset: direction * width,
      progressVelocity: commitProgressVelocity,
      offsetVelocity: commitOffsetVelocity,
    );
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

    final double width = _viewportWidth;
    final double progressVelocity = _effectiveProgressVelocity();
    final double offsetVelocity = _effectiveOffsetVelocity();
    route.handleCancelBackGesture();
    config.backGate?.endPredictiveBack();
    if (!identical(_session.owner, route)) {
      _clearGesture(endSession: true);
      return;
    }
    _startSettle(
      isCommit: false,
      targetProgress: 0,
      targetOffset: 0,
      progressVelocity: progressVelocity.clamp(-4.0, 2.0).toDouble(),
      offsetVelocity: offsetVelocity.clamp(-width * 4, width * 4).toDouble(),
    );
  }

  // End WidgetsBindingObserver.

  double _frameworkProgress(PredictiveBackEvent backEvent) =>
      clampDouble(1 - backEvent.progress, _minFrameworkProgress, 1);

  /// 有 touchOffset 时按手指真实水平位移 1:1 映射（约束在视口与离场方向内）；
  /// 无偏移时回退为进度 × 视口宽度。
  double _offsetFromEvent(
    PredictiveBackEvent backEvent, {
    required int direction,
    required double width,
    required double progress,
  }) {
    final touch = backEvent.touchOffset;
    final start = _startTouch;
    if (touch != null && start != null) {
      return PageDeckMotion.clampedDragOffset(
        rawDx: touch.dx - start.dx,
        direction: direction,
        viewportWidth: width,
      );
    }
    return direction * width * progress;
  }

  void _resetVelocitySamples() {
    _progressVelocity = 0;
    _offsetVelocity = 0;
    _velocitySampleTime = null;
    _velocitySampleProgress = 0;
    _velocitySampleOffset = 0;
  }

  void _updateVelocity({
    required double progress,
    required double offsetX,
    required double width,
  }) {
    final now = SchedulerBinding.instance.currentSystemFrameTimeStamp;
    final last = _velocitySampleTime;
    if (last == null) {
      _velocitySampleTime = now;
      _velocitySampleProgress = progress;
      _velocitySampleOffset = offsetX;
      return;
    }
    if (now <= last) return;
    final dt = (now - last).inMicroseconds / 1e6;
    if (dt > 0.25) {
      _velocitySampleTime = now;
      _velocitySampleProgress = progress;
      _velocitySampleOffset = offsetX;
      _progressVelocity = 0;
      _offsetVelocity = 0;
      return;
    }
    if (dt < 0.004) return;
    _progressVelocity = ((progress - _velocitySampleProgress) / dt).clamp(
      -8.0,
      8.0,
    );
    _offsetVelocity = ((offsetX - _velocitySampleOffset) / dt).clamp(
      -width * 12,
      width * 12,
    );
    _velocitySampleTime = now;
    _velocitySampleProgress = progress;
    _velocitySampleOffset = offsetX;
  }

  double _effectiveProgressVelocity() {
    final sample = _velocitySampleTime;
    if (sample == null) return 0;
    final age = SchedulerBinding.instance.currentSystemFrameTimeStamp - sample;
    if (age > const Duration(milliseconds: 150)) return 0;
    return _progressVelocity;
  }

  double _effectiveOffsetVelocity() {
    final sample = _velocitySampleTime;
    if (sample == null) return 0;
    final age = SchedulerBinding.instance.currentSystemFrameTimeStamp - sample;
    if (age > const Duration(milliseconds: 150)) return 0;
    return _offsetVelocity;
  }

  void _startSettle({
    required bool isCommit,
    required double targetProgress,
    required double targetOffset,
    required double progressVelocity,
    required double offsetVelocity,
  }) {
    final int id = ++_settleId;
    final PageDeckPhase phase = isCommit
        ? PageDeckPhase.committing
        : PageDeckPhase.canceling;
    final SpringMotion spring = SpringMotion(
      (isCommit ? M3EMotion.spatialFast : M3EMotion.expressiveSpatialDefault)
          .toDescription(),
    );
    final double startProgress = _session.progress;
    final double startOffset = _session.offsetX;
    _progressMotion
      ..stop(canceled: true)
      ..motion = spring
      ..value = startProgress;
    _offsetMotion
      ..stop(canceled: true)
      ..motion = spring
      ..value = startOffset;
    _drivingSettle = true;
    _settlePhase = phase;
    _settleDone = false;
    _waitingForRouteCompletion = false;
    _session.setPhase(phase);
    final MotionFuture progressFuture = _progressMotion.animateTo(
      targetProgress,
      withVelocity: progressVelocity,
    );
    final MotionFuture offsetFuture = _offsetMotion.animateTo(
      targetOffset,
      withVelocity: offsetVelocity,
    );
    unawaited(
      Future.wait<void>(<Future<void>>[progressFuture, offsetFuture])
          .then<void>((_) {
            if (_disposed || id != _settleId) return;
            _handleSettled(phase);
          }, onError: (Object _, StackTrace _) {}),
    );
  }

  void _handleMotionTick() {
    if (_disposed || !_drivingSettle) return;
    if (!identical(_session.owner, widget.route)) return;
    if (_session.phase != _settlePhase) return;
    _session.setSettling(
      progress: _progressMotion.value,
      offsetX: _offsetMotion.value,
    );
  }

  void _handleSettled(PageDeckPhase phase) {
    _settleDone = true;
    if (phase == PageDeckPhase.committing) {
      // 提交后框架在 reverse 结束才 dispose 路由；期间由会话把顶页固定在屏外、
      // 父页固定在前景，避免 route.animation 跳回造成顶页闪现。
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
    _offsetMotion.stop(canceled: true);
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
      _offsetMotion.stop(canceled: true);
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
    final int programmaticDirection = PageDeckMotion.directionOf(
      Directionality.of(context),
    );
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
              final Widget visual = _buildTopVisual(
                context,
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
            final PageDeckTopFrame frame;
            if (owned) {
              frame = PageDeckMotion.topFrame(
                progress: _session.progress,
                direction: _session.direction,
                viewport: size,
                geometry: geometry,
                offsetX: _session.offsetX,
              );
            } else {
              final double exit = PageDeckMotion.programmaticProgress(
                animationValue: widget.animation.value,
                status: widget.animation.status,
              );
              frame = PageDeckMotion.topFrame(
                progress: exit,
                direction: programmaticDirection,
                viewport: size,
                geometry: geometry,
                offsetX: programmaticDirection * size.width * exit,
              );
            }
            return _withHitShield(
              _buildTopVisual(context, frame: frame, child: page),
            );
          },
        );
      },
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
    final Color outlineColor = Theme.of(context).colorScheme.outlineVariant;
    final double radius = frame.cornerRadius;
    final BorderRadius borderRadius = BorderRadius.circular(radius);
    final double edgeAlpha =
        (PageDeckGeometry.edgeHighlightOpacity * frame.edgeHighlight).clamp(
          0.0,
          1.0,
        );
    return Transform.translate(
      offset: Offset(frame.offsetX, 0),
      child: Transform.scale(
        scale: frame.scale,
        child: ClipRRect(
          clipBehavior: radius > 0.01 ? Clip.antiAlias : Clip.none,
          borderRadius: borderRadius,
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: frame.edgeHighlight > 0.01
                ? BoxDecoration(
                    borderRadius: borderRadius,
                    border: Border.all(
                      color: outlineColor.withValues(alpha: edgeAlpha),
                      width: 1,
                    ),
                  )
                : const BoxDecoration(),
            child: child,
          ),
        ),
      ),
    );
  }
}

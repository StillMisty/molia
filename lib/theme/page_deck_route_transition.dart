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
/// 手势 / 落定时机收在 [PageDeckRouteSession]，本组件只做宿主适配：控制器、
/// 布局 / 物理像素进度与路由调用。手势钩子只在本共享实现内出现；动画帧只推动
/// Transform / ClipRRect 等轻量层，页面内容通过 `child` 复用，不触发布局。
library;

import 'dart:async';
import 'dart:ui' show clampDouble;

import 'package:flutter/services.dart' show PredictiveBackEvent, SwipeEdge;
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:motor/motor.dart';

import '../services/back_ownership.dart';
import '../services/predictive_back_claim.dart';
import 'motion_policy.dart';
import 'page_deck_motion.dart';
import 'page_deck_session.dart';

class PageDeckRouteTransition extends StatefulWidget {
  const PageDeckRouteTransition({
    super.key,
    required this.route,
    required this.animation,
    this.scope = PageDeckSurfaceScope.fullscreen,
    this.navigatorKey,
    this.sheetRoute,
    this.backgroundColor,
    required this.session,
    required this.child,
  });

  final PageRoute<dynamic> route;
  final Animation<double> animation;
  final PageDeckSurfaceScope scope;
  final GlobalKey<NavigatorState>? navigatorKey;
  final ModalRoute<dynamic>? sheetRoute;

  /// 弹层内层承载表面色；根栈为空（不额外铺底色）。
  final Color? backgroundColor;
  final PageDeckSession? session;
  final Widget child;

  @override
  State<PageDeckRouteTransition> createState() =>
      PageDeckRouteTransitionState();
}

/// 顶页过渡状态：当前路由的预测返回登记项与 [PageDeckRouteHost] 适配器。
///
/// 将当前路由的接管条件与动作登记到所属 [BackOwnership]，由登记表统一裁决
/// 唯一拥有者；本组件只处理控制器、布局与路由调用。
class PageDeckRouteTransitionState extends State<PageDeckRouteTransition>
    with TickerProviderStateMixin
    implements PageDeckRouteHost {
  /// 拖动期间传给 route 的动画值下界：避免 `secondaryAnimation` 在跟手到 1 时
  /// 变成 `isDismissed` 触发框架的 delegated 过渡回退分支。
  static const double _minFrameworkProgress = 0.0001;

  late final PageDeckSession _session;
  late final PageDeckRouteSession _machine;
  BackOwnership? _ownership;
  late final PredictiveBackClaim _claim = PredictiveBackClaim(
    canHandle: _canTakeGesture,
    navigator: widget.route.navigator,
    onStart: _claimStart,
    onUpdate: _claimUpdate,
    onCommit: _claimCommit,
    onCancel: _claimCancel,
    onInterrupted: _claimInterrupted,
  );
  late Listenable _visualListenable;
  late final SingleMotionController _progressMotion;
  late final SingleMotionController _commitMotion;

  BuildContext? _layoutContext;
  Size _viewportSize = Size.zero;

  @override
  void initState() {
    super.initState();
    _session = widget.session ?? PageDeckSession();
    _machine = PageDeckRouteSession(session: _session, host: this);
    _visualListenable = Listenable.merge(<Listenable>[
      widget.animation,
      _session.changes,
    ]);
    widget.animation.addListener(_handleRouteAnimationChanged);
    // 脱离应用根（独立挂载的组件 / 渲染用例）不参与全局预测返回归属；
    // 生产树始终由 BackOwnershipHost 提供作用域。
    _ownership = BackOwnershipScope.maybeOf(context);
    _ownership?.registerPredictiveClaim(_claim);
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
    _layoutContext = null;
    _ownership?.unregisterPredictiveClaim(_claim);
    widget.animation.removeListener(_handleRouteAnimationChanged);
    _machine.dispose();
    _progressMotion.dispose();
    _commitMotion.dispose();
    super.dispose();
  }

  // Begin PageDeckRouteHost.

  @override
  PageRoute<dynamic> get route => widget.route;

  @override
  bool get routeIsCurrent => widget.route.isCurrent;

  @override
  double get routeAnimationValue => widget.animation.value;

  @override
  void routeStartGesture({required double progress}) =>
      widget.route.handleStartBackGesture(progress: progress);

  @override
  void routeUpdateGesture({required double progress}) =>
      widget.route.handleUpdateBackGestureProgress(progress: progress);

  @override
  void routeCommitGesture() => widget.route.handleCommitBackGesture();

  @override
  void routeCancelGesture() => widget.route.handleCancelBackGesture();

  @override
  void stopMotion() {
    _progressMotion.stop(canceled: true);
    _commitMotion.stop(canceled: true);
  }

  @override
  void startSettle({
    required PageDeckPhase phase,
    required double fromProgress,
    required double velocity,
    required void Function() onSettled,
  }) {
    final MotionFuture future;
    switch (phase) {
      case PageDeckPhase.committing:
        _commitMotion
          ..stop(canceled: true)
          ..motion = const CurvedMotion(
            PageDeckGeometry.commitDuration,
            PageDeckGeometry.motionCurve,
          )
          ..value = fromProgress;
        future = _commitMotion.animateTo(1);
      case PageDeckPhase.canceling:
        _progressMotion
          ..stop(canceled: true)
          ..motion = SpringMotion(
            M3EMotion.expressiveSpatialDefault.toDescription(),
          )
          ..value = fromProgress;
        future = _progressMotion.animateTo(0, withVelocity: velocity);
      default:
        return;
    }
    unawaited(
      future.then<void>(
        (_) => onSettled(),
        onError: (Object _, StackTrace _) {},
      ),
    );
  }

  // End PageDeckRouteHost.

  bool _canTakeGesture() {
    final route = widget.route;
    if (!route.isCurrent || !route.popGestureEnabled) return false;
    if (widget.scope != PageDeckSurfaceScope.modal) return true;
    final canPopInner = widget.navigatorKey?.currentState?.canPop() ?? false;
    return canPopInner && (widget.sheetRoute?.isCurrent ?? true);
  }

  void _claimStart(PredictiveBackEvent backEvent) {
    // 视觉退场方向只由布局方向决定；swipeEdge 只决定进度 p 从哪一侧归一化。
    final bool fromRight = backEvent.swipeEdge == SwipeEdge.right;
    _machine.gestureStart(
      progress: _progressFromEvent(backEvent, fromRight: fromRight),
      frameworkProgress: _frameworkProgress(backEvent),
      direction: PageDeckMotion.visualDirection(Directionality.of(context)),
      fromRight: fromRight,
      reduceMotion: reduceMotionOf(context),
    );
  }

  void _claimUpdate(PredictiveBackEvent backEvent) {
    if (!_machine.isGesturing) return;
    _machine.gestureUpdate(
      progress: _progressFromEvent(backEvent, fromRight: _machine.fromRight),
      frameworkProgress: _frameworkProgress(backEvent),
      direction: PageDeckMotion.visualDirection(Directionality.of(context)),
      reduceMotion: reduceMotionOf(context),
    );
  }

  void _claimCommit() {
    if (!_machine.isGesturing) return;
    _machine.gestureCommit(reduceMotion: reduceMotionOf(context));
  }

  void _claimCancel() {
    if (!_machine.isGesturing) return;
    _machine.gestureCancel(reduceMotion: reduceMotionOf(context));
  }

  void _claimInterrupted() {}

  double _frameworkProgress(PredictiveBackEvent backEvent) =>
      clampDouble(1 - backEvent.progress, _minFrameworkProgress, 1);

  /// 跟手进度按 Android 传入的**物理像素**绝对触摸位置计算，并与路由区域在
  /// 屏幕上的物理左边界对齐（根栈 left=0，宽屏弹层 / 卡片内层由布局后的
  /// RenderBox 全局 left × dpr 得到）；不能用 `touch - startTouch`，也不要用
  /// 系统 progress（真机上手指停住时 progress 仍会缓慢增长）。
  ///
  /// 左边缘：`(touchX - physicalLeft) / physicalWidth`；
  /// 右边缘：`(physicalLeft + physicalWidth - touchX) / physicalWidth`。
  double _progressFromEvent(
    PredictiveBackEvent backEvent, {
    required bool fromRight,
  }) {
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
      fromRight: fromRight,
    );
  }

  void _handleCancelMotionTick() => _machine.motionTick(
    phase: PageDeckPhase.canceling,
    progress: _progressMotion.value,
  );

  void _handleCommitMotionTick() => _machine.motionTick(
    phase: PageDeckPhase.committing,
    progress: _commitMotion.value,
  );

  void _handleRouteAnimationChanged() => _machine.routeAnimationChanged();

  @override
  Widget build(BuildContext context) {
    final PageDeckGeometry geometry = widget.scope.geometry;
    final Widget content = widget.backgroundColor == null
        ? widget.child
        : ColoredBox(color: widget.backgroundColor!, child: widget.child);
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

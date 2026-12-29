/// Android 16 官方预测返回共享过渡引擎（ADR-0049）。
///
/// 根主题（`buildAppThemeData`）与弹层内层 Navigator（`modal_page_navigator.dart`）
/// 共用这里的 [PageDeckTransitionsBuilder]：
/// - 程序化 push / pop 交给官方 `FadeForwardsPageTransitionsBuilder`（450ms，
///   根栈默认底色，弹层内层传承载表面色避免闪 surface）；
/// - 预测返回由共享 detector + [PageDeckSession] 接管视觉，顶页 / 父页按 Android
///   官方 shared element 规格（ADR-0049）同帧联动，提交连续性不依赖被框架重置
///   的 `route.animation`。
///
/// 为什么需要共享会话：Flutter 在预测返回提交时先 `navigator.pop()` 再把路由
/// 控制器从 `upperBound` 重新 reverse，`route.animation` 会跳到 1；直接消费会
/// 出现松手瞬间顶页回跳。按 Navigator 共享的会话让提交 / 取消由自驱运动连续
/// 落定，直到路由销毁或取消动画完成才交还 FadeForwards 稳态。
///
/// 本文件放在 `lib/theme/` 而不是 `lib/widgets/`：`buildAppThemeData` 必须直接
/// 挂载 Android builder，放进 widgets 会让 theme 层反向依赖 widgets 层。
library;

import 'package:material_ui/material_ui.dart';

import 'motion_policy.dart';
import 'page_deck_motion.dart';
import 'page_deck_route_transition.dart';
import 'page_deck_session.dart';

export 'page_deck_route_transition.dart' show PageDeckRouteTransition;
export 'page_deck_session.dart';

/// 共享 Page Deck 页面过渡 builder。
///
/// 只覆盖 Android；其他平台继续沿用应用主题的默认 map（iOS Cupertino、
/// 桌面 Zoom）。弹层内层传入 [scope] = [PageDeckSurfaceScope.modal]、
/// [backGate] / [navigatorKey] / [sheetRoute] 与宿主表面色 [backgroundColor]。
class PageDeckTransitionsBuilder extends PageTransitionsBuilder {
  const PageDeckTransitionsBuilder({
    this.scope = PageDeckSurfaceScope.fullscreen,
    this.backGate,
    this.navigatorKey,
    this.sheetRoute,
    this.backgroundColor,
  });

  final PageDeckSurfaceScope scope;
  final PageDeckBackGate? backGate;
  final GlobalKey<NavigatorState>? navigatorKey;
  final ModalRoute<dynamic>? sheetRoute;

  /// 弹层内层承载表面色；根栈为空（沿用 FadeForwards 默认底色）。
  final Color? backgroundColor;

  PageDeckGeometry get geometry => switch (scope) {
    PageDeckSurfaceScope.fullscreen => PageDeckGeometry.fullscreen,
    PageDeckSurfaceScope.modal => PageDeckGeometry.modal,
  };

  PageDeckTransitionConfig get config => PageDeckTransitionConfig(
    scope: scope,
    backGate: backGate,
    navigatorKey: navigatorKey,
    sheetRoute: sheetRoute,
    backgroundColor: backgroundColor,
  );

  /// 与官方 FadeForwards 一致：450ms（`FadeForwardsPageTransitionsBuilder.kTransitionMilliseconds`）。
  @override
  Duration get transitionDuration => const Duration(
    milliseconds: FadeForwardsPageTransitionsBuilder.kTransitionMilliseconds,
  );

  @override
  Duration get reverseTransitionDuration => transitionDuration;

  @override
  DelegatedTransitionBuilder get delegatedTransition => _delegatedTransition;

  Widget _delegatedTransition(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    bool allowSnapshotting,
    Widget? child,
  ) {
    final route = ModalRoute.of(context);
    final navigator = route?.navigator ?? Navigator.maybeOf(context);
    final session = navigator == null
        ? null
        : PageDeckSessionRegistry.of(navigator);
    return _PageDeckDelegatedParentTransition(
      animation: animation,
      secondaryAnimation: secondaryAnimation,
      session: session,
      backgroundColor: backgroundColor,
      allowSnapshotting: allowSnapshotting,
      child: child ?? const SizedBox.shrink(),
    );
  }

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final navigator = route.navigator ?? Navigator.maybeOf(context);
    final session = navigator == null
        ? null
        : PageDeckSessionRegistry.of(navigator);
    final PageDeckTransitionConfig config = this.config;
    final Widget routeTransition = PageDeckRouteTransition(
      route: route,
      animation: animation,
      secondaryAnimation: secondaryAnimation,
      config: config,
      session: session,
      child: child,
    );
    // Material -> Material 压栈时框架不会走 route 级 delegatedTransition
    //（同一 mixin 的静态 delegate 被视为等价），本路由的 buildTransitions
    // 直接拿到真实的 secondaryAnimation；预测会话期间仅这里包一层父页视觉，
    // 程序化 push/pop 交给路由内的官方 FadeForwards 过渡，本层保持中性。
    return _PageDeckParentTransition(
      secondaryAnimation: secondaryAnimation,
      session: session,
      child: routeTransition,
    );
  }
}

/// 路由下方的父页层：仅预测会话期间覆盖父页视觉（scale 0.95 → 1 + 5% 主题
/// scrim）；程序化 push / pop 由路由内的官方 FadeForwards 过渡驱动，本层保持
/// 中性。
///
/// 不能铺任何全屏不透明底色（会盖住 Navigator 下层父页）；scrim 必须位于
/// 缩放之后的同一可视层内，只覆盖父页实际显示范围。弹层 / 卡片的承载表面兜底
/// 由 `ModalPageNavigatorShell` 在 Navigator 外层铺一次。
class _PageDeckParentTransition extends StatelessWidget {
  const _PageDeckParentTransition({
    required this.secondaryAnimation,
    required this.session,
    required this.child,
  });

  final Animation<double> secondaryAnimation;
  final PageDeckSession? session;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final PageDeckSession? activeSession = session;
    if (activeSession == null) return child;
    final Color scrim = Theme.of(context).colorScheme.scrim;
    return ListenableBuilder(
      listenable: activeSession.changes,
      child: child,
      builder: (context, child) {
        final TransitionRoute<dynamic>? owner = activeSession.owner;
        final bool sessionDrives =
            activeSession.isActive &&
            owner != null &&
            sharesPageDeckAnimationRoot(secondaryAnimation, owner.animation);
        final PageDeckParentFrame frame;
        if (reduceMotionOf(context) || !sessionDrives) {
          frame = PageDeckParentFrame.neutral;
        } else {
          final double progress =
              activeSession.phase == PageDeckPhase.committing
              ? PageDeckMotion.commitParentProgress(
                  startProgress: activeSession.progress,
                  commitFraction: activeSession.commitProgress,
                )
              : activeSession.progress;
          frame = PageDeckMotion.parentFrame(progress: progress);
        }
        final double scrimAlpha = frame.scrimOpacity.clamp(0.0, 1.0);
        return Transform.scale(
          scale: frame.scale,
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: scrimAlpha > 0.001
                ? BoxDecoration(color: scrim.withValues(alpha: scrimAlpha))
                : const BoxDecoration(),
            child: child,
          ),
        );
      },
    );
  }
}

/// 混合路由栈的 delegated parent 过渡：程序化阶段走官方 FadeForwards
/// delegatedTransition；预测阶段冻结 secondary 并交给 `_PageDeckParentTransition`。
class _PageDeckDelegatedParentTransition extends StatefulWidget {
  const _PageDeckDelegatedParentTransition({
    required this.animation,
    required this.secondaryAnimation,
    required this.session,
    required this.backgroundColor,
    required this.allowSnapshotting,
    required this.child,
  });

  final Animation<double> animation;
  final Animation<double> secondaryAnimation;
  final PageDeckSession? session;
  final Color? backgroundColor;
  final bool allowSnapshotting;
  final Widget child;

  @override
  State<_PageDeckDelegatedParentTransition> createState() =>
      _PageDeckDelegatedParentTransitionState();
}

class _PageDeckDelegatedParentTransitionState
    extends State<_PageDeckDelegatedParentTransition> {
  late final ProxyAnimation _fadeSecondary;

  @override
  void initState() {
    super.initState();
    _fadeSecondary = ProxyAnimation(widget.secondaryAnimation);
    widget.session?.changes.addListener(_handleSessionChanged);
    _syncFadeSecondary();
  }

  @override
  void didUpdateWidget(covariant _PageDeckDelegatedParentTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.session != widget.session) {
      oldWidget.session?.changes.removeListener(_handleSessionChanged);
      widget.session?.changes.addListener(_handleSessionChanged);
    }
    if (oldWidget.secondaryAnimation != widget.secondaryAnimation) {
      _syncFadeSecondary();
    }
  }

  @override
  void dispose() {
    widget.session?.changes.removeListener(_handleSessionChanged);
    super.dispose();
  }

  void _handleSessionChanged() {
    _syncFadeSecondary();
  }

  bool get _isDirectParent {
    final PageDeckSession? session = widget.session;
    final TransitionRoute<dynamic>? owner = session?.owner;
    return session != null &&
        session.isActive &&
        owner != null &&
        sharesPageDeckAnimationRoot(widget.secondaryAnimation, owner.animation);
  }

  void _syncFadeSecondary() {
    final Animation<double> parent = _isDirectParent
        ? kAlwaysDismissedAnimation
        : widget.secondaryAnimation;
    if (!identical(_fadeSecondary.parent, parent)) {
      _fadeSecondary.parent = parent;
    }
  }

  @override
  Widget build(BuildContext context) {
    final FadeForwardsPageTransitionsBuilder fadeForwards =
        FadeForwardsPageTransitionsBuilder(
          backgroundColor: widget.backgroundColor,
        );
    final DelegatedTransitionBuilder? delegate =
        fadeForwards.delegatedTransition;
    final Widget delegated = delegate != null
        ? delegate(
                context,
                widget.animation,
                reduceMotionOf(context)
                    ? kAlwaysDismissedAnimation
                    : _fadeSecondary,
                widget.allowSnapshotting,
                widget.child,
              ) ??
              widget.child
        : widget.child;
    return _PageDeckParentTransition(
      secondaryAnimation: widget.secondaryAnimation,
      session: widget.session,
      child: delegated,
    );
  }
}

/// 酷安式横滑预测返回共享过渡引擎（ADR-0050）。
///
/// 根主题（`buildAppThemeData`）与弹层内层 Navigator（`modal_page_navigator.dart`）
/// 共用这里的 [PageDeckTransitionsBuilder]：
/// - 预测返回与程序化 push / pop 共用同一横滑模型（顶页 1:1 满宽横滑 + 父页
///   25% 视差 / 0.5×(1−p) scrim），程序化时长 320ms；
/// - 提交 / 取消由共享 detector + [PageDeckSession] 驱动，不直接依赖被框架提交
///   重置的 `route.animation`，保留 PageDeck 已实现的提交连续性 / 归属仲裁 /
///   弹层语义 / 减弱动效 / 命中遮挡。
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

  /// 弹层内层承载表面色；根栈为空（沿用页面自身底色）。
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

  /// 程序化推入 / 返回时长约 320ms。
  @override
  Duration get transitionDuration => PageDeckGeometry.slideDuration;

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
    // 混合路由栈：真实 secondaryAnimation 在本层驱动父页横滑 / 视差 / 遮罩；
    // 预测期间同一父页层按共享会话 p 联动（内层 buildTransitions 拿到的是
    // 被代理的 dismissed secondary，自然保持中性，不会双重变换）。
    return _PageDeckParentTransition(
      secondaryAnimation: secondaryAnimation,
      session: session,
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
      config: config,
      session: session,
      child: child,
    );
    // Material -> Material 压栈时框架不会走 route 级 delegatedTransition
    //（同一 mixin 的静态 delegate 被视为等价），本路由的 buildTransitions
    // 直接拿到真实的 secondaryAnimation；父页层同时负责程序化横滑与预测联动。
    return _PageDeckParentTransition(
      secondaryAnimation: secondaryAnimation,
      session: session,
      child: routeTransition,
    );
  }
}

/// 路由下方的父页层：程序化 push / pop 用真实 `secondaryAnimation` 驱动
/// 25% 视差 + 0.5→0 主题 scrim；预测会话期间改由共享 [PageDeckSession] 的同一
/// 进度 p 驱动（父页不丢动画、不与程序化叠加）。
///
/// 不能铺任何全屏不透明底色（会盖住 Navigator 下层父页）；scrim 位于位移之后
/// 的同一可视层内，只覆盖父页实际显示范围。弹层 / 卡片的承载表面兜底由
/// `ModalPageNavigatorShell` 在 Navigator 外层铺一次。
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
    final Listenable listenable = activeSession == null
        ? secondaryAnimation
        : Listenable.merge(<Listenable>[
            secondaryAnimation,
            activeSession.changes,
          ]);
    final Color scrim = Theme.of(context).colorScheme.scrim;
    final int programmaticDirection = PageDeckMotion.visualDirection(
      Directionality.of(context),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final Size size = constraints.biggest;
        return ListenableBuilder(
          listenable: listenable,
          child: child,
          builder: (context, child) {
            final PageDeckParentFrame frame;
            if (reduceMotionOf(context)) {
              frame = PageDeckParentFrame.neutral;
            } else {
              final TransitionRoute<dynamic>? owner = activeSession?.owner;
              final bool sessionDrives =
                  activeSession != null &&
                  activeSession.isActive &&
                  owner != null &&
                  sharesPageDeckAnimationRoot(
                    secondaryAnimation,
                    owner.animation,
                  );
              final double progress = sessionDrives
                  ? activeSession.progress
                  : PageDeckMotion.programmaticProgress(
                      animationValue: secondaryAnimation.value,
                    );
              final int direction = sessionDrives
                  ? activeSession.direction
                  : programmaticDirection;
              frame = PageDeckMotion.parentFrame(
                progress: progress,
                direction: direction,
                viewport: size,
              );
            }
            final double scrimAlpha = frame.scrimOpacity.clamp(0.0, 1.0);
            return Transform.translate(
              offset: Offset(frame.offsetX, 0),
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
      },
    );
  }
}

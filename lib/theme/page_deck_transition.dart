/// Page Deck 纵深导航共享过渡引擎（ADR-0048）。
///
/// 根主题（`buildAppThemeData`）与弹层内层 Navigator（`modal_page_navigator.dart`）
/// 共用这里的 [PageDeckTransitionsBuilder]：Android 页面过渡、预测返回手势
/// detector、共享手势会话与 delegated parent 过渡都收在一处。
///
/// 为什么需要共享会话而不是直接读 `route.animation`：Flutter 在预测返回提交时
/// 会先 `navigator.pop()` 再把路由控制器从 `upperBound` 重新 reverse，
/// `route.animation` 会在松手瞬间跳到 1；父页的 `secondaryAnimation` 跟着跳，
/// 直接消费就会出现「提交瞬间顶页跳回、父页闪一下」。这里由 detector 把
/// 进度 / 位移 / 速度写进按 Navigator 共享的 [PageDeckSession]，顶页与父页
/// 同帧读同一份会话；提交 / 取消的落定由路由自己的 motor 弹簧驱动，直到框架
/// 动画完成或路由销毁才交还会话。
///
/// 本文件放在 `lib/theme/` 而不是 `lib/widgets/`：`buildAppThemeData` 必须直接
/// 挂载 Android builder，放进 widgets 会让 theme 层反向依赖 widgets 层。
library;

import 'package:material_3_expressive/material_3_expressive.dart';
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

  /// 弹层内层承载表面色；根栈为空（不额外铺底色）。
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

  /// 程序化推进时长取 M3E medium3（350ms）。
  @override
  Duration get transitionDuration => M3EMotion.medium3;

  /// 程序化返回时长取 M3E medium2（300ms）。
  @override
  Duration get reverseTransitionDuration => M3EMotion.medium2;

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
    // 直接拿到真实的 secondaryAnimation；这里先包父页层，混合路由栈再经
    // delegatedTransition 覆盖（此时这里的 secondaryAnimation 是被代理的
    // dismissed 动画，父页层自然退化为无效果，不会双重缩放）。
    return _PageDeckParentTransition(
      secondaryAnimation: secondaryAnimation,
      session: session,
      child: routeTransition,
    );
  }
}

/// 路由下方的父页层：普通 push/pop 由 `secondaryAnimation` 驱动，预测返回
/// 跟手与提交/取消期间切换到同一份 [PageDeckSession]（按动画根身份确认当前
/// 路由正是本页的上一层，避免祖父页跟着动）。
///
/// 这里不能铺任何全屏不透明底色：本层同样包在顶页路由外面，一旦不透明就会
/// 把 Navigator 下层的父页整个盖住。父页的 scrim 必须放在位移 / 缩放之后的
/// 同一可视层内，随父页一起缩到 0.94，不能压到父页范围以外的其他层。
/// 弹层 / 卡片的承载表面兜底由 `ModalPageNavigatorShell` 在 Navigator 外层
/// 铺一次。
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
    final Color scrim = Theme.of(context).colorScheme.scrim;
    final int direction = PageDeckMotion.directionOf(
      Directionality.of(context),
    );
    final PageDeckSession? activeSession = session;
    final Listenable listenable = activeSession == null
        ? secondaryAnimation
        : Listenable.merge(<Listenable>[
            secondaryAnimation,
            activeSession.changes,
          ]);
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
                  _sharesAnimationRoot(secondaryAnimation, owner.animation);
              if (sessionDrives) {
                frame = PageDeckMotion.parentFrame(
                  progress: activeSession.progress,
                  direction: activeSession.direction,
                  viewport: size,
                );
              } else {
                final double exit = PageDeckMotion.programmaticProgress(
                  animationValue: secondaryAnimation.value,
                  status: secondaryAnimation.status,
                );
                frame = PageDeckMotion.parentFrame(
                  progress: exit,
                  direction: direction,
                  viewport: size,
                );
              }
            }
            final double scrimAlpha = frame.scrimOpacity.clamp(0.0, 1.0);
            return Transform.translate(
              offset: Offset(frame.offsetX, frame.offsetY),
              child: Transform.scale(
                scale: frame.scale,
                child: DecoratedBox(
                  position: DecorationPosition.foreground,
                  decoration: scrimAlpha > 0.001
                      ? BoxDecoration(
                          color: scrim.withValues(alpha: scrimAlpha),
                        )
                      : const BoxDecoration(),
                  child: child,
                ),
              ),
            );
          },
        );
      },
    );
  }
}

/// 顺着 `ProxyAnimation` / `CurvedAnimation` / `TrainHoppingAnimation` 找到驱动
/// 动画的控制器身份：父页的 `secondaryAnimation` 与顶页 `route.animation`
/// 最终都指向同一个 `AnimationController`。
Animation<double>? _animationRoot(Animation<double>? animation) {
  var current = animation;
  for (var i = 0; i < 32 && current != null; i++) {
    if (current is ProxyAnimation) {
      current = current.parent;
      continue;
    }
    if (current is CurvedAnimation) {
      current = current.parent;
      continue;
    }
    if (current is TrainHoppingAnimation) {
      current = current.currentTrain;
      continue;
    }
    return current;
  }
  return current;
}

bool _sharesAnimationRoot(Animation<double> a, Animation<double>? b) {
  final rootA = _animationRoot(a);
  final rootB = _animationRoot(b);
  return rootA != null && identical(rootA, rootB);
}

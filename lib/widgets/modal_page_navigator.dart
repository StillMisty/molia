/// 页面型弹层的内部 Navigator 壳：首屏 + 子页共用一套返回 / 预测返回语义。
///
/// `ResponsiveNavigation.showPageModal` 只承载一个页面；页面内再 push 子页时，
/// 如果直接落在根 Navigator 上，会变成「弹层上再压全屏页」，返回栈和手势都
/// 不连贯。这里在弹层内部再挂一层 Navigator，子页 push 到最近的 Navigator，
/// 与设置弹层的子页切换保持一致。
library;

import 'dart:async';

import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../services/back_ownership.dart';
import '../theme/page_deck_transition.dart';
import 'responsive.dart';
import 'adaptive_layout.dart';
import 'app_sheet.dart';
import 'm3e_page_route.dart';

/// 打开带内部 Navigator 的页面型弹层。
///
/// [initialPageBuilder] 拿到的是弹层内部 Navigator 的首屏；子页用
/// `openSettingsSubPage`（或直接 push `M3EPageRoute`）推到同一个 Navigator。
Future<T?> showPageModalWithNavigator<T>({
  required BuildContext context,
  required Widget Function(
    BuildContext context,
    M3EBottomSheetScrollController? scrollController,
  )
  initialPageBuilder,
  double? maxWidth,
  double heightFactor = 0.86,
  bool barrierDismissible = true,
  bool showDragHandle = true,
}) {
  final navigatorKey = GlobalKey<NavigatorState>();
  final backCoordinator = ModalNavigatorBackCoordinator();
  return ResponsiveNavigation.showPageModal<T>(
    context: context,
    maxWidth: maxWidth,
    heightFactor: heightFactor,
    barrierDismissible: barrierDismissible,
    showDragHandle: showDragHandle,
    sheetThemeBuilder: (base) =>
        ModalPageNavigatorSheetTheme(base, backCoordinator),
    canPreviewDismiss: () => !(navigatorKey.currentState?.canPop() ?? false),
    onDismissRequest: () async {
      // 预测返回提交：由手势归属决定收谁。子页手势返回 false，内层路由
      // 自己 pop；若这里也 pop 会一次手势退两级。
      if (backCoordinator.predictiveBackActive) {
        return backCoordinator.sheetShrinksOnPredictiveBack;
      }
      // 普通返回 / 下滑 / 遮罩：先退子页，再允许关弹层。
      final navigator = navigatorKey.currentState;
      if (navigator != null && navigator.canPop()) {
        unawaited(navigator.maybePop());
        return false;
      }
      return true;
    },
    child: ModalPageNavigatorShell(
      navigatorKey: navigatorKey,
      backCoordinator: backCoordinator,
      initialPageBuilder: initialPageBuilder,
    ),
  );
}

/// 弹层预测返回的手势归属状态。
///
/// 为什么需要：框架把同一次手势派发给**所有**返回 true 的观察者，而
/// `Route.isCurrent` 只看自己那个 Navigator——弹层开着时，内层子页在它自己的
/// Navigator 里依然是 current。若不做归属判定，M3E 弹层宿主（负责 sheet 收缩）
/// 与内层子页（负责页面退场）会同时预览、提交时一次手势退两级。
///
/// 状态只在每次手势开始时由 [beginPredictiveBack] 固定：
/// - [sheetShrinksOnPredictiveBack]：子页手势为 false（弹层缩放归零，只显示
///   页面过渡）；首屏手势为 true（弹层正常收缩）。值保持到下一次手势开始，
///   避免子页 pop 后弹层缩放突然跳变。
/// - [predictiveBackActive]：内层路由真的接管了本次手势，dismiss guard 据此
///   让行；[endPredictiveBack] 清除，重置时机（微任务）由 `BackOwnership`
///   的手势观测通知统一持有。
class ModalNavigatorBackCoordinator {
  bool get predictiveBackActive => _predictiveBackActive;
  bool get sheetShrinksOnPredictiveBack => _sheetShrinksOnPredictiveBack;

  bool _predictiveBackActive = false;
  bool _sheetShrinksOnPredictiveBack = true;

  /// 预测返回手势开始：记录本次手势的归属。
  ///
  /// [canPopInnerRoute] 决定弹层是否跟手收缩；[handledByInnerRoute] 表示
  /// 内层路由接管了本次手势。没接管时保持 active 原值，避免同一次手势的
  /// 多个观察者按注册顺序互相覆盖。
  void beginPredictiveBack({
    required bool canPopInnerRoute,
    bool handledByInnerRoute = false,
  }) {
    _sheetShrinksOnPredictiveBack = !canPopInnerRoute;
    if (handledByInnerRoute) {
      _predictiveBackActive = true;
    }
  }

  /// 整轮提交 / 取消分发结束后清除归属（由 `BackOwnership` 微任务回调）。
  void endPredictiveBack() {
    _predictiveBackActive = false;
  }
}

/// 弹层内层 Navigator：首屏由 [initialPageBuilder] 构建，子页 push 到同一层。
///
/// 返回处理按宿主形态分叉：
/// - 小屏（M3E 底部弹层）：普通返回走宿主 dismiss guard（见
///   [showPageModalWithNavigator]）「先退子页、再关弹层」；预测返回由共享
///   [PageDeckTransitionsBuilder] 的 Android 过渡按手势归属分派——首屏归弹层
///   宿主（收缩），子页归内层路由（Page Deck 页面过渡）。
/// - 大屏（居中对话框）：没有宿主 guard，由 [NavigatorPopHandler] 转发系统
///   返回——先退子页，回到首屏后对话框正常关闭。
class ModalPageNavigatorShell extends StatefulWidget {
  const ModalPageNavigatorShell({
    super.key,
    required this.navigatorKey,
    required this.backCoordinator,
    required this.initialPageBuilder,
  });

  /// 弹层宿主与 dismiss guard 共享的内部导航 key。
  final GlobalKey<NavigatorState> navigatorKey;

  /// 弹层预测返回的手势归属。
  final ModalNavigatorBackCoordinator backCoordinator;

  /// 首屏构建器；[scrollController] 是弹层宿主下发的滚动控制器（没有则为空）。
  final Widget Function(
    BuildContext context,
    M3EBottomSheetScrollController? scrollController,
  )
  initialPageBuilder;

  @override
  State<ModalPageNavigatorShell> createState() =>
      _ModalPageNavigatorShellState();
}

class _ModalPageNavigatorShellState extends State<ModalPageNavigatorShell> {
  /// 弹层宿主下发的滚动控制器：首屏滚动视图必须显式挂它，才能保留
  /// 「列表滚到顶继续下滑 = 收缩/关闭弹层」的联动。
  ///
  /// 为什么不能靠 PrimaryScrollController 自动继承：本壳内部还有一层
  /// Navigator，Flutter 的 ModalRoute 会给每条路由装一个自己的
  /// PrimaryScrollController，会把弹层的控制器遮蔽掉（弹层拖拽随之失效）。
  M3EBottomSheetScrollController? _sheetScrollController;
  BackOwnership? _ownership;
  BackGestureObserver? _backObserver;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sheetScrollController = M3EBottomSheet.scrollControllerOf(context);
    if (_backObserver == null) {
      _ownership = BackOwnership.of(context);
      _backObserver = BackGestureObserver(
        onStart: (event, owner) {
          final inner = widget.navigatorKey.currentState;
          final canPopInner = inner?.canPop() ?? false;
          final handled = owner != null && identical(owner.navigator, inner);
          widget.backCoordinator.beginPredictiveBack(
            canPopInnerRoute: canPopInner,
            handledByInnerRoute: handled,
          );
        },
        onEnd: widget.backCoordinator.endPredictiveBack,
      );
      _ownership!.addGestureObserver(_backObserver!);
    }
  }

  @override
  void dispose() {
    final observer = _backObserver;
    if (observer != null) _ownership?.removeGestureObserver(observer);
    super.dispose();
  }

  /// 内层页面过渡的承载表面色：与弹层 / 宽屏卡片一致，不能闪默认
  /// `ColorScheme.surface`（移动端底部弹层容器色与 surface 不同）。
  Color _modalSurfaceColor(BuildContext context) {
    final theme = M3ETheme.of(context);
    if (context.isLargeScreen) return theme.colorScheme.surface;
    return theme.bottomSheetTheme.containerColor(theme.colorScheme);
  }

  /// 内层 Navigator 的 Android 过渡复用共享 Page Deck builder，并带上弹层
  /// 作用域：手势归属闸门（内层能 pop + 弹层路由仍 isCurrent）、宿主表面色、
  /// 较小最大圆角；其他平台继续沿用基准主题的默认 builder。
  ThemeData _innerTransitionTheme(
    BuildContext context,
    ModalRoute<dynamic>? sheetRoute,
    Color surfaceColor,
  ) {
    final base = Theme.of(context);
    return base.copyWith(
      pageTransitionsTheme: PageTransitionsTheme(
        builders: <TargetPlatform, PageTransitionsBuilder>{
          ...base.pageTransitionsTheme.builders,
          TargetPlatform.android: PageDeckTransitionsBuilder(
            scope: PageDeckSurfaceScope.modal,
            navigatorKey: widget.navigatorKey,
            sheetRoute: sheetRoute,
            backgroundColor: surfaceColor,
          ),
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // 依赖弹层路由的 isCurrent：根导航器上再压 dialog 时，内层子页必须让出
    // 预测返回（否则会退子页而 dialog 留下）。
    final sheetRoute = ModalRoute.of(context);
    final navigator = Navigator(
      key: widget.navigatorKey,
      onGenerateRoute: (settings) => M3EPageRoute<void>(
        settings: settings,
        builder: (context) =>
            widget.initialPageBuilder(context, _sheetScrollController),
      ),
    );
    // 弹层内的承载表面只在整层 Navigator 外兜底一次；每条路由的 Page Deck
    // 过渡包装保持透明，避免顶页平移 / 缩小时把弹层内父页整个盖住。
    final surfaceColor = _modalSurfaceColor(context);
    final clippedNavigator = ClipRect(
      child: ColoredBox(color: surfaceColor, child: navigator),
    );
    final outerChrome = ModalChromeScope.read(context);
    final themed = ModalChromeScope(
      nested: outerChrome?.nested ?? false,
      innerCanPop: () => widget.navigatorKey.currentState?.canPop() ?? false,
      popCurrentLayer: () async {
        final navigator = widget.navigatorKey.currentState;
        if (navigator != null && navigator.canPop()) {
          await navigator.maybePop();
          return;
        }
        if (outerChrome != null) {
          await outerChrome.popCurrentLayer();
          return;
        }
        final root = Navigator.maybeOf(context);
        if (root != null) await root.maybePop();
      },
      child: Theme(
        data: _innerTransitionTheme(context, sheetRoute, surfaceColor),
        child: AdaptiveLayoutScope.local(child: clippedNavigator),
      ),
    );
    if (!context.isLargeScreen) {
      return themed;
    }
    return NavigatorPopHandler(
      onPopWithResult: (_) => widget.navigatorKey.currentState?.maybePop(),
      child: themed,
    );
  }
}

/// 动态调整弹层预测缩放：子页手势时宿主仍收到手势，但视觉上不缩放，
/// 只展示内层路由的页面过渡；首屏手势恢复 M3E 的原生 sheet 收缩。
class ModalPageNavigatorSheetTheme extends M3EBottomSheetTheme {
  ModalPageNavigatorSheetTheme(M3EBottomSheetTheme base, this._backCoordinator)
    : super(
        maxWidth: base.maxWidth,
        topCornerRadius: base.topCornerRadius,
        handleWidth: base.handleWidth,
        handleHeight: base.handleHeight,
        handleCornerRadius: base.handleCornerRadius,
        handleVerticalPadding: base.handleVerticalPadding,
        handleOpacity: base.handleOpacity,
        scrimOpacity: base.scrimOpacity,
        dismissVelocity: base.dismissVelocity,
        wideBreakpoint: base.wideBreakpoint,
        compactTopMargin: base.compactTopMargin,
        wideTopMargin: base.wideTopMargin,
        wideSideMargin: base.wideSideMargin,
        bottomCornerRadius: base.bottomCornerRadius,
        modalElevation: base.modalElevation,
        standardElevation: base.standardElevation,
        initialHeightFraction: base.initialHeightFraction,
        dismissThresholdFraction: base.dismissThresholdFraction,
        handleCyclesToClose: base.handleCyclesToClose,
        fullScreenHeaderHeight: base.fullScreenHeaderHeight,
        enterSpring: base.enterSpring,
        settleSpring: base.settleSpring,
        layoutSpring: base.layoutSpring,
        scrimSpring: base.scrimSpring,
        predictiveBackShrinkX: base.predictiveBackShrinkX,
        predictiveBackShrinkY: base.predictiveBackShrinkY,
        adaptiveSideSheetBreakpoint: base.adaptiveSideSheetBreakpoint,
        colors: base.colors,
        dragHandle: base.dragHandle,
      );

  final ModalNavigatorBackCoordinator _backCoordinator;

  @override
  double get predictiveBackShrinkX =>
      _backCoordinator.sheetShrinksOnPredictiveBack
      ? super.predictiveBackShrinkX
      : 0;

  @override
  double get predictiveBackShrinkY =>
      _backCoordinator.sheetShrinksOnPredictiveBack
      ? super.predictiveBackShrinkY
      : 0;
}

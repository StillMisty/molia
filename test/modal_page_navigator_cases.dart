import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:molia/theme/app_theme.dart';
import 'package:molia/widgets/app_sheet.dart';
import 'package:molia/widgets/m3e_page_route.dart';
import 'package:molia/widgets/modal_page_navigator.dart';

void main() {
  group('ModalNavigatorBackCoordinator', () {
    test('默认：弹层保持收缩，预测返回未激活', () {
      final coordinator = ModalNavigatorBackCoordinator();

      expect(coordinator.sheetShrinksOnPredictiveBack, isTrue);
      expect(coordinator.predictiveBackActive, isFalse);
    });

    test('子页手势：弹层不收缩，接管后激活', () {
      final coordinator = ModalNavigatorBackCoordinator();

      coordinator.beginPredictiveBack(
        canPopInnerRoute: true,
        handledByInnerRoute: true,
      );

      expect(coordinator.sheetShrinksOnPredictiveBack, isFalse);
      expect(coordinator.predictiveBackActive, isTrue);
    });

    test('首屏手势：弹层收缩，不由内层路由接管', () {
      final coordinator = ModalNavigatorBackCoordinator();

      coordinator.beginPredictiveBack(canPopInnerRoute: false);

      expect(coordinator.sheetShrinksOnPredictiveBack, isTrue);
      expect(coordinator.predictiveBackActive, isFalse);
    });

    test('弹层上方还有表面：缩放归零但内层不接管（active 保持 false）', () {
      final coordinator = ModalNavigatorBackCoordinator();

      coordinator.beginPredictiveBack(canPopInnerRoute: true);

      expect(
        coordinator.sheetShrinksOnPredictiveBack,
        isFalse,
        reason: '内层能 pop 时缩放归属仍是子页，避免上层表面手势带出 sheet 收缩',
      );
      expect(coordinator.predictiveBackActive, isFalse);
    });

    test('end 在整轮分发后才重置 active，收缩归属保留到下一次手势', () {
      fakeAsync((async) {
        final coordinator = ModalNavigatorBackCoordinator();
        coordinator.beginPredictiveBack(
          canPopInnerRoute: true,
          handledByInnerRoute: true,
        );

        coordinator.endPredictiveBack();

        expect(
          coordinator.predictiveBackActive,
          isTrue,
          reason: '提交期间 observer 注册顺序不保证，guard 仍需读到本次归属',
        );
        expect(coordinator.sheetShrinksOnPredictiveBack, isFalse);

        async.flushMicrotasks();

        expect(coordinator.predictiveBackActive, isFalse);
        expect(
          coordinator.sheetShrinksOnPredictiveBack,
          isFalse,
          reason: '子页 pop 后弹层不得突然跳回收缩态',
        );
      });
    });

    test('下一次首屏手势重新固定收缩归属', () {
      fakeAsync((async) {
        final coordinator = ModalNavigatorBackCoordinator();
        coordinator.beginPredictiveBack(
          canPopInnerRoute: true,
          handledByInnerRoute: true,
        );
        coordinator.endPredictiveBack();
        async.flushMicrotasks();

        coordinator.beginPredictiveBack(canPopInnerRoute: false);

        expect(coordinator.sheetShrinksOnPredictiveBack, isTrue);
        expect(coordinator.predictiveBackActive, isFalse);
      });
    });
  });

  testWidgets('弹层主题：子页手势预测缩放归零，首屏恢复原生收缩', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final theme = buildAppThemeData(
      ColorScheme.fromSeed(seedColor: const Color(0xFF2196F3)),
    );
    late M3EBottomSheetTheme base;
    await tester.pumpWidget(
      M3EMaterialApp(
        data: buildM3EThemeData(theme),
        theme: theme,
        darkTheme: theme,
        home: Builder(
          builder: (context) {
            base = M3ETheme.of(context).bottomSheetTheme;
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    final coordinator = ModalNavigatorBackCoordinator();
    final sheetTheme = ModalPageNavigatorSheetTheme(base, coordinator);
    expect(sheetTheme.predictiveBackShrinkX, base.predictiveBackShrinkX);
    expect(sheetTheme.predictiveBackShrinkY, base.predictiveBackShrinkY);

    coordinator.beginPredictiveBack(
      canPopInnerRoute: true,
      handledByInnerRoute: true,
    );
    expect(sheetTheme.predictiveBackShrinkX, 0);
    expect(sheetTheme.predictiveBackShrinkY, 0);

    coordinator.beginPredictiveBack(canPopInnerRoute: false);
    expect(sheetTheme.predictiveBackShrinkX, base.predictiveBackShrinkX);
    expect(sheetTheme.predictiveBackShrinkY, base.predictiveBackShrinkY);
  });

  for (final (width, wide) in const [(390.0, false), (1000.0, true)]) {
    testWidgets('弹层内子页：预测返回驱动内层路由、弹层缩放归零，提交只退子页'
        '（${wide ? '宽屏卡片' : '移动'}）', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = Size(width, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final theme = buildAppThemeData(
        ColorScheme.fromSeed(seedColor: const Color(0xFF2196F3)),
      );
      final rootNavigator = GlobalKey<NavigatorState>();
      final innerNavigator = GlobalKey<NavigatorState>();
      final coordinator = ModalNavigatorBackCoordinator();
      late ModalRoute<dynamic> subPageRoute;

      await tester.pumpWidget(
        M3EMaterialApp(
          data: buildM3EThemeData(theme),
          theme: theme,
          darkTheme: theme,
          navigatorKey: rootNavigator,
          home: const Scaffold(body: Text('home')),
        ),
      );

      rootNavigator.currentState!.push(
        _TestSheetRoute(
          child: ModalPageNavigatorShell(
            navigatorKey: innerNavigator,
            backCoordinator: coordinator,
            initialPageBuilder: (context, _) => const Text('sheet first'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      innerNavigator.currentState!.push(
        M3EPageRoute<void>(
          builder: (context) {
            subPageRoute = ModalRoute.of(context)!;
            return const Text('sheet second');
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(
        subPageRoute.transitionDuration,
        const Duration(milliseconds: 320),
        reason: '弹层内子页程序化推进复用酷安式横滑 320ms',
      );
      expect(
        subPageRoute.reverseTransitionDuration,
        const Duration(milliseconds: 320),
      );

      await _sendBackGesture(
        tester,
        'startBackGesture',
        const <String, dynamic>{
          'touchOffset': <double>[5.0, 300.0],
          'progress': 0.0,
          'swipeEdge': 0,
        },
      );
      expect(innerNavigator.currentState!.userGestureInProgress, isTrue);
      expect(coordinator.predictiveBackActive, isTrue);
      expect(
        coordinator.sheetShrinksOnPredictiveBack,
        isFalse,
        reason: '子页手势期间弹层 predictiveBackShrinkX/Y 归 0，只退内层页面',
      );

      await _sendBackGesture(
        tester,
        'updateBackGestureProgress',
        const <String, dynamic>{
          'x': 100.0,
          'y': 300.0,
          'progress': 0.35,
          'swipeEdge': 0,
        },
      );
      expect(subPageRoute.animation!.value, closeTo(0.65, 0.001));
      final clip = tester.widget<ClipRRect>(
        find
            .ancestor(
              of: find.text('sheet second'),
              matching: find.byType(ClipRRect),
            )
            .first,
      );
      expect(clip.clipBehavior, Clip.antiAlias);
      expect(
        clip.borderRadius,
        BorderRadius.circular(M3EShapes.large),
        reason: '弹层内子页恒定裁剪在较小作用域圆角上限内（裁在宿主表面内）',
      );

      await _sendBackGesture(tester, 'commitBackGesture');
      await tester.pumpAndSettle();

      expect(find.text('sheet second'), findsNothing);
      expect(find.text('sheet first'), findsOneWidget);
      expect(rootNavigator.currentState!.canPop(), isTrue, reason: '弹层本身保留');
      expect(coordinator.predictiveBackActive, isFalse);
    });
  }

  testWidgets('弹层上方还有表面：内层手势让位，不预览也不退子页', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final theme = buildAppThemeData(
      ColorScheme.fromSeed(seedColor: const Color(0xFF2196F3)),
    );
    final rootNavigator = GlobalKey<NavigatorState>();
    final innerNavigator = GlobalKey<NavigatorState>();
    final coordinator = ModalNavigatorBackCoordinator();
    late ModalRoute<dynamic> subPageRoute;
    await tester.pumpWidget(
      M3EMaterialApp(
        data: buildM3EThemeData(theme),
        theme: theme,
        darkTheme: theme,
        navigatorKey: rootNavigator,
        home: const Scaffold(body: Text('home')),
      ),
    );
    rootNavigator.currentState!.push(
      _TestSheetRoute(
        child: ModalPageNavigatorShell(
          navigatorKey: innerNavigator,
          backCoordinator: coordinator,
          initialPageBuilder: (context, _) => const Text('sheet first'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    innerNavigator.currentState!.push(
      M3EPageRoute<void>(
        builder: (context) {
          subPageRoute = ModalRoute.of(context)!;
          return const Text('sheet second');
        },
      ),
    );
    await tester.pumpAndSettle();
    rootNavigator.currentState!.push(
      _TestSheetRoute(child: const Center(child: Text('top surface'))),
    );
    await tester.pumpAndSettle();

    await _sendBackGesture(tester, 'startBackGesture', const <String, dynamic>{
      'touchOffset': <double>[5.0, 300.0],
      'progress': 0.0,
      'swipeEdge': 0,
    });
    await _sendBackGesture(
      tester,
      'updateBackGestureProgress',
      const <String, dynamic>{
        'touchOffset': <double>[150.0, 300.0],
        'progress': 0.4,
        'swipeEdge': 0,
      },
    );
    expect(coordinator.predictiveBackActive, isFalse);
    expect(coordinator.sheetShrinksOnPredictiveBack, isFalse);
    expect(subPageRoute.animation!.value, 1.0);
    expect(innerNavigator.currentState!.userGestureInProgress, isFalse);
    await _sendBackGesture(tester, 'cancelBackGesture');
    await tester.pumpAndSettle();
    expect(find.text('sheet second'), findsOneWidget);
    expect(find.text('top surface'), findsOneWidget);
  });

  for (final (width, wide) in const [(390.0, false), (1000.0, true)]) {
    testWidgets('子页过渡底色跟随弹层 / 卡片表面（${wide ? '宽屏' : '移动'}）', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = Size(width, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final theme = buildAppThemeData(
        ColorScheme.fromSeed(seedColor: const Color(0xFF2196F3)),
      );
      final rootNavigator = GlobalKey<NavigatorState>();
      final innerNavigator = GlobalKey<NavigatorState>();
      final coordinator = ModalNavigatorBackCoordinator();

      await tester.pumpWidget(
        M3EMaterialApp(
          data: buildM3EThemeData(theme),
          theme: theme,
          darkTheme: theme,
          navigatorKey: rootNavigator,
          home: const Scaffold(body: Text('home')),
        ),
      );
      final m3e = M3ETheme.of(tester.element(find.text('home')));
      final expected = wide
          ? m3e.colorScheme.surface
          : m3e.bottomSheetTheme.containerColor(m3e.colorScheme);
      if (!wide) {
        expect(
          expected,
          isNot(m3e.colorScheme.surface),
          reason: '移动端弹层底色必须与过渡默认 surface 不同，测试才有区分力',
        );
      }

      rootNavigator.currentState!.push(
        _TestSheetRoute(
          child: ModalPageNavigatorShell(
            navigatorKey: innerNavigator,
            backCoordinator: coordinator,
            initialPageBuilder: (context, _) => const AppSheetPage(
              title: '设置',
              child: Center(child: Text('设置正文')),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      innerNavigator.currentState!.push(
        M3EPageRoute<void>(
          builder: (_) => const AppSheetPage(
            title: '外观',
            child: Center(child: Text('子页正文')),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));

      final colors = tester
          .widgetList<ColoredBox>(
            find.ancestor(
              of: find.text('设置正文'),
              matching: find.byType(ColoredBox),
            ),
          )
          .map((box) => box.color)
          .toList();
      expect(
        colors,
        contains(expected),
        reason: '子页切换的过渡背景必须等于宿主表面色，不能闪出主题默认 surface',
      );
      if (!wide) {
        expect(
          colors,
          isNot(contains(m3e.colorScheme.surface)),
          reason: '移动端底部弹层不能出现 surface 过渡底',
        );
      }
      await tester.pumpAndSettle();
    });
  }

  testWidgets('弹层内子页：真实 DPR 物理 touchOffset 与非零左边界对齐', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    // 真机同口径：物理 1272×2800、dpr 3.5 → 逻辑约 363.43×800。
    tester.view.physicalSize = const Size(1272, 2800);
    tester.view.devicePixelRatio = 3.5;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final theme = buildAppThemeData(
      ColorScheme.fromSeed(seedColor: const Color(0xFF2196F3)),
    );
    final rootNavigator = GlobalKey<NavigatorState>();
    final innerNavigator = GlobalKey<NavigatorState>();
    final coordinator = ModalNavigatorBackCoordinator();
    await tester.pumpWidget(
      M3EMaterialApp(
        data: buildM3EThemeData(theme),
        theme: theme,
        darkTheme: theme,
        navigatorKey: rootNavigator,
        home: const Scaffold(body: SizedBox.expand()),
      ),
    );
    const logicalLeft = 50.0;
    const logicalWidth = 1272 / 3.5 - logicalLeft;
    const physicalLeft = logicalLeft * 3.5; // 175
    const physicalWidth = logicalWidth * 3.5; // 1097
    rootNavigator.currentState!.push(
      _TestSheetRoute(
        child: Padding(
          padding: const EdgeInsets.only(left: logicalLeft, top: 20),
          child: ModalPageNavigatorShell(
            navigatorKey: innerNavigator,
            backCoordinator: coordinator,
            initialPageBuilder: (context, _) => const ColoredBox(
              key: Key('modalParentPage'),
              color: Color(0xFFD00000),
              child: SizedBox.expand(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    innerNavigator.currentState!.push(
      M3EPageRoute<void>(
        builder: (_) => const ColoredBox(
          key: Key('modalSubPage'),
          color: Color(0xFF0000D0),
          child: SizedBox.expand(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await _sendBackGesture(tester, 'startBackGesture', const <String, dynamic>{
      'touchOffset': <double>[180.0, 1400.0],
      'progress': 0.0,
      'swipeEdge': 0,
    });
    await _sendBackGesture(
      tester,
      'updateBackGestureProgress',
      const <String, dynamic>{
        'touchOffset': <double>[physicalLeft + physicalWidth * 0.5, 1400.0],
        'progress': 0.5,
        'swipeEdge': 0,
      },
    );
    expect(
      _translationXOf(tester, find.byKey(const Key('modalSubPage'))),
      closeTo(logicalWidth * 0.5, 0.5),
      reason:
          '物理 touchOffset 需减去弹层物理左边界 175 再除以物理宽 1097，'
          'p=0.5 时顶页逻辑位移 = 逻辑内宽 × 0.5（约 156.7dp）',
    );
    final clip = tester.widget<ClipRRect>(
      find
          .ancestor(
            of: find.byKey(const Key('modalSubPage')),
            matching: find.byType(ClipRRect),
          )
          .first,
    );
    expect(clip.borderRadius, BorderRadius.circular(M3EShapes.large));
  });
}

double _translationXOf(WidgetTester tester, Finder finder) {
  final transforms = tester.widgetList<Transform>(
    find.ancestor(of: finder, matching: find.byType(Transform)),
  );
  for (final transform in transforms) {
    final storage = transform.transform.storage;
    if (storage[0] == 1.0 && storage[5] == 1.0 && storage[12] != 0) {
      return storage[12];
    }
  }
  return 0;
}

Future<void> _sendBackGesture(
  WidgetTester tester,
  String method, [
  Map<String, dynamic>? arguments,
]) async {
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    'flutter/backgesture',
    const StandardMethodCodec().encodeMethodCall(MethodCall(method, arguments)),
    (_) {},
  );
  await tester.pump();
}

/// 模拟 M3E 弹层路由：不是 PageRoute，因此不会插入框架自带的预测返回
/// detector；内层 Navigator 的手势归属由共享 `PageDeckTransitionsBuilder`
/// 的弹层作用域闸门判定。
class _TestSheetRoute extends PopupRoute<void> {
  _TestSheetRoute({required this.child});

  final Widget child;

  @override
  Color? get barrierColor => null;

  @override
  bool get barrierDismissible => false;

  @override
  String? get barrierLabel => null;

  @override
  Duration get transitionDuration => Duration.zero;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => child;
}

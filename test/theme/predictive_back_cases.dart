import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:molia/theme/app_theme.dart';
import 'package:molia/theme/page_deck_motion.dart';
import 'package:molia/theme/page_deck_transition.dart';
import 'package:molia/widgets/cover_hero.dart';
import 'package:molia/widgets/m3e_page_route.dart';

/// Android 16 官方预测返回规格（ADR-0049）的回归：
/// - 主题在默认 map 上只覆盖 Android 为共享 builder，程序化时长 450ms；
/// - 跟手由 progress 驱动 scale 1→0.90、xShift (W/20)-8、yShift 纵向映射 / 上限、
///   回退 32dp / 设备圆角、轻量主题投影；父页 0.95→1 + 5% scrim；
/// - 提交 400ms 曲线连续送出 10% 屏高并淡出；取消弹簧回位；提交只退一级；
/// - 按钮事件不预览、RTL 镜像、减弱动效直达、Hero / SnackBar 回归；
/// - 程序化 push / pop 使用官方 FadeForwards 450ms。
void main() {
  test('主题在默认 map 上只覆盖 Android，程序化时长对齐官方 FadeForwards 450ms', () {
    final theme = buildAppThemeData(
      ColorScheme.fromSeed(seedColor: const Color(0xFF2196F3)),
    );

    final defaultBuilders = const PageTransitionsTheme().builders;
    final builders = theme.pageTransitionsTheme.builders;
    expect(builders.keys.toSet(), defaultBuilders.keys.toSet());
    final android = builders[TargetPlatform.android];
    expect(android, isA<PageDeckTransitionsBuilder>());
    expect(android, isNot(isA<PredictiveBackPageTransitionsBuilder>()));
    expect(android!.delegatedTransition, isNotNull);
    for (final platform in defaultBuilders.keys) {
      if (platform == TargetPlatform.android) continue;
      expect(builders[platform], same(defaultBuilders[platform]));
    }
    const fadeForwards = FadeForwardsPageTransitionsBuilder();
    expect(
      fadeForwards.transitionDuration.inMilliseconds,
      FadeForwardsPageTransitionsBuilder.kTransitionMilliseconds,
    );
    expect(android.transitionDuration, fadeForwards.transitionDuration);
    expect(android.reverseTransitionDuration, fadeForwards.transitionDuration);
    expect(android.transitionDuration, const Duration(milliseconds: 450));
  });

  for (final withHeroAndSnackBar in <bool>[false, true]) {
    testWidgets(
      withHeroAndSnackBar
          ? 'Hero + SnackBar 下官方跟手 / 父页联动 / 提交连续性'
          : '官方跟手参数、父页联动、取消回弹与提交连续',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        _useView(tester, const Size(400, 800));
        final theme = buildAppThemeData(
          ColorScheme.fromSeed(seedColor: const Color(0xFF2196F3)),
        );
        final navigatorKey = GlobalKey<NavigatorState>();
        late ModalRoute<dynamic> pageRoute;

        Widget cover(String tag, double size) {
          final Widget box = SizedBox.square(
            dimension: size,
            child: const ColoredBox(color: Color(0xFF2196F3)),
          );
          return withHeroAndSnackBar ? CoverHero(tag: tag, child: box) : box;
        }

        await tester.pumpWidget(
          M3EMaterialApp(
            data: buildM3EThemeData(theme),
            theme: theme,
            darkTheme: theme,
            navigatorKey: navigatorKey,
            home: Scaffold(
              body: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [cover('hero', 56), const Text('first page')],
                ),
              ),
            ),
          ),
        );

        navigatorKey.currentState!.push(
          M3EPageRoute<void>(
            builder: (context) {
              pageRoute = ModalRoute.of(context)!;
              return Scaffold(
                body: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [cover('hero', 200), const Text('second page')],
                  ),
                ),
              );
            },
          ),
        );
        await tester.pumpAndSettle();
        expect(_topScale(tester, 'second page'), closeTo(1, 0.001));
        expect(_topOffset(tester, 'second page'), Offset.zero);
        expect(_topClip(tester, 'second page').clipBehavior, Clip.none);
        expect(_topShadow(tester, 'second page'), isNull);
        expect(_topOpacity(tester, 'second page'), closeTo(1, 0.001));

        if (withHeroAndSnackBar) {
          final messenger = tester.state<ScaffoldMessengerState>(
            find.byType(ScaffoldMessenger).first,
          );
          messenger.showSnackBar(const SnackBar(content: Text('saved')));
          await tester.pump();
        }

        await _sendBackGesture(
          tester,
          const MethodCall('startBackGesture', <String, dynamic>{
            'touchOffset': <double>[5.0, 300.0],
            'progress': 0.0,
            'swipeEdge': 0,
          }),
        );
        expect(tester.takeException(), isNull);
        expect(navigatorKey.currentState!.userGestureInProgress, isTrue);
        expect(_topScale(tester, 'second page'), closeTo(1, 0.001));

        await _sendBackGesture(
          tester,
          const MethodCall('updateBackGestureProgress', <String, dynamic>{
            'touchOffset': <double>[100.0, 700.0],
            'progress': 0.5,
            'swipeEdge': 0,
          }),
        );
        expect(pageRoute.animation!.value, closeTo(0.5, 0.001));
        expect(
          _topScale(tester, 'second page'),
          closeTo(0.95, 0.002),
          reason: 'scale = lerp(1.0, 0.90, progress)',
        );
        final expectedY = PageDeckMotion.yShiftForDrag(
          startY: 300,
          currentY: 700,
          viewportHeight: 800,
        );
        final offset = _topOffset(tester, 'second page');
        expect(
          offset.dx,
          closeTo(0.5 * 12, 0.5),
          reason: 'xShift 上限 = 400/20 - 8 = 12，随 progress 0.5 减半',
        );
        expect(
          offset.dy,
          closeTo(expectedY, 0.5),
          reason: 'yShift 跟随纵向拖动（startY 300 → currentY 700），easeOut 映射',
        );
        final clip = _topClip(tester, 'second page');
        expect(clip.clipBehavior, Clip.antiAlias);
        expect(
          clip.borderRadius,
          BorderRadius.circular(32 * 0.5),
          reason: '无设备圆角时回退 0→32dp',
        );
        expect(_topOpacity(tester, 'second page'), closeTo(1, 0.001));
        final shadow = _topShadow(tester, 'second page');
        expect(shadow, isNotNull, reason: '抬离时加轻量主题投影');
        final shadowColor = shadow!.color;
        expect(
          shadowColor.a,
          closeTo(PageDeckGeometry.shadowMaxOpacity * 0.5, 0.02),
        );
        final expectedShadow = theme.colorScheme.shadow;
        expect(shadowColor.r, closeTo(expectedShadow.r, 0.01));
        expect(shadowColor.g, closeTo(expectedShadow.g, 0.01));
        expect(shadowColor.b, closeTo(expectedShadow.b, 0.01));
        expect(shadow.blurRadius, PageDeckGeometry.shadowBlurRadius);

        // 父页同步：scale 0.95→1、约 5% 主题 scrim 淡出，无位移 / 视差。
        expect(
          _parentScale(tester, 'first page'),
          closeTo(0.975, 0.005),
          reason: '父页 scale 0.95 → 1 随 progress 线性推进',
        );
        expect(
          _parentScrimAlpha(tester, 'first page'),
          closeTo(0.025, 0.005),
          reason: '父页约 5% 主题 scrim 随 progress 淡出',
        );

        // 取消：平台弹簧回到 progress 0 / 位置 0 / scale 1 / 父页 0.95。
        final beforeCancelParent = _parentScale(tester, 'first page');
        await _sendBackGesture(tester, const MethodCall('cancelBackGesture'));
        await tester.pump(const Duration(milliseconds: 16));
        final cancelingParent = _parentScale(tester, 'first page');
        expect(cancelingParent, lessThanOrEqualTo(beforeCancelParent));
        expect(cancelingParent, greaterThanOrEqualTo(0.949));
        await tester.pumpAndSettle();
        expect(pageRoute.animation!.value, 1.0);
        expect(find.text('second page'), findsOneWidget);
        expect(navigatorKey.currentState!.userGestureInProgress, isFalse);
        expect(_topScale(tester, 'second page'), closeTo(1, 0.002));
        expect(_topOffset(tester, 'second page'), Offset.zero);
        expect(_topClip(tester, 'second page').clipBehavior, Clip.none);
        expect(_topShadow(tester, 'second page'), isNull);

        // 提交：首帧从松手状态连续运动，不能跳回 route.animation 满幅态；
        // 随后 400ms 曲线送出 10% 屏高并淡出。
        await _sendBackGesture(
          tester,
          const MethodCall('startBackGesture', <String, dynamic>{
            'touchOffset': <double>[5.0, 300.0],
            'progress': 0.0,
            'swipeEdge': 0,
          }),
        );
        await _sendBackGesture(
          tester,
          const MethodCall('updateBackGestureProgress', <String, dynamic>{
            'touchOffset': <double>[120.0, 600.0],
            'progress': 0.5,
            'swipeEdge': 0,
          }),
        );
        final beforeOffset = _topOffset(tester, 'second page');
        final beforeScale = _topScale(tester, 'second page');
        final beforeOpacity = _topOpacity(tester, 'second page');
        final beforeParentScale = _parentScale(tester, 'first page');
        final beforeParentScrim = _parentScrimAlpha(tester, 'first page');
        await _sendBackGesture(tester, const MethodCall('commitBackGesture'));
        expect(_topOffset(tester, 'second page'), beforeOffset);
        expect(_topScale(tester, 'second page'), closeTo(beforeScale, 0.001));
        expect(
          _topOpacity(tester, 'second page'),
          closeTo(beforeOpacity, 0.001),
        );
        expect(
          _parentScale(tester, 'first page'),
          closeTo(beforeParentScale, 0.001),
          reason: '父页由同一会话驱动，提交首帧不能因 secondaryAnimation 跳终值',
        );
        expect(
          _parentScrimAlpha(tester, 'first page'),
          closeTo(beforeParentScrim, 0.001),
        );

        await tester.pump(const Duration(milliseconds: 100));
        final midOffset = _topOffset(tester, 'second page');
        expect(
          midOffset.dx,
          greaterThan(beforeOffset.dx),
          reason: '提交沿离开方向加速滑出',
        );
        expect(
          _topScale(tester, 'second page'),
          greaterThan(beforeScale),
          reason: '提交阶段缩小态回到满幅 scale 1',
        );
        expect(
          _topOffset(tester, 'second page').dy.abs(),
          lessThan(beforeOffset.dy.abs()),
          reason: '提交阶段 yShift 回 0',
        );
        expect(
          _topOpacity(tester, 'second page'),
          lessThan(1),
          reason: '提交阶段 opacity 1 → 0 淡出',
        );
        expect(
          _parentScale(tester, 'first page'),
          greaterThan(beforeParentScale),
        );
        await tester.pump(const Duration(milliseconds: 320));
        expect(
          _topOpacity(tester, 'second page'),
          closeTo(0, 0.05),
          reason: '约 400ms 后到达终帧并保持到路由移除',
        );
        expect(_parentScale(tester, 'first page'), closeTo(1, 0.01));
        await tester.pumpAndSettle();
        expect(find.text('second page'), findsNothing);
        expect(find.text('first page'), findsOneWidget);
        expect(navigatorKey.currentState!.canPop(), isFalse);
      },
    );
  }

  testWidgets('提交预测返回只退当前一级', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final theme = buildAppThemeData(
      ColorScheme.fromSeed(seedColor: const Color(0xFF2196F3)),
    );
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      M3EMaterialApp(
        data: buildM3EThemeData(theme),
        theme: theme,
        darkTheme: theme,
        navigatorKey: navigatorKey,
        home: const Scaffold(body: Center(child: Text('root page'))),
      ),
    );
    for (final name in const ['second page', 'third page']) {
      navigatorKey.currentState!.push(
        M3EPageRoute<void>(
          builder: (_) => Scaffold(body: Center(child: Text(name))),
        ),
      );
      await tester.pumpAndSettle();
    }
    await _sendBackGesture(
      tester,
      const MethodCall('startBackGesture', <String, dynamic>{
        'touchOffset': <double>[5.0, 300.0],
        'progress': 0.0,
        'swipeEdge': 0,
      }),
    );
    await _sendBackGesture(
      tester,
      const MethodCall('updateBackGestureProgress', <String, dynamic>{
        'touchOffset': <double>[400.0, 300.0],
        'progress': 0.8,
        'swipeEdge': 0,
      }),
    );
    await _sendBackGesture(tester, const MethodCall('commitBackGesture'));
    await tester.pumpAndSettle();
    expect(find.text('third page'), findsNothing);
    expect(find.text('second page'), findsOneWidget);
    expect(navigatorKey.currentState!.canPop(), isTrue);
  });

  testWidgets('按钮事件不进入预测返回预览', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    _useView(tester, const Size(400, 800));
    final theme = buildAppThemeData(
      ColorScheme.fromSeed(seedColor: const Color(0xFF2196F3)),
    );
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      M3EMaterialApp(
        data: buildM3EThemeData(theme),
        theme: theme,
        darkTheme: theme,
        navigatorKey: navigatorKey,
        home: const Scaffold(body: Center(child: Text('root page'))),
      ),
    );
    navigatorKey.currentState!.push(
      M3EPageRoute<void>(
        builder: (_) =>
            const Scaffold(body: Center(child: Text('second page'))),
      ),
    );
    await tester.pumpAndSettle();

    await _sendBackGesture(
      tester,
      const MethodCall('startBackGesture', <String, dynamic>{
        'progress': 0.0,
        'swipeEdge': 0,
      }),
    );
    expect(navigatorKey.currentState!.userGestureInProgress, isFalse);
    expect(find.text('second page'), findsOneWidget);
    expect(_topScale(tester, 'second page'), closeTo(1, 0.001));
    expect(_topOffset(tester, 'second page'), Offset.zero);
    expect(_topClip(tester, 'second page').clipBehavior, Clip.none);
    expect(_topShadow(tester, 'second page'), isNull);
  });

  testWidgets('RTL / swipeEdge=right 时 xShift 镜像到左侧', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    _useView(tester, const Size(400, 800));
    final theme = buildAppThemeData(
      ColorScheme.fromSeed(seedColor: const Color(0xFF2196F3)),
    );
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      M3EMaterialApp(
        data: buildM3EThemeData(theme),
        theme: theme,
        darkTheme: theme,
        navigatorKey: navigatorKey,
        appBuilder: (context, child) =>
            Directionality(textDirection: TextDirection.rtl, child: child!),
        home: const Scaffold(body: Center(child: Text('root page'))),
      ),
    );
    navigatorKey.currentState!.push(
      M3EPageRoute<void>(
        builder: (_) =>
            const Scaffold(body: Center(child: Text('second page'))),
      ),
    );
    await tester.pumpAndSettle();
    await _sendBackGesture(
      tester,
      const MethodCall('startBackGesture', <String, dynamic>{
        'touchOffset': <double>[395.0, 300.0],
        'progress': 0.0,
        'swipeEdge': 1,
      }),
    );
    await _sendBackGesture(
      tester,
      const MethodCall('updateBackGestureProgress', <String, dynamic>{
        'touchOffset': <double>[295.0, 300.0],
        'progress': 0.6,
        'swipeEdge': 1,
      }),
    );
    final offset = _topOffset(tester, 'second page');
    expect(offset.dx, closeTo(-12 * 0.6, 0.5));
    expect(offset.dy, 0, reason: '无纵向拖动时 yShift = 0');
    expect(_topScale(tester, 'second page'), closeTo(1 - 0.1 * 0.6, 0.002));
    expect(
      _parentScale(tester, 'root page'),
      closeTo(0.95 + 0.05 * 0.6, 0.005),
    );
  });

  testWidgets('设备圆角路径：根栈优先 MediaQuery.displayCornerRadiiOf', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    _useView(tester, const Size(400, 800));
    const deviceRadii = BorderRadius.all(Radius.circular(24));
    final theme = buildAppThemeData(
      ColorScheme.fromSeed(seedColor: const Color(0xFF2196F3)),
    );
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      M3EMaterialApp(
        data: buildM3EThemeData(theme),
        theme: theme,
        darkTheme: theme,
        navigatorKey: navigatorKey,
        appBuilder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).applyDisplayCornerRadii(deviceRadii),
          child: child!,
        ),
        home: const Scaffold(body: Center(child: Text('root page'))),
      ),
    );
    navigatorKey.currentState!.push(
      M3EPageRoute<void>(
        builder: (_) =>
            const Scaffold(body: Center(child: Text('second page'))),
      ),
    );
    await tester.pumpAndSettle();
    await _sendBackGesture(
      tester,
      const MethodCall('startBackGesture', <String, dynamic>{
        'touchOffset': <double>[5.0, 300.0],
        'progress': 0.0,
        'swipeEdge': 0,
      }),
    );
    await _sendBackGesture(
      tester,
      const MethodCall('updateBackGestureProgress', <String, dynamic>{
        'touchOffset': <double>[100.0, 300.0],
        'progress': 0.5,
        'swipeEdge': 0,
      }),
    );
    final clip = _topClip(tester, 'second page');
    expect(clip.borderRadius, deviceRadii);
  });

  testWidgets('程序化 push / pop 使用官方 FadeForwards 450ms（不叠自研纵深曲线）', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    _useView(tester, const Size(400, 800));
    final theme = buildAppThemeData(
      ColorScheme.fromSeed(seedColor: const Color(0xFF2196F3)),
    );
    final navigatorKey = GlobalKey<NavigatorState>();
    late ModalRoute<dynamic> pageRoute;
    await tester.pumpWidget(
      M3EMaterialApp(
        data: buildM3EThemeData(theme),
        theme: theme,
        darkTheme: theme,
        navigatorKey: navigatorKey,
        home: const Scaffold(body: Center(child: Text('root page'))),
      ),
    );
    navigatorKey.currentState!.push(
      M3EPageRoute<void>(
        builder: (context) {
          pageRoute = ModalRoute.of(context)!;
          return const Scaffold(body: Center(child: Text('second page')));
        },
      ),
    );
    await tester.pump();
    expect(pageRoute.transitionDuration, const Duration(milliseconds: 450));
    expect(
      pageRoute.reverseTransitionDuration,
      const Duration(milliseconds: 450),
    );
    await tester.pump(const Duration(milliseconds: 120));
    expect(
      _topScale(tester, 'second page'),
      closeTo(1, 0.001),
      reason: '程序化过渡不再使用自研 0.88 缩放配方',
    );
    expect(_topOffset(tester, 'second page'), Offset.zero);
    expect(_topClip(tester, 'second page').clipBehavior, Clip.none);
    final fades = tester
        .widgetList<FadeTransition>(
          find.ancestor(
            of: find.text('second page'),
            matching: find.byType(FadeTransition),
          ),
        )
        .map((transition) => transition.opacity.value)
        .toList();
    expect(
      fades.any((opacity) => opacity > 0 && opacity < 1),
      isTrue,
      reason: '官方 FadeForwards 推入阶段正在淡入',
    );
    final slides = tester
        .widgetList<SlideTransition>(
          find.ancestor(
            of: find.text('second page'),
            matching: find.byType(SlideTransition),
          ),
        )
        .map((transition) => transition.position.value)
        .toList();
    expect(
      slides.any((offset) => offset.dx > 0),
      isTrue,
      reason: '官方 FadeForwards 新页从右侧滑入',
    );
    await tester.pumpAndSettle();
    expect(find.text('second page'), findsOneWidget);

    navigatorKey.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.text('second page'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('second page'), findsNothing);
  });

  testWidgets('混合路由栈（delegatedTransition）：程序化父页动画与预测父页联动都正确', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    _useView(tester, const Size(400, 800));
    final theme = buildAppThemeData(
      ColorScheme.fromSeed(seedColor: const Color(0xFF2196F3)),
    );
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      M3EMaterialApp(
        data: buildM3EThemeData(theme),
        theme: theme,
        darkTheme: theme,
        navigatorKey: navigatorKey,
        home: const Scaffold(body: Center(child: Text('root page'))),
      ),
    );
    navigatorKey.currentState!.push(
      PageRouteBuilder<void>(
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (_, _, _) =>
            const Scaffold(body: Center(child: Text('mixed parent'))),
      ),
    );
    await tester.pumpAndSettle();
    navigatorKey.currentState!.push(
      M3EPageRoute<void>(
        builder: (_) =>
            const Scaffold(body: Center(child: Text('second page'))),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    final parentFades = tester
        .widgetList<FadeTransition>(
          find.ancestor(
            of: find.text('mixed parent', skipOffstage: false),
            matching: find.byType(FadeTransition),
          ),
        )
        .map((transition) => transition.opacity.value)
        .toList();
    expect(
      parentFades.any((opacity) => opacity > 0 && opacity < 1),
      isTrue,
      reason: '混合路由栈程序化压栈时父页走官方 FadeForwards delegatedTransition 淡出',
    );
    expect(
      _parentScale(tester, 'mixed parent'),
      closeTo(1, 0.001),
      reason: '程序化阶段预测父页层保持中性，不叠加第二套缩放',
    );
    await tester.pumpAndSettle();

    await _sendBackGesture(
      tester,
      const MethodCall('startBackGesture', <String, dynamic>{
        'touchOffset': <double>[5.0, 300.0],
        'progress': 0.0,
        'swipeEdge': 0,
      }),
    );
    await _sendBackGesture(
      tester,
      const MethodCall('updateBackGestureProgress', <String, dynamic>{
        'touchOffset': <double>[100.0, 300.0],
        'progress': 0.5,
        'swipeEdge': 0,
      }),
    );
    expect(_parentScale(tester, 'mixed parent'), closeTo(0.975, 0.005));
    expect(_parentScrimAlpha(tester, 'mixed parent'), closeTo(0.025, 0.005));

    await _sendBackGesture(tester, const MethodCall('commitBackGesture'));
    await tester.pumpAndSettle();
    expect(find.text('second page'), findsNothing);
    expect(find.text('mixed parent'), findsOneWidget);
    expect(navigatorKey.currentState!.canPop(), isTrue);
  });

  testWidgets('减弱动效：无预演 / 落定，结果正确直达', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    _useView(tester, const Size(400, 800));
    final theme = buildAppThemeData(
      ColorScheme.fromSeed(seedColor: const Color(0xFF55AA33)),
    );
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      M3EMaterialApp(
        data: buildM3EThemeData(theme),
        theme: theme,
        darkTheme: theme,
        navigatorKey: navigatorKey,
        appBuilder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child!,
        ),
        home: const Scaffold(body: Center(child: Text('root page'))),
      ),
    );
    navigatorKey.currentState!.push(
      M3EPageRoute<void>(
        builder: (_) =>
            const Scaffold(body: Center(child: Text('second page'))),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.text('second page'), findsOneWidget);
    expect(_topScale(tester, 'second page'), closeTo(1, 0.001));
    expect(_topOffset(tester, 'second page'), Offset.zero);
    expect(_topClip(tester, 'second page').clipBehavior, Clip.none);
    expect(_topShadow(tester, 'second page'), isNull);
    await tester.pumpAndSettle();

    await _sendBackGesture(
      tester,
      const MethodCall('startBackGesture', <String, dynamic>{
        'touchOffset': <double>[5.0, 300.0],
        'progress': 0.0,
        'swipeEdge': 0,
      }),
    );
    await _sendBackGesture(
      tester,
      const MethodCall('updateBackGestureProgress', <String, dynamic>{
        'touchOffset': <double>[300.0, 300.0],
        'progress': 0.7,
        'swipeEdge': 0,
      }),
    );
    expect(_topScale(tester, 'second page'), closeTo(1, 0.001));
    expect(_topOffset(tester, 'second page'), Offset.zero);
    expect(_topClip(tester, 'second page').clipBehavior, Clip.none);
    expect(_topShadow(tester, 'second page'), isNull);
    expect(_parentScale(tester, 'root page'), closeTo(1, 0.001));
    expect(_parentScrimAlpha(tester, 'root page'), closeTo(0, 0.001));

    await _sendBackGesture(tester, const MethodCall('cancelBackGesture'));
    await tester.pump();
    expect(find.text('second page'), findsOneWidget);
    expect(_topScale(tester, 'second page'), closeTo(1, 0.001));
    await tester.pumpAndSettle();

    await _sendBackGesture(
      tester,
      const MethodCall('startBackGesture', <String, dynamic>{
        'touchOffset': <double>[5.0, 300.0],
        'progress': 0.0,
        'swipeEdge': 0,
      }),
    );
    await _sendBackGesture(
      tester,
      const MethodCall('updateBackGestureProgress', <String, dynamic>{
        'touchOffset': <double>[300.0, 300.0],
        'progress': 0.7,
        'swipeEdge': 0,
      }),
    );
    await _sendBackGesture(tester, const MethodCall('commitBackGesture'));
    await tester.pump();
    expect(find.text('second page'), findsNothing);
    expect(find.text('root page'), findsOneWidget);
    expect(_parentScale(tester, 'root page'), closeTo(1, 0.001));
    await tester.pumpAndSettle();
  });
}

void _useView(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

double _topScale(WidgetTester tester, String text) =>
    _scaleOf(tester, find.text(text));

Offset _topOffset(WidgetTester tester, String text) =>
    _translationOf(tester, find.text(text));

double _topOpacity(WidgetTester tester, String text) {
  final opacity = tester.widget<Opacity>(
    find.ancestor(of: find.text(text), matching: find.byType(Opacity)).first,
  );
  return opacity.opacity;
}

ClipRRect _topClip(WidgetTester tester, String text) =>
    tester.widget<ClipRRect>(
      find
          .ancestor(of: find.text(text), matching: find.byType(ClipRRect))
          .first,
    );

BoxShadow? _topShadow(WidgetTester tester, String text) {
  final boxes = tester.widgetList<DecoratedBox>(
    find.ancestor(of: find.text(text), matching: find.byType(DecoratedBox)),
  );
  for (final box in boxes) {
    final decoration = box.decoration;
    if (decoration is! BoxDecoration) continue;
    final shadows = decoration.boxShadow;
    if (shadows != null && shadows.isNotEmpty) return shadows.first;
  }
  return null;
}

double _parentScale(WidgetTester tester, String text) =>
    _scaleOf(tester, find.text(text, skipOffstage: false));

double _parentScrimAlpha(WidgetTester tester, String text) {
  final boxes = tester.widgetList<DecoratedBox>(
    find.ancestor(
      of: find.text(text, skipOffstage: false),
      matching: find.byType(DecoratedBox),
    ),
  );
  for (final box in boxes) {
    if (box.position != DecorationPosition.foreground) continue;
    final decoration = box.decoration;
    if (decoration is! BoxDecoration) continue;
    final color = decoration.color;
    if (color == null) continue;
    return color.a;
  }
  return 0;
}

Offset _translationOf(WidgetTester tester, Finder finder) {
  final transforms = tester.widgetList<Transform>(
    find.ancestor(of: finder, matching: find.byType(Transform)),
  );
  for (final transform in transforms) {
    final storage = transform.transform.storage;
    if (storage[0] == 1.0 &&
        storage[5] == 1.0 &&
        (storage[12] != 0 || storage[13] != 0)) {
      return Offset(storage[12], storage[13]);
    }
  }
  return Offset.zero;
}

double _scaleOf(WidgetTester tester, Finder finder) {
  final transforms = tester.widgetList<Transform>(
    find.ancestor(of: finder, matching: find.byType(Transform)),
  );
  for (final transform in transforms) {
    final storage = transform.transform.storage;
    if (storage[0] == storage[5] &&
        storage[0] != 1.0 &&
        storage[12] == 0 &&
        storage[13] == 0) {
      return storage[0];
    }
  }
  return 1;
}

Future<void> _sendBackGesture(WidgetTester tester, MethodCall call) async {
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    'flutter/backgesture',
    const StandardMethodCodec().encodeMethodCall(call),
    (_) {},
  );
  await tester.pump();
}

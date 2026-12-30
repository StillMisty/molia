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

import '../support/back_ownership_test_support.dart';

/// 酷安式横滑预测返回回归（ADR-0050）：
/// - 顶页按 touchOffset 1:1 整屏横滑（300/600/900），无缩放 / 淡出 / 投影，
///   过渡期间恒定裁剪设备圆角或 32dp 回退圆角；
/// - 父页 0.25W 视差与 0.5×(1−p) 主题 scrim，无缩放 / 下移 / 错峰；
/// - 提交 ~300ms M3 曲线满宽离场且首帧连续；取消弹簧回位；只退一级；
/// - 按钮事件不预览、RTL/右边缘镜像、减弱动效、Hero + SnackBar；
/// - 程序化 push / pop 共用同一横滑模型（320ms，无 FadeForwards 叠加），
///   混合路由栈 delegatedTransition 行为正确。

void main() {
  test('主题在默认 map 上只覆盖 Android，程序化时长 320ms', () {
    final theme = buildAppThemeData(
      ColorScheme.fromSeed(seedColor: const Color(0xFF2196F3)),
    );
    final defaultBuilders = const PageTransitionsTheme().builders;
    final builders = theme.pageTransitionsTheme.builders;
    expect(builders.keys.toSet(), defaultBuilders.keys.toSet());
    final android = builders[TargetPlatform.android];
    expect(android, isA<PageDeckTransitionsBuilder>());
    expect(android, isNot(isA<PredictiveBackPageTransitionsBuilder>()));
    expect(android, isNot(isA<FadeForwardsPageTransitionsBuilder>()));
    expect(android!.delegatedTransition, isNotNull);
    for (final platform in defaultBuilders.keys) {
      if (platform == TargetPlatform.android) continue;
      expect(builders[platform], same(defaultBuilders[platform]));
    }
    expect(android.transitionDuration, const Duration(milliseconds: 320));
    expect(
      android.reverseTransitionDuration,
      const Duration(milliseconds: 320),
    );
  });

  for (final withHeroAndSnackBar in <bool>[false, true]) {
    testWidgets(
      withHeroAndSnackBar
          ? 'Hero + SnackBar 下横滑跟手 / 父页联动 / 提交连续性'
          : '跟手 1:1 横滑 300/600/900、父页视差遮罩、取消回弹与提交连续',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        // 真机同口径：物理 1272×2800、dpr 3.5 → 逻辑宽 363.4286。
        _useView(tester, const Size(1272, 2800), dpr: 3.5);
        const logicalWidth = 1272 / 3.5;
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
          scopedBackOwnership(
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
        expect(_topOffsetX(tester, 'second page'), 0);
        expect(_topClip(tester, 'second page').clipBehavior, Clip.none);
        expect(_topOpacity(tester, 'second page'), closeTo(1, 0.001));
        expect(_topScale(tester, 'second page'), closeTo(1, 0.001));
        expect(_topShadow(tester, 'second page'), isNull);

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
            // start 事件 touchOffset 非 0（物理 30px）也按绝对位置映射。
            'touchOffset': <double>[30.0, 1400.0],
            'progress': 0.0,
            'swipeEdge': 0,
          }),
        );
        expect(tester.takeException(), isNull);
        expect(navigatorKey.currentState!.userGestureInProgress, isTrue);
        expect(
          _topOffsetX(tester, 'second page'),
          closeTo(30 / 3.5, 0.5),
          reason: 'start touchOffset=30 物理像素 → 逻辑 8.57px',
        );

        // 实测物理 300 / 600 / 900 px：p = x/1272，顶页逻辑位移 = x/3.5；
        // 父页视差与遮罩按同一 p 公式联动，600 仍远未 clamp 到 1。
        for (final dx in const <double>[300, 600, 900]) {
          await _sendBackGesture(
            tester,
            MethodCall('updateBackGestureProgress', <String, dynamic>{
              'touchOffset': <double>[dx, 1400.0],
              'progress': 0.35,
              'swipeEdge': 0,
            }),
          );
          final p = dx / 1272;
          expect(pageRoute.animation!.value, closeTo(1 - 0.35, 0.001));
          expect(
            _topOffsetX(tester, 'second page'),
            closeTo(dx / 3.5, 0.5),
            reason: '物理 $dx px → 逻辑 ${dx / 3.5} dp（绝对物理坐标 1:1）',
          );
          expect(_topScale(tester, 'second page'), closeTo(1, 0.001));
          expect(_topOpacity(tester, 'second page'), closeTo(1, 0.001));
          expect(_topShadow(tester, 'second page'), isNull);
          final clip = _topClip(tester, 'second page');
          expect(clip.clipBehavior, Clip.antiAlias);
          expect(
            clip.borderRadius,
            BorderRadius.circular(M3EShapes.extraLargeIncreased),
            reason: '无设备圆角时回退 32dp，且过渡期间恒定不随 p 变化',
          );

          final expectedParent = PageDeckMotion.parentFrame(
            progress: p,
            direction: 1,
            viewport: const Size(1272 / 3.5, 2800 / 3.5),
          );
          expect(
            _parentOffsetX(tester, 'first page'),
            closeTo(expectedParent.offsetX, 1.0),
            reason: '父页 -0.25W×(1-p) 视差：p=$p 期望 ${expectedParent.offsetX}',
          );
          expect(
            _parentScrimAlpha(tester, 'first page'),
            closeTo(expectedParent.scrimOpacity, 0.01),
            reason: '父页 scrim = 0.5×(1-p)',
          );
          expect(_parentScale(tester, 'first page'), closeTo(1, 0.001));
        }

        // 取消：弹簧回到 p=0，父页回到 -0.25W 与 50% 压暗，无缩放 / 淡出跳变。
        final beforeCancelTop = _topOffsetX(tester, 'second page');
        final beforeCancelParent = _parentOffsetX(tester, 'first page');
        await _sendBackGesture(tester, const MethodCall('cancelBackGesture'));
        await tester.pump(const Duration(milliseconds: 16));
        expect(_topOffsetX(tester, 'second page'), lessThan(beforeCancelTop));
        expect(
          _parentOffsetX(tester, 'first page'),
          lessThan(beforeCancelParent),
          reason: '取消时父页继续向 -0.25W 后退态回位',
        );
        await tester.pumpAndSettle();
        expect(pageRoute.animation!.value, 1.0);
        expect(find.text('second page'), findsOneWidget);
        expect(navigatorKey.currentState!.userGestureInProgress, isFalse);
        expect(_topOffsetX(tester, 'second page'), closeTo(0, 0.5));
        expect(_topClip(tester, 'second page').clipBehavior, Clip.none);
        expect(_topOpacity(tester, 'second page'), closeTo(1, 0.001));
        expect(_topScale(tester, 'second page'), closeTo(1, 0.001));

        // 提交：首帧从松手位置连续滑出，父页不跳；约 300ms 到达满宽终态。
        await _sendBackGesture(
          tester,
          const MethodCall('startBackGesture', <String, dynamic>{
            'touchOffset': <double>[30.0, 1400.0],
            'progress': 0.0,
            'swipeEdge': 0,
          }),
        );
        await _sendBackGesture(
          tester,
          const MethodCall('updateBackGestureProgress', <String, dynamic>{
            'touchOffset': <double>[600.0, 1400.0],
            'progress': 0.47,
            'swipeEdge': 0,
          }),
        );
        final beforeOffset = _topOffsetX(tester, 'second page');
        final beforeParentOffset = _parentOffsetX(tester, 'first page');
        final beforeParentScrim = _parentScrimAlpha(tester, 'first page');
        await _sendBackGesture(tester, const MethodCall('commitBackGesture'));
        expect(
          _topOffsetX(tester, 'second page'),
          closeTo(beforeOffset, 0.5),
          reason: '提交首帧必须接着松手位置，不能因 route.animation 跳回',
        );
        expect(
          _parentOffsetX(tester, 'first page'),
          closeTo(beforeParentOffset, 1.0),
        );
        expect(
          _parentScrimAlpha(tester, 'first page'),
          closeTo(beforeParentScrim, 0.01),
        );
        expect(_topOpacity(tester, 'second page'), closeTo(1, 0.001));

        await tester.pump(const Duration(milliseconds: 100));
        expect(
          _topOffsetX(tester, 'second page'),
          greaterThan(beforeOffset),
          reason: '提交沿离开方向继续滑向满宽',
        );
        expect(
          _parentOffsetX(tester, 'first page'),
          greaterThan(beforeParentOffset),
          reason: '父页视差同步回到 0',
        );
        expect(
          _parentScrimAlpha(tester, 'first page'),
          lessThan(beforeParentScrim),
        );

        await tester.pump(const Duration(milliseconds: 200));
        expect(
          _topOffsetX(tester, 'second page'),
          closeTo(logicalWidth, 1.0),
          reason: '约 300ms 提交结束顶页完全离场（逻辑宽 $logicalWidth，无淡出）',
        );
        expect(_topOpacity(tester, 'second page'), closeTo(1, 0.001));
        expect(_parentOffsetX(tester, 'first page'), closeTo(0, 1.0));
        expect(_parentScrimAlpha(tester, 'first page'), closeTo(0, 0.01));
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
    _useView(tester, const Size(800, 1200));
    final theme = buildAppThemeData(
      ColorScheme.fromSeed(seedColor: const Color(0xFF2196F3)),
    );
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      scopedBackOwnership(
        M3EMaterialApp(
          data: buildM3EThemeData(theme),
          theme: theme,
          darkTheme: theme,
          navigatorKey: navigatorKey,
          home: const Scaffold(body: Center(child: Text('root page'))),
        ),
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
        'touchOffset': <double>[5.0, 600.0],
        'progress': 0.0,
        'swipeEdge': 0,
      }),
    );
    await _sendBackGesture(
      tester,
      const MethodCall('updateBackGestureProgress', <String, dynamic>{
        'touchOffset': <double>[600.0, 600.0],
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
    _useView(tester, const Size(1272, 2800));
    final theme = buildAppThemeData(
      ColorScheme.fromSeed(seedColor: const Color(0xFF2196F3)),
    );
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      scopedBackOwnership(
        M3EMaterialApp(
          data: buildM3EThemeData(theme),
          theme: theme,
          darkTheme: theme,
          navigatorKey: navigatorKey,
          home: const Scaffold(body: Center(child: Text('root page'))),
        ),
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
    expect(_topOffsetX(tester, 'second page'), 0);
    expect(_topClip(tester, 'second page').clipBehavior, Clip.none);
    expect(_topOpacity(tester, 'second page'), closeTo(1, 0.001));
    expect(_topScale(tester, 'second page'), closeTo(1, 0.001));
    expect(_topShadow(tester, 'second page'), isNull);
  });

  testWidgets('右边缘 LTR：进度按右缘内滑归一化，顶页仍向右退、父页仍向左视差', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    _useView(tester, const Size(1272, 2800), dpr: 3.5);
    final theme = buildAppThemeData(
      ColorScheme.fromSeed(seedColor: const Color(0xFF2196F3)),
    );
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      scopedBackOwnership(
        M3EMaterialApp(
          data: buildM3EThemeData(theme),
          theme: theme,
          darkTheme: theme,
          navigatorKey: navigatorKey,
          home: const Scaffold(body: Center(child: Text('root page'))),
        ),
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
        'touchOffset': <double>[1272.0, 1400.0],
        'progress': 0.0,
        'swipeEdge': 1,
      }),
    );
    await _sendBackGesture(
      tester,
      const MethodCall('updateBackGestureProgress', <String, dynamic>{
        'touchOffset': <double>[972.0, 1400.0],
        'progress': 0.5,
        'swipeEdge': 1,
      }),
    );
    final p = 300 / 1272;
    expect(
      _topOffsetX(tester, 'second page'),
      closeTo(300 / 3.5, 0.5),
      reason:
          '右缘内滑 1272→972 得 p≈0.236，但 LTR 退场视觉方向仍为 +1（向右），'
          '不能像旧实现那样向左滑出',
    );
    expect(_topScale(tester, 'second page'), closeTo(1, 0.001));
    expect(_topOpacity(tester, 'second page'), closeTo(1, 0.001));
    final expectedParent = PageDeckMotion.parentFrame(
      progress: p,
      direction: 1,
      viewport: const Size(1272 / 3.5, 2800 / 3.5),
    );
    expect(
      _parentOffsetX(tester, 'root page'),
      closeTo(expectedParent.offsetX, 1.0),
      reason: 'LTR 父页恒向左视差（从左侧露出）',
    );
    expect(_parentOffsetX(tester, 'root page'), lessThan(0));
    expect(
      _parentScrimAlpha(tester, 'root page'),
      closeTo(0.5 * (1 - p), 0.01),
    );
  });

  testWidgets('RTL：左 / 右边缘触发都让顶页向左退、父页向右视差', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    _useView(tester, const Size(1272, 2800), dpr: 3.5);
    final theme = buildAppThemeData(
      ColorScheme.fromSeed(seedColor: const Color(0xFF2196F3)),
    );
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      scopedBackOwnership(
        M3EMaterialApp(
          data: buildM3EThemeData(theme),
          theme: theme,
          darkTheme: theme,
          navigatorKey: navigatorKey,
          appBuilder: (context, child) =>
              Directionality(textDirection: TextDirection.rtl, child: child!),
          home: const Scaffold(body: Center(child: Text('root page'))),
        ),
      ),
    );
    navigatorKey.currentState!.push(
      M3EPageRoute<void>(
        builder: (_) =>
            const Scaffold(body: Center(child: Text('second page'))),
      ),
    );
    await tester.pumpAndSettle();
    for (final (edge, startX, moveX) in const <(int, double, double)>[
      (0, 30.0, 300.0),
      (1, 1272.0, 972.0),
    ]) {
      await _sendBackGesture(
        tester,
        MethodCall('startBackGesture', <String, dynamic>{
          'touchOffset': <double>[startX, 1400.0],
          'progress': 0.0,
          'swipeEdge': edge,
        }),
      );
      await _sendBackGesture(
        tester,
        MethodCall('updateBackGestureProgress', <String, dynamic>{
          'touchOffset': <double>[moveX, 1400.0],
          'progress': 0.5,
          'swipeEdge': edge,
        }),
      );
      final p = 300 / 1272;
      expect(
        _topOffsetX(tester, 'second page'),
        closeTo(-300 / 3.5, 0.5),
        reason: 'RTL 无论左边缘还是右边缘触发，顶页都向左退场（direction=-1）',
      );
      expect(_topScale(tester, 'second page'), closeTo(1, 0.001));
      expect(_topOpacity(tester, 'second page'), closeTo(1, 0.001));
      final expectedParent = PageDeckMotion.parentFrame(
        progress: p,
        direction: -1,
        viewport: const Size(1272 / 3.5, 2800 / 3.5),
      );
      expect(
        _parentOffsetX(tester, 'root page'),
        closeTo(expectedParent.offsetX, 1.0),
      );
      expect(_parentOffsetX(tester, 'root page'), greaterThan(0));
      expect(
        _parentScrimAlpha(tester, 'root page'),
        closeTo(0.5 * (1 - p), 0.01),
      );
      await _sendBackGesture(tester, const MethodCall('cancelBackGesture'));
      await tester.pumpAndSettle();
      expect(_topOffsetX(tester, 'second page'), closeTo(0, 0.5));
    }
  });

  testWidgets('RTL 程序化 push / pop 方向镜像', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    _useView(tester, const Size(400, 800));
    final theme = buildAppThemeData(
      ColorScheme.fromSeed(seedColor: const Color(0xFF2196F3)),
    );
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      scopedBackOwnership(
        M3EMaterialApp(
          data: buildM3EThemeData(theme),
          theme: theme,
          darkTheme: theme,
          navigatorKey: navigatorKey,
          appBuilder: (context, child) =>
              Directionality(textDirection: TextDirection.rtl, child: child!),
          home: const Scaffold(body: Center(child: Text('root page'))),
        ),
      ),
    );
    navigatorKey.currentState!.push(
      M3EPageRoute<void>(
        builder: (_) =>
            const Scaffold(body: Center(child: Text('second page'))),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(
      _topOffsetX(tester, 'second page'),
      lessThan(0),
      reason: 'RTL push 新页从左侧滑入',
    );
    expect(_parentOffsetX(tester, 'root page'), greaterThan(0));
    await tester.pumpAndSettle();
    expect(_topOffsetX(tester, 'second page'), closeTo(0, 0.5));

    navigatorKey.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(
      _topOffsetX(tester, 'second page'),
      lessThan(0),
      reason: 'RTL pop 顶页向左滑出',
    );
    await tester.pumpAndSettle();
    expect(find.text('second page'), findsNothing);
  });

  testWidgets('设备圆角路径：根栈优先 MediaQuery.displayCornerRadiiOf（物理 135px）', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    _useView(tester, const Size(1272, 2800), dpr: 3.5);
    // 真机设备圆角 135px（物理）→ MediaQuery 逻辑圆角 135/3.5。
    const deviceRadii = BorderRadius.all(Radius.circular(135 / 3.5));
    final theme = buildAppThemeData(
      ColorScheme.fromSeed(seedColor: const Color(0xFF2196F3)),
    );
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      scopedBackOwnership(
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
        'touchOffset': <double>[30.0, 1400.0],
        'progress': 0.0,
        'swipeEdge': 0,
      }),
    );
    for (final dx in const <double>[300, 600, 900]) {
      await _sendBackGesture(
        tester,
        MethodCall('updateBackGestureProgress', <String, dynamic>{
          'touchOffset': <double>[dx, 1400.0],
          'progress': 0.5,
          'swipeEdge': 0,
        }),
      );
      final clip = _topClip(tester, 'second page');
      expect(clip.clipBehavior, Clip.antiAlias);
      expect(clip.borderRadius, deviceRadii, reason: '设备圆角 135px 恒定裁剪');
    }
  });

  testWidgets('程序化 push / pop 使用同一横滑模型 320ms（无 FadeForwards 叠层）', (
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
      scopedBackOwnership(
        M3EMaterialApp(
          data: buildM3EThemeData(theme),
          theme: theme,
          darkTheme: theme,
          navigatorKey: navigatorKey,
          home: const Scaffold(body: Center(child: Text('root page'))),
        ),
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
    expect(pageRoute.transitionDuration, const Duration(milliseconds: 320));
    expect(
      pageRoute.reverseTransitionDuration,
      const Duration(milliseconds: 320),
    );
    await tester.pump(const Duration(milliseconds: 80));
    final packageOffset = _topOffsetX(tester, 'second page');
    expect(packageOffset, greaterThan(0));
    expect(packageOffset, lessThan(400));
    expect(_topOpacity(tester, 'second page'), closeTo(1, 0.001));
    expect(_topScale(tester, 'second page'), closeTo(1, 0.001));
    expect(_topShadow(tester, 'second page'), isNull);
    expect(
      _topClip(tester, 'second page').borderRadius,
      BorderRadius.circular(M3EShapes.extraLargeIncreased),
    );
    final fades = tester
        .widgetList<FadeTransition>(
          find.ancestor(
            of: find.text('second page'),
            matching: find.byType(FadeTransition),
          ),
        )
        .map((transition) => transition.opacity.value)
        .toList();
    expect(fades.every((opacity) => opacity > 0.999), isTrue);
    final parentOffset = _parentOffsetX(tester, 'root page');
    expect(parentOffset, lessThan(0));
    expect(parentOffset, greaterThan(-100));
    final parentScrim = _parentScrimAlpha(tester, 'root page');
    expect(parentScrim, greaterThan(0));
    expect(parentScrim, lessThan(0.5));

    await tester.pumpAndSettle();
    expect(_topOffsetX(tester, 'second page'), closeTo(0, 0.5));
    expect(_topClip(tester, 'second page').clipBehavior, Clip.none);

    navigatorKey.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(_topOffsetX(tester, 'second page'), greaterThan(0));
    expect(_parentOffsetX(tester, 'root page'), greaterThan(-100));
    expect(_parentScrimAlpha(tester, 'root page'), lessThan(0.5));
    expect(_parentScrimAlpha(tester, 'root page'), greaterThan(0));
    await tester.pumpAndSettle();
    expect(find.text('second page'), findsNothing);
  });

  testWidgets('混合路由栈（delegatedTransition）：程序化与预测父页都正确且不双重变换', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    _useView(tester, const Size(400, 800));
    final theme = buildAppThemeData(
      ColorScheme.fromSeed(seedColor: const Color(0xFF2196F3)),
    );
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      scopedBackOwnership(
        M3EMaterialApp(
          data: buildM3EThemeData(theme),
          theme: theme,
          darkTheme: theme,
          navigatorKey: navigatorKey,
          home: const Scaffold(body: Center(child: Text('root page'))),
        ),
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
    await tester.pump(const Duration(milliseconds: 60));
    final mixedRoute = ModalRoute.of(
      tester.element(find.text('mixed parent', skipOffstage: false)),
    )!;
    final expectedProgrammatic = PageDeckMotion.programmaticProgress(
      animationValue: mixedRoute.secondaryAnimation!.value,
    );
    final expectedFrame = PageDeckMotion.parentFrame(
      progress: expectedProgrammatic,
      direction: 1,
      viewport: const Size(400, 800),
    );
    expect(
      _parentOffsetX(tester, 'mixed parent'),
      closeTo(expectedFrame.offsetX, 1.0),
      reason: '混合路由栈程序化父页由真实 secondaryAnimation 驱动，不双重变换',
    );
    expect(
      _parentScrimAlpha(tester, 'mixed parent'),
      closeTo(expectedFrame.scrimOpacity, 0.01),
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
        'touchOffset': <double>[200.0, 300.0],
        'progress': 0.5,
        'swipeEdge': 0,
      }),
    );
    final expectedParent = PageDeckMotion.parentFrame(
      progress: 0.5,
      direction: 1,
      viewport: const Size(400, 800),
    );
    expect(
      _parentOffsetX(tester, 'mixed parent'),
      closeTo(expectedParent.offsetX, 1.0),
    );
    expect(
      _parentScrimAlpha(tester, 'mixed parent'),
      closeTo(expectedParent.scrimOpacity, 0.01),
    );

    await _sendBackGesture(tester, const MethodCall('commitBackGesture'));
    await tester.pumpAndSettle();
    expect(find.text('second page'), findsNothing);
    expect(find.text('mixed parent'), findsOneWidget);
    expect(navigatorKey.currentState!.canPop(), isTrue);
  });

  testWidgets('减弱动效：无滑移 / 视差 / 遮罩 / 圆角预演，结果直达', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    _useView(tester, const Size(400, 800));
    final theme = buildAppThemeData(
      ColorScheme.fromSeed(seedColor: const Color(0xFF55AA33)),
    );
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      scopedBackOwnership(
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
    expect(_topOffsetX(tester, 'second page'), 0);
    expect(_topClip(tester, 'second page').clipBehavior, Clip.none);
    expect(_topOpacity(tester, 'second page'), closeTo(1, 0.001));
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
    expect(_topOffsetX(tester, 'second page'), 0);
    expect(_topClip(tester, 'second page').clipBehavior, Clip.none);
    expect(_parentOffsetX(tester, 'root page'), 0);
    expect(_parentScrimAlpha(tester, 'root page'), closeTo(0, 0.001));

    await _sendBackGesture(tester, const MethodCall('cancelBackGesture'));
    await tester.pump();
    expect(find.text('second page'), findsOneWidget);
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
    expect(_parentOffsetX(tester, 'root page'), 0);
    expect(_parentScrimAlpha(tester, 'root page'), closeTo(0, 0.001));
    await tester.pumpAndSettle();
  });
}

void _useView(WidgetTester tester, Size size, {double dpr = 1}) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = dpr;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

double _topOffsetX(WidgetTester tester, String text) =>
    _translationOf(tester, find.text(text)).dx;

double _topScale(WidgetTester tester, String text) =>
    _scaleOf(tester, find.text(text));

double _topOpacity(WidgetTester tester, String text) {
  final opacities = tester
      .widgetList<Opacity>(
        find.ancestor(of: find.text(text), matching: find.byType(Opacity)),
      )
      .map((widget) => widget.opacity)
      .toList();
  if (opacities.isEmpty) return 1;
  return opacities.reduce((a, b) => a < b ? a : b);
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

double _parentOffsetX(WidgetTester tester, String text) =>
    _translationOf(tester, find.text(text, skipOffstage: false)).dx;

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

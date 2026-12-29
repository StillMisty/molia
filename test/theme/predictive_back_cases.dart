import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:molia/theme/app_theme.dart';
import 'package:molia/theme/page_deck_transition.dart';
import 'package:molia/widgets/cover_hero.dart';
import 'package:molia/widgets/m3e_page_route.dart';

/// Page Deck 预测返回（Android 边缘返回）的回归：
/// - 主题在默认 map 上只覆盖 Android 为共享 builder 并带 delegatedTransition；
/// - 跟手按 touchOffset 1:1 位移，顶页缩放/圆角与父页后退态同帧联动；
/// - 提交瞬间不跳回 `route.animation = 1`，取消弹簧回弹，提交只退一级；
/// - 按钮事件不预览、RTL 程序化方向镜像、减弱动效直达结果；
/// - Hero / SnackBar 共存时不打断 detector。
void main() {
  test('页面过渡在默认 map 上只覆盖 Android 为 Page Deck builder', () {
    final theme = buildAppThemeData(
      ColorScheme.fromSeed(seedColor: const Color(0xFF2196F3)),
    );

    final defaultBuilders = const PageTransitionsTheme().builders;
    final builders = theme.pageTransitionsTheme.builders;
    expect(
      builders.keys.toSet(),
      defaultBuilders.keys.toSet(),
      reason: '不要手写一份平台子集，只覆盖 Android，其余沿用默认 map',
    );
    final android = builders[TargetPlatform.android];
    expect(android, isA<PageDeckTransitionsBuilder>());
    expect(android, isNot(isA<PredictiveBackPageTransitionsBuilder>()));
    expect(
      android!.delegatedTransition,
      isNotNull,
      reason: '父页后退 / 揭示必须由 delegatedTransition 驱动',
    );
    for (final platform in defaultBuilders.keys) {
      if (platform == TargetPlatform.android) continue;
      expect(
        builders[platform],
        same(defaultBuilders[platform]),
        reason: '$platform 应保留依赖包默认 builder',
      );
    }
    expect(android.transitionDuration, M3EMotion.medium3);
    expect(android.reverseTransitionDuration, M3EMotion.medium2);
  });

  for (final withHeroAndSnackBar in <bool>[false, true]) {
    testWidgets(
      withHeroAndSnackBar
          ? 'Hero + SnackBar 下跟手仍驱动 Page Deck 与父页联动'
          : '跟手 1:1、父页联动、取消回弹与提交连续',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);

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
        expect(_topOffsetX(tester, 'second page'), closeTo(0, 0.001));
        expect(_topClip(tester, 'second page').clipBehavior, Clip.none);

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
            'touchOffset': <double>[100.0, 300.0],
            'progress': 0.35,
            'swipeEdge': 0,
          }),
        );
        expect(pageRoute.animation!.value, closeTo(0.65, 0.001));
        expect(
          _topOffsetX(tester, 'second page'),
          closeTo(95, 0.5),
          reason: '有 touchOffset 时顶页水平位移必须 1:1 跟手指（x: 5 → 100）',
        );
        expect(
          _topScale(tester, 'second page'),
          closeTo(1 - 0.12 * 0.35, 0.002),
          reason: '缩放随预测返回进度 1 → 0.88',
        );
        final topClip = _topClip(tester, 'second page');
        expect(topClip.clipBehavior, Clip.antiAlias);
        expect(
          topClip.borderRadius,
          BorderRadius.circular(M3EShapes.extraLarge * 0.35),
        );
        // 父页同步后退：缩放向 0.94、主题 scrim 压暗、略下移。
        final parentScale = _parentScale(tester, 'first page');
        expect(parentScale, lessThan(1));
        expect(parentScale, greaterThan(0.94));
        final parentOffset = _parentOffset(tester, 'first page');
        expect(parentOffset.dy, greaterThan(0));
        expect(
          _parentScrimAlpha(tester, 'first page'),
          inExclusiveRange(0, 0.18),
        );

        // 取消：弹簧回原位（允许轻微过冲），父页收回后退态，路由恢复。
        final beforeCancelParentScale = _parentScale(tester, 'first page');
        await _sendBackGesture(tester, const MethodCall('cancelBackGesture'));
        await tester.pump(const Duration(milliseconds: 16));
        final cancelingParentScale = _parentScale(tester, 'first page');
        expect(
          cancelingParentScale,
          lessThanOrEqualTo(beforeCancelParentScale),
        );
        expect(cancelingParentScale, greaterThanOrEqualTo(0.939));
        await tester.pumpAndSettle();
        expect(pageRoute.animation!.value, 1.0);
        expect(find.text('second page'), findsOneWidget);
        expect(navigatorKey.currentState!.userGestureInProgress, isFalse);
        expect(_topScale(tester, 'second page'), closeTo(1, 0.002));
        expect(_topOffsetX(tester, 'second page'), closeTo(0, 0.5));
        expect(_topClip(tester, 'second page').clipBehavior, Clip.none);

        // 提交瞬间：视觉从松手当刻连续送走，不能跳回 route.animation 对应的
        // 满幅态，父页也不能闪到终值。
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
            'touchOffset': <double>[160.0, 300.0],
            'progress': 0.5,
            'swipeEdge': 0,
          }),
        );
        final beforeCommitOffset = _topOffsetX(tester, 'second page');
        final beforeCommitScale = _topScale(tester, 'second page');
        final beforeCommitParentScale = _parentScale(tester, 'first page');
        final beforeCommitParentScrim = _parentScrimAlpha(tester, 'first page');
        await _sendBackGesture(tester, const MethodCall('commitBackGesture'));
        expect(
          _topOffsetX(tester, 'second page'),
          closeTo(beforeCommitOffset, 1.0),
          reason: '提交首帧必须接着松手位移，不能跳到满幅或屏外',
        );
        expect(
          _topScale(tester, 'second page'),
          closeTo(beforeCommitScale, 0.005),
        );
        expect(
          _parentScale(tester, 'first page'),
          closeTo(beforeCommitParentScale, 0.005),
          reason: '父页由同一会话驱动，不能因 secondaryAnimation 跳终值而闪现',
        );
        expect(
          _parentScrimAlpha(tester, 'first page'),
          closeTo(beforeCommitParentScrim, 0.01),
        );
        await tester.pump(const Duration(milliseconds: 16));
        expect(
          _topOffsetX(tester, 'second page'),
          greaterThan(beforeCommitOffset),
          reason: '提交后顶页沿拖动方向继续送出屏外',
        );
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
    expect(_topOffsetX(tester, 'second page'), closeTo(0, 0.001));
    expect(_topClip(tester, 'second page').clipBehavior, Clip.none);
  });

  testWidgets('RTL 下程序化推进 / 返回方向镜像且父页联动', (tester) async {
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
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      _topOffsetX(tester, 'second page'),
      lessThan(0),
      reason: 'RTL 推入从左侧入场',
    );
    expect(_parentScale(tester, 'root page'), lessThan(1));
    expect(_parentScrimAlpha(tester, 'root page'), greaterThan(0));
    await tester.pumpAndSettle();
    expect(_topOffsetX(tester, 'second page'), closeTo(0, 0.5));

    navigatorKey.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      _topOffsetX(tester, 'second page'),
      lessThan(0),
      reason: 'RTL 返回向左离场',
    );
    expect(_parentScale(tester, 'root page'), lessThan(1));
    await tester.pumpAndSettle();
    expect(find.text('second page'), findsNothing);
    expect(find.text('root page'), findsOneWidget);
  });

  testWidgets('减弱动效：无位移/缩放/圆角/遮罩预演，结果直达', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final theme = buildAppThemeData(
      ColorScheme.fromSeed(seedColor: const Color(0xFF2196F3)),
    );
    final navigatorKey = GlobalKey<NavigatorState>();
    Widget app({required bool reduceMotion}) => M3EMaterialApp(
      data: buildM3EThemeData(theme),
      theme: theme,
      darkTheme: theme,
      navigatorKey: navigatorKey,
      appBuilder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
        child: child!,
      ),
      home: const Scaffold(body: Center(child: Text('root page'))),
    );
    await tester.pumpWidget(app(reduceMotion: true));
    navigatorKey.currentState!.push(
      M3EPageRoute<void>(
        builder: (_) =>
            const Scaffold(body: Center(child: Text('second page'))),
      ),
    );
    await tester.pump();
    await tester.pump();
    // 推入直达：首帧即满幅，无缩放/位移/圆角。
    expect(find.text('second page'), findsOneWidget);
    expect(_topScale(tester, 'second page'), closeTo(1, 0.001));
    expect(_topOffsetX(tester, 'second page'), closeTo(0, 0.001));
    expect(_topClip(tester, 'second page').clipBehavior, Clip.none);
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
    expect(_topOffsetX(tester, 'second page'), closeTo(0, 0.001));
    expect(_topClip(tester, 'second page').clipBehavior, Clip.none);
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
    expect(find.text('second page'), findsNothing, reason: '提交直达结果');
    expect(find.text('root page'), findsOneWidget);
    expect(_parentScale(tester, 'root page'), closeTo(1, 0.001));
    await tester.pumpAndSettle();
  });
}

double _topOffsetX(WidgetTester tester, String text) =>
    _translationOf(tester, find.text(text)).dx;

double _topScale(WidgetTester tester, String text) =>
    _scaleOf(tester, find.text(text));

ClipRRect _topClip(WidgetTester tester, String text) =>
    tester.widget<ClipRRect>(
      find
          .ancestor(of: find.text(text), matching: find.byType(ClipRRect))
          .first,
    );

Offset _parentOffset(WidgetTester tester, String text) =>
    _translationOf(tester, find.text(text, skipOffstage: false));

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

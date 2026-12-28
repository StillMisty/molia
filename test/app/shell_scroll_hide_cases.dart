/// 底栏滚动隐藏的壳层宿主用例：占位落定、安全区、设置关闭恢复与骨架隔离。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:molia/app/app_shell.dart';
import 'package:molia/app/shell/shell_scroll_hide.dart';
import 'package:molia/data/settings/settings_keys.dart';
import 'package:molia/pages/favorites.dart';
import 'package:molia/pages/library.dart';
import 'package:molia/providers/nav_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/perf_app_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> pumpWithSetting(
    WidgetTester tester, {
    Size size = const Size(500, 900),
    int favoritesCount = 40,
    bool enabled = true,
    bool desktopShell = false,
    bool disableAnimations = false,
    String order = '["library","nowPlaying","favorites"]',
  }) async {
    SharedPreferences.setMockInitialValues({
      kShellNavLayout.name: '{"order":$order,"hidden":[],"home":"favorites"}',
      kShellHideBottomBarOnScroll.name: enabled,
    });
    await pumpPerfApp(
      tester,
      desktopShell: desktopShell,
      favoritesCount: favoritesCount,
      size: size,
      resetPreferences: false,
      waitForHome: false,
      disableAnimations: disableAnimations,
    );
    await pumpFrames(tester, frames: 20);
  }

  ScrollableState verticalList(WidgetTester tester) {
    final finder = find.descendant(
      of: find.byType(FavoritesPage, skipOffstage: false),
      matching: find.byType(Scrollable, skipOffstage: false),
    );
    for (var i = 0; i < finder.evaluate().length; i++) {
      final state = tester.state<ScrollableState>(finder.at(i));
      if (state.position.axis == Axis.vertical &&
          state.position.maxScrollExtent > 0) {
        return state;
      }
    }
    fail('收藏页没有可滚动的主纵向列表');
  }

  testWidgets('滚动位移 1:1 连续收起正文占位，反向立即回露，松手按方向收口', (tester) async {
    await pumpWithSetting(tester);
    final list = verticalList(tester);
    final initialPageHeight = tester.getSize(find.byType(FavoritesPage)).height;
    final barHeight = tester.getSize(find.byType(M3ENavigationBar)).height;
    expect(find.byType(M3ENavigationBar).hitTestable(), findsOneWidget);

    final hide = await tester.startGesture(
      tester.getCenter(find.byWidget(list.widget)),
    );
    // 先越过触摸 slop 并起滚，再按纯滚动增量断言 1:1 映射。
    await hide.moveBy(const Offset(0, -30));
    await tester.pump();
    await hide.moveBy(const Offset(0, -1));
    await tester.pump();
    final baselinePageHeight = tester
        .getSize(find.byType(FavoritesPage))
        .height;
    await hide.moveBy(const Offset(0, -30));
    await tester.pump();
    final partialPageHeight = tester.getSize(find.byType(FavoritesPage)).height;
    expect(
      partialPageHeight,
      closeTo(baselinePageHeight + 30, 2),
      reason: '每向下滚 1px 正文同步获得 1px',
    );
    expect(find.byType(M3ENavigationBar), findsOneWidget);
    final barIgnore = tester.widget<IgnorePointer>(
      find
          .ancestor(
            of: find.byType(M3ENavigationBar),
            matching: find.byType(IgnorePointer),
          )
          .first,
    );
    expect(barIgnore.ignoring, isTrue, reason: '半露态不接受点击');
    final barSemantics = tester.widget<ExcludeSemantics>(
      find
          .ancestor(
            of: find.byType(M3ENavigationBar),
            matching: find.byType(ExcludeSemantics),
          )
          .first,
    );
    expect(barSemantics.excluding, isTrue);

    // 反向滚动立即回露，无需过阈值或等待动画。
    await hide.moveBy(const Offset(0, 10));
    await tester.pump();
    final revealedPageHeight = tester
        .getSize(find.byType(FavoritesPage))
        .height;
    expect(
      revealedPageHeight,
      closeTo(partialPageHeight - 10, 2),
      reason: '反向 10px 立即回露 10px',
    );

    await hide.moveBy(Offset(0, -barHeight));
    await tester.pump();
    expect(
      find.byType(M3ENavigationBar),
      findsNothing,
      reason: '完全收起后底栏退出 onstage / 语义树',
    );
    final hiddenPageHeight = tester.getSize(find.byType(FavoritesPage)).height;
    expect(
      hiddenPageHeight,
      closeTo(initialPageHeight + barHeight, 1),
      reason: '完全收起把底栏高度全部还给正文',
    );
    await hide.up();
    await pumpFrames(tester, frames: 30);
    expect(find.byType(M3ENavigationBar), findsNothing);

    // 向上滚停在半露，松手按最后方向（显示）收口到完整显示。
    final show = await tester.startGesture(
      tester.getCenter(find.byWidget(list.widget)),
    );
    await show.moveBy(const Offset(0, 30));
    await tester.pump();
    await show.moveBy(const Offset(0, 1));
    await tester.pump();
    final beforeShow = tester.getSize(find.byType(FavoritesPage)).height;
    expect(beforeShow, lessThan(hiddenPageHeight));
    await show.moveBy(const Offset(0, 30));
    await tester.pump();
    expect(
      tester.getSize(find.byType(FavoritesPage)).height,
      closeTo(beforeShow - 30, 2),
    );
    expect(find.byType(M3ENavigationBar), findsOneWidget);
    await show.up();
    await pumpFrames(tester, frames: 60);
    expect(
      tester.getSize(find.byType(FavoritesPage)).height,
      closeTo(initialPageHeight, 1),
    );
    expect(find.byType(M3ENavigationBar).hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('程序滚动与横向滚动忽略；松手停在半露时继续收口', (tester) async {
    await pumpWithSetting(tester);
    final list = verticalList(tester);

    list.position.jumpTo(300);
    await pumpFrames(tester, frames: 20);
    expect(
      find.byType(M3ENavigationBar).hitTestable(),
      findsOneWidget,
      reason: 'jumpTo 程序滚动不隐藏',
    );

    final future = list.position.animateTo(
      100,
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOut,
    );
    await pumpFrames(tester, frames: 30);
    await future;
    expect(
      find.byType(M3ENavigationBar).hitTestable(),
      findsOneWidget,
      reason: 'animateTo 程序滚动不隐藏',
    );

    // 横向滚动（收藏页标题里的筛选条）不参与纵向隐藏。
    final horizontalFinder = find.descendant(
      of: find.byType(FavoritesPage),
      matching: find.byType(Scrollable),
    );
    ScrollableState? horizontal;
    for (var i = 0; i < horizontalFinder.evaluate().length; i++) {
      final state = tester.state<ScrollableState>(horizontalFinder.at(i));
      if (state.position.axis == Axis.horizontal) {
        horizontal = state;
        break;
      }
    }
    if (horizontal != null) {
      await tester.drag(find.byWidget(horizontal.widget), const Offset(-80, 0));
      await pumpFrames(tester, frames: 30);
      expect(
        find.byType(M3ENavigationBar).hitTestable(),
        findsOneWidget,
        reason: '横向滚动不隐藏底栏',
      );
    }

    // 向下拖一段停在半露后松手：方向是收起，继续补完隐藏（惯性同样推动）。
    await tester.drag(find.byWidget(list.widget), const Offset(0, -40));
    await pumpFrames(tester, frames: 60);
    expect(find.byType(M3ENavigationBar), findsNothing);
  });

  testWidgets('嵌套纵向列表滚动被忽略；主纵向列表（即使位于横向分页内）仍生效', (tester) async {
    final accepted = <double>[];
    final outer = ScrollController();
    final inner = ScrollController();
    addTearDown(() {
      outer.dispose();
      inner.dispose();
    });
    Widget nestWidget(Widget child) => M3EMaterialApp(
      data: M3EThemeData.fromMaterial(ThemeData.light()),
      theme: ThemeData.light(),
      home: Scaffold(
        body: NotificationListener<ScrollNotification>(
          onNotification: (notification) {
            final downward = shellUserScrollDownwardPixels(notification);
            if (downward != null) accepted.add(downward);
            return false;
          },
          child: child,
        ),
      ),
    );

    await tester.pumpWidget(
      nestWidget(
        ListView(
          key: const Key('outerList'),
          controller: outer,
          children: [
            const SizedBox(
              key: Key('outerHeader'),
              height: 300,
              child: Center(child: Text('outer header')),
            ),
            SizedBox(
              height: 400,
              child: ListView(
                key: const Key('innerList'),
                controller: inner,
                children: [
                  for (var i = 0; i < 20; i++)
                    SizedBox(height: 60, child: Text('inner $i')),
                ],
              ),
            ),
            const SizedBox(height: 900, child: Text('outer tail')),
          ],
        ),
      ),
    );
    await tester.pump();

    // 拖动嵌套内层纵向列表：不得产生可隐藏底栏的通知。
    await tester.drag(
      find.byKey(const Key('innerList')),
      const Offset(0, -120),
    );
    await pumpFrames(tester, frames: 10);
    expect(inner.offset, greaterThan(0), reason: '内层自身应正常滚动');
    expect(accepted, isEmpty);

    // 拖动主纵向列表：正常识别为用户向下滚动。
    await tester.drag(
      find.byKey(const Key('outerHeader')),
      const Offset(0, -120),
    );
    await pumpFrames(tester, frames: 10);
    expect(outer.offset, greaterThan(0));
    expect(accepted, isNotEmpty);
    expect(accepted.every((delta) => delta > 0), isTrue);

    // 主纵向列表位于横向整页分页内（资料库 / 播放页）仍然有效。
    accepted.clear();
    final pageController = PageController();
    final pageListController = ScrollController();
    addTearDown(() {
      pageController.dispose();
      pageListController.dispose();
    });
    await tester.pumpWidget(
      nestWidget(
        PageView(
          controller: pageController,
          children: [
            ListView(
              key: const Key('pageList'),
              controller: pageListController,
              children: [
                for (var i = 0; i < 30; i++)
                  SizedBox(height: 60, child: Text('page row $i')),
              ],
            ),
          ],
        ),
      ),
    );
    await tester.pump();
    await tester.drag(find.byKey(const Key('pageList')), const Offset(0, -120));
    await pumpFrames(tester, frames: 10);
    expect(pageListController.offset, greaterThan(0));
    expect(accepted, isNotEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('设置关闭时如正隐藏立即恢复显示', (tester) async {
    await pumpWithSetting(tester);
    final list = verticalList(tester);

    await tester.drag(find.byWidget(list.widget), const Offset(0, -240));
    await pumpFrames(tester, frames: 60);
    expect(find.byType(M3ENavigationBar), findsNothing);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(MyApp)),
    );
    await container.read(navProvider.notifier).setHideBottomBarOnScroll(false);
    await tester.pump();
    await pumpFrames(tester, frames: 60);
    expect(find.byType(M3ENavigationBar), findsOneWidget);
    expect(find.byType(M3ENavigationBar).hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('大字号 + 紧凑底栏 + 底部安全区：隐藏仍保留安全区且不溢出', (tester) async {
    tester.view
      ..padding = const FakeViewPadding(bottom: 24)
      ..viewPadding = const FakeViewPadding(bottom: 24);
    addTearDown(() {
      tester.view.resetPadding();
      tester.view.resetViewPadding();
    });
    tester.platformDispatcher.textScaleFactorTestValue = 2.0;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await pumpWithSetting(tester, size: const Size(222, 350));
    final list = verticalList(tester);
    expect(tester.takeException(), isNull);

    await tester.drag(find.byWidget(list.widget), const Offset(0, -120));
    await pumpFrames(tester, frames: 60);
    expect(find.byType(M3ENavigationBar), findsNothing);
    final pageRect = tester.getRect(find.byType(FavoritesPage));
    expect(
      pageRect.bottom,
      lessThanOrEqualTo(350 - 24 + 0.5),
      reason: '隐藏后系统底部安全区仍保留',
    );
    expect(tester.takeException(), isNull);

    // 重新显示不溢出（列表仍有滚动余量，向上滚动触发显示）。
    final gesture = await tester.startGesture(
      tester.getCenter(find.byWidget(list.widget)),
    );
    await gesture.moveBy(const Offset(0, 30));
    await tester.pump();
    await gesture.moveBy(const Offset(0, 60));
    await gesture.up();
    await pumpFrames(tester, frames: 60);
    expect(find.byType(M3ENavigationBar), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('键盘弹出不造成错误隐藏或溢出', (tester) async {
    await pumpWithSetting(tester, size: const Size(360, 800));
    expect(find.byType(M3ENavigationBar), findsOneWidget);
    tester.view.viewInsets = const FakeViewPadding(bottom: 220);
    addTearDown(tester.view.resetViewInsets);
    await pumpFrames(tester, frames: 30);
    expect(find.byType(M3ENavigationBar), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('减弱动效：底栏隐藏 / 显示直接切换相位', (tester) async {
    await pumpWithSetting(tester, disableAnimations: true);
    final list = verticalList(tester);
    final initialHeight = tester.getSize(find.byType(FavoritesPage)).height;

    final hide = await tester.startGesture(
      tester.getCenter(find.byWidget(list.widget)),
    );
    await hide.moveBy(const Offset(0, -30));
    await tester.pump();
    await hide.moveBy(const Offset(0, -80));
    await tester.pump();
    expect(find.byType(M3ENavigationBar), findsNothing);
    expect(
      tester.getSize(find.byType(FavoritesPage)).height,
      greaterThan(initialHeight),
    );
    await hide.up();
    await pumpFrames(tester, frames: 10);

    final show = await tester.startGesture(
      tester.getCenter(find.byWidget(list.widget)),
    );
    await show.moveBy(const Offset(0, 30));
    await tester.pump();
    await show.moveBy(const Offset(0, 60));
    await tester.pump();
    expect(find.byType(M3ENavigationBar), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('切页确认后恢复显示底栏', (tester) async {
    await pumpWithSetting(
      tester,
      order: '["favorites","library","nowPlaying"]',
    );
    final list = verticalList(tester);
    await tester.drag(find.byWidget(list.widget), const Offset(0, -240));
    await pumpFrames(tester, frames: 60);
    expect(find.byType(M3ENavigationBar), findsNothing);

    // 底栏隐藏时仍可横滑切页；确认后底栏恢复显示。
    final swipe = await tester.startGesture(const Offset(400, 450));
    await swipe.moveBy(const Offset(-30, 0));
    await tester.pump();
    await swipe.moveBy(const Offset(-220, 0));
    await tester.pump();
    await swipe.up();
    await pumpFrames(tester, frames: 120);
    expect(find.byType(Library), findsOneWidget);
    expect(find.byType(M3ENavigationBar), findsOneWidget);
    expect(find.byType(M3ENavigationBar).hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('导航轨与桌面骨架不挂底栏宿主、隐藏逻辑不生效', (tester) async {
    await pumpWithSetting(tester, size: const Size(800, 360), enabled: true);
    expect(find.byType(M3ENavigationRail), findsOneWidget);
    expect(find.byType(M3ENavigationBar), findsNothing);
    expect(find.byKey(const Key('shellBottomBarHost')), findsNothing);
    final list = verticalList(tester);
    await tester.drag(find.byWidget(list.widget), const Offset(0, -200));
    await pumpFrames(tester, frames: 30);
    expect(find.byType(M3ENavigationBar), findsNothing);
    expect(tester.takeException(), isNull);

    await pumpWithSetting(
      tester,
      size: const Size(1280, 900),
      enabled: true,
      desktopShell: true,
    );
    expect(find.byKey(const Key('shellBottomBarHost')), findsNothing);
    final desktopList = verticalList(tester);
    await tester.drag(find.byWidget(desktopList.widget), const Offset(0, -200));
    await pumpFrames(tester, frames: 30);
    expect(find.byType(M3ENavigationBar), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

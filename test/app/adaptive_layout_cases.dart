import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:molia/app/desktop/now_playing_bar.dart';
import 'package:molia/app/shell_chrome.dart';
import 'package:molia/l10n/app_localizations.dart';
import 'package:molia/pages/settings_page.dart';
import 'package:molia/providers/playback_provider.dart';
import 'package:molia/providers/theme_provider.dart';
import 'package:molia/widgets/adaptive_layout.dart';
import 'package:molia/widgets/desktop_layout.dart';
import 'package:molia/widgets/now_playing_layout_metrics.dart';
import 'package:molia/widgets/responsive.dart';
import 'package:molia/widgets/settings/settings_section_grid.dart';
import 'package:molia/widgets/track_row.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/cover_test_support.dart';
import '../support/provider_test_scope.dart';
import '../support/fakes.dart';
import '../support/perf_app_harness.dart';
import '../support/settings_test_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('WindowSizeClassResolver', () {
    test('边界 599 / 600 / 839 / 840', () {
      expect(WindowSizeClassResolver.resolve(599), WindowSizeClass.compact);
      expect(WindowSizeClassResolver.resolve(599.9), WindowSizeClass.compact);
      expect(WindowSizeClassResolver.resolve(600), WindowSizeClass.medium);
      expect(WindowSizeClassResolver.resolve(839), WindowSizeClass.medium);
      expect(WindowSizeClassResolver.resolve(839.9), WindowSizeClass.medium);
      expect(WindowSizeClassResolver.resolve(840), WindowSizeClass.expanded);
    });

    test('短横屏只看窗口高：479 / 480', () {
      expect(AdaptiveLayout.fromSize(800, 479).isShortViewport, isTrue);
      expect(AdaptiveLayout.fromSize(800, 480).isShortViewport, isFalse);
      expect(AdaptiveLayout.fromSize(915, 412).isShortViewport, isTrue);
      expect(AdaptiveLayout.fromSize(915, 900).isShortViewport, isFalse);
    });

    test('usesShortRailChrome：有导航轨且短视口才为真', () {
      expect(AdaptiveLayout.fromSize(222, 350).usesShortRailChrome, isFalse);
      expect(AdaptiveLayout.fromSize(480, 400).usesShortRailChrome, isFalse);
      expect(AdaptiveLayout.fromSize(599, 479).usesShortRailChrome, isFalse);
      expect(AdaptiveLayout.fromSize(600, 479).usesShortRailChrome, isTrue);
      expect(AdaptiveLayout.fromSize(800, 360).usesShortRailChrome, isTrue);
      expect(AdaptiveLayout.fromSize(915, 412).usesShortRailChrome, isTrue);
      expect(AdaptiveLayout.fromSize(600, 480).usesShortRailChrome, isFalse);
      expect(AdaptiveLayout.fromSize(800, 480).usesShortRailChrome, isFalse);
      expect(AdaptiveLayout.fromSize(915, 900).usesShortRailChrome, isFalse);
      // 派生判据不改变相等性：只由档位与短视口决定。
      expect(
        AdaptiveLayout.fromSize(600, 479),
        AdaptiveLayout.fromSize(839, 350),
      );
      expect(
        AdaptiveLayout.fromSize(600, 479),
        isNot(AdaptiveLayout.fromSize(600, 480)),
      );
    });

    test('isCompactShort：compact 且短视口才为真', () {
      expect(AdaptiveLayout.fromSize(222, 350).isCompactShort, isTrue);
      expect(AdaptiveLayout.fromSize(599, 479).isCompactShort, isTrue);
      expect(AdaptiveLayout.fromSize(500, 400).isCompactShort, isTrue);
      expect(AdaptiveLayout.fromSize(600, 479).isCompactShort, isFalse);
      expect(AdaptiveLayout.fromSize(599, 480).isCompactShort, isFalse);
      expect(AdaptiveLayout.fromSize(800, 360).isCompactShort, isFalse);
      expect(AdaptiveLayout.fromSize(915, 412).isCompactShort, isFalse);
      expect(AdaptiveLayout.fromSize(900, 900).isCompactShort, isFalse);
      // 派生判据不改变相等性：只由档位与短视口决定。
      expect(
        AdaptiveLayout.fromSize(222, 350),
        AdaptiveLayout.fromSize(599, 479),
      );
      expect(
        AdaptiveLayout.fromSize(222, 350),
        isNot(AdaptiveLayout.fromSize(222, 480)),
      );
    });

    test('表格列只看内容宽，不看桌面平台标记', () {
      DesktopLayout layout({required bool desktop, required double width}) =>
          DesktopLayout(
            isDesktopPlatform: desktop,
            windowWidth: width,
            railWidth: 96,
            child: const SizedBox.shrink(),
          );
      expect(layout(desktop: false, width: 840).tableColumns, isTrue);
      expect(layout(desktop: true, width: 840).tableColumns, isTrue);
      expect(layout(desktop: true, width: 720).tableColumns, isFalse);
      expect(layout(desktop: false, width: 720).tableColumns, isFalse);
    });

    test('结构判据只由宽度档位决定', () {
      expect(libraryBrowseUsesSplitLayout(WindowSizeClass.medium), isFalse);
      expect(libraryBrowseUsesSplitLayout(WindowSizeClass.expanded), isTrue);
    });

    test('播放页宽版式：expanded，或 medium 短横屏', () {
      // 竖屏照旧只看宽度档位。
      expect(
        usesWideNowPlayingLayout(AdaptiveLayout.fromSize(839, 900)),
        isFalse,
      );
      expect(
        usesWideNowPlayingLayout(AdaptiveLayout.fromSize(840, 900)),
        isTrue,
      );
      // 手机横屏：medium 也走两栏，compact 仍单栏。
      expect(
        usesWideNowPlayingLayout(AdaptiveLayout.fromSize(915, 412)),
        isTrue,
      );
      expect(
        usesWideNowPlayingLayout(AdaptiveLayout.fromSize(800, 360)),
        isTrue,
      );
      expect(
        usesWideNowPlayingLayout(AdaptiveLayout.fromSize(640, 360)),
        isTrue,
      );
      expect(
        usesWideNowPlayingLayout(AdaptiveLayout.fromSize(480, 400)),
        isFalse,
      );
    });

    test('桌面播放页左栏：内容宽充足保持 480，不足优先保右栏 420', () {
      // 900 窗口 − 96 导航轨 = 804 → 左 384 / 右 420。
      expect(desktopNowPlayingPlayerWidth(804), 384);
      expect(desktopNowPlayingPlayerWidth(840), 420);
      expect(desktopNowPlayingPlayerWidth(900), 480);
      expect(desktopNowPlayingPlayerWidth(904), 480);
      expect(desktopNowPlayingPlayerWidth(1184), 480);
      // 极窄值不返回大于内容宽的宽度。
      expect(desktopNowPlayingPlayerWidth(300), 300);
      expect(desktopNowPlayingPlayerWidth(0), 0);
    });
  });

  group('移动壳层导航档位', () {
    testWidgets('500 底栏、720 导航轨、900 导航轨且无底栏', (tester) async {
      await pumpPerfApp(
        tester,
        desktopShell: false,
        favoritesCount: 3,
        size: const Size(500, 900),
      );
      expect(find.byType(M3ENavigationBar), findsOneWidget);
      expect(find.byType(M3ENavigationRail), findsNothing);
    });

    testWidgets('720 宽用导航轨', (tester) async {
      await pumpPerfApp(
        tester,
        desktopShell: false,
        favoritesCount: 3,
        size: const Size(720, 900),
      );
      expect(find.byType(M3ENavigationRail), findsOneWidget);
      expect(find.byType(M3ENavigationBar), findsNothing);
    });

    testWidgets('900 宽保持导航轨', (tester) async {
      await pumpPerfApp(
        tester,
        desktopShell: false,
        favoritesCount: 3,
        size: const Size(900, 900),
      );
      expect(find.byType(M3ENavigationRail), findsOneWidget);
      expect(find.byType(M3ENavigationBar), findsNothing);
    });
  });

  group('收藏页合集入口', () {
    testWidgets('840 宽也只用标题弹层，不再出合集左栏', (tester) async {
      await pumpPerfApp(
        tester,
        desktopShell: false,
        favoritesCount: 3,
        size: const Size(840, 900),
      );
      expect(find.byKey(const Key('collectionSplitView')), findsNothing);
      expect(find.byKey(const Key('favoritesHeaderOverflow')), findsOneWidget);
    });
  });

  group('播放页宽版式', () {
    testWidgets('840 宽用宽版式', (tester) async {
      await pumpPerfApp(
        tester,
        desktopShell: false,
        favoritesCount: 3,
        size: const Size(840, 900),
      );
      await tester.tap(find.text('播放').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byKey(const Key('wideNowPlayingLayout')), findsOneWidget);
      expect(find.byKey(const Key('singlePaneNowPlaying')), findsNothing);
    });

    testWidgets('839 宽保持单栏播放页', (tester) async {
      await pumpPerfApp(
        tester,
        desktopShell: false,
        favoritesCount: 3,
        size: const Size(839, 900),
      );
      await tester.tap(find.text('播放').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byKey(const Key('singlePaneNowPlaying')), findsOneWidget);
      expect(find.byKey(const Key('wideNowPlayingLayout')), findsNothing);
    });
  });

  group('短横屏', () {
    for (final size in const [Size(915, 412), Size(800, 360), Size(640, 360)]) {
      testWidgets('${size.width.toInt()}×${size.height.toInt()} 播放页走两栏', (
        tester,
      ) async {
        await pumpPerfApp(
          tester,
          desktopShell: false,
          favoritesCount: 3,
          size: size,
        );
        await tester.tap(find.text('播放').last);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        expect(find.byKey(const Key('wideNowPlayingLayout')), findsOneWidget);
        expect(find.byKey(const Key('singlePaneNowPlaying')), findsNothing);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('800×360 + 键盘 + 200% 字号：资料库搜索不溢出', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2.0;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await pumpPerfApp(
        tester,
        desktopShell: false,
        favoritesCount: 3,
        size: const Size(800, 360),
      );
      await tester.tap(find.text('发现').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));

      tester.view.viewInsets = const FakeViewPadding(bottom: 180);
      addTearDown(tester.view.resetViewInsets);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(tester.takeException(), isNull);
    });

    testWidgets('左右安全区：短横屏导航轨让开，logo / 设置留在轨内', (tester) async {
      tester.view.padding = const FakeViewPadding(left: 64, right: 64);
      addTearDown(tester.view.resetPadding);
      await pumpPerfApp(
        tester,
        desktopShell: false,
        favoritesCount: 3,
        size: const Size(915, 412),
      );

      final rail = find.byType(M3ENavigationRail);
      final railRect = tester.getRect(rail);
      expect(railRect.left, 64);
      final logo = find.descendant(
        of: rail,
        matching: find.byKey(const Key('shellRailBrandMark')),
      );
      expect(logo, findsOneWidget);
      expect(tester.getRect(logo).center.dx, closeTo(railRect.center.dx, 0.5));
      final settings = find.descendant(
        of: rail,
        matching: find.byKey(ShellChrome.settingsButtonKey),
      );
      expect(settings, findsOneWidget);
      expect(settings.hitTestable(), findsOneWidget);
      expect(
        tester.getRect(settings).center.dx,
        closeTo(railRect.center.dx, 0.5),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('竖屏旋转到横屏：播放页切两栏且无异常', (tester) async {
      await pumpPerfApp(
        tester,
        desktopShell: false,
        favoritesCount: 3,
        size: const Size(412, 915),
      );
      await tester.tap(find.text('播放').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byKey(const Key('singlePaneNowPlaying')), findsOneWidget);

      tester.view.physicalSize = const Size(915, 412);
      // 播放页有常驻波浪进度等持续动画，不能 pumpAndSettle；按固定帧推进。
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byKey(const Key('wideNowPlayingLayout')), findsOneWidget);
      expect(find.byKey(const Key('singlePaneNowPlaying')), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('桌面壳层窄窗口', () {
    testWidgets('480 宽：紧凑底栏 + 单栏播放页，无溢出', (tester) async {
      await pumpPerfApp(
        tester,
        desktopShell: true,
        favoritesCount: 3,
        size: const Size(480, 800),
      );
      expect(find.byKey(DesktopNowPlayingBar.compactKey), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('播放').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byKey(const Key('singlePaneNowPlaying')), findsOneWidget);
      expect(find.byKey(const Key('desktopNowPlayingLayout')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('900 宽：完整底栏 + 桌面两栏播放页', (tester) async {
      await pumpPerfApp(
        tester,
        desktopShell: true,
        favoritesCount: 3,
        size: const Size(900, 800),
      );
      expect(find.byKey(DesktopNowPlayingBar.compactKey), findsNothing);

      await tester.tap(find.text('播放').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byKey(const Key('desktopNowPlayingLayout')), findsOneWidget);
      expect(find.byKey(const Key('singlePaneNowPlaying')), findsNothing);
      expect(
        tester.getSize(find.byKey(const Key('desktopPlayerColumn'))).width,
        384,
        reason: '900 − 96 内容宽 804：左栏给右栏让到 384',
      );
      expect(
        tester.getSize(find.byKey(const Key('desktopSidePane'))).width,
        420,
        reason: '右栏（队列/歌词/信息）保底 420',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('1280 宽：左栏保持 480，右栏吃余量', (tester) async {
      await pumpPerfApp(
        tester,
        desktopShell: true,
        favoritesCount: 3,
        size: const Size(1280, 800),
      );
      await tester.tap(find.text('播放').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(
        tester.getSize(find.byKey(const Key('desktopPlayerColumn'))).width,
        480,
      );
      expect(
        tester.getSize(find.byKey(const Key('desktopSidePane'))).width,
        greaterThanOrEqualTo(420),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('480 宽 200% 字号无溢出', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2.0;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await pumpPerfApp(
        tester,
        desktopShell: true,
        favoritesCount: 3,
        size: const Size(480, 800),
      );
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('播放').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(tester.takeException(), isNull);
    });
  });

  group('200% 字号', () {
    testWidgets('收藏页与播放页在 2.0 倍字号下不溢出', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2.0;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await pumpPerfApp(
        tester,
        desktopShell: false,
        favoritesCount: 3,
        size: const Size(900, 900),
      );
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('播放').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('wideNowPlayingLayout')), findsOneWidget);
      expect(
        find.textContaining('Queue Artist 0'),
        findsWidgets,
        reason: '200% 字号下作者行重排而不是隐藏',
      );
    });
  });

  group('设置两列', () {
    late ThemeProvider theme;
    late PlaybackProvider playback;
    late ProviderTestScope scope;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      final registry = testSettingsRegistry();
      attachStaticSettingsForTest(registry);
      scope = ProviderTestScope(registry: registry);
      theme = scope.theme;
      await theme.preferencesReady;
      playback = buildTestPlaybackProvider(
        settings: registry,
        facade: FakePlaybackFacade(),
      );
      await playback.preferencesReady;
      scope.put<PlaybackProvider>(playback);
      putCoverStore(scope);
    });

    tearDown(() {
      playback.dispose();
    });

    Future<void> pumpSettings(
      WidgetTester tester,
      double width, {
      double? localWidth,
    }) async {
      tester.view.physicalSize = Size(width, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await tester.pumpWidget(
        scope.wrap(
          M3EMaterialApp(
            data: M3EThemeData.fromMaterial(ThemeData.light()),
            theme: ThemeData.light(),
            locale: const Locale('zh'),
            localizationsDelegates: const [
              AppLocalizations.delegate,
              ...GlobalMaterialLocalizations.delegates,
            ],
            supportedLocales: const [Locale('zh')],
            home: Scaffold(
              body: localWidth == null
                  ? const SettingsPage()
                  : Center(
                      child: SizedBox(
                        width: localWidth,
                        height: 900,
                        child: AdaptiveLayoutScope.local(
                          child: const SettingsPage(),
                        ),
                      ),
                    ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('839 单列、840 两列', (tester) async {
      await pumpSettings(tester, 839);
      var grid = tester.widget<SettingsSectionGrid>(
        find.byType(SettingsSectionGrid),
      );
      expect(grid.twoColumn, isFalse);

      await pumpSettings(tester, 840);
      grid = tester.widget<SettingsSectionGrid>(
        find.byType(SettingsSectionGrid),
      );
      expect(grid.twoColumn, isTrue);
    });

    testWidgets('弹层按自身宽度决定两列，不读整窗宽度', (tester) async {
      await pumpSettings(tester, 1200, localWidth: 500);
      var grid = tester.widget<SettingsSectionGrid>(
        find.byType(SettingsSectionGrid),
      );
      expect(grid.twoColumn, isFalse);

      await pumpSettings(tester, 1200, localWidth: 900);
      grid = tester.widget<SettingsSectionGrid>(
        find.byType(SettingsSectionGrid),
      );
      expect(grid.twoColumn, isTrue);
    });

    testWidgets('2.0 倍字号无溢出', (tester) async {
      await pumpSettings(tester, 840);
      tester.platformDispatcher.textScaleFactorTestValue = 2.0;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });

  // 桌面拖拽窗口时尺寸每个像素都在变；这些作用域把「逐像素」收窄到
  // 「跨档位 / 跨阈值」。回归住它，避免有人把原始宽加回相等性 / 通知判据。
  group('窗口逐像素变化不通知', () {
    Widget wrap(Size size, Widget child) => Directionality(
      textDirection: TextDirection.ltr,
      child: MediaQuery(
        data: MediaQueryData(size: size),
        child: child,
      ),
    );

    testWidgets('AdaptiveLayoutScope.host：同档位不重建，跨 840 / 480 才重建', (
      tester,
    ) async {
      var builds = 0;
      AdaptiveLayout? layout;
      final host = AdaptiveLayoutScope.host(
        child: Builder(
          builder: (context) {
            builds++;
            layout = AdaptiveLayoutScope.of(context);
            return const SizedBox.shrink();
          },
        ),
      );

      await tester.pumpWidget(wrap(const Size(900, 900), host));
      expect(builds, 1);
      expect(layout!.isExpanded, isTrue);

      await tester.pumpWidget(wrap(const Size(899, 899), host));
      expect(builds, 1, reason: '同一档位内逐像素变化不应重建');
      expect(layout!.isExpanded, isTrue);

      await tester.pumpWidget(wrap(const Size(839, 900), host));
      expect(builds, 2);
      expect(layout!.sizeClass, WindowSizeClass.medium);

      await tester.pumpWidget(wrap(const Size(600, 479), host));
      expect(builds, 3, reason: '短横屏翻转也要通知');
      expect(layout!.isShortViewport, isTrue);
    });

    testWidgets('ViewportClassScope.host：同档位不重建，跨 900 才重建', (tester) async {
      var builds = 0;
      double? padding;
      final host = ViewportClassScope.host(
        child: Builder(
          builder: (context) {
            builds++;
            padding = context
                .layoutType(ResponsivePageType.browse)
                .horizontalPadding;
            return const SizedBox.shrink();
          },
        ),
      );

      await tester.pumpWidget(wrap(const Size(1000, 900), host));
      expect(builds, 1);
      expect(padding, 24);

      await tester.pumpWidget(wrap(const Size(999, 899), host));
      expect(builds, 1, reason: 'desktop 档内逐像素变化不应重建');

      await tester.pumpWidget(wrap(const Size(899, 899), host));
      expect(builds, 2);
      expect(padding, 24);
    });

    test('DesktopLayout：原始宽不参与通知，表格判据翻转才通知', () {
      DesktopLayout make(double width) => DesktopLayout(
        isDesktopPlatform: true,
        windowWidth: width,
        railWidth: 96,
        child: const SizedBox.shrink(),
      );

      // 内容宽 = 窗口宽 − 96：720 是标准表格列阈值，812 是播放历史档。
      expect(make(815).tableColumns, isFalse);
      expect(make(816).tableColumns, isTrue);
      expect(make(816).updateShouldNotify(make(815)), isTrue);
      expect(make(816).updateShouldNotify(make(817)), isFalse);
      expect(make(907).tableColumnsFor(TrackRowColumnSpec.history), isFalse);
      expect(make(908).tableColumnsFor(TrackRowColumnSpec.history), isTrue);
      expect(make(908).updateShouldNotify(make(907)), isTrue);
    });

    test('AdaptiveLayout：相等性只看档位与短横屏', () {
      expect(
        AdaptiveLayout.fromSize(900, 900),
        AdaptiveLayout.fromSize(999, 880),
      );
      expect(
        AdaptiveLayout.fromSize(900, 900),
        isNot(AdaptiveLayout.fromSize(839, 900)),
      );
      expect(
        AdaptiveLayout.fromSize(900, 460),
        isNot(AdaptiveLayout.fromSize(900, 900)),
      );
    });
  });
}

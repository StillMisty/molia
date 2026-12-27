import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:molia/app/shell_app_bar.dart';
import 'package:molia/app/shell_chrome.dart';
import 'package:molia/pages/favorites.dart';
import 'package:molia/pages/library.dart';
import 'package:molia/pages/nowplaying.dart';
import 'package:molia/pages/settings_page.dart';
import 'package:molia/widgets/now_playing_summary.dart';
import 'package:molia/widgets/player_morph.dart';

import '../support/perf_app_harness.dart';

/// 紧凑壳层用例：极窄 / 短横屏下的底栏档位、顶栏迷你播放器与工具行高度。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> pumpMobile(
    WidgetTester tester,
    Size size, {
    int favoritesCount = 3,
  }) async {
    await pumpPerfApp(
      tester,
      desktopShell: false,
      favoritesCount: favoritesCount,
      size: size,
      waitForHome: false,
    );
    await pumpFrames(tester, frames: 10);
  }

  Finder inShellBar(Finder matching) =>
      find.descendant(of: find.byType(ShellAppBar), matching: matching);

  group('顶栏迷你播放器宽度策略', () {
    test('阈值由最小可读标题与固定动作宽推导', () {
      final minWidth = ShellChrome.miniBarNextMinWidth;
      expect(ShellChrome.showsMiniBarNext(minWidth - 0.1), isFalse);
      expect(ShellChrome.showsMiniBarNext(minWidth), isTrue);
      expect(ShellChrome.showsMiniBarNext(double.infinity), isTrue);
      // 222 宽标题行可用宽约 190：隐藏下一首；360 宽约 328：保留。
      expect(ShellChrome.showsMiniBarNext(222 - 32), isFalse);
      expect(ShellChrome.showsMiniBarNext(360 - 32), isTrue);
    });

    testWidgets('222×350：省略下一首，保留封面/歌名/播放/设置且不溢出', (tester) async {
      await pumpMobile(tester, const Size(222, 350));

      expect(find.byKey(const Key('shellBarNext')), findsNothing);
      expect(find.byKey(const Key('shellBarPlayPause')), findsOneWidget);
      expect(
        find.byKey(const Key('shellBarPlayPause')).hitTestable(),
        findsOneWidget,
      );
      expect(
        inShellBar(find.byIcon(Icons.settings_rounded)).hitTestable(),
        findsOneWidget,
      );

      final title = inShellBar(find.text('Queue Track 0'));
      final artist = inShellBar(find.text('Queue Artist 0'));
      expect(title, findsOneWidget);
      expect(artist, findsOneWidget);
      for (final finder in [title, artist]) {
        final text = tester.widget<Text>(finder);
        expect(text.maxLines, 1);
        expect(text.overflow, TextOverflow.ellipsis);
        expect(
          tester.getRect(finder).right,
          lessThanOrEqualTo(
            tester.getRect(find.byType(ShellAppBar)).right + 0.5,
          ),
        );
      }

      await tester.tap(find.byKey(const Key('shellBarPlayPause')));
      await tester.pump();
      expect(tester.takeException(), isNull);
    });

    testWidgets('360×640：全宽恢复下一首且顶栏无溢出', (tester) async {
      await pumpMobile(tester, const Size(360, 640));

      expect(find.byKey(const Key('shellBarPlayPause')), findsOneWidget);
      expect(find.byKey(const Key('shellBarNext')), findsOneWidget);
      expect(
        find.byKey(const Key('shellBarNext')).hitTestable(),
        findsOneWidget,
      );
      expect(inShellBar(find.text('Queue Track 0')), findsOneWidget);
      expect(inShellBar(find.text('Queue Artist 0')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('宽度从 222 拉到 360：下一首按可用宽恢复', (tester) async {
      await pumpMobile(tester, const Size(222, 350));
      expect(find.byKey(const Key('shellBarNext')), findsNothing);

      tester.view.physicalSize = const Size(360, 640);
      await tester.pump();
      await pumpFrames(tester, frames: 5);

      expect(find.byKey(const Key('shellBarNext')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('工具行高度与导航档位', () {
    testWidgets('222×350 compact short：48dp 工具行 + small 底栏', (tester) async {
      await pumpMobile(tester, const Size(222, 350));

      final appBar = tester.widget<ShellAppBar>(find.byType(ShellAppBar));
      expect(appBar.toolbarHeight, ShellAppBar.compactToolbarHeight);
      expect(
        tester.getSize(find.byType(ShellAppBar)).height,
        ShellAppBar.compactToolbarHeight + 10,
      );
      expect(find.byType(M3ENavigationRail), findsNothing);
      expect(find.byKey(const Key('shellRailBrandMark')), findsNothing);
      final bar = tester.widget<M3ENavigationBar>(
        find.byType(M3ENavigationBar),
      );
      expect(bar.size, M3ENavBarSize.small);
      expect(tester.takeException(), isNull);
    });

    testWidgets('500×900 compact 非 short：56dp 工具行 + medium 底栏', (tester) async {
      await pumpMobile(tester, const Size(500, 900));

      final appBar = tester.widget<ShellAppBar>(find.byType(ShellAppBar));
      expect(appBar.toolbarHeight, ShellAppBar.defaultToolbarHeight);
      expect(
        tester.getSize(find.byType(ShellAppBar)).height,
        ShellAppBar.defaultToolbarHeight + 10,
      );
      final bar = tester.widget<M3ENavigationBar>(
        find.byType(M3ENavigationBar),
      );
      expect(bar.size, M3ENavBarSize.medium);
      expect(find.byKey(const Key('shellBarNext')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('800×360 短横屏：撤掉顶栏，导航轨含 logo 与设置', (tester) async {
      await pumpMobile(tester, const Size(800, 360));

      expect(find.byType(M3ENavigationRail), findsOneWidget);
      expect(find.byType(M3ENavigationBar), findsNothing);
      expect(find.byType(ShellAppBar), findsNothing);
      expect(find.byKey(const Key('shellBarPlayerSummary')), findsNothing);
      expect(find.byKey(const Key('shellBarPlayPause')), findsNothing);
      expect(find.byKey(const Key('shellBarNext')), findsNothing);

      final rail = find.byType(M3ENavigationRail);
      final railRect = tester.getRect(rail);
      final logo = find.descendant(
        of: rail,
        matching: find.byKey(const Key('shellRailBrandMark')),
      );
      expect(logo, findsOneWidget);
      expect(tester.getRect(logo).center.dx, closeTo(railRect.center.dx, 0.5));
      expect(
        tester.getRect(logo).center.dy,
        lessThan(railRect.center.dy),
        reason: '品牌标志在导轨顶部',
      );

      final settings = find.descendant(
        of: rail,
        matching: find.byKey(ShellChrome.settingsButtonKey),
      );
      expect(settings, findsOneWidget);
      expect(settings.hitTestable(), findsOneWidget);
      expect(
        tester.getRect(settings).center.dy,
        greaterThan(railRect.center.dy),
        reason: '设置按钮在导轨底部',
      );
      expect(tester.takeException(), isNull);

      await tester.tap(settings);
      await pumpFrames(tester, frames: 60);
      expect(find.byType(SettingsPage), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('800×480（高度到 480 不算短视口）保留顶栏与迷你播放器', (tester) async {
      await pumpMobile(tester, const Size(800, 480));

      expect(find.byType(ShellAppBar), findsOneWidget);
      final appBar = tester.widget<ShellAppBar>(find.byType(ShellAppBar));
      expect(appBar.toolbarHeight, ShellAppBar.defaultToolbarHeight);
      expect(find.byKey(const Key('shellBarPlayerSummary')), findsOneWidget);
      expect(find.byKey(const Key('shellBarPlayPause')), findsOneWidget);
      expect(
        inShellBar(find.byKey(ShellChrome.settingsButtonKey)).hitTestable(),
        findsOneWidget,
      );
      expect(find.byKey(const Key('shellRailBrandMark')), findsNothing);
      final rail = find.byType(M3ENavigationRail);
      expect(
        find.descendant(
          of: rail,
          matching: find.byKey(ShellChrome.settingsButtonKey),
        ),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('800×360 + 200% 字号：导轨不溢出且设置可点', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2.0;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await pumpMobile(tester, const Size(800, 360));

      expect(find.byType(ShellAppBar), findsNothing);
      final rail = find.byType(M3ENavigationRail);
      expect(rail, findsOneWidget);
      final settings = find.descendant(
        of: rail,
        matching: find.byKey(ShellChrome.settingsButtonKey),
      );
      expect(settings.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(settings);
      await pumpFrames(tester, frames: 60);
      expect(find.byType(SettingsPage), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('800×360 + 顶部 / 底部 inset：导轨通顶通底、设置不压手势条', (tester) async {
      tester.view.padding = const FakeViewPadding(top: 24, bottom: 20);
      addTearDown(tester.view.resetPadding);
      await pumpMobile(tester, const Size(800, 360));

      expect(find.byType(ShellAppBar), findsNothing);
      final rail = find.byType(M3ENavigationRail);
      final railRect = tester.getRect(rail);
      expect(railRect.top, 0);
      expect(railRect.bottom, 360);

      final logo = find.descendant(
        of: rail,
        matching: find.byKey(const Key('shellRailBrandMark')),
      );
      expect(tester.getRect(logo).top, greaterThanOrEqualTo(24));
      expect(
        tester.getRect(find.byType(FavoritesPage)).top,
        closeTo(24, 0.5),
        reason: '顶栏撤掉后正文自己让开状态栏',
      );

      final settings = find.descendant(
        of: rail,
        matching: find.byKey(ShellChrome.settingsButtonKey),
      );
      expect(settings.hitTestable(), findsOneWidget);
      final settingsTop = tester.getRect(settings).top;
      expect(tester.getRect(settings).bottom, lessThanOrEqualTo(340.5));
      for (final label in const ['发现', '播放', '收藏']) {
        final destination = find.descendant(
          of: rail,
          matching: find.text(label),
        );
        expect(destination, findsOneWidget);
        expect(destination.hitTestable(), findsOneWidget);
        final rect = tester.getRect(destination);
        expect(rect.top, greaterThanOrEqualTo(railRect.top));
        expect(rect.bottom, lessThanOrEqualTo(railRect.bottom));
        expect(
          rect.bottom,
          lessThanOrEqualTo(settingsTop + 0.5),
          reason: '$label 不应与底部设置按钮重叠',
        );
      }
      expect(tester.takeException(), isNull);

      await tester.tap(settings);
      await pumpFrames(tester, frames: 60);
      expect(find.byType(SettingsPage), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('200% 字号 + 222×350：工具行按字号缩放且不溢出', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2.0;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await pumpMobile(tester, const Size(222, 350));

      final appBar = tester.widget<ShellAppBar>(find.byType(ShellAppBar));
      expect(appBar.toolbarHeight, ShellAppBar.compactToolbarHeight * 2);
      expect(
        tester.getSize(find.byType(ShellAppBar)).height,
        ShellAppBar.compactToolbarHeight * 2 + 10,
      );
      expect(find.byKey(const Key('shellBarNext')), findsNothing);
      expect(find.byKey(const Key('shellBarPlayPause')), findsOneWidget);
      expect(
        inShellBar(find.byIcon(Icons.settings_rounded)).hitTestable(),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('短横屏导航轨', () {
    testWidgets('800×360 进播放页再切回其它目的地：锚点缺失走兜底、无异常残留', (tester) async {
      await pumpMobile(tester, const Size(800, 360));
      final rail = find.byType(M3ENavigationRail);
      final playerIcon = find.descendant(
        of: rail,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Icon &&
              (widget.icon == Icons.music_note_rounded ||
                  widget.icon == Icons.music_note_outlined),
        ),
      );
      await tester.tap(playerIcon.first);
      await pumpFrames(tester, frames: 90);
      expect(find.byType(NowPlaying), findsOneWidget);
      expect(find.byType(PlayerMorphFlight), findsNothing);
      expect(tester.takeException(), isNull);

      await tester.tap(
        find.descendant(
          of: rail,
          matching: find.byIcon(Icons.library_music_outlined),
        ),
      );
      await pumpFrames(tester, frames: 120);
      expect(find.byType(PlayerMorphFlight), findsNothing);
      expect(find.byType(Library), findsOneWidget);
      expect(find.byType(ShellAppBar), findsNothing);
      expect(tester.takeException(), isNull);

      tester.view.physicalSize = const Size(800, 480);
      await tester.pump();
      await pumpFrames(tester, frames: 30);
      expect(find.byType(ShellAppBar), findsOneWidget);
      expect(find.byKey(const Key('shellBarPlayerSummary')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('播放页品牌位', () {
    testWidgets('222×350 展开态：应用名省略，封面与设置保持可点', (tester) async {
      await pumpMobile(tester, const Size(222, 350));
      final nav = find.byType(M3ENavigationBar);
      final nowPlayingIcon = find.descendant(
        of: nav,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Icon &&
              (widget.icon == Icons.music_note_rounded ||
                  widget.icon == Icons.music_note_outlined),
        ),
      );
      await tester.tap(nowPlayingIcon.first);
      await pumpFrames(tester, frames: 90);

      expect(find.byKey(const Key('shellBarPlayPause')), findsNothing);
      final brandTitle = inShellBar(find.text('Molia'));
      expect(brandTitle, findsOneWidget);
      final titleText = tester.widget<Text>(brandTitle);
      expect(titleText.maxLines, 1);
      expect(titleText.overflow, TextOverflow.ellipsis);

      final cover = inShellBar(find.byType(NowPlayingCover));
      expect(cover, findsOneWidget);
      expect(
        tester.getSize(cover),
        const Size(ShellChrome.miniBarCoverSize, ShellChrome.miniBarCoverSize),
      );
      expect(
        inShellBar(find.byIcon(Icons.settings_rounded)).hitTestable(),
        findsOneWidget,
      );
      expect(
        tester.getSize(find.byType(ShellAppBar)).height,
        ShellAppBar.compactToolbarHeight + 10,
      );
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('480×400 桌面单栏 + 200% 字号：进播放页不溢出', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2.0;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await pumpPerfApp(
      tester,
      desktopShell: true,
      favoritesCount: 3,
      size: const Size(480, 400),
    );
    await pumpFrames(tester, frames: 20);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('播放').last);
    await pumpFrames(tester, frames: 90);
    expect(tester.takeException(), isNull);
  });
}

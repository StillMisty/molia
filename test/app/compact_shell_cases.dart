import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:molia/app/shell_app_bar.dart';
import 'package:molia/app/shell_chrome.dart';
import 'package:molia/widgets/now_playing_summary.dart';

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

    testWidgets('800×360 横屏：导航轨、无底栏、顶栏不缩到 48', (tester) async {
      await pumpMobile(tester, const Size(800, 360));

      expect(find.byType(M3ENavigationRail), findsOneWidget);
      expect(find.byType(M3ENavigationBar), findsNothing);
      final appBar = tester.widget<ShellAppBar>(find.byType(ShellAppBar));
      expect(appBar.toolbarHeight, ShellAppBar.defaultToolbarHeight);
      expect(
        tester.getSize(find.byType(ShellAppBar)).height,
        ShellAppBar.defaultToolbarHeight + 10,
      );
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

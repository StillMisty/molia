/// 播放页小窗聚焦态 / 短横屏 / 歌词度量回归。
library;

import 'dart:ui' show Tristate;

import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:molia/domain/models/lyric_line.dart';
import 'package:molia/domain/models/playback.dart';
import 'package:molia/domain/models/track.dart';
import 'package:molia/l10n/app_localizations.dart';
import 'package:molia/pages/nowplaying.dart';
import 'package:molia/providers/library_provider.dart';
import 'package:molia/providers/lyrics_provider.dart';
import 'package:molia/providers/playback_provider.dart';
import 'package:molia/services/lyrics_display/lyrics_display_settings.dart';
import 'package:molia/widgets/adaptive_layout.dart';
import 'package:molia/widgets/lyrics/lyrics_layout_metrics.dart';
import 'package:molia/widgets/lyrics_scroll_policy.dart';
import 'package:molia/widgets/mdtab.dart';
import 'package:molia/widgets/now_playing_controller.dart';
import 'package:molia/widgets/now_playing_layout_metrics.dart';
import 'package:molia/widgets/player.dart';
import 'package:molia/widgets/settings/settings_tiles.dart';
import 'package:molia/widgets/track_row.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/cover_test_support.dart';
import '../support/fake_library_repository.dart';
import '../support/fakes.dart';
import '../support/lyrics_test_support.dart';
import '../support/perf_app_harness.dart';
import '../support/provider_test_scope.dart';
import '../support/settings_test_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeLibraryRepository repository;
  late FakePlaybackFacade backend;
  late PlaybackProvider playback;
  late LibraryProvider library;
  late LyricsDisplaySettings display;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    repository = FakeLibraryRepository();
    backend = FakePlaybackFacade();
    playback = buildTestPlaybackProvider(
      facade: backend,
      libraryRepository: repository,
    );
    library = LibraryProvider(
      repository: repository,
      playbackProvider: playback,
    );
    display = LyricsDisplaySettings(settings: testSettingsRegistry());
  });

  tearDown(() async {
    display.dispose();
    library.dispose();
    playback.dispose();
    await repository.dispose();
  });

  Track track(String id) => Track(
    id: TrackId('kw', id),
    title: 'Compact Song $id',
    artists: const [Artist(name: 'Compact Artist')],
    origin: TrackOrigin.builtin,
  );

  Future<void> pumpFrames(WidgetTester tester, {int frames = 60}) async {
    const steps = 16;
    if (frames <= steps) {
      for (var i = 0; i < frames; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      return;
    }
    final total = const Duration(milliseconds: 16) * frames;
    final step = total ~/ steps;
    for (var i = 0; i < steps; i++) {
      await tester.pump(step);
    }
  }

  Finder dotFinder(int index) => find
      .descendant(
        of: find.byType(LyricsQueueDots),
        matching: find.byWidgetPredicate(
          (widget) => widget is GestureDetector && widget.onTap != null,
        ),
      )
      .at(index);

  /// 底栏「播放」目的地（已选中时是实心音符）。
  Finder navPlayerDestination() => find
      .descendant(
        of: find.byType(M3ENavigationBar),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Icon &&
              (widget.icon == Icons.music_note_rounded ||
                  widget.icon == Icons.music_note_outlined),
        ),
      )
      .first;

  Finder inNowPlaying(Finder matching) =>
      find.descendant(of: find.byType(NowPlaying), matching: matching);

  /// 直接挂载播放页（不经过壳层 chrome）：适合验证页面自身在给定约束 /
  /// 字号 / 歌词数据下的布局，不依赖其它工作流的壳层修复进度。
  Future<void> pumpPlayerHarness(
    WidgetTester tester, {
    required Size size,
    double textScale = 1,
    double topInset = 0,
    double bottomInset = 0,
    LyricsState? lyrics,
    Duration position = const Duration(seconds: 31),
    bool desktopLayout = false,
  }) async {
    final current = track('1');
    backend.emit(
      PlaybackSnapshot(
        current: current,
        queue: [current],
        currentIndex: 0,
        isPlaying: true,
        duration: const Duration(minutes: 3),
      ),
      position: position,
    );
    final state =
        lyrics ??
        const LyricsState(trackId: 'kw:1', status: LyricsStatus.ready);
    final scope = ProviderTestScope(overrides: [fixedLyricsOverride(state)]);
    scope.put<PlaybackProvider>(playback);
    scope.put<LibraryProvider>(library);
    scope.put<LyricsDisplaySettings>(display);
    putCoverStore(scope);
    final layout = AdaptiveLayout.fromSize(size.width, size.height);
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
          home: MediaQuery(
            data: MediaQueryData(
              size: size,
              textScaler: TextScaler.linear(textScale),
            ),
            child: Scaffold(
              body: Padding(
                padding: EdgeInsets.only(top: topInset, bottom: bottomInset),
                child: SizedBox(
                  width: size.width,
                  height: size.height - topInset - bottomInset,
                  child: AdaptiveLayoutScope(
                    layout: layout,
                    child: NowPlaying(desktopLayout: desktopLayout),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  /// 装配真实壳层并直接落在播放页（避免先经过收藏页，专注播放页版式）。
  Future<void> pumpShellOnPlayer(
    WidgetTester tester, {
    required Size size,
    bool desktopShell = false,
    double textScale = 1,
    Key pageKey = const Key('singlePaneNowPlaying'),
  }) async {
    SharedPreferences.setMockInitialValues({
      'shell_nav_layout_v1': '{"order":["library","nowPlaying","favorites"],"hidden":[],"home":"nowPlaying"}',
    });
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await pumpPerfApp(
      tester,
      desktopShell: desktopShell,
      favoritesCount: 3,
      size: size,
      resetPreferences: false,
      waitForHome: false,
    );
    await waitForFinder(tester, find.byKey(pageKey));
    await pumpFrames(tester, frames: 150);
  }

  group('播放页版式度量', () {
    test('单栏高度预算：内容保底 max(120, 30%)，播放器按剩余高度收缩', () {
      final tall = nowPlayingSinglePaneBudget(900);
      expect(tall.contentMinHeight, closeTo(270, 0.001));
      expect(tall.playerMaxHeight, closeTo(630, 0.001));
      expect(tall.contentMinHeight + tall.playerMaxHeight, closeTo(900, 0.001));

      final short = nowPlayingSinglePaneBudget(280);
      expect(short.contentMinHeight, 120);
      expect(short.playerMaxHeight, 160);

      final tiny = nowPlayingSinglePaneBudget(100);
      expect(tiny.contentMinHeight, 100);
      expect(tiny.playerMaxHeight, 0);
      final invalid = nowPlayingSinglePaneBudget(0);
      expect(invalid.playerMaxHeight, 0);
      expect(invalid.contentMinHeight, 0);
    });

    test('单栏小窗判定：按剩余内容高度与字号计算，不是固定窗口高度', () {
      const linear = TextScaler.linear(1);

      // 普通全屏竖屏手机 360×800（正文约 654 高）：剩余约 302，保持分栏。
      expect(
        nowPlayingSplitContentHeight(
          bodyWidth: 360,
          bodyHeight: 654,
          textScaler: linear,
        ),
        closeTo(301.6, 0.05),
      );
      expect(
        usesPlayerOnlyNowPlayingLayout(
          bodyWidth: 360,
          bodyHeight: 654,
          textScaler: linear,
        ),
        isFalse,
      );

      // 截图类窄高小窗：宽度够窄、高度超过 480，但播放器占完后只剩约 129。
      expect(
        nowPlayingSplitContentHeight(
          bodyWidth: 395,
          bodyHeight: 430,
          textScaler: linear,
        ),
        closeTo(129, 0.05),
      );
      expect(
        usesPlayerOnlyNowPlayingLayout(
          bodyWidth: 395,
          bodyHeight: 430,
          textScaler: linear,
        ),
        isTrue,
      );

      // 360×640 小屏竖屏：正文约 494，剩余约 148 → 小窗聚焦态。
      expect(
        usesPlayerOnlyNowPlayingLayout(
          bodyWidth: 360,
          bodyHeight: 494,
          textScaler: linear,
        ),
        isTrue,
      );

      // 222×350 紧凑矮窗正文约 238：剩余 120 → 仍命中（与旧行为兼容）。
      expect(
        nowPlayingSplitContentHeight(
          bodyWidth: 222,
          bodyHeight: 238,
          textScaler: linear,
        ),
        closeTo(120, 0.05),
      );
      expect(
        usesPlayerOnlyNowPlayingLayout(
          bodyWidth: 222,
          bodyHeight: 238,
          textScaler: linear,
        ),
        isTrue,
      );

      // 839×900 medium 单栏：正文约 834，剩余约 250 → 保持分栏。
      expect(
        usesPlayerOnlyNowPlayingLayout(
          bodyWidth: 839,
          bodyHeight: 834,
          textScaler: linear,
        ),
        isFalse,
      );

      // 同尺寸下 200% 字号：内容下限翻倍到 440，剩余约 246 → 聚焦播放器。
      expect(
        usesPlayerOnlyNowPlayingLayout(
          bodyWidth: 360,
          bodyHeight: 654,
          textScaler: const TextScaler.linear(2),
        ),
        isTrue,
      );

      // 无效约束不算小窗。
      expect(
        usesPlayerOnlyNowPlayingLayout(
          bodyWidth: 0,
          bodyHeight: 654,
          textScaler: linear,
        ),
        isFalse,
      );
      expect(
        usesPlayerOnlyNowPlayingLayout(
          bodyWidth: 360,
          bodyHeight: double.infinity,
          textScaler: linear,
        ),
        isFalse,
      );
    });

    test('歌词度量：高窗口默认值不变，短视口 / 紧凑各有一档', () {
      final defaultNarrow = LyricsLayoutMetrics.resolve(
        layout: AdaptiveLayout.fromSize(500, 900),
        wideLayout: false,
        textScaler: TextScaler.noScaling,
      );
      expect(defaultNarrow.fontSize, 22);
      expect(defaultNarrow.lineHeight, 28);
      expect(defaultNarrow.height, closeTo(28 / 22, 1e-9));
      expect(defaultNarrow.horizontalPadding, 40);
      expect(defaultNarrow.currentVerticalPadding, 12);
      expect(defaultNarrow.normalVerticalPadding, 8);
      expect(defaultNarrow.listTopPadding, 80);
      expect(defaultNarrow.listBottomPadding, 40);
      expect(defaultNarrow.topFadeHeight, 40);
      expect(defaultNarrow.bottomFadeHeight, 40);
      expect(defaultNarrow.topAnchorCurrentLine, isFalse);
      expect(defaultNarrow.activeLineUpwardBias, 0.14);
      expect(defaultNarrow.quickActionsSize, 56);
      expect(defaultNarrow.quickActionsMargin, 16);

      final defaultWide = LyricsLayoutMetrics.resolve(
        layout: AdaptiveLayout.fromSize(900, 900),
        wideLayout: true,
        textScaler: TextScaler.noScaling,
      );
      expect(defaultWide.fontSize, 24);
      expect(defaultWide.lineHeight, 32);
      expect(defaultWide.height, closeTo(32 / 24, 1e-9));
      expect(defaultWide.horizontalPadding, 24);

      final shortWide = LyricsLayoutMetrics.resolve(
        layout: AdaptiveLayout.fromSize(800, 360),
        wideLayout: true,
        textScaler: TextScaler.noScaling,
      );
      expect(shortWide.fontSize, 21);
      expect(shortWide.lineHeight, 28);
      expect(shortWide.height, closeTo(28 / 21, 1e-9));
      expect(shortWide.horizontalPadding, 16);
      expect(shortWide.currentVerticalPadding, 8);
      expect(shortWide.normalVerticalPadding, 6);
      expect(shortWide.listTopPadding, 8);
      expect(shortWide.listBottomPadding, 16);
      expect(shortWide.topFadeHeight, 12);
      expect(shortWide.bottomFadeHeight, 16);
      expect(shortWide.topAnchorCurrentLine, isTrue);
      expect(shortWide.quickActionsMargin, 12);

      final compact = LyricsLayoutMetrics.resolve(
        layout: AdaptiveLayout.fromSize(222, 350),
        wideLayout: false,
        textScaler: const TextScaler.linear(2),
      );
      expect(compact.fontSize, 18.5);
      expect(compact.lineHeight, closeTo(18.5 * 32 / 24, 1e-9));
      expect(compact.height, closeTo(32 / 24, 1e-9));
      expect(compact.horizontalPadding, 16);
      expect(compact.currentVerticalPadding, 8);
      expect(compact.normalVerticalPadding, 6);
      expect(compact.listTopPadding, 8);
      expect(compact.listBottomPadding, 16);
      expect(compact.topFadeHeight, 12);
      expect(compact.bottomFadeHeight, 16);
      expect(compact.quickActionsSize, 40);
      expect(compact.quickActionsCompact, isTrue);
      expect(compact.quickActionsMargin, 12);
      expect(compact.topAnchorCurrentLine, isTrue);
      expect(compact.anchorTopInset, 16);

      // 窄高小窗（高 ≥ 480）默认度量仍按普通窄栏；小窗聚焦态展开内容时
      // 由播放页强制紧凑档。
      final tallNarrow = LyricsLayoutMetrics.resolve(
        layout: AdaptiveLayout.fromSize(360, 560),
        wideLayout: false,
        textScaler: TextScaler.noScaling,
      );
      expect(tallNarrow.fontSize, 22);
      expect(tallNarrow.lineHeight, 28);
      final forcedCompact = LyricsLayoutMetrics.resolve(
        layout: AdaptiveLayout.fromSize(360, 560),
        wideLayout: false,
        textScaler: TextScaler.noScaling,
        forceCompact: true,
      );
      expect(forcedCompact.fontSize, 18.5);
      expect(forcedCompact.lineHeight, closeTo(18.5 * 32 / 24, 1e-9));
      expect(forcedCompact.horizontalPadding, 16);
      expect(forcedCompact.listTopPadding, 8);
    });

    test('播放页阅读轴线：常规移动 / 桌面 24，紧凑 / 短横屏 16', () {
      expect(
        nowPlayingContentHorizontalPadding(
          layout: AdaptiveLayout.fromSize(360, 800),
        ),
        24,
      );
      expect(
        nowPlayingContentHorizontalPadding(
          layout: AdaptiveLayout.fromSize(1000, 800),
        ),
        24,
      );
      expect(
        nowPlayingContentHorizontalPadding(
          layout: AdaptiveLayout.fromSize(360, 800),
          compact: true,
        ),
        16,
      );
      expect(
        nowPlayingContentHorizontalPadding(
          layout: AdaptiveLayout.fromSize(222, 350),
        ),
        16,
      );
      expect(
        nowPlayingContentHorizontalPadding(
          layout: AdaptiveLayout.fromSize(800, 360),
        ),
        16,
      );
      expect(
        nowPlayingContentHorizontalPadding(
          layout: AdaptiveLayout.fromSize(1000, 400),
        ),
        16,
      );
    });

    test('短视口锚点贴顶，尾部留白按 (1 - 锚点) 反推', () {
      final anchor = effectiveAlignment(
        viewport: 200,
        topOverlay: 12,
        bottomOverlay: 16,
        upwardBias: 0,
        topAnchor: true,
        topAnchorInset: 8,
      );
      expect(anchor, closeTo(20 / 200, 1e-9));
      expect(
        tailSpace(
          viewport: 200,
          topOverlay: 12,
          bottomOverlay: 16,
          upwardBias: 0,
          topAnchor: true,
          topAnchorInset: 8,
        ),
        closeTo(200 * 0.9 + 8, 1e-9),
      );
    });
  });

  group('小窗聚焦态只显示播放器', () {
    testWidgets('播放页圆点：按钮 / 选中语义唯一，36×28 命中区不变', (tester) async {
      final semantics = tester.ensureSemantics();
      final l10n = lookupAppLocalizations(const Locale('zh'));
      await pumpPlayerHarness(tester, size: const Size(222, 350));

      expect(find.bySemanticsLabel(l10n.queueTab), findsOneWidget);
      expect(find.bySemanticsLabel(l10n.lyricsTab), findsOneWidget);
      expect(find.bySemanticsLabel(l10n.trackInfoTabTitle), findsOneWidget);

      final queue = tester
          .getSemantics(find.bySemanticsLabel(l10n.queueTab))
          .getSemanticsData();
      final lyrics = tester
          .getSemantics(find.bySemanticsLabel(l10n.lyricsTab))
          .getSemanticsData();
      expect(queue.flagsCollection.isButton, isTrue);
      expect(queue.flagsCollection.isSelected, Tristate.isFalse);
      expect(lyrics.flagsCollection.isButton, isTrue);
      expect(lyrics.flagsCollection.isSelected, Tristate.isTrue);
      expect(queue.hasAction(SemanticsAction.tap), isTrue);
      expect(lyrics.hasAction(SemanticsAction.tap), isTrue);
      // ADR-0024：命中区不扩大。
      expect(tester.getSize(dotFinder(0)), const Size(36, 28));
      expect(tester.getSize(dotFinder(1)), const Size(36, 28));
      expect(tester.getSize(dotFinder(2)), const Size(36, 28));
      semantics.dispose();
    });

    testWidgets('222×350 默认只挂播放器与圆点 footer，不挂内容页', (tester) async {
      await pumpShellOnPlayer(tester, size: const Size(222, 350));

      expect(find.byKey(const Key('singlePaneNowPlaying')), findsOneWidget);
      expect(find.byKey(const Key('wideNowPlayingLayout')), findsNothing);
      expect(inNowPlaying(find.byType(PageView)), findsNothing);
      expect(
        inNowPlaying(find.byKey(const Key('nowPlayingLyricsPage'))),
        findsNothing,
      );
      expect(
        inNowPlaying(find.byKey(const Key('nowPlayingQueuePage'))),
        findsNothing,
      );
      expect(
        inNowPlaying(find.byKey(const Key('nowPlayingInfoPage'))),
        findsNothing,
      );
      expect(find.byType(LyricsQueueDots), findsOneWidget);
      expect(tester.getSize(find.byType(Player)).height, greaterThan(0));
      // 圆点保持 36×28 命中区。
      expect(tester.getSize(dotFinder(0)), const Size(36, 28));
      // 圆点 footer 在底栏上方，不压内容。
      final footer = tester.getRect(
        find.byKey(const Key('compactNowPlayingDotsFooter')),
      );
      expect(footer.height, nowPlayingCompactDotsFooterHeight);
      expect(
        footer.bottom,
        lessThanOrEqualTo(tester.getRect(find.byType(M3ENavigationBar)).top),
      );
      // 16dp gutter：标题文本左缘与紧凑页边距对齐。
      expect(
        tester
            .getRect(
              find.descendant(
                of: find.byType(Player),
                matching: find.textContaining('Queue Track 0'),
              ),
            )
            .left,
        closeTo(16, 0.5),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('360×560 窄高小窗：高度超过 480 也默认只显示播放器，点圆点展开内容', (tester) async {
      await pumpShellOnPlayer(tester, size: const Size(360, 560));

      expect(find.byKey(const Key('singlePaneNowPlaying')), findsOneWidget);
      expect(inNowPlaying(find.byType(PageView)), findsNothing);
      expect(
        inNowPlaying(find.byKey(const Key('nowPlayingLyricsPage'))),
        findsNothing,
      );
      expect(
        find.byKey(const Key('compactNowPlayingDotsFooter')),
        findsOneWidget,
      );
      expect(tester.getSize(find.byType(Player)).height, greaterThan(120));
      expect(tester.takeException(), isNull);

      await tester.tap(dotFinder(1));
      await pumpFrames(tester, frames: 180);
      expect(tester.takeException(), isNull);
      expect(inNowPlaying(find.byType(PageView)), findsOneWidget);
      expect(
        inNowPlaying(find.byKey(const Key('nowPlayingLyricsPage'))),
        findsOneWidget,
      );
      expect(tester.getSize(find.byType(Player)).height, closeTo(0, 1));

      await tester.tap(dotFinder(1));
      await pumpFrames(tester, frames: 180);
      expect(tester.takeException(), isNull);
      expect(inNowPlaying(find.byType(PageView)), findsNothing);
      expect(tester.getSize(find.byType(Player)).height, greaterThan(0));
    });

    testWidgets('360×800 常规竖屏：剩余高度充足，保持播放器 + 下方歌词', (tester) async {
      await pumpShellOnPlayer(tester, size: const Size(360, 800));

      expect(find.byKey(const Key('singlePaneNowPlaying')), findsOneWidget);
      expect(inNowPlaying(find.byType(PageView)), findsOneWidget);
      expect(
        inNowPlaying(find.byKey(const Key('nowPlayingLyricsPage'))),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('compactNowPlayingDotsFooter')),
        findsNothing,
      );
      expect(tester.getSize(find.byType(Player)).height, greaterThan(0));
      expect(tester.takeException(), isNull);
    });

    testWidgets('360×800 常规移动：标题 / 队列 / 信息同处 24 轴线', (tester) async {
      await pumpShellOnPlayer(tester, size: const Size(360, 800));

      expect(
        tester
            .getRect(
              find
                  .descendant(
                    of: find.byType(Player),
                    matching: find.textContaining('Queue Track 0'),
                  )
                  .first,
            )
            .left,
        closeTo(24, 0.5),
        reason: '标题 / 进度排内容轴为 24',
      );

      await tester.tap(dotFinder(0));
      await pumpFrames(tester, frames: 180);
      final queueRow = find
          .descendant(
            of: inNowPlaying(find.byKey(const Key('nowPlayingQueuePage'))),
            matching: find.byType(TrackRow),
          )
          .first;
      expect(tester.getRect(queueRow).left, closeTo(24, 0.5));

      await tester.tap(dotFinder(2));
      await pumpFrames(tester, frames: 180);
      final infoCard = find
          .descendant(
            of: inNowPlaying(find.byKey(const Key('nowPlayingInfoPage'))),
            matching: find.byType(SettingsSectionCard),
          )
          .first;
      expect(tester.getRect(infoCard).left, closeTo(24, 0.5));
      expect(tester.takeException(), isNull);
    });

    testWidgets('收起动画中再点底栏播放：立即反向展开，不锁按钮', (tester) async {
      await pumpShellOnPlayer(tester, size: const Size(222, 350));

      await tester.tap(dotFinder(1));
      // 刚进入收起动画（共享封面飞行仍在途中）就点底栏「播放」。
      await pumpFrames(tester, frames: 6);
      await tester.tap(navPlayerDestination());
      await pumpFrames(tester, frames: 240);

      expect(tester.takeException(), isNull);
      expect(
        inNowPlaying(find.byType(PageView)),
        findsNothing,
        reason: '反向请求应取消收起飞行，回到只显示播放器',
      );
      expect(tester.getSize(find.byType(Player)).height, greaterThan(0));
      expect(find.byKey(const Key('shellBarPlayPause')), findsNothing);
    });

    testWidgets('展开动画中再点底栏播放：立即反向收起回内容态，不锁按钮', (tester) async {
      await pumpShellOnPlayer(tester, size: const Size(222, 350));

      await tester.tap(dotFinder(1));
      await pumpFrames(tester, frames: 180);
      expect(inNowPlaying(find.byType(PageView)), findsOneWidget);
      expect(find.byKey(const Key('shellBarPlayPause')), findsOneWidget);

      await tester.tap(navPlayerDestination());
      // 展开动画刚起就再点一次底栏「播放」，应反向回到内容态。
      await pumpFrames(tester, frames: 6);
      await tester.tap(navPlayerDestination());
      await pumpFrames(tester, frames: 240);

      expect(tester.takeException(), isNull);
      expect(inNowPlaying(find.byType(PageView)), findsOneWidget);
      expect(tester.getSize(find.byType(Player)).height, closeTo(0, 1));
      expect(find.byKey(const Key('shellBarPlayPause')), findsOneWidget);
    });

    testWidgets('点歌词圆点展开内容页并出现顶栏迷你播放器', (tester) async {
      await pumpShellOnPlayer(tester, size: const Size(222, 350));

      await tester.tap(dotFinder(1));
      await pumpFrames(tester, frames: 180);

      expect(inNowPlaying(find.byType(PageView)), findsOneWidget);
      expect(
        inNowPlaying(find.byKey(const Key('nowPlayingLyricsPage'))),
        findsOneWidget,
      );
      expect(tester.getSize(find.byType(Player)).height, closeTo(0, 1));
      expect(find.byKey(const Key('shellBarPlayPause')), findsOneWidget);
      expect(find.byType(LyricsQueueDots), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('从只显示播放器态点队列圆点直接落到队列页', (tester) async {
      await pumpPlayerHarness(tester, size: const Size(222, 350));

      await tester.tap(dotFinder(0));
      await pumpFrames(tester, frames: 180);

      final pageView = tester.widget<PageView>(
        inNowPlaying(find.byType(PageView)),
      );
      expect(pageView.controller!.page!.round(), nowPlayingQueueTabIndex);
      final queueRect = tester.getRect(
        find.byKey(const Key('nowPlayingQueuePage')),
      );
      expect(queueRect.left, closeTo(0, 1));
      expect(tester.takeException(), isNull);
    });

    testWidgets('内容态点激活圆点回到只显示播放器态', (tester) async {
      await pumpPlayerHarness(tester, size: const Size(222, 350));

      await tester.tap(dotFinder(1));
      await pumpFrames(tester, frames: 180);
      expect(inNowPlaying(find.byType(PageView)), findsOneWidget);

      await tester.tap(dotFinder(1));
      await pumpFrames(tester, frames: 180);

      expect(inNowPlaying(find.byType(PageView)), findsNothing);
      expect(tester.getSize(find.byType(Player)).height, greaterThan(0));
      expect(tester.takeException(), isNull);
    });

    testWidgets('壳层收起条目与系统返回：内容态先恢复播放器，再返回不异常', (tester) async {
      await pumpShellOnPlayer(tester, size: const Size(222, 350));
      await tester.tap(dotFinder(1));
      await pumpFrames(tester, frames: 180);
      expect(find.byKey(const Key('shellBarPlayPause')), findsOneWidget);

      await tester.binding.handlePopRoute();
      await pumpFrames(tester, frames: 180);

      expect(inNowPlaying(find.byType(PageView)), findsNothing);
      expect(tester.getSize(find.byType(Player)).height, greaterThan(0));
      expect(find.byKey(const Key('shellBarPlayPause')), findsNothing);
      expect(tester.takeException(), isNull);

      await tester.binding.handlePopRoute();
      await pumpFrames(tester, frames: 30);
      expect(tester.takeException(), isNull);
    });

    testWidgets('480×400 单栏紧凑档也可点圆点展开 / 再点返回', (tester) async {
      await pumpPlayerHarness(tester, size: const Size(480, 400));

      await tester.tap(dotFinder(0));
      await pumpFrames(tester, frames: 180);
      expect(inNowPlaying(find.byType(PageView)), findsOneWidget);

      await tester.tap(dotFinder(0));
      await pumpFrames(tester, frames: 180);
      expect(inNowPlaying(find.byType(PageView)), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('200% 字号 222×350 两种状态不溢出，当前行与翻译可见', (tester) async {
      const lyrics = LyricsState(
        trackId: 'kw:1',
        status: LyricsStatus.ready,
        isSynced: true,
        lines: [
          LyricLine(Duration(seconds: 1), '第一句歌词'),
          LyricLine(Duration(seconds: 30), '当前歌词行'),
          LyricLine(Duration(seconds: 60), '下一句歌词'),
        ],
        translations: ['第一句翻译', '翻译文本', '下一句翻译'],
      );
      // 用页面实际高度（扣掉壳层顶栏 / 底栏）模拟 222×350 窗口正文区。
      await pumpPlayerHarness(
        tester,
        size: const Size(222, 350),
        textScale: 2,
        topInset: 58,
        bottomInset: 64,
        lyrics: lyrics,
      );
      expect(tester.takeException(), isNull);
      expect(inNowPlaying(find.byType(PageView)), findsNothing);

      await tester.tap(dotFinder(1));
      await pumpFrames(tester, frames: 180);
      expect(tester.takeException(), isNull);
      expect(inNowPlaying(find.byType(PageView)), findsOneWidget);

      final current = find.text('当前歌词行');
      final translation = find.text('翻译文本');
      expect(current, findsOneWidget);
      expect(translation, findsOneWidget);
      final footerTop = tester
          .getRect(find.byKey(const Key('compactNowPlayingDotsFooter')))
          .top;
      expect(tester.getRect(current).top, greaterThanOrEqualTo(0));
      expect(tester.getRect(current).bottom, lessThanOrEqualTo(footerTop));
      expect(tester.getRect(translation).top, greaterThanOrEqualTo(0));
      expect(tester.getRect(translation).bottom, lessThanOrEqualTo(footerTop));
    });
  });

  group('桌面两栏阅读轴线', () {
    testWidgets('1000 宽：播放器 / tab / 歌词同处 24 轴线', (tester) async {
      const lyrics = LyricsState(
        trackId: 'kw:1',
        status: LyricsStatus.ready,
        isSynced: true,
        lines: [LyricLine(Duration(seconds: 30), '当前歌词行')],
      );
      await pumpPlayerHarness(
        tester,
        size: const Size(1000, 800),
        lyrics: lyrics,
        desktopLayout: true,
      );
      await pumpFrames(tester, frames: 30);
      expect(find.byKey(const Key('desktopNowPlayingLayout')), findsOneWidget);

      final sideRect = tester.getRect(find.byKey(const Key('desktopSidePane')));
      final tabsRect = tester.getRect(find.byType(M3ETabs));
      expect(tabsRect.left, closeTo(sideRect.left + 24, 0.5));
      final lineRect = tester.getRect(find.text('当前歌词行'));
      expect(lineRect.left, closeTo(sideRect.left + 24, 0.5));
      final title = find.descendant(
        of: find.byType(Player),
        matching: find.textContaining('Compact Song 1'),
      );
      final titlePadding = tester.widget<Padding>(
        find.ancestor(of: title, matching: find.byType(Padding)).first,
      );
      expect(titlePadding.padding, const EdgeInsets.symmetric(horizontal: 24));
      expect(tester.takeException(), isNull);
    });
  });

  group('短横屏宽版式', () {
    testWidgets('800×360 保持宽版式：圆点独立成条，不与 PageView 重叠', (tester) async {
      await pumpShellOnPlayer(
        tester,
        size: const Size(800, 360),
        pageKey: const Key('wideNowPlayingLayout'),
      );

      expect(find.byKey(const Key('wideNowPlayingLayout')), findsOneWidget);
      expect(find.byKey(const Key('singlePaneNowPlaying')), findsNothing);
      final pageViewRect = tester.getRect(inNowPlaying(find.byType(PageView)));
      final dotsRect = tester.getRect(find.byType(LyricsQueueDots));
      expect(dotsRect.height, 28);
      expect(dotsRect.overlaps(pageViewRect), isFalse);
      expect(dotsRect.bottom, lessThanOrEqualTo(pageViewRect.top + 0.5));
      expect(tester.takeException(), isNull);
    });

    testWidgets('800×360 歌词行与圆点条不重叠', (tester) async {
      const lyrics = LyricsState(
        trackId: 'kw:1',
        status: LyricsStatus.ready,
        isSynced: true,
        lines: [
          LyricLine(Duration(seconds: 1), '第一句歌词'),
          LyricLine(Duration(seconds: 30), '当前歌词行'),
        ],
        translations: ['第一句翻译', '当前翻译'],
      );
      await pumpPlayerHarness(
        tester,
        size: const Size(800, 360),
        lyrics: lyrics,
      );
      await pumpFrames(tester, frames: 60);

      expect(find.byKey(const Key('wideNowPlayingLayout')), findsOneWidget);
      final dotsRect = tester.getRect(find.byType(LyricsQueueDots));
      final line = find.text('当前歌词行');
      expect(line, findsOneWidget);
      final lineRect = tester.getRect(line);
      expect(dotsRect.overlaps(lineRect), isFalse);
      expect(lineRect.top, greaterThanOrEqualTo(dotsRect.bottom - 0.5));
      expect(tester.takeException(), isNull);
    });
  });

  group('桌面单栏 480×400', () {
    testWidgets('内容区有高度，200% 字号不溢出', (tester) async {
      // 直接挂桌面单栏播放页（扣掉壳层顶栏 / 底栏后的真实正文高度），
      // 避免把壳层顶栏在 200% 字号的溢出混进播放页断言。
      await pumpPlayerHarness(
        tester,
        size: const Size(480, 400),
        desktopLayout: true,
        textScale: 2,
        topInset: 56,
        bottomInset: 64,
      );

      expect(find.byKey(const Key('singlePaneNowPlaying')), findsOneWidget);
      final pageView = inNowPlaying(find.byType(PageView));
      expect(pageView, findsOneWidget);
      expect(tester.getSize(pageView).height, greaterThan(0));
      expect(tester.takeException(), isNull);
    });

    testWidgets('桌面壳层 480×400 单栏内容区不为 0', (tester) async {
      await pumpShellOnPlayer(
        tester,
        desktopShell: true,
        size: const Size(480, 400),
      );

      expect(find.byKey(const Key('singlePaneNowPlaying')), findsOneWidget);
      final pageView = inNowPlaying(find.byType(PageView));
      expect(pageView, findsOneWidget);
      expect(tester.getSize(pageView).height, greaterThan(0));
      expect(tester.takeException(), isNull);
    });
  });
}

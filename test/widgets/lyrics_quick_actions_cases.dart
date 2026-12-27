import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:molia/domain/models/playback.dart';
import 'package:molia/domain/models/track.dart';
import 'package:molia/l10n/app_localizations.dart';
import 'package:molia/providers/lyrics_provider.dart';
import 'package:molia/providers/playback_provider.dart';
import 'package:molia/services/lyrics_display/lyrics_display_settings.dart';
import 'package:molia/widgets/lyrics.dart';
import 'package:molia/widgets/lyrics/lyrics_layout_metrics.dart';
import 'package:molia/widgets/lyrics/lyrics_loading_skeleton.dart';
import 'package:molia/widgets/skeleton.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/cover_test_support.dart';
import '../support/provider_test_scope.dart';
import '../support/fakes.dart';
import '../support/lyrics_test_support.dart';
import '../support/settings_test_support.dart';

/// 歌词 FAB：前四项固定为 换源 / 复制歌词 / 歌词海报 / 显示设置，
/// 「居中当前行」只能作为第五项追加（不改变前四项）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('FAB 动作序列', () {
    test('前四项恒定，居中当前行只在手动滚动后追加', () {
      const fixed = [
        LyricsQuickAction.swapSource,
        LyricsQuickAction.copyLyrics,
        LyricsQuickAction.poster,
        LyricsQuickAction.displaySettings,
      ];
      expect(
        lyricsQuickActionOrder(
          hasLyrics: true,
          synced: true,
          autoScroll: false,
        ),
        [...fixed, LyricsQuickAction.centerCurrentLine],
      );
      expect(
        lyricsQuickActionOrder(hasLyrics: true, synced: true, autoScroll: true),
        fixed,
      );
      expect(
        lyricsQuickActionOrder(
          hasLyrics: false,
          synced: false,
          autoScroll: true,
        ),
        fixed,
      );
    });
  });

  group('行角色', () {
    test('未同步优先，当前行不与已唱冲突', () {
      expect(
        lyricsLineRole(synced: false, isPast: true, isCurrent: true),
        LyricsLineRole.unsynced,
      );
      expect(
        lyricsLineRole(synced: true, isPast: true, isCurrent: true),
        LyricsLineRole.past,
      );
      expect(
        lyricsLineRole(synced: true, isPast: false, isCurrent: true),
        LyricsLineRole.current,
      );
      expect(
        lyricsLineRole(synced: true, isPast: false, isCurrent: false),
        LyricsLineRole.upcoming,
      );
    });

    test('当前行与未同步歌词全亮，其余降低一档', () {
      expect(lyricsLineOpacity(LyricsLineRole.unsynced), 1.0);
      expect(lyricsLineOpacity(LyricsLineRole.current), 1.0);
      expect(lyricsLineOpacity(LyricsLineRole.past), 0.8);
      expect(lyricsLineOpacity(LyricsLineRole.upcoming), 0.8);
    });
  });

  group('FAB 文案', () {
    testWidgets('无歌词也显示固定四项，顺序与文案一致', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final l10n = lookupAppLocalizations(const Locale('zh'));
      final facade = FakePlaybackFacade();
      final playback = buildTestPlaybackProvider(facade: facade);
      final display = LyricsDisplaySettings(settings: testSettingsRegistry());
      const lyricsState = LyricsState(
        trackId: 'kw:1',
        status: LyricsStatus.ready,
      );
      final track = Track(
        id: const TrackId('kw', '1'),
        title: 'Song',
        duration: const Duration(minutes: 3),
        origin: TrackOrigin.builtin,
      );
      facade.emit(
        PlaybackSnapshot(
          current: track,
          queue: [track],
          currentIndex: 0,
          isPlaying: true,
          duration: const Duration(minutes: 3),
        ),
      );
      addTearDown(() {
        playback.dispose();
        display.dispose();
      });

      final scope = ProviderTestScope(
        overrides: [fixedLyricsOverride(lyricsState)],
      );
      scope.put<PlaybackProvider>(playback);
      scope.put<LyricsDisplaySettings>(display);
      putCoverStore(scope);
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
            home: const Scaffold(body: LyricsWidget()),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));

      await tester.tap(find.byKey(const Key('lyricsQuickActions')));
      await tester.pumpAndSettle();

      expect(find.text(l10n.lyricsSwapAction), findsOneWidget);
      expect(find.text(l10n.lyricsCopyModeAction), findsOneWidget);
      expect(find.text(l10n.lyricsPosterAction), findsOneWidget);
      expect(find.text(l10n.lyricsDisplaySettingsAction), findsOneWidget);
      expect(find.text(l10n.centerCurrentLine), findsNothing);
      expect(
        [l10n.lyricsSwapAction, l10n.lyricsCopyModeAction],
        ['换源', '复制歌词'],
        reason: '文案与「换源」页 / 复制动作对齐',
      );
    });
  });

  group('歌词取词骨架', () {
    testWidgets('加载态用同版式骨架替代居中进度环，FAB 保留', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final l10n = lookupAppLocalizations(const Locale('zh'));
      final facade = FakePlaybackFacade();
      final playback = buildTestPlaybackProvider(facade: facade);
      final display = LyricsDisplaySettings(settings: testSettingsRegistry());
      const lyricsState = LyricsState(
        trackId: 'kw:1',
        status: LyricsStatus.loading,
      );
      final track = Track(
        id: const TrackId('kw', '1'),
        title: 'Song',
        duration: const Duration(minutes: 3),
        origin: TrackOrigin.builtin,
      );
      facade.emit(
        PlaybackSnapshot(
          current: track,
          queue: [track],
          currentIndex: 0,
          isPlaying: true,
          duration: const Duration(minutes: 3),
        ),
      );
      addTearDown(() {
        playback.dispose();
        display.dispose();
      });

      final semantics = tester.ensureSemantics();
      final scope = ProviderTestScope(
        overrides: [fixedLyricsOverride(lyricsState)],
      );
      scope.put<PlaybackProvider>(playback);
      scope.put<LyricsDisplaySettings>(display);
      putCoverStore(scope);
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
            home: const Scaffold(body: LyricsWidget()),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.byType(M3EProgressIndicator), findsNothing);
      final skeleton = find.byKey(const Key('lyricsLoadingSkeleton'));
      expect(skeleton, findsOneWidget);
      expect(find.byType(SkeletonBlock), findsWidgets);
      expect(find.bySemanticsLabel(l10n.lyricsLoading), findsOneWidget);
      expect(find.byKey(const Key('lyricsQuickActions')), findsOneWidget);
      // 800×600 宽版歌词度量：水平 24 / 顶部 80 / 行高 32，与真实列表同源。
      final list = tester.widget<ListView>(
        find.descendant(of: skeleton, matching: find.byType(ListView)),
      );
      expect(list.padding, const EdgeInsets.fromLTRB(24, 80, 24, 40));
      final firstBlock = tester.widget<SkeletonBlock>(
        find.byType(SkeletonBlock).first,
      );
      expect(firstBlock.height, closeTo(32, 0.01));
      expect(tester.takeException(), isNull);
      semantics.dispose();
    });

    testWidgets('减弱动效时骨架保持静态（不挂脉冲淡入）', (tester) async {
      Future<void> pumpState({required bool reduceMotion}) async {
        await tester.pumpWidget(
          M3EMaterialApp(
            data: M3EThemeData(),
            theme: ThemeData.light(),
            home: MediaQuery(
              data: MediaQueryData(
                size: const Size(360, 800),
                disableAnimations: reduceMotion,
              ),
              child: const Scaffold(
                body: LyricsLoadingState(
                  message: '正在加载歌词...',
                  metrics: LyricsLayoutMetrics.defaultNarrow,
                ),
              ),
            ),
          ),
        );
        await tester.pump();
      }

      final fades = find.descendant(
        of: find.byKey(const Key('lyricsLoadingSkeleton')),
        matching: find.byType(FadeTransition),
      );
      await pumpState(reduceMotion: false);
      expect(fades, findsOneWidget);
      await pumpState(reduceMotion: true);
      expect(fades, findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}

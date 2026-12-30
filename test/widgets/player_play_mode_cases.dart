import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:molia/domain/models/playback.dart';
import 'package:molia/domain/models/track.dart';
import 'package:molia/l10n/app_localizations.dart';
import 'package:molia/domain/models/play_mode.dart';
import 'package:molia/providers/library_provider.dart';
import 'package:molia/providers/playback_provider.dart';
import 'package:molia/widgets/playback_transport.dart';
import 'package:molia/widgets/player.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/cover_test_support.dart';
import '../support/provider_test_scope.dart';
import '../support/fake_library_repository.dart';
import '../support/fakes.dart';

/// 播放页进度排的播放模式按钮（ADR-0030）。
///
/// 进度排不再有「更多」菜单：模式常显，点按按 [PlayMode.next] 循环，
/// 图标 / 语义标签走 `PlayModeTransportPresentation` 的唯一映射。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeLibraryRepository repository;
  late FakePlaybackFacade backend;
  late PlaybackProvider playback;
  late LibraryProvider library;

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
  });

  tearDown(() async {
    library.dispose();
    playback.dispose();
    await repository.dispose();
  });

  Widget host(Widget child) {
    final scope = ProviderTestScope();
    scope.put<PlaybackProvider>(playback);
    scope.put<LibraryProvider>(library);
    putCoverStore(scope);
    return scope.wrap(
      M3EMaterialApp(
        data: M3EThemeData.fromMaterial(ThemeData.light()),
        theme: ThemeData.light(),
        locale: const Locale('zh'),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        supportedLocales: const [Locale('zh')],
        home: Scaffold(body: SizedBox(width: 400, height: 640, child: child)),
      ),
    );
  }

  Track track(String id) => Track(
    id: TrackId('wy', id),
    title: 'Song $id',
    origin: TrackOrigin.builtin,
  );

  testWidgets('获取音频时播放按钮显示加载环，就绪后恢复播放 / 暂停图标', (tester) async {
    final l10n = lookupAppLocalizations(const Locale('zh'));
    final semantics = tester.ensureSemantics();
    final current = track('1');
    backend.emit(
      PlaybackSnapshot(
        current: current,
        queue: [current],
        currentIndex: 0,
        isLoading: true,
      ),
    );
    await tester.pumpWidget(
      host(const Center(child: PlaybackPlayPauseButton())),
    );
    await tester.pump();

    expect(find.byType(M3EProgressIndicator), findsOneWidget);
    expect(find.byIcon(Icons.play_arrow_rounded), findsNothing);
    expect(find.byIcon(Icons.pause_rounded), findsNothing);
    expect(find.bySemanticsLabel(l10n.loading), findsOneWidget);

    backend.emit(
      PlaybackSnapshot(current: current, queue: [current], currentIndex: 0),
    );
    // 通知节流 + IconSwap 淡出可能跨多个计时器/帧，循环推进直到加载环退场。
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      if (find.byType(M3EProgressIndicator).evaluate().isEmpty) break;
    }
    expect(find.byType(M3EProgressIndicator), findsNothing);
    expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);

    backend.emit(
      PlaybackSnapshot(
        current: current,
        queue: [current],
        currentIndex: 0,
        isPlaying: true,
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      if (find.byIcon(Icons.pause_rounded).evaluate().isNotEmpty) break;
    }
    expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('进度排常显播放模式，不再有「更多」菜单', (tester) async {
    final first = track('1');
    backend.emit(
      PlaybackSnapshot(current: first, queue: [first], currentIndex: 0),
    );
    await tester.pumpWidget(host(const Player()));
    await tester.pump();

    expect(find.byType(PlaybackModeButton), findsOneWidget);
    expect(find.byKey(const Key('playerMoreButton')), findsNothing);
    expect(find.byIcon(Icons.more_vert_rounded), findsNothing);
    // 默认 listLoop：进度排右侧直接显示循环图标。
    expect(find.byIcon(Icons.repeat_rounded), findsOneWidget);
  });

  testWidgets('点按按 PlayMode.next 循环，图标与语义标签同步', (tester) async {
    final l10n = lookupAppLocalizations(const Locale('zh'));
    final semantics = tester.ensureSemantics();
    final first = track('1');
    backend.emit(
      PlaybackSnapshot(current: first, queue: [first], currentIndex: 0),
    );
    await tester.pumpWidget(host(const Player()));
    await tester.pump();

    expect(playback.state.currentMode, PlayMode.listLoop);
    expect(find.bySemanticsLabel(l10n.playModeListLoop), findsOneWidget);

    const expected = [
      (PlayMode.sequential, Icons.playlist_play_rounded),
      (PlayMode.singleRepeat, Icons.repeat_one_rounded),
      (PlayMode.shuffle, Icons.shuffle_rounded),
      (PlayMode.listLoop, Icons.repeat_rounded),
    ];
    for (final (mode, icon) in expected) {
      await tester.tap(find.byType(PlaybackModeButton));
      await tester.pumpAndSettle();
      expect(playback.state.currentMode, mode);
      expect(find.byIcon(icon), findsOneWidget, reason: '$mode 的图标');
      expect(
        find.bySemanticsLabel(switch (mode) {
          PlayMode.listLoop => l10n.playModeListLoop,
          PlayMode.sequential => l10n.playModeSequential,
          PlayMode.singleRepeat => l10n.playModeSingleRepeat,
          PlayMode.shuffle => l10n.playModeShuffle,
        }),
        findsOneWidget,
        reason: '$mode 的语义标签',
      );
    }
    semantics.dispose();
  });
}

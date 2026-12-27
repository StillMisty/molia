import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:molia/app/desktop/now_playing_bar.dart';
import 'package:molia/domain/models/playback.dart';
import 'package:molia/domain/models/track.dart';
import 'package:molia/l10n/app_localizations.dart';
import 'package:molia/domain/models/play_mode.dart';
import 'package:molia/providers/playback_provider.dart';
import 'package:molia/widgets/playback_transport.dart';
import 'package:molia/widgets/player_morph.dart';
import 'package:molia/widgets/volume_control.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/cover_test_support.dart';
import '../support/provider_test_scope.dart';
import '../support/fakes.dart';

/// 桌面底栏：播放模式 + 音量 + 队列（ADR-0030，与播放页进度排同源）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('底栏有播放模式按钮，音量与队列入口保留', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final backend = FakePlaybackFacade();
    final playback = buildTestPlaybackProvider(facade: backend);
    final morph = PlayerMorphController();
    addTearDown(() {
      morph.dispose();
      playback.dispose();
    });
    final track = Track(
      id: const TrackId('wy', '1'),
      title: 'Song',
      origin: TrackOrigin.builtin,
    );
    backend.emit(
      PlaybackSnapshot(current: track, queue: [track], currentIndex: 0),
    );

    final scope = ProviderTestScope();
    scope.put<PlaybackProvider>(playback);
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
          home: Scaffold(
            body: DesktopNowPlayingBar(
              morph: morph,
              onOpenPlayer: () {},
              onOpenQueue: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final bar = find.byType(DesktopNowPlayingBar);
    expect(bar, findsOneWidget);
    expect(
      find.descendant(of: bar, matching: find.byType(PlaybackModeButton)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: bar, matching: find.byIcon(Icons.repeat_rounded)),
      findsOneWidget,
      reason: '默认 listLoop 图标常显',
    );
    await tester.tap(
      find.descendant(of: bar, matching: find.byType(PlaybackModeButton)),
    );
    await tester.pumpAndSettle();
    expect(playback.state.currentMode, PlayMode.sequential);
    expect(
      find.descendant(of: bar, matching: find.byType(VolumeControl)),
      findsOneWidget,
    );
    expect(find.byKey(DesktopNowPlayingBar.openQueueKey), findsOneWidget);
  });

  testWidgets('480 宽紧凑底栏：补回播放模式入口，命中区 48 且标题可省略', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(480, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final backend = FakePlaybackFacade();
    final playback = buildTestPlaybackProvider(facade: backend);
    final morph = PlayerMorphController();
    addTearDown(() {
      morph.dispose();
      playback.dispose();
    });
    final track = Track(
      id: const TrackId('wy', '1'),
      title: 'A very long song title that must ellipsize in compact bar',
      origin: TrackOrigin.builtin,
    );
    backend.emit(
      PlaybackSnapshot(current: track, queue: [track], currentIndex: 0),
    );

    final scope = ProviderTestScope();
    scope.put<PlaybackProvider>(playback);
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
          home: Scaffold(
            body: DesktopNowPlayingBar(
              morph: morph,
              onOpenPlayer: () {},
              onOpenQueue: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final bar = find.byType(DesktopNowPlayingBar);
    expect(find.byKey(DesktopNowPlayingBar.compactKey), findsOneWidget);
    final mode = find.descendant(
      of: bar,
      matching: find.byType(PlaybackModeButton),
    );
    expect(mode, findsOneWidget);
    expect(tester.getSize(mode).width, greaterThanOrEqualTo(48));
    expect(tester.getSize(mode).height, greaterThanOrEqualTo(48));
    expect(
      find.descendant(of: bar, matching: find.byType(VolumeControl)),
      findsNothing,
      reason: '音量仍留在播放页，不挤占 480 紧凑底栏',
    );
    expect(find.byKey(DesktopNowPlayingBar.openQueueKey), findsOneWidget);

    final title = find.descendant(
      of: bar,
      matching: find.textContaining('very long song title'),
    );
    expect(tester.widget<Text>(title).maxLines, 1);
    expect(tester.widget<Text>(title).overflow, TextOverflow.ellipsis);

    await tester.tap(mode);
    await tester.pumpAndSettle();
    expect(playback.state.currentMode, PlayMode.sequential);
    expect(tester.takeException(), isNull);
  });
}

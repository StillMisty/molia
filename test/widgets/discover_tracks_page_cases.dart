import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:molia/domain/models/discover.dart';
import 'package:molia/l10n/app_localizations.dart';
import 'package:molia/pages/discover_tracks_page.dart';
import 'package:molia/providers/channel_selection.dart';
import 'package:molia/providers/app_providers.dart';
import 'package:molia/providers/library_provider.dart';
import 'package:molia/providers/playback_provider.dart';
import 'package:molia/widgets/paged_track_collection.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/cover_test_support.dart';
import '../support/provider_test_scope.dart';
import '../support/fake_discover_api.dart';
import '../support/fake_library_repository.dart';
import '../support/fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakePlaybackFacade backend;
  late PlaybackProvider playback;
  late LibraryProvider library;
  late ChannelSelection selection;
  late ProviderTestScope scope;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    backend = FakePlaybackFacade();
    final repository = FakeLibraryRepository();
    playback = buildTestPlaybackProvider(
      facade: backend,
      libraryRepository: repository,
    );
    library = LibraryProvider(
      repository: repository,
      playbackProvider: playback,
    );
    selection = ChannelSelection(
      validKeys: () => const ['wy'],
      defaultKey: () => 'wy',
    );
    scope = ProviderTestScope(
      overrides: [
        discoverSourcesProvider.overrideWithValue({'wy': FakeDiscoverSource()}),
      ],
    );
    scope.put<PlaybackProvider>(playback);
    scope.put<LibraryProvider>(library);
    scope.put<ChannelSelection>(selection);
  });

  tearDown(() {
    selection.dispose();
    library.dispose();
    playback.dispose();
  });

  Future<void> pumpPage(
    WidgetTester tester,
    double width, {
    double height = 1000,
    int trackCount = 1,
    bool importable = false,
  }) async {
    tester.view.physicalSize = Size(width, height);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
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
          home: DiscoverTracksPage(
            title: '测试歌单',
            importable: importable,
            loader: (page) async => DiscoverDetail(
              info: DiscoverPlaylist(
                id: 'p1',
                name: '测试歌单',
                author: '作者',
                trackCount: trackCount,
              ),
              tracks: [
                for (var i = 0; i < trackCount; i++)
                  DiscoverTrack(
                    sourceKey: 'wy',
                    songId: '${i + 1}',
                    title: '歌曲$i',
                    artist: '歌手',
                    album: '专辑',
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('1600 宽正文按 detail 上限收口', (tester) async {
    await pumpPage(tester, 1600);

    final body = find.byType(PagedTrackCollectionBody<DiscoverTrack>);
    expect(body, findsOneWidget);
    expect(
      tester.getSize(body).width,
      lessThanOrEqualTo(1080.0),
      reason: 'detail 版式桌面档上限是 1080，正文不应横跨整窗',
    );
  });

  testWidgets('窄屏保持全宽', (tester) async {
    await pumpPage(tester, 500);

    final body = find.byType(PagedTrackCollectionBody<DiscoverTrack>);
    expect(tester.getSize(body).width, 500.0);
  });

  testWidgets('Hero 可见时 AppBar 不重复标题，滚过头部后显示并保留返回 / 导入 / 语义', (tester) async {
    await pumpPage(tester, 500, height: 800, trackCount: 30, importable: true);
    const titleKey = Key('discoverAppBarTitle');
    final appBarTitle = find.byKey(titleKey);
    expect(appBarTitle, findsOneWidget);
    expect(
      find.descendant(of: appBarTitle, matching: find.text('测试歌单')),
      findsNothing,
      reason: '顶部 Hero 已显示同名大标题，AppBar 不再重复',
    );
    expect(find.text('测试歌单'), findsOneWidget);

    final handle = tester.ensureSemantics();
    expect(
      tester.getSemantics(appBarTitle).label,
      contains('测试歌单'),
      reason: '无视觉标题时 AppBar 仍保留可读语义',
    );
    handle.dispose();

    expect(
      tester
          .widget<M3EAppBar>(find.byType(M3EAppBar))
          .automaticallyImplyLeading,
      isTrue,
      reason: '返回键配置保持不变',
    );
    expect(
      find.byKey(const Key('discoverImportPlaylistButton')),
      findsOneWidget,
    );

    await tester.drag(find.byType(CustomScrollView), const Offset(0, -600));
    await tester.pumpAndSettle();

    expect(
      find.descendant(of: appBarTitle, matching: find.text('测试歌单')),
      findsOneWidget,
      reason: '滚过封面头后 AppBar 显示标题',
    );
    expect(
      find.byKey(const Key('discoverImportPlaylistButton')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}

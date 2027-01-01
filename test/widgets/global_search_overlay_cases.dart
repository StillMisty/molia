import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:molia/data/catalog/catalog_service.dart';
import 'package:molia/domain/models/artist.dart';
import 'package:molia/domain/models/catalog.dart';
import 'package:molia/domain/models/comment.dart';
import 'package:molia/domain/models/source.dart';
import 'package:molia/domain/models/source.dart' as domain;
import 'package:molia/domain/models/track.dart';
import 'package:molia/domain/ports/artist_repository.dart';
import 'package:molia/domain/ports/music_source.dart';
import 'package:molia/domain/ports/source_registry.dart';
import 'package:molia/l10n/app_localizations.dart';
import 'package:molia/pages/artist_page.dart';
import 'package:molia/providers/app_providers.dart';
import 'package:molia/providers/channel_selection.dart';
import 'package:molia/providers/library_provider.dart';
import 'package:molia/providers/playback_provider.dart';
import 'package:molia/providers/search_provider.dart';
import 'package:molia/providers/sources_provider.dart';
import 'package:molia/services/discover_settings.dart';
import 'package:molia/widgets/app_card.dart';
import 'package:molia/widgets/channel_search_bar.dart';
import 'package:molia/widgets/global_search_overlay.dart';
import 'package:molia/widgets/search_assist_panel.dart';
import 'package:molia/widgets/search_results_view.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/cover_test_support.dart';
import '../support/fake_discover_api.dart';
import '../support/fake_library_repository.dart';
import '../support/fake_music_source.dart';
import '../support/fake_sources_backend.dart';
import '../support/fakes.dart';
import '../support/provider_test_scope.dart';
import '../support/settings_test_support.dart';
import '../support/painted_frames.dart';

/// 只实现搜索所需表面的假音源。
class _FakeMusicSource implements MusicSource {
  _FakeMusicSource(this.key);

  @override
  final String key;

  @override
  final domain.SourceCapabilities capabilities =
      const domain.SourceCapabilities(search: true, artist: true);

  @override
  String get displayName => '酷我音乐';

  @override
  Future<void> init() async {}

  @override
  Future<void> dispose() async {}

  @override
  Future<SearchResult<Track>> search(
    SearchQuery query, {
    CancelToken? cancel,
  }) async => const SearchResult(items: []);

  @override
  Future<SearchResult<ArtistSummary>> searchArtists(
    SearchQuery query, {
    CancelToken? cancel,
  }) async => SearchResult(
    items: [ArtistSummary(id: 'artist-1', name: '歌手一号')],
    total: 1,
  );

  @override
  Future<SearchResult<LyricHit>> searchLyrics(
    SearchQuery query, {
    CancelToken? cancel,
  }) async => const SearchResult(items: []);

  @override
  Future<PlayableStream> resolve(
    Track track, {
    AudioQuality? preferredQuality,
    Duration? timeout,
  }) async => PlayableStream(Uri.parse('https://cdn.example/${track.id.uri}'));

  @override
  Future<LyricsDoc?> lyrics(Track track) async => null;

  @override
  Future<Artwork?> artwork(Track track) async => null;

  @override
  Future<CommentPage> comments(
    Track track, {
    required CommentKind kind,
    int page = 1,
    int limit = 20,
  }) async => CommentPage.fromPage(
    kind: kind,
    items: const [],
    page: page,
    limit: limit,
    total: 0,
  );

  @override
  Future<CollectionPage> collection(
    CollectionRef ref, {
    int page = 1,
    int limit = 50,
  }) async => const CollectionPage();

  @override
  Track? adopt(Track track) => null;
}

class _FakeRegistry implements SourceRegistry {
  _FakeRegistry(this._sources, this.descriptors);

  final Map<String, MusicSource> _sources;

  @override
  final List<domain.SourceDescriptor> descriptors;

  @override
  Set<String> get enabledChannelKeys => {
    for (final descriptor in descriptors)
      if (descriptor.enabled) descriptor.key,
  };

  @override
  List<String> get orderedChannelKeys => [
    for (final descriptor in descriptors) descriptor.key,
  ];

  @override
  MusicSource? byKey(String key) => _sources[key];

  @override
  MusicSource? forTrack(Track track) => _sources[track.id.sourceKey];

  @override
  Future<void> refresh() async {}

  @override
  Future<void> setOrder(List<String> keys) async {}

  @override
  Stream<void> get changes => const Stream.empty();
}

class _FakeArtistRepository implements ArtistRepository {
  @override
  Future<ArtistDetail> loadArtistPage(
    String sourceKey,
    String artistId, {
    int page = 1,
    int limit = kArtistPageSize,
  }) async => const ArtistDetail(id: 'artist-1', name: '歌手一号');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('遮罩歌手行打开歌手页，不再落到「查看全部结果」', (tester) async {
    usePaintedFrames();
    SharedPreferences.setMockInitialValues({});
    final playback = buildTestPlaybackProvider(facade: FakePlaybackFacade());
    addTearDown(playback.dispose);
    final selection = ChannelSelection(
      validKeys: () => const ['kw'],
      defaultKey: () => 'kw',
    );
    addTearDown(selection.dispose);
    final registry = _FakeRegistry(
      {'kw': _FakeMusicSource('kw')},
      const [
        SourceDescriptor(
          key: 'kw',
          displayName: '酷我音乐',
          kind: SourceKind.builtin,
          capabilities: SourceCapabilities(search: true, artist: true),
        ),
      ],
    );
    final search = SearchProvider(
      playback,
      selection: selection,
      catalogService: CatalogService(registry: registry),
      sourceRegistry: registry,
    );
    addTearDown(search.dispose);
    final sources = SourcesProvider(
      FakeSourcesBackend(
        channels: const [
          SourceDescriptor(
            key: 'kw',
            displayName: '酷我音乐',
            kind: SourceKind.builtin,
            discoverable: true,
            capabilities: SourceCapabilities(search: true, artist: true),
          ),
        ],
      ),
    );
    addTearDown(sources.dispose);
    final controller = GlobalSearchController();
    addTearDown(controller.dispose);
    var viewAllCalls = 0;

    final scope = ProviderTestScope();
    scope.put<SearchProvider>(search);
    scope.put<SourcesProvider>(sources);
    scope.put<ChannelSelection>(selection);
    scope.put<ArtistRepository>(_FakeArtistRepository());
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
            body: Center(
              child: GlobalSearchOverlay(
                controller: controller,
                onViewAllResults: () => viewAllCalls++,
              ),
            ),
          ),
        ),
      ),
    );

    controller.focus();
    await tester.pumpAndSettle();
    expect(find.byType(ChannelSearchBar), findsOneWidget);

    await tester.enterText(find.byType(EditableText), '周杰伦');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();

    final l10n = lookupAppLocalizations(const Locale('zh'));
    await tester.tap(find.text(l10n.searchKindArtists));
    await tester.pumpAndSettle();
    expect(find.text('歌手一号'), findsOneWidget);

    await tester.tap(find.text('歌手一号'));
    await tester.pumpAndSettle();

    expect(viewAllCalls, 0, reason: '歌手行不应再走「查看全部结果」');
    expect(find.byType(ArtistPage), findsOneWidget);
    expect(
      find.byType(ChannelSearchBar),
      findsNothing,
      reason: '歌手页出现时遮罩必须已经关闭',
    );
  });

  group('搜索辅助真实指针交互', () {
    late FakeMusicSource music;
    late FakeDiscoverSource discoverSource;
    late FakeSourceRegistry registrySources;
    late ChannelSelection selection;
    late PlaybackProvider playback;
    late FakeLibraryRepository libraryRepo;
    late LibraryProvider library;
    late SearchProvider search;
    late DiscoverSettings settings;
    late SourcesProvider sources;
    late ProviderTestScope scope;
    late GlobalSearchController controller;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      music =
          FakeMusicSource(
              'kw',
              capabilities: const SourceCapabilities(
                search: true,
                pagination: true,
              ),
            )
            ..onSearch = (query) async => SearchResult(
              items: [
                Track(
                  id: TrackId('kw', query.keyword),
                  title: 'result:${query.keyword}',
                  artists: const [],
                  album: 'Album',
                  duration: const Duration(seconds: 30),
                  origin: TrackOrigin.lx,
                  qualities: const [],
                  payload: {'songmid': query.keyword},
                ),
              ],
            );
      discoverSource = FakeDiscoverSource(sourceKey: 'kw')
        ..hotWords = const ['热搜一', '热搜二'];
      registrySources = FakeSourceRegistry({'kw': music});
      selection = ChannelSelection(
        validKeys: () => const ['kw'],
        defaultKey: () => 'kw',
        initialKey: 'kw',
      );
      playback = buildTestPlaybackProvider(facade: FakePlaybackFacade());
      libraryRepo = FakeLibraryRepository();
      library = LibraryProvider(
        repository: libraryRepo,
        playbackProvider: playback,
      );
      search = SearchProvider(
        playback,
        selection: selection,
        catalogService: CatalogService(registry: registrySources),
        sourceRegistry: registrySources,
      );
      final registry = testSettingsRegistry();
      settings = DiscoverSettings(settings: registry);
      await settings.init();
      scope = ProviderTestScope(
        registry: registry,
        overrides: [
          discoverSourcesProvider.overrideWithValue({'kw': discoverSource}),
        ],
      );
      scope.put<PlaybackProvider>(playback);
      scope.put<LibraryProvider>(library);
      scope.put<ChannelSelection>(selection);
      scope.put<SearchProvider>(search);
      scope.put<DiscoverSettings>(settings);
      sources = SourcesProvider(
        FakeSourcesBackend(
          channels: const [
            SourceDescriptor(
              key: 'kw',
              displayName: '酷我音乐',
              kind: SourceKind.builtin,
              discoverable: true,
              capabilities: SourceCapabilities(search: true),
            ),
          ],
        ),
      );
      scope.put<SourcesProvider>(sources);
      putCoverStore(scope);
      controller = GlobalSearchController();
      addTearDown(() async {
        controller.dispose();
        sources.dispose();
        settings.dispose();
        search.dispose();
        library.dispose();
        playback.dispose();
        selection.dispose();
        await libraryRepo.dispose();
      });
    });

    Future<void> openOverlay(
      WidgetTester tester, {
      bool reduceMotion = false,
    }) async {
      tester.view.physicalSize = const Size(1000, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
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
            appBuilder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(disableAnimations: reduceMotion),
              child: child!,
            ),
            home: Scaffold(
              body: Center(
                child: GlobalSearchOverlay(
                  controller: controller,
                  onViewAllResults: () {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      controller.focus();
      await tester.pumpAndSettle();
    }

    testWidgets('真实点击热搜芯片按当前渠道提交，并立即退出辅助态', (tester) async {
      await openOverlay(tester);
      expect(find.text('热搜一'), findsOneWidget);

      await tester.tap(find.text('热搜一'));
      await tester.pump();
      expect(find.text('热搜'), findsNothing);
      expect(find.byType(M3EListItem), findsNothing);
      await tester.pumpAndSettle();

      expect(music.lastQuery?.keyword, '热搜一');
      expect(find.text('result:热搜一'), findsOneWidget);
      expect(find.byType(ChannelSearchBar), findsOneWidget);
      expect(
        tester.widget<EditableText>(find.byType(EditableText)).controller.text,
        '热搜一',
      );
    });

    testWidgets('真实点击输入建议按当前渠道提交，不闪现该词建议', (tester) async {
      await openOverlay(tester);
      await tester.enterText(find.byType(EditableText), '热搜');
      await tester.pump();
      expect(find.byType(M3EListItem), findsNWidgets(2));

      await tester.tap(find.byKey(const ValueKey('searchSuggestion:热搜二')));
      await tester.pump();
      expect(find.byType(M3EListItem), findsNothing);
      await tester.pumpAndSettle();

      expect(music.lastQuery?.keyword, '热搜二');
      expect(find.text('result:热搜二'), findsOneWidget);
      expect(
        tester.widget<EditableText>(find.byType(EditableText)).controller.text,
        '热搜二',
      );
    });

    testWidgets('点击面板外区域仍关闭遮罩', (tester) async {
      await openOverlay(tester);
      expect(find.text('热搜一'), findsOneWidget);
      await tester.tapAt(const Offset(20, 700));
      await tester.pumpAndSettle();
      expect(find.byType(ChannelSearchBar), findsNothing);
      expect(find.text('热搜一'), findsNothing);
      expect(music.searchCalls, 0);
    });

    testWidgets('遮罩打开时切换显示热搜：关闭清空，重开空词加载', (tester) async {
      await openOverlay(tester);
      expect(discoverSource.hotSearchCalls, 1);
      expect(find.text('热搜一'), findsOneWidget);

      await settings.setShowHotSearches(false);
      await tester.pumpAndSettle();
      expect(find.text('热搜一'), findsNothing);
      expect(discoverSource.hotSearchCalls, 1);

      await settings.setShowHotSearches(true);
      await tester.pumpAndSettle();
      expect(discoverSource.hotSearchCalls, 2);
      expect(find.text('热搜一'), findsOneWidget);
    });

    testWidgets('减弱动效下热搜退场硬切且不占位', (tester) async {
      await openOverlay(tester, reduceMotion: true);
      expect(find.text('热搜一'), findsOneWidget);
      await settings.setShowHotSearches(false);
      await tester.pump();
      expect(find.text('热搜一'), findsNothing);
      expect(find.byType(AppPanel), findsNothing);
    });

    testWidgets('关闭热搜时空词遮罩回落结果面，保留原空态提示', (tester) async {
      await settings.setShowHotSearches(false);
      selection.select('nope');
      await openOverlay(tester);
      final l10n = lookupAppLocalizations(const Locale('zh'));
      expect(find.byType(SearchAssistPanel), findsNothing);
      expect(find.byType(SearchResultsView), findsOneWidget);
      expect(find.text(l10n.searchChannelUnsupported), findsOneWidget);
    });

    testWidgets('热搜退场动画保留内容并在结束后回落结果视图', (tester) async {
      await openOverlay(tester);
      expect(find.byType(SearchAssistPanel), findsOneWidget);
      expect(find.byType(SearchResultsView), findsNothing);

      await settings.setShowHotSearches(false);
      await tester.pump();
      expect(find.text('热搜一'), findsOneWidget);
      expect(find.byType(SearchAssistPanel), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 60));
      expect(find.text('热搜一'), findsOneWidget);

      await tester.pumpAndSettle();
      expect(find.text('热搜一'), findsNothing);
      expect(find.byType(SearchAssistPanel), findsNothing);
      expect(find.byType(SearchResultsView), findsOneWidget);
    });

    testWidgets('关闭热搜时打开遮罩，未聚焦开启开关后再聚焦空词加载热搜', (tester) async {
      await settings.setShowHotSearches(false);
      await openOverlay(tester);
      expect(discoverSource.hotSearchCalls, 0);
      expect(find.text('热搜一'), findsNothing);

      final focusNode = tester
          .widget<EditableText>(find.byType(EditableText))
          .focusNode;
      focusNode.unfocus();
      await tester.pumpAndSettle();
      await settings.setShowHotSearches(true);
      await tester.pumpAndSettle();
      expect(discoverSource.hotSearchCalls, 0, reason: '未聚焦时不加载热搜');
      expect(find.text('热搜一'), findsNothing);

      focusNode.requestFocus();
      await tester.pumpAndSettle();
      expect(discoverSource.hotSearchCalls, 1);
      expect(find.text('热搜一'), findsOneWidget);
    });
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:molia/domain/models/album.dart';
import 'package:molia/domain/models/artist.dart';
import 'package:molia/domain/models/discover.dart';
import 'package:molia/domain/models/source.dart';
import 'package:molia/domain/models/track.dart';
import 'package:molia/domain/ports/album_repository.dart';
import 'package:molia/domain/ports/artist_repository.dart';
import 'package:molia/l10n/app_localizations.dart';
import 'package:molia/pages/album_page.dart';
import 'package:molia/pages/artist_page.dart';
import 'package:molia/pages/discover_tracks_page.dart';
import 'package:molia/pages/library.dart';
import 'package:molia/providers/app_providers.dart';
import 'package:molia/providers/channel_selection.dart';
import 'package:molia/providers/library_provider.dart';
import 'package:molia/providers/playback_provider.dart';
import 'package:molia/providers/search_provider.dart';
import 'package:molia/providers/sources_provider.dart';
import 'package:molia/widgets/adaptive_layout.dart';
import 'package:molia/widgets/channel_picker.dart';
import 'package:molia/widgets/detail_page/detail_cover_header.dart';
import 'package:molia/widgets/detail_page/detail_hero_metrics.dart';
import 'package:molia/widgets/discover_tracks_skeleton.dart';
import 'package:molia/widgets/discover_layout.dart';
import 'package:molia/widgets/library_channel_selector.dart';
import 'package:molia/widgets/track_row.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/cover_test_support.dart';
import '../support/fake_discover_api.dart';
import '../support/fake_library_repository.dart';
import '../support/fake_sources_backend.dart';
import '../support/fakes.dart';
import '../support/provider_test_scope.dart';

Track _track(String id) => Track(
  id: TrackId('kw', id),
  title: '曲目 $id',
  artists: const [Artist(name: '歌手')],
  album: '专辑',
  duration: const Duration(minutes: 3),
  origin: TrackOrigin.builtin,
);

class _FakeAlbumRepository implements AlbumRepository {
  _FakeAlbumRepository(this.album);

  final Album album;

  @override
  Future<Album> loadAlbumPage(
    String sourceKey,
    String albumId, {
    int page = 1,
    int limit = kAlbumPageSize,
  }) async => album;
}

class _FakeArtistRepository implements ArtistRepository {
  _FakeArtistRepository(this.artist);

  final ArtistDetail artist;

  @override
  Future<ArtistDetail> loadArtistPage(
    String sourceKey,
    String artistId, {
    int page = 1,
    int limit = kArtistPageSize,
  }) async => artist;
}

SourcesProvider _multiSources() => SourcesProvider(
  FakeSourcesBackend(
    channels: const [
      SourceDescriptor(
        key: 'kw',
        displayName: '网易音乐',
        kind: SourceKind.builtin,
        discoverable: true,
        capabilities: SourceCapabilities(search: true),
      ),
      SourceDescriptor(
        key: 'tx',
        displayName: 'QQ音乐',
        kind: SourceKind.builtin,
        capabilities: SourceCapabilities(search: true),
      ),
      SourceDescriptor(
        key: 'bili',
        displayName: '哔哩哔哩',
        kind: SourceKind.builtin,
        capabilities: SourceCapabilities(search: true),
      ),
    ],
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeLibraryRepository repository;
  late FakePlaybackFacade backend;
  late PlaybackProvider playback;
  late LibraryProvider library;
  late ChannelSelection selection;
  late SearchProvider search;
  late FakeDiscoverSource source;
  late ProviderTestScope scope;
  late SourcesProvider sources;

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
    selection = ChannelSelection(
      validKeys: () => const ['kw', 'tx', 'bili'],
      defaultKey: () => 'kw',
      initialKey: 'kw',
    );
    search = SearchProvider(playback, selection: selection);
    source = FakeDiscoverSource(sourceKey: 'kw')
      ..leaderboards = const [
        DiscoverLeaderboard(id: 'kw__1', name: '飙升榜', bangid: '1'),
        DiscoverLeaderboard(id: 'kw__2', name: '新歌榜', bangid: '2'),
      ];
    scope = ProviderTestScope(
      overrides: [
        discoverSourcesProvider.overrideWithValue({'kw': source}),
      ],
    );
    scope.put<PlaybackProvider>(playback);
    scope.put<LibraryProvider>(library);
    scope.put<ChannelSelection>(selection);
    scope.put<SearchProvider>(search);
    putCoverStore(scope);
    sources = _multiSources();
  });

  tearDown(() {
    sources.dispose();
    search.dispose();
    selection.dispose();
    library.dispose();
    playback.dispose();
    repository.dispose();
  });

  Future<void> pumpAt(
    WidgetTester tester,
    Widget home, {
    required Size size,
    double textScale = 1,
    bool settle = true,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      scope.wrap(
        M3EMaterialApp(
          data: M3EThemeData(),
          theme: ThemeData.light(),
          locale: const Locale('zh'),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          supportedLocales: const [Locale('zh')],
          home: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(textScale)),
              child: home,
            ),
          ),
        ),
      ),
    );
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
      await tester.pump();
    }
  }

  Future<void> pumpLibrary(
    WidgetTester tester, {
    required Size size,
    bool rail = false,
    double textScale = 1,
  }) async {
    scope.put<SourcesProvider>(sources);
    scope.put<ChannelSelection>(selection);
    final page = Library(key: UniqueKey());
    await pumpAt(
      tester,
      Scaffold(
        body: rail
            ? Row(
                children: [
                  const SizedBox(width: 96),
                  Expanded(child: page),
                ],
              )
            : page,
      ),
      size: size,
      textScale: textScale,
    );
  }

  group('发现布局纯策略', () {
    test('热榜不足两列最小宽退单列，达到后沿用原公式', () {
      expect(discoverLeaderboardColumns(198), 1);
      expect(
        discoverLeaderboardColumns(discoverLeaderboardTwoColumnMinWidth - 1),
        1,
      );
      expect(
        discoverLeaderboardColumns(discoverLeaderboardTwoColumnMinWidth),
        2,
      );
      expect(discoverLeaderboardColumns(600), 2);
      expect(discoverLeaderboardColumns(656), 2);
      expect(discoverLeaderboardColumns(1000), 4);
    });

    test('渠道触发框仅在放不下完整名称时切紧凑图标', () {
      expect(
        libraryChannelSelectorNeedsCompactTrigger(
          maxWidth: 42,
          selectedNameWidth: 56,
          widestNameWidth: 64,
          hasSelectedItem: true,
        ),
        isTrue,
      );
      expect(
        libraryChannelSelectorNeedsCompactTrigger(
          maxWidth: 172,
          selectedNameWidth: 56,
          widestNameWidth: 64,
          hasSelectedItem: true,
        ),
        isFalse,
      );
    });

    test('顶部 tab 文案按可用宽显示，窄窗（222）退为仅图标', () {
      expect(
        discoverTabsShowLabels(
          availableWidth: 198,
          tabCount: 3,
          hasSelector: true,
          selectorWidth: 142,
        ),
        isFalse,
      );
      expect(
        discoverTabsShowLabels(
          availableWidth: 327,
          tabCount: 3,
          hasSelector: true,
          selectorWidth: 142,
        ),
        isFalse,
      );
      expect(
        discoverTabsShowLabels(
          availableWidth: 328,
          tabCount: 3,
          hasSelector: true,
          selectorWidth: 142,
        ),
        isTrue,
      );
      expect(
        discoverTabsShowLabels(
          availableWidth: 852,
          tabCount: 3,
          hasSelector: true,
          selectorWidth: 142,
        ),
        isTrue,
      );
    });
  });

  group('发现 / 资料库页紧凑布局', () {
    testWidgets('222×350 + 多渠道 + 3 tab：单行无溢出，紧凑触发器可切渠道', (tester) async {
      await pumpLibrary(tester, size: const Size(222, 350));
      expect(tester.takeException(), isNull);

      final trigger = find.byKey(LibraryChannelSelector.triggerKey);
      expect(trigger, findsOneWidget);
      expect(find.byType(M3ETabs), findsOneWidget);
      expect(find.byType(ChannelPicker), findsNothing);

      final triggerRect = tester.getRect(trigger);
      final tabsRect = tester.getRect(find.byType(M3ETabs));
      expect(triggerRect.width, greaterThanOrEqualTo(48));
      expect(triggerRect.height, greaterThanOrEqualTo(48));
      expect(
        tester.widget<M3EIconButton>(trigger).inflateHitTarget,
        isTrue,
        reason: '紧凑触发器视觉 40dp，外层命中区必须撑到 48dp',
      );
      expect(triggerRect.right, lessThanOrEqualTo(tabsRect.left + 0.01));
      expect(
        (triggerRect.center.dy - tabsRect.center.dy).abs(),
        lessThanOrEqualTo(4),
        reason: '渠道触发器与 tab 必须同一行',
      );
      expect(
        tester.widget<M3EIconButton>(trigger).semanticLabel,
        '网易音乐',
        reason: '紧凑触发器读屏标签保留完整渠道名',
      );

      await tester.tap(trigger);
      await tester.pumpAndSettle();
      expect(find.text('QQ音乐'), findsOneWidget);
      expect(find.text('哔哩哔哩'), findsOneWidget);
      await tester.tap(find.text('QQ音乐'));
      await tester.pumpAndSettle();
      expect(selection.key, 'tx');
      expect(tester.takeException(), isNull);
    });

    testWidgets('222×350 200% 字号无溢出', (tester) async {
      await pumpLibrary(tester, size: const Size(222, 350), textScale: 2);
      expect(tester.takeException(), isNull);
      expect(find.byKey(LibraryChannelSelector.triggerKey), findsOneWidget);
    });

    testWidgets('222×350 200% 字号：搜索建议面板 / 热榜 / 歌单不溢出', (tester) async {
      await pumpLibrary(tester, size: const Size(222, 350), textScale: 2);
      await tester.tap(find.byType(EditableText));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.enterText(find.byType(EditableText), '晴');
      await tester.pump(const Duration(milliseconds: 10));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      for (final icon in const [
        Icons.leaderboard_rounded,
        Icons.queue_music_rounded,
      ]) {
        await tester.tap(
          find.descendant(
            of: find.byType(M3ETabs),
            matching: find.byIcon(icon),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('222×350 热榜单列、歌单列表与搜索条不溢出', (tester) async {
      await pumpLibrary(tester, size: const Size(222, 350));
      expect(find.byType(EditableText), findsOneWidget);

      await tester.tap(
        find.descendant(
          of: find.byType(M3ETabs),
          matching: find.byIcon(Icons.leaderboard_rounded),
        ),
      );
      await tester.pumpAndSettle();
      final grid = tester.widget<SliverGrid>(
        find.byKey(const Key('discoverLeaderboardGrid')),
      );
      final delegate =
          grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
      expect(delegate.crossAxisCount, 1);
      expect(find.text('飙升榜'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(
        find.descendant(
          of: find.byType(M3ETabs),
          matching: find.byIcon(Icons.queue_music_rounded),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('discoverPlaylistList')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('800×360 横向：顶栏单行、热榜 2 列、搜索页不溢出', (tester) async {
      await pumpLibrary(tester, size: const Size(800, 360), rail: true);
      expect(tester.takeException(), isNull);

      final triggerRect = tester.getRect(
        find.byKey(LibraryChannelSelector.triggerKey),
      );
      final tabsRect = tester.getRect(find.byType(M3ETabs));
      expect(triggerRect.right, lessThanOrEqualTo(tabsRect.left + 0.01));
      expect((triggerRect.center.dy - tabsRect.center.dy).abs(), lessThan(4));
      expect(find.byType(ChannelPicker), findsOneWidget);

      await tester.tap(
        find.descendant(
          of: find.byType(M3ETabs),
          matching: find.byIcon(Icons.leaderboard_rounded),
        ),
      );
      await tester.pumpAndSettle();
      final grid = tester.widget<SliverGrid>(
        find.byKey(const Key('discoverLeaderboardGrid')),
      );
      final delegate =
          grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
      expect(delegate.crossAxisCount, 2);
      expect(tester.takeException(), isNull);

      await tester.tap(
        find.descendant(
          of: find.byType(M3ETabs),
          matching: find.byIcon(Icons.queue_music_rounded),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('discoverPlaylistGrid')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('详情页紧凑头', () {
    Widget discoverPage({int trackCount = 3}) => DiscoverTracksPage(
      title: '测试歌单',
      coverUrl: 'file:///tmp/molia-missing-cover.jpg',
      loader: (page) async => DiscoverDetail(
        info: DiscoverPlaylist(
          id: 'p1',
          name: '测试歌单',
          author: '作者',
          description: '简介',
          trackCount: trackCount,
        ),
        tracks: [
          for (var i = 1; i <= trackCount; i++)
            DiscoverTrack(
              sourceKey: 'kw',
              songId: '$i',
              title: '曲目 $i',
              artist: '歌手',
              album: '专辑',
            ),
        ],
      ),
    );

    Widget albumPage({int trackCount = 3}) => AlbumPage(
      repository: _FakeAlbumRepository(
        Album(
          id: 'a1',
          name: '测试专辑',
          artist: '歌手',
          coverUrl: 'file:///tmp/molia-missing-cover.jpg',
          year: 2024,
          tracks: [for (var i = 1; i <= trackCount; i++) _track('$i')],
        ),
      ),
      sourceKey: 'kw',
      albumId: 'a1',
    );

    Widget artistPage({int trackCount = 3}) => ArtistPage(
      repository: _FakeArtistRepository(
        ArtistDetail(
          id: 'ar1',
          name: '测试歌手',
          avatarUrl: 'file:///tmp/molia-missing-cover.jpg',
          description: '歌手简介',
          tracks: [for (var i = 1; i <= trackCount; i++) _track('$i')],
        ),
      ),
      sourceKey: 'kw',
      artistId: 'ar1',
    );

    Future<void> expectCompactDetail(
      WidgetTester tester, {
      required Widget Function() page,
      required Key coverKey,
      required double coverSize,
    }) async {
      await pumpAt(tester, page(), size: const Size(222, 350));
      expect(tester.takeException(), isNull, reason: '222×350 无溢出');
      expect(
        tester.getSize(find.byKey(coverKey)).width,
        coverSize,
        reason: '紧凑矮窗口封面为紧凑档',
      );
      expect(
        tester.getSize(find.byType(DetailCoverArtwork).first).width,
        coverSize,
        reason: '封面视觉与点击热区同步',
      );
      final firstTrack = find.text('曲目 1');
      expect(firstTrack, findsOneWidget);
      final rect = tester.getRect(firstTrack);
      expect(rect.top, greaterThanOrEqualTo(0));
      expect(rect.bottom, lessThanOrEqualTo(350));
      expect(find.byType(TrackRow), findsWidgets);
    }

    testWidgets('发现详情 222×350 / 800×360 无溢出且封面为紧凑档', (tester) async {
      await expectCompactDetail(
        tester,
        page: discoverPage,
        coverKey: const Key('discoverHeaderCover'),
        coverSize: 52,
      );
      await pumpAt(tester, discoverPage(), size: const Size(800, 360));
      expect(tester.takeException(), isNull);
      final cover = tester.getSize(
        find.byKey(const Key('discoverHeaderCover')),
      );
      expect(cover.width, 64);
      expect(find.text('曲目 1'), findsOneWidget);
      expect(tester.getRect(find.text('曲目 1')).bottom, lessThanOrEqualTo(360));
    });

    testWidgets('专辑 222×350 封面紧凑且首行可见；高窗口保持 96', (tester) async {
      await expectCompactDetail(
        tester,
        page: albumPage,
        coverKey: const Key('albumHeaderCover'),
        coverSize: 52,
      );
      await pumpAt(tester, albumPage(), size: const Size(400, 800));
      expect(tester.takeException(), isNull);
      expect(
        tester.getSize(find.byKey(const Key('albumHeaderCover'))).width,
        96,
      );
    });

    testWidgets('歌手 222×350 封面紧凑且首行可见', (tester) async {
      await expectCompactDetail(
        tester,
        page: artistPage,
        coverKey: const Key('artistHeaderAvatar'),
        coverSize: 52,
      );
    });

    testWidgets('800×360 专辑 / 歌手头部紧凑且不溢出', (tester) async {
      for (final entry in <(Widget Function(), Key)>[
        (albumPage, const Key('albumHeaderCover')),
        (artistPage, const Key('artistHeaderAvatar')),
      ]) {
        await pumpAt(tester, entry.$1(), size: const Size(800, 360));
        expect(tester.takeException(), isNull);
        expect(tester.getSize(find.byKey(entry.$2)).width, 64);
        expect(find.text('曲目 1'), findsOneWidget);
        expect(
          tester.getRect(find.text('曲目 1')).bottom,
          lessThanOrEqualTo(360),
        );
      }
    });

    testWidgets('200% 字号 + 222×350 / 800×360 详情页不溢出', (tester) async {
      for (final size in const [Size(222, 350), Size(800, 360)]) {
        for (final page in [discoverPage, albumPage, artistPage]) {
          await pumpAt(tester, page(), size: size, textScale: 2);
          expect(tester.takeException(), isNull, reason: '$size 200% 字号无溢出');
        }
      }
    });

    testWidgets('短视口/紧凑矮窗口「播放全部」仍在视口内', (tester) async {
      for (final entry in <(Widget Function(), Key)>[
        (discoverPage, const Key('discoverTracksPlayAll')),
        (albumPage, const Key('albumPlayAll')),
        (artistPage, const Key('artistPlayAll')),
      ]) {
        for (final size in const [Size(222, 350), Size(800, 360)]) {
          await pumpAt(tester, entry.$1(), size: size);
          expect(tester.takeException(), isNull);
          final action = find.byKey(entry.$2);
          expect(action, findsOneWidget);
          final rect = tester.getRect(action);
          expect(rect.top, greaterThanOrEqualTo(0));
          expect(rect.bottom, lessThanOrEqualTo(size.height));
        }
      }
    });

    testWidgets('详情骨架按同一档位同步封面尺寸', (tester) async {
      for (final entry in <(Size, double)>[
        (const Size(222, 350), 52),
        (const Size(800, 360), 64),
        (const Size(500, 800), 96),
      ]) {
        await pumpAt(
          tester,
          Scaffold(
            body: DiscoverTracksSkeleton(
              title: '测试歌单',
              tableColumns: false,
              coverUrl: 'file:///tmp/molia-missing-cover.jpg',
            ),
          ),
          size: entry.$1,
          settle: false,
        );
        expect(tester.takeException(), isNull);
        expect(
          tester.getSize(find.byType(DetailCoverArtwork).first).width,
          entry.$2,
        );
      }
    });

    testWidgets('发现详情 / 专辑 / 歌手：Hero 可见时 AppBar 标题留空，滚动后显示', (tester) async {
      final entries = <(Widget Function(), Key, String)>[
        (
          () => discoverPage(trackCount: 20),
          const Key('discoverAppBarTitle'),
          '测试歌单',
        ),
        (() => albumPage(trackCount: 20), const Key('albumAppBarTitle'), '专辑'),
        (
          () => artistPage(trackCount: 20),
          const Key('artistAppBarTitle'),
          '歌手',
        ),
      ];
      for (final entry in entries) {
        await pumpAt(tester, entry.$1(), size: const Size(222, 350));
        expect(tester.takeException(), isNull);
        final title = find.byKey(entry.$2);
        expect(title, findsOneWidget);
        expect(
          find.descendant(of: title, matching: find.text(entry.$3)),
          findsNothing,
          reason: '顶部 Hero 可见时 AppBar 不重复标题',
        );
        await tester.drag(find.byType(CustomScrollView), const Offset(0, -400));
        await tester.pumpAndSettle();
        expect(
          find.descendant(of: title, matching: find.text(entry.$3)),
          findsOneWidget,
          reason: '滚动过 Hero 后 AppBar 显示标题',
        );
        expect(tester.takeException(), isNull);
      }
    });

    test('DetailHeroMetrics 档位与封面尺寸', () {
      expect(
        DetailHeroMetrics.fromLayout(AdaptiveLayout.fromSize(500, 800))
            .coverSize,
        96,
      );
      expect(
        DetailHeroMetrics.fromLayout(AdaptiveLayout.fromSize(800, 360))
            .coverSize,
        64,
      );
      expect(
        DetailHeroMetrics.fromLayout(AdaptiveLayout.fromSize(222, 350))
            .coverSize,
        52,
      );
    });
  });
}

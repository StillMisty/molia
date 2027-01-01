import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molia/sources/builtin/builtin_transport.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:molia/domain/models/discover.dart';
import 'package:molia/domain/models/source.dart';
import 'package:molia/l10n/app_localizations.dart';
import 'package:molia/pages/library.dart';
import 'package:molia/providers/channel_selection.dart';
import 'package:molia/providers/app_providers.dart';
import 'package:molia/providers/library_provider.dart';
import 'package:molia/providers/playback_provider.dart';
import 'package:molia/providers/search_provider.dart';
import 'package:molia/providers/sources_provider.dart';
import 'package:molia/sources/builtin/discover_source.dart';
import 'package:molia/widgets/adaptive_layout.dart';
import 'package:molia/widgets/channel_search_bar.dart';
import 'package:molia/widgets/library_channel_selector.dart';
import 'package:molia/widgets/shell_page_visibility.dart';
import 'package:molia/widgets/shell_reselect.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_library_repository.dart';
import '../support/fake_sources_backend.dart';
import '../support/fakes.dart';
import '../support/provider_test_scope.dart';
import '../support/painted_frames.dart';

class _FakeDiscoverSource extends DiscoverSource {
  @override
  String get sourceKey => 'kw';

  @override
  List<DiscoverLeaderboard> get leaderboards => const [
    DiscoverLeaderboard(id: 'kw__1', name: '飙升榜', bangid: '1'),
  ];

  @override
  Future<List<DiscoverTrack>> leaderboardTracks(
    BuiltinTransport http,
    String bangid,
  ) async => const [];

  @override
  Future<DiscoverTags> tags(BuiltinTransport http) async =>
      const DiscoverTags();

  @override
  Future<DiscoverPlaylistPage> playlists(
    BuiltinTransport http,
    String tagId,
    int page,
  ) async => const DiscoverPlaylistPage(playlists: [], page: 1, limit: 20);

  @override
  Future<DiscoverPlaylistPage> searchPlaylists(
    BuiltinTransport http,
    String keyword,
    int page,
  ) async => const DiscoverPlaylistPage(playlists: [], page: 1, limit: 20);

  @override
  Future<DiscoverDetail> playlistDetail(
    BuiltinTransport http,
    String rawId,
    int page,
  ) async => const DiscoverDetail(
    info: DiscoverPlaylist(
      id: '',
      name: '',
      author: '',
      playCount: 0,
      trackCount: 0,
    ),
    tracks: [],
  );

  @override
  Future<List<String>> hotSearches(BuiltinTransport http) async => const [
    '热词一',
    '热词二',
  ];
}

SourcesProvider _fakeSources() => SourcesProvider(
  FakeSourcesBackend(
    channels: const [
      SourceDescriptor(
        key: 'kw',
        displayName: '酷我音乐',
        kind: SourceKind.builtin,
        discoverable: true,
      ),
    ],
  ),
);

/// 两个可搜索渠道：搜索 tab 常显，顶部渠道选择必须始终只有一个。
///
/// 名称刻意含 5 个汉字：窄屏下曾因下拉弹层继承触发框宽度只剩「前两个字」。
SourcesProvider _searchSources() => SourcesProvider(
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

  late SourcesProvider sources;
  late ProviderTestScope scope;
  late ChannelSelection selection;
  late PlaybackProvider playback;
  late LibraryProvider library;
  late SearchProvider search;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    sources = _fakeSources();
    selection = ChannelSelection(
      validKeys: () => const ['kw'],
      defaultKey: () => 'kw',
    );
    final repo = FakeLibraryRepository();
    playback = buildTestPlaybackProvider(
      facade: FakePlaybackFacade(),
      libraryRepository: repo,
    );
    library = LibraryProvider(repository: repo, playbackProvider: playback);
    search = SearchProvider(playback, selection: selection);
    scope = ProviderTestScope(
      overrides: [
        discoverSourcesProvider.overrideWithValue({
          'kw': _FakeDiscoverSource(),
        }),
      ],
    );
    scope.put<PlaybackProvider>(playback);
    scope.put<LibraryProvider>(library);
    scope.put<ChannelSelection>(selection);
  });

  tearDown(() {
    library.dispose();
    search.dispose();
    playback.dispose();
    selection.dispose();
    sources.dispose();
  });

  Future<void> pump(
    WidgetTester tester,
    double width, {
    SourcesProvider? sourcesOverride,
    ShellReselectSignal? reselect,
    bool? visible,
  }) async {
    tester.view.physicalSize = Size(width, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    scope.put<SourcesProvider>(sourcesOverride ?? sources);
    scope.put<ChannelSelection>(selection);
    scope.put<PlaybackProvider>(playback);
    scope.put<LibraryProvider>(library);
    scope.put<SearchProvider>(search);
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
          home: AdaptiveLayoutScope(
            layout: AdaptiveLayout.fromSize(width, 1000),
            child: Scaffold(
              body: visible == null
                  ? Library(reselect: reselect)
                  : ShellPageVisibility(
                      visible: visible,
                      child: Library(reselect: reselect),
                    ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('expanded 浏览 tab 仍用顶部 tab，不再有侧栏', (tester) async {
    await pump(tester, 900);
    expect(find.byKey(const Key('libraryBrowseSplit')), findsNothing);
    expect(find.byType(M3ETabs), findsOneWidget);
    // 宽可用宽下 tab 显示文案（不再按桌面 / 触摸平台一刀切）。
    expect(
      find.descendant(of: find.byType(M3ETabs), matching: find.text('热榜')),
      findsOneWidget,
    );
    expect(find.text('飙升榜'), findsOneWidget);

    await tester.tap(
      find.descendant(
        of: find.byType(M3ETabs),
        matching: find.byIcon(Icons.queue_music_rounded),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('飙升榜'), findsNothing);
    expect(find.byKey(const Key('libraryBrowseSplit')), findsNothing);
  });

  group('搜索入口', () {
    Finder tabIcon(IconData icon) =>
        find.descendant(of: find.byType(M3ETabs), matching: find.byIcon(icon));

    testWidgets('搜索条 hint 与胶囊垂直居中', (tester) async {
      final searchSources = _searchSources();
      addTearDown(searchSources.dispose);
      await pump(tester, 900, sourcesOverride: searchSources);

      final hint = find.text('搜索歌曲、歌手或歌词');
      expect(hint, findsOneWidget);
      final bar = find.ancestor(of: hint, matching: find.byType(M3ECard)).first;
      final barRect = tester.getRect(bar);
      final hintRect = tester.getRect(hint);
      expect(
        (hintRect.center.dy - barRect.center.dy).abs(),
        lessThanOrEqualTo(1.0),
        reason: 'hint 必须在搜索胶囊内垂直居中',
      );
    });

    testWidgets('无 chip 搜索条：多渠道也不渲染条内下拉，清除键保留焦点', (tester) async {
      final controller = TextEditingController();
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);
      await tester.pumpWidget(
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
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: ChannelSearchBar(
                controller: controller,
                focusNode: focusNode,
                hintText: '搜索歌曲、歌手或歌词',
                channels: const [
                  SourceDescriptor(
                    key: 'kw',
                    displayName: '酷我音乐',
                    kind: SourceKind.builtin,
                  ),
                  SourceDescriptor(
                    key: 'tx',
                    displayName: 'QQ音乐',
                    kind: SourceKind.builtin,
                  ),
                ],
                showChannelChip: false,
              ),
            ),
          ),
        ),
      );

      expect(find.byKey(ChannelSearchBar.channelPickerKey), findsNothing);
      expect(find.byType(M3ESearchBar), findsNothing);
      expect(find.byType(EditableText), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(ChannelSearchBar),
          matching: find.byIcon(Icons.search_rounded),
        ),
        findsOneWidget,
        reason: '资料库搜索条保留搜索图标',
      );

      await tester.enterText(find.byType(EditableText), '晴天');
      await tester.pump();
      await tester.tap(find.byIcon(Icons.close_rounded));
      await tester.pump();
      expect(controller.text, isEmpty);
      expect(focusNode.hasFocus, isTrue);
    });

    testWidgets('搜索 tab 聚焦时加载当前渠道热搜并显示芯片', (tester) async {
      final searchSources = _searchSources();
      addTearDown(searchSources.dispose);
      await pump(tester, 900, sourcesOverride: searchSources);
      if (find.byType(EditableText).evaluate().isEmpty) {
        await tester.tap(tabIcon(Icons.search_rounded));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.byType(EditableText));
      await tester.pumpAndSettle();
      expect(find.text('热词一'), findsOneWidget);
      expect(find.text('热词二'), findsOneWidget);
    });

    testWidgets('搜索 tab：顶部渠道选择常显，条内不重复，tab 宽度不跳', (tester) async {
      final searchSources = _searchSources();
      addTearDown(searchSources.dispose);
      await pump(tester, 900, sourcesOverride: searchSources);

      // 默认就是搜索 tab：顶部下拉在，搜索条内没有第二个渠道控件。
      expect(find.byType(LibraryChannelSelector), findsOneWidget);
      expect(find.byKey(ChannelSearchBar.channelPickerKey), findsNothing);
      expect(find.byType(M3ESearchBar), findsNothing);

      final selectorRect = tester.getRect(find.byType(LibraryChannelSelector));
      final tabsRect = tester.getRect(find.byType(M3ETabs));

      await tester.tap(tabIcon(Icons.leaderboard_rounded));
      await tester.pumpAndSettle();
      expect(tester.getRect(find.byType(LibraryChannelSelector)), selectorRect);
      expect(tester.getRect(find.byType(M3ETabs)), tabsRect);

      await tester.tap(tabIcon(Icons.search_rounded));
      await tester.pumpAndSettle();
      expect(find.byType(LibraryChannelSelector), findsOneWidget);
      expect(find.byKey(ChannelSearchBar.channelPickerKey), findsNothing);
    });

    testWidgets('窄屏：渠道名在触发框与下拉弹层里都完整显示', (tester) async {
      usePaintedFrames();
      final searchSources = _searchSources();
      addTearDown(searchSources.dispose);
      await pump(tester, 360, sourcesOverride: searchSources);

      final trigger = find.byKey(LibraryChannelSelector.triggerKey);
      expect(trigger, findsOneWidget);

      final triggerText = find.descendant(
        of: trigger,
        matching: find.text('网易音乐'),
      );
      expect(
        tester.renderObject<RenderParagraph>(triggerText).didExceedMaxLines,
        isFalse,
        reason: '触发框不能再只剩「前两个字 + 省略号」',
      );

      await tester.tap(trigger);
      await tester.pumpAndSettle();

      for (final name in ['网易音乐', '哔哩哔哩', 'QQ音乐']) {
        final itemText = find.text(name).last;
        expect(
          tester.renderObject<RenderParagraph>(itemText).didExceedMaxLines,
          isFalse,
          reason: '$name 在下拉弹层里应完整显示',
        );
      }

      expect(
        find.byIcon(Icons.check_rounded),
        findsOneWidget,
        reason: '只有选中行显示勾，未选中行不预留右侧槽位',
      );

      await tester.tap(find.text('哔哩哔哩').last);
      await tester.pumpAndSettle();

      final selectedText = find.descendant(
        of: find.byKey(LibraryChannelSelector.triggerKey),
        matching: find.text('哔哩哔哩'),
      );
      expect(selectedText, findsOneWidget);
      expect(
        tester.renderObject<RenderParagraph>(selectedText).didExceedMaxLines,
        isFalse,
        reason: '切换后的渠道名也要完整显示',
      );
    });

    testWidgets('重复点击资料库：切回搜索 tab 并聚焦搜索框', (tester) async {
      final searchSources = _searchSources();
      addTearDown(searchSources.dispose);
      final reselect = ShellReselectSignal();
      await pump(
        tester,
        900,
        sourcesOverride: searchSources,
        reselect: reselect,
      );

      await tester.tap(tabIcon(Icons.leaderboard_rounded));
      await tester.pumpAndSettle();
      expect(find.byType(EditableText), findsNothing);

      reselect.trigger();
      await tester.pumpAndSettle();

      final field = tester.widget<EditableText>(find.byType(EditableText));
      expect(field.focusNode.hasFocus, isTrue);
    });

    testWidgets('重复点击资料库：没有搜索 tab 时保持原语义（不聚焦）', (tester) async {
      final reselect = ShellReselectSignal();
      await pump(tester, 900, reselect: reselect);

      // 当前渠道不可搜索：搜索 tab 隐藏，仍停在浏览 tab。
      expect(find.byType(EditableText), findsNothing);
      reselect.trigger();
      await tester.pumpAndSettle();
      expect(find.byType(EditableText), findsNothing);
      expect(find.text('飙升榜'), findsOneWidget);
    });

    testWidgets('切 tab 后搜索框失焦（顶部 tab 与滑动切页）', (tester) async {
      final searchSources = _searchSources();
      addTearDown(searchSources.dispose);
      await pump(tester, 900, sourcesOverride: searchSources);

      await tester.tap(find.byType(EditableText));
      await tester.pump();
      final focusNode = tester
          .widget<EditableText>(find.byType(EditableText))
          .focusNode;
      expect(focusNode.hasFocus, isTrue);

      await tester.tap(tabIcon(Icons.leaderboard_rounded));
      await tester.pumpAndSettle();
      expect(focusNode.hasFocus, isFalse, reason: '顶部 tab 切换后搜索框应失焦');

      await tester.tap(tabIcon(Icons.search_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(EditableText));
      await tester.pump();
      expect(focusNode.hasFocus, isTrue);

      await tester.fling(find.byType(PageView), const Offset(-600, 0), 1000);
      await tester.pumpAndSettle();
      expect(focusNode.hasFocus, isFalse, reason: '滑动切 tab 后搜索框应失焦');
    });

    testWidgets('搜索激活时系统返回先清搜索并失焦，不离开页面', (tester) async {
      final searchSources = _searchSources();
      addTearDown(searchSources.dispose);
      await pump(tester, 900, sourcesOverride: searchSources, visible: true);

      await tester.tap(find.byType(EditableText));
      await tester.pump();
      await tester.enterText(find.byType(EditableText), '晴天');
      await tester.pump();

      final field = tester.widget<EditableText>(find.byType(EditableText));
      final focusNode = field.focusNode;
      expect(focusNode.hasFocus, isTrue);
      expect(search.isSearchActive, isTrue);
      expect(scope.backOwnership.pageClaimsAny, isTrue);
      final popScope = tester.widget<PopScope<dynamic>>(
        find
            .descendant(
              of: find.byType(Library),
              matching: find.byWidgetPredicate((widget) => widget is PopScope),
            )
            .first,
      );
      expect(popScope.canPop, isFalse);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(find.byType(Library), findsOneWidget);
      expect(search.isSearchActive, isFalse);
      expect(
        tester.widget<EditableText>(find.byType(EditableText)).controller.text,
        isEmpty,
      );
      expect(focusNode.hasFocus, isFalse);
      expect(scope.backOwnership.pageClaimsAny, isFalse);
    });

    testWidgets('搜索激活后切到榜单 tab：返回不被不可见搜索占用', (tester) async {
      final searchSources = _searchSources();
      addTearDown(searchSources.dispose);
      await pump(tester, 900, sourcesOverride: searchSources, visible: true);

      await tester.tap(find.byType(EditableText));
      await tester.pump();
      await tester.enterText(find.byType(EditableText), '晴天');
      await tester.pump();
      final controller = tester
          .widget<EditableText>(find.byType(EditableText))
          .controller;
      expect(search.isSearchActive, isTrue);
      expect(scope.backOwnership.pageClaimsAny, isTrue);

      await tester.tap(tabIcon(Icons.leaderboard_rounded));
      await tester.pumpAndSettle();
      expect(search.isSearchActive, isTrue, reason: '切 tab 保留搜索会话');
      expect(
        scope.backOwnership.pageClaimsAny,
        isFalse,
        reason: '搜索 tab 不可见时不占用返回',
      );
      final popScope = tester.widget<PopScope<dynamic>>(
        find
            .descendant(
              of: find.byType(Library),
              matching: find.byWidgetPredicate((widget) => widget is PopScope),
            )
            .first,
      );
      expect(popScope.canPop, isTrue);

      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(search.isSearchActive, isTrue, reason: '返回不应清掉不可见的搜索');
      expect(controller.text, '晴天');
    });

    testWidgets('隐藏页的搜索不占用返回', (tester) async {
      final searchSources = _searchSources();
      addTearDown(searchSources.dispose);
      await pump(tester, 900, sourcesOverride: searchSources, visible: false);

      search.updateSearchQuery('晴天');
      await tester.pump();
      expect(search.isSearchActive, isTrue);
      expect(scope.backOwnership.pageClaimsAny, isFalse, reason: '隐藏页不能占用返回');

      final popScope = tester.widget<PopScope<dynamic>>(
        find
            .descendant(
              of: find.byType(Library),
              matching: find.byWidgetPredicate((widget) => widget is PopScope),
            )
            .first,
      );
      expect(popScope.canPop, isTrue, reason: '隐藏页的 PopScope 不能拦返回');

      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(search.isSearchActive, isTrue, reason: '隐藏页不应消费这次返回');
      search.clearSearch();
    });
  });

  testWidgets('资料库返回占用判定：仅页面可见、搜索激活且搜索 tab 在渲染时接管', (tester) async {
    Future<Map<String, bool>> evaluate({required bool visible}) async {
      final result = <String, bool>{};
      await tester.pumpWidget(
        ShellPageVisibility(
          visible: visible,
          child: Builder(
            builder: (context) {
              result['searching'] = libraryBackClaim(
                context: context,
                searching: true,
                searchTabRendered: true,
              );
              result['otherTab'] = libraryBackClaim(
                context: context,
                searching: true,
                searchTabRendered: false,
              );
              result['idle'] = libraryBackClaim(
                context: context,
                searching: false,
                searchTabRendered: true,
              );
              return const SizedBox();
            },
          ),
        ),
      );
      return result;
    }

    final visible = await evaluate(visible: true);
    expect(visible['searching'], isTrue);
    expect(visible['otherTab'], isFalse, reason: '其它 tab 渲染时不能清不可见搜索');
    expect(visible['idle'], isFalse);

    final hidden = await evaluate(visible: false);
    expect(hidden['searching'], isFalse, reason: '隐藏页的残留登记不能截胡返回');
  });
}

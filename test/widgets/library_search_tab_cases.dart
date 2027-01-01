import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:molia/data/catalog/catalog_service.dart';
import 'package:molia/data/settings/settings_keys.dart';
import 'package:molia/domain/models/catalog.dart';
import 'package:molia/domain/models/source.dart' show SourceCapabilities;
import 'package:molia/domain/models/track.dart';
import 'package:molia/l10n/app_localizations.dart';
import 'package:molia/providers/app_providers.dart';
import 'package:molia/providers/channel_selection.dart';
import 'package:molia/providers/library_provider.dart';
import 'package:molia/providers/playback_provider.dart';
import 'package:molia/providers/search_provider.dart';
import 'package:molia/services/discover_settings.dart';
import 'package:molia/widgets/ai_dj_carousel.dart';
import 'package:molia/widgets/app_card.dart';
import 'package:molia/widgets/cross_fade_swap.dart';
import 'package:molia/widgets/library_search_tab.dart';
import 'package:molia/widgets/search_assist_panel.dart';
import 'package:molia/widgets/search_results_view.dart';
import 'package:molia/widgets/search_section.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/cover_test_support.dart';
import '../support/fake_discover_api.dart';
import '../support/fake_library_repository.dart';
import '../support/fake_music_source.dart';
import '../support/provider_test_scope.dart';
import '../support/settings_test_support.dart';

import '../support/fakes.dart';

/// 资料库搜索 tab：浏览态与结果态之间用 CrossFadeSwap，AI 轮播用 AnimatedSize
/// 收起/展开；减弱动效时尺寸动画时长归零。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late PlaybackProvider playback;
  late ChannelSelection selection;
  late SearchProvider search;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    playback = buildTestPlaybackProvider(facade: FakePlaybackFacade());
    selection = ChannelSelection(
      validKeys: () => const [],
      defaultKey: () => '',
    );
    search = SearchProvider(playback, selection: selection);
  });

  tearDown(() {
    search.dispose();
    selection.dispose();
    playback.dispose();
  });

  Future<void> pumpTab(
    WidgetTester tester, {
    bool reduceMotion = false,
    ValueListenable<double>? backPreview,
  }) async {
    tester.view.physicalSize = const Size(900, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final scope = ProviderTestScope()..put<SearchProvider>(search);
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
          home: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(disableAnimations: reduceMotion),
              child: Scaffold(body: LibrarySearchTab(backPreview: backPreview)),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('输入后浏览态换成结果态，清空后恢复；全程无溢出', (tester) async {
    await pumpTab(tester);
    expect(find.byType(CrossFadeSwap), findsOneWidget);
    expect(find.byType(SearchSection), findsNothing);

    await tester.enterText(find.byType(EditableText), '晴天');
    await tester.pump();
    // 过渡中间帧：轮播尺寸收缩与新内容交叉淡化同时进行。
    await tester.pump(const Duration(milliseconds: 60));
    expect(tester.takeException(), isNull);
    expect(find.byType(SearchSection), findsOneWidget);

    await tester.pumpAndSettle();
    expect(find.byType(SearchSection), findsOneWidget);

    await tester.enterText(find.byType(EditableText), '');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(tester.takeException(), isNull);
    // 离场层在过渡结束前仍带着旧的结果面，落定后才彻底移除。
    await tester.pumpAndSettle();
    expect(find.byType(SearchSection), findsNothing);
  });

  testWidgets('减弱动效：AnimatedSize 时长为零', (tester) async {
    await pumpTab(tester, reduceMotion: true);
    final size = tester.widget<AnimatedSize>(find.byType(AnimatedSize));
    expect(size.duration, Duration.zero);
  });

  testWidgets('搜索结果滚动视图拖动收起键盘', (tester) async {
    await pumpTab(tester);
    await tester.enterText(find.byType(EditableText), '晴天');
    await tester.pumpAndSettle();

    final scrollView = tester.widget<CustomScrollView>(
      find.descendant(
        of: find.byType(SearchSection),
        matching: find.byType(CustomScrollView),
      ),
    );
    expect(
      scrollView.keyboardDismissBehavior,
      ScrollViewKeyboardDismissBehavior.onDrag,
    );
  });

  testWidgets('预测返回进度逐帧推进只重排包装层，不重建搜索结果子树', (tester) async {
    final progress = ValueNotifier<double>(0);
    addTearDown(progress.dispose);
    await pumpTab(tester, backPreview: progress);
    await tester.enterText(find.byType(EditableText), '晴天');
    await tester.pumpAndSettle();
    expect(find.byType(SearchSection), findsOneWidget);

    final resultsBefore = tester.widget<SearchResultsView>(
      find.byType(SearchResultsView),
    );
    final sectionBefore = tester.widget<SearchSection>(
      find.byType(SearchSection),
    );
    final swapBefore = tester.widget<CrossFadeSwap>(find.byType(CrossFadeSwap));

    for (final value in const <double>[0.1, 0.25, 0.5, 0.8]) {
      progress.value = value;
      await tester.pump();
      expect(
        tester.widget<SearchResultsView>(find.byType(SearchResultsView)),
        same(resultsBefore),
        reason: '进度 $value 时搜索结果子树不能重建',
      );
      expect(
        tester.widget<SearchSection>(find.byType(SearchSection)),
        same(sectionBefore),
      );
      expect(
        tester.widget<CrossFadeSwap>(find.byType(CrossFadeSwap)),
        same(swapBefore),
      );
      final opacities = tester
          .widgetList<Opacity>(
            find.ancestor(
              of: find.byType(SearchSection),
              matching: find.byType(Opacity),
            ),
          )
          .map((widget) => widget.opacity);
      expect(
        opacities.any((opacity) => (opacity - (1 - value)).abs() < 0.01),
        isTrue,
        reason: '正常内容仍按进度淡出到浏览态',
      );
    }
    progress.value = 0;
    await tester.pump();
    expect(
      tester.widget<SearchResultsView>(find.byType(SearchResultsView)),
      same(resultsBefore),
      reason: '取消回弹归零后子树仍沿用同一实例',
    );
  });

  group('搜索辅助交互', () {
    late FakeMusicSource music;
    late FakeDiscoverSource discoverSource;
    late ChannelSelection hostSelection;
    late SearchProvider hostSearch;
    late PlaybackProvider hostPlayback;
    late FakeLibraryRepository hostRepo;
    late LibraryProvider hostLibrary;
    late DiscoverSettings settings;
    late ProviderTestScope scope;

    Future<void> pumpHost(
      WidgetTester tester, {
      bool ready = true,
      Map<String, Object> prefs = const {},
      bool reduceMotion = false,
    }) async {
      SharedPreferences.setMockInitialValues(prefs);
      final registry = testSettingsRegistry();
      settings = DiscoverSettings(settings: registry);
      if (ready) await settings.init();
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
      final registrySources = FakeSourceRegistry({'kw': music});
      hostSelection = ChannelSelection(
        validKeys: () => const ['kw'],
        defaultKey: () => 'kw',
        initialKey: 'kw',
      );
      hostPlayback = buildTestPlaybackProvider(facade: FakePlaybackFacade());
      hostRepo = FakeLibraryRepository();
      hostLibrary = LibraryProvider(
        repository: hostRepo,
        playbackProvider: hostPlayback,
      );
      hostSearch = SearchProvider(
        hostPlayback,
        selection: hostSelection,
        catalogService: CatalogService(registry: registrySources),
        sourceRegistry: registrySources,
      );
      scope = ProviderTestScope(
        registry: registry,
        overrides: [
          discoverSourcesProvider.overrideWithValue({'kw': discoverSource}),
        ],
      );
      scope.put<PlaybackProvider>(hostPlayback);
      scope.put<LibraryProvider>(hostLibrary);
      scope.put<ChannelSelection>(hostSelection);
      scope.put<SearchProvider>(hostSearch);
      scope.put<DiscoverSettings>(settings);
      putCoverStore(scope);
      addTearDown(() async {
        settings.dispose();
        hostSearch.dispose();
        hostLibrary.dispose();
        hostPlayback.dispose();
        hostSelection.dispose();
        await hostRepo.dispose();
      });
      tester.view.physicalSize = const Size(900, 1200);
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
            home: Builder(
              builder: (context) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(disableAnimations: reduceMotion),
                child: const Scaffold(body: LibrarySearchTab()),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('真实点击热搜芯片按当前渠道提交，并立即退出辅助态', (tester) async {
      await pumpHost(tester);
      await tester.tap(find.byType(EditableText));
      await tester.pumpAndSettle();
      expect(find.text('热搜一'), findsOneWidget);

      await tester.tap(find.text('热搜一'));
      await tester.pump();
      expect(find.text('热搜'), findsNothing);
      expect(find.byType(M3EListItem), findsNothing);
      await tester.pumpAndSettle();

      expect(music.lastQuery?.keyword, '热搜一');
      expect(find.text('result:热搜一'), findsOneWidget);
      expect(
        tester.widget<EditableText>(find.byType(EditableText)).controller.text,
        '热搜一',
      );
      expect(find.byType(SearchAssistPanel), findsOneWidget);
      expect(find.text('热搜'), findsNothing);
    });

    testWidgets('真实点击输入建议按当前渠道提交，不闪现该词建议', (tester) async {
      await pumpHost(tester);
      await tester.tap(find.byType(EditableText));
      await tester.pumpAndSettle();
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

    testWidgets('点击面板外区域仍失焦并收起热搜', (tester) async {
      await pumpHost(tester);
      await tester.tap(find.byType(EditableText));
      await tester.pumpAndSettle();
      expect(find.text('热搜一'), findsOneWidget);
      final focusNode = tester
          .widget<EditableText>(find.byType(EditableText))
          .focusNode;
      expect(focusNode.hasFocus, isTrue);

      await tester.tapAt(const Offset(450, 1100));
      await tester.pump();
      expect(focusNode.hasFocus, isFalse);
      await tester.pumpAndSettle();
      expect(find.text('热搜一'), findsNothing);
      expect(find.byType(AppPanel), findsNothing);
      expect(music.searchCalls, 0);
    });

    testWidgets('键盘 ↑↓ / Enter 仍选中建议并提交', (tester) async {
      await pumpHost(tester);
      await tester.tap(find.byType(EditableText));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(EditableText), '热搜');
      await tester.pump();
      expect(find.byType(M3EListItem), findsNWidgets(2));

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(music.lastQuery?.keyword, '热搜一');
      expect(find.text('result:热搜一'), findsOneWidget);
      expect(find.byType(M3EListItem), findsNothing);
    });

    testWidgets('偏好未读完不发热搜请求；关闭停用热搜但搜索仍可用，重新开启空词聚焦加载', (tester) async {
      await pumpHost(
        tester,
        ready: false,
        prefs: {kShowHotSearches.name: false},
      );
      await tester.tap(find.byType(EditableText));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(discoverSource.hotSearchCalls, 0);
      expect(find.text('热搜一'), findsNothing);

      await settings.init();
      await tester.pumpAndSettle();
      expect(discoverSource.hotSearchCalls, 0);
      expect(find.text('热搜一'), findsNothing);

      await tester.enterText(find.byType(EditableText), '晴天');
      await tester.pump();
      expect(find.byType(M3EListItem), findsNothing);
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(music.lastQuery?.keyword, '晴天');
      expect(find.text('result:晴天'), findsOneWidget);

      await tester.enterText(find.byType(EditableText), '');
      await tester.tap(find.byType(EditableText));
      await tester.pumpAndSettle();
      await settings.setShowHotSearches(true);
      await tester.pumpAndSettle();
      expect(discoverSource.hotSearchCalls, 1);
      expect(find.text('热搜一'), findsOneWidget);
    });

    testWidgets('搜索页打开时关闭立即收起并清空派生建议，重开后再加载出现', (tester) async {
      await pumpHost(tester);
      await tester.tap(find.byType(EditableText));
      await tester.pumpAndSettle();
      expect(discoverSource.hotSearchCalls, 1);
      expect(find.text('热搜一'), findsOneWidget);

      await settings.setShowHotSearches(false);
      await tester.pumpAndSettle();
      expect(find.text('热搜一'), findsNothing);
      expect(find.text('热搜'), findsNothing);
      expect(discoverSource.hotSearchCalls, 1);

      await settings.setShowHotSearches(true);
      await tester.pumpAndSettle();
      expect(discoverSource.hotSearchCalls, 2);
      expect(find.text('热搜一'), findsOneWidget);
    });

    testWidgets('减弱动效下热搜退场硬切且不占位', (tester) async {
      await pumpHost(tester, reduceMotion: true);
      await tester.tap(find.byType(EditableText));
      await tester.pumpAndSettle();
      expect(find.text('热搜一'), findsOneWidget);

      await tester.tapAt(const Offset(450, 1100));
      await tester.pump();
      expect(find.text('热搜一'), findsNothing);
      expect(find.byType(AppPanel), findsNothing);
      expect(tester.getSize(find.byType(SearchAssistPanel)).height, 0);
    });

    testWidgets('显示热搜开 / 关两种状态下，七个渠道直接键入提交仍搜当前渠道', (tester) async {
      SharedPreferences.setMockInitialValues({});
      const keys = ['wy', 'tx', 'kg', 'kw', 'mg', 'qs', 'bili'];
      final registry = testSettingsRegistry();
      final allSettings = DiscoverSettings(settings: registry);
      await allSettings.init();
      final allSources = <String, FakeMusicSource>{
        for (final key in keys)
          key:
              FakeMusicSource(
                  key,
                  capabilities: const SourceCapabilities(
                    search: true,
                    pagination: true,
                  ),
                )
                ..onSearch = (query) async => SearchResult(
                  items: [
                    Track(
                      id: TrackId(key, query.keyword),
                      title: 'result:$key:${query.keyword}',
                      artists: const [],
                      album: 'Album',
                      duration: const Duration(seconds: 30),
                      origin: TrackOrigin.builtin,
                      qualities: const [],
                      payload: {'id': query.keyword},
                    ),
                  ],
                ),
      };
      final sourceRegistry = FakeSourceRegistry(allSources);
      final allSelection = ChannelSelection(
        validKeys: () => keys,
        defaultKey: () => 'kw',
        initialKey: 'kw',
      );
      final allPlayback = buildTestPlaybackProvider(
        facade: FakePlaybackFacade(),
      );
      final allRepo = FakeLibraryRepository();
      final allLibrary = LibraryProvider(
        repository: allRepo,
        playbackProvider: allPlayback,
      );
      final allSearch = SearchProvider(
        allPlayback,
        selection: allSelection,
        catalogService: CatalogService(registry: sourceRegistry),
        sourceRegistry: sourceRegistry,
      );
      final allDiscover = <String, FakeDiscoverSource>{
        for (final key in keys)
          key: FakeDiscoverSource(sourceKey: key)..hotWords = ['热-$key'],
      };
      final allScope = ProviderTestScope(
        registry: registry,
        overrides: [discoverSourcesProvider.overrideWithValue(allDiscover)],
      );
      allScope.put<PlaybackProvider>(allPlayback);
      allScope.put<LibraryProvider>(allLibrary);
      allScope.put<ChannelSelection>(allSelection);
      allScope.put<SearchProvider>(allSearch);
      allScope.put<DiscoverSettings>(allSettings);
      putCoverStore(allScope);
      addTearDown(() async {
        allSettings.dispose();
        allSearch.dispose();
        allLibrary.dispose();
        allPlayback.dispose();
        allSelection.dispose();
        await allRepo.dispose();
      });
      tester.view.physicalSize = const Size(900, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        allScope.wrap(
          M3EMaterialApp(
            data: M3EThemeData.fromMaterial(ThemeData.light()),
            theme: ThemeData.light(),
            locale: const Locale('zh'),
            localizationsDelegates: const [
              AppLocalizations.delegate,
              ...GlobalMaterialLocalizations.delegates,
            ],
            supportedLocales: const [Locale('zh')],
            home: const Scaffold(body: LibrarySearchTab()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      for (final enabled in const [true, false]) {
        await allSettings.setShowHotSearches(enabled);
        await tester.pumpAndSettle();
        for (final key in keys) {
          allSelection.select(key);
          await tester.pumpAndSettle();
          final keyword = 'typed-$key-${enabled ? 'on' : 'off'}';
          await tester.enterText(find.byType(EditableText), keyword);
          await tester.pump();
          await tester.testTextInput.receiveAction(TextInputAction.search);
          await tester.pumpAndSettle();
          expect(
            allSources[key]!.lastQuery?.keyword,
            keyword,
            reason: '$key enabled=$enabled',
          );
          expect(
            find.text('result:$key:$keyword'),
            findsOneWidget,
            reason: '$key enabled=$enabled',
          );
        }
      }
    });
  });

  testWidgets('预览浏览层：heightFactor 跟随进度、轮播实例稳定、归零卸载', (tester) async {
    final progress = ValueNotifier<double>(0);
    addTearDown(progress.dispose);
    await pumpTab(tester, backPreview: progress);
    await tester.enterText(find.byType(EditableText), '晴天');
    await tester.pumpAndSettle();
    expect(find.byType(SearchSection), findsOneWidget);
    expect(find.byType(AiDjCarousel), findsNothing);

    Align browseAlign() => tester.widget<Align>(
      find.byWidgetPredicate(
        (widget) => widget is Align && widget.child is AiDjCarousel,
      ),
    );

    progress.value = 0.35;
    await tester.pump();
    expect(find.byType(AiDjCarousel), findsOneWidget);
    final carousel = tester.widget<AiDjCarousel>(find.byType(AiDjCarousel));
    expect(browseAlign().heightFactor, closeTo(0.35, 0.001));

    progress.value = 0.8;
    await tester.pump();
    expect(browseAlign().heightFactor, closeTo(0.8, 0.001));
    expect(
      tester.widget<AiDjCarousel>(find.byType(AiDjCarousel)),
      same(carousel),
      reason: '轮播子树不随进度重建',
    );

    progress.value = 1.0;
    await tester.pump();
    expect(browseAlign().heightFactor, closeTo(1, 0.001));
    expect(
      tester.widget<AiDjCarousel>(find.byType(AiDjCarousel)),
      same(carousel),
    );

    // 取消回弹逐步归零：进度继续驱动裁剪，归零后浏览层卸载并恢复搜索态。
    progress.value = 0.4;
    await tester.pump();
    expect(browseAlign().heightFactor, closeTo(0.4, 0.001));
    progress.value = 0.15;
    await tester.pump();
    expect(browseAlign().heightFactor, closeTo(0.15, 0.001));
    progress.value = 0;
    await tester.pump();
    expect(find.byType(AiDjCarousel), findsNothing);
    expect(find.byType(SearchSection), findsOneWidget);
    final normalOpacities = tester
        .widgetList<Opacity>(
          find.ancestor(
            of: find.byType(SearchSection),
            matching: find.byType(Opacity),
          ),
        )
        .map((widget) => widget.opacity);
    expect(
      normalOpacities.any((opacity) => (opacity - 1).abs() < 0.01),
      isTrue,
      reason: '归零后正常内容完全恢复到不透明',
    );
  });
}

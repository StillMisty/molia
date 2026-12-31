import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:molia/data/catalog/catalog_service.dart';
import 'package:molia/domain/models/ai_dj.dart';
import 'package:molia/domain/models/library.dart';
import 'package:molia/domain/models/source.dart';
import 'package:molia/domain/models/track.dart';
import 'package:molia/l10n/app_localizations.dart';
import 'package:molia/pages/ai_dj_history_page.dart';
import 'package:molia/pages/ai_dj_page.dart';
import 'package:molia/pages/ai_dj_preferences_page.dart';
import 'package:molia/pages/favorites/favorites_header.dart';
import 'package:molia/pages/favorites/favorites_page.dart';
import 'package:molia/pages/font_cover_settings_page.dart';
import 'package:molia/pages/library.dart';
import 'package:molia/pages/nowplaying.dart';
import 'package:molia/pages/onboarding_flow.dart';
import 'package:molia/pages/settings_page.dart';
import 'package:molia/providers/ai_dj_provider.dart';
import 'package:molia/providers/app_providers.dart';
import 'package:molia/providers/channel_selection.dart';
import 'package:molia/providers/library_provider.dart';
import 'package:molia/providers/playback_provider.dart';
import 'package:molia/providers/search_provider.dart';
import 'package:molia/providers/sources_provider.dart';
import 'package:molia/services/ai/ai_settings_store.dart';
import 'package:molia/widgets/adaptive_layout.dart';
import 'package:molia/widgets/app_dialogs.dart';
import 'package:molia/widgets/app_sheet.dart';
import 'package:molia/widgets/card_list_surface.dart';
import 'package:molia/widgets/collection_track_list.dart';
import 'package:molia/widgets/cover_picker_sheet.dart';
import 'package:molia/widgets/modal_page_navigator.dart';
import 'package:molia/widgets/player.dart';
import 'package:molia/widgets/predictive_back.dart';
import 'package:molia/widgets/row_actions.dart';
import 'package:molia/widgets/settings/settings_subpage.dart';
import 'package:molia/widgets/settings/tiles/settings_tiles_support.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/back_ownership_test_support.dart';

import '../support/ai_dj_test_support.dart';
import '../support/cover_test_support.dart';
import '../support/fake_ai_generator.dart';
import '../support/fake_library_repository.dart';
import '../support/fake_music_source.dart';
import '../support/fake_sources_backend.dart';
import '../support/fakes.dart';
import '../support/perf_app_harness.dart';
import '../support/provider_test_scope.dart';
import '../support/settings_test_support.dart';

Future<void> _sendBackGesture(
  WidgetTester tester,
  String method, [
  Map<String, dynamic>? arguments,
]) async {
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    'flutter/backgesture',
    const StandardMethodCodec().encodeMethodCall(MethodCall(method, arguments)),
    (_) {},
  );
  await tester.pump();
}

Future<void> _gestureStart(WidgetTester tester) =>
    _sendBackGesture(tester, 'startBackGesture', const <String, dynamic>{
      'touchOffset': <double>[5.0, 300.0],
      'progress': 0.0,
      'swipeEdge': 0,
    });

Future<void> _gestureUpdate(WidgetTester tester, double progress) =>
    _sendBackGesture(tester, 'updateBackGestureProgress', <String, dynamic>{
      'x': 300.0 * progress,
      'y': 300.0,
      'progress': progress,
      'swipeEdge': 0,
    });

Future<void> _gestureCommit(WidgetTester tester) =>
    _sendBackGesture(tester, 'commitBackGesture');

Future<void> _gestureCancel(WidgetTester tester) =>
    _sendBackGesture(tester, 'cancelBackGesture');

Future<void> _pumpFrames(WidgetTester tester, {int frames = 60}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

Finder _playerDestination() => find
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final l10n = lookupAppLocalizations(const Locale('zh'));

  testWidgets('收藏多选预测返回：跟手退场、取消保留、提交只退出一次', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final backend = await pumpPerfApp(
      tester,
      desktopShell: false,
      favoritesCount: 5,
      size: const Size(500, 900),
    );
    final selectedRow = find.byKey(const ValueKey<String>('perf:song-1'));
    Element rowElement() => tester.element(
      find.descendant(
        of: selectedRow,
        matching: find.byType(CollectionTrackRow),
      ),
    );
    Element actionsElement() => tester.element(
      find.descendant(
        of: selectedRow,
        matching: find.byType(RowActionsBuilder),
      ),
    );
    Element surfaceElement() => tester.element(
      find
          .descendant(of: selectedRow, matching: find.byType(CardListSurface))
          .first,
    );
    final rowBefore = rowElement();
    final actionsBefore = actionsElement();
    final surfaceBefore = surfaceElement();

    await tester.longPress(find.text('Performance Track 1'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const Key('favoritesSelectionBar')), findsOneWidget);
    expect(rowElement(), same(rowBefore), reason: '进入多选不能重挂行元素');
    expect(actionsElement(), same(actionsBefore), reason: '行动作包装层原地复用');
    expect(surfaceElement(), same(surfaceBefore), reason: '行表面元素原地复用');
    final callsBefore = List<String>.of(backend.calls);
    AnimatedOpacity checkFade() => tester.widget<AnimatedOpacity>(
      find
          .ancestor(
            of: find.descendant(
              of: selectedRow,
              matching: find.byIcon(Icons.check_rounded),
            ),
            matching: find.byType(AnimatedOpacity),
          )
          .first,
    );
    expect(checkFade().opacity, 1);
    expect(
      tester
          .widget<CardListSurface>(
            find
                .ancestor(
                  of: find.text('Performance Track 1'),
                  matching: find.byType(CardListSurface),
                )
                .first,
          )
          .selectedOpacity,
      1,
    );

    await _gestureStart(tester);
    await _gestureUpdate(tester, 0.4);
    expect(find.byKey(const Key('favoritesSelectionBar')), findsOneWidget);
    expect(
      find.byKey(const Key('favoritesTitleSwitcher')),
      findsOneWidget,
      reason: '多选栏跟手退场时正常标题行应随进度露出',
    );
    expect(checkFade().opacity, closeTo(0.6, 0.01), reason: '正文勾选界面随进度退场');
    expect(
      tester
          .widget<CardListSurface>(
            find
                .ancestor(
                  of: find.text('Performance Track 1'),
                  matching: find.byType(CardListSurface),
                )
                .first,
          )
          .selectedOpacity,
      closeTo(0.6, 0.01),
      reason: '选中行底色随进度退场，不改真实选择集',
    );
    expect(find.text(l10n.selectionCountSelected(1)), findsOneWidget);

    // 预览期间点击行、长按行、点多选栏关闭都不改选择集也不点播。
    await tester.tap(find.text('Performance Track 2'), warnIfMissed: false);
    await tester.pump();
    await tester.longPress(
      find.text('Performance Track 2'),
      warnIfMissed: false,
    );
    await tester.pump();
    await tester.tap(
      find.byKey(const Key('collectionSelectionClose')),
      warnIfMissed: false,
    );
    await tester.pump();
    expect(find.byKey(const Key('favoritesSelectionBar')), findsOneWidget);
    expect(find.text(l10n.selectionCountSelected(1)), findsOneWidget);
    expect(backend.calls, callsBefore, reason: '预览期间不产生播放副作用');

    await _gestureCancel(tester);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('favoritesSelectionBar')), findsOneWidget);
    expect(find.byKey(const Key('favoritesTitleSwitcher')), findsNothing);
    expect(find.text(l10n.selectionCountSelected(1)), findsOneWidget);
    expect(checkFade().opacity, 1, reason: '取消后选择态完整恢复');
    expect(backend.calls, callsBefore);

    await _gestureStart(tester);
    await _gestureUpdate(tester, 0.6);
    await _gestureCommit(tester);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('favoritesSelectionBar')), findsNothing);
    expect(find.byKey(const Key('favoritesTitleSwitcher')), findsOneWidget);
    expect(find.byType(FavoritesPage), findsOneWidget);
    expect(rowElement(), same(rowBefore), reason: '退出多选后行元素仍原地复用');
    expect(actionsElement(), same(actionsBefore));
    expect(surfaceElement(), same(surfaceBefore));
  });

  testWidgets('收藏预览期间不消费行就绪定位，回弹归零后触发', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await pumpPerfApp(
      tester,
      desktopShell: false,
      favoritesCount: 5,
      size: const Size(500, 900),
    );
    await tester.longPress(find.text('Performance Track 1'));
    await tester.pump(const Duration(milliseconds: 300));
    await _gestureStart(tester);
    await _gestureUpdate(tester, 0.4);

    // 预览期间长按底栏收藏：定位请求挂起并触发页面重建，但预览中不消费。
    await tester.longPress(
      find.byKey(const Key('shellNavLongPress-favorites')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(
      find.text(l10n.favoritesLocateMissing),
      findsNothing,
      reason: '预览期间不触发 onRowsReady 的定位消费',
    );

    await _gestureCancel(tester);
    await _pumpFrames(tester, frames: 40);
    await tester.pump();
    expect(
      find.text(l10n.favoritesLocateMissing),
      findsOneWidget,
      reason: '回弹归零后立即消费挂起的行就绪定位',
    );
  });

  testWidgets('收藏多选预测返回进度只重排包装层，不重建列表与表头子树', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await pumpPerfApp(
      tester,
      desktopShell: false,
      favoritesCount: 5,
      size: const Size(500, 900),
    );
    await tester.longPress(find.text('Performance Track 1'));
    await tester.pump(const Duration(milliseconds: 300));

    final listBefore = tester
        .widgetList<Widget>(
          find.byWidgetPredicate((widget) => widget is CollectionTrackList),
        )
        .single;
    final headerBefore = tester.widget<FavoritesHeaderCrossFade>(
      find.byType(FavoritesHeaderCrossFade),
    );

    await _gestureStart(tester);
    await _gestureUpdate(tester, 0.15);
    final headerPreview = tester.widget<FavoritesHeaderCrossFade>(
      find.byType(FavoritesHeaderCrossFade),
    );
    expect(headerPreview.selection, same(headerBefore.selection));
    final unselectedRowFinder = find.byKey(
      const ValueKey<String>('perf:song-0'),
    );
    CollectionTrackRow unselectedRow() => tester.widget<CollectionTrackRow>(
      find.descendant(
        of: unselectedRowFinder,
        matching: find.byType(CollectionTrackRow),
      ),
    );
    final unselectedRowBefore = unselectedRow();
    for (final progress in const <double>[0.3, 0.5, 0.7]) {
      await _gestureUpdate(tester, progress);
      expect(
        tester
            .widgetList<Widget>(
              find.byWidgetPredicate((widget) => widget is CollectionTrackList),
            )
            .single,
        same(listBefore),
        reason: '进度 $progress 时收藏列表不能逐帧重建',
      );
      expect(
        unselectedRow(),
        same(unselectedRowBefore),
        reason: '进度 $progress 时未选中行实例不能重建',
      );
      final headerNow = tester.widget<FavoritesHeaderCrossFade>(
        find.byType(FavoritesHeaderCrossFade),
      );
      expect(
        headerNow.idle,
        same(headerPreview.idle),
        reason: '进度 $progress 时表头子树不能逐帧重建',
      );
      expect(headerNow.selection, same(headerBefore.selection));
      expect(find.text('Performance Track 1'), findsOneWidget);
    }
    await _gestureCancel(tester);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('favoritesSelectionBar')), findsOneWidget);
  });

  testWidgets('资料库搜索预测返回：跟手露出浏览态，取消保留查询，提交清空', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    SharedPreferences.setMockInitialValues({});
    final backend = FakeSourcesBackend(
      channels: const [
        SourceDescriptor(
          key: 'kw',
          displayName: '酷我音乐',
          kind: SourceKind.builtin,
          capabilities: SourceCapabilities(search: true),
        ),
      ],
    );
    final sources = SourcesProvider(backend);
    final selection = ChannelSelection(
      validKeys: () => const ['kw'],
      defaultKey: () => 'kw',
    );
    final repo = FakeLibraryRepository();
    final facade = FakePlaybackFacade();
    final playback = buildTestPlaybackProvider(
      facade: facade,
      libraryRepository: repo,
    );
    final library = LibraryProvider(
      repository: repo,
      playbackProvider: playback,
    );
    final searchSource = FakeMusicSource(
      'kw',
      items: [
        Track(
          id: const TrackId('kw', 'result-1'),
          title: '晴天结果',
          artists: const [Artist(name: '晴天天王')],
          album: '专辑',
          duration: const Duration(minutes: 3),
          origin: TrackOrigin.builtin,
        ),
      ],
    );
    final registry = FakeSourceRegistry({'kw': searchSource});
    final search = SearchProvider(
      playback,
      selection: selection,
      catalogService: CatalogService(registry: registry),
      sourceRegistry: registry,
    );
    addTearDown(() {
      search.dispose();
      library.dispose();
      playback.dispose();
      selection.dispose();
      sources.dispose();
      backend.dispose();
    });
    tester.view.physicalSize = const Size(900, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    // 资料库搜索不依赖发现页热搜；显式给空发现源，避免 widget 测试触发真实
    // 网络请求与重试退避定时器，污染测试结束后的计时器校验。
    final scope =
        ProviderTestScope(
            overrides: [discoverSourcesProvider.overrideWithValue(const {})],
          )
          ..put<SourcesProvider>(sources)
          ..put<ChannelSelection>(selection)
          ..put<PlaybackProvider>(playback)
          ..put<LibraryProvider>(library)
          ..put<SearchProvider>(search);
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
          home: AdaptiveLayoutScope(
            layout: AdaptiveLayout.fromSize(900, 1000),
            child: const Scaffold(body: Library()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byType(EditableText));
    await tester.pump();
    await tester.enterText(find.byType(EditableText), '晴天');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(search.isSearchActive, isTrue);
    expect(find.text('晴天结果'), findsOneWidget);
    final callsBefore = List<String>.of(facade.calls);
    final queryBefore = search.state.searchQuery;

    await _gestureStart(tester);
    await _gestureUpdate(tester, 0.4);
    expect(search.isSearchActive, isTrue, reason: '提交前不清空搜索');
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).controller.text,
      '晴天',
    );
    expect(find.text(l10n.searchIdleHint), findsOneWidget);
    expect(find.text('晴天结果'), findsOneWidget, reason: '原结果层在预览期间保留');

    // 预览期间点击结果 / 编辑搜索框都不产生播放或查询副作用。
    await tester.tap(find.text('晴天结果'), warnIfMissed: false);
    await tester.pump();
    await tester.tap(find.byType(EditableText), warnIfMissed: false);
    await tester.pump();
    await tester.enterText(find.byType(EditableText), '改了');
    await tester.pump();
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).controller.text,
      '晴天',
    );
    expect(search.state.searchQuery, queryBefore);
    expect(facade.calls, callsBefore, reason: '预览期间不点播');

    await _gestureCancel(tester);
    await tester.pumpAndSettle();
    expect(search.isSearchActive, isTrue);
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).controller.text,
      '晴天',
    );
    expect(find.text(l10n.searchIdleHint), findsNothing);
    expect(find.text('晴天结果'), findsOneWidget);

    await _gestureStart(tester);
    await _gestureUpdate(tester, 0.7);
    await _gestureCommit(tester);
    await tester.pumpAndSettle();
    expect(search.isSearchActive, isFalse);
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).controller.text,
      isEmpty,
    );
  });

  testWidgets('引导步骤预测返回：跟手回上一步，取消留当前步，提交只退一步', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    SharedPreferences.setMockInitialValues({});
    final backend = FakeSourcesBackend(initialized: false);
    final sources = SourcesProvider(backend);
    addTearDown(() {
      sources.dispose();
      backend.dispose();
    });
    final scope = ProviderTestScope()..put<SourcesProvider>(sources);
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
          home: OnboardingFlow(onFinished: () async {}),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('onboardingNext')));
    await tester.pump();
    expect(find.text('选择音源渠道'), findsOneWidget);

    await _gestureStart(tester);
    await _gestureUpdate(tester, 0.5);
    expect(find.text('音乐留在本机'), findsOneWidget);
    expect(find.text('选择音源渠道'), findsOneWidget);

    await _gestureCancel(tester);
    await _pumpFrames(tester, frames: 40);
    expect(find.text('选择音源渠道'), findsOneWidget);
    expect(find.text('音乐留在本机'), findsNothing);

    await _gestureStart(tester);
    await _gestureUpdate(tester, 0.8);
    await _gestureCommit(tester);
    await tester.pumpAndSettle();
    expect(find.text('音乐留在本机'), findsOneWidget);
    expect(find.text('选择音源渠道'), findsNothing);
  });

  testWidgets('播放页歌词整页预测返回：跟手恢复播放器，取消保留，提交恢复', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await pumpPerfApp(
      tester,
      desktopShell: false,
      favoritesCount: 3,
      size: const Size(500, 900),
    );
    await tester.tap(_playerDestination());
    await _pumpFrames(tester, frames: 90);
    expect(tester.getSize(find.byType(Player)).height, greaterThan(100));
    // 再点播放目的地收起成歌词整页（播放器高度 0）。
    await tester.tap(_playerDestination());
    await _pumpFrames(tester, frames: 150);
    expect(tester.getSize(find.byType(Player)).height, closeTo(0, 0.5));

    await _gestureStart(tester);
    await _gestureUpdate(tester, 0.5);
    final previewHeight = tester.getSize(find.byType(Player)).height;
    expect(previewHeight, greaterThan(40));
    expect(previewHeight, lessThan(300));

    await _gestureCancel(tester);
    await tester.pump(const Duration(milliseconds: 16));
    final reboundHeight = tester.getSize(find.byType(Player)).height;
    expect(reboundHeight, lessThan(previewHeight));
    await _pumpFrames(tester, frames: 40);
    expect(tester.getSize(find.byType(Player)).height, closeTo(0, 0.5));
    expect(
      tester.widget<NowPlaying>(find.byType(NowPlaying)),
      isNotNull,
      reason: '回弹收敛后仍停在歌词整页',
    );

    await _gestureStart(tester);
    await _gestureUpdate(tester, 0.6);
    await _gestureCommit(tester);
    await _pumpFrames(tester, frames: 120);
    expect(tester.getSize(find.byType(Player)).height, greaterThan(100));
  });

  testWidgets('直接 showAppSheet：首屏关闭、嵌套弹层返回且只关最上层', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    late BuildContext host;
    await tester.pumpWidget(
      scopedBackOwnership(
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
            body: Builder(
              builder: (context) {
                host = context;
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      ),
    );
    unawaited(
      showAppSheet<void>(
        host,
        title: '第一层',
        child: Builder(
          builder: (sheetContext) => Center(
            child: M3EButton.filled(
              key: const Key('openNestedSheet'),
              onPressed: () {
                unawaited(
                  showAppSheet<void>(
                    sheetContext,
                    title: '第二层',
                    child: const Center(child: Text('第二层正文')),
                  ),
                );
              },
              child: const Text('开二层'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('第一层'), findsOneWidget);
    expect(find.byKey(const Key('appSheetCloseButton')), findsOneWidget);
    expect(find.byKey(const Key('appSheetBackButton')), findsNothing);

    await tester.tap(find.byKey(const Key('openNestedSheet')));
    await tester.pumpAndSettle();
    expect(find.text('第二层正文'), findsOneWidget);
    final secondHeader = find.ancestor(
      of: find.text('第二层'),
      matching: find.byType(AppSheetHeader),
    );
    expect(secondHeader, findsOneWidget);
    expect(
      find.descendant(
        of: secondHeader,
        matching: find.byIcon(Icons.arrow_back_rounded),
      ),
      findsOneWidget,
      reason: '从弹层内再打开的弹层左侧应是返回',
    );
    await tester.tap(
      find.descendant(
        of: secondHeader,
        matching: find.byIcon(Icons.arrow_back_rounded),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('第二层正文'), findsNothing);
    expect(find.text('第一层'), findsOneWidget);
    expect(
      find.descendant(
        of: find.ancestor(
          of: find.text('第一层'),
          matching: find.byType(AppSheetHeader),
        ),
        matching: find.byIcon(Icons.close_rounded),
      ),
      findsOneWidget,
    );

    // 根弹层预测返回：取消回弹、提交关闭且只关当前层。
    await tester.tap(find.byKey(const Key('openNestedSheet')));
    await tester.pumpAndSettle();
    await _gestureStart(tester);
    await _gestureUpdate(tester, 0.5);
    expect(find.text('第二层正文'), findsOneWidget);
    expect(find.text('第一层'), findsOneWidget);
    await _gestureCancel(tester);
    await tester.pumpAndSettle();
    expect(find.text('第二层正文'), findsOneWidget);
    expect(find.text('第一层'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('第二层正文'), findsNothing);
    expect(find.text('第一层'), findsOneWidget);
    await tester.tap(find.byKey(const Key('openNestedSheet')));
    await tester.pumpAndSettle();
    expect(find.text('第二层正文'), findsOneWidget);

    await _gestureStart(tester);
    await _gestureUpdate(tester, 0.6);
    await _gestureCommit(tester);
    await tester.pumpAndSettle();
    expect(find.text('第二层正文'), findsNothing);
    expect(find.text('第一层'), findsOneWidget);

    await _gestureStart(tester);
    await _gestureUpdate(tester, 0.5);
    await _gestureCommit(tester);
    await tester.pumpAndSettle();
    expect(find.text('第一层'), findsNothing);
  });

  testWidgets('直接 showAppSheet 根弹层：顶栏关闭 / 系统返回 / 预测提交各只关当前层', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    late BuildContext pageContext;
    await tester.pumpWidget(
      scopedBackOwnership(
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
            body: Builder(
              builder: (context) => M3EButton.filled(
                key: const Key('pushBasePage'),
                onPressed: () {
                  Navigator.of(context).push(
                    PageRouteBuilder<void>(
                      pageBuilder: (_, _, _) => Scaffold(
                        body: Builder(
                          builder: (page) {
                            pageContext = page;
                            return const Center(child: Text('底层页面'));
                          },
                        ),
                      ),
                    ),
                  );
                },
                child: const Text('进入底层页'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('pushBasePage')));
    await tester.pumpAndSettle();
    expect(find.text('底层页面'), findsOneWidget);

    Future<void> openRootSheet() async {
      unawaited(
        showAppSheet<void>(
          pageContext,
          title: '根弹层',
          child: const Center(child: Text('根弹层正文')),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('根弹层正文'), findsOneWidget);
      expect(find.byKey(const Key('appSheetCloseButton')), findsOneWidget);
    }

    // 1. 顶栏关闭。
    await openRootSheet();
    await tester.tap(find.byKey(const Key('appSheetCloseButton')));
    await tester.pumpAndSettle();
    expect(find.text('根弹层正文'), findsNothing);
    expect(find.text('底层页面'), findsOneWidget);

    // 2. 系统返回。
    await openRootSheet();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('根弹层正文'), findsNothing);
    expect(find.text('底层页面'), findsOneWidget);

    // 3. 预测返回提交。
    await openRootSheet();
    await _gestureStart(tester);
    await _gestureUpdate(tester, 0.5);
    expect(find.text('根弹层正文'), findsOneWidget);
    expect(find.text('底层页面'), findsOneWidget);
    await _gestureCommit(tester);
    await tester.pumpAndSettle();
    expect(find.text('根弹层正文'), findsNothing);
    expect(find.text('底层页面'), findsOneWidget);
  });

  testWidgets('设置弹层：固定首屏顶栏、子页返回、嵌套弹层只关最上层', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await pumpPerfApp(
      tester,
      desktopShell: false,
      favoritesCount: 3,
      size: const Size(390, 844),
    );
    await tester.tap(find.byIcon(Icons.settings_rounded));
    await _pumpFrames(tester, frames: 60);
    expect(find.byType(SettingsPage), findsOneWidget);
    final firstHeader = find.ancestor(
      of: find.text(l10n.settingsTitle),
      matching: find.byType(AppSheetHeader),
    );
    expect(firstHeader, findsOneWidget);
    expect(
      find.descendant(
        of: firstHeader,
        matching: find.byIcon(Icons.close_rounded),
      ),
      findsOneWidget,
    );

    final row = find.byKey(const Key('settingsFontCoverItem'));
    await tester.scrollUntilVisible(
      row,
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.byType(FontCoverSettingsPage), findsOneWidget);
    final subHeader = find.ancestor(
      of: find.text(l10n.settingsFontCoverTitle),
      matching: find.byType(AppSheetHeader),
    );
    expect(
      find.descendant(
        of: subHeader,
        matching: find.byIcon(Icons.arrow_back_rounded),
      ),
      findsOneWidget,
    );

    final coverRow = find.byKey(const Key('settingsDefaultCoverItem'));
    await tester.ensureVisible(coverRow);
    await tester.pumpAndSettle();
    await tester.tap(coverRow);
    await tester.pumpAndSettle();
    final nestedHeader = find.ancestor(
      of: find.text(l10n.coverDefaultTitle),
      matching: find.byType(AppSheetHeader),
    );
    expect(nestedHeader, findsOneWidget);
    expect(find.byType(CoverPickerSheet), findsOneWidget);
    expect(
      find.descendant(
        of: nestedHeader,
        matching: find.byIcon(Icons.arrow_back_rounded),
      ),
      findsOneWidget,
    );
    await tester.tap(
      find.descendant(
        of: nestedHeader,
        matching: find.byIcon(Icons.arrow_back_rounded),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(CoverPickerSheet), findsNothing);
    expect(find.byType(FontCoverSettingsPage), findsOneWidget);

    // 子页上再叠弹层：预测返回只关最上层弹层，不连带退子页。
    await tester.ensureVisible(coverRow);
    await tester.pumpAndSettle();
    await tester.tap(coverRow);
    await tester.pumpAndSettle();
    expect(find.byType(CoverPickerSheet), findsOneWidget);
    await _gestureStart(tester);
    await _gestureUpdate(tester, 0.5);
    expect(find.byType(CoverPickerSheet), findsOneWidget);
    expect(find.byType(FontCoverSettingsPage), findsOneWidget);
    await _gestureCancel(tester);
    await tester.pumpAndSettle();
    expect(find.byType(CoverPickerSheet), findsOneWidget);
    await _gestureStart(tester);
    await _gestureUpdate(tester, 0.6);
    await _gestureCommit(tester);
    await tester.pumpAndSettle();
    expect(find.byType(CoverPickerSheet), findsNothing);
    expect(find.byType(FontCoverSettingsPage), findsOneWidget);

    final back = find.descendant(
      of: find.ancestor(
        of: find.text(l10n.settingsFontCoverTitle),
        matching: find.byType(AppSheetHeader),
      ),
      matching: find.byIcon(Icons.arrow_back_rounded),
    );
    await tester.tap(back);
    await tester.pumpAndSettle();
    expect(find.byType(FontCoverSettingsPage), findsNothing);
    expect(find.byType(SettingsPage), findsOneWidget);
  });

  testWidgets('宽屏设置弹窗使用同一顶栏，关闭 / 预测返回只关当前弹窗', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await pumpPerfApp(
      tester,
      desktopShell: false,
      favoritesCount: 3,
      size: const Size(900, 900),
    );
    await tester.tap(find.byIcon(Icons.settings_rounded));
    await _pumpFrames(tester, frames: 60);
    expect(find.byType(SettingsPage), findsOneWidget);
    final header = find.ancestor(
      of: find.text(l10n.settingsTitle),
      matching: find.byType(AppSheetHeader),
    );
    expect(header, findsOneWidget);
    expect(
      find.descendant(of: header, matching: find.byIcon(Icons.close_rounded)),
      findsOneWidget,
    );
    await _gestureStart(tester);
    await _gestureUpdate(tester, 0.5);
    expect(find.byType(SettingsPage), findsOneWidget);
    await _gestureCommit(tester);
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsNothing);
  });

  testWidgets('弹层覆盖页面内状态：只关弹层，下层选择态不响应', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await pumpPerfApp(
      tester,
      desktopShell: false,
      favoritesCount: 5,
      size: const Size(500, 900),
    );
    await tester.longPress(find.text('Performance Track 1'));
    await tester.pump(const Duration(milliseconds: 300));
    final context = tester.element(find.byType(FavoritesPage));
    unawaited(
      showAppSheet<void>(
        context,
        title: '覆盖弹层',
        child: const Center(child: Text('覆盖正文')),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('覆盖正文'), findsOneWidget);
    await _gestureStart(tester);
    await _gestureUpdate(tester, 0.5);
    expect(find.text('覆盖正文'), findsOneWidget);
    await _gestureCommit(tester);
    await tester.pumpAndSettle();
    expect(find.text('覆盖正文'), findsNothing);
    expect(find.byKey(const Key('favoritesSelectionBar')), findsOneWidget);
    expect(find.text(l10n.selectionCountSelected(1)), findsOneWidget);
  });

  testWidgets('收藏搜索态预测返回：取消保留查询，提交退出搜索', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final backend = await pumpPerfApp(
      tester,
      desktopShell: false,
      favoritesCount: 5,
      size: const Size(500, 900),
    );
    await tester.tap(find.byKey(const Key('favoritesSearchButton')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText), '不存在的歌');
    await tester.pumpAndSettle();
    expect(find.byType(EditableText), findsOneWidget);
    expect(find.text(l10n.favoritesSearchEmpty), findsOneWidget);
    final callsBefore = List<String>.of(backend.calls);

    await _gestureStart(tester);
    await _gestureUpdate(tester, 0.4);
    expect(find.byType(EditableText), findsOneWidget);
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).controller.text,
      '不存在的歌',
    );
    expect(find.byKey(const Key('favoritesTitleSwitcher')), findsOneWidget);
    expect(
      find.text('Performance Track 0'),
      findsOneWidget,
      reason: '正常列表预览层随进度淡入，查询词本身未变',
    );
    expect(
      find.text(l10n.favoritesSearchEmpty),
      findsOneWidget,
      reason: '旧搜索结果层仍保留在预览层下面',
    );

    // 预览期间点预览行 / 点搜索框 / 编辑都不改查询也不点播。
    await tester.tap(find.text('Performance Track 0'), warnIfMissed: false);
    await tester.pump();
    await tester.tap(find.byType(EditableText), warnIfMissed: false);
    await tester.pump();
    await tester.enterText(find.byType(EditableText), '改词');
    await tester.pump();
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).controller.text,
      '不存在的歌',
    );
    expect(find.text('Performance Track 0'), findsOneWidget);
    expect(backend.calls, callsBefore, reason: '预览期间不点播');

    await _gestureCancel(tester);
    await tester.pumpAndSettle();
    expect(find.byType(EditableText), findsOneWidget);
    expect(find.byKey(const Key('favoritesTitleSwitcher')), findsNothing);
    expect(find.text(l10n.favoritesSearchEmpty), findsOneWidget);
    expect(find.text('Performance Track 0'), findsNothing);
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).controller.text,
      '不存在的歌',
    );
    expect(backend.calls, callsBefore);

    await _gestureStart(tester);
    await _gestureUpdate(tester, 0.7);
    await _gestureCommit(tester);
    await tester.pumpAndSettle();
    expect(find.byType(EditableText), findsNothing);
    expect(find.byKey(const Key('favoritesTitleSwitcher')), findsOneWidget);
    expect(find.text('Performance Track 0'), findsOneWidget);
  });

  testWidgets('收藏搜索预览：旧结果与未过滤列表双层交叉淡化，取消完整恢复', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final backend = await pumpPerfApp(
      tester,
      desktopShell: false,
      favoritesCount: 5,
      size: const Size(500, 900),
    );
    await tester.tap(find.byKey(const Key('favoritesSearchButton')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText), 'Track 1');
    await tester.pumpAndSettle();
    expect(find.text('Performance Track 1'), findsOneWidget);
    expect(find.text('Performance Track 0'), findsNothing);
    final callsBefore = List<String>.of(backend.calls);

    await _gestureStart(tester);
    await _gestureUpdate(tester, 0.4);
    expect(find.text('Performance Track 0'), findsOneWidget, reason: '预览层正常列表');
    expect(
      find.text('Performance Track 1'),
      findsNWidgets(2),
      reason: '旧搜索结果层保留，与未过滤预览层同时存在',
    );
    final opacities = tester
        .widgetList<Opacity>(
          find.ancestor(
            of: find.text('Performance Track 0'),
            matching: find.byType(Opacity),
          ),
        )
        .map((widget) => widget.opacity);
    expect(
      opacities.any((opacity) => (opacity - 0.4).abs() < 0.01),
      isTrue,
      reason: '预览层按进度淡入而不是从 0 透明瞬间替换',
    );
    expect(tester.takeException(), isNull, reason: '两层不共用同一 ScrollController');

    final listsBefore = tester
        .widgetList<Widget>(
          find.byWidgetPredicate((widget) => widget is CollectionTrackList),
        )
        .toList();
    final blendBefore = tester.widget<FavoritesHeaderBlend>(
      find.byType(FavoritesHeaderBlend),
    );
    expect(listsBefore, hasLength(2));
    await _gestureUpdate(tester, 0.6);
    final listsAfter = tester
        .widgetList<Widget>(
          find.byWidgetPredicate((widget) => widget is CollectionTrackList),
        )
        .toList();
    expect(listsAfter, hasLength(2));
    for (var i = 0; i < 2; i++) {
      expect(
        listsAfter[i],
        same(listsBefore[i]),
        reason: '双层交叉淡化第 $i 层列表在进度推进时不能重建',
      );
    }
    final blendAfter = tester.widget<FavoritesHeaderBlend>(
      find.byType(FavoritesHeaderBlend),
    );
    expect(blendAfter.current, same(blendBefore.current));
    expect(blendAfter.target, same(blendBefore.target));

    await tester.tap(find.text('Performance Track 0'), warnIfMissed: false);
    await tester.pump();
    await tester.tap(
      find.text('Performance Track 1').first,
      warnIfMissed: false,
    );
    await tester.pump();
    expect(backend.calls, callsBefore, reason: '预览期间点击不点播');

    await _gestureCancel(tester);
    await tester.pumpAndSettle();
    expect(find.text('Performance Track 0'), findsNothing);
    expect(find.text('Performance Track 1'), findsOneWidget);
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).controller.text,
      'Track 1',
    );
    expect(backend.calls, callsBefore);
  });

  testWidgets('收藏多选与搜索并存：预览只退多选，不切未过滤搜索列表', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final backend = await pumpPerfApp(
      tester,
      desktopShell: false,
      favoritesCount: 5,
      size: const Size(500, 900),
    );
    await tester.tap(find.byKey(const Key('favoritesSearchButton')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText), 'Track 1');
    await tester.pumpAndSettle();
    expect(find.text('Performance Track 1'), findsOneWidget);
    expect(find.text('Performance Track 0'), findsNothing);

    await tester.longPress(find.text('Performance Track 1'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const Key('favoritesSelectionBar')), findsOneWidget);
    expect(find.text(l10n.selectionCountSelected(1)), findsOneWidget);
    final callsBefore = List<String>.of(backend.calls);

    await _gestureStart(tester);
    await _gestureUpdate(tester, 0.4);
    expect(
      find.text('Performance Track 0'),
      findsNothing,
      reason: '多选优先于搜索，不显示未过滤搜索列表',
    );
    expect(find.text('Performance Track 1'), findsOneWidget);
    await tester.tap(
      find.byKey(const Key('collectionSelectionClose')),
      warnIfMissed: false,
    );
    await tester.pump();
    expect(find.text(l10n.selectionCountSelected(1)), findsOneWidget);
    expect(backend.calls, callsBefore);

    await _gestureCancel(tester);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('favoritesSelectionBar')), findsOneWidget);
    expect(find.text(l10n.selectionCountSelected(1)), findsOneWidget);

    await _gestureStart(tester);
    await _gestureUpdate(tester, 0.6);
    await _gestureCommit(tester);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('favoritesSelectionBar')), findsNothing);
    expect(find.byType(EditableText), findsOneWidget);
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).controller.text,
      'Track 1',
    );
    expect(find.text('Performance Track 0'), findsNothing);
    expect(find.text('Performance Track 1'), findsOneWidget);
  });

  testWidgets('确认对话框预测返回：跟手预览、取消保留、提交只关一次', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    late BuildContext host;
    await tester.pumpWidget(
      scopedBackOwnership(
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
            body: Builder(
              builder: (context) {
                host = context;
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      ),
    );
    bool? result;
    unawaited(
      showAppConfirmDialog(
        host,
        title: '确认标题',
        message: '确认内容',
        confirmLabel: '确定',
      ).then((value) => result = value),
    );
    await tester.pumpAndSettle();
    expect(find.text('确认标题'), findsOneWidget);

    await _gestureStart(tester);
    await _gestureUpdate(tester, 0.5);
    final scales = tester
        .widgetList<Transform>(
          find.ancestor(
            of: find.text('确认标题'),
            matching: find.byType(Transform),
          ),
        )
        .map((widget) => widget.transform.storage[0]);
    expect(scales.any((scale) => scale < 0.99), isTrue);
    await _gestureCancel(tester);
    await tester.pumpAndSettle();
    expect(find.text('确认标题'), findsOneWidget);
    final restoredScales = tester
        .widgetList<Transform>(
          find.ancestor(
            of: find.text('确认标题'),
            matching: find.byType(Transform),
          ),
        )
        .map((widget) => widget.transform.storage[0]);
    expect(restoredScales.every((scale) => scale > 0.99), isTrue);

    await _gestureStart(tester);
    await _gestureUpdate(tester, 0.7);
    await _gestureCommit(tester);
    await tester.pumpAndSettle();
    expect(find.text('确认标题'), findsNothing);
    expect(result, isFalse);
  });

  testWidgets('AI 推歌弹层：360dp + 放大字体顶栏布局、滚动固定、子页返回与嵌套弹层', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    SharedPreferences.setMockInitialValues({});
    final registry = testSettingsRegistry();
    await AiSettingsStore(settings: registry).saveConfig(
      const LlmConfig(
        baseUrl: 'https://api.example.com/v1',
        apiKey: 'sk-test',
        model: 'm',
      ),
    );
    final playback = buildTestPlaybackProvider(
      settings: registry,
      facade: FakePlaybackFacade(),
    );
    await playback.preferencesReady;
    final repo = FakeLibraryRepository();
    final library = LibraryProvider(
      repository: repo,
      playbackProvider: playback,
    );
    final track = Track(
      id: const TrackId('wy', '1'),
      title: 'Song 1',
      artists: const [Artist(name: 'Artist')],
      duration: const Duration(seconds: 100),
      origin: TrackOrigin.builtin,
    );
    final generator = FakeAiDjGenerator(
      batchFactory: () => AiDjBatch(
        items: [
          ResolvedRecommendation(
            source: const AiRecommendation(title: 'Song 1', artist: 'Artist'),
            track: track,
            sourceName: '网易音乐',
          ),
        ],
        generatedAt: DateTime.now(),
      ),
    );
    final ai = AiDjProvider(
      playbackProvider: playback,
      libraryProvider: library,
      recommendationService: generator,
      settingsStore: AiSettingsStore(settings: registry),
      recommendationStore: testAiRecommendationStore(),
    );
    await ai.init();
    await ai.grantConsent();
    await ai.setEnabled(true);
    addTearDown(() {
      ai.dispose();
      library.dispose();
      playback.dispose();
      repo.dispose();
    });
    tester.view.physicalSize = const Size(360, 1200);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final scope = ProviderTestScope()
      ..put<AiDjProvider>(ai)
      ..put<PlaybackProvider>(playback)
      ..put<LibraryProvider>(library);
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
            body: Builder(
              builder: (context) {
                return M3EButton.filled(
                  key: const Key('openAiSheet'),
                  onPressed: () {
                    unawaited(
                      showPageModalWithNavigator<void>(
                        context: context,
                        initialPageBuilder: (_, _) => const AiDjPage(),
                      ),
                    );
                  },
                  child: const Text('open'),
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('openAiSheet')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(AiDjPage), findsOneWidget);
    final header = find.ancestor(
      of: find.text(l10n.aiDjTitle),
      matching: find.byType(AppSheetHeader),
    );
    expect(header, findsOneWidget);
    expect(
      find.descendant(of: header, matching: find.byIcon(Icons.close_rounded)),
      findsOneWidget,
    );
    expect(find.byKey(const Key('aiDjHistoryButton')), findsOneWidget);
    expect(
      tester.getRect(find.byKey(const Key('aiDjHistoryButton'))).right,
      lessThanOrEqualTo(360),
    );
    final headerTop = tester.getRect(header).top;
    final scrollable = find.descendant(
      of: find.byType(AiDjPage),
      matching: find.byType(Scrollable),
    );
    await tester.drag(scrollable.first, const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(tester.getRect(header).top, closeTo(headerTop, 0.5));
    expect(find.text(l10n.aiDjTitle), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.drag(scrollable.first, const Offset(0, 400));
    await tester.pumpAndSettle();
    final prefsRow = find.byKey(const Key('aiDjPreferencesRow'));
    await tester.scrollUntilVisible(
      prefsRow,
      150,
      scrollable: scrollable.first,
    );
    await tester.pumpAndSettle();
    await tester.tap(prefsRow);
    await tester.pumpAndSettle();
    expect(find.byType(AiDjPreferencesPage), findsOneWidget);
    final prefsHeader = find.ancestor(
      of: find.text(l10n.aiDjPreferencesTitle),
      matching: find.byType(AppSheetHeader),
    );
    expect(
      find.descendant(
        of: prefsHeader,
        matching: find.byIcon(Icons.arrow_back_rounded),
      ),
      findsOneWidget,
    );
    expect(find.byKey(const Key('aiDjHistoryButton')), findsNothing);
    final back = find.descendant(
      of: prefsHeader,
      matching: find.byIcon(Icons.arrow_back_rounded),
    );
    await tester.tap(back);
    await tester.pumpAndSettle();
    expect(find.byType(AiDjPage), findsOneWidget);
    expect(find.byKey(const Key('aiDjHistoryButton')), findsOneWidget);

    await tester.tap(find.byKey(const Key('aiDjHistoryButton')));
    await tester.pumpAndSettle();
    expect(find.byType(AiDjHistoryPage), findsOneWidget);
    final historyHeader = find.ancestor(
      of: find.text(l10n.aiDjHistoryTitle),
      matching: find.byType(AppSheetHeader),
    );
    expect(
      find.descendant(
        of: historyHeader,
        matching: find.byIcon(Icons.arrow_back_rounded),
      ),
      findsOneWidget,
    );
    await tester.tap(
      find.descendant(
        of: historyHeader,
        matching: find.byIcon(Icons.arrow_back_rounded),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(AiDjPage), findsOneWidget);

    // 从 AI 偏好页再开嵌套弹层（发送范围）：左侧返回，只关最上层。
    await tester.scrollUntilVisible(
      prefsRow,
      150,
      scrollable: find
          .descendant(
            of: find.byType(AiDjPage),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
    await tester.tap(prefsRow);
    await tester.pumpAndSettle();
    final scopeEntry = find.byKey(const Key('aiDjPrefScopeEntry'));
    await tester.scrollUntilVisible(
      scopeEntry,
      150,
      scrollable: find
          .descendant(
            of: find.byType(AiDjPreferencesPage),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
    await tester.tap(scopeEntry);
    await tester.pumpAndSettle();
    final scopeHeader = find.ancestor(
      of: find.text(l10n.aiDjPrefsDataScope),
      matching: find.byType(AppSheetHeader),
    );
    expect(scopeHeader, findsOneWidget);
    expect(
      find.descendant(
        of: scopeHeader,
        matching: find.byIcon(Icons.arrow_back_rounded),
      ),
      findsOneWidget,
    );
    await tester.tap(
      find.descendant(
        of: scopeHeader,
        matching: find.byIcon(Icons.arrow_back_rounded),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(l10n.aiDjPrefsDataScope), findsOneWidget);
    expect(find.byType(AiDjPreferencesPage), findsOneWidget);
  });

  testWidgets('收藏排序态预测返回：拖拽柄退场、取消恢复、提交退出排序', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final backend = await pumpPerfApp(
      tester,
      desktopShell: false,
      favoritesCount: 3,
      size: const Size(500, 900),
      disableAnimations: true,
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(FavoritesPage)),
    );
    final controller = container.read(libraryControllerProvider);
    final playlistId = await controller.createPlaylist('Sort List');
    await controller.addTracksToPlaylist(playlistId, [
      for (var i = 0; i < 4; i++)
        PlaylistTrack(
          playlistId: playlistId,
          sourceKey: 'perf',
          songId: 'sort-$i',
          title: 'Sort Track $i',
          artist: 'Sort Artist',
          durationMs: 180000,
          addedAt: DateTime.now().millisecondsSinceEpoch + i,
          sortOrder: i,
        ),
    ]);
    await controller.refreshPlaylists(force: true);
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('favoritesTitleSwitcher')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sort List'));
    await tester.pumpAndSettle();
    expect(find.text('Sort Track 0'), findsOneWidget);

    await tester.tap(find.byKey(const Key('favoritesHeaderOverflow')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.playlistReorder));
    await tester.pumpAndSettle();
    expect(find.text(l10n.playlistReorderHint), findsOneWidget);
    expect(find.byIcon(Icons.done_rounded), findsOneWidget);

    Opacity dragHandleFade() => tester.widget<Opacity>(
      find
          .byWidgetPredicate(
            (widget) =>
                widget is Opacity &&
                widget.child is Icon &&
                (widget.child! as Icon).icon == Icons.drag_handle_rounded,
          )
          .first,
    );
    expect(dragHandleFade().opacity, 1);
    final callsBefore = List<String>.of(backend.calls);

    await _gestureStart(tester);
    await _gestureUpdate(tester, 0.5);
    expect(
      dragHandleFade().opacity,
      closeTo(0.5, 0.01),
      reason: '排序行尾拖拽柄随返回进度退场',
    );
    expect(find.text(l10n.playlistReorderHint), findsOneWidget);
    final dragHandleIconBefore = tester.widget<Icon>(
      find
          .byWidgetPredicate(
            (widget) =>
                widget is Icon && widget.icon == Icons.drag_handle_rounded,
          )
          .first,
    );
    CollectionTrackRow sortRow() => tester.widget<CollectionTrackRow>(
      find
          .ancestor(
            of: find.text('Sort Track 0'),
            matching: find.byType(CollectionTrackRow),
          )
          .first,
    );
    final sortRowBefore = sortRow();
    await _gestureUpdate(tester, 0.75);
    expect(dragHandleFade().opacity, closeTo(0.25, 0.01));
    expect(
      tester.widget<Icon>(
        find
            .byWidgetPredicate(
              (widget) =>
                  widget is Icon && widget.icon == Icons.drag_handle_rounded,
            )
            .first,
      ),
      same(dragHandleIconBefore),
      reason: '排序拖拽柄图标实例跨进度稳定',
    );
    expect(sortRow(), same(sortRowBefore), reason: '排序未选中行跨进度稳定');

    // 预览期间点「完成」/ 点行都不退出排序也不点播。
    await tester.tap(find.byIcon(Icons.done_rounded), warnIfMissed: false);
    await tester.pump();
    await tester.tap(find.text('Sort Track 0'), warnIfMissed: false);
    await tester.pump();
    expect(find.text(l10n.playlistReorderHint), findsOneWidget);
    expect(backend.calls, callsBefore);

    await _gestureCancel(tester);
    await tester.pumpAndSettle();
    expect(find.text(l10n.playlistReorderHint), findsOneWidget);
    expect(find.byIcon(Icons.done_rounded), findsOneWidget);
    expect(dragHandleFade().opacity, 1, reason: '取消后排序态完整恢复');
    expect(backend.calls, callsBefore);

    await _gestureStart(tester);
    await _gestureUpdate(tester, 0.6);
    await _gestureCommit(tester);
    await tester.pumpAndSettle();
    expect(find.text(l10n.playlistReorderHint), findsNothing);
    expect(find.byIcon(Icons.done_rounded), findsNothing);
    expect(find.byIcon(Icons.drag_handle_rounded), findsNothing);
    expect(find.text('Sort Track 0'), findsOneWidget);
    expect(find.text('Sort Track 3'), findsOneWidget);
  });

  testWidgets('预测返回取消：回弹逐步收敛到 0，新 start / dispose 清理回弹', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final progress = ValueNotifier<double>(0);
    addTearDown(progress.dispose);
    final seen = <double>[];
    var cancels = 0;
    await tester.pumpWidget(
      scopedBackOwnership(
        M3EMaterialApp(
          data: M3EThemeData.fromMaterial(ThemeData.light()),
          theme: ThemeData.light(),
          locale: const Locale('zh'),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          supportedLocales: const [Locale('zh')],
          home: PredictiveBackRegion(
            canHandle: () => true,
            progress: progress,
            onProgress: seen.add,
            onCommit: () {},
            onCancel: () => cancels++,
            child: const Scaffold(body: Text('预览正文')),
          ),
        ),
      ),
    );

    await _gestureStart(tester);
    await _gestureUpdate(tester, 0.8);
    expect(progress.value, 0.8);

    await _gestureCancel(tester);
    expect(progress.value, greaterThan(0), reason: '取消先开始回弹而不是瞬跳归零');
    expect(cancels, 0);
    await tester.pump(const Duration(milliseconds: 16));
    final mid = progress.value;
    expect(mid, lessThan(0.8));
    expect(mid, greaterThan(0));
    expect(seen.last, closeTo(mid, 0.001));
    await tester.pumpAndSettle();
    expect(progress.value, 0);
    expect(cancels, 1);
    expect(seen.last, 0);

    // 回弹途中开始新手势：旧回弹停止，进度保持在新手势的跟手值。
    await _gestureStart(tester);
    await _gestureUpdate(tester, 0.6);
    await _gestureCancel(tester);
    await tester.pump(const Duration(milliseconds: 16));
    await _gestureStart(tester);
    await _gestureUpdate(tester, 0.25);
    await tester.pump(const Duration(milliseconds: 500));
    expect(progress.value, closeTo(0.25, 0.001));
    expect(cancels, 1, reason: '被打断的取消不执行收尾回调');

    // 回弹途中销毁组件：ticker 停止且不触发已卸载回调。
    await _gestureCancel(tester);
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.takeException(), isNull);
    expect(cancels, 1);
  });

  testWidgets('预测返回双 claim：取消回弹中另一 claim 接管立即完成旧收尾', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final aProgress = ValueNotifier<double>(0);
    final bProgress = ValueNotifier<double>(0);
    addTearDown(aProgress.dispose);
    addTearDown(bProgress.dispose);
    var aCanHandle = true;
    var bCanHandle = false;
    var aCancels = 0;
    var bStarts = 0;
    await tester.pumpWidget(
      scopedBackOwnership(
        M3EMaterialApp(
          data: M3EThemeData.fromMaterial(ThemeData.light()),
          theme: ThemeData.light(),
          locale: const Locale('zh'),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          supportedLocales: const [Locale('zh')],
          home: Stack(
            children: [
              PredictiveBackRegion(
                canHandle: () => aCanHandle,
                progress: aProgress,
                onCommit: () {},
                onCancel: () => aCancels++,
                child: const SizedBox.expand(),
              ),
              PredictiveBackRegion(
                canHandle: () => bCanHandle,
                progress: bProgress,
                onCommit: () {},
                onStart: () => bStarts++,
                child: const SizedBox.expand(),
              ),
            ],
          ),
        ),
      ),
    );

    await _gestureStart(tester);
    await _gestureUpdate(tester, 0.7);
    await _gestureCancel(tester);
    await tester.pump(const Duration(milliseconds: 16));
    expect(aProgress.value, greaterThan(0));
    expect(aProgress.value, lessThan(0.7));
    expect(aCancels, 0);

    aCanHandle = false;
    bCanHandle = true;
    await _gestureStart(tester);
    expect(aProgress.value, 0, reason: '新拥有者接管时旧回弹立即归零');
    expect(aCancels, 1, reason: '旧回弹被接管时立即完成取消收尾');
    expect(bStarts, 1);
    await _gestureUpdate(tester, 0.4);
    await tester.pump(const Duration(milliseconds: 300));
    expect(bProgress.value, closeTo(0.4, 0.001));
    expect(aProgress.value, 0);
    expect(aCancels, 1, reason: '旧取消收尾只执行一次');
    await _gestureCommit(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('预测返回优先级切换立即生效且不漂移登记顺序', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final aProgress = ValueNotifier<double>(0);
    final bProgress = ValueNotifier<double>(0);
    final aPriority = ValueNotifier<int>(0);
    final bPriority = ValueNotifier<int>(0);
    addTearDown(aProgress.dispose);
    addTearDown(bProgress.dispose);
    addTearDown(aPriority.dispose);
    addTearDown(bPriority.dispose);
    await tester.pumpWidget(
      scopedBackOwnership(
        M3EMaterialApp(
          data: M3EThemeData.fromMaterial(ThemeData.light()),
          theme: ThemeData.light(),
          locale: const Locale('zh'),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          supportedLocales: const [Locale('zh')],
          home: ValueListenableBuilder<int>(
            valueListenable: aPriority,
            builder: (context, priorityA, _) => ValueListenableBuilder<int>(
              valueListenable: bPriority,
              builder: (context, priorityB, _) => Stack(
                children: [
                  PredictiveBackRegion(
                    canHandle: () => true,
                    priority: priorityA,
                    progress: aProgress,
                    onCommit: () {},
                    child: const SizedBox.expand(),
                  ),
                  PredictiveBackRegion(
                    canHandle: () => true,
                    priority: priorityB,
                    progress: bProgress,
                    onCommit: () {},
                    child: const SizedBox.expand(),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    await _gestureStart(tester);
    await _gestureUpdate(tester, 0.5);
    expect(bProgress.value, closeTo(0.5, 0.001), reason: '同优先级由后登记项胜出');
    expect(aProgress.value, 0);
    await _gestureCommit(tester);

    aPriority.value = 1;
    await tester.pump();
    await _gestureStart(tester);
    await _gestureUpdate(tester, 0.4);
    expect(
      aProgress.value,
      closeTo(0.4, 0.001),
      reason: 'priority 更新后立即由 A 胜出',
    );
    expect(bProgress.value, 0);
    await _gestureCommit(tester);

    bPriority.value = 2;
    await tester.pump();
    await _gestureStart(tester);
    await _gestureUpdate(tester, 0.3);
    expect(bProgress.value, closeTo(0.3, 0.001));
    expect(aProgress.value, 0);
    await _gestureCommit(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('弹层子页：顶栏返回 / 系统返回 / 预测提交只退子页', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    late BuildContext host;
    await tester.pumpWidget(
      scopedBackOwnership(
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
            body: Builder(
              builder: (context) {
                host = context;
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      ),
    );
    unawaited(
      showPageModalWithNavigator<void>(
        context: host,
        initialPageBuilder: (context, _) => SettingsSubPage(
          title: '首屏',
          children: [
            Builder(
              builder: (pageContext) => M3EButton.filled(
                key: const Key('openSubPage'),
                onPressed: () {
                  unawaited(
                    openSettingsSubPage<void>(
                      pageContext,
                      const SettingsSubPage(
                        title: '子页',
                        children: [Text('子页正文')],
                      ),
                    ),
                  );
                },
                child: const Text('进入子页'),
              ),
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    Future<void> openSubPage() async {
      await tester.tap(find.byKey(const Key('openSubPage')));
      await tester.pumpAndSettle();
      expect(find.text('子页正文'), findsOneWidget);
    }

    Future<void> expectBackToFirst() async {
      expect(find.text('子页正文'), findsNothing);
      expect(find.text('首屏'), findsOneWidget);
      expect(find.byKey(const Key('openSubPage')), findsOneWidget);
    }

    await openSubPage();
    await _gestureStart(tester);
    await _gestureUpdate(tester, 0.5);
    expect(find.text('子页正文'), findsOneWidget);
    await _gestureCommit(tester);
    await tester.pumpAndSettle();
    await expectBackToFirst();

    await openSubPage();
    final subHeader = find.ancestor(
      of: find.text('子页'),
      matching: find.byType(AppSheetHeader),
    );
    await tester.tap(
      find.descendant(
        of: subHeader,
        matching: find.byIcon(Icons.arrow_back_rounded),
      ),
    );
    await tester.pumpAndSettle();
    await expectBackToFirst();

    await openSubPage();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await expectBackToFirst();

    // 回到首屏后预测返回仍归 M3E 弹层宿主：预览收缩、提交关弹层。
    await _gestureStart(tester);
    await _gestureUpdate(tester, 0.5);
    expect(find.text('首屏'), findsOneWidget);
    await _gestureCommit(tester);
    await tester.pumpAndSettle();
    expect(find.text('首屏'), findsNothing);
  });
}

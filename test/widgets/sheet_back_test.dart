import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:molia/domain/models/ai_dj.dart';
import 'package:molia/domain/models/source.dart';
import 'package:molia/domain/models/track.dart';
import 'package:molia/l10n/app_localizations.dart';
import 'package:molia/pages/ai_dj_history_page.dart';
import 'package:molia/pages/ai_dj_page.dart';
import 'package:molia/pages/ai_dj_preferences_page.dart';
import 'package:molia/pages/favorites/favorites_page.dart';
import 'package:molia/pages/font_cover_settings_page.dart';
import 'package:molia/pages/library.dart';
import 'package:molia/pages/onboarding_flow.dart';
import 'package:molia/pages/settings_page.dart';
import 'package:molia/providers/ai_dj_provider.dart';
import 'package:molia/providers/channel_selection.dart';
import 'package:molia/providers/library_provider.dart';
import 'package:molia/providers/playback_provider.dart';
import 'package:molia/providers/search_provider.dart';
import 'package:molia/providers/sources_provider.dart';
import 'package:molia/services/ai/ai_settings_store.dart';
import 'package:molia/services/back_claims.dart';
import 'package:molia/widgets/adaptive_layout.dart';
import 'package:molia/widgets/app_dialogs.dart';
import 'package:molia/widgets/app_sheet.dart';
import 'package:molia/widgets/cover_picker_sheet.dart';
import 'package:molia/widgets/modal_page_navigator.dart';
import 'package:molia/widgets/player.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/ai_dj_test_support.dart';
import '../support/cover_test_support.dart';
import '../support/fake_ai_generator.dart';
import '../support/fake_library_repository.dart';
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
    addTearDown(BackClaims.reset);
    await pumpPerfApp(
      tester,
      desktopShell: false,
      favoritesCount: 5,
      size: const Size(500, 900),
    );
    await tester.longPress(find.text('Performance Track 1'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const Key('favoritesSelectionBar')), findsOneWidget);

    await _gestureStart(tester);
    await _gestureUpdate(tester, 0.4);
    expect(find.byKey(const Key('favoritesSelectionBar')), findsOneWidget);
    expect(
      find.byKey(const Key('favoritesTitleSwitcher')),
      findsOneWidget,
      reason: '多选栏跟手退场时正常标题行应随进度露出',
    );

    await _gestureCancel(tester);
    expect(find.byKey(const Key('favoritesSelectionBar')), findsOneWidget);
    expect(find.byKey(const Key('favoritesTitleSwitcher')), findsNothing);
    expect(find.text(l10n.selectionCountSelected(1)), findsOneWidget);

    await _gestureStart(tester);
    await _gestureUpdate(tester, 0.6);
    await _gestureCommit(tester);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('favoritesSelectionBar')), findsNothing);
    expect(find.byKey(const Key('favoritesTitleSwitcher')), findsOneWidget);
    expect(find.byType(FavoritesPage), findsOneWidget);
  });

  testWidgets('资料库搜索预测返回：跟手露出浏览态，取消保留查询，提交清空', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    addTearDown(BackClaims.reset);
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
    final playback = buildTestPlaybackProvider(
      facade: FakePlaybackFacade(),
      libraryRepository: repo,
    );
    final library = LibraryProvider(
      repository: repo,
      playbackProvider: playback,
    );
    final search = SearchProvider(playback, selection: selection);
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
    final scope = ProviderTestScope()
      ..put<SourcesProvider>(sources)
      ..put<ChannelSelection>(selection)
      ..put<PlaybackProvider>(playback)
      ..put<LibraryProvider>(library)
      ..put<SearchProvider>(search);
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
    await tester.pump(const Duration(milliseconds: 300));
    expect(search.isSearchActive, isTrue);

    await _gestureStart(tester);
    await _gestureUpdate(tester, 0.4);
    expect(search.isSearchActive, isTrue, reason: '提交前不清空搜索');
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).controller.text,
      '晴天',
    );
    expect(find.text(l10n.searchIdleHint), findsOneWidget);

    await _gestureCancel(tester);
    expect(search.isSearchActive, isTrue);
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).controller.text,
      '晴天',
    );
    expect(find.text(l10n.searchIdleHint), findsNothing);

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
    addTearDown(BackClaims.reset);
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
    addTearDown(BackClaims.reset);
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
    await tester.pump();
    expect(tester.getSize(find.byType(Player)).height, closeTo(0, 0.5));

    await _gestureStart(tester);
    await _gestureUpdate(tester, 0.6);
    await _gestureCommit(tester);
    await _pumpFrames(tester, frames: 120);
    expect(tester.getSize(find.byType(Player)).height, greaterThan(100));
  });

  testWidgets('直接 showAppSheet：首屏关闭、嵌套弹层返回且只关最上层', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    addTearDown(BackClaims.reset);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    late BuildContext host;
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
          body: Builder(
            builder: (context) {
              host = context;
              return const SizedBox.shrink();
            },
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
    expect(find.text('第二层正文'), findsOneWidget);
    expect(find.text('第一层'), findsOneWidget);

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

  testWidgets('设置弹层：固定首屏顶栏、子页返回、嵌套弹层只关最上层', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    addTearDown(BackClaims.reset);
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
    addTearDown(BackClaims.reset);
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
    addTearDown(BackClaims.reset);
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
    addTearDown(BackClaims.reset);
    await pumpPerfApp(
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

    await _gestureStart(tester);
    await _gestureUpdate(tester, 0.4);
    expect(find.byType(EditableText), findsOneWidget);
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).controller.text,
      '不存在的歌',
    );
    expect(find.byKey(const Key('favoritesTitleSwitcher')), findsOneWidget);

    await _gestureCancel(tester);
    expect(find.byType(EditableText), findsOneWidget);
    expect(find.byKey(const Key('favoritesTitleSwitcher')), findsNothing);
    expect(find.text(l10n.favoritesSearchEmpty), findsOneWidget);

    await _gestureStart(tester);
    await _gestureUpdate(tester, 0.7);
    await _gestureCommit(tester);
    await tester.pumpAndSettle();
    expect(find.byType(EditableText), findsNothing);
    expect(find.byKey(const Key('favoritesTitleSwitcher')), findsOneWidget);
    expect(find.text('Performance Track 0'), findsOneWidget);
  });

  testWidgets('确认对话框预测返回：跟手预览、取消保留、提交只关一次', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    addTearDown(BackClaims.reset);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    late BuildContext host;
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
          body: Builder(
            builder: (context) {
              host = context;
              return const SizedBox.shrink();
            },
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
    addTearDown(BackClaims.reset);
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
}

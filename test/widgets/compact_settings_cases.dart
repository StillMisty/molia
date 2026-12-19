import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:molia/data/play_statistics_repository.dart';
import 'package:molia/l10n/app_localizations.dart';
import 'package:molia/pages/settings_page.dart';
import 'package:molia/providers/nav_provider.dart';
import 'package:molia/providers/playback_provider.dart';
import 'package:molia/providers/theme_provider.dart';
import 'package:molia/services/library/library_add_settings.dart';
import 'package:molia/services/play_statistics_service.dart';
import 'package:molia/services/window/tray_settings.dart';
import 'package:molia/widgets/page_modal.dart';
import 'package:molia/widgets/settings/settings_section_grid.dart';
import 'package:molia/widgets/settings/settings_sheet.dart';

import '../support/cover_test_support.dart';
import '../support/fakes.dart';
import '../support/memory_database.dart';
import '../support/provider_test_scope.dart';
import '../support/settings_test_support.dart';
import '../support/sync_test_support.dart';

/// 设置弹层在紧凑矮窗 / 短横屏下的近满高与可滚动契约。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ThemeProvider theme;
  late ProviderTestScope scope;
  late PlaybackProvider playback;
  late NavProvider nav;
  late TraySettings tray;
  late PlayStatisticsService statistics;
  late LibraryAddSettings libraryAdd;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final registry = testSettingsRegistry();
    attachStaticSettingsForTest(registry);
    scope = ProviderTestScope(registry: registry);
    theme = scope.theme;
    await theme.preferencesReady;
    playback = buildTestPlaybackProvider(
      settings: registry,
      facade: FakePlaybackFacade(),
    );
    await playback.preferencesReady;
    nav = scope.container.read(navProvider.notifier);
    await nav.preferencesReady;
    tray = scope.container.read(traySettingsProvider.notifier);
    await tray.preferencesReady;
    libraryAdd = LibraryAddSettings(settings: registry);
    await libraryAdd.init();
    final db = openMemoryDatabase();
    addTearDown(db.close);
    statistics = PlayStatisticsService(
      settings: registry,
      repository: PlayStatisticsRepository(
        databaseProvider: () => db,
        statisticsSync: testStatisticsSyncStore(() => db),
      ),
    );
    scope.put<PlaybackProvider>(playback);
    scope.put<LibraryAddSettings>(libraryAdd);
    scope.put<PlayStatisticsService>(statistics);
    putCoverStore(scope);
  });

  tearDown(() {
    playback.dispose();
  });

  Future<void> pumpModal(
    WidgetTester tester, {
    required Size size,
    double textScale = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    // 同一用例里连续打开不同尺寸时先卸掉旧 Navigator，避免旧弹层路由保留。
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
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
              child: Scaffold(
                body: Builder(
                  builder: (context) => Center(
                    child: M3EButton.filled(
                      key: const Key('openSettingsSheet'),
                      onPressed: () => showSettingsSheet(context),
                      child: const Text('打开设置'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('openSettingsSheet')));
    await tester.pumpAndSettle();
  }

  Future<void> expectScrolls(WidgetTester tester) async {
    final scrollable = find.descendant(
      of: find.byType(SettingsPage),
      matching: find.byType(SingleChildScrollView),
    );
    expect(scrollable, findsOneWidget);
    final row = find.byKey(const Key('settingsThemeModeItem'));
    final before = tester.getTopLeft(row).dy;
    await tester.drag(scrollable, const Offset(0, -200));
    await tester.pumpAndSettle();
    final after = tester.getTopLeft(row).dy;
    expect(after, lessThan(before), reason: '设置列表应能滚动');
  }

  testWidgets('PageModalCard 矮视口最大高度比例提高到 0.96', (tester) async {
    tester.view.physicalSize = const Size(800, 360);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      M3EMaterialApp(
        data: M3EThemeData(),
        theme: ThemeData.light(),
        home: MediaQuery(
          data: const MediaQueryData(size: Size(800, 360)),
          child: const Scaffold(
            body: Center(
              child: PageModalCard(
                heightFactor: 0.86,
                child: SizedBox(height: 1000, width: 200),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester.getSize(find.byType(PageModalCard)).height,
      closeTo(360 * 0.96, 1),
    );
  });

  testWidgets('222×350 设置弹层近满高、单列、可滚动且无溢出', (tester) async {
    await pumpModal(tester, size: const Size(222, 350));
    expect(tester.takeException(), isNull);
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(
      tester.getSize(find.byType(SettingsPage)).height,
      greaterThan(350 * 0.8),
      reason: '紧凑矮窗页面型弹层近满高',
    );
    // 单列：九张卡按 Column 顺序铺开（没有两列 Row）。
    expect(find.byType(SettingsSectionGrid), findsOneWidget);
    await expectScrolls(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('800×360 设置弹层近满高、单列、可滚动且无溢出', (tester) async {
    await pumpModal(tester, size: const Size(800, 360));
    expect(tester.takeException(), isNull);
    expect(find.byType(PageModalCard), findsOneWidget);
    expect(
      tester.getSize(find.byType(PageModalCard)).height,
      greaterThan(360 * 0.8),
      reason: '短横屏卡片接近外层对话框可用高度',
    );
    expect(find.byType(SettingsPage), findsOneWidget);
    await expectScrolls(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('222×350 / 800×360 + 200% 字号设置弹层无溢出', (tester) async {
    for (final size in const [Size(222, 350), Size(800, 360)]) {
      await pumpModal(tester, size: size, textScale: 2);
      expect(tester.takeException(), isNull, reason: '$size 200% 设置弹层');
      await expectScrolls(tester);
      expect(tester.takeException(), isNull, reason: '$size 200% 滚动后');
    }
  });
}

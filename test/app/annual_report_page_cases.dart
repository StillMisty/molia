import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:molia/data/molia_database.dart';
import 'package:molia/data/play_statistics_repository.dart';
import 'package:molia/domain/models/annual_report.dart';
import 'package:molia/l10n/app_localizations.dart';
import 'package:molia/pages/annual_report/annual_report_sections.dart';
import 'package:molia/pages/annual_report_page.dart';
import 'package:molia/providers/annual_report_provider.dart';
import 'package:molia/providers/app_providers.dart';
import 'package:molia/services/covers/custom_cover_store.dart';
import 'package:molia/services/notification_service.dart';
import 'package:molia/services/save_as.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_save_as.dart';
import '../support/memory_database.dart';
import '../support/notification_recorder.dart';
import '../support/sync_test_support.dart';
import '../support/provider_test_scope.dart';
import '../support/settings_test_support.dart';

/// 年度报告页：单页滚动、一个分享主操作、空年份隐藏行动。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MoliaDatabase db;
  late PlayStatisticsRepository repository;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    attachStaticSettingsForTest(testSettingsRegistry());
    db = openMemoryDatabase();
    repository = PlayStatisticsRepository(
      databaseProvider: () => db,
      statisticsSync: testStatisticsSyncStore(() => db),
    );
  });

  tearDown(() async {
    await repository.dispose();
    await db.close();
  });

  Future<void> pumpPage(
    WidgetTester tester, {
    required List<int> years,
    required int featuredYear,
    FakeSaveAs? saveAs,
    RecordingNotificationService? notifications,
  }) async {
    final scope = ProviderTestScope(
      overrides: [
        annualReportClockProvider.overrideWithValue(
          () => DateTime(2026, 11, 14),
        ),
        playStatisticsRepositoryProvider.overrideWithValue(repository),
        annualReportRecordingEnabledProvider.overrideWithValue(null),
      ],
    );
    scope.put<CustomCoverStore>(CustomCoverStore());
    if (saveAs != null) scope.put<SaveAs>(saveAs);
    if (notifications != null) {
      scope.put<NotificationService>(notifications);
    }
    await tester.pumpWidget(
      scope.wrap(
        M3EMaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          supportedLocales: const [Locale('zh')],
          data: M3EThemeData.fromMaterial(ThemeData.light()),
          theme: ThemeData.light(),
          home: AnnualReportPage(years: years, featuredYear: featuredYear),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> waitFor(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  testWidgets('有数据：年份、顶栏分享与存歌单入口', (tester) async {
    final start = DateTime(2026, 3, 1, 12);
    await insertPlayEvent(
      db,
      songId: 's1',
      title: '晴天',
      artist: '周杰伦',
      album: '叶惠美',
      startedAt: start.millisecondsSinceEpoch,
      endedAt: start.millisecondsSinceEpoch + 120000,
      listenedMs: 120000,
      maxPositionMs: 120000,
      endReason: 'completed',
    );
    await pumpPage(tester, years: [2026], featuredYear: 2026);
    expect(find.text('2026'), findsWidgets);
    expect(find.byIcon(Icons.ios_share_rounded), findsOneWidget);
    expect(find.text('分享海报'), findsNothing);
    expect(find.byIcon(Icons.more_vert_rounded), findsNothing);
    expect(find.text('晴天'), findsOneWidget);
    expect(find.text('截至今天'), findsWidgets);
    await tester.scrollUntilVisible(
      find.text('存成歌单'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('存成歌单'), findsOneWidget);
    expect(find.textContaining('至 截至今天'), findsNothing);
    expect(find.textContaining('数据范围：'), findsOneWidget);
  });

  testWidgets('顶栏年份入口：显示当前年份并可切换到往年', (tester) async {
    final oldStart = DateTime(2025, 6, 1, 12);
    await insertPlayEvent(
      db,
      songId: 'old1',
      title: '旧歌',
      artist: '旧歌手',
      album: '旧专辑',
      startedAt: oldStart.millisecondsSinceEpoch,
      endedAt: oldStart.millisecondsSinceEpoch + 120000,
      listenedMs: 120000,
      maxPositionMs: 120000,
      endReason: 'completed',
    );
    final start = DateTime(2026, 3, 1, 12);
    await insertPlayEvent(
      db,
      songId: 'new1',
      title: '新歌',
      artist: '新歌手',
      album: '新专辑',
      startedAt: start.millisecondsSinceEpoch,
      endedAt: start.millisecondsSinceEpoch + 120000,
      listenedMs: 120000,
      maxPositionMs: 120000,
      endReason: 'completed',
    );
    await pumpPage(tester, years: [2026, 2025], featuredYear: 2026);
    expect(find.byKey(const Key('annualYearPicker')), findsOneWidget);
    expect(find.text('2026'), findsWidgets);

    await tester.tap(find.byKey(const Key('annualYearPicker')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('2025'));
    await tester.pumpAndSettle();

    expect(find.text('2025'), findsWidgets);
    expect(find.text('旧歌'), findsOneWidget);
  });

  testWidgets('窄屏 360：滚动完整页不溢出，月度刻度与歌单入口可用', (tester) async {
    tester.view.physicalSize = const Size(360, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final start = DateTime(2026, 3, 1, 12);
    await insertPlayEvent(
      db,
      songId: 'narrow1',
      title: '晴天',
      artist: '周杰伦',
      album: '叶惠美',
      startedAt: start.millisecondsSinceEpoch,
      endedAt: start.millisecondsSinceEpoch + 120000,
      listenedMs: 120000,
      maxPositionMs: 120000,
      endReason: 'completed',
    );
    await pumpPage(tester, years: [2026], featuredYear: 2026);
    expect(tester.takeException(), isNull);
    expect(find.text('月度趋势'), findsOneWidget);
    // 月份刻度 12 在窄屏也必须完整出现（柱子宽度收敛后不能把最后一个
    // 月份挤出可视区）。
    expect(find.text('12'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('存成歌单'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('存成歌单'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('顶栏分享弹层：预览 + 保存图片写入海报目录', (tester) async {
    final start = DateTime(2026, 4, 1, 12);
    await insertPlayEvent(
      db,
      sourceKey: 'other',
      songId: 'save1',
      title: '晴天',
      artist: '周杰伦',
      album: '叶惠美',
      startedAt: start.millisecondsSinceEpoch,
      endedAt: start.millisecondsSinceEpoch + 120000,
      listenedMs: 120000,
      maxPositionMs: 120000,
      endReason: 'completed',
    );
    final saveAs = FakeSaveAs();
    final notifications = RecordingNotificationService();
    await pumpPage(
      tester,
      years: [2026],
      featuredYear: 2026,
      saveAs: saveAs,
      notifications: notifications,
    );

    await tester.tap(find.byIcon(Icons.ios_share_rounded));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await waitFor(
      tester,
      () => find.byKey(const Key('posterShareAction')).evaluate().isNotEmpty,
    );
    expect(find.byKey(const Key('posterSharePreview')), findsOneWidget);
    expect(find.text('分享'), findsOneWidget);
    expect(find.text('保存图片'), findsOneWidget);
    final saveAction = find.byKey(const Key('posterSaveImageAction'));
    await tester.ensureVisible(saveAction);
    await tester.tap(saveAction);
    await waitFor(tester, () => saveAs.saves.isNotEmpty);

    expect(saveAs.saves, hasLength(1));
    final call = saveAs.saves.single;
    expect(call.relativeDir, saveAsPostersDirName);
    expect(call.mimeType, 'image/png');
    expect(call.fileName, 'molia_annual_2026.png');
    expect(call.bytes, isNotEmpty);
    expect(notifications.last, contains('posters/'));
  });

  testWidgets('空年份：诚实空态，隐藏分享与歌单', (tester) async {
    await pumpPage(tester, years: [2020], featuredYear: 2020);
    expect(find.text('这一年还没有听歌记录'), findsOneWidget);
    expect(find.byIcon(Icons.ios_share_rounded), findsNothing);
    expect(find.text('存成歌单'), findsNothing);
  });

  testWidgets('极窄内容宽 + 200% 字号：年度汇总与平台分布不溢出', (tester) async {
    tester.view.physicalSize = const Size(222, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final report = AnnualReport(
      year: 2026,
      totalListenedMs: 3600000,
      countablePlayCount: 12,
      qualifiedPlayCount: 9,
      uniqueTrackCount: 6,
      uniqueArtistCount: 4,
      topTracks: const [],
      topArtists: const [],
      topAlbums: const [],
      platforms: const [
        AnnualPlatformShare(
          sourceKey: 'wy',
          listenedMs: 2400000,
          playCount: 6,
          share: 0.67,
        ),
        AnnualPlatformShare(
          sourceKey: 'kw',
          listenedMs: 1200000,
          playCount: 3,
          share: 0.33,
        ),
      ],
      monthlyListenedMs: const [0, 0, 0, 3600000, 0, 0, 0, 0, 0, 0, 0, 0],
      streak: AnnualListeningStreak.none,
      firstPlay: null,
      lastPlay: null,
      coverageStart: null,
      coverageEnd: null,
      notice: AnnualReportNotice.none,
      asOfToday: true,
    );
    final scope = ProviderTestScope();
    await tester.pumpWidget(
      scope.wrap(
        M3EMaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          supportedLocales: const [Locale('zh')],
          data: M3EThemeData.fromMaterial(ThemeData.light()),
          theme: ThemeData.light(),
          home: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(2)),
              child: Scaffold(
                body: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    children: [
                      AnnualReportHero(
                        l10n: AppLocalizations.of(context)!,
                        report: report,
                      ),
                      const SizedBox(height: 20),
                      AnnualReportNumbers(
                        l10n: AppLocalizations.of(context)!,
                        report: report,
                        wide: false,
                      ),
                      const SizedBox(height: 24),
                      AnnualReportPlatforms(
                        l10n: AppLocalizations.of(context)!,
                        report: report,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('平台分布'), findsOneWidget);
    expect(find.text('截至今天'), findsOneWidget);
  });
}

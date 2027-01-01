import 'dart:ui' show Tristate;

import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:molia/data/play_statistics_repository.dart';
import 'package:molia/data/settings/device_settings.dart';
import 'package:molia/data/settings/settings_keys.dart';
import 'package:molia/domain/models/app_release.dart';
import 'package:molia/domain/models/play_mode.dart';
import 'package:molia/l10n/app_localizations.dart';
import 'package:molia/pages/playback_details_page.dart';
import 'package:molia/pages/settings_page.dart';
import 'package:molia/pages/update_settings_page.dart';
import 'package:molia/providers/nav_provider.dart';
import 'package:molia/providers/playback_provider.dart';
import 'package:molia/providers/sources_provider.dart';
import 'package:molia/providers/theme_provider.dart';
import 'package:molia/providers/update_provider.dart';
import 'package:molia/services/data_saver_service.dart';
import 'package:molia/services/discover_settings.dart';
import 'package:molia/services/library/library_add_settings.dart';
import 'package:molia/services/play_statistics_service.dart';
import 'package:molia/services/scrobble/scrobble_service.dart';
import 'package:molia/services/window/tray_settings.dart';
import 'package:molia/widgets/app_section_header.dart';
import 'package:molia/widgets/nav_destination_style.dart';
import 'package:molia/widgets/settings/settings_tiles.dart';

import '../support/cover_test_support.dart';
import '../support/fake_sources_backend.dart';
import '../support/fakes.dart';
import '../support/memory_database.dart';
import '../support/provider_test_scope.dart';
import '../support/settings_test_support.dart';
import '../support/sync_test_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ThemeProvider theme;
  late ProviderTestScope scope;
  late PlaybackProvider playback;
  late NavProvider nav;
  late TraySettings tray;
  late PlayStatisticsService statistics;
  late LibraryAddSettings libraryAdd;
  late DiscoverSettings discoverSettings;
  late DataSaverService dataSaver;
  late SourcesProvider sourcesProvider;
  late FakeSourcesBackend sourcesBackend;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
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
    discoverSettings = DiscoverSettings(settings: registry);
    await discoverSettings.init();
    dataSaver = DataSaverService(
      settings: DeviceSettings(preferences: prefs),
      cellularProbe: () async => false,
      cellularChanges: const Stream<bool>.empty(),
    );
    await dataSaver.init(monitor: false);
    addTearDown(dataSaver.dispose);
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
    scope.put<DiscoverSettings>(discoverSettings);
    scope.put<PlayStatisticsService>(statistics);
    scope.put<DataSaverService>(dataSaver);
    sourcesBackend = FakeSourcesBackend();
    sourcesProvider = SourcesProvider(sourcesBackend);
    addTearDown(() {
      sourcesProvider.dispose();
      sourcesBackend.dispose();
    });
    scope.put<SourcesProvider>(sourcesProvider);
    putCoverStore(scope);
  });

  tearDown(() {
    playback.dispose();
  });

  Future<void> pumpSettings(
    WidgetTester tester, {
    Size size = const Size(900, 1800),
    Locale locale = const Locale('zh'),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    await tester.pumpWidget(
      scope.wrap(
        M3EMaterialApp(
          data: M3EThemeData.fromMaterial(ThemeData.light()),
          theme: ThemeData.light(),
          locale: locale,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          supportedLocales: const [Locale('zh'), Locale('en')],
          home: const Scaffold(body: SettingsPage()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    debugDefaultTargetPlatformOverride = null;
  }

  Future<void> tapKey(WidgetTester tester, String key) async {
    final target = find.byKey(Key(key));
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  testWidgets('首屏是九张语义卡，卡片改名且高级入口消失', (tester) async {
    await pumpSettings(tester);

    expect(find.text('设置'), findsOneWidget);
    for (final title in const [
      '外观',
      '播放',
      '通用',
      '歌词',
      '音源与在线服务',
      '曲库与存储',
      '数据与同步',
      '桌面',
      '关于',
    ]) {
      expect(find.text(title), findsOneWidget, reason: '缺少卡片：$title');
    }
    expect(find.text('数据与备份'), findsNothing);
    expect(find.text('关于与更新'), findsNothing);
    expect(find.text('高级设置'), findsNothing);
    expect(find.byKey(const Key('settingsAdvancedItem')), findsNothing);
    expect(find.byKey(const Key('settingsDataItem')), findsNothing);
  });

  testWidgets('首屏域卡按使用频率重排：日常体验与通用在前，内容与系统在后', (tester) async {
    await pumpSettings(tester, size: const Size(360, 1600));
    const order = [
      '外观',
      '播放',
      '通用',
      '歌词',
      '音源与在线服务',
      '曲库与存储',
      '数据与同步',
      '桌面',
      '关于',
    ];
    final tops = [
      for (final title in order) tester.getTopLeft(find.text(title)).dy,
    ];
    for (var i = 0; i < tops.length - 1; i++) {
      expect(
        tops[i],
        lessThan(tops[i + 1]),
        reason: '${order[i]} 应排在 ${order[i + 1]} 之前',
      );
    }
  });

  testWidgets('首屏域卡标题升级为带图标的分区标题', (tester) async {
    await pumpSettings(tester);
    for (final title in const [
      '外观',
      '播放',
      '通用',
      '歌词',
      '音源与在线服务',
      '曲库与存储',
      '数据与同步',
      '桌面',
      '关于',
    ]) {
      final header = tester.widget<AppSectionHeader>(
        find.ancestor(
          of: find.text(title),
          matching: find.byType(AppSectionHeader),
        ),
      );
      expect(header.icon, isNotNull, reason: '$title 缺分区图标');
      expect(header.role, AppSectionHeaderRole.section, reason: '$title 标题层级');
    }
  });

  testWidgets('宽屏两列：左列日常体验，右列内容、数据与系统，行数配平', (tester) async {
    await pumpSettings(tester, size: const Size(900, 1800));
    const left = ['外观', '播放', '通用', '歌词'];
    const right = ['音源与在线服务', '曲库与存储', '数据与同步', '桌面', '关于'];
    final leftX = tester.getTopLeft(find.text(left.first)).dx;
    final rightX = tester.getTopLeft(find.text(right.first)).dx;
    expect(leftX, lessThan(rightX));
    for (final title in left.skip(1)) {
      expect(
        tester.getTopLeft(find.text(title)).dx,
        closeTo(leftX, 0.5),
        reason: '$title 应在左列',
      );
    }
    for (final title in right.skip(1)) {
      expect(
        tester.getTopLeft(find.text(title)).dx,
        closeTo(rightX, 0.5),
        reason: '$title 应在右列',
      );
    }
  });

  testWidgets('低频项各自归位，首屏不再有全局高级设置', (tester) async {
    await pumpSettings(tester);

    // 外观：字体与默认封面进子页入口；跟随封面留在首屏；配色来源文案更新。
    expect(find.text('配色来源'), findsOneWidget);
    expect(
      find.byKey(const Key('settingsFollowArtworkSwitch')),
      findsOneWidget,
    );
    expect(find.byKey(const Key('settingsFontCoverItem')), findsOneWidget);
    expect(find.byKey(const Key('settingsAppFontItem')), findsNothing);
    expect(find.byKey(const Key('settingsDefaultCoverItem')), findsNothing);

    // 播放：默认播放模式走选择弹层行，细节进子页。
    expect(
      find.byKey(const Key('settingsDefaultPlayModeItem')),
      findsOneWidget,
    );
    expect(find.byKey(const Key('settingsFadeItem')), findsNothing);
    expect(find.byKey(const Key('settingsSmartShuffleSwitch')), findsNothing);
    expect(
      find.byKey(const Key('settingsReturnToPlayerLyricsSwitch')),
      findsNothing,
    );
    expect(
      find.byKey(const Key('settingsPlaybackDetailsItem')),
      findsOneWidget,
    );

    // 音源与在线服务：听歌记录不再在这里；省流默认收起；默认音质为选择行。
    expect(find.byKey(const Key('settingsListeningSyncItem')), findsNothing);
    expect(
      tester.widget(find.byKey(const Key('settingsDefaultQualityItem'))),
      isA<SettingsSelectRow<String>>(),
    );
    expect(find.byKey(const Key('settingsDataSaverSwitch')), findsOneWidget);
    expect(find.byKey(const Key('settingsDataSaverQualityItem')), findsNothing);
    expect(
      find.byKey(const Key('settingsDataSaverCoversSwitch')),
      findsNothing,
    );

    // 曲库与存储：加入位置回到首屏（行内两段），下载仍是一行。
    expect(find.byKey(const Key('settingsMusicFoldersItem')), findsOneWidget);
    expect(
      find.byKey(const Key('settingsDownloadsAndCacheItem')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('settingsLibraryAddPositionItem')),
      findsOneWidget,
    );
    expect(find.byType(M3ESegmentedButton<LibraryAddPosition>), findsOneWidget);

    // 数据与同步：统计与备份入口。
    expect(find.byKey(const Key('settingsPlayStatisticsItem')), findsOneWidget);
    expect(find.byKey(const Key('settingsBackupRestoreItem')), findsOneWidget);

    // 通用：启动时打开合并成单一选择行；震动与应用名称回位。
    expect(find.byKey(const Key('settingsStartupPageItem')), findsOneWidget);
    expect(
      find.byKey(const Key('settingsRestoreLastPageSwitch')),
      findsNothing,
    );
    expect(find.byKey(const Key('settingsBottomNavItem')), findsOneWidget);
    expect(find.byKey(const Key('settingsLanguageItem')), findsOneWidget);
    expect(find.byKey(const Key('settingsHapticsSwitch')), findsOneWidget);
    expect(
      find.byKey(const Key('settingsShowHotSearchesSwitch')),
      findsOneWidget,
    );
    expect(find.byKey(const Key('settingsAppTitleItem')), findsOneWidget);

    // 桌面：窗口记忆回到桌面卡。
    expect(find.byKey(const Key('settingsCloseToTraySwitch')), findsOneWidget);
    expect(
      find.byKey(const Key('settingsRememberWindowBoundsSwitch')),
      findsOneWidget,
    );
    expect(find.byKey(const Key('settingsShortcutsItem')), findsOneWidget);

    // 关于：问题排查 + 检查更新入口，不再有高级设置。
    expect(find.byKey(const Key('settingsDiagnosticsItem')), findsOneWidget);
  });

  testWidgets('通用 › 显示热搜开关默认开启，切换写入登记键', (tester) async {
    await pumpSettings(tester);
    expect(discoverSettings.showHotSearches, isTrue);
    expect(
      tester
          .widget<M3ESwitch>(
            find.byKey(const Key('settingsShowHotSearchesSwitch')),
          )
          .value,
      isTrue,
    );

    await tapKey(tester, 'settingsShowHotSearchesSwitch');
    expect(discoverSettings.showHotSearches, isFalse);
    expect(await scope.registry.read(kShowHotSearches), isFalse);

    await tapKey(tester, 'settingsShowHotSearchesSwitch');
    expect(discoverSettings.showHotSearches, isTrue);
    expect(await scope.registry.read(kShowHotSearches), isTrue);
  });

  testWidgets('外观 › 字体与默认封面子页保留两项自定义能力', (tester) async {
    await pumpSettings(tester);
    await tapKey(tester, 'settingsFontCoverItem');

    expect(find.text('字体与默认封面'), findsWidgets);
    expect(find.byKey(const Key('settingsAppFontItem')), findsOneWidget);
    expect(find.byKey(const Key('settingsDefaultCoverItem')), findsOneWidget);
  });

  testWidgets('播放 › 播放细节子页保留淡入淡出、智能随机与歌词偏好', (tester) async {
    await pumpSettings(tester);
    await tapKey(tester, 'settingsPlaybackDetailsItem');

    expect(find.byType(PlaybackDetailsPage), findsOneWidget);
    expect(find.byKey(const Key('settingsFadeItem')), findsOneWidget);
    expect(find.byKey(const Key('settingsSmartShuffleSwitch')), findsOneWidget);
    expect(
      find.byKey(const Key('settingsReturnToPlayerLyricsSwitch')),
      findsOneWidget,
    );

    // 4 档淡入淡出走统一单选弹层，不依赖宽度切换形态。
    await tester.tap(find.byKey(const Key('settingsFadeItem')));
    await tester.pumpAndSettle();
    expect(find.byType(M3ESegmentedButton<Object>), findsNothing);
    await tester.tap(find.byKey(const ValueKey('settingsSelectOption-1')));
    await tester.pumpAndSettle();
    expect(playback.state.fadePreset.name, 'ms150');

    await tester.tap(find.byKey(const Key('settingsSmartShuffleSwitch')));
    await tester.pumpAndSettle();
    expect(playback.state.smartShuffleEnabled, isFalse);
  });

  testWidgets('省流开启时原地展开音质上限与封面省流，文案说明仅移动数据', (tester) async {
    await pumpSettings(tester);
    final l10n = lookupAppLocalizations(const Locale('zh'));
    expect(find.textContaining(l10n.settingsDataSaverSubtitle), findsOneWidget);
    expect(l10n.settingsDataSaverSubtitle, contains('移动数据'));

    await tapKey(tester, 'settingsDataSaverSwitch');
    expect(dataSaver.enabled, isTrue);
    expect(
      find.byKey(const Key('settingsDataSaverQualityItem')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('settingsDataSaverCoversSwitch')),
      findsOneWidget,
    );
    expect(find.text('128K'), findsOneWidget);

    // 音质上限为 3 档短选项，保持行内分段。
    final qualityRow = find.byKey(const Key('settingsDataSaverQualityItem'));
    await tester.ensureVisible(qualityRow);
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(of: qualityRow, matching: find.text('320K')),
    );
    await tester.pumpAndSettle();
    expect(dataSaver.qualityCap, '320k');

    await tester.tap(find.byKey(const Key('settingsDataSaverCoversSwitch')));
    await tester.pumpAndSettle();
    expect(dataSaver.coversSaverEnabled, isFalse);
  });

  testWidgets('纯黑背景仅在非强制浅色时显示，隐藏时保留已存值', (tester) async {
    await pumpSettings(tester);

    expect(find.byKey(const Key('settingsPureBlackSwitch')), findsOneWidget);
    await tapKey(tester, 'settingsPureBlackSwitch');
    final stored = scope.container.read(themeProvider).pureBlackEnabled;
    expect(stored, isTrue);

    Future<void> tapThemeOption(String label) async {
      final row = find.byKey(const Key('settingsThemeModeItem'));
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(of: row, matching: find.text(label)));
      await tester.pumpAndSettle();
    }

    // 切到强制浅色：行隐藏，值保留。
    await tapThemeOption('浅色');
    expect(scope.container.read(themeProvider).themeMode, ThemeMode.light);
    expect(find.byKey(const Key('settingsPureBlackSwitch')), findsNothing);
    expect(scope.container.read(themeProvider).pureBlackEnabled, stored);

    // 深色与跟随系统时重新显示，仍是同一个已存值。
    await tapThemeOption('深色');
    expect(find.byKey(const Key('settingsPureBlackSwitch')), findsOneWidget);
    expect(scope.container.read(themeProvider).pureBlackEnabled, stored);

    await tapThemeOption('跟随系统');
    expect(find.byKey(const Key('settingsPureBlackSwitch')), findsOneWidget);
  });

  testWidgets('默认播放模式在 360 / 640 都是标题 + 当前值单选弹层', (tester) async {
    final l10n = lookupAppLocalizations(const Locale('zh'));
    await pumpSettings(tester);
    tester.view.physicalSize = const Size(360, 1600);
    await tester.pumpAndSettle();

    final row = find.byKey(const Key('settingsDefaultPlayModeItem'));
    expect(row, findsOneWidget);
    expect(
      find.descendant(
        of: row,
        matching: find.byType(M3ESegmentedButton<PlayMode>),
      ),
      findsNothing,
    );
    expect(
      find.descendant(of: row, matching: find.text(l10n.playModeListLoop)),
      findsOneWidget,
    );
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.text(l10n.settingsDefaultPlayMode), findsWidgets);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const ValueKey('settingsSelectOption-3')));
    await tester.pumpAndSettle();
    expect(playback.state.defaultPlayMode, PlayMode.shuffle);

    tester.view.physicalSize = const Size(640, 1600);
    await tester.pumpAndSettle();
    final row640 = find.byKey(const Key('settingsDefaultPlayModeItem'));
    expect(
      find.descendant(
        of: row640,
        matching: find.byType(M3ESegmentedButton<PlayMode>),
      ),
      findsNothing,
    );
    expect(
      find.descendant(of: row640, matching: find.text(l10n.playModeShuffle)),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('一键启动选择的投影与持久化：只列可见页，选上次或页面都写回原两个键', (tester) async {
    final l10n = lookupAppLocalizations(const Locale('zh'));
    await pumpSettings(tester);
    final hidden = ShellDestination.values.firstWhere(
      (destination) => destination != nav.homeDestination,
    );
    expect(await nav.setVisible(hidden, false), isTrue);
    await tester.pumpAndSettle();

    // 默认开启恢复：显示「上次停留的页面」。
    expect(nav.restoreLastDestination, isTrue);
    final row = find.byKey(const Key('settingsStartupPageItem'));
    expect(
      find.descendant(
        of: row,
        matching: find.text(l10n.settingsStartupLastPage),
      ),
      findsOneWidget,
    );

    // 选可见页面：关闭恢复并写 homeDestination。
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pumpAndSettle();
    final dialog = find.byType(M3EDialog);
    expect(
      find.descendant(
        of: dialog,
        matching: find.text(l10n.settingsStartupLastPage),
      ),
      findsOneWidget,
    );
    for (final visible in nav.visibleDestinations) {
      expect(
        find.descendant(of: dialog, matching: find.text(visible.label(l10n))),
        findsOneWidget,
      );
    }
    expect(
      find.descendant(of: dialog, matching: find.text(hidden.label(l10n))),
      findsNothing,
    );
    final target = nav.visibleDestinations.last;
    final index = nav.visibleDestinations.indexOf(target);
    await tester.tap(find.byKey(ValueKey('settingsSelectOption-${index + 1}')));
    await tester.pumpAndSettle();
    expect(nav.restoreLastDestination, isFalse);
    expect(nav.homeDestination, target);

    // 再选回「上次停留的页面」：恢复开启，仍投影到原键。
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('settingsSelectOption-0')));
    await tester.pumpAndSettle();
    expect(nav.restoreLastDestination, isTrue);
  });

  testWidgets('隐藏的存储首页显示实际兜底页且不出现在选项里，选择时规范化写回', (tester) async {
    final l10n = lookupAppLocalizations(const Locale('zh'));
    // 恢复开启时允许隐藏当前存储首页，然后关闭恢复进入不一致态。
    expect(await nav.setVisible(ShellDestination.nowPlaying, false), isTrue);
    await nav.setRestoreLastDestination(false);
    final effective = nav.effectiveHomeDestination;
    expect(effective, isNot(ShellDestination.nowPlaying));
    await pumpSettings(tester);

    final row = find.byKey(const Key('settingsStartupPageItem'));
    expect(
      find.descendant(of: row, matching: find.text(effective.label(l10n))),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: row,
        matching: find.text(ShellDestination.nowPlaying.label(l10n)),
      ),
      findsNothing,
    );
    expect(
      find.text(
        l10n.settingsStartupPageHidden(
          ShellDestination.nowPlaying.label(l10n),
          effective.label(l10n),
        ),
      ),
      findsOneWidget,
    );

    // 打开弹层：隐藏页不作为选项；选中显示中的兜底页时规范化写回。
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(M3EDialog),
        matching: find.text(ShellDestination.nowPlaying.label(l10n)),
      ),
      findsNothing,
    );
    final options = nav.visibleDestinations;
    final index = options.indexOf(effective);
    await tester.tap(find.byKey(ValueKey('settingsSelectOption-${index + 1}')));
    await tester.pumpAndSettle();
    expect(nav.homeDestination, effective);
    expect(nav.isVisible(nav.homeDestination), isTrue);
  });

  testWidgets('加入位置两档改回下方会写回偏好', (tester) async {
    await pumpSettings(tester);
    final row = find.byKey(const Key('settingsLibraryAddPositionItem'));
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: row, matching: find.text('底部')));
    await tester.pumpAndSettle();
    expect(libraryAdd.position, LibraryAddPosition.bottom);
  });

  testWidgets('听歌记录归入数据与同步卡，副标题说明 Last.fm / ListenBrainz', (tester) async {
    scope.put<ScrobbleService>(_FakeScrobbleService());
    await pumpSettings(tester);
    final l10n = lookupAppLocalizations(const Locale('zh'));
    final row = find.byKey(const Key('settingsListeningSyncItem'));
    expect(row, findsOneWidget);
    expect(find.text(l10n.settingsListeningSyncTitle), findsOneWidget);
    expect(l10n.settingsListeningSyncTitle, '听歌记录');
    expect(find.text(l10n.settingsListeningSyncSubtitle), findsOneWidget);
    expect(l10n.settingsListeningSyncSubtitle, contains('Last.fm'));
    expect(l10n.settingsListeningSyncSubtitle, contains('ListenBrainz'));
    // 在「数据与同步」卡内：位于卡片标题之后、备份与恢复之前。
    expect(
      tester.getTopLeft(row).dy,
      greaterThan(tester.getTopLeft(find.text('数据与同步')).dy),
    );
    expect(
      tester.getTopLeft(row).dy,
      lessThan(
        tester
            .getTopLeft(find.byKey(const Key('settingsBackupRestoreItem')))
            .dy,
      ),
    );
  });

  testWidgets('关于卡检查更新入口，原更新清单 / 下载镜像在更新子页更新源分区', (tester) async {
    scope.put<UpdateProvider>(
      _FakeUpdateProvider(
        const UpdateState(
          status: UpdateStatus.idle,
          release: null,
          releaseAsset: null,
          installResult: null,
          installResultVersion: null,
          failure: null,
          lastCheckedAt: null,
          checkOnStartup: false,
          anyAutoCheckEnabled: false,
          channel: UpdateChannel.stable,
          manifestUrlOverride: '',
          downloadPrefix: '',
          platform: null,
          currentVersionLabel: '0.5.0+12',
          updateAvailable: false,
          supportsInAppInstall: false,
          hasDownloadedPackage: false,
        ),
      ),
    );
    await pumpSettings(tester);

    expect(find.text('关于'), findsOneWidget);
    expect(find.text('检查更新'), findsOneWidget);
    await tapKey(tester, 'settingsUpdateItem');
    expect(find.byType(UpdateSettingsPage), findsOneWidget);

    final manifest = find.byKey(const Key('settingsUpdateManifestItem'));
    await tester.scrollUntilVisible(
      manifest,
      300,
      scrollable: find.byType(Scrollable).last,
    );
    expect(find.text('更新源'), findsOneWidget);
    expect(manifest, findsOneWidget);
    expect(find.byKey(const Key('settingsUpdateMirrorItem')), findsOneWidget);
  });

  testWidgets('360 宽英文：应用语言走统一单选弹层，不出现被截断的分段标签', (tester) async {
    final l10n = lookupAppLocalizations(const Locale('en'));
    await pumpSettings(
      tester,
      size: const Size(360, 1600),
      locale: const Locale('en'),
    );
    final row = find.byKey(const Key('settingsLanguageItem'));
    expect(tester.widget(row), isA<SettingsSelectRow<String>>());
    expect(
      find.descendant(
        of: row,
        matching: find.byType(M3ESegmentedButton<String>),
      ),
      findsNothing,
    );
    expect(
      find.descendant(of: row, matching: find.text(l10n.languageSystem)),
      findsOneWidget,
    );
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pumpAndSettle();
    final dialog = find.byType(M3EDialog);
    for (final label in [
      l10n.languageSystem,
      l10n.languageEnglish,
      l10n.languageSimplifiedChinese,
    ]) {
      expect(
        find.descendant(of: dialog, matching: find.text(label)),
        findsOneWidget,
      );
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('单选弹层选中项带 selected 语义，整行仍可点击', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpSettings(tester);
    await tapKey(tester, 'settingsDefaultPlayModeItem');

    final selected = find.byKey(const ValueKey('settingsSelectOption-0'));
    final selectedData = tester.getSemantics(selected).getSemanticsData();
    expect(selectedData.flagsCollection.isSelected, Tristate.isTrue);
    expect(selectedData.hasAction(SemanticsAction.tap), isTrue);
    expect(selectedData.label, contains('列表循环'));

    final unselected = find.byKey(const ValueKey('settingsSelectOption-1'));
    final unselectedData = tester.getSemantics(unselected).getSemanticsData();
    expect(
      unselectedData.flagsCollection.isSelected == Tristate.isTrue,
      isFalse,
    );
    expect(unselectedData.hasAction(SemanticsAction.tap), isTrue);
    semantics.dispose();
  });

  testWidgets('底部导航入口打开独立子页，拖拽列表不再占首屏', (tester) async {
    final l10n = lookupAppLocalizations(const Locale('zh'));
    await pumpSettings(tester);
    expect(find.byIcon(Icons.drag_handle_rounded), findsNothing);
    await tapKey(tester, 'settingsBottomNavItem');

    expect(find.text(l10n.settingsBottomNavTitle), findsOneWidget);
    expect(
      find.byIcon(Icons.drag_handle_rounded),
      findsNWidgets(nav.order.length),
    );
    expect(find.text(l10n.settingsBottomNavHint), findsOneWidget);
    final hideSwitch = find.byKey(const Key('settingsBottomNavHideOnScroll'));
    expect(hideSwitch, findsOneWidget);
    await tester.ensureVisible(hideSwitch);
    await tester.pumpAndSettle();
    expect(nav.hideBottomBarOnScroll, isFalse);
    await tester.tap(hideSwitch);
    await tester.pumpAndSettle();
    expect(nav.hideBottomBarOnScroll, isTrue);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(kShellHideBottomBarOnScroll.name), isTrue);
  });

  testWidgets('启动选择上次停留页面时，底栏不锁定首页', (tester) async {
    final l10n = lookupAppLocalizations(const Locale('zh'));
    await pumpSettings(tester);
    expect(nav.restoreLastDestination, isTrue);
    await tapKey(tester, 'settingsBottomNavItem');

    expect(find.text(l10n.settingsBottomNavKeepHome), findsNothing);
    final homeRow = tester.widget<SettingsSwitchTile>(
      find
          .ancestor(
            of: find.text(ShellDestination.nowPlaying.label(l10n)),
            matching: find.byType(SettingsSwitchTile),
          )
          .first,
    );
    expect(homeRow.enabled, isTrue);
  });

  testWidgets('选择具体启动页关闭恢复后，底栏锁定该首页', (tester) async {
    final l10n = lookupAppLocalizations(const Locale('zh'));
    await pumpSettings(tester);
    final target = ShellDestination.nowPlaying;
    await tapKey(tester, 'settingsStartupPageItem');
    final index = nav.visibleDestinations.indexOf(target);
    expect(index, isNonNegative);
    await tester.tap(find.byKey(ValueKey('settingsSelectOption-${index + 1}')));
    await tester.pumpAndSettle();
    expect(nav.restoreLastDestination, isFalse);
    expect(nav.homeDestination, target);

    await tapKey(tester, 'settingsBottomNavItem');
    expect(find.text(l10n.settingsBottomNavKeepHome), findsOneWidget);
    final homeRow = tester.widget<SettingsSwitchTile>(
      find
          .ancestor(
            of: find.text(target.label(l10n)),
            matching: find.byType(SettingsSwitchTile),
          )
          .first,
    );
    expect(homeRow.enabled, isFalse);
  });

  testWidgets('备份与恢复入口打开独立子页', (tester) async {
    await pumpSettings(tester);
    await tapKey(tester, 'settingsBackupRestoreItem');

    expect(find.text('备份与恢复'), findsOneWidget);
    expect(find.byKey(const Key('settingsExportItem')), findsOneWidget);
    expect(find.byKey(const Key('settingsImportItem')), findsOneWidget);
    expect(
      find.byKey(const Key('settingsImportFavoritesItem')),
      findsOneWidget,
    );
  });

  testWidgets('360 / 640 宽首屏与子页不溢出', (tester) async {
    for (final size in const [Size(360, 1400), Size(640, 1400)]) {
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpSettings(tester, size: size);
      expect(tester.takeException(), isNull, reason: '首屏 $size');
      await tapKey(tester, 'settingsFontCoverItem');
      expect(tester.takeException(), isNull, reason: '字体子页 $size');

      await tester.pumpWidget(const SizedBox.shrink());
      await pumpSettings(tester, size: size);
      await tapKey(tester, 'settingsPlaybackDetailsItem');
      expect(tester.takeException(), isNull, reason: '播放细节 $size');
    }
  });
}

mixin _FakeUpdateNoSuchMethod {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('测试不应调用 ${invocation.memberName}');
}

class _FakeUpdateProvider
    with _FakeUpdateNoSuchMethod
    implements UpdateProvider {
  _FakeUpdateProvider(this._state);

  final UpdateState _state;
  final ValueNotifier<int> _tick = ValueNotifier(0);

  @override
  UpdateState get state => _state;

  @override
  Listenable get changes => _tick;
}

class _FakeScrobbleService
    with _FakeUpdateNoSuchMethod
    implements ScrobbleService {}

import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:molia/data/settings/device_settings.dart';
import 'package:molia/domain/models/track.dart';
import 'package:molia/l10n/app_localizations.dart';
import 'package:molia/pages/downloads_and_cache_page.dart';
import 'package:molia/pages/track_local_data_page.dart';
import 'package:molia/services/cache_service.dart';
import 'package:molia/services/download/download_settings.dart';
import 'package:molia/widgets/settings/settings_tiles.dart';

import '../support/cover_test_support.dart';
import '../support/memory_cache_storage.dart';
import '../support/provider_test_scope.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> pump(
    WidgetTester tester,
    Widget page, {
    required void Function(ProviderTestScope scope) configure,
  }) async {
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final scope = ProviderTestScope();
    configure(scope);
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
          home: page,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('缓存单清是行尾图标按钮，全清是唯一整宽按钮', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final cache = CacheService(
      settings: DeviceSettings(preferences: prefs),
      storage: MemoryCacheStorage(),
    );
    await pump(
      tester,
      const DownloadsAndCachePage(),
      configure: (scope) => scope.put<CacheService>(cache),
    );

    for (final key in const [
      'cacheClearAudioItem',
      'cacheClearLyricsItem',
      'cacheClearArtworkItem',
    ]) {
      final row = find.byKey(Key(key));
      expect(row, findsOneWidget);
      expect(
        find.descendant(of: row, matching: find.byType(M3EIconButton)),
        findsOneWidget,
        reason: '$key 的清理动作在行尾',
      );
    }
    expect(find.byType(SettingsNavTile), findsNothing);
    expect(find.text('已用空间'), findsOneWidget);
    expect(find.text('音频缓存'), findsOneWidget);
    expect(find.text('歌词缓存'), findsOneWidget);
    expect(find.text('封面缓存'), findsOneWidget);

    final clearAll = find.text('清理全部缓存');
    expect(clearAll, findsOneWidget);
    final clearAllButton = find.widgetWithText(M3EButton, '清理全部缓存');
    expect(clearAllButton, findsOneWidget);
    expect(tester.getSize(clearAllButton).width, greaterThan(300));
  });

  testWidgets('缓存单清确认：取消普通文字，危险动作走 error 文字', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final cache = CacheService(
      settings: DeviceSettings(preferences: prefs),
      storage: MemoryCacheStorage(),
    );
    await pump(
      tester,
      const DownloadsAndCachePage(),
      configure: (scope) => scope.put<CacheService>(cache),
    );
    final row = find.byKey(const Key('cacheClearAudioItem'));
    await tester.tap(
      find.descendant(of: row, matching: find.byType(M3EIconButton)),
    );
    await tester.pumpAndSettle();

    final destructive = find.text('清理');
    expect(destructive, findsOneWidget);
    final style = tester.widget<Text>(destructive).style;
    final m3e = M3ETheme.of(tester.element(destructive));
    expect(style?.color, m3e.colorScheme.error);
    expect(style?.fontSize, m3e.typeScale.labelLarge.fontSize);
    expect(find.text('取消'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
  });

  testWidgets('文件名模板弹层：恢复默认在预览区，actions 只留取消 / 保存', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings = DownloadSettings(
      settings: DeviceSettings(preferences: prefs),
    );
    await settings.init();
    final cache = CacheService(
      settings: DeviceSettings(preferences: prefs),
      storage: MemoryCacheStorage(),
    );
    await pump(
      tester,
      const DownloadsAndCachePage(),
      configure: (scope) {
        scope.put<DownloadSettings>(settings);
        scope.put<CacheService>(cache);
      },
    );
    await tester.tap(find.byKey(const Key('downloadFilenameTemplateItem')));
    await tester.pumpAndSettle();

    final reset = find.byKey(const Key('downloadFilenameReset'));
    final cancel = find.text('取消');
    expect(reset, findsOneWidget);
    expect(find.text('恢复默认'), findsOneWidget);
    expect(cancel, findsOneWidget);
    expect(find.text('保存'), findsOneWidget);
    expect(
      tester.getTopLeft(reset).dy,
      lessThan(tester.getTopLeft(cancel).dy),
      reason: '恢复默认在正文预览区，不在底部 actions',
    );
  });

  testWidgets('本地数据页：加载中显示统计中并禁用动作，缓存区走设置行', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final cache = CacheService(
      settings: DeviceSettings(preferences: prefs),
      storage: MemoryCacheStorage(),
    );
    await pump(
      tester,
      TrackLocalDataPage(
        track: const Track(
          id: TrackId('wy', '1'),
          title: '晴天',
          artists: [Artist(name: '周杰伦')],
          origin: TrackOrigin.builtin,
          qualities: [
            AudioQuality(type: '320k'),
            AudioQuality(type: 'flac'),
          ],
        ),
      ),
      configure: (scope) {
        scope.put<CacheService>(cache);
        putCoverStore(scope);
      },
    );

    expect(find.byType(M3EListItem), findsNothing);
    expect(find.text('未下载'), findsNothing);
    expect(find.text('统计中…'), findsWidgets);
    final selectedQuality = find.byKey(const Key('localDataQuality_320k'));
    final otherQuality = find.byKey(const Key('localDataQuality_flac'));
    final selectedRow = tester.widget<SettingsTileRow>(selectedQuality);
    final otherRow = tester.widget<SettingsTileRow>(otherQuality);
    expect(selectedRow.selected, isTrue);
    expect(selectedRow.icon, isNull);
    expect(otherRow.selected, isFalse);
    expect(otherRow.icon, isNull);
    expect(
      find.descendant(
        of: selectedQuality,
        matching: find.byIcon(Icons.check_rounded),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: otherQuality,
        matching: find.byIcon(Icons.check_rounded),
      ),
      findsNothing,
    );
    expect(find.byIcon(Icons.radio_button_checked_rounded), findsNothing);
    expect(find.byIcon(Icons.radio_button_unchecked_rounded), findsNothing);
    for (final key in const [
      'localDataAudioStatus',
      'localDataLyricsPart',
      'localDataCoverPart',
      'localDataDownloadAudio',
      'localDataCache_audio',
      'localDataCache_lyrics',
      'localDataCache_artwork',
      'localDataCache_resolveUrl',
    ]) {
      expect(find.byKey(Key(key)), findsOneWidget, reason: key);
    }
    final download = tester.widget<SettingsNavTile>(
      find.byKey(const Key('localDataDownloadAudio')),
    );
    expect(download.onTap, isNull);
    final lyrics = tester.widget<SettingsNavTile>(
      find.byKey(const Key('localDataLyricsPart')),
    );
    expect(lyrics.onTap, isNull);
    final cacheAudio = find.byKey(const Key('localDataCache_audio'));
    final clearButton = find.descendant(
      of: cacheAudio,
      matching: find.byType(M3EIconButton),
    );
    expect(tester.widget<M3EIconButton>(clearButton).onPressed, isNull);
  });
}

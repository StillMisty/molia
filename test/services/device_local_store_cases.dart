import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:molia/app/bootstrap/runtime_providers.dart';
import 'package:molia/domain/models/app_release.dart';
import 'package:molia/providers/collection_mode.dart';
import 'package:molia/providers/theme_provider.dart';
import 'package:molia/services/haptics.dart';
import 'package:molia/services/update/update_preferences.dart';
import 'package:molia/services/window/tray_settings.dart';
import 'package:molia/services/window/window_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/provider_test_scope.dart';
import '../support/settings_test_support.dart';

/// 迁移到 DeviceSettings 的零散设备本地 store：默认值 / 键名 / 重载行为。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    HapticsService.enabledNotifier.value = HapticsService.defaultEnabled;
    WindowSettings.rememberBoundsNotifier.value =
        WindowSettings.defaultRememberBounds;
  });

  test('触感：默认开，写入落到 haptics_enabled，重载后保持', () async {
    await HapticsService.load();
    expect(HapticsService.enabled, isTrue);

    await HapticsService.setEnabled(false);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(HapticsService.keyEnabled), isFalse);

    HapticsService.enabledNotifier.value = true;
    await HapticsService.load();
    expect(HapticsService.enabled, isFalse);
  });

  test('窗口记忆：默认开，写入落到 window_remember_bounds', () async {
    await WindowSettings.load();
    expect(WindowSettings.rememberBounds, isTrue);

    await WindowSettings.setRememberBounds(false);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(WindowSettings.keyRememberBounds), isFalse);
  });

  test('托盘：默认关闭即最小化，写入后新实例读回', () async {
    final scope = ProviderTestScope();
    final tray = scope.container.read(traySettingsProvider.notifier);
    await tray.preferencesReady;
    expect(tray.closeToTray, isTrue);

    await tray.setCloseToTray(false);
    final reloadedScope = ProviderTestScope();
    final reloaded = reloadedScope.container.read(
      traySettingsProvider.notifier,
    );
    await reloaded.preferencesReady;
    expect(reloaded.closeToTray, isFalse);
  });

  test('更新偏好：渠道 / 镜像 / 待确认回执往返，缺 build 不算待确认', () async {
    final update = UpdatePreferences();
    await update.load();
    expect(update.checkOnStartup, isFalse);
    expect(update.channel, UpdateChannel.stable);

    await update.setCheckOnStartup(true);
    await update.setChannel(UpdateChannel.beta);
    await update.setManifestUrlOverride(' https://example.com ');
    await update.setDownloadPrefix(' https://cdn.example.com ');
    await update.markChecked(DateTime(2026, 1, 2, 3, 4, 5));
    await update.markPendingUpdate(version: '1.2.3', build: 45);

    final reloaded = UpdatePreferences();
    await reloaded.load();
    expect(reloaded.checkOnStartup, isTrue);
    expect(reloaded.anyAutoCheckEnabled, isTrue);
    expect(reloaded.channel, UpdateChannel.beta);
    expect(reloaded.manifestUrlOverride, 'https://example.com');
    expect(reloaded.downloadPrefix, 'https://cdn.example.com');
    expect(reloaded.lastCheckedAt, DateTime(2026, 1, 2, 3, 4, 5));
    expect(reloaded.pendingUpdate?.version, '1.2.3');
    expect(reloaded.pendingUpdate?.build, 45);

    await reloaded.clearPendingUpdate();
    final cleared = UpdatePreferences();
    await cleared.load();
    expect(cleared.pendingUpdate, isNull);

    // 只有 version 没有 build：按「没有待确认更新」处理，避免误报安装失败。
    SharedPreferences.setMockInitialValues({
      UpdatePreferences.keyPendingVersion: '9.9.9',
    });
    final partial = UpdatePreferences();
    await partial.load();
    expect(partial.pendingUpdate, isNull);
  });

  test('更新偏好：旧版单开关 / 每日键迁移成启动检查，写新键后不再回填旧值', () async {
    SharedPreferences.setMockInitialValues({
      UpdatePreferences.keyAutoCheck: true,
    });
    final migrated = UpdatePreferences();
    await migrated.load();
    expect(migrated.checkOnStartup, isTrue);

    await migrated.setCheckOnStartup(false);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(UpdatePreferences.keyCheckOnStartup), isFalse);
    expect(prefs.get(UpdatePreferences.legacyCheckDailyKey), isNull);

    // 旧「每日检查」开启也迁移为启动检查，并清掉旧键。
    SharedPreferences.setMockInitialValues({
      UpdatePreferences.legacyCheckDailyKey: true,
    });
    final dailyOnly = UpdatePreferences();
    await dailyOnly.load();
    expect(dailyOnly.checkOnStartup, isTrue);
    final dailyPrefs = await SharedPreferences.getInstance();
    expect(dailyPrefs.getBool(UpdatePreferences.keyCheckOnStartup), isTrue);
    expect(dailyPrefs.get(UpdatePreferences.legacyCheckDailyKey), isNull);

    // 新键显式关闭且旧单开关仍为 true：以新键为准。
    SharedPreferences.setMockInitialValues({
      UpdatePreferences.keyAutoCheck: true,
      UpdatePreferences.keyCheckOnStartup: false,
    });
    final disabled = UpdatePreferences();
    await disabled.load();
    expect(disabled.checkOnStartup, isFalse);
  });

  test('曲库浏览模式：默认专辑，未知值回退专辑', () async {
    final scope = ProviderTestScope();
    final store = scope.container.read(collectionModeProvider.notifier);
    await store.load();
    expect(
      scope.container.read(collectionModeProvider).mode,
      CollectionMode.albums,
    );

    await store.setMode(CollectionMode.artists);
    final reloadedScope = ProviderTestScope();
    final reloaded = reloadedScope.container.read(
      collectionModeProvider.notifier,
    );
    await reloaded.load();
    expect(
      reloadedScope.container.read(collectionModeProvider).mode,
      CollectionMode.artists,
    );

    SharedPreferences.setMockInitialValues({
      CollectionModeStore.prefsKey: 'future-layout',
    });
    final unknownScope = ProviderTestScope();
    final unknown = unknownScope.container.read(
      collectionModeProvider.notifier,
    );
    await unknown.load();
    expect(
      unknownScope.container.read(collectionModeProvider).mode,
      CollectionMode.albums,
    );
  });

  test('全局字体：写 app_font_family，null 回到系统默认并删除键', () async {
    ProviderContainer createContainer() {
      final container = ProviderContainer(
        overrides: [
          settingsRegistryProvider.overrideWithValue(testSettingsRegistry()),
        ],
      );
      addTearDown(container.dispose);
      return container;
    }

    final container = createContainer();
    final theme = container.read(themeProvider.notifier);
    await theme.preferencesReady;
    expect(container.read(themeProvider).appFontFamily, isNull);

    await theme.setAppFontFamily('Inter');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('app_font_family'), 'Inter');

    final reloadedContainer = createContainer();
    final reloaded = reloadedContainer.read(themeProvider.notifier);
    await reloaded.preferencesReady;
    expect(reloadedContainer.read(themeProvider).appFontFamily, 'Inter');

    await reloaded.setAppFontFamily(null);
    expect(prefs.containsKey('app_font_family'), isFalse);
  });

  test('主题：封面取色方案在 seed / 亮度不变时复用，变化后失效', () async {
    final scope = ProviderTestScope();
    final theme = scope.theme;
    await theme.preferencesReady;
    expect(scope.container.read(themeProvider).artworkColorScheme, isNull);

    theme.applyArtworkSeed(const Color(0xFF336699));
    final seeded = scope.container.read(themeProvider).artworkColorScheme;
    expect(seeded, isNotNull);
    expect(seeded!.brightness, Brightness.light);

    // 无关状态（全局字体）触发新快照，但复用同一份封面方案。
    await theme.setAppFontFamily('Inter');
    expect(
      identical(scope.container.read(themeProvider).artworkColorScheme, seeded),
      isTrue,
    );

    theme.applyArtworkSeed(const Color(0xFF996633));
    final reseeded = scope.container.read(themeProvider).artworkColorScheme;
    expect(identical(reseeded, seeded), isFalse);
    expect(reseeded!.brightness, Brightness.light);

    await theme.setThemeMode(ThemeMode.dark);
    final dark = scope.container.read(themeProvider).artworkColorScheme;
    expect(identical(dark, reseeded), isFalse);
    expect(dark!.brightness, Brightness.dark);

    theme.clearArtworkSeed();
    expect(scope.container.read(themeProvider).artworkColorScheme, isNull);

    theme.applyArtworkSeed(const Color(0xFF996633));
    final reapplied = scope.container.read(themeProvider).artworkColorScheme;
    expect(reapplied, isNotNull);
    expect(reapplied!.brightness, Brightness.dark);
  });
}

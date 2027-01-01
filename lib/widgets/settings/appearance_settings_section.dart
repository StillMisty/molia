import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../pages/font_cover_settings_page.dart';
import '../../providers/theme_provider.dart';
import '../../theme/scheme_builder.dart';
import '../../utils/color_hex.dart';
import '../app_color_picker.dart';
import 'settings_tiles.dart';

/// 设置首屏「外观」卡：主题模式 / 配色来源 / 自定义色 / 纯黑 / 跟随封面，
/// 以及「字体与默认封面」子页入口。
///
/// 纯黑只在可能进入深色模式时出现（跟随系统或深色）：强制浅色下它不生效，
/// 隐藏行但保留已存值，切回深色或系统时恢复显示。自定义色同理只在选择
/// 「自定义颜色」时展开。
class AppearanceSettingsSection extends ConsumerWidget {
  const AppearanceSettingsSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final theme = ref.watch(themeProvider);
    final themeMode = theme.themeMode;
    final baseColorSource = theme.baseColorSource;
    final systemColorSource = theme.systemBaseColorSource;
    final pureBlackEnabled = theme.pureBlackEnabled;
    final seedColor = theme.seedColor;
    return SettingsSectionCard(
      title: l10n.settingsAppearanceTitle,
      icon: Icons.palette_rounded,
      children: [
        SettingsChoiceRow<ThemeMode>(
          key: const Key('settingsThemeModeItem'),
          icon: Icons.brightness_6_rounded,
          title: l10n.settingsThemeMode,
          value: themeMode,
          options: [
            (ThemeMode.system, l10n.themeModeSystem),
            (ThemeMode.light, l10n.themeModeLight),
            (ThemeMode.dark, l10n.themeModeDark),
          ],
          onChanged: (mode) {
            // 传平台亮度：system 模式下立即按当前系统亮度生效。
            ref
                .read(themeProvider.notifier)
                .setThemeMode(
                  mode,
                  platformBrightness: MediaQuery.platformBrightnessOf(context),
                );
          },
        ),
        SettingsSelectRow<ColorBaseSource>(
          key: const Key('settingsBaseColorItem'),
          icon: Icons.palette_rounded,
          title: l10n.settingsBaseColor,
          subtitle: _baseColorSubtitle(
            l10n,
            baseColorSource,
            systemColorSource: systemColorSource,
            seedColor: seedColor,
          ),
          value: baseColorSource,
          options: [
            (ColorBaseSource.wallpaper, l10n.settingsBaseColorWallpaper),
            (ColorBaseSource.custom, l10n.settingsBaseColorCustom),
          ],
          // 壁纸图 / 强调色都不可用时壁纸项禁用（仍可显示为选中态，配色回退种子色）。
          optionEnabled: (source) =>
              source != ColorBaseSource.wallpaper ||
              systemColorSource != SystemBaseColorSource.unavailable,
          onChanged: (source) =>
              ref.read(themeProvider.notifier).setBaseColorSource(source),
        ),
        SettingsReveal(
          visible: baseColorSource == ColorBaseSource.custom,
          child: SettingsColorValueTile(
            key: const Key('settingsSeedColorItem'),
            icon: Icons.color_lens_rounded,
            title: l10n.settingsSeedColor,
            colorArgb: seedColor.toARGB32(),
            onTap: () => _pickSeedColor(context, ref),
          ),
        ),
        SettingsReveal(
          visible: themeMode != ThemeMode.light,
          child: SettingsSwitchTile(
            switchKey: const Key('settingsPureBlackSwitch'),
            icon: Icons.dark_mode_rounded,
            title: l10n.settingsPureBlack,
            subtitle: l10n.settingsPureBlackSubtitle,
            value: pureBlackEnabled,
            onChanged: (value) =>
                ref.read(themeProvider.notifier).setPureBlackEnabled(value),
          ),
        ),
        SettingsSwitchTile(
          switchKey: const Key('settingsFollowArtworkSwitch'),
          icon: Icons.album_rounded,
          title: l10n.settingsFollowArtwork,
          subtitle: l10n.settingsFollowArtworkSubtitle,
          value: theme.followArtworkEnabled,
          onChanged: (value) =>
              ref.read(themeProvider.notifier).setFollowArtworkEnabled(value),
        ),
        SettingsNavTile(
          key: const Key('settingsFontCoverItem'),
          icon: Icons.font_download_rounded,
          title: l10n.settingsFontCoverTitle,
          subtitle: l10n.settingsFontCoverSubtitle,
          onTap: () =>
              openSettingsSubPage(context, const FontCoverSettingsPage()),
        ),
      ],
    );
  }

  /// 配色来源副标题：壁纸档三态（壁纸 / 强调色 / 都不可用）或当前自定义色 hex。
  String _baseColorSubtitle(
    AppLocalizations l10n,
    ColorBaseSource source, {
    required SystemBaseColorSource systemColorSource,
    required Color seedColor,
  }) {
    if (source != ColorBaseSource.wallpaper) {
      return colorHexLabel(seedColor.toARGB32());
    }
    return switch (systemColorSource) {
      SystemBaseColorSource.wallpaper => l10n.settingsBaseColorWallpaperActive,
      SystemBaseColorSource.accent => l10n.settingsBaseColorAccentActive,
      SystemBaseColorSource.unavailable => l10n.settingsMonetUnavailable,
    };
  }

  /// 主题色：直接打开任意取色器（HSV + Hex）。
  Future<void> _pickSeedColor(BuildContext context, WidgetRef ref) async {
    final theme = ref.read(themeProvider);
    final picked = await showAppColorPicker(
      context,
      initialColor: theme.seedColor.toARGB32(),
    );
    if (picked == null) return;
    await ref.read(themeProvider.notifier).setSeedColor(Color(picked));
  }
}

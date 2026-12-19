import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../providers/theme_provider.dart';
import '../widgets/cover_picker_sheet.dart';
import '../widgets/font_picker_sheet.dart';
import '../widgets/settings/settings_subpage.dart';
import '../widgets/settings/settings_tiles.dart';
import '../widgets/track_artwork.dart';

/// 「字体与默认封面」子页：应用字体选择 + 全局默认封面。
///
/// 两者都是保留的自定义能力，低频设置从首屏下沉到外观子页；默认封面只
/// 作用于没有封面 / 远端加载失败的展示，不参与取色、下载与标签。
class FontCoverSettingsPage extends ConsumerWidget {
  const FontCoverSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final m3e = M3ETheme.of(context);
    final appFontFamily = ref.watch(
      themeProvider.select((theme) => theme.appFontFamily),
    );
    return SettingsSubPage(
      title: l10n.settingsFontCoverTitle,
      children: [
        SettingsSectionCard(
          children: [
            SettingsNavTile(
              key: const Key('settingsAppFontItem'),
              icon: Icons.text_fields_rounded,
              title: l10n.settingsAppFont,
              subtitle: appFontFamily ?? l10n.fontSystemDefault,
              trailing: Text(
                'Aa',
                style: m3e.typeScale.titleMedium.copyWith(
                  fontFamily: appFontFamily,
                  color: m3e.colorScheme.onSurfaceVariant,
                ),
              ),
              onTap: () =>
                  _showAppFontPicker(context, ref, l10n, appFontFamily),
            ),
            CoverChangeBuilder(
              builder: (context, _) => SettingsNavTile(
                key: const Key('settingsDefaultCoverItem'),
                icon: Icons.image_rounded,
                title: l10n.coverDefaultTitle,
                subtitle: l10n.coverDefaultSubtitle,
                trailing: TrackArtwork(
                  listenForChanges: false,
                  size: 40,
                  borderRadius: M3EShapes.radiusMedium,
                  memCacheWidth: (40 * MediaQuery.devicePixelRatioOf(context))
                      .round(),
                  fallbackIconSize: 20,
                ),
                onTap: () => unawaited(
                  showCoverPickerSheet(
                    context,
                    fileNameBase: l10n.coverDefaultTitle,
                  ),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// 全局应用字体选择：来自设备已装字体（枚举见 SystemFontsService），
  /// null 表示系统默认；选择后经 ThemeProvider 立即重建全局主题。
  Future<void> _showAppFontPicker(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
    String? current,
  ) async {
    final theme = ref.read(themeProvider.notifier);
    final choice = await showFontPickerSheet(
      context,
      title: l10n.settingsAppFont,
      selected: current == null
          ? const FontChoice.system()
          : FontChoice.family(current),
    );
    if (choice == null || choice.inherit) return;
    await theme.setAppFontFamily(choice.family);
  }
}

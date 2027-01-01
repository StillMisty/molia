import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../pages/ai_dj_page.dart';
import '../../pages/sources_page.dart';
import '../../services/data_saver_service.dart';
import '../../providers/app_providers.dart';
import '../labels/data_saver_subtitle.dart';
import '../labels/source_quality_label.dart';
import 'settings_section_availability.dart';
import 'settings_tiles.dart';

/// 设置首屏「音源与在线服务」卡：音源管理 / 默认音质 / 自动换源 / 省流 /
/// AI 推歌。听歌记录（Last.fm / ListenBrainz）归「数据与同步」卡。
///
/// 省流开启时原地展开音质上限与封面省流；副标题保留当前网络状态，让
/// 「仅在移动数据生效」对用户透明。默认音质选项随渠道动态变化，走
/// 「标题 + 当前值」单选弹层。
class NetworkSettingsSection extends ConsumerWidget {
  const NetworkSettingsSection({super.key, required this.availability});

  final SettingsSectionAvailability availability;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final dataSaver = availability.dataSaver;
    final sourceSwapSettings = availability.sourceSwap;
    final sources = availability.sources;
    return SettingsSectionCard(
      title: l10n.settingsNetworkSourcesTitle,
      icon: Icons.cloud_rounded,
      children: [
        SettingsNavTile(
          key: const Key('settingsSourcesItem'),
          icon: Icons.library_music_rounded,
          title: l10n.sourcesTitle,
          subtitle: l10n.settingsSourcesItemSubtitle,
          onTap: () => openSettingsSubPage(context, const SourcesPage()),
        ),
        // 音源默认音质：设置页唯一入口。
        if (sources != null)
          Consumer(
            builder: (context, ref, _) {
              final quality = ref.watch(
                sourcesProvider.select((state) => state.preferredQuality),
              );
              return SettingsSelectRow<String>(
                key: const Key('settingsDefaultQualityItem'),
                icon: Icons.high_quality_rounded,
                title: l10n.sourcesDefaultQuality,
                subtitle: l10n.sourcesQualityHint,
                value: quality,
                options: [
                  for (final option in sources.qualityOptions)
                    (option.value, sourceQualityLabel(l10n, option.value)),
                ],
                onChanged: sources.setPreferredQuality,
              );
            },
          ),
        // 自动换源：播放失败后的跨源找回（手动换源不受此开关控制）。
        if (sourceSwapSettings != null)
          Consumer(
            builder: (context, ref, _) {
              final autoEnabled = ref.watch(
                maybeSourceSwapSettingsProvider.select(
                  (settings) => settings?.autoEnabled ?? false,
                ),
              );
              return SettingsSwitchTile(
                switchKey: const Key('settingsAutoSourceSwapSwitch'),
                icon: Icons.swap_horiz_rounded,
                title: l10n.settingsAutoSourceSwap,
                subtitle: l10n.settingsAutoSourceSwapSubtitle,
                value: autoEnabled,
                onChanged: (value) => ref
                    .read(sourceSwapSettingsControllerProvider)
                    ?.setAutoEnabled(value),
              );
            },
          ),
        // 省流模式：开启时原地展开音质上限与封面省流。
        if (dataSaver != null) ...[
          SettingsSwitchTile(
            switchKey: const Key('settingsDataSaverSwitch'),
            icon: Icons.data_saver_on_rounded,
            title: l10n.settingsDataSaverTitle,
            subtitle: dataSaverSubtitle(
              l10n,
              enabled: dataSaver.enabled,
              detectionAvailable: dataSaver.detectionAvailable,
              onCellular: dataSaver.onCellular,
            ),
            value: dataSaver.enabled,
            onChanged: (value) =>
                ref.read(dataSaverServiceControllerProvider)?.setEnabled(value),
          ),
          SettingsReveal(
            visible: dataSaver.enabled,
            child: SettingsChoiceRow<String>(
              key: const Key('settingsDataSaverQualityItem'),
              icon: Icons.graphic_eq_rounded,
              title: l10n.settingsDataSaverQuality,
              subtitle: l10n.settingsDataSaverQualitySubtitle,
              value: dataSaver.qualityCap,
              options: [
                for (final option in DataSaverService.qualityOptions)
                  (option, sourceQualityLabel(l10n, option)),
              ],
              onChanged: (value) => ref
                  .read(dataSaverServiceControllerProvider)
                  ?.setQualityCap(value),
            ),
          ),
          SettingsReveal(
            visible: dataSaver.enabled,
            child: SettingsSwitchTile(
              switchKey: const Key('settingsDataSaverCoversSwitch'),
              icon: Icons.image_rounded,
              title: l10n.settingsDataSaverCovers,
              subtitle: l10n.settingsDataSaverCoversSubtitle,
              value: dataSaver.coversSaverEnabled,
              onChanged: (value) => ref
                  .read(dataSaverServiceControllerProvider)
                  ?.setCoversSaverEnabled(value),
            ),
          ),
        ],
        // AI 推歌：配置与开启入口（模式生效后推荐流出在发现页）。
        SettingsNavTile(
          key: const Key('settingsAiDjItem'),
          icon: Icons.auto_awesome_rounded,
          title: l10n.aiDjTitle,
          subtitle: l10n.aiDjSettingsSubtitle,
          onTap: () => openSettingsSubPage(context, const AiDjPage()),
        ),
      ],
    );
  }
}

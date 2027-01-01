import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../domain/models/play_mode.dart';
import '../../l10n/app_localizations.dart';
import '../../pages/playback_details_page.dart';
import '../../providers/app_providers.dart';
import 'settings_section_availability.dart';
import 'settings_tiles.dart';

/// 设置首屏「播放」卡：默认播放模式 / 启动恢复 / 与其他应用同时播放 /
/// 播放细节子页入口。
///
/// 默认播放模式有 4 项，走「标题 + 当前值」单选弹层；淡入淡出等低频播放
/// 细节收进子页。
class PlaybackSettingsSection extends ConsumerWidget {
  const PlaybackSettingsSection({super.key, required this.availability});

  final SettingsSectionAvailability availability;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    return SettingsSectionCard(
      title: l10n.settingsPlaybackTitle,
      icon: Icons.play_circle_rounded,
      children: [
        Consumer(
          builder: (context, ref, _) {
            final defaultPlayMode = ref.watch(
              playbackProvider.select((provider) => provider.defaultPlayMode),
            );
            return SettingsSelectRow<PlayMode>(
              key: const Key('settingsDefaultPlayModeItem'),
              icon: Icons.play_circle_outline_rounded,
              title: l10n.settingsDefaultPlayMode,
              // 「默认」= 新播放会话的初始模式，不打断当前播放。
              subtitle: l10n.settingsDefaultPlayModeSubtitle,
              value: defaultPlayMode,
              options: [
                (PlayMode.listLoop, l10n.playModeListLoop),
                (PlayMode.sequential, l10n.playModeSequential),
                (PlayMode.singleRepeat, l10n.playModeSingleRepeat),
                (PlayMode.shuffle, l10n.playModeShuffle),
              ],
              onChanged: (mode) =>
                  ref.read(playbackControllerProvider).setDefaultPlayMode(mode),
            );
          },
        ),
        Consumer(
          builder: (context, ref, _) {
            final restoreSession = ref.watch(
              playbackProvider.select(
                (provider) => provider.restoreSessionEnabled,
              ),
            );
            return SettingsSwitchTile(
              switchKey: const Key('settingsRestoreSessionSwitch'),
              icon: Icons.restore_rounded,
              title: l10n.settingsRestoreSessionTitle,
              subtitle: l10n.settingsRestoreSessionSubtitle,
              value: restoreSession,
              onChanged: (value) => ref
                  .read(playbackControllerProvider)
                  .setRestoreSessionEnabled(value),
            );
          },
        ),
        // 其他应用播放声音时是否继续播放：桌面没有音频焦点实现，不显示。
        if (availability.audioFocusRowVisible)
          Consumer(
            builder: (context, ref, _) {
              final playWithOtherApps = ref.watch(
                maybeAudioFocusSettingsProvider.select(
                  (enabled) => enabled ?? false,
                ),
              );
              return SettingsSwitchTile(
                switchKey: const Key('settingsPlayWithOtherAppsSwitch'),
                icon: Icons.multitrack_audio_rounded,
                title: l10n.settingsPlayWithOtherApps,
                subtitle: l10n.settingsPlayWithOtherAppsSubtitle,
                value: playWithOtherApps,
                onChanged: availability.audioFocus!.setPlayWithOtherApps,
              );
            },
          ),
        SettingsNavTile(
          key: const Key('settingsPlaybackDetailsItem'),
          icon: Icons.tune_rounded,
          title: l10n.settingsPlaybackDetailsTitle,
          subtitle: l10n.settingsPlaybackDetailsSubtitle,
          onTap: () =>
              openSettingsSubPage(context, const PlaybackDetailsPage()),
        ),
      ],
    );
  }
}

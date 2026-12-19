import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../domain/models/playback_feel.dart';
import '../../l10n/app_localizations.dart';
import '../../providers/app_providers.dart';
import '../../providers/nav_provider.dart';
import 'settings_tiles.dart';

/// 播放细节：淡入淡出档位 + 少放最近听过的歌 + 从其它一级页进入播放页时
/// 是否固定歌词。
///
/// 独立挂载在「播放细节」子页里；淡入淡出有 4 档，走「标题 + 当前值」单选
/// 弹层。前两项是设备本地值，不随同步；歌词偏好跟人走（由 [NavProvider]
/// 持有）。
class PlaybackDetailsSection extends ConsumerWidget {
  const PlaybackDetailsSection({super.key, this.showTitle = true});

  /// 子页已有顶栏标题时关掉卡内标题，避免同一句话出现两次。
  final bool showTitle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    return SettingsSectionCard(
      title: showTitle ? l10n.settingsPlaybackDetailsTitle : null,
      children: [
        Consumer(
          builder: (context, ref, _) {
            final preset = ref.watch(
              playbackProvider.select((provider) => provider.fadePreset),
            );
            return SettingsSelectRow<PlaybackFadePreset>(
              key: const Key('settingsFadeItem'),
              icon: Icons.volume_up_rounded,
              title: l10n.settingsFadeTitle,
              subtitle: l10n.settingsFadeSubtitle,
              value: preset,
              options: [
                (PlaybackFadePreset.off, l10n.settingsFadeOff),
                (PlaybackFadePreset.ms150, l10n.settingsFade150),
                (PlaybackFadePreset.ms200, l10n.settingsFade200),
                (PlaybackFadePreset.ms300, l10n.settingsFade300),
              ],
              onChanged: (value) =>
                  ref.read(playbackControllerProvider).setFadePreset(value),
            );
          },
        ),
        Consumer(
          builder: (context, ref, _) {
            final enabled = ref.watch(
              playbackProvider.select(
                (provider) => provider.smartShuffleEnabled,
              ),
            );
            return SettingsSwitchTile(
              switchKey: const Key('settingsSmartShuffleSwitch'),
              icon: Icons.shuffle_rounded,
              title: l10n.settingsSmartShuffleTitle,
              subtitle: l10n.settingsSmartShuffleSubtitle,
              value: enabled,
              onChanged: (value) => ref
                  .read(playbackControllerProvider)
                  .setSmartShuffleEnabled(value),
            );
          },
        ),
        Consumer(
          builder: (context, ref, _) {
            final enabled = ref.watch(
              navProvider.select((provider) => provider.showLyricsOnEnter),
            );
            return SettingsSwitchTile(
              switchKey: const Key('settingsReturnToPlayerLyricsSwitch'),
              icon: Icons.lyrics_rounded,
              title: l10n.settingsReturnToPlayerLyricsTitle,
              subtitle: l10n.settingsReturnToPlayerLyricsSubtitle,
              value: enabled,
              onChanged: (value) =>
                  ref.read(navProvider.notifier).setShowLyricsOnEnter(value),
            );
          },
        ),
      ],
    );
  }
}

import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../widgets/settings/playback_details_section.dart';
import '../widgets/settings/settings_subpage.dart';

/// 「播放细节」子页：淡入淡出 / 少放最近听过的 / 回到播放页时显示歌词。
class PlaybackDetailsPage extends StatelessWidget {
  const PlaybackDetailsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return SettingsSubPage(
      title: l10n.settingsPlaybackDetailsTitle,
      children: const [PlaybackDetailsSection(showTitle: false)],
    );
  }
}

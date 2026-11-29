import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../domain/models/source_script.dart' show SourceUpdatePolicy;
import '../../l10n/app_localizations.dart';
import '../../providers/sources_provider.dart';
import '../settings/settings_tiles.dart';

/// 音源管理页的「自动更新」卡片：检查频率 / 后台静默更新 / 第三方风险说明。
///
/// 与应用更新完全分开：这里只管 LX 脚本，频率为「不检查」时静默开关置灰，
/// 但保留用户已选的值，重新启用检查后恢复。
class SourcesUpdateSection extends StatelessWidget {
  const SourcesUpdateSection({
    super.key,
    required this.l10n,
    required this.state,
    required this.controller,
  });

  final AppLocalizations l10n;
  final SourcesState state;
  final SourcesProvider controller;

  @override
  Widget build(BuildContext context) {
    final checksEnabled = state.sourceUpdatePolicy != SourceUpdatePolicy.never;
    return SettingsSectionCard(
      title: l10n.sourcesAutoUpdateSection,
      // 只有真的开启静默更新时才说明风险：常驻会让人误以为新脚本一定
      // 会直接运行。
      footer: checksEnabled && state.sourceUpdateSilent
          ? SettingsSectionHint(text: l10n.sourcesAutoUpdateSilentHint)
          : null,
      children: [
        SettingsChoiceRow<SourceUpdatePolicy>(
          key: const Key('sourcesAutoUpdatePolicy'),
          icon: Icons.schedule_rounded,
          title: l10n.sourcesAutoUpdatePolicyTitle,
          subtitle: l10n.sourcesAutoUpdatePolicySubtitle,
          value: state.sourceUpdatePolicy,
          options: [
            (SourceUpdatePolicy.startup, l10n.sourcesAutoUpdatePolicyStartup),
            (SourceUpdatePolicy.daily, l10n.sourcesAutoUpdatePolicyDaily),
            (SourceUpdatePolicy.never, l10n.sourcesAutoUpdatePolicyNever),
          ],
          onChanged: (value) =>
              unawaited(controller.setSourceUpdatePolicy(value)),
        ),
        SettingsSwitchTile(
          switchKey: const Key('sourcesAutoUpdateSilentSwitch'),
          icon: Icons.bolt_rounded,
          title: l10n.sourcesAutoUpdateSilentTitle,
          subtitle: l10n.sourcesAutoUpdateSilentSubtitle,
          value: state.sourceUpdateSilent,
          enabled: checksEnabled,
          onChanged: (value) =>
              unawaited(controller.setSourceUpdateSilent(value)),
        ),
      ],
    );
  }
}

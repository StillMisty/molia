/// AI 推歌页顶部状态区：总开关 + 当前状态 + 队列摘要 + 合并后的唯一提示。
///
/// 失败 / 自动补歌暂停 / 自动补歌失败只渲染一条状态提示（按优先级取一条），
/// 不再在页面上叠三段相似的红字行。
library;

import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../domain/models/ai_dj.dart';
import '../l10n/app_localizations.dart';
import '../providers/ai_dj_provider.dart';
import '../theme/m3e_context.dart';
import '../services/haptics.dart';
import 'ai_dj_shared.dart';
import 'app_inline_notice.dart';
import 'settings/settings_tiles.dart';

class AiDjStatusSection extends StatelessWidget {
  const AiDjStatusSection({
    super.key,
    required this.state,
    required this.busy,
    required this.onToggle,
    required this.onRetry,
    required this.onResumeAutoFeed,
  });

  final AiDjState state;
  final bool busy;
  final ValueChanged<bool> onToggle;
  final VoidCallback onRetry;
  final VoidCallback onResumeAutoFeed;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final scheme = Theme.of(context).colorScheme;
    final statusText = switch (state.status) {
      AiDjStatus.off =>
        state.enabled ? l10n.aiDjStatusIdle : l10n.aiDjStatusOff,
      AiDjStatus.preparing => l10n.aiDjStatusPreparing,
      AiDjStatus.playing => l10n.aiDjStatusPlaying,
      AiDjStatus.error => l10n.aiDjStatusError,
    };
    final notice = _notice(context, l10n);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSectionCard(
          footer: state.enabled && state.queuedCount > 0
              ? Padding(
                  padding: const EdgeInsets.only(left: 12),
                  child: SettingsSectionHint(
                    text: l10n.aiDjQueued(state.queuedCount),
                  ),
                )
              : null,
          children: [
            SettingsTileRow(
              // 开关行整体不可点：交互只走右侧 Switch，避免误触开启/关闭。
              icon: Icons.auto_awesome_rounded,
              title: l10n.aiDjToggle,
              subtitle: l10n.aiDjToggleSubtitle,
              onPressed: null,
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    statusText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.typeScale.labelMedium.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(width: 4),
                  M3ESwitch(
                    key: const Key('aiDjModeSwitch'),
                    value: state.enabled,
                    onChanged: busy
                        ? null
                        : (value) {
                            HapticsService.lightImpact();
                            onToggle(value);
                          },
                  ),
                ],
              ),
            ),
          ],
        ),
        if (notice != null) ...[
          const SizedBox(height: kSettingsSmallSpacing),
          notice,
        ],
      ],
    );
  }

  /// 只保留最高优先级的一条提示：显式错误 → 自动补歌暂停 → 自动补歌失败。
  Widget? _notice(BuildContext context, AppLocalizations l10n) {
    final lastError = state.lastError;
    if (lastError != null) {
      return AppInlineNotice(
        key: const Key('aiDjLastError'),
        tone: AppInlineNoticeTone.error,
        message: aiDjFailureText(l10n, lastError),
        action: M3EButton.text(
          key: const Key('aiDjRetryButton'),
          onPressed: state.isBusy
              ? null
              : () {
                  HapticsService.lightImpact();
                  onRetry();
                },
          child: Text(l10n.aiDjRetry),
        ),
      );
    }
    if (state.autoFeedHalted) {
      return AppInlineNotice(
        key: const Key('aiDjAutoFeedHalted'),
        tone: AppInlineNoticeTone.warning,
        message: l10n.aiDjAutoFeedHalted(state.autoFeedFailures),
        action: M3EButton.text(
          key: const Key('aiDjAutoFeedResumeButton'),
          onPressed: () {
            HapticsService.lightImpact();
            onResumeAutoFeed();
          },
          child: Text(l10n.aiDjAutoFeedResume),
        ),
      );
    }
    if (state.autoFeedError != null) {
      return AppInlineNotice(
        key: const Key('aiDjAutoFeedError'),
        tone: AppInlineNoticeTone.warning,
        message: l10n.aiDjAutoFeedFailed,
      );
    }
    return null;
  }
}

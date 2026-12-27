import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../providers/diagnostics_provider.dart';
import '../app_card.dart';
import '../app_inline_notice.dart';
import '../app_section_header.dart';
import '../settings/status_row.dart';
import '../settings/tiles/settings_tiles_support.dart';
import 'diagnostics_labels.dart';

/// 状态摘要：一句结论 + 最近检查 / 上次异常退出 + 唯一主按钮。
class DiagnosticsSummaryCard extends StatelessWidget {
  const DiagnosticsSummaryCard({
    super.key,
    required this.provider,
    required this.onStart,
    required this.onStop,
    required this.onOpenLogs,
  });

  final DiagnosticsProvider provider;
  final VoidCallback onStart;
  final VoidCallback onStop;
  final VoidCallback onOpenLogs;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return ValueListenableBuilder<DiagnosticsChecksState>(
      valueListenable: provider.checkResults,
      builder: (context, checks, _) {
        return ValueListenableBuilder<DiagnosticsSummary>(
          valueListenable: provider.summary,
          builder: (context, summary, _) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                AppSectionHeader(
                  title: l10n.diagnosticsSummarySection,
                  role: AppSectionHeaderRole.settings,
                ),
                AppCard(
                  role: AppCardRole.primary,
                  padding: AppCardPadding.standard,
                  child: _content(context, l10n, summary, checks),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Widget _content(
    BuildContext context,
    AppLocalizations l10n,
    DiagnosticsSummary summary,
    DiagnosticsChecksState checks,
  ) {
    final m3e = M3ETheme.of(context);
    final scheme = m3e.colorScheme;
    final status = _statusStyle(summary.tone);
    final title = switch (summary.tone) {
      DiagnosticsSummaryTone.notChecked => l10n.diagnosticsSummaryNotChecked,
      DiagnosticsSummaryTone.running => l10n.diagnosticsSummaryRunning,
      DiagnosticsSummaryTone.ok => l10n.diagnosticsSummaryOk,
      DiagnosticsSummaryTone.failed => l10n.diagnosticsSummaryFailed(
        summary.failedCount,
      ),
      DiagnosticsSummaryTone.warning => l10n.diagnosticsSummaryWarning(
        summary.warningCount,
      ),
      DiagnosticsSummaryTone.stopped => l10n.diagnosticsSummaryStopped,
    };
    final hint = summary.allSkipped
        ? l10n.diagnosticsSummaryAllSkippedHint
        : switch (summary.tone) {
            DiagnosticsSummaryTone.notChecked =>
              l10n.diagnosticsSummaryNotCheckedHint,
            DiagnosticsSummaryTone.running => l10n.diagnosticsCheckingHint,
            DiagnosticsSummaryTone.ok => l10n.diagnosticsSummaryOkHint,
            DiagnosticsSummaryTone.failed => l10n.diagnosticsSummaryFailedHint,
            DiagnosticsSummaryTone.warning =>
              l10n.diagnosticsSummaryWarningHint,
            DiagnosticsSummaryTone.stopped =>
              l10n.diagnosticsSummaryStoppedHint,
          };
    final running = summary.tone == DiagnosticsSummaryTone.running;
    final canAct = running || checks.canStart;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SettingsStatusHeader(
          icon: status.icon,
          tone: status.tone,
          title: title,
          subtitle: hint,
          liveRegion: running,
        ),
        if (summary.lastCheckedAt != null) ...[
          const SizedBox(height: 10),
          Text(
            l10n.diagnosticsCheckedAt(
              diagnosticShortTime(summary.lastCheckedAt!),
            ),
            style: m3e.typeScale.bodySmall.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
        if (summary.previousAbnormalExit && summary.previousExitAt != null) ...[
          const SizedBox(height: 8),
          AppInlineNotice(
            tone: AppInlineNoticeTone.warning,
            icon: Icons.warning_amber_rounded,
            message: l10n.diagnosticsAbnormalExitTime(
              diagnosticShortTime(summary.previousExitAt!),
            ),
            action: M3EChip(
              key: const Key('diagnosticsSummaryOpenLogs'),
              type: M3EChipType.assist,
              label: l10n.diagnosticsLogView,
              onPressed: onOpenLogs,
            ),
          ),
        ],
        const SizedBox(height: 14),
        SizedBox(
          width: double.infinity,
          child: M3EButton.filled(
            key: const Key('diagnosticsPrimaryAction'),
            enabled: canAct,
            semanticLabel: running
                ? l10n.diagnosticsPrimaryStop
                : l10n.diagnosticsPrimaryStart,
            onPressed: running ? onStop : (checks.canStart ? onStart : null),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (running) ...[
                  M3EProgressIndicator.circular(size: 16, strokeWidth: 2),
                  const SizedBox(width: 8),
                ],
                Semantics(
                  liveRegion: running,
                  child: Text(
                    running
                        ? l10n.diagnosticsPrimaryRunning
                        : l10n.diagnosticsPrimaryStart,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  _ToneStyle _statusStyle(DiagnosticsSummaryTone tone) {
    return switch (tone) {
      DiagnosticsSummaryTone.notChecked => const _ToneStyle(
        Icons.info_outline_rounded,
        SettingsInfoTone.muted,
      ),
      DiagnosticsSummaryTone.running => const _ToneStyle(
        Icons.sync_rounded,
        SettingsInfoTone.neutral,
      ),
      DiagnosticsSummaryTone.ok => const _ToneStyle(
        Icons.check_circle_outline_rounded,
        SettingsInfoTone.success,
      ),
      DiagnosticsSummaryTone.warning => const _ToneStyle(
        Icons.warning_amber_rounded,
        SettingsInfoTone.warning,
      ),
      DiagnosticsSummaryTone.failed => const _ToneStyle(
        Icons.error_outline_rounded,
        SettingsInfoTone.error,
      ),
      DiagnosticsSummaryTone.stopped => const _ToneStyle(
        Icons.stop_circle_rounded,
        SettingsInfoTone.muted,
      ),
    };
  }
}

class _ToneStyle {
  const _ToneStyle(this.icon, this.tone);

  final IconData icon;
  final SettingsInfoTone tone;
}

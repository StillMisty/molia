import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../../domain/models/diagnostics.dart';
import '../../l10n/app_localizations.dart';
import '../../providers/diagnostics_provider.dart';
import '../card_list_surface.dart';
import '../settings/settings_tiles.dart';
import 'diagnostics_labels.dart';

/// 首屏「需要处理」：只列失败 / 警告检查与未重复的最近问题，合并同渠道同
/// 原因；每条一行，点开只读详情。正常 / 跳过项与最近问题空态都不占首屏，
/// 统一收进「查看全部检查结果」。
class DiagnosticsAttentionSection extends StatelessWidget {
  const DiagnosticsAttentionSection({
    super.key,
    required this.provider,
    required this.onOpenItem,
    required this.onOpenAllChecks,
  });

  final DiagnosticsProvider provider;
  final ValueChanged<DiagnosticAttentionItem> onOpenItem;
  final VoidCallback onOpenAllChecks;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return ValueListenableBuilder<DiagnosticsChecksState>(
      valueListenable: provider.checkResults,
      builder: (context, checks, _) {
        return ValueListenableBuilder<List<DiagnosticIssueGroup>>(
          valueListenable: provider.issueGroups,
          builder: (context, groups, _) {
            final items = buildDiagnosticAttentionItems(checks.results, groups);
            return SettingsSectionCard(
              title: l10n.diagnosticsNeedsAttentionSection,
              children: [
                if (items.isEmpty)
                  SettingsInfoTile(
                    key: const Key('diagnosticsNoAttention'),
                    icon: _emptyIcon(checks),
                    tone: _emptyTone(checks),
                    title: _emptyTitle(l10n, checks),
                    subtitle: '',
                  )
                else
                  for (final item in items)
                    _AttentionRow(
                      key: ValueKey('diagnosticsAttentionRow-${item.key}'),
                      item: item,
                      onTap: () => onOpenItem(item),
                    ),
                SettingsNavTile(
                  key: const Key('diagnosticsAllChecksItem'),
                  icon: Icons.fact_check_rounded,
                  title: l10n.diagnosticsAllChecksTitle,
                  subtitle: l10n.diagnosticsAllChecksSubtitle,
                  onTap: onOpenAllChecks,
                ),
              ],
            );
          },
        );
      },
    );
  }

  SettingsInfoTone _emptyTone(DiagnosticsChecksState checks) {
    if (checks.running) return SettingsInfoTone.neutral;
    final run = checks.run;
    if (run == null || run.cancelled) return SettingsInfoTone.muted;
    final results = checks.results;
    if (results.isEmpty ||
        results.every(
          (result) => result.status == DiagnosticCheckStatus.skipped,
        )) {
      return SettingsInfoTone.muted;
    }
    return SettingsInfoTone.success;
  }

  IconData _emptyIcon(DiagnosticsChecksState checks) {
    if (checks.running) return Icons.hourglass_top_rounded;
    final run = checks.run;
    if (run == null) return Icons.info_outline_rounded;
    if (run.cancelled) return Icons.stop_circle_rounded;
    final results = checks.results;
    if (results.isEmpty ||
        results.every(
          (result) => result.status == DiagnosticCheckStatus.skipped,
        )) {
      return Icons.info_outline_rounded;
    }
    return Icons.check_circle_outline_rounded;
  }

  String _emptyTitle(AppLocalizations l10n, DiagnosticsChecksState checks) {
    if (checks.running) return l10n.diagnosticsSummaryRunning;
    final run = checks.run;
    if (run == null) return l10n.diagnosticsSummaryNotChecked;
    if (run.cancelled) return l10n.diagnosticsSummaryStopped;
    final results = checks.results;
    // 全部跳过（或本轮没有任何结果）与摘要卡一致回到「还没有检查」语义，
    // 不能给「一切正常」结论。
    if (results.isEmpty ||
        results.every(
          (result) => result.status == DiagnosticCheckStatus.skipped,
        )) {
      return l10n.diagnosticsSummaryNotChecked;
    }
    return l10n.diagnosticsSummaryOk;
  }
}

class _AttentionRow extends StatelessWidget {
  const _AttentionRow({super.key, required this.item, required this.onTap});

  final DiagnosticAttentionItem item;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final m3e = M3ETheme.of(context);
    final check = item.check;
    final issue = item.issue;
    final title = check != null
        ? diagnosticCheckRowTitle(l10n, check)
        : '${issue!.channelDisplayName} · '
              '${diagnosticFailureReason(l10n, issue.kind)}';
    final detailParts = <String>[
      if (check != null && issue != null)
        diagnosticFailureReason(l10n, issue.kind)
      else if (check != null)
        diagnosticCheckRowDetail(l10n, check),
      if (issue != null) ...[
        l10n.diagnosticsIssueOccurrences(issue.count),
        l10n.diagnosticsIssueLastAt(diagnosticShortTime(issue.lastAt)),
      ],
    ];
    final detail = detailParts.join(' · ');
    final icon = check != null
        ? diagnosticStatusIcon(check.status)
        : Icons.error_outline_rounded;
    final iconColor = check != null
        ? diagnosticStatusColor(context, check.status)
        : m3e.colorScheme.error;
    return CardListSurface(
      position: SettingsRowPosition.of(context),
      padding: kSettingsRowPadding,
      onPressed: onTap,
      semanticLabel: '$title, $detail, ${l10n.diagnosticsOpenDetails}',
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(icon, size: 20, color: iconColor),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: m3e.typeScale.bodyLarge,
                ),
                if (detail.isNotEmpty)
                  Text(
                    detail,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: m3e.typeScale.bodySmall.copyWith(
                      color: m3e.colorScheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
          Icon(
            Icons.chevron_right_rounded,
            size: kSettingsTileActionSize,
            color: m3e.colorScheme.onSurfaceVariant,
          ),
        ],
      ),
    );
  }
}

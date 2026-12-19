import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../domain/models/diagnostics.dart';
import '../l10n/app_localizations.dart';
import '../providers/app_providers.dart';
import '../providers/diagnostics/diagnostics_view_models.dart';
import '../providers/diagnostics_provider.dart';
import '../widgets/card_list_surface.dart';
import '../widgets/diagnostics/diagnostics_attention_detail.dart';
import '../widgets/diagnostics/diagnostics_labels.dart';
import '../widgets/empty_state.dart';
import '../widgets/settings/settings_subpage.dart';
import '../widgets/settings/settings_tiles.dart';
import 'diagnostics_routes.dart';

/// 全部检查结果子页：按五域分组只读列出所有结果（含正常 / 跳过），每行可
/// 打开只读详情。不在进入时跑检查或读日志。
class DiagnosticsChecksPage extends ConsumerWidget {
  const DiagnosticsChecksPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final provider = ref.read(diagnosticsPageControllerProvider);
    return ValueListenableBuilder<DiagnosticsChecksState>(
      valueListenable: provider.checkResults,
      builder: (context, checks, _) {
        final groups = buildDiagnosticCheckGroups(checks.results);
        return SettingsSubPage.body(
          title: l10n.diagnosticsAllChecksTitle,
          body: groups.isEmpty
              ? SettingsSubPageList(
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 32),
                      child: EmptyState(
                        icon: checks.running
                            ? Icons.hourglass_top_rounded
                            : Icons.fact_check_rounded,
                        message: checks.running
                            ? l10n.diagnosticsSummaryRunning
                            : l10n.diagnosticsCheckResultsEmpty,
                        hint: checks.running
                            ? l10n.diagnosticsCheckingHint
                            : l10n.diagnosticsCheckResultsEmptyHint,
                      ),
                    ),
                  ],
                )
              : SettingsSubPageList(
                  children: [
                    for (final (index, group) in groups.indexed) ...[
                      if (index > 0)
                        const SizedBox(height: kSettingsSectionSpacing),
                      SettingsSectionCard(
                        title: diagnosticGroupLabel(l10n, group.group),
                        children: [
                          for (final row in group.rows)
                            _CheckRow(
                              key: ValueKey(
                                'diagnosticsCheckRow-${row.rowKey}',
                              ),
                              row: row,
                              onTap: () {
                                final item = DiagnosticAttentionItem(
                                  check: row,
                                );
                                final attention =
                                    row.status ==
                                        DiagnosticCheckStatus.failed ||
                                    row.status == DiagnosticCheckStatus.warning;
                                unawaited(
                                  showDiagnosticsAttentionDetail(
                                    context,
                                    provider: provider,
                                    item: item,
                                    action: attention
                                        ? item.suggestedAction
                                        : null,
                                    onOpenSources: () =>
                                        openDiagnosticsSources(context),
                                    onOpenAccount: () =>
                                        openDiagnosticsAccount(context),
                                    onOpenSync: () =>
                                        openDiagnosticsSync(context),
                                    onOpenNotifications:
                                        openDiagnosticsNotifications,
                                    onOpenLogs: () =>
                                        openDiagnosticsLogs(context),
                                  ),
                                );
                              },
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
        );
      },
    );
  }
}

class _CheckRow extends StatelessWidget {
  const _CheckRow({super.key, required this.row, required this.onTap});

  final DiagnosticCheckRow row;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final m3e = M3ETheme.of(context);
    final title = diagnosticCheckRowTitle(l10n, row);
    final detail = diagnosticCheckRowDetail(l10n, row);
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
            child: Icon(
              diagnosticStatusIcon(row.status),
              size: 20,
              color: diagnosticStatusColor(context, row.status),
            ),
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

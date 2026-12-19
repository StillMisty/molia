import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../../domain/models/diagnostics.dart';
import '../../domain/models/failure.dart';
import '../../l10n/app_localizations.dart';
import '../../providers/app_providers.dart';
import '../../providers/diagnostics_provider.dart';
import '../../services/notification_service.dart';
import '../settings/settings_tiles.dart';
import 'diagnostics_labels.dart';

/// 待处理项 / 检查项的只读详情弹层。
///
/// 证据包含检查分组 / 时间 / 耗时 / 稳定短值 / 失败类别、渠道三步结果，
/// 以及合并问题组的次数 / 首次与最近时间 / 建议。底部只保留一个按类型
/// 给出的可逆主操作（打开对应设置、重启音源引擎或查看日志），不再放
/// 「重新检查（全部）」或「复制详情」这类重复动作。
Future<void> showDiagnosticsAttentionDetail(
  BuildContext context, {
  required DiagnosticsProvider provider,
  required DiagnosticAttentionItem item,
  required DiagnosticSuggestedAction? action,
  required VoidCallback onOpenSources,
  required VoidCallback onOpenAccount,
  required VoidCallback onOpenSync,
  required VoidCallback onOpenNotifications,
  required VoidCallback onOpenLogs,
}) {
  final l10n = AppLocalizations.of(context)!;
  final navigator = Navigator.of(context, rootNavigator: true);
  final check = item.check;
  final issue = item.issue;
  return M3EDialog.show<void>(
    context,
    dialog: M3EDialog(
      title: check != null
          ? l10n.diagnosticsCheckDetailTitle
          : l10n.diagnosticsIssueDetailTitle,
      content: SizedBox(
        width: settingsDialogWidth(context),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _header(context, l10n, item),
              if (check != null) ...[
                const SizedBox(height: 12),
                _checkEvidenceCard(l10n, check),
                const SizedBox(height: 12),
                _stepsCard(l10n, check),
              ],
              if (issue != null) ...[
                const SizedBox(height: 12),
                _issueEvidenceCard(l10n, issue),
              ],
              if (_adviceKind(item) case final kind?) ...[
                const SizedBox(height: 12),
                SettingsSectionCard(
                  children: [
                    SettingsInfoTile(
                      icon: Icons.lightbulb_rounded,
                      title: l10n.diagnosticsIssueAdvice,
                      subtitle: diagnosticIssueSuggestion(l10n, kind),
                    ),
                  ],
                ),
              ],
              if (action != null) ...[
                const SizedBox(height: 12),
                SettingsSectionCard(
                  children: [
                    _actionRow(
                      context,
                      l10n,
                      navigator: navigator,
                      provider: provider,
                      action: action,
                      onOpenSources: onOpenSources,
                      onOpenAccount: onOpenAccount,
                      onOpenSync: onOpenSync,
                      onOpenNotifications: onOpenNotifications,
                      onOpenLogs: onOpenLogs,
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        M3EButton.text(onPressed: navigator.pop, child: Text(l10n.close)),
      ],
    ),
  );
}

Widget _header(
  BuildContext context,
  AppLocalizations l10n,
  DiagnosticAttentionItem item,
) {
  final m3e = M3ETheme.of(context);
  final check = item.check;
  final issue = item.issue;
  final IconData icon;
  final Color color;
  final String title;
  final String subtitle;
  if (check != null) {
    icon = diagnosticStatusIcon(check.status);
    color = diagnosticStatusColor(context, check.status);
    title = check.isChannel
        ? check.channelDisplayName ?? check.channelKey!
        : diagnosticCheckLabel(l10n, check.id!);
    subtitle = issue == null
        ? diagnosticStatusText(l10n, check.status)
        : '${diagnosticStatusText(l10n, check.status)} · '
              '${diagnosticFailureReason(l10n, issue.kind)}';
  } else {
    icon = Icons.error_outline_rounded;
    color = m3e.colorScheme.error;
    title =
        '${issue!.channelDisplayName} · '
        '${diagnosticFailureReason(l10n, issue.kind)}';
    subtitle =
        '${l10n.diagnosticsIssueOccurrences(issue.count)} · '
        '${l10n.diagnosticsIssueLastAt(diagnosticShortTime(issue.lastAt))}';
  }
  return Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Padding(
        padding: const EdgeInsets.only(top: 2),
        child: Icon(icon, size: 24, color: color),
      ),
      const SizedBox(width: 12),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(title, style: m3e.typeScale.titleMedium),
            Text(
              subtitle,
              style: m3e.typeScale.bodySmall.copyWith(
                color: m3e.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    ],
  );
}

Widget _checkEvidenceCard(AppLocalizations l10n, DiagnosticCheckRow row) {
  final failure = diagnosticRowFailure(row);
  return SettingsSectionCard(
    children: [
      SettingsInfoTile(
        icon: Icons.category_rounded,
        title: l10n.diagnosticsCheckDetailGroup,
        subtitle: diagnosticGroupLabel(l10n, row.group),
      ),
      SettingsInfoTile(
        icon: Icons.schedule_rounded,
        title: l10n.diagnosticsCheckDetailTime,
        subtitle: diagnosticDetailTime(row.steps.values.first.at),
      ),
      SettingsInfoTile(
        icon: Icons.timer_rounded,
        title: l10n.diagnosticsCheckDetailLatency,
        subtitle: l10n.diagnosticsLatencyMs(row.latencyMs),
      ),
      if (_valueText(l10n, row) case final value?)
        SettingsInfoTile(
          icon: Icons.info_outline_rounded,
          title: l10n.diagnosticsCheckDetailValue,
          subtitle: value,
        ),
      if (failure != null)
        SettingsInfoTile(
          icon: Icons.error_outline_rounded,
          tone: SettingsInfoTone.error,
          title: l10n.diagnosticsCheckDetailFailure,
          subtitle: [
            diagnosticFailureReason(l10n, failure.kind),
            failure.failure.retryable
                ? l10n.diagnosticsIssueRetryable
                : l10n.diagnosticsIssueNotRetryable,
          ].join(' · '),
        ),
    ],
  );
}

Widget _issueEvidenceCard(AppLocalizations l10n, DiagnosticIssueGroup group) {
  return SettingsSectionCard(
    children: [
      SettingsInfoTile(
        icon: Icons.podcasts_rounded,
        title: l10n.diagnosticsIssueChannel,
        subtitle: group.channelDisplayName,
      ),
      SettingsInfoTile(
        icon: Icons.category_rounded,
        title: l10n.diagnosticsIssueCategory,
        subtitle: diagnosticFailureReason(l10n, group.kind),
      ),
      SettingsInfoTile(
        icon: Icons.sell_rounded,
        title: l10n.diagnosticsIssueKey,
        subtitle: group.l10nKey ?? l10n.diagnosticsIssueKeyUnknown,
      ),
      SettingsInfoTile(
        icon: Icons.numbers_rounded,
        title: l10n.diagnosticsIssueOccurrencesTitle,
        subtitle: l10n.diagnosticsIssueOccurrences(group.count),
      ),
      SettingsInfoTile(
        icon: Icons.first_page_rounded,
        title: l10n.diagnosticsIssueFirst,
        subtitle: diagnosticDetailTime(group.firstAt),
      ),
      SettingsInfoTile(
        icon: Icons.last_page_rounded,
        title: l10n.diagnosticsIssueLast,
        subtitle: diagnosticDetailTime(group.lastAt),
      ),
      SettingsInfoTile(
        icon: Icons.replay_rounded,
        title: l10n.diagnosticsIssueRetryableTitle,
        subtitle: group.retryable
            ? l10n.diagnosticsIssueRetryable
            : l10n.diagnosticsIssueNotRetryable,
      ),
    ],
  );
}

Widget _stepsCard(AppLocalizations l10n, DiagnosticCheckRow row) {
  final services = [
    if (row.isChannel)
      for (final id in const [
        DiagnosticCheckId.channelSearch,
        DiagnosticCheckId.channelResolve,
        DiagnosticCheckId.channelStream,
      ])
        (id: id, result: row.step(id))
    else
      (id: row.id!, result: row.steps[row.id!]),
  ];
  return SettingsSectionCard(
    title: row.isChannel
        ? l10n.diagnosticsCheckDetailSteps
        : l10n.diagnosticsCheckDetailStatus,
    children: [
      for (final service in services)
        SettingsInfoTile(
          icon: diagnosticStatusIcon(
            service.result?.status ?? DiagnosticCheckStatus.skipped,
          ),
          tone: _statusTone(
            service.result?.status ?? DiagnosticCheckStatus.skipped,
          ),
          title: diagnosticCheckLabel(l10n, service.id),
          subtitle: service.result == null
              ? l10n.diagnosticsStatusSkipped
              : [
                  diagnosticStatusText(l10n, service.result!.status),
                  l10n.diagnosticsLatencyMs(service.result!.latencyMs),
                  if (service.result!.failure case final failure?)
                    if (service.result!.status ==
                            DiagnosticCheckStatus.failed ||
                        service.result!.status == DiagnosticCheckStatus.warning)
                      diagnosticFailureReason(l10n, failure.kind),
                ].join(' · '),
        ),
    ],
  );
}

SettingsInfoTone _statusTone(DiagnosticCheckStatus status) => switch (status) {
  DiagnosticCheckStatus.ok => SettingsInfoTone.success,
  DiagnosticCheckStatus.warning => SettingsInfoTone.warning,
  DiagnosticCheckStatus.failed => SettingsInfoTone.error,
  DiagnosticCheckStatus.skipped => SettingsInfoTone.muted,
};

FailureKind? _adviceKind(DiagnosticAttentionItem item) {
  final issue = item.issue;
  if (issue != null) return issue.kind;
  final check = item.check;
  if (check == null) return null;
  return diagnosticRowFailure(check)?.kind;
}

String? _valueText(AppLocalizations l10n, DiagnosticCheckRow row) {
  for (final result in row.steps.values) {
    final value = diagnosticStableValueText(l10n, result);
    if (value != null) return value;
  }
  return null;
}

Widget _actionRow(
  BuildContext context,
  AppLocalizations l10n, {
  required NavigatorState navigator,
  required DiagnosticsProvider provider,
  required DiagnosticSuggestedAction action,
  required VoidCallback onOpenSources,
  required VoidCallback onOpenAccount,
  required VoidCallback onOpenSync,
  required VoidCallback onOpenNotifications,
  required VoidCallback onOpenLogs,
}) {
  final spec = _actionSpec(l10n, action);
  return SettingsTileRow(
    key: ValueKey('diagnosticsDetailAction-${action.name}'),
    icon: spec.icon,
    title: spec.title,
    subtitle: spec.hint,
    onPressed: switch (action) {
      DiagnosticSuggestedAction.restartEngine => () => _restartEngine(
        context,
        provider,
        l10n,
      ),
      DiagnosticSuggestedAction.openSources => () => _closeThen(
        navigator,
        onOpenSources,
      ),
      DiagnosticSuggestedAction.openAccount => () => _closeThen(
        navigator,
        onOpenAccount,
      ),
      DiagnosticSuggestedAction.openSync => () => _closeThen(
        navigator,
        onOpenSync,
      ),
      DiagnosticSuggestedAction.openNotifications => () => _closeThen(
        navigator,
        onOpenNotifications,
      ),
      DiagnosticSuggestedAction.openLogs => () => _closeThen(
        navigator,
        onOpenLogs,
      ),
    },
  );
}

({IconData icon, String title, String hint}) _actionSpec(
  AppLocalizations l10n,
  DiagnosticSuggestedAction action,
) {
  return switch (action) {
    DiagnosticSuggestedAction.openSources => (
      icon: Icons.library_music_rounded,
      title: l10n.diagnosticsActionOpenSources,
      hint: l10n.diagnosticsActionOpenSourcesHint,
    ),
    DiagnosticSuggestedAction.openAccount => (
      icon: Icons.person_rounded,
      title: l10n.diagnosticsActionOpenAccount,
      hint: l10n.diagnosticsActionOpenAccountHint,
    ),
    DiagnosticSuggestedAction.openSync => (
      icon: Icons.sync_rounded,
      title: l10n.diagnosticsActionOpenSync,
      hint: l10n.diagnosticsActionOpenSyncHint,
    ),
    DiagnosticSuggestedAction.openNotifications => (
      icon: Icons.notifications_rounded,
      title: l10n.diagnosticsActionOpenNotifications,
      hint: l10n.diagnosticsActionOpenNotificationsHint,
    ),
    DiagnosticSuggestedAction.restartEngine => (
      icon: Icons.restart_alt_rounded,
      title: l10n.diagnosticsActionRestartEngine,
      hint: l10n.diagnosticsActionRestartEngineHint,
    ),
    DiagnosticSuggestedAction.openLogs => (
      icon: Icons.receipt_long_rounded,
      title: l10n.diagnosticsActionOpenLogs,
      hint: l10n.diagnosticsActionOpenLogsHint,
    ),
  };
}

void _closeThen(NavigatorState navigator, VoidCallback action) {
  navigator.pop();
  action();
}

Future<void> _restartEngine(
  BuildContext context,
  DiagnosticsProvider provider,
  AppLocalizations l10n,
) async {
  // 弹层内的按钮回调只有 dialog context：从最近的 ProviderScope 取容器。
  final NotificationService? notifications = ProviderScope.containerOf(
    context,
    listen: false,
  ).read(notificationServiceProvider);
  final ok = await provider.restartSourceEngine();
  notifications?.showSnackBar(
    ok ? l10n.diagnosticsEngineRestarted : l10n.diagnosticsEngineRestartFailed,
    isError: !ok,
  );
}

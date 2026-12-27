import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../../domain/models/diagnostics.dart';
import '../../l10n/app_localizations.dart';
import '../../providers/app_providers.dart';
import '../../providers/diagnostics_provider.dart';
import '../../services/diagnostics/diagnostics_bundle.dart';
import '../../services/notification_service.dart';
import '../../services/save_as.dart';
import '../app_dialogs.dart';
import '../app_state_view.dart';
import '../labels/save_as_label.dart';
import '../settings/settings_tiles.dart';
import 'diagnostics_labels.dart';

/// 首屏「日志与导出」：只保留两行——日志（状态 + 最近时间 → 日志子页）与
/// 导出诊断信息（打开统一导出弹层）。打开页面不读日志、不跑检查。
class DiagnosticsExportSection extends StatelessWidget {
  const DiagnosticsExportSection({
    super.key,
    required this.provider,
    required this.onOpenLogs,
  });

  final DiagnosticsProvider provider;
  final VoidCallback onOpenLogs;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return ValueListenableBuilder<DiagnosticsLogsState>(
      valueListenable: provider.logsState,
      builder: (context, logs, _) {
        return SettingsSectionCard(
          title: l10n.diagnosticsReportSection,
          footer: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SettingsSectionHint(text: l10n.diagnosticsExportPrivacy),
              const SizedBox(height: 4),
              SettingsSectionHint(text: l10n.diagnosticsExportWarning),
            ],
          ),
          children: [
            SettingsTileRow(
              key: const Key('diagnosticsViewLogs'),
              icon: Icons.receipt_long_rounded,
              title: l10n.diagnosticsLogsTitle,
              subtitle: _logSubtitle(l10n, logs),
              onPressed: onOpenLogs,
            ),
            SettingsTileRow(
              key: const Key('diagnosticsExportItem'),
              icon: Icons.ios_share_rounded,
              title: l10n.diagnosticsExportAction,
              subtitle: l10n.diagnosticsExportEntrySubtitle,
              onPressed: () => unawaited(
                showDiagnosticsExportSheet(context, provider: provider),
              ),
            ),
          ],
        );
      },
    );
  }

  String _logSubtitle(AppLocalizations l10n, DiagnosticsLogsState logs) {
    final status = switch (logs.logStatus) {
      DiagnosticLogStatus.recording => l10n.diagnosticsLogRecording,
      DiagnosticLogStatus.unavailable => l10n.diagnosticsLogUnavailable,
      DiagnosticLogStatus.stopped => l10n.diagnosticsLogStopped,
    };
    final loadedAt = logs.loadedAt;
    return loadedAt == null
        ? status
        : '$status · ${l10n.diagnosticsIssueLastAt(diagnosticShortTime(loadedAt))}';
  }
}

/// 导出诊断信息弹层：版本 / 平台信息、脱敏报告预览（64 KB）、复制（128 KB）、
/// 保存 / 分享（20 MB）、在 GitHub 反馈问题（先复制 128 KB 报告再打开模板）。
///
/// 预览 / 复制 / 保存 / 分享共用后端同一份组装与脱敏；报告默认只在本机生成，
/// 不自动上传，报告正文只走剪贴板、不进入 URL。
Future<void> showDiagnosticsExportSheet(
  BuildContext context, {
  required DiagnosticsProvider provider,
}) {
  final l10n = AppLocalizations.of(context)!;
  final size = MediaQuery.sizeOf(context);
  final dpr = MediaQuery.devicePixelRatioOf(context);
  final preview = provider.buildReportText(
    screenWidth: size.width,
    screenHeight: size.height,
    devicePixelRatio: dpr,
    maxBytes: diagnosticsReportPreviewMaxBytes,
  );
  return showAppDialog<void>(
    context,
    builder: (dialogContext) {
      final navigator = Navigator.of(dialogContext, rootNavigator: true);
      return ValueListenableBuilder<DiagnosticsReportState>(
        valueListenable: provider.reportState,
        builder: (context, report, _) {
          final busy = report.busy;
          return M3EDialog(
            titleMaxLines: 2,
            title: l10n.diagnosticsExportAction,
            content: SizedBox(
              width: appDialogWidth(dialogContext),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ValueListenableBuilder<DiagnosticsAppInfo?>(
                      valueListenable: provider.appInfo,
                      builder: (context, info, _) {
                        if (info == null) return const SizedBox.shrink();
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Text(
                            l10n.diagnosticsAppInfoValue(
                              info.version,
                              info.buildNumber,
                              info.platform,
                            ),
                            style: M3ETheme.of(context).typeScale.bodySmall
                                .copyWith(
                                  color: M3ETheme.of(context)
                                      .colorScheme
                                      .onSurfaceVariant,
                                ),
                          ),
                        );
                      },
                    ),
                    Text(
                      l10n.diagnosticsReportSheetPrivacy,
                      style: M3ETheme.of(context).typeScale.bodySmall.copyWith(
                        color: M3ETheme.of(context)
                            .colorScheme
                            .onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 12),
                    FutureBuilder<String>(
                      future: preview,
                      builder: (context, snapshot) {
                        if (snapshot.connectionState ==
                            ConnectionState.waiting) {
                          return const AppLoadingView(compact: true);
                        }
                        if (snapshot.hasError || !snapshot.hasData) {
                          return Text(l10n.diagnosticsReportUnavailable);
                        }
                        return _previewBox(context, snapshot.data!);
                      },
                    ),
                    const SizedBox(height: 8),
                    SettingsSectionHint(text: l10n.diagnosticsReportLimitsHint),
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        Expanded(
                          child: M3EButton.text(
                            key: const Key('diagnosticsReportSave'),
                            enabled: !busy,
                            onPressed: () =>
                                _save(context, provider, l10n, size, dpr),
                            child: Text(l10n.diagnosticsSaveReportAction),
                          ),
                        ),
                        Expanded(
                          child: M3EButton.text(
                            key: const Key('diagnosticsReportShare'),
                            enabled: !busy,
                            onPressed: () =>
                                _share(context, provider, l10n, size, dpr),
                            child: Text(l10n.diagnosticsShareReport),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    M3EButton.text(
                      key: const Key('diagnosticsReportIssue'),
                      enabled: !busy,
                      onPressed: () =>
                          _reportIssue(context, provider, l10n, size, dpr),
                      child: Text(l10n.diagnosticsReportIssue),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              M3EButton.text(onPressed: navigator.pop, child: Text(l10n.close)),
              // 复制报告是主操作：提升到 actions 常驻，不随长预览滚走。
              M3EButton.filled(
                key: const Key('diagnosticsReportCopy'),
                enabled: !busy,
                onPressed: () => _copy(context, provider, l10n, size, dpr),
                child: Text(l10n.diagnosticsCopyReport),
              ),
            ],
          );
        },
      );
    },
  );
}

Widget _previewBox(BuildContext context, String text) {
  final m3e = M3ETheme.of(context);
  return Container(
    constraints: const BoxConstraints(maxHeight: 240),
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: m3e.colorScheme.surfaceContainerHighest,
      borderRadius: M3EShapes.radiusMedium,
    ),
    child: SingleChildScrollView(
      child: Text(text, style: m3e.typeScale.bodySmall),
    ),
  );
}

NotificationService? _notificationsOf(BuildContext context) =>
    ProviderScope.containerOf(
      context,
      listen: false,
    ).read(maybeNotificationServiceProvider);

Future<void> _copy(
  BuildContext context,
  DiagnosticsProvider provider,
  AppLocalizations l10n,
  Size size,
  double dpr,
) async {
  final notifications = _notificationsOf(context);
  final ok = await provider.copyReport(
    screenWidth: size.width,
    screenHeight: size.height,
    devicePixelRatio: dpr,
  );
  if (!context.mounted) return;
  showAppMessageWith(
    context,
    notifications,
    ok ? l10n.diagnosticsReportCopied : l10n.diagnosticsReportCopyFailed,
    error: !ok,
    success: ok,
  );
}

Future<void> _save(
  BuildContext context,
  DiagnosticsProvider provider,
  AppLocalizations l10n,
  Size size,
  double dpr,
) async {
  final notifications = _notificationsOf(context);
  final result = await provider.saveReport(
    dialogTitle: l10n.diagnosticsExportAction,
    screenWidth: size.width,
    screenHeight: size.height,
    devicePixelRatio: dpr,
  );
  if (!context.mounted) return;
  switch (result) {
    case SaveAsSaved(:final displayPath, :final kind):
      showAppMessageWith(
        context,
        notifications,
        savedLocationMessage(l10n, kind, displayPath),
        success: true,
      );
    case SaveAsCancelled():
      return;
    case SaveAsFailed():
      showAppMessageWith(context, notifications, l10n.saveFailed, error: true);
  }
}

Future<void> _share(
  BuildContext context,
  DiagnosticsProvider provider,
  AppLocalizations l10n,
  Size size,
  double dpr,
) async {
  final notifications = _notificationsOf(context);
  final result = await provider.shareReport(
    screenWidth: size.width,
    screenHeight: size.height,
    devicePixelRatio: dpr,
  );
  if (!context.mounted) return;
  switch (result.outcome) {
    case DiagnosticsShareOutcome.shared:
      showAppMessageWith(
        context,
        notifications,
        l10n.diagnosticsReportShared,
        success: true,
      );
    case DiagnosticsShareOutcome.savedFallback:
      switch (result.saved) {
        case SaveAsSaved(:final displayPath):
          showAppMessageWith(
            context,
            notifications,
            l10n.diagnosticsReportShareFallback(displayPath),
            success: true,
          );
        case SaveAsCancelled():
          return;
        case SaveAsFailed():
        case null:
          showAppMessageWith(
            context,
            notifications,
            l10n.diagnosticsReportShareFailed,
            error: true,
          );
      }
    case DiagnosticsShareOutcome.failed:
      showAppMessageWith(
        context,
        notifications,
        l10n.diagnosticsReportShareFailed,
        error: true,
      );
  }
}

Future<void> _reportIssue(
  BuildContext context,
  DiagnosticsProvider provider,
  AppLocalizations l10n,
  Size size,
  double dpr,
) async {
  final notifications = _notificationsOf(context);
  final info = provider.appInfo.value;
  final outcome = await provider.reportIssue(
    version: info?.version ?? 'unknown',
    platform: info?.platform ?? 'unknown',
    screenWidth: size.width,
    screenHeight: size.height,
    devicePixelRatio: dpr,
  );
  if (!context.mounted) return;
  switch (outcome) {
    case DiagnosticsReportIssueOutcome.copiedAndOpened:
      showAppMessageWith(
        context,
        notifications,
        l10n.diagnosticsReportIssueOpened,
        success: true,
      );
    case DiagnosticsReportIssueOutcome.copiedButOpenFailed:
      showAppMessageWith(
        context,
        notifications,
        l10n.diagnosticsReportIssueOpenFailed,
      );
    case DiagnosticsReportIssueOutcome.copyFailed:
      showAppMessageWith(
        context,
        notifications,
        l10n.diagnosticsReportCopyFailed,
        error: true,
      );
  }
}

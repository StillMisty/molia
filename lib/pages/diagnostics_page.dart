import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../providers/app_providers.dart';
import '../providers/diagnostics_provider.dart';
import '../widgets/diagnostics/diagnostics_attention_detail.dart';
import '../widgets/diagnostics/diagnostics_attention_section.dart';
import '../widgets/diagnostics/diagnostics_export_section.dart';
import '../widgets/diagnostics/diagnostics_summary_card.dart';
import '../widgets/settings/settings_subpage.dart';
import '../widgets/settings/settings_tiles.dart';
import 'diagnostics_checks_page.dart';
import 'diagnostics_routes.dart';

/// 问题排查页：支持中心定位，顺序为状态摘要 → 需要处理 → 日志与导出。
///
/// 打开页面只读一次包信息；不自动跑检查、不扫库、不读日志。所有自检由用户
/// 点击主按钮触发，各分区独立订阅 provider 的窄 notifier。
class DiagnosticsPage extends ConsumerStatefulWidget {
  const DiagnosticsPage({super.key});

  @override
  ConsumerState<DiagnosticsPage> createState() => _DiagnosticsPageState();
}

class _DiagnosticsPageState extends ConsumerState<DiagnosticsPage> {
  @override
  void initState() {
    super.initState();
    // 包信息是轻量平台元数据，不联网、不扫盘；只读一次。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.read(diagnosticsPageControllerProvider).ensureAppInfo();
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final provider = ref.read(diagnosticsPageControllerProvider);
    return SettingsSubPage(
      title: l10n.diagnosticsTitle,
      children: [
        DiagnosticsSummaryCard(
          provider: provider,
          onStart: () => unawaited(_startChecks(provider, l10n)),
          onStop: provider.stopChecks,
          onOpenLogs: () => openDiagnosticsLogs(context),
        ),
        const SizedBox(height: kSettingsSectionSpacing),
        DiagnosticsAttentionSection(
          provider: provider,
          onOpenItem: (item) => unawaited(
            showDiagnosticsAttentionDetail(
              context,
              provider: provider,
              item: item,
              action: item.suggestedAction,
              onOpenSources: () => openDiagnosticsSources(context),
              onOpenAccount: () => openDiagnosticsAccount(context),
              onOpenSync: () => openDiagnosticsSync(context),
              onOpenNotifications: openDiagnosticsNotifications,
              onOpenLogs: () => openDiagnosticsLogs(context),
            ),
          ),
          onOpenAllChecks: () => unawaited(
            openSettingsSubPage(context, const DiagnosticsChecksPage()),
          ),
        ),
        const SizedBox(height: kSettingsSectionSpacing),
        DiagnosticsExportSection(
          provider: provider,
          onOpenLogs: () => openDiagnosticsLogs(context),
        ),
      ],
    );
  }

  Future<void> _startChecks(
    DiagnosticsProvider provider,
    AppLocalizations l10n,
  ) async {
    final notifications = ref.read(notificationServiceProvider);
    final ok = await provider.startChecks();
    if (!ok) {
      notifications.showSnackBar(l10n.diagnosticsCheckStartFailed);
    }
  }
}

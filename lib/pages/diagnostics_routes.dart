import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../services/notification_permission.dart';
import '../widgets/settings/settings_tiles.dart';
import 'bili_account_page.dart';
import 'diagnostics_log_page.dart';
import 'sources_page.dart';
import 'sync_settings_page.dart';

/// 问题排查域共用的可逆跳转入口：检查 / 问题详情与完整检查页都只走这里。
void openDiagnosticsSources(BuildContext context) {
  unawaited(openSettingsSubPage(context, const SourcesPage()));
}

void openDiagnosticsAccount(BuildContext context) {
  unawaited(openSettingsSubPage(context, const BiliAccountPage()));
}

void openDiagnosticsSync(BuildContext context) {
  unawaited(openSettingsSubPage(context, const SyncSettingsPage()));
}

void openDiagnosticsLogs(BuildContext context) {
  unawaited(openSettingsSubPage(context, const DiagnosticsLogPage()));
}

void openDiagnosticsNotifications() {
  unawaited(NotificationPermission.openSettings());
}

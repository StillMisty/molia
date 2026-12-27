/// 分组命名对话框：与列表详情共用同一份分组名归一 / 校验。
library;

import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../domain/models/playlist_folders.dart';
import '../l10n/app_localizations.dart';
import 'app_dialogs.dart';

AppLocalizations _l10n(BuildContext context) =>
    AppLocalizations.of(context) ?? lookupAppLocalizations(const Locale('zh'));

/// 打开分组命名对话框；取消返回 null，确认返回归一后的非空名称。
Future<String?> showPlaylistFolderNameDialog(
  BuildContext context, {
  String initialValue = '',
}) async {
  final l10n = _l10n(context);
  final controller = TextEditingController(text: initialValue);
  String? error;
  try {
    return await showAppFormDialog<String>(
      context,
      title: l10n.playlistFolderRename,
      confirmLabel: l10n.saveChanges,
      cancelLabel: l10n.cancel,
      confirmKey: const Key('playlistFolderNameConfirm'),
      contentBuilder: (context, form) => M3ETextField(
        key: const Key('playlistFolderNameField'),
        controller: controller,
        placeholder: l10n.playlistFolder,
        autofocus: true,
        errorText: error,
        onChanged: (_) {
          if (error != null) {
            form.setState(() => error = null);
          }
        },
        onSubmitted: (_) => form.submit(),
      ),
      onSubmit: (form) async {
        final check = checkPlaylistFolderName(controller.text);
        if (check.normalized.isEmpty) {
          form.setState(() => error = l10n.playlistFolderNameRequired);
          return;
        }
        if (!check.isValid) {
          form.setState(
            () => error = switch (check.issue!) {
              PlaylistFolderNameIssue.tooLong => l10n.playlistFolderNameTooLong,
              PlaylistFolderNameIssue.controlCharacters =>
                l10n.playlistFolderNameInvalid,
            },
          );
          return;
        }
        form.close(check.normalized);
      },
    );
  } finally {
    controller.dispose();
  }
}

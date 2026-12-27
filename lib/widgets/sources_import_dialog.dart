/// 音源脚本导入弹窗：输入与免责声明同屏 / 同弹层分步确认。
///
/// 先输入再弹免责声明会丢掉已输入内容；这里在同一个弹层内先收集内容，
/// 再展开免责说明与「继续导入」确认，输入始终保留在正文里。
library;

import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../theme/app_spacing.dart';
import 'app_dialogs.dart';
import 'app_inline_notice.dart';
import 'app_section_header.dart';

/// 打开音源脚本导入弹窗：返回裁剪后的脚本 / 链接，取消返回 null。
///
/// [multiline] 为 true 时用于粘贴完整脚本；否则按链接输入（回车进入
/// 免责声明确认步骤）。用户必须在展开的免责说明后再次确认才会返回内容。
Future<String?> showSourcesImportDialog(
  BuildContext context, {
  required String title,
  required String confirmLabel,
  bool multiline = false,
}) {
  final l10n =
      AppLocalizations.of(context) ??
      lookupAppLocalizations(const Locale('zh'));
  final controller = TextEditingController();
  var showDisclaimer = false;
  final result = showAppFormDialog<String>(
    context,
    title: title,
    confirmLabel: confirmLabel,
    cancelLabel: l10n.cancel,
    confirmLabelBuilder: (context, form) =>
        showDisclaimer ? l10n.sourcesContinueImport : confirmLabel,
    confirmEnabledBuilder: (context, form) => controller.text.trim().isNotEmpty,
    contentBuilder: (context, form) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        M3ETextField(
          key: const Key('sourcesImportInput'),
          controller: controller,
          label: multiline ? l10n.sourcesPasteHint : l10n.sourcesImportFromUrl,
          placeholder: multiline ? null : 'https://example.com/source.js',
          variant: M3ETextFieldVariant.outlined,
          autofocus: true,
          maxLines: multiline ? 12 : 1,
          textInputAction: multiline
              ? TextInputAction.newline
              : TextInputAction.done,
          onChanged: (_) => form.setState(() {}),
          onSubmitted: multiline ? null : (_) => form.submit(),
        ),
        if (showDisclaimer) ...[
          const SizedBox(height: AppSpacing.md),
          AppSectionHeader(title: l10n.sourcesDisclaimerTitle),
          AppInlineNotice(
            tone: AppInlineNoticeTone.warning,
            icon: Icons.warning_amber_rounded,
            message: l10n.sourcesDisclaimerBody,
          ),
        ],
      ],
    ),
    onSubmit: (form) async {
      final value = controller.text.trim();
      if (value.isEmpty) return;
      if (!showDisclaimer) {
        // 第一次提交只展开免责说明，输入与弹层都保留。
        showDisclaimer = true;
        FocusManager.instance.primaryFocus?.unfocus();
        form.setState(() {});
        return;
      }
      form.close(value);
    },
  );
  return result.whenComplete(controller.dispose);
}

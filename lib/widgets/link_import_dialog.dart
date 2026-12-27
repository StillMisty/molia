import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../theme/app_spacing.dart';
import 'app_dialogs.dart';
import 'select_dialog.dart';

/// AppLocalizations 查找：测试等场景可能直接挂载对话框而不注册 delegate，
/// 此时回退到简体中文（与收藏页 / 其它弹层同一约定）。
AppLocalizations _l10n(BuildContext context) =>
    AppLocalizations.of(context) ?? lookupAppLocalizations(const Locale('zh'));

/// 链接导入输入（平台 + 链接/ID）。
class LinkImportInput {
  const LinkImportInput(this.sourceKey, this.rawId);

  final String sourceKey;
  final String rawId;
}

/// 平台歌单 / 收藏夹链接导入对话框：选择平台并粘贴链接/ID。
///
/// [channels] 是平台 key + 展示名（顺序与发现页一致）；取消返回 null。
/// 只负责收集输入，实际拉取与写入由调用方完成。
Future<LinkImportInput?> showLinkImportDialog(
  BuildContext context, {
  required List<({String key, String name})> channels,
}) async {
  final l10n = _l10n(context);
  final controller = TextEditingController();
  var sourceKey = channels.first.key;
  String? error;
  try {
    return await showAppFormDialog<LinkImportInput>(
      context,
      title: l10n.playlistImportFromLink,
      confirmLabel: l10n.discoverOpen,
      cancelLabel: l10n.cancel,
      contentBuilder: (context, form) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppSelectField<String>(
            key: const Key('linkImportChannel'),
            label: l10n.playlistImportChannel,
            value: sourceKey,
            options: [
              for (final channel in channels) (channel.key, channel.name),
            ],
            optionKeyPrefix: 'linkImportChannelOption',
            onChanged: (value) {
              sourceKey = value;
              form.setState(() {});
            },
          ),
          const SizedBox(height: AppSpacing.md),
          M3ETextField(
            key: const Key('linkImportRawId'),
            controller: controller,
            label: l10n.discoverOpenPlaylistHint,
            variant: M3ETextFieldVariant.outlined,
            autofocus: true,
            errorText: error,
            textInputAction: TextInputAction.done,
            onChanged: (_) {
              if (error != null) {
                error = null;
                form.setState(() {});
              }
            },
            onSubmitted: (_) => form.submit(),
          ),
        ],
      ),
      onSubmit: (form) async {
        final rawId = controller.text.trim();
        if (rawId.isEmpty) {
          error = l10n.discoverOpenPlaylistHint;
          form.setState(() {});
          return;
        }
        form.close(LinkImportInput(sourceKey, rawId));
      },
    );
  } finally {
    controller.dispose();
  }
}

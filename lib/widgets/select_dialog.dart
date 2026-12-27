/// 共享单选弹层与选择字段。
///
/// 统一选项行表面（设置分段卡片行）、选中底色与行尾对勾；设置域的
/// `showSettingsSelectDialog` 是这里的薄封装，保留原 key 前缀与导出路径。
library;

import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../services/haptics.dart';
import '../theme/m3e_context.dart';
import 'app_dialogs.dart';
import 'settings/tiles/settings_tiles_support.dart';

AppLocalizations _l10n(BuildContext context) =>
    AppLocalizations.of(context) ?? lookupAppLocalizations(const Locale('zh'));

/// 通用单选弹层：选项行与设置页一致，点选后关闭并把值交回调用方。
Future<void> showAppSelectDialog<T>(
  BuildContext context, {
  required String title,
  required T value,
  required List<(T, String)> options,
  required ValueChanged<T> onSelected,
  String? closeLabel,
  Map<T, IconData>? icons,
  bool Function(T value)? optionEnabled,
  String optionKeyPrefix = 'appSelectOption',
}) {
  final navigator = Navigator.of(context, rootNavigator: true);
  final l10n = _l10n(context);
  return M3EDialog.show<void>(
    context,
    dialog: Builder(
      builder: (dialogContext) => M3EDialog(
        titleMaxLines: 2,
        title: title,
        content: SizedBox(
          width: appDialogWidth(dialogContext),
          child: SingleChildScrollView(
            child: SettingsSectionCard(
              children: [
                for (final (index, option) in options.indexed)
                  MergeSemantics(
                    child: Semantics(
                      selected: option.$1 == value,
                      child: SettingsTileRow(
                        key: ValueKey('$optionKeyPrefix-$index'),
                        // 选项自带图标才显示行首图标；未配图标的选项只用选中
                        // 行底色 + 行尾对勾，不再叠 radio + check 两套标识。
                        icon: icons?[option.$1],
                        title: option.$2,
                        subtitle: '',
                        selected: option.$1 == value,
                        enabled: optionEnabled?.call(option.$1) ?? true,
                        trailing: option.$1 == value
                            ? Icon(
                                Icons.check_rounded,
                                size: kSettingsTileActionSize,
                                color: M3ETheme.of(dialogContext)
                                    .colorScheme
                                    .primary,
                              )
                            : null,
                        onPressed: () {
                          if (!(optionEnabled?.call(option.$1) ?? true)) {
                            return;
                          }
                          HapticsService.lightImpact();
                          onSelected(option.$1);
                          navigator.pop();
                        },
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          M3EButton.text(
            onPressed: navigator.pop,
            child: Text(closeLabel ?? l10n.close),
          ),
        ],
      ),
    ),
  );
}

/// 表单里的选择字段：可见标签 + 当前值按钮，点开共享单选弹层。
///
/// 与文本字段并排时标签始终可见，避免只在 placeholder 里写含义。
class AppSelectField<T> extends StatelessWidget {
  const AppSelectField({
    super.key,
    required this.label,
    required this.value,
    required this.options,
    required this.onChanged,
    this.icons,
    this.optionEnabled,
    this.enabled = true,
    this.optionKeyPrefix = 'appSelectOption',
  });

  final String label;
  final T value;
  final List<(T, String)> options;
  final ValueChanged<T> onChanged;
  final Map<T, IconData>? icons;
  final bool Function(T value)? optionEnabled;
  final bool enabled;
  final String optionKeyPrefix;

  String _labelOf(T value) {
    for (final (optionValue, optionLabel) in options) {
      if (optionValue == value) return optionLabel;
    }
    return '';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = _l10n(context);
    final m3e = M3ETheme.of(context);
    final current = _labelOf(value);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 6),
          child: Text(
            label,
            style: m3e.typeScale.bodySmall.copyWith(
              color: m3e.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        Semantics(
          button: true,
          label: '$label, $current',
          child: SizedBox(
            width: double.infinity,
            child: M3EButton.outlined(
              onPressed: enabled
                  ? () => showAppSelectDialog<T>(
                      context,
                      title: label,
                      value: value,
                      options: options,
                      icons: icons,
                      optionEnabled: optionEnabled,
                      closeLabel: l10n.close,
                      optionKeyPrefix: optionKeyPrefix,
                      onSelected: onChanged,
                    )
                  : null,
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      current,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.typeScale.bodyMedium,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Icon(
                    Icons.expand_more_rounded,
                    size: 20,
                    color: m3e.colorScheme.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

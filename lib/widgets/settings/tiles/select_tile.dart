import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../../services/haptics.dart';
import '../../card_list_surface.dart';
import '../../select_dialog.dart';
import 'settings_tiles_support.dart';

const double _selectValueMaxWidth = 140;

/// 选项行：图标 + 标题/副标题 + 当前值 + chevron，点开统一单选弹层。
///
/// 用于 4 项及以上或动态选项（默认播放模式、启动时打开、音质上限等）：
/// 行内分段只服务 2–3 个短选项，选项变多后不再按宽度在分段与下拉之间切换，
/// 避免同一设置在 360 和 640 宽呈现两种交互。弹层与其它设置弹窗同宽同壳，
/// 窄屏逐项完整可读；极窄宽度（如 222dp 小窗 / 大字号）把当前值换到标题
/// 下方独占一行，避免固定宽行尾把标题挤没或横向溢出。
class SettingsSelectRow<T> extends StatelessWidget {
  const SettingsSelectRow({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    required this.value,
    required this.options,
    required this.onChanged,
    this.optionEnabled,
    this.icons,
    this.enabled = true,
  });

  final IconData icon;
  final String title;
  final String? subtitle;

  /// 当前值（不在 [options] 中时行尾不展示值，只保留标题）。
  final T value;

  /// 选项（值 + 显示文案）。
  final List<(T, String)> options;

  final ValueChanged<T> onChanged;

  /// 单项禁用判定（如平台能力不足的选项）；缺省全部可用。
  final bool Function(T value)? optionEnabled;

  /// 单选弹层里的逐项图标；缺省用单选状态图标。
  final Map<T, IconData>? icons;

  /// 整行禁用：置灰且不可点开弹层。
  final bool enabled;

  String _labelFor(T value) {
    for (final (optionValue, label) in options) {
      if (optionValue == value) return label;
    }
    return '';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final m3e = M3ETheme.of(context);
    final currentLabel = _labelFor(value);
    final subtitleText = subtitle ?? '';
    final semantic = [
      title,
      if (subtitleText.isNotEmpty) subtitleText,
      if (currentLabel.isNotEmpty) currentLabel,
    ].join(', ');
    final trailing = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (currentLabel.isNotEmpty) ...[
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: _selectValueMaxWidth),
            child: Text(
              currentLabel,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
              style: m3e.typeScale.bodyMedium.copyWith(
                color: m3e.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(width: kSettingsSmallSpacing),
        ],
        Icon(
          Icons.chevron_right_rounded,
          size: kSettingsTileActionSize,
          color: m3e.colorScheme.onSurfaceVariant,
        ),
      ],
    );
    final lead = SettingsTileLead(
      icon: icon,
      title: title,
      subtitle: subtitleText,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final stacked = !settingsRowFitsSideBySide(
          availableWidth: constraints.maxWidth - kSettingsRowPadding.horizontal,
          trailingWidth:
              _selectValueMaxWidth +
              kSettingsSmallSpacing +
              kSettingsTileActionSize,
        );
        final content = stacked
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  lead,
                  const SizedBox(height: kSettingsSmallSpacing),
                  Align(alignment: Alignment.centerRight, child: trailing),
                ],
              )
            : Row(
                children: [
                  Expanded(child: lead),
                  const SizedBox(width: kSettingsSmallSpacing),
                  trailing,
                ],
              );
        return CardListSurface(
          position: SettingsRowPosition.of(context),
          padding: kSettingsRowPadding,
          semanticLabel: semantic,
          onPressed: enabled
              ? () {
                  HapticsService.lightImpact();
                  showSettingsSelectDialog<T>(
                    context,
                    title: title,
                    value: value,
                    options: options,
                    icons: icons,
                    optionEnabled: optionEnabled,
                    closeLabel: l10n.close,
                    onSelected: onChanged,
                  );
                }
              : null,
          child: Opacity(
            opacity: enabled ? 1.0 : kSettingsDisabledOpacity,
            child: SettingsRowContent(
              hasSubtitle: subtitleText.isNotEmpty,
              child: content,
            ),
          ),
        );
      },
    );
  }
}

/// 设置域单选弹层：共享实现 + 设置既有 key 前缀（兼容旧测试 / 调用方）。
Future<void> showSettingsSelectDialog<T>(
  BuildContext context, {
  required String title,
  required T value,
  required List<(T, String)> options,
  required ValueChanged<T> onSelected,
  required String closeLabel,
  Map<T, IconData>? icons,
  bool Function(T value)? optionEnabled,
}) {
  return showAppSelectDialog<T>(
    context,
    title: title,
    value: value,
    options: options,
    onSelected: onSelected,
    closeLabel: closeLabel,
    icons: icons,
    optionEnabled: optionEnabled,
    optionKeyPrefix: 'settingsSelectOption',
  );
}

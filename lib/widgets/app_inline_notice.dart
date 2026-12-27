/// 行内提示条：info / success / warning / error / muted。
library;

import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/app_semantic_colors.dart';
import '../theme/app_spacing.dart';
import '../theme/m3e_context.dart';

/// 行内提示语义色调。
enum AppInlineNoticeTone { info, success, warning, error, muted }

/// 行内提示条：图标 + 可换行文本 + 可选行动。
///
/// 容器与前景成对取自 `ColorScheme` / [AppSemanticColors]；紧约束或大字号
/// 下行动自动落到文本下方，避免横向溢出。图标尺寸默认 20dp（可传 18）。
class AppInlineNotice extends StatelessWidget {
  const AppInlineNotice({
    super.key,
    required this.message,
    this.tone = AppInlineNoticeTone.info,
    this.icon,
    this.action,
    this.iconSize = 20,
  });

  final String message;

  final AppInlineNoticeTone tone;

  /// 覆盖默认色调图标。
  final IconData? icon;

  /// 可选行动（行内短按钮 / 文本按钮）；窄宽或大字号下换到文本下方。
  final Widget? action;

  /// 图标边长，建议 18 或 20。
  final double iconSize;

  IconData _defaultIcon() => switch (tone) {
    AppInlineNoticeTone.info => Icons.info_rounded,
    AppInlineNoticeTone.success => Icons.check_circle_rounded,
    AppInlineNoticeTone.warning => Icons.warning_amber_rounded,
    AppInlineNoticeTone.error => Icons.error_outline_rounded,
    AppInlineNoticeTone.muted => Icons.info_outline_rounded,
  };

  ({Color container, Color foreground}) _colors(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final semantic = AppSemanticColors.of(context);
    return switch (tone) {
      AppInlineNoticeTone.info => (
        container: scheme.secondaryContainer,
        foreground: scheme.onSecondaryContainer,
      ),
      AppInlineNoticeTone.success => (
        container: semantic.successContainer,
        foreground: semantic.onSuccessContainer,
      ),
      AppInlineNoticeTone.warning => (
        container: semantic.warningContainer,
        foreground: semantic.onWarningContainer,
      ),
      AppInlineNoticeTone.error => (
        container: scheme.errorContainer,
        foreground: scheme.onErrorContainer,
      ),
      AppInlineNoticeTone.muted => (
        container: scheme.surfaceContainerHigh,
        foreground: scheme.onSurfaceVariant,
      ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final colors = _colors(context);
    final action = this.action;
    final iconWidget = Padding(
      padding: const EdgeInsets.only(top: 1),
      child: Icon(
        icon ?? _defaultIcon(),
        size: iconSize,
        color: colors.foreground,
      ),
    );
    final textWidget = Text(
      message,
      style: context.typeScale.bodySmall.copyWith(color: colors.foreground),
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.container,
        borderRadius: M3EShapes.radiusMedium,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.sm,
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            if (action == null) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  iconWidget,
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(child: textWidget),
                ],
              );
            }
            final scale = MediaQuery.textScalerOf(context).scale(1);
            final stacked =
                !constraints.hasBoundedWidth ||
                constraints.maxWidth < 360 ||
                scale > 1.3;
            if (stacked) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  iconWidget,
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        textWidget,
                        const SizedBox(height: AppSpacing.xs),
                        action,
                      ],
                    ),
                  ),
                ],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                iconWidget,
                const SizedBox(width: AppSpacing.sm),
                Expanded(child: textWidget),
                const SizedBox(width: AppSpacing.sm),
                action,
              ],
            );
          },
        ),
      ),
    );
  }
}

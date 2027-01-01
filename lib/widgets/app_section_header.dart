/// 共享分区标题：页面区块 / 设置分组 / 面板 overline。
library;

import 'package:material_ui/material_ui.dart';

import '../theme/app_spacing.dart';
import '../theme/m3e_context.dart';

/// 标题角色，决定字阶、前景色与默认底部留白。
enum AppSectionHeaderRole {
  /// 页面内区块标题：`titleMedium` + `onSurface`。
  section,

  /// 设置分组标题：`titleSmall` + `onSurfaceVariant`。
  settings,

  /// 面板 / 卡片内 overline：`labelMedium` + `onSurfaceVariant`。
  overline,
}

/// 共享分区标题组件。
///
/// 带 `Semantics(header: true)`；字体全部走 `context.typeScale`，
/// 可通过 [caption] 补充说明、[trailing] 放行尾动作。默认底部留白与设置页
/// 分组标题一致（section / settings 8dp，overline 4dp）。
class AppSectionHeader extends StatelessWidget {
  const AppSectionHeader({
    super.key,
    required this.title,
    this.role = AppSectionHeaderRole.section,
    this.icon,
    this.caption,
    this.trailing,
    this.padding,
  });

  final String title;

  final AppSectionHeaderRole role;

  /// 标题前的主语义图标；配合强调标题（section）时使用主题强调色。
  final IconData? icon;

  /// 标题下方的补充说明（`bodySmall` + `onSurfaceVariant`）。
  final String? caption;

  /// 行尾动作（通常是小图标按钮或状态标签）。
  final Widget? trailing;

  /// 覆盖默认底部留白（例如宿主已提供外边距时传 `EdgeInsets.zero`）。
  final EdgeInsetsGeometry? padding;

  EdgeInsetsGeometry _defaultPadding() => switch (role) {
    AppSectionHeaderRole.section => const EdgeInsets.only(
      bottom: AppSpacing.sm,
    ),
    AppSectionHeaderRole.settings => const EdgeInsets.fromLTRB(
      AppSpacing.xs,
      0,
      AppSpacing.xs,
      AppSpacing.sm,
    ),
    AppSectionHeaderRole.overline => const EdgeInsets.only(
      bottom: AppSpacing.xs,
    ),
  };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final caption = this.caption;
    final trailing = this.trailing;
    final titleStyle = switch (role) {
      AppSectionHeaderRole.section => context.typeScale.titleMedium.copyWith(
        color: scheme.onSurface,
      ),
      AppSectionHeaderRole.settings => context.typeScale.titleSmall.copyWith(
        color: scheme.onSurfaceVariant,
      ),
      AppSectionHeaderRole.overline => context.typeScale.labelMedium.copyWith(
        color: scheme.onSurfaceVariant,
      ),
    };
    final icon = this.icon;
    final column = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (icon == null)
          Text(title, style: titleStyle)
        else
          Row(
            children: [
              Icon(
                icon,
                size: 18,
                color: role == AppSectionHeaderRole.section
                    ? scheme.primary
                    : scheme.onSurfaceVariant,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(child: Text(title, style: titleStyle)),
            ],
          ),
        if (caption != null) ...[
          const SizedBox(height: AppSpacing.xs),
          Text(
            caption,
            style: context.typeScale.bodySmall.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
    return Semantics(
      header: true,
      child: Padding(
        padding: padding ?? _defaultPadding(),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(child: column),
            if (trailing != null) ...[
              const SizedBox(width: AppSpacing.sm),
              trailing,
            ],
          ],
        ),
      ),
    );
  }
}

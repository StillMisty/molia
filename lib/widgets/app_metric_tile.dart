/// 可复用数字指标卡：数值 + 标签 + 可选图标 / 点击 / 入场动画。
library;

import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/app_spacing.dart';
import '../theme/m3e_context.dart';
import '../theme/motion_policy.dart';
import 'app_card.dart';
import 'statistics/statistics_layout.dart';

/// 数字指标卡：结构与统计页 `StatisticsStatBlock` / 年度报告 `_NumberTile`
/// 对齐。
///
/// 最小高度走 [statisticsMetricTileMinHeight]（随字号增长，1× 为 84dp），
/// 数值用 `emphasizedTypeScale.titleLarge`、标签用 `labelSmall`；可点击时整卡
/// 走 [AppCard] 的 M3E 交互层。[animateValue] 为 true 且 [value] 是整数时做
/// 一次从 0 到目标值的入场滚动（减弱动效直接落到目标值）。
class AppMetricTile extends StatelessWidget {
  const AppMetricTile({
    super.key,
    required this.value,
    required this.label,
    this.icon,
    this.iconColor,
    this.onTap,
    this.animateValue = false,
  });

  final String value;

  final String label;

  final IconData? icon;

  /// 图标前景色；缺省取 `colorScheme.primary`。
  final Color? iconColor;

  final VoidCallback? onTap;

  /// 整数数值的一次性入场计数动画（可选）。
  final bool animateValue;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final valueStyle = context.emphasizedTypeScale.titleLarge.copyWith(
      color: scheme.onSurface,
    );
    final labelStyle = context.typeScale.labelSmall.copyWith(
      color: scheme.onSurfaceVariant,
    );
    final icon = this.icon;
    return ConstrainedBox(
      constraints: BoxConstraints(
        minHeight: statisticsMetricTileMinHeight(context),
      ),
      child: AppCard(
        role: AppCardRole.primary,
        padding: AppCardPadding.standard,
        onPressed: onTap,
        child: Row(
          children: [
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildValue(context, valueStyle),
                  const SizedBox(height: kStatisticsMetricTileLineGap),
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: labelStyle,
                  ),
                ],
              ),
            ),
            if (icon != null) ...[
              const SizedBox(width: AppSpacing.sm),
              Icon(icon, size: 22, color: iconColor ?? scheme.primary),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildValue(BuildContext context, TextStyle style) {
    final target = animateValue ? int.tryParse(value) : null;
    if (target == null || reduceMotionOf(context)) {
      return Text(
        value,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style,
      );
    }
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: target.toDouble()),
      duration: effectDurationOf(context, M3EMotion.short4),
      curve: M3EMotion.emphasizedDecelerate,
      builder: (context, current, _) => Text(
        '${current.round()}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style,
      ),
    );
  }
}

/// 细圆角占比条：指标卡 / 来源分布 / 平台分布共用。
library;

import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/motion_policy.dart';

/// 细圆角占比条（一次性入场 / 数值变化动画；减弱动效零时长硬切）。
class StatisticsShareBar extends StatelessWidget {
  const StatisticsShareBar({
    super.key,
    required this.share,
    required this.background,
    required this.color,
  });

  static const double _height = 8;

  final double share;
  final Color background;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final double target = share.clamp(0.0, 1.0);
    return ClipRRect(
      borderRadius: BorderRadius.circular(_height / 2),
      child: Container(
        height: _height,
        color: background,
        child: Align(
          alignment: Alignment.centerLeft,
          // 一次性入场 / 数值变化动画（不是常驻 ticker）：落定后停在目标
          // 占比；减弱动效零时长硬切到目标。
          child: TweenAnimationBuilder<double>(
            tween: Tween<double>(begin: 0, end: target),
            duration: effectDurationOf(context, M3EMotion.short4),
            curve: M3EMotion.emphasizedDecelerate,
            builder: (context, value, _) => FractionallySizedBox(
              widthFactor: value,
              heightFactor: 1,
              child: ColoredBox(color: color),
            ),
          ),
        ),
      ),
    );
  }
}

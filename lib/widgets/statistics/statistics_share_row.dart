/// 标签 + 占比条 + 数值的分布行：来源分布与年度平台分布共用。
library;

import 'package:material_ui/material_ui.dart';

import '../../theme/m3e_context.dart';
import 'statistics_layout.dart';
import 'statistics_share_bar.dart';

/// 单行 / 两行自适应的分布行。
///
/// 内容宽足够且字号未放大时保持原来的「固定标签槽 + 进度条 + 行尾数值」；
/// 极窄内容宽或字号放大时改为两行：标签与数值在第一行（可换行不截断），
/// 占比条独占第二行。
class StatisticsShareRow extends StatelessWidget {
  const StatisticsShareRow({
    super.key,
    required this.label,
    required this.share,
    required this.valueText,
    this.labelWidth = 64,
    this.trailingMaxWidth = 160,
  });

  final String label;
  final double share;
  final String valueText;

  /// 单行布局下标签槽宽（来源分布 64 / 平台分布 88）。
  final double labelWidth;

  /// 单行布局下行尾数值的最大宽度。
  final double trailingMaxWidth;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final type = context.typeScale;
    final textScaler = MediaQuery.textScalerOf(context);
    final labelTextStyle = type.labelMedium;
    final valueTextStyle = type.labelSmall.copyWith(
      color: scheme.onSurfaceVariant,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final contentWidth = constraints.hasBoundedWidth
            ? constraints.maxWidth
            : double.infinity;
        final stacked = statisticsShareRowStacks(
          contentWidth: contentWidth,
          textScaler: textScaler,
        );
        final bar = StatisticsShareBar(
          share: share,
          background: scheme.surfaceContainerHighest,
          color: scheme.primary,
        );
        if (stacked) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    flex: 3,
                    child: Text(
                      label,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: labelTextStyle,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    flex: 2,
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: Text(
                        valueText,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.end,
                        style: valueTextStyle,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              bar,
            ],
          );
        }
        return Row(
          children: [
            SizedBox(
              width: labelWidth,
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: labelTextStyle,
              ),
            ),
            Expanded(child: bar),
            const SizedBox(width: 8),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: trailingMaxWidth),
              child: Text(
                valueText,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.end,
                style: valueTextStyle,
              ),
            ),
          ],
        );
      },
    );
  }
}

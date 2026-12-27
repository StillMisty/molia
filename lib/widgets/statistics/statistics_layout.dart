/// 统计 / 年度报告共用的汇总布局度量（纯函数，便于测试钉住断点）。
library;

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../theme/m3e_context.dart';
import '../row_extent.dart';

/// 汇总数字宫格的最小内容宽：不足时每格会被压缩到放不下图标 + 数值，
/// 两列退化为单列。
const double kStatisticsSummaryMinGridContentWidth = 300;

/// 指标卡 / 来源分布 / 平台分布单行布局的最小内容宽。
const double kStatisticsShareRowMinContentWidth = 300;

/// 汇总数字四列的最小内容宽（内容宽 880 弹层 / 平板时仍留出舒适列宽）。
const double kStatisticsSummaryFourColumnMinContentWidth = 640;

/// 三张指标卡并排的最小内容宽；不足时改为纵向堆叠。
const double kStatisticsMetricsWideMinContentWidth = 600;

/// Top 曲目 / Top 歌手并排两栏的最小内容宽。
const double kStatisticsTwoColumnMinContentWidth = 720;

/// 数字卡默认外高与内边距（1× 字号下的视觉基准；大字号按文本行高上推）。
const double kStatisticsMetricTileMinHeight = 84;
const double kStatisticsMetricTileVerticalPadding = 24;
const double kStatisticsMetricTileLineGap = 2;

/// 汇总数字宫格列数：宽屏 4 列；非宽屏内容宽不足 300 时单列，否则 2×2。
int statisticsSummaryGridColumns({
  required bool wide,
  required double contentWidth,
}) {
  if (wide) return 4;
  return contentWidth < kStatisticsSummaryMinGridContentWidth ? 1 : 2;
}

/// 汇总数字宫格列数（只看局部内容宽，不看整屏 / 平台标记）。
int statisticsSummaryGridColumnsForWidth(double contentWidth) {
  if (contentWidth >= kStatisticsSummaryFourColumnMinContentWidth) return 4;
  return contentWidth < kStatisticsSummaryMinGridContentWidth ? 1 : 2;
}

/// Top 曲目 / Top 歌手并排两栏判定（只看局部内容宽）。
bool statisticsRankingsUseTwoColumns(double contentWidth) =>
    contentWidth >= kStatisticsTwoColumnMinContentWidth;

/// 来源 / 平台分布行是否需要换成两行式布局。
///
/// 内容宽不足 300dp，或字号放大（固定标签槽会吞字）时把标签与数值放到
/// 第一行、占比条独占第二行。
bool statisticsShareRowStacks({
  required double contentWidth,
  required TextScaler textScaler,
}) {
  return contentWidth < kStatisticsShareRowMinContentWidth ||
      textScaler.scale(1) > 1;
}

/// 数字卡外高的纯函数：padding + 数值行 + 间距 + 标签行，且不低于 84dp。
double statisticsMetricTileMinHeightFor({
  required double titleLineHeight,
  required double labelLineHeight,
}) {
  return math.max(
    kStatisticsMetricTileMinHeight,
    titleLineHeight +
        labelLineHeight +
        kStatisticsMetricTileLineGap +
        kStatisticsMetricTileVerticalPadding,
  );
}

/// 按当前字号缩放推导数字卡最小外高（1× 仍保持 84dp）。
double statisticsMetricTileMinHeight(BuildContext context) {
  final type = context.typeScale;
  final emphasized = context.emphasizedTypeScale;
  return statisticsMetricTileMinHeightFor(
    titleLineHeight: scaledLineHeightOf(context, emphasized.titleLarge),
    labelLineHeight: scaledLineHeightOf(context, type.labelSmall),
  );
}

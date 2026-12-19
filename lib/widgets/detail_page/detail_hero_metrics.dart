/// 详情页封面头的紧凑档度量（默认高窗口 / 短视口 / 紧凑矮窗口）。
///
/// 发现详情 / 专辑 / 歌手共用同一份头部尺寸口径：封面、间距、简介行数与
/// 行动按钮是否可与身份信息同行都由这里派生，避免三个入口与加载骨架各自
/// 维护一套数字而在短横屏 / 小窗下跳动。
library;

import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../adaptive_layout.dart';

@immutable
class DetailHeroMetrics {
  const DetailHeroMetrics({
    required this.coverSize,
    required this.placeholderIconSize,
    required this.artworkGap,
    required this.topPadding,
    required this.bottomPadding,
    required this.squareRadius,
    required this.titleMaxLines,
    required this.showSubtitle,
    required this.subtitleMaxLines,
    required this.descriptionMaxLines,
    required this.titleSubtitleGap,
    required this.descriptionTopGap,
    required this.actionTopGap,
    required this.inlineActionGap,
    required this.inlineActionMinWidth,
    required this.inlineActionAllowed,
  });

  /// 封面 / 头像边长（默认 96 / 短视口 64 / 紧凑矮窗口 52）。
  final double coverSize;

  /// 无封面占位图标尺寸。
  final double placeholderIconSize;

  /// 封面与标题列间距。
  final double artworkGap;

  /// 头部上 / 下留白（左右仍走详情页 gutter）。
  final double topPadding;
  final double bottomPadding;

  /// 方形封面圆角。
  final double squareRadius;

  final int titleMaxLines;
  final bool showSubtitle;
  final int subtitleMaxLines;
  final int descriptionMaxLines;
  final double titleSubtitleGap;
  final double descriptionTopGap;
  final double actionTopGap;
  final double inlineActionGap;

  /// 行动按钮与身份信息同排的最小内容宽（扣掉左右页边距后）。
  final double inlineActionMinWidth;

  /// 是否允许行动按钮内联；默认高窗口仍保持上下排布。
  final bool inlineActionAllowed;

  EdgeInsets paddingForHorizontal(double horizontal) =>
      EdgeInsets.fromLTRB(horizontal, topPadding, horizontal, bottomPadding);

  bool allowsInlineAction(double contentWidth) =>
      inlineActionAllowed && contentWidth >= inlineActionMinWidth;

  static DetailHeroMetrics of(BuildContext context) =>
      fromLayout(AdaptiveLayoutScope.of(context));

  static DetailHeroMetrics fromLayout(AdaptiveLayout layout) {
    if (layout.isCompact && layout.isShortViewport) {
      return compactShort;
    }
    if (layout.isShortViewport) return shortViewport;
    return tall;
  }

  /// 默认高窗口：96dp 封面、3 行简介、行动在下方整行。
  static const DetailHeroMetrics tall = DetailHeroMetrics(
    coverSize: 96,
    placeholderIconSize: 40,
    artworkGap: 16,
    topPadding: 8,
    bottomPadding: 16,
    squareRadius: M3EShapes.large,
    titleMaxLines: 2,
    showSubtitle: true,
    subtitleMaxLines: 1,
    descriptionMaxLines: 3,
    titleSubtitleGap: 6,
    descriptionTopGap: 12,
    actionTopGap: 12,
    inlineActionGap: 12,
    inlineActionMinWidth: 560,
    inlineActionAllowed: false,
  );

  /// 短视口（含 800×360）：64dp 封面、1 行简介；宽内容时行动同行。
  static const DetailHeroMetrics shortViewport = DetailHeroMetrics(
    coverSize: 64,
    placeholderIconSize: 32,
    artworkGap: 12,
    topPadding: 4,
    bottomPadding: 8,
    squareRadius: M3EShapes.large,
    titleMaxLines: 2,
    showSubtitle: true,
    subtitleMaxLines: 1,
    descriptionMaxLines: 1,
    titleSubtitleGap: 4,
    descriptionTopGap: 6,
    actionTopGap: 8,
    inlineActionGap: 12,
    inlineActionMinWidth: 560,
    inlineActionAllowed: true,
  );

  /// 紧凑矮窗口（222×350）：52dp 封面、省略副标题、1 行简介，优先把高度
  /// 留给下方至少 1–2 条曲目行。
  static const DetailHeroMetrics compactShort = DetailHeroMetrics(
    coverSize: 52,
    placeholderIconSize: 28,
    artworkGap: 10,
    topPadding: 2,
    bottomPadding: 8,
    squareRadius: M3EShapes.medium,
    titleMaxLines: 2,
    showSubtitle: false,
    subtitleMaxLines: 0,
    descriptionMaxLines: 1,
    titleSubtitleGap: 2,
    descriptionTopGap: 4,
    actionTopGap: 6,
    inlineActionGap: 10,
    inlineActionMinWidth: 560,
    inlineActionAllowed: true,
  );
}

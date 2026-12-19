/// 收藏页头部尺寸口径：标题行 / 搜索行 / 调整顺序行 / 多选栏共用。
///
/// 默认（高窗口 / 普通竖屏）保持 56 行高 + 12/8 上下留白；矮视口把上下
/// 留白收到 4/4，紧凑矮窗口再降一档行高到 52（仍随系统文字缩放放大，
/// 大字号不裁切）。三者同源，切换标题 / 搜索 / 排序 / 多选时不跳高。
library;

import 'package:material_ui/material_ui.dart';

import '../../widgets/adaptive_layout.dart';

class FavoritesHeaderMetrics {
  const FavoritesHeaderMetrics._({
    required this.height,
    required this.topPadding,
    required this.bottomPadding,
    required this.isCompactShort,
    required this.shortViewport,
  });

  /// 标题行 / 多选栏在 1.0× 文字缩放下的内容高度（M3E 56）。
  static const double rowHeight = 56;

  /// 紧凑矮窗口标题行 / 多选栏内容高度（1.0×）。
  static const double compactShortRowHeight = 52;

  /// 默认头部垂直留白；矮视口统一收到 4 / 4。
  static const double paddingTop = 12;
  static const double paddingBottom = 8;
  static const double shortPadding = 4;

  final double height;
  final double topPadding;
  final double bottomPadding;

  /// 紧凑矮窗口（宽 < 600 且高 < 480）：标题降到 titleLarge，内部 padding 收紧。
  final bool isCompactShort;

  /// 任意矮视口（含 800×360 手机横屏）：上下留白与标题字阶同步收紧。
  final bool shortViewport;

  static const FavoritesHeaderMetrics regular = FavoritesHeaderMetrics._(
    height: rowHeight,
    topPadding: paddingTop,
    bottomPadding: paddingBottom,
    isCompactShort: false,
    shortViewport: false,
  );

  static const FavoritesHeaderMetrics short = FavoritesHeaderMetrics._(
    height: rowHeight,
    topPadding: shortPadding,
    bottomPadding: shortPadding,
    isCompactShort: false,
    shortViewport: true,
  );

  static const FavoritesHeaderMetrics compactShort = FavoritesHeaderMetrics._(
    height: compactShortRowHeight,
    topPadding: shortPadding,
    bottomPadding: shortPadding,
    isCompactShort: true,
    shortViewport: true,
  );

  static FavoritesHeaderMetrics of(BuildContext context) {
    final layout = AdaptiveLayoutScope.of(context);
    if (!layout.isShortViewport) return regular;
    return layout.isCompact ? compactShort : short;
  }

  /// 头部行高：随系统字号放大，避免标题 / 副标题在 200% 字号下被裁。
  double heightOf(BuildContext context) =>
      MediaQuery.textScalerOf(context).scale(height);
}

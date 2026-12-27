/// 歌词页版式度量：字号 / 行内边距 / 列表留白 / 渐隐 / 快捷操作 / 锚点。
///
/// 列表、单行与滚动驱动共用同一份对象，避免各写一套常量后在高窗口、短横屏
/// 与紧凑矮窗口之间漂移。高窗口默认值保持现状（22/24sp、水平 40/24、
/// 当前行 12 / 普通 8、列表顶 80 / 底 40、渐隐 40）。
library;

import 'package:material_ui/material_ui.dart';

import '../adaptive_layout.dart';

@immutable
class LyricsLayoutMetrics {
  const LyricsLayoutMetrics({
    required this.fontSize,
    required this.lineHeight,
    required this.horizontalPadding,
    required this.currentVerticalPadding,
    required this.normalVerticalPadding,
    required this.listTopPadding,
    required this.listBottomPadding,
    required this.topFadeHeight,
    required this.bottomFadeHeight,
    required this.quickActionsSize,
    required this.quickActionsMargin,
    required this.topAnchorCurrentLine,
    required this.activeLineUpwardBias,
    required this.anchorTopInset,
    required this.textScale,
  });

  /// 高窗口普通单栏的兜底值（组件首次构建 / 滚动回调使用）。
  static const LyricsLayoutMetrics defaultNarrow = LyricsLayoutMetrics(
    fontSize: 22,
    lineHeight: 28,
    horizontalPadding: 40,
    currentVerticalPadding: 12,
    normalVerticalPadding: 8,
    listTopPadding: 80,
    listBottomPadding: 40,
    topFadeHeight: 40,
    bottomFadeHeight: 40,
    quickActionsSize: 56,
    quickActionsMargin: 16,
    topAnchorCurrentLine: false,
    activeLineUpwardBias: 0.14,
    anchorTopInset: 0,
    textScale: 1,
  );

  /// 歌词主字号（逻辑像素；渲染时仍由 MediaQuery.textScaler 缩放）。
  final double fontSize;

  /// 主字号对应的字阶行高（逻辑像素；与 [fontSize] 的比值即 `TextStyle.height`）。
  ///
  /// 取自 M3E 字阶（宽版式 24/32 = headlineSmall，窄版式 22/28 = titleLarge；
  /// 短横屏 / 紧凑档按同一比例缩放），不再使用 1.1 的过紧固定行高。
  final double lineHeight;

  /// `TextStyle.height` 倍数（字阶行高 / 字号）。
  double get height => lineHeight / fontSize;

  /// 歌词行左右内边距：窄版式 40，宽版式 24，紧凑 / 短横屏 16。
  final double horizontalPadding;

  /// 当前行上下内边距。
  final double currentVerticalPadding;

  /// 普通行上下内边距。
  final double normalVerticalPadding;

  /// 列表顶部 / 底部留白（不含系统安全区）。
  final double listTopPadding;
  final double listBottomPadding;

  /// 顶部 / 底部渐隐高度（不含系统安全区）。
  final double topFadeHeight;
  final double bottomFadeHeight;

  /// 快捷操作 FAB 的边长与屏边距。
  final double quickActionsSize;
  final double quickActionsMargin;

  /// 短视口 / 紧凑矮窗口：当前行主文本顶边贴顶锚定（优先保证当前行 +
  /// 翻译 / 罗马音完整可见，有余量再显示邻句）；高窗口保持居中偏上。
  final bool topAnchorCurrentLine;

  /// 高窗口居中偏上的上移比例（顶栏比底栏高，居中会视觉偏下）。
  final double activeLineUpwardBias;

  /// 贴顶锚定时主文本顶边距顶栏渐隐下缘的间距（随字号缩放）。
  final double anchorTopInset;

  /// 文字缩放倍数（用于锚点余量等几何派生，字号本身仍交给 TextScaler）。
  final double textScale;

  /// 快捷操作是否用 M3E small 档（40dp）。
  bool get quickActionsCompact => quickActionsSize <= 40;

  factory LyricsLayoutMetrics.resolve({
    required AdaptiveLayout layout,
    required bool wideLayout,
    required TextScaler textScaler,
    bool forceCompact = false,
  }) {
    final bool compactShort = forceCompact || layout.isCompactShort;
    final double scale = textScaler.scale(1.0);
    if (compactShort) {
      return LyricsLayoutMetrics(
        fontSize: 18.5,
        lineHeight: 18.5 * 32 / 24,
        horizontalPadding: 16,
        currentVerticalPadding: 8,
        normalVerticalPadding: 6,
        listTopPadding: 8,
        listBottomPadding: 16,
        topFadeHeight: 12,
        bottomFadeHeight: 16,
        quickActionsSize: 40,
        quickActionsMargin: 12,
        topAnchorCurrentLine: true,
        activeLineUpwardBias: 0,
        anchorTopInset: 8 * scale,
        textScale: scale,
      );
    }
    if (layout.isShortViewport) {
      return LyricsLayoutMetrics(
        fontSize: 21,
        lineHeight: 28,
        horizontalPadding: 16,
        currentVerticalPadding: 8,
        normalVerticalPadding: 6,
        listTopPadding: 8,
        listBottomPadding: 16,
        topFadeHeight: 12,
        bottomFadeHeight: 16,
        quickActionsSize: 56,
        quickActionsMargin: 12,
        topAnchorCurrentLine: true,
        activeLineUpwardBias: 0,
        anchorTopInset: 8 * scale,
        textScale: scale,
      );
    }
    return LyricsLayoutMetrics(
      fontSize: wideLayout ? 24 : 22,
      lineHeight: wideLayout ? 32 : 28,
      horizontalPadding: wideLayout ? 24 : 40,
      currentVerticalPadding: 12,
      normalVerticalPadding: 8,
      listTopPadding: 80,
      listBottomPadding: 40,
      topFadeHeight: 40,
      bottomFadeHeight: 40,
      quickActionsSize: 56,
      quickActionsMargin: 16,
      topAnchorCurrentLine: false,
      activeLineUpwardBias: 0.14,
      anchorTopInset: 0,
      textScale: scale,
    );
  }
}

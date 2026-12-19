/// 桌面播放页两栏的宽度预算（纯函数，边界可单测）。
///
/// 为什么单独成文件：左栏宽度同时受「封面 / 控制排最小可用宽」与「右栏
/// 队列 / 歌词信息保底宽」两头夹取，写死在页面里时 900 宽窗口会把右栏压到
/// 324（历史实现）。这里只做矩形运算，页面只消费结果。
library;

import 'dart:math' as math;

import 'adaptive_layout.dart';

/// 左播放器栏的宽度上限：窗口足够宽时保持现状。
const double desktopPlayerColumnMaxWidth = 480;

/// 左栏下限：再窄封面与控制排会挤在一起。
const double desktopPlayerColumnMinWidth = 360;

/// 右栏（队列 / 歌词 / 信息）的保底宽度。
const double desktopSidePaneMinWidth = 420;

/// 按内容宽（窗口宽 − 导航轨）解析左栏宽。
///
/// 内容宽充足时保持 480；不足时优先保右栏 [desktopSidePaneMinWidth]，
/// 左栏收缩到 [desktopPlayerColumnMinWidth]；连两者之和都放不下时退到
/// 360 并夹在内容宽内（不横向溢出）。
double desktopNowPlayingPlayerWidth(double contentWidth) {
  if (contentWidth <= 0) return 0;
  final double preferred = (contentWidth - desktopSidePaneMinWidth)
      .clamp(desktopPlayerColumnMinWidth, desktopPlayerColumnMaxWidth)
      .toDouble();
  return preferred.clamp(0.0, contentWidth).toDouble();
}

/// 紧凑矮窗口单栏播放页：宽 < 600 且高 < 480。
bool usesCompactShortNowPlayingLayout(AdaptiveLayout layout) =>
    layout.isCompactShort;

/// 紧凑矮窗口底部圆点条的固定高度（28–32 档，两种状态同位置）。
const double nowPlayingCompactDotsFooterHeight = 32;

/// 紧凑矮窗口 / 短横屏内容区顶部留白：圆点不浮在内容上，收紧为 8。
const double nowPlayingCompactContentTopPadding = 8;

/// 短横屏宽版式右栏顶部独立圆点条高度（不再作为浮层压住内容）。
const double nowPlayingShortWideDotsStripHeight = 28;

/// 单栏播放页内容区的保底高度（至少容下一行可操作列表项与呼吸位）。
const double nowPlayingSinglePaneMinContentHeight = 120;

/// 单栏播放页内容区保底比例：矮窗也至少留出可用高度的 30%。
const double nowPlayingSinglePaneContentMinFraction = 0.30;

/// 单栏播放页高度预算：播放器最大高度 + 内容区保底高度。
typedef NowPlayingSinglePaneBudget = ({
  double playerMaxHeight,
  double contentMinHeight,
});

/// 由可用高度解析单栏播放页预算：内容区拿 max(下限, 比例)，剩余高度给
/// 播放器（封面按可用高度收缩，而不是把内容挤成 0）。
NowPlayingSinglePaneBudget nowPlayingSinglePaneBudget(double availableHeight) {
  if (!availableHeight.isFinite || availableHeight <= 0) {
    return (playerMaxHeight: 0, contentMinHeight: 0);
  }
  final double contentMin = math.min(
    availableHeight,
    math.max(
      nowPlayingSinglePaneMinContentHeight,
      availableHeight * nowPlayingSinglePaneContentMinFraction,
    ),
  );
  return (
    playerMaxHeight: math.max(0.0, availableHeight - contentMin),
    contentMinHeight: contentMin,
  );
}

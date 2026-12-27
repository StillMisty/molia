/// 桌面播放页两栏的宽度预算（纯函数，边界可单测）。
///
/// 为什么单独成文件：左栏宽度同时受「封面 / 控制排最小可用宽」与「右栏
/// 队列 / 歌词信息保底宽」两头夹取，写死在页面里时 900 宽窗口会把右栏压到
/// 324（历史实现）。这里只做矩形运算，页面只消费结果。
library;

import 'dart:math' as math;

import 'package:flutter/widgets.dart' show TextScaler;

import '../theme/app_spacing.dart';
import 'adaptive_layout.dart';
import 'cover_deck_metrics.dart';

/// 播放页阅读轴线：常规移动 / 桌面档水平内容 24dp。
const double nowPlayingContentHorizontalPaddingRegular = AppSpacing.xl;

/// 播放页阅读轴线：紧凑矮窗口 / 短横屏水平内容 16dp。
const double nowPlayingContentHorizontalPaddingCompact = AppSpacing.lg;

/// 播放页内容水平内边距：常规移动 / 桌面档 24，紧凑 / 短横屏保持 16。
///
/// [compact] 用于小窗聚焦态展开出的内容（可能尺寸不矮但仍走紧凑度量）；
/// 结构判定沿用 [AdaptiveLayout.isShortViewport] 与既有 compact 度量，
/// 不在各页面重复写阈值。
double nowPlayingContentHorizontalPadding({
  required AdaptiveLayout layout,
  bool compact = false,
}) {
  if (compact || layout.isShortViewport) {
    return nowPlayingContentHorizontalPaddingCompact;
  }
  return nowPlayingContentHorizontalPaddingRegular;
}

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

/// 播放页进度排预留高度（与 `widgets/player.dart` 的版式共用，避免判定
/// 与真实布局各维护一套数字）：标题单行 + 进度滑杆盒 + 条下方时间行 + 间距。
const double nowPlayingPlayerTextSectionHeight = 38;
const double nowPlayingPlayerCompactTextSectionHeight = 28;
const double nowPlayingSeekSectionHeight = 46;
const double nowPlayingPlayerSectionsGap = 14;
const double nowPlayingPlayerCompactSectionsGap = 16;

/// 播放器标题 / 进度排的纵向预留（随系统字号缩放）。
double nowPlayingPlayerReservedHeight({
  required bool compact,
  required TextScaler textScaler,
}) {
  final double textHeight = compact
      ? nowPlayingPlayerCompactTextSectionHeight
      : nowPlayingPlayerTextSectionHeight;
  final double gap = compact
      ? nowPlayingPlayerCompactSectionsGap
      : nowPlayingPlayerSectionsGap;
  return textScaler.scale(textHeight) +
      (nowPlayingSeekSectionHeight - 18) +
      textScaler.scale(18) +
      gap;
}

/// 单栏播放页默认只显示播放器的内容区下限（1.0 字号档）。
///
/// 约等于紧凑歌词区同时容纳当前行 + 翻译 + 一行邻句，或队列 3 行；随系统
/// 字号等比放大。剩余内容高度低于它时，播放页默认收进「只显示播放器」，
/// 点圆点再展开内容。
const double nowPlayingMinComfortableContentHeight = 220;

/// 单栏分栏版式下留给内容区（歌词 / 队列 / 信息）的实际高度。
///
/// 播放器按当前宽度、字号的自然高度（封面 + 标题/进度预留）与单栏高度预算
/// 取小者，再把剩余高度交给内容区。纯函数：判定只依赖屏幕尺寸与字号。
double nowPlayingSplitContentHeight({
  required double bodyWidth,
  required double bodyHeight,
  required TextScaler textScaler,
}) {
  if (!bodyWidth.isFinite ||
      !bodyHeight.isFinite ||
      bodyWidth <= 0 ||
      bodyHeight <= 0) {
    return 0;
  }
  final metrics = coverDeckMetricsFor(
    availableWidth: bodyWidth,
    availableHeight: double.infinity,
  );
  final naturalPlayerHeight =
      metrics.artDimension * coverDeckVerticalFactor +
      nowPlayingPlayerReservedHeight(compact: false, textScaler: textScaler);
  final budget = nowPlayingSinglePaneBudget(bodyHeight);
  final playerHeight = math.min(naturalPlayerHeight, budget.playerMaxHeight);
  return math.max(0.0, bodyHeight - playerHeight);
}

/// 单栏播放页是否进入「默认只显示播放器」的小窗态。
///
/// 以正文可用尺寸计算：分栏版式留给内容区的高度不足
/// [nowPlayingMinComfortableContentHeight]（随字号放大）时返回 true。
/// 普通全屏竖屏手机剩余高度充足，仍保持「播放器 + 下方内容」。
bool usesPlayerOnlyNowPlayingLayout({
  required double bodyWidth,
  required double bodyHeight,
  required TextScaler textScaler,
}) {
  if (!bodyWidth.isFinite ||
      !bodyHeight.isFinite ||
      bodyWidth <= 0 ||
      bodyHeight <= 0) {
    return false;
  }
  final threshold =
      nowPlayingMinComfortableContentHeight *
      math.max(1.0, textScaler.scale(1.0));
  return nowPlayingSplitContentHeight(
        bodyWidth: bodyWidth,
        bodyHeight: bodyHeight,
        textScaler: textScaler,
      ) <
      threshold;
}

/// 小窗聚焦态底部圆点条的固定高度（28–32 档，两种状态同位置）。
const double nowPlayingCompactDotsFooterHeight = 32;

/// 小窗聚焦态 / 短横屏内容区顶部留白：圆点不浮在内容上，收紧为 8。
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

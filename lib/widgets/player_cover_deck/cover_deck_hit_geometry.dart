/// 封面堆叠左右邻位封面的透明命中区几何（纯函数）。
///
/// 视觉几何（中心 / 侧封面尺寸、偏移、旋转、阴影）不在这里；本文件只按封面
/// 宿主可用盒与封面边长推导左右两块命中区：
/// - 宽度覆盖「宿主外缘 → 中心封面边缘」的整段外露区域（外侧空白 + 露出的
///   侧封面）；不足最小触控尺寸时向中心封面下方延伸，由 Stack 上层顺序保证
///   中心封面优先命中；宿主窄到两侧无法同时容纳最小值时按可用宽对半收窄。
/// - 高度与封面 deck 高度一致并垂直居中；deck 过矮时补到最小触控尺寸。
library;

import 'dart:math' as math;
import 'dart:ui' show Rect, Size;

/// 命中区最小边长（逻辑像素，与 M3E 最小触控目标一致）。
const double coverDeckHitMinSize = 48.0;

/// 单帧左右命中区；`null` 表示该侧没有可跳转的邻曲。
typedef CoverDeckHitZones = ({Rect? left, Rect? right});

/// 按宿主可用盒与 deck 几何计算左右命中区。
///
/// [hostSize] 是封面宿主（外层手势宿主）的完整可用盒，视觉 deck 居中于其
/// 中心；[artDimension] 是中心封面边长；[stackHeight] 是视觉 deck 高度。
/// [hasPrevious] / [hasNext] 来自当前渲染实际展示的邻位身份（无邻曲或 deck
/// 冻结 / 动画 / 拖动时由调用方传 false，不渲染对应命中区）。
CoverDeckHitZones coverDeckHitZonesFor({
  required Size hostSize,
  required double artDimension,
  required double stackHeight,
  required bool hasPrevious,
  required bool hasNext,
}) {
  final double hostWidth = math.max(0.0, hostSize.width);
  final double hostHeight = math.max(0.0, hostSize.height);
  if (hostWidth <= 0 || hostHeight <= 0) {
    return (left: null, right: null);
  }
  final double safeArt = artDimension.isFinite && artDimension > 0
      ? artDimension
      : 0.0;
  // deck 居中于宿主：中心封面左右边 = 宿主中心 ± artDimension / 2。
  final double centerLeft = ((hostWidth - safeArt) / 2).clamp(0.0, hostWidth);
  final double centerRight = ((hostWidth + safeArt) / 2).clamp(0.0, hostWidth);

  final double desiredHeight = stackHeight.isFinite
      ? math.max(stackHeight, coverDeckHitMinSize)
      : coverDeckHitMinSize;
  final double zoneHeight = math.min(hostHeight, desiredHeight);
  final double top = (hostHeight - zoneHeight) / 2;
  final double bottom = top + zoneHeight;

  final double rawLeftWidth = math.max(coverDeckHitMinSize, centerLeft);
  final double rawRightWidth = math.max(
    coverDeckHitMinSize,
    hostWidth - centerRight,
  );
  // 两侧都放得下最小值时允许向中心封面下方延伸（视觉 deck 在上层，中心
  // 命中优先）；放不下时按可用宽对半收窄，保证左右命中区互不重叠。
  final bool minFitsBoth = hostWidth >= coverDeckHitMinSize * 2;
  final double cappedWidth = hostWidth / 2;
  final double leftWidth = minFitsBoth
      ? rawLeftWidth
      : math.min(rawLeftWidth, cappedWidth);
  final double rightWidth = minFitsBoth
      ? rawRightWidth
      : math.min(rawRightWidth, cappedWidth);

  return (
    left: hasPrevious && leftWidth > 0
        ? Rect.fromLTRB(0, top, leftWidth, bottom)
        : null,
    right: hasNext && rightWidth > 0
        ? Rect.fromLTRB(hostWidth - rightWidth, top, hostWidth, bottom)
        : null,
  );
}

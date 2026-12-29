/// Android 16 / Material 3 官方预测返回规格的纯运动模型（ADR-0049）。
///
/// 视觉配方对齐 Android Predictive Back 设计文档的 Shared Element Transition
/// Motion specs 与 Flutter 官方参考实现
/// （`PredictiveBackPageTransitionsBuilder` 的 `_PredictiveBackSharedElementPageTransition`）：
/// - 跟手：顶页 scale 1 → 0.90，水平位移上限 `(screenWidth / 20) - 8` dp，
///   垂直位移上限 `(screenHeight / 20) - 8` dp（按纵向拖动 easeOut 映射并 clamp），
///   圆角优先设备显示圆角，回退 0 → 32dp；父页 scale 0.95 → 1 并淡出约 5% 主题遮罩。
/// - 提交：400ms `Curves.easeInOutCubicEmphasized` 从松手状态连续运动到
///   离开方向 10% 屏高、scale 回 1、yShift 回 0、opacity 1 → 0。
/// - 取消：平台感弹簧回 progress 0 / 位置 0 / scale 1 / 父页 0.95。
///
/// 这里只产出每帧数值，不依赖 BuildContext / Widget，供共享过渡实现与纯单测消费。
library;

import 'dart:math' as math;
import 'dart:ui' show Size, clampDouble, lerpDouble;

import 'package:flutter/animation.dart';
import 'package:flutter/painting.dart' show BorderRadius;
import 'package:material_3_expressive/material_3_expressive.dart';

/// 页面过渡作用域的几何配方。
///
/// 根栈全屏页面与弹层内子页共用官方运动参数；根栈圆角优先使用设备显示圆角，
/// 不可用时回退 32dp；弹层内子页沿用较小的作用域上限，避免超出宿主表面。
class PageDeckGeometry {
  const PageDeckGeometry({
    required this.maxCornerRadius,
    required this.useDisplayCornerRadii,
  });

  /// 根栈全屏页面：优先设备圆角，回退 32dp（`M3EShapes.extraLargeIncreased`）。
  static const PageDeckGeometry fullscreen = PageDeckGeometry(
    maxCornerRadius: M3EShapes.extraLargeIncreased,
    useDisplayCornerRadii: true,
  );

  /// 弹层 / 宽屏卡片内的子页：最大圆角沿用 M3EShapes 小一档，不套设备大圆角。
  static const PageDeckGeometry modal = PageDeckGeometry(
    maxCornerRadius: M3EShapes.large,
    useDisplayCornerRadii: false,
  );

  /// 顶页回退 / 弹层内子页的最大圆角。
  final double maxCornerRadius;

  /// 是否优先使用 `MediaQuery.displayCornerRadiiOf`。
  final bool useDisplayCornerRadii;

  /// Shared element 规格：Exit Scale 100% → 90%。
  static const double topScaleEnd = 0.90;

  /// Shared element 规格：父页后退态 95% → 前景 100%。
  static const double parentScaleStart = 0.95;

  /// 父页后退态约 5% 主题 scrim，前景回到 0。
  static const double parentScrimStart = 0.05;

  /// 官方 X / Y 位移公式：`(size / 20) - 8` dp。
  static const double shiftDivisionFactor = 20;

  /// 离场侧保留的 8dp 屏边距。
  static const double edgeMargin = 8;

  /// 提交滑出距离：screenHeight * 0.1（官方 `_kYPositionFactor`）。
  static const double commitScreenHeightFraction = 0.1;

  /// 提交动画时长：官方参考 Eyeballed on Pixel 9 / Android 16 = 400ms。
  static const int commitMilliseconds = 400;

  /// 提交曲线：官方 `Curves.easeInOutCubicEmphasized`。
  static const Curve commitCurve = Curves.easeInOutCubicEmphasized;

  /// 提交动画：400ms + 官方曲线。
  static const Duration commitDuration = Duration(
    milliseconds: commitMilliseconds,
  );

  /// 顶页抬离期间主题投影最大不透明度（低 alpha 轻量投影）。
  static const double shadowMaxOpacity = 0.16;

  /// 投影模糊半径（逻辑像素，合理轻量）。
  static const double shadowBlurRadius = 16;

  /// 投影纵向偏移。
  static const double shadowOffsetY = 4;
}

/// 顶页一帧的呈现参数。
class PageDeckTopFrame {
  const PageDeckTopFrame({
    required this.offsetX,
    required this.offsetY,
    required this.scale,
    required this.opacity,
    required this.cornerRadius,
    required this.shadowOpacity,
  });

  /// 顶页静止：全屏满幅、无位移 / 圆角 / 投影、不透明。
  static const PageDeckTopFrame neutral = PageDeckTopFrame(
    offsetX: 0,
    offsetY: 0,
    scale: 1,
    opacity: 1,
    cornerRadius: BorderRadius.zero,
    shadowOpacity: 0,
  );

  /// 水平位移（逻辑像素，已按离场方向镜像）。
  final double offsetX;

  /// 垂直位移（逻辑像素；跟手时由纵向拖动映射，提交 / 取消回 0）。
  final double offsetY;

  final double scale;

  /// 整页透明度：跟手保持 1，提交阶段 1 → 0 淡出。
  final double opacity;

  final BorderRadius cornerRadius;

  /// 抬离投影不透明度（0..[PageDeckGeometry.shadowMaxOpacity]），由调用方乘主题
  /// `colorScheme.shadow`。
  final double shadowOpacity;
}

/// 父页一帧的呈现参数。
class PageDeckParentFrame {
  const PageDeckParentFrame({required this.scale, required this.scrimOpacity});

  /// 父页前景：scale 1、无压暗。
  static const PageDeckParentFrame neutral = PageDeckParentFrame(
    scale: 1,
    scrimOpacity: 0,
  );

  /// 父页被顶页完全盖住时的后退态：scale 0.95 + 5% 主题 scrim。
  static const PageDeckParentFrame covered = PageDeckParentFrame(
    scale: PageDeckGeometry.parentScaleStart,
    scrimOpacity: PageDeckGeometry.parentScrimStart,
  );

  final double scale;

  /// 主题 scrim 不透明度（0..[PageDeckGeometry.parentScrimStart]）。
  final double scrimOpacity;
}

/// Android 16 官方预测返回纯函数与 token。
abstract final class PageDeckMotion {
  const PageDeckMotion._();

  /// 官方 X 位移上限：`max(0, width / 20 - 8)` dp。
  static double xShiftLimit(double viewportWidth) => math.max(
    0,
    viewportWidth / PageDeckGeometry.shiftDivisionFactor -
        PageDeckGeometry.edgeMargin,
  );

  /// 官方 Y 位移上限：`max(0, height / 20 - 8)` dp。
  static double yShiftLimit(double viewportHeight) => math.max(
    0,
    viewportHeight / PageDeckGeometry.shiftDivisionFactor -
        PageDeckGeometry.edgeMargin,
  );

  /// 官方纵向拖动映射：`easeOut(|dy| / screenHeight) * sign * yShiftLimit`，
  /// 再 clamp 到 ±yShiftLimit（参考实现 `_getYShiftPosition`）。
  static double yShiftForDrag({
    required double startY,
    required double currentY,
    required double viewportHeight,
  }) {
    if (viewportHeight <= 0) return 0;
    final double limit = yShiftLimit(viewportHeight);
    final double raw = currentY - startY;
    if (raw == 0 || limit == 0) return 0;
    final double eased =
        Curves.easeOut.transform(
          clampDouble(raw.abs() / viewportHeight, 0, 1),
        ) *
        raw.sign *
        limit;
    return clampDouble(eased, -limit, limit);
  }

  /// 顶页跟手 / 取消回弹帧。
  ///
  /// [progress] 0 = 原位，1 = 官方预览终点（scale 0.90、xShift 达上限）；
  /// 取消弹簧允许轻微负过冲（scale 略大于 1、位移反向），但不夸张。圆角：
  /// 根栈优先 [deviceCornerRadii]，不可用时按进度映射 `0 → 32dp`；弹层内子页
  /// 使用 [PageDeckGeometry.maxCornerRadius] 的较小档位且始终忽略设备圆角。
  static PageDeckTopFrame topFrame({
    required double progress,
    required int direction,
    required Size viewport,
    required PageDeckGeometry geometry,
    double yShift = 0,
    BorderRadius? deviceCornerRadii,
  }) {
    final double p = clampDouble(progress, -0.25, 1.25);
    final double scale = clampDouble(
      1 - (1 - PageDeckGeometry.topScaleEnd) * p,
      0.88,
      1.03,
    );
    final double x = direction * xShiftLimit(viewport.width) * p;
    final double yLimit = yShiftLimit(viewport.height);
    final double y = clampDouble(yShift, -yLimit, yLimit);
    final double lift = clampDouble(p, 0, 1);
    final BorderRadius radius =
        geometry.useDisplayCornerRadii && deviceCornerRadii != null
        ? deviceCornerRadii
        : BorderRadius.circular(geometry.maxCornerRadius * lift);
    return PageDeckTopFrame(
      offsetX: x,
      offsetY: y,
      scale: scale,
      opacity: 1,
      cornerRadius: radius,
      shadowOpacity: PageDeckGeometry.shadowMaxOpacity * lift,
    );
  }

  /// 顶页提交帧（对齐 Flutter `_PredictiveBackSharedElementPageTransition`）。
  ///
  /// [commitFraction] 是已套用 [PageDeckGeometry.commitCurve] 的 0..1 进度。
  /// 从松手状态连续运动到离开方向 `screenHeight * 0.1`、yShift 回 0、scale 回 1、
  /// opacity 1 → 0；设备圆角路径保持常量，回退 / 弹层圆角随 bounce 回 0。
  static PageDeckTopFrame commitTopFrame({
    required double startProgress,
    required double startYShift,
    required double commitFraction,
    required int direction,
    required Size viewport,
    required PageDeckGeometry geometry,
    BorderRadius? deviceCornerRadii,
  }) {
    final double startP = startProgress;
    final double t = clampDouble(commitFraction, 0, 1);
    final double startX = direction * xShiftLimit(viewport.width) * startP;
    final double endX =
        direction *
        viewport.height *
        PageDeckGeometry.commitScreenHeightFraction;
    final double yLimit = yShiftLimit(viewport.height);
    final double startY = clampDouble(startYShift, -yLimit, yLimit);
    final double startScale = 1 - (1 - PageDeckGeometry.topScaleEnd) * startP;
    final bool useDevice =
        geometry.useDisplayCornerRadii && deviceCornerRadii != null;
    final BorderRadius radius = useDevice
        ? deviceCornerRadii
        : BorderRadius.circular(
            geometry.maxCornerRadius * clampDouble(startP, 0, 1) * (1 - t),
          );
    final double lift = clampDouble(startP, 0, 1) * (1 - t);
    return PageDeckTopFrame(
      offsetX: lerpDouble(startX, endX, t)!,
      offsetY: lerpDouble(startY, 0, t)!,
      scale: lerpDouble(startScale, 1, t)!,
      opacity: 1 - t,
      cornerRadius: radius,
      shadowOpacity:
          PageDeckGeometry.shadowMaxOpacity * clampDouble(lift, 0, 1),
    );
  }

  /// 父页帧：被盖住时 scale 0.95 + 5% 主题 scrim；随顶页离场回到 1 / 全亮。
  /// 无额外纵向位移、视差或错峰延迟（官方 shared element 规格）。
  static PageDeckParentFrame parentFrame({required double progress}) {
    final double p = clampDouble(progress, 0, 1);
    return PageDeckParentFrame(
      scale: lerpDouble(PageDeckGeometry.parentScaleStart, 1, p)!,
      scrimOpacity: PageDeckGeometry.parentScrimStart * (1 - p),
    );
  }

  /// 提交阶段父页进度：从松手时的 [startProgress] 线性跟随 eased commit 到 1。
  static double commitParentProgress({
    required double startProgress,
    required double commitFraction,
  }) {
    return lerpDouble(startProgress, 1, clampDouble(commitFraction, 0, 1))!;
  }
}

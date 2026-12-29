/// Page Deck 纵深导航的纯运动模型。
///
/// 页面压栈 = Z 轴纵深：顶页浮起并跟随手指/路由进度离场，父页从后退态展开。
/// 这里只产出每帧数值（位移、缩放、圆角、压暗），不依赖 BuildContext / Widget，
/// 供共享过渡实现与纯单测直接消费，参数调整也只改这一份。
///
/// 坐标约定（[PageDeckTopFrame] / [PageDeckParentFrame] 共用）：
/// - `progress` 0 = 顶页满幅静止、父页完全被盖住；1 = 顶页已送出屏外、父页回到前景。
/// - `direction` +1 = 顶页向屏幕右侧离场（LTR 的推入/返回方向），-1 = 向左（RTL 镜像）。
/// - 顶页 [PageDeckTopFrame.offsetX] 允许在跟手期间由调用方显式给出 1:1 手指位移；
///   缺省按进度映射到整屏宽度。
library;

import 'dart:ui' show Size, TextDirection, clampDouble;

import 'package:flutter/animation.dart';
import 'package:material_3_expressive/material_3_expressive.dart';

/// 页面过渡作用域的几何配方。
///
/// 根栈全屏页面与弹层内子页共用同一套运动参数，只收窄最大圆角（弹层内子页
/// 裁在弹层/卡片表面内，不出现比宿主更夸张的圆角）。
class PageDeckGeometry {
  const PageDeckGeometry({required this.maxCornerRadius});

  /// 静止全屏根栈页面：圆角最大到 `M3EShapes.extraLarge`（28）。
  static const PageDeckGeometry fullscreen = PageDeckGeometry(
    maxCornerRadius: M3EShapes.extraLarge,
  );

  /// 弹层 / 宽屏卡片内的子页：最大圆角收小一档，与宿主表面协调。
  static const PageDeckGeometry modal = PageDeckGeometry(
    maxCornerRadius: M3EShapes.large,
  );

  /// 顶页离场圆角上限（M3EShapes 档位）。
  final double maxCornerRadius;

  /// 顶页跟手/离场最大缩放降幅（1 → 0.88）。
  static const double topScaleDrop = 0.12;

  /// 父页被盖住时最大缩放降幅（1 → 0.94）。
  static const double parentScaleDrop = 0.06;

  /// 父页被盖住时压在父页上的主题 scrim 不透明度（约 18%）。
  static const double parentScrimOpacity = 0.18;

  /// 父页后退态纵向位移（略下移）。
  static const double parentShiftY = 10;

  /// 父页揭示时的水平视差比例（相对视口宽度，沿顶页离场方向缓慢追上）。
  static const double parentParallaxFraction = 0.04;

  /// 顶页圆角/缩放与父页展开的错峰：顶页先抬离，父页略晚跟上。
  static const double parentRevealDelay = 0.08;

  /// 顶页边缘 outline 高光目标不透明度（乘 [PageDeckTopFrame.edgeHighlight]）。
  static const double edgeHighlightOpacity = 0.85;
}

/// 顶页一帧的呈现参数。
class PageDeckTopFrame {
  const PageDeckTopFrame({
    required this.offsetX,
    required this.scale,
    required this.cornerRadius,
    required this.edgeHighlight,
  });

  /// 顶页静止：全屏满幅、无圆角、无高光。
  static const PageDeckTopFrame neutral = PageDeckTopFrame(
    offsetX: 0,
    scale: 1,
    cornerRadius: 0,
    edgeHighlight: 0,
  );

  /// 水平位移（逻辑像素，已带方向）。
  final double offsetX;

  /// 缩放（1 → 0.88；取消回弹允许轻微大于 1 的过冲）。
  final double scale;

  /// 圆角半径（0 → [PageDeckGeometry.maxCornerRadius]）。
  final double cornerRadius;

  /// 边缘分离度（0..1），由调用方乘主题 outline 色。
  final double edgeHighlight;
}

/// 父页一帧的呈现参数。
class PageDeckParentFrame {
  const PageDeckParentFrame({
    required this.offsetX,
    required this.offsetY,
    required this.scale,
    required this.scrimOpacity,
  });

  /// 父页前景：不缩放、不压暗、不位移。
  static const PageDeckParentFrame neutral = PageDeckParentFrame(
    offsetX: 0,
    offsetY: 0,
    scale: 1,
    scrimOpacity: 0,
  );

  final double offsetX;
  final double offsetY;
  final double scale;
  final double scrimOpacity;
}

/// Page Deck 纯函数与 token。
abstract final class PageDeckMotion {
  const PageDeckMotion._();

  /// 程序化推入 / 返回使用的 M3 曲线：同一纵深层级模型的正反向版本。
  ///
  /// `animationValue` 是路由 0（离屏/未进入）→ 1（静止）的线性值；返回值是
  /// 顶页离场进度（0 静止，1 离场）。推入用 `emphasizedDecelerate`（快入慢落），
  /// 返回反演用 `emphasizedAccelerate`（慢起快离），两者共用同一纵深配方。
  static double programmaticProgress({
    required double animationValue,
    required AnimationStatus status,
  }) {
    if (animationValue <= 0) return 1;
    if (animationValue >= 1) return 0;
    if (status == AnimationStatus.reverse) {
      return M3EMotion.emphasizedAccelerate.transform(1 - animationValue);
    }
    return 1 - M3EMotion.emphasizedDecelerate.transform(animationValue);
  }

  /// 程序化 / 返回键的方向：LTR 向右侧离场，RTL 镜像。
  static int directionOf(TextDirection textDirection) =>
      textDirection == TextDirection.rtl ? -1 : 1;

  /// 跟手时把手指水平位移约束在视口与离场方向内，保持 1:1。
  static double clampedDragOffset({
    required double rawDx,
    required int direction,
    required double viewportWidth,
  }) {
    if (direction > 0) return clampDouble(rawDx, 0, viewportWidth);
    return clampDouble(rawDx, -viewportWidth, 0);
  }

  /// 顶页帧：跟手/提交/程序化共用。
  ///
  /// [offsetX] 显式给定时严格使用（手指 1:1 位移）；否则按进度映射整屏宽度。
  /// 取消回弹的弹簧允许 [progress] 略微小于 0，此时缩放略大于 1、位移反向
  /// 轻微过冲；圆角与高光仍截断在 0..1。
  static PageDeckTopFrame topFrame({
    required double progress,
    required int direction,
    required Size viewport,
    required PageDeckGeometry geometry,
    double? offsetX,
  }) {
    final double p = clampDouble(progress, -0.25, 1.25);
    final double lift = clampDouble(p, 0, 1);
    final double scale = clampDouble(
      1 - PageDeckGeometry.topScaleDrop * p,
      0.84,
      1.03,
    );
    final double dx = offsetX ?? direction * viewport.width * p;
    return PageDeckTopFrame(
      offsetX: dx,
      scale: scale,
      cornerRadius: geometry.maxCornerRadius * lift,
      edgeHighlight: lift,
    );
  }

  /// 父页帧：被盖住时缩放 0.94、略下移、主题 scrim 压暗 18% 并带反向视差；
  /// 揭示时回到 1 / 0 / 0，并比顶页抬离略晚启动（错峰）。
  static PageDeckParentFrame parentFrame({
    required double progress,
    required int direction,
    required Size viewport,
  }) {
    final double delay = PageDeckGeometry.parentRevealDelay;
    final double lagged = clampDouble((progress - delay) / (1 - delay), 0, 1);
    final double reveal = M3EMotion.standard.transform(lagged);
    final double cover = 1 - reveal;
    return PageDeckParentFrame(
      offsetX:
          -direction *
          viewport.width *
          PageDeckGeometry.parentParallaxFraction *
          cover,
      offsetY: PageDeckGeometry.parentShiftY * cover,
      scale: 1 - PageDeckGeometry.parentScaleDrop * cover,
      scrimOpacity: PageDeckGeometry.parentScrimOpacity * cover,
    );
  }
}

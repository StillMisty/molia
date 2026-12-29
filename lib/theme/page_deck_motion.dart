/// 酷安式横滑预测返回的纯运动模型（ADR-0050）。
///
/// 配方来自 PLQ110（1272×2800，density 560，设备圆角 135px）上的 Coolapk 实测：
/// - 顶页：`offsetX = direction * width * p` 1:1 整屏横滑，无缩放 / 纵向位移 /
///   整页淡出 / 投影；过渡期间恒定裁剪为设备显示圆角（不可用时回退
///   `M3EShapes.extraLargeIncreased` 32dp），弹层内子页用较小的作用域上限恒定裁剪。
/// - 父页：`offsetX = -direction * width * 0.25 * (1 - p)` 视差；
///   主题 scrim `alpha = 0.5 * (1 - p)` 压在父页可视层内，无缩放 / 下移 / 错峰。
/// - 提交：顶页从松手位置滑到 `direction * width`，父页视差与遮罩同步到 0，
///   约 300ms `M3EMotion.emphasizedDecelerate`；取消用平台弹簧带速度回到 p=0。
/// - 程序化 push / pop 使用同一横滑模型：p 从 1→0（push）/ 0→1（pop），
///   时长 320ms；退场视觉方向只由 `Directionality` 决定（LTR +1 / RTL -1），
///   预测手势的 `swipeEdge` 只决定 p 从左缘还是右缘归一化。
/// - 预测手势 `touchOffset` 为 Android 物理像素：p 用绝对触摸位置与
///   `逻辑宽 × dpr` / 路由物理左边界归一化，不能使用系统 progress 或
///   `touch - startTouch`。
///
/// 这里只产出每帧数值，不依赖 BuildContext / Widget，供共享过渡实现与纯单测消费。
library;

import 'dart:ui' show Size, TextDirection, clampDouble;

import 'package:flutter/animation.dart' show Curve;
import 'package:flutter/painting.dart' show BorderRadius;
import 'package:material_3_expressive/material_3_expressive.dart';

/// 页面过渡作用域的几何配方。
///
/// 根栈全屏页面优先设备显示圆角，不可用时回退 32dp；弹层 / 宽屏卡片内子页
/// 保持较小的 `M3EShapes.large` 上限，避免超出宿主表面。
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

  /// 弹层 / 宽屏卡片内的子页：沿用小一档的 M3EShapes 上限，不套设备大圆角。
  static const PageDeckGeometry modal = PageDeckGeometry(
    maxCornerRadius: M3EShapes.large,
    useDisplayCornerRadii: false,
  );

  /// 顶页回退 / 弹层内子页的最大圆角。
  final double maxCornerRadius;

  /// 是否优先使用 `MediaQuery.displayCornerRadiiOf`。
  final bool useDisplayCornerRadii;

  /// 父页最大视差：屏宽的 25%（实测 1272 屏约 317px）。
  static const double parentParallaxFraction = 0.25;

  /// 父页被完全盖住时的主题 scrim 不透明度（实测 0.5×(1−p)）。
  static const double parentScrimOpacity = 0.5;

  /// 程序化 push / pop 时长。
  static const int slideMilliseconds = 320;

  /// 程序化 / 提交动画使用的 M3 曲线（emphasizedDecelerate）。
  static const Curve motionCurve = M3EMotion.emphasizedDecelerate;

  /// 程序化 push / pop 时长常量。
  static const Duration slideDuration = Duration(
    milliseconds: slideMilliseconds,
  );

  /// 预测提交落定时长（约 300ms，路由总时长 320ms 保留终帧）。
  static const int commitMilliseconds = 300;

  /// 预测提交动画。
  static const Duration commitDuration = Duration(
    milliseconds: commitMilliseconds,
  );
}

/// 顶页一帧的呈现参数。
class PageDeckTopFrame {
  const PageDeckTopFrame({required this.offsetX, required this.cornerRadius});

  /// 顶页静止：全屏满幅、无位移 / 圆角裁剪。
  static const PageDeckTopFrame neutral = PageDeckTopFrame(
    offsetX: 0,
    cornerRadius: BorderRadius.zero,
  );

  /// 水平位移（逻辑像素，已按离场方向镜像；1:1 跟随手指 / 满宽横滑）。
  final double offsetX;

  /// 恒定圆角（设备显示圆角或作用域上限）。
  final BorderRadius cornerRadius;
}

/// 父页一帧的呈现参数。
class PageDeckParentFrame {
  const PageDeckParentFrame({
    required this.offsetX,
    required this.scrimOpacity,
  });

  /// 父页前景：视差归零、无压暗。
  static const PageDeckParentFrame neutral = PageDeckParentFrame(
    offsetX: 0,
    scrimOpacity: 0,
  );

  /// 父页视差位移（逻辑像素，已带方向）。
  final double offsetX;

  /// 父页可视层内的主题 scrim 不透明度。
  final double scrimOpacity;
}

/// 酷安式横滑预测返回纯函数与 token。
abstract final class PageDeckMotion {
  const PageDeckMotion._();

  /// 页面退场视觉方向只由布局方向决定：LTR 恒 +1（向右滑出、父页向左视差），
  /// RTL 恒 -1；与触发边缘（左 / 右边缘）和程序化 push / pop 无关。
  static int visualDirection(TextDirection textDirection) =>
      textDirection == TextDirection.rtl ? -1 : 1;

  /// 预测手势的绝对物理坐标进度（只负责手势归一化，不决定视觉方向）：
  /// - `touchPhysicalX` 是 Android 传入的物理像素坐标（Flutter Android 预测返回
  ///   `touchOffset` 为物理像素，不是逻辑像素，也不是相对起点的 delta）；
  /// - 左边缘触发（[fromRight] = false）：
  ///   `(touchX - physicalLeft) / physicalWidth`；
  /// - 右边缘触发（[fromRight] = true）：
  ///   `(physicalLeft + physicalWidth - touchX) / physicalWidth`（向右缘内滑 p 增大）；
  /// - 结果 clamp 0..1，兼容弹层 / 宽屏卡片的非零物理左边界。
  static double touchProgress({
    required double touchPhysicalX,
    required double physicalLeft,
    required double physicalWidth,
    required bool fromRight,
  }) {
    if (physicalWidth <= 0) return 0;
    final double distance = fromRight
        ? physicalLeft + physicalWidth - touchPhysicalX
        : touchPhysicalX - physicalLeft;
    return clampDouble(distance / physicalWidth, 0, 1);
  }

  /// 程序化 push / pop 的离场进度：
  /// `p = 1 - M3EMotion.emphasizedDecelerate(animationValue)`。
  ///
  /// 路由动画 0（离屏）→ 1（静止）对应 p 1→0（推入）；反向返回 p 0→1。
  static double programmaticProgress({required double animationValue}) {
    final double a = clampDouble(animationValue, 0, 1);
    return 1 - PageDeckGeometry.motionCurve.transform(a);
  }

  /// 顶页帧：1:1 横滑 `offsetX = direction * width * p`；过渡期间恒定使用
  /// 设备显示圆角或作用域上限；无缩放 / 透明度 / 投影。
  static PageDeckTopFrame topFrame({
    required double progress,
    required int direction,
    required Size viewport,
    required PageDeckGeometry geometry,
    BorderRadius? deviceCornerRadii,
  }) {
    final double p = clampDouble(progress, 0, 1);
    final BorderRadius radius =
        geometry.useDisplayCornerRadii && deviceCornerRadii != null
        ? deviceCornerRadii
        : BorderRadius.circular(geometry.maxCornerRadius);
    return PageDeckTopFrame(
      offsetX: direction * viewport.width * p,
      cornerRadius: radius,
    );
  }

  /// 父页帧：视差 `-direction * width * 0.25 * (1 - p)` 与主题 scrim
  /// `0.5 * (1 - p)`；无缩放 / 纵向位移 / 错峰延迟。
  static PageDeckParentFrame parentFrame({
    required double progress,
    required int direction,
    required Size viewport,
  }) {
    final double p = clampDouble(progress, 0, 1);
    final double cover = 1 - p;
    return PageDeckParentFrame(
      offsetX:
          -direction *
          viewport.width *
          PageDeckGeometry.parentParallaxFraction *
          cover,
      scrimOpacity: PageDeckGeometry.parentScrimOpacity * cover,
    );
  }
}

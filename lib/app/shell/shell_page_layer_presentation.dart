/// 单个壳层 tab 页在共享轴过渡进度下的透明度与位移（纯函数）。
///
/// 单独成文件：形状配方是壳层页面过渡的唯一来源，接口测试直接 import 本文件
/// 即可验证，不需要挂载 `MyApp`；文件只依赖动画曲线，不进纯判定模块
/// （`shell_presentation.dart`）。
library;

import 'package:material_ui/material_ui.dart';

/// 页面层在共享轴 X 过渡里的角色。
enum ShellPageLayerRole {
  /// 不在过渡中，也不是选中页：不绘制、不参与布局。
  hidden,

  /// 稳态选中页：不偏移、全不透明。
  current,

  /// 过渡中的出发页：沿运动方向轻移并先行淡出。
  outgoing,

  /// 过渡中的目标页：从相反一侧轻移入场并随后淡入。
  incoming,
}

/// 共享轴 X 的轻位移幅度（Material shared axis X 的 30dp token）。
const double shellSharedAxisOffset = 30;

const Curve _moveCurve = Cubic(0.2, 0, 0, 1);
const Curve _outgoingFadeCurve = Cubic(0.3, 0, 0.8, 0.15);
const Curve _incomingFadeCurve = Cubic(0, 0, 0, 1);

/// 单页在过渡进度 [progress]（0..1）下的透明度与水平位移。
///
/// [travelSign] 是出发页内容的运动方向（+1 向右、-1 向左）；目标页从相反
/// 一侧入场，两页朝同一方向移动形成前后视差。只做位移与淡化，不叠加缩放 /
/// 旋转 / 阴影：稳态任一时刻的缩放都保持 1，共享封面锚点不会漂移。
///
/// [reduceMotion] 为真时取消位移，只保留随进度变化的淡化（点击切换由壳层
/// 直接落到稳态，不跑这条淡化）。
({double opacity, double offsetX}) shellPageLayerPresentation({
  required ShellPageLayerRole role,
  required double progress,
  required double travelSign,
  bool reduceMotion = false,
}) {
  if (role == ShellPageLayerRole.hidden) {
    return (opacity: 0, offsetX: 0);
  }
  if (role == ShellPageLayerRole.current) {
    return (opacity: 1, offsetX: 0);
  }
  final p = progress.clamp(0.0, 1.0);
  if (reduceMotion) {
    return (
      opacity: role == ShellPageLayerRole.incoming ? p : 1 - p,
      offsetX: 0,
    );
  }
  final move = _moveCurve.transform(p);
  if (role == ShellPageLayerRole.outgoing) {
    final fade = (p / 0.55).clamp(0.0, 1.0);
    return (
      opacity: 1 - _outgoingFadeCurve.transform(fade),
      offsetX: travelSign * shellSharedAxisOffset * move,
    );
  }
  final fade = ((p - 0.2) / 0.8).clamp(0.0, 1.0);
  return (
    opacity: _incomingFadeCurve.transform(fade),
    offsetX: -travelSign * shellSharedAxisOffset * (1 - move),
  );
}

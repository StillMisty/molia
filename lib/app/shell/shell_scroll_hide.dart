/// 底栏滚动隐藏的纯状态机与方向判定。
///
/// 把「什么时候隐藏 / 显示」与动画宿主分开：壳层只把经过过滤的用户拖动
/// 滚动增量喂给 [ShellScrollHideGate]，宿主只消费阶段与占位。方向阈值与
/// 首尾重置都在这里，避免在事件回调里散落魔法数。
library;

import 'package:flutter/widgets.dart';

/// 一次「当前页主纵向滚动」的用户拖动增量是否应参与底栏隐藏判定。
///
/// 返回用户拖动使列表内容向下滚动的像素（正 = 向下滚动 / 收起方向，负 =
/// 向上滚动 / 显示方向）；惯性 / 程序滚动（`dragDetails == null`）、过度滚动
/// 与下拉刷新（`outOfRange`）、横向滚动、嵌套内层列表以及零增量返回 null。
double? shellUserScrollDownwardPixels(ScrollNotification notification) {
  if (notification is! ScrollUpdateNotification ||
      notification.dragDetails == null ||
      notification.metrics.axis != Axis.vertical ||
      notification.metrics.outOfRange ||
      !isPrimaryVerticalScrollNotification(notification)) {
    return null;
  }
  final double? delta = notification.scrollDelta;
  if (delta == null || delta == 0) return null;
  return notification.metrics.axisDirection == AxisDirection.up
      ? -delta
      : delta;
}

/// 通知来源是否是页面主纵向滚动：跳过它自己的 Scrollable 后，若还有
/// 纵向 Scrollable 祖先，说明这是嵌套内层列表（横向 PageView 不算）。
bool isPrimaryVerticalScrollNotification(ScrollNotification notification) {
  if (notification.metrics.axis != Axis.vertical) return false;
  var skippedOrigin = false;
  var nestedVertical = false;
  notification.context?.visitAncestorElements((element) {
    final widget = element.widget;
    if (widget is Scrollable) {
      if (!skippedOrigin) {
        skippedOrigin = true;
        return true;
      }
      if (widget.axisDirection == AxisDirection.up ||
          widget.axisDirection == AxisDirection.down) {
        nestedVertical = true;
        return false;
      }
    }
    return true;
  });
  return !nestedVertical;
}

/// 底栏宿主的一次期望变化。
enum ShellScrollHideDirective { none, hide, show }

/// 底栏宿主的阶段：占位只在落定时改变，滑动动画中仍保留原占位。
enum ShellBottomBarPhase { visible, hiding, hidden, showing }

/// 底栏宿主的纯布局状态。
@immutable
class ShellBottomBarLayout {
  const ShellBottomBarLayout(this.phase);

  static const visible = ShellBottomBarLayout(ShellBottomBarPhase.visible);
  static const hidden = ShellBottomBarLayout(ShellBottomBarPhase.hidden);

  final ShellBottomBarPhase phase;

  /// 是否给正文保留底栏高度（隐藏落定后释放，显示先恢复再滑入）。
  bool get reservesBarSpace => phase != ShellBottomBarPhase.hidden;

  /// 是否可点击 / 获得焦点 / 进入语义树（完全隐藏时退出）。
  bool get interactive => phase == ShellBottomBarPhase.visible;

  /// 期望的显隐变化对应的下一状态；已处于目标或过渡中时保持阶段。
  ShellBottomBarLayout desired(bool visible, {bool reduceMotion = false}) {
    if (visible) {
      if (phase == ShellBottomBarPhase.visible ||
          phase == ShellBottomBarPhase.showing) {
        return this;
      }
      return reduceMotion
          ? ShellBottomBarLayout.visible
          : const ShellBottomBarLayout(ShellBottomBarPhase.showing);
    }
    if (phase == ShellBottomBarPhase.hidden ||
        phase == ShellBottomBarPhase.hiding) {
      return this;
    }
    return reduceMotion
        ? ShellBottomBarLayout.hidden
        : const ShellBottomBarLayout(ShellBottomBarPhase.hiding);
  }

  /// 当前滑动动画结束后的落定状态。
  ShellBottomBarLayout animationCompleted() => switch (phase) {
    ShellBottomBarPhase.hiding => ShellBottomBarLayout.hidden,
    ShellBottomBarPhase.showing => ShellBottomBarLayout.visible,
    _ => this,
  };
}

/// 用户拖动纵向滚动时的防抖门：只有同一方向累计超过阈值才产生一次指令。
///
/// 只接收「当前页主纵向滚动 + 用户拖动（dragDetails != null）+ 非过度滚动」
/// 的增量；惯性、程序滚动、下拉刷新 / 边缘回弹与横向滚动在壳层入口已过滤。
class ShellScrollHideGate {
  /// 触发隐藏 / 显示的累计位移阈值（逻辑像素）。
  static const double threshold = 24;

  double _accumulated = 0;
  int _direction = 0;

  /// 重置当前拖动累计（滚动结束 / 切换页面 / 手势取消）。
  void reset() {
    _accumulated = 0;
    _direction = 0;
  }

  /// 处理一帧用户拖动增量（[downwardPixels] 正 = 列表内容向下滚动 / 用户向上滑）。
  ///
  /// [atTop] 为真时：向上滚即回顶，直接要求显示（隐藏态下立即恢复）。
  ShellScrollHideDirective onUserScroll({
    required double downwardPixels,
    required bool atTop,
    required bool currentlyHidden,
  }) {
    if (downwardPixels == 0) return ShellScrollHideDirective.none;
    final direction = downwardPixels > 0 ? 1 : -1;
    if (atTop && direction < 0) {
      reset();
      return currentlyHidden
          ? ShellScrollHideDirective.show
          : ShellScrollHideDirective.none;
    }
    if (direction != _direction) {
      _direction = direction;
      _accumulated = 0;
    }
    _accumulated += downwardPixels.abs();
    if (_accumulated < threshold) return ShellScrollHideDirective.none;
    reset();
    return direction > 0
        ? ShellScrollHideDirective.hide
        : ShellScrollHideDirective.show;
  }
}

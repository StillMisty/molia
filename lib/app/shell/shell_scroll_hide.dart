/// 底栏随滚动连续收起的滚动过滤与连续控制器。
///
/// 不再使用二值显隐阶段：滚动位移按像素 1:1 推进隐藏高度，松手后惯性继续
/// 推动，滚动结束时按最后方向收口到端点。控制器只通知底栏宿主，不触发壳层
/// 重建。
library;

import 'package:flutter/widgets.dart';
import 'package:material_3_expressive/material_3_expressive.dart';

/// 一次「当前页主纵向滚动」的滚动增量是否应参与底栏收起判定。
///
/// 返回使列表内容向下滚动的像素（正 = 向下滚动 / 收起方向，负 = 向上滚动 /
/// 显示方向）；过度滚动与下拉刷新（`outOfRange`）、横向滚动、嵌套内层列表
/// 以及零增量返回 null。默认只接受用户拖动；[includeMomentum] 为真时也接受
/// 拖动释放后的惯性滚动（由壳层在拖动会话内打开），程序滚动仍不经过这里。
double? shellUserScrollDownwardPixels(
  ScrollNotification notification, {
  bool includeMomentum = false,
}) {
  if (notification is! ScrollUpdateNotification ||
      (!includeMomentum && notification.dragDetails == null) ||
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

/// 底栏随滚动连续收起的控制器：像素级进度 + 收口动画。
///
/// [hiddenPixels] 在 `[0, barHeight]` 内；1px 滚动推进 / 回收 1px 隐藏高度。
/// 槽位高度、位移与安全区都由宿主根据该值计算；这里不依赖 BuildContext。
class ShellBottomBarController extends ValueNotifier<double> {
  ShellBottomBarController({required TickerProvider vsync})
    : _hidden = AnimationController.unbounded(vsync: vsync, value: 0),
      super(0) {
    _hidden.addListener(_onHiddenChanged);
  }

  final AnimationController _hidden;

  double _barHeight = 0;
  double _lastDirection = 0;

  /// 底栏完整高度（含底部安全区），由宿主实测回报。
  double get barHeight => _barHeight;

  /// 当前已隐藏的像素高度，夹在 `[0, barHeight]`。
  double get hiddenPixels => _barHeight <= 0 ? 0 : value.clamp(0.0, _barHeight);

  /// 0 = 完整显示，1 = 完整滑出。
  double get progress =>
      _barHeight <= 0 ? 0 : (hiddenPixels / _barHeight).clamp(0.0, 1.0);

  bool get isSettling => _hidden.isAnimating;

  void _onHiddenChanged() {
    final double next = _barHeight <= 0
        ? 0
        : _hidden.value.clamp(0.0, _barHeight);
    if (next != value) value = next;
  }

  /// 宿主实测高度变化时同步；保持当前进度比例，避免字号 / 窗口变化跳变。
  void setBarHeight(double height) {
    final double next = height.isFinite && height > 0 ? height : 0;
    if ((next - _barHeight).abs() <= 0.5) return;
    final double previousProgress = progress;
    final bool wasAnimating = _hidden.isAnimating;
    if (wasAnimating) _hidden.stop();
    _barHeight = next;
    final double target = (previousProgress * next).clamp(0.0, next);
    _hidden.value = target;
    _onHiddenChanged();
    if (wasAnimating && next > 0) {
      if (previousProgress >= 1 || target <= 0) {
        // 已落定端点，无需重启。
      } else {
        _animateTo(
          _lastDirection > 0 ? next : (_lastDirection < 0 ? 0 : target),
          reduceMotion: false,
        );
      }
    }
  }

  /// 滚动增量推进：正 = 继续收起，负 = 回露；中途可立即反向。
  void onScrollPixels(double downwardPixels) {
    if (_barHeight <= 0 || downwardPixels == 0) return;
    _lastDirection = downwardPixels > 0 ? 1 : -1;
    if (_hidden.isAnimating) _hidden.stop();
    final double next = (_hidden.value + downwardPixels).clamp(0.0, _barHeight);
    if ((_hidden.value - next).abs() > 0.01) {
      _hidden.value = next;
    }
  }

  /// 滚动结束：部分隐藏时按最后方向补完到收起 / 显示端点。
  void endScroll({bool reduceMotion = false}) {
    if (_barHeight <= 0) return;
    final double current = hiddenPixels;
    if (current <= 0.5 || current >= _barHeight - 0.5) return;
    final double target = switch (_lastDirection) {
      > 0 => _barHeight,
      < 0 => 0,
      _ => current >= _barHeight / 2 ? _barHeight : 0,
    };
    _animateTo(target, reduceMotion: reduceMotion);
  }

  /// 交互恢复显示（切页、回顶、打开设置 / 搜索等）。
  void reveal({bool reduceMotion = false, bool animate = true}) {
    _lastDirection = -1;
    if (_hidden.value <= 0.5) return;
    if (!animate || reduceMotion || _barHeight <= 0) {
      _hidden.stop();
      _hidden.value = 0;
      return;
    }
    _animateTo(0, reduceMotion: false);
  }

  /// 立即清理隐藏态（设置关闭、切到导航轨 / 桌面骨架、页面可见性变化）。
  void reset() {
    _lastDirection = 0;
    if (_hidden.isAnimating) _hidden.stop();
    if (_hidden.value != 0) _hidden.value = 0;
  }

  void _animateTo(double target, {required bool reduceMotion}) {
    if (reduceMotion || _barHeight <= 0) {
      _hidden.stop();
      _hidden.value = target.clamp(0.0, _barHeight);
      return;
    }
    final double distance = (target - _hidden.value).abs();
    final double fraction = (distance / _barHeight).clamp(0.0, 1.0);
    final int totalMs = M3EMotion.medium2.inMilliseconds;
    final int ms = (totalMs * fraction).round().clamp(80, totalMs);
    _hidden.animateTo(
      target.clamp(0.0, _barHeight),
      duration: Duration(milliseconds: ms),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  void dispose() {
    _hidden.removeListener(_onHiddenChanged);
    _hidden.dispose();
    super.dispose();
  }
}

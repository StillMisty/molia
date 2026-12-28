/// 嵌套整页横向分页向壳层底栏切页交接的协议与滚动封装。
///
/// 只有壳层（移动底栏骨架）提供 [ShellSwipeHandoffScope]；资料库子 tab 与
/// 播放页内容分页把边界外溢的拖动增量交给它，普通轮播 / 横向卡片不接入。
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

/// 壳层提供的交接控制面：判断某方向是否有相邻可见目的地并路由边界位移。
abstract interface class ShellSwipeHandoff {
  /// 沿可见顺序 [direction]（+1 下一个 / -1 上一个）是否有外层相邻目的地。
  bool canHandoff(int direction);

  /// 外层交接是否正在驱动同一次手势。
  bool get handoffActive;

  /// 当前交接手势的外层方向（+1 下一个 / -1 上一个）；未接管时为 0。
  int get handoffDirection;

  /// 当前外层过渡进度（0..1）。
  double get handoffProgress;

  /// 外层页面宽度（进度与像素换算基准）。
  double get handoffExtent;

  /// 内层已到边界：继续沿 [direction] 推进外层 [distancePx]。
  void handoffAdvance({required int direction, required double distancePx});

  /// 外层接管后朝反方向收回 [distancePx]：先只退外层进度；外层归零后
  /// 多出的像素返回给内层继续滚动，并结束外层接管（不产生副作用）。
  double handoffRetreat({required int direction, required double distancePx});

  /// 当前手势松手（[velocityX] 为屏幕横向速度，px/s）。
  void handoffEnd({required double velocityX});

  /// 当前手势取消。
  void handoffCancel();
}

/// [ShellSwipeHandoff] 的作用域；桌面 / 导航轨骨架不提供，分页保持默认行为。
class ShellSwipeHandoffScope extends InheritedWidget {
  const ShellSwipeHandoffScope({
    super.key,
    required this.handoff,
    required super.child,
  });

  final ShellSwipeHandoff handoff;

  static ShellSwipeHandoff? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<ShellSwipeHandoffScope>()
      ?.handoff;

  @override
  bool updateShouldNotify(ShellSwipeHandoffScope oldWidget) =>
      !identical(handoff, oldWidget.handoff);
}

/// 可交接边缘不回弹、不摩擦的滚动物理：非交接边缘完全交回平台实现。
class ShellHandoffScrollPhysics extends ScrollPhysics {
  const ShellHandoffScrollPhysics({super.parent, required this.handoff});

  final ShellSwipeHandoff handoff;

  /// 没有交接作用域时返回 null，让 [PageView] 使用平台默认物理。
  static ScrollPhysics? maybeFor(BuildContext context) {
    final handoff = ShellSwipeHandoffScope.maybeOf(context);
    if (handoff == null) return null;
    return ShellHandoffScrollPhysics(handoff: handoff);
  }

  @override
  ShellHandoffScrollPhysics applyTo(ScrollPhysics? ancestor) =>
      ShellHandoffScrollPhysics(
        parent: buildParent(ancestor),
        handoff: handoff,
      );

  /// 拖动增量在滚动坐标里的方向：负 = 增大 pixels（下一个），正 = 上一个。
  static int _directionOfOffset(double offset) => offset < 0 ? 1 : -1;

  @override
  double applyPhysicsToUserOffset(ScrollMetrics position, double offset) {
    if (offset == 0) return 0;
    var remaining = offset;
    if (handoff.handoffActive) {
      final int activeDirection = handoff.handoffDirection;
      final int moveDirection = _directionOfOffset(offset);
      if (moveDirection == activeDirection) {
        // 外层已接管：继续沿外层方向只推进外层，内层钉在边界。
        if (handoff.handoffProgress < 1) {
          handoff.handoffAdvance(
            direction: activeDirection,
            distancePx: offset.abs(),
          );
        }
        return 0;
      }
      // 反向拉回：先把外层进度收回到 0，内层保持不动。
      final double leftover = handoff.handoffRetreat(
        direction: moveDirection,
        distancePx: offset.abs(),
      );
      if (leftover <= 0) return 0;
      remaining = offset.sign * leftover;
    }

    final int moveDirection = _directionOfOffset(remaining);
    if (!handoff.canHandoff(moveDirection)) {
      return super.applyPhysicsToUserOffset(position, remaining);
    }
    if (moveDirection > 0) {
      final double available = position.maxScrollExtent - position.pixels;
      final double magnitude = -remaining;
      if (available > 0 && magnitude <= available) {
        return super.applyPhysicsToUserOffset(position, remaining);
      }
      final double toBoundary = available > 0 ? available : 0.0;
      final double overflow = magnitude - toBoundary;
      if (overflow > 0) {
        handoff.handoffAdvance(direction: 1, distancePx: overflow);
      }
      // 内层先滚到边界；剩余位移全部交给外层，这里只返回内层可消费的部分。
      return -toBoundary;
    }
    final double available = position.pixels - position.minScrollExtent;
    final double magnitude = remaining;
    if (available > 0 && magnitude <= available) {
      return super.applyPhysicsToUserOffset(position, remaining);
    }
    final double toBoundary = available > 0 ? available : 0.0;
    final double overflow = magnitude - toBoundary;
    if (overflow > 0) {
      handoff.handoffAdvance(direction: -1, distancePx: overflow);
    }
    return toBoundary;
  }

  @override
  double applyBoundaryConditions(ScrollMetrics position, double value) {
    final bool atEnd = handoff.canHandoff(1);
    final bool atStart = handoff.canHandoff(-1);
    if (!atEnd && !atStart) {
      return super.applyBoundaryConditions(position, value);
    }
    if (atEnd) {
      if (position.maxScrollExtent <= position.pixels &&
          position.pixels < value) {
        return value - position.pixels;
      }
      if (position.pixels < position.maxScrollExtent &&
          position.maxScrollExtent < value) {
        return value - position.maxScrollExtent;
      }
    }
    if (atStart) {
      if (value < position.pixels &&
          position.pixels <= position.minScrollExtent) {
        return value - position.pixels;
      }
      if (value < position.minScrollExtent &&
          position.minScrollExtent < position.pixels) {
        return value - position.minScrollExtent;
      }
    }
    return super.applyBoundaryConditions(position, value);
  }

  @override
  bool shouldUpdate(covariant ShellHandoffScrollPhysics old) =>
      !identical(handoff, old.handoff) || super.shouldUpdate(old);
}

/// 包住参与交接的整页横向分页（`PageView`）：监听边界外溢与回退位移，
/// 并用原始指针跟踪松手速度。不拦截手势，也不改变正常分页行为。
class ShellHandoffRegion extends StatefulWidget {
  const ShellHandoffRegion({super.key, required this.child});

  final Widget child;

  @override
  State<ShellHandoffRegion> createState() => _ShellHandoffRegionState();
}

class _ShellHandoffRegionState extends State<ShellHandoffRegion> {
  int? _pointer;
  VelocityTracker? _tracker;

  void _onPointerDown(PointerDownEvent event) {
    if (_pointer != null) return;
    _pointer = event.pointer;
    _tracker = VelocityTracker.withKind(event.kind)
      ..addPosition(event.timeStamp, event.position);
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (event.pointer != _pointer) return;
    _tracker?.addPosition(event.timeStamp, event.position);
  }

  void _onPointerUp(PointerUpEvent event) {
    if (event.pointer != _pointer) return;
    _tracker?.addPosition(event.timeStamp, event.position);
    final velocityX =
        _tracker?.getVelocity().pixelsPerSecond.dx ??
        _tracker?.getVelocityEstimate()?.pixelsPerSecond.dx ??
        0;
    _pointer = null;
    _tracker = null;
    ShellSwipeHandoffScope.maybeOf(context)?.handoffEnd(velocityX: velocityX);
  }

  void _onPointerCancel(PointerCancelEvent event) {
    if (event.pointer != _pointer) return;
    _pointer = null;
    _tracker = null;
    ShellSwipeHandoffScope.maybeOf(context)?.handoffCancel();
  }

  @override
  Widget build(BuildContext context) {
    if (ShellSwipeHandoffScope.maybeOf(context) == null) {
      return widget.child;
    }
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _onPointerDown,
      onPointerMove: _onPointerMove,
      onPointerUp: _onPointerUp,
      onPointerCancel: _onPointerCancel,
      child: widget.child,
    );
  }
}

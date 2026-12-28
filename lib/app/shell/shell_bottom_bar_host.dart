/// 壳层底栏宿主：按实测高度 + 系统安全区占位，滑动隐藏只在落定后释放占位。
///
/// 不放在 `Scaffold.bottomNavigationBar` 里逐帧动画高度：正文的可用高度只在
/// 隐藏落定 / 显示开始这两个时刻改变一次；滑动过程中底栏在自身保留的槽内
/// 位移，不把页面逐帧重排。隐藏态保留系统底部安全区，同时退出点击、焦点与
/// 语义树。
library;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/motion_policy.dart';
import 'layout_skipping_offstage.dart';
import 'shell_scroll_hide.dart';

class ShellBottomBarHost extends StatefulWidget {
  const ShellBottomBarHost({
    super.key,
    required this.bar,
    required this.visible,
  });

  /// 底栏本体（`M3ENavigationBar`）；高度随字号 / 紧凑档 / 安全区变化。
  final Widget bar;

  /// 是否希望显示（滚动隐藏状态机 / 设置 / 切页恢复的期望值）。
  final bool visible;

  @override
  State<ShellBottomBarHost> createState() => _ShellBottomBarHostState();
}

class _ShellBottomBarHostState extends State<ShellBottomBarHost>
    with SingleTickerProviderStateMixin {
  /// 0 = 完全显示，1 = 完全滑出（隐藏）。
  late final AnimationController _slide;

  ShellBottomBarLayout _layout = ShellBottomBarLayout.visible;
  double _barHeight = 0;
  bool _syncing = false;

  @override
  void initState() {
    super.initState();
    _slide = AnimationController(
      vsync: this,
      duration: M3EMotion.medium2,
      value: widget.visible ? 0 : 1,
    )..addStatusListener(_onSlideStatus);
    _layout = const ShellBottomBarLayout(ShellBottomBarPhase.visible)
        .desired(widget.visible);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncDesired();
  }

  @override
  void didUpdateWidget(covariant ShellBottomBarHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncDesired();
  }

  void _syncDesired() {
    if (_syncing) return;
    final reduceMotion = reduceMotionOf(context);
    final ShellBottomBarLayout next = _layout.desired(
      widget.visible,
      reduceMotion: reduceMotion,
    );
    if (next.phase == _layout.phase) return;
    // 隐藏前先抓当前实测高度：自然布局下 Scaffold 刚测过底栏高度。
    if (next.phase == ShellBottomBarPhase.hiding && _barHeight <= 0) {
      _barHeight = _measuredHeightNow() ?? 0;
    }
    _syncing = true;
    setState(() => _layout = next);
    _syncing = false;
    if (next.phase == ShellBottomBarPhase.hiding) {
      _slide.forward();
    } else if (next.phase == ShellBottomBarPhase.showing) {
      _slide.reverse();
    } else if (next.phase == ShellBottomBarPhase.hidden) {
      _slide.value = 1;
    } else if (next.phase == ShellBottomBarPhase.visible) {
      _slide.value = 0;
    }
  }

  void _onSlideStatus(AnimationStatus status) {
    if (!mounted) return;
    if (status == AnimationStatus.completed &&
        _layout.phase == ShellBottomBarPhase.hiding) {
      setState(() => _layout = _layout.animationCompleted());
    } else if (status == AnimationStatus.dismissed &&
        _layout.phase == ShellBottomBarPhase.showing) {
      setState(() => _layout = _layout.animationCompleted());
    }
  }

  double? _measuredHeightNow() => _barKey.currentContext?.size?.height;

  final GlobalKey _barKey = GlobalKey(debugLabel: 'shellBottomBarMeasure');

  void _onBarMeasured(Size size) {
    // 只在稳态测量：过渡中换字号不改变占位，落定后自然布局再更新。
    if (_layout.phase != ShellBottomBarPhase.visible || _slide.value != 0) {
      return;
    }
    if ((size.height - _barHeight).abs() <= 0.5) return;
    if (!mounted) return;
    setState(() => _barHeight = size.height);
  }

  Widget _measured(Widget bar) =>
      _MeasureHeight(key: _barKey, onMeasured: _onBarMeasured, child: bar);

  Widget _gated(Widget bar, {required bool interactive}) => IgnorePointer(
    ignoring: !interactive,
    child: ExcludeFocus(
      excluding: !interactive,
      child: ExcludeSemantics(excluding: !interactive, child: bar),
    ),
  );

  @override
  void dispose() {
    _slide
      ..removeStatusListener(_onSlideStatus)
      ..dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final double safeBottom = M3ESafeArea.bottomOf(context);
    // 推出 / 滑入动画：底栏槽高度保持实测值（隐藏落定才收缩）。
    if (_layout.phase == ShellBottomBarPhase.hiding ||
        _layout.phase == ShellBottomBarPhase.showing) {
      final double height = _barHeight > 0 ? _barHeight : safeBottom;
      final double offset = _slide.value * height;
      return SizedBox(
        height: height,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: height,
              child: Transform.translate(
                offset: Offset(0, offset),
                child: _gated(
                  _measured(widget.bar),
                  interactive: _layout.interactive,
                ),
              ),
            ),
          ],
        ),
      );
    }
    if (_layout.phase == ShellBottomBarPhase.hidden) {
      // 隐藏落定：只保留系统底部安全区；底栏退出命中 / 焦点 / 语义且不布局。
      return SizedBox(
        height: safeBottom,
        child: LayoutSkippingOffstage(
          hidden: true,
          child: _gated(_measured(widget.bar), interactive: false),
        ),
      );
    }
    // 稳态：底栏自然高度决定占位（首帧无需预估，实际测得多少占多少）。
    return _measured(widget.bar);
  }
}

/// 在子级每次布局后回报实际尺寸（仅 post-frame 通知，不改布局）。
class _MeasureHeight extends SingleChildRenderObjectWidget {
  const _MeasureHeight({
    super.key,
    required this.onMeasured,
    required super.child,
  });

  final ValueChanged<Size> onMeasured;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMeasureHeight(onMeasured);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderMeasureHeight renderObject,
  ) {
    renderObject.onMeasured = onMeasured;
  }
}

class _RenderMeasureHeight extends RenderProxyBox {
  _RenderMeasureHeight(this.onMeasured);

  ValueChanged<Size> onMeasured;
  Size? _last;

  @override
  void performLayout() {
    super.performLayout();
    final Size current = size;
    if (_last == current) return;
    _last = current;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      onMeasured(current);
    });
  }
}

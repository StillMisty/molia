/// 壳层底栏宿主：按实测高度 + 系统安全区占位，随滚动进度连续收缩高度。
///
/// 隐藏像素直接映射为槽位减少与底栏下移：正文每帧按已收起高度获得空间，
/// 不再等动画落定才跳一次。完全隐藏时只保留底部安全区，同时退出布局、点击、
/// 焦点与语义树。宿主只监听控制器，不触发壳层重建。
library;

import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import 'layout_skipping_offstage.dart';
import 'shell_scroll_hide.dart';

class ShellBottomBarHost extends StatefulWidget {
  const ShellBottomBarHost({
    super.key,
    required this.controller,
    required this.bar,
    this.enabled = true,
  });

  /// 滚动隐藏的连续进度控制器（滚动、收口动画与交互恢复都由它驱动）。
  final ShellBottomBarController controller;

  /// 底栏本体（`M3ENavigationBar`）；高度随字号 / 紧凑档 / 安全区变化。
  final Widget bar;

  /// 设置 / 骨架是否启用滚动隐藏；关闭时立即按完整显示渲染。
  final bool enabled;

  @override
  State<ShellBottomBarHost> createState() => _ShellBottomBarHostState();
}

class _ShellBottomBarHostState extends State<ShellBottomBarHost> {
  double _barHeight = 0;

  final GlobalKey _barKey = GlobalKey(debugLabel: 'shellBottomBarMeasure');

  @override
  void didUpdateWidget(covariant ShellBottomBarHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller && _barHeight > 0) {
      widget.controller.setBarHeight(_barHeight);
    }
  }

  void _onBarMeasured(Size size) {
    if (!mounted) return;
    final double height = size.height;
    if (height <= 0) return;
    if ((height - _barHeight).abs() <= 0.5) return;
    setState(() => _barHeight = height);
    widget.controller.setBarHeight(height);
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

  Widget _buildBar(BuildContext context) {
    final double safeBottom = M3ESafeArea.bottomOf(context);
    final double fullHeight = _barHeight;
    if (fullHeight <= 0) {
      // 首帧自然测量：底栏自身高度决定槽位，下一帧起按进度布局。
      return _measured(widget.bar);
    }
    final double hidden = widget.enabled
        ? widget.controller.hiddenPixels.clamp(0.0, fullHeight)
        : 0.0;
    if (hidden <= 0.5) {
      return _measured(widget.bar);
    }
    if (hidden >= fullHeight - 0.5) {
      // 完全收起：只保留系统底部安全区；底栏退出布局 / 命中 / 焦点 / 语义。
      return SizedBox(
        height: safeBottom,
        child: LayoutSkippingOffstage(
          hidden: true,
          child: _gated(_measured(widget.bar), interactive: false),
        ),
      );
    }
    // 连续收起中：槽位随已隐藏高度收缩；底栏在槽内下移，超出部分裁掉。
    // 安全区高度是槽位下限，最后一段只把底栏退出安全区，不再压缩正文。
    final double slotHeight = math.max(safeBottom, fullHeight - hidden);
    final double barTop = slotHeight - fullHeight + hidden;
    return SizedBox(
      height: slotHeight,
      child: Stack(
        clipBehavior: Clip.hardEdge,
        children: [
          Positioned(
            left: 0,
            right: 0,
            top: barTop,
            height: fullHeight,
            child: _gated(_measured(widget.bar), interactive: false),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) => _buildBar(context),
    );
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

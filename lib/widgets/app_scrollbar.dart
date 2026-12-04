import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

/// M3E 覆盖式滚动条，替代 `material_ui` 的 `Scrollbar`。
///
/// 轨迹不占布局宽度，拇指常显（关闭淡出）；拖拇指 / 点轨道按滚动范围
/// 定位，行为对齐原先的 `Scrollbar(thumbVisibility: true, interactive: true)`。
/// 组件来自 material_3_expressive 1.2.4 起的 [M3EScrollbar]。
class AppScrollbar extends StatelessWidget {
  const AppScrollbar({
    super.key,
    required this.controller,
    required this.child,
  });

  /// 滚动视图自己的控制器；拖拽 / 轨道点击都换算到它的 position。
  final ScrollController controller;

  /// 被装饰的滚动视图。
  final Widget child;

  void _scrollToFraction(double fraction) {
    if (!controller.hasClients) return;
    // M3EScrollbar 自身要求单一 position；这里再守一道，避免过渡帧里
    // 同一个控制器短暂挂多个滚动视图时拖动回调抛断言。
    if (controller.positions.length != 1) return;
    final ScrollPosition position = controller.position;
    if (!position.hasContentDimensions) return;
    controller.jumpTo(
      position.minScrollExtent +
          fraction.clamp(0.0, 1.0) *
              (position.maxScrollExtent - position.minScrollExtent),
    );
  }

  @override
  Widget build(BuildContext context) {
    return M3EScrollbar.interactive(
      controller: controller,
      isFadeEnabled: false,
      onThumbDrag: _scrollToFraction,
      onTrackPress: _scrollToFraction,
      child: child,
    );
  }
}

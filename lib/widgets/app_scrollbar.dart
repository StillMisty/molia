import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

/// M3E 覆盖式滚动条，作为 `material_ui` 的 `Scrollbar` 的统一替代。
///
/// 轨迹不占布局宽度，拇指常显（关闭淡出）；拖拇指 / 点轨道按滚动范围
/// 定位，行为对齐 `Scrollbar(thumbVisibility: true, interactive: true)`。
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
    return ScrollConfiguration(
      // 桌面平台的 `MaterialScrollBehavior` 会给每个纵向 Scrollable 再自动套
      // 一层原生 `Scrollbar`；`AppScrollbar` 自己就是滚动条，两层叠在一起
      // 会并排显示两根（收藏 / 队列 / 搜索 / 发现 / 详情分页都有这个列表）。
      behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
      child: M3EScrollbar.interactive(
        controller: controller,
        isFadeEnabled: false,
        onThumbDrag: _scrollToFraction,
        onTrackPress: _scrollToFraction,
        child: child,
      ),
    );
  }
}

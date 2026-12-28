/// 可向壳层底栏交接边界横向拖动的整页 tab 视图（资料库子 tab 使用）。
///
/// 与 M3ETabsView 一样按 [selectedIndex] 切页并在滑动落定时回调，但允许
/// 在边界处把同一手势的剩余位移交给外层（[ShellSwipeHandoffScope]）；
/// 没有交接作用域时保持平台默认行为。
library;

import 'package:flutter/widgets.dart';

import 'shell_swipe_handoff.dart';

class ShellHandoffTabsView extends StatefulWidget {
  const ShellHandoffTabsView({
    super.key,
    required this.selectedIndex,
    required this.onTabSelected,
    required this.children,
  }) : assert(children.length > 0, 'A tab view needs a child.');

  final int selectedIndex;
  final ValueChanged<int> onTabSelected;
  final List<Widget> children;

  @override
  State<ShellHandoffTabsView> createState() => _ShellHandoffTabsViewState();
}

class _ShellHandoffTabsViewState extends State<ShellHandoffTabsView> {
  late final PageController _page;

  int get _index {
    if (widget.children.isEmpty) return 0;
    return widget.selectedIndex.clamp(0, widget.children.length - 1);
  }

  @override
  void initState() {
    super.initState();
    _page = PageController(initialPage: _index);
  }

  @override
  void didUpdateWidget(covariant ShellHandoffTabsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedIndex == widget.selectedIndex) return;
    final int current = _page.hasClients
        ? (_page.page?.round() ?? _index)
        : _index;
    if (current == _index) return;
    _page.animateToPage(
      _index,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOut,
    );
  }

  @override
  void dispose() {
    _page.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ShellHandoffRegion(
      child: PageView(
        controller: _page,
        physics: ShellHandoffScrollPhysics.maybeFor(context),
        children: widget.children,
        onPageChanged: (int index) {
          if (index != widget.selectedIndex) {
            widget.onTabSelected(index);
          }
        },
      ),
    );
  }
}

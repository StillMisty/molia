import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:motor/motor.dart';

import '../services/haptics.dart';
import '../theme/motion_policy.dart';

/// 歌词/队列切换：小圆点指示器（选中态拉伸），无图标/文字。
///
/// 圆点占位极小，紧凑布局下也放得下；与 PageView 页码双向同步。
/// 点击未激活圆点切换页面；点击已激活圆点触发 [onActiveTap]（播放页用于
/// 展开/收起播放器）。
class LyricsQueueDots extends StatefulWidget {
  final List<PageData> pages;
  final PageController pageController;

  /// 点击「已激活」圆点的回调；为空时点击已激活圆点无动作。
  final VoidCallback? onActiveTap;

  /// 自定义切页回调：非空时接管**任意**圆点点击（包括激活圆点），由宿主
  /// 决定何时跳页 / 先展开内容页；为空时保持默认的 PageController 切页与
  /// [onActiveTap] 语义。
  final ValueChanged<int>? onPageTap;

  /// 外部选中的页下标：PageView 未挂载（紧凑矮窗口只显示播放器）时宿主用
  /// 它同步激活圆点；为空时跟随 [pageController] 当前页。
  final int? selectedPage;

  const LyricsQueueDots({
    super.key,
    required this.pages,
    required this.pageController,
    this.onActiveTap,
    this.onPageTap,
    this.selectedPage,
  });

  @override
  State<LyricsQueueDots> createState() => _LyricsQueueDotsState();
}

class _LyricsQueueDotsState extends State<LyricsQueueDots> {
  late int currentPage =
      widget.selectedPage ?? widget.pageController.initialPage;

  int get _activePage => widget.selectedPage ?? currentPage;

  @override
  void initState() {
    super.initState();
    widget.pageController.addListener(_onPageChange);
  }

  @override
  void didUpdateWidget(covariant LyricsQueueDots oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pageController != widget.pageController) {
      oldWidget.pageController.removeListener(_onPageChange);
      widget.pageController.addListener(_onPageChange);
    }
  }

  @override
  void dispose() {
    widget.pageController.removeListener(_onPageChange);
    super.dispose();
  }

  void _onPageChange() {
    final page = widget.pageController.page?.round() ?? currentPage;
    if (page != currentPage) {
      setState(() {
        currentPage = page;
      });
    }
  }

  void _selectPage(int index) {
    final custom = widget.onPageTap;
    if (custom != null) {
      HapticsService.lightImpact();
      custom(index);
      return;
    }
    if (index == _activePage) {
      // 再点已激活圆点：交给宿主（播放页 = 展开/收起切换）。
      widget.onActiveTap?.call();
      return;
    }
    HapticsService.lightImpact();
    if (reduceMotionOf(context)) {
      // 减弱动效：圆点切换直接换页，不跑整段 PageView 滑动。
      widget.pageController.jumpToPage(index);
      return;
    }
    widget.pageController.animateToPage(
      index,
      duration: M3EMotion.medium2,
      curve: M3EMotion.emphasizedDecelerate,
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final int activePage = _activePage;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var index = 0; index < widget.pages.length; index++)
          // 标题仅作为 tooltip / 无障碍描述保留（不占视觉空间）。
          M3ETooltip(
            message: widget.pages[index].title,
            child: Semantics(
              container: true,
              button: true,
              selected: index == activePage,
              label: widget.pages[index].title,
              onTap: () => _selectPage(index),
              excludeSemantics: true,
              child: GestureDetector(
                // translucent：圆点浮在内容上，点击选中响应、同时让横向滑动
                // 继续传给下方 PageView（opaque 会把翻页手势吃掉）。
                behavior: HitTestBehavior.translucent,
                excludeFromSemantics: true,
                onTap: () => _selectPage(index),
                child: SizedBox(
                  width: 36,
                  height: 28,
                  child: Center(
                    child: _DotIndicator(
                      selected: index == activePage,
                      activeColor: scheme.primary,
                      // 未选中是「非激活」指示，用中性 onSurfaceVariant
                      // （不抢强调色）。
                      inactiveColor: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// 单个圆点：选中宽度 8 → 18，颜色与宽度同源派生。
///
/// 宽度是 spatial 变化 → motor standard spatial 弹簧（选中/取消切换带速度
/// 续跑）；颜色按同一进度插值，保证拉伸与变色同帧一致。
class _DotIndicator extends StatefulWidget {
  const _DotIndicator({
    required this.selected,
    required this.activeColor,
    required this.inactiveColor,
  });

  final bool selected;
  final Color activeColor;
  final Color inactiveColor;

  @override
  State<_DotIndicator> createState() => _DotIndicatorState();
}

class _DotIndicatorState extends State<_DotIndicator>
    with SingleTickerProviderStateMixin {
  late final SingleMotionController _progress = SingleMotionController(
    motion: const MaterialSpringMotion.standardSpatialDefault(),
    vsync: this,
    initialValue: widget.selected ? 1 : 0,
  );

  @override
  void didUpdateWidget(covariant _DotIndicator oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected != widget.selected) {
      _progress.animateTo(widget.selected ? 1 : 0);
    }
  }

  @override
  void dispose() {
    _progress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _progress,
      builder: (context, _) {
        final double t = _progress.value.clamp(0.0, 1.0);
        return Container(
          width: 8 + 10 * t,
          height: 8,
          decoration: BoxDecoration(
            borderRadius: M3EShapes.radiusExtraSmall,
            color: Color.lerp(widget.inactiveColor, widget.activeColor, t),
          ),
        );
      },
    );
  }
}

/// 队列/歌词页的页面数据。
class PageData {
  final String title;
  final IconData icon;
  final Widget page;

  PageData({required this.title, required this.icon, required this.page});
}

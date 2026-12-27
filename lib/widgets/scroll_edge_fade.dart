import 'package:material_ui/material_ui.dart';

/// 渐隐方向：不透明侧贴住哪条边。
enum FadeEdge {
  /// 不透明侧朝上：屏幕顶部 chrome、钉住表头下缘都用它。
  top,

  /// 不透明侧朝下：屏幕底部。
  bottom,

  /// 不透明侧朝左：横向滚动内容的左侧。
  left,

  /// 不透明侧朝右：横向滚动内容的右侧。
  right,
}

/// 滚动内容的边缘渐隐：用与页面同色的渐变覆盖层压住内容边缘，滚动时不硬切。
///
/// 为什么是 surface 覆盖层而不是 `ShaderMask + BlendMode.dstIn`：两者视觉等价
/// （页面背景就是 `colorScheme.surface`，mask 的 alpha 与覆盖层不透明度互补），
/// 但 ShaderMask 会给整块内容建立 saveLayer —— 滚动歌词 / 队列时每帧都要重新
/// 合成整块区域；覆盖层只是一次普通渐变绘制。
///
/// 覆盖层不参与手势（[IgnorePointer]）与语义（[ExcludeSemantics]），调用方把它
/// 叠在滚动内容之上的 [Stack] 里、用 [Positioned] 给出 [extent] 即可。不额外包
/// [RepaintBoundary]：调用点要么已有，要么不需要。
class ScrollEdgeFade extends StatelessWidget {
  const ScrollEdgeFade({
    super.key,
    required this.edge,
    required this.extent,
    this.color,
  });

  /// 不透明侧（渐变从这一侧开始向内衰减）。
  final FadeEdge edge;

  /// 渐隐带宽度 / 高度（dp）：由调用方按内容边距 / 安全区给出。
  final double extent;

  /// 覆盖色：默认 `colorScheme.surface`（页面背景色）。
  final Color? color;

  /// 4 档色标（从边缘侧到内侧）：先厚后薄，避免整条带子看起来像一层灰膜。
  static const List<double> _stops = [0, .3, .65, 1];

  /// 与 [_stops] 对应的不透明度：边缘完全不透明，向内衰减到全透明。
  static const List<double> _alphas = [1, .9, .45, 0];

  @override
  Widget build(BuildContext context) {
    final Color base = color ?? Theme.of(context).colorScheme.surface;
    final Alignment begin = switch (edge) {
      FadeEdge.top => Alignment.topCenter,
      FadeEdge.bottom => Alignment.bottomCenter,
      FadeEdge.left => Alignment.centerLeft,
      FadeEdge.right => Alignment.centerRight,
    };
    final Alignment end = switch (edge) {
      FadeEdge.top => Alignment.bottomCenter,
      FadeEdge.bottom => Alignment.topCenter,
      FadeEdge.left => Alignment.centerRight,
      FadeEdge.right => Alignment.centerLeft,
    };
    return IgnorePointer(
      child: ExcludeSemantics(
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              // 只翻转 begin / end：色标顺序始终「边缘 → 内侧」，
              // 四个方向共用同一组色标与不透明度。
              begin: begin,
              end: end,
              colors: [
                for (final double alpha in _alphas)
                  base.withValues(alpha: alpha),
              ],
              stops: _stops,
            ),
          ),
          child: const SizedBox.expand(),
        ),
      ),
    );
  }
}

/// 横向滚动内容的左右边缘渐隐包装：只在可继续向对应方向滚动时显示。
///
/// 直接包住横向 `SingleChildScrollView` / 列表即可；通过
/// [ScrollNotification] / [ScrollMetricsNotification] 读取同一份滚动度量，
/// 仅当左右可见性变化时更新局部 [ValueNotifier]，不重建滚动子树，也不在
/// 每个调用点手写 [ScrollEdgeFade] + 阈值判断。内容宽度 / 视口变化由
/// `ScrollMetricsNotification` 覆盖；覆盖层不参与手势与语义。
class HorizontalScrollEdgeFade extends StatefulWidget {
  const HorizontalScrollEdgeFade({
    super.key,
    required this.child,
    this.extent = 24,
    this.color,
    this.showLeft = true,
    this.showRight = true,
  });

  /// 横向滚动内容（通常为 `SingleChildScrollView(scrollDirection: Axis.horizontal)`）。
  final Widget child;

  /// 左右渐隐带宽度（dp）。
  final double extent;

  /// 覆盖色：默认跟随 `colorScheme.surface`。
  final Color? color;

  /// 是否允许显示左 / 右渐隐（例如只想要右侧时关掉 [showLeft]）。
  final bool showLeft;
  final bool showRight;

  @override
  State<HorizontalScrollEdgeFade> createState() =>
      _HorizontalScrollEdgeFadeState();
}

class _HorizontalScrollEdgeFadeState extends State<HorizontalScrollEdgeFade> {
  static const double _epsilon = 0.5;

  final ValueNotifier<({bool left, bool right})> _visible = ValueNotifier((
    left: false,
    right: false,
  ));

  @override
  void dispose() {
    _visible.dispose();
    super.dispose();
  }

  static ({bool left, bool right}) _visibilityFor(
    ScrollMetrics metrics, {
    required bool allowLeft,
    required bool allowRight,
  }) {
    if (!metrics.hasContentDimensions || !metrics.hasPixels) {
      return (left: false, right: false);
    }
    final before = metrics.extentBefore > _epsilon;
    final after = metrics.extentAfter > _epsilon;
    return switch (metrics.axisDirection) {
      AxisDirection.left => (
        left: allowLeft && after,
        right: allowRight && before,
      ),
      _ => (left: allowLeft && before, right: allowRight && after),
    };
  }

  void _update(ScrollMetrics metrics) {
    final next = _visibilityFor(
      metrics,
      allowLeft: widget.showLeft,
      allowRight: widget.showRight,
    );
    if (next != _visible.value) _visible.value = next;
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.depth == 0) _update(notification.metrics);
    return false;
  }

  bool _onMetrics(ScrollMetricsNotification notification) {
    if (notification.depth == 0) _update(notification.metrics);
    return false;
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.passthrough,
      children: [
        NotificationListener<ScrollNotification>(
          onNotification: _onScroll,
          child: NotificationListener<ScrollMetricsNotification>(
            onNotification: _onMetrics,
            child: widget.child,
          ),
        ),
        if (widget.showLeft)
          Positioned(
            left: 0,
            top: 0,
            bottom: 0,
            width: widget.extent,
            child: ValueListenableBuilder<({bool left, bool right})>(
              valueListenable: _visible,
              builder: (context, visible, _) => visible.left
                  ? ScrollEdgeFade(
                      edge: FadeEdge.left,
                      extent: widget.extent,
                      color: widget.color,
                    )
                  : const SizedBox.shrink(),
            ),
          ),
        if (widget.showRight)
          Positioned(
            right: 0,
            top: 0,
            bottom: 0,
            width: widget.extent,
            child: ValueListenableBuilder<({bool left, bool right})>(
              valueListenable: _visible,
              builder: (context, visible, _) => visible.right
                  ? ScrollEdgeFade(
                      edge: FadeEdge.right,
                      extent: widget.extent,
                      color: widget.color,
                    )
                  : const SizedBox.shrink(),
            ),
          ),
      ],
    );
  }
}

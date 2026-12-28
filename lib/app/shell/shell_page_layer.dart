part of 'app_shell.dart';

extension _ShellPageStackBuild on _MyAppState {
  /// 页面分层：共享轴 X 过渡（出发页轻移淡出，目标页从相反一侧入场）。
  ///
  /// 过渡中只布局当前页与目标页；目标页在确认前 `selected == false`，
  /// 不接收点击 / 焦点 / 语义，也停止对 provider 的订阅。
  Widget _buildPageStack() {
    final selected = _currentDestination;
    final tr = _transition;
    ShellPageLayerRole roleOf(ShellDestination destination) {
      if (tr != null) {
        if (destination == tr.to) return ShellPageLayerRole.incoming;
        if (destination == tr.from) return ShellPageLayerRole.outgoing;
        return ShellPageLayerRole.hidden;
      }
      return destination == selected
          ? ShellPageLayerRole.current
          : ShellPageLayerRole.hidden;
    }

    final double travelSign = tr == null
        ? 1
        : shellSharedAxisTravelSign(direction: tr.direction, isRtl: _isRtl);
    final bool reduceMotion = reduceMotionOf(context);
    final ordered = <ShellDestination>[];
    void add(ShellDestination destination) {
      if (!ordered.contains(destination)) ordered.add(destination);
    }

    for (final destination in ShellDestination.values) {
      if (destination != selected &&
          destination != tr?.from &&
          destination != tr?.to) {
        add(destination);
      }
    }
    if (tr != null) {
      add(tr.from);
      add(tr.to);
    } else {
      add(selected);
    }
    return Stack(
      children: [
        for (final destination in ordered)
          _ShellPageLayer(
            key: ValueKey(destination),
            frame: _pageFrames[destination]!,
            role: roleOf(destination),
            selected: destination == selected,
            travelSign: travelSign,
            animation: _tabTransition,
            reduceMotion: reduceMotion,
            child: _pages[destination]!,
          ),
      ],
    );
  }
}

/// 页面层的锚点抓取参考：未变换的页面槽位 + 过渡变换内的页面根。
///
/// 共享封面读取页内锚点时须经这两个参考盒剥离页面层的共享轴位移
/// （见 `steadyAnchorRectOf`）。
class _ShellPageFrame {
  _ShellPageFrame(ShellDestination destination)
    : slotKey = GlobalKey(debugLabel: 'shellPageSlot:$destination'),
      contentKey = GlobalKey(debugLabel: 'shellPageContent:$destination');

  final GlobalKey slotKey;
  final GlobalKey contentKey;
}

/// 单个 tab 页的分层包装：共享轴 X 过渡（轻位移 + 轻淡化，不缩放）。
///
/// `child` 为稳定实例：动画每帧只重建包装层，页面子树不重建（状态保持）。
/// 透明度 / 位移由 [shellPageLayerPresentation] 唯一计算。目标页在确认
/// 之前 `selected == false`：不接收点击 / 焦点 / 语义，也不订阅 provider；
/// 只有布局与 Ticker 参与预览。取消后角色回到 hidden，布局跳过并静音。
class _ShellPageLayer extends StatelessWidget {
  const _ShellPageLayer({
    super.key,
    required this.frame,
    required this.role,
    required this.selected,
    required this.travelSign,
    required this.animation,
    required this.reduceMotion,
    required this.child,
  });

  final _ShellPageFrame frame;
  final ShellPageLayerRole role;
  final bool selected;
  final double travelSign;
  final Animation<double> animation;
  final bool reduceMotion;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    // 过渡变换内的页面根：锚点映射回这里即可剥掉共享轴位移。
    final Widget content = SizedBox.expand(key: frame.contentKey, child: child);
    return AnimatedBuilder(
      animation: animation,
      child: content,
      builder: (context, child) {
        final presentation = shellPageLayerPresentation(
          role: role,
          progress: animation.value,
          travelSign: travelSign,
          reduceMotion: reduceMotion,
        );
        final active = role != ShellPageLayerRole.hidden;
        // 恒撑满 Stack：给页面层一个 tight 约束，让内部
        // LayoutSkippingOffstage 成为 relayout boundary。
        return SizedBox.expand(
          key: frame.slotKey,
          child: ShellPageVisibility(
            visible: selected,
            child: _PageSizeInputs(
              active: active,
              child: LayoutSkippingOffstage(
                hidden: !active,
                child: IgnorePointer(
                  ignoring: !selected,
                  child: ExcludeFocus(
                    excluding: !selected,
                    child: ExcludeSemantics(
                      excluding: !selected,
                      child: TickerMode(
                        enabled: active,
                        child: Opacity(
                          opacity: presentation.opacity,
                          child: Transform.translate(
                            offset: Offset(presentation.offsetX, 0),
                            child: child,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 页面级尺寸输入缓存：页面的 build 只依赖这一层，而不是窗口级的
/// [MediaQuery] / [AdaptiveLayoutScope] / [DesktopLayout]。
///
/// 隐藏页（`active == false`）继续收到最后一次可见时的尺寸输入，窗口 resize
/// 不会让它的 MediaQuery / 布局档位通知页面重建；重新可见时在本次 build 里
/// 换回当前值，并靠 `visible` 翻转通知一次。`active` 与 TickerMode 同源
/// （参与过渡的页面），过渡期间仍需按当前尺寸布局。
class _PageSizeInputs extends StatefulWidget {
  const _PageSizeInputs({required this.active, required this.child});

  final bool active;
  final Widget child;

  @override
  State<_PageSizeInputs> createState() => _PageSizeInputsState();
}

class _PageSizeInputsState extends State<_PageSizeInputs> {
  MediaQueryData? _media;
  AdaptiveLayout? _adaptive;

  /// 只留解析结果，不留 [DesktopLayout] 本身：InheritedWidget 持有整棵
  /// 外层子树，缓存它会让旧帧的 widget 树跟着页面一起常驻。
  ({bool isDesktopPlatform, double windowWidth, double railWidth})? _desktop;

  @override
  Widget build(BuildContext context) {
    // 这里刻意整份取 MediaQueryData：本层要把「当前值」或「隐藏时的旧快照」
    // 原样重新提供给页面，分面读取拼不回一个完整的 MediaQueryData。订阅由
    // 本层承担，页面只依赖内层缓存，窗口变化不会重建隐藏页；整树订阅是这
    // 一层的必要成本，已登记到 media_query_usage_test 白名单。
    final media = MediaQuery.of(context);
    final adaptive = AdaptiveLayoutScope.of(context);
    final desktop = DesktopLayout.of(context);
    // 重新可见时直接在本帧取当前值（不 setState）；隐藏期间只保留旧值。
    if (widget.active || _media == null) {
      _media = media;
      _adaptive = adaptive;
      _desktop = (
        isDesktopPlatform: desktop.isDesktopPlatform,
        windowWidth: desktop.windowWidth,
        railWidth: desktop.railWidth,
      );
    }
    final desktopValues = _desktop!;
    return MediaQuery(
      data: _media!,
      child: AdaptiveLayoutScope(
        layout: _adaptive!,
        visible: widget.active,
        child: DesktopLayout(
          isDesktopPlatform: desktopValues.isDesktopPlatform,
          windowWidth: desktopValues.windowWidth,
          railWidth: desktopValues.railWidth,
          visible: widget.active,
          child: widget.child,
        ),
      ),
    );
  }
}

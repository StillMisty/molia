/// 壳层顶栏：M3EAppBar.top（compact 档）+ 可选底部槽（移动骨架的顶栏进度条）。
///
/// 为什么不是裸 `AppBar`：壳层顶栏也要吃 M3E 的形状 / 状态层 / 动效口径，
/// 并把「工具行 56dp + 底部槽 + 状态栏明暗 + 窗口拖动」收在一个组件里，
/// 两套骨架的 `ShellChrome.appBar` 只负责给标题与动作。
library;

import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../services/window/window_chrome.dart';

/// 壳层顶栏：M3E 工具行（56dp）+ 可选底部槽。
///
/// 整条工具条（标题 + 按钮）放进 M3E 的 title 槽：桌面窗口控件是一整块可变
/// 宽的 Row（约 180dp），而 M3E 的 actions 只按 48dp/个预留标题宽度，直接
/// 放会与标题重叠。title 槽拿到的是「左 16dp / 右 4dp」的整宽，按钮由这一行
/// 自己排，宽度不再依赖 M3E 的预留规则（桌面骨架经 [titleInset] 把左缘从
/// 包内默认 16dp 收到 8dp）。
class ShellAppBar extends StatelessWidget implements PreferredSizeWidget {
  const ShellAppBar({
    super.key,
    required this.title,
    this.actions = const <Widget>[],
    this.actionsBuilder,
    this.bottom,
    this.toolbarHeight = defaultToolbarHeight,
    this.titleInset,
  });

  /// 顶栏标题（桌面 = 品牌区 + 空白拖动区；移动 = 曲目信息区）。
  final Widget title;

  /// 标题右侧的动作（骨架自己的按钮 + 共享的设置 / 窗口控件，见
  /// `ShellChrome._trailingActions`）。
  final List<Widget> actions;

  /// 按标题行实际可用宽生成 [actions]（微型策略判定用，如是否显示下一首）。
  ///
  /// 与 [actions] 互斥；回调收到的宽已扣除顶栏左右 inset 与安全区。
  final List<Widget> Function(double availableWidth)? actionsBuilder;

  /// 底部槽（移动骨架的顶栏进度条）；桌面骨架不传。
  final PreferredSizeWidget? bottom;

  /// M3E compact 档内容高度（`M3EAppBarTheme.defaults` 的 64 − 8）。
  ///
  /// 与 Flutter `kToolbarHeight`（56）一致：工具行高度是壳层对外承诺，测试按它
  /// 校验，改 M3E 档位时这里先红。
  static const double defaultToolbarHeight = 56;

  /// 本次构建的工具行高度：随系统字号放大（否则 200% 字号下标题块溢出）。
  final double toolbarHeight;

  /// 紧凑矮窗口（`AdaptiveLayout.isCompactShort`）的工具行基准高度。
  ///
  /// 比 [defaultToolbarHeight] 低 8dp 以在短视口让出正文预算；仍按系统
  /// 字号缩放，不改变默认 56dp 契约。
  static const double compactToolbarHeight = 48;

  /// 标题槽左内边距；null 用 M3E 包内默认值（16）。
  ///
  /// 桌面骨架把品牌胶囊贴到距窗口左缘 8dp，与工具行上下的 8dp 留白对齐；
  /// 移动骨架不传，继续跟随 `M3EAppBarTheme.titleInset`。
  final double? titleInset;

  @override
  Size get preferredSize =>
      Size.fromHeight(toolbarHeight + (bottom?.preferredSize.height ?? 0));

  @override
  Widget build(BuildContext context) {
    assert(actionsBuilder == null || actions.isEmpty);
    // M3EAppBar 自己不设置系统栏明暗（旧 AppBar 由 AppBarTheme 全局注入），
    // 这里补上本地声明：状态栏画在顶栏这一层之上，缺省时会回退到系统配色
    // （深色壁纸下图标可能看不见）。
    final overlay = Theme.of(context).appBarTheme.systemOverlayStyle;
    // 标题槽随系统字号放大，但仍夹在工具行内：默认 1x 下保持 44dp
    // （紧凑档 48dp 工具行同样不缩），大字号下按字号倍率增长避免标题裁切。
    final double textScale = MediaQuery.textScalerOf(context).scale(1.0);
    final double titleSlotHeight = (44 * (textScale < 1 ? 1 : textScale))
        .clamp(0.0, toolbarHeight)
        .toDouble();
    final Widget bar = M3EAppBar.top(
      density: M3EAppBarDensity.compact,
      toolbarHeight: toolbarHeight,
      // 壳层是根页面，永远不需要返回键；路由内的局部历史条目（如 M3E 下拉
      // 菜单打开时）会让 ModalRoute.canPop 变真，默认的 imply 会冒出返回箭头。
      automaticallyImplyLeading: false,
      // M3E 的标题槽按动作行扣掉上下留白：给内容一个明确高度，字号放大时
      // 由行内文本自己省略，不让标题块撑破工具行。
      //
      // 左右安全区只补在内容层：M3EAppBar 只处理 top，横屏的刘海 / 侧边系统栏
      // 会盖住品牌和右侧按钮；顶栏背景仍满宽绘制，不在挖孔两侧留色带。
      title: SizedBox(
        height: titleSlotHeight,
        child: SafeArea(
          top: false,
          bottom: false,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final rowActions =
                  actionsBuilder?.call(constraints.maxWidth) ?? actions;
              return Row(
                children: [
                  Expanded(child: title),
                  ...rowActions,
                ],
              );
            },
          ),
        ),
      ),
    );
    // 覆盖局部 M3EAppBarTheme：
    // - titleInset：移动骨架跟随包内默认值，桌面骨架才按自己的留白收窄；
    // - collapsedHeight：显式 toolbarHeight（随字号缩放）视为固定工具行，
    //   不让 M3E 把高于折叠档的高度当成 flexible 展开而扣掉标题槽（48×2
    //   字号下会只剩 28dp 导致标题列溢出）。compact 密度会再减
    //   compactHeightReduction，这里补回去，使 metrics.collapsedHeight 等于
    //   toolbarHeight（range = 0 → 标题槽占满整行）。
    final m3e = M3ETheme.of(context);
    final appBarTheme = m3e.appBarTheme;
    final Widget themedBar = M3EInheritedTheme(
      data: m3e.copyWith(
        appBarTheme: appBarTheme.copyWith(
          titleInset: titleInset,
          collapsedHeight: toolbarHeight + appBarTheme.compactHeightReduction,
        ),
      ),
      child: bar,
    );
    final Widget stack = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        themedBar,
        if (bottom != null)
          SizedBox(
            // 高度由底部槽自己声明，这里同样钉住：进度条本体 4dp 固定在 10dp
            // 槽内，play/pause 切换时整条不跳。
            height: bottom!.preferredSize.height,
            child: bottom,
          ),
      ],
    );
    // 顶栏整体是窗口拖动区（隐藏标题栏后唯一的拖动入口）：非桌面平台
    // WindowDragArea 是纯透传。
    return WindowDragArea(
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: overlay ?? const SystemUiOverlayStyle(),
        child: stack,
      ),
    );
  }
}

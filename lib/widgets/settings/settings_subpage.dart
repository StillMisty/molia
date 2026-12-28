import 'package:material_ui/material_ui.dart';

import '../app_page_padding.dart';
import '../app_sheet.dart';
import '../responsive.dart';
import 'settings_tiles.dart';

/// 设置域滚动正文的统一页边距：水平走 modal 响应式档位（compact 12 /
/// mobile 16 / tablet 20 / desktop 24），顶部 16、底部 32 留白。
///
/// 设置首屏、设置子页、统计 / 年度报告 / AI 页共用同一来源，避免各页写死
/// `EdgeInsets.fromLTRB(16, 8, 16, 32)` 后在宽屏 / 紧凑小窗出现两套对齐。
EdgeInsets settingsPagePadding(
  BuildContext context, {
  double top = kSettingsPadding,
  double bottom = kSettingsScrollBottomPadding,
}) {
  final base = appPagePadding(context, pageType: ResponsivePageType.modal);
  return EdgeInsets.fromLTRB(base.left, top, base.right, bottom);
}

/// 设置子页的统一 chrome：固定共享顶栏 + `Expanded` 滚动正文。
///
/// 设置子页活在设置弹层壳的内层 Navigator 里（见 `settings_sheet.dart` 与
/// `modal_page_navigator.dart`），不能像根导航器上的二级页那样交给
/// `ResponsiveNavigation.showSecondaryPage`；弹层内页面使用共享骨架，不叠
/// 整页 `Scaffold + M3EAppBar.top`，避免出现双层顶栏。顶栏、左侧返回与预测
/// 返回归属都由共享弹层骨架统一提供。
class SettingsSubPage extends StatelessWidget {
  /// 常规设置页：正文按顺序排进统一 padding 的 [ListView]。
  const SettingsSubPage({
    super.key,
    required this.title,
    this.leading = AppSheetLeading.auto,
    this.leadingKey,
    this.actions,
    required this.children,
    this.safeArea = false,
  }) : body = null;

  /// 自定义正文：加载 / 错误状态等由调用方决定，[body] 原样作为页面正文。
  ///
  /// 仍需要标准滚动正文时用 [SettingsSubPageList] 复用同一份 padding / ListView。
  const SettingsSubPage.body({
    super.key,
    required this.title,
    this.leading = AppSheetLeading.auto,
    this.leadingKey,
    this.actions,
    required this.body,
    this.safeArea = false,
  }) : children = null;

  final String title;

  /// 共享顶栏左侧按钮类型（缺省按当前层级解析）。
  final AppSheetLeading leading;

  /// 共享顶栏左侧按钮的稳定 Key（设置 / AI 首屏沿用既有定位）。
  final Key? leadingKey;
  final List<Widget>? actions;
  final List<Widget>? children;
  final Widget? body;

  /// 正文外再包一层 [SafeArea]（缓存管理页需要底部系统 inset 留白）。
  final bool safeArea;

  @override
  Widget build(BuildContext context) {
    final content = body ?? SettingsSubPageList(children: children!);
    final safeContent = safeArea
        ? SafeArea(top: false, left: false, right: false, child: content)
        : content;
    return AppSheetPage(
      title: title,
      leading: leading,
      actions: actions ?? const <Widget>[],
      leadingKey: leadingKey,
      child: safeContent,
    );
  }
}

/// 设置子页的标准滚动正文：`ListView` + [kSettingsPadding]。
///
/// [SettingsSubPage.body] 的调用方（FutureBuilder / Consumer / 条件加载态）
/// 用它在分支里保留与常规子页完全一致的滚动与内边距。
class SettingsSubPageList extends StatelessWidget {
  const SettingsSubPageList({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return ListView(padding: settingsPagePadding(context), children: children);
  }
}

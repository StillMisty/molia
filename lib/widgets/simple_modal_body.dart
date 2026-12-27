/// 简单弹层正文的共享骨架。
///
/// 定时关闭、来源分享、换封面等弹层的正文都是「可滚动的一列控件」；
/// 统一在这里补标准内边距、滚动与底部余量，弹层宿主（底部抽屉 / 对话框）
/// 已经消费安全区与键盘 inset，正文不再重复包 SafeArea。
library;

import 'package:material_ui/material_ui.dart';

import '../theme/app_spacing.dart';

/// 简单弹层正文的标准内边距：左右 16、顶部 8、底部 16。
const EdgeInsets kSimpleModalBodyPadding = EdgeInsets.fromLTRB(
  AppSpacing.lg,
  AppSpacing.sm,
  AppSpacing.lg,
  AppSpacing.lg,
);

/// 简单弹层的滚动正文：可选头部 + 一段纵向控件。
class SimpleModalBody extends StatelessWidget {
  const SimpleModalBody({
    super.key,
    required this.children,
    this.header,
    this.padding,
  });

  /// 正文控件，按顺序纵向排列并撑满可用宽度。
  final List<Widget> children;

  /// 正文之前的头部（如说明文案 / 预览）。
  final Widget? header;

  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final header = this.header;
    return SingleChildScrollView(
      padding: padding ?? kSimpleModalBodyPadding,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [?header, ...children],
      ),
    );
  }
}

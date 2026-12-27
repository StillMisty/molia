/// 页面级响应式内边距解析。
library;

import 'package:material_ui/material_ui.dart';

import 'responsive.dart';

/// 页面级水平内边距：按 [pageType] 走现有响应式档位（compact 12 / mobile 16 /
/// tablet 与 desktop 24）。
double appPageHorizontalPadding(
  BuildContext context, {
  ResponsivePageType pageType = ResponsivePageType.browse,
}) => context.layoutType(pageType).horizontalPadding;

/// 页面级内边距：水平取响应式档位，纵向由调用方给出（默认 0）。
EdgeInsets appPagePadding(
  BuildContext context, {
  ResponsivePageType pageType = ResponsivePageType.browse,
  double vertical = 0,
}) {
  final horizontal = appPageHorizontalPadding(context, pageType: pageType);
  return EdgeInsets.symmetric(horizontal: horizontal, vertical: vertical);
}

/// 全应用统一间距刻度。
library;

import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

/// 间距 token 与 [EdgeInsets] 构造助手。
///
/// 刻度与 `M3ESpacing.regular()` 对齐（4 / 8 / 12 / 16 / 24 / 32）；页面内边距
/// 仍由 `lib/widgets/app_page_padding.dart` 的 `appPagePadding` 经响应式档位
/// 解析，不在页面里写死宽屏/窄屏数字。
abstract final class AppSpacing {
  /// 4dp。
  static const double xs = 4;

  /// 8dp。
  static const double sm = 8;

  /// 12dp。
  static const double md = 12;

  /// 16dp。
  static const double lg = 16;

  /// 24dp。
  static const double xl = 24;

  /// 32dp。
  static const double xxl = 32;

  /// 与 M3E 间距 token 对齐的参考刻度。
  static const M3ESpacing m3e = M3ESpacing.regular();

  static EdgeInsets all(double value) => EdgeInsets.all(value);

  static EdgeInsets horizontal(double value) =>
      EdgeInsets.symmetric(horizontal: value);

  static EdgeInsets vertical(double value) =>
      EdgeInsets.symmetric(vertical: value);

  static EdgeInsets symmetric({double horizontal = 0, double vertical = 0}) =>
      EdgeInsets.symmetric(horizontal: horizontal, vertical: vertical);

  static EdgeInsets fromLTRB(
    double left,
    double top,
    double right,
    double bottom,
  ) => EdgeInsets.fromLTRB(left, top, right, bottom);
}

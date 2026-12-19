/// 紧贴锚点的 M3E 菜单入口：在极窄窗口里把菜单宽度夹进屏幕可用宽。
///
/// `showM3EMenu` 的默认宽度是 `anchor.width + 176`；222dp 小窗里 176 加锚点
/// 后会超过屏幕可用宽，placer 的宽度夹取上界小于下界而抛 `ArgumentError`。
/// 这里统一按主题的左右屏边距先夹一次 `preferredWidth`，让锚点按钮 / 菜单
/// 只决定「想多宽」，不再自己各写一套。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

/// 菜单在 [anchorContext] 所属屏幕上的安全 `preferredWidth`。
double clampedMenuPreferredWidth(
  BuildContext context, {
  required Rect anchor,
  double? preferredWidth,
}) {
  final theme = M3ETheme.of(context).menuTheme;
  final screen = MediaQuery.sizeOf(context);
  final available = math.max(0.0, screen.width - theme.screenEdgePadding * 2);
  final desired =
      preferredWidth ??
      (anchor.width + 176.0).clamp(theme.minWidth, theme.maxWidth);
  final upper = math.min(theme.maxWidth, available);
  if (upper <= 0) return desired;
  return desired.clamp(math.min(theme.minWidth, upper), upper).toDouble();
}

/// 以 [anchorContext] 的渲染盒为锚点打开宽度安全的 M3E 菜单。
///
/// 返回选中值；无锚点 / 关闭 / 点外部时返回 null。
Future<T?> showClampedM3EMenu<T>({
  required BuildContext anchorContext,
  required List<M3EMenuNode> children,
  M3EMenuAnchorPosition position = M3EMenuAnchorPosition.bottomEnd,
  double? preferredWidth,
}) {
  final anchor = m3eOverlayRectFor(anchorContext);
  if (anchor == null) return Future<T?>.value();
  return showM3EMenu<T>(
    context: anchorContext,
    anchor: anchor,
    position: position,
    preferredWidth: clampedMenuPreferredWidth(
      anchorContext,
      anchor: anchor,
      preferredWidth: preferredWidth,
    ),
    children: children,
  );
}

/// 兼容任意锚点的 M3E 菜单入口：参数形状与 [M3EMenu.entries] 一致，只把
/// 菜单宽度夹进屏幕可用范围；同一时刻只开一个菜单（重复点按忽略）。
class ClampedMenuEntries extends StatefulWidget {
  const ClampedMenuEntries({
    super.key,
    required this.anchorBuilder,
    required this.entries,
    this.position = M3EMenuAnchorPosition.bottomStart,
    this.onSelected,
  });

  final M3EMenuAnchorBuilder anchorBuilder;
  final List<M3EMenuEntry> entries;
  final M3EMenuAnchorPosition position;
  final ValueChanged<Object?>? onSelected;

  @override
  State<ClampedMenuEntries> createState() => _ClampedMenuEntriesState();
}

class _ClampedMenuEntriesState extends State<ClampedMenuEntries> {
  bool _open = false;

  Future<void> _openMenu(BuildContext anchorContext) async {
    if (_open) return;
    _open = true;
    final value = await showClampedM3EMenu<Object>(
      anchorContext: anchorContext,
      children: widget.entries,
      position: widget.position,
    );
    _open = false;
    if (!mounted || value == null) return;
    widget.onSelected?.call(value);
  }

  @override
  Widget build(BuildContext context) {
    return Builder(
      builder: (anchorContext) => widget.anchorBuilder(
        anchorContext,
        () => unawaited(_openMenu(anchorContext)),
      ),
    );
  }
}

/// 通用的 ⋮ / 溢出菜单按钮：外观与旧 [M3EMenu.entries] 锚点一致，只把菜单
/// 宽度夹进屏幕可用范围。
class ClampedMenuButton extends StatelessWidget {
  const ClampedMenuButton({
    super.key,
    required this.entries,
    required this.onSelected,
    required this.semanticLabel,
    this.position = M3EMenuAnchorPosition.bottomEnd,
    this.variant = M3EIconButtonVariant.standard,
    this.size = M3EIconButtonSize.md,
    this.visualSize,
    this.enabled = true,
    this.icon = const Icon(Icons.more_vert_rounded),
  });

  final List<M3EMenuEntry> entries;
  final ValueChanged<Object?> onSelected;
  final String semanticLabel;
  final M3EMenuAnchorPosition position;
  final M3EIconButtonVariant variant;
  final M3EIconButtonSize size;
  final Size? visualSize;
  final bool enabled;
  final Widget icon;

  @override
  Widget build(BuildContext context) {
    return ClampedMenuEntries(
      entries: entries,
      position: position,
      onSelected: onSelected,
      anchorBuilder: (_, open) => M3EIconButton(
        variant: variant,
        size: size,
        visualSize: visualSize,
        icon: icon,
        semanticLabel: semanticLabel,
        onPressed: enabled ? open : null,
      ),
    );
  }
}

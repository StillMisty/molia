/// 共享卡片 / 面板 / 透明交互表面。
library;

import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/app_spacing.dart';

/// [AppCard] 的表面角色。
///
/// [primary] / [grouped] 使用 `surfaceContainerHighest`（主内容与分组卡）；
/// [quiet] 使用 `surfaceContainerLow`（嵌入 / 次级内容）；[accent] / [hero]
/// 使用 `primaryContainer`（强调块，内容前景用 `onPrimaryContainer`）。
enum AppCardRole { primary, grouped, quiet, accent, hero }

/// [AppCard] 内边距档位：紧凑 12 / 标准 16 / 主视觉 20。
enum AppCardPadding {
  compact(AppSpacing.md),
  standard(AppSpacing.lg),
  hero(20);

  const AppCardPadding(this.value);

  final double value;

  EdgeInsets get insets => EdgeInsets.all(value);
}

/// 统一表面卡片：固定 `M3ECardVariant.filled`、圆角与顶栏高程都取卡片主题。
///
/// 纯黑模式（`surface == surfaceContainer`）下表面角色追加 `outlineVariant`
/// 细边框，避免卡片与页面底色融为一块；浅色 / 深色正常方案保持无边框。
class AppCard extends StatelessWidget {
  const AppCard({
    super.key,
    required this.child,
    this.role = AppCardRole.primary,
    this.padding = AppCardPadding.standard,
    this.paddingOverride,
    this.onPressed,
    this.onLongPress,
    this.enabled = true,
    this.semanticLabel,
    this.width,
    this.borderRadius,
    this.border,
    this.color,
  });

  final Widget child;

  /// 表面角色，决定底色与推荐前景色。
  final AppCardRole role;

  /// 内边距档位。
  final AppCardPadding padding;

  /// 覆盖 [padding] 档位，支持 0 内边距或非对称内边距（如
  /// `EdgeInsets.fromLTRB(16, 12, 14, 12)`）。
  final EdgeInsetsGeometry? paddingOverride;

  final VoidCallback? onPressed;
  final VoidCallback? onLongPress;

  /// 可交互卡片的启用态；禁用时保留外观并淡出。
  final bool enabled;

  final String? semanticLabel;
  final double? width;

  /// 覆盖默认卡片主题圆角。
  final BorderRadius? borderRadius;

  /// 覆盖纯黑模式的自动细边框。
  final BorderSide? border;

  /// 覆盖表面角色底色（调用方自行保证前景对比度）。
  final Color? color;

  /// 角色对应的表面底色。
  static Color backgroundColor(ColorScheme scheme, AppCardRole role) =>
      switch (role) {
        AppCardRole.primary ||
        AppCardRole.grouped => scheme.surfaceContainerHighest,
        AppCardRole.quiet => scheme.surfaceContainerLow,
        AppCardRole.accent || AppCardRole.hero => scheme.primaryContainer,
      };

  /// 角色对应的推荐前景色。
  static Color foregroundColor(ColorScheme scheme, AppCardRole role) =>
      switch (role) {
        AppCardRole.accent || AppCardRole.hero => scheme.onPrimaryContainer,
        AppCardRole.primary ||
        AppCardRole.grouped ||
        AppCardRole.quiet => scheme.onSurface,
      };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final cardTheme = M3ETheme.of(context).cardTheme;
    const variant = M3ECardVariant.filled;
    final surfaceRole =
        role == AppCardRole.primary ||
        role == AppCardRole.grouped ||
        role == AppCardRole.quiet;
    final pureBlack = _isPureBlack(scheme);
    final autoBorder = pureBlack && surfaceRole && color == null
        ? BorderSide(
            color: scheme.outlineVariant,
            width: cardTheme.outlineWidth,
          )
        : null;
    return M3ECard(
      variant: variant,
      color: color ?? backgroundColor(scheme, role),
      elevation: cardTheme.elevation(variant, hovered: false),
      borderRadius: borderRadius ?? cardTheme.borderRadius,
      border: border ?? autoBorder,
      padding: paddingOverride ?? padding.insets,
      width: width,
      enabled: enabled,
      onPressed: onPressed,
      onLongPress: onLongPress,
      semanticLabel: semanticLabel,
      child: child,
    );
  }
}

/// 浮层 / 搜索面板容器：统一 `surfaceContainerLow` 底色与超大圆角。
///
/// 纯黑模式下同样补 `outlineVariant` 细边框。面板只负责容器，不承担点击语义。
class AppPanel extends StatelessWidget {
  const AppPanel({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.symmetric(
      horizontal: AppSpacing.lg,
      vertical: AppSpacing.md,
    ),
    this.borderRadius,
    this.border,
    this.width,
  });

  /// 面板统一圆角（M3E extra large，28dp）。
  static const BorderRadius defaultBorderRadius = M3EShapes.radiusExtraLarge;

  final Widget child;

  final EdgeInsetsGeometry padding;

  final BorderRadius? borderRadius;

  final BorderSide? border;

  final double? width;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final cardTheme = M3ETheme.of(context).cardTheme;
    const variant = M3ECardVariant.filled;
    final pureBlack = _isPureBlack(scheme);
    final autoBorder = pureBlack
        ? BorderSide(
            color: scheme.outlineVariant,
            width: cardTheme.outlineWidth,
          )
        : null;
    return M3ECard(
      variant: variant,
      color: scheme.surfaceContainerLow,
      elevation: cardTheme.elevation(variant, hovered: false),
      borderRadius: borderRadius ?? defaultBorderRadius,
      border: border ?? autoBorder,
      padding: padding,
      width: width,
      focusable: false,
      child: child,
    );
  }
}

/// 透明交互壳：只借 [M3ECard] 的状态层 / 焦点环 / 键盘激活，不画表面。
///
/// 用于可点封面等需要套在任意内容外面的命中区；[borderRadius] 必须与内容
/// 裁切形状一致（圆形头像传 `BorderRadius.all(Radius.circular(size / 2))`）。
class AppTapSurface extends StatelessWidget {
  const AppTapSurface({
    super.key,
    required this.child,
    required this.onPressed,
    this.borderRadius = M3EShapes.radiusMedium,
    this.onLongPress,
    this.semanticLabel,
    this.size,
    this.enabled = true,
    this.trackHover = true,
    this.showFocusRing = true,
    this.showFocusFill = true,
  });

  final Widget child;

  final VoidCallback? onPressed;

  final VoidCallback? onLongPress;

  final BorderRadius borderRadius;

  final String? semanticLabel;

  /// 正方形触控面边长；null 时由宿主约束。
  final double? size;

  final bool enabled;

  final bool trackHover;
  final bool showFocusRing;
  final bool showFocusFill;

  @override
  Widget build(BuildContext context) {
    final cardTheme = M3ETheme.of(context).cardTheme;
    const variant = M3ECardVariant.filled;
    final card = M3ECard(
      variant: variant,
      color: Colors.transparent,
      elevation: cardTheme.elevation(variant, hovered: false),
      borderRadius: borderRadius,
      padding: EdgeInsets.zero,
      enabled: enabled,
      onPressed: onPressed,
      onLongPress: onLongPress,
      semanticLabel: semanticLabel,
      trackHover: trackHover,
      showFocusRing: showFocusRing,
      showFocusFill: showFocusFill,
      child: child,
    );
    final dimension = size;
    if (dimension == null) return card;
    return SizedBox.square(dimension: dimension, child: card);
  }
}

/// 纯黑方案判定：深色下 surface 系列被 `applyPureBlackScheme` 覆盖为纯黑且
/// 彼此相等。额外校验亮度为 0，避免普通方案里恰好 surface 与
/// surfaceContainer 同色时误判。
bool _isPureBlack(ColorScheme scheme) =>
    scheme.brightness == Brightness.dark &&
    scheme.surface == scheme.surfaceContainer &&
    scheme.surface.computeLuminance() == 0;

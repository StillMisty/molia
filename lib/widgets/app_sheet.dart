/// 共享底部弹层：统一宿主包装、焦点恢复、64dp 标题栏与安全区 / 键盘处理。
///
/// 所有底部弹层都经 [showAppSheet]（或更高层的 `showSimpleModal` /
/// `showPageModal`）打开：`AdaptiveLayoutScope.local` 按弹层自身约束解析
/// 档位、关闭后归还焦点、内容按 M3E 底部弹层安全区约定去掉重复 padding，
/// 标题栏固定使用 `fullScreenHeaderHeight` + `titleLarge` + `M3EDivider`。
library;

import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import 'adaptive_layout.dart';
import 'focus_restore.dart';

const double _kSheetHeaderHorizontalPadding = 16;

/// 底部弹层统一标题栏：可选关闭按钮 + 标题 + 行尾动作，底部 M3E 分隔线。
class AppSheetHeader extends StatelessWidget {
  const AppSheetHeader({
    super.key,
    this.title,
    this.showCloseButton = false,
    this.trailing,
    this.onClose,
  });

  final String? title;
  final bool showCloseButton;
  final Widget? trailing;

  /// 覆盖关闭按钮行为；缺省关闭当前弹层。
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final theme = M3ETheme.of(context);
    final l10n =
        AppLocalizations.of(context) ??
        lookupAppLocalizations(const Locale('zh'));
    final close = onClose ?? () => Navigator.of(context).pop();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: SizedBox(
            height: theme.bottomSheetTheme.fullScreenHeaderHeight,
            child: Padding(
              padding: EdgeInsetsDirectional.only(
                start: showCloseButton ? 8 : _kSheetHeaderHorizontalPadding,
                end: trailing != null ? 8 : _kSheetHeaderHorizontalPadding,
              ),
              child: Row(
                children: [
                  if (showCloseButton)
                    M3EIconButton(
                      variant: M3EIconButtonVariant.standard,
                      icon: const Icon(Icons.close_rounded),
                      semanticLabel: l10n.close,
                      onPressed: close,
                    ),
                  if (title != null)
                    Expanded(
                      child: Text(
                        title!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.typeScale.titleLarge.copyWith(
                          color: theme.colorScheme.onSurface,
                        ),
                      ),
                    ),
                  if (title == null && trailing == null) const Spacer(),
                  if (trailing != null) ...[
                    if (title != null || showCloseButton)
                      const SizedBox(width: 8),
                    trailing!,
                  ],
                ],
              ),
            ),
          ),
        ),
        const M3EDivider(),
      ],
    );
  }
}

/// 底部弹层内容骨架：统一标题栏 + 可伸缩正文。
///
/// 正文默认按内容高度展开；`fillHeight` 用于页面型弹层（整页内容撑满可用
/// 高度）。标题栏为 `null` 且不显示关闭按钮 / 行尾动作时直接透传正文。
class AppSheet extends StatelessWidget {
  const AppSheet({
    super.key,
    this.title,
    this.showCloseButton = false,
    this.trailing,
    this.onClose,
    this.fillHeight = false,
    required this.child,
  });

  final String? title;
  final bool showCloseButton;
  final Widget? trailing;
  final VoidCallback? onClose;
  final bool fillHeight;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final hasHeader = title != null || showCloseButton || trailing != null;
    if (!hasHeader) {
      return fillHeight ? SizedBox.expand(child: child) : child;
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppSheetHeader(
          title: title,
          showCloseButton: showCloseButton,
          trailing: trailing,
          onClose: onClose,
        ),
        if (fillHeight)
          Expanded(child: child)
        else
          Flexible(fit: FlexFit.loose, child: child),
      ],
    );
  }
}

/// 打开统一底部弹层。
///
/// [child] 是不含标题栏的弹层正文；标题、关闭按钮与行尾动作由 [AppSheet]
/// 统一渲染。默认在关闭后恢复打开前的焦点；已被外层包装的调用方（如
/// `ResponsiveNavigation` 的 modal 路由）可传 `restoreFocus: false`。
Future<T?> showAppSheet<T>(
  BuildContext context, {
  required Widget child,
  String? title,
  bool showCloseButton = false,
  Widget? trailing,
  VoidCallback? onClose,
  bool fillHeight = false,
  bool showDragHandle = true,
  bool isDismissible = true,
  bool enableDrag = true,
  M3EBottomSheetValue initialValue = M3EBottomSheetValue.expanded,
  Future<bool> Function()? onDismissRequest,
  M3EBottomSheetTheme? theme,
  M3EBottomSheetTheme Function(M3EBottomSheetTheme)? sheetThemeBuilder,
  bool restoreFocus = true,
}) {
  Future<T?> open() {
    final base = theme ?? M3ETheme.of(context).bottomSheetTheme;
    final resolved = sheetThemeBuilder?.call(base) ?? base;
    return M3EBottomSheet.show<T>(
      context,
      theme: resolved,
      initialValue: initialValue,
      showDragHandle: showDragHandle,
      isDismissible: isDismissible,
      enableDrag: enableDrag,
      onDismissRequest: onDismissRequest,
      builder: (sheetContext) => _AppSheetHost(
        child: AppSheet(
          title: title,
          showCloseButton: showCloseButton,
          trailing: trailing,
          onClose: onClose,
          fillHeight: fillHeight,
          child: child,
        ),
      ),
    );
  }

  return restoreFocus ? withFocusRestore(open) : open();
}

/// 弹层宿主包装：透明 Material 补 ink 祖先，去掉宿主已消费的安全区
/// padding 与 viewInsets（避免正文 SafeArea 双重留白），再用局部键盘 inset
/// 垫高内容；`AdaptiveLayoutScope.local` 按本层实际约束解析档位。
class _AppSheetHost extends StatelessWidget {
  const _AppSheetHost({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Material(
      type: MaterialType.transparency,
      child: Builder(
        builder: (context) {
          final keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
          return AdaptiveLayoutScope.local(
            child: MediaQuery.removeViewInsets(
              context: context,
              removeLeft: true,
              removeTop: true,
              removeRight: true,
              removeBottom: true,
              child: MediaQuery.removePadding(
                context: context,
                removeLeft: true,
                removeTop: true,
                removeRight: true,
                removeBottom: true,
                child: Padding(
                  padding: EdgeInsets.only(bottom: keyboardInset),
                  child: child,
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

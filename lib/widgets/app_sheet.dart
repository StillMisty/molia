/// 共享弹层：统一固定顶栏、宿主包装、焦点恢复、安全区 / 键盘处理。
///
/// 所有共享弹层（`showAppSheet` / `showSimpleModal` / `showPageModal`）与弹层内
/// 页面（设置、AI 推歌及其子页、统计日明细）都复用 [AppSheetHeader]：固定
/// 64dp 高度、`titleLarge` 单行省略、底部 `M3EDivider`、不透明表面；顶栏位于
/// 滚动区域之外（顶栏 + `Expanded` 正文），不叠加页面级状态栏 inset。
///
/// 左侧按钮由当前弹层层级自动决定：弹层首屏关闭（X），弹层内子页与从已有
/// 弹层打开的弹层返回（箭头）。按钮与系统返回 / 预测返回共用
/// [ModalChromeScope.popCurrentLayer] 解析的当前层动作，不在页面里硬编码
/// `rootNavigator.pop()`。
library;

import 'dart:async';

import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import 'adaptive_layout.dart';
import 'focus_restore.dart';

const double _kSheetHeaderHorizontalPadding = 16;

/// 弹层顶栏左侧按钮类型。
enum AppSheetLeading {
  /// 按当前层级自动解析：子页 / 嵌套弹层为返回，首屏为关闭。
  auto,
  close,
  back,
  none,
}

/// 当前弹层层级的上下文：嵌套标记、内层导航栈能否退子页，以及顶栏返回
/// 按钮与系统返回共用的当前层动作。
/// 调用方当前是否已在一个弹层 / 弹窗路由里（用于嵌套弹层左侧返回判定）。
///
/// 共享弹层作用域覆盖页面型弹层的内部 Navigator；直接位于弹层 / 对话框
/// PopupRoute 下的调用方再按路由类型兜底，避免只在「弹层里再开弹层」时漏判。
bool isNestedModalContext(BuildContext context) {
  if (ModalChromeScope.read(context) != null) return true;
  return ModalRoute.of(context) is PopupRoute;
}

class ModalChromeScope extends InheritedWidget {
  const ModalChromeScope({
    super.key,
    required this.nested,
    required this.popCurrentLayer,
    this.innerCanPop,
    required super.child,
  });

  /// 本弹层是否从已有弹层里再打开（用于首屏左侧按钮显示返回而不是关闭）。
  final bool nested;

  /// 最近的内层 Navigator 是否还能退回子页；非页面型弹层为 null。
  final bool Function()? innerCanPop;

  /// 与系统返回同源的当前层动作：先退子页，再关当前弹层，不连带下层。
  final Future<void> Function() popCurrentLayer;

  static ModalChromeScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ModalChromeScope>();

  static ModalChromeScope? read(BuildContext context) =>
      context.getInheritedWidgetOfExactType<ModalChromeScope>();

  @override
  bool updateShouldNotify(ModalChromeScope oldWidget) =>
      oldWidget.nested != nested ||
      oldWidget.popCurrentLayer != popCurrentLayer ||
      oldWidget.innerCanPop != innerCanPop;
}

/// 弹层统一顶栏：左侧关闭 / 返回 + 标题 + 行尾动作，底部 M3E 分隔线。
///
/// 顶栏固定使用 `fullScreenHeaderHeight`（64dp）、`titleLarge`、单行省略、
/// 不透明表面；左右安全边距由弹层宿主处理，本组件不读状态栏 inset。
class AppSheetHeader extends StatelessWidget {
  const AppSheetHeader({
    super.key,
    this.title,
    this.leading = AppSheetLeading.auto,
    this.showCloseButton = true,
    this.trailing,
    this.onLeading,
    this.leadingKey,
    this.onClose,
  });

  final String? title;

  /// 左侧按钮；缺省按 [ModalChromeScope] 自动解析。
  final AppSheetLeading leading;

  /// 兼容旧参数：左侧按钮不再允许隐藏（先后台自动解析仍会显示按钮）。
  final bool showCloseButton;

  final Widget? trailing;

  /// 覆盖左侧按钮行为；缺省执行当前层返回动作。
  final VoidCallback? onLeading;

  /// 左侧按钮稳定 Key（设置 / AI 首屏沿用既有测试定位）。
  final Key? leadingKey;

  /// 旧参数名，等价 [onLeading]。
  final VoidCallback? onClose;

  bool _useBackButton(BuildContext context) {
    if (leading == AppSheetLeading.back) return true;
    if (leading == AppSheetLeading.close) return false;
    final scope = ModalChromeScope.maybeOf(context);
    if (scope != null) {
      if (scope.innerCanPop?.call() ?? false) return true;
      return scope.nested;
    }
    final navigator = Navigator.maybeOf(context);
    return navigator?.canPop() ?? false;
  }

  void _handleLeading(BuildContext context) {
    final override = onLeading ?? onClose;
    if (override != null) {
      override();
      return;
    }
    final scope = ModalChromeScope.maybeOf(context);
    if (scope != null) {
      unawaited(scope.popCurrentLayer());
      return;
    }
    final navigator = Navigator.maybeOf(context);
    if (navigator != null) unawaited(navigator.maybePop());
  }

  @override
  Widget build(BuildContext context) {
    final theme = M3ETheme.of(context);
    final l10n =
        AppLocalizations.of(context) ??
        lookupAppLocalizations(const Locale('zh'));
    final resolvedLeading = leading == AppSheetLeading.none
        ? AppSheetLeading.none
        : (_useBackButton(context)
              ? AppSheetLeading.back
              : AppSheetLeading.close);
    final Widget? leadingButton = switch (resolvedLeading) {
      AppSheetLeading.close => M3EIconButton(
        key: leadingKey ?? const Key('appSheetCloseButton'),
        variant: M3EIconButtonVariant.standard,
        icon: const Icon(Icons.close_rounded),
        semanticLabel: l10n.close,
        onPressed: () => _handleLeading(context),
      ),
      AppSheetLeading.back => M3EIconButton(
        key: leadingKey ?? const Key('appSheetBackButton'),
        variant: M3EIconButtonVariant.standard,
        icon: const Icon(Icons.arrow_back_rounded),
        semanticLabel: l10n.backButton,
        onPressed: () => _handleLeading(context),
      ),
      _ => null,
    };
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ColoredBox(
          color: theme.colorScheme.surface,
          child: Semantics(
            header: true,
            child: SizedBox(
              height: theme.bottomSheetTheme.fullScreenHeaderHeight,
              child: Padding(
                padding: EdgeInsetsDirectional.only(
                  start: leadingButton != null
                      ? 8
                      : _kSheetHeaderHorizontalPadding,
                  end: trailing != null ? 8 : _kSheetHeaderHorizontalPadding,
                ),
                child: Row(
                  children: [
                    ?leadingButton,
                    if (title != null)
                      Expanded(
                        child: Text(
                          title!,
                          maxLines: 1,
                          softWrap: false,
                          overflow: TextOverflow.ellipsis,
                          style: theme.typeScale.titleLarge.copyWith(
                            color: theme.colorScheme.onSurface,
                          ),
                        ),
                      )
                    else
                      const Spacer(),
                    if (trailing != null) ...[
                      if (title != null || leadingButton != null)
                        const SizedBox(width: 8),
                      trailing!,
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
        const M3EDivider(),
      ],
    );
  }
}

/// 页面型弹层的共享页面骨架：固定顶栏 + `Expanded` 可滚动正文。
///
/// 设置、AI 推歌及其子页、统计日明细等弹层内页面统一使用它，不再用整页
/// `Scaffold + M3EAppBar.top`；顶栏与正文各自独立，正文不会从标题下透出。
class AppSheetPage extends StatelessWidget {
  const AppSheetPage({
    super.key,
    required this.title,
    required this.child,
    this.actions = const <Widget>[],
    this.leading = AppSheetLeading.auto,
    this.onLeading,
    this.leadingKey,
  });

  final String title;
  final Widget child;
  final List<Widget> actions;
  final AppSheetLeading leading;
  final VoidCallback? onLeading;
  final Key? leadingKey;

  @override
  Widget build(BuildContext context) {
    final trailing = actions.isEmpty
        ? null
        : Row(mainAxisSize: MainAxisSize.min, children: actions);
    return Material(
      type: MaterialType.transparency,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppSheetHeader(
            title: title,
            leading: leading,
            trailing: trailing,
            onLeading: onLeading,
            leadingKey: leadingKey,
          ),
          Expanded(child: child),
        ],
      ),
    );
  }
}

/// 底部弹层内容骨架：统一固定顶栏 + 可伸缩正文。
///
/// 正文默认按内容高度展开；`fillHeight` 用于页面型弹层（整页内容撑满可用
/// 高度）。`showHeader` 为 false 时由弹层内页面自己提供共享顶栏（页面型
/// 弹层已有自己的 [AppSheetPage] / 设置页骨架）。
class AppSheet extends StatelessWidget {
  const AppSheet({
    super.key,
    this.title,
    this.leading = AppSheetLeading.auto,
    this.showCloseButton = true,
    this.trailing,
    this.onLeading,
    this.leadingKey,
    this.onClose,
    this.showHeader = true,
    this.fillHeight = false,
    required this.child,
  });

  final String? title;
  final AppSheetLeading leading;
  final bool showCloseButton;
  final Widget? trailing;
  final VoidCallback? onLeading;
  final Key? leadingKey;
  final VoidCallback? onClose;
  final bool showHeader;
  final bool fillHeight;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!showHeader) {
      return fillHeight ? SizedBox.expand(child: child) : child;
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppSheetHeader(
          title: title,
          leading: leading,
          showCloseButton: showCloseButton,
          trailing: trailing,
          onLeading: onLeading ?? onClose,
          leadingKey: leadingKey,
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
/// [child] 是不含标题栏的弹层正文；标题、左侧关闭 / 返回按钮与行尾动作由
/// [AppSheet] 统一渲染。默认在关闭后恢复打开前的焦点；已被外层包装的调用方
/// （如 `ResponsiveNavigation` 的 modal 路由）可传 `restoreFocus: false`。
Future<T?> showAppSheet<T>(
  BuildContext context, {
  required Widget child,
  String? title,
  AppSheetLeading leading = AppSheetLeading.auto,
  bool showCloseButton = true,
  Widget? trailing,
  VoidCallback? onLeading,
  VoidCallback? onClose,
  Key? leadingKey,
  bool showHeader = true,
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
    final nested = isNestedModalContext(context);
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
      builder: (sheetContext) => ModalChromeScope(
        nested: nested,
        popCurrentLayer: () async {
          final navigator = Navigator.maybeOf(sheetContext);
          if (navigator != null) await navigator.maybePop();
        },
        child: _AppSheetHost(
          child: AppSheet(
            title: title,
            leading: leading,
            showCloseButton: showCloseButton,
            trailing: trailing,
            onLeading: onLeading,
            onClose: onClose,
            leadingKey: leadingKey,
            showHeader: showHeader,
            fillHeight: fillHeight,
            child: child,
          ),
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

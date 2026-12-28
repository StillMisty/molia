/// 共享弹窗基础设施：表单弹窗、确认弹窗与统一操作区。
///
/// 所有弹窗共用同一套宽度、root navigator 语义、提交防重入、错误展示位置
/// 与操作区顺序：取消在左（text），确认在右（filled）；危险动作使用
/// [settingsDestructiveAction]（error 文本），不再占用 filled 主按钮。
library;

import 'dart:async';

import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import 'app_inline_notice.dart';
import 'predictive_back.dart';
import 'responsive.dart';
import 'settings/tiles/settings_tiles_support.dart';

AppLocalizations _l10n(BuildContext context) =>
    AppLocalizations.of(context) ?? lookupAppLocalizations(const Locale('zh'));

/// 统一弹窗正文宽度：随窗口收窄，最大不超过 modal 档宽度。
///
/// 与 `settingsDialogWidth` 同口径，供非设置域共享弹窗复用。
double appDialogWidth(BuildContext context) {
  return MediaQuery.sizeOf(context).width * 0.9 <
          context.layoutType(ResponsivePageType.modal).modalWidth
      ? MediaQuery.sizeOf(context).width * 0.9
      : context.layoutType(ResponsivePageType.modal).modalWidth;
}

/// 弹窗底部操作区：取消（普通 text）+ 确认（filled / 危险 error 文本）。
///
/// [build] 返回可直接交给 `M3EDialog.actions` 的按钮列表；顺序固定为
/// 取消在前、确认在后，`destructive` 时确认改用 error 文字按钮。
class AppDialogActions {
  const AppDialogActions({
    required this.cancelLabel,
    required this.confirmLabel,
    this.onCancel,
    this.onConfirm,
    this.destructive = false,
    this.cancelKey,
    this.confirmKey,
  });

  final String cancelLabel;
  final String confirmLabel;
  final VoidCallback? onCancel;
  final VoidCallback? onConfirm;
  final bool destructive;
  final Key? cancelKey;
  final Key? confirmKey;

  List<Widget> build(BuildContext context) {
    final m3e = M3ETheme.of(context);
    final cancel = M3EButton.text(
      key: cancelKey,
      onPressed: onCancel,
      child: Text(cancelLabel),
    );
    final Widget confirm;
    if (destructive) {
      confirm = onConfirm == null
          ? M3EButton.text(
              key: confirmKey,
              onPressed: null,
              child: Text(
                confirmLabel,
                style: m3e.typeScale.labelLarge.copyWith(
                  color: m3e.colorScheme.error,
                ),
              ),
            )
          : settingsDestructiveAction(
              context,
              key: confirmKey,
              onPressed: onConfirm!,
              label: confirmLabel,
            );
    } else {
      confirm = M3EButton.filled(
        key: confirmKey,
        onPressed: onConfirm,
        child: Text(confirmLabel),
      );
    }
    return [cancel, confirm];
  }
}

/// 共享弹窗宿主：需要自定义 `M3EDialog` 结构（多动作 / 状态内容 / 专用
/// 交互）时仍从这里打开，集中承担 `M3EDialog.show` 与 `Builder` 上下文，
/// 避免页面直接调用低层实现。
Future<T?> showAppDialog<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  bool autofocusFirst = true,
  Future<bool> Function()? onDismissRequest,
}) {
  return M3EDialog.show<T>(
    context,
    barrierDismissible: barrierDismissible,
    autofocusFirst: autofocusFirst,
    onDismissRequest: onDismissRequest,
    dialog: Builder(
      builder: (routeContext) => PredictiveBackRoutePreview(
        previewEnabled: onDismissRequest == null,
        child: builder(routeContext),
      ),
    ),
  );
}

/// 确认弹窗（取消 / 确认）：返回用户是否确认，取消或关闭返回 false。
///
/// 危险操作传 `destructive: true`，确认按钮走 `settingsDestructiveAction`
/// 的 error 文字形态；弹窗固定挂 root navigator，关闭结果不依赖调用方页面
/// 所在的嵌套 Navigator。
Future<bool> showAppConfirmDialog(
  BuildContext context, {
  required String title,
  String? message,
  Widget? content,
  required String confirmLabel,
  String? cancelLabel,
  bool destructive = false,
  Key? confirmKey,
  Key? cancelKey,
  bool barrierDismissible = true,
  bool autofocusFirst = true,
  Future<bool> Function()? onDismissRequest,
}) async {
  assert(message != null || content != null, '确认弹窗需要 message 或 content');
  final l10n = _l10n(context);
  final result = await M3EDialog.show<bool>(
    context,
    barrierDismissible: barrierDismissible,
    autofocusFirst: autofocusFirst,
    onDismissRequest: onDismissRequest,
    dialog: Builder(
      builder: (dialogContext) {
        final navigator = Navigator.of(dialogContext, rootNavigator: true);
        return PredictiveBackRoutePreview(
          previewEnabled: onDismissRequest == null,
          child: M3EDialog(
            titleMaxLines: 2,
            title: title,
            content: SizedBox(
              width: appDialogWidth(dialogContext),
              child: content ?? Text(message!),
            ),
            actions: AppDialogActions(
              cancelLabel: cancelLabel ?? l10n.cancel,
              confirmLabel: confirmLabel,
              cancelKey: cancelKey,
              confirmKey: confirmKey,
              destructive: destructive,
              onCancel: () => navigator.pop(false),
              onConfirm: () => navigator.pop(true),
            ).build(dialogContext),
          ),
        );
      },
    ),
  );
  return result == true;
}

/// 表单弹窗控制器：提交防重入、错误位置与动态状态读写。
class AppFormDialogController<T> {
  AppFormDialogController._(this._host);

  final _AppFormDialogState<T> _host;

  bool get isSubmitting => _host._submitting;
  bool get isClosed => _host._closed;
  bool get submitEnabled => _host._submitEnabled;
  String? get errorText => _host._errorText;

  /// 显式启用 / 禁用确认按钮（可配合 [setState] 在输入变化时更新）。
  void setSubmitEnabled(bool value) {
    if (_host._submitEnabled == value) return;
    _host._submitEnabled = value;
    _host._rebuild();
  }

  /// 设置表单级错误文案；显示在正文下方统一错误提示位。
  void setError(String? message) => _host._setError(message);

  void clearError() => setError(null);

  /// 在表单内部做一次受控重建。
  void setState([VoidCallback? mutate]) => _host._rebuild(mutate);

  /// 触发一次提交（与确认按钮 / 回车共用同一防重入守卫）。
  Future<void> submit() => _host._submit();

  /// 关闭弹窗并返回结果；重复调用忽略。
  void close([T? result]) => _host._close(result);
}

/// 统一表单弹窗：标题 / 副标题、可滚动正文、统一宽度、键盘 inset、
/// 提交防重入、正文下方错误提示与取消 / 确认操作区。
class AppFormDialog<T> extends StatefulWidget {
  const AppFormDialog({
    super.key,
    required this.title,
    this.subhead,
    required this.contentBuilder,
    required this.onSubmit,
    required this.confirmLabel,
    this.confirmLabelBuilder,
    this.cancelLabel,
    this.destructive = false,
    this.confirmKey,
    this.cancelKey,
    this.leadingActionBuilder,
    this.confirmEnabledBuilder,
    this.initialSubmitEnabled = true,
  });

  final String title;
  final String? subhead;
  final Widget Function(
    BuildContext context,
    AppFormDialogController<T> controller,
  )
  contentBuilder;

  /// 提交回调；成功时调用 `controller.close(result)`，校验失败可调用
  /// `controller.setError(...)` 或保持打开。抛出的异常统一映射为通用
  /// `operationFailed`，不向用户展示原始异常字符串。
  final Future<void> Function(AppFormDialogController<T> controller) onSubmit;

  final String confirmLabel;
  final String Function(
    BuildContext context,
    AppFormDialogController<T> controller,
  )?
  confirmLabelBuilder;
  final String? cancelLabel;
  final bool destructive;
  final Key? confirmKey;
  final Key? cancelKey;
  final Widget Function(
    BuildContext context,
    AppFormDialogController<T> controller,
  )?
  leadingActionBuilder;
  final bool Function(
    BuildContext context,
    AppFormDialogController<T> controller,
  )?
  confirmEnabledBuilder;
  final bool initialSubmitEnabled;

  @override
  State<AppFormDialog<T>> createState() => _AppFormDialogState<T>();
}

class _AppFormDialogState<T> extends State<AppFormDialog<T>> {
  late final AppFormDialogController<T> _controller =
      AppFormDialogController<T>._(this);
  bool _submitting = false;
  bool _closed = false;
  String? _errorText;
  late bool _submitEnabled = widget.initialSubmitEnabled;

  @override
  void didUpdateWidget(covariant AppFormDialog<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialSubmitEnabled != widget.initialSubmitEnabled &&
        !_submitting) {
      _submitEnabled = widget.initialSubmitEnabled;
    }
  }

  void _rebuild([VoidCallback? mutate]) {
    if (!mounted || _closed) return;
    setState(() => mutate?.call());
  }

  void _setError(String? message) {
    if (_errorText == message) return;
    _rebuild(() => _errorText = message);
  }

  void _close([T? result]) {
    if (_closed) return;
    _closed = true;
    if (!mounted) return;
    final navigator = Navigator.of(context, rootNavigator: true);
    if (navigator.canPop()) navigator.pop(result);
  }

  Future<void> _submit() async {
    if (_submitting || _closed) return;
    final enabled =
        widget.confirmEnabledBuilder?.call(context, _controller) ??
        _submitEnabled;
    if (!enabled) return;
    setState(() {
      _submitting = true;
      _errorText = null;
    });
    Object? failure;
    try {
      await widget.onSubmit(_controller);
    } catch (_) {
      failure = true;
    }
    if (!mounted || _closed) return;
    setState(() {
      _submitting = false;
      if (failure != null) _errorText = _l10n(context).operationFailed;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = _l10n(context);
    final confirmEnabled =
        !_submitting &&
        (widget.confirmEnabledBuilder?.call(context, _controller) ??
            _submitEnabled);
    final confirmLabel =
        widget.confirmLabelBuilder?.call(context, _controller) ??
        widget.confirmLabel;
    return Builder(
      builder: (dialogContext) => M3EDialog(
        titleMaxLines: 2,
        title: widget.title,
        subhead: widget.subhead,
        leadingAction: widget.leadingActionBuilder?.call(
          dialogContext,
          _controller,
        ),
        content: SizedBox(
          width: appDialogWidth(dialogContext),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              widget.contentBuilder(dialogContext, _controller),
              if (_errorText != null) ...[
                const SizedBox(height: 12),
                AppInlineNotice(
                  tone: AppInlineNoticeTone.error,
                  message: _errorText!,
                ),
              ],
            ],
          ),
        ),
        actions: AppDialogActions(
          cancelLabel: widget.cancelLabel ?? l10n.cancel,
          confirmLabel: confirmLabel,
          cancelKey: widget.cancelKey,
          confirmKey: widget.confirmKey,
          destructive: widget.destructive,
          onCancel: () => _close(),
          onConfirm: confirmEnabled ? () => unawaited(_submit()) : null,
        ).build(dialogContext),
      ),
    );
  }
}

/// 打开统一表单弹窗（root navigator 语义由 `M3EDialog.show` 保证）。
Future<T?> showAppFormDialog<T>(
  BuildContext context, {
  required String title,
  String? subhead,
  required Widget Function(
    BuildContext context,
    AppFormDialogController<T> controller,
  )
  contentBuilder,
  required Future<void> Function(AppFormDialogController<T> controller)
  onSubmit,
  required String confirmLabel,
  String Function(BuildContext context, AppFormDialogController<T> controller)?
  confirmLabelBuilder,
  String? cancelLabel,
  bool destructive = false,
  bool barrierDismissible = true,
  bool autofocusFirst = true,
  Future<bool> Function()? onDismissRequest,
  Key? confirmKey,
  Key? cancelKey,
  Widget Function(BuildContext context, AppFormDialogController<T> controller)?
  leadingActionBuilder,
  bool Function(BuildContext context, AppFormDialogController<T> controller)?
  confirmEnabledBuilder,
  bool initialSubmitEnabled = true,
}) {
  return M3EDialog.show<T>(
    context,
    barrierDismissible: barrierDismissible,
    autofocusFirst: autofocusFirst,
    onDismissRequest: onDismissRequest,
    dialog: PredictiveBackRoutePreview(
      previewEnabled: onDismissRequest == null,
      child: AppFormDialog<T>(
        title: title,
        subhead: subhead,
        contentBuilder: contentBuilder,
        onSubmit: onSubmit,
        confirmLabel: confirmLabel,
        confirmLabelBuilder: confirmLabelBuilder,
        cancelLabel: cancelLabel,
        destructive: destructive,
        confirmKey: confirmKey,
        cancelKey: cancelKey,
        leadingActionBuilder: leadingActionBuilder,
        confirmEnabledBuilder: confirmEnabledBuilder,
        initialSubmitEnabled: initialSubmitEnabled,
      ),
    ),
  );
}

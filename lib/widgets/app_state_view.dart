/// 共享空 / 失败 / 加载状态视图。
library;

import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/app_spacing.dart';
import '../theme/m3e_context.dart';
import '../theme/motion_policy.dart';
import 'empty_state.dart';

/// 状态视图色调：[neutral] 为普通空态，[error] 为失败态（错误图标色）。
enum AppStateTone { neutral, error }

/// 空态 / 失败态的统一外观。
///
/// 完整配方与 [EmptyState] 对齐：图标 40 + 文案 + 可选提示 + 可选行动；高度
/// 预算不足时（横屏 + 键盘 / 200% 字号）退化为可滚动的短文案，不溢出。
/// [compact] 用于 docked / 嵌入面板：内边距更紧、图标 32、失败重试降为 tonal
/// 轻量动作；页面级失败用 [AppStateView.failure] 得到错误图标 + 文案 + filled
/// 主重试按钮。
class AppStateView extends StatelessWidget {
  const AppStateView({
    super.key,
    required this.message,
    this.icon,
    this.hint,
    this.action,
    this.tone = AppStateTone.neutral,
    this.compact = false,
    this.padding,
  }) : retryLabel = null,
       onRetry = null;

  /// 失败态便捷构造：错误图标 + 文案 + 可选提示 / 主重试。
  ///
  /// [retryLabel] 与 [onRetry] 同时给出时才渲染重试按钮；页面级默认
  /// [M3EButton.filled]，[compact] 时用 tonal 轻量动作。
  const AppStateView.failure({
    super.key,
    required this.message,
    this.icon = Icons.error_outline_rounded,
    this.hint,
    this.retryLabel,
    this.onRetry,
    this.compact = false,
    this.padding,
  }) : tone = AppStateTone.error,
       action = null;

  final String message;

  /// 缺省时：error 用 `error_outline_rounded`，neutral 不显示图标。
  final IconData? icon;

  final String? hint;

  /// 自定义行动组件（优先于 [retryLabel] / [onRetry]）。
  final Widget? action;

  final AppStateTone tone;

  /// docked / 嵌入面板紧凑档。
  final bool compact;

  /// 覆盖默认内边距（页面级 24，紧凑 12×8）。
  final EdgeInsetsGeometry? padding;

  /// 失败重试文案；需与 [onRetry] 同给。
  final String? retryLabel;

  /// 失败重试回调；需与 [retryLabel] 同给。
  final VoidCallback? onRetry;

  bool get _compact => compact;
  double get _iconSize => _compact ? 32 : EmptyState.iconSize;
  double get _iconGap => _compact ? AppSpacing.sm : AppSpacing.md;
  double get _hintGap => _compact ? AppSpacing.xs : 6;
  double get _actionGap => _compact ? AppSpacing.md : AppSpacing.lg;

  Widget? _retryAction(BuildContext context) {
    final label = retryLabel;
    final callback = onRetry;
    if (label == null || callback == null) return null;
    final child = Text(label);
    if (_compact) {
      return M3EButton.tonal(onPressed: callback, child: child);
    }
    return M3EButton.filled(onPressed: callback, child: child);
  }

  @override
  Widget build(BuildContext context) {
    final resolvedIcon =
        icon ??
        (tone == AppStateTone.error ? Icons.error_outline_rounded : null);
    final resolvedAction = action ?? _retryAction(context);
    final effectivePadding =
        padding ??
        (_compact
            ? const EdgeInsets.symmetric(
                horizontal: AppSpacing.md,
                vertical: AppSpacing.sm,
              )
            : const EdgeInsets.all(AppSpacing.xl));
    return LayoutBuilder(
      builder: (context, constraints) {
        final required = _fullHeightOf(
          context,
          icon != null || resolvedIcon != null,
          effectivePadding,
          resolvedAction,
        );
        final short =
            constraints.maxHeight.isFinite && constraints.maxHeight < required;
        if (short) {
          return _buildShort(context, resolvedAction, effectivePadding);
        }
        final body = Padding(
          padding: effectivePadding,
          child: _buildFull(context, resolvedIcon, resolvedAction),
        );
        // 高度预算只是估算（大字号下文本可能多换行）；装不下时退化为可滚动
        // 的居中内容，宁可滚动也不触发 RenderFlex 溢出。
        if (!constraints.maxHeight.isFinite) return Center(child: body);
        return SingleChildScrollView(
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: Center(child: body),
          ),
        );
      },
    );
  }

  double _fullHeightOf(
    BuildContext context,
    bool hasIcon,
    EdgeInsetsGeometry padding,
    Widget? resolvedAction,
  ) {
    final scaler = MediaQuery.textScalerOf(context);
    final textDirection = Directionality.of(context);
    var required = padding.resolve(textDirection).vertical;
    if (hasIcon) required += _iconSize + _iconGap;
    required += scaler.scale(20) * 2;
    if (hint != null) required += _hintGap + scaler.scale(16) * 2;
    if (resolvedAction != null) required += _actionGap + 48;
    return required;
  }

  Widget _buildFull(
    BuildContext context,
    IconData? resolvedIcon,
    Widget? resolvedAction,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final hint = this.hint;
    final isError = tone == AppStateTone.error;
    final messageColor = isError ? scheme.onSurface : scheme.onSurfaceVariant;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (resolvedIcon != null) ...[
          Icon(
            resolvedIcon,
            size: _iconSize,
            color: isError ? scheme.error : scheme.onSurfaceVariant,
          ),
          SizedBox(height: _iconGap),
        ],
        Text(
          message,
          textAlign: TextAlign.center,
          style: context.typeScale.bodyMedium.copyWith(color: messageColor),
        ),
        if (hint != null) ...[
          SizedBox(height: _hintGap),
          Text(
            hint,
            textAlign: TextAlign.center,
            style: context.typeScale.bodySmall.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
        if (resolvedAction != null) ...[
          SizedBox(height: _actionGap),
          resolvedAction,
        ],
      ],
    );
  }

  Widget _buildShort(
    BuildContext context,
    Widget? resolvedAction,
    EdgeInsetsGeometry effectivePadding,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final hint = this.hint;
    final isError = tone == AppStateTone.error;
    return SingleChildScrollView(
      // 未显式覆盖时用紧凑内边距，给矮视口留出更多文案空间。
      padding: padding == null
          ? const EdgeInsets.symmetric(
              horizontal: AppSpacing.md,
              vertical: AppSpacing.sm,
            )
          : effectivePadding,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            message,
            textAlign: TextAlign.center,
            style: context.typeScale.bodySmall.copyWith(
              color: isError ? scheme.onSurface : scheme.onSurfaceVariant,
            ),
          ),
          if (hint != null) ...[
            const SizedBox(height: AppSpacing.xs),
            Text(
              hint,
              textAlign: TextAlign.center,
              style: context.typeScale.bodySmall.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
          if (resolvedAction != null) ...[
            const SizedBox(height: AppSpacing.sm),
            resolvedAction,
          ],
        ],
      ),
    );
  }
}

/// 统一加载态：结构与 `DetailPageLoading` 一致（居中 + 可选说明文案）。
///
/// [compact] 用于嵌入面板（内边距 12、指示器 32dp）；系统减弱动效时把
/// [M3ELoadingIndicator] 的 `rotationTurns` 固定为 0（静态形状，保留组件）。
class AppLoadingView extends StatelessWidget {
  const AppLoadingView({super.key, this.label, this.compact = false});

  final String? label;

  final bool compact;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final label = this.label;
    final reduced = reduceMotionOf(context);
    final indicator = M3ELoadingIndicator(
      size: compact ? 32 : null,
      rotationTurns: reduced ? 0 : null,
    );
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        indicator,
        if (label != null) ...[
          SizedBox(height: compact ? AppSpacing.sm : AppSpacing.md),
          Text(
            label,
            textAlign: TextAlign.center,
            style: context.typeScale.bodyMedium.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
    return Center(
      child: Padding(
        padding: compact
            ? const EdgeInsets.all(AppSpacing.md)
            : const EdgeInsets.all(AppSpacing.xl),
        child: SingleChildScrollView(child: content),
      ),
    );
  }
}

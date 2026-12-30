/// 页面内状态与自建路由预览的预测返回接入件。
///
/// 业务页面不直接实现 `WidgetsBindingObserver`：统一把可取消 / 可跟手预览
/// 的动作登记到所属 [BackOwnership]，由它确保一次手势只有一个拥有者。
library;

import 'package:flutter/services.dart' show PredictiveBackEvent;
import 'package:flutter/widgets.dart';
import 'package:material_3_expressive/material_3_expressive.dart';

import '../services/back_ownership.dart';
import '../services/predictive_back_claim.dart';
import '../theme/motion_policy.dart';

/// 预测返回进度：0 = 原位，1 = 完全退回目标状态。
typedef PredictiveBackProgressBuilder = Widget Function(
  BuildContext context,
  double progress,
);

/// 把一个可预测返回的页面内状态登记到共享裁决器，并把 0..1 的跟手进度交给
/// [builder]（或写进 [progress] / 回调 [onProgress]）。
///
/// - 手势开始 / 更新：只更新预览进度，不修改业务状态；
/// - 提交：调用 [onCommit]，业务动作与系统返回 / 顶栏按钮走同一方法；
/// - 取消：每个 region 用自身的 `SingleTickerProviderStateMixin`
///   [AnimationController] 动画回弹到 0 后调用 [onCancel]，预览完全撤销；
/// - 只有当前顶层路由的登记方可以接管手势，被弹层或压栈页面盖住时让位。
class PredictiveBackRegion extends StatefulWidget {
  const PredictiveBackRegion({
    super.key,
    required this.canHandle,
    required this.onCommit,
    this.onCancel,
    this.onStart,
    this.onProgress,
    this.progress,
    this.builder,
    this.child,
    this.priority = 0,
  }) : assert(builder != null || child != null || progress != null);

  /// 此刻是否由本状态接管返回；必须与页面自身「系统返回会消费」的条件同源。
  final bool Function() canHandle;

  /// 提交时执行的动作（只执行一次）。
  final VoidCallback onCommit;

  /// 取消回弹到 0 后的收尾；回弹中途开始新手势或组件销毁时不调用。
  final VoidCallback? onCancel;

  /// 手势开始（尚未改业务状态）时回调。
  final VoidCallback? onStart;

  /// 进度变化回调（手势跟手与取消回弹的每一帧都会触发）。
  final ValueChanged<double>? onProgress;

  /// 可选外部持有的进度通道；不传时内部自持。
  final ValueNotifier<double>? progress;

  /// 按进度重建子树的构建器。
  final PredictiveBackProgressBuilder? builder;

  /// 不重建、只做注册时传入的子树。
  final Widget? child;

  /// 同时可达时的层级优先级（越大越靠上）。
  final int priority;

  @override
  State<PredictiveBackRegion> createState() => _PredictiveBackRegionState();
}

class _PredictiveBackRegionState extends State<PredictiveBackRegion>
    with SingleTickerProviderStateMixin {
  late ValueNotifier<double> _progress =
      widget.progress ?? ValueNotifier<double>(0);
  late bool _ownsProgress = widget.progress == null;
  late final AnimationController _cancelRebound;
  BackOwnership? _ownership;
  double _reboundFrom = 0;
  bool _rebounding = false;

  late final PredictiveBackClaim _claim = PredictiveBackClaim(
    canHandle: _canHandle,
    onStart: _handleStart,
    onUpdate: _handleUpdate,
    onCommit: _handleCommit,
    onCancel: _handleCancel,
    onInterrupted: _handleInterrupted,
    priority: widget.priority,
  );

  @override
  void initState() {
    super.initState();
    _cancelRebound =
        AnimationController(
            vsync: this,
            duration: const Duration(milliseconds: 220),
          )
          ..addListener(_handleReboundTick)
          ..addStatusListener(_handleReboundStatus);
    // 脱离应用根（独立挂载的组件 / 渲染用例）只渲染预览，不登记全局归属。
    _ownership = BackOwnershipScope.maybeOf(context);
    _ownership?.registerPredictiveClaim(_claim);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _cancelRebound.duration = effectDurationOf(context, M3EMotion.medium2);
  }

  @override
  void didUpdateWidget(covariant PredictiveBackRegion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.priority != widget.priority) {
      _claim.priority = widget.priority;
    }
    if (oldWidget.progress != widget.progress) {
      // 外部进度通道换了：停掉旧通道上的回弹，新进度只写入新通道。
      _stopRebound();
      if (_ownsProgress) {
        _progress.dispose();
      }
      _ownsProgress = widget.progress == null;
      _progress = widget.progress ?? ValueNotifier<double>(0);
    }
  }

  @override
  void dispose() {
    _ownership?.unregisterPredictiveClaim(_claim);
    _rebounding = false;
    _cancelRebound
      ..stop()
      ..dispose();
    if (_ownsProgress) _progress.dispose();
    super.dispose();
  }

  bool _canHandle() {
    final route = ModalRoute.of(context);
    return (route == null || route.isCurrent) && widget.canHandle();
  }

  void _setProgress(double value) {
    final double clamped = value.clamp(0.0, 1.0);
    if (_progress.value != clamped) {
      _progress.value = clamped;
    }
    widget.onProgress?.call(clamped);
  }

  void _stopRebound() {
    if (!_rebounding) return;
    _rebounding = false;
    _cancelRebound.stop();
    _cancelRebound.value = 0;
  }

  void _handleStart(PredictiveBackEvent event) {
    _stopRebound();
    widget.onStart?.call();
    _setProgress(event.progress);
  }

  void _handleUpdate(PredictiveBackEvent event) {
    _stopRebound();
    _setProgress(event.progress);
  }

  void _handleCancel() {
    final double from = (_progress.value).clamp(0.0, 1.0);
    _stopRebound();
    if (from <= 0 || _cancelRebound.duration == Duration.zero) {
      _setProgress(0);
      widget.onCancel?.call();
      return;
    }
    _reboundFrom = from;
    _rebounding = true;
    _cancelRebound.forward(from: 0);
  }

  void _handleReboundTick() {
    if (!_rebounding) return;
    final double eased = Curves.easeOutCubic.transform(_cancelRebound.value);
    _setProgress(_reboundFrom * (1 - eased));
  }

  void _handleReboundStatus(AnimationStatus status) {
    if (!_rebounding || status != AnimationStatus.completed) return;
    _rebounding = false;
    _cancelRebound.value = 0;
    _setProgress(0);
    widget.onCancel?.call();
  }

  void _handleInterrupted() {
    if (!_rebounding) return;
    _rebounding = false;
    _cancelRebound.stop();
    _cancelRebound.value = 0;
    _setProgress(0);
    widget.onCancel?.call();
  }

  void _handleCommit() {
    _stopRebound();
    widget.onCommit();
    if (mounted) {
      // 提交后页面状态已经切换，进度直接归零且不回调 onProgress，避免把
      // 提交动作触发的展开 / 恢复动画又推回预览起点。
      _progress.value = 0;
    }
  }

  @override
  Widget build(BuildContext context) {
    final builder = widget.builder;
    final child = widget.child;
    if (builder == null) return child ?? const SizedBox.shrink();
    return ValueListenableBuilder<double>(
      valueListenable: _progress,
      builder: (context, progress, _) => builder(context, progress),
    );
  }
}

/// 自建路由（对话框 / 搜索遮罩 / 宽屏页面弹窗）的共用预测返回预览。
///
/// 未设置 guard 的对话框随进度轻微缩放 / 淡出，提交只关当前路由；带确认
/// 或未保存拦截的路由把 [previewEnabled] 置 false，不伪造退场动画，仍走
/// 提交后的确认流程。
class PredictiveBackRoutePreview extends StatefulWidget {
  const PredictiveBackRoutePreview({
    super.key,
    required this.child,
    this.previewEnabled = true,
    this.canPreview,
    this.onCommit,
    this.scale = 0.94,
    this.minOpacity = 0.72,
    this.alignment = Alignment.center,
  });

  final Widget child;
  final bool previewEnabled;

  /// 额外的可预览判定（例如页面型宽弹窗里有内层子页时让给内层路由）。
  final bool Function()? canPreview;

  /// 提交动作；缺省关闭当前路由（`Navigator.maybePop`）。
  final VoidCallback? onCommit;

  final double scale;
  final double minOpacity;
  final AlignmentGeometry alignment;

  @override
  State<PredictiveBackRoutePreview> createState() =>
      _PredictiveBackRoutePreviewState();
}

class _PredictiveBackRoutePreviewState
    extends State<PredictiveBackRoutePreview> {
  final ValueNotifier<double> _progress = ValueNotifier<double>(0);

  @override
  void dispose() {
    _progress.dispose();
    super.dispose();
  }

  bool _canHandle() {
    if (!widget.previewEnabled) return false;
    return widget.canPreview?.call() ?? true;
  }

  void _commit() {
    final onCommit = widget.onCommit;
    if (onCommit != null) {
      onCommit();
      return;
    }
    final navigator = Navigator.maybeOf(context);
    if (navigator != null) navigator.maybePop();
  }

  @override
  Widget build(BuildContext context) {
    return PredictiveBackRegion(
      canHandle: _canHandle,
      onCommit: _commit,
      progress: _progress,
      priority: 500,
      builder: (context, progress) => Transform.scale(
        scale: 1 - (1 - widget.scale) * progress,
        alignment: widget.alignment,
        child: Opacity(
          opacity: 1 - (1 - widget.minOpacity) * progress,
          child: widget.child,
        ),
      ),
    );
  }
}

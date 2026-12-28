/// 页面内状态与自建路由预览的预测返回接入件。
///
/// 业务页面不直接实现 `WidgetsBindingObserver`：统一把可取消 / 可跟手预览
/// 的动作登记到 [PredictiveBackArbiter]，由它确保一次手势只有一个拥有者。
library;

import 'package:flutter/services.dart' show PredictiveBackEvent;
import 'package:flutter/widgets.dart';

import '../services/predictive_back_arbiter.dart';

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
/// - 取消：进度归零并调用 [onCancel]，预览完全撤销。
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

  /// 取消时的收尾（进度归零后再调用）。
  final VoidCallback? onCancel;

  /// 手势开始（尚未改业务状态）时回调。
  final VoidCallback? onStart;

  /// 进度变化回调。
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

class _PredictiveBackRegionState extends State<PredictiveBackRegion> {
  late ValueNotifier<double> _progress =
      widget.progress ?? ValueNotifier<double>(0);
  late bool _ownsProgress = widget.progress == null;
  late final PredictiveBackClaim _claim = PredictiveBackClaim(
    canHandle: () => widget.canHandle(),
    onStart: _handleStart,
    onUpdate: _handleUpdate,
    onCommit: _handleCommit,
    onCancel: _handleCancel,
    priority: widget.priority,
  );

  @override
  void initState() {
    super.initState();
    PredictiveBackArbiter.instance.register(_claim);
  }

  @override
  void didUpdateWidget(covariant PredictiveBackRegion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.progress != widget.progress) {
      // 外部进度通道换了：旧内部通道不再写入，避免进度落到旧 notifier。
      if (_ownsProgress) {
        _progress.dispose();
      }
      _ownsProgress = widget.progress == null;
      _progress = widget.progress ?? ValueNotifier<double>(0);
    }
  }

  @override
  void dispose() {
    PredictiveBackArbiter.instance.unregister(_claim);
    if (_ownsProgress) _progress.dispose();
    super.dispose();
  }

  void _setProgress(double value) {
    final double clamped = value.clamp(0.0, 1.0);
    if (_progress.value != clamped) {
      _progress.value = clamped;
    }
    widget.onProgress?.call(clamped);
  }

  void _handleStart(PredictiveBackEvent event) {
    widget.onStart?.call();
    _setProgress(event.progress);
  }

  void _handleUpdate(PredictiveBackEvent event) {
    _setProgress(event.progress);
  }

  void _handleCancel() {
    _setProgress(0);
    widget.onCancel?.call();
  }

  void _handleCommit() {
    widget.onCommit();
    if (mounted) {
      // 提交后页面状态已经切换，进度归零但不再回调 onProgress，避免把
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
/// 原来的提交后确认流程。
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
    if (!(widget.canPreview?.call() ?? true)) return false;
    return ModalRoute.of(context)?.isCurrent ?? false;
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

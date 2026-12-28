/// 全应用预测性返回的统一归属裁决。
///
/// Android 的预测返回手势会把同一次 `start` 分发给**所有**返回 true 的
/// `WidgetsBindingObserver`，且框架不提供「只给最上层」的优先级。各页面 /
/// 弹层如果各自直接监听手势，就会出现一次手势退两级、下层跟着播放退场动画、
/// 提交执行两次的问题。
///
/// 这里只保留**一个**共享观察者：页面内状态（资料库搜索、收藏多选 / 搜索 /
/// 排序、引导步骤、播放页歌词整页）与自建路由预览都登记一条 [PredictiveBackClaim]；
/// 手势开始时按「当前能否接管」+ 优先级 + 登记顺序选出唯一拥有者，其余登记方
/// 不接收进度、不提交、不取消。拥有者一旦固定，整轮 start / update / cancel /
/// commit 都只发给它。
///
/// 弹层宿主（M3E 底部弹层 / 侧边弹层 / 页面路由）的既有预测实现仍由包内或
/// 框架 detector 负责；它们只处理当前路由，本裁决器负责页面内状态与共享
/// 自建预览，两者通过「当前路由 / 当前可见页」判定互斥：有弹层或压栈页面
/// 盖在上面时，底下的页面内登记方 `canHandle` 为 false。
library;

import 'package:flutter/services.dart' show PredictiveBackEvent;
import 'package:flutter/widgets.dart';

/// 一次预测返回手势的登记项。
///
/// 所有回调都由 [PredictiveBackArbiter] 在它被选为本次手势拥有者后调用；
/// [canHandle] 在手势开始时现算，隐藏页 / 被上层遮挡的页面必须返回 false。
class PredictiveBackClaim {
  PredictiveBackClaim({
    required this.canHandle,
    required this.onStart,
    required this.onUpdate,
    required this.onCommit,
    required this.onCancel,
    required this.onInterrupted,
    this.priority = 0,
  });

  final bool Function() canHandle;
  final void Function(PredictiveBackEvent event) onStart;
  final void Function(PredictiveBackEvent event) onUpdate;
  final void Function() onCommit;
  final void Function() onCancel;

  /// 另一登记项在取消回弹期间接管新手势时调用：立即结束回弹并完成收尾，
  /// 避免旧回弹与新预览同时运行（同登记项重新 start 不走这里）。
  final void Function() onInterrupted;

  /// 多个登记方同时可达时的层级优先级（越大越靠上）。
  ///
  /// 就地可变：组件更新优先级时只改这个值，不重新登记，归属顺序不漂移。
  int priority;
}

class PredictiveBackArbiter extends WidgetsBindingObserver {
  PredictiveBackArbiter._();

  /// 进程级单例；所有登记项共享同一个系统观察者。
  static final PredictiveBackArbiter instance = PredictiveBackArbiter._();

  final List<PredictiveBackClaim> _claims = <PredictiveBackClaim>[];
  final Map<PredictiveBackClaim, int> _order = <PredictiveBackClaim, int>{};
  PredictiveBackClaim? _active;
  bool _observing = false;
  int _nextOrder = 0;

  /// 当前是否有一轮已被本裁决器接管的预测返回手势。
  bool get hasActiveClaim => _active != null;

  void register(PredictiveBackClaim claim) {
    if (_claims.contains(claim)) return;
    _claims.add(claim);
    _order[claim] = _nextOrder++;
    if (!_observing) {
      WidgetsBinding.instance.addObserver(this);
      _observing = true;
    }
  }

  void unregister(PredictiveBackClaim claim) {
    _claims.remove(claim);
    _order.remove(claim);
    if (identical(_active, claim)) {
      // 登记方在交互中销毁（路由被外部关闭）：丢弃本轮后续事件，不再把
      // update / cancel / commit 发给已卸载对象，也不改投给其它登记方。
      _active = null;
    }
    if (_claims.isEmpty && _observing) {
      WidgetsBinding.instance.removeObserver(this);
      _observing = false;
    }
  }

  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) {
    if (backEvent.isButtonEvent || _active != null) return false;
    PredictiveBackClaim? winner;
    for (final claim in _claims) {
      if (!claim.canHandle()) continue;
      if (winner == null) {
        winner = claim;
        continue;
      }
      final int claimOrder = _order[claim] ?? -1;
      final int winnerOrder = _order[winner] ?? -1;
      if (claim.priority > winner.priority ||
          (claim.priority == winner.priority && claimOrder > winnerOrder)) {
        winner = claim;
      }
    }
    // 新手势开始即结束非拥有者的取消回弹；若拥有者正是同一登记项，
    // 交给它的 onStart 直接接管，不重复触发取消收尾。
    for (final claim in List<PredictiveBackClaim>.of(_claims)) {
      if (!identical(claim, winner)) claim.onInterrupted();
    }
    if (winner == null) return false;
    _active = winner;
    winner.onStart(backEvent);
    return true;
  }

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent backEvent) {
    _active?.onUpdate(backEvent);
  }

  @override
  void handleCommitBackGesture() {
    final PredictiveBackClaim? active = _active;
    if (active == null) return;
    _active = null;
    active.onCommit();
  }

  @override
  void handleCancelBackGesture() {
    final PredictiveBackClaim? active = _active;
    if (active == null) return;
    _active = null;
    active.onCancel();
  }

  /// 清空全部登记与未完成手势：仅测试收尾用（由 `BackClaims.reset` 转发）。
  void reset() {
    _active = null;
    _claims.clear();
    _order.clear();
    _nextOrder = 0;
    if (_observing) {
      WidgetsBinding.instance.removeObserver(this);
      _observing = false;
    }
  }
}

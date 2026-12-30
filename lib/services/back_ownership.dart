/// 全应用返回归属登记表（页面级返回占用 + 预测返回归属 + 弹层闸门观测）。
///
/// **为什么需要**：`ModalRoute.onPopInvokedWithResult` 会把一次返回广播给
/// 路由上**所有**已登记的 `PopScope`，回调返回值不参与裁决
/// （`routes.dart` 里是 `for (final popEntry in _popEntries) ...`）。页面级
/// 拦截（收藏多选 / 搜索 / 排序）把 `canPop` 设为 false 时，壳层自己的
/// `PopScope` 仍会收到一次 `didPop == false`；如果壳层这时照常执行「歌词
/// 整页 → 恢复正常播放页」，同一次返回就被页面和壳层双重消费。
///
/// **语义**：页面级登记方声明「此刻的返回由我处理」。登记常驻，[pageClaimsAny]
/// 在返回到来时现算——隐藏页 / 已退出状态的残留登记不会误伤壳层。
///
/// **优先级**：页面级返回优先于壳层的层级返回（系统返回 = 先退当前页面的
/// 临时状态，再退目的地）。
///
/// 预测返回同样归本登记表：`WidgetsBinding` 观察者由它持有，只在本表有
/// 预测登记项或观测方时挂载；可接管的手势开始时按「能否接管」+ 优先级 +
/// 登记顺序选出唯一拥有者，只向拥有者分发 start / update / commit / cancel。
/// 每轮手势开始同步通知全部观测方（`onStart`），提交 / 取消分发后经微任务
/// 统一通知 `onEnd`；非拥有者只在可接管的新手势开始时收到 `onInterrupted`。
///
/// 登记表由应用根构造并经 [BackOwnershipScope] 向下注入；生命周期与根组件
/// 一致，不提供进程级单例、导航器回退或测试复位钩子。
library;

import 'dart:async';

import 'package:flutter/services.dart' show PredictiveBackEvent;
import 'package:flutter/widgets.dart';

import 'predictive_back_claim.dart';

/// 一次预测返回手势的全局观测方（不参与归属裁决）。
///
/// 每轮手势开始调用 [onStart] 并给出最终拥有者（可为空）；提交 / 取消分发
/// 之后的微任务里调用 [onEnd]。弹层归属闸门等全局状态经此同步，微任务时机
/// 只由 [BackOwnership] 持有。
class BackGestureObserver {
  BackGestureObserver({required this.onStart, required this.onEnd});

  final void Function(PredictiveBackEvent event, PredictiveBackClaim? owner)
  onStart;
  final void Function() onEnd;
}

/// 全应用唯一的返回归属登记表。
class BackOwnership extends WidgetsBindingObserver {
  /// 页面级返回占用判定集合。
  final Set<bool Function()> _pageClaims = <bool Function()>{};

  /// 预测返回登记项（按登记顺序排列，优先级由 [PredictiveBackClaim.priority]
  /// 在裁决时读取）。
  final List<PredictiveBackClaim> _claims = <PredictiveBackClaim>[];
  final Map<PredictiveBackClaim, int> _order = <PredictiveBackClaim, int>{};
  final List<BackGestureObserver> _observers = <BackGestureObserver>[];
  PredictiveBackClaim? _active;
  bool _observing = false;
  bool _disposed = false;
  int _nextOrder = 0;

  /// 登记一个页面级占用判定：返回 true 表示此刻的返回应由登记方处理。
  ///
  /// 判定必须与登记方 `PopScope.canPop == false` 的条件同源，否则会出现
  /// 「壳层让位但页面不处理」的返回黑洞，或两边都不让位的双重消费。
  void addPageClaim(bool Function() claim) {
    if (_disposed) return;
    _pageClaims.add(claim);
  }

  /// 注销登记；未登记时为无操作（dispose 里可无条件调用）。
  void removePageClaim(bool Function() claim) => _pageClaims.remove(claim);

  /// 此刻是否有登记方接管返回（每次读取现算全部判定）。
  bool get pageClaimsAny => _pageClaims.any((claim) => claim());

  /// 当前是否有一轮已被本登记表接管的预测返回手势。
  bool get hasActiveClaim => _active != null;

  void registerPredictiveClaim(PredictiveBackClaim claim) {
    if (_disposed || _claims.contains(claim)) return;
    _claims.add(claim);
    _order[claim] = _nextOrder++;
    _syncObserver();
  }

  void unregisterPredictiveClaim(PredictiveBackClaim claim) {
    _claims.remove(claim);
    _order.remove(claim);
    if (identical(_active, claim)) {
      // 登记方在交互中销毁（路由被外部关闭）：丢弃本轮后续事件，不再把
      // update / cancel / commit 发给已卸载对象，也不改投给其它登记方。
      _active = null;
    }
    _syncObserver();
  }

  /// 登记手势观测方；不参与拥有者裁决。
  void addGestureObserver(BackGestureObserver observer) {
    if (_disposed || _observers.contains(observer)) return;
    _observers.add(observer);
    _syncObserver();
  }

  void removeGestureObserver(BackGestureObserver observer) {
    _observers.remove(observer);
    _syncObserver();
  }

  void _syncObserver() {
    final bool needed = _claims.isNotEmpty || _observers.isNotEmpty;
    if (needed == _observing) return;
    if (needed) {
      WidgetsBinding.instance.addObserver(this);
    } else {
      WidgetsBinding.instance.removeObserver(this);
    }
    _observing = needed;
  }

  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) {
    final bool eligible = !backEvent.isButtonEvent && _active == null;
    PredictiveBackClaim? winner;
    if (eligible) {
      final snapshot = List<PredictiveBackClaim>.of(_claims);
      for (final claim in snapshot) {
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
    }
    // 每轮手势开始同步通知观测方（含按钮事件与已有进行中手势）：弹层闸门
    // 据此固定本次归属，未选出拥有者时 owner 为空。
    for (final observer in List<BackGestureObserver>.of(_observers)) {
      observer.onStart(backEvent, winner);
    }
    if (!eligible) return false;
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
    _notifyGestureEnded();
  }

  @override
  void handleCancelBackGesture() {
    final PredictiveBackClaim? active = _active;
    if (active == null) return;
    _active = null;
    active.onCancel();
    _notifyGestureEnded();
  }

  /// 整轮 commit / cancel 分发结束后再通知观测方，宿主 guard 与归属登记项
  /// 的观察者注册顺序不保证，同步清除会让 guard 读不到本次归属。
  void _notifyGestureEnded() {
    scheduleMicrotask(() {
      if (_disposed) return;
      for (final observer in List<BackGestureObserver>.of(_observers)) {
        observer.onEnd();
      }
    });
  }

  /// 随根组件销毁注销观察者；不保留测试复位入口。
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _active = null;
    _claims.clear();
    _observers.clear();
    _order.clear();
    _nextOrder = 0;
    _pageClaims.clear();
    if (_observing) {
      WidgetsBinding.instance.removeObserver(this);
      _observing = false;
    }
  }

  /// 读取根作用域注入的登记表；未挂作用域是接线错误，直接抛出。
  static BackOwnership of(BuildContext context) {
    final ownership = BackOwnershipScope.maybeOf(context);
    if (ownership == null) {
      throw FlutterError(
        'BackOwnership.of() 找不到返回归属作用域：请确认组件挂载在 '
        'BackOwnershipScope / BackOwnershipHost 之下。',
      );
    }
    return ownership;
  }
}

/// 返回归属作用域：应用根构造一份 [BackOwnership] 并向下注入。
class BackOwnershipScope extends InheritedWidget {
  const BackOwnershipScope({
    super.key,
    required this.ownership,
    required super.child,
  });

  final BackOwnership ownership;

  /// 只查作用域祖先，供根组件与 [BackOwnership.of] 读取。
  static BackOwnership? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<BackOwnershipScope>()?.ownership;

  @override
  bool updateShouldNotify(BackOwnershipScope oldWidget) =>
      !identical(ownership, oldWidget.ownership);
}

/// 应用根的登记表宿主：创建一份 [BackOwnership]，挂载销毁时一并释放观察者。
class BackOwnershipHost extends StatefulWidget {
  const BackOwnershipHost({super.key, required this.child});

  final Widget child;

  @override
  State<BackOwnershipHost> createState() => _BackOwnershipHostState();
}

class _BackOwnershipHostState extends State<BackOwnershipHost> {
  late final BackOwnership _ownership = BackOwnership();

  @override
  void dispose() {
    _ownership.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      BackOwnershipScope(ownership: _ownership, child: widget.child);
}

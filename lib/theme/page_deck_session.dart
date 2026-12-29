/// Page Deck 共享手势会话：按 Navigator 一份，统一驱动顶页与父页。
///
/// 只暴露不可变快照 [PageDeckSnapshot] 与 [changes] 变更信号（ADR-0041
/// `SnapshotSource` 契约）；跟手 / 落定期间每帧更新快照，顶页与父页同帧
/// 读取同一份进度，提交时不受 `route.animation` 跳回影响。
library;

import 'dart:async';

import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:material_ui/material_ui.dart';

import '../utils/snapshot_source.dart';
import 'page_deck_motion.dart';

/// 过渡作用域：根栈全屏页面 / 弹层、宽屏卡片内子页。
enum PageDeckSurfaceScope { fullscreen, modal }

/// 弹层内层页面的返回归属闸门（由 `ModalNavigatorBackCoordinator` 实现）。
abstract interface class PageDeckBackGate {
  void beginPredictiveBack({
    required bool canPopInnerRoute,
    bool handledByInnerRoute = false,
  });
  void endPredictiveBack();
}

/// 共享过渡作用域配置：builder 与路由过渡组件共用的只读参数。
class PageDeckTransitionConfig {
  const PageDeckTransitionConfig({
    this.scope = PageDeckSurfaceScope.fullscreen,
    this.backGate,
    this.navigatorKey,
    this.sheetRoute,
    this.backgroundColor,
  });

  final PageDeckSurfaceScope scope;
  final PageDeckBackGate? backGate;
  final GlobalKey<NavigatorState>? navigatorKey;
  final ModalRoute<dynamic>? sheetRoute;

  /// 弹层内层承载表面色；根栈为空（不额外铺底色）。
  final Color? backgroundColor;

  PageDeckGeometry get geometry => switch (scope) {
    PageDeckSurfaceScope.fullscreen => PageDeckGeometry.fullscreen,
    PageDeckSurfaceScope.modal => PageDeckGeometry.modal,
  };
}

/// 共享手势会话阶段。
enum PageDeckPhase { idle, dragging, committing, canceling }

/// 会话当前值的不可变快照。
class PageDeckSnapshot {
  const PageDeckSnapshot({
    required this.owner,
    required this.phase,
    required this.progress,
    required this.yShift,
    required this.commitProgress,
    required this.direction,
  });

  static const PageDeckSnapshot idle = PageDeckSnapshot(
    owner: null,
    phase: PageDeckPhase.idle,
    progress: 0,
    yShift: 0,
    commitProgress: 0,
    direction: 1,
  );

  final TransitionRoute<dynamic>? owner;
  final PageDeckPhase phase;

  /// 官方预测返回进度（0 静止满幅 → 1 离场预览终点；取消弹簧允许轻微过冲）。
  final double progress;

  /// 官方纵向拖动位移（逻辑像素，已按 easeOut 映射并限制在 ±((h/20)-8) 内）。
  final double yShift;

  /// 提交阶段已套用官方曲线的 0..1 进度（仅 committing 阶段递增）。
  final double commitProgress;

  /// 顶页离场方向：+1 向右、-1 向左（按实际 swipeEdge 镜像）。
  final int direction;

  @override
  bool operator ==(Object other) =>
      other is PageDeckSnapshot &&
      identical(other.owner, owner) &&
      other.phase == phase &&
      other.progress == progress &&
      other.yShift == yShift &&
      other.commitProgress == commitProgress &&
      other.direction == direction;

  @override
  int get hashCode => Object.hash(
    identityHashCode(owner),
    phase,
    progress,
    yShift,
    commitProgress,
    direction,
  );
}

/// 顶页与父页共享的一次预测返回会话。
class PageDeckSession implements SnapshotSource<PageDeckSnapshot> {
  PageDeckSnapshot _state = PageDeckSnapshot.idle;
  final SnapshotSignal _changes = SnapshotSignal();

  @override
  PageDeckSnapshot get state => _state;

  @override
  Listenable get changes => _changes;

  TransitionRoute<dynamic>? get owner => _state.owner;
  PageDeckPhase get phase => _state.phase;
  bool get isActive =>
      _state.owner != null && _state.phase != PageDeckPhase.idle;
  double get progress => _state.progress;
  double get yShift => _state.yShift;
  double get commitProgress => _state.commitProgress;
  int get direction => _state.direction;

  void beginGesture({
    required TransitionRoute<dynamic> owner,
    required int direction,
    required double progress,
    required double yShift,
  }) {
    _set(
      PageDeckSnapshot(
        owner: owner,
        phase: PageDeckPhase.dragging,
        progress: progress,
        yShift: yShift,
        commitProgress: 0,
        direction: direction,
      ),
    );
  }

  void updateGesture({
    required double progress,
    required double yShift,
    required int direction,
  }) {
    if (_state.phase != PageDeckPhase.dragging) return;
    _set(
      PageDeckSnapshot(
        owner: _state.owner,
        phase: _state.phase,
        progress: progress,
        yShift: yShift,
        commitProgress: 0,
        direction: direction,
      ),
    );
  }

  void setPhase(PageDeckPhase phase) {
    if (_state.phase == phase) return;
    _set(
      PageDeckSnapshot(
        owner: _state.owner,
        phase: phase,
        progress: _state.progress,
        yShift: _state.yShift,
        commitProgress: _state.commitProgress,
        direction: _state.direction,
      ),
    );
  }

  void setSettling({required double progress, required double yShift}) {
    if (_state.phase != PageDeckPhase.canceling) return;
    _set(
      PageDeckSnapshot(
        owner: _state.owner,
        phase: _state.phase,
        progress: progress,
        yShift: yShift,
        commitProgress: 0,
        direction: _state.direction,
      ),
    );
  }

  void setCommitFraction(double commitProgress) {
    if (_state.phase != PageDeckPhase.committing) return;
    _set(
      PageDeckSnapshot(
        owner: _state.owner,
        phase: _state.phase,
        progress: _state.progress,
        yShift: _state.yShift,
        commitProgress: commitProgress,
        direction: _state.direction,
      ),
    );
  }

  void finishOwner(TransitionRoute<dynamic> owner) {
    if (!identical(_state.owner, owner)) return;
    _set(PageDeckSnapshot.idle);
  }

  void _set(PageDeckSnapshot next) {
    if (_state == next) return;
    _state = next;
    // 构建期同步通知会踩 markNeedsBuild 断言，排到微任务；其余阶段立即通知，
    // 保证跟手帧顶页与父页同帧联动。
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      scheduleMicrotask(_changes.notify);
    } else {
      _changes.notify();
    }
  }
}

/// 每个 Navigator 一份共享会话：Expando 挂在 `NavigatorState` 上，
/// Navigator 销毁后自动回收；路由过渡组件 dispose 时只清理自己的 owner 关系。
final Expando<PageDeckSession> _pageDeckSessions = Expando<PageDeckSession>(
  'molia.pageDeckSession',
);

/// 共享会话注册表。
abstract final class PageDeckSessionRegistry {
  const PageDeckSessionRegistry._();

  static PageDeckSession of(NavigatorState navigator) =>
      _pageDeckSessions[navigator] ??= PageDeckSession();
}

/// 顺着 `ProxyAnimation` / `CurvedAnimation` / `TrainHoppingAnimation` 找到驱动
/// 动画的控制器身份：父页的 `secondaryAnimation` 与顶页 `route.animation`
/// 最终都指向同一个 `AnimationController`。
Animation<double>? _pageDeckAnimationRoot(Animation<double>? animation) {
  var current = animation;
  for (var i = 0; i < 32 && current != null; i++) {
    if (current is ProxyAnimation) {
      current = current.parent;
      continue;
    }
    if (current is CurvedAnimation) {
      current = current.parent;
      continue;
    }
    if (current is TrainHoppingAnimation) {
      current = current.currentTrain;
      continue;
    }
    return current;
  }
  return current;
}

/// 两个动画是否由同一个底层控制器驱动（用于确认父页正上方就是会话顶页，
/// 避免祖父页跟着响应预测会话）。
bool sharesPageDeckAnimationRoot(Animation<double> a, Animation<double>? b) {
  final rootA = _pageDeckAnimationRoot(a);
  final rootB = _pageDeckAnimationRoot(b);
  return rootA != null && identical(rootA, rootB);
}

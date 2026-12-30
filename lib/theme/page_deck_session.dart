/// Page Deck 共享手势会话与单路由手势 / 落定状态机。
///
/// [PageDeckSession] 按 Navigator 一份，统一驱动顶页与父页：只暴露不可变快照
/// [PageDeckSnapshot] 与 [changes] 变更信号（ADR-0041 `SnapshotSource` 契约）；
/// 跟手 / 落定期间每帧更新快照，顶页与父页同帧读取同一份进度，提交时不受
/// `route.animation` 跳回影响。
///
/// [PageDeckRouteSession] 是单条路由的手势 / 落定状态机：决定「什么时候」
/// 迁移阶段、采样速度、维持归属；控制器动画、布局与路由调用经
/// [PageDeckRouteHost] 交给路由过渡组件执行，可脱离 widget 树单测。
library;

import 'dart:async';
import 'dart:ui' show clampDouble;

import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:material_ui/material_ui.dart';

import '../utils/snapshot_source.dart';
import 'page_deck_motion.dart';

/// 过渡作用域：根栈全屏页面 / 弹层、宽屏卡片内子页。
enum PageDeckSurfaceScope { fullscreen, modal }

/// 过渡作用域对应的几何配方（唯一 switch 入口）。
extension PageDeckSurfaceGeometry on PageDeckSurfaceScope {
  PageDeckGeometry get geometry => switch (this) {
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
    required this.direction,
  });

  static const PageDeckSnapshot idle = PageDeckSnapshot(
    owner: null,
    phase: PageDeckPhase.idle,
    progress: 0,
    direction: 1,
  );

  final TransitionRoute<dynamic>? owner;
  final PageDeckPhase phase;

  /// 顶页离场进度：0 静止满幅 → 1 完全离场（预测手势 / 提交 / 取消共用）。
  final double progress;

  /// 顶页离场方向：+1 向右、-1 向左。
  final int direction;

  @override
  bool operator ==(Object other) =>
      other is PageDeckSnapshot &&
      identical(other.owner, owner) &&
      other.phase == phase &&
      other.progress == progress &&
      other.direction == direction;

  @override
  int get hashCode =>
      Object.hash(identityHashCode(owner), phase, progress, direction);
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
  int get direction => _state.direction;

  void beginGesture({
    required TransitionRoute<dynamic> owner,
    required int direction,
    required double progress,
  }) {
    _set(
      PageDeckSnapshot(
        owner: owner,
        phase: PageDeckPhase.dragging,
        progress: progress,
        direction: direction,
      ),
    );
  }

  void updateGesture({required double progress, required int direction}) {
    if (_state.phase != PageDeckPhase.dragging) return;
    _set(
      PageDeckSnapshot(
        owner: _state.owner,
        phase: _state.phase,
        progress: progress,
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
        direction: _state.direction,
      ),
    );
  }

  /// 提交 / 取消落定期间更新顶页离场进度（父页同帧按同一 p 联动）。
  void setProgress(double progress) {
    if (_state.phase != PageDeckPhase.committing &&
        _state.phase != PageDeckPhase.canceling) {
      return;
    }
    _set(
      PageDeckSnapshot(
        owner: _state.owner,
        phase: _state.phase,
        progress: progress,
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

/// 单条路由手势 / 落定状态机的阶段。
///
/// [gesture] 覆盖减弱动效下不写共享快照的手势；[awaitingRoute] 表示取消弹簧
/// 已落定，等框架把 `route.animation` 拉回 1.0 后再交还会话。
enum PageDeckRoutePhase { idle, gesture, committing, canceling, awaitingRoute }

/// 单条路由手势 / 落定效果宿主（生产实现是路由过渡 State）。
///
/// 会话只决定「什么时候」：阶段迁移、速度采样、归属与落定节奏都在
/// [PageDeckRouteSession]；控制器动画、布局 / 物理像素进度与路由调用由宿主
/// 执行。测试可注入记录型假宿主与假时钟，脱离 widget 树验证时机。
abstract interface class PageDeckRouteHost {
  TransitionRoute<dynamic> get route;

  /// 当前路由是否仍是栈顶（提交时 PopScope 拒绝仍为 true → 退回取消）。
  bool get routeIsCurrent;

  /// `route.animation` 当前值（取消落定后等它回到 1.0 才交还会话）。
  double get routeAnimationValue;

  void routeStartGesture({required double progress});
  void routeUpdateGesture({required double progress});
  void routeCommitGesture();
  void routeCancelGesture();

  /// 停掉进度 / 提交两条落定控制器（新拖动或清理会话）。
  void stopMotion();

  /// 执行一次落定动画（[phase] 为 committing / canceling），正常结束或
  /// 出错后调用 [onSettled]；会话按 settleId 丢弃过期回调。
  void startSettle({
    required PageDeckPhase phase,
    required double fromProgress,
    required double velocity,
    required void Function() onSettled,
  });
}

/// 速度采样时钟（默认取系统帧时间戳，测试注入假时钟）。
typedef PageDeckClock = Duration Function();

Duration _systemFrameClock() =>
    SchedulerBinding.instance.currentSystemFrameTimeStamp;

/// 单条路由的预测手势 / 落定状态机。
///
/// 负责手势阶段、提交 / 取消落定、settleId 代次、速度采样、减弱动效、归属
/// 判断，以及取消落定后等框架动画回到 1.0 的交接；宿主只执行控制器运动、
/// 布局读取与路由调用。
class PageDeckRouteSession {
  PageDeckRouteSession({
    required this.session,
    required this.host,
    PageDeckClock? clock,
  }) : _clock = clock ?? _systemFrameClock;

  static const double _maxVelocity = 8.0;
  static const double _settleVelocityMin = -4.0;
  static const double _settleVelocityMax = 2.0;
  static const double _freshSampleWindowSeconds = 0.25;
  static const double _minSampleDeltaSeconds = 0.004;
  static const Duration _velocityMaxAge = Duration(milliseconds: 150);

  final PageDeckSession session;
  final PageDeckRouteHost host;
  final PageDeckClock _clock;

  PageDeckRoutePhase _phase = PageDeckRoutePhase.idle;
  bool _disposed = false;
  bool _gestureReduceMotion = false;
  bool _fromRight = false;
  int _settleId = 0;
  double _progressVelocity = 0;
  Duration? _velocitySampleTime;
  double _velocitySampleProgress = 0;

  PageDeckRoutePhase get phase => _phase;

  /// 预测手势进行中（开始事件已接受、尚未提交 / 取消）。
  bool get isGesturing => _phase == PageDeckRoutePhase.gesture;

  /// 最近一次手势由右缘触发（只决定进度归一化侧，不决定视觉方向）。
  bool get fromRight => _fromRight;

  /// 手势开始：重置旧落定并记录本次手势参数；非减弱动效时接管共享会话。
  void gestureStart({
    required double progress,
    required double frameworkProgress,
    required int direction,
    required bool fromRight,
    required bool reduceMotion,
  }) {
    if (_disposed) return;
    _settleId++;
    _phase = PageDeckRoutePhase.gesture;
    _gestureReduceMotion = reduceMotion;
    _fromRight = fromRight;
    _resetVelocitySamples();
    host.stopMotion();
    host.routeStartGesture(progress: frameworkProgress);
    if (!reduceMotion) {
      session.beginGesture(
        owner: host.route,
        direction: direction,
        progress: progress,
      );
    }
  }

  /// 跟手进度更新：减弱动效时只更新路由并退出共享会话，不采样速度。
  void gestureUpdate({
    required double progress,
    required double frameworkProgress,
    required int direction,
    required bool reduceMotion,
  }) {
    if (_disposed || _phase != PageDeckRoutePhase.gesture) return;
    host.routeUpdateGesture(progress: frameworkProgress);
    final bool reduce = _gestureReduceMotion || reduceMotion;
    _gestureReduceMotion = reduce;
    if (reduce) {
      if (identical(session.owner, host.route)) {
        session.finishOwner(host.route);
      }
      return;
    }
    _updateVelocity(progress: progress);
    if (!identical(session.owner, host.route) ||
        session.phase != PageDeckPhase.dragging) {
      session.beginGesture(
        owner: host.route,
        direction: direction,
        progress: progress,
      );
    } else {
      session.updateGesture(progress: progress, direction: direction);
    }
  }

  /// 松手提交：被 PopScope 拒绝（路由仍 current）时回退为取消落定。
  void gestureCommit({required bool reduceMotion}) {
    if (_disposed || _phase != PageDeckRoutePhase.gesture) return;
    final bool reduce = _gestureReduceMotion || reduceMotion;
    if (reduce) {
      _phase = PageDeckRoutePhase.idle;
      host.routeCommitGesture();
      _finish();
      return;
    }
    final double velocity = _settleVelocity();
    _phase = PageDeckRoutePhase.idle;
    host.routeCommitGesture();
    // Pop 被 PopScope 等拒绝时路由仍是 current：退回原位而不是把顶页留在终态。
    if (host.routeIsCurrent) {
      _startSettle(PageDeckPhase.canceling, velocity: velocity);
      return;
    }
    if (!identical(session.owner, host.route)) return;
    _startSettle(PageDeckPhase.committing);
  }

  /// 手势取消：归属仍在当前路由时弹簧回位，否则直接清理会话。
  void gestureCancel({required bool reduceMotion}) {
    if (_disposed || _phase != PageDeckRoutePhase.gesture) return;
    final bool reduce = _gestureReduceMotion || reduceMotion;
    if (reduce) {
      _phase = PageDeckRoutePhase.idle;
      host.routeCancelGesture();
      _finish();
      return;
    }
    final double velocity = _settleVelocity();
    _phase = PageDeckRoutePhase.idle;
    host.routeCancelGesture();
    if (!identical(session.owner, host.route)) {
      _finish();
      return;
    }
    _startSettle(PageDeckPhase.canceling, velocity: velocity);
  }

  /// 落定控制器逐帧回调：只接受当前阶段且仍拥有共享会话的进度。
  void motionTick({required PageDeckPhase phase, required double progress}) {
    if (_disposed) return;
    final bool active = switch (phase) {
      PageDeckPhase.committing => _phase == PageDeckRoutePhase.committing,
      PageDeckPhase.canceling =>
        _phase == PageDeckRoutePhase.canceling ||
            _phase == PageDeckRoutePhase.awaitingRoute,
      _ => false,
    };
    if (!active) return;
    if (!identical(session.owner, host.route)) return;
    session.setProgress(progress);
  }

  /// 路由动画变化：取消落定等到 `route.animation >= 1.0` 才交还会话。
  void routeAnimationChanged() {
    if (_disposed) return;
    if (_phase != PageDeckRoutePhase.awaitingRoute) return;
    if (host.routeAnimationValue >= 1.0) _finish();
  }

  /// 组件销毁：作废在途落定、停掉控制器并清掉自己的 ownership。
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _phase = PageDeckRoutePhase.idle;
    _settleId++;
    host.stopMotion();
    session.finishOwner(host.route);
  }

  void _startSettle(PageDeckPhase phase, {double velocity = 0}) {
    final int id = ++_settleId;
    _phase = phase == PageDeckPhase.committing
        ? PageDeckRoutePhase.committing
        : PageDeckRoutePhase.canceling;
    session.setPhase(phase);
    host.startSettle(
      phase: phase,
      fromProgress: clampDouble(session.progress, 0, 1),
      velocity: velocity,
      onSettled: () => _handleSettled(id, phase),
    );
  }

  void _handleSettled(int id, PageDeckPhase phase) {
    if (_disposed || id != _settleId) return;
    if (phase == PageDeckPhase.committing) {
      // 提交后等框架 reverse 结束销毁路由；期间保持终帧。
      return;
    }
    if (_phase != PageDeckRoutePhase.canceling) return;
    if (host.routeAnimationValue >= 1.0) {
      _finish();
    } else {
      _phase = PageDeckRoutePhase.awaitingRoute;
    }
  }

  /// 统一清理：手势 / 落定字段、速度采样、控制器与共享会话 ownership。
  void _finish() {
    _phase = PageDeckRoutePhase.idle;
    _settleId++;
    _gestureReduceMotion = false;
    _fromRight = false;
    _resetVelocitySamples();
    host.stopMotion();
    session.finishOwner(host.route);
  }

  void _resetVelocitySamples() {
    _progressVelocity = 0;
    _velocitySampleTime = null;
    _velocitySampleProgress = 0;
  }

  void _updateVelocity({required double progress}) {
    final Duration now = _clock();
    final Duration? last = _velocitySampleTime;
    if (last == null) {
      _velocitySampleTime = now;
      _velocitySampleProgress = progress;
      return;
    }
    if (now <= last) return;
    final double dt = (now - last).inMicroseconds / 1e6;
    if (dt > _freshSampleWindowSeconds) {
      _velocitySampleTime = now;
      _velocitySampleProgress = progress;
      _progressVelocity = 0;
      return;
    }
    if (dt < _minSampleDeltaSeconds) return;
    _progressVelocity = ((progress - _velocitySampleProgress) / dt).clamp(
      -_maxVelocity,
      _maxVelocity,
    );
    _velocitySampleTime = now;
    _velocitySampleProgress = progress;
  }

  double _settleVelocity() {
    final Duration? sample = _velocitySampleTime;
    if (sample == null) return 0;
    final Duration age = _clock() - sample;
    if (age > _velocityMaxAge) return 0;
    return _progressVelocity
        .clamp(_settleVelocityMin, _settleVelocityMax)
        .toDouble();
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

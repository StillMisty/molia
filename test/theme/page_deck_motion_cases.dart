import 'dart:ui' show Size, TextDirection;

import 'package:flutter/painting.dart' show BorderRadius, Radius;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart'
    show OverlayEntry, TransitionRoute;
import 'package:molia/theme/page_deck_motion.dart';
import 'package:molia/theme/page_deck_session.dart';

/// 酷安式横滑预测返回纯运动模型回归（ADR-0050）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // 与真机实测同口径：1272×2800，设备圆角 135（逻辑测试直接按像素值）。
  const viewport = Size(1272, 2800);

  test('顶页：offsetX = direction × width × p 严格 1:1 整屏横滑', () {
    const steps = <double>[300, 600, 900];
    for (final dx in steps) {
      final p = dx / viewport.width;
      final frame = PageDeckMotion.topFrame(
        progress: p,
        direction: 1,
        viewport: viewport,
        geometry: PageDeckGeometry.fullscreen,
      );
      expect(frame.offsetX, closeTo(dx, 1e-9));
    }
    final rightEdge = PageDeckMotion.topFrame(
      progress: 0.5,
      direction: -1,
      viewport: viewport,
      geometry: PageDeckGeometry.fullscreen,
    );
    expect(rightEdge.offsetX, closeTo(-636, 1e-9));
    expect(
      PageDeckMotion.topFrame(
        progress: -0.2,
        direction: 1,
        viewport: viewport,
        geometry: PageDeckGeometry.fullscreen,
      ).offsetX,
      0,
    );
    expect(
      PageDeckMotion.topFrame(
        progress: 1.4,
        direction: 1,
        viewport: viewport,
        geometry: PageDeckGeometry.fullscreen,
      ).offsetX,
      1272,
    );
    expect(PageDeckTopFrame.neutral.offsetX, 0);
    expect(PageDeckTopFrame.neutral.cornerRadius, BorderRadius.zero);
  });

  test('绝对物理坐标进度：Android touchOffset 为物理像素、支持非零左边界', () {
    // PLQ110：物理宽 1272，dpr 3.5，逻辑宽 363.4286。
    const physicalWidth = 1272.0;
    const logicalWidth = 1272 / 3.5;
    const startTouch = 30.0;
    expect(
      PageDeckMotion.touchProgress(
        touchPhysicalX: startTouch,
        physicalLeft: 0,
        physicalWidth: physicalWidth,
        fromRight: false,
      ),
      closeTo(30 / 1272, 1e-9),
      reason: 'start touchOffset=30 非 0 也要按绝对物理位置映射，不丢 0..30 段',
    );
    for (final x in const <double>[300, 600, 900]) {
      final p = PageDeckMotion.touchProgress(
        touchPhysicalX: x,
        physicalLeft: 0,
        physicalWidth: physicalWidth,
        fromRight: false,
      );
      expect(p, closeTo(x / 1272, 1e-9));
      final frame = PageDeckMotion.topFrame(
        progress: p,
        direction: 1,
        viewport: const Size(logicalWidth, 800),
        geometry: PageDeckGeometry.fullscreen,
      );
      expect(
        frame.offsetX,
        closeTo(x / 3.5, 1e-6),
        reason: '物理 $x px 对应逻辑 ${x / 3.5} dp，严格 1:1 跟手',
      );
    }
    // 右边缘滑入镜像。
    expect(
      PageDeckMotion.touchProgress(
        touchPhysicalX: 972,
        physicalLeft: 0,
        physicalWidth: physicalWidth,
        fromRight: true,
      ),
      closeTo(300 / 1272, 1e-9),
    );
    // 宽屏卡片 / 弹层非零左边界：物理区域 [175, 1272) → 宽 1097。
    expect(
      PageDeckMotion.touchProgress(
        touchPhysicalX: 175 + 1097 * 0.5,
        physicalLeft: 175,
        physicalWidth: 1097,
        fromRight: false,
      ),
      closeTo(0.5, 1e-9),
    );
    expect(
      PageDeckMotion.touchProgress(
        touchPhysicalX: 175 + 1097 * 0.25,
        physicalLeft: 175,
        physicalWidth: 1097,
        fromRight: true,
      ),
      closeTo(0.75, 1e-9),
    );
    expect(
      PageDeckMotion.touchProgress(
        touchPhysicalX: 0,
        physicalLeft: 175,
        physicalWidth: 1097,
        fromRight: false,
      ),
      0,
    );
    expect(
      PageDeckMotion.touchProgress(
        touchPhysicalX: 5000,
        physicalLeft: 0,
        physicalWidth: 1272,
        fromRight: false,
      ),
      1,
    );
    expect(PageDeckMotion.visualDirection(TextDirection.ltr), 1);
    expect(PageDeckMotion.visualDirection(TextDirection.rtl), -1);
  });

  test('顶页圆角：过渡期间恒定使用设备圆角 / 32dp 回退 / 弹层上限', () {
    const deviceRadii = BorderRadius.all(Radius.circular(135));
    for (final p in <double>[0, 0.25, 0.5, 0.75, 1]) {
      final frame = PageDeckMotion.topFrame(
        progress: p,
        direction: 1,
        viewport: viewport,
        geometry: PageDeckGeometry.fullscreen,
        deviceCornerRadii: deviceRadii,
      );
      expect(frame.cornerRadius, deviceRadii, reason: '设备圆角逐帧恒定，不随 p 变化');
    }
    final fallback = PageDeckMotion.topFrame(
      progress: 0.5,
      direction: 1,
      viewport: viewport,
      geometry: PageDeckGeometry.fullscreen,
    );
    expect(
      fallback.cornerRadius,
      BorderRadius.circular(M3EShapes.extraLargeIncreased),
      reason: '无设备圆角时回退 M3EShapes.extraLargeIncreased（32dp）',
    );
    final modal = PageDeckMotion.topFrame(
      progress: 0.5,
      direction: 1,
      viewport: viewport,
      geometry: PageDeckGeometry.modal,
      deviceCornerRadii: deviceRadii,
    );
    expect(
      modal.cornerRadius,
      BorderRadius.circular(M3EShapes.large),
      reason: '弹层内子页保持较小作用域上限，不套设备大圆角',
    );
  });

  test('父页：0.25W 视差与 0.5×(1-p) 主题 scrim（无缩放 / 下移 / 错峰）', () {
    final covered = PageDeckMotion.parentFrame(
      progress: 0,
      direction: 1,
      viewport: viewport,
    );
    expect(covered.offsetX, closeTo(-0.25 * 1272, 1e-9));
    expect(covered.scrimOpacity, closeTo(0.5, 1e-9));

    final p47 = 600 / 1272;
    final measured47 = PageDeckMotion.parentFrame(
      progress: p47,
      direction: 1,
      viewport: viewport,
    );
    expect(
      measured47.offsetX,
      closeTo(-168, 0.5),
      reason: '实测 p≈0.47 时黄色图标左移 168px',
    );
    expect(
      measured47.scrimOpacity,
      closeTo(0.5 * (1 - p47), 1e-9),
      reason: '实测亮黄 255→188 对应 alpha 0.5×(1-p)',
    );

    final p71 = 900 / 1272;
    final measured71 = PageDeckMotion.parentFrame(
      progress: p71,
      direction: 1,
      viewport: viewport,
    );
    expect(
      measured71.offsetX,
      closeTo(-93, 0.5),
      reason: '实测 p≈0.707 时黄色图标左移 93px',
    );
    expect(measured71.scrimOpacity, closeTo(0.5 * (1 - p71), 1e-9));

    final revealed = PageDeckMotion.parentFrame(
      progress: 1,
      direction: 1,
      viewport: viewport,
    );
    expect(revealed.offsetX, 0);
    expect(revealed.scrimOpacity, 0);

    final mirrored = PageDeckMotion.parentFrame(
      progress: p47,
      direction: -1,
      viewport: viewport,
    );
    expect(mirrored.offsetX, closeTo(168, 0.5));
    expect(mirrored.scrimOpacity, measured47.scrimOpacity);

    final clampedLow = PageDeckMotion.parentFrame(
      progress: -0.2,
      direction: 1,
      viewport: viewport,
    );
    expect(clampedLow.offsetX, closeTo(-318, 1e-9));
    expect(clampedLow.scrimOpacity, 0.5);
    final clampedHigh = PageDeckMotion.parentFrame(
      progress: 1.5,
      direction: 1,
      viewport: viewport,
    );
    expect(clampedHigh.offsetX, 0);
    expect(clampedHigh.scrimOpacity, 0);
  });

  test('程序化进度与时长：同一横滑模型，320ms，M3 曲线', () {
    expect(PageDeckGeometry.slideDuration, const Duration(milliseconds: 320));
    expect(
      PageDeckGeometry.commitDuration.inMilliseconds,
      inInclusiveRange(300, 320),
    );
    expect(PageDeckGeometry.motionCurve, M3EMotion.emphasizedDecelerate);
    expect(
      PageDeckMotion.programmaticProgress(animationValue: 0),
      closeTo(1, 1e-9),
      reason: 'push 从 p=1（新页在屏外）开始',
    );
    expect(
      PageDeckMotion.programmaticProgress(animationValue: 1),
      closeTo(0, 1e-9),
      reason: 'push 结束 p=0（满幅静止）',
    );
    expect(
      PageDeckMotion.programmaticProgress(animationValue: 0.5),
      closeTo(1 - M3EMotion.emphasizedDecelerate.transform(0.5), 1e-9),
    );
    expect(
      PageDeckMotion.programmaticProgress(animationValue: 0.2),
      greaterThan(PageDeckMotion.programmaticProgress(animationValue: 0.8)),
      reason: '返回反向时 p 单调走向 1',
    );
  });

  group('PageDeckRouteSession（host 驱动时机状态机）', () {
    test('手势开始 / 跟手 / 提交：归属、速度采样与落定 tick', () {
      final session = PageDeckSession();
      final route = _FakeRoute();
      final host = _RecordingHost(route);
      var now = Duration.zero;
      final machine = PageDeckRouteSession(
        session: session,
        host: host,
        clock: () => now,
      );

      machine.gestureStart(
        progress: 0.2,
        frameworkProgress: 0.8,
        direction: 1,
        fromRight: true,
        reduceMotion: false,
      );
      expect(machine.phase, PageDeckRoutePhase.gesture);
      expect(machine.fromRight, isTrue);
      expect(host.stopCount, greaterThan(0));
      expect(host.startProgress, 0.8);
      expect(session.owner, same(route));
      expect(session.phase, PageDeckPhase.dragging);
      expect(session.progress, 0.2);
      expect(session.direction, 1);

      machine.gestureUpdate(
        progress: 0.3,
        frameworkProgress: 0.7,
        direction: 1,
        reduceMotion: false,
      );
      expect(host.updateProgress, 0.7);
      expect(session.progress, 0.3);

      now = const Duration(milliseconds: 50);
      machine.gestureUpdate(
        progress: 0.4,
        frameworkProgress: 0.6,
        direction: 1,
        reduceMotion: false,
      );
      expect(session.progress, 0.4);

      machine.gestureCommit(reduceMotion: false);
      expect(route.current, isFalse);
      expect(host.commitCount, 1);
      expect(host.settles, hasLength(1));
      expect(host.settles.single.phase, PageDeckPhase.committing);
      expect(host.settles.single.fromProgress, 0.4);
      expect(session.phase, PageDeckPhase.committing);
      expect(machine.phase, PageDeckRoutePhase.committing);

      machine.motionTick(phase: PageDeckPhase.committing, progress: 0.9);
      expect(session.progress, 0.9);
      // 提交落定完成后保持终帧直到路由销毁。
      host.completeLastSettle();
      expect(machine.phase, PageDeckRoutePhase.committing);
      expect(session.owner, same(route));
    });

    test('Pop 被拒绝时回退取消落定，带 clamp 后的松手速度', () {
      final session = PageDeckSession();
      final route = _FakeRoute();
      final host = _RecordingHost(route)..rejectPop = true;
      var now = Duration.zero;
      final machine = PageDeckRouteSession(
        session: session,
        host: host,
        clock: () => now,
      );

      machine.gestureStart(
        progress: 0,
        frameworkProgress: 0,
        direction: 1,
        fromRight: false,
        reduceMotion: false,
      );
      machine.gestureUpdate(
        progress: 0.2,
        frameworkProgress: 0.2,
        direction: 1,
        reduceMotion: false,
      );
      now = const Duration(milliseconds: 10);
      machine.gestureUpdate(
        progress: 0,
        frameworkProgress: 0,
        direction: 1,
        reduceMotion: false,
      );
      machine.gestureCommit(reduceMotion: false);

      expect(route.current, isTrue);
      expect(host.settles, hasLength(1));
      expect(host.settles.single.phase, PageDeckPhase.canceling);
      expect(host.settles.single.fromProgress, 0);
      expect(host.settles.single.velocity, lessThan(0));
      expect(host.settles.single.velocity, greaterThanOrEqualTo(-4.0));
      expect(machine.phase, PageDeckRoutePhase.canceling);
      expect(session.phase, PageDeckPhase.canceling);
    });

    test('取消落定：动画未回 1.0 时等 routeAnimationChanged，归零后交还会话', () {
      final session = PageDeckSession();
      final route = _FakeRoute();
      final host = _RecordingHost(route);
      final machine = PageDeckRouteSession(
        session: session,
        host: host,
        clock: () => Duration.zero,
      );

      machine.gestureStart(
        progress: 0.4,
        frameworkProgress: 0.6,
        direction: -1,
        fromRight: false,
        reduceMotion: false,
      );
      machine.gestureCancel(reduceMotion: false);
      expect(host.settles.single.phase, PageDeckPhase.canceling);
      expect(host.settles.single.fromProgress, 0.4);
      expect(session.direction, -1);
      final stopsBefore = host.stopCount;

      host.animationValue = 0.5;
      host.completeLastSettle();
      expect(machine.phase, PageDeckRoutePhase.awaitingRoute);
      expect(session.phase, PageDeckPhase.canceling);

      host.animationValue = 0.8;
      machine.routeAnimationChanged();
      expect(machine.phase, PageDeckRoutePhase.awaitingRoute);

      host.animationValue = 1.0;
      machine.routeAnimationChanged();
      expect(machine.phase, PageDeckRoutePhase.idle);
      expect(session.owner, isNull);
      expect(session.phase, PageDeckPhase.idle);
      expect(host.stopCount, greaterThan(stopsBefore));
    });

    test('取消落定时动画已在 1.0 立即完成；旧落定回调按 settleId 丢弃', () {
      final session = PageDeckSession();
      final route = _FakeRoute();
      final host = _RecordingHost(route);
      final machine = PageDeckRouteSession(
        session: session,
        host: host,
        clock: () => Duration.zero,
      );

      machine.gestureStart(
        progress: 0.4,
        frameworkProgress: 0.6,
        direction: 1,
        fromRight: false,
        reduceMotion: false,
      );
      machine.gestureCancel(reduceMotion: false);
      host.completeLastSettle();
      expect(machine.phase, PageDeckRoutePhase.idle);
      expect(session.owner, isNull);

      // 旧提交落定回调在新手势开始后到达，必须被 settleId 丢弃。
      route.current = true;
      machine.gestureStart(
        progress: 0.1,
        frameworkProgress: 0.9,
        direction: 1,
        fromRight: false,
        reduceMotion: false,
      );
      machine.gestureUpdate(
        progress: 0.5,
        frameworkProgress: 0.5,
        direction: 1,
        reduceMotion: false,
      );
      machine.gestureCommit(reduceMotion: false);
      final staleCommit = host.settleCallbacks.last;
      final oldSettleCount = host.settles.length;

      route.current = true;
      machine.gestureStart(
        progress: 0.2,
        frameworkProgress: 0.8,
        direction: 1,
        fromRight: false,
        reduceMotion: false,
      );
      staleCommit();
      expect(machine.phase, PageDeckRoutePhase.gesture);
      expect(session.phase, PageDeckPhase.dragging);
      expect(session.progress, 0.2);
      expect(host.settles.length, oldSettleCount);
    });

    test('减弱动效：不写共享会话、不采样、不启动落定，提交 / 取消直达', () {
      final session = PageDeckSession();
      final route = _FakeRoute();
      final host = _RecordingHost(route);
      final machine = PageDeckRouteSession(
        session: session,
        host: host,
        clock: () => Duration.zero,
      );

      machine.gestureStart(
        progress: 0.5,
        frameworkProgress: 0.5,
        direction: 1,
        fromRight: false,
        reduceMotion: true,
      );
      expect(session.owner, isNull);
      expect(host.stopCount, greaterThan(0));
      expect(host.startProgress, 0.5);

      machine.gestureUpdate(
        progress: 0.7,
        frameworkProgress: 0.3,
        direction: 1,
        reduceMotion: false,
      );
      expect(host.updateProgress, 0.3);
      expect(session.owner, isNull);

      machine.gestureCommit(reduceMotion: false);
      expect(host.commitCount, 1);
      expect(host.stopCount, greaterThan(0));
      expect(host.settles, isEmpty);
      expect(machine.phase, PageDeckRoutePhase.idle);
      expect(session.owner, isNull);

      // 跟手中途打开减弱动效：退出共享会话且提交不再落定。
      host
        ..commitCount = 0
        ..cancelCount = 0
        ..stopCount = 0;
      machine.gestureStart(
        progress: 0.2,
        frameworkProgress: 0.8,
        direction: 1,
        fromRight: false,
        reduceMotion: false,
      );
      expect(session.owner, same(route));
      machine.gestureUpdate(
        progress: 0.4,
        frameworkProgress: 0.6,
        direction: 1,
        reduceMotion: true,
      );
      expect(session.owner, isNull);
      expect(machine.phase, PageDeckRoutePhase.gesture);
      machine.gestureCancel(reduceMotion: false);
      expect(host.cancelCount, 1);
      expect(host.settles, isEmpty);
      expect(machine.phase, PageDeckRoutePhase.idle);
    });

    test('归属丢失：取消直接清理且不落定；dispose 作废旧回调', () {
      final session = PageDeckSession();
      final route = _FakeRoute();
      final otherRoute = _FakeRoute();
      final host = _RecordingHost(route);
      final machine = PageDeckRouteSession(
        session: session,
        host: host,
        clock: () => Duration.zero,
      );

      machine.gestureStart(
        progress: 0.3,
        frameworkProgress: 0.7,
        direction: 1,
        fromRight: false,
        reduceMotion: false,
      );
      session.beginGesture(owner: otherRoute, direction: 1, progress: 0.6);
      machine.gestureCancel(reduceMotion: false);
      expect(host.settles, isEmpty);
      expect(machine.phase, PageDeckRoutePhase.idle);
      expect(session.owner, same(otherRoute));
      expect(session.progress, 0.6);

      session.finishOwner(otherRoute);
      machine.gestureStart(
        progress: 0.4,
        frameworkProgress: 0.6,
        direction: 1,
        fromRight: false,
        reduceMotion: false,
      );
      machine.gestureCommit(reduceMotion: false);
      expect(host.settles, hasLength(1));
      final pending = host.settleCallbacks.last;
      machine.dispose();
      expect(session.owner, isNull);
      expect(machine.phase, PageDeckRoutePhase.idle);
      pending();
      expect(machine.phase, PageDeckRoutePhase.idle);
    });
  });
}

class _FakeRoute extends TransitionRoute<void> {
  bool current = true;

  @override
  bool get isCurrent => current;

  @override
  bool get popGestureEnabled => true;

  @override
  bool get opaque => true;

  @override
  Duration get transitionDuration => Duration.zero;

  @override
  Duration get reverseTransitionDuration => Duration.zero;

  @override
  Iterable<OverlayEntry> createOverlayEntries() => const <OverlayEntry>[];
}

class _RecordingHost implements PageDeckRouteHost {
  _RecordingHost(this.route);

  @override
  final _FakeRoute route;

  bool rejectPop = false;
  double animationValue = 1.0;
  int stopCount = 0;
  int commitCount = 0;
  int cancelCount = 0;
  double? startProgress;
  double? updateProgress;
  final List<({PageDeckPhase phase, double fromProgress, double velocity})>
  settles = <({PageDeckPhase phase, double fromProgress, double velocity})>[];
  final List<void Function()> settleCallbacks = <void Function()>[];

  @override
  bool get routeIsCurrent => route.current;

  @override
  double get routeAnimationValue => animationValue;

  @override
  void routeStartGesture({required double progress}) {
    startProgress = progress;
  }

  @override
  void routeUpdateGesture({required double progress}) {
    updateProgress = progress;
  }

  @override
  void routeCommitGesture() {
    commitCount++;
    if (!rejectPop) route.current = false;
  }

  @override
  void routeCancelGesture() {
    cancelCount++;
  }

  @override
  void stopMotion() {
    stopCount++;
  }

  @override
  void startSettle({
    required PageDeckPhase phase,
    required double fromProgress,
    required double velocity,
    required void Function() onSettled,
  }) {
    settles.add((phase: phase, fromProgress: fromProgress, velocity: velocity));
    settleCallbacks.add(onSettled);
  }

  void completeLastSettle() => settleCallbacks.last();
}

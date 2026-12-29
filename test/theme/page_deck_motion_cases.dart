import 'package:flutter/animation.dart';
import 'package:flutter/painting.dart' show BorderRadius, Radius;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:molia/theme/page_deck_motion.dart';

/// Android 16 / Material 3 官方预测返回规格的纯运动模型回归（ADR-0049）。
void main() {
  const viewport = Size(400, 800);

  test('shared element 跟手：scale 1→0.90、xShift (W/20)-8、yShift 映射上限', () {
    expect(PageDeckMotion.xShiftLimit(400), closeTo(12, 1e-9));
    expect(PageDeckMotion.xShiftLimit(1280), closeTo(56, 1e-9));
    expect(PageDeckMotion.xShiftLimit(100), 0, reason: '小视口不能出现负位移上限');
    expect(PageDeckMotion.yShiftLimit(800), closeTo(32, 1e-9));

    final rest = PageDeckMotion.topFrame(
      progress: 0,
      direction: 1,
      viewport: viewport,
      geometry: PageDeckGeometry.fullscreen,
    );
    expect(rest.offsetX, 0);
    expect(rest.offsetY, 0);
    expect(rest.scale, 1);
    expect(rest.opacity, 1);
    expect(rest.cornerRadius, BorderRadius.zero);
    expect(rest.shadowOpacity, 0);

    final mid = PageDeckMotion.topFrame(
      progress: 0.5,
      direction: 1,
      viewport: viewport,
      geometry: PageDeckGeometry.fullscreen,
      yShift: 12,
    );
    expect(mid.offsetX, closeTo(6, 1e-9), reason: 'xShift 上限 12 的 50%');
    expect(mid.offsetY, 12);
    expect(mid.scale, closeTo(0.95, 1e-9));
    expect(mid.opacity, 1);
    expect(
      mid.cornerRadius,
      BorderRadius.circular(32 * 0.5),
      reason: '无设备圆角时回退 0→32dp',
    );
    expect(mid.shadowOpacity, greaterThan(0));
    expect(
      mid.shadowOpacity,
      lessThanOrEqualTo(PageDeckGeometry.shadowMaxOpacity),
    );

    final exited = PageDeckMotion.topFrame(
      progress: 1,
      direction: -1,
      viewport: viewport,
      geometry: PageDeckGeometry.fullscreen,
    );
    expect(exited.offsetX, -12, reason: '按离场方向镜像');
    expect(exited.scale, closeTo(0.90, 1e-9));
    expect(exited.cornerRadius, BorderRadius.circular(32));

    final modal = PageDeckMotion.topFrame(
      progress: 1,
      direction: 1,
      viewport: viewport,
      geometry: PageDeckGeometry.modal,
      deviceCornerRadii: const BorderRadius.all(Radius.circular(24)),
    );
    expect(
      modal.cornerRadius,
      BorderRadius.circular(M3EShapes.large),
      reason: '弹层内子页保持较小最大圆角，不套设备大圆角',
    );
    expect(
      modal.cornerRadius,
      isNot(const BorderRadius.all(Radius.circular(24))),
    );

    final device = PageDeckMotion.topFrame(
      progress: 0.4,
      direction: 1,
      viewport: viewport,
      geometry: PageDeckGeometry.fullscreen,
      deviceCornerRadii: const BorderRadius.all(Radius.circular(24)),
    );
    expect(
      device.cornerRadius,
      const BorderRadius.all(Radius.circular(24)),
      reason: '根栈优先 MediaQuery.displayCornerRadiiOf 设备圆角',
    );

    // 取消轻微过冲：进度略负时 scale 略大于 1、位移反向，但圆角 / 投影截断。
    final overshoot = PageDeckMotion.topFrame(
      progress: -0.02,
      direction: 1,
      viewport: viewport,
      geometry: PageDeckGeometry.fullscreen,
    );
    expect(overshoot.scale, greaterThan(1));
    expect(overshoot.scale, lessThan(1.01));
    expect(overshoot.offsetX, lessThan(0));
    expect(overshoot.cornerRadius, BorderRadius.zero);
    expect(overshoot.shadowOpacity, 0);
  });

  test('yShift 纵向拖动：easeOut 映射并 clamp ±((H/20)-8)', () {
    expect(
      PageDeckMotion.yShiftForDrag(
        startY: 300,
        currentY: 700,
        viewportHeight: 800,
      ),
      closeTo(Curves.easeOut.transform(0.5) * 32, 1e-9),
    );
    expect(
      PageDeckMotion.yShiftForDrag(
        startY: 700,
        currentY: 300,
        viewportHeight: 800,
      ),
      closeTo(-Curves.easeOut.transform(0.5) * 32, 1e-9),
    );
    expect(
      PageDeckMotion.yShiftForDrag(
        startY: 0,
        currentY: 800,
        viewportHeight: 800,
      ),
      closeTo(32, 1e-9),
      reason: '拖到一屏高度时达到 yShift 上限',
    );
    expect(
      PageDeckMotion.yShiftForDrag(
        startY: 0,
        currentY: 5000,
        viewportHeight: 800,
      ),
      closeTo(32, 1e-9),
      reason: '超出视口仍 clamp 在上限，不突然越界',
    );
    expect(
      PageDeckMotion.yShiftForDrag(
        startY: 300,
        currentY: 300,
        viewportHeight: 800,
      ),
      0,
    );
  });

  test('提交帧：10% 屏高送出、scale 回 1、yShift 回 0、opacity→0 连续', () {
    const deviceRadii = BorderRadius.all(Radius.circular(24));
    final start = PageDeckMotion.commitTopFrame(
      startProgress: 0.5,
      startYShift: 12,
      commitFraction: 0,
      direction: 1,
      viewport: viewport,
      geometry: PageDeckGeometry.fullscreen,
    );
    expect(start.offsetX, closeTo(6, 1e-9));
    expect(start.offsetY, 12);
    expect(start.scale, closeTo(0.95, 1e-9));
    expect(start.opacity, 1);
    expect(start.cornerRadius, BorderRadius.circular(16));
    expect(start.shadowOpacity, greaterThan(0));

    final mid = PageDeckMotion.commitTopFrame(
      startProgress: 0.5,
      startYShift: 12,
      commitFraction: 0.5,
      direction: 1,
      viewport: viewport,
      geometry: PageDeckGeometry.fullscreen,
    );
    expect(mid.offsetX, greaterThan(start.offsetX));
    expect(mid.offsetX, lessThan(80));
    expect(mid.offsetY, closeTo(6, 1e-9));
    expect(mid.scale, closeTo(0.975, 1e-9));
    expect(mid.opacity, closeTo(0.5, 1e-9));

    final end = PageDeckMotion.commitTopFrame(
      startProgress: 0.5,
      startYShift: 12,
      commitFraction: 1,
      direction: 1,
      viewport: viewport,
      geometry: PageDeckGeometry.fullscreen,
    );
    expect(end.offsetX, closeTo(80, 1e-9), reason: 'screenHeight * 10%');
    expect(end.offsetY, 0);
    expect(end.scale, 1);
    expect(end.opacity, 0);
    expect(end.cornerRadius, BorderRadius.zero);
    expect(end.shadowOpacity, 0);

    final left = PageDeckMotion.commitTopFrame(
      startProgress: 0.5,
      startYShift: -12,
      commitFraction: 1,
      direction: -1,
      viewport: viewport,
      geometry: PageDeckGeometry.fullscreen,
    );
    expect(left.offsetX, closeTo(-80, 1e-9), reason: '离开方向镜像到左侧');
    expect(left.offsetY, 0);

    final deviceEnd = PageDeckMotion.commitTopFrame(
      startProgress: 0.5,
      startYShift: 0,
      commitFraction: 1,
      direction: 1,
      viewport: viewport,
      geometry: PageDeckGeometry.fullscreen,
      deviceCornerRadii: deviceRadii,
    );
    expect(deviceEnd.cornerRadius, deviceRadii, reason: '设备圆角路径保持常量，不随回退圆角归零');

    final modalEnd = PageDeckMotion.commitTopFrame(
      startProgress: 0.8,
      startYShift: 0,
      commitFraction: 1,
      direction: 1,
      viewport: viewport,
      geometry: PageDeckGeometry.modal,
      deviceCornerRadii: deviceRadii,
    );
    expect(modalEnd.cornerRadius, BorderRadius.zero);
  });

  test('父页：0.95→1 与约 5% 主题 scrim 淡出（无位移 / 视差 / 错峰）', () {
    final covered = PageDeckMotion.parentFrame(progress: 0);
    expect(covered.scale, closeTo(0.95, 1e-9));
    expect(covered.scrimOpacity, closeTo(0.05, 1e-9));

    final mid = PageDeckMotion.parentFrame(progress: 0.5);
    expect(mid.scale, closeTo(0.975, 1e-9));
    expect(mid.scrimOpacity, closeTo(0.025, 1e-9));

    final revealed = PageDeckMotion.parentFrame(progress: 1);
    expect(revealed.scale, 1);
    expect(revealed.scrimOpacity, 0);

    expect(
      PageDeckMotion.parentFrame(progress: -0.2).scale,
      closeTo(0.95, 1e-9),
    );
    expect(PageDeckMotion.parentFrame(progress: 1.5).scale, 1);
    expect(
      PageDeckMotion.commitParentProgress(
        startProgress: 0.4,
        commitFraction: 0.5,
      ),
      closeTo(0.7, 1e-9),
    );
    expect(
      PageDeckMotion.commitParentProgress(
        startProgress: 0.4,
        commitFraction: 1,
      ),
      1,
    );
  });

  test('提交曲线与时长对齐官方参考实现', () {
    expect(PageDeckGeometry.commitMilliseconds, 400);
    expect(PageDeckGeometry.commitCurve, Curves.easeInOutCubicEmphasized);
    expect(PageDeckGeometry.commitScreenHeightFraction, 0.1);
  });
}

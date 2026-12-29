import 'dart:ui' show Size, TextDirection;

import 'package:flutter/animation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:molia/theme/page_deck_motion.dart';

void main() {
  const viewport = Size(400, 800);

  test('顶页：静止满幅、离场缩到 0.88 并圆角到 M3EShapes 档位', () {
    final rest = PageDeckMotion.topFrame(
      progress: 0,
      direction: 1,
      viewport: viewport,
      geometry: PageDeckGeometry.fullscreen,
    );
    expect(rest.offsetX, 0);
    expect(rest.scale, 1);
    expect(rest.cornerRadius, 0);
    expect(rest.edgeHighlight, 0);

    final exited = PageDeckMotion.topFrame(
      progress: 1,
      direction: 1,
      viewport: viewport,
      geometry: PageDeckGeometry.fullscreen,
    );
    expect(exited.offsetX, 400);
    expect(exited.scale, closeTo(0.88, 1e-9));
    expect(exited.cornerRadius, M3EShapes.extraLarge);
    expect(exited.edgeHighlight, 1);

    final modal = PageDeckMotion.topFrame(
      progress: 1,
      direction: -1,
      viewport: viewport,
      geometry: PageDeckGeometry.modal,
    );
    expect(modal.offsetX, -400);
    expect(modal.cornerRadius, M3EShapes.large);
    expect(modal.cornerRadius, lessThan(exited.cornerRadius));
  });

  test('顶页跟手位移与触摸约束：显式 offset 1:1、回弹过冲', () {
    final drag = PageDeckMotion.topFrame(
      progress: 0.35,
      direction: 1,
      viewport: viewport,
      geometry: PageDeckGeometry.fullscreen,
      offsetX: 95,
    );
    expect(drag.offsetX, 95);
    expect(drag.scale, closeTo(1 - 0.12 * 0.35, 1e-9));

    // 取消回弹轻微过冲：进度略负时缩放略大于 1、位移反向，圆角仍截断。
    final overshoot = PageDeckMotion.topFrame(
      progress: -0.02,
      direction: 1,
      viewport: viewport,
      geometry: PageDeckGeometry.fullscreen,
      offsetX: -8,
    );
    expect(overshoot.scale, greaterThan(1));
    expect(overshoot.offsetX, -8);
    expect(overshoot.cornerRadius, 0);

    expect(
      PageDeckMotion.clampedDragOffset(
        rawDx: -10,
        direction: 1,
        viewportWidth: 400,
      ),
      0,
    );
    expect(
      PageDeckMotion.clampedDragOffset(
        rawDx: 999,
        direction: 1,
        viewportWidth: 400,
      ),
      400,
    );
    expect(
      PageDeckMotion.clampedDragOffset(
        rawDx: -999,
        direction: -1,
        viewportWidth: 400,
      ),
      -400,
    );
    expect(
      PageDeckMotion.clampedDragOffset(
        rawDx: 20,
        direction: -1,
        viewportWidth: 400,
      ),
      0,
    );
  });

  test('父页：被盖住 0.94 / 下移 / 18% scrim / 视差，揭示回前景并轻微错峰', () {
    final covered = PageDeckMotion.parentFrame(
      progress: 0,
      direction: 1,
      viewport: viewport,
    );
    expect(covered.scale, closeTo(0.94, 1e-9));
    expect(covered.scrimOpacity, closeTo(0.18, 1e-9));
    expect(covered.offsetY, PageDeckGeometry.parentShiftY);
    expect(covered.offsetX, -400 * PageDeckGeometry.parentParallaxFraction);

    // 顶页已抬离一点但尚未超过错峰延迟：父页仍保持后退态。
    final early = PageDeckMotion.parentFrame(
      progress: PageDeckGeometry.parentRevealDelay * 0.5,
      direction: 1,
      viewport: viewport,
    );
    expect(early.scale, closeTo(0.94, 1e-9));
    expect(early.scrimOpacity, closeTo(0.18, 1e-9));

    final mid = PageDeckMotion.parentFrame(
      progress: 0.5,
      direction: 1,
      viewport: viewport,
    );
    expect(mid.scale, greaterThan(0.94));
    expect(mid.scale, lessThan(1));
    expect(mid.scrimOpacity, lessThan(0.18));
    expect(mid.scrimOpacity, greaterThan(0));
    expect(mid.offsetY, lessThan(PageDeckGeometry.parentShiftY));
    expect(mid.offsetX, greaterThan(covered.offsetX));

    final revealed = PageDeckMotion.parentFrame(
      progress: 1,
      direction: 1,
      viewport: viewport,
    );
    expect(revealed.scale, 1);
    expect(revealed.scrimOpacity, 0);
    expect(revealed.offsetY, 0);
    expect(revealed.offsetX, 0);

    // 取消过冲负进度不得把父页推到超过 0.94 的后退态。
    final overshoot = PageDeckMotion.parentFrame(
      progress: -0.05,
      direction: 1,
      viewport: viewport,
    );
    expect(overshoot.scale, closeTo(0.94, 1e-9));
    expect(overshoot.scrimOpacity, closeTo(0.18, 1e-9));
  });

  test('程序化进度：推入 / 返回共用纵深模型且方向随 RTL 镜像', () {
    expect(
      PageDeckMotion.programmaticProgress(
        animationValue: 1,
        status: AnimationStatus.completed,
      ),
      0,
    );
    expect(
      PageDeckMotion.programmaticProgress(
        animationValue: 0,
        status: AnimationStatus.dismissed,
      ),
      1,
    );
    final pushMid = PageDeckMotion.programmaticProgress(
      animationValue: 0.5,
      status: AnimationStatus.forward,
    );
    final popMid = PageDeckMotion.programmaticProgress(
      animationValue: 0.5,
      status: AnimationStatus.reverse,
    );
    expect(pushMid, inExclusiveRange(0, 1));
    expect(popMid, inExclusiveRange(0, 1));
    expect(
      PageDeckMotion.programmaticProgress(
        animationValue: 0.2,
        status: AnimationStatus.forward,
      ),
      greaterThan(
        PageDeckMotion.programmaticProgress(
          animationValue: 0.8,
          status: AnimationStatus.forward,
        ),
      ),
      reason: '推入时离场进度随动画值下降，最终落到 0',
    );
    expect(
      PageDeckMotion.programmaticProgress(
        animationValue: 0.2,
        status: AnimationStatus.reverse,
      ),
      greaterThan(
        PageDeckMotion.programmaticProgress(
          animationValue: 0.8,
          status: AnimationStatus.reverse,
        ),
      ),
      reason: '返回随动画值减小单调走向离场（1）',
    );
    expect(PageDeckMotion.directionOf(TextDirection.ltr), 1);
    expect(PageDeckMotion.directionOf(TextDirection.rtl), -1);
  });
}

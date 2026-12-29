# ADR-0049：采用 Android 16 / Material 3 官方预测返回与 FadeForwards 程序化过渡

- 状态：视觉与运动配方已由 ADR-0050（酷安式横滑预测返回）取代（2026-12-29）；
  共享会话 / 归属仲裁 / 弹层语义 / 守卫继续有效
- 相关：ADR-0047、ADR-0048、ADR-0050、`lib/theme/page_deck_motion.dart`、`lib/theme/page_deck_session.dart`、
  `lib/theme/page_deck_transition.dart`、`lib/theme/page_deck_route_transition.dart`、
  `lib/theme/app_theme.dart`、`lib/widgets/modal_page_navigator.dart`、
  `docs/architecture.md`、`docs/pitfalls.md`、`test/theme/page_deck_motion_cases.dart`、
  `test/theme/predictive_back_cases.dart`、`test/theme/page_deck_visual_cases.dart`、
  `test/modal_page_navigator_cases.dart`、`test/widgets/sheet_back_test.dart`、
  `test/architecture/sheet_back_guard_cases.dart`

## 背景

ADR-0048 落地了 Page Deck 的共享手势会话、按 Navigator 归属、提交连续性与弹层
语义，但视觉配方是自定义的 0.88 / 0.94 / 18% 纵深参数与自研程序化曲线。用户
确认改用业界成熟的 **Android 16 / Material 3 官方预测返回规格**：预测返回跟手
采用 Shared Element Transition 的 Motion specs，程序化 push / pop 采用官方
`FadeForwardsPageTransitionsBuilder`。本次只重做视觉与运动配方，保留 ADR-0048
已经验证的提交连续性会话、弹层归属、减弱动效、架构守卫与像素级回归思路。

官方参考：
[Predictive back design](https://developer.android.com/design/ui/mobile/guides/patterns/predictive-back)
（Shared element transition / Motion specs / Commit to action）与 Flutter
`PredictiveBackPageTransitionsBuilder` 的 `_PredictiveBackSharedElementPageTransition`、
`FadeForwardsPageTransitionsBuilder`。

## 决策

### 1. 预测返回跟手按 Android 16 Shared Element 官方规格

- 纯模型集中在 `lib/theme/page_deck_motion.dart`（不依赖 BuildContext）：
  - 顶页不再做 1:1 手指水平位移，完全由系统 `progress` 驱动：
    `scale = lerp(1.0, 0.90, progress)`；
    `xShift = direction * max(0, width / 20 - 8)`（8dp 屏边距；方向按实际
    `swipeEdge` / 离场边缘镜像）；
    `yShift` 有 `touchOffset` 时取 `startTouch.dy → currentTouch.dy`，按
    `Curves.easeOut` 映射到 `max(0, height / 20 - 8)` 并 clamp，无偏移为 0。
  - 圆角：根栈优先 `MediaQuery.displayCornerRadiiOf(context)`；不可用时按进度
    映射 0 → 32dp（`M3EShapes.extraLargeIncreased` / `M3EShapes` 形状口径）。
    弹层内子页不套完整设备大圆角，沿用 `PageDeckGeometry.modal` 的
    `M3EShapes.large` 上限（随进度映射，提交时随 bounce 回 0）。
  - 顶页跟手保持不透明，随抬离加轻量主题投影：`colorScheme.shadow` +
    `withValues(alpha:)`，最大 alpha 0.16、blur 16 / offsetY 4，随进度淡入；
    不使用 raw color，不整页模糊或快照。
  - 父页后退态 scale 0.95 → 1.0，约 5% 主题 scrim（`colorScheme.scrim`）随
    progress 淡出到 0；无 18% 重压暗、无 10dp 下移、无 4% 视差、无错峰延迟。
- 减弱动效：`reduceMotionOf` 取消位移 / 缩放 / 圆角 / 投影 / 淡入淡出预演与
  落定，推入直达、返回 / 提交直接隐藏顶页露出前景父页。

### 2. 提交 / 取消与 FadeForwards 程序化过渡

- 程序化 push / pop（按钮返回 / 系统返回非预测手势）改用官方
  `FadeForwardsPageTransitionsBuilder`：`transitionDuration` 与
  `reverseTransitionDuration` 均为 450ms
  （`FadeForwardsPageTransitionsBuilder.kTransitionMilliseconds`）；根栈使用
  builder 默认底色，弹层内层传入弹层 / 宽屏卡片表面色避免闪默认
  `ColorScheme.surface`。不再自定义程序化纵深曲线。
- 预测返回由共享 `PageDeckSession`（`SnapshotSource` 快照 + `SnapshotSignal`）
  同帧驱动顶页与父页；预测期间用 `ProxyAnimation` 把 FadeForwards 的输入冻结
  在稳态（顶页 animation 冻结在 completed，直接父页的 secondary 冻结在
  dismissed），避免官方程序化过渡与官方预测视觉叠加；取消完成 / 提交路由销毁
  后无缝交还 FadeForwards 稳态。Material→Material 由 `buildTransitions` 的
  真实 `secondaryAnimation` 驱动，混合路由栈通过 `delegatedTransition` 包官方
  `FadeForwardsPageTransitionsBuilder.delegatedTransition`，不丢父页动画、不双重
  变换。
- 提交落定对齐 Flutter `_PredictiveBackSharedElementPageTransition`：持续约
  400ms（路由总时长 450ms，最终帧保持到路由移除），曲线
  `Curves.easeInOutCubicEmphasized`；从松手状态连续运动：x 到离开方向
  `screenHeight * 0.1`、yShift 回 0、scale 回 1.0、opacity 1 → 0 淡出；设备
  圆角路径保持常量，回退 / 弹层圆角随 bounce 回 0；父页同步到 scale 1 / 全亮。
  提交首帧不读会跳回 1 的 `route.animation`，保持连续性。
- 取消用平台感弹簧 `M3EMotion.expressiveSpatialDefault` 从松手状态回弹 progress
  0 / yShift 0 / scale 1 / 父页 0.95，保留 motor 速度交接，允许轻微过冲但不夸张；
  等弹簧落定且框架动画回到 completed 才交还会话。

### 3. 弹层作用域、渲染不变量与守卫

- 保留 `ModalNavigatorBackCoordinator` 的 `beginPredictiveBack` /
  `endPredictiveBack`（微任务重置）语义与首屏归 M3E 弹层宿主收缩、子页只退内层
  页面的归属闸门；`ModalNavigatorBackCoordinator` 仍实现共享 `PageDeckBackGate`。
- 保留弹层内层作用域裁剪与承载表面兜底：`ModalPageNavigatorShell` 外层
  `ClipRect` + `ColoredBox` 只铺一次承载表面色，每条路由过渡包装透明；父页
  scrim 在父页 `Transform.scale` 同一可视层内；顶页外层用不绘制像素的
  `Listener(HitTestBehavior.opaque)` 命中遮挡，防止转换 / 预览期间下层接收点击，
  同时不影响顶页自身内容命中。delegated 路径复用同一父页与命中层。
- 架构守卫 `test/architecture/sheet_back_guard_cases.dart` 允许共享过渡实现
  （`lib/theme/page_deck_transition.dart`、`lib/theme/page_deck_route_transition.dart`）
  使用官方 `FadeForwardsPageTransitionsBuilder`；继续禁止旧
  `ModalPageNavigatorTransitionsBuilder` / detector、框架
  `PredictiveBackPageTransitionsBuilder` 与其他文件自定义 `PageTransitionsBuilder`。
- 测试覆盖纯运动模型（官方参数、提交曲线、父页 0.95 / 5%）、widget 跟手 / 取消 /
  提交连续性 / 只退一级 / 按钮事件 / RTL / 设备圆角 / 减弱动效 / Hero+SnackBar、
  程序化 FadeForwards 450ms、弹层移动 / 宽屏路径与底色、像素级遮挡 / scrim 几何 /
  命中穿透回归。

## 后果

- 页面导航预测返回视觉与 Android 16 / Material 3 官方规格一致，程序化 push /
  pop 使用成熟的 FadeForwards 过渡；提交连续性、归属仲裁、弹层语义、减弱动效与
  命中保护保持 ADR-0048 已验证的不变量。
- 代价：提交阶段需要整页 opacity 淡出（官方规格，单页一层，非整页模糊）与轻量
  `BoxShadow`；程序化 FadeForwards 默认启用官方 snapshotting。
- 旧 ADR-0048 的自定义 0.88 / 0.94 / 18% 参数、1:1 手指水平位移与自研程序化
  曲线不再使用，其共享会话 / 归属 / 弹层 / 守卫决策继续有效。

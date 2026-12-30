# ADR-0050：酷安式横滑预测返回（1:1 顶页 + 0.25W 父页视差 / 0.5 scrim）

- 状态：已采纳（2026-12-29）
- 相关：ADR-0047、ADR-0048、ADR-0049（视觉与运动配方被本文替代）、
  `lib/theme/page_deck_motion.dart`、`lib/theme/page_deck_session.dart`、
  `lib/theme/page_deck_transition.dart`、`lib/theme/page_deck_route_transition.dart`、
  `lib/theme/app_theme.dart`、`lib/widgets/modal_page_navigator.dart`、
  `docs/architecture.md`、`docs/pitfalls.md`、`docs/lyrics_display.md`、
  `test/theme/page_deck_motion_cases.dart`、`test/theme/predictive_back_cases.dart`、
  `test/theme/page_deck_visual_cases.dart`、`test/modal_page_navigator_cases.dart`、
  `test/widgets/sheet_back_test.dart`、`test/architecture/sheet_back_guard_cases.dart`

## 背景

用户提供了 Coolapk 预测返回截屏并要求参考其预测性滑动动画，并在 PLQ110
（1272×2800，density 560，设备圆角 135px）上用 adb 实测了半程手势与正常 push：

- 顶页左边界在手指位移 300 / 600 / 900px 时分别位于 300 / 600 / 900px：严格
  1:1 整屏横滑，无缩放、无纵向位移、无整页淡出、无投影；底部圆角约 135px，
  与设备显示圆角一致。
- 父页静态底图视差：p≈0.47 时黄色图标左移 168px、p≈0.707 时左移 93px，反推
  最大位移 317px ≈ 0.25×1272；主题遮罩实测亮黄 255→188（p≈0.47）与 255→218
  （p≈0.707），严格符合 `0.5×(1−p)` 压暗；无缩放 / 下移 / 错峰。
- 正常 push 同样为新页从右侧整屏滑入、父页同步左移视差并压暗。

ADR-0048 已验证的共享会话提交连续性、归属仲裁、弹层语义、减弱动效、透明包装、
父页遮罩跟随可视层与命中遮挡继续保留；本次只替换视觉与程序化过渡配方。

## 决策

### 1. 顶页 / 父页横滑公式（p = 顶页离场进度 0→1）

- 预测手势中 `p` 按 **Android 传入的物理像素绝对触摸位置** 与物理区域归一化：
  FLUTTER Android 预测返回 `touchOffset` 是物理像素坐标（PLQ110 实测物理
  1272×2800、dpr 3.5、逻辑宽 363.4286；物理 x=300 对应逻辑 85.714），不是逻辑
  像素，也不是相对起点的 delta。左边缘（`SwipeEdge.left`）：
  `p = clamp((touchPhysicalX - physicalLeft) / physicalWidth, 0, 1)`；右边缘
  （`SwipeEdge.right`）：
  `p = clamp((physicalLeft + physicalWidth - touchPhysicalX) / physicalWidth, 0, 1)`
  （从右缘往左滑 p 增大）；其中
  `physicalWidth = viewportLogicalWidth * dpr`，`physicalLeft = 路由区域逻辑全局
  left * dpr`（根栈 left=0，宽屏弹层 / 卡片内层由布局后的 RenderBox
  `localToGlobal` 取得，不能假设 left=0）。无 `touchOffset` 时才退回系统
  `progress`；不得用系统 `progress` 驱动位置（真机手指停住时它仍会缓慢增长），
  也不得用 `touch - startTouch`（会丢 start 非零段并被 dpr 放大）。
- **退场视觉方向只由布局方向决定**：LTR 恒 `+1`（顶页向右滑出、父页向左视差
  −0.25W、父页从左侧露出），RTL 恒 `-1`；无论左边缘还是右边缘触发预测返回、
  无论程序化 push / pop 都一致。`swipeEdge` 只决定手势进度 p 从哪一侧归一化，
  不决定视觉退场方向；`PageDeckSession.direction` 使用布局方向。
  `p` 在模型内 clamp 0..1，取消弹簧不会把顶页/父页带过静止或完全离场端点。
- 顶页：`offsetX = direction * width * p`，严格 1:1 整屏横滑；无缩放、无纵向
  位移、无整页透明度淡出、无投影（模型只产出 offsetX 与恒定圆角）。
- 圆角：过渡期间恒定裁剪，根栈优先 `MediaQuery.maybeDisplayCornerRadiiOf(context)`
  （真机 135px），不可用时回退 `M3EShapes.extraLargeIncreased`（32dp）并统一用
  `ClipRRect` 全部角；弹层 / 宽屏卡片内子页继续使用
  `PageDeckGeometry.modal` 的较小 `M3EShapes.large`（16dp）上限恒定裁剪，不套设备
  大圆角，不超出弹层表面。静止态不裁剪、不位移。
- 父页：
  `offsetX = -direction * width * 0.25 * (1 - p)`（25% 屏宽视差，1272 屏 318px），
  主题 `colorScheme.scrim` 叠在父页位移后的同一可视层内
  `alpha = 0.5 * (1 - p)`（p=0 被完全盖住 50% 压暗，p=1 全亮）；无缩放、无纵向
  位移、无错峰延迟。

### 2. 提交 / 取消与程序化 push / pop

- 提交：顶页从松手位置继续滑到 `direction * width`（满宽离场），父页视差回到 0、
  遮罩淡到 0，无淡出；时长约 300ms（`M3EMotion.emphasizedDecelerate`），路由
  总时长 320ms 保留最终帧直到销毁。由现有 `PageDeckSession` 自驱落定，不受框架
  提交时 `route.animation` 重置到 1 的影响；首帧从当前 p 连续运动。
- 取消：用 `M3EMotion.expressiveSpatialDefault` 弹簧从松手 p 带速度弹回 0，
  父页同步回到 `-0.25W` 与 50% 压暗；无缩放 / 淡出回跳。
- 程序化 push / pop（按钮返回、系统返回、页面打开）不再使用
  `FadeForwardsPageTransitionsBuilder`，统一使用同一套横滑模型：
  `p = 1 - M3EMotion.emphasizedDecelerate(animationValue)`（push 动画 0→1 时
  p 1→0，pop 反向 p 0→1），`transitionDuration = reverseTransitionDuration =
  320ms`，顶页满宽横滑、父页 0→−0.25W / 遮罩 0→0.5（push）反向（pop）。
  Material→Material 父页由 `buildTransitions` 的真实 `secondaryAnimation` 驱动；
  混合路由栈 `delegatedTransition` 用同一父页层接收真实 `secondaryAnimation`，
  内层代回的被代理 secondary 保持中性，避免丢动画或双重变换。
- 减弱动效：取消所有滑移 / 视差 / 遮罩 / 圆角预演与落定，推入直达、返回 / 提交
  直接隐藏顶页露出前景父页。

### 3. 保留不变量与守卫

- `PageDeckRouteTransition` 仍是唯一手势钩子实现；`ModalNavigatorBackCoordinator`
  的 `beginPredictiveBack` / `endPredictiveBack` 语义（经 `BackOwnership` 手势
  观测通知在提交 / 取消后微任务收尾）、首屏归 M3E 弹层宿主、子页只退内层、
  上层表面让位全部保留。
- 路由过渡包装保持透明；`ModalPageNavigatorShell` 外层 `ColoredBox` 只铺一次
  承载表面兜底；父页 scrim 放在父页 `Transform.translate` 同一可视层内；顶页外层
  用不绘制像素的 `Listener(HitTestBehavior.opaque)` 命中遮挡，未覆盖边角不漏点击
  且顶页自身内容可点。
- `test/architecture/sheet_back_guard_cases.dart` 重新禁止
  `FadeForwardsPageTransitionsBuilder`（共享实现也不再使用），继续禁止旧
  `ModalPageNavigatorTransitionsBuilder` / detector、框架
  `PredictiveBackPageTransitionsBuilder` 与其他文件自定义 `PageTransitionsBuilder`。
- 测试覆盖纯模型（1:1 位移、设备 / 32dp / 弹层恒定圆角、父页 0.25W 与
  0.5×(1−p)、提交目标与曲线时长）、widget（实测 300/600/900 跟手、父页联动、
  提交连续性、取消回弹、只退一级、按钮事件、RTL / 右边缘、设备圆角、程序化
  320ms、混合路由栈、减弱动效、Hero+SnackBar）、像素级（父页真实可见且按公式
  压暗、视差标记位移、push/pop 不穿透点击、弹层内子页）与弹层时长 / 圆角 /
  底色回归。

## 后果

- 页面导航预测返回与 Coolapk 实测观感一致：顶页 1:1 横滑、父页 0.25W 视差与
  50%→0 遮罩、设备圆角恒定；程序化 push / pop 也使用同一横滑模型。
- ADR-0049 的 Android 16 官方 shared element 参数（0.90 缩放、W/20-8、Y shift、
  400ms 提交、FadeForwards 450ms）不再使用；ADR-0048 的共享会话 / 提交连续性 /
  归属 / 弹层 / 守卫决策继续有效。
- 代价：程序化过渡需按 `Directionality` 镜像方向，且父页在 covered 状态会保持
  `-0.25W` 视差与 50% scrim，静止时由不透明顶页完全盖住。

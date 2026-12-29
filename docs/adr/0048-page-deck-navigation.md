# ADR-0048：Page Deck 纵深页面导航与预测返回提交连续性

- 状态：视觉与运动配方依次由 ADR-0049 / ADR-0050 取代（2026-12-29）；共享手势
  会话 / 归属仲裁 / 弹层语义 / 减弱动效 / 守卫决策继续有效
- 日期：2026-12-29
- 相关：ADR-0039、ADR-0046、ADR-0047、ADR-0049、ADR-0050、
  `lib/theme/page_deck_motion.dart`、
  `lib/theme/page_deck_session.dart`、`lib/theme/page_deck_transition.dart`、
  `lib/theme/page_deck_route_transition.dart`、`lib/theme/app_theme.dart`、
  `lib/widgets/modal_page_navigator.dart`、`lib/widgets/m3e_page_route.dart`、
  `lib/widgets/predictive_back.dart`、`docs/architecture.md`、`docs/pitfalls.md`、
  `test/theme/page_deck_motion_cases.dart`、`test/theme/predictive_back_cases.dart`、
  `test/modal_page_navigator_cases.dart`、`test/widgets/sheet_back_test.dart`、
  `test/architecture/sheet_back_guard_cases.dart`

## 背景

Android 页面过渡此前沿用依赖包默认的 `PredictiveBackPageTransitionsBuilder`
（FadeForwards 风格），弹层内子页再挂一套 FadeForwards + 自有 detector。两套实现
在视觉上只是淡入平移，没有「页面叠在父页上」的纵深层级；更关键的是框架在预测
返回提交时会把路由动画控制器从 `upperBound` 重新 reverse，直接读
`route.animation` / `secondaryAnimation` 的过渡会在松手瞬间跳回起点，父页也会
跟着闪一下。另需覆盖弹层内层 Navigator 子页（设置 / AI 推歌等）且不改底部
弹层 / 侧边弹层 / 对话框自身的 M3E 开合动画与页面内状态预测返回。

## 决策

### 1. 空间模型：X 轴同级切换，Z 轴页面压栈

- 静止页面仍全屏满幅；页面压栈表现为新页浮在父页上，父页后退；返回揭走最上层，
  父页回到前景。覆盖根栈页面与弹层 / 宽屏卡片内子页，不改 iOS Cupertino、桌面
  默认过渡与页内状态预测返回（`PredictiveBackArbiter` / `PredictiveBackRegion`）。
- 纯运动模型集中在 `lib/theme/page_deck_motion.dart`（无 BuildContext 依赖）：
  - `progress` 0 = 顶页静止满幅、父页被盖住；1 = 顶页送出屏外、父页回到前景。
  - 顶页缩放 1 → 0.88、圆角 0 → `M3EShapes.extraLarge`（根栈）/ `M3EShapes.large`
    （弹层内子页），边缘用主题 `outlineVariant` 画轻量 outline 高光（不铺模糊阴影、
    不做整页透明度淡出或快照）。
  - 父页被盖住时 scale 0.94、下移 10dp、主题 `scrim` 压暗 18%，揭示时回到
    scale 1 / 0 / 0，并沿顶页离场方向带 4% 视口宽度的轻微视差；父页展开比顶页
    抬离延迟 8% 进度（轻微错峰）。
  - 跟手水平位移有 `touchOffset` 时严格 1:1（按实际 swipeEdge / 触摸方向，约束在
    视口内），无偏移回退为进度 × 视口宽度；取消回弹允许轻微负进度过冲（缩放略
    大于 1），圆角 / 遮罩仍截断。
  - 每条路由的过渡包装保持**透明**，不铺全屏不透明底色（否则会盖住 Navigator
    下层父页）；父页 scrim 放进父页位移 / 缩放同一可视层内，只覆盖父页实际
    可视范围，不压到父页之外的其他层。
- 程序化 push / pop 使用同一模型：显式方向按 `Directionality` 镜像（LTR 从右侧
  入场，RTL 从左侧），推入 `M3EMotion.emphasizedDecelerate` + `medium3`（350ms），
  返回 `emphasizedAccelerate` + `medium2`（300ms），按钮返回、系统返回与预测提交
  视觉一致。
- 弹层内子页沿用同一模型但作用域裁在弹层 / 宽屏卡片内（`ModalPageNavigatorShell`
  的 `ClipRect`，承载表面色只在 Navigator 外层 `ColoredBox` 兜底一次，不按路由
  重复铺），最大圆角收小一档；首屏手势仍由 M3E 弹层宿主收缩，子页手势期间
  `ModalNavigatorBackCoordinator` 将动态主题的 `predictiveBackShrinkX/Y` 置 0，
  提交只退子页、弹层保留。

### 2. 共享手势会话与提交连续性

- `lib/theme/page_deck_session.dart` 按 `NavigatorState` 用 Expando 持有
  `PageDeckSession`（`SnapshotSource<PageDeckSnapshot>` + `SnapshotSignal`，
  避免新增 `ChangeNotifier` 状态类）；顶页与父页同帧读同一份不可变快照。
- `lib/theme/page_deck_route_transition.dart` 的 detector 是唯一手势钩子所在：
  闸门保持 `!backEvent.isButtonEvent && route.isCurrent && route.popGestureEnabled`；
  弹层内层还要求内层 Navigator 能 pop 且承载弹层路由仍 `isCurrent`。仍调用
  `route.handleStartBackGesture / handleUpdateBackGestureProgress /
  handleCommitBackGesture / handleCancelBackGesture`，并保留
  `ModalNavigatorBackCoordinator.beginPredictiveBack / endPredictiveBack`
  （微任务重置）语义。拖动期间传给 route 的动画进度下界为 0.0001，避免
  `secondaryAnimation` 在跟手到 1 时进入 `isDismissed` 被框架摘掉父页包装。
- 提交 / 取消的落定由路由自己的两个 motor `SingleMotionController` 弹簧驱动
  （进度与位移独立域，保留拖动速度）：提交用 `M3EMotion.spatialFast` 带正向速度
  送出屏外，父页同会话同步展开；取消用 `M3EMotion.expressiveSpatialDefault`
  带轻微过冲回原位，父页回到后退态。会话在提交后保持顶页在屏外、父页在前景直到
  路由 reverse 结束销毁；取消要等弹簧落定且框架动画回到 completed 才交还，避免
  松手瞬间 `route.animation` 跳变造成视觉跳帧。会话在路由 dispose 时清 owner。
- 父页普通 push / pop 由路由 `buildTransitions` 的真实 `secondaryAnimation`
  驱动（Material→Material 压栈时框架不会走 route 级 delegatedTransition），同时
  builder 仍提供 `delegatedTransition` 覆盖混合路由栈（该路径同样不铺全屏
  不透明底色）；父页层用动画根身份判断当前会话是否属于正上方路由，祖父页不跟着
  动。按动画帧只推动 Transform / ClipRRect / DecoratedBox，不重建页面内容、不触发
  布局。顶页变换外层包一层不绘制像素的 `Listener(HitTestBehavior.opaque)` 命中
  遮挡：先命中顶页自身内容，只兜住顶页移开露出的区域，避免程序化转换（尤其
  reverse 时 framework barrier 被忽略）把点击漏给下层路由。
- 减弱动效（`reduceMotionOf`）取消所有位移 / 缩放 / 圆角 / 遮罩预演与落定：
  跟手期间保持静止，推入直达、返回 / 提交直接隐藏顶页露出前景父页，不显示半套
  动画。

### 3. 主题注册、命名与守卫

- `buildAppThemeData` 在 `const PageTransitionsTheme().builders` 基础上只覆盖
  `TargetPlatform.android` 为 `PageDeckTransitionsBuilder`；其他平台保留默认
  map。共享过渡实现放在 `lib/theme/`（`page_deck_transition.dart` 等）而不是
  `lib/widgets/`：`buildAppThemeData` 必须直接挂载 builder，放进 widgets 会让
  theme 层反向依赖 widgets 层；由 `layering_test.dart` 守卫。
- 旧 `ModalPageNavigatorTransitionsBuilder` / detector / FadeForwards 过渡已全部
  移除；`modal_page_navigator.dart` 内层主题复用共享 builder 并传弹层作用域参数。
- 架构守卫：`sheet_back_guard_cases.dart` 把手势钩子白名单收敛到共享实现，
  禁止新的 `PageTransitionsBuilder` 子类与旧弹层过渡复活；回归测试见
  `test/theme/page_deck_motion_cases.dart`、`test/theme/page_deck_visual_cases.dart`、
  `test/theme/predictive_back_cases.dart`、`test/modal_page_navigator_cases.dart`、
  `test/widgets/sheet_back_test.dart`。

## 后果

- 根栈二级页与弹层内子页的推入、返回、预测跟手共用同一套纵深视觉与提交连续性；
  提交不再出现顶页回跳 / 父页闪现，取消通过物理弹簧回弹。
- 弹层 / 对话框自身开合动效、页面内状态预测返回、iOS / 桌面过渡与既有 Hero /
  SnackBar 回归保持不变；弹层子页手势不会连带关闭弹层。
- 代价是每个路由过渡状态持有一个轻量弹簧控制器与会话监听；会话按 Navigator
  复用、随路由 dispose 清理。减弱动效下程序化路由仍由框架保留过渡时长，但视觉
  直接落位。

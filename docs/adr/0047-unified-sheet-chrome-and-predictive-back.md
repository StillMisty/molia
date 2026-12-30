# ADR-0047：统一弹层顶栏与全应用预测返回归属

状态：已采纳（2026-12-28）。相关：ADR-0002（AI 子页导航与关闭按钮）、
ADR-0039（一级页返回层级）、ADR-0046（底栏横滑切页）、
ADR-0048（Page Deck 页面过渡与预测返回提交连续性）、
ADR-0049（Android 16 官方预测返回规格）、
ADR-0050（酷安式横滑预测返回，替代本文中弹层内 FadeForwards / 框架预测
builder 的过渡实现描述）、
`lib/widgets/app_sheet.dart`、`lib/widgets/predictive_back.dart`、
`lib/services/back_ownership.dart`、`lib/services/predictive_back_claim.dart`、
`lib/widgets/modal_page_navigator.dart`、
`lib/pages/settings_page.dart`、`lib/pages/ai_dj_page.dart`、
`lib/pages/favorites/favorites_page.dart`、`lib/pages/library.dart`、
`lib/pages/nowplaying.dart`、`lib/pages/onboarding_flow.dart`、
`lib/widgets/global_search_overlay.dart`、`docs/architecture.md`。

## 背景

弹层视觉和返回行为此前各自实现：

- 设置首屏把标题放在滚动正文里，没有固定顶栏；统计日明细弹层没有标题栏；
  AI 推歌把整页 `Scaffold + M3EAppBar` 塞进弹层，出现顶部空白、行尾按钮被裁切、
  滚动时标题像浮在正文上；
- 直接 `showAppSheet` 的弹层默认没有左侧按钮；从弹层内再打开弹层时没有返回按钮；
- 页面、弹层、侧边页、页内状态各自处理返回。路由和部分弹层已有 Android 预测返回，
  但资料库搜索、收藏多选 / 搜索 / 排序、播放页歌词整页、引导步骤等自定义状态只用
  `PopScope` 在松手后拦截，不能跟手预览；多层同时存在时没有统一的「本次手势归谁」
  裁决。

## 决策

### 1. 所有共享弹层共用一套固定顶栏

- `lib/widgets/app_sheet.dart` 的 `AppSheetHeader` 是唯一弹层顶栏：高度沿用
  `fullScreenHeaderHeight`（64dp）、`titleLarge`、单行省略、底部 `M3EDivider`、
  不透明表面；左右安全边距由弹层宿主处理，顶栏内不再叠加页面级状态栏 inset。
- 顶栏固定在滚动区域之外（顶栏 + `Expanded` 正文），正文从分隔线下方开始；
  拖拽把手后紧接顶栏，不出现额外空白带。
- 左侧按钮按当前层自动解析：弹层首屏关闭（语义 `close`），弹层内 push 子页与从已有
  弹层再打开的弹层返回（语义返回）。点击只退当前层；按钮与系统返回、预测返回提交
  共用 `ModalChromeScope.popCurrentLayer` 解析的同一动作，不硬编码
  `rootNavigator.pop()`。
- 行尾动作沿用同一个右侧槽位；窄宽 + 放大字体下标题省略，行尾动作保持完整可见可点。
- 页面型弹层（设置、AI 推歌及其子页）使用共享的「固定顶栏 + 正文」页面骨架
  `AppSheetPage` / `SettingsSubPage`，弹层内页面不得再用整页 `Scaffold + M3EAppBar.top`；
  宽屏对话框分支使用同一顶栏，不按平台分别决定是否显示关闭。
- 顶栏随各自路由页面渲染：内层子页预测返回时上一页标题和行尾动作随页面一起露出；
  首屏弹层预测返回时整张弹层（含顶栏）一起收缩。
- 共享入口任何弹层都不得缺少顶栏：简单弹层（含定时关闭）首屏补关闭；统计日明细以
  日期作顶栏标题；直接 `showAppSheet` 与嵌套打开统一按层级解析左侧按钮。

### 2. 全应用预测返回由统一裁决器归属

- `lib/services/back_ownership.dart::BackOwnership` 是全应用唯一的
  页面内状态预测返回观察者（应用根经 `BackOwnershipHost` 注入；2026-12-30 合并
  原 `PredictiveBackArbiter` 与 `BackClaims`）。业务页面通过
  `lib/widgets/predictive_back.dart` 的 `PredictiveBackRegion` 登记可接管条件、
  提交 / 取消动作；一次手势开始时按「当前能否接管」+ 优先级 + 登记顺序固定
  唯一拥有者，只有它接收 update 并执行 commit / cancel。
- 上层表面盖住时下层必须让位：页面内状态（资料库搜索、收藏多选 / 搜索 / 排序、
  播放页歌词整页、引导步骤）只在所属页面可见、所属路由仍是当前顶层时接管；弹层 /
  对话框 / 压栈页面在顶层时由对应宿主处理，下层不响应、不播放第二个退场动画。
- 提交只执行当前层动作一次；取消把预览进度归零并完全恢复；提交前不产生数据副作用
  （不清空搜索、不退出多选、不切换步骤、不写设置）。页面顶栏按钮、系统返回键、
  预测返回提交调用同一个动作方法。
- 既有 M3E 底部弹层 / 侧边弹层 / 根路由 predictor 与
  `ModalNavigatorBackCoordinator` 继续负责弹层与压栈页面的原生预览；页面内状态与
  自建路由预览（对话框、全局搜索遮罩、宽屏页面弹窗）接入共享裁决器与
  `PredictiveBackRoutePreview`。带确认或未保存拦截的路由不启用提前退场预览，
  提交后仍走原有确认流程。
- 覆盖的页面内状态：播放页歌词整页跟手恢复播放器；资料库搜索跟手露出浏览态；
  收藏多选 / 搜索 / 排序跟手退出对应模式；引导非首步跟手回上一步（首步不伪造页内
  预览）。正常播放页与一级根目的地返回仍退出应用，不新增返回栈。

### 3. 架构守卫与回归

- `test/architecture/sheet_back_guard_cases.dart` 守卫：弹层内页面不得使用整页
  AppBar / Scaffold；新增弹层 / 遮罩路由必须走共享入口；`showAppSheet` 调用必须带
  顶栏或显式 `showHeader: false`；预测返回手势钩子与 `PredictiveBackClaim` 只允许
  共享实现；`PopScope` 只保留已登记的返回兜底文件。
- 回归：`test/widgets/sheet_back_test.dart` 覆盖弹层顶栏 / 滚动固定 / 嵌套返回 /
  预测返回取消与提交、设置 / AI / 统计日明细与各页面内状态。

## 后果

- 弹层视觉与返回语义收敛到共享入口：设置、AI 推歌、统计日明细、定时关闭与
  嵌套弹层的顶栏一致；弹层内不再出现整页 AppBar 的第二套 chrome。
- 预测返回归属从「各层各自监听」变为单一共享裁决：不会一次手势退两级或两个动画
  同时运行；取消无副作用，提交只执行一次。
- 页面内状态的预览只驱动展示进度，不修改业务状态；需要确认的拦截仍保留原流程。
- ADR-0002 第 8 条关于 AI 页「首屏自带关闭、子页返回」的约定继续成立，但其关闭 /
  返回改由共享弹层顶栏统一提供；ADR-0039 的一级页平级与根返回退出语义不变。

# ADR-0046：移动底栏横滑切页、嵌套分页连续交接与底栏滚动隐藏

- 状态：已采纳
- 日期：2026-12-28
- 相关：ADR-0039、ADR-0043、ADR-0044、`lib/app/shell/shell_tab_transition.dart`、
  `lib/app/shell/shell_page_layer_presentation.dart`、
  `lib/app/shell/shell_bottom_bar_host.dart`、`lib/app/shell/shell_scroll_hide.dart`、
  `lib/app/shell/shell_bottom_bar.dart`、`lib/widgets/shell_swipe_handoff.dart`、
  `lib/widgets/shell_handoff_tabs_view.dart`、`lib/pages/library.dart`、
  `lib/pages/nowplaying.dart`、`lib/pages/bottom_nav_settings_page.dart`、
  `lib/providers/nav_provider.dart`、`docs/architecture.md` §6、
  `test/app/shell_swipe_cases.dart`、`test/app/shell_scroll_hide_cases.dart`

## 背景

移动 / 平板壳层三个一级页只能点底栏切换，横向滑动没有响应；嵌套在资料库子 tab
与播放页内容区的整页横向分页到边界后，手势会停在原地，外层底栏切页无法在同一次
手势里接续。底栏也始终常驻，长列表浏览时占用底部空间；若直接在
`Scaffold.bottomNavigationBar` 上做高度动画，正文会逐帧重排，影响阅读连贯与帧率。

## 决策

### 1. 底栏 tab 横滑：共享轴 X 交互式过渡

- **范围**：只在使用底栏的移动 / 平板骨架接入（桌面与导航轨不参与横滑）。按当前
  可见目的地顺序切换相邻项（`ShellPresentation.adjacentDestination`），跳过隐藏项，
  首尾不回绕；向左 / 向右与 RTL 方向镜像。
- **交互式控制器**：点击底栏 / 导航轨 / 快捷键与页身横滑共用 `_tabTransition` 与
  `_ShellTransition` 会话（`shell_tab_transition.dart`）。拖动时进度直接跟手
  （页宽映射 0..1）；松手按位移（35% 页宽）+ 速度（700px/s）决定确认 / 返回；
  松手后的弹簧动画可被再次触摸接管并反向，反向取消确认过的切换时回滚选中、底栏
  指示器与切页记录；动画中途点第三个目的地时保留当前过渡进度连续改道，不先跳到
  旧目标满进度（旧提交先回滚再提交新目标）。阈值与方向公式在
  `lib/utils/shell_swipe_model.dart`（纯函数）。
- **视觉**：Material shared axis X。`shellPageLayerPresentation` 只消费角色
  （current / outgoing / incoming）与进度：出发页沿运动方向移动 30dp 并先淡出，
  目标页从相反一侧同向轻移入场并随后淡入；只移动正文，顶栏与底栏固定；不叠加
  缩放、旋转或阴影（稳态缩放始终为 1，共享封面锚点不漂移）。减弱动效时不做位移，
  点击切换直达终态。
- **页面布局与可见性**：过渡中最多布局当前页与目标页。目标页在确认前保持
  `selected == false`：`ShellPageVisibility` 不订阅 provider，并套
  `IgnorePointer` / `ExcludeFocus` / `ExcludeSemantics` 退出交互、焦点与语义；取消
  后恢复隐藏并停止订阅。过渡只重建页面包装层，页面实例由壳层稳定持有。
- **副作用边界**：确认时更新选中（`M3ENavigationBar` 走标准指示器动画）、记录
  切页并执行进入播放页展开 / 歌词偏好，只执行一次；提交前通过
  `NowPlayingController.captureSnapshot` 拍下待处理请求、当前 tab 与页面内部
  展开态，取消（含确认后动画中反向）按快照同步回滚待处理的歌词 / 展开请求和
  页面实际状态，并恢复选中、切页记录与展开意图，不留下迟到的跳 tab / 展开；
  切页记录与回滚均经 `DeviceSettings` 同偏好文件串行写链，避免慢写竞态。
- **触感边界**：壳层轻震统一由 `_emitNavigationHaptic()`（`app_shell.dart`）发出，
  只属于被接受的用户意图入口与手势确认点：每次被接受的目的地激活（空闲点击、
  拖动 / 落定中回滚、改道、选 `active.to`、重选、有效可见快捷键）与横滑 /
  嵌套交接确认提交各一次；隐藏 / 越界 / 无动作 no-op、被拒绝的播放页展开、
  取消 / `forceCancel` 不震动。提交（`_commitTransition`）、落定
  （`_settleTransition`）、回滚（`_rollbackCommit`）与外部重建只做状态副作用，
  不触发触感，因此点击反馈不依赖过渡是否走到 commit 分支。
- **共享封面协调**：顶栏 ⇄ 播放页的共享封面飞行直接以 `_tabTransition` 为动画
  进度（`PlayerMorphFlight.animation`），拖动可控制副本进度、取消回退、确认自然
  接续；不再在页面滑动时另播一套独立弹簧。页内封面锚点取剥离页面层共享轴位移的
  稳态页坐标（`steadyAnchorRectOf`），飞行落点与落定帧真身一致；播放页收起态
  （歌词整页）离开时不触发飞行（可见封面已在顶栏播放条上）。播放页内部就地
  展开 / 收起仍使用 `_morphAnimation`（非页面过渡），两者不叠加。点击入口原语义
  保持。

### 2. 嵌套整页分页边界连续交接

- **接入面**：只有资料库的整页子 tab 分页（`ShellHandoffTabsView`，按当前实际
  可见子 tab 构造页数与首尾）与播放页内容区的整页横向 `PageView` 通过
  `ShellHandoffRegion` + `ShellHandoffScrollPhysics` 接入 `ShellSwipeHandoffScope`；
  普通轮播、横向卡片列表、滑块与播放器封面切歌手势不接入。
- **同一手势连续进度**：内层正常跟手滚动；到达可交接边界后，内层 clamping 物理
  不橡皮筋回弹，`ShellHandoffScrollPhysics` 在用户拖动偏移里先扣内层可滚动余量，
  把剩余位移直接映射为外层过渡进度，不等松手、不等内层停稳。外层接管后：
  同向位移继续推进外层、内层钉在边界；反向位移先只收回外层进度，内层仍钉在
  边界，只有外层完全收回后的剩余位移才交给内层滚动——内层一旦真正离开边界，
  外层接管就地取消（不产生确认副作用），松手不会仅凭向外速度误切外层；外层
  进度归零前反向再滑向边界则继续推进外层而不是倒退。长拖可从中间页经过末页
  继续确认外层；外层只按当前可见顺序取相邻一个目的地，不会一次跳两级；未过
  外层阈值时只切换内层。外层首尾无相邻可见目的地时不交接，内层保留平台自己的
  边界反馈。

### 3. 底栏滚动隐藏（可选设置）

- **设置**：`kShellHideBottomBarOnScroll`（默认关，`SyncCategory.settings`，经
  `NavProvider` 持久化并按导航偏好同一次同步 / 重载），入口在 设置 › 通用 ›
  底部导航。隐藏状态是临时 UI 状态，不落盘。
- **连续收起控制器**：`ShellBottomBarController` 维护隐藏像素 `[0, 底栏实测高度]`，
  滚动位移按像素 1:1 推进 / 回收（向下收起、向上回露），反向立即生效，不再有二值
  相位、24dp 防抖阈值或等待动画落定的反向延迟。控制器只通知底栏宿主，滚动期间
  不触发壳层 `setState`，底栏本体 widget 实例不随进度重建。
- **壳层底栏宿主**：`ShellBottomBarHost` 放在 Scaffold 的底栏槽，按隐藏像素同步
  收缩槽位并在槽内下移 / 裁剪底栏：正文随进度获得底栏释放的高度，安全区高度是
  槽位下限（最后一段只把底栏退出安全区，不再压缩正文）；完全隐藏只保留底部安全
  区并用 `LayoutSkippingOffstage` + `IgnorePointer` / `ExcludeFocus` /
  `ExcludeSemantics` 退出布局、点击、焦点与语义，半露态也不接受点击。大字号、紧凑
  底栏（`small`）和键盘 inset 由自然测量与安全区共同承担。
- **滚动过滤与收口**：只接受当前页主纵向滚动：非 `outOfRange`、跳过自身 Scrollable
  后无纵向 Scrollable 祖先（嵌套内层列表忽略；横向 PageView 不算）。用户拖动打开
  滚动会话后，同一会话内的惯性滚动继续推动收起；程序滚动、下拉刷新 / 边缘回弹、
  横向滚动忽略。滚动结束时若停在半露，按最后方向补完到收起 / 显示端点（短动画，
  可被下一次拖动打断）；减弱动效下收口与交互恢复直达端点，滚动本身仍跟手。切页
  确认、重复点击回顶、打开设置 / 搜索、播放页展开等交互恢复显示；设置关闭或切到
  导航轨 / 桌面骨架立即清理隐藏状态并恢复显示。

## 理由

- 点击与滑动共用同一控制器和页面呈现纯函数，才能保证交互式拖动、接管反向、
  共享封面进度与减小动效语义一致；分别实现两套过渡必然出现节奏与状态漂移。
- 目标页在确认前从 provider 订阅、焦点、语义与命中测试中退出，避免预览期副作用
  或把屏幕阅读器焦点带到未选中的页。
- 嵌套分页只在真实整页分页边界交接，避免横向卡片 / 轮播误触外层；用边界 overscroll
  而非松手后补触发，才能保持同手势连续跟手。
- 底栏随滚动连续收起比「过阈值整段动画」更跟手：槽位逐帧让出高度，正文始终不
  被底栏遮挡也不会在落定帧跳变；性能上把进度收敛在底栏宿主的轻量布局里，避免
  整壳重建与底栏本体重建，懒加载列表只重排可见 sliver。完全隐藏仍保留系统底部
  安全区，避免最后一行被手势条遮挡。

## 后果

- `ShellPresentation` 增加相邻可见目的地解析与选中回滚；`NowPlayingController`
  增加按下标恢复 tab 的请求；`NavProvider` 增加隐藏底栏设置与切页记录回滚方法。
- 资料库子 tab 视图从 `M3ETabsView` 换成壳层可交接的 `ShellHandoffTabsView`
  （正常切 tab 动画与可选范围语义保持）；其余页面仍可用 `M3ETabsView`。
- 新增测试聚合在 `shell_swipe_cases.dart` / `shell_scroll_hide_cases.dart`，覆盖
  连续收起的像素映射 / 反向 / 收口、交互取消 / 确认 / 接管回滚、共享封面进度、
  减弱动效、嵌套交接边界、滚动隐藏占位 / 安全区 / 设置关闭恢复与导航轨 / 桌面隔离；
  `shell_swipe_cases.dart` 同时捕获平台触感通道，覆盖空闲点击 / 重选 / 落定中
  回滚 / `active.to` / 第三目标改道、隐藏与越界 no-op、拒绝的展开、收藏长按与
  嵌套交接确认 / 取消的轻震次数。

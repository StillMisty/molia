# 歌词显示扩展规格（桌面歌词 / 通知栏·锁屏歌词 / 蓝牙歌词）

> 状态：**已实施（Android v1）**。实现映射见 §12，自动化覆盖见 §8；仍待人工验证的项
> 见 §7。桌面平台歌词输出只预留抽象，待 Flutter 官方多窗口 API 稳定后再接
> （见 FR-7 与 §9 风险 1）。关联 issue #1（spec：歌词显示扩展）。

## 1. 背景与目标

Molia 当前只有在播放页内渲染的滚动歌词。桌面悬浮歌词、通知栏/锁屏歌词、蓝牙（车载）
歌词属于播放器标配能力，需求如下：

- 把"当前歌词行"按行同步投送到三个输出：Android 悬浮窗、媒体通知/锁屏、蓝牙 AVRCP；
- 支持翻译 / 罗马音（双语）在三个输出中显示；
- 可配置项对齐 LX Music 桌面歌词全套能力，并允许各输出独立开关；
- 输出层做成可插拔抽象，未来新增桌面窗口输出时不触碰播放 / 取词 / 配置链路。

**v1 非目标**：

- Linux / Windows 桌面歌词（等待 Flutter 官方 windowing API 进入 stable 后实现，见 §9 风险 1）；
- 第三方状态栏模块（Lyricon / 墨·状态栏歌词）对接——用户已确认不做；
- iOS 的歌词输出（入口隐藏，全部 no-op）；
- 逐字歌词渲染（yrc / lxlyric 数据存在；应用内歌词页与应用**桌面歌词**
  均已实现词级高亮，通知 / 蓝牙输出仍按行）。

## 2. 术语

| 术语 | 含义 |
|---|---|
| **输出（LyricsOutput）** | 一个歌词投送目标：悬浮窗 / 媒体元数据（通知/锁屏与蓝牙两种 profile）/ 未来的桌面窗口。 |
| **歌词行跟踪器（LyricLineTracker）** | `position + lines → 当前行 / 下一行 / 扩展行` 的纯逻辑实现。 |
| **扩展行（extended lines）** | 与主行同时间轴的附加文本：翻译、罗马音。 |
| **元数据合成（MediaLyricComposer）** | 把歌名/歌手 + 当前行按 profile 配置合成为 `MediaItem` 字段的纯函数。 |
| **profile** | 媒体元数据的两套写入规则：通知/锁屏 profile、蓝牙 profile。 |
| **能力（capability）** | 输出在当前平台/环境下的可用状态：`unsupported / needsPermission / ready`（启用态由配置决定）。 |

## 3. 现状与接入点

| 关注点 | 现状 | 本规格的接入方式 |
|---|---|---|
| 播放进度 | `PlaybackProvider.position`（`ValueListenable<Duration>`，≤4Hz，独立通道） | 输出调度订阅它；无输出启用时不订阅。 |
| 播放状态 | `PlaybackProvider.snapshot`（`PlaybackSnapshot`，低频通知） | 用于曲目变化、播放/暂停、seek 后重算。 |
| 歌词会话 | `LyricsProvider`（`LyricsState`：`trackId/status/lines/isSynced/providerName`） | 新增翻译/罗马音字段；曲目变化统一由组合根调 `ensureForTrack`（页面是否打开、输出是否启用都加载），空结果允许一次自动重试。 |
| 取词 | `LyricsService`：缓存 → 曲目原生（`SourceManager.fetchLyric`：脚本 / any-listen / 内置平台（六个音乐平台 + B 站 CC 字幕））→ 本渠道名字搜索（3s 同源预算）→ 其它渠道并行竞速（netease/qq/kugou/kuwo/migu/lrclib，首个非空兜底） | 结构化返回（原文 + 翻译 + 罗马音 + 逐字），缓存兼容；v2 起平台原生优先，v3 起名字回退也先跟曲目来源渠道。手动换源来源由 `LyricsSourceRegistry` 派生：五平台 + 汽水 + LRCLIB + B 站字幕（后两者只进手动换源、不参与自动回退）。 |
| 系统媒体会话 | `LocalAudioHandler`（`flutter_media_session` 统一后端，Linux 走其原生 MPRIS，Android/iOS/macOS/Windows/Linux） | 增加元数据覆盖（歌词行），不改 `LocalPlaybackService`；后端可注入（见 ADR-0010）。 |
| 设置持久化 | `DataSaverService`（SharedPreferences + 不可变快照 / `changes`）为范本 | `LyricsDisplaySettings` 沿用单 JSON 键 + 版本号的持久化模式；状态按 ADR-0041 暴露不可变快照。 |
| 分层约束 | `test/architecture/layering_test.dart` R1–R5 | 新代码放 `lib/services/`、`lib/providers/`，不新增违规。 |

## 4. 功能需求

### FR-1 双语歌词管道

1. `LyricProvider` 结构化返回：原文必填，翻译 / 罗马音可选；旧调用路径语义不变。
2. 数据来源：
   - 网易云：`WyLyric.fetch` 的 `tlyric` / `rlyric` 直接透传（内部已完成时间标签对齐）；
   - QQ：`GetPlayLyricInfo` 增加 `trans` 字段解析（base64 / 明文兼容，与 `lyric` 同规则）；
   - LRCLib：无翻译，留空；
   - 酷狗 / 酷我 / 咪咕（v2 新增原生提供者）：KRC / LRCX / MRC 解码出翻译、罗马音与逐字；
   - 曲目原生路径（`source_manager.fetchLyric`：脚本 `lyric` action / any-listen / 内置平台）：
     v2 起优先于名字搜索，逐字数据随 `lxlyric` 承载。
3. `LyricsState` 新增 `translationLines` / `romaLines`（按时间戳对齐到主行）。
4. `LyricCacheData` 持久化翻译 / 罗马音，**兼容旧缓存**（缺字段 = 无）。
5. 对齐规则：翻译行按 `parseLyrics` 解析（共用时间契约正则），以毫秒时间戳为键；
   主行取同时间戳的翻译（多条合并）；无匹配则该行翻译为空。V1 不做近似匹配。
6. 应用内歌词页：每行主文本下方渲染翻译 / 罗马音（空文本不占位），由「歌词页」独立
   开关 `page.translationEnabled`（默认 true）/ `page.romaEnabled`（默认 false）控制，
   与输出侧开关互不影响；显示数据与输出侧共用同一份时间戳对齐结果。

### FR-2 行跟踪

1. 输入：`lines`（有序）、`translationLines`、`romaLines`、`position`、`offsetMs`。
2. 输出 `LyricsPresentation`：
   - `current`（含 `extended`：翻译 / 罗马音，受全局开关控制）；
   - `upcoming`（当前行后 N 行的主文本，供多行悬浮窗）；
   - 同步态与曲目信息（供无歌词回退）。
3. 偏移语义：`effectivePosition = position + offsetMs`，正值 = 歌词**提前**显示。
4. 未同步歌词（`isSynced=false`）行为由 `unsyncedBehavior` 决定：`title`（显示歌名）/
   `hide`（不显示）/ `firstLine`（显示首行）。
5. 行变化时输出；同一时间戳多行按原顺序全部保留。

### FR-3 Android 桌面悬浮歌词

**窗口与交互**

- `TYPE_APPLICATION_OVERLAY` 悬浮窗；透明背景；不抢焦点（`NOT_FOCUSABLE` + `NOT_TOUCH_MODAL`）。
- 拖动移动；位置以「可用区比例」持久化（左缘 = 横向可移动范围比例、底缘 = 可用高比例），
  拖动结束由原生直接保存。旋转 / 字号 / `widthPercent` / 可用区变化时按比例重新落位并
  夹进可用区；内容高度变化（`maxLines` / 翻译·罗马音槽开关、控制条弹出）由底缘重力
  向上生长，底边不动。
  可用区 = 显示屏尺寸减 system bars / 刘海 insets（`currentWindowMetrics` + insets）：
  `TYPE_APPLICATION_OVERLAY` 默认按同类 insets 收边（fitTypes），`LayoutParams.x`
  从安全区左缘起算、`y` 从安全区底缘起算（`Gravity.BOTTOM`，正数向上）；用
  edge-to-edge Activity 的 `displayMetrics`（≈整屏）会多算状态栏高度，贴底摆放时
  窗口被导航栏裁掉。
- 锁定模式：窗口 `FLAG_NOT_TOUCHABLE`（点击穿透）；解锁才可拖动 / 点按；
  锁定态控制条强制收起（点击穿透下按钮既不可点也不应可见）。
- 点按弹出控制条（各项可配置显隐）：上一首、播放/暂停、下一首、翻译开关、锁定、关闭。
  控制条是 M3E 观感的 pill：圆角容器（`surfaceContainerHigh` 系，随取色来源解析）
  + 24dp 图标按钮 + 圆形状态层（ripple）+ 出入场淡入缩放；播放/暂停图标随播放态
  即时切换。
- 权限：`SYSTEM_ALERT_WINDOW`。开启流程：设置页开关 → `canDrawOverlays` 检查 →
  未授权跳 `ACTION_MANAGE_OVERLAY_PERMISSION`；未授权不自动开启；回前台重读状态；
  权限被撤销时自动关闭开关并提示。原生每次 `onResume` 上报
  `desktop.onPermissionChanged {granted, shown}`：Android 可能在撤销瞬间直接
  移除窗口，`shown` 让 Dart 以原生事实校正本地状态，重新授权后能自愈重显。
- 息屏：`freezeOnScreenOff`（默认开）——原生上报屏幕状态，息屏期间停止下发与重绘，
  亮屏恢复并立即刷新（对齐 LX `isAutoPause` 语义，不暂停音频）。屏幕 receiver
  用 `ContextCompat.RECEIVER_EXPORTED`（`ACTION_SCREEN_ON/OFF` 是 protected
  系统广播；`NOT_EXPORTED` 会漏掉高权限进程发出的部分系统广播，息屏后解冻不
  回来）。广播在进程 cached 时还可能延迟 / 丢失：冻结期间收到新投送时用
  `PowerManager.isInteractive` 兜底，设备已交互就立即解冻渲染。

**渲染**

- 行内容（固定行模型）：第一主行（当前行 / 前奏首句预览 / 回退歌名）→
  扩展槽（翻译 / 罗马音，字号 = 主字号 × 0.8，槽数 = 两个开关之和，0..2）→
  其余 `maxLines - 1` 行 upcoming 主文本；显示行数默认 1（只显示当前行，
  旧版「仅显示当前行」开关已并入该设置）。某句没有翻译 / 罗马音时，对应槽位
  补不可见占位（固定行高 + 透明）撑出与真实行一致的高度——窗口行数只由
  `maxLines` 与开关决定、跨行恒定；底缘锚定下窗口高度变化会让主行上下跳。
  全空（清空 / 无歌词隐藏）不生成占位，避免留下大块透明触控区。滚动行行宽
  取文本宽（其余行撑满窗口，占位行不进滚动组），当前行与真实扩展行组成同一
  滚动组。
- 行身份与空行：投送带 `trackId` / `lineIndex` / `hasCurrentLine`。文本相同的
  副歌重复句仍按 `lineIndex` 触发换行过渡与高亮重置；有当前行但文本为空
  （间奏空行）时整体清空，不能把 `upcoming` 当成当前行塞进第一行。前奏预览
  是「没有当前行（`lineIndex=-1`）且 upcoming 非空」的独立状态。
- 水平对齐（`textAlignX`）：文本在窗口内的摆位（宽度 100% 时即屏幕上的水平位置）。
  普通行（upcoming / 回退行）用系统 gravity，滚动组自身强制左对齐、由
  `applyGroupScroll` 的位移统一实现（布局宽度是超大哨兵值，系统居中 / 右对齐
  会把文本整体推出视口）。竖直位置由拖动决定，没有独立的垂直对齐档位。
- 逐字变色：当前行有逐字时间轴（`LyricLine.words`）时按词渐染 `playedColor`
  （词内线性插值，与歌词页 `KaraokeLyricText` 同语义）；无逐字数据的行整行着色。
  进度来自 Dart 下发的有效播放位置（≤4Hz）。
- 时基与纠偏：Dart 侧连同位置一起下发「该位置生效的墙上时刻」
  （`positionAtEpochMs`），原生先按传输延迟外推到当前时刻，再交给本地时钟
  （`LyricClock`）——逐帧推进 + 相位纠偏：误差 ≤100ms 按 10% 速率消化、
  100–300ms 按 20%、>300ms（seek / 恢复 / 换曲）直接落位；暂停冻结（暂停样本
  不做延迟补偿，避免把暂停位置凭空推后一个传输延迟）、恢复重显重新对齐。**为什么不直接按到达时刻重设基准**：通道投递延迟随宿主负载波动，
  硬重锚会把这段抖动 1:1 变成可见的回跳（忽快忽慢）。
  诊断：`adb shell setprop log.tag.MoliaLyrics DEBUG` 后，相位误差 >60ms 或
  硬同步时会在 logcat 打点（默认级别静默），用于确认误差收敛、无异常跳变。
- 长行横向滚动：真实文本宽（Layout 行宽）超过视口宽（裁剪盒内宽）时，按
  「已唱比例」映射到溢出宽度——行首即动、行尾滚到位；**没有超过视口宽时恒不滚动**。
  滚动组的行视图宽度取文本宽（不是视口宽）：横滚用 `translationX` 位移整行，
  行视图若只有视口宽，位移后行尾会被行视图自身边界裁掉（永远露不出来）；
  视口裁切由裁剪盒（`contentHolder`，`clipChildren`）承担。进度口径：词轴能在
  行内收尾时按词轴推进（位置整体提前约 300ms）；词轴越界（末词晚于切行时刻）或
  没有词轴时按行时间轴线性推进并提前收尾（夹进行长的三分之一内）——行尾在切行前
  完整露出、留出可读时间。滚动组各成员按自身溢出宽度裁剪（`min(组偏移, 自身溢出)`），
  翻译 / 罗马音与主行同步滚动、超出视口的部分一起被裁掉（不做省略号截断）；
  暂停冻结、seek 直接落位。
  位移用 `translationX`（float）应用，并经临界阻尼跟随（`LyricSpring`）平滑：
  目标速度连续、无阶跃，代价是几像素的常数滞后（高亮与文本同组位移，不脱节）。
  符号约定：`translationX` 正 = 内容右移——未超宽时按 `textAlignX` 取正位移摆位，
  超宽后由 0 递减到 −溢出（向左滚，行尾正好滚到位）。
- 滚动映射可选（`desktop.scrollMode`）：
  - **跟随演唱**（默认）：已唱边界在整行中的相对位置 → 溢出宽度，文本随高亮
    推进（位置整体提前 ~300ms，行尾在切行前留出可读时间）；词轴越界（末词
    晚于切行时刻）或没有词轴时改按行时间轴线性推进兜底，同样提前收尾；
  - **匀速滚动**：按「首词开始 → 末词结束」（无逐字数据时按行时间轴）线性映射，
    同样提前 ~300ms 收尾（夹进行长 1/3）；整行速度恒定，逐字高亮不受影响，
    词时轴质量差的来源不再把抖动传到滚动上。
- 颜色语义：当前行 = `playedColor`（默认跟随应用主题主色），其余行 =
  `unplayedColor`（默认跟随主题次要文本色），文字阴影 = `shadowColor`
  （默认跟随主题表面色：深色主题近黑 / 浅色主题近白，天然适配悬浮窗落在任意
  背景）；全局 `opacity` 作用于整个视图。
  每个颜色行可选「自定义（任意 HSV/Hex 取色）」或「跟随主题角色」；
  「主题角色」用哪套方案由分组的**取色来源**决定——跟随应用主题（外观设置：
  基础配色 + 封面覆盖 + 纯黑）或跟随当前曲目封面（`ArtworkPaletteService` 的
  同源色板，无封面回退应用主题）。两者都随主题 / 切歌实时重下发（见 ADR-0001）。
- 行切换动画：`showToggleAnimation`（默认开）——内容结构变化时整块滚入滚出
  （旧块上移滚出、新块自下滚入，视口高度按新内容固定，M3 强调缓动 ~240ms）；
  同结构更新（逐字进度 / 播放态）不重建视图，不打断滚动与动画；关闭则直切。
  过渡只有一个显式句柄（旧列 / 新列 / 清理 Runnable / 开始时刻）：任何内容、
  配置、冻结、窗口销毁操作前都同步收尾；帧循环按超时兜底。旧列移除不依赖
  `withEndAction`——动画只是视觉，不是正确性前提。
- 显式清空：无歌词隐藏 / 暂停回退 clear / 间奏空行走 `desktop.clear`，原生
  收尾过渡并移除全部内容列。清空是幂等的，Dart 只在下发状态从「有内容」切到
  「空」时发一次。
- 无歌词：`noLyricsBehavior = title | hide`（默认 `title`，显示歌名）。
- 暂停：`hideOnPause`（默认开）＝**整窗隐藏**——暂停即 `desktop.hide` 移除悬浮窗
  （含触摸区），恢复播放时重建窗口 + 回投内容，位置由原生持久化（回到原处）；
  关闭该开关后按 `pauseBehavior = keep | clear | title`（默认 `keep`）在窗口内
  做内容回退（`clear` 走 `desktop.clear` 显式清空，会留下空窗，与整窗隐藏不同）。
- 所有策略计算在 Dart 侧完成，原生只渲染 + 交互（保持"原生哑渲染"）。Dart 侧
  以「期望状态 + 单飞 reconcile」串行下发（设置 / 权限 / 播放态 / 当前行），
  不允许 `start` 与 `apply` 各自 await 后改 `_shown`——那会在交错时出现
  「暂停了窗口又被 show 出来」或「原生已收窗但 Dart 仍以为在显示」。
  `desktop.onPermissionChanged` 会同步能力状态并触发自愈重显。

### FR-4 通知栏 / 锁屏歌词（免模块）

- 通过媒体会话元数据实现：默认把当前行写入 `artist`，Android 13+ 媒体通知
  与锁屏第二行即显示歌词。
  - 依据：平台 SystemUI 媒体控件第二行读 `METADATA_KEY_ARTIST`；`displaySubtitle`
    虽是 `MediaMetadata` 文档定义的第二行字段，但 AOSP 实现并不消费。
- 字段、格式、是否含翻译、暂停行为可配置（见 §5.7）。
- 纯播放器原则不破坏：歌名、歌手等基础信息永远保留；歌词只覆盖所选字段。

### FR-5 蓝牙（车载）歌词

- 车机 AVRCP 读取媒体会话元数据，写入字段可配置（默认 `artist`）。
- 生效条件：`bluetooth.enabled` 且（`onlyWhenA2dp=true` 时 A2DP 已连接）；
  断开自动还原；两 profile 同字段冲突时蓝牙优先。
- 更新频率：行变化（默认）/ 1s / 2s，可配置。
- **已知副作用（用户已确认接受）**：同一份元数据驱动通知/锁屏，蓝牙歌词生效时
  手机通知/锁屏也同步显示歌词行，无法拆分。

### FR-6 配置与设置 UI

- 设置首屏「歌词」分区直列三条叶子入口（全部 ≤2 层，无 hub）：
  **桌面歌词**（悬浮窗能力支持时显示）、**歌词与输出**（应用内歌词页 +
  全部输出的共享展示项）、**系统媒体歌词**（媒体会话能力支持时显示）。
- 桌面歌词页聚合三组：外观与配色（启用开关 + 权限提示 + 样式预览 + 样式 +
  取色来源与三行颜色）、**歌词展示**（翻译 / 罗马音 / 偏移 / 未同步回退，
  与「歌词与输出」页共用 `LyricsSharedDisplaySection`）、行为与控制条
  （行为开关 + 控制条按钮 + 重置位置）。行为组里「暂停时隐藏」为整窗开关，
  打开时其下的「暂停时」内容回退行置灰（值保留，关掉开关即生效）。
- 「歌词与输出」页＝分组「歌词页」（`page.*` 开关）+ 分组「歌词输出」（共享项）；
  「系统媒体歌词」页＝分组「通知栏·锁屏歌词」+ 分组「蓝牙歌词」（共用媒体元数据
  选项构造，权限被拒时通知组给系统设置深链）。
- 入口按输出能力渲染：`unsupported` 时隐藏对应入口；全部输出不支持时在分区下
  给出一句平台提示。
- 样式预览卡片（Flutter 渲染，与悬浮窗语义一致）；
  这是未来桌面渲染端复用的第一块积木。
- 返回行为：小屏弹层的普通返回由 dismiss guard 先退子页、子页退完再关弹层
  （对齐 Compose `settleToDismiss` 的「收起一级」语义）。预测返回按手势归属
  分派：子页手势由内层路由接管（跟手播放酷安式横滑 Page Deck 页面过渡，弹层
  不缩放，提交只退子页）；首屏手势才由 M3E 弹层宿主接管（sheet 收缩，提交关闭）。
  根导航器上再压 dialog 时内层让出手势，避免一次返回退错表面
  （机制见 `docs/architecture.md` §6）。
- 文案全部走 l10n（en/zh）；组件用 M3E（含圆角图标、色彩契约）。

### FR-7 平台能力抽象（预留桌面）

1. `LyricsOutput` 接口（§5.2）为输出端唯一契约；Android 悬浮窗、媒体元数据是 v1 实现。
2. 未来桌面输出 = 新增一个 `LyricsOutput` 实现（副窗口/原生窗口渲染）+
   注册能力；`tracker / composer / settings / provider` 不改。
3. 配置模型平台无关：颜色 = ARGB int、宽度/位置 = 0..1 比例、字号 = 逻辑 px；
   Android 侧自行换算为 sp/px。
4. 平台差异只允许出现在 `*_io.dart` / `*_stub.dart` 条件导入实现内。

## 5. 设计

### 5.1 模块图

```
PlaybackProvider ── position / snapshot ─┐
LyricsProvider ── lines / translation ───┤
                                          ▼
                          LyricsDisplayProvider（lib/providers）
                            ├─ LyricLineTracker（纯逻辑）
                            ├─ 输出调度：行变化 / 播放态变化才下发
                            │    ├─ DesktopLyricsOutput ── Android MethodChannel → 悬浮窗
                            │    │      （桌面平台 stub：capability=unsupported，见 §9 风险 1）
                            │    ├─ MediaLyricOutput（通知/锁屏 profile）
                            │    └─ BluetoothLyricOutput（蓝牙 profile）
                            │           └─ 均经 MediaLyricComposer → LocalAudioHandler.setLyricMetadataOverride
                            └─ AudioRouteMonitor（A2DP 状态，Android）
```

原则：策略全部在 Dart（行定位、偏移、回退、格式、门控）；原生只做渲染与交互事件上报。

### 5.2 接口契约

```dart
/// 输出能力（启用态由配置决定，输出只报告平台/权限事实）。
enum LyricsOutputCapability { unsupported, needsPermission, ready }

/// 一次投送的行数据（策略已应用，接收端直接展示）。
class LyricsPresentation {
  final String title;          // 歌名（无歌词/暂停回退用）
  final String line;           // 当前行主文本（'' = 无）
  final List<String> extended; // 翻译 / 罗马音
  final List<String> upcoming; // 其后行主文本（多行显示用）
  final bool isPlaying;
  final bool hasLyrics;
  final String? trackId;
}

abstract class LyricsOutput {
  String get id;                       // 'desktop_overlay' | 'notification' | 'bluetooth'
  LyricsOutputCapability get capability;
  Future<void> start(LyricsDisplaySettingsState settings); // 幂等，按配置快照生效
  Future<void> apply(LyricsPresentation presentation);
  Future<void> clear();
  Future<void> stop();
}
```

`LyricsDisplayProvider` 对外（供设置页/播放页）：

- 低频快照 `LyricsDisplayState`：`capabilityOf(String id)`、`a2dpConnected`、
  `anyOutputEnabled`、`mediaSessionInitFailed`；UI 经 `lyricsDisplayProvider` 读；
- 命令 `refreshCapabilities` / `requestDesktopOverlayPermission` /
  `resetDesktopPosition`；经 `lyricsDisplayControllerProvider` 调用；
- 逐行歌词与播放进度不进快照：仍走 `syncLyrics` / `updatePosition` 独立通道；
- `previewPresentation`（设置页预览用）。

### 5.3 行跟踪算法

1. 周期：随 `position` 通道 tick（≤4Hz）重算；同时响应 seek、切歌、歌词到达、暂停/恢复。
2. 同步歌词：复用 `lyricLineIndexAt`（二分，`lib/domain/models/lyric_line.dart`）。
3. 去重：仅当 `(trackId, index, isPlaying, linesVersion)` 变化时才向输出下发。
4. `extended`：`translationEnabled` / `romaEnabled` 独立开关；空文本过滤。
5. `upcoming`：当前行后最多 `maxLines - 1` 行；未同步 / 无歌词为空。

应用内歌词页与歌词选择页不走输出侧的 `offsetMs`，而是用固定的**视觉提前量**
（`lib/services/lyrics_display/lyric_timing_policy.dart::kLyricDisplayLead`，
200ms，正 = 提前；行号策略统一在 `LyricTimingPolicy.page`）：

- 行号查表取 `position + 200ms`：切行有 450ms 的淡入 / 字重 / 内边距过渡，
  位置通道又只有 ≤4Hz——按精确时间戳切行会让高亮在唱到该行之后才开始变化；
  提前 200ms 后，行首时过渡已走完大半，自动滚动也同步提前启动。选择页与
  播放页共用同一策略，不再各自决定是否加提前量。
- `KaraokeLyricText` 的插值目标同样加 200ms：采样间线性补间慢一拍（位置
  通道阈值 ≥250ms），提前量把这个滞后抵消到视听同步范围内；两者一起平移，
  切行时上一行被截掉的长度与未提前时持平。回跳 / seek 仍按相邻采样差判定，
  直接落位。

### 5.4 元数据合成（MediaLyricComposer）

输入：原始 `MediaItem` 字段、`LyricsPresentation`、两 profile 配置、`a2dpConnected`。

| 规则 | 说明 |
|---|---|
| 字段 | `notification.target`（默认 `artist`）、`bluetooth.target`（默认 `artist`）可选 `subtitle/artist/title/album`。 |
| 格式 | `lyric`（默认）/ `lyricTitle`（`歌词 · 歌名`）/ `titleLyric`（`歌名 · 歌词`）。 |
| 翻译 | profile 各自 `includeTranslation`；拼接 `原文 / 翻译`。 |
| 蓝牙门控 | `enabled && (!onlyWhenA2dp || a2dpConnected)`；断开或关闭时按暂停行为回退。 |
| 冲突 | 两 profile 写同一字段时蓝牙优先；其余字段各自独立。 |
| 暂停 / 无歌词 | `pauseBehavior = keep / title / clear`（clear = 恢复原始元数据，不写该字段）。 |
| 去重 | 合成结果变化时才更新 `MediaItem`（复用 handler 现有去重思想）。 |

`LocalAudioHandler` 增加 `setLyricMetadataOverride(LyricMetadataOverride?)`：保存覆盖值，
`_metadataFor` 合成时应用；原始字段始终来自 `SourceTrack`。

### 5.5 Android 悬浮窗实现

- 文件：`lyrics/LyricsOverlayHost.kt`（进程级单窗口 owner）、
  `lyrics/LyricsOverlayController.kt`（WindowManager 生命周期 + 位置持久化）、
  `lyrics/LyricsOverlayView.kt`（自绘文本/动画/控制条/触摸）、
  `lyrics/LyricsChannelHandler.kt`（通道 + 权限 + A2DP + 屏幕状态）、
  `MainActivity.kt` 注册通道与 `onResume` 权限回读。
- 窗口所有权：`LyricsOverlayHost` 保证进程内同一时刻只有一个悬浮窗。新引擎
  acquire 时先销毁旧 controller；旧引擎 release 只销毁自己持有的那个。
  `LyricsChannelHandler.dispose()` 收窗、注销屏幕 receiver / 音频回调；
  `MainActivity.cleanUpFlutterEngine()` / `onDestroy()` 必须调用它。否则
  Activity / 引擎重建后旧窗口会停在旧歌词上，新引擎再建一个就是双窗口叠字。
  不引入前台 Service：悬浮窗只服务本应用播放，引擎销毁后没有数据源，正确
  行为就是销毁窗口（与 LX Music 的 `ApplicationContext` 方案同义）。
- 位置持久化：原生 `SharedPreferences`（左缘 = 横向可移动范围比例、底缘 = 可用高比例；
  键名 `x_fraction` / `bottom_fraction`）；拖动结束由原生直接保存。
- 重新落位：旋转 / 字号 / 可用区 / 宽度变化走布局回调与
  `ComponentCallbacks.onConfigurationChanged`，按比例落位并夹进可用区；
  纵向用 `Gravity.BOTTOM` 锚定底缘（`y` = 距可用区底缘的偏移），窗口高度不参与
  定位——首帧就是最终位置，内容变高时向上生长（歌词是贴底字幕，不被导航栏裁掉，
  顶到屏幕上方回夹顶部）。**不要**改成 `Gravity.TOP` + 布局回调按高度补 `y`：
  首帧会先画在下面、下一帧再跳上去（单行歌词最明显）。
- 字体：行文本跟随设置页「应用字体」（config 的 `fontFamily` → `Typeface.create`，
  解析不到回退系统默认；`null` = 不覆盖）。字体变化随主题通道重下发配置，
  配置变化按全量重建生效——滚动行宽 / 逐字边界都在重建时用新字形度量重算。
- 固定行数布局：`maxLines` 主行 + `extendedSlots` 扩展槽；槽数随
  `desktop.update` 投送（与内容同一次重建），缺文本的槽补不可见占位
  （主占位用主字号、扩展占位用 0.8× 字号）。占位与真实行统一写死行高
  （按字体 / 字号测量，文本垂直居中）——不能靠空格文本的自然高度，空文本
  行会少几像素、仍会逐行抖动。占位行不进滚动组、对无障碍不可见。全空时
  不补占位。
- 结构比较含 `isCurrent`：前奏首句预览与它变成当前行后的文本完全相同，
  只比文本会误判「结构没变」，漏建 `CurrentLineView`（不高亮、不绑词轴）。

### 5.6 A2DP 监测

`AudioManager.getDevices(GET_DEVICES_OUTPUTS)` 判断 `TYPE_BLUETOOTH_A2DP` +
`registerAudioDeviceCallback` 监听变化；无需蓝牙权限；经通道推送给 Dart。

### 5.7 配置模型（SharedPreferences 单 JSON 键）

`lyrics_display_settings_v1`：`{"version":1, ...}`；读取时与默认值合并（向前兼容新增键）。

| 键 | 类型 | 默认 | 范围 / 取值 | 生效范围 |
|---|---|---|---|---|
| `offsetMs` | int | 0 | -500..500 | 共享（输出侧） |
| `translationEnabled` | bool | true | | 输出侧（桌面歌词 / 通知 / 蓝牙） |
| `romaEnabled` | bool | false | | 输出侧（桌面歌词 / 通知 / 蓝牙） |
| `page.translationEnabled` | bool | true | | 歌词页（应用内） |
| `page.romaEnabled` | bool | false | | 歌词页（应用内） |
| `unsyncedBehavior` | enum | title | title/hide/firstLine | 共享 |
| `desktop.enabled` | bool | false | | 桌面歌词 |
| `desktop.fontSize` | double | 22 | 12..48（Android 侧按 sp 解释） | 桌面歌词 |
| `desktop.opacity` | double | 1.0 | 0.2..1.0 | 桌面歌词 |
| `desktop.playedColor` | int | 0xFFFFFFFF | ARGB（`Source=custom` 时生效） | 桌面歌词 |
| `desktop.unplayedColor` | int | 0xB3FFFFFF | ARGB（同上） | 桌面歌词 |
| `desktop.shadowColor` | int | 0x99000000 | ARGB（同上） | 桌面歌词 |
| `desktop.playedColorSource` | enum | primary | custom/primary/secondary/tertiary/onSurface/onSurfaceVariant/surface | 桌面歌词 |
| `desktop.unplayedColorSource` | enum | onSurfaceVariant | 同上 | 桌面歌词 |
| `desktop.shadowColorSource` | enum | surface | 同上 | 桌面歌词 |
| `desktop.widthPercent` | double | 100 | 40..100 | 桌面歌词 |
| `desktop.maxLines` | int | 1 | 1..5（默认 1 = 只显示当前行） | 桌面歌词 |
| `desktop.textAlignX` | enum | center | left/center/right（窗内文本水平摆位） | 桌面歌词 |
| `desktop.scrollMode` | enum | followSinging | followSinging/constant（长行横向滚动映射） | 桌面歌词 |
| `desktop.lock` | bool | false | | 桌面歌词 |
| `desktop.freezeOnScreenOff` | bool | true | | 桌面歌词 |
| `desktop.hideOnPause` | bool | true | | 桌面歌词（暂停整窗隐藏；关闭后 `desktop.pauseBehavior` 才生效） |
| `desktop.pauseBehavior` | enum | keep | keep/clear/title | 桌面歌词 |
| `desktop.noLyricsBehavior` | enum | title | title/hide | 桌面歌词 |
| `desktop.showToggleAnimation` | bool | true | | 桌面歌词 |
| `desktop.controls` | map | 全开 | playPause/previous/next/translation/lock/close → bool | 桌面歌词 |
| `desktop.position`（原生） | — | 底部居中（底缘 92%） | 左缘 = 横向可移动范围比例、底缘 = 可用高比例，始终夹在可用区内；「重置位置」恢复默认 | 桌面歌词 |
| `notification.enabled` | bool | false | | 通知/锁屏 |
| `notification.target` | enum | artist | subtitle/artist/title/album | 通知/锁屏 |
| `notification.format` | enum | lyric | lyric/lyricTitle/titleLyric | 通知/锁屏 |
| `notification.includeTranslation` | bool | true | | 通知/锁屏 |
| `notification.pauseBehavior` | enum | title | keep/title/clear | 通知/锁屏 |
| `bluetooth.enabled` | bool | false | | 蓝牙 |
| `bluetooth.onlyWhenA2dp` | bool | true | | 蓝牙 |
| `bluetooth.target` | enum | artist | subtitle/artist/title/album | 蓝牙 |
| `bluetooth.format` | enum | lyric | lyric/lyricTitle/titleLyric | 蓝牙 |
| `bluetooth.includeTranslation` | bool | false | | 蓝牙 |
| `bluetooth.updateIntervalMs` | int | 0 | 0/1000/2000（0 = 仅行变化） | 蓝牙 |
| `bluetooth.pauseBehavior` | enum | title | keep/title/clear | 蓝牙 |

> **颜色说明**：`custom` 来源的颜色支持任意取色（HSV 滑杆 + Hex 输入 + 透明度，
> 见通用调色器 `lib/widgets/app_color_picker.dart`），不限于预设色板；主题角色
> 来源按分组的「取色来源」解析（跟随应用主题 / 跟随封面，`resolveSurfaceScheme`），
> 并随主题与切歌实时重新下发。应用「自定义颜色」与海报自定义色同样支持任意取色。
>
> **默认值**：三行颜色默认即跟随应用主题角色（主色 / 次要文本色 / 表面色），
> 开箱即用、改主题自动协调；`surface` 角色用于描边（深色主题近黑、浅色主题近白）。
> 默认值调整不迁移存量配置（已落盘的旧值保持），只影响新装与清数据后的用户。

### 5.8 通道协议（Android）

通道：`top.stillmisty.molia/lyrics`

| 方向 | 方法 / 事件 | 载荷 | 说明 |
|---|---|---|---|
| Dart→原生 | `desktop.isSupported` | → bool | 平台/ROM 能力。 |
| | `desktop.canDrawOverlays` | → bool | 权限状态。 |
| | `desktop.openOverlayPermission` | — | 跳系统授权页。 |
| | `desktop.show` | style config map | 显示悬浮窗（已授权时）。 |
| | `desktop.update` | `{trackId,title,line,extended[],upcoming[],isPlaying,hasLyrics,lineIndex,hasCurrentLine,extendedSlots,...}` | 策略已应用，直接展示。`extendedSlots` = 翻译 / 罗马音扩展槽数（0..2，按两个开关之和固定）；`trackId + lineIndex` 是行身份（重复文本也能触发换行）；`hasCurrentLine=true` 且 `line` 为空 = 间奏空行，原生清空而不是展示 upcoming。 |
| | `desktop.clear` | `{isPlaying}` | 显式清空内容（无歌词隐藏 / 暂停回退 clear / 间奏空行）；原生收尾过渡并移除全部内容列，窗口可保留。`isPlaying` 让控制条图标在清空（不再发内容 update）时仍能切到正确的播放 / 暂停态。 |
| | `desktop.setConfig` | style config map | 样式 + 锁定点击穿透即时生效。 |
| | | ↑ config 里的 `fontFamily` | 行文本字体族（设置页「应用字体」）；`null` = 不覆盖，原生 `Typeface.create` 解析不到时同样回退系统默认。 |
| | `desktop.hide` | — | 关闭并释放窗口。 |
| | `desktop.resetPosition` | — | 清除原生持久化并回到默认位置。 |
| | `audioRoute.isA2dpConnected` | → bool | 初始值。 |
| 原生→Dart | `desktop.onAction` | `{action}` | playPause/previous/next/toggleTranslation/lock/close。 |
| | `desktop.onPermissionChanged` | `{granted, shown}` | 回前台复查上报权限事实与窗口是否存在；权限撤销时原生先收窗。Dart 以 `shown` 校正本地状态，避免窗口已被系统移除却仍以为在显示。 |
| | `desktop.onScreenState` | `{on}` | 息屏冻结用。 |
| | `audioRoute.onA2dpChanged` | `{connected}` | 连接状态变化。 |

> 悬浮窗拖动位置由原生侧直接持久化，不经通道回传。

## 6. 非功能需求

- **性能**：无输出启用时不订阅 position；行跟踪 O(log n)；通道流量只含行/状态变化
  （不流式发送 position）；原生不轮询。
- **内存**：v1 不新增 Flutter 引擎 / 常驻线程；A2DP 回调用系统回调。
- **安全**：唯一新权限 `SYSTEM_ALERT_WINDOW`（特殊权限，走系统设置授权）；
  不新增网络访问；悬浮窗不接收文件/不执行外部输入。
- **稳定性**：任一输出失败只降级该输出（日志 + capability 状态），不得影响播放与 UI。
- **兼容**：旧歌词缓存无翻译字段可读；旧版本设置键不存在时全量默认值。
- **可测试**：tracker / composer / settings / 调度逻辑均为纯 Dart，单测覆盖；
  原生交互留模拟器与真机清单。

## 7. 仍待人工验证

代码与自动化测试已落地（映射见 §12，覆盖见 §8）；下列项仍需在模拟器 / 真机上确认：

- [ ] 模拟器：悬浮窗显示、拖动、锁定、控制条、权限拒绝 / 撤销、横竖屏；
- [ ] 模拟器：通知栏 / 锁屏第二行随播放行变化；
- [ ] 真机：A2DP 车载字段映射，以及断开后的还原。

平台声明与验证口径见 `docs/platform_media_checklist.md`；历史任务拆分不再维护。

## 8. 测试计划

| 层 | 文件 | 覆盖 |
|---|---|---|
| 单测 | `test/builtin_test.dart` | 行边界、同时间戳、翻译对齐、偏移、未同步、upcoming |
| | `test/services/lyrics_services_test.dart` | 字段映射、格式、翻译拼接、A2DP 门控、优先级、暂停回退 |
| | `test/services/lyrics_services_test.dart` | 默认值、JSON 往返、缺键合并、版本兼容 |
| | `test/services/lyrics_services_test.dart` | 曲目切换、去重、能力状态、输出启停 |
| | `test/lyrics_provider_translation_cases.dart` | 网易云 / QQ 翻译解析（夹具）、缓存兼容 |
| | `test/services/lyrics_services_test.dart` | 通道协议编解码（`TestDefaultBinaryMessenger`）与窗口生命周期 |
| 架构 | `test/architecture/*` | 分层 / 图标 / 色彩扫描保持全绿 |
| 模拟器 | `tool/agent/*` | 悬浮窗全交互 + 通知/锁屏歌词 + 截图留档 |
| 真机 | 清单 | A2DP 车载显示、权限撤销 |

## 9. 风险与开放问题

1. **Flutter 官方多窗口**：stable 的多窗口 API 仍不含置顶 / 透明 / 无边框 / 点击穿透 /
   不占任务栏，桌面歌词实现时大概率仍需平台逃逸口代码；跟踪 flutter/flutter#30701。
2. **AVRCP 字段差异**：车机对 `artist` / `displaySubtitle` 读取行为不一，默认字段以真机实测微调。
3. **第二行字段**：平台 SystemUI 媒体控件第二行只读 `METADATA_KEY_ARTIST`
   （Android 13 与 AOSP main 实现一致，`displaySubtitle` 不被消费）；
   通知/锁屏默认写 `artist`，字段选择保留给用户。
4. **R8 / 资源压缩**：新增 Kotlin 类均由 `MainActivity` 可达，无需额外 keep 规则；
   但 release 的 `shrinkResources` 会删掉「字符串引用」的资源（通知动作图标、
   通知小图标），必须进 `res/raw/keep.xml`（见已知坑 34）；
   若未来接入第三方 SDK（如 Lyricon）需补 keep。
5. **开源许可**：本规格不引入任何新第三方依赖。

## 10. 附录：LX Music 桌面歌词配置对照

| LX 配置 | 本规格键 | 备注 |
|---|---|---|
| `desktopLyric.enable` | `desktop.enabled` | |
| `desktopLyric.isLock` | `desktop.lock` | 锁定 = 点击穿透 |
| `desktopLyric.width` | `desktop.widthPercent` | |
| `desktopLyric.maxLineNum` | `desktop.maxLines` | |
| `desktopLyric.isSingleLine` | 已移除（并入 `desktop.maxLines`） | |
| `desktopLyric.textSize` | `desktop.fontSize` | LX 存 0.1 倍值；本项目存 sp 数值（Android 侧按 sp 解释） |
| `desktopLyric.opacity` | `desktop.opacity` | |
| `unplayColor/playedColor/shadowColor` | `desktop.unplayedColor/playedColor/shadowColor` | |
| `desktopLyric.textPosition.x` | `desktop.textAlignX` | 窗内文本水平摆位（宽度 100% 时即屏幕水平位置） |
| `desktopLyric.isShowToggleAnima` | `desktop.showToggleAnimation` | |
| 视图位置（原生持久化） | — | 竖直位置由原生拖动持久化（可用区比例），LX 的 `textPosition.y` 无对应设置项 |
| `desktopLyric.isAutoPause`（息屏） | `desktop.freezeOnScreenOff` | 冻结歌词更新，不暂停音频 |
| 翻译 / 罗马音开关 | `translationEnabled` / `romaEnabled` | 本项目为输出侧共享项；歌词页另有独立开关 `page.*` |
| —（LX 无） | `desktop.hideOnPause` / `pauseBehavior` / `noLyricsBehavior` | 本项目新增（暂停整窗隐藏 / 内容回退 / 无歌词回退） |
| —（LX 无） | `notification.*` / `bluetooth.*` | 本项目新增 |

## 12. 实现映射（as-built）

| 模块 | 文件 | 说明 |
|---|---|---|
| 双语管道 | `lib/services/lyrics/lyric_provider.dart`、`lib/services/lyrics/netease_provider.dart`、`lib/services/lyrics/qq_provider_mobile.dart`、`lib/services/lyrics_service.dart`、`lib/providers/lyrics_provider.dart`、`lib/domain/models/lyric_line.dart` | `LyricsPayload`（原文+翻译+罗马音）、`LyricsState.translations/romas` 时间戳对齐、缓存兼容 |
| 歌词页扩展行 | `lib/widgets/lyrics/lyrics_controls.dart` | 每行主文本下方渲染翻译 / 罗马音（主字号 × 0.8、`onSurfaceVariant`、空文本不占位）；`page.translationEnabled` / `page.romaEnabled` 独立于输出侧开关，数据共用 |
| 歌词页视觉提前量 | `lib/services/lyrics_display/lyric_timing_policy.dart`、`lib/widgets/lyric_karaoke_text.dart` | 行号查表与逐字插值目标统一提前 200ms（正 = 提前），补 450ms 切行过渡与 ≤4Hz 采样滞后；歌词页与选择页共用 `LyricTimingPolicy.page`，不叠加输出侧 `offsetMs` |
| 配置 | `lib/services/lyrics_display/lyrics_display_settings.dart` | 单 JSON 键 `lyrics_display_settings_v1` |
| 行跟踪 | `lib/services/lyrics_display/lyric_line_tracker.dart` | 纯逻辑（偏移/未同步/扩展行/后续行） |
| 输出契约 | `lib/services/lyrics_display/lyrics_output.dart` | `LyricsOutput` / `InteractiveLyricsOutput` / `LyricsPresentation`（含 `positionAtEpochMs` 延迟补偿与 `scrollFollowsSinging`） |
| 调度 | `lib/providers/lyrics_display_provider.dart` | 去重投送、自动取词、动作分发、能力查询、位置采样时刻与滚动跨度 |
| 桌面歌词（Dart） | `lib/services/lyrics_display/desktop_lyrics_output.dart`、`lyrics_channel.dart` | 通道封装 + 窗口生命周期（暂停隐藏 / 恢复重显）+ 暂停与无歌词回退映射 |
| 桌面歌词（原生） | `android/.../lyrics/LyricsOverlayHost.kt`、`LyricsChannelHandler.kt`、`LyricsOverlayController.kt`、`LyricsOverlayView.kt`、`LyricClock.kt`、`MainActivity.kt`、`AndroidManifest.xml` | 悬浮窗渲染（整行 + 逐字渐染 + 横向滚动）/ 位置时钟（`LyricClock` + `LyricSpring`）/ 拖动与可用区比例持久（夹取 / 重新落位）/ 锁定 / M3E 控制条 / 息屏冻结 / A2DP 监测；控制条图标在 `res/drawable/ic_lyrics_*` |
| 媒体元数据 | `lib/services/lyrics_display/media_lyric_composer.dart`、`media_lyric_output.dart`、`lib/playback/local_audio_handler.dart` | 通知/锁屏 + 蓝牙 profile 合成 → `MediaMetadata` 覆盖（`displaySubtitle` 无对应字段，忽略）；播放顺序动作图标在 `res/drawable/audio_service_*`（`res/raw/keep.xml` 防资源压缩，见已知坑 34） |
| 设置页 | `lib/pages/settings_page.dart`、`lib/pages/lyrics_display/*` | 首屏三条直达入口（桌面歌词 / 歌词与输出 / 系统媒体歌词）；歌词页分组 + 输出共享分组 + 预览 + 权限引导；主题种子色与歌词颜色共用任意调色器 |
| 颜色系统 | `lib/services/lyrics_display/lyric_color_resolver.dart`、`lib/theme/scheme_builder.dart`、`lib/services/artwork_palette_service.dart` | 跟随主题 / 跟随封面经同一解析函数与同一份封面色板；通用 HSV/Hex 任意取色 |
| 测试 | `test/builtin_test.dart`、`test/lyric_line_tracker_cases.dart`、`test/services/lyric_timing_policy_cases.dart`、`test/services/lyric_color_resolver_cases.dart`、`test/lyrics_provider_translation_cases.dart`、`test/services/`（`media_lyric_composer_test` / `lyrics_display_settings_test` / `lyrics_display_provider_test` / `desktop_lyrics_output_test` / `lyrics_cache_test`） | 单一新 seam：`LyricsOutput` 假输出 |

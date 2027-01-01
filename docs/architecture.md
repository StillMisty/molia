# Molia 架构说明（as-built）

> 状态：**已实施**。本文描述当前实际架构（分层、接口、通知策略、音源引擎、M3E）。
> 历史提案已随「纯播放器化」移除，不再适用。

## 1. 分层与依赖方向

```
┌───────────────────────────────────────────────────────────────┐
│ UI（lib/pages, lib/widgets）                                   │
│   只依赖 providers + 领域模型；M3E 组件 + material_ui 基础件     │
└──────────────▲────────────────────────────────────────────────┘
               │ Selector / ValueListenableBuilder（低频快照 + 高频独立通道）
┌──────────────┴────────────────────────────────────────────────┐
│ 应用状态层（lib/providers/*）                                   │
│   PlaybackProvider（facade 代理）/ SearchProvider /              │
│   ThemeProvider（取色 / 纯黑 / 字体）                            │
│   禁止 import main.dart；提示走注入的 UiMessenger                │
└──────────────▲────────────────────────────────────────────────┘
               │
┌──────────────┴────────────────────────────────────────────────┐
│ 领域层（lib/domain/**，纯 Dart）                                 │
│   models: Track / PlaybackSnapshot / SearchResult / SourceFailure │
│   ports: MusicSource / SourceRegistry / PlaybackFacade /          │
│          UiMessenger / StateListenable                            │
└──────────────▲────────────────────────────────────────────────┘
               │ implements
┌──────────────┴────────────────────────────────────────────────┐
│ 数据/适配层（lib/data/**, lib/sources/**, lib/playback/**）       │
│   catalog: SourceManagerMusicSource / SourceRegistryImpl /        │
│            CatalogService（缓存 + 错误归一化）                     │
│   playback: PlaybackEngine（实现 PlaybackFacade）                  │
│   cache: RequestCache（single-flight + LRU + TTL）                │
│   sources: SourceManager + builtin/lx/any_listen                  │
└───────────────────────────────────────────────────────────────┘
```

硬性规则（`test/architecture/layering_test.dart` 扫描 import 强制执行）：

1. `lib/domain/**` 禁止 Flutter/provider/HTTP/其它 lib 层；
2. `lib/data/**`、`lib/sources/**`、`lib/playback/**` 禁止 providers/pages/widgets/main；
3. `lib/providers/**` 禁止 import `lib/main.dart`；状态按 ADR-0041：
   - 容器持有的 UI 状态写 Riverpod `Notifier` / `AsyncNotifier`
     （`@Riverpod` 代码生成）；
   - 启动期 / 页面内部对象实现 `SnapshotSource<State>`（不可变 `state` +
     `changes` 信号，契约在 `lib/utils/snapshot_source.dart`）：UI 经
     `SnapshotNotifier` 读快照、经 `snapshotController` 发命令，页面内部会话用
     `ListenableBuilder(listenable: obj.changes)`；
   - `lib/**` 不再声明 `ChangeNotifier` 状态类，由
     `test/architecture/snapshot_state_cases.dart` 守卫；
   - 纯服务仍用函数式 `Provider` 注入；启动期实例统一经 `AppRuntime` 登记，
     UI 只通过 `ref` 读取，不再使用 `package:provider`；
4. `lib/main.dart` 是唯一 composition root，不允许被其它 lib 文件 import；
   它只做 `WidgetsFlutterBinding.ensureInitialized()` + `runMoliaApp()`（行数由
   `module_layout_test.dart` 守卫）。启动顺序集中在
   `lib/app/bootstrap/app_bootstrap.dart`：平台装配 → 核心栈 → 功能栈 → 尾部栈
   → 读引导标记 → runApp → 首帧回调；各阶段拆在 `platform_bootstrap.dart` 与
   `build_core_stacks.dart` / `build_feature_stacks.dart` /
   `build_aux_stacks.dart`（依赖进、装好的子系统出），观察者 / 生命周期 /
   内存 / 托盘接在 `lib/app/bootstrap/wiring/**`，Riverpod 容器与根 widget 在
   `app_bootstrap.dart` / `runtime_wiring.dart` / `root_widget.dart`；初始化
   顺序与前向引用关在 builder 内，main() 不再持有子系统细节；应用壳的对外入口是
   `lib/app/app_shell.dart`（barrel：MyApp / MyThemedApp / 全局 key 等公开
   类型），实现按职责拆在 `lib/app/shell/`（app_shell / shell_presentation /
   shell_tab_transition / shell_page_layer / shell_page_layer_presentation /
   shell_bottom_bar / shell_bottom_bar_host / shell_scroll_hide / shell_bar /
   shell_rail / shell_progress / pairing_queue / themed_app / app_keys），桌面骨架（顶栏工具条 / 恒折叠侧栏 / 常驻底栏播放条）在
   `lib/app/desktop/**`，测试可直接挂载
   （`MyApp(desktopShell: true/false)` 可强制骨架，默认按平台判定）；
5. UI 禁止 import `lib/sources/**`（白名单已清空，新增违规必须修复）；
6. 模块布局与体积由 `test/architecture/module_layout_test.dart` 强制（ADR-0034）：
   模型只在 `lib/domain/models/`、服务在 `lib/services/`，`lib/utils/**` 不反向
   依赖 UI / 状态 / 数据层，`lib/**` 单文件 ≤800 行，`pages/widgets` 禁止
   import `lib/data/**`（白名单已清空，新增违规必须修复）；已弃用的
   `package:flutter/material.dart` / `package:flutter/cupertino.dart` 不得在
   `lib/**` / `test/**` / `integration_test/**` / `tool/**` 复活；现存超限文件仍在
   体积白名单登记，只减不增；
7. 原生互操作边界由 `test/architecture/native_interop_test.dart` 强制（ADR-0038）：
   生成绑定与薄适配器只在 `lib/platform/**`；`domain` / `providers` / `pages` /
   `widgets` / `app` 禁止直接 import `dart:ffi`、`package:jni/`、
   `package:jni_flutter/`、`package:win32/`、`package:posix/`、
   `package:objective_c/` 或 `lib/platform/**`；平台层也不得反向依赖
   domain / data / sources / playback / services / providers / pages /
   widgets / app / main。FFIgen 只生成桌面 C 绑定；Apple 原生实现统一
   Swift + Pigeon；Android 继续走通道的域用 Pigeon channel 模式（下载发布 /
   下载通知 / SAF，只保留 Pigeon 当前路径），widget 是唯一 native interop
   preview 试点；Windows / Linux runner 通道保留 MethodChannel（ADR-0038 §13）。
   `objective_c` 仅作为上游插件传递依赖，我们的代码不得直接 import 或使用。
   手写 FFI 白名单已清空（`native_interop_test.dart` 只保留空表），新增原生
   import 一律失败，只允许修复新违规。

## 2. 领域层

- **模型**（不可变 + 可靠 `==`）：
  - `Track` / `TrackId(sourceKey,id)` / `Artist` / `Artwork` / `AudioQuality`；
    `Track.payload` 承载源脚本原始对象（原 `SourceTrack.raw`），**只在 data/sources 传递、必须原样回传**；
    raw 的平台 id 取键（含 B 站 `bvid` 优先、`aid` 兜底）统一在
    `lib/sources/raw_track.dart`；
  - `PlaybackSnapshot` / `PlaybackRequest` / `PlaybackContext`；
    `PlaybackSnapshot.next` 是后端按当前模式解析出的下一首（shuffle 单曲内稳定，
    列表循环队尾回绕），`previous` 是实际播放顺序最近一首（无则队列前一位，
    列表循环队首回绕），`previousOfPrevious` 是再上一首（播放顺序次顶 → 队列前一位链），
    `upNext` 是队列顺序（列表循环回绕）；
  - `SearchQuery` / `SearchResult<T>`；`SourceFailure(kind/l10nKey/retryable)`；
  - `Comment` / `CommentPage`（评论正文 / 时间 / IP 归属 / 点赞 / 引用 / 楼中楼，
    `CommentKind` 区分热门与最新）；
  - `Album`（专辑 id / 名称 / 歌手 / 封面 / 年份 / 曲目列表 / 分页）；
  - `ArtistSummary` / `ArtistDetail`（歌手搜索条目 / 歌手页数据：头像、简介、曲目、分页）；
  - `WebDavConfig` / `SyncLogEntry`（同步设置页与日志子页的只读投影；JSON 形状仍由
    data 层编解码）；
  - `LyricHit`（按歌词搜歌命中：领域 `Track` + 命中片段）；`SearchKind`（song / artist / lyric）；
  - `SourceDescriptor` / `SourceCapabilities`：`SourceDescriptor` 是渠道的**唯一形状**
    （key / displayName / kind / capabilities / enabled / discoverable / order），
    由 `SourceProfile.toDescriptor` 投影一次；旧的 `SourceEntry` / `SourceOption`
    双胞胎已删除。
- **端口**：`MusicSource`（search / `resolve`（返回 `PlayableStream`：uri + 请求头 +
  有效期）/ lyrics / artwork / comments / collection / searchArtists / searchLyrics）、`SourceRegistry`
  （descriptors/byKey/forTrack/setOrder/changes）、`PlaybackFacade`（snapshot + position +
  控制方法；唯一实现是 `PlaybackEngine`）、`AlbumRepository` / `ArtistRepository`
  （专辑 / 歌手分页取数；data 层 `AlbumService` / `ArtistService` 实现，UI 经
  `AlbumViewModel` / `ArtistViewModel` 消费）、`UiMessenger`（showMessage/showFailure）、
  `StateListenable<T>`。

## 3. 数据/适配层

- **Catalog**：`SourceManagerMusicSource` 包装 `SourceManager` 按 key 分发；
  `SourceRegistryImpl` 构建 `SourceDescriptor`（排序转发 `lx_source_order`）；
  `CatalogService` 提供 `search`（缓存 5min）、`searchArtists` / `searchLyrics`
  （同一 5min 缓存实例，key=`search:{source}:artist|lyric:{keyword}:{page}:{limit}`，
  前缀失效与单曲搜索共用）与 `resolve`（缓存上限默认 10min：显式 `resolveTtl`
  优先，否则跟随注入缓存的 TTL；平台返回 `expiresIn` 时再按
  `min(上限, expiresIn - 60s)` 收紧、剩余 ≤60s 时结果本次可用但不入库；单飞内
  一次有界重试，只重试 network / timeout / rateLimited / scriptError /
  engineRestarting，整段硬预算 25s——每次尝试按剩余预算下发超时并叠加
  `.timeout` 兜底，LX 降档循环共用同一 deadline；key=`url:{source}:{md5(canonical payload)}:{quality}`，
  失败不缓存，可 `invalidatePrefix`），并把异常归一化为 `SourceFailure`；
  `resolve` 返回 `PlayableStream`（uri + headers + expiresIn），B 站等需要
  `Referer` / UA 的平台由这一层原样保留请求头。
  目录详情分页（专辑 / 歌手 / 评论）共用 `lib/data/catalog/cached_page_service.dart`
  的 `CachedPageService<T, Q>`：single-flight + LRU + TTL + `SourceFailure` 归一化 +
  前缀失效 / 计数只此一份；三个类型化服务只提供取数函数与 key / 前缀，容量与 TTL
  在各自适配器声明（专辑 / 歌手 64 条 · 10min，评论 96 条 · 5min）。
- **本地曲库（Local library）**：`lib/services/local/` 是设备本地文件的读取与写入面——
  `music_folders.dart`（设备本地文件夹配置，去重 / 拒绝嵌套根，不登记设置注册表；
  根 locator 桌面是绝对路径、Android 是 SAF `content://` 树 URI，另存 provider 显示名）、
  `music_folder_scanner.dart`（经 `domain/ports/music_folder_tree.dart` 树端口流式枚举、
  locator + mtime + size 增量、取消、缺文件标记；只读文件头，不动用户文件）、
  `music_folder_watcher.dart`（防抖事件只当触发器，可定位路径只 stat 该路径，溢出回退整树；
  只对桌面路径根生效）、`missing_file_probe.dart`（空闲批量探测存在 / 大小，写 `missingAt` /
  `mtimeMs`；容器不可读时不标缺失）、`local_library_service.dart`（配置 + 扫描 + 监听 +
  探测的编排与平台开关；文件夹列表 / `scanning` 等低频状态走 `localLibraryServiceProvider`
  快照，扫描进度只走 `progressListenable`，不进快照）、`local_write_gate.dart`（扫描导入 / 手动导入 / 探测共用一条串行
  写队列）。树实现：桌面 `data/files/music_folder_tree_io.dart`（`dart:io`，保留深度 /
  符号链接 / 隐藏文件 / 排序规则），Android `data/saf/*`（`SafBridge` 端口：Pigeon
  channel；树枚举 + stat + readHead / readRange，`createSafBridge()` 唯一装配点；
  不新增依赖）。
  本地音频 locator 的路径 / URI 规则收在 `data/files/local_locator.dart`；下载存储的
  `content://` 分支由 `data/downloads/download_storage_saf.dart` 装饰器路由到 bridge，
  下载 / 封面 / 歌词仍走 `dart:io`。SAF 曲目只读：标题编辑直接降级为「只在 Molia 中修改」，
  不写标签、不复制 / 删除 provider 文档。标题编辑的字节层在
  `lib/data/downloads/audio_title_editor.dart`（只替换 ID3 `TIT2` / Vorbis `TITLE`，
  临时文件 + 原子改名）；身份规则见 `lib/data/local_identity.dart` 与 ADR-0021。
- **Playback**：`PlaybackEngine`（`lib/data/playback/playback_engine.dart`）直接组合
  `LocalPlaybackService`（值变才发快照；播放顺序栈 `PlaybackOrder` 记录实际播放过的
  下标，供快照 `previous`），同一层完成快照映射、`==` 去重、进度拆到独立 `position`
  `ValueNotifier`（≥250ms 去重、换曲/seek 直接对齐、**不进快照**）与错误归一化；
  旧的 `LocalPlaybackBackend` + `DefaultPlaybackFacade` 两层纯转发与
  `BackendSnapshot` 双形状已删除。
  `PlaybackProvider` 对外只暴露领域 `PlaybackSnapshot` + position 通道，两者都读
  `PlaybackSessionCoordinator`（`lib/playback/`）的展示投影（UI 经 Riverpod 读不可变
  `PlaybackState` 快照、命令走 `playbackControllerProvider`，见 ADR-0041）：真实播放取 facade，
  冷启动恢复态取协调者构造的恢复快照（`isPlaying=false`）/ 保存进度。
  协调者另持有只反映真实播放的 live 投影（`liveSnapshot` / `liveSnapshotChannel` /
  `livePosition`，恢复态下为空）：UI 读展示面，定时关闭 / 失败恢复 / 默认播放模式
  读 live 面——「恢复态还是 live」的判断只在协调者内部，消费方不再各自分叉。
  next / previous / previousOfPrevious / upNext 的唯一推导是
  `lib/playback/queue_projection.dart::projectQueue`（真实播放与恢复态
  共用）：恢复态没有播放顺序栈，previous / previousOfPrevious 按队列前一位
  依次回退；洗牌排列不落盘，但协调者装载恢复态时会生成一份**会话内**的本轮
  顺序（当前曲目置首，只在内存），传给投影——恢复态 shuffle 的 next / upNext
  从首帧起已知，且与恢复播放复用同一顺序（冷启动右槽不空白、点播放不换邻位）。
  调用方确实没有排列时仍可传 null（next 为 null、upNext 为空，不拿下标近似）。
  恢复态的「下一首」命令也沿用该顺序，只有本轮末尾才重洗；列表循环仍回绕。
  恢复播放：会话模式先落到后端，随后把恢复态展示过的洗牌排列随请求交给后端
  复用（顺序不落盘，每次冷启动仍是新的一轮随机顺序）；
  seek 落地前进度通道继续显示恢复进度（不闪回 0）；装载期间用户 seek 优先；
  生命周期 `paused` 强制落盘会话。旧「远程播放风格 Map 兼容层」
  （facade `compat*` / service `currentTrackMap` 等）已删除。
  播放会话模块是**恢复态 ↔ live 的唯一交接点与 `PlaybackSessionStore` 的唯一
  写者**：三阶段状态机 `idle / restored / live`，命令按阶段路由（provider 不再
  分叉，只按 `PlaybackCommandOutcome` 的变化域决定通知类别）；恢复态快照与进度
  覆盖值在这里构造。读面同样由它持有：`displaySnapshot` / `position` 是恢复态感知的
  展示投影，`liveSnapshot` / `liveSnapshotChannel` / `livePosition` 只反映真实播放，
  provider 的定时关闭与失败恢复因此不会把恢复数据当成播放事实。会话只存在**主库**
  `molia_database_v2.sqlite` 的两张单行表
  （`playback_session_payloads` 整份队列 JSON / `playback_session_cursors`
  index + position + savedAt），没有独立 session DB、cursor 文件或 prefs 会话：
  - 只在**具体动作**落盘：播放 / 暂停、seek 落点（拖拽只在结束提交）、切歌 /
    系统 next / previous、队列 / 模式 / 上下文变化（含 AI 追加）、曲末完成
    （单曲循环 / 列表循环单曲重播）、停止、换源、退后台、窗口隐藏 / 最小化到
    托盘、退出；没有 1Hz / 15s / 1min 周期写；
  - 仅展示元数据变化（封面补图、标题 / 歌手 / 专辑 / 时长 / 平台页；字段
    归类由 `Track.sameQueueStructureAs` 集中维护，未列入展示清单的字段默认按
    结构立即落盘）走 1.5s 短防抖合并写最新快照。立即冲刷入口：曲目 / 队列
    结构 / 下标 / 模式 / 上下文变化、暂停、暂停→播放同帧带展示元数据、曲末
    完成、停止、显式 `play` / `updateTrackMetadata` / 换源提交、退后台 /
    退出 `flushSession`，以及**协调者**的 `pendingWrite` / `flushPendingWrites()`
    （`PlaybackSessionStore.pendingWrite` 只是纯 getter，不触发防抖；本地标题
    直写与同步游标合并前等的是协调者）；
  - 远端覆盖 / 删除（`applyRemote` / `clearRemote`）与 `stopPlayback` 直接取消
    本地防抖（远端 / 清除优先，不触发本地 `onSaved`；已入队 store 的在途本地
    保存仍按顺序先完成再被覆盖 / 清除），`dispose` 拆线同样取消（正常退出 /
    退后台已先 `flushSession`）；同步适配器在游标合并 `loadRaw` 前先等协调者
    `flushPendingWrites()` 冲刷，保留最新本地展示元数据；
  - 队列 / 模式 / 上下文或展示元数据变化才写 payload，且与 cursor 同一事务；
    切歌 / 暂停 / seek 只 UPDATE cursor 单行，绝不重写 MB 级 payload；
  - `savedAt` 随动作刷新；长时间无动作时接受远端旧会话可能压过本地（不重新
    引入周期定时器）。`pendingWrite` 仍串行化写入，`clear` 不会被在途保存复活。
  改变会话的命令（暂停 / seek / 切歌 / 模式 /
  停止 / 换源）返回前等 `pendingWrite`（已提交语义）；系统媒体 handler 与 UI 共用
  `PlaybackCommandPort`（`lib/playback/playback_commands.dart`），恢复态回落与
  落盘时机只在协调者实现一次，handler 不直写服务；失败恢复策略
  `PlaybackErrorRecovery`（`lib/playback/playback_error_recovery.dart`）的恢复链
  （原地重取 `reloadCurrentStream` → 整首重试 `playQueueIndex` → 自动换源写回
  `replaceQueueTrack`；库内 / 手动换源走同一实现的 `replaceTrack` +
  `PlaybackReplaceScope.liveAndRestored`，自动换源固定 `liveOnly`）也走这条命令面，
  不直写 facade；provider 只把失败快照转给恢复模块并按命令结果通知 UI。音质切换
  （`setCurrentQuality`）
  同样走命令面，但只重新取链当前曲目并保持进度 / 播放态，音质不写入会话，
  恢复态返回空操作。手动切歌（next / previous / 队列点选 / 换源重载）在取链前
  先 `_player.stop()` 旧源：`stop()` 同时把 playing 置 false 并释放解码器，避免
  旧曲目在整个取链期间继续出声、界面已切到新歌而耳朵还在旧歌；音质切换与
  曲末自动切歌不额外卸载（前者要保持进度无缝换源，后者旧源已结束，额外拆建
  平台播放器只会拉长曲间空档）。卸载后到新源落位前，播放键不会直接 `play()`
  旧源；装载失败时按当前曲目重新取链。壳层 paused 与桌面退出共用
  `PlaybackProvider.suspendPlaybackSession()`（桌面 `quitApp` 有界等待 2s 后
  继续退出）。退出顺序固定为「会话落盘 → 音频收尾（暂停 + 释放播放器，有界
  500ms）→ 统计落盘（有界 500ms）→ 销毁窗口」：会话必须先把最后一段进度取
  下来，音频收尾要在销毁窗口前停掉设备，否则 Windows 上进程在 libmpv 仍出
  数据时结束会爆音；统计只在动作时写库，退出必须等最后一次写入完成。
  系统媒体控制与恢复态切歌键由组合根接到会话模块（不再直连
  provider）。跨设备同步只经 `PlaybackSessionSyncPort`（`lib/domain/ports/playback_session_sync.dart` 的
  `loadRaw` / `applyRemote` / `clearRemote`）认识会话，唯一实现是协调者：远端
  应用 / 删除与本地保存 / 清除共用同一个 `PlaybackSessionStore` 与同一条
  `pendingWrite` 队列，不会出现第二个写队列插队或复活已清除的会话。
  播放副作用的扇出（最后播放 / 桌面小组件 / 播放历史 /
  预取 / 补封面 / 通知权限）唯一实现在 `lib/services/playback_observer.dart`
  （Playback observer）：直连 facade 快照通道、由组合根挂接，不经 provider 的
  节流通知（避免合并窗口丢中间曲目副作用）；睡眠定时仍属 `PlaybackProvider`。
  与 `PlayStatisticsService` / `ArtworkThemeSync` 同为观察者形态。
- **播放传输语义**：`lib/widgets/playback_transport.dart` 是三个播放控制面
  （播放页 / 桌面底栏 / 移动壳层顶栏播放条）共用的控制语义（播放暂停 /
  上一首 / 下一首 / 模式图标与文案 / seek 宿主）：`hasTrack` 启用判据、
  图标与语义标签、触感与 provider 命令只此一份；各宿主只保留按钮变体 /
  尺寸 / 布局。`PlaybackSeekBar`
  持有 `SeekPreviewController` 生命周期与低频 `Selector`，宿主只选时间标签档位。
  无曲目时播放 / 切歌禁用，模式仍可切换。
- **平台音频会话与焦点**：`PlatformAudioPort`（`lib/playback/platform_audio_port.dart`）
  是平台音频的唯一边界：会话配置 / 激活 / 释放、中断 / 输出丢失 / 设备变化流、
  `start` / `dispose` 与能力位（`supported` 表示会话实现，`emitsOutputLost`
  表示只提供输出丢失事件，`supportsAppVolume` 表示 Windows WASAPI 应用会话 /
  Linux sink-input 音量同步）；移动端包 `audio_session`，桌面由
  `desktop_audio_output_port_io.dart` 补 `outputLost`（Windows
  `IMMNotificationClient` / macOS CoreAudio / Linux `pactl subscribe`，ADR-0036）
  与系统应用会话音量同步（Windows 常驻 COM MTA worker 线程上的
  `IAudioSessionEvents` + `ISimpleAudioVolume`，窗口线程只处理消息 / 通道，
  `Start`/`Stop` 用停止标志与活跃回调门闩；Linux 共享 `pactl subscribe` +
  `pactl list/set-sink-input-*`，ADR-0051），
  会话配置 / 激活 / 释放仍只走 `supported` 的移动端路径。
  `AudioSessionLifecycle`（`audio_session_lifecycle.dart`）是
  配置 / 激活 / 释放的唯一所有者：起播先激活，暂停 20 秒宽限后释放，停止 /
  dispose / 退出立即释放；中断导致的暂停要等 `AudioFocusGuard` 结算（不放弃
  焦点，否则 Android 收不到后续 gain）；iOS 媒体会话激活后重配置并空闲释放
  （ADR-0035）。`just_audio` 的内建中断处理与音频会话激活都已关闭
  （`handleInterruptions: false` / `handleAudioSessionActivation: false`）。
  焦点动作由纯决策 `audio_focus_policy.dart::audioFocusActionFor` 给出：Android
  开启「与其他应用同时播放」时永久失焦忽略、transient 暂停、duck 压低
  （0.2，经基值 × 包络 × duck 的唯一音量路径，短斜坡，暂停 / 停止 / 切歌 /
  起播复位）；关闭时任何中断暂停。`AudioFocusGuard` 只在本应用真的暂停 / 压低
  过时续播 / 恢复，手动操作会取消记账。耳机拔出与桌面默认输出消失都走端口
  `outputLost` 立即暂停；该流在丢失音频焦点后可能被 audio_session 反注册，
  移动端另以设备变化流兜底（只对非内置输出设备被移除暂停，规则见
  `audio_output_policy.dart`）；桌面事件只表示「旧默认输出已不可用」，主动切换
  两台存活设备不暂停。倒计时定时关闭为**绝对 deadline**
  （tick / 快照变化 / 回前台三路补触发），并按平台挂 `SleepTimerAlarm`
  （`lib/services/sleep_timer_alarm*.dart` → Android `SleepTimerChannelHandler` /
  iOS `SleepTimerChannelHandler.swift`）：熄屏 / Doze 下 Dart timer 被节流或
  冻结时，由原生定时器到点唤醒 Dart 执行暂停；原生不可用（桌面 / 测试）
  自动退化为纯 Dart timer。定时关闭默认勾选「退出应用」与「本曲播完再停」：
  倒计时到点后先等当前曲目自然播完（无曲目 / 已暂停 / 曲目已播完则立即），
  再暂停并提交会话，勾选退出时走组合根统一退出路径（桌面销毁窗口 / Android
  结束 Activity 后 `exit(0)` 结束进程，避免共享 `FlutterEngine` 复用已释放的
  播放栈 / iOS `exit(0)`）；两个勾选都仅本次运行，不落盘、不参与同步。
  「本曲播完再停」不靠进度通道判定曲末：`LocalPlaybackService` 在
  `ProcessingState.completed` 时先发 `trackCompletions`，并通过
  `setStopAfterCurrentTrack` 在自动切歌前停住；熄屏时位置 tick 被节流也不会
  把自然播完误判成手动切歌。Windows/Linux 的 media_kit 自然 EOF 可能不上报
  completed，桌面后端另以曲末位置采样与曲末解码错误兜底（见已知坑 78）。
- **移动端后台功耗策略**：`PlaybackPowerPolicy`
  （`lib/playback/playback_power_policy.dart`）回答「播放链路与后台工作要不要按
  前台节拍工作」，与 `AppPresence`（桌面窗口可见性）**完全独立**：移动端退后台
  不写入 `AppPresence`，避免污染托盘语义。组合根创建唯一实例并同时注入播放栈、
  观察者、歌词显示栈与下一首预载；`AppLifecycleListener` 只在 Android / iOS 接线
  （`onResume` → 前台，`onPause` / `onHide` → 后台），桌面保持默认前台；启动时若
  `lifecycleState` 已是 paused / hidden 先置后台。
  - 位置采样（`LocalPlaybackService`）：前台或桌面歌词可能展示
    （`LyricsChannel.isSupportedPlatform && lyricsDisplaySettings.desktopEnabled`，
    未授予悬浮窗权限也算）→ 订阅 `positionStream`（约 5Hz）；后台其余情形 →
    1s Timer 读 `_player.position`（值变才通知）；后台暂停 → 不采样。切换档位
    先取消旧订阅 / Timer，避免双采样。
  - 会话落盘（`PlaybackSessionCoordinator`）：不做周期写；进入后台 / 息屏
    时提交一次（`flushSession` → cursor 单行），播放 / 暂停 / seek / 切歌 /
    曲末等动作各自提交。桌面隐藏到托盘 / 最小化走同一提交入口。
  - 系统媒体会话（`LocalAudioHandler`）：Android 与 Linux 取消「位置差 > 1s 就
    补发 state」的周期更新（Android Media3 按 `lastPositionMs + elapsed × speed`
    插值；Linux MPRIS 3.3.2 起 `GetPosition` 按单调时钟插值并在跳变时发 `Seeked`），
    改由 `LocalPlaybackService.seekRevision` 识别显式 seek / 内部回跳；歌词覆盖与
    封面本地化补发只发 metadata。iOS / macOS / Windows 保持原周期判定。
  - 后台工作门控（观察者 / 取色 / 歌词 / 预载各自消费同一实例）：
    封面预取只在应用内可见（前台）执行；封面取色在前台或桌面歌词可能展示时
    执行（悬浮窗可跟随封面配色，通知锁屏不消费主题色）；当前歌词只在有真实
    消费面时加载（应用内歌词 / 信息页可见且应用可见，或任一歌词输出启用）；
    下一首歌词预载还要求当前正在播放；下一首直链始终预热（切歌不额外等取链），
    音频字节预取只在前台进行。恢复前台或打开消费面后各消费者自行补一次，
    去重由各自模块负责。
  - 定时关闭（`SleepTimerController`）：Android 原生定时器只在后台 / 息屏时
    持有 partial wake lock；前台屏幕亮着时 Handler 正常调度，不持锁。生命周期
    `onPause` / `onHide` / `onResume` 都会按新的前后台状态重排原生定时。
  细节与验收命令见 `docs/mobile-power.md`。
- **Lyrics**：`LyricsProvider`（`lib/providers/lyrics_provider.dart`）是取词 → 缓存 →
  解析 → 预取的唯一实现，对外只暴露 `LyricsState`（idle/loading/ready/empty + isSynced，
  含按时间戳对齐的翻译 / 罗马音扩展行与逐字时间轴）。曲目变化的加载入口只有
  `ensureForTrack`，由组合根按**真实歌词消费面**触发：应用内歌词页 / 信息 tab
  可见（`LyricsDemandReporter` 登记到 `LyricsDisplayProvider`）或任一
  歌词输出（桌面歌词 / 通知锁屏 / 蓝牙）启用，且应用可见（桌面非托盘隐藏、移动
  端在前台）；没有消费面时启动恢复态与切歌都不发取词请求，展示面出现后再补当前
  曲目。下一首预载只在有消费面且当前真在播放时触发（暂停 / 恢复态不预载）；
  B 站登录触发刷新时若没有消费面，只记待刷新标记，等展示面出现后重取原生。空结果允许
  一次自动重试、`retry()` 可显式重来。时间契约统一在
  `lib/domain/models/lyric_line.dart`：`hasLyricTimestamps` 与 `parseLyrics` 共用同一正则
  （兼容 1–3 位分钟与行内多标签）。
  **取词顺序**：缓存 → 曲目原生（`SourceManager.fetchLyric`：脚本 `lyric` action →
  any-listen → 内置平台原生实现（六个音乐平台 + B 站 CC/AI 字幕，B 站需扫码
  登录，见 ADR-0016），用曲目 raw 的精确平台 ID）→ **本渠道名字搜索**
  （`LyricProvider.channelKey` 与曲目来源渠道一致；3s 同源预算，命中即用；
  同源慢于 500ms 对冲延迟时先并行启动其它渠道）→ 其它渠道并行竞速兜底
  （netease / qq / kugou / kuwo / migu / lrclib；同渠道无词 / 抛错 / 超时后
  首个非空即返回，并经时长 ±5s + 歌名/歌手/版本词相似度挑选）。没有同渠道
  provider 的曲目（B 站 / 脚本 / 本地）保持并行竞速。名字搜索入口按
  「trim 后歌名 + 歌手 + 规范化同源渠道」做并发 single-flight；只有全部
  provider 正常完成且确实无词才写 3 分钟负缓存（抛错 / 超时等失败不缓存），
  空结果自动重试与手动刷新绕过负缓存；清空歌词缓存会同步清空进程内查找
  缓存。缓存命中优先（尊重已有跨渠道结果；手动选择永远优先）；B 站登录后，
  缓存来源不是 `bili` 且非手动选择时优先重试原生；登录成功会清 `bili:`
  原生取词缓存并强刷当前歌词。`lxlyric` 的 `<相对ms,时长ms>` 经
  `attachWordTimings` 对齐到主行（`LyricLine.words`），歌词页当前行用
  `KaraokeLyricText` 做词级高亮，桌面歌词 / 通知 / 蓝牙仍按行。
  UI（LyricsWidget / 歌词搜索页 / 歌词选择页）只渲染状态与交互（歌词页实现拆在
  `lib/widgets/lyrics/`：view / scroll / controls / line tile / models），不再各自构造
  `LyricsService` / 直接写 `LyricsCache` / 拼装解析逻辑；歌词页只消费 `LyricsState`
  （不维护字段镜像，加载标志由 `status` 推导），滚动/跟随数学在
  `lib/widgets/lyrics_scroll_policy.dart`（纯函数，可单测）：自动滚动把「主行文本块
  顶边」锚定在可见区域约 38%–40% 高度（中上；不按整项高度缩放，长行换行 /
  扩展行不影响落点）。
  歌词页用「歌词页」独立开关（`page.translationEnabled` / `page.romaEnabled`）
  逐行在主文本下方渲染翻译 / 罗马音（空文本不占位，随主行滚动；开关切换时
  展开 / 收起），与输出侧（桌面歌词 / 通知 / 蓝牙）的翻译·罗马音开关互不影响，
  共用同一份对齐数据。
- **封面补取**：曲目起播无封面时 `PlaybackObserver` 经注入 resolver
  （`CoverBackfillService`：本渠道原生取图（脚本 `pic` action → 内置原生）→
  本渠道名字搜索（2s 预算）→ 其它音乐平台按名字并行搜索并用 `song_match.dart`
  严格匹配兜底；B 站不作为搜索源，本地 / 离线曲目不跨渠道）取图；应用窗口
  不可见（桌面托盘 / 最小化、移动端后台）或省流生效时不请求，恢复可见 / 关闭
  省流后补一次，
  经 `PlaybackFacade.updateTrackArtwork` 原地回写队列曲目（新 `Track` 触发
  封面堆叠换图淡化、主题取色与系统媒体通知封面更新）。下载取封面共用同一
  服务；正结果缓存 10min（空结果不缓存，下次起播可重试）。
- **自定义封面（custom covers）**：`lib/services/covers/custom_cover_store.dart` 是
  每曲封面与全局默认封面的唯一存储（设备本地，不登记设置键；默认随
  `covers` 同步类别跨设备同步，可在同步内容页关闭）。
  文件写应用数据目录 `custom_covers/`（Windows LocalAppData，其余平台应用
  支持目录；与封面缓存隔离，清缓存不丢失），每次
  替换都换新文件名（避免 ImageCache / 取色 LRU 命中旧图）；索引（路径 + 哈希 +
  更新时间）在 SharedPreferences，启动只读索引并剔除丢失文件。选图经
  `lib/services/covers/cover_image_codec.dart` 解码、烘焙 EXIF 方向、最长边
  1024px、JPEG 85 后落盘。曲目键 = `sourceKey:songId`；`local` 下载副本剥掉
  一层 `local:` 前缀（下载前设置的封面继续作用于本地副本），本地导入保持
  `file:<uuid>` 稳定封面键。**Cover resolution**（`cover_resolution.dart`）是
  「这一首用哪张封面」的唯一实现：`CoverResolver` 组合 `CoverIndex`（store
  实现），`RealCover` 只允许 custom / original，`DisplayCover` 才带全局默认
  兜底；取色 / 下载 / 标签只接受 `RealCover`。widget 层经 `TrackArtwork` /
  `CoverChangeBuilder` 统一订阅 `revision` 并渲染，歌曲信息页 / 顶栏播放条与
  桌面底栏 / 列表行 / 歌词选择与海报 / 系统媒体 / 桌面小组件不再各自查 store；
  换源写回（手动 + 自动）把封面复制到新曲目键。全局默认封面只兜底「歌曲没有
  封面 / 远端加载失败」的展示，不参与取色、下载与标签嵌入；
  `ArtworkPaletteService` 只消费 `RealCover`。
- **查看 / 保存原图**：`lib/widgets/cover_viewer.dart` 全屏 `contain` 展示
  真实封面，方形缩略图仍统一 `cover` 裁切；保存经 `SaveAs` 写公共输出的
  `covers/`（桌面另存为 / Android 系统「下载」/ iOS 文件 App）。网络封面由
  `CoverImageFetcher` 直取原 URL（统一 UA / Referer、8MB 上限、缓存回填），
  **不读**可能已被缩略图覆盖的封面缓存；省流生效时先确认。入口为歌曲信息 /
  封面选择弹层 / 专辑 / 歌手 / 发现详情头图，播放页大封面保持切歌手势。
- **Comments**：`CommentsService`（`lib/data/catalog/comments_service.dart`）是评论分页的
  唯一取数入口（经 `CachedPageService`：single-flight + LRU + TTL 5min，
  key=`comments:{source}:{songId}:{kind}:{page}`，失败不缓存，`invalidateTrack`
  供下拉刷新）。取数经 `MusicSource.comments`
  （能力位 `capabilities.comment`：六个音乐平台 + B 站视频）→ `SourceManager.fetchComments`
  → `lib/sources/builtin/{wy,tx,kg,kw,mg}_comment.dart` + `bili_comment.dart`
  （移植 LX：热门 / 最新、分页、表情还原、引用 / 楼中楼归一化；B 站用
  `pagination_str` 游标，缺 `is_end` 时按下一页游标决定 `hasMore`）。
  页面状态在 `CommentsProvider`（热门 / 最新两个 tab
  懒加载 + 分页 + 错误归一化），UI 为 `lib/pages/song_comments_page.dart` +
  `lib/widgets/comment_list_view.dart`；入口：歌曲信息页「评论」行（能力位判定唯一
  来源 `CommentsProvider.supports`，不支持时行内说明；展开态播放器进度排不再放入口）。
- **专辑**：`AlbumService`（`lib/data/catalog/album_service.dart`）是专辑分页的唯一取数
  入口（经 `CachedPageService`：single-flight + LRU + TTL 10min，
  key=`album:{source}:{id}:{page}:{limit}`，失败不缓存，`invalidateAlbum` 供重试）；
  取数函数由组合根注入
  `SourceManager.fetchAlbum`（能力位 `capabilities.collection`：仅内置音乐五平台置真，
  B 站无专辑、LX 脚本 / any-listen / local 为假）→ `lib/sources/builtin/{wy,tx,kg,kw,mg}_album.dart`
  按专辑 id 精确拉取（wy `api/v1/album`、tx `music.musichallAlbum.AlbumSongList` 模块、
  kg `album/song` + `album/info`、kw `r.s stype=albuminfo`、mg `queryAlbumSong` +
  `MIGUM3.0/resource/album`），解析直接产出领域 `Album`（曲目 payload 经 track_mapper
  原样透传）；真实响应快照见 `test/fixtures/albums/`（抓取脚本
  `tool/gen_album_fixtures.mjs`），端点均需真机复验。端口路由：
  `MusicSource.collection(CollectionRef(type: album))` 在能力位为真时转发
  `fetchAlbum`（playlist / artist 仍 unsupported）。`AlbumService` 实现
  `AlbumRepository` 端口；UI 为 `lib/pages/album_page.dart`（经 `AlbumViewModel`
  取数；头部元信息 + 播放全部 + 加入列表 + `PagedTrackCollection` 分页列表），入口：歌曲信息页
  「专辑」行（`track_mapper` 派生的 `Track.platformAlbumId` + 能力位双判定；否则保持只读）。
- **系统媒体会话**（Android/iOS/macOS/Windows/Linux）：`LocalAudioHandler`
  经读取面 `MediaSessionReadModel`（生产实现 `LocalPlaybackMediaSessionReadModel`
  投影 `LocalPlaybackService`；测试注入普通值假实现）把状态映射为统一模型
  （`flutter_media_session` 的 `MediaMetadata` / `PlaybackState` / `MediaAction`），
  文案经注入的 `MediaSessionCopy`（不读全局 locale，歌手回退走 l10n `unknownArtist`），
  后端可注入（见 ADR-0010）：
  Android/iOS/macOS/Windows/Linux 统一走 `FlutterMediaSessionBackend`
  （`FlutterMediaSessionPlatform`，不调用会主动请求通知权限的
  `FlutterMediaSession().activate()`；Linux 在激活前用 `setAppId` 写入 MPRIS 的
  DesktopEntry / Identity，D-Bus 不可用时静默降级）。
  封面经 `ArtworkCache.cachedFilePath` 带浏览器 UA + 平台 Referer 落到本地文件后
  传本地地址（Android/iOS/macOS/Linux `file://`、Windows 裸路径；网易 CDN 对
  默认 UA 返回 403），未命中先发远程 URL 兜底；省流模式整体置空封面地址且不下载。
  恢复态（冷启动未起播）下切歌键回落给 `PlaybackSessionCoordinator`
  （按阶段从保存的会话恢复播放或转发真实播放）。
  `POST_NOTIFICATIONS` 不在启动时请求——由
  `lib/services/notification_permission.dart` 在「首次真正播放 / 首次开启歌词
  输出」时弹窗（每会话一次），被永久拒绝时通知·锁屏设置页给系统设置深链；
  媒体会话初始化失败（平台支持但 `initSystemMediaSession` 返回 null）时歌词显示
  页给可见提示。通知动作含自定义的**播放顺序**（循环模式：列表循环 / 顺序 /
  单曲 / 随机，
  图标与文案随当前模式，App 内改模式双向一致；`MediaAction.custom('lx.playMode')`，
  Android drawable 名沿用 `audio_service_*`，`keep.xml` 防 shrinkResources 删除）；
  系统控制路径（暂停 / 停止 / 切顺序 / seek）**经播放命令面提交**
  （`LocalAudioHandler` 只翻译成 `PlaybackCommandPort` 命令，协调者按阶段路由并
  在返回前 await `PlaybackSessionStore.pendingWrite`；不再由 handler 回填落盘回调；
  停止先落盘再清空队列），保证
  「系统暂停 → 冷启动」能恢复上一首 + 队列 + 模式 + 进度且不自动起播。
  Android Auto 复用同一个 Media3 会话：`setMediaLibrary` 暴露队列 / 收藏 /
  最近播放 / 歌单（`lib/services/cast/car_media_library.dart` 懒加载，
  `CarMediaSessionBridge` 翻译 `playFromMediaId` / `playFromSearch`）；共享
  Flutter engine 的后台冷启动由 `wasStartedInBackground()` 判定，先只挂浏览树
  不激活会话，收到播放请求再激活；恢复条目经 `setResumptionItem`（ADR-0025 后续）。
  平台身份（AUMID / MPRIS DesktopEntry / bundle id）、必需与禁用的权限 / 后台模式 /
  entitlement、自动守卫覆盖与人工验证 recipe 统一见
  `docs/platform_media_checklist.md`；本节只描述会话行为，不重复平台声明清单。
- **流请求头（PlayableStream.headers）**：`SourceManagerMusicSource.resolve` 把取链结果
  （uri + headers + expiresIn）原样返回；`LocalPlaybackService` 同时传给
  `AudioSource.uri` 与 `LockCachingAudioSource`，`NextTrackPreloader` /
  `AudioPredownloader` / 桌面 `PlayingTrackCacheWriter` / 下载复用同一份 headers。
  B 站直链缺 `Referer` + 浏览器 UA 会直接 403；这是全路径契约，不能在中间层只留 URL。
- **Cache**：`RequestCache`（single-flight + LRU 64 + TTL + 可注入时钟）。
- **省流**：`DataSaverService`（services 层，默认关闭）持有「开启 + 音质上限 +
  封面省流」策略与 connectivity_plus 网络探测；仅在移动数据（`active`）时生效：
  - 取链：组合根（`lib/app/bootstrap/local_playback_chain.dart`）的 resolver
    以 `effectiveQuality(preferred)` 套 `capQualityFor`
    压低音质（缓存键含音质，切换网络自然重解析）；
  - 封面：`ArtworkCache.networkImageBlocked` 网关让 `ArtworkCacheManager.getFileStream`
    只读本地缓存（未命中抛 `ArtworkNetworkBlockedException` → 占位图标），
    并拦截播放预加载、系统媒体会话通知封面与桌面小组件封面地址；取色链路同样
    只读缓存——命中则照常取色，未命中保持现色（`ArtworkPaletteService` 吞掉异常）；
  - 探测失败保守按「未生效」；Android 回前台时由壳层 `refreshConnectivity()` 补一次检测。
- **失败归一化**：`SourceFailure` 是跨层错误契约（`lib/domain/models/failure.dart`）。
  sources 适配器在边界转换一次：any-listen 经 `AnyListenException.toSourceFailure()`
  （保留 unauthorized / connectionFailed 语义，不再退化为 unknown）；内置传输错误
  由 `SourceFailure.from` 按类型名识别 `BuiltinHttpException`。providers/UI 只消费
  kind / l10nKey / retryable。
- **听歌统计**：`play_events`（一次播放尝试一行，drift 本地库 v1）由
  `PlayStatisticsRepository` 读写；曲目元数据与取链参数（`raw`，gzip 字节）在
  `play_tracks`（每曲一行，见 pitfalls #53），读取一律 join；聚合全部查询时计算，
  口径常量唯一来源是
  `PlayStatisticsLimits`（有效播放 = `min(30s, 50%·时长)`，error 事件不计入
  计数/比率）。采集是 `PlayStatisticsService` 纯观察者——组合根把
  `PlaybackProvider` 快照 + position 接进去，**零改动播放内核**；
  真正出声才开事件、暂停不切断、统计事件只在动作 / 退后台 / 退出时落盘
  （与播放会话无关；播放途中不按 tick / 定时器写库）、启动收尾遗留事件。
  统计页（barrel `lib/pages/play_statistics_page.dart`，实现
  `lib/pages/statistics/play_statistics_page.dart`）消费 provider 投影：日历热力图（hero，
  全量历史 + 范围高亮）、作息热力图（7×24，随范围过滤）、汇总/指标/榜单
  （Top 曲目可点播）；导出 JSON 面向 AI 消费（全量汇总 + 最近明细、不含 raw）。
  统计页首个内容块是**年度听歌报告**入口：可用年份取自统计页
  `view.snapshot.daily`（全量日历 rollup，不受 30 天范围影响），12–1 月高强调；
  报告页是设置子页，
  按 `[1 月 1 日, 次年 1 月 1 日)` 本地窗口读既有表，单页展示汇总 / 榜单 /
  平台 / 月度 / 连续天数 / 首末播放与覆盖范围（覆盖起点消费与统计页同一份
  首播事实，`buildAnnualReport` 的 `firstPlayedAt` 参数），海报离线渲染
  （1440×1920），Top 50 可存成歌单；不改统计口径、表结构或采集链路。
  与 `play_history`（最近播放，500 条上限）是两套数据。
- **AI 推歌（可选，默认关闭）**：`lib/services/ai/**` 是唯一数据出口与
  网络层——`TasteProfileBuilder`（按发送范围读聚合画像 + 合并去重后的已听清单
  + 可选收藏/歌单，上限集中；提示词用紧凑行格式并按应用语言切换文案）、
  `LlmClient`（OpenAI-compatible，请求带
  `response_format: json_object`（不支持时自动退回），生成请求不固定
  `max_tokens`（交给服务端默认预算，避免推理模型的思维链耗尽输出），
  生成超时 180s / 连接测试 30s，JSON 模式连续空正文时回退纯提示词，
  错误归一化 `SourceFailure`，Key 不进 message）、`AiRecommendationService`
  （提示词 → JSON Output + 容错解析（代码围栏 / 包装键 / 尾逗号 / 截断完整
  对象）→ 规范化去重 → `CatalogService.search` 按音源页顺序遍历全部可搜索
  渠道解析，命中无封面时经音源 `artwork()` 补取；预览与实际共用同一
  `buildPrompt`）。
  `AiDjProvider` 负责对外门面与通知；生成编排收在
  **生成执行器** `AiGenerationExecutor`（`lib/services/ai/ai_generation_executor.dart`）：
  token / epoch / 取消 / 忙碌位 / 可见进度唯一持有，三条 lane——显式（可见、
  可取消、互斥）、换一首（不可取消、行内进度）、静默补歌（无可见进度、显式
  操作可抢占）；四条路径都传同一个 `AiGenerationRequest`（偏好 / 合并反馈 /
  排除项 / 数量），空批次失败不变量也在执行器收口。**电台会话**
  `AiRadioSession`（`lib/providers/ai_radio_session.dart`）持有状态机 / 跟踪 /
  低水位判定 / 队列互斥，**反馈账本** `AiFeedbackBook`
  （`lib/providers/ai_feedback_book.dart`）持有本轮与长期反馈 / 撤销栈。
  进度走独立 `ValueListenable<AiGenerationState>`，provider 的
  聚合通知只转发忙碌位 / 行内替换的离散变化（进度分片由 `generationState`
  自己通知窄订阅者）。**电台队列视图** `AiRadioQueue`
  （`lib/services/ai/ai_radio_queue.dart`）从 live 快照派生
  `upcoming` / `contains` / `missing` / `queuedAmong`，不持有计数器：
  `queuedCount` 是「当前及之后仍在队的 AI 曲目数」，随播放递减。
  `AiDjHistoryController`
  （`lib/providers/ai_dj_history_controller.dart`）独占**当前推荐（active batch）**、
  **历史索引**、按需加载缓存与保留策略，批次与存储形状的转换由 Provider 注入：
  历史存储为索引 + 每批一键（`AiRecommendationStore`，启动只读索引 +
  active，详情懒加载，20 批 / 400 首 / 30 天、active 不清理；旧单批键不再读取、
  不迁移），索引与批次载荷的写序统一为「先写索引、后删载荷」（删除 / 清空 /
  保留裁剪都一样），孤儿载荷无害；显式「生成推荐 / 换一批」切换 active，
  旧批留在历史；手动补批与
  低水位**静默补歌**只追加队列 + 写历史（`manualFeed` / `autoFeed`），不切换
  active、不显示进度，自动补歌连续 3 次失败停止（显式操作优先并可取消）；
  历史可播放 / 加队列 / 设为当前 / 删除。生成偏好（批次大小 24/48/96，
  默认 24；自动补歌、风格 / 场景 / 语言 / 年代 / 探索度 / 只推荐没听过的 /
  补充要求、发送范围）持久化在 `kAiDjPreferences`，偏好页即时保存、不自动
  生成；找歌渠道不在 UI 暴露，解析按音源页顺序遍历全部可搜索渠道。反馈记忆
  持久化在 `kAiDjFeedbackMemory`（不感兴趣 / 喜欢 / 种子，重启保留，种子成功
  生成后消费）。显式生成只保留一条进度带（单行阶段文案 + 细进度条 + 停止；
  找歌按每首完成推进，100ms 节流；单源探测 10s 超时；进度条平滑动画与语义），
  不叠 spinner / 阶段步进 / 等待秒数 / 骨架行；发现页列表为空时只显示脉冲骨架、
  已有列表时只显示细进度条。生成是后台行为：进行中旧列表仍可播放 / 加入队列 /
  收藏 / 不感兴趣（播放类动作只挡队列操作），只有换一批 / 补一批 / 重找未解析 /
  换一首受生成忙碌位限制。自动补歌不进入任何进度/提示 UI。发送透明化
  收成弹窗（发送范围、本次预览、上次发送与仅存内存的原始返回）。
  反馈与记忆也收成弹窗，入口行放在推荐偏好页（只显示条数摘要，弹窗内分
  本轮反馈 / 长期记忆 / 多来点这种，并提供清空 AI 记忆）。发现页
  `AiDjCarousel` 只展示 active 批次，用 carousel 原生槽位展示歌名/歌手
  （`applyDynamicTextContentTransform: false`）：桌面端鼠标拖拽跟手（松手吸附）、
  滚轮翻卡（自接指针信号把 `dy` 转成步进，横向滚动视图默认只吃 `dx`），点卡
  滚到焦点位（`M3ECarouselController.animateToItem`）；当前播放卡的播放态内联
  在歌名行（三柱起伏、暂停减速定格，标题用 `primary` 强调），不再往封面右上角
  叠角徽（不遮封面、不贴相邻卡、也不随槽位缩放）；卡片流
  下方信息区只显示焦点卡的推荐理由（歌名 / 歌手由卡片槽位承担，不在信息区
  重复），理由为空 / 焦点越界不渲染（`aiDjReasonPanel`）。AI 页弹层与其它共享弹层
  统一使用固定 `AppSheetHeader`：首屏「AI 推歌」+ 关闭 / 嵌套返回 + 历史，推荐偏好与
  历史子页为返回 + 标题（历史动作只留首屏）；弹层内页面不再自建整页 AppBar / Scaffold，
  顶栏与正文分离、滚动后标题不动，详见 ADR-0047。
  功能未启用时整条隐藏；播放页不再有
  AI 徽标。首次开启隐私确认；定位与边界见 ADR-0002。启用后搜索 tab 的
  「输入关键词搜索歌曲」空占位让位给推荐流（关闭时保留占位）。
- **跨设备数据同步（可选，默认关闭）**：同步歌单 / 收藏 / 音源脚本与配置 /
  跟人走的设置 / 听歌统计 / 播放历史 / 上次播放会话 / 自定义封面 /
  AI DJ 与凭证。信任模型是
  **同步口令即信任根**（加入即完全互信，无逐项审批），快照整体加密：根密钥 =
  PBKDF2(口令) 会话内一次派生（按口令缓存），帧密钥 = HKDF(根密钥, 帧 nonce)，
  AES-256-GCM 认证；帧 = `magic + 版本 + nonce`，载荷是列式二进制，编解码与
  加解密在 worker isolate 内执行（帧与信任边界见 ADR-0003 §1）。
  **同步控制面**（`sync_control_plane.dart`）承担 UI 面的身份 / 类别与传输开关 /
  运行状态 / 手动地址簿 / 口令生命周期，与引擎共享同一状态存储与传输实例；
  **传输运行时**（`sync_transport_runtime.dart`）是 ensure / start / stop /
  resume / hidden / announce 的唯一所有者，组合根把同一实例注入引擎与控制面
  （不再有两份 `_ensureTransportsRunning`）。
  引擎（`lib/data/sync/sync_engine.dart`）只保留公共门面：调度器宿主 / 服务端
  语义（`serveSnapshot` / `serveJournal`）/ 入站合流 / 公告过滤。轮次内的阶段
  由**轮次编排器**（`sync_round.dart` 的 `SyncRoundRunner`）线性编排：`runRound`
  = collect → pull → consume + apply → publish + compact → report。输入是
  `SyncRoundRequest`，六个阶段各返回一个结果值（`SyncRoundCollected` /
  `SyncRoundPulled` / `SyncRoundConsumed` / `SyncRoundApplied` /
  `SyncRoundPublished`），下一阶段只读这些值与显式传入的轮次累计器，不读上一
  阶段写过的共享字段；阶段入口私有，生产与测试都只经 `runRound` 驱动。
  快照 / 日志应答、交换计算、载荷消费、传输调用、名册迁移与报告投影分别收在
  `sync_round_snapshot_service.dart` / `sync_round_exchange.dart` /
  `sync_round_ingest.dart` / `sync_round_transport_executor.dart` /
  `sync_round_peers.dart` / `sync_round_report.dart`；阶段产物只保留类型化
  形状（`SyncRoundPulled.payloads`），不设旧构造 / re-export 兼容入口；跨轮
  状态仍只归 `SyncRoundRunner`。应用成功才推进游标、forced delivery、缺口二次拉取、
  anti-entropy 与入站轮语义都不变。同步状态的依赖按用途收窄为
  `sync_book.dart` 的窄接口（登记 / 发布覆盖 / 轮次 / 引擎 / 运行时 / 调度 /
  备份），`SyncStateStore` 仍是唯一实现与持久化所有者：所有写入先改内存 +
  标脏，`commit()` 是唯一落盘出口（轮内台账 / 首连提示 / 端点记账只标脏，
  引擎轮末提交一次；用户命令仍即时提交）。自动轮「零对端 / 无变化」只更新
  内存展示、不标脏；名册没有真实观测变化也不标脏，失败探测只刷新
  `lastSeenAt` 时同样不落盘——空闲轮 / 重连阶梯探测不再反复重写整份
  `sync_state_v2`（Windows 实测约 142KB/次）。
  排队 / 串行 / 交付由 `sync_round_queue.dart` 的 `SyncRoundQueue` 唯一持有：
  引擎只保留初始化与同步开关闸门，调度器把「何时跑」交给宿主并共享同一队列。
  每个请求自带触发原因 / 外发 / anti-entropy / 类别范围；在途轮次上到达的请求
  合并成至多一个补跑轮——手动优先，手动固定「推送 + 全部启用类别」，其余请求
  外发取或、范围「全部」优先否则并集，一轮从不与另一轮重叠。交付判据也只有
  一处：结论为 `ok` / `noChanges`，成功证据必须来自**启用**传输且没有任何
  启用传输带失败 / 不可用证据（未运行 / `unavailableReason` / 失败计数 /
  `error`）——本轮开始有脏类别时还要求至少一路启用传输有 `pushed > 0` /
  `skippedUnchanged > 0`（纯 `peersSeen` 不算），然后按本轮开始时的类别范围
  清待发标记；`noPeers` / `partial` / `failed` 都保守地不算交付。传输报告只有
  逐对端粒度，类别范围是协议可得的最细交付粒度；局域网成功 + WebDAV 失败或
  WebDAV 成功 + 局域网不可用都不清。
  手动轮因此同样能清掉调度器标的待发类别，轮内新写入的类别则留给下一轮。
  拉取前由 `sync_round_exchange.dart` 的 `buildSyncPullPlan` 生成一份**拉取计划**（`SyncPullPlan`：逐对端
  `cursor` / `forceFull` + discovery）；局域网与 WebDAV 只提供证据（局域网
  `snapshotId + snapshotFresh`，WebDAV `etag` / `lastmodified` + 回执头部），
  skip / delta / full 统一由 `decideSyncPull`（`sync_pull_plan.dart`）判定——
  「只有本轮新鲜证据能跳过」只有这一处实现。pull 与 push 共享显式
  **轮次窗口** `SyncRoundWindow`（不再依赖局域网私有的 `_roundStartedAt`）；
  局域网对端候选的合并与地址尝试顺序在 `sync_peer_candidate.dart`。
  一轮 = 各 `SyncAdapter` 收集本地视图（按类别廉价指纹缓存：指纹未变不读行）→
  `SyncTransport` 按计划拉取变化对端 → 逐键 LWW 合并（版本三元组
  `(versionPhysical, versionCounter, deviceId)`，删除为墓碑）→ 只把版本变化的
  胜者交给适配器（`sync_known` 登记表：交付成功才登记，空闲轮 0 次 apply）→
  按**发布台账**外发与裁剪（`publish_ledger.dart`：每传输一份，聚合内存指纹 /
  `sync_state_v2` 的 `snapshotPushSeq` 持久覆盖 / `servesLiveSnapshot` 能力位；
  「跳过加密 + 上传」与「journal 能裁到哪」都在台账里回答）；版本戳由唯一发号器
  `SyncStampIssuer`（`sync_stamp.dart`，HLC-lite：吸收远端超前戳、同毫秒
  counter 递增、基线持久化 + 重启不倒退）发放，内容时间（playedAt / endedAt /
  savedAt / importedAt / 墓碑删除时间）**不参与胜负判定**（见 ADR-0003 v2 §2）。
  `covers` 类别由 `CoverSyncAdapter`（`lib/data/sync/adapters/cover_sync_adapter.dart`）
  承担：记录键 = 封面键 + 默认封面保留键，内容 = base64 图片 / mime / 哈希 /
  updatedAt；本地变化登记 `SyncStamp`，墓碑后重设取新版本（避免输给旧墓碑）。
  类别未被本轮请求时适配器立即返回空（不读封面文件、不算哈希 / base64），因此
  蜂窝小类别轮不携带封面字节；手动完整备份请求全部类别，仍会导出 / 导入
  封面。重新开启类别时控制面把各传输的快照发布覆盖置为未发布，下一轮强制重发
  全量快照补传已有封面——开启后的**第一次**收集只登记这些已有封面、不逐张追加
  增量；此后的首次登记 / 真实变化 / 删除 / 墓碑后重设才写日志。远端 LWW 落盘走
  `CustomCoverStore` 的 `applySynced*` 接缝（不触发本地变更回调），按字节魔数
  接受 JPEG / PNG / GIF / WebP（含动图）并原样落盘；AVIF 与损坏载荷跳过；单张
  超限（> 1.5MB）只跳过，接收侧在 base64 解码前先按长度拒绝。类别默认开启、
  不进蜂窝小类别；封面字节不进入
  非封面轮次，自动同步按类别开关执行，手动完整备份不受该开关限制。
  `aiDj` 类别由 `AiDjSyncAdapter`（`lib/data/sync/adapters/ai_dj_sync_adapter.dart`）
  承担：记录键 = 批次 id，内容 = 批次 JSON（曲目 + 未解析项 + 元数据，不含
  LLM 原文与提示词），active 指针是单例记录 `__active_ai_batch__`。本地变化
  （生成 / 更新 / 删除 / 清空 / 切换 active）经 `AiRecommendationStore.onLocalChange`
  标记待发；适配器在 collect 时按内容哈希取戳并补写增量日志，删除写墓碑
  （保留策略裁剪同样传播）。远端应用走 `applySyncedHistory` 一次写索引、不
  触发本地变更回调，并让 Provider 重读历史；首次为空的 active 用零值戳，
  避免新设备加入时清掉对端的当前推荐。批次载荷大，不进蜂窝小类别。
  协议自始为 v3（帧带版本与 nonce，载荷是列式二进制；见 ADR-0003 §1）：对端快照直接
  合并，备份只做结构性校验（不是 Molia 备份 / 结构无效才拒绝），都没有按版本号
  的分支。全量合并模型天然幂等，推送裁剪 90 天前墓碑（按真实删除时间）；入站
  推送在 1–2s 窗口内合流成一轮，入站轮只消费收到的快照（不拉取、不推送，防
  两端乒乓与 N 台平方级放大）。一轮的产物是可观察的 `SyncRoundReport`：五态
  结论（`ok / noChanges / noPeers / partial / failed`）+ 每传输明细（含未变跳过
  数）+ 每对端名册 + 本轮变更量；设置页据此呈现结论行、运行状态（近 24 小时
  触发 / 有效传输轮数与流量、当前同步等级 · 网络类型 · 是否省电）与变更语义
  日志，失败行给重试入口；同步何时跑完全由调度器声明式决定，
  首屏不提供「立即同步」主操作，也不导出诊断快照。恢复动作（添加手动对端 /
  失败重试 / 配对成功）是唯一的手动同步入口：`SyncProvider.syncNow` 始终直接
  调用 `SyncEngine.syncNow(trigger: SyncTrigger.manual, antiEntropy: true)`，
  注入调度器时也不经它——手动请求加入与自动轮**同一条**轮次队列，在在途轮次上
  等补跑轮，且是全量比对轮（显式请求允许 anti-entropy，指纹分歧时取全量快照）；
  `null` 只表示同步关闭 / 没有传输（没有一轮真正跑），不表示「已有一轮在跑」；
  调度器只拥有「何时」发起自动轮。手动轮固定「推送 + 全部启用类别」：即使并入
  的是入站只拉轮或蜂窝小类别轮，补跑轮也不会继承它们的 pull-only / 窄范围；
  它真正交付的类别会清掉待发标记，不再让后续自动轮重复外发同一批变更。
  数据变更的订阅与回调钩子由 `SyncTriggerBridge`（`sync_trigger_bridge.dart`）
  唯一持有（资料库 / 统计流、音源、设置写入、脚本、会话、本地封面、AI 推荐
  历史），`dispose` 取消订阅并恢复绑前回调；应用前后台事件由
  `AppLifecycleCoordinator` 统一扇出。设置页只读不可变的 `SyncUiState`、
  只写 `SyncCommands`，`SyncProvider` 不再暴露六个协作者的接口并集。
  记录层的「收集 → 合并 → 登记过滤 → 适配器落地 → 交付登记」由
  `lib/data/sync/sync_record_pipeline.dart` 唯一实现，轮次与完整备份共用同一
  实例；行表适配器（歌单 / 历史 / 统计）只实现 `SyncRecordSource`，指纹缓存 /
  `fresh` 绕过 / 落地后失效收在 `ChangeDetectingAdapter`。
  调度判定集中在纯策略 `SyncSchedulePolicy`（`sync_schedule_policy.dart`：
  等级 / 自动同步许可 / anti-entropy 许可 / 蜂窝类别范围 / 重连资格 / 空闲
  唤醒 / 强制发现），`SyncScheduler`（`sync_scheduler.dart`）只拥有定时器、
  订阅、探针与副作用；轮次与调度共用同一强制发现规则。等级：**活跃**（可见 + 最近
  交互 / 正在播放，变更去抖 4s）/ **空闲**（退避 10→20→40→60 分钟封顶；
  蜂窝下 0 广播 / 组播、无本地变更不发轮次，非蜂窝（Wi-Fi / 以太网 / 桌面）
  唤醒照常探测与拉取）/**后台**（零定时唤醒，退后台尽力推、回前台拉）/
  **省电**（低电量未充电或系统省电模式
  暂停自动，只保留恢复动作的手动触发）；电量经平台通道读取（Android `BatteryChannelHandler` /
  iOS `AppDelegate`），移动数据下默认只同步小类别
  （设置 / 音源 / 凭证 / 歌单与曲目 / 会话）；统计 / 历史 / 自定义封面 /
  AI 推荐历史等大类别留到 Wi-Fi，可在同步页切换为「暂停自动同步」。
  **事件驱动重连**：`DataSaverService.networkEvents` →
  `SyncScheduler.onNetworkChanged`（重置空闲退避 → 1.5s 去抖 →
  `SyncTrigger.network` 强制发现）；回前台隐藏 ≥15s 时重绑 UDP + loopback
  探活 HTTP（失败重绑，再失败置 `start_failed`）；已配对但零对端按
  `5 / 20 / 60 / 180s` 阶梯重连（仅前台、非省电、非蜂窝）；认证通过的对端
  公告经引擎过滤（新设备 / boot 变化 / snap 变化 / head 前进且仍落后）→
  调度器 1s 去抖 + 10s 冷却 → `SyncTrigger.discovery`。传输有两个
  实现、可分别开关：局域网直连（`MSD/1` 二进制公告发现 + 内置 HTTP
  `/molia-sync/v2/*` 数据端点；UDP 只发现、HTTP 是数据与存活通道）与用户自备
  WebDAV（`<remoteDir>/<deviceId>.p2.*.msync` 密文文件，PROPFIND/GET/PUT/MKCOL；
  `.p2` 是硬断代命名空间，旧文件按幽灵文件忽略、不读不删）。打开局域网成功后
  经调度器排一次 `checkNow()`；打开 WebDAV 只在已配置时排 check，未配置时等
  保存配置后再检查（仍受省电 / 移动数据暂停与在途轮次约束，关闭不触发）。
  WebDAV 配置弹层用 `saveWebdavConfig(config, password)` 一次写配置与密码，
  已启用且已配置时立即检查，避免配置与密码之间跑一轮必然失败的轮次。
  局域网发现报文（`MSD/1`：magic / version / type / HMAC / bodyLen + 认证
  body）先按来源限流（20 包/10s，全局 100 包/10s）再验 MAC 再解析；presence
  条目有 10 分钟 TTL（按注入时钟判定），过期条目从 presence 视图、HTTP 候选
  与单播目标中剔除，避免旧记录占用名额或拖慢尝试。单播目标合并测试注入
  `probeTargets`、手动地址、`lanEndpoints`（按 `verifiedAt` 新鲜度）与 presence，
  优先最近听到 / 最近验证的目标，按 deviceId 与归一 IP 字面量 host:port 去重
  （IPv6 文本按字节等价的规范形式比较，zone id 保留），每轮最多 8 个；旧的
  known 端点不会挤掉近期 presence。正常轮只做这 ≤8 个单播，
  在全部预期目标都收到认证响应后立即返回，否则最多等 400ms；冷启动 / 回前台 /
  换网才广播（v4 `255.255.255.255` + `224.0.0.169`、v6
  `ff02::4d4f:4c49`），每收到一个认证响应就重置 250ms 静默窗口，最后一个
  响应后静默即返回（总时长仍受 1.2s 上限约束），零响应等满 1.2s；
  `rediscover` 同理，最多等 800ms。响应匹配只在验 MAC
  通过之后进行：已知目标只按 deviceId 匹配，不回退来源 host；来源 host 回退
  只对无 deviceId 的手动 / 测试目标生效，且一次响应最多标记一个同 host 目标。
  `stop` / 退后台 / 蜂窝 / 换网重绑会立即结束等待，并发 `discover` 以后发起的
  一轮为准；`discover` / `rediscover` 返回 completed / skipped / cancelled，
  读取 discoveryPorts 与发包前等在途 UDP 重绑完成（换网 / 回前台重绑从网络
  刷新前就占屏障，刷新期间新起的 discover 也等刷新 + 重绑结束再发包，stop
  释放屏障），重绑只取消早于本次重绑的等待（更新的 discover 不被排队重绑
  取消）。`LanSyncTransport.pull` 在每次
  await 后与候选循环内检查运行 / 生命周期代次：stop 递增代次并中止在途 pull 的
  HTTP client，退后台取消发现等待并跳过后续候选，取消后不再写 `_peerSnapshotIds`
  或回写端点。
  蜂窝 0 广播、后台 0 定时器。v4 广播 / 组播
  从主 wildcard socket 与每个可路由 IPv4 接口的独立 socket 发出（多网卡 /
  VPN 下不只依赖默认路由），单个接口绑定失败只跳过该接口、主 socket 仍按原
  路径发送；主 socket 实际端口（标准 47825，端口降级时为系统分配）的组播接收
  由主 socket 按接口 join 承担，接口 socket 的临时端口只接收回给该端口的单播，
  不对外；presence 的探测端口以认证报文里的 `probe` 为准。IPv6 由主 socket 按
  接口 join 组播接收，发送仍走默认路由。按接口加组前跳过没有该族可用地址的接口
  （tun / Hyper-V 虚拟网卡、只有 169.254 IPv4 的接口；IPv6 link-local 是 ff02
  组播的正常承载，保留），加组失败按失败集合去重、只在集合变化时记一条 FINE，
  默认接口仍可用。`discovery_silent` 是「曾经听到对端、本轮零应答」的过渡提示，
  只在状态切换时上报一次（成功接触后重新武装）。
  局域网三件套（`LanSyncTransport` / `LanDiscovery` / `LanPairingService`）共享
  一个 **LAN runtime**（`lan_runtime.dart::LanRuntime`）：设备身份、口令与发现
  密钥、权限 / 蜂窝判定、本机地址、已知与手动对端、端点回写、换网事件与 UDP
  端口偏好只声明一次；本机 HTTP / 探测端口由绑定者回填，公告与配对读同一份。
  组合根只构造一个实例，不再把同一组闭包分别传给传输和配对；单测也只替换
  socket binder / 时钟 / 报文流与发送器 / HTTP 客户端这些真正的适配器。
  `lanEndpoints` 只在 MAC + HTTP 解密成功后回写（32 条上限、180 天淘汰、
  移除设备一并清理），广播被隔离时用它单播兜底。
  局域网在移动端有平台准入：Android 17 / API 37 起必须声明并运行时申请
  `ACCESS_LOCAL_NETWORK`（未授予时状态 `permission_denied`；申请只在用户开
  局域网开关 / 点「去授权」时触发，启动与轮次只查状态不弹窗，被拒开关回退
  关闭并给底栏 + 常驻警告行），
  iOS 广播发现需向 Apple 申请 multicast entitlement（未获批时降级手动地址 /
  WebDAV）；发现失败可用手动对端地址簿兜底（单播探测后认领 deviceId 与端点
  端口），本机端点端口持久化避免对端记不住本机。学习路径（广播 / 单播观测）
  只更新身份与端口并把条目提到最前，不动地址集合：同一设备的多条地址本来
  就是合法候选；设备详情里可逐条「更新地址」（身份与已学端口保留）或删除。
  **同步设置页**首屏顺序固定：传输方式（局域网与 WebDAV 两路开关 + 最近一轮
  五态结论）→ 已配对设备名册（含连接状态，空名册给引导）→ 附近设备（一键
  配对）→ 同步内容 / 日志 / 高级设置入口；设备名、设备 id、口令、网络地址
  （一行入口，明细进弹窗：双栈 + 多网卡不铺成列表）、探测端口与直连端点端口、
  地址簿（手动连接 + 未认领候选）在「高级设置」子页
  （`sync_advanced_page.dart`）——底层细节不占首屏，但传输状态必须留在首屏
  （「开关已开而实际没有监听」是排查同步事故的主要来源）。
  同步内容子页只列类别开关，关闭后果在卡片 footer 说明一次；自定义封面
  类别（默认随同步发送）也只在这里出现，外观页不再提供第二份快捷开关。
  同步页每 30 秒只重算一次相对时间（不额外跑轮次）；名册有设备但本轮全部
  未连接、且自动检查未被省电 / 移动数据暂停挡住时，设备卡给「重新检查连接」
  （`checkConnections()` → `SyncTrigger.check`）。设备区连接状态由
  `SyncProvider.peerView`（`lib/providers/sync_peer_view.dart`）一次投影：
  名册行 / footer / 重检条件共用同一份不可变行，页面不再各自循环调用
  `resolveSyncPeerConnection`。手动地址表单的「入簿 → 探测 → 接触」唯一命令是
  `SyncProvider.saveManualPeer`，弹层只把 `SyncManualPeerOutcome` 映射成文案。
  **配对只有一条路径**（`data/sync/pairing/**`）：`MSP/1` 局域网附近设备发现
  （probe / announce，只做候选，不写名册、不触发同步轮次；probe 复用 MSD 的
  广播路径，多网卡也按接口各发一份，重复应答由候选缓存按 deviceId 收敛）→
  点击候选发起 `/molia-sync/v2/pair/*` 请求 → 双方核对 6 位确认码 → 对方接受
  后加入同步组。
  接受 = 加入同步组 = 对方获得本机口令、可解密全部同步数据（含密钥），弹窗
  必须明示；确认码由双方临时公钥 / nonce / requestId 派生，不一致必须拒绝。
  口令只在临时 ECDH（P-256）+ HKDF-SHA256 + AES-256-GCM 密封后传输，AAD
  绑定 requestId / intent / 双方 deviceId；pending TTL 60 秒、上限 8、每来源
  限流，且只在 App 前台 / 局域网传输运行 / 非蜂窝时探测与弹窗。双方口令相同
  用 group proof 直接补端点；都已有不同同步组则返回冲突，不静默换组。
  附近设备扫描在初始 100 / 500 / 1500ms 三波之后，扫描期间复用 sweep 定时器
  按 `scanRefreshInterval`（默认 5 秒）补发新 nonce 的 probe；候选 TTL 仍是
  15 秒，补探只续期不清空。退后台 / 关页 / 停传输立即停，回前台补一次；
  本机探测端口不可用（`advertisedProbePort == 0`）时 `startScan` 收回扫描
  状态、清空候选并返回 false。空态按 `SyncNearbyAvailability`
  分层（开关 / 权限 / 传输未启动 / 移动数据 / 省电 / UDP 两族不可用 / 可用），
  同步页只在可用时启停扫描；权限、传输与发现原因分别指向授权、同步日志与
  手动地址 / WebDAV。**页面级扫描节拍归 `NearbyScanSession`**
  （`lib/providers/nearby_scan_session.dart`）：首帧后起扫、可用性变化与
  LAN false→true 补扫、拒绝立即结算、成功 1.8 秒后结算、销毁停扫都在会话里；
  `startScan` 的异步结果带代次守卫，设置页只渲染 scanning / settled 并转发
  「重新查找」，不再自己持结算定时器。
  `LanPairingService`（`lan_pairing_service.dart`）负责协议与 pending 状态机，
  `PairingCrypto`（`pairing_crypto.dart`）负责密封与确认码，候选 / 请求模型在
  `domain/models/sync_nearby_pairing.dart`。**旧配对码（`molia-pair:*`）/
  二维码 / 粘贴 / 扫码已删除**，不识别、不迁移、不兼容；自动发现失败时只手填
  地址，向该地址单播 `MSP` 探测后走同一配对流程（手动地址不携带口令）。
  **没有独立总开关：传输开关就是总闸**，任一开启即启用同步，两路都关 =
  引擎轮次 / 入站接收 / 调度器一并停摆（新 key `sync_state_v2` 缺失即全新
  安装：旧状态不读，升级后 transports 为空、同步保持关闭，需重新开启并
  配对）。设备身份 `deviceId` 独立持久化在 `sync_device_id_v2`（只走 prefs
  小键，启动路径不碰凭据库），`sync_state_v2` 损坏时从小键恢复旧身份而不是
  重新生成（否则重启 / 换 IP 后对端会多出一台新设备）。口令在用户真正开启
  传输 / 配对时按需生成（信任根），首次开启同步不弹口令窗（附近设备配对确认
  后由协议交给对端）。**首次连通
  双方各弹一次提示**：某设备第一次真正交换过数据（`lastPullAt` /
  `lastPushAt`，入站推送同样计）时引擎发一次性事件（`peerConnectedNotices`，
  已提示的 deviceId 持久化在 `notifiedPeers`，重启不重发；设备从本机移除时
  标记随之清掉），应用壳订阅后弹「已与『设备』连通」。**移除设备只清本机名册
  与地址簿条目，不撤销授权**：对方仍持有口令并在线时会重新出现；真正撤销需
  更换口令。**本机地址**（`LocalEndpointsService`：IPv4 + 全局 / ULA IPv6，
  排除回环 / link-local / zone，私网优先排序；过滤判定
  `isRoutablePeerAddress` 与服务 / 传输共用）是地址列表、附近设备探测与探测
  `addrs` 候选的同一口径。
  主库 schema（drift，`schemaVersion = 6`，一次性 fresh 基线，库文件
  `molia_database_v2.sqlite`；旧 `molia_database.sqlite` 保留但不读、不迁移；
  `drift_schemas/molia/` 只保留当前 v6 快照，不保留增量迁移链；版本不一致的旧库
  打开时按当前基线重建）含播放会话两表
  （`playback_session_payloads` / `playback_session_cursors`）、
  设备本地缓存索引 `local_cache_index`（只存本机确认写完的音频缓存曲目展示
  元数据，不参与同步 / 同步日志 / 全库最大戳扫描；成员判定不再自己扫目录）、
  设备本地缓存目录 `cache_entries`（各缓存分区实际落盘条目的物理目录：
  分区 / 文件名 / 字节 / `ready|writing` / 时间戳 / 可选曲目身份；同样不参与
  同步、同步日志、备份与全库最大戳扫描）、
  设备本地下载任务意图 `download_tasks`（曲目自包含快照含 raw/payload /
  种类 / 音质 / 分项开关 / 状态，`key` 主键；不保存签名直链与字节偏移，
  不参与同步 / 备份 / 同步日志 / 全库最大戳扫描）、
  `playlists.syncId` / 行级
  `versionPhysical + versionCounter + deviceId` / `sync_tombstones`（版本三列 +
  真实删除时间）/ `sync_known`（已知版本登记）/ `play_events`（syncKey +
  版本列，`originDeviceId` 兼作设备列）；设置同步用「登记哈希」做变化检测，
  不改造散落的 SharedPreferences 写入方。播放历史删除（含清空）传播墓碑，
  「删除 vs 播放」按真实时间判定；上次播放会话按 `savedAt` 内容时间变化取新戳
  （记录必须带有效 `savedAt`，缺失 / 无效按损坏载荷跳过；本地停止不回传删除），
  应用后经
  `PlaybackProvider.reloadRestoredSessionFromStore` 重载恢复态。**完整备份**
  （设置 › 数据与同步 › 备份与恢复的导出/导入）是独立模块（`sync_backup.dart` 的
  `SyncBackup.exportBackupJson` / `importBackupJson`）：复用同一 envelope、
  适配器、版本戳与 **Sync record pipeline**（`SyncEngine.recordPipeline`，
  与一轮同步同一实例），但不构造轮次也不经传输；默认导出全部类别与凭证
  （换机状态一致，备份文件为明文 JSON，调用方负责保管），备份只做结构校验
  （kind / 内层 envelope，不按协议版本判定）。数据变更经
  **Sync trigger bridge** 收进调度器；生命周期回调由
  `AppLifecycleCoordinator` 统一扇出；远端设置应用后的重载由
  `SettingsRegistry.reloadApplied`（`SettingsSyncSurface`）触发。设置入口
  `settings_page.dart` → `sync_settings_page.dart`。
- **对端增量协议**：`lib/data/sync/peer_journal_protocol.dart` 是游标 / 窗口 /
  分块规则的唯一实现——`chooseJournalServeMode`（游标落后 / 超前转全量）、
  `consumeJournalDelta`（游标 -1 夹到 0、只接受连续 seq、空窗口不算截断、缺口 /
  截断要求 bootstrap）、`selectJournalChunks`（WebDAV 分块衔接）与
  `PeerJournalNames`（协议文件名）；引擎、局域网 / WebDAV 传输与
  `test/support/sync_network.dart` 共用同一份语义，边界条件只维护一处。
- **渠道选择**：`lib/providers/channel_selection.dart` 的 `ChannelSelection` 是全局
  唯一的渠道状态（持久化 `kDiscoverChannelKey`，`kSearchSourceFilter` / 来源 chips
  已删除，见 ADR-0019）；`DiscoverProvider.channelKey` 与
  `SearchProvider.activeSourceKey` 都读同一实例，组合根不再在发现 → 搜索之间
  手工同步。资料页与 Ctrl+F 共用 `lib/widgets/channel_picker.dart` 的
  `ChannelPicker`，两者只调 `ChannelSelection.select`；停用 / 删除
  后的回退规则在模块 `ensureValid`，触发时机仍属于资料页：渠道缺失且音源就绪时
  post-frame 调用一次（有效 key 列表为空——音源未初始化 / 脚本激活中——不回退）。
  模块不订阅音源状态，搜索侧也不会因来源消失自动改搜其它渠道。顶部渠道选择在
  所有 tab（含搜索）左侧常显；当前渠道不支持搜索时隐藏搜索 tab，Ctrl+F 仍可打开
  并显示「当前渠道不支持搜索」空态。
- **搜索会话**：`lib/providers/search_session.dart` 的 `SearchSession` 是关键词 /
  当前类型 / 三类结果控制器 / 防抖与重启策略 / 渠道反应的唯一策略点；
  `SearchProvider` 只是薄委托 + 播放出口。`SearchInputBinding` 把会话关键词绑到
  宿主 `TextEditingController`（资料库 tab 与 Ctrl+F 共享同一会话），
  `SearchProjection` / `SearchPreviewSession` 提供一次取齐的结果 / 预览 / 空态与
  键盘高亮；`SourceCapabilities.searchKinds` 是能力位 → 搜索类型的唯一映射。
- **搜索辅助**：`lib/domain/search/search_assist.dart` 是纯建议 / 纠错排序，
  `SearchAssistController` 拥有焦点、建议高亮、显式选择后的退出态与可见性，
  `SearchAssistPanel` 是 Ctrl+F 与资料库搜索 tab 共用的唯一呈现模块。面板
  外层包输入框同组 `TextFieldTapRegion`，指针点击热搜 / 建议不会先触发输入框
  `onTapOutside` 失焦，点击页面其它区域仍照常失焦收起；选中热搜 / 建议 / 纠错
  走 `SearchProvider.submitSearch` 唯一显式提交路径并立即退出辅助态，不依赖
  失焦副作用、也不在等待结果期间短暂闪现所选词的建议。热搜块原地出现 / 退场
  用显式 `AnimationController` 做高度展开收起 + 淡入 / 轻微位移（`effectDurationOf`
  减弱动效零时长硬切）；退场保留最后内容、`IgnorePointer` + `ExcludeSemantics`
  且离场触发 `TextFieldTapRegion`，动画结束再移除并通知遮罩宿主回落结果面，
  换成建议 / 结果保持即时；无内容时不在遮罩下方保留零高度面板。
  不保存搜索历史：空词聚焦只显示发现页缓存的热搜芯片，输入时从同一份热搜词
  生成建议。`kShowHotSearches`（设置 › 通用，默认开，跟人走，纳入设置注册表 /
  同步 / 备份，启动期经 `SettingsModule` 挂载重载）关闭后完整停用热搜：不请求
  接口、不显示热搜块、不用热词生成建议与零结果纠错，普通搜索不受影响；偏好
  读完前不发热搜请求，读完按开关决定是否补发挂起加载，搜索页打开时切换即时
  收起 / 重载。热搜词只读发现页缓存，聚焦与输入不发网络请求；建议 ≤6 条，
  零结果纠错只在单曲搜索成功且无结果时给出一个候选，不自动改写输入。
- **发现页布局**：`lib/widgets/discover_layout.dart` 集中 gutter / 内容宽度 /
  网格断点。搜索、热榜、歌单三个 tab 共用
  `ResponsivePageType.browse` 的页边距（compact 12 / 手机 16 / 平板桌面 24），
  内容栏**全宽自适应**（资料页 `ResponsivePageContainer` 传
  `maxWidth: double.infinity`，不再有 960 / 1600 上限），手机 / 桌面都铺满
  可用内容宽。顶部工具行保持单行：渠道下拉在左（字段宽度按最长启用渠道名
  实测，上限 = 行宽 − 可见 tab 数 × `discoverTabSlotMinWidth` − 间距），
  tab 在右；触摸端 tab 只留图标（文案走语义名），桌面与触摸端都用
  `M3ETabsAlignment.fill` 等分铺满渠道下拉后的剩余宽度。弹层宽度跟随字段
  宽度，未选中 item 不再为右侧打勾预留固定槽位（只有选中行显示勾），因此
  内置平台名（4 字）在手机弹层里能完整显示；超长脚本名仍单行省略。渠道很多
  时下拉框提供搜索过滤。歌单内容宽
  < 600 用 56dp 封面紧凑列表，≥ 600 切封面网格：列数按含列距的
  `floor((内容宽 + 12) / (200 + 12))` 计算（夹在 2–6），全宽后最多 6 列；
  间距 12，方形封面 = 卡片宽 − 16，标题最多 2 行 / 副标题
  1 行，卡片高度按 `row_extent` 的行高测量（覆盖 1.3× / 1.5×）。
  歌单搜索栏尾部空输入时是「打开歌单」，有文本换成清除键；标签行首 chip
  展示当前筛选（点 X 清空、点本体打开分类弹层），热门标签横向滚动（chip
  高度仍由 M3EChip 主题决定），空分类不渲染标题、没有任何标签时整行隐藏。
  热榜用 `M3ECard`
  磁贴网格（手机 2 列，宽屏 `floor((内容宽 + 12) / (240 + 12))` 夹在 2–6，
  全宽后最多 6 列），磁贴左侧是 56dp 榜单封面（平台轻量封面优先、失败用
  首曲封面 / 平台色占位），全部榜单直接展示、不伪造排名数字。榜单详情页
  复用同一份封面缓存；封面未就绪不阻塞曲目首屏。搜索 tab 空态使用共享
  `EmptyState`，AI 推歌轮播的 gutter 与内容栏同源。
- **内置发现**：`lib/sources/builtin/discover_source.dart` 的渠道与能力位从
  各渠道自述的 `discover` 字段派生（七渠道同一份 `SongChannels` 注册表）。B 站
  （`bili_discover.dart`）只有音乐榜（`bili__music_3d` / bangid `3:3`）+ 热搜 +
  收藏夹详情：`supportsPlaylists` / `supportsPlaylistSearch` 恒为 false（UI 隐藏
  歌单 tab），`playlistDetail` 接受收藏夹链接 / ID 并按 `media_count` 拉全。
  汽水（`qs_discover.dart`）只有推荐歌单 / 分类 / 歌单搜索与详情：没有匿名榜单
  目录与热搜词（`leaderboards` 为空、`supportsHotSearch` 为 false）。
- **Mapping**：`track_mapper`（`SourceTrack` ↔ `Track`，payload 同一引用往返）。
- **内置平台**：搜索/发现/评论/取词/取图共用一个 `BuiltinTransport`
  （`lib/sources/builtin/builtin_transport.dart`）——统一请求头/超时、响应级重试
  （`retryIf`）与结果缓存（`transport.cached`，single-flight + LRU + TTL 5min）。
  传输实例由组合根构造并注入 `SourceManager`，再随渠道适配器 / 发现 / 歌词来源
  下传（适配器首参即 `BuiltinTransport`）；测试各自构造实例，不再改写进程级静态
  变量。平台适配器只保留 URL 构造与解析，不再各自持有 `RequestCache`。取词 / 取图适配器登记在各渠道自述里，
  派发（`builtin_lyric_dispatch.dart` /
  `builtin_pic_dispatch.dart`）只查表 + 结果缓存，不再维护平台 switch；渠道偏好
  （音质 / 顺序 / 停用）在 `lib/sources/source_preferences.dart`，
  `SourceManager` 同名方法为其委托。
- **渠道声明（song channel）**：`lib/sources/builtin/channel/` 下每个渠道一个
  `{key}_channel.dart`，**渠道自己声明**身份（key / 展示名）与能力实现（搜索 /
  原生取链 / 歌词搜索 / 原生取词 / 原生取图 / 评论 / 专辑 / 歌手 / 发现）；
  `channels.dart` 的 `SongChannels` 只按规范顺序聚合（`tx → wy → kg → kw → mg →
  qs → bili`），能力位由「适配器是否存在」推导，UI 只消费派生结果、不认平台 key。
  曲目页地址与专辑 id 也由渠道声明（`pageUrl` / `albumId`），`track_mapper`
  不再维护按 key 的 switch。新增渠道 = 一个声明文件 + `all` 里一行，
  facade / 派发 / 发现注册表 / 映射层都不再改。
  B 站只声明搜索 / 原生取链 / 评论 / 歌手 / 发现（无专辑、无按歌词搜歌）；
  汽水音乐（`qs`）声明搜索 / 取词 / 取图 / 评论 / 专辑 / 歌手 / 发现，**取链由
  LX 脚本提供**（匿名接口只给会员曲目的 30 秒试听流），没有按歌词搜歌、榜单目录
  与热搜词。
- **音源画像**：`lib/sources/source_profiles.dart` 的 `SourceProfiles.build` 把
  注册表 × 激活脚本 × any-listen × 渠道偏好合成每个 key 一份不可变
  `SourceProfile`（身份 / 启用 / 可发现 / `SourceCapabilities`），
  `channels` / `searchable` / `forKey` 是一轮快照。`SourceManager` 的渠道、能力位
  与搜索 / 评论 / 专辑 / 歌手 / 歌词搜索路由，`SourceRegistryImpl` 与
  `SourcesProvider` 读同一份，不再各自推导「能不能」。搜索能力 = 搜索适配器存在
  且（原生取链或脚本可取链）；歌词 / 封面 = 注册表适配器或脚本 action；停用项
  仍进 `channels` 但不进 `searchable`；内置 key 的脚本声明只补能力，不生成第二个
  同名 LX 源。
- **B 站音源（bili）**：`bili_api.dart` 是匿名会话唯一入口（buvid3/4 + WBI
  mixinKey，1 小时缓存 + single-flight）；`bili_client.dart` 收请求生命周期
  （WBI 签名 / 匿名 vs 会话头 / 业务码口径 / 风控刷新；搜索与 UP 搜索按
  ADR-0014 任何失败刷新一次）。`bili_search` /
  `bili_play` / `bili_lyric` / `bili_comment` / `bili_artist` / `bili_ranking` /
  `bili_favorites` / `bili_discover` 分别覆盖全站视频搜索、原生取链（dash 192k/128k/64k
  + `durl` 回退）、CC/AI 字幕歌词、游标评论、UP 主页、音乐榜 / 热搜与公开收藏夹导入。
  取链返回 `PlayableStream(headers: UA + Referer, expiresIn: deadline)`；
  收藏夹按 `media_count` 拉全（上限 50 页 / 1000 条）。可选 B 站扫码登录
  （`BiliAccountService` + `BiliSession`）只为字幕提供账号 Cookie：字幕走
  `accountSession`（buvid + WBI + Cookie）/ `account` 回退，播放、搜索、评论、
  字幕 CDN 继续匿名；凭据是凭证类别设置键，默认随同步与完整备份。`BiliSession`
  是 Cookie / 账号 / 就绪 Future 的唯一持有者（账号服务只保留 UI 状态；同步到达
  凭据只更新本地会话与字幕联动，账号资料等打开账号页再拉取），
  `BiliClient` / `BiliLyric` 接受注入会话；账号请求与字幕取词都在读取 Cookie
  前 await `ready`，过期标记由会话持有。凭据存本机凭据库（明文 SQLite），
  启动时读取；读取失败按匿名会话降级，不阻断播放。决策与边界见
  ADR-0014 / ADR-0016。
- **内置尝试循环 / 发现执行器**：`builtin_transport.dart::runBuiltinAttempts` 是
  「`attempt` 返回 null 即重试、异常直接上抛、耗尽抛 `StateError`」的唯一循环，
  `cachedRetry` 与无缓存的发现端点共用；`BuiltinRetryBudget` 集中命名
  `discover` / `leaderboard` / `wyLeaderboard` 预算，平台文件不再各写 3/4/6。
  `discover_runner.dart::runDiscoverCall` 是发现端点的唯一执行入口：`DiscoverCall`
  描述缓存键 / 预算 / 请求 / 无效判定 / 解析（或多步尝试），有 key 走
  `cachedRetry`、无 key 走共享尝试循环；平台文件只保留 URL / 参数 / parser。
- **Source 路由**：`lib/sources/source_routing.dart::SourceRouting` 是「key × 能力
  → 实现者」的唯一决策点。输入只有 `SourceProfile`（由渠道自述 + 脚本声明 +
  any-listen 可用性合成）与激活脚本声明；输出 `BuiltinSourceRoute` /
  `ScriptSourceRoute` / `AnyListenSourceRoute` / `UnavailableSourceRoute`。歌词 /
  封面允许「脚本优先 + 渠道原生回退」两条路线，其余能力单路线。
  `lib/sources/source_route_executor.dart::SourceRouteExecutor` 只按路线类型执行
  搜索 / 取链 / 歌词 / 封面 / 评论 / 专辑 / 歌手 / 歌词搜索，不写
  `sourceKey == any_listen`、`SongChannels.isSupported` 或脚本 action 分支；
  `SourceManager` 只保留脚本仓库 / 引擎 / 偏好 / any-listen 配置的生命周期与
  画像 facade，能力方法逐条委托执行器。能力位与路线同源，新增渠道只需改自己的
  声明文件。
- **内置检索 runner**：`lib/sources/builtin/builtin_search_runner.dart` 是五个
  音乐平台搜索的执行骨架（`runBuiltinSearch`）：重试预算、分页推断与失败归一
  各写一次；平台变体面（请求方式/URL/body、响应级重试判定、业务码判定、列表
  路径与解析）收进 `BuiltinSearchCall`，各平台文件只剩字面量与 parser。B 站
  搜索走 **Bili client**（会话 / WBI 与 ADR-0014 的 any-failure 刷新），结果仍
  走 `SourceSearchResult` 的 empty / failed 分界：**平台返回空** → 正常结果
  （`tracks` 为空、`failure` 空）；**业务拒绝 / 传输失败** → `SourceSearchResult.failed`
  （`SourceSearchResult.failure`，不抛异常；UI 收口前只读 `tracks`）。内置平台
  「可搜索」的判定唯一来源是 **Source profile**（channels 候选、能力位与搜索路由
  共用）。
- **内置歌手 / 歌词检索**：歌手（`builtin/artist_source.dart` + `*_artist.dart`，
  含 B 站 UP：`bili_artist.dart`）与按歌词搜歌
  （`builtin/lyric_search.dart` + `*_lyric_search.dart`；B 站没有该能力）与专辑同构——
  平台适配器只留 URL / 签名与 parser，解析直接产出领域模型；失败语义为
  **业务拒绝抛 `SourceFailure`**（`builtinPlatformFailure`，与 `SourceSearchResult.failed`
  的「静默空结果」区分），在 `SourceManager` / data 层边界归一化。
  歌手 id 与曲目 payload 同体系：解析时把 `_artists`（项目内部字段）写进 raw，
  `track_mapper` 填 `Track.artists[].id`，UI 只读领域模型即可跳歌手页。
  平台降级（写进各实现注释）：kg 歌手搜索无分页、tx 歌手歌曲单页、
  mg 歌手详情无简介、kw 歌词搜索为模糊匹配、mg 歌词排序偏翻唱；
  B 站空间投稿风控（`-352` / 空 `vlist` + `count>0`）回退全站视频搜索并按 mid 过滤。
- **资料库写入**：`LibraryProvider` 是收藏 / 历史 / 列表写入的唯一入口。收藏唯一
  入口 `toggleFavoriteTrack(Track)`（播放页经它写入，不再直连 `LibraryRepository`）；
  批量操作用 `PlaylistTrack` 规范形状：`PlaylistTrack.fromTrack` /
  `PlayHistoryEntry.fromTrack` 是领域曲目 → 列表 / 历史行的唯一字段策略，
  `PlaylistTrack.fromHistoryEntry` 只负责历史条目 → 列表行；
  「加入列表」流程唯一实现在 `lib/widgets/add_to_library.dart`（收藏页与发现页共用）；
  列表曲目读取经 `playlistTracksView` + `ensurePlaylistTracks`（页面不探测缓存内部）。
- **曲目交接**：`lib/widgets/track_handoff.dart` 是「把一组曲目交给播放 / 资料库」
  的唯一编排；页面只提供曲目与上下文名。空列表 no-op、洗牌先落模式、起播下标
  夹取、上下文名归一、批量 `addedAt` 都在这里；批量加入列表经
  `PlaylistTrack.fromTrack`（单条换源写回也走同一工厂），加入列表仍复用
  `add_to_library.dart` 的目标选择流程。发现详情页
  的 `DiscoverTrack` 经 `DiscoverProvider.domainTracksOf` 归一为领域曲目后走同一
  交接，不再维护 `playTracks` 的第二套洗牌 / 触感 / 起播口径。
- **分页曲目集合**：`lib/widgets/paged_track_collection.dart` 是专辑 / 歌手 / 发现
  详情页的分页曲目骨架。`PagedTrackCollection<T,R>` 在 `PagedListController` 上
  捕获同页实体：取页返回携带实体的 `PagedResult` 子类型，实体只在控制器的
  **Accepted page callback（已接受页回调）** 中更新（过期 / 失败 / reset / dispose
  不回调），`reset` 同时清空实体；过期判定只留在控制器一处，集合不再自维护
  代际计数器。`PagedTrackCollectionBody<R>` 收口 loading / 首屏失败 / 空态 /
  列表 / 页脚 / 可选钉住表头 / 表格档行高；页面只保留头部、行与播放动作。
- **换源**：`SourceSwapProvider`（`lib/providers/source_swap_provider.dart`）是
  跨音源搜索 + 原位替换的唯一状态机：按种子曲目「歌名 + 歌手」在可搜索音源
  并行检索（**保留种子源**，种子曲目自身按 URI 排除——同一渠道可能有其它版本 /
  投稿；B 站曲目的 artists 是 UP 主、不当歌手关键词）；关键词与候选来源由
  `SwapQueryPlanner`（`lib/services/source_swap/swap_query_planner.dart`）统一
  规划，手动换源、自动换源与封面补取共用；
  `CatalogService.search` 复用 5min 缓存；逐源就绪即填充，单源失败进
  `failedSourceKeys` / `failedSourceNames` 可重试）。搜索协议本身
  （查询代际 / 逐源状态 / 失败重试 / 选中失效 / 通知合并）唯一实现在
  `lib/providers/source_fan_out.dart` 的 **Source fan-out session**：
  换源与歌词手动换源各自只提供 `FanOutSource` / `FanOutRun` 适配器并叠加
  展示口径（搜索页是单渠道，另走 **Search results module**）。
  载体是统一的「换源」页
  （`lib/pages/source_swap_page.dart`：页面级曲目条（封面 40 + 歌名 + 歌手 ·
  当前来源）+ 歌词 / 音频两个 tab；两个 tab 共用
  `lib/widgets/source_swap/source_swap_chrome.dart` 的搜索栏 / 来源 chips /
  状态条 / 分组标题 / 底部操作条。搜索栏两边都可编辑，默认关键词仍由
  `SwapQueryPlanner.keywordFor` 生成，提交或清空时重搜；进入歌词 tab 不自动聚焦、
  不全选，光标停在预填关键词末尾（搜索仍自动发起）。来源固定为「全部 + 所有
  已启用来源」，chips 单行横向滚动、默认全部；歌词来源顺序跟随渠道管理的
  `orderedChannelKeys`（已知渠道按表、未知渠道随后、LRCLIB 等非渠道来源固定在
  最后）。按来源分组（小节标题）展示，切单源只平铺该组；歌词每源抓 10 条，
  「全部」每组只预览前 3 条，超出时标题右侧「查看全部」一键切到该来源查看完整
  10 条。组内最佳匹配（歌名 / 歌手 / 专辑 / 时长）排第一，「全部」模式只标记
  一个全局最佳，单源模式只标记该来源最佳。来源筛选由各自会话持有（音频
  `SourceSwapProvider` / 歌词 `LyricsSourceSearchSession` 的 `activeSourceKey`，
  空串 = 全部），视图只渲染并转发 `selectSource`，切 tab / 重建不丢筛选。列表行
  统一走 `TrackRow`（歌词结果无封面时用 `placeholderIcon` 占前导槽，命中时长
  显示在行尾），不再用 `M3EListItem`。两个 tab 都带
  `AutomaticKeepAliveClientMixin`：PageView 会销毁离屏页，不保活会清掉音频
  会话 / 歌词搜索结果。切 tab 统一收起键盘。无来源时只保留空态与下一步提示，
  搜索栏、来源 chips 与底部操作条一起隐藏；关键词为空时保留搜索栏、隐藏 chips
  与底部操作条。歌词侧当前筛选无可见结果时保留搜索栏 / chips 与空态、只隐藏
  底部操作条；音频侧保留既有「已选中项仍可确认」的行为。歌词底部操作条只在
  当前筛选有可见结果时出现，确认按钮只在选中行当前可见时可用（选中项跨筛选
  保留，不可见时预览与确认一起隐藏 / 禁用，切回恢复），选中状态由列表行勾选
  反馈。写入 / 取词期间锁住搜索、筛选与候选点击，避免异步结果与界面选中项
  错位。来源标签只从 `searchableSources` 解析；停用 / 非搜索脚本不在其中时
  `lyricsProviderLabel` 回退源 key（已知限制）。
  歌词侧为 `LyricsSourceSearchView` + `LyricsSourceSearchSession`（按来源策略
  叠加不可用原因 / 最佳匹配 / 预览 / 取词写缓存，逐源搜索 / 查询代际 / 失败重试 /
  选中态委托同一个 **Source fan-out session**，视图只渲染与提示）：来源筛选
  也由会话的 `activeSourceKey` 持有（空串 = 全部，跨搜索 / 选中保留），视图只
  读筛选并转发 `selectSource`；点结果自动拉取该结果的前 3 行歌词预览（LRC 走
  `parseLyrics`，纯文本按行过滤空行与 `[ti:]` 等元数据），状态分 loading /
  ready / empty / failed 且失败可重试；预览按 provider + songId 缓存，快速连续
  点选按请求代际丢弃旧结果，面板固定在列表与底栏之间且只在选中行可见时显示。
  确认「使用此歌词」优先复用已完成的预览 payload，预览在途则等待，预览失败 /
  为空时重新取词一次；点结果只选中，底部「使用此歌词」才写 `saveManual` + pop；
  音频侧为
  `SourceSwapView`：点候选即试听，底部确认换源；
  入口：歌曲信息页「换源」
  默认音频 tab、歌词页 FAB menu「换歌词」默认歌词 tab、收藏页合集（收藏 / 历史 /
  自建列表）行动作（触摸端 ⋮ / 桌面右键菜单）默认音频 tab。音频 tab 点候选
  即试听（单曲「换源试听」上下文）、
  确认后经 `LibraryProvider.replacePlaylistTrack` / `replaceHistoryEntry` 原位
  替换（仓库事务保 `sortOrder`/`addedAt`/`playedAt`，历史同步日志也用旧行
  `playedAt`；目标键已存在先确认去重），
  并经 `PlaybackProvider.replaceQueueTrack` 让队列中同 id 曲目跟随换源（新增
  `PlaybackFacade.replaceQueueTrack` 端口；命中当前曲目重新取链从头播放，
  冷启动恢复会话同步替换并落盘）。
  **歌词 tab**：来源来自 `LyricsSourceRegistry`
  （`lib/services/lyrics/lyrics_source_registry.dart`，由组合根注入共享
  `BuiltinTransport`）——五个音乐平台 + LRCLIB
  参与自动名字回退；`SongChannels` 中同时声明 `search` + `lyric` 的渠道自动获得
  通用 `BuiltinLyricProvider`（当前为 B 站 CC/AI 字幕与汽水），新增渠道无需改
  UI。B 站字幕需登录：未登录时该来源不发搜索请求，登录提示挂在 B 站分组标题
  右侧（单源筛选到 B 站且无结果时放进空态提示）；且只进手动换源，不参与自动
  回退。停用渠道从其歌词来源中隐藏（LRCLIB 不是渠道，不受影响）。
  **自动换源**：播放失败先原地重取（保留进度），仍失败再整首重试；之后组合根注入的
  `AutoSourceSwapService.findMatch`
  用 `lib/services/song_match.dart`（LX `findMusic` 判定的唯一实现，与歌词搜索
  回退共用）**严格匹配**（时长 ±5s、版本词一致）跨源找回并静默替换队列曲目
  （经 `PlaybackSessionCoordinator.replaceQueueTrack` 命令：live 转发 facade 并
  返回前提交会话，恢复态 / 未命中 no-op，provider 不直写 facade）；
  provenance（每个曲目的已尝试来源）保证级联每源至多一次、有界；
  开关 `SourceSwapSettings`（`source_swap_auto_enabled`，默认开）在设置 › 音源与在线服务。

### 听歌统计（listening statistics）

- **口径唯一**：`PlayStatisticsLimits.qualifiedThresholdMs` / `isQualified`
  （`listenedMs ≥ min(30s, 50% × 时长)`）是「有效播放」的唯一实现；SQL 谓词
  （查询实现内的 `_qualifiedPredicate`）与 AI 跳过判定都从它派生，SQL↔Dart
  一致性由 `test/statistics_test.dart` 用同一批 fixture 行对照
  （曾经 SQL / Dart / AI 三份手写，奇数时长上 AI 还差 1ms）；
- **范围值类型**：`PlayStatisticsRange` + `startOf(now)` / `sinceMs(now)`
  （领域扩展）是范围 → 时间窗口的唯一映射；provider 用一次加载的
  `ListeningStatisticsWindow`（范围 + 唯一 `now`）固定查询起点与热力图高亮，
  再由 `ListeningStatisticsView` 统一提供日历值、7×24 矩阵、首播事实
  （`firstPlayedAt` / `firstDay`）、年度入口与海报输入；导出文件名与载荷
  `exportedAt` 也取已接受窗口的 `now`，失败 / 过期加载不推进窗口、不换时钟；
- **曲目内容表**：`play_events` 只存事件字段 + `trackId`；元数据与载荷
  （gzip BLOB，解码只接受 gzip）在 `play_tracks` 每曲一行，写入按「内容时间取新」（旧事件不顶
  新内容），读取（`topTracks` / `dayEvents` / `listEventsForExport` / 同步导出）
  一律 join 补齐；载荷另有字节预算（`maxRetainedPayloadBytes`），超出按最近
  播放保留、其余清 `raw`（点播回退重新解析）；
- **一次快照**：`PlayStatisticsRepository.snapshot(since:)` 并发取回
  `ListeningStatisticsSnapshot`（汇总 / 榜单 / 日历 / 作息热力图 / 来源分布）；
  provider 将它与 `ListeningStatisticsWindow` 一并投影成
  `ListeningStatisticsView`，统计页只渲染该视图。
- **同步存储**：`StatisticsSyncStore`
  （`lib/domain/ports/statistics_sync_store.dart` +
  `lib/data/sync/statistics_sync_store.dart`）以类型化 `StatisticsSyncEvent`
  出 / 入，拥有导出缓存与廉价指纹、本地下载曲目过滤
  与按 `syncKey` 合并；写面 `StatisticsSyncWriter` 负责事件行创建
  （`startEvent`，含 `syncKey` / 来源设备）与收尾取号 / 日志 / 导出缓存维护。
  `StatisticsSyncAdapter` 只做类型化事件 ↔ `SyncRecord` 的映射，
  `PlayStatisticsRepository` 只依赖 writer，不再 import 同步 wire 模型或自己
  拼同步列（列名 / 版本列 / 增量日志形状都收在 store）。

### 听歌同步（scrobble）

- **纯规则**：`lib/domain/scrobble/scrobble_rules.dart` 决定「发不发、发什么」——标题 / 歌手非空且
  时长 ≥ 30s 才可上报；阈值 = min(50% × 时长, 4 分钟)；会话只由曲目开始播放建立，暂停 / 恢复 /
  向后拖动不重置或新建会话，因此同一遍播放最多一条 scrobble；
- **观察者服务**：`lib/services/scrobble/scrobble_service.dart` 只消费播放快照与 position，永不阻塞
  播放；每服务同时最多一个在途请求，失败交给发件箱；
- **协议适配器**：`lib/domain/ports/scrobble_sink.dart` + `listenbrainz_sink.dart` / `lastfm_sink.dart`
  只负责发送与结论，不读写设置、不重试、不排队；`scrobble_http.dart` 统一超时与错误归一；
- **发件箱**：`lib/services/scrobble/scrobble_outbox.dart` 按服务隔离、有界、持久，只存事件与重试
  状态（不存令牌），429 优先 `Retry-After`；进程被杀时最多重发一条；
- **开关与凭证**：`scrobble_preferences.dart` 把总开关 / 单服务开关 / 同意版本 / 账号留在
  设备本地 `DeviceSettings`（不登记同步）；`kListenBrainzToken` / `kLastFmSessionKey` 是凭据键（生产落本机凭据库），
  随凭证同步（ADR-0016）；断开连接清空该服务凭证与队列；
- **组合根与入口**：`lib/app/bootstrap/scrobble_stack.dart` 只做纯构造；
  服务在首帧后 `init()`（幂等），页面打开时再补一次；凭据存本机凭据库。
  `SettingsModule` 挂两个凭证键并在远端应用后重读；设置 › 数据与同步的
  「听歌记录」页（`lib/pages/listening_sync_page.dart`）负责同意、连接与断开。

### 资料库（library）

`lib/domain/ports/library_store.dart`（UI 面）与 `library_sync_store.dart`
（同步面）是两条 seam：同一个实现类（`lib/data/library_repository.dart`）
兼两者，组合根分别注入。

- **写入网关**：`lib/data/library_write_engine.dart` 拥有本地写入的五步仪式
  （发号 → 写行 → journal 记录 → 墓碑 → 变更事件），仓库的公开写方法只做委托
  ——漏步（漏号 / 漏日志 / 漏墓碑 / 漏通知）在结构上不再可能；同步面应用远端
  记录不走仪式（版本由远端给、不发号、不追 journal），只复用网关的墓碑行形状
  与 syncId 补齐原语；
- **UI 面**：领域意图（历史 / 列表 / 曲目 / 收藏 / 导入）+ 类型化变更事件
  （`LibraryChange`，类型即失效范围）；`sortOrder`、墓碑、保留行名
  `__favorites__` 等存储形状不出实现（收藏是 `PlaylistInfo.isFavorites`）；
- **同步面**：类型化记录出 / 入（`PlaylistSyncRecord` /
  `PlaylistTrackSyncRecord` / `PlayHistorySyncRecord` / `SyncTombstoneRecord`）；
  同步适配器不再逐字段读列名，记录形状（含 JSON 键）由 record 类承担；
- **测试假实现**只实现 UI 面窄 port（不再继承真类）：新方法不会静默走真实 SQL。
- **收藏页合集状态**：`CollectionSession`（`lib/providers/collection_session.dart`）
  拥有「当前合集」的恢复 / 校准 / 模式 / 按行 key 的多选 / 加载组合 / 滚动键
  激活与切换持久化；`LocalSongsCollection`
  （`lib/providers/local_songs_collection.dart`）拥有本地歌曲的缓存完成索引 ×
  下载 / 导入 × 完整音频缓存联结、下载优先去重、输入签名、在途令牌 / 过期
  丢弃与加载态 · 弹层计数；`CollectionPresenter`（`lib/providers/collection_presenter.dart`）
  拥有合集身份（kind / 落库 id / 展示名 / 合集键）、可见行投影（过滤 /
  排序）与行动作构成。`CollectionView.visibleRows` 是统一的 `CollectionRow` 联合
  （列表曲目 / 播放历史 / 本地歌曲），`rowActionsFor` 按行变体给动作规格；收藏页
  每帧只把资料库读取端口 + 下载 / 缓存快照交给会话，消费一个
  `CollectionSessionView`（视图 + 当帧 `CollectionFrame` + loading / ready /
  failed），不在 build 里做 post-frame 校准或 `ensure*` 编排，也不按 kind
  分支拼行或挑动作。端口只有
  「一帧快照 + 一条加载意图」：`CollectionLibrary.snapshot(playlistId:)` 返回
  `CollectionLibrarySnapshot`（列表清单 / 播放历史 / 两者读取阶段 / 当前选集
  的 `PlaylistTracksView`），`load(CollectionLibraryLoad)` 表达首帧、当前列表
  曲目、整页重试与历史重排（playlist id 与 force 在意图里）；`LibraryProvider`
  的其余成员不再逐个映射成 getter。会话不缓存上一帧快照：弹层计数
  （`ensureLocalSongsReady`）与失败重试（`retry`）只接受 `sync` 交回的
  `CollectionFrame`（端口 / 快照 / 下载 / 缓存 / 落库列表 id），页面不存在
  「先 sync 一次」的隐藏调用顺序；多选的生产入口也收在会话意图
  （`clearSelection` / `selectAllVisible` / `isSelected` / `selectedCount`），
  页面不直接持有 `CollectionSelection`。资料库读取
  阶段与写入结果都是类型化值（`LibraryReadState` / `LibraryMutationOutcome`）：
  读取失败给重试态而不是空资料库，批量写入只在成功（含无变化）后清空选择。
  **资料库读投影** `lib/providers/library_read_projection.dart` 的
  `ReadReconciliation<T, W>` 是「读快照 vs 写入 / 其它读」的唯一仲裁（代际 /
  在途 / 缓冲写回放 / quiet vs explicit / 失败阶段），历史 / 清单 / 列表曲目
  各持一份；provider 只做扇出与变更网关。收藏的键 / 顺序行 / 计数 / 版本由
  `lib/data/library/favorite_fact.dart` 的 `FavoriteFact` 统一持有：读校准、
  在途切换重放、计数优先级与行插入顺序都只在模块内实现，provider 与浏览索引
  只消费同一份事实。
  列表曲目读取失败会保留错误，只有显式重试（`force`）或仓库变更事件才重读
  ——每次 build 清错重试会把收藏页变成永久 loading（pitfalls #90）；读取有
  10s 超时兜底。列表 / 历史刷新失败也给终态（有旧数据 ready，空数据 failed），
  不把状态留在 loading。
- **合集行动作**：`lib/providers/collection_actions.dart` 是收藏页「选中的行 /
  当前视图 → 类型化命令」的唯一翻译层（播放 / 收藏 / 移除 / 历史删除 / 本地
  删除 / 重排 / 复制）；行变体归一与 provider / 下载 / 缓存选择在模块内，页面
  只留确认 / 提示 / 清选择与布局。播放 / 加入列表接 `track_handoff.dart`
  （context 适配在 `widgets/collection_handoff.dart`）；本地删除返回
  `CollectionLocalDeleteOutcome` 逐项状态，失败不再逃进 `unawaited`。收藏页
  不再出现 `as ...Row` 强转。
- **合集 I/O 命令**：`lib/providers/collection_io_commands.dart` 是收藏页文件导入 /
  链接导入 / 导出 / 批量下载的唯一编排层。选文件、读文本、复核回调、链接拉取、
  另存、导出所需的资料库读取与批量入口都是窄端口，返回 sealed 结果（取消 / 空 /
  失败 / 部分成功可区分）；生产适配器同文件，模块不读 BuildContext、不 import
  widgets。页面只留弹层、文案映射、触感与选择清空。
- **链接导入**：收藏页合集弹层的「导入收藏」有文件 / 链接两条路径；链接路径
  `showLinkImportDialog` 的平台列表来自 `SongChannels` 的 `discover` 声明
  （七渠道），`DiscoverProvider.playlistDetail` 拉详情后写入本地列表。
  B 站收藏夹由 `bili_favorites.dart` 解析数字 / `fid` / `media_id` / `ml<id>` /
  `space...favlist` / `b23.tv` 短链并按 `media_count` 全量拉取（上限 50 页 /
  1000 条），只收公开视频；私密 / 失效收藏夹归一为 `notFound`。
  `importTracks` 返回 `created`：新建列表的曲目就是本次写入的全量，
  `LibraryProvider.importTracksAsPlaylist` 直接预置列表头与曲目缓存，收藏页
  切过去不再依赖一次读库（后台变更加载到位后原地校准）；同名复用列表仍有
  旧曲目，继续走读库。

### 本地下载（downloads）

`lib/services/download/download_service.dart` 是下载的对外入口（记录 / 队列
快照、命令入口、初始化与恢复、删除下载、文件维护），单任务执行与本地文件
写入拆到独立模块；`download_queue.dart` 是任务队列（有界并发 / 音频与分项
分 lane / 同曲目互斥 / 去重 / 取消 / 重试 / 进度通道）；任务意图经窄端口
`DownloadTaskStore` 持久化（生产 drift `download_tasks`，启动后恢复为暂停
任务）；组合根（`lib/app/bootstrap/local_data_stack.dart`）
注入取链 / 取词 / 取图 / 缓存 / 设置与省流上限；任务执行、本地文件、公共
发布、命名 / 放置、任务产物、记录装配、记录写入、文件维护、提交日志与通知
presenter 是独立 module（见下）：

- **状态面**：记录 / 队列 / 命令面 / 请求 / 设置都是「快照 + `changes`」形态
  （ADR-0041）：UI watch 快照（记录列表、任务结构、能力位、设置开关），命令与
  即时资格判定从 `*ControllerProvider` 取实例；已下载字节 / 速度走
  `DownloadTask.progressListenable`（100ms 合并），不进入任何快照。
- **下载请求**：`lib/services/download/download_requests.dart` 的
  `DownloadRequests` 是「能不能下 + 开始下 + 结果怎么回执」的唯一入口
  （`completed` / `failed` / `cancelled` / `alreadyDownloaded` / `active` /
  `unsupported`）；曲目菜单 / 分享 / 本地数据页（音频 + 歌词 + 封面）/ 批量
  管理只表达请求并按类型化结果渲染，资格规则、等待方式与失败文案不再散在
  调用点。下载队列、记录与文件布局仍是既有管道。
- **模块拆分**：`DownloadService` 只做入口与维护，各 module 各有一份唯一实现——
  `lib/services/download/download_task_runner.dart`（单任务执行：取链 / 缓存
  租约拷贝与 touch / 网络流与进度 / 分项解析 / 调用下载事务 / 通知 per-task
  启停；不持有 `DownloadService`，协作者显式注入，对外 `run` /
  `cancelRunning` / `cancelAll`）、
  `lib/services/download/download_transaction.dart`（音频下载事务：全部产物
  写同目录带唯一 token 的 `.part` 暂存 → 暂存音频上嵌标签 → 装配最终记录 →
  写提交清单 → 清单驱动幂等 rename → 落库 → 落库后 best-effort 公共发布并
  更新 `publicUri`；提交点前取消清理暂存、提交段忽略取消，失败回滚或保留
  marker；`DownloadTransactionRecovery` 在启动时恢复旧 marker 与清单）、
  `lib/services/download/download_local_library.dart`（本地文件串行写路径：
  手动导入 / 扫描端口 `LocalScanTarget` / 标签刷新 / 缺文件标记 / 重定位；
  依赖 `LocalWriteGate` / `DownloadRecordStore` / `DownloadStorage` /
  `DownloadRecordAssembler` / `ensureReady` 显式注入，不反向依赖服务）、
  `lib/services/download/download_public_publisher.dart`（公共 Downloads 副本
  发布 / 回收与音频 MIME 映射；音频下载完成与补发布 / 删除共用）、
  `lib/services/download/download_records.dart`（记录只读面：记录表 / 排序
  列表 / `initialized` / `supported` / `revision` 的唯一持有者；收藏、单曲
  本地数据与分享只依赖它，下载进度不经过这里）、
  `lib/services/download/download_record_store.dart`（记录写入：drift 行 →
  内存记录 → marker 的唯一顺序；完成 / 恢复走 `clearJournal`，删除同时清
  残留 marker；不是 `ChangeNotifier`，读模型仍是 `DownloadRecords`）、
  `lib/services/download/download_manager.dart`（命令面：管理页 / 本地数据页 /
  分享 / 导入使用的窄接口，只含任务与下载命令，唯一实现是 `DownloadService`）、
  `lib/services/local_media_lookup.dart`（本地可直接播放副本解析：下载 / 导入
  记录（文件存在）优先，其次完整音频缓存（显式 → 偏好 → 可用音质去重保序，
  零字节 / 半成品不命中，命中 fire-and-forget 刷新 LRU）；只依赖注入的
  `DownloadRecords` / `ensureReady` / `DownloadStorage` / `CacheService` /
  偏好音质回调，不依赖 `DownloadService`；播放取链与后续本地数据页共用）、
  `lib/services/download/download_maintenance.dart`（文件维护面：目录展示 /
  `.part` 清扫 / 孤儿回收 / 补发布的窄接口，唯一实现也是 `DownloadService`；
  与命令面分开注册，页面按需读取）、
  `lib/services/download/download_queue.dart`（下载任务队列：`DownloadTask`
  进度 / 状态、可注入 `DownloadConcurrencyConfig`（默认音频 1 / 分项 2）与
  同曲目 resource key 互斥、排队 / 运行取消、失败保留重试、恢复 paused；
  任务意图经 `DownloadTaskWriter` 异步串行写 `DownloadTaskStore`，写失败只记
  日志不阻断下载）、
  `lib/domain/models/download_task_intent.dart` / `lib/domain/ports/download_task_store.dart`
  / `lib/data/download_tasks_repository.dart` / `lib/services/download/download_task_persistence.dart`
  / `lib/services/download/download_task_restore.dart`（任务意图窄端口、drift
  仓库、内存 fake、串行写入与启动恢复；不保存直链 / 字节偏移）、
  `lib/services/download/download_journal.dart`（提交日志：固定清单格式
  `record + renames`，写失败在 rename 前中止；详见下文
  「下载提交日志 / 崩溃恢复」）、
  `lib/services/download/download_file_layout.dart`（命名 / 放置：文件名模板 →
  基名 → sanitize → 磁盘与记录双重查重的 ` (2)` 去重 → 音频 / `.part` /
  同目录唯一暂存 `stagingPath` / `lyrics/` + `.t.lrc` 翻译边车 / `covers/`
  路径约定与 sidecar 写入回滚 → 扩展名推断（B 站 `.m4s` 音频归一为 `.m4a`）
  → 记录引用文件集，删除 / 失败清理 / 孤儿判定共用）、
  `lib/services/download/download_task_artifacts.dart`（任务产物：活跃输出登记 +
  独立分项的歌词 / 封面 sidecar 写入、基名 → 写 → 分项落库 → 补标签骨架；
  输出登记 / 布局 / 记录 / 标签端口都可注入，不依赖完整下载服务）、
  `lib/services/download/download_record_assembler.dart`（记录装配：部分状态 →
  `DownloadedTrack` 16 字段的唯一装配点，五种形态各一个意图方法：完整下载 /
  分项更新 / 本地导入 / 补发布 / 恢复时裁剪 sidecar）、
  `lib/services/download/download_notification_presenter.dart`（通知 presenter：
  单任务 / 批量 id 分配、批量共享一条「N/N」、500ms 系统频率节流、收尾只收自己
  起过的；端口 / 设置 / 时钟可注入）。命名不再有「测试双胞胎」，测试直接打生产
  实现；
- **任务产物与活跃输出**：独立歌词 / 封面任务经
  `download_task_artifacts.dart` 的 `DownloadTaskArtifacts` 完成「登记期望路径 →
  `DownloadFileLayout.writeLyrics` / `writeCover` → 分项落库 → 补标签」，写失败
  抛 `downloadFailed`；音频事务把音频最终路径、暂存路径与 sidecar 最终 / 暂存
  路径登记到同一 `DownloadOutputRegistry`，任务收尾只撤销本任务登记的那些。
  落库前孤儿扫描只认这份活跃输出（落库后由记录引用接管），所以提交段 rename
  后、落库前的最终文件仍受保护。依赖经 `DownloadOutputRegistry` /
  `DownloadFileLayout` / `DownloadArtifactRecords` / `DownloadTagEmbedder`
  注入，写入器不持有 `DownloadService`；
- **任务队列与进度通道**：音频 / 歌词 / 封面共用同一条队列，但调度是**有界
  并发**而非全局串行：音频与分项（歌词 / 封面）分 lane 限额（默认音频 1、
  分项 2，可注入 `DownloadConcurrencyConfig` 调成音频 2 等），lane 内按入队
  顺序扫描，队首被资源冲突或 lane 上限挡住时继续向后找可运行任务（分项不
  排在长音频之后）；同一曲目 resource key `track.id.uri` 同时只跑一个任务
  （音频与自身分项、两个分项之间都互斥），据此保住同名 `.part` 无竞争与
  分项记录不并发覆盖。`enqueue` 同步进入等待列表（批量一次入队全部，页面
  立即看到等待列表）；同 key 已有排队 / 运行任务时返回同一 future，失败 /
  取消 / 暂停任务再入队则替换。完成 / 取消后从队列移除，**失败音频任务保留
  供本次进程重试**（重试生成不带批量位置的新任务，批次结束后按单任务通知），
  歌词 / 封面等分项失败直接移除（由调用方 snackbar 呈现）。
  **任务意图持久化**：`DownloadTaskStore` 窄端口（生产
  `DownloadTasksRepository` 写 drift `download_tasks`，测试可注入内存 fake）
  只保存 key / kind / 曲目自包含快照（含 raw/payload）/ 音质 / includeLyrics /
  includeCover / 状态，不保存 http 签名直链与字节偏移。入队 / 开始 / 失败
  异步串行写状态（失败只记日志），完成 / 取消 / 移除删行；`DownloadService.init`
  在记录加载成功后读回行，未完成（含失败）一律恢复为 **paused**，不自动
  取链、不消耗流量；用户点恢复（`resumeTask` / `retryTask`）才重新入队并重新
  取链。损坏 / 已失效（曲目本地、记录已有对应分项等）行跳过清理。
  进度只由 `DownloadTask` 通知并做 100ms 合并（首个分片 / 100% / 终态立即
  送达），队列只在任务增删 / 状态变化时通知；系统通知仍逐分块上报（presenter
  自己 500ms 节流，批量成员按 key 集合记录，多任务并发下共享同一批量通知且
  收尾只收一次，通知端口异常一律 no-op）；
- **取消**：`cancelTrack` 先撤排队任务（队列移除并抛 `cancelled`），运行中再
  取消 dio `CancelToken`；提交清单写入前取消会清理全部暂存并以 `cancelled`
  失败收尾（UI 静默），清单写入后进入不可取消提交段，即使收到取消也完成
  rename / 落库；
- **目录与位置**：下载根目录按平台解析（`IoDownloadStorage`）——桌面 =
  系统公共下载目录下 `Molia/`（Windows 走 Known Folder，OneDrive 重定向时
  不会写到 `%USERPROFILE%\Downloads`；Linux 读 XDG `XDG_DOWNLOAD_DIR`，回退
  `~/Downloads`），iOS = 应用文档目录 `Molia/`（文件 App 可见），Android =
  应用数据目录 `downloads/`（**公共副本**另经 MediaStore 发布到
  `Download/Molia`，见下）；设置页可选自定义目录
  （`DownloadSettings.saveDir`，存储层每次解析读取，改设置无需重启）；
  `lyrics/` + `covers/` 子目录与 `cache/audio_cache` 完全隔离——「清理缓存」
  永不触碰下载，「删除下载」是独立动作；`DownloadStorage` 是平台 seam
  （`dart:io` + `path_provider`，Android 的 `content://` 由 SAF 装饰器路由；
  存储不可用时 `supported=false`，UI 隐藏全部入口）；
- **Android 公共目录发布**（issue #17）：下载落库后把音频 best-effort 拷进
  MediaStore 的 Downloads 集合（`Download/Molia/`，与桌面同构），用户在文件
  管理器 / 其它播放器里可见；发布成功再经 `DownloadRecordStore` 更新记录的
  `publicUri`，失败 / 取消只留完整记录不产生半记录，记录已落库但发布未完成
  的崩溃窗口由「补发布到公共目录」回收。**公共副本是发布副本，不参与播放取链**：应用
  目录里的 `filePath` 仍是唯一播放源，`publicUri`（drift 列）只用于删除时
  回收副本；API 29+ `insert + openOutputStream`（应用自己创建的行无需存储
  权限，`IS_PENDING` 防半成品可见），< 29 返回 null 不支持；平台 seam
  `DownloadsPublisher`（`lib/data/downloads/downloads_publisher.dart`：
  Android 走 Pigeon channel；失败 / transport 不可用一律 no-op 只记日志）；发布开关
  `DownloadSettings.publishToPublicDir`（默认开，仅 Android 显示），管理页
  提供「补发布到公共目录」回收旧记录；
- **另存目录（导出）**：`lib/services/save_as.dart` 统一所有用户可见的文件
  导出——桌面 = 系统公共下载目录下 `Molia/`（下载设置的自定义目录同时生效），
  Android = `Download/Molia/`（临时文件 + `DownloadsPublisher` 进 MediaStore），
  iOS = 应用文档目录 `Molia/`（文件 App 可见）。桌面弹“另存为”并预填文件名 /
  默认目录，取消静默；Android / iOS 直接写默认目录并提示位置；对话框不可用时
  回退直接写。布局：音频在 `Molia/` 根下，备份 / 听歌统计进 `exports/`，海报
  PNG 进 `posters/`，封面原图进 `covers/`；导出文件不落库、不参与同步；
- **缓存优先**：所选音质的完整音频缓存（`AudioCacheStore.hitPathForTrack` /
  `keyForTrack`，不含 `.part`）命中时直接拷贝不触网，拷贝期间持租约保护源文件并
  刷新其 LRU 访问时间；歌词经注入的 `LyricsService`（缓存 →
  原生取词 → 跨平台回退，与播放页同一链路）；封面经组合根注入的
  `ArtworkCache.bytesOf` 命中直读、未命中取图后 `putBytes` 回填；
- **设备本地缓存目录（cache catalog）**：`lib/domain/models/cache_catalog.dart` +
  `lib/domain/ports/cache_catalog.dart`（窄持久化端口 `CacheCatalogPersistence`）
  + `lib/data/cache_catalog_repository.dart`（drift `cache_entries` 仓库）+
  `lib/services/cache_catalog.dart`（内存视图 + 写串行）。缓存策略/文件服务
  `CacheService` / `AudioCacheStore` 可注入 `CacheCatalog`：生产组合根注入
  drift 仓库，`audioCacheIndex` / 单曲占用 / 命中音质 / `TrackLocalDataService`
  批量读取与本地歌曲缓存行只读目录条目，不再每次全目录列举；未注入目录的
  无 DB 单测保留原目录列举兼容路径。写入开始登记 `writing`（`.part` /
  `.predl`），完成事件确认落位后转 `ready` 并记录字节数，失败 / 取消清
  `writing`；启动首帧后清扫半成品并做一次低优先级目录对账（登记旧版本遗留
  完整文件、把状态滞后 / 缺失条目自愈、移除崩溃遗留 `writing`），手动
  「核对本地缓存」也先对账目录。目录只认完整文件，半成品 / `.mime` 边车按
  `writing` 单独统计；
  `LocalCacheIndexStore` 仍是展示元数据快照，但成员判定 / 对账可由注入的
  `CacheCatalog` 或缓存服务提供的目录索引完成（失败不动已有行），不再自己
  扫描目录；本地歌曲合集直接消费目录查询结果；
- **缓存依赖唯一组合根**：`CacheService` 与 `ArtworkCache` 不再有进程级静态
  单例或运行期 `attach`；`buildLocalDataStack` 构造唯一实例（`CacheService`
  显式注入 `LyricsCache.appSupport()`、drift 缓存目录、存储与设置，`ArtworkCache`
  共享同一 `CacheService` 并注入省流网关），经 `LocalDataStack` / `AppRuntime`
  显式传给 `LyricsService` / `DownloadService` / `LocalMediaLookup` /
  `CacheAudioPredownloader` / `LocalPlaybackChain` / `TrackLocalDataService` /
  `CoverImageFetcher` / `ArtworkPaletteService` / 播放观察者与系统媒体会话，
  UI 经 `cacheServiceProvider` / `artworkCacheProvider` 读取同一实例；测试
  注入自己的临时 / 内存实例；
- **两档本地数据（ADR-0008）**：缓存（易失）与下载（持久）分开命名、合在一个
  页面（`lib/pages/track_local_data_page.dart`）呈现。完整音频缓存按「已缓存」
  识别——信息页「本地数据」行与页内状态（体积 · 音质 · 可离线使用），动作是
  「转存到本地文件夹」（拷贝成持久副本，不触网）；播放取链由
  `LocalMediaLookup` 解析（下载记录之后回退完整缓存：精确音质优先、未命中用
  其它已缓存音质）→ `file://` 离线可播；收藏页「本地歌曲」合集按设备本地缓存
  完成索引 × 设备本地缓存目录（catalog）成员判定
  列出缓存行（保留原曲身份，删除 = 清缓存；索引只在缓存文件真正写完时写入，
  播放历史清空 / 删除 / 同步墓碑都不影响它；旧缓存 / 丢失的完成事件由合集
  ⋮ 的「核对本地缓存」显式补齐，启动与删除历史都不再做隐性扫描；索引读取
  失败保留已有行，首次装载显示加载态）。缓存可被 LRU / 用户清理移除，状态
  与列表随 `CacheService.revision` 回退（不承诺持久可用）；
- **本地数据刷新（Track local data controller）**：信息页本地数据行与
  `track_local_data_page.dart` 共用 `lib/services/track_local_data_controller.dart`，
  不再各自实现监听 / 防抖 / 单飞：下载记录变化防抖 300ms 合并同批目录扫描，
  `CacheService.revision` 变化立即重载并撤销待执行防抖，加载单飞 + 尾随一次；
  切歌 / 封面变化立即重载并同步播种 `downloadState`（避免「已下载」闪成
  「未下载」），旧曲目在途结果按代次丢弃。页面只消费不可变
  `TrackLocalDataState`（`data` / `audioEnabled`）；页内音质选择顺序由
  `selectLocalDataQuality` 唯一实现（显式 → 已下载 → 命中缓存 → 偏好 → 首个可用）；
- **音频缓存只认完整文件**：`CacheService.audioCacheIndex` /
  `audioUsageForTrack` 排除半成品（`.part` / `.predl`）与 MIME 边车
  （`.mime`）：占用展示、命中探测、「缓存曲目」列表同一口径；半成品只在目录里
  以 `writing` 条目单独统计（页内「写入中」）。启动清扫会跳过受租约保护的活动
  半成品、清理中断残留并同步缓存目录；磁盘约定（命名 / 完整判据 / 索引 /
  清扫 / 访问刷新）的唯一实现在 `lib/services/audio_cache_store.dart`
  （Audio cache store），`CacheService` 的同名实例方法是薄委托；目录模式下
  查询走 `CacheCatalog`，不再扫目录；
- **稳定缓存身份**：文件名统一为
  `ac_<sha256(json([sourceKey, songId]))>_<quality>`（写入 / 读取 / 按曲目清理
  共用 `AudioCacheStore.keyForSource` / `keyForTrack` / `keyPrefix`）：曲目身份
  完整摘要做分组前缀，质量作为可变体后缀（含特殊字符或过长时走全摘要后缀），
  不再用 `String.hashCode` 或截断前缀，长 ID / 特殊字符不碰撞且不同曲目的清理
  范围不重叠。按 ADR-0008 缓存属易失数据，旧命名不迁移也无法命中；
- **活跃缓存租约**：`lib/services/cache_lease_registry.dart` 的
  `CacheLeaseRegistry` 由 `CacheService.cacheLeases` 共享（可注入）：播放缓存源
  （`AudioCacheWriterRegistry`）、桌面当前曲目 / 下一首预下载
  （`CacheAudioPredownloader` / `PlayingTrackCacheWriter`）与下载命中拷贝在写入
  / 拷贝前登记（下载拷贝经 `AudioCacheStore.leaseHitPathForTrack` 先登记租约
  再探测完整缓存）、完成 / 失败 / 取消后释放。`CacheStorage.clear` /
  `enforceAudioLimit` / `deleteWhere` / `deleteMatching` 一律跳过租约保护文件并
  在 `CacheDeleteResult` 返回删除用量、`skipped` 与 `protectedSkipped`（保留
  `int` 便捷入口并新增 Result 明细方法）；`protectAge` 继续作为进程外写入兜底，
  不永久豁免新文件，过期的残留半成品仍会被 LRU 淘汰；
- **LRU 按真实访问淘汰**：缓存命中用于播放（`LocalMediaLookup` 与
  播放侧完整缓存命中）或下载拷贝时，经 `CacheService.touchAudioCache` /
  `AudioCacheStore.touch` 刷新条目 mtime（同一路径在节流窗口内只刷新一次，可注入
  时钟；失败静默不阻塞播放 / 下载），淘汰按 mtime 从旧到新执行；
- **落库**：drift `downloads` 表（`filePath` 可空——记录可以只含
  歌词或只含封面；`publicUri` 存 Android 公共副本定位；`imported` 标记
  **本地导入**：就地引用用户文件、删除只移行）存原音源曲目键 +
  自包含快照 + 原 raw + 音频路径/音质/大小 + 歌词/封面路径；
  `DownloadsRepository` 负责行 ↔ `DownloadedTrack` 映射；所有写入统一经
  `DownloadRecordStore`（先写仓库再更新内存记录，完成 / 恢复后清 marker，
  删除时连残留 marker 一起清），服务不再自己拼这三步；
  音频事务里所有产物先写同目录 `.part` 暂存（sidecar 带任务唯一 token），
  清单写入成功后按清单逐个幂等 rename，再落库；播放取链只认数据库记录；
  启动时先恢复提交日志，再清扫崩溃遗留 `.part`；
- **下载提交日志 / 崩溃恢复**：`lib/services/download/download_journal.dart`
  是文件型 write-ahead journal（**不新增 DB 表、不迁移 drift**）。位置 =
  应用数据目录 `download_journal/`（Windows LocalAppData，其余平台应用支持
  目录；`DownloadStorage.journalRoot()`，与下载根
  解耦：改保存位置 / 清公共目录不影响恢复；它也不是用户文件，不放进下载夹）。
  每个键一个 `<md5(key)>.json`（`.tmp` 写 + rename 原子替换），只存**清单
  格式**：最终 `DownloadedTrack` + 按序暂存→最终 rename 对（音频、歌词、翻译
  边车、封面）；旧平铺格式不再读取（按损坏 marker 清理）。音频任务完成全部
  暂存 / sidecar / 标签后才写清单，**写入成功即提交点**：此前取消或失败清理
  暂存；此后不再响应取消，按清单 rename 并落库清 marker。提交段失败时回滚已
  rename 的最终文件、清暂存与 marker；任一步回滚失败则保留 marker 与现物供
  下次恢复。启动 `init` 在加载记录后、`.part` 清扫前恢复：已有**音频**记录
  只删 marker；按清单顺序补完未完成 rename（源不存在且目标存在视为已完成；
  目标已存在先删旧目标再换，兼容不覆盖已有文件的平台），音频目标存在则落库
  （缺失的 sidecar 路径经装配器清空）并删 marker，补库失败保留 marker 下次
  再试；音频目标不存在且无法补完时清理 marker 与清单残留文件、不产生记录；
  只有分项记录（歌词 / 封面）不算已落库，文件存在则补库 + 删 marker。
  journal 只包裹单个音频提交，**不是任务意图持久化**（任务意图另由
  `download_tasks` 保存并在重启后恢复为暂停；不做断点续传）；
- **本地导入**：`DownloadService.importLocalFiles`（收藏页「本地歌曲」合集 →
  「导入本地歌曲」：多选音频文件）**不复制文件**——记录以
  `originSourceKey = 'local'` + 稳定 `localKey = file:<uuid>`（`originSongId`
  镜像它，记录键 `local:<localKey>`；同路径重复导入复用 `localKey`），
  `filePath` 指向原文件；
  标签读 `lib/data/downloads/audio_tag_reader.dart`（mp3 ID3v2 / flac Vorbis
  Comment + 时长），其余格式按 `歌手 - 歌名` 文件名兜底。删除导入项只移除
  记录（原文件保留），补发布 / 孤儿清理都跳过导入项；
- **标签嵌入**：在提交前的暂存音频上把标题 / 歌手 / 专辑 / 歌词 / 封面写进
  文件标签（`lib/data/downloads/audio_tag_writer.dart`：自写 MP3 ID3v2.3
  UTF-16+BOM 文本 / USLT / APIC 与 FLAC Vorbis Comment + PICTURE，暂存路径以
  `.part` 结尾时由最终路径显式传容器扩展名；ffprobe 验证可读；不引入
  FFI/TagLib 依赖），失败保留 sidecar；开关在下载设置；
- **`local` 音源**：`lib/data/catalog/local_music_source.dart`
  （capabilities 只有 `resolveUrl`，读 payload.path → `Uri.file`；
  文件缺失归一化 `notFound` + `downloadFileMissing`）；
  `SourceRegistryImpl.byKey('local')` 特殊路由（manager 不认识该 key），
  不出现在搜索 / 发现 / 渠道排序；本地曲目 `origin = localFile`，
  自动换源与「换源」入口都按来源跳过；
- **本地副本优先取链**：组合根在 `LocalPlaybackChain.resolveStream` 外层
  装饰（`LocalMediaLookup`：下载 / 导入记录 → 完整缓存 → `file://`），
  未命中回落 `CatalogService.resolve`，取链缓存策略不变；
- **缓存写入分平台**（ADR-0008）：移动端由 just_audio 的
  `LockCachingAudioSource` 边播边写（`platformSupportsAudioCaching`，写入请求带
  取链 headers）；桌面 media_kit 后端不能走 `StreamAudioSource`，改由
  `PlayingTrackCacheWriter` 起播后带 headers 后台下载当前曲目字节（`.predl` →
  原子改名 → LRU，`platformSupportsAudioPrefetch`），重播即命中 `file://`；两者互斥
  （同一文件不双写）；桌面 writer 切歌 / 停止 / 销毁取消，移动端完成监听由
  app 生命周期 `AudioCacheCompletionRecorder` 持有（不随切歌取消，超时 / 退出
  才清理）；省流生效时两侧都跳过；
- **同一缓存文件单写者**（issue #60）：半成品名固定为 `<cacheFile>.part`，两个
  writer 会互相截断并在完成时各自 rename。`LocalPlaybackService` 用
  `AudioCacheWriterRegistry` 按缓存文件路径登记在途 writer，重复起播宁可本次直接
  流播也不并行写；创建缓存源前先探测落位状态（`audioCacheFileState`），完整文件
  已在位时直接 `file://`（不看音频缓存开关，读取侧 `LocalMediaLookup` 同样不看）并清掉
  没有 writer 认领的 `.part` 残留（否则命中判定会被残留半成品永久挡住）；字节预取
  同样按目标路径去重，落位前复查目标文件 / `.part`，播放侧接手后不再改名覆盖；
- **离线播放**：封面走本地文件（`AppNetworkImage` / `ArtworkCache` 对
  `file://` 走 `FileImage`）；歌词由组合根的歌词加载器读
  `downloads/lyrics/`（翻译 `.t.lrc` 边车），且 `LyricsService` 对本地
  曲目禁用网络回退（离线播放不触网）；
- **下载通知（Android）**：`DownloadNotificationService`（`dataSync` 前台服务）+
  Dart 侧 seam `lib/data/downloads/download_notifications*.dart`（Pigeon channel；
  生命周期编排在通知 presenter 模块）；进行中显示进度（批量共享
  「N/N」），完成 / 失败 / 取消收尾；API 33+ 未授权通知 → 降级为无通知继续下载；
  开关 `download_notifications`（设备本地键，默认开）。
- **同步过滤**：歌单曲目 / 历史 / 统计 / 播放会话适配器都过滤
  `sourceKey = local` 的条目（含墓碑）——文件是设备本机持久副本，
  同步到其它设备不可播放；
- **设置与管理**：`DownloadSettings`（设备本地键，不登记同步：保存位置 /
  文件名模板 `{artist}`/`{title}`/`{album}` / 标签嵌入开关 /
  Android 公共目录发布开关）；保存位置在桌面同时作用于导出，Android / iOS
  的展开位置由 `SaveAs.rootPath()` 展示（播放副本 vs 系统「下载」另存）；
  下载弹层已并入「本地数据」页（`lib/pages/track_local_data_page.dart`，信息页
  唯一入口）：音质选择（命中缓存的音质标「已缓存」并预选）+ 音频两档状态
  （已下载 / 已缓存 · 可离线使用 / 下载中 / 未下载）+ 动作（下载 / 转存到本地
  文件夹 / 取消 / 分享导出 / 删除下载）+ 歌词/封面各自下载或转存 + 缓存占用
  四项（音频 / 歌词 / 封面 / 取链）逐项清理与全部清理；
  下载管理页（`lib/pages/downloads_manage_page.dart`，设置 › 曲库与存储；
  任务 / 批量 / 删除读 `DownloadManager`，目录 / 清扫 / 孤儿 / 补发布读
  `DownloadMaintenance`）：
  **任务区展示运行 / 等待 / 暂停 / 失败**（运行在前；等待超过 20 首折叠成
  「还有 N 首等待中」；暂停任务显示标题、状态「已暂停」与恢复 / 移除），
  任务区订阅队列结构、每行只订阅自己的 `DownloadTask` 进度，
  不再整页 10Hz 重建；失败区给出原因 + 单条重试 / 移除 + 顶部全部重试；
  **不展示已完成列表**，完成即从任务区消失，批量结束用 snackbar 汇总成功 /
  失败。批量下载（当前队列 / 指定歌单，跳过已下载与本地曲目）只负责入队，
  页面不锁；**不做断点续传**（平台直链多为一次性签名地址），重启只保留任务
  意图为暂停态，点恢复后重新入队取链。文件维护
  （`.part` 清扫、孤儿文件回收、Android 补发布公共副本）单独占用维护 busy，
  不影响下载操作；孤儿扫描只收应用可识别的格式（音频扩展名 / `.lrc` +
  `.t.lrc` / 封面图片），用户手放的 `notes.txt` 等任意文件不参与；运行中
  任务已产生 / 即将产生的输出（音频 / `.part` / 歌词 / 翻译 / 封面）也排除
  在外；删除前弹层展示数量与前几个文件名，随后按这一批路径再校验记录引用
  与活跃输出后删除。已下载列表不再单独成页，由收藏页「本地歌曲」合集浏览
  （下载副本 + 导入的本地文件）。
  省流生效（移动数据 + 已开启）时下载前先确认：本地数据页、下载管理批量、
  来源行「下载并分享」三处共用
  `lib/widgets/download_data_saver_guard.dart::confirmDownloadOnDataSaver`，
  弹层统一挂 root navigator（设置弹层 / 二级页的内层 Navigator 不能误退页面）。

### 设置注册表（settings registry）

`lib/data/settings/`（键声明 / 模块访问面 / 注册表 / 密钥盒端口）：

- `settings_keys.dart`：登记键总表 —— 键名、默认值、同步类别（跟人走 / 音源 /
  凭证）、存放盒（prefs / 凭据库）的唯一声明处；设备本地设置（省流、缓存策略、
  下载、触感、更新渠道、窗口 / 托盘、曲库浏览 / 分组折叠、音乐文件夹、全局字体…）
  不登记：它们走 `DeviceSettings`（只有一位消费者，收进来只增加门房面积）。
  仍直连偏好的只剩缓存 / 会话 / 同步记账 / AI 历史 / 发件箱等非设置状态，
  在 `prefs_usage_test.dart` 白名单逐项注明。快捷键开关 /
  绑定四键（`kShortcutsEnabled` / `kGlobalShortcutsEnabled` /
  `kShortcutBindings` / `kGlobalShortcutBindings`）按「跟人走」登记，此前漏在
  总表外、现已进入同步范围；海报取色来源 / 自定义种子色 / 字体覆盖三键
  （`kPosterColorSourceKey` / `kPosterSeedColor` / `kPosterFontFamily`）同理：
  此前只写本地 prefs，换设备或重装后歌词 / 统计 / 年度报告海报样式会丢，
  也不进完整备份；字体族在目标设备缺失时由渲染层回退，不阻断生成；
- `device_settings.dart` / `device_settings_keys.dart`：**设备本地设置**（音量 /
  播放手感、触感、下载、缓存策略、省流、更新渠道、窗口几何 / 托盘、曲库浏览 /
  分组折叠、音乐文件夹、听歌同步开关 / 同意 / 账号、全局字体、首次引导标记）
  新代码的统一入口 ——
  `DeviceSettingKey` 只有名字 / 默认值 / 类型（由泛型决定），
  `DeviceJsonSettingKey` / `DeviceJsonListSettingKey` 由键自己持有 decode /
  encode 与默认值（对象 / 数组）；键表一张，JSON 一个编解码入口，写动作跨实例
  串行（同一偏好文件共用一条链），读失败回默认、写失败只记日志。
  `readIfPresent` 区分「缺键」与「存的就是默认值」，`readJson` /
  `readJsonList` 缺键或损坏返回 `null`，store 直接回默认值。设备键表只声明
  当前键，不保留旧键只读兜底与一次性迁移；不登记、不同步。新代码直连
  `SharedPreferences` 由
  `test/architecture/architecture_guards_test.dart` 拦截（白名单只剩非设置状态，只减不增），
  设备键名字面量由 `test/architecture/architecture_guards_test.dart` 扫描；
- `settings_access.dart`：模块面 `SettingsAccess`（`read` / `contains` /
  `write` / `clear`；`contains` 只用于「缺键才物化默认值」）；
  重载只能经 `SettingsRegistry.mount(SettingsModule)` 与作用域一起绑定，
  同步适配器只依赖窄接口 `SettingsSyncSurface`（`entries` / `readRaw` /
  `applyRemote` / `reloadApplied`）。整表与 `onWrite` 不下放。
  `SettingsRegistry.scope([...])` 返回 `SettingsScope`
  （同一注册表 / 同一存储上的按键视图），只能访问声明过的键，越界在 debug
  断言、release 抛 `StateError`；模块构造参数只依赖 `SettingsAccess`，漏注入
  是编译错误；
- `settings_registry.dart`：登记键的唯一实现（读 / 写 / 同步往返 / 重载钩子）；
  `onWrite` 只允许组合根绑定一次（第二次绑定断言 / 抛错），避免同步标记被
  静默覆盖。组合根只在 `catalog_stack.dart` 构造唯一实例，其它 stack builder
  按模块分发 `scope`（catalog / library / playback / lyrics display / AI）；
  `CatalogStack` / `LibraryStack` / `PlaybackStack` 的 `settings` 字段指向同一
  实例，组合根冒烟测试据此核对身份；模块初始默认值取自
  `SettingsKey.defaultValue`（主题 / 导航 / 快捷键 / 统计等），字段里不再复制
  一份字面量；
- 键的名字字面量只准出现在 `settings_keys.dart`
  （`test/architecture/architecture_guards_test.dart` 扫描 `lib/**` 强制）；
  整表注册表只准在组合根与设置层构造
  （`test/architecture/architecture_guards_test.dart` 扫描强制）：
  漏登记 = 显式选择「不同步」，私建注册表 = 漏同步钩子，都不再是静默漂移。

同步适配器（`PrefsSyncAdapter`）不再自带键表与类型转换：键规格、默认值与读写
都来自注册表；ADR-0003 §6 的「登记哈希」变化检测保留，但适用范围收窄为
未登记的设备本地键。

**同步覆盖口径**（2026-11-14 审计）：一份数据是否跟人走按「换设备后是否期望
看到同一份」判定。已登记并同步的是歌单与列表曲目、历史、统计、上次会话、
自定义封面、AI 推荐历史、LX 音源、凭证与跟人走设置。显式留在设备本地的不
登记：缓存与省流（容量 / 网络）、下载目录与下载记录、本地曲库与音乐文件夹
（文件只在本机）、音量与播放手感（听感 / 设备能力）、触感（能力）、窗口 /
托盘（屏幕 / 平台）、更新检查（安装渠道）、听歌同步开关与同意（个人授权
决策）、派生缓存与 UI 状态（折叠 / 滚动 / 浏览模式）。新增可跟随偏好应进
登记表并归 `SyncCategory.settings`；不登记即显式选择「不同步」。

### 问题排查（diagnostics，ADR-0040）

- **模型**：`lib/domain/models/diagnostics.dart` 是诊断只读模型的唯一位置。自检统一为
  `DiagnosticCheckResult`（稳定 id / 分组 / 状态 / 耗时 / 可选渠道标识与稳定短值），
  一轮自检是 `DiagnosticCheckRun`（固定顺序 + 起止 / 取消），最近失败仍是带
  `FailureKind` 的内存记录，问题组按「同渠道 + 同失败类别」由纯函数聚合。模型只含
  可展示字段，原始异常、响应正文、URL、请求头与 Cookie 不入模型；结论文案与可逆
  动作是页面投影。
- **检查与执行**：五域检查实例在 `lib/services/diagnostics/system_checks.dart`，组合根
  在 `lib/app/bootstrap/diagnostics_checks.dart` 按依赖装配成 runner。runner 顺序执行、
  整轮可取消；单项超时 7 分钟（覆盖渠道 × 搜索 / 取链 / 流的最坏情况），源检查另设
  6 分 30 秒总预算。渠道检查不重跑探针：`SourceHealthCheck` 订阅
  `SourceHealthChecker.changes`，每完成一个渠道就按「搜索 → 取链 → 流」投影成三行
  增量写入 runner，页面再按渠道合并成一行三步；取消 / 超时前已写入的结果保留。
- **service 与探针注入**：`lib/services/diagnostics/` 是唯一实现。`DiagnosticsService`
  持有最近失败缓冲、最近一轮运行、轮转日志 sink 与运行标记；组合根在 catalog /
  playback 栈之前构造它，catalog 建好后挂上检查器。runner 只依赖端口（应用信息、
  目录搜索 / 取链、播放流首字节读取、播放后端能力、数据库计数 / 查询、账号与同步
  状态），生产适配器由组合根装配，测试注入假实现；首字节探针只验证状态码 /
  `PlayableStream.headers` / 可读性，读完立即关闭，不缓存字节，也不得进入播放路径。
- **provider 与页面（ADR-0045）**：`lib/providers/diagnostics_provider.dart` 只保留
  service 订阅、刷新与动作转发，纯投影 / 报告 / 日志控制面在
  `lib/providers/diagnostics/`；对外是窄 `ValueListenable`：`summary` /
  `checkResults` / `issueGroups` / `session` / `appInfo` / `reportState` /
  `logsState` / `metrics`。`lib/pages/diagnostics_page.dart` 首屏固定三段：结论摘要
  （一句话状态 / 最近检查 / 唯一开始或停止主按钮，异常退出提醒与查看日志入口）→
  「需要处理」→「日志与导出」。需要处理由
  `buildDiagnosticAttentionItems` 纯投影：只收失败 / 警告检查与未重复的最近问题，
  同渠道 + 同失败类别合并为一条并附次数与最近时间，正常 / 跳过项与全部检查结果收进
  `lib/pages/diagnostics_checks_page.dart`（按五域分组的只读列表，可看详情）；无问题
  时只留紧凑结果。每条只给一个按类型映射的建议操作；`diagnostics_attention_detail.dart`
  的只读详情展示证据、步骤耗时 / 稳定值、问题次数时间与建议，底部只保留一个主操作
  （打开音源 / 账号 / 同步 / 通知设置、重启引擎或查看日志），不再提供「重新检查
  （全部）」或「复制详情」。打开页面不自动跑检查、不读日志（日志子页按需读一次），
  不直接依赖 sources / playback / data 层。
- **报告三档上限与统一导出弹层**：`lib/services/diagnostics/diagnostics_export.dart`
  在后台 isolate 读取日志尾部、脱敏并组装报告，复制 / 预览 / 保存 / 分享共用同一实现。
  复制 `diagnosticsCopyMaxBytes` 128 KB（只含结论、问题组与日志末尾），预览
  `diagnosticsReportPreviewMaxBytes` 64 KB，保存 / 分享 `defaultDiagnosticsBundleMaxBytes`
  20 MB；分享写临时文件走系统分享，平台不支持时退化为保存。首屏「日志与导出」只留
  日志行与导出诊断信息行，导出打开统一弹层（`diagnostics_export_section.dart`）：
  版本 / 平台、脱敏预览、复制、保存 / 分享与「在 GitHub 反馈问题」。反馈先复制同一份
  128 KB 脱敏报告，再打开 GitHub 新建 issue 页面（英文模板 title / body），**URL 不含
  报告正文**，复制失败不打开；结果为 `copiedAndOpened` / `copiedButOpenFailed` /
  `copyFailed` 三态并给类型化提示。报告默认只在本机生成，不自动上传；弹层保留隐私、
  大小上限与可能含歌名 / 本地路径提醒。首屏不再有独立的本次运行分区：报告 `Session`
  段含本次运行时长与上次退出，`Resolve metrics` 段含本次取链计数 / 缓存命中 / 重试 /
  成功 / 失败 / 超时 / 失败类别（只含类型化数字，随报告脱敏与截断）。
- **日志子页**：`lib/pages/diagnostics_log_page.dart` 是设置 › 关于 › 问题排查下的只读子页
  （不新增一级导航），经 `LogTailReader` 读取当前与轮转文件的有界尾部（512 KB /
  500 条），级别 / 文本筛选只作用于内存结果；落盘与查看共用同一脱敏规则，不提供
  删除 / 清空。日志目录的唯一来源是 `RotatingFileLogSink.directory`（导出器与读取器
  由组合根注入，不另拼路径）。
- **运行标记**：`DiagnosticSessionTracker` 把最后可见阶段（前台 / 后台 / 已关闭）写入
  设备本地；桌面正常退出走 `beforeQuit` 写 `closed`，移动端与兜底走
  `AppLifecycleListener.onDetach`，桌面托盘 `AppPresence` 同步阶段。只有上次仍停在
  前台才判「可能异常退出」，后台被系统回收不算异常。

## 4. 状态与通知策略

| 状态 | 频度 | 承载 | 订阅方式 |
|---|---|---|---|
| 播放进度 | ≤4Hz | `PlaybackProvider.position`（ValueListenable） | `ValueListenableBuilder`（进度条/歌词行） |
| 定时关闭剩余 | 1Hz（仅倒计时且播放中） | `PlaybackProvider.sleepTimer`（ValueListenable） | `ValueListenableBuilder`（歌曲信息页/弹层） |
| 曲目/播放/队列/模式 | 事件级 | facade 快照（值变才发） | `Selector`（不可变对象/record） |
| 搜索结果/分页 | 交互级 | `SearchProvider`（当前渠道每个 `SearchKind` 一个 `SearchResultsController<T>`：关键词 / 归一化失败 / `PagedListController` 各一份，`SearchResults<T>` 是唯一只读快照；单曲 / 歌词快照只持领域 `Track`，歌词片段随 `LyricHit` 条目入库）；详情页用 `PagedTrackCollection` 捕获同页实体 | 局部 select |
| 音源列表/顺序 | 事件级 | `SourceRegistry.changes` | 选择器/管理页 |

硬性规则：高频数值禁止进聚合 `notifyListeners`；`select` 禁止返回 `Map`/`List` 引用；
歌词行高亮用 `PositionLineIndexBuilder`（仅跨行重建）；队列列表用稳定引用。

搜索分页按 `SearchKind` 隔离：当前渠道每种类型一个 `SearchResultsController`，
自己持有关键词 / 归一化失败 / `PagedListController`；`SearchResults<T>` 是 provider
对外暴露的唯一不可变快照，`loadMore()` / `retry()` 不再带来源参数。
`SearchProvider.activeSourceKey` 与 `DiscoverProvider.channelKey` 都读同一个
`ChannelSelection`（唯一渠道所有者），搜索侧订阅它：切渠道时清空旧结果并按当前
关键词重搜；`supportedSearchKinds` 只看当前渠道能力位；渠道失效回退规则在
selection 的 `ensureValid`（资料页触发），持久化 / 跨设备重载也在 selection 内，
provider 不再持有第二份 key；
当前类型不支持时回退到第一个支持的 kind（优先 song）。控制器对同一异常只归一化
一次；渠道晚到由 `ensureFirstPage()` 补首屏，当前渠道不可搜索时只记关键词、不发
请求。单曲 / 歌手 / 歌词的结果快照仍按类型保留（`SearchRow` / `ArtistSummary` /
带片段的行），行形状不同，不把三种结果塞进同一个泛型列表。
单曲 / 歌词的结果条目与 `SearchRow.track` 是同一个领域 `Track`（`CatalogService`
直接返回，payload 原样）；歌词页按当前渠道把命中片段按 `TrackId.uri` 随页带回。
`playItem` 取当前渠道的已加载行组成队列、按 `TrackId` 定位下标，经
`PlaybackProvider.playDomainTracks` 播放，不混平台队列——不再做
`Track → SourceTrack → Track` 往返，也不再维护与行平行的第二份队列。

歌词页可见性门控：播放页内部再包一层 `ShellPageVisibility`（nearest scope =
壳层可见 && 当前 tab），隐藏时 `PositionLineIndexBuilder(enabled: false)` 不订阅
position、不自动滚动 / 不起快捷操作弹簧，重新可见时同步一次当前行。

### 歌词页视图会话（lyrics view session）

- **模块**：`lib/widgets/lyrics_view_session.dart`（`LyricsViewSession` 状态机 +
  `LyricsViewHost` 播放事实接口 + `LyricsViewScheduler` 定时注入）、
  `lib/widgets/lyrics/lyrics_view.dart`（渲染 + 会话宿主：行 key / 逐字渲染 /
  布局 / 换源 / 选择页导航）、`lib/widgets/lyrics/lyrics_scroll.dart`
  （`ScrollController` 测量与滚动落点）、`lyrics_controls.dart`（空态 / 扩展行 /
  操作项）、`lyrics_line_tile.dart`（单行渲染与当前行高亮）。
- **归属**：自动跟随、手动滚动后的 350ms 抑制窗口与 3s 恢复（复制模式 / 未同步 /
  空歌词不恢复）、目标行未布局的按帧重试（上限 8 帧）、快捷操作栏手动 3s 可见、
  复制模式与播放模式保存 / 恢复、隐藏页的滚动门控都在会话里；滚动几何仍是
  `lyrics_scroll_policy` 纯函数，组件只测量与执行。
- **通知**：只发离散迁移（跟随 / 复制模式 / 操作栏 / 可滚性）；逐帧进度与抑制
  窗口结束不通知。宿主注入 `LyricsViewScheduler`，测试手动推进时长，不真实等待。

### 播放页封面堆叠（cover deck）

- **模块**：`lib/widgets/player_cover_deck.dart`（barrel：组件与 key / 占位工具）、
  `lib/widgets/player_cover_deck/player_cover_deck.dart`（组件 + 横滑手势 + 会话效果宿主）、
  `deck_controller.dart`（动画 / 拖拽 / 会话时机）、`deck_artwork_stack.dart`（三封面渲染）、
  `deck_visual_state.dart`（中心换图 / 槽位身份淡化）、`deck_handoff_tracker.dart`
  （接管快照 / tail 生命周期）、
  `player_cover_session.dart`（`CoverSwapSession` 状态机 + `CoverSwapHost` 意图接口）、
  `cover_appearance.dart`（`CoverAppearance` 外观 / `CoverFlight` + `CoverFlightLayer`
  飞行 / `CoverCard` 卡片 / `MorphCover` 副本内容 / 封面 URL·key 归一化）、
  `player_cover_swap.dart`（方向判定纯函数）；播放器只提供布局尺寸、顶栏共享飞行
  锚点与主题联动。
- **三槽位模型**：左 = 上一首（实际播放顺序最近一首 → 队列前一位 → 空，
  排除与当前同 id，与后端 `skipToPrevious` 同源）、中 = 当前（拖动/提交等待/回退期间
  为预览目标）、右 = `PlaybackSnapshot.next`；拖动预览时源侧槽位提前显示目标之后的
  身份（前进 = `upNext` 的再下一首，后退 = `previousOfPrevious`），窗口随进度连续
  滑动；左右槽只要展示了身份即可点击切歌。
- **会话与宿主（时机 / 效果分离）**：会话只决定「什么时候」，宿主（deck State）决定
  「怎么做」——会话经 `CoverSwapHost` 意图接口驱动控制器编排、post-frame 与播放命令
  （`startSettle` / `land` / `releasePreview` / `settleCommit` / `crossfadeCorrection` /
  `hardReset` / `adoptSteadySlots` / `requestSkip` / `notifySwapped` / `armTimeout` …），
  次序不变量（例如「settling 前先把进度钉回起点」）由会话的调用顺序持有。会话是
  快照对象（`SnapshotSource` / `changes`），只在离散迁移通知；拖动跟手的逐帧进度
  不进会话。
- **会话与阶段**：阶段 `idle → preview（跟手）→ committed（提交等待对账）→ settling
  （即时切歌完成中）` / `correcting`（对账不匹配校正）/ `returning`（松手未达标、
  取消或提交超时后的回退，预览目标保持到弹簧落位）。唯一一根进度控制器由 deck
  State 持有，拖动跟手按位移反解写入，松手从同一进度续走或回弹，不跳；回弹是
  拖动预览的严格反向，落位前不得换回当前封面；回拖/回弹期间当前封面压在目标
  封面之上（只改绘制顺序，不改中心身份）；即时切歌由 motor expressive spatial
  弹簧驱动，无固定时长。
- **检测与缓存（唯一写入者）**：deck 把快照喂给 `CoverSwapSession.observe`——切歌检测、
  空闲缓存（左槽身份 / 下一首 / 方向提示）与预览目标全由它派生，调用方不再各刷一半；
  渲染侧只补空闲视觉（中心同 id 换图 250ms、槽位身份 180ms 原位交叉淡化）。空闲刷新
  以宿主的 `progressAnimating`（弹簧尾部也算）门控，快照通知仍按微任务合并同批通知，
  build 期间零写入。
- **窗口时序与常量**：目标槽位旧身份 p∈[0,0.4] 淡出、源槽位新身份
  p∈[0.6,1] 淡入（仅透明度、无位移，避免叠影）；拖动预览的源侧新身份同样走这个
  窗口，对账到同一身份时从预览透明度连续接管（p=1 直接满值），不一致 / 不可预测
  时保留 180ms 纯淡入兜底；移动卡全程插值（位移 ±0.30 卡宽、
  旋转 ±0.05rad、缩放 0.78↔1.0、透明度 0.85↔1.0）；对账校正 220ms；提交后
  6 秒（`CoverSwapSession.commitTimeout`）无对账回弹。
- **侧槽外观缩放**：侧槽卡不是另一套外观，而是 `CoverAppearance.page` 的
  圆角 / 描边 / 阴影 / 裁剪按侧槽缩放 0.78 同步缩放（图标仍按侧槽边长取
  比例）。换场终点滑出卡是「主封面尺寸 × scale 0.78」，只有外观也缩放，
  落位帧的圆角 / 描边 / 阴影才与滑出卡逐像素重合，不会在动画完成后二次跳变。
- **连切接管**：弹簧途中再次切歌时，`startSettle(direction, nextTrack)` 捕获
  上一段中心卡（上一段进场卡）与滑出卡在 `p0` 的视觉状态，分两种模式：
  - **continuous**（同方向且 `p0 < 0.75`）：新会话的滑出卡用
    `q = (p - p0) / (1 - p0)` 从捕获位置连续插值到目标侧槽，弹簧不重置、
    直接从当前进度续走；新中心卡在 `p0` 已进入 source neighbor 淡入窗口
    （≥0.6）时，从该侧槽卡的实际位置/透明度按 q 接管到中心，否则仍用
    全局 p 的侧槽入场公式；
  - **restart**（方向反转 / `p0 ≥ 0.75` / 新中心就是上一段滑出卡）：先把
    controller 停掉并置 0，post-frame 起全新弹簧；旧中心 B 从捕获视觉按
    p 0→1 插到新方向目标侧槽；新中心 C 若就是上一段滑出卡 A（方向反转最
    常见），从 A 的捕获视觉插到中心；否则若 C 已作为上一段 source neighbor
    半透明出现，接住它在**旧方向**侧槽的实际位置/透明度按 p 插到中心；
    两者都不成立时才从新方向侧槽全槽位入场。controller 置 0 会合成一次
    completed 状态，宿主用重置标记屏蔽，不能让它清掉刚捕获的 handoff。
  两种模式都：上一段更早的滑出卡作为独立 tail 层短淡出；tail 按 track id
  去重（同一身份最多一张），layer key 只依赖 track 身份（restart rebase
  p0 时 Element 不重建）；新中心身份会先从 tail 列表移除，避免回绕/重复
  id 时 tail + center 同曲两张卡；restart 时旧 tail 按当前渲染值 rebase 到
  新 p=0，且若旧滑出卡成为新中心就不再作为 tail 重复渲染；接管期间
  `oldNeighbor` 层被抑制。接管快照记录上一段实际中心 track
  （`centerFromTrack`，含 restart 的 C==A / source neighbor 与 continuous
  的 source neighbor），链式接管按实际捕获视觉继续，不退回公式位置。
  `hardReset`、会话完成与非接管路径清空接管快照。中心/预览卡不再借用
  上一首封面作加载占位，目标图未命中时走曲目自己的默认封面 / 中性回退，
  避免旧封面从新卡下面透出。
- **对账**：提交后等待快照 current 变为会话目标——匹配无缝落位；不匹配
  （随机目标 / 失败恢复 / 列表变化）先让提交过渡落位，再以 220ms 中心原位
  交叉淡化校正到实际曲目，随后按新快照重建槽位回 idle。
- **冷启动首帧**：deck 首次绑定若快照已有 `current`，`CoverSwapSession.adoptInitial`
  只建立身份与邻位缓存，不播切歌入场；首帧三槽位直接按恢复队列稳态渲染。只有
  从空态出现首曲目才走 `observe` 的首帧入场。邻位占位只在槽位身份过渡时借用当前
  封面，稳态使用中性占位（避免冷启动首帧三张同图）。恢复态 shuffle 的右侧邻位
  同样来自协调者装载时生成的本轮顺序（不落盘）：恢复播放时后端复用同一排列，
  槽位身份不变，不会触发 180ms 交叉淡化。
- **非视觉路径（可同步断言）**：可见性翻转（TickerMode，两个方向）与隐藏态切歌都走
  会话的 no-animation 落位（`setVisible` / 隐藏态 `observe`：`hardReset` + 身份对齐），
  宿主侧只负责控制器归位与中心身份接管。
- **与共享飞行的关系**：只有顶栏播放条 ↔ 播放页飞行，它只隐藏/复刻中心封面真身
  （`morph.pageCoverKey`）；页中心显隐是零时长 `Opacity`（飞行副本精确承接，
  进入首帧就隐藏、落位帧与副本移除同帧亮出，离开方向飞行期间也收起）。
  侧邻位由 `PlayerMorphController.pageDeckReveal` 驱动：复用同一根飞行弹簧，
  进入时只在飞行最后约 45% 让侧槽**原位淡入**（透明度 0→0.85；位置与倾角
  始终保持稳态 ±0.30 卡宽 / ±0.05rad，不做平移/缩放/转正）；离开时间对称，
  前 45% 原位淡出。这样侧图从第一帧可见时就是其最终姿态，不会先水平平移
  再倾斜。每个侧槽由窄包装器直接监听该 `ValueListenable`，卡片作为稳定
  child，reveal 逐帧只重建 Opacity/IgnorePointer，不重建 deck 主 builder 或
  图片子树；reveal=0 保留布局与图片状态（opacity 0），避免尾段淡入时重新
  解码闪占位。reveal 只作用于左右槽，中心锚点始终是稳态
  矩形，reveal=1 时不叠加 transform，减弱动效直接落位。飞行期间整层
  `IgnorePointer` 关闭中心点击、侧槽点击、横滑与按压反馈；已按下的拖动由
  morph 隐藏翻转主动收尾，不依赖 PointerCancel。
- **飞行几何与外观**：外观与插值只有一份实现（`cover_appearance.dart`）——两端真身
  （顶栏 r8/图标 22、播放页 r18 + 1px 描边 + 柔和阴影/裁剪 17/图标
  0.35×边长）是 `CoverAppearance` 的命名值，顶栏 ↔ 播放页飞行是 `CoverFlight` 的
  唯一薄壳；两条代数不变量：描边透明度 = 描边宽度、裁剪半径 = 外圆角 − 描边宽度。
  飞行副本经 `CoverFlightLayer` 渲染（`CoverCard` + `MorphCover`），外观按「播放页端
  进度」插值（反向起飞不跳），图标按两端真身尺寸插值。
- **飞行性能结构**：`PlayerMorphFlight` 与 `CoverFlightLayer` 都包
  `RepaintBoundary`，逐帧重绘不扩散到整条 Overlay；`CoverFlightLayer` 把
  `MorphCover` 图片子树做成 `AnimatedBuilder.child`（稳定 child），逐帧只更新
  几何、裁剪、描边/阴影与回退图标尺寸。阴影按「页端进度」降级：飞行前 80%
  不画 24px blur，80%→95% 线性恢复、最后 5% 保持真身强度（避免落点前一帧
  阴影突然变重；`t=1` / 反向 `t=0` 与真身完全一致）。这是先保飞行平滑、
  尾段恢复阴影的取舍，仍需真机 profile 确认收益。
- **飞行几何不变量**：锚点在点击那一刻**同步**抓取（封面 URL 同刻确定，飞行中不换
  图），因此①隐藏页层（出场过渡结束/未参与过渡）必须 `scale == 1`
  （`lib/app/shell/shell_page_layer.dart::shellPageLayerPresentation`，出场微缩
  只存在于过渡进行中）；
  ②矩形读取必须映射两角得到真实屏幕矩形（唯一实现
  `player_morph.dart::anchorRectOf(key)`，只返回全局坐标），祖先稳态缩放
  （暂停态 0.98、按压 0.96）不得让副本尺寸/位置错位；
  ③页面层的过渡变换（共享轴 X 位移等）不得进入飞行落点：页内封面锚点必须经
  `steadyAnchorRectOf` 映射到去除过渡变换的稳态页坐标（未变换槽位 +
  变换内页面根），禁止直接 `localToGlobal`，否则副本会飞向偏移落点、落定帧
  真身跳回。

- **封面始终展示原图**：主题取色只读取原图，海报导出也使用原图。

## 5. 音源引擎

LX 脚本 / 内置平台 / any-listen 的模块布局、监督状态机、在线更新、安全边界与验证清单
只在 `docs/lx_sources.md` 维护。架构层只保留跨层约束：音源统一经 `MusicSource` 端口
暴露；脚本在独立 isolate 中运行、网络只走 `lx.request`；源脚本载荷
（`Track.payload`）原样回传（见 §2）；失败在边界归一为 `SourceFailure`（见 §3）。

## 6. M3E 设计语言

- 壳：`M3EMaterialApp(data: buildM3EThemeData(themedData), theme: themedData, ...)`；
  `ThemeProvider` 是唯一主题源（`autoTheming/dynamicColoring` 关闭）。
  `buildM3EThemeData` 把应用字体同步到 baseline + emphasized 两套 typeScale
  （`M3EThemeData.fromMaterial` 只映射 baseline）。`buildAppThemeData` 同时给
  Material 基础主题启用 `Typography.material2025`（baseline 与 2021 同规格，
  额外带 emphasized 字阶），应用字体经 `ThemeData` 的 `fontFamily` 覆盖两套字阶。
- 页面主题边界：页面内容统一用 `lib/widgets/m3e_page_route.dart` 的
  `M3EPageRoute` / `M3ERouteTheme`，在 Navigator 之下、路由内容之上再挂一层
  `M3ETheme`；App 级 `M3EMaterialApp` 的 `M3ETheme` 只服务 Navigator 之上的
  chrome 与弹层 / 弹窗。**禁止新增直接 `MaterialPageRoute` 的页面路由**
  （`test/architecture/layering_test.dart` 扫描 `lib/**` 强制）。原因：Android
  预测返回退场与主题重建（封面取色 / 亮度切换）交错时，页面内 `Text` 若依赖
  App 级 `DefaultTextStyle`，失效元素会残留在其依赖表里并触发「不是我们的后代」
  断言；路由级主题随路由生灭，退场时页面依赖与页面一起销毁。
- 桌面骨架（`lib/app/desktop/**`，仅 linux/windows/macOS；桌面骨架结构不变，移动骨架按宽度档位扩展）：
  两套骨架的导航 / 顶栏共享 spec 在 `lib/app/shell_chrome.dart`（目的地 → 图标 /
  标签映射、设置按钮、窗口控件、标题槽左缘 / 拖动区只一份；骨架各自适配渲染），
  结构断点在 `lib/widgets/adaptive_layout.dart`（`WindowSizeClassResolver`：
  compact < 600 / medium 600–839 / expanded ≥ 840，只按宽度；壳层经
  `AdaptiveLayoutScope` 解析一次，页面 / 弹层只消费）。`DesktopLayout` 只保留
  桌面内容宽 / 侧栏宽等桌面增强，不再决定导航、分栏或表格档位。
  顶栏本体是 `lib/app/shell_app_bar.dart::ShellAppBar`：`M3EAppBar.top(density:
  compact)`（默认 56dp 工具行，随系统字号放大）+ 可选底部槽（移动骨架的波浪进度）+ `WindowDragArea`
  + `AnnotatedRegion<SystemUiOverlayStyle>`。**整条工具条（标题 + 按钮）放进
  M3E 的 title 槽**：桌面窗口控件是一整块可变宽的 Row（约 180dp），而
  `M3EAppBar.actions` 按 48dp/个预留标题宽度，直接放会重叠；title 槽拿到的是
  左 16 / 右 4 的整宽，按钮由这一行自己排。
  顶栏是纯工具条（无当前页标题、无播放控制、无进度线）：最左是**品牌区**
  （`MoliaMark` + 自定义应用名，桌面骨架贴窗口左缘 8dp（`DesktopShell.topBarInset`，
  局部覆盖标题槽 `titleInset`；移动骨架仍用包内默认 16），与工具行上下的 8dp
  留白对齐，不再与内容左缘对齐；整块可点打开搜索遮罩，**不做 tooltip**：键位提示只留在
  设置 › 快捷键）。品牌区视觉上是一枚 40dp 高的胶囊（四边各 8dp 内边距、
  full 圆角、在工具行里垂直居中，外层命中区仍撑满工具行；与设置 / 窗口按钮的
  24 图标 + 40 视觉格同一网格，只有 LOGO 时即 40×40 正圆）：hover 用
  `surfaceContainerHigh`、press 用 `surfaceContainerHighest`、静止透明；
  长名称单行省略，品牌区最大 280dp，标题槽不足时只剩 LOGO 胶囊，右侧始终
  至少留 96dp 拖动区——不拿窗口拖动或右侧动作去换应用名。
  品牌区右侧的空白是拖动区（双击最大化，只有它包 `WindowDoubleTapMaximize`，
  双击品牌 / 按钮不最大化）+ 设置 + 窗口按钮（仅 Linux / Windows 自画；macOS
  保留原生标题栏与红绿灯，`WindowChrome.usesCustomTitleBar` 为 false；关闭键
  视觉格贴窗口右缘 8dp，与顶部留白一致；图标按钮一律不做悬浮提示，语义走
  `semanticLabel`，全应用同口径——见「按钮选型」）。
  macOS 另有程序化顶层「播放」菜单（`macos/Runner/AppDelegate.swift` +
  `lib/services/window/playback_menu_io.dart`）：播放 / 暂停、上一首、下一首，
  无 key equivalent；命令回落到托盘 / 任务栏同一批 provider 闭包，文案 / 启用态
  由组合根在 `syncTray` 同一处下发（ADR-0036）。
  **全局搜索**是 Ctrl+F / 品牌区打开的全屏遮罩（`lib/widgets/global_search_overlay.dart`）：
  壳层在内容区中上放一个隐形占位盒，遮罩打开时实测它的矩形，把搜索条与结果面板
  摆在同一条位置（自建 route 挂在根导航器上，坐标是整窗口径）；结果与资料库共用
  同一 `SearchProvider`，空关键词时结果面留空（只剩搜索条）；结果面板与资料库搜索结果页
  共用 **Search results surface**（`lib/widgets/search_results_view.dart`）：行映射 / 分段 /
  失败 / 空态一份实现。搜索条是 `ChannelSearchBar`：单层胶囊，左侧透明背景 + 描边的
  渠道 chip 直接占据搜索图标位置，右侧裸输入 + 清除键（不再嵌套 AppSearchBar）；资料库
  搜索 tab 用同一条胶囊的 `showChannelChip: false` 变体（渠道选择常驻页面顶部，条内不重复，
  高度 / 清除键 / 焦点环与 Ctrl+F 同源）；选择渠道会同时
  切发现内容与搜索，并把焦点还给输入框；当前渠道不支持搜索时面板显示专用空态。
  结果面只有当前渠道一组，
  保留宽屏表格与触底自动分页，遮罩最多预览 8 行并以「查看全部结果」收尾。
  遮罩键盘：输入框保持焦点；建议可见时 ↑↓ 先在建议列表移动高亮、Enter 选中建议，
  建议消失后 ↑↓ 仍移动结果预览高亮、Enter 播放 / 打开高亮项；Ctrl+Enter
  始终打开完整结果页、Tab 锁在遮罩内、底部提示行走 l10n `searchKeyboardHint`；遮罩打开时
  壳层 Esc 让位（`EscapeClaims`），方向键 / Space / Enter 经 `KeyClaims` 让位，
  另有一层整窗 `BackdropFilter` 跟遮罩开合淡入淡出
  （自绘 scrim 只压暗，模糊由壳层补；关闭时 `Opacity` 为 0、不参与合成）。
  **不要换回 `M3ESearchAnchor`**：包内 docked 视图的目标矩形完全由锚点推导，锚点
  就在静止位置时容器变换位移为 0（开合没有过渡动画），且包内只在弹簧落定后才给
  输入框聚焦（Ctrl+F 后立刻打字的按键会被吞掉）；自建 route 自己走「scrim 淡入 +
  内容淡入轻微缩放」，输入框首帧 autofocus。
  左侧 `M3ENavigationRail` **恒折叠** 96dp（`alwaysCollapse` + `alwaysShow`：
  无展开按钮、标签常显，改窗口宽不改变形态；有标签时选中指示器是包内
  56×32 胶囊，无标签会退化成 56×56 圆，横向展开在桌面大图标下很违和）。
  底部播放条只在非播放页出现：宽度 ≥720 时 80dp（左：封面/歌名（左/中约 4:6，
  中区封顶 520）· 中：上一首/播放/暂停/下一首 + 可拖波浪进度 + 时间 · 右：收藏 /
  播放模式 / 音量（图标 + 弹出滑杆）/ 队列入口；模式按钮与播放页进度排同源
  `PlaybackModeButton`，见 ADR-0030）；更窄（贴靠区 / 最小 480）换成 64dp 紧凑
  单行（封面/歌名 + 传输三键 + 收藏 + 播放模式 + 队列，音量留在播放页），不再把 720
  内容等比缩成小字：
  播放页是沉浸主场，整条让位（瞬时，不做收起动画——进入方向的共享飞行以底栏
  封面为起点，动画会把起点拖走）。队列是播放页右栏的一栏：底栏队列入口 =
  跳播放页 + 切队列 tab（`NowPlayingController`），Esc 的可配置「关闭队列」
  在播放页里把队列视图收成默认页（其它目的地 no-op —— 壳层看不到页内 tab，
  命令按目的地生效）。播放页桌面版式只在 expanded（窗口宽 ≥840）启用：
  左栏 **360–480 自适应**（内容宽充足时 480；不足时优先保右栏 420；内容宽
  连 780 都不到时左栏退 360、右栏吃剩余宽，见
  `widgets/now_playing_layout_metrics.dart`；封面/歌名·歌手两行/进度/传输控制
  + 音量，不显示专辑行），更窄走单栏播放页（480 窗口下两栏必然挤压）；
  右栏「队列 / 歌词 / 详细」三 tab（**次 tab**：图标 + 文案一行、行高 48、默认歌词，图标走 `M3EIcons`；
  tab 栏与内容同一阅读轴线：常规档 **24**、紧凑矮窗口 / 短横屏 16（队列列表 /
  宽版式歌词行 / 歌曲信息页都对齐 tab 栏），队列列表不再分「正在播放 / 接下来」
  小标题（tab 文案已表达分组，只有 `includeCurrent` 面板保留「正在播放」小节）；
  `NowPlaying(desktopLayout: true)`，无圆点手势）。
  最小窗口 480×400：Windows 11 贴靠布局要求最小宽度 ≤500 epx（1080p 四宫格
  即 480），原生 `minimumSize` 与 `kMinimumWindowSize` 同值；480 宽时内容区
  = 384，页面走各自的窄版式，底栏换紧凑单行。
  桌面专属交互：**快捷键分「软件内」与「全局」两组**（用户口径：都可关闭、可自定义）。
  绑定模型在 `lib/services/shortcut_bindings.dart`（动作 ↔ 组合、两组默认表、JSON 覆盖），
  开关与自定义持久化在 `lib/services/shortcut_settings.dart`（跟人走），设置入口
  「设置 › 快捷键」（设置首屏「桌面」卡，与托盘 / 窗口同一层；
  录制交互见 `lib/widgets/settings/shortcut_recorder_tile.dart`；
  录到已被占用的组合、或单行「回默认」撞上被占用的默认组合时弹确认层，确认后
  互换两者的生效组合——`ShortcutSettings.swapBindings`；「同组无重复」由
  `ShortcutSettings.setBinding` 单点保证）。
  软件内挂载点是 `lib/app/desktop/desktop_shortcuts.dart`（`HardwareKeyboard` 处理器——
  **不要**换回顶层 `Focus.onKeyEvent`：焦点落到壳层 Focus 的祖先（route 作用域）后按键会
  整体失效；输入框聚焦 / 录制中 / 总开关关闭时全部让位；方向键 / Space / Enter 有
  `KeyClaims` 占用登记时同样让位，交给焦点控件——搜索遮罩整窗登记，搜索结果页用
  `KeyClaimScope` 在焦点进入时登记，见 ADR-0018）；全局热键是
  `lib/services/global_hotkeys.dart`（`nativeapi.ShortcutManager`：Windows
  RegisterHotKey / macOS Carbon RegisterEventHotKey / Linux X11 或
  `org.freedesktop.portal.GlobalShortcuts` 门户；Wayland 的绑定由桌面决定；
  只收字母 / 数字 / F1–F12 / 空格，默认全 Ctrl+Alt 前缀且默认关闭；注册失败
  原因逐条记 `lastError` 并在设置页提示）。两组共用
  `lib/services/shortcut_actions.dart` 的命令执行器。曲目行操作入口 = 桌面行表面右键在
  鼠标落点弹菜单（`lib/widgets/track_actions_menu.dart::showTrackActionsMenuAtPointer`）、
  触摸端所有曲目行行尾 ⋮ 常显（队列行同样有 ⋮；排序 / 多选模式不显示）、
  收藏页桌面同样走右键（同一组动作）、可点元素手型光标（M3E 自带）、收藏页桌面
  多选（Ctrl 点选 / Shift 范围 / Esc 退出，移动端长按语义不变）。左滑入口已删除。
  Esc 裁决：`HardwareKeyboard` 处理器**全部执行、返回值不短路**（无法靠返回值
  裁决谁消费），页面级 / 弹层经 `lib/services/escape_claims.dart` 登记「此刻的
  Esc 归我」（判定现算，隐藏页 / 已关弹层不残留占用），壳层命中 Esc 命令前先让位
  （返回 false，不消费事件）——**页面级 / 弹层 Esc 优先于
  壳层可配置命令**（用户把别的命令绑到 Esc 也一样让位）；登记方自己的按键处理器
  接 Esc（与登记同源、不依赖焦点位置；收藏页多选与音量弹层都是 `HardwareKeyboard`
  处理器）。
  内容版式（结构判据统一在 `AdaptiveLayoutScope`；结构档位仍只由宽度给出，
  高度只额外提供一个「短横屏」布尔 `isShortViewport`（窗口高 < 480），
  宽度来源仍是窗口宽 / 窗口宽 − 侧栏折叠宽，页面不自己量窗口）：宽屏表格列（`TrackRowModel` /
  `TrackRowSurface` / `TrackTableHeader`；`tableColumns` / `tableColumnsFor`，
  阈值 = 内容宽 ≥ 720（播放历史档 812），**只看宽度，不看桌面平台标记**；
  使用点：搜索 / 发现详情 / 收藏页合集。收藏页窄窗口用简洁双行列表
  （历史播放时间进副标题），宽窗口恢复表格列（标题 / 歌手 / 专辑 / 时长，
  播放历史多一列播放时间），避免标题与行尾时长之间留下大片空白；没有合集
  左栏：所有宽度都从标题点进合集弹层；曲库的
  专辑 / 歌手浏览在 expanded 档用左右分栏（`libraryBrowseUsesSplitLayout`）。
  行高三档走 `TrackRow.extentOf`（M3E token 为最小值，按系统文字缩放动态增长；
  1.0× 仍是表格单行 56 / 普通双行 72 / 紧凑矮窗口双行 64）；发现页表头为 pinned sliver（封面头部
  滚走后列标题仍在），搜索页表头固定在滚动区之上）、
  设置首屏两列（宽度档位 expanded，即 ≥ 840；弹层内容经
  `AdaptiveLayoutScope.local` 按弹层自身宽度解析，窗口 1200 / 弹层 880 时不会
  误判；列优先瀑布式，分区按内容量显式分列，短卡不再按行留空）、设置弹层
  宽屏 880（`showSettingsSheet` 显式 `maxWidth`，公共 modal 档保持 560）、
  二级页侧滑桌面档 720。移动骨架 medium 起用导航轨、expanded 才出合集；
  播放页宽版式除了 expanded，还在 medium 短横屏（窗口高 < 480）启用：
  手机横屏单栏的歌词 / 队列只剩一行多，宁可把宽度对半分给「播放器 / 内容」
  两栏（compact 仍单栏）。发现页不设浏览分栏，热榜 / 歌单统一走顶部 tab；
  桌面骨架结构不变。
  横屏安全区：应用开了 `drawUnderSystemBars`，Android 又是 `shortEdges`，
  移动骨架正文用 `SafeArea(left/right)` 让开刘海与侧边系统栏，顶栏只在
  标题内容层补左右留白（背景仍满宽，不出现色带）；底部导航由壳层底栏宿主
  `ShellBottomBarHost` 按实测高度 + 自身 `M3ESafeArea` 底部安全区占位。
  短横屏导航轨状态（`usesShortRailChrome`）撤掉顶栏后，导轨
  leading 槽仅在状态栏 top inset 超过主题 `topSpace` 时补差值（不双重占高），
  trailing 槽补系统底部 inset，右侧正文区补顶部 SafeArea；导轨背景仍通顶
  通底，左右安全区仍由外层 body SafeArea 承担。
  矮窗口内容退化：`EmptyState` 在可用高装不下图标 + 两行文案时
  退化为无图标、可滚动的短文案（横屏 + 键盘 / 200% 字号）；发现页搜索 tab
  在短横屏不渲染固定 198 高的 AI 推歌轮播，AI 内容仍从 AI 推歌页进入；
  发现页短横屏也不随键盘缩正文（搜索框在顶部始终可见，结果列表让键盘覆盖
  并继续滚动），否则 200% 字号 + 键盘会把渠道 / tab 页头直接挤溢出。
  **横屏 / 紧凑矮窗口降级与封面点击区**（ADR-0043）：派生 `isCompactShort`
  （宽 < 600 且高 < 480，不参与相等性 / 通知）。紧凑矮窗口移动底栏用
  `M3ENavBarSize.small`、顶栏工具行 48dp 基准（仍随系统字号缩放，进度槽 10dp
  不变）；顶栏迷你播放器标题行可用宽不足 300dp（40 封面 + 12 间距 + 96 最小
  可读标题 + 3×48 动作格 + 8 尾部）时隐藏下一首，360dp 标题槽必须受约束省略。
  单栏且可收起（`miniCapable`）的播放页按正文可用尺寸计算：分栏版式剩余
  内容高度（正文高 − 播放器自然高与单栏预算上限的较小者）不足
  `220dp × max(1, 字号倍率)`（约当前歌词行 + 翻译 + 一行邻句）时进入小窗
  聚焦态，**只渲染播放器 + 底部 32dp 固定圆点条**，歌词 / 队列 / 信息不挂载；
  点圆点记录目标页并收起，内容态占满正文且圆点条不跳位；点激活圆点 / 顶栏
  迷你播放器 / 返回回到只显示播放器。共享封面飞行在途也不锁底栏 / 顶栏切换：
  `ShellExpansionVerdict` 不再因飞行拒绝请求，壳层按最近一次展开目标
  （`_expansionTarget`）取反，取消旧飞行并反向起新飞行（同向重复不重起飞；
  页面弹簧从当前进度续跑）。短横屏导航轨（`usesShortRailChrome =
  usesNavigationRail && isShortViewport`，如 800×360 / 915×412）撤掉整条
  顶栏（无迷你播放器 / 播放·下一首 / 顶栏进度条）：`MoliaMark` 放导航轨
  `leading`（非交互，24dp），共享设置按钮放 `trailing`（`trailingAtBottom`）；
  桌面骨架与无导航轨的紧凑 / 窄屏（222×350、
  360×640 等）保持原顶栏。短横屏播放入口由导轨「播放」目的地与播放页承担，
  进入 / 离开播放页沿用 `player_flight.dart` 锚点缺失的现有兜底。
  普通全屏竖屏（如 360×800 剩余约
  302dp）保持播放器 + 下方歌词；窗口拉高到剩余充足后恢复常规单栏（桌面单栏
  无顶栏迷你条承接，不进入该模式）。该模式展开出的内容强制使用紧凑歌词度量
  （`LyricsWidget.compact`）；`isCompactShort` 仍用于壳层底栏 / 工具行与收藏 /
  详情紧凑档，不再单独决定播放页是否隐藏内容。普通单栏播放器高度由
  `nowPlayingSinglePaneBudget` 给内容保底（`max(120, 30%)`）；800×360 等短横屏
  右栏圆点改为顶部 28dp 独立条，歌词字号 / 行内边距 / 列表留白 / 渐隐 / 锚点
  统一由 `LyricsLayoutMetrics` 派生（宽版式歌词行水平内边距 24，窄版式 40，
  紧凑 / 短横屏 16；其余高窗口默认值不变）。曲目行列表加渐进式
  `rowColumnsFor`：完整档 720 / 812 不变，精简档标准 652（标题 + 歌手 + 时长、
  无专辑）/ 历史 700（标题 + 歌手 + 播放时间 + 时长、无专辑）；紧凑矮窗口双行
  行高 64dp / 封面 40dp / 内边距 12dp，时长折进副标题，`itemExtent` / 定位 /
  重排共用同一度量。收藏标题行与多选栏在极窄宽度把随机播放 / 批量动作收进
  `⋮`（阈值由动作槽推导，232 / 256dp），所有菜单宽度按屏幕可用宽夹取
  （`lib/widgets/clamped_menu.dart`，避免 222dp 下 M3E placer 宽度夹取失败）。
  共用详情头按 `DetailHeroMetrics` 取 96 / 64 / 52dp 封面（短视口简介 1 行，
  宽内容行动同行）；发现热榜内容宽 < 492dp 退单列，多渠道触发极窄时收为
  40dp 图标按钮；矮视口页面型弹层最大高度比例 0.86→0.96。播放页左右邻封面
  的点击由宿主宽度内、位于视觉 deck 下层的独立透明命中区承接（`coverDeckHitZonesFor`，
  最小 48×48dp；中心封面优先，每侧仅一份语义 / 光标，拖动 / 动画 / 无邻曲时撤下）。
  页边距：桌面档与平板档同宽（24），内容区宽度由「窗口宽 − 侧栏折叠宽」表达。
  启动落点由 `NavProvider.startupDestination` 决定：设置 › 通用 ›「启动时打开」是
  单一选择（「上次停留的页面」+ 所有可见一级页面），恢复意愿存在登记键
  `kShellRestoreLastDestination`，首页与导航顺序 / 隐藏合并存在 `kShellNavLayout`
  JSON，不新增存储键。选择「上次停留的页面」且上次页仍可见时回到该页；否则按
  启动页（默认播放页；存储首页被隐藏时按导航顺序取首个可见项兜底且读取不改写存储，
  避免同步回环；用户在选择时规范化写回实际生效的可见页）。开启恢复时允许隐藏首页
  （首页只是无记录时的兜底），
  底部导航不锁定首页；关闭恢复后首页是实际启动落点，隐藏它仍被拒绝。上次页面记录
  在设备本地（`shell_last_destination_v1`），不随同步带到其它设备。
  应用内音量（`PlaybackState.volume/muted` 基值 + 独立静音位，经 `PlaybackProvider`
  命令改；设备本地持久化、落盘防抖 400ms）经
  `PlaybackFacade.setOutputVolume({volume, muted})` 落到播放层。Windows / Linux
  挂接系统应用会话后，用户基值 / 静音由会话承载（Windows WASAPI
  `ISimpleAudioVolume`、Linux `pactl` sink-input），播放器只承载
  `包络 × duck`；淡变 / 睡眠淡出 / duck 只写播放器，不碰会话（ADR-0051）。
  系统混音器改动经 `PlatformAudioPort.appVolumeChanges` → 服务 →
  `PlaybackFacade.outputVolumeChanges` 单向回 provider（更新状态 / 独立通道 /
  防抖持久化，不再写回会话）。Windows 原生 `setVolume`/`setMuted` 返回 accepted
  布尔值并受 Dart 侧 `appVolumeTimeout` 约束，`getState` 已挂接时返回真实
  `ISimpleAudioVolume` 读数；服务只有全部写入成功才提交挂接状态，否则回退
  播放器音量并等待重试。未挂接（Windows 会话未建 / COM 失败、Linux 无
  sink-input / 无 `pactl` / mpv 不走 Pulse 兼容层）时回退播放器写
  `(muted ? 0 : base) × 包络 × duck`；挂接切换先写会话目标并等待生效再撤播放器
  基值，断开立即乘回，避免瞬间变响 / 爆音。移动端 / macOS 保持原播放器音量路径。
  播放手感（`lib/services/playback_feel_store.dart` 单键 JSON，设备本地）：
  淡入淡出档位（关 / 0.15 / 0.2 / 0.3 秒，默认 0.2）与智能随机开关（默认开）
  由 provider 读取并推给 facade；`LocalPlaybackService` 只保留用户音量的私有
  副本用于包络乘法（`playback/fade_envelope.dart` 纯函数），音量 / 静音 /
  持久化的所有者仍是 provider。普通淡变只作用于起播 / 恢复 / 暂停 / 停止；
  切歌、换音质、急停（焦点丢失 / 拔耳机 / 设备消失）与退出保持硬切；睡眠
  定时的专用淡出（倒计时最后 5 秒 / 播完当前曲前 3 秒）独立于该设置，只经
  注入的淡出 / 撤销回调落地。智能随机的「最近听过」证据由组合根注入
  （`services/playback_recent_tracks.dart`：统计优先、历史兜底），播放层只拿
  `Set<String>`；短队列 / 关闭 / 空证据退化为均匀洗牌（`shuffle_order.dart`
  的 `shuffleWeightsFor`）。
- **移动壳层顶栏播放条与播放页展开**（`lib/app/shell/app_shell.dart` +
  `player_flight.dart`、`lib/pages/nowplaying.dart` + `nowplaying_gestures.dart`、
  `lib/widgets/player.dart`、`lib/widgets/now_playing_controller.dart`，ADR-0039）：
  移动端顶栏播放条是**唯一**迷你播放器（封面 + 歌名/作者 + 播放/暂停 + 下一首 +
  平直进度线；短横屏导航轨 `usesShortRailChrome` 状态例外：整条顶栏撤掉，
  没有顶栏迷你播放器，入口由导轨目的地与播放页承担，见 ADR-0043 / ADR-0039
  追加）。不在播放页恒显示；播放页展开后让位为品牌位，收起后再回来。
  播放页收起高度为 **0**，没有页内迷你条（完整层按最终高度布局、顶部裁剪，
  透明度随同一弹簧进度）；进入播放页（其它一级页 / 底栏 / 顶栏曲目区）总是
  展开（`NowPlayingController.expand()`），收起态只能在页内主动收起后到达。
  展开 / 收起入口（底栏重复点击、顶栏曲目区、圆点、内容下拉、播放器拖拽、
  返回键）统一汇总到壳层 `_requestPlayerExpansion`，由壳层同时发起顶栏 ↔ 播放页
  的共享封面飞行；页面只接收意图并跑高度动画，不自己起第二套飞行。离开播放页
  时展开 / 完整态从页内封面飞回顶栏；窄版式且歌词整页（高度 0）时没有可起飞的
  页内封面，直接对齐两端状态。桌面 / 移动宽版式 `miniCapable = false`：顶栏
  永远是品牌位，播放页始终完整；桌面单栏也不能收起（没有顶栏播放条承接）。
  页面内打开的二级页返回不重置当前 tab；从其它一级页进入时按设置决定是否
  先落歌词页。返回层级：移动端三个一级页（资料 / 发现、收藏、播放）平级，
  只有播放页的歌词整页（高度 0）是页内展开态——第一次返回恢复成正常播放页
  （封面 + 控制、歌词回到下方），正常播放页与其它一级页返回直接退出应用。壳层
  `PopScope` 只在「当前是播放页且歌词整页」时拦，其余交给系统 pop；桌面 Esc 先看
  播放页右栏是否停在队列（是则收队列），否则展开态先收起，其它一级页不再
  「回上一目的地」（保持原命令落点，非播放页 no-op）。
  目的地解析（选中 / 隐藏回退 / 恢复）、上一目的地、展开态与布局能力、
  顶栏播放条可见性与返回裁决收在
  `lib/app/shell/shell_presentation.dart::ShellPresentation`（纯判定，不 import
  widget / page / material）：页面在布局 / 动画落定时经
  `NowPlaying.onExpansionChanged` / `onMiniCapableChanged` 回写展开态与布局
  能力，壳层 State 只负责跑弹簧、发共享封面飞行与搭骨架；
  `NowPlayingController` 只保留 tab / 队列 / 展开请求与 `activeTab`。页面级
  临时状态（收藏多选 / 搜索 / 排序）经 `lib/services/back_ownership.dart` 登记，
  裁定在 `ShellPresentation.handleBack` 里让位——`ModalRoute.onPopInvokedWithResult`
  会把一次返回广播给路由上所有 `PopScope`，没有这层仲裁会同时退页面状态与
  目的地。
- **移动底栏横滑切页与滚动隐藏**（`lib/app/shell/shell_tab_transition.dart`、
  `lib/utils/shell_swipe_model.dart`、`shell_bottom_bar_host.dart`、
  `shell_scroll_hide.dart`、`lib/widgets/shell_swipe_handoff.dart` /
  `shell_handoff_tabs_view.dart`，ADR-0046）：
  只在使用底栏的移动 / 平板骨架（非桌面、非导航轨）接入。页身横滑与底栏 /
  快捷键点击共用同一个过渡会话与 `_tabTransition` 弹簧：按当前可见顺序取相邻
  目的地（跳过隐藏项、首尾不回绕、尊重 RTL 方向），拖动直接写进度、松手按位移
  （页宽 35%）+ 速度（700px/s）确认或返回，动画中可再次触摸接管反向；动画中点击
  第三个目的地沿当前过渡进度连续改道，不先跳到旧目标满进度；视觉是共享轴 X
  （同向 30dp 视差 + 轻度淡入淡出，无缩放 / 旋转 / 阴影，形状配方在
  `shellPageLayerPresentation`），只移动正文。拖动中只布局当前页与目标页；
  目标页在确认前 `selected=false`（`ShellPageVisibility` 停止订阅、不接收点击 /
  焦点 / 无障碍语义），确认时选中与副作用（切页记录、进入播放页展开）各执行
  一次、取消按 `NowPlayingController` 快照回滚待处理请求 / tab / 展开态与切页
  记录（写盘经 `DeviceSettings` 串行链）不产生副作用；减弱动效取消位移与封面飞行
  （点击直达终态）。触感从过渡状态机剥离，只由被接受的点击入口 / 手势确认点经
  `_emitNavigationHaptic()` 发出：确认一次、取消不震动，提交 / 落定 / 回滚 /
  外部重建不补发。
  顶栏 ⇄ 播放页共享封面飞行直接复用 `_tabTransition` 为动画进度，拖动控制副本
  进度、取消回退、确认自然接续；页内封面锚点取剥离页面层共享轴位移的稳态页坐标，
  收起态（歌词整页）离开不触发飞行。仅播放页内部就地展开 / 收起保留独立
  `_morphAnimation`，不叠加第二套页面过渡弹簧。
  嵌套整页横向分页在边界把同一次手势的剩余位移交接给外层：只有资料库可见子
  tab（`ShellHandoffTabsView`，按当前可见子 tab 判断首尾）与播放页内容区
  `PageView` 接入 `ShellHandoffRegion` + `ShellHandoffScrollPhysics`；物理层
  按滚动坐标方向路由用户拖动：内层先滚到边界，剩余位移推进外层；外层进度 > 0
  时反向位移只回收外层、内层钉在边界，只有外层完全收回后的剩余位移才带动内层
  离开边界（此时就地取消外层接管，松手不会凭向外速度误确认外层）；外层首尾无
  相邻可见目的地不交接，内层保留平台边界反馈；可交接边缘不橡皮筋回弹；普通
  轮播 / 横向卡片 / 滑块 / 播放器封面切歌手势不接入。
  设置 › 通用 › 底部导航新增「滚动时隐藏底栏」（`kShellHideBottomBarOnScroll`，
  默认关，`SyncCategory.settings`，经 `NavProvider` 同步 / 重载）；临时显隐
  状态不持久化。`ShellBottomBarController` 维护连续隐藏像素 `[0, 底栏高度]`：
  滚动位移 1:1 推进 / 回露、反向立即生效，控制器只通知 `ShellBottomBarHost`，
  滚动时不重建壳层；宿主按隐藏像素同步收缩槽位并在槽内下移 / 裁剪底栏，正文随
  进度获得空间（安全区为槽位下限），完全隐藏退出布局 / 点击 / 焦点 / 语义（半露
  态也不接受点击）。滚动监听只接受当前页主纵向滚动（非 `outOfRange`，跳过自身
  Scrollable 后不得再有纵向 Scrollable 祖先），拖动打开的会话内惯性继续推动；
  程序滚动 / 下拉刷新 / 边缘回弹 / 横向滚动 / 嵌套内层列表忽略；滚动结束停在半露
  时按最后方向收口到端点（减弱动效直达端点），切页确认、重复点击回顶、打开设置 /
  搜索、播放页展开等交互恢复显示；设置关闭、切到导航轨 / 桌面骨架立即清理隐藏
  状态。
- 取色模型（唯一优先级，见 ADR-0001）：**基础配色**（壁纸 / 自定义，单选）+
  **封面覆盖**（当前曲目已有封面取色结果时用封面 seed 覆盖基础配色，包括
  盖过莫奈；启动恢复态在首帧前用本地缓存预解析；无封面回退）+
  **纯黑**（深色下覆盖 surface 系列，与来源正交可叠加）。
  解析：`封面 > 壁纸图 seed（Linux / Windows；macOS 暂无壁纸读取入口）> 强调色方案 > 自定义` → `applyPureBlackScheme`。
- 封面取色 seed 持久化（`ArtworkPaletteSeedStore`）：键 = 封面内容身份
  （`CoverImageIdentity`：URL + 本地文件 size + mtime），值 = seed。它是可从像素
  重算的派生缓存，只存设备本地，不登记 `SettingsRegistry`、不参与同步 / 备份；
  换设备或清数据只会多一次取色。启动预解析先读 seed，命中直接
  `ArtworkPalette.fromSeed`，不读图片字节、不解码、不跑量化；内存 LRU 与并发
  合并也按内容身份索引，稳态链路随后直接复用。封面命中时启动**不解析桌面壁纸**
  （壁纸 seed 只在封面未命中时按原逻辑解析；代价是本次启动切到壁纸档没有壁纸
  seed，重启或封面未命中时补上）。壁纸的 `loadLocalFile` 不读 / 不写 seed。
- 主题出口：`lib/theme/app_theme.dart::buildAppThemeData(ColorScheme)` 是唯一 ThemeData 构建处，
  并注册语义色扩展 `AppSemanticColors`（success/warning，固定色调、随亮度派生）；
  `ColorScheme` 派生唯一入口 `lib/theme/scheme_builder.dart::buildColorScheme`；
  `lib/app/shell/themed_app.dart` 经 `AnimatedSchemeBuilder`（450ms）平滑过渡方案色，
  两套主题同源重建。
- 封面取色：`lib/services/artwork_palette_service.dart` 是唯一取色入口（像素 → seed →
  双亮度方案 + LRU），由组合根监听 `PlaybackProvider` 触发（任何页面/后台切歌同一链路；
  只有存在消费面时才拉取 / 解码：全局主题跟随封面，或桌面歌词启用且取色来源为
  封面——两项都关闭时切歌只清旧色不请求；省流时本地缓存可取色、未命中保持现色，
  无封面清除回退）。**任何模块不得二次提取
  封面像素**；消费面（桌面歌词 / 海报）按各自的 `SurfaceColorSource` 经
  `resolveSurfaceScheme` 解析（封面方案缺失回退应用主题）。
- 色彩契约：`primary` 只用于交互/选中/强调图形；正文 `onSurface`、次要文本 `onSurfaceVariant`；
  容器配 `on*Container`；状态色走 `AppSemanticColors`（错误用 `scheme.error`）。
  禁止 `Colors.*`/`Color(0x...)` 字面量、`withAlpha/withOpacity`、
  `scaffoldBackgroundColor/dividerColor` 双源属性（`test/architecture/architecture_guards_test.dart` 扫描强制）。
- 当前曲目（曲目列表）：标题 `primary` + 歌名左侧内联三柱均衡器
  （播放中自绘动画（PlayingIndicator 3 柱各周期起伏）/ 暂停时减速后停在
  落定相位，恢复从同一相位平滑加速，不换暂停图标，见
  `widgets/playing_indicator.dart`）。槽位展开 / 收起与标题变色统一由
  `widgets/inline_playing_title.dart::InlinePlayingTitle` 驱动（曲目行 / AI
  轮播卡 / 推歌列表共用）：空间弹簧驱动槽位，透明度与颜色从同一进度派生，
  离场结束前保留离场层；减弱动效时直接落位并静态显示，含播放行的 widget
  测试不要 `pumpAndSettle`；`selected`（多选勾选）优先，
  选中时封面保留、其上盖 `secondaryContainer` 蒙版 + 勾选（不替换封面），
  也不叠播放音柱。队列的「正在播放」小节保留既有高亮，当前曲目同样在
  标题左侧显示音柱。
- 组件：UI 全面使用 `M3E*`；基础件（Scaffold/Text/Icon/Theme 等）来自 `material_ui`
  （M3E 必需依赖，不要试图移除）；禁止 import `package:flutter/material.dart` /
  `package:flutter/cupertino.dart`（`module_layout_test.dart` 扫描强制），组件 import
  用 `package:material_3_expressive/material_3_expressive.dart`。
- **共享基础件**（新页面优先复用；旧页面按迁移推进，现有组件继续可用）：
  `lib/theme/app_spacing.dart`（纯 4/8/12/16/24/32 间距 token 与 `EdgeInsets`
  构造助手，不依赖 widgets）；`lib/widgets/app_page_padding.dart`（`appPagePadding` /
  `appPageHorizontalPadding` 响应式页边距解析）；`lib/widgets/app_card.dart`
  （`AppCard` 表面角色 primary/grouped/quiet/accent/hero + 内边距档位
  compact/standard/hero，可用 `paddingOverride` 表达 0 或不对称内边距；
  `AppPanel` 浮层容器，`AppTapSurface` 透明交互壳；纯黑模式自动补
  `outlineVariant` 细边框，圆角与高程取卡片主题）；`lib/widgets/app_section_header.dart`
  （section/settings/overline 三种标题角色，`Semantics(header: true)`）；
  `lib/widgets/app_state_view.dart`（`AppStateView` 空/失败态与 `AppLoadingView`
  加载态，矮视口退化、减弱动效降级）；`lib/widgets/app_inline_notice.dart`
  （info/success/warning/error/muted 行内提示，容器与前景成对）；`lib/widgets/app_metric_tile.dart`
  （数字指标卡，复用 `statisticsMetricTileMinHeight` 与 `emphasizedTypeScale`）。
  新基础件不往 `test/architecture/architecture_guards_test.dart` 白名单加条目。
- 滚动条统一走 `lib/widgets/app_scrollbar.dart::AppScrollbar`（包装
  `M3EScrollbar.interactive`：覆盖式 8dp 轨道、拇指常显，拖拽 / 点轨道按
  0..1 分数换算滚动偏移）；不要再直接使用 `material_ui` 的 `Scrollbar`。
- 可点击封面统一走 `lib/widgets/cover_tap_target.dart`（透明 `M3ECard` 状态层：
  hover / press / 焦点环 / 键盘激活）；页面只保留封面裁切与打开原图。
- **二级页 chrome**：`ResponsiveNavigation.showSecondaryPage(title:, body:)` 收口
  窄屏全屏（`M3EAppBar.top`）与宽屏 `M3ESideSheet`。页面用 `embedded: true` 只出
  正文（不带 Scaffold / AppBar），两种 chrome 由宿主提供；宽屏宽度用
  `M3ESideSheetTheme.copyWith(width/maxWidth)` 覆盖到详情页档位（平板 520 /
  桌面 720，包内默认上限只有 400），body 外包透明 `Material` 补 ink 祖先并补
  键盘 bottom inset。**弹层内页面是另一套骨架**：设置、AI 推歌及其子页使用
  `AppSheetPage` / `SettingsSubPage`（`lib/widgets/settings/settings_subpage.dart`）
  的固定 `AppSheetHeader` + `Expanded` 滚动正文，不再用整页 `Scaffold + M3EAppBar`；
  左侧按钮按当前层级自动解析（首屏关闭、子页 / 嵌套弹层返回），与系统返回和预测返回
  共用 `ModalChromeScope.popCurrentLayer`（ADR-0047）；设置域之外仍走
  `showSecondaryPage`。
- **二级页详情 chrome**：详细 tab 子页（评论 / 本地数据 / 换源 / 专辑 / 歌手）统一走
  `lib/widgets/detail_page/detail_page_chrome.dart`：detail 页边距 12/16/24/24、40 紧凑曲目头、
  96 hero 头、次 tab 栏、统一空/错/加载态；侧滑二级页默认 720，本地数据不再单独 520；
  根详细 tab 仍在播放页内容区，常规 24 / 紧凑或短横屏 16 边距。发现详情 / 专辑 /
  歌手独立页的 AppBar 标题走 `detail_page_title.dart::DetailPageTitle` +
  `PagedTrackCollectionBody.appBarTitleVisible`：头部 Hero 可见时留空（保留
  `Semantics` 页面名），滚过真实头部高度后显示标题，避免同屏重复；评论 / 换源 /
  本地数据沿用宿主外层固定标题与 40 曲目条。简单弹层正文统一走
  `lib/widgets/simple_modal_body.dart`，曲目类弹层（音质 / 来源）顶部带 40 曲目头、
  内容 16 内边距；列表型动作行统一 `M3EListItem`，封面选择保留预览 + 按钮形态。
- **详情页封面头与播放全部**：专辑 / 歌手 / 发现详情的 96dp 封面头与「播放全部」
  分裂按钮收在 `lib/widgets/detail_page/detail_cover_header.dart`
  （`DetailCoverHeader` / `DetailPlayAllSplitButton`）。封面一律按 96dp 容器算
  `memCacheWidth`；方形 16 圆角、圆形 `ClipOval`，`CoverTapTarget` 只在封面非空时
  出现并与裁切同形，点击经 `showCoverViewer`（副标题 / 保存基名缺省跟随标题）。
  按钮尾部菜单顺序固定为「随机播放全部」在前，「加入列表」仅在 `onAddToLibrary`
  非空时出现——发现详情的导入入口留在 AppBar，不做事头双入口。页面不再各自拼
  封面与菜单：漏掉解码尺寸或改错菜单顺序不可能只发生在某一个入口。
- **页面型弹层与简单弹层**：所有共享弹层（`showAppSheet` / `showSimpleModal` /
  `showPageModal`）与弹层内页面共用 `lib/widgets/app_sheet.dart` 的
  `AppSheetHeader`（`fullScreenHeaderHeight` 64dp / `titleLarge` 单行省略 /
  `M3EDivider` / 不透明表面）；页面型弹层（设置、AI 推歌及其子页）再套
  `AppSheetPage` 骨架：固定顶栏 + `Expanded` 正文，不叠加页面级状态栏 inset；
  左侧首屏关闭（X），弹层内子页与从弹层内再开的弹层为
  返回箭头，点击只退当前层。`showPageModal` 窄屏 `M3EBottomSheet`、宽屏
  `M3EDialog.show` + `PageModalCard`（`M3ECard` 取 `M3EDialogTheme` 的圆角 /
  elevation / scrim；容器色取 `surface`）；宽屏与窄屏使用同一顶栏，不按平台分别决定
  关闭入口。简单弹层（含定时关闭 / 来源分享）窄屏底部弹层、宽屏 `PageModalCard`，
  同样带固定顶栏。菜单 / 选择器 / 来源分享仍走 `showSimpleModal`；统计日明细走
  `showAppSheet` + `AppSheetHeader`（`AppSheet` 正文，不是 `AppSheetPage`），以日期
  作为顶栏标题；弹层内页面不得再用整页 AppBar（守卫见
  `test/architecture/sheet_back_guard_cases.dart`，ADR-0047）。
- **排序**：三处 `ReorderableListView`（`lib/widgets/settings/settings_reorderable_rows.dart`、
  `lib/pages/favorites.dart`、`lib/widgets/collection_track_list.dart`）是长期例外——
  `material_3_expressive`（版本见 `pubspec.yaml`）未公开导出 `M3EListReorderHost` /
  `M3EListReorderExclude`，公开的 `M3EList(reorder: true)` 会二次包裹行并顶掉行尾
  操作；保留显式手柄与 `itemExtent`，白名单在
  `test/architecture/architecture_guards_test.dart`。
- **排版**：UI 一律 `context.typeScale`（`lib/theme/m3e_context.dart`），强调位
  （品牌名 / 播放页标题 / 收藏合集标题）用 `emphasizedTypeScale`；不直接读
  `ThemeData.textTheme`、不写 `w600/w800/w900`；护栏
  `test/architecture/architecture_guards_test.dart`（海报服务无 context，字号走固定
  设计稿，但字重仍只用 w400 / w500 / w700 档位）。
- **已知例外**（`m3e_component_usage_test` 白名单）：3 处 `ReorderableListView`；
  2 处 `SelectableText`（M3E 无可选文本件）；热力图 `Tooltip`（需要 400ms wait，
  `M3ETooltip` 无 wait API）；M3E 弹层（含 `app_sheet.dart` 共享宿主）/ 歌词滚动区 /
  全局搜索遮罩 / 音量面板 / 壳层底栏的透明或容器 `Material`（补 ink 祖先 / 浮层表面，
  不是可点组件）；
  全局搜索自建 route（pitfalls #57）。
- 动效：**spatial（位置/尺寸/形状/缩放）走 motor 弹簧**——token 取
  `M3EMotion.*` / `MaterialSpringMotion.*`，落定统一 `snapToEnd`；
  **effects（透明度/颜色/文本）保持时长+曲线**，与 spatial 同帧耦合的透明度
  从同一份弹簧进度派生并截断 0..1（effects 不过冲）。共享元素飞行（顶栏⇄播放页）
  用 `aospSpatial` 无过冲弹簧并在落定帧零速度交接；不要再用
  `AnimationController` + `Curves`/`SpringSimulation` 手搓 spatial 运动
  （交互细节见 `docs/pitfalls.md` #21）。壳层 tab 过渡的控制器是
  `BoundedSingleMotionController` + `M3EMotion.expressiveSpatialDefault`
  （`snapToEnd`；`shellPageLayerPresentation` 消费处 clamp 0..1），形状配方（共享轴
  X 位移 + 淡入淡出，无缩放）仍在 `shellPageLayerPresentation` 的 Curves 里；
  页面过渡与播放页共享封面飞行共用同一进度，不另起第二套弹簧。Android 页面栈
  使用酷安式横滑预测返回（ADR-0050）：纯配方集中在
  `lib/theme/page_deck_motion.dart`（顶页 1:1 整屏横滑 + 设备圆角恒定，父页
  0.25W 视差 + 0.5×(1−p) 主题 scrim），程序化 push / pop 共用同一横滑模型
  320ms，单条路由的手势 / 落定时机收在 `PageDeckRouteSession`（host / 时钟可注入），
  预测返回跟手 / 提交 / 取消由 `PageDeckSession` 快照同帧驱动顶页和父页
  （提交约 300ms `emphasizedDecelerate` 满宽离场，取消 `expressiveSpatialDefault`
  弹簧回位），减弱动效取消预演与落定。歌词页行高亮 / 翻译展开是 effects
  （`medium1` / `short4` + emphasized 曲线），自动滚动用 `long4` +
  `emphasizedDecelerate`；effects 时长 / 减弱动效统一经
  `lib/theme/motion_policy.dart`（`reduceMotionOf` / `effectDurationOf`）收口
  （减弱动效零时长，自动滚动直接落位）；网络封面 `AppNetworkImage` 显式覆盖
  `CachedNetworkImage` 默认 500/1000ms 淡入淡出，走 `short4` / `short2` +
  emphasized 曲线。翻译展开只为当前行播放（其余行零时长硬切）。音量浮层 /
  收藏页多选栏也走这套收口：浮层缩放是 spatial 弹簧、透明度从同一进度截断
  0..1；多选栏与页头同高交叉淡入淡出（effects 时长 + 曲线，离场层
  `IgnorePointer`）。
- 滚动边缘渐隐：唯一实现是 `lib/widgets/scroll_edge_fade.dart`
  （`FadeEdge.top` / `bottom` / `left` / `right`，surface 覆盖层，**不是**
  `ShaderMask`——后者会给整块内容建 saveLayer）。横向滚动用
  `HorizontalScrollEdgeFade` 包装器（按 `extentBefore` / `extentAfter` 只在可继续
  滚动侧显示，局部 `ValueNotifier` 驱动覆盖层，不重建内容；歌单标签横向行已接入，
  右渐隐常驻条件显示）。使用点：播放页顶部圆点带、歌词页顶部 chrome、歌词页
  底部（画在 `M3EFabMenu` 之前，只压歌词不压可点胶囊）、钉住表头下缘
  （`paged_track_collection.dart`，12dp 同时就是表头与首行的间距；layering 理由
  见 `docs/pitfalls.md` #106 / #107）。调用点不要再手写 `LinearGradient`。
- 内容身份切换（曲目文本块 / 骨架 / 失败态 / 正文）统一走
  `lib/widgets/cross_fade_swap.dart`：effects 时长 + emphasized 曲线，保留离场层
  做同进度交叉淡化（两层不透明度严格互补，离场层 `IgnorePointer` +
  `ExcludeSemantics`，落下即丢弃）。顶栏 / 底栏的歌名作者换曲用
  `CrossFadeMode.fadeThrough`（旧层先淡出、新层后淡入）：槽窄且新旧标题完全
  重合，同进度交叉会让两串字叠在一起；顺序交接保证任何一帧都不会两层同时
  清晰可读。不要在调用点写 `AnimatedSwitcher`（只给 `icon_swap.dart` 的图标切换用）。
- 加载骨架：`lib/widgets/skeleton.dart` 是唯一实现（`SkeletonPulse` /
  `SliverSkeletonPulse` + `SkeletonBlock` / `SkeletonRow` / `SkeletonGridTile`）。
  网络优先的首屏（发现详情、歌单 tab）用骨架而不是居中转圈；骨架的列数 / 行高
  必须取与真实版式同一份计算，加载完成后不跳版式。
- 下载任务行（`downloads_manage_page.dart`）运行中用
  `M3EProgressIndicator.linearWavy`；总长未知（服务端无 `Content-Length`）时不出条
  （避免 0% 空轨道被读成卡住），减弱动效回落 `linear`。百分比文案仍由
  `downloadTaskStatusLabel` 唯一生成，进度条自身 `ExcludeSemantics`（不重复播报）。
- 形状：圆角只用 `M3EShapes` 档位（xs 4 / sm 8 / md 12 / lg 16 / xl 28 / full）；
  胶囊写 `const BorderRadius.all(Radius.circular(M3EShapes.full))`（包内没有
  `radiusFull` 常量）。由尺寸推导的圆角（`height / 2` 等）不受限；护栏
  `test/architecture/architecture_guards_test.dart`。
- 设计统一（批次收敛口径）：页面/子页边距统一走 `lib/widgets/app_page_padding.dart`
  的 `appPagePadding`；设置域首屏、子页、统计 / 年度报告 / AI 页共用
  `settingsPagePadding`（modal 响应式 12/16/20/24，顶部 16 / 底部 32）。设置首屏
  使用固定 `AppSheetHeader`「设置」+ 关闭 / 嵌套返回，标题不再随滚动正文移动；
  各设置子页为返回 + 标题 + 原有 actions；设置里的嵌套弹层从弹层内打开时左侧为返回，
  点击只关该弹层。设置行中性图标用低强调
  `surfaceContainerHigh + onSurfaceVariant`，语义 tone / 危险 / 选中才用成对容器色；
  禁用透明度统一 `kSettingsDisabledOpacity`。统计页顺序为「工具区（范围 + 年度
  入口）→ 汇总指标 → 热力图 → 榜单 → 采集开关设置区」，列数按局部内容宽决定；
  年度报告与统计共用 `AppSectionHeader` / `AppCard` / `AppMetricTile`。AI 页
  分区标题走 `AppSectionHeader`，错误合并为单条 `AppInlineNotice`，状态区 / 进度带
  拆在 `widgets/ai_dj_*`；弹窗宽度走 `settingsDialogWidth`，清空配置 / 记忆走危险
  语义。音源页错误只展示映射后的用户文案（不展示 `$e` 与内部 source key）。提示
  统一经 `lib/widgets/app_message.dart` 的 `showAppMessage` / `showAppMessageFor` /
  `showAppMessageWith`（优先 `NotificationService`，无 ProviderScope 或测试环境回退
  `M3ESnackbar`；全仓不再直接调用 `M3ESnackbar.show`）。
  发现 / 收藏 / 歌单 / 全局搜索共用 `ChannelSearchBar`（无 chip 变体支持
  `leading` / `trailing`），搜索辅助与 docked 结果面共用 `AppPanel`；键盘游标
  高亮用独立的 `highlighted` 状态，不复用多选 `selected`。队列空态 / 收藏 / 搜索
  空错加载统一走 `EmptyState` / `AppStateView` / `AppLoadingView`；歌词取词中
  使用 `lyrics_loading_skeleton.dart` 的同版式骨架。只读状态行 / 紧凑日志行统一走
  `lib/widgets/settings/status_row.dart`（`SettingsStatusRow`：标准 56/72dp、40dp
  图标槽；compact 44/48dp、32dp 槽 + 20dp 图标；语义 tone 与禁用透明度同设置行），
  诊断 / 同步日志 / 听歌记录 / 账号 / any-listen 不再自绘行骨架；`showAppMessageWith`
  与 `showAppMessage` 统一提示出口。弹窗基础设施收在 `lib/widgets/app_dialogs.dart`
  （`AppFormDialog` / `showAppFormDialog`、`showAppConfirmDialog`、`AppDialogActions`：
  统一 `appDialogWidth`、root navigator 语义、提交防重入、正文下方错误位、取消 text +
  确认 filled；危险确认走 error 文本）与 `lib/widgets/app_sheet.dart`
  （`showAppSheet` / `AppSheet` / `AppSheetHeader` / `AppSheetPage` /
  `ModalChromeScope`：统一固定顶栏、层级感知的关闭 / 返回动作、局部布局档位、
  焦点恢复、安全区去重、键盘 inset）；`showSettingsSelectDialog` / `showAppSelectDialog`
  共用列表式单选弹层；音源脚本与链接导入改为同弹层分步确认（保留输入与二次免责确认）。
  `SimpleModalBody` 标准内边距为 16/8/16/16，正文不再自行包 `SafeArea`；
  `poster_style_sheet` 窄宽堆叠、`sleep_timer_sheet` 窄宽单列。弹层 / 提示 / 卡片 /
  弹窗的直连出口由 `test/architecture/design_usage_cases.dart` 守卫（U1 裸
  `M3EBottomSheet.show`、U2 直调 `M3ESnackbar.show`、U3 裸 `M3ECard`、U4 直调
  `M3EDialog.show`）：白名单只保留共享宿主 / 表面组件，业务代码新增直连或陈旧条目
  都会让守卫失败。
- 设置页（ADR-0027 / ADR-0033 由 ADR-0044 修订，首屏顺序与标题层级由
  ADR-0052 重整）：首屏 9 个语义分区（外观 / 播放 / 通用 / 歌词 /
  音源与在线服务 / 曲库与存储 / 数据与同步 / 桌面〔仅桌面〕/ 关于），
  不设纯目录子页，也没有全局「高级设置」出口；同一域只在一张卡，卡内按「常用 →
  少用、开关 → 入口」排序，低频项回域或进同域子页：字体与默认封面进外观子页、
  淡入淡出 / 智能随机 /「回到播放页时显示歌词」（默认开、跟人走，只在从其它
  一级页进入播放页时生效）进播放细节子页、加入位置回曲库卡、震动与应用名称回通用
  卡、窗口记忆回桌面卡、省流音质上限与仅用已缓存封面在省流开关开启时原地展开、
  更新信息地址与下载镜像进更新子页「更新源」分区。纯黑背景在强制浅色时隐藏行但
  保留值；「启动时打开」合并原「记住上次页面」与启动页为单一选择（选项为上次停留
  的页面 + 可见一级页；恢复意愿存 `kShellRestoreLastDestination`，首页与导航顺序 /
  隐藏合并存在 `kShellNavLayout`，隐藏首页显示生效兜底页并在选择时规范化写回）。首屏目标 ≤30 行、每卡 ≤7 行：下载设置 / 下载管理 / 缓存管理合并为
  「下载与缓存」，通知·锁屏与车机歌词并入「歌词与输出」；「开关打开才出现」的
  从属行用 `SettingsReveal`（AnimatedSize，减弱动效零时长），卡内行形状只按可见行
  计算。副标题只写状态、后果、权限或不可逆提示，不解释实现。
  各卡的可选子系统与平台能力（同步 / 统计 /
  歌词输出 / 托盘…）由
  `lib/widgets/settings/settings_section_availability.dart::SettingsSectionAvailability`
  一次解析成不可变快照，卡片只读行可见性，值订阅仍留在行内；
  分组标题 + 分段卡片行：首屏域卡经 `SettingsSectionCard.icon` 使用带主色图标的
  `section` 角色标题（`titleMedium + onSurface`，缩进与行首图标对齐），设置子页
  不传图标保持紧凑 `settings` 角色；首屏域卡经 `SettingsSectionGrid` 使用 32dp
  网格间距（子页分区间距仍 24dp），宽屏左列 `{0, 1, 2, 3}`
  （外观 / 播放 / 通用 / 歌词）、右列为内容与系统卡。歌词卡固定「歌词与输出」在前、
  「桌面歌词」按能力在后。行表面统一走共享的
  `lib/widgets/card_list_surface.dart`
  （`CardListSurface`：静止内 4dp / 首末外侧 16dp、hover 12dp、press 16dp，
  expressive spatial 形状弹簧；`TrackRow`、设置行、AI 推荐卡同一套形状语言），
  行间 `cardList.gap`、位置由 `SettingsSectionCard` 下发（`SettingsRowPosition`），
  排版走 `M3ETypeScale`、不写死字号字重；统一行组件入口是
  `lib/widgets/settings/settings_tiles.dart`（barrel），实现拆在
  `lib/widgets/settings/tiles/`（Nav / Switch / Info / Value / Choice / Select /
  Slider / ColorValue），行骨架（图标 / 标题副标题 / 行尾间距 /
  禁用态）由 `tiles/settings_tiles_support.dart` 的 `SettingsTileRow` 下发，行尾动作图标统一
  20dp；按值类型选型：bool → Switch、
  2–3 项短枚举 → Choice（行内分段，显式宽度，防 `M3ESegmentedButton` 零宽溢出；
  短标签行可配逐项图标——选中段的对勾替换图标，M3E 选中形态）、
  4 项及以上或动态选项 → Select（标题 + 当前值行，点开统一单选弹层；默认播放模式 /
  启动时打开 / 默认音质 / 淡入淡出都走这一形态，不按宽度自动切换形态；极窄宽度 /
  大字号下当前值换到标题下方）、区间数值 → Slider、
  大范围绝对量（缓存上限）→ Value + 输入弹层（带常用预设）；
  确认层的危险动作走 `settingsDestructiveAction`（error 文字），取消是普通
  text，危险动作不再占用 filled 主按钮；
  子页（音源 / 底部导航 / 备份与恢复 / 字体与默认封面 / 播放细节 / 歌词与输出〔含
  通知·锁屏 / 车机蓝牙 / 高级〕/ 桌面歌词〔含高级〕/ AI 推歌 / 下载与缓存 / 统计 /
  同步 / 更新〔含更新源〕）经设置弹层壳
  （`lib/widgets/settings/settings_sheet.dart`，内部 Navigator 由
  `lib/widgets/modal_page_navigator.dart` 提供）在同一弹层内 push
  （`openSettingsSubPage`）；发现页打开的 AI 页弹层也使用同一个壳，
  AI 页内部的推荐偏好 / 历史同样在弹层内 push；省流模式不单开
  子页，开关与生效子项并回首屏「音源与在线服务」分区。音源管理页（`sources_page.dart`）
  与 any-listen 页同样使用这套设置行组件与分段卡片行距。系统返回先退子页、
  再关弹层：窄屏底部弹层由 `showPageModal(onDismissRequest:)` guard 读取
  内部 Navigator 的 `canPop()`（M3E 弹层宿主会给层内所有 PopScope 回调发 didPop=false
  并请求关闭，必须由 guard 挡下）；宽屏页面弹窗是 `M3EDialog.show` + `PageModalCard`，
  返回仍由弹层壳自己的 `NavigatorPopHandler` 先退子页。弹层内页面统一使用
  `AppSheetPage`，顶栏返回按钮经 `ModalChromeScope.popCurrentLayer` 与系统返回 /
  预测返回提交执行同一个当前层动作。
  弹层内 dialog 挂在 root navigator（`M3EDialog.show` 语义），关闭须显式
  `rootNavigator: true`。
- 页面过渡 / 预测返回：Android 侧统一挂共享 Page Deck builder
  `PageDeckTransitionsBuilder`（`lib/theme/page_deck_transition.dart`，
  `buildAppThemeData` 在 `const PageTransitionsTheme().builders` 上只覆盖
  `TargetPlatform.android`，其余平台保留默认 map；`test/theme/predictive_back_cases.dart`
  钉住挂载与 `delegatedTransition`）——手势跟手预览只由共享实现插入的 detector
  提供，换成普通 builder 会静默退化成「能返回、无预览」
  （`WidgetsBinding._handleCommitBackGesture` 无观察者时走 `handlePopRoute`）。
  纯运动模型在 `lib/theme/page_deck_motion.dart`，按 Coolapk 实测规格：
  顶页 `offsetX = direction × width × p` 1:1 整屏横滑（预测手势按 Android
  物理像素 `touchOffset` 的绝对位置与 `physicalWidth / physicalLeft = logical *
  dpr` 归一化 p：左缘 `(x-left)/width`、右缘 `(left+width-x)/width`，无
  touchOffset 才退回系统 progress；退场视觉方向只由 `Directionality` 决定，
  LTR 恒 `+1`、RTL 恒 `-1`，`swipeEdge` 只决定进度从哪侧归一化，程序化同方向）；
  无缩放 / 纵向位移 / 整页淡出 / 投影；过渡期间恒定
  裁剪设备显示圆角（`MediaQuery.maybeDisplayCornerRadiiOf`，不可用回退
  `M3EShapes.extraLargeIncreased` 32dp），弹层内子页用 `M3EShapes.large` 较小
  上限恒定裁剪；父页 `-direction×width×0.25×(1-p)` 视差 + 主题 scrim
  `0.5×(1-p)`（无缩放 / 下移 / 错峰）。程序化 push / pop 共用同一横滑模型
  （`p = 1 - M3EMotion.emphasizedDecelerate(animationValue)`，320ms，不再使用
  FadeForwards）。提交连续性由按 Navigator 共享的 `PageDeckSession`
  （`SnapshotSource` 快照 + `SnapshotSignal`）驱动；提交约 300ms
  `M3EMotion.emphasizedDecelerate` 从松手位置滑到满宽离场、父页视差 / 遮罩同步
  归零（路由总时长 320ms 保留终帧）；取消用 `M3EMotion.expressiveSpatialDefault`
  弹簧带速度回 p=0；提交首帧不因 `route.animation` 跳回而跳帧；减弱动效取消
  预演 / 落定直达结果。Material→Material 与混合路由栈父页都由
  `buildTransitions` / `delegatedTransition` 的真实 `secondaryAnimation` 驱动同一
  父页视差 / 遮罩层，预测期间切到共享会话进度，不丢动画、不双重变换；共享实现与
  `buildAppThemeData` 放在 `lib/theme/`（不放 widgets，避免 theme 层反向依赖；
  `test/architecture/layering_test.dart` 守卫）。
  `<application>` 与 `MainActivity` 两处都声明 `enableOnBackInvokedCallback="true"`
  （Android 15+ 以 activity 级值为准，部分 OEM 忽略 application 级）。
  跟手预览还要求系统真的往 Dart 派发 progress：部分 OnePlus / ColorOS 机器只给
  `progress=0` 的事件（flutter#185257），那种机型只能退化成「松手返回」，不要
  为此改主题 / 弹层宿主，见 `docs/pitfalls.md` #108。
  由此根导航器上 push 的页面（二级页）都有预览。M3E 的弹层类表面（底部弹层）由包内
  宿主自实现预览：宿主自己当手势观察者，guard（`onDismissRequest`）非空时也接管
  （material_3_expressive ≥ 1.1.7），提交后交给 guard 裁决——guard 拒绝则预览回弹、
  表面留在原位；1.1.6 及以下宿主在 guard 非空时直接放弃手势，那条链路会静默退化成
  「无预览」的普通返回，故依赖下限 1.1.7（当前版本见 `pubspec.yaml`，原因见其注释）。
  二级页宽屏侧滑走 `M3ESideSheet.show`、页面型弹窗走 `M3EDialog.show` 路由，scrim /
  弹簧 / 键盘 inset / 关闭手势都由 M3E 宿主处理；自建 route 只剩全局搜索遮罩。
  嵌套 Navigator（设置 / AI 页弹层内层）同样在 Android 挂载共享
  `PageDeckTransitionsBuilder`（`modal_page_navigator.dart` 传入弹层作用域参数）：
  承载表面色（移动端底部弹层 `containerColor` / 宽屏卡片 `surface`）只在
  `ModalPageNavigatorShell` 的 Navigator 外层 `ColoredBox` 兜底一次，不落回默认
  `ColorScheme.surface`，每条路由的过渡包装保持透明（不盖住父页）；父页 scrim 在
  父页 Transform 内跟随其可视范围；顶页外层用不绘制像素的 `Listener` 命中遮挡，
  防止 push / pop 转换期间点击漏到下层；作用域裁在弹层 / 卡片内且最大圆角收小
  一档；只在 `内层路由 isCurrent && popGestureEnabled && 内层 Navigator 还能 pop &&
  弹层路由仍是顶层` 时接管。框架会把一次手势派发给**所有**返回 true 的观察者，
  不做归属判定就会和内层子页 / 最上层 dialog 各退一级。弹层宿主把
  `ModalNavigatorBackCoordinator` 作为 `BackGestureObserver` 登记到
  `BackOwnership`，每轮手势开始与提交 / 取消后的微任务由登记表统一通知，
  归属结果传给弹层的动态 `M3EBottomSheetTheme`：
  - 子页手势：弹层 `predictiveBackShrinkX/Y` 归 0，只显示与 push 一致的 Page Deck
    页面过渡；提交只退子页，弹层保留（guard 读 coordinator 返回 false）。
  - 首屏手势：弹层正常收缩，提交关闭弹层。
  协议本身由 `test/collection_test.dart` 直接覆盖
  （含微任务重置时机）。
  页面内状态、自建路由预览与 Page Deck 路由过渡统一接入根作用域注入的
  `BackOwnership`（`lib/services/back_ownership.dart`）+ `PredictiveBackClaim`
  （`lib/services/predictive_back_claim.dart`）+ `PredictiveBackRegion` /
  `PredictiveBackRoutePreview`（`lib/widgets/predictive_back.dart`，ADR-0047）：
  它是页面级与路由级手势的唯一共享观察者，在每次 start 时按「当前能否接管」+
  优先级 + 登记顺序固定唯一拥有者，只有最上层、最当前的动作接收进度；
  提交只执行该动作一次，
  取消把预览进度归零并调用收尾，提交前不修改业务状态。资料库搜索、收藏多选 / 搜索 /
  排序、播放页歌词整页、引导非首步都经 `PredictiveBackRegion` 驱动视觉进度
  （搜索露出浏览态、收藏模式头部交叉退场、歌词整页驱动高度控制器、引导回上一步）；
  对话框 / 宽屏页面弹窗 / 全局搜索遮罩经 `PredictiveBackRoutePreview` 缩放淡出，
  带 `onDismissRequest` 或未保存拦截的路由不启用提前预览、提交仍走确认流程。
  实测回归在 `test/widgets/sheet_back_test.dart`；占用手 / 弹层入口 / 弹层内
  AppBar、`PopScope` 与页面过渡 builder 白名单由
  `test/architecture/sheet_back_guard_cases.dart` 守卫；Page Deck 设计见 ADR-0048。
- 图标：统一圆角风格 `Icons.*_rounded`（不用 `Icons.adaptive.*`，不混 `_outlined`/基础实心）；
  唯一例外 `library_music_outlined` / `music_note_outlined`（资料库与音符的未选中
  半对：没有圆角空心字形）。
  `test/architecture/architecture_guards_test.dart` 扫描强制。**同一按钮的状态图标切换**统一走
  `lib/widgets/icon_swap.dart::IconSwap`（150ms emphasized 交叉淡入 + 0.85→1 轻微缩放、
  减弱动效跳变），不要在调用点裸写 `AnimatedSwitcher`；底部导航 `icon↔selectedIcon`
  由包内 `M3ENavIconScale` 负责，不要再叠。
- 弹层观感差异（M3E 统一 inverseSurface Snackbar、无红底错误色、`M3EDialog` /
  `M3EBottomSheet` / `M3ESideSheet` 圆角与 spring 入场）属预期，不是 bug。
- 播放页操作按作用对象分三域（见 ADR-0007）：**歌词域**（会话 / 来源 / 展示 / 导出）
  在歌词页，操作收敛为底部右侧 `M3EFabMenu`（换源 / 复制歌词 / 歌词海报 /
  显示设置四项固定顺序；手动滚动暂停跟随时「居中当前行」只追加为第五项；
  无曲目隐藏）——`position: right`
  让胶囊自右缘生长、右边缘对齐，项文案统一取「动作 + 对象」的短名（3–6 字）；
  **曲目域**
  （身份 / 渠道 / 音质 / 本地数据 / 评论）在歌曲信息页，段落顺序 =
  操作（评论 / 定时关闭 / 换源）→ 本地数据（两档状态 / 下载转存 / 缓存清理）→
  信息（音质：只显示本次档位，点开列出全部可用档位并切换 / 专辑 / 来源 /
  歌词来源）；**播放域**（收藏与播放模式常显在播放器进度排右侧，模式点按
  循环；定时在信息页）。歌词显示设置只走歌词页 FAB；队列页没有顶部溢出菜单
  （队列级动作只剩行内 ⋮；「存为列表」随 ADR-0030 移除）。
  曲目级操作的打开编排（能力位、守卫、换源页 tab）唯一实现在
  `lib/widgets/track_actions.dart`；单曲本地数据在
  `lib/pages/track_local_data_page.dart`（读取唯走 `TrackLocalDataService`，
  两档词表见 ADR-0008），缓存内容变更经 `CacheService.revision`、下载记录经
  `DownloadRecords` 通知跨页刷新。
- 列表行统一走 `lib/widgets/track_row.dart`（队列/收藏/历史/本地歌曲/发现/搜索结果共用）：形状按 M3E 列表规范
  （静止内 4dp、首末外侧 16dp；hover 12dp；press/选中 16dp），带 expressive spatial 弹簧
  morph；分段列表用 `cardList.gap`（2dp）行距、
  `itemExtent = TrackRow.extentOf(context, tableColumns: …) + gap`，
  列表一律懒构建（发现详情滚到底自动加载下一页）。不要改回 `M3EListItem`（原因见 pitfalls #20）。
  收藏 / 历史 / 本地歌曲 / 自建列表 / 智能列表共用一份列表脚手架
  `lib/widgets/collection_track_list.dart`
  （顺序列表 / 重排模式、搜索空态、行动作入口：触摸端行尾 ⋮ / 桌面右键菜单，
  动作词汇 `RowAction`）；行高与 `itemExtent` 同源走共享
  `lib/widgets/row_extent.dart`（大字体按字阶行高增长，M3E token 为最小值）；
  空态配方统一在 `lib/widgets/empty_state.dart`（图标 40 + 文案 + 可选行动，
  收藏 / 资料 / 发现共用，居中与页边距由调用方包一层），滚动位置簿记在
  `lib/widgets/collection_scroll_bookkeeping.dart`（调度器可注入，脱离 widget 树可单测），
  页内过滤 / 排序口径在 `lib/utils/collection_row_query.dart`。
- 曲目行操作动作与入口：动作词汇 / 条目映射 / 两平台入口在
  `lib/widgets/row_actions.dart`（`RowAction` 回调不可空；`rowMenuEntries` /
  `rowMenuSelection` 是动作 → 菜单条目的唯一映射；触摸端 `RowActionMenuButton`
  常显 ⋮，桌面端 `rowActionsAtPointer` 给行表面右键回调）。低层菜单面
  `lib/widgets/track_actions_menu.dart`：触摸端锚点固定 standard 图标按钮且语义走
  `semanticLabel`；桌面端行尾无 ⋮、行表面右键在鼠标落点弹同一份菜单
  （`showTrackActionsMenuAtPointer`：零尺寸锚点 + root overlay 坐标换算，贴边由
  M3E placer 夹取）；条目一律「leading 图标 + 文案」，收藏这类开关态用图标 +
  文案表达（选中即关菜单，不留勾选态）。动作定义（收藏 / 加入列表 + 公共动作
  加入队列 / 下载 / 评论 / 专辑 / 歌手 / 分享 + 队列编辑）见
  `lib/widgets/track_menu_tile.dart` 与 `lib/widgets/track_row_actions.dart`：
  公共动作按能力位过滤（下载只在可用且未下载 / 无进行中任务时出现），
  菜单顺序统一、移除 / 删除类固定最后。收藏域的行适配（歌手页 / 专辑页）走
  `lib/widgets/favorite_track_tile.dart`；收藏页合集的行动作由
  `lib/widgets/collection_track_list.dart` 的 `buildCollectionRowActions` 从
  投影器的动作声明 + 接线编译（接线缺席的动作不出现），再与公共动作合并；
  触摸端统一经行尾 ⋮、桌面端经 `rowActionsAtPointer` 作右键菜单。队列行额外
  提供「下一首播放 / 上移 / 下移 / 移出队列」：用 `upNextIndices` 的真实队列
  下标发命令，随机模式与列表循环回绕行只保留「移出队列」，当前曲目不可编辑。
  点行播放同样用真实下标（队列允许重复曲目，按 id 反查会串到第一项）；队列
  空态按「有没有当前曲目 + 模式」区分，`upNext` 为空不等于队列为空（最后一首
  / 随机轮末 / 单曲循环都有当前曲目但后面没有待播项）。
- 按钮选型（按作用对象与意图，已按 M3E 实测校正）：
  - 同一批对象的 2–3 个平级动作 → `M3EButtonGroup`（`standard` 间距；命令式动作
    组级统一 `tonal`，把 `selectedIndex` 恒留空、回调里直接分发，避免留下选中态）。
    图标 + 文案是常态；只给图标（如合集弹层标题行的新建 / 导入）或只给文案都可，
    icon-only 动作按方形静止宽渲染（sm 40×40）；**图标按钮的语义一律走
    `semanticLabel`、不做悬浮提示**（icon 自解释时，hover / 长按 / 键盘焦点弹的
    气泡只是噪音，桌面鼠标扫过尤其明显；`tooltip` 只留给图标表达不了的文本：
    热力图数据值、页圆点隐藏标题；护栏 `test/architecture/architecture_guards_test.dart`）。
    纯图标动作需要中性色时用 `style: text` +
    组级 `decoration.foregroundColor`（`material_3_expressive ≥ 1.2.0`）；
  - 「主操作 + 变体 / 次要出口」→ `M3ESplitButton`（播放全部 ▾ 随机播放全部·加入列表、
    下载并安装 ▾ 打开发布页、复制 ▾ 复制全部）；纯文本样式不支持（包内断言
    `style != text`）；「随机播放全部」先 `setPlayMode(shuffle)` 再装载队列、
    起点在可见列表内随机（与收藏页同一约定）；
  - 组内动作没有 key，且组会构建一份不可见测量副本：测试用
    `find.byIcon(...).hitTestable()`（或自定义 finder）定位真实动作；
  - 对话框 action 区保持「text 取消 + filled 确认」两颗独立按钮：弹窗宽度放不下
    带图标的分组，且主次层级要保住；
  - 紧凑位置（行内重试、状态卡内取消）用 `M3EIconButton`（语义交给
    `semanticLabel`）；
    纯图标按钮保留稳定 key，测试按 key 定位。
- 触感：全应用唯一入口 `lib/services/haptics.dart`（设置 › 通用 › 震动反馈，
  默认开，设备本地键）。壳层导航轻震统一经 `_emitNavigationHaptic()` 发出，只在
  **被接受**的用户意图入口 / 手势确认点触发：每个被接受的目的地激活（底栏 /
  导航轨 / 快捷键点击、重选、收藏长按切页、横滑与嵌套分页交接确认）恰好一次；
  隐藏 / 越界 / 无动作 no-op、被拒绝的播放页展开、取消 / 强制取消不震动。过渡的
  提交（`_commitTransition`）、落定（`_settleTransition`）、回滚
  （`_rollbackCommit`）与外部重建只做状态副作用，不以触感为副作用；落定中点击
  上一页回滚、`active.to`、第三目标改道、重选都由用户入口给一次（不依赖是否走到
  commit 分支）。收藏长按从别页切过来由目的地激活路径给一次、已在本页由长按
  入口给一次，不双发；设置打开等独立入口保持一次；页面侧不重复给。
- 已知保留（无法等价替换）：全局搜索遮罩的自建 route（`showGeneralDialog`）、
  `ScaffoldMessenger` 兼容代码（M3ESnackbar 宿主）；组件级白名单见上文「已知例外」。

## 7. 验证与性能

验证命令、门禁与集成测试入口只在 `docs/dev_workflow.md` 维护；启动 / 体积基线见
`docs/performance.md`；分层、模块布局与原生边界的硬约束见 `test/architecture/`。
APK / AAB 的 `--strip` 约束见已知坑 #100，压缩打包配置见 `android/app/build.gradle`。

## 8. 后续

未完成项只在各自权威文档维护，这里只留索引：

- any-listen WS IPC 与内置平台限制 → `docs/lx_sources.md`「已知限制」；
- 平台真机验证 / 媒体声明 → `docs/platform_media_checklist.md`；
- 歌词显示的人工验证与桌面输出 → `docs/lyrics_display.md` §7 / §9；
- 投屏 / Android Auto → ADR-0025（媒体库已接入；投屏仍为预研）；
- 发布检查 → `docs/dev_workflow.md` §7 / §9 与 `.agents/skills/molia-release/SKILL.md`。

# 全链路性能体检归档

> 本文件按时间保存各轮全链路体检（启动 / 帧 / 数据链路 / CPU / IO / 内存 / 体积）
> 的数字与结论。当前启动基线与跑法以 `docs/performance.md` 为准，桌面内存以
> `docs/memory.md` 为准；这里只保留“当时测到了什么、为什么这样改”。
>
> 轮次：
> - 2026-10-22 首轮：Linux / Windows / Android 模拟器
> - 2026-11-07 复测：Linux（Xvfb 无头）/ Android 模拟器（Windows 未测）
> - 2026-11-15 代码级低风险审查：静态审查 + 单测，补 Linux release 启动与
>   帧场景同机 A/B（各 1 轮，Android / Windows 未测）
> - 2027-01-01 Linux 启动首帧前收敛：libmpv / 窗口图标后移、chrome 并行、MPRIS
>   后台激活、会话快读 stat（同机 A/B，见 `docs/performance.md` §5.8）
> - 2027-01-01 Android 启动首帧前收敛：原生预取 SharedPreferences、无会话跳过
>   SQLite isolate、移动端跳过全局热键（模拟器交替 A/B，见 `docs/performance.md` §7.3）
> - 2027-01-01 Windows 启动首帧前收敛：窗口装饰后移到首帧后 cloak、runner 显示
>   由 Dart 驱动、会话快读同步（同机交替 A/B，见 `docs/performance.md` §4.2）

## 2026-10-22 首轮：全链路性能体检

> 目标：在同一个可复现口径下拿到启动、帧、交互、内存与体积的基线，按数据排序
> 再修，不重复已否证的方向（见 `docs/performance.md`、`docs/memory.md`）。
>
> 采样环境（作者当时的验证环境，不是最低要求）：WSL2 Linux（Arch，20 vCPU）
> + Windows 11（i5-13600K / RTX 4060 Ti / 2560×1440，150% 缩放）
> + Android 模拟器 `molia_api37`（x86_64，headless，软件渲染）。Windows 是
> 桌面运行时主口径；Android 只做相对比较。

### 1. 结论（先看这里）

- 启动没有回归：Linux release 首帧中位 **191ms**（`docs/performance.md`
  基线 207ms），Windows 应用内首帧中位 **298ms**、进程起→窗口可见
  **1386ms**，与 2026-10-21 的 318–338ms / 1.36–1.45s 同一量级。
- Windows 真实窗口滚动（收藏 1000+ 首，多轮）：按 `work = build + raster`
  统计，p95 **2.5–2.6ms**、p99 **3.0–3.7ms**，**jank16/33 均为 0**；
  `totalSpan` 的 p99 **20.9–23.4ms** 是 vsync / 流水线延迟（约 1% 帧），
  不是掉帧。滚动本身没有需要继续压的 UI 工作量。
- 图片缓存是滚动里最明显的资源项：不同轮次从 **9MB 到 78MB**，取决于
  播放页预取与滚动经过的封面量。2026-10-23 的 §3.3.1 已把播放链路改为
  有界解码 + 取色 100px，同 fixture 连切 12 首从 91.6MB 降到 16.7MB。
- 内存仍是 `docs/memory.md` 的形状：Windows 托盘暂停态专用工作集
  **8.2MB**，托盘播放态约 **99MB**；提交大小 **352–456MB**。
- Android 模拟器首帧 **1009ms**（中位），其中 `sub.mediaSession.activate`
  **589ms**——落在文档已说明的「首个平台通道约 400ms + 模拟器抖动」上，
  不作为真机回归结论；需要真机复测。帧侧 build p95 最高 **5.47ms**
  （收藏滚动），没有 total >33ms 的帧，但 raster 在 `flutter drive` 下不可用。
- **2026-10-24 追加（§3.3.5）**：补上搜索 / 起播 / 取词的 mock 口径与按
  线程 CPU 采样。搜索防抖 500→300ms，搜索墙钟 **546ms → 325–401ms**；
  起播大头是 `setAudioSource`（不是取链）；CPU 在 WSLg / 模拟器上由呈现层
  主导，Dart 侧没有可修热点，真实 GPU / 真机数据仍待补。

### 2. 测量方法

#### 2.1 启动

```bash
tool/agent/startup.sh --runs 5                 # Linux release 冷启动
tool/agent/perf.sh startup android             # Android 模拟器 release
tool/agent/perf.sh startup windows             # Windows release（WSL 里驱动 Windows 侧 Flutter）
```

Windows 由 `tool/agent/startup_windows.ps1` 完成：结束旧进程 →
`Start-Process -RedirectStandardOutput` → 轮询 `MainWindowHandle` 得到
「进程起 → 窗口可见」→ 从 `molia.startup: 首帧：Nms` 取应用内首帧。
每轮独立进程；中位数对 Defender / 文件系统热缓存不敏感。

#### 2.2 帧

新增 opt-in 埋点 `lib/app/perf/frame_stats.dart`：

- 构建期 `--dart-define=MOLIA_PERF_TRACE=true` 才注册
  `SchedulerBinding.addTimingsCallback`；正常包零开销；
- 每 5s 输出一行 `molia.frame`（p50/p95/p99 build / raster / total、
  >16.7ms / >33.3ms 帧数、最差帧、图片缓存 MB）；
- `MOLIA_PERF_OUT` 可追加 JSONL，供 Windows 这种控制台不易抓取的场景。

两种跑法：

```bash
tool/agent/perf.sh frames linux                 # profile integration_test，build 可信
tool/agent/perf.sh frames android               # 同上，模拟器
tool/agent/perf.sh frames windows               # profile integration_test，raster 为 0
tool/agent/perf.sh frames windows --real        # release 真实窗口 + 滚轮，raster 可信
```

**重要口径**：`flutter drive` 的 integration_test 在桌面上拿不到
`rasterDuration`（恒 0），只能看 build；真实窗口的 release 包才有 raster
与用户可感总时长。Windows 结论一律取 `--real`。

**掉帧判定看 `work = build + raster`**：`totalSpan` 还包含 vsync 等待和
流水线延迟，60Hz 下正常帧也可能到 20ms；本报告把 `total > 16.7ms` 单列为
`latency16`，不叫 jank。需要归因时用：

```bash
# Windows 侧（构建目录是脚本同步过去的 %USERPROFILE%\molia-perf）
flutter run --profile -d windows --trace-to-file=%USERPROFILE%\molia-perf\perf-scroll.binpb
# 另一个终端跑滚轮（脚本只驱动，不启动/退出应用）
dart run tool/agent/cli.dart win scroll --steps 80
```

结束后停掉应用，Perfetto trace 里按 `work` 找长切片；本轮实测见 §3.2.1。

滚动场景是「默认首页 = 收藏」+ 鼠标滚轮 40 步；截图
`frames-pre-scroll.png` / `frames-post-scroll.png` 用于确认滚的是收藏列表。
脚本启动前会把 `favorites_scroll_offsets` 清零（否则第二轮从上次底部开始，
帧数据不可比）；跑之前先备份 `shared_preferences.json`。

#### 2.3 内存

```bash
tool/agent/memory.sh --interval 2 --timeout 120          # Linux
tool/agent/perf.sh memory windows                        # Windows 场景
```

Windows 场景：启动 → 空闲 → 滚轮浏览 → 媒体键播放 / 暂停 → 关闭到托盘 →
单实例唤起；采样 `WorkingSetPrivate`（任务管理器「内存」）与
`PrivateMemorySize64`（「提交大小」）。

Windows 构建前提：Flutter 3.47.7 Windows zip + VS BuildTools 2022（Windows
10/11 SDK、ATL）、系统 Developer Mode；构建目录在 C: 上（不要用
`\\wsl$` UNC 路径）。脚本默认把源码同步到 `%USERPROFILE%\molia-perf`、输出到
`%TEMP%\molia-perf`，Flutter 取 Windows PATH 里的 `flutter.bat`；可用
`MOLIA_WIN_PROJECT` / `MOLIA_WIN_PROJECT_WSL` / `MOLIA_WIN_TEMP` /
`MOLIA_WIN_FLUTTER` / `MOLIA_WIN_PERF_OUT` 覆盖。首次构建由
`media_kit_libs_windows_audio` 下载 mpv 压缩包；受限网络下手动放入
`build\windows\x64\mpv-dev-x86_64-20230924-git-652a1dd.7z` 并核对
MD5 `cd738e16e2a19626d7cfa48801524f8c`。

#### 2.4 体积

```bash
tool/agent/perf.sh size android
tool/agent/perf.sh size linux
```

Windows 直接量 `build\windows\x64\runner\Release` 目录。

### 3. 基线

#### 3.1 启动

| 口径 | 中位 | 最小–最大 |
| --- | ---: | ---: |
| Linux release 首帧 | 191ms | 188–353ms |
| Windows 应用内首帧 | 298ms | 287–305ms |
| Windows 进程起→窗口可见 | 1386ms | 1381–1424ms |
| Android 模拟器应用首帧 | 1009ms | 611–1115ms |
| Android 模拟器 `Activity TotalTime` | 2914ms | 1658–4061ms |

Android 这轮与 Windows 构建 / Gradle 同时跑，宿主负载偏高；
`sub.mediaSession.activate` 占 589ms，是首个平台通道而非 Dart 侧逻辑。

#### 3.2 Windows 真实窗口帧（release）

收藏列表 1000+ 首，滚轮 40 步 × 6s。`work = build + raster` 才是掉帧口径；
`totalSpan` 包含 vsync 等待与流水线延迟：

| 窗口 | frames | work p95 | work p99 | total p95 | total p99 | jank16/33 | latency16 | 最差 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 启动 + 空闲 | 171 | 2.96 | 12.28 | 7.86 | 18.16 | 1 / 0 | 2 | 20.4ms |
| 滚动（主体） | 585 | 2.59 | 3.66 | 4.12 | 23.42 | 0 / 0 | 8 | 26.6ms |
| 滚动（收尾） | 486 | 2.50 | 3.04 | 4.11 | 20.90 | 0 / 0 | 5 | 29.6ms |

多轮滚动主体 work p95 稳定在 2.5–2.6ms、p99 3.0–3.7ms，**没有一帧
work >16.7ms**；`totalSpan` 的 20ms+ 是帧请求到呈现的延迟（约 1% 帧），
不影响动画连续性。滚动时图片缓存从 **2.5MB 涨到 9–78MB**（取决于启动后
播放页预取是否已经灌满缓存、以及滚动经过多少新封面），基本落在默认
100MB 上限内；`frames-post-scroll.png` 里仍可见少量灰色占位。

#### 3.2.1 帧时间线归因（Windows profile trace）

用 `flutter run --profile -d windows --trace-to-file=...` 抓同一场景，
解析 Perfetto trace 后：

- **启动阶段（0.04–1.3s）** 的大头是 `impeller::LinkProgram`
  **52–68ms**（着色器编译，一次性）和 `ImageCache.putIfAbsent`
  **72–99ms**；对应首帧 / 首屏封面，不是滚动问题。
- **滚动阶段（5s 之后）** 没有 >5ms 的 Dart / Embedder 应用切片；
  最大的是 GC `ConcurrentMark` **9–14ms** 和 `Frame Request Pending`
  **6–9ms**，`GPURasterizer::Draw` 只有 **1.3–1.6ms**。
- 因此 `totalSpan` 的 p99 是**等待 vsync / 流水线**的延迟，不是
  build/raster 卡顿；继续压缩 UI 构建不会改善这个 p99。

#### 3.2.2 integration_test（build 可信，raster 不可用）

| 平台 / 场景 | frames | build p50 | build p95 | build p99 | total p95 |
| --- | ---: | ---: | ---: | ---: | ---: |
| Linux 收藏滚动 | 88 | 1.37 | 2.14 | 2.31 | 4.36 |
| Linux 切资料库 | 48 | 0.63 | 2.07 | 5.70 | 3.27 |
| Linux 连续切歌 | 137 | 0.50 | 0.98 | 5.78 | 2.01 |
| Android 收藏滚动 | 84 | 1.52 | 5.47 | 9.94 | 6.35 |
| Android 切资料库 | 42 | 0.84 | 3.46 | 4.06 | 4.44 |
| Android 连续切歌 | 133 | 0.71 | 3.14 | 7.83 | 5.14 |

两端的 `raster` 在 `flutter drive` 下都恒为 0，不能用这组数据判断光栅
耗时；Android 是模拟器软件渲染，绝对值仍只做相对比较。

#### 3.3 已落地的低风险修复：图片解码尺寸

`AppNetworkImage` 的两条路径之前没有统一的缩略解码口径：

- `file://` 本地封面（下载封面）直接 `Image(FileImage)`，完全绕过
  `memCacheWidth`，44px 行也会按原图解码；
- 远端封面只有调用方显式传 `memCacheWidth` 才缩放；96px 专辑 / 歌手头图、
  评论区头像等没有传，按原图解码。

现改为：本地封面包 `ResizeImage.resizeIfNeeded`；远端封面在调用方没给
尺寸时按 `width/height × devicePixelRatio` 兜底。

这不会改变显示内容，收益主要在解码 CPU 与图片内存；Windows 同口径复测
（多轮）没有帧回退：work p95 2.5–2.6ms、p99 3.0–3.7ms、jank 0。

#### 3.3.1 播放封面有界解码（2026-10-23）

§3.3 只统一了列表缩略图路径；播放链路本身仍按封面源尺寸解码：顶栏 /
迷你条 / 播放页三封面 / 飞行副本 / 当前+邻位预取为了共享元素飞行同步出帧，
共用同一个无缩放 `CachedNetworkImageProvider` 键，这个键之前没有
`memCacheWidth`。一张 2000×2000 封面因此按原图占 15MB，三张邻位封面就
超过 45MB。

确定性探针（2000×2000 本地 JPEG，`ImageCache.currentSizeBytes` 增量）：

| 解码边长 | 单张缓存 |
| --- | ---: |
| 原图 2000px | 15.26MB |
| 900px | 3.09MB |
| 100px | 0.04MB |

修复：

- 新增 `lib/widgets/playback_cover_decode.dart::playbackCoverDecodeEdge`：取
  屏幕短边与 600 逻辑像素的较小值 × DPR。顶栏、迷你条、播放页三封面、
  飞行副本、当前/邻位预取全部使用同一个值，继续共享同一个 ImageCache 键，
  共享元素飞行不会因缓存键不同重新解码；
- 600 是播放器大屏列宽上限，布局代码与解码共用同一个常量。三封面堆叠里
  中心封面只占可用宽的 1/1.5（两侧留给邻位），桌面 1440 宽窗口实际封面
  约 368 逻辑像素，解码 600 仍是约 1.5 倍采样；高 DPI 再乘 DPR，因此不会
  低于显示分辨率，观感与按原图绘制一致；
- `ArtworkPaletteService` 稳态取色改走 100px 缩略解码（启动预解析原本就是），
  不再把原图留在共享图片缓存里；
- `ImagePreloadManager` 的 LRU / 去重键改成 `(url, memCacheWidth)`：44dp
  队列缩略图与播放页大图是两条 ImageCache 条目，只按 URL 去重会让后到的
  一方拿不到预取。

A/B（Xvfb 1440×900 / DPR 1 → 解码 600px；10 张 2000×2000 本地封面，
恢复会话后连续切 12 首，`molia.frame` 的 `image_cache_mb`）：

| 版本 | 首段 | 中段 | 收尾 |
| --- | ---: | ---: | ---: |
| 改前 | 33.1MB | 78.9MB | **91.6MB**（接近 100MB 上限） |
| 改后 | 5.3MB | 11.0MB | **16.7MB** |

Xvfb 软件光栅的帧耗时不用于结论，只对比图片缓存。Windows 150% 缩放下
解码边长为 900px（单张 3.09MB），量级相同；未改变任何展示尺寸或图片内容。

#### 3.3.2 数据路径第一批（2026-10-23）

§5 指出搜索 / 取链 / 取词 / DB 写入还没有独立时延矩阵。本轮先收敛其中
**可确定复现的高频重载**，不宣称绝对时延收益：

- **下载进度**：`DownloadService` 的 UI 通知从「每累计 32KB」改为「每任务
  100ms 一次」；首个进度与 100% / 完成 / 失败 / 取消仍无条件送达，系统
  通知仍逐分块上报。`TrackInfoView` 对下载通知加 300ms 防抖 + 单飞，缓存
  目录扫描从「每 32KB 一次」降为「每次落定一次」。
- **播放快照**：`LocalPlaybackBackend` 每次快照只求一次 `queueProjection`，
  队列 `Track` 映射按 `queueRevision` 复用；位置 tick 不再重建整队列。
- **失败恢复**：播放失败只失效当前曲目的取链缓存，不再清空同音源全部
  URL，避免一次过期让后续曲目全部重新取链。
- **资料库**：`LibraryChange.history/favorites` 增加单条增量载荷，provider
  对播放历史 / 收藏切换做内存 patch；测试钉住单条历史写入不再调用
  `listHistory()`，单曲收藏不再调用 `favoriteKeys()` /
  `listPlaylistTracks()` / `listPlaylists()`。批量、同步、导入等无载荷变化
  仍走整表校准。
- **统计页**：仓库变更 1s 防抖 + 单飞；同一轮收尾连续广播的多条变更合并成
  一次 6 条聚合查询，不再逐条重跑。
- 新增 opt-in 的 `molia.perf` 数据路径埋点（复用
  `--dart-define=MOLIA_PERF_TRACE=true`）；关闭时没有 Stopwatch / 日志开销。

验证：`flutter analyze --no-pub` 无问题；`flutter test --no-pub` 全量通过。
查询次数由测试断言钉住；绝对耗时待同口径 release 采样后补充。

#### 3.3.3 IO 扫描与大文件解码（2026-10-23）

同一轮把两处会直接阻塞 UI isolate 的纯 IO / CPU 工作移出主线程：

- `.lxmc` 导入（gzip + UTF-8 + JSON + 逐曲映射）在压缩字节 ≥ 64KB 时走
  `Isolate.run`，小文件仍走同步快路径；`LxmcDecodeException.reason` 在
  isolate 边界两侧保持一致，未知异常保留消息与栈。导入后的落库与
  `PlaylistTrack` 构造仍在主 isolate。
- `IoCacheStorage.usage()` / `listFiles()` 的递归目录列举与逐文件
  `File.length()` 移到短命 isolate；缓存管理页与本地歌曲列表不再因大缓存
  目录卡住。`clear()` / `deleteWhere()` 仍留在主 isolate（后者带回调）。
- 目录缺失 / 不可读 / 单文件 stat 失败的降级语义与原实现一致；嵌套文件、
  并发 audio/artwork 统计均有测试覆盖。

验证：相关 cache / `.lxmc` / 仓库测试通过；`flutter analyze --no-pub` 无问题；
全量 `flutter test --no-pub` 通过。

#### 3.3.4 AI 推歌与歌词缓存（2026-10-23）

- **资料画像**：`LibraryStore.listPlaylistTracks` 增加可选 `limit` 并下推到
  Drift；收藏只读前 100 首、最多 10 个自建歌单各读前 20 首且并发执行，
  保持歌单顺序与 100 首总量上限。已听排除查询从 1000 降到实际使用的 500。
  单个歌单读取失败只丢该段。
- **找歌渠道**：从严格串行改为「先序源 + 250ms 对冲」：先启动首个音源，
  超时才启动下一个；命中仍严格按音源页顺序接受，后序源先返回只能作为候选，
  先序源最终命中优先。快速返回时与串行一致，不额外请求后续渠道。
- **歌词缓存**：生产组合根经 `LyricsCache.appSupport()` 接入
  `<appSupport>/lyrics_cache`，一条歌词一个 md5 文件、临时文件 + rename
  原子写；`usage` 目录扫描走短命 isolate。默认 `LyricsCache()` 仍走 prefs，
  避免 widget 测试的 fake async 等待文件 Future。
- **统计榜**：Top 歌手把逐事件有效判定与计数 / 时长求和下沉到 SQL
  `GROUP BY pt.artist`，Dart 只做多歌手拆分、合并排序与 `limit`；不再把
  `play_events` 全量读进 Dart。

验证：AI / 歌词 / 全量测试通过；`flutter analyze --no-pub` 无问题。

#### 3.3.5 数据链路与 CPU（2026-10-24）

补上 §5 缺的「搜索 / 起播 / 取词 / DB」端到端口径，并新增按线程 CPU 采样。
mock LX 脚本把网络压到 1–3ms，因此这组数字测的是**装配 / 播放链路 / Dart
开销**，不代表真实音源网络时延。

工具（均可复跑）：

- `tool/agent/perf.sh data linux|android`：`seed.sh mock-source` 注入本地
  LX 脚本 + 隔离 HOME；首帧后自动跑「搜索 → 点首条 → 起播 → 取词」，
  输出 `molia.perf` 分项 p50/p95 与 scenario 墙钟。
- `tool/agent/cpu.sh` / `perf.sh cpu`：Linux 读 `/proc/<pid>/task/*/stat`；
  root 模拟器同样走 `/proc`（Android 16 的 `top -H` 线程 CPU 恒为 0）；
  按「平台 / Dart UI / raster / IO / 音频」汇总。
- 生产埋点仍是 `MOLIA_PERF_TRACE` 编译期开关：新增 `play.start`
  （resolve / setSource / 首声）、`search.*`、`lyrics.*`、`play.queue`；
  正常包零开销。

数据（release；Linux = WSLg，Android = x86_64 模拟器）：

| 口径 | 改前 | 改后 |
| --- | ---: | ---: |
| 搜索端到端（Linux / mock） | 546ms | **325–401ms** |
| ├ 防抖 | 501.6ms | **302–350ms** |
| ├ 音源搜索 | 1.4ms | 1.5ms |
| Android 搜索端到端 | — | 449ms（防抖 396ms） |
| 起播 queue→首声（Linux，暖） | — | 416ms（resolve 5.8 / source 410） |
| 起播（Android） | — | 363ms（resolve 38.8 / source 322.5 / play 1.6） |
| 歌词解析 | 0.05–0.15ms | — |
| 歌词缓存读 | 2–18ms（启动期偶发 424ms，被首帧后初始化挤占） | — |
| 歌词缓存写 | 25–173ms（含 flush，启动期） | 25–76ms（Android，去 fsync 后；样本少，不宣称收益） |

本轮改动：

1. 搜索防抖 **500 → 300ms**（`search_provider.dart`）。mock 下搜索墙钟
   −145ms；在途请求仍由 pager 的 reset 过期丢弃，不会因请求变多闪旧结果。
2. 歌词缓存写入去掉 `flush: true`（`lyrics_cache.dart`）：歌词是可再取的
   派生数据，临时文件 + rename 仍保证读者只看到完整文件。WSL2 单次 fsync
   中位仅 0.4ms，而启动期写的 25–173ms 主要来自首帧后初始化的事件循环
   竞争，**本轮不宣称时延收益**；改动只是去掉弱盘上的不必要落盘等待。
3. `seed.sh` 支持 root 模拟器直接写应用私有目录（release 包不可 `run-as`），
   `perf.sh data/cpu android` 才能在 release 产物上跑。

结论 / 否证：

- **CPU 被呈现层主导，未发现 Dart 热点**：Linux 播放时平台线程
  60–96%（`perf` 归因 libc `rep movsb`，即 WSLg 窗口呈现拷贝，随窗口
  遮挡 / 帧率波动），Dart UI 0.25–0.75%、空闲进程 ~1%；Android 播放时
  raster 92.5%、主线程 16.9%、音频 12.2%，Dart worker 合计 <1%，空闲
  进程 ~0.7%。不为数字做盲改。
- **起播大头是 `setAudioSource`**（Linux 364–878ms 随音频设备冷热波动，
  Android 77–322ms），不是取链（5–39ms）。继续压需要播放器级预打开 /
  预加载，属于播放后端改造。
- **Android 首帧 565–572ms 里的 `sub.mediaSession.activate` 33–491ms**
  与同轮 `dataSaver/downloadSettings` / `syncState.init` 的 450ms 级尖峰
  同源：仍是「首个平台通道」在并行任务间落点，不是媒体会话本身。把它
  后移只会换一个阶段承担，勿重试（延续 `docs/performance.md` §7.1 的结论）。

#### 3.3.6 播放页共享封面飞行（2026-10-28，结构优化，待真机复测）

Android release 用户反馈「顶栏 ⇄ 播放页封面飞行一卡一卡」；同一轮修复了
页中心隐藏时序（进入首帧 / 离开飞行期间都应收起）与连切接管。本轮只做
低风险、确定性的结构优化，没有可信的 raster 数据，不编造收益：

1. `PlayerMorphFlight` 与 `CoverFlightLayer` 包 `RepaintBoundary`：飞行副本
   逐帧脏区不再波及整条 Overlay。
2. `CoverFlightLayer` 的 `MorphCover` 图片子树改为 `AnimatedBuilder.child`
   稳定 child，逐帧只重建几何 / 裁剪 / 描边 / 阴影 / 回退图标尺寸
   （`CoverCard.prebuilt`；外观仍只由 `CoverAppearance` 插值）。
3. 侧邻位 reveal 改由每槽一个窄 `ValueListenableBuilder` 订阅，卡片作为
   稳定 child；deck 主 `AnimatedBuilder` 不再因 reveal 逐帧重建三张封面卡
   （图片子树只更新外层 Transform/Opacity/IgnorePointer）。
4. 删掉页中心 160ms `AnimatedOpacity`：隐藏/亮出改为零时长（透明度乘进
   中心层同一条 `Opacity`），少一条逐帧隐式动画与一次合成。
5. 阴影降级：`CoverCard` 的 24px blur 只在飞行「页端进度 80%→95%」
   线性恢复、最后 5% 保持真身强度（前 80% 不画）；`appearance.shadow <= 0`
   时 `BoxDecoration.boxShadow` 直接为 `null`，不创建 alpha 0 的透明
   BoxShadow（少对象分配与透明 draw）。端点仍与真身精确一致（前进 `t=0`
   无阴影、`t=1` 播放页阴影；反向起飞端同理）。这是先保飞行平滑、尾段
   恢复阴影的取舍，仍需真机观察落点前阴影恢复是否可接受。
6. `integration_test/perf_flows_test.dart` 移动壳新增
   `mobile-nowplaying-leave-return` 场景（播放页 ⇄ 收藏反复进出），供
   `tool/agent/perf.sh frames android` 以后回归。

**待办**：Android 真机（非软件渲染模拟器）跑 `perf.sh frames android`，
对比 `mobile-nowplaying-open` / `-leave-return` 的 raster p95 与 >16.7ms
帧数；确认阴影降级是否足够，若仍不够再评估缓存阴影层 / 更低成本画法，
并保证端点外观与真身一致。

#### 3.3.7 常驻缓存释放 / 播放器稳定子树 / 起播预取所有权（2026-10-28）

本轮按「Linux release + Linux profile（三个场景各 3 轮）+ 500 首收藏的
debug 内存探针」做 A/B；没有可信的 Android 真机 raster 数据，不把
Linux/Xvfb 数字外推到 Android。

**常驻缓存释放**

- `LibraryProvider.releaseBrowseCaches()`：托盘隐藏时清列表曲目与读取错误，
  保留收藏键 / 列表清单 / 历史；用 browse generation 让释放前在途读取作废，
  恢复后由页面 `ensurePlaylistTracks` 重读。
- `SearchProvider.releaseSearchResults()`、`CatalogService.clearSearchCache()`：
  清搜索瞬时结果与目录分页结果（含 raw payload），**不清 resolve 取链缓存**，
  避免托盘恢复播放重新取链。
- `RequestCache` 增加 TTL 清理 / `clear()`，每 16 次插入低频扫一次过期条目；
  专辑 / 歌手缓存上限 64→16，评论 96→32。
- `PlaybackSessionCoordinator.stopPlayback()` 清 `_lastWrittenSession`；
  `LocalPlaybackBackend._trackCache` 在队列 revision 变化时按身份裁剪。
- 组合根通过 `AppMemoryManager.addReleaser` 注册，仅 `trayHidden` 触发；
  `minimized` 保持现有「不休眠、不清缓存」语义。

**同进程 500 首收藏 debug 探针**（mock raw 仅 `{songId}`，不代表真实库）：
托盘隐藏前后 heap `212.7 → 209.1MB`（−3.6MB），RSS `701.8 → 685.8MB`
（−16.0MB，主体仍是既有的图片缓存 / 界面卸载）；旧代码同 fixture 的
heap 是 `209.5 → 205.8MB`，两者几乎相同，说明本 fixture 上新增的浏览缓存
释放**不可分辨**。因此本轮**不宣称**真实库的绝对内存收益；真实 raw payload /
多列表详情场景仍需用真实库按 `docs/memory.md` 的口径复测。

**播放器展开 / 收起**

- `player.dart` 把完整层 / 迷你层构建成 `AnimatedBuilder` 的稳定 child，
  逐帧只更新高度 / Clip / Opacity / 指针门控 / 封面飞行包装；morph 锚点只在
  `t>=1` 端点翻转一次。
- `CollectionPresenter` 按「身份 + 当前合集实际读取的列表引用 + query + sort」
  缓存 `CollectionView` 与 `visibleRows`；`CollectionSession` 视图 identical 时
  跳过选择集全量 `retainKeys`。历史写入不再让收藏视图重新分配 1000 行。
- `lyric_karaoke_text` 复用已唱 / 未唱词的 `TextSpan`，逐帧只为当前插值词
  创建新 span。
- 既有移动壳场景改用真实底栏入口（原 `ctrlDigit` 在移动壳没有
  `DesktopShortcuts`，实际只测到空闲帧）；新增 `mobile-mini-expand` 场景。

Linux profile、`mobile-mini-expand`、3 轮中位数：

| 版本 | frames | build p50 | build p95 | build p99 | worst |
| --- | ---: | ---: | ---: | ---: | ---: |
| 改前（旧 lib + 新场景） | 55 / 49 / 62 | 1.02–1.10 | **3.60** | 3.95 | 5.23 |
| 改后 | 44–52 | 1.05–1.14 | **1.81** | 4.86 | 5.91 |

- build p95 中位约降一半；p99 / worst 受 Xvfb 软件渲染和帧数抖动影响，
  **没有稳定改善**，不宣称「不卡了」；raster 在 Linux profile 下仍为 0。
- 对照既有场景：收藏滚动 build p95 中位 `3.77 → 3.80ms`，连续切歌
  `1.29 → 1.37ms`，均在抖动内；没有用 UI 结构改动换滚动回归。

**起播 / 下一首预取**

- `PlaybackStartTrace` 增加 `cache_path`（file / caching / direct）与
  `prefetched` 分桶；修正切歌时上一首晚到位置事件会提前完成新 trace 的问题。
- `NextTrackPreloader` 区分投机预取与已提升的当前曲目缓存写入；桌面 /
  直接流播路径切到正在预取的下一首时保留在途任务，不再起第二个 writer；
  移动端仍保持「起播前取消，避免与 LockCachingAudioSource 双写」。
- mock 音源下该改动已被端到端触发（`MOLIA_PERF_NEXT_WAIT_MS=0` 时
  `prefetched=1`），并避免一次重复下载；但**没有降低起播延迟**：

| 第二首路径 | n | total 中位 | resolve 中位 | source 中位 |
| --- | ---: | ---: | ---: | ---: |
| 预取完成 → `file` | 3 | 870ms | 10.5ms | **852ms** |
| 预取在途 → `direct` | 2 | 708ms | 8.1ms | **699ms** |

`source_ms` 仍绝对主导，且本地 `file://` 打开不比直接流播快；另有 1 次
`file://` 路径在 `setAudioSource` 上出现 30s 超时（同一 fixture 随后复跑成功），
属于当前媒体后端 / Xvfb 的不稳定点，尚未归因。因此下一步要压起播只能做
播放器预打开 / 双播放器预加载，不能把「预取命中」当成起播收益；保留本改动
的理由只能是「避免切歌时重复下载」，不是延迟。

#### 3.4 内存（Windows）

| 状态 | 专用工作集 | 提交 |
| --- | ---: | ---: |
| 启动空闲 | 192MB | 380MB |
| 浏览收藏（滚轮后） | 162MB | 356MB |
| 媒体键后（播放态待复核） | 202MB | 392MB |
| 关闭到托盘（播放中） | **99MB** | 352MB |
| 单实例唤起 | 175MB | 456MB |

另一次暂停态托盘往返：**8.2MB** / 400MB（`molia.memory` 记录
`RSS=0.3MB, imageCache=0.0MB/16MB`），与 `docs/memory.md` 的 4.8–6.6MB
量级一致。提交大小不随托盘 trim 下降，仍是引擎 / Dart 堆 / libmpv。

#### 3.5 体积

| 产物 | 大小 |
| --- | ---: |
| Android `app-arm64-v8a-release.apk` | 15.4MB |
| Android `app-armeabi-v7a-release.apk` | 15.1MB |
| Android `app-x86_64-release.apk` | 15.7MB |
| Windows `Release` 目录 | 58MB（其中 `data/` 18MB） |
| Linux release bundle | 40MB |

### 4. 问题清单（按证据排序）

1. **滚动没有掉帧，只有呈现延迟**：work p95 2.5–2.6ms、p99 3.0–3.7ms、
   jank 0；`totalSpan` p99 20.9–23.4ms 来自 vsync / 流水线等待，
   时间线里没有 >5ms 的应用切片。除非要压「触摸到呈现」的延迟，
   否则不需要继续优化列表构建。
2. **启动阶段的一次性着色器 / 封面解码**：`impeller::LinkProgram`
   52–68ms、`ImageCache.putIfAbsent` 72–99ms，集中在前 1.3s；这是首帧
   之后的正常成本，若要再压需要缓存 shader / 缩略预取，收益只影响首屏。
3. **图片缓存波动（已修，§3.3.1）**：滚动后图片缓存 **9–78MB**，受播放页
   预取 / 取色 / 当前与邻位大封面影响；播放链路统一有界解码后，同 fixture
   连切 12 首从 **91.6MB 降到 16.7MB**。剩余增长是 ImageCache 在 100MB
   上限内保留的历史曲目封面，不再按展示面逐个排查。
4. **Android 模拟器首帧高**：首个平台通道 + 宿主负载；不是 Dart 侧回归。
   真机复测前不修。
5. **提交大小高于工作集**：托盘 trim 只降工作集，符合 `docs/memory.md`
   的已知结论；要不要做 Phase 3 取决于后续内存预算，不在本轮先动。

### 5. 未覆盖 / 下一步

- 图片缓存波动已由 §3.3.1 收口：播放链路统一 600 逻辑像素上限 × DPR 解码，
  取色只留 100px 采样图；同 fixture 从 91.6MB 降到 16.7MB；
- 本地下载封面的真实数据 A/B（`ResizeImage` 路径已有单测）；
- 数据路径的高频重载已由 §3.3.2 收口（下载进度 / 本地数据扫描 / 播放快照 /
  失败取链 / 历史与收藏 / 统计页）；搜索 / 起播 / 取词的 mock 口径端到端
  矩阵已由 §3.3.5 补上（防抖 500→300ms 是主要收益），**真实音源网络 / LX
  脚本时延与 DB 写入矩阵仍待补**；
- 生产组合根已把歌词缓存迁到按曲目单文件（`LyricsCache.appSupport()`，
  目录占用扫描走短命 isolate；默认实例仍走 prefs），待补
  release 口径的前后对比；
- AI DJ 的找歌已做优先级对冲（§3.3.4），搜索/取链的端到端时延矩阵仍待补；
  `.lxmc` 大文件解码与缓存目录扫描已由 §3.3.3 移出 UI isolate；
- CPU 基线已由 §3.3.5 补上：WSLg / 模拟器都被呈现层主导，Dart 侧没有
  可修热点；真实 GPU 桌面与真机数据仍待补，届时先看 raster / 主线程占比；
- 若目标是降低「触摸到呈现」的延迟，再评估 shader 缓存 / 帧调度；
- 播放页共享封面飞行（§3.3.6）已做 RepaintBoundary / 稳定图片子树 /
  删除多余透明度动画 / 飞行前 80% 关闭 24px blur 阴影（shadow=0 时
  boxShadow 为 null），但模拟器 raster 不可信；待 Android 真机用
  `mobile-nowplaying-open` / `mobile-nowplaying-leave-return` 场景复测
  阴影降级是否足够；
- 真机 Android / iOS 仍需设备侧采样（模拟器的首个平台通道等待会掩盖
  Dart 侧收益）。

## 2026-11-07 复测：全链路性能复测

> 范围：Linux 桌面（Xvfb 无头，按本轮要求不弹 WSLg 窗口）+ Android 模拟器
> `molia_api37`。Windows 本轮未测（用户指定范围）。
>
> 基线/方法沿用首轮（2026-10-22，见上文）；本节只记录本轮数字、
> 改动与未结论项。原始日志在 `${TMPDIR:-/tmp}/molia-agent/`（文末列出目录名）。

### 1. 结论

- **没有启动 / 帧 / 数据链路回归**：Linux release 首帧中位 **160ms**
  （2026-10 基线 191–207ms）；Android release 首帧中位 **526 → 496ms**
  （改动前后，噪声内小幅改善），Activity TotalTime 1441–1551ms。
- Linux Xvfb 无头下滚动 / 切页 / 切歌 build p95 **1.0–2.8ms**、jank 0；
  Android 模拟器 build p95 **3.5–6.3ms**，无稳定回归。
- **AI 初始化从首帧前移到首帧后**，并把安全存储 / 偏好 / 历史读取并行化：
  Android `sub.ai.init` **207 → 158ms**（−49ms），Linux 129 → 102ms。
  > 2026-11-14 后续：凭据从系统安全存储迁到本机 SQLite，AI / 听歌同步仍在
  > 首帧后初始化；keyring 等待与 `flutter_secure_storage` 插件不再存在。
- **音源初始化不再等待同步初始化**：音源脚本与搜索 / 播放入口只依赖本地
  脚本仓库；同步仍等戳种子，传输 / 首轮在两边就绪后起。Android
  `sub.sourceManager.init` 105ms、`sub.sync.start` 181ms，互不阻塞。
- Linux 无头首搜的 ~250ms 根因是**系统会话总线缺 keyring / NetworkManager**：
  `startSync` 的 keyring / 探针在系统总线上等 40s+，搜索请求被拖住
  （2026-11-14 起凭据走本机数据库，keyring 部分已消失）。`perf.sh`
  改为私有 `dbus-run-session` 后，同机 `search.source` **0.45ms**、搜索端到端
  **630ms**；这不是产品 Dart 回归。首播仍有 ~243ms 的 resolve 尾巴（首次
  起播 / 引擎预热），与搜索无关。
- Android 模拟器 `mobile-nowplaying-leave-return` 出现 build jank
  （p99 17.32ms、jank16=2、worst 97.66ms），但同场景第二个窗口恢复干净；
  没有真机 raster，仍不外推。

### 2. 测量口径

```bash
# Linux：默认无头，禁止弹 WSLg 窗口（脚本内部已套 Xvfb / 私有 D-Bus）
tool/agent/startup.sh --runs 5
tool/agent/perf.sh frames linux
tool/agent/perf.sh data linux
tool/agent/perf.sh cpu linux

# Android：模拟器 headless
tool/agent/startup.sh android --runs 5
tool/agent/perf.sh frames android
tool/agent/perf.sh data android
```

- `perf.sh` 的隔离 `PERF_HOME` 会复用上一次的窗口几何；本轮第一次 CPU 采样
  读到 **3492×3012** 的持久 bounds，Xvfb 软件光栅直接把平台线程拉到 98%。
  已在 `tool/agent/perf.sh::prepare_perf_home` 每次固定为 1440×900，避免
  后续体检被污染；这不是应用回归。
- Android release 包不能 `run-as`，`perf.sh data android` 需要先
  `adb root`；首次安装还要先启动一次应用创建私有数据目录，再注入 mock 音源。

### 3. 启动

#### 3.1 Linux release（Xvfb，5 次冷启动）

| 阶段 | 中位 | 最小–最大 |
| --- | ---: | ---: |
| 首帧 | **160ms** | 156–233ms（首轮 233ms 为构建后首次冷读） |
| 窗口就绪 | 19ms | 19–21ms |
| 本地数据/资料库栈 | 70ms | 69–145ms |
| 播放栈（含媒体会话） | 79ms | 78–154ms |
| 主题/歌词显示 | 81ms | 81–156ms |
| 首帧后：`sub.db.maxVersion` | 66ms | 62–69ms |
| 首帧后：`sub.ai.init` | 102ms | 94–106ms |
| 首帧后：`sub.downloadService.init` | 126ms | 116–132ms |
| 首帧后：`sub.dataSaver.monitor` | 185ms | 171–198ms |
| 首帧后：`sub.startupWallpaper` | 251ms | 241–269ms |

首帧与 2026-10 的 191–207ms 基线相比下降，主要是当轮机器/缓存差异；
没有新增首帧前工作。

#### 3.2 Android release（模拟器，5 次冷启动）

| 阶段 | 改动前中位 | 改动后中位 | 改动后范围 |
| --- | ---: | ---: | ---: |
| 首帧 | 526ms | **496ms** | 427–515ms |
| `Activity TotalTime` | 1441ms | 1447–1551ms | 1454–2116ms |
| `sub.db.prewarm` | 454ms | 418ms | 346–440ms |
| `sub.syncState.init` | 334ms | 8ms | 3–432ms |
| `sub.mediaSession.activate` | 24ms | 28ms | 24–31ms |
| 首帧后：`sub.ai.init` | 207ms | **158ms** | 140–178ms |
| 首帧后：`sub.sourceManager.init` | — | 105ms | 97–127ms |
| 首帧后：`sub.sync.start` | 202ms | 181ms | 172–205ms |
| 首帧后：`sub.stats.maintenance` | — | 96ms | 32–105ms |
| 首帧后：`sub.update.start/check` | 178ms | 157ms | 149–186ms |

`sub.syncState.init` 的 8ms 中位与 334ms 基线不能直接比较：Android 的
「首个平台通道 ~400ms」这次落在 `lyricsPrefsCleanup`（两轮 432/408ms），
首帧中位仍在噪声内。首帧后各任务并行收尾，全部在 ~240ms 内结束。

### 4. 帧

#### 4.1 Linux profile（`flutter drive`，raster 在桌面上恒 0）

| 场景 | frames | build p50 | build p95 | build p99 | jank16/33 | worst |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 收藏滚动 | 89 | 1.92 | 2.80 | 3.29 | 0 / 0 | 5.49 |
| 切资料库 | 51 | 0.76 | 2.20 | 7.21 | 0 / 0 | 9.35 |
| 连续切歌 | 136 | 0.56 | 1.05 | 6.93 | 0 / 0 | 8.81 |
| 进播放页 | 62 | 0.87 | 1.67 | 6.20 | 0 / 0 | 6.85 |
| 播放页 ⇄ 收藏 ×3 | 48 | 1.13 | 1.98 | 4.13 | 0 / 0 | 4.36 |
| 迷你条展开 / 收起（控制器驱动） | 21 | 1.20 | 3.47 | 3.87 | 0 / 0 | 5.69 |

与 2026-10 的 Linux build p95（2.14 / 2.07 / 0.98 / 1.81ms）同量级，
没有发现需要继续压的 UI 工作量。

#### 4.2 Android emulator profile

| 场景 | frames | build p50 | build p95 | build p99 | jank16/33 | worst |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 收藏滚动 | 82 | 2.03 | 4.02 | 6.36 | 0 / 0 | 7.03 |
| 切资料库 | 43 | 0.92 | 3.91 | 9.01 | 0 / 0 | 9.47 |
| 连续切歌 | 133 | 0.80 | 3.47 | 10.26 | 0 / 0 | 11.79 |
| 进播放页 | 63 | 1.13 | 3.79 | 4.65 | 0 / 0 | 6.40 |
| 播放页 ⇄ 收藏 ×3（首窗） | 123 | 1.06 | 6.31 | 17.32 | **2 / 1** | **97.66** |
| 播放页 ⇄ 收藏 ×3（次窗） | 62 | 1.06 | 3.47 | 9.07 | 0 / 0 | 9.32 |

- 首窗的 97.66ms 最差帧没有稳定复现（次窗干净），且 `flutter drive` 下
  `raster` 恒 0，不能据此断言真机掉帧；维持 2026-10 §3.3.6 的「待真机
  raster 复测」结论。
- `mobile-mini-expand` 场景本轮在模拟器失败：下拉 420 后播放器高度仍为
  394.8（期望 72），没有产生该场景的完整帧数据。属于测试手势/时序问题，
  已改为直接驱动播放页的 `SingleMotionController`（Linux 已通过，21 帧），
  Android 真机/模拟器未复跑。

### 5. 数据链路（mock 音源）

| 口径 | Linux headless（修复后） | Android emulator |
| --- | ---: | ---: |
| 搜索端到端 | 630ms（修复前 599–798ms） | 372ms |
| ├ 防抖 | 374ms（修复前 351–387ms） | 321ms |
| ├ 音源搜索 | **0.45ms**（修复前 239–258ms） | 2.06ms |
| 起播 queue→首声 | 752ms（修复前 786–1251ms） | 507ms |
| ├ resolve | 243ms | 110ms |
| ├ setAudioSource | 509ms | 396ms |
| 歌词（缓存命中） | 8ms | 82ms |
| 歌词缓存写 | — | 134–142ms |

Linux 修复前的 239–258ms 音源搜索已在 §7 的私有 D-Bus 修复后消失；630ms
里主要是 374ms 防抖 + 243ms 首播 resolve 尾巴。Xvfb 首屏软件光栅仍会放大
帧 / 起播时延，但不影响“搜索请求本身”的结论。Android 搜索（372ms）与
2026-10 的 325–449ms 同量级，起播总时长 507ms 也在模拟器抖动内
（2026-10：363–416ms）。Android 最终复跑（`perf-android-data-20261107-214537`）
在已有音频缓存时 `cache_path=file`，起播 93ms、搜索 305ms；上表 507ms 是首次
`caching` 口径，不能把 93ms 当成冷起播收益。

### 6. CPU / IO

Linux release（Xvfb，1440×900）：

| 状态 | 总占用 | 平台/GTK | Dart UI + IO + worker |
| --- | ---: | ---: | ---: |
| 空闲（首帧后 8s） | 4.0% | 2.87% | 0.87% |
| 播放中 8s | 91.7% | 89.00% | 2.75% |

播放中的平台线程仍是 Xvfb 呈现拷贝，Dart 侧没有可修热点（与 2026-10
结论一致）。启动 + 数据场景期间 prefs 只写 **2 次**（1.2KB），WAL
648KB；没有发现高频整文件重写回归。

### 7. 本轮改动

1. `lib/app/bootstrap/ai_stack.dart` / `post_frame_init.dart`：
   `AiDjProvider.init()` 从首帧前移到首帧后，避免 AI 安全存储 / 历史批次
   和首帧前的窗口 / 播放装配抢平台通道；新增 `sub.ai.init（首帧后）` 埋点。
2. `lib/providers/ai_dj_provider.dart` / `services/ai/ai_settings_store.dart`：
   配置 / 确认 / 开关 / 偏好 / 反馈记忆 / 历史索引并行读；安全存储的三个
   键也并行。Android `sub.ai.init` 207→158ms，Linux 129→102ms。
3. `lib/app/bootstrap/post_frame_init.dart`：
   音源初始化与同步初始化并行（音源不再等安全存储 / 电池 / 网络探针），
   传输与首轮同步在两边就绪后起；新增
   `sub.sourceManager.init` / `sub.sync.start` / `sub.update.start/check` 埋点。
4. `lib/app/bootstrap/library_stack.dart`：新增 `sub.stats.maintenance`
   首帧后埋点，便于确认统计收尾 / 裁剪不回到首帧路径。
5. `tool/agent/perf.sh`：`prepare_perf_home` 每次把隔离 HOME 的窗口 bounds
   固定为 1440×900，避免 Xvfb 复用大窗口导致 CPU / 帧数据失真。
6. `tool/agent/_common.sh` + `perf.sh` / `startup.sh` / 集成测试入口（当时为 `test.sh`，现为
   `dart run tool/agent/cli.dart test`）：统一
   `linux_display_prefix`；`perf.sh` 默认无条件 Xvfb，新增 `--window` 切真实
   显示；`kill_app` 用 `pkill -x`，避免误杀调用脚本的 shell。
7. `tool/agent/perf.sh`：Linux `data` / `cpu` 自动套私有 `dbus-run-session`，
   并在缺失 `scenario.done` / `scenario.play.done` 时非零退出；`--no-build`
   可复用已有 release 产物。
8. `tool/agent/perf.sh` + `seed.sh`：Android `data/cpu` 先检查 `adb root`，
   首次安装先启动应用创建私有目录再 seed；`seed.sh` 遇到空 / 损坏
   `lx_sources.json` 回退为空脚本表，不再抛 Python traceback。
9. `integration_test/perf_flows_test.dart`：`mobile-mini-expand` 改为直接驱动
   播放页的 `SingleMotionController` 并轮询高度，避免测试坐标落在滚动区 /
   slider pan 上导致场景无效。

### 8. 验证

- `flutter analyze --no-pub`：0 error / 0 warning；
- `flutter test --no-pub`：2526 passed / 11 skipped；
- `dart run tool/agent/cli.dart test linux`：通过；`perf_flows_test.dart` 单跑通过；
- `tool/agent/perf.sh frames linux`：通过，`mobile-mini-expand` 产出 21 帧；
- `tool/agent/perf.sh data linux`：默认无头 + 私有 D-Bus，`scenario.done`
  正常，`search.source` 0.45ms；
- Android release 启动 A/B：5 次冷启动（上方 §3.2）；
- Linux 数据 / 帧 / CPU：Xvfb 无头，原始结果目录：
  - `startup-linux-20261107-205809`（最终）
  - `startup-linux-20261107-192133`（改动前）
  - `perf-linux-20261107-213741`（最终帧）
  - `perf-linux-data-20261107-212648`（最终数据）
  - `perf-linux-cpu-20261107-195111`
  - `startup-android-20261107-200007` / `-205326`
  - `perf-android-20261107-201336`
  - `perf-android-data-20261107-203847`
  - `perf-android-data-20261107-214537`（preflight 修复后复跑）

### 9. 未覆盖 / 下一步

- **真实 Android 设备**：`mobile-nowplaying-leave-return` 的 raster；
  `mobile-mini-expand` 已改为控制器驱动，不再被手势时序阻塞。
- **Windows**：本轮按用户要求跳过；恢复范围后补 `startup windows` /
  `frames windows --real`。
- **托盘内存 / 提交大小**：本轮没有做 Linux 托盘往返（Xvfb 无托盘宿主），
  Windows 实机数据仍以 `docs/memory.md` 为准。
- **2026-11-11 资源收口**：托盘缓存释放第二批 / 延迟 trim / wavy 收口 /
  prefs 与 WAL 写入合并 / 同步 journal 会话 cursor 增量，见 `docs/memory.md` §9；
  Linux 集成 5 passed / 1 skipped，Windows 实机与大队列 journal 字节 A/B 仍未覆盖。
- **Linux 无头数据链路**：首搜 250ms 的根因是系统会话总线缺 keyring /
  NetworkManager，已由 `perf.sh` 的私有 `dbus-run-session` 修复；首播仍有
  ~243ms resolve 尾巴，等真实 GPU / 真机再决定是否做播放器预打开。

## 2026-11-15 代码级低风险审查（同机 Linux 帧 A/B）

> 本轮先做静态审查再改。首次构建时 `media_kit_libs_linux` 的
> `mimalloc-2.1.2.tar.gz` 下载被重置、导致 release 构建失败；网络恢复后
> 重新构建通过，补了 Linux release 启动采样与帧场景的同机 A/B。Android
> 真机 / adb 仍不可用，Windows 未测。
>
> 口径限制：帧 A/B 各只跑 1 轮（profile + Xvfb，raster 恒 0），p99 在
> 两边都有 15–22ms 的单帧离群；只把 p95 的方向当参考，不宣称绝对收益。

### 1. 曲库聚合按失效范围拆开

`LocalLibraryProvider` 之前在任何资料库事件后都重读整张 `playlist_tracks`
（逐行 `jsonDecode(raw)`）、两次统计榜与全表 `playedTrackKeys()`，再重建
专辑 / 歌手索引与智能列表。播放历史是最高频的写入（每次切歌一条），但它
只影响「最近播放」这类行，不影响浏览索引与统计。

现在按输入拆成三段：浏览索引（收藏 + 列表 + 下载）、统计（两榜 + 已听键）、
智能列表行；`repository.changes` 的 `LibraryHistoryChange` 只重发行，收藏 /
列表变化重读浏览索引，`statistics.changes` 才重读统计。

- 资料库 provider 的通知很密（加载态、缓存释放都会 notify），改为只在
  `history` / `playlists` 引用真的换了才排重建；
- 两次 `topTracks` 从串行改 `Future.wait`；
- 之前 `repository.changes` / `statistics.changes` 的订阅没有保存、`dispose`
  也不取消，一并收口；
- 读取失败保留失效标记，下一次事件重试（旧快照继续可见）。

验证：新增 `test/library_test.dart` 钉住「历史写入不重读整库 /
统计」「收藏切换只重读浏览索引」「切换最常播放指标不读库」。

### 2. 启动 / 高频路径的零散收敛

- `MediaQuery.of → devicePixelRatioOf / sizeOf`（`track_row`、
  `app_network_image`、`playback_cover_decode`、`library_cover`、
  `playlist_cover`、`nowplaying`）：只订阅需要的 aspect，键盘 / 尺寸变化
  不再让所有可见封面 / 列表行一起重建；
- `now_playing_summary` 的收藏按钮从 `watch` 整份 `LibraryProvider` 改为
  `select` 单个布尔；
- `syncTimeText` 复用模块级 `DateFormat`（播放历史每行都会调用）；
- 播放器展开 / 收起的 `Opacity` 内层加 `RepaintBoundary`，逐帧只合成，
  不重放整棵播放器；
- `normalizeBrowseText` 的空白 `RegExp` 提为顶层；曲库详情在无搜索时跳过
  逐曲归一化，收藏页按「索引实例 + 模式 + 语言」缓存专辑 / 歌手分组；
- 歌词显示：同一 tick 的多个输出共享一份 `LyricsPresentation`；预取曲目
  去重集合改为 128 条有界 LRU；
- 音频缓存 LRU（`enforceAudioLimit`）的目录列举 / stat / 删除整体移到
  `Isolate.run`，与封面 sweep / 缓存用量扫描同一口径。

### 3. 实测（同机，2 次构建各 1 轮帧场景）

Linux release 冷启动（`tool/agent/startup.sh --runs 5`）：

| 阶段 | 中位 | 范围 |
| --- | ---: | ---: |
| 首帧 | **133ms** | 132–483ms（首轮 483ms 为构建后首次冷读） |
| 本地数据 / 资料库栈 | 66ms | 65–350ms |
| 播放栈（含媒体会话） | 76ms | 74–361ms |
| 主题 / 歌词显示 | 82ms | 79–369ms |

帧场景（`tool/agent/perf.sh frames linux`，同一台机器、同样 1440×900；
「改前」= 本轮改动 stash 后重新构建，profile / Xvfb，raster 不可用）：

| 场景（end 窗口） | build p95 改前 → 改后 | build p99 改前 → 改后 | jank16 |
| --- | ---: | ---: | ---: |
| 收藏滚动 | 3.65 → **3.31** | 3.88 → 3.77 | 0 → 0 |
| 切资料库 | 3.94 → **3.39** | 15.10 → 16.95 | 0 → 1 |
| 连续切歌 | 1.30 → 1.31 | 15.57 → 16.04 | 1 → 1 |
| 进播放页 | 2.03 → **1.86** | 3.81 → 22.64 | 0 → 1 |
| 播放页切换 | 1.02 → **0.87** | 1.02 → 0.89 | 0 → 0 |
| 播放页 ⇄ 收藏 | 2.81 → **1.79** | 4.63 → 8.45 | 0 → 0 |
| 迷你条展开 | 6.48 → **5.69** | 6.48 → 5.69 | 0 → 0 |

- p95 在 7 个场景里 6 个持平或略降，方向与本轮「减少重建 / 重读」一致；
  单轮 + Xvfb，不足以证明因果。p99 的 15–22ms 单帧在改前（切资料库 /
  切歌）与改后（进播放页）都出现过，按环境离群处理，不作为回归结论。
- 原始结果：`/tmp/molia-agent/startup-linux-20261115-210536`、
  `perf-linux-20261115-210725`（改后）、`perf-linux-20261115-210931`（改前）。

### 4. 验证与未覆盖

- `flutter analyze --no-pub`：0 issue；
- `flutter test --no-pub`：3229 passed / 11 skipped（含新增 4 条曲库聚合 +
  2 条音频缓存 LRU 用例）；
- 未测：Android 真机 / 模拟器、Windows、托盘内存、APK / bundle 体积；
  本轮也没有「切歌时按线程 CPU」的前后对比，下次优先补
  `perf.sh cpu linux` 与真实设备上的启动 / 帧。

## 2026-11-21 代码级性能：浏览索引与统计页热力图（120Hz 口径）

> 目标：1 万+ 曲库下按 120Hz 检查交互路径（单帧 `work = build + raster` 预算
> 8.33ms）。分三块：浏览索引延迟解码并移出主线程、收藏切换 / 统计页开页帧场景、
> 统计页热力图自绘与路径缓存。采集为同机 Linux / profile / Xvfb：`raster`
> 恒为 0，只有 build 可信；`jank8` 是本轮新增口径。

### 1. 口径与场景

- `FrameWindow` 新增 `jank8`（work > 8.33ms）；120Hz 看它，60Hz 仍看 `jank16` /
  `jank33`，`totalSpan` 只用于 `latency16`；
- `FrameStats.beginScenario` 从场景开始重新计 5s 周期：长场景不再被切成
  「无 label 的大窗口 + 很短的 end」，汇总表也不会只剩十几帧；
- 新场景：`desktop-favorites-toggle`（10k 行真实内存库 + `LocalLibraryProvider`，
  触发一次收藏新增 / 移除）与 `desktop-statistics-open`（400 天统计，直接 push
  `PlayStatisticsPage`）。两者只在桌面跑，Android 跳过 10k seed；
- 新 timeline 入口：`integration_test/perf_statistics_timeline_test.dart`
  （与 `perf_timeline_test.dart` 同一套 traceAction 口径，换场景）；
- `integration_test/morph_benchmark_test.dart`：`Morph.toPath` / 裁剪路径的手动
  微基准，不进默认套件。

### 2. 浏览索引

问题链路：收藏切换 / 列表曲目写入 / 下载记录变化 → `schedule(browse)` →
150ms 防抖 → `loadBrowseTracks()` 全表读 + 逐行 `jsonDecode(raw)` →
`buildBrowseIndex()` 全量去重 / 分桶 / 排序（全在 UI isolate）。

本机微基准（10k 行；JIT = 单测口径，AOT = `dart compile exe`）：

| 项 | JIT | AOT |
| --- | ---: | ---: |
| decode + buildIndex（原主线程链路） | 70ms | 22.7–33.1ms |
| buildIndex（isolate 内） | — | 22.7–24.4ms |
| `Isolate.run` spawn + 对象发送 | — | 2.3–2.6ms |
| 遍历 10k `raw`（只建惰性壳） | — | 0.10–0.11ms |
| 10k 全量解码（显式读 payload） | 43.7ms | 5.0–5.3ms |
| `_publish` 智能列表行（不含解码） | — | 约 2.5ms |

改法：

- `loadBrowseTracks` 透传 raw 原串，索引构建 / 去重不解码；
  `BrowseTrack.raw` 返回只读惰性 `MapBase` 壳，播放 / 导出首次读 payload 时才
  `jsonDecode` 并缓存；
- 单曲收藏切换按 `FavoriteToggle` 增量更新缓存的 `BrowseSource`，不再整库重读；
  取消收藏后若该曲仍在下载 / 用户列表里，由合并优先级补回；批量 / 换源 / 同步 /
  导入仍整库校准；
- 超过 2000 行时 `Isolate.run(() => buildBrowseIndex(source))` 直接发送纯数据
  对象（不再在 UI isolate 构造 wire map），失败回退主线程；
- 新增 `browse.build`（`rows` / `path: sql|incremental|isolate`）与
  `browse.publish`（`smart_rows` / `index_tracks`）埋点。

实测（合并 main 后的最终一版，`perf.sh frames linux`）：

| 场景 | frames | jank8 | work p95 | work p99 | worst |
| --- | ---: | ---: | ---: | ---: | ---: |
| `desktop-favorites-toggle` | 119 | **0** | 0.55 | **4.30ms** | 5.54ms |

同轮日志：`browse.build` 54.1–65.5ms（全部 `path=isolate`）、
`browse.publish` 1.69–2.49ms。场景与本改动同一轮引入，没有「改前」同场景帧数据；
改前成本以上面的微基准和旧链路（主线程 decode）说明，不冒充帧 A/B。

### 3. 统计页开页

基线（本改动前）：p99 80.65–122.43ms，worst 177–216ms，`jank8=2`。
timeline 归因（126.15ms 最差帧）：LAYOUT 44%、PAINT 25%、SEMANTICS 22%；
PAINT 主要是 728 格逐格 `Morph.toPath`（微基准 p50 8µs），LAYOUT 里还包含
「首帧用空快照先建 80 周 × 7 格」与同帧 GC；加载回来后再整页重建一次。

改法（不改视觉）：

- 格子轮廓改 `CustomPaint` 自绘，去掉逐格 `ClipPath` / `AnimatedBuilder` /
  内层 `SizedBox`；悬停动画只 `markNeedsPaint`；
- `Morph.toPath` 结果按 `(progress, size)` 做 256 项 LRU，静止格共用已适配 Path；
- 弹簧控制器按需创建，静止格不分配 Ticker；
- tooltip 文案惰性生成；桌面只在悬停格挂载 `Tooltip`，静止格保留
  `Semantics(tooltip:)` 供读屏读取，离开后按 Tooltip 默认 ~100ms 再消失；
- 首帧未加载一律加载态，避免空快照先建 560 格。

| 版本 | frames | work p95 | work p99 | jank8 | worst |
| --- | ---: | ---: | ---: | ---: | ---: |
| 基线 | 63 | 0.72 | 122.43 | 2 | 215.69 |
| 基线（同会话复测） | 61 | 0.73 | 80.65 | 2 | 177.20 |
| 自绘 + 路径缓存 | 61 | 0.82 | 61.87 | 2 | 179.95 |
| + 加载态 + 按需 tooltip | 61 | 0.73 | 42.50 | 2 | 148.96 |
| + 按需控制器 | 60 | 0.50 | 45.79 | 2 | 161.78 |
| 最终（恢复语义 + 合并 main） | 61 | 1.78 | 53.03 | 2 | 161.82 |

p99 在不同轮次有 40–65ms 抖动（语义树开关、GC），方向是 **126ms → 42–53ms**，
但**没有达到 8.33ms**。原因（都有 timeline 证据）：

- 剩余重帧以 LAYOUT 为主（嵌套 build ≈27ms + 同帧 GC 17–27ms），SEMANTICS ≈12ms；
- 剩余分配来自「每格一个交互 Widget / State / painter」；换成单 CustomPaint
  批量绘制估算 12–15ms，仍高于 8.33ms；
- 即使不含热力图内容，统计页 push + 页面壳 + 加载态首帧本身 9.8–11.9ms；
- 本机 Xvfb + GTK/at-spi 默认开启语义树；无 AT 环境下 SEMANTICS 归零，
  这部分不是所有用户都要付。

结论（第一版收口）：收藏滚动 / 10k 收藏切换已满足 120Hz 口径；统计页属于低频页面，
第一版按「可测收益 + 不改视觉」收口。随后又做了一版网格级批量绘制，见下。

### 4. 热力图改网格级批量绘制（同日续）

第一版收口后继续把两张热力图改成「整张网格一个 RenderObject」：

- 底色一次 `CustomPaint` 批量画完（静止格共用 `progress=0` 的缓存路径），
  数据 / 尺寸不变就不 repaint；日历图去掉「每周一个 Column」的 ListView，
  改为横向 `SingleChildScrollView` + 单一网格；
- `MouseRegion` / `Listener` / `GestureDetector` 提升到网格级，按局部坐标反算
  (row, col)；悬停 / 按压只更新一个 overlay 格与一个 Tooltip 锚点，动画只
  `markNeedsPaint`；
- 语义改由 painter 的 `semanticsBuilder` 逐格输出（tooltip 文案与悬停同源）：
  首帧只暴露 48 格、之后每帧补 48 格——本机开语义树时一次建 568 个节点实测
  10–19ms，是首帧最后一个 >8.33ms 的来源；无障碍在页面打开后才开启时预算
  直接是全量；
- 档位色板只算 5 次（+ 5 个降透明度变体），不再逐格 `withValues`；
- 实现拆到 `heatmap_grid.dart`（`part`，只共享私有声明），守住 800 行棘轮。

3 轮同机 profile（Xvfb，raster = 0）：

| 版本 | frames | jank8 | work p95 | work p99 | worst |
| --- | ---: | ---: | ---: | ---: | ---: |
| 改前（上一版三版区间） | 60–64 | 2 | 0.66–1.78 | 41.64–53.03 | 149–162 |
| 网格级批量绘制 | 62–64 | **1–2** | 0.95–3.66 | **23.32–29.32** | 130–137 |

- p99 中位 **49.65 → 27.07ms（−45%）**，`jank33` 1 → 0；
- `desktop-favorites-toggle` 3 轮仍 `jank8 = 0`、p99 2.83–3.53ms，无回退；
- 提交后独立复测一轮（`/tmp/molia-agent/perf-linux-20261121-020413`）：
  `desktop-favorites-toggle` 118 帧、`jank8=0`、p99 3.02ms；
  `desktop-statistics-open` 62 帧、`jank8=2`、p99 29.95ms、`jank33=0`；
  收藏滚动 p99 3.78ms / jank8 0。同轮 `desktop-library-switch` p99 9.63ms、
  `desktop-track-switch` p99 12.62ms 属于既有单帧离群（前几轮 p99 15–22ms
  同量级），不是本轮路径；
- timeline：最差 UI 帧 70.84 → 30.18–43.17ms，LAYOUT 51.21 → 21.64–33.41，
  SEMANTICS 12.28 → 5.13，PAINT 4.78 → 3.16–3.59，BUILD 6.32 → 3.59–3.74。

为什么仍到不了 8.33ms（两次对照）：

- 热力图整体换成 `SizedBox` 占位：p99 仍 **20.02ms**、jank8 仍 2；
- 只关热力图语义节点：p99 **23.47ms**、jank8 仍 2；
- 内容帧 ~20ms 的地板来自其它区块（逐 RenderObject self time）：日历卡 5.16ms、
  汇总数字块 4.82ms、作息卡 3.54ms、其它 M3E 卡 1.85 + 1.57ms、顶层 BUILD
  1.75ms、`RenderParagraph` 布局约 8ms；PAINT 4.4ms、页面语义约 3.2ms；
- 热力图自身只剩约 3.5ms（标签 / 滚动布局；406 次缓存路径 `drawPath` 录制
  实测 0.12ms）；push / 加载帧 6.8–9.2ms，已贴着 8.33ms 预算。

结论：热力图这一侧已收口；统计页要进 120Hz 只能动页面其它卡片 / 页面壳，
属于跨页面重构，不在本轮范围。

### 5. 验证与未覆盖

- `flutter analyze --no-pub`：0 issue；`flutter test --no-pub`：3625 passed /
  12 skipped；`docs check` OK；
- 视觉：同一 `RepaintBoundary.toImage` 在 1440×760 / 640×980 渲染改前 / 改后
  （真实 Adwaita 字体）；640 宽度像素完全一致，1440 仅选中格 26 个抗锯齿像素
  不同（最大差 17/255），格子形状、间距、选中描边、月份 / 星期标签一致；
- 未测：Windows 真实窗口 raster（120Hz 的 raster 部分仍缺）、Android 真机 /
  模拟器、iOS；真实读屏器（Orca / TalkBack）的朗读顺序与分帧补齐体感未上机
  验证，只做了 widget-test 语义断言；
- 原始结果：`/tmp/molia-agent/perf-linux-20261121-001922`（最终）、
  `/tmp/molia-agent/perf-linux-20261120-224917`（统计页基线）、
  `/tmp/molia-agent/perf-linux-20261120-235104`（同会话基线）；
  timeline：`/tmp/molia-agent/perf-linux-timeline-stats-*`。

## 当前口径补充（2026-11-21）

- ADR-0039 后，移动端顶栏播放条是唯一迷你播放器，播放页收起高度为 **0**，
  不再有页内迷你条。历史轮次里的「迷你条展开 / 收起」描述与场景名
  `mobile-mini-expand` 保留原样（场景名不变，便于跨轮比较）；当前场景驱动的是
  「0 高度 ↔ 完整播放页」。旧轮次的数字与结论仍按当时行为解读，不回填。

## 2026-11-21 桌面窗口 resize：隐藏页跳过布局

> 现象：Linux / Windows 桌面拖动窗口边缘时明显不跟手。profile 归因发现不是
> 光栅问题：窗口每变一像素，三个一级页（资料库 / 收藏 / 播放）都在做 build +
> layout，而其中两个根本不可见。

### 1. 根因（源码 + profile 两条证据）

- `lib/app/shell/shell_page_layer.dart` 原来用 `Offstage` 隐藏非当前页，注释
  也写着「省掉整页 layout」。但 Flutter 的 `RenderOffstage.performLayout`
  在 offstage 时仍会 `child.layout(constraints)`（官方文档原文也是 "laid out
  as if it was in the tree"）——只省 paint，不省 layout。
- `outgoing` 是「上一目的地」的长期标记（切页后一直保留到下一次切页），旧判定
  `offstage: !selected && !outgoing` 让上一页淡完后仍每帧布局；也就是说三个页
  面在任何时刻都参与 layout。
- 隐藏页同时依赖 `MediaQuery` / `AdaptiveLayoutScope` / `DesktopLayout`，这些
  InheritedWidget 按原始像素比较，窗口拖动时每帧通知，隐藏页跟着整页 build。
- VM timeline（0.25s resize，profile）：一个 14.01ms 的帧里，隐藏页的
  `RenderViewport → SliverGrid` 子树单独占 5.9–6.4ms（25 个 `M3ECard` 被布局），
  布局中夹了一次 1.7ms 的 major GC；`LAYOUT` p50 3.46ms / p95 6.24ms。

### 2. 改动

- 新增 `lib/app/shell/layout_skipping_offstage.dart`：契约与 `Offstage` 一致
  （`constraints.smallest` / 不 paint / 不 hitTest / 不进 semantics /
  `skipOffstage` finder 语义），但隐藏时**不调用 `child.layout`**；页面层外层
  用 `SizedBox.expand` 给 tight 约束，使它成为 relayout boundary，隐藏页内部的
  `LayoutBuilder` / `Focus` 变更只会登记到本层，不会把祖先链标脏。
- `_ShellPageLayer` 的隐藏判定改为 `!(selected || fadingOut)`，淡出期间继续
  布局，淡完立即跳过；同时修掉「上一页长期 `outgoing` 仍布局」。
- `_PageSizeInputs`：隐藏页缓存最后一次可见的 `MediaQueryData` /
  `AdaptiveLayout` / `DesktopLayout` 解析值，窗口尺寸 / DPR / 断点变化不再通
  知隐藏页；重新可见时同一帧换回当前值。`DesktopLayout` / `AdaptiveLayoutScope`
  增加 `visible`（默认 true），隐藏期间不因尺寸变化 notify。
- 顺带：`playbackCoverDecodeEdge` 按 256/384/512/600 逻辑档位向上取档（窗口短
  边 <600 时不再每像素换 `ResizeImage` key）；播放页 `_getUsesWideLayout` 只在
  版式真正切换时清三个 tab 页缓存。

### 3. 同机 A/B

口径：Linux profile（AOT）+ Xvfb 1920×1200，真实窗口由 xdotool 往返改尺寸
（内容 1100×600 ↔ 1500×850，两端都在 expanded 档、不跨 840 断点），首页固定
收藏（300 行 seed），每个采样窗口 5s；只读 `molia.frame` 的 build / work
（Xvfb 软光栅的 raster 只作噪声参考）。改前 = 基线提交的独立 bundle，改后 =
本分支；同机、同脚本、同 seed。

| 版本 | 采样帧 | build p50 | build p95 | build p99 | work p50 | work p95 | raster p50* |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 改前 | 90–94 | **5.79–5.86** | 7.86–8.04 | 8.78–12.80 | 13.05–13.27 | 15.60–15.99 | 6.83–7.08 |
| 改后 | 91–97 | **3.17–3.40** | 4.61–5.17 | 4.91–9.73 | 10.25–10.55 | 12.11–13.09 | 6.73–6.89 |

- build p50 中位 **5.80 → 3.38ms（−42%）**，p95 **7.94 → 4.64ms（−42%）**；
  work（build+raster）p50 中位 **13.14 → 10.27ms（−22%）**；
- `jank8` 两版都接近 100%：Xvfb 软光栅 p50 就有 ~6.8ms，120Hz 口径下光栅本身
  已经超预算，不能用这组数字判断真实 GPU；本轮的可用结论是 UI 线程成本下降，
  以及隐藏页不再随 resize 布局（`shell_navigation_test` 用 viewport 尺寸与
  滚动位置断言锁住）；
- 剩余 build ~3.2–3.4ms 是**当前可见页 + 壳层**在每次尺寸变化时的真实重建/重排
  成本；要继续压需要把「原始像素宽」换成更粗的尺寸通道（只让真正按像素自适应的
  子树收到通知），不在本轮范围。

### 4. 验证与未覆盖

仓库新增的 `desktop-window-resize` 场景（`flutter drive` profile，raster 恒 0）
同机 A/B：改前 / 改后各 1 轮，`--only desktop-window-resize`，同一份代码把
`lib/` stash 回基线后重跑。

| 版本 | frames | build p50 | build p95 | build p99 | jank8 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 改前 | 107 | 6.33 | 8.34 | 8.59 | 6 |
| 改后 | 106 | 5.17 | 7.07 | 8.15 | 1 |

- 这个场景用 fake 1000 行收藏 + `tester.view` 往返尺寸，只测 build/layout
  （raster 恒 0）；数字与 §3 的真实窗口不同（真实窗口还含壳层 / 顶层窗口
  重建），但方向一致：build p50 −18%、jank8 6 → 1；
- `flutter analyze --no-pub`：0 issue；`flutter test --no-pub`：3646 passed /
  12 skipped（含 `shell_navigation_test` 新增的「隐藏页不重排 / 切回按新尺寸 /
  滚动位置保留」两例）；
- 新增回归场景 `desktop-window-resize`（`tool/agent/perf.sh frames linux
  --only desktop-window-resize`）：`tester.view` 逐帧往返 1440×900 ↔ 1100×720，
  覆盖尺寸变化触发的 build/layout；桌面 drive 的 raster 恒 0，不作为光栅基线；
- 未测：Windows 真实窗口 150Hz 的 raster / 合成器路径（用户目标环境），需要
  在 Windows 上用同一 profile 包 + 真实拖拽复测；macOS 同理。

## 2026-11-23 桌面窗口 resize：作用域只按档位 / 阈值通知

> 现象（Windows 实机）：拖窗口边框时内容明显落后鼠标，同为 Flutter 的
> LocalSend 同机不卡。

### 1. 实机探测（Windows 10/11，3840×2160 @150%，144Hz，已安装的
0.5.0-beta.1+76）

用外部探针（PowerShell + SendInput）按 ~2500px/s 快速拖右下角边框 2.4s，同机
A/B LocalSend；同时采窗口矩形与光标位置、窗口消息循环响应、进程内各线程 CPU：

| 应用 | 拖拽中内容更新率 | 窗口边缘滞后 | 消息循环 p95 | 拖拽中线程 CPU |
| --- | ---: | ---: | ---: | --- |
| Molia | **52.8 fps** | p95 4.2px（= 探针固定内缩量，即完全跟手） | 3.1ms | 77% + 40% + 21% + 17% |
| LocalSend | **99.7 fps** | 同上 | 0.26ms | 36% + 12% |

- 窗口矩形跟着光标走、平台消息循环不阻塞：**不是原生 resize 循环 / frameless
  命中测试的问题**（nativeapi 在 Windows 保留 `WS_CAPTION | WS_THICKFRAME`，
  只由 `WM_NCCALCSIZE` 吃掉非客户区）；
- Molia 每个尺寸变化只出到 1/3 刷新率的帧、CPU 是 LocalSend 的 3 倍：瓶颈在
  **每帧出图成本**。注意 150% 缩放下可见边框只有 ~3px（窗口矩形外还有 ~9px
  不可见阴影沟），探针瞄 `GetWindowRect` 的角点会落在阴影里点不中窗口，
  需用 `DWMWA_EXTENDED_FRAME_BOUNDS` 定位。

### 2. 根因（每像素重建）

- `MyApp.build` 里 `AdaptiveLayoutScope.scope(context)` / `DesktopLayout.scope`
  读 `MediaQuery.sizeOf`：依赖挂在**整个壳层**上，窗口每动 1px，Scaffold +
  AppBar + 导航轨 + 底部播放条全部重建；
- `AdaptiveLayout` 的相等性、`DesktopLayout.updateShouldNotify` 都把原始像素
  宽算进判据：可见页（收藏正文 / 搜索结果整棵 `CustomScrollView` / 曲库详情）
  跟着逐像素重建；
- `responsive.dart` 的 `layoutType` / `horizontalPadding` / `isLargeScreen` 等
  结构判据直接读 `MediaQuery`，但结果只有四档：收藏页与表格行因此也逐像素
  build；
- `nowplaying_desktop_layout` 的播放器列宽读 `contentWidth`（连续值），是唯一
  真正需要原始宽度的消费方。

### 3. 改动

- `AdaptiveLayout`：相等性只看 `sizeClass` + `isShortViewport`；新增
  `AdaptiveLayoutScope.host`（宿主读一次 `MediaQuery.sizeOf`，向下只在档位
  翻转时通知），壳层不再直接依赖原始尺寸；
- `DesktopLayout`：`updateShouldNotify` 只比派生判据（平台位 / 栏宽 /
  标准与历史两档表格阈值）；新增 `DesktopLayout.host`；
- 播放器列宽改在本层 `LayoutBuilder` 按约束算（`nowplaying_desktop_layout`）；
- 新增 `lib/widgets/viewport_class.dart`：`ViewportClassScope` 只按
  `DeviceType`（350/400/600/900 四档）通知，`layoutType` / `horizontalPadding`
  / `isLargeScreen` 等改读它；`screenWidth/size` 保持原始像素给弹层等叶子；
  宿主放在 `themed_app` 的 `appBuilder` 里；
- `DesktopShell` 的搜索条占位盒（`GlobalSearchOverlay.barTopFor` 读窗口高）
  收进 `Builder`，避免整个骨架跟着高度逐像素重建。

### 4. A/B（Linux / Xvfb / profile，`desktop-window-resize`）

| 版本 | build p50 | build p95 | jank8 | latency16 |
| --- | ---: | ---: | ---: | ---: |
| main 基线 | 4.41 | 5.06 | 0 | 0 |
| 本分支 | 3.73 | 5.22 | 1 | 0 |

- build p50 **−15%**；p95 / jank 在噪声内（两个版本各自的首轮样本分别是
  4.4/12.16/24 与 11.61/17.45/87，同机重跑即回落，不作结论）；
- 这个场景用 `tester.view` 改尺寸，逐像素重建被测试宿主削弱，且
  `buildDuration` 含布局：它主要衡量可见页重排，对本次「去通知」不敏感。
  改动的收益应按 Windows 真实窗口复测（同上探针，`-Apps molia,localsend_app`）；
- `flutter analyze --no-pub` 0 issue；`flutter test --no-pub` 3771 passed /
  12 skipped；新增回归用例锁住「同档位 ±1dp 不重建、跨档位 / 阈值必须重建」
  （`test/app/adaptive_layout_cases.dart`）。

### 5. 未验证 / 下一步

- 本机 Windows 侧 Flutter 是 Dart 3.13.5，仓库要求 `^3.14.0`，**无法在 WSL
  构建同版本 Windows profile 包**；上表 Windows 数字来自已安装 beta，改动后的
  真实窗口帧率需要在 Windows 上用同版本 SDK 构建后复测；
- 剩余嫌疑在光栅侧：LocalSend 的引擎是 Dart 3.11.5（Flutter 较早版本，Windows
  上大概率仍是 Skia），Molia 的 3.14 引擎同时带 Impeller / Skia。要排除渲染
  后端，用 `--no-enable-impeller` 构建一次 Windows profile 包做同探针 A/B；
  该开关只在引擎命令行，已安装的 release 包不能靠环境变量临时切换。

## 2026-12-20 Android 冷启动首帧前收敛（模拟器 A/B）

> 详细口径与改动表见 `docs/performance.md` §7.2。同模拟器（`emulator-5554`，
> x86_64，headless 软件渲染）、release APK、`tool/agent/startup.sh android --runs 5`。
> 改前原始日志：`/tmp/molia-agent/startup-android-20261220-210654`；改后：
> `/tmp/molia-agent/startup-android-20261220-214250`。

| 口径 | 改前中位 | 改后中位 |
| --- | ---: | ---: |
| `Activity TotalTime` | 1111 | 861 |
| 应用内「首帧」 | 208 | 107 |
| 本地数据/资料库栈 | 119 | 16 |
| 播放栈（含媒体会话） | 186 | 20 |
| 主题/歌词显示 | 195 | 41 |

- 首帧前不再等主库 Drift 预热、第二个 SQLite 凭据 isolate、桌面窗口 / 托盘
  装配、诊断历史与日志落盘、歌词权限通道、音频会话通道、媒体会话激活；Android
  生产会话恢复改为启动最早阶段的短命 isolate 原始 SQLite 快读（首次写入有效，
  旧 schema / 异常回退 Drift）。
- 后台冷启动与 Android Auto 保留原语义：不等首帧、不激活系统媒体会话，收到
  播放入口再激活；原生歌词控制器首次使用时才创建。
- 验证：全量 `flutter test --no-pub` 通过；`flutter analyze --no-pub` 0 issue；
  注入恢复会话后冷启动日志确认恢复（3 首 / 下标 1 / 20s），无插件或 Media3
  崩溃。真机与干净首装大样本未测。

## 2026-12-20 歌曲列表快速滚动图片加载：Android 模拟器 profile A/B

> 现象：歌曲列表快速滚动时大量新行同时开始缓存查询 / 解码 / 淡入，帧尾
> （>33ms）明显偏多。改动按实际使用节奏分档：未滚动过的新列表首屏按空闲并发
> 8 放行；滚动中并发收紧到 4；快速甩动（>1200px/s）逐帧延迟缓存缺失图片；
> 已滚动过的列表停稳 / 连续甩动间隙仍按 4 收尾，避免一次放出整屏解码；请求方
> 已卸载的排队任务跳过；`CachedNetworkImage` / OctoImage 换成单控制器
> `ScheduledImage`。实现在 `lib/widgets/image_load_scheduler.dart` +
> `lib/widgets/scheduled_image.dart`。

**口径**：`emulator-5554`（API 37 x86_64，`wm size` 945×2100 / density 420，
`swiftshader_indirect` 软件渲染）。主应用 profile APK（`flutter build apk
--profile --target-platform android-x64 --dart-define=MOLIA_PERF_TRACE=true`），
`tool/agent/seed.sh android covers 250` 注入 250 首带 1000×1000 本地封面的收藏；
启动前清掉 `favorites_scroll_offsets` 并固定首页为收藏。等应用首个 5s 暖场
`molia.frame` 汇总后清 logcat，连续执行
`adb shell input swipe 472 1700 472 1000 150` 60 次（约 11.6s 快速甩动，覆盖
约 250 行），采集滚动期间的两个 5s `molia.frame` 窗口；改前 / 改后各 3 轮，
共各 6 个窗口。改前 = 基线提交 `ea580349`（旧版 `AppNetworkImage` 实现），
改后 = 本分支（新调度器 + `ScheduledImage`），两边使用同一份性能场景与注入数据；
同机、同 seed、同脚本。软件渲染下 raster 绝对值偏大（p50≈16–20ms），只做同机
相对比较。

| 指标（每 5s 窗口） | 改前中位（范围） | 改后中位（范围） | 变化 |
| --- | ---: | ---: | ---: |
| `frames` | 225（209–240） | 268.5（246–287） | **+19.3%** |
| `build_p50` | 3.56（3.28–4.02） | 3.17（3.01–3.40） | −11.0% |
| `build_p95` | 13.27（12.92–13.50） | 11.47（10.18–12.43） | −13.6% |
| `build_p99` | 16.47（14.54–18.30） | 14.47（12.67–16.29） | −12.1% |
| `raster_p50` | 19.74（19.63–20.05） | 16.17（15.96–18.96） | −18.1% |
| `raster_p95` | 25.33（24.82–26.21） | 22.13（20.78–25.00） | −12.6% |
| `raster_p99` | 26.87（26.55–29.90） | 25.12（22.66–26.76） | −6.5% |
| `work_p50` | 24.09（23.70–24.58） | 20.60（20.40–23.61） | −14.5% |
| `work_p95` | 34.99（33.35–36.09） | 28.91（28.17–33.07） | −17.4% |
| `work_p99` | 38.72（37.79–41.59） | 32.47（30.49–36.44） | −16.1% |
| `jank33` 帧数 | 19（13–30） | **2（1–12）** | **−89.5%** |
| `jank33` 占比 | 8.90% | **0.72%** | **−91.9%** |
| `worst_ms` | 52.14（49.49–59.94） | 48.33（45.11–55.73） | −7.3% |
| `image_cache_mb` | 13.20（10.48–15.92） | 10.02（7.56–13.97） | −24.1% |

- 6 个窗口的范围不重叠：改前每个窗口 `jank33` 13–30 帧，改后 1–12 帧；
  窗口渲染帧数从 209–240 提到 246–287。软件渲染下 `jank8` 两版都是
  全帧超预算（raster p50 已 >8.33ms），以相对变化看结论。
- 这版调参来自真实使用节奏：首屏 / 新列表不被限流拖慢；滚动中与已滚动过的
  列表停稳后都按 4 收尾，避免了「两次甩动之间的空闲瞬间一次放出整屏」导致
  二次卡顿（中间试验把停稳改成 8 时，窗口反而出现 22–30 帧 `jank33` 的抖动）；
  同时甩动阈值提到 1200px/s，正常慢速拖动仍会加载新行封面。
- 滚动结束后截图确认可见行封面已正常显示；`image_cache_mb` 降低对应滚动中
  已离屏行不再继续解码（排队任务被跳过），不是把截图占位移到窗口外。
- 配套的 `flutter drive` 场景 `mobile-favorites-covers-scroll`
  （`tool/agent/perf.sh frames android --only mobile-favorites-covers-scroll`）
  覆盖同一封面列表路径；drive 的 raster 恒 0，只作 build 回归入口，真实掉帧
  差异必须看上面的 profile 主应用计时口径。


## 2027-01-01 Linux 启动首帧前收敛（同机 A/B）

> 完整分段与代码口径见 `docs/performance.md` §5.8；这里只留可复核的 A/B 结论。

- 采样：同一台机器、`tool/agent/startup.sh`（Linux / Xvfb 无头 / release 冷启动）。
  改前 `/tmp/molia-agent/startup-linux-20270101-153110`（5 次，中位 **127ms**）；
  改后 `/tmp/molia-agent/startup-linux-20270101-155917`（11 次，中位 **52ms**，
  范围 43–56ms），首帧中位 **−59%**。
- 首帧前 `molia.startup` 装配：窗口就绪 21→8ms、本地数据 / 资料库 63→3ms、
  播放栈 81→3ms、主题 / 歌词 85→8ms、同步 / 更新 85→8ms；首帧前只剩 ~8ms。
- 主要改动：`desktop_audio_init_io.dart` 拆出首帧前只注册后端、libmpv dlopen
  （首帧后实测 ~41ms）移入首帧后下一事件循环；`WindowChrome` 的 Linux 窗口图标
  （~20ms）改为首帧后补、chrome 初始化与各栈并行（~2ms）；Linux MPRIS 激活后台
  推进不阻塞首帧（首帧前激活 0ms）；启动会话快读用 `existsSync` 单次 stat，
  `sub.session.load` 11→3ms。
- 验证：`flutter analyze --no-pub` 0 issue；`flutter test --no-pub` 全量 4770 用例
  通过（16 skip）；release 启动日志无 media_kit / MPRIS 初始化错误。
- 未测：Windows / Android / macOS 未采样；Xvfb 首帧后 MPRIS 激活 ~247ms 受
  无头环境平台线程争用影响，不当作真机绝对值。


## 2027-01-01 Android 冷启动首帧前收敛（模拟器交替 A/B）

> 完整口径、正确性说明与原始日志目录见 `docs/performance.md` §7.3。

- 口径：同一 `molia_api37` 模拟器（x86_64 / headless 软件渲染），改前 commit
  `a53e82be` vs 改后本提交，无会话夹具；B1 → F1 → B2 → F2 交替各 5 次
  `am start -W -S` 冷启动。
- 结果：应用内首帧中位 **85ms → 71ms（−16%）**；首帧前 `molia.startup` 装配
  **67ms → 22ms**；系统 `Activity TotalTime` ~**800ms → 785ms**（在引擎 / 首帧
  光栅主导的模拟器噪声内）。
- 改动：`MainActivity.onCreate` 提前在后台线程预取 `FlutterSharedPreferences`；
  `PlaybackSessionRepository` 增加 `playback_session_present_v1` 提示，无会话时跳过
  path_provider + SQLite 短命 isolate，写 payload / clear 维护且有失败安全约束，
  `seed.sh` 注入 / 恢复同步提示；移动端 `startGlobalHotkeys` 直接完成。
- 验证：analyze 0 issue、全量 `flutter test --no-pub` 通过；`seed.sh session` 冷启动
  确认恢复 3 首 / 下标 1 / 20s，`seed.sh restore` 后无会话快路径 2–3ms。
- 未测：真机与不同 Android 版本的 SharedPreferences / 启动器差异；模拟器系统
  `Activity TotalTime` 波动较大，不作为真机绝对值。


## 2027-01-01 Windows 冷启动首帧前收敛（同机交替 A/B）

> 完整分段、行为说明与原始日志目录见 `docs/performance.md` §4.2。

- 口径：同一台 Windows 11（26H2）机器，Windows 侧 Flutter 3.50.4 / Dart 3.14.4，
  release x64（`--dart-define=MOLIA_PERF_TRACE=true`），
  `tool/agent/startup_windows.ps1 -NoBuild -Runs 5`；改前 = `3e270199`，改后 =
  本提交，B1 → F1 → B2 → F2 交替各 5 次，共各 10 次冷启动。
- 结果：应用内首帧中位 **295ms → 83ms（−72%）**；首帧前 `molia.startup` 装配
  **280ms → 67ms**；进程起→窗口可见（`MainWindowHandle` 50ms 轮询）中位
  **651ms → 414ms（−36%）**。`sub.windowChrome.init` 248→37ms，
  `sub.session.load` 134ms（主阻塞下）→ 预取已完成 0ms。
- 改动：`WindowChrome` 在 Windows 上把 `titleBarStyle` 与恢复 `bounds` 推迟到
  首帧后；runner 去掉 `OnCreate` 的 next-frame `Show`，新增 `showCloaked` /
  `revealCloaked`；Dart 首帧回调 `show()` 先 cloak 映射窗口、套用推迟的装饰与
  最大化、再解除 cloak，避免原生标题栏 / 默认几何闪现。`PlaybackSessionRepository`
  在 Windows 同步读库解码（`Isolate.run` 冷启动 ~120ms → 同步 ~15ms），其它平台
  保留 isolate；`playback_session_present_v1` 提示只在变化时落盘。
- 验证：截图与窗口 rect 确认恢复几何（896,157,1168×761）与自绘顶栏；`flutter analyze
  --no-pub` 0 issue；`flutter test --no-pub` 全量通过；docs check 通过。
- 未测 / 口径：仅一台 Windows 11 机器；`wall_ms` 50ms 轮询与宿主抖动有偶发离群值
  （改前 410ms 一次、改后 531ms 一次）；cloak 映射到解除约十几毫秒，句柄检测可能
  略早于真正可见。不同机器 / 缩放 / Defender 冷扫描未覆盖；Windows 固定引擎启动
  （FlutterViewController ~210ms + runner OnCreate ~40ms）仍是总时长主力。

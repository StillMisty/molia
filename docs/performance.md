# 性能基线：启动、包体积与互操作

> 本文只记**可复现的数字**与**为什么这样改**。改动前的每一步都用同一脚本在同一台机器
> 上采样（release / 冷启动 / 5 次取中位），「首帧」那行即用户可感总时长
> （`lib/app/bootstrap/startup_trace.dart` 的 `molia.startup` 埋点，release 也输出）。
>
> 采样脚本：`tool/agent/startup.sh`（见 §3）。启动全表基线：2026-10-18（Linux）；
> Windows 基线：2026-10-21（§4.1）；2027-01-01 启动优化 A/B 见 §4.2。
> 全链路体检与后续复测归档见 `docs/performance-audit.md`（最新一轮 2027-01-01）。

---

## 1. 结论（一行）

桌面 release 冷启动「首帧」中位数 **293ms → 207ms（−29%）**，全部改动对用户
可见行为无影响：装配期串行等待改并行、同步/更新两个可选子系统初始化后移到首帧之后。
Windows 干净启动应用内首帧 **318–338ms**、墙钟进程起→窗口可见
**1.36–1.45s**，其中约 1.0–1.1s 是引擎 / 进程 / DLL 固定成本；强杀或更新后
残留的陈旧单实例锁曾额外等待 **~2.1s**（首帧 2.66s → 0.32s）；§5.6 曾用 OS 级
pid 存活判定缩短这段，2026-11 起改为 OS 文件锁，2026-12 起改为 nativeapi 单实例锁
（ADR-0042），都不再有陈旧锁判定。

改完后剩下的 **~207ms 里有 ~190ms 是进程外的固定成本**：
GTK 建窗 ~46ms + libmpv `dlopen` ~39ms + 引擎与首帧渲染 ~100ms；我们自己 Dart 侧
的装配只剩 ~20ms。

**2027-01-01 Linux 复测（§5.8）**：同一台机器、release 冷启动 11 次，首帧中位
**127ms → 52ms（−59%）**；首帧前 Dart 装配收敛到 **8ms**。libmpv `dlopen`
（~41ms）与 Linux 窗口图标（~20ms）移到首帧后的下一事件循环，窗口 chrome 与
栈装配并行，播放会话启动快读的 `stat` 改同步，Linux MPRIS 激活改为后台推进。
macOS 本轮未实测（Windows 复测见下一段）。

**2027-01-01 Android 复测（§7.3）**：同一模拟器、release APK、无会话夹具、交替
A/B 各 10 次，首帧中位 **85ms → 71ms（−16%）**，首帧前 `molia.startup` 装配
**67ms → 22ms**；系统 `Activity TotalTime` 约 **800ms → 785ms**（引擎 / Impeller /
首帧光栅仍是主要固定成本，模拟器噪声内）。

**2027-01-01 Windows 复测（§4.2）**：同机 release 冷启动、交替 A/B 各 10 次，
应用内首帧中位 **295ms → 83ms（−72%）**，首帧前 `molia.startup` 装配
**280ms → 67ms**，进程起→窗口可见（50ms 轮询）**651ms → 414ms（−36%）**。
Windows 首帧前 `titleBarStyle` / `bounds` 各约 100ms 的 SetWindowPos 移到首帧后
cloak 期间应用，播放会话快读在 Windows 改同步读库解码（`Isolate.run` 短命
isolate 冷启动 ~120ms → 同步 ~15ms）。

**改动门槛**：性能改动必须给同机、同口径的 A/B（原始日志目录）；只做结构解耦 /
补埋点而没有可测收益时，提交说明与文档要标明，不冒充性能提升；既无收益又无结构
必要的改动回退，不留在仓库里。

**Review 清单**（性能改动）：

- **搬回主线程**：把整段工作挪进 isolate 后，追一遍 publish / 派生 / UI 适配路径，
  别在下一跳又把 O(n) 解码、格式化、排序搬回 UI isolate（本次 `_publish` 就把
  10k raw 解码搬了回来，43.7ms）。
- **直接发对象**：`Isolate.run` 优先直接发送纯数据对象；为跨 isolate 构造全量
  wire map 本身就是 UI 线程成本（10k 行 4–11ms），还会带来字段子集漂移。
- **行为回退**：交互组件优化要核对语义树（Tooltip → `Semantics`）、出现 / 消失
  时序、选中与焦点态、几何与视觉；只测帧不算通过。
- **AOT 口径**：JIT 微基准只能比较量级；宣称收益前用 release / AOT（如
  `dart compile exe`）复测，给不出同机 A/B 就标「结构改动」。

## 2. 测量方法

- **只用 release 产物**：debug 的首帧含 JIT / 断言开销，历史 debug 数据在 1.5–2.4s，
  完全不能代表用户可感时长（release 是它的 1/7）。
- **冷启动、逐次新进程**：每轮 `TERM` 掉上一轮进程，跑 5 次取中位数（抖动 ±5ms）。
- **无头显示**：`xvfb-run -a` + `env -u WAYLAND_DISPLAY GDK_BACKEND=x11`（只改
  `DISPLAY` 不够：GDK 见到 `WAYLAND_DISPLAY` 会优先连真实合成器）。
- **测量机器**：2026-10 的作者采样环境，WSL2（Arch，20 vCPU / 23GB），
  Flutter 3.47.7 / Dart 3.13.5；其它机器的绝对值不可直接对比，只看量级。
- **Windows 说明**：2026-10 的基线用 CI `windows-dev` 的 release 产物，在
  Windows 上从 `molia.exe` 重定向 stdout 抓 `molia.startup`，并用
  `MainWindowHandle` 轮询「进程起 → 窗口可见」的墙钟。2027-01-01 复测时 WSL
  已可调用 Windows 侧 Flutter SDK（`C:\Tools\flutter\bin\flutter.bat`，
  3.50.4 / Dart 3.14.4）与 `tool/agent/startup_windows.ps1`：release x64 构建，
  每次新进程、重定向 stdout、`Process.MainWindowHandle` 50ms 轮询；同机交替
  A/B 各 10 次取中位。引擎 / DLL 加载是 Windows 的固定成本，不能拿 Linux 的
  207ms 代替。

## 3. 复测方法

```bash
tool/agent/startup.sh                 # Linux 桌面：构建 release 后采样 5 次，打印中位数
tool/agent/startup.sh android         # Android：默认取运行中的模拟器（先 dart run tool/agent/cli.dart emu start）
tool/agent/startup.sh --runs 9        # 采样 9 次
tool/agent/startup.sh --no-build      # 复用已有产物（只重测）
tool/agent/startup.sh --window        # Linux：在真实显示上跑（WSLg 会弹窗）
```

Windows 在 Windows 侧 PowerShell 里跑：

```powershell
powershell -ExecutionPolicy Bypass -File tool/agent/startup_windows.ps1 `
  -Flutter C:\Tools\flutter\bin\flutter.bat -Runs 5
```

`-NoBuild` 复用 `build\windows\x64\runner\Release\molia.exe`；结果写
`startup-run-N.log` 与 `startup.jsonl`（`wall_ms` 是 `MainWindowHandle` 首次非零的
墙钟，受 50ms 轮询粒度限制；`first_frame_ms` 是应用内 `molia.startup: 首帧`）。

- 结果落在 `${TMPDIR:-/tmp}/molia-agent/startup-<平台>-<时间戳>/`：每轮原始日志 `run-N.log`
  + `summary.txt`（各阶段中位 / 最小 / 最大 / 原始样本）。
- Android 模式会构建 release APK 并按设备 ABI 安装（`am start -W -S` 冷启动 + logcat
  抓埋点）；汇总表里多一行 `Activity TotalTime`——那是 `am -W` 的系统口径（进程起到首帧
  绘制），与应用自己的「首帧」不是同一把尺。
- 脚本会删 `build/flutter_assets` 与 `build/linux/x64/release/bundle`（install
  产物）；`linux/flutter/ephemeral` 只在引擎明显不是 release（>20MB，常见于
  跑过 `--analyze-size`）时删。保留中间产物做增量构建。**不要** `rm -rf
  build/linux/x64/release`：那会连带删掉 media_kit_libs_linux 下载的
  `mimalloc-2.1.2.tar.gz`，而它的下载在受限网络下会失败（CMake 只报
  "Integrity check failed"，实际是 0 字节文件）。真遇到时手动放一份 MD5 为
  `5179c8f5cf1237d2300e2d8559a7bc55` 的 tarball 到该目录即可。

### 3.1 跑测前置条件（2026-11 补充）

- **Linux 默认无头**：`perf.sh` / `startup.sh` / `dart run tool/agent/cli.dart test` 默认套 Xvfb，
  不会把窗口弹到 WSLg；只有显式 `--window` 才用当前真实显示。手动跑时也要
  `env -u WAYLAND_DISPLAY GDK_BACKEND=x11`，只 unset `DISPLAY` 不够。
- **headless 默认注入 `NO_AT_BRIDGE=1 GTK_A11Y=none`（best-effort）**：没有真实
  AT 时 at-spi 可能仍建语义树，把 SEMANTICS 成本混进帧 / 启动数字。实测
  Xvfb + `integration_test` 下这两个环境变量并不会关掉引擎上报的 accessibility
  （`semanticsEnabled: false` 也无效），所以 **SEMANTICS 仍属环境成本**；
  `--with-at` 只控制测试是否主动建语义 handle。跨轮比较必须同机同环境。
- **WSL / 容器要私有 D-Bus**：`perf.sh data/cpu linux` 已自动套
  `dbus-run-session`。没有 NetworkManager 时，系统会话总线会让电量 / 网络
  探针卡 40s+，症状是 `scenario.source` 迟迟不出现、搜索看起来超时。
  （2026-11-14 起凭据走本机数据库，不再有 keyring 等待。）
- **Android data/cpu 用 release 包**：需要 `adb root`（release 包不可
  `run-as`）；首次安装后 `perf.sh` 会先启动一次应用创建私有数据目录，再注入
  mock 音源。直接手跑 `seed.sh mock-source` 前也要先启动应用一次。
- **Xvfb 首屏软件光栅会放大帧 / 起播**：Linux headless 的 `raster` 可能到
  数百 ms，不要把该场景的帧 / 首播时延当成真实 GPU 基线；搜索请求本身已由
  私有 D-Bus 隔离。
- **隔离 HOME 的窗口 bounds**：`perf.sh` 每次固定 1440×900；复用大窗口会让
  Xvfb 软件光栅把 CPU / 帧数据拉满，实测出现过 98% 平台线程。

## 4. 结果（中位数，ms；2026-10-18 Linux）

| 阶段 | 基线 | 依赖升级后 | 并行化 + 后移后 | 撤掉预热实验后（现状） |
| --- | ---: | ---: | ---: | ---: |
| 窗口就绪 | 54 | 54 | 49 | **46** |
| 本地数据/资料库栈 | 124 | 123 | 100 | **98** |
| 播放栈（含媒体会话） | 134 | 132 | 109 | **107** |
| 主题/歌词显示 | 136 | 135 | 111 | **109** |
| 同步栈 | 174 | 173 | 111 | **109** |
| 更新栈（装配完成） | 189 | 187 | 111 | **109** |
| **首帧** | **293** | **288** | **211** | **207** |

- 「基线」= 依赖升级前（`chore(deps)` 提交之前）。
- 「依赖升级后」= `flutter pub upgrade`（17 包）+ Flutter 3.47.7：与基线之差在噪声内，
  **依赖升级没有带来启动回归**。
- 最后两列之差是 §5.4 的否证实验（撤掉后回到 207ms）。

### 4.1 Windows（2026-10-21）

| 场景 | 构建 | 应用内首帧 | 墙钟（进程起 → 窗口可见） |
| --- | --- | ---: | ---: |
| 干净启动（无陈旧锁） | beta.14（改前） | 327ms（窗口就绪 163ms） | 1392ms |
| 强杀后启动（陈旧锁） | beta.14（改前） | 2662ms（窗口就绪 2445ms） | — |
| 干净启动（无陈旧锁） | dev54（改后） | 338ms（窗口就绪 170ms） | 1445ms |
| 强杀后启动（陈旧锁） | dev54（改后） | **318ms**（窗口就绪 161ms） | **1363ms** |

- dev54 分段：窗口就绪 161–170ms → 本地数据/资料库 171–188ms → 播放栈
  185–205ms → 主题/歌词显示 300–321ms → 首帧 318–338ms；`sub.hotkeys.attach`
  2ms、`sub.desktop.build` 0ms、`sub.lyricsDisplay.build` 114–116ms；
- 应用内首帧与墙钟的差 ≈ **1.0–1.1s**，是进程启动、Flutter 引擎 / Impeller、
  插件 DLL（含 ~30MB libmpv）加载的固定成本；干净启动的 327→338ms 在噪声内；
- 强杀 / 更新器终止应用曾在 `single_instance.lock` 留下已退出进程的 pid，旧逻辑
  仍去连它的 loopback 端口，等满 2s 超时 + 300ms 重抢才继续，额外 **~2.1s**；
  §5.6 的 OS 存活判定先修掉这段（dev54 日志「锁进程 … 已退出，立即重抢」）。
  当前实现已改用 nativeapi 单实例锁（ADR-0042），文件锁、sidecar 与 pid 存活判定
  均已删除；强杀 / 更新后的再次启动不再有陈旧锁等待。

### 4.2 Windows（2027-01-01 启动首帧前收敛，同机交替 A/B）

同一台 Windows 11（26H2）机器，Windows 侧 Flutter 3.50.4 / Dart 3.14.4，
`flutter build windows --release --dart-define=MOLIA_PERF_TRACE=true`（x64），
`tool/agent/startup_windows.ps1 -NoBuild -Runs 5`。改前 = `3e270199`（复制项目到
`C:\Users\Still\molia-win-base` 构建），改后 = 本提交（`C:\Users\Still\molia-win`），
按 B1 → F1 → B2 → F2 交替各 5 次（共各 10 次冷启动）；原始日志：
`/tmp/molia-agent/startup-windows-20270101/{baseline-b1,baseline-b2,final-f1,final-f2}/`。

| 口径（10 次合并，ms） | 改前中位 | 改后中位 | 改后最小–最大 |
| --- | ---: | ---: | ---: |
| 应用内 `molia.startup: 首帧` | **295**（279–303） | **83（−72%）** | 81–85 |
| 首帧前装配（`窗口就绪`） | 280（265–289） | **67（−76%）** | 65–69 |
| ├ `sub.windowChrome.init` | 248（232–258） | 37（−85%） | 35–39 |
| ├ `本地数据/资料库栈` | 136（124–140） | 37 | 34–37 |
| ├ `播放栈（含媒体会话）` | 266（249–275） | 49 | 47–50 |
| ├ `sub.session.load` | 134（118–136） | ~0（预取已完成） | 0 |
| └ `主题/歌词显示` | 280（265–289） | 67 | 64–69 |
| 进程起→窗口可见（`wall_ms`，50ms 轮询） | **651**（410–771） | **414（−36%）** | 379–531 |

- **Windows 原生窗口装饰后移到首帧后**：首帧前 `window.titleBarStyle = hidden`
  与恢复几何 `window.bounds = ...` 在隐藏窗口上各触发一次约 100ms 的同步
  SetWindowPos（nativeapi 内部走窗口线程 / Windows 帧更新）；同一调用在首帧后
  可见 / cloaked 窗口上只要十几毫秒。改动把这两步存为 `_pendingTitleBarStyle` /
  `_pendingStartupBounds`，`ensureInitialized` 只做轻量属性 / 监听；runner 移除
  `OnCreate` 里的 next-frame `Show`，由 Dart 首帧回调 `WindowChrome.show()` 统一
  显示：先用 runner 的 `showCloaked`（DWM cloak + ShowWindow）映射窗口，套用
  推迟的标题栏 / 恢复几何与最大化，再 `revealCloaked` 解除 cloak。用户看不到
  中间态，也不会闪出原生标题栏或默认几何。测试中窗口 outer rect 恢复为
  prefs 里保存的 `896,157,1168×761`（150% 缩放下的逻辑值），截图确认自绘顶栏。
- **Windows 启动会话快读改为同步**：`Isolate.run` 在 Windows 冷启动实测约
  120ms（短命 isolate 创建 / 调度成本），而同步读 SQLite + 解码典型 3 首会话
  约 15ms；启动最早期的 UI isolate 尚未提交任何可见帧，`Platform.isWindows`
  分支直接同步读，其它平台仍保留短命 isolate。同时 `playback_session_present_v1`
  提示只在值变化时落盘，已有会话的启动不再每次重写偏好文件。
- **未覆盖 / 口径**：只测了这一台 Windows 11 机器（WSL2 宿主，x64 release，
  `MainWindowHandle` 50ms 轮询）；`wall_ms` 的 50ms 粒度与偶发宿主负载会造成
  抖动（改前有一次 410ms，改后有一次 531ms），首帧埋点中位数更稳定；cloak
  映射到解除 cloak 之间约十几毫秒，脚本检测到句柄非零可能略早于真正可见。
  仍需覆盖不同机器 / 缩放 / Defender 冷扫描等环境；Windows 固定引擎启动
  （`FlutterViewController` 构造 ~210ms + runner OnCreate ~40ms）仍是进程起
  总时长的主要部分。

## 5. 逐项：改了什么、实测多少

### 5.1 装配期等待改并行（≈ −28ms）

- 窗口前缀三项互不依赖 → `(WindowSettings.load, SystemFontsService.loadPlatformDefaultFamily,
  SingleInstance.acquire).wait`：实测这三项自身合计 ≈0ms（Windows 上字体经
  nativeapi `SystemTypography` 读系统字体参数，不再起 `reg.exe` 子进程），并行后
  完全被后面的建窗遮住。（2026-10 字体口径再修正：Windows 默认字体恢复为读取
  `MessageFont` 的系统 UI 字体，第三项恢复；并行结论不受影响。）
- 本地数据栈与资料库栈互不依赖 → 并行装配。内部细分（实测）：`dataSaver.init`
  8–9ms、`downloadSettings.init` 0ms、`syncState.init` 0ms、统计 init / 换源 init /
  DB `maxVersion()`（当时含 drift 库打开）11–12ms、`downloadService.init` 12–13ms；
  串行是相加，并行取最大值。

### 5.1a 2026-10 播放会话入库后的主库预热

播放会话迁入主库后，冷启动恢复态仍要在**首帧前**读出会话，语义没有改变。
`main` 在本地数据 / 资料库装配期间并行触发主库首个查询（`sub.db.prewarm`），
首帧前 await；会话读取本身另记 `sub.session.load`。这两项是首帧内容的前置，
不再属于「DB 完全首帧后」：

- `LibraryRepository.maxVersion`、统计收尾 / 裁剪、下载记录加载仍在首帧后；
- Windows 首次升级的旧库复制（DB + `-wal` + `-shm`）与 schema v1→v2 迁移是
  一次性成本，看 `sub.db.prewarm` 拉长的那一次；之后冷启动只有正常开库 / 读取。

### 5.2 同步栈初始化后移（≈ −38ms）

`buildSyncStack` 里 `await syncProvider.init()` + `await scheduler.start()` 移到
首帧之后（新的 `startSync`，由 `post_frame_init.dart` 调用）。调度器要跑
**电量 / 网络探针**（`SyncScheduler.refreshEnvironment`），不参与首帧内容；
同步设置页在首帧后才可能被打开，状态面看不到差别。凭据已迁到本机数据库，
启动路径不再依赖系统钥匙串。失败仍不阻断启动（口径不变，见
`docs/pitfalls.md` #31）。

### 5.3 更新栈后移（≈ −14ms）

`buildUpdateStack` 变成纯构造（无 IO），`PackageInfo.fromPlatform()` + 偏好 +
平台信息的读取收进 `UpdateProvider.start()`，首帧后与自动检查（本来就排在首帧后）
串起来。读不到包信息仍按 0.0.0 处理（可检查、无比较基准），与拆分前一致。

### 5.4 libmpv 预热：试过，**无效**（否证，勿重试）

`initDesktopAudioIfNeeded()` 会在主 isolate 上同步 `dlopen` libmpv，实测 39–48ms
（Windows 打包的是 ~30MB 的 `libmpv-2.dll`，只会更贵），看起来很适合藏进建窗的
I/O 空档。试法：在后台 isolate 里先 `DynamicLibrary.open` 一次（动态库是进程级的，
理论上后续 open 命中缓存）。

实测结果：后台 isolate 的 dlopen 在 38ms 内完成（时间戳证明它在建窗结束前就跑完了），
但「窗口就绪」同时从 46ms 涨到 89ms —— **两次 dlopen 争用进程级动态加载器锁，
与 GTK 建窗互相串行，总时长一分不省**。已回退，代码里留了注释。

2027-01-01 改为**首帧后不挡首帧**（§5.8）：首帧前只 `JustAudioMediaKit.registerWith()`
注册后端并设置 buffer / title；`AudioPlayer` 构造只建 idle 播放器，恢复态是纯 Dart
展示，不触发原生 `init`。`initDesktopAudioIfNeeded()` 放到首帧提交后的下一事件循环
（`Timer.run`），dlopen 仍占 ~41ms，但不再计入首帧前等待。

### 5.5 首帧内的界面树：**不用优化**（否证）

用 `--dart-define` 临时把 `runApp` 的整棵树换成 `SizedBox.shrink()` 实测：
首帧仍是 **211ms**，与真实界面树（211ms）完全一致。结论：runApp → 首帧的 ~100ms
是引擎/框架/窗口表面的固定成本（Impeller 初始化、首帧光栅化），**与我们构建了
几个页面无关**，因此不需要动「三个常驻页面同帧构建」这类设计（也就不用牺牲
播放页共享元素飞行的首帧行为）。

### 5.6 Windows 陈旧单实例锁（2026-10-21，已由 ADR-0020 / 0042 取代）

旧实现靠锁文件里的 pid / port 判断存活，强杀或更新器终止应用后会等满 loopback
超时，额外 ~2.1s 才继续启动。2026-11 起单实例改为 OS 文件锁 + sidecar metadata，
进程退出由系统自动释放，陈旧锁不再存在；当时的分段数字与判定过程不再维护
（决策见 ADR-0020）。2026-12 起进一步改用 nativeapi 的跨平台锁与第二实例 IPC，
文件锁 / sidecar / loopback 全部删除（ADR-0042），本节描述的陈旧锁问题不再适用。
装配并行（热键 / 桌面壳 / 歌词预解析）已并入 §5.1。

### 5.7 封面 seed 缓存与启动跳过壁纸（2026-10-27）

目标是砍掉「首帧封面色」里重复的图片解码，而不是换更快的解码器：

- 封面 seed 按内容身份（URL + 缓存文件 size + mtime）持久化；启动预解析命中
  时只读一次 `SharedPreferences`，直接 `ArtworkPalette.fromSeed`，不读图片字节、
  不解码、不跑 Celebi 量化；
- 内存 LRU / 并发合并同步改为按内容身份索引，500ms 稳态取色也复用启动结果，
  同一封面在一次会话里不再重复提取；
- 封面 seed 命中时启动不再创建壁纸解析 future（即使基础配色是壁纸 / 自定义档）：
  封面颜色由图片内容决定，壁纸结果不会覆盖它，没必要在首帧路径上多解码一张图。
  用户之后切到壁纸档时本次启动没有壁纸 seed，是明确接受的取舍。

Linux microbenchmark（非端到端启动采样，绝对值只用于比较量级）：

| 项 | 实测 |
| --- | ---: |
| 取色：2000×2000 PNG（缩略解码 + 采样 + 量化） | 29.7–30.3ms |
| 取色：真实封面样本 | 17.6–23.7ms |
| 读 seed（含 `SharedPreferences` 读取） | <1ms |
| `buildColorScheme`（seed → 双亮度方案） | 0.24ms |

- seed 命中路径比重新取色低 1–2 个数量级；启动封面命中时连壁纸解码也省掉，
  因此**总 CPU**（不只是首帧等待）随「同一封面只解码一次 + 启动少解一张壁纸」
  下降；
- 首次见到某封面、或缓存文件被替换（身份变化）时仍要付完整取色成本，seed 只是
  把这份成本从后续启动 / 切歌里去掉；
- 本轮**不做 Windows 实测**，也不把 Linux 数字外推到 Windows；Windows 的固定
  成本与文件系统行为不同，需要时按 §3 单独采样。

### 5.8 2027-01-01 首帧前收敛（Linux A/B）

同一台采样机、同一 `tool/agent/startup.sh`、release / 冷启动：
改前原始日志 `/tmp/molia-agent/startup-linux-20270101-153110`（5 次，首轮 356ms
为冷缓存首启，中位 **127ms**）；改后 `/tmp/molia-agent/startup-linux-20270101-155917`
（11 次，中位 **52ms**，最小–最大 43–56ms）。

| 阶段（`molia.startup`，ms，中位） | 改前 | 改后 |
| --- | ---: | ---: |
| 窗口就绪 | 21 | **8** |
| 本地数据 / 资料库栈 | 63 | **3** |
| 播放栈（含媒体会话） | 81 | **3** |
| 主题 / 歌词显示 | 85 | **8** |
| 同步 / 更新栈（装配完成） | 85 | **8** |
| **首帧** | **127** | **52（−59%）** |

- **libmpv 延后到首帧后**：`desktop_audio_init_io.dart` 拆成首帧前的
  `prepareDesktopAudioIfNeeded()`（只注册 just_audio 后端 + buffer/title）与首帧后的
  `initDesktopAudioIfNeeded()`（`MediaKit.ensureInitialized()` 同步 dlopen，实测
  ~41ms）；首帧前只构造 idle 播放器，不触发原生 init。`app_bootstrap.dart` 首帧提交后
  用 `Timer.run` 跑它，不在 post-frame 回调里阻塞首帧提交。
- **Linux 窗口图标延后到首帧后**：`WindowChrome.ensureInitialized()` 原来末尾同步调
  `Application.setIcon`（`sub.windowChrome.init` 实测 20–22ms，其中图标本身 ~20ms）；
  现在由 `WindowChrome.applyPlatformIconAfterFirstFrame()` 在首帧后补，X11 WM_HINTS
  属性更新刷新任务栏 / 窗口列表图标；`ensureInitialized` 本身降到 ~2ms，并与核心 /
  功能 / 尾部栈并行、`runApp` 前 await（`windowChromeReady`）。
- **Linux MPRIS 激活不阻塞启动**：`build_core_stacks.dart` 对 Linux 传已完成 Future
  作为 `activationGate`，`LocalAudioHandler.activate()` 后台推进、不再在 runApp 前
  await 18ms D-Bus / 平台通道往返；不在首帧前操作平台媒体会话。首帧前
  `sub.mediaSession.activate` 0ms，首帧后激活在无头 Xvfb 下约 230–254ms（与首帧后
  启动尾巴 / 平台线程争用，绝对值只作 Linux 无头参考）。
- **启动会话快读更快发起**：`_loadStartupDecodedSnapshot` 用单次
  `File.existsSync()` 代替 async `exists()`（实测主路径 6ms → <1ms），`sub.session.load`
  11ms → 3ms；短命 isolate 仍负责 SQLite 读取 + JSON 解码，不把同步 I/O 搬回主 isolate。
- **验证**：`flutter analyze --no-pub` 0 issue；`flutter test --no-pub` 全量通过
  （4770 用例）；release 启动日志确认首帧后 `sub.desktopAudio.init` 约 41ms 正常完成、
  无 media_kit / MPRIS 初始化报错。Windows（同样 deferred dlopen）、Android（共享
  `existsSync` 快读与栈装配调整）与 macOS 本轮未采样，不把 Linux 数字外推。

## 6. 剩下的固定成本（不建议再碰）

| 项 | 实测 | 为什么留着 |
| --- | ---: | --- |
| 引擎 + 框架 + 首帧渲染 | ~44ms（52 − 8） | 见 §5.5，与界面树无关；首帧前只剩 ~8ms Dart 装配 |
| Dart 侧首帧前装配（`molia.startup` 到窗口就绪） | ~8ms | 偏好 / 窗口 chrome（~2ms）/ 播放会话启动快读（~3ms）；都是首帧内容或恢复态前置 |
| 桌面音频 libmpv `dlopen`（首帧后 `sub.desktopAudio.init`） | ~41ms | 已移到首帧后下一事件循环；不占首帧，但仍是启动后 UI isolate 的一次同步加载 |
| Linux 窗口图标 WM_HINTS（首帧后 `applyPlatformIconAfterFirstFrame`） | ~20ms | 已移到首帧后；不阻塞窗口出现与交互 |
| Linux MPRIS 激活（首帧后 `sub.mediaSession.activate（handler）`） | 首帧前 0；首帧后 ~247ms（Xvfb） | 后台推进不挡首帧；平台线程 / 尾部队列争用，绝对值仅无头参考 |
| GTK 原生建窗（runner，Dart `molia.startup` 计时外） | — | 窗口必须先于 Dart 存在；`WindowChrome.ensureInitialized` 已并行化并降到 ~2ms |

## 7. Android 参考（模拟器，非真机）

2026-10-18 模拟器（`molia_api37`，x86_64）实测，release APK，
`tool/agent/startup.sh android --no-build --runs 5`：

| 口径 | 中位 | 最小 | 最大 |
| --- | ---: | ---: | ---: |
| `Activity TotalTime`（系统：进程起到首帧绘制） | 1353 | 1324 | 1387 |
| 应用内「首帧」埋点 | 451 | 406 | 498 |
| ├ 窗口就绪 | 16 | 4 | 412 |
| ├ 本地数据/资料库栈 | 385 | 347 | 426 |
| ├ 播放栈（含媒体会话） | 418 | 379 | 460 |
| └ 同步栈 / 更新栈（已后移，与主题同刻） | 421 | 383 | 463 |

- 模拟器比真机慢得多（x86_64 转译 + 宿主负载），抖动也大，只用于**相对比较**与冒烟：
  release 包能正常启动、没有插件异常（这一步抓到过 `shared_preferences_android 2.5.x`
  的 R8 冲突，见 `docs/pitfalls.md` #56）。
- 绝对值不代表真机：真机的总时长应远低于这里的 1.3s；系统口径与应用埋点之差
  （约 900ms）是进程 fork + 引擎初始化 + 首帧绘制，在模拟器上被放大得最厉害。
- 本轮改动（§5.1–5.3）都是平台无关的 Dart 侧装配，Android 同样受益；上面的数字是
  **同一次改动后**的参照值，没有做改动前的 Android A/B（模拟器方差不足以分辨几十毫秒）。

### 7.1 2026-10-20：本地数据 / DB 后移（Android A/B）

同一模拟器、release APK、冷启动、每轮 `am start -W -S`；改前 9 次、改后 15 次，
构建完成后先停 Gradle / Kotlin daemon 再采样（避免编译进程和模拟器抢 CPU）：

| 口径 | 改前中位 | 改后中位 | 改后最小–最大 |
| --- | ---: | ---: | ---: |
| `Activity TotalTime` | 1324 | 1256 | 1190–3366 |
| 应用内「首帧」 | 477 | 473 | 429–504 |
| ├ 本地数据/资料库栈 | 425 | 18 | 8–419 |
| ├ 播放栈（含媒体会话） | 450 | 440 | 385–469 |
| └ 首帧回调 | 477 | 473 | 429–504 |

改后首帧之后（不再占关键路径）的实测：`maxVersion` 24ms、下载记录加载 27ms、
省流网络探测 32ms。

**关键发现（比数字本身更重要）**：模拟器上**第一个平台通道调用**本身就要等
约 **400ms**（临时用 `updater.supportedAbi` 做首调探针测得 396ms 中位）。
`Activity TotalTime` 的最大值 3366 是宿主负载抖动，中位与最小值更可比。
这 400ms 会落在「第一个 await 平台通道」的阶段上——改前落在 prefs / DB，
改后落在省流 prefs 或媒体会话，所以**应用内首帧仍约 470ms**，Dart 侧后移
并不能消掉它。这不是某个模块的成本；不要因为某个阶段偶尔 400ms 就去优化它。

- 本轮实际改了什么：`DownloadService.init`（含 `.part` 清扫）、
  `LibraryRepository.maxVersion`（含 drift 打开）、统计收尾/裁剪、
  省流网络探测全部移到首帧后；下载取链经 `ready` 等记录，
  资料库写入经 `stampSeedReady` 等最大戳种子（保留 ADR-0003 基线约束）。
- 原生侧同时移除了无效的 `MoliaApplication` / `DynamicColors` 和
  `EmojiCompatInitializer`（Flutter 自绘文本用不到；原生只有 RemoteViews）。
- 真机结论仍需真机复测：模拟器的 400ms 固定等待会掩盖 Dart 侧收益；
  真机上应重点看「首帧之后」的 DB/下载/探测是否消失、以及系统 TotalTime。
- **2026-10 会话迁移后的口径变化**：主库现在首帧前预热（`sub.db.prewarm`），
  因为播放会话恢复态要在首帧可见；`maxVersion` / 统计维护仍留在首帧后。
  上一段与本表是迁移前的历史测量，不能理解为「DB 完全在首帧后打开」。
- **不采用引擎 / 系统库替换类 hack**：试过排除 `androidx.window`、影子类、
  反射清空 `WindowInfoTracker` 的 extension backend——要么直接崩
  （`WindowMetricsCalculator` 是 Flutter `ViewUtils` 必需），要么能压掉这
  400ms 但会随 Flutter / AndroidX 升级失效，属于以后每次升级都要还债的
  适配风险。按 Flutter 官方建议，只做「首帧后初始化非关键子系统」和平台
  条件分支；剩余部分等 Flutter 引擎 / 真机数据。

### 7.2 2026-12-20 Android 冷启动首帧前收敛（模拟器 A/B）

同一模拟器（`emulator-5554`，x86_64，`molia_api37`，headless 软件渲染）、同一
`tool/agent/startup.sh android --runs 5`、release APK 冷启动（`am start -W -S`）。
改前原始日志：`/tmp/molia-agent/startup-android-20261220-210654`；改后：
`/tmp/molia-agent/startup-android-20261220-214250`。

| 口径 | 改前中位 | 改后中位 | 改后最小–最大 |
| --- | ---: | ---: | ---: |
| `Activity TotalTime` | 1111 | 861 | 821–880 |
| 应用内「首帧」 | 208 | 107 | 63–125 |
| ├ 窗口就绪 | 25 | 2 | 1–4 |
| ├ 本地数据/资料库栈 | 119 | 16 | 6–81 |
| ├ 播放栈（含媒体会话） | 186 | 20 | 8–83 |
| ├ 主题/歌词显示 | 195 | 41 | 34–91 |
| └ 同步 / 更新栈（装配完成） | 195 | 44 | 34–91 |

- **首帧前只留首帧内容**：桌面专用装配在移动端跳过（窗口几何 / 系统字体 /
  单实例 / 窗口 chrome / 托盘偏好 / 任务栏 / 菜单 / 关闭监听）；资料库、省流与
  下载设置、歌词旧键清理、自定义封面索引改并行读取；自定义封面丢失文件裁剪、
  主库预热、诊断历史与日志落盘、B 站账号加载、歌词通道能力复查与 A2DP 监听、
  桌面歌词首次权限查询、音频会话端口装配、Media3 媒体会话激活全部后移到首帧
  回调；Android 上删除未使用的 `ProcessLifecycleInitializer`（`EmojiCompat`
  保持删除，保留 `ProfileInstaller`）。
- **会话恢复不占首帧**：Android 生产在启动最早阶段用短命 isolate 直接读主库
  会话两表（`PlaybackSessionRepository.loadStartupRaw`），与偏好 / 栈装配并行；
  只有首次写入前才走快读，解析 / cursor 合并为纯函数并单测覆盖；未建库直接按
  无会话处理，旧 schema / 异常回退 Drift 正常开库与迁移。主 isolate 不再加载
  `sqlite3` 原生库或设置其临时目录，主库 Drift 预热后移到首帧后。
- **后台 / 平台语义不变**：Android 媒体会话用首帧 Future 作为激活门，但后台
  冷启动（`wasStartedInBackground`）不等首帧、不激活会话，只挂监听与车机媒体
  库，收到播放请求才激活；原生歌词 controller / 音频设备回调在首次通道调用时
  才创建（`desktop.isSupported` 立即返回），`onResume` 未创建时为空操作。
- **验证**：`flutter analyze --no-pub` 0 issue；`flutter test --no-pub` 全量通过；
  向已有主库注入 3 首恢复会话（下标 1 / 20s）后冷启动日志确认恢复
  `已恢复上次播放会话: 晴天 @20s`，无插件 / Media3 崩溃；新增单测覆盖启动
  快照合并、首帧激活门 / 后台路径、暂停日志 sink、封面延迟裁剪。
- **未测 / 口径**：未做真机与干净首装（无会话）大样本；模拟器上 `sub.session.load`
  仍有 1–45ms 抖动（短命 isolate 预取与启动并发），同一分支前一构建曾测到
  首帧 91ms / TotalTime 744ms，样本间宿主抖动不小；首帧后 Media3 激活约
  181ms 属首帧后成本；桌面尚未用同分支重测。

### 7.3 2027-01-01 Android 冷启动首帧前收敛（模拟器 A/B）

同一模拟器（`emulator-5554`，x86_64，`molia_api37`，headless 软件渲染）、release
x86_64 APK。改前 = 桌面启动优化提交 `a53e82be`（APK 保存为 `/tmp/opencode/app-baseline.apk`），
改后 = 本提交（`/tmp/opencode/app-final.apk`）。数据恢复为无会话夹具后交替跑
B1 → F1 → B2 → F2，每段同一 `tool/agent/startup.sh android --no-build --runs 5`
（`am start -W -S` 冷启动）；原始日志：
B1 `/tmp/molia-agent/startup-android-20270101-161848`、
F1 `/tmp/molia-agent/startup-android-20270101-161906`、
B2 `/tmp/molia-agent/startup-android-20270101-161924`、
F2 `/tmp/molia-agent/startup-android-20270101-161942`。

| 口径（10 次合并，ms） | 改前中位 | 改后中位 | 说明 |
| --- | ---: | ---: | --- |
| `molia.startup: 首帧` | **85** | **71（−16%）** | 范围 31–126 → 28–99ms |
| 首帧前装配（`窗口就绪`） | 67 | **22（−67%）** | 主要是首平台通道 / 隔离期等待 |
| ├ `本地数据/资料库栈` | 22 | 8 | 预取 SharedPreferences 后不再等首次 XML 解析 |
| ├ `sub.session.load` | 4 | 2 | 无会话快路径跳过 isolate；首次升级仍走慢路径 |
| `Activity TotalTime` | ~800 | ~785 | 进程 / 引擎 / Impeller 首帧光栅占大头，模拟器噪声内 |

- **原生预取 SharedPreferences**：`MainActivity.onCreate` 在 `super.onCreate` 前起
  一个短命 daemon 线程加载 `FlutterSharedPreferences`（`getSharedPreferences(...).getAll()`），
  与 Flutter 引擎初始化（本机实测 `provideFlutterEngine` ~135ms）并行；Dart 首次
  `SharedPreferences.getInstance()` 命中进程内缓存，不再把 XML 解析 / 首次平台通道
  等待算进首帧。加载失败静默，Dart 仍按原路径自行加载。
- **无会话启动快路径**：`PlaybackSessionRepository` 维护设备本地提示键
  `playback_session_present_v1`（`kPlaybackSessionPresentKey`，`DeviceSettings` 键）。明确为 `false`
  时跳过 path_provider + SQLite 短命 isolate；缺失（首次安装 / 升级）走原读取并回写；
  写 payload 前先把提示置 `true` 并等待落盘（失败则跳过本次 payload 保存），`clear()`
  删除后写 `false`，保证不会「库里有会话、标记 false 被跳过」。`seed.sh session / clear`
  同步提示并备份 / 恢复 prefs；恢复会话验证：`seed.sh android session` 后冷启动日志为
  `已恢复上次播放会话: 晴天 @20s`，`seed.sh android restore` 后提示回到 `false`、
  `sub.session.load 2–3ms`。
- **移动端跳过全局热键装配**：`startGlobalHotkeys` 在 `!GlobalHotkeys.isSupported`
  的平台直接返回已完成 Future，不构造 `ShortcutActions`、不进入异步注册链。
- **验证**：`flutter analyze --no-pub` 0 issue；`flutter test --no-pub` 全量通过；
  seed 注入 / 恢复链路验证通过；无会话快路径与有会话慢路径都确认可恢复。
- **未覆盖 / 口径**：仅 Android 模拟器（软件渲染）数据，未测真机；`Activity TotalTime`
  主要受引擎 / Impeller 首帧光栅与系统调度影响，两位数次样本波动大，不把 785ms 当作
  真机绝对值；`playback_session_present_v1` 只影响无会话启动，已有会话仍要读 SQLite。

## 8. 未覆盖

- **iOS**：本轮未采集 iOS 设备侧数据；做法同 Android（release 构建 + 平台日志）。
- **Windows / 真机**：Windows 已有 CI `windows-dev`（§4.1）与 2027-01-01 本机
  交替 A/B（§4.2）；仍需覆盖不同机器 / 缩放 / Defender 冷扫描等环境。
  Android 只有模拟器，真机数据待补。

## 9. 运行时体检归档

启动之外的帧、交互、数据链路、CPU、内存与体积基线，以及各轮复测（2026-10-22 首轮、
2026-11-07 复测）统一见 `docs/performance-audit.md`；桌面内存见 `docs/memory.md`。
复测入口为 `tool/agent/perf.sh`（`frames` / `memory` / `size` / `startup` / `data` /
`cpu`），Windows 真实窗口帧用 `tool/agent/perf.sh frames windows --real`。
桌面 `frames` 还包含三个 120Hz 场景：`desktop-favorites-toggle`（10k 行内存库，
真实 `LocalLibraryProvider`）、`desktop-statistics-open`（400 天统计直推页面）与
`desktop-window-resize`（1440×900 ↔ 1100×720 逐帧往返，测尺寸变化的重建 / 重排；
桌面 drive 的 raster 列接近 0，见 §9.1，不能当光栅基线）。前两个在 Android 上
跳过；resize 只跑桌面。迭代时用 `frames linux --only <场景,场景>` 只跑改动的
场景（`--only` 会校验场景名并确认确实产出了 `molia.frame`）；新增场景改
`test/support/perf_app_harness.dart` + `test/support/perf_scenarios.dart` +
`integration_test/perf_flows_test.dart`（harness 默认 fake 仓库，10k 真实库用
`PerfRealLibrary`），场景名同时登记到 `tool/agent/perf.sh` 的
`KNOWN_FRAME_SCENES`。

只做窗口尺寸的同机 A/B 时跑：
`tool/agent/perf.sh frames linux --only desktop-window-resize`。
场景在收藏页上逐帧往返 6 个来回（108 帧），两端都落在 expanded 档（不跨 840
断点），只覆盖尺寸变化触发的 build / layout，不含窗口管理器、合成器与真实光栅
成本；A/B 数字与结论写进 `docs/performance-audit.md`。

### 9.1 帧归因：`frames --timeline`（2026-11）

默认 `frames` 只报每帧总耗时（应用内 `FrameTiming` 打点），够做跨场景 p50/p95/p99
回归，但看不出「卡在哪个阶段」。需要定位时跑：

```bash
tool/agent/perf.sh frames linux --timeline          # Android 换成 android [serial]
tool/agent/perf.sh frames linux --timeline stats    # 统计页开页入口
```

这条路径换用 `integration_test/perf_timeline_test.dart`：`traceAction` 采一段
VM service timeline（DevTools Performance 的同一数据源），场景仍是桌面壳收藏滚动。
`--timeline stats` 换 `integration_test/perf_statistics_timeline_test.dart`
（同一套口径，场景换成 400 天统计 + 直接 push 页面）。

- 产物：`timeline.json`（原始 trace，可直接导入 DevTools Performance 或
  ui.perfetto.dev 看火焰图）与 `summary.md`（UI 帧百分位、BUILD / LAYOUT / PAINT /
  COMPOSITING / SEMANTICS / FINALIZE TREE 每帧耗时、最差 8 帧的主要子事件），
  由 `dart run tool/agent/cli.dart perf timeline` 生成；
- 不做长期基线：timeline 体积与采集开销都远大于默认路径，回归对比仍看 `frames`；
- Linux 首测（Xvfb，1000 条收藏，10×12 帧滚动）两次：UI 帧 p50 2–4ms / p95 ≈5–6ms，
  其中 LAYOUT 占 42–44%、SEMANTICS 占 36–39%。两次差距说明 instrument 环境噪声
  不小，所以只用于「阶段占比」判断，不当基线；光栅列接近 0 是正常的：
  `GPURasterizer::Draw` 只含 CPU 侧提交，Impeller 的 GPU 时间不进 trace；
- SEMANTICS 占比受运行环境语义树状态影响（GTK/at-spi 或测试绑定的无障碍开关）；
  跨平台 / 跨机器比较前先确认两边一致，否则看起来像性能差异其实是开关差异。

## 10. Linux 打包体积（2026-11）

入口：`tool/agent/perf.sh size linux`。它先清 `build/flutter_assets`、
`linux/flutter/ephemeral` 和 bundle，再用 `--split-debug-info=build/symbols/linux`
构建，调用 `tool/strip_linux_bundle.sh` 剥第三方插件库，最后量 bundle 与
bundle-only tar.gz。下表同机实测（Linux x64 / Flutter 3.47.9）；MB 为十进制
（字节 / 1e6），tar.gz 字节含 gzip 时间戳，不同轮次有 ±几十 B 抖动。

| 项 | 脏构建（kernel_blob 残留，未 split） | 干净（未 split） | + split-debug-info | + strip |
| --- | ---: | ---: | ---: | ---: |
| bundle | 173,081,543 B（173.08MB） | 44,279,631 B（44.28MB） | 40,937,295 B（40.94MB） | **40,039,415 B（40.04MB）** |
| bundle tar.gz | 54,514,787 B（54.51MB） | 17,608,748 B（17.61MB） | 16,125,908 B（16.13MB） | **15,933,414 B（15.93MB）** |
| `libapp.so` | 19,186,568 B（19.19MB） | 同左 | **15,844,232 B（15.84MB）** | 同左 |
| `kernel_blob.bin` | 128,801,912 B（128.80MB） | 无 | 无 | 无 |
| `libflutter_linux_gtk.so` | 17,256,536 B（17.26MB） | 同左 | 同左 | 同左 |
| symbols（单独 zip） | 无 | 无 | 7,747,000 B（7.75MB） | 同左 |

- **split-debug-info（CI 真实收益）**：`libapp.so` 19.19MB → 15.84MB
  （−3,342,336 B，−17.4%）；bundle 同步 −3.34MB；tar.gz −1.48MB。符号
  7.75MB 单独打 `molia-<版本>-linux-symbols.zip`，不混进用户下载的 tar.gz；
  需要 symbolicate 时解压后跑
  `flutter symbolize -i <stack> -d build/symbols/linux/app.linux-x64.symbols`。
- **strip（CI 真实收益）**：`tool/strip_linux_bundle.sh` 只处理白名单里的 9 个
  第三方插件 / 原生库，`--strip-unneeded` 共 −897,880 B（−0.90MB；tar.gz
  约 −0.19MB）。大头：`libcnativeapi.so` −641,216 B、`libsqlite3.so`
  −98,160 B、`libquickjs_c_bridge_plugin.so` −72,824 B、
  `libflutter_secure_storage_linux_plugin.so` −52,184 B（该依赖已于
  2026-11-14 移除，后续包体不再包含它）。`libapp.so` 与
  `libflutter_linux_gtk.so` 明确跳过；脚本用 `file` / `ldd` 校验剥离前后
  依赖集合不变，重复执行 0 字节变化（幂等）。
- **clean 与脏构建不是 CI 收益**：`build/flutter_assets` 是本地 debug /
  `flutter test` 的产物，release 只负责把目录原样 install，不会删除其中的
  `kernel_blob.bin`。CI 是干净 checkout，不会带 128.8MB 的 kernel_blob；
  这段修复的是本地 `perf.sh size` / `startup.sh` 的体积与启动口径。同理，
  `--analyze-size` 会把非 release 引擎留在 `linux/flutter/ephemeral`（本地
  残留实测 43,377,848 B ≈ 41MB，正常 release 17,256,536 B），之后的 release
  构建可能继续沿用；`perf.sh size` / `startup.sh` 都在检测到 >20MB 时删除
  并在日志里说明，正常 release 引擎保留给增量构建（不再每次重编插件）。
- **对 CI 产物的净效果**：以干净未 split 的 tar.gz 17.61MB 为参照，split +
  strip 后 15.93MB（约 −1.68MB / −9.5%）；bundle 44.28MB → 40.04MB（约
  −4.24MB）。symbols zip 不计入 tar.gz 体积（它是单独的调试资产）。
- **测量陷阱**：
  1. `build/flutter_assets` 残留：debug/profile 的 `kernel_blob.bin`（本地
     128.8MB）会被 release install 原样带走；`perf.sh size linux` /
     `startup.sh` 构建前都清该目录，构建后 `linux_assert_release_bundle`
     再校验没有 `data/flutter_assets/kernel_blob.bin`。
  2. `--analyze-size` 残留：`linux/flutter/ephemeral/libflutter_linux_gtk.so`
     会是约 42MB 的非 release 引擎；正常 release 约 17MB。脚本以 20MB 为
     阈值，超过就直接报错 / 重建，避免把「分析构建」当成发布体积或启动基线。
- **合并封面风格移除后的最终产物**（2026-11-08，同一套 split + strip）：bundle
  39,908,239 B（39.91MB）、tar.gz 15,879,476 B（15.88MB）、`libapp.so`
  15,713,160 B、symbols 7,678,048 B。与上表的差异来自封面风格代码 / 未使用
  `package:image` 路径被移除；上表仍保留 split / strip 的独立 A/B 口径。

### 10.1 桌面剔除未使用的 JNI 运行时（2026-11-19）

`jni` / `jni_flutter` 只为 Android 的 JNIgen 试点（ADR-0038 阶段 2）服务，
桌面没有任何调用方；但 Flutter 构建仍会把 JNI 运行时装进桌面 bundle。阶段 5
在桌面 CMake 安装规则（`linux/CMakeLists.txt` / `windows/CMakeLists.txt`）里
直接剔除 `libdartjni.so` / `dartjni.dll`，debug / release / 本地 / CI 一致；
`size desktop --check` 挡住回流。2026-12-28 前是 `release.yml` 构建后手删，
下面保留当时的历史 A/B。

同机实测（Linux x64，`flutter build linux --release --no-pub`，
未加 `--split-debug-info`，因此绝对值高于 §10 的 CI 参数产物；这里只看差值）：

| 项 | 字节 | 说明 |
| --- | ---: | --- |
| `bundle/lib/libdartjni.so` | 157,288 B | 删除前 |
| bundle（strip 前） | 45,779,787 B（45.78MB） | 含 JNI 运行时 |
| bundle（删除 JNI 后） | 45,622,499 B | −157,288 B |
| bundle（strip 后） | 44,765,547 B（44.77MB） | 再 −856,952 B（7 个第三方库） |
| 净变化 | −1,014,240 B（−2.22%） | 删除 + strip |

- **当前顺序**：`flutter build linux --release`（CMake install 已不含
  `libdartjni.so`）→ `tool/agent/check_linux_bundle.sh` →
  `tool/strip_linux_bundle.sh` → `size desktop --check <bundle>`。
  strip 白名单已移除 `libdartjni.so`；本地 debug / release / smoke 也不再有该库。
- **运行时验证**：删除后直接运行 release 二进制（Xvfb + 软件 GL）首帧
  167ms，`molia.startup` 后续子项正常；没有 JNI 相关加载失败。当时 `smoke linux`
  走的 debug 构建仍含 `libdartjni.so`；现在两者一致剔除。
- **Windows**：同一剔除由 `windows/CMakeLists.txt` 的安装规则完成，仍跑
  `size desktop --check` 挡住回流；本机无 Windows 环境，数字待 CI 记录。

## 11. Android 打包体积（2026-11）

`libcnativeapi.so` 是 nativeapi 的桌面 C++ 核，Android 侧所有入口都有
`Platform.isLinux/Windows/macOS` 守卫，运行期不会 `dlopen`。`pubspec.yaml`
的 `hooks.user_defines.cnativeapi.skip_platforms: [android, ios]` 让构建 hook
直接跳过移动端编译与打包（省掉 Android 冷构建的 3 个 ABI 编译）；`android/app/build.gradle`
的 `packaging.jniLibs.excludes` 仍显式剔除作为回归防线（`libsqlite3.so` /
quickjs / dartjni 必须保留，见 `docs/pitfalls.md` #28）。

同命令 A/B（`flutter build apk --release --split-per-abi`，未加
`--obfuscate` / split-debug-info，差值可比）：

| ABI | before | after | Δ |
| --- | ---: | ---: | ---: |
| arm64-v8a | 17,227,824 B | 16,608,948 B | **−618,876 B（−3.59%）** |
| x86_64 | 17,549,071 B | 16,921,170 B | **−627,901 B（−3.58%）** |
| armeabi-v7a | 17,232,022 B | 16,687,828 B | **−544,194 B（−3.16%）** |

合并封面风格移除后的最终发布参数产物（`--split-per-abi --split-debug-info
--obfuscate`）：arm64 **15,240,828 B**、x86_64 **15,510,302 B**、armv7
**15,116,932 B**。该组数字与上表不是同一构建参数，不能把差额全归因到 native
library 剔除；分组收益以 A/B 表为准。

APK 内容明细用 `dart run tool/agent/cli.dart size apk --check <apk>`（`perf.sh size
android` 已自动调用）；不需要 `unzip`，并会拦住 `libmpv.so` /
`libmediakitandroidhelper.so` / `libcnativeapi.so` 回流。

## 12. Android JNI vs MethodChannel（2026-11-19，模拟器）

ADR-0038 阶段 2 的互操作基准：同一台 Android 37 模拟器（headless，
x86_64），JNI 走 `lib/platform/android/system_interop_adapter.dart` 的真实适配器，
通道走现有 `top.stillmisty.molia/device_storage` handler。每次调用单独计时，
预热 100 次，取 10,000 次的中位 / P99（微秒）；桌面歌词 4Hz 的
`desktop.update` 预热 20 次、取 200 次。

| 调用 | 中位（µs） | P99（µs） | 均值（µs） |
| --- | ---: | ---: | ---: |
| `totalBytes` JNI | **17** | **141** | 25.5 |
| `totalBytes` MethodChannel | **158** | **1749** | 220.4 |
| 桌面歌词 `desktop.update` 通道 | **150** | **1328** | 212.5 |

复测：

```bash
dart run tool/agent/cli.dart emu start
flutter test integration_test/interop_benchmark_test.dart -d emulator-5554
```

结论：

- JNI 中位约为通道的 1/9，且不受主线程消息队列排队影响（P99 141µs vs
  1749µs）；`StatFs` / 电池这类微秒级 getter 值得走 JNI。
- 桌面歌词一次更新周期 250ms（4Hz），单次通道成本中位 150µs（占周期的
  0.06%），P99 也在 1.3ms 内；改 direct interop 不会带来用户可感收益，
  **不迁移**桌面歌词与小组件更新（与 ADR-0038 的结论一致）。
- 模拟器数字只用于同机 A/B；真机需后续补采（本阶段不承诺真机性能）。

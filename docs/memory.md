# 桌面托盘内存：背景、改动与测量

> 本文只记**可复现的数字**与**为什么这样改**。采样入口：Linux
> `tool/agent/memory.sh`（RSS 曲线 + 应用自己的 `molia.memory` 日志），Windows
> `dart run tool/agent/cli.dart win mem`（旧 `memory.ps1` 只作兜底）。
> 最新一轮是 2027-01-01（§12，含网络最佳实践对照）；更早的 Linux / Windows 基线见 §4。

## 1. 结论（一行）

关闭到托盘不再把「界面侧」内存挂到重新打开窗口为止：托盘隐藏时清空 Flutter
图片缓存并把上限临时压低、停掉后台期无展示面的封面预取与取色，界面整棵卸载
（等价一次保留播放的冷启动）；清理后按平台补一次 trim（Linux `malloc_trim`、
Windows `EmptyWorkingSet`），让释放体现在系统观测上。实测：Linux 关到托盘
瞬间 RSS 下降 63–73 MB（98.9 MB 图片缓存场景）；Windows 播放中专用工作集
201.7 → 14.6 MB（0.3s），随后稳定在 107–122 MB（旧构建约 214 MB），暂停态
161.5 → 4.8 MB。mpv 解复用缓存上限从 64 MiB 降到 16 MiB（demux + back 各 8 MiB）。

## 2. 背景：托盘态本来在占什么

- 「关闭时最小化到托盘」= `WindowChrome.hide()`：只是 `Window.hide()`，
  没有任何内存释放路径；
- 窗口隐藏后平台停止出帧（Linux：GTK withdrawn → `AppLifecycleState.hidden` →
  `framesEnabled=false`），任何「等回到前台再重建」的清理都拿不到托盘期收益；
- 三块本可回收的内存：
  1. **Flutter 图片缓存**（默认 100 MiB / 1000 张；2026-11-07 起显式 64 MiB，见 §8）全仓没有清理入口；托盘听歌
     时还在持续解码：`PlaybackObserver` 每次切歌预取「当前 + 下一首 + 队列 5 首」
     封面，`ArtworkThemeSync` 每次切歌解一张全尺寸封面取色，直到缓存打满；
  2. **常驻页面**：播放 / 收藏 / 资料库三页在 `Offstage` 下仍挂载，页面
     RenderObject、图层与 live 图片引用全留着；
  3. **mpv 解复用缓存**：`just_audio_media_kit` 把 `bufferSize` 同时设给
     `demuxer-max-bytes` 与 `demuxer-max-back-bytes`，缺省 32 MiB → 上限 ~64 MiB。

## 3. 改了什么

| 位置 | 行为 |
| --- | --- |
| `lib/services/app_presence.dart` | 窗口三态（可见 / 最小化 / 托盘隐藏）；置位只在窗口层，消费者按状态各自应对 |
| `lib/services/memory/app_memory_manager.dart` | 托盘隐藏：等休眠帧落定后 `imageCache.clear()` + `clearLiveImages()` + 上限临时 16 MiB + 平台 trim（Linux `malloc_trim(0)` / Windows `EmptyWorkingSet`）；恢复还原；每次翻转打 `molia.memory`（RSS + 缓存占用） |
| `lib/services/artwork/image_preload_manager.dart` | 后台期不排预取、清空待办；预取途中进入后台的条目立即 `evict` |
| `lib/services/playback_observer.dart` | 后台期跳过封面预取；恢复后等重建帧落定补一次 |
| `lib/services/artwork_palette_service.dart` | `ArtworkThemeSync` 后台期只记 URL 不取色；恢复后补一次且同 URL 不重复应用 |
| `lib/app/tray_dormant_gate.dart` | 托盘隐藏卸载整棵 `MaterialApp`（导航 / 常驻页面 / 弹层），恢复重建 |
| `lib/playback/desktop_audio_init_io.dart` | `JustAudioMediaKit.bufferSize = 8 MiB`（demux + back 合计约 16 MiB） |

**为什么还要平台 trim**：清空图片缓存只是把像素 `free` 回 allocator，空闲页
留在 arena / 工作集里不会自动归还内核，系统观测（RSS / 任务管理器）看不到
下降——Linux 实测「清 40 MB 缓存、RSS 反而 +10 MB」。所以守卫在清理后按平台
补一次 trim：Linux/glibc 用 `malloc_trim(0)`，Windows 用 `EmptyWorkingSet`
（`psapi.dll`，符号缺失 / 调用失败时静默跳过）。**trim 只改「内存」（工作集）
列，不改「提交大小」**：真正释放的仍是 `imageCache.clear()`；mpv 自带
allocator 与 Dart 堆不受它影响。

恢复语义：页面滚动位置 / 合集选择本就有持久化（`CollectionScrollBookkeeping` /
`LibraryCollections`），恢复后自然回位；页内瞬时状态（搜索词、展开的弹层、
设置页）不保留——整体等价一次「保留播放与托盘的冷启动」。**最小化不休眠、不清
缓存**（通常短暂且要跟手恢复），只停后台解码类工作。

mpv 缓冲的取舍：只影响**当前流播曲目**的内存缓冲（弱网抗抖动 / 回看重取），
8 MiB ≈ 320kbps 3.3 分钟、无损 ~1 分钟；下载与下一首预取是独立 HTTP 直写
磁盘，不受影响。缓存过的曲目按 `file://` 本地文件播放，缓存上限本来就被文件
大小封顶。

## 4. 测量

### 4.1 方法

Linux：

```bash
tool/agent/app.sh run -d linux          # 或 --window 在真实显示上跑（WSLg 弹窗）
tool/agent/memory.sh --interval 5       # 另一个终端采样 RSS
```

Windows：

```powershell
flutter run -d windows                  # 或启动 release 包；debug 控制台可见 molia.memory
dart run tool/agent/cli.dart win mem    # 旧 memory.ps1 只在 CLI 不可用时兜底
```

托盘隐藏 / 恢复时应用会打 `molia.memory`（RSS + 图片缓存占用），采样命令会连同
RSS 曲线一起打印；结束给出 min / 中位 / max。Windows 上 release 包没有控制台，
以专用工作集（`WorkingSetPrivate`）与 `PrivateBytes` 为准。

### 4.2 基线（2026-10-18，改动前）

- 环境：WSL2 + Xvfb + 软件渲染（llvmpipe），mock 音源；软件渲染会明显放大
  RSS（gallium / LLVM / 大块匿名页都算进进程），绝对值只用于同环境前后对比，
  真机 GPU 会更低。
- 启动恢复会话后空闲：**~361 MB**；播放中（40 张 800×800 本地封面入缓存）：
  **~423 MB**。
- 关到托盘后不会有任何下降（`hide()` 路径无释放逻辑）。

### 4.3 改后（真实引擎往返，2026-10-18）

**空会话往返**（debug + Xvfb，VM service 驱动 `WindowChrome.hide()`/`show()`）：

```
托盘隐藏（等休眠帧）：RSS=680.2MB，imageCache=2.5MB/100MB
托盘隐藏完成：RSS=673.3MB，imageCache=0.0MB/16MB
窗口可见：RSS=674.1MB，imageCache=0.0MB/100MB
```

**压测往返**（同一进程，先把 40 张 800×800 本地封面显式灌进图片缓存，模拟
「浏览过大量封面后关到托盘」）：

```
托盘隐藏（等休眠帧）：RSS=825.8MB，imageCache=98.9MB/100MB
托盘隐藏完成：RSS=762.7MB，imageCache=0.0MB/16MB   # −63.1MB
（3 秒后进程 RSS 753.1MB，−72.7MB）
```

对照：加 `malloc_trim` 之前，同样清掉 40.3MB 缓存的实测是
`719.9MB → 729.9MB`（RSS 反升，空闲页留在 arena）——trim 是让释放体现在
系统观测上的关键一步。

同刻 VM service 断言：隐藏后 `AppPresence.value == trayHidden`、
`imageCache.currentSizeBytes == 0`、`maximumSizeBytes == 16 MiB`、
`framesEnabled == false`（休眠帧已在隐藏前抢到）；恢复后逐项还原，封面预取
补跑（缓存重新出现条目）。

- 数字是 debug + 软件渲染，绝对值不代表发布包；**差额**（本次 63–73MB）才是
  改动效果的量级——缓存越大差额越大（上限 100MB），恢复后按需重解。
- 托盘挂机 30 分钟的完整 RSS 曲线需在真实显示 + 托盘宿主下用 `memory.sh`
  采样（无头 Xvfb 既没有托盘宿主、也没有窗口管理器，触发不了原生关闭）。

### 4.4 Windows（实机，2026-10-19）

环境：Windows 11，2560×1440，release 构建（CI `windows-dev` 的 dev52，含本
改动）；数据为真实库副本（当时 schema v5，收藏约 1019 首；现行基线为 v1）。方法：对主窗口发
关闭消息走真实关闭策略（当时脚本用 `WM_CLOSE`；现行 runner 已把它也转发到
Dart 策略），采样 `WorkingSetPrivate`（任务管理器「内存」）与
`PrivateMemorySize64`（「提交大小」）。

**旧构建对照（beta.13，已含托盘卸载 / 清缓存，无 Windows trim）**

- 暂停态：显示时约 235–270 MB → 关闭到托盘后 **214 MB**，基本不降；
- 手动对同一进程调 `EmptyWorkingSet`：288.9 → **80.0 MB**（0.3s），10s 后
  154.4 MB，空闲稳定约 157 MB——trim 本身有效，缺的是自动调用。

**新构建（dev52，关闭到托盘瞬间）**

| 场景 | 关闭前 | +0.3s | 后续稳定值 |
| --- | --- | --- | --- |
| 暂停态（未播放过） | 161.5 MB | **4.8 MB** | 6.6 MB（39s） |
| 播放中（SMTC=Playing） | 201.7 MB | **14.6 MB** | 107–122 MB（4–60s） |

恢复窗口后专用工作集回到 ~175–189 MB，再次关闭仍会 trim（17.0 MB）；播放中
SMTC 始终为 `Playing`，音频未中断。一首播完后未再触发 trim，托盘暂停态约
104–105 MB。

- **提交大小不随 trim 降**：冷启动暂停约 370 MB；播放中 818–848 MB（关闭前
  837 MB）；播放过后暂停 763–792 MB。它是 Dart 堆 / 引擎 / libmpv 的已提交
  页，物理驻留看工作集；想压提交需要后续批次释放 provider 浏览缓存（§7 起）。
- 播放中关闭瞬间的 5–15 MB 会在几秒内回弹，是音频线程 / 解码器把需要的页
  触回来；107–122 MB 是本次播放场景的功能性工作集下限。
- 若要把「播完后暂停」的 ~105 MB 也压到个位数，可在「托盘 + 播放暂停」时
  再补一次 trim；当前未做，避免暂停 / 恢复瞬间的额外缺页。

复现：启动 release 包 → 播放（或暂停）→ 关闭到托盘 → 用 `memory.ps1`
采样。关闭瞬间的下降来自工作集 trim，与会话里缓存了多少封面无关；缓存量只
影响「提交大小」的降幅。

## 5. 验证

- `flutter analyze --no-pub`：0 error / 0 warning；
- `flutter test --no-pub`：全绿（新增 `test/services/misc_services_test.dart`
  以及 observer / ArtworkThemeSync 的后台门控用例）；
- `dart run tool/agent/cli.dart test linux`：集成用例全绿（含窗口 chrome hide → show 往返）；
- 真实应用托盘往返：见 §4.3 的三行 `molia.memory` 与同刻断言；
- Windows 实机（2026-10-19）：CI `windows-dev` dev52（run `39273980119`）
  关闭到托盘往返，数据见 §4.4。

## 6. 未验证 / 已知代价

- **Windows** 已实机验证（§4.4）；nativeapi 的隐藏事件与
  `AppLifecycleState.hidden` 语义在本次往返中正常。
- `EmptyWorkingSet` 只降工作集（物理驻留），「提交大小」不会跟着大降；播放中
  剩余的大头是引擎 / Dart 堆 / libmpv。若以提交为准继续优化，需要托盘期释放
  provider 浏览缓存、恢复时重拉（后续轮次见 §7 起）。
- 真实托盘宿主（KDE / GNOME + AppIndicator 扩展）下的隐藏 / 唤起观感：关闭
  到托盘前会多渲染一帧休眠占位（窗口随即隐藏，肉眼基本不可见）；恢复时窗口
  映射与界面重建同帧完成。
- 恢复后列表首次滚到未缓存区可能短暂出现占位（图片从磁盘缓存重解）；当前
  曲目封面由恢复后的补发预取提前解好。
- `tool/agent/memory.sh` 只支持桌面 Linux（Android 不在范围）；Windows 用
  `dart run tool/agent/cli.dart win mem`。

## 7. 2026-10-28：托盘期业务缓存释放（第一批）

在既有图片缓存 / 休眠界面清理之外，托盘隐藏时再释放纯 Dart 的业务缓存：

- `lib/services/memory/app_memory_manager.dart` 增加 `addReleaser` / `removeReleaser`，
  只在 `trayHidden` 的休眠帧之后执行；`minimized` 不触发，保持跟手恢复。
- `LibraryProvider.releaseBrowseCaches()`：清列表曲目的读投影（值 / 错误 /
  在途结果），保留收藏键、列表清单与历史；释放代际让释放前在途读取作废，
  恢复后页面按需重读。
- `SearchProvider.releaseSearchResults()` + `CatalogService.clearSearchCache()`：
  清搜索瞬时结果与目录分页结果（含 raw payload）；**不清** `_resolveCache`，
  避免托盘恢复播放重新取链。
- `RequestCache` 增加 TTL 清理 / `clear()`；专辑 / 歌手上限 64→16、评论 96→32。
- `PlaybackSessionCoordinator.stopPlayback()` 清 `_lastWrittenSession`；
  `PlaybackEngine` 在队列 revision 变化时裁剪 `_trackCache` 旧身份。
- 组合根在 `lib/app/bootstrap/wiring/memory_wiring.dart` 注册这些 releaser；
  AppMemoryManager 不反向依赖 provider。

验证：`test/services/misc_services_test.dart` 等 17 个新增用例覆盖
「托盘触发 / 最小化不触发 / 快速可见往返跳过 / 在途读取作废 / 停止播放清队列引用」。

**观测限制**：同一 debug 进程、500 首收藏（mock raw 只有 `{songId}`）里，
托盘隐藏前后 heap `212.7 → 209.1MB`、RSS `701.8 → 685.8MB`；旧代码同
fixture 的 heap 是 `209.5 → 205.8MB`，两者下降几乎相同，说明这个 fixture
上本批新增释放**不可分辨**——主要仍是既有的图片缓存 / 界面卸载。真实
raw payload / 多列表详情场景请按 §4 的隔离 HOME + 真实库复测，不要把
3.6MB 当成线上收益，也不要对外宣称这批已经实测省了内存。

## 8. 2026-11-07：显式图片预算 / Android 后台回收 / 浏览缓存 LRU

### 8.1 改了什么

| 位置 | 行为 |
| --- | --- |
| `lib/app/bootstrap/platform_bootstrap.dart` + `lib/app/bootstrap/wiring/memory_wiring.dart` | 启动时、`AppMemoryManager` 首次访问前把全局 `imageCache.maximumSizeBytes` 显式设为 64 MiB（`kFullImageCacheLimitBytes`）；注册 `WidgetsBindingObserver.didHaveMemoryPressure` |
| `lib/services/memory/app_memory_manager.dart` | 完整上限 `kFullImageCacheLimitBytes = 64 MiB`，托盘 / 后台保持 16 MiB；`onAppBackground()` / `onAppForeground()` 供移动端生命周期使用（不写 `AppPresence`）：退后台 30s 后 `imageCache.clear()`（**不** `clearLiveImages()`）+ 上限压到 16 MiB，回前台取消计时并恢复 64 MiB；token + 重复事件幂等 |
| 同上 | `addLowMemoryReleaser()` / `onMemoryPressure()`：只有系统低内存才释放浏览 / 搜索 / 目录缓存；Android 的 `TRIM_MEMORY_UI_HIDDEN` 也会映射成 `didHaveMemoryPressure`，用 1s 去抖 + 退后台过渡窗口取消，避免每次切后台清列表 |
| `lib/providers/library_provider.dart` | 列表曲目读投影改 LRU（`_playlistTracksReads`），上限 5 个列表；`playlistTracksView` / `ensurePlaylistTracks` 触碰最近使用，淘汰时跳过当前展示列表；`releaseBrowseCaches()` 语义不变（全清） |
| `test/services/misc_services_test.dart`、`test/library_test.dart` | 覆盖 64 / 16 / 64、30s 延迟、快速往返、重复退后台、dispose、低内存与 UI_HIDDEN 区分、LRU 淘汰与 release |

为什么移动端不 `clearLiveImages()`：Android 退后台不卸载 widget 树，当前封面仍被
`Image` 持有；清 live 会让回前台第一帧封面空白。`imageCache.clear()` 只清
pending / keepAlive，当前展示的封面不受影响。

### 8.2 恢复语义与代价

- 回前台恢复 64 MiB 上限；当前 live 封面 / 正在显示的列表仍在，不触发重建。
- 被清掉的 keepAlive 封面按需重新解码（列表首次滚回可见区可能短暂占位或重新
  读磁盘缓存）；代价是一次解码 CPU，换来后台 30s 后缓存不再常驻。
- 浏览列表 LRU 最多保留 5 个；切回更早的列表会重读数据库（有 loading 态），
  不丢收藏 / 历史 / 列表清单。
- 系统低内存释放后同理：恢复时搜索 / 目录 / 列表按需重取。
- 移动端退后台 30s 内切回：不清理，保持跟手。

### 8.3 验证与实测

- `flutter analyze --no-pub`：0 error / 0 warning；
- `flutter test --no-pub`：全绿（2547 通过 / 11 跳过；新增 / 更新用例见 §8.1）；
- Android 模拟器（x86_64，API 37，release x64）`adb shell dumpsys meminfo`：
  - 基线：环境里已安装的 beta.43 release（默认 100 MiB、无移动端后台清理）。
    冷启动 10s `PSS 113.3 MB / RSS 250.5 MB`，Home 5s `110.7 / 245.8`，
    35s `110.0 / 245.1`。
  - 本改动（64 MiB + 30s 清理）：冷启动 10s `PSS 114.6 / RSS 253.1`，
    Home 5s `111.2 / 246.3`，35s `110.5 / 245.6`，回前台 `110.8 / 246.3`。
  - 这两次都是**没有封面进入 imageCache** 的空列表 fixture：同刻
    `molia.memory` 显示 `imageCache=0.0MB/64MB`，30s 清理只把上限 64→16，
    没有可释放的缓存。因此 PSS / RSS 差异落在 1–2 MB 噪声内，**不能据此
    宣称省了内存**；可确认的是预算切换与生命周期日志按设计发生。
  - 有封面 fixture（收藏 30 张 1000×1000 远端封面、QQ 音乐发现页滚动）：
    本改动侧 `molia.memory` 仍显示 `imageCache=0.0MB`（封面以 live 图片
    形态存在，未进 keepAlive），未能得到可信的缓存差额；基线侧同一
    fixture 的 release 包因 `libflutter.so` 加载失败无法启动（已装回本改动
    包），未完成 A/B。真机 / 真实库场景仍需复测。
- **采样入口（2026-11-08 补充）**：`tool/agent/perf.sh memory android` 会构建
  普通 release、`seed.sh android covers 30` 注入 30 张本地封面，然后采「空闲 /
  后台 35s / 回前台」。x86_64 模拟器复测：PSS `136.4 → 129.6 → 128.9MB`，
  `molia.memory` 记录上限 `64MB → 16MB → 64MB`；封面以 live 图片存在，未进入
  `ImageCache.currentSizeBytes`，因此不能把这约 6.8MB 全归因于图片缓存，真机 /
  真实库仍需复测。
- Linux release + Xvfb `/proc/<pid>/smaps_rollup`：未测。本次改动不触碰桌面
  托盘路径（§3 的既有回收逻辑与数据不变），时间用于 Android 模拟器验证。

## 9. 2026-11-11：托盘缓存释放第二批 / 延迟 trim / 播放页动画收口

### 9.1 改了什么

| 位置 | 行为 |
| --- | --- |
| `lib/services/memory/app_memory_manager.dart` | 托盘隐藏完成后再延迟 `kTrayLateTrimDelay = 2s` 调一次平台 trim：第一次发生在原生窗口 hide 之前，窗口 / 引擎收尾 touch 的页需要再归还一次；恢复或再次隐藏用 token 取消。`releaseToOs` 可注入，便于测试计数。托盘内暂停稳定 10s 后再补一次 trim（`scheduleTrayPausedTrim`），播放恢复 / 窗口可见时取消 |
| `lib/app/bootstrap/wiring/memory_wiring.dart` + `lib/data/sync/**` | 托盘 / 低内存 releaser 增加：统计导出缓存、同步轮次 `_lastEnvelope` / 收集 / 聚合缓存、统计 / 播放列表 / 历史 / 封面适配器的上轮记录缓存、内置平台响应 / 原生取词 / 取图缓存、封面补取缓存。完整备份导出后也立即释放这些缓存；在途轮次不释放，下一次 collect 按需重建 |
| `lib/sources/builtin/**`、`lib/services/covers/cover_backfill_service.dart` | 新增幂等 `clearCache()`：只清已完成结果，不动平台 / 脚本注册表；在途请求的 identity 校验阻止旧结果写回 |
| `lib/widgets/ai_dj_carousel.dart` | AI 推荐卡封面按 `256 × DPR` 解码，不再按原图；布局仍由 carousel 槽位决定 |
| `lib/app/tray_dormant_gate.dart` | 改为 `childBuilder`：托盘隐藏期间不构造整棵 `MaterialApp` 配置（原先 child 实参在 build 前已求值） |
| `lib/widgets/seek_bar.dart`、`lib/app/shell/shell_progress.dart`、`player.dart`、`playing_indicator.dart` | wavy 进度只保留在播放页（显式 `wavy: true`）；顶栏播放条 / 桌面底栏静态；当前曲目音柱（曲目行 / AI 推歌列表 / 推荐卡）统一内联在歌名左侧，播放时起伏、暂停冻结，不再往封面角落叠角徽；最小化 / 托盘隐藏时 `AppPresenceTickerMode` 静音 ticker（只停动画，不清缓存 / 不改变最小化语义） |
| `lib/data/playback/playback_engine.dart`、`lib/playback/queue_projection.dart` | 队列投影按 `(queueRevision, index, mode, playbackOrderRevision, shuffleOrderRevision)` 缓存；位置 tick 不再跑 O(N) 投影与 `upNext` 映射（CPU，不是内存回收） |
| `lib/services/artwork/artwork_cache.dart` | 封面元数据 `updateOrInsert` 跳过「只有 touched 变化」的整文件重写；淘汰仍按文件 mtime |
| `lib/services/window/window_bounds_store.dart`、`playback_volume_store.dart`、`nav_provider.dart` | 窗口几何 / 音量 + 静音 / 导航布局各合并成单键 JSON：一次动作的整份 prefs 重写从 4 / 2 / 3 次降为 1 次；旧键保留只读兜底 |
| `lib/data/molia_database.dart` | `journal_size_limit = 4MB`、`wal_autocheckpoint = 1000`，限制 WAL 高水位 |
| `lib/playback/desktop_audio_init_io.dart` | media_kit `bufferSize` 16MiB → 8MiB（demux + back 合计约 16MiB），按官方示例的音乐场景取值 |
| `lib/data/sync/adapters/session_sync_adapter.dart`、`sync_backup.dart`、`sync_round.dart` | 会话 journal 增量化：队列未变时只写 `sessionCursor` 小记录（约 0.3KB），队列变化 / 首次 / 进程重启后首轮才写整份 tracks；`collect(fresh: true)`（全量快照、备份、anti-entropy）强制整份且不重复追加 journal；同批多条 session 记录按最大版本应用；本地下载曲目存在时把游标下标映射回原始队列 |
| `lib/playback/local_playback_service.dart` | 队列整体替换 / 显式停止时重建 just_audio `AudioPlayer`：`_audioSources` 与代理 handler 原先只在 dispose 清空，长期复用同一 player 会随播放曲目累积；回收只发生在天然断点。托盘内暂停稳定 10s 后也会释放 player / source，恢复播放按保存进度重载（`_sourceUnloaded`） |

### 9.2 验证

- `flutter analyze --no-pub`：0 error / 0 warning；
- `flutter test --no-pub` 全量通过（新增：延迟 trim / 暂停 trim、适配器缓存释放、内置缓存 clear、AI 封面解码、prefs 单键写、wavy / TickerMode / TrayDormantGate、会话 cursor 增量 / fresh 快照 / 最大版本应用 / 本地曲目下标映射、换队列播放器回收、系统退出请求门闩）；
- Windows release（2026-11-11，Windows 11 环境；顶栏关闭键 / 任务栏关闭走同一策略，`SC_CLOSE` 与 runner 转发的 `WM_CLOSE` 都覆盖）：
  - `memory_windows.ps1` 一次完整场景：空闲专用工作集 170.0MB、浏览 234.5MB、关闭前 210.4MB；托盘 +3s **4.1MB**、+15s **3.1MB**（该轮日志出现 `托盘暂停延迟 trim`，是暂停/空闲托盘，不能当作播放态收益）。
  - 另一次确认 `play.start result=ok`、播放中关到托盘：**133–143MB**，90s 内稳定（`cache_path=direct`）；原始反馈的 200MB 在同一构建未复现。
  - 提交大小 373–490MB；本轮后续已补「托盘暂停 10s 释放 player / source」，恢复播放按进度重载，但该改动尚未做 Windows 实机 A/B。
  - `WM_CLOSE` 回归（runner 转发到 Dart 关闭策略后）：`Process.CloseMainWindow()` 在 `tray_close_to_tray=true` 时只隐藏窗口、进程存活（专用工作集约 109–114MB）；同一构建把偏好设为 `false` 后同一路径退出码 0。
  - 系统退出请求：macOS Cmd+Q / Linux 应用 quit 现在先走 `quitApp` 落盘，再进入销毁窗口阶段；单测覆盖 cancel → exit 切换、并发去重与失败重试。
- Linux 集成（Xvfb，debug）`integration_test/lx_engine_integration_test.dart` 通过；新增用例 `桌面托盘内存：隐藏后清理图片缓存并压低上限，恢复后还原` 单独运行通过；
  - 单跑 `[tray-memory-test] rss_before=544.3MB rss_after=519.8MB`；
  - 全套 `[tray-memory-test] rss_before=651.4MB rss_after=621.3MB`；
  - 这是 debug + Xvfb 的进程 RSS，绝对值不代表 release；断言的是 `imageCache` 归零、上限 16MiB、`liveImageCount == 0`、恢复 64MiB 与窗口 hide/show 往返。
  - Linux release 无托盘宿主的应用级退出：对窗口发 `WM_DELETE_WINDOW` → `AppLifecycleListener.onExitRequested` → `退出收尾（会话 0ms / 音频 102ms / 统计 0ms）` → 进程退出码 0。
- 写次数由单测断言：窗口几何 4→1、音量 + 静音 2→1、导航 3→1；封面元数据 touch-only 0 次写；会话 cursor 记录 <1KB（测试用每首 4KB payload 的队列），同队列保存不再追加整份队列。按本地 journal 8 行 / 278KB（平均约 33KB/行）估算，同队列保存的 journal 字节约降 99%；2MB 大队列的降幅更大，但绝对字节仍以真实 Windows 库复测为准。
  `tool/agent/io.sh` 已增加 `molia_artwork_cache.json` 的写入计数与 artwork 目录大小，后续可直接按「滚动 / 切歌前后元数据 mtime 是否变化」复测。

### 9.3 未覆盖 / 下一步

- **Windows 200MB 已复测但未复现**：当前构建播放中托盘 133–143MB；暂停/空闲托盘可到 3–6MB。真实用户库（更大队列 / 更多封面 / 长播）与旧构建同机 A/B 仍未做，不能把本轮数字外推成所有场景。
- `tool/agent/memory_windows.ps1` 已改用 `SC_CLOSE` 触发真实关闭策略；`Process.CloseMainWindow()` 的 `WM_CLOSE` 现已由 runner 转发到 Dart 关闭策略，同样能进托盘（回归见 `docs/pitfalls.md` #103）。
- **最小化不省内存**：产品语义保持不变；只静音 ticker（动画不跑），页面 / 图片 / 浏览缓存仍保留。
- **同步 journal 的 session 整队列 payload** 已做 cursor 增量；全量快照 / 备份仍会写一次整份 tracks（预期行为）。真正的大队列 A/B 仍需在真实库上测 journal 字节与同步轮次耗时。
- `molia.memory` 仍只有 RSS + imageCache；Windows 专用工作集 / 提交大小日志未加。
- media_kit 官方建议 Windows 链接 mimalloc；2026-11-11 用 mimalloc 2.1.2 实测：Windows 上静态对象不会覆盖 CRT `malloc`，必须用共享 DLL + `mimalloc-redirect.dll`，且 redirect 要早于 `ucrtbase` 加载（测试中需 delay-load 系统 DLL 才生效）。生效后两次托盘 +5s 136–146MB、+15s 156.6–167.1MB，非 mimalloc 同场景 164.6–167.7MB；暂停 +30s 反而 160–167.5MB，提交大小 / 保留内存明显更高。加载顺序 hack 不适合产品构建，暂不接入。
- 备份 / 同步自定义封面的 base64 仍是整批进内存，尚未流式化。
- `just_audio` 的 source 注册表只在换队列 / 显式停止时回收；单个超长队列连续播放仍会按曲目数增长，彻底解决需要 just_audio 提供单源释放 API 或改播放器模型。

## 10. 2026-11-17：低内存先提交现场

### 10.1 改了什么

| 位置 | 行为 |
| --- | --- |
| `lib/services/memory/app_memory_manager.dart` | 新增 `addLowMemoryFlusher()`；真实低内存去抖通过后，先并发启动现场保存，再释放浏览 / 搜索 / 目录缓存。单个保存失败只记日志，不阻塞其它保存与缓存清理；UI_HIDDEN 伪低内存仍在退后台时取消，不白写盘 |
| `lib/app/bootstrap/wiring/memory_wiring.dart` | 注册唯一保存入口：`suspendPlaybackSession()` + `playStatisticsService.flush()`。与缓存 releaser 分开注册，managers 层不反向依赖 playback / library 类型 |
| `test/services/misc_services_test.dart` | 覆盖「去抖后才保存」「伪低内存不保存」「单个保存抛错不影响其它保存与缓存释放」 |

为什么不接金标联盟（ITGSA）的 `TRIM` / `KILL` 广播：那套协议要求 3s 内通过 Binder 回执，主要服务内存大户与商店评测；Molia 实测 PSS 约 300–400MB，离 Android 17 的 per-app 上限（4GB 设备前台约 2GB）很远。这里只复用 Android 官方 `onTrimMemory` → `didHaveMemoryPressure` 语义：真实低内存时顺手把会话与统计落盘，成本一次 prefs / DB 写，不做厂商分叉、不主动杀进程。

### 10.2 验证

- `flutter analyze --no-pub`：0 error / 0 warning；
- `flutter test --no-pub`：全绿（新增 2 个用例）；
- 真机触发系统低内存时，`molia.memory` 仍输出「系统低内存清理完成」；随后冷启动应恢复最后一次播放队列 / 曲目 / 进度，统计不丢最后一段。

## 11. 2026-11-17：Android trim 信号归因

### 11.1 现象

诊断包里出现 224 次 `molia.memory: 系统低内存`，但几乎都发生在
`移动端退后台` / `移动端回前台` 前后 0.2–0.7s，RSS 只有 300–560MB；
12GB 设备、无后台压力时同样会刷。

### 11.2 根因

Flutter 3.50 的 `FlutterActivityAndFragmentDelegate.onTrimMemory` 对所有
`level >= TRIM_MEMORY_RUNNING_LOW(10)` 都会调 `sendMemoryPressureWarning()`。
Android 14+ 实际只送 `TRIM_MEMORY_UI_HIDDEN(20)` / `TRIM_MEMORY_BACKGROUND(40)`，
于是普通退后台 / 回前台也会变成 Dart 的 `didHaveMemoryPressure`。原有的
1s 去抖 + 2s 退后台过渡窗口只能吞掉一部分；后台停留超过 2s 后，
`BACKGROUND` 仍会真正清浏览 / 搜索 / 目录缓存（诊断包里 76 次清理完成）。

### 11.3 改法

`MainActivity.onTrimMemory` 按 level 分流：

- `level < TRIM_MEMORY_UI_HIDDEN`（真正的 running-low / critical）才交给
  Flutter，继续走 `didHaveMemoryPressure`；
- `UI_HIDDEN` / `BACKGROUND` 手动转 `engine.renderer.onTrimMemory()` 与
  `engine.platformViewsController.onTrimMemory()`：保留 GPU / 纹理回收，
  但不触发 Dart 的低内存清理；
- Dart 侧的去抖 / 过渡窗口保留，作为仍会上报伪低内存的 OEM 的兜底。

`adb logcat -s MoliaMemory` 会打印 `onTrimMemory level=... lifecycleOnly=...`，
可直接确认某次 trim 有没有被过滤。

### 11.4 验证

- `flutter analyze --no-pub`、`flutter test --no-pub`；
- `cd android && ./gradlew :app:compileDebugKotlin`；
- 真机退后台 / 回前台：`molia.memory` 不再新增「系统低内存」日志；若 OEM
  仍上报 running-low，日志会保留，且低内存清理与现场保存照常执行。

## 12. 2027-01-01：网络最佳实践对照 / glibc arena / 页面级 provider 释放

### 12.1 查了哪些实践，怎么取舍

- **Flutter 官方 `ImageCache` / 图片内存**：`clear()` 只清 pending + keepAlive，
  `clearLiveImages()` 单独释放 live 引用；`cacheWidth` / `cacheHeight` /
  `ResizeImage` 按展示尺寸解码，否则 4K 图一张可占 >30 MB。本仓已有「先卸载
  界面树一帧，再 `clear()` + `clearLiveImages()`」以及封面展示尺寸解码，维持
  不变；`clearLiveImages()` 本身不减少仍被界面引用的图，所以**不能**省掉休眠
  门（`TrayDormantGate`）。
- **Linux glibc arena（SimpMusic / Yapfast 的托盘与隐藏窗口实测）**：mpv /
  FFmpeg / Flutter 引擎线程多，glibc 默认最多 `8 × CPU 核数` 个 per-thread
  arena；页 `free` 后留在各自 arena 里，内核 RSS 不降，`malloc_trim(0)` 只能
  逐页归还。做法是在进程早期、线程/音频引擎创建前限制 `M_ARENA_MAX`。本仓
  据此在 `linux/runner/main.cc` 启动最前面调用 `mallopt(M_ARENA_MAX, 2)`；
  与现有“清理后再 `malloc_trim`”互补。
- **Windows 工作集与提交**：`EmptyWorkingSet` / `SetProcessWorkingSetSize`
  只是把可换出页移到 standby list，任务管理器「内存」会降，但「提交大小」
  不会；这与 §4.4 的实测一致。继续保留现有 `EmptyWorkingSet`，不做
  `HeapCompact`（非线程安全，音频线程仍在运行时风险大于收益），也不接入
  mimalloc（§9.3 已实测否决）。macOS 已有
  `malloc_zone_pressure_relief`。
- **释放长生命周期引用（GC 的前提）**：Dart GC 不会回收仍被 provider /
  服务字段挂住的列表。除了既有 `TrayDormantGate` 卸载 UI，本轮把页面级
  keepAlive provider 的派生状态纳入托盘 / 低内存 releaser。
- **明确不采用**：在托盘期销毁整个 Flutter engine（会连播放 / 托盘 / 媒体
  会话一起拆掉）、用空 `runApp` 重挂根（实测不释放引擎与 Dart 堆，还会丢
  播放态）、把 Windows trim 当“真正释放”。参见：
  - <https://api.flutter.dev/flutter/painting/ImageCache-class.html>
  - <https://docs.flutter.dev/perf/best-practices>
  - <https://github.com/maxrave-dev/SimpMusic/blob/dev/desktopApp/MEMORY_TUNING.md>
  - <https://yapfast.com/blog/where-did-my-freed-memory-go/>
  - <https://github.com/longbridge/nsh/pull/5056>

### 12.2 改了什么

| 位置 | 行为 |
| --- | --- |
| `linux/runner/main.cc` | 启动最早期（任何 Flutter / GTK / mpv 线程创建前）在 glibc 上限 `mallopt(M_ARENA_MAX, 2)`，减少多线程分配器把释放页分散扣在大量 arena 里 |
| `lib/providers/play_statistics_provider.dart` | `releaseMemory()`：托盘 / 低内存释放统计窗口投影（榜单 + 全量日历 rollup）、停订阅、递增 token 作废在途加载；保留用户选择的范围 / 维度，下次打开按需重载 |
| `lib/providers/annual_report_provider.dart` | `releaseMemory()`：清空年度报告 / 年份 / 来源名投影、停订阅、作废在途查询；重新进页由 `configure` 恢复 |
| `lib/providers/comments_provider.dart` | `releaseMemory()`：清空评论会话与两 tab 分页结果（页面在托盘休眠时已卸载，避免 keepAlive provider 保留评论正文） |
| `lib/providers/discover_provider.dart` | `releaseCaches()`：清热搜词（按渠道）与榜单封面地址；代际守卫让释放前的在途响应不再回写；保留渠道 / 静态榜单 / 列表清单 |
| `lib/providers/ai_dj_history_controller.dart`、`lib/providers/ai_dj_provider.dart` | `releaseIdleCaches()` / `releaseMemory()`：只保留 active 推荐，释放最多 20 份非 active 历史批次（含 raw payload）与上次发送提示词 / LLM 原文；电台自动补歌与当前推荐不受影响 |
| `lib/services/lyrics_service.dart`（经 `local.lyricsService.clearLookupCache`） | 托盘 / 低内存清空进程内歌词 provider 查找负缓存 / single-flight |
| `lib/app/bootstrap/build_aux_stacks.dart`、`lib/app/bootstrap/wiring/memory_wiring.dart` | 将上述释放注册进托盘 releaser / 低内存 releaser；页面级 provider 用 `provider.exists` 判断，只为已创建实例释放，不为释放而新建 |

恢复语义不变：托盘恢复仍按一次「保留播放与托盘的冷启动」重建界面；统计 /
年度报告 / 评论 / 发现页重新进入时按需读库或重拉，AI active 列表与当前播放
队列保留。

### 12.3 验证（本地 Linux VM / Android 模拟器）

- `flutter analyze --no-pub`：0 issue；
- `flutter test --no-pub`：全量通过（新增：评论 / 统计 / 年度报告 / 发现缓存 /
  AI 历史缓存释放与在途结果作废 / AI 预览释放 / Linux runner
  `mallopt(M_ARENA_MAX, 2)` 契约）；
- `dart run tool/agent/cli.dart smoke linux`：真实 `main()` + provider 树在
  Xvfb 下首帧正常（1574ms），`build_aux_stacks` 新增接线不阻断启动；
- `dart run tool/agent/cli.dart test linux --wait`（Xvfb + debug）：
  - `桌面托盘内存：隐藏后清理图片缓存并压低上限，恢复后还原` 通过：
    `[tray-memory-test] rss_before=606.4MB rss_after=596.7MB`，断言
    `imageCache=0`、上限 `16 MiB`、`liveImageCount=0`、恢复 `64 MiB`；
  - `桌面托盘：创建 / 更新 / 销毁冒烟` 通过；
  - 同批 `设置页 UI：粘贴导入音源脚本并激活` 失败：`SettingsSelectRow.build`
    在未注册本地化 delegate 的测试 `MaterialApp` 里执行
    `AppLocalizations.of(context)!` 空断言（`sources_update_section.dart`），
    与内存改动无关的既有测试环境问题；
- `tool/agent/perf.sh memory android`（本地 `molia_api37` x86_64 模拟器，
  release，30 张本地封面 fixture）：
  - 空闲 `PSS 100.4MB / RSS 233.8MB` → 退后台 35s `PSS 97.7MB / RSS 226.9MB`
    → 回前台 `PSS 97.2MB / RSS 226.5MB`；`molia.memory` 记录
    `imageCache=0.0MB/64MB → 16MB`。封面仍以 live 图存在，未进
    `ImageCache.currentSizeBytes`，与 §8.3 同口径，不把这 3–7MB 归因于图片缓存；
- 仍**未做真实托盘宿主（KDE / GNOME + AppIndicator）或 Windows 实机的旧/新
  release A/B**：Linux runner 的 arena 上限是启动期参数，绝对收益需要在真实
  托盘宿主下同机同 fixture 对照；页面级 provider 释放的收益取决于用户是否
  打开过统计 / 评论 / AI 历史等页面——它们此前会在托盘常驻期间一直挂到
  重新打开窗口甚至退出。



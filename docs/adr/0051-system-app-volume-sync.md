# ADR-0051：系统应用会话音量 / 静音双向同步

- 状态：已采纳
- 日期：2026-12-30
- 相关：ADR-0035、ADR-0036、`lib/playback/platform_audio_port.dart`、
  `lib/playback/audio_session_lifecycle.dart`、
  `lib/playback/desktop_audio_output_port_io.dart`、
  `lib/playback/local_playback_service.dart`、`lib/providers/playback_provider.dart`、
  `lib/playback/pactl_sink_inputs.dart`、`lib/playback/pactl_sink_input_sync.dart`、
  `lib/playback/pactl_sink_input_watcher.dart`、
  `windows/runner/audio_session_volume.*`、`docs/pitfalls.md` #125

## 背景

应用内音量 / 静音由 `PlaybackProvider` 持有（`volume` 基值 + `muted` 独立位，
设备本地键 `playback_volume_state_v1`，落盘防抖 400ms）。播放器内部同时承载
用户音量、淡变包络与 duck：

- Windows / Linux 的 `just_audio_media_kit`（libmpv）把播放器增益写进自身音频流；
- Windows 音量合成器调的是 WASAPI 应用会话的 `ISimpleAudioVolume`；
- Linux 系统混音器（pavucontrol 等）调的是 PulseAudio / PipeWire-pulse 的
  per-app `sink-input`。

两层增益相乘、互不同步：应用内滑杆和系统混音器各自只能调一半，静音也不一致；
淡变 / duck 还会把系统混音器看到的用户音量一起压低。

## 决策

### 系统应用会话是唯一用户音量层

在支持应用会话的平台（Windows / Linux），**系统应用会话承载用户音量基值与
静音**，成为这两个状态的唯一用户层：

- 应用滑杆 / 快捷键 / 静音只写会话（Windows `ISimpleAudioVolume`、Linux
  `pactl set-sink-input-volume/mute`）；
- 系统混音器拖动 / 静音经平台事件回到播放服务，再作为**外部变化**单向广播给
  provider：provider 更新 `_volume` / `_muted`、独立 `volumeListenable` 通道与
  防抖持久化，但**不得再写回会话**（命令路径仍是唯一写入口）；
- 播放器音量只承载 `淡变包络 × duck`（平时 1.0）：淡变、睡眠淡出、duck 只写
  播放器，不碰会话，因此系统混音器显示的是用户设置值，不会随淡变跳动。

### 端口扩展（沿用 ADR-0036 的单 seam）

仍只用 `PlatformAudioPort`（经 `AudioSessionLifecycle` 透传），不新增第二套
seam：

- 能力位 `supportsAppVolume`（Windows / Linux 桌面端口为 true；移动端 / macOS /
  no-op 为 false，行为不变）；
- 挂接状态 `appVolumeAttached` 与 `appVolumeAttachedChanges`；
- 外部变化流 `appVolumeChanges`（`AppVolumeState{volume, muted}`）；
- 写入 `setAppVolume(volume)` / `setAppMuted(muted)`；未挂接时端口应记住目标，
  等新会话出现时重放。

`PlaybackFacade.setOutputVolume({volume, muted})` 传递独立基值与静音位；
`PlaybackFacade.outputVolumeChanges` 把外部变化送回 provider；服务保留旧
`setVolume` 入口作为未静音兼容包装。provider 的命令先同步发布独立音量通道并
安排防抖 / 立即落盘，再等待后端写（Linux 写会话有防抖和 `pactl` 进程延迟），
保证受控滑杆与快捷键立即跟手。

### 回退与切换顺序

未挂接时必须回退到现有播放器音量路径：播放器写
`(muted ? 0 : base) × envelope × duck`，保证始终可调、可静音（Windows 会话尚未
创建 / COM 失败、Linux 无 sink-input / 无 `pactl` / mpv 不走 Pulse 兼容层）。

挂接状态切换按以下顺序，避免两层增益叠加瞬间变响 / 爆音：

- **挂接 / 新会话**：先把目标音量与静音写入会话并等待生效，再把播放器从
  `base × envelope × duck` 换成 `envelope × duck`（先写会话、后撤基值）；
- **断开 / 会话消失**：立即把 `base / muted` 乘回播放器；
- **会话重建**（换默认输出、mpv 重建 player、Linux sink-input 消失后重建）：
  重新挂接并重放最新目标；重建期间写入代次变化的外部读数按回声丢弃。

### Windows：WASAPI 应用会话

- runner 新增 `AudioSessionVolume`（`windows/runner/audio_session_volume.*`），
  在默认 render 端点（`eMultimedia` 优先、回退 `eConsole`，与
  `AudioOutputWatcher` / mpv 一致）上通过 `IAudioSessionManager2` 枚举会话，
  显式区分 `IAudioSessionControl2::GetProcessId` 的 `S_OK` 与
  `AUDCLNT_S_NO_SINGLE_PROCESS`：当前只支持进程内 libmpv 的单进程会话，
  仅 `S_OK` 且 pid 等于当前进程才匹配，控制 `ISimpleAudioVolume` 的
  `MasterVolume / Mute`。
- 常驻 COM MTA worker 线程（`CoInitializeEx(COINIT_MULTITHREADED)`）：设备枚举、
  `IAudioSessionManager2` 创建与通知注册、会话匹配、`ISimpleAudioVolume`
  读写、通知注销全部在 worker 线程执行；窗口线程（STA）只处理窗口消息与
  Flutter 通道，经线程安全任务队列 + `PostMessage`
  （`AudioSessionVolume::kSessionMessage`）交互，生命周期归 `FlutterWindow`
  的 `unique_ptr`。
- `OnSessionCreated` 回调内只 `AddRef` 并保存接口到线程安全队列 + `PostMessage`，
  随后由 worker 线程 `QueryInterface` / 判定 PID / 挂接并注册通知；保留当前
  匹配会话列表，不假设 `GetSessionEnumerator` 立即可见。
- `Start` / `Stop` 用 `stopping` 标志 + 活跃回调计数 / 条件变量门闩：所有回调
  在锁内检查停止标志并只在窗口仍有效时 `PostMessage`；`Stop` 先置停止、清空
  窗口句柄，再在 worker 线程注销接口（不在回调栈内注册 / 注销），最后等待
  活跃回调归零再析构。
- 监听 `IMMNotificationClient`（默认输出 / 设备变化）、
  `IAudioSessionNotification`（新会话）与 `IAudioSessionEvents`
  （`OnSimpleVolumeChanged` / 断开），在 worker 线程重建 / 重放目标。同一轮
  同时挂起外部音量事件与刷新时先消费外部改动再刷新，避免刷新重放旧目标
  覆盖真实外部改动。
- 自己写入触发的 `OnSimpleVolumeChanged` 在 worker 线程重读实际值后与目标
  比对，一致即按回声丢弃；不同才 `volumeChanged` 回传 Dart。写入 API 失败时
  不更新 `actual` 快照，并把真实（或上次已知）读数回传 Dart 纠偏。
- 新通道 `top.stillmisty.molia/app_volume`：Dart→原生 `setVolume` / `setMuted` /
  `getState`；原生→Dart `volumeChanged {volume, muted}` /
  `attachmentChanged {attached}`。`setVolume` / `setMuted` 返回布尔 accepted
  （目标已记录并排队，不保证 worker 已同步写完）；未挂接时原生记住目标待新
  会话应用。`getState` 在已挂接时优先返回真实 `ISimpleAudioVolume` 读数，
  未挂接返回保存目标；启动握手采纳原生已有目标，Dart 只在确有权威新值时覆盖。
  Dart → 原生通道调用受 `appVolumeTimeout`（默认
  `defaultPactlProcessTimeout`）约束，超时按失败处理。
- 只用系统 COM / WASAPI，新增源文件进 runner `CMakeLists.txt`。

### Linux：pactl sink-input

- 用 `pactl list sink-inputs`（固定 `LC_ALL=C` / `LANG=C`）解析 `id` /
  `volume`（原始 `pa_volume_t` / 65536）/ `Mute` / `application.process.id`；
  只匹配当前进程 pid，同 pid 多条一起控制。写 mute 的参数是 `1` / `0`（不能
  用 `list` 输出里的 `yes` / `no`）。
- 写入串行且 latest-wins 合并拖动中间值：同一时刻只跑一个 `pactl` 写进程，
  写入期间到达的新目标留待下一批，批次之间留防抖窗口，不逐帧 spawn。
- 外部读取防抖：`pactl subscribe` 的 `sink-input` / `server` 事件触发
  `pactl list sink-inputs` 刷新；自写回声按 `2/65536` 容差与写入代次 / 待写
  状态抑制；新建 sink-input 的默认 100% 按「待重放目标」处理，不当外部变化。
  查询失败（非零退出 / 启动失败）保留上一次挂接状态、只记一次日志，不能把
  瞬时失败当空列表误判断开；真正的消失由成功空列表 / remove 事件 /
  subscribe 进程终止处理。
- 共享 `pactl subscribe` 子进程：`PactlSubscribeSource` 同时服务输出丢失监听与
  会话音量同步，由端口在两个 watcher 都完成初始快照后统一启动（保留 ADR-0036
  「先快照后订阅」）；dispose 收干净子进程并忽略晚到行（`docs/pitfalls.md`
  #117）。
- `pactl` 缺失、无声音服务器、mpv 不走 Pulse 兼容层、服务器重启 / child 退出
  都静默降级为未挂接（回退播放器音量），不重试风暴、不弹 UI。
- 解析与同步决策在纯 Dart 文件
  `pactl_sink_inputs.dart` / `pactl_sink_input_sync.dart`，进程 I/O 只在
  `pactl_sink_input_watcher.dart`，测试不依赖 `pactl` 或声音服务器。

## 后果

- Windows / Linux 上应用内音量、静音、快捷键与系统混音器双向一致；淡变 /
  duck 不再改变系统混音器显示的用户音量。
- 移动端 / macOS 完全保持原路径；桌面未挂接时自动回退，不出现「失联无声」。
- 系统混音器修改会触发一次 provider 写盘防抖（400ms），不反向调用会话写。
- Windows 原生与 Linux 真机 / 虚拟混音器行为仍需人工矩阵验证（见
  `docs/platform_media_checklist.md` Windows / Linux 小节）。

## 验证

- 纯 `pactl` 解析（多声道平均、CRLF、损坏行、同 pid 多条、量化 1/65536）与
  `PactlSinkInputSyncModel` 决策（新会话不当外部变化、回声抑制、写入代次、
  外部变化不标记写入、多条一起控制、断开 / 重建）。
- 假端口 → 服务：未挂接回退、挂接顺序（会话先于播放器）、挂接后淡变 / duck
  不碰会话、外部事件不回写、静音双向、会话重建重放最新目标。
- 假 `PlaybackFacade` → provider：独立 `volume/muted` 下发、外部变化更新状态 /
  独立通道 / 防抖持久化、不反向写会话。
- Windows 假 MethodChannel：`getState` / `setVolume` / `setMuted`、原生目标采纳、
  通道超时 / 写入失败、外部事件、回声过滤、dispose 后失效。
- Linux 原生 `pactl` 子进程、Windows 原生 COM 与真机混音器同步见 checklist
  人工验证项。

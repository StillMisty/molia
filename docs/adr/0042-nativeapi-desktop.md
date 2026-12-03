# ADR-0042：用 nativeapi 的 WindowTaskbar 与单实例 IPC 替换本地桌面实现

- 状态：已采纳
- 日期：2026-12-03
- 取代：ADR-0012（Windows 任务栏缩略图工具栏部分；应用身份 / AUMID 部分仍有效）、
  ADR-0020（桌面单实例）
- 相关：`lib/services/window/taskbar_thumb_bar*.dart`、
  `lib/services/window/taskbar_buttons.dart`、`lib/platform/desktop/taskbar_theme.dart`、
  `lib/services/window/single_instance*.dart`、`lib/app/bootstrap/desktop_stack.dart`、
  `lib/app/bootstrap/platform_bootstrap.dart`、`tool/gen_taskbar_icons.py`、
  `windows/runner/flutter_window.cpp`、`windows/runner/main.cpp`、
  `linux/runner/my_application.cc`、`docs/pitfalls.md` #41 / #59、ADR-0038

## 背景

桌面端有两套长期自维护的实现，已经和 nativeapi 0.6.3 的能力重叠：

- Windows 任务栏缩略图工具栏：Dart 维护方法通道与状态载荷，runner 里有一整套
  `ITaskbarList3` C++、`.ico` 资源、`TaskbarButtonCreated` 门闩、Explorer 重启
  恢复与退避重试，只能靠 Windows 真机验证，而且没有播放进度。
- 桌面单实例：Dart 用文件锁 + sidecar metadata + loopback 通知做跨会话仲裁，
  Windows runner 另有命名 mutex + 隐藏宿主窗口，Linux 依赖 GApplication 唯一
  激活，macOS 直接执行二进制还要兜底。一次「再次启动」被拆成三层实现。

nativeapi 0.6.3 提供跨平台单实例锁与第二实例 IPC，以及 Windows
`WindowTaskbar`（进度、角标、缩略图工具栏、Aero Peek 缩略图）。继续维护本地实现
意味着重复代码、更多只能 Windows 真机验证的路径，以及用户拿不到任务栏播放进度。

## 决策

### Windows 任务栏

1. **Dart 直接调用 `WindowTaskbar`**：任务栏对象来自当前窗口的
   `window.taskbar`，按钮用 `TaskbarThumbnailButton`，图标用
   `ImageAsset.fromAsset` 载入。删除 Dart 方法通道、Windows
   `taskbar_thumb_bar.{h,cpp}`、`Runner.rc` / `resource.h` 的任务栏图标 ID 与
   `.ico` 资源。应用身份 / AUMID 的注册表与窗口图标逻辑保留（ADR-0012 的身份
   部分仍然有效）。
2. **保留四个按钮与现有语义**：顺序固定为收藏、上一首、播放暂停、下一首；
   tooltip 来自 `TrayMenuLabels`；无曲目整体禁用；点击回落到托盘 / 播放菜单
   同一批 provider 闭包。按钮规格由纯函数 `taskbarButtonsFor` 生成。
3. **新增任务栏播放进度**：有曲目且时长已知时为 `normal`，值为
   `position / duration` 夹到 0–1；无曲目 / 时长未知 / 为 0 时为 `none`。
   暂停保持当前值与 `normal`，本版不引入 paused / error 状态。进度在 Dart 侧
   按 1% 量化，状态与值不变时不调用原生；4Hz 的 position 通道不会变成同样
   频率的 FFI 调用。
4. **图标改为 PNG 资产**：`tool/gen_taskbar_icons.py` 输出
   `assets/icons/taskbar/*.png`（64×64，浅色任务栏用暗字形、深色用亮字形），
   产物提交进仓库并登记到 `pubspec.yaml`。改字形后必须重跑生成器并重新构建
   Windows 试构建产物。
5. **主题仍跟任务栏，不跟应用**：nativeapi 的 `Application.getSystemBrightness()`
   在 Windows 上读 `AppsUseLightTheme`，而任务栏跟随 `SystemUsesLightTheme`。
   因此主题读取放在 `lib/platform/desktop/taskbar_theme.dart`（唯一允许直接
   使用 `package:win32` 的层），宿主在 attach 时读一次、黑盒系统亮度事件作为
   早期提示、挂载期间低频轮询，detach 停止。测试只覆盖纯图标选择逻辑。
6. **两个注入缝**：`TaskbarThumbBar` 注入 `TaskbarButtonsHost`（真实实现走
   nativeapi，测试用 fake 记录 attach / update / progress / detach 并发按钮动作）；
   `SingleInstance` 注入 `SingleInstanceBackend`（真实实现走 nativeapi 锁与
   监听，测试用 fake 返回 primary / secondary 并触发第二实例回调）。不引入
   第三个桌面平台抽象。
7. **失败只降级，不阻断**：任务栏对象 / 图标不可用时只记 fine 日志，按钮与
   进度缺席，启动、播放与托盘行为不受影响。`TaskbarButtonCreated`、Explorer
   重启、提权后的 UIPI 过滤与工具栏重放交给 nativeapi，不再移植旧 C++ 门闩 /
   退避逻辑。

### 单实例

1. **标识**：`top.stillmisty.molia`，与 Windows AUMID / Linux desktop 文件同一
   身份。
2. **流程**：先安装 `ApplicationSecondInstanceEvent` 监听，再调用
   `Application.requestSingleInstanceLock`。监听早于锁，启动期间的第二实例请求
   不会丢；回调统一走 `WindowChrome.show()`（与托盘恢复、Dock 重开同一条路径，
   不直接显示原生窗口）。本版不向主实例转发 shell 参数，调用时固定传空列表。
3. **角色映射与上游限制**：`Application.requestSingleInstanceLock` 只返回 bool；
   nativeapi 0.6.3 在「已有实例」与「锁创建失败」两种情况下都返回 false
   （POSIX `flock` / socket 失败、Windows mutex / pipe 创建失败都由包的
   C++ 平台实现直接返回 false，见 `single_instance_posix.h` /
   `single_instance_windows.h`；C ABI 还会把异常吞成 false），没有错误码或
   第二次调用可以区分。因此 false
   一律映射为 `secondary`，调用方退出；只有后端不支持、监听安装失败或调用本身
   抛异常时才按 `primary` 继续。**不要声称「锁不可用会按 primary 继续」**：
   锁路径真正创建失败时第二进程会退出，这是上游 API 的限制；上游暴露错误码
   后再把可判定的失败改为 primary。
4. **删除旧协议**：删除 Dart 文件锁、sidecar metadata、loopback 监听、进程
   存活判断、前台激活辅助、Windows Roaming 升级守卫；删除 Windows runner 的
   命名 mutex / 隐藏宿主窗口 / 激活消息，删除 Linux GApplication 唯一激活。
   Linux runner 恒为 `G_APPLICATION_NON_UNIQUE`，第二进程由 Dart 层退出；
   `GApplication` 注册失败会重试 NON_UNIQUE 并最终清空 application-id 兜底，
   不把注册错误当成启动失败。
5. **debug 跳过**：nativeapi 0.6.3 的 hot restart 缺陷（libnativeapi/nativeapi#76）
   修复前，debug 构建不启用单实例；profile / release 启用。跳过只记一次日志，
   普通 hot reload / restart 保持可用。修复上游后可以重新评估，不要提前悄悄
   恢复。
6. **自动化逃生口**：`MOLIA_SINGLE_INSTANCE_DISABLED=1` 仍在 Dart 生效；runner
   不再读取它。`release()` 幂等，移除监听并释放锁；正常退出不依赖它。

## 已知代价（有意接受）

- **锁创建失败无法降级**：nativeapi 0.6.3 的 bool 返回值同时表示「已有实例」
  与「锁路径创建失败」，Dart 层无法安全区分；失败时按第二实例退出，而不是
  按 primary 继续。上游增加错误码后再补真正的降级路径。
- **Windows 每会话一个实例**：nativeapi 的 Windows 锁是每会话命名 mutex +
  命名管道，不再跨 RDP / 多桌面会话抢每用户全局锁。两个会话可以各跑一个
  Molia，各自写自己的数据库。
- **不兼容旧 beta 文件锁**：不会读取或迁移 `single_instance.lock` /
  `single_instance.json`。新旧版本同时运行不再互相阻止。下一个 beta 的发布
  说明必须警告用户不要同时运行旧 beta 与本版本。
- **Linux 失去 GApplication startup token**：不再使用唯一激活 / D-Bus 转发，
  Wayland 下第二实例无法携带 startup notification token 抢焦点；由
  `WindowChrome.show()` 在已有实例里恢复窗口。
- **第二进程先起引擎**：runner 不再有引擎启动前快速路径，第二实例会先初始化
  Flutter 引擎，再由 Dart 判定 secondary 退出；窗口在首帧前保持隐藏，用户不会
  看到闪窗。启动耗时增加，但只影响本该退出的第二进程。
- **任务栏只保留 normal / none 进度**：不实现 paused / error / indeterminate，
  也不做 overlay、jump list、flash 与自定义 Aero Peek 缩略图。

## 影响与验证

- 任务栏：删除方法通道与 C++ 后，按钮状态、图标选择、进度映射与点击路由在
  Linux 单测覆盖；Windows 真机仍需验证首次显示、托盘隐藏 / 恢复、Explorer
  重启、浅 / 深色任务栏、播放 / 暂停 / seek / 停止与提权构建的点击。
- 单实例：primary / secondary / 降级 / 第二实例事件 / release 由 fake backend
  单测覆盖；profile / release 的三端仍需人工验证第二启动聚焦、托盘隐藏恢复、
  无第二个托盘图标 / 播放会话，以及 `MOLIA_SINGLE_INSTANCE_DISABLED=1` 放行
  并行测试实例。
- debug 构建的 hot restart 必须保持可用。
- 门禁：`flutter analyze --no-pub`、`flutter test --no-pub`、
  `dart run tool/agent/cli.dart docs check`；Windows runner 改动另需
  Windows 试构建或真机构建验证。

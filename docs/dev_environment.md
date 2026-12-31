# 本地开发环境

## Git hooks（提交前自动格式化）

首次克隆后执行一次 `tool/agent/hooks.sh`（等价于 `git config core.hooksPath .githooks`）。
`.githooks/pre-commit` 只格式化本次已暂存、且没有未暂存改动的 `*.dart` 文件；提交涉及
`*.md` 或版本文件时还会跑 `dart run tool/agent/cli.dart docs check`（文档引用 / 工具链一致性，失败阻塞，
`SKIP_DOCS_CHECK=1` 可跳过）。同一路径存在
未暂存改动时会跳过并提示，避免把工作区内容一起 stage。找不到 `dart`（例如 GUI Git 客户端的
PATH 不含 SDK）时只警告、不阻塞提交；可用 `DART_BIN` 指定解释器。

## macOS 桌面运行要求

- **macOS + Xcode（最低版本见 `AGENTS.md`「工具链」）**：macOS 与 iOS 目标都只用 Swift Package Manager（不跑
  `pod install`，仓库里没有 `macos/Podfile` / `ios/Podfile`；插件都提供 `Package.swift`）。
  不需要在 Xcode 里选开发者团队——模板用 ad-hoc 签名（`CODE_SIGN_IDENTITY = "-"`），
  `flutter build macos --release` 可直接出包。
- **播放不依赖 libmpv**：macOS 走 `just_audio` 自带的 AVPlayer 实现，
  `desktop_audio_init_io` 不会初始化 media_kit（见 `docs/media_kit_native_libs.md`）。
- **App Sandbox 默认开启**：网络、默认下载目录（`~/Downloads/Molia`）与「另存为 /
  选目录」都靠 `macos/Runner/*.entitlements`；缺 `network.client` 的表现是搜索 /
  播放静默失败。自定义保存目录在进程重启后可能失去沙盒授权（未做 security-scoped
  bookmark），默认下载目录不受影响（见 `docs/pitfalls.md` #89）。
- **托盘 = 菜单栏图标**：关闭窗口默认隐藏到菜单栏（`设置 › 桌面` 可改成直接
  退出）；点 Dock 图标会经窗口通道恢复窗口。
- **更新走手动**：macOS 没有应用内安装，发布产物是 `-unsigned.zip`；本地调试用
  `flutter run -d macos`，不需要签名证书。
- **iOS 最低版本见 `AGENTS.md`「工具链」**：Xcode 工程的
  `IPHONEOS_DEPLOYMENT_TARGET` 已同步；真机 / 模拟器需同版本以上。

## Linux 桌面运行要求

以下命令按发行版二选一（Arch 用 `pacman`，Debian/Ubuntu 用 `apt`）：

- 本地播放需要 `libmpv`：`sudo pacman -S --needed mpv` / `sudo apt install libmpv2`。
- **桌面托盘（Linux/Windows）需要 X11 / Xi 开发文件**参与构建（nativeapi 的
  build hook 经 pkg-config 链接 `gtk+-3.0 x11 xi`；Arch 随 `libx11` / `libxi`
  提供，Debian/Ubuntu 需 `sudo apt install libx11-dev libxi-dev`）。运行期依赖
  这些系统库的常规共享版本（任何桌面都有）；无 StatusNotifier 宿主时图标不显示
  （GNOME 需 AppIndicator 扩展），应用自动降级、不影响其余功能。
- **中文字体需要系统安装**（App 不内置 CJK 字体，保持包体精简）：
  `sudo pacman -S --needed wqy-microhei` / `sudo apt install fonts-wqy-microhei`
  （最小 1.7MB），或 `noto-fonts-cjk` / `fonts-noto-cjk`（质量最好但约 189MB）；
  否则中文界面显示为方块。
- 本地数据库（最近播放 / 资料库 / 听歌统计）走 drift：原生 SQLite 由
  `sqlite3` 的 Dart build hooks 提供（`flutter test` / 构建时自动生成，无需
  `sqlite3_flutter_libs`）；库文件 `molia_database_v2.sqlite` 在应用支持目录
  （Windows `%LOCALAPPDATA%\top.stillmisty\molia`，
  Linux `~/.local/share/top.stillmisty.molia`）。旧 `molia_database.sqlite` 与旧
  Roaming 目录保留在原处但不读、不迁移。`schemaVersion = 6` 是包含当前全部表的
  fresh 基线（无增量迁移链；版本不一致的旧库会按当前基线重建），
  表结构见 `docs/architecture.md` §3，生成与校验流程见 ADR-0005。
- **集成测试默认 headless**：`dart run tool/agent/cli.dart test linux` 无条件套 `xvfb-run -a`
  （并强制 `GDK_BACKEND=x11`、去掉 `WAYLAND_DISPLAY`——只改 DISPLAY 挡不住 GTK 走 WSLg
  Wayland，窗口照样弹）；要肉眼观察加 `--window`。命令默认后台跑（打印日志 / 状态文件后
  返回），要等退出码加 `--wait`。等价裸命令
  `flutter test integration_test/... -d linux` 必须有 DISPLAY（官方要求，无显示时 App 起不来）；
  缺 `xvfb-run` 时 `sudo pacman -S xorg-server-xvfb` / `sudo apt install xvfb`。

## WSL 桌面（Linux 应用）

- **后台运行**：Linux 桌面默认用 `tool/agent/app.sh run -d linux`。脚本用
  `setsid nohup` + pid-file 起 `flutter run`，等就绪后返回；`reload` / `restart` /
  `stop` 按记录设备操作，不占前台会话。没有图形显示时显式加 `--headless`（Xvfb），
  脚本不隐式猜测显示。不要直接前台 `flutter run`。
- **首帧烟测**：`dart run tool/agent/cli.dart smoke linux` 会清掉旧实例，在 Xvfb + 软件 GL 下启动
  真实 `main()` / provider tree，等日志出现 `molia.startup: 首帧`；首帧前的
  `Unhandled Exception` 直接判失败。`flutter test` / 集成测试都不走 `main()`，
  启动期崩溃只有这个烟测能兜住。
- **黑屏先看日志**：窗口黑屏不等于 GPU 问题。先 `tool/agent/app.sh log` 查
  `molia.startup: 首帧` 和 `Unhandled Exception`。典型原因是启动期异常（资源
  加载 / 数据库打开 / 状态对象晚绑定），日志里的第一条异常比画面本身更可信。
- **截图**：`tool/agent/shot.sh` 目前只支持 Android。Linux 需要时用 Xvfb 跑应用，
  再由 `xdotool getwindowgeometry --shell` 取窗口几何，`ffmpeg -f x11grab
  -video_size WxH -i "$DISPLAY+$X,$Y" -frames:v 1 shot.png` 截取；不要在仓库里
  新增 Windows PowerShell 截图脚本。
- **停止应用**：只用 `tool/agent/app.sh stop`。不要 `pkill -f <路径>`，它会把
  调用它的 shell 一起匹配掉。

## WSL 安卓调试（模拟器 / 热重载 / 截图）

Android 侧调试全部在 WSL 内完成（KVM 原生模拟器，不依赖 Windows / Android Studio）：

```bash
tool/agent/setup.sh        # 一次性：装 emulator + API 37 镜像 + 建 AVD（幂等）
dart run tool/agent/cli.dart emu start   # 启动模拟器（默认 headless，阻塞到 boot 完成；--window 经 WSLg 显示）
tool/agent/app.sh run      # 后台 flutter run（默认 Android 模拟器；首次需 Gradle 构建）
tool/agent/app.sh run -d linux   # Linux 桌面热重载（免模拟器；无显示加 --headless 走 Xvfb）
tool/agent/app.sh reload   # 热重载；restart = 热重启（无 TTY 走 --pid-file + SIGUSR1/2）
tool/agent/app.sh status   # pid / 设备 / VM Service / 日志路径
tool/agent/shot.sh [name]  # 截图 → ${TMPDIR:-/tmp}/molia-agent/shots/*.png（供 agent 直接读图）
tool/agent/ui.sh layout|tap|swipe|text|key|launch|force-stop
tool/agent/seed.sh android favorites|covers|history|session|lang|mock-source|status|clear|restore
                           # 数据注入：收藏 / 最近播放 / 恢复会话 / mock 音源（见下）
dart run tool/agent/cli.dart test android # 集成测试（官方 flutter test 路径；自动构建/安装 debug APK，跑完卸载）
dart run tool/agent/cli.dart car probe   # Android Auto 探针：force-stop 后由 MediaBrowser 冷启动并浏览四个根
dart run tool/agent/cli.dart emu stop     # 停止模拟器（app.sh stop 只停 flutter run）
```

- `app.sh` 把运行设备记入 `${TMPDIR:-/tmp}/molia-agent/flutter-run.device`，`reload`/`stop`/`status`
  均按它操作：`-d linux` 起的桌面会话不会误发给 adb，反之亦然。
- `emu start` 直接启动 emulator 二进制（不再经 Android CLI 包装层），headless 默认
  `-gpu swiftshader_indirect`；需要其它渲染器用 `emu start --gpu <mode>`。启动日志在
  `${RUN_DIR}/emu-*.log`，5 分钟未 boot 会带着日志路径失败。
- 模拟器默认 16 KB 页（`google_apis_ps16k` 镜像，`dart run tool/agent/cli.dart emu status`
  会打印页大小）；回 4 KB 需另建 AVD
  （`-k "system-images;android-37.0;google_apis;x86_64"`）并
  `AVD_NAME=... dart run tool/agent/cli.dart emu start`。应用最低支持版本与
  targetSdk 见 `AGENTS.md`「工具链」；默认镜像取当前 targetSdk（覆盖局域网权限等
  行为），验最低版本时另建对应 API 的 AVD 并
  `AVD_NAME=... dart run tool/agent/cli.dart emu start`。
- 日志 / 截图 / pid 统一放在 `${TMPDIR:-/tmp}/molia-agent`（默认 `/tmp/molia-agent`，
  可用 `RUN_DIR` 覆盖；临时目录，重启可清）；集成测试日志为
  `it-<platform>-<时间戳>.log`，同批次的 `.status` 在跑完时写入退出码（`starting` 表示
  还没结束）；失败时脚本把日志尾部 40 行写进日志与终端（后台跑时只看日志文件）。
  Linux 集成测试默认跑在 Xvfb 虚拟显示上（`dart run tool/agent/cli.dart test linux --window`
  才上真实显示，WSLg 下会弹窗）。
- Flutter semantics 节点可能不完整：视觉定位用 `shot.sh --annotate` 生成带编号标注的截图，
  再用 `ui.sh resolve 截图.png "#3"` 解析为 `tap X Y`。
- 输入文本前确保输入框已聚焦（`ui.sh text` 把空格转成 `%s`）。

### 数据注入（seed.sh）

`tool/agent/seed.sh <android|linux> <command>` 把「手工造数据」固化成可复用脚本
（bash + python3 + adb；写入前自动备份到 `${TMPDIR:-/tmp}/molia-agent/seed-backup/latest`）：

```bash
tool/agent/seed.sh android favorites 3   # 注入 __favorites__ + 3 首固定样例（含超长标题）
tool/agent/seed.sh android covers 30     # 注入带 30 张本地 file:// 封面的收藏（内存采样用）
tool/agent/seed.sh android history 5     # 注入最近播放 5 条
tool/agent/seed.sh android session       # 写恢复会话（3 首 mock 曲目 / 下标 1 / 进度 20s）
tool/agent/seed.sh android mock-source   # 生成 mock LX 脚本 + WAV，起宿主机 http 服务并激活音源
tool/agent/seed.sh android mock-source --fault slow   # 弱网夹具：--fault retry / slow / expire
tool/agent/seed.sh android lang zh       # 切换应用语言（截图对照用；system = 跟随系统）
tool/agent/seed.sh android status        # 三份数据的位置与摘要
tool/agent/seed.sh android clear         # 清掉注入的收藏/历史/会话
tool/agent/seed.sh android restore       # 用最近一次备份还原（第一次注入前的状态）
```

- `mock-source` 的音频 URL 在 Android 上用 `127.0.0.1:<port>` + `adb reverse`
  （模拟器 NAT 的 `10.0.2.2` 在应用进程内实测会连接超时）、Linux 用 `127.0.0.1:<port>`；
  脚本直接写 `lx_sources.json` 并置 activeId（绕开应用内 Import from URL）。
- Android 写入前自动 `force-stop`（SharedPreferences 有内存缓存，运行中写入会被覆盖）；
  Linux 请先退出应用，且会改动 `~/.local/share/top.stillmisty.molia/` 下的真实数据。
- DB 读取会把主库 + `-wal` / `-shm` 一起拉到本地并 checkpoint 成单文件，避免
  release 包的 schema 只在 WAL 里时被读成空库；写回前会先备份第一次注入前的
  有效库，0 表空备份会被替换。`favorites` / `covers` 支持 1000 首量级。
- 数据位置：Android `/data/data/top.stillmisty.molia/files/molia_database_v2.sqlite`、
  `shared_prefs/FlutterSharedPreferences.xml`、`files/lx_sources.json`；
  Linux `~/.local/share/top.stillmisty.molia/`（DB 同处）。
- 新 worktree 首次 Android / 体积构建先跑
  `tool/agent/worktree_prepare.sh <worktree-dir> [branch]`：会补分支、签名
  （优先用户级 `~/.config/molia/android.properties`）与 native assets hooks 缓存
  （受限网络下 sqlite3 下载会卡）。Gradle wrapper 已入库，不需要复制。
- 清构建产物用 `dart run tool/agent/cli.dart clean`，不要直接 `flutter clean`：
  后者会删 `.dart_tool/hooks_runner` 的 native assets 预编译缓存，下次 host /
  桌面构建要重编 cnativeapi、受限网络下还要重下 sqlite3（见 `docs/pitfalls.md` #122）。
- APK 内容明细：`dart run tool/agent/cli.dart size apk [--check] <apk>`；不依赖 `unzip`。
  内存采样：`tool/agent/perf.sh memory android`（先 `adb root`）。

### Android 集成测试

`dart run tool/agent/cli.dart test android` 走官方 `flutter test integration_test/...` 路径（不是截图点按）：

- 不需要先 `flutter build apk`：flutter test 自己构建 debug APK 并安装，跑完默认卸载
  （要保留安装态排查用 `--no-uninstall`）；失败时设备侧异常会被捕获并让退出码非零；
- 引擎导入/搜索/取链/歌词与设置页 UI 全覆盖；**不含真实播放用例**
  （无头环境 libmpv 装载不可靠，见 `docs/pitfalls.md` #33；播放服务由单测与
  真机手动验证覆盖）；
- 默认墙钟超时 30min（首次 Gradle 构建），冷启动慢的机器可 `--timeout` 放宽；
- 等价裸命令：`flutter test integration_test/lx_engine_integration_test.dart -d emulator-5554`。

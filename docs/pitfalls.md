# 已知坑（改代码前务必阅读）

本清单收录本仓库实际踩过、且只读代码不易发现的坑。

> **编号被源码注释直接引用**（如 `ic_notification.xml` / `molia_mark.dart` 中的「见已知坑 18/19」），
> 请勿重排；新增条目追加在末尾。

1. **JS 运行时（QuickJS）原生库必须在 Linux bundle 里**（flutter_js 时代的历史坑，已解决）：
   flutter_js 的上游 Linux CMake 把 bundled libraries 变量命名为
   `flutter_qjs_bundled_libraries`（Flutter 只识别 `flutter_js_bundled_libraries`），
   QuickJS 桥接库不会被打进 bundle，曾需仓库在 `linux/CMakeLists.txt` 显式补装。
   可迁移经验：再遇「上游 CMake 不打包 .so」，先核对其变量名是否为
   `flutter_<包名>_bundled_libraries`。
   现用 quickjs_engine：包内 CMake 会把 `libquickjs_c_bridge_plugin.so` 正确打进 bundle。
   0.1.6 及更早的 Linux 插件头（`linux/include/quickjs_engine/quickjs_engine_plugin.h`）
   漏了 Flutter 官方模板里的 `#ifdef FLUTTER_PLUGIN_IMPL` 导出宏块，
   `FLUTTER_PLUGIN_EXPORT` 未定义 → Linux 直接编译失败（上游 CI 无 Linux 任务，故未暴露）。
   本仓库曾在 `linux/CMakeLists.txt` 末端按官方模板补同一个宏；0.1.7 已修，
   补丁已删除，升级时不要再加回。
2. **引擎不启用内置 fetch**：脚本的网络请求必须统一走 `lx.request` 桥接（安全边界，见 #8）。
   quickjs_engine 的 `getJavascriptRuntime()` 其 `xhr` 默认 true、会装 fetch/XHR，
   所以本引擎不调它，直接建 `QuickJsRuntime2`——`console` / `setTimeout` / `sendMessage`
   由 `JavascriptRuntime.init()` 装好，够用。不要改回 `getJavascriptRuntime()`，
   也不要在 isolate 里再开一条绕过桥接的网络通道。
3. **`material_color_utilities` 被 Flutter SDK 固定为 0.13.0**，不要升级为 0.13.1（版本求解会失败）。
4. **`encrypt` 已移除**：pointycastle 4.x 与其冲突；AES/RSA 统一走 `lx_native_utils.dart`。
5. **maven.google.com 在部分网络不可达**：仓库统一在 `android/build.gradle` 的
   `allprojects` 声明 `google()`；Gradle 的 `google()` 当前指向
   `dl.google.com/dl/android/maven2`。不要在 app 模块再复制一份，也不要改回
   项目级的 `maven.google.com` 仓库。
6. **share_plus 13**：使用 `SharePlus.instance.share(ShareParams(files: ..., text: ...))`，
   `Share.shareXFiles` 已不存在。
7. **（已解决 / 已移除）Web 平台**：项目不再构建 Web（音源引擎依赖 isolates 与原生库，
   播放 / 下载 / 同步也没有 Web 实现）。代码中不要重新引入 `kIsWeb` 分支或条件导入 stub。
8. **音源脚本是不可信代码**：不要在引擎里暴露文件系统/平台通道；网络只走 `lx.request` 桥。
   `currentScriptInfo` 必须原样透传（部分脚本有防篡改校验，校验失败会死循环）。
9. **ELECTRON 脚本兼容性**：脚本可能使用 `atob/btoa/TextEncoder/setTimeout/window/navigator`
   等 shim；扩展能力请加在 `lx_prelude.js` 而不是假设宿主提供。
10. **插件 JVM target 校验**：app 的 Java/Kotlin target 是 27，而部分插件仍是 17/11；
    AGP 9 默认按错误处理，故在 `android/gradle.properties` 保留
    `kotlin.jvm.target.validation.mode=warning`。这是「最新优先」策略下的登记例外，
    不是普通临时补丁：只有在常用插件都跟上 27，或本仓决定把 target 降到 17 时才删除；
    删除前先跑 `flutter build apk --release` 验证。
11. **集成测试挂起保护（仅桌面）**：桌面端 LX 引擎 isolate / 原生平台通道未完全回收时，
    Flutter 测试进程会拒绝退出；`integration_test/lx_engine_integration_test.dart` 的
    `tearDownAll` 有 2s 上报窗口后 `exit(0)` 的看门狗（只在 Linux/Windows 注册），不要删除、
    也不要推广到 Android——Android 走官方 teardown（stopApp/uninstall）能干净退出，注册看门狗
    反而会抢在卸载/回收之前退出进程。
    Android 若遇跑完不退出，是上游 adb teardown 无超时（flutter/flutter#187785 / #187984，
    3.47.6 已修 DDS 路径），先看 `dart run tool/agent/cli.dart test` 的日志尾部再判断
    （命令默认后台跑；日志与 `.status` 在 `$RUN_DIR/it-*.log|.status`）。
    另：Linux 集成测试默认套 `xvfb-run`（脚本无条件处理，WSLg 下也不会弹窗），否则无显示环境
    会报「Error waiting for a debug connection」；要肉眼观察用 `dart run tool/agent/cli.dart test linux --window`。
12. **不内置字体资产**：界面与海报统一使用设备字体，用户可在设置中切换「应用字体」
    （枚举实现见 `lib/services/system_fonts_service*.dart`：Android 解析系统
    `fonts.xml`、iOS/macOS 走平台 `system_fonts` 通道、Linux/Windows 走
    nativeapi `FontManager`（Pango / DirectWrite 系统字体集合，与渲染同源；
    不再调用 `fc-list` 或扫描注册表 / 解析 sfnt 文件）），海报页可
    独立覆盖（`PosterFontStore`）。不要再向 `pubspec.yaml` 的 `fonts:` 或
    `assets/fonts/` 添加字体，保持包体精简。
    未自定义「应用字体」时 Windows 读取系统 UI 字体（nativeapi
    `SystemTypography` 的 `MessageFont` face name，中文系统通常是
    `Microsoft YaHei UI`；失败才回退引擎默认）。
    **不能**把 Flutter ThemeData 的 Windows 默认排版当作系统字体：它硬编码
    Segoe UI（Material Redmond 排版），中文靠 DirectWrite 逐字回退，Flutter
    官方明确不保证回退结果（flutter/flutter#103811），实测可能不是系统 UI
    字体。系统字体缺字时才用 `Segoe UI → Microsoft YaHei UI → Microsoft
    YaHei` 兜底；自定义「应用字体」优先，不追加这条链。其它平台不注入
    （引擎默认已是系统字体）。
    原生渲染面的跟随范围：Android 桌面歌词悬浮窗能跟（`OverlayConfig.fontFamily`
    → `Typeface.create`，解析不到回退系统默认）；通知 / 锁屏媒体歌词由系统
    （media3 / SystemUI）渲染、主屏小组件是 RemoteViews、托盘菜单与窗口标题栏
    归系统（GTK / Win32）——这四个改不了，别当 bug 修。
13. **发布体积**：新增资产前先评估体积；不要内置 CJK 字体（系统字体 + 用户安装）。
    Android 启动图标自 2026-10 起为手绘矢量（`drawable/ic_launcher_foreground.xml`，
    维护方式见 `icons_launcher.yaml` 头注释），该工具现在只生成 iOS 与 Windows 图标
    （Windows 的 `app_icon.ico` 同时是 exe/任务栏/安装器/快捷方式图标，不要手改）；
    `minSdk=35` 下传统 mipmap 密度图无意义，已全部移除，不要用工具再生成。
14. **省流模式的网络检测**：Android 8+ 后台不广播网络变化，`_MyThemedAppState` 在
    `resumed` 时调 `DataSaverService.refreshConnectivity()`，不要删除；
    检测失败时保守按「未生效」处理（`detectionAvailable=false`）。
15. **`--no-pub` 会跳过插件注册文件再生成**：`flutter build ... --no-pub` 不重写
    `android/app/src/main/java/io/flutter/plugins/GeneratedPluginRegistrant.java`。
    若该文件缺失，构建**不会报错**但产物没有插件注册（R8 会把插件类全部裁掉，
    表现为通知/播放等原生插件全失效；若文件来自 debug/集成测试还会残留
    `integration_test` 引用，导致 release 编译失败。发布构建不要加 `--no-pub`，
    它只适合本地快速迭代。
16. **桌面歌词悬浮窗**：`SYSTEM_ALERT_WINDOW` 是特殊权限（需用户去系统设置授权），
    窗口类型 `TYPE_APPLICATION_OVERLAY`；`MainActivity.onResume` 复查并收窗的逻辑
    不要删除。`LyricsChannel` 同名通道只能有一个方法调用处理器（原生事件单点分发），
    新增原生事件必须走 `LyricsChannel.events`，不要再次 `setMethodCallHandler`。
17. **歌词展示策略全在 Dart**：行定位 / 偏移 / 翻译拼装 / 暂停与无歌词回退 / 元数据
    格式 / 蓝牙门控都在 `LyricsDisplayProvider` 与输出映射层完成，原生只渲染与上报
    交互；新增输出实现 `LyricsOutput` 接口即可（桌面平台输出等 Flutter windowing
    进入 stable 后再接，见 `docs/lyrics_display.md` §9）。
18. **通知 small icon 必须指向真实存在的 drawable**：Android 通知不支持自适应图标
    （`mipmap/launcher_icon`），资源 ID=0 时 `NotificationManager` 抛
    「Invalid notification (no valid small icon)」**直接崩溃进程**。
    下载通知在 `DownloadNotifications.kt` 显式引用 `drawable/ic_notification`
    （品牌矢量 + 16% inset）；系统媒体会话（Media3 / `flutter_media_session`）
    的 small icon 由插件内部提供，不依赖本仓库资源。
    换启动图标时同步维护 `ic_notification`。
19. **Impeller 下不要用 `Image.color` 着色**：GLES 后端（模拟器/部分真机）会给图片
    绘制矩形的四条边加 1px 半透明色线（Skia 无此问题，属引擎边缘采样伪影）。
    品牌图标统一走 `ColorFiltered` + `BlendMode.srcIn` 着色（见 `molia_mark.dart` /
    `shell_bar.dart` 顶栏标志），新增图标位照此实现。
20. **`M3EListRowSurface` 的圆角无视传入值**：`M3EListItemTheme.radiusFor` 在 hover/press/
    focus/选中时一律返回 `BorderRadius.circular(selectedRadius)`（16dp）、忽略调用方传入的
    静止圆角，且以 `animationDuration: Duration.zero` 瞬间切换——方角行一 hover 就突兀地
    跳成圆角卡片（规范值是 hover 12dp，且应有 shape morph）。`TrackRow` 因此改用底层
    `M3ECard` 自绘表面（静止内 4dp/首末外侧 16dp、hover 12dp、press/选中 16dp，弹簧 morph），
    不要改回 `M3EListItem` / `M3EListRowSurface`。
21. **motor 弹簧的 `isAnimating` 有容差拖尾**：`SingleMotionController` 在视觉落定后
    仍会 `isAnimating == true` 约 0.3-0.4s（距离/速度双容差），直接拿它当「过渡进行中」
    会踩两类坑：新切歌动画被「续走」分支饿死（进度≈1 时 animateTo(1) 一步到位）、
    新手势/新动画被挡在门外。要按**进度阈值**判定（如 `isAnimating && value < 0.99`，
    见 `lib/widgets/player_cover_deck/deck_controller.dart::_coverSwapMidFlight`）。
    motor 2.x 的落定状态改按**运动方向**给：directional converter（`double` 的
    `SingleMotionConverter`）向上落到 `completed`、向下落到 `dismissed`，不再只看
    「目标值是否等于 `initialValue`」；非 directional（`Offset` / `Size` / `Color` 等）
    仍以 `completed` 落定，只有精确回到 initial 才是 `dismissed`。用状态回调时按
    `!status.isAnimating` 或 `MotionFuture` 判定，别把 `completed` 当唯一落定值。
    `animateTo` 的 `withVelocity` 单位是**值域/秒**，手势速度要按进度换算
    （如 `-pxVelocity / range`）。2.x 默认开启速度追踪：手动 `value = ...`（拖拽预览
    等）会被采样，并在下一次未显式传 `withVelocity` 的 `animateTo` 中续用；要从静止
    起跑传 `withVelocity: 0`，或给控制器 `velocityTracking: const VelocityTracking.off()`。
    另外 2.x 的 `stop(canceled: false)` 不再取消 pending future（落定后才完成）。
22. **弹层内容里再套 `Navigator` 会遮蔽 M3E 的滚动联动**：M3E 底部弹层把
    `M3EBottomSheetScrollController` 经 `PrimaryScrollController` 下发给内容，靠它实现
    「列表滑到顶再下滑 = 收缩/关闭」。而 Flutter 的 `ModalRoute` 会给每条路由装一个
    自己的 `PrimaryScrollController`（`widgets/routes.dart`），路由内的滚动视图因此
    挂到路由控制器上——弹层再也收不到拖拽（只有 48dp 拖拽把手能动）。
    设置弹层（首屏套了一层内部 `Navigator`）踩的正是这个坑：显式把
    `M3EBottomSheet.scrollControllerOf(context)`（在内部 Navigator 之上取）传给首屏
    滚动视图即可；子页保持自管控制器（与「子页打开时 guard 挡下关闭」语义一致）。
23. **M3E carousel 的文字必须走原生槽位**：`M3ECarouselItem.image` 的内容按「最大槽位
    尺寸布局 + 按当前槽位裁剪」，把封面 + 歌名/歌手/理由整块塞进 `image` 时，非首卡会
    把底部文字裁掉（首卡正常、其余卡只剩半张封面）。文字一律用 `title` / `subtitle`
    （`applyDynamicTextContentTransform: false` 常显），需要压暗用
    `M3ECarouselScrim.gradient()`。
24. **Android 集成测试里 `tester.drag` 不产生滚动**：live binding 下（模拟器/真机）
    `drag` 的位移不进 `ScrollPosition`（实测 `pixels` 恒为 0），而 `fling` 正常。因此
    `tester.scrollUntilVisible`（内部逐次 drag，50 次后抛 `Bad state: No element`）在
    Android 上必挂；桌面因窗口宽、卡片不换行、目标常在已构建范围内而不暴露。
    集成测试滚动一律走 `integration_test/lx_engine_integration_test.dart` 的 `scrollTo`
    助手（fling 版）或 `ensureVisible`，不要用 `scrollUntilVisible`。
25. **M3E 分段按钮与下拉菜单的三个暗坑**（设置页行组件已收口）：
    `M3ESegmentedButton` 内部是 `Stack + Positioned.fill + Row(mainAxisSize.min)`，
    放松约束的父级（`Align` / `Row` 尾位）会塌成零宽并溢出，必须给显式/紧约束宽度
    （用 `SettingsChoiceRow`）。
    `M3EDropdownMenu` 单选必须设 `fieldStyle.hintText`，否则未选中时显示包内英文兜底
    `Select`（设置页已用 `SettingsSelectRow` 的统一单选弹层替代下拉行；其它表单若
    直接用 `M3EDropdownMenu` 仍须填 `hintText`）。
    它的弹层宽度固定等于字段宽度（包内 `SizedBox(width: renderBox.size.width)`），
    item 还默认给右侧打勾预留 24dp；窄屏上长渠道名会只剩「前两个字 + 省略号」。
    要完整名称：字段宽按最长名实测、item 不预留槽（选中行才显示勾），或换
    M3EMenu / 底部弹层；只改 itemBuilder 不够。
26. **新 worktree 的 Android 构建先对齐前置条件**：Gradle wrapper 已入库，不需要复制；
    需要处理的是 `android/key.properties`、`*.jks` 与 `.dart_tool/hooks_runner/`。
    新 worktree 里先跑 `tool/agent/worktree_prepare.sh <worktree-dir> [branch]`：
    优先使用用户级 `~/.config/molia/android.properties`（`storeFile` 写绝对路径），
    没有时才从源工作区复制签名文件，并补 sqlite3/cnativeapi 的 native assets hooks 缓存；
    另外它会把 OpenCode `worktree_create` 的 detached HEAD 切到分支。旧 Gradle（9.3.1）
    配 JDK 27 会因 class file 71 直接失败；当前 wrapper 组合已验证可用。
27. **16 KB 页对齐是发布硬条件，而且属于「依赖带进来的属性」**：Android 15+ 的 16 KB
    内核设备要求 64 位 .so 的 ELF 段按 16 KB 对齐（Google Play 自 2027-02 起强制）。
    构建侧已满足（AGP ≥ 8.5.1 管 zip 页对齐、NDK r28+ 默认 16 KB 段对齐），但本项目没有
    自己的 native 代码，对齐完全由依赖决定（quickjs_engine 的 QuickJS-NG 由本仓库 NDK
    从源码编译、shared_preferences 带的 androidx.datastore、sqlite3 经 Dart hooks
    打的 libsqlite3 等；`libquickjs_c_bridge_plugin.so` 与 libsqlite3 均已实测 LOAD 段
    Align=0x4000），升级后可能被换回 4 KB 库。
    本地默认模拟器就是 16 KB 页，集成测试（`dart run tool/agent/cli.dart test android`）会当场暴露
    加载失败；必要时用官方 `check_elf_alignment.sh` 或 `zipalign -c -P 16 <apk>` 复查。
28. **Android 打包不要剔除本地库的 `libsqlite3.so`**：drift 在所有平台都使用
    `sqlite3` 经 Dart hooks 打进 APK 的 `libsqlite3.so`；`android/app/build.gradle`
    的 `packaging.jniLibs.excludes` 曾按 sqflite 时代的口径（Android 走系统 SQLite）
    剔除它，后果是运行期 `dlopen("libsqlite3.so")` 失败、开库直接抛错
    （`Invalid argument(s): Couldn't resolve native function ...`）。新增 native asset
    的剔除规则前先确认运行期确实不需要它。
29. **`flutter test` 里实例化 quickjs_engine 需要可加载的原生库**：单测运行在 Dart VM，
    没有打包好的插件库；`FLUTTER_TEST=true` 时包先读环境变量 `LIBQUICKJSC_TEST_PATH`，
    再找 `packages/quickjs_engine/native/build/` 等候选路径，全部失败则退回系统库名
    `libquickjs_c_bridge_plugin.so`（Linux 应用模式另读 `LIBQUICKJSC_PATH`）。
    本仓库单测只 import 引擎抽象类型、不实例化（用例用 `_FakeLxEngine`），不受影响；
    集成测试先构建应用，bundle 内原生库自然可用。若未来单测要真跑引擎，先构建一次
    （如 `flutter build linux --debug`）再以
    `LIBQUICKJSC_TEST_PATH=<abs>/libquickjs_c_bridge_plugin.so flutter test ...` 运行。
30. **桌面原生能力只在桌面 IO 实现里碰 nativeapi**：
    `nativeapi` / `nativeapi_flutter` 的 Dart 代码 import `dart:io` / `dart:ffi`，
    散布进 UI 会把平台实现拖进其它平台的构建/测试；统一经 `window_chrome.dart`
    / `global_hotkeys.dart` / `save_as.dart` / `system_fonts_service.dart` 收口
    （原生包只允许出现在 `app_tray_io` / `display_areas_io` /
    `single_instance_io` / `taskbar_thumb_bar_io` / `window_chrome_io` /
    `global_hotkeys_io` / `save_as_io` / `system_fonts_service_io` 这些桌面 IO
    实现里，见 `test/architecture/architecture_guards_test.dart`）。
    全局热键的 Wayland 门户身份来自 GTK
    `application-id`（`linux/runner/my_application.cc`），必须与安装的
    `.desktop` 文件名一致；不要在 Dart 侧另写一套应用 id。
    `TitleBarStyle.hidden` 之后系统标题栏与系统按钮都不复存在，窗口拖动只能靠
    UI 侧的 `WindowDragArea`（已包在壳层顶栏外层）——不要在别处再隐藏标题栏，
    也不要把顶栏的拖动区摘掉，否则窗口再也拖不动。
    另：`flutter test` 在 Linux / macOS 本地跑时 `WindowChrome.isSupported` 为 true 属预期
    （单测里顶栏只在 `usesCustomTitleBar` 为 true 的 Linux / Windows 构建出三个
    窗口按钮，按钮本身不发起原生调用；macOS 保留原生红绿灯）；除
    `ensureInitialized()`（仅 `main()` 与集成测试调用）外，任何构建期/测试期路径
    都不得调用窗口原生 API，否则在无桌面窗口 / 无原生库的测试环境会抛错。
31. **Linux 无系统钥匙串不再阻断启动（2026-11-14 起凭据走本机数据库）**：
    历史回归：WSLg / 容器 / 无 keyring 的桌面没有 `org.freedesktop.secrets`，
    `flutter_secure_storage` 的原生 libsecret 会抛 C++ 异常并直接终止进程
    （Dart try/catch 兜不住），表现为窗口已显示但没有首帧。
    现在所有凭证统一存本机凭据库 `molia_credentials_v1.sqlite`（明文 SQLite，
    见 ADR-0016 修订），不再依赖系统钥匙串；`SettingsSecretStore.read` 仍把
    读取失败降级为「未设置」，可选子系统的故障不能阻断启动。代价是凭据明文
    落盘；写入 / 删除失败仍抛给用户主动操作。旧钥匙串凭据不自动迁移，升级后
    需要重新登录 / 填写 Key / 设置同步口令。
32. **`build/linux/x64/debug/bundle` 可能是 `flutter test` 的产物，不是应用**：
    跑过 `flutter test integration_test/... -d linux` 之后，该目录里的可执行文件
    入口是测试 listener（VM Service `rootLib` 是 `flutter_test_listener.dart`），
    单独运行它不执行应用 `main()`——不渲染、窗口不出现，容易误判成「桌面端坏了」。
    手工验证桌面端用 `flutter run -d linux` 或先 `flutter build linux --debug`
    再跑 bundle（`dart run tool/agent/cli.dart test linux` 会自行重建，不影响它）。

33. **桌面集成测试不再包含真实播放用例**：无头环境（Xvfb / CI runner）下
    media_kit/libmpv 偶发卡在 `playTracks` 装载，且 `Future.timeout` 无法打断
    （Dart isolate 被原生调用阻塞），会把整轮 CI / agent 测试吊死；失败后的
    teardown 还会在 `_engine.dispose()` 上二次挂起。`integration_test/
    lx_engine_integration_test.dart` 已删除播放与缓存写入用例，只保留引擎 /
    设置页 / 窗口 / 托盘 / 下载目录链路。播放服务由
    `test/playback/` 的单测与真机手动验证覆盖；若将来要恢复：
    - mock 音频时长留足（曾用 30s），慢 runner 上起播本身就要几秒；
    - Android/iOS 音频依赖模拟器设备，播放用例只能桌面跑；
    - 无头 runner 要给 libmpv 一个「按实时速率消费」的虚拟音频输出：
      PulseAudio + null sink（`pulseaudio -D --exit-idle-time=-1 --disable-shm`
      → `pactl load-module module-null-sink` → `pactl set-default-sink`，并
      export `XDG_RUNTIME_DIR`），否则 libmpv 打不开输出或不节流，症状都是
      「播放瞬间结束」→ 断言拿到下一首或「播放未开始」；
    - 装载与 teardown 都要有不可绕过的上限（或放到隔离进程/真机 job）。
34. **release 的 `shrinkResources` 会删掉「字符串引用」的资源，媒体通知直接不出现**：
    release 开了 `minifyEnabled + shrinkResources`，AAPT 只按静态引用判定资源存活；
    `ic_notification`（下载通知按字符串配置）与 `audio_service_*` 播放顺序图标
    （`flutter_media_session` 运行时 `getIdentifier`）在代码里看不到引用，发布包里
    会被整个删掉。后果不是「图标退化成默认」而是**通知完全发不出来**：
    Media3 / NotificationCompat 构建动作时 icon id=0 直接抛
    `IllegalArgumentException` → 通知构建中止、媒体会话状态停更——真机表现为
    通知栏没有播放卡片，而 debug 包（不压缩资源）一切正常，极易误判成 ROM
    （如 ColorOS）问题。修复：`android/app/src/main/res/raw/keep.xml` 用
    `tools:keep` 保留 `@drawable/ic_notification,@drawable/audio_service_*`；
    `release.yml` 加了产物校验。
    今后新增任何「字符串引用」的资源（自定义动作图标等）都要同步进 keep.xml。
35. **托盘对象必须长期持有（nativeapi finalizer），且 Linux 必须显式设置菜单触发方式**：
    nativeapi 的 `TrayIcon` / `Menu` / `MenuItem` / `Image` 都挂 finalizer，
    对象被 GC 时会释放原生句柄——托盘图标或菜单会从系统里
    「无声消失」（不是崩溃）。所有创建出来的对象都要持有到 `dispose()`
    （`AppTray` 用静态字段 + `_itemListeners` 列表），不要只留局部变量。
    另一条同源事实：Linux 上必须
    `setContextMenuTrigger(ContextMenuTrigger.rightClicked)`——nativeapi 默认是
    `none`，此时 SNI 的菜单路径为 `/NO_DBUSMENU`，面板**完全没有菜单**
    （不是点不出来）。最后：Linux 图标是 StatusNotifierItem，需要有宿主
    （KDE / GNOME + AppIndicator 扩展）；无宿主的 Xvfb / WSLg 环境里图标不出现
    属预期，`AppTray` 会静默降级（只记日志），不要据此判定托盘实现坏了；
    组合根的关闭策略经 `AppTray.detectHost()` 判定宿主，无宿主时自动退回
    「关闭即退出」，不会把窗口藏成没有找回入口的状态。
36. **Android 17（API 37）局域网默认阻断，且「手动填 IP」救不了权限**：
    `targetSdk 37` 起访问局域网（UDP 单播·组播·广播的收发、对局域网地址的
    TCP 连接）需要运行时权限 `ACCESS_LOCAL_NETWORK`，未授予时 Dart socket
    直接抛 `SocketException`，而且**网关级阻断**——手动填对端 IP:端口同样失败。
    因此：权限被拒时只能引导授权（Android 自有 `top.stillmisty.molia/local_network`
    通道）或改用 WebDAV；「手动对端地址」只解决发现失败（AP 隔离 / 多网段 /
    防火墙 / VPN）。
    manifest 已声明该权限；LAN 传输启动前经 `LocalNetworkPermission` 过门，
    但**权限窗只在用户打开局域网开关 / 点「去授权」时申请**（启动与每轮同步
    只 `refresh()` 查状态，冷启动不弹窗）。被拒时开关回到关闭，底栏 +
    开关下常驻警告行（桌面歌词同款）引导再次授权或去系统设置；授权后自动
    启动传输并重扫附近设备。传输不可用时状态仍记为 `permission_denied`，
    不再出现「开关打开但什么都没在跑」。Android 16 上该限制是 opt-in，
    所以「模拟器/老系统能跑」不能作为验收证据。
37. **iOS 的广播发现需要单独向 Apple 申请的 multicast entitlement**：
    `com.apple.developer.networking.multicast` 覆盖「发送 / 接收 IP 组播与广播」，
    必须申请获批（Multicast Networking Entitlement Request）；`Info.plist` 的
    `NSLocalNetworkUsageDescription` 只负责隐私提示，不解决广播权限。
    未获批 / 未接线时的正确姿态是**降级**（手动对端地址 / WebDAV），不是崩或死等。
    另：**模拟器不需要该 entitlement，真机才需要**——模拟器上的广播「看起来正常」
    不能作为验收证据；entitlements 文件与启用步骤见 `ios/Runner/Runner.entitlements`
    注释（获批前不要把 `CODE_SIGN_ENTITLEMENTS` 接上去，会让签名失败）。
38. **Linux 桌面集成是打包资产，不是运行期代码**：`.desktop` 与 hicolor 图标在
    `linux/packaging/`（`release.yml` 的 linux job 拷进 tarball，用户解压后跑
    `install.sh` 装到 `~/.local/share`）。`.desktop` 文件名必须与
    `linux/CMakeLists.txt` 的 `APPLICATION_ID` 一致（Wayland 靠 app_id ↔ 文件名
    匹配 dock 图标），`Icon=` 必须与 hicolor 文件名一致；不要手改那批 PNG，
    再生成命令见 `linux/packaging/README.md`；X11 的运行期窗口图标走
    `assets/icons/app_icon.png`（`WindowChrome` 调 nativeapi 的
    `Application.setIcon`，与 hicolor 集合同源），Wayland 下该调用无效也不报错。
    契约由
    `test/tool/tool_test.dart` 守住。

39. **桌面歌词位置样本不能按到达时刻重设基准**：位置样本经 Dart（≤4Hz）→ 通道 →
    原生主线程到达，投递延迟随宿主负载波动；旧实现每次采样都 `base = 样本;
    baseTime = now`，把这段抖动 1:1 变成可见回跳（忽快忽慢）。现在由
    `LyricClock` 承担时基：先按 `positionAtEpochMs`（Dart 侧「该位置生效的墙上
    时刻」，两端同设备壁钟相减即延迟，夹取上限防时钟调整）外推，再按相位误差
    分档收敛（≤100ms 10% / 100–300ms 20% / >300ms 落位）。两条不要改回去：
    ① 时基必须由宿主 `LyricsOverlayView` 持有（切行重建 `CurrentLineView` 不重锚）；
    ② 暂停 / seek / 换曲才允许硬落位；③ 暂停时**不做**延迟补偿（位置不推进，
    外推会把暂停样本凭空推后一个传输延迟，实测 188ms）。诊断：
    `adb shell setprop log.tag.MoliaLyrics DEBUG`（默认级别静默）后看
    `err=/transit=/snap=/frames=` 打点（`frames=0` 说明帧循环没跑）。
40. **不要只为单个运行时权限引入 `permission_handler`**：它的 Windows 实现
    （`permission_handler_windows`）在插件注册时就创建 `Geolocator` 并订阅
    `PositionChanged`（回调为空），Windows 因此把整个进程标记为「正在使用位置」——
    即使应用从未申请位置权限（上游 #1394，修复 PR #1568 长期未合并）。Molia 只用它
    申请 Android 17 的 `ACCESS_LOCAL_NETWORK`，现已改为自有通道
    （`android/.../sync/LocalNetworkPermissionChannelHandler.kt`）。依赖移除后，
    `windows/CMakeLists.txt` 里为 `permission_handler_windows` 加的 MSVC
    `/await` 消音宏（`_SILENCE_EXPERIMENTAL_COROUTINE_DEPRECATION_WARNINGS`）
    也一并删除。若将来重新引入权限库，必须先在 Windows 上确认定位指示器不再常驻。
41. **桌面窗口「先建不显」与 nativeapi 单实例是配套的，动其中一条要看另一条**：
    `WindowChrome.ensureInitialized()` 只建窗（隐藏标题栏 + 恢复几何）不 `show`，
    窗口由 `main()` 的首帧回调 `WindowChrome.show()` 亮出（runApp 前的装配有几百 ms，
    先显示会让用户盯空白窗），并挂 5s 超时兜底（装配异常时窗口也一定出现）。
    Windows 上隐藏标题栏与恢复几何实际推迟到首帧后 `show()` 里 cloak 期间应用
    （原因与顺序见 #65）。
    单实例只剩一层：`SingleInstance` 先装 nativeapi
    `ApplicationSecondInstanceEvent` 监听，再调
    `Application.requestSingleInstanceLock('top.stillmisty.molia')`。锁被拒绝即
    secondary，请主实例走 `WindowChrome.show()`（与托盘恢复 / Dock 重开同一条路径），
    不能直接显示原生窗口：托盘休眠期间界面是占位树，原生直接显示是一扇空窗。
    - **不要恢复 runner 快速路径**：Windows 命名 mutex / 隐藏宿主窗口、Linux
      GApplication 唯一激活都已经删除；第二进程会先启动 Flutter 引擎，再由 Dart
      退出。窗口在首帧前保持隐藏，所以看不到闪窗。
    - **debug 构建不启用单实例**：上游 nativeapi 0.6.3 的 hot restart 缺陷
      （libnativeapi/nativeapi#76）未修前，debug 跳过并记一次日志；profile / release
      才启用。不要为了「测试方便」把 debug 强制打开后忘记恢复。
    - **锁返回 false 无法区分占用与失败**：nativeapi 0.6.3 的 bool 返回值没有错误码，
      「已有实例」和「锁路径创建失败」都返回 false，Dart 层一律按 secondary 退出；
      只有后端不支持 / 监听安装失败 / 调用本身抛异常才按 primary 继续。不要写成
      「锁不可用会按 primary 继续」——那是上游 API 尚不支持的行为。
      `SingleInstancePolicy.supported` 仍与 `WindowChrome.isSupported` 同一平台面，
      Android / iOS 不拦第二实例。
    - **Windows 是每会话锁**：nativeapi 用 `Local\` 命名 mutex + 命名管道，同一用户
      的两个桌面会话可以各跑一个实例。这是有意接受的代价，不要改回 `Global\` 或
      重新引入文件锁。
    - **旧 beta 不兼容**：不再读写 `single_instance.lock` / `single_instance.json`，
      新旧版本同时运行不会互相阻止。下一个 beta 的发布说明必须警告用户先关闭旧
      版本；这不是 bug，也不要补兼容锁。
    - **Linux 失去 startup token**：runner 恒为 `G_APPLICATION_NON_UNIQUE`，
      第二启动不再经 D-Bus 唯一激活抢焦点；由 `WindowChrome.show()` 恢复窗口。
    开发 / 测试实例用 `MOLIA_SINGLE_INSTANCE_DISABLED=1` 放行
    （`tool/agent/_common.sh` 已默认导出）；runner 不再读这个变量。
    `release()` 幂等（移除监听 + 释放锁），正常退出不需要调用。

42. **窗口几何记忆里「最大化」与「几何」必须分开读写**：最大化期间
    `getBounds()` 返回的是最大化矩形，写进 bounds 会丢掉还原尺寸，所以保存路径在
    最大化态只写 `window_maximized` 标记、不写几何；相应地恢复路径也不能
    「几何缺失就整体跳过」——「首次启动就最大化 → 退出」这类会话只有标记可读，
    跳过就等于最大化状态永远恢复不了（`WindowBoundsStore.loadMaximized()` 独立读取）。
43. **桌面歌词滚动组的 `translationX` 符号与行宽**：滚动组（当前行 + 翻译 / 罗马音）强制
    `Gravity.START`，对齐与横滚都在 `applyGroupScroll` 里用位移实现——`translationX`
    正 = 内容右移，与 `scrollX`（正 = 内容左移）相反。符号写反时：居中 / 右对齐把整行
    推到屏幕左外（首字被裁，短句如「我接着写」4 字会整句消失），长行滚动方向也反过来
    （越唱越往右、行尾永远露不出来）。未超宽时对齐取正位移、超宽后由 0 递减到 −溢出，
    两者共用 `x = alignedShift - scroll`；改动前先读 `docs/lyrics_display.md` §4 FR-3
    的符号约定。**行视图宽度必须取文本宽**（`scrollingRowWidth`，不是 `MATCH_PARENT`）：
    位移是「行视图连自己的裁切边界一起走」，行视图只有视口宽时，移出视口的部分是
    行视图自身边界裁掉的——行尾永远露不出来（表现为「长歌词滚动被截断」）；视口裁切
    由 `contentHolder.clipChildren` 承担，溢出/对齐都按裁剪盒内宽算，不能拿行视图
    `width` 当视口——拿行视图当视口时行尾会被它自己的边界裁掉。
44. **悬浮窗位置要按「可用区」算，不能用 `resources.displayMetrics`**：
    `TYPE_APPLICATION_OVERLAY` 默认按 system bars / 刘海 insets 收边（fitTypes），
    `LayoutParams.x` 从安全区左缘起算、`y` 从安全区底缘起算（`Gravity.BOTTOM`，
    正数向上）；edge-to-edge Activity 的 `displayMetrics`（≈整屏，模拟器实测 2400 vs
    悬浮窗实际可用 2274 + 63px 偏移）把状态栏高度算进可用空间，贴底摆放时被导航栏
    裁掉。可用区取 `WindowManager.currentWindowMetrics` 减
    `systemBars | displayCutout` insets，位置相关的几件事都收在
    `LyricsOverlayController`，别拆开：
    ① 比例写读同一套公式（历史上写 `y/(H−h)`、读 `H*yf`，每次重建窗口整体下移 ~7%，
    拖到底部后直接落到屏幕外）；② 纵向用**底缘**比例 + `Gravity.BOTTOM`：窗口高度
    要等首次布局才有，底缘锚定不依赖高度，高度变化时底边固定、向上生长；反过来用
    `Gravity.TOP` 先把 `y` 当顶缘占位、再在布局回调里减高度，会让第一帧先画在下面、
    下一帧再跳上去（单行歌词最明显，每次窗口重建 / 暂停恢复都复现）；
    ③ 窗口尺寸 / 可用区变化（行数、控制条弹出、旋转 / 字号）后重算宽度并夹取，
    底边不因内容高度变化而移动；
    ④ 旧键 `y_fraction` 语义与底缘比例不同，改名 `bottom_fraction` 让旧值自然失效
    （不迁移：旧值按老公式写，直接读会错得更偏）；
    ⑤ 布局回调也会被「纯移动」触发：只认尺寸真的变了（`maybeAnchorIntoArea`），
    且拖动中一律不落位（`isDragging`）——否则每帧 `updateViewLayout` 后立刻被比例
    拽回原位，表现为「悬浮窗拖不动」；
    ⑥ `Gravity.BOTTOM` 下 `LayoutParams.y` 是「可用区底缘到窗口底缘」的偏移：
    拖动写 `startTouchY − dy`、拖动结束按 `(area.y − y) / area.y` 换算比例；
    方向写反会拖不动或拖反，四个写入点（创建 / 落位 / 拖动 / 拖动结束）必须同口径。
45. **一次 Esc 会被多个作用域同时消费，`HardwareKeyboard` 的返回值裁决不了**：
    它的处理器**全部执行、返回值不短路**（SDK 原文：All registered handlers will be
    invoked in order regardless of their return value），壳层可配置快捷键（默认
    Esc = 收起播放页的队列视图）与页面级 / 弹层处理器（收藏页多选、音量弹层）会同时
    收到同一次按键；同时焦点分发也不会因处理器返回 true 而跳过。裁决统一走
    `lib/services/escape_claims.dart`：页面级 / 弹层登记「此刻的 Esc 归我」，壳层
    命中 Esc 命令前先让位（返回 false）。新增 Esc 消费方时先登记，且登记判定必须
    与自己的按键处理器**同源**、现算（隐藏页 / 已关弹层不残留占用）；不要在各自的
    处理器里「先到先得」，也不要用 `Focus.onKeyEvent` 接弹层 Esc——焦点被 Tab 移出
    弹层后收不到按键，登记又让壳层让位，按键被完全吞掉。注意登记只对壳层让位——
    两个非壳层消费方同时可见时（如收藏页多选 + 音量弹层）仍会各处理一次。
46. **Windows 宿主保留端口块：UDP 绑定 errno 10013 不该被当成传输启动失败**：
    WSL2 **mirrored 模式**下 Windows 宿主会把大段端口标记为系统保留（本地实测
    44620–48715），Dart / Winsock 绑定这些端口抛
    `SocketException ... errno = 10013`，而 `netsh excludedportrange show`
    **看不到**这些块（上游 microsoft/WSL#40169）——排查时不要只在 netsh 里找。
    处置：`LanSyncTransport` 的 UDP 绑定先试标准端口、失败只记警告并改绑系统
    分配端口（对端按探测包里自报的 `udpPort` 单播回来；按接口 socket 的临时
    源端口不写回，presence 的 `probePort` 以认证报文里的 `probe` 为准），HTTP
    端点能起来时传输照常运行；只有 HTTP 也起不来才是 `start_failed`，UDP
    不可用时给 `probe_port_unavailable` + 「添加设备」手动地址直连。端口被
    普通进程占用抛的是 `errno = 10048`，症状 / 处置相同。
    IPv6 相邻坑：Windows 防火墙要**单独放行 IPv6**（IPv4 规则不覆盖）；组播
    源的地址必然是 link-local，必须带 zone 才能连（Dart 的 URI 用 `%25` 表达，
    `InternetAddress` 对象自带 zone）——所以探测包交换 `addrs` 可路由候选地址，
    不要拿观测到的源地址直接拼 HTTP；镜像模式下 WSL↔Windows 之间 IPv6 不通，
    两端都在 WSL 或都在 Windows 才能按 IPv6 直连。
47. **多网卡 / 虚拟网卡环境手动配对：地址列表里的地址不是每个都能用**：
    设置页「本机」列出全部可路由地址（接口名 + 地址），配对时要挑**两台设备
    真正互通的那条链路**：
    - 同一 Wi-Fi / 以太网：挑 `wlan0` / `eth0` / `en0` 上的私网地址
      （`192.168.x` / `10.x` / `172.16–31.x`）；`docker0` / `veth` / 虚拟机
      网卡（WSL `vEthernet`、Hyper-V `vEthernet (Default Switch)`、VirtualBox
      host-only）的地址对宿主之外不可达，别填；
    - Windows + WSL2：mirrored 模式下 WSL 内的 Molia 与 Windows 侧 Molia
      可以互相直连；NAT 模式下 WSL 只有 NAT 地址，跨 WSL↔Windows 请改用
      WebDAV，或把两端都放在同一侧跑。`lo` 上的 `10.255.255.254` 一类宿主
      地址只在 mirrored 模式有意义，不要当成通用兜底；
    - 跨 NAT / 不同子网：内网地址怎么填都不通，直接用 WebDAV。
    配对步骤：① 优先用一键配对——两端都打开 Molia、开启局域网同步，A 打开
    同步页后在「附近设备」里点 B；② 两端核对同一个 6 位确认码，B 点接受
    （接受 = 加入同步组并交出 / 获得口令，见 #48）；③ 回到设备区看到「已连接」
    后，点开可看端点端口 / 设备 id / 删除。自动发现失败（AP 隔离 / 多网段 /
    VPN）才动手动地址：一端在「高级设置」查本机地址与发现端口，另一端在
    「高级设置 → 手动连接」填 **两台设备真正互通的那条链路的地址**；提交会向
    该地址单播附近设备探测，未配对设备随后出现在「附近设备」，仍按 ① 的确认码
    流程配对。已同口令的设备则直接走原有探测 / 直连。地址簿里未认领的候选
    多个时折叠成一行「候选地址 N 个」，点开可逐个查看与删除——「尚未接触」
    只是还没碰上，对端上线后会自动重试。
48. **附近设备一键配对：`MSP/1` 只是未认证候选发现，接受 = 交出口令**：
    `MSP/1`（`lib/data/sync/transport/lan_pairing_packet.dart`）与 `MSD/1`
    刻意分开：magic `MSP` + version + type（1=probe / 2=announce）+ bodyLen +
    JSON，**没有 MAC / 签名**，body ≤512B。它只回答「附近有谁」，不能当成
    身份认证、presence 或名册：候选按 deviceId 去重、15 秒 TTL、上限 32，
    每来源 10 包/10s、全局 50 包/10s；「听到公告」不写 `lastSeenAt`、不触发
    同步轮次，设备行状态仍以实际同步轮次是否接触成功为准。
    - **发现时机是硬约束**：只在局域网传输运行、App 前台、非蜂窝时响应
      probe；同步页打开时先按 100 / 500 / 1500ms 发三轮，扫描期间复用 sweep
      定时器按 `scanRefreshInterval`（默认 5 秒）补发新 nonce 的 probe。补探
      只刷新候选、不清空已有候选（TTL 仍是 15 秒，离线设备自然过期）；探测
      端口不可用（`advertisedProbePort == 0`）时 `startScan` 收回扫描状态、
      清空候选并返回 false，空态直接说明本机不可用。退后台 / 关页 / 停传输会
      立即停 sweep、清候选并把待确认请求按过期处理（不会在后台弹接受窗）；
      回前台恢复 sweep 并立即补一次。蜂窝下 0 广播。同步页只在
      `SyncNearbyAvailability.available` 时启动扫描，空态按本机原因分层
      （开关 / 权限 / 传输 / 移动数据 / 省电 / UDP），直接说明本机为什么
      没在找。
    - **配对请求**（`lib/data/sync/pairing/lan_pairing_service.dart`）走
      `POST /molia-sync/v2/pair/request`、`GET /pair/status`、
      `POST /pair/complete`（invite 方向）：pending 上限 8、TTL 60 秒、同一
      时间只允许一个待确认弹窗、每来源限流；requestId 是随机 128-bit，状态
      轮询必须带同一个 id。双方都有不同同步组时返回 conflict，不静默换组；
      口令相同则用 discovery key 的 group proof 识别为同组、直接补端点。
    - **6 位确认码**由双方临时公钥、nonce 与 requestId 派生，两边显示同一个
      码；用户核对不一致必须拒绝。确认码不经过口令，也不是后续认证凭据。
    - **接受 = 加入同步组 = 完全授权**：对方拿到本机口令，能解密全部同步
      数据（含音源脚本与 API Key 等密钥）。弹窗必须保留这句警告；不要把它
      简化成「连接设备」这类看不出后果的文案。
    - 口令只在临时 ECDH（P-256）+ HKDF-SHA256 + AES-256-GCM 密封后传输，
      AAD 绑定 requestId / intent / 双方 deviceId；**口令、密封明文、临时
      私钥都不进日志 / 错误详情 / 分析事件**，pending 密钥与载荷在接受 /
      拒绝 / 过期 / 停止时立即清。排查时只记录路径与异常类型。
    - 手动地址兜底也先向该地址单播 `MSP` probe，收到 announce 后走同一套
      `/pair/*` 流程；手动地址本身**不携带口令**。填错地址可能探到另一台
      设备，仍以确认码核对为准。
    - 旧 `molia-pair:*` / 二维码 / 粘贴 / 扫码已删除：旧文本按普通文本处理，
      不要为了「兼容」补解析器或迁移。
49. **桌面歌词：横滚必须在切行前收尾，重建后要等整列布局完成再摆位**：
    两个同源缺陷都来自「滚动只看词轴、摆位只看主行」：
    ① 进度只看词轴：词轴越界（末词时间晚于下一行时间戳）时进度永远到不了 1，
    或末词恰好在切行时刻收尾——切行时行尾还没露出来，表现为「长歌词滚动被
    截断」。`CurrentLineView.playedFraction` 因此分两支：词轴能在行内收尾时按
    词轴推进、位置整体提前 300ms；词轴越界或没有词轴时按行时间轴线性推进并
    提前 300ms 收尾（夹进行长的 1/3）——行尾在切行前完整露出、留出可读时间。
    匀速模式的跨度也在 Dart 侧夹到 tracker 的行尾
    （`LyricsDisplayProvider._buildPresentation`）。行视图宽度与视口口径见第 43 条。
    ② 重建（换行 / 翻译开关）后主行的 `onSizeChanged` 先于扩展行布局触发：
    翻译 / 罗马音此时宽度还是 0，组偏移把它算到左缘（x=0），而**没有后续
    回调纠正**（暂停时没有帧循环）——表现为「切翻译时闪到左侧再恢复」。纠正
    挂在整列的 `addOnLayoutChangeListener`（ViewGroup 先 `onLayout()` 子视图、
    后回调），在同一帧绘制前用真实宽度重摆；`DesktopLyricsOutput.start` 同步
    按配置去重（`controls` 是每次现取的 unmodifiable map，按键值比较）——
    不去重时任何设置变化都会触发重建，会放大这个闪动。
50. **接线型缺陷：引擎漏接增量日志，测试全绿而生产跑了两年的全量模式**：
    `SyncEngine` 的 `journal` 是可空参数（未注入时仍正确，只是退化为「每轮全量
    快照」：全库指纹、整库加密推送、`serveJournal` 退化为全量、`compact` 从不
    执行因而 `sync_journal` 只写不裁）。组合根 `buildSyncStack` 从未传它，
    而引擎测试各自注入 journal（或不需要）、组合根冒烟测试又没覆盖
    `buildSyncStack`——缺陷因此长期不可见。教训与契约：
    - 「可选注入的降级路径」必须有**组合根级**断言（现由
      `SyncEngine.incrementalEnabled` 的组合根断言守住），不能只靠单元测试；
    - 新增此类「注入了才走快路」的参数时，同步补一条组合根断言；
    - 症状排查入口：同步日志页每轮 `durationMs` 与 `bytesOut`（全量模式下
      任何本地变更都会重传整库）、`sync_journal` 表行数只增不减。
51. **派生状态（journal / known / 游标）允许重建，但重建后必须回退游标语义**：
    升级 / 迁移清空 `sync_journal` 后本机头部归零，而各对端记录的游标还是旧值
    （如 5000）：`serveJournal` 会给出空窗口，对端判成「没有缺口、无需拉取」，
    之后新增变更的 seq（1、2、3…）全部小于游标——**永久静默跳过**。修复在两侧：
    发送侧 `since > head` → 回全量快照（让对端重新引导）；接收侧全量快照把
    游标**落在快照覆盖位置**（不是取最大），且待提交游标允许回退。回归用例见
    `test/sync_core_test.dart`。任何将来「清日志 / 换载荷格式」的改动
    都要带上这条语义。
52. **游标 -1 与「seq 从 1 开始」：三处 off-by-one 都会让全新对端退化成 bootstrap**：
    日志 seq 从 1 开始、`cursorSeq = -1` 表示「尚未消费任何条目」，两者相减时
    `cursor + 1 = 0` 不是合法的第一条。按 `cursor + 1` 推算起点的地方都要把
    游标夹到 0（或把起点夹到 1）：
    ① 窗口完整性 `cursor < baseSeq`：`-1 < 0` 会把「正好从头开始」判成「窗口
    已被裁剪」→ 白做一次全量 bootstrap（快照还可能早于本次变更，白丢一窗）；
    ② 条目连续性 `expected = cursor + 1`：首条 seq 1 ≠ 0 → 判成「首条即空洞」
    → **增量窗口永远吃不下**；
    ③ 缺口判定 `windowEnd > cursor`：空窗口（`windowEnd = 0`，回执类载荷）
    在游标 -1 时被当成「窗口被截断」。
    这三处在旧布局下被掩盖：局域网 `serveJournal(since = -1)` 与单文件 WebDAV
    都会给全新对端**回全量快照**（`since < baseSeq(0)`），增量窗口根本到不了
    全新对端；改成分块文件后增量直接发给全新对端，才全部暴露。回归用例：
    `test/sync_engine_test.dart`（空窗口 / 截断）、`test/sync_core_test.dart`。

53. **统计曲目内容在 `play_tracks`，不在事件行**：`play_events` 只存
    事件自身字段（时间 / 进度 / 结束原因 / 版本 + `trackId`），曲目元数据与
    取链参数在 `play_tracks`（每曲一行，`UNIQUE (sourceKey, songId)`，`raw` 是
    **gzip 字节**）。为什么：事件是 append-only，逐行复制元数据 + 载荷在保留
    窗口（20k 行 / 365 天）下实测 18 MB（内置平台载荷 ~700 B/条）到 97 MB
    （LX 脚本原样透传平台对象 ~3.6 KB/条）——内容表 + gzip 后是 4.1 MB / 6.4 MB。
    改这块要同时守四条：
    ① **读取一律 join**：`sourceKey` / `songId` / `title` / `artist` / `album` /
       `coverUrl` / `durationMs` / `raw` 都不在事件表上；连表后 `_qualifiedPredicate`
       必须写 `pt.durationMs`（否则列名歧义 / 找不到列）；
    ② **写入口径是「内容时间取新」**：`_upsertTrack` 只在事件 `startedAt` 不早于
       内容行 `updatedAt` 时覆盖——远端补发的旧事件不许顶掉新内容；记录没带
       `raw` 时不覆盖载荷（`Value.absent()`）；
    ③ **载荷按 gzip 存**（`stats_payload_codec.dart`）：写入 `encodeStatsPayload`、
       读取 `decodeStatsPayload`，别再往库里塞明文 JSON；解码器只接受 gzip，
       非 gzip（明文 / 截断 / 脏字节）按损坏载荷返回空串、不做明文兜底；线上记录 /
       日志条目必须在导出侧解码补齐，否则远端拿到的是二进制乱码；
    ④ **载荷预算**（`PlayStatisticsRepository.maxRetainedPayloadBytes`，默认
       16 MB）：超出按「最近播放」保留、其余清 `raw`（点播回退重新解析）——
       单条载荷大小由脚本决定，行数上限约束不了字节。
    回归：`test/statistics_test.dart` 的「曲目内容表」组。

54. **横向滚动视图在桌面端「拖不动、滚轮不动」是两个独立成因**：
    ①鼠标拖动被 `ScrollBehavior.dragDevices` 挡掉——默认集合不含
      `PointerDeviceKind.mouse`，要 `ScrollConfiguration.of(context).copyWith(
      dragDevices: {…dragDevices, PointerDeviceKind.mouse})` 才放开（跟手拖动还要求
      内部是自由滚动档，如 `M3ECarousel.freeScroll`，否则仍是一步一张）；
    ②横向轴只吃 `scrollDelta.dx`，普通滚轮给的是 `dy`，到不了横向 `ScrollPosition`——
      要自己接 `Listener.onPointerSignal` 把 dy 攒成步进。自接信号时三个边界容易漏：
      消费要经 `GestureBinding.instance.pointerSignalResolver` 占住这次信号（否则同一次
      滚轮顺带把外层竖向页面带走，哪怕这一格还没攒够）、翻卡动画进行中与贴边方向不要
      消费（让给外层滚动）、按累计阈值 + 动画去重（一次惯性连翻好几张）。
55. **`M3EMenu` 只能贴锚点组件的矩形弹出，按鼠标落点弹要绕开 `M3EMenu.entries`**：
    `anchorBuilder` 锚定的是某个 widget 的矩形；行表面右键只拿到一个坐标，没有对应
    组件。按落点弹用 `showM3EMenu` + 零尺寸 `Rect.fromLTWH(x, y, 0, 0)` 作锚点
    （`bottomStart` 自落点向右下展开，贴屏幕边 / 空间不足由 M3E placer 夹取与上翻，
    不要再算第二套边界）。坐标系必须与 `showM3EMenu` 插入的 overlay 一致——它固定
    插进 **root overlay** 并按局部坐标摆位：`Overlay.of(context, rootOverlay: true)`
    取 overlay 的渲染对象（`RenderBox`）`globalToLocal` 换算 `globalPosition`；
    拿不到渲染对象时原样使用（根 overlay 无祖先变换，全局 = 局部）。唯一实现：
    `lib/widgets/track_actions_menu.dart::showTrackActionsMenuAtPointer`
    （触摸端 ⋮ 仍走 `M3EMenu.entries` 的组件锚点）。


56. **release 包才暴露：插件换 Pigeon JNI 后与 R8 混淆冲突（偏好读取直接炸）**：
    `shared_preferences_android 2.5.x` 把内部实现换成 Pigeon JNI，Dart 侧按**未混淆**的
    类名 / 方法签名查 Java 方法（生成的签名串里带 `kotlin/coroutines/Continuation`、
    `kotlin/jvm/internal/DefaultConstructorMarker`），而 `minifyEnabled true` 的 release
    构建下 R8 会把这些 Kotlin 类型改名（`Continuation` → `uw`）甚至整个删掉
    （`kotlin.coroutines.intrinsics.CoroutineSingletons`）——启动读偏好即抛
    `PlatformException(NoSuchMethodError / ClassNotFoundException)`，在 `main()` 的并行
    装配里外层表现为 `ParallelWaitError`；**debug 构建完全正常**，只有 release 复现。
    处置：曾钉 `shared_preferences_android: 2.4.28`（JNI 改造前最后一个版本）。补 keep
    规则试过——修完 `Continuation` 又缺 `CoroutineSingletons`，是打地鼠且 APK +1.1MB，放弃。
    2026-10-20 复评：2.5.1 仍无 consumer-rules.pro，release 包启动仍在
    `SharedPreferencesApiRegistrar.getAll` 抛同样的 NoSuchMethodError。
    2026-10-25 复评：2.5.2 起补上 `android/consumer-rules.pro`（changelog 明确写了修复
    release 启动的 NoSuchMethodError），本轮删掉直依赖与旧钉版，改由
    `shared_preferences` 传递解析（当前 lock 2.5.3）；pubspec 只在
    `shared_preferences` 旁保留「必须 ≥2.5.2」的注释。
    发现路径：Android release APK 装设备启动后 `adb logcat | grep -E
    "NoSuchMethodError|ClassNotFoundException"`；`tool/agent/startup.sh android`
    会构建并安装 release APK 跑采样，顺带当这道冒烟。

57. **M3E 搜索视图（`M3ESearchAnchor`）不适合「就地展开」的全屏遮罩**：包内 docked
    视图的目标矩形完全由锚点矩形推导（`_dockedRect` 的 x / y / 宽都取自 `begin`），
    锚点只要摆在搜索条静止位置，容器变换的位移就是 0——开合没有过渡动画（只剩一层
    容易被忽略的 scrim 淡入），且包内只在容器变换弹簧落定后才给输入框聚焦
    （`_tryFocusViewField` 挂在弹簧的 TickerFuture 上），Ctrl+F 之后立刻打字的按键
    会被吞掉（实测 5 个字符丢 2 个）。包内没有暴露动画 / 聚焦钩子，遮罩要动效与
    「打开即可输入」只能自建 route（出现 / 消失自己走 scrim 淡入 + 内容淡入轻微缩放，
    输入框首帧 autofocus）。

58. **局部 `DefaultTextStyle` / `AnimatedDefaultTextStyle` 是「替换」不是合并**：
    SDK 内部就是 `DefaultTextStyle(style: lerp(...))`（`implicit_animations.dart`），
    写字面量样式会把**字体族**（应用字体 / 平台默认）一并丢成引擎默认字体——症状是
    「设置里选了字体，只有这块内容不跟随」（歌词行曾整段中招）。局部样式必须从环境
    派生：`DefaultTextStyle.of(context).style.copyWith(…)`，只覆盖要改的属性；
    `Text(style:)` / `Text.rich` 是**合并**，本身安全，但在被替换过的环境样式下也会
    一起丢字体——先修替换点。
59. **Windows 任务栏的图标与名字来自「应用身份」，不是现取 exe 资源**：任务栏上有
    三条取图路径，互不共享——按钮走窗口图标（类图标 / `WM_SETICON`）、悬浮预览
    头部与右键菜单头部走 shell 按 **AppUserModelID 解析后缓存**的图标。换过图标的
    旧构建会在 shell 里留下旧图，实际表现是「任务栏按钮是品牌图、右击菜单头部
    还是 Flutter 默认图」。修法（见 ADR-0012、`windows/runner/shell_identity.cpp`）：
    启动时写 `HKCU\Software\Classes\AppUserModelId\<AUMID>`（`DisplayName` +
    `IconUri` = exe 全路径），并给窗口类补 `hIconSm`、窗口补 `WM_SETICON`，
    不要让 shell 走「自己派生 / 回退缓存」的路径。
    任务栏缩略图工具栏（`ThumbBarAddButtons`）现在走 nativeapi 的
    `WindowTaskbar`，不再由本仓 C++ / 方法通道维护：
    ① `TaskbarButtonCreated` 门闩、Explorer 重启后的重放、提权构建的 UIPI 过滤与
    工具栏重挂都由 nativeapi 处理；**不要**把旧 C++ 的退避重试 / 门闩逻辑搬回 Dart，
    也不要再新增方法通道；
    ② 按钮与进度共用 Dart 状态：无曲目四个按钮整体禁用、进度为 `none`；有曲目且
    时长已知才发 `normal` + `position / duration`（夹到 0–1，1% 量化去重）。暂停
    保持当前值与 `normal`；本版没有 paused / error 状态；
    ③ 任务栏图标是**原样绘制**的，浅色任务栏要暗字形、深色任务栏要亮字形；
    主题必须读 `SystemUsesLightTheme`（`lib/platform/desktop/taskbar_theme.dart`），
    **不要**用 nativeapi 的 `Application.getSystemBrightness()`——Windows 上它读的是
    应用主题 `AppsUseLightTheme`，两者可以不一致；
    ④ 图标是提交进仓库的 PNG 资产（`assets/icons/taskbar/*.png`，64×64）：改字形后
    跑 `python3 tool/gen_taskbar_icons.py` 并重新构建 Windows 试构建产物。nativeapi
    的 `WindowTaskbar` / `TaskbarThumbnailButton` / `Image` 都挂 finalizer，Dart 侧
    必须把每个对象与 listener 持有到 detach；
    ⑤ 任务栏对象 / 图标不可用只记 fine 日志并跳过，不能阻断启动、播放或托盘。
60. **Windows 安装器改快捷方式名必须显式删旧文件**：Inno 的 `[Icons]` 只负责创建，
    品牌名从「Molia 茉咏」改成「Molia」后旧 `.lnk` 不会自动消失，开始菜单 / 桌面会
    各留一个指向同一个 exe 的入口。改快捷方式名时同步补
    `[InstallDelete]`（`{autoprograms}` / `{autodesktop}` 两个位置，见 ADR-0011）。
61. **Android 媒体通知的按钮位置由「Media3 provider + 系统 UI」共同决定，Dart 侧改不动**：
    通知由 Media3 `DefaultMediaNotificationProvider` 构建，`getMediaButtons()` 固定先给
    `[上一首][播放/暂停][下一首]`，再把自定义动作（`lx.playMode` / `lx.favorite`）按 Dart
    传的顺序追加；`createNotification()` 还会先过滤掉所有非自定义
    （`COMMAND_CODE_CUSTOM`）按钮，所以 `setCustomLayout` / `setMediaButtonPreferences`
    里排的标准按钮顺序**一律被丢弃**。唯一的位置旋钮是 `CommandButton` extras 的
    `COMPACT_VIEW_INDEX`（折叠态 3 个槽），而 `flutter_media_session 3.0.9` 把
    `customExtras` 塞进 `SessionCommand` 的 extras、不是 `CommandButton` 的，够不到。
    真正决定位置的是**系统 UI**：ColorOS 17（Android 17）实测通知动作列表是
    `[上一首][播放][下一首][播放顺序]`，媒体卡片却画成 `[播放顺序][上一首][暂停][下一首]`
    （自定义动作贴左）。结论：新增自定义动作只能控制「自定义动作之间」的先后；要精确到
    「收藏最左 / 播放顺序最右」得 vendor 插件覆盖 provider，且系统仍可能重排（见 ADR-0013）。
62. **`SourceTrack` 的 `songId` 与 `id` 不是一个东西，读收藏 / 缓存 / 历史别拿 `id` 当 songId**：
    `songId` 是平台内歌曲 id（raw 取键 → 兜底 `标题-歌手`），`id` 是全局唯一包装
    `'$sourceKey:$songId'`（`lib/sources/source_track.dart`）。凡是要按
    `(sourceKey, songId)` 成对查的接口（`LibraryProvider.isFavorite`、缓存文件名、
    下载记录、播放历史）都必须传 `songId`：传 `id` 会算成 `wy:wy:186016`，查不到任何东西
    且**不报错**——真机表现是「点通知栏收藏没反应」（写路径经 `trackFromSourceTrack`
    是对的，所以数据其实写进曲库了，只是读不回来）。同类回归测试见
    `test/playback/local_audio_handler_test.dart` 的「接线后点收藏」。
63. **「播完当前歌曲」定时不能靠进度通道判断曲末**：`just_audio` 的
    `positionStream` 由 Dart `Timer.periodic` 驱动，熄屏 / 后台时可能被节流或整段
    停更；而播放器原生完成事件仍会到达并继续自动切歌。只靠 `_maxPosition` 会把
    自动切歌误判成手动切歌，把定时重新武装到下一首，表现为「息屏后永远不暂停、
    亮屏时下一首还在播」。现在 `LocalPlaybackService` 在
    `ProcessingState.completed` 时先发 `trackCompletions`，并由
    `stopAfterCurrentTrack` 一次性标志在自动切歌前停住；`SleepTimerController`
    优先消费完成事件，位置判定只作远程后端 / 测试的回退。回归用例见
    `test/playback/sleep_timer_test.dart` 的「熄屏后位置 tick 停在半途」。
64. **Android 模拟器的「第一个平台通道调用」有约 400ms 固定等待，别把它算到
    prefs / DB / 媒体会话头上**：release 冷启动时，Dart `main()` 开始后第一个
    `MethodChannel` 往返要等引擎 / 平台线程就绪（临时用现有 `updater` 通道的
    `supportedAbi` 做首调探针，9 次中位 396ms）。这段等待会落在**第一个 await
    平台通道的阶段**：改前表现为 prefs 或本地数据栈 400ms，改后表现为省流 prefs
    或媒体会话 400ms；整体首帧仍在 ~470ms。排查启动阶段前先看
    `docs/performance.md` §7.1 与 `startup_trace.dart` 的子阶段埋点，不要因为
    某个阶段偶尔 400ms 就继续挪它。
    试过并否证：排除 `androidx.window` 依赖（启动直接
    `ClassNotFoundException: WindowMetricsCalculator`，Flutter 的 `ViewUtils`
    必需）、移除 `androidx.window.extensions` / `sidecar` 的 uses-library
    （首调仍是 ~400ms）。也试过影子类 / 反射 / Unsafe 清空
    `WindowInfoTracker` 的 extension backend：能碰到这段耗时，但要 shadow
    Flutter 依赖的 AndroidX API，Flutter / AndroidX 一升级就会坏，**不采用**。
    按官方建议只后移非首帧初始化；真机上这段等待通常小得多，需以真机采样为准。
65. **托盘恢复的白闪是窗口原生底色，不是休眠占位色**：关闭到托盘前会先渲染一帧
    休眠占位再 `hide()`；恢复时 `WindowChrome.show()` 若先映射窗口，Windows 的
    `ShowWindow` / GTK 会先把上一张表面或原生白底显示出来，而
    `TrayDormantGate` 的重建要等下一帧——表现就是白闪一下再出现界面。隐藏期
    Flutter 帧是停的，**不能**在 `show()` 前 `await endOfFrame`（会等到超时）。
    现在的做法：Windows runner 收到 `showAfterFirstFrame` 后先
    `DwmSetWindowAttribute(DWMWA_CLOAK)` 再 `ShowWindow(SW_SHOW)`，首帧光栅化
    回调里 uncloak（300ms 定时器兜底）；Linux 用 `setOpacity(0)` → show → 等两帧
    → `setOpacity(1)`。启动首帧路径窗口已由 runner 显示，不再 cloak / 透明。
    Windows 的 cloak 必须由窗口所属进程调用：跨进程
    `DwmSetWindowAttribute` 会返回 `E_ACCESSDENIED`。改 `show()` 顺序前先看
    `lib/services/window/window_chrome_io.dart` 与
    `windows/runner/flutter_window.cpp`。
    **启动首帧不要复用 `showAfterFirstFrame`**：beta.15 曾因首帧回调调它覆盖
    runner next-frame `Show` 而崩在 ucrtbase 0xc0000409；2027-01-01 起 runner
    已删除 `OnCreate` 的 next-frame `Show`，启动显示改由 Dart `show()` 驱动：
    `showCloaked`（cloak + ShowWindow）→ 套用推迟的隐藏标题栏 / 恢复几何 →
    `revealCloaked`。原因是 Windows 上首帧前在隐藏窗口改 `titleBarStyle` /
    `bounds` 各要 ~100ms SetWindowPos，首帧后 cloak 窗口上只要十几毫秒。
    `showAfterFirstFrame` 仍只服务 `AppPresence.isTrayHidden`（真正的托盘恢复），
    它内部设置 next-frame 回调 `FinishShowAfterFirstFrame` 再 uncloak；不要把它
    串到启动首帧路径，也不要恢复 runner 的自动 `Show`，否则会抢在 Dart 配置窗口
    之前亮出未隐藏标题栏 / 未恢复几何的窗口。
66. **局域网同步已硬断代：旧包静默、旧状态不读、旧文件是幽灵**：
    内部迭代期显式不兼容历史数据，四层命名空间一起切开——状态
    `sync_state_v2` / 身份 `sync_device_id_v2` / 口令 `sync_passphrase_v2` /
    WebDAV 密码 `sync_webdav_password_v2`，局域网 HTTP `/molia-sync/v2/*`，
    WebDAV 文件名 `<deviceId>.p2.*.msync`。旧配对码 `molia-pair:2:` 与
    二维码 / 粘贴 / 扫码入口已在 v4 删除（旧文本按普通文本处理，不解析、
    不迁移）。旧 key 不读、
    不删、不迁移：新 key 缺失就按全新安装处理（新设备 id / 新口令 / 传输开关
    为空），升级后必须重新开启同步并重新配对。首次用新 key 初始化会清空
    派生状态 `sync_journal` / `sync_journal_state` / `sync_known`，只有两者都
    reset 成功才写 `sync_derived_reset_v2`（中途被杀下次重试）；**用户数据表
    与墓碑不动**，所以歌单 / 历史 / 统计不丢，但各对端首轮只能收全量
    bootstrap。旧 JSON 探测包（首字节 `{`）与旧 HTTP 路径分别被 `Msd1.decode`
    静默丢弃、返回 404；旧 WebDAV 文件不被
    `PeerJournalNames.parse` 识别，**不列出、不读取、也不被 `deleteRemote`
    删除**（云端会一直留着）。不要为了「兼容」补迁移 / 双协议分支：混版本
    本来就不互相发现，补一条旧路径反而会把旧数据重新放进新协议的语义里。
    同步记录与内部形状也不留兼容层：`PlaylistSyncRecord` 等按当前字段解析
    （脏类型安全默认，不再兜底旧版本缺字段），`SyncRoundPulled` 只保留类型化
    `.payloads`，会话记录必须带有效 `savedAt`（缺失 / 无效按损坏跳过），
    `sync_round` / `sync_state_*` 不再 re-export 兼容旧 import 路径；统计载荷
    解码只接受 gzip。不要为了「旧数据」补回这些分支。
    回归：`test/sync_core_test.dart`、`test/sync_network_test.dart`、
    `test/sync_network_test.dart` 的旧路径 / 旧状态 / 一键配对用例。
67. **`MSD/1` 发现认证有固定顺序：先来源限流 → 验 MAC → 再解析 JSON**：
    `LanDiscovery._onDatagram` 的顺序是安全边界，不能为了「先看看包内容」调换：
    ① 先按来源 IP 记限流（每来源 20 包/10s、全局 100 包/10s，来源记账表上限
    64、淘汰最久未活动）；② 再用 discovery key 验截断 HMAC（头部去掉 mac 后
    连同 bodyLen 与 body 一起认证）；③ 通过后才 `jsonDecode` 并检查
    deviceId / nonce / boot / 端口。未通过 MAC 的字节是**未知字节**，不是错误：
    直接丢，不计数、不写 warning（逐包打日志会在公共网络里被扫描流量刷爆，
    也会把「有人乱发 UDP」误报成同步故障）；能力类失败（组播加入失败、端口
    降级）才记 warning。重复 `(deviceId, nonce)` 30 秒内只产生一次 sighting，
    自身 deviceId、`httpPort <= 0`、非法 body 同样静默丢弃。排查时在发现层看
    sighting / presence 计数，不要打开逐包日志。
68. **挂起恢复 / 换网会静默回收 UDP 与 HTTP socket，必须重绑并探活**：
    移动端挂起、Wi-Fi 重连、DHCP 续租都可能让旧 socket 变成「还在绑定但收发
    已死」；换网时 IP 甚至可能不变，**不能以「地址没变」为前提跳过重绑**。
    现在的契约：回前台隐藏 ≥15s 时 `LanSyncTransport.onAppResumed()` 先用
    loopback TCP connect 探活 HTTP（500ms），失败重绑同一端口，再失败退随机
    端口并持久化；仍失败就把传输置为未运行 + `start_failed`（只留 `_running
    = true` 会让 `unavailableReason` 为空，UI 看不到故障），然后重绑 UDP 并发
    公告 burst；隐藏不足 15s 只刷新地址 / 公告。connectivity 事件走
    `LanDiscovery.onNetworkChanged()`，**无条件重绑 UDP**；只有接口指纹变化时
    才清 presence / nonce（旧端点仍可先试）。`discover()` 每 60s 节流重扫本机
    接口，指纹变化时在发包前重绑；`stop()` 清空进程内发现状态。
    验证方式：挂起 / 恢复、Wi-Fi ⇄ 蜂窝切换后看同步日志与
    `lanDiscoveryPorts`，不要只看「开关还开着」。
69. **`lanEndpoints` 只收「MAC + HTTP 解密都成功」的端点**：
    `SyncStateStore.rememberLanEndpoint` 的写入条件是发现报文 MAC 验证通过
    **且** 对端 HTTP 载荷能用本机口令解密成功（`onPeerVerified`）；只听见 UDP
    公告、HTTP 连不上或口令不同的对端一律不写。端点的 deviceId 以**解密载荷**
    为准：DHCP 复用 / 旧记录可能让候选端点的 id 与数据主人不同，写回旧 id 会
    让下一轮继续找错设备。表项要求 `verifiedAt > 0`（否则永远命中不了淘汰），
    上限 32 条（超出按 `verifiedAt` 淘汰最旧），180 天未再验证随名册淘汰，
    `removePeer` 同时清理该设备的条目。只有端点身份（host / httpPort /
    probePort）变化或首次出现才立即落盘；仅验证时间前进只改内存，随轮末
    `save()` 持久化（否则多对端一轮会反复写大 JSON）。对端分两类：手动地址与
    **本轮听到的** presence 是「预期对端」，失败要计数、可把整轮打成
    `partial`；只有持久化端点的是「试探性对端」，连不上是常态，失败不计数。
    不要把「公告里自报的地址」直接当已验证端点，也不要把试探性失败算进
    失败对端数。
70. **多网卡 / VPN 的发现边界：IPv4 已按接口发送，IPv6 仍走默认接口**：
    `LanDiscovery` 的主 socket 仍是 v4 / v6 两个 wildcard
    `RawDatagramSocket`，但 v5 起为每个可路由 IPv4 地址额外绑定一个临时端口
    socket，广播 / 组播同时从主 socket 与这些接口 socket 发出，任一成功即算
    发出；单个接口绑定失败只跳过该接口，主 socket 仍按原路径发送（失败回退
    到系统默认路由）。主 socket 实际端口（标准 47825，端口降级时为系统分配）
    的组播接收由**主 socket 按接口 join**（v4 / v6 都尝试）；接口 socket 的
    临时端口只接收回给该端口的单播，不承担组播接收。
    单个接口加组失败只影响该接口的组播接收，该接口的广播发送仍保留。
    **IPv6 发送仍只从主 v6 socket 走系统路由**（Dart 没有跨平台
    `IPV6_MULTICAST_IF`），全隧道 VPN / 多网卡下 IPv6 组播仍可能走错接口。
    仍然不能用「广播零应答」判定对端离线：AP 隔离、防火墙只放行默认接口、
    多网段、对端休眠都会造成同样的现象。排查顺序：
    ① 先看已同步设备的 `lanEndpoints` 单播是否成功（HTTP 拉取 / 解密成功
    才算接触），再看附近设备探测 / 手动地址能否直连；
    ② 用 `LocalEndpointsService` 的 `ifname|address` 指纹确认换网检测到的
    是预期接口，看同步日志与 `lanDiscoveryPorts`；
    ③ 再查 VPN 是否全隧道、接口 metric / 绑定顺序、防火墙是否只放行默认
    接口。手动地址（可指定地址族的探测端口）是当前最可靠的跨接口入口。
    另：接口 socket 的源端口是系统临时端口，不会写进 presence /
    `lanEndpoints`；`presence.probePort` 以 MAC 认证过的 `probe`（主 socket
    端口）为准，只有报文为 0 才回退来源端口，避免重启 / 换接口后留下打不通
    的端口。UDP 端口降级到系统分配端口后，发往固定 47825 的广播同样到不了
    它（见 #46），此时只能靠手动地址 / 已有端点单播；未配对设备用「手动连接」
    单播 `MSP` 探测后仍可一键配对。不要把这当成「发现协议坏了」。
71. **移动端息屏 / 后台不要写 `AppPresence` 来省电**：`AppPresence` 是桌面
    窗口可见性的事实源（托盘 / 最小化），`PlaybackObserver` /
    `ImagePreloadManager` / `ArtworkThemeSync` 仍据此停产封面预取、取色。
    移动端退后台**不能**写进它：托盘语义会被移动端生命周期污染。移动端的
    后台节拍由 `PlaybackPowerPolicy` 单独承担（位置采样 / 会话落盘 / 媒体
    会话更新 + 后台工作门控）：封面预取只在应用内可见时跑；封面取色只在
    前台或桌面歌词可能展示时跑（悬浮窗可跟随封面配色）；当前 / 下一首歌词
    只在有消费面时加载（前台歌词页可见或任一歌词输出）；下一首直链仍预热，
    音频字节预取只在前台。
    与旧行为相比，息屏且没有歌词输出时不再「每切一首取一份词、解一张封面、
    预取五张图、再下整首下一曲」。改消费面时先问「后台有没有真实展示面」，
    不要为了省电把 `AppPresence.markMinimized()` 当移动端后台信号用。
72. **桌面歌词悬浮窗底缘锚定，窗口高度必须跨行恒定**：窗口用
    `Gravity.BOTTOM`（`y` = 距可用区底缘的偏移），内容变矮时整窗贴着底缘
    上收、主行随之上跳，表现为「先在下部显示，再闪到上部」。行数必须按开关
    固定：`maxLines` 主行 + `extendedSlots`（= 翻译开关 + 罗马音开关，0..2），
    某句缺翻译 / 罗马音时用不可见占位撑高，**不要**按本句实际扩展文本数量
    增减行。占位行与真实行必须统一写死行高（按字体 / 字号测量后放进
    `LayoutParams`，文本垂直居中）：靠空格文本的自然高度会少几 px（实测主行
    约 7px），逐行在占位 / 实际之间切换时窗口仍会抖。系统字体缩放（SP 变化）
    时必须重新量行高（`onConfigurationChanged` 里重新 `applyConfig`），
    否则旧行高裁字。扩展占位用 0.8× 字号。主行不足 `maxLines`（前奏 / 尾奏 /
    回退歌名）同样补齐占位；全空（清空 / 无歌词
    隐藏）则不补，否则会留下大块透明触控区。占位行不进横向滚动组、标记
    无障碍不可见。另外结构比较必须含 `isCurrent`（以及 `isExtended` /
    `isPlaceholder`）：前奏首句预览与它变为当前行时文本完全相同，只比文本
    会误判结构未变，漏建 `CurrentLineView`（第一句不高亮、不绑词轴）。
73. **一键配对的「已授权」与「已完成」跨前后台，判组不能只看名册 / 传输成功**：
    用户点「接受」时确认窗只在前台出现，但发起方拿到结果后还要再发
    `/pair/complete`（invite 方向）交出口令；从接受到下一次状态轮询之间接收方
    可能已经锁屏 / 切后台。因此 `LanPairingService._handleCompleteRequest`
    **故意不检查 `_canUsePairing`**：后台拒绝会留下「已接受但口令永远写不进来」
    的半完成状态。安全性仍由已接受 entry + requestId + 临时密钥 + request TTL
    约束，后台进程不能凭空发起一次写入；确认窗本身仍只在前台弹。
    同源的判组窗口：配对接受后先落**已验证** `lanEndpoints`，名册 / 传输成功
    时间要等首轮同步才更新，所以 `SyncControlPlane.hasEstablishedGroup` 必须
    把 `lanEndpoints.isNotEmpty` 也算作已有组，否则这段空窗里本机会对外宣称
    「没有组」，另一台已成组的设备可能借此覆盖口令（显式 `resetPassphrase`
    仍是用户主动换组的唯一入口，不在此列）。
    应用壳侧还有一条时序：服务在一条请求应答后立刻推出下一条，而确认窗可能
    还在关闭动画里；接收方请求必须排队（`IncomingPairingQueue`）等当前窗
    真正关闭后再逐条展示，不能因为 `_incomingPairingOpen` 仍为真就把下一条
    直接拒绝。
74. **桌面歌词滚入滚出的旧块不能只靠 `withEndAction` 移除**：滚入滚出把旧列
    留在 `contentHolder` 里做位移动画、靠 `ViewPropertyAnimator.withEndAction`
    移除。息屏 / 窗口不可见 / 系统暂停动画时 end action 不保证执行；若这时
    又刚好切行，旧列会永久卡在视口里，与新歌词重叠显示（尤其息屏再亮屏后）。
    收尾必须由宿主主动兜底：
    ① 过渡集中成唯一句柄（旧列 / 新列 / 清理 Runnable / 开始时刻）；
    `setFrozen(true)`（冻结开时）、`setFrozen(false)`、`rebuildLineViews`、
    `clearContent`、`onDetachedFromWindow` 都先 `finishRoll()`——取消动画、
    移除旧列、把当前列复位到终态；
    ② 帧循环按 `ROLL_DURATION_MS + 3s` 超时兜底（覆盖系统最高 10× 动画
    缩放），外加 `postDelayed` 一道；任何一道先到都能收尾；
    ③ 旧列高度未就绪（`previousColumn.height <= 0`）时不要走动画分支，
    否则旧列原地淡出、与滚入的新列叠在一起；直接直切。
    收尾逻辑要幂等（end action / 兜底 / 下一次重建都可能触发），只操作
    `contentHolder` 的非 `textColumn` 子项，并复位 `textColumn` 的
    `translationY` / `alpha`；收尾后强制视口只剩当前列。
75. **桌面歌词息屏冻结不能只靠 `ACTION_SCREEN_ON` 解冻**：屏幕 receiver 用
    `RECEIVER_NOT_EXPORTED` 时收不到高权限进程（SystemUI 等）发出的部分系统
    广播，典型是息屏能收到、亮屏收不到：原生 `frozen = true` 后解不开，新投送
    只写进 `pending`，悬浮窗永久停在息屏前那一行——表现为旧歌词卡住，直到
    暂停/恢复重建窗口才恢复。`ACTION_SCREEN_ON/OFF` 都是 **protected** 系统
    广播，应使用 `ContextCompat.RECEIVER_EXPORTED`（其他应用无法伪造，安全性
    不受影响），不要用 `RECEIVER_NOT_EXPORTED`。另外 `setPresentation` 的
    `frozen` 分支必须用 `PowerManager.isInteractive` 兜底：设备已经交互就清
    `frozen` + `pending` 并立即 `render`；`setFrozen(false)` 也先
    `finishRoll()`。不要用「屏幕广播一定到达」作为解冻前提。
76. **退出流程必须在关闭窗口前停音频并落盘**：
    窗口 chrome 迁移到 nativeapi 后，关闭走 nativeapi 的 close request；Windows
    的真正退出改走 runner 的 `destroy` 通道（Dart `WindowChrome.quit()` →
    原生 `PostMessage(WM_APP+0x4D)` → 消息循环里 `DestroyWindow` →
    WM_DESTROY → `PostQuitMessage(0)`）。不要改回 `Window.close()`：runner 会把
    原生 `WM_CLOSE` 转回 Dart 关闭策略，退出会被「关闭到托盘」再次拦截。
    窗口 / 引擎 / `FlutterWindow` 的析构仍发生在 `wWinMain` 返回时。因此退出
    流程不能只调 `WindowChrome.quit()`：必须先自己停音频（暂停 + 释放播放器，
    留一点时间让设备缓冲排空）、把会话进度与统计落盘，再关闭窗口；否则进程在
    libmpv / WASAPI 还在出数据时结束，Windows 上会听到「突然断掉 / 爆一声」。
    任务栏「结束任务」是系统强杀、不执行应用退出代码，所以那条路径反而听不到，
    不能拿它当「没问题」的对照。另外 `windows/runner/main.cpp` 的
    `CoUninitialize()` 必须排在窗口析构之后（用作用域包住 `FlutterWindow`），
    否则引擎 / 插件收尾时 COM 已不可用。
77. **Windows/Linux 的 media_kit 在「暂停于 EOF」时不会上报 completed，播放键
    必须先暂停再回零**：用户暂停在最后一秒、mpv 已经停在 EOF 时，media_kit 的
    `pause()` 会关闭播放态广播（`isPlayingStateChangeAllowed=false`），
    `completed` 事件不会发出；此时 `processingState` 仍是 ready，只有位置停在
    曲末。直接 `play()` 在 EOF 不会重新出声，表现为「最后一秒暂停后再点播放没
    反应」；另外 just_audio 播完后 `playing` 仍为 true，`play()` 会被它自己
    直接返回。`LocalPlaybackService.toggle()` 因此同时用 `completed` 与
    「位置 ≥ 时长 - 250ms」判定曲末，并在 `_restartFromStart()` 里先 `pause()`
    再 `seek(0)`；回归用例见 `test/playback/local_playback_service_test.dart`。
78. **Windows/Linux 的 media_kit 播完可能不上报 completed（自然 EOF 或曲末
    解码错误），自动切歌必须另有兜底**：两种实测形态：
    ① mpv 到 EOF 后停在 keep-open 状态，`just_audio_media_kit` 是否把事件变成
    `ProcessingState.completed` 取决于内部播放列表下标 / `playlistMode` 条件；
    不满足时 `processingState` 仍是 ready、just_audio 的 `playing` 仍为 true、
    位置被插值钳在时长上。
    ② **tx / kw 的 FLAC 源文件最后一帧本身损坏**：独立 curl 下载与 App 缓存
    字节完全一致（`cmp` 无差异），MD5 与 CDN 返回的 `X-COS-META-MD5` 相同，
    `Content-Length` 也对得上，但 `flac -t` 在结尾报 `LOST_SYNC`——mpv 报
    `Error decoding audio` 并释放播放器（`processingState` 直接 idle），
    `completed` 永远不会到达。两种形态的用户表现都是「播到最后一秒停住、
    界面停在旧歌末尾、不自动下一首」（安卓 ExoPlayer 未表现为停播）。
    `LocalPlaybackService` 因此只对 Windows/Linux 增加两层兜底：
    - 位置兜底：位置流连续两次采样都停在同一个末位（时长 - 250ms 之后且不再
      前进）即视为播完；用户主动暂停时 `playing == false`、seek 会在
      `_seekPlayer` 里清空采样，都不会误判；
    - 错误兜底：订阅 `errorStream`，错误发生在「时长 - 3s」之内按自然播完处理
      （完成事件 / 单曲循环 / 自动下一首 / 定时关闭同一口径），更早的错误仍
      按播放失败上报。
    两层都走 `_handleTrackCompleted`。自动切歌前还会显式 `pause()`：自然播完
    后 just_audio 的 `playing` 仍为 true，不先暂停的话下一首的 `play()` 会被
    直接返回（与 #77 同源）。**源文件尾部损坏是上游 CDN 的文件问题，不是
    下载 / 缓存软件写坏**（缓存与独立下载 MD5 一致）；回归用例见
    `test/playback/local_playback_service_test.dart`。
    `just_audio_media_kit` 的 `MediaKitPlayer` 会在同一事件上先打一条带自动
    栈的 `SEVERE: ERROR OCCURRED: Error decoding audio.`；应用日志出口只过滤
    这条已知重复记录（控制台与文件日志同一判据），真实解码失败仍由播放层
    以 `molia.playback` WARNING 记录，避免合法故障被吞。
79. **只关 `AudioFocusGuard` 不能实现「其他应用出声时继续播放」**：
    `AudioPlayer()` 默认 `handleInterruptions: true`，just_audio 自己也会订阅
    `AudioSession.interruptionEventStream`，焦点丢失时直接 `pause()`。要让设置
    「与其他应用同时播放」即时生效，生产必须构造
    `AudioPlayer(handleInterruptions: false)`，由 `LocalPlaybackService` 统一处理
    焦点事件与耳机拔出（`becomingNoisyEventStream`），并自己补上
    「系统发回可续播结束事件 → 续播」的记账；否则开关看着生效、实际仍被
    just_audio 暂停。回归用例见 `test/playback/playback_core_test.dart`。
80. **audio_session 的 noisy receiver 只在持有音频焦点时注册**：插件在
    `requestAudioFocus` 成功后才注册 `ACTION_AUDIO_BECOMING_NOISY`，收到
    `AUDIOFOCUS_LOSS` 时内部 `abandonAudioFocus()` 会一并反注册。开启
    「与其他应用同时播放」后，焦点被别的应用拿走很常见（我们不暂停，插件
    仍会放弃焦点），此时再拔耳机 / 蓝牙断链就收不到
    `becomingNoisyEventStream`。`LocalPlaybackService` 因此额外订阅
    `devicesChangedEventStream`（Android `AudioDeviceCallback` / iOS 路由变化，
    均不依赖焦点），按 `audio_output_policy.dart::shouldPauseForDeviceRemoval`
    只对「非内置输出设备被移除」暂停：内置扬声器 / 听筒的移除通常意味着刚
    插上耳机，不能误停。两条路都走 `pause()`，重入无副作用；回归用例见
    `test/playback/playback_core_test.dart` 与
    `test/playback/playback_core_test.dart`。
81. **`M3ESideSheet` 不能直接包整页**：包内 header（标题 + 关闭）与 `Expanded`
    body 是固定的，页面再带 `Scaffold + M3EAppBar` 就是双层 chrome。二级页要
    提供 `embedded: true` 的正文；宽度用 `M3ESideSheetTheme.copyWith(width/maxWidth)`
    覆盖（包内 `resolveWidth` 会把宽度夹到主题 `maxWidth`，默认 400）；body 外包
    透明 `Material` 补 ink 祖先，键盘 bottom inset 由调用方补（M3E 宿主只处理
    系统栏）。
82. **`M3EDialog` 本体放不了页面型弹窗**：content 在 `SingleChildScrollView` 里，
    `SettingsPage` 的内部 `Navigator` / AI DJ 的 `ListView` 会被拉成一条长滚动。
    用 `M3EDialog.show(dialog: ...)` 只借路由（scrim / 弹簧 / `M3EDialogInset` 的
    键盘 + 系统栏处理），内容用 `PageModalCard`；`M3EDialogInset` 已对子树
    `removePadding` + `removeViewInsets`，页面 AppBar 不需要再改 safeArea。卡片
    底色用 `surface`（页面自带 Scaffold 的底色），不要用 `surfaceContainerHigh`。
83. **`M3EListReorderHost` 在当前 material_3_expressive 版本没有公开导出**：
    `M3EList(reorder: true)` 会二次包裹行并把行尾 `trailing` 换成拖拽把手。三处
    排序列表继续用 `ReorderableListView`（显式手柄 + `itemExtent`），已登记
    白名单；升级包版本时先复查导出列表再考虑迁移。
84. **`M3ETooltip` 没有 wait-duration API**：热力图格子需要 400ms 延迟（鼠标扫过
    不弹提示），继续用框架 `Tooltip` 并登记白名单；其余提示走 `M3ETooltip`。
85. **`M3EAppBar` 没有 `bottom:` 槽、actions 按 48dp/个预留、且不设置系统栏明暗**：
    壳层用 `ShellAppBar` 自拼 `Column`（M3EAppBar + 底部进度槽）并补
    `AnnotatedRegion<SystemUiOverlayStyle>`；整条工具条放进 title 槽，避免桌面
    可变宽窗口控件与 actions 预留宽度重叠。
86. **`M3EThemeData.fromMaterial` 不会把应用字体同步到 emphasized 字阶**：
    emphasized 是包内默认字体。必须走 `buildM3EThemeData`（`typography.apply(fontFamily...)`
    同时应用到 baseline / emphasized）；否则用户换字体后品牌名 / 播放页标题会
    掉回引擎默认字体。
87. **`BoundedSingleMotionController` 的输出会过冲，且 `forward` 只在对具体 bounded
    类型上可用**：`SingleMotionController.bounded(...)` 的静态返回类型是基类，拿不到
    `forward(from:)`；字段要写 `BoundedSingleMotionController`。弹簧逐帧模拟输出
    不 clamp，交给 `Curves` 前先 `clamp(0,1)`；收敛判定要用 `snapToEnd`（否则
    0.999… 会让 `progress < 1` 的分支残留）。
88. **本地库已切到 v2 基线：旧 `molia_database.sqlite` 是有意不读的**：当前库文件
    是 `molia_database_v2.sqlite`；`schemaVersion = 6` 是包含全部表的一次性 fresh
    基线，不保留增量迁移链与历史快照（`drift_schemas/molia/` 只有当前 v6），表结构
    见 `docs/architecture.md` §3。改表递增版本并更新基线后重生成对应快照，不写兼容迁移；
    同版本旧库直接打开保留数据，版本不一致时 `onUpgrade` 删除旧表并按当前基线重建。
    旧库文件保留在磁盘上，但不打开、不迁移；不要为它补迁移、兼容分支或
    「检测旧库」逻辑，需要旧数据时走 JSON 备份 / 跨设备同步重建。本地导入身份只认
    `file:<uuid>` 稳定 `localKey`，旧 `local:<路径>` 身份及其迁移 / 封面键清扫已删除
    （ADR-0021）。
89. **macOS 目标默认开 App Sandbox：网络 / 下载目录 / 自定义目录都靠 entitlements**：
    `macos/Runner/DebugProfile.entitlements` 与 `Release.entitlements` 必须保留
    `network.client`（音源 / 歌词 / 更新 / 同步）、`network.server`（局域网同步的
    入站端口）、`files.downloads.read-write`（默认 `~/Downloads/Molia`）与
    `files.user-selected.read-write`（另存为 / 选目录）。缺 `network.client` 时
    搜索与播放全部失败，但不会弹出权限提示（CFNetwork 直接拒绝请求）。
    已知限制：沙盒下「下载设置 › 自定义保存目录」通过 NSOpenPanel 获得授权，
    进程重启后授权失效（未做 security-scoped bookmark）；默认下载目录与同一次
    会话内选择的目录不受影响。macOS 不做应用内更新（ADR-0015），发布产物是
    ad-hoc 签名的 `-unsigned.zip`，首次打开需在「系统设置 › 隐私与安全性」放行。
90. **列表曲目读取失败后不能在每次 build 清错重试**：`CollectionSession.sync`
    每帧都会对当前列表调 `LibraryProvider.ensurePlaylistTracks`；如果 `ensure`
    每次都先删 `_playlistTracksErrors` 再重读，一次读失败就会变成
    「失败 → 清错 → loading → 再失败」的每帧死循环，页面永远转圈（导入 B 站
    收藏后切到新列表时出现过，Windows 上读取连接被占住）。错误必须保留到显式
    重试（`force`）或仓库变更事件；读取本身有 10s 超时兜底。新建列表的导入用
    `importTracks.created` 直接预置列表头 + 曲目缓存，页面不依赖导入后的读库
    （晚到的后台重载只做原地校准）。
91. **B 站 CC/AI 字幕未登录恒为空：buvid 也救不了**：`/x/player/v2` 匿名（带
    buvid、不带登录 Cookie）返回 `code: 0` 但 `data.subtitle.subtitles` 恒为
    `[]`；字幕列表必须带 B 站账号 Cookie（`SESSDATA`）。登录后字幕走
    `/x/player/wbi/v2`（buvid + WBI + 账号 Cookie），失败再退 unsigned
    `/x/player/v2`（账号 Cookie）；字幕 CDN 保持匿名，绝不带账号 Cookie。
    登录成功必须清 `BuiltinLyricDispatch` 的 `bili:` 取词缓存（包括缓存过的
    null），否则 5 分钟内当前曲目仍会回退网易云。完整备份默认导出全部类别与
    凭证（换机状态一致）；备份文件是明文 JSON，需要妥善保管。同步 / 备份的
    凭据默认随 `SyncCategory.credentials` 走。见 ADR-0016。
92. **`Canvas.drawImageRect` 把整张源图铺进正方形会拉伸封面**：海报头图是固定
    100×100（2x）方块，`drawImageRect(src: 全图, dst: 方块)` 会把 16:9 封面压扁。
    方形展示必须按 `BoxFit.cover` 语义先算居中裁切源矩形（`coverCropSourceRect`
    在 `lyrics_poster_service.dart`），不要直接铺满；UI 方形缩略图统一
    `BoxFit.cover`，查看原图走 `CoverViewer` 的 `BoxFit.contain`。
    `AppNetworkImage` 的解码也只给一个轴：同时给 `memCacheWidth` /
    `memCacheHeight` 会被 `ResizeImage` 当成精确目标尺寸，方形容器里的 16:9
    封面同样会被压扁。另：网络封面「保存原图」不要读 `ArtworkCache` 的缓存
    字节——缩略图路径会把原 URL 缓存键覆盖成缩小图，必须按原 URL 直连
    （`cover_bytes_downloader.dart`）。
93. **SharedPreferences 是整文件重写，不能放大对象 / 高频写**：`SharedPreferences`
    的每次 `setString` 都会重写整个 prefs 文件（Windows 上常见 `shared_preferences.json`），
    不是只改一个键。把整份播放队列（含每首音源 payload，大队列 MB 级）放在
    prefs、再按 1Hz 写进度，会让应用持续按 MB/s 写盘（Windows 大队列实测约
    2MB/s）。行为数据 / 会话 / 大 JSON 必须进 SQLite（`molia_database_v2.sqlite`）；
    进度这类高频小字段只 UPDATE 单行 cursor，且只在动作时写，不要用定时器
    周期性落盘。会话只写 SQLite；beta 不兼容历史数据，不保留旧 prefs 会话键
    的读取或一次性清理逻辑。
94. **搜索渠道要跟随全局唯一当前渠道，而不是在构造期固定**：组合根在首帧前
    构造 `SearchProvider`，那时通常只有 B 站同时具备搜索与原生取链，五个音乐平台
    要等 LX 脚本加载后才可搜索。`lib/providers/channel_selection.dart` 的
    `ChannelSelection` 是唯一渠道偏好（同时决定热榜 / 歌单与搜索），发现内容与
    搜索都订阅同一实例，页面 / Ctrl+F 只调 `select`，不要再手工同步两份 key；
    渠道晚到时按当前关键词补首屏，切渠道要清空旧结果并重搜。失效渠道的回退
    规则在 `ChannelSelection.ensureValid`，由资料页在音源就绪时触发；搜索侧保持
    失效 key、只清结果，不自动改搜其它渠道；有效 key 列表为空（音源未初始化 /
    脚本激活中）时不能回退。当前渠道不可搜索时不要偷偷回退去搜别的平台：发现页
    隐藏搜索 tab，Ctrl+F 显示「当前渠道不支持搜索」空态（见 ADR-0019）。
    descriptors 未变化时不得重复请求。
95. **全局快捷键必须给模态 / 焦点控件让位**：`HardwareKeyboard` 处理器在焦点分发
    之前执行，且所有处理器都会收到事件、返回值不短路。搜索遮罩打开时方向键 / Space /
    Enter 属于高亮移动与行激活，壳层不能同时执行播放 / 音量 / seek。这类键走
    `lib/services/key_claims.dart` 登记（与 `EscapeClaims` 同一套「登记常驻、判定
    现算」协议）：遮罩整窗登记，页面搜索结果区用 `KeyClaimScope` 在焦点进入时登记。
    新增模态或可聚焦控件时先想清楚哪些键归焦点，漏登记就会被全局快捷键抢走。
96. **输入法组合中不要抢 ↑↓ / Enter**：中文 / 日文输入法的候选词选择也使用方向键与
    回车。搜索遮罩的按键处理器在 `TextEditingValue.composing.isValid` 时必须整体放行，
    `onSubmitted` 也要做同样判断；否则候选词上屏会被当成提交 / 播放，用户会丢字或
    直接关掉遮罩。
97. **队列面板点行必须用真实队列下标，空态不能拿 `upNext` 是否为空当判据**：队列
    允许同一 `TrackId` 出现多次（加入队列不查重），按 id `indexWhere` 会把第 2 项
    解析成第 1 项；点击必须走 `upNextIndices` 的真实下标
    （`PlaybackProvider.playQueueIndex`）。同理，「当前队列为空」只在没有当前曲目
    时成立：最后一首、随机轮末、单曲循环都可能有当前曲目但 `upNext` 为空，空态要
    按 `hasTrack` + 模式分支（列表循环 / 单曲循环 / 随机恢复态各有自己的说法）。
98. **`testWidgets` 里不要触发真实平台通道 / 文件 IO**：假时钟下 path_provider
    这类平台通道的回复要走真实事件循环，测试体 `await` 它永远等不到。AI 推荐
    历史改成文件后端后，`setEnabled` / 删除历史在组件测试里直接挂住（整套表现
    为卡住或「did not complete」）。组件测试用
    `test/support/ai_dj_test_support.dart` 的 `testAiRecommendationStore`
    （显式声明没有文件目录，批次退回已 mock 的 SharedPreferences）。由界面发起
    的 unawaited 存储动作也要留足「真实事件循环 + 假时钟」交替轮次
    （`settleAction` 循环推进），单轮 `runAsync` 只推开第一层 await。
99. **切歌先 `stop()` 旧源后，新源未落位时不能直接 `play()`**：just_audio 的
    `stop()` 会保留当前 audio source；取链失败或用户在装载期间点播放时，
    `play()` 会把停掉的旧曲目重新拉起来，界面却已经显示新曲目。
    `LocalPlaybackService` 用 `_sourceUnloaded` 标记这个空窗：装载中忽略播放键，
    装载失败后按当前曲目重新取链；音频焦点归还的自动续播也跳过。手动切歌在
    `_playIndex` 取链前先 `_player.stop()`（同时完成暂停与卸载），音质切换与
    曲末自动切歌不额外卸载。回归用例见
    `test/playback/local_playback_service_test.dart`。
100. **APK 与 AAB 必须复用同一份 AOT，且不要给 gen_snapshot 加 `--strip`**：
    release 构建先 `flutter build apk --split-per-abi`，再 `flutter build appbundle`；
    两次命令必须使用完全相同的 `--target-platform` / `--obfuscate` /
    `--split-debug-info`，Gradle 的 `compileFlutterBuildRelease` 才会 UP-TO-DATE，
    AAB 不再重新编译 3 个 ABI（实测 173s → 28s）。APK 侧不要加
    `--extra-gen-snapshot-options=--strip`：gen_snapshot 提前 strip 后 AAB 里
    生成不出 `libapp.so.sym`，`flutter build appbundle` 的符号校验会直接失败。
    AGP 打包 release 时本来就会 strip 原生库，去掉该参数后 APK 里的 `libapp.so`
    体积实测不变；AAB 因开启 Dart obfuscation 反而从 98.5MB 降到 90.1MB。
101. **恢复态随机播放不能把洗牌排列留空**：`PlaybackSessionCoordinator` 装载恢复态
    时必须生成并持有一份会话内洗牌顺序（当前曲目置首，不落盘），恢复快照的
    next / upNext 与恢复播放共用这一份。留空会让播放页右侧「下一首」首帧为空；
    点播放后 `LocalPlaybackService` 重新洗牌，live 快照突然有了 next，
    `lib/widgets/player_cover_deck/deck_visual_state.dart::_refreshIdleSlots` 把 null → 非空视为槽位身份变化，启动
    180ms 交叉淡化且过渡期以当前封面作占位——冷启动表现为封面「先空、再出现
    当前封面副本、最后淡成真正的下一首」。正确做法：协调者
    `_ensureRestoredShuffleOrder` 按会话队列长度生成，`PlaybackRequest.shuffleIndices`
    把它交给 `LocalPlaybackService.playTracks` 复用；恢复态追加 / 移除队列项时同步
    `extend` / `removeIndex`，模式切换时清空让 publish 重新 ensure；顺序不落盘
    （每次冷启动仍是新的一轮随机顺序）。回归用例见
    `test/playback_session_test.dart` 的「恢复态 shuffle → 恢复播放」。

102. **Linux MPRIS（`flutter_media_session` 3.3.2）的能力位与播放模式写入**：
    插件 Linux 实现的 `CanPlay` / `CanPause` / `CanSeek` / `CanGoNext` /
    `CanGoPrevious` 只在 `updateAvailableActions` 后按动作名刷新（3.3.2 起
    `CanPlay` / `CanPause` 成对，`CanSeek` 只认 `seekTo`），且 `CanGoNext` /
    `CanGoPrevious` 默认 false——handler 的 action 集合必须包含对应名字，否则
    KDE / GNOME 的媒体控件会变灰。`LoopStatus` / `Shuffle` 只在 action 集合含
    `repeat` / `shuffle` 时可写；Molia 不下发这两个名字，因此它们是应用侧模式
    的只读镜像（写入被插件回弹）。即使收到不带目标值的 `repeat` / `shuffle`
    动作也**不**当 toggle 猜测（也不能绕过 `PlaybackCommandPort`），切换仍走
    应用内 / Android 通知动作。
    3.3.2 起 Linux `GetPosition` 按单调时钟与播放速率插值，位置跳变 >1.5s 发
    `Seeked`；handler 因此与 Android 一样关闭 Linux 周期 state 更新，只在真实
    seek / 切歌 / 状态变化时下发。3.2.0 的 Linux `Seek` / `SetPosition` 曾丢位置
    （插件发顶层 `positionMs`，Dart 通道只读 `args`，handler 收到 null 忽略）；
    3.2.1 已修：Linux 改发 `args`，Dart 同时兜底读 `positionMs`。验证证据见
    Molia #58 与上游
    [wyrindev/flutter-media-session#62](https://github.com/wyrindev/flutter-media-session/issues/62)。
    身份：`FlutterMediaSessionBackend` 在 Linux 激活前
    `setAppId('top.stillmisty.molia', displayName: 'Molia')`，与已安装
    `.desktop` 的 `DesktopEntry` 对齐；总线名是
    `org.mpris.MediaPlayer2.<prgname>.instance<pid>`。

103. **Windows 原生 `WM_CLOSE` 不经过 nativeapi 的 `SC_CLOSE` 拦截**：任务栏
    「关闭窗口」、`Process.CloseMainWindow()` 等路径发的是 `WM_CLOSE`，
    nativeapi 0.5.10 的关闭 veto 只覆盖 `SC_CLOSE`（实测会直接退出，绕过
    「关闭到托盘」）。`windows/runner/flutter_window.cpp` 在 Flutter 插件处理
    之后把 `WM_CLOSE` 经窗口通道 `closeRequested` 转发给 Dart，与
    `WindowCloseRequestedEvent` 共用 `WindowChrome` 的关闭策略；真正退出时
    runner 的 `destroy_pending_` 放行默认窗口过程。关闭策略本身还要求托盘图标
    已创建（`AppTray.isActive`）且有宿主，否则退回退出；异步等休眠帧期间用户
    可能从托盘恢复，隐藏前要重新确认 `AppPresence.isTrayHidden`，关闭流程用
    `hideIfTrayHidden()` 只消费该状态，不能自己把窗口藏回去。

104. **系统退出请求不能在落盘前放行，也不能在销毁窗口时全部取消**：
    macOS Cmd+Q / Linux 应用 quit 走 `AppLifecycleListener.onExitRequested`。
    落盘期间必须返回 `AppExitResponse.cancel`，否则进程会在会话 / 统计写完前
    退出；但 `WindowChrome.quit()` 关闭窗口会再触发一次原生终止请求，此时
    必须返回 `exit`，否则退出流程会被自己取消，留下无窗口进程。实现用
    `AppQuitController` 的 saving / exiting / done 三段 + 单一 in-flight
    future；提交失败复位到 idle 允许重试。回归见
    `test/app/shell_test.dart`。

105. **汽水音乐（qs）搜索走车机开放平台匿名接口，旧 PC 搜索匿名返回空**：
    旧 `/luna/search/track`、`/luna/pc/search/track` 匿名请求实测返回 `200` +
    `Content-Length: 0`（`/luna/search/artist` 返回 `extra.empty_search`），不是
    「没有结果」；单曲 / 歌手搜索改走车机开放平台
    `POST open.douyin.com/api/luna/v1/platform/search/`（`search_type=track|artist`），
    匿名可用、无需签名 / 登录，需带公开车机客户端参数（`aid=765213`、
    `app_name=luna_music_car`、`version_name=1.1.35` 等）与 `_timestamp` / `_nonce`，
    `search_id` 为随机 UUID，返回信封 `err_no=0` 的 `data.result_groups`；
    游标 `next_cursor` 以 20 递增，搜索的 `count` 仍被忽略。
    `BuiltinTransport` 对空 body 抛 `BuiltinHttpException` 且不重试，所以 `QsApi` 自己
    按重试预算重试（搜索 5 次，其余 3 次），正常的空结果（`extra.empty_search`）仍按
    「平台返回空」处理。
    另外匿名播放只有试听：`/luna/h5/seo_track` 的 `track_player.video_model` 对会员
    曲目只给 30 秒变体（`video_duration` ≈ 30s），免费曲目才是整首；渠道因此**不声明
    原生 `resolve`**，完整取链交给用户安装的 LX 音源脚本，与网易渠道同一模式。
    评论接口的 `group_type` 必须是数字 `1`（传 `track` 会 `ERR_INVALID_PARAM`）。

106. **内容边缘渐隐必须画在可点浮层之下**：`ScrollEdgeFade` 是 surface 渐变覆盖层，
    叠在页面级 Stack 上会盖住整块内容——播放页底部那条会把右下 `M3EFabMenu` 的
    下缘刷成半透明 surface（FAB 在 `LyricsWidget` 内部，页面级覆盖层永远在它上面）。
    底部渐隐因此放在 `lyrics.dart` 的 Stack 里、快捷操作 `Positioned` **之前**
    （先绘制），只压歌词不压胶囊；不要在 `nowplaying.dart` 再叠一条页面级底部渐隐。

107. **钉住表头的下缘渐隐要做在表头盒子里**：viewport 里先注册的 sliver 后绘制，
    `SliverPersistentHeader(pinned)` 因此盖在后面的列表之上；把 `extent + 12` 里的
    12dp 留给 `ScrollEdgeFade(edge: top)` 放在盒子底部，行滑进表头下方时正好淡出，
    未钉住时这条带子压在页面 surface 上不可见。不要改成页面级 overlay：未钉住
    （封面头还在视口里）时 overlay 会压住封面头，靠 `overlapsContent` 回传再驱动
    overlay 又需要额外一层 post-frame 通知，收益不值。

108. **预测返回的「慢拖不动、松手直接返回」先查 detector 是否被打断**：
    跟手预览只由共享 Page Deck builder（`lib/theme/page_deck_transition.dart` /
    `lib/theme/page_deck_route_transition.dart`，ADR-0048 / ADR-0050）插入的 detector
    提供；视觉按酷安实测横滑规格（顶页 `offsetX = direction×width×p` 1:1 整屏
    横滑、过渡期间恒定裁剪设备圆角或 32dp 回退；父页 `-direction×width×0.25×(1-p)`
    视差 + 主题 scrim `0.5×(1-p)`；提交约 300ms 滑到满宽无淡出），程序化 push /
    pop 共用同一横滑模型 320ms（不再使用 FadeForwards）。预测手势的
    `touchOffset` 是 Android 物理像素：进度 p 必须用绝对物理触摸位置除以
    `逻辑宽 × dpr` 并加上路由区域物理左边界（弹层 / 宽屏卡片不假设 left=0），
    不能用 `touch - startTouch`（会丢 start 非零段且被 dpr 放大），也不能用
    系统 progress（真机手指停住时仍缓慢增长）；无 touchOffset 才退回 progress。
    退场视觉方向只看 `Directionality`（LTR +1 / RTL -1），`swipeEdge` 只决定
    p 从左缘还是右缘归一化；右边缘 LTR 触发仍向右退场、父页仍从左侧露出。
    主题在依赖包默认 map 上
    只覆盖 Android（不要手写平台子集），升级依赖后用
    `test/theme/predictive_back_cases.dart` 确认 Android 仍挂载
    `PageDeckTransitionsBuilder` 且提供 `delegatedTransition`。
    提交时框架会把路由控制器从 `upperBound` 重新 reverse，不要在过渡里直接读
    `route.animation` 做提交落定；预测期间由 `PageDeckSession` 同帧驱动顶页与父页，
    否则会看到松手瞬间顶页回跳 / 父页闪现。每条路由的过渡包装必须透明：在顶页
    entry 上铺全屏不透明 `ColoredBox` 会把 Navigator 下层父页整个盖住；弹层承载
    表面只在 `ModalPageNavigatorShell` 的 Navigator 外层兜底一次，父页 scrim 必须
    放在父页位移同一可视层内，否则会压到父页范围之外。
    `NavigatorObserver.didStartUserGesture`
    里任何异常都会让 `handleStartBackGesture` 提前退出，观察者不会被登记，
    后续 progress 全部丢给 `handlePopRoute`，表现与「没开预测返回」完全一样；
    Hero 在低层路由未布局时测量 `RenderBox` 抛断言是已知来源
    （flutter#194447，Android 17 实测），SnackBar 自带的 Hero 同样参与。
    排查顺序：`test/misc_test.dart`（含 theme 聚合）先验证主题 builder 与 Hero +
    SnackBar 回归；真机抓 `CoreBackPreview ... mIsAnimationCallback=true` 与 debug
    日志里的首次异常；不要给 NavigatorObserver 加可能抛异常的副作用。

    真机还要先确认 progress 有没有真的到 Dart：部分 OnePlus / ColorOS 机器
    （本项目实测 PLQ110 / Android 17）只派发 `startBackGesture` + 几条
    `progress=0` 的 update 就 commit，系统只画返回箭头、页面不动。同机原生应用
    正常、Flutter 应用（Molia、PiliPlus，targetSdk 36 / 37 都试过）都不行；
    Flutter 的 `isButtonEvent` 只认 `progress == 0 && touchOffset == Offset.zero`，
    这种事件 touchOffset 非零，于是被当成真手势 seek 到 1，视觉上就是「有箭头、
    不动」。上游同源问题 flutter/flutter#185257（OnePlus，closed 未修，社区结论是
    OEM 派发畸形 / 重复 back 事件），三键导航的 progress=0 序列见 #183635。
    Android 15+ 还有另一条 progress=0 路径：系统给 DecorView 窗口加上
    `PRIVATE_FLAG_APP_PROGRESS_GENERATION_ALLOWED` 后就不再用回调下发进度，
    默认以为应用会从收到的触摸事件自行计算；ColorOS 17 拦走触摸事件，应用
    永远收不到进度。`MainActivity.restoreSystemBackProgress` 在窗口 attach 后把
    `window.attributes` 原样写回一次，让 `ViewRootImpl` 覆盖掉这个私有标记，
    系统恢复用自己的 `BackTouchTracker` 下发进度（COUI 在 Android 17/ColorOS 17
    上验证过同一做法）。不要用修改主题 / 弹层宿主或伪造 progress 的方式规避。

109. **隐藏标题栏后必须把最大化键矩形报给原生，否则 Win11 贴靠布局消失**：
    自绘标题栏（`TitleBarStyle.hidden`）把系统最大化键一起隐藏，Windows 只在
    `WM_NCHITTEST` 命中最大化键区域返回 `HTMAXBUTTON` 时才弹贴靠网格 / 让
    Win+Z 有锚点。矩形由 `MaximizeButtonSnapRegion` 在布局后按帧测量（逻辑
    像素、相对内容区左上角），经 `WindowChrome.setMaximizeButtonBounds` 上报；
    不要改成 build 时读一次常量：窗口缩放 / 顶栏内容变化只触发布局，不触发
    该 widget 的 build。非 Windows 与无原生窗口时是空操作（构建期调用不会
    碰测试环境，见 #30）。另：最小窗口宽度必须 ≤500 epx（当前 480），否则
    网格弹出来窗口也塞不进贴靠区。

110. **`ShowWindow` 不会把窗口跟到当前虚拟桌面**：窗口只在创建时归属当时的
    活动桌面；关闭到托盘后用户切桌面，再 `ShowWindow` 窗口仍留在旧桌面，
    表现就是「点了托盘没反应」。显示前必须走 runner 的
    `ensureOnCurrentDesktop`（公开接口 `IVirtualDesktopManager`）：不在当前
    桌面时用一个 1×1、屏幕外、`WS_VISIBLE` 的探针窗口拿当前桌面 GUID，再
    `MoveWindowToDesktop`；探针窗口必须可见（隐藏窗口拿不到桌面 ID），用完
    立即销毁。失败（远程桌面 / 虚拟桌面服务不可用）必须静默并保持原显示
    路径，不能阻断托盘恢复。按桌面分组的位置只是设备本地缓存，桌面 GUID
    在桌面删除后失效，靠上限淘汰 + 最近分组兜底。

111. **取链的「重试 / 硬预算 / 直链有效期缓存」是三层独立概念，改一层要看另两层**：
     `resolve_policy.dart` 只决定「失败后还发不发第二次请求」（仅 network / timeout /
     rateLimited / scriptError / engineRestarting 且 `retryable`，最多 2 次尝试）；
     `CatalogService.resolveBudget`（25s）是单曲取链的墙钟上限（含退避，每次尝试只拿
     剩余预算当超时提示并叠加 `.timeout`）；`RequestCache.ttlFor` 决定「结果能缓存
     多久」（平台 `expiresIn` 再减 60s 安全余量，剩余 ≤60s 时本次可用但不入库）。
     常见改坏方式：把退避时间算进缓存寿命、或让第二次尝试重新拿满额超时（总耗时
     翻倍）。`LxResolveRejectedException`（脚本返回空串）归为 notFound，**不会**原地
     重试，交给 `SourceManager` 降档。
     观测入口：问题排查 › 导出诊断信息（报告预览 / 复制 / 保存）的 `Resolve metrics`
     段（`ResolveMetrics`：链接请求 / 缓存命中 / 重试 / 失败（按 FailureKind 分类）/
     预算超时）。只在内存、重启清零；只存数字与失败类别，不存 URL / payload /
     headers，可安全进诊断包。口径：请求数
     按入口计（单飞等待也算缓存命中），成功 / 失败按**真实取链**计，所以并发合并时
     请求数 > 成功数 + 失败数；预算超时按**截断次数**计（重试后最终成功的也算），
     因此它不要求出现在失败分类里，可能大于 timeout 类别的失败数。

     弱网 / 过期直链夹具（`seed.sh mock-source --fault ...`，默认 none 行为不变）：
     - `--fault retry`：脚本首次 `musicUrl` 返回空串（宿主抛
       `LxResolveRejectedException` → notFound → 降档 / 换档），第二次给地址；
       计数器在脚本实例内，引擎重启后重新从「首次」开始；
     - `--fault slow [--delay-ms N]`（默认 2000）：`musicUrl` 延迟 N 毫秒再返回；
       N 调到 >25000 才能看到 25s 硬预算与导出报告里的超时计数；
     - `--fault expire [--expire-after N]`（默认 20）：静态 `http.server` 做不到
       「同一链接几秒后 403」，改用 `tool/agent/mock_source_server.py`（只用标准库，
       按 `?token=` 从该 token 首次请求起计时，超时返回 403）。端口必须独占；
       取链缓存默认 10min，所以过期后重播会**先命中旧链接** → 403 → 播放失败恢复
       重新取链拿新 token，这正是要验证的链路。
     手工验证（Linux 桌面）：`tool/agent/seed.sh linux mock-source --fault expire`
     → 播 mock 曲目 → 等过 `--expire-after` 秒 → 暂停再播放（或清该曲目缓存后重播）
     → 诊断页出现失败 / 链接请求增长。切回默认：再跑一次不带 `--fault` 的
     `mock-source`，脚本会先停掉自己上次起的服务再起静态服务（两种实现不能复用同
     一个端口上的旧进程，否则 expire 会静默失效）。

112. **Android 的 `didHaveMemoryPressure` 不是真低内存信号，别拿它做缓存清理依据**：
     Flutter 3.50 的 `FlutterActivityAndFragmentDelegate.onTrimMemory` 把所有
     `level >= TRIM_MEMORY_RUNNING_LOW(10)` 都映射成 `didHaveMemoryPressure`；
     Android 14+ 实际只送 `TRIM_MEMORY_UI_HIDDEN(20)` / `TRIM_MEMORY_BACKGROUND(40)`，
     所以普通退后台 / 回前台都会触发一次「低内存」。要按 level 过滤就在
     `MainActivity.onTrimMemory` 里拦：`level < UI_HIDDEN` 才 `super`，其余手动转
     `renderer.onTrimMemory` / `platformViewsController.onTrimMemory`（别丢掉 GPU /
     纹理回收）。Dart 侧的 1s 去抖 + 退后台过渡窗口只能兜底，挡不住后台停留超过 2s
     的 `BACKGROUND` 信号。诊断包里 224 次「系统低内存」对应 199 次退后台、实际清理
     76 次就是这么来的。

113. **iOS 上「先配置 category、后激活」与「先激活、后配置」是两种效果**：
     `AVAudioSession.setCategory` 只改配置，`setActive(true)` 才真正占用音频；
     但反过来在激活之后改 category / options 时，`mixWithOthers` 等选项不会
     自动应用到**已经激活**的会话。`flutter_media_session` 的 Darwin 后端在
     `activate()` 里先 `setCategory(.playback, mode: .default)` 再
     `setActive(true)`，会覆盖 `audio_session` 之前配置的 `mixWithOthers`；
     只调用 `audio_session.configure()` 而不重新激活，设置看起来生效、冷启动
     后实际仍会打断其他应用。Molia 的口径是：媒体会话激活成功后由
     `AudioSessionLifecycle.onSystemMediaSessionActivated` 重新配置，再在空闲
     时带 `notifyOthersOnDeactivation` 释放（ADR-0035）。排查时先看调用顺序，
     不要只查「配置写没写」。

114. **系统媒体会话插件从不释放音频会话，别指望它收尾**：
     `flutter_media_session` 的 `activate` 会在 iOS 主动 `setActive(true)`，
     但它的 `deactivate` 只拆远程命令 / Now Playing，不调用
     `AVAudioSession.setActive(false)`；`just_audio` 也只在 `play()` 里激活、
     从不释放。两者叠加的结果是「只打开应用就占音频、暂停后永不归还」。因此
     Molia 把激活 / 释放收进 `PlatformAudioPort` + `AudioSessionLifecycle`
     唯一拥有，`just_audio` 构造固定 `handleAudioSessionActivation: false`；
     停止 / 退出直接释放，暂停 20 秒宽限后释放，中断暂停必须等守卫结算（提前
     放弃焦点会让 Android 收不到 gain，通话结束后无法自动续播）。改动这段时
     不要给媒体会话后端加第二套激活 / 释放逻辑。

115. **Windows 的 `IMMNotificationClient` 回调不在窗口线程**：拔耳机 / 蓝牙断开时
     COM 会把 `OnDeviceRemoved` / `OnDefaultDeviceChanged` 投递到任意 worker
     线程，回调里直接调 Flutter 通道、读界面对象或长时间枚举设备都是崩溃 / 卡顿
     风险。Molia 的回调只登记待处理设备 id 并 `PostMessage`；窗口过程收到私有
     消息后再做 `GetDevice` / `GetState` 存活判断与 `outputLost` 调用
     （`windows/runner/audio_output_watcher.*`）。只在窗口与通道创建之后注册；
     `OnDestroy` 必须先 `UnregisterEndpointNotificationCallback` 再销毁引擎，
     否则析构期仍有回调，而 `CoUninitialize` 还在更外层。

     **role 要跟播放后端一致**：mpv 的 `ao_wasapi_changenotify.c` 只接受
     `eMultimedia`（`role != eMultimedia` 直接返回），所以默认设备查询必须
     优先 `eMultimedia`、再退回 `eConsole`，`OnDefaultDeviceChanged` 两个 role
     都接收；只跟 `eConsole` 在 role 默认值不同的系统上会跟丢耳机拔出。

     **lifetime 归窗口**：`RegisterEndpointNotificationCallback` /
     `Unregister` 不会调用客户端的 `AddRef` / `Release`（MS 文档明确由调用方
     持有），对象归 `FlutterWindow` 的 `unique_ptr`。`Release` 只能递减计数、
     绝不能 `delete this`，否则未来一次 Release 会与 unique_ptr 双重释放。
     `window_` 由窗口线程写、COM 回调线程读，必须是 `std::atomic<HWND>`；
     `on_output_lost_` 只在窗口线程调用，可以保持普通成员。

116. **CoreAudio 的 property listener block 不保证主线程，移除也要在主队列**：
    `AudioObjectAddPropertyListenerBlock` 用 `DispatchQueue.main` 投递，但回调
    注册本身来自 HAL；不要在 block 里直接做 Flutter 调用以外的长操作。默认输出
    变化时先比较新设备与上一台，只有旧设备 `DeviceIsAlive == 0` 或新默认未知才
    上报「输出丢失」；两台存活设备之间的主动切换必须继续播放。退出时用保存的
    block 与 address 调 `AudioObjectRemovePropertyListenerBlock`，不要依赖
    AppDelegate 析构顺序（macOS 的 `applicationWillTerminate` 是最后一个可靠
    时机）。

117. **`pactl subscribe` 是可选工具，子进程必须收干净**：Flatpak / 精简容器里
    没有 `pactl`，声音服务器重启会让 child 直接退出；这些都不是播放错误，不能
    弹 UI、不能重试风暴。Linux watcher 只在 `remove` 的 sink id 等于跟踪的默认
    sink 时暂停（`remove` source / sink-input 不是输出丢失），`new` / `change`
    只刷新 id→name 与默认名；解析器 `pactl_sink_events.dart` 必须对损坏行 /
    CRLF / 超大 id 返回 null 而不抛异常。dispose 要 `kill()` 后 `await exitCode`
    并关闭 stdout / stderr；`_disposed` 之后晚到的行必须忽略，否则退出路径会
    在端口销毁后继续触发暂停。

118. **Windows 音量合成器的名字来自 `JustAudioMediaKit.title`，不是应用显示名**：
    `just_audio_media_kit` 在创建播放器 / 初始化时读取这个静态值标记音频会话，
    默认值是插件名 `JustAudioMediaKit`。Molia 在
    `desktop_audio_init_io.dart` 的 `ensureInitialized()` 之前固定设为品牌名
    `Molia`（与 AUMID、可执行文件元数据、Linux `.desktop` 的 `Name` 同层）。
    改应用内可自定义显示标题不会影响它；`media_kit` 也不会热更新已有播放器，
    要联动是另一次改动。排查混音器名称时先确认这行仍在初始化之前。

119. **source_gen 会删除与手写文件同名的 `foo.g.dart`**：build_runner 的
     source_gen 把 `foo.g.dart` 当成 `foo.dart` 的生成输出；手写一个
     `foo.dart` 和生成器产出的 `foo.g.dart` 放在同一目录时，下一次
     build_runner 会把 `.g.dart` 判成陈旧输出并删除（阶段 2 在
     `lib/platform/android/` 踩过：`system_interop.dart` 适配器与 JNIgen 的
     `system_interop.g.dart` 同名，生成绑定被删到重新生成才恢复）。规则：
     生成物 `foo.g.dart` 的 basename 不能被任何手写 Dart 文件占用；薄适配器
     用 `<source>_adapter.dart` 命名（现在就是 `system_interop_adapter.dart`），
     新增 JNIgen / FFIgen / Pigeon 输出前先检查同目录有没有同名手写文件。

120. **桌面歌词悬浮窗必须由进程级 owner 持有并随引擎释放**：
     `TYPE_APPLICATION_OVERLAY` 窗口挂在进程级 `WindowManagerGlobal` 上，
     Activity / FlutterEngine 销毁不会自动移除。`LyricsChannelHandler` 如果
     每个引擎 new 一个 controller 且不 dispose，旧窗口会停在旧歌词上，新引擎
     再建一个就是「上一句还在、下一句叠在上面跟着进度走」的双窗口叠字。
     规则：窗口所有权统一走 `LyricsOverlayHost`（acquire 时销毁旧 controller，
     release 只销毁自己持有的那个）；`LyricsChannelHandler.dispose()` 收窗并
     注销屏幕 receiver / 音频回调；`MainActivity.cleanUpFlutterEngine()` 与
     `onDestroy()` 都要调用（幂等）。controller 用 `applicationContext`，不要
     持有 Activity。不要用「进程被杀窗口自然消失」兜底：进程可能在后台存活
     很久，用户会一直看到旧歌词。

121. **桌面歌词的行过渡正确性不能依赖动画回调，空内容要走显式清空**：
     `ViewPropertyAnimator.withEndAction` / `postDelayed` 在窗口不可见、系统
     暂停动画时都不保证执行；只靠它们移除旧列，旧句会和新句一起留在视口里。
     过渡必须集中成一个显式句柄（旧列 / 新列 / 清理 Runnable / 开始时刻），
     任何 content / config / freeze / detach 操作前同步 `finishRoll()`，帧循环
     再按超时兜底；收尾后强制视口只剩当前内容列。另外「空行」不能用一版空
     文本 update 碰运气：间奏空行（`hasCurrentLine=true` 且 `line=''`）、暂停
     clear、无歌词隐藏都应走 `desktop.clear`，同步移除全部内容列；`clear`
     不能只把 `line` 置空，否则随后的 `setConfig` 会拿旧的 `current` 把上一句
     重新画回来。重复文本的副歌还要带 `trackId + lineIndex` 行身份，否则
     「结构相同」快路径会吞掉换行与高亮重置。

122. **`flutter clean` 会删掉 native assets 预编译缓存**：
     `.dart_tool/hooks_runner/` 是 native assets 的 build hook 产物，`flutter clean`
     连 `.dart_tool/` 一起删。Android / iOS 已在 `pubspec.yaml` 配置
     `hooks.user_defines.cnativeapi.skip_platforms: [android, ios]`，不再为移动端
     编译 cnativeapi；但 host 侧 `flutter test` / 桌面构建仍会重编 cnativeapi，
     受限网络下 sqlite3 预编译库也要重新下载。日常清理用
     `dart run tool/agent/cli.dart clean`（`--deep` / `--full` 逐级加严），不要
     直接 `flutter clean`。附带坑：`--no-pub` 会跳过插件注入，debug/test 之后
     留下的 `GeneratedPluginRegistrant.java` 带 dev-only 的 `integration_test`，
     紧接着 `flutter build apk --release --no-pub` 会因包不存在直接失败；release
     构建不要加 `--no-pub`。

123. **壳层 / InheritedWidget 不要用原始像素宽做通知判据**：桌面拖窗口时窗口宽
     每个像素都在变。把 `windowWidth` / `windowHeight` 算进 `AdaptiveLayout`
     的相等性或 `DesktopLayout.updateShouldNotify`，会让壳层与可见页（收藏正文 /
     搜索结果 / 曲库详情）逐像素重建；`MyApp.build` 里直接
     `AdaptiveLayoutScope.scope(context)` 也会把 `MediaQuery.sizeOf` 的依赖挂在
     整个壳层上。统一走：
     - 结构判据（`layoutType` / `horizontalPadding` / `isLargeScreen` / 表格列）
       只按档位 / 阈值通知：`AdaptiveLayoutScope.host`、`DesktopLayout.host`、
       `ViewportClassScope.host`；
     - 真正连续的尺寸用局部 `LayoutBuilder` 读约束（如桌面播放页左栏宽）；
     - 壳层里个别读窗口尺寸的槽位（搜索条占位）用 `Builder` 收窄订阅范围。
     阈值与档位的回归用例在 `test/app/adaptive_layout_cases.dart`
     （「窗口逐像素变化不通知」组）。

124. **Windows 上 UDP 绑定 47825 失败多半是保留端口段，`joinMulticast` 的
     10022 也只影响单个接口**：日志 `UDP 绑定 0.0.0.0:47825 失败
     （errno=10013 WSAEACCES）` 常见于 Hyper-V / WSL / Docker 预留的端口段，
     不代表端口被别的进程占用；Molia 退到系统分配端口属预期行为，排查用
     `netsh int ipv4 show excludedportrange protocol=udp` 看保留区间。另一类
     `joinMulticast(interface)` 报 `WSAEINVAL 10022` 表示该接口（tun / Hyper-V
     虚拟网卡 / 瞬时没有地址）不支持加组，只影响该接口的组播接收，默认接口
     仍可用；支持包里看到它不要当故障。

125. **系统应用会话音量是用户音量唯一层，挂接切换必须先会话、后播放器**：
      Windows WASAPI 应用会话（`ISimpleAudioVolume`）与 Linux `sink-input` 只承载
      用户基值 / 静音；播放器只承载 `包络 × duck`。未挂接时必须回退播放器写
      `(muted ? 0 : base) × 包络 × duck`，否则「始终可调可静音」失效；未挂接回退
      路径收到外部变化也要重写播放器有效音量。挂接 / 新会话出现时先写会话音量 /
      静音并等实际生效，再撤播放器基值；反过来会有一瞬间会话 100% × 播放器 100%
      的爆音。写入期间目标可能被用户 / 外部事件改掉：挂接前要重新核对并重写最新
      目标，不能用旧目标挂接。断开时立即把基值乘回播放器。外部混音器变化经
      `appVolumeChanges` 单向回 provider，provider 只更新状态 / 持久化（先发布
      独立音量通道与落盘再等后端写，滑杆不被 Linux 写会话延迟拖慢），绝不调用
      `setOutputVolume` 回写会话，否则成环。Windows `OnSessionCreated` 要在回调线程
      先按进程 PID 过滤，避免别的应用新会话反复重挂并重放目标覆盖外部改动；
      `OnSimpleVolumeChanged` 在窗口线程重读实际值并与目标比对过滤自写回声，且同一
      轮同时有外部音量事件与刷新时先消费外部改动再刷新（否则刷新重放旧目标会吞掉
      外部改动）。Linux `pactl` 解析必须固定 `LC_ALL=C` / `LANG=C`，
      `set-sink-input-mute` 参数是 `1` / `0` 不是 `yes` / `no`，写入串行 +
      latest-wins 合并拖动（不要每帧 spawn），读数按 `2/65536` 容差并跳过写入代次
      变化中的刷新，新建 sink-input 默认 100% 要重放目标而不能当外部变化；查询失败
      保留上一次挂接状态（真正的消失由成功空列表 / remove / subscribe 终止处理）。
      两个 watcher 共享一个 `pactl subscribe` 子进程，先完成双方初始快照再启动
      subscribe（#117 / ADR-0036），dispose 收干净并忽略晚到行；`pactl` 缺失 /
      无服务 / 服务器重启统统静默降级为未挂接。

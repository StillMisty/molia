import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:logging/logging.dart';
import 'package:nativeapi/nativeapi.dart'
    show
        Application,
        TitleBarStyle,
        Window,
        WindowCloseRequestedEvent,
        WindowEvent,
        WindowManager,
        WindowMaximizedEvent,
        WindowMinimizedEvent,
        WindowMovedEvent,
        WindowResizedEvent,
        WindowRestoredEvent;
import 'package:nativeapi_flutter/nativeapi_flutter.dart'
    show RectToNative, RectangleToRect, SizeToNative;

import '../app_presence.dart';
import 'display_areas_io.dart';
import 'window_bounds.dart';
import 'window_bounds_store.dart';
import 'window_settings.dart';

/// 桌面（Linux / Windows / macOS）：nativeapi 窗口实现。
///
/// 原生 API 只在 [isSupported] 为真时调用：其余平台（Android / iOS）没有桌面
/// 窗口，[WindowChrome] 的初始化与窗口监听都是空操作。
///
/// 标题栏口径按平台分开：Linux / Windows 隐藏原生标题栏、由 UI 自画窗口按钮
/// （[usesCustomTitleBar]）；macOS 保留原生标题栏与红绿灯（系统习惯），窗口
/// chrome 只负责几何记忆 / 隐藏 / 恢复 / 退出。
class WindowChrome {
  WindowChrome._();

  static bool get isSupported =>
      Platform.isLinux || Platform.isWindows || Platform.isMacOS;

  /// 是否由 UI 自画标题栏与窗口按钮（Linux / Windows）。
  ///
  /// macOS 走原生标题栏：`WindowControls` 只在 [usesCustomTitleBar] 为真时
  /// 挂载，避免与系统红绿灯重复。
  ///
  /// 测试可置 [debugUsesCustomTitleBarOverride] 关掉窗口三键：Linux 测试宿主
  /// 会按真实平台挂出三键，360 宽的手机版式预览/用例会被这套宿主 UI 挤出
  /// 溢出，掩盖真正要看的手机布局。
  @visibleForTesting
  static bool? debugUsesCustomTitleBarOverride;

  static bool get usesCustomTitleBar =>
      debugUsesCustomTitleBarOverride ??
      (Platform.isLinux || Platform.isWindows);

  static final Logger _logger = Logger('molia.window_chrome');

  static final ValueNotifier<bool> _maximized = ValueNotifier<bool>(false);

  /// 当前主窗口的原生句柄；[ensureInitialized] 解析后一直复用。
  static Window? _window;

  /// `setMaximizeButtonBounds` 的平台支持（首次调用时查询一次；Windows 上
  /// 除 WinUI3 外恒为真）。
  static bool? _maximizeButtonBoundsSupported;

  /// 是否拦截原生关闭请求（窗口关闭键 / 系统关闭按钮）。
  static bool _preventClose = false;

  /// 正在执行 [quit]：跳过关闭回调，避免 `close()` 递归。
  static bool _destroying = false;

  /// 原生状态镜像：nativeapi 用同一个 [WindowRestoredEvent] 表示「退出最大化」
  /// 和「从最小化恢复」，需要知道事件前处于哪种状态。
  static bool _windowMaximized = false;
  static bool _windowMinimized = false;

  /// 窗口几何持久化（设备本地键，键名只出现在 store 文件里）。
  static final WindowBoundsStore _boundsStore = WindowBoundsStore();

  /// 拖动/缩放落定后的落盘防抖：拖动过程中几何每帧都在变，实时落盘没有意义。
  static const Duration _boundsSaveDebounce = Duration(milliseconds: 600);

  static Timer? _boundsSaveTimer;

  /// 启动恢复：显示后是否补 `maximize()`（见 [_restoreSavedGeometry]）。
  static bool _restoreMaximized = false;

  /// 隐藏态下推迟到显示路径 cloak 之后再套用的目标桌面几何（见
  /// [_applyDesktopForShow]）。
  static Rect? _pendingDesktopBounds;

  /// Windows 首帧后才补的标题栏样式与启动恢复几何。
  ///
  /// Windows 上首帧前改 `titleBarStyle` / `bounds` 会同步触发 SetWindowPos，
  /// 实测各约 100ms；首帧后同样的调用只要十几毫秒。窗口在首帧前保持隐藏，
  /// 把这些原生装饰推迟到首次 [show] 之前应用，不改变用户看到的窗口样式，
  /// 也不让它们挡住首帧前装配。其它平台仍在 [ensureInitialized] 里直接应用。
  static TitleBarStyle? _pendingTitleBarStyle;
  static Rect? _pendingStartupBounds;

  /// 关闭请求策略（顶栏关闭键 / 系统关闭按钮）：由组合根注入
  /// （最小化到托盘 / 真正退出）。未注入时直接退出。
  static FutureOr<void> Function()? _onCloseRequested;

  /// 当前窗口是否最大化：窗口按钮用它切换「最大化 / 还原」图标。
  static ValueListenable<bool> get maximized => _maximized;

  /// 注入关闭策略（组合根调用一次）。
  static void setCloseHandler(FutureOr<void> Function() handler) {
    _onCloseRequested = handler;
  }

  /// 初始化窗口（Linux / Windows 隐藏原生标题栏；macOS 保留原生标题栏）
  /// 并恢复几何。
  ///
  /// 窗口由原生 runner 在 Dart 启动前创建，这里直接取当前窗口设置属性。
  /// Linux / Windows 在首帧回调前不显示，首帧后再由 [show] 亮出来；macOS 的
  /// 窗口随 NIB 显示（隐藏窗口会停帧），[show] 在那里是幂等的重复调用。
  ///
  /// Linux / Windows 的 `TitleBarStyle.hidden` 之后系统标题栏与系统按钮都不
  /// 复存在，窗口拖动全靠 UI 侧的 [WindowDragArea]，不要在别处再隐藏标题栏。
  /// macOS 走 `normal`：红绿灯与标题由系统绘制，UI 只保留拖动区（不显示
  /// [usesCustomTitleBar] 的三键）。
  ///
  /// 关闭请求不再交给插件的 preventClose：监听
  /// [WindowCloseRequestedEvent] 并 cancel，由注入的策略决定「隐藏到托盘」
  /// 还是「退出」。真正退出走 [quit]（先解除拦截再 close）。
  ///
  /// **为什么显示推迟到首帧**：runApp 之前要装完整套子系统（数据库 / 播放 /
  /// 主题预解析，几百 ms 起），先显示窗口会让用户盯着一块空白窗等待
  /// （用户反馈的「启动迟缓」主要来自这段观感）；先建窗不显示、首帧回调里
  /// 再 [show]，窗口出现时内容已经画好。组合根同时挂一个超时兜底，
  /// 启动异常时窗口也一定会出现。
  static Future<void> ensureInitialized() async {
    if (!isSupported) return;
    final window = _resolveWindow();
    if (window == null) {
      _logger.warning('桌面窗口尚未就绪，跳过窗口初始化');
      return;
    }
    _window = window;
    try {
      // 先把窗口从全屏 / 最大化 / 最小化态拉回普通态，再套用本次启动的
      // 尺寸与几何。
      if (window.isFullScreen) window.isFullScreen = false;
      if (window.isMaximized) window.unmaximize();
      if (window.isMinimized) window.restore();
      _windowMaximized = false;
      _windowMinimized = false;
      _maximized.value = false;
      final titleBarStyle = usesCustomTitleBar
          ? TitleBarStyle.hidden
          : TitleBarStyle.normal;
      if (Platform.isWindows) {
        _pendingTitleBarStyle = titleBarStyle;
      } else {
        window.titleBarStyle = titleBarStyle;
      }
      // 最小尺寸与桌面骨架的折叠阈值配套：再窄时侧栏 + 播放器列 + 队列
      // 面板会把内容区挤成破版式，直接在原生层拦住（初始 1280×800 见
      // 原生 runner 默认值）。
      window.minimumSize = kMinimumWindowSize.toNative();
      // 先打开关闭拦截再挂监听：nativeapi 只有在窗口有监听者时才会投递
      // WindowCloseRequestedEvent。
      _preventClose = true;
      window.addListener(_onWindowEvent);
    } catch (error) {
      // 窗口初始化失败不阻断启动：runner 仍会显示默认窗口。
      _logger.warning('窗口初始化失败：$error');
    }
    // 原生「恢复窗口」请求：macOS Dock 点击经窗口通道转 Dart；Linux / Windows
    // 的第二实例由 nativeapi 事件直接路由到 [show]，与本通道无关。
    if (isSupported) _installWindowChannelHandler();
    // 显示前先摆好位置：show() 后再设置 bounds 会肉眼可见地跳一下。
    await _restoreSavedGeometry();
    // Linux 窗口图标（WM_HINTS）同步读取/解码图标，本机实测 ~20ms；不占
    // 首帧关键路径，由首帧后的 [applyPlatformIconAfterFirstFrame] 补上。
  }

  /// 首帧后补平台窗口装饰（目前只有 Linux 的 WM_HINTS 窗口图标）。
  ///
  /// `Application.setIcon` 在 UI isolate 同步读图并写入窗口属性，桌面实测
  /// 约 20ms；窗口先显示、图标随后补上，不影响窗口内容与交互，也不阻塞
  /// 首帧前装配。X11 属性更新会刷新任务栏 / 窗口列表图标。
  static Future<void> applyPlatformIconAfterFirstFrame() async {
    if (!isSupported) return;
    await _applyLinuxWindowIcon();
  }

  /// 取 runner 创建的主窗口：正常情况下 `getCurrent()` 直接命中；极端情况下
  /// 退回应用主窗口。两者都没有时返回 null，由调用方降级。
  static Window? _resolveWindow() {
    try {
      return WindowManager.instance.getCurrent() ??
          Application.instance.getPrimaryWindow();
    } catch (error) {
      _logger.warning('读取桌面窗口失败：$error');
      return null;
    }
  }

  /// 恢复上次关闭时的窗口几何与最大化状态。
  ///
  /// 开关关闭时什么都不恢复。几何与最大化**分开读**：最大化期间不写几何
  /// （`bounds` 在最大化态返回最大化矩形，存进去会丢还原尺寸），所以
  /// 「首启就最大化 → 退出」这种会话只有标记可读，不能因为几何缺失就跳过
  /// 最大化恢复。
  ///
  /// 桌面端按当前虚拟桌面分组取几何；没有该桌面的记录时回退最近使用的
  /// 分组 / 全局键（见 `WindowBoundsStore.loadPreferred`）。
  ///
  /// 没有保存几何 / 拿不到显示器列表时保持系统默认位置：拿不到显示器就
  /// 无从校验，宁可用默认位置也不赌保存值可见。
  static Future<void> _restoreSavedGeometry() async {
    _restoreMaximized = false;
    if (!WindowSettings.rememberBounds) return;
    try {
      final preferred = await _boundsStore.loadPreferred(
        await _currentDesktopId(),
      );
      if (preferred == null) return;
      _restoreMaximized = preferred.maximized;
      final savedBounds = preferred.bounds;
      if (savedBounds == null) return;
      final window = _window;
      if (window == null) return;
      final areas = DesktopDisplayAreas.read();
      if (areas == null) return;
      final target = resolveRestoredBounds(
        saved: savedBounds,
        displayVisibleAreas: areas.visibleAreas,
        primaryVisibleArea: areas.primary,
      );
      if (Platform.isWindows) {
        _pendingStartupBounds = target;
      } else {
        window.bounds = target.toNative();
      }
    } catch (error) {
      // 恢复失败不阻断启动：窗口按系统默认位置显示。
      _logger.warning('窗口几何恢复失败：$error');
    }
  }

  /// 首次显示前补上 Windows 推迟的标题栏样式与启动几何（见
  /// [_pendingTitleBarStyle]）。顺序与首帧前路径一致：先隐藏标题栏，再套
  /// 几何；失败不阻断显示。
  static void _applyPendingStartupChrome(Window window) {
    final titleBarStyle = _pendingTitleBarStyle;
    _pendingTitleBarStyle = null;
    if (titleBarStyle != null) {
      try {
        window.titleBarStyle = titleBarStyle;
      } catch (error) {
        _logger.warning('窗口标题栏样式应用失败：$error');
      }
    }
    final startupBounds = _pendingStartupBounds;
    _pendingStartupBounds = null;
    if (startupBounds != null) {
      try {
        window.bounds = startupBounds.toNative();
      } catch (error) {
        _logger.warning('窗口几何恢复失败：$error');
      }
    }
  }

  /// 拖动 / 缩放落定后延迟落盘；重复事件重置计时（防抖）。
  static void _scheduleBoundsSave() {
    if (!isSupported || !WindowSettings.rememberBounds) return;
    _boundsSaveTimer?.cancel();
    _boundsSaveTimer = Timer(_boundsSaveDebounce, () {
      _boundsSaveTimer = null;
      unawaited(_saveBoundsNow());
    });
  }

  static Future<void> _saveBoundsNow() async {
    try {
      final window = _window;
      if (window == null) return;
      // 最大化态不覆盖 bounds（bounds 返回最大化矩形，存了会丢还原尺寸）；
      // 最大化标记由 maximize 事件即时保存。
      if (window.isMaximized) return;
      final bounds = window.bounds.toRect();
      final desktopId = await _currentDesktopId();
      if (desktopId == null) {
        await _boundsStore.saveBounds(bounds);
      } else {
        await _boundsStore.saveBoundsFor(desktopId, bounds);
      }
    } catch (error) {
      _logger.warning('窗口几何保存失败：$error');
    }
  }

  /// 最大化 ⇄ 还原标记：即时落盘（不防抖），并取消在途的几何保存，
  /// 避免把最大化过程中的矩形写进 bounds。
  static void _persistMaximized(bool maximized) {
    if (!isSupported || !WindowSettings.rememberBounds) return;
    _boundsSaveTimer?.cancel();
    _boundsSaveTimer = null;
    unawaited(_saveMaximizedNow(maximized));
  }

  static Future<void> _saveMaximizedNow(bool maximized) async {
    try {
      final desktopId = await _currentDesktopId();
      if (desktopId == null) {
        await _boundsStore.saveMaximized(maximized);
      } else {
        await _boundsStore.saveMaximizedFor(desktopId, maximized);
      }
    } catch (error) {
      _logger.warning('窗口最大化状态保存失败：$error');
    }
  }

  /// Linux 运行期窗口图标（X11 的 WM_HINTS；Wayland 没有窗口图标协议，
  /// dock 图标靠随包安装的 .desktop，见 `linux/packaging/README.md`）。
  ///
  /// nativeapi 的 `Application.setIcon` 需要 bundle 内绝对路径：发布包与调试
  /// bundle 都把资产放在 `<exe>/data/flutter_assets/`。
  static Future<void> _applyLinuxWindowIcon() async {
    if (!Platform.isLinux) return;
    try {
      final executableDirectory = File(Platform.resolvedExecutable).parent.path;
      final assetPath = [
        executableDirectory,
        'data',
        'flutter_assets',
        'assets/icons/app_icon.png',
      ].join(Platform.pathSeparator);
      Application.instance.setIcon(assetPath);
    } catch (_) {
      // 图标失败不影响窗口本身：忽略（Wayland / 资产缺失时不致命）。
    }
  }

  static Future<void> minimize() async {
    if (!isSupported) return;
    _window?.minimize();
  }

  /// 最大化 ⇄ 还原：以原生 `isMaximized` 为准，不读 [maximized] 缓存
  /// （窗口管理器的手势/快捷键也能改变状态，缓存可能滞后一帧）。
  static Future<void> toggleMaximize() async {
    if (!isSupported) return;
    final window = _window;
    if (window == null) return;
    if (window.isMaximized) {
      window.unmaximize();
    } else {
      window.maximize();
    }
  }

  /// 发起关闭请求（顶栏关闭键）：与系统关闭按钮同一条路径，
  /// 由注入的关闭策略决定实际行为（隐藏到托盘 / 退出）。
  static Future<void> close() async {
    if (!isSupported) return;
    _window?.close();
  }

  /// 隐藏窗口（「关闭时最小化到托盘」）：进程与播放继续，任务栏/Tab 列表里
  /// 不再出现窗口；从托盘「显示主窗口」或单击图标恢复。
  ///
  /// 置「托盘隐藏」存在态在原生调用**之前**：组合根在隐藏前还要抢一帧把
  /// 界面卸下来（帧只在窗口可见时开），先置位才能保证那一帧建的是休眠树。
  /// 关闭流程在等帧后改用 [hideIfTrayHidden]，避免把期间已恢复的窗口又藏回去；
  /// 集成测试 / 直接调用仍可用本方法完成「置位 + 隐藏」。
  static Future<void> hide() async {
    if (!isSupported) return;
    AppPresence.instance.markTrayHidden();
    _window?.hide();
  }

  /// 仅在仍处于托盘隐藏态时隐藏窗口（关闭流程等休眠帧后调用）。
  ///
  /// 等待期间用户可能已经点托盘图标恢复：这时不能再把窗口藏回去，否则
  /// 用户会看到窗口闪一下又消失。状态判断与原生隐藏在同一同步段内完成。
  static Future<void> hideIfTrayHidden() async {
    if (!isSupported || !AppPresence.instance.isTrayHidden) return;
    _window?.hide();
  }

  /// Windows 11 贴靠布局：上报应用自绘的最大化键矩形。
  ///
  /// 隐藏标题栏后系统最大化键随标题栏一起消失，而 Windows 只有在窗口对
  /// `WM_NCHITTEST` 在最大化键区域返回 `HTMAXBUTTON` 时，才会在悬停时弹出
  /// 贴靠网格（Snap Layouts）并让 Win+Z 有锚点。nativeapi 把上报的矩形转成
  /// 该命中结果；鼠标事件仍会转发给 Flutter 内容，按钮自己的 hover / 点击
  /// 不受影响。
  ///
  /// 坐标是逻辑像素、相对内容区左上角；`null` 表示清空。非 Windows / 窗口
  /// 尚未就绪 / 原生不支持时为空操作——UI 可以在布局回调里安全调用
  /// （见 docs/pitfalls.md #30）。
  static void setMaximizeButtonBounds(Rect? bounds) {
    if (!Platform.isWindows) return;
    final window = _window;
    if (window == null) return;
    _maximizeButtonBoundsSupported ??= Window.isMaximizeButtonBoundsSupported();
    if (_maximizeButtonBoundsSupported != true) return;
    try {
      final applied = window.setMaximizeButtonBounds(
        (bounds ?? Rect.zero).toNative(),
      );
      if (!applied && bounds != null) {
        _logger.fine('最大化键矩形上报失败：贴靠布局不可用');
      }
    } catch (error) {
      _logger.fine('最大化键矩形上报失败：$error');
    }
  }

  /// 原生侧记录的最大化键矩形（仅诊断 / 集成测试）。
  @visibleForTesting
  static Rect? debugMaximizeButtonBounds() {
    if (!Platform.isWindows) return null;
    final window = _window;
    if (window == null) return null;
    try {
      final rect = window.maximizeButtonBounds.toRect();
      return rect.isEmpty ? null : rect;
    } catch (_) {
      return null;
    }
  }

  /// 设置窗口标题（任务栏 / 窗口列表 / Alt-Tab 显示）。
  ///
  /// Linux / Windows 隐藏原生标题栏后 UI 里看不到标题，但系统仍以它标识
  /// 窗口：显示当前曲目让用户在任务栏一眼认出「哪个窗口在放什么」。macOS
  /// 的原生标题栏同样跟随这个值。非桌面平台空操作。
  static Future<void> setTitle(String title) async {
    if (!isSupported || title.isEmpty) return;
    try {
      _window?.title = title;
    } catch (error) {
      // 标题只是锦上添花：失败不影响任何功能。
      _logger.fine('设置窗口标题失败：$error');
    }
  }

  /// 显示并聚焦窗口（首帧后 reveal / 托盘「显示主窗口」/ 单实例请求）。
  ///
  /// 幂等：重复调用只是再次 show + focus；恢复的最大化状态在这里补一次
  /// （见 [_restoreSavedGeometry]——`bounds` 在最大化态返回最大化矩形，
  /// 所以几何与最大化分两步恢复）。
  ///
  /// **托盘恢复的白闪**：隐藏期间帧是停的，`AppPresence.markVisible()` 只把
  /// 休眠门标脏，重建要等下一帧；若先映射窗口，DWM / GTK 会先显示窗口的
  /// 空白底色（实测 Windows 是白色）。因此桌面端先让窗口「可见但不可见」：
  /// Windows 用 DWM cloak，Linux 用窗口透明度；等重建首帧落定后再显示 / 恢复
  /// 不透明。启动首帧路径窗口已经由 runner 显示，不走这条。
  static const MethodChannel _windowChannel = MethodChannel(
    'top.stillmisty.molia/window',
  );

  /// 是否已接管原生的窗口通道回调（进程内只需一次）。
  static bool _windowChannelHandlerInstalled = false;

  /// 原生窗口通道（原生 → Dart）：重新打开与关闭请求。
  ///
  /// - `reopen`：统一回到 Dart 的 [show]（markVisible + 重建界面 + 恢复
  ///   最大化），不能只让平台直接显示原生窗口：托盘休眠期间界面树是占位，
  ///   原生直接显示会是一扇空窗。
  /// - `closeRequested`：Windows runner 把原生 `WM_CLOSE`（任务栏「关闭
  ///   窗口」、外部 `CloseMainWindow` 等不经过 nativeapi 的 SC_CLOSE 拦截的
  ///   路径）转发进来，与 nativeapi 的 [WindowCloseRequestedEvent] 走同一条
  ///   关闭策略，避免「关闭到托盘」被系统直接退出绕过。
  ///
  /// 平台来源：
  /// - macOS：`AppDelegate.applicationShouldHandleReopen`（Dock 点击）；
  /// - Windows：runner 转发的 `WM_CLOSE`（`closeRequested`）。
  ///
  /// Linux / Windows 的第二实例事件由 `single_instance_io.dart` 直接调用
  /// [show]，与托盘恢复、Dock 重开走同一条路径。
  ///
  /// 与 Windows 的 Dart → 原生 `showAfterFirstFrame` / `destroy` 共用通道名，
  /// 方向相反（这是原生 → Dart），互不冲突。
  static void _installWindowChannelHandler() {
    if (_windowChannelHandlerInstalled) return;
    _windowChannelHandlerInstalled = true;
    _windowChannel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'reopen':
          try {
            await show();
          } catch (error) {
            // 恢复失败不影响进程：用户还能从菜单栏托盘再次恢复。
            _logger.warning('Dock 恢复窗口失败：$error');
          }
        case 'closeRequested':
          await _handleCloseRequest();
      }
      return null;
    });
  }

  /// 当前主窗口所在的虚拟桌面 ID（Windows）；非 Windows / 原生不可用时 null。
  ///
  /// 原生把 GUID 规范化为小写、无大括号；直接作为按桌面分组的存储键。
  static Future<String?> _currentDesktopId() async {
    if (!Platform.isWindows) return null;
    try {
      final id = await _windowChannel
          .invokeMethod<String>('windowDesktopId')
          .timeout(const Duration(milliseconds: 300));
      return (id == null || id.isEmpty) ? null : id;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } on TimeoutException {
      return null;
    }
  }

  /// 把窗口搬到用户当前所在的虚拟桌面（Windows）。
  ///
  /// 窗口只在创建时归属当时的活动桌面，隐藏到托盘后用户切了桌面，`ShowWindow`
  /// 不会把窗口搬过去——用户会看到「点了托盘没反应」。返回目标桌面 ID 与是否
  /// 真的搬过；原生不支持时 null，调用方按原行为显示。
  static Future<({String desktopId, bool moved})?>
  _ensureOnCurrentDesktop() async {
    if (!Platform.isWindows) return null;
    try {
      final raw = await _windowChannel
          .invokeMethod<Object?>('ensureOnCurrentDesktop')
          .timeout(const Duration(milliseconds: 300));
      if (raw is! Map) return null;
      final id = raw['desktopId'];
      if (id is! String || id.isEmpty) return null;
      return (desktopId: id, moved: raw['moved'] == true);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } on TimeoutException {
      return null;
    }
  }

  /// 显示前跟到当前虚拟桌面，并按该桌面的分组几何摆好窗口。
  ///
  /// 只在真的搬过桌面时才读分组：窗口还在隐藏态，几何跳变用户看不到；
  /// 同桌面恢复保持当前几何（也就是这个桌面自己的几何）。
  ///
  /// 隐藏态下的 `unmaximize()` 会走 `ShowWindow(SW_RESTORE)` 提前把窗口亮出来，
  /// 因此「当前最大化、目标桌面不最大化」这一种推迟到显示路径 cloak 之后再
  /// 还原 + 套几何（见 [show] 的 [_pendingDesktopBounds]）。
  static Future<void> _applyDesktopForShow(Window window) async {
    final desktop = await _ensureOnCurrentDesktop();
    if (desktop == null || !desktop.moved) return;
    if (!WindowSettings.rememberBounds) return;
    try {
      final preferred = await _boundsStore.loadFor(desktop.desktopId);
      final targetMaximized = preferred?.maximized ?? false;
      _restoreMaximized = targetMaximized;
      final savedBounds = preferred?.bounds;
      if (savedBounds == null) return;
      final currentlyMaximized = window.isMaximized;
      if (targetMaximized && currentlyMaximized) {
        // 已经是最大化：最大化矩形就是当前工作区，不需要再套 normal bounds
        // （还原后的几何会在下次 unmaximize 时保存）。
        _restoreMaximized = false;
        return;
      }
      if (currentlyMaximized && !window.isVisible) {
        _pendingDesktopBounds = savedBounds;
        return;
      }
      _applyDesktopBounds(window, savedBounds);
    } catch (error) {
      // 主题 / 几何恢复失败不阻断显示：窗口按当前几何出现。
      _logger.warning('虚拟桌面窗口几何恢复失败：$error');
    }
  }

  /// 在隐藏 / cloak 状态下套用目标桌面的几何：先退出最大化（最大化态下
  /// `bounds` 是最大化矩形），再夹到可见区。
  static void _applyDesktopBounds(Window window, Rect savedBounds) {
    try {
      final areas = DesktopDisplayAreas.read();
      if (areas == null) return;
      if (window.isMaximized) window.unmaximize();
      window.bounds = resolveRestoredBounds(
        saved: savedBounds,
        displayVisibleAreas: areas.visibleAreas,
        primaryVisibleArea: areas.primary,
      ).toNative();
    } catch (error) {
      _logger.warning('虚拟桌面窗口几何恢复失败：$error');
    }
  }

  static Future<void> show() async {
    if (!isSupported) return;
    final window = _window;
    if (window == null) return;
    final fromTray = AppPresence.instance.isTrayHidden;
    AppPresence.instance.markVisible();
    _pendingDesktopBounds = null;
    // Windows 启动首帧后的第一次显示：窗口先以 cloaked 态映射，套上推迟的
    // 标题栏样式 / 恢复几何（可见窗口上这些调用才快），再解除 cloak。用户
    // 看不到中间态，也不会闪出原生标题栏或默认几何。
    final startupChromePending =
        Platform.isWindows &&
        (_pendingTitleBarStyle != null || _pendingStartupBounds != null);
    if (startupChromePending) {
      await _showWindowsCloaked();
      _applyPendingStartupChrome(window);
      await _applyDesktopForShow(window);
      if (window.isMinimized) window.restore();
      if (_restoreMaximized) {
        _restoreMaximized = false;
        window.maximize();
      }
      await _revealWindowsCloaked();
      window.focus();
      return;
    }
    // 只有「关闭到托盘后的恢复」才走首帧后 cloaked 显示；非 Windows 启动
    // 路径和普通显示走平台默认 `show()`。
    await _applyDesktopForShow(window);
    // Dock 点击恢复时窗口可能在最小化态：先还原再显示（macOS 的
    // `makeKeyAndOrderFront` 不会自动把窗口从 Dock 里拉回来）。
    if (window.isMinimized) window.restore();
    if (fromTray && Platform.isWindows) {
      await _showWindowsAfterFirstFrame();
    } else if (fromTray && Platform.isLinux) {
      await _showLinuxWithOpacity();
    } else {
      window.show();
    }
    // 隐藏态下不能先 unmaximize：推迟到这里（Windows 恢复路径此时已 cloak，
    // 几何变化不可见）。
    final pendingBounds = _pendingDesktopBounds;
    if (pendingBounds != null) {
      _pendingDesktopBounds = null;
      _applyDesktopBounds(window, pendingBounds);
    }
    window.focus();
    if (_restoreMaximized) {
      _restoreMaximized = false;
      window.maximize();
    }
  }

  /// Windows 启动首帧：cloak + ShowWindow，窗口已映射但 DWM 不绘制；随后由
  /// [_revealWindowsCloaked] 解除。平台通道失败时退回普通 `window.show()`。
  static Future<void> _showWindowsCloaked() async {
    try {
      await _windowChannel
          .invokeMethod<void>('showCloaked')
          .timeout(const Duration(milliseconds: 800));
    } on MissingPluginException {
      _showWindow();
    } on PlatformException {
      _showWindow();
    } on TimeoutException {
      _showWindow();
    }
  }

  static Future<void> _revealWindowsCloaked() async {
    try {
      await _windowChannel
          .invokeMethod<void>('revealCloaked')
          .timeout(const Duration(milliseconds: 800));
    } on MissingPluginException {
      // 原生不支持 cloak 通道：窗口已普通显示，无需额外动作。
    } on PlatformException {
      // 同上：显示失败不阻断已可用的窗口。
    } on TimeoutException {
      // 同上。
    }
  }

  static void _showWindow() {
    _window?.show();
  }

  /// Windows：原生侧 cloak → ShowWindow → 首帧回调 uncloak。
  ///
  /// cloak 期间窗口已映射、引擎正常出帧，但 DWM 不绘制；重建首帧光栅化后
  /// 再解除，用户第一次看到的就是新界面。原生异常时退回普通 show。
  static Future<void> _showWindowsAfterFirstFrame() async {
    try {
      await _windowChannel
          .invokeMethod<void>('showAfterFirstFrame')
          .timeout(const Duration(milliseconds: 800));
    } on MissingPluginException {
      _showWindow();
    } on PlatformException {
      _showWindow();
    } on TimeoutException {
      _showWindow();
    }
  }

  /// Linux：GTK 没有 DWM cloak，用窗口透明度覆盖「映射到首帧」之间。
  ///
  /// 隐藏期帧停，`show()` 之后才会重新出帧；等两帧落定再恢复不透明。
  /// 合成器不支持透明度时保持原行为（直接可见），不阻塞恢复。
  static Future<void> _showLinuxWithOpacity() async {
    final window = _window;
    if (window == null) return;
    var opacitySet = false;
    try {
      window.opacity = 0;
      opacitySet = true;
    } catch (_) {
      // 平台 / 合成器不支持：按原路径直接显示。
    }
    try {
      window.show();
      if (opacitySet) {
        await _waitFrame();
        await _waitFrame();
      }
    } finally {
      if (opacitySet) {
        try {
          window.opacity = 1;
        } catch (_) {
          // 恢复失败不影响窗口可用性；下一轮 show 会再设置。
        }
      }
    }
  }

  static Future<void> _waitFrame() => WidgetsBinding.instance.endOfFrame
      .timeout(const Duration(milliseconds: 500), onTimeout: () {});

  /// 无视关闭策略真正退出（托盘「退出」/ 更新安装后的重启替换）：
  /// 解除关闭拦截后关闭窗口；退出前的落盘由调用方负责。
  ///
  /// Windows 必须走 runner 的 `destroy` 通道：runner 会转发原生 `WM_CLOSE`
  /// 回 Dart，若这里再调 `window.close()` 会再次进入关闭策略。`destroy`
  /// 由原生投递销毁消息，避开在平台通道回调里同步拆引擎。
  ///
  /// 单实例锁不在这里释放：它由 nativeapi / OS 在进程退出时自动释放。提前
  /// 释放会让第二实例在旧进程还在写播放会话 / 设置时抢锁启动。
  static Future<void> quit() async {
    if (!isSupported) return;
    _destroying = true;
    _preventClose = false;
    if (Platform.isWindows) {
      try {
        await _windowChannel.invokeMethod<void>('destroy');
        return;
      } on MissingPluginException {
        // runner 未挂通道（极早期 / 测试宿主）：退回应用级退出。
      } on PlatformException catch (error) {
        _logger.warning('销毁窗口失败，改为应用级退出：$error');
      }
      try {
        Application.instance.quit(0);
      } catch (error) {
        _logger.warning('退出应用失败：$error');
      }
      return;
    }
    final window = _window;
    if (window != null && Window.isCloseSupported() && window.close()) {
      return;
    }
    // 原生 close 不可用 / 被拒绝时退回应用级退出。
    try {
      Application.instance.quit(0);
    } catch (error) {
      _logger.warning('退出应用失败：$error');
    }
  }

  /// 关闭请求统一入口：nativeapi 的关闭事件与 Windows runner 转发的原生
  /// `WM_CLOSE` 都落到这里，保证「关闭到托盘 / 直接退出」只有一套策略。
  static Future<void> _handleCloseRequest() async {
    if (_destroying) return;
    final handler = _onCloseRequested;
    if (handler == null) {
      await quit();
      return;
    }
    await Future.sync(handler);
  }

  /// 原生窗口事件 → 最大化标记 / 几何落盘 / 关闭策略。
  ///
  /// nativeapi 用同一个 [WindowRestoredEvent] 表示「退出最大化」和「从最小化
  /// 恢复」，只能靠事件前的状态区分。
  static void _onWindowEvent(WindowEvent event) {
    switch (event) {
      case WindowCloseRequestedEvent():
        // 先同步 cancel，再交给异步策略：事件返回后 nativeapi 才会决定
        // 是否真正关闭窗口。
        if (_preventClose) event.request.cancel();
        unawaited(_handleCloseRequest());
      case WindowMaximizedEvent():
        _windowMaximized = true;
        _maximized.value = true;
        // 最大化时 bounds 是最大化矩形：只记标记，不覆盖还原尺寸。
        _persistMaximized(true);
      case WindowRestoredEvent():
        if (_windowMinimized) {
          _windowMinimized = false;
          // 从最小化恢复不代表退出最大化（最大化的窗口最小化后再恢复仍是
          // 最大化），因此重新查询真实状态而不是直接置 false。
          AppPresence.instance.markVisible();
          final maximized = _window?.isMaximized ?? false;
          _windowMaximized = maximized;
          _maximized.value = maximized;
          return;
        }
        if (!_windowMaximized) return;
        _windowMaximized = false;
        _maximized.value = false;
        _persistMaximized(false);
        // 还原几何在事件后已生效，按正常保存路径重新记一次。
        _scheduleBoundsSave();
      case WindowMinimizedEvent():
        _windowMinimized = true;
        // 最小化只置「最小化」态：界面状态保留（内存守卫只停后台解码类工作，
        // 不清缓存，保证最小化↔恢复跟手）。
        //
        // 已是托盘隐藏时不降级：个别平台在原生隐藏时也会补一个最小化事件，
        // 若覆盖成「最小化」，托盘休眠与缓存清理就会被跳过。
        if (!AppPresence.instance.isVisible) return;
        AppPresence.instance.markMinimized();
      case WindowMovedEvent():
      case WindowResizedEvent():
        _scheduleBoundsSave();
      default:
        break;
    }
  }

  /// 窗口当前是否可见（仅诊断/测试用）。
  @visibleForTesting
  static Future<bool> isVisible() async {
    if (!isSupported) return false;
    return _window?.isVisible ?? false;
  }

  /// 原生标题栏高度（仅诊断/测试用）：隐藏标题栏后必须为 0。
  @visibleForTesting
  static Future<int> debugTitleBarHeight() async {
    if (!isSupported) return 0;
    final window = _window;
    if (window == null) return 0;
    final height = window.contentBounds.y - window.bounds.y;
    return height < 0 ? 0 : height.round();
  }
}

/// 窗口拖动区：隐藏标题栏后按住空白处拖动窗口。
///
/// 语义同 nativeapi_flutter 的 `DragToMoveArea`：pan 起始即交给原生
/// `startDragging()`（translucent 让顶栏的空白区域也能命中拖动，
/// 按钮/标题自身的点击手势不受影响——pan 与 tap 在手势竞技场按位移区分）。
class WindowDragArea extends StatelessWidget {
  const WindowDragArea({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onPanStart: (_) => WindowChrome._window?.startDragging(),
      child: child,
    );
  }
}

/// 拖动区的双击区（拖动手感项：双击标题栏最大化 / 还原）。
///
/// **为什么不用 `GestureDetector(onDoubleTap:)`**：双击识别器要等第二个
/// 点击超时才让出竞技场，会把同一个区域里的单击一起拖到 300ms 后（实测
/// 子按钮的 onTap 在 doubleTap 存在时也会延迟）。这里用被动 [Listener]
/// 自己数点击：不参与手势竞技场，单击、拖动、按钮点击全部保持原时序；
/// 双击判定窗口内第二次「原地抬起」时触发 [onDoubleTap]。
///
/// 只挂在顶栏的非按钮区域（标题/封面条）：按钮区不参与，避免双击按钮
/// 顺带最大化窗口。
class WindowDoubleTapMaximize extends StatefulWidget {
  const WindowDoubleTapMaximize({
    super.key,
    required this.child,
    this.onDoubleTap,
  });

  final Widget child;

  /// 测试注入；缺省调用 [WindowChrome.toggleMaximize]。
  final VoidCallback? onDoubleTap;

  @override
  State<WindowDoubleTapMaximize> createState() =>
      _WindowDoubleTapMaximizeState();
}

class _WindowDoubleTapMaximizeState extends State<WindowDoubleTapMaximize> {
  /// 双击判定窗口（与 Flutter `kDoubleTapTimeout` 一致）。
  static const Duration _doubleTapWindow = Duration(milliseconds: 300);

  /// 允许的位移：超过视为拖动 / 滑动，不算点击。
  static const double _slop = 12;

  int? _downPointer;
  Offset? _downPosition;
  Duration? _lastTapAt;
  Offset? _lastTapPosition;

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (PointerDownEvent event) {
        _downPointer = event.pointer;
        _downPosition = event.position;
      },
      onPointerUp: _onPointerUp,
      child: widget.child,
    );
  }

  void _onPointerUp(PointerUpEvent event) {
    if (event.pointer != _downPointer) return;
    final down = _downPosition;
    _downPointer = null;
    _downPosition = null;
    // 拖动 / 滑动（含窗口拖动）：不构成点击，并打断双击序列。
    if (down == null || (event.position - down).distance > _slop) {
      _lastTapAt = null;
      _lastTapPosition = null;
      return;
    }
    final lastAt = _lastTapAt;
    final lastPosition = _lastTapPosition;
    if (lastAt != null &&
        lastPosition != null &&
        event.timeStamp - lastAt <= _doubleTapWindow &&
        (event.position - lastPosition).distance <= _slop) {
      _lastTapAt = null;
      _lastTapPosition = null;
      final handler = widget.onDoubleTap;
      if (handler != null) {
        handler();
      } else {
        unawaited(WindowChrome.toggleMaximize());
      }
      return;
    }
    _lastTapAt = event.timeStamp;
    _lastTapPosition = event.position;
  }
}

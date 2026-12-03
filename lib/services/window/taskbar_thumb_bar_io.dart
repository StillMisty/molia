import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:nativeapi/nativeapi.dart'
    show
        Application,
        ApplicationSystemBrightnessChangedEvent,
        Image,
        ListenerId,
        TaskbarProgressState,
        TaskbarThumbnailButton,
        TaskbarThumbnailButtonClickedEvent,
        WindowManager,
        WindowTaskbar;
import 'package:nativeapi_flutter/nativeapi_flutter.dart' show ImageAsset;

import '../../../platform/desktop/taskbar_theme.dart';
import 'taskbar_buttons.dart';
import 'tray_menu_labels.dart';

/// Windows 任务栏缩略图工具栏的 Dart 适配层。
///
/// 生命周期与托盘菜单同源：文案 / 状态由组合根在播放、收藏、语言变化时同步
/// （同一份 [TrayMenuLabels] 与同一批动作闭包），点击经 [TaskbarButtonsHost]
/// 回到这里再落到 provider。
///
/// 原生按钮、主题切换与 Explorer 重启后的重挂由 nativeapi 的
/// [WindowTaskbar] 负责；本层只维护状态与去重。
class TaskbarThumbBar {
  /// [host] 只给测试注入：Linux 测试机上真实 host 的 [isSupported] 为 false，
  /// 不注入就覆盖不到状态同步与点击分发。
  TaskbarThumbBar({TaskbarButtonsHost? host})
    : _host = host ?? NativeTaskbarButtonsHost();

  static final Logger _logger = Logger('molia.taskbar_thumb_bar');

  final TaskbarButtonsHost _host;

  TrayMenuLabels? _labels;
  bool _hasTrack = false;
  bool _isPlaying = false;
  bool _isFavorite = false;
  bool _initialized = false;
  bool _attached = false;

  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;

  List<TaskbarButtonSpec>? _lastButtons;
  TaskbarProgress? _lastProgress;

  void Function()? _onTogglePlay;
  void Function()? _onPrevious;
  void Function()? _onNext;
  void Function()? _onToggleFavorite;

  /// 当前平台是否支持任务栏缩略图工具栏（仅 Windows）。
  bool get isSupported => _host.isSupported;

  /// 注册点击回调并把按钮挂上（组合根在首帧后调用一次；重复调用无效）。
  ///
  /// 不 `await` 首次状态同步：原生失败（图标缺失 / 任务栏对象不可用）只记
  /// 日志，不影响应用其余功能。
  Future<void> init({
    required TrayMenuLabels labels,
    required void Function() onTogglePlay,
    required void Function() onPrevious,
    required void Function() onNext,
    required void Function() onToggleFavorite,
  }) async {
    if (!_host.isSupported || _initialized) return;
    _initialized = true;
    _labels = labels;
    _onTogglePlay = onTogglePlay;
    _onPrevious = onPrevious;
    _onNext = onNext;
    _onToggleFavorite = onToggleFavorite;

    final buttons = _buttons();
    try {
      await _host.attach(buttons: buttons, onAction: _handleAction);
      _attached = true;
      _lastButtons = buttons;
      await _pushProgress(force: true);
    } catch (error) {
      _logger.fine('任务栏按钮挂载失败：$error');
    }
  }

  /// 更新按钮文案（界面语言切换时由组合根重新注入）。
  void setLabels(TrayMenuLabels labels) {
    if (!_host.isSupported) return;
    _labels = labels;
    _pushButtons();
  }

  /// 播放态 / 有无曲目：无曲目时四个按钮整体置灰，进度清空。
  void setPlaybackState({required bool hasTrack, required bool isPlaying}) {
    if (!_host.isSupported) return;
    if (_hasTrack == hasTrack && _isPlaying == isPlaying) return;
    _hasTrack = hasTrack;
    _isPlaying = isPlaying;
    _pushButtons();
    _pushProgress();
  }

  /// 当前曲目的收藏态（收藏按钮在「已收藏 / 未收藏」两个图标间切换）。
  void setFavorite(bool isFavorite) {
    if (!_host.isSupported) return;
    if (_isFavorite == isFavorite) return;
    _isFavorite = isFavorite;
    _pushButtons();
  }

  /// 高频播放进度；[duration] 未知 / 为 0 时不显示任务栏进度条。
  ///
  /// 量化与去重都在这里完成：4Hz 的 position 通道不会变成同样频率的原生调用。
  void setProgress({required Duration position, required Duration duration}) {
    if (!_host.isSupported) return;
    if (_position == position && _duration == duration) return;
    _position = position;
    _duration = duration;
    _pushProgress();
  }

  /// 摘掉按钮、监听与持有的 nativeapi 对象（退出 / 测试清理用）。
  void dispose() {
    if (!_initialized) return;
    _initialized = false;
    _attached = false;
    _lastButtons = null;
    _lastProgress = null;
    unawaited(_detach());
  }

  Future<void> _detach() async {
    try {
      await _host.detach();
    } catch (error) {
      _logger.fine('任务栏按钮清理失败：$error');
    }
  }

  List<TaskbarButtonSpec> _buttons() => taskbarButtonsFor(
    labels: _labels!,
    hasTrack: _hasTrack,
    isPlaying: _isPlaying,
    isFavorite: _isFavorite,
  );

  void _pushButtons() {
    if (!_initialized || !_attached) return;
    final buttons = _buttons();
    final last = _lastButtons;
    if (last != null && listEquals(last, buttons)) return;
    // 先记账再发：同一轮 sync 可能连续触发多个 setter，记账放 await 之后会
    // 让同一份载荷发两遍。
    _lastButtons = buttons;
    unawaited(_updateButtons(buttons));
  }

  Future<void> _updateButtons(List<TaskbarButtonSpec> buttons) async {
    try {
      await _host.update(buttons);
    } catch (error) {
      // 发送失败：清掉记账，下一次状态变化时重试。
      if (identical(_lastButtons, buttons)) _lastButtons = null;
      _logger.fine('任务栏按钮状态同步失败：$error');
    }
  }

  Future<void> _pushProgress({bool force = false}) async {
    if (!_initialized || !_attached) return;
    final progress = taskbarProgressFor(
      hasTrack: _hasTrack,
      position: _position,
      duration: _duration,
    );
    if (!force && progress == _lastProgress) return;
    _lastProgress = progress;
    try {
      await _host.setProgress(progress);
    } catch (error) {
      if (identical(_lastProgress, progress)) _lastProgress = null;
      _logger.fine('任务栏进度同步失败：$error');
    }
  }

  void _handleAction(TaskbarButtonAction action) {
    switch (action) {
      case TaskbarButtonAction.previous:
        _onPrevious?.call();
      case TaskbarButtonAction.playPause:
        _onTogglePlay?.call();
      case TaskbarButtonAction.next:
        _onNext?.call();
      case TaskbarButtonAction.favorite:
        _onToggleFavorite?.call();
    }
  }
}

/// nativeapi 的真实任务栏实现。
///
/// nativeapi 的 [WindowTaskbar] / [TaskbarThumbnailButton] / [Image] 都挂
/// finalizer，对象被 GC 会从系统任务栏里消失；因此本类把创建的每个对象与
/// listener 都持有到 [detach]。
class NativeTaskbarButtonsHost implements TaskbarButtonsHost {
  static final Logger _logger = Logger('molia.taskbar_buttons');

  /// 主题轮询：`WM_SETTINGCHANGE` 在 nativeapi 侧不暴露，注册表也没有可靠
  /// 变更通知；低频兜底让浅色 / 深色任务栏切换最终能换到正确字形。
  static const Duration _themeRefreshInterval = Duration(seconds: 30);

  WindowTaskbar? _taskbar;
  final List<TaskbarThumbnailButton> _buttons = <TaskbarThumbnailButton>[];
  final List<ListenerId> _buttonListeners = <ListenerId>[];
  final Map<int, TaskbarButtonAction> _actionsById =
      <int, TaskbarButtonAction>{};
  final Map<String, Image> _images = <String, Image>{};
  List<TaskbarButtonSpec> _specs = const <TaskbarButtonSpec>[];

  void Function(TaskbarButtonAction action)? _onAction;
  bool? _lightTaskbar;
  ListenerId? _brightnessListener;
  Timer? _themeTimer;

  /// 最近一次进度：首次 attach 时任务栏对象可能还没就绪，attach 成功后补发。
  TaskbarProgress _progress = const TaskbarProgress.none();

  late final bool _nativeSupported = _probeSupport();

  @override
  bool get isSupported => Platform.isWindows && _nativeSupported;

  static bool _probeSupport() {
    try {
      return WindowTaskbar.isSupported();
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> attach({
    required List<TaskbarButtonSpec> buttons,
    required void Function(TaskbarButtonAction action) onAction,
  }) async {
    if (!isSupported) return;
    _onAction = onAction;
    _attach(buttons);
  }

  @override
  Future<void> update(List<TaskbarButtonSpec> buttons) async {
    if (!isSupported) return;
    // 首次 attach 时窗口 / 任务栏对象可能还没就绪：状态变化时再试一次。
    if (_taskbar == null) {
      _attach(buttons);
      return;
    }
    if (_buttons.length != buttons.length || _actionsChanged(buttons)) {
      _attach(buttons);
      return;
    }

    final previous = _specs;
    try {
      for (var index = 0; index < buttons.length; index++) {
        final spec = buttons[index];
        final old = index < previous.length ? previous[index] : null;
        final button = _buttons[index];
        if (old?.tooltip != spec.tooltip) button.tooltip = spec.tooltip;
        if (old?.enabled != spec.enabled) button.isEnabled = spec.enabled;
        if (old?.icon != spec.icon) {
          button.icon = _imageFor(spec.icon, _lightTaskbar ?? false);
        }
      }
      _specs = List<TaskbarButtonSpec>.of(buttons);
    } catch (error) {
      _logger.fine('任务栏按钮更新失败：$error');
    }
  }

  bool _actionsChanged(List<TaskbarButtonSpec> buttons) {
    for (var index = 0; index < buttons.length; index++) {
      if (_specs[index].action != buttons[index].action) return true;
    }
    return false;
  }

  void _attach(List<TaskbarButtonSpec> buttons) {
    try {
      final window =
          WindowManager.instance.getCurrent() ??
          Application.instance.getPrimaryWindow();
      final taskbar = window?.taskbar;
      if (taskbar == null) {
        _logger.fine('任务栏对象不可用，跳过任务栏按钮');
        return;
      }
      final previousTaskbar = _taskbar;
      if (previousTaskbar != null) {
        _clearButtons(previousTaskbar);
        previousTaskbar.dispose();
      } else {
        _clearButtons(taskbar);
      }
      _taskbar = taskbar;
      _lightTaskbar = systemUsesLightTaskbar();

      for (final spec in buttons) {
        final image = _imageFor(spec.icon, _lightTaskbar!);
        final button = TaskbarThumbnailButton.create(image, spec.tooltip);
        if (button == null) {
          _logger.fine('任务栏按钮创建失败：${spec.action}');
          continue;
        }
        button.isEnabled = spec.enabled;
        _actionsById[button.id] = spec.action;
        _buttonListeners.add(
          button.addListener((event) {
            if (event is! TaskbarThumbnailButtonClickedEvent) return;
            final action = _actionsById[event.buttonId];
            if (action != null) _onAction?.call(action);
          }),
        );
        _buttons.add(button);
        if (!taskbar.addThumbnailButton(button)) {
          _logger.fine('任务栏按钮添加失败：${spec.action}');
        }
      }
      _specs = List<TaskbarButtonSpec>.of(buttons);
      _applyProgress(taskbar, _progress);
      _startThemeWatch();
    } catch (error) {
      _logger.fine('任务栏初始化失败：$error');
    }
  }

  @override
  Future<void> setProgress(TaskbarProgress progress) async {
    _progress = progress;
    final taskbar = _taskbar;
    if (!isSupported || taskbar == null) return;
    _applyProgress(taskbar, progress);
  }

  void _applyProgress(WindowTaskbar taskbar, TaskbarProgress progress) {
    try {
      switch (progress.mode) {
        case TaskbarProgressMode.none:
          taskbar.setProgressState(TaskbarProgressState.none);
        case TaskbarProgressMode.normal:
          taskbar.setProgressState(TaskbarProgressState.normal);
          taskbar.setProgressValue(progress.value);
      }
    } catch (error) {
      _logger.fine('任务栏进度更新失败：$error');
    }
  }

  @override
  Future<void> detach() async {
    _themeTimer?.cancel();
    _themeTimer = null;
    final listener = _brightnessListener;
    _brightnessListener = null;
    if (listener != null) {
      try {
        Application.instance.removeListener(listener);
      } catch (_) {
        // 进程退出路径上 application 可能已不可用：忽略。
      }
    }

    final taskbar = _taskbar;
    _taskbar = null;
    if (taskbar != null) {
      try {
        taskbar.setProgressState(TaskbarProgressState.none);
      } catch (_) {
        // 任务栏已随 Explorer 重启 / 窗口销毁：无需处理。
      }
      _clearButtons(taskbar);
      taskbar.dispose();
    }

    for (final image in _images.values) {
      image.dispose();
    }
    _images.clear();
    _specs = const <TaskbarButtonSpec>[];
    _onAction = null;
    _lightTaskbar = null;
  }

  void _clearButtons(WindowTaskbar taskbar) {
    try {
      taskbar.clearThumbnailButtons();
    } catch (_) {
      // 任务栏已被 shell 重建：旧按钮随旧任务栏消失。
    }
    for (var index = 0; index < _buttons.length; index++) {
      final button = _buttons[index];
      if (index < _buttonListeners.length) {
        button.removeListener(_buttonListeners[index]);
      }
      button.dispose();
    }
    _buttons.clear();
    _buttonListeners.clear();
    _actionsById.clear();
  }

  Image? _imageFor(TaskbarButtonIcon icon, bool lightTaskbar) {
    final name = taskbarIconAssetName(icon, lightTaskbar: lightTaskbar);
    final cached = _images[name];
    if (cached != null) return cached;
    final image = ImageAsset.fromAsset(name);
    if (image == null) {
      _logger.fine('任务栏图标资源缺失：$name');
      return null;
    }
    _images[name] = image;
    return image;
  }

  void _startThemeWatch() {
    _brightnessListener ??= Application.instance.addListener((event) {
      if (event is ApplicationSystemBrightnessChangedEvent) {
        _refreshThemeIcons();
      }
    });
    _themeTimer ??= Timer.periodic(
      _themeRefreshInterval,
      (_) => _refreshThemeIcons(),
    );
  }

  void _refreshThemeIcons() {
    if (_taskbar == null) return;
    final light = systemUsesLightTaskbar();
    if (light == _lightTaskbar) return;
    _lightTaskbar = light;
    try {
      for (var index = 0; index < _buttons.length; index++) {
        _buttons[index].icon = _imageFor(_specs[index].icon, light);
      }
    } catch (error) {
      _logger.fine('任务栏主题图标更新失败：$error');
    }
  }
}

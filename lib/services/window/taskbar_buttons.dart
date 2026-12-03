/// Windows 任务栏缩略图工具栏的纯逻辑：按钮规格、进度归一化与图标资产选择。
///
/// 测试在 Linux 上就能覆盖状态映射；真正的 nativeapi 调用收在
/// `taskbar_thumb_bar_io.dart` 的 [TaskbarButtonsHost] 实现里。
library;

import 'tray_menu_labels.dart';

/// 任务栏缩略图按钮的动作（与托盘 / 播放菜单共用同一批 provider 闭包）。
enum TaskbarButtonAction { favorite, previous, playPause, next }

/// 按钮图标字形；颜色由任务栏明暗主题决定，见 [taskbarIconAssetName]。
enum TaskbarButtonIcon { favorite, favoriteOn, previous, play, pause, next }

/// 一个按钮的完整状态：图标、tooltip、可用性与点击动作。
class TaskbarButtonSpec {
  const TaskbarButtonSpec({
    required this.action,
    required this.icon,
    required this.tooltip,
    required this.enabled,
  });

  final TaskbarButtonAction action;
  final TaskbarButtonIcon icon;
  final String tooltip;
  final bool enabled;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is TaskbarButtonSpec &&
          other.action == action &&
          other.icon == icon &&
          other.tooltip == tooltip &&
          other.enabled == enabled);

  @override
  int get hashCode => Object.hash(action, icon, tooltip, enabled);
}

/// 任务栏进度状态；当前实现只使用「无进度」与「正常播放进度」。
enum TaskbarProgressMode {
  /// 不显示进度条。
  none,

  /// 显示确定进度；值见 [TaskbarProgress.value]。
  normal,
}

/// 任务栏进度条状态与 0–1 的进度值。
class TaskbarProgress {
  const TaskbarProgress.none() : mode = TaskbarProgressMode.none, value = 0;

  const TaskbarProgress.normal(this.value) : mode = TaskbarProgressMode.normal;

  /// 当前进度状态。
  final TaskbarProgressMode mode;

  /// 0–1；[mode] 为 [TaskbarProgressMode.none] 时不参与绘制。
  final double value;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is TaskbarProgress && other.mode == mode && other.value == value);

  @override
  int get hashCode => Object.hash(mode, value);
}

/// 按托盘 / 菜单的顺序（收藏、上一首、播放暂停、下一首）生成四个按钮。
///
/// 无曲目时整体禁用；播放 / 收藏 / 语言变化只改对应字段，动作集合不在这里
/// 复制第二份。
List<TaskbarButtonSpec> taskbarButtonsFor({
  required TrayMenuLabels labels,
  required bool hasTrack,
  required bool isPlaying,
  required bool isFavorite,
}) {
  return <TaskbarButtonSpec>[
    TaskbarButtonSpec(
      action: TaskbarButtonAction.favorite,
      icon: isFavorite
          ? TaskbarButtonIcon.favoriteOn
          : TaskbarButtonIcon.favorite,
      tooltip: isFavorite ? labels.removeFavorite : labels.addFavorite,
      enabled: hasTrack,
    ),
    TaskbarButtonSpec(
      action: TaskbarButtonAction.previous,
      icon: TaskbarButtonIcon.previous,
      tooltip: labels.previous,
      enabled: hasTrack,
    ),
    TaskbarButtonSpec(
      action: TaskbarButtonAction.playPause,
      icon: isPlaying ? TaskbarButtonIcon.pause : TaskbarButtonIcon.play,
      tooltip: isPlaying ? labels.pause : labels.play,
      enabled: hasTrack,
    ),
    TaskbarButtonSpec(
      action: TaskbarButtonAction.next,
      icon: TaskbarButtonIcon.next,
      tooltip: labels.next,
      enabled: hasTrack,
    ),
  ];
}

/// 一个原生按钮与它对应 spec 的配对。
///
/// 任务栏按钮可能创建失败；调用方必须以配对对象为准，不能用两个平行列表的
/// 下标互相索引，否则缺号后会把后续按钮写成前一个按钮的图标。
class TaskbarButtonPair<T> {
  const TaskbarButtonPair({required this.button, required this.spec});

  final T button;
  final TaskbarButtonSpec spec;
}

/// 把同序的 [buttons] 与 [specs] 配对。
///
/// 数量不一致说明有按钮没创建成功，返回空列表让调用方整体回滚；不返回部分
/// 配对，避免调用方继续用错位的下标刷新主题图标。
List<TaskbarButtonPair<T>> pairTaskbarButtons<T>({
  required List<TaskbarButtonSpec> specs,
  required List<T> buttons,
}) {
  if (specs.length != buttons.length) {
    return <TaskbarButtonPair<T>>[];
  }
  return <TaskbarButtonPair<T>>[
    for (var index = 0; index < specs.length; index++)
      TaskbarButtonPair<T>(button: buttons[index], spec: specs[index]),
  ];
}

/// 主题变化时每个按钮应使用的图标资产名；只按配对对象读取 spec。
List<String> taskbarThemeIconAssets<T>({
  required List<TaskbarButtonPair<T>> pairs,
  required bool lightTaskbar,
}) => <String>[
  for (final pair in pairs)
    taskbarIconAssetName(pair.spec.icon, lightTaskbar: lightTaskbar),
];

/// 任务栏进度：无曲目 / 时长未知时为 none。
///
/// 数值按 1% 量化，播放器 4Hz 的 position 通道不会变成同样频率的原生调用。
/// 暂停不改变进度状态：保留当前位置的 normal，恢复播放时进度条不跳变。
TaskbarProgress taskbarProgressFor({
  required bool hasTrack,
  required Duration position,
  required Duration duration,
}) {
  if (!hasTrack || duration <= Duration.zero) {
    return const TaskbarProgress.none();
  }
  final ratio = position.inMicroseconds / duration.inMicroseconds;
  final quantized = (ratio.clamp(0.0, 1.0) * 100).round() / 100;
  return TaskbarProgress.normal(quantized);
}

/// 图标资产名：任务栏不随应用主题反色，浅色任务栏用暗字形，深色用亮字形。
String taskbarIconAssetName(
  TaskbarButtonIcon icon, {
  required bool lightTaskbar,
}) {
  final name = switch (icon) {
    TaskbarButtonIcon.favorite => 'favorite',
    TaskbarButtonIcon.favoriteOn => 'favorite_on',
    TaskbarButtonIcon.previous => 'previous',
    TaskbarButtonIcon.play => 'play',
    TaskbarButtonIcon.pause => 'pause',
    TaskbarButtonIcon.next => 'next',
  };
  final theme = lightTaskbar ? 'light' : 'dark';
  return 'assets/icons/taskbar/${name}_$theme.png';
}

/// 任务栏按钮的原生边界：真实实现走 nativeapi，测试注入 fake 记录调用。
abstract interface class TaskbarButtonsHost {
  bool get isSupported;

  /// 创建按钮并注册点击回调（只调用一次；重复调用由服务层拦截）。
  Future<void> attach({
    required List<TaskbarButtonSpec> buttons,
    required void Function(TaskbarButtonAction action) onAction,
  });

  /// 按钮状态变化；实现方只把真正变化的字段写回原生按钮。
  Future<void> update(List<TaskbarButtonSpec> buttons);

  /// 任务栏进度；只使用 none / normal。
  Future<void> setProgress(TaskbarProgress progress);

  /// 摘掉按钮、监听与持有的 nativeapi 包装对象。
  Future<void> detach();
}

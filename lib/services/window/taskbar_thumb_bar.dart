/// Windows 任务栏缩略图工具栏入口：鼠标悬浮任务栏按钮时的预览浮层里显示
/// 「收藏 / 上一首 / 播放暂停 / 下一首」四个按钮与播放进度。
///
/// 与 `app_tray.dart` 同构：UI / 组合根只经这里访问，nativeapi 调用与平台
/// 守卫收在实现文件（`taskbar_thumb_bar_io.dart`）；非 Windows 平台全部方法
/// 是空操作。纯按钮 / 进度映射见 `taskbar_buttons.dart`。
library;

export 'taskbar_buttons.dart';
export 'taskbar_thumb_bar_io.dart';

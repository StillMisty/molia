/// 桌面单实例（Linux / Windows / macOS）：出口与 `window_chrome.dart` 同构。
///
/// **强制行为，不做用户开关**：桌面窗口应用的第二份进程只会带来重复托盘
/// 图标、两份播放会话与两份设置写入，而再次启动的意图几乎总是「把已有
/// 窗口拉到前台」——后来的进程请主实例显示窗口后自行退出。
///
/// 所有权由 nativeapi 的 `Application.requestSingleInstanceLock` 仲裁；本文件
/// 只做策略判定与第二实例事件 → [WindowChrome.show] 的路由。非桌面平台
/// [SingleInstance.acquire] 直接按主实例返回。
library;

export 'single_instance_io.dart';
export 'single_instance_policy.dart';

/// 桌面单实例的纯逻辑与原生边界：角色、启用策略、后端接口。
///
/// 真正的 nativeapi 锁 / 第二实例监听收在 `single_instance_io.dart`；这里不
/// import 任何原生包，测试可直接覆盖 primary / secondary / 降级策略。
library;

/// 本进程在单实例协议里的角色。
enum SingleInstanceRole {
  /// 本进程持有锁：继续启动。
  primary,

  /// 已有实例在运行，并已请它显示窗口：调用方应立即退出。
  secondary,
}

/// 是否启用单实例：桌面平台、非 debug 构建、未被环境变量关闭。
///
/// debug 构建跳过是上游 nativeapi 的 hot restart 缺陷（libnativeapi/nativeapi#76）
/// 的临时规避；修复前不要悄悄恢复 debug 强制。
class SingleInstancePolicy {
  const SingleInstancePolicy({
    required this.supported,
    required this.debugBuild,
    required this.disabled,
  });

  /// 与 [WindowChrome.isSupported] 同一平台面：窗口能力缺失的平台不拦第二实例。
  final bool supported;

  final bool debugBuild;

  /// `MOLIA_SINGLE_INSTANCE_DISABLED=1` 的自动化逃生口。
  final bool disabled;

  bool get shouldEnforce => supported && !debugBuild && !disabled;
}

/// 单实例原生边界：真实实现走 nativeapi，测试注入 fake 记录调用。
abstract interface class SingleInstanceBackend {
  bool get isSupported;

  /// 先装第二实例监听，再请求锁（启动期间的第二实例请求不能丢）。
  Future<void> installSecondInstanceListener(void Function() onSecondInstance);

  /// true = 本进程拿到锁；false = 已有实例（或上游锁创建失败，无法区分）。
  ///
  /// nativeapi 0.6.3 的 `requestSingleInstanceLock` 只有 bool 返回值：锁被占用
  /// 与锁路径创建失败都返回 false，调用方不能据此降级。
  bool requestLock(String identifier);

  /// 幂等：移除监听并释放锁。
  void release();
}

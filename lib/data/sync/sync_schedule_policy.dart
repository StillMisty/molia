/// 同步调度的纯策略：从瞬时观测计算等级、许可、请求参数与空闲唤醒动作。
///
/// 调度器只负责定时器、订阅、探针与副作用；这些确定性判定集中在这里后可以
/// 脱离 `FakeAsync` 直接验证边界，调度器只消费结果。本模块不持有定时器、流
/// 订阅、探针、队列或状态存储，不调用宿主，也不记日志。
library;

import '../../domain/models/device_sync.dart';

/// 蜂窝网络下的类别范围：全部类别或只同步小类别。
class SyncCellularScope {
  const SyncCellularScope._({
    required this.restricted,
    required this.onlyCategories,
  });

  /// 不限制类别（[onlyCategories] 为 null = 全部启用类别）。
  static const SyncCellularScope unrestricted = SyncCellularScope._(
    restricted: false,
    onlyCategories: null,
  );

  /// 蜂窝 + 自动策略：只同步 [SyncSchedulePolicy.smallCategories]。
  static const SyncCellularScope smallOnly = SyncCellularScope._(
    restricted: true,
    onlyCategories: SyncSchedulePolicy.smallCategories,
  );

  /// 是否正在限制类别范围（只同步小类别）。
  final bool restricted;

  /// 传给轮次的类别范围；null = 全部启用类别。
  final Set<SyncCategory>? onlyCategories;
}

/// 空闲唤醒后的动作。
enum SyncIdleWakeAction {
  /// 无本地变更且不允许 anti-entropy：不跑轮次，退避翻倍后继续等待。
  growBackoff,

  /// 有本地变更或允许 anti-entropy：重置退避并跑一轮定时同步。
  runRound,
}

/// 一轮同步的调度请求参数（不可变）。
class SyncScheduledRound {
  const SyncScheduledRound({
    required this.trigger,
    required this.forceDiscovery,
    required this.antiEntropy,
    required this.cellularScope,
  });

  final SyncTrigger trigger;

  /// 触发原因是否要求强制发现（广播 + 组播 + 单播）。
  final bool forceDiscovery;

  /// 本轮是否允许 anti-entropy 全量兜底。
  final bool antiEntropy;

  /// 本轮类别范围（由当前网络与蜂窝策略决定）。
  final SyncCellularScope cellularScope;

  /// 传给宿主的类别范围；null = 全部启用类别。
  Set<SyncCategory>? get onlyCategories => cellularScope.onlyCategories;
}

/// 同步调度策略的唯一实现：调度器传入观测值，消费不可变结果。
abstract final class SyncSchedulePolicy {
  /// 蜂窝网络下只同步的小类别：设置 / 音源 / 凭证 / 歌单与曲目 / 会话；
  /// 统计 / 历史 / 自定义封面（图片字节）/ AI 推荐历史（批次载荷）等大类别
  /// 留到 Wi-Fi。
  static const Set<SyncCategory> smallCategories = {
    SyncCategory.settings,
    SyncCategory.sources,
    SyncCategory.credentials,
    SyncCategory.playlists,
    SyncCategory.playlistTracks,
    SyncCategory.session,
  };

  /// 系统省电模式或低电量未充电。
  static bool powerSaveActive({
    required bool systemPowerSave,
    required bool batteryLow,
    required bool charging,
  }) => systemPowerSave || (batteryLow && !charging);

  /// 同步等级优先级：省电 > 后台 > 正在播放 / 交互窗口内活跃 > 空闲。
  ///
  /// 交互窗口含端点：`idleForMs == activeWindowMs` 仍算活跃。
  static SyncLevel level({
    required bool powerSaveActive,
    required bool visible,
    required bool playing,
    required int idleForMs,
    required int activeWindowMs,
  }) {
    if (powerSaveActive) return SyncLevel.powerSave;
    if (!visible) return SyncLevel.background;
    if (playing) return SyncLevel.active;
    return idleForMs <= activeWindowMs ? SyncLevel.active : SyncLevel.idle;
  }

  /// 自动同步许可：同步关闭、省电等级或「移动数据下暂停」时不允许。
  static bool autoSyncAllowed({
    required bool syncEnabled,
    required bool powerSaveActive,
    required bool cellular,
    required SyncCellularPolicy cellularPolicy,
  }) {
    if (!syncEnabled) return false;
    if (powerSaveActive) return false;
    if (cellular && cellularPolicy == SyncCellularPolicy.pause) return false;
    return true;
  }

  /// anti-entropy 许可：非蜂窝、非省电，且充电中或前台可见。
  ///
  /// 移动端蜂窝下按「无本地变更零流量」处理；后台不可见时不主动做全量
  /// 校验。桌面电量探针不可用（未知）由调度器按外部供电等价处理。
  static bool antiEntropyAllowed({
    required bool cellular,
    required bool powerSaveActive,
    required bool charging,
    required bool visible,
  }) => !cellular && !powerSaveActive && (charging || visible);

  /// 蜂窝策略下的类别范围：仅「蜂窝 + auto」限制为小类别。
  ///
  /// 蜂窝 + pause 时自动轮已被 [autoSyncAllowed] 拦截；这里保持全类别，
  /// 手动轮与已在途的请求不被窄化。
  static SyncCellularScope cellularScope({
    required bool cellular,
    required SyncCellularPolicy cellularPolicy,
  }) {
    if (cellular && cellularPolicy == SyncCellularPolicy.auto) {
      return SyncCellularScope.smallOnly;
    }
    return SyncCellularScope.unrestricted;
  }

  /// 重连阶梯资格：前台、同步启用、非省电、非蜂窝，且 LAN 启用并有已知
  /// 端点或手动对端（已配对但零对端才值得按阶梯重连）。
  static bool reconnectEligible({
    required bool foreground,
    required bool syncEnabled,
    required bool powerSaveActive,
    required bool cellular,
    required bool lanEnabled,
    required bool hasKnownPeer,
  }) =>
      foreground &&
      syncEnabled &&
      !powerSaveActive &&
      !cellular &&
      lanEnabled &&
      hasKnownPeer;

  /// 触发原因是否要求强制发现（广播 + 组播 + 单播）。
  static bool forcesDiscovery(SyncTrigger trigger) =>
      trigger == SyncTrigger.manual ||
      trigger == SyncTrigger.startup ||
      trigger == SyncTrigger.resume ||
      trigger == SyncTrigger.network ||
      trigger == SyncTrigger.check;

  /// 触发原因是否允许 anti-entropy 全量兜底（打开同步页的检查轮不做）。
  static bool triggerAllowsAntiEntropy(SyncTrigger trigger) =>
      trigger != SyncTrigger.check;

  /// 单轮请求参数：触发原因决定强制发现 / anti-entropy 资格，当前环境决定
  /// 类别范围。
  static SyncScheduledRound scheduledRound({
    required SyncTrigger trigger,
    required bool cellular,
    required SyncCellularPolicy cellularPolicy,
    required bool powerSaveActive,
    required bool charging,
    required bool visible,
  }) {
    return SyncScheduledRound(
      trigger: trigger,
      forceDiscovery: forcesDiscovery(trigger),
      antiEntropy:
          triggerAllowsAntiEntropy(trigger) &&
          antiEntropyAllowed(
            cellular: cellular,
            powerSaveActive: powerSaveActive,
            charging: charging,
            visible: visible,
          ),
      cellularScope: cellularScope(
        cellular: cellular,
        cellularPolicy: cellularPolicy,
      ),
    );
  }

  /// 空闲唤醒判定：有本地变更或允许 anti-entropy 时跑一轮，否则只增长退避。
  static SyncIdleWakeAction idleWakeAction({
    required bool dirty,
    required bool cellular,
    required bool powerSaveActive,
    required bool charging,
    required bool visible,
  }) {
    final run =
        dirty ||
        antiEntropyAllowed(
          cellular: cellular,
          powerSaveActive: powerSaveActive,
          charging: charging,
          visible: visible,
        );
    return run ? SyncIdleWakeAction.runRound : SyncIdleWakeAction.growBackoff;
  }
}

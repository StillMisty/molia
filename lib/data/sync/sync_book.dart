/// 同步状态的窄接口（sync book 第一片）。
///
/// 为什么拆：`SyncStateStore` 既是持久化实现、又是所有同步模块的依赖汇聚点
/// （~55 个公开成员）。适配器只关心登记哈希与版本发号器，发布台账只关心
/// 快照覆盖位置，轮次编排只关心身份 / 开关 / 名册，引擎只关心生命周期与
/// 一次提交。按用途声明窄接口后，模块的构造函数就是它的真实依赖，评审与
/// 测试不必再从整份状态里挑字段。
///
/// 这里只收窄**依赖形状**：实现仍是唯一的 `SyncStateStore`，状态 JSON 的
/// 键、形状与写入顺序都不变（形状定义在 `sync_state_codec.dart`）；持久化
/// 只有一个出口 [SyncCommitter.commit]。
library;

import '../../domain/models/device_sync.dart';
import 'sync_stamp.dart';

/// 名册保留设备数（按最近接触时间淘汰；状态持久化与轮次名册共用）。
const int syncPeerLimit = 20;

/// 持久化的唯一出口（轮末 / 生命周期事件 / 用户命令）。
///
/// 实现按脏标记合并写入：一轮内的多次内存变更只落一次盘。
abstract interface class SyncCommitter {
  /// 把当前内存状态写入持久层；没有变化时是空操作。
  Future<void> commit();
}

/// 同步戳表的类别键：每类一张表，表结构见 [SyncStampTable]。
///
/// 持久化键名与映射只在 `sync_state_codec.dart`（本模块不认 JSON 键名）；
/// 新增类别只需在这里加一项并接入对应适配器与该映射，不扩接口面。
enum SyncStampTableKind { settings, scripts, covers, aiBatches, session }

/// 一类同步对象的戳表：内容登记、删除墓碑、本机已知 id 基线与单例指针。
///
/// 未使用的槽位保持为空（如 settings 只用 stamps，session 只用 active）。
/// 写入只改内存并标脏，由轮末提交统一落盘；适配器必须先确认日志追加成功
/// 再写登记（否则「已同步」的登记会掩盖丢失的变更）。
abstract interface class SyncStampTable {
  /// 键 → 内容哈希 + 版本。
  Map<String, SyncStamp> get stamps;

  /// 键 → 删除墓碑。
  Map<String, SyncStamp> get tombstones;

  /// 本机已知 id 基线（脚本类别用于本地删除检测；其它类别为空）。
  List<String> get knownIds;

  /// 单例 active 指针的登记（脚本 / 会话 / AI 批次）。
  SyncStamp? get active;

  void put(String key, SyncStamp stamp);

  /// 仅在命中时标脏。
  void remove(String key);

  void putTombstone(String key, SyncStamp stamp);

  /// 仅在命中时标脏。
  void removeTombstone(String key);

  /// 整体替换已知 id 基线；显式写入（即使为空）也标脏。
  void setKnownIds(Iterable<String> ids);

  /// 设置单例 active 指针；显式写成 null 也标脏。
  void setActive(SyncStamp? stamp);
}

/// 适配器的登记面：变更检测、版本登记与增量日志追加所需的最小读写。
abstract interface class SyncStampLedger {
  /// 本机所有同步戳的唯一发号器。
  SyncStampIssuer get stampIssuer;

  int nowMs();

  /// 取某类同步对象的戳表（同一实例，活视图）。
  SyncStampTable table(SyncStampTableKind kind);
}

/// 发布台账的持久覆盖面（`sync_state_v2` 的 `snapshotPushSeq` + `snapshotPushId`）。
///
/// 只改内存并标脏：发布台账在推送循环里逐传输 / 逐载荷记账，本轮结束由
/// 引擎提交一次，避免多对端一轮写多次大状态 JSON。
abstract interface class SyncPublicationState {
  /// 传输最近成功发布的全量快照覆盖位置（-1 = 尚未发布）。
  int snapshotPushSeq(String kind);

  /// 记录新的覆盖位置（内存 + 标脏）。
  void setSnapshotPushSeq(String kind, int seq);

  /// 传输最近成功发布的全量快照内容指纹（'' = 尚未发布 / 未知）。
  String snapshotPushId(String kind);

  /// 记录新的内容指纹（内存 + 标脏；空串清除）。
  void setSnapshotPushId(String kind, String id);
}

/// 轮次编排所需的状态面：身份、类别 / 传输开关、口令与名册观测。
abstract interface class SyncRoundState implements SyncPublicationState {
  String get deviceId;

  String get deviceName;

  Set<SyncCategory> get enabledCategories;

  Set<String> get enabledTransports;

  /// 名册（按最近接触时间倒序；本机不在其中）。
  List<SyncPeerState> get peers;

  Future<String?> readPassphrase();
}

/// 同步引擎所需的状态面：生命周期、身份、名册与一轮一次的提交。
abstract interface class SyncEngineState implements SyncCommitter {
  bool get enabled;

  String get deviceId;

  Set<SyncCategory> get enabledCategories;

  /// 是否需要清空可再生的派生状态（见 `SyncStateStore.freshInstall`）。
  bool get freshInstall;

  Future<void> init();

  Future<void> markFreshHandled();

  List<SyncPeerState> get peers;

  bool isPeerConnectNotified(String deviceId);

  /// 登记「首次连通」已提示（只改内存 + 标脏；随轮末提交落盘）。
  void markPeerConnectNotified(String deviceId);

  /// 记录一轮同步结果（日志 + 名册；只改内存 + 标脏）。
  void recordRound(SyncRoundReport report);
}

/// 传输运行时所需的状态面。
abstract interface class SyncTransportState {
  Set<String> get enabledTransports;
}

/// 调度器所需的状态面（频率 / 类别 / 发现目标）。
abstract interface class SyncSchedulerState {
  SyncCellularPolicy get cellularPolicy;

  Set<SyncCategory> get enabledCategories;

  Set<String> get enabledTransports;

  List<LanPeerEndpoint> get lanEndpoints;

  List<ManualPeer> get manualPeers;
}

/// 完整备份所需的状态面（身份 + 导入后的提交）。
abstract interface class SyncBackupState implements SyncCommitter {
  String get deviceId;

  String get deviceName;
}

/// 同步运行状态（`sync_state_v2`）的持久化形状与编解码。
///
/// 为什么单独一层：`SyncStateStore` 的职责是内存状态与写入时机（脏标记 /
/// 单一提交 / 身份备份），JSON 只是它的落盘细节。把「字段 ↔ JSON」收进无
/// 状态模块后：
/// - 键名、条件字段、容错默认值与保留上限只有一处实现，存储层只维护内存
///   状态与写入时机；
/// - 测试可以直接对形状做往返断言，不必构造 SharedPreferences 与凭据库；
/// - 格式变更集中出现在本文件，评审能一眼看到对旧状态的兼容影响。
///
/// 解码是**宽容**的：字段类型不符按默认值、非法条目丢弃、超限截断，只有载荷
/// 根本不是 JSON 对象时才返回 null（对应存储层「损坏状态按默认处理」的回退
/// 路径）；旧键不读、不迁移（见 ADR-0003 的硬断代）。
library;

import '../../domain/models/device_sync.dart';
import '../../utils/peer_address.dart';
import '../../domain/models/sync_entry.dart';
import 'sync_activity.dart';
import 'sync_book.dart' show SyncStampTableKind, syncPeerLimit;
import 'sync_stamp.dart';
import 'sync_stamp_book.dart';

// WebDAV 配置 / 日志条目是领域值；这里保持旧 import 路径可用。
export '../../domain/models/sync_entry.dart';

/// `sync_state_v2` 的内存快照：JSON 能表达的**全部**字段。
///
/// 构造时复制集合，实例创建后不再变化：写入方可以放心把快照交给异步编码，
/// 之后的用户命令不会改到正在落盘的内容。
class SyncPersistedState {
  SyncPersistedState({
    this.deviceId = '',
    this.deviceName = '',
    Map<SyncCategory, bool>? categories,
    Set<String> transports = const {},
    this.webdav = const WebDavConfig(),
    this.cellularPolicy = SyncCellularPolicy.auto,
    List<ManualPeer> manualPeers = const [],
    Set<String> notifiedPeers = const {},
    this.lanHttpPort = 0,
    SyncStampBookState? stamps,
    this.lastSyncAt = 0,
    Map<String, int> transportLastSuccess = const {},
    Map<String, int> snapshotPushSeq = const {},
    Map<String, String> snapshotPushId = const {},
    List<SyncLogEntry> log = const [],
    List<SyncActivityEntry> activity = const [],
    List<SyncPeerState> peers = const [],
    List<LanPeerEndpoint> lanEndpoints = const [],
  }) : categories = Map.unmodifiable(
         categories ??
             {
               for (final category in SyncCategory.values)
                 category: category.defaultEnabled,
             },
       ),
       transports = Set.unmodifiable(transports),
       manualPeers = List.unmodifiable(manualPeers),
       notifiedPeers = Set.unmodifiable(notifiedPeers),
       stamps = stamps ?? SyncStampBookState(),
       transportLastSuccess = Map.unmodifiable(transportLastSuccess),
       snapshotPushSeq = Map.unmodifiable(snapshotPushSeq),
       snapshotPushId = Map.unmodifiable(snapshotPushId),
       log = List.unmodifiable(log),
       activity = List.unmodifiable(activity),
       peers = List.unmodifiable(peers),
       lanEndpoints = List.unmodifiable(lanEndpoints);

  /// 设备身份的状态内副本（独立 prefs 小键才是损坏时的恢复来源）。
  final String deviceId;

  final String deviceName;

  /// 类别开关（缺失 = 全开，与全新安装一致）。
  final Map<SyncCategory, bool> categories;

  /// 启用的传输 kind（空 = 同步关闭；传输开关就是总闸）。
  final Set<String> transports;

  final WebDavConfig webdav;
  final SyncCellularPolicy cellularPolicy;

  /// 手动地址簿（顺序即探测与展示的优先序）。
  final List<ManualPeer> manualPeers;

  /// 已提示过「首次连通」的设备 id（一次性 UI 提示）。
  final Set<String> notifiedPeers;

  /// 本机局域网快照端点端口（0 = 尚未绑定过）。
  final int lanHttpPort;

  /// 发号器基线与各类别戳表（JSON 键 `stampSeq` + 各登记表字段）。
  final SyncStampBookState stamps;

  final int lastSyncAt;

  /// 每传输最近一次成功接触对端的轮次时间。
  final Map<String, int> transportLastSuccess;

  /// 各传输最近成功发布的全量快照覆盖位置（kind → seq）。
  final Map<String, int> snapshotPushSeq;

  /// 各传输最近成功发布的全量快照内容指纹（kind → snapshotId）。
  final Map<String, String> snapshotPushId;

  /// 展示日志（新在前；上限 [SyncStateCodec.logLimit]）。
  final List<SyncLogEntry> log;

  /// 近 24 小时活动记录（新在前；上限 [SyncStateCodec.activityLimit]）。
  final List<SyncActivityEntry> activity;

  /// 设备名册（按最近接触时间倒序；本机不在其中）。
  final List<SyncPeerState> peers;

  /// 已验证的局域网端点（[SyncStateCodec.lanEndpointLimit] 上限）。
  final List<LanPeerEndpoint> lanEndpoints;
}

/// `sync_state_v2` 的编解码：唯一维护 JSON 键名、条件字段与容错规则的地方。
abstract final class SyncStateCodec {
  /// 日志保留条数（设置页只展示最近几条；解码与运行时淘汰共用）。
  static const int logLimit = 20;

  /// 活动记录保留条数（近 24 小时汇总用；展示日志不足以支撑窗口）。
  static const int activityLimit = 240;

  /// 名册保留设备数（与轮次名册共用同一上限）。
  static const int peerLimit = syncPeerLimit;

  /// 已验证局域网端点保留条数（MAC + HTTP 解密成功才写入）。
  static const int lanEndpointLimit = 32;

  /// 编码为 `sync_state_v2` 的 JSON 对象。
  ///
  /// 键名、写入顺序与条件字段（非空才写）是持久化契约：改这里等于改格式，
  /// 需要同时确认解码侧的默认值。
  static Map<String, dynamic> encode(SyncPersistedState state) {
    final stamps = state.stamps;
    final settings = stamps.table(SyncStampTableKind.settings);
    final scripts = stamps.table(SyncStampTableKind.scripts);
    final covers = stamps.table(SyncStampTableKind.covers);
    final aiBatches = stamps.table(SyncStampTableKind.aiBatches);
    final session = stamps.table(SyncStampTableKind.session);
    return {
      'v': 2,
      'deviceId': state.deviceId,
      'deviceName': state.deviceName,
      'categories': {
        for (final entry in state.categories.entries)
          entry.key.name: entry.value,
      },
      'transports': state.transports.toList(),
      'webdav': state.webdav.toJson(),
      'cellularPolicy': state.cellularPolicy.name,
      if (state.manualPeers.isNotEmpty)
        'manualPeers': [for (final peer in state.manualPeers) peer.toJson()],
      if (state.notifiedPeers.isNotEmpty)
        'notifiedPeers': state.notifiedPeers.toList(),
      if (state.lanHttpPort > 0) 'lanHttpPort': state.lanHttpPort,
      // 设备身份同时写在独立键 deviceIdKey 里；这里保留一份让状态 JSON
      // 自描述（读取时以独立键 / 状态里的非空值为准）。
      'stampSeq': stamps.stampBaseline.toJson(),
      'settings': _encodeStamps(settings.stamps),
      'scriptTombstones': _encodeStamps(scripts.tombstones),
      'scriptStamps': _encodeStamps(scripts.stamps),
      'knownScripts': scripts.knownIds,
      if (scripts.active != null) 'activeScript': scripts.active!.toJson(),
      if (session.active != null) 'sessionStamp': session.active!.toJson(),
      'coverStamps': _encodeStamps(covers.stamps),
      'coverTombstones': _encodeStamps(covers.tombstones),
      'aiBatchStamps': _encodeStamps(aiBatches.stamps),
      'aiBatchTombstones': _encodeStamps(aiBatches.tombstones),
      if (aiBatches.active != null) 'activeAiBatch': aiBatches.active!.toJson(),
      'lastSyncAt': state.lastSyncAt,
      if (state.transportLastSuccess.isNotEmpty)
        'transportLastSuccess': state.transportLastSuccess,
      if (state.snapshotPushSeq.isNotEmpty)
        'snapshotPush': state.snapshotPushSeq,
      if (state.snapshotPushId.isNotEmpty)
        'snapshotPushId': state.snapshotPushId,
      'log': [for (final entry in state.log) entry.toJson()],
      'activity': [for (final entry in state.activity) entry.toJson()],
      'peers': [for (final peer in state.peers) peer.toJson()],
      if (state.lanEndpoints.isNotEmpty)
        'lanEndpoints': [
          for (final endpoint in state.lanEndpoints) endpoint.toJson(),
        ],
    };
  }

  /// 解码 `sync_state_v2`；载荷根本不是 JSON 对象时返回 null。
  ///
  /// 字段级容错与存储层原来的解析规则一致：类型不符按默认值、非法条目丢弃、
  /// 超限截断。不会抛异常——调用方只按「有没有可用状态」分支（解析失败 /
  /// 损坏时仍走设备身份恢复，不能把身份一起重生成）。
  static SyncPersistedState? decode(Object? raw) {
    if (raw is! Map) return null;

    final categories = <SyncCategory, bool>{
      for (final category in SyncCategory.values)
        category: category.defaultEnabled,
    };
    final storedCategories = raw['categories'];
    if (storedCategories is Map) {
      for (final category in SyncCategory.values) {
        final value = storedCategories[category.name];
        if (value is bool) categories[category] = value;
      }
    }

    final transports = <String>{};
    final storedTransports = raw['transports'];
    if (storedTransports is List) {
      transports.addAll(storedTransports.whereType<String>());
    }

    final manualPeers = <ManualPeer>[];
    final storedManualPeers = raw['manualPeers'];
    if (storedManualPeers is List) {
      for (final item in storedManualPeers) {
        final peer = _tryParse(ManualPeer.fromJson, item);
        if (peer != null) manualPeers.add(peer);
      }
    }

    final notifiedPeers = <String>{};
    final storedNotifiedPeers = raw['notifiedPeers'];
    if (storedNotifiedPeers is List) {
      notifiedPeers.addAll(storedNotifiedPeers.whereType<String>());
    }

    // 名册按 deviceId 去重（后写覆盖前写，位置保持首次插入序），与运行时
    // 的 Map 语义一致；上限只看有效条目。
    final peers = <String, SyncPeerState>{};
    final storedPeers = raw['peers'];
    if (storedPeers is List) {
      for (final item in storedPeers) {
        final peer = _tryParse(SyncPeerState.fromJson, item);
        if (peer != null && peers.length < peerLimit) {
          peers[peer.deviceId] = peer;
        }
      }
    }

    final lanEndpoints = <String, LanPeerEndpoint>{};
    final storedLanEndpoints = raw['lanEndpoints'];
    if (storedLanEndpoints is List) {
      for (final item in storedLanEndpoints) {
        final endpoint = _tryParse(LanPeerEndpoint.fromJson, item);
        // 非法条目（不可路由地址 / 越界端口 / 空 id）直接丢弃，不拖垮整份状态。
        if (endpoint != null && isValidLanEndpoint(endpoint)) {
          lanEndpoints[endpoint.deviceId] = endpoint;
        }
        if (lanEndpoints.length >= lanEndpointLimit) break;
      }
    }

    return SyncPersistedState(
      deviceId: raw['deviceId'] is String ? raw['deviceId'] as String : '',
      deviceName: raw['deviceName'] is String
          ? raw['deviceName'] as String
          : '',
      categories: categories,
      transports: transports,
      webdav: WebDavConfig.fromJson(raw['webdav']),
      cellularPolicy: SyncCellularPolicy.parse(
        raw['cellularPolicy'] is String
            ? raw['cellularPolicy'] as String
            : null,
      ),
      manualPeers: manualPeers,
      notifiedPeers: notifiedPeers,
      lanHttpPort: _readInt(raw['lanHttpPort']),
      stamps: _readStampsState(raw),
      lastSyncAt: _readInt(raw['lastSyncAt']),
      transportLastSuccess: _readIntMap(raw['transportLastSuccess']),
      snapshotPushSeq: _readIntMap(raw['snapshotPush']),
      snapshotPushId: _readStringMap(raw['snapshotPushId']),
      log: _readLog(raw['log']),
      activity: _readActivity(raw['activity']),
      peers: peers.values.toList(),
      lanEndpoints: lanEndpoints.values.toList(),
    );
  }

  /// 端点合法性：可路由 IP 字面量、非空设备 id、端口在合法范围、有验证时间。
  ///
  /// `verifiedAt <= 0` 的端点不能进入表：没有验证时间的条目永远不会被
  /// 180 天淘汰规则命中，会永久留在状态里。运行时回写（`rememberLanEndpoint`）
  /// 与解码共用这一判据，避免两侧对「什么是合法端点」各有一套。
  static bool isValidLanEndpoint(LanPeerEndpoint endpoint) {
    if (endpoint.deviceId.trim().isEmpty) return false;
    if (!isRoutablePeerAddress(endpoint.host)) return false;
    if (endpoint.httpPort <= 0 || endpoint.httpPort > 65535) return false;
    if (endpoint.probePort < 0 || endpoint.probePort > 65535) return false;
    if (endpoint.verifiedAt <= 0) return false;
    return true;
  }

  static int _readInt(Object? raw) => raw is num ? raw.toInt() : 0;

  /// 单条解析失败（字段类型不符）只丢这一条，不拖垮整份状态。
  ///
  /// 条目级 `fromJson` 对类型仍是严格转换（`as num?` 等），持久化载荷被
  /// 手改 / 写坏时会抛 TypeError；这里是唯一的兜底点，保证解码总是不抛。
  static T? _tryParse<T>(T? Function(Object?) parse, Object? raw) {
    try {
      return parse(raw);
    } catch (_) {
      return null;
    }
  }

  static SyncVersion _readBaseline(Object? raw) {
    if (raw is! Map) return SyncVersion.zero;
    return SyncVersion.fromJson(raw) ?? SyncVersion.zero;
  }

  /// 编码一张登记表：只写内容哈希 + 版本，空表仍是空对象（形状基线）。
  static Map<String, dynamic> _encodeStamps(Map<String, SyncStamp> stamps) => {
    for (final entry in stamps.entries) entry.key: entry.value.toJson(),
  };

  /// 解码发号器基线与各类别戳表；旧键名与字段一一对应，错误类型按空表处理。
  static SyncStampBookState _readStampsState(Map raw) {
    List<String> knownIds = const [];
    final storedKnownScripts = raw['knownScripts'];
    if (storedKnownScripts is List) {
      knownIds = storedKnownScripts.whereType<String>().toList();
    }
    return SyncStampBookState(
      stampBaseline: _readBaseline(raw['stampSeq']),
      tables: {
        SyncStampTableKind.settings: SyncStampTableData(
          stamps: _readStamps(raw['settings']),
        ),
        SyncStampTableKind.scripts: SyncStampTableData(
          stamps: _readStamps(raw['scriptStamps']),
          tombstones: _readStamps(raw['scriptTombstones']),
          knownIds: knownIds,
          active: SyncStamp.fromJson(raw['activeScript']),
        ),
        SyncStampTableKind.covers: SyncStampTableData(
          stamps: _readStamps(raw['coverStamps']),
          tombstones: _readStamps(raw['coverTombstones']),
        ),
        SyncStampTableKind.aiBatches: SyncStampTableData(
          stamps: _readStamps(raw['aiBatchStamps']),
          tombstones: _readStamps(raw['aiBatchTombstones']),
          active: SyncStamp.fromJson(raw['activeAiBatch']),
        ),
        SyncStampTableKind.session: SyncStampTableData(
          active: SyncStamp.fromJson(raw['sessionStamp']),
        ),
      },
    );
  }

  /// 登记表：键统一转字符串（JSON 键本来就是字符串），值无效则跳过该键。
  static Map<String, SyncStamp> _readStamps(Object? raw) {
    final stamps = <String, SyncStamp>{};
    if (raw is! Map) return stamps;
    for (final entry in raw.entries) {
      final stamp = SyncStamp.fromJson(entry.value);
      if (stamp != null) stamps[entry.key.toString()] = stamp;
    }
    return stamps;
  }

  /// kind → 时间 / 位置的整数映射；非数值条目跳过。
  static Map<String, int> _readIntMap(Object? raw) {
    final values = <String, int>{};
    if (raw is! Map) return values;
    for (final entry in raw.entries) {
      final value = entry.value;
      if (value is num) values[entry.key.toString()] = value.toInt();
    }
    return values;
  }

  /// 文本映射；非字符串条目跳过。
  static Map<String, String> _readStringMap(Object? raw) {
    final values = <String, String>{};
    if (raw is! Map) return values;
    for (final entry in raw.entries) {
      final value = entry.value;
      if (value is String && value.isNotEmpty) {
        values[entry.key.toString()] = value;
      }
    }
    return values;
  }

  static List<SyncLogEntry> _readLog(Object? raw) {
    final entries = <SyncLogEntry>[];
    if (raw is! List) return entries;
    for (final item in raw) {
      final entry = _tryParse(SyncLogEntry.fromJson, item);
      if (entry != null && entries.length < logLimit) entries.add(entry);
    }
    return entries;
  }

  static List<SyncActivityEntry> _readActivity(Object? raw) {
    final entries = <SyncActivityEntry>[];
    if (raw is! List) return entries;
    for (final item in raw) {
      final entry = _tryParse(SyncActivityEntry.fromJson, item);
      if (entry != null && entries.length < activityLimit) entries.add(entry);
    }
    return entries;
  }
}

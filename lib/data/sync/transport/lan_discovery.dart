/// 局域网发现层（`MSD/1`）：二进制公告 + HMAC + presence + 事件。
///
/// 报文布局：
/// `magic(3,'MSD') | version(1,=1) | type(1) | mac(16) | bodyLen(2, BE) | body`。
/// `type`：1 = announce，2 = ack。`body` 是 UTF-8 JSON（≤1024B）。
///
/// 认证与解析顺序是硬约束：**先按来源 IP 限流 → 验 MAC → 再解析 JSON**。
/// 未通过 MAC 的字节不被当作任何协议（旧版 JSON 探测包首字节是 `{`，这里
/// 直接静默丢弃：不识别、不计数、不提示，见 ADR-0003 的硬断代章节）。
///
/// UDP 只负责发现；载荷与存活检查都走每设备自带的 HTTP 端点。正常空闲轮
/// 不广播，只对 presence / 已知端点做 ≤8 个单播；蜂窝网络下连单播公告也不发。
///
/// IPv4 广播 / 组播除主 wildcard socket 外，还从每个可路由接口的独立 socket
/// 发出（多网卡 / VPN 下不依赖默认路由）；接口 socket 的临时源端口不对外，
/// presence 的探测端口以认证报文里的 `probe` 为准。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:logging/logging.dart';

import '../../../domain/models/device_sync.dart';
import '../../../utils/peer_address.dart';
import '../lan_runtime.dart';
import '../sync_crypto.dart';
import 'lan_pairing_packet.dart';

/// `MSD/1` 线上格式与报文编解码。
abstract final class Msd1 {
  static const String magic = 'MSD';
  static const int version = 1;

  static const int typeAnnounce = 1;
  static const int typeAck = 2;

  /// 固定头：magic(3) + version(1) + type(1) + mac(16) + bodyLen(2)。
  static const int headerLength = 23;
  static const int macOffset = 5;
  static const int bodyLengthOffset = 21;

  static const int maxBodyLength = 1024;
  static const int maxNameRunes = 64;
  static const int maxAddresses = 8;
  static const int maxDeviceIdLength = 128;

  /// IPv4 组播地址（RFC 2365 本地范围；与 v6 的 `ff02::4d4f:4c49` 对应）。
  static const String ipv4MulticastHost = '224.0.0.169';

  /// IPv6 链路本地组播地址（"MOLI" 的十六进制形态）。
  static const String ipv6MulticastHost = 'ff02::4d4f:4c49';

  /// 编码一条报文。MAC 覆盖 `header_without_mac + body`：头部去掉 mac 后为
  /// `magic/version/type/bodyLen`，长度也参与认证，篡改长度会直接认证失败。
  static Uint8List encode(LanDiscoveryMessage message, Uint8List key) {
    final body = _encodeBody(message);
    final packet = BytesBuilder(copy: false)
      ..add(ascii.encode(magic))
      ..addByte(version)
      ..addByte(message.type)
      ..add(Uint8List(16))
      ..addByte((body.length >> 8) & 0xff)
      ..addByte(body.length & 0xff)
      ..add(body);
    final bytes = packet.toBytes();
    final macInput = <int>[
      ...bytes.sublist(0, macOffset),
      ...bytes.sublist(bodyLengthOffset, headerLength),
      ...body,
    ];
    bytes.setRange(
      macOffset,
      macOffset + SyncCodec.discoveryMacLength,
      SyncCodec.discoveryMac(key, macInput),
    );
    return bytes;
  }

  /// 解码并认证；任何失败（长度、magic、版本、类型、MAC、JSON、字段）都
  /// 返回 null。调用方只把它当作未知字节静默丢弃。
  static LanDiscoveryMessage? decode(Uint8List packet, Uint8List key) {
    if (packet.length < headerLength) return null;
    // 旧 JSON 探测包 / 任意文本：首个字节不是 magic，按未知字节丢弃。
    if (packet[0] == 0x7b) return null;
    for (var i = 0; i < magic.length; i++) {
      if (packet[i] != magic.codeUnitAt(i)) return null;
    }
    if (packet[magic.length] != version) return null;
    final type = packet[magic.length + 1];
    if (type != typeAnnounce && type != typeAck) return null;
    final bodyLength =
        (packet[bodyLengthOffset] << 8) | packet[bodyLengthOffset + 1];
    if (bodyLength > maxBodyLength) return null;
    if (packet.length != headerLength + bodyLength) return null;
    final body = Uint8List.sublistView(packet, headerLength);
    final macInput = <int>[
      ...packet.sublist(0, macOffset),
      ...packet.sublist(bodyLengthOffset, headerLength),
      ...body,
    ];
    final expected = SyncCodec.discoveryMac(key, macInput);
    var diff = 0;
    for (var i = 0; i < expected.length; i++) {
      diff |= expected[i] ^ packet[macOffset + i];
    }
    if (diff != 0) return null;

    final Object? raw;
    try {
      raw = jsonDecode(utf8.decode(body));
    } catch (_) {
      return null;
    }
    if (raw is! Map) return null;
    final map = raw.cast<String, dynamic>();
    final deviceId = map['id'];
    final nonce = map['nonce'];
    final boot = map['boot'];
    if (deviceId is! String ||
        deviceId.isEmpty ||
        deviceId.length > maxDeviceIdLength) {
      return null;
    }
    if (nonce is! String || nonce.isEmpty || nonce.length > 64) return null;
    if (boot is! String || boot.isEmpty || boot.length > 32) return null;
    return LanDiscoveryMessage(
      type: type,
      deviceId: deviceId,
      name: _clampRunes(
        map['name'] is String ? map['name'] as String : '',
        maxNameRunes,
      ),
      httpPort: _port(map['http']),
      probePort: _port(map['probe']),
      addresses: _stringList(map['addrs'], maxAddresses),
      snapshotId: map['snap'] is String
          ? _clampRunes(map['snap'] as String, 128)
          : '',
      journalHead: map['head'] is num ? (map['head'] as num).toInt() : null,
      categories: _stringList(map['cats'], 16),
      nonce: nonce,
      bootId: boot,
    );
  }

  static List<int> _encodeBody(LanDiscoveryMessage message) {
    var name = _clampRunes(message.name, maxNameRunes);
    var addresses = message.addresses.take(maxAddresses).toList();
    var categories = message.categories.take(16).toList();
    var snapshotId = _clampRunes(message.snapshotId, 128);

    List<int> build() => utf8.encode(
      jsonEncode({
        'id': message.deviceId,
        'name': name,
        'http': message.httpPort,
        'probe': message.probePort,
        'addrs': addresses,
        'snap': snapshotId,
        'head': message.journalHead,
        'cats': categories,
        'nonce': message.nonce,
        'boot': message.bootId,
      }),
    );

    var body = build();
    if (body.length <= maxBodyLength) return body;
    // 超限逐级截断（地址 → 分类 → 指纹 → 名称），保证不会产生 IP 分片。
    addresses = const [];
    body = build();
    if (body.length <= maxBodyLength) return body;
    categories = const [];
    body = build();
    if (body.length <= maxBodyLength) return body;
    snapshotId = '';
    name = _clampRunes(name, 32);
    body = build();
    if (body.length <= maxBodyLength) return body;
    name = '';
    body = build();
    if (body.length > maxBodyLength) {
      throw ArgumentError('局域网公告超过 $maxBodyLength 字节上限');
    }
    return body;
  }

  static int _port(Object? raw) {
    if (raw is! num) return 0;
    final value = raw.toInt();
    return value < 0 || value > 65535 ? 0 : value;
  }

  static List<String> _stringList(Object? raw, int limit) {
    if (raw is! List) return const [];
    final values = <String>[];
    for (final item in raw) {
      if (item is! String || item.isEmpty) continue;
      values.add(_clampRunes(item, 128));
      if (values.length >= limit) break;
    }
    return values;
  }

  /// 按 Unicode 码点截断（不能用 `substring` 切开代理对，否则 JSON 编码会
  /// 产生非法 UTF-8）。
  static String _clampRunes(String value, int limit) {
    if (value.runes.length <= limit) return value;
    return String.fromCharCodes(value.runes.take(limit));
  }
}

/// 一条认证通过的 `MSD/1` 公告 / 应答。
class LanDiscoveryMessage {
  const LanDiscoveryMessage({
    required this.type,
    required this.deviceId,
    required this.name,
    required this.httpPort,
    required this.probePort,
    required this.addresses,
    required this.snapshotId,
    required this.journalHead,
    required this.categories,
    required this.nonce,
    required this.bootId,
  });

  final int type;
  final String deviceId;
  final String name;
  final int httpPort;
  final int probePort;
  final List<String> addresses;
  final String snapshotId;
  final int? journalHead;
  final List<String> categories;

  /// 同一 burst 复用（接收端按 `(deviceId, nonce)` 30 秒去重）。
  final String nonce;

  /// 每次进程启动随机生成；对端重启后即使 head 未变也视为重新上线。
  final String bootId;

  bool get isAnnounce => type == Msd1.typeAnnounce;
  bool get isAck => type == Msd1.typeAck;
}

/// 发现的在线对端（`deviceId → 端点 / 内容指纹 / 最近听到`）。
class LanPresence {
  const LanPresence({
    required this.deviceId,
    required this.name,
    required this.host,
    required this.httpPort,
    required this.probePort,
    required this.addresses,
    required this.snapshotId,
    required this.journalHead,
    required this.bootId,
    required this.lastHeardAt,
    required this.epoch,
  });

  final String deviceId;
  final String name;

  /// UDP 来源地址（真实可达的观测值；候选 `addresses` 只用于优先尝试）。
  final String host;
  final int httpPort;
  final int probePort;
  final List<String> addresses;
  final String snapshotId;
  final int? journalHead;
  final String bootId;
  final int lastHeardAt;

  /// 产生这条记录时的网络代次（换网后旧代次的记录不再作为首选）。
  final int epoch;

  LanPeerSighting toSighting() => LanPeerSighting(
    deviceId: deviceId,
    name: name,
    host: host,
    httpPort: httpPort,
    probePort: probePort,
    snapshotId: snapshotId,
    journalHead: journalHead,
    bootId: bootId,
    observedAt: lastHeardAt,
  );
}

/// `(deviceId, nonce)` 去重：广播 + 组播重复到达只产生一次 sighting。
class DiscoveryNonceCache {
  DiscoveryNonceCache({
    this.window = const Duration(seconds: 30),
    this.maxEntries = 512,
  });

  final Duration window;
  final int maxEntries;
  final Map<String, int> _seen = {};

  /// 返回 true = 第一次见到；false = 窗口内重复。
  bool accept(String deviceId, String nonce, int nowMs) {
    final expiry = nowMs + window.inMilliseconds;
    _seen.removeWhere((_, expiresAt) => expiresAt <= nowMs);
    final key = '$deviceId\u0000$nonce';
    final existing = _seen[key];
    if (existing != null && existing > nowMs) return false;
    if (_seen.length >= maxEntries) {
      _seen.remove(_seen.keys.first);
    }
    _seen[key] = expiry;
    return true;
  }

  void clear() => _seen.clear();
}

/// 入站限流：每来源 20 包/10s、全局 100 包/10s。先限流再验 MAC。
///
/// 来源表必须有界：源 IP 可以伪造，按来源建 map 不能无限增长。超过
/// [maxSources] 时淘汰最久没有活动的来源（只淘汰记账，不影响已通过限流
/// 的包）。
class DiscoveryRateLimiter {
  DiscoveryRateLimiter({
    this.perSourceLimit = 20,
    this.globalLimit = 100,
    this.maxSources = 64,
    this.window = const Duration(seconds: 10),
  });

  final int perSourceLimit;
  final int globalLimit;
  final int maxSources;
  final Duration window;
  final Map<String, List<int>> _bySource = {};
  final List<int> _global = [];

  /// 当前记账的来源数（测试 / 诊断用；有界）。
  int get sourceCount => _bySource.length;

  bool allow(String source, int nowMs) {
    final cutoff = nowMs - window.inMilliseconds;
    var sourceEvents = _bySource[source];
    if (sourceEvents == null) {
      // 新来源：先腾出位置。淘汰按“最后活动时间”，没有活动的旧条目优先。
      _bySource.removeWhere((_, events) => events.isEmpty);
      if (_bySource.length >= maxSources) _evictOldestSource();
      sourceEvents = <int>[];
      _bySource[source] = sourceEvents;
    }
    sourceEvents.removeWhere((at) => at <= cutoff);
    if (sourceEvents.length >= perSourceLimit) return false;
    _global.removeWhere((at) => at <= cutoff);
    if (_global.length >= globalLimit) return false;
    sourceEvents.add(nowMs);
    _global.add(nowMs);
    return true;
  }

  void clear() {
    _bySource.clear();
    _global.clear();
  }

  void _evictOldestSource() {
    String? oldestSource;
    var oldestAt = 1 << 62;
    for (final entry in _bySource.entries) {
      final lastAt = entry.value.isEmpty ? -1 : entry.value.last;
      if (lastAt < oldestAt) {
        oldestAt = lastAt;
        oldestSource = entry.key;
      }
    }
    if (oldestSource != null) _bySource.remove(oldestSource);
  }
}

/// 已知端点的单播探测目标。
typedef LanProbeTarget = ({String host, int port});

/// `discover` / `rediscover` 的结束状态。
enum LanDiscoveryOutcome {
  /// 正常完成本轮探测等待（含零应答等满窗口）。
  completed,

  /// 按运行策略跳过（后台 / 蜂窝 / 无密钥 / 无可用 UDP 端口），不是取消。
  skipped,

  /// 轮次进行中被取消（新调用取代、stop、退后台或换网重绑终止等待）。
  cancelled,
}

/// 单播探测目标（带可选设备 id，供响应匹配按 deviceId / 来源 host 对齐）。
class LanUnicastTarget {
  const LanUnicastTarget({
    required this.host,
    required this.port,
    this.deviceId = '',
  });

  final String host;
  final int port;
  final String deviceId;
}

/// 选择本轮单播探测目标（≤[maxTargets] 个）。
///
/// 显式目标（测试注入 [injected] 与用户 [manual]）保持输入顺序并优先保留；
/// [presence] / [knownPeers] 按最近听到（`lastHeardAt`）与最近验证
/// （`verifiedAt`）混排倒序，避免旧的已知端点挤掉刚听到的 presence。同一
/// 非空 deviceId 只保留更新鲜的端点（手动地址无时间戳按 0 计，近期 presence
/// / known 命中会替换同设备的旧手动地址）；随后按归一 `host:port` 去重。
List<LanUnicastTarget> selectUnicastTargets({
  required Iterable<LanProbeTarget> injected,
  required Iterable<ManualPeer> manual,
  required Iterable<LanPeerEndpoint> knownPeers,
  required Iterable<LanPresence> presence,
  required int fallbackProbePort,
  required String selfDeviceId,
  int maxTargets = LanDiscovery.maxUnicastTargets,
}) {
  if (maxTargets <= 0) return const [];
  final candidates = <_UnicastCandidate>[];
  var order = 0;

  void addExplicit({
    required String host,
    required int port,
    required String deviceId,
  }) {
    final normalized = normalizePeerHost(host);
    if (normalized.isEmpty || port <= 0) return;
    candidates.add(
      _UnicastCandidate(
        target: LanUnicastTarget(
          host: normalized,
          port: port,
          deviceId: deviceId,
        ),
        explicit: true,
        seenAt: 0,
        sourceRank: 2,
        order: order++,
      ),
    );
  }

  void addTimed({
    required String host,
    required int port,
    required String deviceId,
    required int seenAt,
    required int sourceRank,
  }) {
    if (deviceId == selfDeviceId) return;
    final normalized = normalizePeerHost(host);
    if (normalized.isEmpty || port <= 0) return;
    candidates.add(
      _UnicastCandidate(
        target: LanUnicastTarget(
          host: normalized,
          port: port,
          deviceId: deviceId,
        ),
        explicit: false,
        seenAt: seenAt,
        sourceRank: sourceRank,
        order: order++,
      ),
    );
  }

  for (final target in injected) {
    if (target.port <= 0) continue;
    addExplicit(host: target.host, port: target.port, deviceId: '');
  }
  for (final peer in manual) {
    if (peer.deviceId == selfDeviceId) continue;
    addExplicit(
      host: peer.host,
      port: peer.probePort > 0 ? peer.probePort : fallbackProbePort,
      deviceId: peer.deviceId,
    );
  }
  for (final endpoint in knownPeers) {
    addTimed(
      host: endpoint.host,
      port: endpoint.probePort > 0 ? endpoint.probePort : fallbackProbePort,
      deviceId: endpoint.deviceId,
      seenAt: endpoint.verifiedAt,
      sourceRank: 0,
    );
  }
  for (final peer in presence) {
    addTimed(
      host: peer.host,
      port: peer.probePort > 0 ? peer.probePort : fallbackProbePort,
      deviceId: peer.deviceId,
      seenAt: peer.lastHeardAt,
      sourceRank: 1,
    );
  }

  bool isFresher(_UnicastCandidate candidate, _UnicastCandidate current) {
    final freshness = candidate.seenAt.compareTo(current.seenAt);
    if (freshness != 0) return freshness > 0;
    final source = candidate.sourceRank.compareTo(current.sourceRank);
    if (source != 0) return source > 0;
    return candidate.order < current.order;
  }

  // 同 deviceId 先决议胜者：手动地址无时间戳（0），更新鲜的 presence / known
  // 会替换旧手动地址；没有更新鲜端点时显式目标仍在后续排序里优先。
  final winners = <String, _UnicastCandidate>{};
  for (final candidate in candidates) {
    final id = candidate.target.deviceId;
    if (id.isEmpty) continue;
    final current = winners[id];
    if (current == null || isFresher(candidate, current)) {
      winners[id] = candidate;
    }
  }
  candidates.removeWhere((candidate) {
    final id = candidate.target.deviceId;
    return id.isNotEmpty && !identical(winners[id], candidate);
  });

  candidates.sort((a, b) {
    if (a.explicit != b.explicit) return a.explicit ? -1 : 1;
    if (a.explicit) return a.order.compareTo(b.order);
    final freshness = b.seenAt.compareTo(a.seenAt);
    if (freshness != 0) return freshness;
    final source = b.sourceRank.compareTo(a.sourceRank);
    if (source != 0) return source;
    return a.order.compareTo(b.order);
  });

  final selected = <LanUnicastTarget>[];
  final seenEndpoints = <String>{};
  for (final candidate in candidates) {
    final target = candidate.target;
    final endpointKey = '${normalizePeerHost(target.host)}\u0000${target.port}';
    if (seenEndpoints.contains(endpointKey)) continue;
    selected.add(target);
    seenEndpoints.add(endpointKey);
    if (selected.length >= maxTargets) break;
  }
  return selected;
}

class _UnicastCandidate {
  const _UnicastCandidate({
    required this.target,
    required this.explicit,
    required this.seenAt,
    required this.sourceRank,
    required this.order,
  });

  final LanUnicastTarget target;
  final bool explicit;
  final int seenAt;
  final int sourceRank;
  final int order;
}

/// presence 的探测端口：报文里的 `probe` 已通过 MAC 认证，优先采用。
///
/// 按接口 socket 的源端口是系统临时分配的，重启 / 换接口后不可达，不能写进
/// 候选 / `lanEndpoints`；只有旧报文没有 `probe`（0）时才退回来源端口。
int resolvePresenceProbePort({required int announced, required int source}) =>
    announced > 0 ? announced : source;

/// 是否为「同一 socket 重复加入同一接口组播」的平台 errno。
///
/// Linux / Android 98、macOS / iOS 48、Windows 10048；其余平台按 98 兜底。
/// [operatingSystem] 取 `Platform.operatingSystem`，测试可直接注入。
bool isMulticastAlreadyJoinedError(
  Object error, {
  required String operatingSystem,
}) {
  final int expected;
  if (operatingSystem == 'macos' || operatingSystem == 'ios') {
    expected = 48;
  } else if (operatingSystem == 'windows') {
    expected = 10048;
  } else {
    expected = 98;
  }
  final int? code;
  if (error is SocketException) {
    code = error.osError?.errorCode;
  } else if (error is OSError) {
    code = error.errorCode;
  } else {
    code = null;
  }
  return code == expected;
}

/// 接口是否值得尝试按接口加入组播：地址列表里至少有一个**该族可用**的地址。
///
/// 两族的可用口径不同，不能统一成「可路由」：
/// - IPv4 组播（`224.0.0.169`）要有真实网段承载：loopback 与 169.254.0.0/16
///   link-local 跳过，沿用 [isRoutablePeerAddress] 的口径；
/// - IPv6 组播（`ff02::4d4f:4c49`）是 link-local scope，fe80::/10 正是它的
///   正常承载地址，**不能跳过**；只排除 loopback（::1）。
///
/// tun / Hyper-V 虚拟网卡、刚断开还没清掉地址的接口加组会报 WSAEINVAL
/// （Windows 10022），空地址表也直接跳过：逐接口尝试只会制造噪音。
bool isUsableMulticastInterface(Iterable<InternetAddress> addresses) {
  for (final address in addresses) {
    if (address.type == InternetAddressType.IPv6) {
      // fe80::/10 在这里是正常的组播承载，只排除 loopback。
      if (!address.isLoopback) return true;
      continue;
    }
    if (isRoutablePeerAddress(address.address)) return true;
  }
  return false;
}

/// 组播加组失败的聚合日志：失败集合与本机上次记录的一致就不打。
///
/// 返回 null = 不写日志（集合未变，或失败已全部恢复）。`previous` 是上次
/// 记录的失败集合（跨 socket 代际保留），`current` 是本代实际失败的接口；
/// [total] 是本代尝试加组的接口数，用于「2/4 个接口未加入」这类口径。
String? multicastJoinFailureLog(
  Set<String> previous,
  Set<String> current, {
  String label = '',
  int total = 0,
}) {
  if (current.isEmpty) return null;
  if (current.length == previous.length && current.every(previous.contains)) {
    return null;
  }
  final names = current.toList()..sort();
  final prefix = label.isEmpty ? '' : '$label ';
  return '$prefix组播接收：${names.length}/$total 个接口未加入'
      '（${names.join(', ')}），默认接口仍可用';
}

/// 发现层：UDP 绑定 / 公告 burst / presence / 事件流。
///
/// 只处理发现，不碰 HTTP；传输层把 presence 与手动 / 持久化端点合并成候选。
class LanDiscovery {
  LanDiscovery({
    required this.runtime,
    this._snapshotIdProvider,
    this._journalHeadProvider,
    this._categoriesProvider,
    this._probeTargetsProvider,
    Future<RawDatagramSocket> Function(InternetAddress address, int port)?
    udpBinder,
    this.candidateWindow = const Duration(milliseconds: 400),
    this.fullWindow = const Duration(milliseconds: 1200),
    this.supplementaryWindow = const Duration(milliseconds: 800),
    this.quietWindow = defaultQuietWindow,
    int Function()? nowMs,
  }) : _udpBinder = udpBinder ?? _bindDatagram,
       _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  /// presence 上限（防伪造公告灌爆内存）。
  static const int maxPeers = 32;

  /// 每次公告 / 单播探测最多带 8 个已知端点。
  static const int maxUnicastTargets = 8;

  /// presence 条目存活时长：超过后从视图 / 候选 / 单播目标中排除。
  static const Duration presenceTtl = Duration(minutes: 10);

  /// 广播轮收到认证响应后的静默窗口；每个新响应都会重置。
  static const Duration defaultQuietWindow = Duration(milliseconds: 250);

  /// 公告 burst 的发送时刻（启动 / 回前台 / 换网）。
  static const List<int> burstDelaysMs = [100, 500, 2000];

  /// 本机接口指纹刷新节流：换网要尽快发现，但不能每轮都枚举接口。
  static const Duration interfaceScanInterval = Duration(seconds: 60);

  /// 进程启动随机 boot id（同进程多实例共用；对端据此识别重启）。
  static final String bootId = _base64Url(_randomBytes(8));

  final LanRuntime runtime;
  final String Function()? _snapshotIdProvider;
  final int Function()? _journalHeadProvider;
  final List<String> Function()? _categoriesProvider;
  final List<LanProbeTarget> Function()? _probeTargetsProvider;
  final Future<RawDatagramSocket> Function(InternetAddress address, int port)
  _udpBinder;
  final int Function() _nowMs;

  final Duration candidateWindow;
  final Duration fullWindow;
  final Duration supplementaryWindow;
  final Duration quietWindow;

  String get deviceId => runtime.deviceId;
  int get _udpPort => runtime.udpPort;
  bool get _isCellularNow => runtime.isCellular?.call() ?? false;

  final Logger _logger = Logger('molia.sync.discovery');
  final StreamController<LanPeerSighting> _sightings =
      StreamController<LanPeerSighting>.broadcast();

  /// MSP 配对发现事件：与 sightings / presence 完全分开，不写名册。
  final StreamController<LanPairingDatagram> _pairingDatagrams =
      StreamController<LanPairingDatagram>.broadcast();
  final Map<String, LanPresence> _presence = {};
  final DiscoveryNonceCache _nonces = DiscoveryNonceCache();

  /// 当前在等的发现响应（同一时间只保留最新一轮）。
  _DiscoveryWait? _activeWait;
  int _discoverCallGeneration = 0;
  final DiscoveryRateLimiter _rateLimiter = DiscoveryRateLimiter();

  /// MSP 独立限流：伪造配对包不能挤掉正常同步公告。
  final MspRateLimiter _pairingRateLimiter = MspRateLimiter();

  RawDatagramSocket? _udp4;
  RawDatagramSocket? _udp6;
  StreamSubscription<RawSocketEvent>? _sub4;
  StreamSubscription<RawSocketEvent>? _sub6;

  /// 每个可路由 IPv4 接口一个 socket（port 0）；用于让广播 / 组播真正从该
  /// 接口出去，不依赖系统默认路由。
  final Map<String, _InterfaceSocket> _interfaceSockets = {};

  /// 串行化接口 socket 重建：换网事件可能连续到达，不能让两次绑定交错。
  Future<void> _interfaceSyncTail = Future<void>.value();

  /// 串行化主 socket 重绑：connectivity 事件与 discover 可能同时触发。
  Future<void> _udpRebindTail = Future<void>.value();

  /// 换网 / 回前台重绑的网络刷新屏障：refresh 开始前登记，refresh + 实际
  /// 重绑都完成（或 stop 释放）后完成；期间的 discover 在发包前等待它。
  final Set<Completer<void>> _networkRebindBarriers = {};

  /// 主 socket 代次：每次真正开始关闭 / 重绑 socket 时递增。
  int _udpEpoch = 0;

  /// 运行会话代次：stop / start 递增，旧会话里挂起的 refresh 不再触发重绑。
  int _sessionGeneration = 0;

  /// 主 socket 按接口加入组播的记账（按 socket identity 失效）。
  final _MulticastJoinTracker _ipv4MulticastJoins = _MulticastJoinTracker();
  final _MulticastJoinTracker _ipv6MulticastJoins = _MulticastJoinTracker();

  /// 已提示过的组播加组失败接口集合（按 `IPv4` / `IPv6` 分开）。
  ///
  /// 不随 socket 重绑清空：回前台 / 换网会重试加组，同一批失败不该每次刷
  /// 一条日志；失败集合变化（含全部恢复后再失败）才再提示一次。`stop()`
  /// 清空，下次启动重新提示。
  final Map<String, Set<String>> _loggedJoinFailures = {};

  Uint8List? _key;

  /// `_ensureKey` 失败是否已告警；同一轮启动 / 恢复 / 换网只提示一次。
  bool _keyFailureLogged = false;
  bool _running = false;
  bool _hidden = false;
  int _networkEpoch = 0;
  String _interfaceFingerprint = '';
  bool _interfaceScanned = false;
  int? _lastInterfaceScanAt;

  /// 公告 `addrs` 候选（≤8 条，含 IPv6）。
  List<String> _ownAddresses = const [];

  /// 全部可路由 IPv4 接口（不参与 `addrs` 的 8 条上限）：每个都要建发送
  /// socket，不能因为 IPv6 混排或接口多而被截断。
  List<String> _interfaceIpv4Addresses = const [];
  bool _broadcastUnavailable = false;
  int _broadcastCount = 0;
  final List<Timer> _burstTimers = [];

  /// 认证通过的公告 / 应答事件（重复 nonce 已抑制）。
  Stream<LanPeerSighting> get sightings => _sightings.stream;

  /// MSP 配对探测 / 应答事件（无 MAC、不进 presence / 名册 / 调度器）。
  Stream<LanPairingDatagram> get pairingDatagrams => _pairingDatagrams.stream;

  List<LanPresence> get presence {
    _pruneExpiredPresence(_nowMs());
    return List.unmodifiable(_presence.values);
  }

  ({int v4, int v6}) get discoveryPorts => (
    v4: _running ? (_udp4?.port ?? 0) : 0,
    v6: _running ? (_udp6?.port ?? 0) : 0,
  );

  /// 拉取轮里主动广播的次数（测试断言「空闲轮 0 广播」用；公告 burst 不计）。
  int get broadcastCount => _broadcastCount;

  bool get broadcastUnavailable => _broadcastUnavailable;

  /// 网络代次（首次枚举 = 1，接口指纹变化时 +1）。
  int get networkEpoch => _networkEpoch;

  bool get isHidden => _hidden;

  /// 单端口提示（协议只有一格；取首选族，实际回包按来源端口走）。
  int get advertisedProbePort {
    final ports = discoveryPorts;
    return ports.v4 > 0 ? ports.v4 : ports.v6;
  }

  /// 已绑定按接口 IPv4 socket 的地址（测试 / 诊断；不含主 wildcard socket）。
  List<String> get debugInterfaceBindAddresses =>
      List.unmodifiable(_interfaceSockets.keys);

  /// 按接口 IPv4 socket 的本地端口（与 [debugInterfaceBindAddresses] 同序）。
  ///
  /// 这些是系统临时端口：接口 socket 只负责从该接口发送广播 / 组播，并接收
  /// 对端回给这个临时源端口的单播；主 socket 实际端口（标准 47825，绑定失败
  /// 时为系统分配端口）上的组播接收由主 wildcard socket 按接口 join 承担。
  /// 对外探测端口仍是 [discoveryPorts] 里的主 socket 端口。
  List<int> get debugInterfacePorts => List.unmodifiable([
    for (final entry in _interfaceSockets.values) entry.socket.port,
  ]);

  /// IPv4 主 socket 进入按接口 join 流程的次数（测试 / 诊断）。
  int get debugIpv4JoinRuns => _ipv4MulticastJoins.runs;

  /// IPv4 主 socket 组播记账被重置的次数（短回前台会强制 +1）。
  int get debugIpv4JoinEpoch => _ipv4MulticastJoins.generation;

  /// 发送一条 MSP 包；[host] 为空时走 v4 广播 + v4/v6 组播，否则单播。
  ///
  /// 后台 / 蜂窝下直接拒绝：配对发现不能绕过与 MSD 相同的省电 / 流量策略。
  /// 返回 false = 未运行 / 策略禁止 / 发送失败。
  Future<bool> sendPairingPacket(
    Uint8List packet, {
    String? host,
    int? port,
  }) async {
    if (!_running || _hidden || _isCellularNow) return false;
    if (host == null || host.trim().isEmpty) {
      // MSP 探测与 MSD 公告复用同一广播路径：多网卡下也从每个接口各发一份，
      // 首次配对不必依赖默认路由。MSP 没有 nonce 去重，重复应答由
      // LanPairingService 的候选缓存按 deviceId upsert，不产生额外状态。
      return _sendBroadcast(packet, trackAvailability: false);
    }
    return _sendTo(packet, host, port ?? _udpPort);
  }

  Future<void> start() async {
    if (_running) return;
    _sessionGeneration++;
    _running = true;
    _hidden = false;
    _broadcastCount = 0;
    _broadcastUnavailable = false;
    await _ensureKey();
    // 先枚举本机地址：重绑会创建接口 socket 并按接口加入组播。start 与
    // onNetworkChanged / discover 共用同一条重绑队列，不会重复 bind / join。
    await _refreshNetwork(force: true);
    await _rebindUdp();
    if (_udp4 == null && _udp6 == null) {
      _logger.warning('UDP 发现不可用（两族绑定均失败）：只剩手动地址直连');
    }
    if (_hasSockets && !_isCellularNow) _scheduleBurst();
  }

  Future<void> stop() async {
    _running = false;
    _hidden = false;
    _sessionGeneration++;
    _invalidateDiscoveryCalls();
    _releaseNetworkRebindBarriers();
    _cancelBurst();
    // 先等在途重绑（它内部会等接口重建），再收接口、主 socket：停服后不能
    // 再挂上新监听。
    await _udpRebindTail;
    await _interfaceSyncTail;
    await _closeInterfaceSockets();
    await _closeMainSockets();
    _ipv4MulticastJoins.reset();
    _ipv6MulticastJoins.reset();
    _loggedJoinFailures.clear();
    _presence.clear();
    _nonces.clear();
    _rateLimiter.clear();
    _pairingRateLimiter.clear();
    _ownAddresses = const [];
    _interfaceIpv4Addresses = const [];
    _interfaceFingerprint = '';
    _interfaceScanned = false;
    _lastInterfaceScanAt = null;
    _networkEpoch = 0;
    _key = null;
    _keyFailureLogged = false;
    _broadcastCount = 0;
    _broadcastUnavailable = false;
  }

  /// 更新发现密钥（口令变化时由传输层传入；MAC 计算只在主 isolate）。
  void updateKey(Uint8List key) => _key = key;

  Future<void> _ensureKey() async {
    if (_key != null) return;
    final derive = runtime.discoveryKey;
    if (derive == null) return;
    try {
      final passphrase = await runtime.readPassphrase();
      if (passphrase == null || passphrase.trim().isEmpty) {
        throw const SyncCryptoException('同步口令为空');
      }
      _key = await derive(passphrase);
      _keyFailureLogged = false;
    } catch (e) {
      // 未设置口令是持续状态：启动 / 回前台 / 换网都会重试，重复告警只会
      // 刷日志；同步轮本身已经会报告 noPassphrase。
      if (!_keyFailureLogged) {
        _keyFailureLogged = true;
        _logger.warning('派生局域网发现密钥失败（收到公告时无法认证）', e);
      }
    }
  }

  /// 回前台：隐藏超过阈值由传输层决定是否重绑 UDP；这里只刷新地址与公告。
  Future<void> onAppResumed({bool rebind = false}) async {
    if (!_running) return;
    final rebindGeneration = _discoverCallGeneration;
    final session = _sessionGeneration;
    _hidden = false;
    if (rebind) {
      // 刷新与随后重绑共同占用屏障：期间新起的 discover 要等重绑完成再发包。
      final barrier = _beginNetworkRebindBarrier();
      try {
        await _refreshNetwork(force: true);
        if (!_running || session != _sessionGeneration) return;
        await _rebindUdp(generation: rebindGeneration);
      } finally {
        _endNetworkRebindBarrier(barrier);
      }
    } else {
      await _refreshNetwork(force: true);
      if (!_running) return;
      // 短隐藏也可能让旧接口 socket 半死：主 socket 按原逻辑不重绑，但接口
      // socket 无条件重建。组播成员关系也可能已失效，先清记账强制重新 join；
      // 重复 join 由 isMulticastAlreadyJoinedError 兜底。
      await _syncInterfaceSockets(rebuild: true);
      _ipv4MulticastJoins.reset();
      _ipv6MulticastJoins.reset();
      await _joinIpv4Interfaces();
      await _joinIpv6Interfaces();
    }
    if (!_running) return;
    if (_hasSockets && !_isCellularNow) _scheduleBurst();
  }

  /// 后台：取消所有公告计时器；不主动探测。
  void onAppHidden() {
    _hidden = true;
    _invalidateDiscoveryCalls();
    _cancelBurst();
  }

  /// 换网：收到 connectivity 事件就重绑 UDP（Wi-Fi 重连可能 IP 不变但旧
  /// socket 已死）；只有接口指纹变化时才清 presence / nonce，旧端点仍可先试。
  Future<void> onNetworkChanged() async {
    if (!_running) return;
    _invalidateDiscoveryCalls();
    // 重绑只取消换网之前发起的等待：刷新网络期间新起的 discover 更新，
    // 不能被这次排队重绑顺带取消。
    final rebindGeneration = _discoverCallGeneration;
    final session = _sessionGeneration;
    var changed = false;
    final barrier = _beginNetworkRebindBarrier();
    try {
      changed = await _refreshNetwork(force: true);
      if (!_running || session != _sessionGeneration) return;
      await _rebindUdp(generation: rebindGeneration);
      if (!_running || session != _sessionGeneration) return;
      if (changed) {
        _presence.clear();
        _nonces.clear();
      }
      if (!_hidden && _hasSockets && !_isCellularNow) _scheduleBurst();
    } finally {
      _endNetworkRebindBarrier(barrier);
    }
  }

  /// 跑一轮发现：有候选只单播；单播期待的目标全部认证应答即提前返回，
  /// 否则最多等 [candidateWindow]。无候选 / 强制广播：每收到一个认证响应
  /// 都重置 [quietWindow] 静默窗口，最后一个响应后静默即返回（受 [fullWindow]
  /// 兜底），零响应等满 [fullWindow]。蜂窝与后台不发任何 UDP；新调用会取代
  /// 在途轮次。
  Future<LanDiscoveryOutcome> discover({required bool force}) async {
    if (!_running) return LanDiscoveryOutcome.skipped;
    final generation = ++_discoverCallGeneration;
    _cancelActiveWait();
    if (_hidden || _isCellularNow) return LanDiscoveryOutcome.skipped;
    await _ensureKey();
    if (!_isDiscoveryCallActive(generation)) {
      return _inactiveDiscoveryOutcome(generation);
    }
    final changed = await _refreshNetwork(force: false);
    if (!_isDiscoveryCallActive(generation)) {
      return _inactiveDiscoveryOutcome(generation);
    }
    // 60s 节流窗口内换网（例如 DHCP 续租 / 静默切 Wi-Fi）时，发现层可能
    // 先看到新地址但 socket 还绑在旧接口上：立即重绑再发包。presence 保留，
    // 旧端点仍可先试。
    if (changed) await _rebindUdp(generation: generation);
    if (!_isDiscoveryCallActive(generation)) {
      return _inactiveDiscoveryOutcome(generation);
    }
    // 读取端口 / 发包前等在途重绑：不能拿旧 socket 的端口发包，也不能让
    // 早先排队的重绑在等待建立后再把它取消。
    if (!await _waitForUdpRebind(generation)) {
      return _inactiveDiscoveryOutcome(generation);
    }
    if (_key == null) return LanDiscoveryOutcome.skipped;
    final ports = discoveryPorts;
    // 两族都绑不上：不会再有新应答，直接让传输层走候选 HTTP 直连。
    if (ports.v4 == 0 && ports.v6 == 0) return LanDiscoveryOutcome.skipped;

    final now = _nowMs();
    _pruneExpiredPresence(now);
    final targets = _unicastTargets(now: now);
    final broadcast = force || !_hasCandidates || targets.isEmpty;
    _sendAnnouncement(
      broadcast: broadcast,
      countBroadcast: broadcast,
      targets: targets,
    );
    if (!_isDiscoveryCallActive(generation)) {
      return _inactiveDiscoveryOutcome(generation);
    }
    return _waitForResponses(
      broadcast: broadcast,
      targets: targets,
      maxWindow: broadcast ? fullWindow : candidateWindow,
      quietWindow: quietWindow,
      callGeneration: generation,
    );
  }

  /// 全部 HTTP 失败后的补一次广播探测（不无限重试）。
  Future<LanDiscoveryOutcome> rediscover() async {
    if (!_running || _hidden || _isCellularNow) {
      return LanDiscoveryOutcome.skipped;
    }
    final generation = ++_discoverCallGeneration;
    _cancelActiveWait();
    await _ensureKey();
    if (!_isDiscoveryCallActive(generation)) {
      return _inactiveDiscoveryOutcome(generation);
    }
    if (!await _waitForUdpRebind(generation)) {
      return _inactiveDiscoveryOutcome(generation);
    }
    if (_key == null) return LanDiscoveryOutcome.skipped;
    final ports = discoveryPorts;
    if (ports.v4 == 0 && ports.v6 == 0) return LanDiscoveryOutcome.skipped;
    final targets = _unicastTargets();
    _sendAnnouncement(broadcast: true, countBroadcast: true, targets: targets);
    if (!_isDiscoveryCallActive(generation)) {
      return _inactiveDiscoveryOutcome(generation);
    }
    return _waitForResponses(
      broadcast: true,
      targets: targets,
      maxWindow: supplementaryWindow,
      quietWindow: quietWindow,
      callGeneration: generation,
    );
  }

  /// 本地变更但本轮推送零对端：单次定向公告（只单播，不再广播）。
  Future<void> announceLocalChange() async {
    if (!_running || _hidden || _isCellularNow) return;
    await _ensureKey();
    if (_key == null) return;
    _sendAnnouncement(broadcast: false);
  }

  /// 已通过验证的持久化端点（公告 burst / 单播探测目标来源）。
  List<LanPeerEndpoint> get knownPeers => runtime.knownEndpoints;

  List<LanProbeTarget> get probeTargets =>
      _probeTargetsProvider?.call() ?? const [];

  bool get _hasCandidates {
    _pruneExpiredPresence(_nowMs());
    final manual = runtime.manualPeers?.call() ?? const <ManualPeer>[];
    return _presence.isNotEmpty ||
        knownPeers.any((peer) => peer.httpPort > 0) ||
        manual.any((peer) => peer.deviceId != deviceId) ||
        probeTargets.isNotEmpty;
  }

  bool get _hasSockets => _udp4 != null || _udp6 != null;

  bool _isDiscoveryCallActive(int generation) =>
      _running &&
      generation == _discoverCallGeneration &&
      !_hidden &&
      !_isCellularNow;

  LanDiscoveryOutcome _inactiveDiscoveryOutcome(int generation) =>
      generation != _discoverCallGeneration || !_running
      ? LanDiscoveryOutcome.cancelled
      : LanDiscoveryOutcome.skipped;

  Completer<void> _beginNetworkRebindBarrier() {
    final barrier = Completer<void>();
    _networkRebindBarriers.add(barrier);
    return barrier;
  }

  void _endNetworkRebindBarrier(Completer<void> barrier) {
    _networkRebindBarriers.remove(barrier);
    if (!barrier.isCompleted) barrier.complete();
  }

  void _releaseNetworkRebindBarriers() {
    final barriers = _networkRebindBarriers.toList(growable: false);
    _networkRebindBarriers.clear();
    for (final barrier in barriers) {
      if (!barrier.isCompleted) barrier.complete();
    }
  }

  Future<void> _awaitNetworkRebindBarriers() async {
    while (_networkRebindBarriers.isNotEmpty) {
      final pending = _networkRebindBarriers
          .map((barrier) => barrier.future)
          .toList(growable: false);
      await Future.wait(pending);
    }
  }

  Future<bool> _waitForUdpRebind(int generation) async {
    while (true) {
      final tail = _udpRebindTail;
      await _awaitNetworkRebindBarriers();
      if (!_isDiscoveryCallActive(generation)) return false;
      if (!identical(tail, _udpRebindTail) ||
          _networkRebindBarriers.isNotEmpty) {
        continue;
      }
      await tail;
      if (!_isDiscoveryCallActive(generation)) return false;
      if (!identical(tail, _udpRebindTail) ||
          _networkRebindBarriers.isNotEmpty) {
        continue;
      }
      return true;
    }
  }

  void _pruneExpiredPresence(int now) {
    if (_presence.isEmpty) return;
    final ttlMs = presenceTtl.inMilliseconds;
    _presence.removeWhere((_, presence) => now - presence.lastHeardAt >= ttlMs);
  }

  /// 取消正在等待的发现响应与在途 discover / rediscover 调用（stop、退后台、
  /// 换网重绑时调用），任何等待方都会立即完成而不是挂起。
  void _invalidateDiscoveryCalls() {
    _discoverCallGeneration++;
    _cancelActiveWait();
  }

  void _cancelActiveWait() {
    final wait = _activeWait;
    if (wait == null) return;
    _finishWait(wait, outcome: LanDiscoveryOutcome.cancelled);
  }

  /// 重绑真正开始关闭 socket 时才递增代次；只取消早于本次重绑的等待，
  /// 刷新网络期间新发起的 discover 以更新的一轮为准，不会被排队重绑顺带取消。
  void _cancelActiveWaitBeforeRebind(int rebindGeneration) {
    final wait = _activeWait;
    if (wait == null || wait.finished) return;
    if (wait.callGeneration <= rebindGeneration && wait.udpEpoch < _udpEpoch) {
      _finishWait(wait, outcome: LanDiscoveryOutcome.cancelled);
    }
  }

  Future<LanDiscoveryOutcome> _waitForResponses({
    required bool broadcast,
    required List<LanUnicastTarget> targets,
    required Duration maxWindow,
    required Duration quietWindow,
    required int callGeneration,
  }) {
    _cancelActiveWait();
    if (maxWindow <= Duration.zero) {
      return Future.value(LanDiscoveryOutcome.completed);
    }
    if (!broadcast && targets.isEmpty) {
      return Future.value(LanDiscoveryOutcome.completed);
    }
    final effectiveQuiet = quietWindow > maxWindow ? maxWindow : quietWindow;
    final wait = _DiscoveryWait(
      broadcast: broadcast,
      targets: targets,
      quietWindow: effectiveQuiet,
      callGeneration: callGeneration,
      udpEpoch: _udpEpoch,
    );
    _activeWait = wait;
    wait.maxTimer = Timer(maxWindow, () => _finishWait(wait));
    return wait.completer.future;
  }

  void _finishWait(
    _DiscoveryWait wait, {
    LanDiscoveryOutcome outcome = LanDiscoveryOutcome.completed,
  }) {
    if (wait.finished) return;
    wait.finished = true;
    wait.maxTimer?.cancel();
    wait.quietTimer?.cancel();
    wait.maxTimer = null;
    wait.quietTimer = null;
    if (identical(_activeWait, wait)) _activeWait = null;
    if (!wait.completer.isCompleted) wait.completer.complete(outcome);
  }

  /// 认证通过的入站报文唤醒当前等待方（调用点必须在 MAC 验证之后）。
  void _notifyDiscoveryResponse(
    LanDiscoveryMessage message,
    String sourceHost,
  ) {
    final wait = _activeWait;
    if (wait == null || wait.finished) return;
    if (!_running || _hidden || _isCellularNow) {
      _cancelActiveWait();
      return;
    }
    if (wait.broadcast) {
      wait.quietTimer?.cancel();
      final quiet = wait.quietWindow;
      if (quiet <= Duration.zero) {
        _finishWait(wait);
        return;
      }
      wait.quietTimer = Timer(quiet, () => _finishWait(wait));
      return;
    }
    final matched = _matchUnicastTarget(
      wait.targets,
      message,
      sourceHost,
      wait.responded,
    );
    if (matched.isEmpty) return;
    wait.responded.addAll(matched);
    if (wait.responded.length >= wait.targets.length) {
      _finishWait(wait);
    }
  }

  Set<int> _matchUnicastTarget(
    List<LanUnicastTarget> targets,
    LanDiscoveryMessage message,
    String sourceHost,
    Set<int> alreadyResponded,
  ) {
    final byDevice = <int>{};
    for (var i = 0; i < targets.length; i++) {
      final target = targets[i];
      if (target.deviceId.isNotEmpty && target.deviceId == message.deviceId) {
        byDevice.add(i);
      }
    }
    if (byDevice.isNotEmpty) return byDevice;
    // 来源 host 只用于没有 deviceId 的手动 / 测试目标；一次响应最多标记
    // 一个同 host 目标，不能把多端口目标一次性标成已应答。
    final source = normalizePeerHost(sourceHost);
    for (var i = 0; i < targets.length; i++) {
      if (alreadyResponded.contains(i)) continue;
      final target = targets[i];
      if (target.deviceId.isNotEmpty) continue;
      if (normalizePeerHost(target.host) == source) return {i};
    }
    return const {};
  }

  void _scheduleBurst() {
    _cancelBurst();
    final nonce = _newNonce();
    // 同一 burst 的 3 次发送复用同一份字节与 nonce：对端按
    // `(deviceId, nonce)` 去重，广播 + 组播重复到达只产生一次 sighting。
    final packet = _buildPacket(Msd1.typeAnnounce, nonce: nonce);
    for (final delay in burstDelaysMs) {
      _burstTimers.add(
        Timer(Duration(milliseconds: delay), () {
          if (!_running || _hidden || _isCellularNow) return;
          _sendAnnouncement(
            broadcast: true,
            countBroadcast: false,
            trackBroadcastAvailability: false,
            packet: packet,
          );
        }),
      );
    }
  }

  void _cancelBurst() {
    for (final timer in _burstTimers) {
      timer.cancel();
    }
    _burstTimers.clear();
  }

  /// 发一条公告：`broadcast` 时加 v4 广播 + v4/v6 组播，否则只单播。
  void _sendAnnouncement({
    String? nonce,
    bool broadcast = true,
    bool countBroadcast = false,
    bool trackBroadcastAvailability = true,
    Uint8List? packet,
    List<LanUnicastTarget>? targets,
  }) {
    final bytes = packet ?? _buildPacket(Msd1.typeAnnounce, nonce: nonce);
    if (bytes == null) return;
    if (broadcast) {
      _sendBroadcast(bytes, trackAvailability: trackBroadcastAvailability);
      if (countBroadcast) _broadcastCount++;
    }
    for (final target in targets ?? _unicastTargets()) {
      _sendTo(bytes, target.host, target.port);
    }
  }

  LanDiscoveryMessage? _buildMessage(int type, {String? nonce}) {
    final key = _key;
    if (key == null) return null;
    return LanDiscoveryMessage(
      type: type,
      deviceId: deviceId,
      name: runtime.deviceName(),
      httpPort: runtime.httpPort,
      probePort: advertisedProbePort,
      addresses: _ownAddresses,
      snapshotId: _snapshotIdProvider?.call() ?? '',
      journalHead: _journalHeadProvider?.call(),
      categories:
          _categoriesProvider?.call() ??
          [for (final category in SyncCategory.values) category.name],
      nonce: nonce ?? _newNonce(),
      bootId: bootId,
    );
  }

  Uint8List? _buildPacket(int type, {String? nonce}) {
    final message = _buildMessage(type, nonce: nonce);
    final key = _key;
    if (message == null || key == null) return null;
    return Msd1.encode(message, key);
  }

  List<LanUnicastTarget> _unicastTargets({int? now}) {
    final at = now ?? _nowMs();
    _pruneExpiredPresence(at);
    return selectUnicastTargets(
      injected: probeTargets,
      manual: runtime.manualPeers?.call() ?? const <ManualPeer>[],
      knownPeers: runtime.knownPeers?.call() ?? const <LanPeerEndpoint>[],
      presence: _presence.values,
      fallbackProbePort: _udpPort,
      selfDeviceId: deviceId,
    );
  }

  /// v4 广播 + v4 组播 + v6 组播；失败只记「广播不可用」，单播照常。
  ///
  /// v4 除了主 wildcard socket，还从每个按接口 socket 各发一遍：多网卡 /
  /// 全隧道 VPN 下默认路由未必指向对端所在链路，任一接口成功即算发出；
  /// 接口 socket 全部不可用时仍保留主 socket。
  bool _sendBroadcast(Uint8List packet, {bool trackAvailability = true}) {
    var sent = false;
    final broadcast = InternetAddress('255.255.255.255');
    final multicast4 = InternetAddress(Msd1.ipv4MulticastHost);
    void sendV4(RawDatagramSocket socket) {
      for (final target in [broadcast, multicast4]) {
        try {
          if (socket.send(packet, target, _udpPort) > 0) sent = true;
        } catch (_) {
          // 广播 / 组播被系统策略拒绝（iOS entitlement / 网络策略）或该
          // 接口没有组播路由：其他接口与主 socket 继续尝试。
        }
      }
    }

    final v4 = _udp4;
    final v6 = _udp6;
    if (v4 != null) sendV4(v4);
    for (final entry in _interfaceSockets.values) {
      sendV4(entry.socket);
    }
    if (v6 != null) {
      try {
        if (v6.send(packet, InternetAddress(Msd1.ipv6MulticastHost), _udpPort) >
            0) {
          sent = true;
        }
      } catch (_) {
        // 无 v6 组播接口（errno 99 等）：v4 路径照常。
      }
    }
    if (trackAvailability) _broadcastUnavailable = !sent;
    return sent;
  }

  bool _sendTo(Uint8List packet, String host, int port) {
    final address = InternetAddress.tryParse(normalizePeerHost(host));
    if (address == null || port <= 0) return false;
    final sockets = address.type == InternetAddressType.IPv6
        ? [_udp6, _udp4]
        : [_udp4, _udp6];
    for (final socket in sockets) {
      if (socket == null) continue;
      try {
        if (socket.send(packet, address, port) > 0) return true;
      } catch (_) {
        // 换另一族再试；族不匹配时换过去也只会失败。
      }
    }
    return false;
  }

  Future<void> _bindSockets(int v4Port, int v6Port) async {
    // 新 socket 需要重新按接口加入组播；旧记账立即失效。
    _ipv4MulticastJoins.reset();
    _ipv6MulticastJoins.reset();
    _udp4 = await _bindFamily(InternetAddress.anyIPv4, v4Port);
    _udp6 = await _bindFamily(InternetAddress.anyIPv6, v6Port);
    _syncRuntimeProbePort();
    final v4 = _udp4;
    final v6 = _udp6;
    if (v4 != null) {
      _sub4 = v4.listen(
        (event) => _onDatagram(v4, event),
        onError: (Object _) {},
      );
    }
    if (v6 != null) {
      _sub6 = v6.listen(
        (event) => _onDatagram(v6, event),
        onError: (Object _) {},
      );
    }
  }

  Future<RawDatagramSocket?> _bindFamily(
    InternetAddress address,
    int preferredPort,
  ) async {
    final ports = preferredPort > 0 ? [preferredPort, 0] : [0];
    for (final port in ports) {
      try {
        final socket = await _udpBinder(address, port);
        try {
          if (address.type == InternetAddressType.IPv4) {
            socket.broadcastEnabled = true;
            socket.multicastHops = 1;
            socket.joinMulticast(InternetAddress(Msd1.ipv4MulticastHost));
          } else {
            socket.joinMulticast(InternetAddress(Msd1.ipv6MulticastHost));
            socket.multicastHops = 1;
          }
        } catch (e) {
          // iOS 缺 multicast entitlement / 系统策略拦截：该能力不可用，
          // 单播与 HTTP 照常。
          _logger.warning('UDP ${address.address}:$port 组播能力启用失败', e);
        }
        return socket;
      } on SocketException catch (e) {
        final fallback = port == preferredPort && preferredPort > 0;
        _logger.warning(
          'UDP 绑定 ${address.address}:$port 失败'
          '（errno=${e.osError?.errorCode}）'
          '${fallback ? '，改绑系统分配端口' : '，该族发现不可用'}',
        );
      } catch (e) {
        _logger.warning('UDP 绑定 ${address.address}:$port 失败', e);
      }
    }
    return null;
  }

  /// 重绑主 socket；并发调用排队执行，避免两次 `_bindSockets` 交错覆盖
  /// `_udp4/_udp6` 并泄漏旧订阅。
  ///
  /// [generation] 是发起重绑时的 discover 代次（缺省 = 当前代次）：
  /// 重绑只取消在它之前发起的等待，之后新发起的轮次不受影响。
  Future<void> _rebindUdp({int? generation}) {
    final rebindGeneration = generation ?? _discoverCallGeneration;
    final next = _udpRebindTail.then((_) => _rebindUdpNow(rebindGeneration));
    _udpRebindTail = next.catchError((Object e) {
      _logger.warning('UDP 主 socket 重绑失败（保留现有发现能力）', e);
    });
    return _udpRebindTail;
  }

  Future<void> _rebindUdpNow(int generation) async {
    if (!_running) return;
    _udpEpoch++;
    _cancelActiveWaitBeforeRebind(generation);
    final v4Port = _udp4?.port ?? 0;
    final v6Port = _udp6?.port ?? 0;
    await _closeMainSockets();
    if (!_running) return;
    await _bindSockets(
      v4Port > 0 ? v4Port : _udpPort,
      v6Port > 0 ? v6Port : _udpPort,
    );
    if (!_running) {
      // stop 在 bind 期间到达：不要留下 main socket 的订阅。
      await _closeMainSockets();
      return;
    }
    // Wi-Fi 重连可能 IP 不变但旧接口 socket 已死：主 socket 重绑后一并重建。
    await _syncInterfaceSockets(rebuild: true);
    if (!_running) return;
    await _joinIpv4Interfaces();
    await _joinIpv6Interfaces();
  }

  Future<void> _closeMainSockets() async {
    await _sub4?.cancel();
    _sub4 = null;
    await _sub6?.cancel();
    _sub6 = null;
    _udp4?.close();
    _udp4 = null;
    _udp6?.close();
    _udp6 = null;
    _syncRuntimeProbePort();
  }

  /// 对外探测端口只有一格（协议限制）：绑定 / 关闭后立即回填运行时，
  /// 配对服务不向发现层借闭包读端口。
  void _syncRuntimeProbePort() => runtime.bindProbePort(advertisedProbePort);

  /// 按 [_interfaceIpv4Addresses] 重建接口 socket；调用串行化，地址连续
  /// 变化时不会出现两次绑定交错。
  Future<void> _syncInterfaceSockets({bool rebuild = false}) {
    final next = _interfaceSyncTail.then((_) async {
      if (!_running) {
        await _closeInterfaceSockets();
        return;
      }
      if (rebuild) await _closeInterfaceSockets();
      await _reconcileInterfaceSockets();
    });
    _interfaceSyncTail = next.catchError((Object e) {
      _logger.warning('按接口 UDP socket 同步失败（降级为默认路由发现）', e);
    });
    return _interfaceSyncTail;
  }

  Future<void> _reconcileInterfaceSockets() async {
    if (!_running) return;
    // 用完整列表而不是公告用的 `_ownAddresses`（后者被 8 条上限截断）。
    final desired = _interfaceIpv4Addresses;
    for (final host in [
      for (final host in _interfaceSockets.keys)
        if (!desired.contains(host)) host,
    ]) {
      final entry = _interfaceSockets.remove(host);
      await entry?.close();
    }
    for (final host in desired) {
      if (_interfaceSockets.containsKey(host)) continue;
      await _bindInterfaceSocket(host);
    }
  }

  /// 为单个 IPv4 接口绑定临时端口 socket；失败只跳过该接口。
  Future<void> _bindInterfaceSocket(String host) async {
    final address = InternetAddress.tryParse(host);
    if (address == null || address.type != InternetAddressType.IPv4) return;
    final RawDatagramSocket socket;
    try {
      socket = await _udpBinder(address, 0);
    } on SocketException catch (e) {
      _logger.warning(
        '按接口 UDP 绑定 $host 失败（errno=${e.osError?.errorCode}），跳过该接口',
      );
      return;
    } catch (e) {
      _logger.warning('按接口 UDP 绑定 $host 失败，跳过该接口', e);
      return;
    }
    // 绑定期间可能已经 stop / 换网：不能再把 socket 挂进来。
    if (!_running) {
      socket.close();
      return;
    }
    try {
      socket.broadcastEnabled = true;
      socket.multicastHops = 1;
      // 不在这里 join 组播：本 socket 绑的是临时端口，join 只服务该端口，
      // 收不到发往主 socket 端口（标准 47825，绑定失败时为系统分配端口）的
      // 公告。那里的组播接收由主 socket 按接口 join。
    } catch (e) {
      // 广播设置失败不代表 socket 不可用：仍保留该接口，发送时继续尝试，
      // 单播回包不受影响。
      _logger.warning('接口 $host 广播设置失败（socket 保留）', e);
    }
    final subscription = socket.listen(
      (event) => _onDatagram(socket, event),
      onError: (Object _) {},
    );
    _interfaceSockets[host] = _InterfaceSocket(
      socket: socket,
      subscription: subscription,
    );
  }

  Future<void> _closeInterfaceSockets() async {
    final entries = _interfaceSockets.values.toList();
    _interfaceSockets.clear();
    for (final entry in entries) {
      try {
        await entry.close();
      } catch (e) {
        _logger.fine('关闭按接口 UDP socket 失败', e);
      }
    }
  }

  /// IPv4 组播接收：主 wildcard socket 按接口加入 `224.0.0.169`。
  ///
  /// 接口 socket 的临时端口只接收单播回包，不承担主 socket 实际端口
  /// （标准 47825，绑定失败时为系统分配端口）的组播接收。
  Future<void> _joinIpv4Interfaces() => _joinMulticastByInterface(
    socket: _udp4,
    currentSocket: () => _udp4,
    type: InternetAddressType.IPv4,
    groupHost: Msd1.ipv4MulticastHost,
    tracker: _ipv4MulticastJoins,
    label: 'IPv4',
  );

  /// IPv6 组播接收按接口加入：发送侧仍只走主 v6 socket 的系统默认路由
  /// （Dart 没有跨平台的 `IPV6_MULTICAST_IF`），失败只影响该接口接收。
  Future<void> _joinIpv6Interfaces() => _joinMulticastByInterface(
    socket: _udp6,
    currentSocket: () => _udp6,
    type: InternetAddressType.IPv6,
    groupHost: Msd1.ipv6MulticastHost,
    tracker: _ipv6MulticastJoins,
    label: 'IPv6',
  );

  /// 主 wildcard socket 按接口 join 组播。join 与归属都绑定 socket identity：
  /// 重绑后的旧调用不能把接口名写进新 socket 的记账。
  Future<void> _joinMulticastByInterface({
    required RawDatagramSocket? socket,
    required RawDatagramSocket? Function() currentSocket,
    required InternetAddressType type,
    required String groupHost,
    required _MulticastJoinTracker tracker,
    required String label,
  }) async {
    if (socket == null) {
      tracker.reset();
      return;
    }
    tracker.runs++;
    List<NetworkInterface> interfaces;
    try {
      interfaces = await NetworkInterface.list(
        includeLoopback: false,
        type: type,
      );
    } catch (e) {
      _logger.fine('枚举 $label 接口失败（组播接收仅走默认接口）', e);
      return;
    }
    if (!_running || !identical(currentSocket(), socket)) return;
    if (tracker.socket != null && !identical(tracker.socket, socket)) {
      tracker.reset();
    }
    tracker.socket = socket;
    // 没有该族可用地址的接口（tun / Hyper-V 虚拟网卡 / 只有 169.254 IPv4）
    // 不尝试：加组只会报 WSAEINVAL，且不影响默认接口接收。IPv6 的 link-local
    // 是 ff02 组播的正常承载，保留。接口消失或地址暂时不可用时退出「已加入」/
    // 「失败」记账，同名接口恢复后再 join。
    final usable = [
      for (final interface in interfaces)
        if (isUsableMulticastInterface(interface.addresses)) interface,
    ];
    final usableNames = {for (final interface in usable) interface.name};
    tracker.interfaces.removeWhere((name) => !usableNames.contains(name));
    tracker.failed.removeWhere((name) => !usableNames.contains(name));
    for (final interface in usable) {
      final name = interface.name;
      if (tracker.interfaces.contains(name)) continue;
      // 同一 socket 代际内失败过的接口不再重试（重绑 / 回前台会重置 tracker）。
      if (tracker.failed.contains(name)) continue;
      try {
        socket.joinMulticast(InternetAddress(groupHost), interface);
      } catch (e) {
        // 主 socket 绑定时已按「无指定接口」join 过一次，默认接口重复
        // join 会报 EADDRINUSE；这表示该接口已经收得到组播，按已加入记账。
        if (!isMulticastAlreadyJoinedError(
          e,
          operatingSystem: Platform.operatingSystem,
        )) {
          // 加组失败只影响该接口的组播接收，广播发送仍保留。逐接口失败
          // 不打日志：一轮结束后按失败集合聚合，避免多网卡机器刷屏。
          tracker.failed.add(name);
          continue;
        }
      }
      // join 期间可能已经重绑：旧 socket 的接口名不能写进新记账。
      if (!_running || !identical(currentSocket(), socket)) return;
      if (!identical(tracker.socket, socket)) return;
      tracker.interfaces.add(name);
    }
    if (!_running || !identical(currentSocket(), socket)) return;
    _logJoinFailures(tracker, label: label, total: usable.length);
  }

  /// 只在失败集合变化时写一条 FINE；集合本身始终记录，供下次比较。
  void _logJoinFailures(
    _MulticastJoinTracker tracker, {
    required String label,
    required int total,
  }) {
    final previous = _loggedJoinFailures[label] ?? const <String>{};
    if (previous.length == tracker.failed.length &&
        previous.every(tracker.failed.contains)) {
      return;
    }
    _loggedJoinFailures[label] = Set<String>.of(tracker.failed);
    final line = multicastJoinFailureLog(
      previous,
      tracker.failed,
      label: label,
      total: total,
    );
    if (line != null) _logger.fine(line);
  }

  void _onDatagram(RawDatagramSocket socket, RawSocketEvent event) {
    if (!_running || event != RawSocketEvent.read) return;
    final datagram = socket.receive();
    if (datagram == null) return;
    final now = _nowMs();
    final source = normalizePeerHost(datagram.address.address);
    // MSP（配对发现）与 MSD（同步发现）是两套独立协议：MSP 没有 MAC，也不
    // 写 presence / 名册 / 调度器。先按 magic 分派，再各自限流。
    if (Msp1.looksLike(datagram.data)) {
      if (!_pairingRateLimiter.allow(source, now)) return;
      final pairing = Msp1.decode(datagram.data);
      if (pairing == null || pairing.deviceId == deviceId) return;
      if (!_pairingDatagrams.isClosed) {
        _pairingDatagrams.add(
          LanPairingDatagram(
            message: pairing,
            sourceHost: source,
            sourcePort: datagram.port,
            receivedAt: now,
          ),
        );
      }
      return;
    }
    // 顺序是安全边界：先限流，再验 MAC，最后才解析 JSON。
    if (!_rateLimiter.allow(source, now)) return;
    final key = _key;
    if (key == null) return;
    final message = Msd1.decode(datagram.data, key);
    if (message == null) return;
    if (message.deviceId == deviceId) return;
    if (!_nonces.accept(message.deviceId, message.nonce, now)) return;
    if (message.httpPort <= 0) return;

    final presence = LanPresence(
      deviceId: message.deviceId,
      name: message.name,
      host: source,
      httpPort: message.httpPort,
      // 接口 socket 的源端口是临时端口：优先用认证报文里的主 socket 端口。
      probePort: resolvePresenceProbePort(
        announced: message.probePort,
        source: datagram.port > 0 ? datagram.port : _udpPort,
      ),
      addresses: [
        for (final address in message.addresses)
          if (isRoutablePeerAddress(address)) normalizePeerHost(address),
      ],
      snapshotId: message.snapshotId,
      journalHead: message.journalHead,
      bootId: message.bootId,
      lastHeardAt: now,
      epoch: _networkEpoch,
    );
    _pruneExpiredPresence(now);
    _upsertPresence(presence);
    if (!_sightings.isClosed) _sightings.add(presence.toSighting());
    _notifyDiscoveryResponse(message, source);

    if (message.isAnnounce) {
      final ack = _buildPacket(Msd1.typeAck, nonce: message.nonce);
      if (ack != null) {
        try {
          socket.send(ack, datagram.address, datagram.port);
        } catch (_) {
          // 应答失败只让对端本轮多等一会儿，不影响本机。
        }
      }
    }
  }

  void _upsertPresence(LanPresence presence) {
    _presence[presence.deviceId] = presence;
    if (_presence.length <= maxPeers) return;
    // 淘汰最久没听到的对端（防伪造公告灌爆内存）。
    String? oldestId;
    var oldestAt = 1 << 62;
    for (final entry in _presence.entries) {
      if (entry.value.lastHeardAt < oldestAt) {
        oldestAt = entry.value.lastHeardAt;
        oldestId = entry.key;
      }
    }
    if (oldestId != null) _presence.remove(oldestId);
  }

  /// 枚举本机接口 / 注入地址并比较指纹；返回是否发生变化。
  Future<bool> _refreshNetwork({required bool force}) async {
    final now = _nowMs();
    final last = _lastInterfaceScanAt;
    if (!force &&
        last != null &&
        now - last < interfaceScanInterval.inMilliseconds) {
      return false;
    }
    _lastInterfaceScanAt = now;
    late final String fingerprint;
    late final List<String> addresses;
    late final List<String> interfaceIpv4Addresses;
    try {
      final provider = runtime.localAddresses;
      if (provider != null) {
        final raw = await provider();
        fingerprint = (raw.map(normalizePeerHost).toList()..sort()).join('|');
        addresses = _limitAddresses(raw);
        interfaceIpv4Addresses = _routableIpv4Addresses(raw);
      } else {
        final interfaces = await NetworkInterface.list(
          includeLoopback: false,
          type: InternetAddressType.any,
        );
        final parts = <String>[];
        final hosts = <String>[];
        for (final interface in interfaces) {
          for (final address in interface.addresses) {
            final host = normalizePeerHost(address.address);
            parts.add('${interface.name}|$host');
            if (isRoutablePeerAddress(host)) hosts.add(host);
          }
        }
        parts.sort();
        fingerprint = parts.join('|');
        addresses = _limitAddresses(hosts);
        interfaceIpv4Addresses = _routableIpv4Addresses(hosts);
      }
    } catch (e) {
      _logger.fine('枚举本机地址失败（公告将不带地址候选）', e);
      // 失败不占用 60s 节流窗口：下一轮再试，避免一次瞬时错误让地址候选
      // 空置一整分钟。
      _lastInterfaceScanAt = null;
      return false;
    }
    final firstScan = !_interfaceScanned;
    final changed = !firstScan && fingerprint != _interfaceFingerprint;
    _interfaceScanned = true;
    _interfaceFingerprint = fingerprint;
    _ownAddresses = addresses;
    // 接口 socket 不参与 `addrs` 的 8 条上限：IPv6 混排 / 接口多时也不能漏。
    _interfaceIpv4Addresses = interfaceIpv4Addresses;
    if (firstScan) {
      _networkEpoch = 1;
    } else if (changed) {
      _networkEpoch++;
      _logger.info('本机接口指纹变化，局域网发现进入第 $_networkEpoch 代');
    }
    return changed;
  }

  static List<String> _limitAddresses(Iterable<String> addresses) {
    final hosts = <String>[];
    for (final raw in addresses) {
      final host = normalizePeerHost(raw);
      if (!isRoutablePeerAddress(host)) continue;
      if (hosts.contains(host)) continue;
      hosts.add(host);
      if (hosts.length >= Msd1.maxAddresses) break;
    }
    return hosts;
  }

  /// 完整可路由 IPv4 接口列表（去重，不受公告 8 条上限约束）。
  static List<String> _routableIpv4Addresses(Iterable<String> addresses) {
    final hosts = <String>[];
    for (final raw in addresses) {
      final host = normalizePeerHost(raw);
      if (!isRoutablePeerAddress(host)) continue;
      final address = InternetAddress.tryParse(host);
      if (address == null || address.type != InternetAddressType.IPv4) continue;
      if (hosts.contains(host)) continue;
      hosts.add(host);
    }
    return hosts;
  }

  static String _newNonce() => _base64Url(_randomBytes(16));

  static Uint8List _randomBytes(int length) {
    final random = Random.secure();
    final bytes = Uint8List(length);
    for (var i = 0; i < length; i++) {
      bytes[i] = random.nextInt(256);
    }
    return bytes;
  }

  static String _base64Url(Uint8List bytes) =>
      base64UrlEncode(bytes).replaceAll('=', '');

  static Future<RawDatagramSocket> _bindDatagram(
    InternetAddress address,
    int port,
  ) => RawDatagramSocket.bind(address, port, reuseAddress: true);
}

/// 一轮发现等待：广播轮每个响应重置静默定时器，单播轮按已应答目标数判定。
class _DiscoveryWait {
  _DiscoveryWait({
    required this.broadcast,
    required this.targets,
    required this.quietWindow,
    required this.callGeneration,
    required this.udpEpoch,
  });

  final bool broadcast;
  final List<LanUnicastTarget> targets;
  final Duration quietWindow;
  final int callGeneration;
  final int udpEpoch;
  final Set<int> responded = {};
  final Completer<LanDiscoveryOutcome> completer =
      Completer<LanDiscoveryOutcome>();
  Timer? maxTimer;
  Timer? quietTimer;
  bool finished = false;
}

/// 一个按接口绑定的 IPv4 socket 及其事件订阅。
class _InterfaceSocket {
  _InterfaceSocket({required this.socket, required this.subscription});

  final RawDatagramSocket socket;
  final StreamSubscription<RawSocketEvent> subscription;

  Future<void> close() async {
    await subscription.cancel();
    socket.close();
  }
}

/// 主 socket 的按接口组播加入记账；socket 一变整份作废。
class _MulticastJoinTracker {
  RawDatagramSocket? socket;
  final Set<String> interfaces = {};

  /// 同一 socket 代际内加入失败的接口：不再重复尝试（[reset] 后允许重试）。
  final Set<String> failed = {};

  /// 进入 join 流程的次数（测试 / 诊断）。
  int runs = 0;

  /// 记账重置次数（测试 / 诊断）。
  int generation = 0;

  void reset() {
    generation++;
    socket = null;
    interfaces.clear();
    failed.clear();
  }
}

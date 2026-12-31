import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:molia/data/sync/sync_crypto.dart';
import 'package:molia/data/sync/transport/lan_discovery.dart';
import 'package:molia/domain/models/device_sync.dart';
import 'package:molia/utils/peer_address.dart';

import 'support/lan_runtime.dart';

/// `MSD/1` 协议层测试：编解码、认证、截断、去重与限流。
void main() {
  const passphrase = 'ABCD-EFGH-JKLM-NPQR-STUV-WXYZ-2345-6789';
  final codec = SyncCodec(iterations: 1000);
  final key = codec.discoveryKey(passphrase);

  LanDiscoveryMessage message({
    int type = Msd1.typeAnnounce,
    String deviceId = 'devA',
    String name = '设备A',
    List<String> addresses = const ['192.168.1.7'],
    int? journalHead = 12,
  }) => LanDiscoveryMessage(
    type: type,
    deviceId: deviceId,
    name: name,
    httpPort: 43210,
    probePort: 47825,
    addresses: addresses,
    snapshotId: 'snap-1',
    journalHead: journalHead,
    categories: const ['settings', 'history'],
    nonce: 'nonce-1',
    bootId: 'boot-1',
  );

  test('announce / ack round-trip：字段逐项还原', () {
    for (final type in [Msd1.typeAnnounce, Msd1.typeAck]) {
      final packet = Msd1.encode(message(type: type), key);
      final decoded = Msd1.decode(packet, key);
      expect(decoded, isNotNull);
      expect(decoded!.type, type);
      expect(decoded.deviceId, 'devA');
      expect(decoded.name, '设备A');
      expect(decoded.httpPort, 43210);
      expect(decoded.probePort, 47825);
      expect(decoded.addresses, ['192.168.1.7']);
      expect(decoded.snapshotId, 'snap-1');
      expect(decoded.journalHead, 12);
      expect(decoded.categories, ['settings', 'history']);
      expect(decoded.nonce, 'nonce-1');
      expect(decoded.bootId, 'boot-1');
      expect(decoded.isAnnounce, type == Msd1.typeAnnounce);
      expect(decoded.isAck, type == Msd1.typeAck);
    }
  });

  test('头部与 body 长度：magic / version / bodyLen 大端编码', () {
    final packet = Msd1.encode(message(), key);
    expect(utf8.decode(packet.sublist(0, 3)), 'MSD');
    expect(packet[3], Msd1.version);
    expect(packet[4], Msd1.typeAnnounce);
    final bodyLength =
        (packet[Msd1.bodyLengthOffset] << 8) |
        packet[Msd1.bodyLengthOffset + 1];
    expect(bodyLength, packet.length - Msd1.headerLength);
    expect(bodyLength, lessThanOrEqualTo(Msd1.maxBodyLength));
  });

  test('错误 MAC / 篡改 body / 错误版本 / 截断一律返回 null', () {
    final packet = Msd1.encode(message(), key);

    final badMac = Uint8List.fromList(packet);
    badMac[Msd1.macOffset] ^= 0xff;
    expect(Msd1.decode(badMac, key), isNull);

    final tampered = Uint8List.fromList(packet);
    tampered[tampered.length - 1] ^= 0x01;
    expect(Msd1.decode(tampered, key), isNull);

    final badVersion = Uint8List.fromList(packet);
    badVersion[3] = 2;
    expect(Msd1.decode(badVersion, key), isNull);

    final truncated = Uint8List.sublistView(packet, 0, packet.length - 3);
    expect(Msd1.decode(truncated, key), isNull);

    expect(Msd1.decode(Uint8List(0), key), isNull);
    expect(Msd1.decode(Uint8List(10), key), isNull);
  });

  test('不同口令派生不同 discoveryKey：对端解析失败', () {
    final otherKey = codec.discoveryKey(
      'ZZZZ-ZZZZ-ZZZZ-ZZZZ-ZZZZ-ZZZZ-ZZZZ-ZZZZ',
    );
    expect(otherKey, isNot(equals(key)));
    final packet = Msd1.encode(message(), key);
    expect(Msd1.decode(packet, otherKey), isNull);
    // 同一口令重复派生稳定（根密钥缓存 + 固定 info）。
    expect(codec.discoveryKey(passphrase), equals(key));
  });

  test('超长 body：name 截到 64 字、addrs 截到 8 条，整体 ≤1024B', () {
    final packet = Msd1.encode(
      message(
        name: '很长的设备名' * 40,
        addresses: [for (var i = 0; i < 40; i++) '10.0.0.$i'],
      ),
      key,
    );
    final bodyLength =
        (packet[Msd1.bodyLengthOffset] << 8) |
        packet[Msd1.bodyLengthOffset + 1];
    expect(bodyLength, lessThanOrEqualTo(Msd1.maxBodyLength));
    final decoded = Msd1.decode(packet, key)!;
    expect(decoded.name.runes.length, Msd1.maxNameRunes);
    expect(decoded.addresses, hasLength(Msd1.maxAddresses));
  });

  test('bodyLen 超上限 / 与包长不符：认证前就拒绝', () {
    final packet = Uint8List(Msd1.headerLength + 4);
    packet.setRange(0, 3, ascii.encode('MSD'));
    packet[3] = Msd1.version;
    packet[4] = Msd1.typeAnnounce;
    packet[Msd1.bodyLengthOffset] = 0x7f;
    packet[Msd1.bodyLengthOffset + 1] = 0xff;
    expect(Msd1.decode(packet, key), isNull);
  });

  test('旧 JSON 探测包静默丢弃：不识别、不抛错', () {
    final legacy = Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          'm': 'molia-sync.probe',
          'v': 1,
          'deviceId': 'devOld',
          'port': 1234,
        }),
      ),
    );
    expect(legacy.first, 0x7b);
    expect(Msd1.decode(legacy, key), isNull);
  });

  test('deviceId 超过 128 字符拒绝；128 字符可解析', () {
    final tooLong = Msd1.encode(
      message(deviceId: 'd' * (Msd1.maxDeviceIdLength + 1)),
      key,
    );
    expect(Msd1.decode(tooLong, key), isNull);

    final atLimit = Msd1.encode(
      message(deviceId: 'd' * Msd1.maxDeviceIdLength),
      key,
    );
    expect(Msd1.decode(atLimit, key)?.deviceId.length, Msd1.maxDeviceIdLength);
  });

  test('nonce 去重：同一 (deviceId, nonce) 30 秒内只接受一次', () {
    final cache = DiscoveryNonceCache();
    expect(cache.accept('devA', 'n1', 1000), isTrue);
    expect(cache.accept('devA', 'n1', 2000), isFalse);
    // 不同来源的相同 nonce 互不影响。
    expect(cache.accept('devB', 'n1', 2000), isTrue);
    // 30 秒窗口过后重新接受。
    expect(cache.accept('devA', 'n1', 32000), isTrue);
  });

  test('入站限流：每来源 20 包/10s、全局 100 包/10s', () {
    final limiter = DiscoveryRateLimiter();
    for (var i = 0; i < 20; i++) {
      expect(limiter.allow('10.0.0.1', 1000 + i), isTrue);
    }
    expect(limiter.allow('10.0.0.1', 1030), isFalse, reason: '单来源到上限');
    expect(limiter.allow('10.0.0.2', 1030), isTrue, reason: '限流按来源独立');

    // 10 秒后窗口滑动，旧计数清掉。
    expect(limiter.allow('10.0.0.1', 12000), isTrue);

    final global = DiscoveryRateLimiter();
    for (var i = 0; i < 100; i++) {
      expect(global.allow('10.0.1.${i % 40}', 1000 + i), isTrue);
    }
    expect(global.allow('10.0.2.1', 1200), isFalse, reason: '全局到上限');
  });

  test('来源表有界：大量不同来源不会超过上限，淘汰最久未活动者', () {
    final limiter = DiscoveryRateLimiter(
      perSourceLimit: 100,
      globalLimit: 100000,
    );
    for (var i = 0; i < 500; i++) {
      expect(limiter.allow('source-$i', 1000 + i), isTrue);
    }
    expect(limiter.sourceCount, limiter.maxSources);
    // 最早的来源已被淘汰，再出现时按新来源正常放行。
    expect(limiter.allow('source-0', 2000), isTrue);
    expect(limiter.sourceCount, limiter.maxSources);
  });

  test('组播接口可用性：按地址族判定（IPv6 link-local 可用）', () {
    List<InternetAddress> addresses(List<String> values) => [
      for (final value in values) InternetAddress(value),
    ];

    // 两族的差异：IPv4 组播要有真实网段，169.254/16 跳过；IPv6 组播是
    // link-local scope，fe80::/10 正是它的正常承载，不能按「可路由」排除。
    expect(isUsableMulticastInterface(addresses(['fe80::1'])), isTrue);
    expect(isUsableMulticastInterface(addresses(['169.254.10.2'])), isFalse);
    // 169.254 与公网 / 私网混排：值得尝试。
    expect(
      isUsableMulticastInterface(addresses(['169.254.10.2', '192.168.1.9'])),
      isTrue,
    );
    // IPv6 link-local + global 混排：可用。
    expect(
      isUsableMulticastInterface(addresses(['fe80::1', '2001:db8::2'])),
      isTrue,
    );
    // loopback / 空地址表：跳过（Hyper-V 虚拟网卡常见）。
    expect(isUsableMulticastInterface(addresses(['127.0.0.1'])), isFalse);
    expect(isUsableMulticastInterface(addresses(['::1'])), isFalse);
    expect(isUsableMulticastInterface(const []), isFalse);
  });

  test('组播加组失败聚合日志：集合未变不打', () {
    expect(multicastJoinFailureLog(const {'tun0'}, const {'tun0'}), isNull);

    final line = multicastJoinFailureLog(
      const {},
      const {'tun0', 'vEthernet (Default Switch)'},
      label: 'IPv4',
      total: 4,
    );
    expect(line, isNotNull);
    expect(line, contains('2/4 个接口未加入'));
    expect(line, contains('tun0'));
    expect(line, contains('vEthernet (Default Switch)'));
    expect(line, contains('默认接口仍可用'));

    // 全部恢复：不提示；之后再出现同样失败属于新的状态切换。
    expect(multicastJoinFailureLog(const {'tun0'}, const {}), isNull);
    expect(multicastJoinFailureLog(const {}, const {'tun0'}), isNotNull);
  });

  test('单播目标选择：旧 knownPeers 不挤掉近期 presence，按新鲜度排序', () {
    final known = [
      for (var i = 0; i < 8; i++)
        LanPeerEndpoint(
          deviceId: 'old-$i',
          host: '10.1.0.${i + 1}',
          httpPort: 43210,
          probePort: 47825,
          verifiedAt: 100 + i,
        ),
    ];
    final recentPresence = [
      _presence(deviceId: 'recent-1', host: '10.2.0.1', lastHeardAt: 500),
      _presence(deviceId: 'recent-2', host: '10.2.0.2', lastHeardAt: 900),
    ];
    final targets = selectUnicastTargets(
      injected: const [],
      manual: const [],
      knownPeers: known,
      presence: recentPresence,
      fallbackProbePort: 47825,
      selfDeviceId: 'self',
    );
    expect(targets, hasLength(LanDiscovery.maxUnicastTargets));
    expect(targets[0].deviceId, 'recent-2');
    expect(targets[1].deviceId, 'recent-1');
    // 最旧的 known 端点（verifiedAt 最低）被挤出 8 个名额。
    expect(targets.map((t) => t.deviceId), isNot(contains('old-0')));
    expect(targets.map((t) => t.deviceId), contains('old-7'));
  });

  test('单播目标选择：近期 presence 新地址替换同 deviceId 的旧手动地址', () {
    final targets = selectUnicastTargets(
      injected: const [],
      manual: const [
        ManualPeer(host: '10.0.0.9', probePort: 47825, deviceId: 'x'),
        ManualPeer(host: '10.0.0.8', probePort: 47825, deviceId: 'y'),
      ],
      knownPeers: const [],
      presence: [
        _presence(deviceId: 'x', host: '10.0.0.20', lastHeardAt: 1000),
      ],
      fallbackProbePort: 47825,
      selfDeviceId: 'self',
    );
    expect(targets, hasLength(2));
    expect(
      targets.firstWhere((t) => t.deviceId == 'x').host,
      '10.0.0.20',
      reason: '同一 deviceId 保留更新的 presence 端点，不被旧手动地址占位',
    );
    expect(targets.map((t) => t.host), isNot(contains('10.0.0.9')));
    expect(targets.first.host, '10.0.0.8', reason: '没有更新同设备端点的手动目标仍保持显式优先顺序');
  });

  test('单播目标选择：显式目标优先、去重 deviceId / host:port、上限 8', () {
    final targets = selectUnicastTargets(
      injected: const [
        (host: '10.0.0.1', port: 47825),
        (host: '[10.0.0.1]', port: 47825),
      ],
      manual: const [
        ManualPeer(host: '10.0.0.1', probePort: 47825),
        ManualPeer(host: '10.0.0.2', probePort: 47826, deviceId: 'manual-a'),
        ManualPeer(host: '10.0.0.3', probePort: 47827, deviceId: 'manual-b'),
      ],
      knownPeers: [
        const LanPeerEndpoint(
          deviceId: 'known-a',
          host: '10.3.0.1',
          httpPort: 43210,
          probePort: 47828,
          verifiedAt: 800,
        ),
        const LanPeerEndpoint(
          deviceId: 'known-a',
          host: '10.3.0.2',
          httpPort: 43210,
          probePort: 47829,
          verifiedAt: 400,
        ),
        for (var i = 0; i < 6; i++)
          LanPeerEndpoint(
            deviceId: 'known-$i',
            host: '10.4.0.${i + 1}',
            httpPort: 43210,
            probePort: 47825,
            verifiedAt: 600 + i,
          ),
      ],
      presence: [
        _presence(deviceId: 'known-a', host: '10.5.0.1', lastHeardAt: 1000),
        _presence(deviceId: 'presence-b', host: '10.5.0.2', lastHeardAt: 950),
      ],
      fallbackProbePort: 47825,
      selfDeviceId: 'self',
    );
    expect(targets, hasLength(LanDiscovery.maxUnicastTargets));
    expect(targets.take(3).map((t) => '${t.host}:${t.port}'), [
      '10.0.0.1:47825',
      '10.0.0.2:47826',
      '10.0.0.3:47827',
    ], reason: '注入目标与手动地址优先保留，重复 host:port 去重');
    expect(
      targets.where((t) => t.deviceId == 'known-a'),
      hasLength(1),
      reason: '同一 deviceId 只保留一条',
    );
    expect(
      targets.firstWhere((t) => t.deviceId == 'known-a').host,
      '10.5.0.1',
      reason: '同一 deviceId 下更新的 presence 胜过旧 known 端点',
    );
    expect(targets.map((t) => t.deviceId), contains('presence-b'));
    expect(
      targets.map((t) => t.deviceId),
      isNot(contains('known-0')),
      reason: '超过 8 个名额时淘汰较旧 known 端点',
    );
  });

  test('presence TTL：过期条目从视图与候选判定中排除', () async {
    var now = 1000000;
    final network = _FakeUdpNetwork();
    final discovery = _discoveryFor(
      passphrase: passphrase,
      key: key,
      network: network,
      nowMs: () => now,
      candidateWindow: const Duration(milliseconds: 5),
      fullWindow: const Duration(milliseconds: 5),
      quietWindow: const Duration(milliseconds: 5),
    );
    addTearDown(discovery.stop);
    await discovery.start();

    network.sockets.first.emit(
      Datagram(
        _packetFor(
          key: key,
          deviceId: 'devOld',
          nonce: 'ttl-1',
          type: Msd1.typeAnnounce,
        ),
        InternetAddress('192.168.1.20'),
        47825,
      ),
    );
    expect(discovery.presence.map((p) => p.deviceId), ['devOld']);

    network.sockets.first.sent.clear();
    await discovery.discover(force: false);
    expect(discovery.broadcastCount, 0, reason: '新鲜 presence 算候选，单播即可');
    expect(
      network.sockets.first.sent.any(
        (send) => send.address.address == '192.168.1.20',
      ),
      isTrue,
    );

    now += LanDiscovery.presenceTtl.inMilliseconds - 1;
    expect(discovery.presence, hasLength(1));
    now += 1;
    expect(discovery.presence, isEmpty, reason: 'TTL 到期即从视图移除');

    network.sockets.first.sent.clear();
    await discovery.discover(force: false);
    expect(discovery.broadcastCount, 1, reason: '过期 presence 不再阻止广播回退');
    expect(
      network.sockets.first.sent.any(
        (send) => send.address.address == '192.168.1.20',
      ),
      isFalse,
      reason: '过期目标不再占用单播名额',
    );
  });

  test('单播轮全部预期目标应答后立即返回（deviceId 与 host 匹配）', () async {
    final network = _FakeUdpNetwork();
    final respondedHosts = <String>{};
    network.onSend = (socket, data, target, port) {
      final host = target.address;
      if (host != '192.168.1.30' && host != '192.168.1.31') return;
      if (!respondedHosts.add(host)) return;
      scheduleMicrotask(() {
        if (host == '192.168.1.30') {
          // 已知 deviceId 目标：来源 host 与目标不同，仍按 deviceId 匹配。
          socket.emit(
            Datagram(
              _packetFor(key: key, deviceId: 'devKnown', nonce: 'early-known'),
              InternetAddress('192.168.9.9'),
              47825,
            ),
          );
        } else {
          // 未知 / 测试 host 目标：按来源 host 匹配。
          socket.emit(
            Datagram(
              _packetFor(key: key, deviceId: 'devHost', nonce: 'early-host'),
              InternetAddress('192.168.1.31'),
              47825,
            ),
          );
        }
      });
    };
    final discovery = _discoveryFor(
      passphrase: passphrase,
      key: key,
      network: network,
      knownPeers: () => const [
        LanPeerEndpoint(
          deviceId: 'devKnown',
          host: '192.168.1.30',
          httpPort: 43210,
          probePort: 47825,
          verifiedAt: 1000,
        ),
      ],
      probeTargets: () => const [(host: '192.168.1.31', port: 47825)],
      candidateWindow: const Duration(seconds: 5),
      fullWindow: const Duration(seconds: 5),
    );
    addTearDown(discovery.stop);
    await discovery.start();

    final watch = Stopwatch()..start();
    await discovery.discover(force: false).timeout(const Duration(seconds: 1));
    watch.stop();
    expect(watch.elapsedMilliseconds, lessThan(1000), reason: '不等满 5s 窗口');
    expect(discovery.broadcastCount, 0);
    expect(
      network.sockets.first.sent.map((s) => s.address.address),
      containsAll(['192.168.1.30', '192.168.1.31']),
    );

    // 两个目标都必须应答才凑齐：只应答一个时另一目标仍需等待。
    final secondPacket = _packetFor(
      key: key,
      deviceId: 'devHostOnly',
      nonce: 'early-range',
    );
    network.sockets.first.emit(
      Datagram(secondPacket, InternetAddress('192.168.1.31'), 47825),
    );
    expect(discovery.presence.map((p) => p.deviceId), contains('devHostOnly'));
  });

  test('单播轮部分应答：未齐时等满 candidateWindow', () async {
    final network = _FakeUdpNetwork();
    var responded = false;
    network.onSend = (socket, data, target, port) {
      if (responded || target.address != '192.168.1.40') return;
      responded = true;
      scheduleMicrotask(() {
        socket.emit(
          Datagram(
            _packetFor(key: key, deviceId: 'dev40', nonce: 'partial-1'),
            InternetAddress('192.168.1.40'),
            47825,
          ),
        );
      });
    };
    final discovery = _discoveryFor(
      passphrase: passphrase,
      key: key,
      network: network,
      probeTargets: () => const [
        (host: '192.168.1.40', port: 47825),
        (host: '192.168.1.41', port: 47825),
      ],
      candidateWindow: const Duration(milliseconds: 120),
      fullWindow: const Duration(seconds: 5),
    );
    addTearDown(discovery.stop);
    await discovery.start();

    final watch = Stopwatch()..start();
    await discovery.discover(force: false).timeout(const Duration(seconds: 1));
    watch.stop();
    expect(
      watch.elapsedMilliseconds,
      greaterThanOrEqualTo(80),
      reason: '有一个目标没应答，需等满窗口',
    );
    expect(discovery.presence.map((p) => p.deviceId), contains('dev40'));
  });

  test('假 MAC 响应不唤醒单播等待（先验 MAC 再匹配）', () async {
    final network = _FakeUdpNetwork();
    var sentBad = false;
    network.onSend = (socket, data, target, port) {
      if (sentBad || target.address != '192.168.1.51') return;
      sentBad = true;
      final bad = Uint8List.fromList(
        _packetFor(key: key, deviceId: 'devBad', nonce: 'bad-mac'),
      );
      bad[Msd1.macOffset] ^= 0xff;
      scheduleMicrotask(() {
        socket.emit(Datagram(bad, InternetAddress('192.168.1.51'), 47825));
      });
    };
    final discovery = _discoveryFor(
      passphrase: passphrase,
      key: key,
      network: network,
      probeTargets: () => const [(host: '192.168.1.51', port: 47825)],
      candidateWindow: const Duration(milliseconds: 100),
      fullWindow: const Duration(seconds: 5),
    );
    addTearDown(discovery.stop);
    await discovery.start();

    final watch = Stopwatch()..start();
    await discovery.discover(force: false).timeout(const Duration(seconds: 1));
    watch.stop();
    expect(watch.elapsedMilliseconds, greaterThanOrEqualTo(70));
    expect(discovery.presence, isEmpty);
  });

  test('广播轮首个认证响应后等静默窗口提前返回', () async {
    final network = _FakeUdpNetwork();
    var responded = false;
    network.onSend = (socket, data, target, port) {
      if (responded) return;
      responded = true;
      scheduleMicrotask(() {
        socket.emit(
          Datagram(
            _packetFor(
              key: key,
              deviceId: 'devBroadcast',
              nonce: 'bcast-1',
              type: Msd1.typeAck,
            ),
            InternetAddress('192.168.1.60'),
            47825,
          ),
        );
      });
    };
    final discovery = _discoveryFor(
      passphrase: passphrase,
      key: key,
      network: network,
      fullWindow: const Duration(seconds: 5),
      quietWindow: const Duration(milliseconds: 80),
    );
    addTearDown(discovery.stop);
    await discovery.start();

    final watch = Stopwatch()..start();
    await discovery.discover(force: true).timeout(const Duration(seconds: 1));
    watch.stop();
    expect(discovery.broadcastCount, 1);
    expect(watch.elapsedMilliseconds, lessThan(1000), reason: '首响应后不等满 5s');
    expect(discovery.presence.map((p) => p.deviceId), contains('devBroadcast'));
  });

  test('广播轮每收到响应重置静默窗口（最后一个响应后静默才返回）', () async {
    final network = _FakeUdpNetwork();
    var sentFirst = false;
    var secondEmittedAt = -1;
    final secondSent = Completer<void>();
    final discovery = _discoveryFor(
      passphrase: passphrase,
      key: key,
      network: network,
      fullWindow: const Duration(seconds: 5),
      quietWindow: const Duration(milliseconds: 240),
    );
    addTearDown(discovery.stop);
    await discovery.start();

    final watch = Stopwatch()..start();
    network.onSend = (socket, data, target, port) {
      if (sentFirst) return;
      sentFirst = true;
      scheduleMicrotask(() {
        socket.emit(
          Datagram(
            _packetFor(
              key: key,
              deviceId: 'devFirst',
              nonce: 'renew-1',
              type: Msd1.typeAck,
            ),
            InternetAddress('192.168.1.61'),
            47825,
          ),
        );
        Timer(const Duration(milliseconds: 120), () {
          secondEmittedAt = watch.elapsedMilliseconds;
          socket.emit(
            Datagram(
              _packetFor(
                key: key,
                deviceId: 'devSecond',
                nonce: 'renew-2',
                type: Msd1.typeAck,
              ),
              InternetAddress('192.168.1.62'),
              47825,
            ),
          );
          if (!secondSent.isCompleted) secondSent.complete();
        });
      });
    };
    await discovery.discover(force: true).timeout(const Duration(seconds: 2));
    watch.stop();
    await secondSent.future.timeout(const Duration(seconds: 1));
    expect(secondEmittedAt, greaterThanOrEqualTo(0));
    expect(
      watch.elapsedMilliseconds - secondEmittedAt,
      greaterThanOrEqualTo(180),
      reason: '等待应在第二个响应后的 quietWindow（240ms）才结束',
    );
    expect(watch.elapsedMilliseconds, lessThan(1500));
    expect(
      discovery.presence.map((p) => p.deviceId),
      containsAll(['devFirst', 'devSecond']),
    );
  });

  test('广播轮零响应等满 fullWindow', () async {
    final network = _FakeUdpNetwork();
    final discovery = _discoveryFor(
      passphrase: passphrase,
      key: key,
      network: network,
      fullWindow: const Duration(milliseconds: 100),
      quietWindow: const Duration(milliseconds: 80),
    );
    addTearDown(discovery.stop);
    await discovery.start();

    final watch = Stopwatch()..start();
    await discovery.discover(force: true).timeout(const Duration(seconds: 1));
    watch.stop();
    expect(discovery.broadcastCount, 1);
    expect(watch.elapsedMilliseconds, greaterThanOrEqualTo(70));
    expect(discovery.presence, isEmpty);
  });

  test('rediscover 首响应后提前返回且不超过 supplementaryWindow', () async {
    final network = _FakeUdpNetwork();
    var responded = false;
    network.onSend = (socket, data, target, port) {
      if (responded) return;
      responded = true;
      scheduleMicrotask(() {
        socket.emit(
          Datagram(
            _packetFor(
              key: key,
              deviceId: 'devSupp',
              nonce: 'supp-1',
              type: Msd1.typeAck,
            ),
            InternetAddress('192.168.1.70'),
            47825,
          ),
        );
      });
    };
    final discovery = _discoveryFor(
      passphrase: passphrase,
      key: key,
      network: network,
      supplementaryWindow: const Duration(seconds: 5),
      quietWindow: const Duration(milliseconds: 60),
    );
    addTearDown(discovery.stop);
    await discovery.start();

    final watch = Stopwatch()..start();
    await discovery.rediscover().timeout(const Duration(seconds: 1));
    watch.stop();
    expect(watch.elapsedMilliseconds, lessThan(1000));
    expect(discovery.broadcastCount, 1);
  });

  test('stop / 退后台 / 蜂窝 / 换网立即结束等待，不挂起', () async {
    for (final mode in ['stop', 'hidden', 'cellular', 'network']) {
      var cellular = false;
      final network = _FakeUdpNetwork();
      final sent = Completer<void>();
      network.onSend = (socket, data, target, port) {
        if (!sent.isCompleted) sent.complete();
      };
      final discovery = _discoveryFor(
        passphrase: passphrase,
        key: key,
        network: network,
        probeTargets: () => const [(host: '192.168.1.80', port: 47825)],
        candidateWindow: const Duration(seconds: 5),
        fullWindow: const Duration(seconds: 5),
        isCellular: () => cellular,
      );
      await discovery.start();
      final running = discovery.discover(force: false);
      await sent.future.timeout(const Duration(seconds: 2));
      final watch = Stopwatch()..start();
      switch (mode) {
        case 'stop':
          await discovery.stop();
        case 'hidden':
          discovery.onAppHidden();
          await discovery.stop();
        case 'cellular':
          cellular = true;
          await discovery.onNetworkChanged();
        case 'network':
          await discovery.onNetworkChanged();
      }
      final outcome = await running.timeout(const Duration(seconds: 1));
      watch.stop();
      expect(outcome, LanDiscoveryOutcome.cancelled, reason: '$mode 必须取消等待');
      expect(watch.elapsedMilliseconds, lessThan(1000), reason: '$mode 必须取消等待');
      if (mode != 'stop') await discovery.stop();
    }
  });

  test('discover 并发调用：新轮取代旧轮，旧等待立即完成', () async {
    final network = _FakeUdpNetwork();
    final sent = Completer<void>();
    network.onSend = (socket, data, target, port) {
      if (!sent.isCompleted) sent.complete();
    };
    final discovery = _discoveryFor(
      passphrase: passphrase,
      key: key,
      network: network,
      probeTargets: () => const [(host: '192.168.1.81', port: 47825)],
      candidateWindow: const Duration(seconds: 5),
      fullWindow: const Duration(seconds: 5),
    );
    addTearDown(discovery.stop);
    await discovery.start();

    final first = discovery.discover(force: false);
    await sent.future.timeout(const Duration(seconds: 2));
    final watch = Stopwatch()..start();
    final second = discovery.discover(force: false);
    expect(
      await first.timeout(const Duration(seconds: 1)),
      LanDiscoveryOutcome.cancelled,
    );
    watch.stop();
    expect(watch.elapsedMilliseconds, lessThan(1000));
    discovery.onAppHidden();
    expect(
      await second.timeout(const Duration(seconds: 1)),
      LanDiscoveryOutcome.cancelled,
    );
  });

  test('发现结果区分完成 / 跳过 / 取消：并发 discover 与退后台返回 cancelled', () async {
    final network = _FakeUdpNetwork();
    final sent = Completer<void>();
    network.onSend = (socket, data, target, port) {
      if (!sent.isCompleted) sent.complete();
    };
    final discovery = _discoveryFor(
      passphrase: passphrase,
      key: key,
      network: network,
      probeTargets: () => const [(host: '192.168.1.82', port: 47825)],
      candidateWindow: const Duration(seconds: 5),
      fullWindow: const Duration(seconds: 5),
    );
    addTearDown(discovery.stop);
    await discovery.start();

    final first = discovery.discover(force: false);
    await sent.future.timeout(const Duration(seconds: 2));
    final second = discovery.discover(force: false);
    expect(
      await first.timeout(const Duration(seconds: 1)),
      LanDiscoveryOutcome.cancelled,
      reason: '并发 discover 以后发起一轮为准，旧轮取消',
    );
    discovery.onAppHidden();
    expect(
      await second.timeout(const Duration(seconds: 1)),
      LanDiscoveryOutcome.cancelled,
      reason: '退后台取消在途等待',
    );
    expect(
      await discovery.discover(force: false),
      LanDiscoveryOutcome.skipped,
      reason: '后台不再探测，是新调用被策略跳过而不是取消',
    );
  });

  test('rediscover 等待被取消时返回 cancelled', () async {
    final network = _FakeUdpNetwork();
    final sent = Completer<void>();
    network.onSend = (socket, data, target, port) {
      if (!sent.isCompleted) sent.complete();
    };
    final discovery = _discoveryFor(
      passphrase: passphrase,
      key: key,
      network: network,
      supplementaryWindow: const Duration(seconds: 5),
      quietWindow: const Duration(seconds: 5),
    );
    addTearDown(discovery.stop);
    await discovery.start();

    final round = discovery.rediscover();
    await sent.future.timeout(const Duration(seconds: 2));
    discovery.onAppHidden();
    expect(
      await round.timeout(const Duration(seconds: 1)),
      LanDiscoveryOutcome.cancelled,
    );
  });

  test('discover 等待在途 UDP 重绑完成后再发包', () async {
    final network = _FakeUdpNetwork();
    final discovery = _discoveryFor(
      passphrase: passphrase,
      key: key,
      network: network,
      probeTargets: () => const [(host: '192.168.1.210', port: 47825)],
      candidateWindow: const Duration(milliseconds: 120),
      fullWindow: const Duration(milliseconds: 120),
    );
    addTearDown(discovery.stop);
    await discovery.start();

    final bindEntered = Completer<void>();
    final releaseBind = Completer<void>();
    var blocked = false;
    network.onBind = (address, port) async {
      if (blocked || address.type != InternetAddressType.IPv6) return;
      blocked = true;
      bindEntered.complete();
      await releaseBind.future;
    };
    final rebind = discovery.onNetworkChanged();
    await bindEntered.future.timeout(const Duration(seconds: 2));
    final sentBefore = network.sockets.expand((socket) => socket.sent).length;

    final pending = discovery.discover(force: false);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    final sentWhileBlocked = network.sockets
        .expand((socket) => socket.sent)
        .length;
    expect(sentWhileBlocked, sentBefore, reason: '主 socket 重绑未完成前不能拿半绑定的端口发包');

    releaseBind.complete();
    await rebind;
    expect(
      await pending.timeout(const Duration(seconds: 1)),
      LanDiscoveryOutcome.completed,
    );
    expect(
      network.sockets
          .expand((socket) => socket.sent)
          .any((send) => send.address.address == '192.168.1.210'),
      isTrue,
    );
  });

  test('换网刷新期间的 discover 等刷新与重绑完成才发包，响应不丢', () async {
    final network = _FakeUdpNetwork();
    var blockRefresh = false;
    final refreshStarted = Completer<void>();
    final releaseRefresh = Completer<void>();
    Future<List<String>> localAddresses() async {
      if (blockRefresh) {
        blockRefresh = false;
        refreshStarted.complete();
        await releaseRefresh.future;
      }
      return const [];
    }

    final discovery = _discoveryFor(
      passphrase: passphrase,
      key: key,
      network: network,
      localAddresses: localAddresses,
      probeTargets: () => const [(host: '192.168.1.220', port: 47825)],
      candidateWindow: const Duration(seconds: 5),
      fullWindow: const Duration(seconds: 5),
    );
    addTearDown(discovery.stop);
    await discovery.start();

    blockRefresh = true;
    final networkFuture = discovery.onNetworkChanged();
    await refreshStarted.future.timeout(const Duration(seconds: 2));

    var released = false;
    var sentAfterRelease = false;
    final sent = Completer<void>();
    network.onSend = (socket, data, target, port) {
      if (target.address != '192.168.1.220') return;
      if (released) sentAfterRelease = true;
      if (!sent.isCompleted) sent.complete();
      scheduleMicrotask(() {
        socket.emit(
          Datagram(
            _packetFor(key: key, deviceId: 'dev220', nonce: 'after-rebind-1'),
            InternetAddress('192.168.1.220'),
            47825,
          ),
        );
      });
    };
    int targetSends() => network.sockets
        .expand((socket) => socket.sent)
        .where((send) => send.address.address == '192.168.1.220')
        .length;
    final before = targetSends();
    final watch = Stopwatch()..start();
    final newer = discovery.discover(force: false);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(targetSends(), before, reason: 'refresh 屏障未完成前不能在旧 socket 上发包');

    // 放行换网刷新：先完成重绑，再发包；重绑后发出的公告能收到响应并提前结束。
    released = true;
    releaseRefresh.complete();
    await networkFuture.timeout(const Duration(seconds: 2));
    final outcome = await newer.timeout(const Duration(seconds: 1));
    watch.stop();
    expect(outcome, LanDiscoveryOutcome.completed);
    expect(sentAfterRelease, isTrue);
    expect(
      watch.elapsedMilliseconds,
      lessThan(1000),
      reason: '响应在重绑后正常到达，不应等满 5s 或丢失',
    );
    expect(discovery.presence.map((p) => p.deviceId), contains('dev220'));
  });

  test('stop 释放换网刷新屏障：等待中的 discover 与 stop 都不挂起', () async {
    final network = _FakeUdpNetwork();
    var blockRefresh = false;
    final refreshStarted = Completer<void>();
    final releaseRefresh = Completer<void>();
    Future<List<String>> localAddresses() async {
      if (blockRefresh) {
        blockRefresh = false;
        refreshStarted.complete();
        await releaseRefresh.future;
      }
      return const [];
    }

    final discovery = _discoveryFor(
      passphrase: passphrase,
      key: key,
      network: network,
      localAddresses: localAddresses,
      probeTargets: () => const [(host: '192.168.1.221', port: 47825)],
      candidateWindow: const Duration(seconds: 5),
      fullWindow: const Duration(seconds: 5),
    );
    addTearDown(discovery.stop);
    await discovery.start();

    blockRefresh = true;
    final networkFuture = discovery.onNetworkChanged();
    await refreshStarted.future.timeout(const Duration(seconds: 2));
    final round = discovery.discover(force: false);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    final watch = Stopwatch()..start();
    final stopFuture = discovery.stop();
    expect(
      await round.timeout(const Duration(seconds: 1)),
      LanDiscoveryOutcome.cancelled,
    );
    await stopFuture.timeout(const Duration(seconds: 1));
    watch.stop();
    expect(watch.elapsedMilliseconds, lessThan(1000));
    expect(
      network.sockets
          .expand((socket) => socket.sent)
          .where((send) => send.address.address == '192.168.1.221'),
      isEmpty,
    );

    releaseRefresh.complete();
    await networkFuture.timeout(const Duration(seconds: 1));
  });

  test('并发 onNetworkChanged 都能完成屏障并让 discover 在重绑后发包', () async {
    final network = _FakeUdpNetwork();
    var blockRefresh = false;
    final bothStarted = Completer<void>();
    final releaseRefresh = Completer<void>();
    var blockedCount = 0;
    Future<List<String>> localAddresses() async {
      if (blockRefresh) {
        blockedCount++;
        if (blockedCount == 2 && !bothStarted.isCompleted) {
          bothStarted.complete();
        }
        await releaseRefresh.future;
      }
      return const [];
    }

    final discovery = _discoveryFor(
      passphrase: passphrase,
      key: key,
      network: network,
      localAddresses: localAddresses,
      probeTargets: () => const [(host: '192.168.1.222', port: 47825)],
      candidateWindow: const Duration(milliseconds: 120),
      fullWindow: const Duration(milliseconds: 120),
    );
    addTearDown(discovery.stop);
    await discovery.start();

    blockRefresh = true;
    final first = discovery.onNetworkChanged();
    final second = discovery.onNetworkChanged();
    await bothStarted.future.timeout(const Duration(seconds: 2));
    final round = discovery.discover(force: false);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    releaseRefresh.complete();
    await Future.wait([first, second]).timeout(const Duration(seconds: 2));
    expect(
      await round.timeout(const Duration(seconds: 1)),
      LanDiscoveryOutcome.completed,
    );
    expect(
      network.sockets
          .expand((socket) => socket.sent)
          .any((send) => send.address.address == '192.168.1.222'),
      isTrue,
    );
  });

  test('onAppResumed 重绑路径同样以刷新屏障阻塞期间的 discover 发包', () async {
    final network = _FakeUdpNetwork();
    var blockRefresh = false;
    final refreshStarted = Completer<void>();
    final releaseRefresh = Completer<void>();
    Future<List<String>> localAddresses() async {
      if (blockRefresh) {
        blockRefresh = false;
        refreshStarted.complete();
        await releaseRefresh.future;
      }
      return const [];
    }

    final discovery = _discoveryFor(
      passphrase: passphrase,
      key: key,
      network: network,
      localAddresses: localAddresses,
      probeTargets: () => const [(host: '192.168.1.223', port: 47825)],
      candidateWindow: const Duration(milliseconds: 120),
      fullWindow: const Duration(milliseconds: 120),
    );
    addTearDown(discovery.stop);
    await discovery.start();

    blockRefresh = true;
    final resumeFuture = discovery.onAppResumed(rebind: true);
    await refreshStarted.future.timeout(const Duration(seconds: 2));
    final round = discovery.discover(force: false);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(
      network.sockets
          .expand((socket) => socket.sent)
          .where((send) => send.address.address == '192.168.1.223'),
      isEmpty,
      reason: '回前台重绑刷新完成前不能发包',
    );
    releaseRefresh.complete();
    await resumeFuture.timeout(const Duration(seconds: 2));
    expect(
      await round.timeout(const Duration(seconds: 1)),
      LanDiscoveryOutcome.completed,
    );
    expect(
      network.sockets
          .expand((socket) => socket.sent)
          .any((send) => send.address.address == '192.168.1.223'),
      isTrue,
    );
  });

  test('单播响应：已知设备目标不回退来源 host，同 host 多目标一次只标一个', () async {
    final network = _FakeUdpNetwork();
    final responded = <String>{};
    network.onSend = (socket, data, target, port) {
      if (target.address != '192.168.1.230') return;
      if (!responded.add('known')) return;
      scheduleMicrotask(() {
        // deviceId 不匹配已知目标，但来源 host 恰好相同：不能命中已知目标。
        socket.emit(
          Datagram(
            _packetFor(
              key: key,
              deviceId: 'devOther',
              nonce: 'fallback-known-1',
            ),
            InternetAddress('192.168.1.230'),
            47825,
          ),
        );
      });
    };
    final discovery = _discoveryFor(
      passphrase: passphrase,
      key: key,
      network: network,
      knownPeers: () => const [
        LanPeerEndpoint(
          deviceId: 'devKnown',
          host: '192.168.1.230',
          httpPort: 43210,
          probePort: 47825,
          verifiedAt: 1000,
        ),
      ],
      candidateWindow: const Duration(milliseconds: 120),
      fullWindow: const Duration(seconds: 5),
    );
    addTearDown(discovery.stop);
    await discovery.start();

    final watch = Stopwatch()..start();
    final outcome = await discovery
        .discover(force: false)
        .timeout(const Duration(seconds: 1));
    watch.stop();
    expect(outcome, LanDiscoveryOutcome.completed);
    expect(
      watch.elapsedMilliseconds,
      greaterThanOrEqualTo(80),
      reason: '已知设备目标只能按 deviceId 匹配，不能按来源 host 提前完成',
    );
  });

  test('单播响应：deviceId 命中时只返回 deviceId 匹配项，不连带来源 host 目标', () async {
    final network = _FakeUdpNetwork();
    var responded = false;
    network.onSend = (socket, data, target, port) {
      if (responded || target.address != '192.168.1.232') return;
      responded = true;
      scheduleMicrotask(() {
        socket.emit(
          Datagram(
            _packetFor(
              key: key,
              deviceId: 'devKnown',
              nonce: 'device-precedence-1',
            ),
            InternetAddress('192.168.1.232'),
            47825,
          ),
        );
      });
    };
    final discovery = _discoveryFor(
      passphrase: passphrase,
      key: key,
      network: network,
      probeTargets: () => const [(host: '192.168.1.232', port: 47826)],
      knownPeers: () => const [
        LanPeerEndpoint(
          deviceId: 'devKnown',
          host: '192.168.1.232',
          httpPort: 43210,
          probePort: 47825,
          verifiedAt: 1000,
        ),
      ],
      candidateWindow: const Duration(milliseconds: 120),
      fullWindow: const Duration(seconds: 5),
    );
    addTearDown(discovery.stop);
    await discovery.start();

    final watch = Stopwatch()..start();
    final outcome = await discovery
        .discover(force: false)
        .timeout(const Duration(seconds: 1));
    watch.stop();
    expect(outcome, LanDiscoveryOutcome.completed);
    expect(
      watch.elapsedMilliseconds,
      greaterThanOrEqualTo(80),
      reason: 'deviceId 命中只标记已知目标，同 host 的测试目标仍需等待',
    );
  });

  test('单播响应：同 host 的两个手动 / 测试目标一次响应不能全部标满', () async {
    final network = _FakeUdpNetwork();
    var sentOnce = false;
    network.onSend = (socket, data, target, port) {
      if (sentOnce || target.address != '192.168.1.231') return;
      sentOnce = true;
      scheduleMicrotask(() {
        socket.emit(
          Datagram(
            _packetFor(key: key, deviceId: 'devHostA', nonce: 'same-host-1'),
            InternetAddress('192.168.1.231'),
            47825,
          ),
        );
      });
    };
    final discovery = _discoveryFor(
      passphrase: passphrase,
      key: key,
      network: network,
      probeTargets: () => const [
        (host: '192.168.1.231', port: 47825),
        (host: '192.168.1.231', port: 47826),
      ],
      candidateWindow: const Duration(milliseconds: 120),
      fullWindow: const Duration(seconds: 5),
    );
    addTearDown(discovery.stop);
    await discovery.start();

    final watch = Stopwatch()..start();
    final outcome = await discovery
        .discover(force: false)
        .timeout(const Duration(seconds: 1));
    watch.stop();
    expect(outcome, LanDiscoveryOutcome.completed);
    expect(
      watch.elapsedMilliseconds,
      greaterThanOrEqualTo(80),
      reason: '一次响应只命中一个同 host 目标，另一个仍需等待',
    );
  });

  test('IPv6 地址文本规范化：endpoint 去重与来源 host 匹配都按字节等价', () async {
    expect(normalizePeerHost(' 2409:8A55:0:0:0:0:0:1 '), '2409:8a55::1');
    expect(normalizePeerHost('[2001:DB8:0:0::1]'), '2001:db8::1');
    expect(normalizePeerHost('FE80:0:0:0:0:0:0:1%eth0'), 'fe80::1%eth0');
    expect(normalizePeerHost('fe80::0001%eth0'), 'fe80::1%eth0');

    final targets = selectUnicastTargets(
      injected: const [
        (host: '2409:8A55:0:0::1', port: 47825),
        (host: '[2409:8a55::1]', port: 47825),
      ],
      manual: const [],
      knownPeers: const [],
      presence: const [],
      fallbackProbePort: 47825,
      selfDeviceId: 'self',
    );
    expect(targets, hasLength(1));
    expect(targets.single.host, '2409:8a55::1');

    final network = _FakeUdpNetwork();
    var responded = false;
    network.onSend = (socket, data, target, port) {
      if (responded) return;
      responded = true;
      scheduleMicrotask(() {
        socket.emit(
          Datagram(
            _packetFor(key: key, deviceId: 'devV6', nonce: 'v6-match-1'),
            InternetAddress('2409:8a55::1'),
            47825,
          ),
        );
      });
    };
    final discovery = _discoveryFor(
      passphrase: passphrase,
      key: key,
      network: network,
      probeTargets: () => const [(host: '2409:8A55:0:0::1', port: 47825)],
      candidateWindow: const Duration(seconds: 5),
      fullWindow: const Duration(seconds: 5),
    );
    addTearDown(discovery.stop);
    await discovery.start();
    expect(
      await discovery
          .discover(force: false)
          .timeout(const Duration(seconds: 1)),
      LanDiscoveryOutcome.completed,
    );
  });

  test('迟到响应安全：等待结束后到达的合法报文不抛错、不重开等待', () async {
    final network = _FakeUdpNetwork();
    final discovery = _discoveryFor(
      passphrase: passphrase,
      key: key,
      network: network,
      probeTargets: () => const [(host: '192.168.1.90', port: 47825)],
      candidateWindow: const Duration(milliseconds: 60),
      fullWindow: const Duration(seconds: 5),
    );
    addTearDown(discovery.stop);
    await discovery.start();
    await discovery.discover(force: false).timeout(const Duration(seconds: 1));

    final sightings = <String>[];
    final sub = discovery.sightings.listen((s) => sightings.add(s.deviceId));
    addTearDown(sub.cancel);
    network.sockets.first.emit(
      Datagram(
        _packetFor(key: key, deviceId: 'devLate', nonce: 'late-1'),
        InternetAddress('192.168.1.90'),
        47825,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(sightings, ['devLate']);
    expect(discovery.presence.map((p) => p.deviceId), contains('devLate'));
  });
}

LanPresence _presence({
  required String deviceId,
  required String host,
  int probePort = 47825,
  required int lastHeardAt,
}) => LanPresence(
  deviceId: deviceId,
  name: deviceId,
  host: host,
  httpPort: 43210,
  probePort: probePort,
  addresses: const [],
  snapshotId: '',
  journalHead: null,
  bootId: 'boot-$deviceId',
  lastHeardAt: lastHeardAt,
  epoch: 1,
);

Uint8List _packetFor({
  required Uint8List key,
  required String deviceId,
  required String nonce,
  int type = Msd1.typeAck,
  int httpPort = 43210,
  int probePort = 47825,
}) => Msd1.encode(
  LanDiscoveryMessage(
    type: type,
    deviceId: deviceId,
    name: deviceId,
    httpPort: httpPort,
    probePort: probePort,
    addresses: const [],
    snapshotId: 'snap',
    journalHead: 1,
    categories: const [],
    nonce: nonce,
    bootId: 'boot-$deviceId',
  ),
  key,
);

LanDiscovery _discoveryFor({
  required String passphrase,
  required Uint8List key,
  required _FakeUdpNetwork network,
  Duration candidateWindow = const Duration(milliseconds: 50),
  Duration fullWindow = const Duration(milliseconds: 50),
  Duration supplementaryWindow = const Duration(milliseconds: 50),
  Duration quietWindow = const Duration(milliseconds: 30),
  int Function()? nowMs,
  List<LanProbeTarget> Function()? probeTargets,
  List<LanPeerEndpoint> Function()? knownPeers,
  List<ManualPeer> Function()? manualPeers,
  bool Function()? isCellular,
  Future<List<String>> Function()? localAddresses,
}) => LanDiscovery(
  runtime: lanRuntime(
    deviceId: 'self',
    deviceName: '本机',
    passphrase: passphrase,
    discoveryKey: (value) async => key,
    localAddresses: localAddresses ?? () async => const [],
    httpPort: 40000,
    udpPort: 47825,
    isCellular: isCellular,
    knownPeers: knownPeers,
    manualPeers: manualPeers,
  ),
  probeTargetsProvider: probeTargets,
  udpBinder: network.bind,
  candidateWindow: candidateWindow,
  fullWindow: fullWindow,
  supplementaryWindow: supplementaryWindow,
  quietWindow: quietWindow,
  nowMs: nowMs,
);

class _FakeUdpNetwork {
  final List<_FakeDatagramSocket> sockets = [];
  void Function(
    _FakeDatagramSocket socket,
    List<int> data,
    InternetAddress target,
    int port,
  )?
  onSend;
  Future<void> Function(InternetAddress address, int port)? onBind;
  int _nextPort = 49000;

  Future<RawDatagramSocket> bind(InternetAddress address, int port) async {
    await onBind?.call(address, port);
    final socket = _FakeDatagramSocket(
      address: address,
      port: port > 0 ? port : _nextPort++,
    );
    socket.onSend = (data, target, targetPort) =>
        onSend?.call(socket, data, target, targetPort);
    sockets.add(socket);
    return socket;
  }
}

class _FakeDatagramSocket implements RawDatagramSocket {
  _FakeDatagramSocket({required this.address, required this.port});

  @override
  final InternetAddress address;
  @override
  final int port;

  @override
  bool broadcastEnabled = false;
  @override
  bool readEventsEnabled = true;
  @override
  bool writeEventsEnabled = true;
  @override
  bool multicastLoopback = true;
  @override
  int multicastHops = 0;

  final List<({InternetAddress address, int port, Uint8List bytes})> sent = [];
  final Queue<Datagram> _incoming = Queue<Datagram>();
  final StreamController<RawSocketEvent> _events =
      StreamController<RawSocketEvent>.broadcast(sync: true);
  bool _closed = false;

  void Function(List<int> data, InternetAddress target, int port)? onSend;

  void emit(Datagram datagram) {
    if (_closed) return;
    _incoming.add(datagram);
    if (!_events.isClosed) _events.add(RawSocketEvent.read);
  }

  @override
  StreamSubscription<RawSocketEvent> listen(
    void Function(RawSocketEvent event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => _events.stream.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  int send(List<int> buffer, InternetAddress target, int targetPort) {
    if (_closed) throw const SocketException.closed();
    final bytes = Uint8List.fromList(buffer);
    sent.add((address: target, port: targetPort, bytes: bytes));
    onSend?.call(bytes, target, targetPort);
    return bytes.length;
  }

  @override
  Datagram? receive() => _incoming.isEmpty ? null : _incoming.removeFirst();

  @override
  void joinMulticast(InternetAddress group, [NetworkInterface? interface]) {}

  @override
  void leaveMulticast(InternetAddress group, [NetworkInterface? interface]) {}

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    unawaited(_events.close());
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

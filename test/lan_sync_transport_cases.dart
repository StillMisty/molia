import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:molia/data/sync/sync_codec_port.dart';
import 'package:molia/data/sync/sync_crypto.dart';
import 'package:molia/data/sync/transport/lan_discovery.dart';
import 'package:molia/data/sync/transport/lan_sync_transport.dart';
import 'package:molia/domain/models/device_sync.dart';
import 'package:molia/domain/ports/sync_transport.dart';

import 'support/lan_runtime.dart';
import 'support/sync_network.dart';

/// 局域网直连传输测试：回环上的探测、拉取、推送与口令不匹配跳过。
void main() {
  const passphrase = 'ABCD-EFGH-JKLM-NPQR-STUV-WXYZ-2345-6789';
  final codec = SyncCodec(iterations: 1000);
  // 传输只依赖编解码端口；单测用进程内实现（worker isolate 由专门测试覆盖）。
  final codecPort = InlineSyncCodecPort(codec);

  SyncEnvelope envelope(String deviceId, {String value = 'v'}) => SyncEnvelope(
    deviceId: deviceId,
    deviceName: deviceId,
    producedAt: 1,
    records: {
      SyncCategory.settings: [
        SyncRecord(
          key: 'theme_mode',
          version: SyncVersion(physical: 10, deviceId: deviceId),
          data: {'v': value},
        ),
      ],
    },
  );

  test('探测 → 拉取 → 推送：两台设备交换加密快照', () async {
    final envA = envelope('devA', value: 'light');
    final envB = envelope('devB', value: 'dark');
    final transportA = LanSyncTransport(
      runtime: lanRuntime(
        codec: codec,
        deviceId: 'devA',
        deviceName: '设备A',
        passphrase: passphrase,
        udpPort: 47891,
      ),
      codec: codecPort,
      snapshotProvider: () async => envA,
    );
    final transportB = LanSyncTransport(
      runtime: lanRuntime(
        codec: codec,
        deviceId: 'devB',
        deviceName: '设备B',
        passphrase: passphrase,
        udpPort: 47892,
      ),
      codec: codecPort,
      snapshotProvider: () async => envB,
      probeTargets: const [(host: '127.0.0.1', port: 47891)],
      probeWindow: const Duration(milliseconds: 250),
    );
    addTearDown(() async {
      await transportA.stop();
      await transportB.stop();
    });

    await transportA.start();
    await transportB.start();
    expect(transportA.isRunning, isTrue);

    final pullResult = await transportB.pull();
    final pulled = pullResult.envelopes;
    expect(pulled, hasLength(1));
    expect(pulled.single.deviceId, 'devA');
    expect(pullResult.failedIssues, isEmpty, reason: '读取成功的设备不再标失败');
    expect(pulled.single.recordsOf(SyncCategory.settings).single.data, {
      'v': 'light',
    });

    final received = transportA.incoming.first;
    await transportB.push(envB);
    final inbound = await received.timeout(const Duration(seconds: 3));
    expect(inbound.deviceId, 'devB');
    expect(inbound.recordsOf(SyncCategory.settings).single.data, {'v': 'dark'});
  });

  test('pull 发现的对端在随后的 push 里仍是预期对端（失败计数不丢）', () async {
    final transportA = LanSyncTransport(
      runtime: lanRuntime(
        codec: codec,
        deviceId: 'devA',
        deviceName: '设备A',
        passphrase: passphrase,
        udpPort: 47974,
      ),
      codec: codecPort,
      snapshotProvider: () async => envelope('devA'),
      probeTargets: const [(host: '127.0.0.1', port: 47975)],
      probeWindow: const Duration(milliseconds: 250),
    );
    final transportB = LanSyncTransport(
      runtime: lanRuntime(
        codec: codec,
        deviceId: 'devB',
        deviceName: '设备B',
        passphrase: passphrase,
        udpPort: 47975,
      ),
      codec: codecPort,
      snapshotProvider: () async => envelope('devB'),
    );
    addTearDown(() async {
      await transportA.stop();
      await transportB.stop();
    });
    await transportA.start();
    await transportB.start();

    // A 在本轮探测窗口里听到 B（presence.lastHeardAt 属于本轮起点之后）。
    // 轮次窗口显式传给 pull 与 push：两者共享同一个起点，不依赖传输内部
    // 「pull 刚跑过」的隐藏状态。
    final window = SyncRoundWindow(
      startedAt: DateTime.now().millisecondsSinceEpoch,
    );
    final pulled = await transportA.pull(SyncPullRequest(window: window));
    expect(pulled.peersSeen, 1);
    expect(transportA.presenceCount, 1);

    // B 掉线后，同一个引擎轮次的 push 仍应把 B 当成预期对端：失败必须
    // 计入 failedPeers / failedIds，名册才能看到真实推送失败。
    await transportB.stop();
    final pushed = await transportA.push(envelope('devA'), window: window);

    expect(pushed.failedPeers, 1);
    expect(pushed.failedIds, contains('devB'));
  });

  test('口令不同的对端返回空结果（解密失败静默跳过）', () async {
    final transportA = LanSyncTransport(
      runtime: lanRuntime(
        codec: codec,
        deviceId: 'devA',
        deviceName: '设备A',
        passphrase: passphrase,
        udpPort: 47893,
      ),
      codec: codecPort,
      snapshotProvider: () async => envelope('devA'),
    );
    final transportC = LanSyncTransport(
      runtime: lanRuntime(
        codec: codec,
        deviceId: 'devC',
        deviceName: '设备C',
        passphrase: 'ZZZZ-ZZZZ-ZZZZ-ZZZZ-ZZZZ-ZZZZ-ZZZZ-ZZZZ',
        udpPort: 47894,
      ),
      codec: codecPort,
      snapshotProvider: () async => envelope('devC'),
      probeTargets: const [(host: '127.0.0.1', port: 47893)],
      probeWindow: const Duration(milliseconds: 250),
    );
    addTearDown(() async {
      await transportA.stop();
      await transportC.stop();
    });
    await transportA.start();
    await transportC.start();

    final mismatched = await transportC.pull();
    expect(mismatched.envelopes, isEmpty);
    // 唯一对端解密失败 = 不可达：不算接触成功。
    expect(mismatched.contacted, isFalse);
  });

  test('解密失败归属到具体设备：不进 seenIds，但失败不伪装成成功', () async {
    var portA = 0;
    final transportA = LanSyncTransport(
      runtime: lanRuntime(
        codec: codec,
        deviceId: 'devA',
        deviceName: '设备A',
        passphrase: passphrase,
        onHttpPortBound: (port) => portA = port,
        localAddresses: () async => const [],
        udpPort: 47881,
      ),
      codec: codecPort,
      snapshotProvider: () async => envelope('devA'),
    );
    final transportC = LanSyncTransport(
      runtime: lanRuntime(
        codec: codec,
        deviceId: 'devC',
        deviceName: '设备C',
        passphrase: 'ZZZZ-ZZZZ-ZZZZ-ZZZZ-ZZZZ-ZZZZ-ZZZZ-ZZZZ',
        // 手动地址是「预期对端」：发现层拿不到对端（口令不同 MAC 验不过），
        // 仍能走 HTTP 直连并由解密失败触发归属。
        manualPeers: () => [
          ManualPeer(host: '127.0.0.1', httpPort: portA, deviceId: 'devA'),
        ],
        localAddresses: () async => const [],
        udpPort: 47882,
      ),
      codec: codecPort,
      snapshotProvider: () async => envelope('devC'),
      probeWindow: const Duration(milliseconds: 100),
    );
    addTearDown(() async {
      await transportA.stop();
      await transportC.stop();
    });
    await transportA.start();
    await transportC.start();

    final result = await transportC.pull();
    expect(result.envelopes, isEmpty);
    expect(result.failedPeers, 1);
    expect(result.failedIssues.keys, ['devA']);
    expect(
      result.failedIssues['devA']?.code,
      SyncIssueCode.peerDecryptFailed,
      reason: '解密失败不能被笼统记成读取失败',
    );
    expect(result.seenIds, isNot(contains('devA')));
    expect(result.contacted, isFalse);
  });

  test('试探性端点读取失败：有失败归属，但不计入 failedPeers / partial', () async {
    final transport = LanSyncTransport(
      runtime: lanRuntime(
        codec: codec,
        deviceId: 'devA',
        deviceName: '设备A',
        passphrase: passphrase,
        // 只有持久化端点（没有本轮 manual / presence）：失败不计数，但 UI
        // 仍要知道是哪台没连上。
        knownPeers: () => const [
          LanPeerEndpoint(
            deviceId: 'devGhost',
            host: '127.0.0.1',
            httpPort: 1,
            verifiedAt: 1,
          ),
        ],
        localAddresses: () async => const [],
        udpPort: 47883,
      ),
      codec: codecPort,
      snapshotProvider: () async => envelope('devA'),
      probeWindow: const Duration(milliseconds: 100),
    );
    addTearDown(transport.stop);
    await transport.start();

    final result = await transport.pull();
    expect(result.envelopes, isEmpty);
    expect(result.failedPeers, 0, reason: '试探性对端失败不把整轮打成 partial');
    expect(result.peersSeen, 0);
    expect(result.failedIssues.keys, ['devGhost'], reason: '失败仍归属到具体设备');
    expect(result.failedIssues['devGhost']?.code, SyncIssueCode.peerReadFailed);
    expect(result.seenIds, isEmpty);
  });

  test('对端 snapshotId 未变：跳过 GET 并计入 skippedUnchanged', () async {
    var envA = envelope('devA', value: 'light').withSnapshotId('hash-1');
    var ownSnapshotId = 'hash-1';
    final transportA = LanSyncTransport(
      runtime: lanRuntime(
        codec: codec,
        deviceId: 'devA',
        deviceName: '设备A',
        passphrase: passphrase,
        udpPort: 47896,
      ),
      codec: codecPort,
      snapshotProvider: () async => envA,
      snapshotIdProvider: () => ownSnapshotId,
    );
    final transportB = LanSyncTransport(
      runtime: lanRuntime(
        codec: codec,
        deviceId: 'devB',
        deviceName: '设备B',
        passphrase: passphrase,
        udpPort: 47897,
      ),
      codec: codecPort,
      snapshotProvider: () async => envelope('devB'),
      probeTargets: const [(host: '127.0.0.1', port: 47896)],
      probeWindow: const Duration(milliseconds: 250),
    );
    addTearDown(() async {
      await transportA.stop();
      await transportB.stop();
    });
    await transportA.start();
    await transportB.start();

    final first = await transportB.pull();
    expect(first.envelopes, hasLength(1));
    expect(first.skippedUnchanged, 0);
    // 第一次拉到快照 = 一次 GET（本用例用单播目标，不涉及广播）。
    expect(transportB.snapshotGetCount, 1);
    expect(transportB.broadcastCount, 0);

    // 探测应答的内容指纹与上次拉到的一致：不 GET、不解密、不传字节。
    final decryptionsBefore = codec.decryptions;
    final derivationsBefore = codec.pbkdf2Derivations;
    final second = await transportB.pull();
    expect(second.envelopes, isEmpty);
    expect(second.skippedUnchanged, 1);
    expect(second.bytesIn, 0);
    expect(codec.decryptions, decryptionsBefore, reason: '未变跳过：没有解密动作');
    expect(codec.pbkdf2Derivations, derivationsBefore, reason: '未变跳过：没有密钥派生');
    expect(transportB.snapshotGetCount, 1, reason: '未变跳过：没有 GET');

    // 对端内容变化（新指纹）：重新拉取。
    envA = envelope('devA', value: 'dark').withSnapshotId('hash-2');
    ownSnapshotId = 'hash-2';
    final third = await transportB.pull();
    expect(third.envelopes, hasLength(1));
    expect(third.skippedUnchanged, 0);
    expect(
      third.envelopes.single.recordsOf(SyncCategory.settings).single.data,
      {'v': 'dark'},
    );
  });

  test('增量端点：按游标返回窗口，游标落后时回全量快照', () async {
    // 服务端语义由 journalProvider 决定（生产 = SyncEngine.serveJournal）。
    final serveCalls = <int>[];
    Future<SyncEnvelope> serve(int since) async {
      serveCalls.add(since);
      if (since < 0) {
        // 游标落后于窗口起点：bootstrap 全量快照。
        return envelope('devA', value: 'full').withSnapshotId('hash-full');
      }
      return SyncEnvelope(
        deviceId: 'devA',
        deviceName: '设备A',
        producedAt: 1,
        snapshotId: 'hash-full',
        journalHead: 3,
        baseSeq: 0,
        windowStart: 3,
        windowEnd: 3,
        journal: [
          SyncJournalEntry(
            seq: 3,
            category: SyncCategory.settings,
            record: SyncRecord(
              key: 'theme_mode',
              version: const SyncVersion(physical: 10, deviceId: 'devA'),
              data: const {'v': 'delta'},
            ),
          ),
        ],
      );
    }

    final transportA = LanSyncTransport(
      runtime: lanRuntime(
        codec: codec,
        deviceId: 'devA',
        deviceName: '设备A',
        passphrase: passphrase,
        udpPort: 47898,
      ),
      codec: codecPort,
      snapshotProvider: () async => envelope('devA', value: 'full'),
      journalProvider: serve,
      snapshotIdProvider: () => 'hash-full',
      journalHeadProvider: () => 3,
    );
    final transportB = LanSyncTransport(
      runtime: lanRuntime(
        codec: codec,
        deviceId: 'devB',
        deviceName: '设备B',
        passphrase: passphrase,
        udpPort: 47899,
      ),
      codec: codecPort,
      snapshotProvider: () async => envelope('devB'),
      probeTargets: const [(host: '127.0.0.1', port: 47898)],
      probeWindow: const Duration(milliseconds: 250),
    );
    addTearDown(() async {
      await transportA.stop();
      await transportB.stop();
    });
    await transportA.start();
    await transportB.start();

    // 游标 -1（未消费）：对端回全量快照。
    final bootstrap = await transportB.pull();
    expect(bootstrap.envelopes.single.isDelta, isFalse);

    // 游标 0：对端回增量窗口（只带 seq > 0 的条目）。
    final delta = await transportB.pull(syncPullRequest(cursors: {'devA': 0}));
    expect(serveCalls, contains(0), reason: '增量端点按游标请求');
    final payload = delta.envelopes.single;
    expect(payload.isDelta, isTrue);
    expect(payload.journal, hasLength(1));
    expect(payload.journal!.single.record.data, {'v': 'delta'});

    // 游标已到对端头部 + 指纹未变：跳过 GET。
    final skipped = await transportB.pull(
      syncPullRequest(cursors: {'devA': 3}),
    );
    expect(skipped.envelopes, isEmpty);
    expect(skipped.skippedUnchanged, 1);
  });

  test('未启动时 pull/push 为空操作；start/stop 幂等', () async {
    final transport = LanSyncTransport(
      runtime: lanRuntime(
        codec: codec,
        deviceId: 'devX',
        deviceName: 'X',
        passphrase: passphrase,
        udpPort: 47895,
      ),
      codec: codecPort,
      snapshotProvider: () async => envelope('devX'),
    );
    expect((await transport.pull()).envelopes, isEmpty);
    await transport.push(envelope('devX'));
    await transport.start();
    await transport.start();
    expect(transport.isRunning, isTrue);
    await transport.stop();
    await transport.stop();
    expect(transport.isRunning, isFalse);
  });

  // 端口降级 / 双栈 / 候选地址交换（Windows 保留端口场景）

  test('上一轮 presence 无本轮 ack：指纹命中缓存也不能跳过 GET', () async {
    final envA = envelope('devA', value: 'light').withSnapshotId('hash-1');
    final transportA = LanSyncTransport(
      runtime: lanRuntime(
        codec: codec,
        deviceId: 'devA',
        deviceName: '设备A',
        passphrase: passphrase,
        localAddresses: () async => const [],
        udpPort: 47977,
      ),
      codec: codecPort,
      snapshotProvider: () async => envA,
      snapshotIdProvider: () => 'hash-1',
    );
    var cellular = false;
    final transportB = LanSyncTransport(
      runtime: lanRuntime(
        codec: codec,
        deviceId: 'devB',
        deviceName: '设备B',
        passphrase: passphrase,
        isCellular: () => cellular,
        localAddresses: () async => const [],
        udpPort: 47978,
      ),
      codec: codecPort,
      snapshotProvider: () async => envelope('devB'),
      probeTargets: const [(host: '127.0.0.1', port: 47977)],
      probeWindow: const Duration(milliseconds: 250),
    );
    addTearDown(() async {
      await transportA.stop();
      await transportB.stop();
    });
    await transportA.start();
    await transportB.start();

    final first = await transportB.pull();
    expect(first.envelopes.single.deviceId, 'devA');
    expect(transportB.snapshotGetCount, 1);

    // 第二轮切到蜂窝：不再发探测，也就不可能收到 A 的 ack。presence 仍是
    // 上一轮的旧 snap/head；即使与缓存一致，也不能据此跳过 GET。
    cellular = true;
    final second = await transportB.pull();
    expect(second.envelopes, hasLength(1));
    expect(second.skippedUnchanged, 0);
    expect(transportB.snapshotGetCount, 2, reason: '本轮没有新鲜指纹，必须重新拉取');
  });

  test('presence TTL 过期后不再算候选（按注入时钟判定）', () async {
    var now = DateTime.now().millisecondsSinceEpoch;
    final transportA = LanSyncTransport(
      runtime: lanRuntime(
        codec: codec,
        deviceId: 'devA',
        deviceName: '设备A',
        passphrase: passphrase,
        localAddresses: () async => const [],
        udpPort: 47991,
      ),
      codec: codecPort,
      snapshotProvider: () async => envelope('devA'),
    );
    final transportB = LanSyncTransport(
      runtime: lanRuntime(
        codec: codec,
        deviceId: 'devB',
        deviceName: '设备B',
        passphrase: passphrase,
        localAddresses: () async => const [],
        udpPort: 47992,
      ),
      codec: codecPort,
      snapshotProvider: () async => envelope('devB'),
      probeTargets: const [(host: '127.0.0.1', port: 47991)],
      nowMs: () => now,
      probeWindow: const Duration(milliseconds: 250),
    );
    addTearDown(() async {
      await transportA.stop();
      await transportB.stop();
    });
    await transportA.start();
    await transportB.start();

    final first = await transportB.pull();
    expect(first.envelopes, hasLength(1));
    expect(transportB.presenceCount, 1);

    now += LanDiscovery.presenceTtl.inMilliseconds;
    expect(transportB.presenceCount, 0, reason: '过期 presence 从候选拉取视图剔除');
  });

  test('零应答只提示一次：成功接触后重新武装', () async {
    // 显式注入时钟：每个轮次之间推进时间，避免同一毫秒内的旧 presence
    // 被下一轮误判为「本轮听到」（CI 快机器上会出现该竞态）。
    var now = 1000000;
    final transportA = LanSyncTransport(
      runtime: lanRuntime(
        codec: codec,
        deviceId: 'devA',
        deviceName: '设备A',
        passphrase: passphrase,
        localAddresses: () async => const [],
        udpPort: 47981,
      ),
      codec: codecPort,
      snapshotProvider: () async => envelope('devA'),
      snapshotIdProvider: () => 'hash-a',
    );
    final transportB = LanSyncTransport(
      runtime: lanRuntime(
        codec: codec,
        deviceId: 'devB',
        deviceName: '设备B',
        passphrase: passphrase,
        localAddresses: () async => const [],
        udpPort: 47982,
      ),
      codec: codecPort,
      snapshotProvider: () async => envelope('devB'),
      probeTargets: const [(host: '127.0.0.1', port: 47981)],
      probeWindow: const Duration(milliseconds: 250),
      nowMs: () => now,
    );
    addTearDown(() async {
      await transportA.stop();
      await transportB.stop();
    });
    await transportA.start();
    await transportB.start();

    // 先成功接触一轮：记住「曾经听到对端」，同时清掉静默标记。
    final contact = await transportB.pull();
    expect(contact.contacted, isTrue);
    expect(contact.error, isNull);

    // 对端下线后的第一轮零应答：提示一次。
    now += 1000;
    await transportA.stop();
    final firstSilent = await transportB.pull();
    expect(firstSilent.contacted, isFalse);
    expect(firstSilent.peersSeen, 0);
    expect(firstSilent.error?.code, SyncIssueCode.discoverySilent);

    // 第二轮仍是零应答，但不重复上报。接触面为空（peersSeen=0、
    // contacted=false）时引擎仍判 noPeers，提示消失不改变结论。
    now += 1000;
    final secondSilent = await transportB.pull();
    expect(secondSilent.contacted, isFalse);
    expect(secondSilent.peersSeen, 0);
    expect(secondSilent.error, isNull, reason: '同一段静默只提示一次');

    // 成功接触（拉取成功路径）后重新武装：对端再次下线时还应提示。
    now += 1000;
    await transportA.start();
    final contactAgain = await transportB.pull();
    expect(contactAgain.contacted, isTrue);
    now += 1000;
    await transportA.stop();
    final silentAgain = await transportB.pull();
    expect(silentAgain.error?.code, SyncIssueCode.discoverySilent);
  });

  test('拉取等待发现时 stop：取消等待，不继续 HTTP 也不写状态', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var requests = 0;
    server.listen((request) async {
      requests++;
      try {
        request.response.statusCode = HttpStatus.ok;
        await request.response.close();
      } catch (_) {}
    });
    addTearDown(() => server.close(force: true));

    final network = _FakeUdpNetwork();
    final announced = Completer<void>();
    network.onSend = (socket, data, target, port) {
      if (target.address == '127.0.0.1' && !announced.isCompleted) {
        announced.complete();
      }
    };
    final remembered = <LanPeerEndpoint>[];
    final transport = LanSyncTransport(
      runtime: lanRuntime(
        codec: codec,
        deviceId: 'devB',
        deviceName: '设备B',
        passphrase: passphrase,
        manualPeers: () => [
          ManualPeer(
            host: '127.0.0.1',
            httpPort: server.port,
            probePort: 47825,
            deviceId: 'devA',
          ),
        ],
        rememberPeerEndpoint: (endpoint) async => remembered.add(endpoint),
        localAddresses: () async => const [],
        udpPort: 47931,
      ),
      codec: codecPort,
      snapshotProvider: () async => envelope('devB'),
      udpBinder: network.bind,
      probeWindow: const Duration(seconds: 5),
    );
    addTearDown(transport.stop);
    await transport.start();

    final pullFuture = transport.pull();
    await announced.future.timeout(const Duration(seconds: 1));
    final watch = Stopwatch()..start();
    await transport.stop();
    final result = await pullFuture.timeout(const Duration(seconds: 1));
    watch.stop();
    expect(watch.elapsedMilliseconds, lessThan(500));
    expect(requests, 0, reason: 'stop 取消等待后不能再继续 HTTP 拉取');
    expect(result.envelopes, isEmpty);
    expect(result.seenIds, isEmpty);
    expect(remembered, isEmpty);
  });

  test('stop 中止在途 pull 的 HTTP 请求，不写状态', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final received = Completer<void>();
    final release = Completer<void>();
    var requests = 0;
    server.listen((request) async {
      requests++;
      if (!received.isCompleted) received.complete();
      await release.future;
      try {
        request.response.statusCode = HttpStatus.ok;
        await request.response.close();
      } catch (_) {}
    });
    addTearDown(() async {
      if (!release.isCompleted) release.complete();
      await server.close(force: true);
    });

    final network = _FakeUdpNetwork();
    final remembered = <LanPeerEndpoint>[];
    final transport = LanSyncTransport(
      runtime: lanRuntime(
        codec: codec,
        deviceId: 'devB',
        deviceName: '设备B',
        passphrase: passphrase,
        manualPeers: () => [
          ManualPeer(
            host: '127.0.0.1',
            httpPort: server.port,
            probePort: 47825,
            deviceId: 'devA',
          ),
        ],
        rememberPeerEndpoint: (endpoint) async => remembered.add(endpoint),
        localAddresses: () async => const [],
        udpPort: 47932,
      ),
      codec: codecPort,
      snapshotProvider: () async => envelope('devB'),
      udpBinder: network.bind,
      probeWindow: const Duration(milliseconds: 20),
    );
    addTearDown(transport.stop);
    await transport.start();

    final pullFuture = transport.pull();
    await received.future.timeout(const Duration(seconds: 1));
    final watch = Stopwatch()..start();
    await transport.stop();
    final result = await pullFuture.timeout(const Duration(seconds: 1));
    watch.stop();
    expect(watch.elapsedMilliseconds, lessThan(500));
    expect(requests, 1, reason: '第二个地址 / 后续候选不再尝试');
    expect(result.envelopes, isEmpty);
    expect(result.seenIds, isEmpty);
    expect(result.failedPeers, 0);
    expect(remembered, isEmpty);
  });

  test('退后台取消发现等待后跳过 HTTP 候选拉取', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var requests = 0;
    server.listen((request) async {
      requests++;
      try {
        request.response.statusCode = HttpStatus.ok;
        await request.response.close();
      } catch (_) {}
    });
    addTearDown(() => server.close(force: true));

    final network = _FakeUdpNetwork();
    final announced = Completer<void>();
    network.onSend = (socket, data, target, port) {
      if (target.address == '127.0.0.1' && !announced.isCompleted) {
        announced.complete();
      }
    };
    final remembered = <LanPeerEndpoint>[];
    final transport = LanSyncTransport(
      runtime: lanRuntime(
        codec: codec,
        deviceId: 'devB',
        deviceName: '设备B',
        passphrase: passphrase,
        manualPeers: () => [
          ManualPeer(
            host: '127.0.0.1',
            httpPort: server.port,
            probePort: 47825,
            deviceId: 'devA',
          ),
        ],
        rememberPeerEndpoint: (endpoint) async => remembered.add(endpoint),
        localAddresses: () async => const [],
        udpPort: 47933,
      ),
      codec: codecPort,
      snapshotProvider: () async => envelope('devB'),
      udpBinder: network.bind,
      probeWindow: const Duration(seconds: 5),
    );
    addTearDown(transport.stop);
    await transport.start();

    final pullFuture = transport.pull();
    await announced.future.timeout(const Duration(seconds: 1));
    final watch = Stopwatch()..start();
    transport.onAppHidden();
    final result = await pullFuture.timeout(const Duration(seconds: 1));
    watch.stop();
    expect(watch.elapsedMilliseconds, lessThan(500));
    expect(requests, 0);
    expect(result.envelopes, isEmpty);
    expect(result.seenIds, isEmpty);
    expect(remembered, isEmpty);
  });

  test('退后台在解密后停止本轮：跳过后续候选且不写状态', () async {
    final server1 = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final server2 = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server1.close(force: true));
    addTearDown(() => server2.close(force: true));
    final payload = codec.encrypt(envelope('devA'), passphrase);
    var requests2 = 0;
    server1.listen((request) async {
      try {
        request.response.statusCode = HttpStatus.ok;
        request.response.add(payload);
        await request.response.close();
      } catch (_) {}
    });
    server2.listen((request) async {
      requests2++;
      try {
        request.response.statusCode = HttpStatus.ok;
        await request.response.close();
      } catch (_) {}
    });

    final network = _FakeUdpNetwork();
    final remembered = <LanPeerEndpoint>[];
    late final LanSyncTransport transport;
    final hookedCodec = _HookedCodecPort(
      codecPort,
      onDecrypt: () => transport.onAppHidden(),
    );
    transport = LanSyncTransport(
      runtime: lanRuntime(
        codec: codec,
        deviceId: 'devB',
        deviceName: '设备B',
        passphrase: passphrase,
        manualPeers: () => [
          ManualPeer(
            host: '127.0.0.1',
            httpPort: server1.port,
            probePort: 47825,
            deviceId: 'devA',
          ),
          ManualPeer(
            host: '127.0.0.1',
            httpPort: server2.port,
            probePort: 47825,
            deviceId: 'devB2',
          ),
        ],
        rememberPeerEndpoint: (endpoint) async => remembered.add(endpoint),
        localAddresses: () async => const [],
        udpPort: 47934,
      ),
      codec: hookedCodec,
      snapshotProvider: () async => envelope('devB'),
      udpBinder: network.bind,
      probeWindow: const Duration(milliseconds: 20),
    );
    addTearDown(transport.stop);
    await transport.start();

    final result = await transport.pull().timeout(const Duration(seconds: 2));
    expect(requests2, 0, reason: '退后台后不再拉取后续候选');
    expect(result.envelopes, isEmpty);
    expect(result.seenIds, isEmpty);
    expect(remembered, isEmpty);
  });
}

class _FakeUdpNetwork {
  final List<_FakeUdpSocket> sockets = [];

  void Function(
    _FakeUdpSocket socket,
    List<int> data,
    InternetAddress target,
    int port,
  )?
  onSend;
  int _nextPort = 49100;

  Future<RawDatagramSocket> bind(InternetAddress address, int port) async {
    final socket = _FakeUdpSocket(
      address: address,
      port: port > 0 ? port : _nextPort++,
    );
    socket.onSend = (data, target, targetPort) =>
        onSend?.call(socket, data, target, targetPort);
    sockets.add(socket);
    return socket;
  }
}

class _FakeUdpSocket implements RawDatagramSocket {
  _FakeUdpSocket({required this.address, required this.port});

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

  final StreamController<RawSocketEvent> _events =
      StreamController<RawSocketEvent>.broadcast(sync: true);
  bool _closed = false;

  void Function(List<int> data, InternetAddress target, int port)? onSend;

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
    onSend?.call(bytes, target, targetPort);
    return bytes.length;
  }

  @override
  Datagram? receive() => null;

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

class _HookedCodecPort implements SyncCodecPort {
  _HookedCodecPort(this.inner, {this.onDecrypt});

  final InlineSyncCodecPort inner;
  final void Function()? onDecrypt;

  @override
  Future<Uint8List> encrypt(SyncEnvelope envelope, String passphrase) =>
      inner.encrypt(envelope, passphrase);

  @override
  Future<SyncEnvelope> decrypt(Uint8List bytes, String passphrase) async {
    final envelope = await inner.decrypt(bytes, passphrase);
    onDecrypt?.call();
    return envelope;
  }

  @override
  Future<String> fingerprint(Map<SyncCategory, List<SyncRecord>> records) =>
      inner.fingerprint(records);

  @override
  Future<Uint8List> discoveryKey(String passphrase) =>
      inner.discoveryKey(passphrase);

  @override
  Future<void> dispose() => inner.dispose();
}

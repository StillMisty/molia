import 'package:flutter_test/flutter_test.dart';
import 'package:molia/data/sync/sync_fingerprint.dart';
import 'package:molia/data/sync/sync_round_exchange.dart';
import 'package:molia/data/sync/sync_round_report.dart';
import 'package:molia/data/sync/sync_round_types.dart';
import 'package:molia/domain/models/device_sync.dart';
import 'package:molia/domain/ports/sync_transport.dart';

import 'support/sync_test_support.dart';

/// 轮次拆分模块的纯计算用例：五态 / 错误选择、拉取计划、外发增量与
/// anti-entropy 选择、指纹复用条件与 ack / 裁剪选择。整轮语义仍由引擎与
/// 阶段测试覆盖，这里直接钉住各协作者的边界输入输出。
void main() {
  test('SyncRoundPulled 旧 entries 构造与类型化载荷视图互转', () {
    const envelope = SyncEnvelope(deviceId: 'devB', producedAt: 0);
    const legacy = SyncRoundPulled(
      entries: [('', envelope), ('lan', envelope)],
      fullFor: {},
      inboundSnapshot: [],
      pullContact: false,
    );
    expect(legacy.payloads, hasLength(2));
    expect(legacy.payloads[0].transport, isNull);
    expect(legacy.payloads[1].transport, 'lan');
    expect(legacy.entries.map((item) => item.$1), ['', 'lan']);

    const typed = SyncRoundPulled.payloads(
      payloads: [
        SyncRoundPayload.inbound(envelope),
        SyncRoundPayload(envelope: envelope, transport: 'lan'),
      ],
      fullFor: {},
      inboundSnapshot: [],
      pullContact: false,
    );
    expect(typed.entries.map((item) => item.$1), ['', 'lan']);
    expect(typed.entries[0].$2, same(envelope));
  });

  test('拉取计划：名册游标 / 强制全量 / 未知名册对端补齐', () {
    final plan = buildSyncPullPlan(
      peers: const [
        SyncPeerState(deviceId: 'devB', cursorSeq: 3),
        SyncPeerState(deviceId: 'devC', cursorSeq: 1),
        SyncPeerState(deviceId: ''),
      ],
      fullPeers: const {'devB', 'devNew'},
      forceDiscovery: true,
    );

    expect(plan.forceDiscovery, isTrue);
    expect(plan.cursorFor('devB'), 3);
    expect(plan.forcesFull('devB'), isTrue);
    expect(plan.cursorFor('devC'), 1);
    expect(plan.forcesFull('devC'), isFalse);
    expect(plan.cursorFor('devNew'), SyncPullRequest.noCursor);
    expect(plan.forcesFull('devNew'), isTrue);
    expect(plan.peers.containsKey(''), isFalse);
  });

  test('拉取计划：普通轮只单播已知候选', () {
    final plan = buildSyncPullPlan(
      peers: const [SyncPeerState(deviceId: 'devB', cursorSeq: 2)],
    );
    expect(plan.forceDiscovery, isFalse);
    expect(plan.peers.keys, ['devB']);
  });

  test('指纹复用条件逐项判定', () {
    bool reusable({
      bool hasJournal = true,
      String? previousSnapshotId = 'snap',
      int? previousSnapshotHead = 5,
      int journalHead = 5,
      int applied = 0,
      int refreshedCount = 3,
      int prunedCount = 3,
    }) => isSyncSnapshotFingerprintReusable(
      hasJournal: hasJournal,
      previousSnapshotId: previousSnapshotId,
      previousSnapshotHead: previousSnapshotHead,
      journalHead: journalHead,
      applied: applied,
      refreshedCount: refreshedCount,
      prunedCount: prunedCount,
    );

    expect(reusable(), isTrue);
    expect(reusable(hasJournal: false), isFalse);
    expect(reusable(previousSnapshotId: null), isFalse);
    expect(reusable(previousSnapshotHead: 4), isFalse);
    expect(reusable(journalHead: 6), isFalse);
    expect(reusable(applied: 1), isFalse);
    expect(reusable(refreshedCount: 3, prunedCount: 2), isFalse);
  });

  test('五态判定：优先级与成功面边界', () {
    SyncOutcome resolve({
      bool anyTransport = true,
      bool contact = true,
      bool pullContact = false,
      int failed = 0,
      int succeededPulls = 0,
      int succeededPushes = 0,
      int applied = 0,
      bool localChanged = false,
    }) => resolveSyncRoundOutcome(
      anyTransport: anyTransport,
      contact: contact,
      pullContact: pullContact,
      failed: failed,
      succeededPulls: succeededPulls,
      succeededPushes: succeededPushes,
      applied: applied,
      localChanged: localChanged,
    );

    expect(resolve(anyTransport: false), SyncOutcome.noPeers);
    expect(resolve(contact: false), SyncOutcome.noPeers);
    expect(resolve(), SyncOutcome.noChanges);
    expect(resolve(localChanged: true), SyncOutcome.ok);
    expect(resolve(applied: 1), SyncOutcome.ok);
    expect(resolve(failed: 1), SyncOutcome.failed);
    expect(resolve(failed: 1, pullContact: true), SyncOutcome.partial);
    expect(resolve(failed: 1, succeededPulls: 1), SyncOutcome.partial);
    expect(resolve(failed: 1, succeededPushes: 1), SyncOutcome.partial);
    expect(resolve(failed: 1, applied: 1), SyncOutcome.partial);
  });

  test('报告投影：noPeers 不吞传输级错误，failed 回退到全不可达原因', () {
    final noPeersAccumulator = SyncTransportAccumulator('lan', enabled: true)
      ..running = false
      ..error = const SyncIssue(code: SyncIssueCode.broadcastUnavailable);
    final noPeers = projectSyncRoundResult(
      accumulators: [noPeersAccumulator],
      remoteRecords: const {},
      applied: 0,
      applyFailures: 0,
      succeededPushes: 0,
      localChanged: false,
      pullContact: false,
    );
    expect(noPeers.outcome, SyncOutcome.noPeers);
    expect(noPeers.error?.code, SyncIssueCode.broadcastUnavailable);

    final failedAccumulator = SyncTransportAccumulator('lan', enabled: true)
      ..running = true
      ..failedPulls = 1;
    final failed = projectSyncRoundResult(
      accumulators: [failedAccumulator],
      remoteRecords: const {},
      applied: 0,
      applyFailures: 0,
      succeededPushes: 0,
      localChanged: false,
      pullContact: false,
    );
    expect(failed.outcome, SyncOutcome.failed);
    expect(failed.error?.code, SyncIssueCode.allPeersUnreachable);
    expect(failed.error?.args, {'transport': 'lan'});
  });

  test('报告投影：应用失败原因与远端记录计数', () {
    final accumulator = SyncTransportAccumulator('lan', enabled: true)
      ..running = true
      ..pulled = 1
      ..peersSeen = 1;
    final projection = projectSyncRoundResult(
      accumulators: [accumulator],
      remoteRecords: {
        SyncCategory.settings: const [
          SyncRecord(
            key: 'theme_mode',
            version: SyncVersion(physical: 1000, deviceId: 'devB'),
          ),
        ],
      },
      applied: 0,
      applyFailures: 1,
      succeededPushes: 0,
      localChanged: false,
      pullContact: true,
    );
    expect(projection.outcome, SyncOutcome.partial);
    expect(projection.error?.code, SyncIssueCode.applyFailed);
    expect(projection.remoteCount, 1);
    expect(projection.transports.single.pulled, 1);
  });

  test('acks / minAck：跳过未消费与失联对端', () {
    final acks = syncPeerAcks(const [
      SyncPeerState(deviceId: 'fresh', cursorSeq: -1),
      SyncPeerState(deviceId: 'zero', cursorSeq: 0),
      SyncPeerState(deviceId: 'adv', cursorSeq: 4),
    ]);
    expect(acks, {'zero': 0, 'adv': 4});

    final now = SyncPeerState.lostThresholdMs + 1000;
    final minAck = minPeerAck(
      nowMs: now,
      peers: [
        const SyncPeerState(deviceId: 'unacked', ackedSeq: -1),
        const SyncPeerState(deviceId: 'lost', lastSuccessAt: 1, ackedSeq: 0),
        SyncPeerState(deviceId: 'ok', lastSuccessAt: now, ackedSeq: 5),
      ],
    );
    expect(minAck, 5, reason: '未 ack 与失联对端不钉住裁剪');
    expect(minPeerAck(peers: const [], nowMs: now), isNull);
  });

  test('日志窗口 envelope：窗口读取之后才取日志头，窗口尾不越过头部', () async {
    final journal = _WindowJournal(
      head: 3,
      headOnWindow: 7,
      entries: const [
        SyncJournalEntry(
          seq: 2,
          category: SyncCategory.settings,
          record: SyncRecord(
            key: 'a',
            version: SyncVersion(physical: 1, deviceId: 'devA'),
          ),
        ),
        SyncJournalEntry(
          seq: 3,
          category: SyncCategory.settings,
          record: SyncRecord(
            key: 'b',
            version: SyncVersion(physical: 2, deviceId: 'devA'),
          ),
        ),
      ],
    );

    final envelope = await buildSyncJournalWindowEnvelope(
      journal: journal,
      since: 1,
      baseSeq: 1,
      deviceId: 'devA',
      deviceName: 'A',
      producedAt: 42,
      snapshotId: 'snap',
      acks: const {'devB': 3},
      categories: const ['settings'],
    );

    expect(envelope.journalHead, 7, reason: '头部在窗口读取后取得，包含窗口读取期间写入的条目');
    expect(envelope.journalHead, greaterThanOrEqualTo(envelope.windowEnd));
    expect(envelope.windowEnd, 3);
  });

  test('增量 envelope：按 baseSeq 取窗口、沿用身份并取窗口后的日志头', () async {
    final journal = _WindowJournal(
      head: 5,
      headOnWindow: 6,
      entries: const [
        SyncJournalEntry(
          seq: 2,
          category: SyncCategory.settings,
          record: SyncRecord(
            key: 'a',
            version: SyncVersion(physical: 1, deviceId: 'devA'),
          ),
        ),
        SyncJournalEntry(
          seq: 3,
          category: SyncCategory.settings,
          record: SyncRecord(
            key: 'b',
            version: SyncVersion(physical: 2, deviceId: 'devA'),
          ),
        ),
      ],
    );
    const outgoing = SyncEnvelope(
      deviceId: 'devA',
      deviceName: 'A',
      producedAt: 42,
      snapshotId: 'snap',
      journalHead: 1,
      baseSeq: 1,
      acks: {'devB': 3},
      categories: ['settings'],
    );

    final delta = await buildSyncDeltaEnvelope(journal, outgoing);
    expect(delta.isDelta, isTrue);
    expect(delta.deviceId, 'devA');
    expect(delta.deviceName, 'A');
    expect(delta.producedAt, 42);
    expect(delta.snapshotId, 'snap');
    expect(delta.journalHead, 6, reason: '不沿用外发快照里的旧头部，改取窗口读取后的日志头');
    expect(delta.journalHead, isNot(outgoing.journalHead));
    expect(delta.baseSeq, 1);
    expect(delta.windowStart, 2);
    expect(delta.windowEnd, 3);
    expect(delta.journal!.map((entry) => entry.seq), [2, 3]);
    expect(delta.acks, {'devB': 3});
    expect(delta.categories, ['settings']);
  });

  test('anti-entropy：只比较共享类别，并按节流跳过刚拉过的对端', () async {
    final local = {
      SyncCategory.settings: const [
        SyncRecord(
          key: 'theme_mode',
          version: SyncVersion(physical: 1000, deviceId: 'devA'),
          data: {'v': 'dark'},
        ),
      ],
    };
    final localFingerprint = syncFingerprint(local);
    final now = 1000000;
    const interval = 600000;

    final selected = await selectAntiEntropyPeers(
      peers: const [
        SyncPeerState(
          deviceId: 'match',
          snapshotId: '',
          categories: ['settings'],
        ),
        SyncPeerState(
          deviceId: 'throttled',
          snapshotId: 'other',
          categories: ['settings'],
          fullPulledAt: 900000,
        ),
        SyncPeerState(
          deviceId: 'different',
          snapshotId: 'other',
          categories: ['settings'],
        ),
      ],
      local: local,
      categories: const {SyncCategory.settings},
      clock: () => now,
      antiEntropyIntervalMs: interval,
      tombstoneRetentionMs: 1000,
      fingerprintOf: (records) async => syncFingerprint(records),
    );
    expect(selected, {'different'});

    final same = await selectAntiEntropyPeers(
      peers: [
        SyncPeerState(
          deviceId: 'same',
          snapshotId: localFingerprint,
          categories: const ['settings'],
        ),
      ],
      local: local,
      categories: const {SyncCategory.settings},
      clock: () => now,
      antiEntropyIntervalMs: interval,
      tombstoneRetentionMs: 1000,
      fingerprintOf: (records) async => syncFingerprint(records),
    );
    expect(same, isEmpty);

    final unshared = await syncFingerprintDiffers(
      peerSnapshotId: 'other',
      peerCategories: const ['history'],
      local: local,
      categories: const {SyncCategory.settings},
      nowMs: now,
      tombstoneRetentionMs: 1000,
      fingerprintOf: (records) async => syncFingerprint(records),
    );
    expect(unshared, isFalse, reason: '对端类别不在本机共享集合内不判分歧');
  });
}

class _WindowJournal extends FakeJournalStore {
  _WindowJournal({
    required super.head,
    required this.entries,
    this.headOnWindow,
  });

  final List<SyncJournalEntry> entries;

  /// 模拟窗口读取期间追加日志：读完窗口后头部前进到该值。
  final int? headOnWindow;

  @override
  Future<List<SyncJournalEntry>> window({int since = -1, int limit = 0}) async {
    final headOnWindow = this.headOnWindow;
    if (headOnWindow != null) head = headOnWindow;
    final result = [
      for (final entry in entries)
        if (entry.seq > since) entry,
    ];
    return limit > 0 && result.length > limit
        ? result.sublist(0, limit)
        : result;
  }
}

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:molia/data/sync/adapters/ai_dj_sync_adapter.dart';
import 'package:molia/data/sync/sync_book.dart';
import 'package:molia/data/sync/sync_journal.dart';
import 'package:molia/data/sync/sync_stamp_book.dart';
import 'package:molia/domain/models/ai_dj.dart';
import 'package:molia/domain/models/device_sync.dart';
import 'package:molia/services/ai/ai_recommendation_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// AI 推荐历史适配器：批次记录 / active 指针 / 本地删除墓碑 / 远端应用 /
/// 内容未变不追加日志。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SharedPreferences prefs;
  late AiRecommendationStore store;
  late Directory tempDir;
  late SyncStampBook stamps;
  late _RecordingJournal journal;
  late AiDjSyncAdapter adapter;
  var now = 1000;
  var reapplied = 0;
  var localChanges = 0;

  StoredAiBatch batch(String id, {String title = 'Song'}) => StoredAiBatch(
    id: id,
    items: [
      StoredAiBatchItem(
        sourceKey: 'wy',
        songId: id,
        title: title,
        artist: 'Artist',
        album: 'Album',
        reason: 'reason',
        raw: const {'songmid': 'x'},
      ),
    ],
    unresolved: const [],
    generatedAt: DateTime.fromMillisecondsSinceEpoch(now),
    origin: AiDjOrigin.refresh,
  );

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    tempDir = await Directory.systemTemp.createTemp('molia-ai-sync-');
    now = 1000;
    reapplied = 0;
    localChanges = 0;
    store = AiRecommendationStore(
      preferences: prefs,
      clock: () => DateTime.fromMillisecondsSinceEpoch(now),
      directoryProvider: () async => tempDir,
    );
    store.onLocalChange = () => localChanges++;
    stamps = SyncStampBook(
      clock: () => now,
      deviceId: () => 'devA',
      onChanged: () {},
    );
    journal = _RecordingJournal();
    adapter = AiDjSyncAdapter(
      store: store,
      state: stamps,
      journal: journal,
      onApplied: () async => reapplied++,
    );
  });

  tearDown(() async {
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  test('首次收集：批次 + active 指针，变化追加日志；内容未变不重复追加', () async {
    await store.saveBatch(batch('b1'), makeActive: true);

    final first = (await adapter.collect())[SyncCategory.aiDj]!;
    expect(first, hasLength(2));
    final byKey = {for (final record in first) record.key: record};
    expect(byKey['b1']!.deleted, isFalse);
    expect(byKey['b1']!.data!['id'], 'b1');
    expect(byKey[SyncRecordKeys.activeAiBatchKey]!.data, {'id': 'b1'});
    expect(journal.changes, hasLength(2), reason: '本地新增批次与 active 都要外发');
    expect(
      stamps.table(SyncStampTableKind.aiBatches).stamps['b1']!.hash,
      isNotEmpty,
    );

    journal.changes.clear();
    final second = (await adapter.collect())[SyncCategory.aiDj]!;
    expect(second, hasLength(2));
    expect(journal.changes, isEmpty, reason: '哈希未变不应重复追加增量');
  });

  test('本地删除：生成墓碑并清空 active', () async {
    await store.saveBatch(batch('b1'), makeActive: true);
    await adapter.collect();
    journal.changes.clear();

    await store.deleteBatch('b1');
    expect(localChanges, 2, reason: '本地保存 / 删除都应触发同步触发钩子');

    final records = (await adapter.collect())[SyncCategory.aiDj]!;
    final byKey = {for (final record in records) record.key: record};
    expect(byKey['b1']!.deleted, isTrue);
    expect(byKey[SyncRecordKeys.activeAiBatchKey]!.data, {'id': null});
    expect(journal.changes, hasLength(2));
  });

  test('远端应用：写入批次与 active，登记远端版本，不触本地变更回调', () async {
    final remote = batch('remote');
    final record = SyncRecord(
      key: 'remote',
      version: const SyncVersion(physical: 2000, deviceId: 'devB'),
      data: remote.toJson(),
    );
    final active = SyncRecord(
      key: SyncRecordKeys.activeAiBatchKey,
      version: const SyncVersion(physical: 2001, deviceId: 'devB'),
      data: const {'id': 'remote'},
    );

    final outcome = await adapter.apply({
      SyncCategory.aiDj: [record, active],
    });
    expect(outcome.applied, 2);
    expect(outcome.skipped, 0);
    expect(reapplied, 1);
    expect(localChanges, 0, reason: '远端应用不能形成同步回环');

    final index = await store.loadIndex();
    expect(index.entries.single.id, 'remote');
    expect(index.activeBatchId, 'remote');
    expect(await store.loadBatch('remote'), isNotNull);
    expect(
      stamps.table(SyncStampTableKind.aiBatches).stamps['remote']!.version,
      const SyncVersion(physical: 2000, deviceId: 'devB'),
    );
    expect(
      stamps.table(SyncStampTableKind.aiBatches).active!.version,
      const SyncVersion(physical: 2001, deviceId: 'devB'),
    );

    journal.changes.clear();
    final collected = (await adapter.collect())[SyncCategory.aiDj]!;
    expect(
      {for (final item in collected) item.key: item.version}['remote'],
      const SyncVersion(physical: 2000, deviceId: 'devB'),
    );
    expect(journal.changes, isEmpty, reason: '远端落地的内容不应再当成本地变更');
  });

  test('远端墓碑：删除本地批次并登记墓碑，后续轮次继续外发', () async {
    await store.saveBatch(batch('b1'), makeActive: true);
    await adapter.collect();
    journal.changes.clear();

    final version = const SyncVersion(physical: 3000, deviceId: 'devB');
    final outcome = await adapter.apply({
      SyncCategory.aiDj: [SyncRecord.tombstone(key: 'b1', version: version)],
    });
    expect(outcome.applied, 1);
    expect((await store.loadIndex()).entries, isEmpty);
    expect(
      stamps.table(SyncStampTableKind.aiBatches).tombstones['b1']!.version,
      version,
    );
    expect(stamps.table(SyncStampTableKind.aiBatches).stamps, isEmpty);

    final records = (await adapter.collect())[SyncCategory.aiDj]!;
    final gone = records.singleWhere((record) => record.key == 'b1');
    expect(gone.deleted, isTrue);
    expect(gone.version, version);
    expect(
      journal.changes,
      hasLength(1),
      reason: '墓碑本身已登记；只有 active 因批次消失回退 null 是新变化',
    );
    expect(journal.changes.single.record.key, SyncRecordKeys.activeAiBatchKey);
    expect(journal.changes.single.record.data, {'id': null});
  });

  test('远端旧批次不复活本地已删除批次；更新版本落地并清墓碑', () async {
    await store.saveBatch(batch('b1'), makeActive: true);
    final beforeDelete = (await adapter.collect())[SyncCategory.aiDj]!;
    final oldLive = beforeDelete.firstWhere((record) => record.key == 'b1');
    journal.changes.clear();

    now = 2000;
    await store.deleteBatch('b1');
    await adapter.collect();
    final table = stamps.table(SyncStampTableKind.aiBatches);
    final tombstone = table.tombstones['b1']!;
    expect(tombstone.version.isNewerThan(oldLive.version), isTrue);

    // 旧备份 / 全量快照携带删除前版本：不落地、不清墓碑。
    final stale = await adapter.apply({
      SyncCategory.aiDj: [oldLive],
    });
    expect(stale.applied, 0);
    expect(stale.skipped, 1);
    expect((await store.loadIndex()).entries, isEmpty);
    expect(table.tombstones.containsKey('b1'), isTrue);

    // 同版本也不算更新：仍被本地墓碑拦截。
    final same = await adapter.apply({
      SyncCategory.aiDj: [
        SyncRecord(
          key: 'b1',
          version: tombstone.version,
          data: batch('b1').toJson(),
        ),
      ],
    });
    expect(same.applied, 0);
    expect(same.skipped, 1);

    // 更新版本：落地并清除墓碑。
    final newer = SyncVersion(
      physical: tombstone.version.physical + 1000,
      deviceId: 'devB',
    );
    final revived = await adapter.apply({
      SyncCategory.aiDj: [
        SyncRecord(
          key: 'b1',
          version: newer,
          data: batch('b1', title: '复活标题').toJson(),
        ),
      ],
    });
    expect(revived.applied, 1);
    expect(revived.skipped, 0);
    expect((await store.loadIndex()).entries.single.id, 'b1');
    expect((await store.loadBatch('b1'))!.items.single.title, '复活标题');
    expect(table.stamps['b1']!.version, newer);
    expect(table.tombstones.containsKey('b1'), isFalse);
  });

  test('远端墓碑 LWW：较旧墓碑不删较新本地批次，较新墓碑删除并登记', () async {
    await store.saveBatch(batch('b1'), makeActive: true);
    await adapter.collect();
    final table = stamps.table(SyncStampTableKind.aiBatches);
    final localVersion = table.stamps['b1']!.version;

    final staleVersion = SyncVersion(
      physical: localVersion.physical - 100,
      deviceId: 'devB',
    );
    var outcome = await adapter.apply({
      SyncCategory.aiDj: [
        SyncRecord.tombstone(
          key: 'b1',
          version: staleVersion,
          deletedAt: staleVersion.physical,
        ),
      ],
    });
    expect(outcome.applied, 0);
    expect(outcome.skipped, 1);
    expect((await store.loadIndex()).entries.single.id, 'b1');
    expect(table.stamps['b1']!.version, localVersion);
    expect(table.tombstones.containsKey('b1'), isFalse);

    final newer = SyncVersion(
      physical: localVersion.physical + 1000,
      deviceId: 'devB',
    );
    outcome = await adapter.apply({
      SyncCategory.aiDj: [
        SyncRecord.tombstone(
          key: 'b1',
          version: newer,
          deletedAt: newer.physical,
        ),
      ],
    });
    expect(outcome.applied, 1);
    expect(outcome.skipped, 0);
    expect((await store.loadIndex()).entries, isEmpty);
    expect(table.stamps.containsKey('b1'), isFalse);
    expect(table.tombstones['b1']!.version, newer);

    // 删除之后陈旧 live 记录不复活。
    outcome = await adapter.apply({
      SyncCategory.aiDj: [
        SyncRecord(
          key: 'b1',
          version: localVersion,
          data: batch('b1').toJson(),
        ),
      ],
    });
    expect(outcome.applied, 0);
    expect(outcome.skipped, 1);
    expect((await store.loadIndex()).entries, isEmpty);
  });

  test('同版本批次：内容一致幂等跳过，内容不同按权威视图修回', () async {
    final version = const SyncVersion(physical: 2000, deviceId: 'devB');
    final remote = SyncRecord(
      key: 'b1',
      version: version,
      data: batch('b1', title: '原标题').toJson(),
    );
    expect(
      (await adapter.apply({
        SyncCategory.aiDj: [remote],
      })).applied,
      1,
    );
    final again = await adapter.apply({
      SyncCategory.aiDj: [remote],
    });
    expect(again.applied, 0);
    expect(again.skipped, 1);

    final repaired = await adapter.apply({
      SyncCategory.aiDj: [
        SyncRecord(
          key: 'b1',
          version: version,
          data: batch('b1', title: '修回标题').toJson(),
        ),
      ],
    });
    expect(repaired.applied, 1);
    expect((await store.loadBatch('b1'))!.items.single.title, '修回标题');
  });

  test('远端 active 指针 LWW：较旧版本不覆盖本地较新指针', () async {
    await store.saveBatch(batch('b1'), makeActive: true);
    await adapter.collect();
    final table = stamps.table(SyncStampTableKind.aiBatches);
    final localActive = table.active!;

    final stale = await adapter.apply({
      SyncCategory.aiDj: [
        SyncRecord(
          key: SyncRecordKeys.activeAiBatchKey,
          version: SyncVersion(
            physical: localActive.version.physical - 100,
            deviceId: 'devB',
          ),
          data: const {'id': null},
        ),
      ],
    });
    expect(stale.applied, 0);
    expect(stale.skipped, 1);
    expect((await store.loadIndex()).activeBatchId, 'b1');
    expect(table.active!.version, localActive.version);
  });

  test('类别未请求：立即返回空，不读历史', () async {
    await store.saveBatch(batch('b1'), makeActive: true);
    final records = await adapter.collectForCategories({SyncCategory.settings});
    expect(records, isEmpty);
    expect(journal.changes, isEmpty);
  });

  test('损坏记录：跳过且不写回；首次空 active 用零值戳', () async {
    final empty = (await adapter.collect())[SyncCategory.aiDj]!;
    final active = empty.single;
    expect(active.key, SyncRecordKeys.activeAiBatchKey);
    expect(active.version, SyncVersion.zero);
    expect(journal.changes, isEmpty);

    final outcome = await adapter.apply({
      SyncCategory.aiDj: [
        SyncRecord(
          key: 'bad',
          version: const SyncVersion(physical: 4000, deviceId: 'devB'),
          data: const {},
        ),
      ],
    });
    expect(outcome.applied, 0);
    expect(outcome.skipped, 1);
  });
}

class _RecordingJournal implements SyncJournalAppender {
  final List<SyncJournalChange> changes = [];

  @override
  Future<List<int>> appendAll(Iterable<SyncJournalChange> changes) async {
    final list = changes.toList();
    this.changes.addAll(list);
    return [for (var i = 0; i < list.length; i++) i];
  }
}

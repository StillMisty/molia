import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:molia/data/molia_database.dart';
import 'package:molia/data/play_statistics_repository.dart';
import 'package:molia/data/stats_payload_codec.dart';
import 'package:molia/data/sync/adapters/change_detecting_adapter.dart';
import 'package:molia/data/sync/adapters/statistics_sync_adapter.dart';
import 'package:molia/data/sync/statistics_export_codec.dart';
import 'package:molia/data/sync/sync_journal.dart';
import 'package:molia/data/sync/statistics_sync_store.dart';
import 'package:molia/domain/models/device_sync.dart';
import 'package:molia/domain/models/play_statistics.dart';
import 'package:molia/domain/ports/statistics_sync_store.dart';

import 'support/sync_test_support.dart';

import 'support/memory_database.dart';

/// 听歌统计同步存储测试：首次导出 / 本地曲目过滤 /
/// 版本与内容时间分离 / 应用幂等 / 导出缓存。
void main() {
  late MoliaDatabase db;
  late SqliteStatisticsSyncStore store;
  late PlayStatisticsRepository repository;
  late QueryCounter counter;
  var clock = 1000;

  setUp(() {
    clock = 1000;
    counter = QueryCounter();
    db = openMemoryDatabase(interceptor: counter);
    store = testStatisticsSyncStore(
      () => db,
      clock: () => clock,
      deviceId: 'devA',
    );
    repository = PlayStatisticsRepository(
      databaseProvider: () => db,
      clock: () => clock,
      statisticsSync: store,
    );
  });

  tearDown(() async {
    await repository.dispose();
    await db.close();
  });

  Future<int> play({
    String sourceKey = 'wy',
    String songId = 's1',
    String title = 'Song',
    Map<String, dynamic> raw = const {},
    int startedAt = 1000,
    int endedAt = 61000,
    int listenedMs = 60000,
  }) async {
    final id = await repository.startEvent(
      sourceKey: sourceKey,
      songId: songId,
      title: title,
      raw: raw,
      startedAt: startedAt,
    );
    await repository.finishEvent(
      id,
      reason: PlayEventEndReason.completed,
      listenedMs: listenedMs,
      maxPositionMs: listenedMs,
      endedAt: endedAt,
    );
    return id;
  }

  test('首次收尾：导出带 syncKey / 设备戳 / 自包含内容，指纹随收尾推进', () async {
    final id = await repository.startEvent(
      sourceKey: 'wy',
      songId: 's1',
      title: '歌曲一',
      raw: const {'id': 's1'},
      startedAt: 1000,
    );
    final beforeFinish = await store.syncFingerprint();
    await repository.touchEvent(id, listenedMs: 5000, maxPositionMs: 5000);
    expect(
      await store.syncFingerprint(),
      beforeFinish,
      reason: '进行中事件不导出，不影响指纹',
    );

    await repository.finishEvent(
      id,
      reason: PlayEventEndReason.completed,
      listenedMs: 60000,
      maxPositionMs: 60000,
      endedAt: 61000,
    );
    expect(await store.syncFingerprint(), isNot(beforeFinish));

    final exported = await store.syncExportEvents();
    expect(exported, hasLength(1));
    final event = exported.single;
    expect(event.syncKey, isNotEmpty);
    expect(event.version.deviceId, 'devA');
    expect(event.version.physical, 1000);
    expect(event.sourceKey, 'wy');
    expect(event.songId, 's1');
    expect(event.endedAt, 61000);
    expect(event.raw, '{"id":"s1"}');
    expect(event.toData().containsKey('id'), isFalse, reason: '本机行 id 不出本机');
    expect(event.toData()['syncKey'], event.syncKey);

    // 事件行的同步列由写入点落库（仓库不再自己拼 syncKey / 来源设备）。
    final row = (await tableRows(db, 'play_events')).single;
    expect(row['syncKey'], event.syncKey);
    expect(row['originDeviceId'], 'devA');

    // 指纹未变时导出复用同一列表实例（缓存命中不读全表）。
    expect(identical(await store.syncExportEvents(), exported), isTrue);
  });

  test('本地下载曲目：导出与应用两侧都过滤', () async {
    await play(sourceKey: 'local', songId: 'wy:9', title: '本地下载');
    await play(sourceKey: 'wy', songId: 's1', title: '在线歌曲');

    final exported = await store.syncExportEvents();
    expect(exported, hasLength(1));
    expect(exported.single.sourceKey, 'wy');

    // 对端收到 local 事件也忽略（防御：异常或外来数据）。
    final result = await store.syncApplyEvents([
      const StatisticsSyncEvent(
        syncKey: 'remote-local',
        version: SyncVersion(physical: 9000, deviceId: 'devB'),
        sourceKey: 'local',
        songId: 'wy:9',
        title: '本地下载',
        startedAt: 1000,
        endedAt: 2000,
      ),
    ]);
    expect(result.applied, 0);
    expect(result.skipped, 1);
    expect(
      await tableRows(db, 'play_events'),
      hasLength(2),
      reason: '本地事件仍在，但远端 local 记录不落地',
    );
  });

  test('版本与内容时间分离：endedAt 更大但版本更旧的事件不覆盖', () async {
    final id = await play(songId: 'same', title: '本机', listenedMs: 60000);
    final localKey =
        (await db
                    .customSelect(
                      'SELECT syncKey FROM play_events WHERE id = ?',
                      variables: [Variable.withInt(id)],
                    )
                    .getSingle())
                .data['syncKey']
            as String;

    // 更旧版本 + 更大的内容时间：按版本应跳过。
    final older = await store.syncApplyEvents([
      StatisticsSyncEvent(
        syncKey: localKey,
        version: const SyncVersion(physical: 1, deviceId: 'devB'),
        sourceKey: 'wy',
        songId: 'same',
        title: '远端旧版本',
        startedAt: 9000,
        endedAt: 999999,
        listenedMs: 1,
      ),
    ]);
    expect(older, (applied: 0, skipped: 1));
    var row =
        (await db
                .customSelect(
                  'SELECT endedAt, listenedMs, versionPhysical FROM play_events '
                  'WHERE syncKey = ?',
                  variables: [Variable.withString(localKey)],
                )
                .getSingle())
            .data;
    expect(row['endedAt'], 61000);
    expect(row['listenedMs'], 60000);

    // 更新版本 + 更小的内容时间：版本胜出，内容时间只是字段。
    final newer = await store.syncApplyEvents([
      StatisticsSyncEvent(
        syncKey: localKey,
        version: const SyncVersion(physical: 2000, deviceId: 'devB'),
        sourceKey: 'wy',
        songId: 'same',
        title: '远端新版本',
        startedAt: 9000,
        endedAt: 5000,
        listenedMs: 123,
      ),
    ]);
    expect(newer, (applied: 1, skipped: 0));
    row =
        (await db
                .customSelect(
                  'SELECT endedAt, listenedMs, versionPhysical FROM play_events '
                  'WHERE syncKey = ?',
                  variables: [Variable.withString(localKey)],
                )
                .getSingle())
            .data;
    expect(row['endedAt'], 5000);
    expect(row['listenedMs'], 123);
    expect(row['versionPhysical'], 2000);
  });

  test('释放导出缓存：幂等，下一次导出重新全量读取', () async {
    await play(raw: const {'id': 's1'});

    final first = await store.syncExportEvents();
    expect(first.single.raw, '{"id":"s1"}');

    store
      ..releaseExportCaches()
      ..releaseExportCaches();
    final second = await store.syncExportEvents();
    expect(second, hasLength(1));
    expect(second.single.raw, '{"id":"s1"}');
    expect(identical(second, first), isFalse, reason: '缓存已释放，重新读库');
    expect(identical(await store.syncExportEvents(), second), isTrue);
  });

  test('释放与在途全量加载并发：结果仍完整，旧任务不回填缓存', () async {
    await play(raw: const {'id': 's1'});

    // 全量加载已开始（等待查询），此时托盘隐藏触发释放。
    final pending = store.syncExportEvents();
    store.releaseExportCaches();
    final raced = await pending;
    expect(raced.single.raw, '{"id":"s1"}', reason: '在途调用仍拿到完整列表');

    final next = await store.syncExportEvents();
    expect(next.single.raw, '{"id":"s1"}');
    expect(identical(next, raced), isFalse, reason: '释放前开始的加载不把结果写回缓存');
  });

  test('应用同一远端事件两次：第二次幂等跳过，行数不增', () async {
    const event = StatisticsSyncEvent(
      syncKey: 'remote-1',
      version: SyncVersion(physical: 9000, deviceId: 'devB'),
      sourceKey: 'wy',
      songId: 'remote',
      title: '远端歌曲',
      raw: '{"v":1}',
      startedAt: 100,
      endedAt: 200,
      listenedMs: 100,
      maxPositionMs: 100,
      endReason: 'completed',
    );

    final first = await store.syncApplyEvents([event]);
    expect(first, (applied: 1, skipped: 0));
    final second = await store.syncApplyEvents([event]);
    expect(second, (applied: 0, skipped: 1));
    expect(await tableRows(db, 'play_events'), hasLength(1));
    expect(await tableRows(db, 'play_tracks'), hasLength(1));

    final exported = await store.syncExportEvents();
    expect(exported.single.syncKey, 'remote-1');
  });

  test('空库导出为空列表', () async {
    expect(await store.syncExportEvents(), isEmpty);
    expect(await store.syncExportEvents(), isEmpty, reason: '缓存空列表也稳定');
  });

  test('带 raw / gzip 载荷往返：导出事件按曲共享解码后的 JSON 文本', () async {
    const payload = {
      'id': 'song-gzip',
      'title': '中文 & 符号',
      'nested': [1, 2, 3],
      'long': 'payload-1234567890',
    };
    await play(songId: 'gzip-1', title: '压缩载荷', raw: payload);

    final event = (await store.syncExportEvents()).single;
    expect(jsonDecode(event.raw), payload);
    expect(event.raw, jsonEncode(payload));

    // 导出缓存增量更新后重新导出，载荷仍一致。
    final id2 = await repository.startEvent(
      sourceKey: 'wy',
      songId: 'gzip-2',
      title: '第二条',
      raw: const {'id': 'second'},
      startedAt: 2000,
    );
    await repository.finishEvent(
      id2,
      reason: PlayEventEndReason.completed,
      listenedMs: 1000,
      maxPositionMs: 1000,
      endedAt: 3000,
    );
    final all = await store.syncExportEvents();
    expect(all, hasLength(2));
    expect(all.map((event) => event.songId), ['gzip-1', 'gzip-2']);
    expect(jsonDecode(all[0].raw), payload);
    expect(jsonDecode(all[1].raw), const {'id': 'second'});
  });

  test('大队列导出：后台 isolate 结果与 inline 纯函数一致', () async {
    for (var i = 0; i < 120; i++) {
      await insertPlayEvent(
        db,
        songId: 'bulk-$i',
        title: '批量 $i',
        raw: {
          'id': 'bulk-$i',
          'index': i,
          'text': 'payload-$i-${'x' * (i % 17)}',
        },
        startedAt: 1000 + i,
        endedAt: 2000 + i,
        syncKey: 'bulk-sync-$i',
      );
    }
    // 本地下载曲目不导出，但仍在解码行里（与线上过滤口径一致）。
    await insertPlayEvent(
      db,
      sourceKey: 'local',
      songId: 'local-1',
      title: '本地',
      raw: const {'id': 'local'},
      startedAt: 5000,
      endedAt: 6000,
      syncKey: 'local-sync-1',
    );

    final queryRows = await db
        .customSelect('$playEventTrackSelect WHERE e.endedAt IS NOT NULL')
        .get();
    final inline = buildStatisticsExportSnapshot([
      for (final row in queryRows) row.data,
    ]);
    final exported = await store.syncExportEvents();

    expect(exported, hasLength(120));
    expect(
      exported.map((event) => event.toData()).toList(),
      inline.exported.map((event) => event.toData()).toList(),
      reason: 'isolate 解码结果必须与 inline 纯函数逐项一致',
    );
    expect(
      exported.map((event) => event.syncKey),
      isNot(contains('local-sync-1')),
    );
    expect(jsonDecode(exported.first.raw), containsPair('id', 'bulk-0'));
    expect(jsonDecode(exported.last.raw), containsPair('id', 'bulk-119'));
  });

  test('异常 / 空载荷导出为无载荷，不阻断其它行', () async {
    final ids = <String, int>{};
    for (final (index, songId) in [
      'valid',
      'corrupt',
      'plaintext',
      'empty',
    ].indexed) {
      ids[songId] = await insertPlayEvent(
        db,
        songId: songId,
        title: songId,
        raw: {'id': songId},
        startedAt: 1000 + index,
        endedAt: 2000 + index,
        syncKey: '$songId-sync',
      );
    }
    // 四条都已落库且未收尾过滤条件一致。
    expect(ids.values, hasLength(4));

    Future<void> setRaw(String songId, Uint8List? raw) async {
      await db.customUpdate(
        'UPDATE play_tracks SET raw = ? WHERE songId = ?',
        variables: [Variable<Uint8List>(raw), Variable.withString(songId)],
      );
    }

    await setRaw('corrupt', Uint8List.fromList([0x1f, 0x8b, 0x00, 0x00]));
    await setRaw(
      'plaintext',
      Uint8List.fromList(utf8.encode('{"plaintext":true}')),
    );
    await setRaw('empty', null);

    final bySong = {
      for (final event in await store.syncExportEvents()) event.songId: event,
    };
    expect(
      bySong.keys,
      containsAll(['valid', 'corrupt', 'plaintext', 'empty']),
    );
    expect(jsonDecode(bySong['valid']!.raw), const {'id': 'valid'});
    expect(bySong['corrupt']!.raw, '');
    expect(bySong['plaintext']!.raw, '', reason: '非 gzip 字节不做明文兜底');
    expect(bySong['empty']!.raw, '');
  });

  group('批量应用（syncApplyEvents）', () {
    StatisticsSyncEvent remote(
      String syncKey,
      String songId, {
      int physical = 9000,
      String deviceId = 'devB',
      String title = '远端歌曲',
      String raw = '{"v":1}',
      int startedAt = 1000,
      int endedAt = 2000,
      int listenedMs = 100,
    }) => StatisticsSyncEvent(
      syncKey: syncKey,
      version: SyncVersion(physical: physical, deviceId: deviceId),
      sourceKey: 'wy',
      songId: songId,
      title: title,
      raw: raw,
      startedAt: startedAt,
      endedAt: endedAt,
      listenedMs: listenedMs,
      maxPositionMs: listenedMs,
      endReason: 'completed',
    );

    test('新事件落地、同版本修复、较旧忽略与幂等重放', () async {
      final events = [
        for (var i = 0; i < 5; i++)
          remote(
            'bulk-$i',
            'song-$i',
            physical: 9000 + i,
            raw: '{"i":$i}',
            startedAt: 1000 + i,
            endedAt: 2000 + i,
            listenedMs: 100 + i,
          ),
      ];
      expect(await store.syncApplyEvents(events), (applied: 5, skipped: 0));
      expect(await tableRows(db, 'play_events'), hasLength(5));
      expect(await tableRows(db, 'play_tracks'), hasLength(5));

      // 同版本但内容被改写：修复回远端内容。
      final repaired = remote(
        'bulk-0',
        'song-0',
        physical: 9000,
        raw: '{"i":"fixed"}',
        endedAt: 9999,
        listenedMs: 9999,
      );
      expect(await store.syncApplyEvents([repaired]), (applied: 1, skipped: 0));

      // 更旧版本 + 更旧内容时间：忽略，且不改内容行。
      final older = remote(
        'bulk-0',
        'song-0',
        physical: 8000,
        title: '旧标题',
        raw: '{"i":"old"}',
        startedAt: 500,
        endedAt: 1111,
        listenedMs: 1111,
      );
      expect(await store.syncApplyEvents([older]), (applied: 0, skipped: 1));

      // 幂等重放：跳过且不产生写入。
      expect(await store.syncApplyEvents([repaired]), (applied: 0, skipped: 1));

      final eventRow =
          (await db
                  .customSelect(
                    'SELECT endedAt, listenedMs, versionPhysical '
                    'FROM play_events WHERE syncKey = ?',
                    variables: [Variable.withString('bulk-0')],
                  )
                  .getSingle())
              .data;
      expect(eventRow['endedAt'], 9999);
      expect(eventRow['listenedMs'], 9999);
      expect(eventRow['versionPhysical'], 9000);
      final trackRow =
          (await db
                  .customSelect(
                    'SELECT title, updatedAt, raw FROM play_tracks '
                    'WHERE songId = ?',
                    variables: [Variable.withString('song-0')],
                  )
                  .getSingle())
              .data;
      expect(trackRow['title'], '远端歌曲');
      expect(trackRow['updatedAt'], 1000, reason: '旧版本事件的 startedAt 不顶新内容');
      expect(decodeStatsPayload(trackRow['raw']), '{"i":"fixed"}');
      expect(await store.syncExportEvents(), hasLength(5));
    });

    test('同批重复 syncKey / 同曲多事件：按输入顺序折叠成最终状态', () async {
      final events = [
        remote(
          'dup',
          'same',
          physical: 100,
          title: 'v1',
          raw: '{"v":1}',
          startedAt: 100,
          endedAt: 200,
          listenedMs: 200,
        ),
        remote(
          'dup',
          'same',
          physical: 200,
          title: 'v2',
          raw: '',
          startedAt: 150,
          endedAt: 300,
          listenedMs: 300,
        ),
        remote(
          'other',
          'same',
          physical: 100,
          title: 'ignored-old-track',
          raw: '{"v":0}',
          startedAt: 50,
          endedAt: 250,
          listenedMs: 50,
        ),
      ];
      expect(await store.syncApplyEvents(events), (applied: 3, skipped: 0));
      final eventRows = await tableRows(db, 'play_events');
      expect(eventRows, hasLength(2));
      final eventRow = eventRows.firstWhere((row) => row['syncKey'] == 'dup');
      expect(eventRow['startedAt'], 100, reason: 'startedAt 取首次插入值');
      expect(eventRow['endedAt'], 300);
      expect(eventRow['listenedMs'], 300);
      expect(eventRow['versionPhysical'], 200);
      expect(eventRow['originDeviceId'], 'devB');
      final track = (await tableRows(db, 'play_tracks')).single;
      expect(track['title'], 'v2');
      expect(track['updatedAt'], 150);
      expect(
        decodeStatsPayload(track['raw']),
        '{"v":1}',
        reason: '空载荷不覆盖已有 raw',
      );
    });

    test('事务失败整体回滚：事件 / 内容行 / 命中缓存都不落地', () async {
      await db.customStatement(
        "CREATE TRIGGER boom_events BEFORE INSERT ON play_events "
        "WHEN NEW.syncKey = 'boom' "
        "BEGIN SELECT RAISE(ABORT, 'boom'); END",
      );
      final before = await store.syncExportEvents();
      await expectLater(
        store.syncApplyEvents([
          remote('ok-1', 't1', title: 'T1', raw: '{"a":1}'),
          remote('boom', 't2', title: 'T2', raw: '{"a":2}', physical: 9001),
        ]),
        throwsA(anything),
      );
      expect(await tableRows(db, 'play_events'), isEmpty);
      expect(await tableRows(db, 'play_tracks'), isEmpty);
      expect(identical(await store.syncExportEvents(), before), isTrue);
      expect(await store.syncFingerprint(), 'r0');
    });

    test('批量预读 / 批量写：SQL 往返次数不随行数线性增长', () async {
      await db.customSelect('SELECT 1').get(); // 预热建表
      final events = [
        for (var i = 0; i < 80; i++)
          remote(
            'perf-$i',
            'song-${i % 10}',
            physical: 1000 + i,
            title: 'T$i',
            raw: '{"i":$i}',
            startedAt: 1000 + i,
            endedAt: 2000 + i,
          ),
      ];
      counter.reset();
      expect(await store.syncApplyEvents(events), (applied: 80, skipped: 0));
      expect(counter.roundTrips, lessThanOrEqualTo(12));
      expect(counter.batches, greaterThan(0));
      expect(counter.batchedStatements, greaterThanOrEqualTo(90));

      // 幂等重放：事件全部跳过；仅内容行同等时间戳的幂等覆盖走批量写
      // （不逐事件、不逐曲目产生多次往返）。
      counter.reset();
      expect(await store.syncApplyEvents(events), (applied: 0, skipped: 80));
      expect(counter.roundTrips, lessThanOrEqualTo(8));
      expect(counter.batches, lessThanOrEqualTo(1));
      expect(counter.batchedStatements, lessThanOrEqualTo(10));
    });

    test('导出缓存预热后应用 ≤64 条：临时负 id 回查与增量刷新', () async {
      expect(
        await store.syncApplyEvents([
          remote(
            'base',
            'base-song',
            physical: 500,
            title: '基础',
            raw: '{"base":1}',
            startedAt: 100,
            endedAt: 200,
          ),
        ]),
        (applied: 1, skipped: 0),
      );
      final before = await store.syncExportEvents();
      expect(before.map((event) => event.syncKey), ['base']);
      expect(await store.syncFingerprint(), 'r1');

      final added = [
        remote(
          'new-1',
          'song-1',
          physical: 9000,
          title: '新一',
          raw: '{"id":1}',
          startedAt: 1000,
          endedAt: 2000,
        ),
        remote(
          'new-2',
          'song-2',
          physical: 9001,
          title: '新二',
          raw: '{"id":2}',
          startedAt: 1001,
          endedAt: 2001,
        ),
      ];
      expect(await store.syncApplyEvents(added), (applied: 2, skipped: 0));
      expect(await store.syncFingerprint(), 'r2');

      // 新事件（临时负 id）落库后经回查真实 id 增量刷新缓存：
      // 旧行 + 新行顺序、内容与载荷都正确，无需整表重读。
      final after = await store.syncExportEvents();
      expect(identical(before, after), isFalse);
      expect(after.map((event) => event.syncKey), ['base', 'new-1', 'new-2']);
      expect(after.map((event) => event.title), ['基础', '新一', '新二']);
      expect(after.map((event) => event.raw), [
        '{"base":1}',
        '{"id":1}',
        '{"id":2}',
      ]);

      // 缓存增量填充完毕：再次导出复用同一列表实例且不读库。
      counter.reset();
      final again = await store.syncExportEvents();
      expect(identical(again, after), isTrue);
      expect(counter.selects, 0);

      // 幂等重放不推进指纹。
      expect(await store.syncApplyEvents(added), (applied: 0, skipped: 2));
      expect(await store.syncFingerprint(), 'r2');
    });

    test('应用 >64 条触发导出缓存整表失效而非逐行刷新', () async {
      expect(
        await store.syncApplyEvents([
          remote(
            'base',
            'base-song',
            physical: 500,
            title: '基础',
            raw: '{"base":1}',
            startedAt: 100,
            endedAt: 200,
          ),
        ]),
        (applied: 1, skipped: 0),
      );
      final before = await store.syncExportEvents();
      expect(before, hasLength(1));
      expect(await store.syncFingerprint(), 'r1');

      final events = [
        for (var i = 0; i < 65; i++)
          remote(
            'bulk-$i',
            'song-$i',
            physical: 1000 + i,
            title: 'T$i',
            raw: '{"i":$i}',
            startedAt: 1000 + i,
            endedAt: 2000 + i,
          ),
      ];
      counter.reset();
      expect(await store.syncApplyEvents(events), (applied: 65, skipped: 0));
      // 不逐行查询 _exportUpsert（批量路径只有预读 + 新内容 id 回查）。
      expect(counter.selects, lessThanOrEqualTo(5));
      expect(await store.syncFingerprint(), 'r2');

      // 缓存已整体失效：下一次导出重新读全表一次。
      counter.reset();
      final after = await store.syncExportEvents();
      expect(counter.selects, 1);
      expect(after, hasLength(66));
      expect(identical(before, after), isFalse);
      expect(
        after.map((event) => event.syncKey).toSet(),
        containsAll(['base', ...events.map((event) => event.syncKey)]),
      );
    });

    test('仅内容行变化（事件被跳过）：导出缓存失效且指纹推进', () async {
      expect(
        await store.syncApplyEvents([
          remote(
            'e1',
            'song-1',
            physical: 9000,
            title: '旧标题',
            raw: '{"v":1}',
            startedAt: 1000,
            endedAt: 2000,
          ),
        ]),
        (applied: 1, skipped: 0),
      );
      final before = await store.syncExportEvents();
      expect(before.single.title, '旧标题');
      expect(before.single.raw, '{"v":1}');
      final beforeFingerprint = await store.syncFingerprint();

      // 同 syncKey 旧版本（事件被跳过）但内容时间更新：内容行更新。
      final olderContent = remote(
        'e1',
        'song-1',
        physical: 8000,
        title: '新标题',
        raw: '{"v":2}',
        startedAt: 5000,
        endedAt: 9999,
      );
      expect(await store.syncApplyEvents([olderContent]), (
        applied: 0,
        skipped: 1,
      ));
      expect(await store.syncFingerprint(), isNot(beforeFingerprint));

      final after = await store.syncExportEvents();
      expect(identical(before, after), isFalse);
      expect(after.single.title, '新标题');
      expect(after.single.raw, '{"v":2}');
    });

    test('同曲其他事件：内容行变化后所有缓存事件同步更新', () async {
      expect(
        await store.syncApplyEvents([
          remote(
            'same-1',
            'song-x',
            physical: 1000,
            title: '旧',
            raw: '{"v":1}',
            startedAt: 1000,
            endedAt: 2000,
          ),
          remote(
            'same-2',
            'song-x',
            physical: 1001,
            title: '旧',
            raw: '{"v":1}',
            startedAt: 900,
            endedAt: 1900,
          ),
        ]),
        (applied: 2, skipped: 0),
      );
      final before = await store.syncExportEvents();
      expect(before, hasLength(2));
      expect(
        before.every((event) => event.title == '旧' && event.raw == '{"v":1}'),
        isTrue,
      );

      // 新事件引用同一曲目且内容时间更新：曲目内容变化。
      final added = remote(
        'same-3',
        'song-x',
        physical: 2000,
        title: '新',
        raw: '{"v":2}',
        startedAt: 5000,
        endedAt: 6000,
      );
      expect(await store.syncApplyEvents([added]), (applied: 1, skipped: 0));
      final after = await store.syncExportEvents();
      expect(identical(before, after), isFalse);
      expect(after, hasLength(3));
      expect(
        after.every((event) => event.title == '新' && event.raw == '{"v":2}'),
        isTrue,
      );
      expect(
        after.map((event) => event.syncKey),
        containsAll(['same-1', 'same-2', 'same-3']),
      );
    });

    test('保留期过滤：旧快照事件不重新导入，未来 / 新事件正常落地', () async {
      final now = DateTime.utc(2026, 1, 1).millisecondsSinceEpoch;
      clock = now;
      final dayMs = const Duration(days: 1).inMilliseconds;
      final expired = remote(
        'expired',
        'expired-song',
        startedAt: now - 400 * dayMs,
        endedAt: now - 400 * dayMs + 1000,
      );
      final fresh = remote(
        'fresh',
        'fresh-song',
        startedAt: now - 100,
        endedAt: now - 50,
      );

      expect(await store.syncApplyEvents([expired, fresh]), (
        applied: 1,
        skipped: 1,
      ));
      final exported = await store.syncExportEvents();
      expect(exported.map((event) => event.syncKey), ['fresh']);
      expect((await tableRows(db, 'play_tracks')).map((row) => row['songId']), [
        'fresh-song',
      ], reason: '被保留期过滤的旧事件不能创建曲目内容行');

      // 重复导入旧快照仍然跳过。
      expect(await store.syncApplyEvents([expired]), (applied: 0, skipped: 1));
    });

    test('保留条数上限：旧入站事件不越界，新事件挤掉本机最旧事件', () async {
      final db2 = openMemoryDatabase();
      addTearDown(db2.close);
      final store2 = testStatisticsSyncStore(
        () => db2,
        clock: () => clock,
        deviceId: 'devA',
        maxRetainedEvents: 2,
      );
      expect(
        await store2.syncApplyEvents([
          remote('keep-1', 's1', startedAt: 2000, endedAt: 3000),
          remote('keep-2', 's2', startedAt: 3000, endedAt: 4000),
        ]),
        (applied: 2, skipped: 0),
      );

      // 入站旧事件被上限挡掉，不挤掉本机保留事件。
      expect(
        await store2.syncApplyEvents([
          remote('old', 's0', startedAt: 1000, endedAt: 1500),
        ]),
        (applied: 0, skipped: 1),
      );

      // 更新的入站事件落地，并挤出本机最旧事件，总行数不超过上限。
      expect(
        await store2.syncApplyEvents([
          remote('fresh', 's3', startedAt: 5000, endedAt: 6000),
        ]),
        (applied: 1, skipped: 0),
      );
      final rows = await db2
          .customSelect(
            'SELECT syncKey, startedAt FROM play_events '
            'ORDER BY startedAt DESC',
          )
          .get();
      expect(rows.map((row) => row.data['syncKey']), ['fresh', 'keep-2']);
      final tracks = await db2
          .customSelect('SELECT songId FROM play_tracks ORDER BY songId')
          .get();
      expect(tracks.map((row) => row.data['songId']), [
        's2',
        's3',
      ], reason: '被挤出事件的孤儿内容行一并 GC');
    });

    test('clearAll 水位线持久化：旧备份 / 强制交付不复活，新事件保留', () async {
      final now = DateTime.utc(2026, 1, 1).millisecondsSinceEpoch;
      clock = now;
      await play(songId: 'old-1', startedAt: now - 5000, endedAt: now - 4000);
      await play(songId: 'old-2', startedAt: now - 3000, endedAt: now - 2000);

      await repository.clearAll();
      expect(await tableRows(db, 'play_events'), isEmpty);
      expect(await tableRows(db, 'play_tracks'), isEmpty);
      final clear = await store.syncExportClearWatermark();
      expect(clear, isNotNull);
      expect(clear!.clearedAt, now);

      final oldEvent = remote(
        'old-remote',
        'old-remote-song',
        startedAt: now - 6000,
        endedAt: now - 5000,
      );
      expect(await store.syncApplyEvents([oldEvent]), (applied: 0, skipped: 1));
      expect(await tableRows(db, 'play_events'), isEmpty);

      // 同批 / 后续同步的强制交付同样被水位线拦截。
      final pipeline = testRecordPipeline(
        adapters: [
          ChangeDetectingAdapter(
            source: StatisticsSyncAdapter(store: store),
            fingerprint: store.syncFingerprint,
          ),
        ],
      );
      await pipeline.collect({SyncCategory.statistics});
      final forced = await pipeline.apply(
        SyncEnvelope(
          deviceId: 'devB',
          producedAt: 1,
          records: {
            SyncCategory.statistics: [
              SyncRecord(
                key: oldEvent.syncKey,
                version: const SyncVersion(physical: 12000, deviceId: 'devB'),
                data: oldEvent.toData(),
              ),
            ],
          },
        ),
        forcedKeys: const {
          (category: SyncCategory.statistics, key: 'old-remote'),
        },
      );
      expect(forced.applied, 0);
      expect(await tableRows(db, 'play_events'), isEmpty);

      // 晚于水位线的新事件照常落地，水位线保持有效。
      final future = remote(
        'future',
        'future-song',
        startedAt: now + 100,
        endedAt: now + 500,
      );
      expect(await store.syncApplyEvents([future]), (applied: 1, skipped: 0));
      final exported = await store.syncExportEvents();
      expect(exported.map((event) => event.syncKey), ['future']);
      expect(await store.syncExportClearWatermark(), isNotNull);

      final records = await StatisticsSyncAdapter(store: store).exportRecords();
      final list = records[SyncCategory.statistics]!;
      expect(
        list.where(
          (record) =>
              record.key == SyncRecordKeys.statisticsClearAllKey &&
              !record.deleted &&
              record.data?['clearedAt'] == now,
        ),
        hasLength(1),
      );
    });

    test('clearAll 水位线在同一事务写入增量日志', () async {
      final now = DateTime.utc(2026, 1, 1).millisecondsSinceEpoch;
      clock = now;
      final journal = SyncJournalRepository(
        databaseProvider: () => db,
        clock: () => clock,
      );
      final journalStore = SqliteStatisticsSyncStore(
        databaseProvider: () => db,
        stamps: testStampIssuer(clock: () => clock, deviceId: 'devA'),
        journal: journal,
        clock: () => clock,
      );
      final journalRepo = PlayStatisticsRepository(
        databaseProvider: () => db,
        clock: () => clock,
        statisticsSync: journalStore,
      );
      addTearDown(journalRepo.dispose);

      await journalRepo.clearAll();
      final entries = await journal.window();
      expect(entries, hasLength(1));
      expect(entries.single.category, SyncCategory.statistics);
      expect(entries.single.record.key, SyncRecordKeys.statisticsClearAllKey);
      expect(entries.single.record.deleted, isFalse);
      expect(entries.single.record.data, {'clearedAt': now});
    });

    test('clearAll 水位线经适配器传播：对端删除旧事件、保留新事件且 LWW 收敛', () async {
      final now = DateTime.utc(2026, 1, 1).millisecondsSinceEpoch;
      clock = now;
      await play(songId: 'a-old', startedAt: now - 1000, endedAt: now - 500);
      await repository.clearAll();
      await play(songId: 'a-new', startedAt: now + 100, endedAt: now + 200);
      final aNewKey = (await store.syncExportEvents()).single.syncKey;
      final recordsA = await StatisticsSyncAdapter(store: store)
          .exportRecords();

      final dbB = openMemoryDatabase();
      addTearDown(dbB.close);
      final storeB = testStatisticsSyncStore(
        () => dbB,
        clock: () => now,
        deviceId: 'devB',
      );
      final repoB = PlayStatisticsRepository(
        databaseProvider: () => dbB,
        clock: () => now,
        statisticsSync: storeB,
      );
      addTearDown(repoB.dispose);
      expect(
        await storeB.syncApplyEvents([
          remote(
            'b-old',
            'b-old-song',
            startedAt: now - 1000,
            endedAt: now - 500,
          ),
          remote(
            'b-new',
            'b-new-song',
            startedAt: now + 50,
            endedAt: now + 150,
          ),
        ]),
        (applied: 2, skipped: 0),
      );

      final adapterB = StatisticsSyncAdapter(store: storeB);
      final outcome = await adapterB.apply(recordsA);
      expect(outcome.applied, 2, reason: '水位线 + A 的新事件');
      expect(
        (await storeB.syncExportEvents()).map((event) => event.syncKey),
        unorderedEquals([aNewKey, 'b-new']),
      );
      final watermark = await storeB.syncExportClearWatermark();
      expect(watermark, isNotNull);

      // 陈旧 clearAll 水位线不覆盖较新水位线。
      final stale = await adapterB.apply({
        SyncCategory.statistics: [
          SyncRecord(
            key: SyncRecordKeys.statisticsClearAllKey,
            version: SyncVersion(
              physical: watermark!.version.physical - 1,
              deviceId: 'devC',
            ),
            data: const {'clearedAt': 0},
          ),
        ],
      });
      expect(stale.applied, 0);
      expect(stale.skipped, 1);
      expect(
        (await storeB.syncExportClearWatermark())!.version,
        watermark.version,
      );

      // 清空后旧事件即使版本更高、经快照再来也不复活（水位线按真实时间拦截）。
      expect(
        await storeB.syncApplyEvents([
          remote(
            'b-old',
            'b-old-song',
            physical: 999999999,
            startedAt: now - 1000,
            endedAt: now - 500,
          ),
        ]),
        (applied: 0, skipped: 1),
      );
      expect(
        (await storeB.syncExportEvents()).map((event) => event.syncKey),
        unorderedEquals([aNewKey, 'b-new']),
      );
    });
  });
}

import 'dart:convert';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:molia/data/molia_database.dart';
import 'package:molia/data/play_statistics_repository.dart';
import 'package:molia/data/sync/statistics_export_codec.dart';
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
  var clock = 1000;

  setUp(() {
    clock = 1000;
    db = openMemoryDatabase();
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
      'legacy',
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
    await setRaw('legacy', Uint8List.fromList(utf8.encode('{"legacy":true}')));
    await setRaw('empty', null);

    final bySong = {
      for (final event in await store.syncExportEvents()) event.songId: event,
    };
    expect(bySong.keys, containsAll(['valid', 'corrupt', 'legacy', 'empty']));
    expect(jsonDecode(bySong['valid']!.raw), const {'id': 'valid'});
    expect(bySong['corrupt']!.raw, '');
    expect(bySong['legacy']!.raw, '{"legacy":true}');
    expect(bySong['empty']!.raw, '');
  });
}

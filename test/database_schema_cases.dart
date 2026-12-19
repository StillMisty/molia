/// 本地库 schema 回归钉子：drift 声明与建表结果逐字核对。
///
/// 表集合、列名与顺序、类型、NOT NULL、默认值、主键序、UNIQUE、外键级联、
/// 索引文本都在本测试里钉死；任一字段声明或 drift DSL 被改动即红。
///
/// 唯一归一化：`INTEGER PRIMARY KEY`（rowid 别名）插入 NULL 时会自动分配
/// rowid，PRAGMA 元数据报 notnull=0，而 drift 生成的 DDL 显式写 NOT NULL——
/// 行为一致，只差元数据，比较前统一按 0 处理。
library;

import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molia/data/molia_database.dart';
import 'package:path/path.dart' as p;

import 'support/memory_database.dart';

void main() {
  late MoliaDatabase db;

  setUp(() => db = MoliaDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<List<Map<String, Object?>>> rowsOf(String sql) async => [
    for (final row in await db.customSelect(sql).get()) row.data,
  ];

  /// `PRAGMA table_info` 快照行：`名称|类型|NOT NULL|默认值|主键序`。
  String columnSnapshot(Map<String, Object?> row) {
    final type = row['type'] as String;
    final pk = row['pk'] as int;
    final notNull = type == 'INTEGER' && pk > 0 ? 0 : row['notnull'] as int;
    return '${row['name']}|$type|$notNull|${row['dflt_value']}|$pk';
  }

  test('外键在打开数据库时已开启（beforeOpen 契约）', () async {
    final pragma = await rowsOf('PRAGMA foreign_keys');
    expect(pragma.single.values.single, 1);
  });

  test('表集合完整', () async {
    final rows = await rowsOf(
      "SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name",
    );
    expect(
      [for (final row in rows) row['name']],
      [
        'cache_entries',
        'download_tasks',
        'downloads',
        'local_cache_index',
        'play_events',
        'play_history',
        'play_tracks',
        'playback_session_cursors',
        'playback_session_payloads',
        'playlist_tracks',
        'playlists',
        'sqlite_sequence',
        'sync_journal',
        'sync_journal_state',
        'sync_known',
        'sync_tombstones',
      ],
    );
  });

  test('列定义逐字一致（名/类型/NOT NULL/默认值/主键序）', () async {
    const expected = <String, List<String>>{
      'cache_entries': [
        'partition|TEXT|1|null|1',
        'fileName|TEXT|1|null|2',
        'bytes|INTEGER|1|0|0',
        'state|TEXT|1|null|0',
        'createdAt|INTEGER|1|null|0',
        'lastAccessAt|INTEGER|1|null|0',
        "sourceKey|TEXT|1|''|0",
        "songId|TEXT|1|''|0",
        "quality|TEXT|1|''|0",
      ],
      'download_tasks': [
        'key|TEXT|1|null|1',
        'kind|TEXT|1|null|0',
        'trackJson|TEXT|1|null|0',
        "quality|TEXT|1|''|0",
        'includeLyrics|INTEGER|1|1|0',
        'includeCover|INTEGER|1|1|0',
        'status|TEXT|1|null|0',
        'updatedAt|INTEGER|1|0|0',
      ],
      'downloads': [
        'id|INTEGER|0|null|1',
        'originSourceKey|TEXT|1|null|0',
        'originSongId|TEXT|1|null|0',
        'title|TEXT|1|null|0',
        "artist|TEXT|1|''|0",
        "album|TEXT|1|''|0",
        'coverUrl|TEXT|0|null|0',
        'durationMs|INTEGER|0|null|0',
        "raw|TEXT|1|'{}'|0",
        "quality|TEXT|1|''|0",
        'filePath|TEXT|0|null|0',
        'sizeBytes|INTEGER|1|0|0',
        'lyricPath|TEXT|0|null|0',
        'coverPath|TEXT|0|null|0',
        'publicUri|TEXT|0|null|0',
        'imported|INTEGER|1|0|0',
        'localKey|TEXT|0|null|0',
        'mtimeMs|INTEGER|0|null|0',
        'missingAt|INTEGER|0|null|0',
        'downloadedAt|INTEGER|1|null|0',
      ],
      'play_history': [
        'sourceKey|TEXT|1|null|0',
        'songId|TEXT|1|null|0',
        'title|TEXT|1|null|0',
        "artist|TEXT|1|''|0",
        "album|TEXT|1|''|0",
        'coverUrl|TEXT|0|null|0',
        'durationMs|INTEGER|0|null|0',
        "raw|TEXT|1|'{}'|0",
        'playedAt|INTEGER|1|null|0',
        'versionPhysical|INTEGER|1|0|0',
        'versionCounter|INTEGER|1|0|0',
        "deviceId|TEXT|1|''|0",
      ],
      'playlists': [
        'id|INTEGER|0|null|1',
        'name|TEXT|1|null|0',
        "description|TEXT|1|''|0",
        'coverKey|TEXT|0|null|0',
        "folder|TEXT|1|''|0",
        'createdAt|INTEGER|1|null|0',
        'syncId|TEXT|0|null|0',
        'versionPhysical|INTEGER|1|0|0',
        'versionCounter|INTEGER|1|0|0',
        "deviceId|TEXT|1|''|0",
      ],
      'playlist_tracks': [
        'id|INTEGER|0|null|1',
        'playlistId|INTEGER|1|null|0',
        'sourceKey|TEXT|1|null|0',
        'songId|TEXT|1|null|0',
        'title|TEXT|1|null|0',
        "artist|TEXT|1|''|0",
        "album|TEXT|1|''|0",
        'coverUrl|TEXT|0|null|0',
        'durationMs|INTEGER|0|null|0',
        "raw|TEXT|1|'{}'|0",
        'addedAt|INTEGER|1|null|0',
        'sortOrder|INTEGER|1|0|0',
        'versionPhysical|INTEGER|1|0|0',
        'versionCounter|INTEGER|1|0|0',
        "deviceId|TEXT|1|''|0",
      ],
      'sync_known': [
        'category|TEXT|1|null|1',
        'key|TEXT|1|null|2',
        'versionPhysical|INTEGER|1|null|0',
        'versionCounter|INTEGER|1|0|0',
        "deviceId|TEXT|1|''|0",
      ],
      'sync_journal': [
        'seq|INTEGER|0|null|1',
        'category|TEXT|1|null|0',
        'key|TEXT|1|null|0',
        'versionPhysical|INTEGER|1|null|0',
        'versionCounter|INTEGER|1|0|0',
        "deviceId|TEXT|1|''|0",
        'deleted|INTEGER|1|0|0',
        'data|TEXT|0|null|0',
        'at|INTEGER|1|null|0',
      ],
      'sync_journal_state': [
        'id|INTEGER|0|null|1',
        'baseSeq|INTEGER|1|0|0',
        'snapshotSeq|INTEGER|1|-1|0',
      ],
      'sync_tombstones': [
        'category|TEXT|1|null|1',
        'key|TEXT|1|null|2',
        'versionPhysical|INTEGER|1|null|0',
        'versionCounter|INTEGER|1|0|0',
        "deviceId|TEXT|1|''|0",
        'deletedAt|INTEGER|1|0|0',
      ],
      'play_events': [
        'id|INTEGER|0|null|1',
        'trackId|INTEGER|1|null|0',
        'startedAt|INTEGER|1|null|0',
        'endedAt|INTEGER|0|null|0',
        'listenedMs|INTEGER|1|0|0',
        'maxPositionMs|INTEGER|1|0|0',
        'endReason|TEXT|0|null|0',
        'syncKey|TEXT|1|null|0',
        "originDeviceId|TEXT|1|''|0",
        'versionPhysical|INTEGER|1|0|0',
        'versionCounter|INTEGER|1|0|0',
      ],
      'play_tracks': [
        'id|INTEGER|0|null|1',
        'sourceKey|TEXT|1|null|0',
        'songId|TEXT|1|null|0',
        "title|TEXT|1|''|0",
        "artist|TEXT|1|''|0",
        "album|TEXT|1|''|0",
        'coverUrl|TEXT|0|null|0',
        'durationMs|INTEGER|0|null|0',
        'raw|BLOB|0|null|0',
        'updatedAt|INTEGER|1|null|0',
      ],
      'playback_session_payloads': [
        'id|INTEGER|0|null|1',
        'json|TEXT|1|null|0',
        'updatedAt|INTEGER|1|null|0',
      ],
      'playback_session_cursors': [
        'id|INTEGER|0|null|1',
        'cursorIndex|INTEGER|1|null|0',
        'positionMs|INTEGER|1|null|0',
        'savedAt|INTEGER|1|null|0',
      ],
      'local_cache_index': [
        'sourceKey|TEXT|1|null|0',
        'songId|TEXT|1|null|0',
        'title|TEXT|1|null|0',
        "artist|TEXT|1|''|0",
        "album|TEXT|1|''|0",
        'coverUrl|TEXT|0|null|0',
        'durationMs|INTEGER|0|null|0',
        "raw|TEXT|1|'{}'|0",
        'cachedAt|INTEGER|1|null|0',
      ],
    };

    for (final entry in expected.entries) {
      final rows = await rowsOf('PRAGMA table_info(${entry.key})');
      expect(
        [for (final row in rows) columnSnapshot(row)],
        entry.value,
        reason: '表 ${entry.key} 的列定义与 schema 声明不一致',
      );
    }
  });

  test('索引逐字一致（含 syncId 部分唯一索引）', () async {
    final rows = await rowsOf(
      "SELECT name, sql FROM sqlite_master WHERE type = 'index' "
      'AND sql IS NOT NULL ORDER BY name',
    );
    expect(
      {for (final row in rows) row['name']: row['sql']},
      {
        'idx_downloads_downloadedAt': 'CREATE INDEX idx_downloads_downloadedAt ON downloads (downloadedAt)',
        'idx_downloads_localKey':
            'CREATE UNIQUE INDEX idx_downloads_localKey '
            'ON downloads (localKey) WHERE localKey IS NOT NULL',
        'idx_local_cache_index_cachedAt':
            'CREATE INDEX idx_local_cache_index_cachedAt '
            'ON local_cache_index (cachedAt)',
        'idx_play_history_playedAt':
            'CREATE INDEX idx_play_history_playedAt ON play_history (playedAt)',
        'idx_playlists_syncId':
            'CREATE UNIQUE INDEX idx_playlists_syncId '
            'ON playlists (syncId) WHERE syncId IS NOT NULL',
        'idx_playlist_tracks_order':
            'CREATE INDEX idx_playlist_tracks_order '
            'ON playlist_tracks (playlistId, sortOrder, addedAt)',
        'idx_play_events_startedAt':
            'CREATE INDEX idx_play_events_startedAt ON play_events (startedAt)',
        'idx_play_events_endedAt':
            'CREATE INDEX idx_play_events_endedAt ON play_events (endedAt)',
        'idx_play_events_trackId':
            'CREATE INDEX idx_play_events_trackId '
            'ON play_events (trackId)',
        'idx_play_events_syncKey':
            'CREATE UNIQUE INDEX idx_play_events_syncKey '
            'ON play_events (syncKey)',
        'idx_sync_journal_at':
            'CREATE INDEX idx_sync_journal_at ON sync_journal (at)',
      },
    );
  });

  test('统计事件外键：指向内容行，且删除内容行被拒（RESTRICT）', () async {
    final fk = await rowsOf('PRAGMA foreign_key_list(play_events)');
    expect(
      fk.map(
        (row) => [
          row['table'],
          row['from'],
          row['to'],
          row['on_update'],
          row['on_delete'],
        ],
      ),
      [
        ['play_tracks', 'trackId', 'id', 'NO ACTION', 'RESTRICT'],
      ],
    );
    final trackId = await insertPlayTrack(db, songId: 'fk');
    await insertPlayEvent(db, songId: 'fk', startedAt: 1, endedAt: 2);
    await expectLater(
      (db.delete(db.playTracks)..where((t) => t.id.equals(trackId))).go(),
      throwsA(predicate((e) => e.toString().contains('FOREIGN KEY'))),
      reason: '还有事件引用时不允许删内容行（先删事件）',
    );
  });

  test('列表曲目外键级联', () async {
    final fk = await rowsOf('PRAGMA foreign_key_list(playlist_tracks)');
    expect(
      fk.map(
        (row) => [
          row['table'],
          row['from'],
          row['to'],
          row['on_update'],
          row['on_delete'],
        ],
      ),
      [
        ['playlists', 'playlistId', 'id', 'NO ACTION', 'CASCADE'],
      ],
    );
  });

  test('外键约束生效：孤立曲目写入被拒，删除列表级联删曲目', () async {
    await expectLater(
      db
          .into(db.playlistTracks)
          .insert(
            PlaylistTracksCompanion.insert(
              playlistId: 404,
              sourceKey: 'wy',
              songId: '1',
              title: 'T',
              addedAt: 1,
            ),
          ),
      throwsA(predicate((e) => e.toString().contains('FOREIGN KEY'))),
    );

    final playlistId = await db
        .into(db.playlists)
        .insert(PlaylistsCompanion.insert(name: 'L', createdAt: 1));
    await db
        .into(db.playlistTracks)
        .insert(
          PlaylistTracksCompanion.insert(
            playlistId: playlistId,
            sourceKey: 'wy',
            songId: '1',
            title: 'T',
            addedAt: 1,
          ),
        );
    await (db.delete(db.playlists)..where((t) => t.id.equals(playlistId))).go();
    expect(await db.select(db.playlistTracks).get(), isEmpty);
  });

  test('唯一索引：syncId 允许多个 NULL，syncId / syncKey 拒绝重复值', () async {
    await db
        .into(db.playlists)
        .insert(PlaylistsCompanion.insert(name: 'A', createdAt: 1));
    await db
        .into(db.playlists)
        .insert(PlaylistsCompanion.insert(name: 'B', createdAt: 2));
    await db
        .into(db.playlists)
        .insert(
          PlaylistsCompanion.insert(
            name: 'C',
            createdAt: 3,
            syncId: const Value('s1'),
          ),
        );
    await expectLater(
      db
          .into(db.playlists)
          .insert(
            PlaylistsCompanion.insert(
              name: 'D',
              createdAt: 4,
              syncId: const Value('s1'),
            ),
          ),
      throwsA(anything),
    );

    await insertPlayEvent(db, songId: '1', startedAt: 1);
    await insertPlayEvent(db, songId: '2', startedAt: 2);
    final eventId = await insertPlayEvent(
      db,
      songId: '3',
      startedAt: 3,
      syncKey: 'k1',
    );
    await expectLater(
      insertPlayEvent(db, songId: '4', startedAt: 4, syncKey: 'k1'),
      throwsA(anything),
      reason: 'syncKey 唯一索引生效',
    );
    expect(eventId, greaterThan(0));
  });

  test('历史唯一键与列表曲目唯一键走 INSERT OR REPLACE / IGNORE 语义', () async {
    PlayHistoryCompanion history(String songId, int playedAt) =>
        PlayHistoryCompanion.insert(
          sourceKey: 'wy',
          songId: songId,
          title: 'T$songId',
          playedAt: playedAt,
        );
    await db
        .into(db.playHistory)
        .insert(history('1', 100), mode: InsertMode.insertOrReplace);
    await db
        .into(db.playHistory)
        .insert(history('1', 300), mode: InsertMode.insertOrReplace);
    final entries = await db.select(db.playHistory).get();
    expect(entries, hasLength(1));
    expect(entries.single.playedAt, 300);

    final playlistId = await db
        .into(db.playlists)
        .insert(PlaylistsCompanion.insert(name: 'L', createdAt: 1));
    PlaylistTracksCompanion track(String songId) =>
        PlaylistTracksCompanion.insert(
          playlistId: playlistId,
          sourceKey: 'wy',
          songId: songId,
          title: 'T',
          addedAt: 1,
        );
    await db.into(db.playlistTracks).insert(track('1'));
    await db
        .into(db.playlistTracks)
        .insert(track('1'), mode: InsertMode.insertOrIgnore);
    expect(await db.select(db.playlistTracks).get(), hasLength(1));
  });

  test('文件库：后台 isolate 建表、写入并重开', () async {
    final directory = await Directory.systemTemp.createTemp('molia-db-test');
    addTearDown(() async {
      if (directory.existsSync()) await directory.delete(recursive: true);
    });
    final file = File(p.join(directory.path, 'molia_database_v2.sqlite'));

    final first = MoliaDatabase(MoliaDatabase.openAt(file, directory));
    await first
        .into(first.playHistory)
        .insert(
          PlayHistoryCompanion.insert(
            sourceKey: 'wy',
            songId: '1',
            title: 'T',
            playedAt: 1,
          ),
        );
    final tempStore = await first.customSelect('PRAGMA temp_store').getSingle();
    expect(tempStore.data['temp_store'], 2, reason: '临时表 / 排序走内存，不落盘');
    final cacheSize = await first.customSelect('PRAGMA cache_size').getSingle();
    expect(cacheSize.data['cache_size'], -4096, reason: '页缓存上限 4MB');
    final journalSize = await first
        .customSelect('PRAGMA journal_size_limit')
        .getSingle();
    expect(
      journalSize.data['journal_size_limit'],
      4194304,
      reason: 'WAL 截断上限 4MB',
    );
    final autocheckpoint = await first
        .customSelect('PRAGMA wal_autocheckpoint')
        .getSingle();
    expect(
      autocheckpoint.data['wal_autocheckpoint'],
      1000,
      reason: 'WAL 约 4MB 自动 checkpoint',
    );
    await first.close();

    final second = MoliaDatabase(MoliaDatabase.openAt(file, directory));
    final rows = await second.select(second.playHistory).get();
    expect(rows.single.title, 'T');
    await second.close();
  });
}

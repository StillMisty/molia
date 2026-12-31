import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:molia/data/downloads/audio_title_editor.dart';
import 'package:molia/data/library_repository.dart';
import 'package:molia/data/library_write_engine.dart';
import 'package:molia/data/local_title_store.dart';
import 'package:molia/data/molia_database.dart';
import 'package:molia/data/sync/sync_journal.dart';
import 'package:molia/domain/models/device_sync.dart';
import 'package:molia/domain/models/download.dart';
import 'package:molia/domain/models/playback.dart';
import 'package:molia/domain/models/track.dart';
import 'package:molia/services/download/download_records.dart';
import 'package:molia/services/local/local_metadata_service.dart';
import 'package:molia/services/playback_session_store.dart';

import '../support/fake_download_storage.dart';
import '../support/fakes.dart';
import '../support/memory_database.dart';
import '../support/sync_test_support.dart';

/// 标题编辑：标签 + 一处数据库事务 + app-only 回退。
void main() {
  late dynamic db;
  late FakeDownloadStorage storage;
  late DownloadedTrack record;
  late DownloadRecords records;
  late LocalMetadataService service;
  late LibraryWriteEngine writeEngine;

  const path = '/music/song.mp3';
  const localKey = 'file:eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee';

  Uint8List id3WithTitle(String title) {
    final body = <int>[
      ...'TIT2'.codeUnits,
      0,
      0,
      0,
      1 + title.length,
      0,
      0,
      1,
      ...title.codeUnits,
    ];
    return Uint8List.fromList([
      0x49,
      0x44,
      0x33,
      3,
      0,
      0,
      (body.length >> 21) & 0x7F,
      (body.length >> 14) & 0x7F,
      (body.length >> 7) & 0x7F,
      body.length & 0x7F,
      ...body,
      0xFF,
      0xFB,
      0x90,
      0x00,
    ]);
  }

  setUp(() async {
    db = openMemoryDatabase();
    storage = FakeDownloadStorage();
    storage.files[path] = id3WithTitle('old');
    storage.directories.add('/music');
    record = const DownloadedTrack(
      originSourceKey: kLocalSourceKey,
      originSongId: localKey,
      title: 'old',
      artist: 'artist',
      album: 'album',
      filePath: path,
      sizeBytes: 10,
      imported: true,
      localKey: localKey,
      downloadedAt: 1,
    );
    records = DownloadRecords(
      records: [record],
      initialized: true,
      supported: true,
    );
    await db.customStatement(
      'INSERT INTO playlists (id, name, createdAt) VALUES (1, ?, 1)',
      ['收藏'],
    );
    await db.customStatement(
      'INSERT INTO downloads (originSourceKey, originSongId, title, filePath, '
      'sizeBytes, imported, localKey, downloadedAt) VALUES '
      "('local', ?, 'old', ?, 10, 1, ?, 1)",
      [localKey, path, localKey],
    );
    await db.customStatement(
      'INSERT INTO playlist_tracks (playlistId, sourceKey, songId, title, raw, '
      'addedAt, sortOrder, versionPhysical, versionCounter, deviceId) VALUES '
      "(1, 'local', ?, 'old', '{}', 1, 0, 0, 0, '')",
      [localKey],
    );
    await db.customStatement(
      'INSERT INTO play_history (sourceKey, songId, title, raw, playedAt, '
      'versionPhysical, versionCounter, deviceId) VALUES '
      "('local', ?, 'old', '{}', 1, 0, 0, '')",
      [localKey],
    );
    // 同一 songId 的在线行：标题不能跟着本地行变。
    await db.customStatement(
      "INSERT INTO play_history (sourceKey, songId, title, raw, playedAt, "
      "versionPhysical, versionCounter, deviceId) VALUES "
      "('wy', ?, 'online', '{}', 1, 0, 0, '')",
      [localKey],
    );
    await db.customStatement(
      'INSERT INTO play_tracks (sourceKey, songId, title, updatedAt) VALUES '
      "('local', ?, 'stats snapshot', 1)",
      [localKey],
    );
    await db.customStatement(
      'INSERT INTO playback_session_payloads (id, json, updatedAt) VALUES '
      '(1, ?, 1)',
      [
        jsonEncode({
          'v': 1,
          'index': 0,
          'positionMs': 5000,
          'savedAt': 7,
          'tracks': [
            {'sourceKey': 'local', 'id': localKey, 'title': 'old'},
            {'sourceKey': 'wy', 'id': localKey, 'title': 'online'},
          ],
        }),
      ],
    );
    await db.customStatement(
      'INSERT INTO playback_session_cursors (id, cursorIndex, positionMs, '
      'savedAt) VALUES (1, 0, 5000, 7)',
    );
    writeEngine = LibraryWriteEngine(
      databaseProvider: () => db,
      clock: () => 5000,
      stamps: testStampIssuer(clock: () => 5000, deviceId: 'test'),
      journal: SyncJournalRepository(
        databaseProvider: () => db,
        clock: () => 5000,
      ),
    );
    service = LocalMetadataService(
      storage: storage,
      store: LocalTitleStore(database: () => db, writeEngine: writeEngine),
      records: records,
    );
  });

  tearDown(() async {
    await writeEngine.dispose();
    await db.close();
  });

  test('导入改标题：文件标签 + 下载行 / 列表 / 历史 / 会话；在线行与统计不变', () async {
    expect(
      await service.editTitle(record, '  新标题  '),
      LocalTitleEditStatus.written,
    );
    final written = Uint8List.fromList(storage.files[path]!);
    expect(debugReadTitle(written, extension: '.mp3'), '新标题');
    expect(records.recordFor(kLocalSourceKey, localKey)!.title, '新标题');

    final download = await db
        .customSelect('SELECT * FROM downloads')
        .getSingle();
    expect(download.data['title'], '新标题');
    final playlist = await db
        .customSelect('SELECT * FROM playlist_tracks')
        .getSingle();
    expect(playlist.data['title'], '新标题');
    final history = await db
        .customSelect('SELECT * FROM play_history ORDER BY sourceKey')
        .get();
    expect(history.map((row) => row.data['title']), ['新标题', 'online']);
    final stats = await db
        .customSelect('SELECT * FROM play_tracks')
        .getSingle();
    expect(stats.data['title'], 'stats snapshot', reason: '统计是历史快照');
    final session = await db
        .customSelect('SELECT * FROM playback_session_payloads WHERE id = 1')
        .getSingle();
    final sessionMap = jsonDecode(session.data['json'] as String) as Map;
    expect((sessionMap['tracks'] as List)[0]['title'], '新标题');
    expect((sessionMap['tracks'] as List)[1]['title'], 'online');
    expect(sessionMap['index'], 0);
    expect(sessionMap['positionMs'], 5000);
    final savedAt = sessionMap['savedAt'] as int;
    expect(savedAt, greaterThan(7), reason: '标题变化推进会话内容时间');
    expect(session.data['updatedAt'], savedAt);
    final cursor = await db
        .customSelect('SELECT * FROM playback_session_cursors WHERE id = 1')
        .getSingle();
    expect(cursor.data['savedAt'], savedAt);
    expect(playlist.data['versionPhysical'], greaterThan(0));
    final localHistory = history.singleWhere(
      (row) => row.data['sourceKey'] == 'local',
    );
    expect(localHistory.data['versionPhysical'], greaterThan(0));
  });

  test('标题更新走资料库仪式：升版本 / 追 journal / 清墓碑，会话 savedAt 同步', () async {
    final journal = SyncJournalRepository(
      databaseProvider: () => db,
      clock: () => 6000,
    );
    final repository = LibraryRepository(
      databaseProvider: () => db,
      clock: () => 6000,
      stamps: testStampIssuer(clock: () => 6000, deviceId: 'devA'),
      journal: journal,
    );
    addTearDown(repository.dispose);
    await db.customStatement("UPDATE playlists SET syncId = 'p1' WHERE id = 1");
    for (final (category, key) in [
      (
        SyncCategory.playlistTracks.name,
        SyncRecordKeys.playlistTrack('p1', kLocalSourceKey, localKey),
      ),
      (
        SyncCategory.history.name,
        SyncRecordKeys.history(kLocalSourceKey, localKey),
      ),
    ]) {
      await db.customStatement(
        'INSERT INTO sync_tombstones (category, key, versionPhysical, '
        "versionCounter, deviceId, deletedAt) VALUES (?, ?, 1, 0, 'old', 1)",
        [category, key],
      );
    }
    final store = LocalTitleStore(database: () => db, clock: () => 6000);
    repository.bindLocalTitleStore(store);
    final wired = LocalMetadataService(
      storage: storage,
      store: store,
      records: records,
    );

    final head = await journal.headSeq();
    expect(await wired.editTitle(record, '仪式标题'), LocalTitleEditStatus.written);

    final playlist = await db
        .customSelect("SELECT * FROM playlist_tracks WHERE sourceKey = 'local'")
        .getSingle();
    expect(playlist.data['title'], '仪式标题');
    expect(playlist.data['versionPhysical'], 6000);
    expect(playlist.data['deviceId'], 'devA');
    final history = await db
        .customSelect("SELECT * FROM play_history WHERE sourceKey = 'local'")
        .getSingle();
    expect(history.data['title'], '仪式标题');
    expect(history.data['versionPhysical'], 6000);
    expect(history.data['deviceId'], 'devA');

    final changes = await journal.window(since: head);
    expect(
      changes.map((entry) => entry.category),
      containsAll([SyncCategory.playlistTracks, SyncCategory.history]),
    );
    for (final entry in changes) {
      expect(entry.record.data?['title'], '仪式标题');
      expect(entry.record.deleted, isFalse);
    }
    // 活行更新后同名墓碑被清除，附件行不再被墓碑覆盖。
    expect(await db.select(db.syncTombstones).get(), isEmpty);

    final session = await db
        .customSelect('SELECT * FROM playback_session_payloads WHERE id = 1')
        .getSingle();
    final sessionMap = jsonDecode(session.data['json'] as String) as Map;
    expect(sessionMap['savedAt'], 6000);
    expect(session.data['updatedAt'], 6000);
    final cursor = await db
        .customSelect('SELECT * FROM playback_session_cursors WHERE id = 1')
        .getSingle();
    expect(cursor.data['savedAt'], 6000);
    // 统计快照与在线行不变。
    expect(
      (await db.customSelect('SELECT * FROM play_tracks').getSingle())
          .data['title'],
      'stats snapshot',
    );
    expect(
      (await db
              .customSelect("SELECT * FROM play_history WHERE sourceKey = 'wy'")
              .getSingle())
          .data['title'],
      'online',
    );
  });

  test('未绑定写入网关：标题写入 fail-fast，不静默降级', () async {
    final unbound = LocalTitleStore(database: () => db);
    await expectLater(
      unbound.applyLocalTitle(
        songId: localKey,
        downloadSourceKey: kLocalSourceKey,
        downloadSongId: localKey,
        title: '新标题',
      ),
      throwsA(isA<StateError>()),
    );
    expect(records.recordFor(kLocalSourceKey, localKey)!.title, 'old');
  });

  test('不支持标签的格式：先返回 app-only；选择后只改数据库，文件不变', () async {
    storage.files['/music/song.m4a'] = [1, 2, 3, 4];
    final m4a = record.copyWith(filePath: '/music/song.m4a', sizeBytes: 4);
    expect(
      await service.editTitle(m4a, '新标题'),
      LocalTitleEditStatus.appOnlyRequired,
    );
    expect(storage.files['/music/song.m4a'], [1, 2, 3, 4]);
    expect(
      await service.editTitle(m4a, '新标题', appOnly: true),
      LocalTitleEditStatus.written,
    );
    expect(storage.files['/music/song.m4a'], [1, 2, 3, 4]);
    final download = await db
        .customSelect('SELECT * FROM downloads')
        .getSingle();
    expect(download.data['title'], '新标题');
  });

  test('SAF content:// 曲目：不尝试写标签，直接走 app-only 分支', () async {
    const uri =
        'content://com.android.externalstorage.documents/tree/primary%3AMusic/document/primary%3AMusic%2Fsong.mp3';
    final saf = record.copyWith(filePath: uri);
    storage.files[uri] = [1, 2, 3, 4];
    expect(
      await service.editTitle(saf, '新标题'),
      LocalTitleEditStatus.appOnlyRequired,
    );
    expect(storage.files[uri], [1, 2, 3, 4], reason: 'SAF 只读，不写标签');
    expect(
      await service.editTitle(saf, '新标题', appOnly: true),
      LocalTitleEditStatus.written,
    );
    final download = await db
        .customSelect('SELECT * FROM downloads')
        .getSingle();
    expect(download.data['title'], '新标题');
  });

  test('文件不见：直接 app-only；非法标题拒绝', () async {
    final missing = record.copyWith(filePath: '/music/gone.mp3');
    expect(
      await service.editTitle(missing, '新标题'),
      LocalTitleEditStatus.appOnlyRequired,
    );
    expect(
      await service.editTitle(record, '  '),
      LocalTitleEditStatus.invalidTitle,
    );
    expect(
      await service.editTitle(record, 'a\nb'),
      LocalTitleEditStatus.invalidTitle,
    );
  });

  test('提交成功后回调一次（播放快照刷新入口）', () async {
    final committed = <String>[];
    final service = LocalMetadataService(
      storage: storage,
      store: LocalTitleStore(database: () => db, writeEngine: writeEngine),
      records: records,
      onCommitted: (record) => committed.add(record.title),
    );
    expect(
      await service.editTitle(record, '新标题'),
      LocalTitleEditStatus.written,
    );
    expect(committed, ['新标题']);
  });

  test('下载副本：按原音源键更新本地行，不碰在线原曲', () async {
    const copy = DownloadedTrack(
      originSourceKey: 'wy',
      originSongId: '123',
      title: 'copy',
      filePath: '/downloads/123.mp3',
      sizeBytes: 4,
      downloadedAt: 1,
    );
    storage.files['/downloads/123.mp3'] = id3WithTitle('copy');
    await db.customStatement(
      "INSERT INTO downloads (originSourceKey, originSongId, title, filePath, "
      "sizeBytes, imported, downloadedAt) VALUES ('wy', '123', 'copy', ?, 4, 0, 1)",
      ['/downloads/123.mp3'],
    );
    await db.customStatement(
      "INSERT INTO playlist_tracks (playlistId, sourceKey, songId, title, raw, "
      "addedAt, sortOrder, versionPhysical, versionCounter, deviceId) VALUES "
      "(1, 'local', 'wy:123', 'copy', '{}', 1, 0, 0, 0, '')",
    );
    await db.customStatement(
      "INSERT INTO play_history (sourceKey, songId, title, raw, playedAt, "
      "versionPhysical, versionCounter, deviceId) VALUES "
      "('wy', '123', 'online original', '{}', 1, 0, 0, '')",
    );
    records.put(copy);
    expect(
      await service.editTitle(copy, '下载副本新标题'),
      LocalTitleEditStatus.written,
    );
    final download = await db
        .customSelect("SELECT * FROM downloads WHERE originSourceKey = 'wy'")
        .getSingle();
    expect(download.data['title'], '下载副本新标题');
    final localRow = await db
        .customSelect(
          "SELECT * FROM playlist_tracks WHERE sourceKey = 'local' "
          "AND songId = 'wy:123'",
        )
        .getSingle();
    expect(localRow.data['title'], '下载副本新标题');
    final onlineRow = await db
        .customSelect(
          "SELECT * FROM play_history WHERE sourceKey = 'wy' "
          "AND songId = '123'",
        )
        .getSingle();
    expect(onlineRow.data['title'], 'online original');
  });

  test('组合根接线：提交后同步刷新恢复态当前曲目标题', () async {
    final store = testSessionStore();
    final facade = FakePlaybackFacade();
    final coordinator = buildTestSessionCoordinator(
      facade: facade,
      sessionStore: store,
    );
    addTearDown(coordinator.dispose);
    await store.save(PlaybackSession(tracks: [record.localTrack!], index: 0));
    expect(await coordinator.load(), isTrue);
    expect(coordinator.displaySnapshot.current?.title, 'old');

    final wired = LocalMetadataService(
      storage: storage,
      store: LocalTitleStore(database: () => db, writeEngine: writeEngine),
      records: records,
      // 生产组合根接线：协调者 pendingWrite 会先冲刷展示元数据防抖。
      awaitSessionWrites: () => coordinator.pendingWrite,
      onCommitted: (updated) {
        final track = updated.localTrack;
        if (track != null) coordinator.updateTrackMetadata(track);
      },
    );
    expect(await wired.editTitle(record, '新标题'), LocalTitleEditStatus.written);
    await Future<void>.delayed(Duration.zero);
    await coordinator.pendingWrite;
    expect(coordinator.displaySnapshot.current?.title, '新标题');
  });

  test('组合根接线：本地标题直写前等待协调者冲刷待写展示元数据', () async {
    // 会话库与 LocalTitleStore 使用同一个 db，模拟生产主库。
    final store = testSessionStore(database: db);
    final facade = FakePlaybackFacade();
    final coordinator = buildTestSessionCoordinator(
      facade: facade,
      sessionStore: store,
    );
    addTearDown(coordinator.dispose);
    final loaded = await store.load();
    final tracks = loaded!.tracks;
    final localTrack = tracks[0];
    final onlineTrack = tracks[1];

    // 先建立 live 队列（无封面），再推送仅展示字段变化（第二首补封面）。
    facade.emit(
      PlaybackSnapshot(
        current: localTrack,
        queue: tracks,
        currentIndex: 0,
        isPlaying: true,
        duration: localTrack.duration ?? Duration.zero,
      ),
    );
    await coordinator.pendingWrite;
    final onlineWithArtwork = onlineTrack.copyWith(
      artwork: Artwork(uri: Uri.parse('https://img.example/online.jpg')),
    );
    final pendingTracks = [localTrack, onlineWithArtwork];
    facade.emit(
      PlaybackSnapshot(
        current: localTrack,
        queue: pendingTracks,
        currentIndex: 0,
        isPlaying: true,
        duration: localTrack.duration ?? Duration.zero,
      ),
    );

    var sawPendingArtworkAtWrite = false;
    final probeStore = _ProbeTitleStore(
      database: () => db,
      writeEngine: writeEngine,
      beforeApply: () async {
        final row = await db
            .customSelect(
              'SELECT json FROM playback_session_payloads WHERE id = 1',
            )
            .getSingle();
        final map = jsonDecode(row.data['json'] as String) as Map;
        final saved = (map['tracks'] as List)[1] as Map;
        sawPendingArtworkAtWrite =
            saved['artwork'] == 'https://img.example/online.jpg';
      },
    );
    final updates = <Future<void>>[];
    final wired = LocalMetadataService(
      storage: storage,
      store: probeStore,
      records: records,
      awaitSessionWrites: () => coordinator.pendingWrite,
      onCommitted: (updated) {
        final track = updated.localTrack;
        if (track != null) {
          updates.add(coordinator.updateTrackMetadata(track));
        }
      },
    );

    expect(await wired.editTitle(record, '新标题'), LocalTitleEditStatus.written);
    expect(
      sawPendingArtworkAtWrite,
      isTrue,
      reason: '本地标题直写会话 JSON 前必须先冲刷协调者防抖写入',
    );
    await Future.wait(updates);
    await coordinator.pendingWrite;

    final row = await db
        .customSelect('SELECT json FROM playback_session_payloads WHERE id = 1')
        .getSingle();
    final map = jsonDecode(row.data['json'] as String) as Map;
    final savedTracks = (map['tracks'] as List).cast<Map>();
    expect(savedTracks[0]['title'], '新标题');
    expect(savedTracks[1]['artwork'], 'https://img.example/online.jpg');
  });
}

/// 在真正写会话 JSON 前插入探针：断言协调者待写展示元数据已先落盘。
class _ProbeTitleStore extends LocalTitleStore {
  _ProbeTitleStore({
    required MoliaDatabase Function() database,
    required LibraryWriteEngine writeEngine,
    required this.beforeApply,
  }) : super(database: database, writeEngine: writeEngine);

  final Future<void> Function() beforeApply;

  @override
  Future<void> applyLocalTitle({
    required String songId,
    required String downloadSourceKey,
    required String downloadSongId,
    required String title,
  }) async {
    await beforeApply();
    await super.applyLocalTitle(
      songId: songId,
      downloadSourceKey: downloadSourceKey,
      downloadSongId: downloadSongId,
      title: title,
    );
  }
}

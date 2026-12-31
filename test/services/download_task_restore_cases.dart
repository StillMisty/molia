import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molia/data/catalog/catalog_service.dart';
import 'package:molia/data/downloads/downloads_repository.dart';
import 'package:molia/data/molia_database.dart';
import 'package:molia/domain/models/download.dart';
import 'package:molia/domain/models/download_task_intent.dart';
import 'package:molia/domain/models/failure.dart';
import 'package:molia/domain/models/track.dart';
import 'package:molia/domain/ports/download_task_store.dart';
import 'package:molia/domain/ports/music_source.dart';
import 'package:molia/services/download/download_service.dart';
import 'package:molia/services/download/download_task_persistence.dart';

import '../support/fake_download_storage.dart';
import '../support/fake_music_source.dart';
import '../support/memory_database.dart';
import '../support/mock_dio.dart';

/// 重启保留下载任务意图：恢复 paused、不自动取链、恢复后重新取链成功，
/// 以及完成 / 取消清理与损坏 / 失效行跳过。
void main() {
  late MoliaDatabase db;
  late DownloadsRepository repository;
  late FakeDownloadStorage storage;
  late FakeMusicSource kwSource;
  late FakeMusicSource txSource;
  late InMemoryDownloadTaskStore store;

  Track makeTrack({
    String sourceKey = 'kw',
    String songId = '1',
    String title = '测试歌曲',
    String artist = '歌手',
  }) => Track(
    id: TrackId(sourceKey, songId),
    title: title,
    artists: [Artist(name: artist)],
    album: '专辑',
    duration: const Duration(minutes: 3),
    origin: TrackOrigin.builtin,
    qualities: const [
      AudioQuality(type: '320k'),
      AudioQuality(type: '128k'),
    ],
    payload: {
      'songmid': songId,
      'nested': {'id': songId},
    },
  );

  DownloadService makeService({
    Dio? dio,
    DownloadTaskStore? taskStore,
    FakeDownloadStorage? storageOverride,
    DownloadLyricsResolver? lyrics,
    DownloadArtworkResolver? artwork,
    DownloadConcurrencyConfig concurrency = const DownloadConcurrencyConfig(),
  }) {
    final registry = FakeSourceRegistry({'kw': kwSource, 'tx': txSource});
    return DownloadService(
      catalog: CatalogService(registry: registry),
      repository: repository,
      storage: storageOverride ?? storage,
      dio:
          dio ??
          mockDio((options) => textResponse('unexpected', statusCode: 500)),
      lyricsResolver: lyrics,
      artworkResolver: artwork,
      preferredQuality: () => '320k',
      clock: () => 1000,
      taskStore: taskStore ?? store,
      concurrency: concurrency,
    );
  }

  Dio okDio() => mockDio(
    (options) => bytesResponse(
      [1, 2, 3, 4],
      headers: {
        'content-length': ['4'],
      },
    ),
  );

  Future<DownloadTask> waitForStatus(
    DownloadService service,
    Track track,
    DownloadTaskStatus status,
  ) async {
    for (var i = 0; i < 200; i++) {
      final task = service.taskForTrack(track);
      if (task != null && task.status == status) return task;
      await Future<void>.delayed(Duration.zero);
    }
    throw StateError('等待任务状态 $status 超时');
  }

  Future<void> flushPersistence() async {
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
  }

  DownloadTaskIntent intentFor(
    Track track, {
    DownloadTaskKind kind = DownloadTaskKind.audio,
    DownloadTaskIntentStatus status = DownloadTaskIntentStatus.queued,
  }) {
    final intentKind = switch (kind) {
      DownloadTaskKind.audio => DownloadTaskIntentKind.audio,
      DownloadTaskKind.lyrics => DownloadTaskIntentKind.lyrics,
      DownloadTaskKind.cover => DownloadTaskIntentKind.cover,
    };
    return DownloadTaskIntent(
      key: DownloadTask.keyFor(track, kind),
      kind: intentKind,
      track: track,
      quality: kind == DownloadTaskKind.audio ? '320k' : '',
      status: status,
    );
  }

  setUp(() {
    db = openMemoryDatabase();
    repository = DownloadsRepository(databaseProvider: () => db);
    storage = FakeDownloadStorage();
    kwSource = FakeMusicSource('kw')
      ..resolveUrl = 'https://cdn.example.com/a.mp3';
    txSource = FakeMusicSource('tx')
      ..resolveUrl = 'https://cdn.example.com/b.mp3';
    store = InMemoryDownloadTaskStore();
  });

  tearDown(() async {
    await repository.dispose();
    await db.close();
  });

  test('queued / running → 重启后一律 paused：不自动取链；恢复后重新取链成功', () async {
    final resolveGate = Completer<void>();
    var resolveCalls = 0;
    kwSource.onResolve = (track, quality) async {
      resolveCalls++;
      await resolveGate.future;
      return PlayableStream(Uri.parse('https://cdn.example.com/a.mp3'));
    };
    final first = makeService(dio: okDio());
    await first.init();
    final runningTrack = makeTrack(songId: '1');
    final queuedTrack = makeTrack(sourceKey: 'tx', songId: '2', title: '第二首');
    first
        .download(runningTrack, includeLyrics: false, includeCover: false)
        .ignore();
    await waitForStatus(first, runningTrack, DownloadTaskStatus.running);
    first
        .download(queuedTrack, includeLyrics: false, includeCover: false)
        .ignore();
    await waitForStatus(first, queuedTrack, DownloadTaskStatus.queued);
    await first.pendingTaskWrites;

    expect(
      store.rows[runningTrack.id.uri]!.status,
      DownloadTaskIntentStatus.running,
    );
    expect(
      store.rows[queuedTrack.id.uri]!.status,
      DownloadTaskIntentStatus.queued,
    );
    final callsBeforeRestart = resolveCalls;

    // 模拟进程退出：dispose 取消本地任务但保留持久化意图行。
    first.dispose();
    resolveGate.complete();
    await Future<void>.delayed(Duration.zero);

    final second = makeService(dio: okDio());
    addTearDown(second.dispose);
    await second.init();
    await second.pendingTaskWrites;

    expect(second.supported, isTrue);
    expect(second.taskGroups.running, isEmpty);
    expect(second.taskGroups.queued, isEmpty);
    expect(second.taskGroups.paused, hasLength(2));
    expect(
      {for (final task in second.taskGroups.paused) task.key},
      {runningTrack.id.uri, queuedTrack.id.uri},
    );
    expect(
      resolveCalls,
      callsBeforeRestart,
      reason: '恢复为 paused 不自动取链 / 不消耗流量',
    );
    for (final task in second.taskGroups.paused) {
      expect(task.status, DownloadTaskStatus.paused);
      expect(task.isActive, isFalse);
      expect(task.quality, '320k');
    }
    final restored = second.taskForTrack(runningTrack)!;
    expect(restored.track.title, runningTrack.title);
    expect(restored.track.artists, runningTrack.artists);
    expect(restored.track.payload, runningTrack.payload);
    expect(
      store.rows[runningTrack.id.uri]!.status,
      DownloadTaskIntentStatus.paused,
    );
    expect(
      store.rows[queuedTrack.id.uri]!.status,
      DownloadTaskIntentStatus.paused,
    );

    // 用户点恢复：重新入队并重新取链。
    final resumed = second.resumeTask(restored);
    await resumed;
    await second.pendingTaskWrites;
    expect(resolveCalls, greaterThan(callsBeforeRestart));
    expect(second.records.recordFor('kw', '1'), isNotNull);
    expect(
      store.rows.containsKey(runningTrack.id.uri),
      isFalse,
      reason: '完成后删行',
    );
    expect(second.taskForTrack(queuedTrack)?.status, DownloadTaskStatus.paused);
    expect(
      store.rows[queuedTrack.id.uri]!.status,
      DownloadTaskIntentStatus.paused,
    );
  });

  test('失败音频持久化 failed；重启恢复 paused 并可重试成功', () async {
    final first = makeService(
      dio: mockDio((options) => textResponse('err', statusCode: 500)),
    );
    await first.init();
    final track = makeTrack();
    await expectLater(
      first.download(track),
      throwsA(
        predicate((e) => e is SourceFailure && e.kind == FailureKind.network),
      ),
    );
    await first.pendingTaskWrites;
    expect(first.taskForTrack(track)?.status, DownloadTaskStatus.failed);
    expect(store.rows[track.id.uri]!.status, DownloadTaskIntentStatus.failed);
    first.dispose();
    await flushPersistence();

    final second = makeService(dio: okDio());
    addTearDown(second.dispose);
    await second.init();
    await second.pendingTaskWrites;
    final restored = second.taskForTrack(track)!;
    expect(restored.status, DownloadTaskStatus.paused);
    expect(second.taskGroups.paused.single, same(restored));

    await second.resumeTask(restored);
    await second.pendingTaskWrites;
    expect(second.records.recordFor('kw', '1'), isNotNull);
    expect(second.taskForTrack(track), isNull);
    expect(store.rows, isEmpty);
  });

  test('完成与取消清理持久化行（含排队取消与运行中取消）', () async {
    final service = makeService(dio: okDio());
    addTearDown(service.dispose);
    await service.init();
    final done = makeTrack(songId: 'done');
    await service.download(done, includeLyrics: false, includeCover: false);
    await service.pendingTaskWrites;
    expect(store.rows.containsKey(done.id.uri), isFalse);

    // 排队取消清理。
    final gate = Completer<void>();
    kwSource.onResolve = (track, quality) async {
      if (track.id.id == 'slow') await gate.future;
      return PlayableStream(Uri.parse('https://cdn.example.com/a.mp3'));
    };
    final slow = makeTrack(songId: 'slow');
    final queued = makeTrack(sourceKey: 'tx', songId: 'queued');
    service.download(slow, includeLyrics: false, includeCover: false).ignore();
    await waitForStatus(service, slow, DownloadTaskStatus.running);
    service
        .download(queued, includeLyrics: false, includeCover: false)
        .ignore();
    await waitForStatus(service, queued, DownloadTaskStatus.queued);
    await service.pendingTaskWrites;
    expect(store.rows[queued.id.uri]!.status, DownloadTaskIntentStatus.queued);

    service.cancelTrack(queued);
    await service.pendingTaskWrites;
    expect(service.taskForTrack(queued), isNull);
    expect(store.rows.containsKey(queued.id.uri), isFalse);

    // 运行中取消清理。
    service.cancelTrack(slow);
    gate.complete();
    for (var i = 0; i < 200 && service.taskForTrack(slow) != null; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    await service.pendingTaskWrites;
    expect(service.taskForTrack(slow), isNull);
    expect(store.rows.containsKey(slow.id.uri), isFalse);
    expect(store.rows, isEmpty);
  });

  test('持久化写失败不阻断下载', () async {
    store.failWrites = true;
    final service = makeService(dio: okDio());
    addTearDown(service.dispose);
    await service.init();
    final track = makeTrack();
    await service.download(track, includeLyrics: false, includeCover: false);
    await service.pendingTaskWrites;
    expect(service.records.recordFor('kw', '1'), isNotNull);
    expect(service.taskForTrack(track), isNull);
  });

  test('存储不可用（记录未就绪）：跳过任务恢复', () async {
    store.rows[makeTrack().id.uri] = intentFor(makeTrack());
    final unavailableStorage = FakeDownloadStorage(available: false);
    final service = makeService(
      dio: okDio(),
      storageOverride: unavailableStorage,
    );
    addTearDown(service.dispose);
    await service.init();
    expect(service.supported, isFalse);
    expect(service.taskGroups.paused, isEmpty);
    expect(service.taskForTrack(makeTrack()), isNull);
  });

  test('任务意图读取失败：初始化不失败，下载仍可用', () async {
    store.failLoads = true;
    final service = makeService(dio: okDio());
    addTearDown(service.dispose);
    await service.init();
    expect(service.initialized, isTrue);
    expect(service.supported, isTrue);
    expect(service.taskGroups.paused, isEmpty);
    final track = makeTrack();
    await service.download(track, includeLyrics: false, includeCover: false);
    expect(service.records.recordFor('kw', '1'), isNotNull);
    await service.pendingTaskWrites;
    expect(store.rows, isEmpty);
  });

  test('损坏 / 失效行跳过：错误键 / 本地曲目 / 已下载记录不恢复，合法行恢复', () async {
    final downloaded = makeTrack(sourceKey: 'kw', songId: 'downloaded');
    await repository.insert(
      DownloadedTrack(
        originSourceKey: 'kw',
        originSongId: 'downloaded',
        title: '已下载',
        filePath: '/downloads/已下载.mp3',
        sizeBytes: 4,
        downloadedAt: 1,
      ),
    );
    final settings = DownloadTaskIntent(
      key: 'mismatch-key',
      kind: DownloadTaskIntentKind.audio,
      track: makeTrack(sourceKey: 'kw', songId: 'bad-key'),
      quality: '320k',
      status: DownloadTaskIntentStatus.queued,
    );
    final localTrack = const Track(
      id: TrackId('local', 'file:aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'),
      title: '本地',
      origin: TrackOrigin.localFile,
      payload: {'path': '/music/a.mp3'},
    );
    final localIntent = DownloadTaskIntent(
      key: DownloadTask.keyFor(localTrack, DownloadTaskKind.audio),
      kind: DownloadTaskIntentKind.audio,
      track: localTrack,
      quality: '320k',
      status: DownloadTaskIntentStatus.queued,
    );
    final downloadedIntent = intentFor(downloaded);
    final validTrack = makeTrack(sourceKey: 'tx', songId: 'valid');
    final validIntent = intentFor(validTrack);
    store.rows
      ..[settings.key] = settings
      ..[localIntent.key] = localIntent
      ..[downloadedIntent.key] = downloadedIntent
      ..[validIntent.key] = validIntent;

    final service = makeService(dio: okDio());
    addTearDown(service.dispose);
    await service.init();
    await service.pendingTaskWrites;
    expect(service.taskGroups.paused.map((task) => task.key), [
      validIntent.key,
    ]);
    expect(service.taskGroups.paused.single.track.payload, validTrack.payload);
    expect(store.rows.keys, [validIntent.key]);
  });
}

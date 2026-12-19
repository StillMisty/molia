import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:molia/data/download_tasks_repository.dart';
import 'package:molia/data/molia_database.dart';
import 'package:molia/domain/models/download_task_intent.dart';
import 'package:molia/domain/models/track.dart';

import '../support/memory_database.dart';

/// 下载任务意图 drift 仓库：自包含曲目快照往返、损坏行跳过与删除。
void main() {
  late MoliaDatabase db;
  late DownloadTasksRepository repository;

  setUp(() {
    db = openMemoryDatabase();
    repository = DownloadTasksRepository(databaseProvider: () => db);
  });

  tearDown(() => db.close());

  Track makeTrack() => Track(
    id: const TrackId('kw', '1'),
    title: '测试歌曲',
    artists: const [Artist(name: '歌手', id: 'a1')],
    album: '专辑',
    duration: const Duration(seconds: 180),
    artwork: Artwork(
      uri: Uri.parse('https://img.example.com/cover.jpg'),
      fallbacks: [Uri.parse('https://img.example.com/fallback.jpg')],
    ),
    origin: TrackOrigin.lx,
    qualities: const [
      AudioQuality(type: '320k', size: '9MB', hash: 'h1'),
      AudioQuality(type: 'flac', container: 'flac'),
    ],
    payload: const {
      'songmid': '1',
      'raw': {
        'nested': [1, 2, 3],
      },
    },
    platformPageUrl: 'https://example.com/song/1',
    platformAlbumId: 'album-1',
  );

  test('upsert / loadAll：保留曲目 payload 与任务意图字段，remove 删行', () async {
    final track = makeTrack();
    final intent = DownloadTaskIntent(
      key: track.id.uri,
      kind: DownloadTaskIntentKind.audio,
      track: track,
      quality: '320k',
      includeLyrics: false,
      includeCover: true,
      status: DownloadTaskIntentStatus.running,
      updatedAt: 1234,
    );

    await repository.upsert(intent);
    final loaded = await repository.loadAll();
    expect(loaded.single, intent);
    expect(loaded.single.track, track);
    expect(loaded.single.track.payload['raw'], {
      'nested': [1, 2, 3],
    });
    expect(loaded.single.track.artwork!.fallbacks, [
      Uri.parse('https://img.example.com/fallback.jpg'),
    ]);

    // 同 key 覆盖状态。
    await repository.upsert(
      intent.copyWith(status: DownloadTaskIntentStatus.paused, updatedAt: 2000),
    );
    final updated = await repository.loadAll();
    expect(updated.single.status, DownloadTaskIntentStatus.paused);
    expect(updated.single.updatedAt, 2000);

    await repository.remove(intent.key);
    expect(await repository.loadAll(), isEmpty);
    await repository.remove(intent.key); // 不存在静默忽略。
  });

  test('损坏 / 未知枚举 / 缺字段行跳过，其它合法行正常读取', () async {
    final track = makeTrack();
    await repository.upsert(
      DownloadTaskIntent(
        key: track.id.uri,
        kind: DownloadTaskIntentKind.audio,
        track: track,
        quality: '320k',
        status: DownloadTaskIntentStatus.queued,
      ),
    );
    Future<void> insertRaw({
      required String key,
      required String kind,
      required String trackJson,
      required String status,
    }) => db
        .into(db.downloadTasks)
        .insert(
          DownloadTasksCompanion.insert(
            key: key,
            kind: kind,
            trackJson: trackJson,
            status: status,
            updatedAt: const Value(10),
          ),
        );

    await insertRaw(
      key: 'bad-json',
      kind: 'audio',
      trackJson: '{broken',
      status: 'queued',
    );
    await insertRaw(
      key: 'bad-enum',
      kind: 'unknown',
      trackJson: '{"sourceKey":"kw","id":"2"}',
      status: 'queued',
    );
    await insertRaw(
      key: 'bad-track',
      kind: 'lyrics',
      trackJson: '{"sourceKey":"","id":"3"}',
      status: 'paused',
    );
    await insertRaw(
      key: 'other',
      kind: 'lyrics',
      trackJson: '{"sourceKey":"tx","id":"4","title":"其它"}',
      status: 'failed',
    );

    final loaded = await repository.loadAll();
    expect(
      loaded.map((intent) => intent.key),
      containsAll([track.id.uri, 'other']),
    );
    expect(loaded.map((intent) => intent.key), isNot(contains('bad-json')));
    expect(loaded.map((intent) => intent.key), isNot(contains('bad-enum')));
    expect(loaded.map((intent) => intent.key), isNot(contains('bad-track')));
    final other = loaded.firstWhere((intent) => intent.key == 'other');
    expect(other.kind, DownloadTaskIntentKind.lyrics);
    expect(other.status, DownloadTaskIntentStatus.failed);
    expect(other.track.payload, isEmpty);
  });
}

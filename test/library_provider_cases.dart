import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:molia/data/library_repository.dart';
import 'package:molia/data/molia_database.dart';
import 'package:molia/domain/models/library.dart';
import 'package:molia/domain/models/track.dart';
import 'package:molia/providers/library_provider.dart';
import 'package:molia/providers/playback_provider.dart';

import 'support/sync_test_support.dart';

import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';
import 'support/fake_library_repository.dart';
import 'support/memory_database.dart';

/// 计数仓库：增量路径的验收标准是「不查库」，所以直接观察查询次数。
class _CountingLibraryRepository extends LibraryRepository {
  _CountingLibraryRepository({
    required super.databaseProvider,
    required super.stamps,
  });

  int historyListCalls = 0;
  int favoriteKeysCalls = 0;
  int playlistsListCalls = 0;
  int playlistTracksListCalls = 0;

  /// 列表曲目读取尝试次数（含失败）：验证失败后不会每帧重试。
  int playlistTracksAttempts = 0;

  /// 读取 / 写入失败开关：失败结果的验收标准（阶段 / outcome）用。
  bool failReads = false;
  bool failWrites = false;
  bool failHistoryWrites = false;
  bool failPlaylistWrites = false;
  bool failTrackWrites = false;

  /// 一次性闸门：非空时该次查询返回测试控制的快照（用于制造旧快照）。
  Completer<List<PlayHistoryEntry>>? nextHistorySnapshot;
  Completer<Set<String>>? nextFavoriteKeysSnapshot;
  Completer<List<PlaylistInfo>>? nextPlaylistsSnapshot;
  Completer<List<PlaylistTrack>>? nextPlaylistTracksSnapshot;

  @override
  Future<List<PlayHistoryEntry>> listHistory({int limit = kHistoryLimit}) {
    if (failReads) return Future.error(StateError('history read failed'));
    historyListCalls++;
    final gate = nextHistorySnapshot;
    if (gate != null) {
      nextHistorySnapshot = null;
      return gate.future;
    }
    return super.listHistory(limit: limit);
  }

  @override
  Future<Set<String>> favoriteKeys() {
    if (failReads) return Future.error(StateError('favorites read failed'));
    favoriteKeysCalls++;
    final gate = nextFavoriteKeysSnapshot;
    if (gate != null) {
      nextFavoriteKeysSnapshot = null;
      return gate.future;
    }
    return super.favoriteKeys();
  }

  @override
  Future<List<PlaylistInfo>> listPlaylists() {
    if (failReads) return Future.error(StateError('playlists read failed'));
    playlistsListCalls++;
    final gate = nextPlaylistsSnapshot;
    if (gate != null) {
      nextPlaylistsSnapshot = null;
      return gate.future;
    }
    return super.listPlaylists();
  }

  @override
  Future<List<PlaylistTrack>> listPlaylistTracks(int playlistId, {int? limit}) {
    playlistTracksAttempts++;
    if (failReads) return Future.error(StateError('tracks read failed'));
    playlistTracksListCalls++;
    final gate = nextPlaylistTracksSnapshot;
    if (gate != null) {
      nextPlaylistTracksSnapshot = null;
      return gate.future;
    }
    return super.listPlaylistTracks(playlistId, limit: limit);
  }

  @override
  Future<int> addFavorites(List<PlaylistTrack> tracks) {
    if (failWrites) return Future.error(StateError('favorites write failed'));
    return super.addFavorites(tracks);
  }

  @override
  Future<bool> toggleFavorite({
    required String sourceKey,
    required String songId,
    required String title,
    String artist = '',
    String album = '',
    String? coverUrl,
    int? durationMs,
    Map<String, dynamic> raw = const {},
  }) {
    if (failWrites) return Future.error(StateError('favorite toggle failed'));
    return super.toggleFavorite(
      sourceKey: sourceKey,
      songId: songId,
      title: title,
      artist: artist,
      album: album,
      coverUrl: coverUrl,
      durationMs: durationMs,
      raw: raw,
    );
  }

  @override
  Future<int> addTracksToPlaylist(
    int playlistId,
    List<PlaylistTrack> tracks, {
    bool favoriteChange = false,
  }) {
    if (failTrackWrites) {
      return Future.error(StateError('playlist tracks write failed'));
    }
    return super.addTracksToPlaylist(
      playlistId,
      tracks,
      favoriteChange: favoriteChange,
    );
  }

  @override
  Future<int> deleteHistoryEntries(List<TrackKey> keys) {
    if (failWrites) return Future.error(StateError('history write failed'));
    return super.deleteHistoryEntries(keys);
  }

  @override
  Future<int> addHistoryEntries(List<PlayHistoryEntry> entries) {
    if (failHistoryWrites) {
      return Future.error(StateError('history add failed'));
    }
    return super.addHistoryEntries(entries);
  }

  @override
  Future<int> addHistoryTracks(List<PlaylistTrack> tracks, {int? playedAt}) {
    if (failHistoryWrites) {
      return Future.error(StateError('history add failed'));
    }
    return super.addHistoryTracks(tracks, playedAt: playedAt);
  }

  @override
  Future<void> renamePlaylist(int id, String name) {
    if (failPlaylistWrites) {
      return Future.error(StateError('playlist rename failed'));
    }
    return super.renamePlaylist(id, name);
  }

  @override
  Future<void> deletePlaylist(int id) {
    if (failPlaylistWrites) {
      return Future.error(StateError('playlist delete failed'));
    }
    return super.deletePlaylist(id);
  }
}

/// 收藏键读取闸门 + 可关闭的变更事件：复刻生产变更流尚未送达的窗口。
class _GatedFakeLibraryRepository extends FakeLibraryRepository {
  Completer<Set<String>>? nextKeys;

  @override
  Future<Set<String>> favoriteKeys() {
    final gate = nextKeys;
    if (gate != null) {
      nextKeys = null;
      return gate.future;
    }
    return super.favoriteKeys();
  }
}

/// LibraryProvider 测试：内存缓存 / 播放接线 / 收藏 / 导入。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MoliaDatabase db;
  late _CountingLibraryRepository repository;
  late FakePlaybackFacade backend;
  late PlaybackProvider playback;
  late LibraryProvider provider;

  Uint8List lxmcBytes(
    List<Map<String, dynamic>> list, {
    String name = 'list__name_test',
  }) {
    return Uint8List.fromList(
      gzip.encode(
        utf8.encode(
          jsonEncode({
            'type': 'playListPart_v2',
            'data': {'id': 'x', 'name': name, 'list': list},
          }),
        ),
      ),
    );
  }

  Map<String, dynamic> track(int id) => {
    'id': 'wy_$id',
    'name': 'Song $id',
    'singer': 'Artist $id',
    'source': 'wy',
    'interval': '03:00',
    'meta': {
      'songId': id,
      'albumName': 'Album $id',
      'picUrl': 'https://img.example/$id.jpg',
      'qualitys': [
        {'type': '320k', 'size': '2 MiB'},
      ],
      '_qualitys': {
        'flac': {'size': '10 MiB', 'hash': 'h$id'},
      },
    },
  };

  PlayHistoryEntry entry(String songId, {required int playedAt}) =>
      PlayHistoryEntry(
        sourceKey: 'wy',
        songId: songId,
        title: 'Song $songId',
        artist: 'Artist',
        album: 'Album $songId',
        durationMs: 1000,
        raw: {'songId': songId},
        playedAt: playedAt,
      );

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = openMemoryDatabase();
    repository = _CountingLibraryRepository(
      databaseProvider: () => db,
      stamps: testStampIssuer(),
    );
    backend = FakePlaybackFacade();
    playback = buildTestPlaybackProvider(
      facade: backend,
      libraryRepository: repository,
    );
    provider = LibraryProvider(
      repository: repository,
      playbackProvider: playback,
    );
  });

  tearDown(() async {
    provider.dispose();
    playback.dispose();
    await repository.dispose();
    await db.close();
  });

  Future<void> settle() async {
    // 先让 changes 事件送达 provider，再确定性等待其重载 Future 完成
    await Future<void>.delayed(Duration.zero);
    final pending = provider.pendingReload;
    if (pending != null) await pending;
  }

  test('历史写入后缓存自动失效并重载', () async {
    await provider.refreshHistory();
    expect(provider.history, isEmpty);

    await repository.addHistoryEntry(
      PlayHistoryEntry(
        sourceKey: 'wy',
        songId: '1',
        title: 'Song 1',
        artist: 'Artist',
        album: 'Album',
        durationMs: 1000,
        raw: {'songId': 1},
        playedAt: 1,
      ),
    );
    await settle();

    expect(provider.history, hasLength(1));
    expect(provider.history.single.songId, '1');
  });

  test('历史快照是只读视图：不能反向修改缓存', () async {
    await repository.addHistoryEntry(entry('1', playedAt: 1));
    await provider.refreshHistory(force: true);

    final snapshot = provider.state;
    expect(
      () => snapshot.history.add(snapshot.history.single),
      throwsUnsupportedError,
      reason: '大列表用零拷贝只读视图，快照与缓存解耦',
    );
    expect(provider.history, hasLength(1));
  });

  test('历史重播不即时重排：停留期间顺序冻结，重进时才按最近播放刷新', () async {
    await repository.addHistoryEntry(entry('1', playedAt: 1));
    await repository.addHistoryEntry(entry('2', playedAt: 2));
    await repository.addHistoryEntry(entry('3', playedAt: 3));
    // 首屏显式重载：采用仓库顺序（最近播放倒序）。
    await provider.refreshHistory(force: true);
    expect([for (final item in provider.history) item.songId], ['3', '2', '1']);

    // 重播最旧一条：DB 里它已是最新，内存顺序不动、数据更新。
    await repository.addHistoryEntry(entry('1', playedAt: 100));
    await settle();
    expect([for (final item in provider.history) item.songId], ['3', '2', '1']);
    expect(provider.history.last.playedAt, 100, reason: '数据要更新，位置不动');

    // 重新进入播放历史 / 本地歌曲合集时刷新。
    provider.resortHistoryByRecency();
    expect([for (final item in provider.history) item.songId], ['1', '3', '2']);
  });

  test('历史合并：全新条目插到最前，已有条目相对顺序不动', () async {
    await repository.addHistoryEntry(entry('1', playedAt: 1));
    await repository.addHistoryEntry(entry('2', playedAt: 2));
    await provider.refreshHistory(force: true);
    expect([for (final item in provider.history) item.songId], ['2', '1']);

    // 全新条目：按最近优先插到最前。
    await repository.addHistoryEntry(entry('3', playedAt: 3));
    await settle();
    expect([for (final item in provider.history) item.songId], ['3', '2', '1']);

    // 新条目 + 重播旧条目同时发生：新条目在前、旧条目原位。
    await repository.addHistoryEntry(entry('4', playedAt: 4));
    await repository.addHistoryEntry(entry('2', playedAt: 50));
    await settle();
    expect(
      [for (final item in provider.history) item.songId],
      ['4', '3', '2', '1'],
    );

    // 「加入列表 → 播放历史」同样只落库：内存顺序等下次重进刷新。
    await provider.addTracksToHistory([
      PlaylistTrack(
        playlistId: 0,
        sourceKey: 'wy',
        songId: '2',
        title: 'Song 2',
        artist: 'Artist',
        album: 'Album 2',
        durationMs: 1000,
        raw: const {'songId': 2},
        addedAt: 0,
      ),
    ]);
    await settle();
    expect(
      [for (final item in provider.history) item.songId],
      ['4', '3', '2', '1'],
    );
    provider.resortHistoryByRecency();
    expect(
      [for (final item in provider.history) item.songId],
      ['2', '4', '3', '1'],
    );
  });

  test('批量加入历史：顺序由写入侧决定（后写入的在前）', () async {
    PlaylistTrack track(String songId) => PlaylistTrack(
      playlistId: 0,
      sourceKey: 'wy',
      songId: songId,
      title: 'Song $songId',
      addedAt: 0,
    );

    final outcome = await provider.addTracksToHistory([track('1'), track('2')]);
    expect(outcome.changed, 2);
    await settle();
    // 写路径按传入顺序盖递增 playedAt；仓库倒序查询让整批倒序出现。
    expect([for (final item in provider.history) item.songId], ['2', '1']);
    expect(
      provider.history.first.playedAt,
      greaterThan(provider.history.last.playedAt),
    );
  });

  test('历史增量：单条写入直接打补丁，不回查仓库', () async {
    await repository.addHistoryEntry(entry('1', playedAt: 1));
    await provider.refreshHistory(force: true);
    repository.historyListCalls = 0;

    // 全新条目：插到最前，不查库。
    await repository.addHistoryEntry(entry('2', playedAt: 2));
    await settle();
    expect(repository.historyListCalls, 0, reason: 'payload 变化不应 listHistory');
    expect([for (final item in provider.history) item.songId], ['2', '1']);

    // 重播已有条目：原位替换内容（order 不变），仍不查库。
    await repository.addHistoryEntry(entry('1', playedAt: 9));
    await settle();
    expect(repository.historyListCalls, 0);
    expect([for (final item in provider.history) item.songId], ['2', '1']);
    expect(provider.history.last.playedAt, 9);
  });

  test('历史整表变更（无载荷）仍回查；未加载时单条载荷只保持 dirty', () async {
    // 未加载：缓存没有基线，单条写入不回查、也不伪造内存历史。
    await repository.addHistoryEntry(entry('1', playedAt: 1));
    await settle();
    expect(repository.historyListCalls, 0);
    expect(provider.history, isEmpty);

    await provider.refreshHistory();
    expect(provider.history, hasLength(1));
    repository.historyListCalls = 0;

    // 批量写入没有单条载荷：保持整表重载。
    await repository.addHistoryEntries([entry('2', playedAt: 2)]);
    await settle();
    expect(repository.historyListCalls, 1);
    expect([for (final item in provider.history) item.songId], ['2', '1']);
  });

  test('历史增量：全量重载进行中到达的单条写入不会被旧快照覆盖', () async {
    await repository.addHistoryEntry(entry('1', playedAt: 1));
    await provider.refreshHistory(force: true);
    repository.historyListCalls = 0;

    final gate = Completer<List<PlayHistoryEntry>>();
    repository.nextHistorySnapshot = gate;

    // 批量写入（无载荷）触发全表重载；查询被闸门挂起。
    await repository.addHistoryEntries([entry('2', playedAt: 2)]);
    await Future<void>.delayed(Duration.zero);
    expect(repository.historyListCalls, 1);

    // 查询未完成时写入单条：只缓冲，不能再发起查询。
    await repository.addHistoryEntry(entry('3', playedAt: 3));
    await Future<void>.delayed(Duration.zero);
    expect(repository.historyListCalls, 1);

    // 旧快照（不含 3）落地后，缓冲条目必须补进来。
    gate.complete([entry('2', playedAt: 2), entry('1', playedAt: 1)]);
    await settle();

    expect(repository.historyListCalls, 1);
    expect([for (final item in provider.history) item.songId], ['3', '2', '1']);
  });

  test('playHistory：还原 SourceTrack（raw/qualities/时长）并委托播放', () async {
    await repository.addHistoryEntry(
      PlayHistoryEntry(
        sourceKey: 'wy',
        songId: '1',
        title: 'Song 1',
        artist: 'Artist',
        album: 'Album',
        coverUrl: 'https://img.example/1.jpg',
        durationMs: 1000,
        raw: {
          'songId': 1,
          'qualitys': [
            {'type': '320k', 'size': '2 MiB'},
          ],
          '_qualitys': {
            'flac': {'size': '10 MiB', 'hash': 'h1'},
          },
        },
        playedAt: 1,
      ),
    );
    await settle();
    await provider.refreshHistory(force: true);

    await provider.playHistory(provider.history, 0, contextName: '最近播放');

    final request = backend.lastRequest;
    expect(request, isNotNull);
    expect(request!.tracks, hasLength(1));
    expect(request.startIndex, 0);
    expect(request.context?.name, '最近播放');
    final track = request.tracks.single;
    expect(track.id.sourceKey, 'wy');
    expect(track.id.id, '1');
    expect(track.title, 'Song 1');
    expect(track.payload['songId'], 1);
    // .lxmc 导入的 wy raw 只有 songId；播放前补齐脚本取链用的 songmid。
    expect(track.payload['songmid'], '1');
    expect(track.qualities.map((q) => q.type), containsAll(['320k', 'flac']));
    expect(track.qualities.firstWhere((q) => q.type == 'flac').hash, 'h1');
    expect(track.duration, const Duration(seconds: 1));
  });

  test('playPlaylistTracks：列表曲目委托播放', () async {
    final result = await provider.importLxmcBytes(
      lxmcBytes([track(1), track(2)]),
    );
    expect(result.imported, 2);

    final tracks = await provider.loadPlaylistTracks(
      result.playlistId,
      force: true,
    );
    await provider.playPlaylistTracks(tracks, 1, contextName: 'test');

    final request = backend.lastRequest;
    expect(request!.tracks, hasLength(2));
    expect(request.startIndex, 1);
    expect(request.tracks[1].payload['songId'], 2);
    expect(request.tracks[1].payload['songmid'], '2');
  });

  test('raw 规范 id 补齐：只增不删，已有值不覆盖', () async {
    await repository.addHistoryEntry(
      PlayHistoryEntry(
        sourceKey: 'wy',
        songId: '1',
        title: 'T',
        raw: {'songId': 1, 'albumName': 'A'},
        playedAt: 1,
      ),
    );
    await settle();
    await provider.refreshHistory(force: true);
    await provider.playHistory(provider.history, 0);

    final payload = backend.lastRequest!.tracks.single.payload;
    expect(payload['songmid'], '1');
    expect(payload['songId'], 1);
    expect(payload['albumName'], 'A');

    // 已有规范字段时保留原值（不覆盖）。
    await repository.addHistoryEntry(
      PlayHistoryEntry(
        sourceKey: 'wy',
        songId: '2',
        title: 'T2',
        raw: {'songId': 2, 'songmid': 'orig'},
        playedAt: 2,
      ),
    );
    await settle();
    await provider.refreshHistory(force: true);
    // 播放行为会经观察者写入历史，顺序不再作为本用例断言点：显式挑出
    // 已带规范 songmid 的 song 2 验证原有值保留。
    final second = provider.history.firstWhere((entry) => entry.songId == '2');
    await provider.playHistory([second], 0);
    expect(backend.lastRequest!.tracks.single.payload['songmid'], 'orig');
  });

  test('收藏切换：状态缓存 + 默认收藏列表', () async {
    expect(provider.isFavorite('wy', '1'), isFalse);

    final added = await provider.toggleFavorite(
      sourceKey: 'wy',
      songId: '1',
      title: 'Song 1',
      raw: {'songId': 1},
    );
    expect(added.isFailure, isFalse);
    expect(added.isFavorite, isTrue);
    expect(provider.isFavorite('wy', '1'), isTrue);
    expect(await repository.favoriteKeys(), {'wy:1'});

    final removed = await provider.toggleFavorite(
      sourceKey: 'wy',
      songId: '1',
      title: 'Song 1',
    );
    expect(removed.isFailure, isFalse);
    expect(removed.isFavorite, isFalse);
    expect(provider.isFavorite('wy', '1'), isFalse);
  });

  test('收藏增量：单曲切换补丁缓存与计数，不做整表校准', () async {
    await provider.toggleFavorite(
      sourceKey: 'wy',
      songId: '1',
      title: 'Song 1',
      raw: {'songId': 1},
    );
    await settle();
    await provider.refreshPlaylists(force: true);
    await provider.ensureFavoritesLoaded(force: true);
    final favorites = provider.playlists.singleWhere((p) => p.isFavorites);
    await provider.loadPlaylistTracks(favorites.id, force: true);
    expect(provider.playlists.single.trackCount, 1);

    repository.favoriteKeysCalls = 0;
    repository.playlistsListCalls = 0;
    repository.playlistTracksListCalls = 0;

    final second = await provider.toggleFavorite(
      sourceKey: 'wy',
      songId: '2',
      title: 'Song 2',
      raw: {'songId': 2},
    );
    expect(second.isFailure, isFalse);
    expect(second.isFavorite, isTrue);
    await settle();
    expect(provider.isFavorite('wy', '2'), isTrue);
    expect(repository.favoriteKeysCalls, 0, reason: '不应重查收藏键');
    expect(repository.playlistsListCalls, 0, reason: '不应重查列表计数');
    expect(repository.playlistTracksListCalls, 0, reason: '不应重查收藏列表');
    expect(provider.playlists.single.trackCount, 2);
    expect(
      provider.playlistTracksView(favorites.id).tracks!.map((t) => t.songId),
      ['1', '2'],
    );

    final removedSecond = await provider.toggleFavorite(
      sourceKey: 'wy',
      songId: '2',
      title: 'Song 2',
    );
    expect(removedSecond.isFailure, isFalse);
    expect(removedSecond.isFavorite, isFalse);
    await settle();
    expect(provider.isFavorite('wy', '2'), isFalse);
    expect(repository.favoriteKeysCalls, 0);
    expect(repository.playlistsListCalls, 0);
    expect(repository.playlistTracksListCalls, 0);
    expect(provider.playlists.single.trackCount, 1);
    expect(
      provider.playlistTracksView(favorites.id).tracks!.map((t) => t.songId),
      ['1'],
    );
  });

  test('收藏整表变更（无载荷）仍做全量校准', () async {
    await provider.toggleFavorite(
      sourceKey: 'wy',
      songId: '1',
      title: 'Song 1',
      raw: {'songId': 1},
    );
    await settle();
    await provider.refreshPlaylists(force: true);
    await provider.ensureFavoritesLoaded(force: true);
    final favorites = provider.playlists.singleWhere((p) => p.isFavorites);
    await provider.loadPlaylistTracks(favorites.id, force: true);

    repository.favoriteKeysCalls = 0;
    repository.playlistsListCalls = 0;
    repository.playlistTracksListCalls = 0;

    // 批量取消收藏：写入侧只能广播无载荷变化，走整表校准。
    expect(
      (await provider.removeTracksFromFavorites([
        (sourceKey: 'wy', songId: '1'),
      ])).changed,
      1,
    );
    await settle();
    expect(provider.isFavorite('wy', '1'), isFalse);
    expect(repository.favoriteKeysCalls, 1);
    expect(repository.playlistTracksListCalls, 1);
    expect(repository.playlistsListCalls, 1);
    expect(provider.playlists.single.trackCount, 0);
    expect(provider.playlistTracksView(favorites.id).tracks, isEmpty);
  });

  test('收藏增量：全量校准进行中到达的 toggle 不会被旧快照覆盖', () async {
    await provider.toggleFavorite(
      sourceKey: 'wy',
      songId: '1',
      title: 'Song 1',
      raw: {'songId': 1},
    );
    await settle();
    await provider.refreshPlaylists(force: true);
    await provider.ensureFavoritesLoaded(force: true);
    final favorites = provider.playlists.singleWhere((p) => p.isFavorites);
    await provider.loadPlaylistTracks(favorites.id, force: true);

    // 另一个列表上的无载荷 favorites 事件（不改变收藏内容），只用来启动校准。
    final scratch = await repository.createPlaylist('scratch');
    await repository.addTrackToPlaylist(
      scratch,
      PlaylistTrack(
        playlistId: scratch,
        sourceKey: 'wy',
        songId: 'x',
        title: 'X',
        addedAt: 0,
      ),
    );
    await settle();
    // 列表集合变化会清空曲目缓存，重新加载默认收藏列表后再制造旧快照。
    await provider.loadPlaylistTracks(favorites.id, force: true);

    final staleKeys = await repository.favoriteKeys();
    final staleTracks = await repository.listPlaylistTracks(favorites.id);
    final stalePlaylists = await repository.listPlaylists();
    repository.favoriteKeysCalls = 0;
    repository.playlistsListCalls = 0;
    repository.playlistTracksListCalls = 0;

    final keysGate = Completer<Set<String>>();
    final tracksGate = Completer<List<PlaylistTrack>>();
    final playlistsGate = Completer<List<PlaylistInfo>>();
    repository.nextFavoriteKeysSnapshot = keysGate;
    repository.nextPlaylistTracksSnapshot = tracksGate;
    repository.nextPlaylistsSnapshot = playlistsGate;

    // 触发无载荷校准；三个查询都被闸门挂起。
    await repository.removeTracksFromPlaylist(scratch, [
      (sourceKey: 'wy', songId: 'x'),
    ], favoriteChange: true);
    await Future<void>.delayed(Duration.zero);
    expect(repository.favoriteKeysCalls, 1);

    // 校准未完成时收藏新曲目：立即打补丁并进入重放队列。
    final addedDuringCalibration = await provider.toggleFavorite(
      sourceKey: 'wy',
      songId: '2',
      title: 'Song 2',
      raw: {'songId': 2},
    );
    expect(addedDuringCalibration.isFailure, isFalse);
    expect(addedDuringCalibration.isFavorite, isTrue);
    await Future<void>.delayed(Duration.zero);
    expect(repository.favoriteKeysCalls, 1, reason: '不能因 toggle 再查一次');

    // 旧快照（不含 2）落地：重放后键 / 行 / 计数都必须保留。
    keysGate.complete(staleKeys);
    tracksGate.complete(staleTracks);
    playlistsGate.complete(stalePlaylists);
    await settle();

    expect(repository.favoriteKeysCalls, 1);
    expect(repository.playlistTracksListCalls, 1);
    expect(repository.playlistsListCalls, 1);
    expect(provider.isFavorite('wy', '2'), isTrue);
    expect(provider.playlists.singleWhere((p) => p.isFavorites).trackCount, 2);
    expect(
      provider.playlistTracksView(favorites.id).tracks!.map((t) => t.songId),
      ['1', '2'],
    );
  });

  test('收藏键整表读取在途时收藏：旧快照不能覆盖刚写入的键', () async {
    // 先建好收藏列表并完成首轮加载，避免本轮 toggle 又触发列表创建
    // （列表创建会启动另一次校准，测不到 ensure 的在途覆盖）。
    await provider.toggleFavorite(
      sourceKey: 'wy',
      songId: 'seed',
      title: 'Seed',
      raw: {'songId': 'seed'},
    );
    await settle();
    await provider.refreshPlaylists(force: true);
    await provider.ensureFavoritesLoaded(force: true);
    await settle();

    final staleKeys = await repository.favoriteKeys();
    repository.favoriteKeysCalls = 0;
    final gate = Completer<Set<String>>();
    repository.nextFavoriteKeysSnapshot = gate;

    // 启动一次仍在途的整表读取（对应启动时收藏页的 ensureFavoritesLoaded）。
    final ensure = provider.ensureFavoritesLoaded(force: true);
    await Future<void>.delayed(Duration.zero);
    expect(repository.favoriteKeysCalls, 1);

    // 读取未落地时收藏新曲目：立即打补丁并记录待重放状态。
    final outcome = await provider.toggleFavorite(
      sourceKey: 'wy',
      songId: '1',
      title: 'Song 1',
      raw: {'songId': 1},
    );
    expect(outcome.isFailure, isFalse);
    expect(outcome.isFavorite, isTrue);
    await Future<void>.delayed(Duration.zero);
    expect(provider.isFavorite('wy', '1'), isTrue);

    // 不含新曲目的旧快照最后落地：重放后键必须保留。
    gate.complete(staleKeys);
    await ensure;
    await settle();

    expect(
      provider.isFavorite('wy', '1'),
      isTrue,
      reason: '在途旧快照不能覆盖已落库的收藏（播放页心形会回空心）',
    );
  });

  test('收藏键读取在途时收藏：异步事件未到，快照仍保持已收藏', () async {
    final fake = _GatedFakeLibraryRepository()..suppressChanges = true;
    addTearDown(fake.dispose);
    final local = LibraryProvider(repository: fake, playbackProvider: playback);
    addTearDown(local.dispose);

    await local.toggleFavorite(
      sourceKey: 'wy',
      songId: 'seed',
      title: 'Seed',
      raw: {'songId': 'seed'},
    );
    await local.refreshPlaylists(force: true);
    await local.ensureFavoritesLoaded(force: true);
    final staleKeys = await fake.favoriteKeys();

    final gate = Completer<Set<String>>();
    fake.nextKeys = gate;
    final reading = local.ensureFavoritesLoaded(force: true);
    await Future<void>.delayed(Duration.zero);

    final outcome = await local.toggleFavorite(
      sourceKey: 'wy',
      songId: '1',
      title: 'Song 1',
      raw: {'songId': 1},
    );
    expect(outcome.isFavorite, isTrue);
    await Future<void>.delayed(Duration.zero);
    expect(local.state.isFavorite('wy', '1'), isTrue);

    // 旧快照不含 1：事件仍未派发，写入口必须自己把最终状态重放回来。
    gate.complete(staleKeys);
    await reading;
    await Future<void>.delayed(Duration.zero);

    expect(
      local.state.isFavorite('wy', '1'),
      isTrue,
      reason: '播放页心形读的是 LibraryState 快照，不能被旧键快照打回空心',
    );
    expect(local.state.favoriteKeys, contains('wy:1'));
  });

  test('收藏键两个在途读取：后发起的快照优先，旧快照不能回滚', () async {
    final staleGate = Completer<Set<String>>();
    repository.nextFavoriteKeysSnapshot = staleGate;
    final staleRead = provider.ensureFavoritesLoaded(force: true);
    await Future<void>.delayed(Duration.zero);

    final freshGate = Completer<Set<String>>();
    repository.nextFavoriteKeysSnapshot = freshGate;
    final freshRead = provider.ensureFavoritesLoaded(force: true);
    await Future<void>.delayed(Duration.zero);

    // 后发起的读取先落地，旧读取最后落地：旧结果必须丢弃。
    freshGate.complete({'wy:fresh'});
    await freshRead;
    staleGate.complete({});
    await staleRead;

    expect(provider.isFavorite('wy', 'fresh'), isTrue);
    expect(provider.isFavorite('wy', 'stale'), isFalse);
  });

  test('导入后列表缓存刷新，重复导入幂等', () async {
    final first = await provider.importLxmcBytes(lxmcBytes([track(1)]));
    expect(first.imported, 1);
    expect(provider.playlists, hasLength(1));
    expect(provider.playlists.single.name, 'test');
    expect(provider.playlists.single.trackCount, 1);

    final again = await provider.importLxmcBytes(lxmcBytes([track(1)]));
    expect(again.imported, 0);
    expect(again.reusedPlaylist, isTrue);
    expect(provider.playlists.single.trackCount, 1);
  });

  test('removeTrackFromPlaylist / clearHistory 生效', () async {
    final result = await provider.importLxmcBytes(lxmcBytes([track(1)]));
    await provider.loadPlaylistTracks(result.playlistId, force: true);
    final tracks = provider.playlistTracksView(result.playlistId).tracks!;
    expect(await provider.removeTrackFromPlaylist(tracks.single), isTrue);
    await settle();
    expect(
      provider.playlistTracksView(result.playlistId).tracks ?? const [],
      isEmpty,
    );

    await repository.addHistoryEntry(
      PlayHistoryEntry(
        sourceKey: 'wy',
        songId: '2',
        title: 'T',
        raw: const {},
        playedAt: 1,
      ),
    );
    await settle();
    expect(provider.history, isNotEmpty);
    await provider.clearHistory();
    await settle();
    expect(provider.history, isEmpty);
  });

  test('批量操作：新建 / 复制 / 重排 / 批量移除 / 批量删历史', () async {
    final target = await provider.createPlaylist('Target');
    final result = await provider.importLxmcBytes(
      lxmcBytes([track(1), track(2)]),
    );
    final sourceTracks = await provider.loadPlaylistTracks(
      result.playlistId,
      force: true,
    );

    // 复制到 target；重复复制幂等。
    expect(
      (await provider.addTracksToPlaylist(target, sourceTracks)).changed,
      2,
    );
    expect(
      (await provider.addTracksToPlaylist(target, sourceTracks)).changed,
      0,
    );
    var targetTracks = await provider.loadPlaylistTracks(target, force: true);
    expect(targetTracks.map((t) => t.songId), ['1', '2']);

    // 重排：按传入顺序回写 sortOrder。
    await provider.reorderPlaylistTracks(target, [
      targetTracks[1],
      targetTracks[0],
    ]);
    targetTracks = await provider.loadPlaylistTracks(target, force: true);
    expect(targetTracks.map((t) => t.songId), ['2', '1']);

    // 批量移除：缓存静默校准。
    expect(
      (await provider.removeTracksFromPlaylist(target, [
        targetTracks.first,
      ])).changed,
      1,
    );
    await settle();
    expect(provider.playlistTracksView(target).tracks?.map((t) => t.songId), [
      '1',
    ]);

    // 历史：复制到列表 + 批量删除（乐观更新）。
    await repository.addHistoryEntry(
      PlayHistoryEntry(
        sourceKey: 'wy',
        songId: '9',
        title: 'H9',
        raw: const {},
        playedAt: 2,
      ),
    );
    await repository.addHistoryEntry(
      PlayHistoryEntry(
        sourceKey: 'wy',
        songId: '8',
        title: 'H8',
        raw: const {},
        playedAt: 1,
      ),
    );
    await settle();
    expect(
      (await provider.addTracksToPlaylist(target, [
        for (final entry in provider.history)
          PlaylistTrack.fromHistoryEntry(entry, addedAt: 0),
      ])).changed,
      2,
    );
    expect((await provider.deleteHistoryEntries(provider.history)).changed, 2);
    expect(provider.history, isEmpty);
    await settle();
    expect(provider.history, isEmpty);
  });

  test('导入同名列表 / 曲目加入历史 / 历史收藏', () async {
    final source = await provider.importLxmcBytes(lxmcBytes([track(1)]));
    final tracks = await provider.loadPlaylistTracks(
      source.playlistId,
      force: true,
    );

    // 导入同名列表：首次新增，重复导入幂等复用。
    final imported = await provider.importTracksAsPlaylist(
      name: '外部歌单',
      tracks: tracks,
    );
    expect(imported.added, 1);
    expect(imported.total, 1);
    expect(
      provider.playlists.any((playlist) => playlist.id == imported.playlistId),
      isTrue,
    );
    final again = await provider.importTracksAsPlaylist(
      name: '外部歌单',
      tracks: tracks,
    );
    expect(again.playlistId, imported.playlistId);
    expect(again.added, 0);

    // 曲目加入播放历史。
    expect((await provider.addTracksToHistory(tracks)).changed, 1);
    await settle();
    expect(provider.history.single.songId, '1');

    // 历史条目收藏进默认收藏列表。
    expect(
      (await provider.addTracksToFavorites([
        for (final entry in provider.history)
          PlaylistTrack.fromHistoryEntry(entry, addedAt: 0),
      ])).changed,
      1,
    );
    expect(provider.isFavorite('wy', '1'), isTrue);

    // 历史条目再次加入历史 = 置顶（不产生重复行）。
    await provider.addTracksToHistory([
      for (final entry in provider.history)
        PlaylistTrack.fromHistoryEntry(entry, addedAt: 0),
    ]);
    await settle();
    expect(provider.history, hasLength(1));
    expect(provider.history.single.songId, '1');
  });

  test('toggleFavoriteTrack：领域 Track 是收藏的唯一写入口', () async {
    final domainTrack = Track(
      id: const TrackId('wy', '1'),
      title: 'Song 1',
      artists: const [Artist(name: 'Artist 1')],
      album: 'Album 1',
      duration: const Duration(seconds: 30),
      origin: TrackOrigin.lx,
      payload: const {'songId': 1},
    );

    expect(provider.isFavorite('wy', '1'), isFalse);
    final added = await provider.toggleFavoriteTrack(domainTrack);
    expect(added.isFailure, isFalse);
    expect(added.isFavorite, isTrue);
    expect(provider.isFavorite('wy', '1'), isTrue);

    final stored = await repository.listPlaylistTracks(
      (await repository.listPlaylists())
          .firstWhere((playlist) => playlist.isFavorites)
          .id,
    );
    expect(stored.single.songId, '1');
    expect(stored.single.raw['songId'], 1);
  });

  group('读取 / 写入结果', () {
    test('列表首次读取失败 → failed；重试成功 → ready 且有数据', () async {
      repository.failReads = true;
      await repository.createPlaylist('测试列表');
      await settle();
      expect(provider.playlistsState.isFailed, isTrue);

      repository.failReads = false;
      await provider.refreshPlaylists(force: true);
      expect(provider.playlistsState.isReady, isTrue);
      expect(provider.playlists.map((p) => p.name), ['测试列表']);
    });

    test('历史首次读取失败 → failed；重试成功 → ready', () async {
      repository.failReads = true;
      await provider.refreshHistory();
      expect(provider.historyState.isFailed, isTrue);

      repository.failReads = false;
      await provider.refreshHistory(force: true);
      expect(provider.historyState.isReady, isTrue);
    });

    test('列表曲目读取失败 → failed；重复 ensure 不重试；force 才恢复', () async {
      final playlistId = await repository.createPlaylist('测试列表');
      await repository.addTrackToPlaylist(
        playlistId,
        PlaylistTrack(
          playlistId: playlistId,
          sourceKey: 'wy',
          songId: '1',
          title: 'Song 1',
          addedAt: 0,
        ),
      );
      await provider.refreshPlaylists();
      repository.failReads = true;

      provider.ensurePlaylistTracks(playlistId);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      var view = provider.playlistTracksView(playlistId);
      expect(view.failed, isTrue, reason: '不能把失败伪装成空列表');
      expect(view.tracks, isNull);

      // 收藏页每帧都会 sync → ensure。失败的读取不能被清错重试，否则
      // 「失败 → loading → 再失败」会变成永久转圈（Windows 上出现过）。
      final attempts = repository.playlistTracksAttempts;
      expect(attempts, 1);
      for (var i = 0; i < 5; i++) {
        provider.ensurePlaylistTracks(playlistId);
      }
      await Future<void>.delayed(Duration.zero);
      expect(repository.playlistTracksAttempts, attempts, reason: '失败后不能每帧重试');
      expect(provider.playlistTracksView(playlistId).failed, isTrue);

      repository.failReads = false;
      provider.ensurePlaylistTracks(playlistId, force: true);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      view = provider.playlistTracksView(playlistId);
      expect(view.ready, isTrue);
      expect(view.tracks!.single.songId, '1');
    });

    test('列表元数据变化（封面 / 改名）不清列表曲目缓存', () async {
      final playlistId = await repository.createPlaylist('测试列表');
      await repository.addTrackToPlaylist(
        playlistId,
        PlaylistTrack(
          playlistId: playlistId,
          sourceKey: 'wy',
          songId: '1',
          title: 'Song 1',
          addedAt: 0,
        ),
      );
      await provider.refreshPlaylists(force: true);
      await provider.loadPlaylistTracks(playlistId);
      await settle();
      expect(provider.playlistTracksView(playlistId).tracks, hasLength(1));
      final attempts = repository.playlistTracksAttempts;

      // 换封面 / 改名都只写列表行：收藏页不能因此重新进入曲目加载态。
      await provider.setPlaylistCoverKey(playlistId, 'playlist:$playlistId');
      await settle();
      await provider.renamePlaylist(playlistId, '改名后');
      await settle();

      final view = provider.playlistTracksView(playlistId);
      expect(view.ready, isTrue, reason: '元数据更新不能把列表打回 loading');
      expect(view.tracks, hasLength(1));
      expect(
        repository.playlistTracksAttempts,
        attempts,
        reason: '列表行写入不应触发曲目重读',
      );
      expect(provider.playlists.single.name, '改名后');
      expect(provider.playlists.single.coverKey, 'playlist:$playlistId');
    });

    test('删除列表作废它的曲目读投影', () async {
      final playlistId = await repository.createPlaylist('待删除');
      await repository.addTrackToPlaylist(
        playlistId,
        PlaylistTrack(
          playlistId: playlistId,
          sourceKey: 'wy',
          songId: '1',
          title: 'Song 1',
          addedAt: 0,
        ),
      );
      await provider.refreshPlaylists(force: true);
      await provider.loadPlaylistTracks(playlistId);
      await settle();
      expect(provider.playlistTracksView(playlistId).tracks, hasLength(1));

      await repository.deletePlaylist(playlistId);
      await settle();

      expect(provider.playlists, isEmpty);
      final view = provider.playlistTracksView(playlistId);
      expect(view.tracks, isNull);
      expect(view.loading, isTrue, reason: '删除后曲目缓存必须丢弃');
    });

    test('未缓存列表的曲目读取在途时收到曲目变更：不崩溃，落地后 ready', () async {
      final playlistId = await repository.createPlaylist('在途');
      await provider.refreshPlaylists(force: true);
      await settle();

      final track = PlaylistTrack(
        playlistId: playlistId,
        sourceKey: 'wy',
        songId: '1',
        title: 'Song 1',
        addedAt: 0,
      );
      final gate = Completer<List<PlaylistTrack>>();
      repository.nextPlaylistTracksSnapshot = gate;
      provider.ensurePlaylistTracks(playlistId);
      await Future<void>.delayed(Duration.zero);
      expect(provider.playlistTracksView(playlistId).loading, isTrue);

      // 在途读取期间写入曲目：quiet 重载会命中「列表还没有缓存值」并跳过
      //（旧实现会在这里对 null 值强解包，抛未捕获异常）。
      await repository.addTrackToPlaylist(playlistId, track);
      await settle();

      gate.complete([track]);
      await settle();
      final view = provider.playlistTracksView(playlistId);
      expect(view.ready, isTrue);
      expect(view.tracks, hasLength(1));
    });

    test('releaseBrowseCaches：清列表曲目 / 错误，保留收藏键、清单与历史；在途读取作废', () async {
      final playlistId = await repository.createPlaylist('测试列表');
      await repository.addTrackToPlaylist(
        playlistId,
        PlaylistTrack(
          playlistId: playlistId,
          sourceKey: 'wy',
          songId: '1',
          title: 'Song 1',
          addedAt: 0,
        ),
      );
      await provider.refreshPlaylists(force: true);
      await provider.refreshHistory();
      await repository.addHistoryEntry(entry('1', playedAt: 1));
      await settle();
      await provider.toggleFavorite(sourceKey: 'wy', songId: '9', title: 'Fav');
      await provider.loadPlaylistTracks(playlistId);
      expect(provider.playlistTracksView(playlistId).tracks, hasLength(1));

      // 释放前的在途读取：释放后既不能挡住新读取，也不能把旧结果写回。
      final gate = Completer<List<PlaylistTrack>>();
      repository.nextPlaylistTracksSnapshot = gate;
      provider.ensurePlaylistTracks(playlistId, force: true);
      await Future<void>.delayed(Duration.zero);
      expect(provider.playlistTracksView(playlistId).loading, isTrue);

      provider.releaseBrowseCaches();
      expect(provider.playlistTracksView(playlistId).tracks, isNull);
      expect(provider.playlistTracksView(playlistId).failed, isFalse);
      expect(provider.playlists.map((p) => p.name), contains('测试列表'));
      expect(provider.history.single.songId, '1');
      expect(provider.isFavorite('wy', '9'), isTrue);

      // 页面恢复重建时 ensure：旧请求仍在途，新读取不能被 loading 标记挡住。
      provider.ensurePlaylistTracks(playlistId);
      for (
        var i = 0;
        i < 50 && provider.playlistTracksView(playlistId).tracks == null;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      expect(
        provider.playlistTracksView(playlistId).tracks!.single.songId,
        '1',
      );

      // 旧请求（旧列表）落地：作废，不覆盖刚加载的新结果。
      gate.complete(const []);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(
        provider.playlistTracksView(playlistId).tracks!.single.songId,
        '1',
        reason: '释放前发出的读取结果不能再写回缓存',
      );
    });

    test('浏览缓存 LRU：超过上限淘汰最久未访问，当前列表不被淘汰', () async {
      final ids = <int>[];
      for (var i = 0; i <= LibraryProvider.kPlaylistTracksCacheLimit; i++) {
        final id = await repository.createPlaylist('LRU $i');
        ids.add(id);
        await repository.addTrackToPlaylist(
          id,
          PlaylistTrack(
            playlistId: id,
            sourceKey: 'wy',
            songId: 'lru$i',
            title: 'LRU $i',
            addedAt: i,
          ),
        );
      }
      await settle();

      // 填满上限后逐个读入，最后访问的列表是队尾。
      for (var i = 0; i < LibraryProvider.kPlaylistTracksCacheLimit; i++) {
        await provider.loadPlaylistTracks(ids[i]);
        expect(provider.playlistTracksView(ids[i]).tracks, hasLength(1));
      }
      // 再看一眼当前列表（A）：A 变成最近访问，B 成为最久未访问。
      provider.playlistTracksView(ids[0]);

      // 打开第 6 个列表：触发淘汰，应该淘汰 B 而不是当前列表 A。
      await provider.loadPlaylistTracks(ids.last);
      expect(
        provider.playlistTracksView(ids[0]).tracks,
        isNotNull,
        reason: '当前正在看的列表不能被淘汰',
      );
      expect(
        provider.playlistTracksView(ids[1]).tracks,
        isNull,
        reason: '最久未访问的列表让位给新列表',
      );
      expect(
        provider.playlistTracksView(ids.last).tracks!.single.songId,
        'lru5',
      );

      // releaseBrowseCaches 语义不变：全部清空。
      provider.releaseBrowseCaches();
      for (final id in ids) {
        expect(provider.playlistTracksView(id).tracks, isNull);
      }
    });

    test('列表曲目读取超时 → failed（不再无限 loading）', () async {
      final playlistId = await repository.createPlaylist('测试列表');
      await provider.refreshPlaylists();
      final slow = LibraryProvider(
        repository: repository,
        playbackProvider: playback,
        readTimeout: const Duration(milliseconds: 20),
      );
      addTearDown(slow.dispose);
      final gate = Completer<List<PlaylistTrack>>();
      repository.nextPlaylistTracksSnapshot = gate;

      slow.ensurePlaylistTracks(playlistId);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      final view = slow.playlistTracksView(playlistId);
      expect(view.failed, isTrue, reason: '超时要收敛成可重试的失败态');
      expect(view.tracks, isNull);

      // 释放挂起的查询，避免测试残留。
      gate.complete(const []);
      await Future<void>.delayed(Duration.zero);
    });

    test('新建列表导入：曲目直接可读，不依赖导入后的读库', () async {
      final tracks = [
        PlaylistTrack(
          playlistId: 0,
          sourceKey: 'bili',
          songId: 'BV1',
          title: 'Bili 1',
          addedAt: 1,
        ),
        PlaylistTrack(
          playlistId: 0,
          sourceKey: 'bili',
          songId: 'BV2',
          title: 'Bili 2',
          addedAt: 2,
        ),
      ];
      // 读库全部失败：导入只写库；新列表仍应直接可见（不靠导入后的读）。
      repository.failReads = true;
      final result = await provider.importTracksAsPlaylist(
        name: 'B 站收藏',
        tracks: tracks,
      );

      expect(result.added, 2);
      expect(provider.playlists.any((p) => p.id == result.playlistId), isTrue);
      final view = provider.playlistTracksView(result.playlistId);
      expect(view.ready, isTrue, reason: '新建列表直接预置缓存，不等读库');
      expect(view.tracks!.map((t) => t.songId), ['BV1', 'BV2']);
      // 位置字段直接用写路径的返回值，provider 不再二次分配 sortOrder。
      expect(view.tracks!.map((t) => t.sortOrder), [0, 1]);
      expect(
        provider.playlistsState.isLoading,
        isFalse,
        reason: '刷新失败也要给终态，不能留在 loading',
      );
      expect(provider.playlists.single.trackCount, 2);
    });

    test('列表刷新失败：有旧数据保持 ready，空列表才 failed（不留在 loading）', () async {
      await provider.refreshPlaylists();
      expect(provider.playlists, isEmpty);
      repository.failReads = true;
      await provider.refreshPlaylists(force: true);
      expect(provider.playlistsState.isLoading, isFalse);
      expect(provider.playlistsState.isFailed, isTrue);

      repository.failReads = false;
      await repository.createPlaylist('测试列表');
      await provider.refreshPlaylists(force: true);
      expect(provider.playlists, isNotEmpty);

      repository.failReads = true;
      await provider.refreshPlaylists(force: true);
      expect(
        provider.playlistsState.isLoading,
        isFalse,
        reason: '曾经成功过也不能把失败留在 loading',
      );
      expect(provider.playlistsState.isReady, isTrue);
      expect(provider.playlists, isNotEmpty);
    });

    test('批量收藏失败 → failed 且不污染收藏缓存；重试成功 → applied', () async {
      await provider.toggleFavorite(
        sourceKey: 'wy',
        songId: 'seed',
        title: 'Seed',
        raw: {'songId': 'seed'},
      );
      await settle();

      final track = PlaylistTrack(
        playlistId: 0,
        sourceKey: 'wy',
        songId: '2',
        title: 'Song 2',
        addedAt: 0,
      );
      repository.failWrites = true;
      final failed = await provider.addTracksToFavorites([track]);
      expect(failed.isFailure, isTrue);
      expect(provider.isFavorite('wy', '2'), isFalse);

      repository.failWrites = false;
      final applied = await provider.addTracksToFavorites([track]);
      expect(applied.isSuccess, isTrue);
      expect(applied.changed, 1);
      expect(provider.isFavorite('wy', '2'), isTrue);
    });

    test('收藏切换失败 → failed 带回切换前状态，缓存与计数不变', () async {
      // 先把默认收藏列表与曲目缓存加载好，失败时任何计数变化都能看出来。
      await provider.toggleFavorite(
        sourceKey: 'wy',
        songId: 'seed',
        title: 'Seed',
        raw: {'songId': 'seed'},
      );
      await settle();
      await provider.refreshPlaylists(force: true);
      await provider.ensureFavoritesLoaded(force: true);
      final favorites = provider.playlists.singleWhere((p) => p.isFavorites);
      await provider.loadPlaylistTracks(favorites.id, force: true);
      final revision = provider.favoritesRevision;

      repository.failWrites = true;
      final failed = await provider.toggleFavorite(
        sourceKey: 'wy',
        songId: '2',
        title: 'Song 2',
        raw: {'songId': 2},
      );
      expect(failed.isFailure, isTrue);
      expect(failed.isFavorite, isFalse, reason: '失败带回切换前状态');
      expect(failed.error, isNotNull);
      expect(provider.isFavorite('wy', '2'), isFalse);
      expect(provider.favoritesRevision, revision, reason: '失败不改缓存版本');
      expect(provider.playlists.single.trackCount, 1, reason: '失败不复制计数');
      expect(
        provider.playlistTracksView(favorites.id).tracks!.map((t) => t.songId),
        ['seed'],
      );
      expect(await repository.favoriteKeys(), {'wy:seed'});

      // 已收藏后取消失败：结果仍是「已收藏」，图标不翻转。
      repository.failWrites = false;
      final seeded = await provider.toggleFavorite(
        sourceKey: 'wy',
        songId: '2',
        title: 'Song 2',
      );
      expect(seeded.isFailure, isFalse);
      expect(seeded.isFavorite, isTrue);
      final revisionAfterAdd = provider.favoritesRevision;

      repository.failWrites = true;
      final removeFailed = await provider.toggleFavorite(
        sourceKey: 'wy',
        songId: '2',
        title: 'Song 2',
      );
      expect(removeFailed.isFailure, isTrue);
      expect(removeFailed.isFavorite, isTrue, reason: '失败保持已收藏');
      expect(provider.isFavorite('wy', '2'), isTrue);
      expect(provider.favoritesRevision, revisionAfterAdd);
      expect(await repository.favoriteKeys(), {'wy:seed', 'wy:2'});
    });

    test('批量删历史失败 → failed 且回滚内存列表', () async {
      await repository.addHistoryEntry(entry('1', playedAt: 1));
      await provider.refreshHistory(force: true);
      expect(provider.history, hasLength(1));

      repository.failWrites = true;
      final outcome = await provider.deleteHistoryEntries(provider.history);
      expect(outcome.isFailure, isTrue);
      expect(provider.history, hasLength(1), reason: '失败后回滚乐观删除');
    });

    test('加入播放历史失败 → failed；重试成功 → applied', () async {
      final track = PlaylistTrack(
        playlistId: 0,
        sourceKey: 'wy',
        songId: '1',
        title: 'Song 1',
        addedAt: 0,
      );
      repository.failHistoryWrites = true;
      final failed = await provider.addTracksToHistory([track]);
      expect(failed.isFailure, isTrue);
      expect(provider.history, isEmpty);

      repository.failHistoryWrites = false;
      final applied = await provider.addTracksToHistory([track]);
      expect(applied.isSuccess, isTrue);
      expect(applied.changed, 1);
      await settle();
      expect(provider.history.single.songId, '1');
    });

    test('列表重命名 / 删除失败 → failed；成功 → applied', () async {
      final id = await provider.createPlaylist('L');
      await settle();

      repository.failPlaylistWrites = true;
      expect((await provider.renamePlaylist(id, 'R')).isFailure, isTrue);
      expect((await provider.deletePlaylist(id)).isFailure, isTrue);

      repository.failPlaylistWrites = false;
      expect((await provider.renamePlaylist(id, 'R')).isSuccess, isTrue);
      expect((await provider.deletePlaylist(id)).isSuccess, isTrue);
    });

    test('批量加入列表失败 → failed 且不更新缓存', () async {
      final id = await provider.createPlaylist('L');
      await settle();
      await provider.loadPlaylistTracks(id, force: true);
      expect(provider.playlistTracksView(id).tracks, isEmpty);

      final item = PlaylistTrack(
        playlistId: id,
        sourceKey: 'wy',
        songId: '1',
        title: 'Song 1',
        addedAt: 0,
      );
      repository.failTrackWrites = true;
      final failed = await provider.addTracksToPlaylist(id, [item]);
      expect(failed.isFailure, isTrue);
      expect(
        provider.playlistTracksView(id).tracks,
        isEmpty,
        reason: '失败不更新本地缓存',
      );
      expect(await repository.listPlaylistTracks(id), isEmpty);

      repository.failTrackWrites = false;
      final applied = await provider.addTracksToPlaylist(id, [item]);
      expect(applied.isSuccess, isTrue);
      expect(applied.changed, 1);
    });
  });

  group('读取模式与收藏补丁', () {
    test('历史读取：显式替换并显示 loading，静默合并且保持加载态', () async {
      for (final id in ['1', '2', '3']) {
        await repository.addHistoryEntry(entry(id, playedAt: int.parse(id)));
      }
      await provider.refreshHistory(force: true);
      expect(
        [for (final item in provider.history) item.songId],
        ['3', '2', '1'],
      );

      // 静默：批量写入（无单条载荷）触发整表重载；查询挂起时保持旧列表与
      // ready，不显示 loading。
      final quietGate = Completer<List<PlayHistoryEntry>>();
      repository.nextHistorySnapshot = quietGate;
      await repository.addHistoryEntries([entry('2', playedAt: 9)]);
      await Future<void>.delayed(Duration.zero);
      expect(provider.historyState.isLoading, isFalse);
      expect(
        [for (final item in provider.history) item.songId],
        ['3', '2', '1'],
      );

      // 仓库顺序已变成 [2,3,1]：静默合并保留已有条目的相对顺序，只换内容。
      quietGate.complete([
        entry('2', playedAt: 9),
        entry('3', playedAt: 3),
        entry('1', playedAt: 1),
      ]);
      await settle();
      expect(
        [for (final item in provider.history) item.songId],
        ['3', '2', '1'],
      );
      expect(provider.history[1].playedAt, 9);

      // 显式：查询前先翻 loading，落地后直接采用仓库顺序。
      final explicitGate = Completer<List<PlayHistoryEntry>>();
      repository.nextHistorySnapshot = explicitGate;
      final pending = provider.refreshHistory(force: true);
      expect(provider.historyState.isLoading, isTrue);
      explicitGate.complete([
        entry('2', playedAt: 9),
        entry('3', playedAt: 3),
        entry('1', playedAt: 1),
      ]);
      await pending;
      expect(provider.historyState.isReady, isTrue);
      expect(
        [for (final item in provider.history) item.songId],
        ['2', '3', '1'],
      );
    });

    test('列表读取：显式翻 loading，静默保留旧清单且不翻转加载态', () async {
      await provider.refreshPlaylists();
      expect(provider.playlists, isEmpty);

      // 列表变化走全量失效 + 静默重载：清单查询与收藏校准都挂起，期间页面
      // 仍看到旧清单与 ready。
      final playlistsGate = Completer<List<PlaylistInfo>>();
      final keysGate = Completer<Set<String>>();
      repository.nextPlaylistsSnapshot = playlistsGate;
      repository.nextFavoriteKeysSnapshot = keysGate;
      final id = await repository.createPlaylist('L');
      await Future<void>.delayed(Duration.zero);
      expect(provider.playlistsState.isLoading, isFalse);
      expect(provider.playlists, isEmpty);

      keysGate.complete(const <String>{});
      playlistsGate.complete([PlaylistInfo(id: id, name: 'L', createdAt: 0)]);
      await settle();
      expect(provider.playlists.map((playlist) => playlist.name), ['L']);
      expect(provider.playlistsState.isReady, isTrue);

      // 显式：查询前先翻 loading，旧清单保持可见。
      final explicitGate = Completer<List<PlaylistInfo>>();
      repository.nextPlaylistsSnapshot = explicitGate;
      final pending = provider.refreshPlaylists(force: true);
      expect(provider.playlistsState.isLoading, isTrue);
      expect(provider.playlists.map((playlist) => playlist.name), ['L']);
      explicitGate.complete([
        PlaylistInfo(id: id, name: 'L', createdAt: 0),
        PlaylistInfo(id: id + 1, name: 'M', createdAt: 0),
      ]);
      await pending;
      expect(provider.playlistsState.isReady, isTrue);
      expect(provider.playlists.map((playlist) => playlist.name), ['L', 'M']);
    });

    test('列表曲目读取：静默重载只刷新已缓存列表', () async {
      final cachedId = await repository.createPlaylist('已缓存');
      final freshId = await repository.createPlaylist('未缓存');
      await settle();
      await provider.refreshPlaylists(force: true);
      await provider.loadPlaylistTracks(cachedId, force: true);
      expect(provider.playlistTracksView(cachedId).tracks, isEmpty);

      await repository.addTrackToPlaylist(
        cachedId,
        PlaylistTrack(
          playlistId: cachedId,
          sourceKey: 'wy',
          songId: '1',
          title: 'Song 1',
          addedAt: 0,
        ),
      );
      await settle();
      expect(
        provider.playlistTracksView(cachedId).tracks!.map((t) => t.songId),
        ['1'],
      );

      // 未缓存列表不因仓库变更被顺手读进缓存：首次读取仍由显式入口负责。
      await repository.addTrackToPlaylist(
        freshId,
        PlaylistTrack(
          playlistId: freshId,
          sourceKey: 'wy',
          songId: '2',
          title: 'Song 2',
          addedAt: 0,
        ),
      );
      await settle();
      expect(provider.playlistTracksView(freshId).tracks, isNull);
      expect(provider.playlistTracksView(freshId).loading, isTrue);

      final tracks = await provider.loadPlaylistTracks(freshId);
      expect(tracks.map((t) => t.songId), ['2']);
      expect(provider.playlistTracksView(freshId).ready, isTrue);
    });

    test('收藏补丁幂等：一次切换只递增一次版本', () async {
      // 先建好收藏列表，版本基线之后不再夹带建列表 / 全量校准的递增。
      await provider.toggleFavorite(
        sourceKey: 'wy',
        songId: 'seed',
        title: 'Seed',
      );
      await settle();
      final before = provider.favoritesRevision;

      final added = await provider.toggleFavorite(
        sourceKey: 'wy',
        songId: '1',
        title: 'Song 1',
      );
      expect(added.isFavorite, isTrue);
      await settle();
      expect(provider.favoritesRevision, before + 1);

      final removed = await provider.toggleFavorite(
        sourceKey: 'wy',
        songId: '1',
        title: 'Song 1',
      );
      expect(removed.isFavorite, isFalse);
      await settle();
      expect(provider.favoritesRevision, before + 2);
    });

    test('批量取消收藏：缓存行与计数立即补丁，不等整表校准', () async {
      await provider.toggleFavorite(
        sourceKey: 'wy',
        songId: '1',
        title: 'Song 1',
      );
      await settle();
      await provider.refreshPlaylists(force: true);
      await provider.ensureFavoritesLoaded(force: true);
      final favorites = provider.playlists.singleWhere((p) => p.isFavorites);
      await provider.loadPlaylistTracks(favorites.id, force: true);
      expect(provider.playlists.single.trackCount, 1);

      // 冻结随后的整表校准：断言只反映本地补丁，不是回读结果。
      final gate = Completer<Set<String>>();
      repository.nextFavoriteKeysSnapshot = gate;
      final outcome = await provider.removeTracksFromFavorites([
        (sourceKey: 'wy', songId: '1'),
      ]);
      expect(outcome.changed, 1);
      expect(provider.isFavorite('wy', '1'), isFalse);
      expect(provider.playlistTracksView(favorites.id).tracks, isEmpty);
      expect(provider.playlists.single.trackCount, 0);

      gate.complete(const <String>{});
      await settle();
      expect(provider.playlists.single.trackCount, 0);
    });

    test('旧收藏行快照晚到：不能删掉刚切换的收藏行', () async {
      await provider.toggleFavorite(
        sourceKey: 'wy',
        songId: '1',
        title: 'Song 1',
      );
      await settle();
      await provider.refreshPlaylists(force: true);
      await provider.ensureFavoritesLoaded(force: true);
      final favorites = provider.playlists.singleWhere((p) => p.isFavorites);
      await provider.loadPlaylistTracks(favorites.id, force: true);

      // 读取在途时收藏第二首：事实立即补一行并递增行版本。
      final staleRows = await repository.listPlaylistTracks(favorites.id);
      final gate = Completer<List<PlaylistTrack>>();
      repository.nextPlaylistTracksSnapshot = gate;
      final reading = provider.loadPlaylistTracks(favorites.id, force: true);
      await Future<void>.delayed(Duration.zero);

      final added = await provider.toggleFavorite(
        sourceKey: 'wy',
        songId: '2',
        title: 'Song 2',
      );
      expect(added.isFavorite, isTrue);

      // 旧快照（不含 2）晚到：必须丢弃，否则心形已亮、列表里却没有这首。
      gate.complete(staleRows);
      await reading;
      await settle();

      expect(provider.isFavorite('wy', '2'), isTrue);
      expect(provider.playlists.single.trackCount, 2);
      expect(
        provider.playlistTracksView(favorites.id).tracks!.map((t) => t.songId),
        ['1', '2'],
      );
    });

    test('收藏计数补丁保留列表描述 / 分组 / 封面 / syncId', () async {
      await provider.toggleFavorite(
        sourceKey: 'wy',
        songId: 'seed',
        title: 'Seed',
      );
      await settle();
      await provider.refreshPlaylists(force: true);
      final favorites = provider.playlists.singleWhere((p) => p.isFavorites);

      await provider.updatePlaylistDetails(
        favorites.id,
        name: favorites.name,
        description: '收藏描述',
        folder: '收藏分组',
      );
      await provider.setPlaylistCoverKey(favorites.id, 'playlist:cover');
      await provider.refreshPlaylists(force: true);
      final before = provider.playlists.singleWhere((p) => p.isFavorites);
      expect(before.description, '收藏描述');
      expect(before.folder, '收藏分组');
      expect(before.coverKey, 'playlist:cover');

      await provider.toggleFavorite(
        sourceKey: 'wy',
        songId: '1',
        title: 'Song 1',
      );
      await settle();

      final after = provider.playlists.singleWhere((p) => p.isFavorites);
      expect(after.trackCount, 2);
      expect(after.description, before.description);
      expect(after.folder, before.folder);
      expect(after.coverKey, before.coverKey);
      expect(after.syncId, before.syncId);
    });

    test('单曲收藏一次操作只通知一次', () async {
      await provider.toggleFavorite(
        sourceKey: 'wy',
        songId: 'seed',
        title: 'Seed',
      );
      await settle();
      await provider.refreshPlaylists(force: true);
      await provider.ensureFavoritesLoaded(force: true);
      final favorites = provider.playlists.singleWhere((p) => p.isFavorites);
      await provider.loadPlaylistTracks(favorites.id, force: true);

      var notifications = 0;
      void count() => notifications++;
      provider.changes.addListener(count);
      addTearDown(() => provider.changes.removeListener(count));

      await provider.toggleFavorite(
        sourceKey: 'wy',
        songId: '1',
        title: 'Song 1',
      );
      await Future<void>.delayed(Duration.zero);
      expect(notifications, 1, reason: '写入入口与仓库事件只合成一次通知');

      await provider.toggleFavorite(
        sourceKey: 'wy',
        songId: '1',
        title: 'Song 1',
      );
      await Future<void>.delayed(Duration.zero);
      expect(notifications, 2);
    });

    test('批量收藏校准只通知一次（列表清单落地后再发）', () async {
      final favoritesId = await repository.createPlaylist('__favorites__');
      final scratch = await repository.createPlaylist('scratch');
      await repository.addTrackToPlaylist(
        scratch,
        PlaylistTrack(
          playlistId: scratch,
          sourceKey: 'wy',
          songId: 'x',
          title: 'X',
          addedAt: 0,
        ),
      );
      await provider.refreshPlaylists(force: true);
      await provider.ensureFavoritesLoaded(force: true);
      await settle();
      expect(favoritesId, isPositive);

      var notifications = 0;
      void count() => notifications++;
      provider.changes.addListener(count);
      addTearDown(() => provider.changes.removeListener(count));

      await repository.removeTracksFromPlaylist(scratch, [
        (sourceKey: 'wy', songId: 'x'),
      ], favoriteChange: true);
      await Future<void>.delayed(Duration.zero);
      await provider.pendingReload;

      expect(notifications, 1, reason: '批量校准不应先闪一帧旧计数再刷新');
    });
  });

  group('快照', () {
    test('state 聚合历史 / 列表 / 收藏键与版本戳，并在通知后换新', () async {
      await provider.refreshHistory(force: true);
      await provider.refreshPlaylists(force: true);
      await provider.ensureFavoritesLoaded(force: true);

      expect(provider.state.playlists, provider.playlists);
      expect(provider.state.history, provider.history);
      expect(provider.state.isFavorite('wy', '1'), isFalse);
      final favoritesRevision = provider.state.favoritesRevision;
      final playlistsRevision = provider.state.playlistsRevision;

      var notifications = 0;
      void count() => notifications++;
      provider.changes.addListener(count);
      addTearDown(() => provider.changes.removeListener(count));

      await provider.toggleFavorite(
        sourceKey: 'wy',
        songId: '1',
        title: 'Song 1',
      );
      await settle();

      final state = provider.state;
      expect(notifications, greaterThan(0));
      expect(state.isFavorite('wy', '1'), isTrue);
      expect(state.favoritesRevision, greaterThan(favoritesRevision));
      expect(state.playlistsRevision, greaterThanOrEqualTo(playlistsRevision));
      expect(state.customPlaylists, isEmpty, reason: '默认收藏不算自建列表');
    });
  });
}

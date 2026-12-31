import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:molia/app/bootstrap/playback_stack.dart';
import 'package:molia/app/bootstrap/wiring/tray_wiring.dart';
import 'package:molia/data/library_repository.dart';
import 'package:molia/data/molia_database.dart';
import 'package:molia/data/play_statistics_repository.dart';
import 'package:molia/domain/models/download.dart';
import 'package:molia/domain/models/library.dart';
import 'package:molia/domain/models/library_browse.dart';
import 'package:molia/domain/models/play_statistics.dart';
import 'package:molia/domain/models/smart_lists.dart';
import 'package:molia/providers/library_provider.dart';
import 'package:molia/providers/local_library_provider.dart';
import 'package:molia/providers/playback_provider.dart';
import 'package:molia/playback/playback_session_coordinator.dart';
import 'package:molia/data/settings/settings_registry.dart';
import 'package:molia/domain/ports/playback_facade.dart';
import 'package:molia/services/app_presence.dart';
import 'package:molia/services/audio_focus_settings.dart';
import 'package:molia/services/diagnostics/diagnostics_service.dart';
import 'package:molia/services/diagnostics/diagnostics_session_store.dart';
import 'package:molia/services/download/download_records.dart';
import 'package:molia/services/playback_observer.dart';
import 'package:molia/services/playback_session_store.dart';

import 'support/fakes.dart';
import 'support/provider_test_scope.dart';
import 'support/memory_database.dart';
import 'support/sync_test_support.dart';

/// 聚合读取次数：本轮优化的验收标准是「历史写入不再重读整库 / 统计」。
class _CountingLibraryRepository extends LibraryRepository {
  _CountingLibraryRepository({required super.databaseProvider})
    : super(stamps: testStampIssuer());

  int browseCalls = 0;

  /// 可注入的读取闸门：下一次 loadBrowseTracks 会等它完成（测在途竞态）。
  Completer<void>? loadGate;

  @override
  Future<({List<BrowseTrack> favorites, List<BrowsePlaylist> playlists})>
  loadBrowseTracks() async {
    browseCalls++;
    final gate = loadGate;
    if (gate != null) {
      loadGate = null;
      await gate.future;
    }
    return super.loadBrowseTracks();
  }
}

class _CountingStatisticsRepository extends PlayStatisticsRepository {
  _CountingStatisticsRepository({
    required MoliaDatabase Function() databaseProvider,
  }) : super(
         databaseProvider: databaseProvider,
         statisticsSync: testStatisticsSyncStore(databaseProvider),
       );

  int topTracksCalls = 0;
  int playedKeysCalls = 0;

  @override
  Future<List<PlayStatTrackEntry>> topTracks({
    int? since,
    int? until,
    int limit = 10,
    bool byListening = false,
  }) {
    topTracksCalls++;
    return super.topTracks(
      since: since,
      until: until,
      limit: limit,
      byListening: byListening,
    );
  }

  @override
  Future<Set<String>> playedTrackKeys() {
    playedKeysCalls++;
    return super.playedTrackKeys();
  }
}

mixin _StubObject {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('测试不应调用 ${invocation.memberName}');
}

class _StubSettings with _StubObject implements SettingsRegistry {}

class _StubFacade with _StubObject implements PlaybackFacade {}

class _StubObserver with _StubObject implements PlaybackObserver {}

class _StubSessionStore with _StubObject implements PlaybackSessionStore {}

class _StubSessionCoordinator
    with _StubObject
    implements PlaybackSessionCoordinator {}

class _StubAudioFocus with _StubObject implements AudioFocusSettings {}

class _FakeDiagnosticSession extends DiagnosticSessionTracker {
  int resumed = 0;
  int hidden = 0;

  @override
  Future<void> onResumed() async {
    resumed++;
  }

  @override
  Future<void> onHidden() async {
    hidden++;
  }
}

class _StubDiagnostics with _StubObject implements DiagnosticsService {
  _StubDiagnostics(this.session);

  @override
  final DiagnosticSessionTracker session;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // PlaybackProvider 构造期会碰偏好读取（会话清理等），给测试一个空存储。
  SharedPreferences.setMockInitialValues(const {});

  late MoliaDatabase db;
  late _CountingLibraryRepository repository;
  late _CountingStatisticsRepository statistics;
  late DownloadRecords downloads;
  late PlaybackProvider playback;
  late LibraryProvider library;
  late LocalLibraryProvider provider;

  LocalLibraryProvider buildLocalLibrary({
    Duration debounce = const Duration(days: 1),
    int threshold = 2000,
  }) {
    final scope = ProviderTestScope(
      overrides: [
        localLibraryDebounceProvider.overrideWithValue(debounce),
        localLibraryIsolateThresholdProvider.overrideWithValue(threshold),
      ],
    );
    scope.put<LibraryRepository>(repository);
    scope.put<PlayStatisticsRepository>(statistics);
    scope.put<DownloadRecords>(downloads);
    scope.put<LibraryProvider>(library);
    return scope.container.read(localLibraryProvider.notifier);
  }

  setUp(() async {
    db = openMemoryDatabase();
    repository = _CountingLibraryRepository(databaseProvider: () => db);
    statistics = _CountingStatisticsRepository(databaseProvider: () => db);
    downloads = DownloadRecords(initialized: true, supported: false);
    playback = buildTestPlaybackProvider();
    library = LibraryProvider(
      repository: repository,
      playbackProvider: playback,
    );
    provider = buildLocalLibrary();
  });

  tearDown(() async {
    library.dispose();
    playback.dispose();
    await statistics.dispose();
    await db.close();
  });

  /// 让构造 / 事件流里的异步任务落地，再手动处理失效标记。
  Future<void> settle() async {
    await Future<void>.delayed(Duration.zero);
    await provider.refresh();
  }

  test('首次 refresh 读取浏览索引 + 统计，并发布快照', () async {
    await provider.refresh();
    expect(repository.browseCalls, 1);
    expect(statistics.topTracksCalls, 2, reason: '播放次数 / 收听时长两榜');
    expect(statistics.playedKeysCalls, 0, reason: '不再全表读取未消费的已播键');
    expect(provider.snapshot, isNotNull);
    expect(provider.smartRows.keys, containsAll(SmartListIds.all));
    final state = provider.state;
    expect(() => state.smartRows.clear(), throwsUnsupportedError);
    expect(
      () => state.smartRows[SmartListIds.recentlyPlayed]!.clear(),
      throwsUnsupportedError,
      reason: '行列表是零拷贝只读视图，不能反向污染智能列表',
    );
  });

  test('单条播放历史只重建智能列表：不重读整库、不重读统计', () async {
    await library.refreshHistory(force: true);
    await provider.refresh();
    repository.browseCalls = 0;
    statistics.topTracksCalls = 0;
    statistics.playedKeysCalls = 0;

    await repository.addHistoryEntry(
      PlayHistoryEntry(
        sourceKey: 'wy',
        songId: 'h1',
        title: '刚播过',
        playedAt: 1700000000000,
      ),
    );
    await settle();

    expect(repository.browseCalls, 0, reason: '历史不改变专辑 / 歌手索引');
    expect(statistics.topTracksCalls, 0, reason: '统计榜由统计变更单独驱动');
    expect(statistics.playedKeysCalls, 0);
    final recent = provider.smartRows[SmartListIds.recentlyPlayed] ?? const [];
    expect(recent, isNotEmpty, reason: '新增历史行要出现在「最近播放」里');
  });

  test('单曲收藏新增 / 移除只重建索引，不重读整库、不重读统计', () async {
    // 先建收藏列表并让 LibraryProvider 的列表清单落地：首次收藏若顺手创建
    // 收藏列表会发 LibraryPlaylistsChange，那是列表集合变化而非单曲切换。
    await repository.createPlaylist('__favorites__');
    await library.refreshPlaylists(force: true);
    await provider.refresh();
    repository.browseCalls = 0;
    statistics.topTracksCalls = 0;

    await repository.toggleFavorite(sourceKey: 'wy', songId: 'f1', title: '收藏');
    await settle();

    expect(repository.browseCalls, 0, reason: '新增收藏走缓存增量');
    expect(
      provider.snapshot!.index.tracks.map((track) => track.key),
      contains('wy:f1'),
    );
    expect(statistics.topTracksCalls, 0);

    await repository.toggleFavorite(sourceKey: 'wy', songId: 'f1', title: '收藏');
    await settle();

    expect(repository.browseCalls, 0, reason: '取消收藏走缓存增量');
    expect(
      provider.snapshot!.index.tracks.map((track) => track.key),
      isNot(contains('wy:f1')),
    );
  });

  test('取消收藏但曲目仍在用户列表 / 下载里：重建索引仍保留该曲', () async {
    final favoritesId = await repository.createPlaylist('__favorites__');
    final playlistId = await repository.createPlaylist('用户列表');
    PlaylistTrack localRow(int target) => PlaylistTrack(
      playlistId: target,
      sourceKey: kLocalSourceKey,
      songId: 'file:1',
      title: '本地一首',
      artist: '歌手',
      album: '专辑',
      raw: const {'path': '/music/a.mp3'},
      addedAt: 1,
    );
    await repository.addTrackToPlaylist(
      favoritesId,
      localRow(favoritesId),
      favoriteChange: true,
    );
    await repository.addTrackToPlaylist(playlistId, localRow(playlistId));
    downloads.put(
      DownloadedTrack(
        originSourceKey: kLocalSourceKey,
        originSongId: 'file:1',
        title: '本地一首',
        artist: '歌手',
        album: '专辑',
        durationMs: 200000,
        filePath: '/music/a.mp3',
        imported: true,
        localKey: 'file:1',
        downloadedAt: 5,
      ),
    );

    await library.refreshPlaylists(force: true);
    await provider.refresh();
    repository.browseCalls = 0;

    await repository.removeTrackFromPlaylist(
      favoritesId,
      kLocalSourceKey,
      'file:1',
      favoriteChange: true,
    );
    await settle();

    expect(repository.browseCalls, 0, reason: '单曲取消收藏不重读整库');
    expect(
      provider.snapshot!.index.tracks.map((track) => track.key),
      contains('local:file:1'),
      reason: '下载 / 自建列表仍持有该曲，合并优先级要把它补回来',
    );
  });

  test('批量收藏变化（toggle == null）仍然整库重读', () async {
    await provider.refresh();
    repository.browseCalls = 0;

    await repository.addFavorites([
      PlaylistTrack(
        playlistId: 0,
        sourceKey: 'wy',
        songId: 'batch',
        title: '批量收藏',
        addedAt: 1,
      ),
    ]);
    await settle();

    expect(repository.browseCalls, 1, reason: '批量变化无法用单行表达');
    expect(
      provider.snapshot!.index.tracks.map((track) => track.key),
      contains('wy:batch'),
    );
  });

  test('超过阈值时 isolate 构建结果与主线程同步构建一致', () async {
    final favoritesId = await repository.createPlaylist('__favorites__');
    final playlistId = await repository.createPlaylist('列表');
    PlaylistTrack row(
      int target,
      String id, {
      required String title,
      required String artist,
      required String album,
      int sortOrder = 0,
    }) => PlaylistTrack(
      playlistId: target,
      sourceKey: 'wy',
      songId: id,
      title: title,
      artist: artist,
      album: album,
      addedAt: 1,
      sortOrder: sortOrder,
    );
    await repository.addTracksToPlaylist(favoritesId, [
      row(favoritesId, '1', title: '一', artist: 'A', album: '专辑一'),
      row(favoritesId, '2', title: '二', artist: 'B', album: '专辑二'),
    ]);
    await repository.addTracksToPlaylist(playlistId, [
      row(playlistId, '2', title: '二（列表）', artist: '', album: ''),
      row(playlistId, '3', title: '三', artist: 'A, C', album: '专辑一'),
    ]);

    final isolated = buildLocalLibrary(threshold: 1);
    await isolated.refresh();
    expect(isolated.snapshot, isNotNull);

    final data = await repository.loadBrowseTracks();
    final direct = buildBrowseIndex(
      BrowseSource(
        favorites: data.favorites,
        playlists: data.playlists,
        downloads: downloads.downloads,
      ),
    );
    final actual = isolated.snapshot!.index;
    expect(actual.tracks.map((track) => track.key), [
      for (final track in direct.tracks) track.key,
    ]);
    expect(
      actual.albums.map(
        (group) =>
            '${group.sortKey}|${group.tracks.map((t) => t.key).join(',')}',
      ),
      [
        for (final group in direct.albums)
          '${group.sortKey}|${group.tracks.map((t) => t.key).join(',')}',
      ],
    );
    expect(
      actual.artists.map(
        (group) =>
            '${group.sortKey}|${group.tracks.map((t) => t.key).join(',')}',
      ),
      [
        for (final group in direct.artists)
          '${group.sortKey}|${group.tracks.map((t) => t.key).join(',')}',
      ],
    );
  });

  test('publish 智能列表后，DB 来源的浏览行仍然没有解码 raw', () async {
    final playlistId = await repository.createPlaylist('列表');
    await repository.addTracksToPlaylist(playlistId, [
      PlaylistTrack(
        playlistId: playlistId,
        sourceKey: 'wy',
        songId: 'lazy',
        title: '惰性 raw',
        raw: const {'songmid': 'lazy'},
        addedAt: 1,
      ),
    ]);
    await library.refreshPlaylists(force: true);

    await provider.refresh();

    final dbTracks = provider.snapshot!.index.tracks
        .where((track) => track.rawJson != null)
        .toList();
    expect(dbTracks, isNotEmpty);
    expect(
      dbTracks.where((track) => track.debugRawDecoded),
      isEmpty,
      reason: 'neverPlayed 等智能列表构造行时只应透传惰性壳',
    );
    expect(provider.smartRows[SmartListIds.neverPlayed], isNotEmpty);
  });

  test('isolate 直接发送对象时保留 imported 下载字段，缺文件记录被排除', () async {
    const localKey = 'file:imp';
    final available = DownloadedTrack(
      originSourceKey: kLocalSourceKey,
      originSongId: localKey,
      title: '导入曲目',
      artist: '歌手',
      album: '专辑',
      durationMs: 180000,
      filePath: '/music/imp.flac',
      lyricPath: '/music/imp.lrc',
      coverPath: '/music/imp.jpg',
      imported: true,
      localKey: localKey,
      downloadedAt: 10,
    );
    final missing = DownloadedTrack(
      originSourceKey: kLocalSourceKey,
      originSongId: 'file:missing',
      title: '缺文件',
      filePath: '/music/missing.flac',
      imported: true,
      localKey: 'file:missing',
      missingAt: 20,
      downloadedAt: 20,
    );
    downloads.replaceAll([available, missing]);

    final isolated = buildLocalLibrary(threshold: 1);
    await isolated.refresh();

    final index = isolated.snapshot!.index;
    expect(index.tracks.map((track) => track.key), contains('local:$localKey'));
    expect(
      index.tracks.map((track) => track.key),
      isNot(contains('local:file:missing')),
      reason: '缺文件记录不进入浏览索引',
    );

    final browse = index.tracks.singleWhere(
      (track) => track.key == 'local:$localKey',
    );
    final expected = available.toPlaylistTrack(addedAt: available.downloadedAt);
    final actual = browse.toPlaylistTrack(addedAt: available.downloadedAt);
    expect(actual.raw['path'], expected.raw['path']);
    expect(actual.raw['songId'], expected.raw['songId']);
    expect(actual.raw['lyricPath'], expected.raw['lyricPath']);
    expect(actual.raw['coverPath'], expected.raw['coverPath']);
    expect(actual.raw, expected.raw);
  });

  test('历史变化只重建 recentlyPlayed / neverPlayed，其余智能列表引用复用', () async {
    final favoritesId = await repository.createPlaylist('__favorites__');
    await repository.addTracksToPlaylist(favoritesId, [
      PlaylistTrack(
        playlistId: favoritesId,
        sourceKey: 'wy',
        songId: 'lib1',
        title: '库内一',
        addedAt: 1,
      ),
      PlaylistTrack(
        playlistId: favoritesId,
        sourceKey: 'wy',
        songId: 'lib2',
        title: '库内二',
        addedAt: 2,
      ),
    ]);
    downloads.replaceAll([
      DownloadedTrack(
        originSourceKey: 'wy',
        originSongId: 'dl1',
        title: '下载一',
        filePath: '/music/dl1.mp3',
        downloadedAt: 10,
      ),
    ]);
    await repository.addHistoryEntry(
      PlayHistoryEntry(
        sourceKey: 'wy',
        songId: 'lib1',
        title: '库内一',
        playedAt: 1000,
      ),
    );
    await library.refreshHistory(force: true);
    await provider.refresh();

    final beforeRows = {...provider.smartRows};
    final beforeCounts = {
      for (final id in SmartListIds.all)
        id: provider.debugSmartListBuildCount(id),
    };
    expect(beforeRows[SmartListIds.neverPlayed]!.map((row) => row.key), [
      'wy:lib2',
      'local:wy:dl1',
    ]);
    expect(beforeRows[SmartListIds.recentlyPlayed]!.map((row) => row.key), [
      'wy:lib1',
    ]);

    await repository.addHistoryEntry(
      PlayHistoryEntry(
        sourceKey: 'wy',
        songId: 'lib2',
        title: '库内二',
        playedAt: 2000,
      ),
    );
    await settle();

    expect(provider.smartRows[SmartListIds.recentlyPlayed]!.map((r) => r.key), [
      'wy:lib2',
      'wy:lib1',
    ]);
    expect(provider.smartRows[SmartListIds.neverPlayed]!.map((r) => r.key), [
      'local:wy:dl1',
    ]);
    expect(
      identical(provider.smartRows, beforeRows),
      isFalse,
      reason: '受影响的列表内容变了，smartRows 映射要换新引用',
    );
    expect(
      identical(
        provider.smartRows[SmartListIds.recentlyPlayed],
        beforeRows[SmartListIds.recentlyPlayed],
      ),
      isFalse,
    );
    expect(
      identical(
        provider.smartRows[SmartListIds.neverPlayed],
        beforeRows[SmartListIds.neverPlayed],
      ),
      isFalse,
    );

    const unaffected = [
      SmartListIds.recentlyAdded,
      SmartListIds.mostPlayed,
      SmartListIds.localOnly,
      SmartListIds.downloaded,
      SmartListIds.missingFiles,
    ];
    for (final id in unaffected) {
      expect(
        identical(provider.smartRows[id], beforeRows[id]),
        isTrue,
        reason: '$id 不依赖历史：应复用旧列表引用',
      );
      expect(
        provider.debugSmartListBuildCount(id),
        beforeCounts[id],
        reason: '$id 不应被重新构建',
      );
    }
    for (final id in [SmartListIds.recentlyPlayed, SmartListIds.neverPlayed]) {
      expect(provider.debugSmartListBuildCount(id), beforeCounts[id]! + 1);
    }
  });

  test('历史变化但列表内容不变：列表与 smartRows 映射都保持旧引用', () async {
    await repository.addHistoryEntry(
      PlayHistoryEntry(
        sourceKey: 'wy',
        songId: 'lib1',
        title: '库内一',
        playedAt: 1000,
      ),
    );
    downloads.replaceAll([
      DownloadedTrack(
        originSourceKey: kLocalSourceKey,
        originSongId: 'file:missing',
        title: '缺文件',
        filePath: '/music/missing.mp3',
        imported: true,
        localKey: 'file:missing',
        missingAt: 5,
        downloadedAt: 2,
      ),
    ]);
    await library.refreshHistory(force: true);
    await provider.refresh();

    final beforeRows = provider.smartRows;
    final beforeState = provider.state;
    final beforeRecent = provider.smartRows[SmartListIds.recentlyPlayed];

    // 缺文件记录的播放历史会被最近播放排除；也不在任何曲库曲目里，
    // 所以所有智能列表的内容都不变。
    await repository.addHistoryEntry(
      PlayHistoryEntry(
        sourceKey: kLocalSourceKey,
        songId: 'file:missing',
        title: '缺文件',
        playedAt: 3000,
      ),
    );
    await settle();

    expect(identical(provider.smartRows, beforeRows), isTrue);
    expect(provider.state, same(beforeState));
    expect(
      identical(provider.smartRows[SmartListIds.recentlyPlayed], beforeRecent),
      isTrue,
      reason: '内容相同要保留列表引用',
    );
  });

  test('切换最常播放指标只重建行，不触发数据库读取', () async {
    await provider.refresh();
    repository.browseCalls = 0;
    statistics.topTracksCalls = 0;

    provider.setMostPlayedMetric(SmartListMetric.listeningTime);
    await Future<void>.delayed(Duration.zero);

    expect(repository.browseCalls, 0);
    expect(statistics.topTracksCalls, 0);
  });

  test('后台暂停：历史 / 统计事件不触发重建；恢复后合并补一次', () async {
    final favoritesId = await repository.createPlaylist('__favorites__');
    await repository.addTracksToPlaylist(favoritesId, [
      PlaylistTrack(
        playlistId: favoritesId,
        sourceKey: 'wy',
        songId: 'lib1',
        title: '库内一',
        addedAt: 1,
      ),
      PlaylistTrack(
        playlistId: favoritesId,
        sourceKey: 'wy',
        songId: 'lib2',
        title: '库内二',
        addedAt: 2,
      ),
    ]);
    await library.refreshPlaylists(force: true);
    await library.refreshHistory(force: true);
    final local = buildLocalLibrary(debounce: const Duration(milliseconds: 20));
    await local.refresh();
    // 首轮发布期间资料库 provider 的后续通知可能补排一次增量；先稳定下来。
    await Future<void>.delayed(Duration.zero);
    await local.refresh();
    repository.browseCalls = 0;
    statistics.topTracksCalls = 0;
    final recentBefore = local.debugSmartListBuildCount(
      SmartListIds.recentlyPlayed,
    );

    local.pauseForBackground();

    await repository.addHistoryEntry(
      PlayHistoryEntry(
        sourceKey: 'wy',
        songId: 'lib1',
        title: '库内一',
        playedAt: 1000,
      ),
    );
    await repository.addHistoryEntry(
      PlayHistoryEntry(
        sourceKey: 'wy',
        songId: 'lib2',
        title: '库内二',
        playedAt: 2000,
      ),
    );
    local.schedule(browse: false, stats: true);
    local.schedule(browse: false, stats: true);
    await Future<void>.delayed(const Duration(milliseconds: 80));

    expect(repository.browseCalls, 0, reason: '后台暂停期间不重读整库');
    expect(statistics.topTracksCalls, 0, reason: '后台暂停期间不重读统计');
    expect(
      local.debugSmartListBuildCount(SmartListIds.recentlyPlayed),
      recentBefore,
      reason: '后台暂停期间不重建智能列表',
    );
    expect(
      identical(local.smartRows[SmartListIds.recentlyPlayed], null),
      isFalse,
    );

    await local.resumeFromBackground();

    expect(repository.browseCalls, 0, reason: '历史 / 统计不触发整库重读');
    expect(statistics.topTracksCalls, 2, reason: '多次统计事件合并为一次两榜查询');
    expect(
      local.debugSmartListBuildCount(SmartListIds.recentlyPlayed),
      recentBefore + 1,
      reason: '后台累积的多条历史只重建一次',
    );
    expect(
      local.smartRows[SmartListIds.recentlyPlayed]!.map((row) => row.key),
      containsAll(['wy:lib2', 'wy:lib1']),
    );
  });

  test('前台低内存 releaseCaches：清内部缓存但保留可见快照，重建后替换', () async {
    final favoritesId = await repository.createPlaylist('__favorites__');
    await repository.addTracksToPlaylist(favoritesId, [
      PlaylistTrack(
        playlistId: favoritesId,
        sourceKey: 'wy',
        songId: 'lib1',
        title: '库内一',
        addedAt: 1,
      ),
      PlaylistTrack(
        playlistId: favoritesId,
        sourceKey: 'wy',
        songId: 'lib2',
        title: '库内二',
        addedAt: 2,
      ),
    ]);
    downloads.replaceAll([
      DownloadedTrack(
        originSourceKey: 'wy',
        originSongId: 'dl1',
        title: '下载一',
        filePath: '/music/dl1.mp3',
        downloadedAt: 10,
      ),
    ]);
    await repository.addHistoryEntry(
      PlayHistoryEntry(
        sourceKey: 'wy',
        songId: 'lib1',
        title: '库内一',
        playedAt: 1000,
      ),
    );
    await library.refreshPlaylists(force: true);
    await library.refreshHistory(force: true);
    await provider.refresh();
    provider.setMostPlayedMetric(SmartListMetric.listeningTime);
    await Future<void>.delayed(Duration.zero);
    await provider.refresh();

    final beforeState = provider.state;
    final beforeSnapshot = provider.snapshot;
    final beforeTracks = [
      for (final track in beforeSnapshot!.index.tracks) track.key,
    ];
    final beforeRows = {
      for (final id in SmartListIds.all)
        id: [for (final row in provider.smartRows[id]!) row.key],
    };

    provider
      ..releaseCaches()
      ..releaseMemory();

    expect(provider.state, same(beforeState), reason: '前台释放不闪空可见页面');
    expect(provider.snapshot, same(beforeSnapshot));
    expect(provider.smartRows, same(beforeState.smartRows));
    expect(provider.state.mostPlayedMetric, SmartListMetric.listeningTime);
    expect(
      library.history.map((entry) => entry.key),
      contains('wy:lib1'),
      reason: '释放缓存不丢历史真值',
    );
    expect(
      library.playlists.map((playlist) => playlist.id),
      contains(favoritesId),
    );
    expect(downloads.downloads, hasLength(1), reason: '释放缓存不丢下载真值');

    repository.browseCalls = 0;
    statistics.topTracksCalls = 0;
    await provider.refresh();

    expect(repository.browseCalls, 1);
    expect(statistics.topTracksCalls, 2);
    expect(provider.snapshot, isNot(same(beforeSnapshot)));
    expect([
      for (final track in provider.snapshot!.index.tracks) track.key,
    ], beforeTracks);
    expect({
      for (final id in SmartListIds.all)
        id: [for (final row in provider.smartRows[id]!) row.key],
    }, beforeRows);
    expect(provider.state.mostPlayedMetric, SmartListMetric.listeningTime);
  });

  test('后台释放缓存：暂停期间不自动重建，恢复可见后一次补齐', () async {
    final favoritesId = await repository.createPlaylist('__favorites__');
    await repository.addTracksToPlaylist(favoritesId, [
      PlaylistTrack(
        playlistId: favoritesId,
        sourceKey: 'wy',
        songId: 'lib1',
        title: '库内一',
        addedAt: 1,
      ),
    ]);
    await library.refreshPlaylists(force: true);
    final local = buildLocalLibrary(debounce: const Duration(milliseconds: 20));
    await local.refresh();
    final beforeTracks = [
      for (final track in local.snapshot!.index.tracks) track.key,
    ];
    repository.browseCalls = 0;
    statistics.topTracksCalls = 0;

    local.pauseForBackground();
    local.releaseCaches();
    local.schedule();
    await Future<void>.delayed(const Duration(milliseconds: 80));

    expect(local.snapshot, isNull);
    expect(repository.browseCalls, 0);
    expect(statistics.topTracksCalls, 0);

    await local.resumeFromBackground();

    expect(repository.browseCalls, 1);
    expect(statistics.topTracksCalls, 2);
    expect([
      for (final track in local.snapshot!.index.tracks) track.key,
    ], beforeTracks);
  });

  test('后台冷启动：构造后立即暂停，防抖计时器不会触发读取', () async {
    final local = buildLocalLibrary(debounce: const Duration(milliseconds: 20));
    local.pauseForBackground();
    await Future<void>.delayed(const Duration(milliseconds: 80));

    expect(repository.browseCalls, 0);
    expect(statistics.topTracksCalls, 0);

    await local.resumeFromBackground();

    expect(repository.browseCalls, 1);
    expect(statistics.topTracksCalls, 2);
    expect(local.snapshot, isNotNull);
  });

  test('进入后台后已开始的在途 refresh 不发布；恢复后按最新数据重建', () async {
    final favoritesId = await repository.createPlaylist('__favorites__');
    await repository.addTracksToPlaylist(favoritesId, [
      PlaylistTrack(
        playlistId: favoritesId,
        sourceKey: 'wy',
        songId: 'lib1',
        title: '库内一',
        addedAt: 1,
      ),
    ]);
    await library.refreshPlaylists(force: true);
    await library.refreshHistory(force: true);
    await provider.refresh();
    await Future<void>.delayed(Duration.zero);
    await provider.refresh();
    final beforeState = provider.state;
    final beforeRecent = provider.smartRows[SmartListIds.recentlyPlayed];
    repository.browseCalls = 0;
    statistics.topTracksCalls = 0;

    final gate = Completer<void>();
    repository.loadGate = gate;
    provider.schedule(browse: true, stats: false);
    final inFlight = provider.refresh();
    expect(repository.browseCalls, 1, reason: '读取已进入在途');

    provider.pauseForBackground();
    await repository.addHistoryEntry(
      PlayHistoryEntry(
        sourceKey: 'wy',
        songId: 'lib1',
        title: '库内一',
        playedAt: 1000,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    gate.complete();
    await inFlight;

    expect(provider.state, same(beforeState), reason: '后台不发布在途结果');
    expect(
      identical(provider.smartRows[SmartListIds.recentlyPlayed], beforeRecent),
      isTrue,
    );

    await provider.resumeFromBackground();

    expect(repository.browseCalls, 2, reason: '恢复后补跑被作废的整库读取');
    expect(provider.smartRows[SmartListIds.recentlyPlayed]!.map((r) => r.key), [
      'wy:lib1',
    ]);
  });

  test('resume 遇到在途 refresh：等在途结束立即补跑，不等 150ms 防抖', () async {
    final favoritesId = await repository.createPlaylist('__favorites__');
    await repository.addTracksToPlaylist(favoritesId, [
      PlaylistTrack(
        playlistId: favoritesId,
        sourceKey: 'wy',
        songId: 'lib1',
        title: '库内一',
        addedAt: 1,
      ),
    ]);
    await library.refreshPlaylists(force: true);
    await library.refreshHistory(force: true);
    await provider.refresh();
    await Future<void>.delayed(Duration.zero);
    await provider.refresh();
    repository.browseCalls = 0;
    statistics.topTracksCalls = 0;

    final gate = Completer<void>();
    repository.loadGate = gate;
    provider.schedule(browse: true, stats: false);
    final inFlight = provider.refresh();
    expect(repository.browseCalls, 1);

    provider.pauseForBackground();
    await repository.toggleFavorite(
      sourceKey: 'wy',
      songId: 'lib2',
      title: '库内二',
    );
    await Future<void>.delayed(Duration.zero);
    var resumeDone = false;
    final resumeFuture = provider.resumeFromBackground().then((_) {
      resumeDone = true;
    });
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(resumeDone, isFalse, reason: '在途刷新未结束前 resume 等待它');
    expect(repository.browseCalls, 1);

    gate.complete();
    await inFlight;
    await resumeFuture;

    expect(resumeDone, isTrue);
    expect(repository.browseCalls, 2, reason: '在途结束后立即补跑，不等防抖');
    expect(
      provider.snapshot!.index.tracks.map((track) => track.key),
      contains('wy:lib2'),
    );
  });

  test('releaseCaches 使释放前的在途 refresh 作废，不覆盖释放后的状态', () async {
    final favoritesId = await repository.createPlaylist('__favorites__');
    await repository.addTracksToPlaylist(favoritesId, [
      PlaylistTrack(
        playlistId: favoritesId,
        sourceKey: 'wy',
        songId: 'lib1',
        title: '库内一',
        addedAt: 1,
      ),
    ]);
    await library.refreshPlaylists(force: true);
    await library.refreshHistory(force: true);
    await provider.refresh();
    await Future<void>.delayed(Duration.zero);
    await provider.refresh();
    final beforeState = provider.state;
    final beforeSnapshot = provider.snapshot;
    repository.browseCalls = 0;
    statistics.topTracksCalls = 0;

    final gate = Completer<void>();
    repository.loadGate = gate;
    provider.schedule(browse: true, stats: false);
    final inFlight = provider.refresh();
    expect(repository.browseCalls, 1);

    provider.releaseCaches();
    expect(provider.state, same(beforeState), reason: '前台释放保留已发布快照');
    gate.complete();
    await inFlight;

    expect(provider.state, same(beforeState), reason: '释放代际作废旧读取，不发布 / 不改状态');
    expect(provider.snapshot, same(beforeSnapshot));

    repository.browseCalls = 0;
    statistics.topTracksCalls = 0;
    await provider.refresh();

    expect(repository.browseCalls, 1, reason: '释放后的显式刷新重新读取');
    expect(statistics.topTracksCalls, 2);
    expect(provider.snapshot, isNot(same(beforeSnapshot)));
    expect(provider.snapshot, isNotNull);
  });

  test('neverPlayed 语义：新增未播 / 取消收藏 / 删历史 / 清统计 / 跨来源键', () async {
    List<String> neverKeys() => [
      for (final row in provider.smartRows[SmartListIds.neverPlayed]!) row.key,
    ];
    await repository.createPlaylist('__favorites__');
    await library.refreshPlaylists(force: true);
    await library.refreshHistory(force: true);
    await provider.refresh();

    // 同一 songId 的不同来源是两个键；新增未播收藏应进入 neverPlayed。
    await repository.toggleFavorite(
      sourceKey: 'wy',
      songId: 'same',
      title: 'wy 版',
    );
    await repository.toggleFavorite(
      sourceKey: 'tx',
      songId: 'same',
      title: 'tx 版',
    );
    await settle();
    expect(neverKeys(), containsAll(['wy:same', 'tx:same']));

    // 播放 wy:same 只排除该来源键，tx:same 仍是未播。
    await repository.addHistoryEntry(
      PlayHistoryEntry(
        sourceKey: 'wy',
        songId: 'same',
        title: 'wy 版',
        playedAt: 1000,
      ),
    );
    await settle();
    expect(neverKeys(), isNot(contains('wy:same')));
    expect(neverKeys(), contains('tx:same'));

    // 取消收藏 tx:same 后从曲库与 neverPlayed 一起消失。
    await repository.toggleFavorite(
      sourceKey: 'tx',
      songId: 'same',
      title: 'tx 版',
    );
    await settle();
    expect(neverKeys(), isNot(contains('tx:same')));

    // 新增另一首未播收藏进入 neverPlayed。
    await repository.toggleFavorite(
      sourceKey: 'wy',
      songId: 'fresh',
      title: '新收藏',
    );
    await settle();
    expect(neverKeys(), contains('wy:fresh'));

    // 删除历史后 wy:same 回到 neverPlayed。
    await repository.deleteHistoryEntry('wy', 'same');
    await library.refreshHistory(force: true);
    await settle();
    expect(neverKeys(), contains('wy:same'));

    // 统计榜中的已播曲目也会排除出 neverPlayed；清空统计后重新出现。
    final eventId = await statistics.startEvent(
      sourceKey: 'wy',
      songId: 'fresh',
      title: '新收藏',
      durationMs: 180000,
      startedAt: 1000,
    );
    await statistics.finishEvent(
      eventId,
      reason: PlayEventEndReason.completed,
      listenedMs: 180000,
      maxPositionMs: 180000,
      endedAt: 2000,
    );
    await settle();
    expect(neverKeys(), isNot(contains('wy:fresh')));

    await statistics.clearAll();
    await settle();
    expect(neverKeys(), contains('wy:fresh'));
  });

  test('重复播放已听曲目 / 统计事件不改已播键时不重建 neverPlayed', () async {
    final favoritesId = await repository.createPlaylist('__favorites__');
    await repository.addTracksToPlaylist(favoritesId, [
      PlaylistTrack(
        playlistId: favoritesId,
        sourceKey: 'wy',
        songId: 'lib1',
        title: '库内一',
        addedAt: 1,
      ),
      PlaylistTrack(
        playlistId: favoritesId,
        sourceKey: 'wy',
        songId: 'lib2',
        title: '库内二',
        addedAt: 2,
      ),
    ]);
    await repository.addHistoryEntry(
      PlayHistoryEntry(
        sourceKey: 'wy',
        songId: 'lib1',
        title: '库内一',
        playedAt: 1000,
      ),
    );
    await library.refreshPlaylists(force: true);
    await library.refreshHistory(force: true);
    await provider.refresh();

    final neverBefore = provider.debugSmartListBuildCount(
      SmartListIds.neverPlayed,
    );
    final recentBefore = provider.debugSmartListBuildCount(
      SmartListIds.recentlyPlayed,
    );
    final neverRows = provider.smartRows[SmartListIds.neverPlayed];

    // 重播同一首：历史 playedAt 变了，但已播键集合不变。
    await repository.addHistoryEntry(
      PlayHistoryEntry(
        sourceKey: 'wy',
        songId: 'lib1',
        title: '库内一',
        playedAt: 3000,
      ),
    );
    await settle();

    expect(
      provider.debugSmartListBuildCount(SmartListIds.neverPlayed),
      neverBefore,
      reason: '重复播放不重建全库 neverPlayed 行对象',
    );
    expect(
      identical(provider.smartRows[SmartListIds.neverPlayed], neverRows),
      isTrue,
    );
    expect(
      provider.debugSmartListBuildCount(SmartListIds.recentlyPlayed),
      recentBefore + 1,
    );

    // 统计事件重读了榜，但已播键集合（统计 top100 键 + 历史键）不变。
    final recentAfterReplay = provider.debugSmartListBuildCount(
      SmartListIds.recentlyPlayed,
    );
    final mostBefore = provider.debugSmartListBuildCount(
      SmartListIds.mostPlayed,
    );
    provider.schedule(browse: false, stats: true);
    await provider.refresh();

    expect(
      provider.debugSmartListBuildCount(SmartListIds.neverPlayed),
      neverBefore,
      reason: '统计事件不改已播键时不重建 neverPlayed',
    );
    expect(
      identical(provider.smartRows[SmartListIds.neverPlayed], neverRows),
      isTrue,
    );
    expect(
      provider.debugSmartListBuildCount(SmartListIds.mostPlayed),
      mostBefore + 1,
    );
    expect(
      provider.debugSmartListBuildCount(SmartListIds.recentlyPlayed),
      recentAfterReplay,
      reason: '统计事件不影响最近播放',
    );
  });

  test('wireTrayPresence：可见启动不解析 provider；最小化暂停，恢复可见补跑', () async {
    final favoritesId = await repository.createPlaylist('__favorites__');
    await repository.addTracksToPlaylist(favoritesId, [
      PlaylistTrack(
        playlistId: favoritesId,
        sourceKey: 'wy',
        songId: 'lib1',
        title: '库内一',
        addedAt: 1,
      ),
    ]);
    await library.refreshPlaylists(force: true);
    final scope = ProviderTestScope(
      overrides: [
        localLibraryDebounceProvider.overrideWithValue(
          const Duration(milliseconds: 20),
        ),
      ],
    );
    scope.put<LibraryRepository>(repository);
    scope.put<PlayStatisticsRepository>(statistics);
    scope.put<DownloadRecords>(downloads);
    scope.put<LibraryProvider>(library);
    var reads = 0;
    LocalLibraryProvider readLocalLibrary() {
      reads++;
      return scope.container.read(localLibraryProvider.notifier);
    }

    final presence = AppPresence();
    final session = _FakeDiagnosticSession();
    var flushes = 0;
    final stack = (
      settings: _StubSettings(),
      localPlaybackService: null,
      facade: _StubFacade(),
      observer: _StubObserver(),
      playbackProvider: playback,
      audioHandler: null,
      sessionStore: _StubSessionStore(),
      sessionCoordinator: _StubSessionCoordinator(),
      audioFocusSettings: _StubAudioFocus(),
      audioSessionLifecycle: null,
    );
    wireTrayPresence(
      playback: stack as PlaybackStack,
      localLibraryProvider: readLocalLibrary,
      flushDeferredWrites: () => flushes++,
      diagnostics: _StubDiagnostics(session),
      presence: presence,
    );

    expect(reads, 0, reason: '前台可见启动保持惰性，不构造 provider');
    expect(flushes, 0);

    presence.markMinimized();
    expect(reads, 1, reason: '首次不可见才解析 provider 并暂停');
    expect(flushes, 1);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(repository.browseCalls, 0, reason: '最小化暂停后防抖计时器不触发读取');
    expect(statistics.topTracksCalls, 0);
    expect(session.hidden, 1);

    presence.markVisible();
    expect(reads, 2);
    for (
      var i = 0;
      i < 100 && scope.container.read(localLibraryProvider).snapshot == null;
      i++
    ) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(repository.browseCalls, 1);
    expect(statistics.topTracksCalls, 2);
    expect(scope.container.read(localLibraryProvider).snapshot, isNotNull);
    await Future<void>.delayed(Duration.zero);
    expect(session.resumed, 1);
  });
  test('invalidate 重建后生命周期复位：仍能 refresh 并发布快照', () async {
    final scope = ProviderTestScope(
      overrides: [
        localLibraryDebounceProvider.overrideWithValue(const Duration(days: 1)),
        localLibraryIsolateThresholdProvider.overrideWithValue(2000),
      ],
    );
    scope.put<LibraryRepository>(repository);
    scope.put<PlayStatisticsRepository>(statistics);
    scope.put<DownloadRecords>(downloads);
    scope.put<LibraryProvider>(library);
    final first = scope.container.read(localLibraryProvider.notifier);
    await first.refresh();
    expect(first.snapshot, isNotNull);

    scope.container.invalidate(localLibraryProvider);
    final rebuilt = scope.container.read(localLibraryProvider.notifier);
    expect(rebuilt.snapshot, isNull, reason: '重建立即发布空初态');
    await rebuilt.refresh();
    expect(
      rebuilt.snapshot,
      isNotNull,
      reason: '重建不能残留 _disposed=true 导致 refresh 永久 no-op',
    );
  });
}

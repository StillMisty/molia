import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:molia/data/settings/settings_access.dart';
import 'package:molia/domain/models/failure.dart';
import 'package:molia/providers/channel_selection.dart';
import 'package:molia/providers/discover_provider.dart';
import 'package:molia/providers/library_provider.dart';
import 'package:molia/providers/playback_provider.dart';
import 'package:molia/sources/builtin/discover_source.dart';

import 'support/fake_discover_api.dart';
import 'support/fake_library_repository.dart';

import 'package:molia/providers/app_providers.dart';

import 'support/fakes.dart';
import 'support/provider_test_scope.dart';

/// 发现 provider 单测：多平台委托 / 错误归一化 / 播放 / 收藏 / 加入列表。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeLibraryRepository repository;
  late FakePlaybackFacade backend;
  late PlaybackProvider playback;
  late LibraryProvider library;
  late FakeDiscoverSource source;
  late DiscoverProvider discover;
  ProviderTestScope? lastScope;
  ChannelSelection? lastSelection;

  /// 发现页的渠道集合只来自内置发现数据源；默认取规范顺序第一个可用项。
  DiscoverProvider buildDiscover({
    required Map<String, DiscoverSource> sources,
    SettingsAccess? settings,
    String? initialKey,
  }) {
    final keys = [
      for (final key in BuiltinDiscover.sourceKeys)
        if (sources.containsKey(key)) key,
    ];
    final selection = ChannelSelection(
      settings: settings,
      validKeys: () => keys,
      defaultKey: () =>
          keys.isEmpty ? BuiltinDiscover.sourceKeys.first : keys.first,
      initialKey: initialKey,
    );
    final scope = ProviderTestScope(
      overrides: [discoverSourcesProvider.overrideWithValue(sources)],
    );
    scope.put<PlaybackProvider>(playback);
    scope.put<LibraryProvider>(library);
    scope.put<ChannelSelection>(selection);
    lastScope = scope;
    lastSelection = selection;
    return scope.container.read(discoverProvider.notifier);
  }

  setUp(() {
    repository = FakeLibraryRepository();
    backend = FakePlaybackFacade();
    playback = buildTestPlaybackProvider(
      facade: backend,
      libraryRepository: repository,
    );
    library = LibraryProvider(
      repository: repository,
      playbackProvider: playback,
    );
    source = FakeDiscoverSource();
    discover = buildDiscover(sources: {'wy': source});
  });

  tearDown(() async {
    library.dispose();
    playback.dispose();
    await repository.dispose();
  });

  test('渠道切换委托给 ChannelSelection（持久化 / 恢复见 channel_selection_test）', () {
    final sources = {
      'wy': FakeDiscoverSource(),
      'kg': FakeDiscoverSource(sourceKey: 'kg'),
    };
    final provider = buildDiscover(sources: sources);
    expect(provider.channelKey, 'wy');

    provider.selectChannel('kg');
    expect(provider.channelKey, 'kg');
    expect(provider.hasDiscoverSource, isTrue);
  });

  test('默认选中第一个可用平台（仅 wy 时）；榜单表来自数据源；榜单曲目解析为发现曲目', () async {
    expect(discover.channelKey, 'wy');
    expect(discover.sourceKeys, ['wy']);
    expect(discover.leaderboards.single.name, '热歌榜');
    final tracks = await discover.loadLeaderboardTracks('3778678');
    expect(source.leaderboardCalls, 1);
    expect(tracks.single.title, '歌曲A');
    expect(tracks.single.songId, '111');
  });

  test('榜单封面失败不缓存，下一次调用可重试', () async {
    source
      ..leaderboardCoverUrl = null
      ..coverlessLeaderboardTracks = true;
    final board = discover.leaderboards.single;

    expect(await discover.loadLeaderboardCover(board), isNull);
    expect(source.leaderboardCoverCalls, 1);
    expect(discover.leaderboardCoverOf(board), isNull);

    expect(await discover.loadLeaderboardCover(board), isNull);
    expect(source.leaderboardCoverCalls, 2, reason: '失败不缓存，允许下次重试');
  });

  test('错误归一化为 DiscoverFailure（SourceFailure 包装）', () async {
    source.fail = true;
    await expectLater(
      discover.loadLeaderboardTracks('3778678'),
      throwsA(
        isA<DiscoverFailure>().having(
          (failure) => failure.failure.kind,
          'kind',
          FailureKind.unknown,
        ),
      ),
    );
    expect(discover.leaderboards, isNotEmpty); // 静态表不依赖网络
  });

  test('playTracks：raw 原样交给播放队列', () async {
    final tracks = await discover.loadLeaderboardTracks('3778678');
    await discover.playTracks(tracks, 0, contextName: '热歌榜');

    final request = backend.lastRequest;
    expect(request, isNotNull);
    expect(request!.tracks, hasLength(1));
    expect(request.startIndex, 0);
    expect(request.context?.name, '热歌榜');
    expect(request.tracks.single.payload['songmid'], 111);
    expect(
      request.tracks.single.duration,
      const Duration(milliseconds: 245000),
    );
  });

  test('收藏切换写入资料库并更新 isFavorite', () async {
    final tracks = await discover.loadLeaderboardTracks('3778678');
    final track = tracks.single;

    expect(discover.isFavorite(track), isFalse);
    final added = await discover.toggleFavorite(track);
    expect(added.isFailure, isFalse);
    expect(added.isFavorite, isTrue);
    expect(discover.isFavorite(track), isTrue);
    expect(await repository.favoriteKeys(), contains('wy:111'));
  });

  test('加入列表：创建后写入、重复加入返回 false', () async {
    final playlistId = await repository.createPlaylist('我的列表');
    await library.refreshPlaylists(force: true);
    final track = (await discover.loadLeaderboardTracks('3778678')).single;

    // 「加入列表」统一流程的数据面：DiscoverTrack → PlaylistTrack → 写入。
    expect(
      (await library.addTracksToPlaylist(playlistId, [
        discover.toPlaylistTrack(track),
      ])).changed,
      1,
    );
    expect(
      (await library.addTracksToPlaylist(playlistId, [
        discover.toPlaylistTrack(track),
      ])).changed,
      0,
    );

    final stored = await repository.listPlaylistTracks(playlistId);
    expect(stored, hasLength(1));
    expect(stored.single.songId, '111');
    expect(stored.single.raw['songmid'], 111);
  });

  test('加入我的收藏 / 播放历史（统一流程的数据面）', () async {
    final track = (await discover.loadLeaderboardTracks('3778678')).single;
    final playlistTrack = discover.toPlaylistTrack(track);

    expect((await library.addTracksToFavorites([playlistTrack])).changed, 1);
    expect((await library.addTracksToFavorites([playlistTrack])).changed, 0);
    expect(await repository.favoriteKeys(), contains('wy:111'));

    await library.addTracksToHistory([playlistTrack]);
    expect((await repository.listHistory()).single.songId, '111');
  });

  test('导入歌单详情：同名复用且重复导入幂等', () async {
    final detail = await discover.loadPlaylistDetail('abc', 1);
    final first = await discover.importDetailToLibrary(detail);
    expect(first.added, 1);
    expect(first.total, 1);
    final stored = await repository.listPlaylistTracks(first.playlistId);
    expect(stored.single.songId, '111');
    expect(stored.single.raw['songmid'], 111);

    final again = await discover.importDetailToLibrary(detail);
    expect(again.playlistId, first.playlistId);
    expect(again.added, 0);
  });

  test('链接导入：按指定平台拉取；未接入平台归一化为 DiscoverFailure', () async {
    final result = await discover.importPlaylistFromLink('wy', 'abc');
    expect(result.added, 1);

    await expectLater(
      discover.importPlaylistFromLink('tx', 'abc'),
      throwsA(isA<DiscoverFailure>()),
    );
  });

  test('loadHotSearches：成功后缓存；失败静默为空', () async {
    await discover.loadHotSearches();
    expect(discover.hotSearches, ['晴天', '夜曲']);
    final snapshot = discover.state;
    expect(snapshot.hotSearches, ['晴天', '夜曲']);
    expect(
      () => snapshot.hotSearches.add('多余'),
      throwsUnsupportedError,
      reason: '快照不能反向修改内部热搜缓存',
    );
    await discover.loadHotSearches();
    expect(source.hotSearchCalls, 1); // 幂等，不重复请求

    final failing = FakeDiscoverSource()..fail = true;
    final discover2 = buildDiscover(sources: {'wy': failing});
    await discover2.loadHotSearches();
    expect(discover2.hotSearches, isEmpty);
  });

  test('热搜加载的 in-flight 按渠道隔离：旧渠道完成不清新渠道加载态', () async {
    final wy = FakeDiscoverSource()
      ..hotWords = const ['wy 热词']
      ..hotSearchGate = Completer<void>();
    final tx = FakeDiscoverSource(sourceKey: 'tx')
      ..hotWords = const ['tx 热词']
      ..hotSearchGate = Completer<void>();
    final multi = buildDiscover(
      sources: {'wy': wy, 'tx': tx},
      initialKey: 'wy',
    );

    final wyLoad = multi.loadHotSearches();
    expect(multi.state.hotSearchLoading, isTrue);
    await Future<void>.delayed(Duration.zero);
    expect(wy.hotSearchCalls, 1);

    multi.selectChannel('tx');
    expect(multi.state.hotSearchLoading, isFalse, reason: '新渠道尚未加载');
    // 旧渠道仍在途时，新渠道可以独立发起，不能被全局单飞吞掉。
    final txLoad = multi.loadHotSearches();
    expect(multi.state.hotSearchLoading, isTrue);
    await Future<void>.delayed(Duration.zero);
    expect(tx.hotSearchCalls, 1);

    wy.hotSearchGate!.complete();
    await wyLoad;
    expect(multi.state.hotSearchLoading, isTrue, reason: '旧渠道完成不能清掉新渠道加载态');
    expect(multi.hotSearches, isEmpty);

    tx.hotSearchGate!.complete();
    await txLoad;
    expect(multi.state.hotSearchLoading, isFalse);
    expect(multi.hotSearches, ['tx 热词']);

    multi.selectChannel('wy');
    expect(multi.hotSearches, ['wy 热词'], reason: '各渠道缓存独立保留');
  });

  test('平台切换：数据源紧随，热搜按平台分别缓存', () async {
    final tx = FakeDiscoverSource(sourceKey: 'tx');
    final multi = buildDiscover(sources: {'wy': source, 'tx': tx});
    expect(multi.sourceKeys, ['tx', 'wy']);
    expect(multi.channelKey, 'tx', reason: '默认选中规范顺序第一个可用平台');

    await multi.loadHotSearches();
    expect(multi.hotSearches, ['晴天', '夜曲']);
    expect(tx.hotSearchCalls, 1);
    expect(source.hotSearchCalls, 0);

    multi.selectChannel('wy');
    expect(multi.channelKey, 'wy');
    expect(multi.hotSearches, isEmpty);
    await multi.loadHotSearches();
    expect(multi.hotSearches, ['晴天', '夜曲']);
    expect(source.hotSearchCalls, 1);

    multi.selectChannel('tx');
    expect(multi.hotSearches, ['晴天', '夜曲']);
    expect(tx.hotSearchCalls, 1); // 命中缓存

    // 非发现渠道：允许选中但能力全部降级（资料页据此隐藏热榜/歌单）。
    multi.selectChannel('nope');
    expect(multi.channelKey, 'nope');
    expect(multi.hasDiscoverSource, isFalse);
    expect(multi.supportsLeaderboards, isFalse);
    expect(multi.supportsPlaylists, isFalse);
    expect(multi.supportsHotSearch, isFalse);
    expect(multi.leaderboards, isEmpty);
    expect(multi.hotSearches, isEmpty);
    await expectLater(multi.loadTags(), throwsA(isA<DiscoverFailure>()));
  });

  test('标签 / 歌单列表 / 搜索 / 详情委托数据源', () async {
    final tags = await discover.loadTags();
    expect(tags.hotTags.single.name, '华语');
    expect(tags.categories.single.name, '语种');

    final page = await discover.loadPlaylists('华语', 1);
    expect(page.playlists.single.name, '测试歌单');
    expect(page.total, 1);

    final search = await discover.searchPlaylists('周杰伦', 1);
    expect(search.playlists.single.name, '搜索:周杰伦');

    final detail = await discover.loadPlaylistDetail('123', 1);
    expect(detail.info.id, '123');
    expect(detail.tracks.single.songId, '111');
  });

  test('资料库变化转发通知（收藏按钮响应）', () async {
    var notified = 0;
    lastScope!.container.listen(discoverProvider, (_, _) => notified++);
    final playlistId = await repository.createPlaylist('列表');
    await library.refreshPlaylists(force: true);
    expect(playlistId, greaterThan(0));
    expect(notified, greaterThan(0));
  });
  test('invalidate 重建后生命周期复位：渠道变化仍会通知新快照', () {
    final tx = FakeDiscoverSource(sourceKey: 'tx');
    buildDiscover(sources: {'wy': source, 'tx': tx}, initialKey: 'wy');
    final scope = lastScope!;
    final selection = lastSelection!;

    scope.container.invalidate(discoverProvider);
    final rebuilt = scope.container.read(discoverProvider.notifier);
    expect(rebuilt.channelKey, 'wy');
    selection.select('tx');
    final snapshot = scope.container.read(discoverProvider);
    expect(snapshot.channelKey, 'tx');
    expect(snapshot.hasDiscoverSource, isTrue);
  });
}

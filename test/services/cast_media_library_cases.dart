/// 车机媒体库控制器：浏览树懒加载、动作映射与语音搜索。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:molia/services/cast/car_browse_tree.dart';
import 'package:molia/services/cast/car_media_library.dart';

const _labels = CarBrowseLabels(
  queue: '队列',
  favorites: '收藏',
  recent: '最近播放',
  playlists: '歌单',
);

const _one = CarTrack(stableId: 'kw:1', title: '晴天', artist: '周杰伦');
const _two = CarTrack(stableId: 'wy:2', title: '夜曲', artist: '周杰伦');

class _FakeData implements CarLibraryDataPort {
  _FakeData({
    this.queue = const [],
    this.favorites = const [],
    this.recent = const [],
    this.playlistSummaries = const [],
    this.tracksByPlaylist = const {},
  });

  List<CarTrack> queue;
  List<CarTrack> favorites;
  List<CarTrack> recent;
  List<CarPlaylist> playlistSummaries;
  Map<int, List<CarTrack>> tracksByPlaylist;

  final List<String> calls = [];

  @override
  Future<List<CarTrack>> queueTracks() async => queue;

  @override
  Future<List<CarTrack>> favoriteTracks() async => favorites;

  @override
  Future<List<CarTrack>> recentTracks() async => recent;

  @override
  Future<List<CarPlaylist>> playlists() async => playlistSummaries;

  @override
  Future<List<CarTrack>> playlistTracks(int playlistId) async =>
      tracksByPlaylist[playlistId] ?? const [];

  @override
  Future<void> playQueueIndex(int index) async {
    calls.add('queue:$index');
  }

  @override
  Future<void> playFavorite(
    String stableId, {
    required String contextName,
  }) async {
    calls.add('favorite:$stableId:$contextName');
  }

  @override
  Future<void> playRecent(
    String stableId, {
    required String contextName,
  }) async {
    calls.add('recent:$stableId:$contextName');
  }

  @override
  Future<void> playPlaylistTrack(int playlistId, int index) async {
    calls.add('playlist:$playlistId:$index');
  }
}

void main() {
  group('CarMediaLibraryController', () {
    test('顶层只给四个可展开分组，不提前读曲目', () async {
      final data = _FakeData(queue: const [_one], favorites: const [_two]);
      final library = CarMediaLibraryController(data);

      final roots = await library.children(
        CarBrowseTreeBuilder.rootId,
        _labels,
      );

      expect(roots.map((node) => node.id), [
        'queue',
        'favorites',
        'recent',
        'playlists',
      ]);
      expect(roots.every((node) => node.isBrowsable), isTrue);
      expect(roots.every((node) => node.children.isEmpty), isTrue);
      expect(data.calls, isEmpty);
    });

    test('展开队列 / 收藏 / 最近播放：返回可播叶子', () async {
      final data = _FakeData(
        queue: const [_one, _two],
        favorites: const [_two],
        recent: const [_one],
      );
      final library = CarMediaLibraryController(data);

      final queue = await library.children(
        CarBrowseTreeBuilder.queueRootId,
        _labels,
      );
      expect(queue.map((node) => node.id), ['queue:0', 'queue:1']);
      expect(queue[1].title, '夜曲');
      expect(queue[1].isPlayable, isTrue);
      expect(queue[1].isBrowsable, isFalse);

      final favorites = await library.children(
        CarBrowseTreeBuilder.favoritesRootId,
        _labels,
      );
      expect(favorites.single.id, 'favorite:wy:2');

      final recent = await library.children(
        CarBrowseTreeBuilder.recentRootId,
        _labels,
      );
      expect(recent.single.id, 'recent:kw:1');
    });

    test('展开歌单根与单个歌单：分组懒加载曲目', () async {
      final data = _FakeData(
        playlistSummaries: const [CarPlaylist(id: 7, name: 'Road')],
        tracksByPlaylist: const {
          7: [_one, _two],
        },
      );
      final library = CarMediaLibraryController(data);

      final roots = await library.children(
        CarBrowseTreeBuilder.playlistsRootId,
        _labels,
      );
      expect(roots.single.id, 'playlist:7');
      expect(roots.single.title, 'Road');
      expect(roots.single.isBrowsable, isTrue);
      expect(roots.single.children, isEmpty);

      final leaves = await library.children('playlist:7', _labels);
      expect(leaves.map((node) => node.id), ['playlist:7:0', 'playlist:7:1']);
      expect(await library.children('playlist:9', _labels), isEmpty);
      expect(await library.children('unknown', _labels), isEmpty);
    });

    test('动作映射到真实播放入口（收藏 / 最近带来源上下文）', () async {
      final data = _FakeData();
      final library = CarMediaLibraryController(data);

      await library.play(const CarPlayAction.queueIndex(3), _labels);
      await library.play(const CarPlayAction.favorite('kw:1'), _labels);
      await library.play(const CarPlayAction.recent('wy:2'), _labels);
      await library.play(const CarPlayAction.playlistTrack(7, 2), _labels);

      expect(data.calls, [
        'queue:3',
        'favorite:kw:1:收藏',
        'recent:wy:2:最近播放',
        'playlist:7:2',
      ]);
    });

    test('语音搜索：标题完全匹配优先，其次子串，再退回歌单名', () async {
      final data = _FakeData(
        queue: const [_one],
        favorites: const [_two],
        recent: const [],
        playlistSummaries: const [CarPlaylist(id: 4, name: 'Road Trip')],
      );
      final library = CarMediaLibraryController(data);

      await library.playFromSearch('晴天', _labels);
      expect(data.calls, ['queue:0']);

      data.calls.clear();
      await library.playFromSearch('夜曲', _labels);
      expect(data.calls, ['favorite:wy:2:收藏']);

      data.calls.clear();
      await library.playFromSearch('周杰伦', _labels);
      expect(data.calls, ['queue:0'], reason: '队列优先命中');

      data.calls.clear();
      await library.playFromSearch('road', _labels);
      expect(data.calls, ['playlist:4:0']);

      data.calls.clear();
      await library.playFromSearch('   ', _labels);
      expect(data.calls, isEmpty);
    });
  });
}

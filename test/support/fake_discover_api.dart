import 'dart:async';

import 'package:molia/domain/models/discover.dart';
import 'package:molia/sources/builtin/builtin_transport.dart';
import 'package:molia/sources/builtin/discover_source.dart';
import 'package:molia/sources/source_track.dart';
import 'package:molia/sources/builtin/discover_track_mapper.dart';

/// 内存版发现数据源（provider / widget 测试用，不发网络请求）。
class FakeDiscoverSource implements DiscoverSource {
  FakeDiscoverSource({this.sourceKey = 'wy'});

  @override
  final String sourceKey;

  @override
  bool get supportsLeaderboards => leaderboards.isNotEmpty;
  @override
  bool get supportsPlaylists => true;
  @override
  bool get supportsPlaylistSearch => true;
  @override
  bool get supportsHotSearch => true;

  bool fail = false;
  int leaderboardCalls = 0;
  int leaderboardCoverCalls = 0;
  int hotSearchCalls = 0;
  int tagCalls = 0;
  List<String> hotWords = const ['晴天', '夜曲'];
  Completer<void>? hotSearchGate;

  /// 榜单封面：默认给一个可直接断言的 URL；设为 null 时走首曲封面兜底。
  String? leaderboardCoverUrl = 'file:///tmp/board-cover.jpg';
  bool failLeaderboardCover = false;
  Completer<String?>? leaderboardCoverGate;

  /// 为 true 时榜单曲目不带封面（用于「封面失败占位」用例）。
  bool coverlessLeaderboardTracks = false;

  /// 歌单分页测试开关：总页数 × 每页条数（默认单页单条，保持既有用例数据）。
  int playlistPages = 1;
  int playlistsPerPage = 1;

  /// 已请求过的歌单页码（自动翻页断言用）。
  final List<int> playlistPageCalls = [];

  final DiscoverTrack track = const DiscoverTrack(
    sourceKey: 'wy',
    songId: '111',
    title: '歌曲A',
    artist: '歌手',
    album: '专辑',
    coverUrl: 'https://p1.music.126.net/x.jpg',
    durationMs: 245000,
    raw: {'songmid': 111, 'source': 'wy'},
  );

  @override
  List<DiscoverLeaderboard> leaderboards = const [
    DiscoverLeaderboard(id: 'wy__3778678', name: '热歌榜', bangid: '3778678'),
  ];

  Future<T> _guard<T>(T value) async {
    if (fail) throw StateError('mock failure');
    return value;
  }

  @override
  bool get hasLeaderboardCoverEndpoint => false;

  @override
  Future<List<DiscoverTrack>> leaderboardTracks(
    BuiltinTransport http,
    String bangid,
  ) {
    leaderboardCalls++;
    if (!coverlessLeaderboardTracks) return _guard([track]);
    return _guard([
      DiscoverTrack(
        sourceKey: track.sourceKey,
        songId: track.songId,
        title: track.title,
        artist: track.artist,
        album: track.album,
        durationMs: track.durationMs,
        raw: track.raw,
      ),
    ]);
  }

  @override
  Future<String?> leaderboardCover(BuiltinTransport http, String bangid) {
    leaderboardCoverCalls++;
    final gate = leaderboardCoverGate;
    if (gate != null) return gate.future;
    if (failLeaderboardCover) {
      return Future.error(StateError('mock cover failure'));
    }
    return Future.value(leaderboardCoverUrl);
  }

  /// 标签覆盖：为空时用默认的单热门 + 单分类（空分类等用例按需替换）。
  DiscoverTags? tagsOverride;

  /// 标签请求闸门：非空时等闸门完成再返回（加载中骨架用例）。
  Completer<DiscoverTags>? tagsGate;

  @override
  Future<DiscoverTags> tags(BuiltinTransport http) async {
    tagCalls++;
    final gate = tagsGate;
    if (gate != null) return _guard(await gate.future);
    final override = tagsOverride;
    if (override != null) return _guard(override);
    return _guard(
      const DiscoverTags(
        hotTags: [DiscoverTag(id: '华语', name: '华语')],
        categories: [
          DiscoverTagCategory(
            name: '语种',
            tags: [DiscoverTag(id: '华语', name: '华语')],
          ),
        ],
      ),
    );
  }

  @override
  Future<DiscoverPlaylistPage> playlists(
    BuiltinTransport http,
    String tagId,
    int page,
  ) {
    playlistPageCalls.add(page);
    final bool single = playlistPages <= 1 && playlistsPerPage <= 1;
    return _guard(
      DiscoverPlaylistPage(
        playlists: [
          for (var i = 0; i < playlistsPerPage; i++)
            DiscoverPlaylist(
              id: '$tagId-$page-$i',
              name: single ? '测试歌单' : '歌单 $page-$i',
              author: '作者',
              trackCount: 2,
            ),
        ],
        page: page,
        limit: playlistsPerPage,
        total: playlistsPerPage * playlistPages,
      ),
    );
  }

  @override
  Future<DiscoverPlaylistPage> searchPlaylists(
    BuiltinTransport http,
    String keyword,
    int page,
  ) => _guard(
    DiscoverPlaylistPage(
      playlists: [DiscoverPlaylist(id: '9', name: '搜索:$keyword')],
      page: page,
      limit: 20,
      total: 1,
    ),
  );

  @override
  Future<DiscoverDetail> playlistDetail(
    BuiltinTransport http,
    String rawId,
    int page,
  ) => _guard(
    DiscoverDetail(
      info: DiscoverPlaylist(id: rawId, name: '歌单详情'),
      tracks: [track],
    ),
  );

  @override
  Future<List<String>> hotSearches(BuiltinTransport http) async {
    hotSearchCalls++;
    final gate = hotSearchGate;
    if (gate != null) await gate.future;
    return _guard(hotWords);
  }
}

/// 供测试使用的 [SourceTrack]（多平台 raw 结构）。
SourceTrack fakeSourceTrack({
  String sourceKey = 'wy',
  String songId = '111',
  String title = '歌曲A',
  Map<String, dynamic>? raw,
}) => SourceTrack(
  sourceKey: sourceKey,
  origin: 'builtin',
  title: title,
  artist: '歌手',
  album: '专辑',
  raw: raw ?? {'songmid': songId, 'source': sourceKey},
);

/// 便捷：SourceTrack → DiscoverTrack（与内置平台实现同一映射）。
DiscoverTrack fakeDiscoverTrack({
  String sourceKey = 'wy',
  String songId = '111',
  String title = '歌曲A',
  Map<String, dynamic>? raw,
}) => discoverTrackOf(
  fakeSourceTrack(sourceKey: sourceKey, songId: songId, title: title, raw: raw),
);

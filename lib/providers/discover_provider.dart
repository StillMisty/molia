import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../data/mapping/track_mapper.dart';
import '../domain/models/discover.dart';
import '../domain/models/failure.dart';
import '../domain/models/library.dart';
import '../domain/models/track.dart';
import '../domain/models/play_mode.dart';
import '../sources/builtin/builtin_search.dart';
import '../sources/builtin/builtin_transport.dart';
import '../sources/builtin/discover_source.dart';
import '../sources/raw_track.dart';
import '../sources/source_track.dart';
import '../services/discover_settings.dart';
import 'channel_selection.dart';
import 'library_outcome.dart';
import 'library_provider.dart';
import '../app/bootstrap/runtime_providers.dart';
import 'app_providers.dart';
import 'playback_provider.dart';

part 'discover_provider.g.dart';

/// 发现能力失败（领域 [SourceFailure] 的 provider 包装，UI 只读 kind/retryable）。
class DiscoverFailure implements Exception {
  final SourceFailure failure;

  const DiscoverFailure(this.failure);

  @override
  String toString() =>
      'DiscoverFailure(${failure.kind.name}): ${failure.message}';
}

/// 发现页 UI 门面（多平台）：
/// - 统一渠道选择（默认可发现平台，也允许脚本扩展源 / any-listen 等无发现
///   能力的渠道——此时 `supports*` 全为 false，UI 自动隐藏热榜 / 歌单）；
/// - 热榜（静态表 + 详情曲目）、歌单（热门标签/标签目录、标签浏览、
///   链接/ID 详情、搜索）、热搜词；
/// - 曲目播放/收藏/加入列表复用 [PlaybackProvider] 与 [LibraryProvider]；
/// - 错误统一归一化为 [DiscoverFailure]（内部 [SourceFailure]）。
/// 发现页对 UI 暴露的不可变快照。
@immutable
class DiscoverState {
  const DiscoverState({
    required this.channelKey,
    required this.sourceKeys,
    required this.hasDiscoverSource,
    required this.supportsLeaderboards,
    required this.supportsPlaylists,
    required this.supportsPlaylistSearch,
    required this.supportsHotSearch,
    required this.hotSearchEnabled,
    required this.leaderboards,
    required this.hotSearches,
    required this.hotSearchLoading,
    required this.playlists,
  });

  final String channelKey;
  final List<String> sourceKeys;
  final bool hasDiscoverSource;
  final bool supportsLeaderboards;
  final bool supportsPlaylists;
  final bool supportsPlaylistSearch;
  final bool supportsHotSearch;

  /// 热搜偏好是否已就绪且开启；关闭或未读完偏好时不请求 / 不出热搜。
  final bool hotSearchEnabled;
  final List<DiscoverLeaderboard> leaderboards;
  final List<String> hotSearches;
  final bool hotSearchLoading;
  final List<PlaylistInfo> playlists;

  static const DiscoverState empty = DiscoverState(
    channelKey: '',
    sourceKeys: [],
    hasDiscoverSource: false,
    supportsLeaderboards: false,
    supportsPlaylists: false,
    supportsPlaylistSearch: false,
    supportsHotSearch: false,
    hotSearchEnabled: false,
    leaderboards: [],
    hotSearches: [],
    hotSearchLoading: false,
    playlists: [],
  );
}

@Riverpod(keepAlive: true, name: 'discoverProvider')
class DiscoverProvider extends _$DiscoverProvider {
  PlaybackProvider? _playback;
  LibraryProvider? _library;
  late BuiltinTransport _builtinTransport;
  ChannelSelection? _selection;
  DiscoverSettings? _discoverSettings;
  late Map<String, DiscoverSource> _sources;

  @override
  DiscoverState build() {
    _disposed = false;
    final runtime = ref.read(appRuntimeProvider);
    _playback = runtime.maybe<PlaybackProvider>();
    _library = runtime.maybe<LibraryProvider>();
    _builtinTransport = ref.read(discoverBuiltinTransportProvider);
    _selection = runtime.maybe<ChannelSelection>();
    _discoverSettings = runtime.maybe<DiscoverSettings>();
    _sources = ref.read(discoverSourcesProvider);
    final library = _library;
    final selection = _selection;
    final settings = _discoverSettings;
    if (library == null || selection == null) {
      ref.onDispose(() => _disposed = true);
      return DiscoverState.empty;
    }
    if (settings != null) {
      settings.changes.addListener(_onDiscoverSettingsChanged);
    }
    _lastFavoritesRevision = library.favoritesRevision;
    _lastPlaylistsRevision = library.playlistsRevision;
    selection.changes.addListener(_onChannelSelectionChanged);
    library.changes.addListener(_onLibraryChanged);
    ref.onDispose(() {
      _disposed = true;
      selection.changes.removeListener(_onChannelSelectionChanged);
      library.changes.removeListener(_onLibraryChanged);
      settings?.changes.removeListener(_onDiscoverSettingsChanged);
    });
    return _snapshot();
  }

  DiscoverState _snapshot() => DiscoverState(
    channelKey: _selection!.key,
    sourceKeys: List.unmodifiable(sourceKeys),
    hasDiscoverSource: hasDiscoverSource,
    supportsLeaderboards: supportsLeaderboards,
    supportsPlaylists: supportsPlaylists,
    supportsPlaylistSearch: supportsPlaylistSearch,
    supportsHotSearch: supportsHotSearch,
    hotSearchEnabled: _hotSearchesEnabled,
    leaderboards: List.unmodifiable(leaderboards),
    // 热搜词来自内部按渠道缓存的可变列表：复制一次，快照不能反向污染缓存。
    hotSearches: List.unmodifiable(hotSearches),
    hotSearchLoading: _hotSearchLoading,
    playlists: List.unmodifiable(_library?.customPlaylists ?? const []),
  );

  void _emit() {
    if (_disposed) return;
    state = _snapshot();
  }

  void _onLibraryChanged() {
    final library = _library;
    if (library == null) return;
    final favorites = library.favoritesRevision;
    final playlists = library.playlistsRevision;
    if (favorites == _lastFavoritesRevision &&
        playlists == _lastPlaylistsRevision) {
      return;
    }
    _lastFavoritesRevision = favorites;
    _lastPlaylistsRevision = playlists;
    _emit();
  }

  int _lastFavoritesRevision = 0;
  int _lastPlaylistsRevision = 0;

  /// 派生缓存代际：托盘隐藏释放热搜 / 榜单封面后，释放前的在途请求不得
  /// 把旧结果写回缓存。
  int _cacheGeneration = 0;

  bool _disposed = false;

  /// 当前渠道 key（由 [ChannelSelection] 唯一持有，默认规范顺序第一个平台）。
  ///
  /// 同时决定热榜 / 歌单与搜索（Ctrl+F / 搜索 tab 都只搜当前渠道）。资料页的
  /// 渠道集合是「可搜索源 + 内置发现平台」的并集：脚本扩展源 / any-listen 等
  /// 没有内置发现能力的渠道也可选，此时 `supports*` 全部为 false，UI 自动
  /// 隐藏热榜 / 歌单（含热搜词）。
  String get channelKey => _selection?.key ?? '';

  void _onChannelSelectionChanged() {
    if (_disposed) return;
    _emit();
  }

  /// 偏好已读完且开启时才启用热搜；测试未接线视为默认开启。
  bool get _hotSearchesEnabled {
    final settings = _discoverSettings;
    if (settings == null) return true;
    return settings.loaded && settings.showHotSearches;
  }

  /// 偏好就绪 / 开关变化：关闭时立即清空热搜缓存与派生建议；就绪后补发
  /// 之前被推迟的加载。远端同步应用后的重载也走同一条通知。
  void _onDiscoverSettingsChanged() {
    if (_disposed || _selection == null || _library == null) return;
    if (!_hotSearchesEnabled) {
      _hotSearchesBySource.clear();
      _hotSearchRequested = false;
    }
    _emit();
    if (_hotSearchesEnabled && _hotSearchRequested) {
      unawaited(loadHotSearches());
    }
  }

  /// 可用平台（保持内置注册顺序，注入的假数据源同样适用）。
  List<String> get sourceKeys => [
    for (final key in BuiltinDiscover.sourceKeys)
      if (_sources.containsKey(key)) key,
  ];

  /// 平台展示名（与「音源」页一致：酷我/酷狗/QQ/网易/咪咕）。
  String sourceDisplayName(String sourceKey) =>
      BuiltinSearch.displayName(sourceKey);

  /// 当前渠道对应的发现数据源；无发现能力（非内置平台）时为 null。
  DiscoverSource? get _source => _sources[channelKey];

  /// 当前渠道是否具备发现能力（热榜 / 歌单 / 热搜）。
  bool get hasDiscoverSource => _source != null;

  /// 切换渠道（空值或同值忽略；允许无发现能力的渠道——相关能力降级）。
  ///
  /// 只委托给 [ChannelSelection]：搜索也读同一实例，不再需要调用方同步两份
  /// 渠道状态。偏好持久化与失败吞错在 selection 内。
  void selectChannel(String sourceKey) => _selection?.select(sourceKey);

  bool get supportsLeaderboards => _source?.supportsLeaderboards ?? false;
  bool get supportsPlaylists => _source?.supportsPlaylists ?? false;
  bool get supportsPlaylistSearch => _source?.supportsPlaylistSearch ?? false;
  bool get supportsHotSearch => _source?.supportsHotSearch ?? false;

  /// 静态榜单表（无需网络；随当前渠道变化）。
  List<DiscoverLeaderboard> get leaderboards =>
      _source?.leaderboards ?? const [];

  /// 热搜词（搜索框下方展示；失败静默为空；按平台分别缓存）。
  final Map<String, List<String>> _hotSearchesBySource = {};

  /// 按渠道的 in-flight 热搜加载：切渠道不吞新渠道请求，旧请求完成只写
  /// 自己的缓存键，不误清新渠道的加载态。
  final Map<String, Future<void>> _hotSearchLoads = {};
  bool get _hotSearchLoading =>
      _hotSearchesEnabled && _hotSearchLoads.containsKey(channelKey);

  /// 偏好就绪前收到的加载意图：读完若已开启再补发，避免关闭状态启动即联网。
  bool _hotSearchRequested = false;

  List<String> get hotSearches => _hotSearchesEnabled
      ? (_hotSearchesBySource[channelKey] ?? const [])
      : const [];

  /// 已解析的榜单封面（按 board.id 缓存；null = 已失败 / 无封面）。
  final Map<String, String?> _leaderboardCovers = {};

  /// 进行中的榜单封面请求（按 board.id single-flight）。
  final Map<String, Future<String?>> _leaderboardCoverLoads = {};

  /// 已缓存的榜单封面；未加载 / 失败返回 null。
  String? leaderboardCoverOf(DiscoverLeaderboard board) =>
      _leaderboardCovers[board.id];

  /// 托盘隐藏 / 系统低内存：释放可重建的发现页派生缓存。
  ///
  /// 清热搜词（按渠道）与榜单封面地址，并递增代际让释放前的在途请求不再
  /// 回写；保留渠道选择、静态榜单表与列表清单。恢复后下次打开发现页 / 搜索
  /// 辅助时按需重新拉取。
  void releaseCaches() {
    if (_disposed) return;
    _cacheGeneration++;
    _hotSearchesBySource.clear();
    _leaderboardCovers.clear();
    _hotSearchRequested = false;
    _emit();
  }

  /// 按需加载榜单封面：先问平台的轻量接口，失败再用首曲封面兜底。
  ///
  /// 只由可见磁贴触发（SliverGrid 懒构建），不会在打开热榜 tab 时并发拉
  /// 全部榜单的完整曲目列表；成功封面按 board.id 缓存，失败不缓存以便重试。
  Future<String?> loadLeaderboardCover(DiscoverLeaderboard board) {
    if (_leaderboardCovers.containsKey(board.id)) {
      return Future.value(_leaderboardCovers[board.id]);
    }
    final existing = _leaderboardCoverLoads[board.id];
    if (existing != null) return existing;
    final source = _source;
    if (source == null) return Future.value(null);
    final generation = _cacheGeneration;
    late final Future<String?> request;
    request = _resolveLeaderboardCover(source, board)
        .then((value) {
          // 只缓存成功结果：失败 / 无封面时下一次调用可以重试，避免一次
          // 瞬时网络错误把占位钉死到本次会话结束。释放后的旧响应不写回。
          if (generation == _cacheGeneration &&
              value != null &&
              value.isNotEmpty) {
            _leaderboardCovers[board.id] = value;
          }
          return value;
        })
        .catchError((Object _) => null)
        .whenComplete(() {
          _leaderboardCoverLoads.remove(board.id);
        });
    _leaderboardCoverLoads[board.id] = request;
    return request;
  }

  Future<String?> _resolveLeaderboardCover(
    DiscoverSource source,
    DiscoverLeaderboard board,
  ) async {
    var directFailed = false;
    try {
      final direct = (await source.leaderboardCover(
        _builtinTransport,
        board.bangid,
      ))?.trim();
      if (direct != null && direct.isNotEmpty) return direct;
    } catch (_) {
      directFailed = true;
    }
    // 有轻量封面接口但请求异常：不回退完整曲目列表，避免网络异常时多个
    // 可见磁贴同时拉整张榜单；等下一次可见 / 详情页打开时再重试。
    if (directFailed && source.hasLeaderboardCoverEndpoint) return null;
    try {
      final tracks = await source.leaderboardTracks(
        _builtinTransport,
        board.bangid,
      );
      for (final track in tracks) {
        final cover = track.coverUrl?.trim() ?? '';
        if (cover.isNotEmpty) return cover;
      }
    } catch (_) {
      // 首曲也失败：磁贴保留平台色占位，不阻塞列表。
    }
    return null;
  }

  /// 加载当前平台热搜词（幂等；失败静默，不影响搜索）。
  ///
  /// in-flight 按渠道 key 维护：当前渠道加载中再次调用复用同一 Future；
  /// 切到另一渠道后新渠道可独立发起，不会被旧渠道的在途请求吞掉。偏好未读完
  /// 或关闭时不发请求；未读完期间的请求意图在偏好读完后按开关补发。
  Future<void> loadHotSearches({bool force = false}) {
    final source = _source;
    if (source == null || !source.supportsHotSearch) {
      return Future.value();
    }
    if (!_hotSearchesEnabled) {
      final settings = _discoverSettings;
      if (settings != null && !settings.loaded) _hotSearchRequested = true;
      return Future.value();
    }
    _hotSearchRequested = true;
    final key = channelKey;
    if (!force && _hotSearchesBySource.containsKey(key)) {
      return Future.value();
    }
    final existing = _hotSearchLoads[key];
    if (existing != null) return existing;
    final load = _loadHotSearchesFor(key, source);
    _hotSearchLoads[key] = load;
    _emit();
    return load;
  }

  Future<void> _loadHotSearchesFor(String key, DiscoverSource source) async {
    // 先让调用方登记 in-flight，再真正发请求（同步抛错也不会漏掉清理）。
    await null;
    if (_disposed) {
      _hotSearchLoads.remove(key);
      return;
    }
    if (!_hotSearchesEnabled) {
      _hotSearchLoads.remove(key);
      if (key == channelKey) _emit();
      return;
    }
    final generation = _cacheGeneration;
    try {
      final words = await source.hotSearches(_builtinTransport);
      if (_disposed) return;
      if (generation == _cacheGeneration && _hotSearchesEnabled) {
        _hotSearchesBySource[key] = words;
      }
    } catch (e) {
      debugPrint('[Discover] 加载热搜词失败($key): $e');
    } finally {
      _hotSearchLoads.remove(key);
      if (!_disposed && key == channelKey) _emit();
    }
  }

  /// 榜单曲目（静态表 → 详情曲目）。
  Future<List<DiscoverTrack>> loadLeaderboardTracks(String bangid) =>
      _guard((source) => source.leaderboardTracks(_builtinTransport, bangid));

  /// 歌单标签（热门 + 分类目录）。
  Future<DiscoverTags> loadTags() =>
      _guard((source) => source.tags(_builtinTransport));

  /// 标签歌单列表（[tagId] 为空表示平台默认推荐）。
  Future<DiscoverPlaylistPage> loadPlaylists(String tagId, int page) =>
      _guard((source) => source.playlists(_builtinTransport, tagId, page));

  /// 歌单搜索。
  Future<DiscoverPlaylistPage> searchPlaylists(String keyword, int page) =>
      _guard(
        (source) => source.searchPlaylists(_builtinTransport, keyword, page),
      );

  /// 歌单详情（支持链接 / ID / 平台内合成 id）。
  Future<DiscoverDetail> loadPlaylistDetail(String rawId, int page) =>
      _guard((source) => source.playlistDetail(_builtinTransport, rawId, page));

  /// 播放发现曲目队列（测试 / 兼容入口；生产页面走 `TrackHandoff`）。
  ///
  /// 与 [domainTracksOf] 共用同一份领域曲目转换和 `playDomainTracks` 后端，
  /// 与 [domainTracksOf] 共用同一份领域曲目转换和播放后端。`mode` 非空时
  /// 先切换播放模式。
  Future<void> playTracks(
    List<DiscoverTrack> tracks,
    int index, {
    String? contextName,
    PlayMode? mode,
  }) async {
    final domainTracks = domainTracksOf(tracks);
    if (domainTracks.isEmpty) return;
    if (mode != null) {
      await _playback!.setPlayMode(mode);
    }
    await _playback!.playDomainTracks(
      domainTracks,
      index.clamp(0, domainTracks.length - 1),
      contextName: contextName,
    );
  }

  /// 发现曲目 → 领域曲目（`TrackHandoff` 播放入口的统一形状）。
  ///
  /// raw 由 [_toSourceTrack] 原样透传，页面只拿领域 `Track`（不读 payload）；
  /// 与 [playTracks] 共用同一份曲目转换，不产生第二条映射口径。
  List<Track> domainTracksOf(List<DiscoverTrack> tracks) => [
    for (final track in tracks) trackFromSourceTrack(_toSourceTrack(track)),
  ];

  /// 收藏 / 取消收藏；仓库写失败以 failed 结果返回（图标态保持原样）。
  Future<FavoriteToggleOutcome> toggleFavorite(DiscoverTrack track) =>
      _library!.toggleFavoriteSourceTrack(_toSourceTrack(track));

  bool isFavorite(DiscoverTrack track) =>
      _library!.isFavorite(track.sourceKey, track.songId);

  /// 把歌单详情导入本地列表（同名列表复用）。
  ///
  /// 返回 `(playlistId, 新增数, 曲目总数)`。
  Future<({int playlistId, int added, int total})> importDetailToLibrary(
    DiscoverDetail detail, {
    String? fallbackName,
  }) {
    final name = detail.info.name.trim().isNotEmpty
        ? detail.info.name
        : (fallbackName ?? detail.info.id);
    return _library!.importTracksAsPlaylist(
      name: name,
      tracks: [for (final track in detail.tracks) toPlaylistTrack(track)],
    );
  }

  /// 按指定平台链接/ID 拉取歌单并导入本地列表。
  Future<({int playlistId, int added, int total})> importPlaylistFromLink(
    String sourceKey,
    String rawId, {
    String? fallbackName,
  }) async {
    final source = _sourceFor(sourceKey);
    final DiscoverDetail detail;
    try {
      detail = await source.playlistDetail(_builtinTransport, rawId, 1);
    } catch (e) {
      throw DiscoverFailure(SourceFailure.from(e));
    }
    return importDetailToLibrary(detail, fallbackName: fallbackName);
  }

  /// 我的列表（自建列表，不含默认收藏）。
  List<PlaylistInfo> get playlists => _library?.customPlaylists ?? const [];

  /// 新建列表（「加入列表」弹层内联创建）。
  Future<int> createPlaylist(String name) async =>
      await _library!.createPlaylist(name);

  /// 刷新我的列表（打开「加入列表」弹层前调用）。
  Future<void> refreshPlaylists() => _library!.refreshPlaylists(force: true);

  /// 指定平台的数据源；无内置发现能力时抛 [DiscoverFailure]。
  DiscoverSource _sourceFor(String sourceKey) {
    final source = _sources[sourceKey];
    if (source == null) {
      throw DiscoverFailure(
        SourceFailure(
          kind: FailureKind.unsupported,
          message: '渠道「$sourceKey」不支持发现内容',
        ),
      );
    }
    return source;
  }

  Future<T> _guard<T>(Future<T> Function(DiscoverSource source) action) async {
    final source = _source;
    if (source == null) {
      throw DiscoverFailure(
        SourceFailure(
          kind: FailureKind.unsupported,
          message: '渠道「$channelKey」不支持发现内容',
        ),
      );
    }
    try {
      return await action(source);
    } catch (e) {
      throw DiscoverFailure(SourceFailure.from(e));
    }
  }

  SourceTrack _toSourceTrack(DiscoverTrack track) => SourceTrack(
    sourceKey: track.sourceKey,
    origin: 'builtin',
    title: track.title,
    artist: track.artist,
    album: track.album,
    coverUrl: (track.coverUrl?.isNotEmpty ?? false) ? track.coverUrl : null,
    duration: (track.durationMs != null && track.durationMs! > 0)
        ? Duration(milliseconds: track.durationMs!)
        : null,
    qualities: qualitiesFromRaw(track.raw),
    raw: track.raw,
  );

  /// 发现曲目 → 资料库列表曲目（「加入列表」统一流程使用）。
  PlaylistTrack toPlaylistTrack(DiscoverTrack track) => PlaylistTrack(
    playlistId: 0,
    sourceKey: track.sourceKey,
    songId: track.songId,
    title: track.title,
    artist: track.artist,
    album: track.album,
    coverUrl: track.coverUrl,
    durationMs: track.durationMs,
    raw: track.raw,
    addedAt: DateTime.now().millisecondsSinceEpoch,
  );
}

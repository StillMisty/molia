/// 播放观察者：承担播放快照的「写」与派生动作（副作用扇出的唯一实现）。
///
/// 纯观察者（同 `PlayStatisticsService` 模式）：不触碰播放内核、不 import
/// provider；组合根创建后经 [PlaybackObserver.attach] 订阅 facade 的快照通道，
/// 任何页面与后台切歌都走同一条链路，单测可用假 facade / 假副作用入口
/// 脚本化驱动。
///
/// 承担的副作用（顺序与节流固定）：
/// - 最后播放信息（SharedPreferences 单 JSON 键；UI 经 provider getter 读取）；
/// - 桌面小组件（[PlaybackWidgetUpdater]，默认实现仅 Android 生效）；
/// - 封面预取（[ImagePreloadManager]）；
/// - 播放历史（[LibraryStore]）；
/// - 封面补取（artworkResolver → `facade.updateTrackArtwork`）；
/// - 首次真正出声请求通知权限。
///
/// 会话落盘（保存 / 进度 / 清除）不在这里，也没有第二处写者：它连同恢复态
/// 交接一起收在 `PlaybackSessionCoordinator`（恢复态与睡眠定时属 provider /
/// 会话模块的内存状态，同样不在此处）。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart'
    show GlobalKey, NavigatorState, WidgetsBinding;
import 'package:logging/logging.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../domain/models/library.dart';
import '../domain/models/track.dart';
import '../domain/ports/library_store.dart';
import '../domain/ports/playback_facade.dart';
import '../platform/pigeon/widget_adapter.dart' as widget_adapter;
import 'artwork/artwork_cache.dart';
import 'artwork/image_preload_manager.dart';
import '../playback/playback_power_policy.dart';
import 'covers/cover_resolution.dart';
import 'app_presence.dart';
import 'data_saver_service.dart';
import 'notification_permission.dart';

final _logger = Logger('molia.playback_observer');

/// 桌面小组件更新器（Android；Pigeon native interop 优先，旧通道兜底）。
///
/// 默认实现见 `lib/platform/pigeon/widget_adapter.dart`；测试注入记录器断言
/// 调用与顺序。
typedef PlaybackWidgetUpdater = Future<void> Function(
  Map<String, Object?> payload,
);

/// 默认小组件更新：非 Android 是空操作，失败静默（不影响播放主流程）。
Future<void> _updateAndroidWidget(Map<String, Object?> payload) =>
    widget_adapter.updateAndroidWidget(payload);

/// 播放快照副作用观察者：由组合根创建、挂接，与 provider 同生命周期。
///
/// 对外接口刻意收窄：挂接 / 拆线 + 最后播放信息读取与恢复态展示两条意图；
/// 所有写入细节（去重、过期丢弃）留在实现内部。
class PlaybackObserver {
  PlaybackObserver({
    required this._facade,
    this._dataSaver,
    this._libraryRepository,
    PlaybackWidgetUpdater? widgetUpdater,
    AlbumArtPreloadStrategy? albumArtPreloader,
    ArtworkCache? artworkCache,
    this._artworkResolver,
    CoverResolver? coverResolver,
    this._navigatorKey,
    Future<void> Function()? requestNotificationPermission,
    AppPresence? presence,
    PlaybackPowerPolicy? mobilePowerPolicy,
  }) : _widgetUpdater = widgetUpdater ?? _updateAndroidWidget,
       _albumArtPreloader =
           albumArtPreloader ??
           AlbumArtPreloadStrategy(
             artworkCache: artworkCache,
             coverUrlResolver: coverResolver == null
                 ? null
                 : (track) => coverResolver.displayOf(track).url,
           ),
       _coverResolver = coverResolver,
       _requestNotificationPermission =
           requestNotificationPermission ??
           NotificationPermission.ensureRequested,
       _presence = presence ?? AppPresence.instance,
       _powerPolicy = mobilePowerPolicy {
    _ready = _loadLastPlayedTrackInfo();
  }

  /// 最后播放信息单键：三项放进一份 JSON，一次 `setString` 完成。
  ///
  /// prefs 每次写都会重写整个文件（`docs/pitfalls.md` #93）：三项合并成一份
  /// JSON 后，切歌时最多触发一次整文件重写。
  static const String _lastPlayedTrackKey = 'last_played_track_v1';

  // v1 前的旧三键：只读一次做一次迁移，之后删除。
  static const String _legacyLastPlayedImageKey = 'last_played_image_url';
  static const String _legacyLastPlayedTrackNameKey = 'last_played_track_name';
  static const String _legacyLastPlayedArtistsKey = 'last_played_artists';

  final PlaybackFacade _facade;
  final DataSaverService? _dataSaver;

  /// 资料库仓库（播放开始时写 play_history；失败仅日志）。
  final LibraryStore? _libraryRepository;

  /// 桌面小组件更新入口（Android 通道；测试注入记录器）。
  final PlaybackWidgetUpdater _widgetUpdater;

  final AlbumArtPreloadStrategy _albumArtPreloader;

  /// 封面补取解析器（组合根注入）：曲目起播且无封面时调用；
  /// 返回空表示无法补取（省流网关由注入侧实现）。
  final Future<String?> Function(Track track)? _artworkResolver;

  /// 封面解析器（组合根注入；真实 / 展示两种语义由类型区分）。
  final CoverResolver? _coverResolver;

  /// 组合根注入（封面预加载需要 BuildContext）。
  final GlobalKey<NavigatorState>? _navigatorKey;

  /// 窗口存在态：后台期不预取封面；恢复后补一次（见 [_onPresenceChanged]）。
  final AppPresence _presence;

  /// 移动端前后台 / 歌词输出策略：封面预取只在应用内可见时执行。
  ///
  /// 与 [AppPresence] 是两条独立信号：桌面用窗口存在态，移动端用生命周期；
  /// 两者任一不允许就跳过，恢复时任一先恢复都会补一次（幂等）。
  final PlaybackPowerPolicy? _powerPolicy;

  /// 首次真正出声请求通知权限（测试注入记录器）。
  final Future<void> Function() _requestNotificationPermission;

  late final Future<void> _ready;
  bool _attached = false;

  // 持久化存储最后播放的歌曲信息（用于离线显示）
  String? _lastPlayedImageUrl;
  String? _lastPlayedTrackName;
  String? _lastPlayedArtists;

  // 最近一次确认落盘的值：与展示字段分开，写失败后下一次切歌还能重试，
  // 不会因为「内存已经是新值」而误判成无需写入。
  String? _persistedLastPlayedImageUrl;
  String? _persistedLastPlayedTrackName;
  String? _persistedLastPlayedArtists;

  /// 最后播放信息写入队列：初始化读取与切歌写入按顺序执行，避免初始化
  /// 读到的旧值覆盖刚写入的新值。
  Future<void> _lastPlayedWriteTail = Future<void>.value();

  /// 已处理过的当前曲目（用于去重持久化 / 写库 / 预加载）。
  String? _processedTrackId;

  /// 预取请求代次：同一事件循环内连续切歌只让最后一次微任务真正发起
  /// 预取，避免旧快照在微任务里先占满图片解码并发槽。
  int _preloadRequestId = 0;

  /// 恢复态展示曲目（facade 快照此时没有 current）。
  ///
  /// 预取按「展示中的曲目」工作：live 用快照 current，冷启动恢复态用这份
  /// 会话曲目，二者共用 [_preloadCovers] 与同一组门控。真实播放接管后清空。
  Track? _restoredDisplayTrack;

  /// 本次会话是否已请求过通知权限（首次真正播放时请求）。
  bool _notificationPermissionAsked = false;

  /// 正在补取封面的曲目 key（去重；同曲目只解析一次）。
  String? _artworkResolvingTrackId;

  /// 因无展示面 / 省流而推迟补封面的曲目；恢复可见且允许联网后补一次。
  String? _pendingArtworkTrackId;

  /// 启动加载完成（最后播放信息已读；provider 的 preferencesReady 等待它）。
  Future<void> get ready => _ready;

  String? get lastPlayedImageUrl => _lastPlayedImageUrl;
  String? get lastPlayedTrackName => _lastPlayedTrackName;
  String? get lastPlayedArtists => _lastPlayedArtists;

  /// 挂接到 facade：订阅快照通道，并立即处理一次当前快照
  /// （接线前系统媒体会话可能已恢复曲目）。重复调用是空操作。
  void attach() {
    if (_attached) return;
    _attached = true;
    _facade.snapshot.addListener(_onSnapshot);
    _presence.addListener(_onPresenceChanged);
    _powerPolicy?.changes.addListener(_onPowerPolicyChanged);
    _dataSaver?.changes.addListener(_onDataSaverChanged);
    _onSnapshot();
  }

  /// 拆线（组合根只负责创建；释放与 provider 同生命周期）。
  void dispose() {
    if (!_attached) return;
    _attached = false;
    _facade.snapshot.removeListener(_onSnapshot);
    _presence.removeListener(_onPresenceChanged);
    _powerPolicy?.changes.removeListener(_onPowerPolicyChanged);
    _dataSaver?.changes.removeListener(_onDataSaverChanged);
  }

  void _onDataSaverChanged() {
    if (_dataSaver?.blockNetworkArtwork == true) return;
    _resolvePendingArtwork();
  }

  /// 回到可见：补一次封面预取。
  ///
  /// 托盘隐藏期间界面处于休眠，唤醒后的页面重建发生在下一帧——
  /// [_triggerImagePreload] 依赖 navigator context，因此必须等这一帧建完；
  /// 提前置位 `visible` 时帧可能还是停的，先 `ensureVisualUpdate` 把帧排上。
  void _onPresenceChanged() => _resumeCoverPreload();

  /// 移动端回到前台：与托盘恢复同一套补取路径。
  void _onPowerPolicyChanged() {
    if (_powerPolicy?.canPreloadCovers != true) return;
    _resumeCoverPreload();
  }

  void _resumeCoverPreload() {
    if (!_attached || _presence.isBackgrounded) return;
    if (_powerPolicy?.canPreloadCovers == false) return;
    _resolvePendingArtwork();
    WidgetsBinding.instance.ensureVisualUpdate();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_attached) return;
      _triggerImagePreload();
    });
  }

  /// 冷启动恢复态：把恢复曲目信息作为「最后播放」展示（不落盘）。
  ///
  /// 曲目并未真正起播，只在 UI 空态复用该信息；会话模块装载恢复会话时调用。
  /// 恢复曲目同样是「展示中的封面」：冷启动装载发生在 runApp 之前（没有
  /// Navigator context），等首帧建完立刻按与 live 相同的门控预取，恢复曲目
  /// 不会因为没有真实播放而漏预热。
  void showRestoredTrack(Track track) {
    _restoredDisplayTrack = track;
    _lastPlayedTrackName = track.title;
    _lastPlayedArtists = track.artistLabel;
    _lastPlayedImageUrl = _displayCoverUrlOf(track);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_attached) return;
      _triggerImagePreload();
    });
  }

  /// 曲目切换时：持久化最后播放信息、更新桌面小组件并触发封面预加载。
  void _onSnapshot() {
    final live = _facade.snapshot.value;
    final track = live.current;
    final trackId = track?.id.uri;
    if (trackId == null) {
      _processedTrackId = null;
      _pendingArtworkTrackId = null;
    } else if (trackId != _processedTrackId) {
      _processedTrackId = trackId;
      // 真实播放接管：展示曲目改由 live 快照提供，恢复态兜底不再参与预取。
      _restoredDisplayTrack = null;
      _pendingArtworkTrackId = null;
      _persistLastPlayedTrackInfo(track!);
      unawaited(_updateWidget());
      _triggerImagePreload();
      unawaited(_recordPlayHistory(track));
      if (_coverUrlOf(track) == null) {
        _requestArtworkResolution(track);
      }
    }
    // 首次真正出声时才请求通知权限（用户已经听到歌，权限弹窗有上下文；
    // 媒体通知依赖它才不会在部分 ROM 上被静默丢弃）。
    if (live.isPlaying && !_notificationPermissionAsked) {
      _notificationPermissionAsked = true;
      unawaited(_requestNotificationPermission());
    }
  }

  /// 播放开始时写入播放历史（元数据 + raw 取链参数；不写直链）。
  ///
  /// 失败仅日志：历史持久化不能影响播放主流程。
  Future<void> _recordPlayHistory(Track track) async {
    final repository = _libraryRepository;
    if (repository == null) return;
    try {
      await repository.addHistoryEntry(
        PlayHistoryEntry.fromTrack(
          track,
          playedAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );
    } catch (e) {
      _logger.severe('写入播放历史失败', e);
    }
  }

  /// 读取「最后播放」信息（构造时发起；[ready] 暴露给组合根 / provider）。
  ///
  /// 新键读取失败 / 不存在时回退旧三键（只显示一次），并顺手迁移成单键，
  /// 避免旧数据一直残留导致后续设置写入继续重写几份重复值。
  Future<void> _loadLastPlayedTrackInfo() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString(_lastPlayedTrackKey);
      if (raw != null) {
        try {
          final decoded = jsonDecode(raw);
          if (decoded is Map) {
            _applyLastPlayedJson(decoded);
            _markLastPlayedPersisted();
            _logger.fine(
              '已加载最后播放歌曲信息: $_lastPlayedTrackName - $_lastPlayedArtists',
            );
            return;
          }
        } catch (_) {
          // 新键损坏：继续尝试旧三键，至少恢复一次展示。
        }
      }

      final imageUrl = sp.getString(_legacyLastPlayedImageKey);
      final trackName = sp.getString(_legacyLastPlayedTrackNameKey);
      final artists = sp.getString(_legacyLastPlayedArtistsKey);
      if (imageUrl == null && trackName == null && artists == null) return;
      _lastPlayedImageUrl = imageUrl;
      _lastPlayedTrackName = trackName;
      _lastPlayedArtists = artists;
      if (await _migrateLegacyLastPlayed(sp)) {
        _markLastPlayedPersisted();
      }
      _logger.fine('已加载最后播放歌曲信息: $_lastPlayedTrackName - $_lastPlayedArtists');
    } catch (e) {
      _logger.severe('加载最后播放歌曲信息失败', e);
    }
  }

  void _applyLastPlayedJson(Map<dynamic, dynamic> json) {
    _lastPlayedImageUrl = _stringOf(json['imageUrl']);
    _lastPlayedTrackName = _stringOf(json['trackName']);
    _lastPlayedArtists = _stringOf(json['artists']);
  }

  /// 旧三键 → 单 JSON 键；失败只记日志，下次启动再试。
  Future<bool> _migrateLegacyLastPlayed(SharedPreferences sp) async {
    try {
      final written = await sp.setString(
        _lastPlayedTrackKey,
        _lastPlayedJson(),
      );
      if (!written) {
        _logger.warning('最后播放信息迁移写入被平台拒绝（下次启动重试）');
        return false;
      }
      await sp.remove(_legacyLastPlayedImageKey);
      await sp.remove(_legacyLastPlayedTrackNameKey);
      await sp.remove(_legacyLastPlayedArtistsKey);
      return true;
    } catch (e) {
      _logger.warning('最后播放信息迁移失败（下次启动重试）: $e');
      return false;
    }
  }

  Future<void> _saveLastPlayedTrackInfo({
    String? imageUrl,
    String? trackName,
    String? artists,
  }) {
    final task = _lastPlayedWriteTail.then((_) async {
      // 初始化读取可能还没完成：先让它落定，避免旧值在稍后覆盖这次写入。
      await _ready;
      final nextImageUrl = imageUrl ?? _lastPlayedImageUrl;
      final nextTrackName = trackName ?? _lastPlayedTrackName;
      final nextArtists = artists ?? _lastPlayedArtists;
      if (nextImageUrl == _persistedLastPlayedImageUrl &&
          nextTrackName == _persistedLastPlayedTrackName &&
          nextArtists == _persistedLastPlayedArtists) {
        return;
      }
      _lastPlayedImageUrl = nextImageUrl;
      _lastPlayedTrackName = nextTrackName;
      _lastPlayedArtists = nextArtists;
      // 在 await 前快照：期间即使有恢复态展示更新，也不会把本次要写的值
      // 换掉（写入队列保证一次只有一个写者）。
      final payload = _lastPlayedJson();
      try {
        final sp = await SharedPreferences.getInstance();
        final written = await sp.setString(_lastPlayedTrackKey, payload);
        if (!written) {
          _logger.warning('保存最后播放歌曲信息被平台拒绝');
          return;
        }
        _markLastPlayedPersisted();
        _logger.fine('已保存最后播放歌曲信息: $nextTrackName - $nextArtists');
      } catch (e) {
        _logger.severe('保存最后播放歌曲信息失败', e);
      }
    });
    _lastPlayedWriteTail = task;
    return task;
  }

  String _lastPlayedJson() => jsonEncode({
    'imageUrl': _lastPlayedImageUrl,
    'trackName': _lastPlayedTrackName,
    'artists': _lastPlayedArtists,
  });

  void _markLastPlayedPersisted() {
    _persistedLastPlayedImageUrl = _lastPlayedImageUrl;
    _persistedLastPlayedTrackName = _lastPlayedTrackName;
    _persistedLastPlayedArtists = _lastPlayedArtists;
  }

  void _persistLastPlayedTrackInfo(Track track) {
    final artists = track.artistLabel;
    unawaited(
      _saveLastPlayedTrackInfo(
        // 只持久化原始封面 URL：展示封面可能指向本地自定义 / 默认封面文件，
        // 把 file:// 路径写进 prefs 会在文件被替换 / 清理后留下坏地址。本地
        // 展示由 CustomCoverStore 按曲目键重新解析即可。
        imageUrl: track.artwork?.uri.toString(),
        trackName: track.title,
        artists: artists.isEmpty ? null : artists,
      ),
    );
  }

  /// 触发播放相关图片的智能预加载。
  ///
  /// 使用 ImagePreloadManager 预加载当前曲目、下一首、上一首 / 再上一首，
  /// 以及队列中的封面图片。当前曲目取「正在展示的曲目」：live 快照有 current
  /// 时用它，冷启动恢复态回退到 [showRestoredTrack] 记下的会话曲目。
  /// 省流模式阻止封面网络请求时直接跳过（避免注定失败的下载与日志噪音）；
  /// 窗口在后台（托盘 / 最小化）或移动端不在前台时同样跳过——解码结果没有
  /// 展示面，只白占内存与 CPU，恢复后由 [_resumeCoverPreload] 补一次。
  void _triggerImagePreload() {
    final live = _facade.snapshot.value;
    // 预加载实际播放顺序（shuffle 为洗牌排列剩余），避免随机模式下白下封面。
    _preloadCovers(
      currentTrack: live.current ?? _restoredDisplayTrack,
      nextTrack: live.next,
      previousTrack: live.previous,
      previousOfPreviousTrack: live.previousOfPrevious,
      upcomingTracks: live.upNext,
    );
  }

  /// 封面预取的唯一策略入口：live 邻居与恢复态展示曲目共用同一组门控。
  void _preloadCovers({
    Track? currentTrack,
    Track? nextTrack,
    Track? previousTrack,
    Track? previousOfPreviousTrack,
    List<Track>? upcomingTracks,
  }) {
    final requestId = ++_preloadRequestId;
    if (_presence.isBackgrounded) return;
    if (_powerPolicy?.canPreloadCovers == false) return;
    if (_dataSaver?.blockNetworkArtwork ?? false) return;
    final context = _navigatorKey?.currentContext;
    if (context == null || !context.mounted) return;

    // 异步执行预加载，不阻塞主流程；期间已有更新的快照则丢弃本次。
    Future.microtask(() {
      if (requestId != _preloadRequestId || !context.mounted) return;
      _albumArtPreloader.preloadForPlayback(
        context: context,
        currentTrack: currentTrack,
        nextTrack: nextTrack,
        previousTrack: previousTrack,
        previousOfPreviousTrack: previousOfPreviousTrack,
        upcomingTracks: upcomingTracks,
      );
    });
  }

  /// 当前是否允许联网补取封面：无展示面（后台 / 托盘隐藏）或省流生效时
  /// 不发请求，等恢复可见 / 关闭省流后的下一次起播或恢复补取。
  bool get _canResolveArtwork =>
      !_presence.isBackgrounded &&
      _powerPolicy?.canPreloadCovers != false &&
      !(_dataSaver?.blockNetworkArtwork ?? false);

  void _requestArtworkResolution(Track track) {
    if (!_canResolveArtwork) {
      _pendingArtworkTrackId = track.id.uri;
      return;
    }
    _pendingArtworkTrackId = null;
    unawaited(_resolveMissingArtwork(track));
  }

  void _resolvePendingArtwork() {
    final trackId = _pendingArtworkTrackId;
    if (trackId == null) return;
    final track = _facade.snapshot.value.current;
    if (track == null ||
        track.id.uri != trackId ||
        _coverUrlOf(track) != null) {
      _pendingArtworkTrackId = null;
      return;
    }
    _requestArtworkResolution(track);
  }

  /// 封面补取：曲目无封面时经注入解析器取图并原地回写队列。
  ///
  /// 去重（同一曲目只解析一次）+ 过期守卫（补图回来时已切歌则丢弃）；
  /// 失败仅日志——封面是增强项，不影响播放。
  Future<void> _resolveMissingArtwork(Track track) async {
    final resolver = _artworkResolver;
    if (resolver == null) return;
    final trackId = track.id.uri;
    if (!_canResolveArtwork) {
      _pendingArtworkTrackId = trackId;
      return;
    }
    if (_artworkResolvingTrackId == trackId) return;
    _artworkResolvingTrackId = trackId;
    try {
      final url = await resolver(track);
      if (url == null || url.isEmpty) return;
      final uri = Uri.tryParse(url);
      if (uri == null) return;
      if (_facade.snapshot.value.current?.id.uri != trackId) return;
      await _facade.updateTrackArtwork(trackId, uri);
      unawaited(_updateWidget());
    } catch (e) {
      _logger.warning('封面补取失败: $e');
    } finally {
      if (_artworkResolvingTrackId == trackId) {
        _artworkResolvingTrackId = null;
      }
    }
  }

  /// 当前曲目的封面展示需要重算（自定义 / 默认封面变化）。
  ///
  /// 只刷新展示面（最后播放信息 / 桌面小组件 / 预取），不重写历史 / 会话 /
  /// 统计——那些必须保留原始封面 URL。
  void refreshCoverPresentation() {
    final track = _facade.snapshot.value.current;
    if (track == null) return;
    _persistLastPlayedTrackInfo(track);
    unawaited(_updateWidget());
    _triggerImagePreload();
  }

  /// 更新桌面小组件：从 facade 快照构造平台无关 payload，平台细节交给
  /// [PlaybackWidgetUpdater]（默认实现仅 Android 发通道消息）。
  Future<void> _updateWidget() async {
    final live = _facade.snapshot.value;
    final track = live.current;
    final displayUrl = _displayCoverUrlOf(track);
    // 省流只挡网络封面：自定义 / 默认封面是本地文件，照常交给小组件。
    // 远程地址传空串，MusicWidget 对空串跳过 Glide 加载。
    final blockRemoteArtwork = _dataSaver?.blockNetworkArtwork ?? false;
    final albumArtUrl = blockRemoteArtwork && !_isLocalArtworkUrl(displayUrl)
        ? ''
        : displayUrl ?? '';
    await _widgetUpdater({
      'songName': track?.title ?? '未在播放',
      'artistName': track?.primaryArtistName ?? '',
      'albumArtUrl': albumArtUrl,
      'isPlaying': live.isPlaying,
    });
  }

  static String? _stringOf(Object? value) =>
      value is String && value.isNotEmpty ? value : null;

  /// 封面地址是否指向本地文件（省流模式无需拦截）。
  ///
  /// 协议相对地址（`//host/...`）是网络封面，不能按 Unix 裸路径放行。
  static bool _isLocalArtworkUrl(String? url) {
    if (url == null || url.isEmpty) return false;
    if (url.startsWith('//')) return false;
    final uri = Uri.tryParse(url);
    if (uri != null && (uri.scheme == 'file' || uri.scheme == 'content')) {
      return true;
    }
    return url.startsWith('/') || _windowsPathPattern.hasMatch(url);
  }

  static final RegExp _windowsPathPattern = RegExp(r'^[a-zA-Z]:[\\/]');

  String? _coverUrlOf(Track? track) {
    final covers = _coverResolver;
    if (covers != null) return covers.realOf(track).url;
    return track?.artwork?.uri.toString();
  }

  String? _displayCoverUrlOf(Track? track) {
    final covers = _coverResolver;
    if (covers != null) return covers.displayOf(track).url;
    return _coverUrlOf(track);
  }
}

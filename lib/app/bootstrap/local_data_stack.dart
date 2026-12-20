/// 本地数据栈：省流模式与封面网关 → 歌词服务 → 封面补取 → 下载设置 /
/// 下载服务 / 本地媒体解析 → 音频缓存字节写入器 + 缓存启动维护。
///
/// **为什么歌词服务在这里**：歌词服务（在线取词）与下载服务互为依赖——
/// 下载动作要在线取词（`DownloadService.lyricsResolver` → `LyricsService`），
/// 本地曲目取词要读下载的离线歌词（`LyricsService.trackLyricLoader` →
/// `readDownloadedLyrics`）。把「读离线歌词」收在存储级函数里、并让歌词服务
/// 先于下载服务构建，两个方向都变成普通参数：没有前向引用，也没有跨 builder
/// 回填。
library;

import 'dart:async';

import '../../data/downloads/download_notifications.dart';
import '../../data/download_tasks_repository.dart';
import '../../data/downloads/download_storage.dart';
import '../../data/files/app_data_directory.dart';
import '../../data/files/music_folder_tree_io.dart';
import '../../data/saf/saf_bridge_factory.dart';
import '../../data/saf/saf_music_folder_tree.dart';
import '../../data/downloads/downloads_publisher.dart';
import '../../data/downloads/downloads_repository.dart';
import '../../data/downloads/local_lyrics.dart';
import '../../data/cache_catalog_repository.dart';
import '../../data/local_cache_index_repository.dart';
import '../../data/settings/device_settings.dart';
import '../../data/mapping/track_mapper.dart';
import '../../domain/models/download.dart' show kLocalSourceKey;
import '../../domain/models/track.dart';
import '../../services/artwork/artwork_cache.dart';
import '../../playback/audio_predownloader.dart';
import '../../services/cache_catalog.dart';
import '../../services/cache_service.dart';
import '../../services/cache_storage.dart';
import '../../services/covers/cover_backfill_service.dart';
import '../../services/covers/custom_cover_store.dart';
import '../../services/data_saver_service.dart';
import '../../services/download/download_service.dart';
import '../../services/download/download_settings.dart';
import '../../services/download/missing_file_probe.dart';
import '../../data/local_title_store.dart';
import '../../services/local/local_library_service.dart';
import '../../services/local/local_metadata_service.dart';
import '../../services/local/local_write_gate.dart';
import '../../services/local/music_folder_scanner.dart';
import '../../services/local/music_folder_watcher.dart';
import '../../domain/ports/music_folder_tree.dart';
import '../../services/local/music_folders.dart';
import '../../services/local_cache_index_store.dart';
import '../../services/local_media_lookup.dart';
import '../../services/local_cover_identity_sweep.dart';
import '../../services/lyrics_cache.dart';
import '../../services/lyrics/lyrics_source_registry.dart';
import '../../services/lyrics_service.dart';
import '../../sources/builtin/bili_session.dart';
import '../../sources/builtin/builtin_search.dart';
import 'catalog_stack.dart';
import 'startup_trace.dart';

/// 本地数据栈产物（构造顺序见 [buildLocalDataStack]）。
typedef LocalDataStack = ({
  CacheService cacheService,
  ArtworkCache artworkCache,
  DataSaverService dataSaver,
  DownloadSettings downloadSettings,
  DownloadService downloadService,
  LocalMediaLookup localMediaLookup,
  LocalCoverIdentitySweep localCoverSweep,
  MissingFileProbe missingFileProbe,
  LocalLibraryService localLibrary,
  LocalMetadataService localMetadata,
  LyricsService lyricsService,
  LyricsSourceRegistry lyricsSourceRegistry,
  CoverBackfillService coverBackfill,
  AudioPredownloader audioCacheWriter,
  LocalCacheIndexStore localCacheIndex,
  CustomCoverStore customCovers,
});

/// 装配省流模式、下载链路、歌词服务与音频缓存写入器。
Future<LocalDataStack> buildLocalDataStack({
  required CatalogStack catalog,
}) async {
  final sourceManager = catalog.sourceManager;

  // Windows 升级：先把旧 Roaming 的音频 / 封面 / 歌词缓存移到 LocalAppData。
  // 必须在 LyricsCache / CacheService 解析新路径之前完成；音频缓存可能是
  // 几十 MB 的整首 FLAC，只换路径不迁移会导致重新下载（持续写盘回归）。
  // 非 Windows 是立即返回；失败只记日志，不阻断启动。
  final cacheMigrationWatch = Stopwatch()..start();
  await migrateLegacyCacheDirectories();
  markStartupStep('sub.cacheMigration', cacheMigrationWatch);

  // 歌词缓存的文件后端只在生产组合根显式启用：默认 `LyricsCache()` 保持
  // prefs-only，避免 widget 测试 / 降级平台在 fake async 下等待平台通道与文件
  // Future。`appSupport()` 只登记惰性 resolver，不在这里解析目录，首帧不受影响。
  // 取词服务与缓存页统计必须共享同一实例，否则一边写文件、一边读/清 prefs。
  final lyricsCache = LyricsCache.appSupport();
  // 旧版把每首歌词写成一条 prefs 键；文件后端启用后这些键永远不会再读，
  // 却会随任意偏好变更被整文件重写（Windows 实测约 43 万字节）。启动时
  // 一次性清掉；没有旧键时只是一次 getKeys 扫描。与其它偏好读取并行，
  // 在首次同步状态写入前完成，避免又触发一轮 500KB 写放大。
  final lyricsPrefsWatch = Stopwatch()..start();

  // 省流模式（仅移动数据生效）：必须在解析/播放/封面链路创建前就绪，
  // 供取链回调、封面网关与播放 provider 共享同一实例。
  // 下载设置（设备本地：保存位置 / 文件名格式 / 标签嵌入开关）、歌词旧
  // prefs 清理与自定义封面索引互不依赖：并行读偏好，等待时间取最大值。
  // 自定义封面只读索引（逐文件裁剪放到首帧后）。
  final dataSaverWatch = Stopwatch()..start();
  final dataSaver = DataSaverService();
  final downloadSettings = DownloadSettings();
  // 省流只读偏好、不探测网络：connectivity_plus 的探测与订阅由首帧后的
  // `startMonitoring` 启动（见 post_frame_init.dart）。
  final customCoversWatch = Stopwatch()..start();
  final localCustomCovers = CustomCoverStore();
  await (
    lyricsCache.cleanupLegacyPreferences().whenComplete(
      () => markStartupStep('sub.lyricsPrefsCleanup', lyricsPrefsWatch),
    ),
    (dataSaver.init(monitor: false), downloadSettings.init()).wait.whenComplete(
      () => markStartupStep('sub.dataSaver/downloadSettings', dataSaverWatch),
    ),
    localCustomCovers
        .load(pruneMissing: false)
        .whenComplete(
          () => markStartupStep('sub.customCovers.load', customCoversWatch),
        ),
  ).wait;
  // 缓存门面与封面缓存的唯一实例：组合根构造后显式注入 LyricsService /
  // DownloadService / LocalMediaLookup / AudioPredownloader / 播放链与 UI。
  // 缓存目录走 drift 仓库，不再有进程级单例或运行期回填。
  final cacheCatalog = CacheCatalog(persistence: CacheCatalogRepository());
  final cacheService = CacheService(
    settings: DeviceSettings(),
    storage: createPlatformCacheStorage(),
    lyricsCache: lyricsCache,
    catalog: cacheCatalog,
  );
  // 封面统一咽喉：省流生效时只用本地缓存，不发网络请求
  // （AppNetworkImage / artworkImageProvider / 取色共用同一实例）。
  final artworkCache = ArtworkCache(
    cacheService: cacheService,
    networkImageBlocked: () => dataSaver.blockNetworkArtwork,
  );

  /// 原始偏好音质（省流上限已合入）：下载缺省音质与本地缓存音质候选共用，
  /// 不在调用点提前按曲目可用音质降级。
  String effectivePreferredQuality() =>
      dataSaver.effectiveQuality(sourceManager.preferredQuality);

  // Android 的本地导入是 SAF 文档 URI：存储只把 content:// 路由到应用内
  // Kotlin bridge，下载 / 封面 / 歌词仍走 dart:io。桌面不创建 bridge。
  // Android 上优先 Pigeon channel（issue #85），连接层失败回退旧通道。
  final safBridge = createSafBridge();
  final downloadStorage = createDownloadStorage(
    customRoot: () => downloadSettings.saveDir,
    safBridge: safBridge,
  );
  // `local` 音源的存在性探测与下载存储同一文件系统视图（含 SAF）。
  catalog.localFileProbe.attach(downloadStorage.fileExists);

  // 自定义封面（每曲 + 默认）：设备本地文件 + prefs 索引。启动只读索引 /
  // 剔除丢失文件，不解码图片（索引读取已与上面的偏好读取并行完成；丢失
  // 文件裁剪留给首帧后的 `pruneMissingFiles`）。这里构造本进程唯一实例。
  final customCovers = localCustomCovers;

  // 歌词服务提前创建（见文件头：与下载服务互为依赖的构建顺序）。
  // 曲目原生取词经 SourceManager 统一路由：脚本 lyric action →
  // any-listen → 内置平台原生实现（wy/tx/kg/kw/mg/bili，精确平台 ID）。
  // 歌词来源与内置音源共用同一个传输：缓存 / 重试预算不再分叉；
  // 同一份注册表也供换源页的手动歌词来源使用。
  final lyricsSourceRegistry = LyricsSourceRegistry.forSession(
    BiliSession.shared,
    transport: sourceManager.builtinTransport,
  );
  final lyricsService = LyricsService(
    providers: lyricsSourceRegistry.autoProviders,
    // 与缓存页统计共享同一文件后端实例（组合根构造的唯一 CacheService）。
    cacheService: cacheService,
    lyricsCache: lyricsCache,
    // 本地下载曲目：离线歌词缺失时不回退网络（离线播放全程不触网）。
    networkFallbackAllowed: (track) => track.id.sourceKey != kLocalSourceKey,
    // B 站登录后，缓存里的跨平台歌词不再优先：先试一次曲目原生字幕。
    // 读账号服务的会话，而不是某个进程级单例。
    nativeLyricAvailable: (track) =>
        track.id.sourceKey == 'bili' && catalog.biliAccount.isLoggedIn,
    trackLyricLoader: (track) async {
      // 本地下载曲目：读 downloads/lyrics/ 的离线歌词（不触网）；
      // 无离线歌词返回 null，交给既有歌词源（在线时仍可补全）。
      if (track.id.sourceKey == kLocalSourceKey) {
        return readDownloadedLyrics(downloadStorage, track);
      }
      final result = await sourceManager.fetchLyric(
        sourceTrackFromTrack(track),
      );
      if (result == null || result.lyric.trim().isEmpty) return null;
      return LyricsResult(
        lyric: result.lyric,
        translation: result.tlyric,
        roma: result.rlyric,
        lxlyric: result.lxlyric,
        provider: track.id.sourceKey,
      );
    },
  );

  // 封面补取：本渠道原生取图失败后，按名字搜同渠道 / 其它音乐平台并严格
  // 匹配补图。播放补封面与下载取封面共用同一实例；本地 / 离线由服务内部
  // 跳过跨渠道，播放侧省流由组合根在调用前门控。
  final coverBackfill = CoverBackfillService(
    nativeLoader: (track) =>
        sourceManager.fetchPic(sourceTrackFromTrack(track)),
    searchChannel: (channelKey, keyword) async {
      final page = await BuiltinSearch.searchWithMeta(
        sourceManager.builtinTransport,
        channelKey,
        keyword,
        limit: 10,
      );
      if (page.failure != null) return const [];
      return [for (final track in page.tracks) trackFromSourceTrack(track)];
    },
    isChannelEnabled: (channelKey) =>
        catalog.sourceRegistry.enabledChannelKeys.contains(channelKey),
    // 与手动 / 自动换源共用同一查询规划：B 站曲目的 artists 是 UP 主，
    // 只搜标题。
    keywordOf: (track) => catalog.swapQueryPlanner.keywordFor(track),
  );

  // 本地下载：持久副本 + 离线歌词/封面 + 音频标签嵌入。
  // 存储不可用（无文件系统 / 目录解析失败）时 supported=false，UI 隐藏下载
  // 入口；初始化失败不阻断
  // 启动（init 内部已吞错）。下载时的取词/取图**缓存优先**：歌词与播放页
  // 共用同一个 LyricsService（缓存 → 原生 → 跨平台回退），封面经 ArtworkCache
  // 命中直读、未命中先走本渠道原生、再按名字跨渠道严格兜底；音频命中完整
  // 缓存时直接拷贝，不触网。
  final downloadsRepository = DownloadsRepository();
  // 扫描导入 / 手动导入 / 缺文件探测共用一条串行写队列。
  final localWriteGate = LocalWriteGate();
  final downloadService = DownloadService(
    catalog: catalog.catalogService,
    repository: downloadsRepository,
    storage: downloadStorage,
    cacheService: cacheService,
    artworkCache: artworkCache,
    settings: downloadSettings,
    publisher: createDownloadsPublisher(),
    notifications: createDownloadNotifications(),
    lyricsResolver: (track) => _resolveDownloadLyrics(lyricsService, track),
    artworkResolver: (track) => coverBackfill.fetch(track),
    coverResolver: customCovers.resolution,
    preferredQuality: effectivePreferredQuality,
    writeGate: localWriteGate,
    taskStore: DownloadTasksRepository(),
  );
  // 本地可直接播放副本解析（下载 / 导入记录优先，其次完整音频缓存）：
  // 播放取链与后续本地数据页共用这一唯一实例；只依赖记录 / 就绪回调 /
  // 存储 / 缓存 / 原始偏好音质，不反向依赖 DownloadService。
  final localMediaLookup = LocalMediaLookup(
    records: downloadService.records,
    ensureReady: () => downloadService.ready,
    storage: downloadStorage,
    cacheService: cacheService,
    preferredQuality: effectivePreferredQuality,
  );
  // 缺文件探测：下载记录就绪后空闲批量执行；扫描 / 手动检查共用同一入口。
  final missingFileProbe = MissingFileProbe(
    records: downloadService.records,
    repository: downloadsRepository,
    storage: downloadStorage,
    writeGate: localWriteGate,
  );

  // 本地曲库：音乐文件夹配置 + 扫描 + 监听 + 缺文件检查（首帧后 idle 启动）。
  final musicFolders = MusicFoldersStore();
  final MusicFolderTree folderTree = safBridge == null
      ? IoMusicFolderTree()
      : SafMusicFolderTree(safBridge);
  late final LocalLibraryService localLibrary;
  localLibrary = LocalLibraryService(
    folders: musicFolders,
    scanner: MusicFolderScanner(target: downloadService, tree: folderTree),
    probe: missingFileProbe,
    watcher: MusicFolderWatcher(
      onTrigger: (paths) => localLibrary.scanEventPaths(paths),
    ),
  );

  // 标题编辑：标签文件 + 一处数据库事务（会话 gate 在播放栈建好后接线）。
  final localMetadata = LocalMetadataService(
    storage: downloadStorage,
    store: LocalTitleStore(),
    records: downloadService.records,
  );

  // 身份迁移第三阶段：封面索引键清扫（失败下一次启动重试，不阻断启动）。
  final localCoverSweep = LocalCoverIdentitySweep(
    covers: customCovers,
    downloads: downloadsRepository,
  );

  // 下载记录的稳定身份 → 当前路径：本地音源经这个窄端口解析，重定位 / 扫描
  // 只改一条记录即可，音源不依赖下载服务。记录未加载时返回 null，音源回退
  // payload 里的路径。
  catalog.localPathResolver.attach((track) async {
    final record = downloadService.records.recordForTrack(track);
    final path = record?.filePath;
    return path == null || path.isEmpty ? null : path;
  });

  // 下载记录 / `.part` 清扫后移到首帧之后：存储根解析、全量记录读取与目录
  // 扫描都不参与首帧内容。服务先构造好交给 Provider 树，`post_frame_init`
  // 调 `init()`；依赖记录的方法经 `ready` 自行等待就绪。
  //
  // 设备本地缓存索引：只由「缓存真正写完」的事件写入；播放历史清空 /
  // 删除 / 同步墓碑都不会碰它。首帧后 init + 一次旧缓存确认对账。
  final localCacheIndex = LocalCacheIndexStore(
    persistence: LocalCacheIndexRepository(),
    catalog: cacheCatalog,
  );

  // 音频缓存字节写入器：两处复用同一实例——
  // 1) 下一首字节预取（`NextTrackPreloader`，起播后预热下一首）；
  // 2) 当前曲目后台缓存（`PlayingTrackCacheWriter`，桌面等播放侧不写缓存的
  //    平台由它补齐缓存，重播经 `LocalMediaLookup` 命中 file://）。
  // 省流实际生效（移动数据 + 已开启）时两边都跳过，只预热直链。
  final audioCacheWriter = CacheAudioPredownloader(
    cacheService: cacheService,
    allowed: () => !dataSaver.active,
    // 两条桌面路径都经同一个预下载器：任务成功后确认最终文件存在，
    // 再上报缓存索引（失败 / 取消 / 半成品不写）。
    onCompleted: (track) => unawaited(localCacheIndex.recordCompleted(track)),
  );

  return (
    cacheService: cacheService,
    artworkCache: artworkCache,
    dataSaver: dataSaver,
    downloadSettings: downloadSettings,
    downloadService: downloadService,
    localMediaLookup: localMediaLookup,
    localCoverSweep: localCoverSweep,
    missingFileProbe: missingFileProbe,
    localLibrary: localLibrary,
    localMetadata: localMetadata,
    lyricsService: lyricsService,
    lyricsSourceRegistry: lyricsSourceRegistry,
    coverBackfill: coverBackfill,
    audioCacheWriter: audioCacheWriter,
    localCacheIndex: localCacheIndex,
    customCovers: customCovers,
  );
}

/// 下载时的取词：与播放页共享同一个 `LyricsService` 实例（缓存优先）。
Future<DownloadLyrics?> _resolveDownloadLyrics(
  LyricsService lyricsService,
  Track track,
) async {
  final result = await lyricsService.getLyrics(
    track.title,
    track.artists
        .map((artist) => artist.name)
        .where((name) => name.isNotEmpty)
        .join(', '),
    track.id.uri,
    track: track,
  );
  if (result == null || result.lyric.trim().isEmpty) return null;
  return DownloadLyrics(lyric: result.lyric, translation: result.translation);
}

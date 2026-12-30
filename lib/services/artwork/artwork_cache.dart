import 'dart:async';
import 'dart:typed_data';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:file/file.dart' show File;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/painting.dart' show PaintingBinding;
import 'package:flutter/widgets.dart' show ImageProvider, VoidCallback;
// flutter_cache_manager 是 cached_network_image 的传递依赖；封面缓存门面
// 需要直接使用其 CacheManager/Config/ImageCacheManager。
// ignore: depend_on_referenced_packages
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:logging/logging.dart';

import '../covers/local_image_provider.dart';
import '../cache_service.dart';
import 'artwork_cache_fs.dart';

/// 缓存相对路径归一化：`p.relative` 在 Windows 返回 `\`，而
/// flutter_cache_manager 的 `relativePath` 可能写 `/`；比较前两边统一成 `/`。
String _normalizeRelativePath(String path) => path.replaceAll('\\', '/');

/// 封面缓存管理器：统一请求头（修 CDN 403）+ 共享持久 CacheManager。
///
/// - **403 修复**：网易云等平台 CDN 对 Dart 默认 UA 返回 403；统一附带
///   浏览器 UA 与平台 Referer（126.net → music.163.com 等）；
/// - **持久缓存**：CacheManager 使用应用支持目录下的 `artwork_cache`
///   （`PersistentArtworkFileSystem`），stalePeriod / 容量在创建时从
///   [CacheService] 策略读取；
/// - **策略即时生效**：封面淘汰统一由 [CacheService.enforceArtworkPolicy]
///   的 sweep 执行（manager 的 repo 内部淘汰查询已置空，避免创建时固化
///   的配置与运行期策略打架）；启动与策略变更立即 sweep，纯缓存命中不再
///   扫描目录，仅新增写入累计达到阈值或距上次 sweep 满 24 小时才再 sweep；
/// - **无持久目录时**：目录解析失败（权限 / 平台异常）回退
///   flutter_cache_manager 默认的临时目录 FileSystem（`IOFileSystem`）。
class ArtworkCache {
  ArtworkCache({
    required this._cacheService,
    this._managerOverride,
    CacheInfoRepository? repoOverride,
    this.networkImageBlocked,
    DateTime Function()? clock,
  }) : _repoOverride = repoOverride,
       _clock = clock ?? DateTime.now {
    _repo = repoOverride;
    _cacheService.addPolicyListener(_onPolicyChanged);
    _cacheService.addClearListener(_onPartitionCleared);
  }

  /// 省流模式网关（composition root 注入）：返回 true 时封面只用本地缓存，
  /// 不发起任何网络请求。null / false 表示不限制（默认行为不变）。
  bool Function()? networkImageBlocked;

  /// CacheManager 的 cacheKey（同时是数据库名 / 目录名标识）。
  static const String cacheKey = 'molia_artwork_cache';

  /// 网络动图的短帧下限（cached_network_image 4.1 起支持）。
  ///
  /// GIF / WebP / APNG 里时长 ≤10ms 的帧按浏览器口径拉到 100ms；更长的帧
  /// 保持编码器时长，静态图不受影响。这类「零延迟」帧按原值播放等于以
  /// 100fps 解码整张封面，纯属浪费电。所有网络图片入口（含 ImageCache
  /// 淘汰键）必须共用同一值，否则同一个 URL 会生成不同的 provider 键。
  static const Duration animatedFrameFloor = Duration(milliseconds: 100);

  /// 浏览器 UA：CDN 防盗链校验通过（实测 Dart 默认 UA 会 403）。
  static const String browserUserAgent =
      'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36';

  /// 累计新增写入达到该数量触发一次 sweep（纯缓存命中不累计）。
  static const int sweepWriteThreshold = 32;

  /// 距上次 sweep 超过该间隔后，下一次使用触发的兜底 sweep。
  static const Duration sweepMaxInterval = Duration(hours: 24);

  final CacheService _cacheService;
  final CacheManager? _managerOverride;
  final CacheInfoRepository? _repoOverride;
  final DateTime Function() _clock;
  final Logger _logger = Logger('molia.artwork_cache');

  /// 真实 repo（索引）：sweep / clear 直接删文件后用它清理失效条目。
  CacheInfoRepository? _repo;

  Future<CacheManager>? _managerFuture;
  Future<CacheManager?>? _managerOrNullFuture;
  CacheManager? _resolvedManager;
  DateTime _lastSweep = DateTime.fromMillisecondsSinceEpoch(0);
  int _writesSinceSweep = 0;
  Future<void>? _sweepInFlight;

  /// 等待 manager 解析与启动 sweep 完成（测试 / 诊断入口）。
  ///
  /// 启动 sweep 是 fire-and-forget：正常启动不为它阻塞首帧。测试刚写入封面
  /// 就读取元数据时，必须先等这轮 sweep 落定，否则 sweep 可能在写入与读取
  /// 之间把文件清掉，造成偶发 null。
  Future<void> get ready async {
    await manager;
    final sweep = _sweepInFlight;
    if (sweep != null) await sweep;
  }

  /// 共享 CacheManager（测试可注入 [managerOverride] 走内存实现）。
  Future<CacheManager> get manager {
    final override = _managerOverride;
    if (override != null) return Future.value(override);
    return _managerFuture ??= _createManager().then((manager) {
      _resolvedManager = manager;
      return manager;
    });
  }

  /// 已解析完成的共享 CacheManager；未解析时返回 null。
  ///
  /// 供共享元素飞行副本这类「必须在首帧同步拿到 provider」的场景使用：
  /// 命中 Flutter ImageCache 时图片同步出帧，不经过 FutureBuilder 占位。
  CacheManager? get managerSync => _managerOverride ?? _resolvedManager;

  /// 与 [manager] 相同，但构造失败时返回 null（调用方回退默认实现）。
  ///
  /// **Future 必须缓存**：`AppNetworkImage` 把它交给 `FutureBuilder`，而
  /// FutureBuilder 在 future 身份变化时会回到 waiting 并渲染占位——若每次
  /// build 都新建 Future，封面会在每次重建（如切歌动画逐帧重建）闪深色占位。
  Future<CacheManager?> managerOrNull() =>
      _managerOrNullFuture ??= _resolveManagerOrNull();

  Future<CacheManager?> _resolveManagerOrNull() async {
    try {
      return await manager;
    } catch (e) {
      _logger.warning('封面 CacheManager 不可用: $e');
      return null;
    }
  }

  Future<CacheManager> _createManager() async {
    final maxObjects = await _cacheService.artworkMaxObjects();
    final staleDays = await _cacheService.artworkStaleDays();
    String? directoryPath;
    try {
      directoryPath = await _cacheService.artworkCacheDirPath();
    } catch (_) {
      // 平台通道不可用（测试）→ 使用默认实现。
    }
    final repo = _repoOverride ?? createArtworkRepository(cacheKey);
    _repo = repo;
    final config = Config(
      cacheKey,
      stalePeriod: Duration(
        days: staleDays > 0 ? staleDays : CacheService.defaultArtworkStaleDays,
      ),
      maxNrOfCacheObjects: maxObjects > 0
          ? maxObjects
          : CacheService.defaultArtworkMaxObjects,
      // 内部淘汰查询置空：封面淘汰统一由 CacheService 的 sweep 按运行期
      // 策略执行（manager 配置在创建时固化，策略变更后两者会互相打架）。
      repo: _PolicyNeutralRepository(repo),
      fileSystem: createArtworkFileSystem(cacheKey, directoryPath),
    );
    final manager = ArtworkCacheManager(
      config,
      onUsed: _maybeSweep,
      onWritten: _onCacheWritten,
      networkBlocked: () => networkImageBlocked?.call() ?? false,
    );
    // 启动（首次取 manager）时按当前策略 sweep 一次。
    unawaited(_sweepNow());
    return manager;
  }

  /// 统一图片请求头：浏览器 UA + 平台 Referer。
  ///
  /// 按 URL 记忆化：列表滚动 / 重建时每张封面每次构建都会取一次
  /// （`Uri.tryParse` + Map 分配），热点路径上不值得重复做。
  static final Map<String, Map<String, String>> _headersCache = {};
  static const int _headersCacheMax = 128;

  static Map<String, String> headersFor(String url) {
    final cached = _headersCache[url];
    if (cached != null) return cached;
    final headers = <String, String>{'User-Agent': browserUserAgent};
    final referer = refererFor(url);
    if (referer != null) headers['Referer'] = referer;
    if (_headersCache.length >= _headersCacheMax) {
      _headersCache.remove(_headersCache.keys.first);
    }
    _headersCache[url] = headers;
    return headers;
  }

  /// 按封面 URL 主机名映射平台 Referer；未知平台返回 null。
  static String? refererFor(String url) {
    final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
    if (host.isEmpty) return null;
    if (host.contains('126.net') || host.contains('163.com')) {
      return 'https://music.163.com/';
    }
    if (host.contains('qq.com')) return 'https://y.qq.com/';
    if (host.contains('kugou.com')) return 'https://www.kugou.com/';
    if (host.contains('kuwo.cn')) return 'https://www.kuwo.cn/';
    if (host.contains('migu.cn') || host.contains('1073.cn')) {
      return 'https://music.migu.cn/';
    }
    // B 站封面 CDN 同样校验 Referer（hdslb 图片 / biliimg 用户头像）。
    if (host.contains('hdslb.com') || host.contains('biliimg.com')) {
      return 'https://www.bilibili.com/';
    }
    return null;
  }

  /// 统一 ImageProvider（带 headers + 共享 cacheManager）。
  ///
  /// `file://` 地址（本地下载封面）返回 [FileImage]，供封面取色复用；
  /// 其余走 CachedNetworkImageProvider（省流网关语义不变）。
  Future<ImageProvider> imageProvider(
    String url, {
    int? maxWidth,
    int? maxHeight,
  }) async {
    final local = localFileImageProvider(url);
    if (local != null) return local;
    return CachedNetworkImageProvider(
      url,
      headers: headersFor(url),
      cacheManager: await managerOrNull(),
      maxWidth: maxWidth,
      maxHeight: maxHeight,
      minFrameDuration: animatedFrameFloor,
    );
  }

  /// 立即按当前策略 sweep 一次（策略变更 / 启动 / 定期触发）。
  ///
  /// 显式入口无条件对齐索引：即使本次 sweep 没删文件，也要清掉索引里
  /// 「文件已缺失」的条目（用户可能刚在系统 / 其它进程里清过缓存）。
  Future<void> enforcePolicyNow() => _sweepNow(forcePrune: true);

  /// 删除单张封面的持久缓存（文件 + 索引条目）与 Flutter 内存缓存条目。
  ///
  /// 返回是否命中缓存；未缓存（或平台不可用）返回 false，不算错误。
  ///
  /// 文件直删 + `removeFile`（清索引条目）+ `_pruneMissingEntries` 兜底：
  /// `removeFile` 依赖索引里的自增 id，注入的内存 repo（测试）没有 id，
  /// 直删文件 + 索引对齐才能保证两条路径结果一致。
  ///
  /// 内存缓存只清 keepAlive 条目（`includeLive: false`）：正在显示的封面
  /// 不在此处 dispose（图还在屏幕上画着）；`CachedNetworkImageProvider`
  /// 的相等性含缩放尺寸，缩略图变体等 LRU 自然淘汰。
  Future<bool> remove(String url) async {
    if (url.isEmpty) return false;
    var removed = false;
    try {
      final manager = await managerOrNull();
      if (manager != null) {
        final cached = await manager.getFileFromCache(url);
        if (cached != null) {
          try {
            if (await cached.file.exists()) {
              await cached.file.delete();
              removed = true;
            }
          } catch (e) {
            _logger.warning('封面缓存文件删除失败: $e');
          }
          await manager.removeFile(url);
          await _pruneMissingEntries();
        }
      }
    } catch (e) {
      _logger.warning('封面缓存删除失败: $e');
    }
    try {
      PaintingBinding.instance.imageCache.evict(
        CachedNetworkImageProvider(url, minFrameDuration: animatedFrameFloor),
        includeLive: false,
      );
    } catch (e) {
      _logger.fine('封面内存缓存清理失败: $e');
    }
    return removed;
  }

  /// 单张封面的持久缓存占用（命中时为文件字节数，未命中为 zero）。
  Future<CacheUsage> usageOf(String url) async {
    if (url.isEmpty) return CacheUsage.zero;
    try {
      final manager = await managerOrNull();
      if (manager == null) return CacheUsage.zero;
      final cached = await manager.getFileFromCache(url);
      if (cached == null) return CacheUsage.zero;
      final length = await cached.file.length();
      return CacheUsage(bytes: length, count: 1);
    } catch (e) {
      _logger.fine('封面缓存统计失败: $e');
      return CacheUsage.zero;
    }
  }

  /// 读取单张封面的持久缓存字节；未缓存 / 平台不可用返回 null。
  ///
  /// 下载链路「封面走缓存」的读取口：命中即直接落盘到下载目录，不触网。
  Future<Uint8List?> bytesOf(String url) async {
    if (url.isEmpty) return null;
    try {
      final manager = await managerOrNull();
      if (manager == null) return null;
      final cached = await manager.getFileFromCache(url);
      if (cached == null) return null;
      if (!await cached.file.exists()) return null;
      return await cached.file.readAsBytes();
    } catch (e) {
      _logger.fine('封面缓存读取失败: $e');
      return null;
    }
  }

  /// 已缓存封面文件的元数据；未命中 / 文件不存在返回 null。
  ///
  /// 供封面取色 seed 缓存判断「同一 URL 的缓存文件内容是否变了」：只
  /// `stat()` 取大小与修改时间，不读图片字节——取色 seed 只需要内容身份，
  /// 每次启动 / 每次命中都读一遍图片字节会把封面缓存变成额外 IO 热点。
  Future<({int sizeBytes, int modifiedMs})?> cachedFileInfo(String url) async {
    if (url.isEmpty) return null;
    try {
      final manager = await managerOrNull();
      if (manager == null) return null;
      final cached = await manager.getFileFromCache(url);
      if (cached == null) return null;
      // 索引可能领先于磁盘：文件被 sweep / 外部进程删掉时按未命中处理。
      if (!await cached.file.exists()) return null;
      final stat = await cached.file.stat();
      return (
        sizeBytes: stat.size,
        modifiedMs: stat.modified.millisecondsSinceEpoch,
      );
    } catch (e) {
      // manager 未就绪 / stat 失败：调用方回退到「没有缓存」的路径。
      _logger.fine('封面缓存元数据读取失败: $e');
      return null;
    }
  }

  /// 取得封面的本地文件路径（系统媒体会话封面用）。
  ///
  /// 先查持久缓存；未命中时用统一请求头（浏览器 UA + 平台 Referer）下载，
  /// 修复网易云等 CDN 对 Dart / WinRT 默认 UA 的 403。**省流网关在这里同样
  /// 生效**：`networkImageBlocked` 为 true 时只读本地缓存、绝不触网——
  /// `getSingleFile` 走 `CacheManager.downloadFile`，绕过了
  /// [ArtworkCacheManager.getFileStream] 的拦截，必须在此显式判断。
  ///
  /// 失败 / 平台不可用返回 null（调用方回退远程 URL 或空封面），不影响播放。
  Future<String?> cachedFilePath(String url) async {
    if (url.isEmpty) return null;
    try {
      final manager = await managerOrNull();
      if (manager == null) return null;
      final cached = await manager.getFileFromCache(url);
      if (cached != null && await cached.file.exists()) {
        return cached.file.path;
      }
      if (networkImageBlocked?.call() ?? false) return null;
      final downloaded = await manager.getSingleFile(
        url,
        headers: headersFor(url),
      );
      if (!await downloaded.exists()) return null;
      return downloaded.path;
    } catch (e) {
      // 省流拦截 / 网络失败 / 404 都按「没有本地封面」处理。
      _logger.fine('系统媒体会话封面本地化失败: $e');
      return null;
    }
  }

  /// 把已取得的封面字节写入持久缓存（下载取图后回填，后续命中缓存）。
  Future<void> putBytes(String url, Uint8List bytes) async {
    if (url.isEmpty || bytes.isEmpty) return;
    try {
      final manager = await managerOrNull();
      if (manager == null) return;
      await manager.putFile(url, bytes);
      _cacheService.notifyCacheChanged();
    } catch (e) {
      _logger.warning('封面缓存写入失败: $e');
    }
  }

  void _onPolicyChanged(CachePartition partition) {
    if (partition != CachePartition.artwork) return;
    unawaited(_handleArtworkPolicyChanged());
  }

  /// 分区被 UI 清理后同步索引（CacheStorage 直接删文件，不经过 manager）。
  void _onPartitionCleared(CachePartition partition) {
    if (partition != CachePartition.artwork) return;
    unawaited(_pruneMissingEntries());
  }

  Future<void> _handleArtworkPolicyChanged() async {
    // 淘汰统一由 sweep 按最新策略执行；manager 的 repo 已禁用内部淘汰，
    // 因此无需重建（避免同 key DB 双写竞态）。
    await _sweepNow();
  }

  /// 图片使用后的兜底 sweep：仅当距上次 sweep 已满 [sweepMaxInterval]。
  ///
  /// 纯缓存命中不扫描目录；新增写入由 [_onCacheWritten] 按数量触发。
  void _maybeSweep() {
    if (_clock().difference(_lastSweep) < sweepMaxInterval) return;
    unawaited(_sweepNow());
  }

  /// 新增封面写入（网络下载 / `putBytes`）累计到阈值后 sweep 一次。
  void _onCacheWritten() {
    _writesSinceSweep++;
    if (_writesSinceSweep < sweepWriteThreshold) return;
    unawaited(_sweepNow());
  }

  /// 执行一次 sweep。
  ///
  /// sweep 正常扫描时会带回存活文件集合，直接据此对齐索引（一次目录扫描
  /// 替代对索引逐条 `exists()`）；外部（系统 / 其它进程）删掉的文件也在
  /// 这里一并修复，不再依赖「本次删了文件」。
  ///
  /// 仅当扫描不完整（目录不可用 / 读取失败）时：[forcePrune] 的显式入口
  /// 退回逐条探测兜底；自动触发（启动 / 节流 / 策略变更）跳过，避免把
  /// 「没扫到」误判成「全部缺失」清空索引。分区被 UI 清理走
  /// [_onPartitionCleared]。
  Future<void> _sweepNow({bool forcePrune = false}) {
    final inFlight = _sweepInFlight;
    if (inFlight != null) return inFlight;
    final future = _runSweep(forcePrune: forcePrune);
    _sweepInFlight = future;
    return future.whenComplete(() {
      if (identical(_sweepInFlight, future)) _sweepInFlight = null;
      // sweep 进行期间累计的新增写入可能已再次达到阈值：补跑一轮。
      if (_writesSinceSweep >= sweepWriteThreshold) {
        unawaited(_sweepNow());
      }
    });
  }

  Future<void> _runSweep({required bool forcePrune}) async {
    final writesAtStart = _writesSinceSweep;
    _lastSweep = _clock();
    try {
      final result = await _cacheService.enforceArtworkPolicy();
      final surviving = result.remainingRelativePaths;
      if (surviving != null) {
        // sweep 直接删文件（不经过 manager）：同步清理索引中的失效条目，
        // 否则命中会返回指向缺失文件的 FileInfo（封面失败且不再回源）。
        await _pruneMissingEntries(surviving: surviving);
      } else if (forcePrune) {
        await _pruneMissingEntries();
      }
    } finally {
      // 只冲抵本轮开始时已累计的写入，保留扫描期间新增的计数。
      _writesSinceSweep -= writesAtStart;
    }
  }

  /// 清理索引中「文件已不存在」的条目（sweep / clear 之后的索引修复）。
  ///
  /// [surviving] 为 sweep 扫描到的存活文件相对路径：
  /// - 集合内的条目直接视为存在，不做任何文件探测；
  /// - 集合外的条目再 `exists()` 复核一次——扫描快照之后 manager 可能刚下载
  ///   并写入新索引，其文件不在快照里，直接按缺失删除会误伤；
  /// - null 时逐条 `exists()`，供显式入口 / 分区清理这类没有扫描结果的路径。
  Future<void> _pruneMissingEntries({Set<String>? surviving}) async {
    final repo = _repo;
    if (repo == null) return;
    final manager = await managerOrNull();
    if (manager == null) return;
    try {
      final objects = await repo.getAllObjects();
      if (objects.isEmpty) return;
      final survivingPaths = surviving == null
          ? null
          : {for (final path in surviving) _normalizeRelativePath(path)};
      final missing = <int>[];
      for (final object in objects) {
        if (object.id == null) continue;
        final relativePath = _normalizeRelativePath(object.relativePath);
        final bool found;
        if (survivingPaths != null && survivingPaths.contains(relativePath)) {
          found = true;
        } else {
          // 快照外条目（可能是扫描后才写入的）逐条复核：确实不存在才删索引。
          final file = await manager.config.fileSystem.createFile(
            object.relativePath,
          );
          found = await file.exists();
        }
        if (!found) missing.add(object.id!);
      }
      if (missing.isEmpty) return;
      final deleted = await repo.deleteAll(missing);
      _logger.info('封面缓存索引清理 $deleted 个失效条目');
    } catch (e) {
      _logger.warning('封面缓存索引清理失败: $e');
    }
  }
}

/// 封面 ImageProvider 入口：由调用方注入组合根构造的唯一 [ArtworkCache]。
///
/// 统一携带浏览器 UA + 平台 Referer 与共享持久 CacheManager。
Future<ImageProvider> artworkImageProvider(
  String url, {
  required ArtworkCache cache,
  int? maxWidth,
  int? maxHeight,
}) => cache.imageProvider(url, maxWidth: maxWidth, maxHeight: maxHeight);

/// 省流模式拦截封面网络请求时抛出的错误：由 `CachedNetworkImage` 的
/// errorWidget 回退为占位图标（本地无缓存时的预期路径）。
class ArtworkNetworkBlockedException implements Exception {
  const ArtworkNetworkBlockedException(this.url);

  final String url;

  @override
  String toString() => 'ArtworkNetworkBlockedException: $url';
}

/// 带「使用 / 写入回调」的 CacheManager：支持磁盘缩放（ImageCacheManager
/// mixin），文件流结束通知 [ArtworkCache] 做兜底 sweep，新下载 / 写入累计
/// 新增封面数用于阈值触发。
///
/// [networkBlocked] 为省流网关：返回 true 时只读本地缓存，未命中直接
/// 抛 [ArtworkNetworkBlockedException]，不做任何网络请求（含后台刷新）。
class ArtworkCacheManager extends CacheManager with ImageCacheManager {
  ArtworkCacheManager(
    super.config, {
    required this._onUsed,
    this._onWritten = _noop,
    bool Function()? networkBlocked,
  }) : _networkBlocked = networkBlocked ?? (() => false);

  static void _noop() {}

  final VoidCallback _onUsed;
  final VoidCallback _onWritten;
  final bool Function() _networkBlocked;

  /// 新下载并落盘（非 304 复用）的响应才计为一次新增写入。
  static bool _isNewDownload(FileResponse response) =>
      response is FileInfo &&
      response.source == FileSource.Online &&
      (response.statusCode == 200 || response.statusCode == 202);

  @override
  Stream<FileResponse> getFileStream(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
  }) {
    if (_networkBlocked()) {
      return _cachedOnlyStream(url, key);
    }
    return super
        .getFileStream(
          url,
          key: key,
          headers: headers,
          withProgress: withProgress,
        )
        .transform(
          StreamTransformer<FileResponse, FileResponse>.fromHandlers(
            handleData: (response, sink) {
              if (_isNewDownload(response)) _onWritten();
              sink.add(response);
            },
            handleDone: (sink) {
              _onUsed();
              sink.close();
            },
          ),
        );
  }

  @override
  Future<FileInfo> downloadFile(
    String url, {
    String? key,
    Map<String, String>? authHeaders,
    bool force = false,
  }) async {
    final info = await super.downloadFile(
      url,
      key: key,
      authHeaders: authHeaders,
      force: force,
    );
    if (_isNewDownload(info)) _onWritten();
    return info;
  }

  @override
  Future<File> putFile(
    String url,
    Uint8List fileBytes, {
    String? key,
    String? eTag,
    Duration maxAge = const Duration(days: 30),
    String fileExtension = 'file',
  }) async {
    final file = await super.putFile(
      url,
      fileBytes,
      key: key,
      eTag: eTag,
      maxAge: maxAge,
      fileExtension: fileExtension,
    );
    _onWritten();
    return file;
  }

  /// 仅本地缓存：命中（含内存缓存，不校验新鲜度、不触发后台刷新）时返回
  /// 缓存文件；未命中抛出 [ArtworkNetworkBlockedException]。
  Stream<FileResponse> _cachedOnlyStream(String url, String? key) async* {
    final cached = await getFileFromCache(key ?? url);
    if (cached == null) {
      throw ArtworkNetworkBlockedException(url);
    }
    yield cached;
  }
}

/// 元数据代理：读写全部委托真实 repo，但把「超容量 / 过期」查询置空。
///
/// flutter_cache_manager 的 CacheStore 会按创建时固化的 `maxNrOfCacheObjects`
/// / `stalePeriod` 自行删除文件；封面淘汰改由 [CacheService.enforceArtworkPolicy]
/// 的 sweep 按运行期策略统一执行，因此这里禁用其内部淘汰，避免双重淘汰与
/// 策略变更后的过度删除。
///
/// 测试入口：按生产装配包装真实仓库，验证「只 touch 不写」策略。
@visibleForTesting
CacheInfoRepository wrapArtworkRepository(CacheInfoRepository repo) =>
    _PolicyNeutralRepository(repo);

class _PolicyNeutralRepository implements CacheInfoRepository {
  _PolicyNeutralRepository(this._inner);

  final CacheInfoRepository _inner;

  /// 底层仓库的打开结果（成功 / 失败都共享同一个 Future）。
  ///
  /// `CacheStore` 构造时才开始 `repo.open()`，而启动 sweep 是 fire-and-forget：
  /// sweep 可能在 open 完成前直接查 `getAllObjects()`。Android 的 SQLite 仓库
  /// 在 open 前 `db` 还是 null，直接查会抛「Null check operator used on a
  /// null value」。所有委托入口先等这份 Future，避免把「尚未打开」当成
  /// 「索引为空 / 损坏」。
  Future<bool>? _opened;

  @override
  Future<bool> open() => _opened ??= _inner.open();

  Future<void> _ensureOpen() async {
    await open();
  }

  /// 命中缓存时 flutter_cache_manager 会立刻用「只改了 touched」的对象回调
  /// 这里；JSON 元数据仓库每次写都要重写整个文件。内容字段没变就跳过写入，
  /// 直接返回旧对象——封面淘汰按文件 mtime，不依赖 touched。
  @override
  Future<dynamic> updateOrInsert(CacheObject cacheObject) async {
    await _ensureOpen();
    final existing = await _inner.get(cacheObject.key);
    if (existing != null && _sameContent(existing, cacheObject)) {
      return existing;
    }
    return _inner.updateOrInsert(cacheObject);
  }

  static bool _sameContent(CacheObject a, CacheObject b) =>
      a.url == b.url &&
      a.key == b.key &&
      a.relativePath == b.relativePath &&
      a.validTill == b.validTill &&
      a.eTag == b.eTag &&
      a.length == b.length &&
      a.id == b.id;

  @override
  Future<CacheObject> insert(
    CacheObject cacheObject, {
    bool setTouchedToNow = true,
  }) async {
    await _ensureOpen();
    return _inner.insert(cacheObject, setTouchedToNow: setTouchedToNow);
  }

  @override
  Future<CacheObject?> get(String key) async {
    await _ensureOpen();
    return _inner.get(key);
  }

  @override
  Future<int> delete(int id) async {
    await _ensureOpen();
    return _inner.delete(id);
  }

  @override
  Future<int> deleteAll(Iterable<int> ids) async {
    await _ensureOpen();
    return _inner.deleteAll(ids);
  }

  @override
  Future<int> update(
    CacheObject cacheObject, {
    bool setTouchedToNow = true,
  }) async {
    await _ensureOpen();
    return _inner.update(cacheObject, setTouchedToNow: setTouchedToNow);
  }

  @override
  Future<List<CacheObject>> getAllObjects() async {
    await _ensureOpen();
    return _inner.getAllObjects();
  }

  @override
  Future<List<CacheObject>> getObjectsOverCapacity(int capacity) async =>
      const [];

  @override
  Future<List<CacheObject>> getOldObjects(Duration maxAge) async => const [];

  @override
  Future<bool> close() async {
    await _ensureOpen();
    return _inner.close();
  }

  @override
  Future<bool> exists() async {
    await _ensureOpen();
    return _inner.exists();
  }

  @override
  Future<void> deleteDataFile() async {
    await _ensureOpen();
    await _inner.deleteDataFile();
  }
}

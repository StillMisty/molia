import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:logging/logging.dart';
import 'package:material_color_utilities/material_color_utilities.dart';
import 'package:material_ui/material_ui.dart';

import '../domain/models/track.dart';
import 'artwork/artwork_cache.dart';
import '../playback/playback_power_policy.dart';
import '../theme/scheme_builder.dart';
import 'covers/local_image_provider.dart';
import 'app_presence.dart';
import 'artwork_palette_seed_store.dart';
import 'covers/cover_image_identity.dart';
import 'covers/cover_resolution.dart';

/// 单张图像的取色结果：种子色 + 双亮度方案（一次提取，多处复用）。
class ArtworkPalette {
  const ArtworkPalette({
    required this.seed,
    required this.light,
    required this.dark,
  });

  /// 统一派生入口：[seed] 经 `buildColorScheme` 生成双亮度方案。
  factory ArtworkPalette.fromSeed(Color seed) => ArtworkPalette(
    seed: seed,
    light: buildColorScheme(seed, Brightness.light),
    dark: buildColorScheme(seed, Brightness.dark),
  );

  /// 图像（封面 / 系统壁纸）提取出的种子色。
  final Color seed;

  /// 浅色方案。
  final ColorScheme light;

  /// 深色方案。
  final ColorScheme dark;

  ColorScheme schemeFor(Brightness brightness) =>
      brightness == Brightness.dark ? dark : light;
}

/// 图像取色服务：像素 → 种子色 → 双亮度 ColorScheme，带 LRU 缓存。
///
/// 统一取色口径：全局主题「跟随封面 / 系统壁纸」、桌面歌词「跟随封面」、
/// 海报「跟随封面」全部查本服务，禁止任何模块自行提取像素。
///
/// - 封面走共享封面缓存（`artworkImageProvider`）：与封面显示同一份磁盘缓存
///   与请求头，不二次下载；解码统一缩到采样边长（100px），不把原图留在
///   Flutter 图片缓存里（显示面会按自己的有界尺寸单独解码）；
/// - 系统壁纸走 [loadLocalFile]（读盘字节 → 同一缩略解码路径，不解码全图）；
/// - 省流模式（`ArtworkCache` 网关只读本地缓存）下未命中会抛错：这里吞掉
///   并返回 null，调用方保持现色（不回退、不闪变）；
/// - 同 URL / 同路径并发请求合并为一次提取；LRU 上限 8 条；
/// - 传入 [ArtworkPaletteSeedStore] 时，内存 LRU 按封面内容身份
///   （`CoverImageIdentity`）索引，并持久化「内容身份 → seed」：命中 seed
///   时不读字节、不解码、不跑量化；未启用时保持原有的 URL / path 索引；
/// - 启动预解析 [loadCached] 只吃本地已有封面（不触网），由组合根在
///   `runApp` 前调用，让首帧直接是封面色。
class ArtworkPaletteService {
  // 参数名保持公开的 seedStore，字段名按约定私有；不能用 initializing formal
  // （那会把命名参数变成私有的 `_seedStore`）。
  ArtworkPaletteService({
    this._maxCacheEntries = 8,
    ArtworkCache? artworkCache,
    Future<ImageProvider> Function(String url)? providerFor,
    Future<Uint8List?> Function(String url)? cachedBytesFor,
    this._localFileBytesFor = _localFileBytesFromDisk,
    ArtworkPaletteSeedStore? seedStore,
    Future<CoverImageIdentity?> Function(String url)? identityFor,
    @visibleForTesting
    Future<int?> Function(Uint8List bytes, int width, int height)?
    quantizeInBackground,
  }) : _seedStore = seedStore, // ignore: prefer_initializing_formals
       _providerFor =
           providerFor ??
           ((url) {
             final cache = artworkCache;
             if (cache != null) return cache.imageProvider(url);
             final local = localFileImageProvider(url);
             if (local != null) return Future<ImageProvider>.value(local);
             return Future<ImageProvider>.value(
               NetworkImage(url, headers: ArtworkCache.headersFor(url)),
             );
           }),
       _cachedBytesFor =
           cachedBytesFor ?? ((url) async => artworkCache?.bytesOf(url)),
       _identityFor =
           identityFor ??
           ((url) => CoverImageIdentity.resolve(url, cache: artworkCache)),
       _quantizeInBackground = quantizeInBackground ?? _quantizeInIsolate;

  static const int _quantizeColorCount = 128;

  /// 像素采样目标边长：取色只需色调，100x100 足够且快。
  static const int _sampleTargetSize = 100;

  /// 默认本地文件读取（系统壁纸：路径 → 字节；不存在 / 不可读返回 null）。
  static Future<Uint8List?> _localFileBytesFromDisk(String path) async {
    final file = File(path);
    if (!await file.exists()) return null;
    return file.readAsBytes();
  }

  /// 后台 isolate 回传 seed；闭包只捕获字节与尺寸，不捕获服务 / 日志对象。
  static Future<int?> _quantizeInIsolate(
    Uint8List bytes,
    int width,
    int height,
  ) {
    return Isolate.run(
      () => _quantizeSeedFromRgba(
        bytes,
        width,
        height,
        _sampleTargetSize,
        _quantizeColorCount,
      ),
      debugName: 'molia-artwork-palette',
    );
  }

  final int _maxCacheEntries;

  /// 封面取图入口（默认共享封面缓存；测试注入纯色图）。
  final Future<ImageProvider> Function(String url) _providerFor;

  /// 本地缓存字节读取入口（启动预解析用；测试注入固定字节）。
  final Future<Uint8List?> Function(String url) _cachedBytesFor;

  /// 本地文件字节读取入口（系统壁纸用；测试注入固定字节）。
  final Future<Uint8List?> Function(String path) _localFileBytesFor;

  /// 封面 seed 的设备本地持久缓存；null = 不启用（只按 URL 索引，现有测试
  /// 也不需要触碰平台）。
  final ArtworkPaletteSeedStore? _seedStore;

  /// 封面内容身份解析（默认只读本地文件元数据，不读图片字节）。
  final Future<CoverImageIdentity?> Function(String url) _identityFor;

  /// 像素量化入口；默认在后台 isolate 执行，测试注入失败以覆盖主线程降级。
  final Future<int?> Function(Uint8List bytes, int width, int height)
  _quantizeInBackground;

  final LinkedHashMap<String, ArtworkPalette> _cache =
      LinkedHashMap<String, ArtworkPalette>();
  final Map<String, Future<ArtworkPalette?>> _inFlight = {};
  final Logger _logger = Logger('molia.artwork_palette_service');

  int get cacheSize => _cache.length;

  /// 读取（或提取）封面方案；失败返回 null（调用方保持现色）。
  ///
  /// 启用 seed 缓存时按封面内容身份索引；否则保持原有 URL 索引。
  Future<ArtworkPalette?> load(String url) =>
      _resolveCover(url, cachedOnly: false);

  /// 本地图像文件取色（桌面系统壁纸）：读盘 → 缩略解码 → seed。
  ///
  /// 与封面共用同一 LRU / 并发合并：同一路径（浅 / 深壁纸常为同一文件）
  /// 第二次请求命中缓存，只读一次盘、只解码一次；读取 / 解码失败返回 null
  /// （调用方回退系统强调色）。
  ///
  /// 壁纸不读 / 不写 seed：用户明确要求启动路径不省壁纸开销，按 path LRU
  /// 复用即可。
  Future<ArtworkPalette?> loadLocalFile(String path) =>
      _resolve(path, () => _extractLocalFile(path));

  /// 启动预解析：只吃本地已有封面（seed / 磁盘缓存 / 本地文件），未命中立即
  /// 返回 null，不发任何网络请求。
  ///
  /// 供组合根在 `runApp` 前调用：命中时首帧直接是封面色，不再先出基础配色
  /// （莫奈）再渐变；未命中/失败不等待网络，回退稳态链路
  /// （[ArtworkThemeSync] 在封面就绪后照常过渡）。
  Future<ArtworkPalette?> loadCached(String url) =>
      _resolveCover(url, cachedOnly: true);

  /// 曲目取色：只接受解析器的真实封面（默认封面是占位，永不参与取色）。
  ///
  /// 返回 null 表示没有可取色的真实封面（调用方回退基础配色 / 保持现色）。
  Future<ArtworkPalette?> loadTrack(
    Track? track, {
    required CoverResolver covers,
  }) {
    final url = covers.realOf(track).url;
    if (url == null) return Future<ArtworkPalette?>.value(null);
    return load(url);
  }

  /// 启动预解析的曲目版本：同样只吃真实封面（见 [loadTrack]）。
  Future<ArtworkPalette?> loadCachedTrack(
    Track? track, {
    required CoverResolver covers,
  }) {
    final url = covers.realOf(track).url;
    if (url == null) return Future<ArtworkPalette?>.value(null);
    return loadCached(url);
  }

  /// 封面读取的统一入口：先解析内容身份，再按身份 key 查 LRU / 合并并发，
  /// 最后才决定读 seed、本地缓存字节还是取图。
  ///
  /// 没启用 seed 缓存时完全走 URL 索引路径（不查文件元数据），避免测试
  /// 和不需要持久化的调用方触碰平台。
  Future<ArtworkPalette?> _resolveCover(
    String url, {
    required bool cachedOnly,
  }) async {
    final seedStore = _seedStore;
    if (seedStore == null) {
      return cachedOnly
          ? _resolve(url, () => _loadCachedFromBytes(url))
          : _resolve(url, () => _extract(url));
    }
    final identity = await _identityOf(url);
    final key = _coverCacheKey(url, identity);
    return _resolve(key, () async {
      // LRU 未命中时，无论启动预解析还是稳态 load，都先读持久 seed：内容
      // 身份不变就没有必要重新解码 / 量化。
      final seed = identity == null
          ? null
          : await seedStore.read(identity.cacheKey);
      if (seed != null) {
        // 命中：只派生双亮度方案，不读字节、不解码、不跑量化。
        return _store(key, ArtworkPalette.fromSeed(Color(seed)));
      }
      if (!cachedOnly) {
        final palette = await _extract(url, cacheKey: key);
        if (palette == null) return null;
        if (identity != null) {
          _writeSeed(identity, palette);
        } else {
          // 取图前文件还没落地（例如刚下载完尚未 stat 到）：取图成功后缓存
          // 通常已就位，再查一次身份补写 seed；失败就算了，不重试。
          unawaited(_writeSeedAfterLateIdentity(url, palette));
        }
        return palette;
      }
      final palette = await _loadCachedFromBytes(url, cacheKey: key);
      if (palette != null) _writeSeed(identity, palette);
      return palette;
    });
  }

  /// 启动预解析的本地路径：`file://` 直接取图，其余读封面缓存字节。
  Future<ArtworkPalette?> _loadCachedFromBytes(
    String url, {
    String? cacheKey,
  }) async {
    // 本地下载封面（`file://`）本身就是本地文件：走统一取图路径。
    if (localFileImageProvider(url) != null) {
      return _extract(url, cacheKey: cacheKey);
    }
    final bytes = await _cachedBytesFor(url);
    if (bytes == null || bytes.isEmpty) return null;
    return _extractFromBytes(cacheKey ?? url, bytes);
  }

  /// 解析内容身份；解析失败按「没有身份」继续原链路，不影响取色。
  Future<CoverImageIdentity?> _identityOf(String url) async {
    try {
      return await _identityFor(url);
    } catch (e) {
      _logger.warning('封面内容身份解析失败（不写 seed）: $e');
      return null;
    }
  }

  /// 内存 LRU / 并发合并键：身份可用时按内容，否则退回 URL。
  String _coverCacheKey(String url, CoverImageIdentity? identity) =>
      identity?.cacheKey ?? 'url:$url';

  /// 派生缓存写入不阻塞首帧 / 切歌；写失败由 store 自己记日志吞掉。
  ///
  /// 生产路径走防抖：连续切歌时多个封面合并成一次整文件写入（prefs 每次
  /// 写入都会重写整个文件），对取色结果没有实时性要求。
  void _writeSeed(CoverImageIdentity? identity, ArtworkPalette palette) {
    final seedStore = _seedStore;
    if (seedStore == null || identity == null) return;
    unawaited(
      seedStore.write(
        identity.cacheKey,
        palette.seed.toARGB32(),
        immediate: false,
      ),
    );
  }

  /// 把防抖中的 seed 写入落盘（退后台 / 托盘 / 最小化前由组合根调用）。
  ///
  /// seed 是派生缓存，丢了只会让下次启动多取一次色；这里仍尽量在窗口不可见
  /// 时落盘，避免用户连续切歌后立刻退出丢掉整批记录。
  Future<void> flushSeedCache() => _seedStore?.flush() ?? Future<void>.value();

  /// 起始身份为 null 时的补写：取图完成后本地文件通常已可 stat。
  Future<void> _writeSeedAfterLateIdentity(
    String url,
    ArtworkPalette palette,
  ) async {
    _writeSeed(await _identityOf(url), palette);
  }

  /// LRU 命中 / 并发合并：同一 key 的进行中提取只做一次。
  Future<ArtworkPalette?> _resolve(
    String key,
    Future<ArtworkPalette?> Function() extract,
  ) {
    final cached = _cache.remove(key);
    if (cached != null) {
      _cache[key] = cached; // 触碰 LRU 顺序
      return Future.value(cached);
    }
    final pending = _inFlight[key];
    if (pending != null) return pending;
    // 注意：whenComplete 的回调必须返回 void——返回 `_inFlight.remove(key)`
    // 会把「清理用的派生 future」指回自身，形成自引用死锁。
    final future = extract();
    _inFlight[key] = future;
    unawaited(
      future.whenComplete(() {
        _inFlight.remove(key);
      }),
    );
    return future;
  }

  Future<ArtworkPalette?> _extract(String url, {String? cacheKey}) async {
    // `file://` 封面（下载 / 自定义）可能已被删除：先看文件是否还在。
    // 直接交给 FileImage 会在取图流里抛 PathNotFoundException，再被记成
    // 「封面取色失败」告警；这种失效引用是预期路径（删下载 / 清缓存），
    // 不是异常。
    if (localFileImageProvider(url) != null && !await _localFileExists(url)) {
      _logger.fine('封面文件不存在（视为无封面）: $url');
      return null;
    }
    try {
      final imageProvider = await _providerFor(url);
      // 取色只需要 100px 的色调信息：把显示路径的原图解码降到采样尺寸。
      // 不缩放时一张 2000×2000 封面会在图片缓存里留 15MB，而取色结果只有
      // 几百字节；独立的小缓存键（约 40KB）也不会挤掉正在显示的封面。
      final sampleProvider = ResizeImage.resizeIfNeeded(
        _sampleTargetSize,
        null,
        imageProvider,
      );
      final image = await _extractRgba(sampleProvider);
      if (image == null) return null;
      return await _paletteFromRgba(cacheKey ?? url, image);
    } on PathNotFoundException {
      // 检查后到取图前文件被删（下载清理 / 外部进程）：保持现色即可。
      _logger.fine('封面文件在取色时消失（保持现色）: $url');
      return null;
    } catch (e) {
      // 省流未命中（ArtworkNetworkBlockedException）/ 网络失败 / 解码失败：
      // 保持现色，不打断主题与歌词显示。
      _logger.warning('封面取色失败（保持现色）: $e');
      return null;
    }
  }

  /// 本地 `file://` 文件是否存在；URI 异常按不存在处理。
  static Future<bool> _localFileExists(String url) async {
    try {
      return await File.fromUri(Uri.parse(url)).exists();
    } catch (_) {
      return false;
    }
  }

  /// 本地字节 → 方案（封面缓存预解析 / 系统壁纸共用：不取图、不触网）。
  Future<ArtworkPalette?> _extractFromBytes(
    String cacheKey,
    Uint8List bytes,
  ) async {
    try {
      final image = await _decodeSampledImage(bytes);
      if (image == null) return null;
      return await _paletteFromRgba(cacheKey, image);
    } catch (e) {
      // 缓存文件 / 壁纸文件损坏、解码失败：返回 null，调用方回退稳态链路。
      _logger.warning('图像取色失败（保持现色）: $e');
      return null;
    }
  }

  /// 本地字节按采样边长缩略解码，复制 RGBA 后立即释放帧与 codec。
  static Future<_SampledImage?> _decodeSampledImage(Uint8List bytes) async {
    // 取色只需色调：按采样边长缩略解码，避免整图解码开销。
    final codec = await ui.instantiateImageCodec(
      bytes,
      targetWidth: _sampleTargetSize,
    );
    try {
      final frame = await codec.getNextFrame();
      try {
        return await _copyRgba(frame.image);
      } finally {
        // 字节已复制，后续量化读取独立字节，不再需要解码后的帧图像。
        frame.image.dispose();
      }
    } finally {
      // codec 只负责解码，帧图像已独立持有，用完即释放。
      codec.dispose();
    }
  }

  /// 本地文件路径 → 字节 → 方案（系统壁纸取色；与封面共用缩略解码）。
  Future<ArtworkPalette?> _extractLocalFile(String path) async {
    try {
      final bytes = await _localFileBytesFor(path);
      if (bytes == null || bytes.isEmpty) return null;
      return await _extractFromBytes(path, bytes);
    } catch (e) {
      // 数据源读取失败（权限 / 文件消失）：返回 null，调用方回退强调色。
      _logger.warning('本地图像读取失败（保持现色）: $e');
      return null;
    }
  }

  /// RGBA 像素 → 后台采样 / 量化 / 打分 → 方案，并写入 LRU。
  Future<ArtworkPalette?> _paletteFromRgba(
    String cacheKey,
    _SampledImage image,
  ) async {
    final seed = await _quantizeSeed(image.rgba, image.width, image.height);
    if (seed == null) return null;
    return _store(cacheKey, ArtworkPalette.fromSeed(Color(seed)));
  }

  /// 后台量化；isolate 不可用时退回主线程同一纯函数，优先保证取色结果。
  Future<int?> _quantizeSeed(Uint8List bytes, int width, int height) async {
    try {
      return await _quantizeInBackground(bytes, width, height);
    } catch (e) {
      _logger.warning('后台取色量化失败，改在主线程重试: $e');
      return _quantizeSeedFromRgba(
        bytes,
        width,
        height,
        _sampleTargetSize,
        _quantizeColorCount,
      );
    }
  }

  /// 写入 LRU（超出上限淘汰最早条目）。
  ArtworkPalette _store(String cacheKey, ArtworkPalette palette) {
    _cache[cacheKey] = palette;
    if (_cache.length > _maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
    return palette;
  }

  /// 取图 → 复制 RGBA 字节。
  ///
  /// [ImageStreamListener] 收到的是图片流克隆给监听方的 [ImageInfo]（各自
  /// 持有一个 image 句柄）：像素必须在句柄释放前复制完，所以复制在回调内启动，
  /// 复制结束立即 dispose；后续采样 / 量化读取独立字节，不再依赖 image。
  /// 先移除监听再异步读图则可能读到已被图片流 / 缓存释放的图（use-after-dispose）。
  Future<_SampledImage?> _extractRgba(ImageProvider imageProvider) {
    final completer = Completer<_SampledImage?>();
    final stream = imageProvider.resolve(ImageConfiguration.empty);

    var listenerRemoved = false;
    late final ImageStreamListener listener;
    void removeListenerOnce() {
      if (listenerRemoved) return;
      listenerRemoved = true;
      stream.removeListener(listener);
    }

    listener = ImageStreamListener(
      (ImageInfo info, bool _) {
        removeListenerOnce();
        unawaited(() async {
          try {
            final image = await _copyRgba(info.image);
            if (!completer.isCompleted) completer.complete(image);
          } catch (error, stackTrace) {
            if (!completer.isCompleted) {
              completer.completeError(error, stackTrace);
            }
          } finally {
            // ImageInfo 的所有权归监听方：复制完成必须释放，否则 image
            // 句柄泄漏，整张封面无法回收。
            info.dispose();
          }
        }());
      },
      onError: (Object exception, StackTrace? stackTrace) {
        removeListenerOnce();
        if (!completer.isCompleted) {
          completer.completeError(exception, stackTrace);
        }
      },
    );
    stream.addListener(listener);

    return completer.future;
  }

  /// 复制解码后的 RGBA 字节；图像释放后字节仍独立有效。
  static Future<_SampledImage?> _copyRgba(ui.Image image) async {
    final width = image.width;
    final height = image.height;
    final byteData = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (byteData == null) return null;
    final rgba = Uint8List.fromList(
      byteData.buffer.asUint8List(
        byteData.offsetInBytes,
        byteData.lengthInBytes,
      ),
    );
    return _SampledImage(rgba, width, height);
  }
}

/// 解码图像的 RGBA 字节副本与尺寸。
class _SampledImage {
  const _SampledImage(this.rgba, this.width, this.height);

  final Uint8List rgba;
  final int width;
  final int height;
}

/// 采样 + 量化 + 打分；纯 CPU，供后台 isolate 与主线程降级共用。
///
/// 返回 ARGB seed；无有效像素 / 无可选色返回 null。
Future<int?> _quantizeSeedFromRgba(
  Uint8List bytes,
  int width,
  int height,
  int sampleTargetSize,
  int quantizeColorCount,
) async {
  final stepX = (width / sampleTargetSize).ceil().clamp(1, width);
  final stepY = (height / sampleTargetSize).ceil().clamp(1, height);

  final pixels = <int>[];
  for (var y = 0; y < height; y += stepY) {
    for (var x = 0; x < width; x += stepX) {
      final index = (y * width + x) * 4;
      if (index + 3 >= bytes.length) continue;
      final a = bytes[index + 3];
      if (a < 128) continue;
      final r = bytes[index];
      final g = bytes[index + 1];
      final b = bytes[index + 2];
      pixels.add((a << 24) | (r << 16) | (g << 8) | b);
    }
  }
  if (pixels.isEmpty) return null;
  final quantized = await QuantizerCelebi().quantize(
    pixels,
    quantizeColorCount,
  );
  final ranked = Score.score(quantized.colorToCount);
  return ranked.isEmpty ? null : ranked.first;
}

/// 播放曲目 → 封面取色的接线：稳态延迟 + 过期丢弃 + 无封面回退。
///
/// 由 composition root 挂到 `PlaybackProvider` 上，因此任何页面/后台切歌都
/// 走同一条取色链路。
///
/// - 有封面：等待 [settleDelay]（连读切歌只取最后一首）后提取；提取失败
///   保持现色；
/// - 无封面：通知 [onCleared] 回退基础配色（与「有封面才覆盖」语义一致）；
/// - 结果过期（期间又切歌）直接丢弃；
/// - 没有展示面（桌面托盘隐藏 / 移动端退后台且没有桌面歌词）时只记 URL
///   不取色——取色要解码封面，后台没有任何消费面；恢复后补一次
///   （LRU 命中时等于零成本）。
class ArtworkThemeSync {
  ArtworkThemeSync({
    required this._load,
    required this._onPalette,
    required this._onCleared,
    this._settleDelay = const Duration(milliseconds: 500),
    AppPresence? presence,
    PlaybackPowerPolicy? mobilePowerPolicy,
    bool Function()? shouldLoad,
  }) : _presence = presence ?? AppPresence.instance,
       _powerPolicy = mobilePowerPolicy,
       // ignore: prefer_initializing_formals
       _shouldLoad = shouldLoad {
    _presence.addListener(_onSurfaceChanged);
    _powerPolicy?.changes.addListener(_onSurfaceChanged);
  }

  final Future<ArtworkPalette?> Function(String url) _load;
  final void Function(ArtworkPalette palette) _onPalette;
  final void Function() _onCleared;
  final Duration _settleDelay;
  final AppPresence _presence;

  /// 移动端前后台 / 桌面歌词策略：后台只有悬浮窗可能跟随封面配色时取色。
  final PlaybackPowerPolicy? _powerPolicy;

  /// 是否存在消费封面配色的展示面（主题跟随封面 / 桌面歌词跟随封面）；
  /// null = 始终消费。
  final bool Function()? _shouldLoad;

  String? _currentUrl;

  /// 最近一次成功取色并下发的 URL：后台期只记 URL 不取色，恢复时用它去重
  /// （同一 URL 不重复提取、不重复下发）。
  String? _appliedUrl;

  Timer? _timer;
  bool _disposed = false;

  /// 当前是否存在任何消费封面色板的面。
  ///
  /// 桌面看窗口存在态；移动端窗口态恒可见，改看生命周期——退后台后只有
  /// 桌面歌词悬浮窗仍需要「跟随封面」的颜色，通知锁屏不消费主题色。
  bool get _surfaceAvailable {
    if (_presence.isBackgrounded) return false;
    final policy = _powerPolicy;
    return policy == null || policy.canExtractArtworkPalette;
  }

  bool get _needsPalette => _shouldLoad?.call() ?? true;

  /// 播放快照里的当前封面地址变化时调用（null/空串 = 当前曲目无封面）。
  void onArtworkChanged(String? url) {
    if (_disposed) return;
    final normalized = url == null || url.isEmpty ? null : url;
    if (normalized == _currentUrl) return;
    _currentUrl = normalized;
    _timer?.cancel();
    _timer = null;
    if (normalized == null) {
      _appliedUrl = null;
      _onCleared();
      return;
    }
    if (!_needsPalette) {
      // 没有消费面：清掉上一首的色板与本曲应用标记，等消费面出现后按
      // 当前封面重新取色，避免继续用旧曲目的颜色。
      _appliedUrl = null;
      _onCleared();
      return;
    }
    if (!_surfaceAvailable) return;
    _timer = Timer(_settleDelay, () => _request(normalized));
  }

  /// 消费面变化（开关 / 桌面歌词取色方案）：有需求则补取当前封面，
  /// 失去需求则取消尚未触发的延迟取色。
  void reevaluate() {
    if (_disposed) return;
    if (!_needsPalette) {
      _timer?.cancel();
      _timer = null;
      return;
    }
    final url = _currentUrl;
    if (url == null || !_surfaceAvailable || url == _appliedUrl) return;
    _timer?.cancel();
    _timer = null;
    _timer = Timer(_settleDelay, () => _request(url));
  }

  /// 展示面恢复：对当前封面补一次取色（最后一次切歌可能发生在后台期）。
  void _onSurfaceChanged() {
    if (_disposed || !_surfaceAvailable || !_needsPalette) return;
    final url = _currentUrl;
    if (url == null || url == _appliedUrl) return;
    _timer?.cancel();
    _timer = null;
    unawaited(_request(url));
  }

  Future<void> _request(String url) async {
    final palette = await _load(url);
    if (_disposed || _currentUrl != url || palette == null) return;
    _appliedUrl = url;
    _onPalette(palette);
  }

  void dispose() {
    _disposed = true;
    _presence.removeListener(_onSurfaceChanged);
    _powerPolicy?.changes.removeListener(_onSurfaceChanged);
    _timer?.cancel();
    _timer = null;
  }
}

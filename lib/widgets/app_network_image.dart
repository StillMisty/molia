import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
// flutter_cache_manager 是 cached_network_image 的传递依赖；图片组件需要
// 直接引用 CacheManager 类型。
// ignore: depend_on_referenced_packages
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../providers/app_providers.dart';
import '../services/artwork/artwork_cache.dart';
import '../theme/motion_policy.dart';
import '../services/covers/local_image_provider.dart';
import 'molia_mark.dart';
import 'scheduled_image.dart';

/// 统一网络图片组件：封面/头像等所有远端图片都走这里。
///
/// - 请求头统一走 [ArtworkCache.headersFor]（浏览器 UA + 平台 Referer，
///   修复网易云 CDN 对 Dart UA 的 403）；
/// - 缓存统一走 [ArtworkCache] 的共享持久 CacheManager（封面分区策略）；
/// - `file://` 地址（本地下载封面）直接走 [FileImage]，不经过网络缓存；
/// - 占位 / 失败默认回退到 Molia 标志，调用方可覆盖；
/// - [borderRadius] 非空时内部做圆角裁剪（避免各处重复 ClipRRect）。
class AppNetworkImage extends ConsumerWidget {
  const AppNetworkImage({
    super.key,
    required this.url,
    this.width,
    this.height,
    this.fit = BoxFit.cover,
    this.borderRadius,
    this.memCacheWidth,
    this.memCacheHeight,
    this.placeholder,
    this.errorWidget,
    this.fallbackUrl,
    this.fallbackIconSize,
    this.fallbackColor,
    this.artworkCache,
    this.onError,
  });

  /// 图片地址；null / 空串直接显示回退图标（不触网）。
  final String? url;

  final double? width;
  final double? height;
  final BoxFit fit;
  final BorderRadius? borderRadius;
  final int? memCacheWidth;
  final int? memCacheHeight;

  /// 加载中占位（默认半透明 surfaceContainerHighest 色块）。
  final Widget? placeholder;

  /// 加载失败回退（默认 Molia 标志）。
  final Widget? errorWidget;

  /// 主图缺失 / 加载失败时先尝试的回退图（如全局默认封面）。
  ///
  /// 只有主图不可用才展示；回退图自身失败仍回退 [errorWidget] / Molia
  /// 标志，且不会再递归尝试 [fallbackUrl]。
  final String? fallbackUrl;

  final double? fallbackIconSize;
  final Color? fallbackColor;

  /// 测试可注入自定义 ArtworkCache；缺省从 `artworkCacheProvider` 取组合根
  /// 构造的唯一实例。
  final ArtworkCache? artworkCache;

  /// 加载失败回调（错误对象原样传出）；在帧后触发，调用方可在其中重建图片。
  final void Function(Object error)? onError;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final imageUrl = url;
    final fallback = fallbackUrl;
    final radius = borderRadius;
    final ArtworkCache cache = artworkCache ?? ref.read(artworkCacheProvider);
    Widget wrap(Widget child) =>
        radius == null ? child : ClipRRect(borderRadius: radius, child: child);

    // 主图缺失：先显示回退图（全局默认封面），没有回退图才用 Molia 标志。
    if (imageUrl == null || imageUrl.isEmpty) {
      if (fallback != null && fallback.isNotEmpty) {
        return wrap(
          _buildFor(context, fallback, isFallback: true, cache: cache),
        );
      }
      return wrap(_fallback(context));
    }

    return wrap(_buildFor(context, imageUrl, isFallback: false, cache: cache));
  }

  Widget _buildFor(
    BuildContext context,
    String imageUrl, {
    required bool isFallback,
    required ArtworkCache cache,
  }) {
    // 本地文件（下载封面 / 自定义封面）：FileImage 直读，不经过网络缓存与
    // 省流网关。
    final localProvider = localFileImageProvider(imageUrl);
    if (localProvider != null) {
      final bounds = _decodeBounds(context);
      return ScheduledImage(
        // 动图不能套 ResizeImage：重编码后的解码路径可能只保留首帧。
        // 静态图仍按目标尺寸解码（FileImage 自身不认 memCacheWidth，
        // 1k 封面按原图解码会占数 MB）。
        provider: _isAnimatedLocalImage(imageUrl)
            ? localProvider
            : ResizeImage.resizeIfNeeded(
                bounds.width,
                bounds.height,
                localProvider,
              ),
        width: width,
        height: height,
        fit: fit,
        errorBuilder: (_, error, _) {
          if (!isFallback) _notifyError(error);
          return _errorFallback(context, isFallback: isFallback, cache: cache);
        },
      );
    }

    // 启动后 manager 已解析（常态）：直接构建，命中 ImageCache 时同步出帧。
    // 不能无条件走 FutureBuilder——它在 future 身份变化时会回到 waiting 渲染
    // 占位；切歌动画会逐帧重建封面，导致整个动画期间显示深色占位（「切歌黑图」）。
    final manager = cache.managerSync;
    if (manager != null) {
      return _buildImage(
        context,
        imageUrl,
        manager,
        isFallback: isFallback,
        cache: cache,
      );
    }
    return FutureBuilder<CacheManager?>(
      // future 由 ArtworkCache 缓存、身份稳定，仅启动早期处于 waiting。
      future: cache.managerOrNull(),
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return placeholder ?? _placeholder(context);
        }
        return _buildImage(
          context,
          imageUrl,
          snapshot.data,
          isFallback: isFallback,
          cache: cache,
        );
      },
    );
  }

  Widget _buildImage(
    BuildContext context,
    String imageUrl,
    CacheManager? manager, {
    required bool isFallback,
    required ArtworkCache cache,
  }) {
    final bounds = _decodeBounds(context);
    final provider = CachedNetworkImageProvider(
      imageUrl,
      headers: ArtworkCache.headersFor(imageUrl),
      cacheManager: manager,
      // 动图网络封面（GIF / WebP / APNG）短帧下限：与图像提供方共用
      // 同一口径，避免 ≤10ms 的「零延迟」帧按 100fps 解码。
      minFrameDuration: ArtworkCache.animatedFrameFloor,
    );
    return ScheduledImage(
      provider: ResizeImage.resizeIfNeeded(
        bounds.width,
        bounds.height,
        provider,
      ),
      width: width,
      height: height,
      fit: fit,
      // 默认 fadeIn 500ms / fadeOut 1000ms（占位层要在图片上方淡出近 1s），
      // 切歌时整块封面会「糊」很久；收到 M3E effects 档：图片快速淡入、
      // 占位层短促让位。减弱动效时两个方向都硬切。
      fadeInDuration: effectDurationOf(context, M3EMotion.short4),
      fadeInCurve: M3EMotion.emphasizedDecelerate,
      fadeOutDuration: effectDurationOf(context, M3EMotion.short2),
      fadeOutCurve: M3EMotion.emphasizedAccelerate,
      placeholder: placeholder ?? _placeholder(context),
      errorBuilder: (_, error, _) {
        if (!isFallback) _notifyError(error);
        return _errorFallback(context, isFallback: isFallback, cache: cache);
      },
    );
  }

  /// 本地封面是否为动图：扩展名来自 `CustomCoverStore` 落盘时的真实字节，
  /// 这里只认它写入的两个后缀；其它未知后缀按静态图处理。
  static bool _isAnimatedLocalImage(String url) {
    final lower = url.toLowerCase();
    return lower.endsWith('.gif') || lower.endsWith('.webp');
  }

  /// 解码边界：**只给一个轴**，另一个轴由原图比例决定。
  ///
  /// `ResizeImage` / `CachedNetworkImage` 的 `memCacheWidth` 与
  /// `memCacheHeight` 同时给出时会被当成精确目标尺寸（`instantiateImageCodec`
  /// 双轴不保比例），方形容器里的 16:9 封面会被压扁。显式双轴也只保留较大
  /// 的一轴；都没给时按容器长边 × DPR 兜底，避免列表按原图解码。
  ({int? width, int? height}) _decodeBounds(BuildContext context) {
    final explicitWidth = memCacheWidth;
    final explicitHeight = memCacheHeight;
    if (explicitWidth != null && explicitHeight != null) {
      return explicitWidth >= explicitHeight
          ? (width: explicitWidth, height: null)
          : (width: null, height: explicitHeight);
    }
    if (explicitWidth != null) return (width: explicitWidth, height: null);
    if (explicitHeight != null) return (width: null, height: explicitHeight);

    // 只依赖 DPR 这一个 aspect：整份 MediaQueryData 会把键盘 viewInsets
    // 等逐帧变化也变成这里 rebuild 的依赖。
    final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0;
    final boxWidth = (width != null && width!.isFinite && width! > 0)
        ? width!
        : 0.0;
    final boxHeight = (height != null && height!.isFinite && height! > 0)
        ? height!
        : 0.0;
    if (boxWidth <= 0 && boxHeight <= 0) {
      return (width: null, height: null);
    }
    if (boxWidth >= boxHeight) {
      return (width: (boxWidth * dpr).round(), height: null);
    }
    return (width: null, height: (boxHeight * dpr).round());
  }

  /// 主图失败时的回退：优先调用方给的 [errorWidget]，否则尝试 [fallbackUrl]，
  /// 最后才是 Molia 标志。回退图失败不会再递归（[isFallback] 守卫）。
  Widget _errorFallback(
    BuildContext context, {
    required bool isFallback,
    required ArtworkCache cache,
  }) {
    final custom = errorWidget;
    if (custom != null) return custom;
    final fallback = fallbackUrl;
    if (!isFallback && fallback != null && fallback.isNotEmpty) {
      // 外层已经做过圆角裁剪，这里不再重复 ClipRRect。
      return _buildFor(context, fallback, isFallback: true, cache: cache);
    }
    return _fallback(context);
  }

  /// 帧后回调，避免 errorWidget 构建期间触发调用方 setState。
  void _notifyError(Object error) {
    final callback = onError;
    if (callback == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => callback(error));
  }

  Widget _placeholder(BuildContext context) {
    return Container(
      width: width,
      height: height,
      color:
          fallbackColor ??
          Theme.of(context).colorScheme.surfaceContainerHighest,
    );
  }

  Widget _fallback(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final size =
        fallbackIconSize ??
        (width != null && width!.isFinite ? width! * 0.5 : 24.0);
    return Container(
      width: width,
      height: height,
      color: fallbackColor ?? scheme.surfaceContainerHighest,
      alignment: Alignment.center,
      child: MoliaMark(size: size, color: scheme.onSurfaceVariant),
    );
  }
}

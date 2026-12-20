import 'dart:async';

import 'package:flutter/widgets.dart';

import 'image_load_scheduler.dart';

/// 列表图片渲染：走 [ImageLoadScheduler] 调度，并保留占位 / 淡入 / 失败回退。
///
/// 只在最近祖先是可滚动列表时接入调度器（播放页、弹层等不在滚动中的封面
/// 维持即时加载）；图片已经在 ImageCache 中时直接委托原 provider，命中缓存
/// 仍同步出帧，不会先闪一帧占位。
///
/// 淡入用单个控制器同时驱动图片淡入与占位淡出，结束后直接返回图片子树，
/// 不再像 `CachedNetworkImage` 的 OctoImage 那样常驻两层 `FadeWidget` 与
/// `Stack`。
class ScheduledImage extends StatefulWidget {
  const ScheduledImage({
    super.key,
    required this.provider,
    this.width,
    this.height,
    this.fit = BoxFit.cover,
    this.placeholder,
    this.errorBuilder,
    this.fadeInDuration = Duration.zero,
    this.fadeOutDuration = Duration.zero,
    this.fadeInCurve = Curves.easeOut,
    this.fadeOutCurve = Curves.easeIn,
    this.filterQuality = FilterQuality.low,
    this.scheduler,
  });

  final ImageProvider<Object> provider;
  final double? width;
  final double? height;
  final BoxFit fit;

  /// 首帧前的占位；null 时不显示占位（本地文件路径沿用原行为）。
  final Widget? placeholder;

  final ImageErrorWidgetBuilder? errorBuilder;
  final Duration fadeInDuration;
  final Duration fadeOutDuration;
  final Curve fadeInCurve;
  final Curve fadeOutCurve;
  final FilterQuality filterQuality;

  /// 测试注入独立调度器；生产用 [ImageLoadScheduler.shared]。
  final ImageLoadScheduler? scheduler;

  @override
  State<ScheduledImage> createState() => _ScheduledImageState();
}

class _ScheduledImageState extends State<ScheduledImage> {
  late DisposableBuildContext<_ScheduledImageState> _disposable;
  ScrollPosition? _position;
  ImageLoadScheduler? _trackedScheduler;

  ImageLoadScheduler get _scheduler =>
      widget.scheduler ?? ImageLoadScheduler.shared;

  @override
  void initState() {
    super.initState();
    _disposable = DisposableBuildContext<_ScheduledImageState>(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = Scrollable.maybeOf(context)?.position;
    final previous = _position;
    _syncScrollRegistration(next);
    // 列表换了 position（切合集 / 换滚动控制器）时作废旧 provider 的排队任务。
    if (previous != null && !identical(previous, _position)) {
      _resetDisposable();
    }
  }

  @override
  void didUpdateWidget(covariant ScheduledImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final schedulerChanged = oldWidget.scheduler != widget.scheduler;
    if (oldWidget.provider != widget.provider || schedulerChanged) {
      _resetDisposable();
    }
    if (schedulerChanged) _syncScrollRegistration(_position);
  }

  void _syncScrollRegistration(ScrollPosition? next) {
    final scheduler = _scheduler;
    if (identical(next, _position) && identical(scheduler, _trackedScheduler)) {
      return;
    }
    final previous = _position;
    final previousScheduler = _trackedScheduler;
    if (previous != null && previousScheduler != null) {
      previousScheduler.unregisterPosition(previous);
    }
    _position = next;
    _trackedScheduler = next == null ? null : scheduler;
    if (next != null) scheduler.registerPosition(next);
  }

  void _resetDisposable() {
    _disposable.dispose();
    _disposable = DisposableBuildContext<_ScheduledImageState>(this);
  }

  @override
  void dispose() {
    final position = _position;
    final scheduler = _trackedScheduler;
    if (position != null && scheduler != null) {
      scheduler.unregisterPosition(position);
    }
    _position = null;
    _trackedScheduler = null;
    _disposable.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final position = _position;
    final ImageProvider<Object> provider = position == null
        ? widget.provider
        : _ScheduledImageProvider<Object>(
            inner: widget.provider,
            context: _disposable,
            position: position,
            scheduler: _scheduler,
          );
    return Image(
      image: provider,
      width: widget.width,
      height: widget.height,
      fit: widget.fit,
      filterQuality: widget.filterQuality,
      frameBuilder: _buildFrame,
      errorBuilder: widget.errorBuilder,
    );
  }

  Widget _buildFrame(
    BuildContext context,
    Widget child,
    int? frame,
    bool wasSynchronouslyLoaded,
  ) {
    final placeholder = widget.placeholder;
    if (placeholder == null) return child;
    if (frame == null) return placeholder;
    if (wasSynchronouslyLoaded) return child;
    final fadeIn = widget.fadeInDuration;
    final fadeOut = widget.fadeOutDuration;
    if (fadeIn == Duration.zero && fadeOut == Duration.zero) return child;
    return _ImageReveal(
      revealIdentity: widget.provider,
      fadeInDuration: fadeIn,
      fadeOutDuration: fadeOut,
      fadeInCurve: widget.fadeInCurve,
      fadeOutCurve: widget.fadeOutCurve,
      placeholder: placeholder,
      child: child,
    );
  }
}

class _ScheduledImageProvider<T extends Object> extends ImageProvider<T> {
  const _ScheduledImageProvider({
    required this.inner,
    required this.context,
    required this.position,
    required this.scheduler,
  });

  final ImageProvider<T> inner;
  final DisposableBuildContext<_ScheduledImageState> context;
  final ScrollPosition position;
  final ImageLoadScheduler scheduler;

  @override
  Future<T> obtainKey(ImageConfiguration configuration) =>
      inner.obtainKey(configuration);

  @override
  ImageStreamCompleter loadImage(T key, ImageDecoderCallback decode) =>
      inner.loadImage(key, decode);

  @override
  void resolveStreamForKey(
    ImageConfiguration configuration,
    ImageStream stream,
    T key,
    ImageErrorListener handleError,
  ) {
    final imageCache = PaintingBinding.instance.imageCache;
    if (stream.completer != null || imageCache.containsKey(key)) {
      inner.resolveStreamForKey(configuration, stream, key, handleError);
      return;
    }
    scheduler.scheduleLoad(
      context: context,
      position: position,
      start: (release) {
        if (context.context == null) {
          release();
          return;
        }
        // 排队期间别的行 / 预取可能已经把同一张图载入缓存。
        if (stream.completer != null || imageCache.containsKey(key)) {
          inner.resolveStreamForKey(configuration, stream, key, handleError);
          release();
          return;
        }
        try {
          inner.resolveStreamForKey(configuration, stream, key, handleError);
        } catch (error, stackTrace) {
          release();
          handleError(error, stackTrace);
          return;
        }
        final completer = stream.completer;
        if (completer == null) {
          release();
          return;
        }
        ImageStreamListener? listener;
        var finished = false;
        void finish(ImageInfo? info, bool synchronousCall) {
          if (finished) return;
          finished = true;
          info?.dispose();
          void cleanup() {
            final registered = listener;
            if (registered != null) stream.removeListener(registered);
            release();
          }

          if (synchronousCall) {
            scheduleMicrotask(cleanup);
          } else {
            cleanup();
          }
        }

        listener = ImageStreamListener(
          (info, sync) => finish(info, sync),
          onError: (Object error, StackTrace? stackTrace) {
            finish(null, false);
            // 槽位释放后继续交给后续监听者（Image 的 errorBuilder / 框架默认
            // 报错）：这里只旁听完成时机，不吞掉错误。
            Error.throwWithStackTrace(error, stackTrace ?? StackTrace.current);
          },
        );
        stream.addListener(listener);
      },
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is _ScheduledImageProvider<T> &&
        other.inner == inner &&
        identical(other.context, context) &&
        identical(other.position, position) &&
        identical(other.scheduler, scheduler);
  }

  @override
  int get hashCode => Object.hash(inner, context, position, scheduler);
}

class _ImageReveal extends StatefulWidget {
  const _ImageReveal({
    required this.revealIdentity,
    required this.fadeInDuration,
    required this.fadeOutDuration,
    required this.fadeInCurve,
    required this.fadeOutCurve,
    required this.placeholder,
    required this.child,
  });

  final Object revealIdentity;
  final Duration fadeInDuration;
  final Duration fadeOutDuration;
  final Curve fadeInCurve;
  final Curve fadeOutCurve;
  final Widget placeholder;
  final Widget child;

  @override
  State<_ImageReveal> createState() => _ImageRevealState();
}

class _ImageRevealState extends State<_ImageReveal>
    with SingleTickerProviderStateMixin {
  late Duration _total;
  late AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _total = _longest(widget.fadeInDuration, widget.fadeOutDuration);
    _controller = AnimationController(vsync: this, duration: _total)..forward();
  }

  @override
  void didUpdateWidget(covariant _ImageReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    final total = _longest(widget.fadeInDuration, widget.fadeOutDuration);
    if (total != _total) {
      _total = total;
      _controller.duration = total;
    }
    if (oldWidget.revealIdentity != widget.revealIdentity) {
      _controller.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  static Duration _longest(Duration a, Duration b) => a >= b ? a : b;

  double _progress(Duration elapsed, Duration duration) {
    if (duration <= Duration.zero) return 1;
    final value = elapsed.inMicroseconds / duration.inMicroseconds;
    return value.clamp(0.0, 1.0);
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (BuildContext context, Widget? _) {
        if (_controller.isCompleted) return widget.child;
        final elapsed = Duration(
          microseconds: (_controller.value * _total.inMicroseconds).round(),
        );
        final imageOpacity = widget.fadeInCurve.transform(
          _progress(elapsed, widget.fadeInDuration),
        );
        final placeholderOpacity =
            1 -
            widget.fadeOutCurve.transform(
              _progress(elapsed, widget.fadeOutDuration),
            );
        return Stack(
          fit: StackFit.passthrough,
          alignment: Alignment.center,
          children: [
            Opacity(opacity: imageOpacity, child: widget.child),
            if (placeholderOpacity > 0)
              Opacity(opacity: placeholderOpacity, child: widget.placeholder),
          ],
        );
      },
    );
  }
}

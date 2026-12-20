import 'dart:async';
import 'dart:collection';

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// 列表内图片加载调度器：按用户当前是否在快速滚动决定加载策略。
///
/// 歌曲列表实际使用分三种节奏，不能用同一把限流尺子：
/// - 首屏 / 新页未滚动：封面要尽快出现，按 [idleConcurrency] 放行（足够
///   覆盖一屏可见行），不能为了防滚动卡顿把打开列表也拖慢；
/// - 快速甩动：大量新行会在同一帧构建并很快离屏，速度超过 [deferVelocity]
///   时逐帧重试，等滚动慢下来再启动缓存缺失图片；
/// - 普通滚动：低于速度阈值的新行照常加载，但正在滚动时并发收紧到
///   [scrollConcurrency]，避免一帧涌入多张缓存查询 / 解码；
/// - 停稳 / 连续甩动间隙：已滚动过的列表继续按 [scrollConcurrency] 收尾，
///   避免用户在两次甩动之间出现「空闲瞬间」，一次放出多张图造成二次卡顿；
///   请求方已 dispose 的排队任务直接跳过。
///
/// 已在 ImageCache 里的图片不经过本调度器，缓存命中 / 回滚仍同步出帧。
class ImageLoadScheduler {
  ImageLoadScheduler({
    this.scrollConcurrency = 4,
    this.idleConcurrency = 8,
    this.deferVelocity = 1200,
    this.nowMicros,
  }) : assert(scrollConcurrency > 0),
       assert(idleConcurrency >= scrollConcurrency),
       assert(deferVelocity > 0);

  /// 共享实例：组合根之外的图片组件默认走这里，限制全应用同时解码的突发量。
  static final ImageLoadScheduler shared = ImageLoadScheduler();

  /// 正在滚动时，同时处于加载中（尚未出首帧或失败）的新图片上限。
  final int scrollConcurrency;

  /// 首屏 / 未滚动过的新列表允许的新图片并发上限。
  ///
  /// 8 覆盖一屏可见曲目行，打开列表时封面按原速出现；列表一旦开始滚动，
  /// 停稳后仍按 [scrollConcurrency] 收尾。
  final int idleConcurrency;

  /// 估算滚动速度超过该值（逻辑像素 / 秒）时推迟新的图片加载。
  ///
  /// 1200 ≈ 每秒 15 行固定高度曲目：只拦明显的快速甩动 / 惯性，正常慢速拖动
  /// 仍会随着新行出现立即加载，比 Flutter 默认的「屏幕物理长边」阈值更贴近
  /// 手机上的真实快速滚动速度。
  final double deferVelocity;

  /// 单调时钟（微秒），测试可注入假时钟；null 用内部 [Stopwatch]。
  final int Function()? nowMicros;
  final Stopwatch _stopwatch = Stopwatch()..start();
  final Map<ScrollPosition, _ScrollVelocitySampler> _samplers = {};
  final Queue<_PendingImageLoad> _pending = Queue();

  int _active = 0;
  bool _pumping = false;

  /// 速度采样窗口：超过这么久没有位移就按静止处理，避免拖拽停住后一直等。
  static const int _staleWindowMicros = 120 * 1000;

  int _now() => nowMicros?.call() ?? _stopwatch.elapsedMicroseconds;

  /// 登记一个滚动位置（由每张图片的 State 引用计数，避免重复监听）。
  void registerPosition(ScrollPosition position) {
    final existing = _samplers[position];
    if (existing != null) {
      existing.references++;
      return;
    }
    _samplers[position] = _ScrollVelocitySampler(this, position);
  }

  /// 注销一个滚动位置；最后一个引用释放时停掉监听。
  void unregisterPosition(ScrollPosition position) {
    final existing = _samplers[position];
    if (existing == null) return;
    existing.references--;
    if (existing.references > 0) return;
    existing.dispose();
    _samplers.remove(position);
  }

  /// 当前是否因为快速滚动而应该推迟启动新的图片加载。
  bool shouldDefer(ScrollPosition? position) {
    if (position == null) return false;
    final sampler = _samplers[position];
    if (sampler == null) return false;
    return sampler.velocity.abs() > deferVelocity;
  }

  bool get _isScrolling =>
      _samplers.values.any((sampler) => sampler.isScrolling);

  int get _activeConcurrency {
    if (_isScrolling) return scrollConcurrency;
    for (final task in _pending) {
      final position = task.position;
      if (position != null && (_samplers[position]?.everScrolled ?? false)) {
        // 已经滚动过的列表在停稳 / 连续甩动间隙继续按滚动并发收尾，
        // 不在两次手势之间一次放出整屏解码。
        return scrollConcurrency;
      }
    }
    return idleConcurrency;
  }

  /// 排队 / 调度一次图片解析。
  ///
  /// [start] 在拿到槽位后被调用；它必须在图片出首帧或失败（或者立即确认
  /// 无需加载）时调用传入的 `release`。队列里的任务会在启动前检查
  /// [context] 是否已释放，已卸载的行直接跳过。
  void scheduleLoad({
    required DisposableBuildContext context,
    required ScrollPosition? position,
    required void Function(void Function() release) start,
  }) {
    void attempt() {
      if (context.context == null) return;
      if (shouldDefer(position)) {
        SchedulerBinding.instance.scheduleFrameCallback((_) {
          scheduleMicrotask(attempt);
        });
        return;
      }
      _pending.add(
        _PendingImageLoad(context: context, position: position, start: start),
      );
      _pump();
    }

    attempt();
  }

  void _onScrollingChanged() => _pump();

  void _pump() {
    if (_pumping) return;
    _pumping = true;
    try {
      while (_active < _activeConcurrency && _pending.isNotEmpty) {
        final task = _pending.removeFirst();
        if (task.context.context == null) continue;
        _active++;
        var released = false;
        void release() {
          if (released) return;
          released = true;
          _active--;
          _pump();
        }

        try {
          task.start(release);
        } catch (_) {
          release();
          rethrow;
        }
      }
    } finally {
      _pumping = false;
    }
  }
}

class _PendingImageLoad {
  _PendingImageLoad({
    required this.context,
    required this.position,
    required this.start,
  });

  final DisposableBuildContext context;
  final ScrollPosition? position;
  final void Function(void Function() release) start;
}

class _ScrollVelocitySampler {
  _ScrollVelocitySampler(this._scheduler, this._position)
    : everScrolled = _position.isScrollingNotifier.value,
      _lastPixels = _pixelsOf(_position),
      _lastMicros = _scheduler._now() {
    _position.addListener(_onScroll);
    _position.isScrollingNotifier.addListener(_onScrollingChanged);
  }

  final ImageLoadScheduler _scheduler;
  final ScrollPosition _position;
  int references = 1;

  /// 这个列表是否滚动过：首屏高并发只给「从未滚动」的列表。
  bool everScrolled;

  double _lastPixels;
  int _lastMicros;
  double _velocity = 0;

  static double _pixelsOf(ScrollPosition position) =>
      position.hasPixels ? position.pixels : 0;

  bool get isScrolling => _position.isScrollingNotifier.value;

  void _onScrollingChanged() {
    if (isScrolling) everScrolled = true;
    _scheduler._onScrollingChanged();
  }

  void _onScroll() {
    final now = _scheduler._now();
    final pixels = _pixelsOf(_position);
    final dt = now - _lastMicros;
    if (dt > 0) {
      if (dt <= ImageLoadScheduler._staleWindowMicros) {
        final instantaneous = (pixels - _lastPixels) * 1000000.0 / dt;
        _velocity = _velocity * 0.5 + instantaneous * 0.5;
      } else {
        // 空闲很久后的第一帧不拿累计位移当速度。
        _velocity = 0;
      }
      _lastPixels = pixels;
      _lastMicros = now;
    } else {
      // 同一微秒内多次通知（例如一次拖动里合并的指针事件）累计位移。
      _lastPixels = pixels;
    }
  }

  double get velocity {
    if (!_position.isScrollingNotifier.value) return 0;
    if (_scheduler._now() - _lastMicros >
        ImageLoadScheduler._staleWindowMicros) {
      return 0;
    }
    return _velocity;
  }

  void dispose() {
    _position.removeListener(_onScroll);
    _position.isScrollingNotifier.removeListener(_onScrollingChanged);
  }
}

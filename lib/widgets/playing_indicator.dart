import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier;
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/motion_policy.dart';

/// 播放中的均衡器角标：3 根圆角竖柱按各自的周期与相位起伏。
///
/// 为什么自绘：图标字体只能表达「静态的均衡器符号」，而这里要的是持续起伏
/// 的播放状态；自绘把 [wave] 直接交给 painter，时间推进只重绘这个 12dp
/// 小区域，不重建组件树。
///
/// 为什么包 [RepaintBoundary]：三柱内联在歌名行里，父级会因播放进度、
/// 列表滚动等频繁重建；边界把重绘隔离在指示器内，不带着封面和整行一起
/// 提交。
///
/// 为什么是 3 柱：12dp 槽里 2 根看起来像闪烁、不够「播放中」，4 根在圆角
/// 笔帽下会互相粘连；3 根刚好能读出相位差，又保留柱间空隙。
class PlayingIndicator extends StatelessWidget {
  const PlayingIndicator({
    super.key,
    required this.wave,
    required this.color,
    this.size = 12,
  });

  /// 已推进的波形时间（秒）；暂停时停在当前值，恢复后从同一值继续。
  final ValueListenable<double> wave;

  final Color color;

  /// 方形绘制槽（默认 12dp，与角标图标同档）。
  final double size;

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: CustomPaint(
        size: Size.square(size),
        painter: _PlayingIndicatorPainter(wave: wave, color: color),
      ),
    );
  }
}

/// 自带启停速度与相位的裸三柱均衡器（无圆形底），用于文字行内联状态。
///
/// - 播放时持续推进；暂停时速度平滑降到 0，波形停在自然落定的相位，
///   恢复从该相位平滑加速，不重置也不吸附到预设造型；
/// - [TickerMode] 关闭（窗口最小化 / 托盘隐藏）时由 Flutter 静音 ticker，
///   不额外写后台状态，恢复后按帧间隔截断推进，不因挂起时长跳相；
/// - [animate] 只作静态状态标识时传 false：不推进、不启停过渡，直接定在当前帧。
class AnimatedPlayingIndicator extends StatefulWidget {
  const AnimatedPlayingIndicator({
    super.key,
    required this.isPlaying,
    this.animate = true,
    this.size = 12,
    this.color,
  });

  final bool isPlaying;

  /// 是否允许起伏。默认 true；只作静态状态标识时传 false。
  final bool animate;

  /// 方形绘制槽边长；默认与标题字号同档。
  final double size;

  /// 未指定时取主题 `primary`。
  final Color? color;

  @override
  State<AnimatedPlayingIndicator> createState() =>
      _AnimatedPlayingIndicatorState();
}

class _AnimatedPlayingIndicatorState extends State<AnimatedPlayingIndicator>
    with TickerProviderStateMixin {
  /// 帧间隔上限：从最小化 / 后台恢复时不让一次大间隔把波形甩出去。
  static const double _maxFrameSeconds = 0.05;

  late final ValueNotifier<double> _waveTime = ValueNotifier(0);
  late final AnimationController _liveliness = AnimationController(
    vsync: this,
    duration: M3EMotion.medium1,
  );
  late final Ticker _waveTicker = createTicker(_onTick);
  Duration? _lastElapsed;

  bool _reduceMotion = false;
  bool _initialized = false;

  bool get _motionAllowed => widget.animate && !_reduceMotion;

  bool get _shouldMove => _motionAllowed && widget.isPlaying;

  bool get _needsFrames =>
      _motionAllowed &&
      (_shouldMove || _liveliness.isAnimating || _liveliness.value > 0);

  @override
  void initState() {
    super.initState();
    _liveliness.addStatusListener((_) => _syncTicker());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduceMotion = reduceMotionOf(context);
    if (!_initialized) {
      _initialized = true;
      _reduceMotion = reduceMotion;
      // 首次出现就按目标速度跑，不为滚入视野再演一遍启动。
      _liveliness.value = _shouldMove ? 1 : 0;
      _syncTicker();
      return;
    }
    if (reduceMotion == _reduceMotion) return;
    _reduceMotion = reduceMotion;
    _applyMotion();
  }

  @override
  void didUpdateWidget(AnimatedPlayingIndicator oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isPlaying == widget.isPlaying &&
        oldWidget.animate == widget.animate) {
      return;
    }
    if (_initialized) _applyMotion();
  }

  void _applyMotion() {
    if (!_motionAllowed) {
      _liveliness.value = 0;
    } else if (_shouldMove) {
      _liveliness.forward();
    } else {
      _liveliness.reverse();
    }
    _syncTicker();
  }

  void _syncTicker() {
    final bool needsFrames = _needsFrames;
    if (needsFrames && !_waveTicker.isActive) {
      _lastElapsed = null;
      _waveTicker.start();
    } else if (!needsFrames && _waveTicker.isActive) {
      _waveTicker.stop();
    }
  }

  void _onTick(Duration elapsed) {
    final Duration? previous = _lastElapsed;
    _lastElapsed = elapsed;
    if (previous != null) {
      final double dt =
          ((elapsed - previous).inMicroseconds / Duration.microsecondsPerSecond)
              .clamp(0.0, _maxFrameSeconds);
      final double speed = _smoothStep(_liveliness.value);
      if (dt > 0 && speed > 0) {
        _waveTime.value += dt * speed;
      }
    }
    if (!_needsFrames) _waveTicker.stop();
  }

  static double _smoothStep(double value) {
    final double t = value.clamp(0.0, 1.0);
    return t * t * (3 - 2 * t);
  }

  @override
  void dispose() {
    _waveTicker.dispose();
    _liveliness.dispose();
    _waveTime.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ExcludeSemantics(
      child: SizedBox.square(
        dimension: widget.size,
        child: Center(
          child: PlayingIndicator(
            wave: _waveTime,
            color: widget.color ?? scheme.primary,
            size: widget.size,
          ),
        ),
      ),
    );
  }
}

/// 单根柱子的起伏配方（高度为 0..1 的归一化比例）。
///
/// 主周期与较慢的漂移周期错开，三根柱子各有自己的转速和相位：同时看
/// 不出整齐的循环，也不会像同步转动。数值全部固定，暂停 / 恢复只改
/// 时间推进速度，同一时刻永远画出同一组柱高。
typedef _BarSpec = ({
  double base,
  double amplitude,
  double cycles,
  double phase,
  double driftAmplitude,
  double driftCycles,
  double driftPhase,
});

const List<_BarSpec> _bars = [
  (
    base: 0.48,
    amplitude: 0.24,
    cycles: 0.93,
    phase: 0.0,
    driftAmplitude: 0.11,
    driftCycles: 0.37,
    driftPhase: 0.6,
  ),
  (
    base: 0.56,
    amplitude: 0.26,
    cycles: 0.71,
    phase: 1.7,
    driftAmplitude: 0.10,
    driftCycles: 0.29,
    driftPhase: 2.4,
  ),
  (
    base: 0.43,
    amplitude: 0.25,
    cycles: 1.07,
    phase: 3.6,
    driftAmplitude: 0.12,
    driftCycles: 0.41,
    driftPhase: 4.3,
  ),
];

double _barLevel(_BarSpec spec, double time) {
  final double primary =
      spec.amplitude * math.sin(2 * math.pi * spec.cycles * time + spec.phase);
  final double drift =
      spec.driftAmplitude *
      math.sin(2 * math.pi * spec.driftCycles * time + spec.driftPhase);
  return (spec.base + primary + drift).clamp(0.0, 1.0);
}

class _PlayingIndicatorPainter extends CustomPainter {
  _PlayingIndicatorPainter({required this.wave, required this.color})
    : super(repaint: wave);

  final ValueListenable<double> wave;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final double strokeWidth = size.shortestSide * 0.18;
    // 圆角笔帽会在端点外各多画半个笔宽，所以线长先扣掉笔宽，让视觉高度
    // 落在槽高的 1/4..3/4（12dp 槽内约 3..9dp）。
    final double minLength = math.max(
      0,
      size.shortestSide * 0.25 - strokeWidth,
    );
    final double maxLength = math.max(
      minLength,
      size.shortestSide * 0.75 - strokeWidth,
    );
    final double spacing = size.shortestSide * 0.28;
    final double centerX = size.width / 2;
    final double centerY = size.height / 2;
    final double time = wave.value;
    final Paint paint = Paint()
      ..color = color
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;

    for (var index = 0; index < _bars.length; index++) {
      final double level = _barLevel(_bars[index], time);
      final double length = minLength + (maxLength - minLength) * level;
      final double x = centerX + (index - 1) * spacing;
      canvas.drawLine(
        Offset(x, centerY - length / 2),
        Offset(x, centerY + length / 2),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_PlayingIndicatorPainter oldDelegate) =>
      oldDelegate.wave != wave || oldDelegate.color != color;
}

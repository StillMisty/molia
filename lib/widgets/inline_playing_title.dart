import 'package:material_ui/material_ui.dart';
import 'package:motor/motor.dart';

import '../theme/motion_policy.dart';
import 'playing_indicator.dart';

/// 当前曲目歌名：左侧内联三柱音柱，槽位、文字颜色与音柱一起进出。
///
/// 只负责行内标题本身；曲目行 / 推荐卡 / 推歌列表共用这一份，槽位宽度
/// 是 spatial 变化，走无过冲的空间弹簧，颜色与透明度从同一进度截断，
/// 避免展开时文字变色和槽位伸展各走一套节奏。
///
/// [identity] 变化代表同一个组件实例被列表复用成了另一首歌：直接落位并
/// 重建音柱，不播过场，也不把上一首的波形相位带过来。
class InlinePlayingTitle extends StatefulWidget {
  const InlinePlayingTitle({
    super.key,
    required this.identity,
    required this.title,
    required this.style,
    required this.color,
    required this.currentColor,
    required this.isCurrent,
    required this.isPlaying,
  });

  /// 曲目身份：用于识别列表行被复用换曲。
  final Object identity;

  final String title;
  final TextStyle style;

  /// 非当前曲目的文字色（静止态）。
  final Color color;

  /// 当前曲目的强调文字色；音柱使用同一插值结果。
  final Color currentColor;

  final bool isCurrent;
  final bool isPlaying;

  @override
  State<InlinePlayingTitle> createState() => _InlinePlayingTitleState();
}

class _InlinePlayingTitleState extends State<InlinePlayingTitle>
    with SingleTickerProviderStateMixin {
  static const double _indicatorSize = 12;
  static const double _indicatorGap = 6;
  static const double _slotWidth = _indicatorSize + _indicatorGap;

  late final SingleMotionController _presence = SingleMotionController(
    motion: const MaterialSpringMotion.standardSpatialFast(),
    vsync: this,
    initialValue: widget.isCurrent ? 1 : 0,
  );

  bool _targetVisible = false;
  bool _reduceMotion = false;

  /// 当前行离场时如果原本在播放，让音柱带着摆动淡出完最后一段。
  bool _keepWaveOnExit = false;

  @override
  void initState() {
    super.initState();
    _targetVisible = widget.isCurrent;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduceMotion = reduceMotionOf(context);
    if (reduceMotion != _reduceMotion) {
      _reduceMotion = reduceMotion;
      _presence.value = _targetVisible ? 1 : 0;
    }
  }

  @override
  void didUpdateWidget(InlinePlayingTitle oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.identity != widget.identity) {
      _targetVisible = widget.isCurrent;
      _keepWaveOnExit = false;
      _presence.value = widget.isCurrent ? 1 : 0;
      return;
    }
    if (oldWidget.isCurrent == widget.isCurrent) return;
    _targetVisible = widget.isCurrent;
    _keepWaveOnExit =
        !widget.isCurrent && oldWidget.isCurrent && oldWidget.isPlaying;
    if (_reduceMotion) {
      _presence.value = _targetVisible ? 1 : 0;
    } else {
      _presence.animateTo(_targetVisible ? 1 : 0);
    }
  }

  @override
  void dispose() {
    _presence.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _presence,
      builder: (context, _) {
        final double raw = _presence.value;
        final double reveal = raw.clamp(0.0, 1.0);
        final Color textColor =
            Color.lerp(widget.color, widget.currentColor, reveal) ??
            widget.currentColor;
        final bool showIndicator = _targetVisible || raw > 0;
        final bool indicatorPlaying =
            widget.isPlaying ||
            (_keepWaveOnExit && !_targetVisible && reveal > 0);

        final title = Text(
          widget.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: widget.style.copyWith(color: textColor),
        );

        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (showIndicator)
              ClipRect(
                child: Align(
                  alignment: Alignment.centerLeft,
                  widthFactor: reveal,
                  child: SizedBox(
                    width: _slotWidth,
                    height: _indicatorSize,
                    child: Padding(
                      padding: const EdgeInsets.only(right: _indicatorGap),
                      child: Opacity(
                        opacity: reveal,
                        child: Transform.scale(
                          scale: 0.7 + 0.3 * reveal,
                          child: AnimatedPlayingIndicator(
                            key: ValueKey<Object>(widget.identity),
                            isPlaying: indicatorPlaying,
                            size: _indicatorSize,
                            color: textColor,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            Flexible(child: title),
          ],
        );
      },
    );
  }
}

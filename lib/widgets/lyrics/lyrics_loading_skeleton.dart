/// 歌词取词中的同版式骨架。
///
/// 与真实歌词列表共用 [LyricsLayoutMetrics] 的顶部 / 底部留白、水平边距与
/// 行高 / 行距；渐隐由歌词页同一对 `ScrollEdgeFade` 承担，加载完成后不跳版式。
/// 骨架块与呼吸动效走 `lib/widgets/skeleton.dart`（减弱动效时自动静态）。
library;

import 'package:material_ui/material_ui.dart';

import '../skeleton.dart';
import 'lyrics_layout_metrics.dart';

/// 取词中的占位：按歌词版式度量渲染骨架行，读屏只播报加载文案。
class LyricsLoadingState extends StatelessWidget {
  const LyricsLoadingState({
    super.key,
    required this.message,
    required this.metrics,
  });

  /// 加载文案（只做读屏语义，不占版式位置）。
  final String message;

  /// 当前歌词版式度量：行高 / 行距 / 列表留白 / 水平边距 / 渐隐同源。
  final LyricsLayoutMetrics metrics;

  /// 骨架行宽占比：一条较长的「当前行」夹在普通行之间。
  static const List<double> _lineWidthFactors = [
    0.58,
    0.84,
    0.64,
    0.92,
    0.72,
    0.54,
    0.78,
    0.60,
  ];

  /// 较长的「当前行」下标（与真实歌词当前行同样使用当前行距）。
  static const int _currentLineIndex = 3;

  @override
  Widget build(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    final padding = MediaQuery.paddingOf(context);
    final double lineHeight = scaler.scale(metrics.lineHeight);
    final double topInset = padding.top + metrics.listTopPadding;
    final double bottomInset = padding.bottom + metrics.listBottomPadding;
    return Semantics(
      key: const Key('lyricsLoadingSkeleton'),
      container: true,
      liveRegion: true,
      label: message,
      child: ExcludeSemantics(
        child: SkeletonPulse(
          child: ListView.builder(
            physics: const NeverScrollableScrollPhysics(),
            padding: EdgeInsets.fromLTRB(
              metrics.horizontalPadding,
              topInset,
              metrics.horizontalPadding,
              bottomInset,
            ),
            itemCount: _lineWidthFactors.length,
            itemBuilder: (context, index) {
              final bool current = index == _currentLineIndex;
              return Padding(
                padding: EdgeInsets.symmetric(
                  vertical: current
                      ? metrics.currentVerticalPadding
                      : metrics.normalVerticalPadding,
                ),
                child: SkeletonBlock(
                  height: lineHeight,
                  widthFactor: _lineWidthFactors[index],
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

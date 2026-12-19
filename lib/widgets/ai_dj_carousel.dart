/// 发现页「今日推荐」区：搜索框下方的推荐流。
///
/// - 展示 [AiDjState.recommendations]（持久化的今日推荐列表）：封面卡 +
///   歌名/歌手（用 carousel 原生槽位，保证每张卡都常显，不被槽位裁掉）；
/// - 浏览：桌面端开 freeScroll 且允许鼠标拖动（跟手拖拽、松手吸附最近的
///   卡）；横向滚动视图只吃 dx，纵向滚轮的 dy 到不了它手里，所以在外层
///   自接指针信号、攒够一格翻一张。触屏维持 carousel 默认的一步一张，
///   避免与发现页的竖向滚动手势互抢；
/// - 点卡即从该首起播、AI 接管队列（`playRecommendation`），并把该卡滚到
///   焦点位：拖动/滚轮之后焦点未必在点中的卡上，滚过去信息区才落到这首；
/// - 当前播放卡不叠封面角徽：播放态内联在歌名行（三柱起伏 + 主色标题），
///   不遮封面、不贴相邻卡，也不跟 carousel 槽位一起缩放；
/// - 卡片流下方是推荐理由信息区：只显示焦点卡（carousel 最大槽位）的理由；
///   理由为空或焦点越界（「换一批」卡、
///   换批后的过期索引）时整区不渲染——留一个空块比不显示更突兀；
/// - 尾部「换一批」卡只留刷新图标、不写字（读屏靠语义标签），整卡仍是
///   可点按钮（推歌中只换"下一批来源"，不打断播放）；
/// - 未配置/未启用 → 整块（卡片流 + 信息区）不渲染（不额外做引导）；搜索
///   激活时由宿主页不挂载本组件（让位给结果区），本组件不感知搜索态；
/// - 列表为空 → 显式「生成推荐」引导卡；生成中 → 骨架；失败 → 重试卡；
/// - 过期不做提示（「上次更新」只在卡片区副标题展示）。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../domain/models/ai_dj.dart';
import '../l10n/app_localizations.dart';
import '../pages/ai_dj_page.dart';
import '../providers/ai_dj_provider.dart';
import '../providers/app_providers.dart';
import '../services/ai/ai_generation_executor.dart';
import '../services/haptics.dart';
import '../theme/m3e_context.dart';
import 'responsive.dart';
import 'ai_dj_shared.dart';
import 'ai_dj_waiting.dart';
import 'discover_layout.dart';
import 'modal_page_navigator.dart';
import 'playing_indicator.dart';
import 'skeleton.dart';
import 'track_artwork.dart';

class AiDjCarousel extends ConsumerStatefulWidget {
  const AiDjCarousel({super.key});

  /// 封面解码上界（逻辑像素）：卡片宽度随槽位伸缩，给 256 留足放大余量，
  /// 又不至于像原图那样把 1000+ px 的封面按全分辨率常驻图片缓存。
  /// 只约束解码尺寸，不参与布局（宽高仍由 carousel 槽位决定）。
  static const double coverDecodeExtent = 256;

  /// 推荐卡封面解码宽度：256 逻辑像素 × 当前 DPR（只用于 memCacheWidth）。
  static int coverMemCacheWidth(BuildContext context) =>
      (coverDecodeExtent * MediaQuery.devicePixelRatioOf(context)).round();

  @override
  ConsumerState<AiDjCarousel> createState() => _AiDjCarouselState();
}

/// 推荐卡歌名行：当前播放卡在歌名前内联三柱均衡器。
///
/// 播放态不放在封面角上：contained carousel 的卡片会随槽位缩放，角徽会
/// 跟着忽大忽小，又贴着卡片圆角与相邻卡缝隙；放进文字行后状态更安静，
/// 也不会挡住封面。暂停时三柱停在当前相位（由 [AnimatedPlayingIndicator]
/// 处理），非当前卡只渲染普通歌名。
class AiDjCarouselTitle extends StatelessWidget {
  const AiDjCarouselTitle({
    super.key,
    required this.title,
    required this.isCurrent,
    required this.isPlaying,
  });

  final String title;
  final bool isCurrent;
  final bool isPlaying;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Text(
      title,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: context.typeScale.titleSmall.copyWith(
        color: isCurrent ? scheme.primary : null,
      ),
    );
    if (!isCurrent) return text;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        AnimatedPlayingIndicator(
          isPlaying: isPlaying,
          size: 12,
          color: scheme.primary,
        ),
        const SizedBox(width: 6),
        text,
      ],
    );
  }
}

class _AiDjCarouselState extends ConsumerState<AiDjCarousel> {
  /// carousel 高度：封面 + 槽位文字（文字由 carousel 叠在封面上）。
  /// 真实轮播与加载骨架共用同一高度。
  static const double _carouselHeight = 198;

  /// 桌面滚轮翻卡的累计位移阈值（逻辑像素）：一格滚轮就能翻一张，
  /// 再小则会被一次惯性滚动连翻好几张。
  static const double _wheelStepThreshold = 40;

  /// 卡片流控制器：滚轮翻卡、点卡对位都要用它，不能交给 carousel 内部持有。
  final M3ECarouselController _controller = M3ECarouselController();

  /// 焦点（最大槽位）卡索引：下方信息区跟着它显示推荐理由。
  int _focalIndex = 0;

  /// 滚轮累计位移（没到阈值前先攒着）。
  double _wheelDelta = 0;

  /// 翻卡动画进行中：期间的滚轮事件丢弃，避免一次滚动连着翻好几张。
  bool _wheelAnimating = false;

  /// 上一步没走动的方向（+1 / −1，0 = 没有）与当时的滚动位置。
  ///
  /// 贴着末尾时一步的位移可能超出当前可滚范围（M3E 内容总长随滑动增长），
  /// 动画被边界拉回、焦点原地不动：这个方向不再截流，交给发现页整体滚动。
  /// 位置一变（拖动 / 换卡）判断即作废，所以只记位置不记「已到尽头」。
  int _wheelStalledDirection = 0;
  double _wheelStalledPixels = 0;

  /// 上一帧是否渲染了卡片流：卡片流从引导卡/骨架/重试卡切回来时 carousel
  /// 是新建的（滚动位置回到首卡），焦点索引要跟着复位。
  bool _carouselVisible = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(maybeAiDjProvider);
    final controller = ref.read(maybeAiDjControllerProvider);
    if (state == null || controller == null) return const SizedBox.shrink();
    // 默认关闭：未启用时发现页完全不出现 AI 相关内容（不额外做引导）。
    if (!state.enabled) {
      _carouselVisible = false;
      return const SizedBox.shrink();
    }
    final l10n = AppLocalizations.of(context)!;
    final gutter = discoverGutterOf(context);
    final list = state.recommendations;
    final hasCards = list != null && list.items.isNotEmpty;
    if (hasCards && !_carouselVisible) {
      // carousel 重建即滚动位置归零；焦点索引不复位会让信息区显示上一轮
      // 的理由（卡片流本身却停在首卡）。
      _focalIndex = 0;
      _wheelDelta = 0;
    }
    _carouselVisible = hasCards;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(gutter, 4, 8, 0),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.aiDjTodayTitle,
                      style: context.typeScale.titleSmall,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _subtitleText(l10n, state),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.typeScale.bodySmall.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              M3EButton.text(
                key: const Key('aiDjManageButton'),
                onPressed: () {
                  HapticsService.lightImpact();
                  _openPage(context);
                },
                child: Text(l10n.aiDjViewAll),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        // 已有列表时只留一条细进度条（生成里也照常浏览 / 播放旧卡）；
        // 列表为空时只显示下方骨架，不再叠加进度条。
        if (hasCards)
          ValueListenableBuilder<AiGenerationState>(
            valueListenable: controller.generationState,
            builder: (context, generation, _) {
              final progress = generation.progress;
              if (progress == null) {
                return const SizedBox.shrink();
              }
              return Column(
                children: [
                  Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: discoverGutterOf(context),
                    ),
                    child: AiDjThinProgress(
                      value: progress.fraction,
                      semanticLabel: l10n.aiDjGenerationStatus,
                      semanticValue: progress.fraction == null
                          ? null
                          : '${progress.done}/${progress.total}',
                    ),
                  ),
                  const SizedBox(height: 6),
                ],
              );
            },
          ),
        _body(context, l10n, state, controller),
        if (hasCards) _reasonPanel(context, list),
        const SizedBox(height: 8),
      ],
    );
  }

  /// 分区副标题：只留播放状态与上次更新。
  ///
  /// 生成进度不在这里重复：进度条 / 骨架已经占住同一件事。
  String _subtitleText(AppLocalizations l10n, AiDjState state) {
    final list = state.recommendations;
    final parts = <String>[
      if (state.status == AiDjStatus.playing) l10n.aiDjStatusPlaying,
      if (list != null)
        l10n.aiDjLastUpdated(aiDjUpdatedText(l10n, list.generatedAt)),
    ];
    if (parts.isEmpty) return l10n.aiDjDiscoverSubtitle;
    return parts.join(' · ');
  }

  Widget _body(
    BuildContext context,
    AppLocalizations l10n,
    AiDjState state,
    AiDjProvider controller,
  ) {
    final list = state.recommendations;
    if (list == null || list.items.isEmpty) {
      if (controller.progress != null) return _skeleton(context);
      final error = state.lastError;
      if (error != null) {
        return _guideCard(
          context,
          key: const Key('aiDjBatchErrorCard'),
          icon: Icons.error_outline_rounded,
          title: l10n.aiDjBatchFailed,
          subtitle: aiDjFailureText(l10n, error),
          trailingIcon: Icons.refresh_rounded,
          onTap: () => unawaited(controller.refreshRecommendations()),
        );
      }
      // 空列表：显式生成（不自动消耗 token）。
      return _guideCard(
        context,
        key: const Key('aiDjGenerateCard'),
        icon: Icons.auto_awesome_rounded,
        title: l10n.aiDjEmptyList,
        subtitle: l10n.aiDjEmptyListHint,
        onTap: () => unawaited(controller.refreshRecommendations()),
      );
    }
    return _carousel(context, l10n, list);
  }

  Widget _guideCard(
    BuildContext context, {
    required Key key,
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
    IconData trailingIcon = Icons.chevron_right_rounded,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: discoverGutterOf(context)),
      child: M3ECard(
        key: key,
        variant: M3ECardVariant.filled,
        color: scheme.surfaceContainerHigh,
        padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
        onPressed: () {
          HapticsService.lightImpact();
          onTap();
        },
        child: Row(
          children: [
            Icon(icon, size: 22, color: scheme.tertiary),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: context.typeScale.titleSmall),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: context.typeScale.bodySmall.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            Icon(trailingIcon, color: scheme.onSurfaceVariant),
          ],
        ),
      ),
    );
  }

  Widget _skeleton(BuildContext context) {
    final carouselTheme = M3ETheme.of(context).carouselTheme;
    final reduced = MediaQuery.disableAnimationsOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final viewport = constraints.maxWidth;
        final container = reduced
            ? EdgeInsets.zero
            : carouselTheme.containerPaddingFor(M3ECarouselType.contained);
        final trackMain = math.max(0.0, viewport - container.horizontal);
        final itemPadding = reduced ? 0.0 : carouselTheme.itemGap;
        final cardHeight = math.max(0.0, _carouselHeight - container.vertical);
        final radius = carouselTheme.radiusFor(M3ECarouselType.contained);
        final slots = reduced
            ? <double>[trackMain]
            : M3ECarouselLayout.clampWeights(
                pattern: viewport >= carouselTheme.expandedBreakpoint
                    ? const [4, 3, 2, 1]
                    : const [5, 4, 1],
                viewport: trackMain,
                smallMin: carouselTheme.smallMinWidth,
                smallMax: carouselTheme.smallMaxWidth,
                largeMax: carouselTheme.largeMaxWidth,
              ).map((slot) => slot.toDouble()).toList(growable: false);
        final cardWidths = [
          for (final slot in slots) math.max(0.0, slot - itemPadding),
        ];
        return SizedBox(
          height: _carouselHeight,
          child: SkeletonPulse(
            child: ListView(
              scrollDirection: Axis.horizontal,
              physics: const NeverScrollableScrollPhysics(),
              padding: EdgeInsets.symmetric(horizontal: container.left),
              children: [
                for (var i = 0; i < cardWidths.length; i++) ...[
                  if (i > 0) SizedBox(width: itemPadding),
                  SkeletonBlock(
                    width: cardWidths[i],
                    height: cardHeight,
                    radius: radius,
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _carousel(
    BuildContext context,
    AppLocalizations l10n,
    AiDjBatch batch,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final type = context.typeScale;
    final desktop = isDesktopPlatform();
    // 只订阅「当前曲目 + 播放态」，不做逐卡 select：切歌 / 暂停时整条卡片流
    // 重建一次，非当前卡仍走同一份静态封面，不会各自挂 ticker。
    final nowPlaying = ref.watch(
      playbackProvider.select(
        (playback) => (
          uri: playback.snapshot.current?.id.uri,
          isPlaying: playback.snapshot.isPlaying,
        ),
      ),
    );
    final items = <M3ECarouselItem>[];
    for (var i = 0; i < batch.items.length; i++) {
      final item = batch.items[i];
      final isCurrent = item.track.id.uri == nowPlaying.uri;
      final isPlaying = isCurrent && nowPlaying.isPlaying;
      items.add(
        M3ECarouselItem(
          // 封面 + 原生 title/subtitle 槽位：文字由 carousel 按当前槽位
          // 渲染，任何宽度下都保留歌名与歌手。
          image: _carouselCover(context, item),
          title: AiDjCarouselTitle(
            title: item.track.title,
            isCurrent: isCurrent,
            isPlaying: isPlaying,
          ),
          subtitle: _artistOf(item).isEmpty
              ? null
              : Text(
                  _artistOf(item),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: type.bodySmall,
                ),
          // 关闭按槽位隐藏标题：歌名与歌手每张卡都要在。
          applyDynamicTextContentTransform: false,
          showScrim: const M3ECarouselScrim.gradient(),
          semanticLabel: _semanticLabel(
            l10n,
            item,
            isCurrent: isCurrent,
            isPlaying: isPlaying,
          ),
          onTap: () {
            final controller = ref.read(maybeAiDjControllerProvider);
            if (controller == null) return;
            HapticsService.lightImpact();
            unawaited(controller.playRecommendation(i));
            // 点中的卡滚到焦点位：拖动/滚轮之后焦点未必在它身上，
            // 信息区也就跟着焦点落到这首上。
            unawaited(_controller.animateToItem(i));
          },
        ),
      );
    }
    items.add(
      M3ECarouselItem(
        image: Container(
          color: scheme.surfaceContainerHigh,
          child: Center(
            child: Icon(
              Icons.refresh_rounded,
              size: 34,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
        // 只留图标：卡片上不再写「换一批」，读屏名靠语义标签。
        semanticLabel: l10n.aiDjRefreshBatch,
        onTap: () {
          final controller = ref.read(maybeAiDjControllerProvider);
          if (controller == null) return;
          HapticsService.lightImpact();
          unawaited(controller.refreshRecommendations());
        },
      ),
    );
    final carousel = M3ECarousel(
      key: const Key('aiDjCarousel'),
      controller: _controller,
      type: M3ECarouselType.contained,
      height: _carouselHeight,
      // 桌面跟手拖动、松手吸附到最近的卡；触摸端保持「一步一张」，
      // 免得和发现页的竖向滚动手势互抢。
      freeScroll: desktop,
      onChange: (details) {
        if (!mounted || details.focalIndex == _focalIndex) return;
        setState(() => _focalIndex = details.focalIndex);
      },
      children: items,
    );
    if (!desktop) return carousel;
    return ScrollConfiguration(
      // 鼠标拖动默认被 ScrollBehavior 挡掉（dragDevices 不含鼠标）：
      // 这里只为桌面放开，跟手拖动才走 freeScroll 的吸附物理。
      behavior: ScrollConfiguration.of(context).copyWith(
        dragDevices: {
          ...ScrollConfiguration.of(context).dragDevices,
          PointerDeviceKind.mouse,
        },
      ),
      // 横向滚动视图只吃 `dx`，普通滚轮的 `dy` 到不了它手里：在外面自己接
      // 指针信号，把 dy 攒够一格再翻一张。
      child: Listener(onPointerSignal: _onPointerSignal, child: carousel),
    );
  }

  /// 推荐卡封面（只渲染图片）：播放态由歌名行的 [AiDjCarouselTitle] 表达。
  ///
  /// 不在封面右上角叠角徽：角标会贴着卡片圆角 / 相邻卡缝隙，还要跟着
  /// carousel 槽位一起缩放；放进文字行后不遮封面，也不会忽大忽小。
  Widget _carouselCover(BuildContext context, ResolvedRecommendation item) {
    return TrackArtwork(
      track: item.track,
      fit: BoxFit.cover,
      // 卡片流只给解码上界（原图一次就是数 MB），宽高交给 carousel 槽位，
      // 视觉布局不变。
      memCacheWidth: AiDjCarousel.coverMemCacheWidth(context),
      fallbackColor: Theme.of(context).colorScheme.surfaceContainerHighest,
      fallbackIconSize: 32,
    );
  }

  /// 推荐理由信息区：显示焦点卡（carousel 最大槽位）的推荐理由。
  ///
  /// 歌名 / 歌手只出现在卡片流的槽位文字里，信息区只留 AI 的理由。
  /// 焦点不在推荐卡上（「换一批」卡，或换批后越界的过期索引）
  /// 或该卡没有理由时整区不渲染——留一个空块比不显示更突兀。
  Widget _reasonPanel(BuildContext context, AiDjBatch batch) {
    if (_focalIndex < 0 || _focalIndex >= batch.items.length) {
      return const SizedBox.shrink();
    }
    final item = batch.items[_focalIndex];
    final reason = item.source.reason.trim();
    if (reason.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final gutter = discoverGutterOf(context);
    return Padding(
      key: const Key('aiDjReasonPanel'),
      padding: EdgeInsets.fromLTRB(gutter, 6, gutter, 0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(
              Icons.auto_awesome_rounded,
              size: 16,
              color: scheme.tertiary,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              reason,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: context.typeScale.bodySmall,
            ),
          ),
        ],
      ),
    );
  }

  /// 桌面滚轮翻卡：把 dy 攒够一格就翻一张，翻完清零。
  ///
  /// 两个不消费信号的分支——动画进行中、该方向没卡可翻——把这次滚动留给
  /// 外层页面：卡片流在发现页里本来就是竖向滚动的一部分。
  void _onPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    final double dy = event.scrollDelta.dy;
    if (dy == 0) return;

    if (_wheelAnimating) {
      _wheelDelta = 0;
      _claimSignal(event);
      return;
    }

    _wheelDelta += dy;
    if (_wheelDelta.abs() < _wheelStepThreshold) {
      // 还没攒够一格：也先占住信号，否则同一次滚动会顺手把外层页面带走。
      _claimSignal(event);
      return;
    }
    final int direction = _wheelDelta > 0 ? 1 : -1;
    if (!_canStep(direction) || _stalled(direction)) {
      _wheelDelta = 0;
      return;
    }
    _wheelDelta = 0;
    _claimSignal(event);
    unawaited(_stepByWheel(direction));
  }

  /// 抢下这次指针信号：同一次滚轮不要再被外层竖向滚动视图消费。
  void _claimSignal(PointerSignalEvent event) {
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {});
  }

  /// 该方向是否还有可滚的余地。
  bool _canStep(int direction) {
    if (!_controller.hasClients) return false;
    final position = _controller.position;
    if (!position.hasContentDimensions) return false;
    return direction > 0
        ? position.pixels < position.maxScrollExtent - 0.5
        : position.pixels > position.minScrollExtent + 0.5;
  }

  /// 这个方向上一次翻卡是不是停在原地（没走动的判断见字段注释）。
  bool _stalled(int direction) {
    if (_wheelStalledDirection != direction || !_controller.hasClients) {
      return false;
    }
    return (_controller.position.pixels - _wheelStalledPixels).abs() < 1;
  }

  /// 滚轮翻一张：以当前焦点卡为基准。
  ///
  /// 不用 `M3ECarouselController.next()`：它的步进游标在自由拖动之后会和
  /// 实际位置脱节，反而往回翻；`animateToItem` 自己夹取上下界，到尽头是空操作。
  Future<void> _stepByWheel(int direction) async {
    _wheelAnimating = true;
    final double before = _controller.hasClients
        ? _controller.position.pixels
        : 0;
    try {
      await _controller.animateToItem(_focalIndex + direction);
    } finally {
      _wheelAnimating = false;
    }
    if (!_controller.hasClients) return;
    final bool moved = (_controller.position.pixels - before).abs() >= 1;
    _wheelStalledDirection = moved ? 0 : direction;
    _wheelStalledPixels = before;
  }

  static String _artistOf(ResolvedRecommendation item) =>
      item.track.artistLabel;

  String _semanticLabel(
    AppLocalizations l10n,
    ResolvedRecommendation item, {
    required bool isCurrent,
    required bool isPlaying,
  }) {
    final artist = _artistOf(item);
    final base = artist.isEmpty
        ? item.track.title
        : '${item.track.title} - $artist';
    if (!isCurrent) return base;
    final state = isPlaying ? l10n.nowPlayingSection : l10n.nowPlayingPaused;
    return '$base, $state';
  }

  void _openPage(BuildContext context) {
    // 带内部 Navigator：AI 页里的推荐偏好 / 历史 push 在同一弹层内切换，
    // 不会再叠一个新的 sheet。
    unawaited(
      showPageModalWithNavigator(
        context: context,
        initialPageBuilder: (context, _) => const AiDjPage(),
      ),
    );
  }
}

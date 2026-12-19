/// 当前曲目摘要（封面 / 歌名作者 / 收藏）的共享契约。
///
/// 顶栏、桌面底栏与播放页共用同一份摘要契约：封面外观与有界解码、
/// 播放页激活时的隐藏语义、歌名/作者字阶与无曲目回退、收藏图标与写入路径。
/// 三处各自维护时，任何一处漏改都会让同一曲目在不同宿主
/// 长得不一样。
///
/// 这里把契约收口成四个小模块，宿主只保留版式与交互位置：
/// - [NowPlayingCover]：封面卡 + 共享飞行锚点 + 隐藏不透明度；
/// - [NowPlayingTrackText]：迷你位（顶栏 / 底栏）与播放页两种标题版式；
/// - [NowPlayingFavoriteButton]：图标态即反馈，写路径唯一；
/// - [NowPlayingSummary]：标准「封面 + 12dp + 文本 [+ 尾部槽]」排布。
///
/// 传输控件刻意不在这里合并：三处的按钮数量、档位与布局都不同（顶栏只有
/// 下一首、底栏带进度排、播放页带音量与更大的播放键），强行共用会把版式
/// 差异变成参数。
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../providers/app_providers.dart';
import '../providers/playback_provider.dart';
import '../services/app_branding_service.dart';
import '../services/haptics.dart';
import '../theme/m3e_context.dart';
import '../theme/motion_policy.dart';
import 'playback_cover_decode.dart';
import 'cover_appearance.dart';
import 'cross_fade_swap.dart';
import 'favorite_action.dart';
import 'icon_swap.dart';
import 'track_artwork.dart';

/// 当前曲目封面地址（真实封面；默认封面是展示兜底，不参与飞行副本）。
///
/// 顶栏/底栏真身与共享飞行副本必须拿同一份 URL，否则飞行期间副本可能
/// 换成另一张图。
String? nowPlayingCoverUrl(BuildContext context, PlaybackProvider provider) =>
    coverResolverOf(context).realOf(provider.snapshot.current).url;

/// 当前曲目的封面卡：顶栏 / 桌面底栏的“迷你封面”唯一实现。
///
/// 隐藏语义与共享飞行绑定：播放页激活或飞行期间封面淡出，但两件事不能
/// 混在一次时长里——飞行落位帧必须与副本移除同帧亮出（亮出 0ms），收起
/// 方向才走 short3（150ms）淡出，否则结束/开始两帧会看到重影或跳变。
class NowPlayingCover extends ConsumerWidget {
  /// 跟随当前曲目（顶栏 / 桌面底栏的封面位）。
  const NowPlayingCover.current({
    super.key,
    required this.size,
    this.appearance = CoverAppearance.bar,
    this.flightKey,
    this.hidden = false,
  });

  /// 卡片边长（封面卡恒为方形）。
  final double size;

  /// 卡片外观；顶栏与底栏同用 [CoverAppearance.bar]。
  final CoverAppearance appearance;

  /// 顶栏 ↔ 播放页共享飞行的封面锚点（`PlayerMorphController.barCoverKey`）。
  ///
  /// key 必须落在实际参与布局的卡片上：飞行锚点按它的真实矩形抓取，不能
  /// 由外层包装层代替。
  final Key? flightKey;

  /// 是否处于隐藏态（播放页激活或飞行中）。
  final bool hidden;

  static const Duration _hideDuration = M3EMotion.short3;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final track = ref.watch(
      playbackProvider.select((provider) => provider.snapshot.current),
    );
    return AnimatedOpacity(
      // 落位方向必须同步亮出（与飞行副本移除同帧）；收起方向才做淡出。
      // 减弱动效时两个方向都硬切，避免收起后仍留半透明封面挡住飞行锚点。
      duration: effectDurationOf(
        context,
        hidden ? _hideDuration : Duration.zero,
      ),
      curve: M3EMotion.emphasizedDecelerate,
      opacity: hidden ? 0 : 1,
      child: CoverCard(
        key: flightKey,
        size: size,
        appearance: appearance,
        content: (context, clip, iconSize) => TrackArtwork(
          track: track,
          borderRadius: clip,
          // 与飞行副本共用同一外观源（图标态飞行起点必须与真身同尺寸）。
          fallbackIconSize: iconSize,
          // 与播放页 / 迷你条 / 预取共用同一个有界解码键：命中同一张已解码
          // 图，不在 40dp 顶栏里留一张原图。
          memCacheWidth: playbackCoverDecodeEdge(context),
        ),
      ),
    );
  }
}

/// 自定义应用名（设置页可改，未自定义时为 Molia）。
///
/// 顶栏曲目区的无曲目回退与「播放页激活」后的品牌位共用同一强调字阶，
/// 避免同一位置在两态之间换字号 / 字重。
class NowPlayingAppTitle extends StatelessWidget {
  const NowPlayingAppTitle({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<String>(
      valueListenable: AppBrandingService.titleNotifier,
      builder: (context, title, _) => Text(
        title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: context.emphasizedTypeScale.titleMedium,
      ),
    );
  }
}

/// 当前曲目的歌名 + 作者文本块。
///
/// 两种版式各自封装一个宿主的完整契约，而不是把字阶 / 单双行拆成参数：
/// - [NowPlayingTrackText.bar]：顶栏与桌面底栏，跟随当前曲目、无曲目回退
///   应用名，歌名 titleMedium / 作者 labelSmall 两行；
/// - [NowPlayingTrackText.page]：播放页标题块，标题 / 作者由宿主给出
///   （播放页可回退最近播放），两行或单行「歌名 · 作者」。
///
/// 两态都只占一行、统一省略号截断：宿主给的是固定高度槽位，换行会把进度
/// 排或歌词区挤出可视区。
class NowPlayingTrackText extends ConsumerWidget {
  /// 迷你位（顶栏 / 桌面底栏）。
  const NowPlayingTrackText.bar({super.key})
    : _bar = true,
      title = '',
      artist = '',
      stacked = true,
      compact = false;

  /// 播放页标题块。
  const NowPlayingTrackText.page({
    super.key,
    required this.title,
    required this.artist,
    required this.stacked,
    this.compact = false,
  }) : _bar = false;

  final bool _bar;

  /// 播放页版式的歌名（[NowPlayingTrackText.bar] 不使用）。
  final String title;

  /// 播放页版式的作者（[NowPlayingTrackText.bar] 不使用）。
  final String artist;

  /// true = 歌名 / 作者各占一行；false = 单行「歌名 · 作者」。
  final bool stacked;

  /// 紧凑矮窗口播放页：标题 / 作者各降一档字阶，仍走主题字阶 token。
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!_bar) return _buildPageText(context);

    // 曲目身份（`TrackId.uri`）与标题 / 作者一起取：同一首的进度刷新、
    // 封面飞行只更新内容不重播过渡，换曲才换 `value`。
    final info = ref.watch(
      playbackProvider.select((provider) {
        final track = provider.snapshot.current;
        return (track?.id.uri, track?.title, track?.artistLabel);
      }),
    );
    final (id, name, artists) = info;
    // 走 fade-through（顺序交接）：顶栏槽窄、新旧标题长度不同却完全重合，
    // 同进度交叉会让两串字在整段过渡里叠在一起。两种过渡都只做透明度，
    // 不叠加位移 / 缩放：顶栏是固定高度槽，任何缩放都会让共享飞行的封面
    // 锚点在过渡期间抖动。
    return CrossFadeSwap(
      value: id ?? '',
      mode: CrossFadeMode.fadeThrough,
      child: _buildBarText(context, name, artists),
    );
  }

  /// 迷你位正文：无曲目回退应用名，否则常规两行 / 大字号单行。
  ///
  /// 三种叶子形状保持原样，只在外面套 [CrossFadeSwap]：换曲是「同一位置
  /// 换一屏字」，不是版式变化。
  Widget _buildBarText(BuildContext context, String? name, String? artists) {
    if (name == null || name.isEmpty) return const NowPlayingAppTitle();
    // 顶栏是固定高度槽：大字号下只保留歌名，作者行让位，避免标题块被裁。
    final double textScale = MediaQuery.textScalerOf(context).scale(1);
    final Color artistColor = Theme.of(context).colorScheme.onSurfaceVariant;
    final TextStyle barArtistStyle = context.typeScale.labelSmall.copyWith(
      color: artistColor,
    );
    // 顶栏工具行只有 48dp 的动作槽：大字号把两行重排成一行「歌名 · 作者」，
    // 而不是把作者藏掉；两者都保持 200% 字号。
    if (textScale > 1.5 && artists != null && artists.isNotEmpty) {
      return Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: name,
              style: context.typeScale.bodyMedium.copyWith(height: 1.0),
            ),
            TextSpan(text: '  ·  $artists', style: barArtistStyle),
          ],
        ),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisAlignment: MainAxisAlignment.center,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          name,
          style: context.typeScale.titleMedium,
          overflow: TextOverflow.ellipsis,
          maxLines: 1,
        ),
        if (artists != null && artists.isNotEmpty)
          Text(
            artists,
            style: barArtistStyle,
            overflow: TextOverflow.ellipsis,
            maxLines: 1,
          ),
      ],
    );
  }

  /// 播放页标题块：强调字阶只给可交互控件之外的标题，作者走次级色。
  Widget _buildPageText(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final titleStyle =
        (compact
                ? context.emphasizedTypeScale.titleMedium
                : context.emphasizedTypeScale.titleLarge)
            .copyWith(color: scheme.onSurface);
    final artistStyle =
        (compact ? context.typeScale.bodySmall : context.typeScale.bodyMedium)
            .copyWith(color: scheme.onSurfaceVariant);

    if (stacked) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: titleStyle,
          ),
          if (artist.isNotEmpty)
            Text(
              artist,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: artistStyle,
            ),
        ],
      );
    }

    return Text.rich(
      TextSpan(
        children: [
          TextSpan(text: title, style: titleStyle),
          if (artist.isNotEmpty)
            TextSpan(text: '  ·  $artist', style: artistStyle),
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }
}

/// 当前曲目的收藏按钮：播放页 / 桌面底栏 / 播放页迷你条的唯一实现。
///
/// 反馈只靠图标态（已收藏 primary / 未收藏 onSurfaceVariant），不弹提示；
/// 写路径唯一 `LibraryProvider.toggleFavoriteTrack`，宿主不再各自拿仓库。
/// 没有资料库或当前曲目时整块隐藏。
///
/// 尺寸仍由宿主给出：同一契约在底栏是 44 视觉格，播放页迷你条要缩到
/// 36/40，版式差异不属于契约。
///
/// 必须是独立组件而不是宿主内联方法：播放页在 `LayoutBuilder` 里构建进度排，
/// `ref.watch` 只能发生在组件自身 build 中（State 里在布局阶段读取会被
/// provider 断言拦截）。
class NowPlayingFavoriteButton extends ConsumerWidget {
  const NowPlayingFavoriteButton({
    super.key,
    this.size = M3EIconButtonSize.sm,
    this.visualSize,
  });

  final M3EIconButtonSize size;

  /// 视觉格覆盖；null = 交给 M3E 主题的档位默认值。
  final Size? visualSize;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final track = ref.watch(
      playbackProvider.select((provider) => provider.snapshot.current),
    );
    if (track == null) return const SizedBox.shrink();

    final l10n =
        AppLocalizations.of(context) ??
        lookupAppLocalizations(const Locale('zh'));
    // 只订阅「当前曲目是否已收藏」：顶栏 / 底栏 / 播放页三处常驻，整份
    // LibraryProvider 的加载态与列表通知不该让心形按钮跟着重建。
    final library = ref.watch(maybeLibraryProvider);
    if (library == null) return const SizedBox.shrink();
    final favorite = ref.watch(
      maybeLibraryProvider.select(
        (provider) =>
            provider?.isFavorite(track.id.sourceKey, track.id.id) ?? false,
      ),
    );
    final heart = FavoriteHeart(favorite: favorite);
    return M3EIconButton(
      variant: M3EIconButtonVariant.standard,
      size: size,
      visualSize: visualSize,
      icon: IconSwap<bool>(
        value: heart.favorite,
        // 与收藏页行内心形同一契约（[FavoriteHeart]）。
        builder: (context, favorite) {
          final current = FavoriteHeart(favorite: favorite);
          return Icon(
            current.icon,
            color: current.color(Theme.of(context).colorScheme),
          );
        },
      ),
      semanticLabel: heart.label(l10n),
      onPressed: () {
        HapticsService.lightImpact();
        // 图标态是成功反馈；失败必须明说，否则按钮看起来「点了没反应」。
        unawaited(
          toggleLibraryFavorite(
            context,
            track,
            feedback: FavoriteFeedback.failureOnly,
          ),
        );
      },
    );
  }
}

/// 标准摘要排布：`[封面] 12 [文本] [+ 尾部槽]`，点击封面或文本进播放页。
///
/// 宿主通过槽位保留自己的版式：顶栏在封面槽里叠应用标志（播放页激活时
/// 交叉淡出），桌面底栏在尾部放收藏按钮；间距与点击语义在这里唯一。
///
/// 点击区走 [M3ETappable] 收口手势与桌面手型光标，不再裸用 GestureDetector；
/// `focusable: false` 让点击不请求焦点（搜索页输入中点击顶栏不会打断输入），
/// `pressedScale: 1` 让顶栏文字不做按压缩放。builder 原样返回排版，不需要
/// hover / press 状态层。
class NowPlayingSummary extends StatelessWidget {
  const NowPlayingSummary({
    super.key,
    required this.cover,
    this.info = const NowPlayingTrackText.bar(),
    this.onTap,
  });

  /// 封面槽（通常是 [NowPlayingCover]；顶栏可在外面叠品牌标志）。
  final Widget cover;

  /// 文本槽；缺省是跟随当前曲目的 [NowPlayingTrackText.bar]。
  final Widget info;

  /// 点击封面/文本进播放页；null = 当前态不可跳转（如播放页已激活）。
  final VoidCallback? onTap;

  /// 封面与文本之间的间距：顶栏 / 底栏同一档。
  static const double _gap = 12;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: M3ETappable(
            onTap: onTap,
            // 点击不抢焦点：搜索输入中点击顶栏不能打断输入；文字也不做
            // 按压缩放（顶栏是信息区，缩放会连带抖动整行）。
            focusable: false,
            pressedScale: 1,
            // 排版原样返回，没有 hover 视觉，不必为指针移动重建整行。
            trackHover: false,
            builder: (context, _) => Row(
              children: [
                cover,
                const SizedBox(width: _gap),
                Expanded(child: info),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

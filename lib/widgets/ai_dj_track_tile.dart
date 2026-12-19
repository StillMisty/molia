import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../domain/models/ai_dj.dart';
import '../domain/models/track.dart';
import '../l10n/app_localizations.dart';
import '../providers/app_providers.dart';
import '../services/haptics.dart';
import '../theme/m3e_context.dart';
import 'responsive.dart';
import 'card_list_surface.dart';
import 'favorite_action.dart';
import 'playing_indicator.dart';
import 'row_actions.dart';
import 'track_artwork.dart';

/// AI 推荐卡（「今日推荐」列表项）：封面 + 歌名/歌手 + AI 理由 + 操作菜单。
///
/// 为什么不用 [TrackRow]：推荐理由是可换行的第二行信息，行高不固定；
/// 表面仍走共享的 [CardListSurface]（M3E 列表规范 + 弹簧 morph），
/// 与全 App 列表保持同一形状语言。
///
/// 操作入口分平台：触摸端行尾常显 ⋮（[RowActionMenuButton]）；桌面端不渲染
/// ⋮，行表面右键在落点弹同一份菜单（[rowActionsAtPointer]）。
/// 收藏收进菜单（与 `TrackMenuTile` 同一契约）：收藏态用「实心 ♥ +
/// 取消收藏」图标 + 文案表达。
class AiDjTrackTile extends ConsumerWidget {
  const AiDjTrackTile({
    super.key,
    required this.index,
    required this.count,
    required this.item,
    required this.onPlay,
    required this.onReplace,
    required this.onNotInterested,
    required this.onMoreLikeThis,
    this.isCurrent = false,
    this.isPlaying = false,
    this.busy = false,
    this.canReplace = true,
    this.replacing = false,
  });

  /// 列表位置（决定卡片静止形状）。
  final int index;
  final int count;

  final ResolvedRecommendation item;

  /// 点整行：播放这一首（已在队列则跳转）。
  final VoidCallback onPlay;

  /// 「换一首」：重新生成并原位替换。
  final VoidCallback onReplace;

  /// 「不感兴趣」：从列表移除（可撤销）。
  final VoidCallback onNotInterested;

  /// 「多来点这种」：加入下一批种子。
  final VoidCallback onMoreLikeThis;

  /// 当前播放曲目（标题走 primary 强调 + 歌名左侧均衡器）。
  final bool isCurrent;

  /// 当前曲目是否正在播放（仅 [isCurrent] 为真时有效）。
  final bool isPlaying;

  /// 队列操作（起播 / 入队）进行中：整行与操作菜单暂时禁用。
  final bool busy;

  /// 是否提供「换一首」：生成中 / 另一次换一首在途时，这条动作真会冲突，
  /// 干脆不构造；其余动作（收藏 / 不感兴趣 / 多来点这种）不受生成影响。
  final bool canReplace;

  /// 该行正在「换一首」：只在本行显示小进度。
  final bool replacing;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final track = item.track;
    final artist = track.artistLabel;
    final reason = item.source.reason;
    final l10n = AppLocalizations.of(context);
    final stateLabel = isCurrent
        ? (isPlaying ? l10n?.nowPlayingSection : l10n?.nowPlayingPaused)
        : null;
    final actions = _aiDjActionMenu(
      ref,
      context,
      item: item,
      canReplace: canReplace,
      onReplace: onReplace,
      onNotInterested: onNotInterested,
      onMoreLikeThis: onMoreLikeThis,
    );

    Widget surface = CardListSurface(
      position: calculateCardPosition(index, count),
      onPressed: busy
          ? null
          : () {
              HapticsService.lightImpact();
              onPlay();
            },
      padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
      semanticLabel: [
        track.title,
        artist,
        reason,
        ?stateLabel,
      ].where((part) => part.isNotEmpty).join(', '),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          TrackArtwork(
            track: track,
            size: 44,
            borderRadius: M3EShapes.radiusMedium,
            memCacheWidth: (44 * MediaQuery.devicePixelRatioOf(context))
                .round(),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (isCurrent) ...[
                      // 与曲目行 / 推荐卡同一口径：播放态内联在歌名左侧，
                      // 不往封面角落叠角徽。
                      AnimatedPlayingIndicator(
                        isPlaying: isPlaying,
                        size: 12,
                        color: scheme.primary,
                      ),
                      const SizedBox(width: 6),
                    ],
                    Flexible(
                      child: Text(
                        track.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: context.typeScale.titleSmall.copyWith(
                          // 强调色只给「正在播放」这一状态。
                          color: isCurrent ? scheme.primary : scheme.onSurface,
                        ),
                      ),
                    ),
                  ],
                ),
                if (artist.isNotEmpty)
                  Text(
                    artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.typeScale.bodySmall.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                if (replacing)
                  Text(
                    AppLocalizations.of(context)!.aiDjReplacing,
                    style: context.typeScale.labelSmall.copyWith(
                      color: scheme.primary,
                    ),
                  ),
                if (reason.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    reason,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: context.typeScale.bodySmall.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
          // 触摸端行尾 ⋮ 常显；桌面端入口是行表面右键，不再渲染 ⋮。
          if (!isDesktopPlatform() && actions.isNotEmpty && !replacing)
            RowActionMenuButton(
              compact: true,
              enabled: !busy,
              semanticLabel: AppLocalizations.of(context)!.aiDjItemActions,
              actions: actions,
            )
          else if (replacing)
            const SizedBox(
              width: 32,
              height: 32,
              child: Center(
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: M3ELoadingIndicator(),
                ),
              ),
            ),
        ],
      ),
    );

    // 桌面：行表面右键在落点弹同一份菜单。生成中（busy）行内操作禁用，
    // 右键与 ⋮ 一致不可开（[RowActionMenuButton.enabled] 的同一语义）。
    final onSecondaryTap = rowActionsAtPointer(context, actions);
    if (!busy && !replacing && onSecondaryTap != null) {
      surface = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onSecondaryTapUp: (details) => onSecondaryTap(details.globalPosition),
        child: surface,
      );
    }
    return surface;
  }
}

/// AI 推荐行的动作定义（触摸端 ⋮ 与桌面右键共用同一份）。
///
/// 为什么是函数而不是包装组件：动作的呈现面分平台（触摸端常显 ⋮ / 桌面
/// 右键落点），动作与回调必须两种入口共用一份。
List<RowAction> _aiDjActionMenu(
  WidgetRef ref,
  BuildContext context, {
  required ResolvedRecommendation item,
  required bool canReplace,
  required VoidCallback onReplace,
  required VoidCallback onNotInterested,
  required VoidCallback onMoreLikeThis,
}) {
  final l10n = AppLocalizations.of(context)!;
  // 订阅收窄到「收藏版本」：菜单只显示收藏开关态，历史写入（每首歌一次）
  // 不应让全部行的菜单重建；Provider 实例用 read 取。
  ref.watch(libraryProvider.select((provider) => provider.favoritesRevision));
  final library = ref.read(libraryProvider);
  final Track track = item.track;
  final heart = FavoriteHeart(
    favorite: library.isFavorite(track.id.sourceKey, track.id.id),
  );
  return [
    RowAction(
      icon: heart.icon,
      label: heart.label(l10n),
      // 菜单点完即关；成功由下次打开菜单时的收藏态表达，失败只能靠提示说明。
      onPressed: () => unawaited(
        toggleLibraryFavorite(
          context,
          track,
          feedback: FavoriteFeedback.failureOnly,
        ),
      ),
    ),
    if (canReplace)
      RowAction(
        icon: Icons.refresh_rounded,
        label: l10n.aiDjReplaceItem,
        onPressed: onReplace,
      ),
    RowAction(
      icon: Icons.auto_awesome_rounded,
      label: l10n.aiDjMoreLikeThis,
      onPressed: onMoreLikeThis,
    ),
    RowAction(
      icon: Icons.visibility_off_rounded,
      label: l10n.aiDjNotInterested,
      onPressed: onNotInterested,
    ),
  ];
}

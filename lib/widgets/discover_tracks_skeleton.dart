import 'dart:math' as math;

import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../theme/m3e_context.dart';
import 'responsive.dart';
import 'detail_page/detail_hero_metrics.dart';
import 'detail_page/detail_cover_header.dart';
import 'detail_page/detail_page_chrome.dart';
import 'row_extent.dart';
import 'skeleton.dart';
import 'track_row.dart';

AppLocalizations _l10n(BuildContext context) =>
    AppLocalizations.of(context) ?? lookupAppLocalizations(const Locale('zh'));

/// 发现详情页（榜单 / 歌单共用）的首屏骨架。
///
/// 为什么不用居中转圈：详情页头部有 96dp 封面，路由切换时它是共享元素的
/// 目标端；转圈态既不承担 Hero，又会让整个页面首屏从零高度跳到完整头部。
/// 这里先按加载完成后的头部 / 曲目行结构铺出骨架，封面用真实数据（含 Hero
/// 与封面 future），未知的副标题 / 简介 / 按钮与曲目行用呼吸块占位。
class DiscoverTracksSkeleton extends StatelessWidget {
  const DiscoverTracksSkeleton({
    super.key,
    required this.title,
    required this.tableColumns,
    this.coverUrl,
    this.coverFuture,
    this.coverHeroTag,
  });

  /// 入口已知的标题（= 页面标题；详情加载完成前也不会变成空白）。
  final String title;

  /// 与加载完成后的列表同一判据：表格档行高 / 行距不同。
  final bool tableColumns;

  /// 入口已知 / 列表缓存的封面。
  final String? coverUrl;

  /// 榜单磁贴的按需封面：不阻塞曲目首屏，解析完成后骨架头部即时更新。
  final Future<String?>? coverFuture;

  /// 与来源卡片相同的 Hero 标签；为空（链接打开）时不参与共享元素。
  final Object? coverHeroTag;

  /// 骨架行数：足够铺满常见手机 / 桌面视口，避免底部露出空白页面。
  static const int _rowCount = 8;

  @override
  Widget build(BuildContext context) {
    final l10n = _l10n(context);
    final cardList = M3ETheme.of(context).listTheme.cardList;
    final type = context.typeScale;
    // 骨架行文字块之间还有 4dp 间距（SkeletonRow）；大字号下真实行高由
    // 两行文本决定，这里补上这段间距，避免固定 extent 比骨架内容矮 4px。
    final skeletonTextHeight =
        scaledLineHeightOf(context, type.bodyLarge) +
        4 +
        scaledLineHeightOf(context, type.bodyMedium);
    final rowExtent = math.max(
      TrackRow.extentOf(context, tableColumns: tableColumns) + cardList.gap,
      skeletonTextHeight + cardList.gap,
    );
    final horizontal = context.horizontalPadding;

    return Semantics(
      container: true,
      label: l10n.loading,
      // 骨架块没有文字内容：读屏只播报「正在加载」，不逐个读占位盒。
      child: ExcludeSemantics(
        child: SkeletonPulse(
          child: CustomScrollView(
            key: const Key('discoverTracksSkeleton'),
            // 加载态不需要回弹 / 下拉；大字号下仍可滚动，不会溢出。
            physics: const ClampingScrollPhysics(),
            slivers: [
              SliverToBoxAdapter(child: _header(context)),
              SliverPadding(
                padding: EdgeInsets.symmetric(horizontal: horizontal),
                sliver: SliverFixedExtentList.builder(
                  itemExtent: rowExtent,
                  itemCount: _rowCount,
                  itemBuilder: (context, index) =>
                      SkeletonRow(gap: cardList.gap),
                ),
              ),
              const SliverToBoxAdapter(child: SizedBox(height: 16)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header(BuildContext context) {
    final metrics = DetailHeroMetrics.of(context);
    final type = context.typeScale;
    final horizontal = detailPageHorizontalPadding(context);
    final subtitleLine = scaledLineHeightOf(context, type.bodySmall);
    final descriptionLine = scaledLineHeightOf(context, type.bodySmall);
    final descriptionBlocks = metrics.descriptionMaxLines <= 1 ? 1 : 2;
    final action = const SkeletonBlock(width: 132, height: 40, radius: 20);

    Widget identity({required bool includeDescription}) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          maxLines: metrics.titleMaxLines,
          overflow: TextOverflow.ellipsis,
          style: type.titleLarge,
        ),
        if (metrics.showSubtitle) ...[
          SizedBox(height: metrics.titleSubtitleGap),
          SkeletonBlock(widthFactor: 0.62, height: subtitleLine),
        ],
        if (includeDescription) ...[
          SizedBox(height: metrics.descriptionTopGap),
          for (var i = 0; i < descriptionBlocks; i++) ...[
            if (i > 0) const SizedBox(height: 6),
            SkeletonBlock(
              widthFactor: i.isEven ? 0.96 : 0.72,
              height: descriptionLine,
            ),
          ],
        ],
      ],
    );

    return Padding(
      padding: metrics.paddingForHorizontal(horizontal),
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (metrics.allowsInlineAction(constraints.maxWidth)) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                _cover(context),
                SizedBox(width: metrics.artworkGap),
                Expanded(child: identity(includeDescription: true)),
                SizedBox(width: metrics.inlineActionGap),
                action,
              ],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _cover(context),
                  SizedBox(width: metrics.artworkGap),
                  Expanded(child: identity(includeDescription: false)),
                ],
              ),
              if (metrics.descriptionMaxLines > 0) ...[
                SizedBox(height: metrics.descriptionTopGap),
                for (var i = 0; i < descriptionBlocks; i++) ...[
                  if (i > 0) const SizedBox(height: 6),
                  SkeletonBlock(
                    widthFactor: i.isEven ? 0.96 : 0.72,
                    height: descriptionLine,
                  ),
                ],
              ],
              SizedBox(height: metrics.actionTopGap),
              action,
            ],
          );
        },
      ),
    );
  }

  Widget _cover(BuildContext context) {
    Widget artwork(String? url) => DetailCoverArtwork(
      coverUrl: url,
      shape: DetailCoverShape.square,
      fallbackIcon: Icons.queue_music_rounded,
      heroTag: coverHeroTag,
    );
    final future = coverFuture;
    if (future == null) return artwork(coverUrl);
    return FutureBuilder<String?>(
      future: future,
      initialData: coverUrl,
      builder: (context, snapshot) => artwork(snapshot.data ?? coverUrl),
    );
  }
}

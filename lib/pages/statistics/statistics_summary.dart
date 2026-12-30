/// 听歌统计页的汇总区：四个数字块、完整播放率 / 跳过率与来源分布。
library;

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../domain/models/play_statistics.dart';
import '../../l10n/app_localizations.dart';
import '../../theme/app_spacing.dart';
import '../../theme/m3e_context.dart';
import '../../widgets/app_card.dart';
import '../../widgets/app_metric_tile.dart';
import '../../widgets/app_section_header.dart';
import '../../widgets/labels/listened_duration.dart';
import '../../widgets/statistics/statistics_layout.dart';
import '../../widgets/statistics/statistics_share_bar.dart';
import '../../widgets/statistics/statistics_share_row.dart';
import 'statistics_models.dart';

/// 汇总数字块 ×4：播放次数 / 时长 / 曲目数 / 起始日期。
class StatisticsSummaryBlocks extends StatelessWidget {
  const StatisticsSummaryBlocks({
    super.key,
    required this.l10n,
    required this.snapshot,
    required this.now,
  });

  final AppLocalizations l10n;
  final ListeningStatisticsSnapshot? snapshot;

  /// 统计窗口的当前时刻：紧凑日期按它判断是否跨年，不另读墙钟。
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final data = snapshot;
    if (data == null) return const SizedBox.shrink();
    final summary = data.summary;
    final firstPlayedAt = summary.firstPlayedAt;
    final scheme = Theme.of(context).colorScheme;
    // 常规卡片 + 语义图标：不规则形状只留在热力图格子/空态/徽标等
    // 真正需要表现力的地方，汇总统计保持克制。
    final blocks = <Widget>[
      AppMetricTile(
        icon: Icons.headphones_rounded,
        iconColor: scheme.primary,
        value: '${summary.qualifiedPlayCount}',
        label: l10n.statsPlays,
      ),
      AppMetricTile(
        icon: Icons.schedule_rounded,
        iconColor: scheme.secondary,
        value: formatListenedDuration(l10n, summary.totalListenedMs),
        label: l10n.statsListened,
      ),
      AppMetricTile(
        icon: Icons.library_music_rounded,
        iconColor: scheme.tertiary,
        value: '${summary.uniqueTrackCount}',
        label: l10n.statsTracks,
      ),
      AppMetricTile(
        icon: Icons.calendar_month_rounded,
        iconColor: scheme.onSurfaceVariant,
        value: firstPlayedAt == null
            ? '—'
            : formatCompactStatisticsDate(firstPlayedAt, now: now),
        label: l10n.statsSince,
      ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final contentWidth = constraints.hasBoundedWidth
            ? constraints.maxWidth
            : double.infinity;
        final columns = statisticsSummaryGridColumnsForWidth(contentWidth);
        if (columns == 4) return _row(blocks);
        if (columns == 1) {
          return Column(
            children: [
              for (final block in blocks) ...[
                if (block != blocks.first)
                  const SizedBox(height: AppSpacing.md),
                block,
              ],
            ],
          );
        }
        return Column(
          children: [
            _row(blocks.sublist(0, 2)),
            const SizedBox(height: AppSpacing.md),
            _row(blocks.sublist(2, 4)),
          ],
        );
      },
    );
  }

  static Widget _row(List<Widget> blocks) {
    // 每张卡已有同一 minHeight（随字号增长）且标签单行省略，无需
    // IntrinsicHeight 对整棵卡片子树做额外一遍 dry layout。
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final block in blocks) ...[
          if (block != blocks.first) const SizedBox(width: AppSpacing.md),
          Expanded(child: block),
        ],
      ],
    );
  }
}

/// 指标行：完整播放率 / 跳过率 / 来源分布。
class StatisticsMetricsSection extends StatelessWidget {
  const StatisticsMetricsSection({
    super.key,
    required this.l10n,
    required this.snapshot,
    required this.sourceName,
  });

  final AppLocalizations l10n;
  final ListeningStatisticsSnapshot? snapshot;
  final String Function(String sourceKey) sourceName;

  @override
  Widget build(BuildContext context) {
    final data = snapshot;
    if (data == null) return const SizedBox.shrink();
    final summary = data.summary;
    final cards = [
      StatisticsRateCard(
        title: l10n.statsCompleteRate,
        value: summary.completionRate,
      ),
      StatisticsRateCard(title: l10n.statsSkipRate, value: summary.skipRate),
      _SourcesCard(l10n: l10n, sources: data.sources, sourceName: sourceName),
    ];
    return LayoutBuilder(
      builder: (context, constraints) {
        final contentWidth = constraints.hasBoundedWidth
            ? constraints.maxWidth
            : double.infinity;
        if (contentWidth >= kStatisticsMetricsWideMinContentWidth) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final card in cards) ...[
                if (card != cards.first) const SizedBox(width: AppSpacing.md),
                Expanded(child: card),
              ],
            ],
          );
        }
        return Column(
          children: [
            for (final card in cards) ...[
              if (card != cards.first) const SizedBox(height: AppSpacing.md),
              card,
            ],
          ],
        );
      },
    );
  }
}

/// 指标卡：百分比 + 细进度条。
class StatisticsRateCard extends StatelessWidget {
  const StatisticsRateCard({
    super.key,
    required this.title,
    required this.value,
  });

  final String title;
  final double value;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AppCard(
      role: AppCardRole.quiet,
      padding: AppCardPadding.standard,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AppSectionHeader(
            title: title,
            role: AppSectionHeaderRole.settings,
            padding: EdgeInsets.zero,
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            '${(value * 100).round()}%',
            style: context.typeScale.headlineSmall,
          ),
          const SizedBox(height: AppSpacing.md),
          StatisticsShareBar(
            share: value.clamp(0, 1),
            background: scheme.surfaceContainerHighest,
            color: scheme.primary,
          ),
        ],
      ),
    );
  }
}

class _SourcesCard extends StatelessWidget {
  const _SourcesCard({
    required this.l10n,
    required this.sources,
    required this.sourceName,
  });

  final AppLocalizations l10n;
  final List<SourceListened> sources;
  final String Function(String sourceKey) sourceName;

  @override
  Widget build(BuildContext context) {
    final maxListened = sources.fold<int>(
      0,
      (max, entry) => math.max(max, entry.listenedMs),
    );
    return AppCard(
      role: AppCardRole.quiet,
      padding: AppCardPadding.standard,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AppSectionHeader(
            title: l10n.statsSources,
            role: AppSectionHeaderRole.settings,
            padding: EdgeInsets.zero,
          ),
          const SizedBox(height: AppSpacing.sm),
          for (var i = 0; i < sources.length; i++) ...[
            if (i > 0) const SizedBox(height: AppSpacing.sm),
            StatisticsShareRow(
              label: sourceName(sources[i].sourceKey),
              share: maxListened <= 0 ? 0 : sources[i].listenedMs / maxListened,
              valueText: formatListenedDuration(l10n, sources[i].listenedMs),
            ),
          ],
        ],
      ),
    );
  }
}

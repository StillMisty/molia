/// 共享状态行 / 状态头：诊断、同步日志、账号与说明类只读行共用。
///
/// 表面形状仍由 [CardListSurface] + [SettingsRowPosition] 下发，高度 / 图标槽 /
/// 标题字阶 / 行尾间距 / 禁用透明度与语义色调与设置行同一套口径；紧凑密度
/// 专供日志等高密度行（44/48dp、32dp 槽 + 20dp 图标）。
library;

import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../card_list_surface.dart';
import 'tiles/settings_tiles_support.dart';

/// 状态行密度：标准设置行 56/72dp + 40dp 图标槽；紧凑日志行 44/48dp +
/// 32dp 图标槽（20dp 图标）。
enum SettingsStatusDensity { standard, compact }

/// 紧凑日志行内边距。
const EdgeInsets kSettingsCompactRowPadding = EdgeInsets.symmetric(
  horizontal: 12,
  vertical: 4,
);

/// 紧凑图标槽与外框高度。
const double kSettingsCompactIconSlot = 32.0;
const double kSettingsCompactIconSize = 20.0;
const double kSettingsCompactRowMinHeight = 44.0;
const double kSettingsCompactRowSubtitleMinHeight = 48.0;

const double _statusLeadGap = 12.0;

/// 共享状态行：行表面 / 行高 / 图标槽 / 标题副标题 / 行尾间距 / 禁用透明度 /
/// 语义 tone 的唯一实现。
///
/// [onPressed] 为 null 时是只读行；可点行由调用方显式给 [trailing]（例如
/// [SettingsStatusChevron] 表示可查看详情），动作行（重试 / 扫描 / 重试清理）
/// 不传 chevron，避免伪装成导航。
class SettingsStatusRow extends StatelessWidget {
  const SettingsStatusRow({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle = '',
    this.meta,
    this.trailing,
    this.footer,
    this.onPressed,
    this.enabled = true,
    this.isDestructive = false,
    this.selected = false,
    this.tone = SettingsInfoTone.neutral,
    this.density = SettingsStatusDensity.standard,
    this.subtitleColor,
    this.semanticLabel,
    this.titleMaxLines = 1,
    this.subtitleMaxLines = 2,
  });

  final IconData icon;
  final String title;
  final String subtitle;

  /// 标题上方的次要元信息（日志时间 / 级别 / logger 等），单行省略。
  final String? meta;

  /// 行尾附加内容；可查看详情的行用 [SettingsStatusChevron]。
  final Widget? trailing;

  /// 标题区下方的自定义内容（如输入框行），与行同表面同内边距。
  final Widget? footer;

  final VoidCallback? onPressed;
  final bool enabled;
  final bool isDestructive;
  final bool selected;
  final SettingsInfoTone tone;
  final SettingsStatusDensity density;
  final Color? subtitleColor;
  final String? semanticLabel;

  /// 标题行数上限；null 表示不截断（段落说明行）。
  final int? titleMaxLines;

  /// 副标题行数上限；null 表示不截断。
  final int? subtitleMaxLines;

  bool get _compact => density == SettingsStatusDensity.compact;

  @override
  Widget build(BuildContext context) {
    final label =
        semanticLabel ??
        [
          if (meta != null && meta!.isNotEmpty) meta!,
          title,
          if (subtitle.isNotEmpty) subtitle,
        ].join(', ');
    final scheme = M3ETheme.of(context).colorScheme;
    final toneColors = settingsToneColors(context, tone);
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          crossAxisAlignment: _compact
              ? CrossAxisAlignment.start
              : CrossAxisAlignment.center,
          children: [
            SettingsTileIcon(
              icon: icon,
              isDestructive: isDestructive,
              size: _compact ? kSettingsCompactIconSlot : 40,
              iconSize: _compact ? kSettingsCompactIconSize : null,
              containerColor:
                  toneColors.container ??
                  (selected ? scheme.secondaryContainer : null),
              foregroundColor:
                  toneColors.foreground ??
                  (selected ? scheme.onSecondaryContainer : null),
            ),
            const SizedBox(width: _statusLeadGap),
            Expanded(
              child: _StatusLabel(
                meta: meta,
                title: title,
                subtitle: subtitle,
                isDestructive: isDestructive,
                compact: _compact,
                subtitleColor: subtitleColor ?? toneColors.text,
                titleMaxLines: titleMaxLines,
                subtitleMaxLines: subtitleMaxLines,
              ),
            ),
            if (trailing != null) ...[
              const SizedBox(width: kSettingsSmallSpacing),
              trailing!,
            ],
          ],
        ),
        if (footer != null) ...[
          const SizedBox(height: kSettingsSmallSpacing),
          footer!,
        ],
      ],
    );
    final insetContent = _compact
        ? ConstrainedBox(
            constraints: BoxConstraints(
              minHeight:
                  (subtitle.isNotEmpty || (meta?.isNotEmpty ?? false)
                      ? kSettingsCompactRowSubtitleMinHeight
                      : kSettingsCompactRowMinHeight) -
                  kSettingsCompactRowPadding.vertical,
            ),
            child: content,
          )
        : SettingsRowContent(
            hasSubtitle: subtitle.isNotEmpty || (meta?.isNotEmpty ?? false),
            child: content,
          );
    return CardListSurface(
      position: SettingsRowPosition.of(context),
      padding: _compact ? kSettingsCompactRowPadding : kSettingsRowPadding,
      semanticLabel: label,
      selected: selected,
      onPressed: enabled ? onPressed : null,
      child: Opacity(
        opacity: enabled ? 1.0 : kSettingsDisabledOpacity,
        child: insetContent,
      ),
    );
  }
}

class _StatusLabel extends StatelessWidget {
  const _StatusLabel({
    required this.meta,
    required this.title,
    required this.subtitle,
    required this.isDestructive,
    required this.compact,
    required this.subtitleColor,
    required this.titleMaxLines,
    required this.subtitleMaxLines,
  });

  final String? meta;
  final String title;
  final String subtitle;
  final bool isDestructive;
  final bool compact;
  final Color? subtitleColor;
  final int? titleMaxLines;
  final int? subtitleMaxLines;

  @override
  Widget build(BuildContext context) {
    final m3e = M3ETheme.of(context);
    final secondary = subtitleColor ?? m3e.colorScheme.onSurfaceVariant;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (meta != null && meta!.isNotEmpty) ...[
          Text(
            meta!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: m3e.typeScale.bodySmall.copyWith(
              color: m3e.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 2),
        ],
        Text(
          title,
          maxLines: titleMaxLines,
          overflow: titleMaxLines == null ? null : TextOverflow.ellipsis,
          style: (compact ? m3e.typeScale.bodyMedium : m3e.typeScale.bodyLarge)
              .copyWith(
                color: isDestructive
                    ? m3e.colorScheme.error
                    : m3e.colorScheme.onSurface,
              ),
        ),
        if (subtitle.isNotEmpty) ...[
          const SizedBox(height: 2),
          Text(
            subtitle,
            maxLines: subtitleMaxLines,
            overflow: subtitleMaxLines == null ? null : TextOverflow.ellipsis,
            style: m3e.typeScale.bodySmall.copyWith(color: secondary),
          ),
        ],
      ],
    );
  }
}

/// 非行表面的状态头：卡片内 / 弹层头部的图标 + 标题 + 副标题块。
///
/// 图标槽与图标尺寸与标准状态行同源（40dp 圆角底 + 20/24dp 字形），
/// 不额外套 [CardListSurface]，避免在 [AppCard] / 弹层里形成重复嵌套卡片。
class SettingsStatusHeader extends StatelessWidget {
  const SettingsStatusHeader({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    this.tone = SettingsInfoTone.neutral,
    this.liveRegion = false,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final SettingsInfoTone tone;
  final bool liveRegion;

  @override
  Widget build(BuildContext context) {
    final m3e = M3ETheme.of(context);
    final toneColors = settingsToneColors(context, tone);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SettingsTileIcon(
          icon: icon,
          containerColor: toneColors.container,
          foregroundColor: toneColors.foreground,
        ),
        const SizedBox(width: _statusLeadGap),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Semantics(
                liveRegion: liveRegion,
                child: Text(
                  title,
                  style: m3e.typeScale.titleMedium.copyWith(
                    color: m3e.colorScheme.onSurface,
                  ),
                ),
              ),
              if (subtitle.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  subtitle,
                  style: m3e.typeScale.bodySmall.copyWith(
                    color: m3e.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// 可查看详情行的统一 chevron（20dp，onSurfaceVariant）。
class SettingsStatusChevron extends StatelessWidget {
  const SettingsStatusChevron({super.key});

  @override
  Widget build(BuildContext context) {
    return Icon(
      Icons.chevron_right_rounded,
      size: kSettingsTileActionSize,
      color: M3ETheme.of(context).colorScheme.onSurfaceVariant,
    );
  }
}

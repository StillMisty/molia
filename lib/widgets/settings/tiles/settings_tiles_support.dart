/// 设置行共享骨架与分组容器（M3E 列表规范）。
///
/// 分组 / 行形状 / 图标底 / 标题排布只在这里演进；各 tile 只补自己的行尾
/// 控件与交互，避免同一页出现不同图标尺寸、行尾间距或禁用透明度。
library;

import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../../app_section_header.dart';
import '../../../theme/app_spacing.dart';
import '../../responsive.dart';
import '../../card_list_surface.dart';
import '../../m3e_page_route.dart';
import '../../../providers/app_providers.dart';
import '../../../services/haptics.dart';
import '../../../services/notification_service.dart';
import '../../../theme/app_semantic_colors.dart';
import '../../../theme/motion_policy.dart';

/// 设置信息行的语义色调：状态不只靠默认的中性 `secondaryContainer` 图标底。
///
/// `neutral` 保持既有观感（图标底 `secondaryContainer`、副标题默认次要文本色）；
/// `success` / `warning` / `error` 使用成对语义容器与前景色；`muted` 用于跳过 /
/// 未检查等「无状态」信息。调用方也可显式传 `subtitleColor` 覆盖副标题色。
enum SettingsInfoTone { neutral, success, warning, error, muted }

/// 设置页统一间距常量。
const double kSettingsPadding = 16.0;
const double kSettingsSectionSpacing = 24.0;
const double kSettingsElementSpacing = 16.0;
const double kSettingsSmallSpacing = 8.0;

/// 设置滚动正文底部统一留白（给底部系统手势与卡片投影留空间）。
const double kSettingsScrollBottomPadding = AppSpacing.xxl;

/// 设置行禁用态统一透明度；不在各 tile 里重复魔法值。
const double kSettingsDisabledOpacity = 0.45;

/// 设置行统一内边距（标签行 / 复合行同用；行高 token 的计算基准）。
const EdgeInsets kSettingsRowPadding = EdgeInsets.symmetric(
  horizontal: 12,
  vertical: 8,
);

/// 设置行首图标宽度（与 [SettingsTileIcon] 的 40dp 方块一致）。
const double kSettingsTileIconWidth = 40.0;

/// 行首图标与标题间距。
const double _settingsTileLeadGap = 12.0;

/// 标题与行尾动作的最小间距。
const double _settingsTileTrailingGap = 8.0;

/// 设置行尾动作与标题并排时，标题至少保留的可读宽度。
///
/// 低于该值时（如 222×350 紧凑小窗或 200% 字号）把行尾字段/动作换到标题
/// 下方独占一行，避免固定宽下拉把标题挤没或直接横向溢出。
const double kSettingsTileMinTitleWidth = 64.0;

/// 行内可用宽（已扣卡片内边距）是否能同时容纳行首图标、最小标题宽与行尾
/// 动作；只做纯宽度推导，不含平台/字号分支。
bool settingsRowFitsSideBySide({
  required double availableWidth,
  required double trailingWidth,
}) {
  final titleWidth =
      availableWidth -
      kSettingsTileIconWidth -
      _settingsTileLeadGap -
      _settingsTileTrailingGap -
      trailingWidth;
  return titleWidth >= kSettingsTileMinTitleWidth;
}

/// 行尾动作图标（chevron / 编辑）的统一尺寸。
const double kSettingsTileActionSize = 20.0;

/// 在设置弹层内部打开子页（不新开弹层）。
///
/// 设置弹层壳（`settings_sheet.dart`）内部有一层 Navigator：这里 push 到
/// 最近一层 Navigator，弹层内使用时即为设置内部导航（返回键先退子页、再关
/// 弹层）；独立挂载（测试等）时等价普通页面 push。
Future<T?> openSettingsSubPage<T>(BuildContext context, Widget page) {
  return Navigator.of(context).push<T>(M3EPageRoute<T>(builder: (_) => page));
}

/// 设置弹层内 dialog 的统一宽度（弹层窄于屏幕，弹窗跟随弹层宽度）。
double settingsDialogWidth(BuildContext context) {
  return math.min(
    MediaQuery.sizeOf(context).width * 0.9,
    context.layoutType(ResponsivePageType.modal).modalWidth,
  );
}

/// 统一提示出口：优先走注入的 [NotificationService]；独立挂载 / 测试未注入
/// 时回退到局部 `M3ESnackbar`，避免页面各自散落调用与静默丢失。
void showAppMessage(
  BuildContext context,
  WidgetRef ref,
  String message, {
  bool error = false,
  bool success = false,
}) {
  showAppMessageWith(
    context,
    ref.read(maybeNotificationServiceProvider),
    message,
    error: error,
    success: success,
  );
}

/// 已解析提示出口时使用（在 await 之前取好 [NotificationService]，避免
/// 弹层 / 异步回调之后 context 失效）；未注入服务时同样回退局部 Snackbar。
void showAppMessageWith(
  BuildContext context,
  NotificationService? notifications,
  String message, {
  bool error = false,
  bool success = false,
}) {
  if (notifications == null) {
    if (!context.mounted) return;
    M3ESnackbar.show(context, message: message);
    return;
  }
  if (error) {
    notifications.showErrorSnackBar(message);
  } else if (success) {
    notifications.showSuccessSnackBar(message);
  } else {
    notifications.showSnackBar(message);
  }
}

/// 分段行位置：由 [SettingsSectionCard] 按子项下标下发（M3E 列表卡片形状：
/// 内行 4dp / 首末外侧 16dp）。子项自行构造时缺省为 single。
class SettingsRowPosition extends InheritedWidget {
  const SettingsRowPosition({
    super.key,
    required this.position,
    required super.child,
  });

  final M3ECardPosition position;

  static M3ECardPosition of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<SettingsRowPosition>()
          ?.position ??
      M3ECardPosition.single;

  @override
  bool updateShouldNotify(SettingsRowPosition oldWidget) =>
      oldWidget.position != position;
}

/// 设置分组：标题 + 分段卡片行（M3E 列表规范：行间 `cardList.gap`）。
///
/// 行表面由各 tile 经 [CardListSurface] 自绘（形状按分组内位置：内行 4dp、
/// 首末外侧 16dp；hover 12dp、press 16dp，形状走 spatial 弹簧）。
/// [footer] 是卡片下方的分组说明（如排序规则、空态引导），由调用方给文案。
class SettingsSectionCard extends StatelessWidget {
  const SettingsSectionCard({
    super.key,
    this.title,
    required this.children,
    this.footer,
  });

  final String? title;
  final List<Widget> children;

  /// 卡片下方的说明文字（[SettingsSectionHint] 或任意组件）。
  final Widget? footer;

  @override
  Widget build(BuildContext context) {
    if (children.isEmpty && footer == null) return const SizedBox.shrink();
    final m3e = M3ETheme.of(context);
    final gap = m3e.listTheme.cardList.gap;
    // 条件行（[SettingsReveal]）隐藏时高度为 0，但仍是树上的一个子项：形状
    // 计算必须只数可见行，否则隐藏的末行会让上一条可见行停留在「内行」
    // 4dp 圆角，卡片底部看起来是断的。
    final visible = [
      for (final child in children)
        child is SettingsReveal ? child.visible : true,
    ];
    final visibleCount = visible.where((show) => show).length;
    var visibleIndex = 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (title != null) ...[
          AppSectionHeader(
            title: title!,
            role: AppSectionHeaderRole.settings,
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.xs,
              0,
              AppSpacing.xs,
              kSettingsSmallSpacing,
            ),
          ),
        ],
        for (var i = 0; i < children.length; i++)
          if (visible[i]) ...[
            if (visibleIndex > 0) SizedBox(height: gap),
            SettingsRowPosition(
              position: calculateCardPosition(visibleIndex++, visibleCount),
              child: children[i],
            ),
          ] else
            // 隐藏的条件行不占行位 / 行距，只保留自身的高度动画（收为 0）。
            children[i],
        if (footer != null) ...[
          const SizedBox(height: kSettingsSmallSpacing),
          footer!,
        ],
      ],
    );
  }
}

/// 分组说明文字：卡片下方的次要文本（排序规则 / 空态引导等）。
class SettingsSectionHint extends StatelessWidget {
  const SettingsSectionHint({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final m3e = M3ETheme.of(context);
    final theme = Theme.of(context);
    return Text(
      text,
      style: m3e.typeScale.bodySmall.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
  }
}

/// 分段卡片行容器（M3E 列表规范：行间 `cardList.gap`，行首末外侧 16dp）。
///
/// 用于「一个分组内多行由同一个 widget 产出」的场景（如一个 Selector 里
/// 的多行）；直接作为 [SettingsSectionCard] 子项的行由分组统一下发行形状。
///
/// 行形状必须在这里逐行下发：外层分组只看到「一个子项」（position=single），
/// 不覆盖的话整组都会按 single 画成四角 16dp，与其它分组的首末 16dp /
/// 内行 4dp 不一致（回归见 settings_choice_row_test）。
class SettingsRows extends StatelessWidget {
  const SettingsRows({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final gap = M3ETheme.of(context).listTheme.cardList.gap;
    // 与 [SettingsSectionCard] 同口径：隐藏的条件行不数进行形状，否则同一
    // 张卡内会出现「上一条可见行内圆角、下一条却按末行画」的错位。
    final visible = [
      for (final child in children)
        child is SettingsReveal ? child.visible : true,
    ];
    final visibleCount = visible.where((show) => show).length;
    var visibleIndex = 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < children.length; i++)
          if (visible[i]) ...[
            if (visibleIndex > 0) SizedBox(height: gap),
            SettingsRowPosition(
              position: calculateCardPosition(visibleIndex++, visibleCount),
              child: children[i],
            ),
          ] else
            children[i],
      ],
    );
  }
}

/// 设置行统一高度（M3E 列表 token）：有副标题取
/// `M3EListItemTheme.twoLineHeight`（72dp）、无取 `minHeight`（56dp）。
///
/// 副标题封顶 2 行（见 [SettingsTileLabel]），行高不再随文案长度在
/// 56–158dp 之间漂移；内容在行内垂直居中（Row 默认 crossAxisAlignment）。
///
/// 这里只管下限：挂了进度条的行（[SettingsInfoTile.progress]）会多一行、
/// 自然超过 token，属预期。
class SettingsRowContent extends StatelessWidget {
  const SettingsRowContent({
    super.key,
    required this.hasSubtitle,
    required this.child,
  });

  final bool hasSubtitle;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final item = M3ETheme.of(context).listTheme.item;
    // 行高 token 含行内边距：这里约束的是内边距之内的内容高度
    // （内容在行内垂直居中，图标 40dp 正好撑满无副标题档）。
    final double token = hasSubtitle ? item.twoLineHeight : item.minHeight;
    return ConstrainedBox(
      constraints: BoxConstraints(
        minHeight: token - kSettingsRowPadding.vertical,
      ),
      child: child,
    );
  }
}

/// 解析设置语义色调的成对色：图标容器 / 前景与副标题文本色。
///
/// 复用 [SettingsInfoTone] 的 neutral / success / warning / error / muted 五档，
/// 供 [SettingsTileRow] 与状态行 / 状态头共用同一套 `AppSemanticColors` /
/// `scheme.error` 配对，不在各页手写状态色。
({Color? container, Color? foreground, Color? text}) settingsToneColors(
  BuildContext context,
  SettingsInfoTone tone,
) {
  final scheme = M3ETheme.of(context).colorScheme;
  final semantic = AppSemanticColors.of(context);
  return switch (tone) {
    SettingsInfoTone.neutral => (container: null, foreground: null, text: null),
    SettingsInfoTone.success => (
      container: semantic.successContainer,
      foreground: semantic.onSuccessContainer,
      text: semantic.success,
    ),
    SettingsInfoTone.warning => (
      container: semantic.warningContainer,
      foreground: semantic.onWarningContainer,
      text: semantic.warning,
    ),
    SettingsInfoTone.error => (
      container: scheme.errorContainer,
      foreground: scheme.onErrorContainer,
      text: scheme.error,
    ),
    SettingsInfoTone.muted => (
      container: scheme.surfaceContainerHigh,
      foreground: scheme.onSurfaceVariant,
      text: scheme.onSurfaceVariant,
    ),
  };
}

/// 设置行公共骨架：图标 + 标题/副标题 + 行尾动作。
///
/// Nav / Switch / Info / Value / ColorValue / Copy 只负责各自的 trailing，
/// 行表面、行高、图标、左右间距与禁用态在这里统一；避免同一页里出现不同
/// 的图标尺寸、行尾间距或禁用透明度。
class SettingsTileRow extends StatelessWidget {
  const SettingsTileRow({
    super.key,
    this.icon,
    required this.title,
    required this.subtitle,
    required this.onPressed,
    this.trailing,
    this.progress,
    this.enabled = true,
    this.isDestructive = false,
    this.selected = false,
    this.tone = SettingsInfoTone.neutral,
    this.subtitleColor,
    this.semanticLabel,
    this.flexibleTrailing = false,
  });

  /// 行首 40dp 图标；null = 不占图标槽（如单选弹层里只保留行尾对勾的选项）。
  final IconData? icon;
  final String title;
  final String subtitle;
  final VoidCallback? onPressed;
  final Widget? trailing;
  final Widget? progress;
  final bool enabled;
  final bool isDestructive;

  /// 选中态：底色取主题 selectedColor、形状取 16dp（单选弹层 / 录制态）。
  final bool selected;

  /// 状态语义色调；缺省 `neutral` 与旧行为一致。
  final SettingsInfoTone tone;
  final Color? subtitleColor;
  final String? semanticLabel;

  /// 行尾按可收缩 flex 子项布局（如录制态的组合文本），默认按固有宽度排。
  final bool flexibleTrailing;

  @override
  Widget build(BuildContext context) {
    final label =
        semanticLabel ?? (subtitle.isEmpty ? title : '$title, $subtitle');
    final scheme = M3ETheme.of(context).colorScheme;
    final toneColors = settingsToneColors(context, tone);
    return CardListSurface(
      position: SettingsRowPosition.of(context),
      padding: kSettingsRowPadding,
      semanticLabel: label,
      selected: selected,
      onPressed: enabled ? onPressed : null,
      child: Opacity(
        opacity: enabled ? 1.0 : kSettingsDisabledOpacity,
        child: SettingsRowContent(
          hasSubtitle: subtitle.isNotEmpty,
          child: Row(
            children: [
              if (icon != null) ...[
                SettingsTileIcon(
                  icon: icon!,
                  isDestructive: isDestructive,
                  containerColor:
                      toneColors.container ??
                      (selected ? scheme.secondaryContainer : null),
                  foregroundColor:
                      toneColors.foreground ??
                      (selected ? scheme.onSecondaryContainer : null),
                ),
                const SizedBox(width: _settingsTileLeadGap),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SettingsTileLabel(
                      title: title,
                      subtitle: subtitle,
                      isDestructive: isDestructive,
                      subtitleColor: subtitleColor ?? toneColors.text,
                    ),
                    if (progress != null) ...[
                      const SizedBox(height: 6),
                      progress!,
                    ],
                  ],
                ),
              ),
              if (trailing != null) ...[
                const SizedBox(width: kSettingsSmallSpacing),
                if (flexibleTrailing) Flexible(child: trailing!) else trailing!,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 行首区：图标底 + 标题/副标题（值类型行共用）。
///
/// 内部用 [Expanded] 吃掉剩余宽度把尾部控件推到行尾，因此放在 `Row` 里时
/// 调用方必须再用 `Expanded` 包一层（非 flex 子项拿到的是无界约束）。
///
/// 公开给需要自绘行内容的页面（如音源管理页的状态行）：与内置行共用同一
/// 套图标底 / 排版 / 间距，避免页面各写一份。
class SettingsTileLead extends StatelessWidget {
  const SettingsTileLead({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
  });

  final IconData icon;
  final String title;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        SettingsTileIcon(icon: icon, isDestructive: false),
        const SizedBox(width: _settingsTileLeadGap),
        Expanded(
          child: SettingsTileLabel(title: title, subtitle: subtitle ?? ''),
        ),
      ],
    );
  }
}

/// 设置行统一图标底：40dp 圆角块。
///
/// 中性设置项使用低强调底（`surfaceContainerHigh` + `onSurfaceVariant`），
/// 不用整屏实心 `secondaryContainer` 方块抢视线；只有语义状态（[tone]）
/// 或危险操作用成对状态容器 / 前景色，[containerColor] / [foregroundColor]
/// 供页面自绘行显式覆盖。
class SettingsTileIcon extends StatelessWidget {
  const SettingsTileIcon({
    super.key,
    required this.icon,
    this.isDestructive = false,
    this.containerColor,
    this.foregroundColor,
    this.size = 40,
    this.iconSize,
  });

  final IconData icon;
  final bool isDestructive;
  final Color? containerColor;
  final Color? foregroundColor;

  /// 图标槽边长（标准设置行 40dp，高密度日志行 32dp）。
  final double size;

  /// 图标字形尺寸；null 时由默认 Icon 尺寸决定（标准行）或与紧凑槽配套。
  final double? iconSize;

  @override
  Widget build(BuildContext context) {
    // 同目录约定：设置行统一消费 M3ETheme 色板（与 material Theme 的
    // ColorScheme 是两套容器色，混用会出现同屏两种色阶）。
    final scheme = M3ETheme.of(context).colorScheme;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color:
            containerColor ??
            (isDestructive
                ? scheme.errorContainer
                : scheme.surfaceContainerHigh),
        borderRadius: M3EShapes.radiusMedium,
      ),
      child: Icon(
        icon,
        size: iconSize,
        color:
            foregroundColor ??
            (isDestructive ? scheme.onErrorContainer : scheme.onSurfaceVariant),
      ),
    );
  }
}

/// 条件行展开 / 收起：高度动画（减弱动效时零时长）。
///
/// 用于「开关打开才出现」的从属设置行（自定义色、省流子项、配置表单等）：
/// 直接 `if` 插拔会让卡片高度硬跳一帧，包一层后行出现 / 消失有连续过渡。
/// 隐藏时仍占一个列表槽位（不改变其它行的卡内形状），高度收为 0。
class SettingsReveal extends StatelessWidget {
  const SettingsReveal({super.key, required this.visible, required this.child});

  final bool visible;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AnimatedSize(
      duration: effectDurationOf(context, M3EMotion.short4),
      curve: M3EMotion.emphasizedDecelerate,
      alignment: Alignment.topCenter,
      child: visible ? child : const SizedBox(width: double.infinity),
    );
  }
}

/// 确认弹层里的危险动作按钮：text 形态 + `error` 文字色。
///
/// 破坏性操作（清空统计 / 删除脚本 / 重置绑定 / 清空配置）不放 `filled`
/// 主色：主色是「推荐动作」，这里推荐的是取消。取消用普通 `M3EButton.text`，
/// 危险动作并排在后、视觉上明确是错误色。
Widget settingsDestructiveAction(
  BuildContext context, {
  Key? key,
  required VoidCallback onPressed,
  required String label,
}) {
  final m3e = M3ETheme.of(context);
  return M3EButton.text(
    key: key,
    onPressed: () {
      HapticsService.mediumImpact();
      onPressed();
    },
    child: Text(
      label,
      style: m3e.typeScale.labelLarge.copyWith(color: m3e.colorScheme.error),
    ),
  );
}

/// 设置行统一标题/副标题排布（排版走 M3E typeScale，不写死字号字重）。
///
/// 标题 1 行省略 + 副标题 2 行封顶省略：长副标题不再把行撑到 3 行/158dp，
/// 行高由 [SettingsRowContent] 统一（有/无副标题 72/56dp）。
class SettingsTileLabel extends StatelessWidget {
  const SettingsTileLabel({
    super.key,
    required this.title,
    required this.subtitle,
    this.isDestructive = false,
    this.subtitleColor,
  });

  final String title;
  final String subtitle;
  final bool isDestructive;

  /// 副标题颜色覆盖（状态色增强；null = 默认次要文本色）。
  final Color? subtitleColor;

  @override
  Widget build(BuildContext context) {
    final m3e = M3ETheme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: m3e.typeScale.bodyLarge.copyWith(
            color: isDestructive
                ? m3e.colorScheme.error
                : m3e.colorScheme.onSurface,
          ),
        ),
        if (subtitle.isNotEmpty)
          Text(
            subtitle,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: m3e.typeScale.bodySmall.copyWith(
              color: subtitleColor ?? m3e.colorScheme.onSurfaceVariant,
            ),
          ),
      ],
    );
  }
}

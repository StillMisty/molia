import 'dart:math' as math;

import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../domain/models/source.dart' show SourceDescriptor;
import '../l10n/app_localizations.dart';
import 'clamped_menu.dart';
import 'channel_picker.dart';

AppLocalizations _l10n(BuildContext context) =>
    AppLocalizations.of(context) ?? lookupAppLocalizations(const Locale('zh'));

const double _triggerChromeWidth = 56;
const double _menuItemChromeWidth = 48;
const double _menuSelectedCheckWidth = 28;
const double _widthSlack = 2;

/// 紧凑触发按钮视觉宽度：仅图标 + 展开箭头，不参与字号缩放。
const double libraryChannelCompactTriggerWidth = 40;

/// 紧凑触发按钮外层槽 / 命中区宽度：视觉仍 40dp，外层撑到 48dp 触控目标。
const double libraryChannelCompactTriggerSlotWidth = 48;

double _measureTextWidth(BuildContext context, String text, TextStyle style) {
  final painter = TextPainter(
    text: TextSpan(text: text, style: style),
    maxLines: 1,
    textDirection: Directionality.of(context),
    textScaler: MediaQuery.textScalerOf(context),
  )..layout();
  final width = painter.width;
  painter.dispose();
  return width;
}

/// 渠道选择器按当前渠道名与字号需要的自然宽度（不含 maxWidth 夹取）。
///
/// 与 [ChannelPicker._fieldWidth] 同一口径：发现页顶栏据此判断给 tab
/// 文案留出的槽位是否足够，避免把完整渠道名挤成紧凑图标。
double libraryChannelSelectorNaturalWidth(
  BuildContext context, {
  required List<SourceDescriptor> channels,
  required String selectedKey,
}) {
  final entries = _enabledOf(channels);
  if (entries.length < 2) return 0;
  final m3e = M3ETheme.of(context);
  final selected = entries.firstWhere(
    (channel) => channel.key == selectedKey,
    orElse: () => entries.first,
  );
  var widestItem = 0.0;
  for (final channel in entries) {
    widestItem = math.max(
      widestItem,
      _measureTextWidth(context, channel.displayName, m3e.typeScale.bodyLarge),
    );
  }
  final selectedWidth = _measureTextWidth(
    context,
    selected.displayName,
    m3e.typeScale.bodyMedium,
  );
  final selectedCheck = entries.any((channel) => channel.key == selectedKey)
      ? _menuSelectedCheckWidth
      : 0.0;
  final natural =
      math.max(widestItem + 48 + selectedCheck, selectedWidth + 56) + 2;
  return math.max(104.0, natural);
}

/// 可用宽是否不足以完整显示当前渠道名（含触发框与下拉项的最小宽度）。
///
/// 口径与 `ChannelPicker._fieldWidth` 保持一致：触发框需要当前名 +
/// 左右内边距 / 箭头（56），弹层还需要最长名 + 弹层内边距 / 选中勾（48+28）。
/// 任一项放不下就切紧凑图标，避免窄窗口里下拉字段直接溢出。
bool libraryChannelSelectorNeedsCompactTrigger({
  required double maxWidth,
  required double selectedNameWidth,
  required double widestNameWidth,
  required bool hasSelectedItem,
}) {
  final triggerNeeded = selectedNameWidth + _triggerChromeWidth + _widthSlack;
  final menuNeeded =
      widestNameWidth +
      _menuItemChromeWidth +
      (hasSelectedItem ? _menuSelectedCheckWidth : 0) +
      _widthSlack;
  return maxWidth < math.max(triggerNeeded, menuNeeded);
}

/// 启用渠道（顺序不变）。
List<SourceDescriptor> _enabledOf(List<SourceDescriptor> channels) {
  return [
    for (final entry in channels)
      if (entry.enabled) entry,
  ];
}

/// 发现页统一渠道选择器：搜索 / 热榜 / 歌单共用同一个渠道选择。
///
/// 只接收纯数据（[channels] + [selectedKey]）；渠道的顺序与启停由
/// 「音源管理」页维护（`SourcesProvider.reorderChannel / setChannelEnabled`）。
/// 字段宽度由 [ChannelPicker] 按最长启用渠道名实测，[maxWidth] 由顶部
/// 工具行扣掉可见 tab 槽位后传入。
class LibraryChannelSelector extends StatelessWidget {
  const LibraryChannelSelector({
    super.key,
    required this.channels,
    required this.selectedKey,
    required this.onSelected,
    required this.maxWidth,
  });

  /// 触发框稳定 Key（测试定位用）。
  static const Key triggerKey = Key('libraryChannelSelectorTrigger');

  /// 全部渠道（含停用项；本组件只展示启用项）。
  final List<SourceDescriptor> channels;

  /// 当前选中的渠道 key。
  final String selectedKey;

  /// 选择渠道（不会回调停用项）。
  final ValueChanged<String> onSelected;

  /// 字段宽度上限（顶部工具行剩余空间）。
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final entries = _enabledOf(channels);
    if (entries.length < 2) return const SizedBox.shrink();
    final l10n = _l10n(context);
    final selected = entries.firstWhere(
      (channel) => channel.key == selectedKey,
      orElse: () => entries.first,
    );
    final m3e = M3ETheme.of(context);
    var widestName = 0.0;
    for (final channel in entries) {
      widestName = math.max(
        widestName,
        _measureTextWidth(
          context,
          channel.displayName,
          m3e.typeScale.bodyLarge,
        ),
      );
    }
    final compact = libraryChannelSelectorNeedsCompactTrigger(
      maxWidth: maxWidth,
      selectedNameWidth: _measureTextWidth(
        context,
        selected.displayName,
        m3e.typeScale.bodyMedium,
      ),
      widestNameWidth: widestName,
      hasSelectedItem: entries.any((channel) => channel.key == selectedKey),
    );
    if (compact) {
      return _CompactChannelTrigger(
        triggerKey: triggerKey,
        entries: entries,
        selected: selected,
        maxWidth: maxWidth,
        onSelected: onSelected,
      );
    }
    return ChannelPicker(
      triggerKey: triggerKey,
      channels: entries,
      selectedKey: selectedKey,
      onSelected: onSelected,
      maxWidth: maxWidth,
      hintText: l10n.libraryChannelSelect,
      noItemsFoundText: l10n.noItemsFound,
    );
  }
}

/// 极窄顶栏的渠道触发按钮：单按钮（渠道图标 + 展开箭头），点击打开渠道
/// 菜单；完整渠道名保留在读屏标签与菜单条目里。
class _CompactChannelTrigger extends StatelessWidget {
  const _CompactChannelTrigger({
    required this.triggerKey,
    required this.entries,
    required this.selected,
    required this.maxWidth,
    required this.onSelected,
  });

  final Key triggerKey;
  final List<SourceDescriptor> entries;
  final SourceDescriptor selected;
  final double maxWidth;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    final slotWidth = math.max(
      0.0,
      math.min(libraryChannelCompactTriggerSlotWidth, maxWidth),
    );
    final visualWidth = math.min(libraryChannelCompactTriggerWidth, slotWidth);
    return SizedBox(
      width: slotWidth,
      height: libraryChannelCompactTriggerSlotWidth,
      child: Center(
        child: Builder(
          builder: (anchorContext) => M3EIconButton(
            key: triggerKey,
            variant: M3EIconButtonVariant.standard,
            size: M3EIconButtonSize.xs,
            visualSize: Size(visualWidth, libraryChannelCompactTriggerWidth),
            semanticLabel: selected.displayName,
            icon: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.source_rounded, size: 18),
                Icon(Icons.arrow_drop_down_rounded, size: 16),
              ],
            ),
            onPressed: () => _openMenu(anchorContext),
          ),
        ),
      ),
    );
  }

  Future<void> _openMenu(BuildContext anchorContext) async {
    // 222 宽时默认菜单宽度 = 锚点 + 176 会超过屏幕可用宽，placer 的 clamp
    // 上界小于下界；统一经 [showClampedM3EMenu] 夹进屏幕可用范围，长渠道名
    // 仍由菜单条目完整显示。
    final selectedValue = await showClampedM3EMenu<String>(
      anchorContext: anchorContext,
      position: M3EMenuAnchorPosition.bottomStart,
      children: [
        for (final channel in entries)
          M3EMenuEntry(
            value: channel.key,
            label: channel.displayName,
            leading: channel.key == selected.key
                ? const Icon(Icons.check_rounded, size: 20)
                : null,
          ),
      ],
    );
    if (selectedValue != null) onSelected(selectedValue);
  }
}

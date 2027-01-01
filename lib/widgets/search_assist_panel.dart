/// 搜索辅助的唯一呈现模块：热搜 chips + 输入建议列表。
///
/// 两个宿主（桌面 Ctrl+F 遮罩与资料库搜索 tab）只传各自的版式差异；可见性
/// （聚焦、空词、首屏是否已返回）由 [SearchAssistController] 判定。面板最多
/// 6 条，没有任何内容时完全不占位。
library;

import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../domain/search/search_assist.dart';
import '../l10n/app_localizations.dart';
import '../providers/search_assist_controller.dart';
import '../theme/app_spacing.dart';
import '../theme/motion_policy.dart';
import 'app_card.dart';
import 'app_section_header.dart';

AppLocalizations _l10n(BuildContext context) =>
    AppLocalizations.of(context) ?? lookupAppLocalizations(const Locale('zh'));

/// 面板在两种宿主里的版式差异（容器本身统一，差异只在外层布局）。
enum SearchAssistVariant {
  /// 桌面遮罩：与结果面板同一块圆角容器，紧贴搜索条下缘。
  docked,

  /// 资料库搜索 tab：外层 gutter 由宿主提供，面板本身不再额外缩进。
  page,
}

class SearchAssistPanel extends StatefulWidget {
  const SearchAssistPanel({
    super.key,
    required this.controller,
    this.variant = SearchAssistVariant.page,
    this.onContentPresenceChanged,
  });

  final SearchAssistController controller;
  final SearchAssistVariant variant;

  /// 面板是否有可渲染内容（含退场动画层）变化时回调；退场结束后回调 false，
  /// 宿主据此恢复结果面，避免在无内容时保留零高度面板。
  final ValueChanged<bool>? onContentPresenceChanged;

  @override
  State<SearchAssistPanel> createState() => _SearchAssistPanelState();
}

class _SearchAssistPanelState extends State<SearchAssistPanel>
    with SingleTickerProviderStateMixin {
  /// 热搜块展开 / 收起：与页头交叉淡化同档 effects 时长。
  static const Duration _hotDuration = M3EMotion.short4;

  late final AnimationController _hotController = AnimationController(
    vsync: this,
    duration: _hotDuration,
  );
  late final CurvedAnimation _hotCurve = CurvedAnimation(
    parent: _hotController,
    curve: M3EMotion.emphasizedDecelerate,
    reverseCurve: M3EMotion.emphasizedAccelerate,
  );
  late final Animation<Offset> _hotSlide = Tween<Offset>(
    begin: const Offset(0, -0.06),
    end: Offset.zero,
  ).animate(_hotCurve);

  /// 热搜退场期间保留的最后一份内容；null 表示当前没有热搜层。
  SearchAssistViewModel? _hotContent;

  /// 热搜目标状态：true = 展示热搜，false = 正在退场或已收起。
  bool _hotTargetVisible = false;

  bool _reportedPresence = false;

  bool get _hasContent {
    final value = widget.controller.value;
    return value.showChips || value.showSuggestions || _hotContent != null;
  }

  @override
  void initState() {
    super.initState();
    _hotController.addStatusListener(_onHotStatus);
    widget.controller.addListener(_onAssistChanged);
    final value = widget.controller.value;
    if (value.showChips) {
      _hotContent = value;
      _hotTargetVisible = true;
      _hotController.forward();
    }
    _reportedPresence = _hasContent;
  }

  @override
  void didUpdateWidget(covariant SearchAssistPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller == widget.controller) return;
    oldWidget.controller.removeListener(_onAssistChanged);
    widget.controller.addListener(_onAssistChanged);
    _hotController.stop();
    _hotController.value = 0;
    _hotContent = null;
    _hotTargetVisible = false;
    final value = widget.controller.value;
    if (value.showChips) {
      _hotContent = value;
      _hotTargetVisible = true;
      _animateHotVisible();
    }
    _notifyPresenceChanged();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final duration = effectDurationOf(context, _hotDuration);
    if (_hotController.duration == duration) return;
    _hotController.duration = duration;
    if (duration == Duration.zero) {
      _hotController.value = _hotTargetVisible ? 1 : 0;
      if (!_hotTargetVisible) _hotContent = null;
      _notifyPresenceChanged();
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onAssistChanged);
    _hotController.removeStatusListener(_onHotStatus);
    _hotCurve.dispose();
    _hotController.dispose();
    super.dispose();
  }

  void _onHotStatus(AnimationStatus status) {
    if (status != AnimationStatus.dismissed) return;
    if (_hotTargetVisible || _hotContent == null || !mounted) return;
    setState(() => _hotContent = null);
    _notifyPresenceChanged();
  }

  void _notifyPresenceChanged() {
    final next = _hasContent;
    if (next == _reportedPresence) return;
    _reportedPresence = next;
    void report() {
      if (!mounted) return;
      widget.onContentPresenceChanged?.call(_reportedPresence);
    }

    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) => report());
    } else {
      report();
    }
  }

  void _animateHotVisible() {
    if (_hotController.duration == Duration.zero) {
      _hotController.value = 1;
    } else {
      _hotController.forward();
    }
  }

  void _onAssistChanged() {
    if (!mounted) return;
    final value = widget.controller.value;
    if (value.showChips) {
      _hotContent = value;
      _hotTargetVisible = true;
      if (_hotController.value < 1) _animateHotVisible();
      setState(() {});
      _notifyPresenceChanged();
      return;
    }

    _hotTargetVisible = false;
    // 输入后换成建议、提交后换成结果保持即时：不在这些转换上拖热搜退场。
    final immediate =
        value.query.trim().isNotEmpty ||
        value.showSuggestions ||
        value.isVisible;
    if (immediate) {
      final hadHot = _hotContent != null || _hotController.value != 0;
      _hotContent = null;
      if (hadHot) {
        _hotController.stop();
        _hotController.value = 0;
      }
      setState(() {});
      _notifyPresenceChanged();
      return;
    }

    if (_hotContent == null) {
      setState(() {});
      _notifyPresenceChanged();
      return;
    }
    if (_hotController.value <= 0) {
      _hotContent = null;
    } else if (_hotController.duration == Duration.zero) {
      _hotContent = null;
      _hotController.value = 0;
    } else {
      _hotController.reverse();
    }
    setState(() {});
    _notifyPresenceChanged();
  }

  @override
  Widget build(BuildContext context) {
    final value = widget.controller.value;
    if (value.showChips) {
      return _buildHotLayer(context, value, outgoing: false);
    }
    if (value.showSuggestions) {
      return _withTapRegion(
        child: _panel(context, _suggestions(context, value)),
      );
    }
    final exiting = _hotContent;
    if (exiting != null) {
      return _buildHotLayer(context, exiting, outgoing: true);
    }
    return const SizedBox.shrink();
  }

  Widget _withTapRegion({required Widget child, bool enabled = true}) =>
      TextFieldTapRegion(enabled: enabled, child: child);

  Widget _panel(BuildContext context, Widget child) => AppPanel(
    key: ValueKey('searchAssistPanel:${widget.variant.name}'),
    child: child,
  );

  Widget _buildHotLayer(
    BuildContext context,
    SearchAssistViewModel content, {
    required bool outgoing,
  }) {
    return _withTapRegion(
      enabled: !outgoing,
      child: IgnorePointer(
        ignoring: outgoing,
        child: ExcludeSemantics(
          excluding: outgoing,
          child: SizeTransition(
            sizeFactor: _hotCurve,
            alignment: Alignment.topCenter,
            child: FadeTransition(
              opacity: _hotCurve,
              child: SlideTransition(
                position: _hotSlide,
                child: _panel(context, _chips(context, content)),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _chips(BuildContext context, SearchAssistViewModel value) {
    final l10n = _l10n(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppSectionHeader(
          title: l10n.discoverHotSearches,
          role: AppSectionHeaderRole.overline,
          padding: const EdgeInsets.only(bottom: AppSpacing.sm),
        ),
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          children: [
            for (final query in value.chips.hot)
              M3EChip(
                label: query,
                type: M3EChipType.assist,
                onPressed: () => widget.controller.selectSuggestion(
                  SearchSuggestion(text: query),
                ),
              ),
          ],
        ),
      ],
    );
  }

  Widget _suggestions(BuildContext context, SearchAssistViewModel value) {
    final l10n = _l10n(context);
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      container: true,
      label: l10n.searchSuggestionsLabel,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var index = 0; index < value.suggestions.length; index++)
            Padding(
              padding: EdgeInsets.only(top: index == 0 ? 0 : 6),
              child: Semantics(
                label: l10n.searchSuggestionAction(
                  value.suggestions[index].text,
                ),
                child: M3EListItem(
                  key: ValueKey(
                    'searchSuggestion:${value.suggestions[index].text}',
                  ),
                  headline: value.suggestions[index].text,
                  leading: Icon(
                    Icons.local_fire_department_rounded,
                    size: 20,
                    color: scheme.onSurfaceVariant,
                  ),
                  selected: index == value.highlightedIndex,
                  onTap: () => widget.controller.selectSuggestion(
                    value.suggestions[index],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

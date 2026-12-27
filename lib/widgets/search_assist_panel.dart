/// 搜索辅助的唯一呈现模块：热搜 chips + 输入建议列表。
///
/// 两个宿主（桌面 Ctrl+F 遮罩与资料库搜索 tab）只传各自的版式差异；可见性
/// （聚焦、空词、首屏是否已返回）由 [SearchAssistController] 判定。面板最多
/// 6 条，没有任何内容时完全不占位。
library;

import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../domain/search/search_assist.dart';
import '../l10n/app_localizations.dart';
import '../providers/search_assist_controller.dart';
import '../theme/app_spacing.dart';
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

class SearchAssistPanel extends StatelessWidget {
  const SearchAssistPanel({
    super.key,
    required this.controller,
    this.variant = SearchAssistVariant.page,
  });

  final SearchAssistController controller;
  final SearchAssistVariant variant;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final value = controller.value;
        if (!value.isVisible) return const SizedBox.shrink();
        final content = value.showChips
            ? _chips(context, value)
            : _suggestions(context, value);
        // 两种宿主共用同一面板容器（AppPanel 统一 surface / 圆角 / 纯黑描边）；
        // docked 与页面的差异只由宿主外层布局承担，不再各自画一套底色。
        return AppPanel(
          key: ValueKey('searchAssistPanel:${variant.name}'),
          child: content,
        );
      },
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
                onPressed: () =>
                    controller.selectSuggestion(SearchSuggestion(text: query)),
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
                  onTap: () =>
                      controller.selectSuggestion(value.suggestions[index]),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

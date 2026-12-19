/// AI 推荐偏好页：即时保存（所见即所得），没有保存按钮。
///
/// 分组：生成（批次大小 / 自动补歌 / 只推荐没听过的 / 探索度）、风格、场景、
/// 语言、年代、补充要求、发送范围、反馈与记忆入口。
/// 找歌渠道不在这里出现：解析统一按音源页渠道顺序使用全部可搜索渠道。
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../domain/models/ai_dj.dart';
import '../l10n/app_localizations.dart';
import '../providers/ai_dj_provider.dart';
import '../providers/app_providers.dart';
import '../services/haptics.dart';
import '../services/notification_service.dart';
import '../widgets/ai_dj_feedback_dialog.dart';
import '../widgets/ai_dj_scope_sheet.dart';
import '../widgets/ai_dj_shared.dart';
import '../widgets/settings/settings_subpage.dart';
import '../widgets/settings/settings_tiles.dart';

class AiDjPreferencesPage extends ConsumerStatefulWidget {
  const AiDjPreferencesPage({super.key});

  @override
  ConsumerState<AiDjPreferencesPage> createState() =>
      _AiDjPreferencesPageState();
}

class _AiDjPreferencesPageState extends ConsumerState<AiDjPreferencesPage> {
  /// 补充要求的防抖窗口：输入停顿后再落盘，避免逐字写偏好。
  static const Duration _extraSaveDelay = Duration(milliseconds: 400);

  late final AiDjProvider _controller;
  late AiDjState _state;
  late final TextEditingController _extraController;
  Timer? _extraSaveTimer;

  @override
  void initState() {
    super.initState();
    _controller = ref.read(aiDjControllerProvider);
    _state = ref.read(aiDjProvider);
    // 直接打开偏好页时也补齐配置读取（幂等；首帧后已读过一次）。
    unawaited(_controller.init());
    _extraController = TextEditingController(
      text: _state.preferences.extraPrompt,
    );
  }

  @override
  void dispose() {
    _extraSaveTimer?.cancel();
    // 防抖窗口内退出页面：补写一次，避免最后一段输入丢失。放到帧末，
    // 避免在路由卸载/树重建过程中同步 notify 触发祖先重建。
    final pending = _extraController.text;
    if (pending != _state.preferences.extraPrompt) {
      final controller = _controller;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(
          controller.savePreferences(
            controller.state.preferences.copyWith(extraPrompt: pending),
          ),
        );
      });
    }
    _extraController.dispose();
    super.dispose();
  }

  void _update(AiPreferences next) {
    unawaited(_controller.savePreferences(next));
  }

  AiPreferences get _preferences => ref.read(aiDjProvider).preferences;

  void _saveExtraSoon(String value) {
    _extraSaveTimer?.cancel();
    _extraSaveTimer = Timer(_extraSaveDelay, () {
      _update(_preferences.copyWith(extraPrompt: value));
    });
  }

  Future<void> _reset() async {
    HapticsService.lightImpact();
    final l10n = AppLocalizations.of(context)!;
    final navigator = Navigator.of(context, rootNavigator: true);
    final confirmed = await M3EDialog.show<bool>(
      context,
      dialog: M3EDialog(
        title: l10n.aiDjPrefsResetTitle,
        content: Text(l10n.aiDjPrefsResetBody),
        actions: [
          M3EButton.text(
            onPressed: () => navigator.pop(false),
            child: Text(l10n.cancel),
          ),
          settingsDestructiveAction(
            context,
            key: const Key('aiDjPrefsResetConfirm'),
            onPressed: () => navigator.pop(true),
            label: l10n.aiDjPrefsReset,
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    _extraSaveTimer?.cancel();
    await _controller.resetPreferences();
    if (!mounted) return;
    _extraController.clear();
    _notify(l10n.aiDjPrefsResetDone);
  }

  void _notify(String message) {
    final NotificationService? notifications = ref.read(
      notificationServiceProvider,
    );
    if (notifications == null) {
      M3ESnackbar.show(context, message: message);
    } else {
      notifications.showSuccessSnackBar(message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final state = ref.watch(aiDjProvider);
    _state = state;
    final prefs = state.preferences;
    return SettingsSubPage(
      title: l10n.aiDjPreferencesTitle,
      safeArea: true,
      children: [
        SettingsSectionCard(
          title: l10n.aiDjPrefsGenerationGroup,
          children: [
            SettingsSwitchTile(
              key: const Key('aiDjPrefAutoFeedSwitch'),
              icon: Icons.autorenew_rounded,
              title: l10n.aiDjAutoFeedTitle,
              subtitle: l10n.aiDjAutoFeedSubtitle,
              value: prefs.autoFeed,
              onChanged: (value) =>
                  _update(_preferences.copyWith(autoFeed: value)),
            ),
            SettingsSwitchTile(
              key: const Key('aiDjPrefOnlyUnheardSwitch'),
              icon: Icons.hearing_rounded,
              title: l10n.aiDjPrefsOnlyUnheardTitle,
              subtitle: l10n.aiDjPrefsOnlyUnheardSubtitle,
              value: prefs.onlyUnheard,
              onChanged: (value) =>
                  _update(_preferences.copyWith(onlyUnheard: value)),
            ),
            SettingsSelectRow<int>(
              key: const Key('aiDjPrefBatchSizeRow'),
              icon: Icons.layers_rounded,
              title: l10n.aiDjBatchSizeTitle,
              value: prefs.batchSize,
              options: [
                for (final size in kAiBatchSizeOptions)
                  (size, l10n.aiDjBatchSize(size)),
              ],
              onChanged: (value) =>
                  _update(_preferences.copyWith(batchSize: value)),
            ),
          ],
        ),
        const SizedBox(height: kSettingsElementSpacing),
        _sectionTitle(l10n.aiDjPrefsExplorationTitle),
        _optionChips(
          groupLabel: l10n.aiDjPrefsExplorationTitle,
          options: kAiExplorationOptions,
          selected: {prefs.exploration},
          labelOf: (value) => aiDjExplorationLabel(l10n, value),
          singleSelect: true,
          onToggle: (value) =>
              _update(_preferences.copyWith(exploration: value)),
        ),
        _sectionTitle(l10n.aiDjPrefsStylesGroup),
        _optionChips(
          groupLabel: l10n.aiDjPrefsStylesGroup,
          options: kAiStyleOptions,
          selected: prefs.styles.toSet(),
          labelOf: (value) => aiDjStyleLabel(l10n, value),
          onToggle: (value) => _update(
            _preferences.copyWith(
              styles: _toggle(_preferences.styles, value, kAiStyleOptions),
            ),
          ),
        ),
        _sectionTitle(l10n.aiDjPrefsScenesGroup),
        _optionChips(
          groupLabel: l10n.aiDjPrefsScenesGroup,
          options: kAiSceneOptions,
          selected: prefs.scenes.toSet(),
          labelOf: (value) => aiDjSceneLabel(l10n, value),
          onToggle: (value) => _update(
            _preferences.copyWith(
              scenes: _toggle(_preferences.scenes, value, kAiSceneOptions),
            ),
          ),
        ),
        _sectionTitle(l10n.aiDjPrefsLanguagesGroup),
        _optionChips(
          groupLabel: l10n.aiDjPrefsLanguagesGroup,
          options: kAiLanguageOptions,
          selected: prefs.languages.toSet(),
          labelOf: (value) => aiDjLanguageLabel(l10n, value),
          onToggle: (value) => _update(
            _preferences.copyWith(
              languages: _toggle(
                _preferences.languages,
                value,
                kAiLanguageOptions,
              ),
            ),
          ),
        ),
        _sectionTitle(l10n.aiDjPrefsEraGroup),
        _optionChips(
          groupLabel: l10n.aiDjPrefsEraGroup,
          options: kAiEraOptions,
          selected: {prefs.era},
          labelOf: (value) => aiDjEraLabel(l10n, value),
          singleSelect: true,
          onToggle: (value) => _update(_preferences.copyWith(era: value)),
        ),
        _sectionTitle(l10n.aiDjPrefsExtraGroup),
        M3ETextField(
          key: const Key('aiDjPrefExtraField'),
          controller: _extraController,
          supportingText: l10n.aiDjPrefsExtraHint,
          maxLength: AiPreferences.extraPromptLimit,
          showCounter: true,
          maxLines: 2,
          minLines: 1,
          onChanged: _saveExtraSoon,
        ),
        const SizedBox(height: kSettingsSectionSpacing),
        SettingsSectionCard(
          children: [
            SettingsNavTile(
              key: const Key('aiDjPrefScopeEntry'),
              icon: Icons.share_rounded,
              title: l10n.aiDjPrefsDataScope,
              subtitle: l10n.aiDjScopeSentCount(prefs.sections.length),
              onTap: () => unawaited(showAiDjScopeSheet(context)),
            ),
          ],
        ),
        const SizedBox(height: kSettingsSectionSpacing),
        SettingsSectionCard(
          children: [
            SettingsNavTile(
              key: const Key('aiDjPrefFeedbackTile'),
              icon: Icons.feedback_rounded,
              title: l10n.aiDjFeedbackTitle,
              subtitle: aiDjFeedbackSummary(l10n, state),
              onTap: () => unawaited(
                showAiDjFeedbackDialog(
                  context,
                  onClearMemory: () =>
                      confirmAndClearAiDjMemory(context, _controller),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: kSettingsSectionSpacing),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: M3EButton.text(
            key: const Key('aiDjPrefsResetButton'),
            onPressed: _reset,
            child: Text(l10n.aiDjPrefsReset),
          ),
        ),
      ],
    );
  }

  static List<String> _toggle(
    List<String> values,
    String value,
    List<String> options,
  ) {
    final next = values.toSet();
    if (!next.remove(value)) next.add(value);
    return [
      for (final option in options)
        if (next.contains(option)) option,
    ];
  }

  Widget _sectionTitle(String title) {
    final m3e = M3ETheme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        4,
        kSettingsSectionSpacing,
        4,
        kSettingsSmallSpacing,
      ),
      child: Text(
        title,
        style: m3e.typeScale.titleSmall.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  Widget _optionChips({
    required String groupLabel,
    required List<String> options,
    required Set<String> selected,
    required String Function(String) labelOf,
    required ValueChanged<String> onToggle,
    bool singleSelect = false,
  }) {
    return M3EChipGroup(
      groupLabel: groupLabel,
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final option in options)
            M3EChip(
              key: Key('aiDjPrefOption_$option'),
              type: M3EChipType.filter,
              label: labelOf(option),
              selected: selected.contains(option),
              onPressed: () {
                if (singleSelect && selected.contains(option)) return;
                HapticsService.selectionClick();
                onToggle(option);
              },
            ),
        ],
      ),
    );
  }
}

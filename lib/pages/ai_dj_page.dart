/// AI 推歌页：当前推荐 + 偏好入口 + 历史入口 + 发送透明化 + 配置。
///
/// 定位（对齐「个性推荐」）：**当前推荐是主体**——持久、可浏览、可随时播放；
/// 「推歌（电台）」是列表上的一个动作（播放全部即接管队列并自动续歌）。
/// 自动补歌是静默后台行为，本页不显示它的进度，只在连续失败后显示内部状态。
/// 入口：发现页「今日推荐」区的「查看全部」+ 设置 › 内容 › AI 推歌。
///
/// 版式：M3E 分区式（与收藏 / 队列页同一种形状语言）——分区标题 + 平铺
/// 分段列表直接铺在页面表面，不套卡片容器。发送原文收进弹窗，
/// 避免长提示词把页面撑成长列表。
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../domain/models/ai_dj.dart';
import '../domain/models/failure.dart';
import '../l10n/app_localizations.dart';
import '../pages/ai_dj_history_page.dart';
import '../pages/ai_dj_preferences_page.dart';
import '../providers/ai_dj_provider.dart';
import '../providers/app_providers.dart';
import '../services/ai/ai_generation_executor.dart';
import '../services/haptics.dart';
import '../services/notification_service.dart';
import '../theme/m3e_context.dart';
import '../widgets/ai_dj_prompt_dialog.dart';
import '../widgets/ai_dj_shared.dart';
import '../widgets/ai_dj_track_tile.dart';
import '../widgets/ai_dj_waiting.dart';
import '../widgets/card_list_surface.dart';
import '../widgets/settings/settings_subpage.dart';
import '../widgets/settings/settings_tiles.dart';
import '../widgets/track_row.dart';

class AiDjPage extends ConsumerStatefulWidget {
  const AiDjPage({super.key});

  @override
  ConsumerState<AiDjPage> createState() => _AiDjPageState();
}

class _AiDjPageState extends ConsumerState<AiDjPage> {
  /// 分区间距（分区标题之间）。
  static const double _sectionGap = 24;

  /// 配置文本落盘防抖：逐字写凭据库既慢又没有必要。
  static const Duration _configSaveDelay = Duration(milliseconds: 400);

  /// 命令面：配置 / 生成 / 队列动作都落在这个控制器上；读状态走快照 [_state]。
  late final AiDjProvider _controller;

  /// 最近一次 build 的快照（dispose 里冲刷配置时仍要读它）。
  late AiDjState _state;

  final TextEditingController _baseUrlController = TextEditingController();
  final TextEditingController _apiKeyController = TextEditingController();
  final TextEditingController _modelController = TextEditingController();
  final FocusNode _baseUrlFocus = FocusNode();
  Timer? _configSaveTimer;

  /// 配置表单展开态：未配置时默认展开。
  bool _editingConfig = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _controller = ref.read(aiDjControllerProvider);
    _state = ref.read(aiDjProvider);
    // 配置在本机凭据库：首帧后已读；本页打开时再补一次（幂等）。
    unawaited(_controller.init());
    final config = _state.config;
    if (config == null) {
      // 首次配置：默认预填第一个内置预设（DeepSeek），只需粘 API Key。
      final preset = LlmProviderPreset.builtIn.first;
      _baseUrlController.text = preset.baseUrl;
      _modelController.text = preset.model;
    } else {
      _loadConfigIntoControllers(config);
    }
    _editingConfig = !_state.hasConfig;
    // 启用状态下确保有列表可浏览（列表缺失才生成，不跨天自动换批）。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_controller.ensureRecommendations());
    });
  }

  @override
  void dispose() {
    // 防抖窗口内退出：三项齐全时补写一次（不完整就不落盘，保留旧配置）。
    _flushPendingConfig();
    _baseUrlController.dispose();
    _apiKeyController.dispose();
    _modelController.dispose();
    _baseUrlFocus.dispose();
    super.dispose();
  }

  void _loadConfigIntoControllers(LlmConfig? config) {
    _baseUrlController.text = config?.baseUrl ?? '';
    _apiKeyController.text = config?.apiKey ?? '';
    _modelController.text = config?.model ?? '';
  }

  LlmConfig _formConfig() => LlmConfig(
    baseUrl: _baseUrlController.text.trim(),
    apiKey: _apiKeyController.text.trim(),
    model: _modelController.text.trim(),
  );

  /// 配置输入变化：三项齐全才落盘（半填状态保留旧配置，避免功能被误关）。
  void _onConfigChanged() {
    _configSaveTimer?.cancel();
    _configSaveTimer = Timer(_configSaveDelay, () {
      final config = _formConfig();
      if (!config.isComplete) return;
      unawaited(_controller.saveConfig(config));
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return SettingsSubPage.body(
      title: l10n.aiDjTitle,
      safeArea: true,
      // 从发现页进入时 AI 页是弹层内层 Navigator 的首屏，没有可 pop 的内层
      // 路由；补一个关闭按钮，否则桌面端只剩遮罩/Esc 可退。
      leading: Navigator.of(context).canPop()
          ? null
          : M3EIconButton(
              key: const Key('aiDjCloseButton'),
              variant: M3EIconButtonVariant.standard,
              icon: const Icon(Icons.close_rounded),
              semanticLabel: l10n.close,
              onPressed: () => Navigator.of(context, rootNavigator: true).pop(),
            ),
      actions: [
        // 历史入口取代原「更多」溢出菜单：换一批 / 补一批已回到页内按钮排，
        // 顶栏只留一个稳定性入口；功能关闭时历史仍可查看。
        M3EIconButton(
          key: const Key('aiDjHistoryButton'),
          variant: M3EIconButtonVariant.standard,
          icon: const Icon(Icons.history_rounded),
          semanticLabel: l10n.aiDjHistoryTitle,
          onPressed: () => _openPage(const AiDjHistoryPage()),
        ),
      ],
      body: Consumer(
        builder: (context, ref, _) {
          final state = ref.watch(aiDjProvider);
          _state = state;
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            children: [
              _statusSection(l10n, state),
              if (state.enabled) ...[
                _preferencesSection(l10n, state),
                ..._recommendationsSection(context, l10n, state),
                ..._sendingSection(l10n),
              ],
              ..._configSection(l10n, state),
            ],
          );
        },
      ),
    );
  }

  /// 分区标题行：标题 + 可选副标题（上次更新等）+ 可选行尾动作。
  Widget _sectionHeader(String title, {String? caption, Widget? trailing}) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Row(
      children: [
        Text(title, style: context.typeScale.titleMedium),
        if (caption != null) ...[
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              caption,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.typeScale.labelMedium.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ] else
          const Spacer(),
        ?trailing,
      ],
    );
  }

  Widget _statusSection(AppLocalizations l10n, AiDjState state) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final statusText = switch (state.status) {
      AiDjStatus.off =>
        state.enabled ? l10n.aiDjStatusIdle : l10n.aiDjStatusOff,
      AiDjStatus.preparing => l10n.aiDjStatusPreparing,
      AiDjStatus.playing => l10n.aiDjStatusPlaying,
      AiDjStatus.error => l10n.aiDjStatusError,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        CardListSurface(
          position: M3ECardPosition.single,
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
          // 开关行整体不可点：交互只走右侧 Switch，避免误触开启/关闭。
          onPressed: null,
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(l10n.aiDjToggle, style: context.typeScale.titleMedium),
                    const SizedBox(height: 2),
                    Text(
                      l10n.aiDjToggleSubtitle,
                      style: context.typeScale.bodySmall.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                statusText,
                style: context.typeScale.labelMedium.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: 4),
              M3ESwitch(
                key: const Key('aiDjModeSwitch'),
                value: state.enabled,
                onChanged: _busy
                    ? null
                    : (value) {
                        HapticsService.lightImpact();
                        value ? _enable() : _disable();
                      },
              ),
            ],
          ),
        ),
        if (state.enabled && state.queuedCount > 0) ...[
          const SizedBox(height: 8),
          Text(
            l10n.aiDjQueued(state.queuedCount),
            style: context.typeScale.labelSmall.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
        if (state.lastError != null) ...[
          const SizedBox(height: 8),
          Row(
            children: [
              Icon(Icons.error_outline_rounded, size: 18, color: scheme.error),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  aiDjFailureText(l10n, state.lastError!),
                  style: context.typeScale.bodySmall,
                ),
              ),
              M3EButton.icon(
                style: M3EButtonStyle.text,
                onPressed: state.isBusy
                    ? null
                    : () {
                        HapticsService.lightImpact();
                        unawaited(_controller.refreshRecommendations());
                      },
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: Text(l10n.aiDjRetry),
              ),
            ],
          ),
        ],
        if (state.autoFeedError != null && !state.autoFeedHalted) ...[
          const SizedBox(height: 8),
          Row(
            key: const Key('aiDjAutoFeedError'),
            children: [
              Icon(Icons.error_outline_rounded, size: 18, color: scheme.error),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  l10n.aiDjAutoFeedFailed,
                  style: context.typeScale.bodySmall,
                ),
              ),
            ],
          ),
        ],
        if (state.autoFeedHalted) ...[
          const SizedBox(height: 8),
          Row(
            key: const Key('aiDjAutoFeedHalted'),
            children: [
              Icon(Icons.error_outline_rounded, size: 18, color: scheme.error),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  l10n.aiDjAutoFeedHalted(state.autoFeedFailures),
                  style: context.typeScale.bodySmall,
                ),
              ),
              M3EButton.text(
                key: const Key('aiDjAutoFeedResumeButton'),
                onPressed: () {
                  HapticsService.lightImpact();
                  _controller.resumeAutoFeed();
                },
                child: Text(l10n.aiDjAutoFeedResume),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _preferencesSection(AppLocalizations l10n, AiDjState state) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: CardListSurface(
        key: const Key('aiDjPreferencesRow'),
        position: M3ECardPosition.single,
        onPressed: () => _openPage(const AiDjPreferencesPage()),
        padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
        child: Row(
          children: [
            Icon(Icons.tune_rounded, size: 22, color: scheme.tertiary),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.aiDjPreferencesTitle,
                    style: context.typeScale.titleSmall,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    aiDjPreferencesSummary(l10n, state.preferences),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.typeScale.bodySmall.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_right_rounded, color: scheme.onSurfaceVariant),
          ],
        ),
      ),
    );
  }

  List<Widget> _recommendationsSection(
    BuildContext context,
    AppLocalizations l10n,
    AiDjState state,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final batch = state.recommendations;
    final items = batch?.items ?? const <ResolvedRecommendation>[];
    final nowPlaying = ref.watch(
      playbackProvider.select(
        (playback) => (
          uri: playback.snapshot.current?.id.uri,
          isPlaying: playback.snapshot.isPlaying,
        ),
      ),
    );
    // 播放类动作只挡队列操作；显式生成进行中旧列表仍可播放 / 入队。
    final queueBusy = state.queueBusy;
    final canReplace = !state.isBusy && !state.hasReplacing;
    final radioActive = state.status == AiDjStatus.playing;

    return [
      const SizedBox(height: _sectionGap),
      _sectionHeader(
        l10n.aiDjTodayTitle,
        caption: batch == null
            ? null
            : l10n.aiDjLastUpdated(aiDjUpdatedText(l10n, batch.generatedAt)),
      ),
      // 按钮排常显：列表为空时「播放全部」置灰，换一批改用「生成推荐」文案，
      // 空态里不再放第二颗同意图按钮。
      const SizedBox(height: 8),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          M3ESplitButton<_PlayAllAction>(
            key: const Key('aiDjPlayAllSplitButton'),
            label: l10n.aiDjPlayAll,
            leadingIcon: Icons.play_arrow_rounded,
            style: M3EButtonStyle.filled,
            enabled: items.isNotEmpty && !queueBusy,
            onPressed: () {
              HapticsService.lightImpact();
              unawaited(_controller.startRadio());
            },
            items: [
              M3ESplitButtonItem<_PlayAllAction>(
                value: _PlayAllAction.enqueue,
                enabled: !queueBusy,
                child: Text(l10n.aiDjEnqueueAll),
              ),
            ],
            onSelected: (_) => unawaited(_enqueueAll()),
          ),
          M3ESplitButton<_BatchAction>(
            key: const Key('aiDjRefreshSplitButton'),
            label: items.isEmpty ? l10n.aiDjGenerate : l10n.aiDjRefreshBatch,
            leadingIcon: items.isEmpty
                ? Icons.auto_awesome_rounded
                : Icons.refresh_rounded,
            style: M3EButtonStyle.tonal,
            enabled: !state.isBusy,
            onPressed: () {
              HapticsService.lightImpact();
              unawaited(_controller.refreshRecommendations());
            },
            items: [
              M3ESplitButtonItem<_BatchAction>(
                value: _BatchAction.feed,
                // 补批只服务正在直播的电台；未起播时没有可续的队列。
                enabled: radioActive,
                child: Text(l10n.aiDjFeedBatch),
              ),
            ],
            onSelected: (_) => unawaited(_feedBatch()),
          ),
        ],
      ),
      const SizedBox(height: 12),
      // 进度分片只重建这条进度带，不带走整页列表。
      ValueListenableBuilder<AiGenerationState>(
        valueListenable: _controller.generationState,
        builder: (context, generation, _) {
          final progress = generation.progress;
          if (progress == null) return const SizedBox.shrink();
          return _GenerationStrip(
            progress: progress,
            onCancel: () {
              HapticsService.lightImpact();
              _controller.cancelGeneration();
            },
          );
        },
      ),
      // 生成中且没有旧列表：进度带已经说明正在生成，不再回落成引导卡。
      if (_controller.progress != null && items.isEmpty)
        const SizedBox.shrink()
      else if (batch == null || items.isEmpty)
        _emptyRecommendations(l10n)
      else ...[
        for (var i = 0; i < items.length; i++) ...[
          if (i > 0) SizedBox(height: TrackRow.gapOf(context)),
          AiDjTrackTile(
            index: i,
            count: items.length,
            item: items[i],
            isCurrent: items[i].track.id.uri == nowPlaying.uri,
            isPlaying: nowPlaying.isPlaying,
            busy: queueBusy,
            canReplace: canReplace,
            replacing: state.isReplacing(items[i].track.id.uri),
            onPlay: () => unawaited(_controller.playRecommendation(i)),
            onReplace: () => unawaited(_controller.replaceRecommendation(i)),
            onNotInterested: () =>
                unawaited(_controller.markNotInterested(items[i].track.id.uri)),
            onMoreLikeThis: () =>
                unawaited(_controller.addSeed(items[i].source.label)),
          ),
        ],
      ],
      if (batch != null && batch.unresolved.isNotEmpty) ...[
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: Text(
                l10n.aiDjUnresolved(batch.unresolved.length),
                style: context.typeScale.labelMedium.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
            M3EButton.text(
              key: const Key('aiDjRetryUnresolvedButton'),
              onPressed: state.isBusy ? null : _retryUnresolved,
              child: Text(l10n.aiDjRetryUnresolved),
            ),
          ],
        ),
        const SizedBox(height: 4),
        for (final item in batch.unresolved.take(10))
          Text(
            '· ${item.label}',
            style: context.typeScale.bodySmall.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
      ],
    ];
  }

  /// 空列表：只留说明；显式「生成推荐」走分区头下方的分裂按钮，
  /// 不在这里再放第二颗同意图按钮。
  Widget _emptyRecommendations(AppLocalizations l10n) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(l10n.aiDjEmptyList, style: context.typeScale.titleSmall),
        const SizedBox(height: 4),
        Text(
          l10n.aiDjEmptyListHint,
          style: context.typeScale.bodySmall.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }

  List<Widget> _sendingSection(AppLocalizations l10n) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return [
      const SizedBox(height: _sectionGap),
      _sectionHeader(l10n.aiDjTransparencyTitle),
      const SizedBox(height: 8),
      CardListSurface(
        key: const Key('aiDjPromptRow'),
        position: M3ECardPosition.single,
        onPressed: () {
          HapticsService.lightImpact();
          unawaited(showAiDjPromptDialog(context));
        },
        padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
        child: Row(
          children: [
            Icon(Icons.visibility_rounded, size: 22, color: scheme.tertiary),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.aiDjViewPrompt,
                    style: context.typeScale.titleSmall,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    l10n.aiDjPromptPrivacyHint,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.typeScale.bodySmall.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_right_rounded, color: scheme.onSurfaceVariant),
          ],
        ),
      ),
    ];
  }

  List<Widget> _configSection(AppLocalizations l10n, AiDjState state) {
    return [
      const SizedBox(height: _sectionGap),
      _sectionHeader(
        l10n.aiDjConfigTitle,
        trailing: !_editingConfig && state.hasConfig
            ? M3EButton.text(
                key: const Key('aiDjManageConfigButton'),
                onPressed: () {
                  HapticsService.lightImpact();
                  setState(() => _editingConfig = true);
                },
                child: Text(l10n.aiDjOpenSettings),
              )
            : null,
      ),
      const SizedBox(height: 8),
      if (_editingConfig) _configForm(l10n) else _configSummary(l10n, state),
      const SizedBox(height: 12),
      const M3EDivider(),
      const SizedBox(height: 4),
      // 两个配置动作（测试连接 / 清除配置）平级，收进同一组：tonal 统一语气，
      // 按下即分发命令（selectedIndex 恒空、不留选中态）。
      M3EButtonGroup(
        type: M3EButtonGroupType.standard,
        style: M3EButtonStyle.tonal,
        actions: [
          M3EButtonGroupAction(
            icon: const Icon(Icons.wifi_tethering_rounded),
            label: Text(l10n.aiDjTestConnection),
            enabled: !_busy,
          ),
          if (!_editingConfig && state.hasConfig)
            M3EButtonGroupAction(
              icon: const Icon(Icons.delete_rounded),
              label: Text(l10n.aiDjClearConfig),
              enabled: !_busy,
            ),
        ],
        onSelectedIndexChanged: (index) {
          if (index == null) return;
          HapticsService.lightImpact();
          if (index == 0) {
            _testConnection();
          } else if (index == 1) {
            _clearConfig();
          }
        },
      ),
      const SizedBox(height: 8),
      SettingsSectionHint(text: l10n.settingsAutoSaveHint),
    ];
  }

  Widget _configForm(AppLocalizations l10n) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        M3EChipGroup(
          groupLabel: l10n.aiDjConfigTitle,
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final preset in LlmProviderPreset.builtIn)
                M3EChip(
                  label: preset.name,
                  type: M3EChipType.filter,
                  selected: _baseUrlController.text.trim() == preset.baseUrl,
                  onPressed: () => _applyPreset(preset),
                ),
              M3EChip(
                key: const Key('aiDjCustomPresetChip'),
                label: l10n.aiDjPresetCustom,
                type: M3EChipType.filter,
                selected: !_matchesAnyPreset(),
                // 选「自定义」= 继续编辑地址：把焦点送回 URL 输入框。
                onPressed: () {
                  HapticsService.selectionClick();
                  _baseUrlFocus.requestFocus();
                },
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        M3ETextField(
          key: const Key('aiDjBaseUrlField'),
          controller: _baseUrlController,
          focusNode: _baseUrlFocus,
          label: l10n.aiDjBaseUrl,
          placeholder: 'https://api.deepseek.com',
          leading: const Icon(Icons.link_rounded),
          onChanged: (_) {
            setState(() {});
            _onConfigChanged();
          },
        ),
        const SizedBox(height: 12),
        M3ETextField(
          key: const Key('aiDjApiKeyField'),
          controller: _apiKeyController,
          label: l10n.aiDjApiKey,
          obscureText: true,
          showPasswordToggle: true,
          leading: const Icon(Icons.key_rounded),
          onChanged: (_) => _onConfigChanged(),
        ),
        const SizedBox(height: 12),
        M3ETextField(
          key: const Key('aiDjModelField'),
          controller: _modelController,
          label: l10n.aiDjModel,
          placeholder: 'deepseek-chat',
          leading: const Icon(Icons.smart_toy_rounded),
          onChanged: (_) => _onConfigChanged(),
        ),
        const SizedBox(height: 4),
        // 自动保存没有可见反馈：给一个显式出口，填完不必靠点别处或等拖到最后
        // 一次输入。收起前把防抖窗口内的值补写一次，和 dispose 同口径。
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: M3EButton.text(
            key: const Key('aiDjConfigDoneButton'),
            onPressed: _finishConfigEditing,
            child: Text(l10n.done),
          ),
        ),
      ],
    );
  }

  /// 收起配置表单：先冲刷防抖窗口内的保存，再回到摘要视图。
  void _finishConfigEditing() {
    HapticsService.lightImpact();
    _flushPendingConfig();
    setState(() => _editingConfig = false);
  }

  /// 三项齐全且与已保存值不同时才落盘（dispose / 完成按钮共用）。
  void _flushPendingConfig() {
    _configSaveTimer?.cancel();
    final pending = _formConfig();
    final saved = _state.config;
    final changed =
        saved == null ||
        saved.baseUrl != pending.baseUrl ||
        saved.apiKey != pending.apiKey ||
        saved.model != pending.model;
    if (pending.isComplete && changed) {
      unawaited(_controller.saveConfig(pending));
    }
  }

  Widget _configSummary(AppLocalizations l10n, AiDjState state) {
    final scheme = Theme.of(context).colorScheme;
    final config = state.config;
    if (config == null) {
      return Text(
        l10n.aiDjNotConfigured,
        style: context.typeScale.bodySmall.copyWith(
          color: scheme.onSurfaceVariant,
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(config.baseUrl, style: context.typeScale.bodyMedium),
        const SizedBox(height: 4),
        Text(
          '${config.model} · ${config.maskedApiKey}',
          style: context.typeScale.bodySmall.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }

  bool _matchesAnyPreset() => LlmProviderPreset.builtIn.any(
    (preset) => preset.baseUrl == _baseUrlController.text.trim(),
  );

  void _applyPreset(LlmProviderPreset preset) {
    HapticsService.selectionClick();
    setState(() {
      _baseUrlController.text = preset.baseUrl;
      _modelController.text = preset.model;
    });
    _onConfigChanged();
  }

  /// 子页 push 到最近的 Navigator：设置入口下是设置弹层的内部 Navigator，
  /// 发现页入口下是 AI 页自己的内部 Navigator；不再叠新的 sheet。
  void _openPage(Widget page) {
    HapticsService.lightImpact();
    unawaited(openSettingsSubPage(context, page));
  }

  /// 开启功能（不接管播放；列表缺失时生成一批）。
  Future<void> _enable() async {
    final l10n = AppLocalizations.of(context)!;
    if (!ref.read(aiDjProvider).hasConfig) {
      setState(() => _editingConfig = true);
      _notify(l10n.aiDjNotConfigured, error: true);
      return;
    }
    if (!await ensureAiDjConsent(context, _controller)) return;
    if (!mounted) return;
    setState(() => _busy = true);
    try {
      await _controller.setEnabled(true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 关闭功能：停止续推，弹确认决定是否清空当前队列。
  Future<void> _disable() async {
    final l10n = AppLocalizations.of(context)!;
    // 弹层 dialog 挂 root navigator（M3EDialog.show 语义）；本页可能位于设置
    // 弹层的嵌套 Navigator 内，页面 context 上的 pop 会误退本页，关闭要显式定向。
    final navigator = Navigator.of(context, rootNavigator: true);
    final keepQueue = await M3EDialog.show<bool>(
      context,
      dialog: M3EDialog(
        title: l10n.aiDjStopDialogTitle,
        actions: [
          M3EButton.text(
            onPressed: () => navigator.pop(),
            child: Text(l10n.cancel),
          ),
          M3EButton.text(
            key: const Key('aiDjStopKeepQueueButton'),
            onPressed: () => navigator.pop(true),
            child: Text(l10n.aiDjStopKeepQueue),
          ),
          settingsDestructiveAction(
            context,
            onPressed: () => navigator.pop(false),
            label: l10n.aiDjStopClearQueue,
          ),
        ],
      ),
    );
    if (keepQueue == null || !mounted) return;
    await _controller.stop(keepQueue: keepQueue);
    await _controller.setEnabled(false);
  }

  Future<void> _enqueueAll() async {
    HapticsService.lightImpact();
    final l10n = AppLocalizations.of(context)!;
    final before = ref.read(aiDjProvider).queuedCount;
    await _controller.enqueueRecommendations();
    if (!mounted) return;
    if (ref.read(aiDjProvider).queuedCount == before) {
      _notify(l10n.aiDjEnqueueEmpty);
    }
  }

  Future<void> _feedBatch() async {
    HapticsService.lightImpact();
    final before = ref.read(aiDjProvider).historyCount;
    await _controller.feedMore();
    if (!mounted) return;
    if (ref.read(aiDjProvider).historyCount > before) {
      _notify(AppLocalizations.of(context)!.aiDjFeedDone);
    }
  }

  Future<void> _retryUnresolved() async {
    HapticsService.lightImpact();
    final before =
        ref.read(aiDjProvider).recommendations?.unresolved.length ?? 0;
    await _controller.retryUnresolved();
    if (!mounted) return;
    final after =
        ref.read(aiDjProvider).recommendations?.unresolved.length ?? 0;
    if (after < before) {
      _notify(AppLocalizations.of(context)!.aiDjUnresolvedRetried);
    }
  }

  Future<void> _testConnection() async {
    final l10n = AppLocalizations.of(context)!;
    final editing = _editingConfig;
    final config = editing
        ? LlmConfig(
            baseUrl: _baseUrlController.text,
            apiKey: _apiKeyController.text,
            model: _modelController.text,
          )
        : ref.read(aiDjProvider).config;
    if (config == null || !config.isComplete) {
      _notify(l10n.aiDjNotConfigured, error: true);
      return;
    }
    setState(() => _busy = true);
    try {
      await _controller.testConnection(config);
      if (!mounted) return;
      // 表单值测通即存：消除「测过了但忘记保存」的坑，配置以刚验证的那份为准。
      if (editing) {
        await _controller.saveConfig(config);
        if (!mounted) return;
        setState(() => _editingConfig = false);
        _notify(l10n.aiDjTestSaved);
      } else {
        _notify(l10n.aiDjTestSucceeded);
      }
    } on SourceFailure catch (failure) {
      if (!mounted) return;
      _notify(aiDjFailureText(l10n, failure), error: true);
    } catch (_) {
      if (!mounted) return;
      _notify(l10n.aiDjRequestFailed, error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _clearConfig() async {
    final l10n = AppLocalizations.of(context)!;
    final navigator = Navigator.of(context, rootNavigator: true);
    final confirmed = await M3EDialog.show<bool>(
      context,
      dialog: M3EDialog(
        title: l10n.aiDjClearConfig,
        content: Text(l10n.aiDjClearConfigConfirm),
        actions: [
          M3EButton.text(
            onPressed: () => navigator.pop(false),
            child: Text(l10n.cancel),
          ),
          settingsDestructiveAction(
            context,
            onPressed: () => navigator.pop(true),
            label: l10n.aiDjClearConfig,
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _controller.clearConfig();
    if (!mounted) return;
    _loadConfigIntoControllers(null);
    setState(() => _editingConfig = true);
  }

  void _notify(String message, {bool error = false}) {
    final NotificationService? notifications = ref.read(
      notificationServiceProvider,
    );
    if (notifications == null) {
      M3ESnackbar.show(context, message: message);
      return;
    }
    if (error) {
      notifications.showErrorSnackBar(message);
    } else {
      notifications.showSuccessSnackBar(message);
    }
  }
}

/// 显式生成进度带：单行阶段文案 + 细进度条 + 停止。
///
/// 只保留一件「正在生成」的说明：不再叠 spinner、阶段步进、等待秒数与
/// 骨架行。静默自动补歌永远不实例化本组件（provider 不设置 progress）。
class _GenerationStrip extends ConsumerWidget {
  const _GenerationStrip({required this.progress, required this.onCancel});

  final AiDjProgress progress;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final title = aiDjPhaseText(l10n, progress);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: context.typeScale.titleSmall),
                const SizedBox(height: 6),
                AiDjThinProgress(
                  value: progress.fraction,
                  semanticLabel: l10n.aiDjGenerationStatus,
                  semanticValue: progress.fraction == null
                      ? null
                      : '${progress.done}/${progress.total}',
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          M3EIconButton(
            key: const Key('aiDjCancelGenerationButton'),
            variant: M3EIconButtonVariant.standard,
            icon: const Icon(Icons.stop_rounded),
            semanticLabel: l10n.aiDjCancelGeneration,
            onPressed: onCancel,
          ),
        ],
      ),
    );
  }
}

/// 「播放全部」分裂按钮的尾部动作。
enum _PlayAllAction { enqueue }

/// 「换一批」分裂按钮的尾部动作。
enum _BatchAction { feed }

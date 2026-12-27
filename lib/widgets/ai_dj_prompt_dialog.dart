/// 发送给 AI 的内容弹窗：本次预览 / 上次发送 / 上次返回。
///
/// 内容放在弹窗里而不是主页面：提示词很长，展开会把 AI 页拉成一条长列表。
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../domain/models/ai_dj.dart';
import '../l10n/app_localizations.dart';
import '../providers/ai_dj_provider.dart';
import '../providers/app_providers.dart';
import '../services/haptics.dart';
import '../theme/m3e_context.dart';
import 'ai_dj_shared.dart';
import 'app_dialogs.dart';
import 'settings/settings_tiles.dart';

/// 打开「发送给 AI 的内容」弹窗。
Future<void> showAiDjPromptDialog(BuildContext context) {
  return M3EDialog.show<void>(context, dialog: const _AiDjPromptDialog());
}

enum _PromptTab { preview, lastSent, lastRaw }

class _AiDjPromptDialog extends ConsumerStatefulWidget {
  const _AiDjPromptDialog();

  @override
  ConsumerState<_AiDjPromptDialog> createState() => _AiDjPromptDialogState();
}

class _AiDjPromptDialogState extends ConsumerState<_AiDjPromptDialog> {
  _PromptTab _tab = _PromptTab.preview;
  AiPrompt? _preview;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    unawaited(_loadPreview());
  }

  Future<void> _loadPreview() async {
    final prompt = await ref.read(aiDjControllerProvider).previewPrompt();
    if (!mounted) return;
    setState(() {
      _preview = prompt;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final state = ref.watch(aiDjProvider);
    final preferences = state.preferences;
    final sections = [
      for (final section in AiUpstreamSection.values)
        if (preferences.sections.contains(section))
          aiDjSectionLabel(l10n, section),
    ].join('、');
    final summary = l10n.aiDjSendSummary(
      sections.isEmpty ? l10n.aiDjSectionsNone : sections,
    );
    final bodyHeight = (MediaQuery.sizeOf(context).height * 0.42).clamp(
      220.0,
      420.0,
    );

    return M3EDialog(
      titleMaxLines: 2,
      key: const Key('aiDjPromptDialog'),
      title: l10n.aiDjTransparencyTitle,
      subhead: summary,
      content: SizedBox(
        width: appDialogWidth(context),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            M3ESegmentedButton<_PromptTab>(
              segments: [
                M3ESegment(
                  value: _PromptTab.preview,
                  label: l10n.aiDjPromptTabPreview,
                ),
                M3ESegment(
                  value: _PromptTab.lastSent,
                  label: l10n.aiDjPromptTabLastSent,
                ),
                M3ESegment(
                  value: _PromptTab.lastRaw,
                  label: l10n.aiDjPromptTabLastRaw,
                ),
              ],
              selected: {_tab},
              showSelectedIcon: false,
              onSelectionChanged: (selection) {
                if (selection.isEmpty) return;
                if (selection.first != _tab) {
                  HapticsService.selectionClick();
                }
                setState(() => _tab = selection.first);
              },
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: bodyHeight,
              child: SingleChildScrollView(
                child: switch (_tab) {
                  _PromptTab.preview => _buildPreview(l10n, state),
                  _PromptTab.lastSent => _buildLastSent(l10n, state),
                  _PromptTab.lastRaw => _buildLastRaw(l10n, state),
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        M3EButton.text(
          key: const Key('aiDjPromptCloseButton'),
          onPressed: () => Navigator.of(context, rootNavigator: true).pop(),
          child: Text(l10n.close),
        ),
      ],
    );
  }

  Widget _buildPreview(AppLocalizations l10n, AiDjState state) {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 24),
        child: Center(child: M3ELoadingIndicator()),
      );
    }
    final prompt = _preview;
    if (prompt == null) {
      return Text(
        state.hasConfig ? l10n.aiDjPromptUnavailable : l10n.aiDjNotConfigured,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _promptBlock(l10n, l10n.aiDjSystemPrompt, prompt.systemPrompt),
        const SizedBox(height: 8),
        _promptBlock(l10n, l10n.aiDjUserPrompt, prompt.userPrompt, copy: true),
      ],
    );
  }

  Widget _buildLastSent(AppLocalizations l10n, AiDjState state) {
    final prompt = state.lastSentPrompt;
    if (prompt == null) return Text(l10n.aiDjNoLastPrompt);
    return _promptBlock(
      l10n,
      l10n.aiDjLastSentPrompt,
      prompt.combined,
      copy: true,
    );
  }

  Widget _buildLastRaw(AppLocalizations l10n, AiDjState state) {
    final raw = state.lastRawResponse;
    if (raw == null || raw.trim().isEmpty) {
      return Text(l10n.aiDjNoLastResponse);
    }
    return _promptBlock(l10n, l10n.aiDjLastRawResponse, raw, copy: true);
  }

  Widget _promptBlock(
    AppLocalizations l10n,
    String title,
    String content, {
    bool copy = false,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh,
        borderRadius: M3EShapes.radiusMedium,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(title, style: context.typeScale.labelMedium),
              ),
              if (copy)
                M3EButton.text(
                  key: const Key('aiDjCopyPromptButton'),
                  onPressed: () => _copy(l10n, content),
                  child: Text(l10n.aiDjCopyPrompt),
                ),
            ],
          ),
          const SizedBox(height: 4),
          SelectableText(
            content,
            style: context.typeScale.bodySmall.copyWith(
              fontFamily: 'monospace',
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _copy(AppLocalizations l10n, String content) async {
    HapticsService.lightImpact();
    await Clipboard.setData(ClipboardData(text: content));
    if (!mounted) return;
    showAppMessage(context, ref, l10n.aiDjPromptCopied, success: true);
  }
}

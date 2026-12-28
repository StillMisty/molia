/// 首次引导：四屏、全程可跳过，渲染在壳层之前（不是路由、不是导航目的地）。
///
/// 只写现有 provider / 设置：渠道开关走 [SourcesProvider]，默认音质与省流走
/// [SourcesProvider] / [DataSaverService]；流程自身只持有当前步骤，不镜像任何
/// 设置值。不联网、不登录。
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../providers/app_providers.dart';
import '../theme/app_spacing.dart';
import '../theme/m3e_context.dart';
import '../domain/models/source.dart' show SourceKind;
import '../widgets/adaptive_layout.dart';
import '../widgets/app_page_padding.dart';
import '../widgets/cross_fade_swap.dart';
import '../widgets/labels/source_quality_label.dart';
import '../widgets/predictive_back.dart';
import '../widgets/responsive.dart';
import '../widgets/settings/settings_tiles.dart';

class OnboardingFlow extends ConsumerStatefulWidget {
  const OnboardingFlow({super.key, required this.onFinished});

  /// 完成 / 跳过都走同一个回调：壳层负责写设备本地标记并切回正常骨架。
  final Future<void> Function() onFinished;

  @override
  ConsumerState<OnboardingFlow> createState() => _OnboardingFlowState();
}

class _OnboardingFlowState extends ConsumerState<OnboardingFlow> {
  static const int _stepCount = 4;

  int _step = 0;
  bool _finishing = false;

  /// 预测返回回上一步的跟手进度（0 = 当前步，1 = 上一步）。
  final ValueNotifier<double> _backPreview = ValueNotifier<double>(0);

  @override
  void dispose() {
    _backPreview.dispose();
    super.dispose();
  }

  Future<void> _finish() async {
    if (_finishing) return;
    setState(() => _finishing = true);
    await widget.onFinished();
  }

  void _next() {
    if (_step >= _stepCount - 1) {
      unawaited(_finish());
      return;
    }
    setState(() => _step++);
  }

  void _back() {
    if (_step == 0) return;
    setState(() => _step--);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final scheme = Theme.of(context).colorScheme;
    final layout = AdaptiveLayoutScope.of(context);
    final short = layout.isShortViewport;
    final pagePadding = appPagePadding(
      context,
      pageType: ResponsivePageType.browse,
    );
    final verticalTop = short ? AppSpacing.sm : AppSpacing.md;
    final verticalBottom = short ? AppSpacing.sm : 20.0;
    return PredictiveBackRegion(
      canHandle: () =>
          _step > 0 &&
          !_finishing &&
          (ModalRoute.of(context)?.isCurrent ?? true),
      progress: _backPreview,
      onCommit: () {
        if (_step > 0 && !_finishing) _back();
      },
      child: PopScope(
        // 步骤不是路由：系统返回默认会直接退出应用。第一步允许退出（等价
        // 「这次不引导了」）；后续步骤先退回上一步，首次引导不会因误触返回
        // 被整个关掉。
        canPop: _step == 0,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop || _finishing) return;
          _back();
        },
        child: Scaffold(
          body: SafeArea(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                pagePadding.left,
                verticalTop,
                pagePadding.right,
                verticalBottom,
              ),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: ValueListenableBuilder<double>(
                    valueListenable: _backPreview,
                    builder: (context, preview, _) {
                      final double retreat = preview.clamp(0.0, 1.0);
                      final double progress =
                          ((_step + 1 - retreat) / _stepCount).clamp(0.0, 1.0);
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          LayoutBuilder(
                            builder: (context, constraints) => Row(
                              children: [
                                Expanded(
                                  child: Semantics(
                                    label: l10n.onboardingStep(
                                      _step + 1,
                                      _stepCount,
                                    ),
                                    child: M3EProgressIndicator.linear(
                                      value: progress,
                                      linearSize: M3EProgressIndicatorSize.s,
                                      strokeWidth: 4,
                                    ),
                                  ),
                                ),
                                if (constraints.maxWidth >= 320) ...[
                                  const SizedBox(width: AppSpacing.md),
                                  Text(
                                    l10n.onboardingStep(_step + 1, _stepCount),
                                    style: context.typeScale.labelMedium
                                        .copyWith(
                                          color: scheme.onSurfaceVariant,
                                        ),
                                  ),
                                ],
                                const SizedBox(width: AppSpacing.xs),
                                M3EButton.text(
                                  key: const Key('onboardingSkip'),
                                  onPressed: _finishing ? null : _finish,
                                  child: Text(l10n.onboardingSkip),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: AppSpacing.sm),
                          Expanded(
                            child: retreat > 0 && _step > 0
                                ? Stack(
                                    children: [
                                      Positioned.fill(
                                        child: Opacity(
                                          opacity: retreat,
                                          child: SingleChildScrollView(
                                            child: _buildStep(
                                              context,
                                              ref,
                                              l10n,
                                              _step - 1,
                                            ),
                                          ),
                                        ),
                                      ),
                                      Positioned.fill(
                                        child: IgnorePointer(
                                          child: Opacity(
                                            opacity: 1 - retreat,
                                            child: SingleChildScrollView(
                                              child: _buildStep(
                                                context,
                                                ref,
                                                l10n,
                                                _step,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  )
                                : CrossFadeSwap(
                                    value: _step,
                                    child: SingleChildScrollView(
                                      child: _buildStep(
                                        context,
                                        ref,
                                        l10n,
                                        _step,
                                      ),
                                    ),
                                  ),
                          ),
                          SizedBox(
                            height: short ? AppSpacing.sm : AppSpacing.md,
                          ),
                          SizedBox(
                            width: double.infinity,
                            child: Wrap(
                              alignment: WrapAlignment.spaceBetween,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              spacing: AppSpacing.sm,
                              runSpacing: AppSpacing.sm,
                              children: [
                                if (_step > 0)
                                  M3EButton.text(
                                    key: const Key('onboardingBack'),
                                    onPressed: _finishing ? null : _back,
                                    child: Text(l10n.onboardingBack),
                                  ),
                                M3EButton.filled(
                                  key: const Key('onboardingNext'),
                                  onPressed: _finishing ? null : _next,
                                  child: Text(
                                    _step == _stepCount - 1
                                        ? l10n.onboardingStart
                                        : l10n.onboardingNext,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildStep(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
    int step,
  ) => switch (step) {
    0 => _textStep(
      context,
      icon: Icons.shield_rounded,
      title: l10n.onboardingPrivacyTitle,
      body: l10n.onboardingPrivacyBody,
      noteTitle: l10n.onboardingPrivacyScriptsTitle,
      noteBody: l10n.onboardingPrivacyScriptsBody,
    ),
    1 => _channelsStep(context, ref, l10n),
    2 => _qualityStep(context, ref, l10n),
    _ => _optionalStep(context, l10n),
  };

  Widget _textStep(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String body,
    String? noteTitle,
    String? noteBody,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 12),
        Icon(icon, size: 44, color: scheme.primary),
        const SizedBox(height: 16),
        Text(title, style: context.emphasizedTypeScale.headlineSmall),
        const SizedBox(height: 12),
        Text(body, style: context.typeScale.bodyLarge),
        if (noteTitle != null && noteBody != null) ...[
          const SizedBox(height: 24),
          Text(noteTitle, style: context.typeScale.titleMedium),
          const SizedBox(height: 6),
          Text(
            noteBody,
            style: context.typeScale.bodyMedium.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
  }

  Widget _channelsStep(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
  ) {
    final sources = ref.watch(sourcesProvider);
    final controller = ref.read(sourcesControllerProvider);
    final ready = sources.initialized;
    final channels = sources.channels;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 12),
        Text(
          l10n.onboardingChannelsTitle,
          style: context.emphasizedTypeScale.headlineSmall,
        ),
        const SizedBox(height: 8),
        Text(l10n.onboardingChannelsBody, style: context.typeScale.bodyLarge),
        const SizedBox(height: 16),
        if (!ready)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: Row(
              children: [
                const M3ELoadingIndicator(),
                const SizedBox(width: 12),
                Text(
                  l10n.onboardingChannelsPreparing,
                  style: context.typeScale.bodyMedium,
                ),
              ],
            ),
          )
        else
          SettingsSectionCard(
            children: [
              for (final channel in channels)
                SettingsSwitchTile(
                  switchKey: ValueKey<String>(
                    'onboardingChannel-${channel.key}',
                  ),
                  icon: _channelIcon(channel.kind),
                  title: channel.displayName,
                  subtitle: '',
                  value: channel.enabled,
                  onChanged: (value) => unawaited(
                    controller.setChannelEnabled(channel.key, value),
                  ),
                ),
            ],
          ),
      ],
    );
  }

  static IconData _channelIcon(SourceKind kind) => switch (kind) {
    SourceKind.lx => Icons.code_rounded,
    SourceKind.anyListen => Icons.cloud_rounded,
    SourceKind.local => Icons.folder_rounded,
    SourceKind.builtin => Icons.radio_rounded,
  };

  Widget _qualityStep(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
  ) {
    final sources = ref.watch(sourcesProvider);
    final controller = ref.read(sourcesControllerProvider);
    final dataSaver = ref.watch(maybeDataSaverServiceProvider);
    final quality = sources.preferredQuality;
    final options = sources.qualityOptions;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 12),
        Text(
          l10n.onboardingQualityTitle,
          style: context.emphasizedTypeScale.headlineSmall,
        ),
        const SizedBox(height: 8),
        Text(l10n.onboardingQualityBody, style: context.typeScale.bodyLarge),
        const SizedBox(height: 20),
        Text(l10n.onboardingQualityLabel, style: context.typeScale.titleSmall),
        const SizedBox(height: 8),
        SettingsSelectRow<String>(
          key: const Key('onboardingQuality'),
          icon: Icons.high_quality_rounded,
          title: l10n.onboardingQualityLabel,
          value: quality,
          options: [
            for (final option in options)
              (option.value, sourceQualityLabel(l10n, option.value)),
          ],
          onChanged: (value) =>
              unawaited(controller.setPreferredQuality(value)),
        ),
        if (dataSaver != null) ...[
          const SizedBox(height: 24),
          SettingsSwitchTile(
            switchKey: const Key('onboardingDataSaver'),
            icon: Icons.data_saver_on_rounded,
            title: l10n.onboardingDataSaver,
            subtitle: l10n.onboardingDataSaverHint,
            value: dataSaver.enabled,
            onChanged: (value) {
              final controller = ref.read(dataSaverServiceControllerProvider);
              if (controller != null) {
                unawaited(controller.setEnabled(value));
              }
            },
          ),
        ],
      ],
    );
  }

  Widget _optionalStep(BuildContext context, AppLocalizations l10n) {
    final scheme = Theme.of(context).colorScheme;
    Widget row(String title, String body) => Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: context.typeScale.titleMedium),
          const SizedBox(height: 4),
          Text(
            body,
            style: context.typeScale.bodyMedium.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 12),
        Text(
          l10n.onboardingOptionalTitle,
          style: context.emphasizedTypeScale.headlineSmall,
        ),
        row(l10n.onboardingOptionalSync, l10n.onboardingOptionalSyncBody),
        row(l10n.onboardingOptionalAi, l10n.onboardingOptionalAiBody),
        const SizedBox(height: 20),
        Text(
          l10n.onboardingOptionalNoAccount,
          style: context.typeScale.bodyMedium.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

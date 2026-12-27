/// 显式生成进度带：单行阶段文案 + 细进度条 + 停止。
///
/// 只保留一件「正在生成」的说明：不再叠 spinner、阶段步进、等待秒数与
/// 骨架行。静默自动补歌永远不实例化本组件（provider 不设置 progress）。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../domain/models/ai_dj.dart';
import '../l10n/app_localizations.dart';
import '../theme/m3e_context.dart';
import 'ai_dj_shared.dart';
import 'ai_dj_waiting.dart';

class AiDjGenerationStrip extends ConsumerWidget {
  const AiDjGenerationStrip({
    super.key,
    required this.progress,
    required this.onCancel,
  });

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

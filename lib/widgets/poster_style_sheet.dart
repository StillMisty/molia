/// 海报样式弹层内容：字体 / 取色来源 / 封面 / 自定义色。
///
/// 歌词海报把常驻底栏的样式行收进「样式」弹层，底栏只留一个主操作与一个
/// 溢出菜单；这里只负责展示与回调，状态仍由海报页持有并负责重新生成。
library;

import 'dart:math' as math;

import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../services/poster/poster_style_settings.dart';
import '../theme/m3e_context.dart';
import 'select_dialog.dart';
import 'simple_modal_body.dart';

/// 海报样式弹层。
class PosterStyleSheet extends StatelessWidget {
  const PosterStyleSheet({
    super.key,
    required this.fontLabel,
    required this.fontValue,
    required this.onPickFont,
    required this.colorSource,
    required this.hasArtwork,
    required this.onColorSourceChanged,
    required this.customColorLabel,
    required this.customColorHex,
    required this.customColor,
    required this.onPickCustomColor,
    required this.coverLabel,
    required this.coverValue,
    this.coverThumbnail,
    this.onPickCover,
  });

  final String fontLabel;
  final String fontValue;
  final VoidCallback onPickFont;

  final PosterColorSource colorSource;
  final bool hasArtwork;
  final ValueChanged<PosterColorSource> onColorSourceChanged;

  final String customColorLabel;
  final String customColorHex;
  final int customColor;
  final VoidCallback onPickCustomColor;

  final String coverLabel;
  final String coverValue;
  final Widget? coverThumbnail;
  final VoidCallback? onPickCover;

  /// 行尾值控件最大宽度：过窄 / 大字号下整行换成上下堆叠。
  static const double _maxValueWidth = 190;
  static const double _stackedThreshold = 300;

  String _colorSourceLabel(AppLocalizations l10n, PosterColorSource source) {
    return switch (source) {
      PosterColorSource.appTheme => l10n.posterColorSourceAppTheme,
      PosterColorSource.artwork => l10n.posterColorSourceArtwork,
      PosterColorSource.custom => l10n.posterColorSourceCustom,
    };
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final scheme = Theme.of(context).colorScheme;
    return SimpleModalBody(
      children: [
        _settingRow(
          context,
          label: fontLabel,
          value: M3EButton(
            key: const Key('posterStyleFont'),
            style: M3EButtonStyle.text,
            onPressed: onPickFont,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    fontValue,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 4),
                const Icon(Icons.expand_more_rounded, size: 18),
              ],
            ),
          ),
        ),
        const SizedBox(height: 4),
        _settingRow(
          context,
          label: l10n.posterColorSource,
          value: Builder(
            builder: (context) => M3EButton(
              key: const Key('posterStyleColorSource'),
              style: M3EButtonStyle.text,
              onPressed: () => showAppSelectDialog<PosterColorSource>(
                context,
                title: l10n.posterColorSource,
                value: colorSource,
                closeLabel: l10n.close,
                optionKeyPrefix: 'posterColorSourceOption',
                options: [
                  (PosterColorSource.appTheme, l10n.posterColorSourceAppTheme),
                  (PosterColorSource.artwork, l10n.posterColorSourceArtwork),
                  (PosterColorSource.custom, l10n.posterColorSourceCustom),
                ],
                icons: const {
                  PosterColorSource.appTheme: Icons.brightness_auto_rounded,
                  PosterColorSource.artwork: Icons.image_rounded,
                  PosterColorSource.custom: Icons.palette_rounded,
                },
                optionEnabled: (source) =>
                    source != PosterColorSource.artwork || hasArtwork,
                onSelected: onColorSourceChanged,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      _colorSourceLabel(l10n, colorSource),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 4),
                  const Icon(Icons.expand_more_rounded, size: 18),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 4),
        _settingRow(
          context,
          label: coverLabel,
          value: M3EButton(
            key: const Key('posterStyleCover'),
            style: M3EButtonStyle.text,
            onPressed: onPickCover,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (coverThumbnail != null) ...[
                  coverThumbnail!,
                  const SizedBox(width: 8),
                ],
                Flexible(
                  child: Text(
                    coverValue,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 4),
                Icon(
                  Icons.expand_more_rounded,
                  size: 18,
                  color: scheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
        if (colorSource == PosterColorSource.custom) ...[
          const SizedBox(height: 4),
          _settingRow(
            context,
            label: customColorLabel,
            value: M3EButton(
              key: const Key('posterStyleCustomColor'),
              style: M3EButtonStyle.text,
              onPressed: onPickCustomColor,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 20,
                    height: 20,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Color(customColor),
                      border: Border.all(color: scheme.outlineVariant),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      customColorHex,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.typeScale.bodyMedium,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _settingRow(
    BuildContext context, {
    required String label,
    required Widget value,
  }) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final stacked =
            constraints.maxWidth < _stackedThreshold ||
            MediaQuery.textScalerOf(context).scale(1) > 1.3;
        final labelWidget = Text(label, style: context.typeScale.bodyMedium);
        if (stacked) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              labelWidget,
              const SizedBox(height: 4),
              Align(alignment: Alignment.centerRight, child: value),
            ],
          );
        }
        final valueWidth = math.min(
          _maxValueWidth,
          constraints.maxWidth * 0.55,
        );
        return Row(
          children: [
            Expanded(child: labelWidget),
            const SizedBox(width: 12),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: valueWidth),
              child: Align(alignment: Alignment.centerRight, child: value),
            ),
          ],
        );
      },
    );
  }
}

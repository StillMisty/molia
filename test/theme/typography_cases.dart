import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:molia/theme/app_theme.dart';

void main() {
  const seed = Color(0xFF2196F3);

  test('Material 基础主题启用 material2025 的 emphasized 字阶', () {
    final scheme = ColorScheme.fromSeed(seedColor: seed);
    final theme = buildAppThemeData(scheme);

    expect(
      identical(theme.typography.englishLike, Typography.englishLike2025),
      isTrue,
    );
    expect(identical(theme.typography.dense, Typography.dense2025), isTrue);
    expect(identical(theme.typography.tall, Typography.tall2025), isTrue);
    expect(theme.textTheme.titleMediumEmphasized, isNotNull);
    expect(theme.textTheme.bodyMediumEmphasized, isNotNull);
    // baseline 几何保持 2021 规格，新增的只是 emphasized 变体。
    expect(
      theme.typography.englishLike.titleMedium?.fontSize,
      Typography.englishLike2021.titleMedium?.fontSize,
    );
  });

  test('应用字体同步到 Material emphasized 与 M3E emphasized 两套字阶', () {
    final scheme = ColorScheme.fromSeed(seedColor: seed);
    final theme = buildAppThemeData(scheme, fontFamily: 'Brand');
    final m3e = buildM3EThemeData(theme);

    expect(theme.textTheme.bodyMedium?.fontFamily, 'Brand');
    expect(theme.textTheme.bodyMediumEmphasized?.fontFamily, 'Brand');
    expect(theme.textTheme.titleMediumEmphasized?.fontFamily, 'Brand');
    expect(m3e.typography.baseline.bodyMedium.fontFamily, 'Brand');
    expect(m3e.typography.emphasized.bodyMedium.fontFamily, 'Brand');
  });
}

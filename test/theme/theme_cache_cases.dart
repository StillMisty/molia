import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:molia/theme/app_theme.dart';
import 'package:molia/theme/scheme_builder.dart';

/// 主题派生缓存：结果必须与直接构造完全一致，且不同方案 / 平台 / 字体不串用。
M3EThemeData _referenceM3EThemeData(ThemeData theme) {
  final data = M3EThemeData.fromMaterial(theme);
  final body = theme.textTheme.bodyMedium;
  final fontFamily = body?.fontFamily;
  final fontFamilyFallback = body?.fontFamilyFallback;
  if (fontFamily == null &&
      (fontFamilyFallback == null || fontFamilyFallback.isEmpty)) {
    return data;
  }
  return data.copyWith(
    typography: data.typography.apply(
      fontFamily: fontFamily,
      fontFamilyFallback: fontFamilyFallback,
    ),
  );
}

void _expectSameM3E(M3EThemeData actual, M3EThemeData expected) {
  expect(actual.brightness, expected.brightness);
  expect(actual.colorScheme.brightness, expected.colorScheme.brightness);
  expect(actual.colorScheme.primary, expected.colorScheme.primary);
  expect(actual.colorScheme.surface, expected.colorScheme.surface);
  expect(actual.colorScheme.onSurface, expected.colorScheme.onSurface);
  expect(
    actual.colorScheme.surfaceContainer,
    expected.colorScheme.surfaceContainer,
  );
  expect(actual.colorScheme.outlineStrong, expected.colorScheme.outlineStrong);
  expect(actual.iconTheme, expected.iconTheme);
  expect(actual.visualDensity, expected.visualDensity);
  expect(actual.platform, expected.platform);
  expect(actual.useMaterial3, expected.useMaterial3);
  expect(actual.splashColor, expected.splashColor);
  expect(actual.highlightColor, expected.highlightColor);
  for (final role in M3ETypeRole.values) {
    expect(
      actual.typography.baseline.roleStyle(role),
      expected.typography.baseline.roleStyle(role),
      reason: 'baseline $role 不一致',
    );
    expect(
      actual.typography.emphasized.roleStyle(role),
      expected.typography.emphasized.roleStyle(role),
      reason: 'emphasized $role 不一致',
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('应用 Typography 缓存与 Typography.material2025 逐平台 / 明暗 / 种子一致', () {
    const seeds = [Color(0xFF2196F3), Color(0xFF7C4DFF)];
    const platforms = [
      TargetPlatform.android,
      TargetPlatform.iOS,
      TargetPlatform.linux,
      TargetPlatform.macOS,
      TargetPlatform.windows,
    ];
    for (final platform in platforms) {
      debugDefaultTargetPlatformOverride = platform;
      for (final brightness in Brightness.values) {
        for (final seed in seeds) {
          final scheme = buildColorScheme(seed, brightness);
          final theme = buildAppThemeData(scheme);
          final expected = Typography.material2025(
            platform: platform,
            colorScheme: scheme,
          );
          expect(
            theme.typography,
            expected,
            reason: '${platform.name} / ${brightness.name} / $seed',
          );
          expect(theme.typography.englishLike, Typography.englishLike2025);
        }
      }
    }
    debugDefaultTargetPlatformOverride = null;
  });

  test('同一方案复用 Typography 实例；亮度 / 表面色 / 平台变化各自失效', () {
    const seed = Color(0xFF2196F3);
    final light = buildColorScheme(seed, Brightness.light);
    final dark = buildColorScheme(seed, Brightness.dark);

    expect(
      identical(
        buildAppThemeData(light).typography,
        buildAppThemeData(buildColorScheme(seed, Brightness.light)).typography,
      ),
      isTrue,
    );
    expect(
      identical(
        buildAppThemeData(light).typography,
        buildAppThemeData(dark).typography,
      ),
      isFalse,
    );

    final changedSurface = light.copyWith(
      surface: const Color(0xFF102030),
      onSurface: const Color(0xFFFAFAFA),
    );
    final changedTheme = buildAppThemeData(changedSurface);
    expect(
      identical(changedTheme.typography, buildAppThemeData(light).typography),
      isFalse,
    );
    expect(
      changedTheme.typography,
      Typography.material2025(
        platform: defaultTargetPlatform,
        colorScheme: changedSurface,
      ),
    );
    expect(changedTheme.textTheme.bodyMedium?.color, changedSurface.onSurface);

    // 自定义字体只作用到 textTheme，不改变共享的 typography 几何缓存。
    final branded = buildAppThemeData(light, fontFamily: 'Brand');
    expect(branded.textTheme.bodyMedium?.fontFamily, 'Brand');
    expect(
      buildAppThemeData(light).textTheme.bodyMedium?.fontFamily,
      isNot('Brand'),
    );
  });

  test('M3E 主题缓存与 fromMaterial + 字体同步的参考实现一致', () {
    const seed = Color(0xFF2196F3);
    for (final brightness in Brightness.values) {
      final scheme = buildColorScheme(seed, brightness);
      final themes = [
        buildAppThemeData(scheme),
        buildAppThemeData(scheme, fontFamily: 'Brand'),
        buildAppThemeData(
          scheme,
          platformDefaultFontFamily: 'Microsoft YaHei UI',
          platformDefaultFontFallbacks: const ['Segoe UI', 'Microsoft YaHei'],
        ),
      ];
      for (final theme in themes) {
        final actual = buildM3EThemeData(theme);
        _expectSameM3E(actual, _referenceM3EThemeData(theme));
        expect(
          identical(actual, buildM3EThemeData(theme)),
          isTrue,
          reason: '同一 ThemeData 实例复用 M3E 主题',
        );
      }
    }
  });

  test('M3E emphasized 字阶按字体缓存、字体切换不串用', () {
    final light = buildAppThemeData(
      buildColorScheme(const Color(0xFF2196F3), Brightness.light),
      fontFamily: 'Brand',
    );
    final dark = buildAppThemeData(
      buildColorScheme(const Color(0xFF2196F3), Brightness.dark),
      fontFamily: 'Brand',
    );
    final otherFont = buildAppThemeData(
      buildColorScheme(const Color(0xFF2196F3), Brightness.light),
      fontFamily: 'Other',
    );

    final lightData = buildM3EThemeData(light);
    final darkData = buildM3EThemeData(dark);
    final otherData = buildM3EThemeData(otherFont);

    expect(
      identical(
        lightData.typography.emphasized,
        darkData.typography.emphasized,
      ),
      isTrue,
      reason: '字号 / 颜色变化不影响 emphasized 字体派生',
    );
    expect(lightData.typography.emphasized.bodyMedium.fontFamily, 'Brand');
    expect(otherData.typography.emphasized.bodyMedium.fontFamily, 'Other');
    expect(
      identical(
        lightData.typography.emphasized,
        otherData.typography.emphasized,
      ),
      isFalse,
    );
    _expectSameM3E(otherData, _referenceM3EThemeData(otherFont));
  });
}

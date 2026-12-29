import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, listEquals;
import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import 'app_semantic_colors.dart';
import 'page_deck_transition.dart';

/// 扫码登录二维码固定黑 / 白：扫码器不保证支持反色，不能跟随暗色主题。
///
/// 放主题基建而不是页面：颜色架构测试只允许 `lib/theme/app_theme.dart`
/// 出现原始颜色字面量。
const Color kQrModuleColor = Color(0xFF000000);
const Color kQrBackgroundColor = Color(0xFFFFFFFF);

/// 应用排版缓存键：`Typography.material2025` 只由平台、亮度和实际着色用的
/// 两个表面颜色决定（`black` / `white` 的字形几何与平台常量无关方案）。
typedef _TypographyCacheKey = ({
  TargetPlatform platform,
  Brightness brightness,
  Color dark,
  Color light,
});

const int _typographyCacheMaxSize = 8;
final Map<_TypographyCacheKey, Typography> _typographyCache = {};
final Map<TargetPlatform, TextTheme> _resolvedTypefaceCache = {};

/// 按平台构造一次未着色 typeface（含补全 emphasized 基准样式）后缓存：
/// 平台 typeface 是常量，不会随亮度 / 字体切换变化，每帧重建只会白复制
/// 15 个 emphasized TextStyle。逻辑与 `Typography.material2025` 同源。
TextTheme _resolvedTypefaceFor(TargetPlatform platform) =>
    _resolvedTypefaceCache[platform] ??= _withEmphasizedFromBaseline(
      switch (platform) {
        TargetPlatform.iOS => Typography.cupertino,
        TargetPlatform.android ||
        TargetPlatform.fuchsia => Typography.mountainView,
        TargetPlatform.windows => Typography.redmond,
        TargetPlatform.macOS => Typography.redwoodCity,
        TargetPlatform.linux => Typography.helsinki,
      },
    );

TextTheme _withEmphasizedFromBaseline(TextTheme textTheme) {
  TextStyle? emphasize(TextStyle? emphasized, TextStyle? baseline) {
    if (emphasized != null || baseline == null) return emphasized;
    final String? debugLabel = baseline.debugLabel;
    return baseline.copyWith(
      debugLabel: debugLabel == null ? null : '${debugLabel}Emphasized',
    );
  }

  return textTheme.copyWith(
    displayLargeEmphasized: emphasize(
      textTheme.displayLargeEmphasized,
      textTheme.displayLarge,
    ),
    displayMediumEmphasized: emphasize(
      textTheme.displayMediumEmphasized,
      textTheme.displayMedium,
    ),
    displaySmallEmphasized: emphasize(
      textTheme.displaySmallEmphasized,
      textTheme.displaySmall,
    ),
    headlineLargeEmphasized: emphasize(
      textTheme.headlineLargeEmphasized,
      textTheme.headlineLarge,
    ),
    headlineMediumEmphasized: emphasize(
      textTheme.headlineMediumEmphasized,
      textTheme.headlineMedium,
    ),
    headlineSmallEmphasized: emphasize(
      textTheme.headlineSmallEmphasized,
      textTheme.headlineSmall,
    ),
    titleLargeEmphasized: emphasize(
      textTheme.titleLargeEmphasized,
      textTheme.titleLarge,
    ),
    titleMediumEmphasized: emphasize(
      textTheme.titleMediumEmphasized,
      textTheme.titleMedium,
    ),
    titleSmallEmphasized: emphasize(
      textTheme.titleSmallEmphasized,
      textTheme.titleSmall,
    ),
    bodyLargeEmphasized: emphasize(
      textTheme.bodyLargeEmphasized,
      textTheme.bodyLarge,
    ),
    bodyMediumEmphasized: emphasize(
      textTheme.bodyMediumEmphasized,
      textTheme.bodyMedium,
    ),
    bodySmallEmphasized: emphasize(
      textTheme.bodySmallEmphasized,
      textTheme.bodySmall,
    ),
    labelLargeEmphasized: emphasize(
      textTheme.labelLargeEmphasized,
      textTheme.labelLarge,
    ),
    labelMediumEmphasized: emphasize(
      textTheme.labelMediumEmphasized,
      textTheme.labelMedium,
    ),
    labelSmallEmphasized: emphasize(
      textTheme.labelSmallEmphasized,
      textTheme.labelSmall,
    ),
  );
}

/// 每帧的 `Typography.material2025` 结果：按真实依赖做有界值缓存，避免
/// 动画期间每次重建都重新拷贝两套 TextTheme；不同亮度 / 表面颜色 / 平台
/// 各自独立键，不会串用方案。
Typography _buildAppTypography(TargetPlatform platform, ColorScheme scheme) {
  final brightness = scheme.brightness;
  final isLight = brightness == Brightness.light;
  final dark = isLight ? scheme.onSurface : scheme.surface;
  final light = isLight ? scheme.surface : scheme.onSurface;
  final key = (
    platform: platform,
    brightness: brightness,
    dark: dark,
    light: light,
  );
  final cached = _typographyCache[key];
  if (cached != null) return cached;
  final typeface = _resolvedTypefaceFor(platform);
  final typography = Typography(
    platform: null,
    black: typeface.apply(
      displayColor: dark,
      bodyColor: dark,
      decorationColor: dark,
    ),
    white: typeface.apply(
      displayColor: light,
      bodyColor: light,
      decorationColor: light,
    ),
    englishLike: Typography.englishLike2025,
    dense: Typography.dense2025,
    tall: Typography.tall2025,
  );
  if (_typographyCache.length >= _typographyCacheMaxSize) {
    _typographyCache.remove(_typographyCache.keys.first);
  }
  _typographyCache[key] = typography;
  return typography;
}

/// M3E 主题数据构造缓存：键是 ThemeData 实例（immutable），避免同一主题
/// 重复构造颜色映射与排版；跨测试不会命中不同实例。
final Expando<M3EThemeData> _m3eThemeCache = Expando<M3EThemeData>(
  'molia.m3e.themeData',
);

/// M3E 固定字阶模板：内容与方案 / 字体无关，按需建一次。
final M3ETypeScale _m3eBaselineFallback = M3ETypeScale.baseline();
final M3ETypeScale _m3eEmphasizedTemplate = M3ETypeScale.emphasized();

/// 单个字体族的 emphasized 字阶缓存（字体是唯一影响输入）。
String? _m3eEmphasizedFontFamily;
List<String>? _m3eEmphasizedFontFallback;
M3ETypeScale? _m3eEmphasizedApplied;

M3ETypeScale _m3eEmphasizedFor({
  required String? fontFamily,
  required List<String>? fontFamilyFallback,
}) {
  final cached = _m3eEmphasizedApplied;
  if (cached != null &&
      _m3eEmphasizedFontFamily == fontFamily &&
      listEquals(_m3eEmphasizedFontFallback, fontFamilyFallback)) {
    return cached;
  }
  final scale = _m3eEmphasizedTemplate.apply(
    fontFamily: fontFamily,
    fontFamilyFallback: fontFamilyFallback,
  );
  _m3eEmphasizedFontFamily = fontFamily;
  _m3eEmphasizedFontFallback = fontFamilyFallback == null
      ? null
      : List<String>.unmodifiable(fontFamilyFallback);
  _m3eEmphasizedApplied = scale;
  return scale;
}

/// 应用 ThemeData 的唯一构建入口：`ThemeProvider` 只产出 ColorScheme，
/// 其余组件默认值/语义扩展在这里集中展开，避免 main.dart 与各页面
/// 各自覆写造成「同语义不同颜色」。
///
/// 只做与配色契约相关的全局配置；具体组件的颜色覆写应优先靠 M3E 默认值。
///
/// [fontFamily] 为设置页「应用字体」选中的设备字体族名；为 null 时使用
/// [platformDefaultFontFamily]（Windows 启动时从系统 `MessageFont` 读取，
/// 中文系统即微软雅黑 UI），再没有才走 ThemeData 的平台默认排版。
///
/// 不能依赖 ThemeData 在 Windows 上的默认排版当作「系统字体」：它硬编码
/// Segoe UI（Material Redmond 排版），中文靠 DirectWrite 逐字回退，而
/// Flutter 不保证回退结果（flutter/flutter#103811）。[platformDefaultFontFallbacks]
/// 只跟系统默认字体一起注入；自定义字体不追加，保持用户选择。
ThemeData buildAppThemeData(
  ColorScheme scheme, {
  SystemUiOverlayStyle? systemUiOverlayStyle,
  String? fontFamily,
  String? platformDefaultFontFamily,
  List<String>? platformDefaultFontFallbacks,
}) {
  final useSystemFont = fontFamily == null && platformDefaultFontFamily != null;
  return ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    // Material 3 Expressive 基线排版（material_ui 1.14）：baseline 字号 / 行高
    // 与 2021 规格一致，额外提供各字阶的 emphasized 变体；M3E 侧仍由
    // buildM3EThemeData 同步字体，Material 基础件也拿到同一套 expressive 字阶。
    typography: _buildAppTypography(defaultTargetPlatform, scheme),
    // 自定义字体优先，其次系统 UI 字体，最后引擎默认（null）。
    fontFamily: fontFamily ?? platformDefaultFontFamily,
    fontFamilyFallback: useSystemFont ? platformDefaultFontFallbacks : null,
    appBarTheme: AppBarTheme(systemOverlayStyle: systemUiOverlayStyle),
    // 键盘焦点也显示 tooltip（material_ui 1.12）：桌面 Tab 导航没有鼠标，
    // 仍要能读到提示（WCAG 2.1.1 Keyboard）；触摸焦点不触发。
    tooltipTheme: const TooltipThemeData(showOnFocus: true),
    // 页面过渡：在依赖包默认 map 上只覆盖 Android 为 Page Deck 纵深 builder
    //（ADR-0048）；iOS 保留 Cupertino 边缘返回、桌面保留默认 Zoom，不手写
    // 平台子集——新增平台仍跟随依赖包默认值。依赖包升级可能换默认 builder：
    // `test/theme/predictive_back_cases.dart` 会钉住 Android 挂载共享 builder
    // 且保留其他平台默认项。
    pageTransitionsTheme: PageTransitionsTheme(
      builders: <TargetPlatform, PageTransitionsBuilder>{
        ...const PageTransitionsTheme().builders,
        TargetPlatform.android: const PageDeckTransitionsBuilder(),
      },
    ),
    // 语义色（成功/警告）随方案亮度派生，供全 App 统一取用。
    extensions: <ThemeExtension<dynamic>>[AppSemanticColors.fromScheme(scheme)],
  );
}

/// 从 Material [ThemeData] 派生 M3E 主题数据：应用内唯一 M3E 主题出口。
///
/// `M3EThemeData.fromMaterial` 只把 `textTheme` 映射进 baseline typeScale，
/// emphasized 用的是包内默认字体（没有字体族）。用户自定义「应用字体」后，
/// baseline 角色跟随、emphasized 角色（按钮 / 强调标题）却掉回引擎默认字体。
/// 这里把 [ThemeData.textTheme] `bodyMedium` 的字体族与回退链同步到两套
/// typeScale；颜色与组件主题仍然只来自 [ThemeData]，不引入第二个主题源。
/// （`ThemeData` 的平台排版通常已给出字体族，例如 Linux/Windows 的 Roboto，
/// 所以 emphasized 会拿到与 baseline 相同的族名，而不是包内默认的 null。）
M3EThemeData buildM3EThemeData(ThemeData theme) {
  final cached = _m3eThemeCache[theme];
  if (cached != null) return cached;

  final textTheme = theme.textTheme;
  final baseline = M3ETypeScale(
    displayLarge: textTheme.displayLarge ?? _m3eBaselineFallback.displayLarge,
    displayMedium:
        textTheme.displayMedium ?? _m3eBaselineFallback.displayMedium,
    displaySmall: textTheme.displaySmall ?? _m3eBaselineFallback.displaySmall,
    headlineLarge:
        textTheme.headlineLarge ?? _m3eBaselineFallback.headlineLarge,
    headlineMedium:
        textTheme.headlineMedium ?? _m3eBaselineFallback.headlineMedium,
    headlineSmall:
        textTheme.headlineSmall ?? _m3eBaselineFallback.headlineSmall,
    titleLarge: textTheme.titleLarge ?? _m3eBaselineFallback.titleLarge,
    titleMedium: textTheme.titleMedium ?? _m3eBaselineFallback.titleMedium,
    titleSmall: textTheme.titleSmall ?? _m3eBaselineFallback.titleSmall,
    bodyLarge: textTheme.bodyLarge ?? _m3eBaselineFallback.bodyLarge,
    bodyMedium: textTheme.bodyMedium ?? _m3eBaselineFallback.bodyMedium,
    bodySmall: textTheme.bodySmall ?? _m3eBaselineFallback.bodySmall,
    labelLarge: textTheme.labelLarge ?? _m3eBaselineFallback.labelLarge,
    labelMedium: textTheme.labelMedium ?? _m3eBaselineFallback.labelMedium,
    labelSmall: textTheme.labelSmall ?? _m3eBaselineFallback.labelSmall,
  );
  final body = textTheme.bodyMedium;
  final fontFamily = body?.fontFamily;
  final fontFamilyFallback = body?.fontFamilyFallback;
  final applyFont =
      fontFamily != null ||
      (fontFamilyFallback != null && fontFamilyFallback.isNotEmpty);
  final effectiveBaseline =
      applyFont &&
          !_m3eBaselineMatchesFont(baseline, fontFamily, fontFamilyFallback)
      ? baseline.apply(
          fontFamily: fontFamily,
          fontFamilyFallback: fontFamilyFallback,
        )
      : baseline;
  final emphasized = applyFont
      ? _m3eEmphasizedFor(
          fontFamily: fontFamily,
          fontFamilyFallback: fontFamilyFallback,
        )
      : _m3eEmphasizedTemplate;
  final data = M3EThemeData(
    colorScheme: M3EColorScheme.fromColorScheme(theme.colorScheme),
    typography: M3ETypography(
      baseline: effectiveBaseline,
      emphasized: emphasized,
    ),
    iconTheme: theme.iconTheme,
    visualDensity: theme.visualDensity.vertical,
    platform: theme.platform,
    useMaterial3: theme.useMaterial3,
    splashColor: theme.splashColor,
    highlightColor: theme.highlightColor,
  );
  _m3eThemeCache[theme] = data;
  return data;
}

/// baseline 的每个角色是否已与 bodyMedium 的字体族 / 回退链一致：一致时
/// 不必再逐条 copyWith（`ThemeData` 构造已把同一字体应用到 textTheme）。
bool _m3eBaselineMatchesFont(
  M3ETypeScale baseline,
  String? fontFamily,
  List<String>? fontFamilyFallback,
) {
  for (final style in baseline.roles) {
    if (fontFamily != null && style.fontFamily != fontFamily) return false;
    if (fontFamilyFallback != null &&
        !listEquals(style.fontFamilyFallback, fontFamilyFallback)) {
      return false;
    }
  }
  return true;
}

/// 系统栏样式：透明系统栏 + 按方案亮度选择图标明暗（edge-to-edge）。
SystemUiOverlayStyle buildSystemUiOverlayStyle(ColorScheme scheme) {
  final brightness = scheme.brightness;
  return SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    systemNavigationBarColor: Colors.transparent,
    systemNavigationBarDividerColor: Colors.transparent,
    statusBarIconBrightness: brightness == Brightness.dark
        ? Brightness.light
        : Brightness.dark,
    statusBarBrightness: brightness == Brightness.dark
        ? Brightness.dark
        : Brightness.light,
  );
}

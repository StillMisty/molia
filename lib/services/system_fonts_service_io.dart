import 'dart:io';

import 'package:flutter/services.dart';
import 'package:nativeapi/nativeapi.dart' show FontManager, SystemTypography;

/// 设备已安装字体族枚举（应用字体 / 海报字体选择的公共数据源）。
///
/// 各平台数据源均与渲染器同源，返回的名字可直接被 `TextStyle.fontFamily`
/// 解析：
/// - Android：解析系统字体配置（`fonts.xml` 系列）中的 family/alias 名字，
///   与 Skia 的字体匹配逻辑一致。该配置属于字体数据（`font_data_file`，
///   app.te 明确允许应用读取），Flutter 引擎自身也解析同一文件构建字体族；
/// - iOS/macOS：`UIFont.familyNames` / `NSFontManager.availableFontFamilies`
///   （Runner 注册的 `system_fonts` 通道）；
/// - Linux：Pango 字体图（fontconfig，与桌面端渲染同源）；
/// - Windows：DirectWrite 系统字体集合（与 Skia 渲染同源）；
/// - 其它平台：空列表（没有枚举实现），调用方回退「系统默认」。
///
/// 结果在进程内缓存；字体安装变化后由 [debugResetCache] 或重启刷新。
class SystemFontsService {
  SystemFontsService._();

  static const MethodChannel _channel = MethodChannel(
    'top.stillmisty.molia/system_fonts',
  );

  /// Android 字体族定义文件（不同系统版本/厂商分区，存在即解析；
  /// 权限不可读的路径静默跳过）。
  static const List<String> _androidFontConfigPaths = <String>[
    '/system/etc/fonts.xml',
    '/system/etc/fonts_customization.xml',
    '/system_ext/etc/fonts_customization.xml',
    '/product/etc/fonts_customization.xml',
    '/vendor/etc/fonts_customization.xml',
    '/oem/etc/fonts_customization.xml',
    '/data/fonts/config/config.xml',
  ];

  static List<String>? _cache;

  /// Windows 系统 UI 字体族（未自定义「应用字体」时的默认）。
  ///
  /// 来源是 `MessageFont` 的 face name：中文 Windows 通常是
  /// `Microsoft YaHei UI`，英文系统是 `Segoe UI`。它与原生 Win32 窗口同源，
  /// 也能跟随用户在系统里改的窗口字体；非 Windows / 失败为 null（交给引擎
  /// 默认排版）。
  static String? get platformDefaultFamily => _platformDefaultFamily;

  static String? _platformDefaultFamily;

  /// 系统字体缺字时的回退链（仅 Windows）。
  ///
  /// DirectWrite 逐字选择，只有主字体没有该字形才会走到这里：CJK 兜底到
  /// 中文 UI 字体，Latin/符号兜底到 Segoe UI。不要依赖 Flutter 的 CJK
  /// 回退——它由平台决定且不保证选中系统 UI 字体
  /// （flutter/flutter#103811）。
  static const List<String> windowsSystemFontFallbacks = <String>[
    'Segoe UI',
    'Microsoft YaHei UI',
    'Microsoft YaHei',
  ];

  /// 系统默认字体缺失字形时的回退链；没有系统默认字体时为 null。
  static List<String>? get platformDefaultFontFallbacks =>
      _platformDefaultFamily == null ? null : windowsSystemFontFallbacks;

  /// 启动时解析一次 Windows 系统 UI 字体（组合根在 runApp 前 await；
  /// 其它平台是空操作）。
  ///
  /// 失败保持 null：回退引擎默认字体，不影响启动。
  static Future<void> loadPlatformDefaultFamily() async {
    if (!Platform.isWindows) return;
    try {
      final typography = SystemTypography.instance;
      if (!typography.isSupported()) {
        _platformDefaultFamily = null;
        return;
      }
      final snapshot = typography.getSnapshot();
      final family = snapshot.valid
          ? snapshot.bodyFont.familyName?.trim()
          : null;
      _platformDefaultFamily = family == null || family.isEmpty ? null : family;
    } catch (_) {
      _platformDefaultFamily = null;
    }
  }

  /// 列出设备字体族名（去重、大小写不敏感排序）；失败或平台不支持时返回空列表。
  static Future<List<String>> listFamilies() async {
    final cached = _cache;
    if (cached != null) return cached;
    List<String> families;
    try {
      if (Platform.isAndroid) {
        families = await _androidFamilies();
      } else if (Platform.isIOS || Platform.isMacOS) {
        families =
            await _channel.invokeListMethod<String>('listFamilies') ??
            const <String>[];
      } else if (Platform.isLinux || Platform.isWindows) {
        families = _desktopFamilies();
      } else {
        families = const <String>[];
      }
    } catch (_) {
      families = const <String>[];
    }
    _cache = families;
    return families;
  }

  /// 解析 Android fonts.xml 文本中的 `<family name>` / `<alias name>`
  /// （alias 名字同样可被 `TextStyle.fontFamily` 解析，一并提供）。
  static List<String> parseAndroidFontConfig(String xml) {
    final names = <String>{};
    final tagPattern = RegExp(r'<(?:family|alias)\b[^>]*>');
    final namePattern = RegExp(r'name\s*=\s*"([^"]+)"');
    for (final tag in tagPattern.allMatches(xml)) {
      final name = namePattern.firstMatch(tag.group(0)!)?.group(1)?.trim();
      if (name != null && name.isNotEmpty) {
        names.add(name);
      }
    }
    return names.toList()..sort(_compareNames);
  }

  static int _compareNames(String a, String b) =>
      a.toLowerCase().compareTo(b.toLowerCase());

  static Future<List<String>> _androidFamilies() async {
    final names = <String>{};
    for (final path in _androidFontConfigPaths) {
      try {
        final file = File(path);
        if (!await file.exists()) continue;
        names.addAll(parseAndroidFontConfig(await file.readAsString()));
      } catch (_) {
        // 个别分区/目录应用不可读：跳过，不影响其余来源。
      }
    }
    return names.toList()..sort(_compareNames);
  }

  /// 桌面字体枚举（Windows DirectWrite / Linux Pango）。
  static List<String> _desktopFamilies() {
    final manager = FontManager.instance;
    if (!manager.isSupported()) return const <String>[];
    final names =
        manager
            .getFamilies()
            .map((name) => name.trim())
            .where((name) => name.isNotEmpty)
            .toSet()
            .toList()
          ..sort(_compareNames);
    return names;
  }

  /// 仅测试使用：清空进程内缓存。
  static void debugResetCache() {
    _cache = null;
  }
}

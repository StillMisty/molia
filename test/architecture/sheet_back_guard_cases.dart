import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 统一弹层与预测返回的架构守卫（ADR-0047）。
///
/// - 弹层内页面不得再用整页 `Scaffold + M3EAppBar.top`；
/// - 业务代码新增底部弹层 / 遮罩路由只能走共享宿主与顶栏入口；
/// - 预测返回手势占用手只能由共享实现登记；
/// - `PopScope` 只保留在已登记的共享 / 页面级返回兜底文件，禁止新页面绕过统一归属。
const Set<String> _sheetPageFiles = {
  'lib/widgets/settings/settings_subpage.dart',
  'lib/pages/settings_page.dart',
  'lib/pages/ai_dj_page.dart',
  'lib/pages/ai_dj_preferences_page.dart',
  'lib/pages/ai_dj_history_page.dart',
  'lib/pages/statistics/statistics_heatmap.dart',
};

const Set<String> _generalDialogAllowlist = {
  'lib/widgets/global_search_overlay.dart',
};

const Set<String> _predictiveBackFiles = {
  'lib/services/predictive_back_arbiter.dart',
  'lib/theme/page_deck_route_transition.dart',
};

const Set<String> _popScopeAllowlist = {
  'lib/app/shell/shell_back_intent.dart',
  'lib/pages/favorites/favorites_page.dart',
  'lib/pages/library.dart',
  'lib/pages/onboarding_flow.dart',
  'lib/widgets/lyrics_poster_preview_page.dart',
};

void main() {
  final sources = <String, String>{
    for (final path in _libFiles())
      path: _stripCommentsAndStrings(File(path).readAsStringSync()),
  };

  test('弹层内页面不得使用整页 M3EAppBar / Scaffold', () {
    final offenders = <String>[];
    final fullBar = RegExp(r'(?:M3EAppBar\s*\.\s*top|Scaffold)\s*\(');
    for (final path in _sheetPageFiles) {
      final source = sources[path];
      if (source == null) {
        offenders.add('$path（文件不存在）');
        continue;
      }
      if (fullBar.hasMatch(source)) {
        offenders.add(path);
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '弹层内页面应使用共享固定顶栏页面骨架（AppSheetPage / SettingsSubPage），'
          '不叠整页 M3EAppBar / Scaffold：\n  ${offenders.join('\n  ')}',
    );
  });

  test('弹层 / 遮罩路由只能走共享入口', () {
    final rawModal = RegExp(
      r'(?<![A-Za-z0-9_.])(?:showModalBottomSheet|showBottomSheet)\s*\(',
    );
    final generalDialog = RegExp(
      r'(?<![A-Za-z0-9_.])showGeneralDialog\s*(?:<[^;{}()]*?>)?\s*\(',
    );
    final violations = <String>[];
    for (final entry in sources.entries) {
      if (rawModal.hasMatch(entry.value)) {
        violations.add(
          '${entry.key}: 裸底部弹层路由，请走 showAppSheet / showSimpleModal / showPageModal',
        );
      }
      if (generalDialog.hasMatch(entry.value) &&
          !_generalDialogAllowlist.contains(entry.key)) {
        violations.add('${entry.key}: showGeneralDialog 未登记共享归属');
      }
    }
    expect(violations, isEmpty, reason: violations.join('\n'));
  });

  test('showAppSheet 调用必须带顶栏或由页面骨架显式接管', () {
    final call = RegExp(
      r'(?<![A-Za-z0-9_.])showAppSheet\s*(?:<[^;{}()]*?>)?\s*\(',
    );
    final violations = <String>[];
    for (final entry in sources.entries) {
      if (entry.key == 'lib/widgets/app_sheet.dart') continue;
      final source = entry.value;
      for (final match in call.allMatches(source)) {
        final start = match.end - 1;
        var depth = 0;
        var end = start;
        for (var i = start; i < source.length; i++) {
          final char = source[i];
          if (char == '(') depth++;
          if (char == ')') {
            depth--;
            if (depth == 0) {
              end = i + 1;
              break;
            }
          }
        }
        final args = source.substring(start, end);
        if (!args.contains('title:') && !args.contains('showHeader:')) {
          violations.add('${entry.key}: showAppSheet 缺少 title / showHeader');
        }
      }
    }
    expect(
      violations,
      isEmpty,
      reason:
          '所有共享弹层入口都必须带固定顶栏（缺省由 AppSheetHeader 提供；'
          '页面型弹层由页面骨架接管时显式 showHeader: false）：\n'
          '  ${violations.join('\n  ')}',
    );
  });

  test('预测返回占用手只允许共享实现登记', () {
    final gestureHook = RegExp(
      r'handle(?:StartBackGesture|UpdateBackGestureProgress|CommitBackGesture|CancelBackGesture)\s*\(',
    );
    final claimConstruction = RegExp(r'PredictiveBackClaim\s*\(');
    final violations = <String>[];
    for (final entry in sources.entries) {
      if (gestureHook.hasMatch(entry.value) &&
          !_predictiveBackFiles.contains(entry.key)) {
        violations.add('${entry.key}: 直接监听预测返回手势');
      }
      if (claimConstruction.hasMatch(entry.value) &&
          entry.key != 'lib/widgets/predictive_back.dart' &&
          entry.key != 'lib/services/predictive_back_arbiter.dart') {
        violations.add('${entry.key}: 直接构造 PredictiveBackClaim');
      }
    }
    expect(
      violations,
      isEmpty,
      reason:
          '页面 / 弹层应使用共享 PredictiveBackRegion / PredictiveBackRoutePreview '
          '登记，不在业务代码直接实现手势观察者：\n  ${violations.join('\n  ')}',
    );
  });

  test('页面过渡只允许共享 Page Deck builder（程序化用官方 FadeForwards）', () {
    final builderDeclaration = RegExp(
      r'class\s+\w+\s+extends\s+PageTransitionsBuilder',
    );
    const Set<String> fadeForwardsFiles = {
      'lib/theme/page_deck_transition.dart',
      'lib/theme/page_deck_route_transition.dart',
    };
    const String fadeForwardsName = 'FadeForwardsPageTransitionsBuilder';
    final legacyNames = RegExp(
      r'ModalPageNavigatorTransitionsBuilder|ModalPageNavigatorPredictiveBackDetector|PredictiveBackPageTransitionsBuilder',
    );
    final violations = <String>[];
    for (final entry in sources.entries) {
      if (entry.key != 'lib/theme/page_deck_transition.dart' &&
          builderDeclaration.hasMatch(entry.value)) {
        violations.add('${entry.key}: 绕过共享 Page Deck builder 自定义页面过渡');
      }
      if (legacyNames.hasMatch(entry.value)) {
        violations.add('${entry.key}: 仍保留旧的弹层 detector / 框架预测 builder');
      }
      if (entry.value.contains(fadeForwardsName) &&
          !fadeForwardsFiles.contains(entry.key)) {
        violations.add('${entry.key}: 只能在共享过渡实现中使用官方 FadeForwards');
      }
    }
    final appTheme = sources['lib/theme/app_theme.dart'] ?? '';
    if (!RegExp(
      r'TargetPlatform\.android:\s*const\s+PageDeckTransitionsBuilder\s*\(',
    ).hasMatch(appTheme)) {
      violations.add(
        'lib/theme/app_theme.dart: Android 未挂载共享 PageDeckTransitionsBuilder',
      );
    }
    final modalNavigator =
        sources['lib/widgets/modal_page_navigator.dart'] ?? '';
    if (!RegExp(r'TargetPlatform\.android:\s*PageDeckTransitionsBuilder\s*\(')
        .hasMatch(modalNavigator)) {
      violations.add(
        'lib/widgets/modal_page_navigator.dart: 内层 Android 未复用共享 PageDeckTransitionsBuilder',
      );
    }
    expect(violations, isEmpty, reason: violations.join('\n'));
  });

  test('PopScope 只允许已登记的返回兜底文件', () {
    final popScope = RegExp(r'PopScope\s*(?:<[^>]*>)?\s*\(');
    final violations = <String>[];
    for (final entry in sources.entries) {
      if (popScope.hasMatch(entry.value) &&
          !_popScopeAllowlist.contains(entry.key)) {
        violations.add(entry.key);
      }
    }
    expect(
      violations,
      isEmpty,
      reason:
          '新页面 / 弹层不要再裸用 PopScope 绕过统一返回归属；'
          '页面内状态走 PredictiveBackRegion，弹层走共享宿主：\n  '
          '${violations.join('\n  ')}',
    );
  });
}

List<String> _libFiles() {
  final dir = Directory('lib');
  if (!dir.existsSync()) return const [];
  return dir
      .listSync(recursive: true)
      .whereType<File>()
      .map((file) => file.path.replaceAll('\\', '/'))
      .where((path) => path.endsWith('.dart'))
      .toList()
    ..sort();
}

/// 去掉注释与字符串字面量，避免注释里的 API 名 / 示例触发守卫。
String _stripCommentsAndStrings(String source) {
  final buffer = StringBuffer();
  var i = 0;
  while (i < source.length) {
    final char = source[i];
    final next = i + 1 < source.length ? source[i + 1] : '';
    if (char == '/' && next == '/') {
      while (i < source.length && source[i] != '\n') {
        i++;
      }
      continue;
    }
    if (char == '/' && next == '*') {
      i += 2;
      while (i + 1 < source.length &&
          !(source[i] == '*' && source[i + 1] == '/')) {
        i++;
      }
      i += 2;
      continue;
    }
    if (char == "'" || char == '"') {
      final raw = i > 0 && (source[i - 1] == 'r' || source[i - 1] == 'R');
      if (source.startsWith("'''", i) || source.startsWith('"""', i)) {
        final quote = source.substring(i, i + 3);
        i += 3;
        while (i < source.length && !source.startsWith(quote, i)) {
          i++;
        }
        i += 3;
        continue;
      }
      if (!raw) {
        i++;
        while (i < source.length && source[i] != char) {
          if (source[i] == '\\') i++;
          i++;
        }
        i++;
        continue;
      }
    }
    buffer.write(char);
    i++;
  }
  return buffer.toString();
}

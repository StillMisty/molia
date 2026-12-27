import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 设计系统入口守卫（docs/architecture.md §6「M3E 设计语言」）：
/// 弹层 / 提示 / 卡片 / 弹窗的出口必须收敛到共享宿主或基础组件，避免
/// 页面各自直连 `M3E*` 的低层 API 形成第二套观感。
///
/// 规则：
/// - U1 直接 `M3EBottomSheet.show(...)`：只允许共享弹层宿主 `app_sheet.dart`；
/// - U2 直接 `M3ESnackbar.show(...)`：只允许无宿主时的 fallback
///   （`app_message.dart`）与根提示实现（`notification_service.dart`），
///   其他位置一律走 `showAppMessage` / `showAppMessageFor` / `showAppMessageWith`；
/// - U3 直接构造 `M3ECard(...)`：只允许共享表面组件与尚未迁移的特殊卡片页；
/// - U4 直接 `M3EDialog.show(...)`：登记当前调用文件，后续逐步迁到
///   `showAppConfirmDialog` / `AppFormDialog`。
///
/// 所有白名单只减不增；条目不再命中（文件被删、代码已迁移、或只剩注释 /
/// 字符串提及）视为陈旧条目，测试同样失败，提醒删除，避免白名单掩盖新违规。
const Set<String> _bottomSheetAllowlist = {
  // 共享弹层宿主：唯一调用 M3EBottomSheet.show 的地方。
  'lib/widgets/app_sheet.dart',
};

const Set<String> _snackbarAllowlist = {
  // 无 ProviderScope / 未注入服务时的局部 fallback。
  'lib/widgets/app_message.dart',
  // 根 Overlay 提示实现。
  'lib/services/notification_service.dart',
};

/// 共享表面组件与尚未迁移的特殊卡片页（只减不增）。
const Set<String> _cardAllowlist = {
  // 共享表面组件。
  'lib/widgets/app_card.dart',
  'lib/widgets/card_list_surface.dart',
  'lib/widgets/page_modal.dart',
  // 尚未迁移的特殊卡片页（封面点击目标 / 横滑 / 选择器 / 排行榜 / 合集等）。
  'lib/pages/favorites/favorites_header.dart',
  'lib/widgets/ai_dj_carousel.dart',
  'lib/widgets/channel_picker.dart',
  'lib/widgets/channel_search_bar.dart',
  'lib/widgets/collection_picker.dart',
  'lib/widgets/cover_tap_target.dart',
  'lib/widgets/discover_leaderboards_tab.dart',
  'lib/widgets/discover_playlists_tab.dart',
  'lib/widgets/lyrics_selection_page.dart',
  'lib/widgets/lyrics_source_search_view.dart',
  'lib/widgets/poster_share_sheet.dart',
};

/// 当前直接调用 `M3EDialog.show` 的文件（只减不增；逐步迁到共享弹窗）。
const Set<String> _dialogAllowlist = {
  // 共享弹窗宿主（确认弹窗 / 表单弹窗 / 通用选择弹窗 / 响应式弹层路由）。
  'lib/widgets/app_dialogs.dart',
  'lib/widgets/responsive.dart',
  'lib/widgets/select_dialog.dart',
  // 尚未迁移的特殊弹窗与页面内联弹窗。
  'lib/pages/ai_dj_history_page.dart',
  'lib/pages/ai_dj_page.dart',
  'lib/pages/ai_dj_preferences_page.dart',
  'lib/pages/backup_restore_page.dart',
  'lib/pages/bili_account_page.dart',
  'lib/pages/downloads_manage_page.dart',
  'lib/pages/favorites/favorites_actions.dart',
  'lib/pages/favorites/favorites_local_actions.dart',
  'lib/pages/listening_sync_page.dart',
  'lib/pages/lyrics_display/lyric_color_row.dart',
  'lib/pages/music_folders_page.dart',
  'lib/pages/shortcut_settings_page.dart',
  'lib/pages/sync_dialogs.dart',
  'lib/pages/sync_nearby_pairing_dialogs.dart',
  'lib/pages/sync_peer_dialogs.dart',
  'lib/pages/track_local_data_page.dart',
  'lib/widgets/ai_dj_feedback_dialog.dart',
  'lib/widgets/ai_dj_prompt_dialog.dart',
  'lib/widgets/ai_dj_scope_sheet.dart',
  'lib/widgets/ai_dj_shared.dart',
  'lib/widgets/app_color_picker.dart',
  'lib/widgets/cover_viewer.dart',
  'lib/widgets/diagnostics/diagnostics_attention_detail.dart',
  'lib/widgets/diagnostics/diagnostics_export_section.dart',
  'lib/widgets/download_data_saver_guard.dart',
  'lib/widgets/playlist_folder_dialog.dart',
  'lib/widgets/source_swap_view.dart',
  'lib/widgets/update_available_dialog.dart',
};

/// 静态方法调用：`Type.method(` / `Type.method<T>(`，允许折行与空白。
RegExp _staticCallPattern(String type, String method) => RegExp(
  '(?<![A-Za-z0-9_.])${RegExp.escape(type)}\\s*\\.\\s*'
  '${RegExp.escape(method)}\\b(?:\\s*<[^;{}()]*?>)?\\s*\\(',
);

/// 直接构造 `M3ECard(`；排除 `M3ECardPosition` / `M3ECardVariant` 等更长名。
final RegExp _cardConstructionPattern = RegExp(
  r'(?<![A-Za-z0-9_.])M3ECard(?![A-Za-z0-9_])\s*\(',
);

final RegExp _bottomSheetShowPattern = _staticCallPattern(
  'M3EBottomSheet',
  'show',
);
final RegExp _snackbarShowPattern = _staticCallPattern('M3ESnackbar', 'show');
final RegExp _dialogShowPattern = _staticCallPattern('M3EDialog', 'show');

final List<_UsageRule> _usageRules = [
  _UsageRule(
    code: 'U1',
    label: 'direct M3EBottomSheet.show',
    pattern: _bottomSheetShowPattern,
    allowlist: _bottomSheetAllowlist,
    guidance:
        '底部弹层统一经 showAppSheet / showSimpleModal / showPageModal 打开'
        '（共享宿主 lib/widgets/app_sheet.dart）：',
  ),
  _UsageRule(
    code: 'U2',
    label: 'direct M3ESnackbar.show',
    pattern: _snackbarShowPattern,
    allowlist: _snackbarAllowlist,
    guidance:
        '提示统一走 showAppMessage / showAppMessageFor / showAppMessageWith'
        '（lib/widgets/app_message.dart）：',
  ),
  _UsageRule(
    code: 'U3',
    label: 'bare M3ECard construction',
    pattern: _cardConstructionPattern,
    allowlist: _cardAllowlist,
    guidance:
        '裸 M3ECard 只允许白名单里的共享表面组件 / 未迁移特殊卡片页'
        '（白名单只减不增），新代码请用 AppCard 或既有表面组件：',
  ),
  _UsageRule(
    code: 'U4',
    label: 'direct M3EDialog.show',
    pattern: _dialogShowPattern,
    allowlist: _dialogAllowlist,
    guidance:
        '弹窗逐步迁到 showAppConfirmDialog / showAppFormDialog'
        '（lib/widgets/app_dialogs.dart），新增直连会破坏统一口径：',
  ),
];

void main() {
  final files = _libFiles();
  final sources = <String, String>{
    for (final path in files)
      path: _stripCommentsAndStrings(File(path).readAsStringSync()),
  };

  test('扫描到 lib/** 的 Dart 文件', () {
    expect(files, isNotEmpty);
    expect(files, contains('lib/main.dart'));
  });

  for (final rule in _usageRules) {
    test('${rule.code} ${rule.label} 只出现在允许文件', () {
      final violations = _findViolations(sources, rule.pattern, rule.allowlist);
      expect(
        violations,
        isEmpty,
        reason: '${rule.guidance}\n  ${violations.join('\n  ')}',
      );
    });

    test('${rule.code} ${rule.label} 白名单没有陈旧条目', () {
      final stale = _findStaleEntries(sources, rule.pattern, rule.allowlist);
      expect(
        stale,
        isEmpty,
        reason:
            '${rule.code} 白名单条目已过期（文件不存在或已不再出现匹配），'
            '请删除它们：\n  ${stale.join('\n  ')}',
      );
    });
  }

  group('扫描器', () {
    test('注释与字符串里的提及不算违规', () {
      const source = """
// M3EBottomSheet.show(context);
/// M3ESnackbar.show(context, message: 'x');
/* M3EDialog.show<bool>(context, dialog: d); */
final a = 'M3ECard()';
final b = r"M3EDialog.show<void>(context)";
final c = '''
M3ECard()
''';
final d = "escaped \\"M3ESnackbar.show(context)\\"" ;
""";
      final stripped = _stripCommentsAndStrings(source);
      for (final rule in _usageRules) {
        expect(
          rule.pattern.hasMatch(stripped),
          isFalse,
          reason: '${rule.code} 不应命中注释 / 字符串：${rule.label}',
        );
      }
    });

    test('多行折行与带泛型参数的真实调用能检出', () {
      final cases = <String, RegExp>{
        'M3EBottomSheet\n  .show<T>(\n    context,\n  );':
            _bottomSheetShowPattern,
        "M3ESnackbar.show(\n  context,\n  message: 'x',\n);":
            _snackbarShowPattern,
        'final card = M3ECard(\n  child: Text("x"),\n);':
            _cardConstructionPattern,
        'final ok = await M3EDialog.show<bool>(\n  context,\n  dialog: d,\n);':
            _dialogShowPattern,
      };
      for (final entry in cases.entries) {
        expect(
          entry.value.hasMatch(_stripCommentsAndStrings(entry.key)),
          isTrue,
          reason: '未识别真实调用：${entry.key}',
        );
      }
    });

    test('前缀相同的组件名不误报', () {
      final stripped = _stripCommentsAndStrings("""
final position = M3ECardPosition.single;
final variant = M3ECardVariant.filled;
final theme = M3ECardTheme();
""");
      expect(_cardConstructionPattern.hasMatch(stripped), isFalse);
    });

    test('未登记文件里的违规能检出，白名单文件放行', () {
      final sources = {
        'lib/widgets/app_sheet.dart': _stripCommentsAndStrings(
          'M3EBottomSheet.show(context);',
        ),
        'lib/pages/new_page.dart': _stripCommentsAndStrings(
          'M3EBottomSheet.show<T>(context);',
        ),
      };
      expect(
        _findViolations(
          sources,
          _bottomSheetShowPattern,
          _bottomSheetAllowlist,
        ),
        ['lib/pages/new_page.dart:1'],
      );
    });

    test('陈旧白名单条目能检出（文件缺失 / 只剩注释）', () {
      final sources = {
        'lib/still_used.dart': _stripCommentsAndStrings(
          'final card = M3ECard();',
        ),
        'lib/comment_only.dart': _stripCommentsAndStrings('// M3ECard();'),
      };
      final stale = _findStaleEntries(sources, _cardConstructionPattern, {
        'lib/still_used.dart',
        'lib/comment_only.dart',
        'lib/missing.dart',
      });
      expect(stale, [
        'lib/comment_only.dart（已不再出现匹配）',
        'lib/missing.dart（文件不存在）',
      ]);
    });
  });
}

class _UsageRule {
  _UsageRule({
    required this.code,
    required this.label,
    required this.pattern,
    required this.allowlist,
    required this.guidance,
  });

  final String code;
  final String label;
  final RegExp pattern;
  final Set<String> allowlist;
  final String guidance;
}

List<String> _findViolations(
  Map<String, String> sources,
  RegExp pattern,
  Set<String> allowlist,
) {
  final out = <String>[];
  for (final path in sources.keys.toList()..sort()) {
    if (allowlist.contains(path)) continue;
    final source = sources[path]!;
    for (final line in _matchingLines(pattern, source)) {
      out.add('$path:$line');
    }
  }
  return out;
}

List<String> _findStaleEntries(
  Map<String, String> sources,
  RegExp pattern,
  Set<String> allowlist,
) {
  final stale = <String>[];
  for (final path in allowlist.toList()..sort()) {
    final source = sources[path];
    if (source == null) {
      stale.add('$path（文件不存在）');
    } else if (!pattern.hasMatch(source)) {
      stale.add('$path（已不再出现匹配）');
    }
  }
  return stale;
}

List<int> _matchingLines(RegExp pattern, String source) => [
  for (final match in pattern.allMatches(source))
    '\n'.allMatches(source.substring(0, match.start)).length + 1,
];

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

/// 去掉注释与字符串（保留换行），避免文档 / 提示文案里的示例触发误报。
///
/// 字符串插值内容一并丢弃：目标调用不会只出现在插值里，简单规则足够。
String _stripCommentsAndStrings(String source) {
  final out = StringBuffer();
  var index = 0;
  var blockDepth = 0;
  var lineComment = false;
  String? quote;
  var raw = false;
  var triple = false;

  while (index < source.length) {
    final char = source[index];
    final next = index + 1 < source.length ? source[index + 1] : '';

    if (lineComment) {
      if (char == '\n') {
        lineComment = false;
        out.write('\n');
      } else {
        out.write(' ');
      }
      index++;
      continue;
    }
    if (blockDepth > 0) {
      if (char == '/' && next == '*') {
        blockDepth++;
        out.write('  ');
        index += 2;
        continue;
      }
      if (char == '*' && next == '/') {
        blockDepth--;
        out.write('  ');
        index += 2;
        continue;
      }
      out.write(char == '\n' ? '\n' : ' ');
      index++;
      continue;
    }
    if (quote != null) {
      if (!raw && char == r'\') {
        out.write(' ');
        index++;
        if (index < source.length) {
          out.write(source[index] == '\n' ? '\n' : ' ');
          index++;
        }
        continue;
      }
      if (triple) {
        if (char == quote &&
            next == quote &&
            index + 2 < source.length &&
            source[index + 2] == quote) {
          quote = null;
          triple = false;
          out.write('   ');
          index += 3;
          continue;
        }
      } else if (char == quote) {
        quote = null;
        out.write(' ');
        index++;
        continue;
      }
      out.write(char == '\n' ? '\n' : ' ');
      index++;
      continue;
    }

    if (char == '/' && next == '/') {
      lineComment = true;
      out.write('  ');
      index += 2;
      continue;
    }
    if (char == '/' && next == '*') {
      blockDepth = 1;
      out.write('  ');
      index += 2;
      continue;
    }

    if ((char == 'r' || char == 'R') &&
        (next == '"' || next == "'") &&
        (index == 0 || !RegExp(r'[A-Za-z0-9_]').hasMatch(source[index - 1]))) {
      final quoteChar = next;
      final isTriple = source.startsWith(quoteChar * 3, index + 1);
      quote = quoteChar;
      raw = true;
      triple = isTriple;
      out.write(isTriple ? '    ' : '  ');
      index += isTriple ? 4 : 2;
      continue;
    }

    if (char == '"' || char == "'") {
      quote = char;
      raw = false;
      triple = source.startsWith(char * 3, index);
      out.write(triple ? '   ' : ' ');
      index += triple ? 3 : 1;
      continue;
    }

    out.write(char);
    index++;
  }

  return out.toString();
}

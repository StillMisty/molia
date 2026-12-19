import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/app_providers.dart';
import '../providers/lyrics_display_provider.dart';
import 'shell_page_visibility.dart';

/// 把可见的歌词展示面登记为取词需求。
///
/// 歌词会话默认不在后台 / 无人查看时取词；页面 / 输出出现后再按当前曲目
/// 加载。无共享壳层（独立测试）按可见处理。
class LyricsDemandReporter extends ConsumerStatefulWidget {
  const LyricsDemandReporter({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<LyricsDemandReporter> createState() =>
      _LyricsDemandReporterState();
}

class _LyricsDemandReporterState extends ConsumerState<LyricsDemandReporter> {
  LyricsDisplayProvider? _display;
  bool? _reportedActive;

  @override
  void initState() {
    super.initState();
    _display = _readDisplay();
  }

  LyricsDisplayProvider? _readDisplay() {
    try {
      return ref.read(lyricsDisplayControllerProvider);
    } catch (_) {
      // 独立组件测试未注入运行时：需求登记按无消费面处理，不影响渲染。
      return null;
    }
  }

  @override
  void dispose() {
    if (_reportedActive == true) {
      final display = _display;
      // 卸载阶段不触发 provider 状态更新；延到微任务并按 owner 精确移除。
      scheduleMicrotask(() => display?.setInAppLyricsViewActive(this, false));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final active = ShellPageVisibility.maybeVisibleOf(context) ?? true;
    if (_reportedActive != active) {
      _reportedActive = active;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _reportedActive != active) return;
        _display?.setInAppLyricsViewActive(this, active);
      });
    }
    return widget.child;
  }
}

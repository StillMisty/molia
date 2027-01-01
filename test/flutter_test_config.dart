import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:molia/services/app_logging.dart';
import 'package:molia/services/playback_session_store.dart';

import 'support/memory_database.dart';
import 'support/painted_frames.dart';

/// `flutter test` 的全局前置钩子：Flutter 测试框架按目录约定自动加载本文件。
///
/// 为什么需要它：日志装配发生在 `lib/main.dart`，而单测不执行 `main`；
/// 不在这里装配，测试期间的日志会被 `package:logging` 直接丢弃，
/// 用例里「失败时能看到日志」的排障路径就没有了。
/// `integration_test/` 不读本文件，它跑在真实 `main` 上，无需重复装配。
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  if (_suiteUsesWidgetTester()) {
    _MoliaTestBinding();
  }
  initAppLogging();
  // 每个用例一份新内存库：drift 的「多实例」告警在这里是预期行为。
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  // 播放会话默认走内存库：每个用例一份空库，store / 协调者 / 断言共享，
  // 不触碰真实文件或 path_provider 通道。
  PlaybackSessionStore.debugDatabaseOverride = () => sharedSessionDatabase;
  setUp(resetSharedSessionDatabase);
  await testMain();
}

/// 只给含 widget 用例的套件装自定义 binding。
///
/// 普通单测（真实 HTTP / 端口 / 文件 IO）不能提前初始化 `TestWidgetsFlutterBinding`：
/// 它会把 `HttpOverrides` 装成一律 400，同进程的 IO 用例会静默打空。
bool _suiteUsesWidgetTester() {
  final match = RegExp(r'file://(\S+listener\.dart)')
      .firstMatch(StackTrace.current.toString());
  if (match == null) return false;
  final listener = File(Uri.parse('file://${match.group(1)}').toFilePath());
  if (!listener.existsSync()) return false;
  final listenerSource = listener.readAsStringSync();
  final testImport = RegExp(r"import 'file://(\S+_test\.dart)' as test;")
      .firstMatch(listenerSource);
  if (testImport == null) return false;
  final testFile = File(
    Uri.parse('file://${testImport.group(1)}').toFilePath(),
  );
  var testDir = testFile.parent;
  while (testDir.path != testDir.parent.path &&
      testDir.uri.pathSegments.where((s) => s.isNotEmpty).last != 'test') {
    testDir = testDir.parent;
  }
  if (testDir.uri.pathSegments.where((s) => s.isNotEmpty).last != 'test') {
    return false;
  }
  final testRoot = '${testDir.absolute.path.replaceAll('\\', '/')}/';
  final visited = <String>{};
  final queue = <File>[testFile];
  while (queue.isNotEmpty) {
    final file = queue.removeLast();
    final path = file.absolute.path;
    if (!visited.add(path) || !file.existsSync()) continue;
    final source = file.readAsStringSync();
    if (RegExp(r'\btestWidgets\s*\(').hasMatch(source)) return true;
    for (final import in RegExp(
      r'''(?:import|export)\s+['"]([^'"]+)['"]''',
    ).allMatches(source)) {
      final uri = import.group(1)!;
      if (uri.startsWith('dart:') || uri.startsWith('package:')) continue;
      final resolved = file.uri.resolve(uri).toFilePath().replaceAll('\\', '/');
      if (resolved.startsWith(testRoot) && resolved.endsWith('.dart')) {
        queue.add(File(resolved));
      }
    }
  }
  return false;
}

/// widget 测试的快速 binding：默认只推进到 layout。
///
/// 常规用例只读 widget 树 / 尺寸 / 命中，不消费语义树，也不需要每帧 paint /
/// 提交场景给 engine（软件光栅化）；`flushPaint` / `compositeFrame` /
/// `flushSemantics` 在整套 widget 用例里累计是明显成本。显式调用
/// `tester.ensureSemantics()` 的用例仍走完整 `sendSemanticsUpdate`；依赖像素
/// 或 follower 命中的用例用 `usePaintedFrames()` 打开 paint。
class _NoopSemanticsHandle implements SemanticsHandle {
  @override
  void dispose() {}
}

class _MoliaTestBinding extends AutomatedTestWidgetsFlutterBinding {
  bool _semanticsRequested = false;
  static final SemanticsHandle _noopHandle = _NoopSemanticsHandle();

  /// testWidgets 默认在用例开始前挂一个语义句柄；大多数用例不读语义树，
  /// 这里让框架按「未启用」运行，显式 `tester.ensureSemantics()` 才打开。
  @override
  bool get semanticsEnabled => _semanticsRequested && super.semanticsEnabled;

  @override
  void reset() {
    super.reset();
    _semanticsRequested = false;
    debugTestRequiresPaintedFrames = false;
  }

  @override
  SemanticsHandle ensureSemantics() {
    if (!inTest) return _noopHandle;
    _semanticsRequested = true;
    return super.ensureSemantics();
  }

  @override
  Future<void> pump([
    Duration? duration,
    EnginePhase newPhase = EnginePhase.sendSemanticsUpdate,
  ]) {
    final phase = _semanticsRequested
        ? newPhase
        : (debugTestRequiresPaintedFrames
              ? EnginePhase.paint
              : EnginePhase.layout);
    return super.pump(duration, phase);
  }
}

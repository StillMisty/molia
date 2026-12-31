/// `pactl` 子进程的最小抽象、超时与收尾（ADR-0051）。
///
/// 查询 / 写入都必须在有界时间内返回：首次播放不能被初始快照挂住，
/// 写入超时后 kill 子进程并让 drain / flush 正常收尾，不能留下永久等待。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// 单次 `pactl` 命令默认超时：PulseAudio / PipeWire-pulse 正常在几十毫秒内
/// 返回，超过这个时间按不可用降级（失败静默，不影响播放）。
const Duration defaultPactlProcessTimeout = Duration(seconds: 2);

/// 退出子进程时从 SIGTERM 升级到 SIGKILL 的宽限期。
const Duration pactlKillGrace = Duration(milliseconds: 200);

/// `pactl` 子进程的最小接口：生产包装 dart:io [Process]，测试可注入假进程。
abstract class PactlProcess {
  Stream<List<int>> get stdout;
  Stream<List<int>> get stderr;
  Future<int> get exitCode;
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]);
}

class IoPactlProcess implements PactlProcess {
  IoPactlProcess(this._process);

  final Process _process;

  @override
  Stream<List<int>> get stdout => _process.stdout;

  @override
  Stream<List<int>> get stderr => _process.stderr;

  @override
  Future<int> get exitCode => _process.exitCode;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) =>
      _process.kill(signal);
}

/// 启动 `pactl` 子进程；返回 [PactlProcess] 便于测试替换。
typedef PactlProcessStarter = Future<PactlProcess> Function(
  String executable,
  List<String> arguments,
  Map<String, String> environment,
);

Future<PactlProcess> startPactlProcess(
  String executable,
  List<String> arguments,
  Map<String, String> environment,
) async {
  return IoPactlProcess(
    await Process.start(executable, arguments, environment: environment),
  );
}

/// 终止子进程：先 SIGTERM，宽限内未退出再升级 SIGKILL；永不抛出。
Future<void> terminatePactlProcess(
  PactlProcess process, {
  Duration grace = pactlKillGrace,
}) async {
  try {
    process.kill();
  } catch (_) {}
  if (await _waitExit(process.exitCode, grace)) return;
  try {
    process.kill(ProcessSignal.sigkill);
  } catch (_) {}
  await _waitExit(process.exitCode, grace);
}

Future<bool> _waitExit(Future<int> exitCode, Duration grace) async {
  try {
    await exitCode.timeout(grace);
    return true;
  } catch (_) {
    return false;
  }
}

/// 一次有界 `pactl` 命令结果。
class PactlCommandResult {
  const PactlCommandResult({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
    required this.timedOut,
  });

  final int exitCode;
  final String stdout;
  final String stderr;
  final bool timedOut;

  bool get succeeded => !timedOut && exitCode == 0;
}

/// 运行一次有界 `pactl` 命令并收集输出；超时 kill 子进程并返回失败结果。
Future<PactlCommandResult> runPactlCommand({
  required String executable,
  required List<String> arguments,
  required Map<String, String> environment,
  Duration timeout = defaultPactlProcessTimeout,
  PactlProcessStarter? processStarter,
}) async {
  final starter = processStarter ?? startPactlProcess;
  final process = await starter(executable, arguments, environment);
  final stdoutFuture = process.stdout
      .transform(utf8.decoder)
      .join()
      .catchError((Object _) => '');
  final stderrFuture = process.stderr
      .transform(utf8.decoder)
      .join()
      .catchError((Object _) => '');
  try {
    final exitCode = await process.exitCode.timeout(timeout);
    final stdout = await stdoutFuture.timeout(
      pactlKillGrace,
      onTimeout: () => '',
    );
    final stderr = await stderrFuture.timeout(
      pactlKillGrace,
      onTimeout: () => '',
    );
    return PactlCommandResult(
      exitCode: exitCode,
      stdout: stdout,
      stderr: stderr,
      timedOut: false,
    );
  } on TimeoutException {
    await terminatePactlProcess(process);
    return const PactlCommandResult(
      exitCode: -1,
      stdout: '',
      stderr: 'timeout',
      timedOut: true,
    );
  }
}

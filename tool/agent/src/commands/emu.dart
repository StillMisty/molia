/// `emu`：模拟器生命周期（包装 Android CLI 的 emulator 子命令 + adb）。
///
/// 默认 headless、默认 AVD 取 `$AVD_NAME`；三端都能跑（Android CLI 与 adb
/// 在 Windows / macOS 上同样可用）。
library;

import 'dart:io';

import '../context.dart';
import '../platform.dart';

Future<void> runEmu(ToolContext context, List<String> args) async {
  if (args.isEmpty || args.first == '-h' || args.first == '--help') {
    stdout.writeln(_usage);
    exitCode = args.isEmpty ? 2 : 0;
    return;
  }
  final subcommand = args.first;
  final rest = args.sublist(1);
  switch (subcommand) {
    case 'start':
      await _start(context, rest);
    case 'stop':
      await _stop(context, rest);
    case 'status':
      await _status(context);
    default:
      stderr.writeln('[agent] 未知子命令：$subcommand（emu -h 看用法）');
      exitCode = 2;
  }
}

const String _usage = '''
用法: dart run tool/agent/cli.dart emu <命令>

命令:
  emu start [--headless|--window] [--cold] [--gpu <mode>]
                                              启动模拟器（默认 headless）
  emu stop [<serial>]                        停止模拟器
  emu status                                 查看 AVD 与设备状态
''';

String _avdName(ToolContext context) {
  final value = Platform.environment['AVD_NAME'];
  return value != null && value.isNotEmpty ? value : 'molia_api37';
}

String _requireAdb(ToolContext context) =>
    context.adb ??
    context.fail('未找到 adb（设 ANDROID_SDK_ROOT，或把 platform-tools 加进 PATH）');

Future<void> _start(ToolContext context, List<String> args) async {
  var headless = true;
  var cold = false;
  String? gpu;
  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    switch (arg) {
      case '--headless':
        headless = true;
      case '--window':
        headless = false;
      case '--cold':
        cold = true;
      case '--gpu':
        if (i + 1 >= args.length) {
          stderr.writeln('[agent] --gpu 需要一个模式（如 swiftshader_indirect）');
          exitCode = 2;
          return;
        }
        gpu = args[++i];
      default:
        stderr.writeln('[agent] 未知选项：$arg（emu -h 看用法）');
        exitCode = 2;
        return;
    }
  }

  final adb = _requireAdb(context);
  final running = runningEmulator(adb);
  if (running != null) {
    context.log('模拟器已在运行：$running');
    return;
  }

  final avd = _avdName(context);
  final emulator = _emulatorBinary(context);
  if (emulator != null) {
    await _startDirect(
      context,
      adb: adb,
      emulator: emulator,
      avd: avd,
      headless: headless,
      cold: cold,
      gpu: gpu,
    );
    return;
  }

  // 兼容只有 Android CLI、没有 emulator 二进制的安装。
  final androidCli = context.androidCli;
  if (androidCli == null) {
    context.fail('未找到 emulator / Android CLI：先跑 tool/agent/setup.sh');
  }
  final command = [
    ..._setsidPrefix(context),
    androidCli,
    'emulator',
    'start',
    if (cold) '--cold',
    if (headless) '--headless',
    avd,
  ];
  context.log('启动模拟器：${command.join(' ')}（冷启动通常 1-3 分钟）');
  final code = await context.runInherit(command);
  if (code != 0) {
    stderr.writeln('[agent] 模拟器启动失败（exit=$code）');
    exitCode = code;
    return;
  }
  final serial = runningEmulator(adb);
  context.log('模拟器就绪：${serial ?? '（adb 尚未列出，稍等再用 emu status 确认）'}');
}

/// 直接启动 emulator 二进制，而不是让 Android CLI 包装层持有子进程。
///
/// Android CLI 的 `emulator start` 在 boot 完成后退出；它一旦作为 agent 后台
/// 命令的进程组成员退出，模拟器会跟着被回收（表现为「启动成功，下一条 adb
/// devices 空」）。这里用 setsid + 重定向把进程交给 init 侧，CLI 只轮询 boot。
Future<void> _startDirect(
  ToolContext context, {
  required String adb,
  required String emulator,
  required String avd,
  required bool headless,
  required bool cold,
  String? gpu,
}) async {
  Directory(context.runDir).createSync(recursive: true);
  final logPath =
      '${context.runDir}${Platform.pathSeparator}emu-${DateTime.now().millisecondsSinceEpoch}.log';
  final arguments = [
    '-avd',
    avd,
    if (headless) '-no-window',
    '-no-audio',
    '-no-boot-anim',
    if (cold) '-no-snapshot',
    '-gpu',
    gpu ?? (headless ? 'swiftshader_indirect' : 'auto'),
  ];
  context.log('启动模拟器：$emulator ${arguments.join(' ')}（日志 $logPath）');
  if (Platform.isLinux) {
    // setsid 脱离当前会话；sh 只负责重定向，exec 后进程就是模拟器本身。
    // 不用 `setsid --wait`：它会等包装命令退出，退出时又把模拟器带走。
    final command = [
      'exec',
      _shellQuote(emulator),
      ...arguments.map(_shellQuote),
      '>>',
      _shellQuote(logPath),
      '2>&1',
    ].join(' ');
    await Process.start('setsid', [
      'sh',
      '-c',
      command,
    ], mode: ProcessStartMode.detached);
  } else {
    await Process.start(emulator, arguments, mode: ProcessStartMode.detached);
  }

  final deadline = DateTime.now().add(const Duration(minutes: 5));
  while (DateTime.now().isBefore(deadline)) {
    final serial = runningEmulator(adb);
    if (serial != null) {
      final boot = await context.runCapture([
        adb,
        '-s',
        serial,
        'shell',
        'getprop',
        'sys.boot_completed',
      ], timeout: const Duration(seconds: 10));
      if (boot.stdout.trim() == '1') {
        context.log('模拟器就绪：$serial');
        return;
      }
    }
    await Future<void>.delayed(const Duration(seconds: 5));
  }
  context.fail('模拟器启动超时（5 分钟）；日志：$logPath');
}

String? _emulatorBinary(ToolContext context) {
  final executable = context.isWindows ? 'emulator.exe' : 'emulator';
  final bundled =
      '${context.androidSdk}${Platform.pathSeparator}emulator${Platform.pathSeparator}$executable';
  if (File(bundled).existsSync()) return bundled;
  return context.which(executable);
}

String _shellQuote(String value) => "'${value.replaceAll("'", "'\\''")}'";

List<String> _setsidPrefix(ToolContext context) {
  if (!Platform.isLinux) return const [];
  final setsid = context.which('setsid');
  if (setsid == null) return const [];
  // 已经是进程组长时 setsid 会 fork；--wait 保证调用方等到模拟器真正退出。
  final supportsWait =
      Process.runSync(setsid, const ['--wait', 'true']).exitCode == 0;
  return supportsWait ? [setsid, '--wait'] : [setsid];
}

Future<void> _stop(ToolContext context, List<String> args) async {
  final adb = _requireAdb(context);
  final serial = args.isNotEmpty ? args.first : runningEmulator(adb);
  if (serial == null) {
    context.fail('没有找到运行中的模拟器');
  }

  final androidCli = context.androidCli;
  var stopped = false;
  if (androidCli != null) {
    final code = await context.runInherit([
      androidCli,
      'emulator',
      'stop',
      serial,
    ]);
    stopped = code == 0;
  }
  if (!stopped) {
    context.log('Android CLI 停止失败，退回 adb emu kill');
    await context.runCapture([adb, '-s', serial, 'emu', 'kill']);
  }
  context.log('已停止：$serial');
}

Future<void> _status(ToolContext context) async {
  final adb = _requireAdb(context);
  final androidCli = context.androidCli;
  stdout.writeln('== AVD ==');
  if (androidCli == null) {
    stdout.writeln('（未找到 Android CLI）');
  } else {
    final outcome = await context.runCapture([androidCli, 'emulator', 'list']);
    stdout.write('${outcome.stdout}${outcome.stderr}');
  }
  stdout.writeln('== 设备 ==');
  final devices = await context.runCapture([adb, 'devices']);
  stdout.write('${devices.stdout}${devices.stderr}');

  final serial = runningEmulator(adb);
  if (serial == null) return;
  stdout.writeln('== 启动状态（$serial）==');
  final boot = await context.runCapture([
    adb,
    '-s',
    serial,
    'shell',
    'getprop',
    'sys.boot_completed',
  ]);
  stdout.writeln(boot.stdout.trim());
  final page = await context.runCapture([
    adb,
    '-s',
    serial,
    'shell',
    'getconf',
    'PAGE_SIZE',
  ]);
  stdout.writeln('页大小: ${page.stdout.trim()}');
}

/// `car`：Android Auto 媒体库探针（真实 MediaBrowser 客户端）。
///
/// 探针工程在 `tool/android_car_probe/`，不随应用打包；本命令负责构建 / 安装 /
/// 启动并打印 `CarProbe` 日志。默认先 force-stop 应用，验证「无 Activity 冷启动
/// → 浏览四个根」；`--play <mediaId>` 额外验证选中起播。
library;

import 'dart:io';

import '../context.dart';

Future<void> runCar(ToolContext context, List<String> args) async {
  if (args.isEmpty || args.first == '-h' || args.first == '--help') {
    stdout.writeln(carUsage);
    exitCode = args.isEmpty ? 2 : 0;
    return;
  }
  switch (args.first) {
    case 'probe':
      await _probe(context, args.sublist(1));
    default:
      stderr.writeln('[agent] 未知子命令：${args.first}（car -h 看用法）');
      exitCode = 2;
  }
}

const String carUsage = '''
用法: dart run tool/agent/cli.dart car probe [--play <mediaId>]

构建并安装 tool/android_car_probe，force-stop 应用后启动探针：
- 预置：应用已安装且至少启动过一次（媒体库服务可用）；
- 默认只浏览 root / queue / favorites / recent / playlists；
- --play <mediaId> 额外让探针选中该条目（如 favorite:mock:seed-2）。

输出 CarProbe 日志；看到 DONE 表示请求全部完成。真实 Android Auto 的 UI /
语音仍以车机或 Desktop Head Unit 为准。
''';

Future<void> _probe(ToolContext context, List<String> args) async {
  String? playMediaId;
  for (var i = 0; i < args.length; i++) {
    switch (args[i]) {
      case '--play':
        if (i + 1 >= args.length) {
          context.fail('--play 需要一个 mediaId');
        }
        playMediaId = args[++i];
      default:
        context.fail('未知选项：${args[i]}（car -h 看用法）');
    }
  }

  final adb =
      context.adb ??
      context.fail('未找到 adb（设 ANDROID_SDK_ROOT，或把 platform-tools 加进 PATH）');
  final probeDir =
      '${context.repoRoot}${Platform.pathSeparator}tool${Platform.pathSeparator}android_car_probe';
  final wrapper = context.isWindows
      ? '${context.repoRoot}${Platform.pathSeparator}android${Platform.pathSeparator}gradlew.bat'
      : '${context.repoRoot}${Platform.pathSeparator}android${Platform.pathSeparator}gradlew';
  if (!File(wrapper).existsSync()) {
    context.fail('缺少 Gradle wrapper：$wrapper');
  }
  // 探针是独立 Gradle 工程：写入当前机器的 SDK 路径，不把 local.properties
  // 提交进仓库（.gitignore 已忽略）。
  File('$probeDir${Platform.pathSeparator}local.properties').writeAsStringSync(
    'sdk.dir=${context.androidSdk.replaceAll('\\', '\\\\')}\n',
  );

  context.log('构建 Android Auto 探针…');
  final build = await context.runCapture([
    wrapper,
    '-p',
    probeDir,
    'assembleDebug',
    '--console=plain',
  ], timeout: const Duration(minutes: 15));
  if (!build.ok) {
    stdout.write(build.stdout);
    stderr.write(build.stderr);
    context.fail('探针构建失败（exit=${build.exitCode}）');
  }
  final apk =
      '$probeDir${Platform.pathSeparator}app${Platform.pathSeparator}build${Platform.pathSeparator}outputs${Platform.pathSeparator}apk${Platform.pathSeparator}debug${Platform.pathSeparator}app-debug.apk';
  if (!File(apk).existsSync()) {
    context.fail('探针 APK 不存在：$apk');
  }

  final install = await context.runCapture([
    adb,
    'install',
    '-r',
    apk,
  ], timeout: const Duration(minutes: 3));
  if (!install.ok) {
    stdout.write(install.stdout);
    stderr.write(install.stderr);
    context.fail('探针安装失败');
  }

  // 必须是完全未运行的 Molia：服务绑定才会触发共享 engine 冷启动。
  await context.runCapture([
    adb,
    'shell',
    'am',
    'force-stop',
    'top.stillmisty.molia',
  ]);
  await context.runCapture([adb, 'logcat', '-c']);

  final launch = [
    adb,
    'shell',
    'am',
    'start',
    '-n',
    'dev.molia.carprobe/.MainActivity',
    if (playMediaId != null) ...['--es', 'playMediaId', playMediaId],
  ];
  final started = await context.runCapture(launch);
  if (!started.ok) {
    stdout.write(started.stdout);
    stderr.write(started.stderr);
    context.fail('探针启动失败');
  }

  final deadline = DateTime.now().add(const Duration(seconds: 45));
  String logs = '';
  while (DateTime.now().isBefore(deadline)) {
    final outcome = await context.runCapture([
      adb,
      'logcat',
      '-d',
      '-s',
      'CarProbe:I',
    ]);
    logs = outcome.stdout;
    if (logs.contains('DONE') || logs.contains('connect failed')) break;
    await Future<void>.delayed(const Duration(seconds: 2));
  }

  stdout.write(logs);
  if (logs.contains('connect failed')) {
    context.fail('探针无法连接 Molia 媒体库服务（见上方 CarProbe 日志）');
  }
  if (!logs.contains('root ->')) {
    context.fail('探针没有拿到媒体库根（见上方 CarProbe 日志）');
  }
  // 探针只验证连接；退出前台，不留下第二个媒体应用参与系统恢复。
  await context.runCapture([
    adb,
    'shell',
    'am',
    'force-stop',
    'dev.molia.carprobe',
  ]);
  context.log('Android Auto 探针通过；真实车机 UI / 语音仍需人工验证');
}

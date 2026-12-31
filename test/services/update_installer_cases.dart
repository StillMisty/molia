/// 桌面更新安装目录安全校验与 POSIX 助手回滚范围。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:molia/services/update/update_installer.dart';
import 'package:path/path.dart' as p;

Future<void> _createBundle(
  Directory dir, {
  required String executableName,
  bool windows = false,
}) async {
  await dir.create(recursive: true);
  await Directory(p.join(dir.path, 'data')).create(recursive: true);
  await File(p.join(dir.path, executableName)).writeAsString('app');
  if (windows) {
    await File(p.join(dir.path, 'flutter_windows.dll')).writeAsString('dll');
  } else {
    await Directory(p.join(dir.path, 'lib')).create(recursive: true);
  }
}

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('molia_update_installer_');
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  group('桌面安装目录校验', () {
    test('接受专用 bundle 子目录；拒绝共享目录 / 主目录 / 祖先 / 非 bundle', () async {
      final home = Directory(p.join(root.path, 'home'));
      final env = {'HOME': home.path, 'USERPROFILE': home.path};
      final app = Directory(p.join(home.path, 'Downloads', 'molia-linux'));
      await _createBundle(app, executableName: 'molia');

      Future<bool> check(Directory dir, {String? exe, bool windows = false}) =>
          UpdateInstaller.isDedicatedAppDirectory(
            installDirPath: dir.path,
            executablePath:
                exe ?? p.join(dir.path, windows ? 'molia.exe' : 'molia'),
            windows: windows,
            environment: env,
            systemTempPath: root.path,
          );

      expect(await check(app), isTrue);

      final downloads = Directory(p.join(home.path, 'Downloads'));
      await _createBundle(downloads, executableName: 'molia');
      expect(await check(downloads), isFalse, reason: '共享 Downloads 根目录');

      final homeBundle = Directory(home.path);
      await _createBundle(homeBundle, executableName: 'molia');
      expect(await check(homeBundle), isFalse, reason: '主目录本身');

      expect(await check(Directory(root.path)), isFalse, reason: '主目录祖先');
      expect(await check(Directory('/')), isFalse, reason: '系统根目录');

      final empty = Directory(p.join(home.path, 'Documents', 'empty'));
      await empty.create(recursive: true);
      expect(await check(empty), isFalse, reason: '缺少 Flutter bundle 结构');

      expect(
        await check(app, exe: p.join(home.path, 'molia')),
        isFalse,
        reason: '可执行文件不在安装目录内',
      );

      final windowsApp = Directory(p.join(home.path, 'Apps', 'MoliaWin'));
      await _createBundle(
        windowsApp,
        executableName: 'molia.exe',
        windows: true,
      );
      expect(await check(windowsApp, windows: true), isTrue);
      expect(await check(windowsApp, windows: false), isFalse);
    });
  });

  group('POSIX 更新助手脚本', () {
    test('成功替换并保留目录内无关用户文件', () async {
      if (Platform.isWindows) return;
      final dst = Directory(p.join(root.path, 'app'));
      await dst.create();
      await File(p.join(dst.path, 'molia')).writeAsString('old');
      await File(p.join(dst.path, 'old.txt')).writeAsString('old');
      await File(p.join(dst.path, 'notes.txt')).writeAsString('user');

      final src = Directory(p.join(root.path, 'payload'));
      await src.create();
      final exe = File(p.join(src.path, 'molia'))
        ..writeAsStringSync('#!/bin/sh\nexit 0\n');
      await Process.run('chmod', ['+x', exe.path]);
      await File(p.join(src.path, 'old.txt')).writeAsString('new');
      await File(p.join(src.path, 'new.txt')).writeAsString('added');

      final script = File(p.join(root.path, 'helper.sh'))
        ..writeAsStringSync(UpdateInstaller.posixHelperScript);
      final log = p.join(root.path, 'install.log');
      final result = await Process.run('/bin/sh', [
        script.path,
        '999999',
        src.path,
        dst.path,
        p.join(dst.path, 'molia'),
        log,
      ]);

      expect(result.exitCode, 0);
      expect(File(p.join(dst.path, 'old.txt')).readAsStringSync(), 'new');
      expect(File(p.join(dst.path, 'new.txt')).readAsStringSync(), 'added');
      expect(File(p.join(dst.path, 'notes.txt')).readAsStringSync(), 'user');
      expect(src.existsSync(), isFalse);
      expect(File(log).readAsStringSync(), contains('update completed'));
    });

    test('回滚只恢复 / 删除 payload 清单内文件，不递归删安装目录', () async {
      if (Platform.isWindows) return;
      final dst = Directory(p.join(root.path, 'app'));
      await dst.create();
      await Directory(p.join(dst.path, 'data')).create();
      await File(p.join(dst.path, 'molia')).writeAsString('old-exe');
      await File(p.join(dst.path, 'old.txt')).writeAsString('old');
      await File(p.join(dst.path, 'notes.txt')).writeAsString('user-data');
      await File(p.join(dst.path, 'data', 'a.txt')).writeAsString('old-data');

      final src = Directory(p.join(root.path, 'payload'));
      await src.create();
      await Directory(p.join(src.path, 'data')).create();
      // 非可执行 payload 触发复制后的校验失败，从而走回滚。
      await File(p.join(src.path, 'molia')).writeAsString('new-not-exec');
      await File(p.join(src.path, 'old.txt')).writeAsString('new');
      await File(p.join(src.path, 'new.txt')).writeAsString('added');
      await File(p.join(src.path, 'data', 'a.txt')).writeAsString('new-data');
      await File(p.join(src.path, 'data', 'new.txt')).writeAsString('added');

      final script = File(p.join(root.path, 'helper.sh'))
        ..writeAsStringSync(UpdateInstaller.posixHelperScript);
      final log = p.join(root.path, 'install.log');
      final result = await Process.run('/bin/sh', [
        script.path,
        '999999',
        src.path,
        dst.path,
        p.join(dst.path, 'molia'),
        log,
      ]);

      expect(result.exitCode, 1);
      expect(dst.existsSync(), isTrue);
      expect(
        File(p.join(dst.path, 'notes.txt')).readAsStringSync(),
        'user-data',
      );
      expect(File(p.join(dst.path, 'molia')).readAsStringSync(), 'old-exe');
      expect(File(p.join(dst.path, 'old.txt')).readAsStringSync(), 'old');
      expect(File(p.join(dst.path, 'new.txt')).existsSync(), isFalse);
      expect(
        File(p.join(dst.path, 'data', 'a.txt')).readAsStringSync(),
        'old-data',
      );
      expect(File(p.join(dst.path, 'data', 'new.txt')).existsSync(), isFalse);
      expect(File(log).readAsStringSync(), contains('rolling back'));
    });
  });
}

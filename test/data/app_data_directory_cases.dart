/// 应用数据目录 helper：当前平台目录解析与下载存储基础 IO。
library;

import 'dart:io';

import 'package:flutter/foundation.dart' show TargetPlatform;
import 'package:flutter_test/flutter_test.dart';
import 'package:molia/data/downloads/download_storage_io.dart';
import 'package:molia/data/files/app_data_directory.dart';

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('molia_app_data_');
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  test('目录选择：Windows 用 LocalAppData，其余平台用应用支持目录', () async {
    final local = Directory('${root.path}/localappdata')..createSync();
    final support = Directory('${root.path}/support')..createSync();

    final windows = await appDataDirectory(
      platform: TargetPlatform.windows,
      windowsDirectory: () async => local,
      supportDirectory: () async => support,
    );
    expect(windows.path, local.path);

    final linux = await appDataDirectory(
      platform: TargetPlatform.linux,
      windowsDirectory: () async => local,
      supportDirectory: () async => support,
    );
    expect(linux.path, support.path);
  });

  test('下载 journal 根直接用当前应用数据目录', () async {
    final support = Directory('${root.path}/support')..createSync();
    final storage = IoDownloadStorage(supportDirectory: () async => support);

    expect(await storage.journalRoot(), '${support.path}/download_journal');
  });

  test('下载存储 rename 创建目标父目录并搬移文件', () async {
    final storage = IoDownloadStorage(rootOverride: root.path);
    final source = File('${root.path}/audio/song.part')
      ..createSync(recursive: true)
      ..writeAsStringSync('bytes');
    final target = '${root.path}/nested/deep/song.mp3';

    await storage.rename(source.path, target);

    expect(File(target).readAsStringSync(), 'bytes');
    expect(source.existsSync(), isFalse);
  });
}

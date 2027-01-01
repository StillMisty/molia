/// 架构守卫共享的 `lib/**` 源码扫描缓存。
///
/// 同一测试进程里 15 组守卫反复列目录并逐个读文件；缓存后源码只读一次，
/// 守卫时间从按秒计的重复 IO 降到纯内存正则。
library;

import 'dart:io';

List<String>? _files;
final Map<String, String> _sources = {};

/// `lib/**/*.dart` 的相对路径（`/` 分隔），按字典序稳定排序。
List<String> libDartFiles() {
  final cached = _files;
  if (cached != null) return cached;
  final dir = Directory('lib');
  if (!dir.existsSync()) return _files = const [];
  return _files =
      dir
          .listSync(recursive: true)
          .whereType<File>()
          .map((file) => file.path.replaceAll('\\', '/'))
          .where((path) => path.endsWith('.dart'))
          .toList()
        ..sort();
}

/// 读取缓存的源码；文件不存在返回空串。
String readLibSource(String path) {
  final cached = _sources[path];
  if (cached != null) return cached;
  final file = File(path);
  return _sources[path] = file.existsSync() ? file.readAsStringSync() : '';
}

bool libFileExists(String path) => File(path).existsSync();

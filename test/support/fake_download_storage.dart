import 'dart:convert';
import 'dart:typed_data';

import 'package:molia/data/downloads/download_storage.dart';

/// 内存下载存储（下载服务测试用）：文件内容存内存 map，路径即键。
class FakeDownloadStorage implements DownloadStorage {
  FakeDownloadStorage({
    this.root = '/downloads',
    this.available = true,
    this.journalRootPath = '/download_journal',
  });

  /// [downloadsRoot] 返回值；[available] 为 false 时返回 null（存储不可用语义）。
  String? root;
  bool available;

  /// [journalRoot] 返回值；null 表示提交日志不可用。
  String? journalRootPath;

  /// 路径 → 文件内容。
  final Map<String, List<int>> files = {};

  /// 已存在的目录（缺文件探测判断根目录是否可用）。
  final Set<String> directories = {};

  /// 路径 → 修改时间（毫秒）；未登记的路径返回 0。
  final Map<String, int> mtimes = {};

  /// 已删除过的路径（含重复删除尝试）。
  final List<String> deleted = [];

  /// true（默认）模拟可覆盖目标的 rename；false 模拟目标已存在时失败的
  /// 平台（如部分桌面文件系统），用于验证提交 / 恢复 / 回滚先删再换。
  bool renameOverwrites = true;

  /// 最近一次写流进度回调的累计字节数（测试等待分片被消费用）。
  int? lastProgressReceived;

  @override
  Future<String?> downloadsRoot() async => available ? root : null;

  @override
  Future<String?> journalRoot() async => available ? journalRootPath : null;

  @override
  Future<bool> fileExists(String path) async => files.containsKey(path);

  @override
  Future<bool> directoryExists(String path) async =>
      directories.contains(path) ||
      files.keys.any((key) => key.startsWith('$path/'));

  @override
  Future<bool> locatorReachable(String path) async {
    final slash = path.lastIndexOf('/');
    final parent = slash <= 0 ? '/' : path.substring(0, slash);
    return directoryExists(parent);
  }

  @override
  Future<int> fileSize(String path) async => files[path]?.length ?? 0;

  @override
  Future<int?> fileMtime(String path) async =>
      files.containsKey(path) ? (mtimes[path] ?? 0) : null;

  @override
  Future<void> copyFile(String from, String to) async {
    final bytes = files[from];
    if (bytes != null) files[to] = List<int>.of(bytes);
  }

  @override
  Future<List<String>> listFiles(String dirPath) async => [
    for (final path in files.keys)
      if (path.startsWith(dirPath)) path,
  ];

  @override
  Future<Uint8List?> readBytes(String path) async {
    final bytes = files[path];
    return bytes == null ? null : Uint8List.fromList(bytes);
  }

  @override
  Future<Uint8List?> readHead(String path, int length) async {
    final bytes = files[path];
    if (bytes == null) return null;
    final count = bytes.length < length ? bytes.length : length;
    return Uint8List.fromList(bytes.sublist(0, count));
  }

  @override
  Future<Uint8List?> readRange(String path, int start, int length) async {
    final bytes = files[path];
    if (bytes == null || start < 0 || length < 0 || start > bytes.length) {
      return null;
    }
    final end = (start + length).clamp(start, bytes.length);
    return Uint8List.fromList(bytes.sublist(start, end));
  }

  @override
  Future<Stream<List<int>>> readStream(String path, {int start = 0}) async {
    final bytes = files[path];
    if (bytes == null) return const Stream<List<int>>.empty();
    final offset = start.clamp(0, bytes.length);
    return Stream.value(Uint8List.fromList(bytes.sublist(offset)));
  }

  @override
  Future<void> writeStream(
    String path,
    Stream<List<int>> stream, {
    int? total,
    void Function(int received, int? total)? onProgress,
  }) async {
    final bytes = <int>[];
    await for (final chunk in stream) {
      bytes.addAll(chunk);
      onProgress?.call(bytes.length, total);
      // 回调之后再记录：测试看到该值时，服务的进度处理已经完成。
      lastProgressReceived = bytes.length;
    }
    files[path] = bytes;
  }

  @override
  Future<void> writeBytes(String path, List<int> bytes) async {
    files[path] = List<int>.of(bytes);
  }

  @override
  Future<void> writeString(String path, String content) async {
    files[path] = utf8.encode(content);
  }

  @override
  Future<String?> readString(String path) async {
    final bytes = files[path];
    return bytes == null ? null : utf8.decode(bytes);
  }

  @override
  Future<void> rename(String from, String to) async {
    if (!renameOverwrites && files.containsKey(to)) {
      throw StateError('rename 目标已存在: $to');
    }
    final bytes = files.remove(from);
    if (bytes != null) files[to] = bytes;
  }

  @override
  Future<void> deleteQuietly(String path) async {
    deleted.add(path);
    files.remove(path);
  }
}

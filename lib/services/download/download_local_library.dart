/// 本地导入 / 本地文件写入模块：本地文件就地引用、标签刷新、扫描端口、
/// 缺文件标记与重定位的唯一串行写路径。
///
/// 为什么独立成模块：手动导入、扫描器增量批次、缺文件探测与缺失重定位都经
/// [LocalWriteGate] 串行化，并共用「读标签 → 装配记录 → 落库 / 重定位」的
/// 顺序；分散在服务里时同一路径并发读改写容易产生重复导入或覆盖刚写下的
/// 状态。本模块不反向依赖 `DownloadService`：记录存储、存储、装配器、写队列
/// 与就绪等待全部由构造注入，可单独测试。
library;

import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../../data/downloads/audio_tag_reader.dart';
import '../../data/downloads/download_storage.dart';
import '../../data/files/local_locator.dart';
import '../../data/local_identity.dart';
import '../../domain/models/download.dart';
import '../local/local_write_gate.dart';
import '../local/music_folder_scanner.dart';
import 'download_file_layout.dart';
import 'download_manager.dart' show LocalRelocateResult;
import 'download_record_assembler.dart';
import 'download_record_store.dart';

/// 本地导入 / 本地文件库（`DownloadService` 持有并委派）。
class DownloadLocalLibrary implements LocalScanTarget {
  DownloadLocalLibrary({
    required this._writeGate,
    required this._recordStore,
    required this._storage,
    required this._assembler,
    required this._ensureReady,
  });

  final LocalWriteGate _writeGate;
  final DownloadRecordStore _recordStore;
  final DownloadStorage _storage;
  final DownloadRecordAssembler _assembler;
  final Future<void> Function() _ensureReady;

  /// 导入本地音频文件（就地引用：不复制、不移动，删除记录不动原文件）。
  ///
  /// 记录使用稳定本地身份 `localKey = file:<uuid>`（`originSongId` 镜像它），
  /// 同路径重复导入复用已有 `localKey`（幂等，收藏 / 列表引用不变）；标题 /
  /// 歌手 / 专辑读文件标签（mp3 / flac，见 `audio_tag_reader.dart`），其余
  /// 格式按 `歌手 - 歌名` 文件名兜底。
  ///
  /// 返回 `(导入数, 跳过数)`：路径为空 / 文件不存在 / 非音频后缀 /
  /// 存储不可用计入跳过。
  Future<(int, int)> importLocalFiles(Iterable<String> paths) =>
      _writeGate.run(() => _importLocalFiles(paths));

  Future<(int, int)> _importLocalFiles(Iterable<String> paths) async {
    await _ensureReady();
    var imported = 0;
    var skipped = 0;
    if (!_recordStore.records.supported) return (0, paths.length);
    for (final rawPath in paths) {
      final trimmed = rawPath.trim();
      final path = isContentLocator(trimmed) ? trimmed : p.normalize(trimmed);
      // 后缀不带点（`audioExtensions` 约定）；标签解析要带点的原始后缀。
      final extensionName = audioExtensionOfLocator(path);
      if (path.isEmpty ||
          !DownloadFileLayout.audioExtensions.contains(extensionName)) {
        skipped++;
        continue;
      }
      final size = await _storage.fileSize(path);
      if (size <= 0) {
        skipped++;
        continue;
      }
      // 重复导入复用稳定身份，只刷新元数据；扫描的新文件走 importFile。
      await _importLocalFile(path, sizeBytes: size);
      imported++;
    }
    return (imported, skipped);
  }

  /// 显式「从文件刷新信息」：重读标签并覆盖展示元数据（扫描不会自动调用）。
  Future<DownloadedTrack?> refreshLocalMetadata(DownloadedTrack record) =>
      _writeGate.run(() async {
        final path = record.filePath;
        if (path == null || path.isEmpty) return null;
        final extension = '.${audioExtensionOfLocator(path)}';
        if (!DownloadFileLayout.audioExtensions.contains(
          extension.replaceFirst('.', ''),
        )) {
          return null;
        }
        final size = await _storage.fileSize(path);
        if (size <= 0) return null;
        final head =
            await _storage.readHead(path, kAudioTagReadLimit) ?? Uint8List(0);
        final tags = readAudioTags(head, extension: extension, fileSize: size);
        final fallback = splitFileNameMetadata(audioBaseNameOfLocator(path));
        final updated = record.copyWith(
          title: tags.title ?? fallback.title,
          artist: tags.artist ?? fallback.artist,
          album: tags.album ?? record.album,
          durationMs: tags.durationMs,
          sizeBytes: size,
          mtimeMs: await _storage.fileMtime(path),
          clearMissingAt: !await _storage.fileExists(path) ? false : true,
        );
        await _recordStore.save(updated);
        return updated;
      });

  /// 扫描器端口：当前全部导入记录。
  @override
  Future<List<DownloadedTrack>> listImported() async {
    await _ensureReady();
    return [
      for (final record in _recordStore.records.downloads)
        if (record.imported) record,
    ];
  }

  /// 扫描器端口：新文件 import（读标签，生成 / 复用稳定身份）。
  @override
  Future<void> importFile(
    String path, {
    required int sizeBytes,
    required int mtimeMs,
  }) => _writeGate.run(() async {
    await _ensureReady();
    await _importLocalFile(path, sizeBytes: sizeBytes, mtimeMs: mtimeMs);
  });

  /// 扫描器端口：已有文件只刷新技术字段（标题等用户可见元数据不动）。
  @override
  Future<void> refreshFile(
    DownloadedTrack record, {
    required int sizeBytes,
    required int mtimeMs,
  }) => _writeGate.run(() async {
    final path = record.filePath;
    if (path == null || path.isEmpty) return;
    await _recordStore.relocate(
      record,
      path: path,
      sizeBytes: sizeBytes,
      mtimeMs: mtimeMs,
    );
  });

  /// 扫描器端口：提交一个增量批次（≤200 条），整批排在同一写队列里。
  @override
  Future<void> commitBatch(
    List<LocalScanChange> changes,
  ) => _writeGate.run(() async {
    for (final change in changes) {
      switch (change) {
        case LocalScanImport(:final path, :final sizeBytes, :final mtimeMs):
          await _importLocalFile(path, sizeBytes: sizeBytes, mtimeMs: mtimeMs);
        case LocalScanRefresh(:final record, :final sizeBytes, :final mtimeMs):
          final path = record.filePath;
          if (path == null || path.isEmpty) continue;
          await _recordStore.relocate(
            record,
            path: path,
            sizeBytes: sizeBytes,
            mtimeMs: mtimeMs,
          );
        case LocalScanMissing(:final record):
          if (!record.hasAudio || record.isMissing) continue;
          await _recordStore.markMissing(
            record,
            missingAt: DateTime.now().millisecondsSinceEpoch,
          );
      }
    }
  });

  /// 扫描器端口：根目录成功枚举后仍找不到的文件标记缺失。
  @override
  Future<void> markMissing(DownloadedTrack record) => _writeGate.run(() async {
    if (!record.hasAudio || record.isMissing) return;
    final missingAt = DateTime.now().millisecondsSinceEpoch;
    await _recordStore.markMissing(record, missingAt: missingAt);
  });

  /// 单文件导入的唯一实现（手动导入 / 扫描共用）。
  ///
  /// [mtimeMs] 未给时现读；同路径旧记录复用 `localKey`。
  Future<DownloadedTrack> _importLocalFile(
    String path, {
    required int sizeBytes,
    int? mtimeMs,
  }) async {
    final extension = '.${audioExtensionOfLocator(path)}';
    final head =
        await _storage.readHead(path, kAudioTagReadLimit) ?? Uint8List(0);
    final tags = readAudioTags(head, extension: extension, fileSize: sizeBytes);
    final fallback = splitFileNameMetadata(audioBaseNameOfLocator(path));
    final existing =
        _recordStore.records.importedRecordForPath(path) ??
        await _recordStore.findImportedByPath(path);
    final record = _assembler.forLocalImport(
      filePath: path,
      sizeBytes: sizeBytes,
      title: tags.title ?? fallback.title,
      artist: tags.artist ?? fallback.artist,
      album: tags.album ?? '',
      durationMs: tags.durationMs,
      // 同路径重复导入必须复用旧身份，否则收藏 / 列表会变成失效引用。
      localKey: existing?.localKey ?? newLocalKey(),
      mtimeMs: mtimeMs ?? await _storage.fileMtime(path),
    );
    await _recordStore.save(record);
    return record;
  }

  /// 重定位（「重新选择文件」）：只改路径 / 大小 / 修改时间并清除缺失状态。
  ///
  /// 导入保留 `localKey` 与全部引用；下载副本保留原音源键。文件不存在 /
  /// 后缀不在音频集合内 / 记录没有音频时返回对应结果，不改任何状态。
  Future<LocalRelocateResult> relocate(
    DownloadedTrack record,
    String newPath,
  ) => _writeGate.run(() => _relocate(record, newPath));

  Future<LocalRelocateResult> _relocate(
    DownloadedTrack record,
    String newPath,
  ) async {
    final rawPath = newPath.trim();
    final path = isContentLocator(rawPath) ? rawPath : p.normalize(rawPath);
    final extension = audioExtensionOfLocator(path);
    if (path.isEmpty ||
        !DownloadFileLayout.audioExtensions.contains(extension)) {
      return LocalRelocateResult.unsupportedFormat;
    }
    final size = await _storage.fileSize(path);
    if (size <= 0) return LocalRelocateResult.fileMissing;
    final mtime = await _storage.fileMtime(path);
    await _recordStore.relocate(
      record,
      path: path,
      sizeBytes: size,
      mtimeMs: mtime,
    );
    return LocalRelocateResult.relocated;
  }
}

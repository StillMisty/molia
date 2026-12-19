/// 下载提交日志（write-ahead journal）：提交清单写入成功后才允许 rename，
/// DB 落库后删除。
///
/// 为什么不写数据库：提交日志只覆盖「文件提交 / 落库」这一极短窗口，加表 /
/// 迁移会牵动 drift schema；单条 JSON 也便于在启动时逐条恢复 / 清理。
///
/// 为什么放应用支持目录而不是下载根：用户可能改保存位置或清空公共下载目录，
/// 提交日志不能跟着丢；同时它也不是用户文件，不应出现在「下载」文件夹。
///
/// 两类 marker 共用 `<md5(key)>.json`：
/// - 旧格式：直接存一条 `DownloadedTrack`（平铺字段），继续可读、可恢复；
/// - 清单格式：`record` + 暂存→最终 rename 对，供崩溃后幂等补完多文件提交。
library;

import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;

import '../../data/downloads/download_storage.dart';
import '../../domain/models/download.dart';

/// 一条待恢复的提交日志。
class DownloadJournalEntry {
  const DownloadJournalEntry({
    required this.markerPath,
    required this.record,
    this.renames = const [],
    this.isManifest = false,
  });

  final String markerPath;

  /// 最终应落库的记录（清单模式下是完整最终记录）。
  final DownloadedTrack record;

  /// 清单模式：按顺序补完的暂存 → 最终 rename 对；旧格式为空。
  final List<DownloadJournalRename> renames;

  /// 是否清单格式（`record` + `renames`）；旧平铺记录 marker 为 false。
  final bool isManifest;
}

/// 清单中的一次幂等 rename：源不存在且目标存在视为已完成。
class DownloadJournalRename {
  const DownloadJournalRename({required this.from, required this.to});

  final String from;
  final String to;
}

/// 文件型下载提交日志（每个原音源曲目键一个 marker）。
class DownloadJournal {
  DownloadJournal(this._storage);

  final DownloadStorage _storage;
  final Logger _logger = Logger('molia.download_journal');
  bool _unavailableLogged = false;

  /// 写一条旧格式 pending 记录（单条平铺记录，兼容既有恢复与测试）。
  ///
  /// 返回 false 表示这次提交没有崩溃保护（目录不可用 / 编码失败 / 写临时
  /// 文件或 rename 失败）。调用方必须在 rename 前中止，不能把「没有提交
  /// 日志的 rename」当成成功——否则崩溃恢复保证失效。
  Future<bool> write(DownloadedTrack record) =>
      _writePayload(record.key, _encode(record));

  /// 写清单 pending 记录：最终记录 + 按序暂存→最终 rename 对。
  ///
  /// 清单写入成功即提交点；写失败必须在任何最终路径 rename 前中止。
  Future<bool> writeManifest(
    DownloadedTrack record,
    List<DownloadJournalRename> renames,
  ) => _writePayload(record.key, {
    'version': 2,
    'record': _encode(record),
    'renames': [
      for (final rename in renames) {'from': rename.from, 'to': rename.to},
    ],
  });

  Future<bool> _writePayload(String key, Map<String, dynamic> payload) async {
    final root = await _journalRoot();
    if (root == null) return false;
    final target = _markerPath(root, key);
    final tmp = '$target.tmp';
    String content;
    try {
      content = jsonEncode(payload);
    } catch (e) {
      _logger.warning('下载日志编码失败（$key）: $e');
      await _storage.deleteQuietly(tmp);
      return false;
    }
    try {
      await _storage.writeString(tmp, content);
      // 部分平台 rename 不覆盖已有文件：先删旧目标再改名。
      await _storage.deleteQuietly(target);
      await _storage.rename(tmp, target);
      return true;
    } catch (e) {
      _logger.warning('下载日志写入失败（$key）: $e');
      await _storage.deleteQuietly(tmp);
      return false;
    }
  }

  /// 读取全部有效 marker；顺手清理 `.tmp` 与损坏 JSON。
  Future<List<DownloadJournalEntry>> readAll() async {
    final root = await _journalRoot();
    if (root == null) return const [];
    try {
      final paths = await _storage.listFiles(root);
      final entries = <DownloadJournalEntry>[];
      for (final path in paths) {
        if (path.endsWith('.tmp')) {
          await _storage.deleteQuietly(path);
          continue;
        }
        if (!path.endsWith('.json')) continue;
        final text = await _storage.readString(path);
        if (text == null) {
          await _storage.deleteQuietly(path);
          continue;
        }
        final entry = _decodeEntry(path, text);
        if (entry == null) {
          await _storage.deleteQuietly(path);
          continue;
        }
        entries.add(entry);
      }
      return entries;
    } catch (e) {
      _logger.warning('下载日志扫描失败: $e');
      return const [];
    }
  }

  /// 删除某个曲目键对应的 marker（含残留 tmp）。
  Future<void> remove(String key) async {
    final root = await _journalRoot();
    if (root == null) return;
    final target = _markerPath(root, key);
    await _storage.deleteQuietly(target);
    await _storage.deleteQuietly('$target.tmp');
  }

  /// 删除读取时拿到的 marker。
  Future<void> removePath(String markerPath) async {
    await _storage.deleteQuietly(markerPath);
  }

  Future<String?> _journalRoot() async {
    try {
      final root = await _storage.journalRoot();
      if (root == null && !_unavailableLogged) {
        _unavailableLogged = true;
        _logger.warning('下载日志目录不可用：本次运行无崩溃恢复');
      }
      return root;
    } catch (e) {
      _logger.warning('下载日志目录不可用: $e');
      return null;
    }
  }

  static String _markerPath(String root, String key) =>
      p.join(root, '${crypto.md5.convert(utf8.encode(key))}.json');

  static Map<String, dynamic> _encode(DownloadedTrack record) => {
    'originSourceKey': record.originSourceKey,
    'originSongId': record.originSongId,
    'title': record.title,
    'artist': record.artist,
    'album': record.album,
    'coverUrl': record.coverUrl,
    'durationMs': record.durationMs,
    'raw': record.raw,
    'quality': record.quality,
    'filePath': record.filePath,
    'sizeBytes': record.sizeBytes,
    'lyricPath': record.lyricPath,
    'coverPath': record.coverPath,
    'publicUri': record.publicUri,
    'imported': record.imported,
    'downloadedAt': record.downloadedAt,
  };

  static DownloadJournalEntry? _decodeEntry(String path, String text) {
    try {
      final json = jsonDecode(text);
      if (json is! Map<String, dynamic>) return null;
      final recordValue = json['record'];
      if (recordValue is Map) {
        final record = _decodeRecord(Map<String, dynamic>.from(recordValue));
        if (record == null) return null;
        final renamesValue = json['renames'];
        if (renamesValue is! List) return null;
        final renames = <DownloadJournalRename>[];
        for (final item in renamesValue) {
          if (item is! Map) return null;
          final from = _string(item['from']);
          final to = _string(item['to']);
          if (from == null || from.isEmpty || to == null || to.isEmpty) {
            return null;
          }
          renames.add(DownloadJournalRename(from: from, to: to));
        }
        return DownloadJournalEntry(
          markerPath: path,
          record: record,
          renames: List.unmodifiable(renames),
          isManifest: true,
        );
      }
      final record = _decodeRecord(json);
      if (record == null) return null;
      return DownloadJournalEntry(markerPath: path, record: record);
    } catch (_) {
      return null;
    }
  }

  static DownloadedTrack? _decodeRecord(Map<String, dynamic> json) {
    try {
      final sourceKey = _string(json['originSourceKey']);
      final songId = _string(json['originSongId']);
      if (sourceKey == null || songId == null) return null;
      final rawValue = json['raw'];
      final raw = rawValue is Map
          ? Map<String, dynamic>.from(rawValue)
          : const <String, dynamic>{};
      return DownloadedTrack(
        originSourceKey: sourceKey,
        originSongId: songId,
        title: _string(json['title']) ?? '',
        artist: _string(json['artist']) ?? '',
        album: _string(json['album']) ?? '',
        coverUrl: _string(json['coverUrl']),
        durationMs: _int(json['durationMs']),
        raw: raw,
        quality: _string(json['quality']) ?? '',
        filePath: _string(json['filePath']),
        sizeBytes: _int(json['sizeBytes']) ?? 0,
        lyricPath: _string(json['lyricPath']),
        coverPath: _string(json['coverPath']),
        publicUri: _string(json['publicUri']),
        imported: json['imported'] == true,
        downloadedAt: _int(json['downloadedAt']) ?? 0,
      );
    } catch (_) {
      return null;
    }
  }

  static String? _string(Object? value) => value is String ? value : null;

  static int? _int(Object? value) =>
      value is int ? value : (value is num ? value.toInt() : null);
}

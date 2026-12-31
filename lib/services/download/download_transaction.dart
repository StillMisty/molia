/// 下载事务：音频单任务的暂存、提交清单、幂等改名、回滚与崩溃恢复。
///
/// 为什么独立成模块：多产物提交的正确性取决于统一的状态机——所有产物先写
/// 同目录 `.part` 暂存（标签嵌入也发生在暂存音频上），构建最终记录并写清单
/// journal 是提交点；之后即使取消也完成 rename/落库，失败则回滚或在无法回滚
/// 时保留 marker 交给启动恢复。runner 只负责取链 / 取字节 / 解析分项与调用事务。
library;

import 'dart:typed_data';

import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;

import '../../data/downloads/audio_tag_writer.dart';
import '../../data/downloads/download_storage.dart';
import '../../domain/models/download.dart';
import '../../domain/models/failure.dart';
import '../../domain/models/track.dart';
import 'download_file_layout.dart';
import 'download_journal.dart';
import 'download_public_publisher.dart';
import 'download_record_assembler.dart';
import 'download_record_store.dart';
import 'download_task_artifacts.dart';

/// 用户取消（提交点前）统一失败。
const SourceFailure downloadCancelledFailure = SourceFailure(
  kind: FailureKind.cancelled,
  message: '下载已取消',
  l10nKey: 'downloadCancelled',
);

/// 事务输入：单任务已解析好的元数据、最终路径与标签开关。
class DownloadTransactionInput {
  const DownloadTransactionInput({
    required this.track,
    required this.quality,
    required this.root,
    required this.base,
    required this.filePath,
    required this.embedTags,
  });

  final Track track;
  final String quality;
  final String root;

  /// 音频基名：歌词 / 封面最终路径由布局模块按它派生。
  final String base;

  /// 最终音频绝对路径（暂存路径由事务按唯一 token 派生）。
  final String filePath;

  final bool embedTags;
}

/// 分项解析结果（歌词 / 封面已解析、尚未写盘）。
class DownloadResolvedArtifacts {
  const DownloadResolvedArtifacts({this.lyrics, this.cover});

  final DownloadLyrics? lyrics;
  final DownloadResolvedCover? cover;
}

/// 分项解析回调：在音频字节落暂存后执行，保持原有取词 / 取图时序。
typedef DownloadArtifactResolver = Future<DownloadResolvedArtifacts> Function();

/// 标签写入端口（默认真实写入，测试可注入失败）。
typedef DownloadTagWriter = Future<bool> Function({
  required DownloadStorage storage,
  required String filePath,
  required String containerExtension,
  required String title,
  required String artist,
  required String album,
  String? lyrics,
  Uint8List? coverBytes,
  String coverMimeType,
});

Future<bool> _defaultEmbedTags({
  required DownloadStorage storage,
  required String filePath,
  required String containerExtension,
  required String title,
  required String artist,
  required String album,
  String? lyrics,
  Uint8List? coverBytes,
  String coverMimeType = 'image/jpeg',
}) => embedDownloadTags(
  storage: storage,
  filePath: filePath,
  containerExtension: containerExtension,
  title: title,
  artist: artist,
  album: album,
  lyrics: lyrics,
  coverBytes: coverBytes,
  coverMimeType: coverMimeType,
);

/// 音频下载事务执行器（无状态，可跨任务复用；每次 `run` 生成独立暂存 token）。
class DownloadTransaction {
  DownloadTransaction({
    required this._storage,
    required this._recordStore,
    required this._assembler,
    required this._publicPublisher,
    required this._outputs,
    DownloadTagWriter? embedTags,
  }) : _embedTags = embedTags ?? _defaultEmbedTags;

  final DownloadStorage _storage;
  final DownloadRecordStore _recordStore;
  final DownloadRecordAssembler _assembler;
  final DownloadPublicPublisher _publicPublisher;
  final DownloadOutputRegistry _outputs;
  final DownloadTagWriter _embedTags;
  final Logger _logger = Logger('molia.download_transaction');

  static int _stagingSequence = 0;

  static String _newStagingToken() =>
      '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}-'
      '${++_stagingSequence}';

  /// 执行一次音频事务：暂存全部产物 → 提交清单 → 幂等 rename → 落库 →
  /// 落库后 best-effort 公共发布。
  ///
  /// 清单写入成功即提交点：此前取消 / 失败只清理暂存；此后忽略
  /// [isCancelled] 完成提交。提交段失败时回滚最终文件与暂存并清 marker；
  /// 回滚不完整则保留 marker 与现物，下次启动按清单恢复。
  Future<DownloadedTrack> run({
    required DownloadTransactionInput input,
    required Future<void> Function(String stagedAudioPath) writeAudio,
    required DownloadArtifactResolver resolveArtifacts,
    required bool Function() isCancelled,
  }) async {
    final token = _newStagingToken();
    final stagedAudioPath = DownloadFileLayout.stagingPath(
      input.filePath,
      token,
    );
    final embedTempPath = '$stagedAudioPath$downloadPartSuffix';
    final stagedPaths = <String>[stagedAudioPath, embedTempPath];
    final registered = <String>{};
    var commitStarted = false;

    void registerOutput(String? path) {
      if (path == null || path.isEmpty) return;
      if (registered.add(path)) _outputs.add(path);
    }

    registerOutput(input.filePath);
    registerOutput(stagedAudioPath);

    try {
      _throwIfCancelled(isCancelled);
      await writeAudio(stagedAudioPath);
      _throwIfCancelled(isCancelled);
      final sizeBytes = await _storage.fileSize(stagedAudioPath);
      _throwIfCancelled(isCancelled);

      final artifacts = await resolveArtifacts();
      _throwIfCancelled(isCancelled);
      final lyrics = artifacts.lyrics;
      final cover = artifacts.cover;

      String? finalLyricPath;
      String? stagedLyricPath;
      String? finalTranslationPath;
      String? stagedTranslationPath;
      String? staleTranslationFrom;
      String? staleTranslationTrash;
      if (lyrics != null) {
        final lyricFinal = DownloadFileLayout.lyricsPath(
          input.root,
          input.base,
        );
        final translationFinal = translationLyricPathOf(lyricFinal);
        registerOutput(lyricFinal);
        registerOutput(translationFinal);
        final lyricStage = DownloadFileLayout.stagingPath(lyricFinal, token);
        registerOutput(lyricStage);
        stagedPaths.add(lyricStage);
        final translation = lyrics.translation;
        final hasTranslation =
            translation != null && translation.trim().isNotEmpty;
        final translationStage = hasTranslation && translationFinal != null
            ? DownloadFileLayout.stagingPath(translationFinal, token)
            : null;
        if (translationStage != null) {
          registerOutput(translationStage);
          stagedPaths.add(translationStage);
        }
        try {
          await _storage.writeString(lyricStage, lyrics.lyric);
          if (translationStage != null) {
            await _storage.writeString(translationStage, translation!);
          }
          finalLyricPath = lyricFinal;
          stagedLyricPath = lyricStage;
          finalTranslationPath = translationStage == null
              ? null
              : translationFinal;
          stagedTranslationPath = translationStage;
          // 新歌词没有翻译：旧翻译边车必须在提交段移除，并随回滚恢复。
          if (!hasTranslation && translationFinal != null) {
            if (await _storage.fileExists(translationFinal)) {
              staleTranslationFrom = translationFinal;
              staleTranslationTrash = DownloadFileLayout.stagingPath(
                translationFinal,
                token,
              );
              registerOutput(staleTranslationTrash);
            }
          }
        } catch (e) {
          _logger.warning('下载歌词失败: $e');
          await _storage.deleteQuietly(lyricStage);
          if (translationStage != null) {
            await _storage.deleteQuietly(translationStage);
          }
        }
      }

      String? finalCoverPath;
      String? stagedCoverPath;
      if (cover != null) {
        final coverFinal = DownloadFileLayout.coverPath(
          input.root,
          input.base,
          cover.url ?? '',
          mimeType: cover.mimeType,
        );
        registerOutput(coverFinal);
        final coverStage = DownloadFileLayout.stagingPath(coverFinal, token);
        registerOutput(coverStage);
        stagedPaths.add(coverStage);
        try {
          await _storage.writeBytes(coverStage, cover.bytes);
          finalCoverPath = coverFinal;
          stagedCoverPath = coverStage;
        } catch (e) {
          _logger.warning('下载封面失败: $e');
          await _storage.deleteQuietly(coverStage);
        }
      }

      _throwIfCancelled(isCancelled);
      if (input.embedTags) {
        try {
          await _embedTags(
            storage: _storage,
            filePath: stagedAudioPath,
            containerExtension: p.extension(input.filePath),
            title: input.track.title,
            artist: input.track.artistLabel,
            album: input.track.album ?? '',
            lyrics: lyrics?.lyric,
            coverBytes: cover?.bytes,
            coverMimeType: cover?.mimeType ?? 'image/jpeg',
          );
        } catch (e) {
          _logger.warning('音频标签写入失败（保留 sidecar）: $e');
        }
        await _storage.deleteQuietly(embedTempPath);
      }
      _throwIfCancelled(isCancelled);

      final previous = _recordStore.records.recordFor(
        input.track.id.sourceKey,
        input.track.id.id,
      );
      final record = _assembler.forAudioDownload(
        track: input.track,
        quality: input.quality,
        filePath: input.filePath,
        sizeBytes: sizeBytes,
        lyricPath: finalLyricPath,
        coverPath: finalCoverPath,
        previous: previous,
      );
      final renames = <DownloadJournalRename>[
        DownloadJournalRename(from: stagedAudioPath, to: input.filePath),
        if (stagedLyricPath != null && finalLyricPath != null)
          DownloadJournalRename(from: stagedLyricPath, to: finalLyricPath),
        if (stagedTranslationPath != null && finalTranslationPath != null)
          DownloadJournalRename(
            from: stagedTranslationPath,
            to: finalTranslationPath,
          ),
        if (staleTranslationFrom != null && staleTranslationTrash != null)
          DownloadJournalRename(
            from: staleTranslationFrom,
            to: staleTranslationTrash,
          ),
        if (stagedCoverPath != null && finalCoverPath != null)
          DownloadJournalRename(from: stagedCoverPath, to: finalCoverPath),
      ];

      _throwIfCancelled(isCancelled);
      final marked = await _recordStore.markPendingManifest(record, renames);
      if (!marked) {
        throw const SourceFailure(
          kind: FailureKind.unknown,
          message: '无法写入下载记录，请重试',
          l10nKey: 'downloadFailed',
        );
      }
      commitStarted = true;

      final applied = <DownloadJournalRename>[];
      try {
        for (final rename in renames) {
          if (await _applyRename(rename)) applied.add(rename);
        }
        await _recordStore.save(record, clearJournal: true);
      } catch (e) {
        await _rollbackCommit(record.key, applied, stagedPaths);
        rethrow;
      }
      if (staleTranslationTrash != null) {
        await _storage.deleteQuietly(staleTranslationTrash);
      }

      return await _publishAfterCommit(record);
    } catch (e) {
      if (!commitStarted) {
        await _cleanupPaths(stagedPaths);
      }
      rethrow;
    } finally {
      _outputs.removeAll(registered);
    }
  }

  void _throwIfCancelled(bool Function() isCancelled) {
    if (isCancelled()) throw downloadCancelledFailure;
  }

  /// 返回是否实际执行了 rename（源缺失且目标已存在视为幂等完成）。
  Future<bool> _applyRename(DownloadJournalRename rename) async {
    final outcome = await _moveReplacing(_storage, rename.from, rename.to);
    if (outcome == _MoveOutcome.missing) {
      throw StateError('下载提交缺少暂存文件: ${rename.from}');
    }
    return outcome == _MoveOutcome.moved;
  }

  /// 提交段失败：只回滚本次实际 rename 的配对（未执行到的旧目标保持原样），
  /// 清理暂存与 marker；回滚失败则保留 marker 与现物供启动恢复。
  Future<void> _rollbackCommit(
    String key,
    List<DownloadJournalRename> applied,
    List<String> stagedPaths,
  ) async {
    var clean = true;
    for (final rename in applied.reversed) {
      try {
        final outcome = await _moveReplacing(_storage, rename.to, rename.from);
        if (outcome == _MoveOutcome.missing) continue;
      } catch (e) {
        clean = false;
        _logger.warning('下载提交回滚失败，保留清单供下次启动恢复: $e');
        break;
      }
    }
    if (!clean) return;
    await _cleanupPaths(stagedPaths);
    await _recordStore.removePendingByKey(key);
  }

  Future<void> _cleanupPaths(Iterable<String> paths) async {
    for (final path in paths) {
      await _storage.deleteQuietly(path);
    }
  }

  /// 落库后 best-effort 发布公共副本；成功才经记录存储更新 `publicUri`。
  /// 发布失败 / 取消不影响已落库的完整下载记录；崩溃窗口由补发布回收。
  Future<DownloadedTrack> _publishAfterCommit(DownloadedTrack record) async {
    final filePath = record.filePath;
    if (filePath == null || filePath.isEmpty) return record;
    final publicUri = await _publicPublisher.publish(
      filePath,
      p.basename(filePath),
    );
    if (publicUri == null || publicUri.isEmpty) return record;
    try {
      final updated = _assembler.republished(record, publicUri);
      await _recordStore.save(updated);
      return updated;
    } catch (e) {
      _logger.warning('公共目录发布后更新记录失败: $e');
      return record;
    }
  }
}

/// 启动恢复：按提交清单补完未完成 rename 后落库；兼容旧平铺记录 marker。
class DownloadTransactionRecovery {
  DownloadTransactionRecovery({
    required this._storage,
    required this._recordStore,
    required this._assembler,
  });

  final DownloadStorage _storage;
  final DownloadRecordStore _recordStore;
  final DownloadRecordAssembler _assembler;
  final Logger _logger = Logger('molia.download_transaction');

  /// 恢复全部待恢复 marker，返回成功补库的记录数。
  Future<int> recoverPending() async {
    final entries = await _recordStore.pending();
    var recovered = 0;
    for (final entry in entries) {
      final record = entry.record;
      try {
        final existing = _recordStore.records.recordFor(
          record.originSourceKey,
          record.originSongId,
        );
        // 只有已有音频才说明落库成功；分项记录（仅歌词 / 封面）仍需恢复音频。
        if (existing != null && existing.hasAudio) {
          await _recordStore.removePending(entry.markerPath);
          continue;
        }
        if (entry.isManifest) {
          if (await _recoverManifest(entry)) recovered++;
          continue;
        }
        final path = record.filePath;
        if (path == null || path.isEmpty || !await _storage.fileExists(path)) {
          await _recordStore.removePending(entry.markerPath);
          continue;
        }
        await _recordStore.save(record, clearJournal: true);
        recovered++;
      } catch (e) {
        // 保留 marker：下次启动再试；不能因为一条坏记录阻断整个初始化。
        _logger.warning('下载恢复失败（${record.key}）: $e');
      }
    }
    return recovered;
  }

  Future<bool> _recoverManifest(DownloadJournalEntry entry) async {
    final record = entry.record;
    final audioPath = record.filePath;
    final missingSidecars = <String>{};
    for (final pair in entry.renames) {
      final isAudioPair =
          audioPath != null && audioPath.isNotEmpty && pair.to == audioPath;
      try {
        final outcome = await _moveReplacing(_storage, pair.from, pair.to);
        if (outcome != _MoveOutcome.missing) continue;
        if (isAudioPair) {
          await _cleanupUnrecoverable(entry);
          return false;
        }
        missingSidecars.add(pair.to);
      } catch (e) {
        _logger.warning('下载恢复 rename 失败（${record.key}）: $e');
        if (isAudioPair) {
          if (!await _storage.fileExists(pair.to)) {
            await _cleanupUnrecoverable(entry);
            return false;
          }
          continue;
        }
        missingSidecars.add(pair.to);
      }
    }
    if (audioPath == null ||
        audioPath.isEmpty ||
        !await _storage.fileExists(audioPath)) {
      await _cleanupUnrecoverable(entry);
      return false;
    }
    var recoveredRecord = record;
    final lyricMissing =
        record.lyricPath != null && missingSidecars.contains(record.lyricPath);
    final coverMissing =
        record.coverPath != null && missingSidecars.contains(record.coverPath);
    if (lyricMissing || coverMissing) {
      // 翻译边车由 lyricPath 派生、不是独立字段；缺失时读取侧
      // readDownloadedLyrics 把翻译当可选文本安全降级，不影响主歌词落库。
      recoveredRecord = _assembler.withSidecars(
        record,
        lyricPath: lyricMissing ? null : record.lyricPath,
        coverPath: coverMissing ? null : record.coverPath,
      );
    }
    await _recordStore.save(recoveredRecord, clearJournal: true);
    return true;
  }

  /// 音频目标缺失且无法补完：清理 marker 与清单涉及的全部残留文件，
  /// 不产生无音频的记录。
  Future<void> _cleanupUnrecoverable(DownloadJournalEntry entry) async {
    for (final pair in entry.renames) {
      await _storage.deleteQuietly(pair.from);
      await _storage.deleteQuietly(pair.to);
    }
    await _recordStore.removePending(entry.markerPath);
  }
}

enum _MoveOutcome { moved, alreadyPresent, missing }

/// 幂等、覆盖安全的移动（提交 / 恢复 / 回滚共用）：源存在时若目标已存在
/// 先删目标再 rename（兼容不覆盖已有文件的平台，保持新提交覆盖旧 sidecar）；
/// 源不存在时目标存在为已完成；两者都不存在按缺失处理。
Future<_MoveOutcome> _moveReplacing(
  DownloadStorage storage,
  String from,
  String to,
) async {
  if (await storage.fileExists(from)) {
    if (await storage.fileExists(to)) {
      await storage.deleteQuietly(to);
    }
    await storage.rename(from, to);
    return _MoveOutcome.moved;
  }
  if (await storage.fileExists(to)) return _MoveOutcome.alreadyPresent;
  return _MoveOutcome.missing;
}

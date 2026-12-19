/// 启动时恢复持久化下载任务意图：全部读回为待用户恢复的暂停任务。
///
/// 只构建任务对象，不启动 worker、不触网；记录未就绪或行损坏 / 已失效时跳过。
library;

import 'package:logging/logging.dart';

import '../../domain/models/download.dart' show kLocalSourceKey;
import '../../domain/models/download_task_intent.dart';
import '../../domain/models/track.dart';
import '../../domain/ports/download_task_store.dart';
import 'download_queue.dart';
import 'download_records.dart';

class DownloadTaskRestore {
  DownloadTaskRestore({required this._store, Logger? logger})
    : _logger = logger ?? Logger('molia.download_task_restore');

  final DownloadTaskStore _store;
  final Logger _logger;

  /// 读回并转换为暂停任务；任何读 / 解析失败只记日志，返回可恢复的行。
  ///
  /// [recordsReady] 为 false（下载记录尚未成功加载）时恢复整体跳过，避免
  /// 把已下载曲目重新呈现成未完成任务。
  Future<List<DownloadTask>> load({
    required DownloadRecords records,
    required bool recordsReady,
  }) async {
    if (!recordsReady) return const [];
    final List<DownloadTaskIntent> intents;
    try {
      intents = await _store.loadAll();
    } catch (e) {
      _logger.warning('读取下载任务失败（跳过恢复）: $e');
      return const [];
    }
    final tasks = <DownloadTask>[];
    final seen = <String>{};
    for (final intent in intents) {
      try {
        final task = _restoreOne(intent, records);
        if (task == null) {
          await _discard(intent.key);
          continue;
        }
        if (!seen.add(task.key)) continue;
        tasks.add(task);
      } catch (e) {
        _logger.warning('跳过损坏的下载任务 ${intent.key}: $e');
        await _discard(intent.key);
      }
    }
    return tasks;
  }

  DownloadTask? _restoreOne(
    DownloadTaskIntent intent,
    DownloadRecords records,
  ) {
    if (intent.key.isEmpty) return null;
    final kind = switch (intent.kind) {
      DownloadTaskIntentKind.audio => DownloadTaskKind.audio,
      DownloadTaskIntentKind.lyrics => DownloadTaskKind.lyrics,
      DownloadTaskIntentKind.cover => DownloadTaskKind.cover,
    };
    if (intent.key != DownloadTask.keyFor(intent.track, kind)) return null;
    final track = intent.track;
    if (track.id.sourceKey == kLocalSourceKey ||
        track.origin == TrackOrigin.localFile) {
      return null;
    }
    final record = records.recordForTrack(track);
    switch (kind) {
      case DownloadTaskKind.audio:
        if (record?.hasAudio ?? false) return null;
      case DownloadTaskKind.lyrics:
        if (record?.hasLyrics ?? false) return null;
      case DownloadTaskKind.cover:
        if (record?.hasCover ?? false) return null;
    }
    return DownloadTask(
      key: intent.key,
      track: track,
      kind: kind,
      quality: intent.quality,
      includeLyrics: intent.includeLyrics,
      includeCover: intent.includeCover,
    );
  }

  Future<void> _discard(String key) async {
    if (key.isEmpty) return;
    try {
      await _store.remove(key);
    } catch (e) {
      _logger.warning('清理失效下载任务失败（忽略）: $key: $e');
    }
  }
}

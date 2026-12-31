/// 本地曲目标题写入的唯一数据库入口（一个事务更新所有引用面）。
///
/// 统计 `play_tracks` 是**历史快照**，按产品语义不更新；封面 / raw / 歌手 /
/// 专辑 / 歌词也不动。列表 / 历史行经 [LibraryWriteEngine.updateLocalTitle]
/// 走下发号 → 写行 → 增量日志 → 清墓碑的同一仪式；会话 JSON 只改匹配曲目
/// 的 `title` 并推进 `savedAt`（payload 内容时间与游标同步），队列顺序、
/// 下标、进度、模式保持不变。
library;

import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:logging/logging.dart';

import '../domain/models/download.dart' show kLocalSourceKey;
import 'library_write_engine.dart';
import 'molia_database.dart';

class LocalTitleStore {
  /// 资料库写入网关必须显式传入 [writeEngine]，或在构造后经
  /// [bindWriteEngine] 绑定（生产组合根由 `LibraryRepository` 统一绑定）；
  /// 未绑定就写入会直接 fail-fast，绝不静默降级到独立 `deviceId` 的写入。
  LocalTitleStore({
    MoliaDatabase Function()? database,
    int Function()? clock,
    LibraryWriteEngine? writeEngine,
  }) : _database = database ?? (() => MoliaDatabase.instance),
       _clock = clock ?? (() => DateTime.now().millisecondsSinceEpoch) {
    _writeEngine = writeEngine;
  }

  final MoliaDatabase Function() _database;
  final int Function() _clock;
  final Logger _logger = Logger('molia.local_title_store');
  LibraryWriteEngine? _writeEngine;

  /// 绑定资料库写入网关：与资料库共用同一发号器、增量日志与变更广播。
  void bindWriteEngine(LibraryWriteEngine engine) {
    _writeEngine = engine;
  }

  /// 在**一个事务**里更新下载记录 / 列表曲目 / 历史 / 会话；[songId] 是
  /// 本地领域 id（导入 `localKey`，下载副本原音源键）。
  Future<void> applyLocalTitle({
    required String songId,
    required String downloadSourceKey,
    required String downloadSongId,
    required String title,
  }) async {
    final writeEngine = _writeEngine;
    if (writeEngine == null) {
      throw StateError('LocalTitleStore 未绑定 LibraryWriteEngine');
    }
    final db = _database();
    await writeEngine.ensureReady();
    late LocalTitleUpdateResult titleChanges;
    await db.transaction(() async {
      await db.customUpdate(
        'UPDATE downloads SET title = ? '
        'WHERE originSourceKey = ? AND originSongId = ?',
        variables: [
          Variable<String>(title),
          Variable<String>(downloadSourceKey),
          Variable<String>(downloadSongId),
        ],
      );
      titleChanges = await writeEngine.updateLocalTitle(
        db,
        songId: songId,
        title: title,
      );
      await _updateSessionTitle(db, songId: songId, title: title);
    });
    writeEngine.notifyLocalTitleChanged(titleChanges);
  }

  Future<void> _updateSessionTitle(
    MoliaDatabase db, {
    required String songId,
    required String title,
  }) async {
    final row =
        await (db.select(db.playbackSessionPayloads)
              ..where((t) => t.id.equals(1))
              ..limit(1))
            .getSingleOrNull();
    if (row == null || row.json.isEmpty) return;
    Map<String, dynamic> session;
    try {
      final decoded = jsonDecode(row.json);
      if (decoded is! Map) return;
      session = decoded.cast<String, dynamic>();
    } catch (e) {
      // 损坏会话保持原样（冷启动按无会话处理），不能阻断标题更新。
      _logger.warning('播放会话 JSON 无法解析，跳过标题更新：$e');
      return;
    }
    final tracks = session['tracks'];
    if (tracks is! List) return;
    var changed = false;
    final next = <Object?>[];
    for (final track in tracks) {
      if (track is! Map) {
        next.add(track);
        continue;
      }
      final map = track.map((key, value) => MapEntry(key.toString(), value));
      if (map['sourceKey'] == kLocalSourceKey &&
          map['id'] == songId &&
          map['title'] != title) {
        map['title'] = title;
        changed = true;
      }
      next.add(map);
    }
    if (!changed) return;
    // 会话内容变化推进内容时间 savedAt（与 payload.updatedAt / cursor 同步），
    // 标题修改才能被会话同步识别为一次本地保存。
    final oldSavedAt = (session['savedAt'] as num?)?.toInt() ?? 0;
    final now = _clock();
    final newSavedAt = now > oldSavedAt ? now : oldSavedAt + 1;
    session['tracks'] = next;
    session['savedAt'] = newSavedAt;
    await (db.update(
      db.playbackSessionPayloads,
    )..where((t) => t.id.equals(1))).write(
      PlaybackSessionPayloadsCompanion(
        json: Value(jsonEncode(session)),
        updatedAt: Value(newSavedAt),
      ),
    );
    await (db.update(db.playbackSessionCursors)..where((t) => t.id.equals(1)))
        .write(PlaybackSessionCursorsCompanion(savedAt: Value(newSavedAt)));
  }
}

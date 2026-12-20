/// 播放会话的 SQLite 仓库：主库两张单行表（payload / cursor），不建独立库。
///
/// 为什么拆两表：payload 是整份队列 JSON（含每首曲目的音源 payload，大队列
/// MB 级），游标只是下标 / 进度 / 时间。动作只改游标时绝不能重写 payload 行
/// ——那等于把 SharedPreferences 整文件重写放大搬进数据库。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:drift/drift.dart';
import 'package:logging/logging.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite3;

import '../domain/ports/playback_session_sync.dart';
import 'molia_database.dart';

/// 会话单行表固定主键。
const int playbackSessionRowId = 1;

/// 启动预取的会话快照（短命 isolate 读取，主 isolate 不做同步 SQLite I/O）。
Future<List<Object?>>? _startupRawPrefetch;

/// 在启动最早期调用：后台预取播放会话（Android 生产）与首帧前的偏好 / 栈
/// 装配并行，不阻塞 UI isolate；未建库或无需快读时很快返回。
void startPlaybackSessionStartupPrefetch() {
  _startupRawPrefetch ??= _loadStartupRawSnapshot();
}

Future<List<Object?>> _loadStartupRawSnapshot() async {
  if (!Platform.isAndroid) {
    return const <Object?>[false, null, 0, null, null, 0];
  }
  try {
    final file = await MoliaDatabase.databaseFile();
    if (!await file.exists()) {
      return const <Object?>[true, null, 0, null, null, 0];
    }
    final path = file.path;
    return await Isolate.run(() => _readStartupRawFile(path));
  } catch (_) {
    return const <Object?>[false, null, 0, null, null, 0];
  }
}

/// 在短命 isolate 中直接打开主库文件读取会话两表；不触发 Drift 连接 /
/// schema 迁移。返回 `[handled, payloadJson, updatedAt, cursorIndex,
/// positionMs, savedAt]`。
List<Object?> _readStartupRawFile(String path) {
  sqlite3.Database? connection;
  try {
    connection = sqlite3.sqlite3.open(path, mode: sqlite3.OpenMode.readWrite);
    connection.execute('PRAGMA busy_timeout = 5000');
    final payloadRows = connection.select(
      'SELECT json, updatedAt FROM playback_session_payloads '
      'WHERE id = ? LIMIT 1',
      [playbackSessionRowId],
    );
    if (payloadRows.isEmpty) {
      return const <Object?>[true, null, 0, null, null, 0];
    }
    final payloadRow = payloadRows.first;
    final json = payloadRow['json'];
    final updatedAt = (payloadRow['updatedAt'] as num?)?.toInt() ?? 0;
    if (json is! String || json.isEmpty) {
      return <Object?>[true, null, updatedAt, null, null, 0];
    }
    final cursorRows = connection.select(
      'SELECT cursorIndex, positionMs, savedAt FROM playback_session_cursors '
      'WHERE id = ? LIMIT 1',
      [playbackSessionRowId],
    );
    if (cursorRows.isEmpty) {
      return <Object?>[true, json, updatedAt, null, null, 0];
    }
    final cursor = cursorRows.first;
    return <Object?>[
      true,
      json,
      updatedAt,
      (cursor['cursorIndex'] as num?)?.toInt() ?? 0,
      (cursor['positionMs'] as num?)?.toInt() ?? 0,
      (cursor['savedAt'] as num?)?.toInt() ?? 0,
    ];
  } on sqlite3.SqliteException {
    // 旧 schema（没有会话表）等：回退 Drift 正常打开 / 迁移路径。
    return const <Object?>[false, null, 0, null, null, 0];
  } catch (_) {
    return const <Object?>[false, null, 0, null, null, 0];
  } finally {
    connection?.close();
  }
}

/// 解析启动快读快照（`[handled, payloadJson, updatedAt, cursorIndex,
/// positionMs, savedAt]`）并合并 cursor；`handled = false` 让调用方回退
/// Drift 正常开库 / 迁移路径。纯函数不触平台通道，便于单测覆盖合并规则。
({bool handled, Map<String, dynamic>? raw}) mergeStartupSessionSnapshot(
  List<Object?> snapshot, {
  void Function(String message)? onCorruptPayload,
}) {
  if (snapshot.isEmpty || snapshot[0] != true) {
    return (handled: false, raw: null);
  }
  final jsonText = snapshot[1];
  if (jsonText is! String || jsonText.isEmpty) {
    return (handled: true, raw: null);
  }
  final Object? decoded;
  try {
    decoded = jsonDecode(jsonText);
  } catch (e) {
    onCorruptPayload?.call('播放会话 payload 损坏，按无会话处理：$e');
    return (handled: true, raw: null);
  }
  if (decoded is! Map) return (handled: true, raw: null);
  final map = decoded.cast<String, dynamic>();
  final cursorIndex = snapshot[3] as num?;
  if (cursorIndex != null) {
    final updatedAt = (snapshot[2] as num?)?.toInt() ?? 0;
    final contentSavedAt =
        (map[kPlaybackSessionSavedAtKey] as num?)?.toInt() ?? updatedAt;
    final savedAt = (snapshot[5] as num?)?.toInt() ?? 0;
    if (savedAt >= contentSavedAt) {
      map['index'] = cursorIndex.toInt();
      map['positionMs'] = (snapshot[4] as num?)?.toInt() ?? 0;
      map[kPlaybackSessionSavedAtKey] = savedAt;
    }
  }
  return (handled: true, raw: map);
}

/// 播放会话原始读写（`PlaybackSessionStore` 的唯一持久化后端）。
///
/// 注入 [MoliaDatabase Function()]：生产用 `MoliaDatabase.instance`，测试用
/// 内存库；数据库在首次查询时才真正打开。
class PlaybackSessionRepository {
  PlaybackSessionRepository({MoliaDatabase Function()? database})
    : _database = database ?? (() => MoliaDatabase.instance),
      _fastStartupReadAllowed = database == null;

  final MoliaDatabase Function() _database;

  /// 生产（未注入内存 / 假库）才允许启动快读，避免测试触碰真实文件。
  final bool _fastStartupReadAllowed;

  final Logger _logger = Logger('molia.playback_session_repository');

  MoliaDatabase get _db => _database();

  /// 首帧前的启动快读：直接查询会话两表（后台预取，不在主 isolate 做同步
  /// SQLite I/O，也不经过 Drift 后台连接 / 迁移握手）。返回 [handled] = false
  /// 表示旧 schema、锁冲突等无法快读，调用方回退正常 Drift 连接。
  ({bool handled, Map<String, dynamic>? raw}) _unhandledStartup() =>
      (handled: false, raw: null);

  Future<({bool handled, Map<String, dynamic>? raw})> loadStartupRaw() async {
    if (!_fastStartupReadAllowed || !Platform.isAndroid) {
      return _unhandledStartup();
    }
    final snapshot = await (_startupRawPrefetch ??= _loadStartupRawSnapshot());
    return mergeStartupSessionSnapshot(
      snapshot,
      onCorruptPayload: (message) => _logger.warning(message),
    );
  }

  /// 读取 payload + cursor 合并后的原始 JSON；没有 payload 返回 null。
  ///
  /// 游标 `savedAt` 不早于 payload 内容时间才覆盖下标 / 进度 / savedAt：
  /// 远端或数据注入整份改写 payload 后，旧游标不属于这份队列，必须忽略。
  Future<Map<String, dynamic>?> loadRaw() {
    // payload / cursor 必须读同一快照：写者可能正好在两次 select 之间提交
    // 「新 payload + 新 cursor」，分开读会把旧游标套到新队列上。
    return _db.transaction(() async {
      final payloadRow = await (_db.select(
        _db.playbackSessionPayloads,
      )..where((row) => row.id.equals(playbackSessionRowId))).getSingleOrNull();
      if (payloadRow == null || payloadRow.json.isEmpty) return null;

      final Object? decoded;
      try {
        decoded = jsonDecode(payloadRow.json);
      } catch (e) {
        _logger.warning('播放会话 payload 损坏，按无会话处理：$e');
        return null;
      }
      if (decoded is! Map) return null;
      final map = decoded.cast<String, dynamic>();

      final cursor = await (_db.select(
        _db.playbackSessionCursors,
      )..where((row) => row.id.equals(playbackSessionRowId))).getSingleOrNull();
      if (cursor == null) return map;
      final contentSavedAt =
          (map[kPlaybackSessionSavedAtKey] as num?)?.toInt() ??
          payloadRow.updatedAt;
      if (cursor.savedAt < contentSavedAt) return map;
      map['index'] = cursor.cursorIndex;
      map['positionMs'] = cursor.positionMs;
      map[kPlaybackSessionSavedAtKey] = cursor.savedAt;
      return map;
    });
  }

  /// 写整份 payload（单行 upsert）；队列 / 模式 / 上下文变化时才调用。
  Future<void> savePayload(
    Map<String, dynamic> payload, {
    required int savedAt,
  }) async {
    await _db
        .into(_db.playbackSessionPayloads)
        .insert(
          PlaybackSessionPayloadsCompanion.insert(
            id: const Value(playbackSessionRowId),
            json: jsonEncode(payload),
            updatedAt: savedAt,
          ),
          mode: InsertMode.insertOrReplace,
        );
  }

  /// 只写游标：不触碰 payload 行（动作路径的低成本写）。
  Future<void> saveCursor({
    required int index,
    required int positionMs,
    required int savedAt,
  }) async {
    await _db
        .into(_db.playbackSessionCursors)
        .insert(
          PlaybackSessionCursorsCompanion.insert(
            id: const Value(playbackSessionRowId),
            cursorIndex: index,
            positionMs: positionMs,
            savedAt: savedAt,
          ),
          mode: InsertMode.insertOrReplace,
        );
  }

  /// payload + cursor 同一事务（队列变化 / 远端整份应用）。
  Future<void> saveAll({
    required Map<String, dynamic> payload,
    required int savedAt,
    required int index,
    required int positionMs,
  }) async {
    await _db.transaction(() async {
      await savePayload(payload, savedAt: savedAt);
      await saveCursor(index: index, positionMs: positionMs, savedAt: savedAt);
    });
  }

  /// 只更新已有游标的进度；没有游标时为空操作（不凭空造一条无下标记录）。
  Future<void> updatePosition(int positionMs) async {
    await (_db.update(_db.playbackSessionCursors)
          ..where((row) => row.id.equals(playbackSessionRowId)))
        .write(PlaybackSessionCursorsCompanion(positionMs: Value(positionMs)));
  }

  /// 删除两行（幂等）。
  Future<void> clear() async {
    await _db.transaction(() async {
      await _db.delete(_db.playbackSessionPayloads).go();
      await _db.delete(_db.playbackSessionCursors).go();
    });
  }
}

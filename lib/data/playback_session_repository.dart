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

import 'molia_database.dart';
import 'playback_session_codec.dart';
import 'settings/device_settings.dart';
import 'settings/device_settings_keys.dart';

/// 会话单行表固定主键。
const int playbackSessionRowId = 1;

/// 只用设备本地提示键跳过「明确没有会话」时的 SQLite 路径：`false` 表示
/// 上次确认无 payload；`true` 表示可能有（读取仍以库内数据为准）；缺失
/// （旧安装 / 首次启动）走正常库读取并在读完后回写。写 payload 前先把标记
/// 置 true 并等待落盘，因此不会出现「库里已有会话、标记仍为 false」被跳过。
Future<void> _rememberSessionPresentHint(
  DeviceSettings settings,
  bool present,
) async {
  // 失败时保持原值：false 才能跳过读取，写入失败时不会产生假阴性。
  await settings.writeChecked(kPlaybackSessionPresentKey, present);
}

/// 启动预取的会话快照。
///
/// 非 Windows 平台在短命 isolate 里读取 + 解码（主 isolate 不做同步 SQLite /
/// 整份 JSON 解析）；Windows 的 `Isolate.run` 冷启动代价高于同步读，走同步
/// 快读分支（见 [_loadStartupDecodedSnapshot]）。
Future<DecodedPlaybackSessionSnapshot>? _startupDecodedPrefetch;

/// 是否支持首帧前直接读 SQLite 文件的启动快读。
///
/// 桌面端与 Android 都走同一文件直读路径（Windows 同步、其余短命 isolate），
/// 避免在首帧前触发 Drift 后台连接 / schema 迁移握手；iOS 也适用（与 Android
/// 同一类文件库）。
bool get supportsPlaybackSessionStartupFastRead =>
    Platform.isAndroid ||
    Platform.isIOS ||
    Platform.isLinux ||
    Platform.isWindows ||
    Platform.isMacOS;

/// 在启动最早期调用：预取播放会话（Android / 桌面生产）与首帧前的偏好 /
/// 栈装配并行；Windows 同步快读会在启动最早期短暂占用 UI isolate（典型会话
/// 实测 ~15ms，远低于 `Isolate.run` 冷启动 ~120ms），其余平台不阻塞 UI isolate。
/// 未建库或无需快读时很快返回。
void startPlaybackSessionStartupPrefetch() {
  _startupDecodedPrefetch ??= _loadStartupDecodedSnapshot();
}

Future<DecodedPlaybackSessionSnapshot> _loadStartupDecodedSnapshot() async {
  if (!supportsPlaybackSessionStartupFastRead) {
    return (handled: false, raw: null, queueHash: null, error: null);
  }
  final settings = DeviceSettings();
  final presentHint = await settings.readIfPresent(kPlaybackSessionPresentKey);
  if (presentHint == false) {
    return (handled: true, raw: null, queueHash: null, error: null);
  }
  try {
    final file = await MoliaDatabase.databaseFile();
    // 存在性是单个 stat：同步判断比 async exists 少一轮事件循环 / IO 线程
    // 往返（实测启动等待 6ms → <1ms），把短命 isolate 尽早发出去。
    if (!file.existsSync()) {
      if (presentHint != false) {
        await _rememberSessionPresentHint(settings, false);
      }
      return (handled: true, raw: null, queueHash: null, error: null);
    }
    final path = file.path;
    final DecodedPlaybackSessionSnapshot snapshot;
    if (Platform.isWindows) {
      // Windows 上 Isolate.run 冷启动实测 ~120ms，同步读库 + 解码典型会话
      // ~15ms；启动最早期的 UI isolate 还没有提交帧，同步读不会卡可见帧。
      snapshot = _readStartupDecodedFile(path);
    } else {
      snapshot = await Isolate.run(() => _readStartupDecodedFile(path));
    }
    if (snapshot.handled) {
      final present = snapshot.raw != null;
      // 提示只在变化时落盘：已有会话的常规启动不再每次都重写偏好文件。
      if (presentHint != present) {
        await _rememberSessionPresentHint(settings, present);
      }
    }
    return snapshot;
  } catch (_) {
    return (handled: false, raw: null, queueHash: null, error: null);
  }
}

/// 直接打开主库文件读取会话两表并完成整份 JSON 解码 / cursor 合并 / 队列
/// 哈希；不触发 Drift 连接 / schema 迁移。Windows 在 UI isolate 同步调用，
/// 其余平台在短命 isolate 中调用。
DecodedPlaybackSessionSnapshot _readStartupDecodedFile(String path) {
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
      return (handled: true, raw: null, queueHash: null, error: null);
    }
    final payloadRow = payloadRows.first;
    final json = payloadRow['json'];
    final updatedAt = (payloadRow['updatedAt'] as num?)?.toInt() ?? 0;
    if (json is! String || json.isEmpty) {
      return (handled: true, raw: null, queueHash: null, error: null);
    }
    final cursorRows = connection.select(
      'SELECT cursorIndex, positionMs, savedAt FROM playback_session_cursors '
      'WHERE id = ? LIMIT 1',
      [playbackSessionRowId],
    );
    final cursor = cursorRows.isEmpty ? null : cursorRows.first;
    return decodePlaybackSessionSnapshot([
      true,
      json,
      updatedAt,
      cursor == null ? null : (cursor['cursorIndex'] as num?)?.toInt(),
      cursor == null ? null : (cursor['positionMs'] as num?)?.toInt(),
      cursor == null ? 0 : (cursor['savedAt'] as num?)?.toInt() ?? 0,
    ]);
  } on sqlite3.SqliteException {
    // 旧 schema（没有会话表）等：回退 Drift 正常打开 / 迁移路径。
    return (handled: false, raw: null, queueHash: null, error: null);
  } catch (_) {
    return (handled: false, raw: null, queueHash: null, error: null);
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
  final decoded = decodePlaybackSessionSnapshot(snapshot);
  final error = decoded.error;
  if (error != null) onCorruptPayload?.call(error);
  return (handled: decoded.handled, raw: decoded.raw);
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
  final DeviceSettings _deviceSettings = DeviceSettings();

  /// 生产（未注入内存 / 假库）才允许启动快读，避免测试触碰真实文件。
  final bool _fastStartupReadAllowed;

  final Logger _logger = Logger('molia.playback_session_repository');

  MoliaDatabase get _db => _database();

  /// 首帧前的启动快读：直接查询会话两表（后台预取，不在主 isolate 做同步
  /// SQLite I/O，也不经过 Drift 后台连接 / 迁移握手）。返回 [handled] = false
  /// 表示旧 schema、锁冲突等无法快读，调用方回退正常 Drift 连接。
  DecodedPlaybackSessionSnapshot _unhandledStartup() =>
      (handled: false, raw: null, queueHash: null, error: null);

  Future<DecodedPlaybackSessionSnapshot> loadStartupDecoded() async {
    if (!_fastStartupReadAllowed || !supportsPlaybackSessionStartupFastRead) {
      return _unhandledStartup();
    }
    final snapshot = await (_startupDecodedPrefetch ??=
        _loadStartupDecodedSnapshot());
    final error = snapshot.error;
    if (error != null) _logger.warning(error);
    return snapshot;
  }

  Future<({bool handled, Map<String, dynamic>? raw})> loadStartupRaw() async {
    final decoded = await loadStartupDecoded();
    return (handled: decoded.handled, raw: decoded.raw);
  }

  /// 读取 payload + cursor 合并后的原始 JSON 与队列哈希；没有 payload 返回
  /// null。整份 `jsonDecode` / cursor 合并 / 哈希都在后台 isolate 完成。
  Future<({Map<String, dynamic>? raw, String? queueHash})> loadDecoded({
    bool startup = false,
  }) async {
    if (startup) {
      final fast = await loadStartupDecoded();
      if (fast.handled) return (raw: fast.raw, queueHash: fast.queueHash);
    }
    final snapshot = await _readSessionSnapshot();
    if (snapshot == null) return (raw: null, queueHash: null);
    final decoded = await decodePlaybackSessionSnapshotInIsolate(snapshot);
    final error = decoded.error;
    if (error != null) _logger.warning(error);
    return (raw: decoded.raw, queueHash: decoded.queueHash);
  }

  /// payload / cursor 必须读同一快照：写者可能正好在两次 select 之间提交
  /// 「新 payload + 新 cursor」，分开读会把旧游标套到新队列上。
  Future<List<Object?>?> _readSessionSnapshot() {
    return _db.transaction(() async {
      final payloadRow = await (_db.select(
        _db.playbackSessionPayloads,
      )..where((row) => row.id.equals(playbackSessionRowId))).getSingleOrNull();
      if (payloadRow == null || payloadRow.json.isEmpty) return null;
      final cursor = await (_db.select(
        _db.playbackSessionCursors,
      )..where((row) => row.id.equals(playbackSessionRowId))).getSingleOrNull();
      return <Object?>[
        true,
        payloadRow.json,
        payloadRow.updatedAt,
        cursor?.cursorIndex,
        cursor?.positionMs,
        cursor?.savedAt ?? 0,
      ];
    });
  }

  /// 读取 payload + cursor 合并后的原始 JSON；没有 payload 返回 null。
  ///
  /// 游标 `savedAt` 不早于 payload 内容时间才覆盖下标 / 进度 / savedAt：
  /// 远端或数据注入整份改写 payload 后，旧游标不属于这份队列，必须忽略。
  Future<Map<String, dynamic>?> loadRaw() async {
    final decoded = await loadDecoded();
    return decoded.raw;
  }

  /// 写整份 payload（单行 upsert）；队列 / 模式 / 上下文变化时才调用。
  Future<void> savePayload(
    Map<String, dynamic> payload, {
    required int savedAt,
  }) async {
    await savePayloadJson(jsonEncode(payload), savedAt: savedAt);
  }

  /// 写入已编码的 payload JSON（编码在调用方后台 isolate 完成）。
  Future<void> savePayloadJson(String json, {required int savedAt}) async {
    // 先落盘「可能有会话」提示，再写库：提示写入失败则跳过本次保存，保证
    // 下次启动不会因为旧 false 标记而跳过恢复。提示已在 true 时不再写盘。
    if (_fastStartupReadAllowed &&
        !await _deviceSettings.writeChecked(kPlaybackSessionPresentKey, true)) {
      throw StateError('无法写入播放会话状态提示');
    }
    await _db
        .into(_db.playbackSessionPayloads)
        .insert(
          PlaybackSessionPayloadsCompanion.insert(
            id: const Value(playbackSessionRowId),
            json: json,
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

  /// payload JSON 已（或在后台）编码时的事务写入：等待编码完成后再落
  /// payload + cursor；编码失败（null）返回 false 且不写任何行。
  Future<bool> saveAllEncoded({
    required Future<String?> payloadJson,
    required int savedAt,
    required int index,
    required int positionMs,
  }) async {
    final json = await payloadJson;
    if (json == null) return false;
    await _db.transaction(() async {
      await savePayloadJson(json, savedAt: savedAt);
      await saveCursor(index: index, positionMs: positionMs, savedAt: savedAt);
    });
    return true;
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
    // 写 false 失败时保留 true 只会让下次走正常读取（多一次开销），安全。
    if (_fastStartupReadAllowed) {
      await _rememberSessionPresentHint(_deviceSettings, false);
    }
  }
}

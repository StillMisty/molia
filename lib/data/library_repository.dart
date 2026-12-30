/// 本地资料库数据仓库：播放历史 / 用户列表 / 收藏 / `.lxmc` 导入。
///
/// 数据操作走 drift（简单读写用 DSL，JOIN / 聚合 / rowid 语句直接写 SQL），
/// 返回 [PlayHistoryEntry] / [PlaylistInfo] / [PlaylistTrack] 等领域
/// 模型；**不持久化播放直链**（只存元数据 + raw 取链参数），播放时由上层按
/// 需重新取链（对齐 LX Music 的设计）。
///
/// 写路径全部委托 [LibraryWriteEngine]（发号 → 写行 → journal → 墓碑 → 变更
/// 事件，五步仪式只有一个实现）；本类保留读路径与同步面（应用远端记录），
/// 以及两类 seam 的端口实现。
library;

import 'dart:async';

import 'package:drift/drift.dart';

import '../domain/models/device_sync.dart';
import '../domain/models/library.dart';
import '../domain/models/playlist_folders.dart';
import '../domain/ports/library_store.dart';
import '../domain/ports/library_sync_store.dart';
import 'library_write_engine.dart';
import 'lxmc_decoder.dart';
import '../domain/models/library_browse.dart';
import 'molia_database.dart';
import 'sync/sql_chunks.dart';
import 'sync/sync_journal.dart';
import 'sync/sync_stamp.dart';

class LibraryRepository implements LibraryStore, LibrarySyncStore {
  /// [databaseProvider] 仅测试注入（in-memory drift 库）；生产走
  /// [MoliaDatabase.instance]。
  ///
  /// [stamps] 是版本戳唯一发号器（必填：组合根注入同一实例；漏注入会各自
  /// 建号、可能发出重复版本）；[clock] 供内容时间（`createdAt` / `addedAt` /
  /// `playedAt` / 墓碑的真实删除时间）——两者刻意分开（内容时间分离，
  /// 见 ADR-0003 v2 §2）。两者都转发给写入网关：内容时间只由写路径消费。
  ///
  /// [journal] 是增量日志（可选）：本机写入在**同一个 drift 事务**里追加
  /// 日志条目，对端按游标只拉变更；应用远端记录（`syncApply*`）不追加
  /// （远端变更由来源设备广播，本机不做二次转发）。
  ///
  /// [addToTop] 是「加入列表」的位置偏好（设置页注入，缺省追加到末尾）：
  /// 只影响手动加入 / 收藏，表内导入（平台歌单 / 收藏夹、`.lxmc`）固定按原顺序追加。
  LibraryRepository({
    MoliaDatabase Function()? databaseProvider,
    int Function()? clock,
    required SyncStampIssuer stamps,
    SyncJournalRepository? journal,
    bool Function()? addToTop,
    Future<void> Function()? beforeWrite,
  }) : _databaseProvider = databaseProvider ?? (() => MoliaDatabase.instance) {
    _writeEngine = LibraryWriteEngine(
      databaseProvider: _databaseProvider,
      clock: clock,
      stamps: stamps,
      journal: journal,
      addToTop: addToTop,
      beforeWrite: beforeWrite,
    );
  }

  final MoliaDatabase Function() _databaseProvider;

  /// 写入网关：全部写意图（含五步仪式）的唯一实现；本类只做委托。
  late final LibraryWriteEngine _writeEngine;

  /// 播放历史上限（超出删最旧，避免无限增长）。
  static const int historyLimit = kHistoryLimit;

  /// 资料库变更广播（history / playlists / favorites 任一写操作后触发）。
  ///
  /// 事件类型即失效范围（见 [LibraryChange]）；写入调用栈内同步派发。
  @override
  Stream<LibraryChange> get changes => _writeEngine.changes;

  MoliaDatabase get _db => _databaseProvider();

  /// 全库最大同步戳：供 `SyncStampIssuer` 首次初始化（基线 ≥ 全库最大戳）。
  Future<SyncVersion> maxVersion() async {
    final max = await _db.maxSyncVersion();
    return SyncVersion(physical: max.physical, counter: max.counter);
  }

  @override
  Future<void> addHistoryEntry(PlayHistoryEntry entry) =>
      _writeEngine.addHistoryEntry(entry);

  /// 最近播放（playedAt 倒序）。
  @override
  Future<List<PlayHistoryEntry>> listHistory({int limit = historyLimit}) async {
    final db = _db;
    final rows =
        await (db.select(db.playHistory)
              ..orderBy([
                (t) => OrderingTerm.desc(t.playedAt),
                (t) => OrderingTerm.desc(const CustomExpression<int>('rowid')),
              ])
              ..limit(limit))
            .get();
    return [for (final row in rows) _historyFromRow(row)];
  }

  @override
  Future<void> deleteHistoryEntry(String sourceKey, String songId) =>
      _writeEngine.deleteHistoryEntry(sourceKey, songId);

  @override
  Future<int> deleteHistoryEntries(List<TrackKey> keys) =>
      _writeEngine.deleteHistoryEntries(keys);

  @override
  Future<bool> replaceHistoryEntry(
    TrackKey oldKey,
    PlayHistoryEntry replacement,
  ) => _writeEngine.replaceHistoryEntry(oldKey, replacement);

  @override
  Future<int> addHistoryEntries(List<PlayHistoryEntry> entries) =>
      _writeEngine.addHistoryEntries(entries);

  /// 批量把列表曲目加入播放历史：批内时间戳与顺序由写路径负责。
  @override
  Future<int> addHistoryTracks(List<PlaylistTrack> tracks, {int? playedAt}) =>
      _writeEngine.addHistoryTracks(tracks, playedAt: playedAt);

  @override
  Future<void> clearHistory() => _writeEngine.clearHistory();

  @override
  Future<int> createPlaylist(String name) => _writeEngine.createPlaylist(name);

  @override
  Future<PlaylistInfo?> findPlaylistByName(String name) async {
    final db = _db;
    final row =
        await (db.select(db.playlists)
              ..where((t) => t.name.equals(name))
              ..orderBy([(t) => OrderingTerm.asc(t.id)])
              ..limit(1))
            .getSingleOrNull();
    return row == null ? null : _playlistFromRow(row);
  }

  @override
  Future<PlaylistInfo?> playlistById(int id) async {
    final db = _db;
    final row =
        await (db.select(db.playlists)
              ..where((t) => t.id.equals(id))
              ..limit(1))
            .getSingleOrNull();
    return row == null ? null : _playlistFromRow(row);
  }

  /// 全部列表（默认收藏置顶，其余新列表在前），带曲目数。
  @override
  Future<List<PlaylistInfo>> listPlaylists() async {
    final db = _db;
    // 列表 + 曲目数 + 收藏置顶排序是一个整体口径（同一份 SQL 出三者）。
    final rows = await db
        .customSelect(
          '''
      SELECT p.id, p.name, p.createdAt, p.description, p.folder,
             p.coverKey, p.syncId, COUNT(t.id) AS trackCount
      FROM playlists p
      LEFT JOIN playlist_tracks t ON t.playlistId = p.id
      GROUP BY p.id
      ORDER BY CASE WHEN p.name = ? THEN 0 ELSE 1 END, p.createdAt DESC, p.id DESC
    ''',
          variables: [Variable.withString(favoritesPlaylistRowName)],
        )
        .get();
    return [for (final row in rows) _playlistFromData(row.data)];
  }

  @override
  Future<void> renamePlaylist(int id, String name) =>
      _writeEngine.renamePlaylist(id, name);

  @override
  Future<void> updatePlaylistDetails(
    int id, {
    required String name,
    required String description,
    required String folder,
  }) => _writeEngine.updatePlaylistDetails(
    id,
    name: name,
    description: description,
    folder: folder,
  );

  @override
  Future<String> ensurePlaylistSyncId(int id) =>
      _writeEngine.ensurePlaylistSyncIdById(id);

  @override
  Future<void> setPlaylistCoverKey(int id, String? coverKey) =>
      _writeEngine.setPlaylistCoverKey(id, coverKey);

  @override
  Future<int> renamePlaylistFolder(String from, String to) =>
      _writeEngine.renamePlaylistFolder(from, to);

  @override
  Future<int> deletePlaylistFolder(String folder) =>
      _writeEngine.deletePlaylistFolder(folder);

  @override
  Future<PlaylistTrack?> findPlaylistTrackByKey(
    String sourceKey,
    String songId,
  ) async {
    if (sourceKey.isEmpty || songId.isEmpty) return null;
    final db = _db;
    final row =
        await (db.select(db.playlistTracks)
              ..where(
                (t) => t.sourceKey.equals(sourceKey) & t.songId.equals(songId),
              )
              ..orderBy([(t) => OrderingTerm.asc(t.id)])
              ..limit(1))
            .getSingleOrNull();
    return row == null ? null : _trackFromRow(row);
  }

  @override
  Future<void> deletePlaylist(int id) => _writeEngine.deletePlaylist(id);

  /// 列表内曲目（sortOrder 升序，其次加入时间）。
  ///
  /// [limit] 非空时下推到 SQL（`LIMIT`），排序不变；null = 全部。
  @override
  Future<List<PlaylistTrack>> listPlaylistTracks(
    int playlistId, {
    int? limit,
  }) async {
    final db = _db;
    final query = db.select(db.playlistTracks)
      ..where((t) => t.playlistId.equals(playlistId))
      ..orderBy([
        (t) => OrderingTerm.asc(t.sortOrder),
        (t) => OrderingTerm.asc(t.addedAt),
        (t) => OrderingTerm.asc(t.id),
      ]);
    if (limit != null) query.limit(limit);
    final rows = await query.get();
    return [for (final row in rows) _trackFromRow(row)];
  }

  /// 聚合读取：收藏曲目 + 每个非收藏列表的曲目（一次 SQL，按列表 id /
  /// sortOrder 稳定排序）。专辑 / 歌手浏览与智能列表共用，避免 N 次查询。
  ///
  /// raw 保留 DB 原串（[BrowseTrack.rawJson]），构建索引时不逐行 jsonDecode；
  /// 只有真正要播放 / 复制时才在 `BrowseTrack.toPlaylistTrack` 解码。
  Future<({List<BrowseTrack> favorites, List<BrowsePlaylist> playlists})>
  loadBrowseTracks() async {
    final db = _db;
    final rows = await db.customSelect('''
      SELECT t.*, p.name AS playlistName
      FROM playlist_tracks t
      JOIN playlists p ON p.id = t.playlistId
      ORDER BY p.id ASC, t.sortOrder ASC, t.addedAt ASC, t.id ASC
    ''').get();
    final favorites = <BrowseTrack>[];
    final byPlaylist = <int, List<BrowseTrack>>{};
    for (final row in rows) {
      final data = row.data;
      final playlistId = (data['playlistId'] as num).toInt();
      final raw = data['raw'];
      final track = BrowseTrack(
        sourceKey: data['sourceKey']! as String,
        songId: data['songId']! as String,
        title: data['title']! as String,
        artist: data['artist'] as String? ?? '',
        album: data['album'] as String? ?? '',
        coverUrl: data['coverUrl'] as String?,
        durationMs: (data['durationMs'] as num?)?.toInt(),
        rawJson: raw is String ? raw : null,
        addedAt: (data['addedAt'] as num).toInt(),
        sortOrder: (data['sortOrder'] as num?)?.toInt() ?? 0,
      );
      if (data['playlistName'] == favoritesPlaylistRowName) {
        favorites.add(track);
      } else {
        byPlaylist.putIfAbsent(playlistId, () => []).add(track);
      }
    }
    final playlists = [
      for (final entry in byPlaylist.entries)
        BrowsePlaylist(id: entry.key, tracks: entry.value),
    ]..sort((a, b) => a.id.compareTo(b.id));
    return (favorites: favorites, playlists: playlists);
  }

  @override
  Future<bool> addTrackToPlaylist(
    int playlistId,
    PlaylistTrack track, {
    bool favoriteChange = false,
  }) => _writeEngine.addTrackToPlaylist(
    playlistId,
    track,
    favoriteChange: favoriteChange,
  );

  @override
  Future<int> removeTrackFromPlaylist(
    int playlistId,
    String sourceKey,
    String songId, {
    bool favoriteChange = false,
  }) => _writeEngine.removeTrackFromPlaylist(
    playlistId,
    sourceKey,
    songId,
    favoriteChange: favoriteChange,
  );

  @override
  Future<int> removeTracksFromPlaylist(
    int playlistId,
    List<TrackKey> keys, {
    bool favoriteChange = false,
  }) => _writeEngine.removeTracksFromPlaylist(
    playlistId,
    keys,
    favoriteChange: favoriteChange,
  );

  @override
  Future<int> addTracksToPlaylist(
    int playlistId,
    List<PlaylistTrack> tracks, {
    bool favoriteChange = false,
  }) => _writeEngine.addTracksToPlaylist(
    playlistId,
    tracks,
    favoriteChange: favoriteChange,
  );

  @override
  Future<void> reorderPlaylistTracks(int playlistId, List<TrackKey> ordered) =>
      _writeEngine.reorderPlaylistTracks(playlistId, ordered);

  @override
  Future<bool> replacePlaylistTrack(
    int playlistId,
    TrackKey oldKey,
    PlaylistTrack replacement, {
    bool favoriteChange = false,
  }) => _writeEngine.replacePlaylistTrack(
    playlistId,
    oldKey,
    replacement,
    favoriteChange: favoriteChange,
  );

  /// 收藏键集合（`sourceKey:songId`），供 provider 一次性缓存。
  @override
  Future<Set<String>> favoriteKeys() async {
    final db = _db;
    final playlist = await findPlaylistByName(favoritesPlaylistRowName);
    if (playlist == null) return {};
    final rows =
        await (db.selectOnly(db.playlistTracks)
              ..addColumns([
                db.playlistTracks.sourceKey,
                db.playlistTracks.songId,
              ])
              ..where(db.playlistTracks.playlistId.equals(playlist.id)))
            .get();
    return {
      for (final row in rows)
        '${row.read(db.playlistTracks.sourceKey)}:'
            '${row.read(db.playlistTracks.songId)}',
    };
  }

  @override
  Future<bool> toggleFavorite({
    required String sourceKey,
    required String songId,
    required String title,
    String artist = '',
    String album = '',
    String? coverUrl,
    int? durationMs,
    Map<String, dynamic> raw = const {},
  }) => _writeEngine.toggleFavorite(
    sourceKey: sourceKey,
    songId: songId,
    title: title,
    artist: artist,
    album: album,
    coverUrl: coverUrl,
    durationMs: durationMs,
    raw: raw,
  );

  @override
  Future<int> addFavorites(List<PlaylistTrack> tracks) =>
      _writeEngine.addFavorites(tracks);

  @override
  Future<int> removeFavorites(List<TrackKey> keys) =>
      _writeEngine.removeFavorites(keys);

  /// 导入 `.lxmc` 收藏夹：同名列表复用（重复导入幂等），逐曲 INSERT OR IGNORE。
  @override
  Future<LxmcImportResult> importLxmcBytes(
    Uint8List bytes, {
    String? fileName,
  }) async {
    final decoded = await decodeLxmcBytesOffThread(bytes, fileName: fileName);
    if (decoded.tracks.isEmpty) {
      throw const LxmcDecodeException('no_tracks');
    }

    final existingPlaylist = await findPlaylistByName(decoded.name);
    final playlistId =
        existingPlaylist?.id ?? await createPlaylist(decoded.name);

    // 导入的 `addedAt` 是内容时间，由调用侧取（导入不是播放 / 收藏动作，
    // 时间口径随 .lxmc 这条路径）。
    final addedAt = DateTime.now().millisecondsSinceEpoch;
    final imported = await _writeEngine.importPlaylistTracks(playlistId, [
      for (final track in decoded.tracks)
        PlaylistTrack(
          playlistId: playlistId,
          sourceKey: track.sourceKey,
          songId: track.songId,
          title: track.title,
          artist: track.artist,
          album: track.album,
          coverUrl: track.coverUrl,
          durationMs: track.durationMs,
          raw: track.raw,
          addedAt: addedAt,
          sortOrder: 0,
        ),
    ]);
    return LxmcImportResult(
      playlistId: playlistId,
      playlistName: decoded.name,
      total: decoded.tracks.length,
      imported: imported,
      skipped: decoded.skipped,
      reusedPlaylist: existingPlaylist != null,
    );
  }

  /// 把曲目导入同名列表（不存在则创建；重复导入幂等）。
  ///
  /// 返回 `(playlistId, 本次新增数, 曲目总数, created, rows)`；供平台链接导入
  /// 与发现页歌单导入使用（总数用于区分空歌单与全部重复，[created] 让调用方
  /// 知道「本次导入的曲目就是新列表全量」，`rows` 是写路径分配好
  /// `playlistId` / `sortOrder` / `addedAt` 的实际落库行，可直接预置缓存）。
  ///
  /// 导入保持文件 / 歌单原顺序**追加**到末尾，不受「加入列表位置」偏好影响
  /// （偏好只作用于手动加入与收藏）。
  @override
  Future<
    ({
      int playlistId,
      int added,
      int total,
      bool created,
      List<PlaylistTrack> rows,
    })
  >
  importTracks(String name, List<PlaylistTrack> tracks) async {
    if (tracks.isEmpty) {
      return (
        playlistId: -1,
        added: 0,
        total: 0,
        created: false,
        rows: const <PlaylistTrack>[],
      );
    }
    final existing = await findPlaylistByName(name);
    final playlistId = existing?.id ?? await createPlaylist(name);
    final inserted = await _writeEngine.importTracks(playlistId, tracks);
    return (
      playlistId: playlistId,
      added: inserted.added,
      total: tracks.length,
      created: existing == null,
      rows: inserted.rows,
    );
  }

  // 跨设备同步（data/sync 适配器消费）
  //
  // 契约：导出只读本机视图并补齐缺失的 syncId；应用端逐行按版本三元组
  // `(versionPhysical, versionCounter, deviceId)` 取新，写入沿用远端版本
  // （幂等，不制造新的本地变更），删除经墓碑表表达；历史「删除 vs 播放」用
  // 真实时间（playedAt vs 墓碑 deletedAt）判定。缺 syncId 的行版本为默认 0，
  // 在导出/应用前一次性补齐 syncId。

  /// 导出列表头（类型化记录；列名不出实现）。
  @override
  Future<List<PlaylistSyncRecord>> syncExportPlaylists() async {
    final db = _db;
    await _writeEngine.ensurePlaylistSyncIds(db);
    final rows = await db.select(db.playlists).get();
    return [
      for (final row in rows)
        PlaylistSyncRecord(
          syncId: row.syncId ?? '',
          name: row.name,
          createdAt: row.createdAt,
          description: row.description,
          folder: normalizePlaylistFolderName(row.folder),
          coverKey: row.coverKey,
          version: row.syncVersion,
        ),
    ];
  }

  /// 导出列表曲目（携带所属列表 syncId；自增 id 不出本机）。
  @override
  Future<List<PlaylistTrackSyncRecord>> syncExportPlaylistTracks() async {
    final db = _db;
    await _writeEngine.ensurePlaylistSyncIds(db);
    final rows = await db.customSelect('''
      SELECT p.syncId AS playlistSyncId, t.sourceKey, t.songId, t.title,
             t.artist, t.album, t.coverUrl, t.durationMs, t.raw, t.addedAt,
             t.sortOrder, t.versionPhysical, t.versionCounter, t.deviceId
      FROM playlist_tracks t
      JOIN playlists p ON p.id = t.playlistId
      WHERE p.syncId IS NOT NULL
    ''').get();
    return [
      for (final row in rows)
        PlaylistTrackSyncRecord(
          playlistSyncId: row.data['playlistSyncId'] as String? ?? '',
          sourceKey: row.data['sourceKey'] as String? ?? '',
          songId: row.data['songId'] as String? ?? '',
          title: row.data['title'] as String? ?? '',
          artist: row.data['artist'] as String? ?? '',
          album: row.data['album'] as String? ?? '',
          coverUrl: row.data['coverUrl'] as String?,
          durationMs: (row.data['durationMs'] as num?)?.toInt(),
          raw: row.data['raw'] as String? ?? '{}',
          addedAt: (row.data['addedAt'] as num?)?.toInt() ?? 0,
          sortOrder: (row.data['sortOrder'] as num?)?.toInt() ?? 0,
          version: SyncVersion(
            physical: (row.data['versionPhysical'] as num?)?.toInt() ?? 0,
            counter: (row.data['versionCounter'] as num?)?.toInt() ?? 0,
            deviceId: row.data['deviceId'] as String? ?? '',
          ),
        ),
    ];
  }

  /// 导出资料库墓碑（类别见 [SyncCategory]；非资料库类别在此忽略）。
  @override
  Future<List<SyncTombstoneRecord>> syncExportTombstones(
    Iterable<String> categories,
  ) async {
    final list = categories.toList();
    if (list.isEmpty) return const [];
    final db = _db;
    final rows = await (db.select(
      db.syncTombstones,
    )..where((t) => t.category.isIn(list))).get();
    return [
      for (final row in rows)
        SyncTombstoneRecord(
          category: row.category,
          key: row.key,
          version: row.syncVersion,
          deletedAt: row.deletedAt,
        ),
    ];
  }

  /// 类别级廉价指纹：`COUNT(*)` + 最大版本（物理分量与计数合并比较，含该
  /// 类别墓碑）。
  ///
  /// 版本用 `MAX(versionPhysical * 1000000 + versionCounter)` 表达：同一毫秒
  /// 内的多次写入只有 `versionCounter` 变化（时钟回拨 / 吸收超前戳时物理
  /// 分量也会持平），单看 `MAX(versionPhysical)` 会漏掉这类变更。计数器
  /// 每毫秒远小于 100 万，乘法不会溢出 64 位。
  ///
  /// 列表头另计入「syncId 为空（NULL 或空串）」的行数：导出会就地补齐缺失的
  /// syncId（判据同此），补齐后指纹变化会触发一次重读（之后稳定），跳过导出
  /// 也不会让待补 syncId 的列表永远读不到。
  @override
  Future<Map<SyncCategory, String>> syncFingerprints(
    Iterable<SyncCategory> categories,
  ) async {
    final db = _db;
    const versionExpr = 'versionPhysical * 1000000 + versionCounter';
    Future<String> tableFingerprint(String table) async {
      final row = await db
          .customSelect(
            'SELECT COUNT(*) AS n, MAX($versionExpr) AS m FROM $table',
          )
          .getSingle();
      return '${row.data['n']}:${row.data['m'] ?? 0}';
    }

    Future<String> playlistFingerprint() async {
      final row = await db
          .customSelect(
            'SELECT COUNT(*) AS n, MAX($versionExpr) AS m, '
            "SUM(CASE WHEN syncId IS NULL OR syncId = '' THEN 1 ELSE 0 END) AS x "
            'FROM playlists',
          )
          .getSingle();
      return '${row.data['n']}:${row.data['m'] ?? 0}:${row.data['x'] ?? 0}';
    }

    Future<String> tombstoneFingerprint(String category) async {
      final row = await db
          .customSelect(
            'SELECT COUNT(*) AS n, MAX($versionExpr) AS m '
            'FROM sync_tombstones WHERE category = ?',
            variables: [Variable<String>(category)],
          )
          .getSingle();
      return '${row.data['n']}:${row.data['m'] ?? 0}';
    }

    final result = <SyncCategory, String>{};
    for (final category in categories) {
      switch (category) {
        case SyncCategory.playlists:
          result[category] =
              'p${await playlistFingerprint()}'
              '|t${await tombstoneFingerprint(category.name)}';
        case SyncCategory.playlistTracks:
          result[category] =
              'p${await tableFingerprint('playlist_tracks')}'
              '|t${await tombstoneFingerprint(category.name)}';
        case SyncCategory.history:
          result[category] =
              'p${await tableFingerprint('play_history')}'
              '|t${await tombstoneFingerprint(category.name)}';
        default:
          break;
      }
    }
    return result;
  }

  /// 导出播放历史（唯一键 `(sourceKey, songId)`；`playedAt` 是内容时间）。
  @override
  Future<List<PlayHistorySyncRecord>> syncExportHistory() async {
    final db = _db;
    final rows = await (db.select(
      db.playHistory,
    )..orderBy([(t) => OrderingTerm.asc(t.playedAt)])).get();
    return [
      for (final row in rows)
        PlayHistorySyncRecord(
          sourceKey: row.sourceKey,
          songId: row.songId,
          title: row.title,
          artist: row.artist,
          album: row.album,
          coverUrl: row.coverUrl,
          durationMs: row.durationMs,
          raw: row.raw,
          playedAt: row.playedAt,
          version: row.syncVersion,
        ),
    ];
  }

  /// 应用远端播放历史：版本三元组取新；删除 vs 播放按**真实时间**判定
  /// （本机 `playedAt <= 墓碑 deletedAt` → 删除生效；晚于删除的播放复活条目）。
  ///
  /// 结束统一裁剪到 [historyLimit]；裁剪不产生墓碑（上限淘汰不是用户删除）。
  @override
  Future<({int applied, int skipped})> syncApplyHistory({
    List<PlayHistorySyncRecord> entries = const [],
    List<SyncTombstoneRecord> tombstones = const [],
  }) async {
    if (entries.isEmpty && tombstones.isEmpty) {
      return (applied: 0, skipped: 0);
    }
    final db = _db;
    var applied = 0;
    var skipped = 0;
    await db.transaction(() async {
      final category = SyncCategory.history.name;

      // 批量预读入站涉及的墓碑与历史行（一次 / 分块查询，内存做 LWW）。
      final tombstoneKeys = <String>{};
      for (final tombstone in tombstones) {
        if (tombstone.category == category &&
            SyncRecordKeys.parseHistory(tombstone.key) != null) {
          tombstoneKeys.add(tombstone.key);
        }
      }
      for (final entry in entries) {
        if (entry.sourceKey.isNotEmpty && entry.songId.isNotEmpty) {
          tombstoneKeys.add(
            SyncRecordKeys.history(entry.sourceKey, entry.songId),
          );
        }
      }
      final tombstonesByKey = <String, _SyncTombstoneState>{};
      for (final chunk in chunkedSync(
        tombstoneKeys.toList(),
        size: syncSqlSingleColumnChunkSize,
      )) {
        final rows = await db
            .customSelect(
              'SELECT key, versionPhysical, versionCounter, deviceId, '
              'deletedAt FROM sync_tombstones WHERE category = ? AND key IN '
              '(${List.filled(chunk.length, '?').join(', ')})',
              variables: [
                Variable<String>(category),
                for (final key in chunk) Variable<String>(key),
              ],
            )
            .get();
        for (final row in rows) {
          final state = _SyncTombstoneState.fromRow(row.data);
          tombstonesByKey[state.key] = state;
        }
      }

      final historyKeys = <(String, String)>{};
      for (final entry in entries) {
        if (entry.sourceKey.isNotEmpty && entry.songId.isNotEmpty) {
          historyKeys.add((entry.sourceKey, entry.songId));
        }
      }
      for (final tombstone in tombstones) {
        if (tombstone.category != category) continue;
        final parsed = SyncRecordKeys.parseHistory(tombstone.key);
        if (parsed != null) {
          historyKeys.add((parsed.sourceKey, parsed.songId));
        }
      }
      final histories = <(String, String), _SyncHistoryState>{};
      for (final chunk in chunkedSync(historyKeys.toList())) {
        final rows = await db
            .customSelect(
              'SELECT sourceKey, songId, title, artist, album, coverUrl, '
              'durationMs, raw, playedAt, versionPhysical, versionCounter, '
              'deviceId FROM play_history WHERE (sourceKey, songId) IN '
              '(VALUES ${sqlTuplePlaceholders(chunk.length, 2)})',
              variables: _stringPairVariables(chunk),
            )
            .get();
        for (final row in rows) {
          final state = _SyncHistoryState.fromRow(row.data);
          histories[(state.sourceKey, state.songId)] = state;
        }
      }

      final adoptedTombstones = <String>{};
      final clearedTombstones = <String>{};
      final upsertedHistories = <(String, String)>{};
      final deletedHistories = <(String, String)>{};

      for (final tombstone in tombstones) {
        final parsed = SyncRecordKeys.parseHistory(tombstone.key);
        if (tombstone.category != category || parsed == null) {
          skipped++;
          continue;
        }
        final existing = tombstonesByKey[tombstone.key];
        final adopted =
            existing == null || tombstone.version.isNewerThan(existing.version);
        if (adopted) {
          tombstonesByKey[tombstone.key] = _SyncTombstoneState(
            category: category,
            key: tombstone.key,
            version: tombstone.version,
            deletedAt: tombstone.deletedAt,
          );
          adoptedTombstones.add(tombstone.key);
        }
        // 删除 vs 播放按**实际生效**（被 LWW 采用）的墓碑时间判定：
        // 入站墓碑比库内旧时不采用，也就不能用它的删除时间删行。
        final effectiveDeletedAt = adopted
            ? tombstone.deletedAt
            : existing.deletedAt;
        final pair = (parsed.sourceKey, parsed.songId);
        final local = histories[pair];
        if (local != null && local.playedAt <= effectiveDeletedAt) {
          // 删除晚于本地最后播放（真实时间）：删除生效。
          histories.remove(pair);
          deletedHistories.add(pair);
          upsertedHistories.remove(pair);
          applied++;
        } else if (local != null) {
          // 播放晚于删除（真实时间）：条目复活；只有被采用的墓碑才撤下，
          // 比入站更新的本地墓碑原样保留。
          if (adopted) {
            tombstonesByKey.remove(tombstone.key);
            clearedTombstones.add(tombstone.key);
          }
          skipped++;
        } else {
          skipped++;
        }
      }

      for (final entry in entries) {
        final sourceKey = entry.sourceKey;
        final songId = entry.songId;
        if (sourceKey.isEmpty || songId.isEmpty) {
          skipped++;
          continue;
        }
        final key = SyncRecordKeys.history(sourceKey, songId);
        final pair = (sourceKey, songId);
        final tombstone = tombstonesByKey[key];
        if (tombstone != null) {
          if (entry.playedAt <= tombstone.deletedAt) {
            skipped++;
            continue;
          }
          // 晚于删除的播放记录复活该曲目；只有本条播放确实比墓碑新时才撤下
          // 墓碑（导入旧备份不会顶掉更新的本地删除）。
          if (entry.version.isNewerThan(tombstone.version)) {
            tombstonesByKey.remove(key);
            clearedTombstones.add(key);
          }
        }
        final local = histories[pair];
        // 同版本也应用：全量快照是权威视图，可能修掉被直接改写的本地行；
        // 内容一致则跳过（重复交付幂等，不产生写入）。
        if (local == null ||
            entry.version.isNewerThan(local.version) ||
            (!entry.version.isOlderThan(local.version) &&
                !local.matches(entry))) {
          histories[pair] = _SyncHistoryState.fromRecord(entry);
          upsertedHistories.add(pair);
          deletedHistories.remove(pair);
          applied++;
        } else {
          skipped++;
        }
      }

      // 落库：墓碑 upsert / 清除，历史行 upsert / 删除，最后裁剪上限。
      final tombstoneUpserts = <_SyncTombstoneState>[];
      for (final key in adoptedTombstones) {
        final state = tombstonesByKey[key];
        if (state != null) tombstoneUpserts.add(state);
      }
      if (tombstoneUpserts.isNotEmpty) {
        await _writeEngine.writeRemoteTombstones(db, [
          for (final state in tombstoneUpserts)
            (
              category: state.category,
              key: state.key,
              version: state.version,
              deletedAt: state.deletedAt,
            ),
        ]);
      }
      final tombstoneDeletes = [
        for (final key in clearedTombstones)
          if (!tombstonesByKey.containsKey(key)) key,
      ];
      if (tombstoneDeletes.isNotEmpty) {
        await _writeEngine.clearHistoryTombstones(db, tombstoneDeletes);
      }
      final historyDeletes = [
        for (final pair in deletedHistories)
          if (!upsertedHistories.contains(pair)) pair,
      ];
      for (final chunk in chunkedSync(historyDeletes)) {
        await db.customStatement(
          'DELETE FROM play_history WHERE (sourceKey, songId) IN '
          '(VALUES ${sqlTuplePlaceholders(chunk.length, 2)})',
          _stringPairArgs(chunk),
        );
      }
      final historyUpserts = <_SyncHistoryState>[];
      for (final pair in upsertedHistories) {
        final state = histories[pair];
        if (state != null) historyUpserts.add(state);
      }
      for (final chunk in chunkedSync(historyUpserts)) {
        await db.batch(
          (batch) => batch.insertAll(db.playHistory, [
            for (final state in chunk)
              PlayHistoryCompanion.insert(
                sourceKey: state.sourceKey,
                songId: state.songId,
                title: state.title,
                artist: Value(state.artist),
                album: Value(state.album),
                coverUrl: Value(state.coverUrl),
                durationMs: Value(state.durationMs),
                raw: Value(state.raw),
                playedAt: state.playedAt,
                versionPhysical: Value(state.versionPhysical),
                versionCounter: Value(state.versionCounter),
                deviceId: Value(state.deviceId),
              ),
          ], mode: InsertMode.insertOrReplace),
        );
      }
      await _writeEngine.trimHistory(db);
    });
    if (applied > 0) _writeEngine.notifyChanged(const LibraryChange.history());
    return (applied: applied, skipped: skipped);
  }

  /// 应用远端合并结果（列表 + 曲目 + 墓碑）。
  ///
  /// 单事务执行，成功落地后广播一次 [LibraryImportChange]（历史/列表/
  /// 收藏都可能变化，消费方全量失效最稳妥）。返回落地与跳过计数。
  @override
  Future<({int applied, int skipped})> syncApplyLibrary({
    List<PlaylistSyncRecord> playlists = const [],
    List<PlaylistTrackSyncRecord> tracks = const [],
    List<SyncTombstoneRecord> tombstones = const [],
  }) async {
    if (playlists.isEmpty && tracks.isEmpty && tombstones.isEmpty) {
      return (applied: 0, skipped: 0);
    }
    final db = _db;
    var applied = 0;
    var skipped = 0;
    await db.transaction(() async {
      await _writeEngine.ensurePlaylistSyncIds(db);

      // 预读入站墓碑、全部列表与涉及的现有曲目行（内存做 LWW / 删除判定）。
      final tombstoneKeys = <(String, String)>{};
      for (final tombstone in tombstones) {
        if (tombstone.key.isNotEmpty) {
          tombstoneKeys.add((tombstone.category, tombstone.key));
        }
      }
      final tombstonesByKey = <(String, String), _SyncTombstoneState>{};
      for (final chunk in chunkedSync(tombstoneKeys.toList())) {
        final rows = await db
            .customSelect(
              'SELECT category, key, versionPhysical, versionCounter, '
              'deviceId, deletedAt FROM sync_tombstones '
              'WHERE (category, key) IN (VALUES '
              '${sqlTuplePlaceholders(chunk.length, 2)})',
              variables: _stringPairVariables(chunk),
            )
            .get();
        for (final row in rows) {
          final state = _SyncTombstoneState.fromRow(row.data);
          tombstonesByKey[(state.category, state.key)] = state;
        }
      }

      final playlistRows = await db.select(db.playlists).get();
      final playlistsBySyncId = <String, _SyncPlaylistState>{
        for (final row in playlistRows)
          if ((row.syncId ?? '').isNotEmpty)
            row.syncId!: _SyncPlaylistState.fromRow(row),
      };

      final trackTargets = <(int, String, String)>{};
      void addTrackTarget(
        String playlistSyncId,
        String sourceKey,
        String songId,
      ) {
        final playlist = playlistsBySyncId[playlistSyncId];
        if (playlist != null) {
          trackTargets.add((playlist.id, sourceKey, songId));
        }
      }

      for (final tombstone in tombstones) {
        if (tombstone.category != SyncCategory.playlistTracks.name) continue;
        final parsed = SyncRecordKeys.parsePlaylistTrack(tombstone.key);
        if (parsed != null) {
          addTrackTarget(
            parsed.playlistSyncId,
            parsed.sourceKey,
            parsed.songId,
          );
        }
      }
      for (final record in tracks) {
        if (record.playlistSyncId.isEmpty ||
            record.sourceKey.isEmpty ||
            record.songId.isEmpty) {
          continue;
        }
        addTrackTarget(record.playlistSyncId, record.sourceKey, record.songId);
      }
      final tracksByKey = <(int, String, String), _SyncPlaylistTrackState>{};
      for (final chunk in chunkedSync(
        trackTargets.toList(),
        size: syncSqlTripleColumnChunkSize,
      )) {
        final rows = await db
            .customSelect(
              'SELECT id, playlistId, sourceKey, songId, title, artist, album, '
              'coverUrl, durationMs, raw, addedAt, sortOrder, versionPhysical, '
              'versionCounter, deviceId FROM playlist_tracks '
              'WHERE (playlistId, sourceKey, songId) IN (VALUES '
              '${sqlTuplePlaceholders(chunk.length, 3)})',
              variables: [
                for (final target in chunk) ...[
                  Variable<int>(target.$1),
                  Variable<String>(target.$2),
                  Variable<String>(target.$3),
                ],
              ],
            )
            .get();
        for (final row in rows) {
          final state = _SyncPlaylistTrackState.fromRow(row.data);
          tracksByKey[(state.playlistId, state.sourceKey, state.songId)] =
              state;
        }
      }

      final deletedPlaylistIds = <int>[];
      final deletedTrackIds = <int>[];
      final adoptedTombstones = <(String, String)>[];

      // 1) 墓碑先行：删除本地旧行并保留墓碑供后续轮次继续传播。
      for (final tombstone in tombstones) {
        final category = tombstone.category;
        final key = tombstone.key;
        if (key.isEmpty) {
          skipped++;
          continue;
        }
        final tombstoneKey = (category, key);
        final existing = tombstonesByKey[tombstoneKey];
        if (existing == null ||
            tombstone.version.isNewerThan(existing.version)) {
          tombstonesByKey[tombstoneKey] = _SyncTombstoneState(
            category: category,
            key: key,
            version: tombstone.version,
            deletedAt: tombstone.deletedAt,
          );
          adoptedTombstones.add(tombstoneKey);
        }

        if (category == SyncCategory.playlists.name) {
          final local = playlistsBySyncId[key];
          if (local != null && tombstone.version.isNewerThan(local.version)) {
            playlistsBySyncId.remove(key);
            tracksByKey.removeWhere((k, _) => k.$1 == local.id);
            deletedPlaylistIds.add(local.id);
            applied++;
          } else {
            skipped++;
          }
        } else if (category == SyncCategory.playlistTracks.name) {
          final parsed = SyncRecordKeys.parsePlaylistTrack(key);
          final playlist = parsed == null
              ? null
              : playlistsBySyncId[parsed.playlistSyncId];
          if (parsed == null || playlist == null) {
            skipped++;
          } else {
            final trackKey = (playlist.id, parsed.sourceKey, parsed.songId);
            final trackRow = tracksByKey[trackKey];
            if (trackRow != null &&
                tombstone.version.isNewerThan(trackRow.version)) {
              tracksByKey.remove(trackKey);
              deletedTrackIds.add(trackRow.id!);
              applied++;
            } else {
              skipped++;
            }
          }
        } else {
          skipped++;
        }
      }

      // 2) 列表头（新列表按远端 syncId 落库；本地同名不受影响）。
      var nextTempPlaylistId = -1;
      final newPlaylists = <_SyncPlaylistState>[];
      for (final record in playlists) {
        final syncId = record.syncId;
        final name = record.name;
        if (syncId.isEmpty || name.isEmpty) {
          skipped++;
          continue;
        }
        final folder = normalizePlaylistFolderName(record.folder);
        final local = playlistsBySyncId[syncId];
        if (local == null) {
          final state = _SyncPlaylistState.fresh(
            id: nextTempPlaylistId--,
            syncId: syncId,
            name: name,
            description: record.description,
            folder: folder,
            coverKey: record.coverKey,
            createdAt: record.createdAt,
            version: record.version,
          );
          playlistsBySyncId[syncId] = state;
          newPlaylists.add(state);
          applied++;
        } else if (record.version.isNewerThan(local.version) ||
            (!record.version.isOlderThan(local.version) &&
                !local.matches(record, syncId, folder))) {
          // 同版本也应用（修复被直接改写的本地行）；内容一致则跳过。
          local.apply(record, folder);
          applied++;
        } else {
          skipped++;
        }
      }

      // 3) 曲目（所属列表不存在则跳过；新行沿用远端版本）。
      final newTracks = <_SyncPlaylistTrackState>[];
      for (final record in tracks) {
        final playlistSyncId = record.playlistSyncId;
        final sourceKey = record.sourceKey;
        final songId = record.songId;
        if (playlistSyncId.isEmpty || sourceKey.isEmpty || songId.isEmpty) {
          skipped++;
          continue;
        }
        final playlist = playlistsBySyncId[playlistSyncId];
        if (playlist == null) {
          skipped++;
          continue;
        }
        final playlistId = playlist.id;
        final key = (playlistId, sourceKey, songId);
        final existing = tracksByKey[key];
        if (existing == null) {
          final state = _SyncPlaylistTrackState.fresh(
            playlistId: playlistId,
            record: record,
          );
          tracksByKey[key] = state;
          newTracks.add(state);
          applied++;
        } else if (record.version.isNewerThan(existing.version) ||
            (!record.version.isOlderThan(existing.version) &&
                !existing.matches(record))) {
          existing.apply(record);
          applied++;
        } else {
          skipped++;
        }
      }

      // 落库：墓碑 → 旧列表/曲目删除 → 新列表 + 回查 id → 列表更新 → 曲目。
      final tombstoneUpserts = <_SyncTombstoneState>[];
      final seenTombstones = <(String, String)>{};
      for (final key in adoptedTombstones) {
        if (!seenTombstones.add(key)) continue;
        final state = tombstonesByKey[key];
        if (state != null) tombstoneUpserts.add(state);
      }
      if (tombstoneUpserts.isNotEmpty) {
        await _writeEngine.writeRemoteTombstones(db, [
          for (final state in tombstoneUpserts)
            (
              category: state.category,
              key: state.key,
              version: state.version,
              deletedAt: state.deletedAt,
            ),
        ]);
      }

      if (deletedPlaylistIds.isNotEmpty) {
        for (final chunk in chunkedSync(
          deletedPlaylistIds,
          size: syncSqlSingleColumnChunkSize,
        )) {
          await (db.delete(
            db.playlistTracks,
          )..where((t) => t.playlistId.isIn(chunk))).go();
        }
      }
      if (deletedTrackIds.isNotEmpty) {
        for (final chunk in chunkedSync(
          deletedTrackIds,
          size: syncSqlSingleColumnChunkSize,
        )) {
          await (db.delete(
            db.playlistTracks,
          )..where((t) => t.id.isIn(chunk))).go();
        }
      }
      if (deletedPlaylistIds.isNotEmpty) {
        for (final chunk in chunkedSync(
          deletedPlaylistIds,
          size: syncSqlSingleColumnChunkSize,
        )) {
          await (db.delete(db.playlists)..where((t) => t.id.isIn(chunk))).go();
        }
      }

      final tempPlaylistIds = <int, int>{};
      if (newPlaylists.isNotEmpty) {
        for (final chunk in chunkedSync(newPlaylists)) {
          await db.batch(
            (batch) => batch.insertAll(db.playlists, [
              for (final state in chunk)
                PlaylistsCompanion.insert(
                  name: state.name,
                  description: Value(state.description),
                  folder: Value(state.folder),
                  coverKey: Value(state.coverKey),
                  createdAt: state.createdAt,
                  syncId: Value(state.syncId),
                  versionPhysical: Value(state.versionPhysical),
                  versionCounter: Value(state.versionCounter),
                  deviceId: Value(state.deviceId),
                ),
            ]),
          );
        }
        final newSyncIds = [for (final state in newPlaylists) state.syncId];
        final realIdBySyncId = <String, int>{};
        for (final chunk in chunkedSync(
          newSyncIds,
          size: syncSqlSingleColumnChunkSize,
        )) {
          final rows = await db
              .customSelect(
                'SELECT id, syncId FROM playlists WHERE syncId IN '
                '(${List.filled(chunk.length, '?').join(', ')})',
                variables: [for (final id in chunk) Variable<String>(id)],
              )
              .get();
          for (final row in rows) {
            final data = row.data;
            realIdBySyncId[data['syncId'] as String] = (data['id'] as num)
                .toInt();
          }
        }
        for (final state in newPlaylists) {
          final realId = realIdBySyncId[state.syncId]!;
          tempPlaylistIds[state.id] = realId;
          state.id = realId;
        }
      }

      final updatedPlaylists = [
        for (final state in playlistsBySyncId.values)
          if (!state.isNew && state.changed) state,
      ];
      for (final chunk in chunkedSync(updatedPlaylists)) {
        await db.batch((batch) {
          for (final state in chunk) {
            batch.update(
              db.playlists,
              PlaylistsCompanion(
                name: Value(state.name),
                description: Value(state.description),
                folder: Value(state.folder),
                coverKey: Value(state.coverKey),
                versionPhysical: Value(state.versionPhysical),
                versionCounter: Value(state.versionCounter),
                deviceId: Value(state.deviceId),
              ),
              where: (t) => t.id.equals(state.id),
            );
          }
        });
      }

      final updatedTracks = [
        for (final state in tracksByKey.values)
          if (!state.isNew && state.changed) state,
      ];
      for (final chunk in chunkedSync(updatedTracks)) {
        await db.batch((batch) {
          for (final state in chunk) {
            batch.update(
              db.playlistTracks,
              state.updateCompanion(),
              where: (t) => t.id.equals(state.id!),
            );
          }
        });
      }
      for (final chunk in chunkedSync(newTracks)) {
        await db.batch(
          (batch) => batch.insertAll(db.playlistTracks, [
            for (final state in chunk)
              PlaylistTracksCompanion.insert(
                playlistId:
                    tempPlaylistIds[state.playlistId] ?? state.playlistId,
                sourceKey: state.sourceKey,
                songId: state.songId,
                title: state.title,
                artist: Value(state.artist),
                album: Value(state.album),
                coverUrl: Value(state.coverUrl),
                durationMs: Value(state.durationMs),
                raw: Value(state.raw),
                addedAt: state.addedAt,
                sortOrder: Value(state.sortOrder),
                versionPhysical: Value(state.versionPhysical),
                versionCounter: Value(state.versionCounter),
                deviceId: Value(state.deviceId),
              ),
          ]),
        );
      }
    });
    if (applied > 0) _writeEngine.notifyChanged(const LibraryChange.import());
    return (applied: applied, skipped: skipped);
  }

  PlayHistoryEntry _historyFromRow(PlayHistoryData row) => PlayHistoryEntry(
    sourceKey: row.sourceKey,
    songId: row.songId,
    title: row.title,
    artist: row.artist,
    album: row.album,
    coverUrl: row.coverUrl,
    durationMs: row.durationMs,
    raw: _decodeRaw(row.raw),
    playedAt: row.playedAt,
  );

  PlaylistInfo _playlistFromRow(Playlist row) => PlaylistInfo(
    id: row.id,
    name: row.name,
    createdAt: row.createdAt,
    description: row.description,
    folder: row.folder,
    coverKey: row.coverKey,
    syncId: row.syncId,
    trackCount: 0,
    isFavorites: row.name == favoritesPlaylistRowName,
  );

  PlaylistInfo _playlistFromData(Map<String, Object?> row) => PlaylistInfo(
    id: row['id'] as int? ?? -1,
    name: row['name'] as String? ?? '',
    createdAt: row['createdAt'] as int? ?? 0,
    description: row['description'] as String? ?? '',
    folder: row['folder'] as String? ?? '',
    coverKey: row['coverKey'] as String?,
    syncId: row['syncId'] as String?,
    trackCount: row['trackCount'] as int? ?? 0,
    isFavorites: row['name'] == favoritesPlaylistRowName,
  );

  /// 列表 / 收藏读路径与浏览索引同一口径：raw 保留 DB 原串的惰性壳，
  /// 只有真正播放 / 复制 / 序列化时才解码整行 JSON。
  PlaylistTrack _trackFromRow(PlaylistTrackRow row) => PlaylistTrack(
    playlistId: row.playlistId,
    sourceKey: row.sourceKey,
    songId: row.songId,
    title: row.title,
    artist: row.artist,
    album: row.album,
    coverUrl: row.coverUrl,
    durationMs: row.durationMs,
    raw: lazyBrowseRaw(row.raw),
    addedAt: row.addedAt,
    sortOrder: row.sortOrder,
  );

  /// 与浏览索引共用同一套 raw 解码口径（data → domain），避免两处漂移。
  Map<String, dynamic> _decodeRaw(Object? raw) => decodeBrowseRaw(raw);

  @override
  Future<void> dispose() async {
    await _writeEngine.dispose();
  }
}

/// 同步应用时的内存墓碑状态（LWW 比较用）。
class _SyncTombstoneState {
  const _SyncTombstoneState({
    required this.category,
    required this.key,
    required this.version,
    required this.deletedAt,
  });

  factory _SyncTombstoneState.fromRow(Map<String, Object?> data) =>
      _SyncTombstoneState(
        category: data['category'] as String? ?? '',
        key: data['key'] as String? ?? '',
        version: SyncVersion(
          physical: (data['versionPhysical'] as num?)?.toInt() ?? 0,
          counter: (data['versionCounter'] as num?)?.toInt() ?? 0,
          deviceId: data['deviceId'] as String? ?? '',
        ),
        deletedAt: (data['deletedAt'] as num?)?.toInt() ?? 0,
      );

  final String category;
  final String key;
  final SyncVersion version;
  final int deletedAt;
}

/// 同步应用时的内存播放历史行状态。
class _SyncHistoryState {
  const _SyncHistoryState({
    required this.sourceKey,
    required this.songId,
    required this.title,
    required this.artist,
    required this.album,
    required this.coverUrl,
    required this.durationMs,
    required this.raw,
    required this.playedAt,
    required this.versionPhysical,
    required this.versionCounter,
    required this.deviceId,
  });

  factory _SyncHistoryState.fromRow(Map<String, Object?> data) =>
      _SyncHistoryState(
        sourceKey: data['sourceKey'] as String? ?? '',
        songId: data['songId'] as String? ?? '',
        title: data['title'] as String? ?? '',
        artist: data['artist'] as String? ?? '',
        album: data['album'] as String? ?? '',
        coverUrl: data['coverUrl'] as String?,
        durationMs: (data['durationMs'] as num?)?.toInt(),
        raw: data['raw'] as String? ?? '{}',
        playedAt: (data['playedAt'] as num?)?.toInt() ?? 0,
        versionPhysical: (data['versionPhysical'] as num?)?.toInt() ?? 0,
        versionCounter: (data['versionCounter'] as num?)?.toInt() ?? 0,
        deviceId: data['deviceId'] as String? ?? '',
      );

  factory _SyncHistoryState.fromRecord(PlayHistorySyncRecord entry) =>
      _SyncHistoryState(
        sourceKey: entry.sourceKey,
        songId: entry.songId,
        title: entry.title,
        artist: entry.artist,
        album: entry.album,
        coverUrl: entry.coverUrl,
        durationMs: entry.durationMs,
        raw: entry.raw,
        playedAt: entry.playedAt,
        versionPhysical: entry.version.physical,
        versionCounter: entry.version.counter,
        deviceId: entry.version.deviceId,
      );

  final String sourceKey;
  final String songId;
  final String title;
  final String artist;
  final String album;
  final String? coverUrl;
  final int? durationMs;
  final String raw;
  final int playedAt;
  final int versionPhysical;
  final int versionCounter;
  final String deviceId;

  SyncVersion get version => SyncVersion(
    physical: versionPhysical,
    counter: versionCounter,
    deviceId: deviceId,
  );

  bool matches(PlayHistorySyncRecord entry) =>
      title == entry.title &&
      artist == entry.artist &&
      album == entry.album &&
      coverUrl == entry.coverUrl &&
      durationMs == entry.durationMs &&
      raw == entry.raw &&
      playedAt == entry.playedAt;
}

/// 同步应用时的内存列表头状态。
class _SyncPlaylistState {
  _SyncPlaylistState({
    required this.id,
    required this.syncId,
    required this.name,
    required this.description,
    required this.folder,
    required this.coverKey,
    required this.createdAt,
    required this.versionPhysical,
    required this.versionCounter,
    required this.deviceId,
    required this.isNew,
  }) : changed = false;

  factory _SyncPlaylistState.fromRow(Playlist row) => _SyncPlaylistState(
    id: row.id,
    syncId: row.syncId ?? '',
    name: row.name,
    description: row.description,
    folder: row.folder,
    coverKey: row.coverKey,
    createdAt: row.createdAt,
    versionPhysical: row.versionPhysical,
    versionCounter: row.versionCounter,
    deviceId: row.deviceId,
    isNew: false,
  );

  factory _SyncPlaylistState.fresh({
    required int id,
    required String syncId,
    required String name,
    required String description,
    required String folder,
    required String? coverKey,
    required int createdAt,
    required SyncVersion version,
  }) => _SyncPlaylistState(
    id: id,
    syncId: syncId,
    name: name,
    description: description,
    folder: folder,
    coverKey: coverKey,
    createdAt: createdAt,
    versionPhysical: version.physical,
    versionCounter: version.counter,
    deviceId: version.deviceId,
    isNew: true,
  );

  int id;
  final String syncId;
  String name;
  String description;
  String folder;
  String? coverKey;
  final int createdAt;
  int versionPhysical;
  int versionCounter;
  String deviceId;
  final bool isNew;
  bool changed;

  SyncVersion get version => SyncVersion(
    physical: versionPhysical,
    counter: versionCounter,
    deviceId: deviceId,
  );

  bool matches(
    PlaylistSyncRecord record,
    String syncId,
    String normalizedFolder,
  ) =>
      name == record.name &&
      createdAt == record.createdAt &&
      description == record.description &&
      folder == normalizedFolder &&
      coverKey == record.coverKey &&
      this.syncId == syncId;

  void apply(PlaylistSyncRecord record, String normalizedFolder) {
    name = record.name;
    description = record.description;
    folder = normalizedFolder;
    coverKey = record.coverKey;
    versionPhysical = record.version.physical;
    versionCounter = record.version.counter;
    deviceId = record.version.deviceId;
    changed = true;
  }
}

/// 同步应用时的内存列表曲目状态。
class _SyncPlaylistTrackState {
  _SyncPlaylistTrackState({
    required this.id,
    required this.playlistId,
    required this.sourceKey,
    required this.songId,
    required this.title,
    required this.artist,
    required this.album,
    required this.coverUrl,
    required this.durationMs,
    required this.raw,
    required this.addedAt,
    required this.sortOrder,
    required this.versionPhysical,
    required this.versionCounter,
    required this.deviceId,
    required this.isNew,
  }) : changed = false;

  factory _SyncPlaylistTrackState.fromRow(Map<String, Object?> data) =>
      _SyncPlaylistTrackState(
        id: (data['id'] as num).toInt(),
        playlistId: (data['playlistId'] as num).toInt(),
        sourceKey: data['sourceKey'] as String? ?? '',
        songId: data['songId'] as String? ?? '',
        title: data['title'] as String? ?? '',
        artist: data['artist'] as String? ?? '',
        album: data['album'] as String? ?? '',
        coverUrl: data['coverUrl'] as String?,
        durationMs: (data['durationMs'] as num?)?.toInt(),
        raw: data['raw'] as String? ?? '{}',
        addedAt: (data['addedAt'] as num?)?.toInt() ?? 0,
        sortOrder: (data['sortOrder'] as num?)?.toInt() ?? 0,
        versionPhysical: (data['versionPhysical'] as num?)?.toInt() ?? 0,
        versionCounter: (data['versionCounter'] as num?)?.toInt() ?? 0,
        deviceId: data['deviceId'] as String? ?? '',
        isNew: false,
      );

  factory _SyncPlaylistTrackState.fresh({
    required int playlistId,
    required PlaylistTrackSyncRecord record,
  }) => _SyncPlaylistTrackState(
    id: null,
    playlistId: playlistId,
    sourceKey: record.sourceKey,
    songId: record.songId,
    title: record.title,
    artist: record.artist,
    album: record.album,
    coverUrl: record.coverUrl,
    durationMs: record.durationMs,
    raw: record.raw,
    addedAt: record.addedAt,
    sortOrder: record.sortOrder,
    versionPhysical: record.version.physical,
    versionCounter: record.version.counter,
    deviceId: record.version.deviceId,
    isNew: true,
  );

  int? id;
  int playlistId;
  final String sourceKey;
  final String songId;
  String title;
  String artist;
  String album;
  String? coverUrl;
  int? durationMs;
  String raw;
  final int addedAt;
  int sortOrder;
  int versionPhysical;
  int versionCounter;
  String deviceId;
  final bool isNew;
  bool changed;

  SyncVersion get version => SyncVersion(
    physical: versionPhysical,
    counter: versionCounter,
    deviceId: deviceId,
  );

  bool matches(PlaylistTrackSyncRecord record) =>
      title == record.title &&
      artist == record.artist &&
      album == record.album &&
      coverUrl == record.coverUrl &&
      durationMs == record.durationMs &&
      raw == record.raw &&
      addedAt == record.addedAt &&
      sortOrder == record.sortOrder;

  void apply(PlaylistTrackSyncRecord record) {
    title = record.title;
    artist = record.artist;
    album = record.album;
    coverUrl = record.coverUrl;
    durationMs = record.durationMs;
    raw = record.raw;
    sortOrder = record.sortOrder;
    versionPhysical = record.version.physical;
    versionCounter = record.version.counter;
    deviceId = record.version.deviceId;
    changed = true;
  }

  PlaylistTracksCompanion updateCompanion() => PlaylistTracksCompanion(
    title: Value(title),
    artist: Value(artist),
    album: Value(album),
    coverUrl: Value(coverUrl),
    durationMs: Value(durationMs),
    raw: Value(raw),
    sortOrder: Value(sortOrder),
    versionPhysical: Value(versionPhysical),
    versionCounter: Value(versionCounter),
    deviceId: Value(deviceId),
  );
}

List<Variable<Object>> _stringPairVariables(List<(String, String)> pairs) => [
  for (final pair in pairs) ...[
    Variable<String>(pair.$1),
    Variable<String>(pair.$2),
  ],
];

List<Object?> _stringPairArgs(List<(String, String)> pairs) => [
  for (final pair in pairs) ...[pair.$1, pair.$2],
];

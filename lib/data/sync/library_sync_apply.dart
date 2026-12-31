/// 资料库同步应用的批量实现：预读快照 → 内存 LWW / 墓碑判定 → 批量写。
///
/// 单事务内完成；调用方负责事务提交后的变更广播与导出 / 指纹维护。
library;

import 'package:drift/drift.dart';

import '../../domain/models/device_sync.dart';
import '../../domain/models/library.dart';
import '../../domain/models/playlist_folders.dart';
import '../molia_database.dart';
import 'library_sync_state.dart';
import 'sql_chunks.dart';

/// 补齐缺失 syncId 的行（收藏固定值；其余随机生成，只补一次；单批提交）。
Future<void> ensurePlaylistSyncIdsBatched(
  DatabaseConnectionUser executor,
  MoliaDatabase db, {
  required String Function(String name) newSyncId,
}) async {
  final rows = await (executor.select(
    db.playlists,
  )..where((t) => t.syncId.isNull() | t.syncId.equals(''))).get();
  if (rows.isEmpty) return;
  final updates = [
    for (final row in rows) (id: row.id, syncId: newSyncId(row.name)),
  ];
  for (final chunk in chunkedSync(updates)) {
    await executor.batch((batch) {
      for (final update in chunk) {
        batch.update(
          db.playlists,
          PlaylistsCompanion(syncId: Value(update.syncId)),
          where: (t) => t.id.equals(update.id),
        );
      }
    });
  }
}

/// 应用远端播放历史：版本三元组取新；删除 vs 播放按**真实时间**判定
/// （本机 `playedAt <= 墓碑 deletedAt` → 删除生效；晚于删除的播放复活条目）。
///
/// 结束统一裁剪到 [historyLimit]；裁剪不产生墓碑（上限淘汰不是用户删除）。
Future<({int applied, int skipped})> applyLibraryHistoryBatch(
  MoliaDatabase db, {
  List<PlayHistorySyncRecord> entries = const [],
  List<SyncTombstoneRecord> tombstones = const [],
  required Future<void> Function(DatabaseConnectionUser executor) trimHistory,
}) async {
  if (entries.isEmpty && tombstones.isEmpty) {
    return (applied: 0, skipped: 0);
  }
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
    final tombstonesByKey = <String, LibrarySyncTombstoneState>{};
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
        final state = LibrarySyncTombstoneState.fromRow(row.data);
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
    final histories = <(String, String), LibrarySyncHistoryState>{};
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
        final state = LibrarySyncHistoryState.fromRow(row.data);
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
        tombstonesByKey[tombstone.key] = LibrarySyncTombstoneState(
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
        histories[pair] = LibrarySyncHistoryState.fromRecord(entry);
        upsertedHistories.add(pair);
        deletedHistories.remove(pair);
        applied++;
      } else {
        skipped++;
      }
    }

    // 落库：墓碑 upsert / 清除，历史行 upsert / 删除，最后裁剪上限。
    final tombstoneUpserts = <LibrarySyncTombstoneState>[];
    for (final key in adoptedTombstones) {
      final state = tombstonesByKey[key];
      if (state != null) tombstoneUpserts.add(state);
    }
    if (tombstoneUpserts.isNotEmpty) {
      await _writeRemoteTombstones(db, [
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
      await _clearHistoryTombstones(db, tombstoneDeletes);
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
    final historyUpserts = <LibrarySyncHistoryState>[];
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
    await trimHistory(db);
  });
  return (applied: applied, skipped: skipped);
}

/// 应用远端合并结果（列表 + 曲目 + 墓碑）。
///
/// 单事务执行，成功落地后广播一次 [LibraryImportChange]（历史/列表/
/// 收藏都可能变化，消费方全量失效最稳妥）。返回落地与跳过计数。
Future<({int applied, int skipped})> applyLibrarySnapshotBatch(
  MoliaDatabase db, {
  List<PlaylistSyncRecord> playlists = const [],
  List<PlaylistTrackSyncRecord> tracks = const [],
  List<SyncTombstoneRecord> tombstones = const [],
  required Future<void> Function(DatabaseConnectionUser executor)
  ensurePlaylistSyncIds,
}) async {
  if (playlists.isEmpty && tracks.isEmpty && tombstones.isEmpty) {
    return (applied: 0, skipped: 0);
  }
  var applied = 0;
  var skipped = 0;
  await db.transaction(() async {
    await ensurePlaylistSyncIds(db);

    // 预读入站墓碑、全部列表与涉及的现有曲目行（内存做 LWW / 删除判定）。
    // 入站 live 记录（列表 / 曲目）也要预读本地同名墓碑：全量快照 / 备份
    // 导入经过 forced 交付时不带本地墓碑，必须在这里按本地墓碑版本拦截，
    // 否则已删除的列表 / 曲目会被旧记录复活。
    final tombstoneKeys = <(String, String)>{};
    for (final tombstone in tombstones) {
      if (tombstone.key.isNotEmpty) {
        tombstoneKeys.add((tombstone.category, tombstone.key));
      }
    }
    for (final record in playlists) {
      if (record.syncId.isEmpty) continue;
      tombstoneKeys.add((SyncCategory.playlists.name, record.syncId));
    }
    for (final record in tracks) {
      if (record.playlistSyncId.isEmpty ||
          record.sourceKey.isEmpty ||
          record.songId.isEmpty) {
        continue;
      }
      tombstoneKeys.add((
        SyncCategory.playlistTracks.name,
        SyncRecordKeys.playlistTrack(
          record.playlistSyncId,
          record.sourceKey,
          record.songId,
        ),
      ));
    }
    final tombstonesByKey = <(String, String), LibrarySyncTombstoneState>{};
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
        final state = LibrarySyncTombstoneState.fromRow(row.data);
        tombstonesByKey[(state.category, state.key)] = state;
      }
    }

    final playlistRows = await db.select(db.playlists).get();
    final playlistsBySyncId = <String, LibrarySyncPlaylistState>{
      for (final row in playlistRows)
        if ((row.syncId ?? '').isNotEmpty)
          row.syncId!: LibrarySyncPlaylistState.fromRow(row),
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
        addTrackTarget(parsed.playlistSyncId, parsed.sourceKey, parsed.songId);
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
    final tracksByKey =
        <(int, String, String), LibrarySyncPlaylistTrackState>{};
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
        final state = LibrarySyncPlaylistTrackState.fromRow(row.data);
        tracksByKey[(state.playlistId, state.sourceKey, state.songId)] = state;
      }
    }

    final deletedPlaylistIds = <int>[];
    final deletedTrackIds = <int>[];
    final adoptedTombstones = <(String, String)>[];
    final clearedTombstones = <(String, String)>{};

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
      if (existing == null || tombstone.version.isNewerThan(existing.version)) {
        tombstonesByKey[tombstoneKey] = LibrarySyncTombstoneState(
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
    final newPlaylists = <LibrarySyncPlaylistState>[];
    for (final record in playlists) {
      final syncId = record.syncId;
      final name = record.name;
      if (syncId.isEmpty || name.isEmpty) {
        skipped++;
        continue;
      }
      final folder = normalizePlaylistFolderName(record.folder);
      final tombstoneKey = (SyncCategory.playlists.name, syncId);
      final tombstone = tombstonesByKey[tombstoneKey];
      if (tombstone != null && !record.version.isNewerThan(tombstone.version)) {
        // 本地墓碑不旧于入站记录：旧备份 / 陈旧对端不能复活已删除列表。
        skipped++;
        continue;
      }
      final local = playlistsBySyncId[syncId];
      var landed = false;
      if (local == null) {
        final state = LibrarySyncPlaylistState.fresh(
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
        landed = true;
      } else if (record.version.isNewerThan(local.version) ||
          (!record.version.isOlderThan(local.version) &&
              !local.matches(record, syncId, folder))) {
        // 同版本也应用（修复被直接改写的本地行）；内容一致则跳过。
        local.apply(record, folder);
        applied++;
        landed = true;
      } else {
        skipped++;
      }
      if (landed && tombstone != null) {
        // 入站记录更新于本地墓碑：落地并撤下墓碑。
        tombstonesByKey.remove(tombstoneKey);
        clearedTombstones.add(tombstoneKey);
      }
    }

    // 3) 曲目（所属列表不存在则跳过；新行沿用远端版本）。
    final newTracks = <LibrarySyncPlaylistTrackState>[];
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
      final trackKey = (
        SyncCategory.playlistTracks.name,
        SyncRecordKeys.playlistTrack(playlistSyncId, sourceKey, songId),
      );
      final tombstone = tombstonesByKey[trackKey];
      if (tombstone != null && !record.version.isNewerThan(tombstone.version)) {
        skipped++;
        continue;
      }
      final playlistId = playlist.id;
      final key = (playlistId, sourceKey, songId);
      final existing = tracksByKey[key];
      var landed = false;
      if (existing == null) {
        final state = LibrarySyncPlaylistTrackState.fresh(
          playlistId: playlistId,
          record: record,
        );
        tracksByKey[key] = state;
        newTracks.add(state);
        applied++;
        landed = true;
      } else if (record.version.isNewerThan(existing.version) ||
          (!record.version.isOlderThan(existing.version) &&
              !existing.matches(record))) {
        existing.apply(record);
        applied++;
        landed = true;
      } else {
        skipped++;
      }
      if (landed && tombstone != null) {
        tombstonesByKey.remove(trackKey);
        clearedTombstones.add(trackKey);
      }
    }

    // 落库：墓碑 → 旧列表/曲目删除 → 新列表 + 回查 id → 列表更新 → 曲目。
    final tombstoneUpserts = <LibrarySyncTombstoneState>[];
    final seenTombstones = <(String, String)>{};
    for (final key in adoptedTombstones) {
      if (!seenTombstones.add(key)) continue;
      final state = tombstonesByKey[key];
      if (state != null) tombstoneUpserts.add(state);
    }
    if (tombstoneUpserts.isNotEmpty) {
      await _writeRemoteTombstones(db, [
        for (final state in tombstoneUpserts)
          (
            category: state.category,
            key: state.key,
            version: state.version,
            deletedAt: state.deletedAt,
          ),
      ]);
    }
    if (clearedTombstones.isNotEmpty) {
      await _clearTombstones(db, clearedTombstones);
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
              playlistId: tempPlaylistIds[state.playlistId] ?? state.playlistId,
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
  return (applied: applied, skipped: skipped);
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

Future<void> _writeRemoteTombstones(
  MoliaDatabase db,
  List<({String category, String key, SyncVersion version, int deletedAt})>
  entries,
) async {
  for (final chunk in chunkedSync(entries)) {
    await db.batch((batch) {
      for (final entry in chunk) {
        batch.insert(
          db.syncTombstones,
          SyncTombstonesCompanion.insert(
            category: entry.category,
            key: entry.key,
            versionPhysical: entry.version.physical,
            versionCounter: Value(entry.version.counter),
            deviceId: Value(entry.version.deviceId),
            deletedAt: Value(entry.deletedAt),
          ),
          mode: InsertMode.insertOrReplace,
        );
      }
    });
  }
}

Future<void> _clearHistoryTombstones(
  MoliaDatabase db,
  Iterable<String> historyKeys,
) async {
  await _clearTombstones(db, [
    for (final key in historyKeys) (SyncCategory.history.name, key),
  ]);
}

Future<void> _clearTombstones(
  MoliaDatabase db,
  Iterable<(String, String)> categoryAndKeys,
) async {
  final byCategory = <String, List<String>>{};
  for (final (category, key) in categoryAndKeys) {
    byCategory.putIfAbsent(category, () => []).add(key);
  }
  for (final entry in byCategory.entries) {
    for (final chunk in chunkedSync(
      entry.value,
      size: syncSqlSingleColumnChunkSize,
    )) {
      await (db.delete(
        db.syncTombstones,
      )..where((t) => t.category.equals(entry.key) & t.key.isIn(chunk))).go();
    }
  }
}

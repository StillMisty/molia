/// 听歌统计同步应用的批量实现：批量预读 → 内存 LWW / 同版本比较 → 批量写。
///
/// 单事务内完成；返回落地 / 跳过计数与落地事件行 id（仅小批量落地时解析，
/// 供导出缓存增量刷新）。状态类与 SQL 细节收在这里，store 只做缓存与广播。
library;

import 'package:drift/drift.dart';

import '../../domain/models/device_sync.dart';
import '../../domain/ports/statistics_sync_store.dart';
import '../molia_database.dart';
import '../stats_payload_codec.dart';
import 'sql_chunks.dart';

/// 批量应用远端统计事件（单事务，语义与逐行合并一致）。
///
/// - 无效记录（缺键 / 缺结束时间 / 本地下载曲目）先跳过；
/// - 内容行按内容时间取新（`updatedAt >=`），载荷缺省不覆盖已有 raw；
/// - 事件按 `syncKey` 做版本三元组比较，同版本内容不同则修复；
/// - 落地行数 > 64 时不回查新事件 id（调用方走导出缓存整体失效）；
/// - [contentChanged] 表示内容行插入或导出相关字段（元数据 / raw）实际变化，
///   [changedTrackIds] 是其中已存在的内容行 id（供导出缓存判断是否陈旧）。
Future<
  ({
    int applied,
    int skipped,
    List<int> appliedIds,
    bool contentChanged,
    Set<int> changedTrackIds,
  })
>
applyStatisticsSyncEventsBatch(
  MoliaDatabase db,
  List<StatisticsSyncEvent> events,
) async {
  if (events.isEmpty) {
    return (
      applied: 0,
      skipped: 0,
      appliedIds: const <int>[],
      contentChanged: false,
      changedTrackIds: const <int>{},
    );
  }
  var applied = 0;
  var skipped = 0;
  var appliedIds = <int>[];
  var contentChanged = false;
  final changedTrackIds = <int>{};

  // 本地下载曲目的事件不落地（对端文件在本机不存在）；损坏记录
  // （缺键 / 缺结束时间）同样跳过。先在事务外筛出有效记录。
  final valid = <StatisticsSyncEvent>[];
  for (final event in events) {
    if (event.syncKey.isEmpty || event.endedAt == null || event.isLocal) {
      skipped++;
      continue;
    }
    valid.add(event);
  }
  if (valid.isEmpty) {
    return (
      applied: 0,
      skipped: skipped,
      appliedIds: const <int>[],
      contentChanged: false,
      changedTrackIds: const <int>{},
    );
  }

  await db.transaction(() async {
    // 1) 内容行批量预读 + 顺序归并（内容时间取新，载荷缺省不覆盖）。
    final trackPairs = <(String, String)>{
      for (final event in valid) (event.sourceKey, event.songId),
    };
    final trackStates = <(String, String), _SyncPlayTrackState>{};
    for (final chunk in chunkedSync(trackPairs.toList())) {
      final rows = await db
          .customSelect(
            'SELECT id, sourceKey, songId, title, artist, album, coverUrl, '
            'durationMs, raw, updatedAt FROM play_tracks '
            'WHERE (sourceKey, songId) IN (VALUES '
            '${sqlTuplePlaceholders(chunk.length, 2)})',
            variables: _pairVariables(chunk),
          )
          .get();
      for (final row in rows) {
        final data = row.data;
        final sourceKey = data['sourceKey'] as String;
        final songId = data['songId'] as String;
        trackStates[(sourceKey, songId)] = _SyncPlayTrackState.existing(
          id: (data['id'] as num).toInt(),
          sourceKey: sourceKey,
          songId: songId,
          title: data['title'] as String? ?? '',
          artist: data['artist'] as String? ?? '',
          album: data['album'] as String? ?? '',
          coverUrl: data['coverUrl'] as String?,
          durationMs: (data['durationMs'] as num?)?.toInt(),
          raw: data['raw'],
          updatedAt: (data['updatedAt'] as num).toInt(),
        );
      }
    }
    for (final event in valid) {
      final key = (event.sourceKey, event.songId);
      final payload = event.raw.isEmpty ? null : event.raw;
      final state = trackStates[key];
      if (state == null) {
        trackStates[key] = _SyncPlayTrackState.fresh(
          sourceKey: event.sourceKey,
          songId: event.songId,
          title: event.title,
          artist: event.artist,
          album: event.album,
          coverUrl: event.coverUrl,
          durationMs: event.durationMs,
          payload: payload,
          updatedAt: event.startedAt,
        );
        contentChanged = true;
      } else if (event.startedAt >= state.updatedAt) {
        state.apply(
          title: event.title,
          artist: event.artist,
          album: event.album,
          coverUrl: event.coverUrl,
          durationMs: event.durationMs,
          payload: payload,
          updatedAt: event.startedAt,
        );
        if (state.contentChanged) {
          contentChanged = true;
          if (!state.isNew && state.id != null) {
            changedTrackIds.add(state.id!);
          }
        }
      }
    }

    // 2) 事件行批量预读 + 顺序 LWW / 同版本内容比较。
    final syncKeys = <String>{for (final event in valid) event.syncKey};
    final eventStates = <String, _SyncPlayEventState>{};
    for (final chunk in chunkedSync(
      syncKeys.toList(),
      size: syncSqlSingleColumnChunkSize,
    )) {
      final rows = await db
          .customSelect(
            'SELECT id, syncKey, endedAt, listenedMs, maxPositionMs, '
            'endReason, originDeviceId, versionPhysical, versionCounter '
            'FROM play_events WHERE syncKey IN '
            '(${List.filled(chunk.length, '?').join(', ')})',
            variables: [for (final key in chunk) Variable<String>(key)],
          )
          .get();
      for (final row in rows) {
        final data = row.data;
        final state = _SyncPlayEventState.existing(
          id: (data['id'] as num).toInt(),
          syncKey: data['syncKey'] as String,
          endedAt: (data['endedAt'] as num?)?.toInt(),
          listenedMs: (data['listenedMs'] as num).toInt(),
          maxPositionMs: (data['maxPositionMs'] as num).toInt(),
          endReason: data['endReason'] as String?,
          originDeviceId: data['originDeviceId'] as String? ?? '',
          versionPhysical: (data['versionPhysical'] as num).toInt(),
          versionCounter: (data['versionCounter'] as num).toInt(),
        );
        eventStates[state.syncKey] = state;
      }
    }

    var nextTempId = -1;
    final tempToSyncKey = <int, String>{};
    final appliedIdsTemp = <int>[];
    for (final event in valid) {
      final endedAt = event.endedAt!;
      final existing = eventStates[event.syncKey];
      if (existing == null) {
        final tempId = nextTempId--;
        eventStates[event.syncKey] = _SyncPlayEventState.fresh(
          id: tempId,
          syncKey: event.syncKey,
          trackKey: (event.sourceKey, event.songId),
          startedAt: event.startedAt,
          endedAt: endedAt,
          listenedMs: event.listenedMs,
          maxPositionMs: event.maxPositionMs,
          endReason: event.endReason,
          originDeviceId: event.version.deviceId,
          versionPhysical: event.version.physical,
          versionCounter: event.version.counter,
        );
        tempToSyncKey[tempId] = event.syncKey;
        appliedIdsTemp.add(tempId);
        applied++;
      } else if (event.version.isNewerThan(existing.syncVersion) ||
          (!event.version.isOlderThan(existing.syncVersion) &&
              !existing.matches(
                endedAt: endedAt,
                listenedMs: event.listenedMs,
                maxPositionMs: event.maxPositionMs,
                endReason: event.endReason,
              ))) {
        // 同版本也应用（修复被直接改写的本地事件行）；内容一致则跳过。
        existing.applyEvent(
          endedAt: endedAt,
          listenedMs: event.listenedMs,
          maxPositionMs: event.maxPositionMs,
          endReason: event.endReason,
          version: event.version,
        );
        appliedIdsTemp.add(existing.id);
        applied++;
      } else {
        skipped++;
      }
    }

    // 3) 批量落库：新内容行 → 回查新内容 id → 内容更新 → 新事件 → 事件更新。
    final newTracks = [
      for (final state in trackStates.values)
        if (state.isNew) state,
    ];
    for (final chunk in chunkedSync(newTracks)) {
      await db.batch(
        (batch) => batch.insertAll(db.playTracks, [
          for (final state in chunk)
            PlayTracksCompanion.insert(
              sourceKey: state.sourceKey,
              songId: state.songId,
              title: Value(state.title),
              artist: Value(state.artist),
              album: Value(state.album),
              coverUrl: Value(state.coverUrl),
              durationMs: Value(state.durationMs),
              raw: Value(state.encodedRaw),
              updatedAt: state.updatedAt,
            ),
        ]),
      );
    }
    final updatedTracks = [
      for (final state in trackStates.values)
        if (!state.isNew && state.changed) state,
    ];
    for (final chunk in chunkedSync(updatedTracks)) {
      await db.batch((batch) {
        for (final state in chunk) {
          batch.update(
            db.playTracks,
            state.updateCompanion(),
            where: (t) => t.id.equals(state.id!),
          );
        }
      });
    }

    final newEvents = [
      for (final state in eventStates.values)
        if (state.isNew) state,
    ];
    if (newEvents.isNotEmpty) {
      // 新事件引用的新内容行需要回查自增 id。
      final neededNewTrackPairs = <(String, String)>{
        for (final event in newEvents)
          if (trackStates[event.trackKey!]!.isNew) event.trackKey!,
      };
      for (final chunk in chunkedSync(neededNewTrackPairs.toList())) {
        final rows = await db
            .customSelect(
              'SELECT id, sourceKey, songId FROM play_tracks '
              'WHERE (sourceKey, songId) IN (VALUES '
              '${sqlTuplePlaceholders(chunk.length, 2)})',
              variables: _pairVariables(chunk),
            )
            .get();
        for (final row in rows) {
          final data = row.data;
          final key = (data['sourceKey'] as String, data['songId'] as String);
          trackStates[key]?.id = (data['id'] as num).toInt();
        }
      }
      for (final chunk in chunkedSync(newEvents)) {
        await db.batch(
          (batch) => batch.insertAll(db.playEvents, [
            for (final state in chunk)
              PlayEventsCompanion.insert(
                trackId: trackStates[state.trackKey!]!.id!,
                startedAt: state.startedAt,
                endedAt: Value(state.endedAt),
                listenedMs: Value(state.listenedMs),
                maxPositionMs: Value(state.maxPositionMs),
                endReason: Value(state.endReason),
                syncKey: state.syncKey,
                originDeviceId: Value(state.originDeviceId),
                versionPhysical: Value(state.versionPhysical),
                versionCounter: Value(state.versionCounter),
              ),
          ]),
        );
      }
    }
    final updatedEvents = [
      for (final state in eventStates.values)
        if (!state.isNew && state.changed) state,
    ];
    for (final chunk in chunkedSync(updatedEvents)) {
      await db.batch((batch) {
        for (final state in chunk) {
          batch.update(
            db.playEvents,
            PlayEventsCompanion(
              endedAt: Value(state.endedAt),
              listenedMs: Value(state.listenedMs),
              maxPositionMs: Value(state.maxPositionMs),
              endReason: Value(state.endReason),
              versionPhysical: Value(state.versionPhysical),
              versionCounter: Value(state.versionCounter),
            ),
            where: (t) => t.id.equals(state.id),
          );
        }
      });
    }

    // 新事件 id 仅用于小批量落地后的导出缓存增量刷新；大批量走整表失效。
    if (applied <= 64) {
      final newEventIds = <String, int>{};
      if (newEvents.isNotEmpty) {
        final newSyncKeys = [for (final state in newEvents) state.syncKey];
        for (final chunk in chunkedSync(
          newSyncKeys,
          size: syncSqlSingleColumnChunkSize,
        )) {
          final rows = await db
              .customSelect(
                'SELECT id, syncKey FROM play_events WHERE syncKey IN '
                '(${List.filled(chunk.length, '?').join(', ')})',
                variables: [for (final key in chunk) Variable<String>(key)],
              )
              .get();
          for (final row in rows) {
            final data = row.data;
            newEventIds[data['syncKey'] as String] = (data['id'] as num)
                .toInt();
          }
        }
      }
      appliedIds = [
        for (final id in appliedIdsTemp)
          id >= 0 ? id : newEventIds[tempToSyncKey[id]]!,
      ];
    }
  });
  return (
    applied: applied,
    skipped: skipped,
    appliedIds: appliedIds,
    contentChanged: contentChanged,
    changedTrackIds: changedTrackIds,
  );
}

List<Variable<Object>> _pairVariables(List<(String, String)> pairs) => [
  for (final pair in pairs) ...[
    Variable<String>(pair.$1),
    Variable<String>(pair.$2),
  ],
];

/// 同步应用时的内存曲目内容状态（批量预读 → 顺序归并 → 批量写）。
class _SyncPlayTrackState {
  _SyncPlayTrackState.existing({
    required this.id,
    required this.sourceKey,
    required this.songId,
    required this.title,
    required this.artist,
    required this.album,
    required this.coverUrl,
    required this.durationMs,
    required Object? raw,
    required this.updatedAt,
  }) : isNew = false,
       changed = false,
       pendingRaw = null,
       rawTouched = false,
       currentRawPayload = decodeStatsPayload(raw),
       contentChanged = false;

  _SyncPlayTrackState.fresh({
    required this.sourceKey,
    required this.songId,
    required this.title,
    required this.artist,
    required this.album,
    required this.coverUrl,
    required this.durationMs,
    required String? payload,
    required this.updatedAt,
  }) : id = null,
       isNew = true,
       changed = true,
       pendingRaw = payload,
       rawTouched = true,
       currentRawPayload = payload ?? '',
       contentChanged = true;

  int? id;
  final String sourceKey;
  final String songId;
  final bool isNew;
  String title;
  String artist;
  String album;
  String? coverUrl;
  int? durationMs;
  String? pendingRaw;
  bool rawTouched;
  String currentRawPayload;
  bool contentChanged;
  int updatedAt;
  bool changed;

  void apply({
    required String title,
    required String artist,
    required String album,
    required String? coverUrl,
    required int? durationMs,
    required String? payload,
    required int updatedAt,
  }) {
    if (this.title != title ||
        this.artist != artist ||
        this.album != album ||
        this.coverUrl != coverUrl ||
        this.durationMs != durationMs) {
      contentChanged = true;
    }
    this.title = title;
    this.artist = artist;
    this.album = album;
    this.coverUrl = coverUrl;
    this.durationMs = durationMs;
    if (payload != null) {
      if (payload != currentRawPayload) contentChanged = true;
      currentRawPayload = payload;
      pendingRaw = payload;
      rawTouched = true;
    }
    this.updatedAt = updatedAt;
    changed = true;
  }

  Uint8List? get encodedRaw =>
      rawTouched && pendingRaw != null ? encodeStatsPayload(pendingRaw!) : null;

  PlayTracksCompanion updateCompanion() => PlayTracksCompanion(
    title: Value(title),
    artist: Value(artist),
    album: Value(album),
    coverUrl: Value(coverUrl),
    durationMs: Value(durationMs),
    raw: rawTouched ? Value(encodedRaw) : const Value.absent(),
    updatedAt: Value(updatedAt),
  );
}

/// 同步应用时的内存事件状态（同批重复 syncKey 也按顺序折叠）。
class _SyncPlayEventState {
  _SyncPlayEventState.existing({
    required this.id,
    required this.syncKey,
    required this.endedAt,
    required this.listenedMs,
    required this.maxPositionMs,
    required this.endReason,
    required this.originDeviceId,
    required this.versionPhysical,
    required this.versionCounter,
  }) : isNew = false,
       changed = false,
       trackKey = null,
       startedAt = 0;

  _SyncPlayEventState.fresh({
    required this.id,
    required this.syncKey,
    required this.trackKey,
    required this.startedAt,
    required this.endedAt,
    required this.listenedMs,
    required this.maxPositionMs,
    required this.endReason,
    required this.originDeviceId,
    required this.versionPhysical,
    required this.versionCounter,
  }) : isNew = true,
       changed = true;

  final int id;
  final String syncKey;
  final bool isNew;
  final (String, String)? trackKey;
  final int startedAt;
  int? endedAt;
  int listenedMs;
  int maxPositionMs;
  String? endReason;
  final String originDeviceId;
  int versionPhysical;
  int versionCounter;
  bool changed;

  SyncVersion get syncVersion => SyncVersion(
    physical: versionPhysical,
    counter: versionCounter,
    deviceId: originDeviceId,
  );

  bool matches({
    required int endedAt,
    required int listenedMs,
    required int maxPositionMs,
    required String? endReason,
  }) =>
      this.endedAt == endedAt &&
      this.listenedMs == listenedMs &&
      this.maxPositionMs == maxPositionMs &&
      this.endReason == endReason;

  void applyEvent({
    required int endedAt,
    required int listenedMs,
    required int maxPositionMs,
    required String? endReason,
    required SyncVersion version,
  }) {
    this.endedAt = endedAt;
    this.listenedMs = listenedMs;
    this.maxPositionMs = maxPositionMs;
    this.endReason = endReason;
    versionPhysical = version.physical;
    versionCounter = version.counter;
    changed = true;
  }
}

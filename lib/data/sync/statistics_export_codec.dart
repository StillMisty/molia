/// 听歌统计导出的纯数据解码：查询行 → 类型化事件 / 曲目载荷 / 导出列表。
///
/// 为什么单独成模块：导出整库事件时要逐行 gunzip + UTF-8 解码，20k 行
/// 在 UI isolate 上明显阻塞。纯函数只接触行里的基本类型与字节，不发
/// Drift / SharedPreferences / 平台通道请求：主 isolate 读出查询行后把
/// 普通 Map / 字节送进后台 isolate 解码，结果再原样返回；小数据回退 /
/// 单测也走同一实现，口径不会分叉。
library;

import 'dart:isolate';

import '../../domain/models/device_sync.dart';
import '../../domain/ports/statistics_sync_store.dart';
import '../stats_payload_codec.dart';

/// 查询行 → 类型化事件（载荷默认解码为 JSON 文本；导出缓存传空串占位）。
///
/// 查询行的列名与 `playEventTrackSelect` 一致；未知 / 缺列按空值处理，
/// 与导入远端记录时的宽容解析一致。
StatisticsSyncEvent statisticsEventFromRow(
  Map<String, Object?> row, {
  required String syncKey,
  String? raw,
}) => StatisticsSyncEvent(
  syncKey: syncKey,
  version: SyncVersion(
    physical: (row['versionPhysical'] as num?)?.toInt() ?? 0,
    counter: (row['versionCounter'] as num?)?.toInt() ?? 0,
    deviceId: row['originDeviceId'] as String? ?? '',
  ),
  sourceKey: row['sourceKey'] as String? ?? '',
  songId: row['songId'] as String? ?? '',
  title: row['title'] as String? ?? '',
  artist: row['artist'] as String? ?? '',
  album: row['album'] as String? ?? '',
  coverUrl: row['coverUrl'] as String?,
  durationMs: (row['durationMs'] as num?)?.toInt(),
  raw: raw ?? decodeStatsPayload(row['raw']),
  startedAt: (row['startedAt'] as num?)?.toInt() ?? 0,
  endedAt: (row['endedAt'] as num?)?.toInt(),
  listenedMs: (row['listenedMs'] as num?)?.toInt() ?? 0,
  maxPositionMs: (row['maxPositionMs'] as num?)?.toInt() ?? 0,
  endReason: row['endReason'] as String?,
);

/// 导出缓存的一行：本机曲目行 id + 载荷仍为占位空串的事件。
class StatisticsExportRow {
  const StatisticsExportRow({required this.trackId, required this.event});

  /// 本机 `play_tracks.id`（仅用于按曲共享载荷，不进同步记录）。
  final int trackId;

  /// 事件本体；`raw` 留空，导出时按 [StatisticsExportSnapshot.payloads] 补齐。
  final StatisticsSyncEvent event;
}

/// 一次全量导出的纯数据结果（可跨 isolate 传递）。
class StatisticsExportSnapshot {
  const StatisticsExportSnapshot({
    required this.rows,
    required this.payloads,
    required this.exported,
  });

  /// 行 id → 缓存项。
  final Map<int, StatisticsExportRow> rows;

  /// 曲目行 id → 解码后的 JSON 载荷（空载荷不登记）。
  final Map<int, String> payloads;

  /// 最终对外事件（已过滤本地下载曲目、共享同一份按曲载荷引用）。
  final List<StatisticsSyncEvent> exported;
}

/// 把查询行解码为完整导出快照（纯函数；isolate 内外的唯一实现）。
StatisticsExportSnapshot buildStatisticsExportSnapshot(
  List<Map<String, Object?>> queryRows,
) {
  final payloads = <int, String>{};
  final rows = <int, StatisticsExportRow>{};
  for (final data in queryRows) {
    final id = (data['id'] as num?)?.toInt() ?? -1;
    final trackId = (data['trackId'] as num?)?.toInt() ?? -1;
    final payload = decodeStatsPayload(data['raw']);
    if (payload.isNotEmpty) payloads[trackId] = payload;
    rows[id] = StatisticsExportRow(
      trackId: trackId,
      event: statisticsEventFromRow(
        data,
        syncKey: data['syncKey'] as String? ?? '',
        raw: '',
      ),
    );
  }
  final exported = <StatisticsSyncEvent>[
    for (final entry in rows.values)
      if (!entry.event.isLocal)
        entry.event.withRaw(payloads[entry.trackId] ?? ''),
  ];
  return StatisticsExportSnapshot(
    rows: rows,
    payloads: payloads,
    exported: exported,
  );
}

/// 后台 isolate 解码整库查询行；闭包只捕获行数据，不捕获存储 / 数据库 /
/// 日志等不可发送或带生命周期的对象。
///
/// 空输入不启动 isolate。极少数宿主无法起 isolate 时回退同线程纯函数，
/// 结果一致（只影响那次的阻塞时机）。
Future<StatisticsExportSnapshot> buildStatisticsExportSnapshotInIsolate(
  List<Map<String, Object?>> queryRows,
) async {
  if (queryRows.isEmpty) {
    // 可变空映射：调用方会把它当作导出缓存继续增量写入。
    return StatisticsExportSnapshot(
      rows: <int, StatisticsExportRow>{},
      payloads: <int, String>{},
      exported: const <StatisticsSyncEvent>[],
    );
  }
  try {
    return await Isolate.run(
      () => buildStatisticsExportSnapshot(queryRows),
      debugName: 'molia-statistics-export',
    );
  } on Object {
    return buildStatisticsExportSnapshot(queryRows);
  }
}

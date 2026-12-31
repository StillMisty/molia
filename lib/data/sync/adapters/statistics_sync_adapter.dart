import '../../../domain/models/device_sync.dart';
import '../../../domain/ports/statistics_sync_store.dart';
import '../sync_adapter.dart';

/// 听歌统计适配器：类型化事件 ↔ `SyncRecord` 的薄映射。
///
/// 导出 / 合并语义与导出变更计数都在 [StatisticsSyncStore] 里；指纹缓存 /
/// fresh 绕过由 `ChangeDetectingAdapter` 装饰器统一拥有；适配器不感知
/// `play_events` 的列，也不直接依赖统计仓库。
///
/// append-only 事件 + clearAll 水位线：事件记录键 = `syncKey`（跨设备去重
/// 的唯一键），版本 = 发号器给的三元组（收尾时取号）；`endedAt`（何时结束）
/// 是内容时间、**不参与胜负判定**。pruneOldEvents 由接收侧按同一保留期与
/// 条数上限过滤旧事件；clearAll 以单例水位线记录传播删除语义。
class StatisticsSyncAdapter implements SyncRecordSource {
  StatisticsSyncAdapter({required this._store});

  final StatisticsSyncStore _store;

  @override
  Set<SyncCategory> get categories => const {SyncCategory.statistics};

  @override
  bool get ready => true;

  @override
  Future<Map<SyncCategory, List<SyncRecord>>> exportRecords() async {
    final events = await _store.syncExportEvents();
    final records = <SyncRecord>[
      for (final event in events)
        SyncRecord(
          key: event.syncKey,
          version: event.version,
          data: event.toData(),
        ),
    ];
    final clear = await _store.syncExportClearWatermark();
    if (clear != null) {
      records.add(
        SyncRecord(
          key: SyncRecordKeys.statisticsClearAllKey,
          version: clear.version,
          data: {'clearedAt': clear.clearedAt},
        ),
      );
    }
    return {SyncCategory.statistics: records};
  }

  @override
  Future<SyncApplyOutcome> apply(
    Map<SyncCategory, List<SyncRecord>> records,
  ) async {
    final events = <StatisticsSyncEvent>[];
    final clears = <StatisticsSyncClearWatermark>[];
    var skipped = 0;
    for (final record
        in records[SyncCategory.statistics] ?? const <SyncRecord>[]) {
      final clear = _parseClearWatermark(record);
      if (clear != null) {
        clears.add(clear);
        continue;
      }
      if (record.deleted || record.data == null) {
        skipped++;
        continue;
      }
      // 信封的键 / 版本是权威来源；data 里的版本列只用于自包含备份解析。
      final event = StatisticsSyncEvent.fromData(
        key: record.key,
        version: record.version,
        data: record.data!,
      );
      if (event == null) {
        skipped++;
        continue;
      }
      events.add(event);
    }
    var applied = 0;
    // clearAll 水位线先于同批事件应用：同批携带的旧事件会按水位线被过滤。
    for (final clear in clears) {
      final result = await _store.syncApplyClearWatermark(clear);
      applied += result.applied;
      skipped += result.skipped;
    }
    final result = await _store.syncApplyEvents(events);
    return SyncApplyOutcome(
      applied: result.applied + applied,
      skipped: result.skipped + skipped,
    );
  }

  static StatisticsSyncClearWatermark? _parseClearWatermark(SyncRecord record) {
    if (record.deleted || record.key != SyncRecordKeys.statisticsClearAllKey) {
      return null;
    }
    final raw = record.data?['clearedAt'];
    if (raw is! num) return null;
    return StatisticsSyncClearWatermark(
      version: record.version,
      clearedAt: raw.toInt(),
    );
  }
}

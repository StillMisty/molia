/// 设备本地缓存目录（cache catalog）的条目模型。
///
/// 记录每个缓存分区里**实际落盘**的物理条目（文件名、字节数、状态、时间）：
/// 它是音频缓存查询的主来源，替代每次全目录列举；与展示用的
/// `local_cache_index` 不同，这里只表达「磁盘上有什么」，不保存曲目元数据。
/// 属于设备本地派生数据，不参与同步、备份与同步日志。
library;

/// 缓存分区标识（与 `CachePartition.name` 及缓存目录一一对应）。
abstract final class CacheCatalogPartitions {
  static const String audio = 'audio';
  static const String lyrics = 'lyrics';
  static const String artwork = 'artwork';
}

/// 缓存条目的写入状态。
enum CacheEntryState {
  /// 仍在校验 / 扫描中的条目（半成品或尚未确认完整）。
  writing,

  /// 已确认完整可用的缓存文件。
  ready,
}

/// 一条物理缓存条目。
class CacheCatalogEntry {
  const CacheCatalogEntry({
    required this.partition,
    required this.fileName,
    required this.bytes,
    required this.state,
    required this.createdAt,
    required this.lastAccessAt,
    this.sourceKey,
    this.songId,
    this.quality,
  });

  /// 分区（见 [CacheCatalogPartitions]）。
  final String partition;

  /// 分区目录内的文件名（或相对路径，统一用 `/` 分隔）。
  final String fileName;

  /// 物理文件字节数；writing 条目为当前已观测大小（未知时为 0）。
  final int bytes;

  /// 写入 / 就绪状态。
  final CacheEntryState state;

  /// 条目首次登记时间（毫秒时间戳）。
  final int createdAt;

  /// 最近访问时间（毫秒时间戳，LRU 与审计参考）。
  final int lastAccessAt;

  /// 写入 / 完成时已知的曲目身份（可选，便于按曲目查询）。
  final String? sourceKey;
  final String? songId;
  final String? quality;

  /// 唯一键：`partition + fileName`。
  String get key => '$partition:$fileName';

  CacheCatalogEntry copyWith({
    int? bytes,
    CacheEntryState? state,
    int? createdAt,
    int? lastAccessAt,
    String? sourceKey,
    String? songId,
    String? quality,
  }) => CacheCatalogEntry(
    partition: partition,
    fileName: fileName,
    bytes: bytes ?? this.bytes,
    state: state ?? this.state,
    createdAt: createdAt ?? this.createdAt,
    lastAccessAt: lastAccessAt ?? this.lastAccessAt,
    sourceKey: sourceKey ?? this.sourceKey,
    songId: songId ?? this.songId,
    quality: quality ?? this.quality,
  );

  @override
  bool operator ==(Object other) =>
      other is CacheCatalogEntry &&
      other.partition == partition &&
      other.fileName == fileName &&
      other.bytes == bytes &&
      other.state == state &&
      other.createdAt == createdAt &&
      other.lastAccessAt == lastAccessAt &&
      other.sourceKey == sourceKey &&
      other.songId == songId &&
      other.quality == quality;

  @override
  int get hashCode => Object.hash(
    partition,
    fileName,
    bytes,
    state,
    createdAt,
    lastAccessAt,
    sourceKey,
    songId,
    quality,
  );

  @override
  String toString() =>
      'CacheCatalogEntry($partition/$fileName, $bytes B, ${state.name})';
}

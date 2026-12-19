/// 统一缓存子系统的公共类型（分区 / 用量 / 存储抽象）。
///
/// 独立成文件，避免 `CacheService` 与 `dart:io` 存储实现
/// （`cache_storage_io.dart`）之间形成循环依赖，`dart:io` 也不会泄漏到
/// 策略层。
library;

/// 缓存分区：音频 / 歌词 / 封面。
enum CachePartition {
  /// 音频边播边缓存（持久目录，LRU 按文件 mtime 淘汰）。
  audio,

  /// 歌词缓存（生产组合根启用文件后端：单条 JSON 文件；默认实例仍走
  /// prefs；TTL 从策略读取）。
  lyrics,

  /// 封面缓存（flutter_cache_manager 持久文件 + 策略 sweep）。
  artwork,
}

/// 音频缓存半成品：just_audio `LockCachingAudioSource` 边下载边写 `*.part`，
/// 整个文件落盘后才原子改名成正式缓存名（同 `downloadPartSuffix` 约定）。
const String audioCachePartSuffix = '.part';

/// 字节预取半成品后缀（见 `audio_predownload_io.dart`）：与 just_audio 的
/// [audioCachePartSuffix] 分开，避免两边清理互相误删正在写的文件。
const String audioCachePredownloadSuffix = '.predl';

/// MIME 边车后缀：just_audio 记录原始 Content-Type（`*.mime`），不是音频数据。
const String audioCacheMimeSuffix = '.mime';

/// 分区用量：字节数 + 条目数。
class CacheUsage {
  const CacheUsage({required this.bytes, required this.count});

  /// 占用字节数（歌词为 JSON 文件字节数；prefs 后端按 UTF-8 计）。
  final int bytes;

  /// 条目数（音频/封面为文件数；歌词为当前后端的条目数）。
  final int count;

  static const CacheUsage zero = CacheUsage(bytes: 0, count: 0);

  CacheUsage operator +(CacheUsage other) =>
      CacheUsage(bytes: bytes + other.bytes, count: count + other.count);

  @override
  bool operator ==(Object other) =>
      other is CacheUsage && other.bytes == bytes && other.count == count;

  @override
  int get hashCode => Object.hash(bytes, count);

  @override
  String toString() => 'CacheUsage(bytes: $bytes, count: $count)';
}

/// 删除 / 清理的结果：实际删除的用量 + 因活动写入被跳过的文件数。
///
/// [skipped] 包含 `protectAge` 兜底与显式租约保护跳过的全部文件；
/// [protectedSkipped] 单独记录其中被活跃租约保护的数量，调用方不必把
/// 「播放中暂不能删」误报成「本来没缓存」。
class CacheDeleteResult {
  const CacheDeleteResult({
    this.deleted = CacheUsage.zero,
    this.skipped = 0,
    this.protectedSkipped = 0,
  });

  final CacheUsage deleted;
  final int skipped;
  final int protectedSkipped;

  @override
  bool operator ==(Object other) =>
      other is CacheDeleteResult &&
      other.deleted == deleted &&
      other.skipped == skipped &&
      other.protectedSkipped == protectedSkipped;

  @override
  int get hashCode => Object.hash(deleted, skipped, protectedSkipped);

  @override
  String toString() =>
      'CacheDeleteResult($deleted, skipped: $skipped, '
      'protectedSkipped: $protectedSkipped)';
}

/// 清理时的活动路径保护端口（由 `CacheLeaseRegistry` 实现）。
abstract interface class CachePathProtection {
  /// [filePath] 本身或其条目（去掉 `.part` / `.predl` / `.mime`）是否活跃。
  bool isProtected(String filePath);

  /// 当前受保护条目路径的快照（规范化后的主文件路径）。
  ///
  /// 淘汰扫描在短命 isolate 中执行，必须先把保护集合作为可发送基础类型
  /// 传进去，不能在子 isolate 里回调主 isolate 的注册表。
  Set<String> snapshotProtectedPaths();
}

/// 封面策略 sweep 的结果：删除数 + 扫描后存活文件集合。
///
/// [remainingRelativePaths] 让调用方（`ArtworkCache`）一次目录扫描就能对齐
/// 索引，不必再对每条索引逐文件 `exists()`；为 null 表示本次没有完整扫描
/// （目录不可用 / 扫描失败），调用方不能据此判断索引条目缺失。
class CacheSweepResult {
  const CacheSweepResult({this.deleted = 0, this.remainingRelativePaths});

  /// 实际删除的文件数。
  final int deleted;

  /// 扫描后仍存在的文件，相对缓存目录的路径。
  ///
  /// null = 本次 sweep 未完整扫描（目录不存在 / 根目录不可读 / 异常），
  /// 此时索引条目是否缺失未知，不能拿空集合当作「全部缺失」。
  final Set<String>? remainingRelativePaths;

  /// 未完成扫描（或执行失败）的 sweep：调用方只能走逐条探测的兜底。
  static const CacheSweepResult failed = CacheSweepResult();

  @override
  String toString() =>
      'CacheSweepResult(deleted: $deleted, '
      'remaining: ${remainingRelativePaths?.length})';
}

/// 可选的文件元数据读取能力：目录列举之外，完成事件只需读取单个文件的
/// 大小即可更新缓存目录，不必再扫整个缓存目录。
///
/// 仅 IO 存储实现；测试假件未实现时调用方回退 `listFiles` 或显式字节数。
abstract interface class CacheFileStatSource {
  /// 文件字节数；文件不存在 / 读取失败返回 null。
  Future<int?> fileSize(String path);
}

/// 分区存储抽象：策略/统计逻辑（[CacheService]）与平台文件操作解耦。
///
/// IO 实现走 `path_provider` + `dart:io`（`cache_storage_io.dart`）；
/// 目录解析失败时各方法返回 null / 空结果，调用方按「不可用」处理。
abstract class CacheStorage {
  /// 音频持久缓存目录；平台不可用时返回 null。
  Future<String?> audioCacheDir();

  /// 封面持久缓存目录；平台不可用时返回 null。
  Future<String?> artworkCacheDir();

  /// 设备存储总容量（字节）；平台不支持或查询失败时返回 null。
  ///
  /// 默认音频缓存上限的输入（设备容量 ÷ 128，见 `CacheService`）；
  /// 只读一次即可，容量在同一台设备上不会频繁变化。
  Future<int?> totalSpaceBytes();

  /// 统计目录占用；目录不存在时返回 [CacheUsage.zero]。
  Future<CacheUsage> usage(String dirPath);

  /// 列举目录内的缓存文件（文件名 → 字节数）；目录不存在 / 不可读时返回空表。
  ///
  /// 一次目录枚举供「缓存曲目」列表按前缀匹配与状态探测复用（避免逐曲探测）。
  Future<Map<String, int>> listFiles(String dirPath);

  /// 删除目录内文件名满足 [test] 的文件，返回删除与跳过的数量。
  ///
  /// 只用于「按文件名特征清扫」（如启动时清理中断残留的半成品）；
  /// 按前缀删除走 [deleteMatching]。[protection] 命中的文件即使符合
  /// [test] 也跳过，不干扰正在写入的半成品。
  Future<CacheDeleteResult> deleteWhere(
    String dirPath, {
    required bool Function(String fileName) test,
    CachePathProtection? protection,
  });

  /// 删除目录内文件名以 [prefix] 开头的文件，返回删除与跳过的数量。
  ///
  /// [protection] 命中或 [protectAge] 内修改过的文件视为“正在写入”跳过
  /// （同 [enforceAudioLimit]：`LockCachingAudioSource` 边下载边写，删活动
  /// 文件会破坏本次播放 / 写入）。
  Future<CacheDeleteResult> deleteMatching(
    String dirPath, {
    required String prefix,
    Duration protectAge = Duration.zero,
    CachePathProtection? protection,
  });

  /// 删除目录内所有未受保护缓存文件（保留目录本身）；受保护文件跳过并计数。
  Future<CacheDeleteResult> clear(
    String dirPath, {
    CachePathProtection? protection,
  });

  /// 音频 LRU 淘汰：按文件 mtime 从旧到新删除，直到总量 <= [maxBytes]。
  ///
  /// [maxBytes] <= 0 表示不限制；[protection] 命中或 [protectAge] 内修改过
  /// 的文件跳过（`LockCachingAudioSource` 边下载边写，不能删活动文件）。
  /// 返回删除用量与跳过数量（含被租约保护的计数）。
  Future<CacheDeleteResult> enforceAudioLimit(
    String dirPath, {
    required int maxBytes,
    required Duration protectAge,
    CachePathProtection? protection,
  });

  /// 刷新缓存文件的最近访问时间（LRU 按真实访问淘汰）；失败不抛出。
  ///
  /// [modifiedAt] 供缓存模块用可注入时钟驱动，缺省写当前时间。
  Future<void> touch(String path, {DateTime? modifiedAt});

  /// 封面策略 sweep：先删 mtime 超过 [staleDays] 的文件，再按 mtime LRU
  /// 删到 [maxObjects] 以内。0 表示对应维度不限制。
  ///
  /// 正常扫描时返回删除数与存活文件相对路径（供索引对齐）；目录不存在 /
  /// 根目录不可读时 `remainingRelativePaths` 为 null（见 [CacheSweepResult]）。
  Future<CacheSweepResult> sweepArtwork(
    String dirPath, {
    required int maxObjects,
    required int staleDays,
  });
}

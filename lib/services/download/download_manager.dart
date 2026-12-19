/// 下载管理面的窄接口：管理页 / 本地数据页 / 分享弹层只依赖命令，不依赖
/// 具体服务实现。
///
/// 队列 / 提交日志 / 文件放置 / 记录装配仍只有 `DownloadService` 一份实现；
/// 本接口只把页面真正用到的命令收口，便于 widget 测试替换为小假件。记录读取
/// 不在这里：只读消费方直接依赖 `DownloadRecords`；文件维护（目录 / 清扫 /
/// 孤儿 / 补发布）也不在这里：见 [DownloadMaintenance]。
library;

import 'package:flutter/foundation.dart';

import '../../domain/models/download.dart';
import '../../domain/models/track.dart';
import '../../providers/snapshot_source.dart';
import 'download_queue.dart';

/// 重定位结果（UI 只按这些分支提示）。
///
/// 放在端口文件而不是实现文件：命令面 [DownloadManager.relocate] 的返回值
/// 属于契约，调用方不应为了一个枚举 import 整个 `DownloadService`。
enum LocalRelocateResult {
  relocated,

  /// 后缀不在音频集合内。
  unsupportedFormat,

  /// 新路径不存在 / 不可读。
  fileMissing,
}

/// 管理面对 UI 暴露的不可变快照：能力位 / 就绪态 + 按状态分组的任务结构。
///
/// 任务进度属于 [DownloadTask.progressListenable]，不会让本快照跟着 tick。
@immutable
class DownloadManagerState {
  /// 任务分组在构造时冻结：实现可以每次现建列表，消费方不得改写快照。
  DownloadManagerState({
    required this.supported,
    required this.publisherSupported,
    required this.notificationsSupported,
    required this.initialized,
    required DownloadTaskGroups taskGroups,
  }) : taskGroups = (
         running: List<DownloadTask>.unmodifiable(taskGroups.running),
         queued: List<DownloadTask>.unmodifiable(taskGroups.queued),
         paused: List<DownloadTask>.unmodifiable(taskGroups.paused),
         failed: List<DownloadTask>.unmodifiable(taskGroups.failed),
       );

  /// 下载目录是否可用。
  final bool supported;

  /// 是否支持发布公共 Downloads 副本（仅 Android）。
  final bool publisherSupported;

  /// 是否支持系统下载通知（仅 Android）。
  final bool notificationsSupported;

  /// 下载记录是否已加载。
  final bool initialized;

  /// 按状态分组的音频任务（运行 / 等待 / 暂停 / 失败）。
  final DownloadTaskGroups taskGroups;

  /// 从实现（`DownloadService`）取当前能力位与任务结构。
  factory DownloadManagerState.of(DownloadManager manager) =>
      DownloadManagerState(
        supported: manager.supported,
        publisherSupported: manager.publisherSupported,
        notificationsSupported: manager.notificationsSupported,
        initialized: manager.initialized,
        taskGroups: manager.taskGroups,
      );
}

/// 下载命令面（由 `DownloadService` 实现）。
///
/// 快照只承载能力位 / 就绪状态与任务结构；下载进度属于任务自身
/// （[DownloadTask]），命令调用方直接持有实现实例。
abstract class DownloadManager implements SnapshotSource<DownloadManagerState> {
  /// 下载目录是否可用（无文件系统 / 目录解析失败时为 false）。
  bool get supported;

  /// 是否支持发布公共 Downloads 副本（仅 Android）。
  bool get publisherSupported;

  /// 是否支持系统下载通知（仅 Android）。
  bool get notificationsSupported;

  /// 下载记录是否已加载（依赖记录的命令会自行等待 [ready]）。
  bool get initialized;

  /// 记录加载完成的信号。
  Future<void> get ready;

  /// 加载已有下载记录并探测存储可用性（幂等）。
  Future<void> init();

  /// 按状态分组的音频任务（运行 / 等待 / 暂停 / 失败）。
  DownloadTaskGroups get taskGroups;

  /// 当前曲目的音频任务（排队 / 运行 / 暂停 / 失败）；无任务返回 null。
  DownloadTask? taskForTrack(Track track);

  /// 重试失败任务。
  Future<void> retryTask(DownloadTask task);

  /// 恢复暂停任务（默认复用重试入队路径）。
  Future<void> resumeTask(DownloadTask task) => retryTask(task);

  /// 从失败 / 暂停区移除任务（不重试、不恢复）。
  void dismissTask(DownloadTask task);

  /// 取消当前曲目的下载（排队或运行中）。
  void cancelTrack(Track track);

  /// 下载音频（可同时带离线歌词 / 封面），完成后 Future 才结束。
  Future<void> download(
    Track track, {
    String? quality,
    bool includeLyrics = true,
    bool includeCover = true,
  });

  /// 入队音频下载并立即返回任务对象（不等待任务完成）。
  ///
  /// 请求层用它等待终态；[download] 是「入队并等完成」的便捷形态。
  /// 已有同 key 活动任务时返回队列里的那个任务。
  Future<DownloadTask> enqueueDownload(
    Track track, {
    String? quality,
    bool includeLyrics = true,
    bool includeCover = true,
  });

  /// 单独下载歌词。
  Future<void> downloadLyrics(Track track);

  /// 单独下载封面。
  Future<void> downloadCover(Track track);

  /// 批量下载候选（跳过本地 / 已下载 / 进行中）。
  List<({int index, Track track})> batchCandidates(Iterable<Track> tracks);

  /// 批量下载：先全部入队，再等待结果。
  Future<(int, int)> downloadBatch(
    Iterable<Track> tracks, {
    void Function(int enqueued)? onEnqueued,
  });

  /// 删除下载记录及其文件（本地导入只移除记录）。
  Future<void> delete(DownloadedTrack record);

  /// 导入本地音频文件（就地引用）。
  Future<(int, int)> importLocalFiles(Iterable<String> paths);

  /// 重定位缺失文件：只改路径 / 大小 / 修改时间并清除缺失状态。
  Future<LocalRelocateResult> relocate(DownloadedTrack record, String newPath);

  /// 显式「从文件刷新信息」：重读标签并覆盖展示元数据（扫描不会自动调用）。
  Future<DownloadedTrack?> refreshLocalMetadata(DownloadedTrack record);

  /// 缺省下载音质：偏好音质 × 曲目可用音质。
  String defaultQualityFor(Track track);
}

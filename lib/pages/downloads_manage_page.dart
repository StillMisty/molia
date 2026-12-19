/// 下载管理页：任务队列（运行 / 等待 / 暂停 / 失败重试）/ 批量下载 / 文件维护。
///
/// 从设置 › 数据与存储进入。口径：
/// - 有界并发调度（音频 / 分项分 lane、同曲目互斥），页面只展示可操作的
///   任务，**不展示已完成列表**（已完成在收藏 › 本地歌曲）；
/// - 批量下载只负责入队，页面不锁；失败音频任务留在失败区可重试；
/// - **不做断点续传**：平台直链多为一次性签名地址，重启只保留任务意图并
///   恢复为暂停任务，由用户点恢复后重新取链（平台说明在页面内保留）。
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../domain/models/library.dart';
import '../domain/models/smart_lists.dart';
import '../domain/models/track.dart';
import '../l10n/app_localizations.dart';
import '../providers/app_providers.dart';
import '../providers/library_collection_request.dart';
import '../providers/library_provider.dart';
import '../services/download/download_requests.dart';
import '../widgets/clamped_menu.dart';
import '../services/download/download_maintenance.dart';
import '../services/download/download_records.dart';
import '../services/local/local_library_service.dart';
import '../services/download/download_manager.dart';
import '../services/download/download_queue.dart';
import '../services/notification_service.dart';
import '../theme/m3e_context.dart';
import '../theme/motion_policy.dart';
import '../widgets/labels/download_failure_label.dart';
import '../widgets/labels/download_task_label.dart';
import '../widgets/labels/source_quality_label.dart';
import '../widgets/download_data_saver_guard.dart';
import '../widgets/icon_swap.dart';
import '../widgets/settings/settings_subpage.dart';
import '../widgets/settings/settings_tiles.dart';

/// 等待任务列表最多展示多少行，其余折叠成「还有 N 首等待中」。
const int _maxQueuedRows = 20;

class DownloadsManagePage extends ConsumerStatefulWidget {
  const DownloadsManagePage({super.key});

  @override
  ConsumerState<DownloadsManagePage> createState() =>
      _DownloadsManagePageState();
}

class _DownloadsManagePageState extends ConsumerState<DownloadsManagePage> {
  /// 维护动作（清扫 / 补发布 / 孤儿删除）单独占用，不影响下载操作。
  bool _busy = false;

  /// 等待队列超过首屏行数时，是否展开显示全部（默认折叠，避免长列表）。
  bool _showAllQueued = false;

  /// 下载根目录 Future：只在维护端口实例变化时重建，记录 / 任务变化不重新
  /// 解析。
  DownloadMaintenance? _rootMaintenance;
  Future<String?>? _rootPath;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final DownloadMaintenance? maintenance = ref.read(
      downloadMaintenanceProvider,
    );
    if (!identical(maintenance, _rootMaintenance)) {
      _rootMaintenance = maintenance;
      _rootPath = maintenance?.rootPath() ?? Future<String?>.value();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final DownloadManagerState? downloads = ref.watch(downloadManagerProvider);
    final DownloadManager? manager = ref.read(
      downloadManagerControllerProvider,
    );
    final DownloadMaintenance? maintenance = ref.read(
      downloadMaintenanceProvider,
    );
    final queueLength = ref.watch(
      playbackProvider.select((provider) => provider.snapshot.queue.length),
    );

    return SettingsSubPage(
      title: l10n.downloadsManageTitle,
      actions: [
        // 破坏性批量动作收进顶栏 ⋮：卡片里只留任务 / 维护本身。
        ClampedMenuEntries(
          key: const Key('downloadsOverflowMenu'),
          position: M3EMenuAnchorPosition.bottomEnd,
          anchorBuilder: (context, open) => M3EIconButton(
            key: const Key('downloadsOverflowButton'),
            variant: M3EIconButtonVariant.standard,
            icon: const Icon(Icons.more_vert_rounded),
            semanticLabel: l10n.settingsMoreActions,
            onPressed: open,
          ),
          onSelected: (value) {
            if (value == 'cancelAll' && manager != null) {
              unawaited(_cancelQueued(manager));
            } else if (value == 'cleanupOrphans' && maintenance != null) {
              unawaited(_cleanupOrphans(maintenance));
            }
          },
          entries: [
            M3EMenuEntry(
              label: l10n.downloadsCancelAll,
              value: 'cancelAll',
              leading: const Icon(Icons.playlist_remove_rounded),
              enabled:
                  !_busy &&
                  manager != null &&
                  downloads != null &&
                  downloads.taskGroups.queued.isNotEmpty,
              isDestructive: true,
            ),
            M3EMenuEntry(
              label: l10n.downloadsCleanupOrphans,
              value: 'cleanupOrphans',
              leading: const Icon(Icons.delete_sweep_rounded),
              enabled: !_busy && maintenance != null,
              isDestructive: true,
            ),
          ],
        ),
      ],
      children: [
        _buildTasksSection(l10n, downloads, manager),
        const SizedBox(height: kSettingsSectionSpacing),
        // 批量下载：当前队列（跳过已下载与本地曲目）。只入队，不阻塞页面。
        SettingsSectionCard(
          title: l10n.downloadsBatchSection,
          children: [
            SettingsNavTile(
              key: const Key('downloadsBatchQueueItem'),
              icon: Icons.playlist_add_rounded,
              title: l10n.downloadsBatchQueue,
              subtitle: l10n.downloadsBatchQueueSubtitle(queueLength),
              onTap:
                  downloads == null || !downloads.supported || queueLength == 0
                  ? null
                  : () {
                      final queue = ref
                          .read(playbackControllerProvider)
                          .snapshot
                          .queue;
                      unawaited(_batchDownload(queue));
                    },
            ),
            SettingsNavTile(
              key: const Key('downloadsBatchPlaylistItem'),
              icon: Icons.queue_music_rounded,
              title: l10n.downloadsBatchPlaylist,
              subtitle: l10n.downloadsBatchPlaylistSubtitle,
              onTap: downloads == null || !downloads.supported
                  ? null
                  : () => unawaited(_pickPlaylist()),
            ),
            SettingsInfoTile(
              icon: Icons.info_rounded,
              title: l10n.downloadsNoResume,
              subtitle: '',
            ),
          ],
        ),
        const SizedBox(height: kSettingsSectionSpacing),
        // 文件维护：半成品清扫 + 孤儿文件回收 + 下载目录展示。
        SettingsSectionCard(
          title: l10n.downloadsMaintenanceSection,
          children: [
            SettingsNavTile(
              key: const Key('downloadsCleanupPartsItem'),
              icon: Icons.cleaning_services_rounded,
              title: l10n.downloadsCleanupParts,
              subtitle: l10n.downloadsCleanupPartsSubtitle,
              onTap: _busy || maintenance == null
                  ? null
                  : () => unawaited(_cleanupParts(maintenance)),
            ),
            // 公共目录补发布只在 Android 有语义（其余平台下载根目录本身
            // 就是公共目录）。
            if (downloads?.publisherSupported ?? false)
              SettingsNavTile(
                key: const Key('downloadsPublishPublicItem'),
                icon: Icons.public_rounded,
                title: l10n.downloadsPublishPublic,
                subtitle: l10n.downloadsPublishPublicSubtitle,
                onTap: _busy || maintenance == null
                    ? null
                    : () => unawaited(_publishPublic(maintenance)),
              ),
            // 缺文件：只显示数量 + 检查入口（不恢复完整已完成列表）。
            Consumer(
              builder: (context, ref, _) {
                final DownloadRecordsState records = ref.watch(
                  downloadRecordsProvider,
                );
                return SettingsNavTile(
                  key: const Key('downloadsMissingFilesItem'),
                  icon: Icons.report_gmailerrorred_rounded,
                  title: l10n.localFileCheckFiles,
                  subtitle: l10n.missingFilesCount(records.missingCount),
                  onTap: _busy
                      ? null
                      : () => unawaited(_checkMissingFiles(l10n)),
                );
              },
            ),
            FutureBuilder<String?>(
              future: _rootPath,
              builder: (context, snapshot) => SettingsInfoTile(
                key: const Key('downloadsRootInfoItem'),
                icon: Icons.folder_rounded,
                title: l10n.downloadLocationInfo,
                subtitle: downloads?.supported == false
                    ? l10n.downloadLocationUnsupported
                    : snapshot.data ?? l10n.cacheUsageComputing,
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// 任务区随管理面快照重建（增删 / 状态），每行再单独订阅自己的进度。
  Widget _buildTasksSection(
    AppLocalizations l10n,
    DownloadManagerState? downloads,
    DownloadManager? manager,
  ) {
    if (downloads == null || manager == null) {
      return SettingsSectionCard(
        title: l10n.downloadsTasksSection,
        children: [
          SettingsInfoTile(
            key: const Key('downloadsTasksEmpty'),
            icon: Icons.check_circle_rounded,
            title: l10n.downloadsNoTasks,
            subtitle: '',
          ),
        ],
      );
    }
    final groups = downloads.taskGroups;
    final running = groups.running;
    final queued = groups.queued;
    final paused = groups.paused;
    final failed = groups.failed;
    final visibleQueued = _showAllQueued
        ? queued
        : queued.take(_maxQueuedRows).toList();
    final hiddenQueued = queued.length - visibleQueued.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSectionCard(
          title: l10n.downloadsTasksSection,
          children: [
            if (running.isEmpty && queued.isEmpty && paused.isEmpty)
              SettingsInfoTile(
                key: const Key('downloadsTasksEmpty'),
                icon: Icons.check_circle_rounded,
                title: l10n.downloadsNoTasks,
                subtitle: '',
              )
            else ...[
              for (final task in [...running, ...visibleQueued])
                _taskTile(l10n, manager, task),
              for (final task in paused) _pausedTile(l10n, manager, task),
              if (queued.length > _maxQueuedRows)
                SettingsTileRow(
                  key: const Key('downloadsWaitingToggle'),
                  icon: Icons.schedule_rounded,
                  // 收起态说「还有 N 首」；展开后总数已经全部铺在列表中，
                  // 标题改成「等待中 N 首」，不再重复「还有」的暗示。
                  title: _showAllQueued
                      ? l10n.downloadsWaitingTotal(queued.length)
                      : l10n.downloadsWaitingMore(hiddenQueued),
                  subtitle: _showAllQueued
                      ? l10n.downloadsWaitingCollapse
                      : l10n.downloadsWaitingShowAll,
                  onPressed: () =>
                      setState(() => _showAllQueued = !_showAllQueued),
                  trailing: IconSwap<bool>(
                    value: _showAllQueued,
                    builder: (context, expanded) => Icon(
                      expanded
                          ? Icons.expand_less_rounded
                          : Icons.expand_more_rounded,
                      size: kSettingsTileActionSize,
                      color: M3ETheme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
            ],
          ],
        ),
        if (failed.isNotEmpty) ...[
          const SizedBox(height: kSettingsSectionSpacing),
          SettingsSectionCard(
            title: l10n.downloadsFailedSection,
            children: [
              SettingsNavTile(
                key: const Key('downloadsRetryAllItem'),
                icon: Icons.refresh_rounded,
                title: l10n.downloadsRetryAll,
                subtitle: '',
                onTap: () => _retryAll(manager, failed),
              ),
              for (final task in failed) _failedTile(l10n, manager, task),
            ],
          ),
        ],
      ],
    );
  }

  /// 单条运行 / 等待任务：行内只订阅任务自身的状态，进度条再订阅进度通道。
  Widget _taskTile(
    AppLocalizations l10n,
    DownloadManager downloads,
    DownloadTask task,
  ) {
    return ListenableBuilder(
      listenable: task.changes,
      builder: (context, _) => ListenableBuilder(
        listenable: task.progressListenable,
        builder: (context, _) {
          final running = task.status == DownloadTaskStatus.running;
          final status = downloadTaskStatusLabel(l10n, task);
          final quality = task.quality.isEmpty
              ? ''
              : sourceQualityLabel(l10n, task.quality);
          return SettingsInfoTile(
            key: Key('downloadsTask_${task.key}'),
            icon: running ? Icons.downloading_rounded : Icons.schedule_rounded,
            title: task.track.title,
            subtitle: [
              status,
              quality,
            ].where((part) => part.isNotEmpty).join(' · '),
            progress: _taskProgress(context, task),
            trailing: M3EIconButton(
              key: Key('downloadsTaskCancel_${task.key}'),
              variant: M3EIconButtonVariant.standard,
              icon: const Icon(Icons.close_rounded),
              semanticLabel: l10n.downloadCancel,
              onPressed: _canCancel(task.status)
                  ? () => downloads.cancelTrack(task.track)
                  : null,
            ),
          );
        },
      ),
    );
  }

  /// 重启保留的暂停任务：状态「已暂停」+ 恢复 / 移除；恢复后才重新入队取链。
  Widget _pausedTile(
    AppLocalizations l10n,
    DownloadManager downloads,
    DownloadTask task,
  ) {
    return ListenableBuilder(
      listenable: task.changes,
      builder: (context, _) {
        final status = downloadTaskStatusLabel(l10n, task);
        final quality = task.quality.isEmpty
            ? ''
            : sourceQualityLabel(l10n, task.quality);
        return SettingsInfoTile(
          key: Key('downloadsTask_${task.key}'),
          icon: Icons.pause_circle_outline_rounded,
          title: task.track.title,
          subtitle: [
            status,
            quality,
          ].where((part) => part.isNotEmpty).join(' · '),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              M3EIconButton(
                key: Key('downloadsPausedResume_${task.key}'),
                variant: M3EIconButtonVariant.standard,
                icon: const Icon(Icons.play_arrow_rounded),
                semanticLabel: l10n.downloadsResume,
                onPressed: () =>
                    unawaited(_retryTask(downloads, task, notifyFailure: true)),
              ),
              M3EIconButton(
                key: Key('downloadsPausedRemove_${task.key}'),
                variant: M3EIconButtonVariant.standard,
                icon: const Icon(Icons.close_rounded),
                semanticLabel: l10n.downloadsRemove,
                onPressed: () => downloads.dismissTask(task),
              ),
            ],
          ),
        );
      },
    );
  }

  /// 运行中任务的进度条；等待 / 其它状态返回 null（不占第三行）。
  ///
  /// 服务端没给 Content-Length 时进度不可量化：宁可不出条，也不画一条 0% 的
  /// 空轨道（读起来像「卡在起点」）；副标题里仍然有已下载字节数。减弱动效时
  /// wavy 换成平坦条，避免波纹相位常驻动画。
  ///
  /// 读屏走 `ExcludeSemantics`：百分比已经由副标题播报（`downloadTaskStatusLabel`
  /// 拼的就是同一串「下载中 · 42%」），再挂一条 progressBar 语义会把同一句话
  /// 念两遍。
  Widget? _taskProgress(BuildContext context, DownloadTask task) {
    if (task.status != DownloadTaskStatus.running) return null;
    if (task.progress.percent == null) return null;
    final value = task.progress.fraction;
    final Widget bar = reduceMotionOf(context)
        ? M3EProgressIndicator.linear(value: value)
        : M3EProgressIndicator.linearWavy(value: value);
    return ExcludeSemantics(child: bar);
  }

  /// 失败任务：失败原因 + 重试 + 移除（顶部另有「全部重试」）。
  Widget _failedTile(
    AppLocalizations l10n,
    DownloadManager downloads,
    DownloadTask task,
  ) {
    return ListenableBuilder(
      listenable: task.changes,
      builder: (context, _) {
        final reason = downloadTaskStatusLabel(l10n, task);
        return SettingsInfoTile(
          key: Key('downloadsFailed_${task.key}'),
          icon: Icons.error_outline_rounded,
          tone: SettingsInfoTone.error,
          title: task.track.title,
          subtitle: reason,
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              M3EIconButton(
                key: Key('downloadsFailedRetry_${task.key}'),
                variant: M3EIconButtonVariant.standard,
                icon: const Icon(Icons.refresh_rounded),
                semanticLabel: l10n.downloadsRetry,
                onPressed: () =>
                    unawaited(_retryTask(downloads, task, notifyFailure: true)),
              ),
              M3EIconButton(
                key: Key('downloadsFailedRemove_${task.key}'),
                variant: M3EIconButtonVariant.standard,
                icon: const Icon(Icons.close_rounded),
                semanticLabel: l10n.downloadsRemove,
                onPressed: () => downloads.dismissTask(task),
              ),
            ],
          ),
        );
      },
    );
  }

  /// 批量下载：省流确认 → 一次性入队 → 立即提示；页面不锁。
  ///
  /// 候选过滤（本地 / 已下载 / 进行中 / 重复）由请求层的 `startBatch` 转交
  /// 下载服务唯一实现，页面不再先算一遍候选。
  Future<void> _batchDownload(List<Track> queue) async {
    final l10n = AppLocalizations.of(context)!;
    final DownloadRequests? requests = ref.read(
      downloadRequestsControllerProvider,
    );
    if (requests == null) return;
    if (!await confirmDownloadOnDataSaver(context) || !mounted) return;
    try {
      final result = await requests.startBatch(
        queue,
        onEnqueued: (enqueued) {
          if (!mounted) return;
          _showMessage(
            enqueued == 0
                ? l10n.downloadsNothingToAdd
                : l10n.downloadsQueued(enqueued),
          );
        },
      );
      // 没有候选时 onEnqueued 已提示过，不再补一条「0 成功 0 失败」。
      if (!mounted || result.enqueued == 0) return;
      _showMessage(l10n.downloadsBatchDone(result.done, result.failed));
    } catch (error) {
      if (!mounted) return;
      final message = downloadFailureMessage(l10n, error);
      if (message != null) _showMessage(message);
    }
  }

  /// 选择歌单 → 批量下载（跳过已下载与本地曲目）。
  Future<void> _pickPlaylist() async {
    final l10n = AppLocalizations.of(context)!;
    final LibraryState? library = ref.read(maybeLibraryProvider);
    final LibraryProvider? libraryController = ref.read(
      maybeLibraryControllerProvider,
    );
    final DownloadManager? downloads = ref.read(
      downloadManagerControllerProvider,
    );
    if (library == null || libraryController == null || downloads == null) {
      return;
    }
    final playlists = library.playlists;
    if (playlists.isEmpty) {
      _showMessage(l10n.downloadsEmpty);
      return;
    }
    final navigator = Navigator.of(context, rootNavigator: true);
    final picked = await M3EDialog.show<PlaylistInfo>(
      context,
      dialog: M3EDialog(
        title: l10n.downloadsPickPlaylist,
        content: SizedBox(
          width: settingsDialogWidth(context),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final playlist in playlists)
                  M3EListItem(
                    key: Key('downloadsPlaylist_${playlist.id}'),
                    leading: const Icon(Icons.queue_music_rounded),
                    headline: playlist.isFavorites
                        ? l10n.favoritesPlaylistName
                        : playlist.name,
                    onTap: () => navigator.pop(playlist),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          M3EButton.text(
            onPressed: () => navigator.pop(),
            child: Text(l10n.cancel),
          ),
        ],
      ),
    );
    if (picked == null || !mounted) return;
    final tracks = await libraryController.loadPlaylistTracks(picked.id);
    if (!mounted) return;
    final domainTracks = [
      for (final track in tracks)
        libraryController.trackFromPlaylistTrack(track),
    ];
    await _batchDownload(domainTracks);
  }

  /// 重试失败任务 / 恢复暂停任务（再次失败落回失败区，并提示原因）。
  Future<void> _retryTask(
    DownloadManager downloads,
    DownloadTask task, {
    required bool notifyFailure,
  }) async {
    final l10n = AppLocalizations.of(context)!;
    try {
      await downloads.retryTask(task);
    } catch (error) {
      if (!notifyFailure || !mounted) return;
      final message = downloadFailureMessage(l10n, error);
      if (message != null) _showMessage(message);
    }
  }

  /// 全部重试：逐条重新入队（队列按 lane 限额调度）。
  void _retryAll(DownloadManager downloads, List<DownloadTask> failed) {
    for (final task in failed) {
      unawaited(_retryTask(downloads, task, notifyFailure: false));
    }
  }

  /// 等待 / 运行中都能行内取消；完成、失败（失败区有单独动作）与已取消
  /// 不再提供取消键。
  ///
  /// 显式按状态判断而不是复用 `task.isActive`：这条规则的语义是「这个任务
  /// 还能被撤销吗」，与队列内部「是否还占活动位」是两件事，后续状态增加时
  /// 不会静默继承错误的可点态。
  static bool _canCancel(DownloadTaskStatus status) =>
      status == DownloadTaskStatus.queued ||
      status == DownloadTaskStatus.running;

  /// 取消全部等待任务（运行中的由行内取消按钮处理）。
  ///
  /// 一次取消几十条不可撤销，先确认；确认后再读一次队列，避免弹窗期间新
  /// 入队的任务被漏掉或已开跑的任务被误算。
  Future<void> _cancelQueued(DownloadManager downloads) async {
    final l10n = AppLocalizations.of(context)!;
    final queued = downloads.taskGroups.queued;
    if (queued.isEmpty) return;
    final navigator = Navigator.of(context, rootNavigator: true);
    final confirmed = await M3EDialog.show<bool>(
      context,
      dialog: M3EDialog(
        title: l10n.downloadsCancelAll,
        content: Text(l10n.downloadsWaitingMore(queued.length)),
        actions: [
          M3EButton.text(
            onPressed: () => navigator.pop(false),
            child: Text(l10n.cancel),
          ),
          settingsDestructiveAction(
            context,
            key: const Key('downloadsCancelAllConfirm'),
            onPressed: () => navigator.pop(true),
            label: l10n.downloadsCancelAll,
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    for (final task in downloads.taskGroups.queued) {
      downloads.cancelTrack(task.track);
    }
  }

  /// 补发布：把还没有公共副本的下载拷进系统「下载」目录（Android）。
  Future<void> _publishPublic(DownloadMaintenance maintenance) async {
    final l10n = AppLocalizations.of(context)!;
    setState(() => _busy = true);
    try {
      final (published, failed) = await maintenance
          .publishMissingPublicCopies();
      if (!mounted) return;
      _showMessage(l10n.downloadsPublishPublicDone(published, failed));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 手动检查一次文件，并在提示里给出结果；缺失明细在收藏 › 文件不见。
  Future<void> _checkMissingFiles(AppLocalizations l10n) async {
    final LocalLibraryService? service = ref.read(
      localLibraryServiceControllerProvider,
    );
    final NotificationService? notifications = ref.read(
      maybeNotificationServiceProvider,
    );
    final LibraryCollectionRequest request = ref.read(
      libraryCollectionRequestControllerProvider,
    );
    if (service == null) return;
    final result = await service.checkFiles();
    if (!mounted) return;
    // 请求收藏页切到「文件不见」，用户关掉设置后即可看到明细。
    request.requestSmartList(SmartListIds.missingFiles);
    notifications?.showSnackBar(l10n.missingFilesCount(result.changed));
  }

  Future<void> _cleanupParts(DownloadMaintenance maintenance) async {
    final l10n = AppLocalizations.of(context)!;
    setState(() => _busy = true);
    try {
      final count = await maintenance.cleanupIncompleteDownloads();
      if (!mounted) return;
      _showMessage(l10n.downloadsCleanupPartsDone(count));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 孤儿清理：先扫描可识别文件并展示数量 / 前几个文件名，确认后再删。
  Future<void> _cleanupOrphans(DownloadMaintenance maintenance) async {
    final l10n = AppLocalizations.of(context)!;
    final orphans = await maintenance.orphanFiles();
    if (!mounted) return;
    if (orphans.isEmpty) {
      _showMessage(l10n.downloadsCleanupOrphansNone);
      return;
    }
    final navigator = Navigator.of(context, rootNavigator: true);
    final names = [for (final path in orphans.take(5)) p.basename(path)];
    final scheme = Theme.of(context).colorScheme;
    final confirmed = await M3EDialog.show<bool>(
      context,
      dialog: M3EDialog(
        title: l10n.downloadsCleanupOrphans,
        content: SizedBox(
          width: settingsDialogWidth(context),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(l10n.downloadsCleanupOrphansConfirm(orphans.length)),
              if (names.isNotEmpty) ...[
                const SizedBox(height: kSettingsSmallSpacing),
                Text(
                  names.join('\n'),
                  style: context.typeScale.bodySmall.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
              if (orphans.length > names.length) ...[
                const SizedBox(height: kSettingsSmallSpacing),
                Text(
                  l10n.downloadsCleanupOrphansMore(
                    orphans.length - names.length,
                  ),
                  style: context.typeScale.bodySmall.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          M3EButton.text(
            onPressed: () => navigator.pop(false),
            child: Text(l10n.cancel),
          ),
          settingsDestructiveAction(
            context,
            onPressed: () => navigator.pop(true),
            label: l10n.delete,
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    try {
      final count = await maintenance.deleteOrphanFiles(paths: orphans);
      if (!mounted) return;
      _showMessage(l10n.downloadsCleanupOrphansDone(count));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showMessage(String message) {
    final NotificationService? notifications = ref.read(
      maybeNotificationServiceProvider,
    );
    if (notifications != null) {
      notifications.showSnackBar(message);
    } else {
      M3ESnackbar.show(context, message: message);
    }
  }
}

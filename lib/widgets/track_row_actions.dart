/// 曲目公共动作扩展器：加入队列 / 下载 / 评论 / 专辑 / 歌手 / 分享。
///
/// 所有曲目菜单（搜索结果、发现详情、专辑 / 歌手、收藏合集、队列）都从这里
/// 追加同一组动作，避免「某个入口少一条评论 / 专辑」的漂移。动作只在能力位
/// 成立时构造：菜单里看得到的条目一定可执行（见 [RowAction] 的约定）。
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../domain/models/track.dart';
import '../l10n/app_localizations.dart';
import '../providers/app_providers.dart';
import '../services/download/download_requests.dart';
import 'labels/download_failure_label.dart';
import 'app_message.dart';
import 'download_data_saver_guard.dart';
import 'row_actions.dart';
import 'track_actions.dart';
import 'track_share_sheet.dart';

AppLocalizations _l10n(BuildContext context) =>
    AppLocalizations.of(context) ?? lookupAppLocalizations(const Locale('zh'));

/// 公共动作（按能力位过滤；顺序 = 菜单顺序）。
///
/// [includeAddToQueue] 只在队列行传 false：队列里「把已在队列的歌再加入
/// 队列」没有意义，而且队列行的动作已经由队列编辑命令承担。
///
/// [ref] 由已迁移到 Riverpod 的调用方传入（真正订阅 provider 变化）；
/// 只拿得到 `BuildContext` 的旧调用方按当前值构造一次菜单。
List<RowAction> trackCommonActions(
  BuildContext context,
  Track track, {
  bool includeAddToQueue = true,
  WidgetRef? ref,
}) {
  final l10n = _l10n(context);
  final container = ProviderScope.containerOf(context, listen: false);
  final actions = <RowAction>[];

  if (includeAddToQueue) {
    // 无当前曲目 = 没有队列可加入（产品约定：入口直接隐藏）。
    final canEnqueue = ref != null
        ? ref.watch(
            maybePlaybackProvider.select(
              (provider) => provider?.hasTrack ?? false,
            ),
          )
        : container.read(maybePlaybackProvider)?.hasTrack ?? false;
    if (canEnqueue) {
      actions.add(
        RowAction(
          icon: Icons.playlist_play_rounded,
          label: l10n.addToQueue,
          onPressed: () => unawaited(_enqueueTrack(context, track)),
        ),
      );
    }
  }

  // 入口可见性也由请求层给出：本地 / 已下载 / 进行中统一隐藏，UI 不再
  // 分别读 supported / DownloadRecords / DownloadTask。
  //
  // 修订号只是失效信号：记录 / 任务结构变化时重建入口，资格判定从控制器
  // 即时计算（ADR-0041「快照只放低频状态」）。
  final DownloadRequests? requests = ref != null
      ? (ref.watch(downloadRequestsProvider) != null
            ? ref.read(downloadRequestsControllerProvider)
            : null)
      : container.read(downloadRequestsControllerProvider);
  final canDownload = requests?.statusOf(track) == DownloadIntentStatus.ready;
  if (canDownload) {
    actions.add(
      RowAction(
        icon: Icons.download_rounded,
        label: l10n.downloadAction,
        onPressed: () => unawaited(_downloadTrack(context, track)),
      ),
    );
  }

  final capabilities = ref != null
      ? ref.watch(
          sourceRegistryProvider.select(
            (registry) => registry?.byKey(track.id.sourceKey)?.capabilities,
          ),
        )
      : container
            .read(sourceRegistryProvider)
            ?.byKey(track.id.sourceKey)
            ?.capabilities;
  final supportsComments = capabilities?.comment ?? false;
  if (supportsComments) {
    actions.add(
      RowAction(
        icon: Icons.forum_rounded,
        label: l10n.commentsTitle,
        onPressed: () => unawaited(openTrackComments(context, track: track)),
      ),
    );
  }
  if (track.platformAlbumId != null && (capabilities?.collection ?? false)) {
    actions.add(
      RowAction(
        icon: Icons.album_rounded,
        label: l10n.trackInfoAlbum,
        onPressed: () => unawaited(openTrackAlbum(context, track: track)),
      ),
    );
  }
  if (platformArtistOf(track) != null && (capabilities?.artist ?? false)) {
    actions.add(
      RowAction(
        icon: Icons.person_rounded,
        label: l10n.trackInfoArtist,
        onPressed: () => unawaited(openTrackArtist(context, track: track)),
      ),
    );
  }
  // 分享始终可用：弹层内部按曲目身份给平台页 / 文件入口；脚本源与本地
  // 曲目也能复制 ID 或分享已下载文件（没有的条目在弹层里禁用）。
  actions.add(
    RowAction(
      icon: Icons.ios_share_rounded,
      label: l10n.shareAction,
      onPressed: () => unawaited(
        showTrackShareSheet(context, track: track, title: l10n.shareAction),
      ),
    ),
  );
  return actions;
}

/// 合并动作：主入口自己的动作（收藏 / 加入列表 / 队列编辑）在前，
/// [extra] 公共动作居中，移除 / 删除类保持最后（菜单顺序全 App 一致）。
List<RowAction> mergeRowActions(
  List<RowAction> primary,
  List<RowAction> extra,
) {
  final tail = [
    for (final action in primary)
      if (action.destructive) action,
    for (final action in extra)
      if (action.destructive) action,
  ];
  return [
    for (final action in primary)
      if (!action.destructive) action,
    for (final action in extra)
      if (!action.destructive) action,
    ...tail,
  ];
}

/// 加入队列：只在已有当前曲目时可达（入口已按能力位隐藏）。
Future<void> _enqueueTrack(BuildContext context, Track track) async {
  final playback = ProviderScope.containerOf(
    context,
    listen: false,
  ).read(maybePlaybackControllerProvider);
  if (playback == null || playback.snapshot.current == null) return;
  final l10n = _l10n(context);
  try {
    await playback.enqueueDomainTracks([track]);
    if (context.mounted) {
      showAppMessageFor(context, l10n.addedToQueue, success: true);
    }
  } catch (_) {
    if (context.mounted) {
      showAppMessageFor(context, l10n.operationFailed, error: true);
    }
  }
}

/// 直接按默认音质下载：保留省流确认，成功 / 失败都有回执。
///
/// 与本地数据页不同，菜单入口不跳页：入队后立即确认一句，失败在任务结束时
/// 补提示。终态由请求层给出；活动任务只提示「正在下载」不等待，保持入口
/// 原来的非阻塞语义。
Future<void> _downloadTrack(BuildContext context, Track track) async {
  final requests = ProviderScope.containerOf(
    context,
    listen: false,
  ).read(downloadRequestsControllerProvider);
  if (requests == null) return;
  final l10n = _l10n(context);
  if (!await confirmDownloadOnDataSaver(context)) return;
  if (!context.mounted) return;
  final outcome = await requests.requestAudio(
    track,
    waitForActive: false,
    onStarted: (task, {required joined}) {
      // 加入已有任务时由 DownloadActive 分支提示，不重复说「已开始」。
      if (joined || !context.mounted) return;
      showAppMessageFor(context, l10n.downloadStarted, success: true);
    },
  );
  if (!context.mounted) return;
  switch (outcome) {
    case DownloadCompleted():
    case DownloadCancelled():
      break;
    case DownloadActive():
      showAppMessageFor(context, l10n.downloadStatusDownloading);
    case DownloadAlreadyDownloaded():
      showAppMessageFor(context, l10n.downloadAlreadyExists);
    case DownloadUnsupported(:final reason):
      showAppMessageFor(
        context,
        downloadFailureLabel(l10n, reason),
        error: true,
      );
    case DownloadFailed(:final error):
      final message = downloadFailureMessage(l10n, error);
      if (message != null) {
        showAppMessageFor(context, message, error: true);
      }
  }
}

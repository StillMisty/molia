import 'dart:io';

import '../../platform/pigeon/download_notifications_adapter.dart';
import 'download_notifications_types.dart';

/// Pigeon channel 模式的下载类任务通知实现（issue #82）。
///
/// 把平台层 [DownloadNotificationsTransport] 投影成 data 层
/// [DownloadNotifications] 端口；渠道枚举在这里映射成 wire 字符串。
/// 通知失败 / transport 不可用时静默 no-op，不影响下载与更新本身。
class PigeonDownloadNotifications implements DownloadNotifications {
  PigeonDownloadNotifications({DownloadNotificationsTransport? transport})
    : _transport = transport ?? PigeonDownloadNotificationsAdapter();

  final DownloadNotificationsTransport _transport;

  @override
  bool get supported => _transport.supported;

  @override
  Future<void> start({
    required String id,
    required String title,
    String subtitle = '',
    int? index,
    int? total,
    int? progress,
    int? max,
    DownloadNotificationChannel channel = DownloadNotificationChannel.downloads,
  }) => _transport.start(
    id: id,
    title: title,
    subtitle: subtitle,
    index: index,
    total: total,
    progress: progress,
    max: max,
    channel: channel.wireName,
  );

  @override
  Future<void> update({
    required String id,
    String? title,
    String? subtitle,
    int? index,
    int? total,
    int? progress,
    int? max,
  }) => _transport.update(
    id: id,
    title: title,
    subtitle: subtitle,
    index: index,
    total: total,
    progress: progress,
    max: max,
  );

  @override
  Future<void> stop(String id) => _transport.stop(id);
}

/// 工厂：`download_notifications.dart` 的唯一入口。
///
/// Android 直接返回 Pigeon 实现；其余平台保持 `NoopDownloadNotifications`
/// 语义（supported=false / 全部 no-op）。
DownloadNotifications createDownloadNotifications() {
  if (!Platform.isAndroid) return const NoopDownloadNotifications();
  return PigeonDownloadNotifications();
}

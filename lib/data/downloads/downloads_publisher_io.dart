import 'dart:io';

import '../../platform/pigeon/downloads_publisher_adapter.dart';
import 'downloads_publisher_types.dart';

/// Pigeon channel 模式的公共 Downloads 发布器（issue #80）。
///
/// 把平台层 [DownloadsPublisherTransport] 投影成 data 层 [DownloadsPublisher]
/// 端口；失败 / transport 不可用时保持 null / false 的 best-effort 语义，
/// 调用方只记日志，不崩。
class PigeonDownloadsPublisher implements DownloadsPublisher {
  PigeonDownloadsPublisher({DownloadsPublisherTransport? transport})
    : _transport = transport ?? PigeonDownloadsPublisherAdapter();

  final DownloadsPublisherTransport _transport;

  @override
  bool get supported => _transport.supported;

  @override
  Future<String?> publicRoot() => _transport.publicRoot();

  @override
  Future<String?> publish({
    required String sourcePath,
    required String displayName,
    required String mimeType,
    String relativeDir = '',
  }) => _transport.publish(
    sourcePath: sourcePath,
    displayName: displayName,
    mimeType: mimeType,
    relativeDir: relativeDir,
  );

  @override
  Future<bool> remove(String uri) => _transport.remove(uri);
}

/// 工厂：`downloads_publisher.dart` 的唯一入口。
///
/// Android 直接返回 Pigeon 实现；其余平台保持 `NoopDownloadsPublisher`
/// 语义（supported=false / null / false）。
DownloadsPublisher createDownloadsPublisher() {
  if (!Platform.isAndroid) return const NoopDownloadsPublisher();
  return PigeonDownloadsPublisher();
}

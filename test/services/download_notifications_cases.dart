import 'package:flutter_test/flutter_test.dart';
import 'package:molia/data/downloads/download_notifications_io.dart';
import 'package:molia/data/downloads/download_notifications_types.dart';
import 'package:molia/platform/pigeon/download_notifications.g.dart';
import 'package:molia/platform/pigeon/download_notifications_adapter.dart';

/// 下载通知端口：空实现、Pigeon 结构化契约与异常吞掉行为。
///
/// 真实通知 / 前台服务在原生侧（`DownloadNotificationService.kt` 的
/// `DownloadNotifications` 对象），这里只验证 Dart 端口与降级行为。
class _FakeHostApi implements DownloadNotificationsHostApi {
  final List<StartRequest> starts = [];
  final List<UpdateRequest> updates = [];
  final List<String> stops = [];
  bool throwOnCall = false;

  @override
  Future<void> start(StartRequest request) async {
    if (throwOnCall) throw StateError('pigeon start failed');
    starts.add(request);
  }

  @override
  Future<void> update(UpdateRequest request) async {
    if (throwOnCall) throw StateError('pigeon update failed');
    updates.add(request);
  }

  @override
  Future<void> stop(String id) async {
    if (throwOnCall) throw StateError('pigeon stop failed');
    stops.add(id);
  }
}

void main() {
  PigeonDownloadNotifications build(_FakeHostApi host) {
    return PigeonDownloadNotifications(
      transport: PigeonDownloadNotificationsAdapter(api: host, isAndroid: true),
    );
  }

  test('空实现：不支持且所有方法 no-op', () async {
    const notifications = NoopDownloadNotifications();
    expect(notifications.supported, isFalse);
    await notifications.start(id: 'track:kw:1', title: '歌名');
    await notifications.start(
      id: 'app-update',
      title: 'Molia',
      channel: DownloadNotificationChannel.update,
    );
    await notifications.update(id: 'track:kw:1', progress: 1, max: 2);
    await notifications.stop('track:kw:1');
  });

  test('start / update / stop：结构化参数与渠道 wire 值对应', () async {
    final host = _FakeHostApi();
    final notifications = build(host);
    expect(notifications.supported, isTrue);

    await notifications.start(
      id: 'track:kw:1',
      title: '歌名',
      subtitle: '歌手',
      progress: 0,
      max: 4096,
    );
    await notifications.update(id: 'track:kw:1', progress: 2048, max: 4096);
    // 批量的「不改」字段传 null，换曲目时 max 传 0（回到不确定进度条）。
    await notifications.update(
      id: 'batch',
      title: '下一首',
      subtitle: '歌手',
      index: 2,
      total: 5,
      progress: 0,
      max: 0,
    );
    await notifications.stop('track:kw:1');

    expect(host.starts, hasLength(1));
    expect(host.starts.single.id, 'track:kw:1');
    expect(host.starts.single.title, '歌名');
    expect(host.starts.single.subtitle, '歌手');
    expect(host.starts.single.index, isNull);
    expect(host.starts.single.total, isNull);
    expect(host.starts.single.progress, 0);
    expect(host.starts.single.max, 4096);
    expect(host.starts.single.channel, 'downloads');

    expect(host.updates, hasLength(2));
    expect(host.updates[0].id, 'track:kw:1');
    expect(host.updates[0].title, isNull);
    expect(host.updates[0].progress, 2048);
    expect(host.updates[0].max, 4096);
    expect(host.updates[1].id, 'batch');
    expect(host.updates[1].title, '下一首');
    expect(host.updates[1].index, 2);
    expect(host.updates[1].total, 5);
    expect(host.updates[1].progress, 0);
    expect(host.updates[1].max, 0);

    expect(host.stops, ['track:kw:1']);
  });

  test('start 渠道：update 显式传递 wire 值', () async {
    final host = _FakeHostApi();
    final notifications = build(host);

    await notifications.start(
      id: 'app-update',
      title: 'Molia',
      subtitle: '1.2.3',
      progress: 0,
      channel: DownloadNotificationChannel.update,
    );

    expect(host.starts.single.channel, 'update');
  });

  test('空 id 不进原生', () async {
    final host = _FakeHostApi();
    final notifications = build(host);

    await notifications.start(id: '', title: '歌名');
    await notifications.update(id: '', progress: 1, max: 2);
    await notifications.stop('');

    expect(host.starts, isEmpty);
    expect(host.updates, isEmpty);
    expect(host.stops, isEmpty);
  });

  test('原生异常：吞掉不抛（下载链路不受影响）', () async {
    final host = _FakeHostApi()..throwOnCall = true;
    final notifications = build(host);

    await expectLater(notifications.start(id: 'batch', title: '歌名'), completes);
    await expectLater(
      notifications.update(id: 'batch', progress: 1, max: 2),
      completes,
    );
    await expectLater(notifications.stop('batch'), completes);
  });
}

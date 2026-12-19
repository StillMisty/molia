import 'package:flutter_test/flutter_test.dart';
import 'package:molia/domain/models/app_release.dart';
import 'package:molia/domain/models/source_script.dart';
import 'package:molia/domain/models/update_check_notice.dart';
import 'package:molia/services/update/update_check_coordinator.dart';

AppRelease _release(String version) =>
    AppRelease(channel: UpdateChannel.stable, version: version, build: 1);

UpdateCheckPolicy _policy({bool startup = false}) =>
    UpdateCheckPolicy(onStartup: startup);

void main() {
  const sourceUpdate = SourceScriptUpdate(
    id: 'script-1',
    name: '测试音源',
    currentVersion: '1.0.0',
    latestVersion: '1.1.0',
  );

  test('启动时检查：应用与音源同时开启合并成一条提示', () async {
    var appChecks = 0;
    var sourceChecks = 0;
    final coordinator = UpdateCheckCoordinator(
      hooks: UpdateCheckHooks(
        appPolicy: () => _policy(startup: true),
        sourcePolicy: () => _policy(startup: true),
        checkApp: () async {
          appChecks++;
          return _release('2.0.0');
        },
        checkSources: () async {
          sourceChecks++;
          return const [sourceUpdate];
        },
      ),
    );
    addTearDown(coordinator.dispose);
    var noticeWrites = 0;
    coordinator.notice.addListener(() => noticeWrites++);

    await coordinator.start();

    expect(appChecks, 1);
    expect(sourceChecks, 1);
    expect(noticeWrites, 1, reason: '两边同时开启只写一次合并提示');
    expect(coordinator.notice.value?.appRelease?.version, '2.0.0');
    expect(coordinator.notice.value?.sourceUpdates, [sourceUpdate]);
  });

  test('仅应用启动检查：不碰音源', () async {
    var sourceChecks = 0;
    final coordinator = UpdateCheckCoordinator(
      hooks: UpdateCheckHooks(
        appPolicy: () => _policy(startup: true),
        sourcePolicy: () => _policy(),
        checkApp: () async => _release('2.0.0'),
        checkSources: () async {
          sourceChecks++;
          return const [sourceUpdate];
        },
      ),
    );
    addTearDown(coordinator.dispose);

    await coordinator.start();

    expect(sourceChecks, 0);
    expect(coordinator.notice.value?.appRelease?.version, '2.0.0');
    expect(coordinator.notice.value?.sourceUpdates, isEmpty);
  });

  test('仅音源启动检查：不碰应用更新', () async {
    var appChecks = 0;
    final coordinator = UpdateCheckCoordinator(
      hooks: UpdateCheckHooks(
        appPolicy: () => _policy(),
        sourcePolicy: () => _policy(startup: true),
        checkApp: () async {
          appChecks++;
          return _release('2.0.0');
        },
        checkSources: () async => const [sourceUpdate],
      ),
    );
    addTearDown(coordinator.dispose);

    await coordinator.start();

    expect(appChecks, 0);
    expect(coordinator.notice.value?.appRelease, isNull);
    expect(coordinator.notice.value?.sourceUpdates, [sourceUpdate]);
  });

  test('两边都关闭：不检查且重复 start 不重复触发', () async {
    var appChecks = 0;
    var sourceChecks = 0;
    final coordinator = UpdateCheckCoordinator(
      hooks: UpdateCheckHooks(
        appPolicy: () => _policy(),
        sourcePolicy: () => _policy(),
        checkApp: () async {
          appChecks++;
          return null;
        },
        checkSources: () async {
          sourceChecks++;
          return const [sourceUpdate];
        },
      ),
    );
    addTearDown(coordinator.dispose);

    await coordinator.start();
    await coordinator.start();

    expect(appChecks, 0);
    expect(sourceChecks, 0);
    expect(coordinator.notice.value, isNull);
  });

  test('应用检查失败不阻断音源提示', () async {
    final coordinator = UpdateCheckCoordinator(
      hooks: UpdateCheckHooks(
        appPolicy: () => _policy(startup: true),
        sourcePolicy: () => _policy(startup: true),
        checkApp: () async => throw StateError('network'),
        checkSources: () async => const [sourceUpdate],
      ),
    );
    addTearDown(coordinator.dispose);

    await coordinator.start();

    expect(coordinator.notice.value?.appRelease, isNull);
    expect(coordinator.notice.value?.sourceUpdates, [sourceUpdate]);
  });

  test('acknowledgeNotice：清掉已展示的应用与音源更新', () async {
    final coordinator = UpdateCheckCoordinator(
      hooks: UpdateCheckHooks(
        appPolicy: () => _policy(),
        sourcePolicy: () => _policy(),
        checkApp: () async => null,
        checkSources: () async => const [],
      ),
    );
    addTearDown(coordinator.dispose);

    coordinator.notice.value = UpdateCheckNotice(
      appRelease: _release('2.0.0'),
      sourceUpdates: const [sourceUpdate],
    );
    coordinator.acknowledgeNotice(coordinator.notice.value!);

    expect(coordinator.notice.value, isNull);
  });

  test('展示应用-only 后，期间新到的音源更新保留', () async {
    final coordinator = UpdateCheckCoordinator(
      hooks: UpdateCheckHooks(
        appPolicy: () => _policy(startup: true),
        sourcePolicy: () => _policy(),
        checkApp: () async => _release('2.0.0'),
        checkSources: () async => const [sourceUpdate],
      ),
    );
    addTearDown(coordinator.dispose);

    await coordinator.start();
    final shown = coordinator.notice.value!;
    expect(shown.appRelease?.version, '2.0.0');
    expect(shown.sourceUpdates, isEmpty);

    // 弹窗展示期间音源检查完成，新的合并提示进入 notice。
    coordinator.notice.value = UpdateCheckNotice(
      appRelease: shown.appRelease,
      sourceUpdates: const [sourceUpdate],
    );
    coordinator.acknowledgeNotice(shown);

    expect(coordinator.notice.value?.appRelease, isNull);
    expect(coordinator.notice.value?.sourceUpdates, [sourceUpdate]);
  });
}

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molia/domain/models/app_release.dart';
import 'package:molia/domain/models/source_script.dart';
import 'package:molia/domain/models/update_check_notice.dart';
import 'package:molia/services/update/update_check_coordinator.dart';

AppRelease _release(String version) =>
    AppRelease(channel: UpdateChannel.stable, version: version, build: 1);

UpdateCheckPolicy _policy({
  bool startup = false,
  bool daily = false,
  DateTime? lastCheckedAt,
}) => UpdateCheckPolicy(
  onStartup: startup,
  daily: daily,
  lastCheckedAt: lastCheckedAt,
);

void main() {
  const sourceUpdate = SourceScriptUpdate(
    id: 'script-1',
    name: '测试音源',
    currentVersion: '1.0.0',
    latestVersion: '1.1.0',
  );

  test('启动时检查：应用与音源同时到期合并成一条提示', () {
    fakeAsync((async) {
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

      coordinator.start();
      async.flushMicrotasks();

      expect(appChecks, 1);
      expect(sourceChecks, 1);
      expect(noticeWrites, 1, reason: '两边同时到期只写一次合并提示');
      expect(coordinator.notice.value?.appRelease?.version, '2.0.0');
      expect(coordinator.notice.value?.sourceUpdates, [sourceUpdate]);
    });
  });

  test('应用启动 + 音源每日未到期：只检查应用', () {
    fakeAsync((async) {
      final startedAt = DateTime(2026, 1, 1, 9);
      var appChecks = 0;
      var sourceChecks = 0;
      final coordinator = UpdateCheckCoordinator(
        now: () => startedAt.add(async.elapsed),
        hooks: UpdateCheckHooks(
          appPolicy: () => _policy(startup: true),
          sourcePolicy: () => _policy(daily: true, lastCheckedAt: startedAt),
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

      coordinator.start();
      async.flushMicrotasks();

      expect(appChecks, 1);
      expect(sourceChecks, 0);
      expect(coordinator.notice.value?.appRelease?.version, '2.0.0');
      expect(coordinator.notice.value?.sourceUpdates, isEmpty);
    });
  });

  test('仅音源启动检查：不碰应用更新', () {
    fakeAsync((async) {
      var appChecks = 0;
      var sourceChecks = 0;
      final coordinator = UpdateCheckCoordinator(
        hooks: UpdateCheckHooks(
          appPolicy: () => _policy(),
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

      coordinator.start();
      async.flushMicrotasks();

      expect(appChecks, 0);
      expect(sourceChecks, 1);
      expect(coordinator.notice.value?.appRelease, isNull);
      expect(coordinator.notice.value?.sourceUpdates, [sourceUpdate]);
    });
  });

  test('启动开关关闭：各自按每日到期补查，互不牵连', () {
    fakeAsync((async) {
      final startedAt = DateTime(2026, 1, 1, 9);
      var appChecks = 0;
      var sourceChecks = 0;
      final coordinator = UpdateCheckCoordinator(
        now: () => startedAt.add(async.elapsed),
        hooks: UpdateCheckHooks(
          appPolicy: () => _policy(daily: true, lastCheckedAt: startedAt),
          sourcePolicy: () => _policy(
            daily: true,
            lastCheckedAt: startedAt.subtract(const Duration(hours: 23)),
          ),
          checkApp: () async {
            appChecks++;
            return null;
          },
          checkSources: () async {
            sourceChecks++;
            return const [];
          },
        ),
      );
      addTearDown(coordinator.dispose);

      coordinator.start();
      async.flushMicrotasks();
      expect(appChecks, 0);
      expect(sourceChecks, 0);

      // 音源上次检查在 23h 前：启动后 1h 到期，应用还要再等 24h。
      async.elapse(const Duration(hours: 1));
      async.flushMicrotasks();
      expect(appChecks, 0);
      expect(sourceChecks, 1);

      async.elapse(const Duration(hours: 23));
      async.flushMicrotasks();
      expect(appChecks, 1);
      expect(sourceChecks, 1);
    });
  });

  test('音源「不检查」不触发，也不排音源定时器', () {
    fakeAsync((async) {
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

      coordinator.start();
      async.elapse(const Duration(days: 3));

      expect(appChecks, 0);
      expect(sourceChecks, 0);
      expect(coordinator.notice.value, isNull);
    });
  });

  test('应用检查失败不阻断音源提示', () {
    fakeAsync((async) {
      final coordinator = UpdateCheckCoordinator(
        hooks: UpdateCheckHooks(
          appPolicy: () => _policy(startup: true),
          sourcePolicy: () => _policy(startup: true),
          checkApp: () async => throw StateError('network'),
          checkSources: () async => const [sourceUpdate],
        ),
      );
      addTearDown(coordinator.dispose);

      coordinator.start();
      async.flushMicrotasks();

      expect(coordinator.notice.value?.appRelease, isNull);
      expect(coordinator.notice.value?.sourceUpdates, [sourceUpdate]);
    });
  });

  test('后续音源结果不覆盖尚未展示的应用提示', () {
    fakeAsync((async) {
      final startedAt = DateTime(2026, 1, 1, 9);
      var sourceDaily = false;
      DateTime? sourceLast = startedAt;
      final coordinator = UpdateCheckCoordinator(
        now: () => startedAt.add(async.elapsed),
        hooks: UpdateCheckHooks(
          appPolicy: () => _policy(startup: true),
          sourcePolicy: () =>
              _policy(daily: sourceDaily, lastCheckedAt: sourceLast),
          checkApp: () async => _release('2.0.0'),
          checkSources: () async => const [sourceUpdate],
        ),
      );
      addTearDown(coordinator.dispose);

      coordinator.start();
      async.flushMicrotasks();
      expect(coordinator.notice.value?.appRelease?.version, '2.0.0');
      expect(coordinator.notice.value?.sourceUpdates, isEmpty);

      // 用户在提示弹出前改成了每日检查；回前台补查音源，应用提示仍在。
      sourceDaily = true;
      sourceLast = startedAt.subtract(const Duration(days: 2));
      coordinator.handleAppResumed();
      async.flushMicrotasks();

      expect(coordinator.notice.value?.appRelease?.version, '2.0.0');
      expect(coordinator.notice.value?.sourceUpdates, [sourceUpdate]);
    });
  });

  test('acknowledgeNotice：清掉已展示的应用与音源更新', () {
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

  test('展示应用-only 后，期间新到的音源更新保留', () {
    fakeAsync((async) {
      final startedAt = DateTime(2026, 1, 1, 9);
      var sourceDaily = false;
      DateTime? sourceLast = startedAt;
      final coordinator = UpdateCheckCoordinator(
        now: () => startedAt.add(async.elapsed),
        hooks: UpdateCheckHooks(
          appPolicy: () => _policy(startup: true),
          sourcePolicy: () =>
              _policy(daily: sourceDaily, lastCheckedAt: sourceLast),
          checkApp: () async => _release('2.0.0'),
          checkSources: () async => const [sourceUpdate],
        ),
      );
      addTearDown(coordinator.dispose);

      coordinator.start();
      async.flushMicrotasks();
      final shown = coordinator.notice.value!;
      expect(shown.appRelease?.version, '2.0.0');
      expect(shown.sourceUpdates, isEmpty);

      // 弹窗展示期间音源检查完成，新的合并提示进入 notice。
      sourceDaily = true;
      sourceLast = startedAt.subtract(const Duration(days: 2));
      coordinator.handleAppResumed();
      async.flushMicrotasks();
      expect(coordinator.notice.value?.sourceUpdates, [sourceUpdate]);

      coordinator.acknowledgeNotice(shown);

      expect(coordinator.notice.value?.appRelease, isNull);
      expect(coordinator.notice.value?.sourceUpdates, [sourceUpdate]);
    });
  });

  test('同一应用版本重新检查出的新对象不会再次提示', () {
    fakeAsync((async) {
      final startedAt = DateTime(2026, 1, 1, 9);
      var appDaily = false;
      DateTime? appLast;
      final coordinator = UpdateCheckCoordinator(
        now: () => startedAt.add(async.elapsed),
        hooks: UpdateCheckHooks(
          appPolicy: () =>
              _policy(startup: true, daily: appDaily, lastCheckedAt: appLast),
          sourcePolicy: () => _policy(),
          checkApp: () async => _release('2.0.0'),
          checkSources: () async => const [],
        ),
      );
      addTearDown(coordinator.dispose);

      coordinator.start();
      async.flushMicrotasks();
      final shown = coordinator.notice.value!;

      // 重新检查返回的是新的 AppRelease 对象，version + build 相同。
      appDaily = true;
      appLast = startedAt.subtract(const Duration(days: 2));
      async.elapse(const Duration(hours: 24));
      coordinator.handleAppResumed();
      async.flushMicrotasks();
      final current = coordinator.notice.value!;
      expect(identical(current.appRelease, shown.appRelease), isFalse);
      expect(current.appRelease?.version, '2.0.0');

      coordinator.acknowledgeNotice(shown);
      expect(coordinator.notice.value, isNull);
    });
  });
}

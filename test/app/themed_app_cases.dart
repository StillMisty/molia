import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:molia/app/bootstrap/app_runtime.dart';
import 'package:molia/data/settings/settings_secret_store.dart';
import 'package:molia/data/sync/sync_backup.dart';
import 'package:molia/data/sync/sync_control_plane.dart';
import 'package:molia/data/sync/sync_engine.dart';
import 'package:molia/data/sync/sync_state_store.dart';
import 'package:molia/domain/models/app_release.dart';
import 'package:molia/domain/models/update_check_notice.dart';
import 'package:molia/providers/sync_provider.dart';
import 'package:molia/services/app_presence.dart';
import 'package:molia/services/update/update_check_coordinator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/perf_app_harness.dart';

class _MemorySecrets implements SettingsSecretStore {
  final Map<String, String> values = {};

  @override
  Future<void> delete(String key) async => values.remove(key);

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('托盘休眠期间到达的更新通知恢复可见后补弹，不被静默丢弃', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final state = SyncStateStore(
      preferences: prefs,
      secrets: _MemorySecrets(),
      deviceId: 'devA',
    );
    await state.init();
    final engine = SyncEngine(
      state: state,
      stamps: state.stampIssuer,
      adapters: const [],
      transports: const {},
    );
    final control = SyncControlPlane(state: state, transports: const {});
    final backup = SyncBackup(
      state: state,
      pipeline: engine.recordPipeline,
      stamps: state.stampIssuer,
    );
    final sync = SyncProvider(
      engine: engine,
      controlPlane: control,
      backup: backup,
    );
    addTearDown(sync.dispose);
    addTearDown(control.dispose);
    addTearDown(engine.dispose);

    final coordinator = UpdateCheckCoordinator(
      hooks: UpdateCheckHooks(
        appPolicy: () => const UpdateCheckPolicy(onStartup: false),
        sourcePolicy: () => const UpdateCheckPolicy(onStartup: false),
        checkApp: () async => null,
        checkSources: () async => const [],
      ),
    );
    addTearDown(coordinator.dispose);

    final presence = AppPresence.instance;
    presence.markVisible();
    addTearDown(presence.markVisible);

    await pumpPerfApp(
      tester,
      desktopShell: false,
      favoritesCount: 2,
      themedShell: true,
      waitForHome: false,
      configureRuntime: (AppRuntime runtime) {
        runtime.put<SyncProvider>(sync);
        runtime.put<UpdateCheckCoordinator>(coordinator);
      },
    );

    presence.markTrayHidden();
    await tester.pump();
    coordinator.notice.value = const UpdateCheckNotice(
      appRelease: AppRelease(
        channel: UpdateChannel.stable,
        version: '2.0.0',
        build: 2,
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const Key('updatePromptAppButton')), findsNothing);
    expect(coordinator.notice.value, isNotNull, reason: '未展示不得当作已处理');

    presence.markVisible();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('updatePromptAppButton')), findsOneWidget);
  });
}

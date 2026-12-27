import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:molia/data/local_title_store.dart';
import 'package:molia/data/sync/sync_activity.dart';
import 'package:molia/domain/models/app_release.dart';
import 'package:molia/domain/models/device_sync.dart';
import 'package:molia/domain/models/download.dart';
import 'package:molia/domain/models/sync_entry.dart';
import 'package:molia/l10n/app_localizations.dart';
import 'package:molia/pages/favorites/favorites_local_actions.dart';
import 'package:molia/pages/sources_page.dart';
import 'package:molia/pages/sync_dialogs.dart';
import 'package:molia/pages/update_settings_page.dart';
import 'package:molia/providers/sources_provider.dart';
import 'package:molia/providers/sync_commands.dart';
import 'package:molia/providers/sync_nearby_availability.dart';
import 'package:molia/providers/sync_peer_view.dart';
import 'package:molia/providers/sync_provider.dart';
import 'package:molia/providers/sync_ui_state.dart';
import 'package:molia/providers/update_provider.dart';
import 'package:molia/services/app_branding_service.dart';
import 'package:molia/services/download/download_records.dart';
import 'package:molia/services/local/local_metadata_service.dart';
import 'package:molia/services/notification_service.dart';
import 'package:molia/widgets/settings/general_settings_section.dart';
import 'package:molia/widgets/settings/settings_section_availability.dart';

import '../support/fake_download_storage.dart';
import '../support/fake_sources_backend.dart';
import '../support/notification_recorder.dart';
import '../support/provider_test_scope.dart';
import '../support/settings_test_support.dart';

Future<void> _pumpDialogHost(
  WidgetTester tester,
  Future<void> Function(BuildContext context) open, {
  ProviderTestScope? scope,
}) async {
  tester.view.physicalSize = const Size(900, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final app = M3EMaterialApp(
    data: M3EThemeData.fromMaterial(ThemeData.light()),
    theme: ThemeData.light(),
    locale: const Locale('zh'),
    localizationsDelegates: const [
      AppLocalizations.delegate,
      ...GlobalMaterialLocalizations.delegates,
    ],
    supportedLocales: const [Locale('zh')],
    home: Scaffold(
      body: Builder(
        builder: (context) => M3EButton.filled(
          key: const Key('openDialog'),
          onPressed: () => unawaited(open(context)),
          child: const Text('open'),
        ),
      ),
    ),
  );
  await tester.pumpWidget(scope == null ? app : scope.wrap(app));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const Key('openDialog')));
  await tester.pumpAndSettle();
}

class _RecordingMetadataService extends LocalMetadataService {
  _RecordingMetadataService()
    : super(
        storage: FakeDownloadStorage(),
        store: LocalTitleStore(database: () => throw StateError('unused')),
        records: DownloadRecords(),
      );

  final List<String> titles = [];

  @override
  Future<LocalTitleEditStatus> editTitle(
    DownloadedTrack record,
    String rawTitle, {
    bool appOnly = false,
  }) async {
    titles.add(rawTitle);
    return LocalTitleEditStatus.written;
  }
}

class _FakeSyncCommands implements SyncCommands {
  _FakeSyncCommands({this.password = ''});

  final String password;
  final List<String> deviceNames = [];
  final List<({WebDavConfig config, String password})> webdavSaves = [];

  @override
  Future<String?> readWebdavPassword() async => password;

  @override
  Future<void> setDeviceName(String value) async {
    deviceNames.add(value);
  }

  @override
  Future<void> saveWebdavConfig(WebDavConfig config, String password) async {
    webdavSaves.add((config: config, password: password));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('测试不应调用 ${invocation.memberName}');
}

class _FakeSyncProvider implements SyncProvider {
  _FakeSyncProvider({required this.state, required this.commands});

  @override
  final SyncUiState state;

  @override
  final SyncCommands commands;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('测试不应调用 ${invocation.memberName}');
}

SyncUiState _syncState({
  String deviceName = '旧设备',
  WebDavConfig webdav = const WebDavConfig(),
}) => SyncUiState(
  enabled: false,
  syncing: false,
  deviceId: 'device-1',
  deviceName: deviceName,
  categories: const {},
  enabledTransports: const {},
  transports: const {},
  webdav: webdav,
  log: const [],
  peers: const [],
  manualPeers: const [],
  peerView: SyncPeerView.from(
    peers: const [],
    manualPeers: const [],
    lastReport: null,
    nowMs: 0,
  ),
  lanDiscoveryPorts: (v4: 0, v6: 0),
  lanHttpPort: 0,
  nearbyAvailability: SyncNearbyAvailability.lanOff,
  nearbyDevices: const Stream.empty(),
  incomingPairingRequests: const Stream.empty(),
  pairingAttempts: const Stream.empty(),
  peerConnectedNotices: const Stream.empty(),
  scanningNearby: false,
  hasGroup: false,
  nowMs: 0,
  lastReport: null,
  lanPermissionNeeded: false,
  lanPermissionPermanentlyDenied: false,
  lanPermissionNeedsAttention: false,
  canCheckNow: false,
  syncLevel: null,
  activity24h: const SyncActivitySummary(
    rounds: 0,
    effectiveRounds: 0,
    bytesIn: 0,
    bytesOut: 0,
  ),
  onCellular: false,
  powerSaveActive: false,
  cellularPolicy: SyncCellularPolicy.auto,
  passphrase: null,
  maskedPassphrase: '',
);

class _FakeUpdateProvider implements UpdateProvider {
  _FakeUpdateProvider(this.state);

  @override
  final UpdateState state;

  final ValueNotifier<int> _changes = ValueNotifier(0);
  final List<String> manifestOverrides = [];
  final List<String> downloadPrefixes = [];

  @override
  Listenable get changes => _changes;

  @override
  Future<void> setManifestUrlOverride(String value) async {
    manifestOverrides.add(value.trim());
  }

  @override
  Future<void> setDownloadPrefix(String value) async {
    downloadPrefixes.add(value.trim());
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('测试不应调用 ${invocation.memberName}');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('应用名称弹窗回车保存并关闭', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final registry = testSettingsRegistry();
    attachStaticSettingsForTest(registry);
    AppBrandingService.attachSettings(registry);
    final previousTitle = AppBrandingService.titleNotifier.value;
    addTearDown(() => AppBrandingService.titleNotifier.value = previousTitle);

    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      M3EMaterialApp(
        data: M3EThemeData.fromMaterial(ThemeData.light()),
        theme: ThemeData.light(),
        locale: const Locale('zh'),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        supportedLocales: const [Locale('zh')],
        home: Scaffold(
          body: SingleChildScrollView(
            child: GeneralSettingsSection(
              availability: SettingsSectionAvailability(
                platform: TargetPlatform.linux,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('settingsAppTitleItem')));
    await tester.pumpAndSettle();
    expect(find.byType(M3EDialog), findsOneWidget);

    await tester.enterText(find.byType(M3ETextField), '  新名称  ');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    expect(find.byType(M3EDialog), findsNothing);
    expect(AppBrandingService.titleNotifier.value, '新名称');
  });

  testWidgets('本地标题弹窗非法输入保留并提示，回车提交归一化标题', (tester) async {
    final l10n = lookupAppLocalizations(const Locale('zh'));
    final service = _RecordingMetadataService();
    final notifications = RecordingNotificationService();
    const record = DownloadedTrack(
      originSourceKey: 'wy',
      originSongId: '1',
      title: '旧标题',
      downloadedAt: 1,
    );
    await _pumpDialogHost(
      tester,
      (context) => editFavoritesLocalTitle(
        context: context,
        l10n: l10n,
        record: record,
        service: service,
        notifications: notifications,
        isActive: () => true,
      ),
    );
    expect(find.byType(M3EDialog), findsOneWidget);
    final field = find.byType(M3ETextField);

    await tester.enterText(field, '   ');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.byType(M3EDialog), findsOneWidget);
    expect(find.text(l10n.localTitleInvalid), findsOneWidget);
    expect(service.titles, isEmpty);
    expect(tester.widget<M3ETextField>(field).controller!.text, '   ');

    await tester.enterText(field, '  新标题  ');
    await tester.pumpAndSettle();
    expect(find.text(l10n.localTitleInvalid), findsNothing);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    expect(find.byType(M3EDialog), findsNothing);
    expect(service.titles, ['新标题']);
    expect(notifications.last, l10n.localTitleUpdated);
  });

  testWidgets('更新源弹窗回车提交并关闭', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final provider = _FakeUpdateProvider(
      const UpdateState(
        status: UpdateStatus.idle,
        release: null,
        releaseAsset: null,
        installResult: null,
        installResultVersion: null,
        failure: null,
        lastCheckedAt: null,
        checkOnStartup: false,
        anyAutoCheckEnabled: false,
        channel: UpdateChannel.stable,
        manifestUrlOverride: '',
        downloadPrefix: '',
        platform: null,
        currentVersionLabel: '0.5.0+12',
        updateAvailable: false,
        supportsInAppInstall: false,
        hasDownloadedPackage: false,
      ),
    );
    final scope = ProviderTestScope()..put<UpdateProvider>(provider);
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      scope.wrap(
        M3EMaterialApp(
          data: M3EThemeData.fromMaterial(ThemeData.light()),
          theme: ThemeData.light(),
          locale: const Locale('zh'),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          supportedLocales: const [Locale('zh')],
          home: const UpdateSettingsPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final manifest = find.byKey(const Key('settingsUpdateManifestItem'));
    await tester.scrollUntilVisible(
      manifest,
      300,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(manifest);
    await tester.pumpAndSettle();
    expect(find.byType(M3EDialog), findsOneWidget);

    await tester.enterText(
      find.byType(M3ETextField),
      '  https://mirror.example.com/latest.json  ',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    expect(find.byType(M3EDialog), findsNothing);
    expect(provider.manifestOverrides, [
      'https://mirror.example.com/latest.json',
    ]);
  });

  testWidgets('设备改名弹窗回车提交；空名校验失败后可再次提交', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final l10n = lookupAppLocalizations(const Locale('zh'));
    final commands = _FakeSyncCommands();
    final provider = _FakeSyncProvider(state: _syncState(), commands: commands);
    final notifications = RecordingNotificationService();
    final scope = ProviderTestScope()..put<NotificationService>(notifications);
    await _pumpDialogHost(
      tester,
      (context) => showSyncRenameDialog(context, provider, l10n),
      scope: scope,
    );
    expect(find.byType(M3EDialog), findsOneWidget);
    final field = find.byType(M3ETextField);

    await tester.enterText(field, '   ');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.byType(M3EDialog), findsOneWidget);
    expect(commands.deviceNames, isEmpty);
    expect(notifications.last, l10n.syncDeviceNameEmpty);

    await tester.enterText(field, '  新名字  ');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.byType(M3EDialog), findsNothing);
    expect(commands.deviceNames, ['新名字']);
  });

  testWidgets('WebDAV 配置弹窗末字段回车保存', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final l10n = lookupAppLocalizations(const Locale('zh'));
    final commands = _FakeSyncCommands(password: 'secret');
    final provider = _FakeSyncProvider(
      state: _syncState(
        webdav: const WebDavConfig(
          baseUrl: 'https://old.example.com',
          username: 'alice',
          remoteDir: 'old',
        ),
      ),
      commands: commands,
    );
    await _pumpDialogHost(
      tester,
      (context) => showWebdavConfigDialog(context, provider, l10n),
    );
    expect(find.byType(M3EDialog), findsOneWidget);
    final fields = find.byType(M3ETextField);
    expect(fields, findsNWidgets(4));

    await tester.enterText(fields.last, '  新目录  ');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    expect(find.byType(M3EDialog), findsNothing);
    expect(commands.webdavSaves, hasLength(1));
    final saved = commands.webdavSaves.single;
    expect(saved.config.baseUrl, 'https://old.example.com');
    expect(saved.config.username, 'alice');
    expect(saved.config.remoteDir, '新目录');
    expect(saved.password, 'secret');
  });

  testWidgets('URL 导入弹窗回车提交进入免责声明', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final l10n = lookupAppLocalizations(const Locale('zh'));
    final backend = FakeSourcesBackend();
    final provider = SourcesProvider(backend);
    addTearDown(() {
      provider.dispose();
      backend.dispose();
    });
    final scope = ProviderTestScope()..put<SourcesProvider>(provider);
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      scope.wrap(
        M3EMaterialApp(
          data: M3EThemeData.fromMaterial(ThemeData.light()),
          theme: ThemeData.light(),
          locale: const Locale('zh'),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          supportedLocales: const [Locale('zh')],
          home: const SourcesPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final urlItem = find.byKey(const Key('sourcesImportUrlItem'));
    await tester.scrollUntilVisible(
      urlItem,
      300,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(urlItem);
    await tester.pumpAndSettle();
    expect(find.byType(M3ETextField), findsOneWidget);

    await tester.enterText(
      find.byType(M3ETextField),
      '  https://example.com/source.js  ',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    expect(find.text(l10n.sourcesDisclaimerTitle), findsOneWidget);
    expect(find.text(l10n.sourcesDisclaimerBody), findsOneWidget);
    await tester.tap(find.text(l10n.cancel));
    await tester.pumpAndSettle();
    expect(find.text(l10n.sourcesDisclaimerTitle), findsNothing);
  });
}

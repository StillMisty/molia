import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:molia/data/downloads/downloads_repository.dart';
import 'package:molia/data/files/music_folder_tree_io.dart';
import 'package:molia/domain/models/download.dart';
import 'package:molia/l10n/app_localizations.dart';
import 'package:molia/pages/music_folders_page.dart';
import 'package:molia/services/download/download_records.dart';
import 'package:molia/services/download/missing_file_probe.dart';
import 'package:molia/services/local/local_library_service.dart';
import 'package:molia/services/local/music_folder_scanner.dart';
import 'package:molia/services/local/music_folder_watcher.dart';
import 'package:molia/services/local/music_folders.dart';
import 'package:molia/services/notification_service.dart';

import '../support/fake_download_storage.dart';
import '../support/memory_database.dart';
import '../support/notification_recorder.dart';
import '../support/provider_test_scope.dart';

const _folderPath = '/music/rock';

Future<LocalLibraryService> _serviceWithFolder() async {
  SharedPreferences.setMockInitialValues({});
  final db = openMemoryDatabase();
  addTearDown(db.close);
  final folders = MusicFoldersStore();
  await folders.load();
  await folders.add(_folderPath);
  return LocalLibraryService(
    folders: folders,
    scanner: MusicFolderScanner(
      target: _NoopScanTarget(),
      tree: IoMusicFolderTree(),
    ),
    probe: MissingFileProbe(
      records: DownloadRecords(supported: true, initialized: true),
      repository: DownloadsRepository(databaseProvider: () => db),
      storage: FakeDownloadStorage(),
    ),
    watcher: MusicFolderWatcher(
      watch: (_) => const Stream<FileSystemEvent>.empty(),
      onTrigger: (_) async {},
    ),
    canWatch: false,
    canScanOnStartup: false,
    canAddFolder: true,
  );
}

Future<RecordingNotificationService> _pumpPage(
  WidgetTester tester,
  LocalLibraryService service,
) async {
  tester.view.physicalSize = const Size(800, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final notifications = RecordingNotificationService();
  final scope = ProviderTestScope();
  scope.put<LocalLibraryService>(service);
  scope.put<NotificationService>(notifications);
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
        home: const MusicFoldersPage(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return notifications;
}

Future<void> _openRemoveDialog(WidgetTester tester) async {
  await tester.tap(find.byIcon(Icons.more_vert_rounded));
  await tester.pumpAndSettle();
  await tester.tap(find.text('移除').last);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('移除音乐文件夹先确认；取消不移除', (tester) async {
    final service = await _serviceWithFolder();
    final notifications = await _pumpPage(tester, service);

    await _openRemoveDialog(tester);

    expect(find.text('移除文件夹'), findsOneWidget);
    expect(find.textContaining('移除「$_folderPath」'), findsOneWidget);
    expect(find.textContaining('不会删除文件'), findsOneWidget);
    final confirm = find.byKey(const Key('musicFolderRemoveConfirm'));
    expect(confirm, findsOneWidget);
    final confirmText = find.descendant(
      of: confirm,
      matching: find.byType(Text),
    );
    final m3e = M3ETheme.of(tester.element(confirmText));
    expect(
      tester.widget<Text>(confirmText).style?.color,
      m3e.colorScheme.error,
    );

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    expect(service.state.folders, hasLength(1));
    expect(find.text(_folderPath), findsOneWidget);
    expect(notifications.isEmpty, isTrue);
  });

  testWidgets('确认移除音乐文件夹后移除配置并给成功提示', (tester) async {
    final service = await _serviceWithFolder();
    final notifications = await _pumpPage(tester, service);

    await _openRemoveDialog(tester);
    await tester.tap(find.byKey(const Key('musicFolderRemoveConfirm')));
    await tester.pumpAndSettle();

    expect(service.state.folders, isEmpty);
    expect(find.text(_folderPath), findsNothing);
    expect(notifications.last, '已移除文件夹');
  });
}

class _NoopScanTarget implements LocalScanTarget {
  @override
  Future<List<DownloadedTrack>> listImported() async => const [];

  @override
  Future<void> importFile(
    String path, {
    required int sizeBytes,
    required int mtimeMs,
  }) async {}

  @override
  Future<void> refreshFile(
    DownloadedTrack record, {
    required int sizeBytes,
    required int mtimeMs,
  }) async {}

  @override
  Future<void> markMissing(DownloadedTrack record) async {}

  @override
  Future<void> commitBatch(List<LocalScanChange> changes) async {}
}

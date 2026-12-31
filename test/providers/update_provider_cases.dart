import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molia/data/settings/device_settings.dart';
import 'package:molia/domain/models/app_release.dart';
import 'package:molia/providers/update_provider.dart';
import 'package:molia/services/update/update_installer.dart';
import 'package:molia/services/update/update_preferences.dart';
import 'package:molia/services/update/update_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeUpdateService implements UpdateService {
  UpdatePlatformInfo platform = const UpdatePlatformInfo(
    platform: 'linux',
    arch: 'x64',
  );
  bool canInstall = true;
  Completer<void>? canInstallGate;
  Completer<void>? downloadGate;
  Completer<void>? installGate;
  InstallOutcome installOutcome = InstallOutcome.handedOff;
  int canInstallCalls = 0;
  int downloadCalls = 0;
  int installCalls = 0;

  final ReleaseAsset asset = ReleaseAsset(
    platform: 'linux',
    arch: 'x64',
    kind: 'tar.gz',
    url: Uri.parse('https://example.com/molia.tar.gz'),
  );

  final AppRelease release = const AppRelease(
    channel: UpdateChannel.stable,
    version: '2.0.0',
    build: 2,
  );

  @override
  Future<UpdatePlatformInfo> platformInfo() async => platform;

  @override
  Future<bool> canInstallPackages() async {
    canInstallCalls++;
    final gate = canInstallGate;
    if (gate != null) {
      canInstallGate = null;
      await gate.future;
    }
    return canInstall;
  }

  @override
  Future<UpdateCheckResult> check({
    required UpdateChannel channel,
    required String currentVersion,
    required int currentBuild,
  }) async => UpdateCheckResult(release: release, available: true);

  @override
  Future<ReleaseAsset?> selectAsset({
    required AppRelease release,
    required UpdatePlatformInfo platform,
  }) async => asset;

  @override
  Future<DownloadedUpdate> download({
    required AppRelease release,
    required UpdatePlatformInfo platform,
    required void Function(int received, int total) onProgress,
    CancelToken? cancelToken,
  }) async {
    downloadCalls++;
    final gate = downloadGate;
    if (gate != null) {
      downloadGate = null;
      await gate.future;
    }
    return DownloadedUpdate(path: '/tmp/molia-update.tar.gz', asset: asset);
  }

  @override
  Future<InstallOutcome> install({
    required String archivePath,
    required String archiveKind,
  }) async {
    installCalls++;
    final gate = installGate;
    if (gate != null) {
      installGate = null;
      await gate.future;
    }
    return installOutcome;
  }

  @override
  Future<void> openInstallPermissionSettings() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeUpdateService service;
  late UpdateProvider provider;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    service = _FakeUpdateService();
    provider = UpdateProvider(
      service: service,
      preferences: UpdatePreferences(settings: DeviceSettings()),
    );
    await provider.init();
    await provider.check();
    expect(provider.status, UpdateStatus.available);
  });

  tearDown(() => provider.dispose());

  test('downloadAndInstall 连点：同步守卫只允许一次下载 / 安装', () async {
    final gate = Completer<void>();
    service.canInstallGate = gate;
    service.installOutcome = InstallOutcome.needPermission;

    final first = provider.downloadAndInstall();
    final second = provider.downloadAndInstall();
    expect(service.downloadCalls, 0, reason: '权限确认前已占住 in-flight 守卫');
    gate.complete();
    await Future.wait([first, second]);

    expect(service.downloadCalls, 1);
    expect(service.installCalls, 1);
    expect(provider.status, UpdateStatus.downloaded);

    // 操作结束释放守卫：之后的一次新下载仍可进入。
    await provider.downloadAndInstall();
    expect(service.downloadCalls, 2);
  });

  test('installDownloaded 连点：同步守卫只允许一次安装', () async {
    service.installOutcome = InstallOutcome.needPermission;
    await provider.downloadAndInstall();
    expect(provider.status, UpdateStatus.downloaded);
    expect(service.installCalls, 1);

    service.installOutcome = InstallOutcome.handedOff;
    final installGate = Completer<void>();
    service.installGate = installGate;
    final first = provider.installDownloaded();
    final second = provider.installDownloaded();
    installGate.complete();
    await Future.wait([first, second]);

    expect(service.installCalls, 2, reason: '重试安装只执行一次');
    expect(provider.status, UpdateStatus.installing);
  });
}

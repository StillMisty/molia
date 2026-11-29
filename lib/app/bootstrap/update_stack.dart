/// 应用内更新栈：Release 清单 → 下载（sha256 强制校验）→ 平台安装策略
/// （Android 系统安装器 / 桌面替换脚本），以及应用 / 音源脚本的自动检查排期。
///
/// 纯构造（无 IO）：版本号来自平台包信息（CI 用 `--build-name/--build-number`
/// 注入，见 `.agents/skills/molia-release/SKILL.md`），包信息 / 偏好 / 平台信息
/// 的读取收在 [UpdateProvider.start] 里，由组合根在**首帧之后**调用——它们
/// 都不参与首帧内容（见 `post_frame_init.dart`）。
library;

import 'package:flutter/foundation.dart';

import '../../data/downloads/download_notifications.dart';
import '../../data/update/update_downloader.dart';
import '../../data/update/update_manifest_client.dart';
import '../../domain/models/source_script.dart' show SourceUpdatePolicy;
import '../../providers/update_provider.dart';
import '../../services/notification_permission.dart';
import '../../services/update/update_check_coordinator.dart';
import '../../services/update/update_installer.dart';
import '../../services/update/update_notification_presenter.dart';
import '../../services/update/update_preferences.dart';
import '../../services/update/update_service.dart';
import '../../sources/source_manager.dart';

/// 更新栈产物（构造顺序见 [buildUpdateStack]）。
typedef UpdateStack = ({
  UpdatePreferences preferences,
  UpdateProvider provider,
  UpdateCheckCoordinator coordinator,
});

/// 装配更新链路；[quitApp] 是统一退出路径（桌面端替换脚本就绪后由 provider
/// 触发退出，走 flush + 无视关闭策略销毁窗口，否则会被「关闭最小化到托盘」
/// 拦截，替换脚本永远等不到进程退出）。
UpdateStack buildUpdateStack({
  required Future<void> Function() quitApp,
  required SourceManager sourceManager,
}) {
  final updatePreferences = UpdatePreferences();
  final updateProvider = UpdateProvider(
    service: UpdateService(
      client: UpdateManifestClient(
        manifestUrlOverride: () => updatePreferences.manifestUrlOverride,
        downloadPrefix: () => updatePreferences.downloadPrefix,
      ),
      downloader: UpdateDownloader(),
      installer: UpdateInstaller(),
    ),
    preferences: updatePreferences,
    notificationPresenter: UpdateNotificationPresenter(
      notifications: createDownloadNotifications(),
    ),
    // 更新下载走 Android dataSync 前台服务；权限请求仅作用于通知，拒绝
    // 不阻断下载（provider 内 best-effort 调用）。
    ensureNotificationPermission: NotificationPermission.ensureRequested,
    quitApp: quitApp,
  );
  final updateCoordinator = UpdateCheckCoordinator(
    hooks: UpdateCheckHooks(
      appPolicy: () => UpdateCheckPolicy(
        onStartup: updateProvider.checkOnStartup,
        daily: updateProvider.checkDaily,
        lastCheckedAt: updateProvider.lastCheckedAt,
      ),
      sourcePolicy: () {
        final policy = sourceManager.sourceUpdatePolicy;
        return UpdateCheckPolicy(
          onStartup: policy == SourceUpdatePolicy.startup,
          daily: policy == SourceUpdatePolicy.daily,
          lastCheckedAt: sourceManager.sourceUpdateLastCheckedAt,
        );
      },
      checkApp: updateProvider.checkForAutoPrompt,
      // 脚本仓库就绪即可检查；不跟引擎激活串行，避免拖慢启动检查。
      checkSources: () async {
        // 仓库初始化极端情况下卡住时不让自动检查一起悬着：超时按「没有
        // 脚本」处理，下一次每日检查 / 下次启动再试。
        await sourceManager.scriptsReady.timeout(
          const Duration(seconds: 20),
          onTimeout: () {},
        );
        return sourceManager.checkScriptUpdates(
          autoApply: sourceManager.sourceUpdateSilent,
        );
      },
      sourceSettingsReady: () => sourceManager.sourceUpdateSettingsReady,
      settingsListenable: Listenable.merge([
        updateProvider.changes,
        sourceManager.sourceUpdateSettingsChanges,
      ]),
    ),
  );

  return (
    preferences: updatePreferences,
    provider: updateProvider,
    coordinator: updateCoordinator,
  );
}

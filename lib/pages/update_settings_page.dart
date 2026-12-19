import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../domain/models/app_release.dart';
import '../l10n/app_localizations.dart';
import '../providers/app_providers.dart';
import '../providers/update_provider.dart';
import '../widgets/settings/settings_subpage.dart';
import '../widgets/settings/settings_tiles.dart';

// 固定 pattern 与 locale 无关，按模块复用：`DateFormat` 构造要解析 pattern，
// 每次 build 新建是纯浪费（同 `utils/sync_format.dart` 的做法）。
final DateFormat _releaseDateFormat = DateFormat('yyyy-MM-dd');
final DateFormat _checkedAtDateFormat = DateFormat('yyyy-MM-dd HH:mm');

/// 「更新」子页：渠道 / 启动时与每日检查 / 检查更新 / 新版本下载安装 /
/// 关于 / 更新源。
///
/// 从设置首屏「关于 › 检查更新」进入（入口副标题显示当前版本或可更新版本）。
/// 平台差异（Android 系统安装器 / 桌面替换重启 / iOS 不支持）
/// 全部由 [UpdateProvider] 与安装策略层消化，这里只按状态渲染。
class UpdateSettingsPage extends ConsumerWidget {
  const UpdateSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    // 测试等场景可能不提供 provider：显示空页而不是崩溃（入口行同样隐藏）。
    final UpdateState? state = ref.watch(maybeUpdateProvider);
    final UpdateProvider? provider = ref.read(maybeUpdateControllerProvider);

    return SettingsSubPage.body(
      title: l10n.settingsUpdateTitle,
      body: state == null || provider == null
          ? const SizedBox.shrink()
          : SettingsSubPageList(
              children: [
                _UpdateSection(state: state, controller: provider, l10n: l10n),
                // 检查中不展示上一次的结果：否则会把上一次下载过的版本
                // 当成当前可安装版本显示（状态未对齐的观感 bug）。
                if (state.release != null &&
                    state.status != UpdateStatus.upToDate &&
                    state.status != UpdateStatus.checking) ...[
                  const SizedBox(height: kSettingsSectionSpacing),
                  _ReleaseSection(
                    state: state,
                    controller: provider,
                    l10n: l10n,
                  ),
                ],
                const SizedBox(height: kSettingsSectionSpacing),
                _AboutSection(state: state, l10n: l10n),
                const SizedBox(height: kSettingsSectionSpacing),
                _UpdateSourceSection(
                  state: state,
                  controller: provider,
                  l10n: l10n,
                ),
              ],
            ),
    );
  }
}

/// 更新：渠道 / 启动时与每日检查 / 检查更新入口。
class _UpdateSection extends StatelessWidget {
  const _UpdateSection({
    required this.state,
    required this.controller,
    required this.l10n,
  });

  final UpdateState state;
  final UpdateProvider controller;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final busy =
        state.status == UpdateStatus.checking ||
        state.status == UpdateStatus.downloading ||
        state.status == UpdateStatus.installing;
    final installResult = state.installResult;
    return SettingsSectionCard(
      title: l10n.updateSettingsSection,
      children: [
        if (installResult != null) _installResultTile(installResult),
        SettingsChoiceRow<UpdateChannel>(
          key: const Key('settingsUpdateChannelItem'),
          icon: Icons.alt_route_rounded,
          title: l10n.updateChannelTitle,
          subtitle: l10n.updateChannelSubtitle,
          value: state.channel,
          options: [
            (UpdateChannel.stable, l10n.updateChannelStable),
            (UpdateChannel.beta, l10n.updateChannelBeta),
          ],
          // 逐项图标：选中段的对勾替换图标（M3E 分段形态）。
          icons: const {
            UpdateChannel.stable: Icons.verified_rounded,
            UpdateChannel.beta: Icons.science_rounded,
          },
          onChanged: (channel) => unawaited(controller.setChannel(channel)),
        ),
        SettingsSwitchTile(
          switchKey: const Key('settingsUpdateCheckOnStartupSwitch'),
          icon: Icons.rocket_launch_rounded,
          title: l10n.updateCheckOnStartupTitle,
          subtitle: l10n.updateCheckOnStartupSubtitle,
          value: state.checkOnStartup,
          onChanged: (value) => unawaited(controller.setCheckOnStartup(value)),
        ),
        SettingsSwitchTile(
          switchKey: const Key('settingsUpdateCheckDailySwitch'),
          icon: Icons.schedule_rounded,
          title: l10n.updateCheckDailyTitle,
          subtitle: l10n.updateCheckDailySubtitle,
          value: state.checkDaily,
          onChanged: (value) => unawaited(controller.setCheckDaily(value)),
        ),
        SettingsNavTile(
          key: const Key('settingsUpdateCheckItem'),
          icon: Icons.system_update_alt_rounded,
          title: l10n.updateCheckTitle,
          subtitle: updateStatusText(l10n, state),
          // 检查中 / 下载中不允许重复触发；下载中应走发布卡片的取消按钮。
          onTap: busy ? null : () => unawaited(controller.check()),
        ),
      ],
    );
  }

  Widget _installResultTile(UpdateInstallResult result) {
    return switch (result) {
      UpdateInstallResult.succeeded => SettingsInfoTile(
        key: const Key('settingsUpdateInstallResultItem'),
        icon: Icons.check_circle_rounded,
        title: l10n.updateInstallSucceeded(
          state.installResultVersion ?? state.currentVersionLabel,
        ),
        subtitle: '',
      ),
      UpdateInstallResult.incomplete => SettingsInfoTile(
        key: const Key('settingsUpdateInstallResultItem'),
        icon: Icons.error_outline_rounded,
        title: l10n.updateInstallIncomplete,
        subtitle: l10n.updateInstallIncompleteHint,
      ),
    };
  }
}

/// 新版本：版本信息 + 发布说明 + 进度 + 操作按钮。
class _ReleaseSection extends StatelessWidget {
  const _ReleaseSection({
    required this.state,
    required this.controller,
    required this.l10n,
  });

  final UpdateState state;
  final UpdateProvider controller;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final release = state.release!;
    final theme = Theme.of(context);
    final m3e = M3ETheme.of(context);
    final releasedAt = release.releasedAt;
    // 与真正下载共用同一次产物选择：Windows 便携版这里显示的是 zip 大小。
    final size = state.releaseAsset?.size;

    return SettingsSectionCard(
      title: l10n.updateReleaseSection,
      children: [
        SettingsInfoTile(
          key: const Key('settingsUpdateReleaseItem'),
          icon: Icons.new_releases_rounded,
          title: l10n.updateReleaseTitle(release.version),
          subtitle: releasedAt == null
              ? l10n.updateReleaseDateUnknown
              : l10n.updateReleaseDate(_releaseDateFormat.format(releasedAt)),
        ),
        if (size != null)
          SettingsInfoTile(
            key: const Key('settingsUpdateSizeItem'),
            icon: Icons.inventory_2_rounded,
            title: l10n.updatePackageSizeTitle,
            subtitle: _formatPackageSize(size),
          ),
        if (release.notes.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: 4,
              vertical: kSettingsSmallSpacing,
            ),
            // 更新说明直接内联：整页本身可滚动，再套一个 maxHeight 内层
            // 滚动区会出现「滚到一半卡住」的双层滚动。
            child: Text(
              release.notes,
              style: m3e.typeScale.bodySmall.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        if (state.status == UpdateStatus.downloading)
          _DownloadProgress(provider: controller, l10n: l10n),
        _ReleaseActions(state: state, controller: controller, l10n: l10n),
      ],
    );
  }
}

/// 下载进度（高频值走 ValueListenable，不重建整页）。
class _DownloadProgress extends StatelessWidget {
  const _DownloadProgress({required this.provider, required this.l10n});

  final UpdateProvider provider;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final m3e = M3ETheme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: 4,
        vertical: kSettingsSmallSpacing,
      ),
      child: ValueListenableBuilder<UpdateProgress>(
        valueListenable: provider.progress,
        builder: (context, progress, _) {
          final fraction = progress.fraction;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              M3EProgressIndicator.linear(
                value: fraction,
                linearSize: M3EProgressIndicatorSize.m,
                color: theme.colorScheme.primary,
                trackColor: theme.colorScheme.surfaceContainerHighest,
              ),
              const SizedBox(height: kSettingsSmallSpacing),
              Text(
                updateProgressText(l10n, progress),
                style: m3e.typeScale.bodySmall.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// 操作按钮：按状态与平台给出唯一主操作 + 兜底出口。
///
/// 「打开发布页」是主操作的次要出口（自动安装失败时的逃生门），
/// 有主操作时收进 split button 的尾部菜单；没有主操作的平台/状态
/// （iOS、安装中）保留独立文本按钮。
class _ReleaseActions extends StatelessWidget {
  const _ReleaseActions({
    required this.state,
    required this.controller,
    required this.l10n,
  });

  final UpdateState state;
  final UpdateProvider controller;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final status = state.status;
    final platform = state.platform?.platform;
    final canOpenPage =
        state.release?.notesUrl != null && status != UpdateStatus.downloading;
    final permissionMissing = state.failure == UpdateFailureKind.permission;

    final primary = _primaryAction(
      context,
      status,
      platform,
      permissionMissing,
    );

    final actions = <Widget>[];

    if (status == UpdateStatus.downloading) {
      actions.add(
        M3EButton.icon(
          key: const Key('settingsUpdateCancelButton'),
          style: M3EButtonStyle.text,
          onPressed: controller.cancelDownload,
          icon: const Icon(Icons.close_rounded, size: 18),
          label: Text(l10n.updateCancelDownload),
        ),
      );
    } else if (status == UpdateStatus.installing) {
      actions.add(
        Row(
          children: [
            const M3EProgressIndicator.circular(size: 16, strokeWidth: 2),
            const SizedBox(width: kSettingsSmallSpacing),
            Expanded(child: Text(l10n.updateInstallingHint)),
          ],
        ),
      );
    } else if (platform == 'ios') {
      actions.add(Text(l10n.updateIosHint));
    } else if (platform == 'macos') {
      actions.add(Text(l10n.updateMacosHint));
    } else if (primary != null && canOpenPage) {
      actions.add(
        M3ESplitButton<String>(
          key: primary.key,
          label: primary.label,
          leadingIcon: primary.icon,
          style: M3EButtonStyle.filled,
          onPressed: primary.onPressed,
          items: [
            M3ESplitButtonItem<String>(
              value: 'openPage',
              child: Text(l10n.updateOpenDownloadPage),
            ),
          ],
          onSelected: (value) {
            if (value == 'openPage') unawaited(_openReleasePage(context));
          },
        ),
      );
    } else if (primary != null) {
      actions.add(
        M3EButton.icon(
          key: primary.key,
          style: M3EButtonStyle.filled,
          onPressed: primary.onPressed,
          icon: Icon(primary.icon),
          label: Text(primary.label),
        ),
      );
    }

    if (primary == null && canOpenPage) {
      actions.add(
        M3EButton.icon(
          key: const Key('settingsUpdateOpenPageButton'),
          style: M3EButtonStyle.text,
          onPressed: () => unawaited(_openReleasePage(context)),
          icon: const Icon(Icons.open_in_new_rounded, size: 18),
          label: Text(l10n.updateOpenDownloadPage),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(top: kSettingsSmallSpacing),
      child: Wrap(
        spacing: kSettingsSmallSpacing,
        runSpacing: kSettingsSmallSpacing,
        children: actions,
      ),
    );
  }

  /// 当前状态/平台的唯一主操作；iOS / macOS 与安装中无主操作
  /// （只有说明文案 + 打开发布页）。
  ({Key key, IconData icon, String label, VoidCallback onPressed})?
  _primaryAction(
    BuildContext context,
    UpdateStatus status,
    String? platform,
    bool permissionMissing,
  ) {
    if (status == UpdateStatus.downloading ||
        status == UpdateStatus.installing ||
        platform == 'ios' ||
        platform == 'macos') {
      return null;
    }
    if (permissionMissing) {
      return (
        key: const Key('settingsUpdatePermissionButton'),
        icon: Icons.app_settings_alt_rounded,
        label: l10n.updateGrantInstallPermission,
        onPressed: () => unawaited(controller.openInstallPermissionSettings()),
      );
    }
    if (state.hasDownloadedPackage && status != UpdateStatus.available) {
      return (
        key: const Key('settingsUpdateInstallButton'),
        icon: Icons.install_mobile_rounded,
        label: l10n.updateInstallNow,
        onPressed: () => unawaited(controller.installDownloaded()),
      );
    }
    return (
      key: const Key('settingsUpdateDownloadButton'),
      icon: Icons.download_rounded,
      label: l10n.updateDownloadAndInstall,
      onPressed: () => unawaited(controller.downloadAndInstall()),
    );
  }

  Future<void> _openReleasePage(BuildContext context) async {
    final url = state.release?.notesUrl;
    if (url == null) return;
    await launchUrl(url, mode: LaunchMode.externalApplication);
  }
}

/// 关于：当前版本 / 平台 / 项目主页。
class _AboutSection extends StatelessWidget {
  const _AboutSection({required this.state, required this.l10n});

  final UpdateState state;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    final platform = state.platform;
    return SettingsSectionCard(
      title: l10n.updateAboutSection,
      children: [
        SettingsInfoTile(
          key: const Key('settingsUpdateVersionItem'),
          icon: Icons.info_outline_rounded,
          title: l10n.updateCurrentVersion,
          subtitle: state.currentVersionLabel,
        ),
        if (platform != null)
          SettingsInfoTile(
            key: const Key('settingsUpdatePlatformItem'),
            icon: Icons.devices_rounded,
            title: l10n.updatePlatformTitle,
            subtitle: '${platform.platform} · ${platform.arch}',
          ),
        // 项目主页：仓库地址与更新清单/发布目标同源（kUpdateRepository）。
        SettingsNavTile(
          key: const Key('settingsAboutGithubItem'),
          icon: Icons.code_rounded,
          title: l10n.updateGithubTitle,
          subtitle: kUpdateRepository,
          onTap: () => unawaited(_openGithub()),
        ),
      ],
    );
  }

  Future<void> _openGithub() async {
    await launchUrl(
      Uri.parse('https://github.com/$kUpdateRepository'),
      mode: LaunchMode.externalApplication,
    );
  }
}

/// 更新源：更新信息地址与下载镜像前缀（低频，收在页面末尾独立分区）。
class _UpdateSourceSection extends StatelessWidget {
  const _UpdateSourceSection({
    required this.state,
    required this.controller,
    required this.l10n,
  });

  final UpdateState state;
  final UpdateProvider controller;
  final AppLocalizations l10n;

  @override
  Widget build(BuildContext context) {
    return SettingsSectionCard(
      title: l10n.settingsUpdateSourceTitle,
      children: [
        SettingsNavTile(
          key: const Key('settingsUpdateManifestItem'),
          icon: Icons.link_rounded,
          title: l10n.updateManifestOverrideTitle,
          subtitle: state.manifestUrlOverride.isEmpty
              ? l10n.updateManifestOverrideDefault
              : state.manifestUrlOverride,
          onTap: () => _editText(
            context,
            title: l10n.updateManifestOverrideTitle,
            hint: l10n.updateManifestOverrideHint,
            initial: state.manifestUrlOverride,
            onSave: controller.setManifestUrlOverride,
          ),
        ),
        SettingsNavTile(
          key: const Key('settingsUpdateMirrorItem'),
          icon: Icons.cloud_download_rounded,
          title: l10n.updateDownloadPrefixTitle,
          subtitle: state.downloadPrefix.isEmpty
              ? l10n.updateDownloadPrefixDefault
              : state.downloadPrefix,
          onTap: () => _editText(
            context,
            title: l10n.updateDownloadPrefixTitle,
            hint: l10n.updateDownloadPrefixHint,
            initial: state.downloadPrefix,
            onSave: controller.setDownloadPrefix,
          ),
        ),
      ],
    );
  }

  Future<void> _editText(
    BuildContext context, {
    required String title,
    required String hint,
    required String initial,
    required Future<void> Function(String value) onSave,
  }) async {
    final controller = TextEditingController(text: initial);
    final navigator = Navigator.of(context, rootNavigator: true);
    await M3EDialog.show<void>(
      context,
      dialog: M3EDialog(
        title: title,
        content: SizedBox(
          width: settingsDialogWidth(context),
          child: M3ETextField(
            controller: controller,
            placeholder: hint,
            leading: const Icon(Icons.link_rounded),
            autofocus: true,
          ),
        ),
        actions: [
          M3EButton.text(
            onPressed: () => navigator.pop(),
            child: Text(l10n.cancel),
          ),
          M3EButton.filled(
            onPressed: () async {
              await onSave(controller.text);
              navigator.pop();
            },
            child: Text(l10n.saveChanges),
          ),
        ],
      ),
    );
    controller.dispose();
  }
}

/// 检查更新行的状态文案（供页面与设置入口共用）。
String updateStatusText(AppLocalizations l10n, UpdateState state) {
  switch (state.status) {
    case UpdateStatus.idle:
      final last = state.lastCheckedAt;
      return last == null
          ? l10n.updateStatusIdle
          : l10n.updateLastChecked(_checkedAtDateFormat.format(last));
    case UpdateStatus.checking:
      return l10n.updateStatusChecking;
    case UpdateStatus.upToDate:
      return l10n.updateStatusUpToDate;
    case UpdateStatus.available:
      return l10n.updateStatusAvailable(state.release?.version ?? '');
    case UpdateStatus.downloading:
      return l10n.updateStatusDownloading;
    case UpdateStatus.downloaded:
      return l10n.updateStatusDownloaded;
    case UpdateStatus.installing:
      return l10n.updateStatusInstalling;
    case UpdateStatus.error:
      return updateFailureText(l10n, state.failure);
  }
}

/// 失败类别 → 本机化文案。
String updateFailureText(AppLocalizations l10n, UpdateFailureKind? kind) {
  switch (kind) {
    case null:
    case UpdateFailureKind.network:
      return l10n.updateErrorNetwork;
    case UpdateFailureKind.manifestInvalid:
      return l10n.updateErrorManifest;
    case UpdateFailureKind.unsupported:
      return l10n.updateErrorUnsupported;
    case UpdateFailureKind.checksumMismatch:
      return l10n.updateErrorChecksum;
    case UpdateFailureKind.permission:
      return l10n.updateErrorPermission;
    case UpdateFailureKind.notWritable:
      return l10n.updateErrorNotWritable;
    case UpdateFailureKind.installFailed:
      return l10n.updateErrorInstall;
  }
}

/// 安装包大小：MB 一位小数 / KB 整数 / B（单位跨语言一致，不单独走 l10n）。
String _formatPackageSize(int bytes) {
  if (bytes >= 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  if (bytes >= 1024) return '${(bytes / 1024).round()} KB';
  return '$bytes B';
}

/// 下载进度文案（百分比 + 已下载 MB + 速度）。
String updateProgressText(AppLocalizations l10n, UpdateProgress progress) {
  final receivedMb = progress.received / (1024 * 1024);
  final fraction = progress.fraction;
  final percent = fraction == null ? null : (fraction * 100).round();
  final speedMb = progress.bytesPerSecond / (1024 * 1024);
  return l10n.updateDownloadProgress(
    percent == null ? '--' : '$percent',
    receivedMb.toStringAsFixed(1),
    speedMb.toStringAsFixed(1),
  );
}

import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:android_file_picker/android_file_picker.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../providers/app_providers.dart';
import '../services/local/local_library_service.dart';
import '../services/local/music_folder_scanner.dart';
import '../services/local/music_folders.dart';
import '../services/notification_service.dart';
import '../widgets/clamped_menu.dart';
import '../widgets/empty_state.dart';
import '../widgets/settings/settings_subpage.dart';
import '../widgets/settings/settings_tiles.dart';

/// 音乐文件夹：添加 / 移除 / 手动扫描 / 进度与摘要（设备本地配置）。
///
/// 入口在「数据与存储 › 下载设置」；iOS 不展示（没有目录访问）。
class MusicFoldersPage extends ConsumerWidget {
  const MusicFoldersPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final LocalLibraryServiceState? service = ref.watch(
      localLibraryServiceProvider,
    );
    final LocalLibraryService? controller = ref.read(
      localLibraryServiceControllerProvider,
    );
    final folders = service?.folders ?? const <MusicFolder>[];
    return SettingsSubPage(
      title: l10n.musicFoldersTitle,
      children: [
        SettingsSectionCard(
          // 页面顶栏已是「音乐文件夹」，卡内不再重复标题。
          footer: defaultTargetPlatform == TargetPlatform.android
              ? SettingsSectionHint(text: l10n.musicFoldersAndroidNote)
              : null,
          children: [
            SettingsNavTile(
              key: const Key('musicFoldersAdd'),
              icon: Icons.create_new_folder_rounded,
              title: l10n.musicFoldersAdd,
              subtitle: l10n.musicFoldersSubtitle,
              onTap: controller == null
                  ? null
                  : () => _addFolder(ref, l10n, controller),
            ),
            if (service != null && controller != null)
              for (final folder in folders)
                _FolderRow(
                  folder: folder,
                  state: service,
                  controller: controller,
                ),
            if (service != null && controller != null && service.scanning)
              ValueListenableBuilder<ScanProgress?>(
                valueListenable: controller.progressListenable,
                builder: (context, progress, _) => SettingsInfoTile(
                  icon: Icons.hourglass_top_rounded,
                  title: l10n.musicFoldersScanning(progress?.processed ?? 0),
                  subtitle: '',
                  trailing: M3EButton.text(
                    onPressed: controller.cancelScan,
                    child: Text(l10n.musicFoldersCancelScan),
                  ),
                ),
              ),
          ],
        ),
        if (folders.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: kSettingsSectionSpacing),
            child: EmptyState(
              icon: Icons.folder_off_rounded,
              message: l10n.musicFoldersEmptyTitle,
              hint: l10n.musicFoldersEmptyBody,
            ),
          ),
      ],
    );
  }

  Future<void> _addFolder(
    WidgetRef ref,
    AppLocalizations l10n,
    LocalLibraryService service,
  ) async {
    final NotificationService? notifications = ref.read(
      notificationServiceProvider,
    );
    Uri? picked;
    try {
      picked = await FilePicker.pickDirectory(
        dialogTitle: l10n.musicFoldersAdd,
        androidOptions: const FilePickerAndroidOptions(
          safOptions: AndroidSAFOptions(
            grant: AndroidSAFGrant.lifetime,
            accessMode: AndroidSAFAccessMode.readOnly,
            copyToCache: false,
          ),
        ),
      );
    } catch (_) {
      // 选择器本身失败 / provider 拒绝：给可执行提示，不暴露异常文本。
      notifications?.showSnackBar(l10n.musicFoldersReadFailed);
      return;
    }
    if (picked == null) return;
    final locator = picked.isScheme('file')
        ? picked.toFilePath()
        : picked.toString();
    final result = await service.addFolder(locator);
    switch (result) {
      case MusicFolderAddResult.added:
        notifications?.showSnackBar(l10n.musicFoldersAdded);
      case MusicFolderAddResult.duplicate:
        notifications?.showSnackBar(l10n.musicFoldersDuplicate);
      case MusicFolderAddResult.nested:
        notifications?.showSnackBar(l10n.musicFoldersNested);
      case MusicFolderAddResult.invalid:
        notifications?.showSnackBar(l10n.musicFoldersInvalid);
      case MusicFolderAddResult.unreadable:
        notifications?.showSnackBar(l10n.musicFoldersReadFailed);
    }
  }
}

class _FolderRow extends ConsumerWidget {
  const _FolderRow({
    required this.folder,
    required this.state,
    required this.controller,
  });

  final MusicFolder folder;
  final LocalLibraryServiceState state;
  final LocalLibraryService controller;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final scanning = state.scanning && state.scanningFolderId == folder.id;
    return ValueListenableBuilder<ScanProgress?>(
      valueListenable: controller.progressListenable,
      builder: (context, progress, _) => SettingsInfoTile(
        icon: Icons.folder_rounded,
        title: _folderTitle(l10n),
        subtitle: scanning
            ? l10n.musicFoldersScanning(progress?.processed ?? 0)
            : _summaryText(l10n, folder.lastScan),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            M3EIconButton(
              variant: M3EIconButtonVariant.standard,
              icon: Icon(scanning ? Icons.stop_rounded : Icons.refresh_rounded),
              semanticLabel: scanning
                  ? l10n.musicFoldersCancelScan
                  : l10n.musicFoldersRescan,
              onPressed: scanning
                  ? controller.cancelScan
                  : () => unawaited(controller.scanFolder(folder.id)),
            ),
            ClampedMenuEntries(
              position: M3EMenuAnchorPosition.bottomEnd,
              anchorBuilder: (context, open) => M3EIconButton(
                variant: M3EIconButtonVariant.standard,
                icon: const Icon(Icons.more_vert_rounded),
                semanticLabel: l10n.musicFoldersRemove,
                onPressed: open,
              ),
              onSelected: (value) {
                if (value == 'remove') {
                  unawaited(_confirmRemove(context, ref));
                }
              },
              entries: [
                M3EMenuEntry(
                  label: l10n.musicFoldersRemove,
                  value: 'remove',
                  isDestructive: true,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  String _folderTitle(AppLocalizations l10n) =>
      folder.title.isEmpty ? l10n.musicFoldersTitle : folder.title;

  Future<void> _confirmRemove(BuildContext context, WidgetRef ref) async {
    final l10n = AppLocalizations.of(context)!;
    final navigator = Navigator.of(context, rootNavigator: true);
    final confirmed = await M3EDialog.show<bool>(
      context,
      dialog: M3EDialog(
        title: l10n.musicFoldersRemoveConfirmTitle,
        content: Text(l10n.musicFoldersRemoveConfirmBody(_folderTitle(l10n))),
        actions: [
          M3EButton.text(
            onPressed: () => navigator.pop(false),
            child: Text(l10n.cancel),
          ),
          settingsDestructiveAction(
            context,
            key: const Key('musicFolderRemoveConfirm'),
            onPressed: () => navigator.pop(true),
            label: l10n.musicFoldersRemove,
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    try {
      await controller.removeFolder(folder.id);
    } catch (_) {
      if (!context.mounted) return;
      _notify(context, ref, l10n.operationFailed, isError: true);
      return;
    }
    if (!context.mounted) return;
    _notify(context, ref, l10n.musicFoldersRemoved);
  }

  void _notify(
    BuildContext context,
    WidgetRef ref,
    String message, {
    bool isError = false,
  }) {
    final NotificationService? notifications = ref.read(
      maybeNotificationServiceProvider,
    );
    if (notifications != null) {
      if (isError) {
        notifications.showErrorSnackBar(message);
      } else {
        notifications.showSuccessSnackBar(message);
      }
      return;
    }
    M3ESnackbar.show(context, message: message);
  }

  String _summaryText(AppLocalizations l10n, MusicFolderScanSummary? summary) {
    if (summary == null) return l10n.musicFoldersSubtitle;
    if (summary.accessRevoked) return l10n.musicFoldersAccessRevoked;
    if (summary.unavailable) return l10n.musicFoldersUnavailable;
    if (summary.cancelled) return l10n.musicFoldersCancelled;
    return l10n.musicFoldersSummary(
      summary.added,
      summary.updated,
      summary.skipped,
    );
  }
}

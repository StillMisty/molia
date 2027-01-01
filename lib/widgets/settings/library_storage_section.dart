import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../pages/downloads_and_cache_page.dart';
import '../../pages/music_folders_page.dart';
import '../../providers/app_providers.dart';
import '../../services/library/library_add_settings.dart';
import 'settings_section_availability.dart';
import 'settings_tiles.dart';

/// 设置首屏「曲库与存储」卡：本地文件夹、下载与缓存、加入收藏与列表的位置。
///
/// 下载设置、下载管理与缓存管理合并为一个子页；加入位置只有顶部 / 底部两档，
/// 保留行内分段。
class LibraryStorageSection extends ConsumerWidget {
  const LibraryStorageSection({super.key, required this.availability});

  final SettingsSectionAvailability availability;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final LibraryAddSettingsState? settings =
        ref.watch(maybeLibraryAddSettingsProvider) ?? availability.libraryAdd;
    return SettingsSectionCard(
      title: l10n.settingsLibraryStorageTitle,
      icon: Icons.folder_rounded,
      children: [
        // 音乐文件夹：扫描目录、进度 / 摘要与手动重扫（iOS 不展示）。
        if (availability.musicFoldersRowVisible)
          SettingsNavTile(
            key: const Key('settingsMusicFoldersItem'),
            icon: Icons.folder_copy_rounded,
            title: l10n.musicFoldersTitle,
            subtitle: l10n.musicFoldersSubtitle,
            onTap: () => openSettingsSubPage(context, const MusicFoldersPage()),
          ),
        // 下载与缓存：保存位置 / 任务入口 / 缓存策略与清理。
        SettingsNavTile(
          key: const Key('settingsDownloadsAndCacheItem'),
          icon: Icons.download_for_offline_rounded,
          title: l10n.settingsDownloadsAndCacheTitle,
          subtitle: l10n.settingsDownloadsAndCacheSubtitle,
          onTap: () =>
              openSettingsSubPage(context, const DownloadsAndCachePage()),
        ),
        if (settings != null)
          SettingsChoiceRow<LibraryAddPosition>(
            key: const Key('settingsLibraryAddPositionItem'),
            icon: Icons.playlist_add_rounded,
            title: l10n.settingsLibraryAddPosition,
            subtitle: l10n.settingsLibraryAddPositionSubtitle,
            value: settings.position,
            options: [
              (LibraryAddPosition.top, l10n.settingsLibraryAddPositionTop),
              (
                LibraryAddPosition.bottom,
                l10n.settingsLibraryAddPositionBottom,
              ),
            ],
            onChanged: (value) => ref
                .read(libraryAddSettingsControllerProvider)
                ?.setPosition(value),
          ),
      ],
    );
  }
}

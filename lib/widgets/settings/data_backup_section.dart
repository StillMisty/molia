import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../pages/backup_restore_page.dart';
import '../../pages/listening_sync_page.dart';
import '../../pages/play_statistics_page.dart';
import '../../pages/sync_settings_page.dart';
import 'settings_section_availability.dart';
import 'settings_tiles.dart';

/// 设置首屏「数据与同步」卡：听歌统计、跨设备同步、听歌记录（Last.fm /
/// ListenBrainz）、备份与恢复。
///
/// 四件事都围绕「数据怎么留、怎么走」：统计留着看，同步发到别的设备，
/// 听歌记录上报到第三方服务，备份导出到文件。导出 / 导入 / 收藏迁移下沉到
/// 「备份与恢复」子页。
class DataBackupSection extends StatelessWidget {
  const DataBackupSection({super.key, required this.availability});

  final SettingsSectionAvailability availability;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    // 完整备份只经同步引擎的适配器收集/合并；引擎未挂载（测试）时导出 /
    // 导入按失败处理（没有可回退的旧数据源），入口仍然可见。
    final statistics = availability.statistics;
    return SettingsSectionCard(
      title: l10n.settingsDataBackupTitle,
      icon: Icons.sync_rounded,
      children: [
        // 听歌统计：事件级采集（本机），播放次数 / 热力图 / 导出。
        // 采集开关在统计页内，首屏只留入口。
        if (statistics != null)
          SettingsNavTile(
            key: const Key('settingsPlayStatisticsItem'),
            icon: Icons.insights_rounded,
            title: l10n.statsTitle,
            subtitle: l10n.statsSettingsSubtitle,
            onTap: () =>
                openSettingsSubPage(context, const PlayStatisticsPage()),
          ),
        if (availability.hasSync)
          SettingsNavTile(
            key: const Key('settingsSyncItem'),
            icon: Icons.sync_rounded,
            title: l10n.settingsSyncTitle,
            subtitle: l10n.settingsSyncItemSubtitle,
            onTap: () => openSettingsSubPage(context, const SyncSettingsPage()),
          ),
        // 听歌记录：一个入口覆盖 Last.fm / ListenBrainz，默认关闭。
        if (availability.hasScrobble)
          SettingsNavTile(
            key: const Key('settingsListeningSyncItem'),
            icon: Icons.sync_rounded,
            title: l10n.settingsListeningSyncTitle,
            subtitle: l10n.settingsListeningSyncSubtitle,
            onTap: () =>
                openSettingsSubPage(context, const ListeningSyncPage()),
          ),
        // 备份与恢复：完整备份 / 导入 / LX 收藏迁移。
        SettingsNavTile(
          key: const Key('settingsBackupRestoreItem'),
          icon: Icons.settings_backup_restore_rounded,
          title: l10n.settingsBackupRestoreTitle,
          subtitle: l10n.settingsBackupRestoreSubtitle,
          onTap: () => openSettingsSubPage(context, const BackupRestorePage()),
        ),
      ],
    );
  }
}

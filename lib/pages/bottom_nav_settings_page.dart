import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../providers/app_providers.dart';
import '../providers/nav_provider.dart';
import '../widgets/nav_destination_style.dart';
import '../widgets/settings/settings_reorderable_rows.dart';
import '../widgets/settings/settings_subpage.dart';
import '../widgets/settings/settings_tiles.dart';

/// 设置 › 通用 › 底部导航：拖拽排序 + 显示/隐藏（至少保留 1 个）。
///
/// 三条拖拽列表不占设置首屏：低频、手势重（拖拽与开关互不抢），单独一页
/// 能给出足够行距与提示。关闭「记住上次页面」时锁定启动首页，其余情况即时
/// 生效并持久化。
class BottomNavSettingsPage extends ConsumerWidget {
  const BottomNavSettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final navState = ref.watch(navProvider);
    final nav = ref.read(navProvider.notifier);
    final order = navState.order;

    return SettingsSubPage(
      title: l10n.settingsBottomNavTitle,
      children: [
        SettingsSectionCard(
          footer: SettingsSectionHint(text: l10n.settingsBottomNavHint),
          children: [
            SettingsReorderableRows(
              itemCount: order.length,
              itemKey: (index) => ValueKey(order[index]),
              itemBuilder: (context, index) =>
                  _buildRow(context, ref, l10n, nav, order[index], index),
              onReorder: (oldIndex, newIndex) =>
                  nav.reorder(oldIndex, newIndex),
            ),
          ],
        ),
        SettingsSectionCard(
          children: [
            SettingsSwitchTile(
              switchKey: const Key('settingsBottomNavHideOnScroll'),
              icon: Icons.swipe_vertical_rounded,
              title: l10n.settingsBottomNavHideOnScrollTitle,
              subtitle: l10n.settingsBottomNavHideOnScrollSubtitle,
              value: navState.hideBottomBarOnScroll,
              onChanged: (value) => nav.setHideBottomBarOnScroll(value),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildRow(
    BuildContext context,
    WidgetRef ref,
    AppLocalizations l10n,
    NavProvider nav,
    ShellDestination destination,
    int index,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final label = destination.label(l10n);
    // 启动首页锁定：关闭「记住上次页面」时首页就是实际落点，置灰并要求先
    // 改首页；开启恢复时首页只是兜底，不锁。已是不可见的不一致态不禁用，
    // 否则用户无法把它重新打开（想关先改首页只在可见时成立）。
    final locked =
        !nav.restoreLastDestination &&
        destination == nav.homeDestination &&
        nav.isVisible(destination);

    return SettingsSwitchTile(
      // 图标用实心变体（与底栏/侧栏选中态一致，识别度更好）。
      icon: destination.settingsIcon,
      title: label,
      subtitle: locked ? l10n.settingsBottomNavKeepHome : '',
      value: nav.isVisible(destination),
      enabled: !locked,
      trailing: ReorderableDragStartListener(
        index: index,
        child: Icon(Icons.drag_handle_rounded, color: scheme.onSurfaceVariant),
      ),
      onChanged: (bool value) async {
        // 置灰后正常不可达；留作并发/同步改变状态时的兜底拒绝提示。
        final accepted = await nav.setVisible(destination, value);
        if (!accepted && context.mounted) {
          ref
              .read(notificationServiceProvider)
              .showSnackBar(l10n.settingsBottomNavKeepOne);
        }
      },
    );
  }
}

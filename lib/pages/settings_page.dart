import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../providers/app_providers.dart';
import '../services/window/tray_settings.dart';
import '../providers/nav_provider.dart';
import '../theme/m3e_context.dart';
import '../widgets/app_section_header.dart';
import '../widgets/responsive.dart';
import '../widgets/adaptive_layout.dart';
import '../widgets/settings/about_settings_section.dart';
import '../widgets/settings/appearance_settings_section.dart';
import '../widgets/settings/data_backup_section.dart';
import '../widgets/settings/desktop_settings_section.dart';
import '../widgets/settings/general_settings_section.dart';
import '../widgets/settings/library_storage_section.dart';
import '../widgets/settings/network_settings_section.dart';
import '../widgets/settings/playback_settings_section.dart';
import '../widgets/settings/settings_section_availability.dart';
import '../widgets/settings/settings_section_grid.dart';
import '../widgets/settings/settings_subpage.dart';
import '../widgets/settings/settings_tiles.dart';
import 'lyrics_display/desktop_lyrics_settings_page.dart';
import 'lyrics_display/lyrics_content_settings_page.dart';

/// 宽屏设置弹层宽度（首屏两列画布上限）。
///
/// 弹层宿主在 `widgets/settings/settings_sheet.dart` 用同一常量封顶弹层宽度；
/// 两列启用判据由壳层解析的宽度档位（expanded）给出
/// （见 desktop_layout.dart）；列宽不随窗口继续变宽，子页是长表单保持单列。
const double kSettingsSheetDesktopWidth = 880;

/// 设置首屏内容：分区卡片 + 子页入口。
///
/// 只负责内容；弹层宿主、内层 Navigator 与预测返回归属在
/// `widgets/settings/settings_sheet.dart`。独立挂载（测试等）时照常渲染，
/// 子页经 `openSettingsSubPage` push 到最近的 Navigator。
class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key, this.scrollController});

  /// 弹层滚动控制器（独立挂载时为 null，走默认行为）。
  final ScrollController? scrollController;

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        // 首屏直达的桌面歌词入口按能力显隐：打开设置时先复查一次。
        ref.read(lyricsDisplayControllerProvider)?.refreshCapabilities();
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      // 从系统「显示在其他应用上层」授权页返回：复查桌面歌词能力。
      ref.read(lyricsDisplayControllerProvider)?.refreshCapabilities();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    // 可选服务分两类取用：
    // - 值会直接改本页某一行（省流 / 换源 / 音频焦点 / 歌词能力 / 导航 / 托盘 /
    //   更新）→ watch：它们变化时整页要重算行；
    // - 只决定「有没有」的服务 → read：挂载关系由组合根在启动时固定，不值得
    //   为同步进度之类的通知重建九张卡。
    ref.watch(navProvider);
    final availability = SettingsSectionAvailability(
      dataSaver: ref.watch(maybeDataSaverServiceProvider),
      sourceSwap: ref.watch(maybeSourceSwapSettingsProvider),
      audioFocus: ref.watch(audioFocusSettingsControllerProvider),
      lyricsDisplay: ref.watch(maybeLyricsDisplayProvider),
      nav: ref.read(navProvider.notifier),
      tray: ref.read(traySettingsProvider.notifier),
      update: ref.watch(maybeUpdateProvider),
      sources: ref.read(maybeSourcesControllerProvider),
      scrobble: ref.read(maybeScrobbleControllerProvider),
      libraryAdd: ref.read(maybeLibraryAddSettingsProvider),
      statistics: ref.read(playStatisticsServiceProvider),
      sync: ref.read(maybeSyncControllerProvider),
    );
    // 两列流式需要比单列舒适行宽（`maxWidth`）更宽的画布：上限取设置弹层
    // 宽度，两列各占约半宽；单列沿用 `maxWidth` 不变。判据只由宽度档位
    // （expanded）给出，不看桌面平台标记。
    final twoColumn = AdaptiveLayoutScope.of(context).isExpanded;

    return SingleChildScrollView(
      // 挂弹层的滚动控制器：拖动列表到顶后继续下滑可收缩/关闭弹层。
      controller: widget.scrollController,
      // 设置页只作为底部弹层/对话框内容出现，状态栏 padding 由弹层承担，
      // 这里再加会造成顶部大片空白；页边距与子页共用 modal 响应式档位。
      padding: settingsPagePadding(context),
      child: ResponsivePageContainer(
        pageType: ResponsivePageType.modal,
        maxWidth: twoColumn ? kSettingsSheetDesktopWidth : null,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _chromeHeader(context, l10n),
            SettingsSectionGrid(
              twoColumn: twoColumn,
              // 宽屏按内容量分列：外观 / 歌词 / 曲库 / 通用在左，播放 /
              // 音源与在线服务 / 数据与同步 / 桌面 / 关于在右；九张卡按
              // 「同一类事情」聚合，同类不跨卡。
              startColumn: const {0, 2, 4, 6},
              children: [
                const AppearanceSettingsSection(),
                PlaybackSettingsSection(availability: availability),
                _lyricsSection(context, l10n, availability: availability),
                NetworkSettingsSection(availability: availability),
                LibraryStorageSection(availability: availability),
                DataBackupSection(availability: availability),
                GeneralSettingsSection(availability: availability),
                if (isDesktopPlatform())
                  DesktopSettingsSection(availability: availability),
                AboutSettingsSection(availability: availability),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// 轻量首屏标题区：桌面弹窗补关闭入口；移动端底部弹层已有拖拽把手与
  /// 预测返回，只显示标题，不叠第二层 AppBar。
  Widget _chromeHeader(BuildContext context, AppLocalizations l10n) {
    final canClose =
        isDesktopPlatform() &&
        Navigator.of(context, rootNavigator: true).canPop();
    return Padding(
      padding: const EdgeInsets.only(bottom: kSettingsElementSpacing),
      child: AppSectionHeader(
        title: l10n.settingsTitle,
        trailing: canClose
            ? M3EIconButton(
                key: const Key('settingsCloseButton'),
                variant: M3EIconButtonVariant.standard,
                icon: const Icon(Icons.close_rounded),
                semanticLabel: l10n.close,
                onPressed: () =>
                    Navigator.of(context, rootNavigator: true).maybePop(),
              )
            : null,
      ),
    );
  }

  /// 歌词：桌面歌词 / 歌词与输出（两条叶子入口）。
  ///
  /// 桌面歌词入口按悬浮窗能力显隐；通知栏·锁屏与车机歌词并进「歌词与输出」
  /// 子页，由该页按媒体会话能力分段展示，不再占首屏一行。
  Widget _lyricsSection(
    BuildContext context,
    AppLocalizations l10n, {
    required SettingsSectionAvailability availability,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSectionCard(
          title: l10n.settingsLyricsSection,
          children: [
            if (availability.desktopLyricsVisible)
              SettingsNavTile(
                key: const Key('settingsDesktopLyricsItem'),
                icon: Icons.picture_in_picture_alt_rounded,
                title: l10n.lyricsDesktopTitle,
                subtitle: l10n.lyricsDesktopEntrySubtitle,
                onTap: () => openSettingsSubPage(
                  context,
                  const DesktopLyricsSettingsPage(),
                ),
              ),
            SettingsNavTile(
              key: const Key('settingsLyricsContentItem'),
              icon: Icons.lyrics_rounded,
              title: l10n.lyricsContentTitle,
              subtitle: l10n.lyricsContentSubtitle,
              onTap: () => openSettingsSubPage(
                context,
                const LyricsContentSettingsPage(),
              ),
            ),
          ],
        ),
        // 桌面歌词与系统媒体两路输出都不可用：给一句解释，而不是静默只剩一条
        // 入口。
        if (availability.noLyricsOutputs)
          _lyricsSectionHint(context, l10n.lyricsDisplayUnsupported),
      ],
    );
  }

  Widget _lyricsSectionHint(BuildContext context, String text) {
    return Padding(
      padding: const EdgeInsets.only(top: kSettingsSectionSpacing),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: context.typeScale.bodyMedium.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

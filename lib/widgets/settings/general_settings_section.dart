import 'dart:async';

import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../pages/bottom_nav_settings_page.dart';
import '../../providers/nav_provider.dart';
import '../../services/app_branding_service.dart';
import '../../services/discover_settings.dart';
import '../../services/haptics.dart';
import '../../services/language_service.dart';
import '../app_dialogs.dart';
import '../nav_destination_style.dart';
import 'settings_section_availability.dart';
import 'settings_tiles.dart';

/// 设置首屏「通用」卡：启动时打开 / 底部导航 / 应用语言 / 震动反馈 /
/// 应用名称。
///
/// 「启动时打开」把原「记住上次页面」开关与条件启动页行合并成单一选择：
/// 选项为「上次停留的页面」+ 所有可见一级页面；仍投影到原有的
/// restoreLastDestination 与 homeDestination 两个键。隐藏页不出现在选项里，
/// 存储首页指向隐藏页时显示实际生效的兜底页，并在选择时规范化写入。
class GeneralSettingsSection extends StatefulWidget {
  const GeneralSettingsSection({super.key, required this.availability});

  final SettingsSectionAvailability availability;

  @override
  State<GeneralSettingsSection> createState() => _GeneralSettingsSectionState();
}

class _GeneralSettingsSectionState extends State<GeneralSettingsSection> {
  /// 当前语言偏好（null = 跟随系统）；异步装载一次，切换后本地更新。
  Locale? _locale;

  @override
  void initState() {
    super.initState();
    unawaited(_loadLanguage());
  }

  Future<void> _loadLanguage() async {
    final locale = await LanguageService.getSavedLocale();
    if (!mounted) return;
    setState(() => _locale = locale);
  }

  /// 行内切换语言：localeNotifier 驱动界面立即生效，即反馈，无需成功提示。
  ///
  /// [LanguageService.setAppLocale] 自身吞掉平台通道与持久化错误（失败只记
  /// 日志、偏好仍尽力保存），因此这里没有可展示的失败路径。
  Future<void> _setLanguage(String value) async {
    final locale = switch (value) {
      'en' => const Locale('en'),
      'zh' => const Locale('zh'),
      _ => null, // system
    };
    await LanguageService.setAppLocale(locale);
    if (!mounted) return;
    setState(() => _locale = locale);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    // 测试等场景可能不提供 NavProvider：缺省时隐藏导航相关行。
    final nav = widget.availability.nav;
    return SettingsSectionCard(
      title: l10n.settingsGeneralTitle,
      icon: Icons.tune_rounded,
      children: [
        if (nav != null) ...[
          _StartupDestinationRow(provider: nav),
          SettingsNavTile(
            key: const Key('settingsBottomNavItem'),
            icon: Icons.dashboard_customize_rounded,
            title: l10n.settingsBottomNavTitle,
            subtitle: l10n.settingsBottomNavSubtitle,
            onTap: () =>
                openSettingsSubPage(context, const BottomNavSettingsPage()),
          ),
        ],
        SettingsSelectRow<String>(
          key: const Key('settingsLanguageItem'),
          icon: Icons.language_rounded,
          title: l10n.languageSettingTitle,
          value: _locale?.languageCode ?? 'system',
          options: [
            ('system', l10n.languageSystem),
            ('en', l10n.languageEnglish),
            ('zh', l10n.languageSimplifiedChinese),
          ],
          onChanged: _setLanguage,
        ),
        ValueListenableBuilder<bool>(
          valueListenable: HapticsService.enabledNotifier,
          builder: (context, hapticsEnabled, _) => SettingsSwitchTile(
            switchKey: const Key('settingsHapticsSwitch'),
            icon: Icons.vibration_rounded,
            title: l10n.settingsHapticsTitle,
            subtitle: l10n.settingsHapticsSubtitle,
            value: hapticsEnabled,
            onChanged: HapticsService.setEnabled,
          ),
        ),
        if (widget.availability.discoverSettings != null)
          _ShowHotSearchesRow(settings: widget.availability.discoverSettings!),
        ValueListenableBuilder<String>(
          valueListenable: AppBrandingService.titleNotifier,
          builder: (context, appTitle, _) => SettingsNavTile(
            key: const Key('settingsAppTitleItem'),
            icon: Icons.badge_rounded,
            title: l10n.settingsAppTitle,
            subtitle: appTitle,
            onTap: () => _showAppTitleDialog(context, l10n),
          ),
        ),
      ],
    );
  }

  /// 自定义应用名称：文本输入弹层（空白回退默认名称 Molia）。
  Future<void> _showAppTitleDialog(
    BuildContext context,
    AppLocalizations l10n,
  ) async {
    final controller = TextEditingController(
      text: AppBrandingService.titleNotifier.value,
    );
    final result = showAppFormDialog<void>(
      context,
      title: l10n.settingsAppTitleDialogTitle,
      confirmLabel: l10n.saveChanges,
      cancelLabel: l10n.cancel,
      contentBuilder: (context, form) => M3ETextField(
        controller: controller,
        label: l10n.settingsAppTitleHint,
        leading: const Icon(Icons.badge_rounded),
        maxLength: AppBrandingService.maxLength,
        autofocus: true,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => form.submit(),
      ),
      onSubmit: (form) async {
        await AppBrandingService.setTitle(controller.text);
        form.close();
      },
    );
    await result;
    controller.dispose();
  }
}

/// 「显示热搜」开关行：值订阅与写入都在同一个 [DiscoverSettings] 实例上。
class _ShowHotSearchesRow extends StatelessWidget {
  const _ShowHotSearchesRow({required this.settings});

  final DiscoverSettings settings;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return ListenableBuilder(
      listenable: settings.changes,
      builder: (context, _) => SettingsSwitchTile(
        switchKey: const Key('settingsShowHotSearchesSwitch'),
        icon: Icons.trending_up_rounded,
        title: l10n.settingsHotSearchesTitle,
        subtitle: l10n.settingsHotSearchesSubtitle,
        value: settings.showHotSearches,
        onChanged: (value) => unawaited(settings.setShowHotSearches(value)),
      ),
    );
  }
}

/// 启动落点单选行：值 null 表示「上次停留的页面」，否则是可见一级页面。
///
/// 隐藏页不列进选项；存储首页若因同步变隐藏，显示实际生效的兜底页并在
/// 用户选择时规范化写回。
class _StartupDestinationRow extends StatelessWidget {
  const _StartupDestinationRow({required this.provider});

  final NavProvider provider;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final nav = provider;
    final storedHome = nav.homeDestination;
    final effectiveHome = nav.effectiveHomeDestination;
    final restore = nav.restoreLastDestination;
    final hiddenFallback = !restore && !nav.isVisible(storedHome);
    final subtitle = hiddenFallback
        ? l10n.settingsStartupPageHidden(
            storedHome.label(l10n),
            effectiveHome.label(l10n),
          )
        : l10n.settingsStartupPageSubtitle;
    return SettingsSelectRow<ShellDestination?>(
      key: const Key('settingsStartupPageItem'),
      icon: Icons.rocket_launch_rounded,
      title: l10n.settingsStartupPageTitle,
      subtitle: subtitle,
      value: restore ? null : effectiveHome,
      options: [
        (null, l10n.settingsStartupLastPage),
        for (final destination in nav.visibleDestinations)
          (destination, destination.label(l10n)),
      ],
      icons: {
        null: Icons.history_rounded,
        for (final destination in ShellDestination.values)
          destination: destination.settingsIcon,
      },
      onChanged: (value) => unawaited(nav.setStartupDestination(value)),
    );
  }
}

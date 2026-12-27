import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../providers/app_providers.dart';
import '../services/global_hotkeys.dart';
import '../services/shortcut_bindings.dart';
import '../services/shortcut_settings.dart';
import '../services/shortcuts.dart';
import '../services/window/app_tray.dart';
import '../services/window/window_chrome.dart';
import '../theme/app_semantic_colors.dart';
import '../theme/m3e_context.dart';
import '../widgets/card_list_surface.dart';
import '../widgets/settings/settings_subpage.dart';
import '../widgets/settings/settings_tiles.dart';
import '../widgets/settings/shortcut_recorder_tile.dart';

/// 快捷键设置子页：软件内 / 全局两组的总开关与绑定自定义。
///
/// 从设置 › 通用进入，在设置弹层内部导航（见 `settings_sheet.dart`）。
/// 绑定校验（全局必须带修饰键、同组不重复、回默认目标同样查占用）由
/// [ShortcutSettings.setBinding] 兜底，拒绝原因由服务层分类
/// （[ShortcutBindingResult]）；本页只做文案映射：缺修饰键 / 平台不支持走
/// Snackbar，同组冲突走「确认后互换两者绑定」的引导弹层
/// （[showShortcutSwapDialog]）。
class ShortcutSettingsPage extends ConsumerStatefulWidget {
  const ShortcutSettingsPage({super.key});

  @override
  ConsumerState<ShortcutSettingsPage> createState() =>
      _ShortcutSettingsPageState();
}

class _ShortcutSettingsPageState extends ConsumerState<ShortcutSettingsPage> {
  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    // 快照负责重建，命令仍落在组合根登记的单例上（ADR-0041）。
    final snapshot = ref.watch(shortcutSettingsProvider);
    final settings = ref.read(shortcutSettingsControllerProvider);
    return SettingsSubPage(
      title: l10n.settingsShortcutsTitle,
      children: [
        _buildScopeCard(context, l10n, snapshot, settings, ShortcutScope.inApp),
        const SizedBox(height: kSettingsSectionSpacing),
        _buildScopeCard(
          context,
          l10n,
          snapshot,
          settings,
          ShortcutScope.global,
        ),
      ],
    );
  }

  /// 一个分组的卡片：总开关 + 全部绑定行 + 组级恢复默认。
  Widget _buildScopeCard(
    BuildContext context,
    AppLocalizations l10n,
    ShortcutSettingsState snapshot,
    ShortcutSettings settings,
    ShortcutScope scope,
  ) {
    final inApp = scope == ShortcutScope.inApp;
    final bindings = inApp ? snapshot.inAppBindings : snapshot.globalBindings;
    final enabled = inApp ? snapshot.inAppEnabled : snapshot.globalEnabled;
    final hasOverrides = ShortcutBindings.commandsOf(scope)
        .any(bindings.isOverridden);
    return SettingsSectionCard(
      title: inApp ? l10n.shortcutsInAppSection : l10n.shortcutsGlobalSection,
      footer: _scopeFooter(l10n, scope),
      children: [
        SettingsSwitchTile(
          switchKey: inApp
              ? const Key('shortcutsEnabledSwitch')
              : const Key('shortcutsGlobalEnabledSwitch'),
          icon: inApp ? Icons.keyboard_rounded : Icons.public_rounded,
          title: inApp
              ? l10n.shortcutsEnabledSwitch
              : l10n.shortcutsGlobalEnabledSwitch,
          // 组说明放卡片 footer（开关行本身只留标题，避免同页重复文案）。
          subtitle: '',
          value: enabled,
          onChanged: (value) => unawaited(
            inApp
                ? settings.setInAppEnabled(value)
                : settings.setGlobalEnabled(value),
          ),
        ),
        // 显示主窗口依赖窗口能力：没有实现的平台（Android / iOS）不摆死行，
        // 注册侧也按同一判定跳过（见 GlobalHotkeys）。
        for (final command in ShortcutBindings.commandsOf(scope).where(
          (command) =>
              command != ShortcutCommand.showMainWindow ||
              WindowChrome.isSupported,
        ))
          ShortcutRecorderTile(
            key: Key('shortcutRow_${scope.name}_${command.name}'),
            icon: _actionIcon(command),
            title: _actionLabel(l10n, command),
            combo: bindings.comboFor(command)!,
            overridden: bindings.isOverridden(command),
            resetKey: Key('shortcutReset_${scope.name}_${command.name}'),
            // 回默认与录制共用提交管线：默认组合被别的动作占着（曾互换过
            // 绑定）时同样弹互换确认，不直接清覆盖。
            onReset: () =>
                unawaited(_applyBinding(settings, scope, command, null)),
            onRecorded: (combo) =>
                unawaited(_applyBinding(settings, scope, command, combo)),
          ),
        _ResetScopeTile(
          key: Key('shortcutResetAll_${scope.name}'),
          enabled: hasOverrides,
          onPressed: () => unawaited(_confirmResetScope(settings, scope)),
        ),
      ],
    );
  }

  /// 重置整组绑定前先确认：覆盖项会一次性丢失，且没有撤销。
  Future<void> _confirmResetScope(
    ShortcutSettings settings,
    ShortcutScope scope,
  ) async {
    final l10n = AppLocalizations.of(context)!;
    final navigator = Navigator.of(context, rootNavigator: true);
    final confirmed = await M3EDialog.show<bool>(
      context,
      dialog: M3EDialog(
        title: l10n.shortcutsResetAll,
        content: Text(l10n.shortcutsResetAllConfirm),
        actions: [
          M3EButton.text(
            onPressed: () => navigator.pop(false),
            child: Text(l10n.cancel),
          ),
          settingsDestructiveAction(
            context,
            onPressed: () => navigator.pop(true),
            label: l10n.shortcutsResetAll,
          ),
        ],
      ),
    );
    if (confirmed == true) await settings.resetScope(scope);
  }

  /// 分组说明：软件内 / 全局各自的生效口径；全局在 Linux 上额外提示
  /// Wayland 无法注册系统级热键（口径同通用页的托盘 hint：仅 Linux 提醒）。
  Widget _scopeFooter(AppLocalizations l10n, ShortcutScope scope) {
    if (scope == ShortcutScope.inApp) {
      return SettingsSectionHint(text: l10n.shortcutsInAppHint);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSectionHint(text: l10n.shortcutsGlobalHint),
        // 注册失败（被别的应用占用 / 系统不支持 / 用户拒绝）时给出可见反馈：
        // lastError 由 GlobalHotkeys 逐条记录，这里只是展示，不参与判定。
        if (scope == ShortcutScope.global && GlobalHotkeys.lastError != null)
          _ShortcutRegistrationFailureHint(
            text: l10n.shortcutsGlobalFailed(GlobalHotkeys.lastError!),
          ),
        if (AppTray.isLinuxDesktop)
          SettingsSectionHint(text: l10n.shortcutsGlobalLinuxHint),
      ],
    );
  }

  /// 提交一次绑定变更（录制新组合，或 [combo] 为 null 的单行回默认）。
  ///
  /// 成功静默（行内文案即反馈）；拒绝原因由服务层分类
  /// （[ShortcutBindingResult]）：缺修饰键 / 平台不支持保持 Snackbar；
  /// 同组冲突弹确认层，确认后互换两者绑定。
  Future<void> _applyBinding(
    ShortcutSettings settings,
    ShortcutScope scope,
    ShortcutCommand command,
    ShortcutCombo? combo,
  ) async {
    final result = await settings.setBinding(scope, command, combo);
    if (!mounted) return;
    final l10n = AppLocalizations.of(context)!;
    switch (result) {
      case ShortcutBindingAccepted():
        return;
      case ShortcutBindingConflict(:final other, :final target):
        await _offerSwap(settings, scope, command, other, target);
      case ShortcutBindingRejected(reason: final reason):
        _notifyRejection(l10n, reason);
    }
  }

  /// 拒绝原因 → Snackbar 文案。
  ///
  /// 同组冲突不在这里（[_applyBinding] 分流到互换引导）；unknownAction
  /// 从页面不可达——行集来自 `commandsOf`，真发生时静默即可（绑定未变）。
  void _notifyRejection(
    AppLocalizations l10n,
    ShortcutBindingRejection reason,
  ) {
    switch (reason) {
      case ShortcutBindingRejection.unsupportedKey:
        // 平台只接受字母 / 数字 / F1–F12 / 空格（系统 API 限制）。
        ref
            .read(notificationServiceProvider)
            .showSnackBar(l10n.shortcutsGlobalUnsupportedKey);
      case ShortcutBindingRejection.missingModifier:
        ref
            .read(notificationServiceProvider)
            .showSnackBar(l10n.shortcutsGlobalNeedsModifier);
      case ShortcutBindingRejection.unknownAction:
        return;
    }
  }

  /// 冲突引导：说明替换将互换两者绑定，确认后执行互换并反馈结果。
  ///
  /// [target] 是本次想写入的组合。对话框存续期间设置可能被改写（如应用
  /// 远端设置触发的 reload 同步回写），确认后先复核冲突仍成立——占用者
  /// 仍是 [other] 且仍持有 [target]——再互换；不成立则不写入，按冲突
  /// 兜底文案提示（绑定没有变化）。
  Future<void> _offerSwap(
    ShortcutSettings settings,
    ShortcutScope scope,
    ShortcutCommand command,
    ShortcutCommand other,
    ShortcutCombo target,
  ) async {
    final l10n = AppLocalizations.of(context)!;
    final confirmed = await showShortcutSwapDialog(
      context,
      actionLabel: _actionLabel(l10n, other),
    );
    if (!confirmed || !mounted) return;
    final bindings = scope == ShortcutScope.inApp
        ? settings.inAppBindings
        : settings.globalBindings;
    if (bindings.conflictWith(target, exclude: command) != other) {
      ref
          .read(notificationServiceProvider)
          .showSnackBar(l10n.shortcutsConflict(_actionLabel(l10n, other)));
      return;
    }
    final swapped = await settings.swapBindings(scope, command, other);
    if (!mounted) return;
    ref
        .read(notificationServiceProvider)
        .showSnackBar(
          swapped
              ? l10n.shortcutsSwapDone(_actionLabel(l10n, other))
              // 互换本不应失败（冲突方必属同组）；真失败时退回冲突提示，
              // 至少让用户知道绑定没有变化。
              : l10n.shortcutsConflict(_actionLabel(l10n, other)),
        );
  }
}

/// 冲突替换确认层：说明该组合已被其它动作占用、替换将互换两者绑定；
/// 返回 true = 用户确认替换（由调用方执行互换，见
/// [ShortcutSettings.swapBindings]）。
Future<bool> showShortcutSwapDialog(
  BuildContext context, {
  required String actionLabel,
}) async {
  final l10n = AppLocalizations.of(context)!;
  final navigator = Navigator.of(context, rootNavigator: true);
  final confirmed = await M3EDialog.show<bool>(
    context,
    dialog: M3EDialog(
      title: l10n.shortcutsSwapDialogTitle,
      content: SizedBox(
        width: settingsDialogWidth(context),
        child: Text(l10n.shortcutsSwapDialogMessage(actionLabel)),
      ),
      actions: [
        M3EButton.text(
          onPressed: () => navigator.pop(false),
          child: Text(l10n.cancel),
        ),
        M3EButton.filled(
          onPressed: () => navigator.pop(true),
          child: Text(l10n.shortcutsSwapConfirm),
        ),
      ],
    ),
  );
  return confirmed ?? false;
}

/// 全局热键注册失败提示：警告图标 + warning 语义色，不只是中性说明文本。
class _ShortcutRegistrationFailureHint extends StatelessWidget {
  const _ShortcutRegistrationFailureHint({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final warning = AppSemanticColors.of(context).warning;
    return Padding(
      padding: const EdgeInsets.only(top: kSettingsSmallSpacing),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.warning_amber_rounded, size: 18, color: warning),
          const SizedBox(width: kSettingsSmallSpacing),
          Expanded(
            child: Text(
              text,
              style: context.typeScale.bodySmall.copyWith(color: warning),
            ),
          ),
        ],
      ),
    );
  }
}

/// 组级「恢复默认」行：全默认时置灰（没有可恢复的覆盖）。
///
/// 独立成组件是因为 [SettingsRowPosition] 由 [SettingsSectionCard] 下发给
/// 子项；在页面方法里直接取位置会拿到卡片外的作用域。
class _ResetScopeTile extends StatelessWidget {
  const _ResetScopeTile({
    super.key,
    required this.enabled,
    required this.onPressed,
  });

  final bool enabled;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final item = M3ETheme.of(context).listTheme.item;
    return CardListSurface(
      position: SettingsRowPosition.of(context),
      padding: kSettingsRowPadding,
      semanticLabel: l10n.shortcutsResetAll,
      onPressed: enabled ? onPressed : null,
      child: Opacity(
        opacity: enabled ? 1.0 : kSettingsDisabledOpacity,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: item.minHeight - kSettingsRowPadding.vertical,
          ),
          child: Row(
            children: [
              SettingsTileIcon(
                icon: Icons.restart_alt_rounded,
                isDestructive: false,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: SettingsTileLabel(
                  title: l10n.shortcutsResetAll,
                  subtitle: '',
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 动作的展示名（冻结的 `shortcutAction*` 文案键）。
String _actionLabel(AppLocalizations l10n, ShortcutCommand command) =>
    switch (command) {
      ShortcutCommand.togglePlayPause => l10n.shortcutActionPlayPause,
      ShortcutCommand.seekBackward => l10n.shortcutActionSeekBackward,
      ShortcutCommand.seekForward => l10n.shortcutActionSeekForward,
      ShortcutCommand.previousTrack => l10n.shortcutActionPrevious,
      ShortcutCommand.nextTrack => l10n.shortcutActionNext,
      ShortcutCommand.volumeUp => l10n.shortcutActionVolumeUp,
      ShortcutCommand.volumeDown => l10n.shortcutActionVolumeDown,
      ShortcutCommand.toggleMute => l10n.shortcutActionMute,
      ShortcutCommand.focusSearch => l10n.shortcutActionSearch,
      ShortcutCommand.selectDestination1 => l10n.shortcutActionDestination1,
      ShortcutCommand.selectDestination2 => l10n.shortcutActionDestination2,
      ShortcutCommand.selectDestination3 => l10n.shortcutActionDestination3,
      ShortcutCommand.closeQueuePanel => l10n.shortcutActionCloseQueue,
      ShortcutCommand.showMainWindow => l10n.shortcutActionShowWindow,
    };

/// 动作行的图标（按动作语义选型；与执行端命令一一对应）。
IconData _actionIcon(ShortcutCommand command) => switch (command) {
  ShortcutCommand.togglePlayPause => Icons.play_arrow_rounded,
  ShortcutCommand.seekBackward => Icons.fast_rewind_rounded,
  ShortcutCommand.seekForward => Icons.fast_forward_rounded,
  ShortcutCommand.previousTrack => Icons.skip_previous_rounded,
  ShortcutCommand.nextTrack => Icons.skip_next_rounded,
  ShortcutCommand.volumeUp => Icons.volume_up_rounded,
  ShortcutCommand.volumeDown => Icons.volume_down_rounded,
  ShortcutCommand.toggleMute => Icons.volume_off_rounded,
  ShortcutCommand.focusSearch => Icons.search_rounded,
  ShortcutCommand.selectDestination1 => Icons.filter_1_rounded,
  ShortcutCommand.selectDestination2 => Icons.filter_2_rounded,
  ShortcutCommand.selectDestination3 => Icons.filter_3_rounded,
  ShortcutCommand.closeQueuePanel => Icons.playlist_remove_rounded,
  ShortcutCommand.showMainWindow => Icons.desktop_windows_rounded,
};

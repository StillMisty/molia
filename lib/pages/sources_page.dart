import 'dart:async';
import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'any_listen_page.dart';
import '../domain/models/bili_account.dart';
import '../domain/models/source.dart' show SourceDescriptor, SourceKind;
import '../domain/models/source_script.dart';
import '../l10n/app_localizations.dart';
import '../providers/app_providers.dart';
import '../providers/sources_provider.dart';
import '../services/bili_account_service.dart';
import '../widgets/app_inline_notice.dart';
import '../widgets/clamped_menu.dart';
import '../widgets/m3e_page_route.dart';
import '../widgets/sources/sources_update_section.dart';
import '../widgets/settings/settings_reorderable_rows.dart';
import '../widgets/settings/settings_subpage.dart';
import '../widgets/settings/settings_tiles.dart';
import 'bili_account_page.dart';

/// AppLocalizations 查找：集成测试等场景会直接挂载本页而不注册 delegate，
/// 此时回退到简体中文，保证与中文正式环境文案一致（正式 App 恒有 delegate）。
AppLocalizations _l10n(BuildContext context) =>
    AppLocalizations.of(context) ?? lookupAppLocalizations(const Locale('zh'));

/// 音源管理页：LX 脚本导入 / 启停 / 排序 / 删除 + 内置平台账号（哔哩哔哩）。
///
/// 与设置页共用同一套 M3E 语言：`SettingsSectionCard` + 设置行
/// （`CardListSurface` 形状、`cardList.gap` 行距、`M3ETypeScale` 排版），
/// 渠道排序复用 [SettingsReorderableRows] 的拖拽手柄模式。
/// 分层：只依赖 [SourcesProvider] / 平台账号服务与 domain 模型，
/// 不直接 import `lib/sources/**`（R5）。
class SourcesPage extends ConsumerStatefulWidget {
  const SourcesPage({super.key});

  @override
  ConsumerState<SourcesPage> createState() => _SourcesPageState();
}

class _SourcesPageState extends ConsumerState<SourcesPage> {
  /// 正在执行在线更新的脚本 id（同一时间只允许一个，按钮显示 loading）。
  String? _updatingScriptId;

  /// 正在执行引擎恢复重试（按钮防重复点击并显示进度）。
  bool _retryingEngine = false;

  /// URL 导入下载中（对应列表项禁用并显示进度）。
  bool _importingFromUrl = false;

  @override
  Widget build(BuildContext context) {
    final l10n = _l10n(context);
    return SettingsSubPage.body(
      title: l10n.sourcesTitle,
      actions: [
        M3EIconButton(
          variant: M3EIconButtonVariant.standard,
          semanticLabel: l10n.anyListenEntry,
          icon: const Icon(Icons.cloud_rounded),
          onPressed: () {
            Navigator.of(context).push(
              M3EPageRoute<void>(
                builder: (_) => AnyListenPage(
                  provider: ref.read(sourcesControllerProvider),
                ),
              ),
            );
          },
        ),
      ],
      body: Consumer(
        builder: (context, ref, _) {
          final state = ref.watch(sourcesProvider);
          final provider = ref.read(sourcesControllerProvider);
          final BiliAccountState? biliAccount = ref.watch(biliAccountProvider);
          if (!state.initialized) {
            return const Center(child: M3ELoadingIndicator());
          }
          return SettingsSubPageList(
            children: [
              _buildStatusSection(context, l10n, state, provider),
              const SizedBox(height: kSettingsSectionSpacing),
              SourcesUpdateSection(
                l10n: l10n,
                state: state,
                controller: provider,
              ),
              if (biliAccount != null) ...[
                const SizedBox(height: kSettingsSectionSpacing),
                _buildPlatformAccountsSection(context, l10n, biliAccount),
              ],
              const SizedBox(height: kSettingsSectionSpacing),
              _buildImportSection(context, l10n, provider),
              const SizedBox(height: kSettingsSectionSpacing),
              _buildSortSection(context, l10n, state, provider),
              const SizedBox(height: kSettingsSectionSpacing),
              _buildScriptsSection(context, l10n, state, provider),
            ],
          );
        },
      ),
    );
  }

  /// 内置平台账号：目前只有 B 站（登录后字幕歌词同源优先）。
  Widget _buildPlatformAccountsSection(
    BuildContext context,
    AppLocalizations l10n,
    BiliAccountState account,
  ) {
    final loggedIn = account.status == BiliAccountStatus.loggedIn;
    return SettingsSectionCard(
      title: l10n.sourcesPlatformAccounts,
      children: [
        SettingsNavTile(
          key: const Key('sourcesBiliAccountItem'),
          icon: Icons.account_circle_rounded,
          title: l10n.biliAccountTitle,
          subtitle: loggedIn
              ? l10n.biliAccountTileLoggedIn
              : l10n.biliAccountTileLoggedOut,
          onTap: () => openSettingsSubPage(context, const BiliAccountPage()),
        ),
      ],
    );
  }

  /// 当前状态：共享信息行（成功 / 失败语义）+ 源能力 chips；引擎错误映射为
  /// 通用文案（不展示原始异常），有更新提示时同组追加警告色的提示行。
  Widget _buildStatusSection(
    BuildContext context,
    AppLocalizations l10n,
    SourcesState state,
    SourcesProvider provider,
  ) {
    final active = state.activeScript;
    final sources = state.activeSourceEntries;
    final hasActive = state.hasActiveSource;
    final alert = state.lastUpdateAlert;
    final failed = state.activeError != null;
    final tone = failed || !hasActive
        ? SettingsInfoTone.error
        : SettingsInfoTone.success;
    final subtitle = state.isActivating
        ? l10n.sourcesActivating
        : active != null && active.author.isNotEmpty
        ? l10n.sourcesAuthor(active.author)
        : '';
    return SettingsSectionCard(
      title: l10n.sourcesStatusSection,
      footer: sources.isEmpty
          ? null
          : Padding(
              padding: const EdgeInsets.only(top: kSettingsSmallSpacing),
              child: Wrap(
                spacing: kSettingsSmallSpacing,
                runSpacing: kSettingsSmallSpacing,
                children: [
                  for (final decl in sources)
                    M3EChip(
                      type: M3EChipType.assist,
                      label: '${decl.name} · ${decl.actions.join('/')}',
                    ),
                ],
              ),
            ),
      children: [
        SettingsInfoTile(
          key: const Key('sourcesStatusRow'),
          icon: hasActive
              ? Icons.check_circle_rounded
              : Icons.error_outline_rounded,
          tone: tone,
          title: active == null
              ? l10n.sourcesNoneActive
              : l10n.sourcesActiveSource(active.name, active.version),
          subtitle: subtitle,
          trailing: state.isActivating
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: M3EProgressIndicator.circular(
                    size: 18,
                    strokeWidth: 2,
                  ),
                )
              : null,
        ),
        if (state.activeError != null)
          AppInlineNotice(
            tone: AppInlineNoticeTone.error,
            message: l10n.sourcesActivationFailed(l10n.operationFailed),
            action: state.activeScriptId == null
                ? null
                : M3EButton.icon(
                    key: const Key('sourcesRetryEngine'),
                    onPressed: _retryingEngine || state.isActivating
                        ? null
                        : () => unawaited(_retryEngine(provider)),
                    style: M3EButtonStyle.text,
                    icon: _retryingEngine
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: M3EProgressIndicator.circular(
                              size: 16,
                              strokeWidth: 2,
                            ),
                          )
                        : const Icon(Icons.refresh_rounded),
                    label: Text(l10n.retry),
                  ),
          ),
        if (alert != null)
          AppInlineNotice(
            tone: AppInlineNoticeTone.warning,
            icon: Icons.warning_amber_rounded,
            message: '${l10n.sourcesUpdateAlertTitle}\n${alert.log}',
            action: _buildUpdateAlertActions(
              context,
              l10n,
              state,
              provider,
              active,
            ),
          ),
      ],
    );
  }

  /// 导入脚本：三条导航行（文件 / 粘贴 / 链接），链接导入进行中给行尾进度。
  Widget _buildImportSection(
    BuildContext context,
    AppLocalizations l10n,
    SourcesProvider provider,
  ) {
    return SettingsSectionCard(
      title: l10n.sourcesImportSection,
      children: [
        SettingsNavTile(
          key: const Key('sourcesImportFileItem'),
          icon: Icons.file_open_rounded,
          title: l10n.sourcesImportFromFile,
          subtitle: l10n.sourcesImportFromFileSubtitle,
          onTap: () => _importFromFile(context, provider),
        ),
        SettingsNavTile(
          key: const Key('sourcesImportTextItem'),
          icon: Icons.edit_note_rounded,
          title: l10n.sourcesImportFromText,
          subtitle: l10n.sourcesImportFromTextSubtitle,
          onTap: () => _importFromText(context, provider),
        ),
        SettingsNavTile(
          key: const Key('sourcesImportUrlItem'),
          icon: Icons.link_rounded,
          title: l10n.sourcesImportFromUrl,
          subtitle: l10n.sourcesImportFromUrlSubtitle,
          // 下载中禁用整行并显示进度（点按不再重复发起）。
          onTap: _importingFromUrl
              ? null
              : () => _importFromUrl(context, provider),
          trailing: _importingFromUrl
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: M3EProgressIndicator.circular(
                    size: 18,
                    strokeWidth: 2,
                  ),
                )
              : null,
        ),
      ],
    );
  }

  /// 渠道排序：拖拽手柄排序 + 启停开关；有自定义顺序时给「重置」动作行。
  Widget _buildSortSection(
    BuildContext context,
    AppLocalizations l10n,
    SourcesState state,
    SourcesProvider provider,
  ) {
    // 渠道 = 可搜索源 + 内置发现平台的并集（含停用项，便于再次启用）。
    final channels = state.channels;
    return SettingsSectionCard(
      title: l10n.sourcesSortTitle,
      // 空态解释（无渠道）与排序规则提示共用卡片下方说明位。
      footer: channels.isEmpty
          ? SettingsSectionHint(text: l10n.sourcesNoSearchableSources)
          : SettingsSectionHint(text: l10n.sourcesSortHint),
      children: [
        if (channels.isNotEmpty)
          SettingsReorderableRows(
            itemCount: channels.length,
            itemKey: (index) => ValueKey(channels[index].key),
            itemBuilder: (context, index) =>
                _channelRow(context, l10n, provider, channels[index], index),
            onReorder: provider.reorderChannel,
          ),
        // 重置动作只在有自定义顺序时出现（默认顺序下重置无意义）。
        if (state.sourceOrder.isNotEmpty)
          SettingsNavTile(
            key: const Key('sourcesSortResetItem'),
            icon: Icons.restart_alt_rounded,
            title: l10n.sourcesSortReset,
            subtitle: l10n.sourcesSortResetSubtitle,
            onTap: provider.resetChannelOrder,
          ),
      ],
    );
  }

  /// 单个渠道行：开关（启停）+ 行尾拖拽手柄（排序），行序即发现页/搜索顺序。
  Widget _channelRow(
    BuildContext context,
    AppLocalizations l10n,
    SourcesProvider provider,
    SourceDescriptor entry,
    int index,
  ) {
    final kindLabel = entry.kind == SourceKind.lx
        ? l10n.sourcesKindLx
        : l10n.sourcesKindBuiltin;
    final supporting = StringBuffer('${index + 1}. $kindLabel');
    if (!entry.enabled) {
      supporting.write(' · ${l10n.sourcesChannelDisabled}');
    }
    return SettingsSwitchTile(
      switchKey: ValueKey('sourcesChannelSwitch_${entry.key}'),
      icon: entry.kind == SourceKind.lx
          ? Icons.code_rounded
          : Icons.radio_rounded,
      title: entry.displayName,
      subtitle: supporting.toString(),
      value: entry.enabled,
      onChanged: (value) => provider.setChannelEnabled(entry.key, value),
      trailing: ReorderableDragStartListener(
        index: index,
        child: Icon(
          Icons.drag_handle_rounded,
          color: M3ETheme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  /// 已导入脚本：开关启停 + 行尾菜单（更新 / 删除）；空态在卡片下方给引导。
  Widget _buildScriptsSection(
    BuildContext context,
    AppLocalizations l10n,
    SourcesState state,
    SourcesProvider provider,
  ) {
    final scripts = state.scripts;
    return SettingsSectionCard(
      title: l10n.sourcesImportedScripts(scripts.length),
      footer: scripts.isEmpty
          ? SettingsSectionHint(text: l10n.sourcesNoScripts)
          : null,
      children: [
        for (final script in scripts)
          _scriptRow(context, l10n, state, provider, script),
      ],
    );
  }

  Widget _scriptRow(
    BuildContext context,
    AppLocalizations l10n,
    SourcesState state,
    SourcesProvider provider,
    SourceScriptInfo script,
  ) {
    final isActive = state.activeScriptId == script.id;
    return SettingsSwitchTile(
      switchKey: ValueKey('sourcesScriptSwitch_${script.id}'),
      icon: Icons.code_rounded,
      title: script.name,
      subtitle: [
        if (script.version.isNotEmpty) script.version,
        if (script.author.isNotEmpty) l10n.sourcesScriptByAuthor(script.author),
        if (script.description.isNotEmpty) script.description,
      ].join(' · '),
      value: isActive,
      // 激活进行中禁用整行：避免并发切换脚本与引擎重启打架。
      enabled: !state.isActivating,
      onChanged: (value) {
        if (value) {
          unawaited(_activate(context, provider, script));
        } else {
          unawaited(provider.deactivate());
        }
      },
      trailing: ClampedMenuEntries(
        position: M3EMenuAnchorPosition.bottomEnd,
        anchorBuilder: (context, open) => M3EIconButton(
          variant: M3EIconButtonVariant.standard,
          icon: const Icon(Icons.more_vert_rounded),
          semanticLabel: l10n.sourcesScriptActions,
          onPressed: open,
        ),
        onSelected: (value) {
          if (value == 'delete') {
            _confirmDelete(context, provider, script);
          } else if (value == 'update') {
            _updateScript(context, provider, script);
          }
        },
        entries: [
          if (script.hasUpdateUrl)
            M3EMenuEntry(
              label: l10n.sourcesUpdateNow,
              value: 'update',
              enabled: _updatingScriptId == null,
            ),
          M3EMenuEntry(
            label: l10n.delete,
            value: 'delete',
            isDestructive: true,
          ),
        ],
      ),
    );
  }

  /// 立即重试引擎恢复：失败原因由 provider.activeError 自动刷新到状态行，
  /// 这里不额外弹提示（成功也不弹，状态行会自己变成已激活）。
  Future<void> _retryEngine(SourcesProvider provider) async {
    if (_retryingEngine) return;
    setState(() => _retryingEngine = true);
    try {
      await provider.retryEngine();
    } finally {
      if (mounted) setState(() => _retryingEngine = false);
    }
  }

  Future<void> _activate(
    BuildContext context,
    SourcesProvider provider,
    SourceScriptInfo script,
  ) async {
    final l10n = _l10n(context);
    try {
      await provider.activate(script.id);
      if (context.mounted) {
        showAppMessage(
          context,
          ref,
          l10n.sourcesActivated(script.name),
          success: true,
        );
      }
    } catch (_) {
      if (context.mounted) {
        showAppMessage(
          context,
          ref,
          l10n.sourcesActivateFailed(l10n.operationFailed),
          error: true,
        );
      }
    }
  }

  /// 一键在线更新：检查 → 应用 → SnackBar 反馈（按钮 loading 由调用方渲染）。
  ///
  /// [fromAlert] 为 true 时成功后清除更新提示行（提示已处理完毕）。
  Future<void> _updateScript(
    BuildContext context,
    SourcesProvider provider,
    SourceScriptInfo script, {
    bool fromAlert = false,
  }) async {
    if (_updatingScriptId != null) return;
    final l10n = _l10n(context);
    setState(() => _updatingScriptId = script.id);
    try {
      final check = await provider.checkScriptUpdate(script.id);
      if (!check.hasUpdate) {
        if (context.mounted) {
          showAppMessage(context, ref, l10n.sourcesUpdateNoUpdate);
        }
        return;
      }
      final updated = await provider.applyScriptUpdate(script.id);
      if (context.mounted) {
        showAppMessage(
          context,
          ref,
          l10n.sourcesUpdateSuccess(
            updated.version.isEmpty ? updated.name : updated.version,
          ),
          success: true,
        );
      }
      if (fromAlert) provider.clearUpdateAlert();
    } catch (e) {
      final message = e is SourceScriptException && e.htmlPage
          ? l10n.sourcesUpdateManualHint
          : l10n.sourcesUpdateFailed(l10n.operationFailed);
      if (context.mounted) {
        showAppMessage(context, ref, message, error: true);
      }
    } finally {
      if (mounted) setState(() => _updatingScriptId = null);
    }
  }

  Widget _updatingLabel(AppLocalizations l10n) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const SizedBox(
          width: 16,
          height: 16,
          child: M3EProgressIndicator.circular(size: 16, strokeWidth: 2),
        ),
        const SizedBox(width: 8),
        Text(l10n.sourcesUpdating),
      ],
    );
  }

  /// 更新提示卡的动作行：三个动作同权重（更新 / 打开地址 / 忽略），
  /// 统一走 button group，按下即分发命令（selectedIndex 恒空、不留选中态）。
  ///
  /// 动作随状态增删（脚本无 updateUrl / 提示无网址时不出现），因此用
  /// 并列的 handlers 按下标分发，不依赖固定顺序。
  Widget _buildUpdateAlertActions(
    BuildContext context,
    AppLocalizations l10n,
    SourcesState state,
    SourcesProvider provider,
    SourceScriptInfo? active,
  ) {
    final alert = state.lastUpdateAlert!;
    final handlers = <VoidCallback>[];
    final actions = <M3EButtonGroupAction>[];

    if (active != null && active.hasUpdateUrl) {
      handlers.add(
        () => _updateScript(context, provider, active, fromAlert: true),
      );
      actions.add(
        M3EButtonGroupAction(
          icon: const Icon(Icons.system_update_alt_rounded),
          label: _updatingScriptId == active.id
              ? _updatingLabel(l10n)
              : Text(l10n.sourcesUpdateNow),
          enabled: _updatingScriptId == null,
        ),
      );
    }

    final updateUrl = alert.updateUrl;
    if (updateUrl != null) {
      handlers.add(() => launchUrl(Uri.parse(updateUrl)));
      actions.add(
        M3EButtonGroupAction(
          icon: const Icon(Icons.open_in_new_rounded),
          label: Text(l10n.sourcesOpenUpdateUrl),
        ),
      );
    }

    handlers.add(provider.clearUpdateAlert);
    actions.add(
      M3EButtonGroupAction(
        icon: const Icon(Icons.close_rounded),
        label: Text(l10n.sourcesUpdateDismiss),
      ),
    );

    return M3EButtonGroup(
      type: M3EButtonGroupType.standard,
      style: M3EButtonStyle.tonal,
      actions: actions,
      onSelectedIndexChanged: (index) {
        if (index != null) handlers[index]();
      },
    );
  }

  Future<void> _confirmDelete(
    BuildContext context,
    SourcesProvider provider,
    SourceScriptInfo script,
  ) async {
    final l10n = _l10n(context);
    // 弹层 dialog 挂 root navigator（M3EDialog.show 语义）；本页位于设置弹层
    // 的嵌套 Navigator 内，页面 context 上的 pop 会误退本页，关闭要显式定向。
    final navigator = Navigator.of(context, rootNavigator: true);
    final confirmed = await M3EDialog.show<bool>(
      context,
      dialog: M3EDialog(
        title: l10n.sourcesDeleteScriptTitle,
        content: Text(l10n.sourcesDeleteScriptConfirm(script.name)),
        actions: [
          M3EButton.text(
            onPressed: () => navigator.pop(false),
            child: Text(l10n.cancel),
          ),
          settingsDestructiveAction(
            context,
            onPressed: () => navigator.pop(true),
            label: l10n.delete,
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await provider.removeScript(script.id);
    }
  }

  Future<bool> _showDisclaimer(BuildContext context) async {
    final l10n = _l10n(context);
    // 同 _confirmDelete：弹层在 root navigator，关闭需显式定向。
    final navigator = Navigator.of(context, rootNavigator: true);
    final confirmed = await M3EDialog.show<bool>(
      context,
      dialog: M3EDialog(
        title: l10n.sourcesDisclaimerTitle,
        content: Text(l10n.sourcesDisclaimerBody),
        actions: [
          M3EButton.text(
            onPressed: () => navigator.pop(false),
            child: Text(l10n.cancel),
          ),
          M3EButton.filled(
            onPressed: () => navigator.pop(true),
            child: Text(l10n.sourcesContinueImport),
          ),
        ],
      ),
    );
    return confirmed == true;
  }

  Future<void> _importFromFile(
    BuildContext context,
    SourcesProvider provider,
  ) async {
    final l10n = _l10n(context);
    if (!await _showDisclaimer(context)) return;
    try {
      final files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['js', 'txt'],
      );
      if (files.isEmpty) return;
      final bytes = await files.first.readAsBytes();
      if (bytes.isEmpty) return;
      final script = _decodeScript(bytes);
      if (script == null) return;
      await provider.importScript(script, activate: true);
    } catch (e) {
      if (context.mounted) {
        showAppMessage(
          context,
          ref,
          l10n.sourcesImportFailed(l10n.operationFailed),
          error: true,
        );
      }
    }
  }

  Future<void> _importFromText(
    BuildContext context,
    SourcesProvider provider,
  ) async {
    final l10n = _l10n(context);
    final controller = TextEditingController();
    // 同 _confirmDelete：弹层在 root navigator，关闭需显式定向。
    final navigator = Navigator.of(context, rootNavigator: true);
    final script = await M3EDialog.show<String>(
      context,
      dialog: M3EDialog(
        title: l10n.sourcesPasteTitle,
        content: SizedBox(
          width: settingsDialogWidth(context),
          child: M3ETextField(
            controller: controller,
            maxLines: 12,
            variant: M3ETextFieldVariant.outlined,
            placeholder: l10n.sourcesPasteHint,
          ),
        ),
        actions: [
          M3EButton.text(
            onPressed: () => navigator.pop(),
            child: Text(l10n.cancel),
          ),
          M3EButton.filled(
            onPressed: () => navigator.pop(controller.text),
            child: Text(l10n.sourcesImportAction),
          ),
        ],
      ),
    );
    if (script == null || script.trim().isEmpty) return;
    if (!context.mounted) return;
    if (!await _showDisclaimer(context)) return;
    try {
      await provider.importScript(script, activate: true);
    } catch (e) {
      if (context.mounted) {
        showAppMessage(
          context,
          ref,
          l10n.sourcesImportFailed(l10n.operationFailed),
          error: true,
        );
      }
    }
  }

  Future<void> _importFromUrl(
    BuildContext context,
    SourcesProvider provider,
  ) async {
    final l10n = _l10n(context);
    final controller = TextEditingController();
    // 同 _confirmDelete：弹层在 root navigator，关闭需显式定向。
    final navigator = Navigator.of(context, rootNavigator: true);
    var submitted = false;
    void submit() {
      if (submitted) return;
      submitted = true;
      navigator.pop(controller.text.trim());
    }

    final input = await M3EDialog.show<String>(
      context,
      dialog: M3EDialog(
        title: l10n.sourcesImportFromUrl,
        content: SizedBox(
          width: settingsDialogWidth(context),
          child: M3ETextField(
            controller: controller,
            variant: M3ETextFieldVariant.outlined,
            placeholder: 'https://example.com/source.js',
            autofocus: true,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => submit(),
          ),
        ),
        actions: [
          M3EButton.text(
            onPressed: () => navigator.pop(),
            child: Text(l10n.cancel),
          ),
          M3EButton.filled(
            onPressed: submit,
            child: Text(l10n.sourcesDownloadAndImport),
          ),
        ],
      ),
    );
    if (input == null || input.trim().isEmpty) return;
    if (!mounted) return;
    if (!await _showDisclaimer(this.context)) return;
    if (!mounted) return;
    setState(() => _importingFromUrl = true);
    try {
      await provider.importFromUrl(input);
    } catch (e) {
      if (mounted) {
        showAppMessage(
          this.context,
          ref,
          l10n.sourcesImportFailed(l10n.operationFailed),
          error: true,
        );
      }
    } finally {
      if (mounted) setState(() => _importingFromUrl = false);
    }
  }

  String? _decodeScript(Uint8List bytes) {
    try {
      return utf8.decode(bytes, allowMalformed: true);
    } catch (_) {
      return null;
    }
  }
}

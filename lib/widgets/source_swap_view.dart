import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../domain/models/source.dart';
import '../domain/models/track.dart';
import '../l10n/app_localizations.dart';
import '../providers/app_providers.dart';
import '../providers/source_swap_provider.dart';
import '../services/haptics.dart';
import 'app_message.dart';
import 'labels/lyrics_provider_label.dart';
import 'detail_page/detail_page_chrome.dart';
import 'source_swap/source_swap_chrome.dart';
import 'track_row.dart';

/// AppLocalizations 查找：测试等场景可能直接挂载本组件而不注册 delegate，
/// 此时回退到简体中文（与收藏页 / 加入列表弹层同一约定）。
AppLocalizations _l10n(BuildContext context) =>
    AppLocalizations.of(context) ?? lookupAppLocalizations(const Locale('zh'));

/// 音频换源视图：可编辑搜索栏 → 来源筛选 chip → 候选列表 → 底部确认。
///
/// 供「换源」页的音频 tab 使用；会话状态在 [SourceSwapProvider]，
/// 本组件只负责呈现与交互。挂载即发起会话、卸载即清空会话。
/// 页面用 PageView 承载 tab：不 keep-alive 时切到歌词会把本视图 dispose，
/// 音频会话随即被 clear，切回来得从头搜。
@visibleForTesting
class SourceSwapView extends ConsumerStatefulWidget {
  const SourceSwapView({super.key, required this.request});

  final SourceSwapRequest request;

  @override
  ConsumerState<SourceSwapView> createState() => _SourceSwapViewState();
}

class _SourceSwapViewState extends ConsumerState<SourceSwapView>
    with AutomaticKeepAliveClientMixin {
  /// 「全部」模式每个来源最多预览的候选数；完整结果需选中该来源 chip。
  static const int _allModePreviewLimit = 3;

  late final SourceSwapProvider _provider;
  late final TextEditingController _searchController;
  final FocusNode _searchFocusNode = FocusNode();

  /// 会话已发起（首帧微任务里 begin；发起前显示加载态，避免读到旧会话）。
  bool _started = false;

  /// 确认流程（含去重追问）进行中：按钮内 spinner，防重复点击。
  bool _isApplying = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _provider = ref.read(sourceSwapProvider.notifier);
    _searchController = TextEditingController();
    // begin 会同步通知监听者；放到微任务里，避开本组件的首次 build。
    scheduleMicrotask(() {
      if (!mounted) return;
      _provider.begin(widget.request);
      if (!mounted) return;
      setState(() {
        _started = true;
        _searchController.text = _provider.keyword;
        // 只把光标放到末尾：进入页面时全选会让用户直接输入覆盖默认关键词，
        // 但也会把预填文本整段高亮，像是误触。
        _searchController.selection = TextSelection.collapsed(
          offset: _searchController.text.length,
        );
      });
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    _searchFocusNode.dispose();
    // 关闭即结束会话：dispose 期间 widget 树处于锁定态，通知会触发
    // markNeedsBuild 断言；推迟到微任务清空，过期在途结果由会话 id 守卫丢弃。
    scheduleMicrotask(_provider.clear);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final l10n = _l10n(context);
    ref.watch(sourceSwapProvider);
    final provider = _provider;
    final sources = provider.searchableSources;
    final failedNames = provider.failedSourceNames;
    final hasKeyword = provider.keyword.isNotEmpty;
    final showChrome = _started && !provider.noSources;
    // 空态只留空态 + 下一步：没有来源 / 关键词为空时，搜索栏、chips、底栏
    // 一起收起，避免空页面上只留一个无意义的确认按钮。
    final showFooter =
        showChrome &&
        hasKeyword &&
        (provider.activeItems.isNotEmpty || provider.selected != null);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showChrome)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: SourceSwapSearchField(
              key: const Key('sourceSwapSearchFieldAudio'),
              controller: _searchController,
              focusNode: _searchFocusNode,
              enabled: !_isApplying,
              onChanged: (value) {
                if (_isApplying) return;
                // 清空（清除键或手动删空）立即回到初始提示并保留焦点。
                if (_started && value.isEmpty) {
                  unawaited(provider.search(''));
                }
              },
              onSubmitted: (value) {
                if (!_started || _isApplying) return;
                _searchFocusNode.unfocus();
                unawaited(provider.search(value));
              },
            ),
          ),
        if (showChrome && hasKeyword)
          Padding(
            padding: const EdgeInsets.only(top: 8, bottom: 4),
            child: SourceSwapSourceChips(
              sources: [
                for (final source in sources)
                  SourceSwapSourceOption(
                    key: source.key,
                    label: lyricsProviderLabel(l10n, sources, source.key),
                  ),
              ],
              selectedKey: provider.activeSourceKey,
              enabled: !_isApplying,
              onSelected: (sourceKey) {
                if (_isApplying) return;
                provider.selectSource(sourceKey);
              },
            ),
          ),
        if (provider.isSearching && provider.groups.isNotEmpty)
          const M3EProgressIndicator.linear(),
        if (failedNames.isNotEmpty &&
            showChrome &&
            hasKeyword &&
            !provider.isSearching)
          SourceSwapNotice.failed(
            message: l10n.sourceSwapFailedSources(failedNames.join(', ')),
            retryKey: const Key('sourceSwapRetryFailedAudio'),
            onRetry: _isApplying ? null : provider.retryFailed,
          ),
        Expanded(child: _buildBody(context, l10n, provider, sources)),
        if (showFooter)
          SourceSwapActionBar(
            confirmLabel: l10n.sourceSwapConfirm,
            busy: _isApplying,
            onConfirm: provider.selected == null ? null : _confirm,
          ),
      ],
    );
  }

  Widget _buildBody(
    BuildContext context,
    AppLocalizations l10n,
    SourceSwapProvider provider,
    List<SourceDescriptor> sources,
  ) {
    if (!_started || (provider.isSearching && provider.groups.isEmpty)) {
      return DetailPageLoading(label: l10n.sourceSwapSearching);
    }
    if (provider.noSources) {
      return DetailPageEmpty(
        icon: Icons.source_rounded,
        message: l10n.sourceSwapNoSources,
        hint: l10n.sourceSwapNoSourcesHint,
      );
    }
    if (provider.keyword.isEmpty) {
      return DetailPageEmpty(
        icon: Icons.search_rounded,
        message: l10n.sourceSwapSearchEmpty,
      );
    }

    final entries = _listEntries(provider);
    if (entries.isEmpty) {
      if (provider.activeSourceKey.isEmpty) {
        return DetailPageEmpty(
          icon: Icons.search_off_rounded,
          message: l10n.sourceSwapEmpty,
          hint: l10n.sourceSwapEmptyHint,
        );
      }
      return DetailPageEmpty(
        icon: Icons.search_off_rounded,
        message: l10n.searchNoResultsInSource(
          lyricsProviderLabel(l10n, sources, provider.activeSourceKey),
        ),
        hint: l10n.sourceSwapEmptyHint,
      );
    }

    final gap = TrackRow.gapOf(context);
    return ListView.builder(
      padding: const EdgeInsets.only(top: 4, bottom: 8),
      itemCount: entries.length,
      itemBuilder: (context, index) {
        final entry = entries[index];
        final group = entry.group;
        if (entry.track == null) {
          return SourceSwapSectionHeader(
            key: ValueKey<String>('sourceSwapSection-${group.sourceKey}'),
            label: lyricsProviderLabel(l10n, sources, group.sourceKey),
            trailing: group.items.length > _allModePreviewLimit
                ? M3EButton.text(
                    key: ValueKey<String>(
                      'sourceSwapViewAll-${group.sourceKey}',
                    ),
                    size: M3EButtonSize.xs,
                    onPressed: _isApplying
                        ? null
                        : () {
                            HapticsService.lightImpact();
                            provider.selectSource(group.sourceKey);
                          },
                    child: Text(l10n.sourceSwapViewAll),
                  )
                : null,
          );
        }
        final track = entry.track!;
        return Padding(
          padding: EdgeInsets.only(bottom: gap),
          child: TrackRow(
            key: ValueKey<String>('sourceSwapAudioRow-${track.id.uri}'),
            model: TrackRowModel(
              title: track.title,
              artist: track.artistLabel,
              coverUrl: track.artwork?.uri.toString(),
              durationMs: track.duration?.inMilliseconds,
              trackId: track.id,
              selected: provider.selected?.id == track.id,
            ),
            surface: const TrackRowSurface(coverSize: 40),
            position: calculateCardPosition(entry.index, entry.count),
            onTap: _isApplying ? null : () => _selectAndPreview(track),
          ),
        );
      },
    );
  }

  /// 全部模式 = 每组 header + 组内前 [_allModePreviewLimit] 行；单源模式 =
  /// 只出该组完整候选（无 header）。
  List<_SourceSwapListEntry> _listEntries(SourceSwapProvider provider) {
    final activeKey = provider.activeSourceKey;
    final showingAll = activeKey.isEmpty;
    final entries = <_SourceSwapListEntry>[];
    for (final group in provider.groups) {
      if (!showingAll && group.sourceKey != activeKey) continue;
      if (showingAll) {
        entries.add(_SourceSwapListEntry.header(group));
      }
      final count = showingAll && group.items.length > _allModePreviewLimit
          ? _allModePreviewLimit
          : group.items.length;
      for (var index = 0; index < count; index++) {
        entries.add(
          _SourceSwapListEntry.track(
            group: group,
            track: group.items[index],
            index: index,
            count: count,
          ),
        );
      }
    }
    return entries;
  }

  /// 选中并立即试听：单曲上下文，试听会打断当前播放。
  void _selectAndPreview(Track track) {
    // 确认写入期间锁住选中：apply() 已捕获旧 _selected，不能再改。
    if (_isApplying) return;
    HapticsService.lightImpact();
    _provider.select(track);
    unawaited(
      ref
          .read(playbackControllerProvider)
          .playDomainTracks(
            [track],
            0,
            contextName: _l10n(context).sourceSwapPreviewContext,
          ),
    );
  }

  Future<void> _confirm() async {
    if (_isApplying) return;
    HapticsService.lightImpact();
    setState(() => _isApplying = true);
    final l10n = _l10n(context);
    SourceSwapApplyResult result;
    try {
      result = await _provider.apply();
      if (result.status ==
          SourceSwapApplyStatus.duplicateConfirmationRequired) {
        if (!mounted) return;
        final confirmed = await M3EDialog.show<bool>(
          context,
          dialog: M3EDialog(
            title: l10n.sourceSwapDuplicateTitle,
            content: Text(l10n.sourceSwapDuplicateMessage),
            actions: [
              M3EButton.text(
                onPressed: () => Navigator.pop(context, false),
                child: Text(l10n.cancel),
              ),
              M3EButton.filled(
                onPressed: () {
                  HapticsService.lightImpact();
                  Navigator.pop(context, true);
                },
                child: Text(l10n.sourceSwapConfirm),
              ),
            ],
          ),
        );
        if (confirmed != true) return;
        result = await _provider.apply(removeDuplicate: true);
      }
    } catch (_) {
      if (!mounted) return;
      showAppMessageFor(context, l10n.sourceSwapApplyFailed, error: true);
      return;
    } finally {
      if (mounted) setState(() => _isApplying = false);
    }
    if (!mounted) return;
    switch (result.status) {
      case SourceSwapApplyStatus.swapped:
        showAppMessageFor(
          context,
          result.queueFollowed
              ? l10n.sourceSwapQueueFollowed
              : l10n.sourceSwapDone,
          success: true,
        );
        Navigator.of(context).pop();
      case SourceSwapApplyStatus.targetNotFound:
        showAppMessageFor(context, l10n.sourceSwapNotFound, error: true);
      case SourceSwapApplyStatus.writeFailed:
        // 库内写失败：队列仍指向原曲，留在弹层让用户重试或改选。
        showAppMessageFor(context, l10n.operationFailed, error: true);
      case SourceSwapApplyStatus.duplicateConfirmationRequired:
        break; // 已在上面处理后重试；走到这里说明状态异常，保持弹层。
    }
  }
}

/// 音频候选列表的一行：分组标题或曲目（组内序号用于卡片形状）。
class _SourceSwapListEntry {
  const _SourceSwapListEntry.header(this.group)
    : track = null,
      index = 0,
      count = 0;

  const _SourceSwapListEntry.track({
    required this.group,
    required this.track,
    required this.index,
    required this.count,
  });

  final SourceSwapGroup group;
  final Track? track;
  final int index;
  final int count;
}

/// 专辑 / 歌手聚合浏览：分组列表 + 页内详情 + 重复版本展开。
///
/// 桌面宽屏为左右两栏（左分组 / 右详情），窄屏在同一个 widget 内切换列表 /
/// 详情（返回按钮）；不新增路由、不占用左侧合集列表。
library;

import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../domain/models/library_browse.dart';
import '../domain/models/track.dart';
import '../l10n/app_localizations.dart';
import '../theme/m3e_context.dart';
import 'app_network_image.dart';
import 'collection_track_list.dart';
import 'cross_fade_swap.dart';
import 'desktop_layout.dart';
import 'empty_state.dart';
import 'row_actions.dart';
import 'track_row.dart';

/// 一个浏览分组（专辑或歌手），由页面从聚合索引投影。
class LibraryBrowseGroup {
  const LibraryBrowseGroup({
    required this.key,
    required this.title,
    required this.subtitle,
    required this.tracks,
    this.coverUrl,
    this.icon,
  });

  final String key;
  final String title;
  final String subtitle;
  final String? coverUrl;
  final IconData? icon;
  final List<BrowseTrack> tracks;
}

class LibraryBrowseView extends StatefulWidget {
  const LibraryBrowseView({
    super.key,
    required this.groups,
    required this.modeName,
    required this.query,
    required this.emptyTitle,
    required this.emptyBody,
    required this.searchEmpty,
    required this.selectHint,
    required this.resetSignature,
    required this.onPlay,
    required this.onPlayTrack,
    required this.onAdd,
    required this.onToggleFavorite,
    required this.isFavorite,
    required this.canRefreshLocal,
    required this.onRefreshLocal,
    required this.onSwap,
    this.twoPane = false,
  });

  final List<LibraryBrowseGroup> groups;
  final String modeName;
  final String query;
  final String emptyTitle;
  final String emptyBody;
  final String searchEmpty;
  final String selectHint;

  /// 模式 / 搜索 / 排序变化时清空重复版本展开。
  final String resetSignature;

  final Future<void> Function(
    LibraryBrowseGroup group,
    List<BrowseTrack> tracks, {
    bool shuffle,
  })
  onPlay;
  final Future<void> Function(BrowseTrack track) onPlayTrack;
  final Future<void> Function(List<BrowseTrack> tracks) onAdd;
  final Future<void> Function(BrowseTrack track) onToggleFavorite;
  final bool Function(BrowseTrack track) isFavorite;
  final bool Function(BrowseTrack track) canRefreshLocal;
  final Future<void> Function(BrowseTrack track) onRefreshLocal;
  final Future<void> Function(BrowseTrack track) onSwap;
  final bool twoPane;

  @override
  State<LibraryBrowseView> createState() => _LibraryBrowseViewState();
}

class _LibraryBrowseViewState extends State<LibraryBrowseView> {
  /// 列表态的身份值：与分组 key 区分开（分组 key 可能恰好等于它）。
  static const String _browseListValue = '__browseList__';

  String? _selectedKey;
  final Set<String> _expanded = {};
  final Set<String> _selectedTracks = {};
  final ScrollController _listController = ScrollController();
  final ScrollController _detailController = ScrollController();

  @override
  void didUpdateWidget(covariant LibraryBrowseView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.resetSignature != widget.resetSignature) {
      _expanded.clear();
      _selectedTracks.clear();
      _jumpListToStart();
    }
    if (_selectedKey != null &&
        !widget.groups.any((group) => group.key == _selectedKey)) {
      _selectedKey = null;
      _selectedTracks.clear();
    }
  }

  void _jumpListToStart() {
    if (_listController.hasClients) _listController.jumpTo(0);
  }

  void _jumpDetailToStart() {
    if (_detailController.hasClients) _detailController.jumpTo(0);
  }

  void _openGroup(String key) {
    setState(() {
      _selectedKey = key;
      _selectedTracks.clear();
      _expanded.clear();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _jumpDetailToStart();
    });
  }

  void _backToList() {
    setState(() {
      _selectedKey = null;
      _selectedTracks.clear();
      _expanded.clear();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _jumpListToStart();
    });
  }

  @override
  void dispose() {
    _listController.dispose();
    _detailController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final query = normalizeBrowseText(widget.query);
    final groups = [
      for (final group in widget.groups)
        if (query.isEmpty ||
            normalizeBrowseText(group.title).contains(query) ||
            normalizeBrowseText(group.subtitle).contains(query))
          group,
    ];
    final selected = _selectedKey;
    LibraryBrowseGroup? group;
    if (selected != null) {
      for (final item in groups) {
        if (item.key == selected) {
          group = item;
          break;
        }
      }
    }
    final detail = group == null
        ? null
        : _buildDetail(context, l10n, group, query);
    final pane = groups.isEmpty
        ? Center(
            child: EmptyState(
              icon: Icons.library_music_rounded,
              message: query.isEmpty ? widget.emptyTitle : widget.searchEmpty,
              hint: query.isEmpty ? widget.emptyBody : null,
            ),
          )
        : ListView.builder(
            key: ValueKey('browseGroups-${widget.modeName}'),
            controller: _listController,
            padding: const EdgeInsets.symmetric(vertical: 8),
            itemCount: groups.length,
            itemBuilder: (context, index) {
              final item = groups[index];
              return M3EListItem(
                key: ValueKey('browseGroup-${item.key}'),
                leading: item.icon != null
                    ? Icon(item.icon)
                    : ClipRRect(
                        borderRadius: M3EShapes.radiusSmall,
                        child: AppNetworkImage(
                          url: item.coverUrl,
                          width: 44,
                          height: 44,
                          fallbackIconSize: 20,
                        ),
                      ),
                headline: item.title,
                // 专辑 / 歌手行没有封面差异可辨认时，副标题（歌手名 / 专辑名）
                // 是列表里唯一能区分同名条目的信息。
                supportingText: item.subtitle.isEmpty ? null : item.subtitle,
                trailingText: '${item.tracks.length}',
                selected: selected == item.key,
                onTap: () => _openGroup(item.key),
              );
            },
          );
    if (!widget.twoPane) {
      // 单栏在同一 widget 里切换列表 / 详情：用 fade-through 明确「换了一屏」，
      // 旧层只负责淡出（CrossFadeSwap 自带 IgnorePointer + ExcludeSemantics），
      // 不会出现两层同时可点。减弱动效时 CrossFadeSwap 内部时长归零。
      return CrossFadeSwap(
        value: _selectedKey ?? _browseListValue,
        mode: CrossFadeMode.fadeThrough,
        child: detail ?? pane,
      );
    }
    return Row(
      children: [
        SizedBox(width: DesktopLayout.browseGroupPaneWidth, child: pane),
        const M3EDivider(axis: M3EDividerAxis.vertical),
        Expanded(
          child: group == null
              ? Center(
                  child: EmptyState(
                    icon: Icons.album_rounded,
                    message: widget.selectHint,
                  ),
                )
              : detail!,
        ),
      ],
    );
  }

  /// 多选上下文栏：`[✕] 已选 N [加入列表]`。
  ///
  /// 选中态是**可见**模式：栏出现时按钮含义明确（加入选中的 N 首），
  /// 按钮始终作用于选中集合，不会随隐藏选中集合换成另一批歌。
  /// 行点击始终播放，长按进入 / 退出选中。
  Widget _buildSelectionBar(
    BuildContext context,
    AppLocalizations l10n,
    List<BrowseTrack> selected,
  ) {
    final m3e = M3ETheme.of(context);
    final scheme = m3e.colorScheme;
    // 与收藏页多选栏、选中行同一套颜色 token：上下文栏不再单独用
    // primaryContainer（饱和青），避免顶栏与选中态分成两套配色。
    final foreground = scheme.onSecondaryContainer;
    return ColoredBox(
      color: m3e.listTheme.item.selectedColor(scheme),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
        child: IconTheme.merge(
          data: IconThemeData(color: foreground),
          child: Row(
            children: [
              M3EIconButton(
                variant: M3EIconButtonVariant.standard,
                icon: const Icon(Icons.close_rounded),
                semanticLabel: l10n.cancel,
                onPressed: () => setState(_selectedTracks.clear),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  l10n.librarySelectedCount(selected.length),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.typeScale.titleLarge.copyWith(
                    color: foreground,
                  ),
                ),
              ),
              M3EButton.text(
                onPressed: () => widget.onAdd(selected),
                child: Text(
                  l10n.addToPlaylist,
                  style: context.typeScale.labelLarge.copyWith(
                    color: foreground,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDetail(
    BuildContext context,
    AppLocalizations l10n,
    LibraryBrowseGroup group,
    String normalized,
  ) {
    // 无搜索时直接复用 group 的曲目列表：多选 / 展开等 setState 不再对每条
    // 曲目的标题 / 歌手 / 专辑各跑一遍归一化。
    final filtered = normalized.isEmpty
        ? group.tracks
        : [
            for (final track in group.tracks)
              if (normalizeBrowseText(track.title).contains(normalized) ||
                  normalizeBrowseText(track.artist).contains(normalized) ||
                  normalizeBrowseText(track.album).contains(normalized))
                track,
          ];
    final duplicates = groupDuplicates(filtered);
    final representativeOf = <String, String>{};
    final versionsByRep = <String, List<BrowseTrack>>{};
    for (final duplicate in duplicates) {
      final rep = duplicate.representative.key;
      versionsByRep[rep] = duplicate.versions;
      for (final version in duplicate.versions) {
        representativeOf[version.key] = rep;
      }
    }
    final rows = <_BrowseDisplayRow>[];
    for (final track in filtered) {
      if (representativeOf[track.key] != track.key) continue;
      final versions = versionsByRep[track.key] ?? const <BrowseTrack>[];
      rows.add(
        _BrowseDisplayRow(
          track: track,
          versionCount: versions.length,
          isVersion: false,
        ),
      );
      if (_expanded.contains(track.key)) {
        for (final version in versions) {
          if (version.key == track.key) continue;
          rows.add(
            _BrowseDisplayRow(track: version, versionCount: 0, isVersion: true),
          );
        }
      }
    }
    final representatives = [
      for (final track in filtered)
        if (representativeOf[track.key] == track.key) track,
    ];
    // 选中集合只在可见行里取（搜索过滤 / 切换分组后不会带出旧行）。
    final selectedTracks = [
      for (final track in filtered)
        if (_selectedTracks.contains(track.key)) track,
    ];
    return Column(
      children: [
        if (selectedTracks.isNotEmpty)
          _buildSelectionBar(context, l10n, selectedTracks)
        else
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: Row(
              children: [
                M3EIconButton(
                  variant: M3EIconButtonVariant.standard,
                  icon: const Icon(Icons.arrow_back_rounded),
                  semanticLabel: l10n.backButton,
                  onPressed: _backToList,
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        group.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: context.typeScale.titleMedium,
                      ),
                      // 分组详情标题下保留副标题：进入详情后仍能确认当前是
                      // 哪个歌手 / 哪张专辑，不用退回列表核对。
                      if (group.subtitle.isNotEmpty)
                        Text(
                          group.subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.typeScale.bodySmall.copyWith(
                            color: Theme.of(context)
                                .colorScheme
                                .onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
                M3EIconButton(
                  variant: M3EIconButtonVariant.standard,
                  icon: const Icon(Icons.play_arrow_rounded),
                  semanticLabel: l10n.playAll,
                  onPressed: representatives.isEmpty
                      ? null
                      : () => widget.onPlay(group, representatives),
                ),
                M3EIconButton(
                  variant: M3EIconButtonVariant.standard,
                  icon: const Icon(Icons.shuffle_rounded),
                  semanticLabel: l10n.playAllShuffled,
                  onPressed: representatives.isEmpty
                      ? null
                      : () => widget.onPlay(
                          group,
                          representatives,
                          shuffle: true,
                        ),
                ),
                M3EIconButton(
                  variant: M3EIconButtonVariant.standard,
                  icon: const Icon(Icons.playlist_add_rounded),
                  semanticLabel: l10n.addToPlaylist,
                  onPressed: representatives.isEmpty
                      ? null
                      : () => widget.onAdd(representatives),
                ),
              ],
            ),
          ),
        Expanded(
          child: rows.isEmpty
              ? Center(
                  child: EmptyState(
                    icon: Icons.music_note_rounded,
                    message: widget.searchEmpty,
                  ),
                )
              : ListView.builder(
                  controller: _detailController,
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                  itemCount: rows.length,
                  itemBuilder: (context, index) {
                    final row = rows[index];
                    final favorite = widget.isFavorite(row.track);
                    return Padding(
                      padding: EdgeInsets.only(bottom: TrackRow.gapOf(context)),
                      child: CollectionTrackRow(
                        row: TrackRowModel(
                          title: row.track.title,
                          artist: row.track.artist,
                          album: row.track.album,
                          coverUrl: row.track.coverUrl,
                          durationMs: row.track.durationMs,
                          trackId: TrackId(
                            row.track.sourceKey,
                            row.track.songId,
                          ),
                          selected: _selectedTracks.contains(row.track.key),
                        ),
                        position: calculateCardPosition(index, rows.length),
                        trailing: row.versionCount > 1
                            ? M3EButton.text(
                                key: ValueKey('versions-${row.track.key}'),
                                onPressed: () => setState(() {
                                  if (!_expanded.remove(row.track.key)) {
                                    _expanded.add(row.track.key);
                                  }
                                }),
                                child: Text(
                                  l10n.duplicateVersions(row.versionCount),
                                ),
                              )
                            : null,
                        onTap: () {
                          // 行点击始终播放：选中是长按进入的可见模式，点一下
                          // 不应因为「有选中项」就悄悄变成切换选中。
                          widget.onPlayTrack(row.track);
                        },
                        onLongPress: () => setState(() {
                          if (!_selectedTracks.remove(row.track.key)) {
                            _selectedTracks.add(row.track.key);
                          }
                        }),
                        actions: [
                          RowAction(
                            icon: Icons.playlist_add_rounded,
                            label: l10n.addToPlaylist,
                            onPressed: () => widget.onAdd([row.track]),
                          ),
                          RowAction(
                            icon: favorite
                                ? Icons.heart_broken_rounded
                                : Icons.favorite_border_rounded,
                            label: favorite
                                ? l10n.favoriteRemove
                                : l10n.favoriteAdd,
                            onPressed: () => widget.onToggleFavorite(row.track),
                          ),
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

class _BrowseDisplayRow {
  const _BrowseDisplayRow({
    required this.track,
    required this.versionCount,
    required this.isVersion,
  });

  final BrowseTrack track;
  final int versionCount;
  final bool isVersion;
}

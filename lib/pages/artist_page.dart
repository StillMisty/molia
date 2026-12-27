/// 歌手页：头部（头像 / 名字 / 简介）+「播放全部」+「加入列表」+
/// 曲目列表（`FavoriteTrackTile`，与搜索结果行同款；滚到底加载下一页）。
///
/// 入口：歌曲信息页「歌手」行、搜索结果行内歌手名、搜索「歌手」条目
/// （能力位与 id 判定见 `lib/widgets/track_actions.dart`）。取数与缓存由
/// data 层实现 [ArtistRepository]，页面只依赖 view model 与领域
/// `ArtistDetail`。
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../domain/models/artist.dart';
import '../domain/models/failure.dart';
import '../domain/models/track.dart';
import '../domain/ports/artist_repository.dart';
import '../l10n/app_localizations.dart';
import '../providers/app_providers.dart';
import '../providers/artist_view_model.dart';
import '../widgets/adaptive_layout.dart';
import '../widgets/responsive.dart';
import '../widgets/detail_page/detail_cover_header.dart';
import '../widgets/detail_page/detail_page_title.dart';
import '../widgets/favorite_action.dart';
import '../widgets/favorite_track_tile.dart';
import '../widgets/paged_track_collection.dart';
import '../widgets/track_handoff.dart';
import '../widgets/track_row.dart';

AppLocalizations _l10n(BuildContext context) =>
    AppLocalizations.of(context) ?? lookupAppLocalizations(const Locale('zh'));

/// 打开歌手页（[sourceKey]/[artistId] 来自曲目歌手引用或歌手搜索条目）。
Future<void> showArtistPage(
  BuildContext context,
  String sourceKey,
  String artistId, {
  String? fallbackName,
}) {
  // 调用方仍按 BuildContext 打开本页（入口批量迁移中），从当前作用域取容器读取。
  final repository = ProviderScope.containerOf(
    context,
    listen: false,
  ).read(artistRepositoryProvider);
  return ResponsiveNavigation.showSecondaryPage<void>(
    context: context,
    title: _l10n(context).trackInfoArtist,
    body: ArtistPage(
      repository: repository,
      sourceKey: sourceKey,
      artistId: artistId,
      fallbackName: fallbackName,
      embedded: true,
    ),
  );
}

@visibleForTesting
class ArtistPage extends StatefulWidget {
  const ArtistPage({
    super.key,
    required this.repository,
    required this.sourceKey,
    required this.artistId,
    this.fallbackName,
    this.embedded = false,
  });

  final ArtistRepository repository;
  final String sourceKey;
  final String artistId;

  /// 入口已知的歌手名（加载完成前 / 平台未返回名称时的标题回退）。
  final String? fallbackName;

  /// 作为二级页正文挂进外层 chrome（侧边弹层 / 全屏路由的 AppBar）时为
  /// true：不自带 Scaffold + AppBar，避免双层标题栏。
  final bool embedded;

  @override
  State<ArtistPage> createState() => _ArtistPageState();
}

class _ArtistPageState extends State<ArtistPage> {
  /// 首屏 / 加载更多 / 失败 / 在途守卫 / 跨页去重 / 页实体都在 view model 内。
  late final ArtistViewModel _viewModel;

  /// 播放 / 加入列表的唯一编排（洗牌、上下文名、addedAt 都在模块内）。
  final TrackHandoff _handoff = const TrackHandoff();

  /// AppBar 标题显隐：头部 Hero 可见时留空，滚过 Hero 后由正文写 true。
  final DetailPageTitleVisibility _titleVisible = DetailPageTitleVisibility();

  @override
  void initState() {
    super.initState();
    _viewModel = ArtistViewModel(
      repository: widget.repository,
      sourceKey: widget.sourceKey,
      artistId: widget.artistId,
    );
    unawaited(_viewModel.loadFirstPage());
  }

  @override
  void dispose() {
    _titleVisible.dispose();
    _viewModel.dispose();
    super.dispose();
  }

  /// 重试 / 失败重试：重新取首屏（在途请求由 view model 过期丢弃）。
  Future<void> _load() => _viewModel.retry();

  /// 播放（[index] 为起始下标；队列上下文名为歌手名）。
  void _playFrom(int index) {
    unawaited(
      _handoff.play(
        context,
        _viewModel.state.items,
        startIndex: index,
        contextName: _viewModel.state.artist?.name,
        fallbackContextName: widget.fallbackName,
      ),
    );
  }

  /// 「随机播放全部」：洗牌与起播下标的顺序统一由 handoff 负责。
  Future<void> _playShuffled() => _handoff.play(
    context,
    _viewModel.state.items,
    shuffle: true,
    contextName: _viewModel.state.artist?.name,
    fallbackContextName: widget.fallbackName,
  );

  String _titleOf(ArtistDetail? artist) => resolveTrackListName(
    name: artist?.name,
    fallbackName: widget.fallbackName,
  );

  @override
  Widget build(BuildContext context) {
    final l10n = _l10n(context);
    final body = ListenableBuilder(
      listenable: _viewModel.changes,
      // view model 每次变更发布新的不可变快照：整块 body 按最新快照重建。
      builder: (context, _) => _buildBody(context, l10n, _viewModel.state),
    );
    if (widget.embedded) return body;
    return Scaffold(
      appBar: M3EAppBar.top(
        title: DetailPageTitle(
          key: const Key('artistAppBarTitle'),
          title: l10n.trackInfoArtist,
          visibility: _titleVisible,
        ),
        automaticallyImplyLeading: true,
      ),
      body: body,
    );
  }

  Widget _buildBody(
    BuildContext context,
    AppLocalizations l10n,
    ArtistViewState viewState,
  ) {
    // `notFound` 与一般加载失败是两种文案（失败原因在控制器状态里）。
    final error = viewState.page.error;
    final notFound =
        error is SourceFailure && error.kind == FailureKind.notFound;
    return PagedTrackCollectionBody<Track>(
      state: viewState.page,
      appBarTitleVisible: _titleVisible,
      headerBuilder: (context, state) {
        final artist = viewState.artist;
        // 列表态必有实体（与曲目同一响应写入）；空值只为类型收窄。
        if (artist == null) return const SizedBox.shrink();
        return _buildHeader(context, l10n, artist, state.items.length);
      },
      rowBuilder: (context, index, count, tableColumns) =>
          _buildTrackRow(context, viewState, index, count),
      onRetry: () => unawaited(_load()),
      onLoadMore: () => unawaited(_viewModel.loadMore()),
      emptyText: l10n.artistEmpty,
      emptyIcon: Icons.person_rounded,
      failureText: notFound ? l10n.artistNotFound : l10n.artistLoadFailed,
      retryText: l10n.retry,
    );
  }

  Widget _buildTrackRow(
    BuildContext context,
    ArtistViewState viewState,
    int index,
    int count,
  ) {
    final layout = AdaptiveLayoutScope.of(context);
    final compactShort = layout.isCompact && layout.isShortViewport;
    final track = viewState.items[index];
    return FavoriteTrackTile.track(
      track: track,
      fallbackCoverUrl: viewState.artist?.avatarUrl,
      position: calculateCardPosition(index, count),
      surface: TrackRowSurface(dense: compactShort),
      onTap: () => _playFrom(index),
      // 菜单行：成功也确认一句（动作藏在弹层里，弹层关闭后需要回执）。
      onToggleFavorite: () => unawaited(toggleLibraryFavorite(context, track)),
      // 行尾菜单「加入列表」：与头部 / 收藏页 / 发现页同一流程。
      onAddToPlaylist: () => unawaited(_handoff.addToLibrary(context, [track])),
    );
  }

  Widget _buildHeader(
    BuildContext context,
    AppLocalizations l10n,
    ArtistDetail artist,
    int trackCount,
  ) {
    final description = artist.description.trim();
    return DetailCoverHeader(
      coverKey: const Key('artistHeaderAvatar'),
      coverUrl: artist.avatarUrl,
      shape: DetailCoverShape.circle,
      fallbackIcon: Icons.person_rounded,
      title: _titleOf(artist),
      subtitle: l10n.artistSongCount(trackCount),
      description: description.isEmpty ? null : description,
      viewerSubtitle: artist.name,
      viewerFileNameBase: artist.name,
      action: DetailPlayAllSplitButton(
        key: const Key('artistPlayAll'),
        onPlay: () => _playFrom(0),
        onShuffle: () => unawaited(_playShuffled()),
        onAddToLibrary: () =>
            unawaited(_handoff.addToLibrary(context, _viewModel.state.items)),
      ),
    );
  }
}

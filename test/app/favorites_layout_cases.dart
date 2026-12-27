import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:molia/domain/models/local_cache_index.dart';
import 'package:molia/domain/models/playback.dart';
import 'package:molia/domain/models/track.dart';
import 'package:molia/domain/ports/local_cache_index.dart';
import 'package:molia/l10n/app_localizations.dart';
import 'package:molia/app/bootstrap/app_runtime.dart';
import 'package:molia/providers/app_providers.dart';
import 'package:molia/services/cache_service.dart';
import 'package:molia/services/download/download_records.dart';
import 'package:molia/services/local_cache_index_store.dart';
import 'package:molia/widgets/channel_search_bar.dart';
import 'package:molia/widgets/playing_indicator.dart';
import 'package:molia/widgets/track_table_header.dart';

import '../support/perf_app_harness.dart';

class _EmptyIndexPersistence implements LocalCacheIndexPersistence {
  @override
  Future<List<LocalCacheIndexEntry>> loadAll() async => const [];

  @override
  Future<void> upsertAll(List<LocalCacheIndexEntry> entries) async {}

  @override
  Future<void> removeAll(Iterable<LocalCacheIndexKey> keys) async {}
}

class _SpyIndexStore extends LocalCacheIndexStore {
  _SpyIndexStore() : super(persistence: _EmptyIndexPersistence());

  int checks = 0;

  @override
  Future<void> reconcile({
    required Iterable<LocalCacheIndexEntry> candidates,
    Future<Map<String, int>?> Function()? scanCache,
  }) {
    checks++;
    return super.reconcile(candidates: candidates, scanCache: scanCache);
  }
}

class _SpyCacheService extends CacheService {
  int scans = 0;

  @override
  Future<Map<String, int>?> audioCacheCompleteIndexOrNull() async {
    scans++;
    return const {};
  }
}

/// 收藏页收敛：单一入口（标题弹层 + ⋮），窄屏双行列表，宽屏恢复表格列。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final l10n = lookupAppLocalizations(const Locale('zh'));

  Future<void> pumpFavorites(
    WidgetTester tester, {
    Size size = const Size(500, 900),
    void Function(AppRuntime runtime)? configureRuntime,
  }) => pumpPerfApp(
    tester,
    desktopShell: false,
    favoritesCount: 5,
    size: size,
    configureRuntime: configureRuntime,
  );

  testWidgets('标题常态只有随机 / 搜索 / 更多，排序与封面收在 ⋮', (tester) async {
    await pumpFavorites(tester);

    expect(find.byKey(const Key('favoritesShuffleButton')), findsOneWidget);
    expect(find.byKey(const Key('favoritesSearchButton')), findsOneWidget);
    expect(find.byKey(const Key('favoritesHeaderOverflow')), findsOneWidget);
    expect(find.byKey(const Key('libraryBrowseModeSwitch')), findsNothing);
    expect(find.byIcon(Icons.ios_share_rounded), findsNothing);
    expect(find.text(l10n.collectionModeAlbums), findsNothing);
    // 窄窗口保持双行列表：没有表格表头。
    expect(find.byType(TrackTableHeader), findsNothing);

    await tester.tap(find.byKey(const Key('favoritesHeaderOverflow')));
    await tester.pumpAndSettle();
    expect(find.text(l10n.sortDefaultOrder), findsOneWidget);
    expect(find.text(l10n.sortByTitle), findsOneWidget);
    expect(find.text(l10n.sortByArtist), findsOneWidget);
    expect(find.text(l10n.playlistCoverChange), findsOneWidget);
  });

  testWidgets('搜索过滤无结果：空态给清除搜索动作，清除后恢复列表', (tester) async {
    await pumpFavorites(tester);
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('favoritesSearchButton')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText), '不存在的歌');
    await tester.pumpAndSettle();

    expect(find.text(l10n.favoritesSearchEmpty), findsOneWidget);
    expect(find.byKey(const Key('collectionSearchEmptyClear')), findsOneWidget);

    await tester.tap(find.byKey(const Key('collectionSearchEmptyClear')));
    await tester.pumpAndSettle();

    expect(find.text(l10n.favoritesSearchEmpty), findsNothing);
    expect(find.text('Performance Track 0'), findsOneWidget);
    expect(
      find.byType(ChannelSearchBar),
      findsOneWidget,
      reason: '清除过滤保留搜索态，只清空输入与过滤词',
    );
  });

  testWidgets('更换列表封面不把列表打回加载态', (tester) async {
    await pumpFavorites(tester);
    // 首屏自己的 skeleton → 正文交叉淡化先跑完，避免把离场层误判成本次回归。
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.text('Performance Track 0')),
    );
    final library = container.read(libraryProvider);
    final controller = container.read(libraryControllerProvider);
    final favorites = library.playlists.singleWhere((p) => p.isFavorites);

    await controller.setPlaylistCoverKey(
      favorites.id,
      'playlist:__favorites__',
    );
    // 只推进一帧：旧实现会在这里清掉曲目读投影并渲染整页 loading。
    await tester.pump();

    expect(find.byType(M3ELoadingIndicator), findsNothing);
    expect(find.text('Performance Track 0'), findsOneWidget);
  });

  testWidgets('合集弹层：曲库固定入口 + 智能列表默认收起', (tester) async {
    await pumpFavorites(tester);

    await tester.tap(find.byKey(const Key('favoritesTitleSwitcher')));
    await tester.pumpAndSettle();
    expect(find.text(l10n.libraryBrowseTitle), findsOneWidget);
    expect(find.text(l10n.smartListsSection), findsOneWidget);
    expect(find.text(l10n.smartMissingFiles), findsNothing);
    // 固定入口不参与拖动排序；当前没有自建列表，因此没有拖动把手。
    expect(find.byIcon(Icons.drag_handle_rounded), findsNothing);
  });

  testWidgets('本地歌曲 ⋮ 提供「核对本地缓存」并执行', (tester) async {
    final index = _SpyIndexStore();
    addTearDown(index.dispose);
    await index.init();
    final cache = _SpyCacheService();
    final downloads = DownloadRecords(initialized: true, supported: true);

    await pumpFavorites(
      tester,
      configureRuntime: (runtime) {
        runtime.put<LocalCacheIndexStore>(index);
        runtime.put<CacheService>(cache);
        runtime.put<DownloadRecords>(downloads);
      },
    );

    await tester.tap(find.byKey(const Key('favoritesTitleSwitcher')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.libraryLocalSongs));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('favoritesHeaderOverflow')));
    await tester.pumpAndSettle();
    expect(find.text(l10n.localCacheCheck), findsOneWidget);

    await tester.tap(find.text(l10n.localCacheCheck));
    await tester.pumpAndSettle();

    expect(index.checks, 1);
    expect(cache.scans, 1);
    expect(find.text(l10n.localCacheCheckDone), findsOneWidget);
  });

  testWidgets('840 宽保留行内列但不渲染表头，仍只用标题弹层', (tester) async {
    await pumpFavorites(tester, size: const Size(840, 900));

    // 收藏页不再有表头行：列标题一个都不渲染。
    expect(find.byType(TrackTableHeader), findsNothing);
    expect(find.text(l10n.tableColumnArtist), findsNothing);
    expect(find.text(l10n.tableColumnAlbum), findsNothing);
    expect(find.text(l10n.tableColumnDuration), findsNothing);
    expect(find.text(l10n.tableColumnPlayedAt), findsNothing);
    // 行内列仍在：歌手 / 专辑值照常显示。
    expect(find.text('Perf Artist 0'), findsOneWidget);
    expect(find.text('Perf Album 0'), findsOneWidget);
    // 宽屏表格列不恢复合集左栏与常驻模式切换行。
    expect(find.byKey(const Key('collectionSplitView')), findsNothing);
    expect(find.byKey(const Key('favoritesHeaderOverflow')), findsOneWidget);
    expect(find.byKey(const Key('favoritesModeSwitch')), findsNothing);
  });

  // 当前曲目的播放音柱在歌名左侧；封面角落不再叠圆形角徽。
  for (final width in [500.0, 840.0]) {
    testWidgets('${width.toInt()} 宽：当前曲目音柱在歌名左侧', (tester) async {
      final backend = await pumpPerfApp(
        tester,
        desktopShell: false,
        favoritesCount: 5,
        size: Size(width, 900),
      );
      final track = Track(
        id: TrackId('perf', 'song-0'),
        title: 'Performance Track 0',
        artists: [Artist(name: 'Perf Artist 0')],
        album: 'Perf Album 0',
        duration: const Duration(minutes: 3),
        origin: TrackOrigin.lx,
      );
      backend.emit(
        PlaybackSnapshot(
          current: track,
          queue: [track],
          currentIndex: 0,
          isPlaying: true,
          duration: const Duration(minutes: 3),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      final row = find.byKey(const ValueKey<String>('perf:song-0'));
      final indicator = find.descendant(
        of: row,
        matching: find.byType(AnimatedPlayingIndicator),
      );
      expect(indicator, findsOneWidget);

      final indicatorX = tester.getTopLeft(indicator).dx;
      final titleX = tester
          .getTopLeft(
            find.descendant(
              of: row,
              matching: find.text('Performance Track 0'),
            ),
          )
          .dx;
      expect(indicatorX, lessThan(titleX), reason: '音柱应在歌名左侧');
    });
  }

  // 窄窗口版式特征化：标题行、搜索行、多选栏都不溢出，且不误出表格表头。
  //
  // 用桌面壳跑：移动壳在 360 宽时顶栏迷你播放器（now_playing_summary）另有
  // 一处与本页无关的溢出；桌面壳在 360 宽的内容区只有 264（导航轨 96），
  // 对收藏页反而是更窄的约束。移动壳的 500 / 840 宽已由上面的用例覆盖。
  for (final width in [360.0]) {
    testWidgets('${width.toInt()} 宽：标题 / 搜索 / 多选栏不溢出', (tester) async {
      await pumpPerfApp(
        tester,
        desktopShell: true,
        favoritesCount: 5,
        size: Size(width, 900),
      );

      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('favoritesTitleSwitcher')), findsOneWidget);
      expect(find.byKey(const Key('favoritesShuffleButton')), findsOneWidget);
      expect(find.byKey(const Key('favoritesSearchButton')), findsOneWidget);
      expect(find.byKey(const Key('favoritesHeaderOverflow')), findsOneWidget);
      expect(find.byType(TrackTableHeader), findsNothing);

      await tester.tap(find.byKey(const Key('favoritesSearchButton')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(ChannelSearchBar), findsOneWidget);

      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await tester.longPress(find.text('Performance Track 1'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('collectionSelectionClose')), findsOneWidget);
      expect(
        find.byKey(const Key('collectionSelectionSelectAll')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('collectionSelectionFavorite')),
        findsOneWidget,
      );
    });
  }
}

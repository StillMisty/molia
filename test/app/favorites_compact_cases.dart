import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:molia/domain/models/library.dart';
import 'package:molia/l10n/app_localizations.dart';
import 'package:molia/pages/favorites/favorites_compact_policy.dart';
import 'package:molia/pages/favorites/favorites_page.dart';
import 'package:molia/providers/library_provider.dart';
import 'package:molia/providers/playback_provider.dart';
import 'package:molia/services/notification_service.dart';
import 'package:molia/widgets/channel_search_bar.dart';
import 'package:molia/widgets/track_row.dart';
import 'package:molia/widgets/track_table_header.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/cover_test_support.dart';
import '../support/fake_library_repository.dart';
import '../support/fakes.dart';
import '../support/perf_app_harness.dart';
import '../support/provider_test_scope.dart';

/// 收藏页紧凑化：渐进式精简列 / 紧凑双行 / 极窄标题行与多选栏。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final l10n = lookupAppLocalizations(const Locale('zh'));

  Future<_FavoritesHarness> createHarness({int count = 5}) async {
    SharedPreferences.setMockInitialValues({});
    final repository = FakeLibraryRepository();
    addTearDown(repository.dispose);
    final favoritesId = await repository.createPlaylist('__favorites__');
    final now = DateTime.now().millisecondsSinceEpoch;
    await repository.addTracksToPlaylist(favoritesId, [
      for (var i = 0; i < count; i++)
        PlaylistTrack(
          playlistId: favoritesId,
          sourceKey: 'perf',
          songId: 'song-$i',
          title: 'Performance Track $i',
          artist: 'Perf Artist ${i % 100}',
          album: 'Perf Album ${i % 40}',
          durationMs: 180000 + i * 1000,
          addedAt: now + i,
          sortOrder: i,
        ),
    ], favoriteChange: true);

    final backend = FakePlaybackFacade();
    final playback = buildTestPlaybackProvider(
      facade: backend,
      libraryRepository: repository,
    );
    addTearDown(playback.dispose);
    await playback.preferencesReady;
    final library = LibraryProvider(
      repository: repository,
      playbackProvider: playback,
    );
    addTearDown(library.dispose);
    await library.refreshPlaylists();

    final scope = ProviderTestScope();
    scope.put<PlaybackProvider>(playback);
    scope.put<LibraryProvider>(library);
    scope.put<NotificationService>(NotificationService());
    putCoverStore(scope);
    return _FavoritesHarness(scope: scope, backend: backend);
  }

  Future<void> pumpPage(
    WidgetTester tester,
    _FavoritesHarness harness, {
    required Size size,
    double textScale = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      harness.scope.wrap(
        M3EMaterialApp(
          data: M3EThemeData(),
          theme: ThemeData.light(),
          locale: const Locale('zh'),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          supportedLocales: const [Locale('zh')],
          home: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(textScale)),
              child: const Scaffold(body: FavoritesPage()),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  TrackRow rowWidget(WidgetTester tester, int index) => tester.widget(
    find.byKey(ValueKey<String>('perf:song-$index')).evaluate().isEmpty
        ? find.byType(TrackRow).first
        : find.descendant(
            of: find.byKey(ValueKey<String>('perf:song-$index')),
            matching: find.byType(TrackRow),
          ),
  );

  group('紧凑策略纯函数', () {
    test('标题行阈值 232：222 宽收进 ⋮，360 桌面壳保留常驻随机', () {
      expect(FavoritesCompactPolicy.showTitleShuffle(198), isFalse);
      expect(FavoritesCompactPolicy.showTitleShuffle(231), isFalse);
      expect(FavoritesCompactPolicy.showTitleShuffle(232), isTrue);
      expect(FavoritesCompactPolicy.showTitleShuffle(232 + 40), isTrue);
    });

    test('多选栏阈值 256：222 宽紧凑，360 桌面壳保持常驻动作', () {
      expect(FavoritesCompactPolicy.showInlineSelectionActions(222), isFalse);
      expect(FavoritesCompactPolicy.showInlineSelectionActions(255), isFalse);
      expect(FavoritesCompactPolicy.showInlineSelectionActions(256), isTrue);
      expect(FavoritesCompactPolicy.showInlineSelectionActions(264), isTrue);
    });
  });

  testWidgets('800×360 标准合集命中精简列：无专辑、歌手与时长同行、无表头', (tester) async {
    final harness = await createHarness();
    await pumpPage(tester, harness, size: const Size(800, 360));

    expect(tester.takeException(), isNull);
    expect(find.byType(TrackTableHeader), findsNothing);
    expect(find.text('Perf Album 0'), findsNothing);
    expect(find.text('Perf Artist 0'), findsOneWidget);
    expect(find.text('3:00'), findsOneWidget);

    final surface = rowWidget(tester, 0).surface;
    expect(surface.tableSpec, TrackRowColumnSpec.standardCompact);
    expect(surface.tableSpec!.hasAlbumColumn, isFalse);
    final rowHeight = tester
        .getSize(
          find.descendant(
            of: find.byKey(const ValueKey<String>('perf:song-0')),
            matching: find.byType(TrackRow),
          ),
        )
        .height;
    expect(rowHeight, closeTo(56, 0.5));

    final titleY = tester.getCenter(find.text('Performance Track 0')).dy;
    final artistY = tester.getCenter(find.text('Perf Artist 0')).dy;
    final durationY = tester.getCenter(find.text('3:00')).dy;
    expect(artistY, closeTo(titleY, 1));
    expect(durationY, closeTo(titleY, 1));
  });

  testWidgets('800×360 移动壳：收藏页精简列且无溢出', (tester) async {
    await pumpPerfApp(
      tester,
      desktopShell: false,
      favoritesCount: 5,
      size: const Size(800, 360),
    );
    expect(tester.takeException(), isNull);
    expect(find.byType(TrackTableHeader), findsNothing);
    expect(find.text('Perf Album 0'), findsNothing);
    expect(find.text('Perf Artist 0'), findsOneWidget);
    expect(find.text('3:00'), findsOneWidget);
    final trackRow = tester.widget<TrackRow>(
      find.descendant(
        of: find.byKey(const ValueKey<String>('perf:song-0')),
        matching: find.byType(TrackRow),
      ),
    );
    expect(trackRow.surface.tableSpec, TrackRowColumnSpec.standardCompact);
  });

  for (final width in [600.0, 500.0, 360.0]) {
    testWidgets('${width.toInt()} 宽内容不足精简阈值：保持双行', (tester) async {
      final harness = await createHarness();
      await pumpPage(tester, harness, size: Size(width, 900));

      expect(tester.takeException(), isNull);
      expect(find.byType(TrackTableHeader), findsNothing);
      expect(rowWidget(tester, 0).surface.tableSpec, isNull);
      expect(find.text('Perf Album 0'), findsNothing);
      expect(find.text('Perf Artist 0'), findsOneWidget);
    });
  }

  testWidgets('840×900 保持完整表格列（专辑列恢复）', (tester) async {
    final harness = await createHarness();
    await pumpPage(tester, harness, size: const Size(840, 900));

    final surface = rowWidget(tester, 0).surface;
    expect(surface.tableSpec, TrackRowColumnSpec.standard);
    expect(surface.tableSpec!.hasAlbumColumn, isTrue);
    expect(find.text('Perf Album 0'), findsOneWidget);
    expect(find.byType(TrackTableHeader), findsNothing);
  });

  testWidgets('222×350 标题行紧凑：随机进 ⋮ 且可触发，搜索按钮可用', (tester) async {
    final harness = await createHarness();
    await pumpPage(tester, harness, size: const Size(222, 350));

    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('favoritesTitleSwitcher')), findsOneWidget);
    expect(find.byKey(const Key('favoritesSearchButton')), findsOneWidget);
    expect(find.byKey(const Key('favoritesHeaderOverflow')), findsOneWidget);
    expect(find.byKey(const Key('favoritesShuffleButton')), findsNothing);
    expect(
      tester.getSize(find.byKey(const Key('favoritesTitleSwitcher'))).height,
      lessThanOrEqualTo(52.5),
    );

    await tester.tap(find.byKey(const Key('favoritesHeaderOverflow')));
    await tester.pumpAndSettle();
    expect(find.text(l10n.shufflePlay), findsOneWidget);
    await tester.tap(find.text(l10n.shufflePlay));
    await tester.pumpAndSettle();
    expect(harness.backend.calls, contains('load'));
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const Key('favoritesSearchButton')));
    await tester.pumpAndSettle();
    expect(find.byType(ChannelSearchBar), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('222×350 多选栏紧凑：只常驻关闭/计数/⋮，菜单可全选', (tester) async {
    final harness = await createHarness();
    await pumpPage(tester, harness, size: const Size(222, 350));

    await tester.longPress(find.text('Performance Track 1'));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byKey(const Key('collectionSelectionClose')), findsOneWidget);
    expect(find.byKey(const Key('collectionSelectionCount')), findsOneWidget);
    expect(
      find.byKey(const Key('collectionSelectionOverflow')),
      findsOneWidget,
    );
    expect(find.byKey(const Key('collectionSelectionSelectAll')), findsNothing);
    expect(find.byKey(const Key('collectionSelectionFavorite')), findsNothing);
    expect(
      find.byKey(const Key('collectionSelectionAddToPlaylist')),
      findsNothing,
    );

    await tester.tap(find.byKey(const Key('collectionSelectionOverflow')));
    await tester.pumpAndSettle();
    expect(find.text(l10n.selectAllItems), findsOneWidget);
    expect(find.text(l10n.favoriteRemove), findsOneWidget);
    expect(find.text(l10n.addToPlaylist), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text(l10n.selectAllItems));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text(l10n.selectionCountSelected(5)), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('360 桌面壳内容区 264：多选栏保持常驻全选/收藏/加入列表', (tester) async {
    final harness = await createHarness();
    // 模拟桌面壳内容区：页面宽 264 由 360 窗口扣掉 96 导航轨。
    await pumpPage(tester, harness, size: const Size(264, 900));
    await tester.longPress(find.text('Performance Track 1'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.byKey(const Key('collectionSelectionSelectAll')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('collectionSelectionFavorite')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('collectionSelectionAddToPlaylist')),
      findsOneWidget,
    );
  });

  testWidgets('222×350 列表行紧凑：64 行高 / 40 封面，itemExtent 同源', (tester) async {
    final harness = await createHarness();
    await pumpPage(tester, harness, size: const Size(222, 350));

    expect(tester.takeException(), isNull);
    final surface = rowWidget(tester, 0).surface;
    expect(surface.dense, isTrue);
    expect(surface.resolvedCoverSize, 40);
    final row = find.byKey(const ValueKey<String>('perf:song-0'));
    final height = tester
        .getSize(find.descendant(of: row, matching: find.byType(TrackRow)))
        .height;
    expect(height, closeTo(64, 0.5));

    final list = tester.widget<ListView>(find.byType(ListView));
    final gap = TrackRow.gapOf(tester.element(row));
    expect(list.itemExtent, closeTo(64 + gap, 0.5));
  });

  testWidgets('222×350 + 200% 字号：标题 / 列表 / 多选无溢出', (tester) async {
    final harness = await createHarness();
    await pumpPage(tester, harness, size: const Size(222, 350), textScale: 2);
    expect(tester.takeException(), isNull);
    expect(rowWidget(tester, 0).surface.dense, isTrue);
    expect(
      tester
          .getSize(
            find.descendant(
              of: find.byKey(const ValueKey<String>('perf:song-0')),
              matching: find.byType(TrackRow),
            ),
          )
          .height,
      greaterThan(64),
    );

    await tester.longPress(find.text('Performance Track 1'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    expect(
      find.byKey(const Key('collectionSelectionOverflow')),
      findsOneWidget,
    );
  });

  testWidgets('500×900 常规手机：随机 / 搜索 / 更多三按钮与多选栏不变', (tester) async {
    final harness = await createHarness();
    await pumpPage(tester, harness, size: const Size(500, 900));
    expect(find.byKey(const Key('favoritesShuffleButton')), findsOneWidget);
    expect(find.byKey(const Key('favoritesSearchButton')), findsOneWidget);
    expect(find.byKey(const Key('favoritesHeaderOverflow')), findsOneWidget);

    await tester.longPress(find.text('Performance Track 1'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.byKey(const Key('collectionSelectionSelectAll')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('collectionSelectionFavorite')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('collectionSelectionAddToPlaylist')),
      findsOneWidget,
    );
    expect(find.byKey(const Key('collectionSelectionOverflow')), findsNothing);
  });

  testWidgets('222×350 行尾 ⋮ 菜单把宽度夹进屏幕，能展开并点选', (tester) async {
    final harness = await createHarness();
    await pumpPage(tester, harness, size: const Size(222, 350));

    final row = find.byKey(const ValueKey<String>('perf:song-0'));
    final menu = find.descendant(
      of: row,
      matching: find.byIcon(Icons.more_vert_rounded),
    );
    expect(menu, findsOneWidget);
    await tester.tap(menu);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text(l10n.addToPlaylist), findsWidgets);

    await tester.tap(find.text(l10n.addToPlaylist).last);
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
  });
}

class _FavoritesHarness {
  _FavoritesHarness({required this.scope, required this.backend});

  final ProviderTestScope scope;
  final FakePlaybackFacade backend;
}

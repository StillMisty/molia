import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:molia/domain/models/library.dart';
import 'package:molia/l10n/app_localizations.dart';
import 'package:molia/pages/favorites/favorites_body.dart';
import 'package:molia/pages/favorites/favorites_page.dart';
import 'package:molia/providers/collection_presenter.dart';
import 'package:molia/providers/library_provider.dart';
import 'package:molia/providers/playback_provider.dart';
import 'package:molia/services/notification_service.dart';
import 'package:molia/widgets/app_state_view.dart';
import 'package:molia/widgets/row_actions.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/cover_test_support.dart';
import '../support/provider_test_scope.dart';
import '../support/fake_library_repository.dart';
import '../support/fakes.dart';

/// 可门控的仓库：命中 `gatedPlaylistId` 的曲目读取会挂起到 [release]，
/// 用来观察「加载中」这一帧。
class _GatedRepository extends FakeLibraryRepository {
  int? gatedPlaylistId;
  Completer<void>? _gate;

  @override
  Future<List<PlaylistTrack>> listPlaylistTracks(
    int playlistId, {
    int? limit,
  }) async {
    if (playlistId == gatedPlaylistId) {
      _gate ??= Completer<void>();
      await _gate!.future;
    }
    return super.listPlaylistTracks(playlistId, limit: limit);
  }

  void release() {
    gatedPlaylistId = null;
    _gate?.complete();
    _gate = null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _GatedRepository repository;
  late LibraryProvider library;
  late PlaybackProvider playback;
  late int favoritesId;
  late int otherId;

  PlaylistTrack track(int playlistId, String songId, String title) =>
      PlaylistTrack(
        playlistId: playlistId,
        sourceKey: 'test',
        songId: songId,
        title: title,
        artist: 'Artist',
        durationMs: 180000,
        addedAt: DateTime.now().millisecondsSinceEpoch,
      );

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    repository = _GatedRepository();
    favoritesId = await repository.createPlaylist('__favorites__');
    await repository.addTracksToPlaylist(favoritesId, [
      track(favoritesId, 'fav-0', 'Favorites Track 0'),
    ], favoriteChange: true);
    otherId = await repository.createPlaylist('Gated List');
    await repository.addTracksToPlaylist(otherId, [
      track(otherId, 'other-0', 'Other Track 0'),
    ]);

    playback = buildTestPlaybackProvider(facade: FakePlaybackFacade());
    library = LibraryProvider(
      repository: repository,
      playbackProvider: playback,
    );
    await playback.preferencesReady;
    await library.refreshPlaylists();
  });

  tearDown(() {
    library.dispose();
    playback.dispose();
    repository.dispose();
  });

  Future<void> pumpPage(
    WidgetTester tester, {
    Size size = const Size(700, 1000),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final scope = ProviderTestScope();
    scope.put<PlaybackProvider>(playback);
    scope.put<LibraryProvider>(library);
    // 行菜单的分享弹层会读提示服务（`_require`），不注册会直接抛错。
    scope.put<NotificationService>(NotificationService());
    putCoverStore(scope);
    await tester.pumpWidget(
      scope.wrap(
        M3EMaterialApp(
          data: M3EThemeData.fromMaterial(ThemeData.light()),
          theme: ThemeData.light(),
          locale: const Locale('zh'),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          supportedLocales: const [Locale('zh')],
          home: const Scaffold(body: FavoritesPage()),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('同合集刷新：保留旧行 + 顶部细进度，不闪居中 spinner', (tester) async {
    await pumpPage(tester);
    expect(find.text('Favorites Track 0'), findsOneWidget);

    repository.gatedPlaylistId = favoritesId;
    library.ensurePlaylistTracks(favoritesId, force: true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));

    expect(find.text('Favorites Track 0'), findsOneWidget);
    expect(find.byKey(const Key('favoritesRefreshProgress')), findsOneWidget);
    expect(find.byType(M3ELoadingIndicator), findsNothing);

    repository.release();
    await tester.pumpAndSettle();
    expect(find.text('Favorites Track 0'), findsOneWidget);
    expect(find.byKey(const Key('favoritesRefreshProgress')), findsNothing);
  });

  testWidgets('切到别的合集：不复用旧合集行，首帧给居中 spinner', (tester) async {
    await pumpPage(tester);
    expect(find.text('Favorites Track 0'), findsOneWidget);

    repository.gatedPlaylistId = otherId;
    await tester.tap(find.byKey(const Key('favoritesTitleSwitcher')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Gated List'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('Favorites Track 0'), findsNothing);
    expect(find.text('Other Track 0'), findsNothing);
    expect(find.byType(M3ELoadingIndicator), findsOneWidget);
    expect(find.byType(AppLoadingView), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AppLoadingView),
        matching: find.text(lookupAppLocalizations(const Locale('zh')).loading),
      ),
      findsOneWidget,
    );

    repository.release();
    await tester.pumpAndSettle();
    expect(find.text('Other Track 0'), findsOneWidget);
  });

  testWidgets('360 宽多选栏：三位数计数省略而不溢出', (tester) async {
    await repository.addTracksToPlaylist(favoritesId, [
      for (var i = 1; i < 120; i++)
        track(favoritesId, 'fav-$i', 'Favorites Track $i'),
    ], favoriteChange: true);
    library.ensurePlaylistTracks(favoritesId, force: true);
    await pumpPage(tester, size: const Size(360, 900));
    await tester.pumpAndSettle();

    await tester.longPress(find.text('Favorites Track 0'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(const Key('collectionSelectionSelectAll')));
    await tester.pump(const Duration(milliseconds: 300));

    final l10n = lookupAppLocalizations(const Locale('zh'));
    expect(find.text(l10n.selectionCountSelected(120)), findsOneWidget);
    expect(find.byKey(const Key('collectionSelectionCount')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('收藏行 ⋮ 菜单可分享：打开分享弹层', (tester) async {
    await pumpPage(tester);
    final l10n = lookupAppLocalizations(const Locale('zh'));

    await tester.tap(find.byType(RowActionMenuButton).first);
    await tester.pumpAndSettle();
    expect(find.text(l10n.shareAction), findsOneWidget);

    await tester.tap(find.text(l10n.shareAction));
    await tester.pumpAndSettle();
    expect(find.text(l10n.trackInfoTrackId), findsOneWidget);
    expect(find.text(l10n.sharePlatformPage), findsOneWidget);
  });

  test('智能列表展开行点击映射回 visibleRows 真实下标与行本体', () {
    CollectionRow row(String songId, {String title = '歌'}) =>
        TrackCollectionRow(
          PlaylistTrack(
            playlistId: 1,
            sourceKey: 'perf',
            songId: songId,
            title: title,
            addedAt: 0,
          ),
        );

    // visibleRows 含被折叠的重复版本：代表行 B 在可见行下标 2，而不是 1。
    final visible = [row('1'), row('2'), row('3', title: 'B')];
    final display = [visible[0], visible[2]];

    final second = favoritesRowTapTarget(
      displayRows: display,
      visibleRows: visible,
      index: 1,
    );
    expect(second?.row.key, 'perf:3');
    expect(second?.row, same(visible[2]));
    expect(
      second?.visibleIndex,
      2,
      reason: '不能把显示下标直接当 visibleRows 下标（旧实现会取到 perf:2）',
    );

    // 展开的版本行同样能回到自己的可见行下标。
    final expandedDisplay = [visible[0], visible[1], visible[2]];
    final version = favoritesRowTapTarget(
      displayRows: expandedDisplay,
      visibleRows: visible,
      index: 1,
    );
    expect(version?.row.key, 'perf:2');
    expect(version?.visibleIndex, 1);

    expect(
      favoritesRowTapTarget(
        displayRows: display,
        visibleRows: visible,
        index: 2,
      ),
      isNull,
      reason: '越界显示下标安全返回',
    );
    final detached = TrackCollectionRow(
      PlaylistTrack(
        playlistId: 1,
        sourceKey: 'perf',
        songId: 'missing',
        title: '不在可见行',
        addedAt: 0,
      ),
    );
    expect(
      favoritesRowTapTarget(
        displayRows: [detached],
        visibleRows: visible,
        index: 0,
      ),
      isNull,
    );
  });
}

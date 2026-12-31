/// 底栏 tab 交互式横滑、共享轴过渡与嵌套分页交接的壳层用例。
library;

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:molia/app/desktop/desktop_shell.dart';
import 'package:molia/app/shell/shell_presentation.dart';
import 'package:molia/app/shell/shell_scroll_hide.dart';
import 'package:molia/data/settings/settings_keys.dart';
import 'package:molia/domain/models/discover.dart';
import 'package:molia/pages/favorites.dart';
import 'package:molia/pages/library.dart';
import 'package:molia/pages/nowplaying.dart';
import 'package:molia/providers/nav_provider.dart';
import 'package:molia/services/haptics.dart';
import 'package:molia/sources/builtin/builtin_transport.dart';
import 'package:molia/sources/builtin/discover_source.dart';
import 'package:molia/utils/shell_swipe_model.dart';
import 'package:molia/widgets/now_playing_controller.dart';
import 'package:molia/widgets/player.dart';
import 'package:molia/widgets/player_morph.dart';
import 'package:molia/widgets/shell_handoff_tabs_view.dart';
import 'package:molia/widgets/shell_page_visibility.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/perf_app_harness.dart';

/// 捕获壳层轻触感：只记录平台通道的 `lightImpact`，不干扰其它系统消息。
class _HapticProbe {
  _HapticProbe() {
    HapticsService.enabledNotifier.value = HapticsService.defaultEnabled;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'HapticFeedback.vibrate') {
        _calls.add(call.arguments);
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
      HapticsService.enabledNotifier.value = HapticsService.defaultEnabled;
    });
  }

  final List<Object?> _calls = [];

  int get lightImpactCount =>
      _calls.where((value) => value == 'HapticFeedbackType.lightImpact').length;

  void clear() => _calls.clear();
}

Finder _barDestination(ShellDestination destination) {
  final icons = switch (destination) {
    ShellDestination.nowPlaying => const [
      Icons.music_note_outlined,
      Icons.music_note_rounded,
    ],
    ShellDestination.favorites => const [
      Icons.favorite_border_rounded,
      Icons.favorite_rounded,
    ],
    ShellDestination.library => const [
      Icons.library_music_outlined,
      Icons.library_music_rounded,
    ],
  };
  return find
      .descendant(
        of: find.byType(M3ENavigationBar),
        matching: find.byWidgetPredicate(
          (widget) => widget is Icon && icons.contains(widget.icon),
        ),
      )
      .first;
}

Future<void> _tapBarDestination(
  WidgetTester tester,
  ShellDestination destination,
) async {
  await tester.tap(_barDestination(destination));
  await tester.pump();
}

/// 页身横滑到下一个可见目的地；确认 / 取消都推到松手后的第一帧。
Future<void> _swipeNext(WidgetTester tester, {required bool confirm}) async {
  final gesture = await tester.startGesture(const Offset(400, 450));
  await gesture.moveBy(const Offset(-30, 0));
  await tester.pump();
  await gesture.moveBy(Offset(confirm ? -190 : -40, 0));
  await tester.pump();
  await gesture.up();
  await tester.pump();
}

class _TestVSync implements TickerProvider {
  @override
  Ticker createTicker(TickerCallback onTick) => Ticker(onTick);
}

class _FakeDiscoverSource extends DiscoverSource {
  @override
  String get sourceKey => 'kw';

  @override
  List<DiscoverLeaderboard> get leaderboards => const [
    DiscoverLeaderboard(id: 'kw__1', name: '飙升榜', bangid: '1'),
  ];

  @override
  Future<List<DiscoverTrack>> leaderboardTracks(
    BuiltinTransport http,
    String bangid,
  ) async => const [];

  @override
  Future<DiscoverTags> tags(BuiltinTransport http) async =>
      const DiscoverTags();

  @override
  Future<DiscoverPlaylistPage> playlists(
    BuiltinTransport http,
    String tagId,
    int page,
  ) async => const DiscoverPlaylistPage(playlists: [], page: 1, limit: 20);

  @override
  Future<DiscoverPlaylistPage> searchPlaylists(
    BuiltinTransport http,
    String keyword,
    int page,
  ) async => const DiscoverPlaylistPage(playlists: [], page: 1, limit: 20);

  @override
  Future<DiscoverDetail> playlistDetail(
    BuiltinTransport http,
    String rawId,
    int page,
  ) async => const DiscoverDetail(
    info: DiscoverPlaylist(
      id: '',
      name: '',
      author: '',
      playCount: 0,
      trackCount: 0,
    ),
    tracks: [],
  );

  @override
  Future<List<String>> hotSearches(BuiltinTransport http) async => const [];
}

/// 记录最近一次页面层包装的共享轴呈现输入（用于断言「只重建包装层」）。
int _selectedIndex(WidgetTester tester) => tester
    .widget<M3ENavigationBar>(find.byType(M3ENavigationBar))
    .selectedIndex;

ShellPageVisibility _pageVisibility(WidgetTester tester, Type page) {
  return tester.widget<ShellPageVisibility>(
    find
        .ancestor(
          of: find.byType(page, skipOffstage: false),
          matching: find.byType(ShellPageVisibility, skipOffstage: false),
        )
        .first,
  );
}

T _pageAncestor<T extends Widget>(WidgetTester tester, Type page) {
  return tester.widget<T>(
    find
        .ancestor(
          of: find.byType(page, skipOffstage: false),
          matching: find.byType(T, skipOffstage: false),
        )
        .first,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> pumpShell(
    WidgetTester tester, {
    Size size = const Size(500, 900),
    List<String> order = const ['favorites', 'library', 'nowPlaying'],
    List<String> hidden = const <String>[],
    String home = 'favorites',
    bool disableAnimations = false,
    bool resetPreferences = true,
  }) async {
    if (resetPreferences) {
      SharedPreferences.setMockInitialValues({
        kShellNavLayout.name:
            '{"order":${_jsonList(order)},"hidden":${_jsonList(hidden)},"home":"$home"}',
      });
    }
    await pumpPerfApp(
      tester,
      desktopShell: false,
      favoritesCount: 20,
      size: size,
      resetPreferences: false,
      waitForHome: false,
      disableAnimations: disableAnimations,
    );
    await pumpFrames(tester, frames: 20);
  }

  group('横滑切页纯逻辑', () {
    test('按可见顺序取相邻项：跳过隐藏、首尾不回绕', () {
      final presentation = ShellPresentation(
        initialDestination: ShellDestination.favorites,
        visibleDestinations: const [
          ShellDestination.favorites,
          ShellDestination.library,
        ],
      );
      // 隐藏 nowPlaying 后，收藏的下一个可见项直接是资料库。
      expect(
        presentation.adjacentDestination(ShellDestination.favorites, 1),
        ShellDestination.library,
      );
      expect(
        presentation.adjacentDestination(ShellDestination.library, 1),
        isNull,
      );
      expect(
        presentation.adjacentDestination(ShellDestination.favorites, -1),
        isNull,
      );
    });

    test('方向 / 进度 / 速度阈值与 RTL 镜像', () {
      expect(shellSwipeDirectionForDelta(-10, isRtl: false), 1);
      expect(shellSwipeDirectionForDelta(10, isRtl: false), -1);
      expect(shellSwipeDirectionForDelta(10, isRtl: true), 1);
      expect(shellSwipeDirectionForDelta(-10, isRtl: true), -1);
      expect(shellSharedAxisTravelSign(direction: 1, isRtl: false), -1);
      expect(shellSharedAxisTravelSign(direction: 1, isRtl: true), 1);
      expect(shellSwipeProgressForDistance(180, extent: 360), 0.5);
      expect(
        shellSwipeConfirms(progress: 0.2, directedVelocity: 800),
        isTrue,
        reason: '快速甩动即使位移小也确认',
      );
      expect(
        shellSwipeConfirms(progress: 0.8, directedVelocity: -800),
        isFalse,
        reason: '反向快速甩动取消',
      );
      expect(
        shellSwipeConfirms(
          progress: shellSwipeConfirmThreshold,
          directedVelocity: 0,
        ),
        isTrue,
      );
      expect(
        shellSwipeConfirms(
          progress: shellSwipeConfirmThreshold - 0.01,
          directedVelocity: 0,
        ),
        isFalse,
      );
    });
  });

  group('共享轴 X 交互式滑动', () {
    testWidgets('拖动中目标页仅预览：不接收交互 / 语义 / 订阅，取消无副作用', (tester) async {
      await pumpShell(tester);

      final swipe = await tester.startGesture(const Offset(400, 450));
      await swipe.moveBy(const Offset(-30, 0));
      await tester.pump();
      await swipe.moveBy(const Offset(-100, 0));
      await tester.pump();

      expect(find.byType(Library), findsOneWidget, reason: '目标页已参与布局预览');
      expect(_selectedIndex(tester), 0, reason: '确认前底栏选中态不变');
      expect(_pageVisibility(tester, Library).visible, isFalse);
      expect(_pageVisibility(tester, FavoritesPage).visible, isTrue);
      expect(_pageAncestor<IgnorePointer>(tester, Library).ignoring, isTrue);
      expect(
        _pageAncestor<ExcludeSemantics>(tester, Library).excluding,
        isTrue,
      );
      expect(_pageAncestor<ExcludeFocus>(tester, Library).excluding, isTrue);

      final incoming = _pageAncestor<Transform>(tester, Library);
      expect(incoming.transform.getTranslation().x, isNot(0));
      final outgoing = _pageAncestor<Transform>(tester, FavoritesPage);
      expect(outgoing.transform.getTranslation().x, isNot(0));

      final prefs = await SharedPreferences.getInstance();
      await swipe.up();
      await pumpFrames(tester, frames: 120);
      expect(_selectedIndex(tester), 0);
      expect(find.byType(Library), findsNothing, reason: '取消后目标页恢复隐藏');
      expect(_pageVisibility(tester, Library).visible, isFalse);
      expect(prefs.getString('shell_last_destination_v1'), isNull);
      expect(find.byType(PlayerMorphFlight), findsNothing);
    });

    testWidgets('松手确认：选中态更新、目标页可交互、副作用只执行一次', (tester) async {
      await pumpShell(tester);

      final gesture = await tester.startGesture(const Offset(400, 450));
      await gesture.moveBy(const Offset(-30, 0));
      await tester.pump();
      await gesture.moveBy(const Offset(-190, 0));
      await tester.pump();
      expect(find.byType(Library), findsOneWidget);
      expect(_selectedIndex(tester), 0);

      await gesture.up();
      await pumpFrames(tester, frames: 120);

      expect(_selectedIndex(tester), 1);
      expect(find.byType(Library), findsOneWidget);
      expect(_pageVisibility(tester, Library).visible, isTrue);
      expect(_pageAncestor<IgnorePointer>(tester, Library).ignoring, isFalse);
      expect(find.byType(FavoritesPage), findsNothing);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('shell_last_destination_v1'), 'library');
    });

    testWidgets('点击与滑动共用过渡控制器：点击立即确认并只布局两页', (tester) async {
      await pumpShell(tester);

      await tester.tap(
        find.descendant(
          of: find.byType(M3ENavigationBar),
          matching: find.byIcon(Icons.library_music_outlined),
        ),
      );
      await tester.pump();
      await pumpFrames(tester, frames: 4);
      expect(_selectedIndex(tester), 1);
      expect(find.byType(Library), findsOneWidget);
      expect(find.byType(FavoritesPage), findsOneWidget);
      expect(find.byType(NowPlaying, skipOffstage: false), findsOneWidget);
      expect(find.byType(NowPlaying), findsNothing, reason: '第三页隐藏不布局');
      expect(_pageVisibility(tester, Library).visible, isTrue);
      final opacity = _pageAncestor<Opacity>(tester, Library).opacity;
      expect(opacity, greaterThan(0));
      expect(opacity, lessThan(1));
      await pumpFrames(tester, frames: 120);
      expect(find.byType(FavoritesPage), findsNothing);
      expect(_pageVisibility(tester, Library).visible, isTrue);
    });

    testWidgets('动画中再次触摸接管并反向：取消后回滚选中与切页记录', (tester) async {
      await pumpShell(tester);
      final prefs = await SharedPreferences.getInstance();

      // 先拖过阈值确认，松手后在回弹 / 落定途中反向拖回。
      final first = await tester.startGesture(const Offset(420, 450));
      await first.moveBy(const Offset(-30, 0));
      await tester.pump();
      await first.moveBy(const Offset(-210, 0));
      await tester.pump();
      await first.up();
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 16));
      expect(_selectedIndex(tester), 1);

      final reverse = await tester.startGesture(const Offset(100, 450));
      await reverse.moveBy(const Offset(40, 0));
      await tester.pump();
      await reverse.moveBy(const Offset(240, 0));
      await tester.pump();
      await reverse.up();
      await pumpFrames(tester, frames: 180);

      expect(_selectedIndex(tester), 0);
      expect(find.byType(FavoritesPage), findsOneWidget);
      expect(find.byType(Library), findsNothing);
      expect(prefs.getString('shell_last_destination_v1'), isNull);
    });

    testWidgets('播放页共享封面随同一进度驱动：拖动出现、取消收回、确认接续', (tester) async {
      await pumpShell(
        tester,
        order: const ['favorites', 'nowPlaying', 'library'],
      );

      final gesture = await tester.startGesture(const Offset(350, 450));
      await gesture.moveBy(const Offset(-30, 0));
      await tester.pump();
      await gesture.moveBy(const Offset(-100, 0));
      await tester.pump();
      await tester.pump();

      expect(find.byType(PlayerMorphFlight), findsOneWidget);
      final progressBefore = tester
          .widget<PlayerMorphFlight>(find.byType(PlayerMorphFlight))
          .animation
          .value;
      await gesture.moveBy(const Offset(-80, 0));
      await tester.pump();
      final progressAfter = tester
          .widget<PlayerMorphFlight>(find.byType(PlayerMorphFlight))
          .animation
          .value;
      expect(progressAfter, greaterThan(progressBefore));

      // 拖回并取消：副本移除，播放页不展开、不产生切页副作用。
      await gesture.moveBy(const Offset(200, 0));
      await tester.pump();
      await gesture.up();
      await pumpFrames(tester, frames: 120);
      expect(find.byType(PlayerMorphFlight), findsNothing);
      expect(_selectedIndex(tester), 0);
      expect(find.byType(NowPlaying), findsNothing);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('shell_last_destination_v1'), isNull);

      final confirm = await tester.startGesture(const Offset(350, 450));
      await confirm.moveBy(const Offset(-30, 0));
      await tester.pump();
      await confirm.moveBy(const Offset(-220, 0));
      await tester.pump();
      await tester.pump();
      expect(find.byType(PlayerMorphFlight), findsOneWidget);
      await confirm.up();
      await pumpFrames(tester, frames: 140);
      expect(find.byType(PlayerMorphFlight), findsNothing);
      expect(_selectedIndex(tester), 1);
      expect(find.byType(NowPlaying), findsOneWidget);
      expect(tester.getSize(find.byType(Player)).height, greaterThan(0));
    });

    testWidgets('横滑进入播放页：共享封面落点取稳态页坐标，不含共享轴位移', (tester) async {
      await pumpShell(
        tester,
        order: const ['favorites', 'nowPlaying'],
        home: 'favorites',
      );

      final gesture = await tester.startGesture(const Offset(350, 450));
      await gesture.moveBy(const Offset(-30, 0));
      await tester.pump();
      await gesture.moveBy(const Offset(-220, 0));
      await tester.pump();
      await tester.pump();

      expect(find.byType(PlayerMorphFlight), findsOneWidget);
      final flight = tester.widget<PlayerMorphFlight>(
        find.byType(PlayerMorphFlight),
      );
      expect(
        _pageAncestor<Transform>(
          tester,
          NowPlaying,
        ).transform.getTranslation().x.abs(),
        greaterThan(1),
        reason: '抓取时目标页仍带共享轴位移，才能验证落点已剔除它',
      );
      final captured = flight.geometry.pageCover;

      await gesture.up();
      await pumpFrames(tester, frames: 180);
      expect(find.byType(PlayerMorphFlight), findsNothing);

      final morph = tester.widget<NowPlaying>(find.byType(NowPlaying)).morph!;
      final settled = tester.getRect(find.byKey(morph.pageCoverKey));
      expect(captured.center.dx, closeTo(settled.center.dx, 0.5));
      expect(captured.center.dy, closeTo(settled.center.dy, 0.5));
    });

    testWidgets('点击进入播放页：共享封面落点同样不含共享轴位移', (tester) async {
      await pumpShell(
        tester,
        order: const ['favorites', 'nowPlaying'],
        home: 'favorites',
      );

      await tester.tap(
        find
            .descendant(
              of: find.byType(M3ENavigationBar),
              matching: find.byWidgetPredicate(
                (widget) =>
                    widget is Icon &&
                    (widget.icon == Icons.music_note_rounded ||
                        widget.icon == Icons.music_note_outlined),
              ),
            )
            .first,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));

      expect(find.byType(PlayerMorphFlight), findsOneWidget);
      final flight = tester.widget<PlayerMorphFlight>(
        find.byType(PlayerMorphFlight),
      );
      final captured = flight.geometry.pageCover;

      await pumpFrames(tester, frames: 180);
      expect(find.byType(PlayerMorphFlight), findsNothing);

      final morph = tester.widget<NowPlaying>(find.byType(NowPlaying)).morph!;
      final settled = tester.getRect(find.byKey(morph.pageCoverKey));
      expect(captured.center.dx, closeTo(settled.center.dx, 0.5));
      expect(captured.center.dy, closeTo(settled.center.dy, 0.5));
    });

    testWidgets('播放页收起态切换 tab：不触发共享封面飞行', (tester) async {
      await pumpShell(
        tester,
        order: const ['favorites', 'nowPlaying'],
        home: 'favorites',
      );
      Finder navIcon(IconData icon) => find
          .descendant(
            of: find.byType(M3ENavigationBar),
            matching: find.byIcon(icon),
          )
          .first;
      final nowPlayingNav = find
          .descendant(
            of: find.byType(M3ENavigationBar),
            matching: find.byWidgetPredicate(
              (widget) =>
                  widget is Icon &&
                  (widget.icon == Icons.music_note_rounded ||
                      widget.icon == Icons.music_note_outlined),
            ),
          )
          .first;

      await tester.tap(nowPlayingNav);
      await pumpFrames(tester, frames: 150);
      expect(find.byType(NowPlaying), findsOneWidget);
      await tester.tap(nowPlayingNav);
      await pumpFrames(tester, frames: 180);
      expect(tester.getSize(find.byType(Player)).height, closeTo(0, 1));

      await tester.tap(navIcon(Icons.favorite_border_rounded));
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(find.byType(PlayerMorphFlight), findsNothing);
      }
      expect(find.byType(FavoritesPage), findsOneWidget);
    });

    testWidgets('减弱动效：拖动不位移、不插封面飞行副本', (tester) async {
      await pumpShell(
        tester,
        order: const ['favorites', 'nowPlaying', 'library'],
        disableAnimations: true,
      );
      final gesture = await tester.startGesture(const Offset(400, 450));
      await gesture.moveBy(const Offset(-30, 0));
      await tester.pump();
      await gesture.moveBy(const Offset(-220, 0));
      await tester.pump();
      await tester.pump();
      expect(find.byType(NowPlaying), findsOneWidget);
      expect(
        _pageAncestor<Transform>(
          tester,
          NowPlaying,
        ).transform.getTranslation().x,
        0,
      );
      expect(find.byType(PlayerMorphFlight), findsNothing);
      await gesture.up();
      await pumpFrames(tester, frames: 60);
      expect(_selectedIndex(tester), 1);
    });
  });

  group('可取消事务与连续改道', () {
    test('NowPlayingController 快照恢复待处理 tab / 展开请求与页面状态', () {
      final controller = NowPlayingController()
        ..activeTab.value = nowPlayingQueueTabIndex
        ..pageExpanded.value = false;
      final snapshot = controller.captureSnapshot();

      controller
        ..showLyricsTab()
        ..expand();
      expect(controller.state.requestedTab, nowPlayingLyricsTabIndex);
      expect(controller.state.requestedExpansion, isTrue);

      controller.restoreSnapshot(snapshot);
      expect(controller.state.requestedTab, snapshot.requestedTab);
      expect(controller.state.tabRequestVersion, snapshot.tabRequestVersion);
      expect(controller.state.requestedExpansion, snapshot.requestedExpansion);
      expect(controller.activeTab.value, nowPlayingQueueTabIndex);
      expect(controller.pageExpanded.value, isFalse);
      final restore = controller.takeRestoreRequest();
      expect(restore, isNotNull);
      expect(restore!.activeTab, nowPlayingQueueTabIndex);
      expect(restore.pageExpanded, isFalse);
      controller.dispose();
    });

    testWidgets('确认进入播放页后立刻反向：撤销待处理歌词 / 展开与切页记录', (tester) async {
      await pumpShell(
        tester,
        order: const ['favorites', 'nowPlaying', 'library'],
        home: 'favorites',
      );

      // 进入播放页，停在队列页并收起成歌词整页，再离开。
      await tester.tap(
        find
            .descendant(
              of: find.byType(M3ENavigationBar),
              matching: find.byWidgetPredicate(
                (widget) =>
                    widget is Icon &&
                    (widget.icon == Icons.music_note_outlined ||
                        widget.icon == Icons.music_note_rounded),
              ),
            )
            .first,
      );
      await pumpFrames(tester, frames: 150);
      expect(find.byType(NowPlaying), findsOneWidget);
      final nowPlaying = tester.widget<NowPlaying>(find.byType(NowPlaying));
      final controller = nowPlaying.controller!;
      final pageView = tester.widget<PageView>(
        find.descendant(
          of: find.byType(NowPlaying),
          matching: find.byType(PageView),
        ),
      );
      pageView.controller!.jumpToPage(nowPlayingQueueTabIndex);
      await pumpFrames(tester, frames: 5);
      expect(controller.activeTab.value, nowPlayingQueueTabIndex);

      // 底栏重复点击播放页 -> 收起成歌词整页（播放器高度 0）。
      await tester.tap(
        find
            .descendant(
              of: find.byType(M3ENavigationBar),
              matching: find.byWidgetPredicate(
                (widget) =>
                    widget is Icon &&
                    (widget.icon == Icons.music_note_rounded ||
                        widget.icon == Icons.music_note_outlined),
              ),
            )
            .first,
      );
      await pumpFrames(tester, frames: 180);
      expect(tester.getSize(find.byType(Player)).height, closeTo(0, 1));
      expect(controller.pageExpanded.value, isFalse);

      // 离开播放页到收藏。
      await tester.tap(
        find.descendant(
          of: find.byType(M3ENavigationBar),
          matching: find.byIcon(Icons.favorite_border_rounded),
        ),
      );
      await pumpFrames(tester, frames: 150);
      expect(find.byType(FavoritesPage), findsOneWidget);
      expect(find.byType(NowPlaying), findsNothing);
      expect(controller.activeTab.value, nowPlayingQueueTabIndex);
      expect(controller.pageExpanded.value, isFalse);

      // 从收藏横滑进播放页，确认后立刻反向拖回取消。
      final swipe = await tester.startGesture(const Offset(350, 450));
      await swipe.moveBy(const Offset(-30, 0));
      await tester.pump();
      await swipe.moveBy(const Offset(-220, 0));
      await tester.pump();
      await swipe.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(_selectedIndex(tester), 1);
      // 提交已经发出歌词与展开请求（待回滚）。
      expect(controller.activeTab.value, nowPlayingLyricsTabIndex);

      // 在播放页顶部播放器区域（尚未完全展开、不抢横向手势）立刻反向拖回。
      final playerRect = tester.getRect(find.byType(Player));
      final reverse = await tester.startGesture(
        Offset(60, playerRect.top + (playerRect.height / 2).clamp(4, 30)),
      );
      await reverse.moveBy(const Offset(25, 0));
      await tester.pump();
      await reverse.moveBy(const Offset(320, 0));
      await tester.pump();
      await reverse.up();
      await pumpFrames(tester, frames: 180);

      expect(_selectedIndex(tester), 0);
      expect(find.byType(FavoritesPage), findsOneWidget);
      expect(find.byType(NowPlaying), findsNothing);
      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getString('shell_last_destination_v1'),
        'favorites',
        reason: '切页记录回滚到进入前的上一页，而不是保留 nowPlaying',
      );
      expect(controller.activeTab.value, nowPlayingQueueTabIndex);
      expect(controller.pageExpanded.value, isFalse);
      final hiddenPageView = tester.widget<PageView>(
        find.descendant(
          of: find.byType(NowPlaying, skipOffstage: false),
          matching: find.byType(PageView, skipOffstage: false),
        ),
      );
      expect(hiddenPageView.controller!.page!.round(), nowPlayingQueueTabIndex);
      final hiddenPlayer = tester.widget<Player>(
        find.descendant(
          of: find.byType(NowPlaying, skipOffstage: false),
          matching: find.byType(Player, skipOffstage: false),
        ),
      );
      expect(hiddenPlayer.expandAnimation!.value, closeTo(0, 0.01));

      // 等待若干帧：不得出现迟到的歌词切换或展开。
      await pumpFrames(tester, frames: 120);
      expect(controller.activeTab.value, nowPlayingQueueTabIndex);
      expect(controller.pageExpanded.value, isFalse);
      expect(hiddenPageView.controller!.page!.round(), nowPlayingQueueTabIndex);
      expect(hiddenPlayer.expandAnimation!.value, closeTo(0, 0.01));
    });

    testWidgets('过渡中点击第三目标：沿当前进度连续改道，不跳到满进度旧目标', (tester) async {
      await pumpShell(
        tester,
        order: const ['library', 'favorites', 'nowPlaying'],
        home: 'library',
      );

      await tester.tap(
        find.descendant(
          of: find.byType(M3ENavigationBar),
          matching: find.byIcon(Icons.favorite_border_rounded),
        ),
      );
      await tester.pump();
      // 推进到中段进度（外层与目标层都处于过渡中）。
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        final libraryOpacity = _pageAncestor<Opacity>(tester, Library).opacity;
        if (libraryOpacity > 0.1 && libraryOpacity < 0.9) break;
      }
      expect(_selectedIndex(tester), 1);
      final outBefore = _pageAncestor<Opacity>(tester, Library).opacity;
      final inBefore = _pageAncestor<Opacity>(tester, FavoritesPage).opacity;
      expect(outBefore, inExclusiveRange(0, 1));
      expect(inBefore, greaterThan(0));

      // 中途点击第三个 tab（播放页）：不先落到旧目标满进度，而从当前进度
      // 改道到新目标。
      await tester.tap(
        find
            .descendant(
              of: find.byType(M3ENavigationBar),
              matching: find.byWidgetPredicate(
                (widget) =>
                    widget is Icon &&
                    (widget.icon == Icons.music_note_outlined ||
                        widget.icon == Icons.music_note_rounded),
              ),
            )
            .first,
      );
      await tester.pump();
      expect(_selectedIndex(tester), 2);
      expect(find.byType(FavoritesPage), findsNothing, reason: '旧目标不应以满进度画面出现');
      final outAfter = _pageAncestor<Opacity>(tester, Library).opacity;
      final inAfter = _pageAncestor<Opacity>(tester, NowPlaying).opacity;
      expect(outAfter, closeTo(outBefore, 0.05));
      expect(inAfter, closeTo(inBefore, 0.05));
      expect(outAfter, inExclusiveRange(0, 1));
      expect(inAfter, lessThan(1));

      await pumpFrames(tester, frames: 160);
      expect(_selectedIndex(tester), 2);
      expect(find.byType(NowPlaying), findsOneWidget);
      expect(find.byType(Library), findsNothing);
      expect(find.byType(FavoritesPage), findsNothing);
    });
  });

  group('壳层触感反馈边界', () {
    testWidgets('空闲点击切换目的地一次；重复点击当前项一次，落定不补发', (tester) async {
      await pumpShell(tester);
      final haptics = _HapticProbe();

      await _tapBarDestination(tester, ShellDestination.library);
      expect(haptics.lightImpactCount, 1);
      await pumpFrames(tester, frames: 120);
      expect(_selectedIndex(tester), 1);
      expect(haptics.lightImpactCount, 1, reason: '程序落定不补发触感');

      haptics.clear();
      await _tapBarDestination(tester, ShellDestination.library);
      expect(haptics.lightImpactCount, 1, reason: '重复点击是真实激活');
      await pumpFrames(tester, frames: 30);
      expect(haptics.lightImpactCount, 1);
    });

    testWidgets('横滑取消不震动，确认恰好一次', (tester) async {
      await pumpShell(tester);
      final haptics = _HapticProbe();

      await _swipeNext(tester, confirm: false);
      expect(haptics.lightImpactCount, 0);
      await pumpFrames(tester, frames: 120);
      expect(_selectedIndex(tester), 0);
      expect(haptics.lightImpactCount, 0);

      await _swipeNext(tester, confirm: true);
      expect(haptics.lightImpactCount, 1);
      await pumpFrames(tester, frames: 120);
      expect(_selectedIndex(tester), 1);
      expect(haptics.lightImpactCount, 1, reason: '横滑确认只震一次');
    });

    testWidgets('横滑确认落定未结束时点回上一页：回滚仍恰好一次', (tester) async {
      await pumpShell(tester);
      final haptics = _HapticProbe();

      await _swipeNext(tester, confirm: true);
      expect(haptics.lightImpactCount, 1);
      await tester.pump(const Duration(milliseconds: 16));
      expect(_selectedIndex(tester), 1, reason: '确认已提交，但落定尚未结束');

      await _tapBarDestination(tester, ShellDestination.favorites);
      expect(haptics.lightImpactCount, 2, reason: '落定中回滚也是被接受的点击');
      await pumpFrames(tester, frames: 160);
      expect(_selectedIndex(tester), 0);
      expect(haptics.lightImpactCount, 2, reason: '回滚收尾不补发');
    });

    testWidgets('横滑确认落定未结束时点 active.to：不依赖 commit 分支且恰好一次', (tester) async {
      await pumpShell(tester);
      final haptics = _HapticProbe();

      await _swipeNext(tester, confirm: true);
      expect(haptics.lightImpactCount, 1);
      await tester.pump(const Duration(milliseconds: 16));
      expect(_selectedIndex(tester), 1);

      await _tapBarDestination(tester, ShellDestination.library);
      expect(haptics.lightImpactCount, 2);
      await pumpFrames(tester, frames: 120);
      expect(_selectedIndex(tester), 1);
      expect(haptics.lightImpactCount, 2);
    });

    testWidgets('横滑确认落定未结束时点第三目标：改道恰好一次', (tester) async {
      await pumpShell(tester);
      final haptics = _HapticProbe();

      await _swipeNext(tester, confirm: true);
      expect(haptics.lightImpactCount, 1);
      await tester.pump(const Duration(milliseconds: 16));
      expect(_selectedIndex(tester), 1);

      await _tapBarDestination(tester, ShellDestination.nowPlaying);
      expect(haptics.lightImpactCount, 2);
      await pumpFrames(tester, frames: 160);
      expect(_selectedIndex(tester), 2);
      expect(haptics.lightImpactCount, 2, reason: '改道后的落定不补发');
    });

    testWidgets('落定结束后点击新目的地：恰好一次', (tester) async {
      await pumpShell(tester);
      final haptics = _HapticProbe();

      await _swipeNext(tester, confirm: true);
      await pumpFrames(tester, frames: 120);
      expect(_selectedIndex(tester), 1);
      expect(haptics.lightImpactCount, 1);

      haptics.clear();
      await _tapBarDestination(tester, ShellDestination.nowPlaying);
      expect(haptics.lightImpactCount, 1);
      await pumpFrames(tester, frames: 160);
      expect(_selectedIndex(tester), 2);
      expect(haptics.lightImpactCount, 1);
    });

    testWidgets('隐藏目的地与越界快捷键不震动；有效切换一次', (tester) async {
      await pumpShell(tester);
      final haptics = _HapticProbe();

      // 抓一份旧底栏回调：随后隐藏资料库，旧索引仍指向隐藏目的地。
      final bar = tester.widget<M3ENavigationBar>(
        find.byType(M3ENavigationBar),
      );
      final container = ProviderScope.containerOf(
        tester.element(find.byType(M3ENavigationBar)),
      );
      await container
          .read(navProvider.notifier)
          .setVisible(ShellDestination.library, false);
      await tester.pump();
      haptics.clear();

      bar.onDestinationSelected!(1);
      await tester.pump();
      expect(_selectedIndex(tester), 0);
      expect(haptics.lightImpactCount, 0, reason: '隐藏目的地不参与导航也不震动');

      await pumpPerfApp(
        tester,
        desktopShell: true,
        favoritesCount: 3,
        size: const Size(1200, 900),
        waitForHome: false,
      );
      await pumpFrames(tester, frames: 20);
      haptics.clear();
      final desktop = tester.widget<DesktopShell>(find.byType(DesktopShell));
      desktop.onSelectDestinationIndex(-1);
      desktop.onSelectDestinationIndex(3);
      await tester.pump();
      expect(haptics.lightImpactCount, 0, reason: '无效快捷键索引 no-op');
      desktop.onSelectDestinationIndex(0);
      await tester.pump();
      expect(haptics.lightImpactCount, 1);
      await pumpFrames(tester, frames: 120);
      expect(haptics.lightImpactCount, 1);
    });

    testWidgets('运行期隐藏当前页 / 重排导航：底栏与有效页面立即同步', (tester) async {
      await pumpShell(tester, home: 'favorites');
      expect(_selectedIndex(tester), 0);
      expect(_pageVisibility(tester, FavoritesPage).visible, isTrue);

      final container = ProviderScope.containerOf(
        tester.element(find.byType(M3ENavigationBar)),
      );
      final nav = container.read(navProvider.notifier);

      await nav.setVisible(ShellDestination.favorites, false);
      await tester.pump();
      expect(
        tester
            .widget<M3ENavigationBar>(find.byType(M3ENavigationBar))
            .destinations,
        hasLength(2),
        reason: '隐藏目的地后底栏立即少一项，不依赖 didChangeDependencies',
      );
      expect(_pageVisibility(tester, FavoritesPage).visible, isFalse);
      expect(_pageVisibility(tester, Library).visible, isTrue);
      expect(_selectedIndex(tester), 0);

      await nav.reorder(2, 0);
      await tester.pump();
      expect(_selectedIndex(tester), 0);
      expect(tester.takeException(), isNull);

      await nav.setVisible(ShellDestination.favorites, true);
      await tester.pump();
      expect(
        tester
            .widget<M3ENavigationBar>(find.byType(M3ENavigationBar))
            .destinations,
        hasLength(3),
      );
    });

    testWidgets('播放页不可收起版式重复点击：被拒绝的 no-op 不震动', (tester) async {
      await pumpShell(
        tester,
        size: const Size(900, 900),
        order: const ['favorites', 'library', 'nowPlaying'],
        home: 'nowPlaying',
      );
      final haptics = _HapticProbe();
      final nowPlayingIcon = find
          .descendant(
            of: find.byType(M3ENavigationRail),
            matching: find.byWidgetPredicate(
              (widget) =>
                  widget is Icon &&
                  (widget.icon == Icons.music_note_rounded ||
                      widget.icon == Icons.music_note_outlined),
            ),
          )
          .first;

      await tester.tap(nowPlayingIcon);
      await tester.pump();
      expect(haptics.lightImpactCount, 0);
    });

    testWidgets('收藏长按：已在本页恰好一次', (tester) async {
      await pumpShell(tester);
      final haptics = _HapticProbe();

      await tester.longPress(
        find.byKey(const Key('shellNavLongPress-favorites')),
      );
      await tester.pump();
      expect(haptics.lightImpactCount, 1);
      await pumpFrames(tester, frames: 40);
      expect(haptics.lightImpactCount, 1);
    });

    testWidgets('收藏长按：从别页切过来由激活路径给一次，不双发', (tester) async {
      await pumpShell(tester, home: 'library');
      final haptics = _HapticProbe();

      await tester.longPress(
        find.byKey(const Key('shellNavLongPress-favorites')),
      );
      await tester.pump();
      expect(haptics.lightImpactCount, 1, reason: '切页与长按不双发');
      await pumpFrames(tester, frames: 120);
      expect(_selectedIndex(tester), 0);
      expect(haptics.lightImpactCount, 1);
    });

    testWidgets('嵌套分页交接：取消不震动，确认一次', (tester) async {
      SharedPreferences.setMockInitialValues({
        kShellNavLayout.name: '{"order":["library","favorites","nowPlaying"],"hidden":[],"home":"library"}',
      });
      await pumpPerfApp(
        tester,
        desktopShell: false,
        favoritesCount: 3,
        size: const Size(500, 900),
        resetPreferences: false,
        waitForHome: false,
        discoverSources: {'kw': _FakeDiscoverSource()},
      );
      await pumpFrames(tester, frames: 30);
      final tabsPageView = tester.widget<PageView>(
        find.descendant(
          of: find.byType(ShellHandoffTabsView),
          matching: find.byType(PageView),
        ),
      );
      final tabCount = tabsPageView.childrenDelegate.estimatedChildCount ?? 0;
      tabsPageView.controller!.jumpToPage(tabCount - 1);
      await pumpFrames(tester, frames: 5);
      final haptics = _HapticProbe();

      final cancel = await tester.startGesture(const Offset(400, 500));
      await cancel.moveBy(const Offset(-30, 0));
      await tester.pump();
      await cancel.moveBy(const Offset(-120, 0));
      await tester.pump();
      await cancel.cancel();
      await tester.pump();
      expect(haptics.lightImpactCount, 0);
      await pumpFrames(tester, frames: 120);
      expect(_selectedIndex(tester), 0);
      expect(haptics.lightImpactCount, 0);

      final confirm = await tester.startGesture(const Offset(400, 500));
      await confirm.moveBy(const Offset(-30, 0));
      await tester.pump();
      await confirm.moveBy(const Offset(-200, 0));
      await tester.pump();
      await confirm.up();
      await tester.pump();
      expect(haptics.lightImpactCount, 1);
      await pumpFrames(tester, frames: 140);
      expect(_selectedIndex(tester), 1);
      expect(haptics.lightImpactCount, 1);
    });
  });

  group('底栏滚动收起连续控制器', () {
    test('滚动像素 1:1 推进 / 回露，夹在端点内且反向立即生效', () {
      final controller = ShellBottomBarController(vsync: _TestVSync());
      addTearDown(controller.dispose);
      controller.setBarHeight(80);

      expect(controller.hiddenPixels, 0);
      controller.onScrollPixels(30);
      expect(controller.hiddenPixels, closeTo(30, 0.01));
      expect(controller.progress, closeTo(30 / 80, 0.001));

      // 反向立刻回收，无需阈值或等待动画完成。
      controller.onScrollPixels(-12);
      expect(controller.hiddenPixels, closeTo(18, 0.01));

      controller.onScrollPixels(200);
      expect(controller.hiddenPixels, closeTo(80, 0.01));
      controller.onScrollPixels(-30);
      expect(controller.hiddenPixels, closeTo(50, 0.01));
    });

    test('滚动结束按最后方向收口；减弱动效直达端点；reveal / reset 清空', () {
      final controller = ShellBottomBarController(vsync: _TestVSync());
      addTearDown(controller.dispose);
      controller.setBarHeight(80);

      controller.onScrollPixels(25);
      controller.endScroll(reduceMotion: true);
      expect(controller.hiddenPixels, closeTo(80, 0.01));

      controller.onScrollPixels(-40);
      expect(controller.hiddenPixels, closeTo(40, 0.01));
      controller.endScroll(reduceMotion: true);
      expect(controller.hiddenPixels, closeTo(0, 0.01));

      controller.onScrollPixels(30);
      controller.reveal(reduceMotion: true);
      expect(controller.hiddenPixels, closeTo(0, 0.01));

      controller.onScrollPixels(50);
      controller.reset();
      expect(controller.hiddenPixels, closeTo(0, 0.01));
    });
  });

  group('嵌套分页交接（资料库 / 播放页）', () {
    testWidgets('播放页内容分页到末页边界：剩余位移同手势驱动外层，不误两级', (tester) async {
      await pumpShell(
        tester,
        order: const ['library', 'nowPlaying', 'favorites'],
        home: 'nowPlaying',
      );
      await pumpFrames(tester, frames: 60);
      expect(find.byType(NowPlaying), findsOneWidget);
      final pageView = tester.widget<PageView>(
        find.descendant(
          of: find.byType(NowPlaying),
          matching: find.byType(PageView),
        ),
      );
      pageView.controller!.jumpToPage(2);
      await pumpFrames(tester, frames: 3);
      expect(pageView.controller!.page!.round(), 2);

      // 末页继续左滑：外层进入切页过渡（到相邻的收藏），拖动中即跟手。
      final gesture = await tester.startGesture(const Offset(350, 700));
      await gesture.moveBy(const Offset(-30, 0));
      await tester.pump();
      await gesture.moveBy(const Offset(-120, 0));
      await tester.pump();
      expect(_selectedIndex(tester), 1, reason: '未松手确认前选中态不变');
      expect(
        _pageVisibility(tester, FavoritesPage).visible,
        isFalse,
        reason: '外层目标页仅预览',
      );
      expect(pageView.controller!.page!.round(), 2);

      // 继续长拖仍只推进到相邻收藏，不一次跳两级。
      await gesture.moveBy(const Offset(-500, 0));
      await tester.pump();
      await gesture.up();
      await pumpFrames(tester, frames: 140);
      expect(_selectedIndex(tester), 2);
      expect(find.byType(FavoritesPage), findsOneWidget);
    });

    testWidgets('长拖从中间页经过末页：未过外层阈值只切换内层', (tester) async {
      await pumpShell(
        tester,
        order: const ['library', 'nowPlaying', 'favorites'],
        home: 'nowPlaying',
      );
      await pumpFrames(tester, frames: 60);
      final pageView = tester.widget<PageView>(
        find.descendant(
          of: find.byType(NowPlaying),
          matching: find.byType(PageView),
        ),
      );
      pageView.controller!.jumpToPage(1);
      await pumpFrames(tester, frames: 3);

      // 500 宽：先走完内层一页（约 500px），再给少量外层位移（< 阈值）。
      final gesture = await tester.startGesture(const Offset(450, 700));
      for (var i = 0; i < 12; i++) {
        await gesture.moveBy(const Offset(-40, 0));
        await tester.pump();
      }
      // 总计 480px：接近末页但未过外层确认阈值，再松手只切换内层。
      await gesture.up();
      await pumpFrames(tester, frames: 120);
      expect(pageView.controller!.page!.round(), 2);
      expect(_selectedIndex(tester), 1, reason: '外层未过阈值，不切页');

      // 同一手势继续长拖：经过末页并继续确认外层，一次只切到相邻收藏。
      final longDrag = await tester.startGesture(const Offset(450, 700));
      for (var i = 0; i < 18; i++) {
        await longDrag.moveBy(const Offset(-45, 0));
        await tester.pump();
      }
      // 内层已在末页；后段位移推动外层确认。
      await longDrag.up();
      await pumpFrames(tester, frames: 160);
      expect(_selectedIndex(tester), 2);
      expect(find.byType(FavoritesPage), findsOneWidget);
    });

    testWidgets('外层首尾无相邻可见 tab 时不交接', (tester) async {
      await pumpShell(
        tester,
        order: const ['favorites', 'nowPlaying'],
        home: 'nowPlaying',
      );
      await pumpFrames(tester, frames: 60);
      final pageView = tester.widget<PageView>(
        find.descendant(
          of: find.byType(NowPlaying),
          matching: find.byType(PageView),
        ),
      );
      pageView.controller!.jumpToPage(2);
      await pumpFrames(tester, frames: 3);

      final gesture = await tester.startGesture(const Offset(350, 700));
      await gesture.moveBy(const Offset(-30, 0));
      await tester.pump();
      await gesture.moveBy(const Offset(-160, 0));
      await tester.pump();
      // nowPlaying 是最后一个可见项：外层不进入过渡。
      expect(_selectedIndex(tester), 1);
      expect(find.byType(FavoritesPage), findsNothing);
      await gesture.up();
      await pumpFrames(tester, frames: 100);
      expect(_selectedIndex(tester), 1);
    });

    testWidgets('资料库子 tab 按当前可见 tab 判断边界并交接外层', (tester) async {
      SharedPreferences.setMockInitialValues({
        kShellNavLayout.name: '{"order":["library","favorites","nowPlaying"],"hidden":[],"home":"library"}',
      });
      await pumpPerfApp(
        tester,
        desktopShell: false,
        favoritesCount: 3,
        size: const Size(500, 900),
        resetPreferences: false,
        waitForHome: false,
        discoverSources: {'kw': _FakeDiscoverSource()},
      );
      await pumpFrames(tester, frames: 30);
      expect(find.byType(Library), findsOneWidget);
      expect(find.byType(ShellHandoffTabsView), findsOneWidget);
      final tabsPageView = tester.widget<PageView>(
        find.descendant(
          of: find.byType(ShellHandoffTabsView),
          matching: find.byType(PageView),
        ),
      );
      final tabCount = tabsPageView.childrenDelegate.estimatedChildCount ?? 0;
      expect(tabCount, greaterThanOrEqualTo(2));
      tabsPageView.controller!.jumpToPage(tabCount - 1);
      await pumpFrames(tester, frames: 5);

      // 当前最末可见子 tab 继续左滑：剩余位移同手势推动外层到收藏。
      final gesture = await tester.startGesture(const Offset(400, 500));
      await gesture.moveBy(const Offset(-30, 0));
      await tester.pump();
      await gesture.moveBy(const Offset(-200, 0));
      await tester.pump();
      expect(_selectedIndex(tester), 0, reason: '外层确认前选中态不变');
      await gesture.up();
      await pumpFrames(tester, frames: 140);
      expect(_selectedIndex(tester), 1);
      expect(find.byType(FavoritesPage), findsOneWidget);
    });

    testWidgets('外层接管后的反向只退外层、内层钉在边界；反向再滑向边界外层前进', (tester) async {
      await pumpShell(
        tester,
        order: const ['library', 'nowPlaying', 'favorites'],
        home: 'nowPlaying',
      );
      await pumpFrames(tester, frames: 60);
      final pageView = tester.widget<PageView>(
        find.descendant(
          of: find.byType(NowPlaying),
          matching: find.byType(PageView),
        ),
      );
      final controller = pageView.controller!;
      controller.jumpToPage(2);
      await pumpFrames(tester, frames: 3);
      expect(controller.page!.round(), 2);
      final maxPixels = controller.position.maxScrollExtent;
      expect(controller.position.pixels, closeTo(maxPixels, 0.5));

      double progress() => tester
          .widget<PlayerMorphFlight>(find.byType(PlayerMorphFlight))
          .animation
          .value;

      final gesture = await tester.startGesture(const Offset(380, 700));
      await gesture.moveBy(const Offset(-20, 0));
      await tester.pump();
      await gesture.moveBy(const Offset(-60, 0));
      await tester.pump();
      final p1 = progress();
      expect(p1, greaterThan(0));
      expect(controller.position.pixels, closeTo(maxPixels, 0.5));
      expect(controller.page!.round(), 2);

      await gesture.moveBy(const Offset(-40, 0));
      await tester.pump();
      final p2 = progress();
      expect(p2, greaterThan(p1));
      expect(controller.position.pixels, closeTo(maxPixels, 0.5));

      // 反向拉回：只收外层进度，内层页仍钉在边界。
      await gesture.moveBy(const Offset(30, 0));
      await tester.pump();
      final p3 = progress();
      expect(p3, lessThan(p2));
      expect(p3, greaterThan(0));
      expect(controller.position.pixels, closeTo(maxPixels, 0.5));
      expect(controller.page!.round(), 2);

      // 反向再次滑向边界：外层进度必须前进而不是倒退。
      await gesture.moveBy(const Offset(-20, 0));
      await tester.pump();
      final p4 = progress();
      expect(p4, greaterThan(p3));
      expect(controller.position.pixels, closeTo(maxPixels, 0.5));
      expect(controller.page!.round(), 2);

      // 继续反向拉回直到外层完全收回，剩余位移带动内层离开边界。
      final reverseDistance = p4 * 500 + 100;
      await gesture.moveBy(Offset(reverseDistance, 0));
      await tester.pump();
      expect(find.byType(FavoritesPage), findsNothing, reason: '外层已就地取消');
      expect(_selectedIndex(tester), 1);
      final innerPixels = controller.position.pixels;
      expect(innerPixels, lessThan(maxPixels - 30));
      expect(controller.page!.round(), 2);

      // 内层在内部时继续向外滑 / 松手不得误切外层。
      await gesture.moveBy(const Offset(-30, 0));
      await tester.pump();
      await gesture.up();
      await pumpFrames(tester, frames: 40);
      expect(_selectedIndex(tester), 1);
      expect(find.byType(NowPlaying), findsOneWidget);
      expect(find.byType(FavoritesPage), findsNothing);
    });

    testWidgets('普通播放器封面横滑不交接外层', (tester) async {
      await pumpShell(
        tester,
        order: const ['library', 'favorites', 'nowPlaying'],
        home: 'nowPlaying',
      );
      await pumpFrames(tester, frames: 60);
      expect(find.byType(NowPlaying), findsOneWidget);
      final beforeTab = tester
          .widget<PageView>(
            find.descendant(
              of: find.byType(NowPlaying),
              matching: find.byType(PageView),
            ),
          )
          .controller!
          .page!
          .round();
      // 播放器封面横滑是切歌手势，不是外层 tab 切换。
      await tester.drag(find.byType(Player), const Offset(-120, 0));
      await pumpFrames(tester, frames: 30);
      expect(_selectedIndex(tester), 2);
      expect(
        tester
            .widget<PageView>(
              find.descendant(
                of: find.byType(NowPlaying),
                matching: find.byType(PageView),
              ),
            )
            .controller!
            .page!
            .round(),
        beforeTab,
      );
    });
  });
}

String _jsonList(List<String> values) =>
    '[${values.map((value) => '"$value"').join(',')}]';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:molia/domain/models/playback.dart';
import 'package:molia/domain/models/track.dart';
import 'package:molia/l10n/app_localizations.dart';
import 'package:molia/providers/app_providers.dart';
import 'package:molia/providers/playback_provider.dart';
import 'package:molia/services/covers/custom_cover_store.dart';
import 'package:molia/widgets/player_cover_deck.dart';
import 'package:molia/widgets/player_cover_deck/cover_deck_hit_geometry.dart';
import 'package:molia/widgets/player_morph.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fakes.dart';
import '../support/provider_test_scope.dart';

/// 只替换索引查询与 revision 的封面存储：换图用例不碰真实文件 I/O。
class _RevisionCoverStore extends CustomCoverStore {
  final Map<String, String> customUrls = <String, String>{};

  @override
  String? get defaultCoverUrl => null;

  @override
  String? customCoverUrlForKey(String key) => customUrls[key];
}

Track _track(String id, {String? artwork}) => Track(
  id: TrackId('test', id),
  title: 'Track $id',
  artists: const [Artist(name: 'Deck Artist')],
  album: 'Deck Album',
  duration: const Duration(minutes: 3),
  artwork: artwork == null ? null : Artwork(uri: Uri.parse(artwork)),
  origin: TrackOrigin.builtin,
);

PlaybackSnapshot _snapshotFor(
  List<Track> queue,
  int index, {
  bool isPlaying = true,
}) {
  final current = queue[index];
  return PlaybackSnapshot(
    current: current,
    queue: queue,
    currentIndex: index,
    previous: index > 0 ? queue[index - 1] : null,
    previousOfPrevious: index > 1 ? queue[index - 2] : null,
    next: index + 1 < queue.length ? queue[index + 1] : null,
    upNext: queue.sublist(index + 1),
    upNextIndices: [for (var i = index + 1; i < queue.length; i++) i],
    isPlaying: isPlaying,
    duration: current.duration ?? Duration.zero,
  );
}

Widget _host({
  required PlaybackProvider playback,
  required CustomCoverStore covers,
  required Widget Function(Track? displayTrack) buildDeck,
  bool tickerEnabled = true,
  Size size = const Size(360, 420),
}) {
  final scope = ProviderTestScope();
  scope.put<PlaybackProvider>(playback);
  scope.put<CustomCoverStore>(covers);
  return scope.wrap(
    M3EMaterialApp(
      data: M3EThemeData.fromMaterial(ThemeData.light()),
      theme: ThemeData.light(),
      home: Scaffold(
        body: Center(
          child: TickerMode(
            enabled: tickerEnabled,
            child: SizedBox(
              width: size.width,
              height: size.height,
              child: Consumer(
                builder: (context, ref, _) =>
                    buildDeck(ref.watch(playbackProvider).snapshot.current),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// 让弹簧 / 淡换连续走若干帧（单帧大步长不会让 motor 完成落位）。
Future<void> _pumpFrames(
  WidgetTester tester, {
  int frames = 40,
  Duration interval = const Duration(milliseconds: 20),
}) async {
  const steps = 16;
  if (frames <= steps) {
    for (var i = 0; i < frames; i++) {
      await tester.pump(interval);
    }
    return;
  }
  final total = interval * frames;
  final step = total ~/ steps;
  for (var i = 0; i < steps; i++) {
    await tester.pump(step);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakePlaybackFacade backend;
  late PlaybackProvider playback;
  late List<Track> queue;
  final List<bool> swapped = [];

  setUp(() => SharedPreferences.setMockInitialValues({}));

  setUp(() {
    queue = [
      _track('previous'),
      _track('current', artwork: 'https://example.com/current.jpg'),
      _track('next'),
      _track('next-next'),
    ];
    backend = FakePlaybackFacade();
    backend.emit(_snapshotFor(queue, 1));
    playback = buildTestPlaybackProvider(facade: backend);
    swapped.clear();
  });

  tearDown(() => playback.dispose());

  Future<CustomCoverStore> pumpDeck(
    WidgetTester tester, {
    CustomCoverStore? covers,
    bool tickerEnabled = true,
    double artDimension = 280,
    double stackDimension = 360,
    double stackHeight = 360,
    Size size = const Size(360, 420),
    PlayerMorphController? morph,
  }) async {
    final store = covers ?? CustomCoverStore();
    await tester.pumpWidget(
      _host(
        playback: playback,
        covers: store,
        tickerEnabled: tickerEnabled,
        size: size,
        buildDeck: (displayTrack) => PlayerCoverDeck(
          displayTrack: displayTrack ?? queue[1],
          artDimension: artDimension,
          stackDimension: stackDimension,
          stackHeight: stackHeight,
          morph: morph,
          onTrackSwapped: swapped.add,
        ),
      ),
    );
    await tester.pump();
    return store;
  }

  Future<void> settleSkip(WidgetTester tester) async {
    await tester.pump();
    // 真实会话落盘 / 通知是真实异步，假时钟不驱动它。
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
  }

  testWidgets('初始三槽位按快照身份渲染', (tester) async {
    await pumpDeck(tester);

    expect(tester.takeException(), isNull);
    expect(
      find.byKey(PlayerCoverDeck.sideCoverCardKey(left: true, id: queue[0].id)),
      findsOneWidget,
    );
    expect(
      find.byKey(
        PlayerCoverDeck.sideCoverCardKey(left: false, id: queue[2].id),
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(PlayerCoverDeck.centerCoverTrackKey(queue[1].id)),
      findsOneWidget,
    );
  });

  testWidgets('拖动超过提交阈值请求切歌并在对账后联动父级', (tester) async {
    await pumpDeck(tester);

    await tester.drag(
      find.byKey(PlayerCoverDeck.swipeHostKey),
      const Offset(-200, 0),
    );
    await tester.pump();
    // 真实会话落盘 / 通知是真实异步，假时钟不驱动它。
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
    expect(backend.calls, contains('next'));

    // 对账：后端把当前曲目换成下一首，deck 落位并通知父级。
    backend.emit(_snapshotFor(queue, 2));
    await tester.pump();
    await _pumpFrames(tester);

    expect(swapped, isNotEmpty);
    expect(swapped.last, isFalse);
    expect(
      find.byKey(PlayerCoverDeck.centerCoverTrackKey(queue[2].id)),
      findsOneWidget,
    );
  });

  testWidgets('拖动未过阈值回弹且不请求切歌', (tester) async {
    await pumpDeck(tester);

    await tester.drag(
      find.byKey(PlayerCoverDeck.swipeHostKey),
      const Offset(-40, 0),
    );
    await tester.pump();
    await _pumpFrames(tester);

    expect(backend.calls, isNot(contains('next')));
    expect(swapped, isEmpty);
    expect(
      find.byKey(PlayerCoverDeck.centerCoverTrackKey(queue[1].id)),
      findsOneWidget,
    );
  });

  testWidgets('快速连续切歌与卸载不抛异常', (tester) async {
    await pumpDeck(tester);

    backend.emit(_snapshotFor(queue, 2));
    await tester.pump(const Duration(milliseconds: 16));
    backend.emit(_snapshotFor(queue, 3));
    await tester.pump(const Duration(milliseconds: 16));
    backend.emit(_snapshotFor(queue, 1));
    await tester.pump(const Duration(milliseconds: 16));

    // 高频通知节流器 / 弹簧仍在途：先让测试时钟走到定时器之后，再卸载。
    await _pumpFrames(tester, frames: 20);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 400));

    expect(tester.takeException(), isNull);
  });

  testWidgets('自定义封面 revision 变化后中心卡仍渲染', (tester) async {
    final covers = _RevisionCoverStore();
    await pumpDeck(tester, covers: covers);
    expect(
      find.byKey(PlayerCoverDeck.centerCoverTrackKey(queue[1].id)),
      findsOneWidget,
    );

    covers.customUrls[queue[1].id.uri] = 'https://example.com/custom-cover.jpg';
    covers.revision.value++;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(tester.takeException(), isNull);
    expect(
      find.byKey(PlayerCoverDeck.centerCoverTrackKey(queue[1].id)),
      findsOneWidget,
    );
  });

  testWidgets('TickerMode 关闭时直接落位且不崩溃', (tester) async {
    await pumpDeck(tester, tickerEnabled: false);

    expect(tester.takeException(), isNull);
    expect(
      find.byKey(PlayerCoverDeck.centerCoverTrackKey(queue[1].id)),
      findsOneWidget,
    );
  });

  group('cover deck hit geometry', () {
    test('命中区覆盖外侧空白并垂直居中', () {
      final zones = coverDeckHitZonesFor(
        hostSize: const Size(600, 400),
        artDimension: 200,
        stackHeight: 300,
        hasPrevious: true,
        hasNext: true,
      );
      expect(zones.left, const Rect.fromLTRB(0, 50, 200, 350));
      expect(zones.right, const Rect.fromLTRB(400, 50, 600, 350));
    });

    test('极小 deck 命中区至少 48 且覆盖两侧外露区域', () {
      final zones = coverDeckHitZonesFor(
        hostSize: const Size(222, 350),
        artDimension: 48,
        stackHeight: 72,
        hasPrevious: true,
        hasNext: true,
      );
      expect(zones.left, const Rect.fromLTRB(0, 139, 87, 211));
      expect(zones.right, const Rect.fromLTRB(135, 139, 222, 211));
      expect(zones.left!.width, greaterThanOrEqualTo(48));
      expect(zones.left!.height, greaterThanOrEqualTo(48));
      expect(zones.right!.width, greaterThanOrEqualTo(48));
      expect(zones.right!.height, greaterThanOrEqualTo(48));
    });

    test('窄宿主命中区向中心延伸满足最小宽度', () {
      // 222 宽 + art 148：中心封面左右边缘 37 / 185，自然外露仅 37 宽；
      // 命中区增到 48 并叠在视觉 deck 之下（中心封面由 Stack 上层优先）。
      final zones = coverDeckHitZonesFor(
        hostSize: const Size(222, 350),
        artDimension: 148,
        stackHeight: 157,
        hasPrevious: true,
        hasNext: true,
      );
      expect(zones.left, const Rect.fromLTRB(0, 96.5, 48, 253.5));
      expect(zones.right, const Rect.fromLTRB(174, 96.5, 222, 253.5));
      expect(zones.left!.right, greaterThan((222 - 148) / 2));
    });

    test('无邻位不生成对应命中区', () {
      final zones = coverDeckHitZonesFor(
        hostSize: const Size(360, 420),
        artDimension: 280,
        stackHeight: 360,
        hasPrevious: false,
        hasNext: true,
      );
      expect(zones.left, isNull);
      expect(zones.right, isNotNull);
    });

    test('宿主过窄时两侧对半收窄且垂直最小高度', () {
      final zones = coverDeckHitZonesFor(
        hostSize: const Size(80, 60),
        artDimension: 60,
        stackHeight: 20,
        hasPrevious: true,
        hasNext: true,
      );
      expect(zones.left, const Rect.fromLTRB(0, 6, 40, 54));
      expect(zones.right, const Rect.fromLTRB(40, 6, 80, 54));
    });
  });

  testWidgets('命中区外侧空白与露出条都可触发上一首 / 下一首', (tester) async {
    await pumpDeck(tester);

    expect(find.byKey(PlayerCoverDeck.leftHitZoneKey), findsOneWidget);
    expect(find.byKey(PlayerCoverDeck.rightHitZoneKey), findsOneWidget);
    final hostRect = tester.getRect(find.byKey(PlayerCoverDeck.swipeHostKey));
    final leftRect = tester.getRect(find.byKey(PlayerCoverDeck.leftHitZoneKey));
    final rightRect = tester.getRect(
      find.byKey(PlayerCoverDeck.rightHitZoneKey),
    );
    expect(leftRect.left, hostRect.left);
    expect(rightRect.right, hostRect.right);
    expect(leftRect.width, greaterThanOrEqualTo(48));
    expect(leftRect.height, greaterThanOrEqualTo(48));
    expect(rightRect.width, greaterThanOrEqualTo(48));
    expect(rightRect.height, greaterThanOrEqualTo(48));

    backend.calls.clear();
    // 左侧外侧空白。
    await tester.tapAt(Offset(hostRect.left + 8, hostRect.center.dy));
    await settleSkip(tester);
    expect(backend.calls, contains('previous'));
    expect(backend.calls, isNot(contains('next')));

    backend.calls.clear();
    // 左侧露出条（中心封面左缘外，x < 40）。
    await tester.tapAt(Offset(hostRect.left + 30, hostRect.center.dy));
    await settleSkip(tester);
    expect(backend.calls, contains('previous'));

    backend.calls.clear();
    // 右侧外侧空白。
    await tester.tapAt(Offset(hostRect.right - 8, hostRect.center.dy));
    await settleSkip(tester);
    expect(backend.calls, contains('next'));
    expect(backend.calls, isNot(contains('previous')));

    backend.calls.clear();
    // 右侧露出条（中心封面右缘外，x > 320）。
    await tester.tapAt(Offset(hostRect.right - 30, hostRect.center.dy));
    await settleSkip(tester);
    expect(backend.calls, contains('next'));
  });

  testWidgets('中心封面点击只播放 / 暂停，叠在中心下方的命中区不抢中心', (tester) async {
    await pumpDeck(tester);

    final hostRect = tester.getRect(find.byKey(PlayerCoverDeck.swipeHostKey));
    backend.calls.clear();
    await tester.tapAt(hostRect.center);
    await settleSkip(tester);
    expect(backend.calls, contains('pause'));
    expect(
      backend.calls.where((call) => call == 'previous' || call == 'next'),
      isEmpty,
    );

    // 命中区右缘（48）压在中心封面（左缘 40）下方 8dp：仍必须走中心点击。
    backend.calls.clear();
    await tester.tapAt(Offset(hostRect.left + 46, hostRect.center.dy));
    await settleSkip(tester);
    expect(backend.calls, contains('pause'));
    expect(
      backend.calls.where((call) => call == 'previous' || call == 'next'),
      isEmpty,
    );
  });

  testWidgets('222x350 极小 deck 命中区不小于 48 且外侧可点', (tester) async {
    await pumpDeck(
      tester,
      size: const Size(222, 350),
      artDimension: 48,
      stackDimension: 72,
      stackHeight: 72,
    );

    expect(tester.takeException(), isNull);
    final stackRect = tester.getRect(find.byKey(PlayerCoverDeck.stackKey));
    expect(stackRect.width, 72);
    expect(stackRect.height, 72);
    final leftRect = tester.getRect(find.byKey(PlayerCoverDeck.leftHitZoneKey));
    final rightRect = tester.getRect(
      find.byKey(PlayerCoverDeck.rightHitZoneKey),
    );
    expect(leftRect.width, greaterThanOrEqualTo(48));
    expect(leftRect.height, greaterThanOrEqualTo(48));
    expect(rightRect.width, greaterThanOrEqualTo(48));
    expect(rightRect.height, greaterThanOrEqualTo(48));

    final hostRect = tester.getRect(find.byKey(PlayerCoverDeck.swipeHostKey));
    backend.calls.clear();
    await tester.tapAt(Offset(hostRect.left + 8, hostRect.center.dy));
    await settleSkip(tester);
    expect(backend.calls, contains('previous'));

    backend.calls.clear();
    await tester.tapAt(Offset(hostRect.right - 8, hostRect.center.dy));
    await settleSkip(tester);
    expect(backend.calls, contains('next'));
  });

  testWidgets('无邻曲时不渲染命中区且侧边点击不响应', (tester) async {
    final only = _track('only');
    backend.emit(_snapshotFor([only], 0));
    await pumpDeck(tester);

    expect(find.byKey(PlayerCoverDeck.leftHitZoneKey), findsNothing);
    expect(find.byKey(PlayerCoverDeck.rightHitZoneKey), findsNothing);
    final hostRect = tester.getRect(find.byKey(PlayerCoverDeck.swipeHostKey));
    backend.calls.clear();
    await tester.tapAt(Offset(hostRect.left + 20, hostRect.center.dy));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(
      backend.calls.where((call) => call == 'previous' || call == 'next'),
      isEmpty,
    );
  });

  testWidgets('队列边界只渲染存在邻曲的那一侧命中区', (tester) async {
    backend.emit(_snapshotFor(queue, 0));
    await pumpDeck(tester);

    expect(find.byKey(PlayerCoverDeck.leftHitZoneKey), findsNothing);
    expect(find.byKey(PlayerCoverDeck.rightHitZoneKey), findsOneWidget);
  });

  testWidgets('飞行冻结时撤下命中区且不响应，恢复后重现', (tester) async {
    final morph = PlayerMorphController();
    addTearDown(morph.dispose);
    morph.setPageHeaderHidden(true);
    await pumpDeck(tester, morph: morph);

    expect(find.byKey(PlayerCoverDeck.leftHitZoneKey), findsNothing);
    expect(find.byKey(PlayerCoverDeck.rightHitZoneKey), findsNothing);
    final hostRect = tester.getRect(find.byKey(PlayerCoverDeck.swipeHostKey));
    backend.calls.clear();
    await tester.tapAt(hostRect.center);
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(backend.calls, isEmpty);

    morph.setPageHeaderHidden(false);
    await tester.pump();
    expect(find.byKey(PlayerCoverDeck.leftHitZoneKey), findsOneWidget);
    expect(find.byKey(PlayerCoverDeck.rightHitZoneKey), findsOneWidget);
  });

  testWidgets('从命中区横滑只提交一次切歌且不额外触发 tap', (tester) async {
    await pumpDeck(tester);

    backend.calls.clear();
    await tester.drag(
      find.byKey(PlayerCoverDeck.rightHitZoneKey),
      const Offset(-200, 0),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
    expect(backend.calls.where((call) => call == 'next').length, 1);
    expect(backend.calls.where((call) => call == 'previous').length, 0);

    // 对账落位收尾，避免提交兜底计时器留在测试末尾。
    backend.emit(_snapshotFor(queue, 2));
    await tester.pump();
    await _pumpFrames(tester);
    expect(swapped, isNotEmpty);
  });

  testWidgets('命中区按下 / 取消驱动侧邻按压缩放', (tester) async {
    await pumpDeck(tester);

    final sideKey = PlayerCoverDeck.sideCoverCardKey(
      left: false,
      id: queue[2].id,
    );
    double sideScale() {
      final scales = tester
          .widgetList<Transform>(
            find.ancestor(
              of: find.byKey(sideKey),
              matching: find.byType(Transform),
            ),
          )
          // 旋转 / 位移矩阵的 x 轴模长为 1；按压缩放的 x 轴模长 < 1。
          .map((transform) => transform.transform.entry(0, 0).abs());
      return scales.reduce((a, b) => a < b ? a : b);
    }

    expect(sideScale(), closeTo(1.0, 0.01));
    final hostRect = tester.getRect(find.byKey(PlayerCoverDeck.swipeHostKey));
    backend.calls.clear();
    final gesture = await tester.startGesture(
      Offset(hostRect.right - 8, hostRect.center.dy),
    );
    await tester.pump();
    await _pumpFrames(
      tester,
      frames: 12,
      interval: const Duration(milliseconds: 16),
    );
    expect(sideScale(), lessThan(0.99));
    expect(backend.calls.where((call) => call == 'next'), isEmpty);

    await gesture.cancel();
    await _pumpFrames(tester, frames: 50);
    expect(sideScale(), closeTo(1.0, 0.01));
    expect(backend.calls.where((call) => call == 'next'), isEmpty);

    // 按住期间逐帧重建后抬手仍只触发一次 tap（识别器不被重建打断）。
    backend.calls.clear();
    final pressGesture = await tester.startGesture(
      Offset(hostRect.right - 8, hostRect.center.dy),
    );
    await tester.pump();
    await _pumpFrames(
      tester,
      frames: 8,
      interval: const Duration(milliseconds: 16),
    );
    expect(sideScale(), lessThan(0.99));
    await pressGesture.up();
    await settleSkip(tester);
    expect(backend.calls.where((call) => call == 'next').length, 1);
  });

  testWidgets('侧邻语义与手型光标只在命中区挂一份', (tester) async {
    final semantics = tester.ensureSemantics();
    final l10n = lookupAppLocalizations(const Locale('zh'));
    try {
      await pumpDeck(tester);
      expect(find.bySemanticsLabel(l10n.previousTrackTooltip), findsOneWidget);
      expect(find.bySemanticsLabel(l10n.nextTrackTooltip), findsOneWidget);
      for (final key in [
        PlayerCoverDeck.leftHitZoneKey,
        PlayerCoverDeck.rightHitZoneKey,
      ]) {
        final cursors = tester.widgetList<MouseRegion>(
          find.descendant(
            of: find.byKey(key),
            matching: find.byType(MouseRegion),
          ),
        );
        expect(
          cursors.where((region) => region.cursor == SystemMouseCursors.click),
          isNotEmpty,
        );
      }
      for (final key in [
        PlayerCoverDeck.sideCoverCardKey(left: true, id: queue[0].id),
        PlayerCoverDeck.sideCoverCardKey(left: false, id: queue[2].id),
      ]) {
        final cursors = tester.widgetList<MouseRegion>(
          find.ancestor(
            of: find.byKey(key),
            matching: find.byType(MouseRegion),
          ),
        );
        expect(
          cursors.where((region) => region.cursor == SystemMouseCursors.click),
          isEmpty,
          reason: '视觉侧卡不再重复挂点击光标',
        );
      }
    } finally {
      semantics.dispose();
    }
  });
}

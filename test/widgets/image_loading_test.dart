import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molia/widgets/image_load_scheduler.dart';
import 'package:molia/widgets/scheduled_image.dart';

class _FakeScrollPosition extends ChangeNotifier implements ScrollPosition {
  _FakeScrollPosition({bool scrolling = true})
    : isScrollingNotifier = ValueNotifier<bool>(scrolling);

  double _pixels = 0;
  @override
  final ValueNotifier<bool> isScrollingNotifier;

  @override
  double get pixels => _pixels;

  @override
  bool get hasPixels => true;

  void advanceTo(double value) {
    _pixels = value;
    notifyListeners();
  }

  void stopScrolling() => isScrollingNotifier.value = false;

  @override
  void dispose() {
    isScrollingNotifier.dispose();
    super.dispose();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _DisposableProbe extends StatefulWidget {
  const _DisposableProbe({super.key, required this.onReady});

  final void Function(DisposableBuildContext<_DisposableProbeState>) onReady;

  @override
  State<_DisposableProbe> createState() => _DisposableProbeState();
}

class _DisposableProbeState extends State<_DisposableProbe> {
  late final DisposableBuildContext<_DisposableProbeState> disposable =
      DisposableBuildContext(this);

  @override
  void initState() {
    super.initState();
    widget.onReady(disposable);
  }

  @override
  void dispose() {
    disposable.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

class _ManualImageProvider extends ImageProvider<_ManualImageProvider> {
  _ManualImageProvider(this.id);

  final String id;
  int starts = 0;
  final Completer<ImageInfo> _completer = Completer<ImageInfo>();

  void complete(ui.Image image) {
    if (_completer.isCompleted) return;
    _completer.complete(ImageInfo(image: image.clone()));
  }

  @override
  Future<_ManualImageProvider> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<_ManualImageProvider>(this);

  @override
  ImageStreamCompleter loadImage(
    _ManualImageProvider key,
    ImageDecoderCallback decode,
  ) {
    starts++;
    return OneFrameImageStreamCompleter(_completer.future);
  }

  @override
  bool operator ==(Object other) =>
      other is _ManualImageProvider && other.id == id;

  @override
  int get hashCode => id.hashCode;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });
  tearDown(() {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  testWidgets('快速滚动期间推迟新图片加载，滚动停止后恢复', (tester) async {
    var now = 0;
    final scheduler = ImageLoadScheduler(
      scrollConcurrency: 1,
      idleConcurrency: 1,
      deferVelocity: 1200,
      nowMicros: () => now,
    );
    final position = _FakeScrollPosition();
    addTearDown(position.dispose);
    scheduler.registerPosition(position);

    late DisposableBuildContext<_DisposableProbeState> context;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: _DisposableProbe(onReady: (value) => context = value),
      ),
    );

    // 16ms 内移动 800px ≈ 50,000 px/s，超过阈值。
    now += 16000;
    position.advanceTo(800);

    var started = 0;
    void Function()? release;
    scheduler.scheduleLoad(
      context: context,
      position: position,
      start: (value) {
        started++;
        release = value;
      },
    );
    expect(started, 0, reason: '快速滚动时不能启动新的解码');

    now += 16000;
    position.advanceTo(1600);
    await tester.pump(const Duration(milliseconds: 16));
    expect(started, 0, reason: '滚动仍在高速进行，应继续逐帧等待');

    position.stopScrolling();
    await tester.pump(const Duration(milliseconds: 16));
    expect(started, 1, reason: '滚动停止后应恢复加载');
    release!();
    scheduler.unregisterPosition(position);
  });

  testWidgets('并发槽位受限，排队中已卸载的请求直接跳过', (tester) async {
    final scheduler = ImageLoadScheduler(
      scrollConcurrency: 1,
      idleConcurrency: 1,
    );
    late DisposableBuildContext<_DisposableProbeState> first;
    late DisposableBuildContext<_DisposableProbeState> second;
    late DisposableBuildContext<_DisposableProbeState> third;
    final firstKey = GlobalKey();
    final secondKey = GlobalKey();

    Widget host({required bool includeSecond}) => Directionality(
      textDirection: TextDirection.ltr,
      child: Row(
        children: [
          _DisposableProbe(key: firstKey, onReady: (value) => first = value),
          if (includeSecond)
            _DisposableProbe(
              key: secondKey,
              onReady: (value) => second = value,
            ),
          _DisposableProbe(onReady: (value) => third = value),
        ],
      ),
    );

    await tester.pumpWidget(host(includeSecond: true));
    var started = 0;
    final releases = <void Function()>[];
    for (final context in [first, second, third]) {
      scheduler.scheduleLoad(
        context: context,
        position: null,
        start: (release) {
          started++;
          releases.add(release);
        },
      );
    }
    expect(started, 1, reason: '同一时刻只允许上限内个新图片加载');

    // 第二个请求还在排队时卸载它的宿主。
    await tester.pumpWidget(host(includeSecond: false));
    expect(second.context, isNull);

    releases.first();
    expect(started, 2, reason: '已卸载的中间请求被跳过，直接启动第三个');
    expect(releases.length, 2);
    releases.last();
  });

  testWidgets('首屏空闲放宽并发；滚动中收紧；滚动过的列表停稳后仍按滚动并发收尾', (tester) async {
    final scheduler = ImageLoadScheduler(
      scrollConcurrency: 1,
      idleConcurrency: 2,
    );
    late DisposableBuildContext<_DisposableProbeState> context;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: _DisposableProbe(onReady: (value) => context = value),
      ),
    );

    // 首屏 / 空闲：允许空闲并发（2），不把打开列表变慢。
    final idlePosition = _FakeScrollPosition(scrolling: false);
    addTearDown(idlePosition.dispose);
    scheduler.registerPosition(idlePosition);
    var started = 0;
    final releases = <void Function()>[];
    for (var i = 0; i < 3; i++) {
      scheduler.scheduleLoad(
        context: context,
        position: idlePosition,
        start: (release) {
          started++;
          releases.add(release);
        },
      );
    }
    expect(started, 2, reason: '空闲时按 idleConcurrency 放行');
    releases.removeAt(0)();
    expect(started, 3, reason: '释放槽位后继续完成排队任务');
    while (releases.isNotEmpty) {
      releases.removeAt(0)();
    }
    scheduler.unregisterPosition(idlePosition);

    // 滚动中：并发出槽收紧到 scrollConcurrency（1）；停稳后也只按滚动并发收尾。
    final scrollingPosition = _FakeScrollPosition();
    addTearDown(scrollingPosition.dispose);
    scheduler.registerPosition(scrollingPosition);
    started = 0;
    releases.clear();
    for (var i = 0; i < 2; i++) {
      scheduler.scheduleLoad(
        context: context,
        position: scrollingPosition,
        start: (release) {
          started++;
          releases.add(release);
        },
      );
    }
    expect(started, 1, reason: '滚动中按 scrollConcurrency 收紧并发');
    scrollingPosition.stopScrolling();
    expect(started, 1, reason: '滚动过的列表停稳后不一次放出整屏解码');
    releases.removeAt(0)();
    expect(started, 2, reason: '排队任务在槽位释放后按滚动并发继续收尾');
    while (releases.isNotEmpty) {
      releases.removeAt(0)();
    }
    scheduler.unregisterPosition(scrollingPosition);

    // 打开另一个未滚动过的新列表：仍按空闲并发，不受旧列表状态拖累。
    final nextPage = _FakeScrollPosition(scrolling: false);
    addTearDown(nextPage.dispose);
    scheduler.registerPosition(nextPage);
    started = 0;
    releases.clear();
    for (var i = 0; i < 3; i++) {
      scheduler.scheduleLoad(
        context: context,
        position: nextPage,
        start: (release) {
          started++;
          releases.add(release);
        },
      );
    }
    expect(started, 2, reason: '新页面未滚动过仍按空闲并发');
    while (releases.isNotEmpty) {
      releases.removeAt(0)();
    }
    scheduler.unregisterPosition(nextPage);
  });

  testWidgets('ScheduledImage 在滚动列表内走调度器并保留占位', (tester) async {
    late ui.Image image;
    await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawRect(
        const Rect.fromLTWH(0, 0, 1, 1),
        Paint()..color = const Color(0xFF000000),
      );
      final picture = recorder.endRecording();
      image = await picture.toImage(1, 1);
      picture.dispose();
    });
    addTearDown(image.dispose);

    final scheduler = ImageLoadScheduler(
      scrollConcurrency: 1,
      idleConcurrency: 1,
    );
    final providers = [
      for (var i = 0; i < 3; i++) _ManualImageProvider('image-$i'),
    ];
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: SizedBox(
          width: 200,
          height: 200,
          child: SingleChildScrollView(
            child: Column(
              children: [
                for (var i = 0; i < providers.length; i++)
                  SizedBox(
                    height: 40,
                    child: ScheduledImage(
                      provider: providers[i],
                      scheduler: scheduler,
                      placeholder: Text('placeholder-$i'),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );

    expect(providers[0].starts, 1);
    expect(providers[1].starts, 0);
    expect(providers[2].starts, 0);
    expect(find.text('placeholder-0'), findsOneWidget);

    providers[0].complete(image);
    await tester.pump();
    await tester.pump();
    expect(providers[1].starts, 1, reason: '首张出帧释放槽位后启动下一张');
    expect(providers[2].starts, 0);

    providers[1].complete(image);
    await tester.pump();
    await tester.pump();
    expect(providers[2].starts, 1);
  });
}

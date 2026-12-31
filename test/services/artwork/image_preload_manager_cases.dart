import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molia/services/app_presence.dart';
import 'package:molia/services/artwork/image_preload_manager.dart';

/// 可手动完成/挂起的图片 provider：验证预取代次丢弃与在途完成。
class _ManualImageProvider extends ImageProvider<_ManualImageProvider> {
  _ManualImageProvider(this.id);

  final String id;
  final Completer<ImageInfo> _completer = Completer<ImageInfo>();

  void complete(ui.Image image) {
    if (_completer.isCompleted) return;
    _completer.complete(ImageInfo(image: image.clone()));
  }

  void completeError(Object error) {
    if (_completer.isCompleted) return;
    _completer.completeError(error);
  }

  @override
  Future<_ManualImageProvider> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<_ManualImageProvider>(this);

  @override
  ImageStreamCompleter loadImage(
    _ManualImageProvider key,
    ImageDecoderCallback decode,
  ) => OneFrameImageStreamCompleter(_completer.future);

  @override
  bool operator ==(Object other) =>
      other is _ManualImageProvider && other.id == id;

  @override
  int get hashCode => id.hashCode;
}

Future<ui.Image> _testImage(WidgetTester tester) async {
  final image = await tester.runAsync(() async {
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawRect(
      const Rect.fromLTWH(0, 0, 1, 1),
      Paint()..color = const Color(0xFF000000),
    );
    final picture = recorder.endRecording();
    final image = await picture.toImage(1, 1);
    picture.dispose();
    return image;
  });
  return image!;
}

Future<BuildContext> _pumpHost(WidgetTester tester) async {
  final key = GlobalKey();
  await tester.pumpWidget(
    Directionality(
      textDirection: TextDirection.ltr,
      child: SizedBox(key: key),
    ),
  );
  return key.currentContext!;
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

  testWidgets('快速连续预取：旧代次未开始任务被丢弃，新当前曲目优先', (tester) async {
    final presence = AppPresence();
    final image = await _testImage(tester);
    addTearDown(image.dispose);

    final providers = <String, _ManualImageProvider>{};
    final launched = <String>[];
    final manager = ImagePreloadManager.test(
      presence: presence,
      imageProviderFor: (url) async {
        launched.add(url);
        return providers[url] = _ManualImageProvider(url);
      },
    );

    final context = await _pumpHost(tester);

    // 第一次预取：3 个并发槽被 a/b/c 占满，d/e 仍在队列（尚未开始）。
    await manager.preloadPlaybackImages(
      context: context,
      currentAlbumArt: 'https://img.example/a.jpg',
      nextAlbumArt: 'https://img.example/b.jpg',
      previousAlbumArt: 'https://img.example/c.jpg',
      previousOfPreviousAlbumArt: 'https://img.example/d.jpg',
      queueAlbumArts: ['https://img.example/e.jpg'],
    );
    await tester.pump();
    expect(launched, [
      'https://img.example/a.jpg',
      'https://img.example/b.jpg',
      'https://img.example/c.jpg',
    ]);

    // 第二次预取：旧队列 d/e 被丢弃；新当前 g 必须最先开始，旧在途继续。
    await manager.preloadPlaybackImages(
      context: context,
      currentAlbumArt: 'https://img.example/g.jpg',
      nextAlbumArt: 'https://img.example/h.jpg',
      previousAlbumArt: 'https://img.example/i.jpg',
      previousOfPreviousAlbumArt: 'https://img.example/j.jpg',
    );
    await tester.pump();
    expect(launched, hasLength(3), reason: '槽位仍被旧在途占满');

    providers['https://img.example/a.jpg']!.complete(image);
    await tester.pump();
    expect(launched[3], 'https://img.example/g.jpg', reason: '新当前曲目优先');

    providers['https://img.example/b.jpg']!.complete(image);
    await tester.pump();
    expect(launched[4], 'https://img.example/h.jpg');

    providers['https://img.example/c.jpg']!.complete(image);
    await tester.pump();
    expect(launched[5], 'https://img.example/i.jpg');

    // 收尾剩余任务：j 才开始，d/e 永不启动。
    providers['https://img.example/g.jpg']!.complete(image);
    await tester.pump();
    expect(launched[6], 'https://img.example/j.jpg');
    for (final url in launched) {
      providers[url]?.complete(image);
    }
    await tester.pump();
    await tester.pump();

    expect(launched, hasLength(7));
    expect(launched, isNot(contains('https://img.example/d.jpg')));
    expect(launched, isNot(contains('https://img.example/e.jpg')));
    expect(
      launched.toSet(),
      hasLength(launched.length),
      reason: '同一 URL 在途 / 已缓存时不得重复启动',
    );
  });

  testWidgets('新代次当前曲目与旧在途同键：复用旧任务，不重复启动', (tester) async {
    final presence = AppPresence();
    final image = await _testImage(tester);
    addTearDown(image.dispose);
    final providers = <String, _ManualImageProvider>{};
    final launched = <String>[];
    final manager = ImagePreloadManager.test(
      presence: presence,
      imageProviderFor: (url) async {
        launched.add(url);
        return providers[url] = _ManualImageProvider(url);
      },
    );

    final context = await _pumpHost(tester);

    await manager.preloadPlaybackImages(
      context: context,
      currentAlbumArt: 'https://img.example/a.jpg',
    );
    await tester.pump();
    expect(launched, ['https://img.example/a.jpg']);

    // 旧在途 a 升为新一代当前曲目：命中 loading 去重，不再次请求。
    await manager.preloadPlaybackImages(
      context: context,
      currentAlbumArt: 'https://img.example/a.jpg',
      nextAlbumArt: 'https://img.example/b.jpg',
    );
    await tester.pump();
    expect(
      launched.where((url) => url == 'https://img.example/a.jpg'),
      hasLength(1),
      reason: '同键在途不重复启动',
    );
    expect(launched, contains('https://img.example/b.jpg'));

    providers['https://img.example/a.jpg']!.complete(image);
    providers['https://img.example/b.jpg']!.complete(image);
    await tester.pump();
    await tester.pump();
    providers['https://img.example/b.jpg']!.complete(image);
    await tester.pump();

    // 再次预取同一组：均已缓存，不再请求。
    await manager.preloadPlaybackImages(
      context: context,
      currentAlbumArt: 'https://img.example/a.jpg',
      nextAlbumArt: 'https://img.example/b.jpg',
    );
    await tester.pump();
    expect(launched, hasLength(2));
  });

  testWidgets('预取失败不记入缓存，下次预取会重试', (tester) async {
    final presence = AppPresence();
    final providers = <String, _ManualImageProvider>{};
    final launched = <String>[];
    final manager = ImagePreloadManager.test(
      presence: presence,
      imageProviderFor: (url) async {
        launched.add(url);
        return providers[url] = _ManualImageProvider(url);
      },
    );
    final context = await _pumpHost(tester);

    await manager.preloadPlaybackImages(
      context: context,
      currentAlbumArt: 'https://img.example/bad.jpg',
    );
    await tester.pump();
    expect(launched, ['https://img.example/bad.jpg']);

    providers['https://img.example/bad.jpg']!.completeError(
      StateError('network failed'),
    );
    await tester.pump();
    await tester.pump();

    await manager.preloadPlaybackImages(
      context: context,
      currentAlbumArt: 'https://img.example/bad.jpg',
    );
    await tester.pump();
    expect(launched, [
      'https://img.example/bad.jpg',
      'https://img.example/bad.jpg',
    ], reason: '失败结果不进入已缓存集合，应重新预取');
  });

  testWidgets('后台期门控：不排新任务、清空队列，在途完成不落缓存', (tester) async {
    final presence = AppPresence();
    final image = await _testImage(tester);
    addTearDown(image.dispose);
    final providers = <String, _ManualImageProvider>{};
    final launched = <String>[];
    final manager = ImagePreloadManager.test(
      presence: presence,
      imageProviderFor: (url) async {
        launched.add(url);
        return providers[url] = _ManualImageProvider(url);
      },
    );

    final context = await _pumpHost(tester);

    presence.markTrayHidden();
    await manager.preloadPlaybackImages(
      context: context,
      currentAlbumArt: 'https://img.example/hidden.jpg',
    );
    await tester.pump();
    expect(launched, isEmpty, reason: '后台期不排预取');

    presence.markVisible();
    await manager.preloadPlaybackImages(
      context: context,
      currentAlbumArt: 'https://img.example/a.jpg',
    );
    await tester.pump();
    expect(launched, ['https://img.example/a.jpg']);

    // 预取途中进入后台：解码完成后立即 evict，不写入 LRU。
    presence.markMinimized();
    providers['https://img.example/a.jpg']!.complete(image);
    await tester.pump();

    presence.markVisible();
    await manager.preloadPlaybackImages(
      context: context,
      currentAlbumArt: 'https://img.example/a.jpg',
    );
    await tester.pump();
    expect(launched, [
      'https://img.example/a.jpg',
      'https://img.example/a.jpg',
    ], reason: '后台完成的预取未缓存，恢复后重新取一次');
  });
}

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:molia/domain/ports/music_source.dart' show PlayableStream;
import 'package:molia/playback/audio_predownload.dart';
import 'package:molia/playback/audio_predownloader.dart';
import 'package:molia/playback/playing_track_cache_writer.dart';
import 'package:molia/services/cache_service.dart';
import 'package:molia/services/cache_storage_io.dart';
import 'package:molia/sources/source_track.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 记录调用的假预下载器：任务永不完成，取消时记录序号。
class _RecordingPredownloader implements AudioPredownloader {
  _RecordingPredownloader({this.skip = false});

  /// true = 模拟「跳过」（已缓存 / 省流 / 非法直链）：不产生任务。
  final bool skip;

  final List<(SourceTrack track, PlayableStream stream, String? quality)>
  calls = [];
  final List<int> cancelled = [];
  int _nextId = 0;

  @override
  Future<AudioPredownloadTask?> predownload({
    required SourceTrack track,
    required PlayableStream stream,
    String? quality,
  }) async {
    calls.add((track, stream, quality));
    if (skip) return null;
    final id = _nextId++;
    return AudioPredownloadTask(
      done: Completer<void>().future,
      onCancel: () => cancelled.add(id),
    );
  }
}

class _GatedPredownloader implements AudioPredownloader {
  _GatedPredownloader({required this.onCall, required this.onCreate});

  final Future<void> Function() onCall;
  final AudioPredownloadTask Function() onCreate;

  @override
  Future<AudioPredownloadTask?> predownload({
    required SourceTrack track,
    required PlayableStream stream,
    String? quality,
  }) async {
    await onCall();
    return onCreate();
  }
}

SourceTrack _track(String id) => SourceTrack(
  sourceKey: 'kw',
  origin: 'builtin',
  title: 'Song $id',
  artist: 'Artist',
  album: 'Album',
  raw: {'songmid': id},
);

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('起播写入：直链 / 音质原样交给预下载器', () async {
    final predownloader = _RecordingPredownloader();
    final writer = PlayingTrackCacheWriter(predownloader: predownloader);

    await writer.start(
      _track('1'),
      stream: PlayableStream(Uri.parse('https://cdn.example/1.mp3')),
      quality: '320k',
    );

    expect(predownloader.calls, hasLength(1));
    expect(
      predownloader.calls.single.$2.uri.toString(),
      'https://cdn.example/1.mp3',
    );
    expect(predownloader.calls.single.$3, '320k');
    expect(predownloader.cancelled, isEmpty);
  });

  test('取链 headers 原样交给预下载器', () async {
    final predownloader = _RecordingPredownloader();
    final writer = PlayingTrackCacheWriter(predownloader: predownloader);

    await writer.start(
      _track('1'),
      stream: PlayableStream(
        Uri.parse('https://cdn.example/1.m4a'),
        headers: {'Referer': 'https://www.bilibili.com/'},
      ),
    );

    expect(predownloader.calls.single.$2.headers, {
      'Referer': 'https://www.bilibili.com/',
    });
  });

  test('切歌：新写入启动前先取消上一首未完成的任务', () async {
    final predownloader = _RecordingPredownloader();
    final writer = PlayingTrackCacheWriter(predownloader: predownloader);

    await writer.start(
      _track('1'),
      stream: PlayableStream(Uri.parse('https://cdn.example/1.mp3')),
    );
    await writer.start(
      _track('2'),
      stream: PlayableStream(Uri.parse('https://cdn.example/2.mp3')),
    );

    expect(predownloader.calls, hasLength(2));
    expect(predownloader.cancelled, [0]);
  });

  test('停止 / 销毁：cancel 取消进行中的写入', () async {
    final predownloader = _RecordingPredownloader();
    final writer = PlayingTrackCacheWriter(predownloader: predownloader);

    await writer.start(
      _track('1'),
      stream: PlayableStream(Uri.parse('https://cdn.example/1.mp3')),
    );
    writer.cancel();

    expect(predownloader.cancelled, [0]);
    // 重复取消幂等（stop 与 dispose 都调）。
    writer.cancel();
    expect(predownloader.cancelled, [0]);
  });

  test('预下载器跳过（已缓存 / 省流）：无任务可取消', () async {
    final predownloader = _RecordingPredownloader(skip: true);
    final writer = PlayingTrackCacheWriter(predownloader: predownloader);

    await writer.start(
      _track('1'),
      stream: PlayableStream(Uri.parse('https://cdn.example/1.mp3')),
    );
    writer.cancel();

    expect(predownloader.calls, hasLength(1));
    expect(predownloader.cancelled, isEmpty);
  });

  test('预下载器 await 期间切歌：过期启动返回的任务被取消且不覆盖当前任务', () async {
    final gates = <Completer<void>>[];
    final cancelled = <int>[];
    var nextId = 0;
    final predownloader = _GatedPredownloader(
      onCall: () {
        final gate = Completer<void>();
        gates.add(gate);
        return gate.future;
      },
      onCreate: () {
        final id = nextId++;
        return AudioPredownloadTask(
          done: Completer<void>().future,
          onCancel: () => cancelled.add(id),
        );
      },
    );
    final writer = PlayingTrackCacheWriter(predownloader: predownloader);

    final first = writer.start(
      _track('1'),
      stream: PlayableStream(Uri.parse('https://cdn.example/1.mp3')),
    );
    // 第一首仍卡在 predownload 的 await 里时切到第二首。
    final second = writer.start(
      _track('2'),
      stream: PlayableStream(Uri.parse('https://cdn.example/2.mp3')),
    );
    await pumpEventQueue();
    expect(gates, hasLength(2));

    gates[0].complete();
    await first;
    expect(cancelled, [0]);

    gates[1].complete();
    await second;
    expect(cancelled, [0]);

    // 当前任务仍是第二首，cancel 取消的应该是它。
    writer.cancel();
    expect(cancelled, [0, 1]);
  });

  test('未注入预下载器：start / cancel 都不抛', () async {
    final writer = PlayingTrackCacheWriter();
    await writer.start(
      _track('1'),
      stream: PlayableStream(Uri.parse('https://cdn.example/1.mp3')),
    );
    writer.cancel();
  });

  test('写入任务持有租约保护半成品，取消完成并释放后清扫可删', () async {
    final dir = await Directory.systemTemp.createTemp('molia_writer_lease');
    addTearDown(() => dir.delete(recursive: true));
    final cache = CacheService(
      storage: IoCacheStorage(audioDirOverride: dir.path),
      audioProtectAge: Duration.zero,
    );
    final targetPaths = <String>[];
    final done = Completer<void>();
    final predownloader = CacheAudioPredownloader(
      cacheService: cache,
      platformSupported: () => true,
      starter: ({required uri, required targetPath, headers}) {
        targetPaths.add(targetPath);
        File('$targetPath$audioCachePredownloadSuffix')
            .writeAsBytesSync(const [1]);
        return AudioPredownloadTask(
          done: done.future,
          onCancel: () {
            if (!done.isCompleted) done.complete();
          },
        );
      },
    );
    final writer = PlayingTrackCacheWriter(predownloader: predownloader);

    await writer.start(
      _track('1'),
      stream: PlayableStream(Uri.parse('https://cdn.example/1.mp3')),
      quality: '320k',
    );
    expect(targetPaths, hasLength(1));
    final targetPath = targetPaths.single;
    final part = File('$targetPath$audioCachePredownloadSuffix');
    expect(cache.cacheLeases.isProtected(targetPath), isTrue);
    expect(part.existsSync(), isTrue);

    final blocked = await cache.clear(CachePartition.audio);
    expect(blocked.deleted.count, 0);
    expect(blocked.skipped, 1);
    expect(blocked.protectedSkipped, 1);
    expect(part.existsSync(), isTrue);

    writer.cancel();
    await pumpEventQueue();
    expect(cache.cacheLeases.isProtected(targetPath), isFalse);
    final cleaned = await cache.cleanupAudioPartialsResult();
    expect(cleaned.deleted.count, 1);
    expect(part.existsSync(), isFalse);
  });
}

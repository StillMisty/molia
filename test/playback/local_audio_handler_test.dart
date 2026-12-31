import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_media_session/flutter_media_session.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molia/app/bootstrap/library_stack.dart';
import 'package:molia/domain/models/track.dart';
import 'package:molia/l10n/app_localizations.dart';
import 'package:molia/domain/models/play_mode.dart';
import 'package:molia/playback/local_audio_handler.dart';
import 'package:molia/playback/media_session_copy.dart';
import 'package:molia/playback/playback_commands.dart';
import 'package:molia/providers/library_provider.dart';
import 'package:molia/services/cast/car_browse_tree.dart';
import 'package:molia/services/cast/car_media_library.dart';
import 'package:molia/services/covers/cover_resolution.dart';
import 'package:molia/services/lyrics_display/media_lyric_composer.dart';
import 'package:molia/sources/source_track.dart';

import '../support/fake_cover_index.dart';
import '../support/fake_library_repository.dart';
import '../support/fake_media_session_backend.dart';
import '../support/fake_media_session_read_model.dart';
import '../support/fakes.dart';
import '../support/settings_test_support.dart';

/// 测试用文案来源：默认中文；语言切换用例直接改 [_copy].value。
late ValueNotifier<MediaSessionCopy> _copy;

MediaSessionCopy _copyFor(Locale locale) =>
    MediaSessionCopy.of(lookupAppLocalizations(locale));

SourceTrack _track({String? coverUrl}) => SourceTrack(
  sourceKey: 'wy',
  origin: 'builtin',
  title: '晴天',
  artist: '周杰伦',
  album: '叶惠美',
  coverUrl: coverUrl,
  duration: const Duration(seconds: 269),
  raw: const {'songmid': 186016},
);

/// 记录型命令面：handler 只该把系统动作翻译成这些命令。
///
/// 不直接改读取面，测试因此能同时断言「命令被调用」与「handler 没有绕过
/// 命令面改播放状态」；通知映射由测试显式 `emit*` 推进读取面。
class _FakeCommands implements PlaybackCommandPort {
  final List<String> calls = [];

  /// 命令返回的结果（handler 不消费，测试可用来模拟恢复态）。
  PlaybackCommandOutcome outcome = PlaybackCommandOutcome.trackOnly;

  /// seek 完成闸门：验证 handler 等命令（及命令里的提交）返回才返回。
  Completer<void>? seekGate;

  @override
  Future<PlaybackCommandOutcome> play() async {
    calls.add('play');
    return outcome;
  }

  @override
  Future<PlaybackCommandOutcome> pause() async {
    calls.add('pause');
    return outcome;
  }

  @override
  Future<PlaybackCommandOutcome> togglePlayPause() async {
    calls.add('togglePlayPause');
    return outcome;
  }

  @override
  Future<PlaybackCommandOutcome> skipToNext() async {
    calls.add('skipToNext');
    return outcome;
  }

  @override
  Future<PlaybackCommandOutcome> skipToPrevious() async {
    calls.add('skipToPrevious');
    return outcome;
  }

  @override
  Future<PlaybackCommandOutcome> playQueueIndex(int index) async {
    calls.add('playQueueIndex:$index');
    return outcome;
  }

  @override
  Future<PlaybackCommandOutcome> moveQueueIndex(int from, int to) async {
    calls.add('moveQueueIndex:$from:$to');
    return outcome;
  }

  @override
  Future<PlaybackCommandOutcome> removeQueueIndex(int index) async {
    calls.add('removeQueueIndex:$index');
    return outcome;
  }

  @override
  Future<PlaybackCommandOutcome> setCurrentQuality(String quality) async {
    calls.add('setCurrentQuality:$quality');
    return outcome;
  }

  @override
  Future<PlaybackCommandOutcome> reloadCurrentStream() async {
    calls.add('reloadCurrentStream');
    return outcome;
  }

  @override
  Future<PlaybackCommandOutcome> replaceQueueTrack(
    String trackUri,
    Track newTrack,
  ) async {
    calls.add('replaceQueueTrack:$trackUri');
    return outcome;
  }

  @override
  Future<PlaybackCommandOutcome> seekToPosition(Duration position) async {
    calls.add('seek:${position.inMilliseconds}');
    final gate = seekGate;
    if (gate != null) await gate.future;
    return outcome;
  }

  @override
  Future<PlaybackCommandOutcome> setPlayMode(PlayMode mode) async {
    calls.add('setPlayMode:${mode.name}');
    return outcome;
  }

  @override
  Future<PlaybackCommandOutcome> togglePlayMode() async {
    calls.add('togglePlayMode');
    return outcome;
  }

  @override
  Future<PlaybackCommandOutcome> stop() async {
    calls.add('stop');
    return outcome;
  }
}

/// 创建 handler 并注入记录型后端；默认封面解析返回 null（不触网）。
Future<(LocalAudioHandler, FakeMediaSessionBackend)> _handler(
  FakeMediaSessionReadModel readModel, {
  PlaybackCommandPort? commands,
  bool Function()? artworkBlocked,
  CoverResolver? coverResolver,
  Future<String?> Function(String url)? artworkUriResolver,
  bool? periodicPositionStateUpdates,
  FakeMediaSessionBackend? backend,
}) async {
  backend ??= FakeMediaSessionBackend();
  final handler = LocalAudioHandler(
    readModel,
    commands: commands ?? _FakeCommands(),
    copy: _copy,
    backend: backend,
    artworkBlocked: artworkBlocked,
    coverResolver: coverResolver,
    artworkUriResolver: artworkUriResolver ?? (_) async => null,
    periodicPositionStateUpdates: periodicPositionStateUpdates,
  );
  await handler.activate();
  await pumpEventQueue();
  addTearDown(handler.dispose);
  return (handler, backend);
}

/// 记录型车机媒体库：断言 handler 只做浏览 / 播放动作翻译。
class _FakeCarLibrary implements CarMediaLibrary {
  _FakeCarLibrary({this.nodes = const []});

  final List<CarBrowseNode> nodes;
  final List<(String, CarBrowseLabels)> childCalls = [];
  final List<(CarPlayAction, CarBrowseLabels)> playCalls = [];
  final List<(String, CarBrowseLabels)> searchCalls = [];

  @override
  Future<List<CarBrowseNode>> children(
    String parentId,
    CarBrowseLabels labels,
  ) async {
    childCalls.add((parentId, labels));
    return nodes;
  }

  @override
  Future<void> play(CarPlayAction action, CarBrowseLabels labels) async {
    playCalls.add((action, labels));
  }

  @override
  Future<void> playFromSearch(String query, CarBrowseLabels labels) async {
    searchCalls.add((query, labels));
  }
}

/// 首次 activate 失败、之后可重试成功的后端（模拟 Android 延迟激活抖动）。
class _FailOnceActivateBackend extends FakeMediaSessionBackend {
  int remainingFailures = 1;

  @override
  Future<void> activate() async {
    activateCalls++;
    if (remainingFailures > 0) {
      remainingFailures--;
      throw StateError('activate failed');
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    _copy = ValueNotifier(_copyFor(const Locale('zh')));
    addTearDown(_copy.dispose);
  });

  group('mediaMetadataForTrack：系统媒体会话元数据', () {
    test('标题 / 歌手 / 专辑 / 时长 / 封面原样映射', () {
      final metadata = mediaMetadataForTrack(
        _track(
          coverUrl: 'http://p2.music.126.net/81BsxxhomJ4aJZYvEbyPkw==/109951165671182684.jpg',
        ),
        duration: const Duration(seconds: 269),
        artworkUri: 'http://p2.music.126.net/81BsxxhomJ4aJZYvEbyPkw==/109951165671182684.jpg',
        unknownArtist: '未知歌手',
      );

      expect(metadata.title, '晴天');
      expect(metadata.artist, '周杰伦');
      expect(metadata.album, '叶惠美');
      expect(metadata.duration, const Duration(seconds: 269));
      expect(
        metadata.artworkUri,
        'http://p2.music.126.net/81BsxxhomJ4aJZYvEbyPkw==/109951165671182684.jpg',
      );
    });

    test('空歌手回退「未知歌手」、空专辑为 null', () {
      final metadata = mediaMetadataForTrack(
        SourceTrack(
          sourceKey: 'kw',
          origin: 'builtin',
          title: '歌名',
          artist: '',
          album: '',
          raw: const {'id': 1},
        ),
        duration: null,
        artworkUri: null,
        unknownArtist: '未知歌手',
      );

      expect(metadata.artist, '未知歌手');
      expect(metadata.album, isNull);
    });
  });

  group('parseArtUri', () {
    test('保留绝对地址、补全协议相对地址、拒绝无 scheme', () {
      expect(
        parseArtUri('https://a.com/x.jpg'),
        Uri.parse('https://a.com/x.jpg'),
      );
      expect(parseArtUri('//a.com/x.jpg'), Uri.parse('https://a.com/x.jpg'));
      expect(parseArtUri('data:image/png;base64,AAAA'), isNotNull);
      expect(parseArtUri('a.com/x.jpg'), isNull);
      expect(parseArtUri(null), isNull);
    });
  });

  group('元数据 / 状态 / 动作映射', () {
    test('初始同步：曲目元数据、暂停状态与完整动作集', () async {
      final service = FakeMediaSessionReadModel()..currentTrack = _track();
      addTearDown(service.dispose);
      final (_, backend) = await _handler(service);

      expect(backend.activateCalls, 1);
      expect(backend.lastMetadata?.title, '晴天');
      expect(backend.lastState?.status, PlaybackStatus.paused);
      expect(backend.lastState?.position, Duration.zero);
      expect(backend.lastState?.repeatMode, MediaRepeatMode.none);
      expect(backend.lastState?.shuffleModeEnabled, isFalse);

      final actions = backend.lastActions!;
      expect(
        actions.map((action) => action.name),
        containsAll([
          'play',
          'pause',
          'skipToPrevious',
          'skipToNext',
          'stop',
          'seekTo',
          favoriteActionId,
          playModeActionId,
        ]),
      );
      // 自定义动作之间的相对顺序（Android 通知按这个顺序发给系统）：收藏在前。
      final names = actions.map((action) => action.name).toList();
      expect(
        names.indexOf(favoriteActionId),
        lessThan(names.indexOf(playModeActionId)),
      );
      expect(backend.favoriteAction?.customLabel, '收藏');
      expect(
        backend.favoriteAction?.customIconResource,
        'ic_notification_favorite',
      );
      expect(backend.playModeAction?.customLabel, '顺序播放');
      expect(
        backend.playModeAction?.customIconResource,
        'audio_service_sequential',
      );
    });

    test('播放 / 缓冲状态映射', () async {
      final service = FakeMediaSessionReadModel()..currentTrack = _track();
      addTearDown(service.dispose);
      final (_, backend) = await _handler(service);

      service.emitPlaying(playing: true);
      await pumpEventQueue();
      expect(backend.lastState?.status, PlaybackStatus.playing);

      service.emitPlaying(playing: true, loading: true);
      await pumpEventQueue();
      expect(backend.lastState?.status, PlaybackStatus.buffering);

      service.emitPlaying(playing: false, loading: false);
      await pumpEventQueue();
      expect(backend.lastState?.status, PlaybackStatus.paused);
    });

    test('播放模式：repeat / shuffle 与自定义动作文案图标同步', () async {
      final service = FakeMediaSessionReadModel()..currentTrack = _track();
      addTearDown(service.dispose);
      final (_, backend) = await _handler(service);

      service.emitMode(PlayMode.listLoop);
      await pumpEventQueue();
      expect(backend.lastState?.repeatMode, MediaRepeatMode.all);
      expect(backend.lastState?.shuffleModeEnabled, isFalse);
      expect(backend.playModeAction?.customLabel, '列表循环');
      expect(
        backend.playModeAction?.customIconResource,
        'audio_service_repeat_all',
      );

      service.emitMode(PlayMode.sequential);
      await pumpEventQueue();
      expect(backend.lastState?.repeatMode, MediaRepeatMode.none);

      service.emitMode(PlayMode.singleRepeat);
      await pumpEventQueue();
      expect(backend.lastState?.repeatMode, MediaRepeatMode.one);
      expect(backend.lastState?.shuffleModeEnabled, isFalse);
      expect(backend.playModeAction?.customLabel, '单曲循环');
      expect(
        backend.playModeAction?.customIconResource,
        'audio_service_repeat_one',
      );

      service.emitMode(PlayMode.shuffle);
      await pumpEventQueue();
      expect(backend.lastState?.repeatMode, MediaRepeatMode.all);
      expect(backend.lastState?.shuffleModeEnabled, isTrue);
      expect(backend.playModeAction?.customLabel, '随机播放');
      expect(
        backend.playModeAction?.customIconResource,
        'audio_service_shuffle',
      );
    });

    test('语言切换后重新发布播放顺序动作文案', () async {
      final service = FakeMediaSessionReadModel()..currentTrack = _track();
      addTearDown(service.dispose);
      final (_, backend) = await _handler(service);
      expect(backend.playModeAction?.customLabel, '顺序播放');

      _copy.value = _copyFor(const Locale('en'));
      await pumpEventQueue();
      expect(backend.playModeAction?.customLabel, 'Sequential');
    });

    test('位置 tick 只更新状态，不重发元数据（手动开启周期判定）', () async {
      final service = FakeMediaSessionReadModel()..currentTrack = _track();
      addTearDown(service.dispose);
      // iOS / macOS / Windows 默认保留按位置差的周期 state 判定；Android /
      // Linux 关闭（见下方「媒体会话更新节流」组）。
      final (_, backend) = await _handler(
        service,
        periodicPositionStateUpdates: true,
      );
      final metadataCount = backend.metadataUpdates.length;
      final stateCount = backend.stateUpdates.length;

      service.emitPosition(const Duration(seconds: 2));
      await pumpEventQueue();
      expect(backend.metadataUpdates.length, metadataCount);
      expect(backend.stateUpdates.length, stateCount + 1);
      expect(backend.lastState?.position, const Duration(seconds: 2));
    });

    test('解析出真实时长后补发元数据', () async {
      final service = FakeMediaSessionReadModel()..currentTrack = _track();
      addTearDown(service.dispose);
      final (_, backend) = await _handler(service);
      expect(backend.lastMetadata?.duration, const Duration(seconds: 269));

      service.duration = Duration.zero;
      service.emitDuration(const Duration(seconds: 272));
      await pumpEventQueue();
      expect(backend.lastMetadata?.duration, const Duration(seconds: 272));
    });

    test('无曲目：清空元数据、idle 状态与动作', () async {
      final service = FakeMediaSessionReadModel();
      addTearDown(service.dispose);
      final (_, backend) = await _handler(service);

      expect(backend.lastMetadata?.title, isNull);
      expect(backend.lastState?.status, PlaybackStatus.idle);
      expect(backend.lastActions, isEmpty);
    });
  });

  group('媒体会话更新节流（Android）', () {
    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
    });

    test('正常进度推进不补发播放态（平台自身插值）', () async {
      final service = FakeMediaSessionReadModel()..currentTrack = _track();
      addTearDown(service.dispose);
      final (_, backend) = await _handler(
        service,
        periodicPositionStateUpdates: false,
      );
      final metadataCount = backend.metadataUpdates.length;
      final stateCount = backend.stateUpdates.length;
      final actionCount = backend.actionUpdates.length;

      service.emitPosition(const Duration(seconds: 2));
      service.emitPosition(const Duration(seconds: 4));
      await pumpEventQueue();

      expect(backend.stateUpdates.length, stateCount);
      expect(backend.metadataUpdates.length, metadataCount);
      expect(backend.actionUpdates.length, actionCount);
    });

    test('seekRevision 变化补发播放态（显式 seek / 内部回跳）', () async {
      final service = FakeMediaSessionReadModel()..currentTrack = _track();
      addTearDown(service.dispose);
      final (_, backend) = await _handler(
        service,
        periodicPositionStateUpdates: false,
      );
      // 正常推进先走一段：不应触发 state。
      service.emitPosition(const Duration(seconds: 2));
      await pumpEventQueue();
      final stateCount = backend.stateUpdates.length;

      service.emitSeek(const Duration(seconds: 42));
      await pumpEventQueue();

      expect(backend.stateUpdates.length, stateCount + 1);
      expect(backend.lastState?.position, const Duration(seconds: 42));
    });

    test('平台默认：Android / Linux 关闭周期 state，Windows 保留', () async {
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      for (final platform in [TargetPlatform.android, TargetPlatform.linux]) {
        debugDefaultTargetPlatformOverride = platform;
        final service = FakeMediaSessionReadModel()..currentTrack = _track();
        addTearDown(service.dispose);
        final (_, backend) = await _handler(service);
        final stateCount = backend.stateUpdates.length;
        service.emitPosition(const Duration(seconds: 2));
        await pumpEventQueue();
        expect(
          backend.stateUpdates.length,
          stateCount,
          reason: '$platform 媒体会话自行插值位置，无需周期补发 state',
        );
      }

      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      final windowsService = FakeMediaSessionReadModel()
        ..currentTrack = _track();
      addTearDown(windowsService.dispose);
      final (_, windowsBackend) = await _handler(windowsService);
      final windowsStateCount = windowsBackend.stateUpdates.length;
      windowsService.emitPosition(const Duration(seconds: 2));
      await pumpEventQueue();
      expect(
        windowsBackend.stateUpdates.length,
        windowsStateCount + 1,
        reason: 'Windows SMTC 保持周期位置更新',
      );
    });
  });

  group('metadata-only 补发（歌词覆盖 / 封面本地化）', () {
    test('歌词覆盖只发元数据，不重建播放态与动作', () async {
      final service = FakeMediaSessionReadModel()..currentTrack = _track();
      addTearDown(service.dispose);
      final (handler, backend) = await _handler(service);
      final metadataCount = backend.metadataUpdates.length;
      final stateCount = backend.stateUpdates.length;
      final actionCount = backend.actionUpdates.length;

      handler.setLyricMetadataOverride(
        const LyricMetadataOverride(title: '晴天 · 从前从前'),
      );
      await pumpEventQueue();

      expect(backend.metadataUpdates.length, metadataCount + 1);
      expect(backend.lastMetadata?.title, '晴天 · 从前从前');
      expect(backend.stateUpdates.length, stateCount);
      expect(backend.actionUpdates.length, actionCount);

      handler.setLyricMetadataOverride(null);
      await pumpEventQueue();

      expect(backend.metadataUpdates.length, metadataCount + 2);
      expect(backend.lastMetadata?.title, '晴天');
      expect(backend.stateUpdates.length, stateCount);
      expect(backend.actionUpdates.length, actionCount);
    });

    test('无曲目时歌词覆盖不发空元数据', () async {
      final service = FakeMediaSessionReadModel();
      addTearDown(service.dispose);
      final (handler, backend) = await _handler(service);
      final metadataCount = backend.metadataUpdates.length;

      handler.setLyricMetadataOverride(
        const LyricMetadataOverride(title: '不该出现'),
      );
      await pumpEventQueue();

      expect(backend.metadataUpdates.length, metadataCount);
    });

    test('封面本地化完成只补发元数据', () async {
      const cover = 'https://p1.music.126.net/cover.jpg';
      final service = FakeMediaSessionReadModel()
        ..currentTrack = _track(coverUrl: cover);
      addTearDown(service.dispose);
      final completer = Completer<String?>();
      final (_, backend) = await _handler(
        service,
        artworkUriResolver: (_) => completer.future,
      );
      final metadataCount = backend.metadataUpdates.length;
      final stateCount = backend.stateUpdates.length;
      final actionCount = backend.actionUpdates.length;

      completer.complete('file:///tmp/molia-artwork/cover.jpg');
      await pumpEventQueue();

      expect(backend.metadataUpdates.length, metadataCount + 1);
      expect(
        backend.lastMetadata?.artworkUri,
        'file:///tmp/molia-artwork/cover.jpg',
      );
      expect(backend.stateUpdates.length, stateCount);
      expect(backend.actionUpdates.length, actionCount);
    });
  });

  group('歌词元数据覆盖', () {
    test('title / artist / album 覆盖，清除后还原', () async {
      final service = FakeMediaSessionReadModel()..currentTrack = _track();
      addTearDown(service.dispose);
      final (handler, backend) = await _handler(service);

      handler.setLyricMetadataOverride(
        const LyricMetadataOverride(
          title: '晴天 · 从前从前',
          artist: '周杰伦 / 伴奏',
          album: '叶惠美',
          displaySubtitle: '副标题',
        ),
      );
      await pumpEventQueue();
      expect(backend.lastMetadata?.title, '晴天 · 从前从前');
      expect(backend.lastMetadata?.artist, '周杰伦 / 伴奏');
      expect(backend.lastMetadata?.album, '叶惠美');

      handler.setLyricMetadataOverride(null);
      await pumpEventQueue();
      expect(backend.lastMetadata?.title, '晴天');
      expect(backend.lastMetadata?.artist, '周杰伦');
    });
  });

  group('封面：省流与本地化', () {
    test('先发远程 URL 兜底，异步补发本地 file URI', () async {
      const cover =
          'http://p2.music.126.net/81BsxxhomJ4aJZYvEbyPkw==/109951165671182684.jpg';
      final service = FakeMediaSessionReadModel()
        ..currentTrack = _track(coverUrl: cover);
      addTearDown(service.dispose);
      final completer = Completer<String?>();
      final (_, backend) = await _handler(
        service,
        artworkUriResolver: (url) {
          expect(url, cover);
          return completer.future;
        },
      );

      expect(backend.lastMetadata?.artworkUri, cover);

      completer.complete('file:///tmp/molia-artwork/cover.jpg');
      await pumpEventQueue();
      expect(
        backend.lastMetadata?.artworkUri,
        'file:///tmp/molia-artwork/cover.jpg',
      );
    });

    test('本地化失败保留远程 URL（不影响播放）', () async {
      const cover = 'https://p1.music.126.net/cover.jpg';
      final service = FakeMediaSessionReadModel()
        ..currentTrack = _track(coverUrl: cover);
      addTearDown(service.dispose);
      final (_, backend) = await _handler(
        service,
        artworkUriResolver: (_) async => null,
      );

      expect(backend.lastMetadata?.artworkUri, cover);
    });

    test('省流模式：远程封面不带元数据且不触发本地化', () async {
      var resolverCalls = 0;
      final service = FakeMediaSessionReadModel()
        ..currentTrack = _track(coverUrl: 'https://p1.music.126.net/cover.jpg');
      addTearDown(service.dispose);
      final (_, backend) = await _handler(
        service,
        artworkBlocked: () => true,
        artworkUriResolver: (_) async {
          resolverCalls++;
          return 'file:///tmp/cover.jpg';
        },
      );

      expect(backend.lastMetadata?.artworkUri, isNull);
      expect(resolverCalls, 0);
    });

    test('省流模式：本地自定义 / 默认封面照常展示，不触发网络本地化', () async {
      const localCover = 'file:///tmp/molia-custom-cover.jpg';
      var resolverCalls = 0;
      final service = FakeMediaSessionReadModel()
        ..currentTrack = _track(
          coverUrl: 'https://p1.music.126.net/original.jpg',
        );
      addTearDown(service.dispose);
      final (_, backend) = await _handler(
        service,
        artworkBlocked: () => true,
        // 与组合根同一口径：自定义封面在解析器里替换原始网络封面。
        coverResolver: CoverResolver(
          FakeCoverIndex(customUrls: const {'wy:186016': localCover}),
        ),
        artworkUriResolver: (_) async {
          resolverCalls++;
          return 'file:///tmp/network-cover.jpg';
        },
      );

      expect(backend.lastMetadata?.artworkUri, localCover);
      expect(resolverCalls, 0, reason: '本地封面不需要走网络缓存');
    });

    test('data URL 原样保留、不触发本地化', () async {
      const data = 'data:image/png;base64,AAAA';
      var resolverCalls = 0;
      final service = FakeMediaSessionReadModel()
        ..currentTrack = _track(coverUrl: data);
      addTearDown(service.dispose);
      final (_, backend) = await _handler(
        service,
        artworkUriResolver: (_) async {
          resolverCalls++;
          return null;
        },
      );

      expect(backend.lastMetadata?.artworkUri, data);
      expect(resolverCalls, 0);
    });

    test('协议相对封面补全为 https，不当成本地文件', () async {
      const cover = '//y.gtimg.cn/music/photo_new/T002R300x300M000.jpg';
      final service = FakeMediaSessionReadModel()
        ..currentTrack = _track(coverUrl: cover);
      addTearDown(service.dispose);
      final (_, backend) = await _handler(service);

      expect(
        backend.lastMetadata?.artworkUri,
        'https://y.gtimg.cn/music/photo_new/T002R300x300M000.jpg',
      );
      expect(backend.lastMetadata?.artworkUri, isNot(startsWith('file:')));
    });

    test('封面刷新只补发元数据，不重建播放态与动作', () async {
      var cover = 'https://p1.music.126.net/original.jpg';
      final service = FakeMediaSessionReadModel()
        ..currentTrack = _track(coverUrl: cover);
      addTearDown(service.dispose);
      final coverIndex = FakeCoverIndex();
      final (handler, backend) = await _handler(
        service,
        coverResolver: CoverResolver(coverIndex),
      );
      final metadataCount = backend.metadataUpdates.length;
      final stateCount = backend.stateUpdates.length;
      final actionCount = backend.actionUpdates.length;

      cover = 'file:///tmp/molia-custom-cover.jpg';
      coverIndex.customUrls['wy:186016'] = cover;
      handler.refreshArtwork();
      await pumpEventQueue();

      expect(backend.metadataUpdates.length, metadataCount + 1);
      expect(backend.lastMetadata?.artworkUri, cover);
      expect(backend.stateUpdates.length, stateCount);
      expect(backend.actionUpdates.length, actionCount);
    });
  });

  group('系统控制回调：只翻译成命令', () {
    test('play / pause / stop / next / previous / seek / 队列跳转', () async {
      final service = FakeMediaSessionReadModel()..currentTrack = _track();
      addTearDown(service.dispose);
      final commands = _FakeCommands();
      final (handler, backend) = await _handler(service, commands: commands);

      backend.emit(MediaAction.play);
      await pumpEventQueue();
      expect(commands.calls, ['play']);

      backend.emit(MediaAction.pause);
      await pumpEventQueue();
      expect(commands.calls, ['play', 'pause']);

      backend.emit(MediaAction.skipToNext);
      await pumpEventQueue();
      expect(commands.calls.last, 'skipToNext');

      backend.emit(MediaAction.skipToPrevious);
      await pumpEventQueue();
      expect(commands.calls.last, 'skipToPrevious');

      backend.emit(
        const MediaAction('seekTo', seekPosition: Duration(seconds: 42)),
      );
      await pumpEventQueue();
      expect(commands.calls.last, 'seek:42000');

      await handler.skipToQueueItem(3);
      expect(commands.calls.last, 'playQueueIndex:3');

      backend.emit(MediaAction.stop);
      await pumpEventQueue();
      expect(commands.calls.last, 'stop');

      // 读取面只提供读事实；播放控制没有可直写的服务方法（唯一写面是命令面）。
    });

    test('播放顺序自定义动作：走命令面并刷新通知文案', () async {
      final service = FakeMediaSessionReadModel()..currentTrack = _track();
      addTearDown(service.dispose);
      final commands = _FakeCommands();
      final (handler, backend) = await _handler(service, commands: commands);

      backend.emit(const MediaAction(playModeActionId));
      await pumpEventQueue();

      expect(commands.calls, ['togglePlayMode']);
      // 命令面会改后端 → 读取面会 emitMode；这里模拟结果，验证通知跟随读路径。
      service.emitMode(PlayMode.singleRepeat);
      await pumpEventQueue();
      expect(backend.playModeAction?.customLabel, '单曲循环');
    });

    test('MPRIS repeat / shuffle 写入（无目标值）：不猜 toggle、不发命令', () async {
      final service = FakeMediaSessionReadModel()..currentTrack = _track();
      addTearDown(service.dispose);
      final commands = _FakeCommands();
      final (_, backend) = await _handler(service, commands: commands);
      final stateCount = backend.stateUpdates.length;
      final actionCount = backend.actionUpdates.length;
      final modeBefore = service.mode;

      // flutter_media_session 的 Linux MPRIS 把 LoopStatus / Shuffle 的写入
      // 转成不带目标值的 `repeat` / `shuffle`；handler 不能当 toggle 猜测，
      // 也不能绕过 PlaybackCommandPort——三者都应保持无副作用。
      backend.emit(MediaAction.repeat);
      await pumpEventQueue();
      backend.emit(MediaAction.shuffle);
      await pumpEventQueue();

      expect(service.mode, modeBefore);
      expect(commands.calls, isEmpty);
      expect(backend.stateUpdates.length, stateCount);
      expect(backend.actionUpdates.length, actionCount);
    });
  });

  group('收藏动作（通知栏）', () {
    test('收藏态驱动图标与文案：未收藏空心 / 已收藏实心', () async {
      final service = FakeMediaSessionReadModel()..currentTrack = _track();
      addTearDown(service.dispose);
      var favorite = false;
      final (handler, backend) = await _handler(service);
      handler.attachFavoriteActions(
        isFavorite: (_) => favorite,
        toggle: (_) async {},
      );
      await pumpEventQueue();

      expect(backend.favoriteAction?.customLabel, '收藏');
      expect(
        backend.favoriteAction?.customIconResource,
        'ic_notification_favorite',
      );

      favorite = true;
      final updatesBefore = backend.actionUpdates.length;
      handler.refreshFavoriteState();
      await pumpEventQueue();

      expect(
        backend.actionUpdates.length,
        updatesBefore + 1,
        reason: '收藏态变了要重发动作',
      );
      expect(backend.favoriteAction?.customLabel, '取消收藏');
      expect(
        backend.favoriteAction?.customIconResource,
        'ic_notification_favorite_filled',
      );
    });

    test('收藏态没变：不重发动作', () async {
      final service = FakeMediaSessionReadModel()..currentTrack = _track();
      addTearDown(service.dispose);
      final (handler, backend) = await _handler(service);
      handler.attachFavoriteActions(
        isFavorite: (_) => false,
        toggle: (_) async {},
      );
      await pumpEventQueue();
      final updatesBefore = backend.actionUpdates.length;

      handler.refreshFavoriteState();
      await pumpEventQueue();

      expect(backend.actionUpdates.length, updatesBefore);
    });

    test('通知点击：落到注入的曲库写入，并立即换图标', () async {
      final service = FakeMediaSessionReadModel()..currentTrack = _track();
      addTearDown(service.dispose);
      var favorite = false;
      final toggled = <String>[];
      final (handler, backend) = await _handler(service);
      handler.attachFavoriteActions(
        isFavorite: (_) => favorite,
        toggle: (track) async {
          toggled.add(track.title);
          favorite = !favorite;
        },
      );

      backend.emit(const MediaAction(favoriteActionId));
      await pumpEventQueue();

      expect(toggled, ['晴天']);
      expect(
        backend.favoriteAction?.customIconResource,
        'ic_notification_favorite_filled',
      );
    });

    test('没绑定收藏回调（无曲库 / 平台不支持）：点击是空操作', () async {
      final service = FakeMediaSessionReadModel()..currentTrack = _track();
      addTearDown(service.dispose);
      final (handler, backend) = await _handler(service);
      final updatesBefore = backend.actionUpdates.length;

      backend.emit(const MediaAction(favoriteActionId));
      await pumpEventQueue();

      expect(backend.actionUpdates.length, updatesBefore);
      expect(
        backend.favoriteAction?.customIconResource,
        'ic_notification_favorite',
      );
    });

    test('语言切换后收藏动作文案跟随', () async {
      final service = FakeMediaSessionReadModel()..currentTrack = _track();
      addTearDown(service.dispose);
      final (handler, backend) = await _handler(service);
      handler.attachFavoriteActions(
        isFavorite: (_) => false,
        toggle: (_) async {},
      );
      expect(backend.favoriteAction?.customLabel, '收藏');

      _copy.value = _copyFor(const Locale('en'));
      await pumpEventQueue();
      expect(backend.favoriteAction?.customLabel, 'Add to favorites');
    });

    test('接线后点收藏：曲库写入 + 通知图标换实心', () async {
      // 真仓库 + 真 provider：锁住「读收藏用的键」与写入口径一致
      // （`SourceTrack.id` 是 `sourceKey:songId` 复合键，直接当 songId 传会永远读 false，
      // 真机表现就是「点收藏没反应」）。
      final repository = FakeLibraryRepository();
      addTearDown(repository.dispose);
      final playback = buildTestPlaybackProvider(
        settings: testSettingsRegistry(),
        libraryRepository: repository,
      );
      addTearDown(playback.dispose);
      final library = LibraryProvider(
        repository: repository,
        playbackProvider: playback,
      );
      addTearDown(library.dispose);

      final track = _track();
      final service = FakeMediaSessionReadModel()..currentTrack = track;
      addTearDown(service.dispose);
      final (handler, backend) = await _handler(service);
      wireNotificationFavorite(audioHandler: handler, libraryProvider: library);
      await pumpEventQueue();

      expect(library.isFavorite(track.sourceKey, track.songId), isFalse);

      backend.emit(const MediaAction(favoriteActionId));
      await pumpEventQueue();

      expect(library.isFavorite(track.sourceKey, track.songId), isTrue);
      expect(
        backend.favoriteAction?.customIconResource,
        'ic_notification_favorite_filled',
      );
    });
  });

  group('切歌 / seek 命令委托', () {
    test('读取面无曲目（冷启动恢复态）：仍走命令面，由它按阶段恢复', () async {
      final service = FakeMediaSessionReadModel();
      addTearDown(service.dispose);
      final commands = _FakeCommands()
        ..outcome = PlaybackCommandOutcome.trackAndQueue;
      final (handler, _) = await _handler(service, commands: commands);

      await handler.skipToNext();
      await handler.skipToPrevious();

      expect(commands.calls, ['skipToNext', 'skipToPrevious']);
    });

    test('读取面已有真实曲目：同样只发命令，不在 handler 里判断 phase', () async {
      final service = FakeMediaSessionReadModel()..currentTrack = _track();
      addTearDown(service.dispose);
      final commands = _FakeCommands();
      final (handler, _) = await _handler(service, commands: commands);

      await handler.skipToNext();

      expect(commands.calls, ['skipToNext']);
    });

    test('seek 等命令（含命令内的提交）完成才返回', () async {
      final service = FakeMediaSessionReadModel()..currentTrack = _track();
      addTearDown(service.dispose);
      final gate = Completer<void>();
      final commands = _FakeCommands()..seekGate = gate;
      final (handler, _) = await _handler(service, commands: commands);

      var returned = false;
      final seek = handler.seek(const Duration(seconds: 10)).then((_) {
        returned = true;
      });
      await pumpEventQueue();
      expect(commands.calls, ['seek:10000']);
      expect(returned, isFalse, reason: '命令还没提交完，handler 不能提前返回');

      gate.complete();
      await seek;
      expect(returned, isTrue);
    });

    test('自定义播放顺序动作：切模式命令，handler 不碰读取面', () async {
      final service = FakeMediaSessionReadModel()..currentTrack = _track();
      addTearDown(service.dispose);
      final commands = _FakeCommands();
      final (handler, _) = await _handler(service, commands: commands);

      await handler.customAction(playModeActionId);

      expect(commands.calls, ['togglePlayMode']);
    });

    test('其它自定义动作透传且不产生命令', () async {
      final service = FakeMediaSessionReadModel()..currentTrack = _track();
      addTearDown(service.dispose);
      final commands = _FakeCommands();
      final (handler, _) = await _handler(service, commands: commands);

      await handler.customAction('lx.other');

      expect(commands.calls, isEmpty);
    });
  });

  group('Android Auto 媒体库', () {
    test('晚绑定注册浏览回调，节点映射为平台媒体项', () async {
      final service = FakeMediaSessionReadModel();
      addTearDown(service.dispose);
      final (handler, backend) = await _handler(service);
      final library = _FakeCarLibrary(
        nodes: const [
          CarBrowseNode(id: 'queue', title: '队列', isBrowsable: true),
          CarBrowseNode(
            id: 'favorite:kw:1',
            title: '晴天',
            subtitle: '周杰伦',
            isPlayable: true,
          ),
        ],
      );

      handler.attachCarMediaLibrary(library);
      await pumpEventQueue();

      expect(backend.mediaLibraryUpdates, hasLength(1));
      final children = backend.mediaLibraryChildren!;
      final items = await children(CarBrowseTreeBuilder.rootId);
      expect(library.childCalls.single.$1, 'root');
      expect(library.childCalls.single.$2.queue, '队列');
      expect(items.map((item) => item.id), ['queue', 'favorite:kw:1']);
      expect(items.first.isBrowsable, isTrue);
      expect(items.first.isPlayable, isFalse);
      expect(items.last.isBrowsable, isFalse);
      expect(items.last.isPlayable, isTrue);
      expect(items.last.subtitle, '周杰伦');
    });

    test('车机选中 / 语音请求翻译为媒体库播放动作', () async {
      final service = FakeMediaSessionReadModel();
      addTearDown(service.dispose);
      final (handler, backend) = await _handler(service);
      final library = _FakeCarLibrary();
      handler.attachCarMediaLibrary(library);
      await pumpEventQueue();

      backend.emit(
        MediaAction(
          'playFromMediaId',
          customExtras: const {'mediaId': 'playlist:7:2'},
        ),
      );
      await pumpEventQueue();
      expect(library.playCalls.single.$1.kind, CarPlayActionKind.playlistTrack);
      expect(library.playCalls.single.$1.playlistId, 7);
      expect(library.playCalls.single.$1.queueIndex, 2);

      backend.emit(
        MediaAction('playFromSearch', customExtras: const {'query': '晴天'}),
      );
      await pumpEventQueue();
      expect(library.searchCalls.single.$1, '晴天');

      backend.emit(
        const MediaAction('playFromMediaId', customExtras: {'mediaId': '分组'}),
      );
      await pumpEventQueue();
      expect(library.playCalls, hasLength(1), reason: '不可播节点不产生动作');
    });

    test('后台冷启动：先不激活会话，收到播放请求再激活', () async {
      final service = FakeMediaSessionReadModel();
      addTearDown(service.dispose);
      final backend = FakeMediaSessionBackend()..startedInBackground = true;
      final commands = _FakeCommands();
      final (_, _) = await _handler(
        service,
        backend: backend,
        commands: commands,
      );

      expect(backend.activateCalls, 0, reason: '后台启动不抢系统恢复目标');

      backend.emit(MediaAction.play);
      await pumpEventQueue();

      expect(backend.activateCalls, 1);
      expect(commands.calls, ['play']);
    });

    test('系统恢复请求：先 seek 到保存位置再播放', () async {
      final service = FakeMediaSessionReadModel();
      addTearDown(service.dispose);
      final backend = FakeMediaSessionBackend()..startedInBackground = true;
      final commands = _FakeCommands();
      final (_, _) = await _handler(
        service,
        backend: backend,
        commands: commands,
      );

      backend.emit(
        MediaAction(
          'playFromMediaId',
          customExtras: const {
            'mediaId': 'kw:1',
            'resumed': true,
            'positionMs': 60000,
          },
        ),
      );
      await pumpEventQueue();

      expect(backend.activateCalls, 1);
      expect(commands.calls, ['seek:60000', 'play']);
    });

    test('恢复条目随曲目 / 暂停更新，停止后清空', () async {
      final service = FakeMediaSessionReadModel()
        ..currentTrack = _track()
        ..isPlaying = true;
      addTearDown(service.dispose);
      final (_, backend) = await _handler(service);
      await pumpEventQueue();

      expect(backend.lastResumption?.item?.id, 'wy:186016');
      expect(backend.lastResumption?.item?.title, '晴天');
      expect(backend.lastResumption?.item?.subtitle, '周杰伦');
      expect(backend.lastResumption?.position, Duration.zero);

      service.emitPosition(const Duration(seconds: 30));
      service.emitPlaying(playing: false);
      await pumpEventQueue();
      expect(backend.lastResumption?.position, const Duration(seconds: 30));

      service.emitTrack(null);
      await pumpEventQueue();
      expect(backend.lastResumption?.item, isNull);
    });

    test('恢复态启动（无当前曲目）不清空上一次的恢复条目', () async {
      final service = FakeMediaSessionReadModel();
      addTearDown(service.dispose);
      final (_, backend) = await _handler(service);
      await pumpEventQueue();

      expect(
        backend.resumptionUpdates,
        isEmpty,
        reason: '进程重启时恢复态没有 currentTrack，不能把保存的续播条目删掉',
      );

      service.emitTrack(_track());
      await pumpEventQueue();
      expect(backend.lastResumption?.item?.id, 'wy:186016');
    });

    test('activationGate 未完成：不发激活 / 元数据 / 车机媒体库，完成后一次补发', () async {
      final service = FakeMediaSessionReadModel()..currentTrack = _track();
      addTearDown(service.dispose);
      final backend = FakeMediaSessionBackend();
      final gate = Completer<void>();
      final handler = LocalAudioHandler(
        service,
        commands: _FakeCommands(),
        copy: _copy,
        backend: backend,
        activationGate: gate.future,
        artworkUriResolver: (_) async => null,
      );
      addTearDown(handler.dispose);
      final library = _FakeCarLibrary();
      handler.attachCarMediaLibrary(library);

      final activation = handler.activate();
      await pumpEventQueue();
      expect(backend.activateCalls, 0);
      expect(backend.metadataUpdates, isEmpty);
      expect(backend.mediaLibraryUpdates, isEmpty, reason: '晚绑定先暂存');

      gate.complete();
      await activation;
      await pumpEventQueue();
      expect(backend.activateCalls, 1);
      expect(backend.metadataUpdates, isNotEmpty);
      expect(backend.mediaLibraryUpdates, hasLength(1));
    });

    test('activationGate 对后台冷启动不生效：不等首帧，不激活会话', () async {
      final service = FakeMediaSessionReadModel()..currentTrack = _track();
      addTearDown(service.dispose);
      final backend = FakeMediaSessionBackend()..startedInBackground = true;
      final gate = Completer<void>();
      final handler = LocalAudioHandler(
        service,
        commands: _FakeCommands(),
        copy: _copy,
        backend: backend,
        activationGate: gate.future,
        artworkUriResolver: (_) async => null,
      );
      addTearDown(handler.dispose);

      await handler.activate().timeout(const Duration(seconds: 1));
      await pumpEventQueue();
      expect(backend.activateCalls, 0);
      expect(backend.metadataUpdates, isNotEmpty);
      expect(gate.isCompleted, isFalse);
    });

    test('activationGate 延迟激活失败：平台仍就绪，同步继续且后续可重试激活', () async {
      final service = FakeMediaSessionReadModel()
        ..currentTrack = _track()
        ..isPlaying = true;
      addTearDown(service.dispose);
      final backend = _FailOnceActivateBackend();
      final gate = Completer<void>();
      final commands = _FakeCommands();
      final handler = LocalAudioHandler(
        service,
        commands: commands,
        copy: _copy,
        backend: backend,
        activationGate: gate.future,
        artworkUriResolver: (_) async => null,
      );
      addTearDown(handler.dispose);

      final activation = handler.activate();
      await pumpEventQueue();
      gate.complete();
      await expectLater(activation, throwsStateError);
      await pumpEventQueue();
      expect(backend.activateCalls, 1);
      expect(backend.metadataUpdates, isNotEmpty, reason: '激活失败也必须置位就绪并补发一次状态');

      final statesBefore = backend.stateUpdates.length;
      service.emitPlaying(playing: false);
      await pumpEventQueue();
      expect(
        backend.stateUpdates.length,
        greaterThan(statesBefore),
        reason: '失败后恢复态变化仍要同步到媒体会话',
      );

      // 应用内再次开始播放：自动重试激活成功并补发完整状态。
      service.emitPlaying(playing: true);
      await pumpEventQueue();
      expect(backend.activateCalls, 2);

      // 激活成功后系统播放动作直接走命令，不再重复激活。
      backend.emit(MediaAction.play);
      await pumpEventQueue();
      expect(backend.activateCalls, 2);
      expect(commands.calls, ['play']);
      expect(backend.stateUpdates, isNotEmpty);
    });

    test('deactivate 释放平台媒体会话（退出前停止 Android 前台服务）', () async {
      final service = FakeMediaSessionReadModel();
      addTearDown(service.dispose);
      final (handler, backend) = await _handler(service);

      await handler.deactivate();

      expect(backend.deactivateCalls, 1);
    });

    test('解绑后关闭浏览，回调不再返回节点', () async {
      final service = FakeMediaSessionReadModel();
      addTearDown(service.dispose);
      final (handler, backend) = await _handler(service);
      final library = _FakeCarLibrary(
        nodes: const [
          CarBrowseNode(id: 'queue', title: '队列', isBrowsable: true),
        ],
      );

      handler.attachCarMediaLibrary(library);
      await pumpEventQueue();
      final children = backend.mediaLibraryChildren!;
      handler.detachCarMediaLibrary();
      await pumpEventQueue();

      expect(backend.mediaLibraryChildren, isNull);
      expect(await children(CarBrowseTreeBuilder.rootId), isEmpty);
    });
  });

  group('isSystemMediaSessionSupported', () {
    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
    });

    test('Android / iOS / macOS / Windows / Linux 支持，Fuchsia 不支持', () {
      for (final platform in [
        TargetPlatform.android,
        TargetPlatform.iOS,
        TargetPlatform.macOS,
        TargetPlatform.windows,
        TargetPlatform.linux,
      ]) {
        debugDefaultTargetPlatformOverride = platform;
        expect(isSystemMediaSessionSupported, isTrue, reason: '$platform');
      }
      debugDefaultTargetPlatformOverride = TargetPlatform.fuchsia;
      expect(isSystemMediaSessionSupported, isFalse);
    });
  });
}

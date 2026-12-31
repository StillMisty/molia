import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:molia/data/catalog/catalog_service.dart';
import 'package:molia/domain/models/diagnostics.dart'
    show PlaybackAttemptPhase, PlaybackAttemptRecorder;
import 'package:molia/domain/ports/playback_facade.dart';
import 'package:molia/domain/models/failure.dart';
import 'package:molia/domain/models/playback.dart';
import 'package:molia/domain/models/track.dart';
import 'package:molia/domain/models/play_mode.dart';
import 'package:molia/playback/playback_commands.dart';
import 'package:molia/playback/playback_error_recovery.dart';
import 'package:molia/playback/playback_session_coordinator.dart';
import 'package:molia/providers/playback_provider.dart';
import 'package:molia/services/diagnostics/failure_ring_buffer.dart';
import 'package:molia/services/diagnostics/playback_attempt_log.dart';
import 'package:molia/services/playback_session_store.dart';
import 'package:molia/services/source_swap/source_swap_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_music_source.dart';
import '../support/fakes.dart';
import '../support/settings_test_support.dart';

/// 记录命令面调用：验证重试 / 自动换源确实经协调者，而不是直写 facade。
class _RecordingCoordinator extends PlaybackSessionCoordinator {
  _RecordingCoordinator({
    required super.facade,
    required super.store,
    required super.settings,
  });

  final List<int> queueIndexes = [];
  final List<String> replacedUris = [];
  int reloads = 0;

  @override
  Future<PlaybackCommandOutcome> reloadCurrentStream() {
    reloads++;
    return super.reloadCurrentStream();
  }

  @override
  Future<PlaybackCommandOutcome> playQueueIndex(int index) {
    queueIndexes.add(index);
    return super.playQueueIndex(index);
  }

  @override
  Future<PlaybackCommandOutcome> replaceQueueTrack(
    String trackUri,
    Track newTrack,
  ) {
    replacedUris.add(trackUri);
    return super.replaceQueueTrack(trackUri, newTrack);
  }
}

/// 记录失败边界写入次数（去重用例）。
class _RecordingFailures implements FailureRecorder {
  final List<DiagnosticFailureRecord> records = [];

  @override
  void recordFailure({
    required SourceFailure failure,
    required String channelKey,
    required String channelDisplayName,
  }) {
    records.add(
      DiagnosticFailureRecord(
        at: DateTime(2026, 1, 1),
        channelKey: channelKey,
        channelDisplayName: channelDisplayName,
        kind: failure.kind,
      ),
    );
  }
}

/// 可让 reload / playQueueIndex 模拟恢复成功的假后端（推 error=null 快照）。
class _RecoveringFacade extends FakePlaybackFacade {
  bool succeedOnReload = false;
  bool succeedOnQueueIndex = false;

  void _emitSuccess() {
    final current = snapshot.value;
    emit(
      PlaybackSnapshot(
        current: current.current,
        queue: current.queue,
        currentIndex: current.currentIndex,
        next: current.next,
        previous: current.previous,
        previousOfPrevious: current.previousOfPrevious,
        upNext: current.upNext,
        upNextIndices: current.upNextIndices,
        isPlaying: true,
        isLoading: false,
        duration: current.duration,
        mode: current.mode,
        context: current.context,
        quality: current.quality,
        error: null,
      ),
    );
  }

  @override
  Future<void> reloadCurrentStream() async {
    await super.reloadCurrentStream();
    if (succeedOnReload) _emitSuccess();
  }

  @override
  Future<void> playQueueIndex(int index) async {
    await super.playQueueIndex(index);
    if (succeedOnQueueIndex) _emitSuccess();
  }
}

/// 恢复策略直测用的命令面替身：只记录写入，不碰真实播放 / 会话。
class _RecordingCommands implements PlaybackCommandPort {
  /// 命令调用顺序（验证「原地重取 → 整首重试 → 换源」且不重复触发）。
  final List<String> steps = [];
  final List<int> playedIndexes = [];
  final List<({String uri, Track track})> replacements = [];
  int reloads = 0;

  /// 非空时对应命令抛错（验证失败路径不会卡住守卫）。
  Object? reloadError;
  Object? playError;
  Object? replaceError;

  /// 非空时对应命令停在半途（验证等待期间切歌 / 队列变化）。
  Completer<void>? reloadGate;
  Completer<void>? playGate;
  Completer<void>? replaceGate;

  @override
  Future<PlaybackCommandOutcome> reloadCurrentStream() async {
    steps.add('reload');
    reloads++;
    final gate = reloadGate;
    if (gate != null) await gate.future;
    final error = reloadError;
    if (error != null) throw error;
    return PlaybackCommandOutcome.trackOnly;
  }

  @override
  Future<PlaybackCommandOutcome> playQueueIndex(int index) async {
    steps.add('playQueueIndex:$index');
    playedIndexes.add(index);
    final gate = playGate;
    if (gate != null) await gate.future;
    final error = playError;
    if (error != null) throw error;
    return PlaybackCommandOutcome.trackOnly;
  }

  @override
  Future<PlaybackCommandOutcome> replaceQueueTrack(
    String trackUri,
    Track newTrack,
  ) async {
    steps.add('replaceQueueTrack:$trackUri');
    replacements.add((uri: trackUri, track: newTrack));
    final gate = replaceGate;
    if (gate != null) await gate.future;
    final error = replaceError;
    if (error != null) throw error;
    return PlaybackCommandOutcome.trackAndQueue;
  }

  @override
  Future<PlaybackCommandOutcome> play() async => PlaybackCommandOutcome.none;

  @override
  Future<PlaybackCommandOutcome> pause() async => PlaybackCommandOutcome.none;

  @override
  Future<PlaybackCommandOutcome> togglePlayPause() async =>
      PlaybackCommandOutcome.none;

  @override
  Future<PlaybackCommandOutcome> skipToNext() async =>
      PlaybackCommandOutcome.none;

  @override
  Future<PlaybackCommandOutcome> skipToPrevious() async =>
      PlaybackCommandOutcome.none;

  @override
  Future<PlaybackCommandOutcome> moveQueueIndex(int from, int to) async =>
      PlaybackCommandOutcome.none;

  @override
  Future<PlaybackCommandOutcome> removeQueueIndex(int index) async =>
      PlaybackCommandOutcome.none;

  @override
  Future<PlaybackCommandOutcome> setCurrentQuality(String quality) async =>
      PlaybackCommandOutcome.none;

  @override
  Future<PlaybackCommandOutcome> seekToPosition(Duration position) async =>
      PlaybackCommandOutcome.none;

  @override
  Future<PlaybackCommandOutcome> setPlayMode(PlayMode mode) async =>
      PlaybackCommandOutcome.none;

  @override
  Future<PlaybackCommandOutcome> togglePlayMode() async =>
      PlaybackCommandOutcome.none;

  @override
  Future<PlaybackCommandOutcome> stop() async => PlaybackCommandOutcome.none;
}

class _SnapshotBox {
  _SnapshotBox(this.value);

  PlaybackSnapshot value;
}

/// 播放失败自动换源：同源重试 → 严格找回 → 队列替换；开关/守卫/级联有界。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Track track(
    String sourceKey,
    String id, {
    TrackOrigin origin = TrackOrigin.builtin,
  }) => Track(
    id: TrackId(sourceKey, id),
    title: 'Title $id',
    artists: [Artist(name: 'Artist')],
    duration: const Duration(minutes: 3),
    origin: origin,
    payload: {'songmid': id, 'source': sourceKey},
  );

  const failure = SourceFailure(
    kind: FailureKind.network,
    message: 'boom',
    retryable: true,
  );

  late FakePlaybackFacade backend;
  late PlaybackFacade facade;
  late SourceSwapSettings settings;

  setUp(() {
    backend = FakePlaybackFacade();
    facade = backend;
    settings = SourceSwapSettings(settings: testSettingsRegistry());
  });

  (PlaybackProvider, List<({String uri, Set<String> exclude})>) buildProvider({
    Future<Track?> Function(Track seed, Set<String> exclude)? resolver,
    CatalogService? catalogService,
    PlaybackSessionCoordinator? sessionCoordinator,
    FakeMessenger? messenger,
    Duration playbackErrorQuietWindow = const Duration(milliseconds: 400),
  }) {
    final calls = <({String uri, Set<String> exclude})>[];
    final registry = testSettingsRegistry();
    final provider = PlaybackProvider(
      settings: registry,
      facade: facade,
      messenger: messenger ?? FakeMessenger(),
      catalogService: catalogService,
      sessionCoordinator:
          sessionCoordinator ??
          buildTestSessionCoordinator(facade: facade, settings: registry),
      autoSwapSettings: settings,
      autoSwapResolver: (t, {required excludeSourceKeys}) {
        calls.add((uri: t.id.uri, exclude: excludeSourceKeys));
        return resolver?.call(t, excludeSourceKeys) ?? Future.value(null);
      },
      playbackErrorQuietWindow: playbackErrorQuietWindow,
    );
    return (provider, calls);
  }

  void emitError(Track failing) {
    backend.emit(
      PlaybackSnapshot(
        current: failing,
        queue: [failing],
        currentIndex: 0,
        isPlaying: false,
        error: failure,
      ),
    );
  }

  void emitSnapshotWithError(
    Track failing, {
    SourceFailure? error,
    bool isPlaying = false,
    bool isLoading = false,
    Duration? duration,
  }) {
    backend.emit(
      PlaybackSnapshot(
        current: failing,
        queue: [failing],
        currentIndex: 0,
        isPlaying: isPlaying,
        isLoading: isLoading,
        duration: duration ?? Duration.zero,
        error: error ?? failure,
      ),
    );
  }

  _RecordingCoordinator recordingCoordinator() => _RecordingCoordinator(
    facade: facade,
    store: PlaybackSessionStore(),
    settings: testSettingsRegistry(),
  );

  test('失败 → 同源重试 → 仍失败：跨源严格换源并替换队列（静默）', () async {
    final failing = track('fake', 'a');
    final replacement = track('kg', 'a');
    final (provider, calls) = buildProvider(
      resolver: (seed, exclude) async => replacement,
    );
    addTearDown(provider.dispose);

    emitError(failing);
    await pumpEventQueue();

    expect(backend.calls, contains('reloadCurrentStream'));
    expect(backend.calls, contains('playQueueIndex:0'));
    // 自动换源：provenance 含种子源。
    expect(calls, hasLength(1));
    expect(calls.single.uri, 'fake:a');
    expect(calls.single.exclude, {'fake'});
    expect(backend.lastReplacedTrackUri, 'fake:a');
    expect(backend.lastReplacedTrack, same(replacement));
    expect(provider.snapshot.current?.id.uri, 'kg:a');
  });

  test('失败只失效失败曲目的取链缓存，保留同音源其它曲目缓存', () async {
    final source = FakeMusicSource('fake')
      ..resolveUrl = 'https://cdn.example.com/fake.mp3';
    final catalog = CatalogService(
      registry: FakeSourceRegistry({'fake': source}),
    );
    final failing = track('fake', 'a');
    final other = track('fake', 'b');
    await catalog.resolve(failing);
    await catalog.resolve(other);
    expect(catalog.resolveCacheCountForTrack(failing), 1);
    expect(catalog.resolveCacheCountForTrack(other), 1);

    final (provider, _) = buildProvider(catalogService: catalog);
    addTearDown(provider.dispose);

    emitError(failing);
    await pumpEventQueue();

    expect(
      catalog.resolveCacheCountForTrack(failing),
      0,
      reason: '失败曲目重试要走新取链',
    );
    expect(
      catalog.resolveCacheCountForTrack(other),
      1,
      reason: '同音源其它曲目的缓存不应被连带失效',
    );
  });

  test('同源重试经命令面：原地重取与整首重试都由协调者路由', () async {
    final failing = track('fake', 'a');
    final coordinator = recordingCoordinator();
    final (provider, _) = buildProvider(sessionCoordinator: coordinator);
    addTearDown(provider.dispose);

    emitError(failing);
    await pumpEventQueue();

    // 两级恢复都不是「直写 facade」：命令进协调者（live 路由 + 返回前已提交）。
    expect(coordinator.reloads, 1);
    expect(coordinator.queueIndexes, [0]);
    expect(backend.calls, contains('reloadCurrentStream'));
    expect(backend.calls, contains('playQueueIndex:0'));
  });

  test('自动换源经命令面：live 替换由协调者转发并提交会话', () async {
    final failing = track('fake', 'a');
    final replacement = track('kg', 'a');
    final coordinator = recordingCoordinator();
    final (provider, _) = buildProvider(
      resolver: (seed, exclude) async => replacement,
      sessionCoordinator: coordinator,
    );
    addTearDown(provider.dispose);

    emitError(failing);
    await pumpEventQueue();

    expect(coordinator.replacedUris, ['fake:a']);
    expect(backend.lastReplacedTrackUri, 'fake:a');
    expect(backend.lastReplacedTrack, same(replacement));
    // 换源结果已写进会话（返回前提交）：重开应用恢复的是新来源。
    final saved = await PlaybackSessionStore().load();
    expect(saved?.tracks.single.id.uri, 'kg:a');
  });

  test('无匹配：保持原错误与曲目，不替换', () async {
    final failing = track('fake', 'a');
    final (provider, calls) = buildProvider();
    addTearDown(provider.dispose);

    emitError(failing);
    await pumpEventQueue();

    expect(calls, hasLength(1));
    expect(backend.lastReplacedTrackUri, isNull);
    expect(provider.snapshot.current?.id.uri, 'fake:a');
  });

  test('开关关闭：不发起跨源找回（同源重试仍执行）', () async {
    await settings.setAutoEnabled(false);
    final failing = track('fake', 'a');
    final (provider, calls) = buildProvider(
      resolver: (seed, exclude) async => track('kg', 'a'),
    );
    addTearDown(provider.dispose);

    emitError(failing);
    await pumpEventQueue();

    expect(backend.calls, contains('playQueueIndex:0'));
    expect(calls, isEmpty);
    expect(backend.lastReplacedTrackUri, isNull);
  });

  test('本地文件跳过自动换源', () async {
    final failing = track('fake', 'a', origin: TrackOrigin.localFile);
    final (provider, calls) = buildProvider(
      resolver: (seed, exclude) async => track('kg', 'a'),
    );
    addTearDown(provider.dispose);

    emitError(failing);
    await pumpEventQueue();

    expect(calls, isEmpty);
    expect(backend.lastReplacedTrackUri, isNull);
  });

  test('cancelled / unsupported 失败跳过自动换源', () async {
    final failing = track('fake', 'a');
    final (provider, calls) = buildProvider(
      resolver: (seed, exclude) async => track('kg', 'a'),
    );
    addTearDown(provider.dispose);

    backend.emit(
      PlaybackSnapshot(
        current: failing,
        queue: [failing],
        currentIndex: 0,
        isPlaying: false,
        error: const SourceFailure(
          kind: FailureKind.cancelled,
          message: 'cancelled',
        ),
      ),
    );
    await pumpEventQueue();
    expect(calls, isEmpty);
  });

  test('级联有界：换源后的候选再失败 → provenance 继续排除已尝试来源', () async {
    final failing = track('fake', 'a');
    final first = track('kg', 'a');
    final second = track('tx', 'a');
    final (provider, calls) = buildProvider(
      resolver: (seed, exclude) async {
        if (seed.id.uri == 'fake:a') return first;
        if (seed.id.uri == 'kg:a') return second;
        return null;
      },
    );
    addTearDown(provider.dispose);

    emitError(failing);
    await pumpEventQueue();
    expect(provider.snapshot.current?.id.uri, 'kg:a');

    // 新候选再次失败：同源重试 → 仍失败 → provenance 含 {fake, kg}。
    emitError(first);
    await pumpEventQueue();

    expect(backend.lastReplacedTrackUri, 'kg:a');
    expect(provider.snapshot.current?.id.uri, 'tx:a');
    expect(calls.map((call) => call.uri), ['fake:a', 'kg:a']);
    expect(calls.last.exclude, {'fake', 'kg'});
  });

  group('PlaybackProvider 失败恢复静默与终态提示', () {
    const quiet = Duration(milliseconds: 40);
    Future<void> afterQuiet() =>
        Future<void>.delayed(const Duration(milliseconds: 120));

    test('原地重取成功：静默恢复，不提示失败', () async {
      final custom = _RecoveringFacade()..succeedOnReload = true;
      backend = custom;
      facade = custom;
      final messenger = FakeMessenger();
      final failing = track('fake', 'a');
      final (provider, _) = buildProvider(
        messenger: messenger,
        playbackErrorQuietWindow: quiet,
      );
      addTearDown(provider.dispose);

      emitError(failing);
      await pumpEventQueue();
      await afterQuiet();

      expect(messenger.failures, isEmpty);
      expect(custom.calls, contains('reloadCurrentStream'));
      expect(
        custom.calls.where((call) => call.startsWith('playQueueIndex')),
        isEmpty,
      );
      expect(provider.snapshot.error, isNull);
    });

    test('整首重试成功：静默恢复，不提示失败', () async {
      final custom = _RecoveringFacade()..succeedOnQueueIndex = true;
      backend = custom;
      facade = custom;
      final messenger = FakeMessenger();
      final failing = track('fake', 'a');
      final (provider, calls) = buildProvider(
        messenger: messenger,
        playbackErrorQuietWindow: quiet,
      );
      addTearDown(provider.dispose);

      emitError(failing);
      await pumpEventQueue();
      await afterQuiet();

      expect(messenger.failures, isEmpty);
      expect(custom.calls, contains('reloadCurrentStream'));
      expect(custom.calls, contains('playQueueIndex:0'));
      expect(
        custom.calls.where((call) => call.startsWith('replaceQueueTrack')),
        isEmpty,
      );
      expect(calls, isEmpty, reason: '整首重试成功不再进入自动换源');
      expect(provider.snapshot.error, isNull);
    });

    test('自动换源成功：旧链静默结束，不提示失败', () async {
      final failing = track('fake', 'a');
      final replacement = track('kg', 'a');
      final messenger = FakeMessenger();
      final (provider, calls) = buildProvider(
        messenger: messenger,
        playbackErrorQuietWindow: quiet,
        resolver: (seed, exclude) async => replacement,
      );
      addTearDown(provider.dispose);

      emitError(failing);
      await pumpEventQueue();
      await afterQuiet();

      expect(calls, hasLength(1));
      expect(backend.lastReplacedTrackUri, 'fake:a');
      expect(messenger.failures, isEmpty);
      expect(provider.snapshot.current?.id.uri, 'kg:a');
      expect(provider.snapshot.error, isNull);
    });

    test('全部恢复失败且无换源：只提示一次；重复相同失败不重搜不重提示', () async {
      final messenger = FakeMessenger();
      final (provider, calls) = buildProvider(
        messenger: messenger,
        playbackErrorQuietWindow: quiet,
      );
      addTearDown(provider.dispose);
      final failing = track('fake', 'a');

      emitError(failing);
      await afterQuiet();

      expect(calls, hasLength(1));
      expect(messenger.failures, hasLength(1));
      expect(
        backend.calls.where((call) => call == 'reloadCurrentStream'),
        hasLength(1),
      );
      expect(
        backend.calls.where((call) => call == 'playQueueIndex:0'),
        hasLength(1),
      );

      // 同一失败身份的另一帧（仅 loading 状态不同）：不再恢复、搜索或提示。
      emitSnapshotWithError(failing, isLoading: true);
      await afterQuiet();

      expect(calls, hasLength(1));
      expect(messenger.failures, hasLength(1));
      expect(
        backend.calls.where((call) => call == 'reloadCurrentStream'),
        hasLength(1),
      );
      expect(
        backend.calls.where((call) => call == 'playQueueIndex:0'),
        hasLength(1),
      );
    });

    test('恢复等待期间切歌：旧链不替换队列、不提示旧失败', () async {
      final failing = track('fake', 'a');
      final other = track('tx', 'z');
      final replacement = track('kg', 'a');
      final gate = Completer<Track?>();
      final messenger = FakeMessenger();
      final (provider, calls) = buildProvider(
        messenger: messenger,
        playbackErrorQuietWindow: quiet,
        resolver: (seed, exclude) => gate.future,
      );
      addTearDown(provider.dispose);

      emitError(failing);
      await pumpEventQueue();
      expect(calls, hasLength(1), reason: '重试后进入自动换源搜索');
      final backendCallsAtSwitch = backend.calls.length;

      backend.emit(
        PlaybackSnapshot(
          current: other,
          queue: [other],
          currentIndex: 0,
          isPlaying: true,
        ),
      );
      await pumpEventQueue();
      gate.complete(replacement);
      await pumpEventQueue();
      await afterQuiet();

      expect(backend.lastReplacedTrackUri, isNull);
      expect(backend.calls.length, backendCallsAtSwitch);
      expect(messenger.failures, isEmpty);
      expect(provider.snapshot.current?.id.uri, 'tx:z');
    });

    test('cancelled：不恢复、不换源、不提示', () async {
      final messenger = FakeMessenger();
      final (provider, calls) = buildProvider(
        messenger: messenger,
        playbackErrorQuietWindow: quiet,
        resolver: (seed, exclude) async => track('kg', 'a'),
      );
      addTearDown(provider.dispose);
      final failing = track('fake', 'a');

      emitSnapshotWithError(
        failing,
        error: const SourceFailure(
          kind: FailureKind.cancelled,
          message: 'cancelled',
        ),
      );
      await afterQuiet();

      expect(calls, isEmpty);
      expect(backend.calls, isEmpty);
      expect(messenger.failures, isEmpty);
    });

    test('playbackAudioSessionUnavailable：不失效缓存、不重取换源，只提示一次', () async {
      final source = FakeMusicSource('fake')
        ..resolveUrl = 'https://cdn.example.com/fake.mp3';
      final catalog = CatalogService(
        registry: FakeSourceRegistry({'fake': source}),
      );
      final failing = track('fake', 'a');
      await catalog.resolve(failing);
      expect(catalog.resolveCacheCountForTrack(failing), 1);

      final messenger = FakeMessenger();
      final (provider, calls) = buildProvider(
        catalogService: catalog,
        messenger: messenger,
        playbackErrorQuietWindow: quiet,
        resolver: (seed, exclude) async => track('kg', 'a'),
      );
      addTearDown(provider.dispose);
      const unavailable = SourceFailure(
        kind: FailureKind.playback,
        message: 'audio session unavailable',
        l10nKey: 'playbackAudioSessionUnavailable',
        retryable: true,
      );

      emitSnapshotWithError(failing, error: unavailable);
      await afterQuiet();

      expect(catalog.resolveCacheCountForTrack(failing), 1);
      expect(calls, isEmpty);
      expect(backend.calls, isEmpty);
      expect(messenger.failures, hasLength(1));
      expect(
        messenger.failures.single.l10nKey,
        'playbackAudioSessionUnavailable',
      );

      emitSnapshotWithError(failing, error: unavailable, isLoading: true);
      await afterQuiet();
      expect(messenger.failures, hasLength(1));
    });

    test('unsupported：不失效缓存、不恢复、不换源，直接终态提示一次', () async {
      final source = FakeMusicSource('fake')
        ..resolveUrl = 'https://cdn.example.com/fake.mp3';
      final catalog = CatalogService(
        registry: FakeSourceRegistry({'fake': source}),
      );
      final failing = track('fake', 'a');
      await catalog.resolve(failing);
      final messenger = FakeMessenger();
      final (provider, calls) = buildProvider(
        catalogService: catalog,
        messenger: messenger,
        playbackErrorQuietWindow: quiet,
        resolver: (seed, exclude) async => track('kg', 'a'),
      );
      addTearDown(provider.dispose);

      emitSnapshotWithError(
        failing,
        error: const SourceFailure(
          kind: FailureKind.unsupported,
          message: 'unsupported',
        ),
      );
      await afterQuiet();

      expect(catalog.resolveCacheCountForTrack(failing), 1);
      expect(calls, isEmpty);
      expect(backend.calls, isEmpty);
      expect(messenger.failures, hasLength(1));
      expect(messenger.failures.single.kind, FailureKind.unsupported);
    });

    test('静默窗口内同曲目同失败的状态变化不取消终态提示', () async {
      final messenger = FakeMessenger();
      final (provider, _) = buildProvider(
        messenger: messenger,
        playbackErrorQuietWindow: quiet,
      );
      addTearDown(provider.dispose);
      final failing = track('fake', 'a');

      emitSnapshotWithError(failing, isLoading: true);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      // 恢复链已进入终态静默窗口；同一失败身份只变 loading，不得取消倒计时。
      emitSnapshotWithError(failing, isLoading: false);
      await afterQuiet();

      expect(messenger.failures, hasLength(1));
      expect(messenger.failures.single.message, failure.message);
    });

    test('静默窗口内同类重复帧多次到达：不重复提示也不丢提示', () async {
      final messenger = FakeMessenger();
      final (provider, calls) = buildProvider(
        messenger: messenger,
        playbackErrorQuietWindow: quiet,
      );
      addTearDown(provider.dispose);
      final failing = track('fake', 'a');

      emitSnapshotWithError(
        failing,
        isLoading: true,
        duration: const Duration(seconds: 1),
      );
      await Future<void>.delayed(const Duration(milliseconds: 5));
      emitSnapshotWithError(
        failing,
        isLoading: false,
        duration: const Duration(seconds: 2),
      );
      emitSnapshotWithError(
        failing,
        isLoading: true,
        duration: const Duration(seconds: 3),
      );
      emitSnapshotWithError(failing, isLoading: false);
      await afterQuiet();

      expect(messenger.failures, hasLength(1));
      expect(messenger.failures.single.message, failure.message);
      expect(calls, hasLength(1), reason: '同一终态失败重复帧不重复恢复 / 换源');
    });

    test('静默窗口内失败身份变化：取消旧失败，只提示新失败一次', () async {
      final messenger = FakeMessenger();
      final (provider, _) = buildProvider(
        messenger: messenger,
        playbackErrorQuietWindow: quiet,
      );
      addTearDown(provider.dispose);
      final failing = track('fake', 'a');
      const laterFailure = SourceFailure(
        kind: FailureKind.timeout,
        message: 'later',
        retryable: true,
      );

      emitSnapshotWithError(failing, isLoading: true);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      emitSnapshotWithError(failing, isLoading: false, error: laterFailure);
      await afterQuiet();

      expect(messenger.failures, hasLength(1));
      expect(messenger.failures.single.message, 'later');
    });

    test(
      'playbackAudioSessionUnavailable：isLoading true → false 重复帧不丢提示',
      () async {
        final messenger = FakeMessenger();
        final (provider, _) = buildProvider(
          messenger: messenger,
          playbackErrorQuietWindow: quiet,
        );
        addTearDown(provider.dispose);
        final failing = track('fake', 'a');
        const unavailable = SourceFailure(
          kind: FailureKind.playback,
          message: 'audio session unavailable',
          l10nKey: 'playbackAudioSessionUnavailable',
          retryable: true,
        );

        // 真实顺序：激活被拒先写错误并通知（isLoading 仍 true），finally 再发
        // 一帧 isLoading=false 的同曲目同错误快照。
        emitSnapshotWithError(failing, error: unavailable, isLoading: true);
        await Future<void>.delayed(const Duration(milliseconds: 5));
        emitSnapshotWithError(failing, error: unavailable, isLoading: false);
        await afterQuiet();

        expect(messenger.failures, hasLength(1));
        expect(
          messenger.failures.single.l10nKey,
          'playbackAudioSessionUnavailable',
        );
      },
    );

    test('静默窗口内错误清空取消提示', () async {
      final messenger = FakeMessenger();
      final (provider, _) = buildProvider(
        messenger: messenger,
        playbackErrorQuietWindow: quiet,
      );
      addTearDown(provider.dispose);
      final failing = track('fake', 'a');

      emitError(failing);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      backend.emit(
        PlaybackSnapshot(
          current: failing,
          queue: [failing],
          currentIndex: 0,
          isPlaying: true,
        ),
      );
      await afterQuiet();

      expect(messenger.failures, isEmpty);
    });

    test('静默窗口内切歌取消旧提示', () async {
      final messenger = FakeMessenger();
      final (provider, _) = buildProvider(
        messenger: messenger,
        playbackErrorQuietWindow: quiet,
      );
      addTearDown(provider.dispose);
      final failing = track('fake', 'a');
      final other = track('tx', 'z');

      emitError(failing);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      backend.emit(
        PlaybackSnapshot(
          current: other,
          queue: [other],
          currentIndex: 0,
          isPlaying: true,
        ),
      );
      await afterQuiet();

      expect(messenger.failures, isEmpty);
    });

    test('窗口到期仍是同一终态失败才提示；另一首歌同文案仍可提示', () async {
      final messenger = FakeMessenger();
      final (provider, calls) = buildProvider(
        messenger: messenger,
        playbackErrorQuietWindow: quiet,
      );
      addTearDown(provider.dispose);
      final first = track('fake', 'a');
      final second = track('fake', 'b');

      emitError(first);
      await afterQuiet();
      expect(messenger.failures, hasLength(1));
      expect(messenger.failures.single.message, failure.message);

      emitError(second);
      await afterQuiet();
      expect(calls, hasLength(2));
      expect(messenger.failures, hasLength(2));
      expect(
        messenger.failures.map((item) => item.message),
        everyElement(failure.message),
      );
    });

    test('dispose 取消窗口内待展示的失败提示', () async {
      final messenger = FakeMessenger();
      final (provider, _) = buildProvider(
        messenger: messenger,
        playbackErrorQuietWindow: quiet,
      );
      var disposed = false;
      addTearDown(() {
        if (!disposed) provider.dispose();
      });
      final failing = track('fake', 'a');

      emitError(failing);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      disposed = true;
      provider.dispose();
      await afterQuiet();

      expect(messenger.failures, isEmpty);
    });
  });

  group('PlaybackErrorRecovery（策略模块直测）', () {
    const networkFailure = SourceFailure(
      kind: FailureKind.network,
      message: 'boom',
      retryable: true,
    );

    PlaybackSnapshot failureSnapshot(Track failing, {SourceFailure? error}) =>
        PlaybackSnapshot(
          current: failing,
          queue: [failing],
          currentIndex: 0,
          error: error ?? networkFailure,
        );

    ({
      PlaybackErrorRecovery recovery,
      _RecordingCommands commands,
      _SnapshotBox box,
      List<({String uri, Set<String> exclude})> calls,
      List<PlaybackCommandOutcome> outcomes,
      List<(Track, Track)> swapped,
      List<({Track track, SourceFailure failure})> unrecoverable,
    })
    buildRecovery({
      Future<Track?> Function(Track seed, Set<String> exclude)? resolver,
      SourceSwapSettings? swapSettings,
      FailureRecorder? failures,
      PlaybackAttemptRecorder? attempts,
      int provenanceCap = 64,
    }) {
      final commands = _RecordingCommands();
      final box = _SnapshotBox(PlaybackSnapshot.empty);
      final calls = <({String uri, Set<String> exclude})>[];
      final outcomes = <PlaybackCommandOutcome>[];
      final swapped = <(Track, Track)>[];
      final unrecoverable = <({Track track, SourceFailure failure})>[];
      final recovery = PlaybackErrorRecovery(
        commands: commands,
        readSnapshot: () => box.value,
        onOutcome: outcomes.add,
        onUnrecoverableFailure: (track, failure) {
          unrecoverable.add((track: track, failure: failure));
        },
        autoSwapSettings:
            swapSettings ??
            SourceSwapSettings(settings: testSettingsRegistry()),
        autoSwapResolver: (seed, {required excludeSourceKeys}) {
          calls.add((uri: seed.id.uri, exclude: {...excludeSourceKeys}));
          return resolver?.call(seed, excludeSourceKeys) ??
              Future<Track?>.value(null);
        },
        onAutoSourceSwapped: (oldTrack, newTrack) async {
          swapped.add((oldTrack, newTrack));
        },
        failures: failures,
        attempts: attempts,
        provenanceCap: provenanceCap,
      );
      return (
        recovery: recovery,
        commands: commands,
        box: box,
        calls: calls,
        outcomes: outcomes,
        swapped: swapped,
        unrecoverable: unrecoverable,
      );
    }

    test('resolve 失败只由播放边界记录一次', () async {
      final recorder = _RecordingFailures();
      final source = FakeMusicSource('fake')
        ..onResolve = (_, _) => Future.error(networkFailure);
      final catalog = CatalogService(
        registry: FakeSourceRegistry({'fake': source}),
        failures: recorder,
      );
      final failing = track('fake', 'a');
      await expectLater(
        catalog.resolve(failing),
        throwsA(isA<SourceFailure>()),
      );
      expect(recorder.records, isEmpty, reason: '目录边界不再记录 resolve');

      final h = buildRecovery(failures: recorder);
      h.box.value = failureSnapshot(failing);
      h.recovery.onPlaybackError(h.box.value);
      expect(recorder.records, hasLength(1));
    });

    test('同一失败重复通知只写入一次最近失败', () {
      final recorder = _RecordingFailures();
      final failing = track('fake', 'a');
      final h = buildRecovery(failures: recorder);
      h.box.value = failureSnapshot(failing);

      h.recovery.onPlaybackError(h.box.value);
      h.recovery.onPlaybackError(h.box.value);
      h.recovery.onPlaybackError(h.box.value);

      expect(recorder.records, hasLength(1));
    });

    test('同一曲目每级只做一次，终态后重复快照不重搜，切音质后重新允许', () async {
      final failing = track('fake', 'a');
      final h = buildRecovery();
      h.box.value = failureSnapshot(failing);

      h.recovery.onPlaybackError(h.box.value);
      await pumpEventQueue();
      expect(h.commands.steps, ['reload', 'playQueueIndex:0']);
      expect(h.calls, hasLength(1), reason: '两级都仍失败，进入自动换源');
      expect(h.unrecoverable, hasLength(1), reason: '自动恢复耗尽只通知终态一次');

      h.recovery.onPlaybackError(h.box.value);
      await pumpEventQueue();
      expect(h.commands.steps, [
        'reload',
        'playQueueIndex:0',
      ], reason: '同一曲目 key 不再重取 / 重试');
      expect(h.calls, hasLength(1), reason: '终态后重复相同失败不再重复搜索');
      expect(h.unrecoverable, hasLength(1), reason: '同一终态失败不重复通知');

      h.recovery.resetRetryGuard();
      h.recovery.onPlaybackError(h.box.value);
      await pumpEventQueue();
      expect(h.commands.steps, [
        'reload',
        'playQueueIndex:0',
        'reload',
        'playQueueIndex:0',
      ], reason: '切音质是新的取链动作，恢复链重新开始');
      expect(h.calls, hasLength(2));
      expect(h.unrecoverable, hasLength(2), reason: '新恢复链仍耗尽可再通知');
    });

    test('恢复顺序：原地重取 → 整首重试 → 换源，同一失败不重复触发', () async {
      final failing = track('fake', 'a');
      final replacement = track('kg', 'a');
      final h = buildRecovery(resolver: (seed, exclude) async => replacement);
      h.box.value = failureSnapshot(failing);

      // 同一失败连续到达多帧（错误值相同，真实链路里也可能重复通知）。
      h.recovery.onPlaybackError(h.box.value);
      h.recovery.onPlaybackError(h.box.value);
      h.recovery.onPlaybackError(h.box.value);
      await pumpEventQueue();

      expect(h.commands.steps, [
        'reload',
        'playQueueIndex:0',
        'replaceQueueTrack:fake:a',
      ]);
      expect(h.commands.reloads, 1);
      expect(h.commands.playedIndexes, [0]);
      expect(h.calls, hasLength(1));
    });

    test('原地重取 / 整首重试命令抛错：错误仍在时仍继续下一级', () async {
      final failing = track('fake', 'a');
      final replacement = track('kg', 'a');
      final h = buildRecovery(resolver: (seed, exclude) async => replacement);
      h.commands.reloadError = StateError('reload failed');
      h.commands.playError = StateError('play failed');
      h.box.value = failureSnapshot(failing);

      h.recovery.onPlaybackError(h.box.value);
      await pumpEventQueue();

      expect(h.commands.steps, [
        'reload',
        'playQueueIndex:0',
        'replaceQueueTrack:fake:a',
      ]);
      expect(h.calls.single.exclude, {'fake'});
      expect(h.commands.replacements.single.uri, 'fake:a');
      expect(h.swapped, hasLength(1));
      expect(h.swapped.single.$2, same(replacement));
      expect(h.outcomes.single, PlaybackCommandOutcome.trackAndQueue);
    });

    test('换源命令失败：不调用同步钩子、不发通知，守卫释放可再试', () async {
      final failing = track('fake', 'a');
      final replacement = track('kg', 'a');
      final h = buildRecovery(resolver: (seed, exclude) async => replacement);
      h.commands.replaceError = StateError('write failed');
      h.box.value = failureSnapshot(failing);

      h.recovery.onPlaybackError(h.box.value);
      await pumpEventQueue();

      expect(h.commands.replacements, hasLength(1));
      expect(h.swapped, isEmpty);
      expect(h.outcomes, isEmpty);

      // 新的失败身份（错误变化）允许重新进入恢复链；并发守卫必须已释放。
      h.box.value = failureSnapshot(
        failing,
        error: const SourceFailure(
          kind: FailureKind.timeout,
          message: 'later',
          retryable: true,
        ),
      );
      h.recovery.onPlaybackError(h.box.value);
      await pumpEventQueue();
      expect(
        h.commands.replacements,
        hasLength(2),
        reason: '失败后并发守卫已释放，下一次失败仍会尝试换源',
      );
    });

    test('本地文件与 cancelled / unsupported 失败不换源', () async {
      final local = track('local', 'a', origin: TrackOrigin.localFile);
      final localH = buildRecovery(
        resolver: (seed, exclude) async => track('kg', 'a'),
      );
      localH.box.value = failureSnapshot(local);
      localH.recovery.onPlaybackError(localH.box.value);
      await pumpEventQueue();

      expect(localH.commands.playedIndexes, [0], reason: '本地文件仍同源重试');
      expect(localH.calls, isEmpty);
      expect(localH.commands.replacements, isEmpty);

      for (final kind in [FailureKind.cancelled, FailureKind.unsupported]) {
        final failing = track('fake', 'a');
        final h = buildRecovery(
          resolver: (seed, exclude) async => track('kg', 'a'),
        );
        h.box.value = failureSnapshot(
          failing,
          error: SourceFailure(kind: kind, message: kind.name),
        );
        h.recovery.onPlaybackError(h.box.value);
        await pumpEventQueue();

        expect(h.calls, isEmpty, reason: '${kind.name} 不换源');
        expect(h.commands.steps, isEmpty, reason: '${kind.name} 不重取 / 不重试');
        expect(h.commands.replacements, isEmpty);
        if (kind == FailureKind.cancelled) {
          expect(h.unrecoverable, isEmpty, reason: '取消不是故障，不终态提示');
        } else {
          expect(h.unrecoverable, hasLength(1), reason: 'unsupported 直接终态');
        }
      }
    });

    test('搜索期间切歌：丢弃结果，不替换队列', () async {
      final failing = track('fake', 'a');
      final other = track('tx', 'z');
      final replacement = track('kg', 'a');
      final gate = Completer<Track?>();
      final h = buildRecovery(resolver: (seed, exclude) => gate.future);
      h.box.value = failureSnapshot(failing);

      h.recovery.onPlaybackError(h.box.value);
      await pumpEventQueue();
      expect(h.calls, hasLength(1), reason: '重试后已进入跨源搜索');

      h.box.value = failureSnapshot(other);
      gate.complete(replacement);
      await pumpEventQueue();

      expect(h.commands.replacements, isEmpty);
      expect(h.swapped, isEmpty);
      expect(h.outcomes, isEmpty);
      expect(h.unrecoverable, isEmpty, reason: '切歌后旧链静默退出');
    });

    test('原地重取等待期间切歌：不执行整首重试 / 换源，不终态回调', () async {
      final failing = track('fake', 'a');
      final other = track('tx', 'z');
      final gate = Completer<void>();
      final h = buildRecovery(
        resolver: (seed, exclude) async => track('kg', 'a'),
      );
      h.commands.reloadGate = gate;
      h.box.value = failureSnapshot(failing);

      h.recovery.onPlaybackError(h.box.value);
      await pumpEventQueue();
      expect(h.commands.steps, ['reload']);

      // 用户切到另一首（无错误成功快照）：旧链等待中的命令返回后必须静默退出。
      h.box.value = PlaybackSnapshot(
        current: other,
        queue: [other],
        currentIndex: 0,
        isPlaying: true,
      );
      h.recovery.onPlaybackError(h.box.value);
      gate.complete();
      await pumpEventQueue();

      expect(h.commands.steps, ['reload']);
      expect(h.commands.playedIndexes, isEmpty);
      expect(h.calls, isEmpty);
      expect(h.unrecoverable, isEmpty);
    });

    test('整首重试使用 live 当前有效下标，不拿旧下标操作新队列', () async {
      final failing = track('fake', 'a');
      final first = track('tx', 'x');
      final second = track('kg', 'y');
      final gate = Completer<void>();
      final h = buildRecovery();
      h.commands.reloadGate = gate;
      h.box.value = failureSnapshot(failing);

      h.recovery.onPlaybackError(h.box.value);
      await pumpEventQueue();
      expect(h.commands.steps, ['reload']);

      // 同一失败曲目仍在播放，但队列 / 下标已变化。
      h.box.value = PlaybackSnapshot(
        current: failing,
        queue: [first, second, failing],
        currentIndex: 2,
        error: networkFailure,
      );
      gate.complete();
      await pumpEventQueue();

      expect(h.commands.playedIndexes, [2]);
    });

    test('原地重取成功：错误清空后链静默退出，不终态回调', () async {
      final failing = track('fake', 'a');
      final gate = Completer<void>();
      final h = buildRecovery();
      h.commands.reloadGate = gate;
      h.box.value = failureSnapshot(failing);

      h.recovery.onPlaybackError(h.box.value);
      await pumpEventQueue();
      h.box.value = PlaybackSnapshot(
        current: failing,
        queue: [failing],
        currentIndex: 0,
        isPlaying: true,
      );
      h.recovery.onPlaybackError(h.box.value);
      gate.complete();
      await pumpEventQueue();

      expect(h.commands.steps, ['reload']);
      expect(h.unrecoverable, isEmpty);
    });

    test('cancelled 仍记录诊断失败但不恢复 / 不换源 / 不终态', () async {
      final recorder = _RecordingFailures();
      final failing = track('fake', 'a');
      final h = buildRecovery(
        failures: recorder,
        resolver: (seed, exclude) async => track('kg', 'a'),
      );
      h.box.value = failureSnapshot(
        failing,
        error: const SourceFailure(
          kind: FailureKind.cancelled,
          message: 'cancelled',
        ),
      );
      h.recovery.onPlaybackError(h.box.value);
      await pumpEventQueue();

      expect(recorder.records, hasLength(1));
      expect(h.commands.steps, isEmpty);
      expect(h.calls, isEmpty);
      expect(h.unrecoverable, isEmpty);
    });

    test('同一曲目换源并发只跑一次', () async {
      final failing = track('fake', 'a');
      final gate = Completer<Track?>();
      final h = buildRecovery(resolver: (seed, exclude) => gate.future);
      h.box.value = failureSnapshot(failing);

      h.recovery.onPlaybackError(h.box.value);
      await pumpEventQueue();
      expect(h.calls, hasLength(1));

      h.recovery.onPlaybackError(h.box.value);
      await pumpEventQueue();
      expect(h.calls, hasLength(1), reason: '并发守卫吃掉重复触发');

      gate.complete(null);
      await pumpEventQueue();
    });

    test('级联每源至多一次：已尝试来源随候选传递', () async {
      final seed = track('s0', 'a');
      final first = track('s1', 'a');
      final second = track('s2', 'a');
      final h = buildRecovery(
        resolver: (track, exclude) async {
          if (track.id.uri == 's0:a') return first;
          if (track.id.uri == 's1:a') return second;
          return null;
        },
      );

      h.box.value = failureSnapshot(seed);
      h.recovery.onPlaybackError(h.box.value);
      await pumpEventQueue();
      expect(h.calls.single.exclude, {'s0'});
      expect(h.commands.replacements.single.uri, 's0:a');

      h.box.value = failureSnapshot(first);
      h.recovery.onPlaybackError(h.box.value);
      await pumpEventQueue();
      expect(h.calls.last.uri, 's1:a');
      expect(h.calls.last.exclude, {'s0', 's1'});

      h.box.value = failureSnapshot(second);
      h.recovery.onPlaybackError(h.box.value);
      await pumpEventQueue();
      expect(h.calls.last.uri, 's2:a');
      expect(h.calls.last.exclude, {'s0', 's1', 's2'});
      expect(h.commands.replacements, hasLength(2), reason: '无匹配后停止级联');
    });

    test('provenance 超过 cap 淘汰最早条目', () async {
      final a0 = track('s0', 'a');
      final a1 = track('s1', 'a');
      final b0 = track('s0', 'b');
      final b1 = track('s1', 'b');
      final h = buildRecovery(
        provenanceCap: 1,
        resolver: (track, exclude) async {
          if (track.id.uri == 's0:a') return a1;
          if (track.id.uri == 's0:b') return b1;
          return null;
        },
      );

      h.box.value = failureSnapshot(a0);
      h.recovery.onPlaybackError(h.box.value);
      await pumpEventQueue();

      h.box.value = failureSnapshot(b0);
      h.recovery.onPlaybackError(h.box.value);
      await pumpEventQueue();

      h.box.value = failureSnapshot(a1);
      h.recovery.onPlaybackError(h.box.value);
      await pumpEventQueue();

      expect(h.calls.last.uri, 's1:a');
      expect(h.calls.last.exclude, {'s1'}, reason: '最早条目已被 cap 淘汰');
    });

    test('恢复链记录类型化 attempt：重取 / 重试 / 换源成功', () async {
      final failing = track('fake', 'a');
      final replacement = track('kg', 'a');
      final log = PlaybackAttemptLog();
      final h = buildRecovery(
        attempts: log,
        resolver: (seed, exclude) async => replacement,
      );
      h.box.value = failureSnapshot(failing);

      h.recovery.onPlaybackError(h.box.value);
      await pumpEventQueue();

      expect(log.attempts.map((attempt) => attempt.phase), [
        PlaybackAttemptPhase.reload,
        PlaybackAttemptPhase.retry,
        PlaybackAttemptPhase.autoSwap,
      ]);
      expect(log.attempts.every((attempt) => attempt.succeeded), isTrue);
      expect(
        log.attempts.every((attempt) => attempt.sourceKey == 'fake'),
        isTrue,
      );
      expect(
        log.attempts.any((attempt) => attempt.toString().contains('Title a')),
        isFalse,
        reason: 'attempt 不含曲目标题 / payload / URL',
      );
    });

    test('命令失败与无匹配都记录 failed attempt（类型化 failure）', () async {
      final failing = track('fake', 'a');
      final replacement = track('kg', 'a');
      final log = PlaybackAttemptLog();
      final h = buildRecovery(
        attempts: log,
        resolver: (seed, exclude) async => replacement,
      );
      h.commands.reloadError = StateError('reload failed');
      h.commands.playError = StateError('play failed');
      h.commands.replaceError = StateError('replace failed');
      h.box.value = failureSnapshot(failing);

      h.recovery.onPlaybackError(h.box.value);
      await pumpEventQueue();

      expect(log.attempts, hasLength(3));
      expect(log.attempts.every((attempt) => attempt.succeeded), isFalse);
      expect(log.attempts.map((attempt) => attempt.failure?.kind), [
        FailureKind.unknown,
        FailureKind.unknown,
        FailureKind.unknown,
      ]);

      final noMatchLog = PlaybackAttemptLog();
      final noMatch = buildRecovery(attempts: noMatchLog);
      noMatch.box.value = failureSnapshot(failing);
      noMatch.recovery.onPlaybackError(noMatch.box.value);
      await pumpEventQueue();

      expect(noMatchLog.attempts, hasLength(3));
      expect(noMatchLog.attempts.last.phase, PlaybackAttemptPhase.autoSwap);
      expect(noMatchLog.attempts.last.succeeded, isFalse);
      expect(noMatchLog.attempts.last.failure?.kind, FailureKind.network);
    });

    test('PlaybackProvider 注入 attempts 后失败恢复写入同一日志', () async {
      final backend = FakePlaybackFacade();
      final log = PlaybackAttemptLog();
      final provider = buildTestPlaybackProvider(
        facade: backend,
        attempts: log,
      );
      addTearDown(provider.dispose);
      await provider.preferencesReady;

      final failing = track('fake', 'a');
      backend.emit(
        PlaybackSnapshot(
          current: failing,
          queue: [failing],
          currentIndex: 0,
          error: networkFailure,
        ),
      );
      await pumpEventQueue();

      expect(
        log.attempts.map((attempt) => attempt.phase),
        contains(PlaybackAttemptPhase.reload),
      );
      expect(
        log.attempts.every((attempt) => attempt.sourceKey == 'fake'),
        isTrue,
      );
    });

    test('成功播放 / 切歌后同一首再次失败：原地重取与整首重试重新可用', () async {
      final failing = track('fake', 'a');
      final other = track('tx', 'z');
      final h = buildRecovery();

      h.box.value = failureSnapshot(failing);
      h.recovery.onPlaybackError(h.box.value);
      await pumpEventQueue();
      expect(h.commands.steps, ['reload', 'playQueueIndex:0']);

      // 成功播放（错误清空、装载结束）：本轮恢复结束，守卫释放。
      h.box.value = PlaybackSnapshot(
        current: failing,
        queue: [failing],
        currentIndex: 0,
        isPlaying: true,
      );
      h.recovery.onPlaybackError(h.box.value);
      h.box.value = failureSnapshot(failing);
      h.recovery.onPlaybackError(h.box.value);
      await pumpEventQueue();
      expect(h.commands.steps, [
        'reload',
        'playQueueIndex:0',
        'reload',
        'playQueueIndex:0',
      ]);

      // 切到另一首再切回同一首：逐曲守卫同样重置。
      h.commands.steps.clear();
      h.box.value = PlaybackSnapshot(
        current: other,
        queue: [other],
        currentIndex: 0,
        isPlaying: true,
      );
      h.recovery.onPlaybackError(h.box.value);
      h.box.value = failureSnapshot(failing);
      h.recovery.onPlaybackError(h.box.value);
      await pumpEventQueue();
      expect(h.commands.steps, ['reload', 'playQueueIndex:0']);
    });

    test('装载中 error=null 的中间帧不重置守卫，避免同轮失败循环重试', () async {
      final failing = track('fake', 'a');
      final h = buildRecovery();
      h.box.value = failureSnapshot(failing);
      h.recovery.onPlaybackError(h.box.value);
      await pumpEventQueue();
      expect(h.commands.steps, ['reload', 'playQueueIndex:0']);

      // 恢复命令内部清错误进入 loading：不是成功播放。
      h.box.value = PlaybackSnapshot(
        current: failing,
        queue: [failing],
        currentIndex: 0,
        isLoading: true,
      );
      h.recovery.onPlaybackError(h.box.value);
      h.box.value = failureSnapshot(failing);
      h.recovery.onPlaybackError(h.box.value);
      await pumpEventQueue();
      expect(h.commands.steps, [
        'reload',
        'playQueueIndex:0',
      ], reason: '同一轮内 loading 帧不能重置逐曲守卫');
    });
  });
}

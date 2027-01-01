import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:molia/domain/models/ai_dj.dart';
import 'package:molia/domain/models/playback.dart';
import 'package:molia/domain/models/track.dart';
import 'package:molia/providers/ai_dj_provider.dart';
import 'package:molia/providers/app_providers.dart';
import 'package:molia/providers/ai_radio_session.dart';
import 'package:molia/providers/library_provider.dart';
import 'package:molia/providers/playback_provider.dart';
import 'package:molia/services/ai/ai_recommendation_store.dart';
import 'package:molia/services/ai/ai_settings_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/ai_dj_test_support.dart';
import '../support/fake_ai_generator.dart';
import '../support/fake_library_repository.dart';
import '../support/fakes.dart';
import '../support/provider_test_scope.dart';
import '../support/settings_test_support.dart';

Track _track(int index, {Duration duration = const Duration(seconds: 100)}) =>
    Track(
      id: TrackId('wy', '$index'),
      title: 'Song $index',
      artists: const [Artist(name: 'Artist')],
      duration: duration,
      origin: TrackOrigin.builtin,
    );

List<Track> _tracks(
  int from,
  int count, {
  Duration duration = const Duration(seconds: 100),
}) => [for (var i = 0; i < count; i++) _track(from + i, duration: duration)];

AiDjBatch _batch(int from, int count) => AiDjBatch(
  items: [
    for (var i = 0; i < count; i++)
      ResolvedRecommendation(
        source: AiRecommendation(title: 'Song ${from + i}', artist: 'Artist'),
        track: _track(from + i),
        sourceName: '网易音乐',
      ),
  ],
  unresolved: const [AiRecommendation(title: 'Ghost', artist: 'X')],
  generatedAt: DateTime.now(),
);

/// 与控制器一致的「AI 队列」快照（上下文名）。
TestPlaybackFrame _radioSnapshot({
  required Track current,
  required List<Track> queue,
  required int currentIndex,
  bool isPlaying = true,
  Duration position = Duration.zero,
  String? contextName = kAiDjContextName,
}) => (
  snapshot: PlaybackSnapshot(
    current: current,
    queue: queue,
    currentIndex: currentIndex,
    isPlaying: isPlaying,
    context: contextName == null
        ? null
        : PlaybackContext(name: contextName, uri: 'lx:$contextName'),
  ),
  position: position,
);

/// 可阻塞 enqueue 的假引擎：验证「已入队后被取消仍要补齐账本」。
class _GatedEnqueueFacade extends FakePlaybackFacade {
  Completer<void>? enqueueGate;

  @override
  Future<void> enqueueTracks(List<Track> tracks) async {
    final gate = enqueueGate;
    if (gate != null) await gate.future;
    return super.enqueueTracks(tracks);
  }
}

/// 删除 / 清空恒失败：验证 Provider 不发通知、不丢内存状态。
class _FailingHistoryStore extends AiRecommendationStore {
  _FailingHistoryStore(Directory directory)
    : super(directoryProvider: () async => directory, synchronousFileIo: true);

  @override
  Future<AiDjHistoryMutationResult> deleteBatch(String id) async =>
      (ok: false, index: AiDjHistoryIndex.empty);

  @override
  Future<AiDjHistoryMutationResult> clearHistory() async =>
      (ok: false, index: AiDjHistoryIndex.empty);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakePlaybackFacade backend;
  late PlaybackProvider playbackProvider;
  late LibraryProvider libraryProvider;
  late FakeAiDjGenerator generator;
  late MemorySettingsSecretStore secrets;
  late AiDjProvider provider;
  late Directory aiHistoryDir;

  Future<void> pumpProvider({
    bool withConfig = true,
    FakeAiDjGenerator? customGenerator,
    AiRecommendationStore? recommendationStore,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    if (withConfig) {
      await AiSettingsStore(
        settings: testSettingsRegistry(preferences: prefs, secrets: secrets),
      ).saveConfig(
        const LlmConfig(
          baseUrl: 'https://api.example.com/v1',
          apiKey: 'sk-test',
          model: 'm',
        ),
      );
    } else {
      secrets.data.clear();
    }
    provider = AiDjProvider(
      playbackProvider: playbackProvider,
      libraryProvider: libraryProvider,
      recommendationService: customGenerator ?? generator,
      settingsStore: AiSettingsStore(
        settings: testSettingsRegistry(preferences: prefs, secrets: secrets),
      ),
      recommendationStore:
          recommendationStore ??
          testAiRecommendationStore(directory: aiHistoryDir),
    );
    await provider.init();
  }

  /// 启用 + 已有当前推荐列表（生成一次）。
  Future<void> enableWithList({int count = 3}) async {
    await provider.grantConsent();
    await provider.setEnabled(true);
    expect(provider.state.recommendations?.items, hasLength(count));
  }

  /// 让电台进入 playing（起播当前列表）。
  Future<void> startRadio() async {
    await provider.startRadio();
    backend.emitFrame(
      _radioSnapshot(
        current: _track(0),
        queue: _tracks(0, 20),
        currentIndex: 0,
      ),
    );
    provider.onPlaybackChanged();
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    aiHistoryDir = Directory.systemTemp.createTempSync('molia-ai-provider-');
    addTearDown(() {
      if (aiHistoryDir.existsSync()) aiHistoryDir.deleteSync(recursive: true);
    });
    secrets = MemorySettingsSecretStore();
    backend = FakePlaybackFacade();
    playbackProvider = buildTestPlaybackProvider(facade: backend);
    await playbackProvider.preferencesReady;
    libraryProvider = LibraryProvider(
      repository: FakeLibraryRepository(),
      playbackProvider: playbackProvider,
    );
    generator = FakeAiDjGenerator(batchFactory: () => _batch(0, 3));
    await pumpProvider();
  });

  tearDown(() {
    provider.dispose();
    libraryProvider.dispose();
    playbackProvider.dispose();
  });

  test('init 读取配置 / 隐私 / 启用状态与偏好默认值', () async {
    expect(provider.state.hasConfig, isTrue);
    expect(provider.state.consentGranted, isFalse);
    expect(provider.state.enabled, isFalse);
    expect(provider.state.preferences.batchSize, 24);
    expect(provider.state.preferences.autoFeed, isTrue);
    expect(provider.state.historyEntries, isEmpty);

    await provider.grantConsent();

    expect(provider.state.consentGranted, isTrue);
  });

  test('启用生成当前推荐，但不接管播放；历史含当前批', () async {
    await enableWithList();

    expect(provider.state.enabled, isTrue);
    expect(provider.state.status, AiDjStatus.off, reason: '仅启用，不进电台');
    expect(backend.calls, isEmpty, reason: '不自动播放');
    expect(generator.calls, 1);
    expect(provider.state.historyEntries, hasLength(1));
    expect(provider.state.historyEntries.single.origin, AiDjOrigin.refresh);

    await provider.ensureRecommendations();
    expect(generator.calls, 1);
  });

  test('连续换两批：旧两批留在历史，active 为最新，旧批可按需加载', () async {
    await enableWithList();
    final firstId = provider.state.recommendations!.id;

    generator.batchFactory = () => _batch(10, 3);
    await provider.refreshRecommendations();
    final secondId = provider.state.recommendations!.id;

    generator.batchFactory = () => _batch(20, 3);
    await provider.refreshRecommendations();
    final thirdId = provider.state.recommendations!.id;

    expect({firstId, secondId, thirdId}, hasLength(3));
    expect(provider.state.historyEntries, hasLength(3));
    expect(provider.state.activeBatchId, thirdId);
    expect(provider.state.historyEntries.first.id, thirdId);
    expect(await provider.loadHistoryBatch(firstId), isNotNull);
    expect(provider.state.recommendations!.items.first.track.id.id, '20');
  });

  test('批次大小：保存后下一次生成 count=48，历史元数据同步', () async {
    await provider.grantConsent();
    await provider.savePreferences(
      provider.state.preferences.copyWith(batchSize: 48),
    );
    expect(provider.state.preferences.batchSize, 48);
    expect(generator.calls, 0, reason: '保存偏好不自动生成');

    generator.batchFactory = () => _batch(0, 48);
    await provider.setEnabled(true);

    expect(generator.lastCount, 48);
    expect(provider.state.recommendations!.preferences!.batchSize, 48);
    expect(provider.state.historyEntries.single.itemCount, 48);
  });

  test('偏好保存后不自动生成，active 保持不变', () async {
    await enableWithList();
    final activeId = provider.state.activeBatchId;

    await provider.savePreferences(
      provider.state.preferences.copyWith(styles: ['pop'], autoFeed: false),
    );

    expect(generator.calls, 1, reason: '保存不生成');
    expect(provider.state.activeBatchId, activeId);
    expect(provider.state.preferences.styles, ['pop']);
  });

  test('startRadio：用当前推荐替换队列并从指定首起播', () async {
    await enableWithList();

    await provider.startRadio(fromIndex: 1);
    backend.emitFrame(
      _radioSnapshot(current: _track(1), queue: _tracks(0, 3), currentIndex: 1),
    );

    expect(provider.state.status, AiDjStatus.playing);
    expect(backend.lastRequest?.tracks.map((t) => t.title).toList(), [
      'Song 0',
      'Song 1',
      'Song 2',
    ]);
    expect(backend.lastRequest?.startIndex, 1);
    expect(backend.lastRequest?.context?.name, kAiDjContextName);
    expect(provider.state.queuedCount, 2);
    expect(provider.state.recommendations?.items, hasLength(3));
  });

  test('playHistoryBatch：从指定曲目起播，不重排批次也不改 active', () async {
    await enableWithList();
    final batchId = provider.state.activeBatchId!;

    await provider.playHistoryBatch(batchId, startIndex: 2);

    // 队列仍是整批原顺序；起点只决定从第几首开始播。
    expect(backend.lastRequest?.tracks.map((t) => t.title).toList(), [
      'Song 0',
      'Song 1',
      'Song 2',
    ]);
    expect(backend.lastRequest?.startIndex, 2);
    expect(provider.state.activeBatchId, batchId);
    expect(provider.state.recommendations!.items, hasLength(3));

    // 越界起点由接管意图夹取，不抛给播放层。
    await provider.playHistoryBatch(batchId, startIndex: 99);
    expect(backend.lastRequest?.startIndex, 2);
  });

  test('接管意图：起播进入准备态，历史播放保持原状态', () async {
    await enableWithList();
    final batchId = provider.state.activeBatchId!;

    final radio = <(AiDjStatus, bool)>[];
    void recordRadio() =>
        radio.add((provider.state.status, provider.state.queueBusy));
    provider.changes.addListener(recordRadio);
    await provider.startRadio();
    provider.changes.removeListener(recordRadio);

    // 回到 off 再播历史：历史接管不应经过 preparing。
    await provider.stop();
    expect(provider.state.status, AiDjStatus.off);

    final history = <(AiDjStatus, bool)>[];
    void recordHistory() =>
        history.add((provider.state.status, provider.state.queueBusy));
    provider.changes.addListener(recordHistory);
    await provider.playHistoryBatch(batchId);
    provider.changes.removeListener(recordHistory);

    expect(radio, [(AiDjStatus.preparing, true), (AiDjStatus.playing, false)]);
    expect(history, [(AiDjStatus.off, true), (AiDjStatus.playing, false)]);
  });

  test('会话接管：夹取起点、可选准备态与失败状态', () async {
    final facade = FakePlaybackFacade();
    final playback = buildTestPlaybackProvider(facade: facade);
    await playback.preferencesReady;
    final library = LibraryProvider(
      repository: FakeLibraryRepository(),
      playbackProvider: playback,
    );
    var roundResets = 0;
    final session = AiRadioSession(
      playbackProvider: playback,
      libraryProvider: library,
      onSkip: (_) {},
      onRoundReset: () => roundResets++,
    );
    addTearDown(() {
      library.dispose();
      playback.dispose();
    });

    final transition = session.takeOver(
      AiRadioTakeOver(
        items: _batch(0, 3).items,
        startIndex: 99,
        contextName: kAiDjContextName,
        enterPreparing: false,
      ),
    );

    expect(session.queueBusy, isTrue);
    expect(session.status, AiDjStatus.off, reason: '历史口径不进入准备态');
    await transition;

    expect(roundResets, 1);
    expect(session.queueBusy, isFalse);
    expect(session.status, AiDjStatus.playing);
    expect(facade.lastRequest?.startIndex, 2);
    expect(facade.lastRequest?.context?.name, kAiDjContextName);

    // 失败不落 error 时保留接管前状态，互斥位仍要释放。
    facade.playError = StateError('boom');
    final failed = session.takeOver(
      AiRadioTakeOver(
        items: _batch(3, 3).items,
        enterPreparing: false,
        errorOnFailure: false,
      ),
    );
    expect(session.status, AiDjStatus.playing, reason: '失败前不改准备态');
    final failure = await failed;

    expect(failure, isA<AiRadioTakeOverFailure>());
    expect(session.status, AiDjStatus.playing, reason: '失败保留原状态');
    expect(session.queueBusy, isFalse);
  });

  test('接管失败：起播落 error，历史保留原状态', () async {
    await enableWithList();
    final batchId = provider.state.activeBatchId!;
    backend.playError = StateError('boom');

    final transition = provider.startRadio();
    expect(provider.state.status, AiDjStatus.preparing);
    expect(provider.state.queueBusy, isTrue);
    await transition;

    expect(provider.state.status, AiDjStatus.error);
    expect(provider.state.queueBusy, isFalse);
    expect(provider.state.lastError, isNotNull);

    // 历史失败只写 lastError：off 保持不变，互斥位照常释放。
    await provider.stop();
    expect(provider.state.status, AiDjStatus.off);
    await provider.playHistoryBatch(batchId);
    expect(provider.state.status, AiDjStatus.off);
    expect(provider.state.queueBusy, isFalse);
    expect(provider.state.lastError, isNotNull);
  });

  test('enqueueRecommendations：只追加未入队曲目，不重复追加', () async {
    await enableWithList();
    backend.emitFrame(
      _radioSnapshot(
        current: _track(0),
        queue: [_track(0), ..._tracks(100, 10)],
        currentIndex: 0,
      ),
    );

    await provider.enqueueRecommendations();

    expect(backend.lastEnqueued?.map((t) => t.id.id).toList(), ['1', '2']);
    expect(provider.state.queuedCount, 2);

    backend.lastEnqueued = null;
    await provider.enqueueRecommendations();
    expect(backend.lastEnqueued, isNull);
  });

  test('显式生成中仍可从旧列表起播', () async {
    await enableWithList();
    final oldId = provider.state.recommendations!.id;
    final gate = Completer<void>();
    generator
      ..gate = gate
      ..emitProgress = true
      ..batchFactory = () => _batch(10, 3);

    final generating = provider.refreshRecommendations();
    await pumpEventQueue();
    expect(provider.state.isBusy, isTrue);
    expect(provider.progress, isNotNull);

    await provider.startRadio(fromIndex: 1);

    expect(backend.lastRequest?.startIndex, 1);
    expect(provider.state.status, AiDjStatus.playing);
    expect(
      provider.state.recommendations!.id,
      oldId,
      reason: '新批次完成前 active 不变',
    );

    gate.complete();
    await generating;
    expect(provider.state.recommendations!.id, isNot(oldId));
    expect(provider.state.status, AiDjStatus.playing, reason: '生成完成不强切正在播放的队列');
  });

  test('显式生成中仍可把旧列表加入队列', () async {
    await enableWithList();
    final gate = Completer<void>();
    generator
      ..gate = gate
      ..emitProgress = true
      ..batchFactory = () => _batch(10, 3);

    final generating = provider.refreshRecommendations();
    await pumpEventQueue();
    expect(provider.state.isBusy, isTrue);

    await provider.enqueueRecommendations();

    expect(backend.lastEnqueued?.map((t) => t.id.id).toList(), ['0', '1', '2']);

    gate.complete();
    await generating;
    expect(provider.state.isBusy, isFalse);
  });

  test('显式生成中仍可播放历史批次', () async {
    await enableWithList();
    final firstId = provider.state.recommendations!.id;
    generator.batchFactory = () => _batch(10, 3);
    await provider.refreshRecommendations();
    expect(provider.state.recommendations!.id, isNot(firstId));

    final gate = Completer<void>();
    generator
      ..gate = gate
      ..emitProgress = true
      ..batchFactory = () => _batch(20, 3);
    final generating = provider.refreshRecommendations();
    await pumpEventQueue();
    expect(provider.state.isBusy, isTrue);

    await provider.playHistoryBatch(firstId);

    expect(backend.lastRequest?.tracks.first.id.id, '0');
    expect(provider.state.activeBatchId, firstId);
    expect(provider.state.status, AiDjStatus.playing);

    gate.complete();
    await generating;
  });

  test('自动补歌：静默追加队列 + 写历史，不切换 active、不设置进度', () async {
    generator.batchFactory = () => _batch(0, 20);
    await enableWithList(count: 20);
    await startRadio();
    var sawVisibleProgress = false;
    provider.generationState.addListener(() {
      if (provider.generationState.value.progress != null) {
        sawVisibleProgress = true;
      }
    });
    final activeId = provider.state.activeBatchId;
    final activeItems = provider.state.recommendations!.items
        .map((item) => item.track.id.id)
        .toList();

    generator.batchFactory = () => _batch(20, 20);
    backend.emitFrame(
      _radioSnapshot(
        current: _track(16),
        queue: _tracks(0, 20),
        currentIndex: 16,
      ),
    );
    provider.onPlaybackChanged();
    await pumpEventQueue();

    expect(generator.calls, 2);
    expect(backend.lastEnqueued?.first.id.id, '20');
    expect(provider.state.activeBatchId, activeId, reason: '不切换 active');
    expect(
      provider.state.recommendations!.items
          .map((item) => item.track.id.id)
          .toList(),
      activeItems,
    );
    expect(provider.state.historyEntries, hasLength(2));
    expect(provider.state.historyEntries.first.origin, AiDjOrigin.autoFeed);
    expect(provider.progress, isNull);
    expect(sawVisibleProgress, isFalse, reason: '静默补歌不发布可见进度');
    expect(provider.state.isBusy, isFalse);
    expect(provider.state.lastError, isNull);
    expect(provider.state.status, AiDjStatus.playing);
  });

  test('静默补歌去重：生成项都已在队时不重复追加，历史仍补齐', () async {
    generator.batchFactory = () => _batch(0, 20);
    await enableWithList(count: 20);
    await startRadio();
    generator.batchFactory = () => _batch(0, 20);
    backend.lastEnqueued = null;

    backend.emitFrame(
      _radioSnapshot(
        current: _track(18),
        queue: _tracks(0, 20),
        currentIndex: 18,
      ),
    );
    provider.onPlaybackChanged();
    await pumpEventQueue();

    expect(generator.calls, 2);
    expect(backend.lastEnqueued, isNull, reason: '已在队的曲目不再追加');
    expect(provider.state.historyEntries, hasLength(2));
    expect(provider.state.historyEntries.first.origin, AiDjOrigin.autoFeed);
    expect(provider.state.queuedCount, 2, reason: '只算当前之后仍在队的 AI 曲目');
  });

  test('queuedCount 从 live 快照派生：播放推进后递减', () async {
    await enableWithList();
    await provider.startRadio();

    for (var index = 0; index < 4; index++) {
      backend.emitFrame(
        _radioSnapshot(
          current: _track(index),
          queue: _tracks(0, 20),
          currentIndex: index,
        ),
      );
      expect(provider.state.queuedCount, 3 - index);
    }
    expect(provider.state.queuedCount, isZero, reason: '起播的三首都已播过');

    backend.emit(PlaybackSnapshot.empty);
    expect(provider.state.queuedCount, isZero, reason: '播放结束后队列里没有推荐');
  });

  test('恢复的 AI 队列自动接管并在冷启动补水；显式 stop 后不再接管', () async {
    await provider.grantConsent();
    await provider.setEnabled(true);
    provider.dispose();

    backend.emitFrame(
      _radioSnapshot(
        current: _track(18),
        queue: _tracks(0, 20),
        currentIndex: 18,
      ),
    );
    generator.calls = 0;
    generator.batchFactory = () => _batch(20, 20);
    await pumpProvider();
    await pumpEventQueue();

    expect(provider.state.status, AiDjStatus.playing);
    expect(generator.calls, 1, reason: 'init 接管时直接检查低水位');
    expect(provider.state.historyEntries.first.origin, AiDjOrigin.autoFeed);

    await provider.stop();
    expect(provider.state.status, AiDjStatus.off);
    generator.calls = 0;
    provider.onPlaybackChanged();
    await pumpEventQueue();
    expect(generator.calls, 0, reason: '显式停止后恢复队列不再自动接管');
  });

  test('恢复队列注册会话跟踪：切走未达阈值会计入跳过', () async {
    await provider.grantConsent();
    await provider.setEnabled(true);
    provider.dispose();

    backend.emitFrame(
      _radioSnapshot(
        current: _track(0),
        queue: _tracks(0, 20),
        currentIndex: 0,
        position: const Duration(seconds: 10),
      ),
    );
    await pumpProvider();

    expect(provider.state.status, AiDjStatus.playing);
    expect(provider.state.queuedCount, 20);

    provider.onPositionChanged();
    backend.emitFrame(
      _radioSnapshot(
        current: _track(1),
        queue: _tracks(0, 20),
        currentIndex: 1,
      ),
    );
    provider.onPlaybackChanged();
    await pumpEventQueue();

    expect(provider.state.skippedLabels, contains('Song 0 - Artist'));
  });

  test('自动补歌关闭 / 非 AI 队列时不触发', () async {
    await enableWithList();
    await startRadio();
    await provider.setAutoFeed(false);

    backend.emitFrame(
      _radioSnapshot(
        current: _track(18),
        queue: _tracks(0, 20),
        currentIndex: 18,
      ),
    );
    provider.onPlaybackChanged();
    await pumpEventQueue();
    expect(generator.calls, 1);

    await provider.setAutoFeed(true);
    backend.emitFrame(
      _radioSnapshot(
        current: _track(18),
        queue: _tracks(0, 20),
        currentIndex: 18,
        contextName: '我的收藏',
      ),
    );
    provider.onPlaybackChanged();
    await pumpEventQueue();
    expect(generator.calls, 1);
    expect(provider.state.status, AiDjStatus.off);
  });

  test('偏好保存关闭自动补歌会取消在途静默任务；重新打开清除停止态', () async {
    await enableWithList();
    await startRadio();
    final gate = Completer<void>();
    generator.gate = gate;
    generator.batchFactory = () => _batch(20, 3);

    backend.emitFrame(
      _radioSnapshot(
        current: _track(18),
        queue: _tracks(0, 20),
        currentIndex: 18,
      ),
    );
    provider.onPlaybackChanged();
    await pumpEventQueue();
    expect(generator.calls, 2);

    await provider.savePreferences(
      provider.state.preferences.copyWith(autoFeed: false),
    );
    gate.complete();
    await pumpEventQueue();
    expect(backend.lastEnqueued, isNull, reason: '关闭后取消在途静默批次');
    expect(provider.state.preferences.autoFeed, isFalse);

    // 连续失败进入停止态后，用偏好保存重新打开应清除停止态。
    generator.gate = null;
    generator.error = StateError('boom');
    await provider.savePreferences(
      provider.state.preferences.copyWith(autoFeed: true),
    );
    for (var i = 0; i < 3; i++) {
      backend.emitFrame(
        _radioSnapshot(
          current: _track(18),
          queue: _tracks(0, 20),
          currentIndex: 18,
        ),
      );
      provider.onPlaybackChanged();
      await pumpEventQueue();
    }
    expect(provider.state.autoFeedHalted, isTrue);

    await provider.savePreferences(
      provider.state.preferences.copyWith(autoFeed: false),
    );
    await provider.savePreferences(
      provider.state.preferences.copyWith(autoFeed: true),
    );

    expect(provider.state.autoFeedHalted, isFalse);
    expect(provider.state.autoFeedFailures, 0);
    expect(provider.state.autoFeedError, isNull);
  });

  test('自动补歌入队后被取消：仍补齐历史 / 队列计数 / 会话跟踪', () async {
    final gated = _GatedEnqueueFacade();
    provider.dispose();
    libraryProvider.dispose();
    playbackProvider.dispose();
    backend = gated;
    playbackProvider = buildTestPlaybackProvider(facade: gated);
    await playbackProvider.preferencesReady;
    libraryProvider = LibraryProvider(
      repository: FakeLibraryRepository(),
      playbackProvider: playbackProvider,
    );
    await pumpProvider();

    await enableWithList();
    await startRadio();
    generator.batchFactory = () => _batch(20, 20);
    final gate = Completer<void>();
    gated.enqueueGate = gate;

    backend.emitFrame(
      _radioSnapshot(
        current: _track(18),
        queue: _tracks(0, 20),
        currentIndex: 18,
      ),
    );
    provider.onPlaybackChanged();
    await pumpEventQueue();
    expect(generator.calls, 2);
    expect(provider.state.historyEntries, hasLength(1));

    // 入队已经发生，但尚未完成；此时显式关闭自动补歌取消静默任务。
    await provider.savePreferences(
      provider.state.preferences.copyWith(autoFeed: false),
    );
    gate.complete();
    await pumpEventQueue();

    expect(provider.state.historyEntries, hasLength(2));
    expect(provider.state.historyEntries.first.origin, AiDjOrigin.autoFeed);
    expect(
      provider.state.queuedCount,
      20,
      reason: '只算当前之后仍在队的 AI 曲目：起播的 3 首已播过，不随旧计数漂移',
    );
  });

  test('releaseMemory：清掉最近发送 / 原文预览，保留 active 与配置', () async {
    generator.batchFactory = () => _batch(0, 3).copyWith(
      prompt: const AiPrompt(
        systemPrompt: 'visible-system',
        userPrompt: 'visible-user',
      ),
      rawResponse: 'visible-raw',
    );
    await enableWithList();
    final activeId = provider.state.activeBatchId;
    expect(provider.state.lastSentPrompt, isNotNull);
    expect(provider.state.lastRawResponse, 'visible-raw');

    provider.releaseMemory();

    expect(provider.state.lastSentPrompt, isNull);
    expect(provider.state.lastRawResponse, isNull);
    expect(provider.state.activeBatchId, activeId);
    expect(provider.state.recommendations?.items, hasLength(3));
    expect(provider.state.hasConfig, isTrue);
  });

  test('静默自动补歌不改写可见的「上次发送 / 上次返回」', () async {
    generator.batchFactory = () => _batch(0, 3).copyWith(
      prompt: const AiPrompt(
        systemPrompt: 'visible-system',
        userPrompt: 'visible-user',
      ),
      rawResponse: 'visible-raw',
    );
    await enableWithList();
    final sent = provider.state.lastSentPrompt;
    final raw = provider.state.lastRawResponse;
    expect(sent, isNotNull);
    expect(raw, 'visible-raw');

    await startRadio();
    generator.batchFactory = () => _batch(20, 3).copyWith(
      prompt: const AiPrompt(
        systemPrompt: 'silent-system',
        userPrompt: 'silent-user',
      ),
      rawResponse: 'silent-raw',
    );
    backend.emitFrame(
      _radioSnapshot(
        current: _track(18),
        queue: _tracks(0, 20),
        currentIndex: 18,
      ),
    );
    provider.onPlaybackChanged();
    await pumpEventQueue();

    expect(provider.state.historyEntries.first.origin, AiDjOrigin.autoFeed);
    expect(provider.state.lastSentPrompt, same(sent));
    expect(provider.state.lastRawResponse, raw);
  });

  test('自动补歌完成时队列已播完：从新追加的第一首续播', () async {
    generator.batchFactory = () => _batch(0, 6);
    await enableWithList(count: 6);
    await startRadio();
    final gate = Completer<void>();
    generator.gate = gate;
    generator.batchFactory = () => _batch(6, 6);

    backend.emitFrame(
      _radioSnapshot(current: _track(5), queue: _tracks(0, 6), currentIndex: 5),
    );
    provider.onPlaybackChanged();
    await pumpEventQueue();
    expect(generator.calls, 2);

    // 生成期间队列播完。
    backend.emitFrame(
      _radioSnapshot(
        current: _track(5),
        queue: _tracks(0, 6),
        currentIndex: 5,
        isPlaying: false,
        position: const Duration(seconds: 100),
      ),
    );
    gate.complete();
    await pumpEventQueue();

    expect(
      backend.calls.any((call) => call.startsWith('playQueueIndex:')),
      isTrue,
    );
    expect(provider.state.status, AiDjStatus.playing);
    expect(provider.state.activeBatchId, provider.state.historyEntries.last.id);
    expect(provider.progress, isNull);
  });

  test('未解析项重新找一次：不重新生成，合并结果并更新历史计数', () async {
    await enableWithList();
    final activeId = provider.state.activeBatchId;
    expect(provider.state.recommendations!.unresolved, hasLength(1));

    generator.unresolvedFactory = (batch) => batch.copyWith(
      items: [
        ...batch.items,
        ResolvedRecommendation(
          source: const AiRecommendation(
            title: 'Ghost',
            artist: 'X',
            reason: '补回',
          ),
          track: _track(77),
          sourceName: '网易音乐',
        ),
      ],
      unresolved: const [],
    );

    await provider.retryUnresolved();

    expect(generator.unresolvedCalls, 1);
    expect(generator.calls, 1, reason: '不重新调 LLM');
    expect(provider.state.activeBatchId, activeId);
    expect(provider.state.recommendations!.unresolved, isEmpty);
    expect(provider.state.recommendations!.items.last.track.id.id, '77');
    expect(provider.state.historyEntries.single.unresolvedCount, 0);
    expect(provider.progress, isNull);
  });

  test('历史：功能关闭时播放这批按普通队列，不启动自动补歌', () async {
    await enableWithList();
    final firstId = provider.state.activeBatchId!;
    await provider.setEnabled(false);

    await provider.playHistoryBatch(firstId);

    expect(provider.state.status, AiDjStatus.off);
    expect(provider.state.enabled, isFalse);
    expect(backend.lastRequest?.context, isNull);
    expect(backend.lastRequest?.tracks, hasLength(3));
  });

  test('自动补歌连续 3 次失败停止，不打断播放、不写主错误', () async {
    await enableWithList();
    await startRadio();
    final activeId = provider.state.activeBatchId;
    generator.error = StateError('boom');

    for (var i = 0; i < 3; i++) {
      backend.emitFrame(
        _radioSnapshot(
          current: _track(18),
          queue: _tracks(0, 20),
          currentIndex: 18,
        ),
      );
      provider.onPlaybackChanged();
      await pumpEventQueue();
    }

    expect(provider.state.autoFeedHalted, isTrue);
    expect(provider.state.autoFeedFailures, 3);
    expect(provider.state.autoFeedError, isNotNull);
    expect(provider.state.lastError, isNull, reason: '静默失败不写显式错误');
    expect(provider.state.status, AiDjStatus.playing);
    expect(provider.state.activeBatchId, activeId);
    expect(backend.lastEnqueued, isNull);

    generator.calls = 0;
    backend.emitFrame(
      _radioSnapshot(
        current: _track(18),
        queue: _tracks(0, 20),
        currentIndex: 18,
      ),
    );
    provider.onPlaybackChanged();
    await pumpEventQueue();
    expect(generator.calls, 0, reason: '停止后不再自动补歌');
  });

  test('显式生成优先：取消在途静默补歌，静默结果不追加', () async {
    await enableWithList();
    await startRadio();
    final gate = Completer<void>();
    generator.gate = gate;
    generator.batchFactory = () => _batch(20, 3);

    backend.emitFrame(
      _radioSnapshot(
        current: _track(18),
        queue: _tracks(0, 20),
        currentIndex: 18,
      ),
    );
    provider.onPlaybackChanged();
    await pumpEventQueue();
    expect(generator.calls, 2);

    generator.gate = null;
    generator.batchFactory = () => _batch(50, 60);
    await provider.refreshRecommendations();
    gate.complete();
    await pumpEventQueue();

    expect(provider.state.recommendations!.items.first.track.id.id, '50');
    expect(backend.lastEnqueued, isNull, reason: '被取消的静默批次不追加');
  });

  test('手动「补一批到队尾」：追加且写 manualFeed，不切换 active', () async {
    await enableWithList();
    await startRadio();
    final activeId = provider.state.activeBatchId;

    generator.batchFactory = () => _batch(30, 3);
    await provider.feedMore();

    expect(backend.lastEnqueued?.map((t) => t.id.id).toList(), [
      '30',
      '31',
      '32',
    ]);
    expect(provider.state.activeBatchId, activeId);
    expect(provider.state.historyEntries.first.origin, AiDjOrigin.manualFeed);
    expect(provider.progress, isNull);
    expect(provider.state.status, AiDjStatus.playing);
  });

  test('换一首：原位替换列表项；已在队列则跟随替换', () async {
    await enableWithList();
    await startRadio();

    generator.batchFactory = () => _batch(7, 1);
    await provider.replaceRecommendation(0);

    expect(provider.state.recommendations?.items[0].track.id.id, '7');
    expect(generator.lastCount, 1);
    expect(
      generator.lastExcluded,
      hasLength(4),
      reason: '排除当前列表 3 首 + 未解析项 1 首',
    );
    expect(backend.calls, contains('replaceQueueTrack:wy:0'));
  });

  test('不感兴趣跨重启保留；撤销时移除', () async {
    await enableWithList();
    final uri = provider.state.recommendations!.items[1].track.id.uri;

    await provider.markNotInterested(uri);
    expect(
      provider.state.recommendations?.items.map((i) => i.track.id.id).toList(),
      ['0', '2'],
    );
    expect(provider.state.rememberedSkippedLabels, contains('Song 1 - Artist'));

    await provider.undoNotInterested(uri);
    expect(
      provider.state.rememberedSkippedLabels,
      isNot(contains('Song 1 - Artist')),
    );

    // 再次标记后重启：长期记忆仍在。
    await provider.markNotInterested(uri);
    provider.dispose();
    await pumpProvider();
    expect(provider.state.rememberedSkippedLabels, contains('Song 1 - Artist'));

    generator.batchFactory = () => _batch(10, 3);
    await provider.refreshRecommendations();
    expect(generator.lastSkipped, contains('Song 1 - Artist'));
  });

  test('预览提示词只读：不写喜欢反馈、不标记已回流', () async {
    await enableWithList();
    await startRadio();
    await libraryProvider.toggleFavoriteTrack(_track(0));

    await provider.previewPrompt();

    expect(generator.lastPreviewLiked, contains('Song 0 - Artist'));
    expect(provider.state.likedLabels, isEmpty);
    expect(provider.state.rememberedLikedLabels, isEmpty);

    generator.batchFactory = () => _batch(9, 3);
    await provider.refreshRecommendations();

    expect(provider.state.rememberedLikedLabels, contains('Song 0 - Artist'));
  });

  test('预览的喜欢标签顺序与实际请求一致（长期记忆 + 新收藏）', () async {
    generator.promptForLiked = (liked) => 'LIKED:${liked.join('|')}';
    await enableWithList();
    await startRadio();

    // 第一轮收藏 → 写入长期记忆。
    await libraryProvider.toggleFavoriteTrack(_track(0));
    generator.batchFactory = () => _batch(9, 3);
    await provider.refreshRecommendations();

    // 本轮再收藏一首：预览不能提交，但顺序必须与真正发送一致。
    await libraryProvider.toggleFavoriteTrack(_track(1));
    final preview = await provider.previewPrompt();
    expect(preview, isNotNull);

    generator.batchFactory = () =>
        _batch(20, 3).copyWith(prompt: generator.lastActualPrompt);
    await provider.refreshRecommendations();

    expect(generator.lastLiked, ['Song 0 - Artist', 'Song 1 - Artist']);
    expect(provider.state.lastSentPrompt!.userPrompt, preview!.userPrompt);
  });

  test('上一批与未解析项进入 [本批排除]，预览与实际请求一致', () async {
    await enableWithList();
    final preview = await provider.previewPrompt();

    expect(preview, isNotNull);
    expect(generator.lastPreviewExcluded, contains('Song 0 - Artist'));
    expect(generator.lastPreviewExcluded, contains('Ghost - X'));

    generator.batchFactory = () => _batch(9, 3);
    await provider.refreshRecommendations();

    expect(generator.lastExcluded, containsAll(generator.lastPreviewExcluded));
    expect(generator.lastExcludedKeys, isNotEmpty);
  });

  test('喜欢回流并跨重启保留', () async {
    await enableWithList();
    await startRadio();
    await libraryProvider.toggleFavoriteTrack(_track(0));

    generator.batchFactory = () => _batch(9, 3);
    await provider.refreshRecommendations();

    expect(generator.lastLiked, contains('Song 0 - Artist'));
    expect(provider.state.rememberedLikedLabels, contains('Song 0 - Artist'));

    provider.dispose();
    await pumpProvider();
    expect(provider.state.rememberedLikedLabels, contains('Song 0 - Artist'));
  });

  test('种子：加入后进入下一批 prompt，成功后消费并持久化', () async {
    await enableWithList();
    await provider.addSeed('晴天 - 周杰伦');
    expect(provider.state.seeds, ['晴天 - 周杰伦']);

    generator.batchFactory = () => _batch(10, 3);
    await provider.refreshRecommendations();

    expect(generator.lastPreferences!.seeds, ['晴天 - 周杰伦']);
    expect(provider.state.seeds, isEmpty);

    provider.dispose();
    await pumpProvider();
    expect(provider.state.seeds, isEmpty);
  });

  test('清空 AI 记忆', () async {
    await enableWithList();
    final uri = provider.state.recommendations!.items.first.track.id.uri;
    await provider.markNotInterested(uri);
    await provider.addSeed('某歌 - 某人');

    await provider.clearFeedbackMemory();

    expect(provider.state.rememberedSkippedLabels, isEmpty);
    expect(provider.state.seeds, isEmpty);
    expect(provider.state.notInterestedItems, hasLength(1), reason: '已移出列表不回插');
  });

  test('历史：删除 active 回退最近一批；删除最后一批清空', () async {
    await enableWithList();
    generator.batchFactory = () => _batch(10, 3);
    await provider.refreshRecommendations();
    final firstId = provider.state.historyEntries.last.id;
    final activeId = provider.state.activeBatchId!;

    await provider.deleteHistoryBatch(activeId);

    expect(provider.state.activeBatchId, firstId);
    expect(provider.state.historyEntries.map((entry) => entry.id), [firstId]);

    await provider.deleteHistoryBatch(firstId);
    expect(provider.state.recommendations, isNull);
    expect(provider.state.historyEntries, isEmpty);
  });

  test('历史：播放这批强制替换队列并切换 active；加入队列不切换', () async {
    await enableWithList();
    final firstId = provider.state.activeBatchId!;
    generator.batchFactory = () => _batch(10, 3);
    await provider.refreshRecommendations();
    final secondId = provider.state.activeBatchId!;

    await provider.enqueueHistoryBatch(firstId);
    expect(provider.state.activeBatchId, secondId);
    expect(backend.lastEnqueued?.first.id.id, '0');

    await provider.playHistoryBatch(firstId);
    expect(provider.state.activeBatchId, firstId);
    expect(backend.lastRequest?.tracks.map((t) => t.id.id).toList(), [
      '0',
      '1',
      '2',
    ]);
  });

  test('切换当前批次清空撤销栈：旧批次撤销不会污染新批次', () async {
    await enableWithList();
    final firstId = provider.state.activeBatchId!;
    generator.batchFactory = () => _batch(10, 3);
    await provider.refreshRecommendations();

    final staleUri = provider.state.recommendations!.items.first.track.id.uri;
    await provider.markNotInterested(staleUri);
    expect(provider.state.notInterestedItems, hasLength(1));

    var staleSeen = false;
    void listener() {
      if (provider.state.activeBatchId == firstId &&
          provider.state.notInterestedItems.isNotEmpty) {
        staleSeen = true;
      }
    }

    provider.changes.addListener(listener);
    await provider.setActiveBatch(firstId);
    provider.changes.removeListener(listener);
    expect(staleSeen, isFalse);
    expect(provider.state.notInterestedItems, isEmpty);

    await provider.undoNotInterested(staleUri);
    expect(
      provider.state.recommendations!.items.map((item) => item.track.id.id),
      ['0', '1', '2'],
    );
  });

  test('删除 active 清空撤销栈：通知前已移除旧撤销项', () async {
    await enableWithList();
    final firstId = provider.state.activeBatchId!;
    generator.batchFactory = () => _batch(10, 3);
    await provider.refreshRecommendations();
    final secondId = provider.state.activeBatchId!;
    final staleUri = provider.state.recommendations!.items.first.track.id.uri;
    await provider.markNotInterested(staleUri);
    expect(provider.state.notInterestedItems, hasLength(1));

    var staleSeen = false;
    void listener() {
      if (provider.state.activeBatchId == firstId &&
          provider.state.notInterestedItems.isNotEmpty) {
        staleSeen = true;
      }
    }

    provider.changes.addListener(listener);
    await provider.deleteHistoryBatch(secondId);
    provider.changes.removeListener(listener);

    expect(provider.state.activeBatchId, firstId);
    expect(provider.state.notInterestedItems, isEmpty);
    expect(staleSeen, isFalse);
  });

  test('换一批清空撤销栈：通知前已移除旧撤销项', () async {
    await enableWithList();
    final oldId = provider.state.activeBatchId!;
    final staleUri = provider.state.recommendations!.items.first.track.id.uri;
    await provider.markNotInterested(staleUri);
    expect(provider.state.notInterestedItems, hasLength(1));

    generator.batchFactory = () => _batch(10, 3);
    var staleSeen = false;
    void listener() {
      if (provider.state.activeBatchId != oldId &&
          provider.state.notInterestedItems.isNotEmpty) {
        staleSeen = true;
      }
    }

    provider.changes.addListener(listener);
    await provider.refreshRecommendations();
    provider.changes.removeListener(listener);

    expect(provider.state.notInterestedItems, isEmpty);
    expect(staleSeen, isFalse);
  });

  test('历史：设为当前只切换浏览列表，不动队列', () async {
    await enableWithList();
    final firstId = provider.state.activeBatchId!;
    generator.batchFactory = () => _batch(10, 3);
    await provider.refreshRecommendations();
    backend.calls.clear();

    await provider.setActiveBatch(firstId);

    expect(provider.state.activeBatchId, firstId);
    expect(backend.calls, isEmpty);
  });

  test('历史切换只通知一次', () async {
    await enableWithList();
    final firstId = provider.state.activeBatchId!;
    generator.batchFactory = () => _batch(10, 3);
    await provider.refreshRecommendations();

    var notifications = 0;
    provider.changes.addListener(() => notifications++);
    await provider.setActiveBatch(firstId);

    expect(notifications, 1);
  });

  test('删除 / 清空失败不通知且保留内存状态', () async {
    provider.dispose();
    final failingDir = Directory.systemTemp.createTempSync('molia-ai-failing-');
    addTearDown(() {
      if (failingDir.existsSync()) failingDir.deleteSync(recursive: true);
    });
    await pumpProvider(recommendationStore: _FailingHistoryStore(failingDir));
    await enableWithList();
    final activeId = provider.state.activeBatchId;
    var notifications = 0;
    provider.changes.addListener(() => notifications++);

    await provider.deleteHistoryBatch(activeId!);
    expect(notifications, 0);
    expect(provider.state.activeBatchId, activeId);
    expect(provider.state.historyEntries, hasLength(1));

    await provider.clearHistory();
    expect(notifications, 0);
    expect(provider.state.activeBatchId, activeId);
    expect(provider.state.historyEntries, hasLength(1));
  });

  test('清空历史保留 active', () async {
    await enableWithList();
    final activeId = provider.state.activeBatchId!;
    generator.batchFactory = () => _batch(10, 3);
    await provider.refreshRecommendations();
    final newActiveId = provider.state.activeBatchId!;

    await provider.clearHistory();

    expect(provider.state.activeBatchId, newActiveId);
    expect(provider.state.historyEntries, hasLength(1));
    expect(provider.state.historyEntries.single.id, newActiveId);
    expect(activeId, isNot(newActiveId));
  });

  test('跳过判定回流：未达有效阈值被切走 → 记入本轮反馈', () async {
    generator.batchFactory = () => _batch(0, 1);
    await enableWithList(count: 1);
    await startRadio();
    // startRadio 用 20 首队列会触发自动补歌；换成长队列避免干扰。
    backend.emitFrame(
      _radioSnapshot(
        current: _track(0),
        queue: [_track(0), _track(99), ..._tracks(200, 18)],
        currentIndex: 0,
        position: const Duration(seconds: 10),
      ),
    );
    provider.onPlaybackChanged();
    provider.onPositionChanged();

    backend.emitFrame(
      _radioSnapshot(
        current: _track(99),
        queue: [_track(0), _track(99), ..._tracks(200, 18)],
        currentIndex: 1,
      ),
    );
    provider.onPlaybackChanged();
    await pumpEventQueue();

    expect(provider.state.skippedLabels, ['Song 0 - Artist']);
  });

  test('显式生成进度走独立 ValueListenable：分片不触发聚合通知', () async {
    generator.emitProgress = true;
    final gate = Completer<void>();
    generator.gate = gate;
    await provider.grantConsent();

    final phases = <AiDjPhase>[];
    provider.generationState.addListener(() {
      final progress = provider.generationState.value.progress;
      if (progress != null) phases.add(progress.phase);
    });
    var notifications = 0;
    provider.changes.addListener(() => notifications++);

    final future = provider.refreshRecommendations();
    await pumpEventQueue();
    expect(provider.state.isBusy, isTrue);
    expect(notifications, 1, reason: '忙碌位开始只发一次聚合通知');

    gate.complete();
    await future;

    expect(
      phases,
      containsAllInOrder([
        AiDjPhase.profile,
        AiDjPhase.model,
        AiDjPhase.resolving,
      ]),
    );
    expect(notifications, 2, reason: '结束时再发一次；进度分片数量不影响聚合通知');
    expect(provider.progress, isNull);
    expect(provider.generationState.value.progress, isNull);
  });

  test('取消显式生成：晚到结果丢弃，不写错误、不动列表', () async {
    await enableWithList();
    final activeId = provider.state.activeBatchId;
    final historyCount = provider.state.historyEntries.length;
    final gate = Completer<void>();
    generator.gate = gate;
    generator.batchFactory = () => _batch(50, 3);

    final future = provider.refreshRecommendations();
    await pumpEventQueue();
    expect(provider.state.isBusy, isTrue);
    expect(provider.progress, isNotNull);

    provider.cancelGeneration();
    expect(provider.state.isBusy, isFalse);
    expect(provider.progress, isNull);

    gate.complete();
    await future;

    expect(provider.state.activeBatchId, activeId);
    expect(provider.state.historyEntries, hasLength(historyCount));
    expect(provider.state.lastError, isNull);
    expect(provider.state.recommendations!.items.first.track.id.id, '0');
  });

  test('取消重找未解析：晚到结果不覆盖当前批', () async {
    await enableWithList();
    final gate = Completer<void>();
    generator.unresolvedGate = gate;
    generator.unresolvedFactory = (batch) =>
        batch.copyWith(unresolved: const []);

    final future = provider.retryUnresolved();
    await pumpEventQueue();
    expect(provider.progress?.phase, AiDjPhase.resolving);

    provider.cancelGeneration();
    gate.complete();
    await future;

    expect(provider.state.recommendations!.unresolved, hasLength(1));
    expect(provider.state.lastError, isNull);
    expect(provider.state.isBusy, isFalse);
    expect(provider.progress, isNull);
  });

  test('取消显式生成不影响「换一首」', () async {
    await enableWithList();
    final uri = provider.state.recommendations!.items.first.track.id.uri;
    final gate = Completer<void>();
    generator.gate = gate;
    generator.batchFactory = () => _batch(7, 1);

    final future = provider.replaceRecommendation(0);
    await pumpEventQueue();
    expect(provider.state.isReplacing(uri), isTrue);
    expect(provider.state.isBusy, isFalse, reason: '换一首不占显式忙碌位');

    provider.cancelGeneration();
    expect(provider.state.isReplacing(uri), isTrue, reason: '换一首本来就不接受取消');

    gate.complete();
    await future;

    expect(provider.state.recommendations!.items.first.track.id.id, '7');
    expect(provider.state.isReplacing(uri), isFalse);
    expect(provider.state.lastError, isNull);
  });

  test('换一首与显式生成并行：换一首结束不清掉生成忙碌位', () async {
    await enableWithList();
    final uri = provider.state.recommendations!.items.first.track.id.uri;
    final replaceGate = Completer<void>();
    generator.gate = replaceGate;
    final replaceFuture = provider.replaceRecommendation(0);
    await pumpEventQueue();
    expect(provider.state.isReplacing(uri), isTrue);

    final explicitGate = Completer<void>();
    generator.gate = explicitGate;
    final refreshFuture = provider.refreshRecommendations();
    await pumpEventQueue();
    expect(provider.state.isBusy, isTrue);

    replaceGate.complete();
    await replaceFuture;
    expect(provider.state.isReplacing(uri), isFalse);
    expect(provider.state.isBusy, isTrue, reason: '显式生成仍在进行');

    explicitGate.complete();
    await refreshFuture;
    expect(provider.state.isBusy, isFalse);
  });

  test('换一首失败：写 lastError，不动列表', () async {
    await enableWithList();
    final before = provider.state.recommendations!.items
        .map((item) => item.track.id.id)
        .toList();
    generator.error = StateError('boom');

    await provider.replaceRecommendation(0);

    expect(provider.state.lastError, isNotNull);
    expect(
      provider.state.recommendations!.items
          .map((item) => item.track.id.id)
          .toList(),
      before,
    );
    expect(
      provider.state.isReplacing(
        provider.state.recommendations!.items.first.track.id.uri,
      ),
      isFalse,
    );
  });

  test('取消后下一次显式生成仍能正常提交（旧 epoch 不污染）', () async {
    await provider.grantConsent();
    final firstGate = Completer<void>();
    generator.gate = firstGate;
    final first = provider.refreshRecommendations();
    await pumpEventQueue();

    provider.cancelGeneration();
    firstGate.complete();
    await first;
    expect(provider.state.recommendations, isNull);

    generator.gate = null;
    generator.batchFactory = () => _batch(10, 3);
    await provider.refreshRecommendations();

    expect(provider.state.recommendations!.items.first.track.id.id, '10');
    expect(provider.state.lastError, isNull);
    expect(provider.state.isBusy, isFalse);
  });

  test('生成失败：记录错误且不自动重试', () async {
    await provider.grantConsent();
    generator.error = StateError('boom');
    await provider.setEnabled(true);

    expect(provider.state.recommendations, isNull);
    expect(provider.state.lastError, isNotNull);
    expect(generator.calls, 1);

    await provider.ensureRecommendations();
    expect(generator.calls, 1);
  });

  test('显式生成空批次 = 失败：不写历史、不切换 active', () async {
    await provider.grantConsent();
    generator.batchFactory = () =>
        AiDjBatch(items: const [], generatedAt: DateTime.now());

    await provider.refreshRecommendations();

    expect(provider.state.recommendations, isNull);
    expect(provider.state.historyEntries, isEmpty);
    expect(provider.state.lastError?.l10nKey, 'aiDjNothingResolved');
  });

  test('换一首空批次 = 失败：保留原列表并写 lastError', () async {
    await enableWithList();
    final before = provider.state.recommendations!.items
        .map((item) => item.track.id.id)
        .toList();
    final uri = provider.state.recommendations!.items.first.track.id.uri;
    generator.batchFactory = () =>
        AiDjBatch(items: const [], generatedAt: DateTime.now());

    await provider.replaceRecommendation(0);

    expect(provider.state.lastError?.l10nKey, 'aiDjNothingResolved');
    expect(
      provider.state.recommendations!.items
          .map((item) => item.track.id.id)
          .toList(),
      before,
    );
    expect(provider.state.isReplacing(uri), isFalse);
  });

  test('启动时恢复持久化的当前推荐与历史（raw 原样）', () async {
    await enableWithList();
    final activeId = provider.state.activeBatchId;
    generator.batchFactory = () => _batch(10, 3);
    await provider.refreshRecommendations();

    provider.dispose();
    await pumpProvider();

    expect(provider.state.recommendations, isNotNull);
    expect(provider.state.recommendations!.id, isNot(activeId));
    expect(provider.state.historyEntries, hasLength(2));
    expect(provider.state.recommendations!.items.first.track.title, 'Song 10');
  });

  test('startRadio 无列表且无配置 → 不播放（保持现状）', () async {
    provider.dispose();
    await pumpProvider(withConfig: false);
    await provider.setEnabled(true);

    await provider.startRadio();

    expect(backend.calls, isEmpty);
    expect(provider.state.recommendations, isNull);
  });

  test('快照桥：UI watch 读快照，命令走控制器，通知即时镜像', () async {
    final scope = ProviderTestScope()..put<AiDjProvider>(provider);
    // 保持订阅，确认控制器命令后的聚合通知会重建快照。
    final subscription = scope.container.listen(aiDjProvider, (_, _) {});
    addTearDown(subscription.close);

    expect(scope.container.read(aiDjProvider).consentGranted, isFalse);
    expect(scope.container.read(aiDjControllerProvider), same(provider));

    await scope.container.read(aiDjControllerProvider).grantConsent();

    expect(provider.state.consentGranted, isTrue);
    expect(scope.container.read(aiDjProvider).consentGranted, isTrue);
  });
  test('attachPlayback 订阅随 dispose 摘除，disposed 回调早退', () async {
    provider.attachPlayback(playbackProvider);
    provider.dispose();

    backend.emitFrame(
      _radioSnapshot(current: _track(0), queue: _tracks(0, 5), currentIndex: 0),
    );
    provider.onPlaybackChanged();
    provider.onPositionChanged();
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(provider.state.status, AiDjStatus.off);
  });
}

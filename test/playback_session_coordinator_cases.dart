/// 播放会话协调者：三阶段状态机（idle → restored → live → idle）、恢复期命令
/// 路由、恢复态与 live 的交接、以及「PlaybackSessionStore 唯一写者」的落盘
/// 口径（动作落盘、无周期写、flush 可 await）。
///
/// 假播放引擎 + 记录型假 store：断言只经公开接口（displaySnapshot /
/// liveSnapshot / phase / 命令路由结果 / position / livePosition）与注入的假入口，
/// 不读私有字段。
library;

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molia/domain/ports/playback_facade.dart';
import 'package:molia/data/playback_session_repository.dart';
import 'package:molia/data/settings/settings_access.dart';
import 'package:molia/data/settings/settings_keys.dart';
import 'package:molia/data/settings/settings_registry.dart';
import 'package:molia/domain/models/failure.dart';
import 'package:molia/domain/models/playback.dart';
import 'package:molia/domain/models/track.dart';
import 'package:molia/domain/models/play_mode.dart';
import 'package:molia/playback/playback_power_policy.dart';
import 'package:molia/playback/playback_session_coordinator.dart';
import 'package:molia/services/playback_session_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';
import 'support/memory_database.dart';
import 'support/settings_test_support.dart';

Track _track(String id) => Track(
  id: TrackId('fake', id),
  title: 'Title $id',
  artists: [Artist(name: 'Artist $id')],
  album: 'Album $id',
  duration: const Duration(seconds: 30),
  origin: TrackOrigin.lx,
  payload: {'songmid': 'mid_$id'},
);

/// 真实播放的一帧状态（快照 + 独立进度，与真实引擎同构）。
TestPlaybackFrame _live(
  Track current, {
  List<Track>? queue,
  int index = 0,
  bool playing = true,
  Duration position = Duration.zero,
  PlayMode mode = PlayMode.sequential,
  PlaybackContext? context,
}) {
  final tracks = queue ?? [current];
  final snapshot = PlaybackSnapshot(
    current: current,
    queue: tracks,
    currentIndex: index,
    next: index + 1 < tracks.length ? tracks[index + 1] : null,
    previous: index > 0 ? tracks[index - 1] : null,
    previousOfPrevious: index > 1 ? tracks[index - 2] : null,
    upNext: index >= 0 ? tracks.sublist(index + 1) : const [],
    isPlaying: playing,
    duration: current.duration ?? Duration.zero,
    mode: mode,
    context: context,
  );
  return (snapshot: snapshot, position: position);
}

/// 恢复态 shuffle 快照应是一份完整的本轮排列：
/// next 非空且不是当前曲目，upNext 覆盖其余全部曲目，真实下标去重后与
/// 当前下标构成 `0..length-1` 的排列。
void _expectCompleteShuffleRound(PlaybackSnapshot restored) {
  final length = restored.queue.length;
  expect(restored.next, isNotNull);
  expect(restored.next!.id, isNot(restored.current!.id));
  expect(restored.upNext, hasLength(length - 1));
  expect(restored.upNextIndices, hasLength(length - 1));
  expect(
    restored.upNext.map((track) => track.id).toSet(),
    hasLength(length - 1),
  );
  expect(restored.next!.id, restored.upNext.first.id);
  for (var i = 0; i < restored.upNext.length; i++) {
    final queueIndex = restored.upNextIndices[i];
    expect(restored.upNext[i].id, restored.queue[queueIndex].id);
  }
  final order = [restored.currentIndex, ...restored.upNextIndices];
  expect(order.toSet(), {for (var i = 0; i < length; i++) i});
}

/// 记录写入口径的假 store（[persist] 为 true 时同时写真实存储，
/// 用于验证 clear 与在途写入的先后）。
class _RecordingSessionStore extends PlaybackSessionStore {
  _RecordingSessionStore({
    this.persist = false,
    super.repository,
    super.clock,
    this.notifySavedOnOverride = false,
  });

  final bool persist;

  /// 非持久化替身是否在 `save` 时同步触发 [onSaved]，用于断言 onSaved 副作用。
  final bool notifySavedOnOverride;

  /// 写请求调用顺序（save / savePosition / clear）。
  final List<String> calls = [];

  /// 提交落盘的会话（payload / cursor 由 store 决定）。
  final List<PlaybackSession> saves = [];

  /// 进度直写入口（协调者不调用；保留用于断言“没有周期写”）。
  final List<int> positions = [];

  @override
  Future<void> save(PlaybackSession session) {
    calls.add('save');
    saves.add(session);
    if (!persist) {
      if (notifySavedOnOverride) onSaved?.call();
      return Future<void>.value();
    }
    return super.save(session);
  }

  @override
  Future<void> savePosition(int positionMs) {
    calls.add('savePosition');
    positions.add(positionMs);
    return persist ? super.savePosition(positionMs) : Future<void>.value();
  }

  @override
  Future<void> saveRaw(Map<String, dynamic> raw) {
    calls.add('saveRaw');
    return persist ? super.saveRaw(raw) : Future<void>.value();
  }

  @override
  Future<void> clear() {
    calls.add('clear');
    return persist ? super.clear() : Future<void>.value();
  }
}

/// 统计整份 payload 写入次数的真实仓库（验证批量补图只产生一次 MB 级写）。
class _CountingSessionRepository extends PlaybackSessionRepository {
  _CountingSessionRepository() : super(database: () => sharedSessionDatabase);

  int saveAllEncodedCalls = 0;

  @override
  Future<bool> saveAllEncoded({
    required Future<String?> payloadJson,
    required int savedAt,
    required int index,
    required int positionMs,
  }) {
    saveAllEncodedCalls++;
    return super.saveAllEncoded(
      payloadJson: payloadJson,
      savedAt: savedAt,
      index: index,
      positionMs: positionMs,
    );
  }
}

/// 模拟真实引擎在暂停态 play 时同帧推送封面元数据更新：用于验证显式
/// play 命令的 force 提交与同帧展示元数据变化只写一次。
class _ResumeWithMetadataFacade extends FakePlaybackFacade {
  Track? artworkTrack;

  @override
  Future<void> play() async {
    await super.play();
    final current = snapshot.value;
    final replacement = artworkTrack;
    if (current.current == null || replacement == null) return;
    Track swap(Track track) => track.id == replacement.id ? replacement : track;
    emit(
      PlaybackSnapshot(
        current: swap(current.current!),
        queue: [for (final track in current.queue) swap(track)],
        currentIndex: current.currentIndex,
        next: current.next == null ? null : swap(current.next!),
        previous: current.previous == null ? null : swap(current.previous!),
        previousOfPrevious: current.previousOfPrevious == null
            ? null
            : swap(current.previousOfPrevious!),
        upNext: [for (final track in current.upNext) swap(track)],
        upNextIndices: current.upNextIndices,
        isPlaying: true,
        isLoading: current.isLoading,
        duration: current.duration,
        mode: current.mode,
        context: current.context,
        quality: current.quality,
        error: current.error,
      ),
    );
  }
}

/// 模拟真实引擎的装载过程：load 时先推送「当前曲目 + 进度 0」的加载态
/// （复现恢复播放的进度闪回窗口），[gate] 非空时停在取链阶段（用户操作窗口）。
class _LoadingFacade extends FakePlaybackFacade {
  _LoadingFacade({this.gate});

  final Completer<void>? gate;

  /// seek 落点记录（断言恢复流程末尾用的是用户目标）。
  final List<Duration> seeks = [];

  @override
  Future<void> seek(Duration position) async {
    seeks.add(position);
    await super.seek(position);
  }

  @override
  Future<void> playTracks(PlaybackRequest request) async {
    recordPlayRequest(request);
    final track = request.tracks[request.startIndex];
    emit(
      PlaybackSnapshot(
        current: track,
        queue: request.tracks,
        currentIndex: request.startIndex,
        isLoading: true,
        duration: track.duration ?? Duration.zero,
        mode: snapshot.value.mode,
      ),
      position: Duration.zero,
    );
    final gate = this.gate;
    if (gate != null) await gate.future;
    // 装载完成：真实后端在 playTracks 返回前已落成可用源并起播。
    emit(
      PlaybackSnapshot(
        current: track,
        queue: request.tracks,
        currentIndex: request.startIndex,
        isPlaying: true,
        isLoading: false,
        duration: track.duration ?? Duration.zero,
        mode: snapshot.value.mode,
        context: request.context,
      ),
    );
  }
}

/// 模拟真实服务「装载失败收进快照而不是抛异常」：loading 后推 error 快照。
class _FailingLoadFacade extends FakePlaybackFacade {
  bool failNext = true;

  @override
  Future<void> playTracks(PlaybackRequest request) async {
    recordPlayRequest(request);
    final track = request.tracks[request.startIndex];
    emit(
      PlaybackSnapshot(
        current: track,
        queue: request.tracks,
        currentIndex: request.startIndex,
        isLoading: true,
        duration: track.duration ?? Duration.zero,
        mode: snapshot.value.mode,
      ),
      position: Duration.zero,
    );
    if (failNext) {
      failNext = false;
      emit(
        PlaybackSnapshot(
          current: track,
          queue: request.tracks,
          currentIndex: request.startIndex,
          isPlaying: false,
          isLoading: false,
          duration: track.duration ?? Duration.zero,
          mode: snapshot.value.mode,
          error: const SourceFailure(
            kind: FailureKind.playback,
            message: 'boom',
            l10nKey: 'playbackFailed',
            retryable: true,
          ),
        ),
      );
      return;
    }
    emit(
      PlaybackSnapshot(
        current: track,
        queue: request.tracks,
        currentIndex: request.startIndex,
        isPlaying: true,
        isLoading: false,
        duration: track.duration ?? Duration.zero,
        mode: snapshot.value.mode,
        context: request.context,
      ),
    );
  }
}

/// 队列跳转后像真实引擎一样推一帧新下标快照（命令提交点据此写 cursor）。
class _QueueJumpFacade extends FakePlaybackFacade {
  @override
  Future<void> playQueueIndex(int index) async {
    await super.playQueueIndex(index);
    final current = snapshot.value;
    if (index < 0 || index >= current.queue.length) return;
    final track = current.queue[index];
    emit(
      PlaybackSnapshot(
        current: track,
        queue: current.queue,
        currentIndex: index,
        next: index + 1 < current.queue.length
            ? current.queue[index + 1]
            : null,
        previous: index > 0 ? current.queue[index - 1] : null,
        previousOfPrevious: index > 1 ? current.queue[index - 2] : null,
        upNext: current.queue.sublist(index + 1),
        isPlaying: current.isPlaying,
        duration: track.duration ?? Duration.zero,
        mode: current.mode,
        context: current.context,
        error: current.error,
      ),
      position: position.value,
    );
  }
}

/// 按 [PlaybackRequest.shuffleIndices] 推 live 快照的假引擎：复现真实引擎
/// 恢复播放后 next / upNext 来自恢复态展示过的排列，而不是重新洗牌。
class _ShuffleAwareFacade extends FakePlaybackFacade {
  @override
  Future<void> playTracks(PlaybackRequest request) async {
    recordPlayRequest(request);
    final index = request.startIndex.clamp(0, request.tracks.length - 1);
    final track = request.tracks[index];
    final order = request.shuffleIndices;
    final position = order?.indexOf(index) ?? -1;
    final upNextIndices = position < 0
        ? const <int>[]
        : order!.sublist(position + 1);
    emit(
      PlaybackSnapshot(
        current: track,
        queue: request.tracks,
        currentIndex: index,
        next: upNextIndices.isEmpty
            ? null
            : request.tracks[upNextIndices.first],
        upNext: [for (final i in upNextIndices) request.tracks[i]],
        upNextIndices: List<int>.of(upNextIndices),
        isPlaying: true,
        duration: track.duration ?? Duration.zero,
        mode: snapshot.value.mode,
        context: request.context,
      ),
    );
  }
}

/// 记录队列播放路由：`playQueueItemById` 必须先解析成下标再走 `playQueueIndex`。
class _RecordingQueueCoordinator extends PlaybackSessionCoordinator {
  _RecordingQueueCoordinator({
    required super.facade,
    required super.store,
    required super.settings,
    super.onRestoredTrack,
    super.powerPolicy,
    super.displayMetadataDebounce,
  });

  final List<int> playedIndexes = [];

  @override
  Future<PlaybackCommandOutcome> playQueueIndex(int index) {
    playedIndexes.add(index);
    return super.playQueueIndex(index);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakePlaybackFacade backend;
  late PlaybackFacade facade;
  late _RecordingSessionStore store;
  late PlaybackSessionCoordinator session;

  /// 装配协调者：[backendOverride] 给特殊后端（慢取链装载），
  /// [persistStore] 让假 store 同时写真实存储，[onRestoredTrack] 记录恢复曲目，
  /// [settings] 给与 provider 同源的设置注册表（重载钩子测试），
  /// [powerPolicy] 给共享的功耗策略（前后台落盘节流测试）。
  PlaybackSessionCoordinator build({
    FakePlaybackFacade? backendOverride,
    bool persistStore = false,
    RestoredTrackReporter? onRestoredTrack,
    SettingsAccess? settings,
    PlaybackPowerPolicy? powerPolicy,
    bool recordQueueRouting = false,
    Duration displayMetadataDebounce = const Duration(milliseconds: 1500),
    PlaybackSessionRepository? repository,
    DateTime Function()? clock,
    bool notifySavedOnOverride = false,
  }) {
    backend = backendOverride ?? FakePlaybackFacade();
    facade = backend;
    store = _RecordingSessionStore(
      persist: persistStore,
      repository: repository,
      clock: clock,
      notifySavedOnOverride: notifySavedOnOverride,
    );
    final coordinator = recordQueueRouting
        ? _RecordingQueueCoordinator(
            facade: facade,
            store: store,
            settings: settings ?? testSettingsRegistry(),
            onRestoredTrack: onRestoredTrack,
            powerPolicy: powerPolicy,
            displayMetadataDebounce: displayMetadataDebounce,
          )
        : PlaybackSessionCoordinator(
            facade: facade,
            store: store,
            settings: settings ?? testSettingsRegistry(),
            onRestoredTrack: onRestoredTrack,
            powerPolicy: powerPolicy,
            displayMetadataDebounce: displayMetadataDebounce,
          );
    session = coordinator;
    addTearDown(session.dispose);
    return session;
  }

  /// 预置一份持久化会话（冷启动前上一次运行留下的）。
  Future<void> seedSession(PlaybackSession value) =>
      PlaybackSessionStore().save(value);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('阶段迁移：装载进 restored，真实播放接管进 live，停止回 idle', () async {
    build();
    expect(session.phase, PlaybackSessionPhase.idle);
    expect(session.hasRestoredSession, isFalse);

    await seedSession(
      PlaybackSession(
        tracks: [_track('a'), _track('b')],
        index: 1,
        position: const Duration(seconds: 20),
        mode: PlayMode.shuffle,
        context: const PlaybackContext(name: '收藏', type: 'lx', uri: 'lx:收藏'),
      ),
    );

    expect(await session.load(), isTrue);
    expect(session.phase, PlaybackSessionPhase.restored);
    expect(session.hasRestoredSession, isTrue);

    // 恢复态出口：协调者构造的恢复快照（facade 此时还是空的）。
    final restored = session.displaySnapshot;
    expect(restored.current?.id.id, 'b');
    expect(restored.queue.map((track) => track.id.id), ['a', 'b']);
    expect(restored.currentIndex, 1);
    expect(restored.previous?.id.id, 'a');
    _expectCompleteShuffleRound(restored);
    expect(restored.mode, PlayMode.shuffle);
    expect(restored.isPlaying, isFalse);
    expect(restored.context?.name, '收藏');
    // 进度通道显示保存的进度（不是 facade 的 0）。
    expect(session.position.value, const Duration(seconds: 20));

    // 真实播放接管：恢复数据丢弃，快照原样透传 facade。
    final live = _track('c');
    backend.emitFrame(_live(live, position: const Duration(seconds: 3)));
    expect(session.phase, PlaybackSessionPhase.live);
    expect(session.hasRestoredSession, isFalse);
    expect(session.displaySnapshot.current?.id.id, 'c');
    expect(session.position.value, const Duration(seconds: 3));

    // 停止播放（真实引擎随后清空队列）：回 idle。
    await session.stopPlayback();
    backend.emit(PlaybackSnapshot.empty);
    expect(session.phase, PlaybackSessionPhase.idle);
  });

  test('读面投影：恢复态 display 是保存快照，live 面为空；接管后两者同源', () async {
    build();
    const savedPosition = Duration(seconds: 20);
    await seedSession(
      PlaybackSession(
        tracks: [_track('a'), _track('b')],
        index: 1,
        position: savedPosition,
      ),
    );
    expect(await session.load(), isTrue);

    // 展示面：保存的曲目 / 队列 / 进度；真实播放面：什么都还没有。
    expect(session.displaySnapshot.current?.id.id, 'b');
    expect(session.displaySnapshot.currentIndex, 1);
    expect(session.displaySnapshot.isPlaying, isFalse);
    expect(session.liveSnapshot.current, isNull);
    expect(session.liveSnapshotChannel.value.current, isNull);

    // 展示进度是保存进度；真实播放进度仍是底层（0）。两个通道必须分开，
    // 定时关闭 / 失败恢复不能拿恢复进度当播放事实。
    expect(session.position.value, savedPosition);
    expect(session.livePosition.value, Duration.zero);

    // 真实播放接管：两个投影都指向 live，展示进度交还底层。
    final live = _track('c');
    backend.emitFrame(_live(live, position: const Duration(seconds: 3)));
    expect(session.displaySnapshot.current?.id.id, 'c');
    expect(session.liveSnapshot.current?.id.id, 'c');
    expect(session.liveSnapshotChannel.value.current?.id.id, 'c');
    expect(session.position.value, const Duration(seconds: 3));
    expect(session.livePosition.value, const Duration(seconds: 3));
  });

  test('恢复播放后展示面回落到 live，不再返回旧恢复快照', () async {
    build(backendOverride: _LoadingFacade());
    await seedSession(
      PlaybackSession(
        tracks: [_track('a')],
        index: 0,
        position: const Duration(seconds: 20),
      ),
    );
    expect(await session.load(), isTrue);
    expect(session.displaySnapshot.current?.id.id, 'a');
    expect(session.displaySnapshot.isPlaying, isFalse);

    expect(await session.resume(), PlaybackCommandOutcome.trackAndQueue);

    // 恢复数据丢弃：展示面与 live 面同源（曲目 / 进度都来自真实播放）。
    expect(session.hasRestoredSession, isFalse);
    expect(session.displaySnapshot.current?.id.id, 'a');
    expect(session.liveSnapshot.current?.id.id, 'a');
    expect(
      identical(session.displaySnapshot, session.liveSnapshot),
      isTrue,
      reason: '恢复态已撤下，展示面应原样透传 facade',
    );
    expect(session.position.value, const Duration(seconds: 20));
    expect(session.livePosition.value, const Duration(seconds: 20));
  });

  test('恢复播放装载失败：保留恢复态与进度，重试成功后才丢弃', () async {
    final facade = _FailingLoadFacade();
    build(backendOverride: facade);
    await seedSession(
      PlaybackSession(
        tracks: [_track('a'), _track('b')],
        index: 0,
        position: const Duration(seconds: 20),
      ),
    );
    expect(await session.load(), isTrue);

    expect(await session.resume(), PlaybackCommandOutcome.none);
    expect(session.hasRestoredSession, isTrue);
    expect(session.phase, PlaybackSessionPhase.restored);
    expect(session.displaySnapshot.current?.id.id, 'a');
    expect(session.displaySnapshot.isPlaying, isFalse);
    expect(session.position.value, const Duration(seconds: 20));
    expect(store.saves.last.position, const Duration(seconds: 20));

    // 失败后再次恢复：这次装载成功，恢复态才真正交还 live。
    expect(await session.resume(), PlaybackCommandOutcome.trackAndQueue);
    expect(session.hasRestoredSession, isFalse);
    expect(session.displaySnapshot.current?.id.id, 'a');
    expect(session.displaySnapshot.isPlaying, isTrue);
    expect(session.position.value, const Duration(seconds: 20));
  });

  test('恢复态列表循环：next / previous / previousOfPrevious / upNext 按队列回绕', () async {
    build();
    await seedSession(
      PlaybackSession(
        tracks: [_track('a'), _track('b'), _track('c')],
        index: 2,
        mode: PlayMode.listLoop,
      ),
    );
    expect(await session.load(), isTrue);

    final restored = session.displaySnapshot;
    expect(restored.next?.id.id, 'a');
    expect(restored.previous?.id.id, 'b');
    expect(restored.previousOfPrevious?.id.id, 'a');
    expect(restored.upNext.map((track) => track.id.id), ['a', 'b']);
  });

  test('恢复态 shuffle：装载时生成本轮顺序，next / upNext 从首帧起已知', () async {
    build();
    await seedSession(
      PlaybackSession(
        tracks: [_track('a'), _track('b'), _track('c')],
        index: 1,
        mode: PlayMode.shuffle,
      ),
    );
    expect(await session.load(), isTrue);

    final restored = session.displaySnapshot;
    // 洗牌排列不落盘，但恢复态在内存里生成本轮顺序：next / upNext 是真实
    // 排列结果，而不是用 b 的下标 +1 冒充 c。
    _expectCompleteShuffleRound(restored);
    expect(restored.next?.id.id, isNot('b'));
    expect(restored.upNext, hasLength(2));
    // 上一首不依赖洗牌顺序：回退队列前一位。
    expect(restored.previous?.id.id, 'a');
    expect(restored.previousOfPrevious, isNull);

    // 同一会话重复装载（同步 reload 等）保留同一轮排列，右槽不换人。
    final before = restored.upNextIndices;
    expect(await session.load(), isTrue);
    expect(session.displaySnapshot.upNextIndices, before);
  });

  test('恢复态 shuffle：setPlayMode 同模式保留本轮排列', () async {
    build();
    await seedSession(
      PlaybackSession(
        tracks: [
          _track('a'),
          _track('b'),
          _track('c'),
          _track('d'),
          _track('e'),
        ],
        index: 2,
        mode: PlayMode.shuffle,
      ),
    );
    expect(await session.load(), isTrue);
    _expectCompleteShuffleRound(session.displaySnapshot);
    final before = List<int>.of(session.displaySnapshot.upNextIndices);

    expect(
      await session.setPlayMode(PlayMode.shuffle),
      PlaybackCommandOutcome.trackOnly,
    );

    // 模式没变：不能白换一轮随机顺序（右槽邻位会跟着跳）。
    expect(session.displaySnapshot.mode, PlayMode.shuffle);
    expect(session.displaySnapshot.upNextIndices, before);
  });

  test('恢复态 shuffle 追加队列：老歌保持本轮顺序，追加项进入剩余', () async {
    build();
    await seedSession(
      PlaybackSession(
        tracks: [_track('a'), _track('b')],
        index: 0,
        mode: PlayMode.shuffle,
      ),
    );
    expect(await session.load(), isTrue);
    expect(session.displaySnapshot.upNextIndices, [1]);

    await session.enqueueRestoredTracks([_track('c')]);

    final restored = session.displaySnapshot;
    expect(restored.queue.map((track) => track.id.id), ['a', 'b', 'c']);
    expect(restored.currentIndex, 0);
    // extend 把追加下标接在本轮末尾：老歌 b 仍是下一首，c 排在它后面。
    expect(restored.upNextIndices, [1, 2]);
    expect(restored.upNext.map((track) => track.id.id), ['b', 'c']);
    expect(restored.upNext, hasLength(2));
    for (var i = 0; i < restored.upNext.length; i++) {
      expect(
        restored.upNext[i].id,
        restored.queue[restored.upNextIndices[i]].id,
      );
    }
    _expectCompleteShuffleRound(restored);
  });

  test('恢复态 shuffle → 恢复播放：live 右槽 next 与恢复快照一致', () async {
    build(backendOverride: _ShuffleAwareFacade());
    await seedSession(
      PlaybackSession(
        tracks: [_track('a'), _track('b'), _track('c')],
        index: 1,
        mode: PlayMode.shuffle,
      ),
    );
    expect(await session.load(), isTrue);

    final restored = session.displaySnapshot;
    _expectCompleteShuffleRound(restored);
    final restoredNext = restored.next!;
    final expectedOrder = [restored.currentIndex, ...restored.upNextIndices];

    expect(await session.resume(), PlaybackCommandOutcome.trackAndQueue);

    // 恢复态撤下后 live 的 next 仍是同一首：播放页右槽身份不变，
    // 不会触发 null → 非空的 180ms 槽位交叉淡化。
    expect(session.hasRestoredSession, isFalse);
    expect(session.displaySnapshot.next?.id, restoredNext.id);
    expect(backend.lastRequest?.shuffleIndices, expectedOrder);
  });

  test('恢复态停止播放：撤下恢复数据、清空持久化会话', () async {
    build(persistStore: true);
    await seedSession(
      PlaybackSession(
        tracks: [_track('a')],
        index: 0,
        position: const Duration(seconds: 12),
      ),
    );
    expect(await session.load(), isTrue);
    expect(session.phase, PlaybackSessionPhase.restored);

    await session.stopPlayback();
    await session.pendingWrite;

    // 恢复数据撤下 + 存储清空：下次启动不会再出现。
    expect(session.hasRestoredSession, isFalse);
    expect(session.phase, PlaybackSessionPhase.idle);
    expect(store.calls, ['clear']);
    expect(await PlaybackSessionStore().loadRaw(), isNull);
  });

  test('恢复期命令路由：seek 只改保存进度并夹取到曲目时长', () async {
    build();
    await seedSession(
      PlaybackSession(
        tracks: [_track('a'), _track('b')],
        index: 1,
        position: const Duration(seconds: 10),
      ),
    );
    expect(await session.load(), isTrue);

    // 超过曲目时长（30s）：夹取到时长；不碰真实播放。
    await session.seekToPosition(const Duration(seconds: 45));
    expect(session.position.value, const Duration(seconds: 30));
    expect(store.saves.last.position, const Duration(seconds: 30));
    expect(backend.calls, isEmpty);

    // 负值：夹取到 0。
    await session.seekToPosition(const Duration(seconds: -5));
    expect(session.position.value, Duration.zero);
    expect(backend.calls, isEmpty);
  });

  test('恢复期命令路由：顺序模式队尾切歌 no-op；点队列条目从该曲目恢复播放', () async {
    build();
    await seedSession(
      PlaybackSession(
        tracks: [_track('a'), _track('b')],
        index: 1,
        position: const Duration(seconds: 10),
        mode: PlayMode.sequential,
      ),
    );
    expect(await session.load(), isTrue);

    // 顺序模式队尾：越界 no-op（列表循环会在下面单独覆盖回绕）。
    expect(await session.skipToNext(), PlaybackCommandOutcome.none);
    expect(backend.calls, isEmpty);
    expect(session.phase, PlaybackSessionPhase.restored);

    // 点恢复队列里的第一首：从该下标恢复播放（不 seek 回旧曲进度）。
    expect(
      await session.playQueueItemById(const TrackId('fake', 'a').uri),
      PlaybackCommandOutcome.trackAndQueue,
    );
    expect(backend.calls, ['setMode', 'load']);
    expect(backend.lastRequest?.startIndex, 0);
    expect(session.hasRestoredSession, isFalse);

    // 未命中（恢复队列里没有）：空操作。
    expect(
      await session.playQueueItemById('fake:zzz'),
      PlaybackCommandOutcome.none,
    );
  });

  test('play-by-id 恢复态：解析下标后走 playQueueIndex，装载提交一次', () async {
    final recorder = build(
      backendOverride: _LoadingFacade(),
      recordQueueRouting: true,
    ) as _RecordingQueueCoordinator;
    await seedSession(
      PlaybackSession(
        tracks: [_track('a'), _track('b')],
        index: 0,
        position: const Duration(seconds: 10),
      ),
    );
    expect(await session.load(), isTrue);

    // 命中保存会话的 b（下标 1）：先解析成下标，恢复路由只走 playQueueIndex。
    expect(
      await recorder.playQueueItemById(const TrackId('fake', 'b').uri),
      PlaybackCommandOutcome.trackAndQueue,
    );
    expect(recorder.playedIndexes, [1]);
    expect(backend.calls, ['setMode', 'load']);
    expect((backend as _LoadingFacade).lastRequest?.startIndex, 1);
    expect(store.calls, ['save'], reason: '装载提交一次，恢复流程末尾按内容去重');

    // 未命中：不解析下标、不转发、不再提交。
    expect(
      await recorder.playQueueItemById('fake:zzz'),
      PlaybackCommandOutcome.none,
    );
    expect(recorder.playedIndexes, [1]);
    expect(store.calls, ['save']);
  });

  test('play-by-id live：解析下标后走 playQueueIndex，下标变化提交一次', () async {
    final recorder = build(
      backendOverride: _QueueJumpFacade(),
      recordQueueRouting: true,
    ) as _RecordingQueueCoordinator;
    final a = _track('a');
    final b = _track('b');
    backend.emitFrame(_live(a, queue: [a, b], index: 0));
    expect(store.calls, ['save']);

    // live 队列优先：同一个 id 先解析成下标，再由 playQueueIndex 转发后端。
    expect(
      await recorder.playQueueItemById(const TrackId('fake', 'b').uri),
      PlaybackCommandOutcome.trackOnly,
    );
    expect(recorder.playedIndexes, [1]);
    expect(backend.calls, ['playQueueIndex:1']);
    expect(store.calls, ['save', 'save'], reason: '下标变化只提交一次 cursor');
    expect(session.displaySnapshot.currentIndex, 1);

    // 未命中：不解析下标、不转发、不再提交。
    expect(
      await recorder.playQueueItemById('fake:zzz'),
      PlaybackCommandOutcome.none,
    );
    expect(recorder.playedIndexes, [1]);
    expect(backend.calls, ['playQueueIndex:1']);
    expect(store.calls, ['save', 'save']);
  });

  test('恢复态：模式 / 换源改写保存的会话并落盘；未命中不算失败', () async {
    build();
    await seedSession(
      PlaybackSession(
        tracks: [_track('a'), _track('b')],
        index: 0,
        position: const Duration(seconds: 10),
      ),
    );
    expect(await session.load(), isTrue);

    // 模式：后端先落地（shuffle 洗牌顺序依赖装载前模式），会话同步改写。
    await session.setPlayMode(PlayMode.shuffle);
    expect(backend.calls, ['setMode']);
    expect(session.displaySnapshot.mode, PlayMode.shuffle);
    expect(store.saves.last.mode, PlayMode.shuffle);

    // 换源命中恢复队列：原地替换并落盘（facade 队列为空，不转发）。
    expect(
      await session.replaceTrack(_track('a'), _track('a2')),
      PlaybackCommandOutcome.trackAndQueue,
    );
    expect(backend.calls, ['setMode']);
    expect(store.saves.last.tracks.first.id.id, 'a2');
    expect(session.displaySnapshot.queue.first.id.id, 'a2');

    // 未命中：不落盘、不转发，返回空操作。
    final saves = store.saves.length;
    expect(
      await session.replaceTrack(_track('zzz'), _track('zzz2')),
      PlaybackCommandOutcome.none,
    );
    expect(store.saves, hasLength(saves));
  });

  test('恢复播放：会话模式先落地 + seek 回保存进度，成功后恢复数据丢弃', () async {
    build(backendOverride: _LoadingFacade());
    await seedSession(
      PlaybackSession(
        tracks: [_track('a')],
        index: 0,
        position: const Duration(seconds: 20),
        mode: PlayMode.shuffle,
      ),
    );
    expect(await session.load(), isTrue);

    expect(await session.resume(), PlaybackCommandOutcome.trackAndQueue);
    expect(backend.calls, ['setMode', 'load', 'seek']);
    expect(backend.lastRequest?.startIndex, 0);
    // 装载时的强制保存记的是 0；恢复流程末尾把恢复进度写回会话。
    expect(store.saves.first.position, Duration.zero);
    expect(store.saves.last.position, const Duration(seconds: 20));
    // 交接完成：恢复数据丢弃，进度通道交还底层（落在恢复进度上）。
    expect(session.hasRestoredSession, isFalse);
    expect(session.position.value, const Duration(seconds: 20));

    // 重复触发：恢复流程不在跑时也没得恢复（数据已丢弃）。
    expect(await session.resume(), PlaybackCommandOutcome.none);
  });

  test('恢复装载：进度不闪回 0、用户 seek 优先、末尾写回用户目标', () async {
    final gate = Completer<void>();
    build(backendOverride: _LoadingFacade(gate: gate));
    await seedSession(
      PlaybackSession(
        tracks: [_track('a')],
        index: 0,
        position: const Duration(seconds: 20),
      ),
    );
    expect(await session.load(), isTrue);

    // 记录进度通道暴露给 UI 的全部中间值。
    final observed = <Duration>[];
    session.position.addListener(() => observed.add(session.position.value));

    final resume = session.resume();
    await Future<void>.delayed(Duration.zero);
    // 装载把后端进度对齐到 0：期间不把它暴露给 UI（先回首部再跳回）。
    expect(session.position.value, const Duration(seconds: 20));
    expect(observed, isNot(contains(Duration.zero)));

    // 装载期间用户拖到 60s：恢复流程末尾以它为准。
    await session.seekToPosition(const Duration(seconds: 60));
    gate.complete();
    expect(await resume, PlaybackCommandOutcome.trackAndQueue);

    expect((backend as _LoadingFacade).seeks.last, const Duration(seconds: 60));
    expect(session.position.value, const Duration(seconds: 60));
    expect(store.saves.last.position, const Duration(seconds: 60));
    expect(observed, isNot(contains(Duration.zero)));
  });

  test('命令面 play / pause：按阶段路由，暂停只补写一次、播放不重写会话', () async {
    build(persistStore: true);

    // idle：没有可作用的对象，空操作。
    expect(await session.play(), PlaybackCommandOutcome.none);
    expect(await session.pause(), PlaybackCommandOutcome.none);
    expect(backend.calls, isEmpty);

    final a = _track('a');
    backend.emitFrame(_live(a, playing: false));
    expect(store.calls, ['save']);

    // 暂停态收到播放键：下发 play，并作为显式动作提交一次 cursor。
    expect(await session.play(), PlaybackCommandOutcome.trackOnly);
    expect(backend.calls, ['play']);
    expect(store.saves, hasLength(2), reason: '播放是动作，提交一次进度');

    // 已在播：幂等，不下发播放命令。
    backend.emitFrame(
      _live(a, playing: true, position: const Duration(seconds: 1)),
    );
    expect(await session.play(), PlaybackCommandOutcome.none);
    expect(backend.calls, ['play']);

    // 暂停：快照监听会强制落盘；这里假引擎不推暂停态，命令面补一次。
    final savesBeforePause = store.saves.length;
    final paused = await session.pause();
    expect(paused, PlaybackCommandOutcome.trackOnly);
    expect(paused.committed, isTrue, reason: '命令返回即已提交（ADR-0010）');
    expect(backend.calls, ['play', 'pause']);
    expect(store.saves, hasLength(savesBeforePause + 1));
    // 返回即已落盘（persistStore 写的是真实存储）。
    expect(
      (await PlaybackSessionStore().load())?.position,
      const Duration(seconds: 1),
    );
  });

  test('命令面 play / pause：恢复态点播放走恢复流程，暂停不误触发起播', () async {
    build();
    await seedSession(
      PlaybackSession(
        tracks: [_track('a'), _track('b')],
        index: 1,
        position: const Duration(seconds: 10),
      ),
    );
    expect(await session.load(), isTrue);

    // 恢复态没有真实播放：暂停是空操作，不能把 resume 当成 toggle。
    expect(await session.pause(), PlaybackCommandOutcome.none);
    expect(backend.calls, isEmpty);
    expect(session.phase, PlaybackSessionPhase.restored);

    expect(await session.play(), PlaybackCommandOutcome.trackAndQueue);
    expect(backend.calls, ['setMode', 'load', 'seek']);
    expect(session.hasRestoredSession, isFalse);
  });

  test('命令面切模式：live 写当前模式并立即落盘', () async {
    build();
    backend.emitFrame(_live(_track('a'), mode: PlayMode.sequential));

    await session.togglePlayMode();

    expect(backend.calls.last, 'setMode');
    expect(facade.snapshot.value.mode, PlayMode.singleRepeat);
    expect(store.saves.last.mode, PlayMode.singleRepeat);
  });

  test('恢复态切模式：按保存会话的模式循环并落盘', () async {
    build();
    await seedSession(
      PlaybackSession(
        tracks: [_track('a')],
        index: 0,
        mode: PlayMode.sequential,
      ),
    );
    expect(await session.load(), isTrue);

    await session.togglePlayMode();

    expect(backend.calls, ['setMode']);
    expect(session.displaySnapshot.mode, PlayMode.singleRepeat);
    expect(store.saves.last.mode, PlayMode.singleRepeat);
  });

  test('命令面队列跳转：恢复态按下标恢复播放，live 直达后端，越界空操作', () async {
    build(backendOverride: _LoadingFacade());
    await seedSession(
      PlaybackSession(
        tracks: [_track('a'), _track('b')],
        index: 0,
        position: const Duration(seconds: 10),
      ),
    );
    expect(await session.load(), isTrue);

    expect(await session.playQueueIndex(5), PlaybackCommandOutcome.none);
    expect(backend.calls, isEmpty);

    expect(
      await session.playQueueIndex(1),
      PlaybackCommandOutcome.trackAndQueue,
    );
    expect(backend.calls, ['setMode', 'load']);
    expect((backend as _LoadingFacade).lastRequest?.startIndex, 1);
    expect(session.hasRestoredSession, isFalse);

    // 恢复后进入 live：同一命令转发给后端队列跳转。
    expect(await session.playQueueIndex(0), PlaybackCommandOutcome.trackOnly);
    expect(backend.calls.last, 'playQueueIndex:0');
    expect(await session.playQueueIndex(9), PlaybackCommandOutcome.none);
    expect(backend.calls.last, 'playQueueIndex:0');
  });

  test('命令面原地重取：恢复态空操作，live 转发后端', () async {
    build();
    await seedSession(
      PlaybackSession(
        tracks: [_track('a')],
        index: 0,
        position: const Duration(seconds: 10),
      ),
    );
    expect(await session.load(), isTrue);

    // 恢复态没有真实播放可重取：空操作，不能把保存的会话当成播放事实。
    expect(await session.reloadCurrentStream(), PlaybackCommandOutcome.none);
    expect(backend.calls, isEmpty);

    backend.emitFrame(_live(_track('a')));
    expect(
      await session.reloadCurrentStream(),
      PlaybackCommandOutcome.trackOnly,
    );
    expect(backend.calls, ['reloadCurrentStream']);
  });

  test('恢复态队列编辑：移除 / 移动改写保存会话并落盘', () async {
    build(persistStore: true);
    await seedSession(
      PlaybackSession(
        tracks: [_track('a'), _track('b'), _track('c'), _track('d')],
        index: 1,
        mode: PlayMode.listLoop,
      ),
    );
    expect(await session.load(), isTrue);

    // 把 d 移到队首：当前 b 的下标 1 → 2。
    expect(
      await session.moveQueueIndex(3, 0),
      const PlaybackCommandOutcome(changed: {PlaybackDomain.queue}),
    );
    var restored = session.displaySnapshot;
    expect(restored.queue.map((track) => track.id.id), ['d', 'a', 'b', 'c']);
    expect(restored.currentIndex, 2);
    expect(store.saves.last.tracks.map((track) => track.id.id), [
      'd',
      'a',
      'b',
      'c',
    ]);
    expect(store.saves.last.index, 2);

    // 移除队首 d：当前 b 的下标 2 → 1。
    expect(
      await session.removeQueueIndex(0),
      const PlaybackCommandOutcome(changed: {PlaybackDomain.queue}),
    );
    restored = session.displaySnapshot;
    expect(restored.queue.map((track) => track.id.id), ['a', 'b', 'c']);
    expect(restored.currentIndex, 1);
    expect(restored.current?.id.id, 'b');
    expect(store.saves.last.tracks.map((track) => track.id.id), [
      'a',
      'b',
      'c',
    ]);
    expect(store.saves.last.index, 1);

    // 把 c 移到队首：当前 b 的下标 1 → 2。
    expect(
      await session.moveQueueIndex(2, 0),
      const PlaybackCommandOutcome(changed: {PlaybackDomain.queue}),
    );
    restored = session.displaySnapshot;
    expect(restored.queue.map((track) => track.id.id), ['c', 'a', 'b']);
    expect(restored.currentIndex, 2);

    // 越界 / 移除当前曲目 / 移动当前曲目是 no-op。
    expect(await session.removeQueueIndex(9), PlaybackCommandOutcome.none);
    expect(await session.removeQueueIndex(2), PlaybackCommandOutcome.none);
    expect(await session.moveQueueIndex(2, 0), PlaybackCommandOutcome.none);
  });

  test('恢复态加入队列：追加保存会话并重新发布快照', () async {
    build(persistStore: true);
    await seedSession(
      PlaybackSession(tracks: [_track('a'), _track('b')], index: 0),
    );
    expect(await session.load(), isTrue);

    await session.enqueueRestoredTracks([_track('c')]);

    final restored = session.displaySnapshot;
    expect(restored.queue.map((track) => track.id.id), ['a', 'b', 'c']);
    expect(restored.upNext.map((track) => track.id.id), ['b', 'c']);
    expect(store.saves.last.tracks.map((track) => track.id.id), [
      'a',
      'b',
      'c',
    ]);
    expect(backend.calls, isEmpty, reason: '恢复态不触碰真实引擎');
  });

  test('恢复态 shuffle：移动 no-op，移除同步调整队列', () async {
    build();
    await seedSession(
      PlaybackSession(
        tracks: [_track('a'), _track('b'), _track('c')],
        index: 1,
        mode: PlayMode.shuffle,
      ),
    );
    expect(await session.load(), isTrue);

    expect(await session.moveQueueIndex(0, 2), PlaybackCommandOutcome.none);
    expect(
      await session.removeQueueIndex(2),
      const PlaybackCommandOutcome(changed: {PlaybackDomain.queue}),
    );
    final restored = session.displaySnapshot;
    expect(restored.queue.map((track) => track.id.id), ['a', 'b']);
    expect(restored.currentIndex, 1);
    _expectCompleteShuffleRound(restored);
  });

  test('恢复态 shuffle 移除队列项：upNextIndices 重映射为合法真实下标', () async {
    build();
    await seedSession(
      PlaybackSession(
        tracks: [_track('a'), _track('b'), _track('c'), _track('d')],
        index: 1,
        mode: PlayMode.shuffle,
      ),
    );
    expect(await session.load(), isTrue);

    // 移除当前曲目之前的 a：当前下标 1 → 0，排列里的 0 被删、其余前移。
    expect(
      await session.removeQueueIndex(0),
      const PlaybackCommandOutcome(changed: {PlaybackDomain.queue}),
    );

    final restored = session.displaySnapshot;
    expect(restored.queue.map((track) => track.id.id), ['b', 'c', 'd']);
    expect(restored.currentIndex, 0);
    _expectCompleteShuffleRound(restored);
  });

  test('恢复态 upNext 带真实队列下标（列表循环回绕也能对齐）', () async {
    build();
    await seedSession(
      PlaybackSession(
        tracks: [_track('a'), _track('b'), _track('c'), _track('d')],
        index: 2,
        mode: PlayMode.listLoop,
      ),
    );
    expect(await session.load(), isTrue);

    final restored = session.displaySnapshot;
    expect(restored.upNext.map((track) => track.id.id), ['d', 'a', 'b']);
    expect(restored.upNextIndices, [3, 0, 1]);
  });

  test('live 队列编辑：转发后端并提交会话，当前曲目不可移除', () async {
    build(persistStore: true);
    backend.emitFrame(
      _live(_track('a'), queue: [_track('a'), _track('b'), _track('c')]),
    );
    expect(store.saves, isNotEmpty);

    expect(
      await session.moveQueueIndex(2, 1),
      const PlaybackCommandOutcome(changed: {PlaybackDomain.queue}),
    );
    expect(backend.calls, contains('moveQueueIndex:2:1'));
    expect(store.saves.last.tracks.map((track) => track.id.id), [
      'a',
      'c',
      'b',
    ]);

    expect(
      await session.removeQueueIndex(2),
      const PlaybackCommandOutcome(changed: {PlaybackDomain.queue}),
    );
    expect(backend.calls, contains('removeQueueIndex:2'));
    expect(store.saves.last.tracks.map((track) => track.id.id), ['a', 'c']);

    // 当前曲目 / 越界由后端裁决为 no-op。
    expect(await session.removeQueueIndex(0), PlaybackCommandOutcome.none);
    expect(await session.moveQueueIndex(0, 1), PlaybackCommandOutcome.none);
  });

  test('系统停止命令：先提交当前会话再停，保留可恢复会话', () async {
    build(persistStore: true);
    final a = _track('a');
    backend.emitFrame(_live(a, position: const Duration(seconds: 5)));
    expect(store.saves, hasLength(1));

    // 进度推进本身不落盘（没有周期写）；只有停止前的强制提交能带上它。
    backend.emitFrame(_live(a, position: const Duration(seconds: 7)));
    expect(store.saves, hasLength(1));

    await session.stop();

    expect(store.saves, hasLength(2));
    expect(store.saves.last.position, const Duration(seconds: 7));
    expect(
      store.calls,
      isNot(contains('clear')),
      reason: '系统停止是「停在此处，可恢复」，不是 UI 的结束会话',
    );
    expect(backend.calls.last, 'stop');
    expect(await PlaybackSessionStore().load(), isNotNull);
  });

  test('UI 停止释放会话引用；系统停止仍保留可恢复会话', () async {
    build(persistStore: true);
    final a = _track('a');
    final b = _track('b');
    backend.emitFrame(
      _live(a, queue: [a, b], position: const Duration(seconds: 5)),
    );
    expect(session.lastWrittenSession, isNotNull);

    // UI 的「本次会话结束」：清持久化之外，也不再引用上一份完整队列。
    await session.stopPlayback();
    await session.pendingWrite;
    expect(session.lastWrittenSession, isNull, reason: '停止后常驻内存里不应还挂着一整份队列');

    // 系统媒体「停止」是可恢复语义：随后的会话提交与引用都要保留。
    backend.emitFrame(_live(_track('c'), queue: [_track('c')]));
    expect(session.lastWrittenSession, isNotNull);
    await session.stop();
    expect(session.lastWrittenSession, isNotNull);
    expect(store.calls.last, 'save');
    expect(
      store.calls.where((call) => call == 'clear'),
      hasLength(1),
      reason: '只有 UI 停止清持久化，系统停止不清',
    );
  });

  test('单写者：切歌提交 → 暂停提交 → 停止清除，写请求按序', () async {
    build(persistStore: true);
    final a = _track('a');

    // 切歌：提交（队列 / 下标 / 模式 / 上下文与当前进度）。
    backend.emitFrame(_live(a, position: const Duration(seconds: 5)));
    expect(store.calls, ['save']);
    expect(store.saves.single.tracks.single.id.uri, 'fake:a');
    expect(store.saves.single.index, 0);
    expect(store.saves.single.position, const Duration(seconds: 5));

    // 进度推进：不落盘（快照内容没变）。
    backend.emitFrame(_live(a, position: const Duration(seconds: 6)));
    expect(store.calls, ['save']);

    // 暂停：播放态转暂停是动作，立即落盘最新进度。
    backend.emitFrame(
      _live(a, position: const Duration(seconds: 7), playing: false),
    );
    expect(store.calls, ['save', 'save']);
    expect(store.saves.last.position, const Duration(seconds: 7));

    // 停止：清除落在在途保存之后，不会被旧保存复活。
    await session.stopPlayback();
    await session.pendingWrite;
    expect(store.calls, ['save', 'save', 'clear']);
    expect(await PlaybackSessionStore().loadRaw(), isNull);
  });

  test('同步端口：远端应用 / 删除走同一个 store 写队列，与本地保存在途时按序', () async {
    build(persistStore: true);
    backend.emitFrame(_live(_track('a'), position: const Duration(seconds: 1)));

    // 本地强制落盘与远端应用接连入队：pendingWrite 是同一个队列的尾巴，
    // 远端写入不会插到在途本地保存之前。
    final local = session.flushSession();
    final remote = session.applyRemote({
      PlaybackSessionStore.savedAtKey: 99000,
      'index': 0,
      'positionMs': 7000,
      'mode': 'sequential',
      'tracks': [
        {
          'sourceKey': 'fake',
          'id': 'b',
          'title': '远端曲目',
          'origin': 'lx',
          'payload': const <String, Object?>{},
        },
      ],
    });
    await session.pendingWrite;
    await Future.wait([local, remote]);

    // 切歌一次 + flush 一次 + 远端原样写入一次，顺序即调用顺序。
    expect(store.calls, ['save', 'save', 'saveRaw']);
    final raw = await session.loadRaw();
    expect(raw![PlaybackSessionStore.savedAtKey], 99000);
    expect((raw['tracks'] as List).single['title'], '远端曲目');

    // 远端删除也入同一队列：清除后不会被在途保存复活。
    await session.clearRemote();
    expect(store.calls.last, 'clear');
    expect(await PlaybackSessionStore().loadRaw(), isNull);
  });

  test('live seek：落点强制落盘并等写完（与系统 seek 同口径）', () async {
    build();
    final a = _track('a');
    backend.emitFrame(_live(a, position: const Duration(seconds: 5)));
    expect(store.saves, hasLength(1));

    // 应用内 seek 也必须立即落盘（进程随后被杀可恢复新位置）。
    await session.seekToPosition(const Duration(seconds: 42));

    expect(backend.calls.last, 'seek');
    expect(store.saves, hasLength(2));
    expect(store.saves.last.position, const Duration(seconds: 42));
  });

  test('live 换源落盘：当前曲目交给快照监听，非当前槽位才补写一次', () async {
    build();
    final a = _track('a');
    final b = _track('b');
    backend.emitFrame(_live(b, queue: [a, b], index: 1));
    expect(store.calls, ['save'], reason: '起播切歌一次');

    // 当前曲目换源：新 id 触发快照监听提交，不应再补写一遍。
    expect(
      await session.replaceTrack(b, _track('b2')),
      PlaybackCommandOutcome.trackAndQueue,
    );
    expect(store.calls, ['save', 'save']);
    expect(store.saves.last.tracks.map((track) => track.id.id), ['a', 'b2']);

    // 非当前槽位换源：current.id 不变，监听不触发，需要显式补写一次。
    expect(
      await session.replaceTrack(a, _track('a2')),
      PlaybackCommandOutcome.trackAndQueue,
    );
    expect(store.calls, ['save', 'save', 'save']);
    expect(store.saves.last.tracks.map((track) => track.id.id), ['a2', 'b2']);
  });

  test('命令面换源：恢复态 / 未命中 no-op，live 转发并等会话提交', () async {
    build(persistStore: true);
    final a = _track('a');

    // 恢复态：自动换源只由真实播放失败触发，不作用于保存的会话。
    await seedSession(PlaybackSession(tracks: [a], index: 0));
    expect(await session.load(), isTrue);
    expect(
      await session.replaceQueueTrack('fake:a', _track('a2')),
      PlaybackCommandOutcome.none,
    );
    expect(backend.calls, isEmpty);
    expect(session.displaySnapshot.current?.id.id, 'a');

    // live：uri 不在队列 → no-op（不转发、不落盘）。
    backend.emitFrame(_live(a, position: const Duration(seconds: 1)));
    expect(store.calls, ['save']);
    expect(
      await session.replaceQueueTrack('fake:zzz', _track('zzz2')),
      PlaybackCommandOutcome.none,
    );
    expect(backend.calls, isEmpty);
    expect(store.calls, ['save']);

    // 当前曲目换源：新 id 由快照监听提交，命令面不再重复写。
    expect(
      await session.replaceQueueTrack('fake:a', _track('a2')),
      PlaybackCommandOutcome.trackAndQueue,
    );
    expect(backend.calls, ['replaceQueueTrack:fake:a']);
    expect(store.calls, ['save', 'save']);
    expect(store.saves.last.tracks.single.id.uri, 'fake:a2');
    // 返回即已写入（persistStore 写真实存储）：重开恢复的是新来源。
    expect(
      (await PlaybackSessionStore().load())?.tracks.single.id.uri,
      'fake:a2',
    );

    // 同 id 换元数据：current.id 未变、快照监听不触发，命令面补写一次。
    final renamed = Track(
      id: const TrackId('fake', 'a2'),
      title: 'Renamed',
      artists: [Artist(name: 'Artist')],
      duration: const Duration(seconds: 30),
      origin: TrackOrigin.lx,
      payload: const {'songmid': 'mid_a2'},
    );
    expect(
      await session.replaceQueueTrack('fake:a2', renamed),
      PlaybackCommandOutcome.trackAndQueue,
    );
    expect(store.calls, ['save', 'save', 'save']);
    expect(store.saves.last.tracks.single.title, 'Renamed');
  });

  test('换源作用域：liveOnly 不碰恢复态；liveAndRestored 两处都改且只提交一次', () async {
    build(persistStore: true);
    final a = _track('a');
    final b = _track('b');
    await seedSession(
      PlaybackSession(
        tracks: [a, b],
        index: 0,
        position: const Duration(seconds: 5),
      ),
    );
    expect(await session.load(), isTrue);
    // 交接窗口：facade 已推了队列但还没有当前曲目；恢复阶段仍以保存会话为准。
    backend.emit(PlaybackSnapshot(queue: [a, b], currentIndex: -1));

    // 自动换源（liveOnly）：恢复态没有真实队列可换，不转发也不改保存的会话。
    expect(
      await session.replaceQueueTrack('fake:a', _track('a2')),
      PlaybackCommandOutcome.none,
    );
    expect(facade.snapshot.value.queue.map((track) => track.id.id), [
      'a',
      'b',
    ], reason: '恢复阶段不能改 facade 里尚未接管的队列');
    expect(backend.calls, isEmpty);
    expect(store.calls, isEmpty);
    expect(session.displaySnapshot.queue.first.id.id, 'a');

    // 交接窗口：facade 已有队列但还没有当前曲目，恢复态仍然保留。此时两处
    // 都含同一个 uri——各自换成新来源，命令只产生一次写请求。
    backend.emit(PlaybackSnapshot(queue: [a, b], currentIndex: -1));
    expect(
      await session.replaceTrack(a, _track('a2')),
      PlaybackCommandOutcome.trackAndQueue,
    );
    expect(backend.calls, ['replaceQueueTrack:fake:a']);
    expect(facade.snapshot.value.queue.map((track) => track.id.id), [
      'a2',
      'b',
    ]);
    expect(session.displaySnapshot.queue.map((track) => track.id.id), [
      'a2',
      'b',
    ]);
    expect(store.calls, ['save'], reason: 'live 不可保存时只写恢复会话一次');
    expect(store.saves.single.tracks.map((track) => track.id.id), ['a2', 'b']);
    // 返回即已落盘：冷启动恢复的是换源后的队列。
    expect(
      (await PlaybackSessionStore().load())?.tracks.map((track) => track.id.id),
      ['a2', 'b'],
    );
  });

  test('进度 tick / loading 抖动：不写 payload，也不做周期落盘', () async {
    build();
    final a = _track('a');
    backend.emitFrame(_live(a));
    expect(store.calls, ['save']);
    expect(store.positions, isEmpty);

    // 位置推进 / loading 抖动都不改变可持久化内容。
    backend.emitFrame(_live(a, position: const Duration(seconds: 1)));
    backend.emitFrame(
      _live(a, position: const Duration(seconds: 2), playing: true),
    );
    backend.emitFrame(_live(a, position: const Duration(seconds: 3)));
    expect(store.calls, ['save']);
    expect(store.positions, isEmpty);
  });

  test('重复曲目切到同 id 的另一槽位：cursor index 提交一次', () async {
    build();
    final a = _track('a');
    final queue = [a, a];
    backend.emitFrame(
      _live(a, queue: queue, index: 0, position: const Duration(seconds: 2)),
    );
    expect(store.saves, hasLength(1));
    expect(store.saves.last.index, 0);

    // trackId / 队列内容 / 模式 / 上下文都没变，只有槽位从 0 → 1。
    backend.emitFrame(
      _live(a, queue: queue, index: 1, position: const Duration(seconds: 5)),
    );
    expect(store.saves, hasLength(2));
    expect(store.saves.last.index, 1);
    expect(store.saves.last.current!.id, a.id);

    // 同槽位继续推进：没有周期写，不能再提交。
    backend.emitFrame(
      _live(a, queue: queue, index: 1, position: const Duration(seconds: 6)),
    );
    expect(store.saves, hasLength(2));
  });

  test('进入后台提交一次；后台进度 tick 不再写', () async {
    final policy = PlaybackPowerPolicy();
    addTearDown(policy.dispose);
    build(powerPolicy: policy);
    final a = _track('a');
    backend.emitFrame(_live(a, position: const Duration(seconds: 1)));
    expect(store.calls, ['save']);

    backend.emitFrame(_live(a, position: const Duration(seconds: 2)));
    expect(store.calls, ['save']);

    policy.markBackground();
    expect(store.calls, ['save', 'save']);
    expect(store.saves.last.position, const Duration(seconds: 2));
    expect(store.saves.last.tracks.single.id.uri, 'fake:a');

    // 后台再推进很久：没有定时器，不写盘。
    backend.emitFrame(_live(a, position: const Duration(seconds: 16)));
    backend.emitFrame(_live(a, position: const Duration(seconds: 17)));
    expect(store.calls, ['save', 'save']);
    expect(store.positions, isEmpty);

    // 回前台也不额外写。
    policy.markForeground();
    expect(store.calls, ['save', 'save']);
  });

  test('后台暂停 / 切歌仍是动作落盘', () async {
    final policy = PlaybackPowerPolicy();
    addTearDown(policy.dispose);
    build(powerPolicy: policy);
    final a = _track('a');
    final b = _track('b');
    backend.emitFrame(
      _live(a, position: const Duration(seconds: 1), queue: [a, b]),
    );

    policy.markBackground();
    final savesBeforePause = store.saves.length;
    backend.emitFrame(
      _live(
        a,
        position: const Duration(seconds: 2),
        playing: false,
        queue: [a, b],
      ),
    );
    expect(store.saves.length, savesBeforePause + 1);
    expect(store.saves.last.position, const Duration(seconds: 2));

    // 切歌：同样立即落盘（含新曲目 / 下标）。
    backend.emitFrame(
      _live(b, index: 1, position: Duration.zero, queue: [a, b]),
    );
    expect(store.saves.length, savesBeforePause + 2);
    expect(store.saves.last.tracks.map((track) => track.id.uri), [
      'fake:a',
      'fake:b',
    ]);
    expect(store.saves.last.index, 1);
  });

  test('曲末完成：单曲循环 / 列表循环单曲重播也落盘一次', () async {
    build();
    final a = _track('a');
    backend.emitFrame(_live(a, position: const Duration(seconds: 29)));
    expect(store.saves, hasLength(1));

    backend.emitTrackCompletion(a);
    expect(store.saves, hasLength(2));
    expect(store.saves.last.position, const Duration(seconds: 29));

    // 单曲循环重播：后端从 0 重新推进，曲目 id 不变；完成事件再写一次。
    backend.emitFrame(_live(a, position: Duration.zero));
    backend.emitFrame(_live(a, position: const Duration(seconds: 30)));
    expect(store.saves, hasLength(2), reason: '进度 tick 本身不落盘');
    backend.emitTrackCompletion(a);
    expect(store.saves, hasLength(3));
  });

  test('队列追加（AI 续推）：内容变化写 payload，loading 抖动不重复写', () async {
    build();
    final a = _track('a');
    final b = _track('b');
    backend.emitFrame(_live(a, queue: [a]));
    expect(store.saves, hasLength(1));

    await backend.enqueueTracks([b]);
    expect(store.saves, hasLength(2));
    expect(store.saves.last.tracks.map((track) => track.id.id), ['a', 'b']);

    // 同一队列 + 同一曲目，进度 / loading 抖动不写。
    backend.emitFrame(
      _live(a, queue: [a, b], position: const Duration(seconds: 3)),
    );
    expect(store.saves, hasLength(2));
  });

  test('flushSession：把最新进度写回并等它写完（退后台 / 退出入口）', () async {
    build(persistStore: true);
    final a = _track('a');
    backend.emitFrame(_live(a, position: const Duration(seconds: 5)));

    backend.emitFrame(_live(a, position: const Duration(seconds: 30)));
    expect(store.saves, hasLength(1), reason: '进度推进不会自动落盘');

    await session.flushSession();
    expect(store.saves, hasLength(2));
    expect(store.saves.last.position, const Duration(seconds: 30));
    // 返回时已落盘（不是入队就返回）。
    expect(
      (await PlaybackSessionStore().load())?.position,
      const Duration(seconds: 30),
    );
  });

  test('装载跳过恢复：无会话 / 已有真实播放都不进恢复态', () async {
    build();

    // 无会话。
    expect(await session.load(), isFalse);
    expect(session.phase, PlaybackSessionPhase.idle);

    // 已有真实播放（如系统媒体会话恢复）：恢复数据不覆盖它。
    backend.emitFrame(_live(_track('c')));
    await seedSession(PlaybackSession(tracks: [_track('a')], index: 0));
    expect(await session.load(), isFalse);
    expect(session.hasRestoredSession, isFalse);
    expect(session.phase, PlaybackSessionPhase.live);
    expect(session.displaySnapshot.current?.id.id, 'c');
  });

  test('装载跳过恢复：开关关闭时不装载，会话数据保留', () async {
    SharedPreferences.setMockInitialValues({
      kRestoreSessionEnabled.name: false,
    });
    build();
    await seedSession(PlaybackSession(tracks: [_track('a')], index: 0));

    expect(await session.load(), isFalse);
    expect(session.restoreSessionEnabled, isFalse);
    expect(session.phase, PlaybackSessionPhase.idle);
    // 会话没有被清掉：重新开启开关后仍可恢复。
    expect(await PlaybackSessionStore().load(), isNotNull);
  });

  test('恢复开关关闭也清旧 prefs 会话键（不读内容、不装载）', () async {
    SharedPreferences.setMockInitialValues({
      kRestoreSessionEnabled.name: false,
      'playback_session_v1': '{"tracks":[{"id":"old"}]}',
      'playback_session_state_v1': '{"index":0}',
      'playback_session_position_v1': 1234,
    });
    build();

    expect(await session.load(), isFalse);
    await pumpEventQueue();
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.containsKey('playback_session_v1'), isFalse);
    expect(prefs.containsKey('playback_session_state_v1'), isFalse);
    expect(prefs.containsKey('playback_session_position_v1'), isFalse);
  });

  test('关闭恢复开关：撤下未播放的恢复态并报告变化', () async {
    build();
    await seedSession(
      PlaybackSession(
        tracks: [_track('a')],
        index: 0,
        position: const Duration(seconds: 12),
      ),
    );
    expect(await session.load(), isTrue);

    expect(await session.setRestoreSessionEnabled(false), isTrue);
    expect(session.restoreSessionEnabled, isFalse);
    expect(session.hasRestoredSession, isFalse);
    expect(session.phase, PlaybackSessionPhase.idle);
    // 幂等：再关一次不再报告变化。
    expect(await session.setRestoreSessionEnabled(false), isFalse);
  });

  test('reloadRestoreSessionPreference：值未变不报告变化', () async {
    final settings = SettingsRegistry(keys: kAllSettingsKeys);
    build(settings: settings);

    // 初始字段 = 键默认值（开），存储也是默认开 → 未变。
    expect(await session.reloadRestoreSessionPreference(), isFalse);
    expect(session.phase, PlaybackSessionPhase.idle);
  });

  test('reloadRestoreSessionPreference：远端关闭开关撤下恢复态并报告变化', () async {
    final settings = SettingsRegistry(keys: kAllSettingsKeys);
    build(settings: settings);
    await seedSession(
      PlaybackSession(
        tracks: [_track('a')],
        index: 0,
        position: const Duration(seconds: 12),
      ),
    );
    expect(await session.load(), isTrue);

    // 远端同步应用关闭值（协调者尚未看见）→ 重载钩子撤下恢复态。
    await settings.write(kRestoreSessionEnabled, false);
    expect(await session.reloadRestoreSessionPreference(), isTrue);
    expect(session.restoreSessionEnabled, isFalse);
    expect(session.hasRestoredSession, isFalse);
    expect(session.phase, PlaybackSessionPhase.idle);

    // 再 reload：值未变 → 不报告变化。
    expect(await session.reloadRestoreSessionPreference(), isFalse);
  });

  test('reloadRestoreSessionPreference：远端开启开关重新装载并报告变化', () async {
    SharedPreferences.setMockInitialValues({
      kRestoreSessionEnabled.name: false,
    });
    final settings = SettingsRegistry(keys: kAllSettingsKeys);
    build(settings: settings);
    await seedSession(
      PlaybackSession(
        tracks: [_track('a')],
        index: 0,
        position: const Duration(seconds: 12),
      ),
    );
    expect(await session.load(), isFalse, reason: '关闭时不装载');
    expect(session.phase, PlaybackSessionPhase.idle);

    // 远端同步应用开启值 → 重载钩子重新装载恢复态。
    await settings.write(kRestoreSessionEnabled, true);
    expect(await session.reloadRestoreSessionPreference(), isTrue);
    expect(session.restoreSessionEnabled, isTrue);
    expect(session.hasRestoredSession, isTrue);
    expect(session.displaySnapshot.current?.id.id, 'a');

    // 已装载：再 reload 值未变 → 不报告变化。
    expect(await session.reloadRestoreSessionPreference(), isFalse);
  });

  test('reloadRestoreSessionPreference：开启但无会话时不报告变化', () async {
    SharedPreferences.setMockInitialValues({
      kRestoreSessionEnabled.name: false,
    });
    final settings = SettingsRegistry(keys: kAllSettingsKeys);
    build(settings: settings);

    await settings.write(kRestoreSessionEnabled, true);
    expect(await session.reloadRestoreSessionPreference(), isFalse);
    expect(session.restoreSessionEnabled, isTrue);
    expect(session.phase, PlaybackSessionPhase.idle);
  });

  test('reloadFromStore：远端删除会话撤下恢复态；有会话则重新装载', () async {
    build();
    await seedSession(PlaybackSession(tracks: [_track('a')], index: 0));
    expect(await session.load(), isTrue);

    // 远端删除会话：撤下本地恢复态并报告变化。
    await PlaybackSessionStore().clear();
    expect(await session.reloadFromStore(), isTrue);
    expect(session.hasRestoredSession, isFalse);
    expect(session.phase, PlaybackSessionPhase.idle);

    // 远端写回新会话：重新装载。
    await seedSession(PlaybackSession(tracks: [_track('b')], index: 0));
    expect(await session.reloadFromStore(), isTrue);
    expect(session.hasRestoredSession, isTrue);
    expect(session.displaySnapshot.current?.id.id, 'b');

    // 真实播放中：恢复数据不覆盖它。
    backend.emitFrame(_live(_track('c')));
    expect(await session.reloadFromStore(), isFalse);
    expect(session.displaySnapshot.current?.id.id, 'c');
  });

  test('恢复曲目展示回调：装载时报告恢复曲目（不落盘、不写历史）', () async {
    final restored = <Track>[];
    build(onRestoredTrack: restored.add);
    await seedSession(
      PlaybackSession(
        tracks: [_track('a'), _track('b')],
        index: 1,
        position: const Duration(seconds: 5),
      ),
    );

    expect(await session.load(), isTrue);
    expect(restored.map((track) => track.id.id), ['b']);
    // 装载不进写路径：恢复曲目并未真正起播。
    expect(store.calls, isEmpty);
  });

  test('标题元数据：live 只替换对象不重新取链，会话落盘新标题', () async {
    build();
    backend.emitFrame(_live(_track('a'), position: Duration.zero));
    expect(session.phase, PlaybackSessionPhase.live);
    backend.calls.clear();
    final renamed = _track('a').copyWith(title: '新标题');
    await session.updateTrackMetadata(renamed);
    expect(
      backend.calls.where((call) => call.startsWith('replaceQueueTrack')),
      isEmpty,
    );
    expect(backend.calls, contains('updateQueueTrackMetadata:fake:a'));
    expect(session.displaySnapshot.current?.title, '新标题');
    expect(store.saves.last.current?.title, '新标题');
  });

  test('标题元数据：恢复态当前曲目显示新标题并落盘', () async {
    build();
    await seedSession(
      PlaybackSession(tracks: [_track('a'), _track('b')], index: 0),
    );
    await session.load();
    expect(session.phase, PlaybackSessionPhase.restored);
    final renamed = _track('a').copyWith(title: '新标题');
    await session.updateTrackMetadata(renamed);
    expect(session.displaySnapshot.current?.title, '新标题');
    expect(store.saves.last.current?.title, '新标题');
  });

  test('并发在途保存 + 标题更新：最终会话与当前曲目都是新标题', () async {
    build(persistStore: true);
    backend.emitFrame(_live(_track('a'), position: Duration.zero));
    final seek = session.seekToPosition(const Duration(seconds: 5));
    final update = session.updateTrackMetadata(
      _track('a').copyWith(title: '新标题'),
    );
    await Future.wait([seek, update]);
    await store.pendingWrite;
    final persisted = await PlaybackSessionStore().load();
    expect(persisted!.current?.title, '新标题');
    expect(session.displaySnapshot.current?.title, '新标题');
  });

  test('展示元数据防抖：窗口内多次补图合并为一次写入且保留最新快照', () {
    fakeAsync((async) {
      build(displayMetadataDebounce: const Duration(milliseconds: 1500));
      const context = PlaybackContext(name: '收藏', type: 'lx', uri: 'lx:收藏');
      final a = _track('a');
      final b = _track('b');
      backend.emitFrame(
        _live(
          b,
          queue: [a, b],
          index: 1,
          position: const Duration(seconds: 5),
          mode: PlayMode.shuffle,
          context: context,
        ),
      );
      expect(store.saves, hasLength(1));

      final aWithArt = a.copyWith(
        artwork: Artwork(uri: Uri.parse('https://img.example/a.jpg')),
      );
      final bWithArt = b.copyWith(
        artwork: Artwork(uri: Uri.parse('https://img.example/b.jpg')),
      );
      backend.emitFrame(
        _live(
          b,
          queue: [aWithArt, b],
          index: 1,
          position: const Duration(seconds: 6),
          mode: PlayMode.shuffle,
          context: context,
        ),
      );
      backend.emitFrame(
        _live(
          bWithArt,
          queue: [aWithArt, bWithArt],
          index: 1,
          position: const Duration(seconds: 7),
          mode: PlayMode.shuffle,
          context: context,
        ),
      );
      expect(store.saves, hasLength(1), reason: '窗口内展示元数据变化不立即重写');

      async.elapse(const Duration(milliseconds: 1499));
      expect(store.saves, hasLength(1));
      async.elapse(const Duration(milliseconds: 1));
      expect(store.saves, hasLength(2), reason: '窗口内多次补图只触发一次写入');
      final saved = store.saves.last;
      expect(saved.tracks.map((track) => track.artwork?.uri.toString()), [
        'https://img.example/a.jpg',
        'https://img.example/b.jpg',
      ]);
      expect(saved.tracks.map((track) => track.payload['songmid']), [
        'mid_a',
        'mid_b',
      ]);
      expect(saved.index, 1);
      expect(saved.position, const Duration(seconds: 7));
      expect(saved.mode, PlayMode.shuffle);
      expect(saved.context?.name, '收藏');

      async.elapse(const Duration(seconds: 2));
      expect(store.saves, hasLength(2), reason: '冲刷后定时器不得再次写');
    });
  });

  test('展示元数据待写时暂停立即冲刷，窗口结束后不重复写', () {
    fakeAsync((async) {
      build(displayMetadataDebounce: const Duration(milliseconds: 1500));
      final a = _track('a');
      backend.emitFrame(_live(a, position: const Duration(seconds: 5)));
      expect(store.saves, hasLength(1));

      final withArt = a.copyWith(
        artwork: Artwork(uri: Uri.parse('https://img.example/a.jpg')),
      );
      backend.emitFrame(
        _live(withArt, position: const Duration(seconds: 9), playing: true),
      );
      expect(store.saves, hasLength(1));

      var paused = false;
      unawaited(session.pause().whenComplete(() => paused = true));
      async.flushMicrotasks();
      expect(paused, isTrue);
      expect(store.saves, hasLength(2));
      expect(
        store.saves.last.current?.artwork?.uri.toString(),
        'https://img.example/a.jpg',
      );
      expect(store.saves.last.position, const Duration(seconds: 9));

      async.elapse(const Duration(seconds: 2));
      expect(store.saves, hasLength(2), reason: '暂停冲刷后旧定时器不重复落盘');
    });
  });

  test('展示元数据待写时队列结构 / 模式 / 上下文变化立即写并取消定时器', () {
    fakeAsync((async) {
      build(displayMetadataDebounce: const Duration(milliseconds: 1500));
      final a = _track('a');
      final b = _track('b');
      backend.emitFrame(
        _live(a, queue: [a, b], position: const Duration(seconds: 1)),
      );
      expect(store.saves, hasLength(1));

      final aWithArt = a.copyWith(
        artwork: Artwork(uri: Uri.parse('https://img.example/a.jpg')),
      );
      backend.emitFrame(
        _live(
          aWithArt,
          queue: [aWithArt, b],
          position: const Duration(seconds: 2),
        ),
      );
      expect(store.saves, hasLength(1));

      // 队列结构变化（追加）立即写，包含待写封面元数据。
      backend.emitFrame(
        _live(
          aWithArt,
          queue: [aWithArt, b, _track('c')],
          position: const Duration(seconds: 2),
        ),
      );
      expect(store.saves, hasLength(2));
      expect(store.saves.last.tracks, hasLength(3));
      expect(
        store.saves.last.tracks.first.artwork?.uri.toString(),
        'https://img.example/a.jpg',
      );

      // 模式 / 上下文变化同样立即写，不被防抖吞掉。
      final bWithArt = b.copyWith(
        artwork: Artwork(uri: Uri.parse('https://img.example/b.jpg')),
      );
      backend.emitFrame(
        _live(
          aWithArt,
          queue: [aWithArt, bWithArt, _track('c')],
          position: const Duration(seconds: 2),
        ),
      );
      expect(store.saves, hasLength(2));
      backend.emitFrame(
        _live(
          aWithArt,
          queue: [aWithArt, bWithArt, _track('c')],
          position: const Duration(seconds: 2),
          mode: PlayMode.singleRepeat,
        ),
      );
      expect(store.saves, hasLength(3));
      expect(store.saves.last.mode, PlayMode.singleRepeat);
      expect(
        store.saves.last.tracks[1].artwork?.uri.toString(),
        'https://img.example/b.jpg',
      );

      final aWithAlbum = aWithArt.copyWith(album: '新专辑');
      backend.emitFrame(
        _live(
          aWithAlbum,
          queue: [aWithAlbum, bWithArt, _track('c')],
          position: const Duration(seconds: 2),
          mode: PlayMode.singleRepeat,
        ),
      );
      expect(store.saves, hasLength(3));
      backend.emitFrame(
        _live(
          aWithAlbum,
          queue: [aWithAlbum, bWithArt, _track('c')],
          position: const Duration(seconds: 2),
          mode: PlayMode.singleRepeat,
          context: const PlaybackContext(name: '队列', type: 'lx', uri: 'lx:队列'),
        ),
      );
      expect(store.saves, hasLength(4));
      expect(store.saves.last.context?.name, '队列');
      expect(store.saves.last.tracks.first.album, '新专辑');

      async.elapse(const Duration(seconds: 2));
      expect(store.saves, hasLength(4), reason: '立即写入后不再补写旧快照');
    });
  });

  test('flushSession / 退后台 / pendingWrite 都立即冲刷待写展示元数据', () async {
    final policy = PlaybackPowerPolicy();
    addTearDown(policy.dispose);
    build(
      persistStore: true,
      powerPolicy: policy,
      displayMetadataDebounce: const Duration(milliseconds: 60),
    );
    final a = _track('a');
    backend.emitFrame(_live(a, position: const Duration(seconds: 5)));
    expect(store.calls, ['save']);

    final withArt = a.copyWith(
      artwork: Artwork(uri: Uri.parse('https://img.example/a.jpg')),
    );
    backend.emitFrame(
      _live(withArt, position: const Duration(seconds: 7), playing: true),
    );
    expect(store.calls, ['save'], reason: '展示元数据等待防抖');

    // 退后台走 flushSession：立即冲刷并等落盘（生命周期回调无法 await）。
    policy.markBackground();
    expect(store.calls, ['save', 'save']);
    await session.pendingWrite;
    final persistedAfterBackground = await PlaybackSessionStore().load();
    expect(
      persistedAfterBackground!.current?.artwork?.uri.toString(),
      'https://img.example/a.jpg',
    );
    expect(persistedAfterBackground.position, const Duration(seconds: 7));

    // 再次进入待写状态：await pendingWrite 同样先冲刷，避免调用方排在
    // 迟到的旧快照前面。
    final retitled = withArt.copyWith(title: '新标题');
    backend.emitFrame(
      _live(retitled, position: const Duration(seconds: 8), playing: true),
    );
    expect(store.calls, ['save', 'save']);
    await session.pendingWrite;
    expect(store.calls, ['save', 'save', 'save']);
    final persistedAfterPending = await PlaybackSessionStore().load();
    expect(persistedAfterPending!.current?.title, '新标题');
    expect(persistedAfterPending.position, const Duration(seconds: 8));

    // 退出入口显式 flush：即使没有展示变更也刷新最新进度并等待写完。
    backend.emitFrame(
      _live(retitled, position: const Duration(seconds: 12), playing: true),
    );
    await session.flushSession();
    expect(
      (await PlaybackSessionStore().load())?.position,
      const Duration(seconds: 12),
    );
  });

  test('纯进度 tick 不取消待写展示元数据，最终落盘最新进度', () {
    fakeAsync((async) {
      build(displayMetadataDebounce: const Duration(milliseconds: 1500));
      final a = _track('a');
      backend.emitFrame(_live(a, position: const Duration(seconds: 1)));
      expect(store.saves, hasLength(1));

      final withArt = a.copyWith(
        artwork: Artwork(uri: Uri.parse('https://img.example/a.jpg')),
      );
      backend.emitFrame(_live(withArt, position: const Duration(seconds: 2)));
      // 同一队列 + 新封面下的纯进度 tick：不触发写入、也不取消防抖。
      backend.emitFrame(_live(withArt, position: const Duration(seconds: 3)));
      expect(store.saves, hasLength(1));

      async.elapse(const Duration(milliseconds: 1500));
      expect(store.saves, hasLength(2));
      expect(
        store.saves.last.current?.artwork?.uri.toString(),
        'https://img.example/a.jpg',
      );
      expect(store.saves.last.position, const Duration(seconds: 3));
    });
  });

  test('同帧展示元数据 + 结构变化立即写一次，不走防抖', () {
    fakeAsync((async) {
      build(displayMetadataDebounce: const Duration(milliseconds: 1500));
      final a = _track('a');
      final b = _track('b');
      backend.emitFrame(
        _live(a, queue: [a, b], position: const Duration(seconds: 1)),
      );
      expect(store.saves, hasLength(1));

      final aWithArt = a.copyWith(
        artwork: Artwork(uri: Uri.parse('https://img.example/a.jpg')),
      );
      backend.emitFrame(
        _live(
          aWithArt,
          queue: [aWithArt, b, _track('c')],
          position: const Duration(seconds: 2),
        ),
      );
      expect(store.saves, hasLength(2));
      expect(store.saves.last.tracks, hasLength(3));
      expect(
        store.saves.last.current?.artwork?.uri.toString(),
        'https://img.example/a.jpg',
      );

      async.elapse(const Duration(seconds: 2));
      expect(store.saves, hasLength(2));
    });
  });

  test('暂停→播放同帧带展示元数据变化：自动续播立即落盘', () {
    fakeAsync((async) {
      build(displayMetadataDebounce: const Duration(milliseconds: 1500));
      final a = _track('a');
      backend.emitFrame(
        _live(a, playing: false, position: const Duration(seconds: 5)),
      );
      expect(store.saves, hasLength(1));

      final withArt = a.copyWith(
        artwork: Artwork(uri: Uri.parse('https://img.example/a.jpg')),
      );
      backend.emitFrame(
        _live(withArt, playing: true, position: const Duration(seconds: 6)),
      );
      expect(store.saves, hasLength(2), reason: '暂停→播放同帧变化不等防抖');
      expect(
        store.saves.last.current?.artwork?.uri.toString(),
        'https://img.example/a.jpg',
      );
      expect(store.saves.last.position, const Duration(seconds: 6));

      async.elapse(const Duration(seconds: 2));
      expect(store.saves, hasLength(2));
    });
  });

  test('显式 play 同帧带展示元数据变化：只经 force 提交一次', () {
    fakeAsync((async) {
      final resumeFacade = _ResumeWithMetadataFacade();
      build(
        backendOverride: resumeFacade,
        displayMetadataDebounce: const Duration(milliseconds: 1500),
      );
      final a = _track('a');
      backend.emitFrame(
        _live(a, playing: false, position: const Duration(seconds: 5)),
      );
      expect(store.saves, hasLength(1));

      resumeFacade.artworkTrack = a.copyWith(
        artwork: Artwork(uri: Uri.parse('https://img.example/a.jpg')),
      );
      var played = false;
      unawaited(session.play().whenComplete(() => played = true));
      async.flushMicrotasks();
      expect(played, isTrue);
      expect(backend.calls, contains('play'));
      expect(
        store.saves,
        hasLength(2),
        reason: '同帧展示元数据与 play 的 force 提交合并为一次',
      );
      expect(
        store.saves.last.current?.artwork?.uri.toString(),
        'https://img.example/a.jpg',
      );

      async.elapse(const Duration(seconds: 2));
      expect(store.saves, hasLength(2));
    });
  });

  test('applyRemote / clearRemote 取消待写展示元数据且不触发本地 onSaved', () {
    fakeAsync((async) {
      build(
        displayMetadataDebounce: const Duration(milliseconds: 1500),
        notifySavedOnOverride: true,
      );
      var saved = 0;
      store.onSaved = () => saved++;
      final a = _track('a');
      backend.emitFrame(_live(a, position: const Duration(seconds: 2)));
      expect(store.calls, ['save']);
      expect(saved, 1);

      final withArt = a.copyWith(
        artwork: Artwork(uri: Uri.parse('https://img.example/a.jpg')),
      );
      backend.emitFrame(_live(withArt, position: const Duration(seconds: 4)));
      expect(store.saves, hasLength(1));

      var applied = false;
      unawaited(
        session
            .applyRemote({
              PlaybackSessionStore.savedAtKey: 9000,
              'index': 0,
              'positionMs': 1000,
              'mode': 'sequential',
              'tracks': [
                {
                  'sourceKey': 'fake',
                  'id': 'remote',
                  'title': 'Remote',
                  'origin': 'lx',
                  'payload': const <String, Object?>{},
                },
              ],
            })
            .whenComplete(() => applied = true),
      );
      async.flushMicrotasks();
      expect(applied, isTrue);
      expect(store.calls, [
        'save',
        'saveRaw',
      ], reason: '远端覆盖优先：取消防抖，不产生额外本地 save');
      expect(store.saves, hasLength(1));
      expect(saved, 1, reason: '取消防抖不触发 onSaved 同步登记');

      // 再产生一段待写展示元数据后远端删除：同样只清除、不先落本地。
      final withArt2 = withArt.copyWith(
        artwork: Artwork(uri: Uri.parse('https://img.example/a2.jpg')),
      );
      backend.emitFrame(_live(withArt2, position: const Duration(seconds: 5)));
      var cleared = false;
      unawaited(session.clearRemote().whenComplete(() => cleared = true));
      async.flushMicrotasks();
      expect(cleared, isTrue);
      expect(store.calls, ['save', 'saveRaw', 'clear']);
      expect(store.saves, hasLength(1));
      expect(saved, 1);

      async.elapse(const Duration(seconds: 2));
      expect(store.calls, ['save', 'saveRaw', 'clear']);
      expect(saved, 1);
    });
  });

  test('applyRemote / clearRemote 排在在途本地保存之后：远端覆盖与删除生效', () async {
    build(persistStore: true);
    final a = _track('a');
    backend.emitFrame(_live(a, position: const Duration(seconds: 1)));
    final remoteFuture = session.applyRemote({
      PlaybackSessionStore.savedAtKey: 9000,
      'index': 0,
      'positionMs': 1000,
      'mode': 'sequential',
      'tracks': [
        {
          'sourceKey': 'fake',
          'id': 'remote',
          'title': 'Remote',
          'origin': 'lx',
          'payload': const <String, Object?>{},
        },
      ],
    });
    expect(store.calls, ['save', 'saveRaw']);
    await remoteFuture;
    await session.pendingWrite;
    final raw = await session.loadRaw();
    expect(raw![PlaybackSessionStore.savedAtKey], 9000);
    expect((raw['tracks'] as List).single['title'], 'Remote');

    // 本地保存再次在途时远端删除：清除排在保存之后，不被旧写复活。
    backend.emitFrame(_live(_track('c'), position: const Duration(seconds: 2)));
    final clearFuture = session.clearRemote();
    expect(store.calls, ['save', 'saveRaw', 'save', 'clear']);
    await clearFuture;
    await session.pendingWrite;
    expect(await session.loadRaw(), isNull);
  });

  test('stopPlayback 取消待写展示元数据；stop 先冲刷再停', () {
    fakeAsync((async) {
      build(displayMetadataDebounce: const Duration(milliseconds: 1500));
      final a = _track('a');
      backend.emitFrame(_live(a, position: const Duration(seconds: 1)));
      final withArt = a.copyWith(
        artwork: Artwork(uri: Uri.parse('https://img.example/a.jpg')),
      );
      backend.emitFrame(_live(withArt, position: const Duration(seconds: 2)));
      expect(store.saves, hasLength(1));

      var stopped = false;
      unawaited(session.stopPlayback().whenComplete(() => stopped = true));
      async.flushMicrotasks();
      expect(stopped, isTrue);
      expect(store.calls, ['save', 'clear']);
      expect(store.saves, hasLength(1));

      async.elapse(const Duration(seconds: 2));
      expect(store.calls, ['save', 'clear']);
    });

    fakeAsync((async) {
      build(displayMetadataDebounce: const Duration(milliseconds: 1500));
      final a = _track('a');
      backend.emitFrame(_live(a, position: const Duration(seconds: 1)));
      final withArt = a.copyWith(
        artwork: Artwork(uri: Uri.parse('https://img.example/a.jpg')),
      );
      backend.emitFrame(_live(withArt, position: const Duration(seconds: 2)));
      expect(store.saves, hasLength(1));

      var stopped = false;
      unawaited(session.stop().whenComplete(() => stopped = true));
      async.flushMicrotasks();
      expect(stopped, isTrue);
      expect(store.calls, ['save', 'save']);
      expect(
        store.saves.last.current?.artwork?.uri.toString(),
        'https://img.example/a.jpg',
      );
      expect(backend.calls.last, 'stop');

      async.elapse(const Duration(seconds: 2));
      expect(store.saves, hasLength(2));
    });
  });

  test('大队列批量补图合并后 store 层 saveAllEncoded 只写一次', () async {
    final repository = _CountingSessionRepository();
    build(
      persistStore: true,
      repository: repository,
      displayMetadataDebounce: const Duration(seconds: 10),
    );
    final tracks = [
      for (var i = 0; i < 280; i++)
        Track(
          id: TrackId('fake', '$i'),
          title: 'Title $i',
          artists: [Artist(name: 'Artist $i')],
          origin: TrackOrigin.lx,
          payload: {'songmid': 'mid_$i', 'blob': 'x' * 4096},
        ),
    ];
    backend.emitFrame(
      _live(
        tracks.first,
        queue: tracks,
        index: 0,
        position: const Duration(seconds: 1),
      ),
    );
    await session.pendingWrite;
    expect(repository.saveAllEncodedCalls, 1);

    repository.saveAllEncodedCalls = 0;
    final firstWithArt = tracks[0].copyWith(
      artwork: Artwork(uri: Uri.parse('https://img.example/0.jpg')),
    );
    final secondWithArt = tracks[1].copyWith(
      artwork: Artwork(uri: Uri.parse('https://img.example/1.jpg')),
    );
    backend.emitFrame(
      _live(
        firstWithArt,
        queue: [firstWithArt, ...tracks.sublist(1)],
        index: 0,
        position: const Duration(seconds: 2),
      ),
    );
    backend.emitFrame(
      _live(
        firstWithArt,
        queue: [firstWithArt, secondWithArt, ...tracks.sublist(2)],
        index: 0,
        position: const Duration(seconds: 3),
      ),
    );
    expect(repository.saveAllEncodedCalls, 0, reason: '防抖窗口内不写 payload');

    await session.pendingWrite;
    expect(repository.saveAllEncodedCalls, 1, reason: '多次补图只产生一次 MB 级写');
    final raw = await PlaybackSessionStore().loadRaw();
    final savedTracks = (raw!['tracks'] as List).cast<Map>();
    expect(savedTracks[0]['artwork'], 'https://img.example/0.jpg');
    expect(savedTracks[1]['artwork'], 'https://img.example/1.jpg');
    expect(raw['positionMs'], 3000);
  });

  test('dispose 清理展示元数据防抖定时器（拆线丢弃未写展示元数据）', () {
    fakeAsync((async) {
      build(displayMetadataDebounce: const Duration(milliseconds: 1500));
      final a = _track('a');
      backend.emitFrame(_live(a, position: const Duration(seconds: 1)));
      final withArt = a.copyWith(
        artwork: Artwork(uri: Uri.parse('https://img.example/a.jpg')),
      );
      backend.emitFrame(_live(withArt, position: const Duration(seconds: 2)));
      expect(store.saves, hasLength(1));

      session.dispose();
      async.elapse(const Duration(seconds: 2));
      expect(store.saves, hasLength(1), reason: '拆线后定时器不得触发写入');
    });
  });
}

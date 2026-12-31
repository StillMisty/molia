import 'package:flutter_test/flutter_test.dart';
import 'package:molia/data/mapping/track_mapper.dart';
import 'package:molia/data/playback/playback_engine.dart';
import 'package:molia/domain/models/failure.dart';
import 'package:molia/domain/models/playback.dart';
import 'package:molia/domain/models/track.dart';
import 'package:molia/domain/ports/music_source.dart' show PlayableStream;
import 'package:molia/domain/ports/playback_facade.dart';
import 'package:molia/domain/models/play_mode.dart';
import 'package:molia/playback/local_playback_service.dart';
import 'package:molia/playback/queue_projection.dart';
import 'package:molia/sources/source_track.dart';

/// 覆写状态的假服务：不触碰 just_audio 平台通道，只验证引擎的映射/命令。
class _FakeService extends LocalPlaybackService {
  _FakeService()
    : super(
        resolver: (track, {String? quality}) async =>
            PlayableStream(Uri.parse('http://127.0.0.1/a.wav')),
      );

  final List<SourceTrack> _queue = [];
  int _index = -1;
  bool _playing = false;
  final bool _loading = false;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  SourceFailure? _error;
  PlayMode _mode = PlayMode.sequential;
  String? _contextName;

  /// 队列内容版本号：与真实服务同口径，只在队列内容变更时自增。
  int _queueRevision = 0;

  /// 当前洗牌排列（仅在 shuffle 模式下参与投影）。
  List<int>? _shuffleIndices;

  /// 播放顺序栈的最近一首（投影 previous 优先读它）。
  int? _previousIndex;

  /// 播放顺序栈的次近一首（投影 previousOfPrevious 优先读它）。
  int? _previousOfPreviousIndex;

  /// `queueProjection` 的求值次数：用来钉住「一次快照只求一次投影」。
  int projectionBuilds = 0;

  int playTracksCalls = 0;
  int playQueueIndexCalls = 0;
  int stopCalls = 0;
  final List<String> calls = [];

  /// 最近一次 playTracks 收到的洗牌排列（断言 load 透传恢复态顺序）。
  List<int>? lastShuffleIndices;

  @override
  bool get hasTrack => _index >= 0 && _index < _queue.length;

  @override
  bool get isPlaying => _playing;

  @override
  bool get isLoading => _loading;

  @override
  PlayMode get mode => _mode;

  @override
  SourceFailure? get lastError => _error;

  @override
  SourceTrack? get currentSourceTrack => hasTrack ? _queue[_index] : null;

  @override
  Duration get position => _position;

  @override
  Duration get duration => _duration;

  @override
  List<SourceTrack> get queueTracks => List.unmodifiable(_queue);

  @override
  int get currentIndex => _index;

  @override
  int get queueRevision => _queueRevision;

  @override
  String? get contextName => _contextName;

  /// 与真实服务同源（`projectQueue`）；生产侧用一次性投影，由本 getter
  /// 统一供数。
  @override
  QueueProjection<SourceTrack> get queueProjection {
    projectionBuilds++;
    return projectQueue(
      _queue,
      currentIndex: _index,
      mode: _mode,
      order: QueueOrder(
        shuffleIndices: _mode == PlayMode.shuffle ? _shuffleIndices : null,
        previousIndex: _previousIndex,
        previousOfPreviousIndex: _previousOfPreviousIndex,
      ),
      idOf: (track) => track.id,
    );
  }

  void seed(
    List<SourceTrack> tracks, {
    int index = 0,
    String? contextName,
    bool playing = true,
    Duration duration = Duration.zero,
    Duration position = Duration.zero,
    SourceFailure? error,
    PlayMode? mode,
    List<int>? shuffleIndices,
    int? previousIndex,
    int? previousOfPreviousIndex,
  }) {
    _queue
      ..clear()
      ..addAll(tracks);
    _queueRevision++;
    _index = index;
    _contextName = contextName;
    _playing = playing;
    _duration = duration;
    _position = position;
    _error = error;
    if (mode != null) _mode = mode;
    _shuffleIndices = shuffleIndices;
    _previousIndex = previousIndex;
    _previousOfPreviousIndex = previousOfPreviousIndex;
    notifyChanges();
  }

  void change({bool? playing, Duration? position, SourceFailure? error}) {
    if (playing != null) _playing = playing;
    if (position != null) _position = position;
    if (error != null) _error = error;
    notifyChanges();
  }

  @override
  Future<void> playTracks(
    List<SourceTrack> tracks,
    int index, {
    String? contextName,
    List<int>? shuffleIndices,
  }) async {
    playTracksCalls++;
    calls.add('playTracks');
    lastShuffleIndices = shuffleIndices;
    seed(
      tracks,
      index: index.clamp(0, tracks.length - 1),
      contextName: contextName,
    );
  }

  @override
  Future<void> playQueueIndex(int index) async {
    playQueueIndexCalls++;
    calls.add('playQueueIndex');
    _index = index;
    notifyChanges();
  }

  String? _currentQuality;

  @override
  String? get currentQuality => _currentQuality;

  @override
  Future<void> setCurrentQuality(String quality) async {
    calls.add('setCurrentQuality:$quality');
    _currentQuality = quality;
    notifyChanges();
  }

  final List<List<SourceTrack>> enqueued = [];

  @override
  Future<void> enqueueTracks(List<SourceTrack> tracks) async {
    calls.add('enqueueTracks');
    enqueued.add(List.of(tracks));
    _queue.addAll(tracks);
    _queueRevision++;
    notifyChanges();
  }

  int? lastMoveFrom;
  int? lastMoveTo;
  int? lastRemovedIndex;
  bool moveResult = true;
  bool removeResult = true;

  @override
  bool moveQueueIndex(int from, int to) {
    calls.add('moveQueueIndex');
    lastMoveFrom = from;
    lastMoveTo = to;
    return moveResult;
  }

  @override
  bool removeQueueIndex(int index) {
    calls.add('removeQueueIndex');
    lastRemovedIndex = index;
    return removeResult;
  }

  @override
  Future<void> toggle() async {
    calls.add('toggle');
    _playing = !_playing;
    notifyChanges();
  }

  /// 模拟服务侧夹取 seek 落点（如超过时长 / 源重载）。
  Duration? clampSeekTo;

  /// 模拟服务侧 seek 异常。
  Object? seekError;

  @override
  Future<void> seek(Duration position) async {
    calls.add('seek');
    final error = seekError;
    if (error != null) {
      notifyChanges();
      throw error;
    }
    final clamp = clampSeekTo;
    _position = clamp != null && position > clamp ? clamp : position;
    notifyChanges();
  }

  final List<double> volumes = [];
  final List<PlaybackOutputVolume> outputVolumes = [];

  @override
  Future<void> setVolume(double volume) async {
    calls.add('setVolume');
    volumes.add(volume);
    outputVolumes.add(PlaybackOutputVolume(volume: volume, muted: false));
  }

  @override
  Future<void> setOutputVolume({
    required double volume,
    required bool muted,
  }) async {
    calls.add('setOutputVolume');
    volumes.add(muted ? 0.0 : volume);
    outputVolumes.add(PlaybackOutputVolume(volume: volume, muted: muted));
  }

  @override
  Future<void> skipToNext() async => calls.add('next');

  @override
  Future<void> skipToPrevious() async => calls.add('previous');

  @override
  Future<void> setMode(PlayMode mode) async {
    calls.add('setMode');
    _mode = mode;
    notifyChanges();
  }

  @override
  Future<void> stop({bool clear = true}) async {
    stopCalls++;
    calls.add('stop');
    _index = -1;
    _queue.clear();
    _queueRevision++;
    _playing = false;
    notifyChanges();
  }

  /// 换源：记录并原地替换（模拟真实服务按 id 全量命中）。
  final Map<String, SourceTrack> replacedTracks = {};

  @override
  Future<void> replaceQueueTrack(String trackId, SourceTrack track) async {
    calls.add('replaceQueueTrack');
    replacedTracks[trackId] = track;
    var hit = false;
    for (var i = 0; i < _queue.length; i++) {
      if (_queue[i].id == trackId) {
        _queue[i] = track;
        hit = true;
      }
    }
    if (!hit) return;
    _queueRevision++;
    notifyChanges();
  }

  /// 元数据更新：与真实服务同口径，按 id 替换全部命中项并自增版本号。
  @override
  Future<void> updateQueueTrackMetadata(
    String trackId,
    SourceTrack track,
  ) async {
    calls.add('updateQueueTrackMetadata');
    metadataUpdates[trackId] = track;
    var hit = false;
    for (var i = 0; i < _queue.length; i++) {
      if (_queue[i].id != trackId) continue;
      _queue[i] = track;
      hit = true;
    }
    if (!hit) return;
    _queueRevision++;
    notifyChanges();
  }

  final Map<String, SourceTrack> metadataUpdates = {};

  /// 补图：与真实服务同口径，封面真变了才替换并自增版本号。
  @override
  void updateTrackArtwork(String trackId, String? coverUrl) {
    final index = _queue.indexWhere((track) => track.id == trackId);
    if (index < 0) return;
    final old = _queue[index];
    final next = (coverUrl == null || coverUrl.isEmpty) ? null : coverUrl;
    if (old.coverUrl == next) return;
    _queue[index] = old.copyWith(coverUrl: next);
    _queueRevision++;
    notifyChanges();
  }
}

SourceTrack _source(String id, {String title = 'Title'}) => SourceTrack(
  sourceKey: 'fake',
  origin: 'lx',
  title: title,
  artist: 'Artist',
  album: 'Album',
  coverUrl: 'https://img.example/$id.jpg',
  duration: const Duration(seconds: 30),
  raw: {'id': id, 'extra': 'raw-$id'},
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeService service;
  late PlaybackEngine engine;

  setUp(() {
    service = _FakeService();
    engine = PlaybackEngine(service: service);
  });

  tearDown(() {
    engine.dispose();
    service.dispose();
  });

  test('enqueueTracks 转换后追加队列（快照队列增长，不打断当前）', () async {
    service.seed([_source('a')], index: 0, playing: true);
    final before = engine.snapshot.value.queue.length;

    await engine.enqueueTracks([trackFromSourceTrack(_source('b'))]);

    expect(service.calls, contains('enqueueTracks'));
    expect(service.enqueued.single.single.id, 'fake:b');
    final snapshot = engine.snapshot.value;
    expect(snapshot.queue.length, before + 1);
    expect(snapshot.queue.last.id.id, 'b');
    expect(snapshot.current?.id.id, 'a', reason: '当前曲目不变');
  });

  test('队列编辑：转发服务并把变化结果回给调用方', () async {
    service.seed([_source('a'), _source('b'), _source('c')], index: 0);

    expect(await engine.moveQueueIndex(2, 1), isTrue);
    expect(service.lastMoveFrom, 2);
    expect(service.lastMoveTo, 1);

    service.removeResult = false;
    expect(await engine.removeQueueIndex(2), isFalse);
    expect(service.lastRemovedIndex, 2);
    expect(service.calls, contains('removeQueueIndex'));
  });

  test('状态映射：current/queue/next/previous/previousOfPrevious/upNext/duration/context/error', () {
    final a = _source('a');
    final b = _source('b');
    service.seed(
      [a, b],
      index: 0,
      contextName: '集成测试',
      playing: true,
      duration: const Duration(seconds: 42),
      error: SourceFailure.from('LxEngineException: 音源不可用'),
    );

    final snapshot = engine.snapshot.value;
    expect(snapshot.current?.id, const TrackId('fake', 'a'));
    expect(snapshot.queue, hasLength(2));
    expect(snapshot.currentIndex, 0);
    expect(snapshot.next?.id.id, 'b');
    expect(snapshot.upNext.map((t) => t.id.id), ['b']);
    expect(snapshot.previous, isNull);
    expect(snapshot.previousOfPrevious, isNull);

    // 下标回退：previous / previousOfPrevious 透传服务解析结果。
    service.seed([a, b], index: 1, playing: true);
    final atEnd = engine.snapshot.value;
    expect(atEnd.previous?.id.id, 'a');
    expect(atEnd.previousOfPrevious, isNull);
    expect(atEnd.next, isNull);
    expect(snapshot.isPlaying, isTrue);
    expect(snapshot.duration, const Duration(seconds: 42));
    expect(snapshot.context?.name, '集成测试');
    expect(snapshot.error?.kind, FailureKind.scriptError);
  });

  test('position 通道 ≥250ms 变化才发（≤4Hz），换曲直接对齐', () {
    final track = _source('a');
    service.seed([track], index: 0, playing: true);

    var positionNotifies = 0;
    engine.position.addListener(() => positionNotifies++);

    // 首帧对齐到 0 时值未变，不会额外通知。
    for (var ms = 100; ms <= 1000; ms += 100) {
      service.change(position: Duration(milliseconds: ms));
    }
    expect(positionNotifies, 3, reason: '10 次 tick 只发 3 次（≤4Hz）');
    expect(
      engine.position.value,
      const Duration(milliseconds: 900),
      reason: '小于阈值的 tick 不更新通道值（最多滞后 250ms）',
    );

    // 换曲：即使进度回退到 0 也直接对齐，不受阈值抑制。
    service.seed([_source('b')], index: 0, playing: true);
    expect(positionNotifies, 4);
    expect(engine.position.value, Duration.zero);
  });

  test('只经 PlaybackFacade 接口即可驱动命令、快照与进度通道', () async {
    final PlaybackFacade facade = engine;
    final a = _source('a');
    final b = _source('b');
    service.seed([a, b], index: 0, playing: false);

    expect(facade.snapshot.value.current?.id.id, 'a');
    expect(facade.position.value, Duration.zero);

    await facade.play();
    expect(facade.snapshot.value.isPlaying, isTrue);

    await facade.seek(const Duration(seconds: 3));
    expect(facade.position.value, const Duration(seconds: 3));
    expect(facade.snapshot.value.current?.id.id, 'a');

    await facade.next();
    expect(service.calls.last, 'next');

    await facade.playQueueIndex(1);
    expect(facade.snapshot.value.current?.id.id, 'b');
    expect(facade.snapshot.value.currentIndex, 1);

    await facade.setMode(PlayMode.shuffle);
    expect(facade.snapshot.value.mode, PlayMode.shuffle);

    await facade.pause();
    expect(facade.snapshot.value.isPlaying, isFalse);
  });

  test('快照值变才发；position tick 只走独立通道', () {
    final a = _source('a');
    var notifies = 0;
    var positionNotifies = 0;
    engine.snapshot.addListener(() => notifies++);
    engine.position.addListener(() => positionNotifies++);

    service.seed([a], index: 0, playing: true);
    expect(notifies, 1);

    // 相同值（仅重新 notify）→ 快照相等，不发。
    service.change();
    expect(notifies, 1);

    // 位置推进：快照不含 position，不得触发低频通知；进度通道按阈值发。
    service.change(position: const Duration(seconds: 1));
    expect(notifies, 1);
    expect(positionNotifies, 1);
    expect(engine.position.value, const Duration(seconds: 1));
  });

  test('队列 revision 变化：身份缓存裁到当前队列，当前 / 下一首映射复用', () {
    final a = _source('a');
    final b = _source('b');
    service.seed([a, b], index: 0);
    final first = engine.snapshot.value;
    expect(engine.trackCacheLength, 2);

    // 同一批 SourceTrack 对象进入更长队列：当前 / 下一首复用同一 Track。
    service.seed([a, b, _source('c')], index: 0);
    final second = engine.snapshot.value;
    expect(identical(second.current, first.current), isTrue);
    expect(identical(second.queue[0], first.queue[0]), isTrue);
    expect(identical(second.queue[1], first.queue[1]), isTrue);
    expect(engine.trackCacheLength, 3);

    // 整体换队列（上一份身份全部离队）：缓存不能继续膨胀。
    service.seed([_source('a')], index: 0);
    expect(engine.trackCacheLength, 1);
    expect(engine.snapshot.value.queue.single.id.id, 'a');
  });

  test('stop 清空身份缓存', () async {
    service.seed([_source('a'), _source('b')], index: 0);
    expect(engine.trackCacheLength, 2);

    await engine.stop();

    expect(engine.trackCacheLength, 0);
    expect(engine.snapshot.value.queue, isEmpty);
  });

  test('next/previous/previousOfPrevious/upNext 与投影一致：线性模式', () {
    service.seed(
      [_source('a'), _source('b'), _source('c')],
      index: 1,
      mode: PlayMode.sequential,
    );

    var snapshot = engine.snapshot.value;
    expect(snapshot.next?.id.id, 'c');
    expect(snapshot.previous?.id.id, 'a');
    expect(snapshot.previousOfPrevious, isNull);
    expect(snapshot.upNext.map((t) => t.id.id), ['c']);
    expect(snapshot.upNextIndices, [2]);

    // 列表循环队尾：下一首回绕队首，upNext 补上队首到当前之前。
    service.seed(
      [_source('a'), _source('b'), _source('c')],
      index: 2,
      mode: PlayMode.listLoop,
    );
    snapshot = engine.snapshot.value;
    expect(snapshot.next?.id.id, 'a');
    expect(snapshot.previous?.id.id, 'b');
    expect(snapshot.previousOfPrevious?.id.id, 'a');
    expect(snapshot.upNext.map((t) => t.id.id), ['a', 'b']);
    expect(snapshot.upNextIndices, [0, 1]);
  });

  test('next/previous/previousOfPrevious/upNext 与投影一致：shuffle 排列与轮末', () {
    final a = _source('a');
    final b = _source('b');
    final c = _source('c');

    // 排列 [c, a, b]，当前 a：下一首 b，队列前一位不是「上一首」。
    service.seed(
      [a, b, c],
      index: 0,
      mode: PlayMode.shuffle,
      shuffleIndices: const [2, 0, 1],
    );
    var snapshot = engine.snapshot.value;
    expect(snapshot.next?.id.id, 'b');
    expect(snapshot.previous, isNull);
    expect(snapshot.previousOfPrevious, isNull);
    expect(snapshot.upNext.map((t) => t.id.id), ['b']);

    // 轮末：peek 不重洗，next / upNext 为空。
    service.seed(
      [a, b, c],
      index: 1,
      mode: PlayMode.shuffle,
      shuffleIndices: const [2, 0, 1],
    );
    snapshot = engine.snapshot.value;
    expect(snapshot.next, isNull);
    expect(snapshot.previous?.id.id, 'a');
    expect(snapshot.previousOfPrevious, isNull);
    expect(snapshot.upNext, isEmpty);

    // 播放顺序栈优先于队列前一位；次顶存在时再上一首读次顶。
    service.seed(
      [a, b, c],
      index: 1,
      mode: PlayMode.sequential,
      previousIndex: 2,
      previousOfPreviousIndex: 0,
    );
    snapshot = engine.snapshot.value;
    expect(snapshot.previous?.id.id, 'c');
    expect(snapshot.previousOfPrevious?.id.id, 'a');
  });

  test('位置 tick 不重算队列投影（缓存键未变）', () {
    service.seed([_source('a'), _source('b'), _source('c')], index: 1);

    service.projectionBuilds = 0;
    service.change(position: const Duration(seconds: 2));

    expect(service.projectionBuilds, 0);
    expect(engine.position.value, const Duration(seconds: 2));
  });

  test('大队列：位置 tick 复用投影 / upNext，只有下标 / 模式 / 队列变化才重算', () async {
    // 2000 首足以让 O(N) 投影与 upNext 映射在计数上明显；测试只观察次数，
    // 不依赖具体耗时。
    final tracks = [for (var i = 0; i < 2000; i++) _source('$i')];
    service.seed(tracks, index: 1000, mode: PlayMode.listLoop);

    final initial = engine.snapshot.value;
    service.projectionBuilds = 0;

    for (var i = 1; i <= 50; i++) {
      service.change(position: Duration(milliseconds: i * 400));
    }

    final afterTicks = engine.snapshot.value;
    expect(service.projectionBuilds, 0, reason: '位置 tick 不得重算投影');
    expect(engine.position.value, const Duration(milliseconds: 20000));
    expect(identical(afterTicks.queue, initial.queue), isTrue);
    expect(identical(afterTicks.upNext, initial.upNext), isTrue);
    expect(identical(afterTicks.upNextIndices, initial.upNextIndices), isTrue);

    // 下标变化：一次重算，随后再次位置 tick 继续复用。
    await engine.playQueueIndex(1001);
    expect(service.projectionBuilds, 1);
    final afterIndex = engine.snapshot.value;
    service.change(position: const Duration(seconds: 21));
    expect(service.projectionBuilds, 1);
    expect(identical(engine.snapshot.value.upNext, afterIndex.upNext), isTrue);

    // 模式变化：一次重算。
    await engine.setMode(PlayMode.shuffle);
    expect(service.projectionBuilds, 2);

    // 队列内容变化：一次重算。
    await engine.enqueueTracks([trackFromSourceTrack(_source('extra'))]);
    expect(service.projectionBuilds, 3);
  });

  test('队列映射按 queueRevision 复用：位置 / 播放态变化不重建', () {
    service.seed([_source('a'), _source('b')], index: 0);

    final initial = engine.snapshot.value.queue;
    expect(initial, hasLength(2));

    service.change(playing: false, position: const Duration(seconds: 1));

    final afterTick = engine.snapshot.value;
    expect(afterTick.isPlaying, isFalse);
    expect(engine.position.value, const Duration(seconds: 1));
    expect(identical(afterTick.queue, initial), isTrue, reason: '队列未变应复用');
    expect(identical(afterTick.queue[0], initial[0]), isTrue);
  });

  test('queueRevision 变更使队列映射失效', () async {
    service.seed([_source('a'), _source('b')], index: 0);
    final initial = engine.snapshot.value.queue;

    // 追加：队列内容变化 → 重新映射。
    await engine.enqueueTracks([trackFromSourceTrack(_source('c'))]);
    final appended = engine.snapshot.value.queue;
    expect(appended.map((t) => t.id.id), ['a', 'b', 'c']);
    expect(identical(appended, initial), isFalse);

    // 补图：原地替换同样自增版本号 → 新映射，封面更新。
    await engine.updateTrackArtwork(
      'fake:b',
      Uri.parse('https://img.example/b-new.jpg'),
    );
    final artwork = engine.snapshot.value.queue;
    expect(identical(artwork, appended), isFalse);
    expect(artwork[1].artwork?.uri.toString(), 'https://img.example/b-new.jpg');

    // 换源：命中队列 → 失效并反映新曲目。
    await engine.replaceQueueTrack(
      'fake:b',
      trackFromSourceTrack(_source('b', title: '新版本')),
    );
    final replaced = engine.snapshot.value.queue;
    expect(identical(replaced, artwork), isFalse);
    expect(replaced[1].title, '新版本');

    // 清空：停止后队列为空且不复用旧映射。
    await engine.stop();
    expect(engine.snapshot.value.queue, isEmpty);
    expect(identical(engine.snapshot.value.queue, replaced), isFalse);
  });

  test('load 委托 playTracks 且 raw 原样回传', () async {
    final domainA = trackFromSourceTrack(_source('a'));
    final domainB = trackFromSourceTrack(_source('b'));

    await engine.playTracks(
      PlaybackRequest(
        tracks: [domainA, domainB],
        startIndex: 1,
        context: const PlaybackContext(name: 'ctx', type: 'lx', uri: 'lx:ctx'),
      ),
    );

    expect(service.playTracksCalls, 1);
    expect(service.currentSourceTrack?.id, 'fake:b');
    expect(service.currentSourceTrack?.title, 'Title');
    expect(
      identical(service.currentSourceTrack?.raw, domainB.payload),
      isTrue,
      reason: 'raw 必须原样回传',
    );
    expect(engine.snapshot.value.context?.name, 'ctx');
    expect(service.lastShuffleIndices, isNull, reason: '未提供排列时不伪造');
  });

  test('load 透传恢复态洗牌排列给 playTracks', () async {
    final tracks = [
      trackFromSourceTrack(_source('a')),
      trackFromSourceTrack(_source('b')),
      trackFromSourceTrack(_source('c')),
    ];

    await engine.playTracks(
      PlaybackRequest(
        tracks: tracks,
        startIndex: 1,
        shuffleIndices: const [1, 2, 0],
      ),
    );

    expect(service.playTracksCalls, 1);
    expect(service.lastShuffleIndices, [1, 2, 0]);
  });

  test('控制命令：play/pause/seek/next/previous/setMode/stop/queueIndex', () async {
    final a = _source('a');
    final b = _source('b');
    service.seed([a, b], index: 0, playing: false);

    await engine.play();
    expect(service.calls.last, 'toggle');
    expect(engine.snapshot.value.isPlaying, isTrue);

    await engine.pause();
    expect(service.calls.last, 'toggle');
    expect(engine.snapshot.value.isPlaying, isFalse);

    await engine.seek(const Duration(seconds: 3));
    expect(service.calls.last, 'seek');
    expect(engine.position.value, const Duration(seconds: 3));

    await engine.next();
    expect(service.calls.last, 'next');
    await engine.previous();
    expect(service.calls.last, 'previous');

    await engine.setMode(PlayMode.shuffle);
    expect(service.calls.last, 'setMode');
    expect(engine.snapshot.value.mode, PlayMode.shuffle);

    await engine.playQueueIndex(1);
    expect(service.playQueueIndexCalls, 1);
    expect(engine.snapshot.value.currentIndex, 1);

    await engine.stop();
    expect(service.stopCalls, 1);
    expect(engine.snapshot.value.current, isNull);
  });

  test('stopAfterCurrentTrack：标志转发到服务', () {
    engine.setStopAfterCurrentTrack(true);
    expect(service.stopAfterCurrentTrack, isTrue);

    engine.setStopAfterCurrentTrack(false);
    expect(service.stopAfterCurrentTrack, isFalse);
  });

  test('replaceQueueTrack：转换后替换队列同 id 曲目（快照更新，当前不受影响）', () async {
    service.seed([_source('a'), _source('b')], index: 0, playing: true);
    final replacement = trackFromSourceTrack(_source('b', title: '新版本'));

    await engine.replaceQueueTrack('fake:b', replacement);

    expect(service.calls, contains('replaceQueueTrack'));
    expect(service.replacedTracks['fake:b']?.title, '新版本');
    final snapshot = engine.snapshot.value;
    expect(snapshot.queue.map((t) => t.title), ['Title', '新版本']);
    expect(snapshot.queue.last.id, const TrackId('fake', 'b'));
    expect(snapshot.current?.id.id, 'a', reason: '未命中当前曲目时不重载');
  });

  test('setCurrentQuality：委托服务，快照带当前音质', () async {
    service.seed([_source('a')], index: 0, playing: true);

    await engine.setCurrentQuality('flac');

    expect(service.calls, contains('setCurrentQuality:flac'));
    expect(engine.snapshot.value.quality, 'flac');
  });

  test('setVolume 委托服务且不发布快照', () async {
    var snapshotNotifies = 0;
    engine.snapshot.addListener(() => snapshotNotifies++);

    await engine.setVolume(0.4);

    expect(service.calls, contains('setVolume'));
    expect(service.volumes, [0.4]);
    expect(snapshotNotifies, 0, reason: '音量不属于播放快照');
  });

  test('setOutputVolume 透传基值与静音位且不发布快照', () async {
    var snapshotNotifies = 0;
    engine.snapshot.addListener(() => snapshotNotifies++);

    await engine.setOutputVolume(volume: 0.4, muted: true);

    expect(service.calls, contains('setOutputVolume'));
    expect(service.volumes, [0.0]);
    expect(
      service.outputVolumes.last,
      const PlaybackOutputVolume(volume: 0.4, muted: true),
    );
    expect(snapshotNotifies, 0, reason: '音量不属于播放快照');
  });

  test('playTracks 复用领域 Track 实例：队列 / 当前 / 下一首 / upNext 不重建', () async {
    final domainA = trackFromSourceTrack(_source('a'));
    final domainB = trackFromSourceTrack(_source('b'));
    final domainC = trackFromSourceTrack(_source('c'));

    await engine.playTracks(
      PlaybackRequest(tracks: [domainA, domainB, domainC], startIndex: 1),
    );

    final snapshot = engine.snapshot.value;
    expect(identical(snapshot.queue[0], domainA), isTrue);
    expect(identical(snapshot.queue[1], domainB), isTrue);
    expect(identical(snapshot.queue[2], domainC), isTrue);
    expect(identical(snapshot.current, domainB), isTrue);
    expect(identical(snapshot.next, domainC), isTrue);
    expect(identical(snapshot.previous, domainA), isTrue);
    expect(identical(snapshot.upNext.single, domainC), isTrue);
    expect(snapshot.upNextIndices, [2]);
    expect(snapshot.queue[1].title, 'Title');
    expect(identical(snapshot.queue[1].payload, domainB.payload), isTrue);
    expect(engine.trackCacheLength, 3);

    await engine.playQueueIndex(2);
    final switched = engine.snapshot.value;
    expect(identical(switched.current, domainC), isTrue);
    expect(identical(switched.queue, snapshot.queue), isTrue);
    expect(switched.upNext, isEmpty);
    expect(engine.trackCacheLength, 3);
  });

  test('enqueueTracks 配对缓存并保留旧队列 Track 实例', () async {
    final sourceA = _source('a');
    service.seed([sourceA], index: 0);
    final before = engine.snapshot.value;
    final domainB = trackFromSourceTrack(_source('b'));

    await engine.enqueueTracks([domainB]);

    final after = engine.snapshot.value;
    expect(identical(after.queue[0], before.queue[0]), isTrue);
    expect(identical(after.queue[1], domainB), isTrue);
    expect(identical(after.current, before.current), isTrue);
    expect(engine.trackCacheLength, 2);
  });

  test('队列编辑 / 换源 / 补图 / 元数据更新不返回过期 Track', () async {
    final domainA = trackFromSourceTrack(_source('a'));
    final domainB = trackFromSourceTrack(_source('b'));
    await engine.playTracks(
      PlaybackRequest(tracks: [domainA, domainB], startIndex: 0),
    );

    final replacement = trackFromSourceTrack(_source('b', title: '新版本'));
    await engine.replaceQueueTrack('fake:b', replacement);
    var snapshot = engine.snapshot.value;
    expect(identical(snapshot.queue[1], replacement), isTrue);
    expect(identical(snapshot.queue[0], domainA), isTrue);
    expect(identical(snapshot.current, domainA), isTrue);
    expect(engine.trackCacheLength, 2);

    final metadata = trackFromSourceTrack(_source('b', title: '元数据'));
    await engine.updateQueueTrackMetadata('fake:b', metadata);
    snapshot = engine.snapshot.value;
    expect(identical(snapshot.queue[1], metadata), isTrue);
    expect(snapshot.queue[1].title, '元数据');
    expect(service.metadataUpdates['fake:b']?.title, '元数据');
    expect(engine.trackCacheLength, 2);

    // 未命中：不得把新 Track 留在身份缓存里。
    await engine.replaceQueueTrack('fake:missing', _domainTrackFor('missing'));
    await engine.updateQueueTrackMetadata(
      'fake:missing',
      _domainTrackFor('missing'),
    );
    expect(engine.trackCacheLength, 2);

    await engine.updateTrackArtwork(
      'fake:a',
      Uri.parse('https://img.example/a-new.jpg'),
    );
    snapshot = engine.snapshot.value;
    expect(identical(snapshot.queue[0], domainA), isFalse);
    expect(
      snapshot.queue[0].artwork?.uri.toString(),
      'https://img.example/a-new.jpg',
    );
    expect(identical(snapshot.current, snapshot.queue[0]), isTrue);
    expect(identical(snapshot.queue[1], metadata), isTrue);
    expect(engine.trackCacheLength, 2);
  });

  test('大列表点播 / 切歌复用 Track 实例，投影按需更新且快照值相等', () async {
    const count = 1000;
    final domainTracks = [
      for (var i = 0; i < count; i++) trackFromSourceTrack(_source('$i')),
    ];

    await engine.playTracks(
      PlaybackRequest(tracks: domainTracks, startIndex: 500),
    );
    final initial = engine.snapshot.value;
    expect(identical(initial.queue[500], domainTracks[500]), isTrue);
    expect(identical(initial.queue[999], domainTracks[999]), isTrue);
    expect(identical(initial.current, domainTracks[500]), isTrue);
    expect(identical(initial.next, domainTracks[501]), isTrue);
    expect(initial.upNext.length, 499);
    expect(initial.upNextIndices.first, 501);
    expect(initial.upNextIndices.last, 999);
    expect(identical(initial.upNext.first, domainTracks[501]), isTrue);
    expect(engine.trackCacheLength, count);

    service.projectionBuilds = 0;
    await engine.playQueueIndex(700);
    expect(service.projectionBuilds, 1);
    final switched = engine.snapshot.value;
    expect(identical(switched.queue, initial.queue), isTrue);
    expect(identical(switched.current, domainTracks[700]), isTrue);
    expect(switched.upNext.length, 299);
    expect(identical(switched.upNext.first, domainTracks[701]), isTrue);
    expect(identical(switched.upNext.last, domainTracks[999]), isTrue);
    expect(switched.upNextIndices, [for (var i = 701; i < count; i++) i]);
    expect(() => switched.upNext.add(domainTracks[0]), throwsUnsupportedError);

    service.change(position: const Duration(seconds: 1));
    expect(service.projectionBuilds, 1);
    expect(identical(engine.snapshot.value.upNext, switched.upNext), isTrue);

    final materialized = PlaybackSnapshot(
      current: switched.current,
      queue: List.of(switched.queue),
      currentIndex: switched.currentIndex,
      next: switched.next,
      previous: switched.previous,
      previousOfPrevious: switched.previousOfPrevious,
      upNext: List.of(switched.upNext),
      upNextIndices: List.of(switched.upNextIndices),
      isPlaying: switched.isPlaying,
      isLoading: switched.isLoading,
      duration: switched.duration,
      mode: switched.mode,
      context: switched.context,
      quality: switched.quality,
      error: switched.error,
    );
    expect(materialized, switched);
    expect(materialized.hashCode, switched.hashCode);
  });

  test('seek 以服务实际落点对齐进度通道，不无条件回写请求值', () async {
    service.seed(
      [_source('a')],
      index: 0,
      playing: true,
      position: const Duration(seconds: 5),
    );
    service.clampSeekTo = const Duration(seconds: 10);

    await engine.seek(const Duration(seconds: 20));

    expect(service.calls.last, 'seek');
    expect(
      engine.position.value,
      const Duration(seconds: 10),
      reason: '服务夹取后的实际落点必须覆盖进度通道',
    );
  });

  test('seek 异常归一化为 SourceFailure 且进度保持服务实际值', () async {
    service.seed(
      [_source('a')],
      index: 0,
      playing: true,
      position: const Duration(seconds: 3),
    );
    final raw = StateError('seek failed');
    service.seekError = raw;

    await expectLater(
      engine.seek(const Duration(seconds: 20)),
      throwsA(
        isA<SourceFailure>()
            .having((f) => f.kind, 'kind', FailureKind.playback)
            .having((f) => f.l10nKey, 'l10nKey', 'playbackFailed')
            .having((f) => f.retryable, 'retryable', isTrue)
            .having((f) => f.cause, 'cause', same(raw)),
      ),
    );
    expect(engine.position.value, const Duration(seconds: 3));
  });
}

Track _domainTrackFor(String id) => Track(
  id: TrackId('fake', id),
  title: 'Title',
  origin: TrackOrigin.lx,
  payload: {'id': id},
);

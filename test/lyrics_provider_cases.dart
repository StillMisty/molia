import 'package:flutter_test/flutter_test.dart';
import 'package:molia/app/bootstrap/lyrics_stack.dart';
import 'package:molia/domain/models/playback.dart';
import 'package:molia/domain/models/track.dart';
import 'package:molia/playback/playback_power_policy.dart';
import 'package:molia/providers/lyrics_display_provider.dart';
import 'package:molia/providers/lyrics_provider.dart';
import 'package:molia/services/lyrics_display/lyrics_display_settings.dart';
import 'package:molia/services/lyrics_service.dart';
import 'package:molia/services/lyrics/lyric_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';
import 'support/lyrics_test_support.dart';
import 'support/settings_test_support.dart';

/// 歌词会话模块：加载/解析/去重/过期守卫/预取/手动选择。
Track _track(String id) => Track(
  id: TrackId('fake', id),
  title: 'Title $id',
  artists: [Artist(name: 'Artist $id')],
  origin: TrackOrigin.lx,
  payload: {'id': id},
);

class _FakeLyricsService extends LyricsService {
  _FakeLyricsService({Map<String, LyricsResult?>? results})
    : _results = results ?? const {},
      super(providers: const []);

  final Map<String, LyricsResult?> _results;
  final Map<String, Duration> delays = {};
  final List<String> requested = [];
  final List<bool> ignoreCacheCalls = [];
  final List<bool> bypassNegativeCacheCalls = [];
  final List<({String trackId, String provider})> saved = [];
  bool manual = false;

  @override
  Future<LyricsResult?> getLyrics(
    String songName,
    String artistName,
    String trackId, {
    Track? track,
    bool ignoreCache = false,
    bool bypassNegativeCache = false,
  }) async {
    requested.add(trackId);
    ignoreCacheCalls.add(ignoreCache);
    bypassNegativeCacheCalls.add(bypassNegativeCache);
    final delay = delays[trackId];
    if (delay != null) {
      await Future<void>.delayed(delay);
    }
    return _results[trackId];
  }

  @override
  Future<bool> hasManualLyrics(String trackId) async => manual;

  @override
  Future<void> saveLyrics(
    String trackId,
    String lyric,
    String providerName, {
    String? translation,
    String? roma,
    String? lxlyric,
  }) async {
    saved.add((trackId: trackId, provider: providerName));
  }
}

/// 按调用顺序返回结果的取词服务（空 → 空 → 有词，覆盖重试路径）。
class _FlakyLyricsService extends LyricsService {
  _FlakyLyricsService(this.results) : super(providers: const []);

  final List<LyricsResult?> results;
  final List<String> requested = [];
  final List<bool> ignoreCacheCalls = [];
  final List<bool> bypassNegativeCacheCalls = [];
  int _call = 0;

  @override
  Future<LyricsResult?> getLyrics(
    String songName,
    String artistName,
    String trackId, {
    Track? track,
    bool ignoreCache = false,
    bool bypassNegativeCache = false,
  }) async {
    requested.add(trackId);
    ignoreCacheCalls.add(ignoreCache);
    bypassNegativeCacheCalls.add(bypassNegativeCache);
    if (_call >= results.length) return null;
    return results[_call++];
  }
}

/// 按调用步骤返回结果的真实 provider（null / payload / 抛错）。
class _ScriptedLyricProvider extends LyricProvider {
  _ScriptedLyricProvider(this._steps);

  final List<Object?> _steps;
  int calls = 0;

  @override
  String get name => 'scripted';

  @override
  Future<String?> fetchLyric(String songId) async => null;

  @override
  Future<SongMatch?> search(String title, String artist) async => null;

  @override
  Future<List<SongMatch>> searchMultiple(
    String title,
    String artist, {
    int limit = 3,
  }) async => [];

  @override
  Future<LyricsPayload?> getLyrics(String title, String artist) async {
    final step = _steps[calls < _steps.length ? calls : _steps.length - 1];
    calls++;
    if (step == null) return null;
    if (step is LyricsPayload) return step;
    throw step;
  }
}

void main() {
  test('同步歌词：ready + isSynced；未同步歌词：伪时间戳 + isSynced=false', () async {
    final service = _FakeLyricsService(
      results: {
        'fake:synced': const LyricsResult(
          lyric: '[00:01.00]hello\n[00:02.00]world',
          provider: 'fake',
        ),
        'fake:plain': const LyricsResult(
          lyric: 'hello\nworld',
          provider: 'fake',
        ),
        'fake:empty': null,
      },
    );
    final provider = buildLyricsProvider(service);

    await provider.load(_track('synced'));
    expect(provider.currentState.status, LyricsStatus.ready);
    expect(provider.currentState.isSynced, isTrue);
    expect(provider.currentState.lines.map((line) => line.text), [
      'hello',
      'world',
    ]);

    await provider.load(_track('plain'));
    expect(provider.currentState.status, LyricsStatus.ready);
    expect(provider.currentState.isSynced, isFalse);
    expect(provider.currentState.lines, hasLength(2));

    await provider.load(_track('empty'));
    expect(provider.currentState.status, LyricsStatus.empty);
    expect(provider.currentState.lines, isEmpty);
  });

  test('B 站登录刷新：非 B 源且非手动时强制绕过缓存，手动 / B 源跳过', () async {
    final service = _FakeLyricsService(
      results: {
        'bili:1': const LyricsResult(lyric: '[00:01.00]云', provider: 'netease'),
      },
    );
    final provider = buildLyricsProvider(service);
    final track = Track(
      id: const TrackId('bili', '1'),
      title: 'B 站歌',
      artists: const [Artist(name: 'UP')],
      origin: TrackOrigin.builtin,
    );
    await provider.load(track);
    expect(service.ignoreCacheCalls, [false]);

    await provider.refreshAfterBiliLogin();
    expect(service.requested, ['bili:1', 'bili:1']);
    expect(service.ignoreCacheCalls.last, isTrue);

    service.manual = true;
    final before = service.requested.length;
    await provider.refreshAfterBiliLogin();
    expect(service.requested.length, before, reason: '手动歌词不覆盖');
  });

  test('取词接线：无消费面不发请求，页面出现 / 切歌后按需加载', () async {
    SharedPreferences.setMockInitialValues({});
    final service = _FakeLyricsService(
      results: {
        'fake:a': const LyricsResult(lyric: '[00:01.00]a', provider: 'fake'),
        'fake:b': const LyricsResult(lyric: '[00:01.00]b', provider: 'fake'),
      },
    );
    final lyrics = buildLyricsProvider(service);
    final settings = LyricsDisplaySettings(settings: testSettingsRegistry());
    final display = LyricsDisplayProvider(
      settings: settings,
      outputs: const [],
    );
    final policy = PlaybackPowerPolicy();
    final backend = FakePlaybackFacade();
    final playback = buildTestPlaybackProvider(facade: backend);
    addTearDown(() {
      playback.dispose();
      policy.dispose();
      display.dispose();
    });
    await playback.preferencesReady;
    wireLyricsSession(
      playback: playback,
      lyricsProvider: lyrics,
      display: display,
      powerPolicy: policy,
    );

    PlaybackSnapshot snapshot(Track track) => PlaybackSnapshot(
      current: track,
      queue: [track],
      currentIndex: 0,
      isPlaying: false,
      duration: track.duration ?? Duration.zero,
    );
    final a = _track('a');
    final b = _track('b');
    backend.emit(snapshot(a));
    await pumpEventQueue();
    expect(service.requested, isEmpty, reason: '启动 / 切歌时没有歌词展示面');

    final owner = Object();
    display.setInAppLyricsViewActive(owner, true);
    await pumpEventQueue();
    expect(service.requested, ['fake:a']);

    display.setInAppLyricsViewActive(owner, false);
    backend.emit(snapshot(b));
    await pumpEventQueue();
    expect(service.requested, ['fake:a'], reason: '隐藏期间切歌不取词');

    display.setInAppLyricsViewActive(owner, true);
    await pumpEventQueue();
    expect(service.requested, ['fake:a', 'fake:b']);
  });

  test('下一首歌词预载：无消费面或暂停时不预载，播放中按需预载', () async {
    SharedPreferences.setMockInitialValues({});
    final service = _FakeLyricsService(
      results: {
        'fake:b': const LyricsResult(lyric: '[00:01.00]b', provider: 'fake'),
      },
    );
    final lyrics = buildLyricsProvider(service);
    final settings = LyricsDisplaySettings(settings: testSettingsRegistry());
    final display = LyricsDisplayProvider(
      settings: settings,
      outputs: const [],
    );
    final policy = PlaybackPowerPolicy();
    final backend = FakePlaybackFacade();
    final playback = buildTestPlaybackProvider(facade: backend);
    addTearDown(() {
      playback.dispose();
      policy.dispose();
      display.dispose();
    });
    await playback.preferencesReady;
    wireNextTrackLyricsPreload(
      playback: playback,
      lyricsProvider: lyrics,
      display: display,
      powerPolicy: policy,
    );

    final a = _track('a');
    final b = _track('b');
    PlaybackSnapshot snapshot({required bool playing}) => PlaybackSnapshot(
      current: a,
      queue: [a, b],
      currentIndex: 0,
      next: b,
      upNext: [b],
      isPlaying: playing,
      duration: a.duration ?? Duration.zero,
    );
    backend.emit(snapshot(playing: false));
    final owner = Object();
    display.setInAppLyricsViewActive(owner, true);
    await pumpEventQueue();
    expect(service.requested, isEmpty, reason: '恢复态 / 暂停中不预载下一首');

    backend.emit(snapshot(playing: true));
    await Future<void>.delayed(const Duration(milliseconds: 30));
    await pumpEventQueue();
    expect(service.requested, ['fake:b']);
  });

  test('B 站登录无消费面时不立即刷新，展示面出现后重取原生', () async {
    final service = _FakeLyricsService(
      results: {
        'bili:1': const LyricsResult(lyric: '[00:01.00]云', provider: 'netease'),
      },
    );
    final provider = buildLyricsProvider(service);
    final track = Track(
      id: const TrackId('bili', '1'),
      title: 'B 站歌',
      artists: const [Artist(name: 'UP')],
      origin: TrackOrigin.builtin,
    );
    await provider.ensureForTrack(track);
    expect(service.requested, ['bili:1']);
    expect(service.ignoreCacheCalls, [false]);

    await provider.refreshAfterBiliLogin(isNeeded: () => false);
    expect(service.requested, ['bili:1'], reason: '无消费面不发网络请求');

    await provider.ensureForTrack(track);
    expect(service.requested, ['bili:1', 'bili:1']);
    expect(service.ignoreCacheCalls, [false, true]);
  });

  test('同一曲目重复 ensure 复用结果；过期响应被丢弃', () async {
    final service = _FakeLyricsService(
      results: {
        'fake:a': const LyricsResult(lyric: '[00:01.00]a', provider: 'fake'),
        'fake:b': const LyricsResult(lyric: '[00:01.00]b', provider: 'fake'),
      },
    );
    service.delays['fake:a'] = const Duration(milliseconds: 50);
    final provider = buildLyricsProvider(service);

    final slowA = provider.ensureForTrack(_track('a'));
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await provider.ensureForTrack(_track('b'));
    expect(provider.currentState.trackId, 'fake:b');

    // 慢响应回来时已被守卫丢弃，仍是 b。
    await slowA;
    expect(provider.currentState.trackId, 'fake:b');
    expect(provider.currentState.lines.single.text, 'b');

    // 同一曲目已有结果：不重复取词。
    await provider.ensureForTrack(_track('b'));
    expect(service.requested.where((id) => id == 'fake:b').length, 1);
  });

  test('ensure：曲目变化加载、同曲目 ready / loading 不重复取词', () async {
    final service = _FakeLyricsService(
      results: {
        'fake:a': const LyricsResult(lyric: '[00:01.00]a', provider: 'fake'),
      },
    );
    final provider = buildLyricsProvider(service);

    await provider.ensureForTrack(_track('a'));
    await provider.ensureForTrack(_track('a'));
    expect(service.requested.where((id) => id == 'fake:a').length, 1);
    expect(provider.currentState.status, LyricsStatus.ready);

    // 换曲：状态先归 loading（旧行立即清空），完成后切换。
    final next = provider.ensureForTrack(_track('b'));
    expect(provider.currentState.trackId, 'fake:b');
    expect(provider.currentState.status, LyricsStatus.loading);
    expect(provider.currentState.lines, isEmpty);
    await next;
    expect(provider.currentState.status, LyricsStatus.empty);
  });

  test('ensure：空结果允许一次自动重试，之后不再打网络', () async {
    final service = _FakeLyricsService();
    final provider = buildLyricsProvider(service);
    final track = _track('flaky');

    await provider.ensureForTrack(track);
    expect(provider.currentState.status, LyricsStatus.empty);
    expect(service.requested.length, 1);

    // 播放快照抖动再次 ensure：同一曲目空结果自动重试一次。
    await provider.ensureForTrack(track);
    expect(service.requested.length, 2);
    expect(provider.currentState.status, LyricsStatus.empty);

    // 已用掉自动重试：后续重复 ensure 不再取词（避免快照抖动打网络）。
    await provider.ensureForTrack(track);
    await provider.ensureForTrack(track);
    expect(service.requested.length, 2);
  });

  test('retry：同曲目空结果后仍可显式重取', () async {
    final service = _FlakyLyricsService([
      null,
      null,
      const LyricsResult(lyric: '[00:01.00]ok', provider: 'fake'),
    ]);
    final provider = buildLyricsProvider(service);
    final track = _track('retry');

    await provider.ensureForTrack(track);
    await provider.ensureForTrack(track); // 自动重试仍空
    expect(provider.currentState.status, LyricsStatus.empty);

    await provider.retry();
    expect(provider.currentState.status, LyricsStatus.ready);
    expect(provider.currentState.lines.single.text, 'ok');
    expect(service.requested.where((id) => id == 'fake:retry').length, 3);
    expect(service.ignoreCacheCalls.last, isFalse);
    expect(
      service.bypassNegativeCacheCalls.last,
      isTrue,
      reason: '空结果手动重试绕过负缓存但不跳过歌词缓存语义',
    );
  });

  test('retry：loading 中重复点击合并，不重复扇出', () async {
    final service = _FakeLyricsService();
    final provider = buildLyricsProvider(service);
    final track = _track('double');

    await provider.ensureForTrack(track);
    expect(provider.currentState.status, LyricsStatus.empty);
    final before = service.requested.length;

    await Future.wait([provider.retry(), provider.retry()]);
    expect(service.requested.length, before + 1);
    expect(provider.currentState.status, LyricsStatus.empty);
  });

  test('自动重试：真实空结果绕过服务层负缓存重新请求', () async {
    SharedPreferences.setMockInitialValues({});
    final provider = _ScriptedLyricProvider([
      null,
      const LyricsPayload(lyric: '[00:01.00]ok'),
    ]);
    final service = LyricsService(
      providers: [provider],
      trackLyricLoader: (t) async => null,
    );
    final lyrics = buildLyricsProvider(service);
    final track = _track('auto-empty');

    await lyrics.ensureForTrack(track);
    expect(provider.calls, 1);
    expect(lyrics.currentState.status, LyricsStatus.empty);

    await lyrics.ensureForTrack(track);
    expect(provider.calls, 2, reason: '自动重试应绕过空结果负缓存');
    expect(lyrics.currentState.status, LyricsStatus.ready);
  });

  test('自动重试：provider 抛错后真实服务重新请求并命中', () async {
    SharedPreferences.setMockInitialValues({});
    final provider = _ScriptedLyricProvider([
      StateError('boom'),
      const LyricsPayload(lyric: '[00:01.00]ok'),
    ]);
    final service = LyricsService(
      providers: [provider],
      trackLyricLoader: (t) async => null,
    );
    final lyrics = buildLyricsProvider(service);
    final track = _track('auto-throw');

    await lyrics.ensureForTrack(track);
    expect(provider.calls, 1);
    expect(lyrics.currentState.status, LyricsStatus.empty);

    await lyrics.ensureForTrack(track);
    expect(provider.calls, 2);
    expect(lyrics.currentState.status, LyricsStatus.ready);
  });

  test('ensure(null) 清空会话；无曲目重复通知不重置', () async {
    final service = _FakeLyricsService(
      results: {
        'fake:a': const LyricsResult(lyric: '[00:01.00]a', provider: 'fake'),
      },
    );
    final provider = buildLyricsProvider(service);
    await provider.ensureForTrack(_track('a'));
    expect(provider.currentState.status, LyricsStatus.ready);

    await provider.ensureForTrack(null);
    expect(provider.currentState.status, LyricsStatus.idle);
    expect(provider.currentState.trackId, isNull);

    final requestsBefore = service.requested.length;
    await provider.ensureForTrack(null);
    expect(provider.currentState.status, LyricsStatus.idle);
    expect(service.requested.length, requestsBefore);
  });

  test('预取：写缓存不改展示状态，且不重复请求', () async {
    final service = _FakeLyricsService(
      results: {
        'fake:current': const LyricsResult(
          lyric: '[00:01.00]c',
          provider: 'fake',
        ),
        'fake:next': const LyricsResult(lyric: '[00:01.00]n', provider: 'fake'),
      },
    );
    final provider = buildLyricsProvider(service);

    await provider.load(_track('current'));
    await provider.preload(_track('next'));
    await provider.preload(_track('next'));

    expect(provider.currentState.trackId, 'fake:current');
    expect(service.requested.where((id) => id == 'fake:next').length, 1);
  });

  test('手动选择：写缓存并在仍是当前曲目时更新状态', () async {
    final service = _FakeLyricsService();
    final provider = buildLyricsProvider(service);

    await provider.load(_track('a'));
    await provider.saveManual(
      trackId: 'fake:a',
      lyric: '[00:03.00]手动歌词',
      providerName: 'qq',
    );

    expect(service.saved.single.trackId, 'fake:a');
    expect(provider.currentState.status, LyricsStatus.ready);
    expect(provider.currentState.providerName, 'qq');
    expect(provider.currentState.lines.single.text, '手动歌词');

    // 非当前曲目：只写缓存，不动展示状态。
    await provider.saveManual(
      trackId: 'fake:other',
      lyric: '[00:03.00]别的歌词',
      providerName: 'qq',
    );
    expect(provider.currentState.trackId, 'fake:a');
  });

  test('reset 清空状态', () async {
    final service = _FakeLyricsService(
      results: {
        'fake:a': const LyricsResult(lyric: '[00:01.00]a', provider: 'fake'),
      },
    );
    final provider = buildLyricsProvider(service);
    await provider.load(_track('a'));
    expect(provider.currentState.status, LyricsStatus.ready);

    provider.reset();
    expect(provider.currentState.status, LyricsStatus.idle);
    expect(provider.currentState.trackId, isNull);
  });
}

import 'dart:async';

import 'support/lyrics_test_support.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:molia/domain/models/track.dart';
import 'package:molia/services/lyrics_service.dart';
import 'package:molia/services/lyrics/lyric_provider.dart';
import 'package:molia/services/lyrics_cache.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 取词链路：曲目原生优先、首个非空即返回、扩展行透传与落缓存。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Track trackFor(String sourceKey, String id) => Track(
    id: TrackId(sourceKey, id),
    title: '歌',
    artists: const [Artist(name: '手')],
    origin: TrackOrigin.builtin,
    payload: {'songmid': id},
  );

  Track track(String id) => trackFor('kw', id);

  test('曲目原生优先：loader 命中则不搜名字，并写入缓存', () async {
    var loaderCalls = 0;
    final provider = _RecordingProvider();
    final service = LyricsService(
      providers: [provider],
      trackLyricLoader: (t) async {
        loaderCalls++;
        return const LyricsResult(lyric: '[00:00.00]原生', provider: 'kw');
      },
    );

    final result = await service.getLyrics('歌', '手', 'kw:1', track: track('1'));
    expect(result?.provider, 'kw');
    expect(loaderCalls, 1);
    expect(provider.searchCalls, 0);

    // 缓存命中：不再调 loader。
    final again = await service.getLyrics('歌', '手', 'kw:1', track: track('1'));
    expect(again?.lyric, '[00:00.00]原生');
    expect(loaderCalls, 1);
  });

  test('原生失败回退名字搜索：首个非空即返回，不等最慢提供者', () async {
    final slow = Completer<LyricsPayload?>();
    final service = LyricsService(
      providers: [_SlowProvider(slow), _FastProvider()],
      trackLyricLoader: (t) async => null,
    );

    final result = await service.getLyrics('歌', '手', 'kw:2', track: track('2'));
    expect(result?.provider, 'fast');
    // 慢提供者仍在飞行：完成它不影响已返回的结果。
    slow.complete(null);
  });

  test('无 loader 时保持名字搜索行为', () async {
    final service = LyricsService(providers: [_FastProvider()]);
    final result = await service.getLyrics('歌', '手', 'kw:3');
    expect(result?.provider, 'fast');
  });

  test('同源优先：其它渠道更快也等本渠道（预算内）', () async {
    final service = LyricsService(
      providers: [
        _ChannelProvider(
          'qq',
          'tx',
          result: const LyricsPayload(lyric: '[00:00.00]QQ'),
          delay: const Duration(milliseconds: 40),
        ),
        _ChannelProvider(
          'netease',
          'wy',
          result: const LyricsPayload(lyric: '[00:00.00]WY'),
        ),
      ],
      trackLyricLoader: (t) async => null,
    );

    final result = await service.getLyrics(
      '歌',
      '手',
      'tx:src-1',
      track: trackFor('tx', 'src-1'),
    );
    expect(result?.provider, 'qq');
    expect(result?.lyric, '[00:00.00]QQ');
  });

  test('同源命中时其余 provider 不启动', () async {
    final qq = _ChannelProvider(
      'qq',
      'tx',
      result: const LyricsPayload(lyric: '[00:00.00]QQ'),
    );
    final wy = _ChannelProvider(
      'netease',
      'wy',
      result: const LyricsPayload(lyric: '[00:00.00]WY'),
    );
    final service = LyricsService(
      providers: [qq, wy],
      trackLyricLoader: (t) async => null,
    );

    final result = await service.getLyrics(
      '歌',
      '手',
      'tx:src-hit',
      track: trackFor('tx', 'src-hit'),
    );
    expect(result?.provider, 'qq');
    expect(qq.getLyricsCalls, 1);
    expect(wy.getLyricsCalls, 0);
  });

  test('同源为空立即回退其它渠道', () async {
    final qq = _ChannelProvider('qq', 'tx');
    final wy = _ChannelProvider(
      'netease',
      'wy',
      result: const LyricsPayload(lyric: '[00:00.00]WY'),
    );
    final service = LyricsService(
      providers: [qq, wy],
      trackLyricLoader: (t) async => null,
    );

    final result = await service.getLyrics(
      '歌',
      '手',
      'tx:src-2',
      track: trackFor('tx', 'src-2'),
    );
    expect(result?.provider, 'netease');
    expect(qq.getLyricsCalls, 1);
    expect(wy.getLyricsCalls, 1);
  });

  test('同源抛错回退其它渠道', () async {
    final service = LyricsService(
      providers: [
        _ChannelProvider('qq', 'tx', throws: true),
        _ChannelProvider(
          'netease',
          'wy',
          result: const LyricsPayload(lyric: '[00:00.00]WY'),
        ),
      ],
      trackLyricLoader: (t) async => null,
    );

    final result = await service.getLyrics(
      '歌',
      '手',
      'tx:src-3',
      track: trackFor('tx', 'src-3'),
    );
    expect(result?.provider, 'netease');
  });

  test('同源超时：预算到点后用其它渠道', () async {
    final pending = Completer<LyricsPayload?>();
    final qq = _ChannelProvider('qq', 'tx', pending: pending.future);
    final wy = _ChannelProvider(
      'netease',
      'wy',
      result: const LyricsPayload(lyric: '[00:00.00]WY'),
    );
    final service = LyricsService(
      providers: [qq, wy],
      trackLyricLoader: (t) async => null,
      sameSourceTimeout: const Duration(milliseconds: 30),
    );

    final result = await service.getLyrics(
      '歌',
      '手',
      'tx:src-4',
      track: trackFor('tx', 'src-4'),
    );
    expect(result?.provider, 'netease');
    expect(qq.getLyricsCalls, 1);
    expect(wy.getLyricsCalls, 1);
  });

  test('同源晚到仍可作为兜底', () async {
    final pending = Completer<LyricsPayload?>();
    final service = LyricsService(
      providers: [
        _ChannelProvider('qq', 'tx', pending: pending.future),
        _ChannelProvider('netease', 'wy'),
      ],
      trackLyricLoader: (t) async => null,
      sameSourceTimeout: const Duration(milliseconds: 20),
    );

    final future = service.getLyrics(
      '歌',
      '手',
      'tx:src-5',
      track: trackFor('tx', 'src-5'),
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));
    pending.complete(const LyricsPayload(lyric: '[00:00.00]QQ late'));
    expect((await future)?.provider, 'qq');
  });

  test('无同源时并行竞速：慢 provider 不阻塞首个非空', () async {
    final slowPending = Completer<LyricsPayload?>();
    final qq = _ChannelProvider('qq', 'tx', pending: slowPending.future);
    final wy = _ChannelProvider(
      'netease',
      'wy',
      result: const LyricsPayload(lyric: '[00:00.00]WY'),
    );
    final service = LyricsService(
      providers: [qq, wy],
      trackLyricLoader: (t) async => null,
    );

    final result = await service.getLyrics(
      '歌',
      '手',
      'bili:src-6',
      track: trackFor('bili', 'src-6'),
    );
    expect(result?.provider, 'netease');
    expect(qq.getLyricsCalls, 1);
    expect(wy.getLyricsCalls, 1);
    slowPending.complete(null);
  });

  test('并发同 key single-flight：只发出一轮 provider 请求', () async {
    final pending = Completer<LyricsPayload?>();
    final wy = _ChannelProvider('netease', 'wy', pending: pending.future);
    final service = LyricsService(
      providers: [wy],
      trackLyricLoader: (t) async => null,
    );

    final first = service.getLyrics(
      '歌',
      '手',
      'wy:sf-1',
      track: trackFor('wy', 'sf-1'),
    );
    final second = service.getLyrics(
      '歌',
      '手',
      'wy:sf-2',
      track: trackFor('wy', 'sf-2'),
    );
    await pumpEventQueue();
    expect(wy.getLyricsCalls, 1);

    pending.complete(const LyricsPayload(lyric: '[00:00.00]WY'));
    final results = await Future.wait([first, second]);
    expect(results.map((result) => result?.provider), ['netease', 'netease']);
  });

  test('空结果负缓存：重复触发不再扇出，ignoreCache 可绕过', () async {
    final wy = _ChannelProvider('netease', 'wy');
    final service = LyricsService(
      providers: [wy],
      trackLyricLoader: (t) async => null,
    );

    final first = await service.getLyrics(
      '歌',
      '手',
      'wy:neg-1',
      track: trackFor('wy', 'neg-1'),
    );
    expect(first, isNull);
    expect(wy.getLyricsCalls, 1);

    final second = await service.getLyrics(
      '歌',
      '手',
      'wy:neg-2',
      track: trackFor('wy', 'neg-2'),
    );
    expect(second, isNull);
    expect(wy.getLyricsCalls, 1);

    wy.result = const LyricsPayload(lyric: '[00:00.00]WY fresh');
    final refreshed = await service.getLyrics(
      '歌',
      '手',
      'wy:neg-3',
      track: trackFor('wy', 'neg-3'),
      ignoreCache: true,
    );
    expect(refreshed?.lyric, '[00:00.00]WY fresh');
    expect(wy.getLyricsCalls, 2);
  });

  test('负缓存按同源渠道区分 key', () async {
    final qq = _ChannelProvider('qq', 'tx');
    final service = LyricsService(
      providers: [qq],
      trackLyricLoader: (t) async => null,
    );

    expect(
      await service.getLyrics(
        '歌',
        '手',
        'tx:key-1',
        track: trackFor('tx', 'key-1'),
      ),
      isNull,
    );
    expect(qq.getLyricsCalls, 1);

    expect(
      await service.getLyrics(
        '歌',
        '手',
        'wy:key-2',
        track: trackFor('wy', 'key-2'),
      ),
      isNull,
    );
    expect(qq.getLyricsCalls, 2);
  });

  test('负缓存 TTL 过期后允许重新尝试（手动时钟）', () async {
    var now = DateTime(2026, 1, 1);
    final wy = _ChannelProvider('netease', 'wy');
    final service = LyricsService(
      providers: [wy],
      trackLyricLoader: (t) async => null,
      negativeCacheTtl: const Duration(minutes: 3),
      clock: () => now,
    );

    expect(
      await service.getLyrics(
        '歌',
        '手',
        'wy:ttl-1',
        track: trackFor('wy', 'ttl-1'),
      ),
      isNull,
    );
    expect(
      await service.getLyrics(
        '歌',
        '手',
        'wy:ttl-2',
        track: trackFor('wy', 'ttl-2'),
      ),
      isNull,
    );
    expect(wy.getLyricsCalls, 1);

    now = now.add(const Duration(minutes: 2, seconds: 59));
    expect(
      await service.getLyrics(
        '歌',
        '手',
        'wy:ttl-3',
        track: trackFor('wy', 'ttl-3'),
      ),
      isNull,
    );
    expect(wy.getLyricsCalls, 1, reason: 'TTL 内仍命中负缓存');

    now = now.add(const Duration(seconds: 2));
    expect(
      await service.getLyrics(
        '歌',
        '手',
        'wy:ttl-4',
        track: trackFor('wy', 'ttl-4'),
      ),
      isNull,
    );
    expect(wy.getLyricsCalls, 2, reason: 'TTL 过期后重新请求');
  });

  test('provider 抛错不写负缓存：下次正常调用会重新请求', () async {
    final wy = _ChannelProvider('netease', 'wy', throws: true);
    final service = LyricsService(
      providers: [wy],
      trackLyricLoader: (t) async => null,
    );

    expect(
      await service.getLyrics(
        '歌',
        '手',
        'wy:fail-1',
        track: trackFor('wy', 'fail-1'),
      ),
      isNull,
    );
    expect(wy.getLyricsCalls, 1);

    final second = await service.getLyrics(
      '歌',
      '手',
      'wy:fail-2',
      track: trackFor('wy', 'fail-2'),
    );
    expect(second, isNull);
    expect(wy.getLyricsCalls, 2, reason: '失败结果不能锁住后续重试');
  });

  test('同源超时不写负缓存：下次正常调用会重新请求', () async {
    final pending = Completer<LyricsPayload?>();
    final qq = _ChannelProvider('qq', 'tx', pending: pending.future);
    final wy = _ChannelProvider('netease', 'wy');
    final service = LyricsService(
      providers: [qq, wy],
      trackLyricLoader: (t) async => null,
      sameSourceTimeout: const Duration(milliseconds: 20),
    );

    final future = service.getLyrics(
      '歌',
      '手',
      'tx:timeout-1',
      track: trackFor('tx', 'timeout-1'),
    );
    await Future<void>.delayed(const Duration(milliseconds: 40));
    pending.complete(null);
    expect(await future, isNull);
    expect(qq.getLyricsCalls, 1);
    expect(wy.getLyricsCalls, 1);

    final second = await service.getLyrics(
      '歌',
      '手',
      'tx:timeout-2',
      track: trackFor('tx', 'timeout-2'),
    );
    expect(second, isNull);
    expect(qq.getLyricsCalls, 2, reason: '超时结论不能写负缓存');
    expect(wy.getLyricsCalls, 2);
  });

  test('查询参数与查找 key 都使用 trim 后的值', () async {
    final wy = _ChannelProvider('netease', 'wy');
    final service = LyricsService(
      providers: [wy],
      trackLyricLoader: (t) async => null,
    );

    expect(
      await service.getLyrics(
        ' 歌 ',
        ' 手 ',
        'wy:trim-1',
        track: trackFor('wy', 'trim-1'),
      ),
      isNull,
    );
    expect(wy.lastTitle, '歌');
    expect(wy.lastArtist, '手');
    expect(wy.getLyricsCalls, 1);

    expect(
      await service.getLyrics(
        '歌',
        '手',
        'wy:trim-2',
        track: trackFor('wy', 'trim-2'),
      ),
      isNull,
    );
    expect(wy.getLyricsCalls, 1, reason: 'trim 后同一 key 命中负缓存');
  });

  test('无匹配同源 provider 时不同来源渠道共享查找 key', () async {
    final qq = _ChannelProvider('qq', 'tx');
    final service = LyricsService(
      providers: [qq],
      trackLyricLoader: (t) async => null,
    );

    expect(
      await service.getLyrics(
        '歌',
        '手',
        'bili:no-provider-1',
        track: trackFor('bili', 'no-provider-1'),
      ),
      isNull,
    );
    expect(qq.getLyricsCalls, 1);

    expect(
      await service.getLyrics(
        '歌',
        '手',
        'lx:no-provider-2',
        track: trackFor('lx', 'no-provider-2'),
      ),
      isNull,
    );
    expect(qq.getLyricsCalls, 1, reason: '无同源 provider 的渠道归一为同一 key');

    expect(
      await service.getLyrics(
        '歌',
        '手',
        'tx:match-provider-3',
        track: trackFor('tx', 'match-provider-3'),
      ),
      isNull,
    );
    expect(qq.getLyricsCalls, 2, reason: '匹配到 provider 的渠道单独区分 key');
  });

  test('同源慢于 hedge 时先启动其它渠道，但预算内仍返回同源', () async {
    final qq = _ChannelProvider(
      'qq',
      'tx',
      result: const LyricsPayload(lyric: '[00:00.00]QQ'),
      delay: const Duration(milliseconds: 40),
    );
    final wy = _ChannelProvider(
      'netease',
      'wy',
      result: const LyricsPayload(lyric: '[00:00.00]WY'),
    );
    final service = LyricsService(
      providers: [qq, wy],
      trackLyricLoader: (t) async => null,
      sameSourceTimeout: const Duration(milliseconds: 500),
      sameSourceHedgeDelay: const Duration(milliseconds: 10),
    );

    final result = await service.getLyrics(
      '歌',
      '手',
      'tx:hedge-1',
      track: trackFor('tx', 'hedge-1'),
    );
    expect(result?.provider, 'qq');
    expect(qq.getLyricsCalls, 1);
    expect(wy.getLyricsCalls, 1, reason: 'hedge 到点先启动其它渠道');
  });

  test('同源在 hedge 前完成时其它渠道不启动', () async {
    final qq = _ChannelProvider(
      'qq',
      'tx',
      result: const LyricsPayload(lyric: '[00:00.00]QQ'),
    );
    final wy = _ChannelProvider(
      'netease',
      'wy',
      result: const LyricsPayload(lyric: '[00:00.00]WY'),
    );
    final service = LyricsService(
      providers: [qq, wy],
      trackLyricLoader: (t) async => null,
      sameSourceTimeout: const Duration(milliseconds: 500),
      sameSourceHedgeDelay: const Duration(milliseconds: 200),
    );

    final result = await service.getLyrics(
      '歌',
      '手',
      'tx:hedge-2',
      track: trackFor('tx', 'hedge-2'),
    );
    expect(result?.provider, 'qq');
    expect(qq.getLyricsCalls, 1);
    expect(wy.getLyricsCalls, 0);
  });

  test('跨渠道缓存命中：不再请求本渠道', () async {
    final prefs = await SharedPreferences.getInstance();
    final cache = LyricsCache(prefs: prefs);
    await cache.write(
      'tx:src-6',
      LyricCacheData(
        provider: 'netease',
        lyric: '[00:00.00]WY cached',
        timestamp: DateTime.now().millisecondsSinceEpoch ~/ 1000,
      ),
    );
    final qq = _ChannelProvider(
      'qq',
      'tx',
      result: const LyricsPayload(lyric: '[00:00.00]QQ'),
    );
    final service = LyricsService(
      providers: [qq],
      lyricsCache: cache,
      trackLyricLoader: (t) async => null,
    );

    final result = await service.getLyrics(
      '歌',
      '手',
      'tx:src-6',
      track: trackFor('tx', 'src-6'),
    );
    expect(result?.provider, 'netease');
    expect(qq.getLyricsCalls, 0);
  });

  test('B 站登录后：缓存来源不同源则先试原生（忽略手动缓存）', () async {
    final prefs = await SharedPreferences.getInstance();
    final cache = LyricsCache(prefs: prefs);
    final biliTrack = Track(
      id: const TrackId('bili', '1'),
      title: 'B 站歌',
      artists: const [Artist(name: 'UP')],
      origin: TrackOrigin.builtin,
    );
    await cache.write(
      'bili:1',
      LyricCacheData(
        provider: 'netease',
        lyric: '[00:01.00]网易云',
        timestamp: DateTime.now().millisecondsSinceEpoch ~/ 1000,
      ),
    );
    var loaderCalls = 0;
    final service = LyricsService(
      providers: const [],
      lyricsCache: cache,
      trackLyricLoader: (t) async {
        loaderCalls++;
        return const LyricsResult(lyric: '[00:02.00]B 站', provider: 'bili');
      },
      nativeLyricAvailable: (t) => true,
    );

    final result = await service.getLyrics(
      'B 站歌',
      'UP',
      'bili:1',
      track: biliTrack,
    );
    expect(result?.provider, 'bili');
    expect(loaderCalls, 1);
  });

  test('B 站未登录：沿用缓存，不触原生', () async {
    final prefs = await SharedPreferences.getInstance();
    final cache = LyricsCache(prefs: prefs);
    final biliTrack = Track(
      id: const TrackId('bili', '2'),
      title: 'B 站歌',
      artists: const [Artist(name: 'UP')],
      origin: TrackOrigin.builtin,
    );
    await cache.write(
      'bili:2',
      LyricCacheData(
        provider: 'netease',
        lyric: '[00:01.00]网易云',
        timestamp: DateTime.now().millisecondsSinceEpoch ~/ 1000,
      ),
    );
    var loaderCalls = 0;
    final service = LyricsService(
      providers: const [],
      lyricsCache: cache,
      trackLyricLoader: (t) async {
        loaderCalls++;
        return const LyricsResult(lyric: '[00:02.00]B 站', provider: 'bili');
      },
      nativeLyricAvailable: (t) => false,
    );

    final result = await service.getLyrics(
      'B 站歌',
      'UP',
      'bili:2',
      track: biliTrack,
    );
    expect(result?.provider, 'netease');
    expect(loaderCalls, 0);
  });

  test('手动选择歌词不会被 B 站同源刷新覆盖', () async {
    final prefs = await SharedPreferences.getInstance();
    final cache = LyricsCache(prefs: prefs);
    final service = LyricsService(
      providers: const [],
      lyricsCache: cache,
      trackLyricLoader: (t) async =>
          const LyricsResult(lyric: '[00:02.00]B 站', provider: 'bili'),
      nativeLyricAvailable: (t) => true,
    );
    await service.saveLyrics('bili:3', '[00:03.00]手动', 'netease');
    expect(await service.hasManualLyrics('bili:3'), isTrue);

    final biliTrack = Track(
      id: const TrackId('bili', '3'),
      title: 'B 站歌',
      artists: const [Artist(name: 'UP')],
      origin: TrackOrigin.builtin,
    );
    final result = await service.getLyrics(
      'B 站歌',
      'UP',
      'bili:3',
      track: biliTrack,
    );
    expect(result?.lyric, '[00:03.00]手动');
  });

  test('ignoreCache：跳过缓存强制取原生', () async {
    final prefs = await SharedPreferences.getInstance();
    final cache = LyricsCache(prefs: prefs);
    final biliTrack = Track(
      id: const TrackId('bili', '4'),
      title: 'B 站歌',
      artists: const [Artist(name: 'UP')],
      origin: TrackOrigin.builtin,
    );
    await cache.write(
      'bili:4',
      LyricCacheData(
        provider: 'netease',
        lyric: '[00:01.00]网易云',
        timestamp: DateTime.now().millisecondsSinceEpoch ~/ 1000,
      ),
    );
    var loaderCalls = 0;
    final service = LyricsService(
      providers: const [],
      lyricsCache: cache,
      trackLyricLoader: (t) async {
        loaderCalls++;
        return const LyricsResult(lyric: '[00:02.00]B 站', provider: 'bili');
      },
      nativeLyricAvailable: (t) => false,
    );

    final result = await service.getLyrics(
      'B 站歌',
      'UP',
      'bili:4',
      track: biliTrack,
      ignoreCache: true,
    );
    expect(result?.provider, 'bili');
    expect(loaderCalls, 1);
  });

  test('saveLyrics 透传翻译 / 罗马音 / 逐字（缓存可读回）', () async {
    final service = LyricsService(providers: const []);
    await service.saveLyrics(
      'kw:9',
      '[00:00.00]主',
      'kw',
      translation: '[00:00.00]译',
      lxlyric: '[00:00.00]<0,100>主',
    );

    final result = await service.getLyrics('x', 'y', 'kw:9');
    expect(result?.translation, '[00:00.00]译');
    expect(result?.lxlyric, contains('<0,100>'));
  });

  test('LyricsState 行携带逐字时间轴（lxlyric 对齐）', () async {
    final provider = buildLyricsProvider(
      _StubService(
        const LyricsResult(
          lyric: '[00:01.00]你好',
          lxlyric: '[00:01.00]<0,200>你<200,300>好',
          provider: 'kw',
        ),
      ),
    );
    await provider.load(track('10'));
    expect(provider.currentState.lines.single.words, hasLength(2));
    expect(provider.currentState.lines.single.words!.first.text, '你');
  });
}

/// 可指定渠道 / 结果 / 延迟 / 异常 / 挂起的歌词提供者。
class _ChannelProvider extends LyricProvider {
  _ChannelProvider(
    this._name,
    this._channelKey, {
    this.result,
    this.pending,
    this.delay = Duration.zero,
    this.throws = false,
  });

  final String _name;
  final String _channelKey;
  LyricsPayload? result;
  final Future<LyricsPayload?>? pending;
  final Duration delay;
  final bool throws;
  int getLyricsCalls = 0;
  String? lastTitle;
  String? lastArtist;

  @override
  String get name => _name;

  @override
  String get channelKey => _channelKey;

  @override
  Future<SongMatch?> search(String title, String artist) async => null;

  @override
  Future<List<SongMatch>> searchMultiple(
    String title,
    String artist, {
    int limit = 3,
  }) async => [];

  @override
  Future<String?> fetchLyric(String songId) async => null;

  @override
  Future<LyricsPayload?> getLyrics(String title, String artist) async {
    getLyricsCalls++;
    lastTitle = title;
    lastArtist = artist;
    if (pending != null) return pending;
    if (delay > Duration.zero) await Future<void>.delayed(delay);
    if (throws) throw StateError('boom');
    return result;
  }
}

class _RecordingProvider extends LyricProvider {
  int searchCalls = 0;

  @override
  String get name => 'recording';

  @override
  Future<SongMatch?> search(String title, String artist) async => null;

  @override
  Future<List<SongMatch>> searchMultiple(
    String title,
    String artist, {
    int limit = 3,
  }) async {
    searchCalls++;
    return [];
  }

  @override
  Future<String?> fetchLyric(String songId) async => null;
}

class _SlowProvider extends LyricProvider {
  _SlowProvider(this.completer);

  final Completer<LyricsPayload?> completer;

  @override
  String get name => 'slow';

  @override
  Future<SongMatch?> search(String title, String artist) async => null;

  @override
  Future<List<SongMatch>> searchMultiple(
    String title,
    String artist, {
    int limit = 3,
  }) async => [];

  @override
  Future<String?> fetchLyric(String songId) async => null;

  @override
  Future<LyricsPayload?> getLyrics(String title, String artist) =>
      completer.future;
}

class _FastProvider extends LyricProvider {
  @override
  String get name => 'fast';

  @override
  Future<SongMatch?> search(String title, String artist) async => null;

  @override
  Future<List<SongMatch>> searchMultiple(
    String title,
    String artist, {
    int limit = 3,
  }) async => [];

  @override
  Future<String?> fetchLyric(String songId) async => null;

  @override
  Future<LyricsPayload?> getLyrics(String title, String artist) async =>
      const LyricsPayload(lyric: '[00:00.00]快');
}

class _StubService extends LyricsService {
  _StubService(this.result) : super(providers: const []);

  final LyricsResult? result;

  @override
  Future<LyricsResult?> getLyrics(
    String songName,
    String artistName,
    String trackId, {
    Track? track,
    bool ignoreCache = false,
    bool bypassNegativeCache = false,
  }) async => result;
}

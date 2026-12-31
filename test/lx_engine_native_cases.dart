import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:molia/sources/lx/lx_engine.dart';
import 'package:molia/sources/lx/lx_engine_native.dart' show lxRedirectPolicy;
import 'package:molia/sources/lx/lx_engine_types.dart';
import 'package:molia/sources/lx/lx_script_info.dart';

/// 真实 QuickJS 引擎桥的回归测试（需要本机 quickjs_engine 原生库）。
///
/// 单独一个文件是刻意的：它跑真引擎（isolate + FFI + prelude），比集成测试快、
/// 比纯 Dart 单测真，覆盖「Dart↔JS 投递 / 任务泵 / invoke 超时 / 探活重启」这些
/// 只在真引擎上才成立的行为。原生库缺失时整组跳过：
///
///   LIBQUICKJSC_TEST_PATH=$PWD/build/linux/x64/debug/bundle/lib/libquickjs_c_bridge_plugin.so \
///     flutter test test/lx_engine_native_test.dart
///
/// （`build/linux/x64/debug/bundle/lib/` 由 `flutter build linux --debug` 或
/// `dart run tool/agent/cli.dart test linux` 产出。）
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final skip = _resolveNativeLib() == null
      ? '未找到 quickjs_engine 原生库（LIBQUICKJSC_TEST_PATH），跳过真引擎用例'
      : null;

  group('LxEngine · 真实 QuickJS', () {
    late HttpServer server;
    late int port;
    late LxEngine engine;

    setUpAll(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      port = server.port;
      server.listen(_handleRequest);
    });

    tearDownAll(() async {
      await server.close(force: true);
    });

    setUp(() {
      engine = LxEngine();
    });

    tearDown(() async {
      await engine.close();
    });

    test('start 声明源；lx.request 回原文 raw，body 由 prelude 还原', () async {
      final sources = await engine.start(_scriptInfo(_probeScript(port)));
      expect(sources.keys, contains('mock'));

      final logs = <String>[];
      engine.logs.listen(
        (entry) => logs.add('${entry.level}:${entry.message}'),
      );

      final data = await _probe(engine) as Map;
      expect(data['statusCode'], 200);
      // raw 必须是响应原文（换行、空格、键序原样）
      expect(data['raw'], _jsonBody);
      // body 是解析后的对象（脚本读 resp.body 与回调第三参数都拿到它）
      expect((data['body'] as Map)['url'], 'http://cdn.example.com/9.mp3');
      expect((data['third'] as Map)['url'], 'http://cdn.example.com/9.mp3');
      expect(data['sameObject'], isTrue, reason: '第三参数必须与 resp.body 同一对象');
      // 脚本声明的请求头原样到达服务端，响应头原样回给脚本
      expect(data['echoHeader'], 'molia-test');
      expect(data['headers'] as Map, contains('x-echo'));
      expect(logs, contains('log:probe probe'));
    }, skip: skip);

    test('非 JSON 响应：body 退化为原文', () async {
      await engine.start(_scriptInfo(_probeScript(port)));
      final data = await _probe(engine, action: 'text') as Map;
      expect(data['raw'], _textBody);
      expect(data['body'], _textBody);
    }, skip: skip);

    test('follow_max: 0 不跟随重定向：3xx 原样交给脚本', () async {
      await engine.start(_scriptInfo(_probeScript(port)));

      // /hop/1 回 302 → /hop/0，声明不跟随时脚本应收到 302 本身（含响应体）
      final data = await _redirect(engine, hop: 1, followMax: 0) as Map;
      expect(data['statusCode'], 302);
      expect(data['raw'], '{"hop":1}', reason: '不跟随时 3xx 的响应体也必须可读');
    }, skip: skip);

    test('follow_max: 2 跟到第 2 跳：拿到链路终点的 200', () async {
      await engine.start(_scriptInfo(_probeScript(port)));

      // /hop/2 → /hop/1 → /hop/0（200）：恰好两跳，应跟到终点
      final data = await _redirect(engine, hop: 2, followMax: 2) as Map;
      expect(data['statusCode'], 200);
      expect(data['raw'], '{"hop":0}');
    }, skip: skip);

    test('follow_max 是上限：超过声明跳数的重定向以请求错误结束', () async {
      await engine.start(_scriptInfo(_probeScript(port)));

      // 同一条 /hop/2 链声明 1 跳：跟完第 1 跳后仍是 3xx，必须报错而不是继续跟
      final data = await _redirect(engine, hop: 2, followMax: 1) as Map;
      expect(data['error'], isNotNull);
      expect(data['statusCode'], isNull);
    }, skip: skip);

    test('未声明 follow_max：沿用宿主默认（跟随），不改变存量脚本行为', () async {
      await engine.start(_scriptInfo(_probeScript(port)));

      final data = await _redirect(engine, hop: 1, followMax: null) as Map;
      expect(data['statusCode'], 200);
      expect(data['raw'], '{"hop":0}');
    }, skip: skip);

    test('invoke 超时只失败该请求，不重启引擎', () async {
      await engine.start(_scriptInfo(_probeScript(port)));

      await expectLater(
        engine.search(
          source: 'mock',
          action: 'hang',
          keyword: 'x',
          timeout: const Duration(milliseconds: 400),
        ),
        throwsA(isA<LxEngineTimeoutException>()),
      );
      expect(engine.isRunning, isTrue, reason: '脚本没卡死，引擎不该被重启');

      // 后续请求照常执行：单个请求超时不得影响同一引擎的其他请求
      final data = await _probe(engine) as Map;
      expect((data['body'] as Map)['url'], 'http://cdn.example.com/9.mp3');
    }, skip: skip);

    test('lx.request 超时覆盖响应体读取：响应体卡住也会结算', () async {
      await engine.start(_scriptInfo(_probeScript(port)));

      final stopwatch = Stopwatch()..start();
      final result = await engine.search(
        source: 'mock',
        action: 'stall',
        keyword: 'x',
        timeout: const Duration(seconds: 5),
      );
      expect(result, contains('timeout'));
      expect(
        stopwatch.elapsed,
        lessThan(const Duration(seconds: 2)),
        reason: '响应体阶段的超时必须掐断请求，而不是等 invoke 超时',
      );
      expect(engine.isRunning, isTrue);
    }, skip: skip);

    test('invoke 超时只按自身在途 HTTP 延长，不被并发请求拖长', () async {
      await engine.start(_scriptInfo(_probeScript(port)));

      final slow = engine.search(
        source: 'mock',
        action: 'slow',
        keyword: 'x',
        timeout: const Duration(seconds: 5),
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final stopwatch = Stopwatch()..start();
      await expectLater(
        engine.search(
          source: 'mock',
          action: 'hang',
          keyword: 'x',
          timeout: const Duration(milliseconds: 300),
        ),
        throwsA(isA<LxEngineTimeoutException>()),
      );
      expect(
        stopwatch.elapsed,
        lessThan(const Duration(seconds: 1)),
        reason: 'hang 没有自己的在途 HTTP，不能被其它请求的慢 HTTP 延长',
      );
      expect(await slow, 'http://cdn.example.com/slow.mp3');
    }, skip: skip);

    test('dispose 立即让等待 ready 的 start 失败，不白等超时', () async {
      final startFuture = engine.start(
        _scriptInfo("console.log('never init')"),
        timeout: const Duration(seconds: 30),
      );
      final startExpectation = expectLater(
        startFuture,
        throwsA(isA<LxEngineException>()),
      );
      await Future<void>.delayed(const Duration(milliseconds: 250));
      final stopwatch = Stopwatch()..start();
      await engine.dispose();
      await startExpectation;
      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 2)));
    }, skip: skip);

    test('并发 start：旧启动被取消，新引擎生效且旧 isolate 被清理', () async {
      const slowScript = '''
const { EVENT_NAMES, send } = globalThis.lx
setTimeout(() => {
  send(EVENT_NAMES.inited, {
    sources: {
      old: { name: '旧', type: 'music', actions: ['musicUrl'], qualitys: ['128k'] },
    },
  })
}, 1000)
''';
      final slowFuture = engine.start(
        _scriptInfo(slowScript),
        timeout: const Duration(seconds: 5),
      );
      final slowExpectation = expectLater(
        slowFuture,
        throwsA(isA<LxEngineException>()),
      );
      await Future<void>.delayed(const Duration(milliseconds: 150));
      final sources = await engine.start(
        _scriptInfo(_probeScript(port)),
        timeout: const Duration(seconds: 5),
      );
      expect(sources.keys, contains('mock'));
      expect(sources.keys, isNot(contains('old')));
      await slowExpectation;
      expect(engine.isRunning, isTrue);
      final probe = await _probe(engine) as Map;
      expect(probe['statusCode'], 200);
    }, skip: skip);

    test('invoke 预算随脚本声明的在途 HTTP 超时自适应延长', () async {
      await engine.start(_scriptInfo(_probeScript(port)));

      // 服务端延迟 900ms、脚本声明请求超时 3s：invoke 默认预算 300ms 会在
      // 探活后按脚本声明延长，请求最终成功而不是被判超时。
      final data = await engine.search(
        source: 'mock',
        action: 'slow',
        keyword: 'x',
        timeout: const Duration(milliseconds: 300),
      );
      expect(data, 'http://cdn.example.com/slow.mp3');
      expect(engine.isRunning, isTrue);

      // 延长只发生在有在途 HTTP 时：空闲后同一引擎的请求仍按默认预算走
      final probe = await _probe(engine) as Map;
      expect(probe['statusCode'], 200);
    }, skip: skip);

    test('大响应（约 1MB JSON）经 FFI 投递不撑爆 JS 堆', () async {
      await engine.start(_scriptInfo(_probeScript(port)));
      final data = await _probe(engine, action: 'big') as Map;
      expect(data['count'], 4000);
      expect(data['first'], 'name-0');
      expect(data['rawLength'], greaterThan(100000));
      expect(engine.isRunning, isTrue);
    }, skip: skip);

    test('Promise 微任务链与 setTimeout 回调都能推进到响应', () async {
      await engine.start(_scriptInfo(_probeScript(port)));

      // 纯微任务链：没有网络、没有定时器，只靠交付后的任务泵推进
      expect(await _probe(engine, action: 'micro'), 'micro-ok');
      // 定时器回调：由运行时的 Dart Timer 触发后，回调里排入的微任务要靠泵推进
      expect(await _probe(engine, action: 'timer'), 'timer-ok');
    }, skip: skip);

    test('脚本卡死事件循环：探活失败 → 引擎被重启', () async {
      await engine.start(_scriptInfo(_probeScript(port)));

      await expectLater(
        engine.search(
          source: 'mock',
          action: 'spin',
          keyword: 'x',
          timeout: const Duration(milliseconds: 300),
        ),
        throwsA(
          isA<LxEngineException>().having(
            (e) => e.message,
            'message',
            contains('引擎无响应'),
          ),
        ),
      );
      expect(engine.isRunning, isFalse, reason: '死循环必须走重启路径');

      // 重新 start 后引擎可用（监督者据此自愈）
      final sources = await engine.start(_scriptInfo(_probeScript(port)));
      expect(sources.keys, contains('mock'));
      expect(engine.isRunning, isTrue);
    }, skip: skip);

    test('getMusicUrl：脚本返回空地址 → LxResolveRejectedException', () async {
      await engine.start(_scriptInfo(_probeScript(port)));

      await expectLater(
        engine.getMusicUrl(
          source: 'mock',
          musicInfo: const {'noUrl': true},
          quality: '128k',
        ),
        throwsA(
          isA<LxResolveRejectedException>().having(
            (e) => e.message,
            'message',
            contains('有效的播放地址'),
          ),
        ),
      );

      // 同一个引擎随后仍能正常取链：拒绝只代表该档位没地址，不是引擎故障。
      expect(
        await engine.getMusicUrl(
          source: 'mock',
          musicInfo: const {'id': '1'},
          quality: '128k',
        ),
        'https://cdn.example.com/music-128k.mp3',
      );
      expect(engine.isRunning, isTrue);
    }, skip: skip);
  });

  // follow_max → 重定向策略的纯映射：不依赖原生库，CI 上也能覆盖。
  group('follow_max 重定向策略', () {
    test('未声明 / 非数值：不覆盖宿主默认', () {
      for (final raw in <Object?>[null, '2', double.nan]) {
        final policy = lxRedirectPolicy(raw);
        expect(policy.followRedirects, isNull, reason: 'raw=$raw');
        expect(policy.maxRedirects, isNull, reason: 'raw=$raw');
      }
    });

    test('0 / 负数：不跟随（3xx 交给脚本）', () {
      for (final raw in <Object?>[0, -1]) {
        final policy = lxRedirectPolicy(raw);
        expect(policy.followRedirects, isFalse, reason: 'raw=$raw');
        expect(policy.maxRedirects, 0, reason: 'raw=$raw');
      }
    });

    test('正数：最多跟随 N 跳', () {
      final policy = lxRedirectPolicy(3);
      expect(policy.followRedirects, isTrue);
      expect(policy.maxRedirects, 3);
    });
  });
}

const _jsonBody =
    '{ "url": "http://cdn.example.com/9.mp3",\n "list": [1, 2, 3] }';
const _textBody = '<html>not json</html>';

/// 约 1MB 的 JSON（4000 条 × 约 250B），用来确认大 payload 走 FFI 投递不炸。
final String _bigBody = _buildBigBody();

String _buildBigBody() {
  final filler = 'x' * 200;
  final items = [
    for (var i = 0; i < 4000; i++)
      '{"name":"name-$i","id":"id-$i","description":"$filler"}',
  ];
  return '{"list":[${items.join(',')}]}';
}

/// 测试脚本：把 HTTP 桥的行为原样回报给宿主，另有 hang / spin / slow 探针。
String _probeScript(int port) =>
    '''
const { EVENT_NAMES, request, on, send } = globalThis.lx
const base = 'http://127.0.0.1:$port'
const get = (url, options) => new Promise((resolve, reject) => {
  request(url, options, (err, resp, body) => {
    if (err) return reject(err)
    resolve({ resp: resp, body: body })
  })
})
on(EVENT_NAMES.request, ({ source, action, info }) => {
  console.log('probe ' + action)
  switch (action) {
    case 'probe':
      return get(base + '/json', { method: 'GET', headers: { 'x-molia': 'molia-test' } })
        .then(({ resp, body }) => ({
          statusCode: resp.statusCode,
          raw: resp.raw,
          body: resp.body,
          third: body,
          sameObject: resp.body === body,
          headers: resp.headers,
          echoHeader: resp.headers['x-echo'],
        }))
    case 'text':
      return get(base + '/text', { method: 'GET' }).then(({ resp, body }) => ({
        raw: resp.raw,
        body: resp.body,
      }))
    case 'big':
      return get(base + '/big', { method: 'GET' }).then(({ resp, body }) => ({
        count: body.list.length,
        first: body.list[0].name,
        rawLength: resp.raw.length,
      }))
    case 'slow':
      return get(base + '/slow', { method: 'GET', timeout: 3000 })
        .then(({ body }) => body.url)
    case 'hang':
      return new Promise(() => {})
    case 'stall':
      return new Promise((resolve) => {
        request(base + '/stall', { method: 'GET', timeout: 300 }, (err) => {
          resolve(err ? String(err.message || err) : 'no-error')
        })
      })
    case 'micro':
      return Promise.resolve().then(() => Promise.resolve('micro-ok'))
    case 'musicUrl':
      // 模拟脚本「该档位没地址」：返回空串，由引擎侧判定为明确拒绝。
      if (info.musicInfo && info.musicInfo.noUrl) return ''
      return 'https://cdn.example.com/music-' + info.type + '.mp3'
    case 'timer':
      return new Promise((resolve) => { setTimeout(() => resolve('timer-ok'), 50) })
    case 'redirect':
      {
        // keyword 里带 hop（剩余跳数）与 followMax（是否声明 follow_max）
        const spec = JSON.parse(info.keyword)
        const options = { method: 'GET' }
        if (typeof spec.followMax === 'number') options.follow_max = spec.followMax
        return new Promise((resolve) => {
          request(base + '/hop/' + spec.hop, options, (err, resp) => {
            if (err) return resolve({ error: String(err.message || err) })
            resolve({ statusCode: resp.statusCode, raw: resp.raw })
          })
        })
      }
    case 'spin':
      {
        const t = Date.now()
        while (Date.now() - t < 3000) {}
        return 'never'
      }
    default:
      return Promise.reject(new Error('unknown action: ' + action))
  }
})
console.log('probe script ready')
send(EVENT_NAMES.inited, {
  sources: { mock: { name: 'Mock', type: 'music', actions: ['musicUrl', 'probe', 'text', 'big', 'slow', 'hang', 'stall', 'spin', 'micro', 'timer', 'redirect'], qualitys: ['128k'] } },
})
''';

Future<dynamic> _probe(LxEngine engine, {String action = 'probe'}) =>
    engine.search(source: 'mock', action: action, keyword: 'x');

/// 请求本机 `/hop/<hop>` 重定向链：hop 为链路剩余跳数（0 是终点 200），
/// followMax 为脚本声明值（null = 不声明，走宿主默认策略）。
Future<dynamic> _redirect(
  LxEngine engine, {
  required int hop,
  required int? followMax,
}) => engine.search(
  source: 'mock',
  action: 'redirect',
  keyword: jsonEncode({'hop': hop, 'followMax': followMax}),
);

LxScriptInfo _scriptInfo(String script) => LxScriptInfo(
  id: 'mock-script',
  name: 'Mock 音源',
  description: '测试用',
  version: '1.0.0',
  author: 'test',
  homepage: '',
  script: script,
  importedAt: 0,
);

Future<void> _handleRequest(HttpRequest request) async {
  final path = request.uri.path;
  if (path == '/slow') {
    await Future<void>.delayed(const Duration(milliseconds: 900));
    _write(request, '{"url":"http://cdn.example.com/slow.mp3"}');
    return;
  }
  if (path.startsWith('/hop/')) {
    final remaining = int.tryParse(path.substring('/hop/'.length)) ?? 0;
    if (remaining > 0) {
      // 3xx 故意带 body：校验「不跟随」时脚本仍能读到 3xx 的响应体
      request.response
        ..statusCode = HttpStatus.found
        ..headers.set(HttpHeaders.locationHeader, '/hop/${remaining - 1}')
        ..write('{"hop":$remaining}');
      unawaited(request.response.close());
      return;
    }
    _write(request, '{"hop":0}');
    return;
  }
  if (path == '/text') {
    _write(request, _textBody, contentType: 'text/html');
    return;
  }
  if (path == '/stall') {
    final response = request.response
      ..statusCode = 200
      ..headers.contentType = ContentType.json
      ..write('{"url":"');
    await response.flush();
    try {
      await response.done;
    } catch (_) {
      // 客户端超时取消连接会关闭 response。
    }
    return;
  }
  if (path == '/big') {
    _write(request, _bigBody);
    return;
  }
  _write(request, _jsonBody);
}

void _write(
  HttpRequest request,
  String body, {
  String contentType = 'application/json; charset=utf-8',
}) {
  final response = request.response
    ..statusCode = 200
    ..headers.contentType = ContentType.parse(contentType)
    ..headers.set('x-echo', request.headers.value('x-molia') ?? '')
    ..write(body);
  unawaited(response.close());
}

/// 复刻 quickjs_engine 的测试库解析：`flutter test` 下它只看
/// LIBQUICKJSC_TEST_PATH 与包内 native/build 目录。
/// 返回可加载的库路径；解析不到时整组跳过。
String? _resolveNativeLib() {
  if (Platform.isWindows || Platform.isMacOS) return null;
  final override = Platform.environment['LIBQUICKJSC_TEST_PATH'];
  if (override != null && override.isNotEmpty && File(override).existsSync()) {
    return override;
  }
  const candidates = [
    'packages/quickjs_engine/native/build/libquickjs_c_bridge_plugin.so',
    '../packages/quickjs_engine/native/build/libquickjs_c_bridge_plugin.so',
    'native/build/libquickjs_c_bridge_plugin.so',
  ];
  for (final path in candidates) {
    if (File(path).existsSync()) return path;
  }
  return null;
}

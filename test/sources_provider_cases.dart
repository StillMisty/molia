import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:molia/domain/models/source.dart' as domain;
import 'package:molia/domain/models/source_script.dart';
import 'package:molia/providers/sources_backend.dart';
import 'package:molia/providers/sources_provider.dart';
import 'package:molia/sources/lx/lx_engine.dart';
import 'package:molia/sources/lx/lx_engine_supervisor.dart';
import 'package:molia/sources/lx/lx_engine_types.dart';
import 'package:molia/sources/lx/lx_script_info.dart';
import 'package:molia/sources/source_manager.dart';
import 'package:molia/sources/source_track.dart' show kLxQualityOrder;

import 'support/settings_test_support.dart';

/// SourcesProvider 委托回归：导入 / 激活 / 排序 / 音质 / 在线更新全部经由
/// fake 引擎 + 本地 mock HTTP 服务验证，不依赖真实 quickjs 桥接。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _TestScriptServer server;
  HttpOverrides? savedOverrides;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    // flutter_test 默认把 HttpClient 请求短路为 400；恢复真实网络以访问
    // 127.0.0.1 的本地 mock HttpServer（与 lx_script_update_test 一致）。
    savedOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    server = _TestScriptServer();
    await server.start();
  });

  tearDown(() async {
    await server.close();
    HttpOverrides.global = savedOverrides;
  });

  Future<_Fixture> fixture({Map<String, LxSourceDecl>? sources}) async {
    final engine = _FakeLxEngine()
      ..nextSources =
          sources ??
          {
            'test': const LxSourceDecl(
              key: 'test',
              name: '测试源',
              actions: ['musicUrl', 'search'],
              qualitys: ['128k', '320k'],
            ),
          };
    final supervisor = LxEngineSupervisor(
      engineFactory: () => engine,
      restartDelays: const [Duration(milliseconds: 10)],
    );
    final manager = SourceManager(
      engine: supervisor,
      settings: testSettingsRegistry(),
    );
    await manager.init();
    final provider = SourcesProvider(SourceManagerBackend(manager));
    addTearDown(provider.dispose);
    addTearDown(manager.dispose);
    addTearDown(supervisor.close);
    return _Fixture(provider, manager, engine);
  }

  test('导入并激活：scripts / activeScript / activeSourceEntries 领域转换', () async {
    final f = await fixture();
    final info = await f.provider.importScript(_script(), activate: true);

    expect(info.name, 'provider 测试音源');
    expect(f.provider.scripts, hasLength(1));
    expect(f.provider.activeScriptId, info.id);
    expect(f.provider.activeScript?.name, 'provider 测试音源');
    expect(f.provider.activeScript?.sources.keys, contains('test'));
    expect(f.provider.hasActiveSource, isTrue);

    expect(f.provider.activeSourceEntries, hasLength(1));
    final entry = f.provider.activeSourceEntries.single;
    expect(entry.key, 'test');
    expect(entry.name, '测试源');
    expect(entry.actions, containsAll(['musicUrl', 'search']));
    expect(entry.canSearch, isTrue);
  });

  test('deactivate / removeScript 委托', () async {
    final f = await fixture();
    await f.provider.importScript(_script(), activate: true);

    await f.provider.deactivate();
    expect(f.provider.activeScriptId, isNull);
    expect(f.provider.activeSourceEntries, isEmpty);

    final id = f.provider.scripts.single.id;
    await f.provider.removeScript(id);
    expect(f.provider.scripts, isEmpty);
    expect(f.manager.scripts, isEmpty);
  });

  test('retryEngine：引擎熔断后经 provider 重试恢复并刷新状态', () async {
    final f = await fixture();
    await f.provider.importScript(_script(), activate: true);
    expect(f.provider.hasActiveSource, isTrue);

    // 运行期崩溃 + 重启必然失败 → 引擎进入 failed；activeError 同步可读，
    // 音源页据此显示重试入口。
    f.engine.failInvoke = true;
    f.engine.failStart = true;
    await expectLater(
      f.manager.searchWithMeta('test', 'hello'),
      throwsA(isA<LxEngineException>()),
    );
    await _waitUntil(() => f.manager.engineFailed);

    expect(f.provider.hasActiveSource, isFalse);
    expect(f.provider.activeError, isNotNull);
    expect(f.provider.activeScriptId, isNotNull);

    // 网络 / 脚本恢复后重试立即拉起引擎（不等 60s 半开冷却）。
    f.engine.failInvoke = false;
    f.engine.failStart = false;
    expect(await f.provider.retryEngine(), isTrue);

    expect(f.provider.activeError, isNull);
    expect(f.provider.hasActiveSource, isTrue);
    expect(f.provider.activeSourceEntries, isNotEmpty);
  });

  test('channels / reorderChannel / resetChannelOrder：含内置发现平台且可排序', () async {
    final f = await fixture(
      sources: {
        'a': const LxSourceDecl(
          key: 'a',
          name: 'A',
          actions: ['search'],
          qualitys: [],
        ),
        'b': const LxSourceDecl(
          key: 'b',
          name: 'B',
          actions: ['search'],
          qualitys: [],
        ),
      },
    );
    await f.provider.importScript(_script(), activate: true);

    // 渠道 = 脚本搜索源 + 内置发现平台并集。
    // 可搜索源在前（bili 原生可搜索），发现-only 平台在后。
    expect(f.provider.channels.map((o) => o.key).toList(), [
      'a',
      'b',
      'bili',
      'tx',
      'wy',
      'kg',
      'kw',
      'mg',
      'qs',
    ]);
    // bili 原生搜索 + 发现（音乐榜 / 热搜）都可用，与其它发现平台同列。
    expect(f.provider.channels.where((o) => o.discoverable).map((o) => o.key), [
      'bili',
      'tx',
      'wy',
      'kg',
      'kw',
      'mg',
      'qs',
    ]);
    expect(f.provider.searchableSources.map((o) => o.key).toList(), [
      'a',
      'b',
      'bili',
    ]);

    // provider 视图与 manager 的画像快照逐项一致（canSearch / enabled
    // 只在 manager 算一次）。
    final channelProfiles = f.manager.sourceProfiles.channels;
    expect(
      f.provider.channels.map((o) => o.capabilities.search),
      channelProfiles.map((p) => p.searchable),
    );
    expect(
      f.provider.channels.map((o) => o.enabled),
      channelProfiles.map((p) => p.enabled),
    );

    // 拖拽语义：onReorderItem 的 newIndex 已校正，直接按下标搬移。
    await f.provider.reorderChannel(1, 0);
    expect(f.provider.sourceOrder, [
      'b',
      'a',
      'bili',
      'tx',
      'wy',
      'kg',
      'kw',
      'mg',
      'qs',
    ]);
    expect(f.provider.searchableSources.map((o) => o.key).toList(), [
      'b',
      'a',
      'bili',
    ]);

    await f.provider.resetChannelOrder();
    expect(f.provider.sourceOrder, isEmpty);
    expect(f.provider.searchableSources.map((o) => o.key).toList(), [
      'a',
      'b',
      'bili',
    ]);
  });

  test(
    'channels / searchableSources：同一 SourceDescriptor 形状，provider 直接委托 manager',
    () async {
      final f = await fixture(
        sources: {
          'a': const LxSourceDecl(
            key: 'a',
            name: 'A',
            actions: ['search'],
            qualitys: [],
          ),
        },
      );
      await f.provider.importScript(_script(), activate: true);

      // 静态类型即是领域渠道形状：两层都不再有第二种结构。
      final List<domain.SourceDescriptor> channels = f.provider.channels;
      final List<domain.SourceDescriptor> searchable =
          f.provider.searchableSources;

      final profiles = f.manager.sourceProfiles.channels;
      expect(channels, hasLength(profiles.length));
      for (var index = 0; index < profiles.length; index++) {
        final profile = profiles[index];
        final descriptor = channels[index];
        expect(descriptor.key, profile.key, reason: profile.key);
        expect(
          descriptor.displayName,
          profile.displayName,
          reason: profile.key,
        );
        expect(
          descriptor.capabilities,
          profile.capabilities,
          reason: profile.key,
        );
        expect(descriptor.enabled, profile.enabled, reason: profile.key);
        expect(
          descriptor.discoverable,
          profile.discoverable,
          reason: profile.key,
        );
        expect(descriptor.order, index, reason: 'order 就是渠道列表下标');
      }
      // sources 层 → domain 层的 kind 映射只发生在画像投影里。
      expect(
        channels.firstWhere((d) => d.key == 'a').kind,
        domain.SourceKind.lx,
      );
      expect(
        channels.firstWhere((d) => d.key == 'bili').kind,
        domain.SourceKind.builtin,
      );

      // provider 视图与 manager 完全一致（字段只在 manager 存一份）。
      expect(channels, f.manager.channels);
      expect(searchable, f.manager.searchableSources);
      expect(searchable.every((d) => d.enabled), isTrue);
      expect(searchable.every((d) => d.capabilities.search), isTrue);
    },
  );

  test('capabilitiesFor：内置平台搜索能力跟随脚本可取链，与渠道 canSearch 一致', () async {
    final f = await fixture(
      sources: {
        'wy': const LxSourceDecl(
          key: 'wy',
          name: '网易音乐',
          actions: ['musicUrl'],
          qualitys: ['320k'],
        ),
        'plain': const LxSourceDecl(
          key: 'plain',
          name: '仅取链',
          actions: ['musicUrl'],
          qualitys: ['320k'],
        ),
      },
    );
    await f.provider.importScript(_script(), activate: true);

    // 渠道侧：内置平台在有可取链脚本时可搜索（搜索由 Dart 移植实现）。
    final wyChannel = f.provider.channels.firstWhere((o) => o.key == 'wy');
    expect(wyChannel.capabilities.search, isTrue);
    expect(f.provider.searchableSources.map((o) => o.key), contains('wy'));

    // 描述符能力必须与渠道一致；search=false 会让
    // 渠道→搜索源同步被静默拒绝（搜索停留在旧源）。
    final wyCaps = f.manager.capabilitiesFor('wy');
    expect(wyCaps.search, isTrue);
    expect(wyCaps.pagination, isTrue);
    expect(wyCaps.resolveUrl, isTrue);

    // 脚本扩展源仍按脚本声明（未声明 search → 不可搜索）。
    expect(f.manager.capabilitiesFor('plain').search, isFalse);
  });

  test('setChannelEnabled：停用后从可搜索列表消失，启用后恢复', () async {
    final f = await fixture(
      sources: {
        'a': const LxSourceDecl(
          key: 'a',
          name: 'A',
          actions: ['search'],
          qualitys: [],
        ),
      },
    );
    await f.provider.importScript(_script(), activate: true);

    // bili 不依赖脚本，默认在搜索源里；分别停用验证互不影响。
    await f.provider.setChannelEnabled('a', false);
    expect(f.provider.searchableSources.map((o) => o.key).toList(), ['bili']);
    final disabled = f.provider.channels.firstWhere((o) => o.key == 'a');
    expect(disabled.enabled, isFalse);

    await f.provider.setChannelEnabled('bili', false);
    expect(f.provider.searchableSources, isEmpty);

    await f.provider.setChannelEnabled('a', true);
    await f.provider.setChannelEnabled('bili', true);
    expect(f.provider.searchableSources.map((o) => o.key).toList(), [
      'a',
      'bili',
    ]);
  });

  test('音质：qualityOptions 值/显示名 + setPreferredQuality 委托', () async {
    final f = await fixture();
    expect(
      f.provider.qualityOptions.map((o) => o.value).toList(),
      kLxQualityOrder,
    );
    expect(f.provider.qualityOptions.first.displayName, 'Hi-Res');
    expect(f.provider.qualityOptions.last.displayName, '128K');

    await f.provider.setPreferredQuality('flac');
    expect(f.provider.preferredQuality, 'flac');
    expect(f.manager.preferredQuality, 'flac');
  });

  test('checkScriptUpdate：脚本不存在 / 无更新地址 → 可读 SourceScriptException', () async {
    final f = await fixture();
    final info = await f.provider.importScript(_script());

    await expectLater(
      f.provider.checkScriptUpdate('missing'),
      throwsA(isA<SourceScriptException>()),
    );
    await expectLater(
      f.provider.checkScriptUpdate(info.id),
      throwsA(
        predicate(
          (e) => e is SourceScriptException && e.message.contains('更新地址'),
        ),
      ),
    );
  });

  test('check/applyScriptUpdate：委托成功且 apply 复用 check 的下载结果', () async {
    final f = await fixture();
    final url = server.url('/source.js');
    server.text('/source.js', _script(version: '2.0.0', updateUrl: url));
    final imported = await f.provider.importScript(_script(updateUrl: url));

    final check = await f.provider.checkScriptUpdate(imported.id);
    expect(check.hasUpdate, isTrue);
    expect(check.currentVersion, '1.0.0');
    expect(check.latestVersion, '2.0.0');

    final updated = await f.provider.applyScriptUpdate(imported.id);
    expect(updated.version, '2.0.0');
    expect(f.provider.scripts.single.version, '2.0.0');
    expect(server.hits('/source.js'), 1, reason: 'apply 应复用 check 的下载结果');
  });

  test('checkScriptUpdates(autoApply: true)：静默应用成功且只下载一次', () async {
    final f = await fixture();
    final url = server.url('/source.js');
    server.text('/source.js', _script(version: '2.0.0', updateUrl: url));
    final imported = await f.provider.importScript(_script(updateUrl: url));
    expect(f.provider.activeScriptId, imported.id);

    final pending = await f.manager.checkScriptUpdates(autoApply: true);

    expect(pending, isEmpty, reason: '静默应用成功后不再进入提示列表');
    expect(f.provider.scripts.single.version, '2.0.0');
    expect(server.hits('/source.js'), 1, reason: '应用应复用检查阶段的下载结果');
    expect(f.provider.sourceUpdateLastCheckedAt, isNotNull);
    expect(f.provider.state.sourceUpdateLastCheckedAt, isNotNull);
    expect(f.engine.startCalls, 2, reason: '更新当前激活脚本后重新激活引擎');
  });

  test('checkScriptUpdates(autoApply: true)：应用失败仍返回待提示项', () async {
    final f = await fixture();
    final url = server.url('/source.js');
    server.text('/source.js', _script(version: '2.0.0', updateUrl: url));
    final imported = await f.provider.importScript(_script(updateUrl: url));

    f.engine.failStart = true;
    final pending = await f.manager.checkScriptUpdates(autoApply: true);

    expect(pending, hasLength(1));
    expect(pending.single.id, imported.id);
    expect(pending.single.currentVersion, '1.0.0');
    expect(pending.single.latestVersion, '2.0.0');
    expect(server.hits('/source.js'), 1);
  });

  test('激活在途时应用更新：只替换脚本，不并发 start 引擎', () async {
    final f = await fixture();
    final url = server.url('/source.js');
    final imported = await f.provider.importScript(
      _script(updateUrl: url),
      activate: true,
    );
    expect(f.engine.startCalls, 1);

    // 让下一次激活挂在 start 里，模拟用户「立即更新」/ 启动检查恰好
    // 与激活启动撞在一起。
    f.engine.startGate = Completer<void>();
    final activating = f.manager.activate(imported.id);
    expect(f.engine.startCalls, 2);

    server.text('/source.js', _script(version: '2.0.0', updateUrl: url));
    await f.manager.applyScriptUpdate(imported.id);

    expect(f.engine.startCalls, 2, reason: '激活在途时不再启动第二次引擎');
    expect(f.provider.scripts.single.version, '2.0.0');

    f.engine.startGate!.complete();
    await activating;
  });

  test('音源自动更新偏好：快照与 setter 转发到 manager', () async {
    final f = await fixture();
    expect(f.provider.sourceUpdatePolicy, SourceUpdatePolicy.never);
    expect(f.provider.sourceUpdateSilent, isFalse);

    await f.provider.setSourceUpdatePolicy(SourceUpdatePolicy.daily);
    await f.provider.setSourceUpdateSilent(true);

    expect(f.manager.sourceUpdatePolicy, SourceUpdatePolicy.daily);
    expect(f.manager.sourceUpdateSilent, isTrue);
    final state = f.provider.state;
    expect(state.sourceUpdatePolicy, SourceUpdatePolicy.daily);
    expect(state.sourceUpdateSilent, isTrue);
  });

  test('importFromUrl：下载 → 解析 → 导入并激活', () async {
    final f = await fixture();
    server.text('/source.js', _script());

    final info = await f.provider.importFromUrl(server.url('/source.js'));
    expect(info.name, 'provider 测试音源');
    expect(f.provider.activeScriptId, info.id);
    expect(f.provider.hasActiveSource, isTrue);
  });

  test('快照：state 聚合脚本 / 渠道 / 偏好，并在通知后换新', () async {
    final f = await fixture();
    expect(f.provider.state.scripts, isEmpty);
    expect(f.provider.state.channels, isNotEmpty);

    var notifications = 0;
    void count() => notifications++;
    f.provider.changes.addListener(count);
    addTearDown(() => f.provider.changes.removeListener(count));

    final info = await f.provider.importScript(_script(), activate: true);

    expect(notifications, greaterThan(0));
    final state = f.provider.state;
    expect(state.activeScriptId, info.id);
    expect(state.scripts.single.id, info.id);
    expect(state.preferredQuality, f.provider.preferredQuality);
    expect(state.channels, f.provider.channels);
    expect(
      () => state.channels.add(state.channels.first),
      throwsUnsupportedError,
      reason: '快照里的列表必须是不可变视图',
    );
  });

  test('importFromUrl：非 HTTP(S) 地址 / 404 → 可读 SourceScriptException', () async {
    final f = await fixture();

    await expectLater(
      f.provider.importFromUrl('ftp://example.com/source.js'),
      throwsA(
        predicate(
          (e) => e is SourceScriptException && e.message.contains('HTTP(S)'),
        ),
      ),
    );
    await expectLater(
      f.provider.importFromUrl(server.url('/missing.js')),
      throwsA(
        predicate(
          (e) => e is SourceScriptException && e.message.contains('404'),
        ),
      ),
    );
  });
}

/// 轮询等待异步状态（避免用真实长延时）。
Future<void> _waitUntil(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 3),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) fail('等待条件超时');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

class _Fixture {
  final SourcesProvider provider;
  final SourceManager manager;
  final _FakeLxEngine engine;

  const _Fixture(this.provider, this.manager, this.engine);
}

/// 可编程 fake 引擎：记录 start 重放并返回预设源声明。
class _FakeLxEngine implements LxEngine {
  bool running = false;
  bool failStart = false;
  bool failInvoke = false;
  int startCalls = 0;
  Completer<void>? startGate;
  Map<String, LxSourceDecl> nextSources = {};

  final StreamController<LxLogEntry> _logs =
      StreamController<LxLogEntry>.broadcast();
  final StreamController<LxUpdateAlert> _alerts =
      StreamController<LxUpdateAlert>.broadcast();
  Map<String, LxSourceDecl> _sources = {};
  LxScriptInfo? _script;

  @override
  bool get isRunning => running;

  @override
  Stream<LxLogEntry> get logs => _logs.stream;

  @override
  Stream<LxUpdateAlert> get updateAlerts => _alerts.stream;

  @override
  Map<String, LxSourceDecl> get sources => Map.unmodifiable(_sources);

  @override
  LxScriptInfo? get script => _script;

  @override
  Future<Map<String, LxSourceDecl>> start(
    LxScriptInfo script, {
    Duration timeout = const Duration(seconds: 30),
  }) async {
    startCalls++;
    final gate = startGate;
    if (gate != null) await gate.future;
    if (failStart) {
      running = false;
      throw const LxEngineException('脚本初始化失败（fake）');
    }
    _script = script;
    _sources = Map<String, LxSourceDecl>.from(nextSources);
    running = true;
    return Map<String, LxSourceDecl>.from(_sources);
  }

  void _simulateInvoke() {
    if (failInvoke) {
      running = false;
      throw const LxEngineException('音源请求失败（fake），引擎已退出');
    }
  }

  @override
  Future<String> getMusicUrl({
    required String source,
    required Map<String, dynamic> musicInfo,
    required String quality,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    _simulateInvoke();
    return 'https://example.com/$source/$quality';
  }

  @override
  Future<LxLyricResult> getLyric({
    required String source,
    required Map<String, dynamic> musicInfo,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    _simulateInvoke();
    return const LxLyricResult(lyric: '[00:00.00]fake');
  }

  @override
  Future<String> getPic({
    required String source,
    required Map<String, dynamic> musicInfo,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    _simulateInvoke();
    return 'https://example.com/pic.jpg';
  }

  @override
  Future<dynamic> search({
    required String source,
    required String action,
    required String keyword,
    int page = 1,
    int limit = 20,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    _simulateInvoke();
    return const [];
  }

  @override
  Future<void> dispose() async {
    running = false;
  }

  @override
  Future<void> close() async {
    running = false;
    if (!_logs.isClosed) await _logs.close();
    if (!_alerts.isClosed) await _alerts.close();
  }
}

/// 本地 HTTP 服务器：注册 path 处理器并统计请求次数（验证下载复用）。
class _TestScriptServer {
  late final HttpServer _server;
  final Map<String, Future<void> Function(HttpRequest)> _routes = {};
  final Map<String, int> _hits = {};

  String url(String path) => 'http://127.0.0.1:${_server.port}$path';

  int hits(String path) => _hits[path] ?? 0;

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen((request) {
      _hits[request.uri.path] = hits(request.uri.path) + 1;
      final handler = _routes[request.uri.path];
      if (handler == null) {
        request.response.statusCode = HttpStatus.notFound;
        unawaited(request.response.close().catchError((_) {}));
        return;
      }
      unawaited(handler(request).catchError((_) {}));
    });
  }

  void text(
    String path,
    String body, {
    String contentType = 'application/javascript',
    int status = 200,
  }) {
    _routes[path] = (request) async {
      request.response.statusCode = status;
      request.response.headers.contentType = ContentType.parse(contentType);
      // 脚本含中文元信息：直接写 UTF-8 字节，避免 latin1 编码报错。
      request.response.add(utf8.encode(body));
      await request.response.close();
    };
  }

  Future<void> close() => _server.close(force: true);
}

/// 构造带合法元信息的测试脚本（fake 引擎不执行 JS，仅用于解析元信息）。
String _script({String version = '1.0.0', String? updateUrl}) {
  final header = StringBuffer()
    ..writeln('/**')
    ..writeln(' * @name provider 测试音源')
    ..writeln(' * @description v1')
    ..writeln(' * @version $version')
    ..writeln(' * @author tester');
  if (updateUrl != null) header.writeln(' * @updateUrl $updateUrl');
  header.writeln(' */');
  return '$header'
      "globalThis.lx.on('request', () => {});\n"
      "globalThis.lx.send({ source: 'test', action: 'musicUrl' });\n";
}

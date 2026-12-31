import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:molia/domain/models/any_listen.dart';
import 'package:molia/domain/models/failure.dart';
import 'package:molia/domain/models/source.dart' as domain;
import 'package:molia/sources/any_listen/any_listen_source.dart';
import 'package:molia/sources/source_manager.dart';
import 'package:molia/sources/source_track.dart';

import 'support/settings_test_support.dart';

void main() {
  test('validateServerUrl 返回类型化错误（文案交给 UI l10n）', () {
    expect(AnyListenConfig.validateServerUrl('  '), AnyListenUrlError.empty);
    expect(
      AnyListenConfig.validateServerUrl('ftp://example.com'),
      AnyListenUrlError.unsupportedScheme,
    );
    expect(
      AnyListenConfig.validateServerUrl('http:///nohost'),
      AnyListenUrlError.invalidFormat,
    );
    expect(AnyListenConfig.validateServerUrl('http://127.0.0.1:9500/'), isNull);
  });
  TestWidgetsFlutterBinding.ensureInitialized();

  // flutter_test 默认把 HttpClient 的请求全部短路为 HTTP 400（用于防止真实网络）；
  // 本文件的请求只访问 127.0.0.1 的本地 mock HttpServer，因此恢复真实客户端。
  HttpOverrides.global = null;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('SourceManager × any-listen：未配置/未启用时零影响', () {
    test('未配置 / 仅配置未启用：都不可用且不出现在 searchableSources', () async {
      final cases = <({Map<String, Object> prefs, bool configured})>[
        (prefs: {}, configured: false),
        (
          prefs: {
            'any_listen_server_url': 'http://127.0.0.1:9500',
            'any_listen_token': 'tk',
            'any_listen_enabled': false,
          },
          configured: true,
        ),
      ];

      for (final c in cases) {
        SharedPreferences.setMockInitialValues(c.prefs);
        final manager = SourceManager(settings: testSettingsRegistry());
        await manager.init();

        expect(manager.anyListenConfig.isConfigured, c.configured);
        expect(manager.anyListenAvailable, isFalse);
        expect(
          manager.searchableSources.where(
            (o) => o.kind == domain.SourceKind.anyListen,
          ),
          isEmpty,
        );

        manager.dispose();
      }
    });

    test('未配置时路由到 any-listen 的能力方法给出领域失败（不吞不崩）', () async {
      final manager = SourceManager(settings: testSettingsRegistry());
      await manager.init();

      // 跨出 sources 层后是 SourceFailure（未配置 → unsupported），
      // 不暴露 any-listen 内部异常类型。
      await expectLater(
        manager.searchWithMeta(AnyListenSource.sourceKey, 'x'),
        throwsA(
          isA<SourceFailure>().having(
            (e) => e.kind,
            'kind',
            FailureKind.unsupported,
          ),
        ),
      );

      final track = SourceTrack(
        sourceKey: AnyListenSource.sourceKey,
        origin: AnyListenSource.origin,
        title: 'x',
        artist: '',
        album: '',
        raw: const {'id': 'any-1'},
      );
      await expectLater(
        manager.resolveStream(track),
        throwsA(
          isA<SourceFailure>().having(
            (e) => e.kind,
            'kind',
            FailureKind.unsupported,
          ),
        ),
      );

      // 歌词/封面契约允许失败：返回 null，不抛异常
      expect(await manager.fetchLyric(track), isNull);
      expect(await manager.fetchPic(track), isNull);

      manager.dispose();
    });
  });

  group('SourceManager × any-listen：配置与路由', () {
    test(
      'updateAnyListenConfig：持久化、通知、出现在列表末尾；reloadAnyListenConfig 重新加载',
      () async {
        final manager = SourceManager(settings: testSettingsRegistry());
        await manager.init();

        var notified = 0;
        manager.changes.addListener(() => notified++);

        final saved = await manager.updateAnyListenConfig(
          const AnyListenConfig(
            serverUrl: 'http://127.0.0.1:9500/',
            token: 'tk',
            enabled: true,
          ),
        );

        expect(saved, isTrue);
        expect(notified, greaterThan(0));
        expect(manager.anyListenAvailable, isTrue);
        expect(manager.anyListenConfig.serverUrl, 'http://127.0.0.1:9500');

        final options = manager.searchableSources;
        final anyListen = options
            .where((o) => o.kind == domain.SourceKind.anyListen)
            .toList();
        expect(anyListen, hasLength(1));
        expect(anyListen.single.key, AnyListenSource.sourceKey);
        expect(anyListen.single.displayName, AnyListenSource.displayName);
        expect(anyListen.single.capabilities.search, isTrue);
        // 新 key 未出现在持久化顺序表中：自动排在末尾，不打乱既有排序
        expect(options.last.key, AnyListenSource.sourceKey);

        final prefs = await SharedPreferences.getInstance();
        expect(
          prefs.getString('any_listen_server_url'),
          'http://127.0.0.1:9500',
        );
        expect(prefs.getBool('any_listen_enabled'), isTrue);

        // 直接写 prefs（模拟外部改动）后 reload：可见性随之刷新
        SharedPreferences.setMockInitialValues({
          'any_listen_server_url': 'http://127.0.0.1:9500',
          'any_listen_enabled': true,
        });
        await manager.reloadAnyListenConfig();
        expect(manager.anyListenAvailable, isTrue);

        manager.dispose();
      },
    );

    test('通过 SourceManager 路由搜索/取链到本地 mock 服务器', () async {
      // 本地 HttpServer mock（不访问真实网络）
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final requests = <String>[];
      server.listen((request) async {
        try {
          requests.add(request.uri.path);
          if (request.method == 'POST') {
            await utf8.decoder.bind(request).join();
          }
          request.response.headers.contentType = ContentType(
            'application',
            'json',
            charset: 'utf-8',
          );
          switch (request.uri.path) {
            case '/api/music/search':
              request.response.write(
                jsonEncode({
                  'list': [
                    {
                      'id': 'any-9',
                      'name': '测试曲目',
                      'singer': '测试歌手',
                      'interval': '03:00',
                      'meta': {'albumName': '测试专辑', 'source': 'tx'},
                    },
                  ],
                  'total': 1,
                  'limit': 30,
                  'page': 1,
                }),
              );
            case '/api/music/url':
              request.response.write(
                jsonEncode({'url': 'http://127.0.0.1:1/stream.mp3'}),
              );
            default:
              request.response
                ..statusCode = 404
                ..write('{}');
          }
          await request.response.close();
        } catch (_) {
          // 测试收尾时忽略写入异常
        }
      });

      final manager = SourceManager(settings: testSettingsRegistry());
      await manager.init();

      await manager.updateAnyListenConfig(
        AnyListenConfig(
          serverUrl: 'http://127.0.0.1:${server.port}',
          enabled: true,
        ),
      );

      final result = await manager.searchWithMeta(
        AnyListenSource.sourceKey,
        '测试',
      );
      expect(result.tracks, hasLength(1));
      expect(result.tracks.single.title, '测试曲目');
      expect(result.tracks.single.raw['id'], 'any-9');

      final stream = await manager.resolveStream(result.tracks.single);
      expect(stream.uri.toString(), 'http://127.0.0.1:1/stream.mp3');
      expect(requests, containsAll(['/api/music/search', '/api/music/url']));

      manager.dispose();
      await server.close(force: true);
    });

    test('取链返回非法 URL：归一为 SourceFailure，不裸抛 FormatException', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        try {
          request.response.headers.contentType = ContentType(
            'application',
            'json',
            charset: 'utf-8',
          );
          if (request.uri.path == '/api/music/url') {
            request.response.write(jsonEncode({'url': 'http://[invalid'}));
          } else if (request.uri.path == '/api/music/search') {
            request.response.write(
              jsonEncode({
                'list': [
                  {'id': 'bad-url', 'name': '曲', 'singer': '手'},
                ],
                'total': 1,
              }),
            );
          } else {
            request.response
              ..statusCode = 404
              ..write('{}');
          }
          await request.response.close();
        } catch (_) {
          // 测试收尾时忽略写入异常
        }
      });

      final manager = SourceManager(settings: testSettingsRegistry());
      await manager.init();
      await manager.updateAnyListenConfig(
        AnyListenConfig(
          serverUrl: 'http://127.0.0.1:${server.port}',
          enabled: true,
        ),
      );
      final result = await manager.searchWithMeta(
        AnyListenSource.sourceKey,
        'x',
      );
      await expectLater(
        manager.resolveStream(result.tracks.single),
        throwsA(isA<SourceFailure>()),
      );
      manager.dispose();
      await server.close(force: true);
    });

    test('鉴权失败：401 跨层后仍是 unauthorized（不退化为 unknown）', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        try {
          request.response
            ..statusCode = 401
            ..write('{}');
          await request.response.close();
        } catch (_) {
          // 测试收尾时忽略写入异常
        }
      });

      final manager = SourceManager(settings: testSettingsRegistry());
      await manager.init();
      await manager.updateAnyListenConfig(
        AnyListenConfig(
          serverUrl: 'http://127.0.0.1:${server.port}',
          enabled: true,
        ),
      );

      await expectLater(
        manager.searchWithMeta(AnyListenSource.sourceKey, 'x'),
        throwsA(
          isA<SourceFailure>()
              .having((e) => e.kind, 'kind', FailureKind.unauthorized)
              .having((e) => e.retryable, 'retryable', isFalse),
        ),
      );

      manager.dispose();
      await server.close(force: true);
    });
  });
}

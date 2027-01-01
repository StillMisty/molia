import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart' show RequestOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:molia/domain/models/failure.dart';
import 'package:molia/sources/builtin/artist_source.dart';
import 'package:molia/sources/builtin/bili_api.dart';
import 'package:molia/sources/builtin/builtin_cover_urls.dart';
import 'package:molia/sources/builtin/builtin_search.dart';
import 'package:molia/sources/builtin/channel/channels.dart';
import 'package:molia/sources/builtin/kg_search.dart';
import 'package:molia/sources/builtin/kw_search.dart';
import 'package:molia/sources/builtin/lyric_search.dart';
import 'package:molia/sources/builtin/mg_search.dart';
import 'package:molia/sources/builtin/qs_search.dart';
import 'package:molia/sources/builtin/tx_search.dart';
import 'package:molia/sources/builtin/wy_music_detail.dart';
import 'package:molia/sources/builtin/wy_search.dart';
import 'package:molia/sources/raw_track.dart';
import 'package:molia/sources/source_track.dart';

import 'support/bili_session_mock.dart';
import 'support/mock_dio.dart';
import 'support/transport_test_support.dart';

/// 使用真实平台响应的快照（test/fixtures/*.json）验证解析移植的正确性。
dynamic _fixture(String name) =>
    jsonDecode(File('test/fixtures/$name.json').readAsStringSync());

String _fixtureText(String path) =>
    File('test/fixtures/$path').readAsStringSync();

void _assertCommon(SourceTrack track, String sourceKey) {
  expect(track.sourceKey, sourceKey);
  expect(track.title.trim(), isNotEmpty);
  expect(track.raw['source'], sourceKey);
  expect(track.raw['_types'], isA<Map>());
  for (final quality in track.qualities) {
    expect(kLxQualityOrder, contains(quality.type));
  }
  final picked = track.pickQuality('flac');
  expect(picked, isNotEmpty);

  // 歌手引用（项目内部字段 `_artists`）：内置平台搜索注入名字 + 平台歌手 id
  // （歌手页入口据此闭环，见 raw_track.dart 约定）。
  final artists = artistsFromRaw(track.raw);
  expect(artists, isNotEmpty, reason: '内置平台搜索应注入 _artists');
  expect(artists.first.name, isNotEmpty);
  expect(artists.first.id, isNotNull, reason: '歌手 id 与曲目 payload 同体系');
}

void main() {
  group('builtin search fixtures', () {
    test('kw: 酷我搜索响应解析', () {
      final tracks = KwSearch.parseItems(_fixture('kw'));
      expect(tracks, isNotEmpty);
      _assertCommon(tracks.first, 'kw');
      expect(tracks.first.raw['songmid'], isA<String>());
      expect((tracks.first.raw['songmid'] as String).isNotEmpty, isTrue);
      expect(tracks.first.qualities, isNotEmpty);
      expect(
        tracks.first.coverUrl,
        'https://img1.kuwo.cn/star/albumcover/500/s3s94/93/211513640.jpg',
        reason: 'web_albumpic_short 需规整成 500 尺寸封面',
      );
    });

    test('kg: 酷狗搜索响应解析', () {
      final json = _fixture('kg') as Map;
      final tracks = KgSearch.parseItems(json['data']['lists'] as List);
      expect(tracks, isNotEmpty);
      _assertCommon(tracks.first, 'kg');
      expect((tracks.first.raw['hash'] as String).isNotEmpty, isTrue);
      expect(
        tracks.first.coverUrl,
        'http://imge.kugou.com/stdmusic/480/20230920/20230920142503632013.jpg',
        reason: '搜索响应自带 Image，{size} 需替换为 480',
      );
      // 酷狗不同音质携带不同 hash
      final flac = tracks.first.qualities.where((q) => q.type == 'flac');
      if (flac.isNotEmpty) {
        expect(flac.first.hash, isNotNull);
      }
    });

    test('tx: QQ 音乐搜索响应解析', () {
      final json = _fixture('tx') as Map;
      final data = json['music.search.SearchCgiService']['data'];
      final tracks = TxSearch.parseItems(data);
      expect(tracks, isNotEmpty);
      _assertCommon(tracks.first, 'tx');
      expect((tracks.first.raw['songmid'] as String).isNotEmpty, isTrue);
      expect((tracks.first.raw['strMediaMid'] as String).isNotEmpty, isTrue);
      expect(tracks.first.coverUrl, isNotNull);
    });

    test('wy: 网易云搜索响应解析（ids → 详情补全规范 raw）', () {
      final body = _fixture('wy') as Map;
      final detail = _fixture('wy_detail') as Map;
      expect(WySearch.idsOf(body), hasLength(2));
      expect(WySearch.totalOf(body), greaterThan(0));
      final tracks = WyMusicDetail.filterList(
        songs: (detail['songs'] as List?) ?? const [],
        privileges: (detail['privileges'] as List?) ?? const [],
      );
      final page = WySearch.buildPage(
        body: body,
        tracks: tracks,
        page: 1,
        limit: 2,
      );
      expect(page.tracks, isNotEmpty);
      expect(page.total, WySearch.totalOf(body));
      expect(page.hasMore, isTrue);
      _assertCommon(page.tracks.first, 'wy');
      expect(page.tracks.first.raw['songmid'], isNotNull);
      expect(page.tracks.first.artist, isNotEmpty);
      expect(page.tracks.first.coverUrl, isNotNull);
    });

    test('qs: 汽水音乐搜索响应解析（结果组 / 音质档位 / 64 位 id）', () {
      final json = _fixture('qs') as Map;
      final group = QsSearch.tracksGroupOf(json)!;
      final tracks = QsSearch.parseItems(group);
      expect(tracks, isNotEmpty);
      _assertCommon(tracks.first, 'qs');
      expect((tracks.first.raw['track_id'] as String).isNotEmpty, isTrue);
      expect(tracks.first.raw['id'], tracks.first.raw['track_id']);
      expect(tracks.first.raw['albumId'], isNotNull);
      expect(tracks.first.duration, isNotNull);
      expect(tracks.first.qualities, isNotEmpty);
      expect(tracks.first.coverUrl, contains('douyinpic.com'));
      expect(group['has_more'], isTrue, reason: '平台固定每页 20 条');
    });

    test('mg: 咪咕搜索响应解析', () {
      final json = _fixture('mg') as Map;
      final tracks = MgSearch.parseItems(
        (json['songResultData']['resultList'] as List),
      );
      expect(tracks, isNotEmpty);
      _assertCommon(tracks.first, 'mg');
      expect((tracks.first.raw['copyrightId'] as String).isNotEmpty, isTrue);
      expect((tracks.first.raw['songmid'] as String).isNotEmpty, isTrue);
    });
  });

  group('内置渠道检索矩阵', () {
    const songKeys = ['wy', 'tx', 'kg', 'kw', 'mg', 'qs', 'bili'];

    test('单曲搜索七渠道：夹具端到端解析、当前页参数与分页', () async {
      for (final key in songKeys) {
        BiliApi.reset();
        final requests = <RequestOptions>[];
        final transport = testTransport(
          dio: mockDio((request) async {
            if (key == 'bili') {
              final session = biliSessionResponse(request);
              if (session != null) return session;
            }
            requests.add(request);
            if (key == 'wy' && request.uri.path.contains('song/detail')) {
              return textResponse(_fixtureText('wy_detail.json'));
            }
            if (key == 'qs') {
              return textResponse(
                jsonEncode({
                  'err_no': 0,
                  'data': jsonDecode(_fixtureText('qs.json')),
                }),
              );
            }
            return textResponse(
              _fixtureText(key == 'bili' ? 'bili_search.json' : '$key.json'),
            );
          }),
        );

        final page1 = await BuiltinSearch.searchWithMeta(
          transport,
          key,
          '周杰伦',
          page: 1,
          limit: 2,
        );
        expect(page1.failure, isNull, reason: key);
        expect(page1.tracks, isNotEmpty, reason: key);
        expect(page1.hasMore, isTrue, reason: key);
        expect(page1.tracks.first.raw['source'], key, reason: key);

        requests.clear();
        final page2 = await BuiltinSearch.searchWithMeta(
          transport,
          key,
          '周杰伦',
          page: 2,
          limit: 2,
        );
        expect(page2.failure, isNull, reason: key);
        expect(page2.tracks, isNotEmpty, reason: key);
        if (key == 'wy') expect(requests, hasLength(2), reason: '搜索 + 详情两次请求');
        final request = key == 'wy' ? requests.first : requests.single;
        switch (key) {
          case 'kw':
            expect(request.uri.queryParameters['pn'], '1');
            expect(request.uri.queryParameters['rn'], '2');
          case 'kg':
            expect(request.uri.queryParameters['page'], '2');
            expect(request.uri.queryParameters['pagesize'], '2');
          case 'tx':
            expect(request.uri.host, 'u.y.qq.com');
            expect(request.uri.queryParameters['sign'], isNotEmpty);
            final body =
                jsonDecode(requestBodyText(request)) as Map<String, dynamic>;
            final param =
                ((body['music.search.SearchCgiService'] as Map)['param']
                    as Map);
            expect(param['page_num'], 2);
            expect(param['num_per_page'], 2);
            expect(param['search_type'], 0);
          case 'wy':
            expect(request.uri.path, '/api/search/get/web');
            expect(request.uri.queryParameters['s'], '周杰伦');
            expect(request.uri.queryParameters['type'], '1');
            expect(request.uri.queryParameters['offset'], '2');
            expect(request.uri.queryParameters['limit'], '2');
            expect(requests.last.uri.path, contains('song/detail'));
          case 'mg':
            expect(request.uri.queryParameters['pageNo'], '2');
            expect(request.uri.queryParameters['pageSize'], '2');
            expect(request.headers['sign'], isNotEmpty);
          case 'qs':
            expect(request.uri.host, 'open.douyin.com');
            expect(request.uri.path, '/api/luna/v1/platform/search/');
            expect(request.method, 'POST');
            final body =
                jsonDecode(requestBodyText(request)) as Map<String, dynamic>;
            expect(body['q'], '周杰伦');
            expect(body['cursor'], '20');
            expect(body['search_type'], 'track');
            expect(body['search_id'], isNotEmpty);
            expect(request.uri.queryParameters['app_name'], 'luna_music_car');
          case 'bili':
            expect(request.uri.path, '/x/web-interface/wbi/search/type');
            expect(request.uri.queryParameters['search_type'], 'video');
            expect(request.uri.queryParameters['page'], '2');
        }
      }
    });

    test('歌手搜索全渠道：支持矩阵与夹具端到端解析', () async {
      expect([
        for (final key in songKeys)
          if (BuiltinArtists.isSupported(key)) key,
      ], songKeys);
      final biliUsers = jsonEncode({
        'code': 0,
        'data': {
          'result': [
            {
              'mid': '123',
              'uname': 'UP 主',
              'upic': '//i1.hdslb.com/a.jpg',
              'videos': 10,
            },
          ],
          'numResults': 1,
        },
      });
      for (final key in songKeys) {
        BiliApi.reset();
        final requests = <RequestOptions>[];
        final transport = testTransport(
          dio: mockDio((request) async {
            if (key == 'bili') {
              final session = biliSessionResponse(request);
              if (session != null) return session;
            }
            requests.add(request);
            if (key == 'bili') return textResponse(biliUsers);
            if (key == 'qs') {
              return textResponse(
                jsonEncode({
                  'err_no': 0,
                  'data': jsonDecode(_fixtureText('artists/qs_search.json')),
                }),
              );
            }
            return textResponse(_fixtureText('artists/${key}_search.json'));
          }),
        );

        final page = await BuiltinArtists.search(
          transport,
          key,
          '周杰伦',
          page: 2,
          limit: 3,
        );
        expect(page.items, isNotEmpty, reason: key);
        final request = requests.last;
        switch (key) {
          case 'kw':
            expect(request.uri.queryParameters['ft'], 'artist');
            expect(request.uri.queryParameters['pn'], '1');
          case 'kg':
            expect(request.uri.path, '/api/v3/search/singer');
            expect(request.uri.queryParameters['page'], '2');
          case 'tx':
            final body =
                jsonDecode(requestBodyText(request)) as Map<String, dynamic>;
            final param =
                ((body['music.search.SearchCgiService'] as Map)['param']
                    as Map);
            expect(param['page_num'], 2);
            expect(param['search_type'], 1);
          case 'wy':
            expect(request.uri.path, '/api/search/get/web');
            expect(request.uri.queryParameters['type'], '100');
            expect(request.uri.queryParameters['offset'], '3');
          case 'mg':
            expect(request.uri.queryParameters['pageNo'], '2');
            expect(
              Uri.decodeComponent(
                request.uri.queryParameters['searchSwitch'] ?? '',
              ),
              contains('"singer":1'),
            );
          case 'qs':
            expect(request.uri.host, 'open.douyin.com');
            expect(request.uri.path, '/api/luna/v1/platform/search/');
            final body =
                jsonDecode(requestBodyText(request)) as Map<String, dynamic>;
            expect(body['search_type'], 'artist');
            expect(body['cursor'], '20');
            expect(body['search_id'], isNotEmpty);
          case 'bili':
            expect(request.uri.path, '/x/web-interface/wbi/search/type');
            expect(request.uri.queryParameters['search_type'], 'bili_user');
            expect(request.uri.queryParameters['page'], '2');
        }
      }
    });

    test('歌词搜索仅五平台支持；qs/bili 不可声明且调用归一为 unsupported', () async {
      const lyricKeys = ['tx', 'wy', 'kg', 'kw', 'mg'];
      expect([
        for (final channel in SongChannels.all)
          if (channel.lyricSearch != null) channel.key,
      ], lyricKeys);
      for (final key in const ['qs', 'bili']) {
        expect(BuiltinLyricSearch.isSupported(key), isFalse, reason: key);
        await expectLater(
          BuiltinLyricSearch.searchWithMeta(testTransport(), key, '雨下整夜'),
          throwsA(
            isA<SourceFailure>().having(
              (failure) => failure.kind,
              'kind',
              FailureKind.unsupported,
            ),
          ),
          reason: key,
        );
      }

      const lyricFixtures = {
        'kw': 'lyric_search/kw.txt',
        'kg': 'lyric_search/kg.json',
        'tx': 'lyric_search/tx.json',
        'mg': 'lyric_search/mg.json',
      };
      for (final entry in lyricFixtures.entries) {
        final key = entry.key;
        final requests = <RequestOptions>[];
        final transport = testTransport(
          dio: mockDio((request) async {
            requests.add(request);
            return textResponse(_fixtureText(entry.value));
          }),
        );
        final page = await BuiltinLyricSearch.searchWithMeta(
          transport,
          key,
          '雨下整夜',
          page: 2,
          limit: 3,
        );
        expect(page.hits, isNotEmpty, reason: key);
        final request = requests.single;
        switch (key) {
          case 'kw':
            expect(request.uri.queryParameters['stype'], 'lyric');
            expect(request.uri.queryParameters['pn'], '1');
            expect(request.uri.queryParameters['rn'], '3');
          case 'kg':
            expect(request.uri.path, '/lyric_search');
            expect(request.uri.queryParameters['page'], '2');
            expect(request.uri.queryParameters['pagesize'], '3');
          case 'tx':
            final body =
                jsonDecode(requestBodyText(request)) as Map<String, dynamic>;
            final param =
                ((body['music.search.SearchCgiService'] as Map)['param']
                    as Map);
            expect(param['page_num'], 2);
            expect(param['search_type'], 7);
          case 'mg':
            expect(request.uri.queryParameters['pageNo'], '2');
            expect(
              Uri.decodeComponent(
                request.uri.queryParameters['searchSwitch'] ?? '',
              ),
              contains('"lyricSong":1'),
            );
        }
      }

      var wyDetailRequests = 0;
      final wyRequests = <RequestOptions>[];
      final wyTransport = testTransport(
        dio: mockDio((request) async {
          wyRequests.add(request);
          if (request.uri.path.contains('song/detail')) {
            wyDetailRequests++;
            return textResponse(
              _fixtureText('lyric_search/wy_song_detail.json'),
            );
          }
          return textResponse(_fixtureText('lyric_search/wy_search.json'));
        }),
      );
      final wyPage = await BuiltinLyricSearch.searchWithMeta(
        wyTransport,
        'wy',
        '雨下整夜',
        page: 2,
        limit: 3,
      );
      expect(wyPage.hits, isNotEmpty);
      expect(wyDetailRequests, 1);
      final wySearchRequest = wyRequests.first;
      expect(wySearchRequest.uri.path, '/api/search/get/web');
      expect(wySearchRequest.uri.queryParameters['type'], '1006');
      expect(wySearchRequest.uri.queryParameters['offset'], '3');
    });

    test('失败归一化：业务拒绝 / 非法结构 / 传输失败都返回 failed 不抛出', () async {
      final responses = <String, String Function()>{
        'wy': () => '{"code":400,"message":"fail"}',
        'tx': () => '{"code":-1}',
        'kg': () => '{"error_code":20001}',
        'kw': () => '[]',
        'mg': () => '{"code":"500"}',
        'qs': () => '',
        'bili': () => '{"code":-404,"message":"no"}',
      };
      for (final entry in responses.entries) {
        BiliApi.reset();
        final key = entry.key;
        final transport = testTransport(
          dio: mockDio((request) async {
            if (key == 'bili') {
              final session = biliSessionResponse(request);
              if (session != null) return session;
            }
            return textResponse(entry.value());
          }),
        );
        final result = await BuiltinSearch.searchWithMeta(
          transport,
          key,
          '周杰伦',
          page: 1,
          limit: 2,
        );
        expect(result.failure, isNotNull, reason: key);
        expect(result.tracks, isEmpty, reason: key);
      }
    });
  });

  group('builtin cover url', () {
    test('kg：搜索 / 榜单 / 歌单字段都取得到，{size} 替换为 480', () {
      expect(
        kgCoverUrlOf({'Image': 'http://imge.kugou.com/stdmusic/{size}/a.jpg'}),
        'http://imge.kugou.com/stdmusic/480/a.jpg',
      );
      expect(
        kgCoverUrlOf({
          'album_sizable_cover': 'http://imge.kugou.com/stdmusic/{size}/b.jpg',
        }),
        'http://imge.kugou.com/stdmusic/480/b.jpg',
      );
      expect(
        kgCoverUrlOf({
          'trans_param': {
            'union_cover': 'http://imge.kugou.com/stdmusic/{size}/c.jpg',
          },
        }),
        'http://imge.kugou.com/stdmusic/480/c.jpg',
      );
      expect(kgCoverUrlOf({'Image': ''}), isNull);
      expect(kgCoverUrlOf(null), isNull);
    });

    test('kw：相对路径 / 完整 URL 统一到 500 尺寸', () {
      expect(
        kwCoverUrlOf({'web_albumpic_short': '120/s3s94/93/211513640.jpg'}),
        'https://img1.kuwo.cn/star/albumcover/500/s3s94/93/211513640.jpg',
      );
      expect(
        kwCoverUrlOf({
          'albumpic': 'http://img2.kuwo.cn/star/albumcover/120/s4s17/56/1.jpg',
        }),
        'http://img2.kuwo.cn/star/albumcover/500/s4s17/56/1.jpg',
      );
      expect(
        kwCoverUrlOf({'web_albumpic_short': '3/8/2716789752.jpg'}),
        'https://img1.kuwo.cn/star/albumcover/500/3/8/2716789752.jpg',
        reason: '首段不是尺寸档时不能误删',
      );
      expect(
        kwCoverUrlOf({'pic300': '//img3.kuwo.cn/star/albumcover/300/a/b.jpg'}),
        'https://img3.kuwo.cn/star/albumcover/500/a/b.jpg',
      );
      expect(kwCoverUrlOf({'web_albumpic_short': ''}), isNull);
      expect(kwCoverUrlOf(null), isNull);
    });
  });
}

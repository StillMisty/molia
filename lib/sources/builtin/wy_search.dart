import '../../domain/models/failure.dart';
import '../source_search_result.dart';
import '../source_track.dart';
import 'builtin_search.dart';
import 'builtin_transport.dart';
import 'wy_music_detail.dart';

/// 网易音乐搜索（`api/search/get/web?type=1`，免签名）。
///
/// 搜索响应只返回搜索样式字段（`artists` / `album` / `duration`）且不带
/// 音质，因此与歌手歌曲 / 歌词搜索同一流程：取 song id → [WyMusicDetail.getList]
/// （`weapi/v3/song/detail`）补成规范 raw；`result.songCount` 用于分页。
///
/// eapi `/api/search/song/list/page` 对匿名请求实测返回 `code=400`
/// （「搜索结果空，请稍后重试」），因此单曲搜索走上面的免签名接口。
class WySearch {
  WySearch._();

  static const int _limit = 30;
  static const int _searchTypeSong = 1;

  static Future<List<SourceTrack>> search(
    BuiltinTransport http,
    String keyword, {
    int page = 1,
    int limit = _limit,
  }) async {
    final result = await searchWithMeta(
      http,
      keyword,
      page: page,
      limit: limit,
    );
    return result.tracks;
  }

  /// 分页搜索：响应 `result.songCount` 用于计算 hasMore。
  static Future<SourceSearchResult> searchWithMeta(
    BuiltinTransport http,
    String keyword, {
    int page = 1,
    int limit = _limit,
  }) async {
    try {
      final body = await lxHttpGet(
        http,
        'https://music.163.com/api/search/get/web'
        '?s=${Uri.encodeComponent(keyword)}'
        '&type=$_searchTypeSong&offset=${(page - 1) * limit}&limit=$limit',
        headers: const {'Referer': 'https://music.163.com/'},
        retries: BuiltinTransport.defaultRetries,
        retryIf: _isInvalidResponse,
      );
      final ids = idsOf(body);
      final tracks = ids.isEmpty
          ? const <SourceTrack>[]
          : await WyMusicDetail.getList(http, ids);
      return buildPage(body: body, tracks: tracks, page: page, limit: limit);
    } catch (error) {
      return SourceSearchResult.failed(SourceFailure.from(error));
    }
  }

  /// 业务拒绝 / 结构不符判定（同时用于响应级重试）。
  static bool _isInvalidResponse(dynamic body) {
    if (body is! Map || body['code'] != 200) return true;
    final result = body['result'];
    if (result is! Map) return true;
    final songs = result['songs'];
    return songs != null && songs is! List;
  }

  /// 搜索响应里的曲目 id（用于二次补全规范 raw）；结构不符抛失败。
  static List<Object> idsOf(dynamic body) {
    final songs = _songsOf(body);
    final ids = <Object>[];
    for (final raw in songs) {
      if (raw is! Map) continue;
      final id = raw['id'];
      if (id != null) ids.add(id);
    }
    return ids;
  }

  /// 搜索响应 + 已补全的曲目 → 结果页（供单测复用；`search` 只负责发请求）。
  static SourceSearchResult buildPage({
    required dynamic body,
    required List<SourceTrack> tracks,
    required int page,
    required int limit,
  }) {
    return SourceSearchResult.fromPage(
      tracks: tracks,
      page: page,
      limit: limit,
      total: totalOf(body),
    );
  }

  /// 从响应 `result.songCount` 提取结果总数（供搜索与单元测试复用）。
  static int? totalOf(dynamic body) {
    final result = _resultOf(body);
    return parseSourceCount(result?['songCount']);
  }

  static Map? _resultOf(dynamic body) {
    if (body is! Map) return null;
    final result = body['result'];
    return result is Map ? result : body;
  }

  /// 搜索结果列表（结构不符抛失败；`songs` 缺失按平台返回空处理）。
  static List<dynamic> _songsOf(dynamic body) {
    if (_isInvalidResponse(body)) {
      throw builtinPlatformFailure('wy', '搜索响应非法');
    }
    final result = (body as Map)['result'] as Map;
    final songs = result['songs'];
    return songs is List ? songs : const [];
  }
}

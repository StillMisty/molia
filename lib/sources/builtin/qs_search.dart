/// 汽水音乐单曲搜索（`POST /api/luna/v1/platform/search/`，车机匿名通道）。
///
/// 旧 PC 接口 `/luna/search/track` 与 `/luna/pc/search/track` 匿名请求实测
/// 返回 `200` + 空 body；车机开放平台搜索接口无需签名 / 登录，按
/// `search_type=track` 返回结果组。
///
/// 平台每页固定 20 条且分页走 `cursor`（偏移量）；因此分页按平台自己的步长走，
/// `limit` 只作为「本页最多这么多条」的上限。
///
/// 空响应由 [QsApi] 重试；正常空结果（`extra.empty_search`）按「平台返回空」
/// 处理，与失败分开。
library;

import '../../domain/models/failure.dart';
import '../source_search_result.dart';
import '../source_track.dart';
import 'builtin_search.dart';
import 'builtin_transport.dart';
import 'qs_api.dart';
import 'qs_track.dart';

class QsSearch {
  QsSearch._();

  /// 平台固定页长：`next_cursor` 以 20 递增，请求参数改不了。
  static const int pageSize = 20;

  static Future<SourceSearchResult> searchWithMeta(
    BuiltinTransport http,
    String keyword, {
    int page = 1,
    int limit = pageSize,
  }) async {
    try {
      final response = await QsApi.carSearch(
        http,
        type: 'track',
        keyword: keyword,
        cursor: '${(page < 1 ? 0 : page - 1) * pageSize}',
        tries: QsApi.searchTries,
      );
      final group = tracksGroupOf(response);
      if (group == null) {
        final extra = response['extra'];
        if (extra is Map && extra['empty_search'] == 1) {
          return SourceSearchResult.empty;
        }
        if (response['result_groups'] is List) {
          return SourceSearchResult.empty;
        }
        throw builtinPlatformFailure('qs', '搜索响应非法');
      }
      final tracks = parseItems(group);
      final hasMore = group['has_more'] is bool
          ? group['has_more'] as bool
          : tracks.length >= pageSize;
      return SourceSearchResult.fromPage(
        tracks: tracks,
        page: page,
        limit: pageSize,
        isEnd: !hasMore,
      );
    } catch (error) {
      return SourceSearchResult.failed(SourceFailure.from(error));
    }
  }

  /// 响应里 id 为 `tracks`（或首个带 track 实体的）结果组；没有则 null。
  static Map<String, dynamic>? tracksGroupOf(dynamic response) {
    if (response is! Map) return null;
    final groups = response['result_groups'];
    if (groups is! List) return null;
    Map<String, dynamic>? fallback;
    for (final group in groups) {
      if (group is! Map) continue;
      final map = Map<String, dynamic>.from(group);
      if (map['id'] == 'tracks') return map;
      fallback ??= map;
    }
    return fallback;
  }

  /// 结果组 → 曲目列表（跳过结构不符的条目）。
  static List<SourceTrack> parseItems(Map<String, dynamic> group) {
    final items = group['data'];
    if (items is! List) return const [];
    return [for (final item in items) ?_parseItem(item)];
  }

  static SourceTrack? _parseItem(Object? item) {
    final track = _trackOf(item);
    if (track == null) return null;
    final normalized = track['base_info'] is Map
        ? _normalizeCarTrack(track)
        : track;
    return normalized == null ? null : QsTrack.parse(normalized);
  }

  /// 车机搜索的 track 实体（`base_info` / `related_info` / `player_info`）→
  /// 与 PC 曲目实体同构的字段集，再交给 [QsTrack.parse] 统一归一化。
  ///
  /// 64 位 id 全程按字符串搬运，不经数值转换。
  static Map<String, dynamic>? _normalizeCarTrack(Map<String, dynamic> track) {
    final base = track['base_info'];
    if (base is! Map) return null;
    final id = base['id']?.toString() ?? '';
    final name = base['name']?.toString() ?? '';
    if (id.isEmpty || name.isEmpty) return null;

    final related = track['related_info'];
    final albumLink = related is Map ? related['album_link'] : null;
    final display = track['display_info'];
    final album = <String, dynamic>{
      if (albumLink is Map) 'id': albumLink['id']?.toString(),
      if (albumLink is Map) 'name': albumLink['name']?.toString(),
      if (display is Map && display['cover_url'] != null)
        'url_cover': display['cover_url'],
    };
    final artists = <Map<String, dynamic>>[];
    final links = related is Map ? related['artist_links'] : null;
    if (links is List) {
      for (final link in links) {
        if (link is! Map) continue;
        final artistId = link['id']?.toString() ?? '';
        final artistName =
            link['simple_display_name']?.toString() ??
            link['name']?.toString() ??
            '';
        if (artistName.isEmpty) continue;
        artists.add({
          if (artistId.isNotEmpty) 'id': artistId,
          'name': artistName,
          if (link['url_avatar'] != null) 'url_avatar': link['url_avatar'],
        });
      }
    }

    final player = track['player_info'];
    final full = player is Map ? player['full'] : null;
    final fullDuration = full is Map ? full['duration'] : null;
    final duration =
        base['duration_ms'] ??
        (fullDuration is Map ? fullDuration['duration_ms'] : null);
    final normalized = <String, dynamic>{
      'id': id,
      'name': name,
      'duration': duration,
      'album': album,
      'artists': artists,
      if (full is Map && full['bit_rates'] is List)
        'bit_rates': full['bit_rates'],
      if (full is Map && full['vid'] != null) 'vid': full['vid'],
      if (base['song_maker_team'] != null)
        'song_maker_team': base['song_maker_team'],
      if (base['item_type'] != null) 'media_type': base['item_type'],
    };
    final preview = player is Map ? player['preview'] : null;
    if (preview is Map) {
      final previewDuration = preview['duration'];
      if (preview['bit_rates'] is List) {
        normalized['preview'] = {
          if (preview['vid'] != null) 'vid': preview['vid'],
          if (previewDuration is Map && previewDuration['duration_ms'] != null)
            'duration': previewDuration['duration_ms'],
          if (previewDuration is Map && previewDuration['start_ms'] != null)
            'start': previewDuration['start_ms'],
          'bit_rates': preview['bit_rates'],
        };
      }
      if (preview['vid'] != null) {
        normalized['audition_info'] = {
          'vid': preview['vid'],
          if (previewDuration is Map && previewDuration['start_ms'] != null)
            'start_time_ms': previewDuration['start_ms'],
          if (previewDuration is Map && previewDuration['duration_ms'] != null)
            'duration_ms': previewDuration['duration_ms'],
        };
      }
    }
    return normalized;
  }

  /// 结果条目的 track 实体：搜索是 `entity.track`，媒体流是
  /// `entity.track_wrapper.track`，两种都接受。
  static Map<String, dynamic>? _trackOf(Object? item) {
    if (item is! Map) return null;
    final entity = item['entity'];
    if (entity is! Map) return null;
    final direct = entity['track'];
    if (direct is Map) return Map<String, dynamic>.from(direct);
    final wrapper = entity['track_wrapper'];
    if (wrapper is Map) {
      final track = wrapper['track'];
      if (track is Map) return Map<String, dynamic>.from(track);
    }
    return null;
  }

  /// 媒体流条目（歌单详情 / 歌单歌单流）里的 track 实体。
  static Map<String, dynamic>? trackOfItem(Object? item) => _trackOf(item);
}

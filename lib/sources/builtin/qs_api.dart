/// 汽水音乐（`qs`）匿名接口的共享传输与解析约定。
///
/// 端点分四类：
/// - **车机开放平台搜索**（`open.douyin.com/api/luna/v1/platform/search/`）：
///   单曲 / 歌手搜索匿名可用（无签名 / 无登录），带一组公开的车机客户端参数；
/// - **PC 接口**（`api.qishui.com/luna/search/*`、`/luna/pc/comments`、
///   `/luna/playlist/detail`）：`LunaPC` UA + 一组固定的设备参数；
/// - **App 接口**（`/luna/discover/mix`）：`Luna` UA + JSON body；
/// - **分享页 SSR**（`www.qishui.com/share/{track,album,artist,playlist}`）：
///   HTML 里的 `_ROUTER_DATA` 是一次性完整快照，专辑 / 歌手 / 歌单详情只走这里。
///
/// 平台会概率性地返回 `200` + 空 body（旧 PC 搜索接口匿名请求尤其明显），
/// 这不是「没有结果」，因此所有请求都经 [QsApi] 的空响应重试；正常的空结果由
/// 调用方按业务解读。
library;

import 'dart:convert';
import 'dart:math' as math;

import 'builtin_search.dart';
import 'builtin_transport.dart';

abstract final class QsApi {
  static const String pcHost = 'https://api.qishui.com';
  static const String shareHost = 'https://www.qishui.com';

  /// PC 客户端的 UA：搜索 / 评论 / 歌单接口按这个客户端校验参数组合。
  static const String pcUserAgent = 'LunaPC/3.0.0(290101097)';

  /// 分享页只需要一个普通浏览器 UA。
  static const String webUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/132.0.0.0 Safari/537.36';

  /// App 接口（发现页）的 UA。
  static const String appUserAgent = 'Luna/19.1.0 Android';

  /// 车机开放平台搜索接口（匿名可用的单曲 / 歌手搜索通道）。
  static const String carHost = 'https://open.douyin.com';
  static const String carSearchPath = '/api/luna/v1/platform/search/';
  static const String carUserAgent = 'com.luna.music.car/1.1.33';

  static const int defaultTries = 3;

  /// 搜索接口的空响应更频繁，多给两次机会。
  static const int searchTries = 5;

  static final math.Random _random = math.Random.secure();

  /// 设备参数只生成一次：每请求换设备号会被平台当成新设备。
  static final String _deviceId = _randomDigits(16);
  static final String _installId = _randomDigits(16);

  static Map<String, String> _pcHeaders() => const {
    'User-Agent': pcUserAgent,
    'Content-Type': 'application/json; charset=utf-8',
  };

  static Map<String, String> _appHeaders() => const {
    'User-Agent': appUserAgent,
    'Content-Type': 'application/json; charset=utf-8',
  };

  /// PC 接口的固定参数（缺一个都会被判 `ERR_INVALID_PARAM`）。
  static Map<String, Object?> get _pcParams => {
    'aid': '386088',
    'app_name': 'luna_pc',
    'region': 'cn',
    'geo_region': 'cn',
    'os_region': 'cn',
    'sim_region': '',
    'device_id': _deviceId,
    'cdid': '',
    'iid': _installId,
    'version_name': '3.0.0',
    'version_code': '30000000',
    'channel': 'official',
    'build_mode': 'master',
    'network_carrier': '',
    'ac': 'wifi',
    'tz_name': 'Asia/Shanghai',
    'resolution': '',
    'device_platform': 'windows',
    'device_type': 'Windows',
    'os_version': 'Windows 11',
    'fp': _deviceId,
  };

  /// GET + JSON。空 body（平台概率性丢弃）与传输异常都按次数重试。
  static Future<dynamic> getJson(
    BuiltinTransport http,
    String path, {
    Map<String, Object?> query = const {},
    int tries = defaultTries,
  }) {
    final uri = Uri.parse('$pcHost$path').replace(
      queryParameters: {
        for (final entry in {..._pcParams, ...query}.entries)
          entry.key: '${entry.value}',
      },
    );
    return _withEmptyRetry(
      http: http,
      tries: tries,
      send: () => lxHttpGet(http, uri.toString(), headers: _pcHeaders()),
    );
  }

  /// POST + JSON body（发现页接口）。
  static Future<dynamic> postJson(
    BuiltinTransport http,
    String path,
    Object body, {
    int tries = defaultTries,
  }) {
    return _withEmptyRetry(
      http: http,
      tries: tries,
      send: () =>
          lxHttpPost(http, '$pcHost$path', headers: _appHeaders(), body: body),
    );
  }

  /// 车机开放平台搜索（`/api/luna/v1/platform/search/`），返回 `data` 节点。
  ///
  /// [type] 为平台分类（`track` / `artist`）；[cursor] 为平台游标偏移（首页 `0`）。
  /// 公开读无需 `access-token` 与签名头，只带固定车机客户端 query 参数与
  /// `_timestamp` / `_nonce`；空 body 仍按 [tries] 重试。
  static Future<Map<String, dynamic>> carSearch(
    BuiltinTransport http, {
    required String type,
    required String keyword,
    required String cursor,
    int tries = defaultTries,
  }) async {
    final query = <String, String>{
      'aid': '765213',
      'app_id': '765213',
      'app_name': 'luna_music_car',
      'version_code': '101035',
      'version_name': '1.1.35',
      'channel': 'byd',
      'sdk_aid': '753999',
      'caller_name': 'luna_open_sdk',
      'luna_sdk_version_code': '101033',
      'sdk_version_name': '1.1.33',
      'sdk_channel': 'byd',
      'device_platform': 'android',
      '_timestamp': '${DateTime.now().millisecondsSinceEpoch ~/ 1000}',
      '_nonce': '${_random.nextInt(65536)}',
    };
    final uri = Uri.parse('$carHost$carSearchPath')
        .replace(queryParameters: query);
    final body = <String, Object?>{
      'common_params': {'user_id': ''},
      'q': keyword,
      'search_type': type,
      'cursor': cursor,
      'search_method': 'input',
      'search_id': _uuidV4(),
      'from_search_id': '',
      'search_scene': 'main',
      'scene_name': 'search',
    };
    final response = await _withEmptyRetry(
      http: http,
      tries: tries,
      send: () => lxHttpPost(
        http,
        uri.toString(),
        headers: const {
          'User-Agent': carUserAgent,
          'Content-Type': 'application/json; charset=utf-8',
          'x-luna-teen-mode': '0',
          'x-luna-is-background-req': '0',
          'x-luna-background-type': '0',
        },
        body: body,
      ),
    );
    final data = carDataOf(response);
    if (data == null) throw builtinPlatformFailure('qs', '搜索响应非法');
    return data;
  }

  /// 车机响应信封（`err_no == 0`）里的 `data` 节点；非法返回 null。
  static Map<String, dynamic>? carDataOf(dynamic response) {
    if (response is! Map || response['err_no'] != 0) return null;
    final data = response['data'];
    return data is Map ? Map<String, dynamic>.from(data) : null;
  }

  /// 分享页 SSR：抓 HTML 并取出 `_ROUTER_DATA.loaderData`。
  ///
  /// 页面结构变化 / 缺 marker 时抛 [BuiltinHttpException]，与传输失败同一条
  /// 重试路径（分享页偶发返回不完整快照）。
  static Future<Map<String, dynamic>> shareLoaderData(
    BuiltinTransport http,
    String path,
    Map<String, String> query, {
    int tries = defaultTries,
  }) {
    final uri = Uri.https('www.qishui.com', path, query);
    return _withEmptyRetry<Map<String, dynamic>>(
      http: http,
      tries: tries,
      send: () async {
        final html = await lxHttpGetText(
          http,
          uri.toString(),
          headers: const {'User-Agent': webUserAgent},
        );
        // 解析与 marker 校验放在单次 attempt 内：不完整快照 / 缺 marker
        // 与传输失败走同一条重试预算，tries 才真正生效。
        final loader = _loaderDataOf(html);
        if (loader == null) {
          throw BuiltinHttpException('qs: 分享页缺少 _ROUTER_DATA（$path）');
        }
        return loader;
      },
    );
  }

  static Future<T> _withEmptyRetry<T>({
    required BuiltinTransport http,
    required int tries,
    required Future<T> Function() send,
  }) async {
    final maxTries = tries < 1 ? 1 : tries;
    Object? lastError;
    for (var attempt = 0; attempt < maxTries; attempt++) {
      if (attempt > 0) {
        await (http.retryDelay ?? BuiltinTransport.retryBackoff)(attempt);
      }
      try {
        return await send();
      } on BuiltinHttpException catch (error) {
        lastError = error;
      }
    }
    throw lastError ?? BuiltinHttpException('qs: 请求失败');
  }

  /// 从分享页 HTML 取 `loaderData`（`_ROUTER_DATA = {...}` 的 JSON 对象）。
  static Map<String, dynamic>? _loaderDataOf(String html) {
    const marker = '_ROUTER_DATA = ';
    final index = html.indexOf(marker);
    if (index < 0) return null;
    final start = html.indexOf('{', index + marker.length);
    if (start < 0) return null;
    final text = _balancedJsonAt(html, start);
    if (text == null) return null;
    try {
      final decoded = jsonDecode(text);
      if (decoded is! Map) return null;
      final loader = decoded['loaderData'];
      return loader is Map ? Map<String, dynamic>.from(loader) : null;
    } on FormatException {
      return null;
    }
  }

  /// 从 [start] 的 `{` 起按字符串 / 转义规则找到配对的 `}`。
  static String? _balancedJsonAt(String text, int start) {
    var depth = 0;
    var inString = false;
    var escaped = false;
    for (var index = start; index < text.length; index++) {
      final char = text.codeUnitAt(index);
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (char == 0x5C) {
          escaped = true;
        } else if (char == 0x22) {
          inString = false;
        }
        continue;
      }
      if (char == 0x22) {
        inString = true;
      } else if (char == 0x7B) {
        depth++;
      } else if (char == 0x7D) {
        depth--;
        if (depth == 0) return text.substring(start, index + 1);
      }
    }
    return null;
  }

  static String _randomDigits(int length) {
    final buffer = StringBuffer();
    for (var index = 0; index < length; index++) {
      buffer.write(_random.nextInt(10));
    }
    return buffer.toString();
  }

  static String _uuidV4() {
    final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = [
      for (final byte in bytes) byte.toRadixString(16).padLeft(2, '0'),
    ].join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-'
        '${hex.substring(20)}';
  }
}

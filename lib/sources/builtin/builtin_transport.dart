import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show compute;

import '../../data/cache/request_cache.dart';
import '../../data/http/app_dio.dart';
import '../../domain/models/failure.dart';

/// 内置平台请求失败：传输异常重试耗尽 / 空响应 / 非法 JSON。
class BuiltinHttpException implements Exception {
  BuiltinHttpException(this.message, {this.attempts = 1});

  final String message;
  final int attempts;

  @override
  String toString() => 'BuiltinHttpException($message, attempts=$attempts)';
}

/// 内置平台 HTTP 传输：客户端注入、统一请求头/超时、响应级重试与解码。
///
/// 内置平台（六个音乐平台 + B 站）搜索 / 发现 / 评论 / 取链适配器共用同一条
/// 传输路径。实例由组合根构造一次并注入 `SourceManager`；测试直接构造
/// `BuiltinTransport(dio: ...)` 并随适配器参数传入，不读写进程级静态变量。
class BuiltinTransport {
  BuiltinTransport({Dio? dio, RequestCache? cache, this.retryDelay})
    : _dio = dio ?? createAppDio(),
      _cache = cache ?? RequestCache(ttl: defaultCacheTtl);

  final Dio _dio;

  /// 内置请求结果的统一缓存（single-flight + LRU + TTL）：发现适配器共用
  /// 此实例；测试注入新 transport 即得到干净缓存。
  final RequestCache _cache;

  /// 重试退避（可注入；测试传 no-op 避免真实等待）。参数是第几次重试
  /// （从 1 开始）。默认指数退避 + 抖动。
  final Future<void> Function(int attempt)? retryDelay;

  /// 默认重试退避：`base × 2^(n-1)` 封顶 [_retryBackoffMax]，叠加 ±30% 抖动。
  ///
  /// 退避而非紧挨着连发：平台限流（403/429）时立刻重发只会把限流打成更长
  /// 的封禁，且弱网下同时挂多个在途请求。
  static const Duration retryBackoffBase = Duration(milliseconds: 300);
  static const Duration _retryBackoffMax = Duration(seconds: 4);
  static final math.Random _backoffJitter = math.Random();

  static Future<void> retryBackoff(int attempt) {
    final exponential =
        retryBackoffBase.inMilliseconds * (1 << (attempt - 1).clamp(0, 5));
    final capped = math.min(exponential, _retryBackoffMax.inMilliseconds);
    final jitter = 0.7 + 0.6 * _backoffJitter.nextDouble();
    return Future<void>.delayed(
      Duration(milliseconds: (capped * jitter).round()),
    );
  }

  Future<void> _delayBefore(int attempt) =>
      (retryDelay ?? retryBackoff)(attempt);

  /// 统一结果缓存 TTL（发现/热搜等，5 分钟）。
  static const Duration defaultCacheTtl = Duration(minutes: 5);

  /// 缓存入口：key 由调用方按 `{platform}:{type}:{params}` 约定拼装，
  /// [create] 内完成请求与解析（失败不缓存，语义同 [RequestCache]）。
  Future<T> cached<T>(String key, Future<T> Function() create) =>
      _cache.getOrCreate(key, create);

  /// 释放已完成的响应缓存（托盘隐藏 / 系统低内存）。
  ///
  /// 只清结果缓存，不动 `Dio` / 平台注册表；在途请求仍会把结果返回给原
  /// 等待方，但不会再写回缓存（[RequestCache] 的 identity 校验），因此
  /// 重复调用安全。下一次发现 / 搜索按需重新取数。
  void clearCache() => _cache.clear();

  /// 缓存 + 重试的合并入口（发现适配器的唯一取数方式）。
  ///
  /// 尝试循环本身在 [runBuiltinAttempts]（唯一实现）；这里只负责把成功结果
  /// 包进 single-flight 缓存：失败/异常时 [RequestCache] 会移除条目，下一次
  /// 调用重新尝试（失败不缓存）。
  Future<T> cachedRetry<T>(
    String key, {
    required int maxTries,
    String message = 'try max num',
    required Future<T?> Function(int tryNum) attempt,
  }) {
    return cached(
      key,
      () => runBuiltinAttempts(
        maxTries: maxTries,
        message: message,
        attempt: attempt,
        delay: _delayBefore,
      ),
    );
  }

  static const Duration defaultTimeout = Duration(seconds: 15);

  /// 统一重试预算（含首次尝试）：平台搜索等 HTTP 取数共用同一策略；
  /// 发现端点的业务级重试预算见 [BuiltinRetryBudget]。
  static const int defaultRetries = 3;

  static const Map<String, String> defaultHeaders = {
    'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; WOW64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/69.0.3497.100 Safari/537.36',
  };

  /// GET + JSON 解码。
  ///
  /// [retryIf] 为响应级重试判定（「响应有效但为空页/业务码异常」的平台语义）；
  /// 重试耗尽后返回最后一次结果，交由调用方处理。
  Future<dynamic> getJson(
    String url, {
    Map<String, String>? headers,
    Duration timeout = defaultTimeout,
    int retries = 1,
    bool Function(dynamic json)? retryIf,
  }) {
    return _attempt(
      (_) => _dio.getUri(
        Uri.parse(url),
        options: Options(headers: _merge(headers)),
      ),
      decode: _decodeJson,
      timeout: timeout,
      retries: retries,
      retryIf: retryIf,
    );
  }

  /// GET + 文本（HTML 页面等非 JSON 响应）。
  Future<String> getText(
    String url, {
    Map<String, String>? headers,
    Duration timeout = defaultTimeout,
    int retries = 1,
  }) {
    return _attempt(
      (_) => _dio.getUri(
        Uri.parse(url),
        options: Options(headers: _merge(headers)),
      ),
      decode: bodyText,
      timeout: timeout,
      retries: retries,
    );
  }

  /// GET + 原始响应（需要读 `Set-Cookie` 等响应头时使用）。
  ///
  /// 不自动解码 body：调用方按需 `bodyText` / `bodyBytes`。`followRedirects`
  /// 为 false 时用于手动跟跳并逐跳采集 `Set-Cookie`（B 站扫码登录的
  /// crossDomain ticket 就属于这种场景）。
  Future<Response<dynamic>> getResponse(
    String url, {
    Map<String, String>? headers,
    Duration timeout = defaultTimeout,
    int retries = 1,
    bool followRedirects = true,
  }) {
    return _attempt(
      (_) => _dio.getUri(
        Uri.parse(url),
        options: Options(
          headers: _merge(headers),
          followRedirects: followRedirects,
          validateStatus: (_) => true,
          responseType: ResponseType.bytes,
        ),
      ),
      decode: (response) => response,
      timeout: timeout,
      retries: retries,
    );
  }

  /// 跟随短链跳转并返回最终地址（只读状态码 / Location，不解析 body）。
  ///
  /// 供 b23.tv 这类短链使用：Dio 的 `realUri` 在测试 adapter 下不一定更新，
  /// 因此这里显式按 3xx Location 跟跳，最多 [maxHops] 跳；失败返回 null。
  Future<Uri?> resolveRedirect(
    Uri uri, {
    Map<String, String>? headers,
    int maxHops = 5,
  }) async {
    var current = uri;
    for (var hop = 0; hop < maxHops; hop++) {
      try {
        final response = await _dio
            .getUri<dynamic>(
              current,
              options: Options(
                headers: _merge(headers),
                followRedirects: false,
                validateStatus: (_) => true,
                responseType: ResponseType.bytes,
              ),
            )
            .timeout(defaultTimeout);
        final status = response.statusCode ?? 0;
        final location = response.headers.value('location');
        if (status >= 300 &&
            status < 400 &&
            location != null &&
            location.isNotEmpty) {
          current = current.resolve(location);
          continue;
        }
        return response.realUri;
      } catch (_) {
        return null;
      }
    }
    return current;
  }

  /// GET + 原始字节（酷我 lrcx 等二进制歌词响应）。
  Future<Uint8List> getBytes(
    String url, {
    Map<String, String>? headers,
    Duration timeout = defaultTimeout,
    int retries = 1,
  }) {
    return _attempt(
      (_) => _dio.getUri(
        Uri.parse(url),
        options: Options(headers: _merge(headers)),
      ),
      decode: bodyBytes,
      timeout: timeout,
      retries: retries,
    );
  }

  /// POST + JSON 解码（[form] 为表单编码，否则 JSON body）。
  Future<dynamic> postJson(
    String url, {
    Map<String, String>? headers,
    Object? body,
    bool form = false,
    Duration timeout = defaultTimeout,
    int retries = 1,
    bool Function(dynamic json)? retryIf,
  }) {
    // Content-Type 走 headers 而不是 dio 的 `Options.contentType`：
    // 两者同时设置会触发 RequestOptions 的断言，且 headers 版本能保留
    // 调用点现有的 `putIfAbsent` 覆盖语义。
    final requestHeaders = _merge(headers);
    Object? encodedBody;
    if (form) {
      requestHeaders.putIfAbsent(
        'Content-Type',
        () => 'application/x-www-form-urlencoded',
      );
      if (body is Map) {
        encodedBody = body.entries
            .map(
              (entry) =>
                  '${Uri.encodeQueryComponent(entry.key.toString())}=${Uri.encodeQueryComponent(entry.value.toString())}',
            )
            .join('&');
      } else {
        encodedBody = body?.toString();
      }
    } else {
      requestHeaders.putIfAbsent('Content-Type', () => 'application/json');
      encodedBody = body is String ? body : jsonEncode(body);
    }
    return _attempt(
      (_) => _dio.postUri(
        Uri.parse(url),
        data: encodedBody,
        options: Options(headers: requestHeaders),
      ),
      decode: _decodeJson,
      timeout: timeout,
      retries: retries,
      retryIf: retryIf,
    );
  }

  Map<String, String> _merge(Map<String, String>? headers) => {
    ...defaultHeaders,
    ...?headers,
  };

  /// 统一尝试循环：传输异常与 [retryIf] 响应都可重试；
  /// 空 body / 非法 JSON 属响应语义错误，不重试直接抛出。
  Future<T> _attempt<T>(
    Future<Response<dynamic>> Function(int attempt) send, {
    required FutureOr<T> Function(Response<dynamic> response) decode,
    required Duration timeout,
    required int retries,
    bool Function(T decoded)? retryIf,
  }) async {
    final maxAttempts = retries < 1 ? 1 : retries;
    Object? lastError;
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      if (attempt > 0) await _delayBefore(attempt);
      try {
        final response = await send(attempt).timeout(timeout);
        final decoded = await decode(response);
        if (retryIf != null && attempt < maxAttempts - 1 && retryIf(decoded)) {
          continue;
        }
        return decoded;
      } on BuiltinHttpException {
        rethrow;
      } catch (e) {
        lastError = e;
      }
    }
    throw BuiltinHttpException('$lastError', attempts: maxAttempts);
  }

  /// 大响应（万首级歌单等）转独立的 isolate 解码，避免数十 MB JSON 把
  /// UI isolate 卡住（平台接口一次返回整单，解码本身是同步 CPU 工作）。
  static const int decodeIsolateThreshold = 256 * 1024;

  Future<dynamic> _decodeJson(Response<dynamic> response) async {
    final text = bodyText(response);
    if (text.trim().isEmpty) {
      throw BuiltinHttpException('HTTP ${response.statusCode}: empty body');
    }
    try {
      if (text.length >= decodeIsolateThreshold) {
        return await compute(jsonDecode, text);
      }
      return jsonDecode(text);
    } catch (_) {
      throw BuiltinHttpException(
        'HTTP ${response.statusCode}: invalid JSON body',
      );
    }
  }
}

/// 发现 / 端点重试预算（含首次尝试）。
///
/// 数字集中在这里：平台文件按语义引用，避免同一策略在各适配器里漂移成
/// 3/4/6。预算是首屏失败率的一部分，调整前先看对应条目的来由。
abstract final class BuiltinRetryBudget {
  /// 发现端点默认预算：直接引用传输层的 [BuiltinTransport.defaultRetries]
  /// （首次 + 2 次重试），同一数字只声明一处；搜索与发现保持同一重试策略。
  static const int discover = BuiltinTransport.defaultRetries;

  /// 缓存整份结果的端点（榜单封面 / 标签 / 歌单搜索 / 歌单详情）及其内层
  /// 子请求：迁移前就是 `cached(...)` + `retries: 1` 单次尝试，失败交给
  /// 页面刷新或占位图。重试预算归外层端点；内层不再叠加，避免一次失败
  /// 被放大成多次并发请求（平台限流 / 首屏失败率）。
  static const int singleAttempt = 1;

  /// 榜单端点：榜单是发现页首屏，kw/kg/mg 沿用既有 4 次；
  /// 比默认多一次，不要按默认 3 收紧。
  static const int leaderboard = 4;

  /// 网易云榜单：详情 + 批量歌曲详情两段都可能抖动，沿用 LX 的 6 次；
  /// 收紧会改变首屏失败率。
  static const int wyLeaderboard = 6;
}

/// 是否是可重试的网络 / 超时异常（参与内置端点重试预算）。
///
/// 只按真实类型 / 枚举判断；编程错误（StateError / TypeError /
/// UnsupportedError / FormatException 等）绝不在此列，应立刻上抛。
bool isRetryableBuiltinError(Object error) {
  if (error is BuiltinHttpException || error is TimeoutException) return true;
  if (error is DioException) {
    return switch (error.type) {
      DioExceptionType.connectionError ||
      DioExceptionType.connectionTimeout ||
      DioExceptionType.sendTimeout ||
      DioExceptionType.receiveTimeout ||
      DioExceptionType.transformTimeout => true,
      DioExceptionType.badResponse => _isRetryableStatus(
        error.response?.statusCode,
      ),
      DioExceptionType.badCertificate || DioExceptionType.cancel => false,
      DioExceptionType.unknown =>
        error.error is SocketException ||
            error.error is HttpException ||
            error.error is HandshakeException ||
            error.error is TlsException ||
            error.error is TimeoutException,
    };
  }
  if (error is SourceFailure) {
    return switch (error.kind) {
      FailureKind.network ||
      FailureKind.timeout ||
      FailureKind.rateLimited ||
      FailureKind.engineRestarting => true,
      _ => false,
    };
  }
  return error is SocketException ||
      error is HttpException ||
      error is HandshakeException ||
      error is TlsException;
}

bool _isRetryableStatus(int? statusCode) =>
    statusCode == 429 || (statusCode != null && statusCode >= 500);

/// 内置端点的共享尝试循环（唯一实现）。
///
/// - [attempt] 返回 `null` 表示本次尝试失败，未达 [maxTries] 时继续；
/// - 可重试网络 / 超时异常（[isRetryableBuiltinError]）同样消耗一次尝试并
///   在预算内重试，用尽后抛 [BuiltinHttpException] / 保留网络
///   [SourceFailure]（边界归一为 network / retryable）；
/// - 其它异常（编程错误）直接向上传播，不重试也不吞；
/// - 全是 `null` 尝试用尽后抛 [StateError]（[message] 是调用方与上游约定的
///   信号）；只有重试过程中真的遇到过网络异常，才以网络失败收尾；
/// - 重试之间走 [delay]（调用方显式传入）→ [BuiltinTransport.retryBackoff]，
///   与传输层同一条指数退避 + 抖动策略。
///
/// 需要缓存时用 [BuiltinTransport.cachedRetry]；这里只负责尝试，不碰缓存。
Future<T> runBuiltinAttempts<T>({
  required int maxTries,
  String message = 'try max num',
  required Future<T?> Function(int tryNum) attempt,
  Future<void> Function(int attempt)? delay,
}) async {
  Object? lastRetryableError;
  for (var tryNum = 0; tryNum < maxTries; tryNum++) {
    if (tryNum > 0) {
      final wait = delay ?? BuiltinTransport.retryBackoff;
      await wait(tryNum);
    }
    try {
      final result = await attempt(tryNum);
      if (result != null) return result;
    } catch (error) {
      if (!isRetryableBuiltinError(error)) rethrow;
      lastRetryableError = error;
    }
  }
  final error = lastRetryableError;
  if (error != null) {
    if (error is BuiltinHttpException) {
      throw BuiltinHttpException(error.message, attempts: maxTries);
    }
    if (error is SourceFailure) throw error;
    throw BuiltinHttpException('$error', attempts: maxTries);
  }
  throw StateError(message);
}

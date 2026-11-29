/// 更新清单客户端：超时 / 网络失败映射成可读文案，非 200 行为不变。
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molia/data/http/app_dio.dart';
import 'package:molia/data/update/update_manifest_client.dart';
import 'package:molia/domain/models/app_release.dart';

void main() {
  UpdateManifestClient clientWith(
    Future<ResponseBody> Function(RequestOptions options) handler, {
    Duration timeout = const Duration(seconds: 20),
  }) => UpdateManifestClient(
    dio: createAppDio(adapter: _FakeAdapter(handler)),
    manifestUrlOverride: () => 'https://example.com/latest.json',
    timeout: timeout,
  );

  test('整次请求超时：映射为 network，不让 TimeoutException 逃逸', () async {
    final client = clientWith(
      (_) => Completer<ResponseBody>().future,
      timeout: const Duration(milliseconds: 30),
    );

    final failure = await _captureFailure(client.fetch(UpdateChannel.stable));
    expect(failure.kind, UpdateFailureKind.network);
    expect(failure.message, contains('超时'));
  });

  test('dio 分段超时：文案含类型、HTTP 状态与底层原因，不出现 null', () async {
    final client = clientWith(
      (options) async => throw DioException(
        requestOptions: options,
        type: DioExceptionType.receiveTimeout,
        response: Response<dynamic>(requestOptions: options, statusCode: 502),
        error: const SocketException('Connection reset by peer'),
      ),
    );

    final failure = await _captureFailure(client.fetch(UpdateChannel.stable));
    expect(failure.kind, UpdateFailureKind.network);
    expect(failure.message, contains('receiveTimeout'));
    expect(failure.message, contains('HTTP 502'));
    expect(failure.message, contains('Connection reset by peer'));
    expect(failure.message, isNot(contains('null')));
  });

  test('非 200：仍是 network + HTTP 状态码，不解析响应体', () async {
    final client = clientWith(
      (_) async => ResponseBody.fromString('missing', 404),
    );

    final failure = await _captureFailure(client.fetch(UpdateChannel.stable));
    expect(failure.kind, UpdateFailureKind.network);
    expect(failure.message, contains('HTTP 404'));
  });
}

Future<UpdateFailureException> _captureFailure(Future<Object?> future) async {
  try {
    await future;
  } on UpdateFailureException catch (error) {
    return error;
  }
  fail('应当抛出 UpdateFailureException');
}

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this._handler);

  final Future<ResponseBody> Function(RequestOptions options) _handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => _handler(options);

  @override
  void close({bool force = false}) {}
}

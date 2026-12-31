/// 内置端点「共享尝试循环 + 缓存包装」的契约。
///
/// [runBuiltinAttempts] 负责：成功即返回、null 重试、可重试网络异常消耗预算、
/// 编程错误直接上抛、用尽抛 [StateError]、退避钩子；
/// [BuiltinTransport.cachedRetry] 在其上叠加 single-flight 缓存（只有成功结果
/// 进缓存）。
library;

import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molia/domain/models/failure.dart';
import 'package:molia/sources/builtin/builtin_transport.dart';

import 'support/mock_dio.dart';
import 'support/transport_test_support.dart';

void main() {
  BuiltinTransport transport() => testTransport(
    dio: mockDio((_) async {
      return textResponse('{}', statusCode: 200);
    }),
  );

  group('共享尝试循环', () {
    test('成功即返回，不重试', () async {
      var calls = 0;
      final result = await runBuiltinAttempts<int>(
        maxTries: 3,
        attempt: (_) async {
          calls++;
          return 7;
        },
      );
      expect(result, 7);
      expect(calls, 1);
    });

    test('null 触发重试，直到成功', () async {
      var calls = 0;
      final result = await runBuiltinAttempts<int>(
        maxTries: 3,
        attempt: (tryNum) async {
          calls++;
          return tryNum == 1 ? 42 : null;
        },
      );
      expect(result, 42);
      expect(calls, 2);
    });

    test('用尽次数抛 StateError（message 可定制）', () async {
      await expectLater(
        runBuiltinAttempts<int>(maxTries: 3, attempt: (_) async => null),
        throwsA(
          isA<StateError>().having((e) => e.message, 'message', 'try max num'),
        ),
      );
      await expectLater(
        runBuiltinAttempts<int>(
          maxTries: 2,
          message: 'link try max num',
          attempt: (_) async => null,
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'link try max num',
          ),
        ),
      );
    });

    test('编程错误直接向上抛（不吞错、不重试）', () async {
      var calls = 0;
      await expectLater(
        runBuiltinAttempts<int>(
          maxTries: 3,
          attempt: (_) async {
            calls++;
            throw UnsupportedError('nope');
          },
        ),
        throwsA(isA<UnsupportedError>()),
      );
      expect(calls, 1);
    });

    test('可重试网络异常消耗预算，耗尽后抛 BuiltinHttpException', () async {
      var calls = 0;
      await expectLater(
        runBuiltinAttempts<int>(
          maxTries: 3,
          attempt: (_) async {
            calls++;
            throw BuiltinHttpException('network down');
          },
        ),
        throwsA(
          isA<BuiltinHttpException>().having((e) => e.attempts, 'attempts', 3),
        ),
      );
      expect(calls, 3);
    });

    test('网络异常后下一次成功即返回', () async {
      var calls = 0;
      final result = await runBuiltinAttempts<int>(
        maxTries: 3,
        attempt: (_) async {
          calls++;
          if (calls == 1) throw BuiltinHttpException('network down');
          return 7;
        },
      );
      expect(result, 7);
      expect(calls, 2);
    });

    test('StateError 等编程错误不进入重试', () async {
      var calls = 0;
      await expectLater(
        runBuiltinAttempts<int>(
          maxTries: 3,
          attempt: (_) async {
            calls++;
            throw StateError('bug');
          },
        ),
        throwsStateError,
      );
      expect(calls, 1);
    });

    test('显式 delay 参与重试，参数从 1 递增', () async {
      final delays = <int>[];
      var calls = 0;
      final result = await runBuiltinAttempts<int>(
        maxTries: 3,
        delay: (attempt) async => delays.add(attempt),
        attempt: (_) async => ++calls == 3 ? 7 : null,
      );
      expect(result, 7);
      expect(calls, 3);
      expect(delays, [1, 2]);
    });
  });

  group('isRetryableBuiltinError', () {
    test('真实 IO / 超时类型可重试，编程错误不可重试', () {
      expect(isRetryableBuiltinError(const SocketException('x')), isTrue);
      expect(isRetryableBuiltinError(const HttpException('x')), isTrue);
      expect(isRetryableBuiltinError(const TlsException('x')), isTrue);
      expect(isRetryableBuiltinError(const HandshakeException('x')), isTrue);
      expect(isRetryableBuiltinError(TimeoutException('x')), isTrue);
      expect(isRetryableBuiltinError(BuiltinHttpException('x')), isTrue);
      expect(isRetryableBuiltinError(StateError('x')), isFalse);
      expect(isRetryableBuiltinError(const FormatException('x')), isFalse);
      expect(isRetryableBuiltinError(UnsupportedError('x')), isFalse);
    });

    test('DioException 按 type 精确判定', () {
      DioException dioError(
        DioExceptionType type, {
        int? status,
        Object? inner,
      }) {
        final request = RequestOptions(path: '/x');
        return DioException(
          requestOptions: request,
          type: type,
          error: inner,
          response: status == null
              ? null
              : Response<dynamic>(requestOptions: request, statusCode: status),
        );
      }

      for (final type in const [
        DioExceptionType.connectionError,
        DioExceptionType.connectionTimeout,
        DioExceptionType.sendTimeout,
        DioExceptionType.receiveTimeout,
        DioExceptionType.transformTimeout,
      ]) {
        expect(
          isRetryableBuiltinError(dioError(type)),
          isTrue,
          reason: '$type',
        );
      }
      expect(
        isRetryableBuiltinError(
          dioError(DioExceptionType.badResponse, status: 503),
        ),
        isTrue,
      );
      expect(
        isRetryableBuiltinError(
          dioError(DioExceptionType.badResponse, status: 429),
        ),
        isTrue,
      );
      expect(
        isRetryableBuiltinError(
          dioError(DioExceptionType.badResponse, status: 404),
        ),
        isFalse,
      );
      expect(
        isRetryableBuiltinError(dioError(DioExceptionType.cancel)),
        isFalse,
      );
      expect(
        isRetryableBuiltinError(dioError(DioExceptionType.badCertificate)),
        isFalse,
      );
      expect(
        isRetryableBuiltinError(
          dioError(DioExceptionType.unknown, inner: const SocketException('x')),
        ),
        isTrue,
      );
      expect(
        isRetryableBuiltinError(
          dioError(DioExceptionType.unknown, inner: StateError('bug')),
        ),
        isFalse,
      );
    });

    test('SourceFailure 按 FailureKind 枚举判定', () {
      SourceFailure failure(FailureKind kind) =>
          SourceFailure(kind: kind, message: 'x');
      for (final kind in const [
        FailureKind.network,
        FailureKind.timeout,
        FailureKind.rateLimited,
        FailureKind.engineRestarting,
      ]) {
        expect(isRetryableBuiltinError(failure(kind)), isTrue, reason: '$kind');
      }
      for (final kind in const [
        FailureKind.unknown,
        FailureKind.notFound,
        FailureKind.unsupported,
        FailureKind.unauthorized,
        FailureKind.scriptError,
        FailureKind.cancelled,
        FailureKind.playback,
      ]) {
        expect(
          isRetryableBuiltinError(failure(kind)),
          isFalse,
          reason: '$kind',
        );
      }
    });
  });

  group('cachedRetry', () {
    test('用尽次数抛 StateError（message 由包装层原样转发）', () async {
      await expectLater(
        transport().cachedRetry<int>(
          'k',
          maxTries: 3,
          attempt: (_) async => null,
        ),
        throwsA(
          isA<StateError>().having((e) => e.message, 'message', 'try max num'),
        ),
      );
      await expectLater(
        transport().cachedRetry<int>(
          'k2',
          maxTries: 2,
          message: 'link try max num',
          attempt: (_) async => null,
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'link try max num',
          ),
        ),
      );
    });

    test('命中缓存后不再执行 attempt（同一 transport 实例）', () async {
      var calls = 0;
      final instance = transport();
      Future<int> fetch() => instance.cachedRetry<int>(
        'same-key',
        maxTries: 2,
        attempt: (_) async {
          calls++;
          return 1;
        },
      );
      expect(await fetch(), 1);
      expect(await fetch(), 1);
      expect(calls, 1);
    });

    test('失败（重试耗尽）不缓存：下一次调用重新尝试', () async {
      var calls = 0;
      final instance = transport();
      Future<int> fetch() => instance.cachedRetry<int>(
        'fail-key',
        maxTries: 2,
        attempt: (_) async {
          calls++;
          return null;
        },
      );
      await expectLater(fetch(), throwsA(isA<StateError>()));
      await expectLater(fetch(), throwsA(isA<StateError>()));
      expect(calls, 4, reason: '失败不缓存：两次调用各重试 2 次');
    });

    test('实例注入的 retryDelay 参与重试', () async {
      final delays = <int>[];
      final instance = testTransport(
        dio: mockDio((_) async => textResponse('{}', statusCode: 200)),
        retryDelay: (attempt) async => delays.add(attempt),
      );
      var calls = 0;
      final result = await instance.cachedRetry<int>(
        'delay-key',
        maxTries: 3,
        attempt: (_) async => ++calls == 2 ? 1 : null,
      );
      expect(result, 1);
      expect(calls, 2);
      expect(delays, [1]);
    });
  });
}

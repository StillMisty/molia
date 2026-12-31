/// SAF 的 Pigeon bridge（issue #85）。
///
/// [PigeonSafBridge] 把生成的 Pigeon transport 映射成 data 层的 [SafBridge]；
/// 平台层不 import data，本文件是唯一的端口映射点。
library;

import 'dart:async';
import 'dart:typed_data';

import '../../platform/pigeon/saf_adapter.dart';
import 'saf_bridge.dart';

/// 把 Pigeon 消息映射成 [SafBridge] 端口。
class PigeonSafBridge implements SafBridge {
  PigeonSafBridge(this._transport);

  final SafPigeonTransport _transport;

  /// 每页条目数（本地 provider 一次目录查询通常远小于它）。
  static const int batchSize = 100;

  @override
  Future<SafDocument?> stat(String uri) async {
    final message = await _guard(() => _transport.stat(uri));
    if (message == null) return null;
    return SafDocument(
      uri: message.uri.isNotEmpty ? message.uri : uri,
      displayName: message.displayName.trim(),
      isDirectory: message.isDirectory,
      sizeBytes: message.sizeBytes,
      mtimeMs: message.mtimeMs,
    );
  }

  @override
  Stream<SafTreeEvent> listTree(
    String uri, {
    required int maxDepth,
    bool Function()? isCancelled,
  }) async* {
    final token = await _guard(() => _transport.listTreeBegin(uri, maxDepth));
    if (token == null) {
      throw const SafBridgeException(
        SafFailureKind.unsupported,
        'listTreeBegin returned no token',
      );
    }
    try {
      while (isCancelled?.call() != true) {
        final batch = await _guard(
          () => _transport.listTreeNext(token, batchSize),
        );
        if (batch == null) break;
        for (final item in batch.entries) {
          final skip = item.skip;
          if (skip != null && skip.isNotEmpty) {
            yield SafTreeSkipped(skip, item.relativePath);
            continue;
          }
          yield SafTreeEntry(
            uri: item.uri,
            displayName: item.name,
            relativePath: item.relativePath,
            isDirectory: item.isDirectory,
            sizeBytes: item.sizeBytes,
            mtimeMs: item.mtimeMs,
          );
        }
        if (batch.done) break;
      }
    } finally {
      await _close(token);
    }
  }

  @override
  Future<Uint8List?> readHead(String uri, int length) async {
    if (length <= 0) return Uint8List(0);
    return _guard(() => _transport.readHead(uri, length));
  }

  @override
  Future<Uint8List?> readRange(String uri, int start, int length) async {
    if (start < 0 || length < 0) return null;
    return _guard(() => _transport.readRange(uri, start, length));
  }

  /// 关闭失败只影响 native 会话回收，扫描结果已经拿到；不能覆盖原始错误。
  Future<void> _close(String token) async {
    try {
      await _transport.listTreeClose(token);
    } catch (_) {}
  }

  /// 原生业务错误 / 连接层失败统一映射为 [SafBridgeException]。
  static Future<T> _guard<T>(Future<T> Function() call) async {
    try {
      return await call();
    } on SafPigeonException catch (e) {
      throw SafBridgeException(_kindOf(e.code), e.message);
    } on SafTransportUnavailable catch (e) {
      throw SafBridgeException(SafFailureKind.io, e.message);
    }
  }

  static SafFailureKind _kindOf(String code) => switch (code) {
    'MISSING' => SafFailureKind.missing,
    'PERMISSION_DENIED' => SafFailureKind.permissionDenied,
    'UNSUPPORTED' => SafFailureKind.unsupported,
    _ => SafFailureKind.io,
  };
}

/// 共享的 `pactl subscribe` 事件源（ADR-0036 / ADR-0051）。
///
/// 输出丢失监听（默认 sink 被移除）和应用会话音量同步（sink-input 新增 /
/// 变化 / 移除）共用同一个子进程：两个订阅进程既浪费资源，退出时也更容易
/// 留下孤儿。解析仍按行交给 [parsePactlEvent]，dispose 收干净子进程并让
/// 晚到的行失效（见 `docs/pitfalls.md` #117）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'pactl_sink_events.dart';

/// 固定英文 locale：解析依赖 `yes` / `no` 等文本，不能受用户环境翻译影响。
const Map<String, String> pactlCLocaleEnvironment = {
  'LC_ALL': 'C',
  'LANG': 'C',
};

class PactlSubscribeSource {
  PactlSubscribeSource({this.executable = 'pactl'});

  final String executable;

  final StreamController<PactlEvent> _events =
      StreamController<PactlEvent>.broadcast();
  final StreamController<void> _terminated = StreamController<void>.broadcast();

  Process? _process;
  StreamSubscription<String>? _stdout;
  StreamSubscription<String>? _stderr;
  Future<void>? _startFuture;
  bool _disposed = false;
  bool _loggedFailure = false;

  /// 解析后的 `pactl subscribe` 事件（广播，多个消费者共享同一子进程）。
  Stream<PactlEvent> get events => _events.stream;

  /// 订阅进程退出（声音服务器重启 / 被结束）时发出；dispose 不发出。
  Stream<void> get terminated => _terminated.stream;

  Future<void> start() => _startFuture ??= _start();

  Future<void> _start() async {
    if (_disposed) return;
    try {
      final process = await Process.start(executable, const [
        'subscribe',
      ], environment: pactlCLocaleEnvironment);
      if (_disposed) {
        process.kill();
        return;
      }
      _process = process;
      _stdout = process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(_onLine, onError: _onStreamError);
      _stderr = process.stderr
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((_) {}, onError: _onStreamError);
      unawaited(
        process.exitCode.then((_) {
          if (!identical(_process, process)) return;
          _process = null;
          if (!_disposed && !_terminated.isClosed) _terminated.add(null);
        }),
      );
    } on ProcessException catch (error) {
      _logFailureOnce(error);
      _emitTerminated();
    } catch (error) {
      _logFailureOnce(error);
      _emitTerminated();
    }
  }

  void _onLine(String line) {
    if (_disposed) return;
    final event = parsePactlEvent(line);
    if (event == null) return;
    if (!_events.isClosed) _events.add(event);
  }

  void _onStreamError(Object error) {
    _logFailureOnce(error);
  }

  void _emitTerminated() {
    if (_disposed || _terminated.isClosed) return;
    _terminated.add(null);
  }

  void _logFailureOnce(Object error) {
    if (_loggedFailure) return;
    _loggedFailure = true;
    debugPrint('[PactlSubscribe] pactl 不可用，桌面音频事件停用: $error');
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    final stdout = _stdout;
    _stdout = null;
    final stderr = _stderr;
    _stderr = null;
    unawaited(stdout?.cancel());
    unawaited(stderr?.cancel());
    final process = _process;
    _process = null;
    if (process != null) {
      process.kill();
      try {
        await process.exitCode.timeout(
          const Duration(milliseconds: 200),
          onTimeout: () => -1,
        );
      } catch (_) {
        // 已退出 / 无法等待：不能把播放层销毁卡在这里。
      }
    }
    if (!_events.isClosed) await _events.close();
    if (!_terminated.isClosed) await _terminated.close();
  }
}

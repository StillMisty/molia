/// 共享的 `pactl subscribe` 事件源（ADR-0036 / ADR-0051）。
///
/// 输出丢失监听（默认 sink 被移除）和应用会话音量同步（sink-input 新增 /
/// 变化 / 移除）共用同一个子进程：两个订阅进程既浪费资源，退出时也更容易
/// 留下孤儿。解析仍按行交给 [parsePactlEvent]，dispose 收干净子进程并让
/// 晚到的行失效（见 `docs/pitfalls.md` #117）。
///
/// 声音服务器重启 / child 退出后按 1s / 2s / 5s 上限有界退避重连；收到有效
/// 事件才重置退避。每次成功启动（含重连）通过 [connected] 通知 watcher 补
/// 快照，关闭「先快照后订阅」与断线期间的事件窗口。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'pactl_process.dart';
import 'pactl_sink_events.dart';

/// 固定英文 locale：解析依赖 `yes` / `no` 等文本，不能受用户环境翻译影响。
const Map<String, String> pactlCLocaleEnvironment = {
  'LC_ALL': 'C',
  'LANG': 'C',
};

/// 订阅进程退出后的重连退避（最后一档为上限）。
const List<Duration> defaultPactlReconnectDelays = [
  Duration(seconds: 1),
  Duration(seconds: 2),
  Duration(seconds: 5),
];

class PactlSubscribeSource {
  PactlSubscribeSource({
    this.executable = 'pactl',
    this.reconnectDelays = defaultPactlReconnectDelays,
    PactlProcessStarter? processStarter,
  }) : _processStarter = processStarter ?? startPactlProcess;

  final String executable;
  final List<Duration> reconnectDelays;
  final PactlProcessStarter _processStarter;

  final StreamController<PactlEvent> _events =
      StreamController<PactlEvent>.broadcast();
  final StreamController<void> _terminated = StreamController<void>.broadcast();
  final StreamController<void> _connected = StreamController<void>.broadcast();

  PactlProcess? _process;
  StreamSubscription<String>? _stdout;
  StreamSubscription<String>? _stderr;
  Timer? _reconnectTimer;
  Future<void>? _startFuture;
  bool _started = false;
  bool _disposed = false;
  bool _spawning = false;
  bool _loggedFailure = false;
  int _reconnectAttempt = 0;
  int _generation = 0;

  /// 解析后的 `pactl subscribe` 事件（广播，多个消费者共享同一子进程）。
  Stream<PactlEvent> get events => _events.stream;

  /// 订阅进程退出（声音服务器重启 / 被结束）时发出；dispose 不发出。
  Stream<void> get terminated => _terminated.stream;

  /// 订阅进程每次成功启动（首连与重连）时发出，用于补快照同步。
  Stream<void> get connected => _connected.stream;

  Future<void> start() => _startFuture ??= _start();

  Future<void> _start() async {
    if (_disposed || _started) return;
    _started = true;
    await _spawn();
  }

  Future<void> _spawn() async {
    if (_disposed || _spawning) return;
    _spawning = true;
    final generation = ++_generation;
    try {
      final process = await _processStarter(executable, const [
        'subscribe',
      ], pactlCLocaleEnvironment);
      if (_disposed || generation != _generation) {
        await terminatePactlProcess(process);
        return;
      }
      _process = process;
      _stdout = process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) => _onLine(line, generation), onError: _onStreamError);
      _stderr = process.stderr
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((_) {}, onError: _onStreamError);
      if (!_connected.isClosed) _connected.add(null);
      unawaited(
        process.exitCode.then(
          (_) => _onProcessExit(process, generation),
          onError: (Object _) => _onProcessExit(process, generation),
        ),
      );
    } on ProcessException catch (error) {
      _logFailureOnce(error);
      _handleSpawnFailure(generation);
    } catch (error) {
      _logFailureOnce(error);
      _handleSpawnFailure(generation);
    } finally {
      _spawning = false;
    }
  }

  void _handleSpawnFailure(int generation) {
    if (_disposed || generation != _generation) return;
    _emitTerminated();
    _scheduleReconnect();
  }

  void _onProcessExit(PactlProcess process, int generation) {
    if (_disposed ||
        generation != _generation ||
        !identical(_process, process)) {
      return;
    }
    _process = null;
    final stdout = _stdout;
    _stdout = null;
    unawaited(stdout?.cancel());
    final stderr = _stderr;
    _stderr = null;
    unawaited(stderr?.cancel());
    _emitTerminated();
    _scheduleReconnect();
  }

  void _onLine(String line, int generation) {
    if (_disposed || generation != _generation) return;
    final event = parsePactlEvent(line);
    if (event == null) return;
    _reconnectAttempt = 0;
    if (!_events.isClosed) _events.add(event);
  }

  void _onStreamError(Object error) {
    _logFailureOnce(error);
  }

  void _emitTerminated() {
    if (_disposed || _terminated.isClosed) return;
    _terminated.add(null);
  }

  void _scheduleReconnect() {
    if (_disposed || _reconnectTimer != null) return;
    final delays = reconnectDelays.isEmpty
        ? const [Duration.zero]
        : reconnectDelays;
    final index = _reconnectAttempt < delays.length
        ? _reconnectAttempt
        : delays.length - 1;
    final delay = delays[index];
    _reconnectAttempt++;
    _reconnectTimer = Timer(delay, () {
      _reconnectTimer = null;
      if (_disposed) return;
      unawaited(_spawn());
    });
  }

  void _logFailureOnce(Object error) {
    if (_loggedFailure) return;
    _loggedFailure = true;
    debugPrint('[PactlSubscribe] pactl 不可用，桌面音频事件停用: $error');
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    final stdout = _stdout;
    _stdout = null;
    final stderr = _stderr;
    _stderr = null;
    unawaited(stdout?.cancel());
    unawaited(stderr?.cancel());
    final process = _process;
    _process = null;
    if (process != null) {
      await terminatePactlProcess(process);
    }
    if (!_events.isClosed) await _events.close();
    if (!_terminated.isClosed) await _terminated.close();
    if (!_connected.isClosed) await _connected.close();
  }
}

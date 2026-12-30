/// Linux 应用音频会话（sink-input）音量 / 静音同步的进程 I/O 层（ADR-0051）。
///
/// 进程 I/O 只在这里：`pactl list sink-inputs` 查询（防抖）、
/// `pactl set-sink-input-volume/mute` 写入（串行 + latest-wins 合并拖动）。
/// 解析与同步决策全部在纯 Dart 文件里；`pactl` 缺失、无声音服务器、mpv 不走
/// Pulse 兼容层、服务器重启全部静默降级为「未挂接」。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'pactl_sink_events.dart';
import 'pactl_sink_input_sync.dart';
import 'pactl_sink_inputs.dart';
import 'pactl_subscribe_source.dart';

class PactlSinkInputWatcher {
  PactlSinkInputWatcher({
    required PactlSubscribeSource source,
    required this.onAttachedChanged,
    required this.onExternalVolume,
    this.executable = 'pactl',
    int? processId,
    this.refreshDebounce = const Duration(milliseconds: 50),
    this.writeDebounce = const Duration(milliseconds: 30),
    this.startSource = false,
    this.listRunner,
  }) : _model = PactlSinkInputSyncModel(processId: processId ?? pid),
       // ignore: prefer_initializing_formals
       _source = source;

  final PactlSubscribeSource _source;
  final String executable;
  final void Function(bool attached) onAttachedChanged;
  final void Function(double volume, bool muted) onExternalVolume;
  final Duration refreshDebounce;
  final Duration writeDebounce;

  /// 是否由本 watcher 启动注入的 [PactlSubscribeSource]：共享源由端口在两个
  /// watcher 都完成初始快照后统一启动（ADR-0036「先快照后订阅」），测试
  /// 也可只驱动刷新而不启动真实 subscribe 进程。
  final bool startSource;

  /// 测试可注入 `pactl list sink-inputs` 查询（不依赖真实 pactl / 声音服务器）。
  final Future<ProcessResult> Function(List<String> arguments)? listRunner;

  final PactlSinkInputSyncModel _model;

  StreamSubscription<PactlEvent>? _eventsSubscription;
  StreamSubscription<void>? _terminatedSubscription;
  Timer? _refreshTimer;
  Timer? _writeTimer;
  Process? _activeWriteProcess;

  bool _started = false;
  bool _disposed = false;
  bool _loggedFailure = false;

  bool _refreshing = false;
  bool _refreshQueued = false;
  bool _drainRunning = false;
  Completer<void>? _flushCompleter;

  bool get attached => _model.attached;

  Future<void> start() async {
    if (_started || _disposed) return;
    _started = true;
    _eventsSubscription = _source.events.listen(
      _onEvent,
      onError: _logFailureOnce,
    );
    _terminatedSubscription = _source.terminated.listen(
      (_) => _onSubscribeTerminated(),
      onError: _logFailureOnce,
    );
    await _runRefresh();
    if (_disposed) return;
    if (startSource) await _source.start();
  }

  /// 立即刷新一次 sink-input 快照（测试 / 诊断用）；失败时保留上一次状态。
  Future<void> refreshNow() => _runRefresh();

  Future<void> setTargetVolume(double volume) {
    if (_disposed) return Future<void>.value();
    final shouldWrite = _model.updateTarget(volume: volume);
    if (shouldWrite || (_model.attached && _model.pendingWrite)) {
      return _requestWriteFlush();
    }
    return Future<void>.value();
  }

  Future<void> setTargetMuted(bool muted) {
    if (_disposed) return Future<void>.value();
    final shouldWrite = _model.updateTarget(muted: muted);
    if (shouldWrite || (_model.attached && _model.pendingWrite)) {
      return _requestWriteFlush();
    }
    return Future<void>.value();
  }

  void _onEvent(PactlEvent event) {
    if (_disposed) return;
    final relevant =
        event.facility == 'sink-input' ||
        (event.facility == 'server' && event.kind != PactlEventKind.unknown);
    if (!relevant) return;
    _scheduleRefresh();
  }

  void _scheduleRefresh({bool immediate = false}) {
    if (_disposed) return;
    _refreshTimer?.cancel();
    _refreshTimer = null;
    if (immediate) {
      unawaited(_runRefresh());
      return;
    }
    _refreshTimer = Timer(refreshDebounce, () {
      _refreshTimer = null;
      unawaited(_runRefresh());
    });
  }

  Future<void> _runRefresh() async {
    if (_disposed) return;
    if (_refreshing) {
      _refreshQueued = true;
      return;
    }
    _refreshing = true;
    do {
      _refreshQueued = false;
      await _doRefresh();
    } while (_refreshQueued && !_disposed);
    _refreshing = false;
  }

  Future<void> _doRefresh() async {
    if (_disposed) return;
    final observedGeneration = _model.writeGeneration;
    final List<PactlSinkInput> parsed;
    try {
      final runner = listRunner;
      final result = runner != null
          ? await runner(const ['list', 'sink-inputs'])
          : await Process.run(executable, const [
              'list',
              'sink-inputs',
            ], environment: pactlCLocaleEnvironment);
      if (_disposed) return;
      if (result.exitCode != 0) {
        // 瞬时查询失败保留上一次挂接状态：真正的会话消失由成功空列表 /
        // remove 事件 / subscribe 进程终止处理，不能误报断开回退播放器音量。
        _logFailureOnce('pactl list sink-inputs 退出码 ${result.exitCode}');
        return;
      }
      parsed = parsePactlSinkInputs('${result.stdout}');
    } on ProcessException catch (error) {
      _logFailureOnce(error);
      return;
    } catch (error) {
      _logFailureOnce(error);
      return;
    }
    if (_disposed) return;
    final change = _model.applyInputs(
      parsed,
      observedGeneration: observedGeneration,
    );
    final attachedChanged = change.attachedChanged;
    if (attachedChanged != null) onAttachedChanged(attachedChanged);
    final external = change.external;
    if (external != null) {
      onExternalVolume(external.volume, external.muted);
    }
    if (_model.pendingWrite && _model.attached) _ensureWriteTimer();
  }

  void _onSubscribeTerminated() {
    if (_disposed) return;
    // 声音服务器重启 / child 退出：本会话不再有可控会话，静默断开会话回退。
    _refreshTimer?.cancel();
    _refreshTimer = null;
    final change = _model.applyInputs(const []);
    final attachedChanged = change.attachedChanged;
    if (attachedChanged != null) onAttachedChanged(attachedChanged);
  }

  Future<void> _requestWriteFlush() {
    if (_disposed) return Future<void>.value();
    final existing = _flushCompleter;
    if (existing != null) {
      if (!_drainRunning) _ensureWriteTimer();
      return existing.future;
    }
    final completer = Completer<void>();
    _flushCompleter = completer;
    if (!_drainRunning) _ensureWriteTimer();
    return completer.future;
  }

  void _ensureWriteTimer() {
    if (_disposed || _writeTimer != null || _drainRunning) return;
    _writeTimer = Timer(writeDebounce, () {
      _writeTimer = null;
      unawaited(_drainWrites());
    });
  }

  Future<void> _drainWrites() async {
    if (_disposed) {
      _completeFlush();
      return;
    }
    if (_drainRunning) return;
    _drainRunning = true;
    try {
      while (!_disposed && _model.pendingWrite && _model.attached) {
        if (!_model.markWriteStarted()) break;
        final ids = _model.inputIds;
        final volume = _model.targetVolume;
        final muted = _model.targetMuted;
        for (final id in ids) {
          if (_disposed) break;
          final exitCode = await _runWrite([
            'set-sink-input-volume',
            '$id',
            '${pactlVolumeToRaw(volume)}',
          ]);
          if (_disposed) break;
          if (exitCode == 0) {
            await _runWrite([
              'set-sink-input-mute',
              '$id',
              pactlMuteArgument(muted),
            ]);
          }
        }
        _model.markWriteFinished();
        if (_disposed) break;
        if (_model.pendingWrite && _model.attached) {
          // 拖动滑杆期间合并中间值：每轮之间留防抖窗口，不逐帧 spawn。
          await Future<void>.delayed(writeDebounce);
        }
      }
    } finally {
      if (_model.writing) _model.markWriteFinished();
      _drainRunning = false;
      if (_disposed) {
        _completeFlush();
      } else if (_model.pendingWrite && _model.attached) {
        _ensureWriteTimer();
      } else {
        _completeFlush();
      }
    }
  }

  Future<int> _runWrite(List<String> arguments) async {
    if (_disposed) return -1;
    Process? process;
    try {
      process = await Process.start(
        executable,
        arguments,
        environment: pactlCLocaleEnvironment,
      );
      if (_disposed) {
        process.kill();
        return -1;
      }
      _activeWriteProcess = process;
      unawaited(process.stdout.drain<void>().catchError((Object _) {}));
      unawaited(process.stderr.drain<void>().catchError((Object _) {}));
      final exitCode = await process.exitCode;
      if (exitCode != 0 && !_disposed) {
        _logFailureOnce('pactl ${arguments.join(' ')} 退出码 $exitCode');
      }
      return exitCode;
    } on ProcessException catch (error) {
      _logFailureOnce(error);
      return -1;
    } catch (error) {
      _logFailureOnce(error);
      return -1;
    } finally {
      if (process != null && identical(_activeWriteProcess, process)) {
        _activeWriteProcess = null;
      }
    }
  }

  void _completeFlush() {
    final completer = _flushCompleter;
    _flushCompleter = null;
    if (completer != null && !completer.isCompleted) completer.complete();
  }

  void _logFailureOnce(Object error) {
    if (_loggedFailure || _disposed) return;
    _loggedFailure = true;
    debugPrint('[AppVolumeSync] pactl sink-input 同步不可用，回退播放器音量: $error');
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _refreshTimer?.cancel();
    _refreshTimer = null;
    _writeTimer?.cancel();
    _writeTimer = null;
    final events = _eventsSubscription;
    _eventsSubscription = null;
    unawaited(events?.cancel());
    final terminated = _terminatedSubscription;
    _terminatedSubscription = null;
    unawaited(terminated?.cancel());
    final process = _activeWriteProcess;
    _activeWriteProcess = null;
    if (process != null) {
      process.kill();
      try {
        await process.exitCode.timeout(
          const Duration(milliseconds: 200),
          onTimeout: () => -1,
        );
      } catch (_) {}
    }
    _completeFlush();
  }
}

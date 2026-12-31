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

import 'pactl_process.dart';
import 'pactl_sink_events.dart';
import 'pactl_sink_input_sync.dart';
import 'pactl_sink_inputs.dart';
import 'pactl_subscribe_source.dart';

/// 等待一次写入批次完成的默认安全上限；超时断开回退并完成等待方。
const Duration defaultPactlFlushTimeout = Duration(seconds: 5);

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
    this.writeRunner,
    this.processStarter,
    this.processTimeout = defaultPactlProcessTimeout,
    this.maxWriteFailures = 3,
    Duration? flushTimeout,
  }) : _model = PactlSinkInputSyncModel(processId: processId ?? pid),
       // ignore: prefer_initializing_formals
       _source = source,
       flushTimeout = flushTimeout ?? defaultPactlFlushTimeout;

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

  /// 测试可注入 `pactl set-sink-input-*` 写入结果（返回退出码）。
  final Future<int> Function(List<String> arguments)? writeRunner;

  /// 子进程启动器（生产默认 `pactl`，测试可替换）。
  final PactlProcessStarter? processStarter;

  /// 单次查询 / 写入的超时；超时 kill 子进程并按失败处理。
  final Duration processTimeout;

  /// 连续写入失败达到该轮数后断开挂接，回退播放器音量路径。
  final int maxWriteFailures;

  /// `setAppVolume` / `setAppMuted` 等待写入完成的安全上限。
  final Duration flushTimeout;

  final PactlSinkInputSyncModel _model;

  StreamSubscription<PactlEvent>? _eventsSubscription;
  StreamSubscription<void>? _terminatedSubscription;
  StreamSubscription<void>? _connectedSubscription;
  Timer? _refreshTimer;
  Timer? _writeTimer;
  Timer? _flushTimer;
  PactlProcess? _activeWriteProcess;

  bool _started = false;
  bool _disposed = false;
  bool _loggedFailure = false;

  bool _refreshing = false;
  bool _refreshQueued = false;
  bool _drainRunning = false;
  Completer<bool>? _flushCompleter;

  /// 订阅进程存活状态：终止后作废旧刷新结果并禁止重新挂接，直到重连成功。
  bool _sourceTerminated = false;
  int _sourceEpoch = 0;

  /// 已上报给端口的挂接状态；重挂时先报 false（回退播放器基值）再报 true。
  bool _reportedAttached = false;
  bool _reattachPending = false;
  bool _skipWriteDelay = false;
  int _consecutiveWriteFailures = 0;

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
    _connectedSubscription = _source.connected.listen(
      (_) => _onSourceConnected(),
      onError: _logFailureOnce,
    );
    await _runRefresh();
    if (_disposed) return;
    if (startSource) await _source.start();
  }

  /// 立即刷新一次 sink-input 快照（测试 / 诊断用）；失败时保留上一次状态。
  Future<void> refreshNow() => _runRefresh();

  Future<bool> setTargetVolume(double volume) {
    if (_disposed) return Future<bool>.value(false);
    final shouldWrite = _model.updateTarget(volume: volume);
    if (_sourceTerminated) return Future<bool>.value(false);
    if (shouldWrite || (_model.attached && _model.pendingWrite)) {
      return _requestWriteFlush();
    }
    return Future<bool>.value(true);
  }

  Future<bool> setTargetMuted(bool muted) {
    if (_disposed) return Future<bool>.value(false);
    final shouldWrite = _model.updateTarget(muted: muted);
    if (_sourceTerminated) return Future<bool>.value(false);
    if (shouldWrite || (_model.attached && _model.pendingWrite)) {
      return _requestWriteFlush();
    }
    return Future<bool>.value(true);
  }

  void _onEvent(PactlEvent event) {
    if (_disposed || _sourceTerminated) return;
    final relevant =
        event.facility == 'sink-input' ||
        (event.facility == 'server' && event.kind != PactlEventKind.unknown);
    if (!relevant) return;
    _scheduleRefresh();
  }

  void _onSourceConnected() {
    if (_disposed) return;
    _sourceTerminated = false;
    _consecutiveWriteFailures = 0;
    _scheduleRefresh(immediate: true);
  }

  void _scheduleRefresh({bool immediate = false}) {
    if (_disposed || _sourceTerminated) return;
    _refreshTimer?.cancel();
    _refreshTimer = null;
    if (immediate) {
      unawaited(_runRefresh());
      return;
    }
    _refreshTimer = Timer(refreshDebounce, () {
      _refreshTimer = null;
      if (_disposed || _sourceTerminated) return;
      unawaited(_runRefresh());
    });
  }

  Future<void> _runRefresh() async {
    if (_disposed || _sourceTerminated) return;
    if (_refreshing) {
      _refreshQueued = true;
      return;
    }
    _refreshing = true;
    try {
      do {
        _refreshQueued = false;
        try {
          await _doRefresh();
        } catch (error) {
          debugPrint('[AppVolumeSync] 刷新 sink-input 失败: $error');
        }
      } while (_refreshQueued && !_disposed && !_sourceTerminated);
    } finally {
      _refreshing = false;
      if (_refreshQueued && !_disposed && !_sourceTerminated) {
        _refreshQueued = false;
        unawaited(_runRefresh());
      }
    }
  }

  Future<ProcessResult?> _queryInputs() async {
    final runner = listRunner;
    if (runner != null) {
      try {
        return await runner(const ['list', 'sink-inputs'])
            .timeout(processTimeout);
      } on TimeoutException {
        _logFailureOnce('pactl list sink-inputs 超时');
        return null;
      } on ProcessException catch (error) {
        _logFailureOnce(error);
        return null;
      } catch (error) {
        _logFailureOnce(error);
        return null;
      }
    }
    try {
      final result = await runPactlCommand(
        executable: executable,
        arguments: const ['list', 'sink-inputs'],
        environment: pactlCLocaleEnvironment,
        timeout: processTimeout,
        processStarter: processStarter,
      );
      if (result.timedOut) {
        _logFailureOnce('pactl list sink-inputs 超时');
        return null;
      }
      return ProcessResult(0, result.exitCode, result.stdout, result.stderr);
    } on ProcessException catch (error) {
      _logFailureOnce(error);
      return null;
    } catch (error) {
      _logFailureOnce(error);
      return null;
    }
  }

  Future<void> _doRefresh() async {
    if (_disposed || _sourceTerminated) return;
    final epoch = _sourceEpoch;
    final observedGeneration = _model.writeGeneration;
    final result = await _queryInputs();
    if (_disposed || _sourceTerminated || epoch != _sourceEpoch) return;
    if (result == null) return;
    if (result.exitCode != 0) {
      // 瞬时查询失败保留上一次挂接状态：真正的会话消失由成功空列表 /
      // remove 事件 / subscribe 进程终止处理，不能误报断开回退播放器音量。
      _logFailureOnce('pactl list sink-inputs 退出码 ${result.exitCode}');
      return;
    }
    final parsed = parsePactlSinkInputs('${result.stdout}');
    final change = _model.applyInputs(
      parsed,
      observedGeneration: observedGeneration,
    );
    _handleRefreshChange(change);
  }

  void _handleRefreshChange(PactlSinkInputRefresh change) {
    final attachedChanged = change.attachedChanged;
    if (attachedChanged == false) {
      _reattachPending = false;
      _consecutiveWriteFailures = 0;
      _reportAttached(false);
    } else if (attachedChanged == true) {
      _reattachPending = false;
      _consecutiveWriteFailures = 0;
      _reportAttached(true);
    } else if (change.reattach) {
      _reattachPending = true;
      _reportAttached(false);
    }
    final external = change.external;
    if (external != null) {
      try {
        onExternalVolume(external.volume, external.muted);
      } catch (error) {
        debugPrint('[AppVolumeSync] 外部音量回调异常: $error');
      }
    }
    if (_model.pendingWrite && _model.attached && !_sourceTerminated) {
      _ensureWriteTimer(immediate: change.reattach || attachedChanged == true);
    }
  }

  void _reportAttached(bool attached) {
    if (_disposed || _reportedAttached == attached) return;
    _reportedAttached = attached;
    try {
      onAttachedChanged(attached);
    } catch (error) {
      debugPrint('[AppVolumeSync] 挂接状态回调异常: $error');
    }
  }

  void _onSubscribeTerminated() {
    if (_disposed) return;
    // 声音服务器重启 / child 退出：作废在途与排队的刷新结果，断开挂接回退；
    // 重连成功前不允许重新 attach（避免旧快照/事件把状态又拉回已挂接）。
    _sourceEpoch++;
    _sourceTerminated = true;
    _refreshTimer?.cancel();
    _refreshTimer = null;
    _refreshQueued = false;
    _writeTimer?.cancel();
    _writeTimer = null;
    _reattachPending = false;
    _skipWriteDelay = false;
    _consecutiveWriteFailures = 0;
    final process = _activeWriteProcess;
    if (process != null) unawaited(terminatePactlProcess(process));
    _model.applyInputs(const []);
    _reportAttached(false);
    _completeFlush(false);
  }

  Future<bool> _requestWriteFlush() {
    if (_disposed || _sourceTerminated) return Future<bool>.value(false);
    final existing = _flushCompleter;
    if (existing != null) {
      if (!_drainRunning) _ensureWriteTimer();
      return existing.future;
    }
    final completer = Completer<bool>();
    _flushCompleter = completer;
    _flushTimer?.cancel();
    _flushTimer = Timer(flushTimeout, () {
      if (!identical(_flushCompleter, completer)) return;
      _flushTimer = null;
      debugPrint('[AppVolumeSync] pactl 写入 flush 超时，断开回退播放器音量');
      _detachOnWriteFailure();
      _completeFlush(false);
    });
    if (!_drainRunning) _ensureWriteTimer();
    return completer.future;
  }

  void _ensureWriteTimer({bool immediate = false}) {
    if (_disposed || _sourceTerminated) return;
    if (immediate) {
      _skipWriteDelay = true;
      if (!_drainRunning && _writeTimer != null) {
        _writeTimer!.cancel();
        _writeTimer = null;
      }
    }
    if (_writeTimer != null || _drainRunning) return;
    final delay = _skipWriteDelay ? Duration.zero : writeDebounce;
    _writeTimer = Timer(delay, () {
      _writeTimer = null;
      if (_disposed || _sourceTerminated) return;
      unawaited(_drainWrites());
    });
  }

  void _detachOnWriteFailure() {
    _consecutiveWriteFailures = 0;
    _reattachPending = false;
    _skipWriteDelay = false;
    _writeTimer?.cancel();
    _writeTimer = null;
    _model.applyInputs(const []);
    _reportAttached(false);
  }

  Future<void> _drainWrites() async {
    if (_disposed) {
      _completeFlush(false);
      return;
    }
    if (_drainRunning) return;
    _drainRunning = true;
    var lastSucceeded = true;
    try {
      while (!_disposed &&
          !_sourceTerminated &&
          _model.pendingWrite &&
          _model.attached) {
        _skipWriteDelay = false;
        if (!_model.markWriteStarted()) break;
        final ids = _model.inputIds;
        final volume = _model.targetVolume;
        final muted = _model.targetMuted;
        var roundSucceeded = true;
        for (final id in ids) {
          if (_disposed || _sourceTerminated || !_model.attached) {
            roundSucceeded = false;
            break;
          }
          final volumeExit = await _runWrite([
            'set-sink-input-volume',
            '$id',
            '${pactlVolumeToRaw(volume)}',
          ]);
          if (_disposed || _sourceTerminated || !_model.attached) {
            roundSucceeded = false;
            break;
          }
          if (volumeExit != 0) {
            roundSucceeded = false;
            break;
          }
          final muteExit = await _runWrite([
            'set-sink-input-mute',
            '$id',
            pactlMuteArgument(muted),
          ]);
          if (_disposed || _sourceTerminated || !_model.attached) {
            roundSucceeded = false;
            break;
          }
          if (muteExit != 0) {
            roundSucceeded = false;
            break;
          }
        }
        if (_disposed || _sourceTerminated || !_model.attached) {
          _model.markWriteFinished(succeeded: false);
          lastSucceeded = false;
          break;
        }
        if (roundSucceeded) {
          _consecutiveWriteFailures = 0;
          _model.markWriteFinished();
          lastSucceeded = true;
          if (_reattachPending &&
              _model.attached &&
              !_model.pendingWrite &&
              !_sourceTerminated) {
            _reattachPending = false;
            _reportAttached(true);
          }
        } else {
          _consecutiveWriteFailures++;
          _model.markWriteFinished(succeeded: false);
          lastSucceeded = false;
          if (_consecutiveWriteFailures >= maxWriteFailures) {
            _detachOnWriteFailure();
            break;
          }
        }
        if (_model.pendingWrite && _model.attached && !_sourceTerminated) {
          if (_skipWriteDelay && roundSucceeded) continue;
          await Future<void>.delayed(writeDebounce);
        }
      }
    } catch (error) {
      debugPrint('[AppVolumeSync] 写入 sink-input 失败: $error');
      lastSucceeded = false;
    } finally {
      if (_model.writing) _model.markWriteFinished(succeeded: false);
      _drainRunning = false;
      if (_disposed || _sourceTerminated) {
        _completeFlush(false);
      } else if (_model.pendingWrite && _model.attached) {
        _ensureWriteTimer();
      } else {
        _completeFlush(lastSucceeded && _model.attached);
      }
    }
  }

  Future<int> _runWrite(List<String> arguments) async {
    if (_disposed || _sourceTerminated) return -1;
    final runner = writeRunner;
    if (runner != null) {
      try {
        return await runner(arguments).timeout(processTimeout);
      } on TimeoutException {
        if (!_disposed) _logFailureOnce('pactl ${arguments.join(' ')} 超时');
        return -1;
      } on ProcessException catch (error) {
        _logFailureOnce(error);
        return -1;
      } catch (error) {
        _logFailureOnce(error);
        return -1;
      }
    }
    PactlProcess? process;
    try {
      final starter = processStarter ?? startPactlProcess;
      process = await starter(
        executable,
        arguments,
        pactlCLocaleEnvironment,
      ).timeout(processTimeout);
      if (_disposed || _sourceTerminated) {
        await terminatePactlProcess(process);
        return -1;
      }
      _activeWriteProcess = process;
      unawaited(process.stdout.drain<void>().catchError((Object _) {}));
      unawaited(process.stderr.drain<void>().catchError((Object _) {}));
      final exitCode = await process.exitCode.timeout(processTimeout);
      if (exitCode != 0 && !_disposed) {
        _logFailureOnce('pactl ${arguments.join(' ')} 退出码 $exitCode');
      }
      return exitCode;
    } on TimeoutException {
      if (process != null) await terminatePactlProcess(process);
      if (!_disposed) _logFailureOnce('pactl ${arguments.join(' ')} 超时');
      return -1;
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

  void _completeFlush(bool success) {
    _flushTimer?.cancel();
    _flushTimer = null;
    final completer = _flushCompleter;
    _flushCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete(success);
    }
  }

  void _logFailureOnce(Object error) {
    if (_loggedFailure || _disposed) return;
    _loggedFailure = true;
    debugPrint('[AppVolumeSync] pactl sink-input 同步不可用，回退播放器音量: $error');
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _sourceEpoch++;
    _refreshTimer?.cancel();
    _refreshTimer = null;
    _writeTimer?.cancel();
    _writeTimer = null;
    _flushTimer?.cancel();
    _flushTimer = null;
    final events = _eventsSubscription;
    _eventsSubscription = null;
    unawaited(events?.cancel());
    final terminated = _terminatedSubscription;
    _terminatedSubscription = null;
    unawaited(terminated?.cancel());
    final connected = _connectedSubscription;
    _connectedSubscription = null;
    unawaited(connected?.cancel());
    final process = _activeWriteProcess;
    _activeWriteProcess = null;
    if (process != null) {
      await terminatePactlProcess(process);
    }
    _completeFlush(false);
  }
}

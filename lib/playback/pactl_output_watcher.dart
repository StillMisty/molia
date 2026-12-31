/// Linux 默认输出 sink 监听（PulseAudio / PipeWire-pulse，ADR-0036）。
///
/// 只负责「默认 sink 消失」这一件事：`pactl subscribe` 的 `remove` 事件本身
/// 不带名字，先按启动 / server 变化时缓存的 id→name 表判断被移除的是不是当前
/// 默认 sink；表缺失时退回「刷新后旧默认名不在 sink 列表里」的判定。
///
/// 事件子进程由 [PactlSubscribeSource] 共享（应用会话音量同步也用同一进程）；
/// 失败一律静默：`pactl` 不存在、没有声音服务器、服务器重启导致 child 退出，
/// 都只是本会话不再提供输出丢失检测，不影响播放。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'pactl_process.dart';
import 'pactl_sink_events.dart';
import 'pactl_sink_tracker.dart';
import 'pactl_subscribe_source.dart';

/// 读取 `pactl` 并回调默认 sink 消失事件。
///
/// [onOutputLost] 在默认 sink 消失时调用；重复事件不在这里去抖（暂停幂等，
/// 去抖只会让急停变慢）。
class PactlOutputWatcher {
  PactlOutputWatcher({
    required this.onOutputLost,
    this.executable = 'pactl',
    PactlSubscribeSource? source,
    this.commandTimeout = defaultPactlProcessTimeout,
    this.commandRunner,
  }) : _source = source ?? PactlSubscribeSource(executable: executable),
       _ownsSource = source == null;

  /// 默认 sink 消失回调。
  final void Function() onOutputLost;

  /// 可执行文件名（测试 / 诊断可换，生产固定 `pactl`）。
  final String executable;

  /// 单次 `pactl` 查询超时；超时 kill 子进程并按查询失败保留旧快照。
  final Duration commandTimeout;

  /// 测试可注入 `pactl` 查询（不依赖真实 pactl / 声音服务器）。
  final Future<ProcessResult> Function(List<String> arguments)? commandRunner;

  final PactlSubscribeSource _source;
  final bool _ownsSource;
  StreamSubscription<PactlEvent>? _eventsSubscription;
  StreamSubscription<void>? _terminatedSubscription;
  StreamSubscription<void>? _connectedSubscription;
  final PactlSinkTracker _tracker = PactlSinkTracker();
  bool _started = false;
  bool _disposed = false;
  bool _loggedFailure = false;

  /// 并发刷新代次：只有最新一次刷新的结果可以覆盖快照。被更新事件取代的
  /// 旧查询直接丢弃，避免慢查询把较新的默认 sink 写回旧值。
  int _refreshGeneration = 0;

  /// 被更新刷新取代 / 合并的「旧默认名消失」通知：不能因为后一次刷新只关心
  /// 快照就把前一次的输出丢失吞掉；下一次成功应用快照时补发。
  bool _notifyOnNextSnapshot = false;

  /// 启动订阅。失败（无 `pactl` / 无服务器）静默返回，调用方继续播放。
  Future<void> start() async {
    if (_disposed || _started) return;
    _started = true;
    _eventsSubscription = _source.events.listen(
      _onEvent,
      onError: _onStreamError,
    );
    _terminatedSubscription = _source.terminated.listen(
      (_) => _onSourceTerminated(),
      onError: _onStreamError,
    );
    _connectedSubscription = _source.connected.listen(
      (_) => _onSourceConnected(),
      onError: _onStreamError,
    );
    // 先建立默认 sink 快照：subscribe 之后的第一条 remove 才有名字可比。
    await _refreshSinks(notifyIfDefaultMissing: false);
    if (_disposed) return;
    // 注入的共享源由端口在两个 watcher 都完成初始快照后统一启动；独占源
    // 保持自身可启动（ADR-0036「先快照后订阅」）。
    if (_ownsSource) await _source.start();
  }

  /// 立即刷新一次默认 sink 快照（测试 / 诊断用）。
  Future<void> refreshNow() => _refreshSinks(notifyIfDefaultMissing: false);

  /// 停止子进程、关闭管道并忽略晚到行。幂等。
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    final events = _eventsSubscription;
    _eventsSubscription = null;
    unawaited(events?.cancel());
    final terminated = _terminatedSubscription;
    _terminatedSubscription = null;
    unawaited(terminated?.cancel());
    final connected = _connectedSubscription;
    _connectedSubscription = null;
    unawaited(connected?.cancel());
    if (_ownsSource) {
      try {
        await _source.dispose();
      } catch (_) {}
    }
  }

  void _onEvent(PactlEvent event) {
    if (_disposed) return;
    final action = _tracker.onEvent(event);
    if (action.emitOutputLost) {
      // 已知默认 sink 被移除：立即上报，刷新只更新快照。
      unawaited(
        _refreshSinks(notifyIfDefaultMissing: action.notifyIfDefaultMissing),
      );
      _emit();
    } else if (action.refresh) {
      unawaited(
        _refreshSinks(notifyIfDefaultMissing: action.notifyIfDefaultMissing),
      );
    }
  }

  void _onSourceTerminated() {
    if (_disposed) return;
    // 进程退出期间的旧查询结果不再可信；重连成功后由 connected 补快照。
    _refreshGeneration++;
  }

  void _onSourceConnected() {
    if (_disposed) return;
    // 首连补一次刷新关闭「先快照后订阅」的丢事件窗口；重连后重新快照并
    // 顺便检测断线期间是否已换掉旧默认 sink。
    unawaited(_refreshSinks(notifyIfDefaultMissing: true));
  }

  Future<ProcessResult?> _runCommand(List<String> arguments) async {
    final runner = commandRunner;
    if (runner != null) {
      try {
        return await runner(arguments).timeout(commandTimeout);
      } on TimeoutException {
        _logFailureOnce('pactl ${arguments.join(' ')} 超时');
        return null;
      } on ProcessException catch (error) {
        _logFailureOnce(error);
        return null;
      } catch (_) {
        return null;
      }
    }
    try {
      final result = await runPactlCommand(
        executable: executable,
        arguments: arguments,
        environment: pactlCLocaleEnvironment,
        timeout: commandTimeout,
      );
      if (result.timedOut) {
        _logFailureOnce('pactl ${arguments.join(' ')} 超时');
        return null;
      }
      return ProcessResult(0, result.exitCode, result.stdout, result.stderr);
    } on ProcessException catch (error) {
      _logFailureOnce(error);
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<void> _refreshSinks({required bool notifyIfDefaultMissing}) async {
    if (_disposed) return;
    final generation = ++_refreshGeneration;
    if (notifyIfDefaultMissing) _notifyOnNextSnapshot = true;

    final list = await _runCommand(const ['list', 'short', 'sinks']);
    if (_disposed || generation != _refreshGeneration) return;
    if (list == null || list.exitCode != 0) return;
    final idNames = <int, String>{};
    for (final line in const LineSplitter().convert('${list.stdout}')) {
      final fields = line.split('\t');
      if (fields.length < 2) continue;
      final id = int.tryParse(fields[0].trim());
      final name = fields[1].trim();
      if (id == null || name.isEmpty) continue;
      idNames[id] = name;
    }

    final query = await _queryDefaultSink();
    if (_disposed || generation != _refreshGeneration) return;

    final lost = _tracker.applySnapshot(
      PactlSinkSnapshot(
        sinkNamesById: idNames,
        defaultSink: query.name,
        defaultSinkKnown: query.succeeded,
      ),
    );
    final notify = _notifyOnNextSnapshot;
    _notifyOnNextSnapshot = false;
    if (notify && lost) _emit();
  }

  /// `pactl get-default-sink`（PulseAudio 14+ / PipeWire）；旧版本退回解析
  /// `pactl info` 的 `Default Sink:` 行。
  ///
  /// [succeeded] 区分「服务器没有默认 sink」（成功但 name 为 null）与「查询
  /// 失败」（含超时）：后者必须保留 tracker 里的上一默认值，否则一次瞬时失败
  /// 就会让本会话永久失去输出检测。
  Future<({String? name, bool succeeded})> _queryDefaultSink() async {
    final direct = await _runCommand(const ['get-default-sink']);
    if (direct == null) {
      return (name: null, succeeded: false);
    }
    if (direct.exitCode == 0) {
      final name = '${direct.stdout}'.trim();
      return (name: name.isEmpty ? null : name, succeeded: true);
    }
    final info = await _runCommand(const ['info']);
    if (info == null || info.exitCode != 0) {
      return (name: null, succeeded: false);
    }
    for (final line in const LineSplitter().convert('${info.stdout}')) {
      if (line.startsWith('Default Sink:')) {
        final name = line.substring('Default Sink:'.length).trim();
        return (name: name.isEmpty ? null : name, succeeded: true);
      }
    }
    return (name: null, succeeded: false);
  }

  void _emit() {
    if (_disposed) return;
    onOutputLost();
  }

  void _onStreamError(Object error) {
    _logFailureOnce(error);
  }

  void _logFailureOnce(Object error) {
    if (_loggedFailure) return;
    _loggedFailure = true;
    // 契约要求静默：只在 fine 级别留一行，用户看不到任何提示。
    debugPrint('[DesktopAudioOutput] pactl 不可用，输出丢失检测停用: $error');
  }
}

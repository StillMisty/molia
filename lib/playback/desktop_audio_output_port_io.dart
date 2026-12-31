/// 桌面输出监听 + 应用会话音量端口：Windows / macOS 走原生通道，Linux 走
/// `pactl subscribe` 与 `pactl list/set-sink-input-*`。
///
/// 沿用 [PlatformAudioPort]（ADR-0035 / 0036 / 0051）：`supported` 仍为 false，
/// 表明它不提供 `audio_session` 的配置 / 激活 / 释放；`emitsOutputLost` 为
/// true；Windows / Linux 另有 `supportsAppVolume`，由系统应用会话承载用户
/// 音量 / 静音，未挂接时播放服务自动回退播放器音量路径。
library;

import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'pactl_output_watcher.dart';
import 'pactl_process.dart';
import 'pactl_sink_input_watcher.dart';
import 'pactl_sink_inputs.dart';
import 'pactl_subscribe_source.dart';
import 'platform_audio_port.dart';

/// 与 Windows runner / macOS AppDelegate 的通道名成对出现，改一处必须改两处。
const String desktopAudioOutputChannelName =
    'top.stillmisty.molia/audio_output';

/// 应用会话音量通道名：与 `windows/runner/flutter_window.cpp` 的
/// `kAppVolumeChannelName` 成对出现。
const String desktopAppVolumeChannelName = 'top.stillmisty.molia/app_volume';

/// 桌面输出丢失 + 应用会话音量端口。
///
/// 失败静默：平台通道未注册、`pactl` 缺失或沙箱拒绝都只记一行日志，不阻塞
/// 播放，也不向 UI 暴露错误。输出丢失事件只表示「之前的默认输出已不可用」，
/// 不表示「有设备变化」；重复事件由幂等的 `pause(urgent: true)` 消化。
class DesktopAudioOutputPort implements PlatformAudioPort {
  DesktopAudioOutputPort({
    MethodChannel? channel,
    MethodChannel? appVolumeChannel,
    TargetPlatform? platform,
    PactlOutputWatcher? pactlWatcher,
    this.appVolumeTimeout = defaultPactlProcessTimeout,
  }) : _channel =
           channel ??
           const MethodChannel(
             desktopAudioOutputChannelName,
             StandardMethodCodec(),
           ),
       _appVolumeChannel =
           appVolumeChannel ??
           const MethodChannel(
             desktopAppVolumeChannelName,
             StandardMethodCodec(),
           ),
       _platform = platform ?? defaultTargetPlatform,
       // ignore: prefer_initializing_formals
       _pactlWatcher = pactlWatcher;

  final MethodChannel _channel;
  final MethodChannel _appVolumeChannel;
  final TargetPlatform _platform;

  /// 平台应用会话音量通道调用的超时：通道失联时不能挂住启动 / 写入。
  final Duration appVolumeTimeout;
  PactlOutputWatcher? _pactlWatcher;
  PactlSinkInputWatcher? _sinkInputWatcher;
  PactlSubscribeSource? _subscribeSource;

  final StreamController<void> _outputLost = StreamController<void>.broadcast();
  final StreamController<bool> _appAttachedChanges =
      StreamController<bool>.broadcast();
  final StreamController<AppVolumeState> _appVolumeChanges =
      StreamController<AppVolumeState>.broadcast();

  bool _started = false;
  bool _disposed = false;
  bool _loggedAppVolumeFailure = false;

  bool _appVolumeAttached = false;
  double _targetVolume = 1.0;
  bool _targetMuted = false;

  /// Dart 侧是否已经显式写入过权威目标。启动握手拿到原生已有音量 / 静音时，
  /// 尚未有权威写入的字段才采纳原生值，不能用默认 1.0 / false 覆盖。
  bool _volumeAuthoritative = false;
  bool _mutedAuthoritative = false;
  bool _pendingStartVolumeWrite = false;
  bool _pendingStartMuteWrite = false;

  /// Windows getState 握手：握手完成前到达的写请求排队等它结束，避免与
  /// getState 读数乱序。
  Future<void>? _windowsHandshake;

  @override
  bool get supported => false;

  @override
  bool get emitsOutputLost => true;

  @override
  bool get supportsAppVolume =>
      _platform == TargetPlatform.windows || _platform == TargetPlatform.linux;

  @override
  bool get appVolumeAttached => _appVolumeAttached;

  @override
  Stream<AudioInterruptionEvent> get interruptions => const Stream.empty();

  @override
  Stream<void> get outputLost => _outputLost.stream;

  @override
  Stream<AudioDevicesChangedEvent> get deviceChanges => const Stream.empty();

  @override
  Stream<bool> get appVolumeAttachedChanges => _appAttachedChanges.stream;

  @override
  Stream<AppVolumeState> get appVolumeChanges => _appVolumeChanges.stream;

  @override
  Future<void> start() async {
    if (_started || _disposed) return;
    _started = true;
    switch (_platform) {
      case TargetPlatform.windows || TargetPlatform.macOS:
        _channel.setMethodCallHandler(_handleOutputMethodCall);
        if (_platform == TargetPlatform.windows) {
          _appVolumeChannel.setMethodCallHandler(_handleAppVolumeMethodCall);
          await _startWindowsAppVolume();
        }
      case TargetPlatform.linux:
        await _startLinuxWatchers();
      default:
        break;
    }
  }

  Future<void> _startWindowsAppVolume() async {
    final handshake = Completer<void>();
    _windowsHandshake = handshake.future;
    try {
      final state = await _appVolumeChannel
          .invokeMethod<Object?>('getState')
          .timeout(appVolumeTimeout);
      if (_disposed) return;
      _applyNativeState(state);
    } catch (e) {
      // 原生尚未就绪 / 通道缺失 / 超时：按未挂接处理，播放器音量路径可用。
      _logAppVolumeFailureOnce(e);
    } finally {
      if (!handshake.isCompleted) handshake.complete();
    }
    if (_disposed) return;
    // 只补发 Dart 侧在 start 之前已经显式给出的权威值；未显式写入时保留
    // 刚从原生采纳的目标，不拿默认 1.0 / false 覆盖原生已有值。
    if (_pendingStartVolumeWrite) {
      _pendingStartVolumeWrite = false;
      await _writeAppVolume('setVolume', {'volume': _targetVolume});
      if (_disposed) return;
    }
    if (_pendingStartMuteWrite) {
      _pendingStartMuteWrite = false;
      await _writeAppVolume('setMuted', {'muted': _targetMuted});
    }
  }

  /// 解析原生 getState：采纳原生已有目标并先纳入本地 / 上报，再同步挂接
  /// 状态。先发音量事件再发挂接事件，保证播放服务挂接时用的是原生值。
  void _applyNativeState(Object? state) {
    if (state is! Map) return;
    final rawAttached = state['attached'];
    final attached = rawAttached is bool ? rawAttached : null;
    final rawVolume = state['volume'];
    final nativeVolume = rawVolume is num && rawVolume.isFinite
        ? rawVolume.toDouble().clamp(0.0, 1.0)
        : null;
    final rawMuted = state['muted'];
    final nativeMuted = rawMuted is bool ? rawMuted : null;

    if (nativeVolume != null || nativeMuted != null) {
      final adoptedVolume = _volumeAuthoritative
          ? _targetVolume
          : (nativeVolume ?? _targetVolume);
      final adoptedMuted = _mutedAuthoritative
          ? _targetMuted
          : (nativeMuted ?? _targetMuted);
      if (!_volumeAuthoritative || !_mutedAuthoritative) {
        // _emitExternalAppVolume 与旧目标比较后更新本地目标并上报外部变化。
        _emitExternalAppVolume(adoptedVolume, adoptedMuted);
      }
    }
    if (attached != null) _setAttached(attached);
  }

  Future<bool> _writeWindowsAfterHandshake(
    String method,
    Map<String, Object?> args,
  ) async {
    final handshake = _windowsHandshake;
    if (handshake != null) {
      try {
        await handshake;
      } catch (_) {
        // 握手失败只影响 getState 读数；写入仍尝试通道并返回明确结果。
      }
    }
    if (_disposed) return false;
    return _writeAppVolume(method, args);
  }

  Future<void> _startLinuxWatchers() async {
    PactlSubscribeSource? source;
    if (_pactlWatcher == null) {
      source = PactlSubscribeSource();
      _subscribeSource = source;
    }
    final outputWatcher =
        _pactlWatcher ??
        PactlOutputWatcher(onOutputLost: _emitOutputLost, source: source);
    _pactlWatcher = outputWatcher;

    // 注入输出 watcher 的测试场景没有共享源：给 sink-input watcher 单独建一个。
    source ??= _subscribeSource = PactlSubscribeSource();
    final subscribeSource = source;
    final sinkInputWatcher = PactlSinkInputWatcher(
      source: subscribeSource,
      onAttachedChanged: _onSinkInputAttachedChanged,
      onExternalVolume: _onSinkInputExternalVolume,
    );
    _sinkInputWatcher = sinkInputWatcher;
    // 未挂接时只记住目标；初始刷新发现会话时按最新目标重放。
    unawaited(sinkInputWatcher.setTargetVolume(_targetVolume));
    unawaited(sinkInputWatcher.setTargetMuted(_targetMuted));
    try {
      await Future.wait([outputWatcher.start(), sinkInputWatcher.start()]);
      // 两个 watcher 的初始快照都完成后才启动共享 subscribe：保证输出监听
      // 的第一条 remove 已有默认 sink 快照可比（ADR-0036）。
      if (!_disposed) await subscribeSource.start();
    } catch (e) {
      debugPrint('[DesktopAudioOutput] 启动 Linux 音频监听失败: $e');
    }
  }

  Future<void> _handleOutputMethodCall(MethodCall call) async {
    // 只有一种事件；未知方法忽略（原生可能先于 Dart 增加新事件）。
    if (call.method != 'outputLost') return;
    _emitOutputLost();
  }

  Future<void> _handleAppVolumeMethodCall(MethodCall call) async {
    if (_disposed) return;
    switch (call.method) {
      case 'volumeChanged':
        final args = call.arguments;
        if (args is! Map) return;
        final rawVolume = args['volume'];
        final rawMuted = args['muted'];
        if (rawVolume is! num || rawMuted is! bool) return;
        final volume = rawVolume.toDouble();
        if (!volume.isFinite) return;
        _emitExternalAppVolume(volume.clamp(0.0, 1.0), rawMuted);
      case 'attachmentChanged':
        final args = call.arguments;
        bool? attached;
        if (args is bool) {
          attached = args;
        } else if (args is Map) {
          final value = args['attached'];
          if (value is bool) attached = value;
        }
        if (attached != null) _setAttached(attached);
      default:
        break;
    }
  }

  void _onSinkInputAttachedChanged(bool attached) {
    if (_disposed) return;
    _setAttached(attached);
  }

  void _onSinkInputExternalVolume(double volume, bool muted) {
    if (_disposed) return;
    if (!volume.isFinite) return;
    _emitExternalAppVolume(volume.clamp(0.0, 1.0), muted);
  }

  void _emitExternalAppVolume(double volume, bool muted) {
    if (_disposed) return;
    final tolerance = _platform == TargetPlatform.linux
        ? pactlVolumeTolerance
        : 1e-4;
    // 自写回声双重保险：与最后目标一致就不上报（原生 / 模型已各自过滤）。
    if ((volume - _targetVolume).abs() <= tolerance && muted == _targetMuted) {
      return;
    }
    _targetVolume = volume;
    _targetMuted = muted;
    if (!_appVolumeChanges.isClosed) {
      _appVolumeChanges.add(AppVolumeState(volume: volume, muted: muted));
    }
  }

  void _setAttached(bool attached) {
    if (_disposed) return;
    if (_appVolumeAttached == attached) return;
    _appVolumeAttached = attached;
    if (!_appAttachedChanges.isClosed) _appAttachedChanges.add(attached);
  }

  @override
  Future<bool> setAppVolume(double volume) async {
    if (_disposed || !volume.isFinite) return false;
    final clamped = volume.clamp(0.0, 1.0);
    _targetVolume = clamped;
    switch (_platform) {
      case TargetPlatform.windows:
        _volumeAuthoritative = true;
        if (!_started) {
          _pendingStartVolumeWrite = true;
          return true;
        }
        return _writeWindowsAfterHandshake('setVolume', {'volume': clamped});
      case TargetPlatform.linux:
        final watcher = _sinkInputWatcher;
        if (watcher == null) return false;
        return _tryAppVolumeAction(() => watcher.setTargetVolume(clamped));
      default:
        return false;
    }
  }

  @override
  Future<bool> setAppMuted(bool muted) async {
    if (_disposed) return false;
    _targetMuted = muted;
    switch (_platform) {
      case TargetPlatform.windows:
        _mutedAuthoritative = true;
        if (!_started) {
          _pendingStartMuteWrite = true;
          return true;
        }
        return _writeWindowsAfterHandshake('setMuted', {'muted': muted});
      case TargetPlatform.linux:
        final watcher = _sinkInputWatcher;
        if (watcher == null) return false;
        return _tryAppVolumeAction(() => watcher.setTargetMuted(muted));
      default:
        return false;
    }
  }

  Future<bool> _writeAppVolume(String method, Map<String, Object?> args) async {
    if (_disposed) return false;
    try {
      final result = await _appVolumeChannel
          .invokeMethod<Object?>(method, args)
          .timeout(appVolumeTimeout);
      if (result != true) {
        _logAppVolumeFailureOnce(StateError('$method 未确认成功'));
        return false;
      }
      return true;
    } catch (e) {
      _logAppVolumeFailureOnce(e);
      return false;
    }
  }

  Future<bool> _tryAppVolumeAction(Future<void> Function() action) async {
    if (_disposed) return false;
    try {
      await action();
      return !_disposed;
    } catch (e) {
      _logAppVolumeFailureOnce(e);
      return false;
    }
  }

  void _logAppVolumeFailureOnce(Object error) {
    if (_loggedAppVolumeFailure) return;
    _loggedAppVolumeFailure = true;
    debugPrint('[DesktopAudioOutput] 应用会话音量通道不可用，回退播放器音量: $error');
  }

  void _emitOutputLost() {
    if (_disposed || _outputLost.isClosed) return;
    _outputLost.add(null);
  }

  @override
  Future<void> configure(AudioSessionConfiguration configuration) async {}

  @override
  Future<bool> activate() async => true;

  @override
  Future<void> deactivate({required bool notifyOthers}) async {}

  /// 摘掉通道处理函数 / 结束 `pactl` 子进程，并让晚到的事件失效。幂等。
  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    if (_started &&
        (_platform == TargetPlatform.windows ||
            _platform == TargetPlatform.macOS)) {
      _channel.setMethodCallHandler(null);
    }
    if (_started && _platform == TargetPlatform.windows) {
      _appVolumeChannel.setMethodCallHandler(null);
    }
    final watcher = _pactlWatcher;
    _pactlWatcher = null;
    try {
      await watcher?.dispose();
    } catch (e) {
      debugPrint('[DesktopAudioOutput] 停止输出监听失败: $e');
    }
    final sinkWatcher = _sinkInputWatcher;
    _sinkInputWatcher = null;
    try {
      await sinkWatcher?.dispose();
    } catch (e) {
      debugPrint('[DesktopAudioOutput] 停止应用会话监听失败: $e');
    }
    final source = _subscribeSource;
    _subscribeSource = null;
    try {
      await source?.dispose();
    } catch (e) {
      debugPrint('[DesktopAudioOutput] 停止 pactl 订阅失败: $e');
    }
    if (!_outputLost.isClosed) await _outputLost.close();
    if (!_appAttachedChanges.isClosed) await _appAttachedChanges.close();
    if (!_appVolumeChanges.isClosed) await _appVolumeChanges.close();
  }

  // 桌面没有 audio_session 会话实现：以下调用保持 no-op（由 `supported == false`
  // 保证 AudioSessionLifecycle 不会主动进入这些路径）。
}

/// 生产工厂：按当前平台创建桌面端口。
PlatformAudioPort createDesktopAudioOutputPort() => DesktopAudioOutputPort();

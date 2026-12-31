/// 平台音频边界：会话配置 / 激活 / 释放与平台事件流（ADR-0035）。
///
/// 为什么单独成模块：播放层只认识这一个窄接口，测试用记录型假实现即可覆盖
/// 激活顺序、配置快照与释放时机；真实的 `audio_session` 调用只出现在移动端
/// 适配器里，桌面在本次工作流里是 no-op（P1 的桌面输出监听复用同一接口）。
library;

import 'package:audio_session/audio_session.dart';

/// 应用音频会话（系统混音器条目）的音量 / 静音状态。
class AppVolumeState {
  const AppVolumeState({required this.volume, required this.muted});

  /// 线性音量 0..1。
  final double volume;

  final bool muted;

  @override
  bool operator ==(Object other) =>
      other is AppVolumeState && other.volume == volume && other.muted == muted;

  @override
  int get hashCode => Object.hash(volume, muted);

  @override
  String toString() => 'AppVolumeState($volume, muted: $muted)';
}

/// 平台音频端口：唯一允许触碰平台音频会话的地方。
///
/// 事件流在 [start] 之后有效（移动端实现要等 `AudioSession.instance` 解析
/// 完成）；桌面 no-op 的流始终为空。
abstract class PlatformAudioPort {
  /// 是否有真实平台实现。桌面 no-op / 桌面输出监听为 false：生命周期仍然
  /// 可调用，但不做配置 / 激活 / 释放，桌面会话行为与改动前完全一致。
  bool get supported;

  /// 是否会产生 [outputLost] 事件。
  ///
  /// 与 [supported] 分开：桌面输出监听没有 `audio_session` 实现，但播放服务
  /// 必须订阅它的输出丢失事件（ADR-0036）。移动端为 true，桌面监听端口也为
  /// true，纯 no-op 端口为 false。
  bool get emitsOutputLost;

  Stream<AudioInterruptionEvent> get interruptions;
  Stream<void> get outputLost;
  Stream<AudioDevicesChangedEvent> get deviceChanges;

  /// 是否支持系统应用音频会话音量 / 静音同步（Windows WASAPI 会话、
  /// Linux PulseAudio / PipeWire-pulse sink-input）。移动端 / macOS / no-op 为
  /// false：播放层继续只走播放器音量路径。
  bool get supportsAppVolume;

  /// 当前是否已挂接到本进程的应用音频会话（会话存在且可控）。
  bool get appVolumeAttached;

  /// 挂接状态变化（true 挂接 / false 断开 / 会话重建）。
  Stream<bool> get appVolumeAttachedChanges;

  /// 系统混音器改动本应用会话音量 / 静音时发出（不含自写回声）。
  Stream<AppVolumeState> get appVolumeChanges;

  /// 写应用会话音量（0..1）与静音；未挂接时端口应记住目标，等新会话出现
  /// 时重放。返回是否真正写入成功（平台通道不可用 / 原生拒绝 / 进程写入
  /// 失败时为 false）；失败静默，由播放服务回退播放器音量并等待重试。
  Future<bool> setAppVolume(double volume);
  Future<bool> setAppMuted(bool muted);

  /// 建立平台连接（移动端解析 `AudioSession` 单例）。幂等、失败只记日志。
  Future<void> start();

  Future<void> configure(AudioSessionConfiguration configuration);

  /// 请求音频会话 / 焦点；返回是否拿到（iOS `setActive`、Android 焦点请求）。
  Future<bool> activate();

  /// 释放会话 / 放弃焦点；[notifyOthers] 在 iOS 上通知其他应用可以恢复。
  Future<void> deactivate({required bool notifyOthers});

  Future<void> dispose();
}

/// 桌面 / 测试用 no-op 端口：不配置、不激活、不产生事件。
class NoopPlatformAudioPort implements PlatformAudioPort {
  const NoopPlatformAudioPort();

  @override
  bool get supported => false;

  @override
  bool get emitsOutputLost => false;

  @override
  Stream<AudioInterruptionEvent> get interruptions => const Stream.empty();

  @override
  Stream<void> get outputLost => const Stream.empty();

  @override
  Stream<AudioDevicesChangedEvent> get deviceChanges => const Stream.empty();

  @override
  bool get supportsAppVolume => false;

  @override
  bool get appVolumeAttached => false;

  @override
  Stream<bool> get appVolumeAttachedChanges => const Stream.empty();

  @override
  Stream<AppVolumeState> get appVolumeChanges => const Stream.empty();

  @override
  Future<bool> setAppVolume(double volume) async => false;

  @override
  Future<bool> setAppMuted(bool muted) async => false;

  @override
  Future<void> start() async {}

  @override
  Future<void> configure(AudioSessionConfiguration configuration) async {}

  @override
  Future<bool> activate() async => true;

  @override
  Future<void> deactivate({required bool notifyOthers}) async {}

  @override
  Future<void> dispose() async {}
}

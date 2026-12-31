/// LX 音源脚本自动更新偏好：检查频率 / 静默应用。
///
/// 这些键是设备本地事实（不同设备可以不同，也不进备份），因此只经
/// [DeviceSettings] 读写，不登记进 `SettingsRegistry`。状态以只读快照 +
/// 变更信号暴露（ADR-0041「启动期状态对象」）。
library;

import 'package:flutter/foundation.dart';

import '../data/settings/device_settings.dart';
import '../data/settings/device_settings_keys.dart';
import '../domain/models/source_script.dart';
import '../utils/snapshot_source.dart';

/// 音源自动更新偏好的不可变快照。
@immutable
class SourceUpdateSettings {
  const SourceUpdateSettings({required this.policy, required this.silent});

  final SourceUpdatePolicy policy;

  /// 检查到新版后直接应用（只对声明了 updateUrl 的脚本生效）。
  final bool silent;
}

class SourceUpdatePreferences implements SnapshotSource<SourceUpdateSettings> {
  /// [settings] 仅测试注入；生产构造自己的设备本地入口。
  SourceUpdatePreferences({DeviceSettings? settings})
    : _settings = settings ?? DeviceSettings();

  static const String keyPolicy = kSourceUpdatePolicyKeyName;
  static const String keySilent = kSourceUpdateSilentKeyName;

  static const SourceUpdatePolicy defaultPolicy = SourceUpdatePolicy.never;
  static const bool defaultSilent = kDefaultSourceUpdateSilent;

  final DeviceSettings _settings;
  final SnapshotSignal _changes = SnapshotSignal();

  SourceUpdatePolicy _policy = defaultPolicy;
  bool _silent = defaultSilent;

  Future<void>? _ready;

  SourceUpdatePolicy get policy => _policy;

  bool get silent => _silent;

  @override
  SourceUpdateSettings get state =>
      SourceUpdateSettings(policy: _policy, silent: _silent);

  @override
  Listenable get changes => _changes;

  /// 懒加载完成信号；多次读取共用同一次加载，不依赖 `SourceManager.init`
  /// 的调用时机（组合根与页面都可以直接等它）。
  Future<void> get ready => _ready ??= _load();

  Future<void> _load() async {
    try {
      _policy = SourceUpdatePolicy.fromWire(
        await _settings.read(kSourceUpdatePolicyKey),
      );
      _silent = await _settings.read(kSourceUpdateSilentKey);
    } catch (_) {
      // 存储不可用按默认值处理，不阻塞启动或自动检查。
    }
  }

  Future<void> setPolicy(SourceUpdatePolicy value) async {
    await ready;
    if (_policy == value) return;
    _policy = value;
    _changes.notify();
    await _persist(
      () => _settings.write(kSourceUpdatePolicyKey, value.wireName),
    );
  }

  Future<void> setSilent(bool value) async {
    await ready;
    if (_silent == value) return;
    _silent = value;
    _changes.notify();
    await _persist(() => _settings.write(kSourceUpdateSilentKey, value));
  }

  /// 写入失败吞掉：内存状态已生效，存储不可用不打断交互。
  Future<void> _persist(Future<void> Function() write) async {
    try {
      await write();
    } catch (_) {}
  }
}

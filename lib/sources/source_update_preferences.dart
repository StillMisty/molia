/// LX 音源脚本自动更新偏好：检查频率 / 静默应用 / 上次检查时间。
///
/// 这些键是设备本地事实（不同设备可以不同，也不进备份），因此只经
/// [DeviceSettings] 读写，不登记进 `SettingsRegistry`。状态以只读快照 +
/// 变更信号暴露（ADR-0041「启动期状态对象」），首次读取时把旧版应用更新
/// 开关一次性迁移成音源检查频率。
library;

import 'package:flutter/foundation.dart';

import '../data/settings/device_settings.dart';
import '../data/settings/device_settings_keys.dart';
import '../domain/models/source_script.dart';
import '../utils/snapshot_source.dart';

/// 音源自动更新偏好的不可变快照。
@immutable
class SourceUpdateSettings {
  const SourceUpdateSettings({
    required this.policy,
    required this.silent,
    required this.lastCheckedAt,
  });

  final SourceUpdatePolicy policy;

  /// 检查到新版后直接应用（只对声明了 updateUrl 的脚本生效）。
  final bool silent;

  /// 上次批量检查完成时间；null 表示本机还没有检查过。
  final DateTime? lastCheckedAt;
}

class SourceUpdatePreferences implements SnapshotSource<SourceUpdateSettings> {
  /// [settings] 仅测试注入；生产构造自己的设备本地入口。
  SourceUpdatePreferences({DeviceSettings? settings})
    : _settings = settings ?? DeviceSettings();

  static const String keyPolicy = kSourceUpdatePolicyKeyName;
  static const String keySilent = kSourceUpdateSilentKeyName;
  static const String keyLastCheckAt = kSourceUpdateLastCheckAtKeyName;

  static const SourceUpdatePolicy defaultPolicy = SourceUpdatePolicy.never;
  static const bool defaultSilent = kDefaultSourceUpdateSilent;

  final DeviceSettings _settings;
  final SnapshotSignal _changes = SnapshotSignal();

  SourceUpdatePolicy _policy = defaultPolicy;
  bool _silent = defaultSilent;
  DateTime? _lastCheckedAt;

  Future<void>? _ready;

  SourceUpdatePolicy get policy => _policy;

  bool get silent => _silent;

  DateTime? get lastCheckedAt => _lastCheckedAt;

  @override
  SourceUpdateSettings get state => SourceUpdateSettings(
    policy: _policy,
    silent: _silent,
    lastCheckedAt: _lastCheckedAt,
  );

  @override
  Listenable get changes => _changes;

  /// 懒加载完成信号；多次读取共用同一次加载，不依赖 `SourceManager.init`
  /// 的调用时机（组合根与页面都可以直接等它）。
  Future<void> get ready => _ready ??= _load();

  Future<void> _load() async {
    try {
      final storedPolicy = await _settings.readIfPresent(
        kSourceUpdatePolicyKey,
      );
      if (storedPolicy == null) {
        _policy = await _migratePolicy();
        // 一次性迁移：写回后旧版应用更新开关不再影响音源检查。
        await _settings.write(kSourceUpdatePolicyKey, _policy.wireName);
      } else {
        _policy = SourceUpdatePolicy.fromWire(storedPolicy);
      }
      _silent = await _settings.read(kSourceUpdateSilentKey);
      final lastCheck = await _settings.read(kSourceUpdateLastCheckAtKey);
      _lastCheckedAt = lastCheck <= 0
          ? null
          : DateTime.fromMillisecondsSinceEpoch(lastCheck);
    } catch (_) {
      // 存储不可用按默认值处理，不阻塞启动或自动检查排期。
    }
  }

  /// 旧版没有独立的音源开关，沿用应用更新自动检查的选择作为初始值。
  ///
  /// 新键只要存在就以它为准（显式 false 也是用户决定），不能因为读成
  /// false 又回落到旧版单开关，否则用户关掉的音源检查会被重新打开。
  Future<SourceUpdatePolicy> _migratePolicy() async {
    final startup = await _settings.readIfPresent(kUpdateCheckOnStartupKey);
    final daily = await _settings.readIfPresent(kUpdateCheckDailyKey);
    if (startup != null || daily != null) {
      if (startup ?? false) return SourceUpdatePolicy.startup;
      if (daily ?? false) return SourceUpdatePolicy.daily;
      return SourceUpdatePolicy.never;
    }
    if (await _settings.read(kUpdateAutoCheckKey)) {
      return SourceUpdatePolicy.startup;
    }
    return SourceUpdatePolicy.never;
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

  /// 记录批量检查结束时间（失败也会记录：每日节流不应因此变成紧密重试）。
  Future<void> markChecked(DateTime at) async {
    await ready;
    _lastCheckedAt = at;
    await _persist(
      () => _settings.write(
        kSourceUpdateLastCheckAtKey,
        at.millisecondsSinceEpoch,
      ),
    );
  }

  /// 写入失败吞掉：内存状态已生效，存储不可用不打断交互。
  Future<void> _persist(Future<void> Function() write) async {
    try {
      await write();
    } catch (_) {}
  }
}

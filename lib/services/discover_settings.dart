import 'package:flutter/foundation.dart';

import '../data/settings/settings_access.dart';
import '../data/settings/settings_keys.dart';
import '../utils/snapshot_source.dart';

/// 热搜开关的不可变快照。
@immutable
class DiscoverSettingsState {
  const DiscoverSettingsState({
    required this.showHotSearches,
    required this.loaded,
  });

  /// 是否显示并使用热搜（默认开）。
  final bool showHotSearches;

  /// 首次偏好读取是否已完成；未完成前搜索侧不发热搜请求。
  final bool loaded;
}

/// 发现 / 搜索热搜偏好（设置 › 通用，**默认开**；跟人走）。
///
/// 关闭后完整停用热搜：不请求接口、不显示热搜块、不用热搜词生成建议和
/// 纠错；普通搜索完全不受影响。
///
/// 状态是只读快照 [state]，订阅面是 [changes]（ADR-0041「启动期状态对象」）。
class DiscoverSettings implements SnapshotSource<DiscoverSettingsState> {
  DiscoverSettings({required this._settings});

  final SettingsAccess _settings;
  final SnapshotSignal _changes = SnapshotSignal();

  bool _showHotSearches = kShowHotSearches.defaultValue;
  bool _loaded = false;
  int _generation = 0;
  bool _disposed = false;

  bool get showHotSearches => _showHotSearches;
  bool get loaded => _loaded;

  @override
  DiscoverSettingsState get state =>
      DiscoverSettingsState(showHotSearches: _showHotSearches, loaded: _loaded);

  @override
  Listenable get changes => _changes;

  /// 读取持久化值；首次失败或缺项回默认并标记就绪，已加载后的重载失败保留
  /// 当前值，不把用户已关闭的开关翻回默认开启。
  Future<void> init() async {
    final generation = ++_generation;
    var readFailed = false;
    var value = kShowHotSearches.defaultValue;
    try {
      value = await _settings.read(kShowHotSearches);
    } catch (_) {
      readFailed = true;
    }
    if (_disposed || generation != _generation) return;
    if (readFailed && _loaded) return;
    final changed = !_loaded || value != _showHotSearches;
    _showHotSearches = value;
    _loaded = true;
    if (changed) _changes.notify();
  }

  /// 远端同步应用后的重载（组合根挂载 SettingsModule 时绑定）。
  ///
  /// 每次重载开启新一代读取，旧的在途读取晚到时不会覆盖新结果。
  Future<void> reload() => init();

  Future<void> setShowHotSearches(bool value) async {
    if (_loaded && _showHotSearches == value) return;
    _generation++;
    _showHotSearches = value;
    _loaded = true;
    if (!_disposed) _changes.notify();
    try {
      await _settings.write(kShowHotSearches, value);
    } catch (_) {}
  }

  /// 测试隔离用：让在途读取失效；生产实例随 AppRuntime 存活到进程结束。
  @visibleForTesting
  void dispose() {
    _disposed = true;
    _generation++;
  }
}

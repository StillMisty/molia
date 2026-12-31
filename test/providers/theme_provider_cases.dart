import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:molia/data/settings/settings_key.dart';
import 'package:molia/data/settings/settings_keys.dart';
import 'package:molia/data/settings/settings_registry.dart';
import 'package:molia/providers/theme_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/provider_test_scope.dart';

/// 只给主题模块使用的可控设置面：按 key 闸门挂起在途读盘。
class _ControlledThemeRegistry extends SettingsRegistry {
  _ControlledThemeRegistry() : super(keys: ThemeProvider.settingsKeys);

  final Map<String, Object?> values = {};
  final Map<String, Completer<void>> gates = {};

  @override
  Future<T> read<T extends Object?>(SettingsKey<T> key) async {
    final gate = gates[key.name];
    if (gate != null) {
      gates.remove(key.name);
      await gate.future;
    }
    return (values.containsKey(key.name) ? values[key.name] : key.defaultValue)
        as T;
  }

  @override
  Future<bool> contains(SettingsKey<Object?> key) async =>
      values.containsKey(key.name);

  @override
  Future<void> write<T extends Object?>(SettingsKey<T> key, T value) async {
    values[key.name] = value;
  }

  @override
  Future<void> clear(SettingsKey<Object?> key) async {
    values.remove(key.name);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('在途 reload 不覆盖用户刚改的主题设置', () async {
    SharedPreferences.setMockInitialValues({});
    final registry = _ControlledThemeRegistry()
      ..values[kThemeMode.name] = 'dark';
    final scope = ProviderTestScope(registry: registry);
    final theme = scope.container.read(themeProvider.notifier);
    await theme.preferencesReady;
    expect(scope.container.read(themeProvider).themeMode, ThemeMode.dark);

    final gate = Completer<void>();
    registry.gates[kThemeMode.name] = gate;
    // 远端应用后重新读盘：停在 dark 读取期间，用户改成 light。
    final reload = theme.reloadFromPreferences();
    await theme.setThemeMode(ThemeMode.light);
    expect(scope.container.read(themeProvider).themeMode, ThemeMode.light);

    gate.complete();
    await reload;
    expect(
      scope.container.read(themeProvider).themeMode,
      ThemeMode.light,
      reason: '旧 reload 返回时不得覆盖用户刚做的选择',
    );
  });
}

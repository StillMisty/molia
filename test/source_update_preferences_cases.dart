import 'package:flutter_test/flutter_test.dart';
import 'package:molia/data/settings/device_settings.dart';
import 'package:molia/data/settings/device_settings_keys.dart';
import 'package:molia/domain/models/source_script.dart';
import 'package:molia/sources/source_update_preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 音源自动更新偏好：默认值 / 当前键读取 / 未知值回退 / 读写。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('默认值：不自动检查、不静默，缺键不写回', () async {
    final preferences = SourceUpdatePreferences();

    await preferences.ready;
    expect(preferences.policy, SourceUpdatePolicy.never);
    expect(preferences.silent, isFalse);

    final raw = await SharedPreferences.getInstance();
    expect(raw.getString(kSourceUpdatePolicyKeyName), isNull);
  });

  test('只读取当前策略键；应用更新开关不再影响音源检查频率', () async {
    SharedPreferences.setMockInitialValues({
      kUpdateCheckOnStartupKeyName: true,
    });
    final preferences = SourceUpdatePreferences();
    await preferences.ready;
    expect(preferences.policy, SourceUpdatePolicy.never);
    final raw = await SharedPreferences.getInstance();
    expect(raw.getString(kSourceUpdatePolicyKeyName), isNull);

    SharedPreferences.setMockInitialValues({
      kSourceUpdatePolicyKeyName: SourceUpdatePolicy.startup.wireName,
    });
    final stored = SourceUpdatePreferences();
    await stored.ready;
    expect(stored.policy, SourceUpdatePolicy.startup);
  });

  test('旧版 wire 值 daily 不再兼容，按未知值回退「不检查」', () async {
    for (final value in ['daily', 'weekly']) {
      SharedPreferences.setMockInitialValues({
        kSourceUpdatePolicyKeyName: value,
      });
      final preferences = SourceUpdatePreferences();

      await preferences.ready;
      expect(preferences.policy, SourceUpdatePolicy.never, reason: value);
      expect(SourceUpdatePolicy.fromWire(value), SourceUpdatePolicy.never);
    }
  });

  test('setPolicy / setSilent 立即生效并持久化，读入新实例', () async {
    final preferences = SourceUpdatePreferences();
    var notifications = 0;
    preferences.changes.addListener(() => notifications++);

    await preferences.setPolicy(SourceUpdatePolicy.startup);
    expect(preferences.policy, SourceUpdatePolicy.startup);
    expect(notifications, 1);

    await preferences.setPolicy(SourceUpdatePolicy.startup);
    expect(notifications, 1, reason: '未变化不通知');

    await preferences.setSilent(true);
    expect(preferences.silent, isTrue);
    expect(notifications, 2);

    final reloaded = SourceUpdatePreferences();
    await reloaded.ready;
    expect(reloaded.policy, SourceUpdatePolicy.startup);
    expect(reloaded.silent, isTrue);
  });

  test('存储不可用：读按默认值，写失败不抛且保留内存值', () async {
    final preferences = SourceUpdatePreferences(
      settings: DeviceSettings.withOpener(
        () async => throw StateError('no store'),
      ),
    );

    await preferences.ready;
    expect(preferences.policy, SourceUpdatePolicy.never);
    expect(preferences.silent, isFalse);

    await preferences.setPolicy(SourceUpdatePolicy.startup);
    await preferences.setSilent(true);

    expect(preferences.policy, SourceUpdatePolicy.startup);
    expect(preferences.silent, isTrue);
  });
}

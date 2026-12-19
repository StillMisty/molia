import 'package:flutter_test/flutter_test.dart';
import 'package:molia/data/settings/device_settings.dart';
import 'package:molia/data/settings/device_settings_keys.dart';
import 'package:molia/domain/models/source_script.dart';
import 'package:molia/sources/source_update_preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 音源自动更新偏好：默认值 / 旧开关迁移 / 未知值回退 / 读写。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('默认值：不自动检查、不静默，并写回迁移结果', () async {
    final preferences = SourceUpdatePreferences();

    await preferences.ready;
    expect(preferences.policy, SourceUpdatePolicy.never);
    expect(preferences.silent, isFalse);

    final raw = await SharedPreferences.getInstance();
    expect(
      raw.getString(kSourceUpdatePolicyKeyName),
      SourceUpdatePolicy.never.wireName,
    );
  });

  test('旧应用更新开关一次性迁移成检查频率', () async {
    const legacyDaily = SourceUpdatePreferences.legacyUpdateCheckDailyKey;
    final cases = <(Map<String, Object>, SourceUpdatePolicy)>[
      ({kUpdateCheckOnStartupKeyName: true}, SourceUpdatePolicy.startup),
      ({legacyDaily: true}, SourceUpdatePolicy.startup),
      ({kUpdateAutoCheckKeyName: true}, SourceUpdatePolicy.startup),
      (
        {
          kUpdateCheckOnStartupKeyName: false,
          legacyDaily: false,
          kUpdateAutoCheckKeyName: true,
        },
        SourceUpdatePolicy.never,
      ),
      (
        {legacyDaily: false, kUpdateAutoCheckKeyName: true},
        SourceUpdatePolicy.never,
      ),
      (
        {kUpdateCheckOnStartupKeyName: false, legacyDaily: true},
        SourceUpdatePolicy.startup,
      ),
      (<String, Object>{}, SourceUpdatePolicy.never),
    ];

    for (final (legacy, expected) in cases) {
      SharedPreferences.setMockInitialValues(legacy);
      final preferences = SourceUpdatePreferences();
      await preferences.ready;
      expect(preferences.policy, expected, reason: '$legacy');
      final raw = await SharedPreferences.getInstance();
      expect(raw.getString(kSourceUpdatePolicyKeyName), expected.wireName);
    }
  });

  test('迁移写回后旧开关变化不再影响音源频率', () async {
    SharedPreferences.setMockInitialValues({
      kUpdateCheckOnStartupKeyName: true,
    });
    final first = SourceUpdatePreferences();
    await first.ready;
    expect(first.policy, SourceUpdatePolicy.startup);

    final raw = await SharedPreferences.getInstance();
    await raw.setBool(kUpdateCheckOnStartupKeyName, false);
    await raw.setBool(SourceUpdatePreferences.legacyUpdateCheckDailyKey, true);

    final second = SourceUpdatePreferences();
    await second.ready;
    expect(second.policy, SourceUpdatePolicy.startup);
  });

  test('旧版已持久化的「每日」归一化为「每次启动」并写回', () async {
    SharedPreferences.setMockInitialValues({
      kSourceUpdatePolicyKeyName: 'daily',
    });
    final preferences = SourceUpdatePreferences();

    await preferences.ready;
    expect(preferences.policy, SourceUpdatePolicy.startup);
    final raw = await SharedPreferences.getInstance();
    expect(raw.getString(kSourceUpdatePolicyKeyName), 'startup');
  });

  test('未知 wire 值回退「不检查」', () async {
    SharedPreferences.setMockInitialValues({
      kSourceUpdatePolicyKeyName: 'weekly',
    });
    final preferences = SourceUpdatePreferences();

    await preferences.ready;
    expect(preferences.policy, SourceUpdatePolicy.never);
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

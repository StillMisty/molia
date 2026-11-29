import 'package:flutter_test/flutter_test.dart';
import 'package:molia/data/settings/device_settings.dart';
import 'package:molia/data/settings/device_settings_keys.dart';
import 'package:molia/domain/models/source_script.dart';
import 'package:molia/sources/source_update_preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 音源自动更新偏好：默认值 / 旧开关迁移 / 未知值回退 / 读写 / 检查时间。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('默认值：不自动检查、不静默，并写回迁移结果', () async {
    final preferences = SourceUpdatePreferences();

    await preferences.ready;
    expect(preferences.policy, SourceUpdatePolicy.never);
    expect(preferences.silent, isFalse);
    expect(preferences.lastCheckedAt, isNull);

    final raw = await SharedPreferences.getInstance();
    expect(
      raw.getString(kSourceUpdatePolicyKeyName),
      SourceUpdatePolicy.never.wireName,
    );
  });

  test('旧应用更新开关一次性迁移成检查频率', () async {
    final cases = <(Map<String, Object>, SourceUpdatePolicy)>[
      ({kUpdateCheckOnStartupKeyName: true}, SourceUpdatePolicy.startup),
      ({kUpdateCheckDailyKeyName: true}, SourceUpdatePolicy.daily),
      ({kUpdateAutoCheckKeyName: true}, SourceUpdatePolicy.startup),
      (
        {
          kUpdateCheckOnStartupKeyName: false,
          kUpdateCheckDailyKeyName: false,
          kUpdateAutoCheckKeyName: true,
        },
        SourceUpdatePolicy.never,
      ),
      (
        {kUpdateCheckDailyKeyName: false, kUpdateAutoCheckKeyName: true},
        SourceUpdatePolicy.never,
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
    await raw.setBool(kUpdateCheckDailyKeyName, true);

    final second = SourceUpdatePreferences();
    await second.ready;
    expect(second.policy, SourceUpdatePolicy.startup);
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

    await preferences.setPolicy(SourceUpdatePolicy.daily);
    expect(preferences.policy, SourceUpdatePolicy.daily);
    expect(notifications, 1);

    await preferences.setPolicy(SourceUpdatePolicy.daily);
    expect(notifications, 1, reason: '未变化不通知');

    await preferences.setSilent(true);
    expect(preferences.silent, isTrue);
    expect(notifications, 2);

    final reloaded = SourceUpdatePreferences();
    await reloaded.ready;
    expect(reloaded.policy, SourceUpdatePolicy.daily);
    expect(reloaded.silent, isTrue);
  });

  test('lastCheckedAt：记录毫秒时间戳并可跨实例读取', () async {
    final preferences = SourceUpdatePreferences();
    final checkedAt = DateTime.fromMillisecondsSinceEpoch(1700000000000);

    await preferences.markChecked(checkedAt);
    expect(preferences.lastCheckedAt, checkedAt);

    final raw = await SharedPreferences.getInstance();
    expect(
      raw.getInt(kSourceUpdateLastCheckAtKeyName),
      checkedAt.millisecondsSinceEpoch,
    );

    final reloaded = SourceUpdatePreferences();
    await reloaded.ready;
    expect(reloaded.lastCheckedAt, checkedAt);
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
    await preferences.markChecked(DateTime(2026, 1, 1));

    expect(preferences.policy, SourceUpdatePolicy.startup);
    expect(preferences.silent, isTrue);
    expect(preferences.lastCheckedAt, DateTime(2026, 1, 1));
  });
}

/// NavProvider 启动首页契约：默认值、持久化往返、显示/隐藏锁定、
/// 「同步隐藏存储首页」不一致态的兜底，以及生产作用域（按键收窄的
/// `SettingsScope`）下偏好能完整加载与写回。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:molia/data/settings/device_settings_keys.dart';
import 'package:molia/data/settings/settings_keys.dart';
import 'package:molia/domain/models/device_sync.dart';
import 'package:molia/providers/nav_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/provider_test_scope.dart';
import '../support/settings_test_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  /// 按真实注册表构造并等待偏好加载。
  Future<NavProvider> buildProvider() async {
    final scope = ProviderTestScope(
      registry: testSettingsRegistry(
        preferences: await SharedPreferences.getInstance(),
      ),
    );
    final nav = scope.container.read(navProvider.notifier);
    await nav.preferencesReady;
    return nav;
  }

  /// 生产装配：provider 在 build 内按 NavProvider.settingsKeys 挂载作用域。
  Future<NavProvider> buildScopedProvider() => buildProvider();

  test('生产作用域：上次页面记录与导航布局一起加载', () async {
    SharedPreferences.setMockInitialValues({
      kShellNavLayout.name: jsonEncode({
        'order': ['favorites', 'library', 'nowPlaying'],
        'hidden': <String>[],
        'home': ShellDestination.favorites.name,
      }),
      kShellLastDestinationKeyName: ShellDestination.library.name,
    });
    final nav = await buildScopedProvider();

    expect(nav.order.first, ShellDestination.favorites);
    expect(nav.homeDestination, ShellDestination.favorites);
    expect(nav.startupDestination, ShellDestination.library);
  });

  test('生产作用域：关闭恢复写入登记键，重建后仍关闭', () async {
    final nav = await buildScopedProvider();
    await nav.setRestoreLastDestination(false);

    expect(nav.restoreLastDestination, isFalse);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(kShellRestoreLastDestination.name), isFalse);

    final reloaded = await buildScopedProvider();
    expect(reloaded.restoreLastDestination, isFalse);
  });

  test('默认启动首页：nowPlaying，有效值同值', () async {
    final nav = await buildProvider();

    expect(nav.homeDestination, ShellDestination.nowPlaying);
    expect(nav.effectiveHomeDestination, ShellDestination.nowPlaying);

    final snapshot = nav.state;
    expect(
      () => snapshot.order.add(ShellDestination.library),
      throwsUnsupportedError,
      reason: '快照顺序是只读副本',
    );
    expect(
      () => snapshot.hidden.add(ShellDestination.library),
      throwsUnsupportedError,
      reason: '快照隐藏集合是只读副本',
    );
  });

  test('设置启动首页：持久化往返（重建 provider 读回）', () async {
    final nav = await buildProvider();
    await nav.setHomeDestination(ShellDestination.library);

    expect(nav.homeDestination, ShellDestination.library);
    expect(nav.effectiveHomeDestination, ShellDestination.library);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getKeys(), {kShellNavLayout.name}, reason: '一次编辑只写一个键');
    expect(jsonDecode(prefs.getString(kShellNavLayout.name)!), {
      'order': ['library', 'nowPlaying', 'favorites'],
      'hidden': <String>[],
      'home': 'library',
    });

    final reloaded = await buildProvider();
    expect(reloaded.homeDestination, ShellDestination.library);
  });

  test('进入播放页显示歌词：默认开', () async {
    final nav = await buildProvider();

    expect(nav.showLyricsOnEnter, isTrue);
    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.getBool(kShellNowPlayingLyricsOnEnter.name),
      isNull,
      reason: '缺键回默认值，不写回',
    );
  });

  test('进入播放页显示歌词：关闭后持久化，重建 provider 读回', () async {
    final nav = await buildProvider();
    await nav.setShowLyricsOnEnter(false);

    expect(nav.showLyricsOnEnter, isFalse);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(kShellNowPlayingLyricsOnEnter.name), isFalse);

    final reloaded = await buildProvider();
    expect(reloaded.showLyricsOnEnter, isFalse);
    // 两项偏好各自一个键，互不覆盖。
    expect(prefs.getString(kShellNavLayout.name), isNull);
  });

  test('滚动隐藏底栏：默认关闭，开启后持久化并重建读回', () async {
    final nav = await buildProvider();
    expect(nav.hideBottomBarOnScroll, isFalse);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(kShellHideBottomBarOnScroll.name), isNull);

    await nav.setHideBottomBarOnScroll(true);
    expect(nav.hideBottomBarOnScroll, isTrue);
    expect(prefs.getBool(kShellHideBottomBarOnScroll.name), isTrue);

    final reloaded = await buildProvider();
    expect(reloaded.hideBottomBarOnScroll, isTrue);
    expect(kAllSettingsKeys, contains(kShellHideBottomBarOnScroll));
    expect(kShellHideBottomBarOnScroll.category, SyncCategory.settings);
  });

  test('恢复上次页面：默认开启，没有记录时按启动页落点', () async {
    final nav = await buildProvider();

    expect(nav.restoreLastDestination, isTrue);
    expect(nav.startupDestination, ShellDestination.nowPlaying);
    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.getString(kShellLastDestinationKeyName),
      isNull,
      reason: '没有切页就不写记录',
    );
  });

  test('记录切页：写入设备本地键，重建后从上次页面启动', () async {
    final nav = await buildProvider();
    await nav.recordLastDestination(ShellDestination.library);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(kShellLastDestinationKeyName), 'library');

    final reloaded = await buildProvider();
    expect(reloaded.startupDestination, ShellDestination.library);
  });

  test('关闭恢复：清记录、按启动页进入，之后切页不再记录', () async {
    final nav = await buildProvider();
    await nav.recordLastDestination(ShellDestination.favorites);
    await nav.setHomeDestination(ShellDestination.library);
    await nav.setRestoreLastDestination(false);

    expect(nav.restoreLastDestination, isFalse);
    expect(nav.startupDestination, ShellDestination.library);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(kShellLastDestinationKeyName), isNull);
    expect(prefs.getBool(kShellRestoreLastDestination.name), isFalse);

    await nav.recordLastDestination(ShellDestination.nowPlaying);
    expect(prefs.getString(kShellLastDestinationKeyName), isNull);

    // 重新开启：记录已清，仍按启动页落点，不会跳回很久以前的页面。
    await nav.setRestoreLastDestination(true);
    expect(nav.startupDestination, ShellDestination.library);
  });

  test('记录指向已隐藏页面：启动回退到有效启动页', () async {
    final layout = jsonEncode({
      'order': ['library', 'nowPlaying', 'favorites'],
      'hidden': [ShellDestination.library.name],
      'home': ShellDestination.favorites.name,
    });
    SharedPreferences.setMockInitialValues({
      kShellNavLayout.name: layout,
      kShellLastDestinationKeyName: ShellDestination.library.name,
    });
    final nav = await buildProvider();

    expect(nav.isVisible(ShellDestination.library), isFalse);
    expect(nav.startupDestination, ShellDestination.favorites);
  });

  test('记录损坏：未知名字当作没有记录', () async {
    SharedPreferences.setMockInitialValues({
      kShellLastDestinationKeyName: 'discover',
    });
    final nav = await buildProvider();

    expect(nav.startupDestination, nav.effectiveHomeDestination);
  });

  test('关闭恢复时隐藏启动首页被拒：返回 false、仍可见、不写 hidden', () async {
    final nav = await buildProvider();
    await nav.setRestoreLastDestination(false);

    final accepted = await nav.setVisible(ShellDestination.nowPlaying, false);

    expect(accepted, isFalse);
    expect(nav.isVisible(ShellDestination.nowPlaying), isTrue);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(kShellNavLayout.name), isNull);
  });

  test('恢复开启时允许隐藏启动首页：落点回退首个可见项', () async {
    final nav = await buildProvider();

    final accepted = await nav.setVisible(ShellDestination.nowPlaying, false);

    expect(accepted, isTrue);
    expect(nav.isVisible(ShellDestination.nowPlaying), isFalse);
    expect(nav.startupDestination, ShellDestination.library);
    expect(nav.startupDestination, nav.effectiveHomeDestination);
  });

  test('同步不一致：存储首页保持原值，有效首页回退首个可见项', () async {
    // 模拟同步推来的 hidden 隐藏了本机存储的启动首页。
    final layout = jsonEncode({
      'order': ['library', 'nowPlaying', 'favorites'],
      'hidden': [ShellDestination.nowPlaying.name],
      'home': ShellDestination.nowPlaying.name,
    });
    SharedPreferences.setMockInitialValues({kShellNavLayout.name: layout});
    final nav = await buildProvider();

    expect(nav.homeDestination, ShellDestination.nowPlaying);
    // 默认顺序 library 在前：兜底取第一个可见项。
    expect(nav.effectiveHomeDestination, ShellDestination.library);
    expect(nav.effectiveHomeDestination, nav.visibleDestinations.first);

    // 运行时不改写存储：写回会与同步应用互为触发造成回环。
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(kShellNavLayout.name), layout);

    // 出路：不一致态下仍可把存储首页重新显示（不被锁定堵死）。
    expect(await nav.setVisible(ShellDestination.nowPlaying, true), isTrue);
    expect(nav.isVisible(ShellDestination.nowPlaying), isTrue);
  });

  test('统一启动选择投影到两个既有键，不新增存储键', () async {
    final nav = await buildProvider();
    await nav.recordLastDestination(ShellDestination.favorites);

    await nav.setStartupDestination(ShellDestination.library);
    expect(nav.restoreLastDestination, isFalse);
    expect(nav.homeDestination, ShellDestination.library);
    expect(nav.startupDestination, ShellDestination.library);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(kShellRestoreLastDestination.name), isFalse);
    expect(prefs.getString(kShellLastDestinationKeyName), isNull);
    expect(jsonDecode(prefs.getString(kShellNavLayout.name)!), {
      'order': ['library', 'nowPlaying', 'favorites'],
      'hidden': <String>[],
      'home': 'library',
    });

    await nav.setStartupDestination(null);
    expect(nav.restoreLastDestination, isTrue);
    expect(nav.homeDestination, ShellDestination.library);
    expect(prefs.getBool(kShellRestoreLastDestination.name), isTrue);
  });

  test('隐藏存储首页不可选；统一选择规范化写回可见兜底页', () async {
    final layout = jsonEncode({
      'order': ['library', 'nowPlaying', 'favorites'],
      'hidden': [ShellDestination.nowPlaying.name],
      'home': ShellDestination.nowPlaying.name,
    });
    SharedPreferences.setMockInitialValues({kShellNavLayout.name: layout});
    final nav = await buildProvider();
    await nav.setRestoreLastDestination(false);
    expect(nav.effectiveHomeDestination, ShellDestination.library);

    // 隐藏页不可作为启动选择，选它被忽略。
    await nav.setStartupDestination(ShellDestination.nowPlaying);
    expect(nav.homeDestination, ShellDestination.nowPlaying);
    expect(nav.restoreLastDestination, isFalse);

    // 选择可见兜底页时规范化写回布局。
    await nav.setStartupDestination(ShellDestination.library);
    expect(nav.homeDestination, ShellDestination.library);
    final prefs = await SharedPreferences.getInstance();
    expect(jsonDecode(prefs.getString(kShellNavLayout.name)!), {
      'order': ['library', 'nowPlaying', 'favorites'],
      'hidden': [ShellDestination.nowPlaying.name],
      'home': 'library',
    });
  });

  test('旧版三键只读兜底：恢复定制但不迁移写', () async {
    SharedPreferences.setMockInitialValues({
      kShellNavOrder.name: [
        ShellDestination.favorites.name,
        ShellDestination.library.name,
        ShellDestination.nowPlaying.name,
      ],
      kShellNavHidden.name: [ShellDestination.library.name],
      kShellHomeDestination.name: ShellDestination.favorites.name,
    });
    final nav = await buildProvider();

    expect(nav.order, [
      ShellDestination.favorites,
      ShellDestination.library,
      ShellDestination.nowPlaying,
    ]);
    expect(nav.isVisible(ShellDestination.library), isFalse);
    expect(nav.homeDestination, ShellDestination.favorites);

    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.getString(kShellNavLayout.name),
      isNull,
      reason: '只读兜底不迁移写；下次编辑才写新键',
    );
  });
}

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:molia/domain/models/source.dart';
import 'package:molia/l10n/app_localizations.dart';
import 'package:molia/pages/onboarding_flow.dart';
import 'package:molia/providers/sources_provider.dart';
import 'package:molia/services/data_saver_service.dart';
import 'package:molia/services/onboarding_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_sources_backend.dart';
import '../support/perf_app_harness.dart';
import '../support/provider_test_scope.dart';

const List<SourceDescriptor> _onboardingChannels = [
  SourceDescriptor(key: 'kw', displayName: '酷我音乐', kind: SourceKind.builtin),
  SourceDescriptor(key: 'tx', displayName: 'QQ 音乐', kind: SourceKind.builtin),
];

class _FakeDataSaver extends DataSaverService {
  final List<bool> calls = [];

  @override
  Future<void> setEnabled(bool value) async {
    calls.add(value);
    await super.setEnabled(value);
  }
}

class _NoNetworkOverrides extends HttpOverrides {
  int calls = 0;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    calls++;
    throw StateError('onboarding 不应发起网络请求');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeSourcesBackend sourcesBackend;
  late SourcesProvider sources;
  late _FakeDataSaver dataSaver;
  late int finished;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    // 进程内完成态不跨用例：每个用例都从「未完成」开始。
    OnboardingStore.resetSessionForTest();
    sourcesBackend = FakeSourcesBackend(
      initialized: false,
      channels: _onboardingChannels,
    );
    sources = SourcesProvider(sourcesBackend);
    dataSaver = _FakeDataSaver();
    finished = 0;
  });

  tearDown(() {
    sources.dispose();
    sourcesBackend.dispose();
    dataSaver.dispose();
  });

  Future<void> pump(
    WidgetTester tester, {
    double textScale = 1.0,
    bool disableAnimations = false,
  }) async {
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final scope = ProviderTestScope();
    scope.put<SourcesProvider>(sources);
    scope.put<DataSaverService>(dataSaver);
    await tester.pumpWidget(
      scope.wrap(
        M3EMaterialApp(
          data: M3EThemeData.fromMaterial(ThemeData.light()),
          theme: ThemeData.light(),
          locale: const Locale('zh'),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          supportedLocales: const [Locale('zh')],
          home: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(disableAnimations: disableAnimations),
              child: OnboardingFlow(onFinished: () async => finished++),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('四屏可前进后退，跳过始终可见', (tester) async {
    await pump(tester);
    expect(find.text('音乐留在本机'), findsOneWidget);
    expect(find.textContaining('第三方音源脚本'), findsOneWidget);
    expect(find.byKey(const Key('onboardingSkip')), findsOneWidget);
    expect(find.byKey(const Key('onboardingBack')), findsNothing);

    await tester.tap(find.byKey(const Key('onboardingNext')));
    await tester.pump();
    expect(find.text('选择音源渠道'), findsOneWidget);
    expect(find.byKey(const Key('onboardingBack')), findsOneWidget);

    await tester.tap(find.byKey(const Key('onboardingNext')));
    await tester.pump();
    expect(find.text('音质与省流'), findsOneWidget);

    await tester.tap(find.byKey(const Key('onboardingNext')));
    await tester.pump();
    expect(find.text('可选功能'), findsOneWidget);
    expect(find.text('开始使用'), findsOneWidget);

    await tester.tap(find.byKey(const Key('onboardingBack')));
    await tester.pump();
    expect(find.text('音质与省流'), findsOneWidget);

    await tester.tap(find.byKey(const Key('onboardingSkip')));
    await tester.pump();
    expect(finished, 1);
  });

  testWidgets('系统返回：非首屏退回上一步，不直接退出应用', (tester) async {
    await pump(tester);
    expect(find.text('音乐留在本机'), findsOneWidget);

    await tester.tap(find.byKey(const Key('onboardingNext')));
    await tester.pump();
    expect(find.text('选择音源渠道'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(
      find.text('音乐留在本机'),
      findsOneWidget,
      reason: '步骤不是路由：系统返回应先退回上一步，而不是退出应用',
    );
  });

  testWidgets('渠道未就绪时禁用，就绪后绑定现有 provider', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('onboardingNext')));
    await tester.pump();

    expect(find.textContaining('正在准备渠道'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('onboardingChannel-kw')),
      findsNothing,
    );

    sourcesBackend.initialized = true;
    sourcesBackend.notifyListeners();
    await tester.pump();
    expect(
      find.byKey(const ValueKey<String>('onboardingChannel-kw')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<M3ESwitch>(
            find.byKey(const ValueKey<String>('onboardingChannel-kw')),
          )
          .value,
      isTrue,
    );

    await tester.tap(
      find.byKey(const ValueKey<String>('onboardingChannel-kw')),
    );
    await tester.pump();
    expect(sourcesBackend.channelCalls, [('kw', false)]);
  });

  testWidgets('音质与省流直接写现有服务，不镜像状态', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('onboardingNext')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('onboardingNext')));
    await tester.pump();

    await tester.tap(find.byKey(const Key('onboardingQuality')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('192K').last);
    await tester.pumpAndSettle();
    expect(sourcesBackend.qualityCalls, ['192k']);

    await tester.tap(find.byKey(const Key('onboardingDataSaver')));
    await tester.pump();
    expect(dataSaver.calls, [true]);
    expect(find.textContaining('仅在移动数据下生效'), findsOneWidget);
  });

  testWidgets('没有登录 / 密钥输入框', (tester) async {
    await pump(tester);
    for (var i = 0; i < 3; i++) {
      expect(find.byType(EditableText), findsNothing);
      await tester.tap(find.byKey(const Key('onboardingNext')));
      await tester.pump();
    }
    expect(find.byType(EditableText), findsNothing);
    expect(find.textContaining('不需要登录'), findsOneWidget);
  });

  testWidgets('200% 字号 + 减弱动效下四屏不溢出', (tester) async {
    await pump(tester, textScale: 2.0, disableAnimations: true);
    for (var i = 0; i < 4; i++) {
      expect(tester.takeException(), isNull);
      if (i < 3) {
        await tester.tap(find.byKey(const Key('onboardingNext')));
        await tester.pump();
      }
    }
  });

  testWidgets('短横屏 / 窄宽四屏不溢出，内容受最大宽度约束', (tester) async {
    for (final size in const [Size(800, 360), Size(222, 350)]) {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(const SizedBox.shrink());
      await pump(tester);
      for (var i = 0; i < 4; i++) {
        expect(tester.takeException(), isNull, reason: '$size 第 ${i + 1} 屏');
        if (i < 3) {
          await tester.tap(find.byKey(const Key('onboardingNext')));
          await tester.pump();
        }
      }
    }
  });

  testWidgets('壳层首次启动 → 跳过 → 下次启动不再出现，且全程零网络', (tester) async {
    final previous = HttpOverrides.current;
    final network = _NoNetworkOverrides();
    HttpOverrides.global = network;
    addTearDown(() => HttpOverrides.global = previous);

    await pumpPerfApp(
      tester,
      desktopShell: false,
      favoritesCount: 3,
      showOnboarding: true,
      waitForHome: false,
    );
    expect(find.text('音乐留在本机'), findsOneWidget);
    expect(find.byType(EditableText), findsNothing);
    expect(network.calls, 0);

    await tester.tap(find.byKey(const Key('onboardingSkip')));
    await waitForFinder(
      tester,
      find.text('Performance Track 0'),
      reason: '跳过后未进入壳层',
    );
    expect(find.text('音乐留在本机'), findsNothing);
    expect(network.calls, 0);
    expect(await OnboardingStore().isCompleted(), isTrue);

    HttpOverrides.global = previous;
    await pumpPerfApp(
      tester,
      desktopShell: false,
      favoritesCount: 3,
      showOnboarding: false,
      resetPreferences: false,
      waitForHome: false,
    );
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('音乐留在本机'), findsNothing);
    expect(
      find.byType(M3ENavigationBar).evaluate().isNotEmpty ||
          find.byType(M3ENavigationRail).evaluate().isNotEmpty,
      isTrue,
    );
  });

  testWidgets('壳层重建（托盘休眠恢复）不会重新出现引导', (tester) async {
    await pumpPerfApp(
      tester,
      desktopShell: false,
      favoritesCount: 3,
      showOnboarding: true,
      waitForHome: false,
    );
    await tester.tap(find.byKey(const Key('onboardingSkip')));
    await waitForFinder(
      tester,
      find.text('Performance Track 0'),
      reason: '跳过后未进入壳层',
    );

    // 托盘休眠会卸载整棵界面（TrayDormantGate），恢复时按启动时的
    // showOnboarding 重建壳层；完成态必须由进程级标记兜住，否则每次
    // 从托盘恢复都会重新引导。
    // 先卸掉整棵树，复现「卸载 → 重建」而不是保留旧 State。
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await pumpPerfApp(
      tester,
      desktopShell: false,
      favoritesCount: 3,
      showOnboarding: true,
      resetPreferences: false,
      waitForHome: false,
    );
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('音乐留在本机'), findsNothing);
    expect(find.byKey(const Key('onboardingSkip')), findsNothing);
  });

  test('完成标记持久化且设备本地', () async {
    final store = OnboardingStore();
    expect(await store.isCompleted(), isFalse);
    await store.markCompleted();
    expect(await OnboardingStore().isCompleted(), isTrue);
  });
}

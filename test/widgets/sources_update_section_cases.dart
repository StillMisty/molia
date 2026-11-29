import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:molia/domain/models/source_script.dart';
import 'package:molia/l10n/app_localizations.dart';
import 'package:molia/providers/sources_provider.dart';
import 'package:molia/widgets/sources/sources_update_section.dart';

import '../support/fake_sources_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeSourcesBackend backend;
  late SourcesProvider provider;

  setUp(() {
    backend = FakeSourcesBackend();
    provider = SourcesProvider(backend);
  });

  tearDown(() {
    provider.dispose();
    backend.dispose();
  });

  Future<void> pumpSection(
    WidgetTester tester, {
    double width = 900,
    SourceUpdatePolicy policy = SourceUpdatePolicy.never,
    bool silent = false,
  }) async {
    backend.sourceUpdatePolicy = policy;
    backend.sourceUpdateSilent = silent;
    tester.view.physicalSize = Size(width, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final l10n = lookupAppLocalizations(const Locale('zh'));
    await tester.pumpWidget(
      M3EMaterialApp(
        data: M3EThemeData.fromMaterial(ThemeData.light()),
        theme: ThemeData.light(),
        locale: const Locale('zh'),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        supportedLocales: const [Locale('zh')],
        home: Scaffold(
          body: SingleChildScrollView(
            child: SourcesUpdateSection(
              l10n: l10n,
              state: provider.state,
              controller: provider,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('三档检查频率各自回调', (tester) async {
    await pumpSection(tester, policy: SourceUpdatePolicy.never);

    await tester.tap(find.text('每日'));
    await tester.pumpAndSettle();
    expect(backend.sourceUpdatePolicyCalls, [SourceUpdatePolicy.daily]);

    await tester.tap(find.text('每次启动'));
    await tester.pumpAndSettle();
    expect(backend.sourceUpdatePolicyCalls, [
      SourceUpdatePolicy.daily,
      SourceUpdatePolicy.startup,
    ]);
  });

  testWidgets('「不检查」时静默开关禁用，恢复检查后可用', (tester) async {
    await pumpSection(tester, policy: SourceUpdatePolicy.never);

    await tester.tap(find.byKey(const Key('sourcesAutoUpdateSilentSwitch')));
    await tester.pumpAndSettle();
    expect(backend.sourceUpdateSilentCalls, isEmpty);

    await pumpSection(tester, policy: SourceUpdatePolicy.daily);
    await tester.tap(find.byKey(const Key('sourcesAutoUpdateSilentSwitch')));
    await tester.pumpAndSettle();
    expect(backend.sourceUpdateSilentCalls, [true]);
  });

  testWidgets('360 宽不溢出', (tester) async {
    await pumpSection(
      tester,
      width: 360,
      policy: SourceUpdatePolicy.daily,
      silent: true,
    );

    expect(tester.takeException(), isNull);
  });
}

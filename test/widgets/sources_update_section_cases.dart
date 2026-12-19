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
  late AppLocalizations l10n;

  setUp(() {
    backend = FakeSourcesBackend();
    provider = SourcesProvider(backend);
    l10n = lookupAppLocalizations(const Locale('zh'));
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

  testWidgets('两档检查频率各自回调', (tester) async {
    await pumpSection(tester, policy: SourceUpdatePolicy.never);
    final row = find.byKey(const Key('sourcesAutoUpdatePolicy'));

    await tester.tap(row);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('settingsSelectOption-0')));
    await tester.pumpAndSettle();
    expect(backend.sourceUpdatePolicyCalls, [SourceUpdatePolicy.startup]);

    await tester.tap(row);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('settingsSelectOption-1')));
    await tester.pumpAndSettle();
    expect(backend.sourceUpdatePolicyCalls, [
      SourceUpdatePolicy.startup,
      SourceUpdatePolicy.never,
    ]);
  });

  testWidgets('「不检查」时静默开关禁用，恢复检查后可用', (tester) async {
    await pumpSection(tester, policy: SourceUpdatePolicy.never);

    await tester.tap(find.byKey(const Key('sourcesAutoUpdateSilentSwitch')));
    await tester.pumpAndSettle();
    expect(backend.sourceUpdateSilentCalls, isEmpty);

    await pumpSection(tester, policy: SourceUpdatePolicy.startup);
    await tester.tap(find.byKey(const Key('sourcesAutoUpdateSilentSwitch')));
    await tester.pumpAndSettle();
    expect(backend.sourceUpdateSilentCalls, [true]);
  });

  testWidgets('静默风险说明只在开启静默更新时显示', (tester) async {
    await pumpSection(
      tester,
      policy: SourceUpdatePolicy.startup,
      silent: false,
    );
    expect(find.text(l10n.sourcesAutoUpdateSilentHint), findsNothing);

    // 「不检查」但保留 silent=true 时也不展示（静默实际不会生效）。
    await pumpSection(tester, policy: SourceUpdatePolicy.never, silent: true);
    expect(find.text(l10n.sourcesAutoUpdateSilentHint), findsNothing);

    await pumpSection(tester, policy: SourceUpdatePolicy.startup, silent: true);
    expect(find.text(l10n.sourcesAutoUpdateSilentHint), findsOneWidget);
  });

  testWidgets('360 宽不溢出', (tester) async {
    await pumpSection(
      tester,
      width: 360,
      policy: SourceUpdatePolicy.startup,
      silent: true,
    );

    expect(find.text(l10n.sourcesAutoUpdateSilentHint), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

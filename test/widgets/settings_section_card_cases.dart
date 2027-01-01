import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:molia/l10n/app_localizations.dart';
import 'package:molia/widgets/app_section_header.dart';
import 'package:molia/widgets/card_list_surface.dart';
import 'package:molia/widgets/settings/settings_tiles.dart';

/// 条件行隐藏时不参与卡片形状计算：隐藏的末行不能让上一条可见行停留在
/// 「内行」4dp 圆角（卡片底部会看起来是断的）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> pumpCard(WidgetTester tester, {required bool reveal}) {
    return tester.pumpWidget(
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
          body: SettingsSectionCard(
            children: [
              SettingsSwitchTile(
                switchKey: const Key('firstRowSwitch'),
                icon: Icons.wifi_rounded,
                title: '第一行',
                subtitle: '',
                value: true,
                onChanged: (_) {},
              ),
              SettingsReveal(
                visible: reveal,
                child: SettingsSwitchTile(
                  switchKey: const Key('revealedRowSwitch'),
                  icon: Icons.image_rounded,
                  title: '条件行',
                  subtitle: '',
                  value: true,
                  onChanged: (_) {},
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  M3ECardPosition positionOf(WidgetTester tester, Key switchKey) {
    final surface = find.ancestor(
      of: find.byKey(switchKey),
      matching: find.byType(CardListSurface),
    );
    return tester.widget<CardListSurface>(surface.first).position;
  }

  testWidgets('隐藏的条件末行不计数：上一行按 single 画', (tester) async {
    await pumpCard(tester, reveal: false);
    await tester.pumpAndSettle();
    expect(
      positionOf(tester, const Key('firstRowSwitch')),
      M3ECardPosition.single,
    );
  });

  testWidgets('条件行可见时按 first / last 分段', (tester) async {
    await pumpCard(tester, reveal: true);
    await tester.pumpAndSettle();
    expect(
      positionOf(tester, const Key('firstRowSwitch')),
      M3ECardPosition.first,
    );
    expect(
      positionOf(tester, const Key('revealedRowSwitch')),
      M3ECardPosition.last,
    );
  });

  testWidgets('域卡图标把标题升级为强调分区标题，子页无图标保持紧凑', (tester) async {
    Future<AppSectionHeader> headerFor({required bool withIcon}) async {
      await tester.pumpWidget(
        M3EMaterialApp(
          data: M3EThemeData.fromMaterial(ThemeData.light()),
          theme: ThemeData.light(),
          home: Scaffold(
            body: SettingsSectionCard(
              title: '外观',
              icon: withIcon ? Icons.palette_rounded : null,
              children: const [SizedBox(height: 1)],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return tester.widget<AppSectionHeader>(find.byType(AppSectionHeader));
    }

    final strong = await headerFor(withIcon: true);
    expect(strong.icon, Icons.palette_rounded);
    expect(strong.role, AppSectionHeaderRole.section);

    final compact = await headerFor(withIcon: false);
    expect(compact.icon, isNull);
    expect(compact.role, AppSectionHeaderRole.settings);
  });

  testWidgets('设置行图标：中性项用低强调底，危险项用 error 成对色', (tester) async {
    await tester.pumpWidget(
      M3EMaterialApp(
        data: M3EThemeData.fromMaterial(ThemeData.light()),
        theme: ThemeData.light(),
        home: const Scaffold(
          body: Row(
            children: [
              SettingsTileIcon(
                key: Key('neutralIcon'),
                icon: Icons.tune_rounded,
              ),
              SettingsTileIcon(
                key: Key('destructiveIcon'),
                icon: Icons.delete_rounded,
                isDestructive: true,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final scheme = M3ETheme.of(
      tester.element(find.byKey(const Key('neutralIcon'))),
    ).colorScheme;
    final neutralBox = tester.widget<Container>(
      find.descendant(
        of: find.byKey(const Key('neutralIcon')),
        matching: find.byType(Container),
      ),
    );
    final neutralDecoration = neutralBox.decoration! as BoxDecoration;
    expect(neutralDecoration.color, scheme.surfaceContainerHigh);
    final neutralGlyph = tester.widget<Icon>(
      find.descendant(
        of: find.byKey(const Key('neutralIcon')),
        matching: find.byType(Icon),
      ),
    );
    expect(neutralGlyph.color, scheme.onSurfaceVariant);

    final destructiveBox = tester.widget<Container>(
      find.descendant(
        of: find.byKey(const Key('destructiveIcon')),
        matching: find.byType(Container),
      ),
    );
    final destructiveDecoration = destructiveBox.decoration! as BoxDecoration;
    expect(destructiveDecoration.color, scheme.errorContainer);
    final destructiveGlyph = tester.widget<Icon>(
      find.descendant(
        of: find.byKey(const Key('destructiveIcon')),
        matching: find.byType(Icon),
      ),
    );
    expect(destructiveGlyph.color, scheme.onErrorContainer);
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:molia/l10n/app_localizations.dart';
import 'package:molia/services/poster/poster_style_settings.dart';
import 'package:molia/widgets/poster_style_sheet.dart';
import 'package:molia/widgets/settings/tiles/settings_tiles_support.dart';

Widget _host(Widget child) {
  return M3EMaterialApp(
    locale: const Locale('zh'),
    localizationsDelegates: const [
      AppLocalizations.delegate,
      ...GlobalMaterialLocalizations.delegates,
    ],
    supportedLocales: const [Locale('zh')],
    data: M3EThemeData.fromMaterial(ThemeData.light()),
    theme: ThemeData.light(),
    home: Scaffold(body: child),
  );
}

void main() {
  testWidgets('样式弹层不承载保存 / 分享动作', (tester) async {
    await tester.pumpWidget(
      _host(
        PosterStyleSheet(
          fontLabel: '字体',
          fontValue: '跟随应用字体',
          onPickFont: () {},
          colorSource: PosterColorSource.appTheme,
          hasArtwork: false,
          onColorSourceChanged: (_) {},
          customColorLabel: '自定义色',
          customColorHex: '#2196F3',
          customColor: 0xFF2196F3,
          onPickCustomColor: () {},
          coverLabel: '封面',
          coverValue: '默认封面',
        ),
      ),
    );

    expect(find.text('分享'), findsNothing);
    expect(find.text('保存图片'), findsNothing);
  });

  testWidgets('取色来源走共享单选弹层，选中项带对勾且禁用项不可选', (tester) async {
    PosterColorSource? changed;
    await tester.pumpWidget(
      _host(
        PosterStyleSheet(
          fontLabel: '字体',
          fontValue: '跟随应用字体',
          onPickFont: () {},
          colorSource: PosterColorSource.appTheme,
          hasArtwork: false,
          onColorSourceChanged: (source) => changed = source,
          customColorLabel: '自定义色',
          customColorHex: '#2196F3',
          customColor: 0xFF2196F3,
          onPickCustomColor: () {},
          coverLabel: '封面',
          coverValue: '默认封面',
        ),
      ),
    );

    await tester.tap(find.byKey(const Key('posterStyleColorSource')));
    await tester.pumpAndSettle();
    final dialog = find.byType(M3EDialog);
    expect(dialog, findsOneWidget);
    expect(find.byType(SettingsSectionCard), findsOneWidget);
    final selected = find.byKey(const ValueKey('posterColorSourceOption-0'));
    expect(
      find.descendant(of: selected, matching: find.byIcon(Icons.check_rounded)),
      findsOneWidget,
    );

    // 无封面时「跟随封面」禁用，点按不改变选择。
    await tester.tap(find.byKey(const ValueKey('posterColorSourceOption-1')));
    await tester.pumpAndSettle();
    expect(changed, isNull);
    expect(find.byType(M3EDialog), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('posterColorSourceOption-2')));
    await tester.pumpAndSettle();
    expect(changed, PosterColorSource.custom);
    expect(find.byType(M3EDialog), findsNothing);
  });

  testWidgets('222×350 + 200% 字号样式弹层与选择弹层不溢出', (tester) async {
    tester.view.physicalSize = const Size(222, 350);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });
    await tester.pumpWidget(
      _host(
        PosterStyleSheet(
          fontLabel: '字体',
          fontValue: '跟随应用字体',
          onPickFont: () {},
          colorSource: PosterColorSource.custom,
          hasArtwork: true,
          onColorSourceChanged: (_) {},
          customColorLabel: '自定义色',
          customColorHex: '#2196F3',
          customColor: 0xFF2196F3,
          onPickCustomColor: () {},
          coverLabel: '封面',
          coverValue: '跟随歌曲',
        ),
      ),
    );
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const Key('posterStyleColorSource')));
    await tester.pumpAndSettle();
    expect(find.byType(M3EDialog), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

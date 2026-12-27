import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import 'package:molia/theme/app_semantic_colors.dart';
import 'package:molia/theme/app_spacing.dart';
import 'package:molia/theme/app_theme.dart';
import 'package:molia/theme/scheme_builder.dart';
import 'package:molia/widgets/app_card.dart';
import 'package:molia/widgets/app_inline_notice.dart';
import 'package:molia/widgets/app_metric_tile.dart';
import 'package:molia/widgets/app_page_padding.dart';
import 'package:molia/widgets/app_section_header.dart';
import 'package:molia/widgets/app_state_view.dart';
import 'package:molia/widgets/responsive.dart';
import 'package:molia/widgets/statistics/statistics_layout.dart';

ColorScheme _scheme([Brightness brightness = Brightness.light]) =>
    buildColorScheme(const Color(0xFF2196F3), brightness);

Future<void> _pumpHost(
  WidgetTester tester,
  Widget child, {
  Size size = const Size(360, 800),
  double textScale = 1,
  ColorScheme? scheme,
  bool reduceMotion = false,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final effectiveScheme = scheme ?? _scheme();
  final theme = buildAppThemeData(effectiveScheme);
  await tester.pumpWidget(
    M3EMaterialApp(
      data: buildM3EThemeData(theme),
      theme: theme,
      debugShowCheckedModeBanner: false,
      home: Builder(
        builder: (context) {
          final media = MediaQuery.of(context);
          return MediaQuery(
            data: media.copyWith(
              textScaler: TextScaler.linear(textScale),
              disableAnimations: reduceMotion,
            ),
            child: Scaffold(body: child),
          );
        },
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AppSpacing', () {
    test('间距 token 与 M3ESpacing.regular 对齐', () {
      const m3e = M3ESpacing.regular();
      expect(AppSpacing.xs, m3e.xs);
      expect(AppSpacing.sm, m3e.sm);
      expect(AppSpacing.md, m3e.md);
      expect(AppSpacing.lg, m3e.lg);
      expect(AppSpacing.xl, m3e.xl);
      expect(AppSpacing.xxl, m3e.xxl);
      expect(
        AppSpacing.symmetric(
          horizontal: AppSpacing.lg,
          vertical: AppSpacing.sm,
        ),
        const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      );
      expect(
        AppSpacing.fromLTRB(4, 8, 12, 16),
        const EdgeInsets.fromLTRB(4, 8, 12, 16),
      );
      expect(AppSpacing.all(16), const EdgeInsets.all(16));
      expect(
        AppSpacing.horizontal(12),
        const EdgeInsets.symmetric(horizontal: 12),
      );
      expect(AppSpacing.vertical(8), const EdgeInsets.symmetric(vertical: 8));
    });
  });

  group('appPagePadding', () {
    testWidgets('页面 padding 跟随响应式档位', (tester) async {
      late EdgeInsets narrow;
      await _pumpHost(
        tester,
        Builder(
          builder: (context) {
            narrow = appPagePadding(
              context,
              pageType: ResponsivePageType.detail,
              vertical: AppSpacing.sm,
            );
            return const SizedBox.shrink();
          },
        ),
        size: const Size(360, 800),
      );
      expect(narrow, const EdgeInsets.symmetric(horizontal: 16, vertical: 8));

      late double wide;
      await _pumpHost(
        tester,
        Builder(
          builder: (context) {
            wide = appPageHorizontalPadding(
              context,
              pageType: ResponsivePageType.detail,
            );
            return const SizedBox.shrink();
          },
        ),
        size: const Size(800, 800),
      );
      expect(wide, 24);
    });
  });

  group('AppCard / AppPanel / AppTapSurface', () {
    testWidgets('表面角色、内边距档位、variant 与主题圆角高程', (tester) async {
      final scheme = _scheme();
      final m3eCardTheme = buildM3EThemeData(buildAppThemeData(scheme))
          .cardTheme;
      await _pumpHost(
        tester,
        ListView(
          children: [
            for (final role in AppCardRole.values)
              AppCard(
                key: ValueKey(role),
                role: role,
                padding: AppCardPadding
                    .values[role.index % AppCardPadding.values.length],
                child: Text('$role'),
              ),
          ],
        ),
        size: const Size(360, 1400),
      );
      for (final role in AppCardRole.values) {
        final card = tester.widget<M3ECard>(
          find.descendant(
            of: find.byKey(ValueKey(role)),
            matching: find.byType(M3ECard),
          ),
        );
        expect(card.variant, M3ECardVariant.filled);
        expect(card.color, AppCard.backgroundColor(scheme, role));
        expect(card.borderRadius, m3eCardTheme.borderRadius);
        expect(
          card.elevation,
          m3eCardTheme.elevation(M3ECardVariant.filled, hovered: false),
        );
        final padding =
            AppCardPadding.values[role.index % AppCardPadding.values.length];
        expect(card.padding, EdgeInsets.all(padding.value));
      }
      expect(
        AppCard.backgroundColor(scheme, AppCardRole.primary),
        scheme.surfaceContainerHighest,
      );
      expect(
        AppCard.backgroundColor(scheme, AppCardRole.quiet),
        scheme.surfaceContainerLow,
      );
      expect(
        AppCard.backgroundColor(scheme, AppCardRole.accent),
        scheme.primaryContainer,
      );
      expect(
        AppCard.foregroundColor(scheme, AppCardRole.accent),
        scheme.onPrimaryContainer,
      );
    });

    testWidgets('paddingOverride 支持零内边距与不对称内边距', (tester) async {
      await _pumpHost(
        tester,
        ListView(
          children: [
            AppCard(
              key: const Key('zeroPadding'),
              paddingOverride: EdgeInsets.zero,
              child: const Text('零内边距'),
            ),
            AppCard(
              key: const Key('asymmetricPadding'),
              padding: AppCardPadding.hero,
              paddingOverride: const EdgeInsets.fromLTRB(16, 12, 14, 12),
              child: const Text('不对称内边距'),
            ),
          ],
        ),
      );
      M3ECard cardOf(String key) => tester.widget<M3ECard>(
        find.descendant(
          of: find.byKey(Key(key)),
          matching: find.byType(M3ECard),
        ),
      );
      expect(cardOf('zeroPadding').padding, EdgeInsets.zero);
      expect(
        cardOf('asymmetricPadding').padding,
        const EdgeInsets.fromLTRB(16, 12, 14, 12),
      );
      expect(
        cardOf('asymmetricPadding').padding,
        isNot(EdgeInsets.all(AppCardPadding.hero.value)),
      );
    });

    testWidgets('纯黑模式表面卡与面板自动补 outlineVariant 细边框', (tester) async {
      final pureBlack = applyPureBlackScheme(_scheme(Brightness.dark));
      await _pumpHost(
        tester,
        ListView(
          children: [
            AppCard(key: const Key('primary'), child: const Text('主卡')),
            AppCard(
              key: const Key('quiet'),
              role: AppCardRole.quiet,
              child: const Text('次级卡'),
            ),
            AppCard(
              key: const Key('accent'),
              role: AppCardRole.accent,
              child: const Text('强调卡'),
            ),
            AppPanel(key: const Key('panel'), child: const Text('面板')),
          ],
        ),
        scheme: pureBlack,
      );
      M3ECard cardOf(String key) => tester.widget<M3ECard>(
        find.descendant(
          of: find.byKey(Key(key)),
          matching: find.byType(M3ECard),
        ),
      );
      for (final key in const ['primary', 'quiet', 'panel']) {
        final border = cardOf(key).border;
        expect(border, isNotNull, reason: '$key 在纯黑下应有细边框');
        expect(border!.color, pureBlack.outlineVariant);
        expect(border.width, greaterThan(0));
      }
      expect(cardOf('accent').border, isNull);

      await _pumpHost(
        tester,
        AppCard(key: const Key('normal'), child: const Text('正常深色')),
        scheme: _scheme(Brightness.dark),
      );
      final normal = tester.widget<M3ECard>(
        find.descendant(
          of: find.byKey(const Key('normal')),
          matching: find.byType(M3ECard),
        ),
      );
      expect(normal.border, isNull);
    });

    testWidgets('点击动作与禁用态', (tester) async {
      var taps = 0;
      await _pumpHost(
        tester,
        Column(
          children: [
            AppCard(
              key: const Key('cardEnabled'),
              onPressed: () => taps++,
              child: const SizedBox(height: 48, child: Text('可点')),
            ),
            AppCard(
              key: const Key('cardDisabled'),
              enabled: false,
              onPressed: () => taps++,
              child: const SizedBox(height: 48, child: Text('禁用')),
            ),
          ],
        ),
      );
      await tester.tap(find.byKey(const Key('cardEnabled')));
      await tester.pump();
      expect(taps, 1);
      await tester.tap(find.byKey(const Key('cardDisabled')));
      await tester.pump();
      expect(taps, 1);
    });

    testWidgets('AppTapSurface 透明交互壳、尺寸与禁用态', (tester) async {
      var taps = 0;
      await _pumpHost(
        tester,
        Center(
          child: AppTapSurface(
            key: const Key('tap'),
            onPressed: () => taps++,
            size: 48,
            child: const SizedBox.expand(),
          ),
        ),
      );
      expect(tester.getSize(find.byKey(const Key('tap'))), const Size(48, 48));
      final card = tester.widget<M3ECard>(
        find.descendant(
          of: find.byKey(const Key('tap')),
          matching: find.byType(M3ECard),
        ),
      );
      expect(card.color, Colors.transparent);
      await tester.tap(find.byKey(const Key('tap')));
      await tester.pump();
      expect(taps, 1);

      await _pumpHost(
        tester,
        Center(
          child: AppTapSurface(
            key: const Key('tapDisabled'),
            enabled: false,
            onPressed: () => taps++,
            size: 48,
            child: const SizedBox.expand(),
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('tapDisabled')));
      await tester.pump();
      expect(taps, 1);
    });
  });

  group('AppSectionHeader', () {
    testWidgets('三种角色排版、caption / trailing 与语义 header', (tester) async {
      final scheme = _scheme();
      final handle = tester.ensureSemantics();
      await _pumpHost(
        tester,
        Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const AppSectionHeader(
                title: '页面区块',
                caption: '补充说明',
                trailing: Icon(Icons.more_horiz_rounded),
              ),
              const AppSectionHeader(
                title: '设置分组',
                role: AppSectionHeaderRole.settings,
              ),
              const AppSectionHeader(
                title: 'OVERLINE',
                role: AppSectionHeaderRole.overline,
              ),
            ],
          ),
        ),
      );
      expect(find.text('补充说明'), findsOneWidget);
      expect(find.byIcon(Icons.more_horiz_rounded), findsOneWidget);
      final sectionStyle = tester.widget<Text>(find.text('页面区块')).style!;
      final settingsStyle = tester.widget<Text>(find.text('设置分组')).style!;
      final overlineStyle = tester.widget<Text>(find.text('OVERLINE')).style!;
      expect(sectionStyle.color, scheme.onSurface);
      expect(settingsStyle.color, scheme.onSurfaceVariant);
      expect(overlineStyle.color, scheme.onSurfaceVariant);
      expect(
        tester.getSemantics(find.text('页面区块')),
        isSemantics(label: '页面区块\n补充说明', isHeader: true),
      );
      expect(
        tester.getSemantics(find.text('设置分组')),
        isSemantics(label: '设置分组', isHeader: true),
      );
      expect(
        tester.getSemantics(find.text('OVERLINE')),
        isSemantics(label: 'OVERLINE', isHeader: true),
      );
      handle.dispose();
    });

    testWidgets('360 宽 200% 字号不溢出', (tester) async {
      await _pumpHost(
        tester,
        Padding(
          padding: const EdgeInsets.all(12),
          child: AppSectionHeader(
            title: '一个很长很长的分区标题用于检查窄屏大字号换行不溢出',
            caption: '这是一段同样很长的补充说明文字，用来验证标题区在 200% 字号下正常换行',
            trailing: const Icon(Icons.more_horiz_rounded),
          ),
        ),
        textScale: 2,
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('AppStateView / AppLoadingView', () {
    testWidgets('空态完整配方与行动点击', (tester) async {
      var taps = 0;
      await _pumpHost(
        tester,
        AppStateView(
          icon: Icons.inbox_rounded,
          message: '还没有内容',
          hint: '换个来源试试',
          action: M3EButton.filled(
            key: const Key('stateAction'),
            onPressed: () => taps++,
            child: const Text('去发现'),
          ),
        ),
      );
      expect(find.byIcon(Icons.inbox_rounded), findsOneWidget);
      expect(find.text('还没有内容'), findsOneWidget);
      expect(find.text('换个来源试试'), findsOneWidget);
      await tester.tap(find.byKey(const Key('stateAction')));
      await tester.pump();
      expect(taps, 1);
    });

    testWidgets('矮视口退化到可滚动短文案，不溢出', (tester) async {
      await _pumpHost(
        tester,
        SizedBox(
          width: 300,
          height: 70,
          child: AppStateView(
            icon: Icons.inbox_rounded,
            message: '这里没有内容',
            hint: '可以换个来源试试',
            action: M3EButton.filled(onPressed: () {}, child: const Text('重试')),
          ),
        ),
      );
      expect(find.byType(SingleChildScrollView), findsOneWidget);
      expect(find.text('这里没有内容'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('页面级失败：错误图标 + filled 主重试', (tester) async {
      final scheme = _scheme();
      var retries = 0;
      await _pumpHost(
        tester,
        AppStateView.failure(
          message: '没取到内容',
          hint: '稍后再试',
          retryLabel: '重试',
          onRetry: () => retries++,
        ),
      );
      final icon = tester.widget<Icon>(
        find.byIcon(Icons.error_outline_rounded),
      );
      expect(icon.color, scheme.error);
      expect(icon.size, 40);
      final button = tester.widget<M3EButton>(find.byType(M3EButton));
      expect(button.style, M3EButtonStyle.filled);
      await tester.tap(find.text('重试'));
      await tester.pump();
      expect(retries, 1);
    });

    testWidgets('紧凑失败态用轻量 tonal 动作与 32 图标', (tester) async {
      await _pumpHost(
        tester,
        AppStateView.failure(
          compact: true,
          message: '取词失败',
          retryLabel: '重试',
          onRetry: () {},
        ),
      );
      final icon = tester.widget<Icon>(
        find.byIcon(Icons.error_outline_rounded),
      );
      expect(icon.size, 32);
      final button = tester.widget<M3EButton>(find.byType(M3EButton));
      expect(button.style, M3EButtonStyle.tonal);
    });

    testWidgets('200% 字号 360 宽不溢出', (tester) async {
      await _pumpHost(
        tester,
        SingleChildScrollView(
          padding: const EdgeInsets.all(12),
          child: AppStateView.failure(
            message: '这一段失败说明比较长，用于检查两百百分比字号在窄屏下自动换行不溢出',
            hint: '这一段补充提示同样比较长，应该居中换行显示而不撑破容器宽度',
            retryLabel: '重新加载',
            onRetry: () {},
          ),
        ),
        textScale: 2,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('AppLoadingView 结构、compact 尺寸与减弱动效', (tester) async {
      await _pumpHost(tester, const AppLoadingView(label: '正在加载歌词'));
      expect(find.byType(M3ELoadingIndicator), findsOneWidget);
      expect(find.text('正在加载歌词'), findsOneWidget);
      expect(
        tester
            .widget<M3ELoadingIndicator>(find.byType(M3ELoadingIndicator))
            .rotationTurns,
        isNull,
      );

      await _pumpHost(
        tester,
        const AppLoadingView(label: '加载中', compact: true),
        reduceMotion: true,
      );
      final indicator = tester.widget<M3ELoadingIndicator>(
        find.byType(M3ELoadingIndicator),
      );
      expect(indicator.rotationTurns, 0);
      expect(indicator.size, 32);
    });
  });

  group('AppInlineNotice', () {
    testWidgets('各 tone 使用成对容器 / 前景色与默认图标', (tester) async {
      final scheme = _scheme();
      final semantic = AppSemanticColors.fromScheme(scheme);
      final expected =
          <AppInlineNoticeTone, ({Color container, Color fg, IconData icon})>{
            AppInlineNoticeTone.info: (
              container: scheme.secondaryContainer,
              fg: scheme.onSecondaryContainer,
              icon: Icons.info_rounded,
            ),
            AppInlineNoticeTone.success: (
              container: semantic.successContainer,
              fg: semantic.onSuccessContainer,
              icon: Icons.check_circle_rounded,
            ),
            AppInlineNoticeTone.warning: (
              container: semantic.warningContainer,
              fg: semantic.onWarningContainer,
              icon: Icons.warning_amber_rounded,
            ),
            AppInlineNoticeTone.error: (
              container: scheme.errorContainer,
              fg: scheme.onErrorContainer,
              icon: Icons.error_outline_rounded,
            ),
            AppInlineNoticeTone.muted: (
              container: scheme.surfaceContainerHigh,
              fg: scheme.onSurfaceVariant,
              icon: Icons.info_outline_rounded,
            ),
          };
      await _pumpHost(
        tester,
        ListView(
          children: [
            for (final tone in AppInlineNoticeTone.values)
              AppInlineNotice(
                key: ValueKey(tone),
                tone: tone,
                message: '提示 $tone',
              ),
          ],
        ),
      );
      for (final entry in expected.entries) {
        final tone = entry.key;
        final colors = entry.value;
        final notice = find.byKey(ValueKey(tone));
        final box = tester.widget<DecoratedBox>(
          find
              .descendant(of: notice, matching: find.byType(DecoratedBox))
              .first,
        );
        final decoration = box.decoration as BoxDecoration;
        expect(decoration.color, colors.container, reason: '$tone 容器色');
        final icon = tester.widget<Icon>(
          find.descendant(of: notice, matching: find.byType(Icon)),
        );
        expect(icon.icon, colors.icon, reason: '$tone 图标');
        expect(icon.color, colors.fg, reason: '$tone 图标前景');
        expect(icon.size, 20);
        final text = tester.widget<Text>(
          find.descendant(of: notice, matching: find.byType(Text)),
        );
        expect(text.style?.color, colors.fg, reason: '$tone 文本前景');
      }
    });

    testWidgets('可选行动可点击，窄宽 200% 字号换行不溢出', (tester) async {
      var taps = 0;
      await _pumpHost(
        tester,
        Padding(
          padding: const EdgeInsets.all(12),
          child: AppInlineNotice(
            tone: AppInlineNoticeTone.warning,
            message: '这一段警告说明非常长，需要验证在窄宽度与两百百分比字号下能够自动换行而不溢出容器',
            action: M3EButton.filled(
              key: const Key('noticeAction'),
              onPressed: () => taps++,
              child: const Text('立即处理'),
            ),
          ),
        ),
        size: const Size(360, 800),
        textScale: 2,
      );
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.byKey(const Key('noticeAction')));
      await tester.tap(find.byKey(const Key('noticeAction')));
      await tester.pump();
      expect(taps, 1);
    });
  });

  group('AppMetricTile', () {
    testWidgets('数值 / 标签 / 图标 / 最小高与自定义图标色', (tester) async {
      final scheme = _scheme();
      await _pumpHost(
        tester,
        Column(
          children: [
            SizedBox(
              width: 180,
              child: AppMetricTile(
                key: const Key('metricDefault'),
                value: '12',
                label: '播放次数',
                icon: Icons.headphones_rounded,
              ),
            ),
            SizedBox(
              width: 180,
              child: AppMetricTile(
                key: const Key('metricCustom'),
                value: '3.5',
                label: '听歌时长',
                icon: Icons.schedule_rounded,
                iconColor: scheme.tertiary,
              ),
            ),
          ],
        ),
        size: const Size(360, 800),
      );
      expect(find.text('12'), findsOneWidget);
      expect(find.text('播放次数'), findsOneWidget);
      expect(
        tester.getSize(find.byKey(const Key('metricDefault'))).height,
        greaterThanOrEqualTo(kStatisticsMetricTileMinHeight),
      );
      final defaultIcon = tester.widget<Icon>(
        find.descendant(
          of: find.byKey(const Key('metricDefault')),
          matching: find.byType(Icon),
        ),
      );
      expect(defaultIcon.color, scheme.primary);
      final customIcon = tester.widget<Icon>(
        find.descendant(
          of: find.byKey(const Key('metricCustom')),
          matching: find.byType(Icon),
        ),
      );
      expect(customIcon.color, scheme.tertiary);
    });

    testWidgets('点击回调与入场动画 / 减弱动效', (tester) async {
      var taps = 0;
      await _pumpHost(
        tester,
        SizedBox(
          width: 180,
          child: AppMetricTile(
            key: const Key('metricTap'),
            value: '8',
            label: '曲目数',
            onTap: () => taps++,
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('metricTap')));
      await tester.pump();
      expect(taps, 1);

      await _pumpHost(
        tester,
        const SizedBox(
          width: 180,
          child: AppMetricTile(value: '123', label: '播放次数', animateValue: true),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('123'), findsOneWidget);

      await _pumpHost(
        tester,
        const SizedBox(
          width: 180,
          child: AppMetricTile(value: '123', label: '播放次数', animateValue: true),
        ),
        reduceMotion: true,
      );
      expect(find.text('123'), findsOneWidget);
    });

    testWidgets('父级重建时入场动画不重启', (tester) async {
      late StateSetter setHostState;
      await _pumpHost(
        tester,
        StatefulBuilder(
          builder: (context, setState) {
            setHostState = setState;
            return const SizedBox(
              width: 180,
              child: AppMetricTile(
                key: Key('metricRebuild'),
                value: '1000',
                label: '播放次数',
                animateValue: true,
              ),
            );
          },
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));
      String currentText() => tester
          .widget<Text>(
            find.byWidgetPredicate(
              (widget) =>
                  widget is Text &&
                  widget.data != null &&
                  RegExp(r'^\d+$').hasMatch(widget.data!),
            ),
          )
          .data!;
      final mid = currentText();
      expect(mid, isNot('1000'));
      setHostState(() {});
      await tester.pump();
      expect(currentText(), mid);
      await tester.pumpAndSettle();
      expect(find.text('1000'), findsOneWidget);
    });

    testWidgets('大字号窄宽不溢出', (tester) async {
      await _pumpHost(
        tester,
        const Padding(
          padding: EdgeInsets.all(12),
          child: AppMetricTile(
            value: '123456789',
            label: '一个比较长的指标标签',
            icon: Icons.library_music_rounded,
            onTap: _noop,
          ),
        ),
        size: const Size(160, 300),
        textScale: 2,
      );
      expect(tester.takeException(), isNull);
    });
  });
}

void _noop() {}

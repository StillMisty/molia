import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:molia/l10n/app_localizations.dart';
import 'package:molia/providers/channel_selection.dart';
import 'package:molia/providers/playback_provider.dart';
import 'package:molia/providers/search_provider.dart';
import 'package:molia/widgets/ai_dj_carousel.dart';
import 'package:molia/widgets/cross_fade_swap.dart';
import 'package:molia/widgets/library_search_tab.dart';
import 'package:molia/widgets/search_results_view.dart';
import 'package:molia/widgets/search_section.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/provider_test_scope.dart';

import '../support/fakes.dart';

/// 资料库搜索 tab：浏览态与结果态之间用 CrossFadeSwap，AI 轮播用 AnimatedSize
/// 收起/展开；减弱动效时尺寸动画时长归零。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late PlaybackProvider playback;
  late ChannelSelection selection;
  late SearchProvider search;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    playback = buildTestPlaybackProvider(facade: FakePlaybackFacade());
    selection = ChannelSelection(
      validKeys: () => const [],
      defaultKey: () => '',
    );
    search = SearchProvider(playback, selection: selection);
  });

  tearDown(() {
    search.dispose();
    selection.dispose();
    playback.dispose();
  });

  Future<void> pumpTab(
    WidgetTester tester, {
    bool reduceMotion = false,
    ValueListenable<double>? backPreview,
  }) async {
    tester.view.physicalSize = const Size(900, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final scope = ProviderTestScope()..put<SearchProvider>(search);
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
                  .copyWith(disableAnimations: reduceMotion),
              child: Scaffold(body: LibrarySearchTab(backPreview: backPreview)),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('输入后浏览态换成结果态，清空后恢复；全程无溢出', (tester) async {
    await pumpTab(tester);
    expect(find.byType(CrossFadeSwap), findsOneWidget);
    expect(find.byType(SearchSection), findsNothing);

    await tester.enterText(find.byType(EditableText), '晴天');
    await tester.pump();
    // 过渡中间帧：轮播尺寸收缩与新内容交叉淡化同时进行。
    await tester.pump(const Duration(milliseconds: 60));
    expect(tester.takeException(), isNull);
    expect(find.byType(SearchSection), findsOneWidget);

    await tester.pumpAndSettle();
    expect(find.byType(SearchSection), findsOneWidget);

    await tester.enterText(find.byType(EditableText), '');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(tester.takeException(), isNull);
    // 离场层在过渡结束前仍带着旧的结果面，落定后才彻底移除。
    await tester.pumpAndSettle();
    expect(find.byType(SearchSection), findsNothing);
  });

  testWidgets('减弱动效：AnimatedSize 时长为零', (tester) async {
    await pumpTab(tester, reduceMotion: true);
    final size = tester.widget<AnimatedSize>(find.byType(AnimatedSize));
    expect(size.duration, Duration.zero);
  });

  testWidgets('搜索结果滚动视图拖动收起键盘', (tester) async {
    await pumpTab(tester);
    await tester.enterText(find.byType(EditableText), '晴天');
    await tester.pumpAndSettle();

    final scrollView = tester.widget<CustomScrollView>(
      find.descendant(
        of: find.byType(SearchSection),
        matching: find.byType(CustomScrollView),
      ),
    );
    expect(
      scrollView.keyboardDismissBehavior,
      ScrollViewKeyboardDismissBehavior.onDrag,
    );
  });

  testWidgets('预测返回进度逐帧推进只重排包装层，不重建搜索结果子树', (tester) async {
    final progress = ValueNotifier<double>(0);
    addTearDown(progress.dispose);
    await pumpTab(tester, backPreview: progress);
    await tester.enterText(find.byType(EditableText), '晴天');
    await tester.pumpAndSettle();
    expect(find.byType(SearchSection), findsOneWidget);

    final resultsBefore = tester.widget<SearchResultsView>(
      find.byType(SearchResultsView),
    );
    final sectionBefore = tester.widget<SearchSection>(
      find.byType(SearchSection),
    );
    final swapBefore = tester.widget<CrossFadeSwap>(find.byType(CrossFadeSwap));

    for (final value in const <double>[0.1, 0.25, 0.5, 0.8]) {
      progress.value = value;
      await tester.pump();
      expect(
        tester.widget<SearchResultsView>(find.byType(SearchResultsView)),
        same(resultsBefore),
        reason: '进度 $value 时搜索结果子树不能重建',
      );
      expect(
        tester.widget<SearchSection>(find.byType(SearchSection)),
        same(sectionBefore),
      );
      expect(
        tester.widget<CrossFadeSwap>(find.byType(CrossFadeSwap)),
        same(swapBefore),
      );
      final opacities = tester
          .widgetList<Opacity>(
            find.ancestor(
              of: find.byType(SearchSection),
              matching: find.byType(Opacity),
            ),
          )
          .map((widget) => widget.opacity);
      expect(
        opacities.any((opacity) => (opacity - (1 - value)).abs() < 0.01),
        isTrue,
        reason: '正常内容仍按进度淡出到浏览态',
      );
    }
    progress.value = 0;
    await tester.pump();
    expect(
      tester.widget<SearchResultsView>(find.byType(SearchResultsView)),
      same(resultsBefore),
      reason: '取消回弹归零后子树仍沿用同一实例',
    );
  });

  testWidgets('预览浏览层：heightFactor 跟随进度、轮播实例稳定、归零卸载', (tester) async {
    final progress = ValueNotifier<double>(0);
    addTearDown(progress.dispose);
    await pumpTab(tester, backPreview: progress);
    await tester.enterText(find.byType(EditableText), '晴天');
    await tester.pumpAndSettle();
    expect(find.byType(SearchSection), findsOneWidget);
    expect(find.byType(AiDjCarousel), findsNothing);

    Align browseAlign() => tester.widget<Align>(
      find.byWidgetPredicate(
        (widget) => widget is Align && widget.child is AiDjCarousel,
      ),
    );

    progress.value = 0.35;
    await tester.pump();
    expect(find.byType(AiDjCarousel), findsOneWidget);
    final carousel = tester.widget<AiDjCarousel>(find.byType(AiDjCarousel));
    expect(browseAlign().heightFactor, closeTo(0.35, 0.001));

    progress.value = 0.8;
    await tester.pump();
    expect(browseAlign().heightFactor, closeTo(0.8, 0.001));
    expect(
      tester.widget<AiDjCarousel>(find.byType(AiDjCarousel)),
      same(carousel),
      reason: '轮播子树不随进度重建',
    );

    progress.value = 1.0;
    await tester.pump();
    expect(browseAlign().heightFactor, closeTo(1, 0.001));
    expect(
      tester.widget<AiDjCarousel>(find.byType(AiDjCarousel)),
      same(carousel),
    );

    // 取消回弹逐步归零：进度继续驱动裁剪，归零后浏览层卸载并恢复搜索态。
    progress.value = 0.4;
    await tester.pump();
    expect(browseAlign().heightFactor, closeTo(0.4, 0.001));
    progress.value = 0.15;
    await tester.pump();
    expect(browseAlign().heightFactor, closeTo(0.15, 0.001));
    progress.value = 0;
    await tester.pump();
    expect(find.byType(AiDjCarousel), findsNothing);
    expect(find.byType(SearchSection), findsOneWidget);
    final normalOpacities = tester
        .widgetList<Opacity>(
          find.ancestor(
            of: find.byType(SearchSection),
            matching: find.byType(Opacity),
          ),
        )
        .map((widget) => widget.opacity);
    expect(
      normalOpacities.any((opacity) => (opacity - 1).abs() < 0.01),
      isTrue,
      reason: '归零后正常内容完全恢复到不透明',
    );
  });
}

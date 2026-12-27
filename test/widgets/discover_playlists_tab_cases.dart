import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:molia/domain/models/discover.dart';
import 'package:molia/l10n/app_localizations.dart';
import 'package:molia/providers/channel_selection.dart';
import 'package:molia/providers/app_providers.dart';
import 'package:molia/providers/library_provider.dart';
import 'package:molia/providers/playback_provider.dart';
import 'package:molia/widgets/app_inline_notice.dart';
import 'package:molia/widgets/channel_search_bar.dart';
import 'package:molia/widgets/discover_layout.dart';
import 'package:molia/widgets/discover_playlists_tab.dart';
import 'package:molia/widgets/scroll_edge_fade.dart';
import 'package:molia/widgets/shell_page_visibility.dart';
import 'package:molia/widgets/skeleton.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/cover_test_support.dart';
import '../support/provider_test_scope.dart';
import '../support/fake_discover_api.dart';
import '../support/fake_library_repository.dart';
import '../support/fakes.dart';

/// 发现 › 歌单：搜索栏与全局搜索同源，打开歌单常驻尾部、有文本时清除键
/// 同时可用；标签行首 chip 展示当前筛选并可一键清空，空分类不渲染标题。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeLibraryRepository repository;
  late FakePlaybackFacade backend;
  late PlaybackProvider playback;
  late LibraryProvider library;
  late ChannelSelection selection;
  late FakeDiscoverSource source;
  late ProviderTestScope scope;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    repository = FakeLibraryRepository();
    backend = FakePlaybackFacade();
    playback = buildTestPlaybackProvider(
      facade: backend,
      libraryRepository: repository,
    );
    library = LibraryProvider(
      repository: repository,
      playbackProvider: playback,
    );
    source = FakeDiscoverSource();
    selection = ChannelSelection(
      validKeys: () => const ['wy'],
      defaultKey: () => 'wy',
      initialKey: 'wy',
    );
    scope = ProviderTestScope(
      overrides: [
        discoverSourcesProvider.overrideWithValue({'wy': source}),
      ],
    );
    scope.put<PlaybackProvider>(playback);
    scope.put<LibraryProvider>(library);
    scope.put<ChannelSelection>(selection);
  });

  tearDown(() async {
    selection.dispose();
    library.dispose();
    playback.dispose();
    await repository.dispose();
  });

  Widget host({Widget? home}) {
    putCoverStore(scope);
    return scope.wrap(
      M3EMaterialApp(
        data: M3EThemeData.fromMaterial(ThemeData.light()),
        theme: ThemeData.light(),
        locale: const Locale('zh'),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        supportedLocales: const [Locale('zh')],
        home: home ?? const Scaffold(body: DiscoverPlaylistsTab()),
      ),
    );
  }

  testWidgets('搜索栏尾部：打开歌单常驻，有文本时与清除键并存', (tester) async {
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();

    expect(find.byType(ChannelSearchBar), findsOneWidget);
    expect(find.byKey(const Key('discoverOpenPlaylist')), findsOneWidget);
    expect(find.byIcon(Icons.close_rounded), findsNothing);

    await tester.enterText(find.byType(EditableText), '华语');
    await tester.pump();
    expect(find.byKey(const Key('discoverOpenPlaylist')), findsOneWidget);
    expect(find.byIcon(Icons.close_rounded), findsOneWidget);

    await tester.tap(find.byIcon(Icons.close_rounded));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('discoverOpenPlaylist')), findsOneWidget);
    expect(find.byIcon(Icons.close_rounded), findsNothing);
  });

  testWidgets('歌单加载失败：错误提示条 + 重试恢复', (tester) async {
    source.fail = true;
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();

    final notice = find.byType(AppInlineNotice);
    expect(notice, findsOneWidget);
    expect(
      tester.widget<AppInlineNotice>(notice).tone,
      AppInlineNoticeTone.error,
    );
    expect(find.byKey(const Key('discoverPlaylistsRetry')), findsOneWidget);

    source.fail = false;
    await tester.tap(find.byKey(const Key('discoverPlaylistsRetry')));
    await tester.pumpAndSettle();
    expect(find.byType(AppInlineNotice), findsNothing);
    expect(find.text('测试歌单'), findsOneWidget);
  });

  testWidgets('窄屏歌单竖列表卡间距与网格 / 热榜统一走 discoverGridGap', (tester) async {
    source.playlistsPerPage = 2;
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();

    final list = tester.widget<SliverFixedExtentList>(
      find.byKey(const Key('discoverPlaylistList')),
    );
    final firstCard = find.ancestor(
      of: find.text('歌单 1-0'),
      matching: find.byType(M3ECard),
    );
    expect(
      list.itemExtent - tester.getSize(firstCard.first).height,
      closeTo(discoverGridGap, 0.01),
    );
  });

  testWidgets('选中标签显性化并可一键清除', (tester) async {
    final l10n = lookupAppLocalizations(const Locale('zh'));
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();

    expect(find.text(l10n.discoverTags), findsOneWidget);
    expect(find.text('华语'), findsOneWidget);

    await tester.tap(find.text('华语'));
    await tester.pumpAndSettle();

    // 行首 chip 换成当前标签名，热门行不再重复同一个标签。
    final chip = find.byKey(const Key('discoverTagFilter'));
    expect(find.text(l10n.discoverTags), findsNothing);
    expect(find.text('华语'), findsOneWidget);
    expect(
      find.descendant(of: chip, matching: find.text('华语')),
      findsOneWidget,
    );

    final remove = find.descendant(
      of: chip,
      matching: find.byIcon(M3EIcons.close),
    );
    expect(remove, findsOneWidget);
    await tester.tap(remove);
    await tester.pumpAndSettle();

    expect(find.text(l10n.discoverTags), findsOneWidget);
    expect(find.text('华语'), findsOneWidget);
    expect(find.byIcon(M3EIcons.close), findsNothing);
  });

  testWidgets('横向标签行接入左右渐隐：可向右滚时显示右侧，滚动后左侧也出现', (tester) async {
    source.tagsOverride = DiscoverTags(
      hotTags: [
        for (var i = 0; i < 10; i++) DiscoverTag(id: 't$i', name: '标签$i'),
      ],
    );
    tester.view.physicalSize = const Size(222, 350);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();

    final row = find.byKey(const Key('discoverTagRowFade'));
    expect(row, findsOneWidget);
    Finder fade(FadeEdge edge) => find.descendant(
      of: row,
      matching: find.byWidgetPredicate(
        (widget) => widget is ScrollEdgeFade && widget.edge == edge,
      ),
    );
    expect(fade(FadeEdge.right), findsOneWidget);
    expect(fade(FadeEdge.left), findsNothing);

    await tester.drag(
      find.descendant(of: row, matching: find.byType(SingleChildScrollView)),
      const Offset(-180, 0),
    );
    await tester.pumpAndSettle();
    expect(fade(FadeEdge.left), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('标签弹层不渲染空分类', (tester) async {
    source.tagsOverride = const DiscoverTags(
      hotTags: [],
      categories: [
        DiscoverTagCategory(name: '语种', tags: []),
        DiscoverTagCategory(
          name: '风格',
          tags: [DiscoverTag(id: '流行', name: '流行')],
        ),
      ],
    );
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('discoverTagFilter')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('discoverAllTagsChip')), findsOneWidget);
    expect(find.text('语种'), findsNothing);
    expect(find.text('风格'), findsOneWidget);
    expect(find.text('流行'), findsOneWidget);
  });

  testWidgets('没有任何标签时隐藏标签行', (tester) async {
    source.tagsOverride = const DiscoverTags();
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('discoverTagFilter')), findsNothing);
  });

  testWidgets('标签加载中用同高骨架占位，数据到达不推动歌单区', (tester) async {
    final gate = Completer<DiscoverTags>();
    source.tagsGate = gate;
    await tester.pumpWidget(host());
    await tester.pump();

    final skeleton = find.byKey(const Key('discoverTagSkeleton'));
    expect(skeleton, findsOneWidget);
    final skeletonHeight = tester.getSize(skeleton).height;
    final skeletonTop = tester.getTopLeft(skeleton).dy;

    gate.complete(
      const DiscoverTags(
        hotTags: [DiscoverTag(id: '华语', name: '华语')],
      ),
    );
    await tester.pumpAndSettle();

    expect(skeleton, findsNothing);
    final chip = find.byKey(const Key('discoverTagFilter'));
    expect(chip, findsOneWidget);
    expect(tester.getSize(chip).height, skeletonHeight);
    expect(tester.getTopLeft(chip).dy, skeletonTop);
  });

  testWidgets('首帧不闪空态：还没开始加载也先给歌单骨架', (tester) async {
    final l10n = lookupAppLocalizations(const Locale('zh'));
    await tester.pumpWidget(host());

    expect(find.text(l10n.discoverNoContent), findsNothing);
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget.key == const Key('discoverPlaylistSkeleton') ||
            widget.key == const Key('discoverPlaylistSkeletonList'),
      ),
      findsOneWidget,
    );

    await tester.pumpAndSettle();
    expect(find.text('测试歌单'), findsOneWidget);
  });

  testWidgets('全部 / 全部标签合并为一个标签 chip', (tester) async {
    final l10n = lookupAppLocalizations(const Locale('zh'));
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('discoverTagFilter')), findsOneWidget);
    expect(find.text(l10n.discoverTags), findsOneWidget);
    expect(find.text(l10n.discoverAll), findsNothing);
    expect(find.text(l10n.discoverAllTags), findsNothing);

    await tester.tap(find.byKey(const Key('discoverTagFilter')));
    await tester.pumpAndSettle();
    // 弹层标题仍是「全部标签」，「全部」清空筛选也在里面。
    expect(find.text(l10n.discoverAllTags), findsOneWidget);
    expect(find.byKey(const Key('discoverAllTagsChip')), findsOneWidget);
  });

  testWidgets('输入防抖 300ms 后才提交搜索', (tester) async {
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(EditableText), '测试');
    await tester.pump(const Duration(milliseconds: 299));
    expect(find.text('搜索:测试'), findsNothing, reason: '防抖窗口内不发请求');
    expect(find.text('测试歌单'), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('搜索:测试'), findsOneWidget);
  });

  testWidgets('提交搜索清掉标签；选标签清空搜索词（互斥状态单点写入）', (tester) async {
    final l10n = lookupAppLocalizations(const Locale('zh'));
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();

    // 先选中标签，再搜索：chip 必须回到「标签」而不是继续显示「华语」。
    await tester.tap(find.text('华语'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<M3EChip>(find.byKey(const Key('discoverTagFilter')))
          .selected,
      isTrue,
    );

    await tester.enterText(find.byType(EditableText), '测试');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();

    expect(find.text('搜索:测试'), findsOneWidget);
    final chip = tester.widget<M3EChip>(
      find.byKey(const Key('discoverTagFilter')),
    );
    expect(chip.selected, isFalse, reason: '搜索提交后标签筛选已清空');
    expect(find.text(l10n.discoverTags), findsOneWidget);

    // 选标签：输入框与搜索词一起清空，列表回到标签浏览。
    await tester.tap(find.text('华语'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).controller.text,
      isEmpty,
    );
    expect(find.text('测试歌单'), findsOneWidget);
  });

  testWidgets('骨架圆角走 M3E 令牌，减弱动效关闭脉冲', (tester) async {
    await tester.pumpWidget(
      M3EMaterialApp(
        data: M3EThemeData.fromMaterial(ThemeData.light()),
        theme: ThemeData.light(),
        home: const Scaffold(
          body: MediaQuery(
            data: MediaQueryData(disableAnimations: true),
            child: SkeletonPulse(
              child: Column(
                children: [
                  SkeletonBlock(height: 12),
                  SkeletonRow(gap: 0, coverSize: 40),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(
      find.descendant(
        of: find.byType(SkeletonPulse),
        matching: find.byType(FadeTransition),
      ),
      findsNothing,
    );
    final blocks = tester
        .widgetList<SkeletonBlock>(find.byType(SkeletonBlock))
        .toList();
    expect(blocks.first.radius, M3EShapes.small);
    expect(blocks[1].radius, M3EShapes.medium);
  });

  testWidgets('隐藏页不加载标签与歌单', (tester) async {
    await tester.pumpWidget(
      host(
        home: const Scaffold(
          body: ShellPageVisibility(
            visible: false,
            child: DiscoverPlaylistsTab(),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(source.tagCalls, 0);
    expect(source.playlistPageCalls, isEmpty);
  });
}

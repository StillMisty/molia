import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:molia/l10n/app_localizations.dart';
import 'package:molia/widgets/artist_row.dart';
import 'package:molia/widgets/card_list_surface.dart';
import 'package:molia/widgets/collection_track_list.dart';
import 'package:molia/widgets/desktop_layout.dart';
import 'package:molia/widgets/track_artwork.dart';
import 'package:molia/widgets/track_row.dart';
import 'package:molia/widgets/track_table_header.dart';

import '../support/cover_test_support.dart';

/// 渐进式列档位（完整 / 精简 / 双行）、紧凑双行度量与行列对齐。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final materialTheme = ThemeData.light().copyWith(
    platform: TargetPlatform.android,
  );
  final themeData = M3EThemeData();

  Widget host(Widget child, {TextScaler textScaler = TextScaler.noScaling}) {
    return withCoverStore(
      M3EMaterialApp(
        data: themeData,
        theme: materialTheme,
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: textScaler),
            child: Scaffold(body: Center(child: child)),
          ),
        ),
      ),
    );
  }

  TrackRowModel model({
    String title = 'Track Title',
    String artist = 'Artist A',
    String album = 'Album A',
    String time = '12-31 23:59',
    int? durationMs = 180000,
    String? trailingText,
    bool selected = false,
    bool highlighted = false,
  }) => TrackRowModel(
    title: title,
    artist: artist,
    album: album,
    time: time,
    durationMs: durationMs,
    trailingText: trailingText,
    selected: selected,
    highlighted: highlighted,
  );

  group('TrackRowColumnSpec 档位解析', () {
    test('精简档阈值由固定列 + 最小标题 + 留白推导', () {
      expect(TrackRowColumnSpec.standardCompactMinWidth, 652);
      expect(TrackRowColumnSpec.historyCompactMinWidth, 700);
      expect(
        TrackRowColumnSpec.standardCompact.minContentWidth,
        TrackRowColumnSpec.standardCompactMinWidth,
      );
      expect(
        TrackRowColumnSpec.historyCompact.minContentWidth,
        TrackRowColumnSpec.historyCompactMinWidth,
      );
      expect(TrackRowColumnSpec.standardCompact.hasAlbumColumn, isFalse);
      expect(TrackRowColumnSpec.standardCompact.hasTimeColumn, isFalse);
      expect(TrackRowColumnSpec.standardCompact.isCompact, isTrue);
      expect(TrackRowColumnSpec.historyCompact.hasAlbumColumn, isFalse);
      expect(TrackRowColumnSpec.historyCompact.hasTimeColumn, isTrue);
      expect(TrackRowColumnSpec.standard.minContentWidth, 720);
      expect(TrackRowColumnSpec.history.minContentWidth, 812);
    });

    test('标准列：652 起精简、720 起完整、其下双行', () {
      expect(resolveTrackRowColumns(651, TrackRowColumnSpec.standard), isNull);
      expect(
        resolveTrackRowColumns(652, TrackRowColumnSpec.standard),
        TrackRowColumnSpec.standardCompact,
      );
      expect(
        resolveTrackRowColumns(704, TrackRowColumnSpec.standard),
        TrackRowColumnSpec.standardCompact,
      );
      expect(
        resolveTrackRowColumns(719, TrackRowColumnSpec.standard),
        TrackRowColumnSpec.standardCompact,
      );
      expect(
        resolveTrackRowColumns(720, TrackRowColumnSpec.standard),
        TrackRowColumnSpec.standard,
      );
    });

    test('历史列：700 起精简（保留播放时间 + 时长）、812 起完整', () {
      expect(resolveTrackRowColumns(699, TrackRowColumnSpec.history), isNull);
      expect(
        resolveTrackRowColumns(700, TrackRowColumnSpec.history),
        TrackRowColumnSpec.historyCompact,
      );
      expect(
        resolveTrackRowColumns(704, TrackRowColumnSpec.history),
        TrackRowColumnSpec.historyCompact,
      );
      expect(
        resolveTrackRowColumns(811, TrackRowColumnSpec.history),
        TrackRowColumnSpec.historyCompact,
      );
      expect(
        resolveTrackRowColumns(812, TrackRowColumnSpec.history),
        TrackRowColumnSpec.history,
      );
    });

    test('DesktopLayout 解析完整/精简/无，完整布尔语义不变', () {
      DesktopLayout layout(double contentWidth) => DesktopLayout(
        isDesktopPlatform: true,
        windowWidth: contentWidth + 96,
        railWidth: 96,
        child: const SizedBox.shrink(),
      );

      // 内容宽 704（800×360 窗口）：标准精简；360 宽内容 264 仍双行。
      expect(
        layout(704).rowColumnsFor(TrackRowColumnSpec.standard),
        TrackRowColumnSpec.standardCompact,
      );
      expect(
        layout(704).rowColumnsFor(TrackRowColumnSpec.history),
        TrackRowColumnSpec.historyCompact,
      );
      expect(layout(264).rowColumnsFor(TrackRowColumnSpec.standard), isNull);
      expect(layout(704).tableColumns, isFalse);
      expect(
        layout(720).rowColumnsFor(TrackRowColumnSpec.standard),
        TrackRowColumnSpec.standard,
      );
      expect(layout(720).tableColumns, isTrue);
    });

    test('DesktopLayout 通知包含精简档翻转（无→精简→完整）', () {
      DesktopLayout make(double contentWidth) => DesktopLayout(
        isDesktopPlatform: true,
        windowWidth: contentWidth + 96,
        railWidth: 96,
        child: const SizedBox.shrink(),
      );

      // 651→652：双行 → 精简，必须通知。
      expect(make(652).updateShouldNotify(make(651)), isTrue);
      // 精简档内部逐像素变化：不通知。
      expect(make(704).updateShouldNotify(make(703)), isFalse);
      // 719→720：精简 → 完整，必须通知。
      expect(make(720).updateShouldNotify(make(719)), isTrue);
      // 历史档：699→700 双行 → 精简，811→812 精简 → 完整。
      expect(make(700).updateShouldNotify(make(699)), isTrue);
      expect(make(704).updateShouldNotify(make(705)), isFalse);
      expect(make(812).updateShouldNotify(make(811)), isTrue);
    });
  });

  testWidgets('表格歌手列按当前语言分隔多个歌手', (tester) async {
    final model = const TrackRowModel(
      title: 'Song',
      artist: 'A',
      artistNames: ['A', 'B'],
    );
    Future<void> pumpWithLocale(Locale locale) async {
      await tester.pumpWidget(
        withCoverStore(
          M3EMaterialApp(
            data: themeData,
            theme: materialTheme,
            locale: locale,
            localizationsDelegates: const [
              AppLocalizations.delegate,
              ...GlobalMaterialLocalizations.delegates,
            ],
            supportedLocales: const [Locale('zh'), Locale('en')],
            home: Center(
              child: TrackRow(
                model: model,
                surface: const TrackRowSurface(
                  tableSpec: TrackRowColumnSpec.standard,
                ),
              ),
            ),
          ),
        ),
      );
    }

    await pumpWithLocale(const Locale('zh'));
    expect(find.text('A、B'), findsOneWidget);
    await pumpWithLocale(const Locale('en'));
    expect(find.text('A, B'), findsOneWidget);
  });

  testWidgets('highlighted 只高亮行表面：不翻勾选、不改多选标题色', (tester) async {
    await tester.pumpWidget(
      host(
        const SizedBox(
          width: 320,
          child: TrackRow(
            model: TrackRowModel(title: 'Track Title', highlighted: true),
          ),
        ),
      ),
    );
    final context = tester.element(find.byType(TrackRow));
    final scheme = M3ETheme.of(context).colorScheme;
    final card = tester.widget<CardListSurface>(find.byType(CardListSurface));
    expect(card.selected, isTrue, reason: '键盘游标与选中共用表面高亮');
    final title = tester.widget<Text>(find.text('Track Title'));
    expect(title.style?.color, scheme.onSurface, reason: '键盘高亮不是多选，标题保持普通前景色');
    final overlay = tester.widget<AnimatedOpacity>(
      find.descendant(
        of: find.byType(TrackRow),
        matching: find.byType(AnimatedOpacity),
      ),
    );
    expect(overlay.opacity, 0, reason: '高亮不显示封面勾选蒙版');
  });

  testWidgets('selected 保持多选语义：勾选蒙版可见、标题用选中前景色', (tester) async {
    await tester.pumpWidget(
      host(
        const SizedBox(
          width: 320,
          child: TrackRow(
            model: TrackRowModel(title: 'Track Title', selected: true),
          ),
        ),
      ),
    );
    final context = tester.element(find.byType(TrackRow));
    final scheme = M3ETheme.of(context).colorScheme;
    final title = tester.widget<Text>(find.text('Track Title'));
    expect(title.style?.color, scheme.onSecondaryContainer);
    final overlay = tester.widget<AnimatedOpacity>(
      find.descendant(
        of: find.byType(TrackRow),
        matching: find.byType(AnimatedOpacity),
      ),
    );
    expect(overlay.opacity, 1);
  });

  testWidgets('ArtistRow highlighted 与曲目行使用同一表面高亮', (tester) async {
    await tester.pumpWidget(
      host(
        const SizedBox(
          width: 320,
          child: ArtistRow(name: '歌手', highlighted: true),
        ),
      ),
    );
    final context = tester.element(find.byType(ArtistRow));
    final scheme = M3ETheme.of(context).colorScheme;
    final card = tester.widget<CardListSurface>(find.byType(CardListSurface));
    expect(card.selected, isTrue);
    final name = tester.widget<Text>(find.text('歌手'));
    expect(name.style?.color, scheme.onSurface);
  });

  testWidgets('TrackRow.extentOf：双行 72 / 紧凑 64 / 表格 56，随字号增长', (tester) async {
    Future<Map<String, double>> measure(TextScaler scaler) async {
      late Map<String, double> values;
      await tester.pumpWidget(
        host(
          Builder(
            builder: (context) {
              values = {
                'default': TrackRow.extentOf(
                  context,
                  surface: const TrackRowSurface(),
                ),
                'dense': TrackRow.extentOf(
                  context,
                  surface: const TrackRowSurface(dense: true),
                ),
                'table': TrackRow.extentOf(
                  context,
                  surface: TrackRowSurface(
                    tableSpec: TrackRowColumnSpec.standardCompact,
                  ),
                ),
              };
              return const SizedBox.shrink();
            },
          ),
          textScaler: scaler,
        ),
      );
      return values;
    }

    final base = await measure(TextScaler.noScaling);
    expect(base['default'], 72);
    expect(base['dense'], 64);
    expect(base['table'], 56);

    final scaled = await measure(const TextScaler.linear(2));
    expect(scaled['dense']!, greaterThan(64));
    expect(scaled['default']!, greaterThan(72));
    // 单行表格最小 56 已能容纳 200% 字号的一行标题，不强行抬高。
    expect(scaled['table']!, greaterThanOrEqualTo(56));
  });

  testWidgets('精简标准档：省略专辑列，行与表头列对齐且单行 56', (tester) async {
    const spec = TrackRowColumnSpec.standard;
    final surface = TrackRowSurface(
      tableSpec: TrackRowColumnSpec.standardCompact,
    );
    await tester.pumpWidget(
      host(
        SizedBox(
          width: 700,
          child: Column(
            children: [
              const TrackTableHeader(spec: TrackRowColumnSpec.standardCompact),
              const SizedBox(height: 8),
              TrackRow(model: model(), surface: surface),
            ],
          ),
        ),
      ),
    );

    expect(find.text('专辑'), findsNothing);
    expect(find.text('Album A'), findsNothing);
    expect(find.text('艺术家'), findsOneWidget);
    expect(find.text('时长'), findsOneWidget);
    expect(find.text('Artist A'), findsOneWidget);
    expect(find.text('3:00'), findsOneWidget);

    final rowHeight = tester
        .getSize(
          find.descendant(
            of: find.byType(TrackRow),
            matching: find.byType(CardListSurface),
          ),
        )
        .height;
    expect(rowHeight, closeTo(56, 0.5));

    // 表头与行共用同一列网格：去除专辑列后，歌手 / 时长列左缘仍对齐。
    expect(
      tester.getTopLeft(find.text('Artist A')).dx,
      closeTo(tester.getTopLeft(find.text('艺术家')).dx, 0.5),
    );
    expect(
      tester.getTopLeft(find.text('3:00')).dx,
      closeTo(tester.getTopLeft(find.text('时长')).dx, 0.5),
    );
    // 原有完整规范仍显示专辑列。
    expect(spec.hasAlbumColumn, isTrue);
  });

  testWidgets('精简历史档：显示歌手 / 播放时间 / 时长，不显示专辑且列对齐', (tester) async {
    final surface = TrackRowSurface(
      tableSpec: TrackRowColumnSpec.historyCompact,
    );
    await tester.pumpWidget(
      host(
        SizedBox(
          width: 700,
          child: Column(
            children: [
              const TrackTableHeader(spec: TrackRowColumnSpec.historyCompact),
              const SizedBox(height: 8),
              TrackRow(model: model(), surface: surface),
            ],
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(find.text('专辑'), findsNothing);
    expect(find.text('Album A'), findsNothing);
    expect(find.text('播放时间'), findsOneWidget);
    expect(find.text('12-31 23:59'), findsOneWidget);
    expect(find.text('3:00'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('12-31 23:59')).dx,
      closeTo(tester.getTopLeft(find.text('播放时间')).dx, 0.5),
    );
    expect(
      tester.getTopLeft(find.text('3:00')).dx,
      closeTo(tester.getTopLeft(find.text('时长')).dx, 0.5),
    );
  });

  testWidgets('紧凑双行：64 行高 / 40 封面 / 12 内边距，时长折进副标题', (tester) async {
    const surface = TrackRowSurface(dense: true);
    await tester.pumpWidget(
      host(
        SizedBox(
          width: 220,
          child: TrackRow(
            model: model(artist: 'Long Artist'),
            surface: surface,
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(find.text('Long Artist · 3:00'), findsOneWidget);
    expect(find.text('3:00'), findsNothing, reason: '时长折进副标题后不再单独占行尾');
    final card = tester.widget<CardListSurface>(find.byType(CardListSurface));
    expect(card.padding, const EdgeInsets.symmetric(horizontal: 12));
    expect(
      tester.getSize(find.byType(CardListSurface)).height,
      closeTo(64, 0.5),
    );
    expect(tester.getSize(find.byType(TrackArtwork)), const Size(40, 40));
    expect(surface.resolvedCoverSize, 40);
  });

  testWidgets('紧凑双行无歌手只显示时长；200% 字号长标题不溢出', (tester) async {
    const surface = TrackRowSurface(dense: true);
    await tester.pumpWidget(
      host(
        SizedBox(
          width: 200,
          child: TrackRow(
            model: model(
              title: 'A very long song title that keeps going and going',
              artist: '',
            ),
            surface: surface,
          ),
        ),
        textScaler: const TextScaler.linear(2),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.text('3:00'), findsOneWidget);
    expect(
      tester.getSize(find.byType(CardListSurface)).height,
      greaterThan(64),
    );
  });

  testWidgets('CollectionTrackList：紧凑行 itemExtent / revealIndex 与行高度同源', (
    tester,
  ) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    const surface = TrackRowSurface(dense: true);
    final rows = [for (var i = 0; i < 40; i++) 'row-$i'];
    await tester.pumpWidget(
      host(
        SizedBox(
          width: 260,
          height: 400,
          child: CollectionTrackList<String>(
            controller: controller,
            rows: rows,
            keyOf: (row) => ValueKey<String>(row),
            key: const Key('dense-list'),
            surface: surface,
            itemBuilder: (context, row, index) {
              final height = TrackRow.extentOf(context, surface: surface);
              return SizedBox(height: height, child: Text(row));
            },
            empty: const SizedBox.shrink(),
          ),
        ),
      ),
    );

    final list = tester.widget<ListView>(find.byType(ListView));
    final gap = TrackRow.gapOf(
      tester.element(find.byKey(const Key('dense-list'))),
    );
    expect(list.itemExtent, closeTo(64 + gap, 0.5));

    CollectionTrackList.revealIndex(
      tester.element(find.byKey(const Key('dense-list'))),
      controller,
      index: 20,
      surface: surface,
    );
    await tester.pumpAndSettle();

    final viewport = 400.0;
    final expectedTarget = (8 + 20 * (64 + gap)) - (viewport - 64) / 2;
    expect(controller.offset, closeTo(expectedTarget, 1));
  });

  testWidgets('TrackRow 紧凑档 200% 字号仍无溢出', (tester) async {
    const surface = TrackRowSurface(dense: true);
    await tester.pumpWidget(
      host(
        SizedBox(
          width: 180,
          child: TrackRow(
            model: model(
              title: 'Long title 1234567890 1234567890',
              artist: 'Artist 1234567890 1234567890',
            ),
            surface: surface,
          ),
        ),
        textScaler: const TextScaler.linear(2),
      ),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('标准完整档仍渲染专辑列', (tester) async {
    await tester.pumpWidget(
      host(
        SizedBox(
          width: 760,
          child: Column(
            children: [
              const TrackTableHeader(),
              TrackRow(
                model: model(),
                surface: TrackRowSurface(
                  tableSpec: TrackRowColumnSpec.standard,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    expect(find.text('专辑'), findsOneWidget);
    expect(find.text('Album A'), findsOneWidget);
  });
}

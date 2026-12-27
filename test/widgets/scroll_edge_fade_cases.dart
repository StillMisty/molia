import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:molia/widgets/scroll_edge_fade.dart';

Widget _host(Widget child) => M3EMaterialApp(
  data: M3EThemeData.fromMaterial(ThemeData.light()),
  theme: ThemeData.light(),
  home: Scaffold(body: child),
);

class _BuildCounter extends StatelessWidget {
  const _BuildCounter(this.onBuild);

  final VoidCallback onBuild;

  @override
  Widget build(BuildContext context) {
    onBuild();
    return const SizedBox(width: 400, height: 32);
  }
}

void main() {
  testWidgets('ScrollEdgeFade 四向渐变：左 / 右与上 / 下同为边缘到内侧', (tester) async {
    for (final edge in FadeEdge.values) {
      await tester.pumpWidget(
        _host(
          SizedBox(
            width: 80,
            height: 40,
            child: ScrollEdgeFade(edge: edge, extent: 24),
          ),
        ),
      );
      final box = tester.widget<DecoratedBox>(
        find.descendant(
          of: find.byType(ScrollEdgeFade),
          matching: find.byType(DecoratedBox),
        ),
      );
      final gradient =
          (box.decoration as BoxDecoration).gradient! as LinearGradient;
      final expectedBegin = switch (edge) {
        FadeEdge.top => Alignment.topCenter,
        FadeEdge.bottom => Alignment.bottomCenter,
        FadeEdge.left => Alignment.centerLeft,
        FadeEdge.right => Alignment.centerRight,
      };
      final expectedEnd = switch (edge) {
        FadeEdge.top => Alignment.bottomCenter,
        FadeEdge.bottom => Alignment.topCenter,
        FadeEdge.left => Alignment.centerRight,
        FadeEdge.right => Alignment.centerLeft,
      };
      expect(gradient.begin, expectedBegin, reason: '$edge begin');
      expect(gradient.end, expectedEnd, reason: '$edge end');
    }
  });

  testWidgets('横向渐隐只在可滚动方向显示，滚动后更新且不重建内容子树', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    var builds = 0;

    await tester.pumpWidget(
      _host(
        Center(
          child: SizedBox(
            width: 200,
            child: HorizontalScrollEdgeFade(
              extent: 20,
              child: SingleChildScrollView(
                controller: controller,
                scrollDirection: Axis.horizontal,
                child: _BuildCounter(() => builds++),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(builds, 1);
    expect(
      find.byWidgetPredicate(
        (w) => w is ScrollEdgeFade && w.edge == FadeEdge.right,
      ),
      findsOneWidget,
      reason: '右侧还有内容时显示右缘渐隐',
    );
    expect(
      find.byWidgetPredicate(
        (w) => w is ScrollEdgeFade && w.edge == FadeEdge.left,
      ),
      findsNothing,
    );

    controller.jumpTo(100);
    await tester.pump();
    expect(
      find.byWidgetPredicate(
        (w) => w is ScrollEdgeFade && w.edge == FadeEdge.left,
      ),
      findsOneWidget,
      reason: '向右滚动后左缘也可继续回滚',
    );
    expect(
      find.byWidgetPredicate(
        (w) => w is ScrollEdgeFade && w.edge == FadeEdge.right,
      ),
      findsOneWidget,
    );
    expect(builds, 1, reason: '仅渐隐覆盖层更新，内容子树不重建');

    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pump();
    expect(
      find.byWidgetPredicate(
        (w) => w is ScrollEdgeFade && w.edge == FadeEdge.left,
      ),
      findsOneWidget,
    );
    expect(
      find.byWidgetPredicate(
        (w) => w is ScrollEdgeFade && w.edge == FadeEdge.right,
      ),
      findsNothing,
      reason: '滚到末尾后右侧不再显示渐隐',
    );
    expect(builds, 1);
  });

  testWidgets('内容未溢出时两侧都不显示渐隐', (tester) async {
    await tester.pumpWidget(
      _host(
        Center(
          child: SizedBox(
            width: 300,
            child: HorizontalScrollEdgeFade(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: const SizedBox(width: 120, height: 32),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.byType(ScrollEdgeFade), findsNothing);
  });
}

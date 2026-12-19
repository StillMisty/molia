import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:molia/widgets/inline_playing_title.dart';
import 'package:molia/widgets/playing_indicator.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Widget host(Widget child) => M3EMaterialApp(
    data: M3EThemeData.fromMaterial(ThemeData.light()),
    theme: ThemeData.light(),
    home: Scaffold(body: Center(child: child)),
  );

  Widget title({
    Object identity = 'track-a',
    bool isCurrent = false,
    bool isPlaying = false,
    bool reduceMotion = false,
  }) => host(
    MediaQuery(
      data: MediaQueryData(disableAnimations: reduceMotion),
      child: SizedBox(
        width: 220,
        child: InlinePlayingTitle(
          identity: identity,
          title: 'Song',
          style: const TextStyle(fontSize: 16),
          color: const Color(0xFF202020),
          currentColor: const Color(0xFF0055AA),
          isCurrent: isCurrent,
          isPlaying: isPlaying,
        ),
      ),
    ),
  );

  testWidgets('当前曲目音柱展开与收起都保留过渡', (tester) async {
    await tester.pumpWidget(title());
    final double hiddenX = tester.getTopLeft(find.text('Song')).dx;
    expect(find.byType(AnimatedPlayingIndicator), findsNothing);

    await tester.pumpWidget(title(isCurrent: true));
    expect(find.byType(AnimatedPlayingIndicator), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 500));
    final double shownX = tester.getTopLeft(find.text('Song')).dx;
    expect(shownX, greaterThan(hiddenX + 10));

    await tester.pumpWidget(title());
    await tester.pump();
    expect(
      find.byType(AnimatedPlayingIndicator),
      findsOneWidget,
      reason: '收起动画结束前离场层仍在树上',
    );
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(AnimatedPlayingIndicator), findsNothing);
    expect(
      tester.getTopLeft(find.text('Song')).dx,
      moreOrLessEquals(hiddenX, epsilon: 0.5),
    );
  });

  testWidgets('曲目身份变化时直接落位，不沿用上一首的过场', (tester) async {
    await tester.pumpWidget(title(identity: 'track-a', isCurrent: true));
    await tester.pump(const Duration(milliseconds: 500));
    final double baseX = tester.getTopLeft(find.text('Song')).dx - 18;

    await tester.pumpWidget(title(identity: 'track-b'));
    await tester.pump();
    expect(find.byType(AnimatedPlayingIndicator), findsNothing);
    expect(tester.getTopLeft(find.text('Song')).dx, baseX);

    await tester.pumpWidget(title(identity: 'track-c', isCurrent: true));
    await tester.pump();
    expect(find.byType(AnimatedPlayingIndicator), findsOneWidget);
    expect(tester.getTopLeft(find.text('Song')).dx, baseX + 18);
  });

  testWidgets('减弱动效时音柱显隐与摆动都不跑过渡', (tester) async {
    await tester.pumpWidget(
      title(isCurrent: true, isPlaying: true, reduceMotion: true),
    );
    await tester.pump();
    expect(find.byType(AnimatedPlayingIndicator), findsOneWidget);
    expect(tester.hasRunningAnimations, isFalse);

    await tester.pumpWidget(title(reduceMotion: true));
    await tester.pump();
    expect(find.byType(AnimatedPlayingIndicator), findsNothing);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('暂停后滑行到定格相位，恢复从同一相位续跑', (tester) async {
    Widget indicator({required bool playing}) =>
        host(AnimatedPlayingIndicator(isPlaying: playing));

    Future<void> pumpFrames(Duration total) async {
      const step = Duration(milliseconds: 16);
      for (var elapsed = Duration.zero; elapsed < total; elapsed += step) {
        await tester.pump(step);
      }
    }

    await tester.pumpWidget(indicator(playing: true));
    await tester.pump();
    final wave = tester
        .widget<PlayingIndicator>(find.byType(PlayingIndicator))
        .wave;
    await pumpFrames(const Duration(milliseconds: 500));
    final double beforePause = wave.value;
    expect(beforePause, greaterThan(0.2));

    await tester.pumpWidget(indicator(playing: false));
    await pumpFrames(const Duration(milliseconds: 500));
    final double frozen = wave.value;
    expect(frozen, greaterThan(beforePause), reason: '暂停时仍按当前速度滑行一段');
    expect(tester.hasRunningAnimations, isFalse);

    await tester.pump(const Duration(milliseconds: 200));
    expect(wave.value, frozen);

    await tester.pumpWidget(indicator(playing: true));
    await pumpFrames(const Duration(milliseconds: 160));
    expect(wave.value, greaterThan(frozen));
    expect(wave.value, lessThan(frozen + 0.25), reason: '恢复是平滑加速，不是重置回初始相位');
  });
}

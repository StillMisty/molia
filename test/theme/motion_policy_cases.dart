import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:molia/theme/motion_policy.dart';

void main() {
  testWidgets('reduceMotionOf 只订阅 disableAnimations / reduceMotion 分面', (
    tester,
  ) async {
    var builds = 0;
    var reduce = false;
    final probe = Builder(
      builder: (context) {
        builds++;
        reduce = reduceMotionOf(context);
        return const SizedBox.shrink();
      },
    );

    Widget host(MediaQueryData data) => MediaQuery(data: data, child: probe);

    await tester.pumpWidget(host(const MediaQueryData()));
    expect(reduce, isFalse);
    expect(builds, 1);

    // 改尺寸 / 键盘 inset / padding 等无关分面：不触发依赖组件重建。
    await tester.pumpWidget(
      host(
        const MediaQueryData(
          size: Size(600, 900),
          viewInsets: EdgeInsets.only(bottom: 300),
          padding: EdgeInsets.all(24),
        ),
      ),
    );
    expect(reduce, isFalse);
    expect(builds, 1, reason: '无关字段变化不应让依赖 reduceMotionOf 的组件重建');

    await tester.pumpWidget(
      host(
        const MediaQueryData(
          size: Size(600, 900),
          viewInsets: EdgeInsets.only(bottom: 300),
          disableAnimations: true,
        ),
      ),
    );
    expect(reduce, isTrue);
    expect(builds, 2);

    // reduceMotion 分面单独变化也重建，二者任一为 true 即减弱。
    await tester.pumpWidget(
      host(
        const MediaQueryData(
          size: Size(600, 900),
          disableAnimations: true,
          reduceMotion: true,
        ),
      ),
    );
    expect(reduce, isTrue);
    expect(builds, 3);

    await tester.pumpWidget(
      host(
        const MediaQueryData(
          size: Size(600, 900),
          disableAnimations: false,
          reduceMotion: true,
        ),
      ),
    );
    expect(reduce, isTrue);
    expect(builds, 4);

    await tester.pumpWidget(host(const MediaQueryData()));
    expect(reduce, isFalse);
    expect(builds, 5);
  });

  testWidgets('没有 MediaQuery 时按未开启减弱动效处理', (tester) async {
    var reduce = true;
    await tester.pumpWidget(
      Builder(
        builder: (context) {
          reduce = reduceMotionOf(context);
          return const SizedBox.shrink();
        },
      ),
    );
    expect(reduce, isFalse);
  });
}

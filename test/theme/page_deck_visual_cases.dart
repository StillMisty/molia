import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:molia/theme/app_theme.dart';
import 'package:molia/widgets/m3e_page_route.dart';
import 'package:molia/widgets/modal_page_navigator.dart';

import '../support/back_ownership_test_support.dart';
import '../support/painted_frames.dart';

/// 酷安式横滑预测返回的像素级回归（ADR-0050）：
/// - 跟手时顶页透明，露出的父页真实可见，并按 0.5×(1−p) 主题 scrim 压暗；
/// - 父页按 -direction×width×0.25×(1−p) 视差移动（像素标记验证）；
/// - 程序化 push / pop 转换期间未覆盖边角不泄漏点击给下层，顶页自身仍可点；
/// - 弹层内子页露出上一页并裁在弹层作用域内。

void main() {
  const parentRed = Color(0xFFD00000);
  const markerYellow = Color(0xFFFFFF00);
  const topBlue = Color(0xFF0000D0);

  Widget parentPattern(String textKey) => Stack(
    key: ValueKey<String>(textKey),
    children: const <Widget>[
      Positioned.fill(child: ColoredBox(color: parentRed)),
      // 黄色标记验证父页视差：p=0.7 时父页左移 30px，标记从 100→70。
      Positioned(
        left: 100,
        top: 0,
        bottom: 0,
        width: 40,
        child: ColoredBox(color: markerYellow),
      ),
    ],
  );

  testWidgets('根栈：横滑时父页按 0.5×(1-p) 压暗且视差左移（像素）', (tester) async {
    usePaintedFrames();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    _useView(tester, const Size(400, 800));
    final theme = buildAppThemeData(
      ColorScheme.fromSeed(seedColor: const Color(0xFF2196F3)),
    );
    final boundaryKey = GlobalKey();
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      scopedBackOwnership(
        RepaintBoundary(
          key: boundaryKey,
          child: M3EMaterialApp(
            data: buildM3EThemeData(theme),
            theme: theme,
            darkTheme: theme,
            navigatorKey: navigatorKey,
            home: parentPattern('parent'),
          ),
        ),
      ),
    );
    navigatorKey.currentState!.push(
      M3EPageRoute<void>(
        builder: (_) =>
            const ColoredBox(color: topBlue, child: SizedBox.expand()),
      ),
    );
    await tester.pumpAndSettle();
    await _gestureStart(tester);
    // touch 绝对物理 x=280（dpr=1、left=0、宽 400）→ p = 0.7。
    await _gestureUpdate(tester, x: 280, progress: 0.7);

    // p=0.7：父页 scrim alpha=0.15，红色 208→约 177。
    final redPixel = await _pixelAt(tester, boundaryKey, 150, 400);
    expect(
      redPixel.r,
      inInclusiveRange(165, 190),
      reason: '父页按 0.5×(1-0.7)=0.15 的黑色 scrim 压暗（208×0.85≈177）',
    );
    expect(redPixel.g, lessThan(20));
    expect(redPixel.b, lessThan(20));

    // 视差 -0.25×400×(1-0.7)=-30px：黄色标记 [100,140] → [70,110]。
    final yellowPixel = await _pixelAt(tester, boundaryKey, 90, 400);
    expect(yellowPixel.r, greaterThan(190));
    expect(yellowPixel.g, greaterThan(190));
    expect(yellowPixel.b, lessThan(30));

    // 顶页左边界严格在 dx=280 处，x=320 仍是顶页蓝色。
    final topPixel = await _pixelAt(tester, boundaryKey, 320, 400);
    expect(topPixel.r, lessThan(30));
    expect(topPixel.g, lessThan(30));
    expect(topPixel.b, greaterThan(170));
  });

  testWidgets('弹层内子页：露出上一页并按同一遮罩 / 视差公式（像素）', (tester) async {
    usePaintedFrames();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    _useView(tester, const Size(400, 800));
    final theme = buildAppThemeData(
      ColorScheme.fromSeed(seedColor: const Color(0xFF2196F3)),
    );
    final boundaryKey = GlobalKey();
    final rootNavigator = GlobalKey<NavigatorState>();
    final innerNavigator = GlobalKey<NavigatorState>();
    final coordinator = ModalNavigatorBackCoordinator();
    await tester.pumpWidget(
      scopedBackOwnership(
        RepaintBoundary(
          key: boundaryKey,
          child: M3EMaterialApp(
            data: buildM3EThemeData(theme),
            theme: theme,
            darkTheme: theme,
            navigatorKey: rootNavigator,
            home: const Scaffold(body: SizedBox.expand()),
          ),
        ),
      ),
    );
    rootNavigator.currentState!.push(
      _ModalHostRoute(
        child: ModalPageNavigatorShell(
          navigatorKey: innerNavigator,
          backCoordinator: coordinator,
          initialPageBuilder: (context, _) => parentPattern('modalParent'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    innerNavigator.currentState!.push(
      M3EPageRoute<void>(
        builder: (_) =>
            const ColoredBox(color: topBlue, child: SizedBox.expand()),
      ),
    );
    await tester.pumpAndSettle();
    await _gestureStart(tester);
    await _gestureUpdate(tester, x: 280, progress: 0.7);

    final redPixel = await _pixelAt(tester, boundaryKey, 150, 400);
    expect(redPixel.r, inInclusiveRange(165, 190));
    expect(redPixel.g, lessThan(20));
    expect(redPixel.b, lessThan(20));
    final yellowPixel = await _pixelAt(tester, boundaryKey, 90, 400);
    expect(yellowPixel.r, greaterThan(190));
    expect(yellowPixel.g, greaterThan(190));
    expect(yellowPixel.b, lessThan(30));
    final topPixel = await _pixelAt(tester, boundaryKey, 320, 400);
    expect(topPixel.r, lessThan(30));
    expect(topPixel.g, lessThan(30));
    expect(topPixel.b, greaterThan(170));

    final clip = tester.widget<ClipRRect>(
      find
          .ancestor(
            of: find.byWidgetPredicate(
              (widget) => widget is ColoredBox && widget.color == topBlue,
            ),
            matching: find.byType(ClipRRect),
          )
          .first,
    );
    expect(clip.clipBehavior, Clip.antiAlias);
    expect(
      clip.borderRadius,
      BorderRadius.circular(M3EShapes.large),
      reason: '弹层内子页恒定裁剪在较小作用域上限内，不套设备大圆角',
    );
  });

  testWidgets('程序化 push / pop 转换期间不泄漏点击给下层，顶页自身仍可点', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    _useView(tester, const Size(800, 600));
    final theme = buildAppThemeData(
      ColorScheme.fromSeed(seedColor: const Color(0xFF2196F3)),
    );
    final navigatorKey = GlobalKey<NavigatorState>();
    var rootTaps = 0;
    var topTaps = 0;
    await tester.pumpWidget(
      scopedBackOwnership(
        M3EMaterialApp(
          data: buildM3EThemeData(theme),
          theme: theme,
          darkTheme: theme,
          navigatorKey: navigatorKey,
          home: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => rootTaps++,
            child: const SizedBox.expand(),
          ),
        ),
      ),
    );
    navigatorKey.currentState!.push(
      M3EPageRoute<void>(
        builder: (_) => ColoredBox(
          color: const Color(0xFFFFFFFF),
          child: Center(
            child: SizedBox(
              width: 100,
              height: 100,
              child: GestureDetector(
                key: const Key('pageDeckTopButton'),
                behavior: HitTestBehavior.opaque,
                onTap: () => topTaps++,
                child: const ColoredBox(color: topBlue),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    // 顶页自身按钮随 Transform 变换后仍可命中，遮挡层不吞掉顶页内容。
    final topButtonCenter = tester.getCenter(
      find.byKey(const Key('pageDeckTopButton')),
    );
    await tester.tapAt(topButtonCenter);
    await tester.pump();
    expect(topTaps, 1);
    expect(rootTaps, 0);

    // 顶页向右平移后左侧空出的边角不能点到下层页面。
    await tester.tapAt(const Offset(10, 300));
    await tester.pump();
    expect(rootTaps, 0, reason: 'push 转换期间下层页面不可接收点击');

    await tester.pumpAndSettle();
    navigatorKey.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tapAt(const Offset(10, 300));
    await tester.pump();
    expect(rootTaps, 0, reason: 'pop 反向期间 framework barrier 被忽略，仍需由过渡层命中遮挡兜住');

    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(10, 300));
    await tester.pump();
    expect(rootTaps, 1, reason: '路由完全离开后下层恢复可点');
  });
}

void _useView(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _gestureStart(WidgetTester tester) async {
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    'flutter/backgesture',
    const StandardMethodCodec().encodeMethodCall(
      const MethodCall('startBackGesture', <String, dynamic>{
        'touchOffset': <double>[5.0, 400.0],
        'progress': 0.0,
        'swipeEdge': 0,
      }),
    ),
    (_) {},
  );
  await tester.pump();
}

Future<void> _gestureUpdate(
  WidgetTester tester, {
  required double x,
  required double progress,
}) async {
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    'flutter/backgesture',
    const StandardMethodCodec().encodeMethodCall(
      MethodCall('updateBackGestureProgress', <String, dynamic>{
        'touchOffset': <double>[x, 400.0],
        'progress': progress,
        'swipeEdge': 0,
      }),
    ),
    (_) {},
  );
  await tester.pump();
}

Future<({int r, int g, int b, int a})> _pixelAt(
  WidgetTester tester,
  GlobalKey boundaryKey,
  int x,
  int y,
) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(boundaryKey),
  );
  final bytes = await tester.runAsync<Uint8List?>(() async {
    final ui.Image image = await boundary.toImage(pixelRatio: 1);
    final ByteData? data = await image.toByteData(
      format: ui.ImageByteFormat.rawRgba,
    );
    final int width = image.width;
    image.dispose();
    if (data == null) return null;
    final Uint8List raw = data.buffer.asUint8List();
    final int offset = (y * width + x) * 4;
    return Uint8List.fromList(<int>[
      raw[offset],
      raw[offset + 1],
      raw[offset + 2],
      raw[offset + 3],
    ]);
  });
  expect(bytes, isNotNull);
  return (r: bytes![0], g: bytes[1], b: bytes[2], a: bytes[3]);
}

class _ModalHostRoute extends PopupRoute<void> {
  _ModalHostRoute({required this.child});

  final Widget child;

  @override
  Color? get barrierColor => null;

  @override
  bool get barrierDismissible => false;

  @override
  String? get barrierLabel => null;

  @override
  Duration get transitionDuration => Duration.zero;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => child;
}

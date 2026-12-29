import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:molia/theme/app_theme.dart';
import 'package:molia/theme/page_deck_motion.dart';
import 'package:molia/widgets/m3e_page_route.dart';
import 'package:molia/widgets/modal_page_navigator.dart';

/// Page Deck 视觉与命中的像素级回归：
/// - 顶页过渡包装必须透明，不能在顶页之上铺全屏不透明底色把父页盖住；
/// - 父页 scrim 必须跟随父页缩放后的可视范围，不压到父页以外的层；
/// - 程序化 push / pop 转换期间，未覆盖的边角不能把点击漏给下层页面，
///   同时顶页自身内容仍可命中。
void main() {
  const parentRed = Color(0xFFD00000);
  const topBlue = Color(0xFF0000D0);

  testWidgets('根栈：跟手顶页透明，露出的父页真实可见', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    _useView(tester, const Size(400, 800));
    final theme = buildAppThemeData(
      ColorScheme.fromSeed(seedColor: const Color(0xFF2196F3)),
    );
    final boundaryKey = GlobalKey();
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundaryKey,
        child: M3EMaterialApp(
          data: buildM3EThemeData(theme),
          theme: theme,
          darkTheme: theme,
          navigatorKey: navigatorKey,
          home: const ColoredBox(color: parentRed, child: SizedBox.expand()),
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
    await _gestureUpdate(tester, x: 305, progress: 0.7);

    final exposed = await _pixelAt(tester, boundaryKey, 12, 400);
    expect(
      exposed.r,
      greaterThan(100),
      reason: '顶页按官方规格抬离露出的左侧必须是父页红色，不能是顶页 surface 底',
    );
    expect(exposed.g, lessThan(70));
    expect(exposed.b, lessThan(70));

    final topPixel = await _pixelAt(tester, boundaryKey, 300, 400);
    expect(topPixel.r, lessThan(60), reason: '顶页自身内容仍绘制在最上层');
    expect(topPixel.b, greaterThan(120));
  });

  testWidgets('弹层内子页：顶页透明露出父页，且父页 scrim 只裁在父页变换层内', (tester) async {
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
    );
    rootNavigator.currentState!.push(
      _ModalHostRoute(
        child: ModalPageNavigatorShell(
          navigatorKey: innerNavigator,
          backCoordinator: coordinator,
          initialPageBuilder: (context, _) =>
              const ColoredBox(color: parentRed, child: SizedBox.expand()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final shellContext = tester.element(find.byType(ModalPageNavigatorShell));
    final shellTheme = M3ETheme.of(shellContext);
    final expectedSurface = shellTheme.bottomSheetTheme.containerColor(
      shellTheme.colorScheme,
    );
    final surfaceArgb = expectedSurface.toARGB32();

    innerNavigator.currentState!.push(
      M3EPageRoute<void>(
        builder: (_) =>
            const ColoredBox(color: topBlue, child: SizedBox.expand()),
      ),
    );
    await tester.pumpAndSettle();
    await _gestureStart(tester);
    await _gestureUpdate(tester, x: 305, progress: 0.7);

    final exposed = await _pixelAt(tester, boundaryKey, 12, 400);
    expect(
      exposed.r,
      greaterThan(100),
      reason: '弹层内子页露出的区域必须是弹层内上一页，而不是顶层路由铺的宿主底色',
    );
    expect(exposed.g, lessThan(70));
    expect(exposed.b, lessThan(70));

    final topPixel = await _pixelAt(tester, boundaryKey, 300, 400);
    expect(topPixel.r, lessThan(60));
    expect(topPixel.b, greaterThan(120));

    // 回到接近满幅的 progress（0.05）：父页缩到 0.9525 时屏幕角落已超出
    // 父页可视范围；此处应看到 ModalPageNavigatorShell 外层兜底表面色，
    // 不被父页约 4.75% 的 scrim 额外压暗（旧实现 scrim 在缩放外会压暗全屏）。
    await _gestureUpdate(tester, x: 12, progress: 0.05);
    final parentFrame = PageDeckMotion.parentFrame(progress: 0.05);
    expect(parentFrame.scale, lessThan(1));
    final corner = await _pixelAt(tester, boundaryKey, 0, 0);
    expect(corner.r, closeTo((surfaceArgb >> 16) & 0xFF, 4));
    expect(corner.g, closeTo((surfaceArgb >> 8) & 0xFF, 4));
    expect(corner.b, closeTo(surfaceArgb & 0xFF, 4));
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

import 'package:flutter_test/flutter_test.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:molia/services/notification_service.dart';
import 'package:molia/widgets/app_message.dart';

import '../support/notification_recorder.dart';
import '../support/provider_test_scope.dart';

void main() {
  testWidgets('context-only 提示出口优先走注入的 NotificationService', (tester) async {
    final notifications = RecordingNotificationService();
    final scope = ProviderTestScope()..put<NotificationService>(notifications);
    await tester.pumpWidget(
      scope.wrap(
        M3EMaterialApp(
          data: M3EThemeData.fromMaterial(ThemeData.light()),
          theme: ThemeData.light(),
          home: Scaffold(
            body: Builder(
              builder: (context) => M3EButton.filled(
                onPressed: () {
                  showAppMessageFor(context, '已保存', success: true);
                  showAppMessageFor(context, '失败了', error: true);
                },
                label: const Text('go'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('go'));
    expect(notifications.messages, ['已保存', '失败了']);
  });

  testWidgets('无 ProviderScope 时回退到局部 M3ESnackbar 且不抛错', (tester) async {
    await tester.pumpWidget(
      M3EMaterialApp(
        data: M3EThemeData.fromMaterial(ThemeData.light()),
        theme: ThemeData.light(),
        home: Scaffold(
          body: Builder(
            builder: (context) => M3EButton.filled(
              onPressed: () => showAppMessageFor(context, '本地回退'),
              label: const Text('go'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('go'));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(M3ESnackbar.defaultController.isShowing, isTrue);
    M3ESnackbar.defaultController.dismiss();
    await tester.pumpAndSettle();
  });
}

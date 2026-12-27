/// 全应用统一提示出口。
///
/// 优先走组合根注入的 [NotificationService]（提示固定出现在窗口底栏，
/// 不随弹层 / 嵌套 Navigator 层级变化）；无 ProviderScope / 宿主未注入
/// （独立挂载的弹层、单页测试预览）时回退到当前 context 的 `M3ESnackbar`。
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../providers/app_providers.dart';
import '../services/notification_service.dart';

/// 从当前 context 解析注入的 [NotificationService]；没有 ProviderScope
/// 或未登记服务时返回 null（调用方回退到局部 Snackbar）。
NotificationService? maybeAppNotificationService(BuildContext context) {
  try {
    return ProviderScope.containerOf(
      context,
      listen: false,
    ).read(maybeNotificationServiceProvider);
  } on StateError {
    return null;
  }
}

/// 统一提示出口（context-only）：页面 / widget / 弹层不需要持有 [WidgetRef]。
void showAppMessageFor(
  BuildContext context,
  String message, {
  bool error = false,
  bool success = false,
}) {
  showAppMessageWith(
    context,
    maybeAppNotificationService(context),
    message,
    error: error,
    success: success,
  );
}

/// 既有 `WidgetRef` 形态：与 [showAppMessageFor] 共用同一套分发。
void showAppMessage(
  BuildContext context,
  WidgetRef ref,
  String message, {
  bool error = false,
  bool success = false,
}) {
  showAppMessageWith(
    context,
    ref.read(maybeNotificationServiceProvider),
    message,
    error: error,
    success: success,
  );
}

/// 已解析提示出口时使用（在 await 之前取好 [NotificationService]，避免
/// 弹层 / 异步回调之后 context 失效）；未注入服务时同样回退局部 Snackbar。
void showAppMessageWith(
  BuildContext context,
  NotificationService? notifications,
  String message, {
  bool error = false,
  bool success = false,
}) {
  if (notifications == null) {
    if (!context.mounted) return;
    M3ESnackbar.show(context, message: message);
    return;
  }
  if (error) {
    notifications.showErrorSnackBar(message);
  } else if (success) {
    notifications.showSuccessSnackBar(message);
  } else {
    notifications.showSnackBar(message);
  }
}

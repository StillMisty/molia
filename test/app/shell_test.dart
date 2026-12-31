import 'package:flutter_test/flutter_test.dart';

import 'adaptive_layout_cases.dart' as app_adaptive_layout;
import 'app_lifecycle_coordinator_cases.dart' as app_app_lifecycle_coordinator;
import 'compact_shell_cases.dart' as app_compact_shell;
import 'themed_app_cases.dart' as app_themed_app;
import 'shell_presentation_cases.dart' as app_shell_presentation;
import 'shell_scroll_hide_cases.dart' as app_shell_scroll_hide;
import 'shell_swipe_cases.dart' as app_shell_swipe;
import 'bootstrap/desktop_stack_cases.dart' as app_bootstrap_desktop_stack;
import 'bootstrap/local_library_gate_cases.dart'
    as app_bootstrap_local_library_gate;

void main() {
  group('adaptive layout', app_adaptive_layout.main);
  group('app lifecycle coordinator', app_app_lifecycle_coordinator.main);
  group('compact shell', app_compact_shell.main);
  group('themed app', app_themed_app.main);
  group('shell presentation', app_shell_presentation.main);
  group('shell swipe', app_shell_swipe.main);
  group('shell scroll hide', app_shell_scroll_hide.main);
  group('desktop stack', app_bootstrap_desktop_stack.main);
  group('local library gate', app_bootstrap_local_library_gate.main);
}

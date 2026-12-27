import 'package:flutter_test/flutter_test.dart';

import 'battery_probe_cases.dart' as services_battery_probe;
import 'window/playback_menu_cases.dart' as services_window_playback_menu;
import 'window/single_instance_cases.dart' as services_window_single_instance;
import 'window/taskbar_thumb_bar_cases.dart'
    as services_window_taskbar_thumb_bar;
import 'window/tray_tooltip_cases.dart' as services_window_tray_tooltip;
import 'memory/app_memory_manager_cases.dart'
    as services_memory_app_memory_manager;

void main() {
  group('battery probe', services_battery_probe.main);
  group('playback menu', services_window_playback_menu.main);
  group('single instance', services_window_single_instance.main);
  group('taskbar thumb bar', services_window_taskbar_thumb_bar.main);
  group('tray tooltip', services_window_tray_tooltip.main);
  group('app memory manager', services_memory_app_memory_manager.main);
}

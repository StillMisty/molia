import 'package:flutter_test/flutter_test.dart';

import 'app_design_components_cases.dart' as widgets_app_design_components;
import 'app_message_cases.dart' as widgets_app_message;
import 'scroll_edge_fade_cases.dart' as widgets_scroll_edge_fade;

void main() {
  group('app design components', widgets_app_design_components.main);
  group('app message', widgets_app_message.main);
  group('scroll edge fade', widgets_scroll_edge_fade.main);
}

import 'package:flutter_test/flutter_test.dart';

import 'contrast_cases.dart' as theme_contrast;
import 'motion_policy_cases.dart' as theme_motion_policy;
import 'predictive_back_cases.dart' as theme_predictive_back;
import 'theme_cache_cases.dart' as theme_cache;
import 'typography_cases.dart' as theme_typography;

void main() {
  group('contrast', theme_contrast.main);
  group('motion policy', theme_motion_policy.main);
  group('predictive back', theme_predictive_back.main);
  group('theme cache', theme_cache.main);
  group('typography', theme_typography.main);
}

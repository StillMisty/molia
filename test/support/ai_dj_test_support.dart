/// AI 推歌组件测试的存储支撑。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:molia/services/ai/ai_recommendation_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 组件测试用推荐历史存储：批次写进显式注入的临时目录。
///
/// 不再走 prefs 回退：默认在系统临时目录创建独立目录并在测试结束后清理，
/// 调用方也可以传入共享目录。
AiRecommendationStore testAiRecommendationStore({
  SharedPreferences? preferences,
  Directory? directory,
}) {
  final dir = directory ?? _createTempDirectory();
  return AiRecommendationStore(
    preferences: preferences,
    directoryProvider: () async => dir,
    synchronousFileIo: true,
  );
}

Directory _createTempDirectory() {
  final dir = Directory.systemTemp.createTempSync('molia-ai-history-test-');
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  return dir;
}

/// SAF bridge 的装配入口：Android 走 Pigeon channel。
library;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;

import '../../platform/pigeon/saf_adapter.dart';
import 'pigeon_saf_bridge.dart';
import 'saf_bridge.dart';

/// 创建当前平台的 SAF 端口。
///
/// - Android：Pigeon channel；
/// - 其它平台：没有 SAF，返回 null（调用方继续走 dart:io 文件树）。
SafBridge? createSafBridge({SafPigeonTransport? pigeon, bool? isAndroid}) {
  final android = isAndroid ?? defaultTargetPlatform == TargetPlatform.android;
  if (!android) return null;
  return PigeonSafBridge(pigeon ?? PigeonSafAdapter());
}

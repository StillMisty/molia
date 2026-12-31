/// 本地导入文件的稳定身份规则（纯 Dart，无 drift / Flutter 依赖）。
///
/// 为什么独立成模块：下载记录、封面键、扫描器与重定位都要共用同一条规则，
/// 避免各处手写前缀判断。下载副本的 `local:<原音源键>`（如 `local:wy:123`）
/// 不属于导入身份，它仍按在线曲目处理。
library;

import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

/// 导入身份前缀（`file:<uuid v4>`）。
const String kLocalKeyPrefix = 'file:';

/// 是否为稳定本地身份（`file:<uuid>`）。
bool isStableLocalKey(String value) => value.startsWith(kLocalKeyPrefix);

/// 路径比较键：平台大小写规则（Windows / macOS 不敏感，Linux / Android
/// 敏感），只用于比较与去重；存库 / 展示保留用户看到的原始大小写。
///
/// macOS 的个例（大小写敏感卷）按不敏感处理，是有意接受的边界。
String localPathKey(String path) {
  final normalized = p.normalize(path);
  return Platform.isWindows || Platform.isMacOS
      ? normalized.toLowerCase()
      : normalized;
}

/// 是否为「设备本地」封面键：仅导入稳定身份 `file:<uuid>`。
///
/// 下载副本的 `local:<原音源键>`（如 `local:wy:123`）不属于此列——它仍按
/// 在线曲目封面同步。
bool isDeviceLocalCoverKey(String key) => isStableLocalKey(key);

final Random _secureRandom = Random.secure();

/// 生成 `file:<uuid v4>`。
///
/// 项目没有直接的 uuid 依赖（只有传递依赖，不能 import）；随机源与格式在
/// 这里实现，测试可注入 [random] 得到确定值。
String newLocalKey([Random? random]) {
  final source = random ?? _secureRandom;
  final bytes = List<int>.generate(16, (_) => source.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40; // version 4
  bytes[8] = (bytes[8] & 0x3f) | 0x80; // variant 10xx
  String hex(int from, int length) => [
    for (var i = from; i < from + length; i++)
      bytes[i].toRadixString(16).padLeft(2, '0'),
  ].join();
  return '$kLocalKeyPrefix${hex(0, 4)}-${hex(4, 2)}-${hex(6, 2)}-'
      '${hex(8, 2)}-${hex(10, 6)}';
}

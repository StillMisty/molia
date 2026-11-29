/// 应用 / 运行环境信息（不读取设备名、账号、广告 ID 等唯一标识）。
library;

import 'dart:io';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kDebugMode, kProfileMode;
import 'package:package_info_plus/package_info_plus.dart';

import '../../platform/abi.dart';
import 'diagnostics_bundle.dart';

String? _cachedVersionLabel;

/// 当前应用版本号（与 [DiagnosticsAppInfo.version] 同源），失败回退 `unknown`。
///
/// 会话退出标记在每次生命周期变化时都要写版本，不能每次都过平台通道；成功的
/// 结果进程内缓存。失败不缓存：平台通道可能比首次调用晚就绪，下次再试。
Future<String> readAppVersionLabel() async {
  final cached = _cachedVersionLabel;
  if (cached != null) return cached;
  try {
    final version = (await PackageInfo.fromPlatform()).version.trim();
    if (version.isNotEmpty) return _cachedVersionLabel = version;
  } catch (_) {
    // 测试 / 受限宿主没有平台包信息：用 unknown 继续。
  }
  return 'unknown';
}

/// 包信息 / 平台 / OS / ABI / 语言 / 构建模式 / 更新渠道。
class DiagnosticsAppInfoGatherer {
  DiagnosticsAppInfoGatherer({this._updateChannel, this._updateAutoCheck});

  final String Function()? _updateChannel;
  final bool Function()? _updateAutoCheck;
  Future<DiagnosticsAppInfo>? _cached;

  /// 读取一次并缓存；平台包信息不可用时回退 unknown，不抛异常。
  Future<DiagnosticsAppInfo> load() => _cached ??= _load();

  Future<DiagnosticsAppInfo> _load() async {
    final version = await readAppVersionLabel();
    var buildNumber = 'unknown';
    var packageName = 'unknown';
    try {
      final info = await PackageInfo.fromPlatform();
      buildNumber = info.buildNumber;
      packageName = info.packageName;
    } catch (_) {
      // 测试 / 受限宿主没有平台包信息：用 unknown 继续导出。
    }
    String abi;
    try {
      abi = currentAbiLabel();
    } catch (_) {
      abi = 'unknown';
    }
    return DiagnosticsAppInfo(
      version: version,
      buildNumber: buildNumber,
      packageName: packageName,
      platform: _platformName(defaultTargetPlatform),
      osVersion: Platform.operatingSystemVersion,
      abi: abi,
      locale: Platform.localeName,
      buildMode: kDebugMode ? 'debug' : (kProfileMode ? 'profile' : 'release'),
      updateChannel: _updateChannel?.call() ?? 'unknown',
      updateAutoCheck: _updateAutoCheck?.call() ?? false,
    );
  }

  static String _platformName(TargetPlatform platform) => switch (platform) {
    TargetPlatform.android => 'android',
    TargetPlatform.iOS => 'ios',
    TargetPlatform.linux => 'linux',
    TargetPlatform.macOS => 'macos',
    TargetPlatform.windows => 'windows',
    TargetPlatform.fuchsia => 'fuchsia',
  };
}

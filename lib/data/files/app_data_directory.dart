/// 应用数据目录的唯一解析入口（数据库 / 缓存 / 用户数据 / 日志 / 锁文件）。
///
/// **Windows 规范**：本机、当前用户、不随账号漫游、可能很大的数据（SQLite、
/// 缓存、下载记录、日志、会话、单实例锁）放 LocalAppData；Roaming 只放小的
/// 用户偏好（设置仍在 SharedPreferences 的 Roaming 目录）。旧 Roaming 锁只在
/// 升级守卫里读取一次，不是主锁路径。
///
/// 其余平台用应用支持目录：它是本机持久目录，不会被系统当缓存清理。
/// Windows 当前目录 = `getApplicationCacheDirectory()`（path_provider 返回
/// `%LOCALAPPDATA%\top.stillmisty\molia`）。
library;

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

bool _usesWindowsLocalAppData(TargetPlatform platform) =>
    platform == TargetPlatform.windows;

/// 应用数据目录。
///
/// [platform] / [windowsDirectory] / [supportDirectory] 仅测试注入目录解析
/// （生产不传）。
Future<Directory> appDataDirectory({
  TargetPlatform? platform,
  Future<Directory> Function()? windowsDirectory,
  Future<Directory> Function()? supportDirectory,
}) async {
  if (!_usesWindowsLocalAppData(platform ?? defaultTargetPlatform)) {
    return (supportDirectory ?? getApplicationSupportDirectory)();
  }
  return (windowsDirectory ?? getApplicationCacheDirectory)();
}

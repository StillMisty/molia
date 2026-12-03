import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:nativeapi/nativeapi.dart'
    show Application, ApplicationSecondInstanceEvent, ListenerId;

import 'single_instance_policy.dart';
import 'window_chrome.dart';

/// 桌面单实例：nativeapi 锁 + 第二实例 IPC 的 Dart 适配层。
///
/// 只保留两个角色：拿到锁的主实例继续启动；锁被拒绝的第二实例请主实例显示
/// 窗口后退出。nativeapi 0.6.3 的 `requestSingleInstanceLock` 用同一个 false
/// 表示「已有实例」和「锁创建失败」，没有错误码可区分，因此 false 一律按
/// secondary 处理。后端不支持 / 监听安装失败 / 调用抛异常仍按 primary 继续：
/// 这些是明确可判定的「功能不可用」，不是锁冲突。
class SingleInstance {
  SingleInstance({
    SingleInstanceBackend? backend,
    SingleInstancePolicy? policy,
    Future<void> Function()? showWindow,
  }) : _backend = backend ?? NativeSingleInstanceBackend(),
       _policy = policy ?? _currentPolicy(),
       _showWindow = showWindow ?? WindowChrome.show;

  /// 与 Windows AUMID / Linux desktop 文件一致的稳定应用 id。
  static const String identifier = 'top.stillmisty.molia';

  /// 自动化逃生口：`tool/agent/*.sh` 启动的测试 / 开发实例必须能与本机
  /// 开发实例并存（否则集成测试会被单实例逻辑直接退出）。
  static const String disableEnvKey = 'MOLIA_SINGLE_INSTANCE_DISABLED';

  /// 全进程共用的一份（组合根只经 [acquire] 访问）。
  static final SingleInstance instance = SingleInstance();

  static final Logger _logger = Logger('molia.single_instance');

  final SingleInstanceBackend _backend;
  final SingleInstancePolicy _policy;
  final Future<void> Function() _showWindow;

  bool _listenerInstalled = false;
  bool _holdsLock = false;
  bool _released = false;

  /// 抢占单实例锁。
  ///
  /// 返回 [SingleInstanceRole.secondary] 时调用方应退出：此时窗口还没有显示，
  /// 不会闪窗。监听在请求锁之前装好，启动期间的第二实例请求也能落到主实例。
  Future<SingleInstanceRole> acquire() async {
    _released = false;
    if (!_policy.shouldEnforce) {
      _logSkip();
      return SingleInstanceRole.primary;
    }
    if (!_backend.isSupported) {
      _logger.fine('当前平台原生单实例不可用，按主实例继续');
      return SingleInstanceRole.primary;
    }

    try {
      await _backend.installSecondInstanceListener(_handleSecondInstance);
      _listenerInstalled = true;
    } catch (error) {
      // 没有监听就无法把后来启动聚焦到本进程：保守按主实例继续。
      _logger.warning('第二实例监听安装失败，按主实例继续：$error');
      return SingleInstanceRole.primary;
    }

    try {
      final acquired = _backend.requestLock(identifier);
      if (!acquired) {
        // 上游限制：false 也可能是锁创建失败（文件系统 / 权限 / 原生错误），
        // nativeapi 不暴露错误码，无法与「已有实例」区分。
        _logger.info('已有实例在运行（或上游锁不可用），第二实例退出');
        return SingleInstanceRole.secondary;
      }
      _holdsLock = true;
      _logger.info('单实例：本进程为主实例（pid $pid）');
      return SingleInstanceRole.primary;
    } catch (error) {
      // 调用本身抛错（原生未实现 / FFI 异常）可以明确判定为功能不可用：
      // 单实例不能阻断启动，按主实例继续。
      _logger.warning('单实例锁调用异常，按主实例继续：$error');
      return SingleInstanceRole.primary;
    }
  }

  /// 移除第二实例监听并释放锁；重复调用是空操作。
  ///
  /// 正常退出不需要调用：进程退出时 nativeapi / OS 会释放锁。
  Future<void> release() async {
    if (_released) return;
    if (!_listenerInstalled && !_holdsLock) return;
    _released = true;
    try {
      _backend.release();
    } catch (error) {
      _logger.fine('单实例释放失败：$error');
    }
    _listenerInstalled = false;
    _holdsLock = false;
  }

  void _logSkip() {
    if (_policy.disabled) {
      _logger.info('单实例已由 $disableEnvKey 关闭（测试 / 自动化实例）');
    } else if (_policy.debugBuild) {
      // 上游 nativeapi 0.6.3 的 hot restart 缺陷（libnativeapi/nativeapi#76）：
      // 修复前 debug 构建不启用单实例，否则普通 Flutter 开发会被打断。
      _logger.info('debug 构建跳过单实例（上游 hot restart 缺陷）');
    }
  }

  void _handleSecondInstance() {
    _logger.info('收到第二实例启动请求，显示主窗口');
    unawaited(_showMainWindow());
  }

  Future<void> _showMainWindow() async {
    try {
      await _showWindow();
    } catch (error) {
      _logger.warning('响应第二实例显示请求失败：$error');
    }
  }

  static SingleInstancePolicy _currentPolicy() => SingleInstancePolicy(
    supported: WindowChrome.isSupported,
    debugBuild: kDebugMode,
    disabled: Platform.environment[SingleInstance.disableEnvKey] == '1',
  );
}

/// nativeapi 的真实单实例后端。
///
/// 标识固定使用 [SingleInstance.identifier]，与 Windows AUMID / Linux desktop
/// 文件一致。Windows 的 nativeapi 锁是每会话命名 mutex + 命名管道；POSIX 是
/// flock + Unix socket。每会话限制是当前实现接受的代价（见 ADR-0042）。
class NativeSingleInstanceBackend implements SingleInstanceBackend {
  static final Logger _logger = Logger('molia.single_instance_native');

  ListenerId? _listenerId;
  bool _locked = false;

  @override
  bool get isSupported =>
      Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  @override
  Future<void> installSecondInstanceListener(
    void Function() onSecondInstance,
  ) async {
    _listenerId = Application.instance.addListener((event) {
      if (event is ApplicationSecondInstanceEvent) onSecondInstance();
    });
  }

  @override
  bool requestLock(String identifier) {
    // 本版不向主实例转发 shell 参数，固定传空列表（ADR-0042）。
    final acquired = Application.instance.requestSingleInstanceLock(
      identifier,
      const <String>[],
    );
    _locked = acquired;
    return acquired;
  }

  @override
  void release() {
    final listener = _listenerId;
    _listenerId = null;
    if (listener != null) {
      try {
        Application.instance.removeListener(listener);
      } catch (error) {
        _logger.fine('移除第二实例监听失败：$error');
      }
    }
    if (_locked) {
      _locked = false;
      try {
        Application.instance.releaseSingleInstanceLock();
      } catch (error) {
        _logger.fine('释放单实例锁失败：$error');
      }
    }
  }
}

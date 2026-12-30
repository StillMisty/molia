/// 曲库聚合的后台门控：把窗口存在态 / 生命周期翻转接到 provider 的暂停与恢复。
///
/// 依赖经回调注入：真正需要暂停 / 恢复时调用方才惰性读取 provider——前台
/// 启动不提前构造、不排 150ms 重建计时器，测试也可注入假回调直接断言接线。
library;

import 'dart:async';

import '../../../providers/local_library_provider.dart';
import '../../../services/app_presence.dart';

/// 曲库聚合暂停 / 恢复的可测门控。
///
/// 桌面托盘 / 最小化走 [wirePresence]（紧贴 [AppPresence]，不可见即暂停，
/// 恢复可见才补跑）；系统生命周期隐藏 / 恢复走 [onAppBackground] /
/// [onAppResume]（移动端总是暂停 / 恢复；桌面仅窗口可见时恢复，避免最小化 /
/// 托盘隐藏下被平台 resumed 事件提前唤醒）。
class LocalLibraryBackgroundGate {
  LocalLibraryBackgroundGate({
    required this.onPause,
    required this.onResume,
    AppPresence? presence,
  }) : _presence = presence ?? AppPresence.instance;

  /// 生产构造：仅在首次真正暂停 / 恢复时才调用 [localLibraryProvider]。
  factory LocalLibraryBackgroundGate.forProvider(
    LocalLibraryProvider Function() localLibraryProvider, {
    AppPresence? presence,
  }) => LocalLibraryBackgroundGate(
    onPause: () => localLibraryProvider().pauseForBackground(),
    onResume: () => localLibraryProvider().resumeFromBackground(),
    presence: presence,
  );

  final void Function() onPause;
  final Future<void> Function() onResume;
  final AppPresence _presence;

  /// 绑定窗口存在态监听。绑定瞬间已不可见才立即暂停；可见保持惰性不读取
  /// provider。最小化与托盘隐藏同样暂停（恢复可见前不重建）。
  void wirePresence() {
    _presence.addListener(_handlePresence);
    if (_presence.isBackgrounded) onPause();
  }

  void _handlePresence() {
    if (_presence.isVisible) {
      unawaited(onResume());
    } else {
      onPause();
    }
  }

  /// 系统生命周期进入后台（含桌面非 AppPresence 隐藏）：总是暂停。
  void onAppBackground() => onPause();

  /// 系统生命周期恢复：桌面窗口仍不可见（最小化 / 托盘隐藏）时不恢复。
  Future<void> onAppResume({required bool mobile}) async {
    if (!mobile && !_presence.isVisible) return;
    await onResume();
  }
}

/// 系统生命周期侧的曲库门控接线：移动端后台冷启动先暂停，前后台事件映射到
/// [LocalLibraryBackgroundGate]（桌面恢复仍受窗口可见性约束）。
class LocalLibraryLifecycleGate {
  LocalLibraryLifecycleGate({
    required bool mobilePowerPolicy,
    required bool initiallyForeground,
    required LocalLibraryBackgroundGate gate,
  }) : _mobile = mobilePowerPolicy,
       _gate = gate {
    if (mobilePowerPolicy && !initiallyForeground) {
      gate.onAppBackground();
    }
  }

  final bool _mobile;
  final LocalLibraryBackgroundGate _gate;

  void onAppBackground() => _gate.onAppBackground();

  Future<void> onAppResumed() => _gate.onAppResume(mobile: _mobile);
}

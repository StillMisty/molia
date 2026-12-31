/// Android 小组件更新适配器：Pigeon native interop（JNI）。
///
/// 只做平台守卫、payload 投影与失败静默；生成绑定见同目录
/// `widget.g.dart` / `widget.native_interop.g.dart` / `widget.g.jni.dart`。
/// 手写适配器刻意不与生成物同名（source_gen 会删除同名 `.g.dart`）。
///
/// 非 Android 为 no-op；native interop 不可用或调用失败时静默 no-op，不影响
/// 播放主流程。
library;

import 'dart:io' show Platform;

import 'widget.g.dart';

/// 当前缓存的 native interop 句柄；只在 Android 首次更新时解析。
WidgetApi? _nativeApi;

/// native interop 是否已确认不可用：不可用时后续调用直接静默返回，避免每次
/// 切歌都重新抛 / 捕获 JNI 解析异常。
bool _nativeInteropUnavailable = false;

/// 把调用方的 Map payload 投影成生成的 [WidgetPayload]。
///
/// 纯映射，供单测覆盖；文案由业务层决定，这里只保证类型安全（缺失 /
/// 类型不符时给空串，不用本地化文案）。
WidgetPayload widgetPayloadFromMap(Map<String, Object?> payload) {
  return WidgetPayload(
    songName: _stringOf(payload['songName']),
    artistName: _stringOf(payload['artistName']),
    albumArtUrl: _stringOf(payload['albumArtUrl']),
    isPlaying: payload['isPlaying'] == true,
  );
}

/// 更新 Android 小组件；非 Android 或任何失败时静默返回。
///
/// Pigeon native interop 在调用线程同步执行（根 isolate 即平台主线程）；
/// widget 更新是低频单向调用，不需要后台 isolate。
Future<void> updateAndroidWidget(Map<String, Object?> payload) async {
  if (!Platform.isAndroid || _nativeInteropUnavailable) return;
  try {
    final api = _nativeApi ??= WidgetApi.createWithNativeInteropApi();
    await api.update(widgetPayloadFromMap(payload));
  } catch (_) {
    _nativeInteropUnavailable = true;
    _nativeApi = null;
  }
}

String _stringOf(Object? value) => value is String ? value : '';

/// 独立缓存完成记录器：把「缓存写完 → 写本地索引」从播放服务的当前曲目
/// 生命周期里拿出来。
///
/// 移动端边播边缓存（`LockCachingAudioSource`）的下载在切歌后仍可能继续；
/// 若完成监听随旧源取消，文件已完整落位却不会写索引。本 recorder 由 app
/// 生命周期持有，切歌不取消订阅；只在完成 / 失败 / 超时 / dispose 时清理。
///
/// 有界：每个 handle 有超时（默认 10 分钟），并限制同时 pending 的数量；
/// 超时或超限时主动 `cancel()`，避免下载卡死时长期持有订阅。超限淘汰最旧
/// 的 handle 后，该曲目即使缓存文件稍后写完也不会写索引，由用户手动「核对
/// 本地缓存」兜底。
library;

import 'dart:async';
import 'dart:collection';

import '../sources/source_track.dart';
import 'audio_cache_completion.dart';

/// 完成 / 失败收口时的附加元数据（组合根据此更新设备缓存目录）。
typedef AudioCacheCompletionFinished = void Function(
  SourceTrack track, {
  required bool completed,
  String? cacheFilePath,
  String? quality,
});

class AudioCacheCompletionRecorder {
  AudioCacheCompletionRecorder({
    required this._onCompleted,
    this._onFinished,
    this.timeout = const Duration(minutes: 10),
    this.maxPending = 32,
  }) : assert(maxPending > 0),
       assert(timeout > Duration.zero);

  /// 缓存最终文件确认写完后的上报口（组合根接 `LocalCacheIndexStore`）。
  final void Function(SourceTrack track) _onCompleted;

  /// 完成 / 失败 / 超时 / 淘汰的统一收口：组合根据此维护缓存目录状态。
  final AudioCacheCompletionFinished? _onFinished;

  /// 单个 handle 的最长等待时间；超时取消并丢弃。
  final Duration timeout;

  /// 同时保留的 pending handle 上限；超过时取消最旧的一个。超限淘汰后
  /// 该曲目的完成不会再写索引，由手动「核对本地缓存」兜底。
  final int maxPending;

  /// pending handle → 超时计时器（插入顺序 = 记录顺序，便于淘汰最旧）。
  final LinkedHashMap<CachingAudioSourceHandle, Timer> _pending =
      LinkedHashMap<CachingAudioSourceHandle, Timer>();

  /// pending handle → 完成时需要一并上报的曲目与缓存文件信息。
  ///
  /// 曲目也存进 meta：超限淘汰最旧 handle 时上报的是被淘汰的曲目，
  /// 不能误用本次新记录的曲目。
  final Map<
    CachingAudioSourceHandle,
    ({SourceTrack track, String? cacheFilePath, String? quality})
  >
  _meta = {};

  bool _disposed = false;

  /// 当前仍在等待完成的 handle 数（测试 / 诊断用）。
  int get pendingCount => _pending.length;

  /// 记录一次缓存源完成。切歌 / 卸载源不需要、也不应该取消它。
  ///
  /// [cacheFilePath] / [quality] 是可选的缓存落位元数据，仅用于完成 / 失败
  /// 时同步更新设备缓存目录，不影响原有完成回调语义。
  void record(
    SourceTrack track,
    CachingAudioSourceHandle handle, {
    String? cacheFilePath,
    String? quality,
  }) {
    if (_disposed) {
      handle.cancel();
      return;
    }
    if (_pending.containsKey(handle)) return;

    // 有界：超出上限先取消最旧的 pending（它通常已经被用户跳过）。
    while (_pending.length >= maxPending) {
      final oldest = _pending.keys.first;
      final meta = _meta.remove(oldest);
      _settle(oldest);
      if (meta != null) {
        _notifyFinished(
          meta.track,
          completed: false,
          cacheFilePath: meta.cacheFilePath,
          quality: meta.quality,
        );
      }
      oldest.cancel();
    }

    late final Timer timer;
    timer = Timer(timeout, () {
      if (!_pending.containsKey(handle)) return;
      final meta = _meta.remove(handle);
      _settle(handle);
      _notifyFinished(
        meta?.track ?? track,
        completed: false,
        cacheFilePath: meta?.cacheFilePath,
        quality: meta?.quality,
      );
      handle.cancel();
    });
    _pending[handle] = timer;
    _meta[handle] = (
      track: track,
      cacheFilePath: cacheFilePath,
      quality: quality,
    );

    unawaited(
      handle.completed.then((completed) {
        // 已被超时 / dispose / 上限淘汰：迟到的完成不再上报。
        if (!_pending.containsKey(handle)) return;
        final meta = _meta.remove(handle);
        _settle(handle);
        final finishedTrack = meta?.track ?? track;
        if (completed && !_disposed) _onCompleted(finishedTrack);
        if (!_disposed) {
          _notifyFinished(
            finishedTrack,
            completed: completed,
            cacheFilePath: meta?.cacheFilePath,
            quality: meta?.quality,
          );
        }
      }),
    );
  }

  void _notifyFinished(
    SourceTrack track, {
    required bool completed,
    String? cacheFilePath,
    String? quality,
  }) {
    try {
      _onFinished?.call(
        track,
        completed: completed,
        cacheFilePath: cacheFilePath,
        quality: quality,
      );
    } catch (_) {
      // 目录维护失败不影响缓存完成记录。
    }
  }

  void _settle(CachingAudioSourceHandle handle) {
    _pending.remove(handle)?.cancel();
  }

  /// 取消全部 pending；app 退出 / 服务销毁时调用。
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final handles = _pending.keys.toList(growable: false);
    for (final timer in _pending.values) {
      timer.cancel();
    }
    _pending.clear();
    _meta.clear();
    for (final handle in handles) {
      handle.cancel();
    }
  }
}

/// 下载任务队列：有界并发调度、去重 / 取消 / 失败保留与任务意图持久化的唯一实现。
///
/// 为什么独立成模块：下载编排（取链 / 落盘 / 落库）与「谁先谁后、并发多少、
/// 排队 / 取消 / 重试」是两件事。所有下载都经过同一条队列，按任务种类分 lane
/// 控制并发（音频默认 1、分项默认 2，两者可共存），并用曲目 resource key
/// （`track.id.uri`）保证同一曲目同时只跑一个任务；同一 lane 内保持 FIFO，
/// 被曲目冲突 / lane 上限挡住的队首不会阻塞后面可运行的任务。
///
/// - 队列只在任务增删 / 状态变化时通知（页面只重建任务区）；
/// - 进度由 [DownloadTask] 自己通知并做 100ms 合并（首个分片 / 100% /
///   终态立即送达）；系统通知的 500ms 节流仍由通知 presenter 负责；
/// - 任务意图经注入的 [DownloadTaskStore] 异步串行持久化：入队 / 开始 / 失败
///   写入状态，完成 / 取消 / 移除删行；写失败只记日志不阻断下载；不保存直链与
///   字节偏移，重启后由服务恢复为 paused 等待用户恢复；
/// - 同一曲目互斥同时消除同名 `.part` 竞争与分项记录并发覆盖。
library;

import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';

import '../../domain/models/download_task_intent.dart';
import '../../domain/models/failure.dart';
import '../../domain/models/track.dart';
import '../../domain/ports/download_task_store.dart';
import '../../providers/snapshot_source.dart';
import 'download_task_persistence.dart';

/// 下载任务种类：完整音频 / 单独歌词 / 单独封面。
enum DownloadTaskKind { audio, lyrics, cover }

/// 任务状态。
enum DownloadTaskStatus {
  queued,
  running,
  paused,
  completed,
  failed,
  cancelled,
}

/// 队列并发上限（可注入）：音频与分项分 lane 计数。
@immutable
class DownloadConcurrencyConfig {
  const DownloadConcurrencyConfig({
    this.audioConcurrency = 1,
    this.partConcurrency = 2,
  }) : assert(audioConcurrency >= 1),
       assert(partConcurrency >= 1);

  /// 同时运行的音频任务上限（默认 1）。
  final int audioConcurrency;

  /// 同时运行的歌词 / 封面任务上限（默认 2）。
  final int partConcurrency;
}

/// 单条下载任务的实时进度（UI 消费；值相等不重复通知）。
class DownloadProgress {
  const DownloadProgress({required this.receivedBytes, this.totalBytes});

  final int receivedBytes;

  /// 响应头 Content-Length；未知时为 null（进度不可量化）。
  final int? totalBytes;

  /// 0..1；总大小未知时为 null。
  double? get fraction {
    final total = totalBytes;
    if (total == null || total <= 0) return null;
    return (receivedBytes / total).clamp(0.0, 1.0);
  }

  /// 百分比 0..100；总大小未知时为 null。
  int? get percent {
    final value = fraction;
    return value == null ? null : (value * 100).round();
  }

  @override
  bool operator ==(Object other) =>
      other is DownloadProgress &&
      other.receivedBytes == receivedBytes &&
      other.totalBytes == totalBytes;

  @override
  int get hashCode => Object.hash(receivedBytes, totalBytes);

  @override
  String toString() => 'DownloadProgress($receivedBytes/$totalBytes)';
}

/// 一条任务对 UI 暴露的不可变快照：状态与失败原因。
///
/// 已下载字节 / 总大小是高频进度，走 [DownloadTask.progressListenable]，
/// 不进入快照；管理页只在行内订阅自己的进度。
@immutable
class DownloadTaskState {
  const DownloadTaskState({required this.status, required this.failure});

  final DownloadTaskStatus status;

  /// 失败原因（仅失败态非空）。
  final SourceFailure? failure;

  /// 排队中或进行中（暂停 / 失败 / 完成 / 取消都不算）。
  bool get isActive =>
      status == DownloadTaskStatus.queued ||
      status == DownloadTaskStatus.running;
}

/// 一条下载任务（可监听：进度 / 状态 / 失败原因都在这里，队列不转发进度）。
///
/// 任务对象由 [DownloadService] 创建、[DownloadQueue] 驱动；UI 只读状态，
/// 更新方法仅下载编排使用。恢复的暂停任务可由用户重置后重新入队。
///
/// 两条通道分开：[changes] 只发状态切换（低频，供快照 / 结构变化的行），
/// [progressListenable] 发字节进度（100ms 合并，只重建订阅它的那一行）。
class DownloadTask implements SnapshotSource<DownloadTaskState> {
  DownloadTask({
    required this.track,
    required this.kind,
    required this.quality,
    this.includeLyrics = true,
    this.includeCover = true,
    this.batchIndex,
    this.batchTotal,
    String? key,
  }) : key = key ?? keyFor(track, kind);

  /// 任务键：音频 = `track.id.uri`；分项 = `<key>#lyrics` / `<key>#cover`。
  final String key;

  final Track track;
  final DownloadTaskKind kind;

  /// 本次下载音质（LX 标识）；歌词 / 封面任务为空串。
  final String quality;

  final bool includeLyrics;
  final bool includeCover;

  /// 批量位置（从 1 起；非批量 / 通知不可用时为 null）。
  final int? batchIndex;
  final int? batchTotal;

  /// 任务键约定（服务与测试共用，避免各处手拼后缀）。
  static String keyFor(Track track, DownloadTaskKind kind) => switch (kind) {
    DownloadTaskKind.audio => track.id.uri,
    DownloadTaskKind.lyrics => '${track.id.uri}#lyrics',
    DownloadTaskKind.cover => '${track.id.uri}#cover',
  };

  /// UI 进度合并窗口：快速分片（尤其缓存直拷）间隔远小于 100ms，按字节
  /// 通知会让监听页每秒重建几十次；首个分片 / 100% / 终态不等窗口。
  static const int progressNotifyIntervalMs = 100;

  DownloadTaskStatus _status = DownloadTaskStatus.queued;
  DownloadProgress _progress = const DownloadProgress(receivedBytes: 0);
  SourceFailure? _failure;
  int? _lastProgressNotifiedAt;
  Completer<void> _completion = Completer<void>();
  bool _disposed = false;

  final SnapshotSignal _changes = SnapshotSignal();

  /// 高频进度通道（值相等不通知）；终态由 [changes] 单独表达。
  final ValueNotifier<DownloadProgress> _progressNotifier =
      ValueNotifier<DownloadProgress>(const DownloadProgress(receivedBytes: 0));

  @override
  DownloadTaskState get state =>
      DownloadTaskState(status: _status, failure: _failure);

  @override
  Listenable get changes => _changes;

  /// 进度订阅面：只有任务行订阅它，不会让队列 / 管理面快照跟着 tick。
  ValueListenable<DownloadProgress> get progressListenable => _progressNotifier;

  DownloadTaskStatus get status => _status;

  DownloadProgress get progress => _progress;

  SourceFailure? get failure => _failure;

  /// 排队中或进行中（暂停 / 失败 / 完成 / 取消都不算）。
  bool get isActive =>
      _status == DownloadTaskStatus.queued ||
      _status == DownloadTaskStatus.running;

  void _notify() {
    if (_disposed) return;
    _changes.notify();
  }

  /// 释放进度通道；队列替换 / 销毁任务时调用（重复调用幂等）。
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _progressNotifier.dispose();
  }

  /// 任务完成 / 失败 / 取消时完成；失败与取消以错误完成。
  Future<void> get done => _completion.future;

  /// 任务开始执行（队列调用）。
  void markRunning() {
    if (_status != DownloadTaskStatus.queued) return;
    _status = DownloadTaskStatus.running;
    _notify();
  }

  /// 恢复 / 暂停：不消费并发槽，等待用户恢复后重新入队。
  void markPaused() {
    if (_status == DownloadTaskStatus.paused) return;
    if (_status != DownloadTaskStatus.queued &&
        _status != DownloadTaskStatus.running) {
      return;
    }
    _status = DownloadTaskStatus.paused;
    _notify();
  }

  /// 任务成功（队列调用）。
  void markCompleted() {
    if (!isActive) return;
    _status = DownloadTaskStatus.completed;
    _notify();
    if (!_completion.isCompleted) _completion.complete();
  }

  /// 任务失败：保留任务供重试（音频），并让等待方收到同一失败。
  void markFailed(SourceFailure failure) {
    if (!isActive) return;
    _failure = failure;
    _status = DownloadTaskStatus.failed;
    _notify();
    if (!_completion.isCompleted) _completion.completeError(failure);
  }

  /// 任务取消（排队取消 / 运行中取消同一条路径）。
  void markCancelled() {
    if (!isActive) return;
    _status = DownloadTaskStatus.cancelled;
    _notify();
    if (!_completion.isCompleted) {
      _completion.completeError(_cancelledFailure);
    }
  }

  /// 进度上报（仅下载编排调用）：首个 / 100% 立即通知，其余按 100ms 合并。
  void reportProgress(
    int receivedBytes,
    int? totalBytes, {
    required int nowMs,
  }) {
    if (_disposed || _status != DownloadTaskStatus.running) return;
    final complete =
        totalBytes != null && totalBytes > 0 && receivedBytes >= totalBytes;
    final last = _lastProgressNotifiedAt;
    if (last != null && !complete && nowMs - last < progressNotifyIntervalMs) {
      return;
    }
    final next = DownloadProgress(
      receivedBytes: receivedBytes,
      totalBytes: totalBytes,
    );
    if (_progress == next) return;
    _lastProgressNotifiedAt = nowMs;
    _progress = next;
    _progressNotifier.value = next;
  }

  /// 重试前复位（失败 / 暂停 / 旧任务重新入队时复用同一对象）。
  void resetForRetry() => resetForResume();

  /// 恢复前复位：回到 queued、清失败 / 进度并换新的完成 future。
  void resetForResume() {
    _status = DownloadTaskStatus.queued;
    _progress = const DownloadProgress(receivedBytes: 0);
    _failure = null;
    _lastProgressNotifiedAt = null;
    _completion = Completer<void>();
    if (!_disposed) _progressNotifier.value = _progress;
  }

  static const SourceFailure _cancelledFailure = SourceFailure(
    kind: FailureKind.cancelled,
    message: '下载已取消',
    l10nKey: 'downloadCancelled',
  );
}

/// 任务执行器：由下载服务注入（队列不感知取链 / 文件 / 数据库）。
typedef DownloadTaskRunner = Future<void> Function(DownloadTask task);

/// 队列按状态分组的读口（running 在前，组内保持入队顺序）。
typedef DownloadTaskGroups = ({
  List<DownloadTask> running,
  List<DownloadTask> queued,
  List<DownloadTask> paused,
  List<DownloadTask> failed,
});

/// 队列结构对 UI 暴露的不可变快照：四组任务引用。
///
/// 只有增删 / 状态切换会换快照；任务进度走各自的 [DownloadTask.progressListenable]。
@immutable
class DownloadQueueState {
  const DownloadQueueState({
    required this.running,
    required this.queued,
    required this.paused,
    required this.failed,
  });

  final List<DownloadTask> running;
  final List<DownloadTask> queued;
  final List<DownloadTask> paused;
  final List<DownloadTask> failed;

  /// 运行中 + 排队中 + 暂停 + 失败任务（running 在前，其次按入队顺序）。
  List<DownloadTask> get tasks => List<DownloadTask>.unmodifiable([
    ...running,
    ...queued,
    ...paused,
    ...failed,
  ]);

  bool get isEmpty =>
      running.isEmpty && queued.isEmpty && paused.isEmpty && failed.isEmpty;

  /// 运行 + 等待 + 暂停 + 失败任务数。
  int get length =>
      running.length + queued.length + paused.length + failed.length;
}

/// 有界并发下载队列（音频 / 分项分 lane，同曲目互斥；可持久化任务意图）。
class DownloadQueue implements SnapshotSource<DownloadQueueState> {
  DownloadQueue(
    this._runner, {
    this._config = const DownloadConcurrencyConfig(),
    DownloadTaskStore? taskStore,
    int Function()? clock,
  }) : _writer = DownloadTaskWriter(store: taskStore, clock: clock);

  final DownloadTaskRunner _runner;
  final DownloadConcurrencyConfig _config;
  final DownloadTaskWriter _writer;

  final SnapshotSignal _changes = SnapshotSignal();

  /// 活跃 + 失败 / 暂停任务（键 → 任务，保持入队顺序）。
  final LinkedHashMap<String, DownloadTask> _tasks =
      LinkedHashMap<String, DownloadTask>();

  /// 等待执行的任务键（FIFO）；任务对象本身在 [_tasks] 里。
  final LinkedHashSet<String> _pending = LinkedHashSet<String>();

  /// 当前真正占用执行槽的任务 / 曲目资源。
  final Set<DownloadTask> _running = <DownloadTask>{};
  final Set<String> _activeResources = <String>{};
  int _activeAudio = 0;
  int _activeParts = 0;

  bool _drainScheduled = false;
  bool _disposed = false;

  @override
  DownloadQueueState get state {
    final groups = taskGroups;
    return DownloadQueueState(
      running: groups.running,
      queued: groups.queued,
      paused: groups.paused,
      failed: groups.failed,
    );
  }

  @override
  Listenable get changes => _changes;

  /// 最近一次任务意图持久化完成时机（测试 / 收尾等待用）。
  Future<void> get pendingPersistence => _writer.pending;

  void _notify() {
    if (!_disposed) _changes.notify();
  }

  /// 按状态分组（running → queued → paused → failed，组内保持入队顺序）。
  DownloadTaskGroups get taskGroups {
    final running = <DownloadTask>[];
    final queued = <DownloadTask>[];
    final paused = <DownloadTask>[];
    final failed = <DownloadTask>[];
    for (final task in _tasks.values) {
      switch (task.status) {
        case DownloadTaskStatus.running:
          running.add(task);
        case DownloadTaskStatus.queued:
          queued.add(task);
        case DownloadTaskStatus.paused:
          paused.add(task);
        case DownloadTaskStatus.failed:
          failed.add(task);
        case DownloadTaskStatus.completed:
        case DownloadTaskStatus.cancelled:
          break;
      }
    }
    return (
      running: List.unmodifiable(running),
      queued: List.unmodifiable(queued),
      paused: List.unmodifiable(paused),
      failed: List.unmodifiable(failed),
    );
  }

  /// 运行中 + 排队中 + 暂停 + 失败任务。
  List<DownloadTask> get tasks {
    final groups = taskGroups;
    return List.unmodifiable([
      ...groups.running,
      ...groups.queued,
      ...groups.paused,
      ...groups.failed,
    ]);
  }

  /// 按 key 查任务（活跃 / 暂停 / 失败；页面据此呈现重试 / 恢复态）。
  DownloadTask? taskFor(String key) => _tasks[key];

  /// 入队：同步进入等待列表；同 key 已有排队 / 运行任务时返回同一 future。
  ///
  /// 失败 / 暂停 / 取消任务再入队时替换为新任务（同一对象则原地复位）。
  /// 完成 / 取消后任务从队列移除，失败音频与暂停任务保留供重试 / 恢复。
  Future<void> enqueue(DownloadTask task) {
    if (_disposed) throw StateError('download queue disposed');
    final existing = _tasks[task.key];
    if (existing != null && existing.isActive) return existing.done;
    if (existing != null) {
      _tasks.remove(task.key);
      _pending.remove(task.key);
      // 替换可能发生在旧任务的状态通知回调里（监听者同步重试同 key）；
      // 延迟到当前通知栈结束后再销毁，避免在 notifyListeners 迭代中 dispose。
      if (!identical(existing, task)) {
        scheduleMicrotask(existing.dispose);
      }
    }
    if (task.status != DownloadTaskStatus.queued) task.resetForResume();
    _tasks[task.key] = task;
    _pending.add(task.key);
    _persist(task, DownloadTaskIntentStatus.queued);
    _notify();
    _schedule();
    return task.done;
  }

  /// 把启动时读回的任务意图挂为暂停任务：不调度、不触网、不占用并发槽。
  void restorePaused(Iterable<DownloadTask> tasks) {
    if (_disposed) return;
    var changed = false;
    for (final task in tasks) {
      if (_tasks.containsKey(task.key)) continue;
      task.markPaused();
      _tasks[task.key] = task;
      _persist(task, DownloadTaskIntentStatus.paused);
      changed = true;
    }
    if (changed) _notify();
  }

  /// 取消排队中的任务；已在运行（或没有任务）返回 false（由服务取消 dio）。
  bool cancelQueued(String key) {
    final task = _tasks[key];
    if (task == null || task.status != DownloadTaskStatus.queued) return false;
    _pending.remove(key);
    _tasks.remove(key);
    task.markCancelled();
    _writer.delete(key);
    _notify();
    return true;
  }

  /// 移除失败 / 暂停任务（不重试、不恢复）。
  void dismiss(String key) {
    final task = _tasks[key];
    if (task == null ||
        (task.status != DownloadTaskStatus.failed &&
            task.status != DownloadTaskStatus.paused)) {
      return;
    }
    _tasks.remove(key);
    _writer.delete(key);
    _notify();
  }

  void _schedule() {
    if (_disposed || _drainScheduled) return;
    _drainScheduled = true;
    scheduleMicrotask(_drain);
  }

  bool _canStart(DownloadTask task) {
    if (_activeResources.contains(task.track.id.uri)) return false;
    return task.kind == DownloadTaskKind.audio
        ? _activeAudio < _config.audioConcurrency
        : _activeParts < _config.partConcurrency;
  }

  void _reserve(DownloadTask task) {
    task.markRunning();
    _running.add(task);
    _activeResources.add(task.track.id.uri);
    if (task.kind == DownloadTaskKind.audio) {
      _activeAudio++;
    } else {
      _activeParts++;
    }
    _persist(task, DownloadTaskIntentStatus.running);
  }

  void _release(DownloadTask task) {
    if (!_running.remove(task)) return;
    _activeResources.remove(task.track.id.uri);
    if (task.kind == DownloadTaskKind.audio) {
      if (_activeAudio > 0) _activeAudio--;
    } else if (_activeParts > 0) {
      _activeParts--;
    }
  }

  /// 有界调度：按 FIFO 扫描等待键，跳过被 lane 上限或同曲目资源挡住的
  /// 任务继续找后面可启动的，因此分项不会被长音频压在队首。
  void _drain() {
    _drainScheduled = false;
    if (_disposed) return;
    final toStart = <DownloadTask>[];
    for (final key in _pending.toList(growable: false)) {
      final task = _tasks[key];
      if (task == null || task.status != DownloadTaskStatus.queued) {
        _pending.remove(key);
        continue;
      }
      if (!_canStart(task)) continue;
      _pending.remove(key);
      _reserve(task);
      toStart.add(task);
    }
    if (toStart.isEmpty) return;
    _notify();
    if (_disposed) return;
    for (final task in toStart) {
      unawaited(_execute(task));
    }
  }

  Future<void> _execute(DownloadTask task) async {
    try {
      await _runner(task);
      if (_disposed) return;
      if (task.status == DownloadTaskStatus.running) task.markCompleted();
    } catch (e) {
      if (_disposed) return;
      if (task.status != DownloadTaskStatus.running) {
        // 状态已被外部改变（如队列销毁 / 取消），只走收尾。
      } else if (e is SourceFailure && e.kind == FailureKind.cancelled) {
        task.markCancelled();
      } else {
        task.markFailed(e is SourceFailure ? e : SourceFailure.from(e));
      }
    } finally {
      _release(task);
      if (!_disposed) {
        final stillCurrent = identical(_tasks[task.key], task);
        if (stillCurrent) {
          if (task.status == DownloadTaskStatus.failed) {
            _persist(task, DownloadTaskIntentStatus.failed);
            if (task.kind != DownloadTaskKind.audio) {
              // 分项失败不留在队列，记录失败状态后删除行。
              _tasks.remove(task.key);
              _writer.delete(task.key);
            }
          } else {
            // 完成 / 取消：从队列移除并删持久化行。
            _tasks.remove(task.key);
            _writer.delete(task.key);
          }
        }
        // 状态通知的监听者可能已同步入队同 key 新任务：只移除自己，不删除 /
        // 覆写新任务对应的持久化行。
        _notify();
        _schedule();
      }
    }
  }

  void _persist(DownloadTask task, DownloadTaskIntentStatus status) {
    _writer.save(
      DownloadTaskIntent(
        key: task.key,
        kind: switch (task.kind) {
          DownloadTaskKind.audio => DownloadTaskIntentKind.audio,
          DownloadTaskKind.lyrics => DownloadTaskIntentKind.lyrics,
          DownloadTaskKind.cover => DownloadTaskIntentKind.cover,
        },
        track: task.track,
        quality: task.quality,
        includeLyrics: task.includeLyrics,
        includeCover: task.includeCover,
        status: status,
      ),
    );
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    // 先让所有仍活跃的 future 以 cancelled 收尾，再销毁任务；快照遍历避免
    // 监听者在通知回调里操作 map。保留已持久化任务意图（不删行），下次启动
    // 恢复为 paused。
    final tasks = List<DownloadTask>.of(_tasks.values);
    for (final task in tasks) {
      if (task.isActive) task.markCancelled();
      task.dispose();
    }
    _tasks.clear();
    _pending.clear();
    _running.clear();
    _activeResources.clear();
    _activeAudio = 0;
    _activeParts = 0;
    _drainScheduled = false;
  }
}

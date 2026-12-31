/// Linux sink-input 应用会话同步的纯决策模型（ADR-0051）。
///
/// 把「新快照是否挂接 / 断开了本进程」「这次刷新是外部改动还是自写回声」
/// 「是否还有待写入目标」从进程 I/O 全部拆出来，Watcher 只负责跑 `pactl`、
/// 合并防抖与写队列；CI 不依赖声音服务器。
library;

import 'pactl_sink_inputs.dart';

/// 一次刷新后需要通知调用方的变化。
class PactlSinkInputRefresh {
  const PactlSinkInputRefresh({
    this.attachedChanged,
    this.external,
    this.reattach = false,
  });

  /// null = 挂接状态未变；true = 新会话出现 / 挂接；false = 会话消失。
  final bool? attachedChanged;

  /// 外部（系统混音器）改动的音量 / 静音；自写回声与新建会话的默认值不报。
  final ({double volume, bool muted})? external;

  /// 已挂接期间出现新的 sink-input（ID 替换 / 多流新增）：调用方要先回退
  /// 播放器基值 / 静音，再立即重放目标并重新确认挂接。
  final bool reattach;
}

/// 跟踪本进程的 sink-input 列表、目标音量 / 静音与写入状态。
///
/// 关键约束：
/// - 新建 sink-input 默认音量是 1.0，必须先写入应用目标值，不能把默认值当
///   外部变化回传给 provider（否则每次起播都会把用户音量重置成 100%）；
/// - 外部改动只更新 memory 里的目标值并上报，不得再标记写入（provider 是
///   唯一写入口，外部事件不能反向写回成环）；
/// - 挂接 / 自写进行中 / 查询跨越了写入代次时不做外部判定，避免读到写入
///   前的旧值误报回声。
class PactlSinkInputSyncModel {
  PactlSinkInputSyncModel({
    required this.processId,
    this.tolerance = pactlVolumeTolerance,
  });

  /// 只有 `application.process.id == processId` 的流归本应用。
  final int processId;

  final double tolerance;

  double _targetVolume = 1.0;
  bool _targetMuted = false;
  Map<int, PactlSinkInput> _inputs = const {};
  bool _pendingWrite = false;
  bool _writing = false;
  int _writeGeneration = 0;

  double get targetVolume => _targetVolume;
  bool get targetMuted => _targetMuted;
  bool get attached => _inputs.isNotEmpty;
  bool get pendingWrite => _pendingWrite;
  bool get writing => _writing;

  /// 每次开始 / 结束写入自增；查询前记录它，应用结果时不一致就跳过外部判定。
  int get writeGeneration => _writeGeneration;

  /// 当前挂接的全部 sink-input id（升序，同 pid 多条一起控制）。
  List<int> get inputIds => _inputs.keys.toList()..sort();

  /// 命令路径更新目标；返回是否应立即安排写入。
  ///
  /// 未挂接时只记住目标（返回 false），新 sink-input 出现后由 [applyInputs]
  /// 标记待写并重放最新目标。
  bool updateTarget({double? volume, bool? muted}) {
    var changed = false;
    if (volume != null && volume.isFinite) {
      final clamped = volume.clamp(0.0, 1.0);
      if (clamped != _targetVolume) {
        _targetVolume = clamped;
        changed = true;
      }
    }
    if (muted != null && muted != _targetMuted) {
      _targetMuted = muted;
      changed = true;
    }
    if (changed && attached) {
      _pendingWrite = true;
      return true;
    }
    return false;
  }

  /// 应用一次成功解析的 `pactl list sink-inputs` 刷新结果。
  ///
  /// [observedGeneration] 是发起查询时的 [writeGeneration]；查询期间发生了
  /// 写入就跳过外部判定，避免把写入前的旧读数当成外部变化。
  PactlSinkInputRefresh applyInputs(
    List<PactlSinkInput> parsed, {
    int? observedGeneration,
  }) {
    final wasAttached = attached;
    final previousIds = _inputs.keys.toSet();

    final matched = <int, PactlSinkInput>{};
    for (final input in parsed) {
      if (input.processId != processId) continue;
      matched[input.id] = input;
    }
    _inputs = Map<int, PactlSinkInput>.unmodifiable(matched);

    final isAttached = _inputs.isNotEmpty;
    final added = matched.keys.any((id) => !previousIds.contains(id));
    final reattach = wasAttached && isAttached && added;
    if (isAttached && (!wasAttached || added)) {
      _pendingWrite = true;
    }
    if (!isAttached) {
      _pendingWrite = false;
    }

    final attachedChanged = wasAttached != isAttached ? isAttached : null;
    ({double volume, bool muted})? external;

    final generationMatches =
        observedGeneration == null || observedGeneration == _writeGeneration;
    if (isAttached &&
        !added &&
        !_writing &&
        !_pendingWrite &&
        generationMatches) {
      // 同 pid 多条流可能短暂不一致（例如外部只改了一条 / 切换重建）：
      // 固定以 id 最小的流作为代表，避免在两条流的不同读数之间来回翻转。
      final ids = matched.keys.toList()..sort();
      final canonicalId = ids.first;
      if (previousIds.contains(canonicalId)) {
        final input = matched[canonicalId]!;
        if ((input.volume - _targetVolume).abs() > tolerance ||
            input.muted != _targetMuted) {
          // 外部改动：同步 memory 目标后上报，不标记写入（避免回声成环）。
          _targetVolume = input.volume;
          _targetMuted = input.muted;
          external = (volume: input.volume, muted: input.muted);
        }
      }
    }
    return PactlSinkInputRefresh(
      attachedChanged: attachedChanged,
      external: external,
      reattach: reattach,
    );
  }

  /// 开始一轮批量写入；清掉待写标记并推进代次。无待写 / 未挂接返回 false。
  bool markWriteStarted() {
    if (!_pendingWrite || !attached) return false;
    _pendingWrite = false;
    _writing = true;
    _writeGeneration++;
    return true;
  }

  /// 结束一轮写入；写入期间到达的新目标 / 新会话会保留 pendingWrite。
  ///
  /// [succeeded] 为 false 时恢复 pendingWrite，让 watcher 重试写入（音量成功
  /// 但 mute 失败也按整轮失败重试），连续失败由 watcher 断开回退播放器音量。
  void markWriteFinished({bool succeeded = true}) {
    _writing = false;
    _writeGeneration++;
    if (!succeeded && attached) _pendingWrite = true;
  }
}

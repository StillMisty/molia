/// 轮次内的传输调用与计数：逐传输拉取 / 推送、异常归一、累计器记账。
///
/// 为什么单独成模块：传输调用规则（启用判断、运行状态同步、异常折成结果、
/// 逐设备失败归属）与六阶段编排分离；名册写入仍由 `SyncRoundRunner` 通过
/// 显式回调完成，这里只读传输实例与状态开关，不持有任何跨轮状态。
library;

import '../../domain/models/device_sync.dart';
import '../../domain/ports/sync_transport.dart';
import 'sync_book.dart';
import 'sync_round_report.dart';
import 'sync_round_types.dart';

/// 对端成功接触回调（成功时间 / 失败清除由轮次持有者落进名册）。
typedef SyncRoundPeerSuccessHandler = void Function(
  String deviceId,
  String kind,
  SyncRoundPeerFailures peerFailures,
  bool push,
);

/// 对端失败接触回调（失败原因与失败集合由轮次持有者落进名册）。
typedef SyncRoundPeerFailureHandler = void Function(
  String deviceId,
  String kind,
  SyncRoundPeerFailures peerFailures,
  SyncIssue issue,
  bool pull,
);

class SyncRoundTransportExecutor {
  SyncRoundTransportExecutor({
    required this._transports,
    required this._state,
    required this._onPeerSuccess,
    required this._onPeerFailure,
  });

  final Map<String, SyncTransport> _transports;
  final SyncRoundState _state;
  final SyncRoundPeerSuccessHandler _onPeerSuccess;
  final SyncRoundPeerFailureHandler _onPeerFailure;

  Future<bool> pull({
    required Map<String, SyncTransportAccumulator> accumulators,
    required SyncPullRequest request,
    required List<(String, SyncEnvelope)> out,
    required SyncRoundPeerFailures peerFailures,
  }) async {
    var contact = false;
    for (final entry in _transports.entries) {
      final accumulator = accumulators[entry.key]!;
      final transport = entry.value;
      if (!_state.enabledTransports.contains(entry.key)) continue;
      accumulator
        ..running = transport.isRunning
        ..unavailableReason = transport.unavailableReason;
      if (!transport.isRunning) {
        // 启动类失败（端口占用 / 权限 / 未配置）进入本轮错误面：
        // 「开关开着但没在工作」必须在状态与日志里看得见。
        accumulator.error ??= SyncIssue(
          code: transport.unavailableReason ?? SyncIssueCode.startFailed,
          detail: transport.unavailableDetail,
        );
        continue;
      }
      final watch = Stopwatch()..start();
      SyncPullResult result;
      try {
        result = await transport.pull(request);
      } catch (e) {
        result = SyncPullResult(
          failedPeers: 1,
          error: SyncIssue(code: SyncIssueCode.pullFailed, detail: '$e'),
        );
      }
      watch.stop();
      accumulator
        ..pulled += result.envelopes.length
        ..peersSeen += result.peersSeen
        ..skippedUnchanged += result.skippedUnchanged
        ..failedPulls += result.failedPeers
        ..bytesIn += result.bytesIn
        ..durationMs += watch.elapsedMilliseconds
        ..error ??= result.error;
      contact = contact || result.contacted;
      // 失败优先于同名成功：传输明确报告某台设备读取失败时，即使它同时
      // 出现在 seenIds（例如回执文件写入成功），也不能算成功接触。
      // 任何成功接触（含未变跳过 / 探测应答）都更新「最近接触」与
      // lastSuccessAt：在线但长期没有内容变化的对端不该被误标失联。
      for (final id in result.seenIds) {
        if (result.failedIssues.containsKey(id)) continue;
        _onPeerSuccess(id, entry.key, peerFailures, false);
      }
      // 失败只刷新「最近尝试」与 lastError，不动 lastSuccessAt；原因逐设备
      // 来自传输，不能拿整轮第一条错误顶替其它设备。
      for (final failure in result.failedIssues.entries) {
        _onPeerFailure(
          failure.key,
          entry.key,
          peerFailures,
          failure.value,
          true,
        );
      }
      for (final envelope in result.envelopes) {
        out.add((entry.key, envelope));
      }
    }
    return contact;
  }

  Future<SyncPushResult> push({
    required SyncTransport transport,
    required SyncEnvelope envelope,
    required SyncTransportAccumulator accumulator,
    required SyncRoundWindow window,
  }) async {
    final watch = Stopwatch()..start();
    SyncPushResult result;
    try {
      result = await transport.push(envelope, window: window);
    } catch (e) {
      result = SyncPushResult(
        failedPeers: 1,
        error: SyncIssue(code: SyncIssueCode.pushFailed, detail: '$e'),
      );
    }
    watch.stop();
    accumulator
      ..pushed += result.succeededPeers
      ..failedPushes += result.failedPeers
      ..bytesOut += result.bytesOut
      ..durationMs += watch.elapsedMilliseconds
      ..error ??= result.error;
    return result;
  }

  void recordPushPeers(
    SyncPushResult result,
    String kind,
    SyncRoundPeerFailures peerFailures,
  ) {
    for (final id in result.succeededIds) {
      _onPeerSuccess(id, kind, peerFailures, true);
    }
    for (final id in result.failedIds) {
      _onPeerFailure(
        id,
        kind,
        peerFailures,
        const SyncIssue(code: SyncIssueCode.pushFailed),
        false,
      );
    }
  }
}

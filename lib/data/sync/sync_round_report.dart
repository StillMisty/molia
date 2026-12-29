/// 轮次结果投影：传输累计器、五态判定与失败原因选择。
///
/// 为什么单独成模块：报告生成是纯计算（累计器转不可变明细、五态优先级、
/// 失败原因兜底），不碰名册、传输或状态存储；独立后可以直接用输入钉住
/// 「noPeers 不吞传输级错误」「拉取成功即算成功面」等边界，轮次阶段只负责
/// 组装每轮计数与最终 [SyncRoundReport]。
library;

import '../../domain/models/device_sync.dart';
import '../../domain/ports/sync_transport.dart';

/// 一轮内可变的传输累计器（构造报告时转成不可变的 [SyncTransportReport]）。
class SyncTransportAccumulator {
  SyncTransportAccumulator(this.kind, {required this.enabled});

  final String kind;
  final bool enabled;
  bool running = false;
  String? unavailableReason;
  int pulled = 0;
  int pushed = 0;
  int skippedUnchanged = 0;
  int peersSeen = 0;
  int failedPulls = 0;
  int failedPushes = 0;
  int bytesIn = 0;
  int bytesOut = 0;
  int durationMs = 0;
  SyncIssue? error;

  SyncTransportReport build() => SyncTransportReport(
    kind: kind,
    enabled: enabled,
    running: running,
    unavailableReason: unavailableReason,
    pulled: pulled,
    pushed: pushed,
    skippedUnchanged: skippedUnchanged,
    peersSeen: peersSeen,
    failedPulls: failedPulls,
    failedPushes: failedPushes,
    bytesIn: bytesIn,
    bytesOut: bytesOut,
    durationMs: durationMs,
    error: error,
  );
}

/// 把传输当前可用状态记入本轮累计器；未运行视为本轮错误（优先级低于已有错误）。
void observeSyncTransport(
  SyncTransportAccumulator accumulator,
  SyncTransport transport,
) {
  accumulator
    ..running = transport.isRunning
    ..unavailableReason = transport.unavailableReason;
  if (!transport.isRunning) {
    accumulator.error ??= SyncIssue(
      code: transport.unavailableReason ?? SyncIssueCode.startFailed,
      detail: transport.unavailableDetail,
    );
  }
}

/// 由本轮阶段结果投影出的报告字段：五态、错误原因、传输明细与远端记录数。
class SyncRoundReportProjection {
  const SyncRoundReportProjection({
    required this.transports,
    required this.remoteCount,
    required this.outcome,
    required this.error,
  });

  final List<SyncTransportReport> transports;
  final int remoteCount;
  final SyncOutcome outcome;
  final SyncIssue? error;
}

/// 汇总累计器与阶段结果，判定五态并选出本轮错误原因。
SyncRoundReportProjection projectSyncRoundResult({
  required Iterable<SyncTransportAccumulator> accumulators,
  required Map<SyncCategory, List<SyncRecord>> remoteRecords,
  required int applied,
  required int applyFailures,
  required int succeededPushes,
  required bool localChanged,
  required bool pullContact,
}) {
  final transportReports = [
    for (final accumulator in accumulators) accumulator.build(),
  ];
  final failedCount = transportReports.fold<int>(
    0,
    (sum, item) => sum + item.failedPulls + item.failedPushes,
  );
  final peersSeen = transportReports.fold<int>(
    0,
    (sum, item) => sum + item.peersSeen,
  );
  final succeededPulls = transportReports.fold<int>(
    0,
    (sum, item) => sum + item.pulled,
  );
  final anyTransport = transportReports.any(
    (item) => item.enabled && item.running,
  );
  final remoteCount = remoteRecords.values.fold<int>(
    0,
    (sum, list) => sum + list.length,
  );
  final contact =
      peersSeen > 0 ||
      applied > 0 ||
      remoteCount > 0 ||
      failedCount + applyFailures > 0;
  final outcome = resolveSyncRoundOutcome(
    anyTransport: anyTransport,
    contact: contact,
    pullContact: pullContact,
    failed: failedCount + applyFailures,
    succeededPulls: succeededPulls,
    succeededPushes: succeededPushes,
    applied: applied,
    localChanged: localChanged,
  );
  final transportError = transportReports
      .map((item) => item.error)
      .firstWhere((value) => value != null, orElse: () => null);
  final applyError = applyFailures > 0
      ? SyncIssue(
          code: SyncIssueCode.applyFailed,
          args: {'count': applyFailures},
        )
      : null;
  final error = switch (outcome) {
    SyncOutcome.failed =>
      transportError ??
          applyError ??
          allPeersUnreachableIssue(transportReports),
    SyncOutcome.partial => transportError ?? applyError,
    // noPeers 不吞传输级错误：广播失败 / 零应答 / 目录准备失败要能看见。
    SyncOutcome.noPeers => transportError,
    _ => null,
  };
  return SyncRoundReportProjection(
    transports: transportReports,
    remoteCount: remoteCount,
    outcome: outcome,
    error: error,
  );
}

/// 五态判定（优先级：没有可用传输 / 没联系上任何对端 → 全失败 →
/// 部分失败 → 无变化 → 完成）。
SyncOutcome resolveSyncRoundOutcome({
  required bool anyTransport,
  required bool contact,
  required bool pullContact,
  required int failed,
  required int succeededPulls,
  required int succeededPushes,
  required int applied,
  required bool localChanged,
}) {
  if (!anyTransport || !contact) return SyncOutcome.noPeers;
  if (failed == 0) {
    if (!localChanged && applied == 0) return SyncOutcome.noChanges;
    return SyncOutcome.ok;
  }
  // 有失败：拉取动作成功（远端可达，零快照也算）/ 推送成功 / 有落地任一面
  // 成功过就是部分失败；全都没有才是整轮失败（有已知对端但全不可达）。
  if (succeededPulls == 0 &&
      succeededPushes == 0 &&
      applied == 0 &&
      !pullContact) {
    return SyncOutcome.failed;
  }
  return SyncOutcome.partial;
}

/// 全失败兜底原因：带上全不可达的传输（UI 据此给对应出路——手动地址是
/// 局域网概念，WebDAV 全失败只给配置与重试）。
SyncIssue allPeersUnreachableIssue(List<SyncTransportReport> reports) {
  final failedKinds = {
    for (final item in reports)
      if (item.failedPulls + item.failedPushes > 0) item.kind,
  };
  return SyncIssue(
    code: SyncIssueCode.allPeersUnreachable,
    args: failedKinds.length == 1
        ? {'transport': failedKinds.single}
        : const {},
  );
}

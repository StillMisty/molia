/// 播放链路异常 → 领域 [SourceFailure] 的统一归一化。
///
/// 播放器异常（如 just_audio 的 `PlayerException`）在播放边界统一收成
/// `FailureKind.playback`：保留可重试语义与 l10nKey，并把原始异常挂在
/// `cause` 上供日志 / 诊断；不能只存 `e.toString()`（会退化成 unknown /
/// 不可重试，原始类型也丢失）。
library;

import '../domain/models/failure.dart';

SourceFailure normalizePlaybackFailure(Object error, {String? message}) {
  if (error is SourceFailure) return error;
  return SourceFailure(
    kind: FailureKind.playback,
    message: message ?? error.toString(),
    l10nKey: 'playbackFailed',
    retryable: true,
    cause: error,
  );
}

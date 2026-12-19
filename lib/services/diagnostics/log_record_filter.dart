/// 应用日志出口的噪音过滤。
///
/// 控制台输出与轮转文件日志共用同一判据，避免两边口径漂移。
library;

import 'package:logging/logging.dart';

/// just_audio_media_kit 的播放器 logger。
const String _mediaKitPlayerLogger = 'MediaKitPlayer';

/// media_kit 音频解码报错前缀（依赖包原样输出，末尾可能带标点）。
const String _mediaKitDecodeErrorPrefix =
    'ERROR OCCURRED: Error decoding audio';

/// 是否为依赖包重复记录的曲末解码报错。
///
/// Windows/Linux 的 mpv 在损坏的 FLAC 尾帧处会先由 `MediaKitPlayer` 打一条
/// SEVERE（并附带自动调用栈），随后同一事件才经 just_audio 的
/// `errorStream` 到达播放层。曲末窗口内的这条事件已按自然播完处理（见
/// `docs/pitfalls.md` #78），不应在日志里伪装成播放故障；窗口外的真实
/// 解码错误由 `LocalPlaybackService` 以 `molia.playback` 记录。其它
/// `MediaKitPlayer` 错误保留，避免吞掉打不开源等真实故障。
bool isSuppressedPlayerLog(LogRecord record) {
  if (record.loggerName != _mediaKitPlayerLogger) return false;
  return record.message.trim().startsWith(_mediaKitDecodeErrorPrefix);
}

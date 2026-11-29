import 'package:dio/dio.dart';

/// 把 dio 失败压成一行可读原因：类型 + HTTP 状态（若有）+ 底层异常 / 消息。
///
/// [DioException.message] 可能为 null（例如适配器只包了一个 `SocketException`），
/// 只拼 message 会得到 `... null`；优先取 `error`，再退回 message，两者都没有
/// 时只留类型。文案进日志，用户可见文案由 UI 按 UpdateFailureKind 映射。
String describeDioFailure(DioException error) {
  final reason = error.error ?? error.message;
  final text = reason?.toString().trim() ?? '';
  final buffer = StringBuffer(error.type.name);
  final status = error.response?.statusCode;
  if (status != null) buffer.write(' HTTP $status');
  if (text.isNotEmpty) buffer.write('：$text');
  return buffer.toString();
}

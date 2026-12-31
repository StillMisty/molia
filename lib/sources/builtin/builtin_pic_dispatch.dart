/// 内置平台原生取图的派发入口（六个音乐平台 + B 站：wy / tx / kg / kw / mg / qs / bili）。
///
/// 平台矩阵只在 `SongChannels` 声明：本文件按 `pic` 适配器查表；
/// `SourceCapabilities.artwork` 与真实派发读取同一条目。
///
/// 结果归一化与 5 分钟 TTL 缓存（key `{track.id}:pic`）仍只在这里实现；
/// `SourceManager.fetchPic` 的脚本回退只调用 [fetch]。
///
/// 失败语义：
/// - 非内置平台 / 平台缺少拼图所需字段 → null；
/// - 取图链路抛错 → null（交由上层继续回退）；
/// - 只缓存有效封面 URL：null / 失败不进缓存，避免瞬时失败被缓存成
///   「确实无封面」5 分钟。
library;

import '../../data/cache/request_cache.dart';
import '../source_track.dart';
import 'builtin_transport.dart';
import 'channel/channels.dart';

class BuiltinPicDispatch {
  BuiltinPicDispatch(this.http, {RequestCache? cache})
    : _cache =
          cache ??
          RequestCache(maxEntries: 128, ttl: const Duration(minutes: 5));

  /// 内置平台 HTTP 传输（组合根注入；测试各自构造）。
  final BuiltinTransport http;

  /// 曲目原生取图缓存（key `{track.id}:pic`）。
  final RequestCache _cache;

  /// 释放全部原生取图缓存（托盘隐藏 / 系统低内存）。
  ///
  /// 只清已完成结果，不动平台注册表；在途请求照常返回给原等待方，但不会
  /// 写回已清空的缓存（[RequestCache] identity 校验），重复调用安全。
  void clearCache() => _cache.clear();

  /// 内置平台原生封面回退（不支持 / 失败返回 null）。
  Future<String?> fetch(SourceTrack track) async {
    final adapter = SongChannels.forKey(track.sourceKey)?.pic;
    if (adapter == null) return null;
    try {
      return await _cache.getOrCreate<String?>(
        '${track.id}:pic',
        () => adapter(http, track.raw),
        ttlFor: (value) =>
            (value == null || value.isEmpty) ? Duration.zero : _cache.ttl,
      );
    } catch (_) {
      return null;
    }
  }
}

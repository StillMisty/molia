/// 内置平台原生取词的派发入口（六个音乐平台 + B 站：wy / tx / kg / kw / mg / qs / bili）。
///
/// 平台矩阵只在 `SongChannels` 声明：本文件按 `lyric` 适配器查表，
/// `SourceCapabilities.lyrics` 与真实派发共用同一条目——平台没登记取词
/// 适配器时，能力位为 false，派发返回 null。
///
/// 结果归一化（空歌词 → null）与 5 分钟 TTL 缓存（key `{track.id}:lyric`）
/// 只在这里实现；`SourceManager.fetchLyric` 的脚本回退只调用 [fetch]。
///
/// 失败语义：
/// - 非内置平台 / 平台缺少取词所需字段 → null；
/// - 取词链路抛错 → null（交由上层歌词源继续回退）；
/// - 只缓存有效歌词：null / 失败不进缓存（下次调用会重新请求），避免一次
///   瞬时网络失败被当成「确实无歌词」钉住 5 分钟。
library;

import '../../data/cache/request_cache.dart';
import '../lx/lx_engine_types.dart';
import '../source_track.dart';
import 'builtin_transport.dart';
import 'channel/channels.dart';

class BuiltinLyricDispatch {
  BuiltinLyricDispatch(this.http, {RequestCache? cache})
    : _cache =
          cache ??
          RequestCache(maxEntries: 64, ttl: const Duration(minutes: 5));

  /// 内置平台 HTTP 传输（组合根注入；测试各自构造）。
  final BuiltinTransport http;

  /// 曲目原生取词缓存（key `{track.id}:lyric`）。
  final RequestCache _cache;

  /// 内置平台原生歌词回退（不支持 / 失败返回 null）。
  Future<LxLyricResult?> fetch(SourceTrack track) async {
    // 注册表同时承担「是不是内置平台」判定：没有取词适配器的 key 直接退出。
    final adapter = SongChannels.forKey(track.sourceKey)?.lyric;
    if (adapter == null) return null;
    try {
      return await _cache.getOrCreate<LxLyricResult?>(
        '${track.id}:lyric',
        () async {
          final info = await adapter(http, track.raw);
          if (info == null || info.isEmpty) return null;
          return LxLyricResult(
            lyric: info.lyric,
            tlyric: _nonEmpty(info.tlyric),
            rlyric: _nonEmpty(info.rlyric),
            lxlyric: _nonEmpty(info.lxlyric),
          );
        },
        // 仅有效结果入缓存；null（瞬时失败或无歌词）本次可用但不保留。
        ttlFor: (value) => value == null ? Duration.zero : _cache.ttl,
      );
    } catch (_) {
      return null;
    }
  }

  /// 清掉某个平台的原生取词缓存（登录态变化后由组合根调用）。
  ///
  /// 缓存 key 形如 `bili:BVxxx:lyric`；登录后强制重新取一次原生字幕。
  void invalidateSource(String sourceKey) {
    _cache.invalidatePrefix('$sourceKey:');
  }

  /// 释放全部原生取词缓存（托盘隐藏 / 系统低内存）。
  ///
  /// 只清已完成结果，不动平台注册表；在途请求照常返回给原等待方，但不会
  /// 写回已清空的缓存（[RequestCache] identity 校验），重复调用安全。
  void clearCache() => _cache.clear();

  static String? _nonEmpty(String? value) {
    final trimmed = value?.trim();
    return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
  }
}

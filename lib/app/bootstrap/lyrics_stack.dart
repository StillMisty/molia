/// 歌词会话栈：LyricsProvider（取词 → 缓存 → 解析 → 预取的唯一实现）
/// 与「下一首歌词预载」接线。
///
/// 歌词服务在本地数据栈构建（歌词服务与下载服务互为依赖，
/// 见 `local_data_stack.dart` 的说明）；这里只装配会话层。
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/lyrics_display_provider.dart';
import '../../providers/lyrics_provider.dart';
import '../../providers/playback_provider.dart';
import '../../playback/playback_power_policy.dart';
import '../../services/app_presence.dart';
import '../../services/bili_account_service.dart';
import '../../services/lyrics/lyrics_source_registry.dart';
import '../../sources/source_manager.dart';
import 'local_data_stack.dart';

/// 歌词会话栈产物。
typedef LyricsStack = ({
  LyricsProvider lyricsProvider,
  LyricsSourceRegistry lyricsSourceRegistry,
});

/// 装配歌词会话（与播放页共享同一实例；去重与预取由 provider 负责）。
LyricsStack buildLyricsStack({
  required LocalDataStack local,
  required ProviderContainer container,
}) {
  return (
    lyricsProvider: container.read(lyricsProvider.notifier),
    lyricsSourceRegistry: local.lyricsSourceRegistry,
  );
}

/// 当前是否真的存在需要歌词的消费面。
///
/// - 任一歌词输出（桌面悬浮窗 / 通知锁屏 / 蓝牙）启用：后台与托盘隐藏
///   仍可能有可见输出，照常取词；
/// - 只有应用内歌词页可见：还要求应用窗口在眼前且移动端未退后台。
///
/// 没有消费面时取词 / 预载都不发起网络请求，等展示面出现后再按当前曲目
/// 补一次。
bool lyricsDemandActive({
  required LyricsDisplayProvider display,
  PlaybackPowerPolicy? powerPolicy,
  AppPresence? presence,
}) {
  if (display.anyOutputEnabled) return true;
  if (!display.inAppLyricsViewActive) return false;
  if ((presence ?? AppPresence.instance).isBackgrounded) return false;
  if (powerPolicy != null && !powerPolicy.shouldLoadLyrics) return false;
  return true;
}

/// B 站登录（本地扫码或同步到达）→ 清 B 站原生取词缓存 → 刷新当前歌词。
///
/// `BuiltinLyricDispatch` 会把「无字幕」的 null 缓存 5 分钟；不清的话登录后
/// 当前曲目仍会命中旧结果，继续显示网易云。
///
/// [isNeeded] 为假（没有歌词消费面）时只标脏、不取词；下次展示面出现时
/// 由 [LyricsProvider.ensureForTrack] 重取原生。
void wireBiliLoginLyricsRefresh({
  required BiliAccountService account,
  required SourceManager sourceManager,
  required LyricsProvider lyricsProvider,
  bool Function()? isNeeded,
}) {
  account.onLoggedIn = () {
    sourceManager.invalidateLyricCacheFor('bili');
    unawaited(lyricsProvider.refreshAfterBiliLogin(isNeeded: isNeeded));
  };
}

/// 下一首歌词预载：统一挂在这里，不依赖歌词组件是否挂载/展开；
/// 去重与缓存写入由 [LyricsProvider.preload] 负责。
///
/// 只有存在歌词消费面且当前确实在播放时才预载下一首（暂停 / 恢复态 /
/// 无人查看时不提前发网络请求）。
///
/// [powerPolicy] 非空时只在「后台仍有歌词输出」或前台才取词；退后台且没有
/// 任何输出时先记下待预载曲目，回前台 / 打开输出后补一次。
void wireNextTrackLyricsPreload({
  required PlaybackProvider playback,
  required LyricsProvider lyricsProvider,
  LyricsDisplayProvider? display,
  PlaybackPowerPolicy? powerPolicy,
}) {
  String? preloadedNextLyricsId;
  void syncNextTrackLyricsPreload() {
    final needed = display == null
        ? (powerPolicy == null || powerPolicy.shouldLoadLyrics)
        : lyricsDemandActive(display: display, powerPolicy: powerPolicy);
    if (!needed) return;
    final snapshot = playback.snapshot;
    if (!snapshot.isPlaying) return;
    final next =
        snapshot.next ??
        (snapshot.upNext.isNotEmpty ? snapshot.upNext.first : null);
    final id = next?.id.uri;
    if (next == null ||
        id == null ||
        id.isEmpty ||
        id == preloadedNextLyricsId) {
      return;
    }
    preloadedNextLyricsId = id;
    unawaited(lyricsProvider.preload(next));
  }

  playback.changes.addListener(syncNextTrackLyricsPreload);
  powerPolicy?.changes.addListener(syncNextTrackLyricsPreload);
  display?.demandChanges.addListener(syncNextTrackLyricsPreload);
  AppPresence.instance.addListener(syncNextTrackLyricsPreload);
  syncNextTrackLyricsPreload();
}

/// 曲目变化 → 歌词会话的唯一加载入口。
///
/// 只在真的存在歌词消费面时按当前曲目加载（应用内歌词页可见或任一歌词
/// 输出启用）；页面 / 输出出现时由展示面信号补一次。去重 / 过期响应 /
/// 空结果重试都由 [LyricsProvider.ensureForTrack] 承担。
///
/// [powerPolicy] 非空时后台没有歌词输出就不取词（切歌只为看不见的页面
/// 拉网络没有意义）；回前台 / 打开输出后由策略通知补一次。
void wireLyricsSession({
  required PlaybackProvider playback,
  required LyricsProvider lyricsProvider,
  LyricsDisplayProvider? display,
  PlaybackPowerPolicy? powerPolicy,
}) {
  void syncCurrentTrack() {
    final needed = display == null
        ? (powerPolicy == null || powerPolicy.shouldLoadLyrics)
        : lyricsDemandActive(display: display, powerPolicy: powerPolicy);
    if (!needed) return;
    unawaited(lyricsProvider.ensureForTrack(playback.snapshot.current));
  }

  playback.changes.addListener(syncCurrentTrack);
  display?.demandChanges.addListener(syncCurrentTrack);
  powerPolicy?.changes.addListener(syncCurrentTrack);
  AppPresence.instance.addListener(syncCurrentTrack);
  syncCurrentTrack();
}

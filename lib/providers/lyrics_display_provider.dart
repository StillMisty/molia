import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../domain/models/playback.dart';
import '../domain/models/track.dart';
import '../services/lyrics_display/audio_route_monitor.dart';
import '../services/lyrics_display/desktop_lyrics_output.dart';
import '../services/lyrics_display/lyric_line_tracker.dart';
import '../services/lyrics_display/lyrics_display_settings.dart';
import '../services/lyrics_display/lyrics_output.dart';
import '../services/notification_permission.dart';
import 'lyrics_provider.dart';
import '../utils/snapshot_source.dart';

/// 桌面悬浮窗控制条动作 → 播放控制命令（由组合根接回 PlaybackProvider）。
enum LyricsPlaybackCommand { playPause, previous, next }

/// 歌词显示调度的低频快照：平台能力 / 输出开关 / 蓝牙路由 / 会话初始化结果。
///
/// 逐行歌词与播放进度不在这里：它们按 tick 走独立通道（`updatePosition` /
/// `syncLyrics`），进快照会按秒级重建 watcher。
@immutable
class LyricsDisplayState {
  const LyricsDisplayState({
    this.capabilities = const <String, LyricsOutputCapability>{},
    this.a2dpConnected = false,
    this.anyOutputEnabled = false,
    this.mediaSessionInitFailed = false,
  });

  /// 各输出端当前能力（键 = [LyricsOutputIds]）。
  final Map<String, LyricsOutputCapability> capabilities;

  /// 蓝牙音频（A2DP）是否连接：蓝牙歌词的门控信号。
  final bool a2dpConnected;

  /// 至少一个输出处于启用配置（用于决定是否主动取词 / 请求通知权限）。
  final bool anyOutputEnabled;

  /// 系统媒体会话初始化失败（平台支持但初始化返回 null）。
  final bool mediaSessionInitFailed;

  /// 输出能力（未登记的输出按不支持处理）。
  LyricsOutputCapability capabilityOf(String outputId) =>
      capabilities[outputId] ?? LyricsOutputCapability.unsupported;
}

/// 歌词显示调度：订阅播放快照 / 进度 / 歌词状态，把「当前该展示什么」
/// 投送到各 [LyricsOutput]。
///
/// - 所有展示策略（行定位、偏移、回退、格式、门控）在 Dart 侧应用；
/// - 只在行 / 播放态变化时下发（[LyricsPresentation] 去重）；
/// - 任一输出失败只降级该输出，不影响播放与 UI。
///
/// 组合根按启动顺序构造它（平台通道 / 输出生命周期），因此它是普通控制器：
/// 低频状态经 [state] 暴露快照，[changes] 通知 Riverpod watcher；命令仍由
/// 设置页等消费方直接调用。
class LyricsDisplayProvider implements SnapshotSource<LyricsDisplayState> {
  LyricsDisplayProvider({
    required LyricsDisplaySettings settings,
    required List<LyricsOutput> outputs,
    this._audioRoute,
    this._themeListenable,
    this._onPlaybackCommand,
    this._mediaSessionInitFailed = false,
  }) : _settings = settings,
       _settingsState = settings.state,
       _outputs = List.unmodifiable(outputs) {
    for (final output in _outputs) {
      if (output is InteractiveLyricsOutput) {
        _subscriptions.add(output.actions.listen(_onOutputAction));
      }
      // 权限撤销 / 重新授予由原生主动上报：设置页的开关与提示要立刻跟上，
      // 不能等下一次回前台才复查。
      if (output is DesktopLyricsOutput) {
        _subscriptions.add(
          output.capabilityChanges.listen((_) {
            if (_disposed) return;
            _changes.notify();
            unawaited(_syncOutputs());
          }),
        );
      }
    }
    _settings.changes.addListener(_onSettingsChanged);
    _audioRoute?.changes.addListener(_onA2dpChanged);
    _themeListenable?.addListener(_onThemeChanged);
    unawaited(_syncOutputs());
    _maybeRequestNotificationPermission();
  }

  final LyricsDisplaySettings _settings;

  /// 设置快照缓存：设置变更时刷新，投送与门控都读它，避免每个 tick 重建。
  LyricsDisplaySettingsState _settingsState;

  final List<LyricsOutput> _outputs;
  final AudioRouteMonitor? _audioRoute;
  final Listenable? _themeListenable;
  final void Function(LyricsPlaybackCommand command)? _onPlaybackCommand;
  final SnapshotSignal _changes = SnapshotSignal();

  /// 应用内歌词页是否正被可见展示（owner 集合：重建替换时避免旧实例误清）。
  final Set<Object> _inAppLyricsViewOwners = {};
  final SnapshotSignal _demandChanges = SnapshotSignal();

  /// 系统媒体会话初始化失败（Android 等平台支持但 init 返回 null）：
  /// 歌词显示设置页据此给出可见提示（否则只剩日志，用户只看到「开关没反应」）。
  final bool _mediaSessionInitFailed;

  /// 本次会话是否已请求过通知权限（首次开启歌词输出时请求）。
  bool _notificationPermissionAsked = false;
  final LyricLineTracker _tracker = const LyricLineTracker();
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  final Map<String, LyricsPresentation> _applied = {};

  Duration _position = Duration.zero;

  /// [_position] 值生效（被接收）的墙上时刻：随位置通道一起更新，投送时
  /// 作为 `positionAtEpochMs` 下发，供输出端补偿传输延迟。
  DateTime? _positionStamp;

  Track? _currentTrack;
  bool _isPlaying = false;
  LyricsState _lyricsState = LyricsState.idle;
  bool _disposed = false;

  @override
  LyricsDisplayState get state => LyricsDisplayState(
    capabilities: {for (final output in _outputs) output.id: output.capability},
    a2dpConnected: _audioRoute?.state ?? false,
    anyOutputEnabled: _anyOutputEnabled,
    mediaSessionInitFailed: _mediaSessionInitFailed,
  );

  @override
  Listenable get changes => _changes;

  bool get _anyOutputEnabled =>
      _settingsState.desktopEnabled ||
      _settingsState.notificationEnabled ||
      _settingsState.bluetoothEnabled;

  /// 是否至少有一个歌词输出处于启用配置。
  bool get anyOutputEnabled => _anyOutputEnabled;

  /// 应用内歌词页当前是否可见。
  bool get inAppLyricsViewActive => _inAppLyricsViewOwners.isNotEmpty;

  /// 是否存在需要歌词的展示面（应用内歌词页或任一输出）。
  ///
  /// 取词链路按此按需加载；启动 / 切歌时没有任何展示面就不发网络请求。
  bool get needsLyrics => inAppLyricsViewActive || _anyOutputEnabled;

  /// 展示面变化信号（不影响 [state] 快照，只通知取词调度）。
  Listenable get demandChanges => _demandChanges;

  /// 应用内歌词页可见性登记（[owner] = 视图实例；同实例重复调用幂等）。
  void setInAppLyricsViewActive(Object owner, bool active) {
    if (_disposed) return;
    final before = needsLyrics;
    if (active) {
      _inAppLyricsViewOwners.add(owner);
    } else {
      _inAppLyricsViewOwners.remove(owner);
    }
    if (needsLyrics != before) _demandChanges.notify();
  }

  /// 首次开启任一歌词输出时请求通知权限（通知/锁屏歌词依赖媒体通知）。
  void _maybeRequestNotificationPermission() {
    if (_notificationPermissionAsked || !_anyOutputEnabled) return;
    _notificationPermissionAsked = true;
    unawaited(NotificationPermission.ensureRequested());
  }

  /// 输出能力（设置页按此显隐分组 / 提示权限）。
  LyricsOutputCapability capabilityOf(String outputId) =>
      state.capabilityOf(outputId);

  /// 复查平台能力（授权返回 / 回前台时调用），并按配置重新激活输出。
  Future<void> refreshCapabilities() async {
    await _desktopOutput?.refreshCapability();
    await _syncOutputs();
    if (!_disposed) _changes.notify();
  }

  /// 跳系统悬浮窗授权页。
  Future<void> requestDesktopOverlayPermission() async {
    await _desktopOutput?.requestPermission();
  }

  /// 重置悬浮窗位置。
  Future<void> resetDesktopPosition() async {
    await _desktopOutput?.resetPosition();
  }

  /// 播放快照变化（曲目 / 播放态）。
  void syncPlayback(PlaybackSnapshot snapshot) {
    if (_disposed) return;
    final track = snapshot.current;
    final trackChanged = track?.id.uri != _currentTrack?.id.uri;
    _currentTrack = track;
    _isPlaying = snapshot.isPlaying;
    if (track == null) {
      _dispatch(force: true);
      return;
    }
    _dispatch(force: trackChanged);
  }

  /// 进度通道（≤4Hz）变化。
  void updatePosition(Duration position) {
    if (_disposed || position == _position) return;
    _position = position;
    _positionStamp = DateTime.now();
    _dispatch();
  }

  /// 歌词会话状态变化。
  void syncLyrics(LyricsState state) {
    if (_disposed) return;
    _lyricsState = state;
    _dispatch(force: true);
  }

  LyricsPresentation? _buildPresentation() {
    final track = _currentTrack;
    if (track == null) return null;
    final lyrics = _lyricsState;
    final ready =
        lyrics.status == LyricsStatus.ready &&
        lyrics.lines.isNotEmpty &&
        lyrics.trackId == track.id.uri;
    final tracked = ready
        ? _tracker.track(
            lines: lyrics.lines,
            translations: lyrics.translations,
            romas: lyrics.romas,
            isSynced: lyrics.isSynced,
            position: _position,
            title: track.title,
            offsetMs: _settingsState.offsetMs,
            translationEnabled: _settingsState.translationEnabled,
            romaEnabled: _settingsState.romaEnabled,
            unsyncedBehavior: _settingsState.unsyncedBehavior,
            maxLines: _settingsState.desktopMaxLines,
          )
        : const TrackedLine();
    final scrollFollowsSinging =
        _settingsState.desktopScrollMode == DesktopScrollMode.followSinging;
    var lineStartMs = tracked.lineStartMs;
    var lineEndMs = tracked.lineEndMs;
    if (!scrollFollowsSinging) {
      // 匀速滚动：跨度取「首词开始 → 末词结束」（有逐字数据时），
      // 否则沿用行时间轴；词轴缺失 / 非法时回落到行时间轴。
      // 末词越过切行时刻（脏词轴）时把终点夹到行尾：否则切行时还没滚完，
      // 行尾永远看不到（原生侧同口径的兜底见 `CurrentLineView.playedFraction`）。
      final words = tracked.words;
      if (words != null && words.isNotEmpty) {
        final start = words.first.start.inMilliseconds;
        final end = words.last.end.inMilliseconds;
        if (end > start) {
          lineStartMs = start;
          lineEndMs = tracked.lineEndMs > start
              ? math.min(end, tracked.lineEndMs)
              : end;
        }
      }
    }
    return LyricsPresentation(
      trackId: track.id.uri,
      title: track.title,
      line: tracked.line,
      extended: tracked.extended,
      upcoming: tracked.upcoming,
      isPlaying: _isPlaying,
      hasLyrics: ready,
      words: tracked.words,
      // 行身份：trackId + lineIndex。输出端据此识别「文本相同的下一句」，
      // 前奏预览 / 回退 / 间奏空行则用 -1 / hasCurrentLine=false 区分。
      lineIndex: tracked.index,
      hasCurrentLine: tracked.index >= 0,
      // 与行跟踪同一有效位置（叠加歌词偏移），逐字渐染与之对齐。
      positionMs: _position.inMilliseconds + _settingsState.offsetMs,
      positionAtEpochMs:
          (_positionStamp ?? DateTime.now()).millisecondsSinceEpoch,
      scrollFollowsSinging: scrollFollowsSinging,
      lineStartMs: lineStartMs,
      lineEndMs: lineEndMs,
    );
  }

  void _dispatch({bool force = false}) {
    if (_disposed) return;
    // 同一 tick 里所有输出共享同一份 presentation：桌面歌词 + 媒体会话都开
    // 时，之前会在循环里把行跟踪 / 偏移计算跑两遍。只在真正有启用的输出时
    // 才构建（首次需要才懒算），保持「全部关闭时不产生计算」。
    LyricsPresentation? presentation;
    var built = false;
    for (final output in _outputs) {
      if (!_isOutputEnabled(output.id)) {
        if (_applied.remove(output.id) != null) {
          unawaited(_guard(output.clear()));
        }
        continue;
      }
      if (!built) {
        presentation = _buildPresentation();
        built = true;
      }
      final current = presentation;
      if (current == null) {
        if (_applied.remove(output.id) != null) {
          unawaited(_guard(output.clear()));
        }
        continue;
      }
      if (!force && _applied[output.id] == current) continue;
      _applied[output.id] = current;
      unawaited(_guard(output.apply(current)));
    }
  }

  bool _isOutputEnabled(String outputId) {
    switch (outputId) {
      case LyricsOutputIds.desktop:
        return _settingsState.desktopEnabled;
      case LyricsOutputIds.media:
        return _settingsState.notificationEnabled ||
            _settingsState.bluetoothEnabled;
      default:
        return false;
    }
  }

  Future<void> _guard(Future<void> future) async {
    try {
      await future;
    } catch (_) {
      // 任一输出失败只降级该输出，不影响播放 / UI。
    }
  }

  Future<void> _syncOutputs() async {
    if (_disposed) return;
    for (final output in _outputs) {
      await _guard(output.start(_settingsState));
    }
    _dispatch(force: true);
  }

  void _onSettingsChanged() {
    if (_disposed) return;
    final neededBefore = needsLyrics;
    _settingsState = _settings.state;
    if (needsLyrics != neededBefore) _demandChanges.notify();
    _maybeRequestNotificationPermission();
    unawaited(_syncOutputs());
    _changes.notify();
  }

  void _onA2dpChanged() {
    if (_disposed) return;
    _dispatch(force: true);
    _changes.notify();
  }

  void _onThemeChanged() {
    if (_disposed) return;
    // 主题变化（莫奈 / 封面取色 / 亮度）→ 重新下发跟随主题的歌词颜色；
    // 主题自身已有 UI 通知，这里不需要再 notify。
    unawaited(_syncOutputs());
  }

  void _onOutputAction(LyricsOutputAction action) {
    if (_disposed) return;
    switch (action) {
      case LyricsOutputAction.playPause:
        _onPlaybackCommand?.call(LyricsPlaybackCommand.playPause);
      case LyricsOutputAction.previous:
        _onPlaybackCommand?.call(LyricsPlaybackCommand.previous);
      case LyricsOutputAction.next:
        _onPlaybackCommand?.call(LyricsPlaybackCommand.next);
      case LyricsOutputAction.toggleTranslation:
        unawaited(
          _settings.setTranslationEnabled(!_settingsState.translationEnabled),
        );
      case LyricsOutputAction.lock:
        unawaited(_settings.setDesktopLock(!_settingsState.desktopLock));
      case LyricsOutputAction.close:
        unawaited(_settings.setDesktopEnabled(false));
    }
  }

  DesktopLyricsOutput? get _desktopOutput {
    for (final output in _outputs) {
      if (output is DesktopLyricsOutput) return output;
    }
    return null;
  }

  /// 释放订阅与输出；组合根退出时调用。
  void dispose() {
    _disposed = true;
    _inAppLyricsViewOwners.clear();
    _settings.changes.removeListener(_onSettingsChanged);
    _audioRoute?.changes.removeListener(_onA2dpChanged);
    _themeListenable?.removeListener(_onThemeChanged);
    for (final sub in _subscriptions) {
      unawaited(sub.cancel());
    }
    _subscriptions.clear();
    for (final output in _outputs) {
      unawaited(_guard(output.stop()));
    }
  }
}

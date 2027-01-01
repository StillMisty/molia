/// AI 推歌控制器：**当前推荐（active）** + **历史推荐** + **推歌会话（电台）**。
///
/// 定位（对齐「个性推荐」）：
/// - 历史批次持久化在 [AiRecommendationStore]（索引 + 每批一键），任何时刻
///   可浏览、可播放；显式「生成推荐 / 换一批」才切换 active；
/// - 手动补批与队列低水位自动补歌只追加队列 + 写历史（`manualFeed` /
///   `autoFeed`），**不切换 active**；自动补歌不产生任何可见进度；
/// - `enabled` 是功能启用（持久化；退出队列不关功能），`status` 是电台状态。
///
/// 深模块分工：
/// - 生成策略 / 请求组装在 [AiGenerationRequest] + [AiGenerationExecutor]；
/// - 电台状态机与曲目跟踪在 [AiRadioSession]；
/// - 反馈账本（本轮 + 长期记忆）在 [AiFeedbackBook]。
/// 本类只保留配置 / 同意 / 偏好、历史门面与命令编排，并对外委托现有 getter。
///
/// 组合根接线（main.dart）：播放快照 / 进度接进 [onPlaybackChanged] /
/// [onPositionChanged]；跳过判定、低水位静默补歌都在会话模块内判定。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';

import '../data/mapping/track_mapper.dart';
import '../domain/models/ai_dj.dart';
import '../domain/models/failure.dart';
import '../domain/models/playback.dart';
import '../domain/models/track.dart';
import '../services/ai/ai_generation_executor.dart';
import '../services/ai/ai_generation_request.dart';
import '../services/ai/ai_recommendation_service.dart';
import '../services/ai/ai_recommendation_store.dart';
import '../services/ai/ai_settings_store.dart';
import '../services/ai/ai_text.dart';
import 'ai_dj_history_controller.dart';
import 'ai_feedback_book.dart';
import 'ai_radio_session.dart';
import 'library_provider.dart';
import 'playback_provider.dart';
import '../utils/snapshot_source.dart';

/// AI 推歌的不可变快照：UI 可见的全部状态（配置 / 开关 / 批次 / 反馈 / 历史）。
///
/// 由 [AiDjProvider.state] 在每次变更后重建；订阅面是
/// `aiDjProvider`（`SnapshotNotifier`）。生成进度不在这里：它是高频分片，
/// 走 `AiDjProvider.generationState`（窄订阅），只把忙碌位 / 换一首的离散
/// 变化复制进快照。
@immutable
class AiDjState {
  AiDjState({
    required this.config,
    required this.consentGranted,
    required this.enabled,
    required this.status,
    required this.isFeeding,
    required this.isBusy,
    required this.queueBusy,
    required this.replacingUri,
    required this.preferencesRevision,
    required this.preferences,
    required this.feedbackMemory,
    required this.seeds,
    required this.autoFeedHalted,
    required this.autoFeedFailures,
    required this.autoFeedError,
    required this.lastSentPrompt,
    required this.lastRawResponse,
    required this.recommendations,
    required this.historyEntries,
    required this.lastError,
    required this.queuedCount,
    required Set<String> queuedUris,
    required this.skippedLabels,
    required this.likedLabels,
    required this.rememberedSkippedLabels,
    required this.rememberedLikedLabels,
    required this.mergedSkippedLabels,
    required this.mergedLikedLabels,
    required this.notInterestedItems,
  }) : queuedUris = Set.unmodifiable(queuedUris);

  final LlmConfig? config;
  final bool consentGranted;
  final bool enabled;
  final AiDjStatus status;

  /// 电台是否生效（生成中 / 推歌中）。
  final bool isFeeding;

  /// 显式操作进行中（生成 / 加入队列 / 重找未解析）。
  final bool isBusy;

  /// 队列操作（起播 / 入队 / 历史播放）是否在途。
  final bool queueBusy;

  /// 正在「换一首」的曲目；null 表示没有行内替换。
  final String? replacingUri;

  /// 推荐偏好的单调版本（页面据此重载发送原文预览）。
  final int preferencesRevision;
  final AiPreferences preferences;
  final AiFeedbackMemory feedbackMemory;
  final List<String> seeds;

  final bool autoFeedHalted;
  final int autoFeedFailures;
  final SourceFailure? autoFeedError;

  /// 上次实际发送的提示词 / LLM 原始返回（内存；不落盘、不打日志）。
  final AiPrompt? lastSentPrompt;
  final String? lastRawResponse;

  /// 当前推荐（可能为空：未生成 / 已清空）与历史索引（含当前批）。
  final AiDjBatch? recommendations;
  final List<AiDjHistoryEntry> historyEntries;

  final SourceFailure? lastError;

  /// 队列里「当前及之后」仍属于本会话的 AI 曲目数。
  final int queuedCount;

  /// 播放队列里的曲目 uri（列表项「已在队列」标记用）。
  final Set<String> queuedUris;

  final List<String> skippedLabels;
  final List<String> likedLabels;
  final List<String> rememberedSkippedLabels;
  final List<String> rememberedLikedLabels;
  final List<String> mergedSkippedLabels;
  final List<String> mergedLikedLabels;

  /// 手动「不感兴趣」项（可撤销）。
  final List<ResolvedRecommendation> notInterestedItems;

  bool get hasConfig => config != null;

  bool get hasReplacing => replacingUri != null;

  bool get hasRecommendations =>
      recommendations != null && recommendations!.items.isNotEmpty;

  DateTime? get lastUpdatedAt => recommendations?.generatedAt;
  String? get activeBatchId => recommendations?.id;
  int get historyCount => historyEntries.length;

  bool isActiveBatch(String id) => recommendations?.id == id;

  /// 列表项是否已在播放队列（页面标记「队列中」）。
  bool isQueued(String uri) => queuedUris.contains(uri);

  /// 是否正在替换某一行（行内进度，其他行仍可操作）。
  bool isReplacing(String uri) => replacingUri == uri;
}

class AiDjProvider implements SnapshotSource<AiDjState> {
  AiDjProvider({
    required this._playbackProvider,
    required this._libraryProvider,
    required this._recommendationService,
    required this._settingsStore,
    AiRecommendationStore? recommendationStore,
  }) {
    _generation = AiGenerationExecutor();
    _generation.state.addListener(_onGenerationStateChanged);
    _feedback = AiFeedbackBook(
      persist: _settingsStore.saveFeedbackMemory,
      onRevision: _bumpPreferencesRevision,
    );
    _radio = AiRadioSession(
      playbackProvider: _playbackProvider,
      libraryProvider: _libraryProvider,
      onSkip: _feedback.recordSkip,
      onRoundReset: _feedback.resetRound,
    );
    _history = AiDjHistoryController(
      store: recommendationStore ?? AiRecommendationStore(),
      decode: _restoreBatch,
      encode: _toStored,
    );
  }

  final PlaybackProvider _playbackProvider;
  PlaybackProvider? _attachedPlayback;
  final LibraryProvider _libraryProvider;
  final AiRecommendationGenerator _recommendationService;
  final AiSettingsStore _settingsStore;
  final Logger _logger = Logger('molia.ai_dj_provider');
  final SnapshotSignal _changes = SnapshotSignal();

  late final AiDjHistoryController _history;

  /// 生成执行器：token / epoch / 取消 / 可见进度 / 空批次失败只在这里维护。
  late final AiGenerationExecutor _generation;

  /// 反馈账本：本轮反馈 + 跨重启记忆 + 不感兴趣撤销栈。
  late final AiFeedbackBook _feedback;

  /// 电台会话：状态机、曲目跟踪、队列操作互斥位与补歌失败计数。
  late final AiRadioSession _radio;

  /// 上一次转发给聚合通知的生成离散状态（进度分片不转发）。
  bool _lastGenerationBusy = false;
  String? _lastReplacingUri;

  /// 上一次在播放快照变化后展示过的派生排队数（用于补一次通知）。
  int _lastQueuedCount = 0;

  // 常量保留在门面上，历史调用方无需改引用；实现口径归会话模块。
  static const int lowWatermark = AiRadioSession.lowWatermark;
  static const int maxConsecutiveFailures =
      AiRadioSession.maxConsecutiveFailures;
  static const int completionToleranceMs = AiRadioSession.completionToleranceMs;

  LlmConfig? _config;
  bool _consentGranted = false;
  bool _enabled = false;

  AiPreferences _preferences = AiPreferences.defaults;

  SourceFailure? _lastError;

  AiPrompt? _lastSentPrompt;
  String? _lastRawResponse;

  int _preferencesRevision = 0;

  /// UI 可见状态的不可变快照；每次 [_notify] 后由 provider 重新读取。
  @override
  AiDjState get state => AiDjState(
    config: _config,
    consentGranted: _consentGranted,
    enabled: _enabled,
    status: _radio.status,
    isFeeding: _radio.isFeeding,
    isBusy: _generation.isBusy || _radio.queueBusy,
    queueBusy: _radio.queueBusy,
    replacingUri: _generation.replacingUri,
    preferencesRevision: _preferencesRevision,
    preferences: _preferences,
    feedbackMemory: _feedback.memory,
    seeds: _feedback.seeds,
    autoFeedHalted: _radio.autoFeedHalted,
    autoFeedFailures: _radio.autoFeedFailures,
    autoFeedError: _radio.autoFeedError,
    lastSentPrompt: _lastSentPrompt,
    lastRawResponse: _lastRawResponse,
    recommendations: _history.active,
    historyEntries: _history.entries,
    lastError: _lastError,
    queuedCount: _radio.queuedCount,
    queuedUris: _radio.queuedUris,
    skippedLabels: _feedback.skippedLabels,
    likedLabels: _feedback.likedLabels,
    rememberedSkippedLabels: _feedback.rememberedSkippedLabels,
    rememberedLikedLabels: _feedback.rememberedLikedLabels,
    mergedSkippedLabels: _feedback.mergedSkippedLabels,
    mergedLikedLabels: _feedback.mergedLikedLabels,
    notInterestedItems: _feedback.notInterestedItems,
  );

  @override
  Listenable get changes => _changes;

  /// 显式生成状态（独立 ValueListenable）：进度分片只通知它，不触发聚合通知。
  ValueListenable<AiGenerationState> get generationState => _generation.state;

  /// 显式生成的阶段进度；静默补歌永远不设置它。
  AiDjProgress? get progress => _generation.progress;

  Future<void>? _initFuture;

  /// 读配置 / 偏好 / 历史；幂等（页面按需触发，不再放在应用启动路径）。
  ///
  /// 配置走本机凭据库（明文 SQLite）；读取失败按未配置降级。
  Future<void> init() => _initFuture ??= _init();

  Future<void> _init() async {
    // 配置 / 确认 / 开关 / 偏好 / 反馈记忆互不依赖：并行读。其中配置走安全
    // 存储（本机凭据库），串行会把多次冷读叠加到启动尾巴。
    // 历史索引 / active 批次也不依赖设置：同样并行起步，最后再统一接状态。
    final historyReady = _history.init();
    final (config, consentGranted, enabled, preferences, feedback) = await (
      _settingsStore.readConfig(),
      _settingsStore.hasConsent(),
      _settingsStore.readEnabled(),
      _settingsStore.readPreferences(),
      _settingsStore.readFeedbackMemory(),
    ).wait;
    _config = config;
    _consentGranted = consentGranted;
    _enabled = enabled;
    _preferences = preferences.copyWith(seeds: feedback.seeds);
    _feedback.replaceMemory(feedback);

    await historyReady;
    // 冷启动恢复的 AI 队列继续自动补歌，不需要用户再点一次播放。
    final snapshot = _playbackProvider.snapshot;
    final adopted = _radio.adoptIfNeeded(snapshot, canAdopt: _canRunRadio);
    _notify();
    if (adopted) _maybeAutoFeed(snapshot);
  }

  bool get _hasConfig => _config != null;

  /// 显式操作进行中（生成 / 加入队列 / 重找未解析）。
  bool get _isBusy => _generation.isBusy || _radio.queueBusy;

  /// 恢复态 / 切回 AI 队列时允许接管（显式 stop 后会话自身不接管）。
  bool get _canRunRadio => _enabled && _hasConfig && _consentGranted;

  Future<void> saveConfig(LlmConfig config) async {
    await _settingsStore.saveConfig(config);
    _config = config;
    _lastError = null; // 新配置：允许自动生成/重试
    _notify();
  }

  /// 重新从存储读取配置（跨设备同步应用远端凭证后由注册表重载钩子调用）。
  Future<void> reloadConfig() async {
    final config = await _settingsStore.readConfig();
    if (_sameConfig(_config, config)) return;
    _config = config;
    _lastError = null;
    _notify();
  }

  /// 重新读取偏好 / 反馈记忆（跨设备同步设置后由注册表重载钩子调用）。
  Future<void> reloadPreferences() async {
    final preferences = await _settingsStore.readPreferences();
    final feedback = await _settingsStore.readFeedbackMemory();
    _preferences = preferences.copyWith(seeds: feedback.seeds);
    _feedback.replaceMemory(feedback);
    _bumpPreferencesRevision();
    _notify();
  }

  /// 重新读取功能开关 / 隐私确认（跨设备同步设置后由注册表重载钩子调用）。
  ///
  /// 与 [setEnabled] 的本地路径保持同一后果：远端关闭时同样收掉电台与自动
  /// 补歌，否则界面显示「已关闭」但控制器还会继续推歌。
  Future<void> reloadAccess() async {
    final (enabled, consentGranted) = await (
      _settingsStore.readEnabled(),
      _settingsStore.hasConsent(),
    ).wait;
    if (_enabled == enabled && _consentGranted == consentGranted) return;
    _enabled = enabled;
    _consentGranted = consentGranted;
    if (!enabled) {
      _radio.markOff();
      _radio.clearTracked();
      _cancelAutoFeed();
    }
    _notify();
  }

  static bool _sameConfig(LlmConfig? a, LlmConfig? b) =>
      a?.baseUrl == b?.baseUrl &&
      a?.apiKey == b?.apiKey &&
      a?.model == b?.model;

  Future<void> clearConfig() async {
    await _settingsStore.clearConfig();
    _config = null;
    _lastError = null;
    _notify();
  }

  Future<void> grantConsent() async {
    await _settingsStore.grantConsent();
    _consentGranted = true;
    _lastError = null;
    _notify();
  }

  /// 连接测试（页面「测试连接」按钮）；失败抛 [SourceFailure]。
  Future<void> testConnection(LlmConfig config) =>
      _recommendationService.testConnection(config);

  /// 上行数据摘要（「本次发送的数据」；失败返回 null，UI 隐藏该区块）。
  Future<AiUpstreamSummary?> summarizeUpstream() async {
    try {
      return await _recommendationService.summarizeUpstream(
        preferences: _snapshotPreferences(),
      );
    } catch (e) {
      _logger.warning('AI 推歌：上行摘要失败 $e');
      return null;
    }
  }

  /// 预览实际会发送的提示词（只读：不标记喜欢、不写反馈记忆）。
  Future<AiPrompt?> previewPrompt() async {
    if (!_hasConfig) return null;
    try {
      final request = _buildGenerationRequest(
        count: _preferences.batchSize,
        commitLikes: false,
      );
      return await _recommendationService.buildPromptPreview(
        count: request.count,
        preferences: request.preferences,
        skippedLabels: request.feedback.skipped,
        likedLabels: request.feedback.liked,
        excludeLabels: request.exclusions.labels,
      );
    } catch (e) {
      _logger.warning('AI 推歌：提示词预览失败 $e');
      return null;
    }
  }

  /// 功能开关：只控制「推荐可用」，不接管播放（播放全部/点某首才进电台）。
  Future<void> setEnabled(bool value) async {
    if (value == _enabled) return;
    _enabled = value;
    await _settingsStore.saveEnabled(value);
    if (!value) {
      _radio.markOff();
      _radio.clearTracked();
      _cancelAutoFeed();
    }
    _notify();
    if (value) await ensureRecommendations();
  }

  /// 保存推荐偏好：改动即时生效，只影响下一次生成，不自动生成。
  Future<void> savePreferences(AiPreferences preferences) async {
    // 净化已由 AiPreferences.tryFromJson 在读取时完成；这里只固定「种子
    // 以反馈记忆为准」这一条会话语义，不再重复截断 / 校正。
    final next = preferences.copyWith(seeds: _feedback.seeds);
    final autoFeedDisabled = _preferences.autoFeed && !next.autoFeed;
    final autoFeedEnabled = !_preferences.autoFeed && next.autoFeed;
    if (autoFeedDisabled) _cancelAutoFeed();
    _preferences = next;
    if (autoFeedEnabled) _radio.resetAutoFeed();
    _bumpPreferencesRevision();
    // 偏好页是即时保存：先让 UI 用上新值，再落盘。
    _notify();
    try {
      await _settingsStore.savePreferences(next);
    } catch (e) {
      _logger.warning('AI 推歌：保存推荐偏好失败 $e');
    }
  }

  Future<void> resetPreferences() =>
      savePreferences(AiPreferences.defaults.copyWith(seeds: _feedback.seeds));

  /// 自动补歌开关：走统一偏好保存路径（关闭取消在途静默任务，打开清除停止态）。
  Future<void> setAutoFeed(bool value) async {
    if (value == _preferences.autoFeed) return;
    await savePreferences(_preferences.copyWith(autoFeed: value));
  }

  /// 用户手动恢复自动补歌（连续失败停止后）。
  void resumeAutoFeed() {
    if (!_preferences.autoFeed) return;
    _radio.resetAutoFeed();
    _notify();
  }

  /// 确保有可浏览的推荐列表。
  ///
  /// 仅在「启用 + 已配置 + 已确认 + 列表缺失 + 上次没有失败」时生成：
  /// 不跨天自动换批（不静默消耗 token），失败后也不自动重试。
  Future<void> ensureRecommendations() async {
    if (!_enabled || !_hasConfig || !_consentGranted) return;
    if (_history.active != null) return;
    if (_lastError != null) return;
    await refreshRecommendations();
  }

  void _cancelAutoFeed() => _generation.cancelAutoFeed();

  /// 「生成推荐 / 换一批」：新批成为 active，旧 active 留在历史。
  Future<void> refreshRecommendations() async {
    if (!_hasConfig || _isBusy) return;
    await _runExplicitGeneration(
      origin: AiDjOrigin.refresh,
      count: _preferences.batchSize,
    );
  }

  /// 取消显式生成：不写错误、不动列表；晚到结果按 epoch 丢弃。
  void cancelGeneration() => _generation.cancelExplicit();

  /// 开始推歌（电台）：用当前推荐替换当前队列并从 [fromIndex] 起播。
  ///
  /// 只挡队列操作：显式生成进行中仍可从旧列表起播 / 跳转。
  Future<void> startRadio({int fromIndex = 0}) async {
    if (_radio.queueBusy) return;
    if (_history.active == null) {
      await ensureRecommendations();
    }
    final batch = _history.active;
    if (batch == null || batch.items.isEmpty) return;
    final takeover = AiRadioTakeOver(
      items: batch.items,
      startIndex: fromIndex,
      contextName: kAiDjContextName,
    );
    final uri = batch.items[takeover.clampedIndex].track.id.uri;
    _radio.clearStoppedByUser();
    if (_radio.isQueued(uri)) {
      await _playbackProvider.playLocalQueueItemById(uri);
      _radio.markTracked(uri);
      return;
    }

    _lastError = null;
    // 同步前缀已落「准备中 + 互斥位」，这里按原时点补一次通知。
    final transition = _radio.takeOver(takeover);
    _notify();
    final result = await transition;
    _reportTakeOverFailure(result, '起播失败');
    _notify();
  }

  /// 播放推荐中的某一首：已在队列则跳转，否则从该首接管队列。
  Future<void> playRecommendation(int index) => startRadio(fromIndex: index);

  /// 「全部加入队列」：把当前推荐里还没入队的曲目追加到队尾（不打断播放）。
  Future<void> enqueueRecommendations() async {
    final batch = _history.active;
    if (batch == null || batch.items.isEmpty || _radio.queueBusy) return;
    final missing = _radio.missingFromQueue(batch.items);
    if (missing.isEmpty) return;
    _radio.beginQueueOperation();
    _lastError = null;
    _notify();
    try {
      await _radio.enqueueTracks(missing);
    } catch (e) {
      _lastError = _failureOf(e);
      _logger.severe('AI 推歌：加入队列失败', e);
    } finally {
      _radio.endQueueOperation();
      _notify();
    }
  }

  /// 手动「补一批到队尾」：显式操作（可显示进度），但**不切换 active**。
  Future<void> feedMore() async {
    if (_isBusy) return;
    if (_radio.status != AiDjStatus.playing &&
        _radio.status != AiDjStatus.error) {
      return;
    }
    final batch = await _runExplicitGeneration(
      origin: AiDjOrigin.manualFeed,
      count: _preferences.batchSize,
    );
    if (batch != null) {
      if (_radio.status == AiDjStatus.error) _radio.markPlaying();
    }
  }

  /// 单曲「换一首」：重新生成一首替换当前推荐项；已在队列则原位跟随替换。
  Future<void> replaceRecommendation(int index) async {
    final batch = _history.active;
    if (batch == null ||
        index < 0 ||
        index >= batch.items.length ||
        _isBusy ||
        _generation.replacingUri != null) {
      return;
    }
    final target = batch.items[index];
    final targetUri = target.track.id.uri;
    final request = _buildGenerationRequest(count: 1, commitLikes: true);
    _lastError = null;

    await _generation.run<void>(
      intent: AiGenerationIntent(
        origin: AiDjOrigin.refresh,
        request: request,
        lane: AiGenerationLane.replace,
        replacingUri: targetUri,
        emptyBatchMessage: '换一首没有生成可播放的曲目',
      ),
      invoke: _invokeGeneration,
      commit: (generated) async {
        final replacement = generated.items.first;
        final latest = _history.active;
        if (latest == null || latest.id != batch.id) return;
        final items = List<ResolvedRecommendation>.of(latest.items);
        if (index >= items.length) return;
        items[index] = replacement;
        await _history.updateActive(latest.copyWith(items: items));
        if (_radio.isQueued(targetUri)) {
          await _radio.replaceQueuedTrack(target, replacement);
        }
      },
      onFailure: _onGenerationFailure,
    );
  }

  /// 未解析项「重新找一次」：只重新搜索，不重新调 LLM。
  Future<void> retryUnresolved() async {
    final batch = _history.active;
    if (batch == null || batch.unresolved.isEmpty || _isBusy) return;
    final request = _buildGenerationRequest(
      count: batch.unresolved.length,
      commitLikes: false,
    );
    await _generation.run<void>(
      intent: AiGenerationIntent(
        origin: AiDjOrigin.refresh,
        request: request,
        lane: AiGenerationLane.explicit,
        initialProgress: AiDjProgress(
          phase: AiDjPhase.resolving,
          startedAt: DateTime.now(),
          total: batch.unresolved.length,
          targetCount: batch.unresolved.length,
        ),
        requirePlayableResult: false,
      ),
      invoke: (token, request, onProgress) =>
          _recommendationService.resolveUnresolved(
            batch: batch,
            preferences: request.preferences,
            cancelToken: token,
            onProgress: onProgress,
          ),
      commit: (updated) => _history.updateActive(updated),
      onFailure: _onGenerationFailure,
    );
  }

  /// 「不感兴趣」：从当前推荐移除 + 长期记忆（下一批不再推荐），可撤销。
  Future<void> markNotInterested(String uri) async {
    final batch = _history.active;
    if (batch == null) return;
    final index = batch.items.indexWhere((item) => item.track.id.uri == uri);
    if (index < 0) return;
    final item = batch.items[index];
    _feedback.rememberNotInterested(index, item);
    final items = List<ResolvedRecommendation>.of(batch.items)..removeAt(index);
    await _history.updateActive(batch.copyWith(items: items));
    await _feedback.persist();
    _notify();
  }

  /// 撤销「不感兴趣」：原位插回列表并解除排除（长期记忆同步移除）。
  Future<void> undoNotInterested(String uri) async {
    final entry = _feedback.undo(uri);
    if (entry == null) return;
    final batch = _history.active;
    if (batch != null) {
      final items = List<ResolvedRecommendation>.of(batch.items);
      items.insert(entry.index.clamp(0, items.length), entry.item);
      await _history.updateActive(batch.copyWith(items: items));
    }
    await _feedback.persist();
    _notify();
  }

  /// 「多来点这种」：加入种子，下一批成功生成后消费；失败/重启前保留。
  Future<void> addSeed(String label) async {
    final value = label.trim();
    if (value.isEmpty) return; // 空输入不算一次偏好变更，也不发通知。
    await _feedback.addSeed(value);
    _notify();
  }

  Future<void> removeSeed(String label) async {
    await _feedback.removeSeed(label);
    _notify();
  }

  /// 清空长期记忆（确认由页面负责）。
  Future<void> clearFeedbackMemory() async {
    await _feedback.clearMemory();
    _notify();
  }

  /// 历史「播放这批」：加载 → 设为 active → 强制替换队列并从 [startIndex] 起播。
  ///
  /// 起点只影响从哪首开始，不重排批次：历史页展开后点任意曲目也能从那一首
  /// 起播，同时保有「整批接管当前队列」的语义。越界起点由接管意图夹取。
  /// 功能关闭时按普通队列播放（不启动自动补歌）。
  Future<void> playHistoryBatch(String id, {int startIndex = 0}) async {
    final batch = await loadHistoryBatch(id);
    if (batch == null || batch.items.isEmpty || _radio.queueBusy) return;
    _radio.clearStoppedByUser();
    _feedback.clearUndo();
    await _history.setActive(id);
    final takeover = AiRadioTakeOver(
      items: batch.items,
      startIndex: startIndex,
      contextName: _enabled ? kAiDjContextName : null,
      adopt: _enabled,
      // 历史播放不是生成准备；失败也只写 lastError，不改电台状态。
      enterPreparing: false,
      errorOnFailure: false,
    );
    final transition = _radio.takeOver(takeover);
    _notify();
    final result = await transition;
    _reportTakeOverFailure(result, '播放历史批次失败');
    _notify();
  }

  /// 接管失败的统一出口：会话只管状态，错误映射与日志仍归门面。
  void _reportTakeOverFailure(AiRadioTakeOverResult result, String label) {
    switch (result) {
      case AiRadioTakeOverSuccess():
        return;
      case AiRadioTakeOverFailure(:final error):
        _lastError = _failureOf(error);
        _logger.severe('AI 推歌：$label', error);
    }
  }

  /// 历史「加入队列」：只追加未入队曲目，不切换 active。
  Future<void> enqueueHistoryBatch(String id) async {
    final batch = await loadHistoryBatch(id);
    if (batch == null || _radio.queueBusy) return;
    final missing = _radio.missingFromQueue(batch.items);
    if (missing.isEmpty) return;
    _radio.beginQueueOperation();
    _notify();
    try {
      await _radio.enqueueTracks(missing);
    } catch (e) {
      _lastError = _failureOf(e);
      _logger.severe('AI 推歌：历史批次加入队列失败', e);
    } finally {
      _radio.endQueueOperation();
      _notify();
    }
  }

  /// 历史「设为当前」：只切换浏览列表，不动队列。
  Future<void> setActiveBatch(String id) async {
    if (await _history.load(id) == null) return;
    _feedback.clearUndo();
    if (await _history.setActive(id)) _notify();
  }

  /// 历史「删除」：只删历史记录，不动正在播放的队列。
  Future<void> deleteHistoryBatch(String id) async {
    final wasActive = _history.active?.id == id;
    if (!await _history.delete(id)) {
      _logger.warning('AI 推歌：删除历史批次失败，保留内存状态');
      return;
    }
    if (wasActive) _feedback.clearUndo();
    _notify();
  }

  /// 清空历史：默认保留 active（只删记录之外的历史与批次键）。
  Future<void> clearHistory() async {
    if (!await _history.clear()) {
      _logger.warning('AI 推歌：清空历史失败，保留内存状态');
      return;
    }
    _notify();
  }

  /// 按需加载历史详情（不切换 active）。
  Future<AiDjBatch?> loadHistoryBatch(String id) => _history.load(id);

  /// 重新读取历史索引与 active（同步应用远端 AI 推荐历史后调用）。
  Future<void> reloadHistory() async {
    await _history.reload();
    if (!_disposed) _notify();
  }

  /// 退出推歌（电台）。默认保留当前队列继续播放（清空由调用方显式传 false）。
  ///
  /// 功能启用状态与推荐列表不受影响（退出队列 ≠ 关闭功能）。
  Future<void> stop({bool keepQueue = true}) async {
    _radio.markStoppedByUser();
    if (_radio.status == AiDjStatus.off) return;
    _cancelAutoFeed();
    _radio.stop();
    _lastError = null;
    _notify();
    if (!keepQueue) {
      await _playbackProvider.stopLocalPlayback();
    }
  }

  /// 把播放快照 / 进度订阅收进 provider 生命周期，dispose 时一并摘除。
  void attachPlayback(PlaybackProvider playback) {
    if (_disposed) return;
    final previous = _attachedPlayback;
    if (identical(previous, playback)) return;
    if (previous != null) {
      previous.changes.removeListener(onPlaybackChanged);
      previous.position.removeListener(onPositionChanged);
    }
    _attachedPlayback = playback;
    playback.changes.addListener(onPlaybackChanged);
    playback.position.addListener(onPositionChanged);
  }

  /// 播放快照变化：跳过判定 + 低水位静默补歌。
  ///
  /// 播放被停止或队列换成本地内容时只结束「电台」，功能保持启用。
  void onPlaybackChanged() {
    if (_disposed) return;
    _handlePlaybackChanged();
    // 队列推进会让派生的 queuedCount 变小：这里按「上次展示值」补一次
    // 通知，页面上的「队列中还有 N 首推荐」才不会停在上一次生成时的数字。
    final current = _radio.queuedCount;
    if (current != _lastQueuedCount) {
      _lastQueuedCount = current;
      _notify();
    }
  }

  void _handlePlaybackChanged() {
    final snapshot = _playbackProvider.snapshot;
    if (_radio.adoptIfNeeded(snapshot, canAdopt: _canRunRadio)) {
      _notify();
    }
    if (_radio.onSnapshot(snapshot)) _notify();
    _maybeAutoFeed(snapshot);
  }

  /// 进度 tick：记录当前 AI 曲目到达的最大位置（跳过判定用）。
  void onPositionChanged() {
    if (_disposed) return;
    _radio.onPosition(_playbackProvider.currentPosition);
  }

  Future<AiDjBatch?> _runExplicitGeneration({
    required AiDjOrigin origin,
    required int count,
  }) async {
    final makeActive = origin == AiDjOrigin.refresh;
    final appendToQueue = origin == AiDjOrigin.manualFeed;
    if (!_hasConfig || _isBusy) return null;
    if (origin == AiDjOrigin.manualFeed &&
        _radio.status != AiDjStatus.playing &&
        _radio.status != AiDjStatus.error) {
      return null;
    }
    final request = _buildGenerationRequest(count: count, commitLikes: true);
    _lastError = null;
    return _generation.run<AiDjBatch>(
      intent: AiGenerationIntent(
        origin: origin,
        request: request,
        lane: AiGenerationLane.explicit,
      ),
      invoke: _invokeGeneration,
      commit: (batch) async {
        final stamped = _stampBatch(batch, origin, request.preferences);
        if (appendToQueue) await _radio.appendGenerated(stamped.items);
        await _history.archive(stamped, makeActive: makeActive);
        if (makeActive) _feedback.clearUndo();
        _lastSentPrompt = stamped.prompt;
        _lastRawResponse = stamped.rawResponse;
        await _feedback.consumeSeeds();
        if (origin != AiDjOrigin.autoFeed) _radio.resetAutoFeed();
        return stamped;
      },
      onFailure: _onGenerationFailure,
    );
  }

  /// 静默补歌：不设置进度 / busy / 状态，不切换 active。
  Future<void> _autoFeed() async {
    if (!_hasConfig || !_enabled || !_preferences.autoFeed) return;
    if (_radio.autoFeedHalted) return;
    if (_isBusy || _generation.autoFeedInFlight) return;
    final before = _playbackProvider.snapshot;
    final request = _buildGenerationRequest(
      count: _preferences.batchSize,
      commitLikes: true,
    );
    await _generation.run<AiDjBatch>(
      intent: AiGenerationIntent(
        origin: AiDjOrigin.autoFeed,
        request: request,
        lane: AiGenerationLane.silent,
      ),
      invoke: _invokeGeneration,
      commit: (batch) async {
        final stamped = _stampBatch(
          batch,
          AiDjOrigin.autoFeed,
          request.preferences,
        );
        // 静默补歌去重：只追加队列里还没有的曲目，避免生成结果与现有
        // 队列重叠时把同一首重复塞进队尾。
        final missing = await _radio.appendGenerated(stamped.items);
        // 入队已经发生：即使此时显式操作取消了静默任务，也要补齐历史 /
        // 计数 / 种子，否则队列里会出现未登记的曲目。
        await _history.archive(stamped, makeActive: false);
        _radio.clearAutoFeedFailure();
        await _feedback.consumeSeeds();
        // 队列已经播完：从新追加的第一首静默续播（不提示、不改 active）。
        final after = _playbackProvider.snapshot;
        final oldLastIndex = before.queue.length - 1;
        if (missing.isNotEmpty &&
            after.current != null &&
            !after.isPlaying &&
            after.currentIndex >= oldLastIndex) {
          await _playbackProvider.playLocalQueueItemById(
            missing.first.track.id.uri,
          );
        }
        _notify();
        return stamped;
      },
      onFailure: _onGenerationFailure,
    );
  }

  void _maybeAutoFeed(PlaybackSnapshot snapshot) {
    final canAutoFeed =
        _enabled && _preferences.autoFeed && !_radio.autoFeedHalted;
    final busy = _isBusy || _generation.autoFeedInFlight;
    if (_radio.ensureFeed(snapshot, canAutoFeed: canAutoFeed, busy: busy)) {
      unawaited(_autoFeed());
    }
  }

  /// 生成失败统一出口：按意图的失败策略分流，取消已在执行器内过滤。
  void _onGenerationFailure(AiGenerationIntent intent, SourceFailure failure) {
    if (intent.failurePolicy == AiGenerationFailurePolicy.autoFeed) {
      final failures = _radio.recordAutoFeedFailure(failure);
      _logger.warning('AI 推歌：静默补歌失败（第 $failures 次）${failure.message}');
      _notify();
      return;
    }
    _lastError = failure;
    final String label;
    if (intent.lane == AiGenerationLane.replace) {
      label = '换一首';
    } else if (intent.initialProgress?.phase == AiDjPhase.resolving) {
      label = '重新找未解析';
    } else {
      label = '${intent.origin.storageValue} 生成';
    }
    _logger.warning('AI 推歌：$label失败 ${failure.message}');
  }

  /// 四条生成路径共用的请求组装点（唯一拼 preferences / 反馈 / 排除项的地方）。
  AiGenerationRequest _buildGenerationRequest({
    required int count,
    required bool commitLikes,
  }) {
    final pendingLikes = _radio.pendingLikeLabels();
    final feedback = _feedback.mergedForPrompt(
      commit: commitLikes,
      pendingLikes: pendingLikes,
    );
    // 实际发送才提交喜欢回流；预览只模拟合并顺序。
    if (commitLikes && pendingLikes.isNotEmpty) {
      _radio.markLikesReported(pendingLikes);
    }
    final excludes = _recentRecommendationExcludes();
    return AiGenerationRequest(
      preferences: _snapshotPreferences(),
      feedback: feedback,
      exclusions: AiGenerationExclusions(
        labels: excludes.labels,
        keys: excludes.keys,
      ),
      count: count,
    );
  }

  /// 生成器调用的唯一适配点：统一请求 → 服务接口。
  Future<AiDjBatch> _invokeGeneration(
    AiGenerationCancelToken token,
    AiGenerationRequest request,
    void Function(AiDjProgress progress)? onProgress,
  ) => _recommendationService.generate(
    config: _config!,
    count: request.count,
    preferences: request.preferences,
    skippedLabels: request.feedback.skipped,
    likedLabels: request.feedback.liked,
    excludeLabels: request.exclusions.labels,
    excludeKeys: request.exclusions.keys,
    cancelToken: token,
    onProgress: onProgress,
    onRawResponse: (raw) => _lastRawResponse = raw,
  );

  AiPreferences _snapshotPreferences() =>
      _preferences.copyWith(seeds: _feedback.seeds);

  /// 上一批 + 未解析 + 会话队列的排除快照。
  ///
  /// 预览与实际请求共用同一顺序；标签进提示词让模型主动避开，规范化键同时
  /// 进本地去重兜底，模型忽略排除清单时也不会把同一首再塞进下一批。
  ({List<String> labels, List<String> keys}) _recentRecommendationExcludes() {
    const limit = 50;
    final labels = <String>[];
    final keys = <String>[];
    final seenLabels = <String>{};
    final seenKeys = <String>{};

    void add(String label, String key) {
      final cleanLabel = label.trim();
      if (cleanLabel.isNotEmpty && seenLabels.add(cleanLabel)) {
        labels.add(cleanLabel);
      }
      final cleanKey = key.trim();
      if (cleanKey.isNotEmpty && cleanKey != '|' && seenKeys.add(cleanKey)) {
        keys.add(cleanKey);
      }
    }

    final active = _history.active;
    if (active != null) {
      for (final item in active.items) {
        add(
          item.source.label,
          aiTrackKey(item.source.title, item.source.artist),
        );
      }
      for (final item in active.unresolved) {
        add(item.label, aiTrackKey(item.title, item.artist));
      }
    }
    for (final entry in _radio.sessionTracks) {
      add(entry.label, entry.promptKey);
    }
    return (
      labels: labels.take(limit).toList(),
      keys: keys.take(limit).toList(),
    );
  }

  AiDjBatch _stampBatch(
    AiDjBatch batch,
    AiDjOrigin origin,
    AiPreferences preferences,
  ) {
    final id = batch.id.trim().isEmpty
        ? DateTime.now().microsecondsSinceEpoch.toString()
        : batch.id;
    return batch.copyWith(id: id, origin: origin, preferences: preferences);
  }

  StoredAiBatch _toStored(AiDjBatch batch) => StoredAiBatch(
    id: batch.id,
    items: [
      for (final item in batch.items)
        StoredAiBatchItem(
          sourceKey: item.track.id.sourceKey,
          songId: item.track.id.id,
          title: item.track.title,
          artist: item.track.artistLabel,
          album: item.track.album ?? '',
          reason: item.source.reason,
          sourceName: item.resolvedSourceName,
          coverUrl: item.track.artwork?.uri.toString(),
          durationMs: item.track.duration?.inMilliseconds,
          raw: item.track.payload,
        ),
    ],
    unresolved: batch.unresolved,
    generatedAt: batch.generatedAt,
    origin: batch.origin,
    preferences: batch.preferences,
  );

  AiDjBatch _restoreBatch(StoredAiBatch stored) => AiDjBatch(
    id: stored.id,
    items: [
      for (final item in stored.items)
        ResolvedRecommendation(
          source: AiRecommendation(
            title: item.title,
            artist: item.artist,
            reason: item.reason,
          ),
          track: _trackFromStored(item),
          sourceName: item.sourceName,
        ),
    ],
    unresolved: stored.unresolved,
    generatedAt: stored.generatedAt,
    origin: stored.origin,
    preferences: stored.preferences,
  );

  /// 库内形状 → 可播放领域 Track（raw 原样 + 规范 id 补齐）。
  Track _trackFromStored(StoredAiBatchItem item) {
    final source = _libraryProvider.sourceTrackFromRaw(
      sourceKey: item.sourceKey,
      title: item.title,
      artist: item.artist,
      album: item.album,
      coverUrl: item.coverUrl,
      durationMs: item.durationMs,
      raw: item.raw,
    );
    return trackFromSourceTrack(source);
  }

  void _bumpPreferencesRevision() => _preferencesRevision++;

  /// 托盘隐藏 / 系统低内存：释放历史详情缓存与最近一次生成原文。
  ///
  /// 配置 / 偏好 / 反馈记忆 / active 推荐 / 电台会话仍然保留（托盘内播放
  /// 与自动补歌继续工作）；非 active 的历史批次下次浏览时按需重读。
  void releaseMemory() {
    if (_disposed) return;
    _history.releaseIdleCaches();
    _lastSentPrompt = null;
    _lastRawResponse = null;
    _notify();
  }

  SourceFailure _failureOf(Object error) =>
      error is SourceFailure ? error : SourceFailure.from(error);

  bool _disposed = false;

  /// 只把生成状态的离散变化（忙碌位 / 行内替换）转成聚合通知。
  ///
  /// 进度分片由 `generationState` 自己通知窄订阅者；如果这里每个分片都
  /// 发聚合通知，页面与轮播会整块重建。
  void _onGenerationStateChanged() {
    final state = _generation.stateValue;
    if (state.busy == _lastGenerationBusy &&
        state.replacingUri == _lastReplacingUri) {
      return;
    }
    _lastGenerationBusy = state.busy;
    _lastReplacingUri = state.replacingUri;
    _notify();
  }

  /// 发一次聚合通知；dispose 后不再发（未 await 的预取/补歌可能晚于 dispose）。
  void _notify() {
    if (_disposed) return;
    _changes.notify();
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final playback = _attachedPlayback;
    _attachedPlayback = null;
    if (playback != null) {
      playback.changes.removeListener(onPlaybackChanged);
      playback.position.removeListener(onPositionChanged);
    }
    _generation.state.removeListener(_onGenerationStateChanged);
    _generation.dispose();
  }
}

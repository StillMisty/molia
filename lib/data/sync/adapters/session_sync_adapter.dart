import '../../../domain/models/device_sync.dart';
import '../../../domain/ports/playback_session_sync.dart';
import '../../playback_session_codec.dart';
import '../sync_adapter.dart';
import '../sync_book.dart';
import '../sync_journal.dart';
import '../sync_stamp.dart';

/// 队列未变、只有游标变化时的增量记录类别。
const String _sessionCursorKind = 'sessionCursor';

/// 游标增量记录的格式版本（字段增删时递增，旧版本接收方跳过即可）。
const int _sessionCursorVersion = 1;

/// 上次播放会话适配器：把「上次播放的队列 + 下标 + 进度 + 模式」带到其它设备
/// （换设备接着听的轻量版，非实时控制）。
///
/// - 记录键固定 [SyncRecordKeys.sessionKey]；`savedAt`（会话写入时间）是内容
///   时间，版本戳在内容变化时向发号器现取；正在播放的设备持续刷新从而抢占；
/// - **本地清空不回传删除**：会话是「最近活动」的指针，停止播放只影响本机；
///   远端更新的会话（版本更大）到达时仍会重新填充；
/// - 应用后经 [onChanged] 让播放器重载恢复态（仅在没有真实播放时生效）。
/// - **游标增量**：队列内容未变时只追加「下标 / 进度 / 模式 / 上下文」，
///   不重复写含每首 raw payload 的整份 JSON（大队列下 MB 级）；
///   本地整份记录仍由首次同步、队列变化与全量快照负责。
/// - **未启用同步时不落到日志**：写入回调在传输或会话类别关闭时直接返回，
///   只把整份底稿标记作废，下次启用后的下一轮走整份收集。
class SessionSyncAdapter implements SyncAdapter {
  SessionSyncAdapter({
    required this._port,
    required this._state,
    this._journal,
    this._onChanged,
    bool Function()? enabled,
  }) : _enabled = enabled ?? (() => true);

  /// 会话读写端口（生产 = `PlaybackSessionCoordinator`，保证远端写入与本地
  /// 保存共用同一个 store 写队列；测试也可直接注入 store）。
  final PlaybackSessionSyncPort _port;
  final SyncStampLedger _state;

  SyncStampTable get _session => _state.table(SyncStampTableKind.session);

  /// 增量日志（可选）：`savedAt` 变化（会话内容变化）时追加；首次登记
  /// 不算变更（初始视图由全量快照覆盖）。
  final SyncJournalAppender? _journal;

  /// 同步传输与会话类别是否启用（生产由同步状态提供）；关闭时本地保存
  /// 不做整份读取 / 哈希 / 编码。
  final bool Function() _enabled;
  final Future<void> Function()? _onChanged;

  /// 写入点即时追加的合并窗口（见 [noteLocalSave]）。
  static const int immediateWindowMs = 60 * 1000;
  int _lastImmediateAppendAt = 0;

  /// 进程内最近一次「整份队列」对应的哈希。
  ///
  /// 只有它等于当前队列哈希时才能发游标增量：否则对端没有可对应的 tracks
  /// 底稿，游标记录（不含 tracks）无法落地。进程重启后为 null，第一次
  /// 收集 / 保存必须重新发整份。
  String? _lastFullQueueHash;

  @override
  Set<SyncCategory> get categories => const {SyncCategory.session};

  @override
  bool get ready => true;

  @override
  Future<Map<SyncCategory, List<SyncRecord>>> collect({
    bool fresh = false,
  }) async {
    final loaded = await _port.loadRaw();
    // 本地下载曲目不同步：文件是设备本机的持久副本，其它设备无法播放。
    final raw = loaded == null
        ? null
        : withoutLocalPlaybackSessionTracks(loaded);
    if (loaded != null && raw == null) {
      // 会话里全是本地曲目：没有可同步内容，也不回传删除。
      _lastFullQueueHash = null;
      return const {};
    }
    final stamp = _session.active;
    if (raw == null) {
      // 本地会话被清空（停止播放）：不回传删除；保持登记不变，
      // 远端版本更大的会话仍可在后续轮次重新填充。
      _lastFullQueueHash = null;
      if (stamp == null) {
        _session.setActive(const SyncStamp());
      }
      return const {};
    }

    final savedAt = (raw[kPlaybackSessionSavedAtKey] as num?)?.toInt() ?? 0;
    // 没有 savedAt 的会话不是本版写入的（旧数据 / 直改）：不上行、不登记，
    // 等下一次真实保存带来 savedAt 后再参与同步。
    if (savedAt <= 0) return const {};
    final hash = '$savedAt';
    final changed = stamp == null || stamp.hash != hash;
    final queueHash = await playbackSessionQueueHashInIsolate(raw);
    // 什么时候必须外发整份队列（而不是游标增量）：
    // - fresh：anti-entropy / 全量快照 / 备份 / 新对端引导，只有游标没有
    //   tracks 等于什么都没给；
    // - 没有增量日志：快照是唯一通道，游标对快照接收方无用；
    // - 进程内还没发过这份队列，或队列内容变了：对端没有可对应的底稿；
    // - 本次没有版本变化：同版本游标会被对端按幂等跳过，空闲轮快照也需要
    //   整份记录，直接复用现有整份（不产生额外写）。
    final full =
        fresh ||
        _journal == null ||
        !changed ||
        _lastFullQueueHash != queueHash;
    final data = full ? raw : _cursorData(raw, queueHash);
    final SyncStamp effective;
    if (changed) {
      final version = _state.stampIssuer.next();
      effective = SyncStamp(hash: hash, version: version);
      // 首次登记不是变更（初始视图由全量快照覆盖）；真实变化追加日志。
      // fresh 的整份记录已经随全量快照（备份 / anti-entropy / bootstrap）
      // 外发，再写一行 MB 级的整份日志纯属放大：只更新登记与整份底稿。
      // 登记必须在追加成功后才写：追加失败时保留旧登记，下一轮重新检测。
      final journal = _journal;
      if (!fresh && journal != null && stamp != null) {
        await _appendJournalRecord(
          journal,
          SyncRecord(
            key: SyncRecordKeys.sessionKey,
            version: effective.version,
            data: data,
          ),
          full: full,
        );
      }
      // 追加成功（或首次登记无需追加）后才记住整份底稿；失败时保持旧值，
      // 下一轮仍会退回整份而不是发一个对端无法适用的游标。
      if (full) _lastFullQueueHash = queueHash;
      _session.setActive(effective);
    } else {
      effective = stamp;
      if (full) _lastFullQueueHash = queueHash;
    }
    return {
      SyncCategory.session: [
        SyncRecord(
          key: SyncRecordKeys.sessionKey,
          version: effective.version,
          data: data,
        ),
      ],
    };
  }

  /// 本机保存会话（组合根在会话存储的保存回调上接线）：**立即**登记并追加
  /// 日志，写入后进程被杀也不丢这次变更。
  ///
  /// 合并窗口内的高频进度保存只登记一次：会话载荷是整份队列（体积远大于其它
  /// 类别），每次保存都追加会把日志硬上限撑爆；窗口外的变更由下一轮统一登记
  /// （哈希检测），两者互为兜底。同队列的保存只追加游标增量，不重写整份队列。
  Future<void> noteLocalSave() async {
    if (!_enabled()) {
      // 关闭期间不读整份会话；下次启用后的收集必须重新发整份底稿。
      _lastFullQueueHash = null;
      return;
    }
    final now = _state.nowMs();
    if (_lastImmediateAppendAt > 0 &&
        now - _lastImmediateAppendAt < immediateWindowMs) {
      return;
    }
    final port = _port;
    final snapshot = port is PlaybackSessionSaveSnapshotSource
        ? (port as PlaybackSessionSaveSnapshotSource).lastSaveSnapshot
        : null;
    if (snapshot != null) {
      await _noteLocalSnapshot(snapshot, now: now);
      return;
    }
    final loaded = await _port.loadRaw();
    final raw = loaded == null
        ? null
        : withoutLocalPlaybackSessionTracks(loaded);
    if (loaded != null && raw == null) {
      _lastFullQueueHash = null;
      return;
    }
    final stamp = _session.active;
    if (raw == null) {
      _lastFullQueueHash = null;
      if (stamp == null) _session.setActive(const SyncStamp());
      return;
    }
    await _noteLoadedRaw(raw, now: now);
  }

  /// 复用会话存储刚保存的轻量摘要：同队列 cursor 保存不再读取 / 解码整份
  /// payload，也不再重算队列哈希；只有首次或队列变化才读取整份。
  Future<void> _noteLocalSnapshot(
    PlaybackSessionSaveSnapshot snapshot, {
    required int now,
  }) async {
    if (!snapshot.hasSyncableTracks) {
      _lastFullQueueHash = null;
      return;
    }
    if (snapshot.savedAt <= 0) return;
    final hash = '${snapshot.savedAt}';
    var stamp = _session.active;
    if (stamp != null && stamp.hash == hash) return;
    final full = _lastFullQueueHash != snapshot.queueHash;
    Map<String, dynamic> data;
    if (full) {
      final loaded = await _port.loadRaw();
      final raw = loaded == null
          ? null
          : withoutLocalPlaybackSessionTracks(loaded);
      if (raw == null) {
        _lastFullQueueHash = null;
        return;
      }
      final loadedSavedAt =
          (raw[kPlaybackSessionSavedAtKey] as num?)?.toInt() ?? 0;
      if (loadedSavedAt != snapshot.savedAt) {
        await _noteLoadedRaw(raw, now: now);
        return;
      }
      stamp = _session.active;
      if (stamp != null && stamp.hash == hash) return;
      data = raw;
    } else {
      data = _cursorDataFromSnapshot(snapshot);
    }
    final version = _state.stampIssuer.next();
    final journal = _journal;
    if (journal != null && stamp != null) {
      // 先追加、后登记：追加失败时不写登记也不推进合并窗口，下次保存重试。
      await _appendJournalRecord(
        journal,
        SyncRecord(
          key: SyncRecordKeys.sessionKey,
          version: version,
          data: data,
        ),
        full: full,
      );
    }
    if (full) _lastFullQueueHash = snapshot.queueHash;
    _session.setActive(SyncStamp(hash: hash, version: version));
    _lastImmediateAppendAt = now;
  }

  Future<void> _noteLoadedRaw(
    Map<String, dynamic> raw, {
    required int now,
  }) async {
    final stamp = _session.active;
    final savedAt = (raw[kPlaybackSessionSavedAtKey] as num?)?.toInt() ?? 0;
    // 旧会话 / 缺 savedAt：无法排序也不该外发，等真实保存再来。
    if (savedAt <= 0) return;
    final hash = '$savedAt';
    if (stamp != null && stamp.hash == hash) return;
    final queueHash = await playbackSessionQueueHashInIsolate(raw);
    // 没有整份底稿时第一次保存必须发整份；窗口只影响「是否立刻追加」，
    // 不影响整份 / 游标的判定。
    final full = _lastFullQueueHash != queueHash;
    final data = full ? raw : _cursorData(raw, queueHash);
    final version = _state.stampIssuer.next();
    final journal = _journal;
    if (journal != null && stamp != null) {
      // 先追加、后登记：追加失败时不写登记也不推进合并窗口，下次保存重试。
      await _appendJournalRecord(
        journal,
        SyncRecord(
          key: SyncRecordKeys.sessionKey,
          version: version,
          data: data,
        ),
        full: full,
      );
    }
    if (full) _lastFullQueueHash = queueHash;
    _session.setActive(SyncStamp(hash: hash, version: version));
    _lastImmediateAppendAt = now;
  }

  Future<void> _appendJournalRecord(
    SyncJournalAppender journal,
    SyncRecord record, {
    required bool full,
  }) async {
    if (full && journal is SyncJournalEncodedAppender) {
      // 整份会话 MB 级：编码放到后台 isolate，日志事务只写字符串。
      final encoded = record.data == null
          ? null
          : await encodePlaybackSessionDataJsonInIsolate(record.data);
      await (journal as SyncJournalEncodedAppender).appendAllEncoded([
        (category: SyncCategory.session, record: record, dataJson: encoded),
      ]);
      return;
    }
    await journal.appendAll([(category: SyncCategory.session, record: record)]);
  }

  @override
  Future<SyncApplyOutcome> apply(
    Map<SyncCategory, List<SyncRecord>> records,
  ) async {
    final list = records[SyncCategory.session] ?? const <SyncRecord>[];
    // 日志窗口可能同时含同一会话的整份记录与游标增量：取版本最大的那条，
    // 不能按到达顺序取第一条，否则旧的整份会把更新的游标盖回去。
    SyncRecord? record;
    for (final item in list) {
      if (item.key != SyncRecordKeys.sessionKey) continue;
      if (record == null || item.version.isNewerThan(record.version)) {
        record = item;
      }
    }
    if (record == null) return SyncApplyOutcome.none;

    final data = record.data;
    final savedAt = (data?[kPlaybackSessionSavedAtKey] as num?)?.toInt() ?? 0;
    final stamp = _session.active;
    if (stamp != null) {
      if (stamp.version.isNewerThan(record.version)) {
        return const SyncApplyOutcome(applied: 0, skipped: 1);
      }
      // 同版本（只会来自全量快照的强制交付）：比较**当前会话**与登记——
      // 一致则幂等跳过；不一致（本地会话被直改）用权威视图修回去。
      if (stamp.version == record.version) {
        final current = await _port.loadRaw();
        final currentSavedAt =
            (current?[kPlaybackSessionSavedAtKey] as num?)?.toInt() ?? 0;
        if (stamp.hash == '$currentSavedAt') {
          return const SyncApplyOutcome(applied: 0, skipped: 1);
        }
      }
    }

    if (record.deleted) {
      await _port.clearRemote();
      _session.setActive(SyncStamp(version: record.version));
      // 会话已清空：下一次本地保存必须重新发整份队列。
      _lastFullQueueHash = null;
    } else if (data != null && data['kind'] == _sessionCursorKind) {
      // 未识别的游标格式不能按当前字段强行合并；让 anti-entropy 的全量快照
      // 补，避免把未来版本的字段解释成错误的 index / position。
      if (data['v'] != _sessionCursorVersion) {
        return const SyncApplyOutcome(applied: 0, skipped: 1);
      }
      final queueHash = data['queueHash'];
      if (queueHash is! String || queueHash.isEmpty || savedAt <= 0) {
        return const SyncApplyOutcome(applied: 0, skipped: 1);
      }
      // 游标合并会保留本地 tracks：先等协调者冲刷展示元数据防抖与在途写入，
      // 再读底稿，避免用旧 tracks 把刚补到的封面 / 标题盖回去。
      final port = _port;
      if (port case final PlaybackSessionFlushSource flush) {
        await flush.flushPendingWrites();
      }
      final current = await _port.loadRaw();
      if (current == null) {
        return const SyncApplyOutcome(applied: 0, skipped: 1);
      }
      final filtered = withoutLocalPlaybackSessionTracks(current);
      // 本地只剩本地曲目就没有可合并的队列；队列内容与发送方不一致说明
      // 中间漏了整份记录：跳过，等 anti-entropy / 快照补。
      if (filtered == null ||
          await playbackSessionQueueHashInIsolate(filtered) != queueHash) {
        return const SyncApplyOutcome(applied: 0, skipped: 1);
      }
      await _port.applyRemote(_mergeCursor(current, data));
      // 游标适用的前提就是双方队列一致：本地也具备了这个整份底稿。
      _lastFullQueueHash = queueHash;
      _session.setActive(SyncStamp(hash: '$savedAt', version: record.version));
    } else {
      if (data == null || data.isEmpty || savedAt <= 0) {
        // 没有 savedAt 的远端会话无法排序（旧数据 / 损坏载荷）：跳过。
        return const SyncApplyOutcome(applied: 0, skipped: 1);
      }
      final payload = data.map((k, v) => MapEntry(k.toString(), v));
      await _port.applyRemote(payload);
      final filtered = withoutLocalPlaybackSessionTracks(payload);
      _lastFullQueueHash = await playbackSessionQueueHashOfTracksInIsolate(
        filtered?['tracks'],
      );
      _session.setActive(SyncStamp(hash: '$savedAt', version: record.version));
    }
    final changed = _onChanged;
    if (changed != null) await changed();
    return const SyncApplyOutcome(applied: 1);
  }

  /// 游标增量载荷：不含 tracks，只带对端合并所需的队列指纹与游标字段。
  static Map<String, Object?> _cursorData(
    Map<String, dynamic> raw,
    String queueHash,
  ) => {
    'kind': _sessionCursorKind,
    'v': _sessionCursorVersion,
    'queueHash': queueHash,
    kPlaybackSessionSavedAtKey:
        (raw[kPlaybackSessionSavedAtKey] as num?)?.toInt() ?? 0,
    'index': (raw['index'] as num?)?.toInt() ?? 0,
    'positionMs': (raw['positionMs'] as num?)?.toInt() ?? 0,
    'mode': raw['mode'],
    'context': raw['context'],
  };

  static Map<String, Object?> _cursorDataFromSnapshot(
    PlaybackSessionSaveSnapshot snapshot,
  ) => {
    'kind': _sessionCursorKind,
    'v': _sessionCursorVersion,
    'queueHash': snapshot.queueHash,
    kPlaybackSessionSavedAtKey: snapshot.savedAt,
    'index': snapshot.index,
    'positionMs': snapshot.positionMs,
    'mode': snapshot.mode,
    'context': snapshot.context,
  };

  /// 把游标增量合并进本地原始会话：tracks（含本地曲目）保持不动。
  static Map<String, dynamic> _mergeCursor(
    Map<String, dynamic> local,
    Map<String, Object?> cursor,
  ) {
    final merged = Map<String, dynamic>.from(local);
    merged[kPlaybackSessionSavedAtKey] =
        (cursor[kPlaybackSessionSavedAtKey] as num?)?.toInt() ?? 0;
    final positionMs = (cursor['positionMs'] as num?)?.toInt() ?? 0;
    merged['positionMs'] = positionMs < 0 ? 0 : positionMs;
    if (cursor['mode'] is String) merged['mode'] = cursor['mode'];
    if (cursor.containsKey('context')) merged['context'] = cursor['context'];
    final tracks = merged['tracks'];
    if (tracks is List && tracks.isNotEmpty) {
      final requested = (cursor['index'] as num?)?.toInt() ?? 0;
      merged['index'] = _localIndexForFiltered(tracks, requested);
    } else {
      merged['index'] = 0;
    }
    return merged;
  }

  /// 游标里的下标是**过滤本地曲目后**的位置；本机还留着本地下载曲目时，
  /// 要映射回原始列表，否则会指向另一首歌。越界按过滤后队列末尾兜底。
  static int _localIndexForFiltered(List<Object?> tracks, int filteredIndex) {
    final positions = <int>[
      for (var i = 0; i < tracks.length; i++)
        if (!isLocalPlaybackSessionTrack(tracks[i])) i,
    ];
    if (positions.isEmpty) return 0;
    final index = filteredIndex < 0
        ? 0
        : (filteredIndex >= positions.length
              ? positions.length - 1
              : filteredIndex);
    return positions[index];
  }
}

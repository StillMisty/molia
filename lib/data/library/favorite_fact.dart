/// 收藏事实的唯一持有者：键集合、顺序行、计数与版本。
///
/// 为什么单独一层：收藏不是「一个列表的一行」，而是跨播放页心形、收藏页、
/// 浏览索引、同步失效判定的同一个事实。键集合、顺序行、计数与版本在这里
/// 一起维护，写入只有一条路径，读取阶段的缓冲与重放不向消费方外泄。
///
/// 模块不订阅仓库变更：资料库 provider（`LibraryProvider`）负责把 `changes`
/// 路由进来，这样「读投影 + 写补丁」仍然只发生在收藏事实上，而资料库其它
/// 视图的失效范围不会被收藏的读状态机绑架。
library;

import 'package:flutter/foundation.dart';

import '../../domain/models/library.dart';
import '../../domain/ports/library_store.dart';
import '../../utils/snapshot_source.dart';

/// 读取期间到达的单曲切换：只保留每个 key 的最终状态。
///
/// 行要跟着一起重放：旧列表快照落地后会删掉新增行，只补键会让收藏列表
/// 少一首（键已收藏、列表里却没有）。同一 key 后到的取消会丢弃行。
typedef _PendingFavorite = ({bool favorite, PlaylistTrack? track});

/// 收藏事实的不可变快照（键 / 行 / 计数 / 版本同源）。
///
/// `keys` 与 `rows` 都是只读视图：`LibraryProvider` 用 [keys] 组装资料库
/// 快照，用 [rows] 做收藏列表投影；版本戳让按版本号失效的读取方（行快照、
/// 资料库缓存）拿到同一轮事实。
@immutable
class FavoriteFactState {
  const FavoriteFactState({
    required this.keys,
    required this.rows,
    required this.count,
    required this.revision,
    required this.rowsVersion,
  });

  /// 收藏键（`sourceKey:songId`）。
  final Set<String> keys;

  /// 收藏列表行；null = 尚未完整读取。
  final List<PlaylistTrack>? rows;

  /// 收藏列表展示计数。
  final int count;

  /// 收藏事实版本（键集合真正变化或整表校准开始时递增）。
  final int revision;

  /// 行快照版本；行读取开始时捕获，[FavoriteFact.adoptRows] 落地时带回。
  final int rowsVersion;

  /// 是否已收藏（键口径为 `sourceKey:songId`）。
  bool contains(String sourceKey, String songId) =>
      keys.contains(FavoriteFact._keyOf(sourceKey, songId));
}

/// 收藏事实。
///
/// 形态是「不可变快照 + 通知信号」（ADR-0041「启动期状态对象」）：[state]
/// 给 `LibraryProvider` / UI 投影读，[changes] 替代 `ChangeNotifier` 的订阅面。
class FavoriteFact implements SnapshotSource<FavoriteFactState> {
  factory FavoriteFact({
    required LibraryStore repository,

    /// 读取超时上限（生产默认 10s；测试可注入更短的值）。
    ///
    /// 数据库连接被长时间占住时，收藏页会把「收藏列表曲目在途」当成
    /// loading；超时把挂住收敛成可重试的失败，晚到的结果不采用。
    Duration readTimeout = const Duration(seconds: 10),
  }) => FavoriteFact._(repository, readTimeout);

  FavoriteFact._(this._repository, this._readTimeout);

  final LibraryStore _repository;
  final Duration _readTimeout;

  final Set<String> _keys = <String>{};
  Set<String>? _keysSnapshot;
  List<PlaylistTrack>? _rows;
  int _count = 0;
  int _revision = 0;

  /// 默认收藏列表 id（列表清单读取后绑定）。
  int? _playlistId;

  /// 是否至少成功读到过一次整表收藏键。
  bool _keysLoaded = false;

  /// 当前 [_keys] 是否来自一次完整的仓库快照（计数校准用）。
  bool _keysAuthoritative = false;

  /// 读取代际：收藏键后发起的读取优先，旧快照不能回滚新写入。
  int _keysGeneration = 0;

  /// 行快照版本：任何可能改变收藏行的操作（切换 / 释放 / 校准 / 接受
  /// 一次行读取）都会递增。
  ///
  /// 行读取开始前取一次 [rowsVersion]，落地时带回 [adoptRows]；版本不一致
  /// 说明期间发生过写入或释放，旧快照必须丢弃——否则会把刚收藏的行删掉
  ///（键 / 计数已更新，列表里却没有）。
  int _rowsVersion = 0;

  /// 收藏键在途读取数；归零时才重放读取期间的切换。
  int _keysInFlight = 0;

  final Map<String, _PendingFavorite> _pending = <String, _PendingFavorite>{};

  final SnapshotSignal _changes = SnapshotSignal();

  bool _disposed = false;

  @override
  Listenable get changes => _changes;

  /// 当前事实的不可变快照；`keys` / `rows` 是只读视图。
  @override
  FavoriteFactState get state => FavoriteFactState(
    keys: keys,
    rows: _rows == null ? null : List<PlaylistTrack>.unmodifiable(_rows!),
    count: _count,
    revision: _revision,
    rowsVersion: _rowsVersion,
  );

  /// 收藏事实版本（键集合真正变化或整表校准开始时递增）。
  int get revision => _revision;

  /// 收藏列表展示计数。
  int get count => _count;

  /// 收藏列表行；null = 尚未完整读取。
  List<PlaylistTrack>? get rows => _rows;

  /// 行快照版本；行读取开始时捕获，[adoptRows] 落地时带回。
  int get rowsVersion => _rowsVersion;

  /// 是否已收藏（键口径为 `sourceKey:songId`）。
  bool contains(String sourceKey, String songId) =>
      _keys.contains(_keyOf(sourceKey, songId));

  /// 绑定默认收藏列表 id，并用列表清单的 DB 计数校准展示计数。
  ///
  /// 行读取需要 id；id 变化说明旧行已不属于当前收藏列表，直接丢弃并让
  /// 在途行读取作废。计数只在没有更可信依据时采用 [databaseCount]（整表键 >
  /// 已加载行 > 清单计数）。
  ///
  /// 由 provider 驱动，方法本身不通知；调用方（列表清单读取）负责在同一轮
  /// 投影后统一通知。
  void bindPlaylist(int? playlistId, {required int databaseCount}) {
    if (_playlistId != playlistId) {
      _playlistId = playlistId;
      _rows = null;
      _rowsVersion++;
    }
    _count = _resolveCount(baseline: databaseCount);
  }

  /// 首屏 / 导入后 / 失败重试：读取整表收藏键（可等待）。
  ///
  /// 与静默校准共用同一套读取代际与在途切换重放：读取期间用户点了收藏，
  /// 旧快照落地后不会被覆盖（否则数据库已收藏，播放页心形仍是空心）。
  Future<void> ensureLoaded({bool force = false}) async {
    if (_disposed || (_keysLoaded && !force)) return;
    _revision++;
    final generation = ++_keysGeneration;
    _keysInFlight++;
    try {
      final fresh = await _repository.favoriteKeys().timeout(_readTimeout);
      if (!_acceptKeySnapshot(generation)) return;
      _replaceKeys(fresh);
      _recount();
    } catch (e) {
      debugPrint('[FavoriteFact] 读取收藏键失败: $e');
    } finally {
      _finishRead();
    }
  }

  /// 批量 / 同步 / 导入后的静默校准。
  ///
  /// [readRows] 只应在「收藏列表行本来已加载」时为 true：保持旧行可见的
  /// 同时校准，不为一次同步把整表收藏曲目读进内存。本轮开始会丢弃旧的
  /// 待重放切换——数据库已经包含那些写入，读取快照才是新基线。
  Future<void> reload({bool readRows = false, bool notify = true}) async {
    if (_disposed) return;
    _revision++;
    final keysGeneration = ++_keysGeneration;
    final rowsVersion = ++_rowsVersion;
    final rowsWereLoaded = _rows != null;
    _pending.clear();
    _keysInFlight++;

    try {
      try {
        final fresh = await _repository.favoriteKeys().timeout(_readTimeout);
        if (_acceptKeySnapshot(keysGeneration)) {
          _replaceKeys(fresh);
          _recount();
        }
      } catch (e) {
        debugPrint('[FavoriteFact] 校准收藏键失败: $e');
      }

      final playlistId = _playlistId;
      if (readRows && rowsWereLoaded && playlistId != null) {
        try {
          final fresh = await _repository
              .listPlaylistTracks(playlistId)
              .timeout(_readTimeout);
          if (_acceptRowsSnapshot(rowsVersion)) {
            _rows = List<PlaylistTrack>.of(fresh);
            _rowsVersion++;
            _recount();
          }
        } catch (e) {
          debugPrint('[FavoriteFact] 校准收藏列表失败: $e');
        }
      }
    } finally {
      _finishRead(notify: notify);
    }
  }

  /// 用一次收藏列表曲目读取的结果替换行（完整快照）。
  ///
  /// [version] 是读取开始前捕获的 [rowsVersion]。版本不一致说明期间发生过
  /// 切换 / 释放 / 校准：这份快照可能删掉刚写入的行，必须丢弃。
  ///
  /// 由 provider 的行读取路径驱动，方法本身不通知；调用方在整轮读取结束后
  /// 统一通知一次。
  void adoptRows(List<PlaylistTrack> rows, {required int version}) {
    if (_disposed || version != _rowsVersion) return;
    _rows = List<PlaylistTrack>.of(rows);
    _rowsVersion++;
    _recount();
  }

  /// 释放收藏行（托盘隐藏 / 低内存 / 整表失效）。
  ///
  /// 键与计数保留：恢复后心形与收藏入口立即有依据；行在页面重新 ensure 时
  /// 再读。版本自增让释放前的在途行读取落地后作废（即使当前还没有行）。
  ///
  /// 由 provider 驱动，方法本身不通知；调用方释放缓存后统一通知。
  void releaseRows() {
    _rows = null;
    _rowsVersion++;
  }

  /// 丢弃可信基线（`.lxmc` 导入等全量失效）。
  ///
  /// 键先保留（UI 不闪空），但只用于展示，不作为计数 / 去重的权威快照；随后的
  /// 校准会把真实快照读回来。
  ///
  /// 由 provider 驱动，方法本身不通知；`_invalidateAll` 会在整轮失效后
  /// 统一通知。
  void invalidate() {
    _keysLoaded = false;
    _keysAuthoritative = false;
    _keysSnapshot = null;
    _keysGeneration++;
    _rowsVersion++;
    _rows = null;
    _pending.clear();
    _revision++;
  }

  /// 应用一次已落库的单曲切换（仓库变更事件）。
  ///
  /// 读取在途时同时记录最终状态：旧快照落地后由 [_drainPending] 幂等重放。
  /// 重复应用同一状态不会再次递增版本或通知。
  void applyChange(FavoriteToggle toggle) {
    if (_disposed) return;
    _recordPending(
      key: toggle.key,
      favorite: toggle.favorite,
      track: toggle.track,
    );
    final changed = _mutate(
      add: toggle.favorite ? [toggle.key] : const [],
      remove: toggle.favorite ? const [] : [toggle.key],
      rows: [if (toggle.favorite && toggle.track != null) toggle.track!],
    );
    if (changed) _notify();
  }

  /// 记录本轮读取期间到达的最终收藏状态。
  ///
  /// 写入口与仓库事件都调用这里：生产环境的仓库变更流是异步的，不能等事件
  /// 到达后才记录待重放——旧读取快照可能先落地并覆盖本次写入。读取结束后
  /// 由 [_drainPending] 按 key 的最终状态重放；没有读取在途时无需记录。
  void _recordPending({
    required String key,
    required bool favorite,
    PlaylistTrack? track,
  }) {
    if (_keysInFlight <= 0) return;
    final previous = _pending[key];
    _pending[key] = (
      favorite: favorite,
      track: favorite ? (track ?? previous?.track) : null,
    );
  }

  /// 收藏 / 取消收藏（唯一写入路径）。
  ///
  /// 仓库写失败向上抛，由 provider 在边界收口成可提示的结果；失败不污染
  /// 事实。写入成功后立即补键；如果整表读取在途，同时记录最终状态供读取
  /// 落地后重放（仓库事件是异步的，不能作为唯一依据）。
  Future<bool> toggle({
    required String sourceKey,
    required String songId,
    required String title,
    String artist = '',
    String album = '',
    String? coverUrl,
    int? durationMs,
    Map<String, dynamic> raw = const {},
  }) async {
    final favorite = await _repository.toggleFavorite(
      sourceKey: sourceKey,
      songId: songId,
      title: title,
      artist: artist,
      album: album,
      coverUrl: coverUrl,
      durationMs: durationMs,
      raw: raw,
    );
    final key = _keyOf(sourceKey, songId);
    _recordPending(key: key, favorite: favorite);
    final changed = _mutate(
      add: favorite ? [key] : const [],
      remove: favorite ? const [] : [key],
    );
    if (changed) _notify();
    return favorite;
  }

  /// 批量收藏；返回实际新增数（跳过已收藏）。
  ///
  /// 批量路径拿不到每行的落库位置：只立即补键；行留给随后的整表校准。
  /// 已加载行时计数仍以当前行数为准（不会先多报），等校准把新行读回来才
  /// 增加；没有键 / 行依据时才按净变化推测。
  Future<int> addAll(List<PlaylistTrack> tracks) async {
    if (tracks.isEmpty) return 0;
    final added = await _repository.addFavorites(tracks);
    if (added > 0) {
      for (final track in tracks) {
        _recordPending(key: track.key, favorite: true, track: track);
      }
      final changed = _mutate(add: [for (final track in tracks) track.key]);
      if (changed) _notify();
    }
    return added;
  }

  /// 批量取消收藏；返回实际移除数。
  Future<int> removeAll(List<TrackKey> keys) async {
    if (keys.isEmpty) return 0;
    final removed = await _repository.removeFavorites(keys);
    if (removed > 0) {
      for (final key in keys) {
        _recordPending(key: _keyOf(key.sourceKey, key.songId), favorite: false);
      }
      final changed = _mutate(
        remove: [for (final key in keys) _keyOf(key.sourceKey, key.songId)],
      );
      if (changed) _notify();
    }
    return removed;
  }

  void _replaceKeys(Set<String> fresh) {
    _keys
      ..clear()
      ..addAll(fresh);
    _keysSnapshot = null;
    _keysLoaded = true;
    _keysAuthoritative = true;
  }

  bool _acceptKeySnapshot(int generation) =>
      !_disposed && generation == _keysGeneration;

  bool _acceptRowsSnapshot(int version) =>
      !_disposed && version == _rowsVersion;

  /// 一次读取结束：归还在途计数，最后一个读取落地后重放并通知一次。
  ///
  /// [notify] 为 false 时只更新状态，通知由调用方在后续列表清单落地后统一
  /// 发出（批量校准避免中间帧用旧计数刷新 UI）。
  void _finishRead({bool notify = true}) {
    _keysInFlight--;
    if (_disposed) return;
    _drainPending();
    _recount();
    if (notify) _notify();
  }

  /// 最后一个收藏键读取落地后，按到达顺序折叠并重放期间的切换。
  void _drainPending() {
    if (_keysInFlight > 0 || _pending.isEmpty) return;
    final pending = Map<String, _PendingFavorite>.of(_pending);
    _pending.clear();
    final add = <String>[];
    final remove = <String>[];
    final rows = <PlaylistTrack>[];
    for (final entry in pending.entries) {
      if (entry.value.favorite) {
        add.add(entry.key);
        final track = entry.value.track;
        if (track != null) rows.add(track);
      } else {
        remove.add(entry.key);
      }
    }
    _mutate(add: add, remove: remove, rows: rows);
  }

  /// 键 / 行 / 计数的唯一补丁（幂等）。
  ///
  /// 只有键集合真的变化才递增版本：重放同一次切换、或由事件与写入口各补
  /// 一次，都不会让按版本号失效的订阅方重复重建。
  bool _mutate({
    Iterable<String> add = const [],
    Iterable<String> remove = const [],
    Iterable<PlaylistTrack> rows = const [],
  }) {
    var changed = false;
    var addedCount = 0;
    var removedCount = 0;
    final dropped = <String>{};

    for (final key in add) {
      if (_keys.add(key)) {
        addedCount++;
        changed = true;
      }
    }
    for (final key in remove) {
      dropped.add(key);
      if (_keys.remove(key)) {
        removedCount++;
        changed = true;
      }
    }

    final currentRows = _rows;
    if (currentRows != null) {
      var next = currentRows;
      if (dropped.isNotEmpty) {
        final kept = [
          for (final row in next)
            if (!dropped.contains(row.key)) row,
        ];
        if (kept.length != next.length) {
          next = kept;
          changed = true;
        }
      }
      for (final track in rows) {
        if (next.any((row) => row.key == track.key)) continue;
        next = _insertOrdered(next, track);
        changed = true;
      }
      _rows = next;
    }

    if (addedCount > 0 || removedCount > 0) {
      _keysSnapshot = null;
      _revision++;
      changed = true;
    }
    if (!changed) return false;
    // 键或行变了：任何在途的行快照都可能是旧基线（会删掉刚写入的行）。
    _rowsVersion++;
    _recount(delta: addedCount - removedCount);
    return true;
  }

  static List<T> _insertOrdered<T extends FavoriteOrderedRow>(
    List<T> current,
    T row,
  ) {
    final index = current.indexWhere((item) => _compareRows(item, row) > 0);
    return List<T>.of(current)..insert(index < 0 ? current.length : index, row);
  }

  /// 收藏行的仓库顺序：`sortOrder` 升序，同序按 `addedAt`。
  ///
  /// 内存里没有数据库的隐式 `id` 兜底，同序同时刻的行保持稳定插入顺序。
  static int _compareRows(FavoriteOrderedRow a, FavoriteOrderedRow b) {
    final byOrder = a.sortOrder.compareTo(b.sortOrder);
    return byOrder != 0 ? byOrder : a.addedAt.compareTo(b.addedAt);
  }

  /// 计数的唯一优先级：整表收藏键 > 已加载收藏行 > 清单计数 ± 净变化。
  ///
  /// 前两者都是权威快照，重放时不会把校准已包含的切换再算一次；只有两者
  /// 都不可用时才在 [baseline] 上做单步增减。
  int _resolveCount({required int baseline, int delta = 0}) {
    if (_keysAuthoritative) return _keys.length;
    final rows = _rows;
    if (rows != null) return rows.length;
    final next = baseline + delta;
    return next < 0 ? 0 : next;
  }

  void _recount({int delta = 0}) {
    _count = _resolveCount(baseline: _count, delta: delta);
  }

  /// 收藏键口径（与仓库 `(sourceKey, songId)` 唯一约束一致）。
  static String _keyOf(String sourceKey, String songId) => '$sourceKey:$songId';

  /// 收藏键的不可变快照（`sourceKey:songId`）。
  ///
  /// 缓存到下一次键变化：UI 每次通知都重建资料库快照，不必重新拷贝整表。
  Set<String> get keys => _keysSnapshot ??= Set<String>.unmodifiable(_keys);

  /// dispose 后不向已销毁的监听器发通知（写入 / 读取可能跨销毁边界完成）。
  void _notify() {
    if (!_disposed) _changes.notify();
  }

  void dispose() {
    _disposed = true;
    _pending.clear();
  }
}

/// 把一次单曲切换应用到外部的有序行投影。
///
/// 浏览索引持有惰性 raw 行（不能直接使用 [PlaylistTrack] 行），但又必须与
/// 收藏列表同序；这是它复用事实内部插入规则的唯一入口。返回同一列表引用
/// 表示没有变化，调用方可以跳过重建。
List<T> applyFavoriteToggleToProjection<T extends FavoriteOrderedRow>({
  required List<T> rows,
  required FavoriteToggle toggle,
  required T Function(PlaylistTrack track) wrap,
}) {
  if (!toggle.favorite) {
    final next = [
      for (final row in rows)
        if (row.key != toggle.key) row,
    ];
    return next.length == rows.length ? rows : next;
  }
  final track = toggle.track;
  if (track == null || rows.any((row) => row.key == toggle.key)) {
    return rows;
  }
  return FavoriteFact._insertOrdered(rows, wrap(track));
}

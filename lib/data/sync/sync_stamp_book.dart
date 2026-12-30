/// 同步版本登记册：各类别的戳表（内容登记 / 墓碑 / 已知基线 / active 指针）
/// 与唯一发号器。
///
/// 为什么单独一层：这些表都是「本机写出的戳 + 内容哈希」的账本，取号、登记
/// 与发号器基线必须一起更新（下一次提交要同时带上新戳与抬高后的基线）。
/// `SyncStateStore` 只负责拼装持久化快照与决定提交时机；适配器经
/// [SyncStampLedger.table] 拿到所属类别的表，落盘形状仍由
/// `sync_state_codec.dart` 定义（本模块不认 JSON 键名）。
library;

import '../../domain/models/device_sync.dart';
import 'sync_book.dart';
import 'sync_stamp.dart';

/// 单张戳表的不可变切片（构造时复制集合）。
class SyncStampTableData {
  SyncStampTableData({
    Map<String, SyncStamp> stamps = const {},
    Map<String, SyncStamp> tombstones = const {},
    List<String> knownIds = const [],
    this.active,
  }) : stamps = Map.unmodifiable(stamps),
       tombstones = Map.unmodifiable(tombstones),
       knownIds = List.unmodifiable(knownIds);

  /// 键 → 内容哈希 + 版本。
  final Map<String, SyncStamp> stamps;

  /// 键 → 删除墓碑。
  final Map<String, SyncStamp> tombstones;

  /// 本机已知 id 基线（脚本类别用于本地删除检测；其它类别为空）。
  final List<String> knownIds;

  /// 单例 active 指针的登记（脚本 / 会话 / AI 批次）。
  final SyncStamp? active;
}

/// 登记册类字段的持久化切片（对应 `SyncPersistedState.stamps`）。
class SyncStampBookState {
  SyncStampBookState({
    this.stampBaseline = SyncVersion.zero,
    Map<SyncStampTableKind, SyncStampTableData> tables = const {},
  }) : tables = Map.unmodifiable(tables);

  static final SyncStampTableData _empty = SyncStampTableData();

  /// 版本戳发号器基线（JSON 键 `stampSeq`）；重启后不倒退。
  final SyncVersion stampBaseline;

  /// 类别 → 戳表切片；缺失的类别按全空处理。
  final Map<SyncStampTableKind, SyncStampTableData> tables;

  /// 取某张表的切片（缺失 = 全空）。
  SyncStampTableData table(SyncStampTableKind kind) => tables[kind] ?? _empty;
}

/// 本机同步戳账本（内存状态；不做持久化）。
class SyncStampBook implements SyncStampLedger {
  SyncStampBook({
    required this._clock,
    required this._deviceId,
    required this._onChanged,
  }) {
    _tables = {
      for (final kind in SyncStampTableKind.values)
        kind: _StampTable(_onChanged),
    };
  }

  final int Function() _clock;
  final String Function() _deviceId;

  /// 有内存变更（由状态存储标脏；轮内不改磁盘）。
  final void Function() _onChanged;

  late final Map<SyncStampTableKind, _StampTable> _tables;

  SyncVersion _stampBaseline = SyncVersion.zero;

  /// 本机所有同步戳的唯一发号器。
  ///
  /// 基线经 `onAdvanced` 写回本账本并标脏；初始化时用
  /// `max(持久化基线, 当前时钟, 全库最大戳)` 通过 [SyncStampIssuer.seed] 恢复。
  @override
  late final SyncStampIssuer stampIssuer = SyncStampIssuer(
    clock: _clock,
    deviceId: _deviceId,
    onAdvanced: (value) {
      // 设备 id 不进持久化基线：记录级版本才需要它（见 SyncStampIssuer）。
      _stampBaseline = SyncVersion(
        physical: value.physical,
        counter: value.counter,
      );
      _onChanged();
    },
  );

  /// 发号器最近一次发布的基线（只随发号器前进更新）。
  SyncVersion get stampBaseline => _stampBaseline;

  @override
  int nowMs() => _clock();

  @override
  SyncStampTable table(SyncStampTableKind kind) => _tables[kind]!;

  /// 恢复 / 补入发号器基线（持久化残留、全库最大戳、导入备份最大戳）。
  void seed(SyncVersion known) => stampIssuer.seed(known);

  /// 当前内存状态的持久化切片（不可变；字段由 `sync_state_codec.dart` 编码）。
  SyncStampBookState snapshot() => SyncStampBookState(
    stampBaseline: _stampBaseline,
    tables: {
      for (final kind in SyncStampTableKind.values)
        kind: _tables[kind]!.snapshot(),
    },
  );

  /// 把解码出的切片写回内存（整体替换：状态 JSON 是完整视图，不是增量）。
  ///
  /// 不标脏：这是启动恢复，不是本地变更。
  void applyState(SyncStampBookState state) {
    _stampBaseline = state.stampBaseline;
    for (final kind in SyncStampTableKind.values) {
      _tables[kind]!.replace(state.table(kind));
    }
  }
}

/// 单张戳表的可变实现：所有写入在此标脏，适配器只经 [SyncStampTable] 访问。
class _StampTable implements SyncStampTable {
  _StampTable(this._onChanged);

  final void Function() _onChanged;
  final Map<String, SyncStamp> _stamps = {};
  final Map<String, SyncStamp> _tombstones = {};
  final List<String> _knownIds = [];
  SyncStamp? _active;

  @override
  Map<String, SyncStamp> get stamps => _stamps;

  @override
  Map<String, SyncStamp> get tombstones => _tombstones;

  @override
  List<String> get knownIds => List.unmodifiable(_knownIds);

  @override
  SyncStamp? get active => _active;

  @override
  void put(String key, SyncStamp stamp) {
    _stamps[key] = stamp;
    _onChanged();
  }

  @override
  void remove(String key) {
    if (_stamps.remove(key) != null) _onChanged();
  }

  @override
  void putTombstone(String key, SyncStamp stamp) {
    _tombstones[key] = stamp;
    _onChanged();
  }

  @override
  void removeTombstone(String key) {
    if (_tombstones.remove(key) != null) _onChanged();
  }

  @override
  void setKnownIds(Iterable<String> ids) {
    _knownIds
      ..clear()
      ..addAll(ids);
    _onChanged();
  }

  @override
  void setActive(SyncStamp? stamp) {
    _active = stamp;
    _onChanged();
  }

  SyncStampTableData snapshot() => SyncStampTableData(
    stamps: _stamps,
    tombstones: _tombstones,
    knownIds: _knownIds,
    active: _active,
  );

  void replace(SyncStampTableData data) {
    _stamps
      ..clear()
      ..addAll(data.stamps);
    _tombstones
      ..clear()
      ..addAll(data.tombstones);
    _knownIds
      ..clear()
      ..addAll(data.knownIds);
    _active = data.active;
  }
}

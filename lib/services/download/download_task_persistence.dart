/// 下载任务意图写适配与内存实现。
///
/// [DownloadTaskWriter] 把状态变化串行写入 [DownloadTaskStore]：后一次写入
/// 不会先于前一次落盘，失败只记日志、不阻断下载或队列推进；单条写入在调用
/// 时刻冻结快照（状态 / 时间 / 曲目引用）。
library;

import 'package:logging/logging.dart';

import '../../domain/models/download_task_intent.dart';
import '../../domain/ports/download_task_store.dart';

class DownloadTaskWriter {
  DownloadTaskWriter({this.store, Logger? logger, int Function()? clock})
    : _logger = logger ?? Logger('molia.download_task_writer'),
      _clock = clock ?? (() => DateTime.now().millisecondsSinceEpoch);

  final DownloadTaskStore? store;
  final Logger _logger;
  final int Function() _clock;
  Future<void> _tail = Future<void>.value();

  /// 最近一次排队的持久化操作完成时机（测试 / 收尾等待用）。
  Future<void> get pending => _tail;

  int nowMs() => _clock();

  /// 按 key 幂等写入；失败只记日志。
  Future<void> save(DownloadTaskIntent intent) {
    final target = store;
    if (target == null) return Future<void>.value();
    final snapshot = intent.copyWith(updatedAt: _clock());
    _tail = _tail.then((_) async {
      try {
        await target.upsert(snapshot);
      } catch (e) {
        _logger.warning('保存下载任务失败（忽略）: ${snapshot.key}: $e');
      }
    });
    return _tail;
  }

  /// 删除任务行；失败只记日志。
  Future<void> delete(String key) {
    final target = store;
    if (target == null) return Future<void>.value();
    _tail = _tail.then((_) async {
      try {
        await target.remove(key);
      } catch (e) {
        _logger.warning('删除下载任务失败（忽略）: $key: $e');
      }
    });
    return _tail;
  }
}

/// 内存任务意图存储：无数据库单测 / 注入用。
class InMemoryDownloadTaskStore implements DownloadTaskStore {
  InMemoryDownloadTaskStore({this.failLoads = false, this.failWrites = false});

  bool failLoads;
  bool failWrites;

  final Map<String, DownloadTaskIntent> rows = {};

  @override
  Future<List<DownloadTaskIntent>> loadAll() async {
    if (failLoads) throw StateError('task store load failed');
    final list = rows.values.toList()
      ..sort((a, b) {
        final byTime = a.updatedAt.compareTo(b.updatedAt);
        return byTime != 0 ? byTime : a.key.compareTo(b.key);
      });
    return list;
  }

  @override
  Future<void> upsert(DownloadTaskIntent intent) async {
    if (failWrites) throw StateError('task store write failed');
    rows[intent.key] = intent;
  }

  @override
  Future<void> remove(String key) async {
    if (failWrites) throw StateError('task store write failed');
    rows.remove(key);
  }
}

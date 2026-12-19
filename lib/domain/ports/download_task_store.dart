/// 下载任务意图持久化端口（窄接口）。
///
/// 只做整表读取 / 单条 upsert / 单条删除：写串行、失败降级与恢复规则在
/// `DownloadTaskWriter` / `DownloadTaskRestore`。设备本地数据不参与同步与备份。
library;

import '../models/download_task_intent.dart';

abstract interface class DownloadTaskStore {
  /// 全部已保存任务意图（损坏行由实现跳过）。
  Future<List<DownloadTaskIntent>> loadAll();

  /// 按 `key` 幂等 upsert。
  Future<void> upsert(DownloadTaskIntent intent);

  /// 按键删除；不存在静默忽略。
  Future<void> remove(String key);
}

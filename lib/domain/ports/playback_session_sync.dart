/// 播放会话的跨设备同步端口：只暴露同步适配器真正需要的原始会话读写。
///
/// 为什么是「原始 JSON」而不是 `PlaybackSession`：同步记录的内容就是会话键里
/// 的原始 map（含 `savedAt` 与脚本 payload），远端记录也是同一份 wire format；
/// 在这里转成领域对象会丢字段，也会把同步语义绑死在本地模型上。
///
/// 为什么单独建端口：会话落盘必须只有一个写队列（`PlaybackSessionStore` 的
/// `pendingWrite`）。同步适配器若直接持有 store，就会在组合根里再建一个实例、
/// 形成第二个队列；依赖这个端口后，生产接线只能把「协调者」交给同步栈。
library;

/// 会话同步记录的内容时间键（毫秒时间戳）。
///
/// 放在端口而不是 store：data 层的同步适配器只通过端口认识会话，不应该为了
/// 一个键名 import services 层的具体实现。
const String kPlaybackSessionSavedAtKey = 'savedAt';

/// 同步侧对播放会话的最小读写面。
///
/// 实现必须把 [applyRemote] / [clearRemote] 交给同一个会话写队列，保证远端
/// 应用与本地保存 / 清除严格按调用顺序串行，不会互相插队或复活已清除的会话。
abstract interface class PlaybackSessionSyncPort {
  /// 读取原始会话 JSON（含 [kPlaybackSessionSavedAtKey]；无记录或损坏返回 null）。
  Future<Map<String, dynamic>?> loadRaw();

  /// 原样应用远端会话（内容须自包含 `savedAt`）。
  Future<void> applyRemote(Map<String, dynamic> raw);

  /// 应用远端删除：清空本地会话（不触发本地「待外发」标记）。
  Future<void> clearRemote();
}

/// 刚保存的会话轻量摘要：让同步适配器在同队列 cursor 保存时不必重读整份
/// payload / 重算队列哈希。
///
/// [queueHash] 与 [index] 均按「过滤本地下载曲目后」的口径给出；[index] 是
/// 过滤后的游标下标。[queueChanged] 标记这次保存是否重写了整份 payload。
class PlaybackSessionSaveSnapshot {
  const PlaybackSessionSaveSnapshot({
    required this.savedAt,
    required this.index,
    required this.positionMs,
    required this.mode,
    required this.queueHash,
    required this.hasSyncableTracks,
    required this.queueChanged,
    this.context,
  });

  final int savedAt;
  final int index;
  final int positionMs;
  final String mode;
  final Map<String, Object?>? context;
  final String queueHash;
  final bool hasSyncableTracks;
  final bool queueChanged;
}

/// 可选能力：会话端口同时是本地保存摘要源时，适配器可复用保存元数据走轻量
/// 游标路径；不实现它的测试替身仍按旧路径读原始 JSON。
abstract interface class PlaybackSessionSaveSnapshotSource {
  PlaybackSessionSaveSnapshot? get lastSaveSnapshot;
}

/// 可选能力：端口提供冲刷本地待写会话的入口。
///
/// 协调者实现会先冲刷仅展示元数据的防抖写入再等待 store 写队列，同步适配器
/// 在游标合并前 await 它，确保 `tracks` 底稿包含最新封面 / 标题等本地状态。
/// `PlaybackSessionStore.pendingWrite` 只是纯 getter（不会触发防抖），不实现
/// 本接口。
abstract interface class PlaybackSessionFlushSource {
  /// 冲刷仅展示元数据防抖并等待本地会话写队列排空。
  Future<void> flushPendingWrites();
}

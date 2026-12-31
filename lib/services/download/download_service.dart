/// 单曲下载服务：对外命令面 / 记录快照 / 初始化恢复 / 删除与文件维护的入口。
///
/// 单任务执行（取链 / 缓存租约拷贝 / 分项解析 / 调用下载事务 / 通知启停）在
/// `download_task_runner.dart`；暂存 / 提交清单 / 回滚 / 恢复在
/// `download_transaction.dart`；本地导入 / 扫描 / 刷新 / 缺失 / 重定位在
/// `download_local_library.dart`；公共 Downloads 副本发布 / 回收与 MIME
/// 映射在 `download_public_publisher.dart`。
///
/// 关键约束：下载目录与缓存隔离；所有产物先写 `.part` 暂存，提交清单
/// journal 写入成功后进入不可取消提交段（rename → 落库，失败回滚 / 保留
/// marker 下次恢复）；队列按 lane 有界并发、同曲目互斥，进度只经 [DownloadTask] 节流
/// 广播（100ms 合并，首个 / 100% / 终态立即送达）；运行中取消走 runner 的
/// dio `CancelToken`，提交点前清理暂存并以 `cancelled` 收尾；歌词 / 封面
/// best-effort；通知是纯附加面（Android，音频任务 / 批量共享一条，通道或
/// 权限缺失一律 no-op）；模块细节见 `docs/architecture.md`。
library;

import 'package:dio/dio.dart' show Dio;
import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;

import '../../data/catalog/catalog_service.dart';
import '../../data/downloads/download_notifications.dart';
import '../../data/downloads/download_storage.dart';
import '../../data/downloads/downloads_publisher.dart';
import '../../data/downloads/downloads_repository.dart';
import '../../data/downloads/local_lyrics.dart';
import '../../data/http/app_dio.dart';
import '../../domain/models/download.dart';
import '../../domain/models/failure.dart';
import '../../domain/models/lyrics_result.dart';
import '../../domain/models/track.dart';
import '../../domain/ports/download_task_store.dart';
import '../../providers/snapshot_source.dart';
import '../../sources/source_track.dart' show pickQualityFor;
import '../artwork/artwork_cache.dart';
import '../cache_service.dart';
import '../covers/cover_resolution.dart';
import '../local/local_write_gate.dart';
import '../local/music_folder_scanner.dart';
import 'download_file_layout.dart';
import 'download_journal.dart';
import 'download_local_library.dart';
import 'download_maintenance.dart';
import 'download_manager.dart';
import 'download_notification_presenter.dart';
import 'download_public_publisher.dart';
import 'download_queue.dart';
import 'download_record_assembler.dart';
import 'download_record_store.dart';
import 'download_records.dart';
import 'download_requests.dart';
import 'download_settings.dart';
import 'download_task_restore.dart';
import 'download_task_artifacts.dart';
import 'download_task_runner.dart' show DownloadTaskExecutor;
import 'download_transaction.dart';

export 'download_queue.dart';
export 'download_task_artifacts.dart' show DownloadLyrics;

/// 下载时原生取词（组合根注入：`LyricsService.getLyrics` 适配，缓存优先）。
typedef DownloadLyricsResolver = Future<DownloadLyrics?> Function(Track track);

/// 下载时封面 URL 解析（组合根注入：`SourceManager.fetchPic` 适配）。
typedef DownloadArtworkResolver = Future<String?> Function(Track track);

/// 本地下载服务（管理面快照 + 控制器：UI 只 watch 快照 / 从控制器发命令）。
class DownloadService extends DownloadManager
    implements DownloadMaintenance, LocalScanTarget {
  DownloadService({
    required CatalogService catalog,
    required DownloadsRepository repository,
    required DownloadStorage storage,
    Dio? dio,
    DownloadLyricsResolver? lyricsResolver,
    DownloadArtworkResolver? artworkResolver,
    CoverResolver? coverResolver,
    CacheService? cacheService,
    ArtworkCache? artworkCache,
    DownloadSettings? settings,
    DownloadsPublisher? publisher,
    DownloadNotifications? notifications,
    this._preferredQuality,
    int Function()? clock,
    LocalWriteGate? writeGate,
    this.taskStore,
    this.concurrency = const DownloadConcurrencyConfig(),
  }) : _storage = storage,
       _publicPublisher = DownloadPublicPublisher(
         publisher: publisher ?? const NoopDownloadsPublisher(),
         settings: settings,
       ),
       _assembler = DownloadRecordAssembler(clock: clock),
       _recordStore = DownloadRecordStore(
         repository: repository,
         journal: DownloadJournal(storage),
       ),
       _notifications = DownloadNotificationPresenter(
         notifications: notifications ?? createDownloadNotifications(),
         settings: settings,
         clock: clock,
       ) {
    _runner = DownloadTaskExecutor(
      catalog: catalog,
      dio: dio ?? createAppDio(),
      storage: storage,
      cacheService: cacheService,
      artworkCache: artworkCache,
      coverResolver: coverResolver,
      lyricsResolver: lyricsResolver,
      artworkResolver: artworkResolver,
      settings: settings,
      layout: DownloadFileLayout(storage: storage, settings: settings),
      assembler: _assembler,
      recordStore: _recordStore,
      activeOutputs: _activeOutputs,
      notifications: _notifications,
      publicPublisher: _publicPublisher,
      clock: clock,
    );
    _localLibrary = DownloadLocalLibrary(
      writeGate: writeGate ?? LocalWriteGate(),
      recordStore: _recordStore,
      storage: storage,
      assembler: _assembler,
      ensureReady: _ensureReady,
    );
    _recovery = DownloadTransactionRecovery(
      storage: storage,
      recordStore: _recordStore,
      assembler: _assembler,
    );
    _recordStore.records.changes.addListener(_forwardRecords);
    _queue.changes.addListener(_forwardRecords);
  }

  final DownloadStorage _storage;

  /// 任务意图持久化端口（生产注入 drift 仓库；测试可注入内存 fake）。
  final DownloadTaskStore? taskStore;

  /// 队列并发配置（默认音频 1 / 分项 2；可注入测试上限）。
  final DownloadConcurrencyConfig concurrency;

  final String Function()? _preferredQuality;

  /// 记录装配模块：部分状态 → `DownloadedTrack` 的唯一装配点（见
  /// `download_record_assembler.dart`）。
  final DownloadRecordAssembler _assembler;

  /// 通知 presenter 模块：id 分配、批量共享、系统频率节流与收尾不残留的
  /// 唯一实现（见 `download_notification_presenter.dart`；端口由组合根注入
  /// `createDownloadNotifications()`，未注入 / 非 Android 时整体 no-op）。
  final DownloadNotificationPresenter _notifications;

  /// 记录写入模块：drift 仓库 + 内存记录 + 提交日志的唯一写入顺序。
  ///
  /// 服务只表达「保存 / 删除 / 待恢复」；页面经 Provider 读取 [records]，
  /// 不感知下载队列与文件布局。
  final DownloadRecordStore _recordStore;

  /// 公共目录发布模块：发布 / 回收 / MIME 映射（音频下载与补发布、删除共用）。
  final DownloadPublicPublisher _publicPublisher;

  /// 运行中任务已产生 / 即将产生的输出路径（音频 / `.part` / 歌词 / 翻译 /
  /// 封面）。落库前这些文件还不算「记录引用」，孤儿扫描必须避开它们。
  final DownloadActiveOutputs _activeOutputs = DownloadActiveOutputs();

  /// 单任务执行器：取链 / 缓存拷贝 / 分项解析 / 下载事务。
  late final DownloadTaskExecutor _runner;

  /// 本地导入 / 扫描 / 缺失 / 重定位模块（共用串行写队列）。
  late final DownloadLocalLibrary _localLibrary;

  /// 提交日志恢复模块：清单补完 rename / 落库与旧 marker 兼容。
  late final DownloadTransactionRecovery _recovery;

  final Logger _logger = Logger('molia.download_service');

  /// 记录 / 队列通知转发：管理面快照（能力位 / 就绪态 / 任务结构）只在这里更新。
  late final VoidCallback _forwardRecords = _changes.notify;

  /// 下载记录只读入口（组合根挂 Provider；测试直接读）。
  DownloadRecords get records => _recordStore.records;

  /// 任务队列（有界并发 / 同曲目互斥；完成 / 取消即移除，失败与暂停保留）。
  ///
  /// 延迟初始化：runner 是实例方法，构造器初始化列表里拿不到 `this`。
  late final DownloadQueue _queue = DownloadQueue(
    _runTask,
    config: concurrency,
    taskStore: taskStore,
  );

  /// 最近一次任务意图持久化完成时机（测试 / 收尾等待用）。
  @visibleForTesting
  Future<void> get pendingTaskWrites => _queue.pendingPersistence;

  /// dispose 幂等标记（运行中的 runner 可能晚于 service 销毁）。
  bool _disposed = false;
  final SnapshotSignal _changes = SnapshotSignal();

  @override
  Listenable get changes => _changes;

  /// 记录加载只做一次（幂等）；首帧后的启动尾巴与按需调用共用同一 Future。
  Future<void>? _initFuture;

  /// 下载目录是否可用（口径见 [DownloadRecords.supported]）。
  @override
  bool get supported => _recordStore.records.supported;

  /// 是否支持发布公共 Downloads 副本（仅 Android；UI 据此显隐发布设置 /
  /// 补发布入口）。
  @override
  bool get publisherSupported => _publicPublisher.supported;

  /// 是否支持系统下载通知（仅 Android；UI 据此显隐「下载通知」开关）。
  @override
  bool get notificationsSupported => _notifications.supported;

  /// 记录是否已加载（启动时 [init] 一次）。
  @override
  bool get initialized => _recordStore.records.initialized;

  @override
  DownloadManagerState get state => DownloadManagerState.of(this);

  /// 按状态分组的音频任务（运行 / 等待 / 暂停 / 失败），管理页不再逐条过滤。
  @override
  DownloadTaskGroups get taskGroups {
    final groups = _queue.taskGroups;
    List<DownloadTask> audioOf(List<DownloadTask> tasks) => [
      for (final task in tasks)
        if (task.kind == DownloadTaskKind.audio) task,
    ];
    return (
      running: audioOf(groups.running),
      queued: audioOf(groups.queued),
      paused: audioOf(groups.paused),
      failed: audioOf(groups.failed),
    );
  }

  /// 当前曲目的音频任务（排队 / 运行 / 暂停 / 失败）；本地曲目与分项任务返回 null。
  @override
  DownloadTask? taskForTrack(Track track) {
    if (track.id.sourceKey == kLocalSourceKey) return null;
    final task = _queue.taskFor(track.id.uri);
    return task?.kind == DownloadTaskKind.audio ? task : null;
  }

  /// 重试失败 / 恢复暂停任务：新建一个不带批量位置的任务入队并重新取链。
  ///
  /// 批量位置是「这一批」的上下文，重试发生在批次结束之后；沿用旧任务会让
  /// 通知 presenter 走已结束的批量分支（no-op），或污染另一条正在跑的批次。
  @override
  Future<void> retryTask(DownloadTask task) {
    if (task.isActive) return task.done;
    return _queue.enqueue(
      DownloadTask(
        track: task.track,
        kind: task.kind,
        quality: task.quality,
        includeLyrics: task.includeLyrics,
        includeCover: task.includeCover,
      ),
    );
  }

  /// 从失败 / 暂停区移除任务（不重试、不恢复）。
  @override
  void dismissTask(DownloadTask task) => _queue.dismiss(task.key);

  /// 当前解析出的下载根目录（设置页展示；不可用返回 null）。
  @override
  Future<String?> rootPath() => _storage.downloadsRoot();

  /// 清扫崩溃遗留的半成品（`*.part`），返回删除数量。
  @override
  Future<int> cleanupIncompleteDownloads() async {
    final root = await _storage.downloadsRoot();
    if (root == null) return 0;
    final protected = _protectedPaths();
    var deleted = 0;
    try {
      final files = await _storage.listFiles(root);
      for (final path in files) {
        if (!path.endsWith(downloadPartSuffix)) continue;
        if (protected.contains(p.normalize(path))) continue;
        await _storage.deleteQuietly(path);
        deleted++;
      }
    } catch (e) {
      _logger.warning('半成品清扫失败: $e');
    }
    return deleted;
  }

  /// 无记录引用的孤儿文件（删除下载失败 / 手工拷贝残留），返回绝对路径。
  ///
  /// 只收应用可识别的文件（音频扩展名 / `.lrc` 与 `.t.lrc` / 封面图片）：
  /// 下载根目录在桌面默认就是用户的公共下载目录下 `Molia/`，用户可能自己
  /// 往里放 `notes.txt` 等文件；「清理残留」只清应用写过的格式，任意文件
  /// 不参与判定与删除。运行中任务的输出（落库前）也不参与。
  @override
  Future<List<String>> orphanFiles() async {
    await _ensureReady();
    final root = await _storage.downloadsRoot();
    if (root == null) return const [];
    final protected = _protectedPaths();
    try {
      final files = await _storage.listFiles(root);
      return [
        for (final path in files)
          if (!path.endsWith(downloadPartSuffix) &&
              !protected.contains(p.normalize(path)) &&
              _isRecognizedDownloadFile(path))
            path,
      ];
    } catch (e) {
      _logger.warning('孤儿文件扫描失败: $e');
      return const [];
    }
  }

  /// 当前不能被当作孤儿删除的路径：记录引用 + 运行中任务的输出。
  Set<String> _protectedPaths() => {
    for (final record in _recordStore.records.downloads)
      for (final path in DownloadFileLayout.referencedFiles(record))
        p.normalize(path),
    for (final path in _activeOutputs.paths) p.normalize(path),
  };

  /// 应用会写入下载根目录的文件格式（孤儿候选的安全白名单）。
  static bool _isRecognizedDownloadFile(String path) {
    final ext = p.extension(path).toLowerCase().replaceFirst('.', '');
    return DownloadFileLayout.audioExtensions.contains(ext) ||
        ext == 'lrc' ||
        _coverImageExtensions.contains(ext);
  }

  static const Set<String> _coverImageExtensions = {
    'jpg',
    'jpeg',
    'png',
    'webp',
    'gif',
    'bmp',
  };

  /// 删除孤儿文件，返回实际删除数量。
  ///
  /// [paths] 非空时删除弹层里看到的那批路径（不再重新扫描）；删除前按当前
  /// 记录引用与运行中任务输出再校验一次，避免把扫描后刚被引用的文件删掉。
  @override
  Future<int> deleteOrphanFiles({Iterable<String>? paths}) async {
    await _ensureReady();
    final root = await _storage.downloadsRoot();
    if (root == null) return 0;
    final candidates = paths == null
        ? await orphanFiles()
        : <String>{...paths}.toList();
    final protected = _protectedPaths();
    final normalizedRoot = p.normalize(root);
    var deleted = 0;
    for (final path in candidates) {
      final normalized = p.normalize(path);
      if (!p.isWithin(normalizedRoot, normalized) ||
          !_isRecognizedDownloadFile(normalized) ||
          protected.contains(normalized)) {
        continue;
      }
      await _storage.deleteQuietly(normalized);
      deleted++;
    }
    return deleted;
  }

  /// 批量候选：排除本地曲目、已有音频下载、已有 active 音频任务，
  /// 按 `track.id.uri` 去重；`index` 是原入参位置（通知序号用）。
  @override
  List<({int index, Track track})> batchCandidates(Iterable<Track> tracks) {
    final items = tracks.toList();
    final seen = <String>{};
    final candidates = <({int index, Track track})>[];
    for (var index = 0; index < items.length; index++) {
      final track = items[index];
      // 资格判定与单曲请求共用同一实现（本地 / 已下载 / 进行中）。
      final status = downloadIntentStatusOf(
        track,
        records: _recordStore.records,
        supported: supported,
        task: taskForTrack(track),
      );
      if (status != DownloadIntentStatus.ready) continue;
      if (!seen.add(track.id.uri)) continue;
      candidates.add((index: index, track: track));
    }
    return candidates;
  }

  /// 批量下载：先一次性把全部任务放进队列，再在后台逐个等待结果。
  ///
  /// [onEnqueued] 在全部候选入队后、开始等待结果前调用，参数是实际新入队
  /// 数；页面据此提示「已加入下载队列」，与实际列表一致。
  ///
  /// 页面调用后立即拿到「已加入队列」的反馈，不再被整批 await 锁住；队列
  /// 按 lane 有界并发（音频默认单并发、分项可并行）。不做断点续传（平台直链多为一次性签名
  /// 地址）；单项失败不影响后续，返回 `(下载数, 失败数)`，失败音频任务
  /// 留在管理页失败区可重试。
  ///
  /// 通知（Android）：整批共享一条「N/N」通知（曲目位置按入参序号），批内单任务
  /// 通知被抑制——顺序下载时逐条通知会闪成一串，一条批量通知更接近用户直觉。
  @override
  Future<(int, int)> downloadBatch(
    Iterable<Track> tracks, {
    void Function(int enqueued)? onEnqueued,
  }) async {
    // 物化入参只为「批量位置」计数（顺序与跳过判定完全不变）。
    final items = tracks.toList();
    await _ensureReady();
    // 已有批量在进行（并发调用）时不抢占通知：服务端只有一个批量 id。
    final batch = _notifications.beginBatch(items.length);
    // 入队后立刻给每个 future 挂错误处理：排队任务可能在轮到自己之前被
    // 取消，若等到按序 await 才监听，completeError 会变成未处理异步错误。
    // 结果：true = 成功，false = 失败，null = 已取消（不计入失败）。
    final outcomes = <Future<bool?>>[];
    try {
      final candidates = batchCandidates(items);
      for (final candidate in candidates) {
        final task = DownloadTask(
          track: candidate.track,
          kind: DownloadTaskKind.audio,
          quality: _pickQuality(candidate.track),
          batchIndex: batch ? candidate.index + 1 : null,
          batchTotal: batch ? items.length : null,
        );
        // enqueue 同步入队：所有任务在第一个 await 前全部可见。
        outcomes.add(
          _queue
              .enqueue(task)
              .then<bool?>(
                (_) => true,
                onError: (Object error) =>
                    error is SourceFailure &&
                        error.kind == FailureKind.cancelled
                    ? null
                    : false,
              ),
        );
      }
      onEnqueued?.call(outcomes.length);

      var done = 0;
      var failed = 0;
      for (final outcome in outcomes) {
        switch (await outcome) {
          case true:
            done++;
          case false:
            failed++;
          case null:
            break;
        }
      }
      return (done, failed);
    } finally {
      if (batch) _notifications.endBatch();
    }
  }

  /// 缺省下载音质：偏好音质 × 曲目可用音质（下载弹层的预选项）。
  @override
  String defaultQualityFor(Track track) => _pickQuality(track);

  /// 记录加载完成的信号：首帧后的启动尾巴调用 [init]，播放取链与下载入口
  /// 在记录就绪前先等这里，避免把已下载曲目误判成在线曲目。
  @override
  Future<void> get ready => _initFuture ??= _init();

  /// 加载已有下载记录并探测存储可用性（幂等；首帧后调用一次）。
  ///
  /// 不放在 `runApp` 前：存储根解析、全量记录读取与 `.part` 清扫都是磁盘/DB
  /// 工作，不参与首帧内容。调用方在首帧后触发，UI 用 [initialized] 展示
  /// 加载态；下载命令等依赖记录的方法会自行等待 [ready]。
  @override
  Future<void> init() => ready;

  Future<void> _init() async {
    try {
      final supported = await _storage.downloadsRoot() != null;
      _recordStore.records.setSupported(supported);
      // 存储不可用时不触碰数据库：本机下载整体关闭。
      if (supported) {
        await _recordStore.load();
        // 先恢复「文件已 rename、记录未落库」的提交，再清扫 .part；否则
        // 恢复失败时 .part 与 marker 会被重复处理。
        await _recoverPendingDownloads();
        // 崩溃遗留的半成品（.part）清扫：失败仅记日志，不影响记录可用。
        final cleaned = await cleanupIncompleteDownloads();
        if (cleaned > 0) _logger.info('清理未完成的下载文件 $cleaned 个');
        // 记录就绪后恢复任务意图：一律 paused，不自动取链 / 消耗流量。
        final store = taskStore;
        if (store != null) {
          final restored = await DownloadTaskRestore(
            store: store,
            logger: _logger,
          ).load(records: _recordStore.records, recordsReady: true);
          if (restored.isNotEmpty) _queue.restorePaused(restored);
        }
      }
    } catch (e) {
      _logger.warning('下载初始化失败: $e');
    } finally {
      _recordStore.records.markInitialized();
    }
  }

  /// 恢复提交日志：清单模式补完未完成 rename 后落库，旧 marker 沿用原语义。
  Future<void> _recoverPendingDownloads() async {
    final recovered = await _recovery.recoverPending();
    if (recovered > 0) _logger.info('恢复未落库的下载 $recovered 条');
  }

  /// 等待记录加载完成；已就绪时是同步空操作，不额外占用事件循环。
  Future<void> _ensureReady() async {
    if (!_recordStore.records.initialized) await ready;
  }

  /// 下载 [track] 的音频（原音源曲目）；完成后自动落库。
  ///
  /// [quality] 为下载弹层选定的音质（LX 标识）；缺省用偏好音质。
  /// [includeLyrics] / [includeCover] 控制是否同时下载离线歌词 / 封面。
  ///
  /// 失败抛 [SourceFailure]（kind / l10nKey 供 UI 映射文案）：
  /// - `unsupported`：平台不支持 / 本地曲目 / 非 http(s) 直链；
  /// - `cancelled`：用户取消（UI 可静默）；
  /// - `network` / `unknown`：下载失败，已清理半成品。
  @override
  Future<void> download(
    Track track, {
    String? quality,
    bool includeLyrics = true,
    bool includeCover = true,
  }) async {
    final task = await enqueueDownload(
      track,
      quality: quality,
      includeLyrics: includeLyrics,
      includeCover: includeCover,
    );
    await task.done;
  }

  /// 入队音频下载并立即返回任务对象（请求层据此等待终态）。
  ///
  /// 资格判定与 `DownloadRequests` 共用 [downloadIntentStatusOf]：本地 /
  /// 已下载在这里再兜一次底（调用方可能绕过请求层），不重复维护规则。
  @override
  Future<DownloadTask> enqueueDownload(
    Track track, {
    String? quality,
    bool includeLyrics = true,
    bool includeCover = true,
  }) async {
    await _ensureReady();
    // supported 不在这里判：根目录可能在初始化后失效，统一由 _requireRoot
    // 给出 downloadUnsupported。
    final status = downloadIntentStatusOf(
      track,
      records: _recordStore.records,
      supported: true,
    );
    switch (status) {
      case DownloadIntentStatus.unsupported:
        throw downloadLocalTrackFailure;
      case DownloadIntentStatus.alreadyDownloaded:
        throw const SourceFailure(
          kind: FailureKind.unsupported,
          message: '该曲目已下载',
          l10nKey: 'downloadAlreadyExists',
        );
      case DownloadIntentStatus.ready:
      case DownloadIntentStatus.active:
        break;
    }
    await _requireRoot();
    final task = DownloadTask(
      track: track,
      kind: DownloadTaskKind.audio,
      quality: quality ?? _pickQuality(track),
      includeLyrics: includeLyrics,
      includeCover: includeCover,
    );
    // 已有同 key 活动任务时队列返回它的 future；入队已同步完成，先挂一个
    // ignore 监听，避免调用方只拿任务对象、晚些才 await 时出现未处理错误。
    _queue.enqueue(task).ignore();
    // 队列可能因同 key 活动任务而保留旧任务：返回真正在队列里的那个。
    return _queue.taskFor(task.key) ?? task;
  }

  /// 单独下载歌词（缓存优先）；无歌词抛 `downloadNoLyrics`。
  @override
  Future<void> downloadLyrics(Track track) async {
    await _ensureReady();
    _guardDownloadable(track);
    await _requireRoot();
    return _queue.enqueue(
      DownloadTask(track: track, kind: DownloadTaskKind.lyrics, quality: ''),
    );
  }

  /// 单独下载封面（缓存优先）；无封面抛 `downloadNoArtwork`。
  @override
  Future<void> downloadCover(Track track) async {
    await _ensureReady();
    _guardDownloadable(track);
    await _requireRoot();
    return _queue.enqueue(
      DownloadTask(track: track, kind: DownloadTaskKind.cover, quality: ''),
    );
  }

  /// 队列执行入口：按任务种类路由到 runner 的对应编排。
  Future<void> _runTask(DownloadTask task) => _runner.run(task);

  /// 取消当前曲目的下载（UI 入口）：先撤排队任务，运行中再撤 dio 请求。
  @override
  void cancelTrack(Track track) {
    if (track.id.sourceKey == kLocalSourceKey) return;
    final key = track.id.uri;
    if (_queue.cancelQueued(key)) return;
    _runner.cancelRunning(key);
  }

  /// 重定位（「重新选择文件」）：只改路径 / 大小 / 修改时间并清除缺失状态。
  ///
  /// 导入保留 `localKey` 与全部引用；下载副本保留原音源键。文件不存在 /
  /// 后缀不在音频集合内 / 记录没有音频时返回对应结果，不改任何状态。
  @override
  Future<LocalRelocateResult> relocate(
    DownloadedTrack record,
    String newPath,
  ) => _localLibrary.relocate(record, newPath);

  /// 删除下载：先删数据库记录（避免残留半删记录），再删音频 / 歌词 / 封面文件
  /// 与公共 Downloads 副本（发布副本随下载一起回收；失败只记日志）。
  ///
  /// 本地导入（`imported`）是就地引用：只移除记录，**不动用户原文件**。
  @override
  Future<void> delete(DownloadedTrack record) async {
    await _recordStore.deleteRecord(record);
    if (!record.imported) {
      // 记录引用的文件集（音频 / 歌词 / 翻译边车 / 封面）：约定见放置模块。
      for (final path in DownloadFileLayout.referencedFiles(record)) {
        await _storage.deleteQuietly(path);
      }
      final publicUri = record.publicUri;
      if (publicUri != null && publicUri.isNotEmpty) {
        await _publicPublisher.remove(publicUri);
      }
    }
  }

  /// 导入本地音频文件（就地引用：不复制、不移动，删除记录不动原文件）。
  ///
  /// 记录使用稳定本地身份 `localKey = file:<uuid>`（`originSongId` 镜像它），
  /// 同路径重复导入复用已有 `localKey`（幂等，收藏 / 列表引用不变）；标题 /
  /// 歌手 / 专辑读文件标签（mp3 / flac，见 `audio_tag_reader.dart`），其余
  /// 格式按 `歌手 - 歌名` 文件名兜底。
  ///
  /// 返回 `(导入数, 跳过数)`：路径为空 / 文件不存在 / 非音频后缀 /
  /// 存储不可用计入跳过。
  @override
  Future<(int, int)> importLocalFiles(Iterable<String> paths) =>
      _localLibrary.importLocalFiles(paths);

  @override
  Future<DownloadedTrack?> refreshLocalMetadata(DownloadedTrack record) =>
      _localLibrary.refreshLocalMetadata(record);

  /// 扫描器端口：当前全部导入记录。
  @override
  Future<List<DownloadedTrack>> listImported() => _localLibrary.listImported();

  /// 扫描器端口：新文件 import（读标签，生成 / 复用稳定身份）。
  @override
  Future<void> importFile(
    String path, {
    required int sizeBytes,
    required int mtimeMs,
  }) => _localLibrary.importFile(path, sizeBytes: sizeBytes, mtimeMs: mtimeMs);

  /// 扫描器端口：已有文件只刷新技术字段（标题等用户可见元数据不动）。
  @override
  Future<void> refreshFile(
    DownloadedTrack record, {
    required int sizeBytes,
    required int mtimeMs,
  }) =>
      _localLibrary.refreshFile(record, sizeBytes: sizeBytes, mtimeMs: mtimeMs);

  /// 扫描器端口：提交一个增量批次（≤200 条），整批排在同一写队列里。
  @override
  Future<void> commitBatch(List<LocalScanChange> changes) =>
      _localLibrary.commitBatch(changes);

  /// 扫描器端口：根目录成功枚举后仍找不到的文件标记缺失。
  @override
  Future<void> markMissing(DownloadedTrack record) =>
      _localLibrary.markMissing(record);

  /// 补发布：把已有音频但还没有公共副本的记录发布到公共 Downloads。
  ///
  /// 返回 `(发布数, 失败数)`。平台不支持（非 Android）时返回 `(0, 0)`。
  @override
  Future<(int, int)> publishMissingPublicCopies() async {
    if (!_publicPublisher.supported) return (0, 0);
    await _ensureReady();
    var published = 0;
    var failed = 0;
    for (final record in _recordStore.records.downloads) {
      // 本地导入是就地引用：不发布到公共 Downloads（文件本来就在用户目录）。
      if (record.imported) continue;
      final audio = record.filePath;
      if (audio == null || audio.isEmpty) continue;
      if (record.hasPublicCopy) continue;
      if (!await _storage.fileExists(audio)) {
        _logger.warning('补发布跳过（文件缺失）: $audio');
        failed++;
        continue;
      }
      final uri = await _publicPublisher.publish(audio, p.basename(audio));
      if (uri == null) {
        failed++;
        continue;
      }
      final updated = _assembler.republished(record, uri);
      await _recordStore.save(updated);
      published++;
    }
    return (published, failed);
  }

  /// 本地曲目的离线歌词（读 `downloads/lyrics/`，不触网）；无歌词返回 null。
  ///
  /// 实现见 [readDownloadedLyrics]：同一份读取逻辑也供组合根的歌词服务使用
  /// （歌词服务先于下载服务构建，避免两者互为依赖）。
  Future<LyricsResult?> localLyricsFor(Track track) =>
      readDownloadedLyrics(_storage, track);

  // 内部：守卫与记录

  void _guardDownloadable(Track track) {
    if (track.id.sourceKey == kLocalSourceKey ||
        track.origin == TrackOrigin.localFile) {
      throw downloadLocalTrackFailure;
    }
  }

  Future<String> _requireRoot() async {
    final root = await _storage.downloadsRoot();
    if (root == null) throw downloadUnsupportedFailure;
    return root;
  }

  String _pickQuality(Track track) {
    final preferred = _preferredQuality?.call() ?? '320k';
    final types = [
      for (final quality in track.qualities)
        if (quality.type.isNotEmpty) quality.type,
    ];
    return pickQualityFor(types, preferred);
  }

  /// 公共目录发布用的音频 MIME 类型（MediaStore 按它归类；未知回退
  /// `application/octet-stream`）。
  @visibleForTesting
  static String audioMimeTypeForPath(String path) =>
      DownloadPublicPublisher.audioMimeTypeForPath(path);

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _runner.cancelAll();
    _queue.changes.removeListener(_forwardRecords);
    _queue.dispose();
    _recordStore.records.changes.removeListener(_forwardRecords);
    _recordStore.records.dispose();
  }
}

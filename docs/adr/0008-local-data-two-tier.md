# ADR-0008：本地数据两档模型（缓存 / 下载）与「本地数据」页

- 状态：已采纳
- 日期：2026-10-15
- 相关：`lib/services/track_local_data_service.dart`、
  `lib/pages/track_local_data_page.dart`、`lib/widgets/track_info_view.dart`、
  `lib/services/cache_service.dart`、`lib/playback/playing_track_cache_writer.dart`、
  `lib/sources/source_track.dart`、issue #22（本 ADR 修订其措辞与呈现）

## 背景

「缓存」与「下载」是两档完全不同生命周期的东西：缓存自动产生（边播边缓存 /
预取 / 取词 / 取图）、易失（LRU / TTL / 用户清理 / 换设备即无）；下载是用户
显式动作、持久（`downloads/` + drift 记录，可分享，清缓存不影响）。issue #22
把「完整音频缓存」识别成「已下载」，方向正确（用户确实已经拥有可离线播放的
副本），但**只在音频一条线上落地**，由此暴露三个问题：

1. **音频缓存从未真正被识别**：播放 / 预取把 `SourceTrack.id`
   （`{sourceKey}:{songId}` 复合 id）当 songId 写缓存文件名
   （`kw_kw:…_320k_<hash>`），而所有读取路径按 `TrackId.id`（raw songId）
   的前缀 `kw_…_` 查找——写入侧与读取侧永不同名。于是「缓存 = 已下载」整条链
   （信息页状态、弹层标记、转存、`LocalMediaLookup` 离线取链、本地歌曲缓存行）
   全部静默失效，用户看到的是「播放完歌曲后单曲缓存页仍显示无缓存」。
2. **同一批数据被两个面各说各话**：信息页拆成「下载」行（只看下载记录 +
   音频缓存）与「缓存」行（四项缓存占用），下载弹层的歌词 / 封面行只认下载
   记录，而缓存页显示它们有缓存——用户看到「缓存页有、下载页没有」。
3. **状态判据与真实命中不一致**：单曲音频占用把半成品（`.part`）与 MIME
   边车（`.mime`）算作「有缓存」，而播放 / 转存只认完整文件；桌面端根本不写
   缓存，却和「没缓存」显示一致。

## 决策

1. **两档词表固定，全应用一致**：**已下载**（持久，可分享，清缓存不影响）>
   **已缓存**（易失，可离线播放，可转存）> **未下载**。取消「缓存副本」这种
   介于两者之间的说法（`downloadStatusCachedCopy` 退役）；缓存命中不再显示
   「已下载」。
2. **单一读取口**：`TrackLocalDataService.load(track)` 一次给出下载记录 +
   音频 / 歌词 / 封面 / 取链四项缓存占用 + 命中音质，页面只消费
   `TrackLocalData` / `LocalPartState`。页面与模块禁止各自拼缓存 key、禁止各写
   「算不算有」的判据（过去的两套口径正是分面的产物）。
3. **两个面合并为「本地数据」页**（信息页唯一入口，`showSecondaryPage`）：
   音质选择（命中缓存的音质标「已缓存」并预选）+ 音频两档状态与动作
   （下载 / 转存到本地文件夹 / 取消 / 分享导出 / 删除下载）+ 歌词 / 封面各自
   下载或转存 + 缓存占用四项（音频 / 歌词 / 封面 / 取链）逐项清理与全部清理。
   信息页只留一行副标题（两档状态 + 体积 / 音质）。
4. **缓存键唯一入口**：`SourceTrack.songId`（与 `TrackId.id` 同源，
   raw 取键 → 兜底「标题-歌手」）是平台内 id 的唯一出口；`SourceTrack.id`
   只是 `{sourceKey}:{songId}` 的包装。缓存文件名由
   `CacheService.audioCacheKeyForSource`（写入侧）与 `audioCacheKeyForTrack`
   （读取侧）产出，回归测试断言两侧同名。
5. **只认完整文件**：音频索引 / 单曲占用 / 命中探测排除 `.part` / `.predl` /
   `.mime`，半成品单独统计为「写入中」并如实展示；启动清扫中断残留半成品；
   旧命名（复合 id 时代）文件一次性清理（prefs 版本键，文件本来就命中不了）。
6. **桌面端也「听过就有缓存」**：播放侧不能边播边缓存的平台
   （`platformSupportsAudioCaching` 为假）由 `PlayingTrackCacheWriter` 起播后
   后台下载当前曲目字节（`platformSupportsAudioPrefetch`，IO 非 Web；
   `.predl` → 原子改名 → LRU），播放仍走网络，重播经 `LocalMediaLookup` 命中
   `file://`；与移动端 LockCaching 互斥（同一文件不双写），省流 / 开关 / 上限
   规则共用。

### 2026-10-25 修订：删除旧数据迁移

一次性迁移与旧数据兜底已删除，当前行为如下：

- **音频缓存**：不再执行旧命名迁移，也不再读写 `cache_audio_naming_version`
  prefs 版本键。旧命名（复合曲目 id 时代）文件不再自动扫描或清理，也无法被任何读取
  路径命中，留在磁盘上（只计入缓存目录总量）；新文件只按 `{sourceKey}_{songId}_{quality}`
  命名。
- **歌词缓存**：生产组合根仍用 `LyricsCache.appSupport()` 写
  `<appSupport>/lyrics_cache/{md5(trackId)}.json`，但旧版 `lyrics_cache_{trackId}`
  prefs 条目不再懒迁移，历史 `manual_lyrics_cache_*` 键也不再特殊处理（不读、
  不清）；目录不可用时仍回退 prefs。
- **下载**：旧下载根（应用支持目录 `downloads/`）的迁移逻辑与下载管理页的迁移
  入口已删除；管理页只保留 `.part` 清扫、孤儿文件回收与 Android 补发布。
  `DownloadRecordAssembler` 不再有 `relocated` 形态，只保留 `forAudioDownload` /
  `forPartialDownload` / `forLocalImport` / `republished`；本地导入（就地引用）
  既不迁移也不补发布。
- 上面「决策 5」、影响清单与「取舍」里关于旧命名清理、迁移的表述仅记录历史。

## 取舍

- **缓存命中仍会离线可播**（`LocalMediaLookup` 回退）与**转存不触网**保留 #22 的
  用户价值，只改呈现与词表：不把易失副本说成「已下载」。
- **代价是多一次目录列举 / prefs 读**：`load` 用一次 `audioCacheIndex` 列举
  完成「占用 + 命中音质」，不作 N 次文件探测。
- **桌面后台缓存会多一份流量**（播放 1x + 缓存下载 1x）：与移动端 LockCaching
  的边播边写同量级；省流开关、缓存开关、容量上限、LRU 全部照旧生效。
- **不迁移旧命名缓存文件**：旧文件永远无法被任何读取路径命中，属纯垃圾，
  清理比迁移划算（迁移还需要猜旧前缀规则）。
- **缓存不参与同步**（换设备即无），下载记录同步策略不变。

## 影响

- `lib/services/track_local_data_service.dart`（新，替代 `track_cache_service.dart`）
- `lib/pages/track_local_data_page.dart`（新，替代 `track_cache_page.dart` +
  `widgets/download_sheet.dart`）
- `lib/sources/source_track.dart`（`songId`）、`lib/data/mapping/track_mapper.dart`
- `lib/services/cache_service.dart`（键入口 / 完整文件口径 / 半成品清扫与迁移）、
  `lib/services/cache_types.dart`（半成品后缀常量 / seam `deleteWhere`）
- `lib/playback/local_playback_service.dart`、`playing_track_cache_writer.dart`、
  `audio_predownloader.dart`、`lib/services/audio_cache_platform.dart`
- `lib/widgets/track_info_view.dart`、`lib/widgets/labels/track_local_data_label.dart`、
  `lib/main.dart`（组合根）、l10n（en / zh）

## 2026-11-17 修订：本地歌曲缓存行改由设备本地缓存索引驱动（schema v4）

收藏页「本地歌曲」的缓存行原先由「播放历史 ∩ 完整音频缓存」推导：历史被
清空 / 单条删除 / 批量删除 / 同步墓碑删除后，缓存文件仍在磁盘，缓存行却从
列表消失。本次把「缓存行从哪来」与「播放历史」彻底解耦：

- **新增 drift 表 `local_cache_index`**（`schemaVersion = 4`，
  `from3To4` 建表；`(sourceKey, songId)` 唯一）：只存本机确认写完的曲目
  快照（展示字段 + `raw` JSON + `cachedAt`）。它没有同步版本三列、没有同步
  类别、不写同步日志，也不在 `MoliaDatabase.maxSyncVersion()` 的扫描范围；
  完整备份的类别集合同样不包含它。
- **只在缓存真正写完时写入**：移动端 `LockCachingAudioSource` 下载进度
  100% 且最终缓存文件存在（不是 `.part`）后上报；桌面 / 回退路径的
  `AudioPredownloader` 在任务完成后确认最终文件存在（`.predl` 已原子改名）
  才上报。当前曲目后台写入与下一首字节预取共用这一条完成口径；失败、取消、
  半成品都不写。播放历史写入 / 播放开始 / 同步应用历史都不写索引。
- **上限**：与播放历史同量级的 500 行，按 `cachedAt` 倒序裁剪；未播放过、
  仅由下一首预取写入的缓存也参与排序。
- **本地歌曲候选**：只读索引行，播放历史完全不参与；展示前仍做一次完整
  缓存目录扫描（LRU / 清缓存后行会消失），下载 / 导入记录优先去重并排在前。
- **写入路径只有两条**：缓存完成事件；用户手动「核对本地缓存」。播放历史
  写入 / 播放开始 / 同步应用历史都不写索引，也不再有任何启动或删除前的
  隐性扫描。
- **完成记录独立于当前曲目**：移动端缓存完成由 app 生命周期的
  `AudioCacheCompletionRecorder` 持有（完成 / 失败 / 超时 / app dispose 才
  清理），切歌 / 卸载旧源不取消监听——下载在切歌后才真正落成，仍会写索引。
- **手动核对本地缓存**：收藏页「本地歌曲」合集 ⋮ 菜单提供显式入口；当前
  播放历史只作为元数据候选，列出完整音频缓存，仅对确认存在缓存文件的曲目
  补索引行，同时清理已无缓存文件的索引行——目录列举失败时完全不动索引。
  历史为空时也允许执行（只做清理）。迁移本身不回填索引，也不从听歌统计
  回溯。
- **读取失败**：保留内存中已有行、按「已尝试」结束加载态，不把本地歌曲
  列表清空；首次装载显示加载态，避免先闪空态。
- **删除语义不变**：播放历史的清空 / 单条 / 批量 / 墓碑删除只动历史；音频
  缓存被清或 LRU 淘汰后，列表通过实时目录扫描过滤，索引行可留到下次手动
  核对清理。同步墓碑路径不触发本机核对。
- **旧版本 / 进程被杀**：旧缓存或丢失的完成事件在用户手动「核对本地缓存」
  后出现（或该曲重新缓存完成）；不再有启动 / 删除前的隐性扫描。
- **影响**：`lib/data/molia_database.dart`（v4 表 / 迁移）、
  `lib/data/local_cache_index_repository.dart`、
  `lib/services/local_cache_index_store.dart`、
  `lib/providers/local_songs_collection.dart`、`lib/playback/*`（完成信号 /
  recorder）、`lib/app/bootstrap/*`（组合根接线与首帧初始化）、
  `docs/architecture.md`。

### 2026-11-18 补丁：同一缓存文件单写者（issue #60）

验证上面这条链路时发现同一曲目的完整文件与约 942KB 的 `.part` 并存：缓存源
可以因为重播 / 播放失败原地重取 / 换队列后重播同一首而再次创建，而
`LockCachingAudioSource` 的半成品名固定为 `<cacheFile>.part`——第二个 writer
会截断同一文件、完成时各自 rename，最坏覆盖正在使用的有效缓存。约束收口为：

- `LocalPlaybackService` 用 `AudioCacheWriterRegistry` 按缓存文件路径登记在途
  writer：已有 writer 时本次直接流播（不写缓存），等在途 writer 落位后重播即
  命中 `file://`；所有权在 `completed`（完成 / 失败 / 超时取消）后释放。
- 创建缓存源前先探测落位状态：完整文件已在位时直接 `file://`，绝不再建 writer；
  同路径没有本进程 writer 时顺手清掉 `.part` 残留，否则
  `AudioCacheStore.hitPathForTrack` 会永远判定「还在写」，此后每次都绕开命中。
- 字节预取（`audio_predownload_io.dart`）按目标路径去重，并在改名落位前复查
  目标文件 / `.part`：播放侧已经接手同一文件时删掉自己的 `.predl`，不与
  `.part` 并存，也不覆盖刚写好的完整缓存。

## 2026-12-19 修订：稳定缓存身份、活跃租约与访问刷新

缓存文件命名由 `{sourceKey}_{songId}_{quality}` 收敛为
`ac_<sha256(json([sourceKey, songId]))>_<quality>`：曲目身份用完整 SHA-256 摘要
分组（质量作为可变体后缀，特殊字符 / 过长质量改用摘要后缀），写入、读取与按曲目
清理共用同一组入口，不再依赖 `String.hashCode` 或截断前缀。旧命名不迁移，旧文件
无法被任何读取路径命中（缓存是易失数据）。

新增 `CacheLeaseRegistry` 保护活跃缓存：播放缓存源、桌面预下载 / 当前曲目缓存写入
与下载命中拷贝在写入 / 拷贝前登记租约，完成 / 失败 / 取消后释放；分区清空、单曲
清理、半成品清扫与 LRU 淘汰跳过受保护文件并返回 `CacheDeleteResult`
（`skipped` / `protectedSkipped`），`protectAge` 只作兜底。缓存命中用于播放或下载
拷贝时刷新条目最近访问时间（同路径节流，可注入时钟，失败不阻塞），LRU 淘汰按真实
访问后的 mtime 执行。细节见 `docs/architecture.md` 与
`lib/services/cache_lease_registry.dart` / `lib/services/audio_cache_store.dart`。

## 2026-12-19 修订：下载事务与提交清单

下载音频任务收口到 `lib/services/download/download_transaction.dart`：音频、歌词、
翻译边车与封面先写同目录带任务唯一 token 的 `.part` 暂存（启动 `.part` 清扫可
识别），标签在暂存音频上嵌入；构建最终记录后用清单 journal（最终记录 + 暂存→最终
rename 对）作为提交点，提交段不可取消，按清单幂等 rename 后落库并清 marker。
提交段失败回滚已 rename 文件、暂存与 marker；回滚不完整时保留 marker 供启动恢复
补完 rename 再落库。旧平铺 `DownloadedTrack` marker 继续可读、可恢复；同 key 已有
音频记录仍只清 marker。公共目录发布移到落库之后，best-effort 成功才更新记录
`publicUri`，失败 / 取消不产生半记录，崩溃窗口由补发布回收。细节见
`docs/architecture.md` 与 `lib/services/download/download_transaction.dart`。


## 2026-12-19 修订：设备本地缓存目录与去单例接线

缓存目录与索引的事实源进一步收口，并移除运行期单例：

- **新增 drift 表 `cache_entries`**（`schemaVersion = 5`，`from4To5` 建表，
  快照 `drift_schemas/molia/drift_schema_v5.json`）：设备本地物理缓存条目
  （`partition` / `fileName` / `bytes` / `state = ready|writing` / `createdAt` /
  `lastAccessAt` + 可选 `sourceKey` / `songId` / `quality`，主键
  `(partition, fileName)`）。与 `local_cache_index` 同属本机派生数据：没有 sync
  版本三列、不写同步日志、不参与全库最大戳扫描与完整备份；迁移不回填。
- **窄端口与仓库**：`CacheCatalogPersistence`（领域端口）+ `CacheCatalogEntry`
  （领域模型）+ `CacheCatalogRepository`（drift 实现）+ `CacheCatalog`
  （内存视图 / 写串行 / 分区对账替换）。`AudioCacheStore` / `CacheService` 可注入
  `CacheCatalog`；未注入的无 DB 单测保留目录列举兼容路径，生产组合根必须注入
  drift 仓库。
- **目录作为音频缓存主查询来源**：`audioCacheIndex` / `usageForTrack` /
  `cachedQualities` / `TrackLocalDataService.loadMany` / 本地歌曲缓存行只读
  catalog 的 `ready` 条目，不再每次全目录列举。写者启动登记 `writing` 半成品
  条目，完成事件在文件原子落位后转 `ready`（记录字节数与曲目身份），失败 /
  取消 / 超时清除 `writing`；启动首帧后清扫半成品并做一次低优先级对账（登记
  旧版本完整文件、外部删文件缺失自愈、提升状态滞后的 writing 并移除崩溃遗留
  writing），手动「核对本地缓存」也先对账目录。只有完整文件计入缓存占用 /
  命中音质，半成品与 `.mime` 边车按 `writing` 单独统计。
- **`LocalCacheIndexStore` 保留展示元数据快照**：仍是本机确认写完曲目的展示
  快照（失败保留已有行、加载态、500 行上限、手动核对语义不变），但成员判定
  与对账改由注入的 `CacheCatalog`（或缓存服务返回的目录索引）提供，不再自己
  依赖目录扫描；`LocalSongsCollection` 消费同一目录查询结果，避免双事实源。
- **移除 `CacheService.instance` / `attachLyricsCache` 与
  `ArtworkCache.instance`**：`buildLocalDataStack` 构造唯一 `CacheService`
  （显式注入 `LyricsCache.appSupport()`、drift 缓存目录、存储与设置）与唯一
  `ArtworkCache`（共享同一 `CacheService`、注入省流网关），经
  `LocalDataStack` / `AppRuntime` 显式注入 `LyricsService`、`DownloadService`、
  `LocalMediaLookup`、`CacheAudioPredownloader`、`LocalPlaybackChain`、
  `TrackLocalDataService`、`CoverImageFetcher`、`ArtworkPaletteService`、
  `PlaybackObserver` 与系统媒体会话；UI 通过
  `cacheServiceProvider` / `artworkCacheProvider` 消费同一实例。构造函数不再
  以 `.instance` 作缺省值，测试显式构造或注入临时 / 内存实例；封面管理器、
  ImageProvider 快捷入口与系统媒体会话封面本地化全部改为显式传入依赖。
- **影响**：`lib/data/molia_database.dart`（v5 表 / 迁移）、
  `lib/data/cache_catalog_repository.dart`、`lib/domain/models/cache_catalog.dart`、
  `lib/domain/ports/cache_catalog.dart`、`lib/services/cache_catalog.dart`、
  `lib/services/audio_cache_store.dart`、`lib/services/cache_service.dart`、
  `lib/services/local_cache_index_store.dart`、`lib/playback/*`、
  `lib/services/artwork/*`、`lib/services/covers/*`、`lib/services/artwork_palette_service.dart`、
  `lib/app/bootstrap/*`、`lib/providers/app_providers.dart`、`docs/architecture.md`。

## 2026-12-19 修订：下载任务意图设备本地持久化（schema v6）

下载任务队列不再「重启即清空」，但仍**不做断点续传**：只持久化任务意图与
曲目自包含快照，不保存取链得到的 http 签名直链与字节偏移（平台直链通常短期
有效，恢复时重新取链）。它与 `local_cache_index` / `cache_entries` 同属设备
本地派生数据，不参与跨设备同步、同步日志、全库最大戳扫描与完整备份：

- **新增 drift 表 `download_tasks`**（`schemaVersion = 6`，`from5To6` 建表，
  快照 `drift_schemas/molia/drift_schema_v6.json`）：`key` 主键、`kind`、
  `trackJson`（曲目展示字段 + 原始 `payload` 的 JSON 文本）、`quality`、
  `includeLyrics` / `includeCover`、`status`（`queued` / `running` / `paused` /
  `failed`）、`updatedAt`；迁移不回填。
- **窄端口与实现**：`DownloadTaskIntent`（领域模型）+
  `DownloadTaskStore`（领域端口：`loadAll` / `upsert` / `remove`）+
  `DownloadTasksRepository`（drift 实现，逐行解码、损坏行跳过）+
  `DownloadTaskWriter`（异步串行写、失败只记日志不阻断下载）+
  `DownloadTaskRestore`（启动读回）。`DownloadService` 构造可注入
  `DownloadTaskStore`（生产由 `local_data_stack.dart` 注入 drift 仓库；
  测试用 `InMemoryDownloadTaskStore`），队列可注入并发配置
  `DownloadConcurrencyConfig`（默认音频 1 / 分项 2，同曲目互斥）。
- **状态机**：入队写 `queued`、开始写 `running`、音频失败保留写 `failed`；
  完成 / 取消 / 手动移除删行。冷启动在记录加载成功后读回任务意图，**一律
  恢复为 `paused`**（不自动取链 / 不消耗流量），`DownloadTaskGroups.paused`
  与管理页任务区展示「已暂停」+ 恢复 / 移除；用户恢复才重新入队并重新取链。
  损坏行、错误键、本地曲目与记录已有对应内容等失效行跳过并清理。
- **影响**：`lib/data/molia_database.dart`（v6 表 / 迁移）、
  `lib/domain/models/download_task_intent.dart`、`lib/domain/ports/download_task_store.dart`、
  `lib/data/download_tasks_repository.dart`、`lib/services/download/download_task_persistence.dart`、
  `lib/services/download/download_task_restore.dart`、`lib/services/download/download_queue.dart`、
  `lib/services/download/download_service.dart`、`lib/services/download/download_manager.dart`、
  `lib/pages/downloads_manage_page.dart`、`lib/l10n/app_{en,zh}.arb`、
  `lib/app/bootstrap/local_data_stack.dart`、`docs/architecture.md`。

## 2026-12-31 修订：删除旧目录 / 旧歌词 prefs / 旧 journal 兼容

beta 阶段不兼容历史数据，以下兼容负担已删除：

- **Windows 旧 Roaming 数据目录**：删除 `app_data_directory.dart` 中的
  `legacyAppDataDirectory` / `hasSeparateLegacyDirectory` / 数据库与缓存迁移
  helper；`appDataDirectory()` 只解析当前目录（Windows LocalAppData，其余平台
  应用支持目录），不再回退旧目录。主库、自定义封面、LX 脚本、下载 journal 与
  启动缓存迁移均不再复制 / 回退旧 Roaming 目录，直接走当前路径；旧目录保留
  在磁盘上但不读、不迁移、不清理。
- **旧歌词 prefs**：删除启动时 `cleanupLegacyPreferences` 步骤与
  `LyricsCache.cleanupLegacyPreferences`；文件后端与 prefs 回退读取路径保留，
  文件模式下旧 `lyrics_cache_*` prefs 键不读也不清。
- **下载 journal**：只保留清单格式（`record` + `renames`）；旧平铺
  `DownloadedTrack` marker 不再读取（按损坏 marker 清理），恢复流程只按清单
  补完 rename 后落库。
- 上文 2026-10-25 / 2026-12-19 修订中关于旧目录复制、旧歌词预清理、旧平铺
  marker 兼容的表述仅记录历史。

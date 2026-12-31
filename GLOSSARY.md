# GLOSSARY

本仓库的领域词汇表：架构评审、模块命名与代码注释以此为共享语言。新增术语在落地时登记，避免同义多词。

## 曲目与平台对象

- **Raw track（平台 raw 曲目）** — `SourceTrack.raw` / `Track.payload` 承载的平台原始对象（LX `musicInfo` 约定：songmid / hash / copyrightId / qualitys ...）。取链 / 歌词 / 封面请求必须原样回传；只允许「只增不删」地补齐规范 id 字段。
- **Raw track module（raw 约定模块）** — `lib/sources/raw_track.dart`：平台 raw 的 id 取键（`rawIdOf` / `platformRawIdOf`）、规范字段补齐（`withCanonicalId`）与音质解析（`qualitiesFromRaw`）的唯一实现。`SourceTrack.id`、`TrackId`、收藏 / 列表 `songId`、`.lxmc` 导入与发现曲目映射共用它。
- **Canonical id field（规范 id 字段）** — 各平台取链脚本读取的 id 键：wy / tx / kw → `songmid`，kg → `hash`，mg → `copyrightId`，qs → `track_id`（内置解析同时保留原始 `id`）。`.lxmc` 导入的 raw 缺少该字段时由 raw track module 补齐。
- **Artist ref（歌手引用）** — raw 的项目内部字段 `_artists`（`[{'name','id'}]`，与 `_types` / `_interval` 同约定：内置平台解析时增补、LX 字段只增不删）：平台内歌手 id 与曲目 payload 同体系（kw `allartistid` / `ARTISTID`（多歌手按 `&` 与名字同序）/ kg `Singers[].id` / tx `singer[].mid` / wy `ar[].id` / mg `singerList[].id`）。唯一读取入口 `raw_track.dart::artistsFromRaw`，由 `track_mapper` 填进 `Track.artists[].id`；UI 只读 `Track.artists`（不读 payload），据此把歌手名做成歌手页链接。脚本扩展源 / 旧数据没有该字段 → 歌手入口按只读降级。
- **Artist label（歌手标签）** — `Track.artistLabel` / `primaryArtistName`（`lib/domain/models/track.dart`）：展示与持久化的唯一歌手文本口径（过滤空名后 `, ` 连接、全空返回空串；领域层不放英文兜底，UI 兜底走 l10n `unknownArtist`）。脚本回传 `SourceTrack.artist` 的 `/` 拼接是 track_mapper 的搜索键口径，不属此列。
- **Platform id（平台 id）** — 不带平台前缀的单曲标识；[`SourceTrack.id`] 为其加上 `sourceKey:` 前缀。`rawIdOf`（通用优先级）与 `platformRawIdOf`（`.lxmc` 导出的平台优先顺序）是它的两个取键入口。
- **Source preferences（渠道偏好模块）** — `lib/sources/source_preferences.dart`：渠道偏好（音质 / 顺序 / 停用）的状态与持久化唯一实现（写失败吞错收拢为统一策略），`settings_registry` 的 reload 由模块自绑；`SourceManager` 保留同名方法委托并向 UI 转发通知。
- **Builtin transport（内置传输模块）** — `lib/sources/builtin/builtin_transport.dart`：内置平台（六个音乐平台 + B 站）搜索 / 发现 / 评论 / 取链共用的 HTTP 入口（客户端可注入、统一请求头/超时、响应级重试 `retryIf`、JSON 解码与 `cached` 结果缓存）。传输实例由组合根构造一次并注入 `SourceManager`，再随渠道适配器 / 发现 / 歌词来源下传（适配器首参即 `BuiltinTransport`）；测试各自构造实例覆盖 fetch 路径，不再改写进程级静态变量，也没有 `retryDelay` 全局钩子（退避通过实例 `retryDelay` 或 `runBuiltinAttempts(delay:)` 传入，测试用 `test/support/transport_test_support.dart`）。HTTP 重试预算统一为 `BuiltinTransport.defaultRetries`（发现端点的业务级预算见 Builtin retry attempts），结果缓存统一为 `defaultCacheTtl`（5 分钟，single-flight + LRU + TTL），发现适配器不再各自持有静态 `RequestCache`。
- **Song channel declaration（渠道自述）** — `lib/sources/builtin/channel/{key}_channel.dart`：每个内置渠道一个声明文件，自己给出身份（key / 展示名）与类型化能力族实现（搜索 / 原生取链 / 原生取词 / 原生取图 / 歌词搜索 / 评论 / 专辑 / 歌手 / 发现）。**字段即能力**：适配器为 null 表示渠道没有这项能力，不另写布尔表；平台展示事实（曲目页 `pageUrl` / 专辑 id `albumId`）同样在这里声明，`track_mapper` 不按 key 分支；新增渠道 = 一个声明文件 + 注册表一行。
- **Song channel registry（渠道注册表）** — `lib/sources/builtin/channel/channels.dart::SongChannels`：只按规范顺序聚合渠道自述（`tx → wy → kg → kw → mg → qs → bili`）并派生 `byKey` / `keys` / `musicKeys` / `displayName` / `isSupported`。facade（搜索 / 专辑 / 歌手 / 评论 / 歌词搜索 / 取词 / 取图 / 发现）只查这份表；能力位与路由门由 **Source profile** 从渠道自述派生，UI 不认平台 key。B 站只声明搜索 / 原生取链 / 评论 / 歌手 / 发现（无专辑、无按歌词搜歌）。
- **Source profile（音源画像）** — `lib/sources/source_profiles.dart`：把内置注册表、激活脚本声明、any-listen 可用性与渠道偏好（停用 / 顺序）合成每个 key 一份不可变 `SourceProfile`（key / 展示名 / kind / enabled / discoverable / `SourceCapabilities`）。`SourceProfiles.build` 是唯一组合点，`channels` / `searchable` / `forKey` 是一轮快照；`SourceManager` 的渠道、能力位，`SourceRouteExecutor` 的搜索 / 评论 / 专辑 / 歌手 / 歌词搜索路由，`SourceRegistryImpl` 与 `SourcesProvider` 读同一份，不再各自推导。搜索能力 = 搜索适配器存在且（原生取链或脚本可取链）；歌词 / 封面 = 注册表适配器或脚本对应 action；停用项仍进 `channels`（可重新启用）但不进 `searchable`。内置 key 的脚本声明只补能力，不生成第二个同名 LX 源；未知 key 返回 null。快照同时持有本轮消费的脚本声明（`declarations`），路由不再另收一份 map。
- **Source routing（能力路由）** — `lib/sources/source_routing.dart::SourceRouting`：`SourceManager` / `SourceRouteExecutor` 唯一的路由决策点（key × 搜索 / 取链 / 歌词 / 封面 / 评论 / 专辑 / 歌手 / 歌词搜索 → `BuiltinSourceRoute` / `ScriptSourceRoute` / `AnyListenSourceRoute` / `UnavailableSourceRoute`）。输入只有 **Source profile** 与激活脚本声明，规则不按平台 key 分支；歌词 / 封面按「脚本优先 + 渠道原生回退」给出多条路线，其余单路线。执行方按路线类型执行，不再写 any-listen / `SongChannels` / 脚本声明分支；`ScriptSourceRoute` 自带搜索 action（`musicSearch` / `search`），执行方不读声明自行判定。取链在「内置画像 + 脚本尚未激活」时会补一次激活后重新路由（搜索 / 歌词 / 封面不触发内置脚本激活）；`available` 是画像门的同源答案，any-listen 路线允许 false 由适配器裁决。能力位与路线同源，新增渠道只改自己的声明文件。
- **Source route executor（音源路线执行器）** — `lib/sources/source_route_executor.dart::SourceRouteExecutor`：搜索 / 取链 / 歌词 / 封面 / 评论 / 专辑 / 歌手 / 歌词搜索的唯一执行入口。不持有画像 / 路由状态，只持有由管理器转交清理的内置取词 / 取图缓存；依赖由 `SourceManager` 构造注入：画像快照提供方（每次重建，不缓存）、脚本惰性激活回调（激活状态与限流仍在管理器）、引擎 / any-listen 适配器 / 内置传输 / 渠道偏好；内置原生取词 / 取图派发首次使用时按共享传输创建（缓存随执行器生命周期，管理器转发清理入口）。`SourceManager` 只保留脚本仓库 / 引擎 / 偏好 / any-listen 配置的生命周期与画像 facade，能力方法逐条委托；路线顺序、`SourceFailure` 归一化、headers 透传与 B 站账号边界保持原语义。
- **Source descriptor（渠道描述）** — `lib/domain/models/source.dart::SourceDescriptor`：渠道的唯一形状（key / displayName / kind / `SourceCapabilities` / enabled / discoverable / order），由 `SourceProfile.toDescriptor` 投影一次；`SourceManager.channels` / `searchableSources`、`SourceRegistry.descriptors`、`SearchProvider.sourceChannels`、`SourcesProvider.channels` 与资料页渠道选择共用它。旧的 `SourceEntry` / `SourceOption` 双胞胎已删除，调用方不再按场景挑选渠道类型。
- **Builtin retry attempts（内置尝试循环）** — `builtin_transport.dart::runBuiltinAttempts` + `BuiltinRetryBudget`：`attempt` 返回 null 表示本次失败、未达上限继续；抛异常直接上抛，耗尽抛 `StateError`；退避与传输层同一条策略（显式 `delay:` → 默认 `retryBackoff`，无全局钩子）。`cachedRetry` 与无缓存的发现端点共用这一循环，`discover` / `leaderboard` / `wyLeaderboard` 预算集中命名，平台文件不再各写 3/4/6。
- **Discover call runner（发现端点执行器）** — `lib/sources/builtin/discover_runner.dart`：`DiscoverCall`（`DiscoverRequestCall` 一次请求 + 无效判定 + 解析 / `DiscoverAttemptCall` 多步尝试）与 `runDiscoverCall` 是发现端点的唯一执行入口；有稳定 key 走 `BuiltinTransport.cachedRetry`（single-flight，成功才缓存），没有 key 走 `runBuiltinAttempts`。平台文件只保留 URL / 参数 / parser 与端点自己的缓存键，不再各自拼 `cachedRetry` 形状。
- **Builtin search runner（内置检索 runner）** — `lib/sources/builtin/builtin_search_runner.dart`：内置平台搜索的执行骨架（`runBuiltinSearch`）与策略的唯一实现——重试预算、分页推断、失败归一；五个音乐平台走它，平台变体面（请求方式/URL/body、响应级重试判定、业务码判定、列表路径与解析）收进 `BuiltinSearchCall`，各平台文件只剩字面量与 parser。B 站搜索走 **Bili client**（会话 / WBI / ADR-0014 的 any-failure 刷新），与 runner 共用 `SourceSearchResult` 的 empty / failed 语义。结果语义分界：**平台返回空** = 正常结果（tracks 空、failure 空）；**业务拒绝 / 传输失败** = `SourceSearchResult.failed`（`SourceSearchResult.failure`，不抛异常，UI 收口前只读 tracks）。内置平台「可搜索」判定唯一来源是 **Source profile**（channels 候选 / 能力位 / 搜索路由共用）。
- **Bilibili source（B 站音源 `bili`）** — `lib/sources/builtin/bili_*.dart`：第七个内置渠道（展示名「哔哩哔哩」，默认启用）。`bili_api.dart` 维护匿名会话：`/x/frontend/finger/spi` 取 buvid3/4、`nav` 取 WBI 密钥（1 小时缓存 + single-flight）；`bili_client.dart` 是请求生命周期的唯一实现（WBI 签名、匿名 vs 会话头、业务码口径、风控刷新；搜索按 ADR-0014 任何失败刷新一次）。能力：全站视频搜索、原生取链（分 P cid → WBI playurl → dash 音频 192k/128k/64k）、CC/AI 字幕歌词（**需 B 站扫码登录**，见 ADR-0016）、视频评论、UP 主页、B 站音乐榜 / 热搜、公开收藏夹导入。边界：无专辑、无按歌词搜歌、无 Molia 账号系统、无大会员高音质、不浏览 / 搜索歌单、私密收藏夹不可导入（见 ADR-0014 / ADR-0016）。
- **Qishui source（汽水音乐 `qs`）** — `lib/sources/builtin/qs_*.dart` + `channel/qs_channel.dart`：汽水音乐渠道（展示名「汽水音乐」）。匿名端点分三类：PC 接口（`/luna/search/{track,artist,playlist}`、`/luna/pc/comments`、`/luna/playlist/detail`，`LunaPC` UA + 完整设备参数）、App 接口（`POST /luna/discover/mix`）、分享页 SSR（`www.qishui.com/share/{track,album,artist,playlist}` 的 `_ROUTER_DATA`，专辑 / 歌手 / 歌单详情只走这里）。能力：搜索、歌手搜索与热门作品页、专辑、评论（平台只有一个序；「热门」按本页点赞排序）、KRC 逐字歌词、封面、推荐歌单 / 分类 / 歌单搜索详情。**取链由 LX 脚本提供**：匿名接口对会员曲目只给 30 秒试听流，渠道声明里没有 `resolve`；没有匿名榜单目录、热搜词与按歌词搜歌。平台会概率性返回 `200` + 空 body，`QsApi` 按重试预算重试，正常空结果（`extra.empty_search`）仍是「平台返回空」。
- **Bili account（B 站账号）** — `BiliAccountService`（`lib/services/bili_account_service.dart`）+ `BiliQrLogin`（`lib/sources/builtin/bili_login.dart`）+ **Bili session** `BiliSession`（`lib/sources/builtin/bili_session.dart`）：官方扫码登录，Cookie 存 `kBiliAccountCookie`（凭证类别 + 本机凭据库，**默认随跨设备同步；完整备份默认包含全部凭证**；退出登录的清空也会同步）。`BiliSession` 是 Cookie / 账号 / 就绪 Future 的唯一持有者；账号服务只保留 UI 状态（登录态 / 过期 / 持久化标记）并通过同一会话读写，`BiliClient` / `BiliLyric` 接受注入的会话（默认 `BiliSession.shared`）；账号请求与字幕取词都先 await `ready` 再读 Cookie，过期标记也由会话持有。只用于 B 站字幕（`/x/player/wbi/v2` + `accountSession`）与账号资料（nav + `account`）；播放直链、搜索、评论、字幕 CDN 保持匿名。登录成功清 `bili:` 原生取词缓存并强刷当前 B 站歌词；手动选择的歌词不被覆盖。凭据存本机凭据库（明文 SQLite，见 ADR-0016 修订），启动时读取；读取失败按匿名会话降级，不阻断播放。
- **Bili client（B 站请求客户端）** — `lib/sources/builtin/bili_client.dart`：B 站端点请求生命周期的唯一实现——URL / WBI 签名 / 匿名 vs 会话头 / 账号 Cookie（仅 `account` / `accountSession` 两种鉴权口径，播放 / 搜索 / 评论绝不带，Cookie 来自注入的 `BiliSession`）/ 业务码口径（`standard` / `favorites` / `none`）/ 刷新口径（`riskOnly` 默认，仅风控刷新；搜索与 UP 搜索 `anyFailure`，任何失败刷新一次）/ 空响应与非 JSON 归一为 `SourceFailure`。`BiliApi` 仍是匿名访问会话（buvid + WBI 密钥，类型 `BiliAnonSession`）的唯一来源；业务文件只拼参数与解析 `data`，不再各自判断 code / 带 Cookie / 刷新。
- **Bilibili raw id（B 站取链 id）** — `bvid`（`BV...`）优先、`aid`（av 号）兜底：`raw_track.dart` 的通用 id 优先级把 `bvid` 放在最前，`_platformIdFields['bili'] = ['bvid','aid','id']`，且不登记 `_canonicalIdFields['bili']`（B 站不靠 LX 脚本取链）。raw 原样保留 `cid`（首个分 P，取链与字幕共用）与 `source:'bili'`；`bvid` / `aid` 都缺失的条目不可播放（收藏夹里的番剧 / 课程在映射时过滤）。
- **LX engine bridge（LX 引擎桥）** — `lib/sources/lx/lx_engine_native.dart`：脚本 isolate 与宿主的唯一通道。投递用 JSInvokable 值直投（`__lxDeliver` / `__lxSetup`，不再把消息拼成 JS 源码 evaluate）；HTTP 响应只下行原文 `raw`，`body` 由 prelude 在 JS 侧还原；任务泵按活动状态自适应（有在途 25ms / 空闲 250ms）；调用超时先探活（`ping`/`pong`，有在途 HTTP 时按脚本声明的超时延长预算），只有无应答才重启——单请求超时抛 `LxEngineTimeoutException` 只失败该请求，`LxEngineSupervisor` 对连续超时熔断（默认 3 次 → `failed` + `failureReason`，成功一次清零）。`failed` 不是永久终态：冷却 60s 后下一次请求半开恢复（重放同一脚本、并发 single-flight、失败重置冷却），`retryNow` 绕过冷却立即尝试；`SourceManager` 对启动激活失败按 5s / 20s 延迟重试，脚本源首次使用时惰性补激活（用户主动停用不触发），引擎 `failed` 时只有网络变化事件会触发 `retryEngine`。

## 错误模型

- **Failure boundary（失败归一化边界）** — `lib/domain/models/failure.dart` 的
  `SourceFailure` 是跨层错误契约：sources 适配器在边界把结构化异常转换一次
  （any-listen：`AnyListenException.toSourceFailure()` 保留 unauthorized 等语义；
  内置传输：`SourceFailure.from` 按类型名识别 `BuiltinHttpException`），
  providers/UI 只消费 kind / l10nKey / retryable，不再逐层重包装。
- **Diagnostic check（诊断检查项）** — `lib/domain/models/diagnostics.dart` 的
  `DiagnosticCheckResult`：一次分层自检的单条结果，含稳定 `DiagnosticCheckId`、
  `DiagnosticCheckGroup`（app / sources / playback / storage / sync）、状态
  （ok / warning / failed / skipped）、耗时、可选渠道标识与稳定短值（版本号 / 后端名 /
  表版本等，由检查实现脱敏）。失败只带 `FailureKind` / l10nKey / retryable，不持有
  原始异常、响应正文、URL、请求头或 Cookie；结论文案与可逆动作由页面按 id × 状态映射，
  分组与排序是只读记录上的纯函数投影。
- **Diagnostic run（诊断运行）** — `lib/domain/models/diagnostics.dart` 的
  `DiagnosticCheckRun`：用户手动触发的一轮分层自检，含固定顺序的结果 + 起止时间 +
  是否取消；同一时间只跑一轮，取消保留已完成结果，运行中项的 `skipped` 表示本轮
  未执行。打开页面不自动跑、不做后台轮询；运行只产生内存快照，不负责导出、写日志
  或上传。
- **Diagnostic issue group（问题组）** — `DiagnosticIssueGroup` + `groupDiagnosticFailures`：
  最近失败记录按「同渠道 + 同失败类别」聚合的只读投影（次数、首次 / 最近时间、渠道
  展示名、l10nKey、可重试性；组内描述取最近一条，渠道改名不重写历史）。页面与报告
  只展示组，展开才看单次记录；聚合不改写缓冲，也不新增持久化。
- **Diagnostic attention item（待处理项）** — `DiagnosticAttentionItem` +
  `buildDiagnosticAttentionItems`（`lib/providers/diagnostics/diagnostics_view_models.dart`）：
  问题排查首屏「需要处理」的只读纯投影。只收失败 / 警告检查行；同渠道 + 同失败类别
  的检查与最近问题合并为一条并保留次数与最近时间，未合并的最近问题单列；正常 / 跳过
  项只进「全部检查结果」只读列表。每条只给一个按类型映射的建议操作（打开音源 / 账号 /
  同步 / 通知设置、重启音源引擎或查看日志），详情也只保留这个主操作，不提供全量重跑
  或复制详情。
- **Diagnostic report（诊断报告）** — `lib/services/diagnostics/diagnostics_bundle.dart`
  组装的纯文本报告（环境、自检结论、问题组、数据库计数、会话运行时长、本次取链
  `Resolve metrics` 与日志尾部），`diagnostics_export.dart` 在后台 isolate 读取 /
  脱敏 / 生成字节。默认只落本机；预览 / 复制 / 保存 / 分享三档共用同一组装实现与脱敏：
  预览 64 KB、复制 128 KB（只含结论、问题组与日志末尾）、保存 / 分享沿用 20MB 硬上限；
  三档与「在 GitHub 反馈问题」（先复制 128 KB 报告，正文不进 URL）统一从诊断页的导出
  弹层发起。报告是快照，不是实时视图，永不自动上传。
- **Session marker（运行标记）** — `DiagnosticSessionInfo` / `DiagnosticSessionPhase`
  （`lib/domain/models/diagnostics.dart`，状态由 `lib/services/diagnostics/` 落盘）：
  启动与前后台切换记录最后可见阶段（前台 / 后台 / 已正常关闭）；下次启动读到上次
  仍停在前台时，状态摘要与诊断报告给出「上次可能异常退出」并指向日志尾部（后台被
  系统回收不算异常）。只存时间、版本与阶段，不同步、不含设备名 / 账号 / 使用行为，
  不构成遥测。
- **Diagnostic log entry（诊断日志条目）** — `DiagnosticLogEntry`：轮转日志里的一条
  记录（时间 / 级别 / logger / 已脱敏正文与续行），落盘前由 `redactSecrets` 处理
  （格式由日志 sink 固定）。日志查看器与诊断报告共用同一有界尾部读取路径，查看器
  只做级别 / 文本筛选，不改写磁盘；条目不是结构化事件，不承担统计或同步。
- **Playback attempt（播放恢复尝试）** — `PlaybackAttempt` / `PlaybackAttemptPhase`：
  恢复链里的一次阶段记录（失效取链缓存 → 原地重取 → 整首重试 → 自动换源），只作为
  诊断字段进入播放检查详情与问题记录，用来区分链路第几步失败；不改变恢复策略，
  也不是统计口径的 **Play event**（一次实际播放），两者名称不互用。

## 播放

- **Playback snapshot（播放快照）** — `lib/domain/models/playback.dart`：UI 播放状态的唯一形状
  （`current/previous/next/upNext/context/mode/isPlaying/...`）。`PlaybackProvider.snapshot`
  读 `PlaybackSessionCoordinator.displaySnapshot`：真实播放来自 facade，冷启动恢复态由
  协调者构造覆盖快照（唯一构造点）；历史兼容 map 形状已删除。协调者同时持有只反映
  真实播放的 `liveSnapshot` / `livePosition` 投影（恢复态下为空），供定时关闭、失败
  恢复、默认播放模式使用——消费方不再自己判断「恢复态还是 live」。
- **Playback error recovery（播放失败恢复）** — `lib/playback/playback_error_recovery.dart`：
  播放失败后的唯一策略模块：失效该曲目取链缓存 → 原地重取（保留进度）→ 同一曲目
  key 再整首重试一次 → 仍失败则自动换源。写入只经 `PlaybackCommandPort`
  （`reloadCurrentStream` / `playQueueIndex` / `replaceQueueTrack`），阶段路由与
  「返回前已提交」仍在 `PlaybackSessionCoordinator`；`PlaybackProvider` 只把失败
  快照转发进来，并按命令结果通知 UI。切音质是一次新的取链动作，`resetRetryGuard`
  重新允许整条恢复链。
- **Playback stream headers（流请求头契约）** — `lib/domain/ports/music_source.dart::PlayableStream`：取链返回 `uri + headers + expiresIn`，`headers` 是**全路径契约**，不是取链层的局部细节。`SourceManagerMusicSource.resolve` / `CatalogService.resolve` 原样保留，`LocalPlaybackService` 同时传给 `AudioSource.uri` 与 `LockCachingAudioSource`，`NextTrackPreloader` / `AudioPredownloader` / 桌面 `PlayingTrackCacheWriter` / 下载复用同一份；任一处丢掉 headers（B 站直链需要 `Referer` + 浏览器 UA）都会变成 403 / 播放失败。新增取链实现时先看这条。
- **Play mode（播放模式）** — `lib/domain/models/play_mode.dart`：列表循环（队尾回队首）、
  顺序播放（播完即停）、单曲循环、随机播放；`PlayMode.next` 是按钮与系统媒体动作
  的循环切换顺序，持久化按枚举 `name`。界面图标 / 语义标签的唯一映射是
  `PlayModeTransportPresentation`（`lib/widgets/playback_transport.dart`）。
  `lib/playback/queue_navigation.dart` 统一
  线性队列的下一首 / 上一首与列表循环的回绕口径。
- **Played order（播放顺序）** — `lib/playback/playback_order.dart`：实际播放过的队列下标栈
  （最近在后、上限 100、`popPrevious` 供上一首消费）。驱动 `PlaybackSnapshot.previous`
  与 `previousOfPrevious` 语义（最近一首 / 次近一首 → 队列前一位链）；与播放页队列视图的
  `upNext`（队列顺序）是两回事。
- **Queue projection（队列投影）** — `lib/playback/queue_projection.dart`：
  `projectQueue` 是 `next` / `previous` / `previousOfPrevious` / `upNext` /
  `upNextIndices` 的唯一实现，`LocalPlaybackService` 与恢复态共用；`upNextIndices`
  是队列面板行的真实队列下标（shuffle / 列表循环回绕时与面板行号不同，队列编辑
  必须用它）。调用方没有洗牌排列 / 播放顺序栈时仍可传空 `QueueOrder`：shuffle 的
  `next` 为 null、`upNext` 为空（不拿下标近似），`previous` / `previousOfPrevious`
  按队列前一位依次回退。恢复态由 `PlaybackSessionCoordinator` 装载时生成一份
  会话内本轮洗牌顺序（当前曲目置首、不落盘）并传入，因此恢复态 shuffle 的
  next / upNext 与恢复播放共用同一顺序；每次冷启动仍是新的一轮。
- **Resolved next（下一首解析）** — `PlaybackSnapshot.next`：后端按当前模式解析的下一首
  （shuffle 在单曲内稳定，切歌/切模式重抽）；peek（展示）与 commit（执行）两个语义
  在服务内显式分开（`queueProjection` / `_commitNextIndex`），轮末重洗只发生在 commit。
- **Previous（上一首）** — `PlaybackSnapshot.previous`：可展示的上一首（播放顺序最近一首
  的非破坏性 peek → 队列前一位；无 / 与当前同 id 为 null，队首的「重播当前」不算）。
  封面左槽与切歌会话只读它，不再各自解析。
- **Previous of previous（再上一首）** — `PlaybackSnapshot.previousOfPrevious`：
  播放顺序栈次近一首 → 「上一首」的队列前一位；`previous` 为空时恒为空。
  封面左槽向后拖动时提前渲染源侧新身份（与前进方向的 `upNext[1]` 对称），
  不按队列下标猜播放历史。
- **Playback engine（播放引擎）** — `lib/data/playback/playback_engine.dart`：
  `PlaybackFacade` 的唯一实现，直接把 `LocalPlaybackService` 的队列 / 播放态映射为
  `PlaybackSnapshot`（低频，值变才发）与独立 `position` 通道（≥250ms 去重）；命令、
  快照映射与进度拆分只在这里各实现一次。旧的 `PlaybackBackend` /
  `DefaultPlaybackFacade` 两层纯转发与 `BackendSnapshot` 双形状已删除。
- **Playback session coordinator（播放会话模块）** — `lib/playback/playback_session_coordinator.dart`：
  恢复态（冷启动未起播）与真实播放（live）之间的唯一交接点，也是
  `PlaybackSessionStore` 的唯一写者。三阶段状态机 `idle → restored → live`（装载进恢复态，
  facade 有当前曲目即接管为 live，停止播放 / 关闭恢复开关回 idle）；命令按阶段路由
  （provider 不再分叉，只消费 `PlaybackCommandOutcome` 的变化域）。**读面也归它**：
  `displaySnapshot` / `position` 是恢复态感知的展示投影（恢复态返回保存的曲目与进度，
  接管后透传 facade），`liveSnapshot` / `liveSnapshotChannel` / `livePosition` 只反映
  真实播放（恢复态为空）。UI 读展示面，定时关闭 / 失败恢复 / 默认播放模式读 live 面。
  落盘口径收在一处：整份会话（曲目切换 / 暂停 / `flushSession` 强制）、轻量进度键
  （`savePosition`，前台 1s / 后台 15s 节流，满 1min 整份刷新）、`clear`，串行化由 store 的
  `pendingWrite` 承担。改变会话的命令（暂停 / seek / 切歌 / 模式 / 停止 / 换源）返回前
  等 `pendingWrite`（「已提交」语义），live seek 强制整份落盘。系统媒体会话与 UI
  共用 `PlaybackCommandPort`（`lib/playback/playback_commands.dart`，唯一实现是协调者）：
  handler 只把通知 / 耳机键动作翻译成命令，恢复态回落（切歌 / 队列跳转）、阶段路由与
  落盘时机都在命令面，handler 不再直写服务、也不再持有第二个落盘回调。provider
  的失败恢复写入也走同一条命令面：播放失败的原地重取走 `reloadCurrentStream`、
  整首重试走 `playQueueIndex`，自动换源写回走
  `replaceQueueTrack`（只有 live 生效，恢复态 / 未命中 no-op），不直写 facade。
  壳层 paused
  与桌面退出共用
  `PlaybackProvider.suspendPlaybackSession()`，桌面 `quitApp` 有界等待（2s）后继续退出。
  系统媒体控制（暂停 / 停止 / 切顺序 / seek）与恢复态切歌键
  经组合根接线进来（不再直连 provider）；「启动时恢复上次播放」开关的跨设备重载钩子
  挂在 provider 上，协调者只回答「恢复态是否变化」（撤下 / 装载成功），UI 通知由调用方发。
- **Playback command outcome（播放命令结果）** — `lib/playback/playback_commands.dart` 的
  `PlaybackCommandOutcome`：命令真正改变的 UI 领域（`track` / `queue`）与是否已提交。
  provider 只按变化域通知，不再把「恢复态 / live」翻译成通知类别。协调者是唯一会话
  写者：命令改完 facade 后经 `_commitLiveSession` 按内容去重、等 `pendingWrite`
  （ADR-0010 的「返回前已提交」）；`PlaybackProvider` 必须注入同一个协调者，不能再
  自建 store 形成第二个写队列。
- **Playback replace scope（换源作用域）** — `lib/playback/playback_commands.dart` 的
  `PlaybackReplaceScope`：`liveOnly` = 自动换源只改真实队列；`liveAndRestored` =
  库内 / 手动换源同时跟随恢复态保存会话。两条命令共用一个实现与一个提交点
  （ADR-0010 / ADR-0017）；`replaceQueueTrack` 是前者的端口命令，`replaceTrack`
  是后者的协调者命令。
- **Playback session sync port（会话同步端口）** — `lib/domain/ports/playback_session_sync.dart`：
  `PlaybackSessionSyncPort` 只暴露 `loadRaw` / `applyRemote` / `clearRemote`，传输的
  是原始会话 JSON（含 `savedAt`）——同步记录就是会话键里的 wire format，转成领域对象
  会丢字段。`lib/` 内唯一实现是 `PlaybackSessionCoordinator`：远端应用 / 删除与本地
  保存 / 清除共用协调者持有的那一个 `PlaybackSessionStore`（同一条 `pendingWrite`
  队列），同步栈另建 store 会形成第二个写队列，把远端应用插进「本地保存 → 清除」
  之间或复活已清除的会话。
- **System media session（系统媒体会话）** — `lib/playback/local_audio_handler.dart` +
  `lib/playback/media_session_backend*.dart`：通知栏 / 锁屏 / 耳机键的会话层
  （Android/iOS/macOS/Windows 走 `flutter_media_session`，Linux 走 MPRIS，见 ADR-0010）。
  handler 只负责读路径与动作翻译：读取面 `MediaSessionReadModel`
  （`lib/playback/media_session_read_model.dart`，生产实现投影 `LocalPlaybackService`）
  提供当前曲目 / 状态 / 进度 / seek 版本 / 收藏，文案经注入的 `MediaSessionCopy`
  （不读全局 locale，歌手回退走 l10n `unknownArtist`）。播放 / 暂停 / 停止 / 切歌 /
  seek / 队列跳转 / 切模式都走 `PlaybackCommandPort`，恢复态回落与「返回前已提交」
  由 `PlaybackSessionCoordinator` 负责。
  Android 通知里的两个自定义动作是「收藏」(`lx.favorite`，写路径复用
  `LibraryProvider.toggleFavoriteSourceTrack`）与「播放顺序」(`lx.playMode`)；
  **按钮的最终位置由 Media3 provider 与系统 UI 决定**，Dart 侧只能控制自定义动作
  之间的先后（ADR-0013、已知坑 #61）。Android Auto 走同一会话的媒体库：
  `CarMediaLibraryController`（`lib/services/cast/car_media_library.dart`）懒加载
  队列 / 收藏 / 最近播放 / 歌单，`CarMediaSessionBridge`
  （`lib/playback/car_media_session_bridge.dart`）翻译 `playFromMediaId` /
  `playFromSearch`；共享 engine 冷启动时 `wasStartedInBackground()` 为真则先不
  激活，收到播放请求再激活；`setResumptionItem` 保存恢复条目与进度（ADR-0025 后续）。
- **Playback power policy（播放功耗策略）** — `lib/playback/playback_power_policy.dart`：
  移动端按应用前后台 + 歌词输出是否可能展示决定播放链路与后台工作的节拍。
  **与 `AppPresence` 完全独立**：后者是桌面窗口可见性的事实源；移动端退后台不写
  `AppPresence`。两类节拍：播放链路（位置采样：前台或桌面歌词开启 = 高频流，
  后台播放 = 1s 轮询，后台暂停 = 不采样，见 `LocalPlaybackService`；会话落盘：
  前台 1s / 后台 15s，进入后台先强制整份落盘一次，见 `PlaybackSessionCoordinator`）
  与后台工作门控（封面预取只在应用内可见时执行；封面取色在前台或桌面歌词可能展示时
  执行；当前 / 下一首歌词只在有任一词输出时后台加载；下一首直链仍预热，音频字节
  预取只在前台）。桌面端不接生命周期，恒为前台。
- **Playback observer（播放观察者模块）** — `lib/services/playback_observer.dart`：播放副作用扇出的唯一实现（最后播放 / 桌面小组件 / 播放历史 / 封面预取与补取 / 通知权限），直连 facade 快照通道（不经 provider 的节流通知），由组合根挂接；会话落盘与恢复态属 `PlaybackSessionCoordinator`，睡眠定时属 `PlaybackProvider`（与 `PlayStatisticsService`、`ArtworkThemeSync` 同为观察者形态）。
- **Playback feel（播放手感）** — `lib/services/playback_feel_store.dart` 单键 JSON（设备本地、
  不同步）：淡入淡出档位与智能随机开关。`PlaybackProvider` 是唯一状态所有者，
  启动读取后推给 `PlaybackFacade`（`setFadeDuration` / `setSmartShuffle`）。
- **Fade envelope（淡变包络）** — `lib/playback/fade_envelope.dart` 纯数值 +
  `LocalPlaybackService` 的分步写入：挂接系统应用会话时播放器实际音量 =
  包络 × duck，未挂接时回退为有效用户音量（静音 0）× 包络 × duck。基值仍归
  provider / 系统会话；切歌 / 急停 / 退出不走包络，睡眠定时用独立的固定时长淡出。
- **Smart shuffle（智能随机）** — `lib/playback/shuffle_order.dart` 的加权轮次
  （`shuffleWeightsFor`，最近听过权重 0.15、队列 < 10 或关闭时退化为均匀洗牌）+
  组合根注入的只读证据（`lib/services/playback_recent_tracks.dart`：统计优先、
  历史兜底，播放层只拿 `Set<String>`）。
- **Sleep timer（定时关闭）** — `lib/providers/sleep_timer.dart`：歌曲信息页入口的
  「到点暂停」。两种模式：倒计时（**仅播放时计时**，暂停冻结；实现为**绝对
  deadline** 而非相对累减——tick / 快照变化 / 回前台三路各自比较 `now >= deadline`，
  熄屏节流或进程冻结后首个获得调度的回调立即补触发）与「播完当前歌曲」（纯事件驱动，
  无定时器；以播放后端的自然完成事件为准，不依赖可能被熄屏节流的进度 tick）。
  判定只读 **facade 原始
  通道**（真实播放），恢复态覆盖值不参与；到点动作经注入的 `onFire` 落地
  （组合根注入播放命令面的 `pause`：与通知 / UI 暂停同一阶段路由，返回前
  已提交会话）。剩余时间每秒走 `ValueListenable`（不进聚合通知），
  不持久化，`stopLocalPlayback` 一并撤销。
- **Platform audio port（平台音频端口）** — `lib/playback/platform_audio_port.dart`：
  平台音频的唯一可替换边界（会话配置 / 激活 / 释放、中断 / 输出丢失 / 设备变化
  三条流、`start` / `dispose`、`supported` / `emitsOutputLost`）。移动端适配器包
  `audio_session`（`mobile_audio_session_port.dart`）；桌面由输出监听端口
  （`desktop_audio_output_port_io.dart`）只补 `outputLost`，`supported` 仍为
  false，不碰会话配置 / 激活 / 释放（ADR-0036）。除适配器外任何模块不得直接调
  `audio_session` / 平台音频 API。
- **Desktop audio output watcher（桌面输出监听）** — 桌面端口背后的三端实现：
  Windows `IMMNotificationClient`（`windows/runner/audio_output_watcher.*`）、
  macOS 系统对象的默认输出 CoreAudio listener（`AppDelegate.swift`）、Linux
  `pactl subscribe` 子进程（`lib/playback/pactl_output_watcher.dart`）。只回答
  「之前的默认输出是否已不可用」，不处理设备新增 / 主动切换；失败静默降级。
  见 ADR-0036。
- **Desktop output loss（桌面输出丢失）** — `outputLost` 的语义：之前正在使用的
  默认输出（耳机 / 蓝牙 / USB DAC / 唯一输出）消失或变为不可用。经
  `LocalPlaybackService` 现有的 becoming-noisy 接线落到 `pause(urgent: true)`：
  立即暂停、不走淡变、不自动恢复、无用户设置。重复事件幂等；Android / iOS 的
  设备移除暂停走各自既有路径，语义一致但实现不同。
- **Desktop playback menu（桌面播放菜单）** — macOS 顶层「播放」菜单
  （`macos/Runner/AppDelegate.swift` + `lib/services/window/playback_menu_io.dart`）：
  播放 / 暂停、上一首、下一首，无 key equivalent（媒体键与应用内快捷键仍是唯一
  键位来源）。命令回落到托盘 / 任务栏同一批 provider 闭包；文案由 Dart 按语言
  下发，原生只应用变化值。非 macOS 为空操作。见 ADR-0036。
- **Taskbar thumbnail toolbar（任务栏缩略图工具栏）** — Windows 悬浮任务栏按钮
  时的预览浮层控制：`lib/services/window/taskbar_thumb_bar*.dart` 用 nativeapi
  `WindowTaskbar` / `TaskbarThumbnailButton` 呈现收藏 / 上一首 / 播放暂停 /
  下一首四个按钮，以及 `normal` / `none` 两态的播放进度。按钮规格、进度夹取与
  1% 量化是 `taskbar_buttons.dart` 的纯函数；图标是提交进仓库的
  `assets/icons/taskbar/*.png`，按 `SystemUsesLightTheme`（不是应用主题）选
  亮 / 暗字形。Explorer 重启、UIPI 过滤与工具栏重放由 nativeapi 负责；非
  Windows 全部空操作。见 ADR-0042、`docs/pitfalls.md` #59。
- **Audio session lifecycle（音频会话生命周期）** — `lib/playback/audio_session_lifecycle.dart`：
  配置 / 激活 / 释放的唯一所有者，状态机 `inactive → active → releasePending →
  inactive`。起播先激活；暂停 20 秒宽限后释放；停止 / dispose / 退出立即释放；
  释放定时器带代次（取消的 timer 不会关掉新激活的会话）；中断暂停等守卫结算后
  才计时；播放中切设置重配置（Android 重新请求一次焦点）；iOS 媒体会话激活后
  重配置并空闲 notify-others 释放。见 ADR-0035。
- **Audio focus action（焦点动作）** — `audio_focus_policy.dart::audioFocusActionFor`
  的纯决策：`none` / `pause` / `duck` / `resume` / `restore`。Android 混播开启时
  永久失焦忽略、transient 暂停、duck 压低；关闭时任何 begin 暂停。结束事件只在
  本应用做过对应动作时恢复（`resume` 仅暂停过、`restore` 仅压过）。
- **Duck gain（压低倍数）** — 系统语音提示期间的有效音量乘数（默认 0.2），经
  基值 × 淡变包络 × duck 的唯一路径生效，80ms 斜坡；暂停 / 停止 / 切歌 / 永久
  失焦 / 起播复位为 1，恢复回到当前用户基值（含中途静音）。
- **Audio focus guard（音频焦点守卫）** — `lib/playback/audio_focus_guard.dart`：
  把平台中断事件翻译成焦点动作并调用暂停 / 压低 / 续播 / 恢复。串行处理事件，
  只在本应用真的暂停过 / 压低过时续播 / 恢复；用户手动暂停、切歌、停止会取消
  两种记账（正在执行的结果也不再写回）。just_audio 的内建中断处理与音频会话
  激活都已关闭（`AudioPlayer(handleInterruptions: false,
  handleAudioSessionActivation: false)`），激活归生命周期唯一所有。桌面 no-op
  端口不产生事件。

- **Seek preview（进度预览模块）** — `lib/widgets/seek_preview.dart` +
  `lib/widgets/seek_bar.dart`：进度拖动预览的唯一实现（拖动期显示本地值；
  松手提交后保留显示直到 position 追上（容差 800ms）或 1.5s 兜底；新拖动 /
  新提交作废旧落点；换曲按身份变化清理；时序常量不给宿主配置面）。
  `SeekBar` 是它的渲染面（波浪 ⇄ 平直、气泡与侧时间文案）；`PlaybackSeekBar`
  是它的宿主（控制器生命周期与低频 `Selector` 接线），播放页与桌面底栏只选
  时间标签档位。
- **Playback transport（播放传输语义）** — `lib/widgets/playback_transport.dart`：
  三个播放控制面（播放页 / 桌面底栏 / 移动壳层顶栏播放条）共用的控制
  语义。`PlaybackPlayPauseButton` / `PlaybackPreviousButton` / `PlaybackNextButton`
  统一 `hasTrack` 启用判据、图标与语义标签、触感与 provider 命令，模式按钮的
  图标与语义标签走 `PlayModeTransportPresentation`；宿主只保留按钮变体
  （tonal / standard）、尺寸与布局。`PlaybackSeekBar`
  持有 `SeekPreviewController` 生命周期与低频 `Selector`，宿主只选时间标签档位。
  无曲目时播放 / 切歌禁用；模式仍可切换（先选模式再起播）。移动顶栏播放条
  按 ADR-0023 口径只放播放/暂停 + 下一首；收藏 / 上一首留在展开播放页的
  进度排、封面手势与队列。

## 播放页封面（cover deck）

- **Cover deck（封面堆叠）** — `lib/widgets/player_cover_deck.dart`：播放页封面区
  （三槽位渲染、横滑手势、会话的效果宿主）的唯一实现；播放器只提供布局尺寸、
  顶栏共享飞行锚点与主题联动。会话状态机在 `player_cover_session.dart`，方向判定
  纯函数在 `player_cover_swap.dart`，接管视觉代数在 `cover_handoff.dart`，卡片
  外观与飞行在 `cover_appearance.dart`。
- **Cover handoff（封面接管代数）** — `lib/widgets/cover_handoff.dart`：弹簧途中
  再次切歌的全部视觉公式（常规中心 / 滑出卡、continuous / restart 接管、tail
  离场、源侧淡入反解），纯数值、可脱离 widget 树单测；deck 只保留控制器、布局、
  身份编排与图层合成。
- **Cover deck metrics（封面堆叠尺寸预算）** — `lib/widgets/cover_deck_metrics.dart`：
  可用宽高 → 封面边长与堆叠尺寸的纯函数（唯一口径，两轴因子具名），硬不变量
  `stackWidth ≤ availableWidth` 且 `stackHeight ≤ availableHeight`；三套版式都走它，
  不再各自手写「可用宽 − 96」与乘因子。
- **Cover appearance（封面外观）** — `lib/widgets/cover_appearance.dart::CoverAppearance`：
  圆角 / 描边 / 阴影 / 回退图标的唯一实现，两个端点是命名值（`bar` /
  `page`）；`CoverCard` 按外观渲染卡片（两端真身与飞行副本共用同一渲染），图片
  内容 widget 的差异留在调用侧（真身 `TrackArtwork` / `AppNetworkImage`、副本
  `MorphCover`——同步出帧不闪）。两条不变量是代数关系：描边透明度 = 描边宽度、
  裁剪半径 = 外圆角 − 描边宽度；封面 URL 的空串视同无封面在这里，键归一化在
  Cover resolution。旧的 `mini` 端点随播放页内迷你条一起删除（ADR-0039）。
- **Cover flight（封面共享元素飞行）** — `CoverFlight`（两端矩形 + 外观 + 方向 →
  `rectAt` / `appearanceAt` / `iconSizeAt`，外观按「播放页端进度」插值，反向飞行
  起飞不跳）+ `CoverFlightLayer`（副本渲染，返回 `Positioned.fromRect`，挂 Stack
  下）；顶栏播放条 ↔ 播放页（`PlayerMorphFlight`）是它唯一的薄壳。锚点几何读取
  唯一实现 `player_morph.dart::anchorRectOf(key)`：只返回全局屏幕矩形（含祖先
  缩放的两角映射），不再有容器参数；顶栏 ↔ 播放页的副本挂在根 Overlay 上。
- **Cover slot（封面槽位）** — 堆叠的三个位置：左 = 上一首（实际播放顺序最近一首 →
  队列前一位 → 空，排除与当前同 id，与后端 `skipToPrevious` 同源）、
  中 = 当前（拖动/提交等待/回退期间为预览目标）、右 = `PlaybackSnapshot.next`；
  拖动预览时源侧槽位提前显示目标之后的身份（前进 = `upNext` 的再下一首，
  后退 = `previousOfPrevious`），窗口随进度连续滑动；左右槽只要展示了身份即可
  点击切歌，为空时不渲染卡片。
- **Swap session（切歌会话）** — `CoverSwapSession`：一次拖动/切歌从开始到落位的
  唯一状态机（起止身份/方向/旧邻位/阶段/方向提示/6 秒兜底），只决定「什么时候」；
  唯一快照入口 `observe`（切歌检测、空闲缓存与预览目标都从它派生，调用方不再各刷
  一半）；只在离散迁移通知（`changes`），跟手逐帧进度不进会话。
- **Initial identity（初始身份）** — `CoverSwapSession.adoptInitial`：deck 挂载时
  快照已有 `current`（冷启动恢复 / 系统媒体恢复）的稳态接管——只建立身份与邻位
  缓存，不启动切歌入场；首帧三槽位直接按队列渲染。只有空态出现首曲目才走
  `observe` 的入场。
- **Cover swap host（切歌宿主）** — `CoverSwapHost`（实现：deck State）：会话的
  效果面意图接口，决定「怎么做」——控制器编排、post-frame 调度、播放命令与父级
  联动（`startSettle` / `land` / `settleCommit` / `crossfadeCorrection` / `hardReset`
  / `adoptSteadySlots` / `requestSkip` / `notifySwapped` / `armTimeout` …）。
  测试可注入记录型假宿主，会话时机因此能脱离 widget 树断言。
- **Swap phase（会话阶段）** — `idle`（稳态）→ `preview`（拖动跟手）→
  `committed`（提交等待对账）→ `settling`（即时切歌完成中）/ `correcting`
  （对账不匹配校正）/ `returning`（松手回弹中，预览目标保持到落位）；
  提交等待与校正期间忽略新手势。
- **Reconcile（对账）** — 提交后等待快照 current 变为会话目标：匹配无缝落位；
  不匹配（随机目标 / 失败恢复 / 列表变化）走 `correcting`（220ms 中心原位交叉
  淡化校正到实际曲目）；`CoverSwapSession.commitTimeout`（6 秒）无对账回弹。
- **Windowed crossfade（窗口化交叉淡化）** — 切歌进度窗口内的纯透明度交叉：
  目标槽位旧身份 p∈[0,0.4] 淡出、源槽位新身份 p∈[0.6,1] 淡入（无位移/叠影），
  移动卡全程插值；拖动预览的源侧新身份同样走这个窗口，对账匹配时从预览透明度
  连续接管，不重放 180ms；空闲期身份变化另有 180ms 原位交叉淡化。
- **Cover depth handoff（封面层级交接）** — 正向拖动与落位时目标封面在中心上层；
  回拖 / 松手回弹时当前封面压在目标封面之上（仅改 Stack 绘制顺序，不改中心身份）；
  回弹落位后恢复「中心在上」的稳态层级。

## 自定义封面（custom covers）

- **Custom cover store（自定义封面存储）** — `lib/services/covers/custom_cover_store.dart`：
  每曲自定义封面 + 列表封面 + 全局默认封面的唯一存储（设备本地；索引在
  SharedPreferences，文件在应用支持目录 `custom_covers/`）。实现 `CoverIndex`
  只读端口；写入 / 持久化 / 同步落地的所有者，解析与展示策略在
  **Cover resolution**。静态图归一化为 JPEG；GIF / WebP 原样保留并写入对应扩展名，
  由 Flutter 的 `Image` 播放动画（上限 2MB，与同步上限同一值）。启动只读索引并
  剔除丢失文件；每次替换写新文件名，保证 Flutter ImageCache 与取色 LRU 不会继续
  显示旧图。实例只在 `lib/app/bootstrap/local_data_stack.dart` 构造一次：UI 经
  `Provider<CustomCoverStore>` 读取，下载 / 播放 / 同步 / 取色经构造参数接收；
  没有 `CustomCoverStore.instance`，也没有测试替换钩子。UI 经 **TrackArtwork** /
  `CoverChangeBuilder` 订阅，组合根另接 change listener 刷新当前播放 / 主题 /
  系统媒体。同步面经 `trackEntries` / `defaultEntry` 枚举、经 `applySynced*`
  应用远端结果；`onLocalChange` 只在本机写入时触发（远端应用不标脏，避免同步回环）。
- **Cover resolution（封面解析）** — `lib/services/covers/cover_resolution.dart`：
  「这一首用哪张封面」的唯一实现（`CoverResolver` + `CoverIndex` 只读端口）。
  来源优先级 `custom > original > default`，并把**真实封面** `RealCover`
  （只允许 custom / original）与**展示封面** `DisplayCover`（真实封面 + 默认
  兜底）做成两个类型：取色 / 下载 / 标签只接受 `RealCover`，默认封面在类型上
  到不了这些消费面。封面键归一化（下载副本的本地 id 已直接是原音源键、本地
  导入用稳定 `file:<uuid>`）与变更信号也在这里。
- **TrackArtwork（封面渲染适配器）** — `lib/widgets/track_artwork.dart`：widget 层
  唯一订阅封面变化并渲染解析结果的地方（`TrackArtwork` / `CoverChangeBuilder` /
  `coverResolverOf`）。封面解析器经 `context.read<CustomCoverStore>()` 从组合根
  Provider 读取，缺失即接线错误（直接抛错，不回退全局存储）。列表行 / 播放器 /
  顶栏 / AI DJ / 歌曲信息 / 海报不再各自
  `ValueListenableBuilder(revision)` + 直接查 store；默认封面只作为主图失败回退。
- **Cover key（封面键）** — 曲目键 `sourceKey:songId`；`sourceKey == local` 时
  直接用 `TrackId.id`：下载副本是原音源键（`wy:123`，与下载前设置的封面共键），
  导入曲目是稳定 `localKey`（`file:<uuid>`，见 **Local identity**）。导入封面
  只在设备本地，不进入 `covers` 同步；归一化唯一实现在 Cover resolution 的
  `coverKeyOf` / `normalizeCoverKey`，是否设备本地见 `local_identity.dart`
  的 `isDeviceLocalCoverKey`。
- **Default cover（默认封面）** — 设置 › 外观 › 字体与默认封面里的全局占位封面：只在歌曲没有
  封面或远端封面加载失败时显示；不参与取色、下载与标签嵌入，也不是一张
  「每曲封面」。
- **Cover image format（封面格式识别）** — `lib/services/covers/cover_image_format.dart`：
  按魔数识别 JPEG / PNG / GIF / WebP（含动画 WebP）的唯一实现；MIME 与扩展名的
  映射、同步大小预算 `kCoverSyncMaxBytes` 也在这里。AVIF 不接受（Flutter 只在
  部分平台交给系统解码）。写入 / 同步一律以字节为准，不信任声明的扩展名。
- **Cover image codec（封面图片归一化）** — `lib/services/covers/cover_image_codec.dart`：
  解码 → 烘焙 EXIF 方向 → 缩放 → WebP 的唯一实现：静态最长边 1024px、动画
  最长边 512px 且最多 90 帧；超过同步预算按质量 → 边长 → 帧数逐级降参数，
  不把动图截成静态图。归一化只在选图 / 导入时做一次，同步落盘原样写字节；
  不可读 / 超预算图片抛 `CoverImageException`，UI 只显示友好文案。
- **Cover picker sheet（封面选择弹层）** — `lib/widgets/cover_picker_sheet.dart`：
  每曲封面 / 默认封面共用的选择、预览、查看原图与重置交互（歌曲信息页 /
  海报预览 / 设置外观三个入口，不各写一套）。
- **Cover viewer（封面原图查看器）** — `lib/widgets/cover_viewer.dart`：全屏
  `BoxFit.contain` 展示真实封面（方形缩略图仍 `cover` 裁切），底部「保存原图」
  经 `SaveAs` 落到公共输出的 `covers/`；网络封面直取原 URL（不走缩略图缓存），
  省流生效时先确认。入口：歌曲信息 / 封面选择弹层 / 专辑 / 歌手 / 发现详情
  头图；播放页大封面不挂查看器。
- **Cover image fetcher（封面原图读取）** — `lib/services/covers/cover_image_fetcher.dart`：
  本地文件 / data URL / 网络直取。网络封面**不读** `ArtworkCache` 缩略图缓存
  （`flutter_cache_manager` 会把原 URL 缓存键覆盖成缩小图），避免把 96px
  缩略图当原图保存；下载经 `cover_bytes_downloader.dart`（统一 UA / Referer、
  8MB 上限、缓存回填）。
- **Detail cover header（详情页封面头）** — `lib/widgets/detail_page/detail_cover_header.dart`：
  专辑 / 歌手 / 发现详情三页共用的 96dp 封面头（`DetailCoverHeader`）与
  「播放全部」分裂按钮（`DetailPlayAllSplitButton`）。封面按 96dp 容器计算
  `memCacheWidth`；方形用 16 圆角、圆形用 `ClipOval`，`CoverTapTarget` 只在封面
  非空时出现并与裁切同形，查看器副标题 / 保存基名缺省跟随标题。按钮尾部菜单顺序
  固定为「随机播放全部」在前、「加入列表」仅在 `onAddToLibrary` 非空时出现
  （发现详情的导入入口留在 AppBar）。页面只给封面地址、形状、回退图标与查看器
  元数据，不再各写一套；否则漏掉解码尺寸或改错保存文件名只会出现在某一个入口。
- **封面始终展示原图** — 主题取色只读取原图，海报导出也使用原图。

## 应用壳与导航

- **Bootstrap stack（组合根 stack builder）** — `lib/app/bootstrap/**`：接线圈按子系统分组的 module（catalog / 本地数据 / 资料库 / playback / sync / AI / 歌词显示 / 桌面 / 更新 / Provider 树 / 首帧收尾），每个的 interface 是「依赖进、装好的子系统出」；初始化顺序与前向引用（媒体会话、歌词服务、同步引擎）关在 builder 内，`lib/main.dart` 只做顺序调用 + `runApp`（唯一 composition root）。
- **Shell reselect（底栏重复点击）** — `lib/widgets/shell_reselect.dart::ShellReselectSignal`：
  壳层把「重复点击已选中的底栏 / 导航轨目的地」转交给页面的唯一通道（每个目的地
  一个实例，与 `PlayerMorphController` 同路由注入）。页面自订阅、自决定语义并自给
  反馈：资料库 = 当前渠道可搜索时切到搜索 tab 并聚焦搜索框（键盘即用），
  没有搜索 tab 时当前可见列表回到顶部；收藏 = 当前可见列表回到顶部
  （`lib/widgets/scroll_to_top.dart::animateScrollToTop`）。壳层不消费状态，但重复点击
  命中时统一给一次轻震（`lib/services/haptics.dart`，可在设置里全局关闭）；页面不重复给触感。
  播放页**不再走这条通道**：重复点击由壳层直接切换展开 / 收起并同时发起顶栏 ↔
  播放页共享飞行（`app_shell.dart::_requestPlayerExpansion`），避免飞行再绕页面
  一圈；map 里仍保留实例只为结构完整，没有消费者。

- **Shell long press（底栏长按定位）** — `lib/widgets/shell_reselect.dart::ShellLongPressSignal` +
  `lib/app/shell_chrome.dart`：壳层把「长按目的地图标」转交给页面的唯一通道（图标槽
  有界时整块指示器可长按；长按赢下手势竞技场后点按不触发）。目前只接收藏目的地：
  先切到收藏页，页面按 `TrackId` ↔ `CollectionRow.favoriteKey` 在当前可见行里找
  正在播放曲目，`CollectionTrackList.revealIndex` 滚到视口中央；不在当前列表 /
  没有播放曲目 / 当前是曲库浏览分别给底栏提示，不自动切换合集、不退出搜索 / 多选 /
  排序。轻震只给一次：从别的目的地过来时由切页路径给，已在本页时由长按处理器给。

- **Shortcut scopes（快捷键分组）** — `lib/services/shortcut_bindings.dart`：`ShortcutScope.inApp`（软件内，窗口聚焦时生效，`lib/app/desktop/desktop_shortcuts.dart` 用 `HardwareKeyboard` 处理器挂载）与 `ShortcutScope.global`（全局，系统级热键，`lib/services/global_hotkeys.dart` 经 `nativeapi.ShortcutManager` 注册）。两组都可开关（`kShortcutsEnabled` 默认开 / `kGlobalShortcutsEnabled` 默认关）、可自定义（`kShortcutBindings` / `kGlobalShortcutBindings` 存 JSON 覆盖，跟人走），录制到冲突组合 / 单行回默认撞上被占用的默认组合时可在确认后互换两者生效组合（`ShortcutSettings.swapBindings`）；命令执行语义唯一实现在 `lib/services/shortcut_actions.dart`。

- **Escape claims（Esc 占用登记）** — `lib/services/escape_claims.dart`：页面级 / 弹层把「此刻的 Esc 归我」提前告诉桌面壳层的唯一协议（`add` / `remove` / `any`；判定现算，隐藏页 / 已关弹层不残留占用，dispose 注销）。壳层 `desktop_shortcuts.dart` 命中 Esc 命令前查登记，有登记方即让位（返回 false、不消费事件）——`HardwareKeyboard` 处理器全部执行、返回值不短路，无法靠返回值裁决谁消费。**同源规则**：登记判定必须与登记方自己的按键处理器同一条件方法，否则出现「壳层让位但登记方不处理」的按键黑洞或双重消费；登记方自己接 Esc 时也不依赖焦点位置（音量弹层即此）。

- **Haptics（触感模块）** — `lib/services/haptics.dart`：全应用触感唯一入口（lightImpact / mediumImpact / selectionClick），带设备本地开关（默认开；关闭后不触碰平台通道）。所有调用点经它；M3E 包内自带的触感（swipe action / 排序等）不在此覆盖范围。

- **Single instance（桌面单实例）** — `lib/services/window/single_instance*.dart`：桌面平台一个 primary。先装 nativeapi `ApplicationSecondInstanceEvent` 监听，再调 `Application.requestSingleInstanceLock('top.stillmisty.molia')`；锁被拒绝即 secondary，并请主实例走 `WindowChrome.show()`（与托盘恢复 / Dock 重开同一条路径）。Windows 锁是每会话命名 mutex + 命名管道，不再跨会话；POSIX 是 flock + Unix socket。nativeapi 0.6.3 的 bool 返回值无法区分「已有实例」与「锁创建失败」，两者都按 secondary 退出；只有后端不支持 / 监听安装失败 / 调用抛错才按 primary 继续（上游限制，见 ADR-0042）。debug 构建跳过（上游 hot restart 缺陷，libnativeapi/nativeapi#76）；`MOLIA_SINGLE_INSTANCE_DISABLED=1` 只关 Dart 这一层。旧文件锁 / sidecar / loopback / 进程存活判断 / runner mutex / GApplication 唯一激活均已删除。见 ADR-0042、`docs/pitfalls.md` #41。
- **Desktop shell（桌面骨架）** — `lib/app/desktop/**`：仅 linux/windows/macOS 生效的壳层版式（顶栏工具条 + 恒折叠侧栏 + 常驻底栏播放条 + 搜索遮罩，播放页里整条让位），由 `lib/app/app_shell.dart` 按平台分流（`MyApp(desktopShell:)` 可强制，测试用）；移动骨架与共享逻辑（页面栈 / 共享元素飞行 / 重复点击通道 / `NowPlayingController`）仍在 `app_shell.dart`，两套骨架同源。桌面顶栏品牌区是 40dp 高、左右 12dp 内边距的 full 圆角胶囊（hover `surfaceContainerHigh` / press `surfaceContainerHighest` / 静止透明）；品牌区最大 280dp、长名称单行省略、窄窗只剩 LOGO 胶囊，右侧至少保留 96dp 拖动区。

- **Global search overlay（搜索遮罩）** — `lib/widgets/global_search_overlay.dart`：桌面顶栏
  不再挂搜索条，最左是**品牌区**（`MoliaMark` + 应用名，整块可点）——品牌区与 Ctrl+F
  都经 `GlobalSearchController.focus()` 打开遮罩；已打开时再次 Ctrl+F 重新聚焦输入框
  并全选。搜索条是 `ChannelSearchBar`：单层胶囊，左侧透明背景 + 描边的渠道
  chip 直接占据搜索图标位置，右侧裸输入 + 清除键；
  资料库搜索 tab 复用同一条胶囊的 `showChannelChip: false` 变体（渠道下拉常驻
  页面顶部，条内不再重复第二个渠道控件，高度 / 清除键 / 焦点环与 Ctrl+F 同源）；
  选择渠道会同时切发现内容与搜索，并把焦点还给输入框。
  结果只搜当前渠道，与资料库同一条播放语义；输入框保持焦点时，建议可见则
  ↑↓ 先移动建议高亮、Enter 选中建议；建议消失后 ↑↓ 移动结果预览高亮、
  Enter 播放 / 打开高亮项；Ctrl+Enter 看全部结果，Tab 锁在遮罩内，底部提示行
  `searchKeyboardHint`。空关键词聚焦时露出搜索辅助芯片，输入时露出 ≤6 条本地建议。
  Esc 由视图自收（壳层经 `EscapeClaims` 让位）、方向键 / Space / Enter 经 `KeyClaims`
  让位；壳层另叠一层整窗 `BackdropFilter` 跟遮罩开合淡入淡出。

- **Desktop layout（桌面布局解析）** — `lib/widgets/desktop_layout.dart::DesktopLayout`：「是不是桌面宽布局」的唯一解析处（壳层在 `build` 里解析一次并向下提供，页面 / 骨架只消费；独立挂载页面 / 弹层路由按当前 context 回退解析，与生产同一公式）。全部判据都以窗口宽为来源：`masterDetail`（设置首屏两列的页面级增强）、`contentWidth`（窗口宽 − 实际栏宽；侧栏恒折叠 ⇒ 它就是内容区可用宽）、`tableColumns` / `tableColumnsFor`（内容宽 ≥ 720 / 历史档 812）。900 / 720 / 812 等阈值与宽度来源的选择集中在这里，页面 / 骨架只消费。
- **Desktop window chrome（桌面窗口 chrome）** — `lib/services/window/window_chrome*.dart` + `lib/services/window/window_bounds_store.dart`：最小化 / 最大化 / 关闭、窗口几何记忆、托盘隐藏与恢复。Windows 额外做两件事：`MaximizeButtonSnapRegion` 把自绘最大化键的矩形上报原生（Win11 贴靠布局 / Win+Z 的 `HTMAXBUTTON` 命中区），`show()` 前经 `IVirtualDesktopManager` 把窗口跟到当前虚拟桌面；几何按虚拟桌面 GUID 分组保存在 `window_bounds_by_desktop` / `window_maximized_by_desktop`（每桌面上限 8 条，旧全局键只读兜底）。非 Windows 全部为空操作。见 ADR-0032、`docs/pitfalls.md` #109 / #110。

- **Shell chrome（壳层 chrome spec）** — `lib/app/shell_chrome.dart::ShellChrome`：两套骨架（移动 / 桌面）共用的导航与顶栏 spec（目的地 + 标签 + 选择 + 顶栏槽位）。目的地 → 图标 / 标签映射（`railDestinations` / `barDestinations`）、索引 → 目的地回调（`selectDestinationAt`）、顶栏构造（`appBar`：titleSpacing / 无返回键 / 拖动区包装 / 设置按钮 / 窗口控件）只此一份；骨架不合并——顶栏槽里的内容、侧栏类型与底栏形态仍由各自适配渲染。移动骨架的顶栏槽额外装配**顶栏播放条**（封面 + 歌名/作者 + 播放/暂停 + 下一首 + 平直进度线），它是移动端唯一的迷你播放器；播放页展开时同一位置换成品牌位。

- **Now playing bar（底栏播放条）** — `lib/app/desktop/now_playing_bar.dart`：桌面 80dp 播放条（左：封面/歌名/收藏，点击进播放页并复用封面飞行；中：Playback transport 控件 + 可拖波浪进度 + 时间；右：模式按钮 / 音量弹层 / 队列入口）。只在非播放页出现（播放页沉浸，整条让位）；队列入口 = 跳播放页 + 切队列 tab。进度拖动语义与播放页共用 **Seek preview**，传输控件共用 **Playback transport**，宿主只负责版式。

- **NowPlayingController（播放页请求通道）** — `lib/widgets/now_playing_controller.dart`：壳 ↔ 播放页的请求通道：`showQueueTab` / `showLyricsTab` / `showInfoTab`（只有 `tabRequestVersion` 前进才算新的 tab 请求，收起播放器不会重放上一次 tab）、`expand()` / `collapse()`（`takeExpansionRequest()` 消费一次意图，同方向重复请求不叠加）。只读快照只剩 `activeTab`（桌面 Esc 判断队列是否打开）。展开态 / 布局能力不在这里：唯一所有者是 **Shell presentation**，页面通过 `NowPlaying.onExpansionChanged` / `onMiniCapableChanged` 回写。底栏队列入口与 Esc 的「关闭队列」都经它落点，壳层不直接操作页内界面。

- **Shell tab swipe（壳层横滑切页）** — `lib/app/shell/shell_tab_transition.dart` + `lib/utils/shell_swipe_model.dart` + `shell_page_layer_presentation.dart`：移动底栏骨架的相邻一级页交互式切换。只看底栏当前可见顺序（跳过隐藏项、首尾不回绕、尊重 RTL）；点击与横滑共用同一过渡会话与 `_tabTransition` 弹簧，拖动跟手、松手按位移 + 速度确认 / 返回、动画中可接管反向；页面采用共享轴 X（同向 30dp 视差 + 轻淡化，无缩放 / 旋转 / 阴影）。目标页在确认前停止 provider 订阅并退出点击 / 焦点 / 语义；确认副作用一次、取消回滚。播放页共享封面飞行直接复用同一过渡进度。见 ADR-0046。
- **Nested pager handoff（嵌套分页交接）** — `lib/widgets/shell_swipe_handoff.dart::ShellSwipeHandoff` / `ShellHandoffRegion` / `ShellHandoffScrollPhysics` / `shell_handoff_tabs_view.dart`：只有资料库可见整页子 tab 与播放页内容区整页 `PageView` 接入。物理层把边界剩余拖动位移在同一手势里推进外层；外层接管后反向位移只收外层、内层钉在边界，外层完全收回后的剩余位移才带动内层翻页并就地取消外层接管（松手不能凭向外速度误确认）；外层首尾无邻居不交接，内层保留平台边界反馈；普通轮播 / 横向卡片 / 滑块不接入。见 ADR-0046。
- **Bottom bar host / scroll hide（底栏宿主与滚动隐藏）** — `lib/app/shell/shell_bottom_bar_host.dart::ShellBottomBarHost` + `shell_scroll_hide.dart::ShellScrollHideGate` / `ShellBottomBarLayout`：移动底栏按实测高度 + 系统底部安全区占位，隐藏先滑出再释放占位、显示先恢复占位再滑入，正文不逐帧重排；隐藏态退出点击 / 焦点 / 语义并跳过布局。设置键 `kShellHideBottomBarOnScroll`（默认关，跟人走）控制主纵向用户拖动滚动隐藏 / 向上或回顶显示；忽略惯性、程序滚动、下拉刷新 / 过度滚动、横向滚动与嵌套内层列表；导航轨 / 桌面骨架不生效。见 ADR-0046。
- **Shell presentation（壳层展示决策）** — `lib/app/shell/shell_presentation.dart::ShellPresentation`：壳层展示状态的唯一所有者（纯判定，不 import widget / page / material）。目的地：存储选中项 / 有效目的地（隐藏时回退首个可见项、恢复后自动回到原选中项）/ 上一目的地（淡出层）；播放页：`expanded` + `miniCapable`（页面在布局 / 动画落定时回写）+ `flightInProgress`（共享封面飞行守卫）与 `expansionVerdict`（不在播放页 / 无收起态 / 飞行中 → 拒绝）；派生 `showsPlayerBar`（顶栏播放条唯一口径）与 `interceptsBack`（播放页 + 可收起 + 歌词整页）；`handleBack({required bool pageClaimsBack})` 先接收调用方给来的页面级占用（生产为 `BackOwnership.pageClaimsAny`，模块不读登记表），再决定「恢复完整播放页 / 交给系统退出」。目的地枚举在 `lib/domain/models/shell_destination.dart`（`NavProvider` 转出同一类型）。壳层 State 只做渲染（弹簧 / Overlay 飞行 / 骨架），接口级测试可不挂 `MyApp` 直接覆盖判定矩阵（`test/app/shell_test.dart`）。

- **Now-playing lyrics on enter（回到播放页时显示歌词）** — `kShellNowPlayingLyricsOnEnter`（默认开，`SyncCategory.settings` 跟人走），由 `NavProvider.showLyricsOnEnter` 持有；只在「从其它一级页进入播放页」时切到歌词 tab，播放页内部打开的二级页返回不重置当前 tab。设置入口在 设置 › 播放 › 播放细节。见 ADR-0039 / ADR-0044。

- **Root destination back（一级页返回）** — 移动端三个一级目的地（资料 / 发现、收藏、播放）是平级根页面：系统返回直接退出应用，不再「回上一目的地」。唯一页内展开态是播放页的歌词整页（播放器高度 0）：第一次返回恢复成正常播放页（封面 + 控制、歌词回到下方），正常播放页再返回才退出应用。页面级 `BackOwnership` 占用（多选 / 搜索 / 排序 / 弹层）优先，壳层让位（判定收在 **Shell presentation** 的 `handleBack`）。桌面 Esc 复用「展开态先收起」的判定，但先处理播放页队列（先收队列）；其它一级页保持原命令落点。页面内状态与自建路由预览的预测返回由 **Back ownership** 统一归属。见 ADR-0039 / ADR-0047。
- **Sheet chrome（弹层顶栏与页面骨架）** — `lib/widgets/app_sheet.dart` 的 `AppSheetHeader` / `AppSheetPage` 与 `ModalChromeScope`：所有共享弹层入口（`showAppSheet` / `showSimpleModal` / `showPageModal`）和弹层内页面共用的一套固定 64dp 顶栏 + `Expanded` 正文骨架。首屏左侧关闭（X），弹层内子页与从弹层内再打开的弹层左侧返回；按钮经 `ModalChromeScope.popCurrentLayer` 与系统返回 / 预测返回提交执行同一个当前层动作。弹层内页面不得使用整页 `Scaffold + M3EAppBar`；宽屏对话框分支使用同一顶栏。见 ADR-0047。
- **Back ownership（返回归属登记表）** — `lib/services/back_ownership.dart::BackOwnership` + `lib/services/predictive_back_claim.dart::PredictiveBackClaim` / `BackGestureObserver` + `lib/widgets/predictive_back.dart::PredictiveBackRegion` / `PredictiveBackRoutePreview`：应用根经 `BackOwnershipHost` / `BackOwnershipScope` 构造并注入的唯一登记表，同时持有页面级返回占用（`addPageClaim` / `pageClaimsAny`）与预测返回登记项。它是唯一的 `WidgetsBindingObserver`：一次手势开始时按「能否接管」+ 优先级 + 登记顺序固定唯一拥有者；只有最上层、最当前的动作接收进度，提交只执行一次、取消完全恢复、提交前无数据副作用。页面内状态（资料库搜索、收藏多选 / 搜索 / 排序、播放页歌词整页、引导步骤）、自建路由预览与 Page Deck 路由过渡都登记 `PredictiveBackClaim`；弹层归属闸门（`ModalNavigatorBackCoordinator`）经 `BackGestureObserver` 接收每轮手势开始与提交 / 取消后的微任务收尾，不再自持观察者或微任务时机。不提供进程级单例、Navigator 回退或测试复位钩子。页面 / 弹层不得直接实现预测返回手势观察者；弹层原生预览仍由 M3E 宿主 / 共享 Page Deck detector 处理。见 ADR-0047。
- **Page Deck（页面导航与酷安式横滑预测返回）** — `lib/theme/page_deck_motion.dart` + `page_deck_session.dart` / `page_deck_transition.dart` / `page_deck_route_transition.dart`：Android 根栈页面与弹层内子页共用的页面过渡与预测返回实现。按 Coolapk 实测规格：顶页 `offsetX = direction×width×p` 1:1 整屏横滑、无缩放/淡出/投影，过渡期间恒定裁剪设备显示圆角（回退 `M3EShapes.extraLargeIncreased` 32dp；弹层内子页用 `M3EShapes.large` 上限）；父页 `-direction×width×0.25×(1-p)` 视差 + 主题 scrim `0.5×(1-p)`；提交约 300ms 滑到满宽（路由 320ms）；取消平台弹簧回位；程序化 push / pop 共用同一横滑模型 320ms。预测手势 `touchOffset` 为 Android 物理像素，p 用绝对触摸位置与 `逻辑宽×dpr` / 路由物理左边界归一化（左缘从左、右缘从右，无偏移回退 progress）；退场视觉方向只由 `Directionality` 决定（LTR +1 / RTL -1），`swipeEdge` 只决定进度归一化侧。单条路由的手势 / 落定时机收在 `PageDeckRouteSession`（host + 时钟可注入，脱离 widget 树单测）；保留按 Navigator 共享的 `PageDeckSession` 同帧驱动、提交连续性、弹层归属、透明包装 / 命中遮挡、减弱动效。见 ADR-0048 / ADR-0050。

- **VolumeControl（音量入口组件）** — `lib/widgets/volume_control.dart`：音量图标按钮 + 弹出面板（静音开关 / 滑杆 / 百分比读数，面板夹取进宿主可绘制区）的唯一实现，底栏与播放页共用；锚点 key 由宿主给出，Esc 经 `EscapeClaims` 登记自收。

- **Track row（曲目行模块）** — `lib/widgets/track_row.dart`：所有列表共用的曲目行唯一实现。调用方只给 `TrackRowModel`（标题 / 歌手 / 封面 / 时长 / 行身份 / 选中态）、`TrackRowSurface`（封面尺寸 / 表格列规范 / 勾选策略）与行回调；表格 / 双行版式、当前曲目订阅（`selectCurrentTrackState`）与时长格式化（`durationText`）都在模块内，不再拼 17 个参数或各自算行尾。`TrackRow.extentOf` / `gapOf` 仍是列表行高的唯一来源。

- **TrackRowColumnSpec（表格列宽规范）** — `lib/widgets/track_row.dart`：宽屏表格的列宽与「有没有播放时间列」的唯一宽表（行与表头同源），`minContentWidth` 是本套列不溢出所需的最小内容宽（默认档 720 / 播放历史档 812，判定见 `DesktopLayout.tableColumnsFor`）。

- **EmptyState（空态配方）** — `lib/widgets/empty_state.dart`：空态的唯一配方（图标 40 · `onSurfaceVariant` + 12 + `bodyMedium` 居中文案 + 16 + 可选行动，`Column.mainAxisSize.min` 不占满屏）。收藏 / 资料 / 发现共用；居中与外边距（页面级 `Center` + 24、滚动内容 16/16）由调用方包一层，尺寸与间距只在本文件调整。

- **Startup page（启动首页）** — `kShellHomeDestination`（跟人走）+ `NavProvider.homeDestination` / `effectiveHomeDestination` / `setStartupDestination`：设置 › 通用 ›「启动时打开」是单一选择（「上次停留的页面」+ 可见一级页），投影到 `kShellRestoreLastDestination` 与 `kShellHomeDestination` 两个既有键，不新增存储形状。冷启动落在上次停留的一级页（若仍可见）或选定的启动页（默认播放页）。存储首页不可见时（跨设备同步推来的 hidden 列表）按导航顺序取第一个可见项兜底且**读取不改写存储**（避免同步回环）；界面显示生效兜底页，用户显式选择时规范化写回可见页。关闭恢复后本地隐藏「正在作为首页的目的地」被拒绝（锁定），开启时首页只是兜底、允许隐藏。

- **App volume（应用内音量）** — `PlaybackProvider.volume` 基值 + `muted` 独立静音位（`setVolume` / `toggleMute` / `adjustVolume`；设备本地持久化，不随同步：音量是设备能力）→ `PlaybackFacade.setOutputVolume({volume, muted})` → `LocalPlaybackService`。Windows / Linux 挂接系统应用会话（WASAPI `ISimpleAudioVolume` / `pactl` sink-input）时系统会话承载用户基值 / 静音，播放器只承载包络 × duck；未挂接时回退播放器有效音量（静音为 0）。系统混音器改动经 `PlatformAudioPort.appVolumeChanges` → `PlaybackFacade.outputVolumeChanges` 单向回 provider，只更新状态 / 独立音量通道 / 防抖持久化，不反向写会话（ADR-0051）。音量不进 `PlaybackSnapshot`（低频快照契约不动）。
- **System app audio session（系统应用音频会话）** — 系统混音器里的本应用条目：Windows 是默认 render 端点上按进程 PID 匹配的 WASAPI 会话（`ISimpleAudioVolume` + `IAudioSessionEvents`），Linux 是 `application.process.id == 当前进程 pid` 的 PulseAudio / PipeWire-pulse `sink-input`（`pactl`）。是桌面用户音量的唯一用户层；挂接 / 断开状态、外部变化与写入统一走 `PlatformAudioPort`（ADR-0051）。

## 色彩系统

- **Color source model（取色模型）** — 全局主题的解析规则（ADR-0001）：
  **基础配色**（`ColorBaseSource`：壁纸 / 自定义，单选）+ **封面覆盖**
  （`follow_artwork_enabled`：有封面时用封面色盖过基础配色，无封面回退）+
  **纯黑**（深色 surface 覆盖，正交可叠加）。解析唯一：
  `封面 > 壁纸图（桌面，SystemWallpaperSource 探测）> 强调色 > 自定义`。
- **Scheme factory（方案工厂）** — `lib/theme/scheme_builder.dart::buildColorScheme`：
  全 App 唯一的 ColorScheme 派生入口（seed + 亮度 → 方案），禁止各处自行
  `ColorScheme.fromSeed`；`applyPureBlackScheme` 同文件（纯黑覆盖）。
- **Artwork palette（图像色板）** — `lib/services/artwork_palette_service.dart`：
  按封面 URL / 本地图像路径提取 seed 并派生双亮度方案的唯一入口（LRU + 并发
  合并 + 省流安全；`loadLocalFile` 承载桌面系统壁纸），由组合根监听播放快照
  触发。只消费 `RealCover`（默认封面不会进入取色）；任何模块不得二次提取封面像素。
- **Surface color source（消费面取色来源）** — 桌面歌词 / 海报各自的
  「跟随应用主题 / 跟随封面（/ 自定义色）」选择；经 `resolveSurfaceScheme`
  解析，封面方案缺失回退应用主题。

## 歌词

- **Lyrics session module（歌词会话模块）** — `lib/providers/lyrics_provider.dart`：
  取词 → 缓存 → 解析（统一时间契约）→ 预取的唯一实现；对外暴露 `LyricsState`
  （idle/loading/ready/empty + isSynced + providerName）与 `ensureForTrack` / `retry` /
  `preload` / `saveManual`。曲目变化由组合根订阅播放快照后调 `ensureForTrack`
  （页面是否挂载都加载；空结果允许一次自动重试），页面只渲染状态、不触发取词。
  UI 不再各自构造 `LyricsService` 或直接写 `LyricsCache`；**歌词页不维护加载镜像**
  （`lyrics.dart` 只读会话状态，页面只保留滚动 / 行 key 簿记）。
- **Lyrics view session（歌词页视图会话）** — `lib/widgets/lyrics_view_session.dart`：
  歌词页「跟随 / 操作栏 / 复制模式 / 可见性」的唯一状态机——自动跟随与 350ms
  抑制窗口、手动滚动后 3s 恢复（复制模式 / 未同步 / 空歌词不恢复）、目标行未布局
  的按帧重试（上限 8）、快捷操作栏手动 3s 可见、复制模式保存 / 恢复播放模式；
  播放事实与滚动几何经 `LyricsViewHost` 注入（`lyrics.dart` 是唯一生产宿主），
  定时窗口经 `LyricsViewScheduler` 注入。`lyrics.dart` 只保留行 key / 逐字渲染 /
  布局 / 控制器测量与换源、选择页导航。
- **Lyrics scroll policy（歌词滚动策略）** — `lib/widgets/lyrics_scroll_policy.dart`：
  纯函数（对齐比例 / 尾部留白 / 目标偏移夹取 / 死区）；组件只测量（ScrollController /
  MediaQuery）与执行（jumpTo / animateTo），策略数学脱离 widget pump 可单测。
- **Lyric timing contract（歌词时间契约）** — `lib/domain/models/lyric_line.dart`：
  `hasLyricTimestamps` 与 `parseLyrics` 共用同一正则（兼容 1–3 位分钟、`.`/`:` 毫秒
  分隔与行内多标签）；不再允许「检测用一个正则、解析用另一个」的漂移。
- **Track-native lyric/pic（曲目原生取词 / 取图）** — `SourceManager.fetchLyric` /
  `fetchPic`：按曲目 raw 的平台精确 ID 取词取图，顺序为脚本 `lyric`/`pic` action →
  any-listen → 内置平台原生实现（五个音乐平台：wy eapi + yrc、tx PlayLyricInfo + QRC、
  kg KRC、kw LRCX、mg MRC；B 站取 CC/AI 字幕转 LRC，**需扫码登录**，匿名时
  `subtitles` 恒为空；封面 wy 歌曲详情 / tx 专辑 mid / kg `get_res_privilege` /
  kw `pic.web` / mg 资源封面 / bili raw `pic`）。解码器在
  `lib/sources/builtin/*_lyric.dart` + `tx_qrc.dart`（zlib 走 FFI 原生实现）。
  内置派发的唯一实现（内置平台 switch + 结果缓存）在
  `lib/sources/builtin/builtin_lyric_dispatch.dart` /
  `builtin_pic_dispatch.dart`，与平台适配器同门。B 站登录后由组合根清
  `bili:` 缓存并强刷当前歌词；`LyricsService` 对未手动选择的跨平台缓存先试原生。
- **Lyrics source preference（同源优先）** — 两层含义：① 缓存命中前先判断：
  曲目原生源现在可用（B 站已登录）且缓存来源不是曲目源、非手动选择时，忽略
  跨平台缓存重试原生；手动选择的 `LyricCacheData.manual` 永远优先。② 缓存
  未命中时的名字回退：`LyricProvider.channelKey` 与曲目来源渠道一致时给 3s
  同源预算（命中即用），超时 / 空 / 抛错后才用其它渠道的首个非空结果；其它
  请求仍并行预取，不额外等第二轮网络。没有同渠道 provider 的曲目（B 站 /
  脚本 / 本地）保持「并行竞速、首个非空即返回」。
- **Cover backfill（封面补取）** — `lib/services/covers/cover_backfill_service.dart`：
  本渠道原生取图 → 本渠道名字搜索（2s 预算）→ 五个音乐平台并行按名字搜索并用
  `song_match.dart` 严格匹配兜底；播放补图与下载取图共用同一实例，本地 / 离线
  曲目不跨渠道，播放侧省流模式不发起请求；正结果缓存 10min，空结果不缓存
  （下次起播可重试）。
- **Lyrics source strategy（歌词来源策略）** — `lib/services/lyrics/lyrics_source_strategy.dart`
  + `lyrics_source_registry.dart`：「歌词换源有哪些来源」与 `LyricsService` 自动
  回退的唯一事实。每个来源声明渠道 key / `LyricProvider` / 是否参与自动回退 /
  渠道开关 / 可用性闭包；五个音乐平台沿用专用 provider，LRCLIB 固定兜底。
  `SongChannels` 中同时声明 `search` + `lyric` 的渠道自动获得通用
  `BuiltinLyricProvider`（当前为 B 站与汽水），新增渠道无需改 UI。B 站字幕只进手动
  换源（`autoFallback=false`：视频结果不是歌曲，自动竞速容易拿错），未登录时
  返回 `biliLoginRequired`，换源页把登录提示挂在 B 站分组标题右侧（单源筛选到
  B 站且无结果时放进空态提示），不发搜索请求；手动选择写
  `provider='bili'` + `manual=true`，不会被登录后的原生刷新覆盖。`forSession`
  同时把可用性闭包与 B 站字幕 provider 绑到注入的 `BiliSession`，并要求注入
  组合根的 `BuiltinTransport`；没有进程级默认注册表（`standard` 已删除），
  `LyricsService` / 换源视图都必须接收注册表或来源列表。
- **Lyrics manual search session（手动歌词换源会话）** —
  `lib/providers/lyrics_source_search_session.dart`：手动换源页的搜索与选择唯一
  实现——可用性每次读取时求值、逐来源状态 / 结果、失败来源重试、最佳匹配，以及
  「选中（只切态）→ 确认 → 取词 → 规范化 → `saveManual`」的两步结果类型（成功 /
  未找到 / 失败 / 忙 / 未选中）。逐源搜索协议（查询代际 / 失败重试 / 选中失效 /
  通知合并）委托 **Source fan-out session**，本类只叠加歌词侧口径。来源筛选也由
  会话持有（`activeSourceKey`，空串 = 全部）：跨搜索 / 选中保留，视图只读筛选并
  转发 `selectSource`，与音频换源的归属层一致。会话不碰
  Navigator 与 SnackBar；视图只渲染条目、提示并 pop。
- **Word timing（逐字时间轴）** — `lib/domain/models/lyric_line.dart`：`LyricLine.words`
  （`LyricWord`：绝对起止 + 文本）由 `lxlyric` 的 `<相对ms,时长ms>` 解析并对齐主行；
  歌词页当前行用 `KaraokeLyricText` 词级高亮（已唱 primary / 未唱 onSurface，
  采样间线性补间），桌面歌词同样按词渐染（原生 span），通知 / 蓝牙输出按行。
- **Lyric display lead（歌词视觉提前量）** — `lib/services/lyrics_display/lyric_timing_policy.dart::kLyricDisplayLead`：
  应用内歌词页 / 歌词选择页的行号查表与 `KaraokeLyricText` 插值目标统一加 200ms
  （正 = 提前）。补 450ms 切行淡入 / 字重过渡与 ≤4Hz 位置采样造成的滞后，同时抵消
  逐字补间恒定慢一拍；输出侧（桌面歌词 / 通知）仍只走 `offsetMs`。行号策略唯一在
  `LyricTimingPolicy`（`page` / `output`），页面不再各写提前量。
- **Desktop lyric clock（桌面歌词位置时钟）** — `android/.../lyrics/LyricClock.kt`：
  位置样本只做纠偏——先按 `positionAtEpochMs`（Dart 侧「该位置生效的墙上时刻」）
  补偿传输延迟，再按误差分档收敛（≤100ms 10% / 100–300ms 20% / >300ms 落位）；
  逐帧推进与位移跟随（`LyricSpring` 临界阻尼）由宿主 `LyricsOverlayView` 的帧循环
  统一负责，时基不随行视图重建。映射方式由 Dart 决定（`desktop.scrollMode`：
  跟随演唱 / 匀速），原生只执行。
- **Lyrics matching（歌词匹配）** — `lib/services/lyrics/lyrics_match.dart`：
  名字搜索候选按时长 ±5s、归一化歌名、歌手包含与版本词（live/伴奏/翻唱…）挑选；
  全部不匹配时回退首个候选（保持旧行为下限）。判定实现与换源共用
  `lib/services/song_match.dart`（唯一实现）。

## 评论

- **Builtin comments（内置评论取数）** — `lib/sources/builtin/comment_source.dart` +
  `{wy,tx,kg,kw,mg}_comment.dart` + `bili_comment.dart`：内置平台（五个音乐平台 +
  B 站视频）「热门 / 最新」分页取数的唯一实现，
  直接产出领域 `CommentPage`（不经 sources→data 映射层：评论没有脚本回传需求）。
  文本表情还原（wy `[名称]` / tx `[em]eXXXX[/em]`）、IP 归属、点赞、引用
  （wy `beReplied` / kg `pcontent`）与随列表返回的楼中楼（tx / kw / mg）在此归一化。
  B 站走 `pagination_str` 游标（热门 / 最新各一套），且请求不带 buvid Cookie
  （带 Cookie 会只回 3 条热评并置 `is_end`）；缺 `is_end` 时按下一页游标是否存在
  决定 `hasMore`，避免空游标让分页器死循环。
- **Comment cursor store（评论游标存储）** — `lib/sources/builtin/comment_utils.dart`：
  游标分页会话状态（wy 最新评论的 `cursor`、mg 最新评论的 `commentId`），
  按「曲目 + 页码」保存平台游标（取第 N 页读 key N，第 N-1 页写入），
  只保留最近两页 + 有限曲目数；缺游标时 mg 直接失败（不静默返回首页数据）。
- **Cached page service（分页缓存模块）** — `lib/data/catalog/cached_page_service.dart`：
  目录详情分页（专辑 / 歌手 / 评论）共用的缓存骨架（single-flight + LRU + TTL +
  `SourceFailure` 归一化 + 前缀失效 / 计数）。类型化适配器只提供取数函数与
  key / 前缀；缓存策略只有这一份实现，TTL / 容量由各适配器声明。
- **Comments service（评论服务）** — `lib/data/catalog/comments_service.dart`：评论分页的
  唯一取数入口（经 **Cached page service**，96 条 / TTL 5min），
  key 为 `comments:{source}:{songId}:{kind}:{page}`；`invalidateTrack` 供下拉刷新。
- **Comments session（评论会话）** — `lib/providers/comments_provider.dart`：热门 / 最新
  两个 tab 的懒加载、分页（跨页按 id 去重）、刷新与错误态；能力位 `capabilities.comment`
  决定入口显隐与「渠道不支持」空态。

## 专辑

- **Album（专辑模型）** — `lib/domain/models/album.dart`：专辑 id / 名称 / 歌手 /
  封面 / 年份 / 曲目（领域 `Track`）/ `hasMore`，不可变 + 值相等；年份从平台
  发行时间派生（解析失败为 null，UI 不展示）。
- **Builtin albums（内置专辑取数）** — `lib/sources/builtin/album_source.dart` +
  `{wy,tx,kg,kw,mg}_album.dart`：五个音乐平台按专辑 id **精确拉取**（不再用专辑名搜索
  兜底）的唯一实现，解析直接产出领域 `Album`（曲目经 `track_mapper` 原样透传
  payload）；真实响应快照在 `test/fixtures/albums/`（抓取脚本
  `tool/gen_album_fixtures.mjs`），端点均需真机复验。B 站没有专辑实体，不注册
  `album` 适配器（`capabilities.collection` 为 false）。
- **Album service（专辑服务）** — `lib/data/catalog/album_service.dart`：专辑分页的
  唯一取数入口（经 **Cached page service**，64 条 / TTL 10min），
  key 为 `album:{source}:{id}:{page}:{limit}`；取数函数由组合根注入
  `SourceManager.fetchAlbum`（服务不依赖 sources 层）。
- **Collection routing（集合路由）** — `MusicSource.collection(CollectionRef)` 在
  能力位 `capabilities.collection`（仅内置音乐五平台；B 站 `collection=false`）为真时
  转发 `SourceManager.fetchAlbum` 并映射为 `CollectionPage`；目前只支持 `album` 类型，
  playlist / artist 与 LX 脚本 / any-listen / local 一律 `SourceFailure(unsupported)`。
- **Album entry（专辑入口）** — 歌曲信息页「专辑」行：`track_mapper` 派生的
  `Track.platformAlbumId`（wy/kg/kw/mg `albumId`、tx `albumMid`）与能力位双判定为真时
  变为可点行（副标题「查看专辑」），否则保持只读信息行。专辑页曲目行与搜索结果 /
  歌手页同款（`TrackMenuTile`：行动作菜单收藏 / 加入列表，触摸端行尾 ⋮ /
  桌面右键菜单），时长展示统一走 `utils/duration_text.dart`（未知时长不占行尾）。

## 歌手与歌词搜索

- **Artist page（歌手页）** — `lib/pages/artist_page.dart`（头部头像 / 名字 / 简介 +
  播放全部 / 加入列表 + 曲目列表）；曲目行与搜索结果行同款 `TrackMenuTile`
  （行动作菜单收藏 / 加入列表：触摸端行尾 ⋮、桌面行表面右键），入口：歌曲信息页
  「歌手」行、搜索结果行内歌手名、
  搜索「歌手」类型条目；取数走 **Artist service（歌手服务）**
  `lib/data/catalog/artist_service.dart`（经 **Cached page service**，64 条 /
  TTL 10min，key `artist:{source}:{id}:{page}:{limit}`，注入
  `SourceManager.fetchArtist`），页面正文由 **Paged track collection** 承担。
- **Builtin artists（内置歌手取数）** — `lib/sources/builtin/artist_source.dart`
  （`BuiltinArtists` 调度）+ `{kw,kg,tx,wy,mg}_artist.dart` + `bili_artist.dart`：
  五个音乐平台的歌手搜索与「详情 + 歌曲」以及 B 站 UP 搜索 / 资料 / 投稿的唯一实现
  （解析直接产出领域 `ArtistSummary` / `ArtistDetail`）；
  真实响应快照在 `test/fixtures/artists/`（抓取脚本 `tool/gen_artist_fixtures.mjs`）。
  平台降级口径：kg 歌手搜索无总数（单页 10 条）、tx 歌手歌曲 `begin` 无效（单页约 60 首，
  `hasMore=false`）、mg 歌手详情无简介（`description` 空串）；B 站空间投稿风控
  （`-352` / 空 `vlist` + `count>0`）回退全站视频搜索并按 mid 过滤。
- **Artist capability（歌手能力位）** — `SourceCapabilities.artist`：歌手搜索 +
  歌手详情统一切换；内置平台（五个音乐平台 + B 站 UP）与 `search` 同门
  （`BuiltinArtists.isSupported` 且取数可用），脚本源 / any-listen 为 false →
  搜索分段与歌手行入口自动降级为只读
  （不与路由撒谎：能力位为真 ⇔ `searchArtists` 不会必然失败）。
  **Lyric capability（歌词能力位）** `SourceCapabilities.lyricSearch` 同门
  （`BuiltinLyricSearch.isSupported` + 脚本可取链）；B 站没有按歌词搜歌，
  `lyricSearch=false`。
- **Lyric search（按歌词搜歌）** — `lib/sources/builtin/lyric_search.dart`
  （`BuiltinLyricSearch` 调度 + `SourceLyricHit{track, snippet}` / `LyricSearchPage`）
  + `{kw,kg,tx,wy,mg}_lyric_search.dart`（kw `stype=lyric` 模糊匹配 / kg `lyric_search` /
  tx `search_type=7` / wy `type=1006`（ids → `v3/song/detail` 补规范 raw）/
  mg `searchAll` + `lyricSong=1`）；骨架复用搜索的请求 / 校验策略
  （`builtin_search_runner.dart::BuiltinCall` + `sendBuiltinCall`，歌词侧 runner 见
  `builtin/lyric_search_runner.dart`；kw 伪 JSON 容错与 wy ids → detail 保留自定义
  流程）。真实响应快照在 `test/fixtures/lyric_search/`
  （抓取脚本 `tool/gen_lyric_search_fixtures.mjs`）。命中片段作为结果行副标题。
- **Single-channel search（单渠道搜索）** — 只搜当前渠道；
  `activeSourceKey` / `activeSource` 直接读 **Channel selection module**（不再维护
  第二份渠道状态），`hasActiveSearchSource` = `supportedKinds.isNotEmpty`
  （已注册但能力位全 false 的渠道仍算不可搜索）。渠道变化由 **Search session**
  清空旧结果并按当前关键词重搜；脚本晚到后能力补齐也会主动补搜。
  当前渠道不可搜索时清空结果、不发请求，由 UI 展示「当前渠道不支持搜索」空态
  （ADR-0019）。
- **Search session（搜索会话）** — `lib/providers/search_session.dart`：关键词、
  当前类型、三类结果控制器、防抖 / 提交 / 清空 / 切类型 / 渠道与来源变化的唯一
  策略点；`SearchProvider` 只是薄委托 + 播放出口。`SearchInputBinding` 把会话
  关键词绑到宿主的 `TextEditingController`（资料库 tab 与 Ctrl+F 共享同一会话，
  不再各留文本镜像）；`SearchProjection` / `SearchPreviewSession` 一次取齐结果、
  预览排序、空态与键盘高亮，不挂遮罩也能单测。能力位 → 搜索类型的唯一映射是
  `SourceCapabilities.searchKinds`。
- **Search results module（单渠道结果模块）** — `lib/providers/search_results.dart`：
  `SearchResults<T>` 是某一搜索类型（单曲 / 歌手 / 歌词）的不可变快照（keyword /
  items / failure / page / total / hasMore / isLoading / isLoadingMore /
  loadMoreFailed / isEmpty），`SearchResultsController<T>` 是唯一状态机：持有
  `PagedListController`、当前关键词、失败归一（同一异常只记一次日志）与迟到渠道
  补首屏（`ensureFirstPage`）。`search(keyword)` / `loadMore()` / `retry()` /
  `clear()` 都没有来源参数；首屏失败重试首屏，追加页失败重试下一页。provider
  按 `SearchKind` 各持一个控制器，UI 只读对应类型的快照。
- **Search kind（搜索类型）** — `lib/domain/models/catalog.dart::SearchKind`
  （`song` / `artist` / `lyric`）：搜索页分段（`M3ESegmentedButton`，按当前渠道能力位
  显隐）；每种类型一个 **Search results module** 控制器（切类型才请求、换词清空所有
  类型），互不共享关键词 / 页码 / 失败。当前渠道不支持目标类型时回退到第一个支持的
  kind（优先 song）。端口 `MusicSource.searchArtists` / `searchLyrics` 经 `CatalogService`
  （缓存 key `search:{source}:artist|lyric:...`，与单曲共用 5min 缓存实例）路由。
- **Search assist（搜索辅助）** — `lib/domain/search/search_assist.dart` +
  `lib/providers/search_assist_controller.dart` + `lib/widgets/search_assist_panel.dart`：
  Ctrl+F 与资料库搜索 tab 共用的建议 surface。不保存任何搜索历史；空词聚焦显示
  发现页缓存的热搜芯片（≤6），输入时从热搜词生成 ≤6 条精确 / 前缀 / 包含建议；
  零结果纠错只对成功的单曲搜索给出一个 bounded Damerau-Levenshtein 候选，绝不
  自动改写输入。聚焦 / 输入 / 提交都不发网络请求（热搜只读缓存）。
- **Annual listening report（年度听歌报告）** — 统计页内的只读年度视图：
  `lib/domain/models/annual_report.dart` 负责窗口 / 月度 / 平台 / 连续天数 /
  覆盖与纠错聚合，`AnnualReportProvider` 调度年份与统计变更，报告页是设置子页
  （无新导航目的地），`lib/services/annual_poster_service.dart` 离线渲染
  1440×1920 海报。入口年份来自统计页 `ListeningStatisticsView.snapshot.daily`
  （全量日历 rollup），`now` 与页面高亮共用同一次加载的窗口，12–1 月高强调；
  报告只读既有 `play_events` / `play_tracks`，不新增表 / 列、
  不改口径，Top 50 经既有资料库导入引擎存成歌单。
- **Search row（搜索结果行）** — `lib/providers/search_row.dart` 的 `SearchRow`：
  单曲 / 歌词搜索结果的唯一形状（领域 `Track` + 可选 `lyricSnippet`）。搜索行从
  `CatalogService` 到会话、投影、播放全程只持领域 `Track`：`SearchRow.track` 就是
  分页条目本身（payload 原样），不再维护旁路 `SourceTrack` 列表或做
  `Track → SourceTrack → Track` 往返。`SearchProvider.playItem` 取当前渠道该类型的已加载行组成队列（不混平台），
  按 `TrackId` 定位下标后交给 `PlaybackProvider.playDomainTracks`；行、队列与播放
  身份同源。UI 不再解码 `Map<String, dynamic>` 或 `_sourceTrack` 私有键，
  收藏 / 加入列表走与其他列表相同的 `Track` 入口。
- **Search results surface（搜索结果面）** — `lib/widgets/search_results_view.dart`：
  搜索结果两种宿主（资料库结果页 / 桌面全局搜索遮罩）的唯一实现。`SearchRow` →
  `TrackRowModel` 的行映射（歌词片段副标题 / 歌手链接 / 「未知歌手」兜底）、类型分段
  （按当前渠道能力位显隐）、失败重试 / 空态 / 加载态、曲目行操作菜单（触摸端 ⋮ /
  桌面右键）都只在这里维护；宿主只传 `SearchResultsVariant`（`page` / `docked`）、
  滚动控制器、同一个 `SearchSession` 与导航回调（播放 / 打开歌手 / 查看全部）。
  结果面只呈现
  当前类型的一份结果快照，保留表头与触底自动分页；`docked` 最多预览 8 行，以
  「查看全部结果」出口收尾；遮罩里的歌手行仍走「查看全部结果」而不是直接进歌手页。
- **Builtin platform failure（内置平台失败助手）** — `builtin_search.dart::builtinPlatformFailure`：
  专辑 / 歌手 / 歌词等内置接口「业务拒绝 / 字段缺失」的统一失败（`unknown` + 可重试），
  各模块旧助手（`albumPlatformFailure` / `artistPlatformFailure`）委托同一实现。

## 资料库

- **Library store（资料库端口）** — `lib/domain/ports/library_store.dart`：领域意图
  （历史 / 列表 / 曲目 / 收藏 / 导入）+ 类型化变更事件；调用方不感知存储形状
  （列名 / `sortOrder` / 墓碑 / 保留行名）。实现 `lib/data/library_repository.dart`
  同时兼同步面（见下条）。
- **Playlist metadata（列表元数据）** — `PlaylistInfo.description / folder /
  coverKey / syncId`：描述与分组是列表行上的普通字段，分组没有实体；描述编辑
  入口已移除（数据 / 同步字段保留，不再展示），封面字节走 `CustomCoverStore`
  （含 GIF / WebP 动图），列表只保存 `playlist:<syncId>` 指针。M3U / PLS 编解码在
  `services/playlist/playlist_file_codec.dart`，导入解析在
  `services/playlist/playlist_import_service.dart`；取舍见 ADR-0022。
- **Library sync store（资料库同步端口）** — `lib/domain/ports/library_sync_store.dart`：
  类型化同步记录出 / 入（`PlaylistSyncRecord` / `PlaylistTrackSyncRecord` /
  `PlayHistorySyncRecord` / `SyncTombstoneRecord`，定义在 `device_sync.dart`）；
  列名、行结构与墓碑表只在实现内部；同步适配器只依赖本端口。
- **Library write engine（资料库写入网关）** — `lib/data/library_write_engine.dart`：
  本地变更五步仪式（发号 → 写行 → journal 记录 → 墓碑 → 变更事件）的唯一实现；
  意图方法（`addHistoryEntry` / `replacePlaylistTrack` / `deletePlaylist` /
  `toggleFavorite` / `importPlaylistTracks`…）是 data 层内部 API，
  `LibraryRepository` 的公开写方法只做委托，读路径与同步面仍在仓库。同步面
  （应用远端记录）不走仪式：不发号、不追 journal、版本从远端取，只复用网关的
  墓碑行形状、历史墓碑清除与 syncId 补齐原语。两处既有口径显式保留并在网关内
  注明：导出前补 syncId 不发号（靠 `syncFingerprints` 的 syncId 计数条款补偿）、
  导入路径不追 journal。
- **Library change（资料库变更事件）** — sealed `LibraryChange`（history /
  playlists / playlistTracks(id) / favorites / import）：`changes` 广播的载荷，
  类型即失效范围；取代 `Stream<void>` + 事后回读 `lastChangeKind` /
  `lastChangePlaylistId` 的侧信道（异步边界后读到的是「最近一次」而不是「本次」）。
- **Library row mapping（资料库行映射）** — `PlaylistTrack.fromTrack` /
  `PlayHistoryEntry.fromTrack`（`lib/domain/models/library.dart`）：领域曲目 →
  `playlist_tracks` / `play_history` 行的唯一字段策略（sourceKey/id、标题、
  `artistLabel`、专辑空串回退、封面 URI、时长、payload 浅拷贝），两种行只差
  位置与内容时间。播放观察者、换源写回、加入列表都经工厂，不再手拼行；
  `PlaylistTrack.fromHistoryEntry` 只负责反向（历史条目 → 列表行）。
- **Favorites（收藏）** — 领域概念 `PlaylistInfo.isFavorites`；存储层保留行名
  `__favorites__` 只在实现内部（UI 文案走 l10n，调用方不再按名字比较）。
  收藏的规范键集合、顺序行、计数与版本只有一个持有者（见下条）。
- **Favorite fact（收藏事实）** — `lib/data/library/favorite_fact.dart`：
  收藏键 / 顺序行 / 计数 / 版本的唯一持有者，也是收藏写入的唯一落状态路径
  （仓库写仍经 `LibraryStore`）。模块内部负责整表读取的代际与在途切换重放、
  计数优先级（整表键 > 已加载行 > 清单计数 ± 净变化）与行插入顺序
  （`sortOrder` → `addedAt`）。对外是 `contains` / `rows` / `rowsVersion` /
  `count` / `revision`、`bindPlaylist`、`ensureLoaded` / `reload` /
  `adoptRows` / `releaseRows` / `invalidate` / `applyChange`、`toggle` /
  `addAll` / `removeAll` 与变更通知；重放缓冲、计数候选与比较器不进入公开
  接口。浏览索引的惰性 raw 行不能直接换成列表行，经同文件的纯函数
  `applyFavoriteToggleToProjection` 复用同一份插入规则；provider 不暴露事实
  实例的写入口。
- **Library mutation gateway（资料库变更网关）** — `lib/providers/library_provider.dart`：
  收藏 / 播放历史 / 列表写入的唯一实现。收藏唯一入口 `toggleFavoriteTrack(Track)`
  （播放页不再直连 `LibraryRepository`）；批量操作按 `PlaylistTrack` 规范形状，
  `PlaylistTrack.fromHistoryEntry` 负责历史条目转换。收藏页批量 / 行写入统一返回
  `LibraryMutationOutcome`（applied / unchanged / failed）：失败在 provider 边界
  收口成 failed（原始异常只进日志），乐观更新回滚，选择只在成功后才清空。
- **Favorite toggle outcome（收藏切换结果）** — `lib/providers/library_outcome.dart` 的
  `FavoriteToggleOutcome`：`toggleFavorite` / `toggleFavoriteTrack` /
  `toggleFavoriteSourceTrack` 的唯一结果类型。成功带切换后的状态，失败带切换前的
  状态（缓存与图标不翻转）；仓库异常在 provider 边界收口。
- **Favorite action（收藏动作）** — `lib/widgets/favorite_action.dart`：收藏意图与
  反馈的唯一实现。`toggleLibraryFavorite` 走 `LibraryProvider.toggleFavoriteTrack`；
  `FavoriteFeedback` 显式区分确认（菜单行：成功 + 失败）与仅失败（播放页心形 /
  AI / 发现行：图标态即成功反馈）；`FavoriteHeart` 是心形图标 / 语义标签 / 颜色的
  唯一映射。写路径、乐观更新与回滚仍归 provider，触感留在各宿主。
- **Add-to-library flow（加入列表流程）** — `lib/widgets/add_to_library.dart`：
  选择目标 → 写入 → 解析新建列表名 → 反馈的唯一实现；收藏页与发现页共用。
- **Track handoff（曲目交接）** — `lib/widgets/track_handoff.dart`：把「一组曲目」
  交给播放或资料库的唯一实现。播放意图负责空列表 no-op、触感、洗牌先落模式再
  装载、起播下标夹取 / 随机、上下文名 trim + 回退与列表快照；加入列表意图用同一
  `addedAt` 批量转 `PlaylistTrack`，并复用 Add-to-library flow。专辑 / 歌手 /
  发现详情 / 曲目菜单 / 发现单曲只说意图，不再各写
  `setPlayMode → playDomainTracks` 与 `PlaylistTrack.fromTrack`（生产代码唯一
  调用点）；发现详情经 `DiscoverProvider.domainTracksOf` 把 `DiscoverTrack`
  归一为领域曲目后走同一交接。
- **Channel selection module（渠道选择模块）** — `lib/providers/channel_selection.dart`：
  全局当前渠道的唯一持有者（key / `kDiscoverChannelKey` 持久化 / 跨设备 reload /
  失效回退规则）。`DiscoverProvider.channelKey` 与 `SearchProvider.activeSourceKey`
  都是它的只读投影，UI（资料页下拉 / Ctrl+F chip）切换只调 `select`。异步恢复
  与 reload 带代际守卫，不覆盖用户刚做出的选择；`ensureValid` 只在有效 key
  列表非空时把失效项换到第一个有效项，音源未初始化 / 脚本激活中（有效列表为空）
  不回退，避免冲掉保存的脚本渠道。`initialKey` 显式指定时不被异步恢复覆盖。
  模块不订阅音源状态：回退规则由资料页在渠道缺失且音源就绪时触发，不随音源
  通知自动改渠道。
- **Channel selection（渠道选择）** — 当前渠道只有 Channel selection module 一份
  状态，同时决定热榜 / 歌单与搜索；发现内容与搜索都订阅同一实例，不再由组合根 /
  资料页 / Ctrl+F 手工同步两份 key。停用 / 删除后的回退规则在模块 `ensureValid`，
  触发时机仍是资料页（渠道缺失且音源就绪时 post-frame）；搜索侧保持失效 key、
  只清空结果，不自动改搜其它渠道。顶部渠道下拉在所有 tab（含搜索）左侧常显，tab 栏
  用 `M3ETabsAlignment.fill` 吃满剩余宽度；当前渠道
  任一搜索能力（song / artist / lyricSearch）都没有时才隐藏搜索 tab，Ctrl+F 显示
  「当前渠道不支持搜索」空态。
- **Leaderboard cover（榜单封面）** — `DiscoverProvider.loadLeaderboardCover` 按
  board.id 缓存成功结果 / single-flight（失败不缓存，可下次重试）；平台轻量接口优先
  （wy `coverImgUrl`、tx `topInfo`、kg `rank/info.imgurl`、kw `bang_info.pic`、
  mg `columnInfo.columnPicUrl`），接口正常但字段缺失时用首曲封面兜底（B 站榜单即此
  路径）；有轻量接口的渠道请求异常时不回退完整曲目列表，避免并发拉全量榜单。都没有
  则平台色 + 榜单图标占位。磁贴只给可见项按需加载；榜单详情页复用同一份缓存 /
  future，封面未就绪不阻塞曲目首屏。
- **Playlist tracks view（列表曲目视图）** — `LibraryProvider.playlistTracksView` +
  `ensurePlaylistTracks`：页面只读 `PlaylistTracksView`（`tracks` + `LibraryReadState`
  的 loading / ready / failed）并请求加载，不再探测 `cachedTracksOf` /
  `isPlaylistLoading` 之类的缓存内部。列表清单 / 历史同样暴露 `playlistsState` /
  `historyState`：首次读取失败是 failed（可重试），已有旧缓存则保持 ready 展示旧值。
- **Library read projection（资料库读投影）** — `lib/providers/library_read_projection.dart`
  的 `ReadReconciliation<T, W>`：一个视图「读快照 vs 写入 / 其它读」的唯一仲裁。
  持有代际 / 在途 / 缓冲写回放 / quiet vs explicit / 失败阶段；值合并、写入重放与
  失败形态由持有方注入策略。播放历史 / 列表清单 / 列表曲目各持一份；收藏键与
  收藏行不在这里，归 **Favorite fact**（同一套方向性规则在模块内实现）。
  `LibraryProvider` 只做扇出与变更网关，不再各写一套 generation / pending 状态机。

## 换源

- **Source fan-out session（跨来源扇出会话）** — `lib/providers/source_fan_out.dart`：
  跨来源并行搜索的唯一协议（查询 trim / 空查询清空、查询代际丢弃旧响应、逐源
  idle / loading / loaded / error / unavailable 状态、逐源结果、失败集合与只重试
  失败源、选中项随所属来源结果替换而失效、dispose 安全）。通知节拍也在这里统一：
  查询开始 / 清空 / 选中变化立即通知，同一轮事件循环内的来源完成合并为一次通知。
  来源适配器是 `FanOutSource`，逐源执行体是 `FanOutRun`；协议同时支持单发与
  分页执行体，当前生产消费面使用单发（换源 / 手动歌词换源）。两个消费面只叠加
  自己的口径：**Source swap** 提供音源描述符、种子 URI 排除与分组，**Lyrics
  manual search session** 提供歌词来源策略、不可用原因与最佳匹配；搜索页已改走
  **Search results module**（单渠道），不再经过扇出会话。来源筛选归消费面自己的
  会话（`activeSourceKey`，空串 = 全部），视图只渲染并转发 `selectSource`，两侧
  没有「一个在 provider、一个在 widget State」的差异。
- **Source swap（换源）** — `lib/providers/source_swap_provider.dart` + 
  `lib/widgets/source_swap_view.dart`：按种子曲目「歌名 + 歌手」在可搜索音源
  并行检索（逐源就绪即填充、单源失败隔离；搜索协议见
  **Source fan-out session**）。页面搜索栏可改关键词重搜，来源
  默认「全部」并按来源分组展示，也可切单源；音频 tab 点候选即试听（单曲
  「换源试听」），确认后原位替换。**保留种子源**（种子曲目自身按 URI 排除；
  同一渠道可能有其它版本 / 投稿）；B 站曲目的 artists 是 UP 主、不当歌手关键词
  （只搜标题）——关键词与候选来源由 **Swap query planner** 统一规划。入口：收藏页合集
  （收藏 / 历史 / 自建列表）行动作（移动端行尾 ⋮ / 桌面右键菜单）/ 播放页
  seek 行（队列入口）；本地歌曲不含换源（本地文件无在线音源可换）。
- **Swap query planner（换源查询规划）** — `lib/services/source_swap/swap_query_planner.dart`：
  一次换源查询的关键词与候选音源（启用 + 有搜索能力，注册表顺序）的唯一入口。
  默认关键词「标题 + 歌手」；B 站种子的 artists 是 UP 主，只搜标题。手动换源、
  自动换源与封面补取共用同一份规划；自动换源额外把种子源与 provenance 放进排除
  集合。歌词侧的同名概念是 **Lyrics source strategy**（渠道 → `LyricProvider`）。
- **Swap placement（换源写回位置）** — `SourceSwapPlacement`：`playlist`
  （收藏/自建列表，仓库事务保 `sortOrder`/`addedAt`）、`history`（保 `playedAt`：
  行与同步日志都沿用旧值，`replacement.playedAt` 不参与）、
  `queue`（仅播放队列，不落库）。库内替换与队列跟随**解耦**：队列中同 id 曲目
  命中才跟随（`PlaybackFacade.replaceQueueTrack`），未命中不算失败。
- **Song match（歌曲匹配）** — `lib/services/song_match.dart`：LX `findMusic`
  判定的唯一实现（时长 ±5s、归一化歌名/歌手/专辑、版本词一致、三阶优先级）。
  两种消费面：歌词搜索（非严格，未命中回退首候选）与自动换源（严格，未命中
  返回 null —— 宁可不换，不换错）。
- **Auto source swap（自动换源）** — `lib/services/source_swap/auto_source_swap_service.dart`
  + `lib/playback/playback_error_recovery.dart` 的恢复策略：原地重取与整首重试仍
  失败后跨源严格
  找回并**静默**替换队列曲目（对齐 LX）；替换经 `PlaybackCommandPort.replaceQueueTrack`
  （live 由协调者转发 facade 并返回前提交会话，恢复态 / 未命中 no-op——自动换源
  只由真实播放失败触发，不改保存的恢复会话）；provenance（每个曲目的已尝试来源）
  保证级联每源至多一次、有界（上限 64 条）；开关 `SourceSwapSettings`（默认开，
  设置 › 音源与在线服务）。本地文件与 cancelled / unsupported 失败不换源。

## 听歌统计
- **Listening statistics snapshot（统计快照）** — `ListeningStatisticsSnapshot`：
  一次范围查询的全部聚合（汇总 / 榜单 / 日历 / 作息热力图 / 来源分布）；
  `PlayStatisticsRepository.snapshot(since:)` 并发取回，统计页只渲染它。
- **Play statistics range（统计范围）** — `PlayStatisticsRange`（周 / 月 / 全部）
  + 扩展 `startOf(now)` / `sinceMs(now)`：范围 → 时间窗口的唯一映射
  （本地时间）。
- **Listening statistics window（统计窗口）** — `ListeningStatisticsWindow`
  （`lib/services/statistics/listening_statistics.dart`）：一次加载的范围 + 唯一
  `now`；查询起点、日历高亮、今天与年度入口都从它派生，避免跨午夜时各读一次墙钟。
- **Listening statistics view（统计视图）** — `ListeningStatisticsView.from(snapshot,
  window)`：把快照投影成日历值（时长 / 次数）、稠密 7×24 矩阵、首播事实
  （`firstPlayedAt` / `firstDay`）、年度入口（同一窗口的 `now`）与海报的 168 槽
  时长矩阵；页面 / 海报 / 年度入口只消费这一份投影。
  provider 只在加载被接受时同时替换快照与窗口，失败或过期结果不推进窗口；
  导出文件名与载荷 `exportedAt` 也取已接受窗口的 `now`，不另读墙钟。
- **First played（首播事实）** — `PlayStatisticsSummary.firstPlayedLocal`、
  view 的 `firstPlayedAt` / `AnnualStatisticsSnapshot.firstPlayedAt`：全局首播的
  本地时刻（不受范围过滤影响）；统计页「数据起始日」、日历起点与年度报告覆盖
  起点共用这一份事实，年度域不再从 `summary.firstPlayedAt` 反推。
- **Qualified play（有效播放）** — 口径唯一在 `PlayStatisticsLimits`：
  `qualifiedThresholdMs(durationMs)` / `isQualified(...)`
  （`listenedMs ≥ min(30s, 50% × 时长)`，奇数时长向上取整）；SQL 谓词与
  AI 跳过判定都从它派生，SQL↔Dart 一致性由
  `test/statistics_test.dart` 用同一批 fixture 行钉住。
- **Statistics sync store（统计同步存储）** — `lib/domain/ports/statistics_sync_store.dart`
  + `lib/data/sync/statistics_sync_store.dart`：`StatisticsSyncEvent` 是类型化的已收尾
  事件（`syncKey` + 版本三元组；`startedAt` / `endedAt` 只是内容时间）；读面
  `StatisticsSyncStore` 拥有导出缓存与廉价指纹、本地下载
  曲目过滤与按 `syncKey` 的合并应用。写面 `StatisticsSyncWriter` 把事件行的创建
  （`startEvent`，含 `syncKey` / 来源设备）与收尾取号 / 日志 / 导出缓存维护收进
  store；`PlayStatisticsRepository` 只依赖 writer，不再 import 同步 wire 模型或
  自己拼同步列。`StatisticsSyncAdapter` 只是「类型化事件 ↔ `SyncRecord`」的映射。


- **Play event（播放事件）** — `play_events` 一行 = 一次播放尝试（append-only）：
  **真正出声才开行**（首个 `position > 0` 的 tick）；切歌 / 播完 /
  单曲循环每遍 / 位置回到开头（restart）/ 停止各收尾一行；暂停不切断；
  进程被杀由启动时 `closeStaleEvents()` 收尾为 interrupted。曲目元数据与取链
  参数在 `play_tracks`（每曲一行，`raw` 为 gzip 字节，供统计页点播）；本表只存
  事件的 `trackId`。与「播放历史」（`play_history`，最近播放 500 条）
  是两套数据。
- **Statistics capture（统计采集）** — `lib/services/play_statistics_service.dart`：
  纯观察者（组合根接 `PlaybackProvider` 快照 + position 两根监听，零改动
  `lib/playback`）；`PlayStatisticsLimits` 是口径常量唯一来源
  （有效播放 = `min(30s, 50%×时长)`；完整播放 = 末尾容差 1s），全部
  **查询时计算**、不改数据（口径变化不需要回填）；采集开关默认为开。
- **Listening stats page（听歌统计页）** — `lib/pages/play_statistics_page.dart`
  （barrel；实现拆在 `lib/pages/statistics/`）+
  `lib/providers/play_statistics_provider.dart`：范围切换（近 7 天 / 30 天 /
  全部）只作用于汇总/榜单；**日历热力图固定全量历史**，范围切换只做高亮。
  页面渲染 provider 接受的 `ListeningStatisticsView`，不自行重算日历 / 矩阵。
  形状与色阶约定见 `lib/widgets/statistics/listening_heatmap.dart`
  （格子静默 `square`、悬停/按压 morph `puffy` 放大，色阶 = `primary`
  四档 alpha，空日 `surfaceContainerHighest`）。
- **Listening export（听歌数据导出）** — `lib/services/play_statistics_export.dart`：
  面向 AI 消费的 JSON（汇总/榜单全量 + 最近 2000 条明细、**不含 raw**、
  带 `instructions` 提示语）；只出不进，不并入 `molia_backup` 备份。

## AI 推歌

- **AI DJ mode（AI 推歌模式）** — `lib/providers/ai_dj_provider.dart` 与
  `lib/providers/ai_dj_history_controller.dart`：`AiDjProvider` 负责命令编排，
  `state` 暴露不可变 `AiDjState`（UI 经 `aiDjProvider` 读快照、经
  `aiDjControllerProvider` 发命令；生成编排在执行器、电台会话在
  **AI radio session**、反馈账本在 **AI feedback book**，见下条）；
  `AiDjHistoryController` 独占**当前推荐（active batch）**、**历史推荐**及保留策略。
  `enabled` = 功能启用（持久化；退出队列不关功能）；`status` = 电台状态
  （off/preparing/playing/error：播放全部或点某首才接管队列）。只有显式
  「生成推荐 / 换一批」才切换 active；历史「播放这批 / 设为当前」也会切换。
  跳过 = 切走时未达 `min(30s, 50%×时长)`（复用统计口径，**只做曲目级排除**）；
  喜欢 = 收藏；「不感兴趣」= 列表移除 + 长期记忆（可撤销）；显式生成有
  阶段进度与取消；退出保留队列。播放快照/进度由组合根接进控制器。
- **AI generation request（生成请求）** — `lib/services/ai/ai_generation_request.dart`：
  一次生成的全部输入（偏好 / 合并反馈 / 排除项 / 数量）的唯一值对象。预览、显式
  生成、换一首、静默补歌与重找未解析都从同一组装点构造，调用点不再各自拼
  `preferences` / skipped / liked / exclude*；列表在入口复制为不可变。
- **AI generation executor（生成执行器）** —
  `lib/services/ai/ai_generation_executor.dart`：token / epoch / 取消 / 忙碌位 /
  可见进度的唯一持有者。三条 lane：显式（可见、可取消、互斥）、换一首（不可取消、
  行内进度）、静默补歌（无可见进度、显式操作可抢占）；「空批次 = 失败」的提交
  不变量也在这里统一（重找未解析可选保留空结果）。进度走独立
  `ValueListenable<AiGenerationState>`，provider 的聚合通知只转发忙碌位 /
  行内替换的离散变化（进度分片由 `generationState` 自己通知窄订阅者）。
- **AI radio session（电台会话）** — `lib/providers/ai_radio_session.dart`：
  `off / preparing / playing / error` 状态机、当前曲目跟踪、切歌跳过判定、退出 /
  外部停止、低水位判定、队列操作互斥位与静默补歌失败计数的唯一持有者；只依赖
  live 快照与播放 / 资料库 provider，不自己广播（provider 统一通知）。
- **AI feedback book（反馈账本）** — `lib/providers/ai_feedback_book.dart`：
  本轮跳过 / 喜欢、长期反馈记忆、待回流喜欢与撤销栈的唯一实现；
  `mergedForPrompt` 一次给出提示词需要的合并反馈，持久化回调只递增偏好版本。
- **AI radio queue（电台队列视图）** — `lib/services/ai/ai_radio_queue.dart`：
  每次从 live 快照派生 `upcoming` / `contains` / `missing` / `queuedAmong`，不持有
  计数器；`queuedCount` = 当前及之后仍在队的 AI 曲目数（页面「队列中还有 {count}
  首推荐」），随播放递减，不是累计加入数。
- **当前推荐（active batch）** — `AiDjBatch` / `AiDjState.recommendations`：
  AI 页与发现页轮播展示的那一批；持久化在推荐历史索引的 `activeBatchId`，
  启动时只加载它（详情懒加载）。换一批后旧 active 留在历史，不丢数据。
- **历史推荐（recommendation history）** —
  `lib/services/ai/ai_recommendation_store.dart` + `lib/pages/ai_dj_history_page.dart`：
  索引键 `ai_dj_history_index_v1` + 每批一个文件
  `<appSupport>/ai_history/<sha1(id)>.json`（旧版 `ai_dj_history_batch_v1:<id>`
  键首次读取时迁移为文件后删除）；
  保留 20 批 / 400 首 / 30 天，active 永不自动清理；删除 active 回退最近一批，
  清空历史保留 active。索引与批次载荷的写序统一为「先写索引、后删载荷」
  （删除 / 清空 / 保留裁剪都一样），孤儿载荷无害。旧单批键 `ai_dj_pending_batch_v1`
  不再读取、不迁移，`AiDjOrigin.restored` 已删除。历史批次只读（可播放 /
  加队列 / 设为当前 / 删除），不在历史里编辑反馈。历史随 `aiDj` 同步类别跨
  设备同步：每批一条记录（内容哈希取版本、删除写墓碑），active 指针独立
  记录；首次为空的 active 用零值戳，避免新设备加入时清掉对端的当前推荐。
- **批次（batch）大小** — 24 / 48 / 96，默认 24，存在
  `AiPreferences.batchSize`；影响 LLM `count`、历史元数据与自动补歌数量，
  「换一首」固定 1；改动只对下一次生成生效。
- **静默补歌（silent auto-feed）** — 队列剩余 ≤5 首、当前上下文为
  `kAiDjContextName` 且功能启用时，后台生成一批并追加队尾 + 写历史
  （`origin=autoFeed`）。不设置 `AiDjProgress`、不显示状态卡 / 骨架 / toast /
  队列计数，**不切换 active**；生成完成时队列已播完则从新追加的第一首静默续播。
  连续 3 次失败停止自动补歌（只留内部错误状态）；显式操作优先并可取消在途
  静默任务。手动「补一批到队尾」是显式操作（可显示进度），同样不切换 active。
- **推荐偏好（recommendation preferences）** — `AiPreferences`：批次大小、
  自动补歌、风格 / 场景 / 语言 / 年代 / 探索度 / 只推荐没听过的 / 补充要求、
  发送范围、种子快照；JSON 持久化在 `kAiDjPreferences`
  （`SyncCategory.settings`）。偏好页即时保存（没有保存按钮），改动只影响
  下一次生成，不自动消耗额度。
- **发送范围（upstream scope）** — `TasteProfileBuilder` 按 `AiPreferences.sections`
  裁剪上行数据（紧凑行格式）：汇总统计 / 常听歌手 / 常听歌曲 / 常听时段 /
  已听过（最近播放与已听清单合并去重，最多 100 首）/ 收藏歌曲 / 自建歌单，
  默认全部开启；本地去重仍读最近 500 首播放。
  收藏最多 100 首；自建歌单最多 10 个、每单 20 首、总计 100 首；只发歌名、
  歌手与歌单名，不含 raw payload / 封面 / 播放链接；开启时曲目进入本地排除集合。
- **找歌渠道（source channels）** — 不在用户界面暴露：解析统一按音源页渠道
  顺序遍历全部可搜索渠道，不设数量上限；一个渠道找不到就继续下一个，停用
  渠道不参与。推荐行不显示命中渠道名；未解析项「重新找一次」只重新搜索、
  不重新调 LLM。
- **发送透明化（prompt transparency）** — AI 页只保留「发送给 AI 的内容」
  入口，点击后用弹窗展示发送范围、本次预览、上次实际发送与上次 LLM 原始
  返回；用户提示词、上次发送与原始返回可复制。预览与实际请求共用
  `AiRecommendationService.buildPrompt`，相同输入下文本必须相等；
  上次实际发送的 prompt 与上次 LLM 原始返回只存内存，不落盘、不打日志。
- **反馈记忆（feedback memory）** — `AiFeedbackMemory`：不感兴趣 / 跳过标签、
  喜欢标签各上限 200，「多来点这种」种子上限 20；JSON 持久化在
  `kAiDjFeedbackMemory`（`SyncCategory.settings`）。生成时合并长期记忆与本轮
  反馈；种子在下一批成功生成后消费；「清空 AI 记忆」删除长期记忆与本轮反馈。
- **Taste profile（听歌画像）** — `lib/services/ai/taste_profile_builder.dart`：
  上行 LLM 的唯一数据出口（按发送范围读聚合统计 + 合并去重后的已听清单 +
  可选收藏/歌单，上限集中在此）；不含 raw payload / 设备信息；
  首次开启需隐私确认（`AiSettingsStore.consentKey`）。提示词文案（system、
  段名、偏好值、reason 语言）由 `ai_prompt_text.dart` 按应用语言切换。
- **Closed-book + local resolve（闭卷生成 + 本地解析）** —
  `lib/services/ai/ai_recommendation_service.dart`：LLM 只输出
  `{title, artist, reason}` JSON（容错解析 + 规范化去重），本地
  `CatalogService.search` 在用户启用/所选音源里解析成可播放曲目（打分阈值 0.6），
  失败项折叠展示；推荐结果 100% 来自已启用音源。
- **LLM config（AI 服务配置）** — `lib/services/ai/ai_settings_store.dart`：
  Base URL / API Key / 模型（OpenAI-compatible，预设 DeepSeek/OpenAI/自定义）；
  Key 只写本机凭据库、不进日志。
- **Queue enqueue（队列追加）** — `PlaybackFacade/Backend/Service.enqueueTracks` +
  `PlaybackProvider.enqueueDomainTracks`：顺序模式追加队尾；洗牌模式经
  `PlaybackShuffleOrder.extend` 扩展排列（当前轮老歌在前，轮末重洗覆盖全队列）。
- **Queue edit（队列编辑）** — `PlaybackFacade/Backend/Service.moveQueueIndex` /
  `removeQueueIndex` + `PlaybackSessionCoordinator`：不允许移动 / 移除当前曲目，
  越界与空操作返回 no-op；移除 / 移动发生在当前曲目之前时同步调整 currentIndex，
  并重映射 `PlaybackOrder` 与 `PlaybackShuffleOrder` 下标。移动只在非随机模式
  提供，随机 / 列表循环回绕行只允许移除。live 改 facade 后提交会话；恢复态
  改保存的会话并重新发布快照（会话内洗牌排列同步移除 / 扩展，避免 upNextIndices
  指到已移除曲目或漏掉追加曲目）。
- **Queue edit policy（队列编辑策略）** — `lib/playback/queue_edit_policy.dart`：
  移动 / 移除的合法边界（随机模式禁止移动、当前曲目不可编辑、越界 / 原地
  no-op）与编辑后的当前下标平移的唯一实现；`planQueueMove` /
  `planQueueRemove` 返回是否允许与编辑后的 currentIndex。
  `PlaybackSessionCoordinator`（恢复态改保存会话）与 `LocalPlaybackService`
  （live 改内存队列）共用它；实际列表增删及 `PlaybackOrder` /
  `PlaybackShuffleOrder` 下标重映射仍归调用方。

## 听歌同步（scrobble）

- **Scrobble rules（上报规则）** — `lib/domain/scrobble/scrobble_rules.dart`：纯 Dart 的资格与阈值
  唯一实现——有标题 / 歌手且时长 ≥ 30s 才可上报；阈值 = min(50% × 时长, 4 分钟)；会话身份只由
  「曲目开始播放」决定，暂停 / 恢复 / 向后拖动都不新建会话，同一会话最多一条 scrobble。
- **Scrobble service（听歌同步服务）** — `lib/services/scrobble/scrobble_service.dart`：纯观察者，
  把播放快照 / position 转成 now-playing 与 scrobble 事件；永不阻塞播放，每个服务同时最多一个
  在途请求，失败交给发件箱退避重试；日志不含口令、会话密钥、签名或请求正文。
- **Scrobble outbox（发件箱）** — `lib/services/scrobble/scrobble_outbox.dart`：按服务隔离的有界
  持久队列（事件与重试状态，不存令牌），429 优先用 `Retry-After`；进程被杀时最多重发一条，
  协议侧按时间戳去重。
- **Scrobble sink（协议适配器）** — `lib/domain/ports/scrobble_sink.dart` +
  `lib/services/scrobble/listenbrainz_sink.dart` / `lastfm_sink.dart`：只负责「发一条事件并报告
  结论」，不读写设置、不重试、不排队；令牌只出现在鉴权头或协议参数里，不进日志。
- **Scrobble preferences（开关与凭证）** — `lib/services/scrobble/scrobble_preferences.dart`：总开关 /
  单服务开关 / 同意版本 / 账号是设备本地 `DeviceSettings`，不登记同步——另一台设备同步凭证也不能
  悄悄开始上报；访问口令与会话密钥是凭证类别，走本机凭据库并随凭证同步（ADR-0016）。断开连接
  会清空该服务的凭证与队列。

## 跨设备同步

- **Sync envelope（同步快照）** — `lib/domain/models/device_sync.dart`：
  一次交换的完整视图（设备身份 + 各类别记录）；全量合并模型，设备间互换快照后
  逐键取新，无增量/版本向量（见 ADR-0003）。协议自始为 v3：快照的 `v` 字段
  自描述格式，当前没有按版本号的分支 / 协商 / 降级。
- **Sync record（同步记录）** — 快照最小单元：`key + version + data`；`version`
  是 `SyncVersion` 三元组，删除表示为 `deleted` 墓碑记录（墓碑另带真实删除
  时间 `deletedAt`），墓碑参与 LWW 并保留 90 天后裁剪（按 `deletedAt` 计时）。
- **SyncVersion（记录版本戳）** — `(versionPhysical, versionCounter, deviceId)`：
  物理分量 = `max(本地物理时间, 已观测最大值)`，同物理值内 `counter` 递增，
  相等按 `deviceId` 字典序；胜负判定的唯一依据（「内容时间分离」）。
- **Peer journal protocol（对端增量协议）** — `lib/data/sync/peer_journal_protocol.dart`：
  纯协议规则，不碰网络 / UI / 持久化：`chooseJournalServeMode` 决定服务端回增量还是
  全量（游标落后窗口起点 / 超前头部都重新引导）、`consumeJournalDelta` 管游标消费
  （-1 夹到 0、只接受连续 seq、空窗口不算截断，缺口 / 截断要求 bootstrap）、
  `selectJournalChunks` 管 WebDAV 分块衔接、`PeerJournalNames` 管协议文件名。引擎、
  局域网 / WebDAV 传输与测试网络共用这一份游标 / 窗口 / 分块语义，边界条件只维护
  一处。
- **Pull plan（拉取计划）** — 形状在 `lib/domain/models/sync_pull_plan.dart`，
  判定在 `lib/data/sync/sync_pull_plan.dart`：每次拉取前由
  `sync_round_exchange.dart` 的 `buildSyncPullPlan` 现生成一份 `SyncPullPlan`
  （逐对端 `cursor` / `forceFull` + discovery），同一轮的各传输消费同一份；缺口二次
  拉取会再生成一份，只带需要 bootstrap 的对端。传输只提供证据——局域网
  `snapshotId + snapshotFresh`，WebDAV `etag` / `lastmodified` + 回执头部；
  skip / delta / full 统一由 `decideSyncPull` 判定，「只有本轮新鲜证据能跳过」
  只有这一处实现。
- **Sync round runner（轮次编排）** — `lib/data/sync/sync_round.dart`：
  `SyncRoundRunner.runRound` 只剩线性编排：输入是 `SyncRoundRequest`（触发 /
  外发 / anti-entropy / 类别 / 窗口），六个阶段 collect / pull / consume /
  apply / publish / report 各返回一个结果值（`SyncRoundCollected` /
  `SyncRoundPulled` / `SyncRoundConsumed` / `SyncRoundApplied` /
  `SyncRoundPublished`），下一阶段只读这些值与显式传入的轮次累计器，不读
  上一阶段写过的共享字段。阶段入口私有，生产与测试都只经 `runRound` 驱动。
  快照 / 日志应答、交换计算、载荷消费、传输调用、名册迁移与报告投影分别在
  `sync_round_snapshot_service.dart` / `sync_round_exchange.dart` /
  `sync_round_ingest.dart` / `sync_round_transport_executor.dart` /
  `sync_round_peers.dart` / `sync_round_report.dart`；跨轮状态（发布台账、
  指纹缓存、名册、入站队列）仍只归 `SyncRoundRunner`。语义保留：应用成功才
  推进游标、forced delivery、缺口二次拉取、anti-entropy、入站轮；`SyncEngine`
  只留公共门面（调度器宿主 / 服务端语义 / 入站合流 / 公告过滤）。
- **Sync round queue（轮次队列 / 待发台账）** — `lib/data/sync/sync_round_queue.dart`
  的 `SyncRoundQueue`：待跑请求、在途轮次、补跑合并、待发（dirty / immediate）
  类别与唯一交付判据的持有者。每个请求自带 trigger / push / antiEntropy /
  onlyCategories；在途轮次上的请求合并成至多一个补跑轮——手动优先且固定
  「推送 + 全部启用类别」，其余外发取或、范围 null（全部）优先否则并集。
  交付只认 `ok` / `noChanges`；本轮开始有待发类别时还要求至少一路**启用**
  传输 `pushed > 0 || skippedUnchanged > 0`（纯 `peersSeen` 不算），且没有
  任何启用传输带失败 / 不可用证据（未运行 / `unavailableReason` / 失败计数 /
  `error`）；`noPeers` / `partial` / `failed` 保守地不算。传输报告是逐对端
  收敛证据（协议没有逐类别回执），类别范围是可得的最细交付粒度；「另一路
  没工作就保留待发」是刻意的保守——代价是重复外发，收益是不丢本地变更。
  清待发只清「轮次开始时就脏、轮内没有被重新标记、且落在本轮类别范围内」的
  类别。调度器只决定「何时」，引擎只负责入口闸门与轮末提交。
- **Sync book（同步状态的窄接口与单一提交）** — `lib/data/sync/sync_book.dart`：
  按用途声明 `SyncStampLedger`（适配器）/ `SyncPublicationState`（发布台账）/
  `SyncRoundState`（轮次）/ `SyncEngineState`（引擎）/ `SyncTransportState` /
  `SyncSchedulerState` / `SyncBackupState`，`SyncStateStore` 是唯一实现。
  状态 JSON 的形状与键不变，持久化只有一个出口 `commit()`：所有写入先改内存
  并标脏，轮内台账 / 首连提示 / 端点记账不单独落盘（引擎轮末提交一次），
  用户命令（类别 / 传输 / 名称 / 口令、地址簿）仍即时提交。登记类写入必须
  在增量日志追加成功之后（`SyncJournalAppender`），追加失败时旧登记保留，
  下一轮仍能检测到同一变更。
- **Sync stamp book（同步戳账本）** — `lib/data/sync/sync_stamp_book.dart`：
  设置 / 脚本 / 自定义封面的登记表、墓碑、已知脚本 id、激活脚本 / 会话登记与
  唯一发号器基线的持有者；实现 `SyncStampLedger`，适配器仍只看到这个端口。
  `snapshot()` / `applyState()` 只交换类型化切片，`sync_state_codec.dart` 仍是
  JSON 键名的唯一实现；`SyncStateStore` 只负责拼装持久化快照与提交时机。
- **Sync state codec（持久化形状）** — `lib/data/sync/sync_state_codec.dart`：
  `SyncPersistedState` 是 `sync_state_v2` 的不可变快照（身份 / 类别与传输开关 /
  WebDAV / 地址簿 / 名册 / 已验证端点 / 登记表 / 指纹 / 日志 / 活动 / 版本基线），
  `SyncStateCodec.encode` / `decode` 是键名、条件字段、容错默认值与保留上限的
  唯一实现；`SyncStateStore` 只负责内存状态、身份恢复与提交时机，不再持有
  JSON 形状（见 `sync_book.dart`）。
- **Sync roster（名册状态）** — `lib/data/sync/sync_roster.dart`：设备名册 /
  已验证局域网端点 / 手动地址簿 / 首连提示 / 单轮移除抑制的唯一持有者；
  `onChanged` 只让状态存储标脏，落盘仍由 `commit()` 决定。端点校验与 180 天
  淘汰、名册按最近接触截断、地址簿合并都在这里；换口令清空旧组观测但保留
  用户配置的地址簿。
- **Sync activity log（轮次流水）** — `lib/data/sync/sync_activity_log.dart`：
  展示日志 / 近 24 小时活动 / 传输成功时间 / 快照发布位置的唯一持有者，追加
  顺序与各自上限在这里；换口令只清传输成功时间，历史日志与活动记录保留。
- **Sync round window（轮次窗口）** — `SyncRoundWindow`（定义在
  `lib/domain/ports/sync_transport.dart`）：一轮的 `pull` 与 `push` 显式共享
  同一个窗口，删除局域网私有的 `_roundStartedAt` 隐式耦合。
- **Sync transport runtime（传输运行时）** — `lib/data/sync/sync_transport_runtime.dart`：
  唯一拥有 ensure / start / stop / resume / hidden / announce 的模块；组合根把
  同一实例注入引擎与控制面（`sync_stack.dart`），两边不再各写一份
  `_ensureTransportsRunning`。
- **LAN runtime（本机局域网事实）** — `lib/data/sync/lan_runtime.dart::LanRuntime`：
  局域网三件套（`LanSyncTransport` / `LanDiscovery` / `LanPairingService`）共享的
  唯一「这台机器」值：设备身份与名称、口令读写 / 生成、发现密钥、权限门、蜂窝
  判定、本机地址、已知 / 手动对端、端点回写、换网事件与 UDP 端口偏好。本机
  HTTP / 探测端口是运行期事实——HTTP 由传输、UDP 由发现层在绑定后经
  `bindHttpPort` / `bindProbePort` 回填，公告与配对读同一份，组合根不再把同一组
  闭包分别传给传输和配对。socket binder、时钟、报文流 / 发送器、HTTP 客户端
  仍是各模块自己的测试替身。
- **Peer candidate（局域网对端候选）** — `lib/data/sync/sync_peer_candidate.dart`：
  候选观测的字段级合并（本轮 presence 优先旧记忆，旧指纹不能覆盖新指纹）与
  HTTP 地址尝试顺序（IPv4 → 全局 / ULA IPv6 → 观测源地址 → link-local 兜底，
  单对端 ≤3 个），纯数据、不碰 socket / HTTP。
- **SyncStampIssuer（版本戳发号器）** — `lib/data/sync/sync_stamp.dart`：
  本机所有同步戳的唯一来源，`next()` 严格单调、`observe()` 吸收远端超前戳
  （记 warning）、`seed()` 接受初始化基线；基线持久化在 `sync_state_v2` 的
  `stampSeq`，初始化 = `max(持久化基线, 当前时钟, 全库最大戳)`，重启不倒退。
- **Content time separation（内容时间分离）** — `playedAt` / `endedAt` /
  `savedAt` / `importedAt` 与墓碑的真实删除时间是内容语义，进记录 `data`、
  **永不参与胜负判定**；历史「删除 vs 播放」由库内按真实时间比较
  （`playedAt <= deletedAt` → 删除生效，否则复活并撤墓碑，见 ADR-0003 v2 §2）。
  换源替换历史条目是内容时间的保留规则：`LibraryWriteEngine.replaceHistoryEntry`
  在同一事务里读出旧行 `playedAt`，行不写该列、同步日志也用旧值——
  `replacement.playedAt` 只是调用方占位，不落库、不传播，否则本机按旧时间排序、
  对端按换源时刻重排。
- **Protocol v3（协议版本）** — `SyncEnvelope.protocolVersion = 3`：线上格式
  只有 v3（帧 `magic + 版本 + nonce`、载荷列式二进制，见 ADR-0003 §1），
  只写只读 v3；**没有版本闸门、协商或降级**，版本不符一律明确失败。备份导入
  只做结构校验（不是 Molia 备份 / 内层 envelope 无效才抛 `FormatException`）。
- **Sync category（同步类别）** — 可开关的数据类别：`playlists` /
  `playlistTracks` / `sources` / `settings` / `credentials` / `statistics` /
  `history` / `session` / `covers`；关闭的类别既不推送也不应用（多数类别本机
  仍持续登记本地变化；`covers` 未请求时整轮跳过）。`covers`（自定义封面）默认
  开启，且不进蜂窝小类别。
- **Cover sync adapter（封面同步适配器）** — `lib/data/sync/adapters/cover_sync_adapter.dart`：
  `covers` 类别的记录桥：每曲封面 + 默认封面保留键 `__default_cover__`；版本
  由 `SyncStampIssuer` 按内容哈希发放。类别未请求时立即返回空（不读文件、不算
  哈希 / base64）；开启后的第一次收集只登记已有封面、不逐张追加（全量快照会
  携带它们），此后首次登记 / 真实变化 / 删除 / 墓碑后重设才写增量；手动完整
  备份请求全部类别，开关关闭也包含封面。远端应用经
  `CustomCoverStore.applySynced*`（不触发本地变更回调）。记录按字节携带真实
  MIME / 扩展名 / animated；接收侧原样落盘，不在另一台设备上重编码。单张
  > 1.5MB、AVIF 或损坏只跳过同步，本地封面保留。
- **Playback session record（会话记录）** — `session` 类别的单例记录：会话 JSON
  （队列/下标/进度/模式）+ `savedAt` 时间戳；正在播放的设备持续刷新从而抢占，
  本地停止播放不回传删除（换设备接着听的轻量实现）。系统控制路径（通知暂停 /
  停止 / 切播放顺序）显式 await 会话模块的强制落盘
  （`PlaybackSessionCoordinator.flushSession` → `PlaybackSessionStore.pendingWrite`
  串行化，停止先落盘再清空队列），冷启动恢复不自动起播。
- **Backup（完整备份）** — `lib/data/sync/sync_backup.dart` 的
  `SyncBackup.exportBackupJson` / `importBackupJson`：与同步共用 envelope、
  适配器、版本戳与 **Sync record pipeline**（经 `SyncEngine.recordPipeline`
  拿到同一实例），但**不构造轮次、不经传输**；不需要启用同步；凭证类默认排除。
- **Sync record pipeline（同步记录管道）** — `lib/data/sync/sync_record_pipeline.dart`：
  「收集 → 合并 → 登记过滤 → 适配器落地 → 交付登记」的唯一实现。轮次与完整备份
  共用同一实例；先 collect 后 apply 是硬约束，forced keys 让权威视图在合并时
  剔除本地同版本记录并绕过登记重复交付。单项适配器失败不阻断其它类别。
- **Change detecting adapter（变化检测装饰器）** — `lib/data/sync/adapters/change_detecting_adapter.dart`：
  行表类适配器（歌单 / 历史 / 统计）的指纹缓存、`fresh` 绕过与落地后失效的
  唯一实现；适配器本身只实现 `SyncRecordSource.exportRecords / apply`。版本戳与
  增量日志仍留在数据写入事务内（ADR-0003）。
- **Sync UI state / commands（同步 UI 投影与命令面）** — `lib/providers/sync_ui_state.dart` +
  `lib/providers/sync_commands.dart`：页面只读一份不可变的 `SyncUiState`（传输用
  `SyncTransportId` 枚举、名册 / 地址簿 / 日志 / 权限 / 附近可用性一次取齐），
  用户动作只走 `SyncCommands`（配对 / 附近 / 备份 / 本机地址子组）。`SyncProvider`
  仍是 Provider 树绑定，不再暴露六个协作者的接口并集。
- **Manual peer service（手动对端服务）** — `lib/services/manual_peer_service.dart`：
  手动地址「入簿 → 探测 → 立即接触」的唯一编排（地址归一、编辑态保留身份与已学
  端口、探测成功只提示、接触报告解读），只依赖地址簿 / 探测 / `syncNow` 三个窄端口，
  测试不再构造 `SyncEngine`。
- **Sync trigger bridge（同步触发桥）** — `lib/services/sync_trigger_bridge.dart`：
  「数据变更 → 调度器」订阅与回调钩子的唯一 owner（资料库 / 统计流、音源通知、
  设置写入、脚本导入删除、会话落盘、本地封面），`dispose` 取消订阅并恢复绑前回调。
  它只转发变更事实，何时跑轮次仍由 `SyncScheduler` 决定。
- **App lifecycle coordinator（应用生命周期协调）** — `lib/app/app_lifecycle_coordinator.dart`：
  resumed / paused / hidden 三个钩子的唯一扇出点；同步、更新、网络刷新、播放会话与
  统计各自注册，`main.dart` 与 `app_shell.dart` 不再各持一份
  `WidgetsBindingObserver`。
- **Sync control plane（同步控制面）** — `lib/data/sync/sync_control_plane.dart`：
  UI 面的控制 / 身份 / 传输开关与运行状态（设备名与设备 id、类别开关、传输开关 +
  `transportStatus`、手动地址簿、`lanDiscoveryPorts`、口令生命周期、观测快照
  的只读 getter）；与引擎共用同一 `SyncStateStore` 与同一份传输实例，成功写入
  后 `notifyListeners`。传输的起停 / 生命周期 / 公告统一归传输运行时
  （`sync_transport_runtime.dart`），引擎只保留公共门面（调度器宿主 / 服务端
  语义 / 入站合流 / 公告过滤，`sync_engine.dart`），轮次内阶段编排在
  `SyncRoundRunner`；两边的 seam 是「控制面改状态 → 引擎下一轮读到」。
- **LWW stamp（逐键版本戳）** — 版本戳 `SyncVersion` 三元组：物理分量大者胜，相同时
  `counter` 大者胜，再同按设备 id 字典序决平局（确定性收敛）；物理分量是
  HLC-lite 的 `max(本地墙上时钟, 已观测最大值)`，不再是「最后的墙上时间」。
- **Sync passphrase（同步口令）** — 信任根：PBKDF2 派生 AES-256-GCM 密钥，
  能解密快照的设备即已授权；生成/归一化在 `sync_passphrase.dart`，加密帧在
  `sync_crypto.dart`；重置口令 = 撤销全部设备，并清空本机对旧组的观测（名册 /
  已验证端点 / 首连提示 / 传输成功时间），所有设备必须重新配对；地址簿
  （host / 端口）作为用户配置保留。
- **Sync transport（同步传输）** — `lib/domain/ports/sync_transport.dart`：
  `pull` / `push` / `incoming` 三动作；实现为局域网直连
  （`transport/lan_sync_transport.dart`）与用户自备 WebDAV
  （`transport/webdav_sync_transport.dart`）。局域网发现、数据与存活检查分开：
  UDP 只发现（`MSD/1`），HTTP `/molia-sync/v2/*` 才是数据通道。
- **LAN discovery（局域网发现）** — `transport/lan_discovery.dart`：`MSD/1`
  二进制公告（magic / version / type / 截断 HMAC / bodyLen + body），发现密钥
  = HKDF(口令根密钥, info `molia-sync-discovery-v1`)；先来源限流再验 MAC 再
  解析，nonce 30 秒去重、boot 标识进程重启、presence 上限 32。公告 burst
  100/500/2000ms，正常轮只单播 ≤8 个已知端点并等 400ms，蜂窝 0 广播、
  后台 0 定时器。IPv4 广播 / 组播从主 socket + 每个可路由 IPv4 接口 socket
  发出；主 socket 按接口 join 组播接收，接口临时端口只收回给该端口的单播，
  presence 的探测端口以认证报文里的 `probe` 为准。IPv6 同样由主 socket 按接口
  加入组播接收，发送仍走主 socket 的默认接口。机器事实全部来自 **LAN runtime**，
  构造参数只剩快照证据、窗口、时钟与 socket binder；绑定 / 关闭主 socket 时
  把对外探测端口回填运行时。
- **LanPeerEndpoint（已验证局域网端点）** — `SyncStateStore.lanEndpoints`：
  `deviceId → {host, httpPort, probePort, verifiedAt}`，只在 MAC + HTTP 解密
  成功（`LanRuntime.rememberPeerEndpoint`）后回写；32 条上限、180 天淘汰、`removePeer` 一并
  清理。只有持久化端点的对端是「试探性对端」，失败不计数；手动地址与本轮
  presence 是「预期对端」。
- **Sync adapter（同步适配器）** — 类别到本地存储的读写桥
  （`lib/data/sync/adapters/**`）：收集本地记录 / 应用合并结果，写入必须幂等；
  设置类用「登记哈希」（`SyncStamp`）做变化检测，不改造散落的写入方。
- **Sync tombstone（删除墓碑）** — 列表 / 曲目 / 脚本 / 历史的删除不保留原行，
  由 `sync_tombstones` 表或同步状态中的登记项承担「删除也取新」的合并语义；
  表内版本三列 + 真实删除时间 `deletedAt`（历史删除 vs 播放的判据）。
- **Setting stamps（设置登记哈希）** — `SyncStateStore.settingStamps` 维护的
  `key → (值哈希, SyncVersion)`：本地值 vs 登记哈希判定本地修改，变化时向
  `SyncStampIssuer` 取号，应用远端后同步更新，保证重复应用幂等
  （见 `docs/adr/0003` §6 修订）。
- **Settings key（登记键）** — `lib/data/settings/settings_key.dart`：一个设置键的
  全部事实（名字 / 默认值 / 同步类别 / 存放盒）；只有有「第二消费者」的键才登记
  （同步、备份、应用远端后的重载、整表驱动的测试）。设备本地键不登记：设置项已
  走 `DeviceSettings`；剩余直连偏好的是缓存 / 会话 / 同步记账 / AI 历史 / 发件箱
  等**非设置状态**，在棘轮白名单里逐项注明。
- **Device-local settings（设备本地设置）** — `lib/data/settings/device_settings.dart`：
  不跟人走的键（音量与播放手感、触感、下载目录与模板、缓存策略、省流、更新渠道、
  窗口几何与托盘行为、曲库浏览 / 分组折叠、音乐文件夹、听歌同步开关 / 同意 /
  账号、全局应用字体、首次引导标记）**新代码的唯一入口**。`DeviceSettingKey` 只有名字 / 默认值 / 类型（由泛型
  决定：bool / int / double / String / List<String>），没有同步类别；
  `DeviceJsonSettingKey` / `DeviceJsonListSettingKey` 额外持有该键的 decode /
  encode（对象 / 数组各一种），合并存储时字段形状只声明一次。
  `readIfPresent` 区分「缺键」与「存的就是默认值」（缓存上限借设备容量算建议值、
  旧版窗口四键整组兜底）；`readJson` / `readJsonList` 缺键或损坏返回 `null`，让
  store 走旧键兜底。已迁移的键登记在 `lib/data/settings/device_settings_keys.dart`，
  名字与迁移前逐字一致。读写策略只有一份：读失败回键默认并记日志，写失败只记日志
  （本次会话值由调用方保留）；写动作跨实例串行（同一偏好文件共用一条链）、
  JSON 只有一个编解码入口。新代码直连 `SharedPreferences` 由
  `test/architecture/architecture_guards_test.dart` 拦截（白名单只减不增）；设备键名字面量
  由 `test/architecture/architecture_guards_test.dart` 拦截。登记键仍走 `SettingsRegistry`。
- **Settings subpage chrome（设置子页 chrome）** — `lib/widgets/settings/settings_subpage.dart`：
  设置内层 Navigator 子页（含 AI 推歌 / 听歌统计）的
  `Scaffold + M3EAppBar.top + ListView(kSettingsPadding)` 唯一实现
  （`SettingsSubPage` / `.body` / `SettingsSubPageList`）。设置子页不走
  `ResponsiveNavigation.showSecondaryPage`：预测返回要按「子页 / 弹层首屏」分派
  手势归属，普通返回先退子页再关弹层，所有权在 `settings_page.dart` 的弹层宿主。
- **Settings registry（设置注册表）** — `lib/data/settings/settings_registry.dart`：
  登记键的唯一家（读 / 写 / 同步往返 / 重载钩子）；组合根只构造这一份实例，
  模块经 `SettingsRegistry.mount(SettingsModule)` 一次完成作用域与 reload 绑定
  （声明了键却没有重载会在启动期失败），应用远端值后按变化的键触发。快捷键开关与绑定四键（`kShortcutsEnabled` /
  `kGlobalShortcutsEnabled` / `kShortcutBindings` / `kGlobalShortcutBindings`）
  同表登记为「跟人走」。键名字面量只有一份（`settings_keys.dart`），由
  `test/architecture/architecture_guards_test.dart` 强制；私自
  `SettingsRegistry(keys: kAllSettingsKeys)` 由
  `test/architecture/architecture_guards_test.dart` 扫描拦住。
- **Settings access（模块设置访问面）** — `lib/data/settings/settings_access.dart`：
  `SettingsAccess` 只含模块需要的 `read` / `write` / `clear`；reload 只能经
  `SettingsRegistry.mount` 绑定，`SettingsSyncSurface`（entries / readRaw /
  applyRemote / reloadApplied）是同步适配器唯一的窄接口。整表与 `onWrite`
  留在注册表，不下放给模块。
- **Settings scope（按键作用域）** — `SettingsRegistry.mount` / `scope([...])` 返回的
  `SettingsScope`：同一份注册表 / 同一份存储上的按键视图，只暴露声明过的键；
  越界访问在 debug 断言、release 抛错。组合根是唯一构造注册表的地方，模块
  构造参数是 `SettingsAccess` / `SettingsScope`，不再各建私有注册表；模块初始
  默认值取自 `SettingsKey.defaultValue`，不在字段里复制字面量。
- **Settings section availability（设置卡可用性快照）** — `lib/widgets/settings/settings_section_availability.dart::SettingsSectionAvailability`：
  九张设置卡共用的不可变快照：可选子系统是否已挂载（同步 / 统计 / 听歌记录 /
  更新 / 省流 / 换源 / 歌词显示…）与平台能力（iOS 文件夹、桌面音频焦点、托盘、
  歌词输出能力）一次解析成「这一行可见吗」。它只回答有没有，不持有值订阅
  （值仍由行内 `Selector` / `ValueListenable` 订阅）；可无 widget 树构造与断言。
- **Credentials database（本机凭据库）** — `lib/data/credentials/credentials_database.dart`：
  `molia_credentials_v1.sqlite` 的 drift 库（`key` / `value` / `updatedAt`）。
  所有 `SettingsValueStore.secure` 键（B 站 Cookie、AI Key、scrobble Token、
  同步口令、WebDAV 密码）都落在这里，明文 SQLite，独立于资料库 schema；
  首个读写才懒打开。取舍见 ADR-0016 修订：不再依赖系统钥匙串，代价是
  本机明文。
- **Credentials secret store（凭据存储实现）** — `lib/data/settings/settings_secret_store.dart`
  的 `DatabaseSettingsSecretStore`：`SettingsSecretStore` 的生产实现，读写
  上述凭据库；读取失败按「未设置」降级（可选子系统不阻断启动），写入 /
  删除失败仍抛出。测试注入内存库或 `MemorySettingsSecretStore`。
- **Sync round report（一轮同步报告）** — `SyncRoundReport`：一轮的**可观察**产物。
  五态结论 `ok / noChanges / noPeers / partial / failed`（「没发现对端」与
  「没有变化」必须分开）+ 每传输明细
  （拉取 / 推送 / 失败数 / 字节 / 耗时 / 不可用原因）+ 每对端名册 + 本轮落地
  变更量（不是全库规模）。`SyncEngine.syncNow` 返回**本次请求所加入的那一轮**报告：
  轮次进行中的请求并入补跑轮并等该轮结束，多个排队请求共同收到同一份报告；同步关闭
  返回 null（不拿上一轮冒充）。
- **Manual sync request（手动同步请求）** — `SyncProvider.syncNow`：UI 侧唯一
  手动入口，无论是否注入调度器都直接调用
  `SyncEngine.syncNow(trigger: SyncTrigger.manual, antiEntropy: true)`。手动请求
  一律加入轮次链并在在途轮次上等补跑轮（见上一条），且是**全量比对轮**：
  显式请求允许 anti-entropy，对端指纹分歧时取全量快照修复静默分歧；null 只表示
  同步关闭 / 没有传输（没有一轮真正跑），不表示「已有一轮在跑」。调度器只拥有
  自动轮（等级 / 省电 / 蜂窝 / 阶梯策略），不提供手动入口；`contactManualPeer`
  的 null 同样只来自这个口径。
  手动轮不套用调度器的蜂窝小类别限制——显式用户动作按全部启用类别跑（刻意
  如此：用户要的是「现在就同步完」）；调度器的待外发类别簿记也不会被手动轮
  更新，后续自动轮可能因此再跑一次（幂等，仅多一轮）。
- **Device identity（设备身份）** — `sync_device_id_v2`：独立的 prefs 小键，
  用来标识「本机是哪台设备」（版本戳 / 探测 / 附近设备配对 / WebDAV 文件名）。
  **不跟着 `sync_state_v2` 一起重生成**：大状态损坏时从小键恢复，避免手机重启
  或换 IP 后被对端当成一台新设备。设备身份只走 prefs 小键，不做凭据库备份。
- **Sync peer roster（同步名册）** — `SyncPeerState`：每台对端的最近接触观测
  （名称 / 传输 / 最后拉取·推送 / 时钟偏移 / 落后条数 / 最近失败），持久化在
  `sync_state_v2`，UI 在同步设置页首屏的「设备」区呈现（名册内联）；
  地址簿里尚未进名册的条目（未认领候选折叠为一行「候选地址 N 个」）在
  「高级设置」子页；「落后条数」由增量协议填充。**移除设备只清本机名册与
  该设备的地址簿条目，不撤销授权**：对方仍持有口令并在线时会重新出现；真正
  撤销需更换口令。没有「本地忽略 / 屏蔽」这一层。
- **Sync peer view（对端投影）** — `lib/providers/sync_peer_view.dart`：
  `SyncPeerView.from(peers, manualPeers, lastReport, nowMs)` 把名册与手动地址簿
  投影成不可变行（`SyncPeerRow` = 对端 + 手动条目 + 连接状态 + 展示名），行顺序
  与名册一致，`connected` / `lost` / `hasConnected` 从同一份行派生；
  `SyncProvider.peerView` 是唯一读口。设置页设备区一次构建只读一份，名册行 /
  footer / 「重新检查连接」不再各自调用 `resolveSyncPeerConnection`。纯值对象，
  不是 `ChangeNotifier`。
- **Nearby devices（附近设备）** — `lib/pages/sync_settings_page.dart`：同步设置页
  首屏顺序固定为「传输方式 → 已配对设备 → 附近设备 → 同步内容 / 日志 / 高级
  设置」，设备名、口令、网络地址、端口与地址簿在 `sync_advanced_page.dart`。
  附近设备来自 `MSP/1` 探测 / 应答（`transport/lan_pairing_packet.dart`）：
  只做候选发现（独立 magic、无 MAC、15 秒 TTL、上限 32），不写名册
  `lastSeenAt`、不触发同步轮次；局域网开启且 App 前台时，点候选即发起配对
  （一次性 P-256 密钥 + 6 位确认码）。自动发现失败时，高级设置里的手动地址会
  向该地址单播 `MSP` 探测，收到应答后走同一套配对请求；手动地址不携带口令。
- **Nearby scan session（附近设备扫描会话）** —
  `lib/providers/nearby_scan_session.dart`：同步设置页「附近设备」卡片的
  **页面级**扫描节拍唯一实现（随页面创建 / 销毁，后台不保留扫描）。端口
  `NearbyScanPort` 只暴露 availability / lanRunning / `startScan` / `stopScan`
  （生产实现包 `SyncProvider`）；`sync()` 在挂载与 provider 每次通知后比对
  可用性与局域网运行状态：首次可用时首帧后起扫、可用性变 available 补扫、
  变不可用立即停扫并清掉结算、LAN false→true 且可用时补扫；`startScan` 被
  拒绝立即结算，成功则在 1.8 秒后结算（空态从「正在查找」切到「没有发现 +
  重新查找」）。页面只读 `NearbyScanState`（scanning / settled）并转发
  `rescan()`；定时器与 post-frame 均可注入，异步 start 带代次守卫，可用性
  变化后迟到的结果不能把状态翻回扫描中。扫描波次（100 / 500 / 1500ms 与
  5 秒补探）仍属配对服务，不在会话里。
- **Pairing request（配对请求）** — `lib/data/sync/pairing/lan_pairing_service.dart`：
  `POST /molia-sync/v2/pair/request`、`GET /pair/status`、`POST /pair/complete`
  （invite 方向）。请求体 ≤8KB；pending 上限 8、TTL 60 秒、同一时间只展示一个
  待确认弹窗，每来源限流；只在局域网传输运行、App 前台、非蜂窝时可探测 / 应答。
  requestId 为随机 128-bit；口令只在临时 ECDH（P-256）+ HKDF-SHA256 +
  AES-256-GCM 密封后传输，AAD 绑定 requestId / intent / 双方 deviceId；同组用
  discovery key 的 HMAC 证明识别（直接补端点、不弹窗），双方都有不同同步组则
  返回冲突、不交换口令。服务依赖收成 `LanRuntime` + MSP 报文流 / 发送器 +
  HTTP 客户端 + 时钟 + `LanPairingPolicy`（时序 / 限流），不再逐项重列身份、
  口令与端口。
- **Confirmation code（确认码）** — 由双方临时公钥、nonce 与 requestId 派生的
  6 位数字（展示为 `482 193`）：发起方与接收方显示同一个码，由用户口述核对；
  码不一致必须拒绝。确认码不经过口令，也不作为后续认证凭据。
- **Sync group（同步组）** — 持有同一同步口令的设备集合。**接受配对请求 =
  加入同步组 = 对方获得本机同步口令**，能解密全部同步数据（含音源脚本与 API
  Key 等密钥），接受弹窗必须明示；口令只进本机凭据库，不进日志 / 错误详情 /
  分析事件。已配对的设备继续走 `MSD/1` 发现与 `MSY/3` 载荷协议；旧
  `molia-pair:*` / 二维码 / 粘贴配对码已删除，不识别、不迁移、不兼容。
- **首次连通提示（peer connected notice）** — 某设备第一次真正交换过数据
  （`lastPullAt` / `lastPushAt`，入站推送同样计；只探测应答不算）时，由引擎发
  一次性事件（`SyncEngine.peerConnectedNotices`），应用壳（`MyThemedApp`）订阅
  后经 `NotificationService` 弹「已与『设备』连通」：双方各自触发一次，与用户
  在哪个页面无关。已提示的 deviceId 持久化在 `sync_state_v2.notifiedPeers`，
  重启不重发；设备从本机移除（名册 + 地址簿条目）时标记清掉。
- **Local endpoints（本机地址列表）** — `local_endpoints_service.dart`：
  枚举本机可路由地址（排除回环 / link-local / zone）并私网优先排序；过滤
  判定 `isRoutablePeerAddress`（`lib/utils/peer_address.dart`）与服务 / 传输
  共用，传输侧经注入的 `hosts()` 复用同一枚举（未注入时按同一判定现算），
  因此设置页地址列表、附近设备探测与局域网探测 `addrs` 候选是同一口径。
- **Sync transport status（传输状态）** — `SyncTransport.unavailableReason`
  （`not_configured` / `start_failed` / `permission_denied`）：传输启动失败、
  未配置或缺权限时必须显式可见，不能只留在日志里（开关显示「已打开」而实际
  没有监听是排查事故的主要来源）。传输开关同时是同步的总闸：`enabled` 是
  `enabledTransports` 非空的派生值（没有独立总开关键），两路都关 = 完全停；
  开关的起停与状态读取归**同步控制面**（`sync_control_plane.dart`）。
- **Local network permission（局域网权限门）** —
  `transport/local_network_permission.dart`：Android 17 / API 37 起局域网访问
  默认阻断，LAN 传输启动前先过门；**权限被拒时手动对端地址同样无效**
  （网关级阻断），只能授权或转 WebDAV。申请时机只跟用户动作走：打开局域网
  开关 / 点「去授权」时 `ensure(retry: true)`（先复查再申请），被拒开关回退
  关闭并给底栏 + 常驻警告行；启动与轮次只 `refresh()`，冷启动不弹窗。
  申请 / 查询 / 跳系统设置可注入，单测不触发平台通道。
- **Manual peer（手动对端）** — `ManualPeer{host, probePort?, httpPort, deviceId,
  name}`：**发现失败**（AP 隔离 / 多网段 / 防火墙 / VPN）时的兜底，与广播发现
  合并进同一名册；首次单播探测后认领 `deviceId` 与端点端口并回写，学到端口后
  不再依赖广播。本机端点端口持久化（`lanHttpPort`），否则对端记不住本机。
  未配对设备通过单播 `MSP` 探测出现在「附近设备」，点击后走同一套配对请求；
  学习路径只更新身份与端口（不动地址集合）。地址簿可能累积多条地址（双栈 /
  多网卡 / 换过 IP），设备详情里可逐条更新（`moveManualPeer`，身份与已学端口
  保留）或删除；地址以 deviceId 关联。手动地址表单的保存唯一命令是
   **Manual peer service** 的 `save`（地址归一 → 入簿 / 移动 → 附近设备探测 →
   立即接触，返回 `SyncManualPeerOutcome`）；弹层只把类型化结果映射成提示。
- **Sync report / log（同步结果 / 日志）** — `SyncLogEntry`：触发原因 +
  五态结论 + 本轮变更量 + 失败数与错误；设置页只读展示，不拦截合并。
  计数一律是本轮变更量（不随数据量增长）。
- **Sync known versions（已知版本登记）** — `sync_known` 表 +
  `SyncKnownStore`：引擎合并后只把版本与该登记不同的胜者交给适配器（交付成功
  才登记，本地视图以内存播种为基线），因此空闲轮 0 次 apply、落地量与日志计数
  ∝ 本轮变更量；登记不随墓碑清理删除（清理后同版本的旧记录不重新判为新记录）。
- **Transport gating（传输门控）** — 内容未变不传：快照带
  `snapshotId`（记录集规范化哈希，与 `producedAt` 的「时间变」分开），局域网
  公告携带它、WebDAV 用 `getetag` / `getlastmodified`，未变跳过
  GET + 解密 + 合并；「未变」是否成立统一由拉取计划的 `decideSyncPull` 判定
  （只有本轮新鲜证据能跳过）。本机内容指纹与上次成功推送一致时跳过加密 + 上传。
- **Publish ledger（发布台账）** — `lib/data/sync/publish_ledger.dart`：每传输
  一份（局域网 / WebDAV），把「这轮能不能跳过加密 / 上传？journal 能裁到哪」
  的判据收在一处。聚合三处事实：**内存指纹**（本进程成功外发过的载荷身份：
  全量快照按内容指纹、增量窗口按「窗口边界 + ack 集合」）、**持久覆盖**
  （`sync_state_v2` 的 `snapshotPushSeq` = 该传输成功发布过的快照覆盖位置，
  重启不回退）与 **`servesLiveSnapshot` 能力位**。两个动作：`plan(outgoing)`
  回答是否外发，`mark(result)` 记账（成功才记；零对端与失败都遗忘，下轮重发；
  快照成功才推进持久覆盖）；`publishedCoverage` / `journalCoverage` 回答日志
  裁剪的覆盖下限（按需给实时快照的传输不约束）。push 循环与 journal compact
  只消费台账，轮次编排只负责调用顺序。
- **Key derivation cache（密钥派生缓存）** — `SyncCodec`：PBKDF2(口令, 应用级
  固定盐) 得根密钥并按口令会话内缓存一次，帧密钥 = HKDF(根密钥, 帧 nonce)；
  帧不携带盐与迭代数，帧密钥派生与载荷编码在 worker isolate 内执行
  （见 ADR-0003 §1）。
- **Sync level（同步等级）** — `SyncScheduler` 的四个等级：**活跃**（可见 +
  最近交互 / 正在播放，变更去抖 4s）/ **空闲**（退避 10→20→40→60 分钟封顶；
  蜂窝下无本地变更不广播、不发 PROPFIND，非蜂窝网络唤醒照常探测与拉取）/
  **后台**（零定时唤醒，退后台尽力推、回前台拉）/ **省电**（低电量未充电或
  系统省电模式：暂停自动，仅手动）。移动数据下默认只同步小类别
  （设置 / 音源 / 凭证 / 歌单与曲目 / 会话），可切换为「暂停自动同步」。
- **Sync schedule policy（同步调度策略）** — `lib/data/sync/sync_schedule_policy.dart`：
  纯决策模块，消费观测值并给出等级、自动同步许可、anti-entropy 许可、蜂窝
  类别范围、重连资格、每轮调度参数、空闲唤醒动作与触发原因的强制发现规则。
  `SyncScheduler` 只保留定时器 / 订阅 / 探针 / 退避等副作用并委托本模块；
  轮次与调度共用 `forcesDiscovery`，不另写一份触发枚举。
- **Battery probe（电池探针）** — `lib/services/battery_probe.dart`：经平台通道
  （Android `BatteryChannelHandler` / iOS `AppDelegate`）读电量 / 充电 / 系统
  省电模式；桌面未实现按「未知」处理（不触发省电等级），调度器注入探针。
- **Sync activity summary（同步活动汇总）** — `SyncActivitySummary`：近 24 小时
  的触发轮数 / 有效传输轮数 / 流量，同步页运行状态行与等级 · 网络 · 省电一起
  展示；窗口基于状态存储保留的最近日志条目。

## 缓存
- **Download request（下载请求）** — `lib/services/download/download_requests.dart` 的
  `DownloadRequests`：单曲 / 歌词 / 封面 / 批量下载的资格判定、入队、等待终态与
  类型化结果（`completed` / `failed` / `cancelled` / `alreadyDownloaded` / `active` /
  `unsupported`）的唯一入口；默认音质、已有记录 / 活动任务、取消判定与失败文案都在
  这一层收口，曲目菜单 / 分享 / 本地数据页 / 管理页只表达「下载这首歌 / 这段歌词 /
  这张封面」并渲染结果，不再自己拿任务句柄等待完成。下载队列、记录与文件布局仍是
  既有管道。
- **Local data（本地数据）** — 单曲在本机的东西，分两档：**已缓存**（易失副本：边播边缓存 / 后台下载 / 取词 / 取图产生，可离线播放，会被 LRU / TTL / 清理回收）与**已下载**（持久副本：`downloads/` + drift 记录，可分享、清缓存不影响），两档都没有就是「未下载」。两档都不是的那首曲目在信息页与页内统一显示「未下载」。唯一读取口 `lib/services/track_local_data_service.dart`（单曲 `load`、列表批量 `loadMany`、只要「已缓存」音频档的批量 `cachedAudioTrackIds`，`TrackLocalData`），词表唯一出处 `LocalPartState`；**禁止** 页面或模块另写「算不算有」的判据（见 ADR-0008）。
- **Track local data controller（本地数据刷新控制器）** — `lib/services/track_local_data_controller.dart`：单曲本地数据「什么时候读、读到的结果要不要采纳」的唯一实现。下载记录变化防抖 300ms（同批记录合并成一次目录扫描），`CacheService.revision` 变化立即重载并撤销待执行防抖；加载单飞 + 尾随一次（加载中再来的请求只补跑一次）；切歌 / 封面变化立即用 `TrackLocalDataService.downloadState` 同步播种（避免「已下载」闪成「未下载」），旧曲目的在途结果按代次丢弃。状态是不可变 `TrackLocalDataState`（`data` / `audioEnabled`），经 `ValueListenable` 发布；消费面：`TrackInfoView` 的本地数据行与 `TrackLocalDataPage`。页面音质选择顺序也在这里唯一实现（`selectLocalDataQuality`：显式选择 → 已下载音质 → 命中缓存 → 偏好 → 首个可用）。
- **转存（Save a copy）** — 把已缓存的一档「固化」成持久下载：拷贝缓存内容到 `downloads/`（不触网）+ 落库，动作文案「转存到本地文件夹」。缓存命中时下载动作本身就是转存；转存后状态从「已缓存」变「已下载」。
- **Audio cache store（音频缓存约定模块）** — `lib/services/audio_cache_store.dart`：音频缓存目录磁盘约定的唯一实现（写入 / 读取两侧 key 命名、完整文件判据、完整文件索引、命中路径、按曲目的已缓存音质、半成品清扫）。`CacheService` 的实例方法（索引 / 占用 / 清理）是策略面的薄委托；键名与完整判据不再有第二处门面（测试同样只经本模块）。文件存在性由调用方注入（命中探测与其后的拷贝必须同一文件系统视图）。旧命名文件不再自动迁移或清理，留在磁盘但无法命中（只计入缓存目录总量）。见 ADR-0008。
- **音频缓存键** — 缓存文件名 `{sourceKey}_{songId}_{quality}`（Audio cache store 的 `keyForSource` / `keyForTrack`）。`songId` 必须与 `TrackId.id` 同源（`SourceTrack.songId`，不带 `sourceKey:` 前缀）——写入侧与读取侧同名是硬约束，否则文件写了也没人找得到。
- **半成品（partial）** — 音频缓存目录里未落成的文件：just_audio 边下载边写 `*.part`、字节预取写 `*.predl`、MIME 边车 `*.mime`。它们占磁盘但不是可播放缓存：索引 / 占用 / 命中一律排除（判据在 Audio cache store），单独计为「写入中」，启动时清扫（写入者在本进程内，重启后残留必为孤儿）。
- **Lyrics cache（歌词缓存模块）** — `lib/services/lyrics_cache.dart`：歌词读写、用量与清理的唯一实现。默认构造 / 未接入实例保持旧的 SharedPreferences 行为（不碰 `path_provider` 与文件 IO，widget 测试与降级平台依赖它）；生产组合根用 `LyricsCache.appSupport()` 显式接入文件后端：`<appSupport>/lyrics_cache/{md5(trackId)}.json`（一条一文件、临时文件 + rename 原子写）。旧版 prefs 条目不再懒迁移，历史 `manual_lyrics_cache_*` 键也不再特殊处理（不读、不清）；文件模式下旧 `lyrics_cache_*` 键同样不读也不清理；目录不可用时回退 prefs。TTL 策略属于 `CacheService`（取词时读取）。
- **Artwork index（封面索引）** — flutter_cache_manager 的元数据存储；`CacheStorage` 直接删文件后，由 `ArtworkCache` 的 `_pruneMissingEntries` 同步清理失效条目（索引不指向缺失文件）。
- **ArtworkCache 进程级单例（已登记的例外）** — `lib/services/artwork/artwork_cache.dart::ArtworkCache.instance` 仍是全局单例。消费面跨越封面子系统之外的展示与平台出口：`AppNetworkImage` / `CoverAppearance` 的默认取图、`ArtworkPaletteService`、`CoverImageIdentity`、系统媒体会话封面路径与 `ImagePreloadManager`；启动时 `local_data_stack` 还要对同一实例设置省流网关（`networkImageBlocked`）。把这些消费面全部改成构造注入会牵动页面级 widget 默认参数与平台回调，超出本次封面 seam 的边界。移除前允许继续使用，但只作为**封面字节缓存**，不得作为封面解析 / 选择的回退——「这一首用哪张封面」仍只由 `CoverResolver` / `CustomCoverStore` 决定。
- **Paged list controller（分页列表状态机）** — `lib/providers/paged_list_controller.dart`：首屏 / 加载更多 / 失败态（首屏清空可重试 vs 追加保留）/ 过期响应丢弃（`reset` 与 `dispose` 都使在途请求过期）/ 跨页去重 / 「追加页去重后无新增即 `hasMore=false`」推断的唯一实现；状态以一个值发布（`PagedListState<T>`，一次请求只发终态），持有方提供 `fetchPage`（平台特有的「取满即结束 / 达到总数」判断留在取数回调）。跨页重复 key 默认保留先到条目，`mergeDuplicate` 可让调用方合并（歌词片段跟随后页）。成功且仍为当前请求的页经 **Accepted page callback** 交付同页元数据（页实体），不再让消费方另写过期判定。消费面：`SearchProvider`（每个 `SearchKind` 一个 **Search results module** 控制器）、评论热门 / 最新 tab、发现页歌单 tab 与曲目页、专辑页、歌手页——不再各自手写 flag 机。
- **Accepted page callback（已接受页回调）** — `PagedListController.onPageAccepted`：每次取页成功且请求仍为当前代际时调用一次（首屏 `append=false`、加载更多 `append=true`），在发布新状态之前执行；过期响应、失败、`reset` 与 `dispose` 一律不调用。`fetchPage` 可返回 `PagedResult` 子类型携带同页元数据（详情页实体），持有方只在回调里更新，`loadFirstPage` / `loadMore` 返回后元数据与列表同页。价值在于过期守卫只有控制器一处：消费方不再维护第二套代际计数器，也不会在取数阶段提前写共享状态。
- **Paged track collection（分页曲目集合）** — `lib/widgets/paged_track_collection.dart`：
  详情页的分页曲目集合与控制器的唯一实现。`PagedTrackCollection<T,R>` 在
  `PagedListController` 上补「同页实体」捕获（专辑 / 歌手 / 发现详情）：取页
  返回携带实体的 `PagedResult` 子类型，实体只在 **Accepted page callback** 中
  更新，`reset` 同时清空实体；在途页由控制器统一作废，集合不再自维护代际。
  `PagedTrackCollectionBody<R>` 收口 loading / 首屏失败 /
  空态 / 列表 / 底部重试 / 可选钉住表头 / 表格档行高。专辑页、歌手页、发现详情页
  只保留头部、行与播放动作。
- **Library read model（资料库读侧策略）** — `lib/data/library_read_model.dart`：
  `LibraryHistoryOrder`（历史整表合并 / 单条补丁 / 按最近播放重排）的唯一实现；
  收藏计数已归 **Favorite fact**。批量历史的 `playedAt` 由
  `LibraryWriteEngine.addHistoryTracks` 发放，provider 不再自己造时间戳。
- **Library collections（合集策略模块）** — `lib/providers/library_collections.dart`：收藏 / 播放历史 / 本地歌曲 / 曲库 / 自建列表的哨兵（`unset` / `favoritesSentinel` / `historySentinel` / `downloadsSentinel` / `libraryBrowseSentinel`）、默认选择解析（`resolveSelection`，后四者仅显式选择进入）、顺序应用（`applyOrder`，固定入口不参与排序）与持久化（顺序 / 选择的唯一实现）；收藏页只保留 UI 状态。滚动位置见 Collection scroll bookkeeping。
- **Local songs collection（本地歌曲状态机）** — `lib/providers/local_songs_collection.dart`：本地歌曲伪合集的数据状态机：拥有播放历史 × 下载 / 导入记录 × 完整音频缓存的联结、下载优先去重、输入签名（历史键 + 下载记录键 + 缓存 revision）、在途加载令牌（输入变化即丢弃过期结果）与加载态 / 弹层计数；`CollectionLocalSong` 的行形状也从渲染层移到这里。页面每帧只把输入交给 `sync` 并消费 `rows`，不再在 build 里重算联结；`rows` 在输入签名、历史 / 下载列表身份与缓存行身份都不变时复用同一个列表（presenter 的源引用缓存因此对本地歌曲也生效，`rowsRevision` 是列表被替换的观察信号），缓存列举失败只影响缓存行，不拖垮下载 / 导入行。
- **Collection presenter（合集投影器）** — `lib/providers/collection_presenter.dart`：收藏页合集身份、可见行与行动作构成的唯一推导：先把选集解析成 `CollectionIdentity`（`CollectionKind` / 落库 `playlistId` / 展示名 / 合集键），再按当前合集做过滤与排序，产出 `CollectionView.visibleRows`——统一的 `CollectionRow` 联合（`TrackCollectionRow` / `HistoryCollectionRow` / `LocalSongCollectionRow`）与 `hasItems`；排序结果按源列表身份记忆化，`rowActionsFor` 按行变体给出动作规格。曲库是 `CollectionKind.libraryBrowse` 的虚拟合集（无行投影，页面直接消费 LocalLibraryProvider 的专辑 / 歌手索引）。收藏页不再用四个布尔值 + 三份可见列表，也不按 `CollectionKind` 分支拼行或挑动作；标题 / 滚动键 / 多选栏都读同一份视图。
- **Collection actions（合集行动作）** — `lib/providers/collection_actions.dart`：收藏页「选中的行 / 当前视图 → 类型化命令」的唯一实现（播放 / 收藏 / 移除 / 历史删除 / 本地删除 / 重排 / 复制）。行变体归一（列表曲目 / 历史 / 本地歌曲）与 provider / 下载 / 缓存选择在模块内，页面只留确认 / 提示 / 清选择与布局；播放 / 加入列表接 **Track handoff**（context 适配在 `lib/widgets/collection_handoff.dart`）。本地删除返回 `CollectionLocalDeleteOutcome`（逐项 deleted / removed / cleared / skipped / failed），失败不再逃进 `unawaited`；页面不再出现 `as ...Row` 强转。
- **Collection I/O commands（合集 I/O 命令）** — `lib/providers/collection_io_commands.dart`：收藏页文件导入 / 平台链接导入 / 导出 / 批量下载的唯一 context-free 编排层。选文件、读文本、导入复核回调、链接拉取、另存、导出所需的资料库读取（页面地址 / 下载记录 / 封面键）与批量入口都是窄端口；异常在命令边界收口为 sealed 结果（文件导入 / 链接导入 / 导出各自的取消 / 空 / 成功 / 失败，批量下载另带 enqueued / done / failed 的部分成功）。批量端口只返回模块自己的 `CollectionBatchStart`，`lib/providers/collection_batch_download_adapter.dart` 是唯一认识下载意图类型的地方。页面只留弹层、l10n 文案映射、触感与选择清空。

- **Collection session（合集会话）** — `lib/providers/collection_session.dart`：收藏页「当前合集」的唯一状态机：恢复（合集顺序 / 选集 / 滚动偏移，一次）、选中合集校准（合集列表首次加载完成、下载能力就绪后校准一次；失效 / 未选的选集回退到默认解析并落盘）、模式（搜索 / 排序 / 调整顺序）、按行 key 的多选与失效、加载组合（首帧列表 / 列表曲目 / 历史首载 / 本地歌曲联结合成为一个 `loading` / `ready` / `failed` 阶段，failed 提供重试）、合集切换与选择 / 顺序持久化、滚动键与恢复时机（同一合集只激活 / 恢复一次）。页面每帧只交一份 `CollectionSessionInput`（资料库读取端口 `CollectionLibrary` + 展示名 + 搜索词 + 下载 / 缓存快照）、消费一个 `CollectionSessionView`；`sync` 把当帧解析结果装进 `CollectionFrame`（资料库端口 + `CollectionLibrarySnapshot` + 下载 / 缓存输入 + 落库列表 id）一并交回，弹层计数 `ensureLocalSongsReady(frame)` 与失败重试 `retry(frame)` 只读这个帧，不再读会话缓存的上一帧，也不依赖「先 sync 一次」的隐藏顺序。多选的生产入口同样是会话意图（`clearSelection` / `selectAllVisible` / `isSelected` / `selectedCount` / `handleRowTap`），页面不直接持有 `CollectionSelection`。端口只有 `snapshot(playlistId:)`（一帧 `CollectionLibrarySnapshot`：列表清单 / 历史 / 读取阶段 / 当前列表曲目视图）、`load(CollectionLibraryLoad)`（首帧 / 当前列表 / 整页重试 / 历史重排意图）与 `trackFromHistoryEntry`。本地歌曲联结与展示名以外的合集投影仍由 Collection presenter 提供。
- **Collection selection（合集多选状态机）** — `lib/utils/collection_selection.dart`：收藏页收藏 / 历史 / 本地歌曲共用的多选唯一实现（选择集按**行稳定 key** 而不是可见行下标，Ctrl 切换、Shift 区间与锚点移动、全选三态、`retainKeys` 随视图收缩；插入 / 过滤后选择仍指向原行）；页面只保留点播分支与动作实现，Esc 的可见性 / 焦点判定仍属页面（同源规则见 Escape claims）。
- **Collection list（合集列表模块）** — `lib/widgets/collection_track_list.dart`：收藏页各合集共用的一份列表脚手架（Scrollbar 参数、`itemExtent = TrackRow.extentOf(context, tableColumns: …) + gap`、懒构建、重排模式、空态 / 搜索空态、行动作（触摸端行尾 ⋮ / 桌面右键菜单）与行外壳 `CollectionTrackRow`）；行内容由调用方 `itemBuilder` 提供，页内过滤 / 排序口径在 `lib/utils/collection_row_query.dart`（`collectionRowMatches` / `sortCollectionTracks`）。
- **Collection spine（合集书脊）** — `lib/widgets/collection_spine.dart`：合集标题前的书脊细条（约 3dp 宽、随标题高度缩放、`colorScheme.primary` 实色、小圆角）。所有合集默认显示；列表有自定义封面时由 `PlaylistCover` 换成封面缩略图，未设置 / 读取失败回落到书脊，不再使用中性占位图标。
- **Collection scroll bookkeeping（合集滚动簿记）** — `lib/widgets/collection_scroll_bookkeeping.dart`：按合集键保存 / 恢复滚动位置的唯一实现（节流 ≤2 次/秒、切换合集各自只恢复一次、夹取到可滚动范围）；调度器（`CollectionScrollScheduler`）可注入，脱离 widget 树可单测。
- **Local songs（本地歌曲合集）** — 收藏页的伪合集（`downloadsSentinel` ↔ `downloadsOrderKey`）：数据来自 `DownloadService.downloads`（下载副本 + 本地导入）与 `TrackLocalDataService.cachedAudioTrackIds`（播放历史 × 完整音频缓存命中且无音频下载，一次目录列举），不落列表表；仅在下载能力可用（`DownloadService.supported`）时出现在合集弹层，排序固定按下载 / 导入时间倒序。合集弹层打开前先把缓存行重算到当前输入，弹层计数与列表行数同源。
- **Local import（本地导入）** — `downloads` 表 `imported` 行 = **就地引用**用户自己的音频文件：`originSourceKey = 'local'`、`originSongId` = 稳定 `localKey`（`file:<uuid>`，同路径重复导入按 `filePath` 复用），`filePath` 指向原文件；删除记录只移行、不删文件，补发布跳过。导入曲目的领域身份是 `TrackId(local, localKey)`，记录键是 `local:<localKey>`；路径不再是身份（见 **Local identity**）。写入唯一入口 `DownloadService.importLocalFiles`（标签解析见 `lib/data/downloads/audio_tag_reader.dart`：mp3 ID3v2 / flac Vorbis Comment，其余格式按文件名兜底）。
- **Local identity（本地稳定身份）** — `lib/data/local_identity.dart`：导入曲目的设备本地 id 规则（`localKey = file:<uuid v4>`、旧身份 `local:<绝对路径>` 的判定、封面键是否设备本地）。迁移改写见 `local_identity_migration.dart`，封面键清扫见 `local_cover_identity_sweep.dart`；规则与后果见 ADR-0021。下载副本不在此列：它的本地 id 就是原音源键（`wy:123`），本来就不依赖路径。
- **Music folders（音乐文件夹）** — `lib/services/local/music_folders.dart`：设备本地目录配置（稳定 id / 根 locator / 添加时间 / 最近扫描摘要）；桌面根是绝对路径，Android 根是 SAF `content://` 树 URI，另存 provider 显示名且 UI 不展示裸 URI。去重、拒绝嵌套路径根、移除只停扫描不碰文件。用户可见文案是「音乐文件夹 / Music folder」，与列表「分组 / Group」严格区分；配置存 `music_folders_v1`（JSON 数组键，走 `DeviceSettings`），不登记设置注册表、不参与同步。
- **Music folder scanner（音乐文件夹扫描器）** — `lib/services/local/music_folder_scanner.dart`：经 `domain/ports/music_folder_tree.dart` 树端口流式枚举、按 `locator + mtime + size` 增量、取消、跳过原因分类与缺文件标记；只读文件头，不复制 / 移动 / 删除用户文件。扫描目标以 `LocalScanChange` 批次提交（≤200 条）。桌面树实现保留深度 / 符号链接 / 隐藏文件 / 排序规则。
- **Music folder tree（音乐文件夹树端口）** — `lib/domain/ports/music_folder_tree.dart`：扫描器与文件系统的窄接口（`displayName` / `stat` / `canonicalLocator` / `walk`）。桌面实现 `lib/data/files/music_folder_tree_io.dart` 走 `dart:io`；Android 实现 `lib/data/saf/saf_music_folder_tree.dart` 经 `SafBridge`（Pigeon channel 主路径、旧 `top.stillmisty.molia/saf` 通道回退；`createSafBridge()` 装配），locator 是 SAF 文档 URI。
- **Music folder watcher（音乐文件夹监听）** — `lib/services/local/music_folder_watcher.dart`：`Directory.watch` 只是防抖后的重扫触发器；能定位路径时只重查该路径，事件过多 / 无法定位时回退整树增量；监听失败静默降级为启动 / 手动扫描。只用于桌面路径根（Android SAF 不提供目录监听）。
- **Missing file probe（缺文件探测）** — `lib/services/download/missing_file_probe.dart`：空闲批量检查本地音频是否存在，写 `downloads.missingAt` / `mtimeMs`；容器不可读（挂载根 / SAF 树授权撤销）时不标记；与扫描 / 导入共用 `local_write_gate.dart` 的串行写队列。
- **Local library service（本地曲库编排）** — `lib/services/local/local_library_service.dart`：音乐文件夹配置 + 扫描 + 监听 + 缺文件检查的 UI 入口；平台开关（桌面启动扫描 / Android 仅手动 / iOS 不提供目录）。
- **Audio title editor（只改标题的标签编辑器）** — `lib/data/downloads/audio_title_editor.dart`：MP3 ID3v2.3/2.4 只替换 `TIT2`、FLAC 只替换 Vorbis `TITLE`，其它帧 / 块与音频字节原样保留；临时文件 + 原子改名，失败原文件不变。
- **Local path resolver（本地路径解析端口）** — `lib/data/catalog/local_path_resolver.dart`：稳定身份 → 当前文件路径的窄回调，组合根在下载记录就绪后接线；`local` 音源只消费它（没有记录时回退 payload `path`），重定位 / 扫描只改一条记录。
- **Save As（另存服务）** — `lib/services/save_as.dart`：所有用户可见文件导出的唯一入口（备份 JSON / 听歌统计 JSON / 歌词海报 PNG / 音频副本）。桌面弹“另存为”并默认指向另存目录，取消不报错；Android 写临时文件后经 `DownloadsPublisher` 进 MediaStore；iOS 直接写应用文档目录。结果分 saved / cancelled / failed，UI 按 `SaveLocationKind` 选提示文案；文件名与子目录在服务内清洗（拒绝 `..` 与路径分隔符）。
- **Public output root（另存目录 / 公共输出根）** — `lib/data/files/public_downloads_path.dart` + `SaveAs.rootPath`：应用对用户可见的输出根。桌面 = 系统公共下载目录（Windows Known Folder / Linux XDG）下的 `Molia/`，设置页自选目录优先；Android = `Download/Molia`（MediaStore，Dart 不直接写）；iOS = 文件 App 可见的应用文档目录 `Molia/`（没有系统公共 Downloads 概念）。音频在根下，导出 JSON 进 `exports/`，海报进 `posters/`；下载根与另存根共用同一解析（Android 例外：私有播放副本 + 默认公共副本）。
- **Download notifications（下载通知模块）** — `lib/data/downloads/download_notifications*.dart`（平台 seam：Android 优先 Pigeon channel、旧 `top.stillmisty.molia/download_notifications` 通道回退；其它平台 no-op，异常只记日志、绝不影响下载本身）+ Android `DownloadNotificationService`（`dataSync` 前台服务）：下载进行中在系统通知显示进度（批量共享一条「N/N」），完成 / 失败 / 取消收尾并移除；API 33+ 未授予通知权限时降级为「无通知但继续下载」；开关 `download_notifications`（设备本地键，默认开）。通知生命周期的编排见 Download notification presenter。
- **Download file layout（下载文件命名 / 放置模块）** — `lib/services/download/download_file_layout.dart`：文件名模板（`DownloadSettings.filenameTemplate`）→ 基名 → 清洗（`sanitizeFileName`）→ 唯一基名（磁盘与下载记录双重查重，` (2)` 递增）→ 路径约定（音频 / `.part` 半成品 / `lyrics/` + `.t.lrc` 翻译边车 / `covers/`）与 sidecar 写入（失败回滚）的唯一实现；扩展名推断（直链后缀 / 音质映射 / 封面后缀）与「记录引用的文件集」（删除 / 失败清理 / 孤儿判定共用）也在这里。命名与 sidecar 约定只维护这一份，测试直接打生产实现。
- **Download task artifacts（下载任务产物写入器）** — `lib/services/download/download_task_artifacts.dart` 的 `DownloadTaskArtifacts`：单个任务写 sidecar 的唯一入口。音频任务与独立歌词 / 封面任务都经它把「即将产生」的路径登记进活跃输出集合（音频最终文件 / `.part`、歌词 + `.t.lrc` 翻译、封面），任务收尾（成功 / 失败 / 取消）只撤销本任务登记的那些；`register` / `writeLyrics` / `writeCover` 先登记期望路径再委托 `DownloadFileLayout` 写文件。依赖全部经端口注入——活跃输出登记（`DownloadOutputRegistry`，生产实现是 `DownloadActiveOutputs`）、文件布局（`DownloadFileLayout`）、记录查询 + 分项 upsert（`DownloadArtifactRecords`）与标签补写（`DownloadTagEmbedder`），因此写入器不持有 `DownloadService`、可脱离完整下载链路构造与测试。独立分项任务共用「`partBaseName` → 写 → 分项落库 → 补标签」骨架；为什么：孤儿清理只认「记录引用 + 活跃输出」，sidecar 命名 / 保护策略 / 标签补写散在三条 runner 里时，改一处必然漏另外两处；音频的 best-effort（写失败返回 null，不阻断音频）与独立任务的 typed failure（`downloadFailed`）仍由 runner 决定，基名来源也各自保留（音频路径 vs 既有记录）。
- **Download records（下载记录只读面）** — `lib/services/download/download_records.dart`：
  下载记录表、排序列表缓存、`initialized` / `supported` 与 `revision` 的唯一
  持有者；收藏 / 单曲本地数据 / 分享只依赖它，下载进度永远不经过这里（进度属于
  `DownloadTask`）。写入只经 Download record store，页面不得自行改表。
- **Download record store（下载记录存储）** — `lib/services/download/download_record_store.dart`：
  一条下载记录的三处写入（drift 行 → 内存记录 → 提交日志 marker）的唯一实现。
  `save` 先落库再更新 `DownloadRecords`（UI 不会先看到未持久化的记录），
  `clearJournal` 用于完成 / 恢复路径；`deleteRecord` 删库行、内存记录与可能
  残留的 marker（删除即视为没有未完成提交）；`markPendingManifest` / `pending` /
  `removePending` 把崩溃恢复窗口收在同一处。它不是 `ChangeNotifier`，可监听
  读模型仍是 `DownloadRecords`。
- **Download manager（下载命令面）** — `lib/services/download/download_manager.dart`：
  管理页 / 本地数据页 / 分享 / 导入使用的窄命令接口（任务 / 下载 / 取消 / 删除 /
  导入 / 取链查询）；`DownloadService` 是唯一实现，队列 / journal / 文件放置
  仍只有一份。文件维护不在这里，见 Download maintenance。
- **Download maintenance（下载文件维护面）** — `lib/services/download/download_maintenance.dart`：
  目录展示 / `.part` 清扫 / 孤儿扫描与删除 / Android 公共副本补发布的窄接口，
  唯一实现是 `DownloadService`。与命令面分开注册：管理页任务区只依赖
  `DownloadManager`，设置页看下载目录只需要维护端口。
- **Download record assembler（下载记录装配模块）** — `lib/services/download/download_record_assembler.dart`：部分状态 → `DownloadedTrack`（16 字段）的唯一装配点，四种形态各一个意图方法：`forAudioDownload`（完整下载 + 分项合并 / 公共副本回退）、`forPartialDownload`（分项更新保留已有音频与另一分项）、`forLocalImport`（就地引用）、`republished`（补发布只补定位）。`downloadedAt` 走注入时钟，记录既有时间不重取；`DownloadService` 不再感知记录字段。
- **Download notification presenter（下载通知 presenter 模块）** — `lib/services/download/download_notification_presenter.dart`：下载生命周期 → 系统通知 start / update / stop 的唯一实现（单任务 id `track:{key}`、批量共享 `batch`「N/N」、500ms 系统频率节流「首片 / 窗口 / 完成突破」、收尾只收自己起过的——中途关掉开关也不残留）；端口（`DownloadNotifications`）/ 设置开关 / 时钟都可注入，编排与其测试不依赖 Android。批量并发调用不抢占（同一时刻只有一条批量通知）。
- **Download task（下载任务）** — `DownloadTask`（`lib/services/download/download_queue.dart`）：一条任务的唯一状态载体，键 = `track.id.uri`（分项任务追加 `#lyrics` / `#cover`），持有曲目 / 任务种类 / 音质 / 是否带歌词封面 / 批量位置，以及状态（queued / running / paused / completed / failed / cancelled）、进度与失败原因。进度只由任务自己 notify（100ms 合并，首个分片 / 100% / 终态立即送达），队列与服务不在进度时通知；音频失败任务保留供本次进程重试，暂停任务（重启恢复）可由用户恢复 / 移除，完成 / 取消即移出队列。
- **Download queue（下载队列）** — `DownloadQueue`（`lib/services/download/download_queue.dart`）：下载任务有界并发调度的唯一实现（`scheduleMicrotask` 启动）。音频与分项（歌词 / 封面）分 lane 计数，默认音频 1 / 分项 2，可注入 `DownloadConcurrencyConfig`；同一曲目 resource key `track.id.uri` 同时只跑一个任务；lane 内按入队顺序扫描并跳过冲突 / 超限队首（分项不排在长音频之后）。`enqueue` 同步进等待列表（批量一次入队全部）；同 key 已有排队 / 运行任务返回同一 future，失败 / 取消 / 暂停再入队则替换；`cancelQueued` 撤排队任务，运行中由服务取消 dio `CancelToken`；失败音频保留、分项失败自动移除，重试会新建不带批量位置的任务。任务意图经 `DownloadTaskStore` 异步串行持久化（queued / running / paused / failed；完成 / 取消 / 移除删行；写失败只记日志），不保存直链 / 字节偏移；启动恢复为 paused 不自动取链。
- **Download journal（下载提交日志）** — `lib/services/download/download_journal.dart`：文件型 write-ahead journal，只覆盖「音频 `.part` 写完 → rename → DB 落库」这段提交窗口。位置是应用数据目录 `download_journal/`（`DownloadStorage.journalRoot()`），与下载根 / 公共目录解耦；marker 为 `<md5(key)>.json`，固定存清单格式（最终 `DownloadedTrack` + 按序暂存→最终 rename 对），`.tmp` + rename 原子写；旧平铺格式不再读取（按损坏 marker 清理）。写入失败会在 rename 前中止下载，不把没有恢复保障的文件落成最终文件。清单是所有暂存 / sidecar / 标签就绪后的提交点，最终落库后删除；启动时 `init` 在 `.part` 清扫前按清单补完未完成 rename 再落库，已有音频记录或音频目标无法补完则清理 marker（仅歌词 / 封面的分项记录不算已落库），补库失败保留 marker 下次再试。它**不是任务意图持久化**：任务意图另存 `download_tasks`（重启恢复 paused），journal 仍只包裹单次音频提交。
- **Download progress channel（下载进度通道）** — 下载进度的消费面：`DownloadTask`（UI，100ms 合并）与系统通知 presenter（逐分块上报、500ms 节流）两条独立通道；`DownloadService` 自己只通知记录 / 能力 / 初始化变化（`changes`），不再转发进度。旧 `progressForTrack` 作为 `taskForTrack(track)?.progress` 的兼容入口保留。
- **Download management page（下载管理页）** — `lib/pages/downloads_manage_page.dart`（设置 › 曲库与存储）：任务区展示运行 / 等待 / 暂停 / 失败（等待超 20 首折叠；暂停任务显示标题、状态「已暂停」与恢复 / 移除，重启后不自动取链），任务区订阅 `taskChanges`、每行订阅自己的任务；失败区可单条重试 / 移除与全部重试；**不展示已完成列表**（已完成在收藏 › 本地歌曲）。批量下载只入队不锁页；文件维护（`.part` 清扫 / 孤儿回收 / Android 补发布）经 `DownloadMaintenance` 单独 busy；孤儿扫描只认应用格式（音频 / `.lrc` / 封面图片），确认弹层展示数量与文件名；省流生效时下载前先确认。

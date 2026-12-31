# ADR-0005：本地数据库迁移到 drift（fresh 基线）

- 状态：已采纳
- 日期：2026-10-13
- 相关：`lib/data/molia_database.dart`、`lib/data/molia_database.g.dart`、
  `lib/data/library_repository.dart`、`lib/data/play_statistics_repository.dart`、
  `lib/providers/local_database_provider.dart`、`build.yaml`、`drift_schemas/`、
  `test/misc_test.dart`、`test/support/memory_database.dart`

## 背景

本地数据库层原先是 sqflite + 手写 SQL：`lib/data/database_helper.dart` 手写
建表语句与 v1 → v5 的升级链（建表 / ADD COLUMN / 回填），表结构只能靠手写迁移
测试（`test/database_migration_test.dart`）与源码肉眼核对；桌面端还要在
`main()` 里做 `initDatabaseFactoryIfNeeded()`（Linux/Windows 切 sqflite FFI）。

随着 schema 增长（最近播放 / 播放历史 / 歌单与曲目 / 跨设备同步列与墓碑 /
听歌统计事件），手写 SQL 与迁移链的维护成本持续上升：列名靠字符串对齐、
行读取是 `Map<String, dynamic>`、新增列要同时改 CREATE TABLE、ALTER TABLE
与迁移测试三处。

## 决策

1. **存储层换 drift**（`drift ^2.35.2` + `drift_flutter ^0.3.1`，代码生成
   `drift_dev`）。表/列声明是 Dart 类型，读写有类型检查；官方迁移工具链提供
   schema 快照与「对比旧快照」的迁移测试。
2. **fresh 基线，不迁移历史数据**。新库文件名 `molia_database.sqlite`，
   `schemaVersion = 1` 一次性建出全部 6 张表（`play_contexts` / `play_history` /
   `playlists` / `playlist_tracks` / `sync_tombstones` / `play_events`），不带
   任何 v2–v5 的历史迁移代码与旧数据导入。取舍：迁移旧库需要读 sqflite 库文件、
   逐表映射再写回，代码量与测试面都不小，而应用处于早期、数据可由用户以 JSON
   备份 / 跨设备同步重建；旧库文件 `molia_database.db` 不主动删除，回退旧版本
   仍可读取与导出。
3. **schema 逐字平移**：表名、列名（保持 camelCase）、类型、NOT NULL、默认值、
   UNIQUE、外键级联、索引文本与 sqflite 时代完全一致，repository 的 SQL/口径
   不需要改写。两条部分唯一索引（`idx_playlists_syncId` / `idx_play_events_syncKey`）
   用 `@TableIndex.sql('CREATE UNIQUE INDEX ... WHERE ...')` 保留原文；表级
   `UNIQUE` 与外键用 `customConstraints` 原样声明；`build.yaml` 的
   `case_from_dart_to_sql: preserve` 让 drift 不把列名转成 snake_case。
   平移由 `test/misc_test.dart` 钉住（PRAGMA 逐列 + 索引 SQL 原文 +
   外键级联 + UNIQUE/部分唯一索引行为）。
4. **执行器用 `drift_flutter`，默认后台 isolate**：`driftDatabase(name: ...,
   native: DriftNativeOptions(databaseDirectory: ...))` 内部走
   `NativeDatabase.createBackgroundConnection`，SQL 与结果解码不占 UI 线程；
   桌面端不再需要数据库工厂初始化（`lib/data/database_factory_init*.dart` 已删除，
   `main()` 里的调用一并移除）。库文件落在**应用数据目录**（Windows
   `%LOCALAPPDATA%\top.stillmisty\molia`、Linux
   `~/.local/share/top.stillmisty.molia`，与缓存 / 会话等本机数据同处；该目录
   不可用时回退文档目录）。Windows 旧 Roaming 库在首次启动时复制一次，见
   ADR-0017。数据库对象是懒加载单例（`MoliaDatabase.instance`），首个查询
   才真正开库。
5. **原生 SQLite 由 Dart build hooks 提供**：`sqlite3 ^3.7.0` 经 Dart hooks 打包
   预编译 `libsqlite3`（Android / iOS / macOS / Windows / Linux），不再使用
   `sqlite3_flutter_libs`（该包已是 EOL 空壳，drift_flutter 仍会带它进来，但不做
   任何事）。Android 侧实测 16 KB 页对齐（LOAD 段 `Align=0x4000`），满足
   Android 15+ 设备与 Google Play 2027-02 起的强制要求；
   `android/app/build.gradle` 里 sqflite 时代针对 `**/libsqlite3.so` 的 packaging
   剔除已随本次迁移删除——Android 现在同样随包携带并使用这个库。
6. **Web 保持不初始化数据库**（现状如此）：生产代码只 import
   `package:drift/drift.dart` 与 `package:drift_flutter/drift_flutter.dart`
   （条件导出对 Web 编译安全），`package:drift/native.dart` 只出现在测试的
   内存库 helper 里。
7. **SQL 务实混合**：简单读写走 drift DSL；统计仓库的跨行聚合（汇总 / 首播时间 /
   Top 曲目 / 来源分布 / 已听曲目名）与两表 JOIN（列表+曲目数、导出列表曲目）、
   `rowid` 淘汰语句保留原 SQL 文本（`customSelect` + `Variable` / `customUpdate` /
   `customStatement`），口径常量（`PlayStatisticsLimits` 等）仍是唯一来源。
8. **schema 变更走 `make-migrations`**：改表 → 提 `schemaVersion` →
   `dart run build_runner build` + `dart run drift_dev make-migrations`，生成
   `drift_schemas/molia/` 的 schema 快照与 `lib/data/molia_database.steps.dart`，
   用 `stepByStep` 写增量迁移并保留数据；迁移测试在
   `test/data/data_test.dart`（空库 schema 校验 + 带数据升级）。
   当前迁移链：`v1` 基线 → `v2` 新增 `sync_known`（同步已知版本登记）
   → `v3` 新增增量日志（`sync_journal` + `sync_journal_state`）。

## 2026-10-25 修订：第二次 fresh 基线（v2 文件）

第一次 drift 基线的迁移链已整体移除，改为第二次 fresh 基线（本节取代决策 2 /
3 / 8 中的库文件名、表清单与迁移链描述）：

- 新库文件名 `molia_database_v2.sqlite`，`schemaVersion = 1`；版本号从 1 重新开始。
- v1–v5 迁移链、`lib/data/molia_database.steps.dart`、旧 `drift_schemas/` 快照与
  `test/drift/molia/` 一并删除，不再保留历史迁移步骤与迁移测试。
- 旧库 `molia_database.sqlite` 保留在磁盘上，但**不打开、不读取、不迁移**；升级后
  的数据从新库重新开始（仍可用 JSON 备份 / 跨设备同步重建）。
- `play_contexts` 表删除，`LocalDatabaseProvider` 与播放上下文写入器一并删除；
  `play_events.syncKey` 改为 `NOT NULL`，并使用完整唯一索引（不再是部分索引）。
- 当前 schema 是一次建出的 v1 基线，`drift_schemas/` 只保留新基线快照。
- 之后改表仍走 `build_runner` + `dart run drift_dev make-migrations`，但起点是
  新的 v1：从新 v1 生成快照与 `steps.dart`，写增量迁移并保留数据。不要恢复旧迁移链、
  旧快照，也不要新增读取旧库的分支。

## 2026-10-30 修订：去掉 drift_flutter

- 执行器改为直接使用 `NativeDatabase.createBackgroundConnection`
  （`MoliaDatabase.openAt`），保留后台 isolate、临时目录与 PRAGMA 配置；
  移除 `drift_flutter` 及其带入的 `sqlite3_flutter_libs` /
  `sqlcipher_flutter_libs` 两个 EOL 空壳。
- `package:drift/native.dart` 仍只出现在生产连接与测试内存库 helper 中；
  Web 继续不初始化数据库。
- 本文头部的 `lib/providers/local_database_provider.dart` 与
  `test/data/data_test.dart` 等路径已随本次清理删除，仅作历史引用。

## 后果

- 生成物是源码的一部分：`lib/data/molia_database.g.dart` 与 `drift_schemas/`
  下的 schema 快照必须提交；改数据库类/表结构后要重跑 `build_runner` +
  `make-migrations` 并写增量迁移；
- 测试统一用 `MoliaDatabase(NativeDatabase.memory())`
  （`test/support/memory_database.dart`）；`flutter test` 会经 sqlite3 的 build
  hook 在场生成原生库，不再有 `sqfliteFfiInit()`；
- 仓储/提供者的注入缝从 `Future<Database> Function()` 变为
  `MoliaDatabase Function()`（生产默认 `MoliaDatabase.instance`），调用方由
  `await _db` 改为同步 getter；
- `sqflite` 仍作为 `flutter_cache_manager` 的传递依赖存在（封面缓存元数据，
  与本地库无关），不再被项目直接依赖；
- 同步 / 备份的 JSON 键与列名一致（camelCase）。



## 2026-12-19 修订：schema v5 设备本地缓存目录

schema 版本推进到 `5`：`from4To5` 新增 `cache_entries` 表（设备本地物理缓存
目录；`partition` + `fileName` 复合主键，字段见
`docs/adr/0008-local-data-two-tier.md`），并生成
`drift_schemas/molia/drift_schema_v5.json`、`lib/data/molia_database.steps.dart`
与 `test/drift/molia/generated/schema_v5.dart`。迁移不回填数据（旧缓存由启动
后的低优先级目录对账一次性登记）；该表与 `local_cache_index` 一样不参与同步
日志 / 全库最大戳扫描 / 完整备份。迁移测试覆盖 v4 → v5 保留既有数据并建表，
以及全部 `stepByStep` 版本组合。

## 2026-12-19 修订：schema v6 设备本地下载任务意图

schema 版本推进到 `6`：`from5To6` 新增 `download_tasks` 表（设备本地下载
任务意图；`key` 主键，曲目快照含 raw/payload，不保存签名直链 / 字节偏移，
详见 `docs/adr/0008-local-data-two-tier.md`），并生成
`drift_schemas/molia/drift_schema_v6.json`、`lib/data/molia_database.steps.dart`
与 `test/drift/molia/generated/schema_v6.dart`。迁移不回填；该表不参与同步
日志 / 全库最大戳扫描 / 完整备份。迁移测试覆盖 v5 → v6 保留既有数据并建表，
以及全部 `stepByStep` 版本组合。

## 2026-12-31 修订：schema 回到 v1 fresh 基线（移除增量迁移链）

beta 快速迭代期明确不兼容历史数据；当前完整表结构收口为一次性 fresh 基线：

- `schemaVersion` 从 `6` 回到 `1`；`MoliaDatabase.migration` 保留
  `onCreate: (m) => m.createAll()`、`beforeOpen`（外键 PRAGMA）与重置型
  `onUpgrade`（删除旧库对象后按当前基线 `createAll()`，不迁移数据）。删除
  `stepByStep`、迁移前快照 `_snapshotBeforeMigration` 及旧迁移注释。
- 删除 `lib/data/molia_database.steps.dart`、`drift_schemas/molia/drift_schema_v2..v6.json`、
  `test/drift/molia/generated/schema_v2..v6.dart` 与 `migration_cases.dart`；
  `drift_schemas/molia/` 只保留当前完整 schema 的 `drift_schema_v1.json`，
  `test/drift/molia/schema_cases.dart` 只校验 fresh 基线建表与 v1 快照一致。
- 生成流程：`dart run build_runner build` 生成 `molia_database.g.dart`；
  改表结构时用
  `dart run drift_dev schema dump lib/data/molia_database.dart drift_schemas/molia/`
  与
  `dart run drift_dev schema generate drift_schemas/molia test/drift/molia/generated --data-classes --companions`
  重生成当前 v1 快照与校验代码。不再使用 `make-migrations` / `stepByStep`。
- `_databaseDirectory()` 只解析 `appDataDirectory()`（平台目录不可用时仍回退文档
  目录），删除 Windows 旧 Roaming 目录的数据库复制 / 回退分支。
- 当前库文件名仍为 `molia_database_v2.sqlite`；旧库文件不读、不迁移。之后改表结构
  直接更新当前基线并重生成 v1 快照，不写增量迁移。


### 2026-12-31 补充：旧库版本重置

`schemaVersion = 1` 与旧库 `user_version`（如 `6`）不一致时，`onUpgrade` 不迁移数据：
先删除旧表 / 视图 / 触发器，再按当前基线 `createAll()`，随后正常打开主库。旧版本
历史数据按 beta 硬断代丢弃，但不会再因缺少升级策略导致应用数据库整体不可用。


### 2026-12-31 修订 2（beta.9）：保留 `schemaVersion = 6`

上节把 `schemaVersion` 从 `6` 改成 `1` 导致旧库（`user_version = 6`）打开时与
`schemaVersion = 1` 不一致且没有迁移策略，Drift 直接报错、主库整体不可用；同时当前
表结构与此前 v6 完全一致，没有重编号的理由。因此 beta.9 起：

- `schemaVersion` 恢复为 `6`（版本号单调，不从 1 重来）；fresh 基线快照为
  `drift_schemas/molia/drift_schema_v6.json`，校验代码在
  `test/drift/molia/generated/schema_v6.dart`。
- 同版本（v6）旧库直接打开并保留数据；版本不一致时 `onUpgrade` 先删除旧表 / 视图 /
  触发器，再按当前基线 `createAll()`（不迁移数据），避免缺少升级策略导致打不开库。
- 后续结构变更递增 `schemaVersion`、更新 fresh 基线并重生成对应快照，仍不写增量迁移。

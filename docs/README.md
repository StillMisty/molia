# 文档地图与单一来源约定

> 改文档前先查这张表：**一类事实只在一个地方维护**，其它文档只给指针。
> `AGENTS.md` 是入口；本文件回答「该看哪份、谁说了算」。

## 事实 → 权威文档

| 事实 / 主题 | 权威位置（唯一维护） | 说明 |
| --- | --- | --- |
| 工具链版本（Flutter / Dart / JDK / Gradle / AGP / Kotlin / SDK / NDK） | `AGENTS.md` §工具链 | 其它文档与 `molia-*` 技能不复列；`dart run tool/agent/cli.dart docs check` 校验 |
| 开发 / 编译 / 发布顺序与门禁（偏离登记） | `docs/dev_workflow.md` | 流程入口；命令细节以脚本用法为准；secrets 与产物见下 |
| 本地开发环境、模拟器、seed、集成测试入口 | `docs/dev_environment.md` | 工具版本仍回 `AGENTS.md` |
| 架构与分层（as-built） | `docs/architecture.md` | 分层约束由 `test/architecture/` 强制执行；验证命令不在此复列 |
| 状态管理（Riverpod / Notifier / 组合根容器） | `docs/adr/0041-riverpod-state-management.md` | provider 代码生成、服务用函数式 Provider、迁移批次与双栈禁令 |
| 模块布局 / 文件体积守卫 | `docs/adr/0034-module-layout-and-file-size-guardrails.md` | domain/models 唯一模型位置、lib/utils 纯工具、800 行棘轮、pages/widgets 禁止 data import |
| 平台音频会话 / Android 混播焦点 | `docs/adr/0035-platform-audio-session-lifecycle.md` | 唯一激活 / 释放所有者、20 秒暂停宽限、iOS 启动释放、duck 音量 |
| 桌面输出丢失 / Windows 身份 / macOS 播放菜单 / Linux 桌面入口 | `docs/adr/0036-desktop-media-integration.md` | 一个端口、只暂停消失的旧输出、三端检测与平台通道、刻意不声明文件关联 |
| 系统应用会话音量 / 静音双向同步（Windows WASAPI / Linux sink-input） | `docs/adr/0051-system-app-volume-sync.md` | 系统应用会话是唯一用户音量层；未挂接回退播放器有效音量；外部变化单向回 provider |
| 桌面单实例 / Windows 任务栏按钮与播放进度 | `docs/adr/0042-nativeapi-desktop.md` | nativeapi 锁 + 第二实例 IPC、`WindowTaskbar`、debug 跳过、每会话 / 旧 beta 兼容代价 |
| 平台媒体身份 / 会话 / 权限 / entitlement / 验证口径 | `docs/platform_media_checklist.md` | 唯一维护处；跨文件身份由 `test/architecture/platform_config_test.dart` 守卫，真机 / 合并 manifest 仍为人工步骤 |
| 曲间无缝（gapless） | `docs/adr/0037-gapless-playback.md` | 已决定暂不实现；若推进先做本地文件 / 完成缓存的窄路径 |
| 原生互操作层 / 生成流程 / 跨平台 CI | `docs/adr/0038-native-interop.md` | 只迁该迁的：FFIgen 仅桌面 C、JNIgen Android、Apple 走 Swift + Pigeon；`lib/platform/**` 唯一落点，不直接依赖 objective_c，白名单只减不增；各域生成命令见 `tool/pigeon/README.md` |
| Linux 桌面入口打包资产 | `linux/packaging/README.md` | 每个 `.desktop` 字段的理由与图标再生成 |
| Linux AUR 二进制包（仅正式版） | `packaging/aur/README.md` | `molia-bin` 的安装、依赖、GitHub Action 自动更新流程；beta 不发布 |
| 领域术语与模块职责 | `GLOSSARY.md` | 新术语落地时登记 |
| 已知坑（编号被源码引用） | `docs/pitfalls.md` | 编号不可重排，新增追加到末尾 |
| LX 音源、引擎、验证清单 | `docs/lx_sources.md` | 引擎 / 音源改动先看这里；构建环境与工具链版本回 `docs/dev_environment.md` / `AGENTS.md` |
| 歌词显示（含 Android 悬浮歌词） | `docs/lyrics_display.md` | 规格 + §12 as-built 映射 |
| 启动 / 包体积 / 互操作基线与测量方法 | `docs/performance.md` | 当前基线；历史轮次指向归档 |
| 全链路体检归档 | `docs/performance-audit.md` | 只追加带日期的轮次 |
| 桌面托盘内存 | `docs/memory.md` | 可复现数字 + 为什么这样改 |
| 移动端后台功耗 | `docs/mobile-power.md` | 后台继续 / 停掉哪些工作 |
| media_kit 原生库取舍 | `docs/media_kit_native_libs.md` | 含当时环境的测量快照 |
| 注释规范 | `docs/comment_style.md` | 噪音注释判定与清理 |
| 文案规范 | `docs/copy_style.md` | 黑话对照与长度约定 |
| 发布 secrets / 产物清单 / 各平台限制 | `.agents/skills/molia-release/SKILL.md` | 版本号先改 `AGENTS.md` |
| 各版本发布公告 / 应用内更新说明 | `docs/releases/` | `<tag>.md` 是 Release 正文，`<tag>.summary.txt` 是 `latest.json` 的 notes |
| 包体积 / 内存 / worktree 工具 | `.agents/skills/molia-perf-tooling/SKILL.md` | 详细口径与踩坑；seed 命令回 `docs/dev_environment.md` |
| 设备调试（模拟器 / 热重载 / 截图） | `.agents/skills/molia-device-debug/SKILL.md` | 环境细节指向 `docs/dev_environment.md` |
| Issue、标签、领域文档约定 | `docs/agents/` | GitHub issues 为规格来源 |
| 界面版式 / 交互取舍（播放页 / 发现页 / 设置 / 收藏 / 移动壳 / 页面过渡） | `docs/adr/`（0023 / 0024 / 0026 / 0027 / 0028 / 0030 / 0033 / 0039 / 0043 / 0044 / 0047 / 0048 / 0049 / 0050） | 做 UI 审查或版式改动前先读；已定型的取舍优先于新审计意见 |
| 移动底栏横滑切页 / 嵌套分页交接 / 底栏滚动隐藏 | `docs/adr/0046-shell-swipe-and-bottom-bar-hide.md` | 交互式共享轴过渡、目标页确认前隔离、嵌套边界同手势交接与底栏宿主占位决策 |
| 弹层固定顶栏 / 全应用预测返回归属 | `docs/adr/0047-unified-sheet-chrome-and-predictive-back.md` | 共享 `AppSheetHeader` / `AppSheetPage`、当前层返回动作、`BackOwnership` 单拥有者与页面内状态预览矩阵 |
| Page Deck 页面导航 / 预测返回提交连续性 | `docs/adr/0048-page-deck-navigation.md` | 共享手势会话、按 Navigator 归属、弹层语义、提交连续性机制与守卫（视觉配方由 ADR-0049 / ADR-0050 取代） |
| Android 16 官方预测返回 / FadeForwards 程序化过渡（历史） | `docs/adr/0049-android16-predictive-back-motion.md` | Shared Element 官方参数、父页 0.95 / 5%、FadeForwards 450ms 与共享会话冻结交接；视觉配方已由 ADR-0050 取代 |
| 酷安式横滑预测返回 | `docs/adr/0050-coolapk-horizontal-predictive-slide.md` | 实测 1:1 整屏横滑、父页 0.25W 视差 + 0.5×(1−p) scrim、设备圆角恒定、300ms 提交 / 320ms 程序化横滑与共享会话连续性 |
| 横屏 / 紧凑小窗降级与封面辅助点击区 | `docs/adr/0043-compact-window-and-short-landscape-layout.md` | 派生档位、只显示播放器与圆点展开、渐进式列档位、48dp 侧封面命中区 |
| 设置首屏归位 / 选择控件收敛 | `docs/adr/0044-settings-domain-convergence.md` | 取消全局高级设置、低频项回域卡、启动选择投影原两键、统一单选弹层 |
| 设置首屏轻量重整（通用前置 / 带图标分区标题 / 两列配平） | `docs/adr/0052-settings-first-screen-refresh.md` | 卡片顺序、标题层级、32dp 首屏网格间距与左右列归属 |
| 问题排查（支持中心 / 分层自检 / 日志 / 报告） | `docs/adr/0040-troubleshooting-support-center.md` | 结论优先、分层自检、只做可逆修复；报告默认本机，复制 / 预览 / 保存 / 分享三档上限；报告问题正文只走剪贴板；首屏结构与动作由 ADR-0045 修订 |
| 问题排查首屏收敛 / 统一导出弹层 | `docs/adr/0045-diagnostics-support-center-convergence.md` | 摘要 / 需要处理 / 日志与导出三段，合并同源问题并只留一个主操作，本次运行进报告证据 |
| 决策记录（ADR） | `docs/adr/` | 只追加，不重写历史 |
| 投屏 / Android Auto 范围 | `docs/adr/0025-cast-and-auto-out-of-scope.md` | Android Auto 媒体库已接入；投屏仍为预研 |
| 收藏页密度 / 封面口径 | `docs/adr/0028-favorites-convergence.md` | 单一入口、桌面宽屏表格行、书脊、动图封面 |
| 凭据存储 | `docs/adr/0029-credentials-in-local-database.md` | 本机明文 SQLite，不依赖钥匙串 |
| Windows 贴靠布局 / 虚拟桌面 / 窗口位置分组 | `docs/adr/0032-windows-snap-and-virtual-desktops.md` | 最大化键上报、按桌面分组几何 |
| 界面截图 | `docs/images/` | 只被 `README.md` 引用 |

## 维护规则

1. **单一来源**：同一事实只在一个权威位置维护；需要复述时改成指针。工具链版本、性能基线、发布 secrets 是最容易漂移的三类。
2. **当前 vs 归档**：`performance.md` / `memory.md` 是当前口径；带日期的体检、测量快照只追加，不把旧数字改成新数字。新轮次先更新当前文档，再归档。
3. **孤儿文档**：新增 `docs/*.md` 必须在本表登记，或删除。没有入链的文档等于不存在。
4. **用户可见功能**：新功能落地时同步补 `GLOSSARY.md` 术语与 `docs/architecture.md` 条目；评审把「缺条目」视为未完成。
5. **ADR**：编号从 0001 起连续；已采纳的 ADR 只改「状态 / 相关链接」，不改历史决策正文。
6. **检查**：改完跑 `dart run tool/agent/cli.dart docs check`（CI 与 pre-commit 都会跑）。它校验路径 / 链接 / § 章节号 / 孤儿文档 / ADR 编号，以及工具链版本一致性。

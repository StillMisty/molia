# ADR-0052：设置首屏轻量重整——通用前置、强化分区标题与两列配平

- 状态：已采纳
- 日期：2027-01-01
- 相关：ADR-0027、ADR-0033、ADR-0044、`lib/pages/settings_page.dart`、
  `lib/widgets/app_section_header.dart`、
  `lib/widgets/settings/tiles/settings_tiles_support.dart`、
  `lib/widgets/settings/*_section.dart`、`docs/architecture.md` §6、
  `test/widgets/settings_page_cases.dart`、`test/widgets/settings_section_card_cases.dart`

## 背景

ADR-0044 之后首屏保持 9 张域卡，但阅读路径与视觉层级仍有几处不顺：

- 「通用」卡里的启动落点、底部导航、应用语言都是首次配置就会用到的设置，
  却排在「曲库与存储」「数据与同步」之后；
- 9 张卡的分区标题统一为 `titleSmall + onSurfaceVariant`，与行标题
  （`bodyLarge + onSurface`）相比更像 overline；域卡之间只靠 24dp 间距区分，
  长滚动下扫读路径弱；
- 宽屏两列按旧卡片顺序分列；卡片换位后左右列行数明显失衡；
- 歌词卡里平台限定的「桌面歌词」排在始终可用的「歌词与输出」之前，
  入口位置随平台能力变化。

## 决策

1. **卡片顺序按使用频率与心智顺序重排**，不增删域卡、不改任何设置键 / 默认值 /
   同步类别 / 深链：外观 → 播放 → 通用 → 歌词 → 音源与在线服务 → 曲库与存储 →
   数据与同步 → 桌面（仅桌面）→ 关于。
2. **首屏域卡标题升级为带图标的分区标题**：`SettingsSectionCard` 新增可选 `icon`；
   带图标时走 `AppSectionHeaderRole.section`（`titleMedium + onSurface`，
   主色 18dp 图标），左右缩进 12dp 与行首图标对齐；不传图标的设置子页保持
   `settings` 角色不变。首屏域卡间距经 `SettingsSectionGrid` 的 32dp 网格间距
   拉开，设置子页分区间距仍为 24dp。
3. **宽屏两列重新配平**：左列 `{0, 1, 2, 3}`（外观 / 播放 / 通用 / 歌词，
   日常体验与行为），右列（音源与在线服务 / 曲库与存储 / 数据与同步 / 桌面 /
   关于，内容、数据与系统）；列优先瀑布式不变。
4. **歌词卡入口稳定**：「歌词与输出」在前，「桌面歌词」按能力在后。
5. 其余卡片内排序、省流展开、启动选择投影、控件选型与弹层交互均沿用 ADR-0044。

## 后果

- 首屏行数与卡片数量不变；移动端先看到日常体验与通用配置，再进入内容与系统；
  宽屏左右列行数接近（约 16 / 17 行）。
- `AppSectionHeader` 新增 `icon` 参数；`SettingsSectionCard` 新增 `icon` 参数，
  首屏 9 张域卡传入域图标，子页调用无需改动。`SettingsSectionGrid` 首屏网格间距
  为 32dp，子页分区间距仍为 24dp。
- 测试补充首屏卡片顺序、带图标分区标题与宽屏左右列归属；不涉及数据迁移。

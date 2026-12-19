/// 收藏页局部紧凑策略：阈值由控件最小宽度推导，不新增全局宽度断点。
///
/// 只在收藏标题行 / 多选栏的局部 `LayoutBuilder` 里调用；其它页面 / 组件
/// 不应引用这里的常量（窗口档位仍只由 `AdaptiveLayout` 提供）。
library;

abstract final class FavoritesCompactPolicy {
  /// M3E 图标按钮 `sm` 的命中目标宽度（视觉 40 / 目标 48）。
  static const double actionSlotWidth = 48;
  static const double actionGap = 4;

  /// 标题切换器在极窄态仍要容纳的最小宽度（封面 / 书脊 + 展开箭头）。
  static const double titleSwitcherMinWidth = 72;

  /// 标题行常驻随机播放所需的最小可用宽：
  /// 切换器 72 + 随机前距 8 + 随机 / 搜索 / ⋮ 三个动作槽 3×48 + 两处 4dp 间距
  /// = 232。360 宽桌面壳内容区扣除页边距后约 232，仍保留常驻随机；
  /// 222 宽（可用约 198）收进 ⋮。
  static const double titleShuffleInlineMinWidth =
      titleSwitcherMinWidth + 8 + actionSlotWidth * 3 + actionGap * 2;

  static bool showTitleShuffle(double availableWidth) =>
      availableWidth >= titleShuffleInlineMinWidth;

  /// 多选栏常驻全部动作（关闭 / 全选 / 两个高频动作 + 可读计数）所需最小宽：
  /// 两侧 4dp 边距 8 + 4 个动作槽 4×48 + 计数最小可读宽 56 = 256。
  /// 222 宽走紧凑态（只留关闭 / 计数 / ⋮）；360 桌面壳内容区 264 仍保持
  /// 现有按钮排布。
  static const double selectionMinCountWidth = 56;
  static const double selectionBarInlineMinWidth =
      actionGap * 2 + actionSlotWidth * 4 + selectionMinCountWidth;

  static bool showInlineSelectionActions(double availableWidth) =>
      availableWidth >= selectionBarInlineMinWidth;
}

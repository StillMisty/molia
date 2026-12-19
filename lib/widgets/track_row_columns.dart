/// 曲目行列宽规范与渐进式列档位（行 / 表头 / `DesktopLayout` 共用唯一宽表）。
///
/// 为什么单独一层：列宽与「有没有专辑 / 播放时间列」必须行列两端同源——
/// 表头（`track_table_header.dart`）只接收同一对象，两处各写一套宽表迟早
/// 错位。列的有无是**整套表格**的决定（[albumWidth] = 0 隐藏专辑列、
/// [timeWidth] = 0 隐藏播放时间列），不是逐行的。
library;

/// 宽屏表格的列宽规范（行与表头共用的唯一宽表）。
class TrackRowColumnSpec {
  const TrackRowColumnSpec({
    this.titleMaxWidth = 480,
    this.artistWidth = 200,
    this.albumWidth = 200,
    this.timeWidth = 0,
    this.durationWidth = 64,
    this.minContentWidth = minWidth,
    this.compactSpec,
    this.isCompact = false,
  });

  /// 标题列宽度上限：超宽内容区里标题不再无限拉长，右侧固定列仍贴行右缘
  /// （表头列缘因此不用跟着重算）。
  final double titleMaxWidth;

  /// 艺术家列宽。
  final double artistWidth;

  /// 专辑列宽；0 = 整套表格不显示专辑列（精简档省略专辑）。
  final double albumWidth;

  /// 播放时间列宽；0 = 整套表格不显示该列（搜索结果 / 发现详情 / 收藏 /
  /// 本地歌曲都没有这列）。
  final double timeWidth;

  /// 时长列宽。
  final double durationWidth;

  /// 本套列不把行撑溢出所需的最小内容宽（内容宽 = 窗口宽 − 实际栏宽，判据见
  /// `DesktopLayout.tableColumnsFor` / `rowColumnsFor`）：固定列 + 行内网格
  /// （封面位与各处列间距）+ 行表面内边距 + 页面横向留白（桌面档 24×2）。
  /// 完整档按当前页边距算：默认一档 44 + 5×12 + (200+200+64+56) + 32 + 48
  /// = 704、历史档 44 + 6×12 + (180+180+120+64+56) + 32 + 48 = 796；两处
  /// 都有测试钉住（改列宽或页边距必须同步核算，否则阈值处就横向溢出）。
  /// 完整档阈值取**保守值** 720 / 812（按更大的页边距推得），页边距收窄后
  /// 余量只会更宽，不下调。
  final double minContentWidth;

  /// 完整档对应的精简档规范；精简档自身为 null。
  final TrackRowColumnSpec? compactSpec;

  /// 本规范是否精简档（与 [compactSpec] 反向对应）。
  final bool isCompact;

  /// 整套表格是否显示专辑列（`albumWidth == 0` 表示隐藏）。
  bool get hasAlbumColumn => albumWidth > 0;

  /// 整套表格是否显示播放时间列（仅播放历史为真）。
  bool get hasTimeColumn => timeWidth > 0;

  /// 精简档最小标题宽：保证标题列在最窄精简档仍可读（其余固定列已按全部
  /// 间距 / 内边距计入 [minContentWidth]）。
  static const double compactMinTitleWidth = 160;

  /// 行内网格常量（与 `M3EListItemTheme` 默认 token 同值：封面 44、槽间距
  /// 12、行表面水平内边距 32、页面横向留白 48）。行 / 表头实际布局仍读主题
  /// token；这里只用于推导精简档阈值，测试钉住一致。
  static const double coverSlotWidth = 44;
  static const double columnGap = 12;
  static const double rowHorizontalInset = 32;
  static const double pageHorizontalInset = 48;

  /// 表格模式行尾动作槽宽（⋮ 菜单 / 缓存标签 / 拖动把手都落在槽内）：
  /// 行与表头共用同一宽度，列左缘只由列宽决定，不随行尾内容漂移。
  /// 取值 56 = `TrackActionsMenu` 锚点（`M3EIconButton` md）的宽度。
  static const double trailingSlotWidth = 56;

  /// 精简标准档：标题 + 歌手 + 时长（省略专辑）。
  /// 最小内容宽 = 封面 44 + 4 段列间距 48 + (歌手 200 + 时长 64 + 行尾槽
  /// 56) + 行内边距 32 + 页边距 48 + 最小标题 160 = 652；
  /// 800×360 内容宽 704 命中，600 宽（内容 504）仍回退双行。
  static const double standardCompactMinWidth =
      coverSlotWidth +
      4 * columnGap +
      (200 + 64 + trailingSlotWidth) +
      rowHorizontalInset +
      pageHorizontalInset +
      compactMinTitleWidth;

  /// 精简历史档：标题 + 歌手 + 播放时间 + 时长（省略专辑，同时保住历史
  /// 时间与时长信息）。最小内容宽 = 封面 44 + 5 段列间距 60 + (歌手 140 +
  /// 时间 104 + 时长 56 + 行尾槽 56) + 行内边距 32 + 页边距 48 + 最小标题
  /// 160 = 700；与完整档 812 前后相接且仍低于 800×360 的 704。
  static const double historyCompactMinWidth =
      coverSlotWidth +
      5 * columnGap +
      (140 + 104 + 56 + trailingSlotWidth) +
      rowHorizontalInset +
      pageHorizontalInset +
      compactMinTitleWidth;

  /// 标准精简档（收藏 / 搜索 / 发现等标准合集）。
  static const TrackRowColumnSpec standardCompact = TrackRowColumnSpec(
    albumWidth: 0,
    minContentWidth: standardCompactMinWidth,
    isCompact: true,
  );

  /// 历史精简档（播放历史）。
  static const TrackRowColumnSpec historyCompact = TrackRowColumnSpec(
    titleMaxWidth: 400,
    artistWidth: 140,
    albumWidth: 0,
    timeWidth: 104,
    durationWidth: 56,
    minContentWidth: historyCompactMinWidth,
    isCompact: true,
  );

  /// 默认一档（搜索结果 / 发现详情 / 收藏 / 本地歌曲）：歌手 / 专辑 200、
  /// 时长 64，无播放时间列（收藏的蓝图列宽与本档同值）。
  static const TrackRowColumnSpec standard = TrackRowColumnSpec(
    compactSpec: standardCompact,
  );

  /// 播放历史：多一列「播放时间」，歌手 / 专辑相应收窄，标题上限同步下调
  /// （列宽总和按内容宽 1136 实测留得下）；固定列多一格，最小内容宽相应
  /// 抬高，否则 720–812 的内容区里表头 / 行会横向溢出。
  static const TrackRowColumnSpec history = TrackRowColumnSpec(
    titleMaxWidth: 400,
    artistWidth: 180,
    albumWidth: 180,
    timeWidth: 120,
    minContentWidth: 812,
    compactSpec: historyCompact,
  );

  /// 默认一档完整表格生效的最小内容宽（内容宽 = 窗口宽 − 实际栏宽；判据见
  /// `DesktopLayout.tableColumnsFor`）。
  static const double minWidth = 720;
}

/// 按内容宽解析某套列规范的档位：完整 → 精简 → null（双行）。
///
/// 完整档阈值仍走 [spec] 自己的 [TrackRowColumnSpec.minContentWidth]，
/// 精简档走 [spec.compactSpec] 的同一字段；调用方只消费返回值，不再自行
/// 比较第二套阈值。
TrackRowColumnSpec? resolveTrackRowColumns(
  double contentWidth,
  TrackRowColumnSpec spec,
) {
  if (contentWidth >= spec.minContentWidth) return spec;
  final compact = spec.compactSpec;
  if (compact != null && contentWidth >= compact.minContentWidth) {
    return compact;
  }
  return null;
}

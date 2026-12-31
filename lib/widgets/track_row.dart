import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_3_expressive/material_3_expressive.dart';
import 'package:material_ui/material_ui.dart';

import '../domain/models/track.dart';
import '../l10n/app_localizations.dart';
import '../theme/motion_policy.dart';
import '../utils/duration_text.dart';
import 'responsive.dart';
import 'card_list_surface.dart';
import 'inline_playing_title.dart';
import 'playback_selectors.dart';
import 'row_extent.dart';
import 'track_artwork.dart';
import 'track_row_columns.dart';

export 'track_row_columns.dart';

/// 曲目行里的歌手链接（名字 + 点击回调；回调为空 = 纯文本）。
///
/// 搜索结果行传入逐名可点的歌手（内置平台曲目带平台内 id 时）；其它入口
/// 只传整串 [TrackRowModel.artist]，两者互斥（[TrackRowModel.artists] 非空
/// 即优先）。链接沿用副标题配色，与收藏页等入口的作者文字视觉一致——可点
/// 只体现在命中区域与光标，不用另一种颜色把副标题拆成两截。
class TrackRowArtist {
  final String name;
  final VoidCallback? onTap;

  const TrackRowArtist({required this.name, this.onTap});

  @override
  bool operator ==(Object other) =>
      other is TrackRowArtist && other.name == name && other.onTap == onTap;

  @override
  int get hashCode => Object.hash(name, onTap);
}

/// 一行曲目的展示数据（不可变）。
///
/// 调用方只填自己有的字段，不再逐个参数拼行；表格 / 双行版式由
/// [TrackRowSurface.tableSpec] 决定（见 [TrackRow]）。
class TrackRowModel {
  const TrackRowModel({
    required this.title,
    this.artist = '',
    this.artists,
    this.artistNames = const [],
    this.coverUrl,
    this.durationMs,
    this.album = '',
    this.time = '',
    this.trailingText,
    this.trackId,
    this.coverKey,
    this.placeholderIcon,
    this.selected = false,
    this.selectionRetreat = 0,
    this.highlighted = false,
  });

  final String title;

  /// 双行副标题（纯文本）。歌词搜索时是命中片段；空串隐藏副标题。
  final String artist;

  /// 逐名可点的歌手（搜索结果）：非空时双行副标题按链接渲染。
  final List<TrackRowArtist>? artists;

  /// 表格歌手列的候选名（搜索行给全部歌手）；空则回退 [artist]。
  final List<String> artistNames;

  final String? coverUrl;

  /// 时长（毫秒）：双行档行尾 / 表格档时长列都由模块统一格式化。
  /// 未知传 null，行尾不占位。
  final int? durationMs;

  /// 专辑列文案（仅表格档渲染；空串 = 该格留空）。
  final String album;

  /// 播放时间列文案（仅 [TrackRowColumnSpec.hasTimeColumn] 的表格档渲染）。
  final String time;

  /// 行尾覆盖文案（播放次数等非时长信息）；null = 用 [durationMs] 格式化。
  /// 表格档不渲染（时长由列承担）。
  final String? trailingText;

  /// 行身份：传入后由 [TrackRow] 逐行订阅「是否当前曲目」。
  /// null = 不订阅（非曲目行，或不需要高亮当前曲目的场景；队列行也会传）。
  final TrackId? trackId;

  /// 自定义封面查询键（默认取 [trackId] 的 `sourceKey:songId`）。
  ///
  /// 不传 [trackId] 的曲目行（换源候选等）要显示自定义封面时显式给它；
  /// 普通非曲目行留 null，不会去查封面索引。
  final String? coverKey;

  /// 实际查询键：显式 [coverKey] 优先，否则回退 [trackId]。
  String? get effectiveCoverKey => coverKey ?? trackId?.uri;

  /// 无封面时的前导占位图标（歌词搜索结果这类没有图片的行）。
  ///
  /// 只有 [coverUrl] 与 [effectiveCoverKey] 都为空时才生效；有封面 /
  /// 自定义封面时行为完全不变（仍走 [TrackArtwork]，包括默认封面回退）。
  final IconData? placeholderIcon;

  final bool selected;

  /// 预测返回预览退出多选时选择态 / 勾选界面的退场进度（0 = 多选原状，
  /// 1 = 完全回到普通行）；只驱动展示，不改真实选择集。
  final double selectionRetreat;

  /// 选择态混合强度（1 = 完整选中，0 = 普通行）：底色 / 文字色 / 勾选 /
  /// 封面蒙版共用这一份，不随 `selectionRetreat` 改真实选择集。
  double get selectionMix =>
      selected ? 1 - selectionRetreat.clamp(0.0, 1.0) : 0.0;

  /// 键盘 / 鼠标悬停式的高亮游标（搜索遮罩的键盘预览行）：只高亮行表面，
  /// 不进入多选视觉（不翻勾选、不改标题色、不隐藏当前播放音柱）。
  final bool highlighted;

  /// 表格歌手列：全部歌手名按当前语言的列表分隔符连接；空则回退 [artist]。
  String tableArtist(String separator) =>
      artistNames.isEmpty ? artist : artistNames.join(separator);
}

/// 一个列表表面的行呈现口径（同一列表的所有行共用）。
///
/// 版式只由 [tableSpec] 决定：非空 = 宽屏表格（单行 + 独立列），null =
/// 双行（标题 + 副标题）。调用方不再自己判断「表格还是双行」以及哪些字段
/// 该让位（表格档自动忽略副标题 / 歌手链接 / 行尾覆盖文案）。
class TrackRowSurface {
  const TrackRowSurface({
    this.coverSize = TrackRow.defaultCoverSize,
    this.tableSpec,
    this.dense = false,
    this.showCheckWhenSelected = true,
    this.showFocusRing = false,
    this.showFocusFill = false,
  });

  /// 行内封面边长（队列 / 换源等紧凑列表用 40）。
  final double coverSize;

  /// 表格列规范：非空 = 表格档；null = 双行档。
  final TrackRowColumnSpec? tableSpec;

  /// 紧凑矮窗口的密集双行档（约 64dp、40dp 封面、12dp 卡片内边距）：
  /// 只影响双行档，表格档仍按列规范排版。默认 false 保持原 72dp 双行。
  final bool dense;

  /// 紧凑双行档的度量：行高 / 封面 / 卡片内边距 / 槽间距集中在这里，
  /// 行内渲染与 `CollectionTrackList` 的 itemExtent / 定位共用同一份。
  static const double denseRowExtent = 64;
  static const double denseCoverSize = 40;
  static const double denseHorizontalPadding = 12;
  static const double denseGap = 8;

  /// 多选态下把封面翻转为勾选图标；播放队列的选中行不需要。
  final bool showCheckWhenSelected;

  /// 键盘焦点环 / 焦点填充：默认关闭；搜索结果行打开。
  final bool showFocusRing;
  final bool showFocusFill;

  bool get isTable => tableSpec != null;

  /// 双行紧凑档是否生效（表格档优先，dense 不改变表格行高）。
  bool get usesDenseRow => dense && !isTable;

  /// 实际行内封面边长：紧凑双行固定 40，其余沿用调用方给的 [coverSize]。
  double get resolvedCoverSize => usesDenseRow ? denseCoverSize : coverSize;
}

/// 固定行高的曲目行（队列 / 收藏 / 历史 / 发现详情 / 搜索结果共用）。
///
/// 行高有三档，取 M3E 列表 token（见 [extentOf]）：表格档单行 56（标题 +
/// 独立列）、普通双行 72（标题 + 副标题）、紧凑双行 64（[TrackRowSurface.dense]，
/// 标题 + 副标题并折叠行尾时长），标题 / 列文案都单行省略；列表据此传
/// `itemExtent` 预取高度（分段列表再加 [gapOf] 行距），滚动条拇指尺寸与
/// 拖动定位精确。
///
/// 表面用共享的 [CardListSurface]（M3E 列表规范 + 弹簧 shape morph）；
/// 为什么不用 `M3EListItem` / `M3EListRowSurface` 见 docs/pitfalls.md #20。
///
/// 调用方只给 [TrackRowModel] + [TrackRowSurface] + 行内回调：当前曲目订阅
/// （[selectCurrentTrackState]）、时长格式化（[durationText]）、表格 / 双行
/// 版式与选中 / 当前优先级都在本模块内。
class TrackRow extends ConsumerWidget {
  const TrackRow({
    super.key,
    required this.model,
    this.position = M3ECardPosition.single,
    this.surface = const TrackRowSurface(),
    this.trailing,
    this.onTap,
    this.onLongPress,
    this.onSecondaryTap,
  });

  /// 非表格（双行）档在 1.0× 文字缩放下的行高（= M3E 列表 token
  /// `M3EListItemTheme.twoLineHeight` 的默认值）。
  ///
  /// 只作为「默认 token」保留；固定行高列表一律用 [extentOf] 按系统文字
  /// 缩放动态取高，不能再拿本常量当 `itemExtent`。
  static const double extent = 72;

  /// 固定行高（M3E 列表 token 作为最小值）：表格档是单行（标题 + 独立列），
  /// 普通双行 72，[TrackRowSurface.dense] 的紧凑双行 64；系统文字放大时按
  /// 实际字阶行高增长。列表 `itemExtent` 用 `extentOf(context, surface:) +
  /// gapOf(context)`，与行内 `SizedBox` 同源。
  static double extentOf(
    BuildContext context, {
    bool? tableColumns,
    TrackRowSurface? surface,
  }) {
    final m3e = M3ETheme.of(context);
    final M3EListItemTheme item = m3e.listTheme.item;
    final type = m3e.typeScale;
    final bool table = surface?.isTable ?? tableColumns ?? false;
    final bool dense = surface?.usesDenseRow ?? false;
    return scaledRowExtentOf(
      context,
      minExtent: table
          ? item.minHeight
          : dense
          ? TrackRowSurface.denseRowExtent
          : item.twoLineHeight,
      styles: [type.bodyLarge, type.bodyMedium],
      stacked: !table,
    );
  }

  /// 行内封面默认边长（行内封面位 = 本值 + 列表 token 的槽间距）：
  /// 表头（`track_table_header.dart`）按同一常量复刻留白结构。
  static const double defaultCoverSize = TrackRowColumnSpec.coverSlotWidth;

  /// 行数据：标题 / 歌手 / 封面 / 时长 / 身份 / 选中态。
  final TrackRowModel model;

  /// 行在列表中的位置：决定静止形状（首/末行外侧 16dp、内行 4dp）。
  /// 由列表用 `calculateCardPosition(index, count)` 计算。
  final M3ECardPosition position;

  /// 列表表面的呈现口径（封面尺寸 / 表格规范 / 勾选策略）。
  final TrackRowSurface surface;

  /// 行尾插槽（排序把手、菜单按钮等）。
  final Widget? trailing;

  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  /// 行表面右键回调（桌面平台生效）：参数 = 右键落点的全局坐标，供操作菜单
  /// 在落点弹出（`showTrackActionsMenuAtPointer`）。触摸平台 / null 时无手势，
  /// 行为与不传时逐像素一致。
  final void Function(Offset globalPosition)? onSecondaryTap;

  /// 分段列表的相邻行距（M3E 列表卡片 token）。
  /// 列表 itemExtent 用 `TrackRow.extentOf(context, ...) + TrackRow.gapOf(context)`。
  static double gapOf(BuildContext context) =>
      M3ETheme.of(context).listTheme.cardList.gap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final M3EThemeData m3e = M3ETheme.of(context);
    final M3EColorScheme scheme = m3e.colorScheme;
    final M3ETypeScale type = m3e.typeScale;
    // 行内网格与表头同源：槽间距与表面内边距都取 M3E 列表 token（默认
    // 12 / 16），紧凑双行档按 TrackRowSurface 的 dense 度量收紧；
    // `track_table_header.dart` 用同一批值复刻留白结构。
    final M3EListItemTheme itemTheme = m3e.listTheme.item;
    final bool dense = surface.usesDenseRow;
    final double gap = dense ? TrackRowSurface.denseGap : itemTheme.gap;
    final double horizontalPadding = dense
        ? TrackRowSurface.denseHorizontalPadding
        : itemTheme.horizontalPadding;
    final bool selected = model.selected;
    final double selectionMix = model.selectionMix;
    final bool highlighted = model.highlighted;
    final TrackId? trackId = model.trackId;
    // 当前曲目订阅只有这一份实现：行自己的 build 里逐行 select，只重建本行。
    final CurrentTrackState current = trackId == null
        ? (isCurrent: false, isPlaying: false)
        : selectCurrentTrackState(ref, trackId);
    final bool isCurrent = current.isCurrent;
    final bool isPlaying = current.isPlaying;
    final Color baseTitleColor = Color.lerp(
      scheme.onSurface,
      scheme.onSecondaryContainer,
      selectionMix,
    )!;
    final Color currentTitleColor = Color.lerp(
      scheme.primary,
      scheme.onSecondaryContainer,
      selectionMix,
    )!;
    final Color supportingColor = Color.lerp(
      scheme.onSurfaceVariant,
      scheme.onSecondaryContainer,
      selectionMix,
    )!;
    // 当前曲目的状态进整行语义：角标图形本身被排除语义，读屏仍能听到
    // 「正在播放 / 已暂停」。没有 l10n delegate 的组件测试省略状态词。
    final l10n = AppLocalizations.of(context);
    final stateLabel = isCurrent
        ? (isPlaying ? l10n?.nowPlayingSection : l10n?.nowPlayingPaused)
        : null;
    final artistLinks = model.artists;
    final TrackRowColumnSpec? tableSpec = surface.tableSpec;
    final artistSeparator =
        l10n?.artistListSeparator ??
        lookupAppLocalizations(const Locale('zh')).artistListSeparator;
    final tableArtist = model.tableArtist(artistSeparator);
    final semanticArtist = tableSpec == null ? model.artist : tableArtist;
    final semanticLabel = [
      semanticArtist.isEmpty ? model.title : '${model.title}, $semanticArtist',
      ?stateLabel,
    ].join(', ');
    final String? durationLabel = durationText(model.durationMs);
    final String? trailingText = model.trailingText ?? durationLabel;
    // 紧凑双行把时长 / 行尾元信息折进副标题（`歌手 · 4:06`），把行尾宽度
    // 还给标题；普通双行仍保留独立行尾时长。
    final String? denseMeta = dense ? trailingText : null;

    Widget row = CardListSurface(
      position: position,
      selected: selected || highlighted,
      selectedOpacity: selected ? selectionMix : 1,
      onPressed: onTap,
      onLongPress: onLongPress,
      semanticLabel: semanticLabel,
      showFocusRing: surface.showFocusRing,
      showFocusFill: surface.showFocusFill,
      padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
      child: SizedBox(
        height: TrackRow.extentOf(context, surface: surface),
        child: LayoutBuilder(
          builder: (context, constraints) => Row(
            children: [
              _buildLeading(context, scheme),
              SizedBox(width: gap),
              Expanded(
                child: tableSpec == null
                    ? _buildTwoLineText(
                        type: type,
                        color: baseTitleColor,
                        currentColor: currentTitleColor,
                        supportingColor: supportingColor,
                        artistLinks: artistLinks,
                        isCurrent: isCurrent,
                        isPlaying: isPlaying,
                        denseMeta: denseMeta,
                      )
                    // 标题列上限（[TrackRowColumnSpec.titleMaxWidth]）：
                    // Align 先把 Expanded 的紧约束放松，ConstrainedBox 的上限
                    // 才真正生效（直接套在 Expanded 里会被紧约束顶回满宽）。
                    // 标题格仍占满剩余宽度，右侧固定列（含表头）列缘不动。
                    : Align(
                        alignment: Alignment.centerLeft,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: tableSpec.titleMaxWidth,
                          ),
                          child: _buildTitleLine(
                            type: type,
                            color: baseTitleColor,
                            currentColor: currentTitleColor,
                            isCurrent: isCurrent,
                            isPlaying: isPlaying,
                          ),
                        ),
                      ),
              ),
              if (tableSpec != null) ...[
                SizedBox(width: gap),
                _buildColumn(
                  tableArtist,
                  tableSpec.artistWidth,
                  type.bodyMedium.copyWith(color: supportingColor),
                ),
                if (tableSpec.hasAlbumColumn) ...[
                  SizedBox(width: gap),
                  _buildColumn(
                    model.album,
                    tableSpec.albumWidth,
                    type.bodyMedium.copyWith(color: supportingColor),
                  ),
                ],
                if (tableSpec.hasTimeColumn) ...[
                  SizedBox(width: gap),
                  _buildColumn(
                    model.time,
                    tableSpec.timeWidth,
                    type.bodyMedium.copyWith(color: supportingColor),
                  ),
                ],
                SizedBox(width: gap),
                _buildColumn(
                  durationLabel ?? '',
                  tableSpec.durationWidth,
                  type.bodyMedium.copyWith(color: supportingColor),
                ),
                SizedBox(width: gap),
                // 行尾固定槽：行尾内容（⋮ 菜单 / 缓存标签 / 拖动把手）按
                // 槽宽布局，列左缘不因内容有无、宽窄而左右移动；表头按同一
                // 槽宽预留，两侧列缘恒对齐。
                SizedBox(
                  width: TrackRowColumnSpec.trailingSlotWidth,
                  child: trailing == null
                      ? null
                      : Align(
                          alignment: Alignment.centerRight,
                          child: IconTheme.merge(
                            data: IconThemeData(
                              color: supportingColor,
                              size: 20,
                            ),
                            child: trailing!,
                          ),
                        ),
                ),
              ],
              if (tableSpec == null && !dense && trailingText != null) ...[
                SizedBox(width: gap),
                // 行尾元信息贴行右缘：普通 Text 取自身宽度（不用 Flexible：
                // loose Flexible 会与标题列平分剩余宽度，时长只有 28dp 却
                // 占走一半、右侧留白）。封顶半行宽 + 省略：窄屏/超长元信息
                // 收缩省略，而不是把行撑溢出。
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: constraints.maxWidth / 2,
                  ),
                  child: Text(
                    trailingText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    softWrap: false,
                    style: type.labelSmall.copyWith(color: supportingColor),
                  ),
                ),
              ],
              if (tableSpec == null && trailing != null) ...[
                SizedBox(width: gap),
                IconTheme.merge(
                  data: IconThemeData(color: supportingColor, size: 20),
                  child: trailing!,
                ),
              ],
            ],
          ),
        ),
      ),
    );

    if (!isDesktopPlatform()) return row;
    if (onSecondaryTap != null) {
      // 桌面：右键 = 行操作菜单（在落点弹出，行尾没有 ⋮ 锚点）。外挂一个
      // 只声明次级手势的 GestureDetector：主键 / 长按仍归 CardListSurface
      // （M3ECard 的 InkWell 不声明次级手势），两边在竞技场里各认各的按钮，
      // 互不抢手势。
      row = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onSecondaryTapUp: (details) => onSecondaryTap!(details.globalPosition),
        child: row,
      );
    }
    return row;
  }

  /// 双行档副标题：逐名可点歌手优先，否则整串纯文本（空串隐藏副标题）。
  ///
  /// 歌手链接与纯文本共用 [supportingColor]：同一行副标题不因是否可点换色，
  /// 与收藏页等普通曲目行的作者观感一致。
  Widget _buildTwoLineText({
    required M3ETypeScale type,
    required Color color,
    required Color currentColor,
    required Color supportingColor,
    required List<TrackRowArtist>? artistLinks,
    required bool isCurrent,
    required bool isPlaying,
    String? denseMeta,
  }) {
    final meta = denseMeta == null || denseMeta.isEmpty ? null : denseMeta;
    final hasLinks = artistLinks != null && artistLinks.isNotEmpty;
    final hasArtist = model.artist.isNotEmpty;
    final subtitle = hasArtist && meta != null
        ? '${model.artist} · $meta'
        : (hasArtist ? model.artist : meta);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildTitleLine(
          type: type,
          color: color,
          currentColor: currentColor,
          isCurrent: isCurrent,
          isPlaying: isPlaying,
        ),
        if (hasLinks)
          _ArtistLinks(
            artists: artistLinks,
            style: type.bodyMedium.copyWith(color: supportingColor),
            suffix: meta == null ? null : ' · $meta',
          )
        else if (subtitle != null)
          Text(
            subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: type.bodyMedium.copyWith(color: supportingColor),
          ),
      ],
    );
  }

  /// 标题行：当前曲目在歌名左侧内联三柱均衡器（不压封面角落）。
  ///
  /// 播放态标识与发现页推荐卡（`AiDjCarouselTitle`）共用
  /// [InlinePlayingTitle]：裸三柱 + 6dp 间距，槽位与标题色一起进出；
  /// 暂停时停在当前相位。多选勾选态让出位置（选中行只留封面蒙版 +
  /// 勾选），队列等「selected 只表达高亮」的行
  /// （`showCheckWhenSelected == false`）仍显示。
  Widget _buildTitleLine({
    required M3ETypeScale type,
    required Color color,
    required Color currentColor,
    required bool isCurrent,
    required bool isPlaying,
  }) {
    final double selectionMix = model.selectionMix;
    final showsCheck = surface.showCheckWhenSelected && selectionMix > 0.5;
    return InlinePlayingTitle(
      identity: (model.trackId, model.title, model.artist, model.coverKey),
      title: model.title,
      style: type.bodyLarge,
      color: color,
      currentColor: currentColor,
      isCurrent: isCurrent && !showsCheck,
      isPlaying: isPlaying,
    );
  }

  /// 表格列单元格：固定列宽 + 单行省略（列宽来自 [TrackRowColumnSpec]，
  /// 与表头同源）。
  ///
  /// 空串照常渲染空 [Text]：列位置由列宽占住，不因缺值左右移动。
  Widget _buildColumn(String text, double width, TextStyle style) {
    return SizedBox(
      width: width,
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        softWrap: false,
        style: style,
      ),
    );
  }

  /// 无封面行的前导图标位：与封面同尺寸、同一套圆角 token。
  Widget _buildPlaceholderIcon(M3EColorScheme scheme, IconData icon) {
    final coverSize = surface.resolvedCoverSize;
    return Container(
      width: coverSize,
      height: coverSize,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: M3EShapes.radiusMedium,
      ),
      child: Icon(icon, size: coverSize * 0.5, color: scheme.onSurfaceVariant),
    );
  }

  /// 缩略图 + 多选蒙版。
  ///
  /// 多选时封面留在前导槽里，选中态只在封面上盖一层与行底色同源的蒙版 +
  /// 勾选，而不是用勾选图标替换封面：缩略图始终可辨。播放态音柱在歌名
  /// 左侧（见 [_buildTitleLine]），封面角落不再叠角标。
  ///
  /// 自定义封面 / 默认封面订阅收在 [TrackArtwork] 内：行内不再自己听
  /// revision，选择 / 恢复封面后不换行也会立即换图。
  Widget _buildLeading(BuildContext context, M3EColorScheme scheme) {
    final double selectionMix = model.selectionMix;
    final double coverSize = surface.resolvedCoverSize;
    final bool hasCover =
        (model.coverUrl?.isNotEmpty ?? false) ||
        (model.effectiveCoverKey?.isNotEmpty ?? false);
    final IconData? placeholderIcon = model.placeholderIcon;
    final Widget cover = placeholderIcon != null && !hasCover
        ? _buildPlaceholderIcon(scheme, placeholderIcon)
        : TrackArtwork(
            coverKey: model.effectiveCoverKey,
            originalUrl: model.coverUrl,
            size: coverSize,
            borderRadius: M3EShapes.radiusMedium,
            memCacheWidth: (coverSize * MediaQuery.devicePixelRatioOf(context))
                .round(),
            fallbackColor: Theme.of(context)
                .colorScheme
                .surfaceContainerHighest,
          );
    if (!surface.showCheckWhenSelected) return cover;
    // 前导槽按封面尺寸固定：蒙版与勾选叠在封面之上，不换子项，槽宽不随
    // 选中态变化（标题与表格列因此不左右移动，表头仍按封面尺寸对齐）。
    return SizedBox.square(
      dimension: coverSize,
      child: Stack(
        fit: StackFit.expand,
        children: [
          cover,
          IgnorePointer(
            child: AnimatedOpacity(
              // 选中 = 在封面上淡入同色蒙版 + 勾选；取消选中淡出回原封面。
              // 预测返回预览时由手势进度直接驱动，避免隐式动画延迟。
              opacity: selectionMix,
              duration: model.selectionRetreat > 0
                  ? Duration.zero
                  : effectDurationOf(context, M3EMotion.short4),
              curve: M3EMotion.emphasizedDecelerate,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  // 与选中行底色同源（secondaryContainer），缩略图仍透出。
                  color: scheme.secondaryContainer.withValues(alpha: 0.60),
                  borderRadius: M3EShapes.radiusMedium,
                ),
                child: Center(
                  child: Icon(
                    Icons.check_rounded,
                    size: coverSize * 0.55,
                    color: scheme.onSecondaryContainer,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 逐名可点的歌手副标题：单行 `Text.rich` + 每个可点名字一个
/// [TapGestureRecognizer]（点击不触发行本身的播放手势）。
///
/// 为什么是 StatefulWidget：识别器必须持有并释放（`dispose`），
/// stateless 的 `Text.rich` 每次 build 新建识别器会泄漏。重建时先释放上一批
/// 识别器——手势只在帧间事件循环里派发，build 期释放是安全的。
class _ArtistLinks extends StatefulWidget {
  const _ArtistLinks({required this.artists, required this.style, this.suffix});

  final List<TrackRowArtist> artists;
  final TextStyle style;
  final String? suffix;

  @override
  State<_ArtistLinks> createState() => _ArtistLinksState();
}

class _ArtistLinksState extends State<_ArtistLinks> {
  final List<TapGestureRecognizer> _recognizers = <TapGestureRecognizer>[];

  @override
  void dispose() {
    _releaseRecognizers();
    super.dispose();
  }

  void _releaseRecognizers() {
    for (final recognizer in _recognizers) {
      recognizer.dispose();
    }
    _recognizers.clear();
  }

  @override
  Widget build(BuildContext context) {
    _releaseRecognizers();
    final separator =
        AppLocalizations.of(context)?.artistListSeparator ??
        lookupAppLocalizations(const Locale('zh')).artistListSeparator;
    final spans = <TextSpan>[];
    for (var index = 0; index < widget.artists.length; index++) {
      final artist = widget.artists[index];
      if (index > 0) spans.add(TextSpan(text: separator, style: widget.style));
      final onTap = artist.onTap;
      final recognizer = onTap == null
          ? null
          : (TapGestureRecognizer()..onTap = onTap);
      if (recognizer != null) _recognizers.add(recognizer);
      spans.add(
        TextSpan(
          text: artist.name,
          style: widget.style,
          recognizer: recognizer,
        ),
      );
    }
    if (widget.suffix case final suffix?) {
      spans.add(TextSpan(text: suffix, style: widget.style));
    }
    return Text.rich(
      TextSpan(children: spans),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: widget.style,
    );
  }
}

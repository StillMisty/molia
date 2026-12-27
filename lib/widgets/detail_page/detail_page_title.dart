/// 详情页 AppBar 标题与顶部 Hero 的显隐协调。
///
/// 详情页顶部已经有封面 / 头像 + 大号标题；AppBar 在 Hero 仍可见时留空，
/// 滚动过 Hero 后再显示同名标题，避免同一屏出现两遍。阈值由
/// `PagedTrackCollectionBody` 按真实头部高度统一维护，页面只共享同一份
/// [DetailPageTitleVisibility]。
library;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

/// 详情页 AppBar 标题显隐：`false` = 顶部 Hero 仍可见（AppBar 不显示视觉
/// 标题），`true` = 滚动过头部后显示标题。
class DetailPageTitleVisibility extends ValueNotifier<bool> {
  DetailPageTitleVisibility({bool visible = false}) : super(visible);
}

/// AppBar 标题槽：视觉标题随 Hero 显隐，语义标题始终保留。
///
/// M3EAppBar 会给标题槽包 `Semantics(header: true)`；这里用外层
/// [Semantics] + [ExcludeSemantics] 保证无视觉标题时读屏仍能读到页面名，
/// 有视觉标题时也不会重复播报两遍。
class DetailPageTitle extends StatelessWidget {
  const DetailPageTitle({
    super.key,
    required this.title,
    required this.visibility,
  });

  final String title;
  final ValueListenable<bool> visibility;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: visibility,
      builder: (context, visible, _) => Semantics(
        label: title,
        child: ExcludeSemantics(
          child: visible
              ? Text(title, maxLines: 1, overflow: TextOverflow.ellipsis)
              : const SizedBox.shrink(),
        ),
      ),
    );
  }
}

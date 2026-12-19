/// 收藏页拆分后的页面内模型与无状态小工具。
///
/// 这里只放「页面自己定义、但不止一个拆分文件要用」的值：正文四态标识与
/// 曲库摘要。智能列表展示名 / 图标和弹层条目由 `FavoritesViewModel` 持有
/// （providers 层），避免页面与 ViewModel 各存一份；头部尺寸见
/// `favorites_header_metrics.dart`。
library;

import '../../domain/models/library_browse.dart';
import '../../l10n/app_localizations.dart';

/// 收藏页正文区的四态标识：只喂给 `CrossFadeSwap` 做「值变才过渡」判断。
///
/// 用 enum 而不是 `(bool, bool, bool)` record：四态互斥，多一个
/// `isLoading && hasFailed` 组合会让过渡的 key 可能落到不存在的分支上。
enum FavoritesCollectionSurface { loading, failed, libraryBrowse, body }

/// 曲库摘要：没有可浏览内容时不显示「0 张专辑 · 0 位歌手」。
String? libraryBrowseSummary(AppLocalizations l10n, LibraryBrowseIndex? index) {
  if (index == null || (index.albums.isEmpty && index.artists.isEmpty)) {
    return null;
  }
  return l10n.libraryBrowseSummary(index.albums.length, index.artists.length);
}

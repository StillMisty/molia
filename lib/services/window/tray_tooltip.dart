/// 托盘 tooltip 文案：
///
/// - 空闲态：只显示应用名；
/// - 播放态：去掉应用名，曲名与歌手各占一行，不依赖系统自动折行；
/// - 超长内容不截断，保留完整曲名与歌手。
library;

/// 组装托盘 tooltip 文案；元数据里的换行 / 连续空白归一成单个空格。
String buildTrayTooltip({
  required String brand,
  String? title,
  String artists = '',
}) {
  final normalizedBrand = _normalizeSpace(brand);
  final normalizedTitle = _normalizeSpace(title ?? '');
  final normalizedArtists = _normalizeSpace(artists);

  if (normalizedTitle.isEmpty) return normalizedBrand;
  if (normalizedArtists.isEmpty) return normalizedTitle;
  return '$normalizedTitle\n$normalizedArtists';
}

String _normalizeSpace(String value) =>
    value.replaceAll(RegExp(r'\s+'), ' ').trim();

/// 封面本地化适配：把组合根注入的 `ArtworkCache` 转成系统媒体会话使用的
/// 本地地址解析函数（Windows 裸路径 / 其余平台 `file://`）。
library;

import '../services/artwork/artwork_cache.dart';
import 'media_artwork_uri.dart';

Future<String?> Function(String) artworkUriResolverFor(ArtworkCache? cache) {
  if (cache == null) return (_) async => null;
  return (url) async {
    final path = await cache.cachedFilePath(url);
    return path == null ? null : mediaArtworkUriForPath(path);
  };
}

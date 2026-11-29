/// 车机媒体库与系统媒体会话之间的薄桥接。
///
/// handler 只负责播放状态映射；浏览树注册、`playFromMediaId` /
/// `playFromSearch` 的翻译与后台冷启动后的补激活收在这里，避免
/// `local_audio_handler.dart` 继续膨胀。
library;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter_media_session/flutter_media_session.dart';

import '../services/cast/car_browse_tree.dart';
import '../services/cast/car_media_library.dart';
import '../sources/source_track.dart';
import 'media_session_backend.dart';
import 'media_session_copy.dart';

/// 车机媒体库桥：持有浏览回调并把系统动作翻译成媒体库播放入口。
class CarMediaSessionBridge {
  CarMediaSessionBridge({
    required this.backend,
    required this.copy,
    required this.ensureSessionActive,
    required this.play,
    required this.seek,
  });

  final MediaSessionBackend backend;
  final ValueListenable<MediaSessionCopy> copy;
  final Future<void> Function() ensureSessionActive;
  final Future<void> Function() play;
  final Future<void> Function(Duration) seek;

  CarMediaLibrary? _library;

  /// 注册浏览回调；平台没有媒体库服务时后端保持 no-op。
  Future<void> attach(CarMediaLibrary library) {
    _library = library;
    return backend.setMediaLibrary(_children);
  }

  /// 关闭浏览（测试 / 后端释放用）。
  Future<void> detach() {
    _library = null;
    return backend.setMediaLibrary(null);
  }

  Future<List<MediaLibraryItem>> _children(String parentId) async {
    final library = _library;
    if (library == null) return const [];
    final nodes = await library.children(parentId, copy.value.carLabels);
    return [
      for (final node in nodes)
        MediaLibraryItem(
          id: node.id,
          title: node.title,
          subtitle: node.subtitle,
          isBrowsable: node.isBrowsable,
          isPlayable: node.isPlayable,
        ),
    ];
  }

  /// 选中媒体库条目：恢复请求先 seek 到保存进度再播放，普通选择按节点 id
  /// 解析成集合 / 下标后交给资料库播放入口。
  Future<void> playFromMediaId(MediaAction action) async {
    final mediaId = action.mediaId;
    if (mediaId == null) return;
    await ensureSessionActive();
    if (action.isResumption) {
      final start = action.startPosition;
      if (start != null) await seek(start);
      await play();
      return;
    }
    final library = _library;
    if (library == null) return;
    final parsed = CarBrowseTreeBuilder.actionForId(mediaId);
    if (parsed == null) return;
    await library.play(parsed, copy.value.carLabels);
  }

  /// 语音请求：首次请求时补激活会话（后台冷启动路径）。
  Future<void> playFromSearch(MediaAction action) async {
    final query = action.query;
    if (query == null || query.trim().isEmpty) return;
    final library = _library;
    if (library == null) return;
    await ensureSessionActive();
    await library.playFromSearch(query, copy.value.carLabels);
  }
}

/// 系统恢复条目：id 用曲目稳定键（`sourceKey:songId`），与播放会话 / 队列
/// 同一口径；恢复请求按保存的会话续播，不靠 id 反查队列。
MediaLibraryItem? resumptionItemForTrack(
  SourceTrack? track, {
  String? artworkUri,
}) {
  if (track == null) return null;
  final artist = track.artist.trim();
  return MediaLibraryItem(
    id: track.id,
    title: track.title,
    subtitle: artist.isEmpty ? null : artist,
    artworkUri: artworkUri,
  );
}

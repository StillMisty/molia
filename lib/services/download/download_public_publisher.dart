/// 下载公共目录发布：公共 Downloads 副本的发布 / 回收与音频 MIME 映射的
/// 唯一实现。
///
/// 为什么独立成模块：音频下载完成时的 best-effort 发布、启动后的补发布与
/// 删除下载时的副本回收共用同一套开关 / 失败语义；若分在编排器与服务维护
/// 面各写一份，失败日志、开关读取或 MIME 归类很容易分叉。发布副本只用于
/// 文件管理器 / 其它播放器可见，不参与播放取链。
library;

import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;

import '../../data/downloads/downloads_publisher.dart';
import 'download_settings.dart';

/// 公共目录发布器（组合根注入 `DownloadsPublisher`；非 Android 为空实现）。
class DownloadPublicPublisher {
  DownloadPublicPublisher({required this._publisher, this._settings});

  final DownloadsPublisher _publisher;
  final DownloadSettings? _settings;
  final Logger _logger = Logger('molia.download_service');

  /// 当前平台是否支持发布公共 Downloads 副本（仅 Android）。
  bool get supported => _publisher.supported;

  /// 发布公共 Downloads 副本（best-effort）。
  ///
  /// 平台不支持 / 设置关闭 / 失败一律返回 null，调用方继续落库（公共副本
  /// 只是发布副本，不参与播放取链）。
  Future<String?> publish(String filePath, String displayName) async {
    if (!_publisher.supported) return null;
    if (!(_settings?.publishToPublicDir ?? true)) return null;
    try {
      final uri = await _publisher.publish(
        sourcePath: filePath,
        displayName: displayName,
        mimeType: audioMimeTypeForPath(filePath),
      );
      if (uri == null) {
        _logger.warning('公共目录发布失败: $displayName');
      } else {
        _logger.info('公共目录发布完成: $uri');
      }
      return uri;
    } catch (e) {
      _logger.warning('公共目录发布失败: $e');
      return null;
    }
  }

  /// 回收公共 Downloads 副本（best-effort：失败只记日志）。
  Future<void> remove(String uri) async {
    if (!_publisher.supported) return;
    try {
      if (!await _publisher.remove(uri)) {
        _logger.warning('公共副本删除失败: $uri');
      }
    } catch (e) {
      _logger.warning('公共副本删除失败: $e');
    }
  }

  /// 公共目录发布用的音频 MIME 类型（MediaStore 按它归类；未知回退
  /// `application/octet-stream`）。
  static String audioMimeTypeForPath(String path) {
    final ext = p.extension(path).toLowerCase().replaceFirst('.', '');
    return switch (ext) {
      'mp3' => 'audio/mpeg',
      'flac' => 'audio/flac',
      'm4a' || 'mp4' => 'audio/mp4',
      'aac' => 'audio/aac',
      'ogg' || 'oga' => 'audio/ogg',
      'opus' => 'audio/opus',
      'wav' => 'audio/wav',
      'ape' => 'audio/x-ape',
      'wma' => 'audio/x-ms-wma',
      'mka' => 'audio/x-matroska',
      _ => 'application/octet-stream',
    };
  }
}

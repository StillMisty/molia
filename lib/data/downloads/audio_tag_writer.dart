/// 下载完成后的音频标签写入：标题 / 歌手 / 专辑 / 歌词 / 封面。
///
/// **为什么自写而不是用包**：`phonic` 等纯 Dart 包写出的 ID3 文本帧编码
/// 不自洽（声明 UTF-16 却写无 BOM 的 UTF-16LE），ffmpeg/ffprobe 直接跳过
/// 帧；FFI/TagLib 绑定又会引入原生构建链。这里只覆盖下载最常见的两种格式，
/// 帧结构按规范手写，用 ffprobe 验证：
/// - **MP3**：ID3v2.3（UTF-16LE + BOM 文本、USLT 歌词、APIC 封面）；
/// - **FLAC**：Vorbis Comment（TITLE/ARTIST/ALBUM/LYRICS）+ PICTURE 块。
///
/// 其余格式（m4a / ogg / wav…）与写入失败都返回 false——sidecar 文件
/// （`.lrc` / 封面图）仍然保留，下载结果不受影响。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;

import 'download_storage.dart';

final _logger = Logger('molia.audio_tag_writer');

/// 标签重写产物：新前缀（ID3v2 / FLAC 元数据）+ 原音频帧起始偏移。
typedef _PreparedTags = ({Uint8List prefix, int audioStart});

/// 把下载元数据写入音频文件标签；不支持 / 失败返回 false。
///
/// 重写走「新标签前缀 + 原文件从音频帧起点流式拷贝」：不把整首歌读进内存，
/// 也不在 UI isolate 上做整文件 `BytesBuilder` 拼接。磁盘字节仍是「读一次
/// 原音频 + 写一次新文件」，但大 FLAC 不再产生几十 MB 的临时 Uint8List。
Future<bool> embedDownloadTags({
  required DownloadStorage storage,
  required String filePath,
  String? containerExtension,
  required String title,
  required String artist,
  required String album,
  String? lyrics,
  Uint8List? coverBytes,
  String coverMimeType = 'image/jpeg',
}) async {
  // 暂存音频以 `.part` 结尾（崩溃清扫识别），格式选择必须由调用方传最终
  // 容器的扩展名，不能从暂存路径后缀推断。
  var extension = (containerExtension ?? p.extension(filePath)).toLowerCase();
  if (extension.isNotEmpty && !extension.startsWith('.')) {
    extension = '.$extension';
  }
  if (extension != '.mp3' && extension != '.flac') return false;
  final text = lyrics?.trim();
  final lyricText = (text == null || text.isEmpty) ? null : text;
  final tempPath = '$filePath$downloadPartSuffix';
  try {
    final _PreparedTags? prepared = switch (extension) {
      '.mp3' => await _prepareMp3Tags(
        storage,
        filePath,
        title: title,
        artist: artist,
        album: album,
        lyrics: lyricText,
        coverBytes: coverBytes,
        coverMimeType: coverMimeType,
      ),
      '.flac' => await _prepareFlacTags(
        storage,
        filePath,
        title: title,
        artist: artist,
        album: album,
        lyrics: lyricText,
        coverBytes: coverBytes,
        coverMimeType: coverMimeType,
      ),
      _ => null,
    };
    if (prepared == null) return false;
    final audio = await storage.readStream(
      filePath,
      start: prepared.audioStart,
    );
    await storage.writeStream(tempPath, _prepend(prepared.prefix, audio));
    await storage.rename(tempPath, filePath);
    return true;
  } catch (e) {
    // 半成品不能留在下载目录：否则下次下载会被当成可续传的 `.part`。
    await storage.deleteQuietly(tempPath);
    _logger.warning('音频标签写入失败（保留 sidecar）: $e');
    return false;
  }
}

Stream<List<int>> _prepend(Uint8List prefix, Stream<List<int>> rest) async* {
  if (prefix.isNotEmpty) yield prefix;
  yield* rest;
}

Future<_PreparedTags?> _prepareMp3Tags(
  DownloadStorage storage,
  String filePath, {
  required String title,
  required String artist,
  required String album,
  required String? lyrics,
  required Uint8List? coverBytes,
  required String coverMimeType,
}) async {
  final head = await storage.readHead(filePath, 10);
  if (head == null || head.isEmpty) return null;
  return (
    prefix: _buildId3v23Tag(
      title: title,
      artist: artist,
      album: album,
      lyrics: lyrics,
      coverBytes: coverBytes,
      coverMimeType: coverMimeType,
    ),
    audioStart: _id3v2AudioStart(head),
  );
}

/// 新 ID3v2.3 标签（不含音频数据）。
Uint8List _buildId3v23Tag({
  required String title,
  required String artist,
  required String album,
  required String? lyrics,
  required Uint8List? coverBytes,
  required String coverMimeType,
}) {
  final frames = BytesBuilder();
  if (title.isNotEmpty) frames.add(_id3TextFrame('TIT2', title));
  if (artist.isNotEmpty) frames.add(_id3TextFrame('TPE1', artist));
  if (album.isNotEmpty) frames.add(_id3TextFrame('TALB', album));
  if (lyrics != null) frames.add(_id3UsltFrame(lyrics));
  if (coverBytes != null && coverBytes.isNotEmpty) {
    frames.add(_id3ApicFrame(coverBytes, coverMimeType));
  }
  final framesBytes = frames.takeBytes();
  final header = BytesBuilder()
    ..add(const [0x49, 0x44, 0x33]) // 'ID3'
    ..add(const [0x03, 0x00]) // v2.3, revision 0
    ..addByte(0x00) // flags：无 unsynchronisation / extended header
    ..add(_syncSafe(framesBytes.length));
  return (BytesBuilder()
        ..add(header.takeBytes())
        ..add(framesBytes))
      .takeBytes();
}

/// 原文件音频帧起点：跳过开头的 ID3v2 标签（若存在）。
int _id3v2AudioStart(Uint8List head) {
  if (head.length < 10) return 0;
  if (head[0] != 0x49 || head[1] != 0x44 || head[2] != 0x33) return 0;
  final size =
      (head[6] & 0x7F) << 21 |
      (head[7] & 0x7F) << 14 |
      (head[8] & 0x7F) << 7 |
      (head[9] & 0x7F);
  return 10 + size;
}

/// ID3v2.3 文本帧：UTF-16LE + BOM（中文安全；v2.3 不支持 UTF-8）。
Uint8List _id3TextFrame(String id, String text) {
  final payload = BytesBuilder()..addByte(0x01);
  payload.add(_utf16WithBom(text));
  return _id3Frame(id, payload.takeBytes());
}

/// USLT（非同步歌词）：编码 + 语言 + 内容描述 + 歌词文本。
Uint8List _id3UsltFrame(String lyrics) {
  final payload = BytesBuilder()
    ..addByte(0x01)
    ..add(const [0x58, 0x58, 0x58]) // 'XXX'：语言未指定
    ..add(_utf16WithBom('')); // 内容描述（空）
  payload.add(_utf16WithBom(lyrics));
  return _id3Frame('USLT', payload.takeBytes());
}

/// APIC（封面）：编码 + MIME + 类型 + 描述 + 图片字节。
Uint8List _id3ApicFrame(Uint8List image, String mimeType) {
  final payload = BytesBuilder()
    ..addByte(0x00) // ISO-8859-1（MIME / 描述都是 ASCII）
    ..add(utf8.encode(mimeType))
    ..addByte(0x00)
    ..addByte(0x03) // 类型：front cover
    ..addByte(0x00) // 描述（空）
    ..add(image);
  return _id3Frame('APIC', payload.takeBytes());
}

/// 帧头（v2.3：4 字节 id + 4 字节 big-endian 长度 + 2 字节 flags）+ 载荷。
Uint8List _id3Frame(String id, Uint8List payload) {
  final header = BytesBuilder()
    ..add(utf8.encode(id))
    ..add(_uint32be(payload.length))
    ..add(const [0x00, 0x00]);
  return (BytesBuilder()
        ..add(header.takeBytes())
        ..add(payload))
      .takeBytes();
}

/// UTF-16LE 文本 + 前置 BOM + 结尾 NUL（ID3 文本帧约定）。
Uint8List _utf16WithBom(String text) {
  final out = BytesBuilder()..add(const [0xFF, 0xFE]);
  for (final unit in text.codeUnits) {
    out.addByte(unit & 0xFF);
    out.addByte((unit >> 8) & 0xFF);
  }
  out.add(const [0x00, 0x00]);
  return out.takeBytes();
}

Uint8List _uint32be(int value) => Uint8List.fromList([
  (value >> 24) & 0xFF,
  (value >> 16) & 0xFF,
  (value >> 8) & 0xFF,
  value & 0xFF,
]);

/// ID3 标签长度：4 字节 syncsafe（每字节 7 位）。
Uint8List _syncSafe(int value) => Uint8List.fromList([
  (value >> 21) & 0x7F,
  (value >> 14) & 0x7F,
  (value >> 7) & 0x7F,
  value & 0x7F,
]);

/// 重写 FLAC 元数据块：替换 VORBIS_COMMENT（4）与 PICTURE（6），其余原样保留。
///
/// 只读取元数据块（4 字节头 + 非注释/图片块内容），音频帧由调用方从
/// [audioStart] 流式拷贝；STREAMINFO 必须在最前。
Future<_PreparedTags?> _prepareFlacTags(
  DownloadStorage storage,
  String filePath, {
  required String title,
  required String artist,
  required String album,
  required String? lyrics,
  required Uint8List? coverBytes,
  required String coverMimeType,
}) async {
  final magic = await storage.readHead(filePath, 4);
  if (magic == null ||
      magic.length < 4 ||
      magic[0] != 0x66 ||
      magic[1] != 0x4C ||
      magic[2] != 0x61 ||
      magic[3] != 0x43) {
    return null; // 'fLaC'
  }
  final blocks = <_FlacBlock>[];
  var offset = 4;
  var last = false;
  while (!last) {
    final header = await storage.readRange(filePath, offset, 4);
    if (header == null || header.length < 4) return null;
    last = header[0] & 0x80 != 0;
    final type = header[0] & 0x7F;
    final length = (header[1] << 16) | (header[2] << 8) | header[3];
    final start = offset + 4;
    if (type != 4 && type != 6) {
      final data = await storage.readRange(filePath, start, length);
      if (data == null || data.length < length) return null;
      blocks.add(_FlacBlock(type, data));
    }
    offset = start + length;
  }

  final newBlocks = <_FlacBlock>[];
  // STREAMINFO 必须是第一个块：把它顶到最前（原顺序里它本来就是第一个）。
  final streamInfoIndex = blocks.indexWhere((block) => block.type == 0);
  if (streamInfoIndex > 0) {
    final info = blocks.removeAt(streamInfoIndex);
    blocks.insert(0, info);
  }
  newBlocks.addAll(blocks);
  final comments = _vorbisComments(
    title: title,
    artist: artist,
    album: album,
    lyrics: lyrics,
  );
  if (comments.isNotEmpty) newBlocks.add(_FlacBlock(4, comments));
  if (coverBytes != null && coverBytes.isNotEmpty) {
    newBlocks.add(_FlacBlock(6, _flacPicture(coverBytes, coverMimeType)));
  }
  if (newBlocks.isEmpty) return null;

  final out = BytesBuilder()..add(const [0x66, 0x4C, 0x61, 0x43]); // 'fLaC'
  for (var i = 0; i < newBlocks.length; i++) {
    final block = newBlocks[i];
    final isLast = i == newBlocks.length - 1;
    final length = block.data.length;
    out.addByte((isLast ? 0x80 : 0x00) | block.type);
    out.add([(length >> 16) & 0xFF, (length >> 8) & 0xFF, length & 0xFF]);
    out.add(block.data);
  }
  return (prefix: out.takeBytes(), audioStart: offset);
}

/// Vorbis Comment 块：vendor + 键值对（UTF-8，`KEY=value`）。
Uint8List _vorbisComments({
  required String title,
  required String artist,
  required String album,
  required String? lyrics,
}) {
  final comments = <String>[
    if (title.isNotEmpty) 'TITLE=$title',
    if (artist.isNotEmpty) 'ARTIST=$artist',
    if (album.isNotEmpty) 'ALBUM=$album',
    if (lyrics != null && lyrics.isNotEmpty) 'LYRICS=$lyrics',
  ];
  if (comments.isEmpty) return Uint8List(0);
  const vendor = 'Molia';
  final out = BytesBuilder()
    ..add(_uint32le(vendor.length))
    ..add(utf8.encode(vendor))
    ..add(_uint32le(comments.length));
  for (final comment in comments) {
    final bytes = utf8.encode(comment);
    out
      ..add(_uint32le(bytes.length))
      ..add(bytes);
  }
  return out.takeBytes();
}

/// FLAC PICTURE 块：类型 3（front cover）+ MIME + 尺寸 0（未知）+ 图片字节。
Uint8List _flacPicture(Uint8List image, String mimeType) {
  final mime = utf8.encode(mimeType);
  final out = BytesBuilder()
    ..add(_uint32be(3))
    ..add(_uint32be(mime.length))
    ..add(mime)
    ..add(_uint32be(0)) // 描述长度
    ..add(_uint32be(0)) // 宽（未知）
    ..add(_uint32be(0)) // 高（未知）
    ..add(_uint32be(0)) // 色深（未知）
    ..add(_uint32be(0)) // 颜色数（未知）
    ..add(_uint32be(image.length))
    ..add(image);
  return out.takeBytes();
}

Uint8List _uint32le(int value) => Uint8List.fromList([
  value & 0xFF,
  (value >> 8) & 0xFF,
  (value >> 16) & 0xFF,
  (value >> 24) & 0xFF,
]);

class _FlacBlock {
  const _FlacBlock(this.type, this.data);

  final int type;
  final Uint8List data;
}

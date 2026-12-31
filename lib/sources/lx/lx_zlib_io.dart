import 'dart:io';
import 'dart:typed_data';

/// 解压输出硬上限（32 MiB）。
///
/// JS 堆上限 64 MiB，但 zlib 解压发生在原生 Dart 堆：压缩炸弹可以在几十 KB
/// 输入里膨胀到 GB 级。按经典 zlib 最大压缩比约 1032:1，分段送入并把输出
/// 计入上限，超限立即抛错，避免先把整段解压结果分配出来。
const int maxZlibInflateBytes = 32 * 1024 * 1024;

/// zlib 实现（同步），对应 Node.js 的 zlib.inflate / zlib.deflate。
List<int> zlibInflate(List<int> data) {
  final out = _CappedBytesSink(maxZlibInflateBytes);
  final input = zlib.decoder.startChunkedConversion(out);
  const chunkSize = 4096;
  for (var offset = 0; offset < data.length; offset += chunkSize) {
    final end = offset + chunkSize < data.length
        ? offset + chunkSize
        : data.length;
    final chunk = data is Uint8List
        ? Uint8List.sublistView(data, offset, end)
        : data.sublist(offset, end);
    input.add(chunk);
  }
  input.close();
  return out.takeBytes();
}

List<int> zlibDeflate(List<int> data) => zlib.encode(data);

class _CappedBytesSink implements Sink<List<int>> {
  _CappedBytesSink(this.maxBytes);

  final int maxBytes;
  final BytesBuilder _builder = BytesBuilder(copy: false);
  int _length = 0;

  @override
  void add(List<int> chunk) {
    final next = _length + chunk.length;
    if (next > maxBytes) {
      throw StateError('zlib inflate output exceeds $maxBytes bytes');
    }
    _length = next;
    _builder.add(chunk);
  }

  @override
  void close() {}

  List<int> takeBytes() => _builder.takeBytes();
}

import 'package:flutter_test/flutter_test.dart';
import 'package:molia/data/sync/sql_chunks.dart';

void main() {
  test('chunkedSync 默认分块保持顺序且不修改输入', () {
    final input = List<int>.generate(801, (index) => index);
    final chunks = chunkedSync(input).toList();
    expect(chunks, hasLength(3));
    expect(chunks.map((chunk) => chunk.length), [400, 400, 1]);
    expect(chunks.expand((chunk) => chunk).toList(), input);
    expect(input, hasLength(801));
  });

  test('chunkedSync 边界：空列表、整块、余数与非 List 可迭代', () {
    expect(chunkedSync(const <int>[]).toList(), isEmpty);
    expect(chunkedSync([1, 2, 3], size: 3).toList(), [
      [1, 2, 3],
    ]);
    expect(chunkedSync([1, 2, 3, 4], size: 3).toList(), [
      [1, 2, 3],
      [4],
    ]);
    expect(
      chunkedSync({1, 2, 3, 4}.map((value) => value * 2), size: 3).toList(),
      [
        [2, 4, 6],
        [8],
      ],
    );
  });

  test('chunkedSync 非法 size 抛 ArgumentError', () {
    for (final size in [0, -1]) {
      expect(
        () => chunkedSync([1], size: size).toList(),
        throwsA(isA<ArgumentError>()),
      );
    }
  });

  test('sqlTuplePlaceholders 生成占位符并拒绝非正参数', () {
    expect(sqlTuplePlaceholders(1, 1), '(?)');
    expect(sqlTuplePlaceholders(2, 2), '(?, ?), (?, ?)');
    expect(sqlTuplePlaceholders(3, 3), '(?, ?, ?), (?, ?, ?), (?, ?, ?)');
    for (final (rows, columns) in [(0, 2), (-1, 2), (2, 0), (2, -1)]) {
      expect(
        () => sqlTuplePlaceholders(rows, columns),
        throwsA(isA<ArgumentError>()),
      );
    }
  });
}

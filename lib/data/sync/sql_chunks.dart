/// 批量同步 SQL 的分块常量与辅助函数。
///
/// 按变量预算与单批语句数切块：避免旧版 SQLite 单语句 999 变量上限
/// （`too many SQL variables`）并控制单个 batch 的语句规模。切块只限制
/// 单条 SQL / 单批的规模；预读后的内存状态仍为 O(入站记录数)。
library;

/// 默认每块行数（两列键 = 800 个变量，留出余量）。
const int syncSqlChunkSize = 400;

/// 单列键查询的每块行数（单列 800 个变量）。
const int syncSqlSingleColumnChunkSize = 800;

/// 三列键查询的每块行数（三列 750 个变量）。
const int syncSqlTripleColumnChunkSize = 250;

/// 按固定 [size] 切分可迭代对象，保持原顺序。
Iterable<List<T>> chunkedSync<T>(
  Iterable<T> items, {
  int size = syncSqlChunkSize,
}) sync* {
  if (size <= 0) throw ArgumentError.value(size, 'size', 'must be positive');
  final list = items is List<T> ? items : items.toList();
  for (var start = 0; start < list.length; start += size) {
    final end = start + size < list.length ? start + size : list.length;
    yield list.sublist(start, end);
  }
}

/// 生成 `IN (VALUES (?, ?), …)` 所需的每行占位符串。
String sqlTuplePlaceholders(int rows, int columns) {
  if (rows <= 0 || columns <= 0) {
    throw ArgumentError('rows / columns must be positive');
  }
  final tuple = '(${List.filled(columns, '?').join(', ')})';
  return List.filled(rows, tuple).join(', ');
}

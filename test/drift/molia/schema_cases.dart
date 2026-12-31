// ignore_for_file: unused_import
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:drift_dev/api/migrations_native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molia/data/molia_database.dart';

import 'generated/schema.dart';

/// 当前 fresh 基线校验：`createAll()` 建出的 schema 与 v1 快照逐实体一致。
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  test('fresh 基线建表与当前 v1 schema 快照一致', () async {
    final verifier = SchemaVerifier(GeneratedHelper());
    final db = MoliaDatabase(NativeDatabase.memory());
    await verifier.migrateAndValidate(db, 1);
    await db.close();
  });
}

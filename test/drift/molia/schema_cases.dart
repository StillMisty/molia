// ignore_for_file: unused_import
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:drift_dev/api/migrations_native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molia/data/molia_database.dart';

import 'generated/schema.dart';

/// 当前 fresh 基线校验：`createAll()` 建出的 schema 与 v6 快照逐实体一致。
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  test('fresh 基线建表与当前 v6 schema 快照一致', () async {
    final verifier = SchemaVerifier(GeneratedHelper());
    final db = MoliaDatabase(NativeDatabase.memory());
    await verifier.migrateAndValidate(db, 6);
    await db.close();
  });

  test('当前版本旧库直接打开并保留数据', () async {
    final dir = await Directory.systemTemp.createTemp('molia_db_keep_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final file = File('${dir.path}/molia_database_v2.sqlite');

    final first = MoliaDatabase(NativeDatabase(file));
    await _insertSampleRows(first);
    await first.close();

    final reopened = MoliaDatabase(NativeDatabase(file));
    addTearDown(reopened.close);
    expect(await _count(reopened, 'playlists'), 1, reason: 'v6 同版本不重建');
    expect(await _count(reopened, 'playlist_tracks'), 1);
    expect(await _count(reopened, 'play_history'), 1);
    await reopened.close();
  });

  test('版本不匹配的旧库按当前基线重建，不再抛缺少升级策略', () async {
    final dir = await Directory.systemTemp.createTemp('molia_db_reset_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final file = File('${dir.path}/molia_database_v2.sqlite');

    final oldDb = MoliaDatabase(NativeDatabase(file));
    await _insertSampleRows(oldDb);
    await oldDb.customStatement('PRAGMA user_version = 5');
    await oldDb.close();

    final db = MoliaDatabase(NativeDatabase(file));
    addTearDown(db.close);
    expect(await _count(db, 'playlists'), 0, reason: '旧表按硬断代重建');
    expect(await _count(db, 'playlist_tracks'), 0);
    expect(await _count(db, 'play_history'), 0);
    expect(
      (await db.customSelect('PRAGMA user_version').getSingle()).read<int>(
        'user_version',
      ),
      6,
    );
    // 重建后的表可以正常写入。
    await db.customStatement(
      "INSERT INTO playlists (name, createdAt) VALUES ('新列表', 2)",
    );
    expect(await _count(db, 'playlists'), 1);
    await db.close();
  });
}

Future<void> _insertSampleRows(MoliaDatabase db) async {
  await db.customStatement(
    "INSERT INTO playlists (name, createdAt) VALUES ('旧列表', 1)",
  );
  await db.customStatement(
    "INSERT INTO playlist_tracks "
    "(playlistId, sourceKey, songId, title, addedAt) "
    "VALUES (1, 'wy', '1', '旧曲目', 1)",
  );
  await db.customStatement(
    "INSERT INTO play_history (sourceKey, songId, title, playedAt) "
    "VALUES ('wy', '1', '旧历史', 1)",
  );
}

Future<int> _count(MoliaDatabase db, String table) async {
  final row = await db
      .customSelect('SELECT COUNT(*) AS c FROM $table')
      .getSingle();
  return row.read<int>('c');
}

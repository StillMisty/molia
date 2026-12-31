import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:molia/data/library_read_model.dart';
import 'package:molia/data/library_repository.dart';
import 'package:molia/data/lxmc_decoder.dart';
import 'package:molia/data/lxmc_decoder_io.dart'
    show lxmcDecodeIsolateThreshold, shouldDecodeLxmcBytesOffThread;
import 'package:molia/data/molia_database.dart';
import 'package:molia/domain/models/device_sync.dart';
import 'package:molia/domain/models/library.dart';
import 'package:molia/domain/models/library_browse.dart';

import 'support/sync_test_support.dart';

import 'support/memory_database.dart';

/// 资料库仓库测试：drift in-memory 库（schema 与生产一致）。
void main() {
  late MoliaDatabase db;
  late LibraryRepository repository;
  late QueryCounter counter;

  Uint8List lxmcBytes(Map<String, dynamic> payload) =>
      Uint8List.fromList(gzip.encode(utf8.encode(jsonEncode(payload))));

  Map<String, dynamic> lxmcPayload(
    List<Map<String, dynamic>> list, {
    String name = 'list__name_test',
  }) => {
    'type': 'playListPart_v2',
    'data': {'id': 'x', 'name': name, 'list': list},
  };

  Map<String, dynamic> track(int id, {String source = 'wy'}) => {
    'id': '${source}_$id',
    'name': 'Song $id',
    'singer': 'Artist $id',
    'source': source,
    'interval': '03:00',
    'meta': {
      'songId': id,
      'albumName': 'Album $id',
      'picUrl': 'https://img.example/$id.jpg',
      'qualitys': [
        {'type': '128k', 'size': '1 MiB'},
      ],
      '_qualitys': {
        '320k': {'size': '2 MiB'},
      },
    },
  };

  /// 超过 isolate 阈值的错误输入：确保仓库导入走异步解码路径。
  Uint8List largeInvalidJson() {
    final random = Random(7);
    final noise = List<int>.generate(
      lxmcDecodeIsolateThreshold + 1024,
      (_) => random.nextInt(256),
    );
    return Uint8List.fromList(gzip.encode(noise));
  }

  Uint8List largeWrongRoot() => lxmcBytes({
    'type': 'playList_v2',
    'data': {
      'id': 'x',
      'name': 'x',
      'list': [for (var i = 0; i < 4000; i++) track(i)],
    },
  });

  setUp(() async {
    counter = QueryCounter();
    db = openMemoryDatabase(interceptor: counter);
    repository = LibraryRepository(
      databaseProvider: () => db,
      stamps: testStampIssuer(),
    );
  });

  tearDown(() async {
    await repository.dispose();
    await db.close();
  });

  PlayHistoryEntry history(String songId, {int? playedAt}) => PlayHistoryEntry(
    sourceKey: 'wy',
    songId: songId,
    title: 'Song $songId',
    artist: 'Artist',
    album: 'Album',
    coverUrl: 'https://img.example/$songId.jpg',
    durationMs: 180000,
    raw: {
      'songId': songId,
      'qualitys': [
        {'type': '320k'},
      ],
    },
    playedAt: playedAt ?? DateTime.now().millisecondsSinceEpoch,
  );

  group('play_history', () {
    test('写入 + playedAt 倒序查询 + raw 往返保真', () async {
      await repository.addHistoryEntry(history('1', playedAt: 100));
      await repository.addHistoryEntry(history('2', playedAt: 200));

      final list = await repository.listHistory();
      expect(list.map((e) => e.songId).toList(), ['2', '1']);
      expect(list.first.raw['songId'], '2');
      expect(list.first.raw['qualitys'], isA<List>());
      expect(list.first.durationMs, 180000);
    });

    test('唯一键去重：重复播放只更新时间', () async {
      await repository.addHistoryEntry(history('1', playedAt: 100));
      await repository.addHistoryEntry(history('1', playedAt: 300));

      final list = await repository.listHistory();
      expect(list, hasLength(1));
      expect(list.single.playedAt, 300);
    });

    test('上限 500：超出删最旧', () async {
      for (var i = 0; i < 505; i++) {
        await repository.addHistoryEntry(history('$i', playedAt: i));
      }
      final list = await repository.listHistory();
      expect(list, hasLength(LibraryRepository.historyLimit));
      expect(list.first.songId, '504');
      // 最旧的 5 条（0..4）被裁剪
      expect(list.map((e) => e.songId).contains('4'), isFalse);
      expect(list.map((e) => e.songId).contains('5'), isTrue);
    });

    test('删除单条 / 清空', () async {
      await repository.addHistoryEntry(history('1'));
      await repository.addHistoryEntry(history('2'));

      await repository.deleteHistoryEntry('wy', '1');
      expect((await repository.listHistory()).map((e) => e.songId), ['2']);

      await repository.clearHistory();
      expect(await repository.listHistory(), isEmpty);
    });

    test('批量删除：返回实际删除数（不存在的键忽略）', () async {
      await repository.addHistoryEntry(history('1', playedAt: 1));
      await repository.addHistoryEntry(history('2', playedAt: 2));
      await repository.addHistoryEntry(history('3', playedAt: 3));

      final removed = await repository.deleteHistoryEntries([
        (sourceKey: 'wy', songId: '1'),
        (sourceKey: 'wy', songId: '3'),
        (sourceKey: 'wy', songId: '404'),
      ]);
      expect(removed, 2);
      expect((await repository.listHistory()).map((e) => e.songId), ['2']);
    });

    test('批量写入：upsert 置顶 + 单次广播', () async {
      final events = <LibraryChange>[];
      final subscription = repository.changes.listen(events.add);
      addTearDown(subscription.cancel);

      await repository.addHistoryEntries([
        history('1', playedAt: 100),
        history('2', playedAt: 200),
      ]);
      expect((await repository.listHistory()).map((e) => e.songId), ['2', '1']);

      await repository.addHistoryEntries([history('1', playedAt: 300)]);
      expect((await repository.listHistory()).map((e) => e.songId), ['1', '2']);

      await Future<void>.delayed(Duration.zero);
      expect(events, hasLength(2)); // 每次批量写入只广播一次
    });

    test('批量加入历史：写路径盖批内时间戳，listHistory 按批次倒序', () async {
      final fixed = LibraryRepository(
        databaseProvider: () => db,
        clock: () => 1000,
        stamps: testStampIssuer(),
      );
      addTearDown(fixed.dispose);
      PlaylistTrack track(String songId) => PlaylistTrack(
        playlistId: 0,
        sourceKey: 'wy',
        songId: songId,
        title: 'Song $songId',
        addedAt: 1,
      );

      expect(
        await fixed.addHistoryTracks([track('1'), track('2'), track('3')]),
        3,
      );
      final list = await fixed.listHistory();
      // 后写入的 playedAt 更大 + rowid 更大：整批在历史顶部倒序。
      expect(list.map((entry) => entry.songId), ['3', '2', '1']);
      expect(list.map((entry) => entry.playedAt), [1002, 1001, 1000]);

      // 显式基准：调用方只给批内起点，偏移仍由写路径负责。
      await fixed.addHistoryTracks([track('4'), track('5')], playedAt: 2000);
      expect((await fixed.listHistory()).map((entry) => entry.songId), [
        '5',
        '4',
        '3',
        '2',
        '1',
      ]);
    });

    test('DB 顺序与 LibraryHistoryOrder.resortByRecency 等价', () async {
      for (final (index, playedAt) in [
        (0, 100),
        (1, 400),
        (2, 300),
        (3, 200),
      ]) {
        await repository.addHistoryEntry(
          history('${index + 1}', playedAt: playedAt),
        );
      }
      final fresh = await repository.listHistory();
      expect(fresh.map((entry) => entry.songId), ['2', '3', '4', '1']);

      // 内存侧只保证 playedAt 倒序；不同时刻的条目顺序必须与 DB 完全一致。
      final current = fresh.reversed.toList();
      final resorted = LibraryHistoryOrder.resortByRecency(current);
      expect(
        resorted.map((entry) => entry.songId),
        fresh.map((entry) => entry.songId),
        reason: '内存排序口径必须能复现仓库 ORDER BY playedAt DESC',
      );
    });
  });

  group('playlists / playlist_tracks', () {
    test('创建 / 查询（带曲目数）/ 重命名 / 删除级联', () async {
      final id = await repository.createPlaylist('My List');
      await repository.addTrackToPlaylist(
        id,
        PlaylistTrack(
          playlistId: id,
          sourceKey: 'wy',
          songId: '1',
          title: 'A',
          addedAt: 1,
        ),
      );

      var infos = await repository.listPlaylists();
      expect(infos, hasLength(1));
      expect(infos.single.name, 'My List');
      expect(infos.single.trackCount, 1);

      await repository.renamePlaylist(id, 'Renamed');
      expect((await repository.playlistById(id))!.name, 'Renamed');

      await repository.deletePlaylist(id);
      expect(await repository.listPlaylists(), isEmpty);
      expect(await repository.listPlaylistTracks(id), isEmpty);
    });

    test('重复加入幂等（唯一约束）', () async {
      final id = await repository.createPlaylist('L');
      final track = PlaylistTrack(
        playlistId: id,
        sourceKey: 'wy',
        songId: '9',
        title: 'T',
        addedAt: 1,
      );
      expect(await repository.addTrackToPlaylist(id, track), isTrue);
      expect(await repository.addTrackToPlaylist(id, track), isFalse);
      expect(await repository.listPlaylistTracks(id), hasLength(1));
    });

    test('limit 只取既有顺序的前 N 首（下推到查询）', () async {
      final id = await repository.createPlaylist('L');
      for (var i = 1; i <= 5; i++) {
        await repository.addTrackToPlaylist(
          id,
          PlaylistTrack(
            playlistId: id,
            sourceKey: 'wy',
            songId: '$i',
            title: 'T$i',
            addedAt: 1,
          ),
        );
      }

      final all = await repository.listPlaylistTracks(id);
      final limited = await repository.listPlaylistTracks(id, limit: 2);

      expect(all, hasLength(5));
      expect(limited, hasLength(2));
      expect(
        limited.map((track) => track.songId),
        all.take(2).map((track) => track.songId),
        reason: 'limit 不改变排序，只截断尾部',
      );
      expect(await repository.listPlaylistTracks(id, limit: 99), hasLength(5));
    });

    test('列表读路径 raw 惰性解码：读取 / 序列化 / 相等性 / 只读壳兼容', () async {
      final id = await repository.createPlaylist('惰性 raw');
      await repository.addTrackToPlaylist(
        id,
        PlaylistTrack(
          playlistId: id,
          sourceKey: 'wy',
          songId: '1',
          title: 'T',
          raw: const {
            'songmid': 'abc',
            'nested': {'k': 1},
          },
          addedAt: 1,
        ),
      );

      final rows = await repository.listPlaylistTracks(id);
      final raw = rows.single.raw;
      expect(
        isLazyBrowseRawDecoded(raw),
        isFalse,
        reason: 'listPlaylistTracks 不能为整表逐行 jsonDecode',
      );
      expect(
        jsonEncode(raw),
        jsonEncode({
          'songmid': 'abc',
          'nested': {'k': 1},
        }),
        reason: '惰性 Map 要能直接序列化',
      );
      expect(isLazyBrowseRawDecoded(raw), isTrue, reason: '读取后才真正解码');
      expect(raw, {
        'songmid': 'abc',
        'nested': {'k': 1},
      });
      expect(raw['songmid'], 'abc');
      expect(raw.keys, containsAll(['songmid', 'nested']));
      expect(() => raw['x'] = 1, throwsUnsupportedError);
      expect(() => raw.remove('songmid'), throwsUnsupportedError);

      // findPlaylistTrackByKey 是同一行映射入口，保持同样口径。
      final found = await repository.findPlaylistTrackByKey('wy', '1');
      expect(found, isNotNull);
      expect(isLazyBrowseRawDecoded(found!.raw), isFalse);
      expect(found.raw['songmid'], 'abc');
    });

    test('移除曲目', () async {
      final id = await repository.createPlaylist('L');
      await repository.addTrackToPlaylist(
        id,
        PlaylistTrack(
          playlistId: id,
          sourceKey: 'wy',
          songId: '9',
          title: 'T',
          addedAt: 1,
        ),
      );
      expect(await repository.removeTrackFromPlaylist(id, 'wy', '9'), 1);
      expect(await repository.listPlaylistTracks(id), isEmpty);
    });

    test('批量加入（跳过重复）/ 重排 / 批量移除', () async {
      final source = await repository.createPlaylist('Source');
      final target = await repository.createPlaylist('Target');
      PlaylistTrack track(String songId) => PlaylistTrack(
        playlistId: source,
        sourceKey: 'wy',
        songId: songId,
        title: 'T$songId',
        raw: {'songId': songId},
        addedAt: 1,
      );

      for (final songId in ['1', '2', '3']) {
        await repository.addTrackToPlaylist(source, track(songId));
      }
      // 目标列表已有 '2'：批量复制只新增 '1'、'3'。
      await repository.addTrackToPlaylist(target, track('2'));
      final added = await repository.addTracksToPlaylist(target, [
        track('1'),
        track('2'),
        track('3'),
      ]);
      expect(added, 2);
      expect(
        (await repository.listPlaylistTracks(target)).map((e) => e.songId),
        ['2', '1', '3'],
      );
      // 复制曲目归属目标列表，且 raw 原样保留。
      final copied = (await repository.listPlaylistTracks(target)).last;
      expect(copied.playlistId, target);
      expect(copied.raw['songId'], '3');

      await repository.reorderPlaylistTracks(target, [
        (sourceKey: 'wy', songId: '3'),
        (sourceKey: 'wy', songId: '2'),
        (sourceKey: 'wy', songId: '1'),
      ]);
      expect(
        (await repository.listPlaylistTracks(target)).map((e) => e.songId),
        ['3', '2', '1'],
      );

      final removed = await repository.removeTracksFromPlaylist(target, [
        (sourceKey: 'wy', songId: '2'),
        (sourceKey: 'wy', songId: '404'),
      ]);
      expect(removed, 1);
      expect(
        (await repository.listPlaylistTracks(target)).map((e) => e.songId),
        ['3', '1'],
      );
    });

    test('导入同名列表：创建 / 复用幂等 / 空导入不落库', () async {
      PlaylistTrack imported(String songId) => PlaylistTrack(
        playlistId: 0,
        sourceKey: 'wy',
        songId: songId,
        title: 'T$songId',
        raw: {'songId': songId},
        addedAt: 1,
      );
      final first = await repository.importTracks('外部歌单', [
        imported('1'),
        imported('2'),
      ]);
      expect(first.added, 2);
      expect(first.total, 2);
      expect(first.playlistId, greaterThan(0));
      expect(first.created, isTrue, reason: '新建列表要能告诉调用方可以预置缓存');
      // rows 是写路径实际落库行：位置字段已分配，消费方不必再去重 / 重排。
      expect(first.rows.map((track) => track.songId), ['1', '2']);
      expect(
        first.rows.map((track) => track.playlistId),
        everyElement(first.playlistId),
      );
      expect(first.rows.map((track) => track.sortOrder), [0, 1]);
      expect(first.rows.map((track) => track.addedAt), everyElement(1));

      final again = await repository.importTracks('外部歌单', [
        imported('1'),
        imported('2'),
      ]);
      expect(again.playlistId, first.playlistId);
      expect(again.added, 0);
      expect(again.created, isFalse);
      expect(again.rows, isEmpty);
      expect(
        await repository.listPlaylistTracks(first.playlistId),
        hasLength(2),
      );

      final empty = await repository.importTracks('空歌单', const []);
      expect(empty.playlistId, -1);
      expect(empty.total, 0);
      expect(empty.created, isFalse);
      expect(empty.rows, isEmpty);
      expect(await repository.findPlaylistByName('空歌单'), isNull);
    });
  });

  group('换源（原位替换）', () {
    PlaylistTrack track(String songId, {String source = 'wy'}) => PlaylistTrack(
      playlistId: 0,
      sourceKey: source,
      songId: songId,
      title: 'T$songId',
      artist: 'A$songId',
      album: 'B$songId',
      raw: {'songId': songId, 'origin': source},
      addedAt: 1,
    );

    test('列表：保留位置与 sortOrder/addedAt，元数据与 raw 替换', () async {
      final id = await repository.createPlaylist('L');
      for (final songId in ['1', '2', '3']) {
        await repository.addTrackToPlaylist(id, track(songId));
      }
      final before = await repository.listPlaylistTracks(id);

      final ok = await repository.replacePlaylistTrack(
        id,
        (sourceKey: 'wy', songId: '2'),
        PlaylistTrack(
          playlistId: id,
          sourceKey: 'kg',
          songId: '900',
          title: 'T2 kg',
          artist: 'A2',
          album: 'B2',
          coverUrl: 'https://img.example/900.jpg',
          durationMs: 222000,
          raw: {'hash': 'h900'},
          addedAt: 999,
        ),
      );
      expect(ok, isTrue);

      final after = await repository.listPlaylistTracks(id);
      expect(after.map((t) => t.songId), ['1', '900', '3']);
      final swapped = after[1];
      expect(swapped.sourceKey, 'kg');
      expect(swapped.title, 'T2 kg');
      expect(swapped.artist, 'A2');
      expect(swapped.raw['hash'], 'h900');
      // 原位：位置/sortOrder/addedAt 沿用旧行（忽略 replacement 传入值）。
      expect(swapped.sortOrder, before[1].sortOrder);
      expect(swapped.addedAt, before[1].addedAt);
    });

    test('列表：目标键已存在时去重，旧行落在原位置', () async {
      final id = await repository.createPlaylist('L');
      await repository.addTrackToPlaylist(id, track('1'));
      await repository.addTrackToPlaylist(id, track('2'));
      await repository.addTrackToPlaylist(id, track('900', source: 'kg'));

      final ok = await repository.replacePlaylistTrack(id, (
        sourceKey: 'wy',
        songId: '1',
      ), track('900', source: 'kg'));
      expect(ok, isTrue);

      final after = await repository.listPlaylistTracks(id);
      expect(after.map((t) => '${t.sourceKey}:${t.songId}'), [
        'kg:900',
        'wy:2',
      ]);
    });

    test('列表：旧键不存在返回 false 且不广播', () async {
      final id = await repository.createPlaylist('L');
      final events = <LibraryChange>[];
      final subscription = repository.changes.listen(events.add);
      addTearDown(subscription.cancel);

      final ok = await repository.replacePlaylistTrack(id, (
        sourceKey: 'wy',
        songId: '404',
      ), track('900', source: 'kg'));
      expect(ok, isFalse);
      await Future<void>.delayed(Duration.zero);
      expect(events, isEmpty);
    });

    test('收藏列表换源：变更事件为 favorites', () async {
      final events = <LibraryChange>[];
      final subscription = repository.changes.listen(events.add);
      addTearDown(subscription.cancel);

      await repository.toggleFavorite(
        sourceKey: 'wy',
        songId: '1',
        title: 'T1',
      );
      // 保留行名是存储层细节，这里按字面量钉住（既有用户数据的契约）。
      final favorites = await repository.findPlaylistByName('__favorites__');

      final ok = await repository.replacePlaylistTrack(
        favorites!.id,
        (sourceKey: 'wy', songId: '1'),
        track('900', source: 'kg'),
        favoriteChange: true,
      );
      expect(ok, isTrue);
      expect(events.last, isA<LibraryFavoritesChange>());
      expect(
        (await repository.listPlaylistTracks(favorites.id))
            .map((t) => '${t.sourceKey}:${t.songId}'),
        ['kg:900'],
      );
    });

    test('历史：保留 playedAt；目标键已存在时合并去重', () async {
      await repository.addHistoryEntry(history('1', playedAt: 100));
      await repository.addHistoryEntry(history('2', playedAt: 200));

      final ok = await repository.replaceHistoryEntry(
        (sourceKey: 'wy', songId: '1'),
        PlayHistoryEntry(
          sourceKey: 'kg',
          songId: '900',
          title: 'T900',
          artist: 'A',
          raw: {'hash': 'h900'},
          playedAt: 999,
        ),
      );
      expect(ok, isTrue);

      var list = await repository.listHistory();
      expect(list.map((e) => e.songId), ['2', '900']);
      expect(list.last.sourceKey, 'kg');
      expect(list.last.raw['hash'], 'h900');
      // 换源不改「何时听的」：沿用旧行 playedAt（忽略 replacement 传入值）。
      expect(list.last.playedAt, 100);

      // 同步面与行同源：导出记录也带旧 playedAt，另一台设备不会按换源时刻重排。
      final exported = (await repository.syncExportHistory()).singleWhere(
        (entry) => entry.songId == '900',
      );
      expect(exported.toJson()['playedAt'], 100);

      // 目标键（wy:2）已存在：删重复行后原位替换，仍保旧 playedAt。
      final ok2 = await repository.replaceHistoryEntry((
        sourceKey: 'kg',
        songId: '900',
      ), history('2', playedAt: 888));
      expect(ok2, isTrue);
      list = await repository.listHistory();
      expect(list.map((e) => '${e.sourceKey}:${e.songId}'), ['wy:2']);
      expect(list.single.playedAt, 100);
    });
  });

  group('收藏（默认列表）', () {
    test('切换收藏 + favoriteKeys', () async {
      expect(await repository.favoriteKeys(), isEmpty);

      final added = await repository.toggleFavorite(
        sourceKey: 'wy',
        songId: '1',
        title: 'A',
        artist: 'B',
        album: 'C',
        coverUrl: 'https://img.example/1.jpg',
        durationMs: 1000,
        raw: {'songId': 1},
      );
      expect(added, isTrue);
      expect(await repository.favoriteKeys(), {'wy:1'});

      final favorites = await repository.listPlaylists();
      expect(favorites.single.name, '__favorites__');
      expect(favorites.single.trackCount, 1);

      final removed = await repository.toggleFavorite(
        sourceKey: 'wy',
        songId: '1',
        title: 'A',
      );
      expect(removed, isFalse);
      expect(await repository.favoriteKeys(), isEmpty);
    });
  });

  group('.lxmc 导入', () {
    test('真实夹具导入 1018 首 + 重复导入幂等', () async {
      final bytes = Uint8List.fromList(
        File('test/fixtures/lx_list_love.lxmc').readAsBytesSync(),
      );
      // 夹具压缩后 >64KB：走异步解码，与同步结果对齐后再落库。
      expect(bytes.length, greaterThan(lxmcDecodeIsolateThreshold));
      expect(shouldDecodeLxmcBytesOffThread(bytes), isTrue);
      final decoded = decodeLxmcBytes(bytes, fileName: 'lx_list_love.lxmc');

      final result = await repository.importLxmcBytes(
        bytes,
        fileName: 'lx_list_love.lxmc',
      );
      expect(result.playlistName, decoded.name);
      expect(result.total, decoded.tracks.length);
      expect(result.skipped, decoded.skipped);
      expect(result.playlistName, 'love');
      expect(result.total, 1018);
      expect(result.imported, 1018);
      expect(result.reusedPlaylist, isFalse);

      final tracks = await repository.listPlaylistTracks(result.playlistId);
      expect(tracks, hasLength(1018));
      expect(tracks.first.sourceKey, 'wy');
      expect(tracks.first.songId, '1888818113');
      expect(tracks.first.raw['qualitys'], isA<List>());

      // 重复导入：同名列表复用，唯一约束保证 0 新增
      final again = await repository.importLxmcBytes(
        bytes,
        fileName: 'lx_list_love.lxmc',
      );
      expect(again.playlistId, result.playlistId);
      expect(again.reusedPlaylist, isTrue);
      expect(again.imported, 0);
      expect(
        await repository.listPlaylistTracks(result.playlistId),
        hasLength(1018),
      );
      expect(await repository.listPlaylists(), hasLength(1));
    });

    test('合成夹具：跳过非法条目并保持顺序', () async {
      final result = await repository.importLxmcBytes(
        lxmcBytes(
          lxmcPayload([
            track(1),
            {
              'id': 'wy_2',
              'name': 'No source',
              'meta': {'songId': 2},
            },
            track(3),
          ]),
        ),
      );
      expect(result.total, 2);
      expect(result.imported, 2);
      expect(result.skipped, 1);
      final tracks = await repository.listPlaylistTracks(result.playlistId);
      expect(tracks.map((t) => t.songId), ['1', '3']);
    });

    test('无可导入曲目 → LxmcDecodeException(no_tracks)', () async {
      expect(
        () => repository.importLxmcBytes(lxmcBytes(lxmcPayload(const []))),
        throwsA(
          isA<LxmcDecodeException>().having(
            (e) => e.reason,
            'reason',
            'no_tracks',
          ),
        ),
      );
    });

    test('大文件错误原因经仓库导入保持', () async {
      final cases = <(Uint8List, String)>[
        (Uint8List(lxmcDecodeIsolateThreshold), 'not_gzip'),
        (largeInvalidJson(), 'invalid_json'),
        (largeWrongRoot(), 'not_play_list'),
      ];
      for (final (bytes, reason) in cases) {
        expect(shouldDecodeLxmcBytesOffThread(bytes), isTrue);
        await expectLater(
          repository.importLxmcBytes(bytes),
          throwsA(
            isA<LxmcDecodeException>().having(
              (e) => e.reason,
              'reason',
              reason,
            ),
          ),
        );
      }
    });
  });

  test('changes 流在写操作后广播', () async {
    final events = <LibraryChange>[];
    final subscription = repository.changes.listen(events.add);
    addTearDown(subscription.cancel);

    await repository.addHistoryEntry(history('1'));
    await repository.createPlaylist('L');

    // 广播是同步投递，等待微任务队列清空
    await Future<void>.delayed(Duration.zero);
    expect(events, hasLength(2));
  });

  test('同步指纹：写入推进指纹，syncId 补齐后指纹变化', () async {
    final categories = [
      SyncCategory.playlists,
      SyncCategory.playlistTracks,
      SyncCategory.history,
    ];
    final empty = await repository.syncFingerprints(categories);
    expect(empty.keys, containsAll(categories));

    await repository.createPlaylist('L');
    final afterCreate = await repository.syncFingerprints(categories);
    expect(
      afterCreate[SyncCategory.playlists],
      isNot(empty[SyncCategory.playlists]),
    );

    await repository.addHistoryEntry(history('1'));
    final afterHistory = await repository.syncFingerprints(categories);
    expect(
      afterHistory[SyncCategory.history],
      isNot(afterCreate[SyncCategory.history]),
    );

    // 缺 syncId 的行计入指纹：导出补齐后指纹随之变化（不会被缓存跳过）。
    await db
        .into(db.playlists)
        .insert(PlaylistsCompanion.insert(name: '无 syncId', createdAt: 1));
    final withNull = await repository.syncFingerprints(categories);
    expect(
      withNull[SyncCategory.playlists],
      isNot(afterHistory[SyncCategory.playlists]),
    );
    await repository.syncExportPlaylists();
    final backfilled = await repository.syncFingerprints(categories);
    expect(
      backfilled[SyncCategory.playlists],
      isNot(withNull[SyncCategory.playlists]),
    );
  });

  test('同步指纹：同一物理值内 counter 变化也算变化', () async {
    // 固定时钟：两次写入共享物理分量，只有 versionCounter 推进。
    final fixed = LibraryRepository(
      databaseProvider: () => db,
      clock: () => 1000,
      stamps: testStampIssuer(clock: () => 1000, deviceId: 'devA'),
    );
    addTearDown(fixed.dispose);
    final playlistId = await fixed.createPlaylist('L');
    final first = (await fixed.syncFingerprints([
      SyncCategory.playlists,
    ]))[SyncCategory.playlists];
    await fixed.renamePlaylist(playlistId, 'L2');
    final second = (await fixed.syncFingerprints([
      SyncCategory.playlists,
    ]))[SyncCategory.playlists];
    expect(second, isNot(first));
  });

  test('loadBrowseTracks：一次读取收藏 + 所有列表曲目，顺序稳定', () async {
    final favoritesId = await repository.createPlaylist('__favorites__');
    final first = await repository.createPlaylist('列表一');
    final second = await repository.createPlaylist('列表二');
    PlaylistTrack row(int playlistId, String id, {int sortOrder = 0}) =>
        PlaylistTrack(
          playlistId: playlistId,
          sourceKey: 'wy',
          songId: id,
          title: 'Song $id',
          artist: 'Artist',
          album: '',
          raw: {'songmid': id},
          addedAt: 1,
          sortOrder: sortOrder,
        );
    await repository.addTracksToPlaylist(favoritesId, [row(favoritesId, '1')]);
    await repository.addTracksToPlaylist(first, [
      row(first, '2', sortOrder: 1),
      row(first, '3', sortOrder: 0),
    ]);
    await repository.addTracksToPlaylist(second, [row(second, '4')]);

    final data = await repository.loadBrowseTracks();
    expect(data.favorites.map((track) => track.songId), ['1']);
    expect(data.favorites.single.rawJson, '{"songmid":"1"}', reason: 'DB 原串透传');
    expect(data.favorites.single.toPlaylistTrack(addedAt: 1).raw, {
      'songmid': '1',
    });
    expect(data.playlists.map((playlist) => playlist.id), [first, second]);
    expect(data.playlists.first.tracks.map((track) => track.songId), [
      '2',
      '3',
    ], reason: '列表内顺序稳定（追加顺序）');
  });

  test('列表详情：描述 / 分组 / 封面键持久化，清空取新版本', () async {
    final id = await repository.createPlaylist('通勤');
    await repository.updatePlaylistDetails(
      id,
      name: '通勤',
      description: '  早上的歌  ',
      folder: '  Work  ',
    );
    var info = await repository.playlistById(id);
    expect(info!.description, '早上的歌');
    expect(info.folder, 'Work');

    final before = await repository.syncExportPlaylists();
    final beforeRow = before.firstWhere((row) => row.syncId == info!.syncId);
    await repository.setPlaylistCoverKey(id, 'playlist:${info.syncId}');
    info = await repository.playlistById(id);
    expect(info!.coverKey, 'playlist:${info.syncId}');
    final after = await repository.syncExportPlaylists();
    final afterRow = after.firstWhere((row) => row.syncId == info!.syncId);
    expect(
      afterRow.version.isNewerThan(beforeRow.version),
      isTrue,
      reason: '封面指针写回取新版本',
    );

    await repository.updatePlaylistDetails(
      id,
      name: '通勤',
      description: '',
      folder: '',
    );
    await repository.setPlaylistCoverKey(id, null);
    info = await repository.playlistById(id);
    expect(info!.description, '');
    expect(info.folder, '');
    expect(info.coverKey, isNull);
    final listed = await repository.listPlaylists();
    expect(listed.single.description, '');
  });

  test('分组重命名扇出：匹配行各自取新版本，非匹配不动', () async {
    final a = await repository.createPlaylist('A');
    final b = await repository.createPlaylist('B');
    final c = await repository.createPlaylist('C');
    for (final id in [a, b]) {
      await repository.updatePlaylistDetails(
        id,
        name: id == a ? 'A' : 'B',
        description: '',
        folder: 'Work',
      );
    }
    await repository.updatePlaylistDetails(
      c,
      name: 'C',
      description: '',
      folder: 'Other',
    );
    final before = {
      for (final row in await repository.syncExportPlaylists())
        row.syncId: row.version,
    };
    final affected = await repository.renamePlaylistFolder('Work', 'Gym');
    expect(affected, 2);
    final rows = await repository.listPlaylists();
    expect(
      {for (final row in rows) row.name: row.folder},
      {'A': 'Gym', 'B': 'Gym', 'C': 'Other'},
    );
    final after = {
      for (final row in await repository.syncExportPlaylists())
        row.syncId: row.version,
    };
    final infoA = rows.firstWhere((row) => row.name == 'A');
    final infoC = rows.firstWhere((row) => row.name == 'C');
    expect(after[infoA.syncId!]!.isNewerThan(before[infoA.syncId!]!), isTrue);
    expect(after[infoC.syncId!], before[infoC.syncId!]);

    expect(await repository.renamePlaylistFolder('missing', 'x'), 0);
    expect(await repository.deletePlaylistFolder('Gym'), 2);
    expect((await repository.listPlaylists()).length, 3);
    expect(
      (await repository.listPlaylists())
          .where((row) => row.name == 'A' || row.name == 'B')
          .every((row) => row.folder.isEmpty),
      isTrue,
    );
  });

  test('列表封面键：缺 syncId 时先补齐；收藏行也可读写描述与封面', () async {
    final id = await repository.createPlaylist('无同步');
    // 首次封面写回会确保 syncId 存在（新建行本来已有；这里验证返回口径）。
    await repository.setPlaylistCoverKey(id, null);
    final info = await repository.playlistById(id);
    expect(info!.syncId, isNotEmpty);
    expect(info.effectiveCoverKey, 'playlist:${info.syncId}');

    final favoritesId = await repository.createPlaylist('__favorites__');
    await repository.updatePlaylistDetails(
      favoritesId,
      name: '__favorites__',
      description: '我的收藏',
      folder: 'ignored',
    );
    await repository.setPlaylistCoverKey(favoritesId, 'playlist:__favorites__');
    final favorites = await repository.playlistById(favoritesId);
    expect(favorites!.description, '我的收藏');
    expect(favorites.coverKey, 'playlist:__favorites__');
    expect(favorites.isFavorites, isTrue);
  });

  group('同步面批量应用（syncApplyLibrary / syncApplyHistory）', () {
    PlaylistSyncRecord playlistRecord(
      String syncId,
      String name, {
      int physical = 1000,
      String deviceId = 'devB',
      String description = '',
      String folder = '',
      String? coverKey,
      int createdAt = 100,
    }) => PlaylistSyncRecord(
      syncId: syncId,
      name: name,
      createdAt: createdAt,
      description: description,
      folder: folder,
      coverKey: coverKey,
      version: SyncVersion(physical: physical, deviceId: deviceId),
    );

    PlaylistTrackSyncRecord trackRecord(
      String playlistSyncId,
      String songId, {
      int physical = 1000,
      String deviceId = 'devB',
      String title = 'Song',
      String artist = 'Artist',
      String album = 'Album',
      String? coverUrl,
      int? durationMs = 180000,
      String raw = '{}',
      int addedAt = 500,
      int sortOrder = 0,
    }) => PlaylistTrackSyncRecord(
      playlistSyncId: playlistSyncId,
      sourceKey: 'wy',
      songId: songId,
      title: title,
      artist: artist,
      album: album,
      coverUrl: coverUrl,
      durationMs: durationMs,
      raw: raw,
      addedAt: addedAt,
      sortOrder: sortOrder,
      version: SyncVersion(physical: physical, deviceId: deviceId),
    );

    PlayHistorySyncRecord historyRecord(
      String songId, {
      int physical = 1000,
      String deviceId = 'devB',
      String title = 'Song',
      String raw = '{}',
      int playedAt = 1000,
    }) => PlayHistorySyncRecord(
      sourceKey: 'wy',
      songId: songId,
      title: title,
      artist: 'Artist',
      album: 'Album',
      coverUrl: null,
      durationMs: 180000,
      raw: raw,
      playedAt: playedAt,
      version: SyncVersion(physical: physical, deviceId: deviceId),
    );

    SyncTombstoneRecord tombstoneRecord(
      SyncCategory category,
      String key, {
      int physical = 2000,
      String deviceId = 'devB',
      int deletedAt = 2000,
    }) => SyncTombstoneRecord(
      category: category.name,
      key: key,
      version: SyncVersion(physical: physical, deviceId: deviceId),
      deletedAt: deletedAt,
    );

    test('syncApplyLibrary 批量落地、同版本修复、旧版本忽略与幂等', () async {
      final playlist = playlistRecord('p-sync', '歌单', createdAt: 100);
      final tracks = [
        for (var i = 0; i < 30; i++)
          trackRecord(
            'p-sync',
            's$i',
            physical: 1000 + i,
            title: 'Song $i',
            raw: '{"id":$i}',
            addedAt: 500 + i,
          ),
      ];
      expect(
        await repository.syncApplyLibrary(
          playlists: [playlist],
          tracks: tracks,
        ),
        (applied: 31, skipped: 0),
      );
      final playlistInfo = (await repository.findPlaylistByName('歌单'))!;
      expect(
        await repository.listPlaylistTracks(playlistInfo.id),
        hasLength(30),
      );

      // 幂等重放：全部跳过，不写库。
      expect(
        await repository.syncApplyLibrary(
          playlists: [playlist],
          tracks: tracks,
        ),
        (applied: 0, skipped: 31),
      );

      // 同版本内容不同：修复；更新不改 addedAt。
      final repaired = trackRecord(
        'p-sync',
        's0',
        physical: 1000,
        title: '修复标题',
        raw: '{"id":"fixed"}',
        addedAt: 999,
      );
      expect(await repository.syncApplyLibrary(tracks: [repaired]), (
        applied: 1,
        skipped: 0,
      ));
      var trackRow = (await tableRows(
        db,
        'playlist_tracks',
      )).firstWhere((row) => row['songId'] == 's0');
      expect(trackRow['title'], '修复标题');
      expect(trackRow['raw'], '{"id":"fixed"}');
      expect(trackRow['addedAt'], 500, reason: '更新不改 addedAt');

      // 旧版本曲目：忽略，不覆盖内容。
      final olderTrack = trackRecord(
        'p-sync',
        's0',
        physical: 900,
        title: '旧标题',
        raw: '{"id":"old"}',
      );
      expect(await repository.syncApplyLibrary(tracks: [olderTrack]), (
        applied: 0,
        skipped: 1,
      ));
      trackRow = (await tableRows(
        db,
        'playlist_tracks',
      )).firstWhere((row) => row['songId'] == 's0');
      expect(trackRow['title'], '修复标题');

      // 旧版本列表：忽略。
      expect(
        await repository.syncApplyLibrary(
          playlists: [playlistRecord('p-sync', '旧名', physical: 900)],
        ),
        (applied: 0, skipped: 1),
      );
      expect(await repository.findPlaylistByName('旧名'), isNull);
      // 同版本列表改名：修复。
      expect(
        await repository.syncApplyLibrary(
          playlists: [playlistRecord('p-sync', '歌单修复', physical: 1000)],
        ),
        (applied: 1, skipped: 0),
      );
      expect(await repository.findPlaylistByName('歌单修复'), isNotNull);
    });

    test('syncApplyLibrary 同批重复记录折叠；墓碑删除后同批重建', () async {
      final result = await repository.syncApplyLibrary(
        playlists: [
          playlistRecord('dup-p', '初名', physical: 100, createdAt: 111),
          playlistRecord('dup-p', '新名', physical: 200, createdAt: 999),
        ],
        tracks: [
          trackRecord(
            'dup-p',
            's1',
            physical: 100,
            title: 'T1',
            addedAt: 123,
            sortOrder: 0,
          ),
          trackRecord(
            'dup-p',
            's1',
            physical: 200,
            title: 'T2',
            addedAt: 456,
            sortOrder: 5,
          ),
        ],
      );
      expect(result, (applied: 4, skipped: 0));
      final playlist = (await repository.findPlaylistByName('新名'))!;
      expect(await repository.findPlaylistByName('初名'), isNull);
      final playlistRow = (await tableRows(db, 'playlists')).single;
      expect(playlistRow['createdAt'], 111, reason: '更新不改 createdAt');
      final tracks = await repository.listPlaylistTracks(playlist.id);
      expect(tracks, hasLength(1));
      expect(tracks.single.title, 'T2');
      expect(tracks.single.sortOrder, 5);
      expect(tracks.single.addedAt, 123, reason: '更新不改 addedAt');

      // 同批：墓碑删除旧列表（连同曲目）→ 新版本记录用同一 syncId 重建。
      final tombstone = tombstoneRecord(
        SyncCategory.playlists,
        'dup-p',
        physical: 300,
        deletedAt: 3000,
      );
      final recreated = await repository.syncApplyLibrary(
        tombstones: [tombstone],
        playlists: [playlistRecord('dup-p', '重建', physical: 400)],
        tracks: [trackRecord('dup-p', 's2', physical: 400, title: '新曲')],
      );
      expect(recreated, (applied: 3, skipped: 0));
      expect(await repository.findPlaylistByName('新名'), isNull);
      final rebuilt = (await repository.findPlaylistByName('重建'))!;
      expect(
        (await repository.listPlaylistTracks(rebuilt.id)).map((t) => t.songId),
        ['s2'],
      );
      final tombstones = await tableRows(db, 'sync_tombstones');
      expect(
        tombstones.where(
          (row) =>
              row['category'] == SyncCategory.playlists.name &&
              row['key'] == 'dup-p',
        ),
        isEmpty,
        reason: '新版本记录落地后撤下已被覆盖的墓碑',
      );
      // 重复应用同一墓碑 + 同版本记录：幂等（旧列表已不存在）。
      expect(await repository.syncApplyLibrary(tombstones: [tombstone]), (
        applied: 0,
        skipped: 1,
      ));
    });

    test('syncApplyLibrary 墓碑 LWW 与曲目删除', () async {
      await repository.syncApplyLibrary(
        playlists: [playlistRecord('p1', '列表', physical: 500)],
        tracks: [
          trackRecord('p1', 't1', physical: 500),
          trackRecord('p1', 't2', physical: 500),
        ],
      );
      final key = SyncRecordKeys.playlistTrack('p1', 'wy', 't1');

      // 入站墓碑版本旧于大纲版本的本地行：不删除曲目，但墓碑本身被采用。
      final old = await repository.syncApplyLibrary(
        tombstones: [
          tombstoneRecord(SyncCategory.playlistTracks, key, physical: 400),
        ],
      );
      expect(old, (applied: 0, skipped: 1));
      final playlist = (await repository.findPlaylistByName('列表'))!;
      expect(
        (await repository.listPlaylistTracks(playlist.id)).map((t) => t.songId),
        ['t1', 't2'],
      );

      // 更新版本墓碑：删除曲目。
      final newer = await repository.syncApplyLibrary(
        tombstones: [
          tombstoneRecord(SyncCategory.playlistTracks, key, physical: 600),
        ],
      );
      expect(newer, (applied: 1, skipped: 0));
      final tombstoneRow = (await tableRows(db, 'sync_tombstones')).firstWhere(
        (row) =>
            row['category'] == SyncCategory.playlistTracks.name &&
            row['key'] == key,
      );
      expect(tombstoneRow['versionPhysical'], 600);
      expect(
        (await repository.listPlaylistTracks(playlist.id)).map((t) => t.songId),
        ['t2'],
      );
    });

    test('syncApplyLibrary 本地墓碑拦截旧 live 记录，较新记录落地并清除墓碑', () async {
      expect(
        await repository.syncApplyLibrary(
          playlists: [
            playlistRecord('p-old', '旧列表', physical: 500),
            playlistRecord('p-track', '曲目宿主', physical: 500),
          ],
          tracks: [
            trackRecord('p-track', 't1', physical: 500),
            trackRecord('p-track', 't2', physical: 500),
          ],
        ),
        (applied: 4, skipped: 0),
      );
      final trackKey = SyncRecordKeys.playlistTrack('p-track', 'wy', 't1');
      expect(
        await repository.syncApplyLibrary(
          tombstones: [
            tombstoneRecord(SyncCategory.playlists, 'p-old', physical: 600),
            tombstoneRecord(
              SyncCategory.playlistTracks,
              trackKey,
              physical: 600,
            ),
          ],
        ),
        (applied: 2, skipped: 0),
      );
      expect(await repository.findPlaylistByName('旧列表'), isNull);
      final host = (await repository.findPlaylistByName('曲目宿主'))!;
      expect(
        (await repository.listPlaylistTracks(host.id)).map((t) => t.songId),
        ['t2'],
      );

      // 旧快照 / 旧备份的 live 记录不旧于本地墓碑：跳过且不清墓碑。
      expect(
        await repository.syncApplyLibrary(
          playlists: [playlistRecord('p-old', '旧快照列表', physical: 500)],
          tracks: [trackRecord('p-track', 't1', physical: 500)],
        ),
        (applied: 0, skipped: 2),
      );
      expect(await repository.findPlaylistByName('旧快照列表'), isNull);
      expect(
        (await repository.listPlaylistTracks(host.id)).map((t) => t.songId),
        ['t2'],
      );
      expect(await tableRows(db, 'sync_tombstones'), hasLength(2));

      // 同版本也不算更新：仍被墓碑拦截。
      expect(
        await repository.syncApplyLibrary(
          playlists: [playlistRecord('p-old', '同版本列表', physical: 600)],
          tracks: [trackRecord('p-track', 't1', physical: 600)],
        ),
        (applied: 0, skipped: 2),
      );

      // 更新版本：落地并清除对应墓碑。
      expect(
        await repository.syncApplyLibrary(
          playlists: [playlistRecord('p-old', '新列表', physical: 700)],
          tracks: [trackRecord('p-track', 't1', physical: 700)],
        ),
        (applied: 2, skipped: 0),
      );
      expect(await repository.findPlaylistByName('新列表'), isNotNull);
      expect(
        (await repository.listPlaylistTracks(host.id)).map((t) => t.songId),
        containsAll(['t1', 't2']),
      );
      expect(await tableRows(db, 'sync_tombstones'), isEmpty);
    });

    test('syncApplyLibrary 事务失败整体回滚', () async {
      await db.customStatement(
        "CREATE TRIGGER boom_tracks BEFORE INSERT ON playlist_tracks "
        "WHEN NEW.songId = 'boom' "
        "BEGIN SELECT RAISE(ABORT, 'boom'); END",
      );
      await expectLater(
        repository.syncApplyLibrary(
          playlists: [playlistRecord('p-boom', '会回滚')],
          tracks: [
            trackRecord('p-boom', 'ok', physical: 9000),
            trackRecord('p-boom', 'boom', physical: 9001),
          ],
          tombstones: [
            tombstoneRecord(SyncCategory.playlists, 'orphan', physical: 9000),
          ],
        ),
        throwsA(anything),
      );
      expect(await tableRows(db, 'playlists'), isEmpty);
      expect(await tableRows(db, 'playlist_tracks'), isEmpty);
      expect(await tableRows(db, 'sync_tombstones'), isEmpty);
    });

    test('syncApplyLibrary SQL 往返次数不随曲目数线性增长', () async {
      await db.customSelect('SELECT 1').get();
      final playlist = playlistRecord('perf-p', '性能', createdAt: 1);
      final tracks = [
        for (var i = 0; i < 120; i++)
          trackRecord('perf-p', 's$i', physical: 1000 + i, title: 'T$i'),
      ];
      counter.reset();
      expect(
        await repository.syncApplyLibrary(
          playlists: [playlist],
          tracks: tracks,
        ),
        (applied: 121, skipped: 0),
      );
      expect(counter.roundTrips, lessThanOrEqualTo(10));
      expect(counter.batches, greaterThan(0));
      expect(counter.batchedStatements, greaterThanOrEqualTo(121));

      // 幂等重放：只读预读，不写。
      counter.reset();
      expect(
        await repository.syncApplyLibrary(
          playlists: [playlist],
          tracks: tracks,
        ),
        (applied: 0, skipped: 121),
      );
      expect(counter.roundTrips, lessThanOrEqualTo(8));
      expect(counter.batches, 0);
    });

    test('ensurePlaylistSyncIds 批量补齐缺失 syncId', () async {
      for (var i = 0; i < 10; i++) {
        await db
            .into(db.playlists)
            .insert(PlaylistsCompanion.insert(name: 'P$i', createdAt: i));
      }
      counter.reset();
      final exported = await repository.syncExportPlaylists();
      expect(exported, hasLength(10));
      expect(exported.every((row) => row.syncId.isNotEmpty), isTrue);
      expect(exported.map((row) => row.syncId).toSet(), hasLength(10));
      expect(counter.roundTrips, lessThanOrEqualTo(4));
      expect(counter.batches, 1);
    });

    test('syncApplyHistory 批量应用、修复、忽略与幂等', () async {
      final entries = [
        for (var i = 0; i < 20; i++)
          historyRecord(
            'h$i',
            physical: 1000 + i,
            title: 'Song $i',
            raw: '{"id":$i}',
            playedAt: 1000 + i,
          ),
      ];
      expect(await repository.syncApplyHistory(entries: entries), (
        applied: 20,
        skipped: 0,
      ));
      expect(await tableRows(db, 'play_history'), hasLength(20));

      expect(await repository.syncApplyHistory(entries: entries), (
        applied: 0,
        skipped: 20,
      ));

      // 同版本内容不同：修复。
      final repaired = historyRecord(
        'h0',
        physical: 1000,
        title: '修复标题',
        raw: '{"id":"fixed"}',
        playedAt: 1000,
      );
      expect(await repository.syncApplyHistory(entries: [repaired]), (
        applied: 1,
        skipped: 0,
      ));
      var row = (await tableRows(
        db,
        'play_history',
      )).firstWhere((r) => r['songId'] == 'h0');
      expect(row['title'], '修复标题');
      expect(row['raw'], '{"id":"fixed"}');

      // 旧版本：忽略。
      final older = historyRecord(
        'h0',
        physical: 900,
        title: '旧标题',
        raw: '{"id":"old"}',
        playedAt: 9999,
      );
      expect(await repository.syncApplyHistory(entries: [older]), (
        applied: 0,
        skipped: 1,
      ));
      row = (await tableRows(
        db,
        'play_history',
      )).firstWhere((r) => r['songId'] == 'h0');
      expect(row['title'], '修复标题');
      expect(row['playedAt'], 1000);
    });

    test('syncApplyHistory 墓碑删除 / 复活与幂等重放', () async {
      final entry = historyRecord('s1', physical: 1000, playedAt: 1000);
      expect(await repository.syncApplyHistory(entries: [entry]), (
        applied: 1,
        skipped: 0,
      ));
      final key = SyncRecordKeys.history('wy', 's1');

      // 墓碑删除：删除时间晚于最后播放 → 删除生效并保留墓碑。
      final tombstone = tombstoneRecord(
        SyncCategory.history,
        key,
        physical: 2000,
        deletedAt: 2000,
      );
      expect(await repository.syncApplyHistory(tombstones: [tombstone]), (
        applied: 1,
        skipped: 0,
      ));
      expect(await repository.listHistory(), isEmpty);
      expect(await tableRows(db, 'sync_tombstones'), hasLength(1));

      // 早于删除时间的旧播放：跳过，不复活。
      final staleEntry = historyRecord(
        's1',
        physical: 5000,
        playedAt: 1500,
        title: '旧播放',
      );
      expect(await repository.syncApplyHistory(entries: [staleEntry]), (
        applied: 0,
        skipped: 1,
      ));
      expect(await repository.listHistory(), isEmpty);

      // 晚于删除时间的新版本播放：复活并清除墓碑。
      final revived = historyRecord(
        's1',
        physical: 3000,
        playedAt: 3000,
        title: '复活',
      );
      expect(await repository.syncApplyHistory(entries: [revived]), (
        applied: 1,
        skipped: 0,
      ));
      final list = await repository.listHistory();
      expect(list.single.title, '复活');
      expect(list.single.playedAt, 3000);
      expect(await tableRows(db, 'sync_tombstones'), isEmpty);

      // 幂等重放：墓碑已撤下、行内容一致 → 跳过。
      expect(await repository.syncApplyHistory(entries: [revived]), (
        applied: 0,
        skipped: 1,
      ));
    });

    test('syncApplyHistory 事务失败整体回滚', () async {
      await db.customStatement(
        "CREATE TRIGGER boom_history BEFORE INSERT ON play_history "
        "WHEN NEW.songId = 'boom' "
        "BEGIN SELECT RAISE(ABORT, 'boom'); END",
      );
      await expectLater(
        repository.syncApplyHistory(
          entries: [
            historyRecord('ok-1', physical: 9000),
            historyRecord('boom', physical: 9001),
          ],
          tombstones: [
            tombstoneRecord(
              SyncCategory.history,
              SyncRecordKeys.history('wy', 'deleted'),
              physical: 9000,
            ),
          ],
        ),
        throwsA(anything),
      );
      expect(await tableRows(db, 'play_history'), isEmpty);
      expect(await tableRows(db, 'sync_tombstones'), isEmpty);
    });

    test('syncApplyHistory SQL 往返次数不随条目数线性增长', () async {
      await db.customSelect('SELECT 1').get();
      final entries = [
        for (var i = 0; i < 120; i++)
          historyRecord(
            'perf-$i',
            physical: 1000 + i,
            title: 'T$i',
            playedAt: 1000 + i,
          ),
      ];
      counter.reset();
      expect(await repository.syncApplyHistory(entries: entries), (
        applied: 120,
        skipped: 0,
      ));
      expect(counter.roundTrips, lessThanOrEqualTo(8));
      expect(counter.batches, greaterThan(0));
      expect(counter.batchedStatements, greaterThanOrEqualTo(120));

      // 批量删除 + 新增：墓碑与历史行都走批量写。
      final tombstones = [
        for (var i = 0; i < 40; i++)
          tombstoneRecord(
            SyncCategory.history,
            SyncRecordKeys.history('wy', 'perf-$i'),
            physical: 5000 + i,
            deletedAt: 5000 + i,
          ),
      ];
      final newEntries = [
        for (var i = 0; i < 10; i++)
          historyRecord('new-$i', physical: 6000 + i, playedAt: 6000 + i),
      ];
      counter.reset();
      await repository.syncApplyHistory(
        entries: newEntries,
        tombstones: tombstones,
      );
      expect(counter.roundTrips, lessThanOrEqualTo(10));
      expect(counter.batches, greaterThan(0));
    });

    test('syncApplyHistory 跨 chunk（>800 条条目与墓碑）结果正确', () async {
      final entries = [
        for (var i = 0; i < 900; i++)
          historyRecord(
            'chunk-$i',
            physical: 1000 + i,
            title: 'T$i',
            raw: '{"i":$i}',
            playedAt: 1000 + i,
          ),
      ];
      expect(await repository.syncApplyHistory(entries: entries), (
        applied: 900,
        skipped: 0,
      ));
      // 历史保留上限 500：保留 playedAt 最大的 chunk-400..899。
      final afterEntries = await repository.listHistory(limit: 1000);
      expect(afterEntries, hasLength(500));
      expect(afterEntries.map((entry) => entry.songId).toSet(), {
        for (var i = 400; i < 900; i++) 'chunk-$i',
      });

      final tombstones = [
        for (var i = 0; i < 850; i++)
          tombstoneRecord(
            SyncCategory.history,
            SyncRecordKeys.history('wy', 'chunk-$i'),
            physical: 5000 + i,
            deletedAt: 5000 + i,
          ),
      ];
      expect(await repository.syncApplyHistory(tombstones: tombstones), (
        applied: 450,
        skipped: 400,
      ));
      final remaining = await repository.listHistory(limit: 1000);
      expect(remaining, hasLength(50));
      expect(remaining.map((entry) => entry.songId).toSet(), {
        for (var i = 850; i < 900; i++) 'chunk-$i',
      });
      expect(await tableRows(db, 'sync_tombstones'), hasLength(850));
    });

    test('syncApplyLibrary 跨 chunk（>250 条曲目目标预读与批量写）', () async {
      const count = 520;
      final playlist = playlistRecord('chunk-p', '大批量');
      final tracks = [
        for (var i = 0; i < count; i++)
          trackRecord(
            'chunk-p',
            's$i',
            physical: 1000 + i,
            title: 'T$i',
            raw: '{"i":$i}',
            addedAt: 500 + i,
          ),
      ];
      expect(
        await repository.syncApplyLibrary(
          playlists: [playlist],
          tracks: tracks,
        ),
        (applied: count + 1, skipped: 0),
      );
      final playlistInfo = (await repository.findPlaylistByName('大批量'))!;
      expect(
        await repository.listPlaylistTracks(playlistInfo.id, limit: 1000),
        hasLength(count),
      );

      // 同版本修复 520 条：预读目标跨 3 列 250 条 chunk，批量更新跨 400 条。
      final updates = [
        for (var i = 0; i < count; i++)
          trackRecord(
            'chunk-p',
            's$i',
            physical: 1000 + i,
            title: 'U$i',
            raw: '{"u":$i}',
            addedAt: 500 + i,
          ),
      ];
      expect(await repository.syncApplyLibrary(tracks: updates), (
        applied: count,
        skipped: 0,
      ));
      final updatedRows = await repository.listPlaylistTracks(
        playlistInfo.id,
        limit: 1000,
      );
      expect(updatedRows, hasLength(count));
      expect(updatedRows.every((row) => row.title.startsWith('U')), isTrue);

      // 幂等重放（同样跨 chunk 预读）：全部跳过。
      expect(await repository.syncApplyLibrary(tracks: updates), (
        applied: 0,
        skipped: count,
      ));
    });
  });
}

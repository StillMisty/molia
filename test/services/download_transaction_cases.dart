/// 下载事务：暂存顺序 / 提交点 / 取消 / 回滚 / 崩溃恢复 / 公共发布副作用。
///
/// 打真实 `DownloadTransaction` / `DownloadTransactionRecovery` /
/// `DownloadRecordStore` / `DownloadJournal` / `DownloadRecordAssembler`；
/// 只替换存储（可暂停 / 失败注入）、记录仓库（内存 drift）与发布器。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:molia/data/downloads/downloads_repository.dart';
import 'package:molia/data/downloads/local_lyrics.dart';
import 'package:molia/data/molia_database.dart';
import 'package:molia/domain/models/download.dart';
import 'package:molia/domain/models/failure.dart';
import 'package:molia/domain/models/track.dart';
import 'package:molia/services/download/download_file_layout.dart';
import 'package:molia/services/download/download_journal.dart';
import 'package:molia/services/download/download_public_publisher.dart';
import 'package:molia/services/download/download_record_assembler.dart';
import 'package:molia/services/download/download_record_store.dart';
import 'package:molia/services/download/download_records.dart';
import 'package:molia/services/download/download_task_artifacts.dart';
import 'package:molia/services/download/download_transaction.dart';

import '../support/fake_download_storage.dart';
import '../support/fake_downloads_publisher.dart';
import '../support/memory_database.dart';

const _base = '歌手 - 测试歌曲';
const _audioPath = '/downloads/$_base.mp3';
const _lyricPath = '/downloads/lyrics/$_base.lrc';
const _translationPath = '/downloads/lyrics/$_base.t.lrc';
const _coverPath = '/downloads/covers/$_base.jpg';

void main() {
  late MoliaDatabase db;
  late DownloadsRepository repository;
  late _ScriptedStorage storage;
  late DownloadJournal journal;
  late DownloadRecords records;
  late DownloadRecordStore store;
  late DownloadRecordAssembler assembler;

  setUp(() {
    db = openMemoryDatabase();
    repository = DownloadsRepository(databaseProvider: () => db);
    storage = _ScriptedStorage();
    journal = DownloadJournal(storage);
    records = DownloadRecords();
    store = DownloadRecordStore(
      repository: repository,
      journal: journal,
      records: records,
    );
    assembler = DownloadRecordAssembler(clock: () => 1000);
  });

  tearDown(() async {
    records.dispose();
    await repository.dispose();
    await db.close();
  });

  Track makeTrack({String songId = '1', String title = '测试歌曲'}) => Track(
    id: TrackId('kw', songId),
    title: title,
    artists: const [Artist(name: '歌手')],
    album: '专辑',
    origin: TrackOrigin.builtin,
    payload: {'songmid': songId},
  );

  DownloadTransactionInput makeInput({
    bool embedTags = true,
    Track? track,
    String base = _base,
    String? filePath,
  }) {
    final effectiveTrack = track ?? makeTrack();
    return DownloadTransactionInput(
      track: effectiveTrack,
      quality: '320k',
      root: '/downloads',
      base: base,
      filePath: filePath ?? '/downloads/$base.mp3',
      embedTags: embedTags,
    );
  }

  DownloadTransaction makeTransaction({
    DownloadRecordStore? recordStore,
    DownloadPublicPublisher? publicPublisher,
    DownloadOutputRegistry? outputs,
    DownloadTagWriter? embedTags,
  }) => DownloadTransaction(
    storage: storage,
    recordStore: recordStore ?? store,
    assembler: assembler,
    publicPublisher:
        publicPublisher ??
        DownloadPublicPublisher(
          publisher: FakeDownloadsPublisher(supported: false),
        ),
    outputs: outputs ?? DownloadActiveOutputs(),
    embedTags: embedTags,
  );

  DownloadResolvedArtifacts fullArtifacts() => DownloadResolvedArtifacts(
    lyrics: const DownloadLyrics(lyric: '[00:01]原文', translation: '[00:01]译文'),
    cover: DownloadResolvedCover(
      bytes: Uint8List.fromList([9, 8, 7]),
      url: 'https://img.example.com/cover.jpg',
      mimeType: 'image/jpeg',
    ),
  );

  Future<void> writeAudio(String stagedPath) =>
      storage.writeBytes(stagedPath, [1, 2, 3, 4]);

  DownloadedTrack recoveryRecord({
    String songId = '1',
    String? lyricPath,
    String? coverPath,
    String title = '恢复歌曲',
  }) => DownloadedTrack(
    originSourceKey: 'kw',
    originSongId: songId,
    title: title,
    artist: '歌手',
    album: '专辑',
    raw: {'songmid': songId},
    quality: '320k',
    filePath: '/downloads/$title$songId.mp3',
    sizeBytes: 4,
    lyricPath: lyricPath,
    coverPath: coverPath,
    imported: false,
    downloadedAt: 700,
  );

  test('提交顺序：全部暂存准备好且清单写入后才 rename；最终内容 / 标签 / sidecar 正确', () async {
    final outputs = DownloadActiveOutputs();
    final finalTargets = {_audioPath, _lyricPath, _translationPath, _coverPath};
    var sawFinalRename = false;
    storage.beforeRename = (from, to) {
      if (!finalTargets.contains(to)) return;
      expect(from, startsWith('$to.'));
      expect(from, endsWith('.part'));
      expect(from, isNot('$to.part'), reason: '带任务唯一后缀');
      expect(
        storage.files.keys.where(
          (path) => path.startsWith('/download_journal/'),
        ),
        hasLength(1),
        reason: '清单 journal 必须先于任何最终 rename 写入',
      );
      if (!sawFinalRename) {
        sawFinalRename = true;
        expect(
          storage.files.keys.where((path) => path.endsWith('.part')),
          hasLength(4),
          reason: '音频 / 歌词 / 翻译 / 封面全部已暂存',
        );
        for (final finalPath in finalTargets) {
          expect(storage.files.containsKey(finalPath), isFalse);
        }
        expect(store.records.recordFor('kw', '1'), isNull, reason: '尚未落库');
      }
    };

    final tx = makeTransaction(outputs: outputs);
    final record = await tx.run(
      input: makeInput(),
      writeAudio: (staged) async {
        expect(staged, endsWith('.part'));
        expect(storage.files.containsKey(_audioPath), isFalse);
        await writeAudio(staged);
      },
      resolveArtifacts: () async {
        expect(
          storage.files.keys.where((p) => p.endsWith('.part')),
          hasLength(1),
        );
        expect(storage.files.containsKey(_audioPath), isFalse);
        return fullArtifacts();
      },
      isCancelled: () => false,
    );

    expect(sawFinalRename, isTrue);
    expect(
      [
        for (final call in storage.renames)
          if (finalTargets.contains(call.to)) call.to,
      ],
      [_audioPath, _lyricPath, _translationPath, _coverPath],
    );
    expect(record.filePath, _audioPath);
    expect(record.lyricPath, _lyricPath);
    expect(record.translationLyricPath, _translationPath);
    expect(record.coverPath, _coverPath);
    expect(record.imported, isFalse);
    expect(record.quality, '320k');
    expect(record.sizeBytes, 4);
    expect(record.raw, {'songmid': '1'});
    expect(record.downloadedAt, 1000);
    expect(record.publicUri, isNull);

    final audioBytes = storage.files[_audioPath]!;
    expect(audioBytes.sublist(0, 3), utf8.encode('ID3'));
    expect(audioBytes.sublist(audioBytes.length - 4), [1, 2, 3, 4]);
    expect(storage.files[_lyricPath], utf8.encode('[00:01]原文'));
    expect(storage.files[_translationPath], utf8.encode('[00:01]译文'));
    expect(storage.files[_coverPath], [9, 8, 7]);
    expect(
      storage.files.keys.where(
        (path) =>
            path.endsWith('.part') || path.startsWith('/download_journal/'),
      ),
      isEmpty,
    );
    expect(store.records.recordFor('kw', '1'), isNotNull);
    expect(await repository.findByOrigin('kw', '1'), isNotNull);
    expect(outputs.paths, isEmpty);
  });

  test('目标已存在的 sidecar：先删旧目标再提交，不覆盖 rename 存储下成功且为新值', () async {
    storage.renameOverwrites = false;
    storage.files[_lyricPath] = utf8.encode('[99:99]旧歌词');
    storage.files[_coverPath] = [1, 1, 1];
    final tx = makeTransaction();

    final record = await tx.run(
      input: makeInput(embedTags: false),
      writeAudio: writeAudio,
      resolveArtifacts: () async => fullArtifacts(),
      isCancelled: () => false,
    );

    expect(record.lyricPath, _lyricPath);
    expect(record.coverPath, _coverPath);
    expect(storage.files[_audioPath], [1, 2, 3, 4]);
    expect(storage.files[_lyricPath], utf8.encode('[00:01]原文'));
    expect(storage.files[_translationPath], utf8.encode('[00:01]译文'));
    expect(storage.files[_coverPath], [9, 8, 7]);
    expect(
      storage.files.keys.where(
        (path) =>
            path.endsWith('.part') || path.startsWith('/download_journal/'),
      ),
      isEmpty,
    );
    expect(store.records.recordFor('kw', '1'), isNotNull);
  });

  test('新歌词无翻译：提交时清理旧翻译边车', () async {
    storage.files[_translationPath] = utf8.encode('[00:01]旧译文');
    final tx = makeTransaction();

    final record = await tx.run(
      input: makeInput(embedTags: false),
      writeAudio: writeAudio,
      resolveArtifacts: () async => const DownloadResolvedArtifacts(
        lyrics: DownloadLyrics(lyric: '[00:01]新原文'),
      ),
      isCancelled: () => false,
    );

    expect(record.lyricPath, _lyricPath);
    expect(record.translationLyricPath, _translationPath);
    expect(storage.files.containsKey(_translationPath), isFalse);
    expect(
      storage.files.keys.where(
        (path) =>
            path.endsWith('.part') || path.startsWith('/download_journal/'),
      ),
      isEmpty,
    );
  });

  test('清理旧翻译边车纳入提交回滚：后续 rename 失败时恢复旧翻译', () async {
    storage.files[_translationPath] = utf8.encode('[00:01]旧译文');
    storage.failRename = (from, to) => to == _coverPath;
    final tx = makeTransaction();

    await expectLater(
      tx.run(
        input: makeInput(embedTags: false),
        writeAudio: writeAudio,
        resolveArtifacts: () async => DownloadResolvedArtifacts(
          lyrics: const DownloadLyrics(lyric: '[00:01]新原文'),
          cover: DownloadResolvedCover(
            bytes: Uint8List.fromList([1]),
            url: 'https://img.example.com/cover.jpg',
            mimeType: 'image/jpeg',
          ),
        ),
        isCancelled: () => false,
      ),
      throwsA(isA<StateError>()),
    );

    expect(storage.files[_translationPath], utf8.encode('[00:01]旧译文'));
    expect(store.records.recordFor('kw', '1'), isNull);
  });

  test('音频写入失败：清理暂存，不 rename、不写 marker / 记录', () async {
    storage.failWriteBytes = (path) => path.endsWith('.part');
    final tx = makeTransaction();

    await expectLater(
      tx.run(
        input: makeInput(),
        writeAudio: writeAudio,
        resolveArtifacts: () async => fullArtifacts(),
        isCancelled: () => false,
      ),
      throwsA(isA<StateError>()),
    );

    expect(storage.files, isEmpty);
    expect(storage.renames, isEmpty);
    expect(store.records.recordFor('kw', '1'), isNull);
    expect(await repository.findByOrigin('kw', '1'), isNull);
  });

  test('journal 写失败：不 rename、不落库、清理全部暂存', () async {
    storage.failWriteString = (path) => path.startsWith('/download_journal/');
    final publisher = _ObservingPublisher();
    final tx = makeTransaction(
      publicPublisher: DownloadPublicPublisher(publisher: publisher),
    );
    final finalTargets = {_audioPath, _lyricPath, _translationPath, _coverPath};

    await expectLater(
      tx.run(
        input: makeInput(),
        writeAudio: writeAudio,
        resolveArtifacts: () async => fullArtifacts(),
        isCancelled: () => false,
      ),
      throwsA(
        predicate(
          (e) =>
              e is SourceFailure &&
              e.l10nKey == 'downloadFailed' &&
              e.kind == FailureKind.unknown,
        ),
      ),
    );

    expect(
      storage.renames.where((call) => finalTargets.contains(call.to)),
      isEmpty,
      reason: '提交清单未写入前不得 rename 到最终路径',
    );
    for (final path in finalTargets) {
      expect(storage.files.containsKey(path), isFalse);
    }
    expect(
      storage.files.keys.where(
        (path) =>
            path.endsWith('.part') || path.startsWith('/download_journal/'),
      ),
      isEmpty,
      reason: '暂存与 marker 临时文件都清理干净',
    );
    expect(store.records.recordFor('kw', '1'), isNull);
    expect(await repository.findByOrigin('kw', '1'), isNull);
    expect(publisher.published, isEmpty);
  });

  test('取消发生在提交点前：清理全部暂存并抛 cancelled', () async {
    var cancelled = false;
    final tx = makeTransaction(
      embedTags:
          ({
            required storage,
            required filePath,
            required containerExtension,
            required title,
            required artist,
            required album,
            lyrics,
            coverBytes,
            coverMimeType = 'image/jpeg',
          }) async {
            cancelled = true;
            return false;
          },
    );

    await expectLater(
      tx.run(
        input: makeInput(),
        writeAudio: writeAudio,
        resolveArtifacts: () async => fullArtifacts(),
        isCancelled: () => cancelled,
      ),
      throwsA(
        predicate(
          (e) =>
              e is SourceFailure &&
              e.kind == FailureKind.cancelled &&
              e.l10nKey == 'downloadCancelled',
        ),
      ),
    );

    for (final path in [_audioPath, _lyricPath, _translationPath, _coverPath]) {
      expect(storage.files.containsKey(path), isFalse);
    }
    expect(
      storage.files.keys.where(
        (path) =>
            path.endsWith('.part') || path.startsWith('/download_journal/'),
      ),
      isEmpty,
    );
    expect(store.records.recordFor('kw', '1'), isNull);
  });

  test('取消发生在清单写入后：忽略取消并完成提交，不删除最终文件', () async {
    var cancelled = false;
    final cancelStore = _CancelAfterManifestStore(
      repository: repository,
      journal: journal,
      records: records,
      onMarked: () => cancelled = true,
    );
    store = cancelStore;
    final tx = makeTransaction(recordStore: cancelStore);

    final record = await tx.run(
      input: makeInput(),
      writeAudio: writeAudio,
      resolveArtifacts: () async => fullArtifacts(),
      isCancelled: () => cancelled,
    );

    expect(cancelled, isTrue);
    expect(record.filePath, _audioPath);
    expect(storage.files[_audioPath], isNotNull);
    expect(storage.files[_lyricPath], utf8.encode('[00:01]原文'));
    expect(storage.files[_translationPath], utf8.encode('[00:01]译文'));
    expect(storage.files[_coverPath], [9, 8, 7]);
    expect(
      storage.files.keys.where(
        (path) =>
            path.endsWith('.part') || path.startsWith('/download_journal/'),
      ),
      isEmpty,
    );
    expect(store.records.recordFor('kw', '1'), isNotNull);
    expect(await repository.findByOrigin('kw', '1'), isNotNull);
  });

  test('rename 中途失败：回滚已改名最终文件、清理暂存与 marker，不落库', () async {
    storage.failRename = (from, to) => to == _lyricPath;
    final publisher = _ObservingPublisher();
    final tx = makeTransaction(
      publicPublisher: DownloadPublicPublisher(publisher: publisher),
    );

    await expectLater(
      tx.run(
        input: makeInput(),
        writeAudio: writeAudio,
        resolveArtifacts: () async => fullArtifacts(),
        isCancelled: () => false,
      ),
      throwsA(isA<StateError>()),
    );

    for (final path in [_audioPath, _lyricPath, _translationPath, _coverPath]) {
      expect(storage.files.containsKey(path), isFalse);
    }
    expect(storage.files, isEmpty);
    expect(store.records.recordFor('kw', '1'), isNull);
    expect(await repository.findByOrigin('kw', '1'), isNull);
    expect(
      storage.renames.any(
        (call) => call.from == _audioPath && call.to.endsWith('.part'),
      ),
      isTrue,
      reason: '已改名的音频先回滚回暂存再清理',
    );
    expect(publisher.published, isEmpty);
  });

  test('提交段首个 rename 失败：未执行的旧 sidecar 目标不被回滚误删', () async {
    storage.files[_lyricPath] = utf8.encode('[99:99]旧歌词');
    storage.failRename = (from, to) => to == _audioPath;
    final tx = makeTransaction();

    await expectLater(
      tx.run(
        input: makeInput(embedTags: false),
        writeAudio: writeAudio,
        resolveArtifacts: () async => fullArtifacts(),
        isCancelled: () => false,
      ),
      throwsA(isA<StateError>()),
    );

    expect(storage.files[_lyricPath], utf8.encode('[99:99]旧歌词'));
    expect(storage.files.containsKey(_audioPath), isFalse);
    expect(
      storage.files.keys.where(
        (path) =>
            path.endsWith('.part') || path.startsWith('/download_journal/'),
      ),
      isEmpty,
    );
    expect(store.records.recordFor('kw', '1'), isNull);
  });

  test('落库失败：回滚全部 rename、清理暂存与 marker，不产生半记录', () async {
    final failing = _FailOnceSaveStore(
      repository: repository,
      journal: journal,
      records: records,
    );
    store = failing;
    final publisher = _ObservingPublisher();
    final tx = makeTransaction(
      recordStore: failing,
      publicPublisher: DownloadPublicPublisher(publisher: publisher),
    );

    await expectLater(
      tx.run(
        input: makeInput(),
        writeAudio: writeAudio,
        resolveArtifacts: () async => fullArtifacts(),
        isCancelled: () => false,
      ),
      throwsA(isA<StateError>()),
    );

    for (final path in [_audioPath, _lyricPath, _translationPath, _coverPath]) {
      expect(storage.files.containsKey(path), isFalse);
    }
    expect(storage.files, isEmpty);
    expect(store.records.recordFor('kw', '1'), isNull);
    expect(await repository.findByOrigin('kw', '1'), isNull);
    expect(publisher.published, isEmpty);
  });

  test('回滚失败保留 marker 与现物，下次恢复按清单补完', () async {
    // 模拟 rename 中途失败（歌词 rename 抛错），且回滚音频 rename 也失败。
    storage.failRename = (from, to) => to == _lyricPath || from == _audioPath;
    final tx = makeTransaction();

    await expectLater(
      tx.run(
        input: makeInput(),
        writeAudio: writeAudio,
        resolveArtifacts: () async => fullArtifacts(),
        isCancelled: () => false,
      ),
      throwsA(isA<StateError>()),
    );

    expect(
      storage.files.keys.where((path) => path.startsWith('/download_journal/')),
      hasLength(1),
      reason: '回滚不完整时必须保留 marker 供启动恢复',
    );
    expect(storage.files.containsKey(_audioPath), isTrue);
    expect(store.records.recordFor('kw', '1'), isNull);

    storage.failRename = null;
    final recovery = DownloadTransactionRecovery(
      storage: storage,
      recordStore: store,
      assembler: assembler,
    );
    expect(await recovery.recoverPending(), 1);
    expect(store.records.recordFor('kw', '1')?.filePath, _audioPath);
    expect(storage.files[_lyricPath], utf8.encode('[00:01]原文'));
    expect(storage.files[_translationPath], utf8.encode('[00:01]译文'));
    expect(storage.files[_coverPath], [9, 8, 7]);
    expect(
      storage.files.keys.where(
        (path) =>
            path.endsWith('.part') || path.startsWith('/download_journal/'),
      ),
      isEmpty,
    );
  });

  test('sidecar / 标签 best-effort：歌词写失败记 null，标签异常不阻断音频提交', () async {
    storage.failWriteString = (path) => path.contains('/lyrics/');
    final tx = makeTransaction(
      embedTags: ({
        required storage,
        required filePath,
        required containerExtension,
        required title,
        required artist,
        required album,
        lyrics,
        coverBytes,
        coverMimeType = 'image/jpeg',
      }) async => throw StateError('tag failed'),
    );

    final record = await tx.run(
      input: makeInput(),
      writeAudio: writeAudio,
      resolveArtifacts: () async => fullArtifacts(),
      isCancelled: () => false,
    );

    expect(record.filePath, _audioPath);
    expect(record.lyricPath, isNull);
    expect(record.coverPath, _coverPath);
    expect(storage.files[_audioPath], [1, 2, 3, 4]);
    expect(storage.files[_coverPath], [9, 8, 7]);
    expect(storage.files.containsKey(_lyricPath), isFalse);
    expect(
      storage.files.keys.where(
        (path) =>
            path.endsWith('.part') || path.startsWith('/download_journal/'),
      ),
      isEmpty,
    );
    expect(store.records.recordFor('kw', '1'), isNotNull);
  });

  group('启动恢复', () {
    Future<List<DownloadJournalRename>> seedManifest(
      DownloadedTrack record, {
      String token = 'tok',
      bool includeLyrics = true,
      bool includeCover = true,
      required Map<String, List<int>> files,
    }) async {
      final audioPair = DownloadJournalRename(
        from: DownloadFileLayout.stagingPath(record.filePath!, token),
        to: record.filePath!,
      );
      final renames = <DownloadJournalRename>[audioPair];
      if (includeLyrics && record.lyricPath != null) {
        renames.add(
          DownloadJournalRename(
            from: DownloadFileLayout.stagingPath(record.lyricPath!, token),
            to: record.lyricPath!,
          ),
        );
        final translation = translationLyricPathOf(record.lyricPath)!;
        renames.add(
          DownloadJournalRename(
            from: DownloadFileLayout.stagingPath(translation, token),
            to: translation,
          ),
        );
      }
      if (includeCover && record.coverPath != null) {
        renames.add(
          DownloadJournalRename(
            from: DownloadFileLayout.stagingPath(record.coverPath!, token),
            to: record.coverPath!,
          ),
        );
      }
      storage.files.addAll(files);
      expect(await journal.writeManifest(record, renames), isTrue);
      return renames;
    }

    DownloadTransactionRecovery makeRecovery() => DownloadTransactionRecovery(
      storage: storage,
      recordStore: store,
      assembler: assembler,
    );

    test('音频已改名、sidecar 未改名：补完 rename 后落库并删 marker', () async {
      final record = recoveryRecord(
        lyricPath: '/downloads/lyrics/恢复歌曲.lrc',
        coverPath: '/downloads/covers/恢复歌曲.jpg',
      );
      final renames = await seedManifest(
        record,
        files: {
          '/downloads/恢复歌曲1.mp3': [1, 2, 3, 4],
          DownloadFileLayout.stagingPath(record.lyricPath!, 'tok'): utf8.encode(
            '[00:01]原文',
          ),
          DownloadFileLayout.stagingPath(
            translationLyricPathOf(record.lyricPath)!,
            'tok',
          ): utf8.encode(
            '[00:01]译文',
          ),
          DownloadFileLayout.stagingPath(record.coverPath!, 'tok'): [9, 8],
        },
      );

      expect(await makeRecovery().recoverPending(), 1);

      expect(storage.files[record.lyricPath], utf8.encode('[00:01]原文'));
      expect(
        storage.files[translationLyricPathOf(record.lyricPath)],
        utf8.encode('[00:01]译文'),
      );
      expect(storage.files[record.coverPath], [9, 8]);
      for (final pair in renames) {
        expect(storage.files.containsKey(pair.from), isFalse);
      }
      expect(store.records.recordFor('kw', '1')?.lyricPath, record.lyricPath);
      expect(store.records.recordFor('kw', '1')?.coverPath, record.coverPath);
      expect(await journal.readAll(), isEmpty);
      expect(await repository.findByOrigin('kw', '1'), isNotNull);
    });

    test('全部已改名：幂等落库并删 marker', () async {
      final record = recoveryRecord(
        lyricPath: '/downloads/lyrics/恢复歌曲.lrc',
        coverPath: '/downloads/covers/恢复歌曲.jpg',
      );
      final renames = await seedManifest(
        record,
        files: {
          record.filePath!: [1, 2, 3, 4],
          record.lyricPath!: utf8.encode('[00:01]原文'),
          translationLyricPathOf(record.lyricPath)!: utf8.encode('[00:01]译文'),
          record.coverPath!: [9, 8],
        },
      );
      for (final pair in renames) {
        expect(storage.files.containsKey(pair.from), isFalse);
      }

      expect(await makeRecovery().recoverPending(), 1);

      expect(store.records.recordFor('kw', '1')?.filePath, record.filePath);
      expect(await journal.readAll(), isEmpty);
      expect(storage.files[record.filePath], [1, 2, 3, 4]);
    });

    test('音频未改名但暂存存在：按清单顺序 rename 后落库', () async {
      final record = recoveryRecord(
        lyricPath: '/downloads/lyrics/恢复歌曲.lrc',
        coverPath: '/downloads/covers/恢复歌曲.jpg',
      );
      final renames = await seedManifest(
        record,
        files: {
          for (final pair in [
            DownloadJournalRename(
              from: DownloadFileLayout.stagingPath(record.filePath!, 'tok'),
              to: record.filePath!,
            ),
            DownloadJournalRename(
              from: DownloadFileLayout.stagingPath(record.lyricPath!, 'tok'),
              to: record.lyricPath!,
            ),
            DownloadJournalRename(
              from: DownloadFileLayout.stagingPath(
                translationLyricPathOf(record.lyricPath)!,
                'tok',
              ),
              to: translationLyricPathOf(record.lyricPath)!,
            ),
            DownloadJournalRename(
              from: DownloadFileLayout.stagingPath(record.coverPath!, 'tok'),
              to: record.coverPath!,
            ),
          ])
            pair.from: [1, 2],
        },
      );

      expect(await makeRecovery().recoverPending(), 1);

      expect(storage.files[record.filePath], [1, 2]);
      expect(storage.files[record.lyricPath], [1, 2]);
      expect(storage.files[record.coverPath], [1, 2]);
      for (final pair in renames) {
        expect(storage.files.containsKey(pair.from), isFalse);
      }
      expect(store.records.recordFor('kw', '1')?.filePath, record.filePath);
      expect(await journal.readAll(), isEmpty);
    });

    test('目标已存在且 rename 不覆盖：恢复先删旧目标再替换并落库', () async {
      storage.renameOverwrites = false;
      final record = recoveryRecord(
        lyricPath: '/downloads/lyrics/恢复歌曲.lrc',
        coverPath: '/downloads/covers/恢复歌曲.jpg',
      );
      final renames = await seedManifest(
        record,
        files: {
          record.filePath!: [1, 2, 3, 4],
          DownloadFileLayout.stagingPath(record.lyricPath!, 'tok'): utf8.encode(
            '[00:01]新词',
          ),
          record.lyricPath!: utf8.encode('[00:01]旧词'),
          DownloadFileLayout.stagingPath(
            translationLyricPathOf(record.lyricPath)!,
            'tok',
          ): utf8.encode(
            '[00:01]新译',
          ),
          DownloadFileLayout.stagingPath(record.coverPath!, 'tok'): [9, 8, 7],
          record.coverPath!: [1, 1, 1],
        },
      );

      expect(await makeRecovery().recoverPending(), 1);

      expect(storage.files[record.filePath], [1, 2, 3, 4]);
      expect(storage.files[record.lyricPath], utf8.encode('[00:01]新词'));
      expect(
        storage.files[translationLyricPathOf(record.lyricPath)],
        utf8.encode('[00:01]新译'),
      );
      expect(storage.files[record.coverPath], [9, 8, 7]);
      for (final pair in renames) {
        expect(storage.files.containsKey(pair.from), isFalse);
      }
      expect(store.records.recordFor('kw', '1')?.filePath, record.filePath);
      expect(await journal.readAll(), isEmpty);
    });

    test('翻译边车缺失但主歌词存在：恢复保留主歌词，离线读取安全降级', () async {
      final lyricPath = '/downloads/lyrics/恢复歌曲.lrc';
      final record = recoveryRecord(
        songId: 'missing-translation',
        lyricPath: lyricPath,
      );
      await seedManifest(
        record,
        includeCover: false,
        files: {
          record.filePath!: [1, 2, 3, 4],
          lyricPath: utf8.encode('[00:01]原文'),
        },
      );

      expect(await makeRecovery().recoverPending(), 1);

      final saved = store.records.recordFor('kw', 'missing-translation')!;
      expect(saved.filePath, record.filePath);
      expect(saved.lyricPath, lyricPath);
      expect(
        storage.files.containsKey(saved.translationLyricPath),
        isFalse,
        reason: '翻译边车暂存与目标都不存在',
      );
      final lyrics = await readDownloadedLyrics(storage, saved.localTrack!);
      expect(lyrics, isNotNull);
      expect(lyrics!.lyric, '[00:01]原文');
      expect(lyrics.translation, isNull, reason: '缺失翻译安全降级为空');
      expect(await journal.readAll(), isEmpty);
    });

    test('音频目标缺失且暂存缺失：清理 marker 与残留暂存，不产生记录', () async {
      final record = recoveryRecord(lyricPath: '/downloads/lyrics/恢复歌曲.lrc');
      final renames = await seedManifest(
        record,
        includeCover: false,
        files: {
          DownloadFileLayout.stagingPath(record.lyricPath!, 'tok'): utf8.encode(
            '[00:01]原文',
          ),
        },
      );
      // 音频暂存与目标都不存在。
      expect(storage.files.containsKey(record.filePath), isFalse);

      expect(await makeRecovery().recoverPending(), 0);

      expect(store.records.recordFor('kw', '1'), isNull);
      expect(await repository.findByOrigin('kw', '1'), isNull);
      expect(await journal.readAll(), isEmpty);
      for (final pair in renames) {
        expect(storage.files.containsKey(pair.from), isFalse);
        expect(storage.files.containsKey(pair.to), isFalse);
      }
      expect(storage.files, isEmpty);
    });

    test('已有同 key 音频记录：只清除 marker，不覆盖已有记录', () async {
      final existing = recoveryRecord(title: '已落库');
      await store.save(existing);
      final pending = recoveryRecord(
        title: '未落库',
        lyricPath: '/downloads/lyrics/未落库.lrc',
      );
      await storage.writeBytes(existing.filePath!, [1, 2, 3, 4]);
      expect(
        await journal.writeManifest(pending, [
          DownloadJournalRename(
            from: DownloadFileLayout.stagingPath(pending.filePath!, 'tok'),
            to: pending.filePath!,
          ),
        ]),
        isTrue,
      );

      expect(await makeRecovery().recoverPending(), 0);

      expect(store.records.downloads, hasLength(1));
      expect(store.records.recordFor('kw', '1')?.title, '已落库');
      expect(await journal.readAll(), isEmpty);
    });

    test('同 key 分项记录不阻塞音频恢复，保留既有歌词路径', () async {
      final existing = DownloadedTrack(
        originSourceKey: 'kw',
        originSongId: 'partial',
        title: '分项记录',
        lyricPath: '/downloads/lyrics/分项记录.lrc',
        downloadedAt: 600,
      );
      await store.save(existing);
      storage.files[existing.lyricPath!] = utf8.encode('旧歌词');
      final pending = recoveryRecord(
        songId: 'partial',
        title: '分项记录',
        lyricPath: existing.lyricPath,
      );
      final renames = await seedManifest(
        pending,
        includeCover: false,
        files: {
          DownloadFileLayout.stagingPath(pending.filePath!, 'tok'): [1, 2],
          DownloadFileLayout.stagingPath(existing.lyricPath!, 'tok'): utf8
              .encode('旧歌词'),
        },
      );
      expect(
        storage.files.containsKey(
          DownloadFileLayout.stagingPath(existing.lyricPath!, 'tok'),
        ),
        isTrue,
      );

      expect(await makeRecovery().recoverPending(), 1);

      final record = store.records.recordFor('kw', 'partial')!;
      expect(record.filePath, pending.filePath);
      expect(record.lyricPath, existing.lyricPath);
      expect(storage.files[pending.filePath], [1, 2]);
      for (final pair in renames) {
        expect(storage.files.containsKey(pair.from), isFalse);
      }
      expect(await journal.readAll(), isEmpty);
    });

    test('旧平铺 record marker 继续可读与恢复', () async {
      final record = recoveryRecord(songId: 'legacy', title: '旧记录');
      storage.files[record.filePath!] = [1, 2, 3, 4];
      expect(await journal.write(record), isTrue);

      expect(await makeRecovery().recoverPending(), 1);

      expect(store.records.recordFor('kw', 'legacy')?.title, '旧记录');
      expect(await repository.findByOrigin('kw', 'legacy'), isNotNull);
      expect(await journal.readAll(), isEmpty);
    });
  });

  group('公共目录发布（落库后的 best-effort 副作用）', () {
    test('发布成功：先落库再发布，成功后更新记录 publicUri', () async {
      final publisher = _ObservingPublisher();
      DownloadedTrack? recordAtPublish;
      bool? markerAtPublish;
      bool? finalFileAtPublish;
      publisher.onPublish = () {
        recordAtPublish = store.records.recordFor('kw', '1');
        markerAtPublish = storage.files.keys.any(
          (path) => path.startsWith('/download_journal/'),
        );
        finalFileAtPublish = storage.files.containsKey(_audioPath);
      };
      final tx = makeTransaction(
        publicPublisher: DownloadPublicPublisher(publisher: publisher),
      );

      final record = await tx.run(
        input: makeInput(),
        writeAudio: writeAudio,
        resolveArtifacts: () async => DownloadResolvedArtifacts(),
        isCancelled: () => false,
      );

      expect(recordAtPublish, isNotNull, reason: '发布前记录已落库');
      expect(recordAtPublish!.publicUri, isNull, reason: '发布前尚未写 publicUri');
      expect(markerAtPublish, isFalse);
      expect(finalFileAtPublish, isTrue);
      expect(publisher.published, [_audioPath]);
      expect(publisher.displayNames, ['$_base.mp3']);
      expect(publisher.mimeTypes, ['audio/mpeg']);
      expect(record.publicUri, 'content://media/external/downloads/1');
      expect(store.records.recordFor('kw', '1')?.publicUri, record.publicUri);
      expect(
        (await repository.findByOrigin('kw', '1'))?.publicUri,
        record.publicUri,
      );
      expect(await journal.readAll(), isEmpty);
      expect(
        storage.files.keys.where((path) => path.endsWith('.part')),
        isEmpty,
      );
    });

    test('发布失败：记录已完整落库、publicUri 为空，不产生半记录', () async {
      final publisher = _ObservingPublisher(failPublish: true);
      DownloadedTrack? recordAtPublish;
      publisher.onPublish = () {
        recordAtPublish = store.records.recordFor('kw', '1');
      };
      final tx = makeTransaction(
        publicPublisher: DownloadPublicPublisher(publisher: publisher),
      );

      final record = await tx.run(
        input: makeInput(),
        writeAudio: writeAudio,
        resolveArtifacts: () async => DownloadResolvedArtifacts(),
        isCancelled: () => false,
      );

      expect(recordAtPublish, isNotNull, reason: '发布发生在落库之后');
      expect(record.hasAudio, isTrue);
      expect(record.publicUri, isNull);
      expect(store.records.recordFor('kw', '1')?.filePath, _audioPath);
      expect(await repository.findByOrigin('kw', '1'), isNotNull);
      expect(publisher.published, isEmpty);
      expect(await journal.readAll(), isEmpty);
    });
  });
}

/// 带失败注入与 rename 观测的内存下载存储。
class _ScriptedStorage extends FakeDownloadStorage {
  final List<({String from, String to})> renames = [];
  bool Function(String from, String to)? failRename;
  void Function(String from, String to)? beforeRename;
  bool Function(String path)? failWriteString;
  bool Function(String path)? failWriteBytes;

  @override
  Future<void> writeString(String path, String content) async {
    if (failWriteString?.call(path) ?? false) {
      throw StateError('writeString failed: $path');
    }
    await super.writeString(path, content);
  }

  @override
  Future<void> writeBytes(String path, List<int> bytes) async {
    if (failWriteBytes?.call(path) ?? false) {
      throw StateError('writeBytes failed: $path');
    }
    await super.writeBytes(path, bytes);
  }

  @override
  Future<void> rename(String from, String to) async {
    beforeRename?.call(from, to);
    if (failRename?.call(from, to) ?? false) {
      throw StateError('rename failed: $from -> $to');
    }
    await super.rename(from, to);
    renames.add((from: from, to: to));
  }
}

/// 清单写入成功后立即撤销取消令牌（模拟提交点后收到取消）。
class _CancelAfterManifestStore extends DownloadRecordStore {
  _CancelAfterManifestStore({
    required super.repository,
    required super.journal,
    super.records,
    required this.onMarked,
  });

  final void Function() onMarked;

  @override
  Future<bool> markPendingManifest(
    DownloadedTrack record,
    List<DownloadJournalRename> renames,
  ) async {
    final ok = await super.markPendingManifest(record, renames);
    if (ok) onMarked();
    return ok;
  }
}

/// 首次 clearJournal 落库抛错（模拟 DB 写入失败）。
class _FailOnceSaveStore extends DownloadRecordStore {
  _FailOnceSaveStore({
    required super.repository,
    required super.journal,
    super.records,
  });

  bool failNext = true;

  @override
  Future<void> save(DownloadedTrack record, {bool clearJournal = false}) async {
    if (clearJournal && failNext) {
      failNext = false;
      throw StateError('db save failed');
    }
    await super.save(record, clearJournal: clearJournal);
  }
}

/// 可观测发布时机的内存发布器。
class _ObservingPublisher extends FakeDownloadsPublisher {
  _ObservingPublisher({super.failPublish});

  void Function()? onPublish;

  @override
  Future<String?> publish({
    required String sourcePath,
    required String displayName,
    required String mimeType,
    String relativeDir = '',
  }) async {
    onPublish?.call();
    return super.publish(
      sourcePath: sourcePath,
      displayName: displayName,
      mimeType: mimeType,
      relativeDir: relativeDir,
    );
  }
}

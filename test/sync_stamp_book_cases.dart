import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:molia/data/sync/sync_book.dart';
import 'package:molia/data/sync/sync_stamp.dart';
import 'package:molia/data/sync/sync_stamp_book.dart';
import 'package:molia/data/sync/sync_state_codec.dart';
import 'package:molia/domain/models/device_sync.dart';

/// 同步戳账本：发号器单调性 / 吸收、登记与墓碑、基线与编解码往返。
///
/// 账本是纯内存模块：这里直接构造实例，不经过 SharedPreferences 与凭据库。
void main() {
  late int now;
  late int changes;
  late SyncStampBook book;

  setUp(() {
    now = 1000;
    changes = 0;
    book = SyncStampBook(
      clock: () => now,
      deviceId: () => 'devA',
      onChanged: () => changes++,
    );
  });

  test('发号器同毫秒严格递增，吸收远端戳后本机下一次写入必胜', () {
    final first = book.stampIssuer.next();
    final second = book.stampIssuer.next();
    expect(first, const SyncVersion(physical: 1000, deviceId: 'devA'));
    expect(second.physical, 1000);
    expect(second.counter, 1);
    expect(second.isNewerThan(first), isTrue);
    expect(book.stampBaseline, const SyncVersion(physical: 1000, counter: 1));
    expect(changes, 2, reason: '每次取号都推进持久化基线');

    // 吸收同物理毫秒但 counter 更前的远端戳（不触发超前 warning 路径）。
    book.stampIssuer.observe(
      const SyncVersion(physical: 1000, counter: 5, deviceId: 'devB'),
    );
    expect(book.stampBaseline.counter, 5);
    final afterObserve = book.stampIssuer.next();
    expect(afterObserve.counter, 6);
    expect(
      afterObserve.isNewerThan(
        const SyncVersion(physical: 1000, counter: 5, deviceId: 'devB'),
      ),
      isTrue,
    );

    // 滞后观测不前进、不重复标脏。
    final changesBefore = changes;
    book.stampIssuer.observe(
      const SyncVersion(physical: 500, counter: 9, deviceId: 'devC'),
    );
    expect(book.stampBaseline.counter, 6);
    expect(changes, changesBefore);
  });

  test('登记 / 墓碑：写入标脏，移除只在命中时标脏', () {
    const stamp = SyncStamp(
      hash: 'h',
      version: SyncVersion(physical: 1000, counter: 1),
    );
    final settings = book.table(SyncStampTableKind.settings);
    final scripts = book.table(SyncStampTableKind.scripts);
    final covers = book.table(SyncStampTableKind.covers);
    settings.put('theme', stamp);
    scripts.put('lx-a', stamp);
    scripts.putTombstone('lx-b', stamp);
    covers.put('wy:1', stamp);
    covers.putTombstone('wy:2', stamp);
    expect(settings.stamps['theme'], stamp);
    expect(scripts.stamps['lx-a'], stamp);
    expect(scripts.tombstones['lx-b'], stamp);
    expect(covers.stamps['wy:1'], stamp);
    expect(covers.tombstones['wy:2'], stamp);
    expect(changes, 5);

    scripts.remove('missing');
    scripts.removeTombstone('missing');
    covers.remove('missing');
    covers.removeTombstone('missing');
    expect(changes, 5, reason: '未命中条目的移除不改状态');

    scripts.remove('lx-a');
    scripts.removeTombstone('lx-b');
    covers.remove('wy:1');
    covers.removeTombstone('wy:2');
    expect(scripts.stamps, isEmpty);
    expect(scripts.tombstones, isEmpty);
    expect(covers.stamps, isEmpty);
    expect(covers.tombstones, isEmpty);
    expect(changes, 9);
  });

  test('脚本 id 基线 / 激活脚本 / 会话登记：整体替换并标脏', () {
    final scripts = book.table(SyncStampTableKind.scripts);
    final session = book.table(SyncStampTableKind.session);
    scripts.setKnownIds(['lx-a', 'lx-b']);
    expect(scripts.knownIds, ['lx-a', 'lx-b']);
    expect(
      () => scripts.knownIds.add('lx-c'),
      throwsUnsupportedError,
      reason: '对外只暴露不可变视图',
    );

    scripts.setKnownIds(['lx-b']);
    expect(scripts.knownIds, ['lx-b']);

    const active = SyncStamp(
      hash: 'active',
      version: SyncVersion(physical: 1000, counter: 2),
    );
    const sessionStamp = SyncStamp(
      version: SyncVersion(physical: 1000, counter: 3),
    );
    scripts.setActive(active);
    session.setActive(sessionStamp);
    expect(scripts.active, active);
    expect(session.active, sessionStamp);

    scripts.setActive(null);
    session.setActive(null);
    expect(scripts.active, isNull);
    expect(session.active, isNull);
    expect(changes, 6, reason: 'set* 即使写成 null 也按显式变更标脏');
  });

  test('snapshot 复制集合：之后的本地写入不影响已取切片', () {
    final settings = book.table(SyncStampTableKind.settings);
    final scripts = book.table(SyncStampTableKind.scripts);
    settings.put('theme', const SyncStamp(hash: 'h'));
    scripts.setKnownIds(['lx-a']);

    final snapshot = book.snapshot();
    settings.put('language', const SyncStamp(hash: 'h2'));
    scripts.setKnownIds(['lx-b']);

    expect(snapshot.table(SyncStampTableKind.settings).stamps.keys, ['theme']);
    expect(snapshot.table(SyncStampTableKind.scripts).knownIds, ['lx-a']);
    expect(settings.stamps.keys, ['theme', 'language']);
    expect(scripts.knownIds, ['lx-b']);
  });

  test('applyState 整体替换且不标脏', () {
    book
        .table(SyncStampTableKind.settings)
        .put('stale', const SyncStamp(hash: 'old'));
    final changesBefore = changes;

    book.applyState(
      SyncStampBookState(
        stampBaseline: const SyncVersion(physical: 2000, counter: 4),
        tables: {
          SyncStampTableKind.settings: SyncStampTableData(
            stamps: {'theme': const SyncStamp(hash: 'new')},
          ),
          SyncStampTableKind.scripts: SyncStampTableData(
            stamps: {'lx-a': const SyncStamp(hash: 'script')},
            tombstones: {
              'lx-b': const SyncStamp(version: SyncVersion(physical: 2001)),
            },
            knownIds: const ['lx-a'],
            active: const SyncStamp(hash: 'active'),
          ),
          SyncStampTableKind.session: SyncStampTableData(
            active: const SyncStamp(version: SyncVersion(physical: 2002)),
          ),
          SyncStampTableKind.covers: SyncStampTableData(
            stamps: {'wy:1': const SyncStamp(hash: 'cover')},
            tombstones: {
              'wy:2': const SyncStamp(version: SyncVersion(physical: 2003)),
            },
          ),
          SyncStampTableKind.aiBatches: SyncStampTableData(
            stamps: {'batch-1': const SyncStamp(hash: 'ai')},
            tombstones: {
              'batch-2': const SyncStamp(version: SyncVersion(physical: 2004)),
            },
            active: const SyncStamp(
              hash: 'batch-1',
              version: SyncVersion(physical: 2005),
            ),
          ),
        },
      ),
    );

    final settings = book.table(SyncStampTableKind.settings);
    final scripts = book.table(SyncStampTableKind.scripts);
    final covers = book.table(SyncStampTableKind.covers);
    final aiBatches = book.table(SyncStampTableKind.aiBatches);
    expect(settings.stamps.keys, ['theme']);
    expect(settings.stamps.containsKey('stale'), isFalse);
    expect(scripts.stamps['lx-a']!.hash, 'script');
    expect(scripts.tombstones['lx-b']!.version.physical, 2001);
    expect(scripts.knownIds, ['lx-a']);
    expect(scripts.active!.hash, 'active');
    expect(
      book.table(SyncStampTableKind.session).active!.version.physical,
      2002,
    );
    expect(covers.stamps['wy:1']!.hash, 'cover');
    expect(covers.tombstones['wy:2']!.version.physical, 2003);
    expect(aiBatches.stamps['batch-1']!.hash, 'ai');
    expect(aiBatches.tombstones['batch-2']!.version.physical, 2004);
    expect(aiBatches.active!.version.physical, 2005);
    expect(book.stampBaseline, const SyncVersion(physical: 2000, counter: 4));
    expect(changes, changesBefore, reason: '启动恢复不是本地变更');
  });

  test('基线恢复：seed 不倒退，全库最大戳参与取号', () {
    final first = book.stampIssuer.next(); // (1000, 0)
    final snapshot = book.snapshot();

    // 重启后时钟归零：从持久化基线恢复，下一次仍严格大于旧戳。
    now = 0;
    final restored = SyncStampBook(
      clock: () => now,
      deviceId: () => 'devA',
      onChanged: () {},
    )..applyState(snapshot);
    restored.seed(restored.stampBaseline);
    final after = restored.stampIssuer.next();
    expect(after.isNewerThan(first), isTrue);
    expect(after.physical, first.physical);
    expect(after.counter, first.counter + 1);

    // 全库最大戳比持久化基线更新：seed 吸收后下一次写入必胜。
    const dbMax = SyncVersion(physical: 5000, counter: 7, deviceId: 'devB');
    restored.seed(dbMax);
    final afterDbSeed = restored.stampIssuer.next();
    expect(afterDbSeed.isNewerThan(dbMax), isTrue);
  });

  test('编解码往返：账本快照经 SyncStateCodec 保持全部键与值', () {
    final settings = book.table(SyncStampTableKind.settings);
    final scripts = book.table(SyncStampTableKind.scripts);
    final covers = book.table(SyncStampTableKind.covers);
    final aiBatches = book.table(SyncStampTableKind.aiBatches);
    settings.put(
      'theme',
      const SyncStamp(
        hash: 'h-theme',
        version: SyncVersion(physical: 1000, counter: 1),
      ),
    );
    scripts.put(
      'lx-a',
      const SyncStamp(
        hash: 'h-script',
        version: SyncVersion(physical: 1000, counter: 2),
      ),
    );
    scripts.putTombstone(
      'lx-b',
      const SyncStamp(version: SyncVersion(physical: 1000, counter: 3)),
    );
    scripts.setKnownIds(['lx-a']);
    scripts.setActive(
      const SyncStamp(
        hash: 'h-active',
        version: SyncVersion(physical: 1000, counter: 4),
      ),
    );
    book
        .table(SyncStampTableKind.session)
        .setActive(
          const SyncStamp(version: SyncVersion(physical: 1000, counter: 5)),
        );
    covers.put(
      'wy:1',
      const SyncStamp(
        hash: 'h-cover',
        version: SyncVersion(physical: 1000, counter: 6),
      ),
    );
    covers.putTombstone(
      'wy:2',
      const SyncStamp(version: SyncVersion(physical: 1000, counter: 7)),
    );
    aiBatches.put(
      'batch-1',
      const SyncStamp(
        hash: 'h-ai',
        version: SyncVersion(physical: 1000, counter: 8),
      ),
    );
    aiBatches.putTombstone(
      'batch-2',
      const SyncStamp(version: SyncVersion(physical: 1000, counter: 9)),
    );
    aiBatches.setActive(
      const SyncStamp(
        hash: 'batch-1',
        version: SyncVersion(physical: 1000, counter: 10),
      ),
    );
    final snapshot = book.snapshot();

    final encoded = SyncStateCodec.encode(_persistedFrom(snapshot));
    // 持久化键是格式契约：改名等于改格式（见 sync_state_codec.dart）。
    expect(encoded['stampSeq'], {
      'physical': book.stampBaseline.physical,
      'counter': book.stampBaseline.counter,
    });
    expect(encoded['settings'], contains('theme'));
    expect(encoded['scriptStamps'], contains('lx-a'));
    expect(encoded['scriptTombstones'], contains('lx-b'));
    expect(encoded['knownScripts'], ['lx-a']);
    expect(encoded['activeScript'], isNotNull);
    expect(encoded['sessionStamp'], isNotNull);
    expect(encoded['coverStamps'], contains('wy:1'));
    expect(encoded['coverTombstones'], contains('wy:2'));
    expect(encoded['aiBatchStamps'], contains('batch-1'));
    expect(encoded['aiBatchTombstones'], contains('batch-2'));
    expect(encoded['activeAiBatch'], isNotNull);

    final wire = jsonDecode(jsonEncode(encoded)) as Map<String, dynamic>;
    final decoded = SyncStateCodec.decode(wire)!;
    final restored = SyncStampBook(
      clock: () => now,
      deviceId: () => 'devA',
      onChanged: () {},
    )..applyState(_bookStateFrom(decoded));

    final restoredSettings = restored.table(SyncStampTableKind.settings);
    final restoredScripts = restored.table(SyncStampTableKind.scripts);
    final restoredCovers = restored.table(SyncStampTableKind.covers);
    final restoredAi = restored.table(SyncStampTableKind.aiBatches);
    expect(restored.stampBaseline, book.stampBaseline);
    expect(restoredSettings.stamps['theme']!.hash, 'h-theme');
    expect(restoredScripts.stamps['lx-a']!.hash, 'h-script');
    expect(restoredScripts.tombstones['lx-b']!.version.counter, 3);
    expect(restoredScripts.knownIds, ['lx-a']);
    expect(restoredScripts.active!.hash, 'h-active');
    expect(
      restored.table(SyncStampTableKind.session).active!.version.counter,
      5,
    );
    expect(restoredCovers.stamps['wy:1']!.hash, 'h-cover');
    expect(restoredCovers.tombstones['wy:2']!.version.counter, 7);
    expect(restoredAi.stamps['batch-1']!.hash, 'h-ai');
    expect(restoredAi.tombstones['batch-2']!.version.counter, 9);
    expect(restoredAi.active!.version.counter, 10);
  });
}

/// 账本切片 → 持久化快照（存储层 `_snapshot()` 的同形映射）。
SyncPersistedState _persistedFrom(SyncStampBookState stamps) =>
    SyncPersistedState(stamps: stamps);

/// 持久化快照 → 账本切片（存储层 `_applyState()` 的同形映射）。
SyncStampBookState _bookStateFrom(SyncPersistedState state) => state.stamps;

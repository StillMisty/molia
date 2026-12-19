import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:molia/domain/models/download_task_intent.dart';
import 'package:molia/domain/models/failure.dart';
import 'package:molia/domain/models/track.dart';
import 'package:molia/services/download/download_queue.dart';
import 'package:molia/services/download/download_task_persistence.dart';

/// 下载队列：有界并发调度、同 key 去重、取消 / 失败 / 重试与进度通道。
void main() {
  Track track(String id) => Track(
    id: TrackId('kw', id),
    title: '曲目 $id',
    origin: TrackOrigin.builtin,
    payload: {'songmid': id},
  );

  DownloadTask audio(String id) => DownloadTask(
    track: track(id),
    kind: DownloadTaskKind.audio,
    quality: '320k',
  );

  /// 让队列 worker 跑到下一次 await（入队 / 开始 / 收尾都靠它推进）。
  Future<void> flush() => Future<void>.delayed(Duration.zero);

  test('默认音频单并发 FIFO：一次只跑一个，按入队顺序推进', () async {
    final gates = <String, Completer<void>>{};
    final started = <String>[];
    var active = 0;
    var maxActive = 0;
    final queue = DownloadQueue((task) async {
      started.add(task.key);
      active++;
      maxActive = active > maxActive ? active : maxActive;
      await gates[task.key]!.future;
      active--;
    });
    final tasks = [audio('1'), audio('2'), audio('3')];
    for (final task in tasks) {
      gates[task.key] = Completer<void>();
    }

    final futures = [for (final task in tasks) queue.enqueue(task)];
    // enqueue 同步可见（页面立即看到等待列表），worker 尚未开始。
    expect(queue.tasks.map((task) => task.key), [
      tasks[0].key,
      tasks[1].key,
      tasks[2].key,
    ]);
    await flush();
    expect(started, [tasks[0].key]);
    expect(tasks[0].status, DownloadTaskStatus.running);
    expect(tasks[1].status, DownloadTaskStatus.queued);

    gates[tasks[0].key]!.complete();
    await futures[0];
    await flush();
    expect(started, [tasks[0].key, tasks[1].key]);
    expect(maxActive, 1, reason: '默认音频并发上限为 1');

    gates[tasks[1].key]!.complete();
    await futures[1];
    await flush();
    expect(started, [tasks[0].key, tasks[1].key, tasks[2].key]);
    gates[tasks[2].key]!.complete();
    await futures[2];
    await flush();

    expect(maxActive, 1);
    expect(queue.tasks, isEmpty, reason: '完成后从队列移除');
  });

  test('完成通知里同步入队同 key 新任务：旧任务收尾不删新任务', () async {
    final started = <String>[];
    final queue = DownloadQueue((task) async {
      started.add(task.key);
    });
    final first = audio('1');
    late DownloadTask second;
    late Future<void> secondDone;
    var reentered = false;
    first.changes.addListener(() {
      if (first.status == DownloadTaskStatus.completed && !reentered) {
        reentered = true;
        second = audio('1');
        secondDone = queue.enqueue(second);
      }
    });

    final firstDone = queue.enqueue(first);
    await firstDone;
    await secondDone;
    await flush();

    expect(started, [first.key, second.key]);
    expect(second.status, DownloadTaskStatus.completed);
    expect(queue.tasks, isEmpty);
  });

  test('同 key 去重：排队 / 运行中返回同一 future，不重复入队', () async {
    final gate = Completer<void>();
    final queue = DownloadQueue((task) => gate.future);
    final first = audio('1');
    final second = audio('1');

    final f1 = queue.enqueue(first);
    final f2 = queue.enqueue(second);
    expect(identical(f1, f2), isTrue);
    expect(queue.tasks, hasLength(1));
    expect(identical(queue.taskFor(first.key), first), isTrue);

    await flush();
    gate.complete();
    await f1;
    await flush();
    expect(queue.tasks, isEmpty);
  });

  test('取消排队任务：立即移出队列，等待方收到 cancelled', () async {
    final gate = Completer<void>();
    final queue = DownloadQueue((task) => gate.future);
    final running = audio('1');
    final queued = audio('2');
    final f1 = queue.enqueue(running);
    final f2 = queue.enqueue(queued);
    await flush();

    expect(queue.cancelQueued(queued.key), isTrue);
    await expectLater(
      f2,
      throwsA(
        predicate((e) => e is SourceFailure && e.kind == FailureKind.cancelled),
      ),
    );
    expect(queued.status, DownloadTaskStatus.cancelled);
    expect(queue.tasks.map((task) => task.key), [running.key]);
    expect(queue.cancelQueued(running.key), isFalse, reason: '运行中不归队列取消');

    gate.complete();
    await f1;
    await flush();
    expect(queue.tasks, isEmpty);
  });

  test('运行中取消：runner 抛 cancelled 后任务移除', () async {
    final gate = Completer<void>();
    final queue = DownloadQueue((task) => gate.future);
    final task = audio('1');
    final future = queue.enqueue(task);
    await flush();
    expect(queue.cancelQueued(task.key), isFalse);

    gate.completeError(
      const SourceFailure(
        kind: FailureKind.cancelled,
        message: '下载已取消',
        l10nKey: 'downloadCancelled',
      ),
    );
    await expectLater(
      future,
      throwsA(
        predicate((e) => e is SourceFailure && e.kind == FailureKind.cancelled),
      ),
    );
    await flush();
    expect(task.status, DownloadTaskStatus.cancelled);
    expect(queue.tasks, isEmpty, reason: '取消后不留失败项');
  });

  test('音频失败：任务保留供重试；同一对象重新入队后成功', () async {
    final attempts = <Completer<void>>[];
    var failFirst = true;
    final queue = DownloadQueue((task) async {
      final gate = Completer<void>();
      attempts.add(gate);
      await gate.future;
      if (failFirst) {
        failFirst = false;
        throw const SourceFailure(
          kind: FailureKind.network,
          message: 'HTTP 500',
          l10nKey: 'downloadFailed',
        );
      }
    });
    final task = audio('1');
    final first = queue.enqueue(task);
    await flush();
    attempts.last.complete();
    await expectLater(first, throwsA(isA<SourceFailure>()));
    await flush();

    expect(task.status, DownloadTaskStatus.failed);
    expect(task.failure?.kind, FailureKind.network);
    expect(queue.tasks.single, same(task));

    final retried = queue.enqueue(task);
    expect(task.status, DownloadTaskStatus.queued);
    expect(task.failure, isNull);
    await flush();
    expect(task.status, DownloadTaskStatus.running);
    attempts.last.complete();
    await retried;
    await flush();
    expect(task.status, DownloadTaskStatus.completed);
    expect(queue.tasks, isEmpty);
  });

  test('失败后同 key 新任务替换旧任务', () async {
    final attempts = <Completer<void>>[];
    var failFirst = true;
    final queue = DownloadQueue((task) async {
      final gate = Completer<void>();
      attempts.add(gate);
      await gate.future;
      if (failFirst) {
        failFirst = false;
        throw const SourceFailure(
          kind: FailureKind.network,
          message: 'HTTP 500',
        );
      }
    });
    final oldTask = audio('1');
    final first = queue.enqueue(oldTask);
    await flush();
    attempts.last.complete();
    await expectLater(first, throwsA(isA<SourceFailure>()));
    await flush();
    expect(queue.tasks.single, same(oldTask));

    final newTask = audio('1');
    final retried = queue.enqueue(newTask);
    expect(queue.tasks.single, same(newTask));
    expect(queue.taskFor(newTask.key), same(newTask));
    await flush();
    attempts.last.complete();
    await retried;
    await flush();
    expect(queue.tasks, isEmpty);
    expect(oldTask.status, DownloadTaskStatus.failed);
  });

  test('失败任务：可逐条移除', () async {
    final attempts = <Completer<void>>[];
    final queue = DownloadQueue((task) async {
      final gate = Completer<void>();
      attempts.add(gate);
      await gate.future;
      throw const SourceFailure(kind: FailureKind.network, message: 'HTTP 500');
    });
    final one = audio('1');
    final two = audio('2');
    final f1 = queue.enqueue(one);
    final f2 = queue.enqueue(two);
    await flush();
    attempts.last.complete();
    await expectLater(f1, throwsA(isA<SourceFailure>()));
    await flush();
    attempts.last.complete();
    await expectLater(f2, throwsA(isA<SourceFailure>()));
    await flush();
    expect(queue.tasks, hasLength(2));

    queue.dismiss(one.key);
    expect(queue.tasks.map((task) => task.key), [two.key]);
  });

  test('进度只通知任务自身，队列不在进度时通知', () async {
    final gate = Completer<void>();
    final queue = DownloadQueue((task) => gate.future);
    final task = audio('1');
    var queueNotifications = 0;
    var taskNotifications = 0;
    queue.changes.addListener(() => queueNotifications++);
    task.progressListenable.addListener(() => taskNotifications++);

    final future = queue.enqueue(task);
    await flush();
    final structural = queueNotifications;
    expect(task.status, DownloadTaskStatus.running);

    task.reportProgress(10, 100, nowMs: 1000);
    expect(task.progress.receivedBytes, 10);
    expect(taskNotifications, greaterThan(0));
    expect(queueNotifications, structural, reason: '进度不重建任务区');

    // 100ms 窗口内合并；100% 立即送达。
    final before = taskNotifications;
    task.reportProgress(20, 100, nowMs: 1040);
    expect(task.progress.receivedBytes, 10);
    expect(taskNotifications, before);
    task.reportProgress(100, 100, nowMs: 1050);
    expect(task.progress.receivedBytes, 100);
    expect(taskNotifications, before + 1);

    gate.complete();
    await future;
    await flush();
  });

  test(
    'dispose 让 running / queued future 以 cancelled 收尾，之后 enqueue 不启动',
    () async {
      final gate = Completer<void>();
      final started = <String>[];
      final queue = DownloadQueue((task) async {
        started.add(task.key);
        await gate.future;
      });
      final running = audio('1');
      final queued = audio('2');
      final runningFuture = queue.enqueue(running);
      final queuedFuture = queue.enqueue(queued);
      await flush();
      expect(running.status, DownloadTaskStatus.running);
      expect(queued.status, DownloadTaskStatus.queued);

      final runningExpectation = expectLater(
        runningFuture,
        throwsA(
          predicate(
            (e) => e is SourceFailure && e.kind == FailureKind.cancelled,
          ),
        ),
      );
      final queuedExpectation = expectLater(
        queuedFuture,
        throwsA(
          predicate(
            (e) => e is SourceFailure && e.kind == FailureKind.cancelled,
          ),
        ),
      );
      queue.dispose();
      queue.dispose(); // 幂等：不得二次 mark / dispose。
      await runningExpectation;
      await queuedExpectation;
      expect(running.status, DownloadTaskStatus.cancelled);
      expect(queued.status, DownloadTaskStatus.cancelled);

      final after = audio('3');
      expect(() => queue.enqueue(after), throwsStateError);
      gate.complete();
      await flush();
      expect(started, [running.key], reason: 'dispose 后 enqueue 不启动 worker');
      expect(after.status, DownloadTaskStatus.queued);
    },
  );

  test('dispose 后恢复的 runner 不再通知队列', () async {
    final gate = Completer<void>();
    final queue = DownloadQueue((task) => gate.future);
    var notifications = 0;
    queue.changes.addListener(() => notifications++);
    final task = audio('1');
    final future = queue.enqueue(task);
    final expectation = expectLater(
      future,
      throwsA(
        predicate((e) => e is SourceFailure && e.kind == FailureKind.cancelled),
      ),
    );
    await flush();
    final before = notifications;

    queue.dispose();
    await expectation;
    gate.complete();
    await flush();

    expect(notifications, before);
  });

  test('非 audio 任务失败自动移除（失败由调用方提示）', () async {
    final queue = DownloadQueue((task) async {
      throw const SourceFailure(
        kind: FailureKind.unsupported,
        message: '未找到歌词',
        l10nKey: 'downloadNoLyrics',
      );
    });
    final task = DownloadTask(
      track: track('1'),
      kind: DownloadTaskKind.lyrics,
      quality: '',
    );
    final future = queue.enqueue(task);
    await expectLater(future, throwsA(isA<SourceFailure>()));
    await flush();

    expect(task.status, DownloadTaskStatus.failed);
    expect(queue.tasks, isEmpty);
    expect(queue.taskFor(task.key), isNull);
  });

  DownloadTask part(String id, DownloadTaskKind kind) =>
      DownloadTask(track: track(id), kind: kind, quality: '');

  test('有界并发：音频与分项分 lane 各受上限约束', () async {
    final gates = <String, Completer<void>>{};
    final started = <String>[];
    var activeAudio = 0;
    var activeParts = 0;
    var maxAudio = 0;
    var maxParts = 0;
    final queue = DownloadQueue(
      (task) async {
        started.add(task.key);
        if (task.kind == DownloadTaskKind.audio) {
          activeAudio++;
          if (activeAudio > maxAudio) maxAudio = activeAudio;
        } else {
          activeParts++;
          if (activeParts > maxParts) maxParts = activeParts;
        }
        final gate = gates[task.key] = Completer<void>();
        await gate.future;
        if (task.kind == DownloadTaskKind.audio) {
          activeAudio--;
        } else {
          activeParts--;
        }
      },
      config: const DownloadConcurrencyConfig(
        audioConcurrency: 2,
        partConcurrency: 2,
      ),
    );
    addTearDown(queue.dispose);

    final audios = [audio('1'), audio('2'), audio('3')];
    final futures = [for (final task in audios) queue.enqueue(task)];
    await flush();
    expect(started, [audios[0].key, audios[1].key]);
    expect(
      [for (final task in audios) task.status],
      [
        DownloadTaskStatus.running,
        DownloadTaskStatus.running,
        DownloadTaskStatus.queued,
      ],
    );
    gates[audios[0].key]!.complete();
    await futures[0];
    await flush();
    expect(started, [audios[0].key, audios[1].key, audios[2].key]);
    expect(maxAudio, 2);
    gates[audios[1].key]!.complete();
    gates[audios[2].key]!.complete();
    await Future.wait(futures.skip(1));
    await flush();
    expect(activeAudio, 0);

    final parts = [
      part('4', DownloadTaskKind.lyrics),
      part('5', DownloadTaskKind.cover),
      part('6', DownloadTaskKind.lyrics),
    ];
    final partFutures = [for (final task in parts) queue.enqueue(task)];
    await flush();
    expect(partFutures, hasLength(3));
    expect(
      [for (final task in parts) task.status],
      [
        DownloadTaskStatus.running,
        DownloadTaskStatus.running,
        DownloadTaskStatus.queued,
      ],
    );
    expect(maxParts, 2);
    gates[parts[0].key]!.complete();
    await partFutures[0];
    await flush();
    expect(parts[2].status, DownloadTaskStatus.running);
    gates[parts[1].key]!.complete();
    gates[parts[2].key]!.complete();
    await Future.wait(partFutures.skip(1));
    expect(activeParts, 0);
    expect(queue.tasks, isEmpty);
  });

  test('分项可与长音频并行、同曲目资源互斥且不被冲突队首阻塞', () async {
    final gates = <String, Completer<void>>{};
    final activeResources = <String, int>{};
    var maxPerResource = 0;
    final started = <String>[];
    final queue = DownloadQueue((task) async {
      final resource = task.track.id.uri;
      final count = (activeResources[resource] ?? 0) + 1;
      activeResources[resource] = count;
      if (count > maxPerResource) maxPerResource = count;
      started.add(task.key);
      final gate = gates[task.key] = Completer<void>();
      await gate.future;
      activeResources[resource] = activeResources[resource]! - 1;
    });
    addTearDown(queue.dispose);

    final longAudio = audio('1');
    final audioFuture = queue.enqueue(longAudio);
    await flush();
    expect(longAudio.status, DownloadTaskStatus.running);

    final sameLyrics = part('1', DownloadTaskKind.lyrics);
    final sameCover = part('1', DownloadTaskKind.cover);
    final otherLyrics = part('2', DownloadTaskKind.lyrics);
    final otherCover = part('3', DownloadTaskKind.cover);
    final futures = [
      queue.enqueue(sameLyrics),
      queue.enqueue(sameCover),
      queue.enqueue(otherLyrics),
      queue.enqueue(otherCover),
    ];
    await flush();
    expect(started, [
      longAudio.key,
      otherLyrics.key,
      otherCover.key,
    ], reason: '同曲目冲突的队首不阻塞其它分项');
    expect(sameLyrics.status, DownloadTaskStatus.queued);
    expect(sameCover.status, DownloadTaskStatus.queued);
    expect(otherLyrics.status, DownloadTaskStatus.running);
    expect(otherCover.status, DownloadTaskStatus.running);
    expect(maxPerResource, 1);

    gates[otherLyrics.key]!.complete();
    gates[otherCover.key]!.complete();
    await Future.wait(futures.skip(2));
    await flush();
    expect(sameLyrics.status, DownloadTaskStatus.queued);

    gates[longAudio.key]!.complete();
    await audioFuture;
    await flush();
    expect(sameLyrics.status, DownloadTaskStatus.running);
    expect(sameCover.status, DownloadTaskStatus.queued, reason: '同曲目互斥');
    expect(maxPerResource, 1);

    gates[sameLyrics.key]!.complete();
    await futures[0];
    await flush();
    expect(sameCover.status, DownloadTaskStatus.running);
    gates[sameCover.key]!.complete();
    await futures[1];
    expect(maxPerResource, 1);
    expect(queue.tasks, isEmpty);
  });

  test('并发运行中取消：取消任务移除，空出的槽位启动后续任务', () async {
    final gates = <String, Completer<void>>{};
    final queue = DownloadQueue((task) async {
      final gate = gates[task.key] = Completer<void>();
      await gate.future;
    }, config: const DownloadConcurrencyConfig(audioConcurrency: 2));
    addTearDown(queue.dispose);
    final first = audio('1');
    final second = audio('2');
    final third = audio('3');
    final f1 = queue.enqueue(first);
    final f2 = queue.enqueue(second);
    final f3 = queue.enqueue(third);
    await flush();
    expect(first.status, DownloadTaskStatus.running);
    expect(second.status, DownloadTaskStatus.running);
    expect(third.status, DownloadTaskStatus.queued);

    final e1 = expectLater(
      f1,
      throwsA(
        predicate((e) => e is SourceFailure && e.kind == FailureKind.cancelled),
      ),
    );
    gates[first.key]!.completeError(
      const SourceFailure(
        kind: FailureKind.cancelled,
        message: '下载已取消',
        l10nKey: 'downloadCancelled',
      ),
    );
    await e1;
    await flush();
    expect(first.status, DownloadTaskStatus.cancelled);
    expect(third.status, DownloadTaskStatus.running);
    gates[second.key]!.complete();
    gates[third.key]!.complete();
    await Future.wait([f2, f3]);
    expect(queue.tasks, isEmpty);
  });

  test('恢复暂停任务：不自动启动，重置入队后运行并清理持久化行', () async {
    final gate = Completer<void>();
    final started = <String>[];
    final store = InMemoryDownloadTaskStore();
    final queue = DownloadQueue((task) async {
      started.add(task.key);
      await gate.future;
    }, taskStore: store);
    addTearDown(queue.dispose);

    final task = audio('1');
    queue.restorePaused([task]);
    await flush();
    expect(started, isEmpty);
    expect(task.status, DownloadTaskStatus.paused);
    expect(task.isActive, isFalse);
    expect(queue.taskGroups.paused.single, same(task));
    await queue.pendingPersistence;
    expect(
      store.rows[task.key]!.status,
      DownloadTaskIntentStatus.paused,
      reason: '恢复态持久化为 paused',
    );

    final future = queue.enqueue(task);
    expect(task.status, DownloadTaskStatus.queued);
    await flush();
    expect(started, [task.key]);
    expect(task.status, DownloadTaskStatus.running);
    gate.complete();
    await future;
    await queue.pendingPersistence;
    expect(task.status, DownloadTaskStatus.completed);
    expect(store.rows, isEmpty);
  });

  test('暂停任务移除：移出 paused 分组并删除持久化行', () async {
    final store = InMemoryDownloadTaskStore();
    final queue = DownloadQueue((task) async {}, taskStore: store);
    addTearDown(queue.dispose);
    final task = audio('1');
    queue.restorePaused([task]);
    await queue.pendingPersistence;
    expect(store.rows, contains(task.key));

    queue.dismiss(task.key);
    await queue.pendingPersistence;
    expect(queue.tasks, isEmpty);
    expect(queue.taskGroups.paused, isEmpty);
    expect(store.rows, isEmpty);
  });

  test('任务意图生命周期：queued→running→failed 持久化，取消 / 完成删行', () async {
    final store = InMemoryDownloadTaskStore();
    final gates = <String, Completer<void>>{};
    var failFirst = true;
    final queue = DownloadQueue((task) async {
      final gate = gates[task.key] = Completer<void>();
      await gate.future;
      if (task.key == 'kw:1' && failFirst) {
        failFirst = false;
        throw const SourceFailure(
          kind: FailureKind.network,
          message: 'HTTP 500',
        );
      }
    }, taskStore: store);
    addTearDown(queue.dispose);

    final running = audio('1');
    final queued = audio('2');
    final f1 = queue.enqueue(running);
    final f2 = queue.enqueue(queued);
    await flush();
    await queue.pendingPersistence;
    expect(store.rows[running.key]!.status, DownloadTaskIntentStatus.running);
    expect(store.rows[queued.key]!.status, DownloadTaskIntentStatus.queued);

    final cancelled = expectLater(
      f2,
      throwsA(
        predicate((e) => e is SourceFailure && e.kind == FailureKind.cancelled),
      ),
    );
    expect(queue.cancelQueued(queued.key), isTrue);
    await cancelled;
    await queue.pendingPersistence;
    expect(store.rows.containsKey(queued.key), isFalse);

    final failed = expectLater(
      f1,
      throwsA(
        predicate((e) => e is SourceFailure && e.kind == FailureKind.network),
      ),
    );
    gates[running.key]!.complete();
    await failed;
    await queue.pendingPersistence;
    expect(running.status, DownloadTaskStatus.failed);
    expect(store.rows[running.key]!.status, DownloadTaskIntentStatus.failed);

    final retried = queue.enqueue(running);
    await flush();
    await queue.pendingPersistence;
    expect(running.status, DownloadTaskStatus.running);
    expect(store.rows[running.key]!.status, DownloadTaskIntentStatus.running);
    gates[running.key]!.complete();
    await retried;
    await queue.pendingPersistence;
    expect(running.status, DownloadTaskStatus.completed);
    expect(store.rows, isEmpty);
  });

  test('持久化写失败不阻断下载', () async {
    final store = InMemoryDownloadTaskStore(failWrites: true);
    final queue = DownloadQueue((task) async {}, taskStore: store);
    addTearDown(queue.dispose);
    final task = audio('1');
    await queue.enqueue(task);
    await queue.pendingPersistence;
    expect(task.status, DownloadTaskStatus.completed);
    expect(queue.tasks, isEmpty);
  });
}

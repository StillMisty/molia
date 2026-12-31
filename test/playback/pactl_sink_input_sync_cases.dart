import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molia/playback/pactl_output_watcher.dart';
import 'package:molia/playback/pactl_process.dart';
import 'package:molia/playback/pactl_sink_input_sync.dart';
import 'package:molia/playback/pactl_sink_input_watcher.dart';
import 'package:molia/playback/pactl_sink_inputs.dart';
import 'package:molia/playback/pactl_subscribe_source.dart';

String _sinkInputOutput({
  required int id,
  double volume = 1.0,
  bool muted = false,
  int pid = 4242,
}) {
  final raw = pactlVolumeToRaw(volume);
  return 'Sink Input #$id\n'
      '\tMute: ${muted ? 'yes' : 'no'}\n'
      '\tVolume: mono: $raw / 100% / 0.00 dB\n'
      '\tProperties:\n'
      '\t\tapplication.process.id = "$pid"\n';
}

Future<void> _waitUntil(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 2),
}) async {
  final watch = Stopwatch()..start();
  while (!predicate()) {
    if (watch.elapsed > timeout) {
      fail('等待条件超时（${watch.elapsed.inMilliseconds}ms）');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

class _FakePactlProcess implements PactlProcess {
  _FakePactlProcess({this.exitOnSigterm = true});

  final bool exitOnSigterm;
  final StreamController<List<int>> _stdout =
      StreamController<List<int>>.broadcast(sync: true);
  final StreamController<List<int>> _stderr =
      StreamController<List<int>>.broadcast(sync: true);
  final Completer<int> _exit = Completer<int>();
  final List<ProcessSignal> killSignals = [];

  @override
  Stream<List<int>> get stdout => _stdout.stream;

  @override
  Stream<List<int>> get stderr => _stderr.stream;

  @override
  Future<int> get exitCode => _exit.future;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killSignals.add(signal);
    if (signal == ProcessSignal.sigterm && !exitOnSigterm) return true;
    if (!_exit.isCompleted) _exit.complete(-1);
    return true;
  }

  void sendLine(String line) {
    if (!_stdout.isClosed) _stdout.add(utf8.encode('$line\n'));
  }

  void exit([int code = 0]) {
    if (!_exit.isCompleted) _exit.complete(code);
  }
}

class _SubscribeHarness {
  _SubscribeHarness({List<Duration>? reconnectDelays}) {
    source = PactlSubscribeSource(
      executable: 'pactl',
      reconnectDelays:
          reconnectDelays ??
          const [
            Duration(milliseconds: 50),
            Duration(milliseconds: 100),
            Duration(milliseconds: 200),
          ],
      processStarter: (executable, arguments, environment) async {
        final process = _FakePactlProcess();
        processes.add(process);
        return process;
      },
    );
  }

  late final PactlSubscribeSource source;
  final List<_FakePactlProcess> processes = [];
}

void main() {
  group('PactlSinkInputSyncModel 边界决策', () {
    test('已挂接新增 / 替换 sink-input 标 reattach，首次挂接不标', () {
      final model = PactlSinkInputSyncModel(processId: 1234);
      model.updateTarget(volume: 0.4, muted: true);
      final first = model.applyInputs([
        const PactlSinkInput(
          id: 42,
          volume: 1.0,
          muted: false,
          processId: 1234,
        ),
      ]);
      expect(first.attachedChanged, isTrue);
      expect(first.reattach, isFalse);
      expect(model.pendingWrite, isTrue);
      expect(model.markWriteStarted(), isTrue);
      model.markWriteFinished();

      final added = model.applyInputs([
        const PactlSinkInput(id: 42, volume: 0.4, muted: true, processId: 1234),
        const PactlSinkInput(
          id: 43,
          volume: 1.0,
          muted: false,
          processId: 1234,
        ),
      ]);
      expect(added.attachedChanged, isNull);
      expect(added.reattach, isTrue);
      expect(added.external, isNull);
      expect(model.pendingWrite, isTrue);
    });

    test('写入失败恢复 pendingWrite，成功后清掉', () {
      final model = PactlSinkInputSyncModel(processId: 1234);
      model.updateTarget(volume: 0.4, muted: false);
      model.applyInputs([
        const PactlSinkInput(
          id: 42,
          volume: 1.0,
          muted: false,
          processId: 1234,
        ),
      ]);
      expect(model.markWriteStarted(), isTrue);
      expect(model.pendingWrite, isFalse);
      model.markWriteFinished(succeeded: false);
      expect(model.pendingWrite, isTrue, reason: '写入失败不能清除待写目标');

      expect(model.markWriteStarted(), isTrue);
      model.markWriteFinished();
      expect(model.pendingWrite, isFalse);
    });

    test('同 pid 多条流数值不一致时固定取最小 id，不来回翻转', () {
      final model = PactlSinkInputSyncModel(processId: 1234);
      model.updateTarget(volume: 0.4, muted: false);
      model.applyInputs([
        const PactlSinkInput(
          id: 42,
          volume: 0.4,
          muted: false,
          processId: 1234,
        ),
        const PactlSinkInput(
          id: 43,
          volume: 0.4,
          muted: false,
          processId: 1234,
        ),
      ]);
      expect(model.markWriteStarted(), isTrue);
      model.markWriteFinished();

      final inconsistent = model.applyInputs([
        const PactlSinkInput(
          id: 42,
          volume: 0.4,
          muted: false,
          processId: 1234,
        ),
        const PactlSinkInput(
          id: 43,
          volume: 0.7,
          muted: false,
          processId: 1234,
        ),
      ]);
      expect(inconsistent.external, isNull);
      expect(model.targetVolume, 0.4);

      final repeat = model.applyInputs([
        const PactlSinkInput(
          id: 42,
          volume: 0.4,
          muted: false,
          processId: 1234,
        ),
        const PactlSinkInput(
          id: 43,
          volume: 0.9,
          muted: false,
          processId: 1234,
        ),
      ]);
      expect(repeat.external, isNull);
      expect(model.targetVolume, 0.4, reason: '不能跟随非代表流来回翻转');

      final canonicalChanged = model.applyInputs([
        const PactlSinkInput(
          id: 42,
          volume: 0.6,
          muted: false,
          processId: 1234,
        ),
        const PactlSinkInput(
          id: 43,
          volume: 0.9,
          muted: false,
          processId: 1234,
        ),
      ]);
      expect(canonicalChanged.external, (volume: 0.6, muted: false));
      expect(model.targetVolume, 0.6);
    });
  });

  group('PactlSinkInputWatcher 写入 / 刷新可靠性', () {
    test('新 sink-input 首轮写入跳过防抖；已挂接新增输入先回退再重挂', () async {
      final source = PactlSubscribeSource();
      addTearDown(source.dispose);
      final attached = <bool>[];
      final writes = <List<String>>[];
      var snapshot = _sinkInputOutput(id: 42);
      final watcher = PactlSinkInputWatcher(
        source: source,
        processId: 4242,
        onAttachedChanged: attached.add,
        onExternalVolume: (_, _) {},
        listRunner: (_) async => ProcessResult(0, 0, snapshot, ''),
        writeRunner: (arguments) async {
          writes.add(List.of(arguments));
          return 0;
        },
        refreshDebounce: const Duration(milliseconds: 1),
        writeDebounce: const Duration(seconds: 10),
      );
      addTearDown(watcher.dispose);
      await watcher.setTargetVolume(0.4);
      await watcher.setTargetMuted(true);
      await watcher.start();
      expect(watcher.attached, isTrue);
      await _waitUntil(() => writes.length >= 2);
      expect(attached, [true]);
      expect(writes.take(2), [
        ['set-sink-input-volume', '42', '${pactlVolumeToRaw(0.4)}'],
        ['set-sink-input-mute', '42', '1'],
      ]);

      writes.clear();
      final beforeAttachCount = attached.length;
      snapshot = _sinkInputOutput(id: 43);
      await watcher.refreshNow();
      await _waitUntil(
        () =>
            writes.length >= 2 &&
            attached.length >= beforeAttachCount + 2 &&
            watcher.attached,
      );
      expect(attached.sublist(beforeAttachCount), [false, true]);
      expect(writes.take(2), [
        ['set-sink-input-volume', '43', '${pactlVolumeToRaw(0.4)}'],
        ['set-sink-input-mute', '43', '1'],
      ]);
    });

    test('音量成功但 mute 失败保留 pending 并重试，最终成功才继续', () async {
      final source = PactlSubscribeSource();
      addTearDown(source.dispose);
      final results = <int>[0, 1, 0, 0];
      final writes = <List<String>>[];
      final attached = <bool>[];
      final watcher = PactlSinkInputWatcher(
        source: source,
        processId: 4242,
        onAttachedChanged: attached.add,
        onExternalVolume: (_, _) {},
        listRunner: (_) async =>
            ProcessResult(0, 0, _sinkInputOutput(id: 42), ''),
        writeRunner: (arguments) async {
          writes.add(List.of(arguments));
          return results.isEmpty ? 0 : results.removeAt(0);
        },
        writeDebounce: const Duration(milliseconds: 1),
      );
      addTearDown(watcher.dispose);
      await watcher.setTargetVolume(0.4);
      await watcher.setTargetMuted(true);
      await watcher.start();
      await _waitUntil(() => writes.length >= 4);
      expect(attached, [true]);
      expect(writes.take(4), [
        ['set-sink-input-volume', '42', '${pactlVolumeToRaw(0.4)}'],
        ['set-sink-input-mute', '42', '1'],
        ['set-sink-input-volume', '42', '${pactlVolumeToRaw(0.4)}'],
        ['set-sink-input-mute', '42', '1'],
      ]);

      await watcher.setTargetVolume(0.6);
      expect(writes.length, 6);
      expect(writes.last, ['set-sink-input-mute', '42', '1']);
      expect(writes[4], [
        'set-sink-input-volume',
        '42',
        '${pactlVolumeToRaw(0.6)}',
      ]);
    });

    test('连续写入失败达到阈值断开挂接并回退', () async {
      final source = PactlSubscribeSource();
      addTearDown(source.dispose);
      final writes = <List<String>>[];
      final attached = <bool>[];
      final watcher = PactlSinkInputWatcher(
        source: source,
        processId: 4242,
        onAttachedChanged: attached.add,
        onExternalVolume: (_, _) {},
        listRunner: (_) async =>
            ProcessResult(0, 0, _sinkInputOutput(id: 42), ''),
        writeRunner: (arguments) async {
          writes.add(List.of(arguments));
          return arguments.first == 'set-sink-input-volume' ? 0 : 1;
        },
        writeDebounce: const Duration(milliseconds: 1),
        maxWriteFailures: 2,
      );
      addTearDown(watcher.dispose);
      await watcher.setTargetVolume(0.4);
      await watcher.setTargetMuted(true);
      await watcher.start();
      await _waitUntil(() => attached.contains(false));
      expect(watcher.attached, isFalse);
      expect(attached, [true, false]);
      expect(
        writes.where((call) => call.first == 'set-sink-input-mute').length,
        2,
      );
      final countAfterDetach = writes.length;
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(writes.length, countAfterDetach, reason: '断开后不再重试写入');
    });

    test('订阅终止作废在途 / 排队刷新并禁止重挂，重连后补快照恢复', () async {
      final harness = _SubscribeHarness(
        reconnectDelays: const [Duration(milliseconds: 100)],
      );
      addTearDown(harness.source.dispose);
      var snapshot = _sinkInputOutput(id: 42);
      Completer<ProcessResult>? gate;
      var listCalls = 0;
      final attached = <bool>[];
      final watcher = PactlSinkInputWatcher(
        source: harness.source,
        processId: 4242,
        onAttachedChanged: attached.add,
        onExternalVolume: (_, _) {},
        listRunner: (_) {
          listCalls++;
          final pending = gate;
          if (pending != null) return pending.future;
          return Future.value(ProcessResult(0, 0, snapshot, ''));
        },
        writeRunner: (_) async => 0,
        refreshDebounce: const Duration(milliseconds: 1),
        writeDebounce: const Duration(milliseconds: 1),
      );
      addTearDown(watcher.dispose);
      await watcher.setTargetVolume(0.4);
      await watcher.start();
      expect(watcher.attached, isTrue);
      expect(attached, [true]);

      await harness.source.start();
      await _waitUntil(() => listCalls >= 2);
      await Future<void>.delayed(const Duration(milliseconds: 10));

      final inFlight = Completer<ProcessResult>();
      gate = inFlight;
      final callsBefore = listCalls;
      unawaited(watcher.refreshNow());
      await _waitUntil(() => listCalls >= callsBefore + 1);

      harness.processes.first.exit(1);
      await _waitUntil(() => attached.length >= 2 && !attached.last);
      expect(watcher.attached, isFalse);

      gate = null;
      inFlight.complete(ProcessResult(0, 0, snapshot, ''));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(watcher.attached, isFalse, reason: '在途旧结果不能重新挂接');

      final callsWhileTerminated = listCalls;
      await watcher.refreshNow();
      expect(listCalls, callsWhileTerminated, reason: '重连前禁止刷新重新挂接');

      await _waitUntil(() => harness.processes.length >= 2);
      await _waitUntil(() => watcher.attached);
      expect(attached, [true, false, true]);
    });

    test('订阅启动后补 refresh，关闭初始快照与订阅之间的丢事件窗口', () async {
      final harness = _SubscribeHarness();
      addTearDown(harness.source.dispose);
      var snapshot = '';
      final attached = <bool>[];
      final watcher = PactlSinkInputWatcher(
        source: harness.source,
        processId: 4242,
        onAttachedChanged: attached.add,
        onExternalVolume: (_, _) {},
        listRunner: (_) async => ProcessResult(0, 0, snapshot, ''),
        writeRunner: (_) async => 0,
      );
      addTearDown(watcher.dispose);
      await watcher.start();
      expect(watcher.attached, isFalse);
      snapshot = _sinkInputOutput(id: 42);
      await harness.source.start();
      await _waitUntil(() => watcher.attached);
      expect(attached, [true]);
    });

    test('查询超时不阻塞首次快照，超时后保留状态并可再次刷新', () async {
      final source = PactlSubscribeSource();
      addTearDown(source.dispose);
      final never = Completer<ProcessResult>();
      var hang = true;
      final watcher = PactlSinkInputWatcher(
        source: source,
        processId: 4242,
        onAttachedChanged: (_) {},
        onExternalVolume: (_, _) {},
        listRunner: (_) => hang
            ? never.future
            : Future.value(ProcessResult(0, 0, _sinkInputOutput(id: 42), '')),
        writeRunner: (_) async => 0,
        processTimeout: const Duration(milliseconds: 30),
      );
      addTearDown(watcher.dispose);
      final watch = Stopwatch()..start();
      await watcher.start();
      expect(watch.elapsed, lessThan(const Duration(seconds: 1)));
      expect(watcher.attached, isFalse);
      hang = false;
      never.complete(ProcessResult(0, 0, '', ''));
      await watcher.refreshNow();
      expect(watcher.attached, isTrue);
    });

    test('写入 flush 超时完成等待方并断开回退播放器音量', () async {
      final source = PactlSubscribeSource();
      addTearDown(source.dispose);
      final never = Completer<int>();
      final attached = <bool>[];
      final watcher = PactlSinkInputWatcher(
        source: source,
        processId: 4242,
        onAttachedChanged: attached.add,
        onExternalVolume: (_, _) {},
        listRunner: (_) async =>
            ProcessResult(0, 0, _sinkInputOutput(id: 42), ''),
        writeRunner: (_) => never.future,
        writeDebounce: const Duration(milliseconds: 1),
        processTimeout: const Duration(seconds: 5),
        flushTimeout: const Duration(milliseconds: 40),
      );
      addTearDown(watcher.dispose);
      await watcher.setTargetVolume(0.4);
      await watcher.start();
      final watch = Stopwatch()..start();
      final ok = await watcher.setTargetVolume(0.3);
      expect(watch.elapsed, lessThan(const Duration(seconds: 1)));
      expect(ok, isFalse);
      expect(watcher.attached, isFalse);
      expect(attached, [true, false]);
      never.complete(1);
      await Future<void>.delayed(const Duration(milliseconds: 10));
    });

    test('写入子进程超时被 kill；dispose 升级 SIGKILL', () async {
      final source = PactlSubscribeSource();
      addTearDown(source.dispose);
      final process = _FakePactlProcess(exitOnSigterm: false);
      var spawned = false;
      final watcher = PactlSinkInputWatcher(
        source: source,
        processId: 4242,
        onAttachedChanged: (_) {},
        onExternalVolume: (_, _) {},
        listRunner: (_) async =>
            ProcessResult(0, 0, _sinkInputOutput(id: 42), ''),
        processStarter: (_, _, _) async {
          spawned = true;
          return process;
        },
        writeDebounce: const Duration(milliseconds: 1),
        processTimeout: const Duration(seconds: 5),
      );
      await watcher.setTargetVolume(0.4);
      await watcher.start();
      await _waitUntil(() => spawned);
      await watcher.dispose();
      expect(process.killSignals.first, ProcessSignal.sigterm);
      expect(process.killSignals, contains(ProcessSignal.sigkill));
    });

    test('回调异常被隔离，_runRefresh 不会永久停摆', () async {
      final source = PactlSubscribeSource();
      addTearDown(source.dispose);
      var snapshot = _sinkInputOutput(id: 42);
      var failAttached = true;
      var failExternal = true;
      final writes = <List<String>>[];
      final external = <({double volume, bool muted})>[];
      final watcher = PactlSinkInputWatcher(
        source: source,
        processId: 4242,
        onAttachedChanged: (attached) {
          if (failAttached) throw StateError('attached callback');
        },
        onExternalVolume: (volume, muted) {
          if (failExternal) throw StateError('external callback');
          external.add((volume: volume, muted: muted));
        },
        listRunner: (_) async => ProcessResult(0, 0, snapshot, ''),
        writeRunner: (arguments) async {
          writes.add(List.of(arguments));
          return 0;
        },
        writeDebounce: const Duration(milliseconds: 1),
      );
      addTearDown(watcher.dispose);
      await watcher.setTargetVolume(0.4);
      await watcher.start();
      await _waitUntil(() => writes.length >= 2);
      expect(watcher.attached, isTrue);

      failAttached = false;
      failExternal = false;
      snapshot = _sinkInputOutput(id: 42, volume: 0.7, muted: true);
      await watcher.refreshNow();
      expect(external, hasLength(1));
      expect(external.single.volume, closeTo(0.7, 1e-4));
      expect(external.single.muted, isTrue);

      failExternal = true;
      snapshot = _sinkInputOutput(id: 42, volume: 0.6, muted: false);
      await watcher.refreshNow();
      expect(external, hasLength(1), reason: '外部回调异常被隔离');

      failExternal = false;
      snapshot = _sinkInputOutput(id: 42, volume: 0.5, muted: false);
      await watcher.refreshNow();
      expect(external.last.volume, closeTo(0.5, 1e-4));
      expect(external.last.muted, isFalse);
      expect(watcher.attached, isTrue);
    });
  });

  group('PactlSubscribeSource 退避重连', () {
    test('按 1s/2s/5s 上限重连，有效事件重置退避，dispose 清理定时器', () {
      final harness = _SubscribeHarness(
        reconnectDelays: const [
          Duration(seconds: 1),
          Duration(seconds: 2),
          Duration(seconds: 5),
        ],
      );
      fakeAsync((async) {
        unawaited(harness.source.start());
        async.flushMicrotasks();
        expect(harness.processes, hasLength(1));

        harness.processes[0].exit(1);
        async.flushMicrotasks();
        async.elapse(const Duration(milliseconds: 999));
        expect(harness.processes, hasLength(1));
        async.elapse(const Duration(milliseconds: 1));
        async.flushMicrotasks();
        expect(harness.processes, hasLength(2));

        harness.processes[1].exit(1);
        async.flushMicrotasks();
        async.elapse(const Duration(milliseconds: 1999));
        expect(harness.processes, hasLength(2));
        async.elapse(const Duration(milliseconds: 1));
        async.flushMicrotasks();
        expect(harness.processes, hasLength(3));

        harness.processes[2].exit(1);
        async.flushMicrotasks();
        async.elapse(const Duration(milliseconds: 4999));
        expect(harness.processes, hasLength(3));
        async.elapse(const Duration(milliseconds: 1));
        async.flushMicrotasks();
        expect(harness.processes, hasLength(4));

        harness.processes[3].sendLine("Event 'change' on server");
        async.flushMicrotasks();
        harness.processes[3].exit(1);
        async.flushMicrotasks();
        async.elapse(const Duration(milliseconds: 999));
        expect(harness.processes, hasLength(4));
        async.elapse(const Duration(milliseconds: 1));
        async.flushMicrotasks();
        expect(harness.processes, hasLength(5));

        harness.processes[4].exit(1);
        async.flushMicrotasks();
        unawaited(harness.source.dispose());
        async.flushMicrotasks();
        async.elapse(const Duration(seconds: 10));
        async.flushMicrotasks();
        expect(harness.processes, hasLength(5), reason: 'dispose 后定时器必须清理');
      });
    });
  });

  group('PactlOutputWatcher 超时与补快照', () {
    test('订阅启动 / 重连后补 refresh', () async {
      final harness = _SubscribeHarness(
        reconnectDelays: const [Duration(milliseconds: 10)],
      );
      addTearDown(harness.source.dispose);
      var commandCalls = 0;
      final watcher = PactlOutputWatcher(
        source: harness.source,
        onOutputLost: () {},
        commandRunner: (arguments) async {
          commandCalls++;
          if (arguments.first == 'list') {
            return ProcessResult(0, 0, '1\talsa_output.speakers\n', '');
          }
          if (arguments.first == 'get-default-sink') {
            return ProcessResult(0, 0, 'alsa_output.speakers\n', '');
          }
          return ProcessResult(0, 1, '', '');
        },
      );
      addTearDown(watcher.dispose);
      await watcher.start();
      final afterInitial = commandCalls;
      await harness.source.start();
      await _waitUntil(() => commandCalls > afterInitial);
      final afterConnected = commandCalls;

      harness.processes[0].exit(1);
      await _waitUntil(() => harness.processes.length >= 2);
      await _waitUntil(() => commandCalls > afterConnected);
    });

    test('查询超时不阻塞启动', () async {
      final harness = _SubscribeHarness();
      addTearDown(harness.source.dispose);
      final never = Completer<ProcessResult>();
      final watcher = PactlOutputWatcher(
        source: harness.source,
        onOutputLost: () {},
        commandRunner: (_) => never.future,
        commandTimeout: const Duration(milliseconds: 30),
      );
      addTearDown(watcher.dispose);
      final watch = Stopwatch()..start();
      await watcher.start();
      expect(watch.elapsed, lessThan(const Duration(seconds: 1)));
      never.complete(ProcessResult(0, 0, '', ''));
    });
  });
}

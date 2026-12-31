import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molia/playback/desktop_audio_output_port_io.dart';
import 'package:molia/playback/pactl_sink_events.dart';
import 'package:molia/playback/pactl_sink_input_sync.dart';
import 'package:molia/playback/pactl_sink_input_watcher.dart';
import 'package:molia/playback/pactl_sink_inputs.dart';
import 'package:molia/playback/pactl_sink_tracker.dart';
import 'package:molia/playback/pactl_subscribe_source.dart';
import 'package:molia/playback/platform_audio_port.dart';

/// 桌面输出监听的两块可测逻辑：`pactl` 行解析（纯函数）与平台通道端口
/// （假 MethodChannel，不碰真实原生）。ADR-0036。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('pactl subscribe 行解析', () {
    test('remove sink 是输出丢失候选', () {
      final event = parsePactlEvent("Event 'remove' on sink #42");
      expect(event, isNotNull);
      expect(event!.kind, PactlEventKind.removed);
      expect(event.facility, 'sink');
      expect(event.id, 42);
      expect(event.isSinkRemoved, isTrue);
    });

    test('remove source / sink-input 不是输出丢失', () {
      for (final line in [
        "Event 'remove' on source #7",
        "Event 'remove' on sink-input #9",
        "Event 'remove' on source-output #11",
      ]) {
        final event = parsePactlEvent(line);
        expect(event, isNotNull, reason: line);
        expect(event!.isSinkRemoved, isFalse, reason: line);
      }
    });

    test('new / change 只表示设备或默认值变化', () {
      final event = parsePactlEvent("Event 'change' on server");
      expect(event!.kind, PactlEventKind.changed);
      expect(event.facility, 'server');
      expect(event.id, isNull);
      expect(event.isSinkRemoved, isFalse);
      expect(
        parsePactlEvent("Event 'new' on sink #3")!.kind,
        PactlEventKind.added,
      );
    });

    test('未知事件名 / 未知对象类型不抛异常', () {
      expect(
        parsePactlEvent("Event 'move' on sink #1")!.kind,
        PactlEventKind.unknown,
      );
      expect(parsePactlEvent("Event 'change' on card #2")!.facility, 'card');
    });

    test('CRLF、额外空白与空行', () {
      expect(parsePactlEvent("Event 'remove' on sink #5\r")!.id, 5);
      expect(parsePactlEvent("  Event  'change'   on   sink   #6  ")!.id, 6);
      expect(parsePactlEvent(''), isNull);
      expect(parsePactlEvent('   '), isNull);
    });

    test('损坏行返回 null', () {
      for (final line in [
        'garbage',
        "Event '' on sink #1",
        "Event 'remove' on",
        "Event 'remove' sink #1",
        "Event 'remove' on sink #",
        "Event 'remove' on sink #999999999999999999999999",
      ]) {
        expect(parsePactlEvent(line), isNull, reason: line);
      }
    });

    test('大 id 正常解析', () {
      final event = parsePactlEvent("Event 'remove' on sink #4294967295");
      expect(event!.id, 4294967295);
    });
  });

  group('PactlSinkTracker 默认 sink 决策', () {
    PactlSinkTracker trackerWith({
      String? defaultSink,
      Map<int, String> sinks = const {},
    }) {
      final tracker = PactlSinkTracker();
      tracker.applySnapshot(
        PactlSinkSnapshot(sinkNamesById: sinks, defaultSink: defaultSink),
      );
      return tracker;
    }

    test('默认 sink 被移除：立即上报，刷新只更新快照', () {
      final tracker = trackerWith(
        defaultSink: 'alsa_output.headphones',
        sinks: {1: 'alsa_output.headphones', 2: 'alsa_output.speakers'},
      );
      final action = tracker.onEvent(
        parsePactlEvent("Event 'remove' on sink #1")!,
      );
      expect(action.emitOutputLost, isTrue);
      expect(action.refresh, isTrue);
      expect(action.notifyIfDefaultMissing, isFalse);
    });

    test('非默认 sink 被移除：不暂停，只刷新并保留兜底判定', () {
      final tracker = trackerWith(
        defaultSink: 'alsa_output.headphones',
        sinks: {1: 'alsa_output.headphones', 2: 'alsa_output.usb-dac'},
      );
      final action = tracker.onEvent(
        parsePactlEvent("Event 'remove' on sink #2")!,
      );
      expect(action.emitOutputLost, isFalse);
      expect(action.refresh, isTrue);
      expect(action.notifyIfDefaultMissing, isTrue);
    });

    test('source / sink-input 移除不是输出丢失', () {
      final tracker = trackerWith(defaultSink: 'a', sinks: {1: 'a'});
      for (final line in [
        "Event 'remove' on source #7",
        "Event 'remove' on sink-input #9",
      ]) {
        final action = tracker.onEvent(parsePactlEvent(line)!);
        expect(action.refresh, isFalse, reason: line);
        expect(action.emitOutputLost, isFalse, reason: line);
      }
    });

    test('new / change 只刷新，不暂停', () {
      final tracker = trackerWith(defaultSink: 'a', sinks: {1: 'a'});
      final sinkChange = tracker.onEvent(
        parsePactlEvent("Event 'change' on sink #1")!,
      );
      expect(sinkChange.refresh, isTrue);
      expect(sinkChange.notifyIfDefaultMissing, isFalse);
      expect(sinkChange.emitOutputLost, isFalse);

      final serverChange = tracker.onEvent(
        parsePactlEvent("Event 'change' on server")!,
      );
      expect(serverChange.refresh, isTrue);
      expect(serverChange.notifyIfDefaultMissing, isTrue);
      expect(serverChange.emitOutputLost, isFalse);
    });

    test('server change：旧默认名消失才上报', () {
      final tracker = trackerWith(defaultSink: 'a', sinks: {1: 'a', 2: 'b'});
      final action = tracker.onEvent(
        parsePactlEvent("Event 'change' on server")!,
      );
      expect(action.notifyIfDefaultMissing, isTrue);
      // 主动切到仍存活的 b：旧默认 a 还在，不暂停。
      expect(
        tracker.applySnapshot(
          const PactlSinkSnapshot(
            sinkNamesById: {1: 'a', 2: 'b'},
            defaultSink: 'b',
          ),
        ),
        isFalse,
      );
      // 旧默认 a 已从列表消失：输出丢失（用独立 tracker 保留旧状态，
      // 上一步的主动切换已经更新了默认值）。
      final lostTracker = trackerWith(
        defaultSink: 'a',
        sinks: {1: 'a', 2: 'b'},
      );
      expect(
        lostTracker.applySnapshot(
          const PactlSinkSnapshot(sinkNamesById: {2: 'b'}, defaultSink: 'b'),
        ),
        isTrue,
      );
    });

    test('默认查询失败保留上一默认值，不会永久关闭检测', () {
      final tracker = trackerWith(defaultSink: 'a', sinks: {1: 'a'});
      expect(
        tracker.applySnapshot(
          const PactlSinkSnapshot(
            sinkNamesById: {1: 'a'},
            defaultSink: null,
            defaultSinkKnown: false,
          ),
        ),
        isFalse,
      );
      expect(tracker.defaultSink, 'a');
      expect(tracker.sinkNamesById, {1: 'a'});
    });
  });

  group('Linux pactl sink-input 解析与决策', () {
    const sample = '''
Sink Input #42
\tDriver: protocol-native.c
\tSink: 0
\tMute: no
\tVolume: front-left: 32768 / 50% / -3.01 dB,   front-right: 32768 / 50% / -3.01 dB
\t        balance 0.00
\tProperties:
\t\tapplication.name = "mpv"
\t\tapplication.process.id = "1234"

Sink Input #43
\tMute: yes
\tVolume: mono: 65536 / 100% / 0.00 dB
\tProperties:
\t\tapplication.process.id = "1234"

Sink Input #44
\tMute: no
\tVolume: front-left: 16384 / 25% / -12.04 dB,   front-right: 49152 / 75% / -2.50 dB
\tProperties:
\t\tapplication.process.id = "9999"
''';

    test('解析 id / 多声道平均音量 / mute / 进程 pid（含 CRLF 与同 pid 多条）', () {
      final parsed = parsePactlSinkInputs(sample.replaceAll('\n', '\r\n'));
      expect(parsed, hasLength(3));
      expect(parsed[0].id, 42);
      expect(parsed[0].volume, closeTo(0.5, 1e-9));
      expect(parsed[0].muted, isFalse);
      expect(parsed[0].processId, 1234);
      expect(parsed[1].id, 43);
      expect(parsed[1].muted, isTrue);
      expect(parsed[1].processId, 1234);
      expect(parsed[2].id, 44);
      expect(parsed[2].volume, closeTo(0.5, 1e-9));
      expect(parsed[2].processId, 9999);
    });

    test('损坏行 / 空输出不抛异常，无 pid 的流仍可解析', () {
      expect(parsePactlSinkInputs(''), isEmpty);
      expect(parsePactlSinkInputs('garbage\n\tMute: yes'), isEmpty);
      final parsed = parsePactlSinkInputs(
        'Sink Input #7\n\tMute: no\n\tVolume: front-left: 65536 / 100% / 0.00 dB',
      );
      expect(parsed, hasLength(1));
      expect(parsed.single.id, 7);
      expect(parsed.single.processId, isNull);
    });

    test('量化 1/65536 与 mute 写入参数 1/0', () {
      expect(pactlVolumeToRaw(0.4), 26214);
      expect(pactlVolumeToRaw(1.0), 65536);
      expect(pactlVolumeToRaw(0.0), 0);
      expect(pactlVolumeFromRaw(26214), closeTo(0.4, 1e-4));
      expect(
        (pactlVolumeFromRaw(26214) - 0.4).abs(),
        lessThan(pactlVolumeTolerance),
      );
      // pactl set-sink-input-mute 只接受 1|0|toggle，不是 yes/no。
      expect(pactlMuteArgument(true), '1');
      expect(pactlMuteArgument(false), '0');
    });

    test('sink-input 查询失败保留上一次挂接状态；成功空列表才断开', () async {
      final source = PactlSubscribeSource();
      addTearDown(source.dispose);
      final attachedEvents = <bool>[];
      final results = <ProcessResult>[
        ProcessResult(
          1,
          0,
          'Sink Input #42\n\tMute: no\n\tVolume: mono: 65536 / 100% / 0.00 dB\n\tProperties:\n\t\tapplication.process.id = "4242"\n',
          '',
        ),
        ProcessResult(1, 1, '', 'Connection failure'),
        ProcessResult(1, 0, '', ''),
      ];
      final watcher = PactlSinkInputWatcher(
        source: source,
        processId: 4242,
        onAttachedChanged: attachedEvents.add,
        onExternalVolume: (_, _) {},
        listRunner: (_) async => results.removeAt(0),
        writeRunner: (_) async => 0,
      );
      addTearDown(watcher.dispose);

      await watcher.start();
      expect(watcher.attached, isTrue);
      expect(attachedEvents, [true]);

      // 瞬时查询失败不能把已挂接会话误判为断开回退播放器音量。
      await watcher.refreshNow();
      expect(watcher.attached, isTrue);
      expect(attachedEvents, [true]);

      // 成功解析到空列表（会话真的消失）才断开。
      await watcher.refreshNow();
      expect(watcher.attached, isFalse);
      expect(attachedEvents, [true, false]);
    });

    test('新会话按目标写入，不把默认 100% 当外部变化；自写量化回声抑制', () {
      final model = PactlSinkInputSyncModel(processId: 1234);
      model.updateTarget(volume: 0.4, muted: false);
      final first = model.applyInputs([
        const PactlSinkInput(
          id: 42,
          volume: 1.0,
          muted: false,
          processId: 9999,
        ),
        const PactlSinkInput(
          id: 43,
          volume: 1.0,
          muted: false,
          processId: 1234,
        ),
      ]);
      expect(first.attachedChanged, isTrue);
      expect(first.external, isNull, reason: '新流默认 100% 是系统初始值，不是外部改动');
      expect(model.attached, isTrue);
      expect(model.inputIds, [43]);
      expect(model.pendingWrite, isTrue);
      expect(model.markWriteStarted(), isTrue);
      expect(model.pendingWrite, isFalse);
      model.markWriteFinished();

      final echo = model.applyInputs([
        PactlSinkInput(
          id: 43,
          volume: pactlVolumeFromRaw(26214),
          muted: false,
          processId: 1234,
        ),
      ]);
      expect(echo.external, isNull, reason: '量化后的自写值不能当外部变化');
      expect(echo.attachedChanged, isNull);
      expect(model.pendingWrite, isFalse);
    });

    test('外部音量 / 静音变化回传并更新目标，不反向标记写入；同 pid 多条一起控制', () {
      final model = PactlSinkInputSyncModel(processId: 1234);
      model.updateTarget(volume: 0.4, muted: false);
      model.applyInputs([
        const PactlSinkInput(
          id: 43,
          volume: 0.4,
          muted: false,
          processId: 1234,
        ),
      ]);
      model.markWriteStarted();
      model.markWriteFinished();

      final both = model.applyInputs([
        const PactlSinkInput(
          id: 43,
          volume: 0.4,
          muted: false,
          processId: 1234,
        ),
        const PactlSinkInput(
          id: 44,
          volume: 1.0,
          muted: false,
          processId: 1234,
        ),
      ]);
      expect(both.attachedChanged, isNull);
      expect(both.external, isNull, reason: '新增流按新会话重放目标，不当外部变化');
      expect(model.inputIds, [43, 44]);
      expect(model.pendingWrite, isTrue);
      model.markWriteStarted();
      model.markWriteFinished();

      final external = model.applyInputs([
        const PactlSinkInput(id: 43, volume: 0.7, muted: true, processId: 1234),
        const PactlSinkInput(id: 44, volume: 0.7, muted: true, processId: 1234),
      ]);
      expect(external.external, (volume: 0.7, muted: true));
      expect(model.targetVolume, 0.7);
      expect(model.targetMuted, isTrue);
      expect(model.pendingWrite, isFalse, reason: '外部变化不得反向写回系统');
      expect(model.updateTarget(volume: 0.7, muted: true), isFalse);

      final stable = model.applyInputs([
        const PactlSinkInput(id: 43, volume: 0.7, muted: true, processId: 1234),
      ]);
      expect(stable.external, isNull);
      expect(stable.attachedChanged, isNull);
      expect(model.inputIds, [43], reason: '同 pid 移除一条仍有其它流时不挂接断开');

      final detached = model.applyInputs(const []);
      expect(detached.attachedChanged, isFalse);
      expect(model.attached, isFalse);
    });

    test('写入中 / 跨写入代次的刷新不做外部判定，latest-wins 保留最新目标', () {
      final model = PactlSinkInputSyncModel(processId: 1234);
      model.updateTarget(volume: 0.4, muted: false);
      model.applyInputs([
        const PactlSinkInput(id: 5, volume: 1.0, muted: false, processId: 1234),
      ]);
      final beforeWrite = model.writeGeneration;
      expect(model.markWriteStarted(), isTrue);
      expect(model.updateTarget(volume: 0.6, muted: true), isTrue);
      expect(model.pendingWrite, isTrue);

      final stale = model.applyInputs([
        const PactlSinkInput(id: 5, volume: 0.4, muted: false, processId: 1234),
      ], observedGeneration: beforeWrite);
      expect(stale.external, isNull, reason: '写入进行中 / 旧代次读数不是外部变化');
      model.markWriteFinished();
      expect(model.pendingWrite, isTrue, reason: '写入期间的新目标留待下一批 latest-wins');
      expect(model.targetVolume, 0.6);
      expect(model.targetMuted, isTrue);

      final observed = model.writeGeneration;
      model.markWriteStarted();
      model.markWriteFinished();
      final mismatch = model.applyInputs([
        const PactlSinkInput(id: 5, volume: 0.9, muted: false, processId: 1234),
      ], observedGeneration: observed);
      expect(mismatch.external, isNull, reason: '查询跨越写入代次时跳过外部判定');
    });
  });

  group('桌面输出端口（Windows / macOS 通道）', () {
    for (final platform in [TargetPlatform.windows, TargetPlatform.macOS]) {
      test('${platform.name}：outputLost 到达流，未知方法忽略', () async {
        final channel = MethodChannel(
          desktopAudioOutputChannelName,
          const StandardMethodCodec(),
        );
        final port = DesktopAudioOutputPort(
          channel: channel,
          platform: platform,
        );
        final events = <void>[];
        final subscription = port.outputLost.listen(events.add);
        addTearDown(subscription.cancel);
        await port.start();

        await _send(channel, 'outputLost');
        await pumpEventQueue();
        expect(events, hasLength(1));

        await _send(channel, 'unrelated');
        await pumpEventQueue();
        expect(events, hasLength(1));

        await port.dispose();
        await _send(channel, 'outputLost');
        await pumpEventQueue();
        expect(events, hasLength(1), reason: 'dispose 后不再产生事件');
      });
    }

    test('supported 为 false 但声明会产 outputLost（服务据此订阅）', () {
      final port = DesktopAudioOutputPort(
        channel: MethodChannel(desktopAudioOutputChannelName),
        platform: TargetPlatform.windows,
      );
      expect(port.supported, isFalse);
      expect(port.emitsOutputLost, isTrue);
      expect(port.supportsAppVolume, isTrue);
    });

    test('Linux 端口支持应用会话能力，macOS 不支持', () {
      expect(
        DesktopAudioOutputPort(platform: TargetPlatform.linux)
            .supportsAppVolume,
        isTrue,
      );
      expect(
        DesktopAudioOutputPort(platform: TargetPlatform.macOS)
            .supportsAppVolume,
        isFalse,
      );
    });
  });

  group('Windows 应用会话音量通道', () {
    test('start 查询状态 / 下发目标；外部事件与回声过滤；dispose 后失效', () async {
      final channel = MethodChannel(
        desktopAppVolumeChannelName,
        const StandardMethodCodec(),
      );
      final outgoing = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            outgoing.add(call);
            if (call.method == 'getState') {
              return {'attached': true, 'volume': 0.6, 'muted': true};
            }
            return true;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      final port = DesktopAudioOutputPort(
        channel: MethodChannel(desktopAudioOutputChannelName),
        appVolumeChannel: channel,
        platform: TargetPlatform.windows,
      );
      final attachedEvents = <bool>[];
      final volumeEvents = <AppVolumeState>[];
      final attachedSub = port.appVolumeAttachedChanges.listen(
        attachedEvents.add,
      );
      final volumeSub = port.appVolumeChanges.listen(volumeEvents.add);
      addTearDown(attachedSub.cancel);
      addTearDown(volumeSub.cancel);
      await port.start();
      await pumpEventQueue();
      // getState 的原生已有目标先采纳并上报，不再用默认 1.0 / false 覆盖。
      expect(port.appVolumeAttached, isTrue);
      expect(attachedEvents, [true]);
      expect(volumeEvents, [const AppVolumeState(volume: 0.6, muted: true)]);
      expect(outgoing.map((call) => call.method), ['getState']);

      expect(await port.setAppVolume(0.4), isTrue);
      expect(await port.setAppMuted(true), isTrue);
      expect(outgoing.last.arguments, {'muted': true});
      outgoing.clear();

      // 与最后目标一致的原生回调按自写回声丢弃。
      await _send(channel, 'volumeChanged', {'volume': 0.4, 'muted': true});
      await pumpEventQueue();
      expect(volumeEvents, hasLength(1));

      await _send(channel, 'volumeChanged', {'volume': 0.7, 'muted': false});
      await _send(channel, 'attachmentChanged', {'attached': false});
      await _send(channel, 'unrelated');
      await pumpEventQueue();
      expect(volumeEvents, [
        const AppVolumeState(volume: 0.6, muted: true),
        const AppVolumeState(volume: 0.7, muted: false),
      ]);
      expect(attachedEvents, [true, false]);
      expect(port.appVolumeAttached, isFalse);

      await port.dispose();
      await _send(channel, 'volumeChanged', {'volume': 0.2, 'muted': false});
      await _send(channel, 'attachmentChanged', {'attached': true});
      await pumpEventQueue();
      expect(volumeEvents, hasLength(2));
      expect(attachedEvents, [true, false]);
    });

    test('getState 未挂接时采纳原生目标，未显式写入不补发默认值', () async {
      final channel = MethodChannel(
        desktopAppVolumeChannelName,
        const StandardMethodCodec(),
      );
      final outgoing = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            outgoing.add(call);
            if (call.method == 'getState') {
              return {'attached': false, 'volume': 0.6, 'muted': true};
            }
            return true;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      final port = DesktopAudioOutputPort(
        channel: MethodChannel(desktopAudioOutputChannelName),
        appVolumeChannel: channel,
        platform: TargetPlatform.windows,
      );
      final volumeEvents = <AppVolumeState>[];
      final volumeSub = port.appVolumeChanges.listen(volumeEvents.add);
      addTearDown(volumeSub.cancel);

      await port.start();
      expect(outgoing.map((call) => call.method), ['getState']);
      await pumpEventQueue();
      expect(volumeEvents, [const AppVolumeState(volume: 0.6, muted: true)]);

      expect(await port.setAppVolume(0.3), isTrue);
      expect(outgoing.map((call) => call.method), ['getState', 'setVolume']);
      expect(outgoing.last.arguments, {'volume': 0.3});
    });

    test('Dart 权威写入排在 getState 握手之后，不被原生旧值覆盖', () async {
      final channel = MethodChannel(
        desktopAppVolumeChannelName,
        const StandardMethodCodec(),
      );
      final outgoing = <MethodCall>[];
      final stateGate = Completer<Object?>();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            outgoing.add(call);
            if (call.method == 'getState') return stateGate.future;
            return true;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      final port = DesktopAudioOutputPort(
        channel: MethodChannel(desktopAudioOutputChannelName),
        appVolumeChannel: channel,
        platform: TargetPlatform.windows,
      );
      final volumeEvents = <AppVolumeState>[];
      final volumeSub = port.appVolumeChanges.listen(volumeEvents.add);
      addTearDown(volumeSub.cancel);

      final startFuture = port.start();
      await pumpEventQueue();
      final writeFuture = port.setAppVolume(0.3);
      await pumpEventQueue();
      expect(outgoing.map((call) => call.method), ['getState']);

      stateGate.complete({'attached': true, 'volume': 0.7, 'muted': false});
      await startFuture;
      expect(await writeFuture, isTrue);
      expect(outgoing.map((call) => call.method), ['getState', 'setVolume']);
      expect(outgoing.last.arguments, {'volume': 0.3});
      await pumpEventQueue();
      expect(volumeEvents, isEmpty, reason: 'Dart 权威写入在手，不把原生旧音量当外部变化上报');
    });

    test('通道挂起：start 有界返回，getState / 写入超时按失败处理', () async {
      final channel = MethodChannel(
        desktopAppVolumeChannelName,
        const StandardMethodCodec(),
      );
      final pendingGetState = Completer<Object?>();
      final pendingWrite = Completer<Object?>();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'getState') return pendingGetState.future;
            return pendingWrite.future;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      final port = DesktopAudioOutputPort(
        channel: MethodChannel(desktopAudioOutputChannelName),
        appVolumeChannel: channel,
        platform: TargetPlatform.windows,
        appVolumeTimeout: const Duration(milliseconds: 30),
      );

      await port.start().timeout(const Duration(seconds: 1));
      expect(port.appVolumeAttached, isFalse);
      expect(
        await port.setAppVolume(0.4).timeout(const Duration(seconds: 1)),
        isFalse,
      );
      expect(
        await port.setAppMuted(true).timeout(const Duration(seconds: 1)),
        isFalse,
      );
      pendingGetState.complete({
        'attached': true,
        'volume': 0.6,
        'muted': false,
      });
      pendingWrite.complete(true);
    });

    test('通道写入失败或未确认时返回 false', () async {
      final channel = MethodChannel(
        desktopAppVolumeChannelName,
        const StandardMethodCodec(),
      );
      var mode = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'getState') {
              return {'attached': true, 'volume': 1.0, 'muted': false};
            }
            if (call.method == 'setVolume') {
              if (mode == 0) return false;
              throw PlatformException(code: 'unavailable');
            }
            return true;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      final port = DesktopAudioOutputPort(
        channel: MethodChannel(desktopAudioOutputChannelName),
        appVolumeChannel: channel,
        platform: TargetPlatform.windows,
      );
      await port.start();

      expect(await port.setAppVolume(0.4), isFalse);
      mode = 1;
      expect(await port.setAppVolume(0.5), isFalse);
      expect(await port.setAppMuted(true), isTrue);
    });
  });
}

Future<void> _send(MethodChannel channel, String method, [Object? arguments]) {
  return TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage(
        channel.name,
        const StandardMethodCodec().encodeMethodCall(
          MethodCall(method, arguments),
        ),
        (_) {},
      );
}

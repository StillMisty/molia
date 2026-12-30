import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:molia/data/settings/device_settings.dart';
import 'package:molia/domain/models/playback.dart' show PlaybackOutputVolume;
import 'package:molia/domain/ports/playback_facade.dart';
import 'package:molia/providers/playback_provider.dart';
import 'package:molia/services/playback_volume_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fakes.dart';

class _GatedFacade extends FakePlaybackFacade {
  Completer<void>? gate;

  @override
  Future<void> setOutputVolume({
    required double volume,
    required bool muted,
  }) async {
    final pending = gate;
    if (pending != null) await pending.future;
    await super.setOutputVolume(volume: volume, muted: muted);
  }
}

/// 应用内音量链路：provider 状态 → 播放引擎，以及设备本地持久化。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  /// 组装 provider 并记录假引擎的音量下发（启动加载已并入 preferencesReady）。
  ///
  /// 防抖窗口默认压到 20ms：落盘仍走真实的 Timer 回调，但用例不用等生产
  /// 的 400ms（见「防抖」两条用例）。
  ({PlaybackProvider provider, FakePlaybackFacade backend}) build({
    Duration volumePersistDebounce = const Duration(milliseconds: 20),
  }) {
    final backend = FakePlaybackFacade();
    final provider = buildTestPlaybackProvider(
      facade: backend,
      volumePersistDebounce: volumePersistDebounce,
    );
    addTearDown(provider.dispose);
    return (provider: provider, backend: backend);
  }

  test('默认满音量、未静音；启动把有效音量下发一次', () async {
    final harness = build();
    expect(harness.provider.state.volume, 1.0);
    expect(harness.provider.state.muted, isFalse);

    await harness.provider.preferencesReady;
    expect(harness.backend.volumes, [1.0], reason: '后端构造默认 1.0，启动加载后仍要显式下发一次');
  });

  test('音量与静音合并为单键写入，读取往返一致', () async {
    final prefs = await SharedPreferences.getInstance();
    final store = PlaybackVolumeStore(
      settings: DeviceSettings(preferences: prefs),
    );

    await store.save(volume: 0.35, muted: true);

    expect(prefs.getKeys(), {PlaybackVolumeStore.keyState});
    expect(jsonDecode(prefs.getString(PlaybackVolumeStore.keyState)!), {
      'volume': 0.35,
      'muted': true,
    });
    final loaded = await store.load();
    expect(loaded.volume, closeTo(0.35, 1e-9));
    expect(loaded.muted, isTrue);
  });

  test('新键里的非有限音量按损坏处理，整组回旧版兜底', () async {
    final prefs = await SharedPreferences.getInstance();
    final store = PlaybackVolumeStore(
      settings: DeviceSettings(preferences: prefs),
    );

    // 1e999 解码成 Infinity：不能写进滑块 / 后端；按损坏字段走旧版两键，
    // 旧版键也不存在，因此音量与静音一起回默认（不会保留 state 里的 muted）。
    await prefs.setString(
      PlaybackVolumeStore.keyState,
      '{"volume":1e999,"muted":true}',
    );
    final loaded = await store.load();
    expect(loaded.volume, PlaybackVolumeStore.defaultVolume);
    expect(loaded.muted, PlaybackVolumeStore.defaultMuted);
  });

  test('旧版音量 / 静音两键只读兜底', () async {
    SharedPreferences.setMockInitialValues({
      PlaybackVolumeStore.keyVolume: 0.25,
      PlaybackVolumeStore.keyMuted: true,
    });
    final prefs = await SharedPreferences.getInstance();
    final store = PlaybackVolumeStore(
      settings: DeviceSettings(preferences: prefs),
    );

    final loaded = await store.load();
    expect(loaded.volume, closeTo(0.25, 1e-9));
    expect(loaded.muted, isTrue);
    expect(
      prefs.getString(PlaybackVolumeStore.keyState),
      isNull,
      reason: '只读兜底不迁移写；下次保存才写新键',
    );
  });

  test('旧版音量类型损坏时音量与静音整组回默认', () async {
    SharedPreferences.setMockInitialValues({
      PlaybackVolumeStore.keyVolume: 'not-a-double',
      PlaybackVolumeStore.keyMuted: true,
    });
    final prefs = await SharedPreferences.getInstance();
    final store = PlaybackVolumeStore(
      settings: DeviceSettings(preferences: prefs),
    );

    final loaded = await store.load();
    expect(loaded.volume, PlaybackVolumeStore.defaultVolume);
    expect(
      loaded.muted,
      PlaybackVolumeStore.defaultMuted,
      reason: '单键读取失败不能把另一键的 true 留在默认音量上',
    );
  });

  test('无法编码为非有限音量时保存不抛出', () async {
    final prefs = await SharedPreferences.getInstance();
    final store = PlaybackVolumeStore(
      settings: DeviceSettings(preferences: prefs),
    );

    await expectLater(store.save(volume: double.nan, muted: false), completes);
    final loaded = await store.load();
    expect(loaded.volume, PlaybackVolumeStore.defaultVolume);
    expect(loaded.muted, PlaybackVolumeStore.defaultMuted);
  });

  test('setVolume 更新值并下发到后端，走独立音量通道不广播播放快照', () async {
    final harness = build();
    await harness.provider.preferencesReady;

    var notifies = 0;
    var volumeNotifies = 0;
    harness.provider.changes.addListener(() => notifies++);
    harness.provider.volumeState.addListener(() => volumeNotifies++);
    await harness.provider.setVolume(0.4);

    expect(harness.provider.state.volume, 0.4);
    expect(harness.provider.state.muted, isFalse);
    expect(harness.backend.volumes.last, 0.4);
    expect(volumeNotifies, 1);
    expect(harness.provider.volumeState.value.volume, 0.4);
    expect(notifies, 0, reason: '拖动滑杆不触发整份播放快照广播');
  });

  test('toggleMute 以 0 下发；取消静音恢复原音量', () async {
    final harness = build();
    await harness.provider.preferencesReady;
    await harness.provider.setVolume(0.4);

    await harness.provider.toggleMute();
    expect(harness.provider.state.muted, isTrue);
    expect(harness.provider.state.volume, 0.4, reason: '静音不改音量值');
    expect(harness.backend.volumes.last, 0.0);

    // 静音期间改音量：只更新值，不解除静音，有效音量仍为 0。
    await harness.provider.setVolume(0.7);
    expect(harness.provider.state.muted, isTrue);
    expect(harness.provider.state.volume, 0.7);
    expect(harness.backend.volumes.last, 0.0);

    await harness.provider.toggleMute();
    expect(harness.provider.state.muted, isFalse);
    expect(harness.backend.volumes.last, 0.7);
  });

  test('adjustVolume 步进并下发，clamp 到 0..1', () async {
    final harness = build();
    await harness.provider.preferencesReady;

    await harness.provider.adjustVolume(-0.05);
    expect(harness.provider.state.volume, closeTo(0.95, 1e-9));
    expect(harness.backend.volumes.last, closeTo(0.95, 1e-9));

    await harness.provider.setVolume(0.02);
    await harness.provider.adjustVolume(-0.05);
    expect(harness.provider.state.volume, 0.0, reason: '下限 clamp');
    expect(harness.backend.volumes.last, 0.0);

    final dispatched = harness.backend.volumes.length;
    await harness.provider.adjustVolume(-0.05);
    expect(
      harness.backend.volumes.length,
      dispatched,
      reason: '已到底：继续按是空转，不重复下发',
    );

    await harness.provider.setVolume(0.98);
    await harness.provider.adjustVolume(0.05);
    expect(harness.provider.state.volume, 1.0, reason: '上限 clamp');
    expect(harness.backend.volumes.last, 1.0);
  });

  test('静音态下 adjustVolume 解除静音并生效', () async {
    final harness = build();
    await harness.provider.preferencesReady;
    await harness.provider.setVolume(0.4);
    await harness.provider.toggleMute();
    expect(harness.provider.state.muted, isTrue);
    expect(harness.backend.volumes.last, 0.0);

    await harness.provider.adjustVolume(-0.05);
    expect(harness.provider.state.muted, isFalse, reason: '用户调音量即期望听见声音');
    expect(harness.provider.state.volume, closeTo(0.35, 1e-9));
    expect(harness.backend.volumes.last, closeTo(0.35, 1e-9));
  });

  test('adjustVolume 走防抖落盘：连按不逐次写盘，停手后落定', () async {
    final harness = build();
    final prefs = await SharedPreferences.getInstance();
    await harness.provider.preferencesReady;
    await harness.provider.adjustVolume(-0.05);
    await harness.provider.adjustVolume(-0.05);

    // 防抖窗口内：同步读偏好即可判定，不再新建 provider（那要多等一次
    // 异步启动，机器慢时还可能把「窗口内」误判成「已落盘」）。
    expect(
      prefs.getString(PlaybackVolumeStore.keyState),
      isNull,
      reason: '防抖窗口内不写盘',
    );

    // 停手（防抖窗口过去）后：写入，下一次启动读到。
    await Future<void>.delayed(const Duration(milliseconds: 60));
    final afterDebounce = build();
    await afterDebounce.provider.preferencesReady;
    expect(afterDebounce.provider.state.volume, closeTo(0.9, 1e-9));
  });

  test('持久化往返：音量与静音在重建 provider 后恢复并下发', () async {
    final first = build();
    await first.provider.preferencesReady;
    await first.provider.setVolume(0.4);
    await first.provider.toggleMute();

    final second = build();
    await second.provider.preferencesReady;

    expect(second.provider.state.volume, closeTo(0.4, 1e-9));
    expect(second.provider.state.muted, isTrue);
    expect(second.backend.volumes, [0.0], reason: '恢复的静音态启动即压到 0');
  });

  test('音量落盘防抖：拖动中的值不逐帧写盘，停手后落定', () async {
    final harness = build();
    final prefs = await SharedPreferences.getInstance();
    await harness.provider.preferencesReady;
    await harness.provider.setVolume(0.4);

    // 防抖窗口内：还没写盘（滑杆拖动每帧都会走到 setVolume）。
    expect(
      prefs.getString(PlaybackVolumeStore.keyState),
      isNull,
      reason: '拖动中的中间值不立即落盘',
    );

    // 停手（防抖窗口过去）后：写入，下一次启动读到。
    await Future<void>.delayed(const Duration(milliseconds: 60));
    final afterDrag = build();
    await afterDrag.provider.preferencesReady;
    expect(afterDrag.provider.state.volume, closeTo(0.4, 1e-9));
  });

  test('越界值收进 0..1', () async {
    final harness = build();
    await harness.provider.preferencesReady;

    await harness.provider.setVolume(2);
    expect(harness.provider.state.volume, 1.0);

    await harness.provider.setVolume(-1);
    expect(harness.provider.state.volume, 0.0);
    expect(harness.backend.volumes.last, 0.0);
  });

  test('音量变化不进低频快照（快照契约不新增字段）', () async {
    final backend = FakePlaybackFacade();
    final PlaybackFacade facade = backend;
    final provider = buildTestPlaybackProvider(facade: facade);
    addTearDown(provider.dispose);
    await provider.preferencesReady;

    var snapshotNotifies = 0;
    facade.snapshot.addListener(() => snapshotNotifies++);

    await provider.setVolume(0.4);

    expect(provider.state.volume, 0.4);
    expect(snapshotNotifies, 0, reason: '音量不属于播放快照');
  });

  test('setVolume / toggleMute 下发独立基值与静音位', () async {
    final harness = build();
    await harness.provider.preferencesReady;

    await harness.provider.setVolume(0.4);
    expect(
      harness.backend.outputVolumes.last,
      const PlaybackOutputVolume(volume: 0.4, muted: false),
    );
    await harness.provider.toggleMute();
    expect(
      harness.backend.outputVolumes.last,
      const PlaybackOutputVolume(volume: 0.4, muted: true),
      reason: '静音保留基值 0.4，独立下发 muted=true',
    );
    await harness.provider.toggleMute();
    expect(
      harness.backend.outputVolumes.last,
      const PlaybackOutputVolume(volume: 0.4, muted: false),
    );
  });

  test('系统混音器外部变化更新状态 / 通道 / 防抖持久化且不反向写会话', () async {
    final harness = build();
    await harness.provider.preferencesReady;
    final writesBefore = harness.backend.outputVolumes.length;
    var notifies = 0;
    var volumeNotifies = 0;
    harness.provider.changes.addListener(() => notifies++);
    harness.provider.volumeState.addListener(() => volumeNotifies++);

    harness.backend.emitOutputVolume(0.35, muted: true);
    await pumpEventQueue();

    expect(harness.provider.state.volume, closeTo(0.35, 1e-9));
    expect(harness.provider.state.muted, isTrue);
    expect(harness.provider.volumeState.value.volume, closeTo(0.35, 1e-9));
    expect(harness.provider.volumeState.value.muted, isTrue);
    expect(volumeNotifies, 1);
    expect(notifies, 0, reason: '外部音量走独立通道，不广播播放快照');
    expect(
      harness.backend.outputVolumes.length,
      writesBefore,
      reason: '外部变化只能回写状态，不能反向写会话',
    );

    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.getString(PlaybackVolumeStore.keyState),
      isNull,
      reason: '沿用防抖窗口，停手后才落盘',
    );
    await Future<void>.delayed(const Duration(milliseconds: 60));
    final afterDebounce = build();
    await afterDebounce.provider.preferencesReady;
    expect(afterDebounce.provider.state.volume, closeTo(0.35, 1e-9));
    expect(afterDebounce.provider.state.muted, isTrue);
    expect(afterDebounce.backend.volumes, [0.0]);
  });

  test('系统混音器静音 / 取消静音双向同步到 provider 状态', () async {
    final harness = build();
    await harness.provider.preferencesReady;
    await harness.provider.setVolume(0.6);

    harness.backend.emitOutputVolume(0.6, muted: true);
    await pumpEventQueue();
    expect(harness.provider.state.muted, isTrue);
    expect(harness.provider.state.volume, closeTo(0.6, 1e-9));

    harness.backend.emitOutputVolume(0.6, muted: false);
    await pumpEventQueue();
    expect(harness.provider.state.muted, isFalse);
    expect(harness.provider.state.volume, closeTo(0.6, 1e-9));

    final unchangedWrites = harness.backend.outputVolumes.length;
    harness.backend.emitOutputVolume(0.6, muted: false);
    await pumpEventQueue();
    expect(
      harness.provider.volumeState.value,
      const PlaybackVolumeState(volume: 0.6, muted: false),
    );
    expect(harness.backend.outputVolumes.length, unchangedWrites);
  });

  test('后端写入挂起时状态与独立音量通道已立即更新（滑杆不等待 pactl）', () async {
    final facade = _GatedFacade();
    final provider = buildTestPlaybackProvider(
      facade: facade,
      volumePersistDebounce: const Duration(milliseconds: 20),
    );
    addTearDown(provider.dispose);
    await provider.preferencesReady;

    facade.gate = Completer<void>();
    final setWrite = provider.setVolume(0.3);
    await pumpEventQueue();
    expect(provider.state.volume, 0.3);
    expect(
      provider.volumeState.value,
      const PlaybackVolumeState(volume: 0.3, muted: false),
    );
    expect(
      facade.outputVolumes.last,
      const PlaybackOutputVolume(volume: 1.0, muted: false),
      reason: '后端写入尚未完成',
    );
    facade.gate!.complete();
    await setWrite;

    facade.gate = Completer<void>();
    final muteWrite = provider.toggleMute();
    await pumpEventQueue();
    expect(provider.state.muted, isTrue);
    expect(provider.volumeState.value.muted, isTrue);
    facade.gate!.complete();
    await muteWrite;

    facade.gate = Completer<void>();
    final adjustWrite = provider.adjustVolume(-0.1);
    await pumpEventQueue();
    expect(provider.state.muted, isFalse);
    expect(provider.state.volume, closeTo(0.2, 1e-9));
    expect(provider.volumeState.value.volume, closeTo(0.2, 1e-9));
    facade.gate!.complete();
    await adjustWrite;
  });
}

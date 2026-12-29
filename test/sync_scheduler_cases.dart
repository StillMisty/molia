import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molia/data/sync/sync_round_queue.dart';
import 'package:molia/data/sync/sync_schedule_policy.dart';
import 'package:molia/data/sync/sync_scheduler.dart';
import 'package:molia/data/sync/sync_state_store.dart';
import 'package:molia/domain/models/device_sync.dart';
import 'package:molia/domain/ports/sync_transport.dart';
import 'package:molia/services/battery_probe.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/sync_test_support.dart';

/// 同步调度器测试：注入 clock / 网络类型 / 电量探针（fake_async 驱动定时器）。
///
/// 覆盖：等级切换（活跃 / 空闲 / 后台 / 省电）、空闲退避封顶、无本地变更
/// 不发轮次、充电 + Wi-Fi 的 anti-entropy、蜂窝小类别与暂停策略、后台零定时。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SyncStateStore state;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    state = SyncStateStore(
      preferences: await SharedPreferences.getInstance(),
      secrets: MemorySyncSecretStore(),
      clock: () => 0,
    );
  });

  ({SyncScheduler scheduler, RecordingSyncSchedulerHost host}) build(
    FakeAsync async, {
    bool playing = false,
    bool cellular = false,
    BatterySnapshot battery = BatterySnapshot.unknown,
    Stream<void>? networkChanges,
    Stream<void>? peerSightings,
    List<Duration> reconnectLadder = const [
      Duration(seconds: 5),
      Duration(seconds: 20),
      Duration(seconds: 60),
      Duration(seconds: 180),
    ],
  }) {
    final host = RecordingSyncSchedulerHost(
      enabledCategories: () => state.enabledCategories,
      clock: () => async.elapsed.inMilliseconds,
    );
    final scheduler = SyncScheduler(
      host: host,
      // 与宿主共享同一份队列：待发类别的清理走真实交付判定。
      queue: host.queue,
      state: state,
      cellularProbe: () async => cellular,
      batteryProbe: () async => battery,
      isPlaying: () => playing,
      clock: () =>
          DateTime.fromMillisecondsSinceEpoch(async.elapsed.inMilliseconds),
      networkChanges: networkChanges,
      peerSightings: peerSightings,
      reconnectLadder: reconnectLadder,
    );
    return (scheduler: scheduler, host: host);
  }

  /// 在 fake_async 里同步地把状态写成「LAN 启用 + 一个已验证端点」。
  void enableLanPeer(FakeAsync async) {
    unawaited(state.setTransportEnabled(SyncTransportKind.lan, true));
    async.flushMicrotasks();
    unawaited(
      state.rememberLanEndpoint(
        const LanPeerEndpoint(
          deviceId: 'devB',
          host: '192.168.1.23',
          httpPort: 40000,
          probePort: 47825,
          verifiedAt: 1,
        ),
      ),
    );
    async.flushMicrotasks();
  }

  test('活跃等级：数据变更去抖 4s 后跑一轮（触发原因 debounce）', () {
    fakeAsync((async) {
      final env = build(async);
      unawaited(env.scheduler.start());
      async.flushMicrotasks();
      expect(env.scheduler.level, SyncLevel.active);

      env.scheduler.notifyLocalChange();
      async.elapse(const Duration(seconds: 3));
      expect(env.host.rounds, isEmpty, reason: '去抖窗口内不发轮次');

      async.elapse(const Duration(seconds: 2));
      expect(env.host.rounds, hasLength(1));
      expect(env.host.rounds.single.trigger, SyncTrigger.debounce);
      expect(env.host.rounds.single.push, isTrue);
      expect(env.host.rounds.single.categories, isNull);
      env.scheduler.dispose();
    });
  });

  test('空闲等级（蜂窝）：无本地变更不广播、不发 PROPFIND，退避 10→20→40→60 封顶', () {
    fakeAsync((async) {
      final env = build(async, cellular: true);
      unawaited(env.scheduler.start());
      async.flushMicrotasks();

      // 交互窗口（1 分钟）过后进入空闲等级。
      async.elapse(const Duration(minutes: 2));
      expect(env.scheduler.level, SyncLevel.idle);
      expect(env.scheduler.idleBackoff, const Duration(minutes: 10));

      async.elapse(const Duration(minutes: 10));
      expect(env.host.rounds, isEmpty, reason: '蜂窝 + 无本地变更不广播');
      expect(env.scheduler.idleBackoff, const Duration(minutes: 20));

      async.elapse(const Duration(minutes: 20));
      expect(env.scheduler.idleBackoff, const Duration(minutes: 40));
      async.elapse(const Duration(minutes: 40));
      expect(env.scheduler.idleBackoff, const Duration(minutes: 60));
      async.elapse(const Duration(minutes: 60));
      expect(
        env.scheduler.idleBackoff,
        const Duration(minutes: 60),
        reason: '退避封顶 60 分钟',
      );
      expect(env.host.rounds, isEmpty);
      env.scheduler.dispose();
    });
  });

  test('空闲等级（非蜂窝 / 桌面）：无本地变更也周期性探测与拉取', () {
    fakeAsync((async) {
      // 电量未知 = 桌面（外部供电等价）；非蜂窝网络。
      final env = build(async, battery: BatterySnapshot.unknown);
      unawaited(env.scheduler.start());
      async.flushMicrotasks();
      async.elapse(const Duration(minutes: 2));
      expect(env.scheduler.level, SyncLevel.idle);
      expect(env.scheduler.powerSaveActive, isFalse);

      async.elapse(const Duration(minutes: 10));
      expect(env.host.rounds, hasLength(1));
      expect(env.host.rounds.single.trigger, SyncTrigger.timer);
      expect(env.host.rounds.single.push, isTrue);
      expect(env.host.rounds.single.categories, isNull);

      // 周期继续（退避回到起点后再来一轮），远端变化在空闲期也能收敛。
      async.elapse(const Duration(minutes: 10));
      expect(env.host.rounds, hasLength(2));
      env.scheduler.dispose();
    });
  });

  test('充电 + Wi-Fi：空闲唤醒跑 anti-entropy 全量校验（无需本地变更）', () {
    fakeAsync((async) {
      final env = build(
        async,
        battery: const BatterySnapshot(level: 80, charging: true),
      );
      unawaited(env.scheduler.start());
      async.flushMicrotasks();
      async.elapse(const Duration(minutes: 2));
      expect(env.scheduler.level, SyncLevel.idle);

      async.elapse(const Duration(minutes: 10));
      expect(env.host.rounds, hasLength(1));
      expect(env.host.rounds.single.trigger, SyncTrigger.timer);
      expect(env.host.rounds.single.categories, isNull);
      env.scheduler.dispose();
    });
  });

  test('空闲唤醒重新探测环境：切到蜂窝后不再无变更拉取', () {
    fakeAsync((async) {
      var cellular = false;
      final host = RecordingSyncSchedulerHost(
        enabledCategories: () => state.enabledCategories,
        clock: () => async.elapsed.inMilliseconds,
      );
      final scheduler = SyncScheduler(
        host: host,
        queue: host.queue,
        state: state,
        cellularProbe: () async => cellular,
        batteryProbe: () async => BatterySnapshot.unknown,
        clock: () =>
            DateTime.fromMillisecondsSinceEpoch(async.elapsed.inMilliseconds),
      );
      addTearDown(scheduler.dispose);
      unawaited(scheduler.start());
      async.flushMicrotasks();
      async.elapse(const Duration(minutes: 2));
      expect(scheduler.level, SyncLevel.idle);

      // 非蜂窝：唤醒即校验（跑一轮，退避回起点）。
      async.elapse(const Duration(minutes: 10));
      expect(host.rounds, hasLength(1));
      expect(scheduler.idleBackoff, const Duration(minutes: 10));

      // 切到移动数据：下一次唤醒探测到蜂窝 → 无本地变更不发轮次，退避翻倍。
      cellular = true;
      async.elapse(const Duration(minutes: 10));
      expect(host.rounds, hasLength(1));
      expect(scheduler.idleBackoff, const Duration(minutes: 20));
    });
  });

  test('省电等级：低电量未充电暂停自动', () {
    fakeAsync((async) {
      final env = build(async, battery: const BatterySnapshot(level: 10));
      unawaited(env.scheduler.start());
      async.flushMicrotasks();
      expect(env.scheduler.level, SyncLevel.powerSave);
      expect(env.scheduler.hasPendingTimer, isFalse, reason: '省电等级零定时');

      env.scheduler.notifyLocalChange();
      async.elapse(const Duration(hours: 3));
      expect(env.host.rounds, isEmpty);

      // 启动后首轮同样被省电等级拦住。
      unawaited(env.scheduler.syncStartup());
      async.flushMicrotasks();
      expect(env.host.rounds, isEmpty);
      env.scheduler.dispose();
    });
  });

  test('checkNow：正常跑一轮 check（push），即使环境允许也不做 anti-entropy', () {
    fakeAsync((async) {
      final env = build(
        async,
        battery: const BatterySnapshot(level: 80, charging: true),
      );
      unawaited(env.scheduler.start());
      async.flushMicrotasks();

      unawaited(env.scheduler.checkNow());
      async.flushMicrotasks();

      expect(env.host.rounds, hasLength(1));
      expect(env.host.rounds.single.trigger, SyncTrigger.check);
      expect(env.host.rounds.single.push, isTrue);
      expect(
        env.host.lastAntiEntropy,
        isFalse,
        reason: '打开页面的检查轮不做全量兜底（只有 manual 自动允许）',
      );
      env.scheduler.dispose();
    });
  });

  test('checkNow：同步关闭时不跑', () {
    fakeAsync((async) {
      final env = build(async);
      env.host.enabled = false;
      unawaited(env.scheduler.start());
      async.flushMicrotasks();

      unawaited(env.scheduler.checkNow());
      async.flushMicrotasks();
      expect(env.host.rounds, isEmpty);
      env.scheduler.dispose();
    });
  });

  test('checkNow：省电等级不跑（自动检查受策略约束）', () {
    fakeAsync((async) {
      final env = build(async, battery: const BatterySnapshot(level: 10));
      unawaited(env.scheduler.start());
      async.flushMicrotasks();
      expect(env.scheduler.powerSaveActive, isTrue);

      unawaited(env.scheduler.checkNow());
      async.flushMicrotasks();
      expect(env.host.rounds, isEmpty);
      env.scheduler.dispose();
    });
  });

  test('checkNow：移动数据「暂停自动同步」时不跑', () {
    fakeAsync((async) {
      unawaited(state.setCellularPolicy(SyncCellularPolicy.pause));
      final env = build(async, cellular: true);
      unawaited(env.scheduler.start());
      async.flushMicrotasks();

      unawaited(env.scheduler.checkNow());
      async.flushMicrotasks();
      expect(env.host.rounds, isEmpty);
      env.scheduler.dispose();
    });
  });

  test('checkNow：已有轮次在跑时排队补跑，不并发', () {
    fakeAsync((async) {
      final env = build(async);
      env.host.roundGate = Completer<void>();
      unawaited(env.scheduler.start());
      async.flushMicrotasks();

      unawaited(env.scheduler.syncStartup());
      async.flushMicrotasks();
      unawaited(env.scheduler.checkNow());
      async.flushMicrotasks();
      expect(env.host.rounds, isEmpty, reason: '启动轮仍在等 gate');
      expect(env.host.queue.running, isTrue);

      env.host.roundGate!.complete();
      async.flushMicrotasks();
      expect(env.host.rounds, hasLength(2));
      expect(env.host.rounds.first.trigger, SyncTrigger.startup);
      expect(env.host.rounds.last.trigger, SyncTrigger.check);
      expect(env.host.rounds.last.push, isTrue, reason: '检查轮仍按自己的外发范围并入补跑');
      env.scheduler.dispose();
    });
  });

  test('后台等级：零定时唤醒；退后台尽力推一次、回前台拉一次', () {
    fakeAsync((async) {
      final env = build(async);
      unawaited(env.scheduler.start());
      async.flushMicrotasks();

      env.scheduler.notifyLocalChange();
      env.scheduler.onAppHidden();
      async.flushMicrotasks();
      expect(env.scheduler.level, SyncLevel.background);
      expect(env.scheduler.hasPendingTimer, isFalse, reason: '后台零定时');
      expect(env.host.rounds, hasLength(1));
      expect(env.host.rounds.single.trigger, SyncTrigger.pause);
      expect(env.host.rounds.single.push, isTrue);

      // 后台长时间停留：没有任何唤醒。
      async.elapse(const Duration(hours: 5));
      expect(env.host.rounds, hasLength(1));
      expect(env.scheduler.hasPendingTimer, isFalse);

      env.scheduler.onAppVisible();
      async.flushMicrotasks();
      expect(env.host.rounds, hasLength(2));
      expect(env.host.rounds.last.trigger, SyncTrigger.resume);
      expect(env.scheduler.level, SyncLevel.active);
      env.scheduler.dispose();
    });
  });

  test('移动数据（auto）：只同步小类别', () {
    fakeAsync((async) {
      expect(
        SyncScheduler.smallCategories,
        isNot(contains(SyncCategory.covers)),
        reason: '封面图片体积大，蜂窝下等 Wi-Fi',
      );
      final env = build(async, cellular: true);
      unawaited(env.scheduler.start());
      async.flushMicrotasks();

      env.scheduler.notifyLocalChange();
      async.elapse(const Duration(seconds: 5));
      expect(env.host.rounds, hasLength(1));
      expect(env.host.rounds.single.categories, SyncScheduler.smallCategories);
      env.scheduler.dispose();
    });
  });

  test('移动数据（pause）：暂停自动同步', () {
    fakeAsync((async) {
      unawaited(state.setCellularPolicy(SyncCellularPolicy.pause));
      final env = build(async, cellular: true);
      unawaited(env.scheduler.start());
      async.flushMicrotasks();

      env.scheduler.notifyLocalChange();
      async.elapse(const Duration(hours: 2));
      expect(env.host.rounds, isEmpty);
      expect(env.scheduler.hasPendingTimer, isFalse);
      env.scheduler.dispose();
    });
  });

  test('蜂窝小类别轮只清已外发类别：历史 / 统计 / 封面 / AI 历史留到 Wi-Fi 轮', () {
    fakeAsync((async) {
      var cellular = true;
      final host = RecordingSyncSchedulerHost(
        enabledCategories: () => state.enabledCategories,
        clock: () => async.elapsed.inMilliseconds,
      );
      final scheduler = SyncScheduler(
        host: host,
        queue: host.queue,
        state: state,
        cellularProbe: () async => cellular,
        batteryProbe: () async => BatterySnapshot.unknown,
        clock: () =>
            DateTime.fromMillisecondsSinceEpoch(async.elapsed.inMilliseconds),
      );
      addTearDown(scheduler.dispose);
      unawaited(scheduler.start());
      async.flushMicrotasks();

      scheduler.notifyLocalChange();
      async.elapse(const Duration(seconds: 5));
      expect(host.rounds.single.categories, SyncScheduler.smallCategories);
      // 小类别已外发；历史 / 统计 / 封面 / AI 历史仍未外发（等 Wi-Fi）。
      expect(scheduler.dirtyCategories, {
        SyncCategory.statistics,
        SyncCategory.history,
        SyncCategory.covers,
        SyncCategory.aiDj,
      });

      // 切回 Wi-Fi：下一次去抖轮覆盖全部类别并清空待发标记。
      cellular = false;
      unawaited(scheduler.refreshEnvironment());
      async.flushMicrotasks();
      scheduler.notifyInteraction();
      async.elapse(const Duration(seconds: 5));
      expect(host.rounds, hasLength(2));
      expect(host.rounds.last.categories, isNull);
      expect(scheduler.dirtyCategories, isEmpty);
    });
  });

  test('失败轮保留待发标记：下轮重试同一类别', () {
    fakeAsync((async) {
      final env = build(async);
      unawaited(env.scheduler.start());
      async.flushMicrotasks();

      env.host.failNext = true;
      env.scheduler.notifyLocalChange(categories: {SyncCategory.settings});
      async.elapse(const Duration(seconds: 5));
      expect(env.host.rounds, hasLength(1));
      expect(env.scheduler.dirtyCategories, {SyncCategory.settings});

      env.scheduler.notifyInteraction();
      async.elapse(const Duration(seconds: 5));
      expect(env.host.rounds, hasLength(2));
      expect(env.scheduler.dirtyCategories, isEmpty);
      env.scheduler.dispose();
    });
  });

  test('低优先级变更只标记待发：不排去抖轮次，等下次自然唤醒', () {
    fakeAsync((async) {
      final env = build(async);
      unawaited(env.scheduler.start());
      async.flushMicrotasks();

      env.scheduler.notifyLocalChange(
        categories: {SyncCategory.session},
        immediate: false,
      );
      async.elapse(const Duration(minutes: 5));
      expect(env.host.rounds, isEmpty, reason: '高频写入不触发即时轮次');
      expect(env.scheduler.dirtyCategories, {SyncCategory.session});

      // 高优先级变更到来：去抖一轮覆盖全部启用类别。
      env.scheduler.notifyLocalChange(categories: {SyncCategory.settings});
      async.elapse(const Duration(seconds: 5));
      expect(env.host.rounds, hasLength(1));
      expect(env.scheduler.dirtyCategories, isEmpty);
      env.scheduler.dispose();
    });
  });

  test('网络变化：1.5s 去抖后跑 network 轮；事件来源是原始 connectivity 流', () {
    fakeAsync((async) {
      final network = StreamController<void>.broadcast();
      final env = build(async, networkChanges: network.stream);
      addTearDown(network.close);
      unawaited(env.scheduler.start());
      async.flushMicrotasks();

      network.add(null);
      async.flushMicrotasks();
      async.elapse(const Duration(milliseconds: 1400));
      expect(env.host.rounds, isEmpty, reason: '去抖窗口内不跑');

      async.elapse(const Duration(milliseconds: 200));
      expect(env.host.rounds, hasLength(1));
      expect(env.host.rounds.single.trigger, SyncTrigger.network);
      expect(env.host.rounds.single.push, isTrue);
      expect(
        env.scheduler.idleBackoff,
        const Duration(minutes: 10),
        reason: '换网重置空闲退避',
      );
      env.scheduler.dispose();
    });
  });

  test('网络变化：后台 / 蜂窝不排轮次、不 arm 阶梯、零定时器', () {
    fakeAsync((async) {
      final network = StreamController<void>.broadcast();
      addTearDown(network.close);

      // 后台：忽略网络事件。
      final hidden = build(async, networkChanges: network.stream);
      unawaited(hidden.scheduler.start());
      async.flushMicrotasks();
      hidden.scheduler.onAppHidden();
      async.flushMicrotasks();
      network.add(null);
      async.flushMicrotasks();
      async.elapse(const Duration(seconds: 10));
      expect(hidden.host.rounds, isEmpty);
      expect(hidden.scheduler.hasPendingTimer, isFalse);
      hidden.scheduler.dispose();

      // 蜂窝：不跑网络轮，也不 arm 重连阶梯（0 广播）。
      final cellular = build(
        async,
        cellular: true,
        networkChanges: network.stream,
      );
      unawaited(cellular.scheduler.start());
      async.flushMicrotasks();
      network.add(null);
      async.flushMicrotasks();
      async.elapse(const Duration(seconds: 10));
      expect(cellular.host.rounds, isEmpty, reason: '蜂窝 0 广播 / 0 轮次');
      cellular.scheduler.dispose();
    });
  });

  test('对端公告：1s 去抖 + 10s 冷却（窗口内多次只跑一轮）', () {
    fakeAsync((async) {
      final sightings = StreamController<void>.broadcast();
      final env = build(async, peerSightings: sightings.stream);
      addTearDown(sightings.close);
      unawaited(env.scheduler.start());
      async.flushMicrotasks();

      sightings.add(null);
      async.flushMicrotasks();
      async.elapse(const Duration(milliseconds: 900));
      expect(env.host.rounds, isEmpty);
      async.elapse(const Duration(milliseconds: 200));
      expect(env.host.rounds, hasLength(1));
      expect(env.host.rounds.single.trigger, SyncTrigger.discovery);

      // 冷却期内再次公告：延后到 10s 冷却结束，不在窗口内重复跑。
      sightings.add(null);
      async.flushMicrotasks();
      async.elapse(const Duration(seconds: 1));
      expect(env.host.rounds, hasLength(1), reason: '冷却未到不跑');
      async.elapse(const Duration(milliseconds: 8500));
      expect(env.host.rounds, hasLength(1), reason: '仍在 10s 冷却内');
      async.elapse(const Duration(seconds: 1));
      expect(env.host.rounds, hasLength(2));
      expect(env.host.rounds.last.trigger, SyncTrigger.discovery);
      env.scheduler.dispose();
    });
  });

  test('重连阶梯：5s / 20s / 60s / 180s；contactedLan 立即取消', () {
    fakeAsync((async) {
      enableLanPeer(async);
      final env = build(async);
      env.host.contacted = false;
      unawaited(env.scheduler.start());
      async.flushMicrotasks();

      unawaited(env.scheduler.onNetworkChanged());
      async.flushMicrotasks();
      // 1.5s 网络轮 + 5s 阶梯第一档。
      async.elapse(const Duration(milliseconds: 1500));
      expect(env.host.rounds, hasLength(1));
      expect(env.host.rounds.single.trigger, SyncTrigger.network);

      async.elapse(const Duration(milliseconds: 3500));
      expect(env.host.rounds, hasLength(2));
      expect(env.host.rounds.last.trigger, SyncTrigger.discovery);

      async.elapse(const Duration(seconds: 20));
      expect(env.host.rounds, hasLength(3), reason: '第二档 20s');
      async.elapse(const Duration(seconds: 60));
      expect(env.host.rounds, hasLength(4), reason: '第三档 60s');

      // 下一档（180s）接触到 LAN 对端：阶梯立即取消，不再有后续轮次。
      env.host.contactedLan = true;
      async.elapse(const Duration(seconds: 180));
      expect(env.host.rounds, hasLength(5), reason: '第四档 180s');
      env.host.contactedLan = false;
      // 空闲唤醒（≥10 分钟）会允许重新 arm；这里只验证取消后不再有阶梯轮次。
      async.elapse(const Duration(minutes: 5));
      expect(env.host.rounds, hasLength(5), reason: 'contactedLan 后取消阶梯');
      env.scheduler.dispose();
    });
  });

  test('重连阶梯：后台取消且零定时器', () {
    fakeAsync((async) {
      enableLanPeer(async);
      final env = build(async);
      env.host.contacted = false;
      unawaited(env.scheduler.start());
      async.flushMicrotasks();

      unawaited(env.scheduler.onNetworkChanged());
      async.flushMicrotasks();
      expect(env.scheduler.hasPendingTimer, isTrue);

      env.scheduler.onAppHidden();
      async.flushMicrotasks();
      expect(env.scheduler.hasPendingTimer, isFalse, reason: '后台零定时');
      async.elapse(const Duration(hours: 1));
      expect(env.host.rounds, isEmpty);
      env.scheduler.dispose();
    });
  });

  test('回前台 resume 零对端：即使没有本地变更（push=false）也重新 arm 阶梯', () {
    fakeAsync((async) {
      enableLanPeer(async);
      final env = build(async);
      env.host.contacted = false;
      unawaited(env.scheduler.start());
      async.flushMicrotasks();

      env.scheduler.onAppHidden();
      async.flushMicrotasks();
      env.scheduler.onAppVisible();
      async.flushMicrotasks();
      expect(env.host.rounds, hasLength(1));
      expect(env.host.rounds.single.trigger, SyncTrigger.resume);
      expect(env.host.rounds.single.push, isFalse, reason: '无本地变更只拉不推');

      // resume 轮的零对端接触结果仍会 arm 阶梯。
      async.elapse(const Duration(seconds: 5));
      expect(env.host.rounds, hasLength(2));
      expect(env.host.rounds.last.trigger, SyncTrigger.discovery);
      env.scheduler.dispose();
    });
  });

  test('启动后首轮零对端：同样 arm 重连阶梯', () {
    fakeAsync((async) {
      enableLanPeer(async);
      final env = build(async);
      env.host.contacted = false;
      unawaited(env.scheduler.start());
      async.flushMicrotasks();

      unawaited(env.scheduler.syncStartup());
      async.flushMicrotasks();
      expect(env.host.rounds, hasLength(1));
      expect(env.host.rounds.single.trigger, SyncTrigger.startup);

      async.elapse(const Duration(seconds: 5));
      expect(env.host.rounds, hasLength(2));
      expect(env.host.rounds.last.trigger, SyncTrigger.discovery);
      env.scheduler.dispose();
    });
  });

  test('配置缺失（retryable=false）零对端：不进入重连阶梯', () {
    fakeAsync((async) {
      enableLanPeer(async);
      final env = build(async);
      env.host.contacted = false;
      env.host.retryable = false;
      unawaited(env.scheduler.start());
      async.flushMicrotasks();

      unawaited(env.scheduler.syncStartup());
      async.flushMicrotasks();
      expect(env.host.rounds, hasLength(1));

      // 未设置口令时重连阶梯解决不了问题：5s / 20s / 60s 档都不该跑。
      async.elapse(const Duration(minutes: 1));
      expect(env.host.rounds, hasLength(1), reason: '配置缺失不能按零对端进入重连阶梯');
      env.scheduler.dispose();
    });
  });

  test('轮次串行：上一轮未结束时公告 pending，结束后补一轮', () {
    fakeAsync((async) {
      final env = build(async);
      unawaited(env.scheduler.start());
      async.flushMicrotasks();

      env.host.roundGate = Completer<void>();
      unawaited(env.scheduler.syncStartup());
      async.flushMicrotasks();
      expect(env.host.rounds, isEmpty, reason: '启动轮正在跑');

      env.scheduler.notifyPeerSighted();
      async.elapse(const Duration(seconds: 1));
      expect(env.host.rounds, isEmpty, reason: '不并发跑第二轮');

      env.host.roundGate!.complete();
      async.flushMicrotasks();
      expect(env.host.rounds, hasLength(1));
      expect(env.host.rounds.single.trigger, SyncTrigger.startup);

      // pending 的公告在本轮结束后重新走 1s 去抖并补跑。
      async.elapse(const Duration(seconds: 1));
      expect(env.host.rounds, hasLength(2));
      expect(env.host.rounds.last.trigger, SyncTrigger.discovery);
      env.scheduler.dispose();
    });
  });

  group('SyncSchedulePolicy', () {
    test('powerSaveActive：系统省电或低电量未充电，充电中不触发', () {
      final cases =
          <
            ({
              String name,
              bool systemPowerSave,
              bool batteryLow,
              bool charging,
              bool expected,
            })
          >[
            (
              name: '系统省电模式',
              systemPowerSave: true,
              batteryLow: false,
              charging: false,
              expected: true,
            ),
            (
              name: '低电量未充电',
              systemPowerSave: false,
              batteryLow: true,
              charging: false,
              expected: true,
            ),
            (
              name: '低电量但充电中',
              systemPowerSave: false,
              batteryLow: true,
              charging: true,
              expected: false,
            ),
            (
              name: '电量正常',
              systemPowerSave: false,
              batteryLow: false,
              charging: false,
              expected: false,
            ),
          ];
      for (final item in cases) {
        expect(
          SyncSchedulePolicy.powerSaveActive(
            systemPowerSave: item.systemPowerSave,
            batteryLow: item.batteryLow,
            charging: item.charging,
          ),
          item.expected,
          reason: item.name,
        );
      }
    });

    test('level：省电 > 后台 > 正在播放 / 交互窗口内活跃 > 空闲', () {
      const windowMs = 60000;
      final cases =
          <
            ({
              String name,
              bool powerSave,
              bool visible,
              bool playing,
              int idleForMs,
              SyncLevel expected,
            })
          >[
            (
              name: '省电压过可见与播放',
              powerSave: true,
              visible: true,
              playing: true,
              idleForMs: 0,
              expected: SyncLevel.powerSave,
            ),
            (
              name: '省电压过不可见与超窗',
              powerSave: true,
              visible: false,
              playing: false,
              idleForMs: windowMs + 1,
              expected: SyncLevel.powerSave,
            ),
            (
              name: '不可见 + 正在播放仍是后台',
              powerSave: false,
              visible: false,
              playing: true,
              idleForMs: 0,
              expected: SyncLevel.background,
            ),
            (
              name: '不可见压过交互窗口',
              powerSave: false,
              visible: false,
              playing: false,
              idleForMs: 0,
              expected: SyncLevel.background,
            ),
            (
              name: '正在播放压过超窗',
              powerSave: false,
              visible: true,
              playing: true,
              idleForMs: windowMs + 1,
              expected: SyncLevel.active,
            ),
            (
              name: '交互窗口起点活跃',
              powerSave: false,
              visible: true,
              playing: false,
              idleForMs: 0,
              expected: SyncLevel.active,
            ),
            (
              name: '交互窗口边界仍活跃',
              powerSave: false,
              visible: true,
              playing: false,
              idleForMs: windowMs,
              expected: SyncLevel.active,
            ),
            (
              name: '超过交互窗口即空闲',
              powerSave: false,
              visible: true,
              playing: false,
              idleForMs: windowMs + 1,
              expected: SyncLevel.idle,
            ),
          ];
      for (final item in cases) {
        expect(
          SyncSchedulePolicy.level(
            powerSaveActive: item.powerSave,
            visible: item.visible,
            playing: item.playing,
            idleForMs: item.idleForMs,
            activeWindowMs: windowMs,
          ),
          item.expected,
          reason: item.name,
        );
      }
    });

    test('autoSyncAllowed：同步关闭 / 省电 / 蜂窝暂停拦截，其余放行', () {
      final cases =
          <
            ({
              String name,
              bool syncEnabled,
              bool powerSave,
              bool cellular,
              SyncCellularPolicy policy,
              bool expected,
            })
          >[
            (
              name: '同步关闭',
              syncEnabled: false,
              powerSave: false,
              cellular: false,
              policy: SyncCellularPolicy.auto,
              expected: false,
            ),
            (
              name: '同步关闭压过其它允许条件',
              syncEnabled: false,
              powerSave: false,
              cellular: true,
              policy: SyncCellularPolicy.auto,
              expected: false,
            ),
            (
              name: '省电 + Wi-Fi',
              syncEnabled: true,
              powerSave: true,
              cellular: false,
              policy: SyncCellularPolicy.auto,
              expected: false,
            ),
            (
              name: '蜂窝 + 自动策略',
              syncEnabled: true,
              powerSave: false,
              cellular: true,
              policy: SyncCellularPolicy.auto,
              expected: true,
            ),
            (
              name: '蜂窝 + 暂停策略',
              syncEnabled: true,
              powerSave: false,
              cellular: true,
              policy: SyncCellularPolicy.pause,
              expected: false,
            ),
            (
              name: 'Wi-Fi 不受蜂窝暂停策略影响',
              syncEnabled: true,
              powerSave: false,
              cellular: false,
              policy: SyncCellularPolicy.pause,
              expected: true,
            ),
          ];
      for (final item in cases) {
        expect(
          SyncSchedulePolicy.autoSyncAllowed(
            syncEnabled: item.syncEnabled,
            powerSaveActive: item.powerSave,
            cellular: item.cellular,
            cellularPolicy: item.policy,
          ),
          item.expected,
          reason: item.name,
        );
      }
    });

    test('antiEntropyAllowed：非蜂窝、非省电且充电或前台可见', () {
      final cases =
          <
            ({
              String name,
              bool cellular,
              bool powerSave,
              bool charging,
              bool visible,
              bool expected,
            })
          >[
            (
              name: 'Wi-Fi + 充电 + 后台',
              cellular: false,
              powerSave: false,
              charging: true,
              visible: false,
              expected: true,
            ),
            (
              name: 'Wi-Fi + 不充电 + 前台',
              cellular: false,
              powerSave: false,
              charging: false,
              visible: true,
              expected: true,
            ),
            (
              name: 'Wi-Fi + 充电 + 前台',
              cellular: false,
              powerSave: false,
              charging: true,
              visible: true,
              expected: true,
            ),
            (
              name: 'Wi-Fi + 不充电 + 后台',
              cellular: false,
              powerSave: false,
              charging: false,
              visible: false,
              expected: false,
            ),
            (
              name: '蜂窝即使充电且前台',
              cellular: true,
              powerSave: false,
              charging: true,
              visible: true,
              expected: false,
            ),
            (
              name: '省电即使 Wi-Fi 充电且前台',
              cellular: false,
              powerSave: true,
              charging: true,
              visible: true,
              expected: false,
            ),
          ];
      for (final item in cases) {
        expect(
          SyncSchedulePolicy.antiEntropyAllowed(
            cellular: item.cellular,
            powerSaveActive: item.powerSave,
            charging: item.charging,
            visible: item.visible,
          ),
          item.expected,
          reason: item.name,
        );
      }
    });

    test('cellularScope：仅蜂窝 + auto 限制为小类别', () {
      final cases =
          <
            ({
              String name,
              bool cellular,
              SyncCellularPolicy policy,
              bool restricted,
            })
          >[
            (
              name: '蜂窝 + 自动',
              cellular: true,
              policy: SyncCellularPolicy.auto,
              restricted: true,
            ),
            (
              name: '蜂窝 + 暂停',
              cellular: true,
              policy: SyncCellularPolicy.pause,
              restricted: false,
            ),
            (
              name: 'Wi-Fi + 自动',
              cellular: false,
              policy: SyncCellularPolicy.auto,
              restricted: false,
            ),
            (
              name: 'Wi-Fi + 暂停',
              cellular: false,
              policy: SyncCellularPolicy.pause,
              restricted: false,
            ),
          ];
      for (final item in cases) {
        final scope = SyncSchedulePolicy.cellularScope(
          cellular: item.cellular,
          cellularPolicy: item.policy,
        );
        expect(scope.restricted, item.restricted, reason: item.name);
        if (item.restricted) {
          expect(scope.onlyCategories, SyncSchedulePolicy.smallCategories);
          expect(scope.onlyCategories, SyncScheduler.smallCategories);
        } else {
          expect(scope.onlyCategories, isNull, reason: item.name);
        }
      }
    });

    test('reconnectEligible：全部前置条件满足才允许重连阶梯', () {
      bool resolve({
        bool foreground = true,
        bool syncEnabled = true,
        bool powerSave = false,
        bool cellular = false,
        bool lanEnabled = true,
        bool hasKnownPeer = true,
      }) => SyncSchedulePolicy.reconnectEligible(
        foreground: foreground,
        syncEnabled: syncEnabled,
        powerSaveActive: powerSave,
        cellular: cellular,
        lanEnabled: lanEnabled,
        hasKnownPeer: hasKnownPeer,
      );

      expect(resolve(), isTrue, reason: '全部条件满足');
      final blockers = <({String name, bool Function() check})>[
        (name: '前台不可见', check: () => resolve(foreground: false)),
        (name: '同步关闭', check: () => resolve(syncEnabled: false)),
        (name: '省电等级', check: () => resolve(powerSave: true)),
        (name: '移动数据', check: () => resolve(cellular: true)),
        (name: '未启用 LAN', check: () => resolve(lanEnabled: false)),
        (name: '无已知端点或手动对端', check: () => resolve(hasKnownPeer: false)),
      ];
      for (final item in blockers) {
        expect(item.check(), isFalse, reason: item.name);
      }
    });

    test('scheduledRound：触发原因决定强制发现与 anti-entropy', () {
      const forcing = {
        SyncTrigger.manual,
        SyncTrigger.startup,
        SyncTrigger.resume,
        SyncTrigger.network,
        SyncTrigger.check,
      };
      for (final trigger in SyncTrigger.values) {
        final plan = SyncSchedulePolicy.scheduledRound(
          trigger: trigger,
          cellular: false,
          cellularPolicy: SyncCellularPolicy.auto,
          powerSaveActive: false,
          charging: true,
          visible: true,
        );
        expect(plan.trigger, trigger);
        expect(
          plan.forceDiscovery,
          forcing.contains(trigger),
          reason: '${trigger.name} 的强制发现资格',
        );
        expect(
          plan.antiEntropy,
          trigger != SyncTrigger.check,
          reason: '${trigger.name} 的 anti-entropy 资格',
        );
        expect(plan.cellularScope, SyncCellularScope.unrestricted);
        expect(plan.onlyCategories, isNull);
      }

      // 打开同步页的检查轮即使环境允许 anti-entropy 也不启用全量兜底。
      final check = SyncSchedulePolicy.scheduledRound(
        trigger: SyncTrigger.check,
        cellular: false,
        cellularPolicy: SyncCellularPolicy.auto,
        powerSaveActive: false,
        charging: true,
        visible: true,
      );
      expect(check.antiEntropy, isFalse);

      // 非检查轮受当前环境约束：不充电且后台不可见、或处于蜂窝时都不允许。
      for (final cellular in [false, true]) {
        final disabled = SyncSchedulePolicy.scheduledRound(
          trigger: SyncTrigger.timer,
          cellular: cellular,
          cellularPolicy: SyncCellularPolicy.auto,
          powerSaveActive: false,
          charging: false,
          visible: false,
        );
        expect(disabled.antiEntropy, isFalse, reason: 'cellular=$cellular');
      }
      final powerSave = SyncSchedulePolicy.scheduledRound(
        trigger: SyncTrigger.timer,
        cellular: false,
        cellularPolicy: SyncCellularPolicy.auto,
        powerSaveActive: true,
        charging: true,
        visible: true,
      );
      expect(powerSave.antiEntropy, isFalse, reason: '省电不启用 anti-entropy');
    });

    test('scheduledRound：当前环境决定类别范围', () {
      final cellularAuto = SyncSchedulePolicy.scheduledRound(
        trigger: SyncTrigger.timer,
        cellular: true,
        cellularPolicy: SyncCellularPolicy.auto,
        powerSaveActive: false,
        charging: false,
        visible: true,
      );
      expect(cellularAuto.cellularScope, SyncCellularScope.smallOnly);
      expect(cellularAuto.onlyCategories, SyncScheduler.smallCategories);
      expect(cellularAuto.forceDiscovery, isFalse);
      expect(cellularAuto.antiEntropy, isFalse);

      final cellularPaused = SyncSchedulePolicy.scheduledRound(
        trigger: SyncTrigger.manual,
        cellular: true,
        cellularPolicy: SyncCellularPolicy.pause,
        powerSaveActive: false,
        charging: true,
        visible: true,
      );
      expect(cellularPaused.cellularScope, SyncCellularScope.unrestricted);
      expect(cellularPaused.onlyCategories, isNull);
      expect(cellularPaused.forceDiscovery, isTrue);

      for (final policy in SyncCellularPolicy.values) {
        final wifi = SyncSchedulePolicy.scheduledRound(
          trigger: SyncTrigger.debounce,
          cellular: false,
          cellularPolicy: policy,
          powerSaveActive: false,
          charging: false,
          visible: true,
        );
        expect(wifi.cellularScope, SyncCellularScope.unrestricted);
        expect(wifi.onlyCategories, isNull, reason: 'policy=${policy.name}');
      }
    });

    test('idleWakeAction：无变更且不允许 anti-entropy 时只增长退避', () {
      final cases =
          <
            ({
              String name,
              bool dirty,
              bool cellular,
              bool powerSave,
              bool charging,
              bool visible,
              SyncIdleWakeAction expected,
            })
          >[
            (
              name: '蜂窝 + 无本地变更（即使充电可见）',
              dirty: false,
              cellular: true,
              powerSave: false,
              charging: true,
              visible: true,
              expected: SyncIdleWakeAction.growBackoff,
            ),
            (
              name: 'Wi-Fi + 不充电 + 后台不可见',
              dirty: false,
              cellular: false,
              powerSave: false,
              charging: false,
              visible: false,
              expected: SyncIdleWakeAction.growBackoff,
            ),
            (
              name: 'Wi-Fi + 省电',
              dirty: false,
              cellular: false,
              powerSave: true,
              charging: true,
              visible: true,
              expected: SyncIdleWakeAction.growBackoff,
            ),
            (
              name: '蜂窝 + 有本地变更',
              dirty: true,
              cellular: true,
              powerSave: false,
              charging: false,
              visible: true,
              expected: SyncIdleWakeAction.runRound,
            ),
            (
              name: 'Wi-Fi + 无变更但充电（后台）',
              dirty: false,
              cellular: false,
              powerSave: false,
              charging: true,
              visible: false,
              expected: SyncIdleWakeAction.runRound,
            ),
            (
              name: 'Wi-Fi + 无变更但前台可见',
              dirty: false,
              cellular: false,
              powerSave: false,
              charging: false,
              visible: true,
              expected: SyncIdleWakeAction.runRound,
            ),
          ];
      for (final item in cases) {
        expect(
          SyncSchedulePolicy.idleWakeAction(
            dirty: item.dirty,
            cellular: item.cellular,
            powerSaveActive: item.powerSave,
            charging: item.charging,
            visible: item.visible,
          ),
          item.expected,
          reason: item.name,
        );
      }
    });
  });
}

/// 记录每轮请求的假宿主：轮次经真实队列执行，待发类别也由队列清理。
class RecordingSyncSchedulerHost implements SyncSchedulerHost {
  RecordingSyncSchedulerHost({
    required this.enabledCategories,
    required this.clock,
  }) {
    queue = SyncRoundQueue(
      runRound: _runRound,
      enabledCategories: enabledCategories,
    );
  }

  final Set<SyncCategory> Function() enabledCategories;
  final int Function() clock;

  late final SyncRoundQueue queue;

  final List<({SyncTrigger trigger, bool push, Set<SyncCategory>? categories})>
  rounds = [];

  bool enabled = true;

  /// 下一轮报告失败（验证待发标记保留）。
  bool failNext = false;

  /// 下一轮报告是否接触到对端（默认 true = 不触发零对端阶梯）。
  bool contacted = true;

  /// 下一轮是否接触到局域网对端（阶梯取消判据）。
  bool contactedLan = false;

  /// 下一轮失败是否值得重连（配置缺失时为 false）。
  bool retryable = true;

  /// 非空时 `runSyncRound` 先等这个 Completer（验证串行守卫）。
  Completer<void>? roundGate;

  /// 最近一轮的 anti-entropy 开关（验证环境策略）。
  bool lastAntiEntropy = false;

  @override
  bool get syncEnabled => enabled;

  @override
  Future<SyncRunOutcome> runSyncRound({
    required SyncTrigger trigger,
    required bool push,
    required bool antiEntropy,
    Set<SyncCategory>? onlyCategories,
  }) async {
    await queue.run(
      trigger: trigger,
      push: push,
      antiEntropy: antiEntropy,
      onlyCategories: onlyCategories,
    );
    return SyncRunOutcome(
      contacted: contacted,
      contactedLan: contactedLan,
      retryable: retryable,
    );
  }

  Future<SyncRoundReport> _runRound(SyncQueuedRound round) async {
    final gate = roundGate;
    if (gate != null) await gate.future;
    rounds.add((
      trigger: round.trigger,
      push: round.push,
      categories: round.onlyCategories,
    ));
    lastAntiEntropy = round.antiEntropy;
    final failed = failNext;
    failNext = false;
    final seen = contacted ? 1 : 0;
    final now = clock();
    return SyncRoundReport(
      trigger: round.trigger,
      startedAt: now,
      finishedAt: now,
      outcome: failed
          ? SyncOutcome.failed
          : (contacted ? SyncOutcome.ok : SyncOutcome.noPeers),
      transports: [
        SyncTransportReport(
          kind: SyncTransportKind.lan,
          enabled: true,
          running: true,
          peersSeen: seen,
          pushed: seen,
          failedPushes: failed ? 1 : 0,
        ),
      ],
    );
  }
}

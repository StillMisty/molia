import 'package:flutter_test/flutter_test.dart';
import 'package:molia/services/window/single_instance.dart';

/// 单实例纯策略与 nativeapi 后端缝：角色、跳过策略、失败降级、事件路由。
void main() {
  group('SingleInstancePolicy', () {
    test('桌面、非 debug、未关闭才启用', () {
      bool enabled({
        bool supported = true,
        bool debug = false,
        bool disabled = false,
      }) => SingleInstancePolicy(
        supported: supported,
        debugBuild: debug,
        disabled: disabled,
      ).shouldEnforce;

      expect(enabled(), isTrue);
      expect(enabled(supported: false), isFalse);
      expect(enabled(debug: true), isFalse, reason: '上游 hot restart 缺陷');
      expect(enabled(disabled: true), isFalse);
    });
  });

  group('SingleInstance.acquire', () {
    test('不支持的平台不碰后端，按主实例继续', () async {
      final backend = _FakeBackend();
      final instance = _instance(
        backend: backend,
        policy: const SingleInstancePolicy(
          supported: false,
          debugBuild: false,
          disabled: false,
        ),
      );

      expect(await instance.acquire(), SingleInstanceRole.primary);
      expect(backend.installCalls, 0);
      expect(backend.requestCalls, 0);
    });

    test('debug 构建不碰后端', () async {
      final backend = _FakeBackend();
      final instance = _instance(
        backend: backend,
        policy: const SingleInstancePolicy(
          supported: true,
          debugBuild: true,
          disabled: false,
        ),
      );

      expect(await instance.acquire(), SingleInstanceRole.primary);
      expect(backend.installCalls, 0);
      expect(backend.requestCalls, 0);
    });

    test('环境变量关闭不碰后端', () async {
      final backend = _FakeBackend();
      final instance = _instance(
        backend: backend,
        policy: const SingleInstancePolicy(
          supported: true,
          debugBuild: false,
          disabled: true,
        ),
      );

      expect(await instance.acquire(), SingleInstanceRole.primary);
      expect(backend.installCalls, 0);
      expect(backend.requestCalls, 0);
    });

    test('后端不支持时按主实例继续', () async {
      final backend = _FakeBackend(supported: false);
      final instance = _instance(backend: backend);

      expect(await instance.acquire(), SingleInstanceRole.primary);
      expect(backend.installCalls, 0);
      expect(backend.requestCalls, 0);
    });

    test('拿到锁是 primary，被拒绝是 secondary', () async {
      final primaryBackend = _FakeBackend(acquired: true);
      expect(
        await _instance(backend: primaryBackend).acquire(),
        SingleInstanceRole.primary,
      );
      expect(primaryBackend.requestCalls, 1);
      expect(primaryBackend.lockHeld, isTrue);

      final secondaryBackend = _FakeBackend(acquired: false);
      expect(
        await _instance(backend: secondaryBackend).acquire(),
        SingleInstanceRole.secondary,
      );
      expect(secondaryBackend.lockHeld, isFalse);
    });

    test('请求锁抛错时按主实例继续', () async {
      final backend = _FakeBackend(throwOnRequest: true);
      expect(
        await _instance(backend: backend).acquire(),
        SingleInstanceRole.primary,
      );
    });

    test('监听安装失败时按主实例继续', () async {
      final backend = _FakeBackend(throwOnInstall: true);
      expect(
        await _instance(backend: backend).acquire(),
        SingleInstanceRole.primary,
      );
      expect(backend.requestCalls, 0);
    });

    test('第二实例事件走注入的显示钩子', () async {
      final backend = _FakeBackend();
      var shows = 0;
      final instance = _instance(
        backend: backend,
        showWindow: () async => shows++,
      );

      await instance.acquire();
      expect(shows, 0);
      backend.emitSecondInstance();
      await pumpEventQueue();
      expect(shows, 1);
    });

    test('release 幂等并移除后端监听', () async {
      final backend = _FakeBackend();
      final instance = _instance(backend: backend);

      await instance.release();
      expect(backend.releaseCalls, 0, reason: '没有装过监听 / 锁时是空操作');

      await instance.acquire();
      expect(backend.listenerInstalled, isTrue);

      await instance.release();
      await instance.release();
      expect(backend.releaseCalls, 1);
      expect(backend.listenerInstalled, isFalse);
      expect(backend.lockHeld, isFalse);
    });
  });
}

SingleInstance _instance({
  required _FakeBackend backend,
  SingleInstancePolicy policy = const SingleInstancePolicy(
    supported: true,
    debugBuild: false,
    disabled: false,
  ),
  Future<void> Function()? showWindow,
}) {
  return SingleInstance(
    backend: backend,
    policy: policy,
    showWindow: showWindow ?? () async {},
  );
}

class _FakeBackend implements SingleInstanceBackend {
  _FakeBackend({
    this.supported = true,
    this.acquired = true,
    this.throwOnRequest = false,
    this.throwOnInstall = false,
  });

  final bool supported;
  final bool acquired;
  final bool throwOnRequest;
  final bool throwOnInstall;

  int installCalls = 0;
  int requestCalls = 0;
  int releaseCalls = 0;
  bool listenerInstalled = false;
  bool lockHeld = false;
  void Function()? _onSecondInstance;

  @override
  bool get isSupported => supported;

  @override
  Future<void> installSecondInstanceListener(
    void Function() onSecondInstance,
  ) async {
    installCalls++;
    if (throwOnInstall) throw StateError('listener unavailable');
    _onSecondInstance = onSecondInstance;
    listenerInstalled = true;
  }

  @override
  bool requestLock(String identifier, {required List<String> arguments}) {
    requestCalls++;
    if (throwOnRequest) throw StateError('lock unavailable');
    lockHeld = acquired;
    return acquired;
  }

  @override
  void release() {
    releaseCalls++;
    listenerInstalled = false;
    lockHeld = false;
    _onSecondInstance = null;
  }

  void emitSecondInstance() => _onSecondInstance?.call();
}

import 'package:flutter_test/flutter_test.dart';
import 'package:molia/app/bootstrap/wiring/local_library_gate.dart';
import 'package:molia/services/app_presence.dart';

void main() {
  test('托盘存在态：可见启动保持惰性；隐藏 / 最小化暂停，恢复可见补跑', () async {
    final presence = AppPresence();
    var pauses = 0;
    var resumes = 0;
    LocalLibraryBackgroundGate(
      onPause: () => pauses++,
      onResume: () async => resumes++,
      presence: presence,
    ).wirePresence();

    expect(pauses, 0);
    expect(resumes, 0);

    presence.markTrayHidden();
    expect(pauses, 1);
    presence.markVisible();
    await pumpEventQueue();
    expect(resumes, 1);

    presence.markMinimized();
    expect(pauses, 2);
    presence.markVisible();
    await pumpEventQueue();
    expect(resumes, 2);
  });

  test('初始后台：绑定立即暂停，恢复可见才补跑', () async {
    final presence = AppPresence(AppPresenceState.trayHidden);
    var pauses = 0;
    var resumes = 0;
    LocalLibraryBackgroundGate(
      onPause: () => pauses++,
      onResume: () async => resumes++,
      presence: presence,
    ).wirePresence();

    expect(pauses, 1);
    expect(resumes, 0);
    presence.markVisible();
    await pumpEventQueue();
    expect(resumes, 1);
  });

  test('forProvider 工厂：前台可见不读取 provider，首次后台动作才惰性解析', () {
    final presence = AppPresence();
    var reads = 0;
    final gate = LocalLibraryBackgroundGate.forProvider(() {
      reads++;
      throw StateError('不应在可见启动时读取');
    }, presence: presence);

    gate.wirePresence();
    expect(reads, 0);
    expect(gate.onAppBackground, throwsStateError);
    expect(reads, 1);
  });

  test('生命周期移动端：后台冷启动构造后同回合暂停，恢复总是补跑', () async {
    final presence = AppPresence();
    var pauses = 0;
    var resumes = 0;
    final gate = LocalLibraryBackgroundGate(
      onPause: () => pauses++,
      onResume: () async => resumes++,
      presence: presence,
    );
    final lifecycle = LocalLibraryLifecycleGate(
      mobilePowerPolicy: true,
      initiallyForeground: false,
      gate: gate,
    );
    expect(pauses, 1, reason: '后台冷启动立即暂停，防抖计时器来不及触发');

    presence.markMinimized();
    await lifecycle.onAppResumed();
    expect(resumes, 1, reason: '移动端 Presence 不驱动恢复，生命周期恢复总是补跑');
  });

  test('生命周期桌面：系统隐藏暂停；最小化 / 托盘 resumed 不提前恢复', () async {
    final presence = AppPresence();
    var pauses = 0;
    var resumes = 0;
    final gate = LocalLibraryBackgroundGate(
      onPause: () => pauses++,
      onResume: () async => resumes++,
      presence: presence,
    );
    final lifecycle = LocalLibraryLifecycleGate(
      mobilePowerPolicy: false,
      initiallyForeground: true,
      gate: gate,
    );
    expect(pauses, 0);
    expect(resumes, 0);

    lifecycle.onAppBackground();
    expect(pauses, 1, reason: '桌面系统隐藏（非 AppPresence）同样暂停');

    presence.markMinimized();
    await lifecycle.onAppResumed();
    expect(resumes, 0, reason: '最小化时平台 resumed 不能提前恢复');

    presence.markTrayHidden();
    await lifecycle.onAppResumed();
    expect(resumes, 0, reason: '托盘隐藏时平台 resumed 不能提前恢复');

    presence.markVisible();
    await lifecycle.onAppResumed();
    expect(resumes, 1);
  });
}

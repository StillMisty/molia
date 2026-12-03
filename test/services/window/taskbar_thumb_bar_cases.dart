import 'package:flutter_test/flutter_test.dart';
import 'package:molia/services/window/taskbar_thumb_bar.dart';
import 'package:molia/services/window/tray_menu_labels.dart';

/// Windows 任务栏按钮 / 进度的纯映射与 nativeapi host 缝（Linux 可测）。
void main() {
  const labels = TrayMenuLabels(
    showWindow: 'Show window',
    menuTitle: 'Playback',
    play: 'Play',
    pause: 'Pause',
    previous: 'Previous track',
    next: 'Next track',
    addFavorite: 'Add to favorites',
    removeFavorite: 'Remove from favorites',
    quit: 'Quit',
  );

  test('无曲目时四个按钮整体禁用，顺序与图标正确', () async {
    final host = _FakeHost();
    final bar = TaskbarThumbBar(host: host);
    bar.setPlaybackState(hasTrack: false, isPlaying: false);
    await bar.init(
      labels: labels,
      onTogglePlay: () {},
      onPrevious: () {},
      onNext: () {},
      onToggleFavorite: () {},
    );

    final buttons = host.attached!;
    expect(buttons.map((button) => button.action), [
      TaskbarButtonAction.favorite,
      TaskbarButtonAction.previous,
      TaskbarButtonAction.playPause,
      TaskbarButtonAction.next,
    ]);
    expect(buttons.every((button) => !button.enabled), isTrue);
    expect(buttons[0].icon, TaskbarButtonIcon.favorite);
    expect(buttons[1].icon, TaskbarButtonIcon.previous);
    expect(buttons[2].icon, TaskbarButtonIcon.play);
    expect(buttons[3].icon, TaskbarButtonIcon.next);
    expect(buttons[1].tooltip, labels.previous);
    expect(buttons[2].tooltip, labels.play);
    expect(buttons[3].tooltip, labels.next);
  });

  test('有曲目时可用；播放 / 收藏 / 语言变化只更新对应字段', () async {
    final host = _FakeHost();
    final bar = TaskbarThumbBar(host: host);
    bar.setPlaybackState(hasTrack: true, isPlaying: false);
    bar.setFavorite(false);
    await bar.init(
      labels: labels,
      onTogglePlay: () {},
      onPrevious: () {},
      onNext: () {},
      onToggleFavorite: () {},
    );
    expect(host.attached!.every((button) => button.enabled), isTrue);

    bar.setPlaybackState(hasTrack: true, isPlaying: true);
    await pumpEventQueue();
    expect(host.updates, hasLength(1));
    expect(host.updates.last[2].icon, TaskbarButtonIcon.pause);
    expect(host.updates.last[2].tooltip, labels.pause);
    expect(host.updates.last[0].icon, TaskbarButtonIcon.favorite);

    bar.setFavorite(true);
    await pumpEventQueue();
    expect(host.updates, hasLength(2));
    expect(host.updates.last[0].icon, TaskbarButtonIcon.favoriteOn);
    expect(host.updates.last[0].tooltip, labels.removeFavorite);

    const localized = TrayMenuLabels(
      showWindow: '显示窗口',
      menuTitle: '播放',
      play: '播放',
      pause: '暂停',
      previous: '上一首',
      next: '下一首',
      addFavorite: '收藏',
      removeFavorite: '取消收藏',
      quit: '退出',
    );
    bar.setLabels(localized);
    await pumpEventQueue();
    expect(host.updates, hasLength(3));
    expect(host.updates.last[1].tooltip, localized.previous);
    expect(host.updates.last[2].tooltip, localized.pause);
    expect(host.updates.last[3].tooltip, localized.next);

    // 相同状态不下发。
    bar.setPlaybackState(hasTrack: true, isPlaying: true);
    bar.setFavorite(true);
    bar.setLabels(localized);
    await pumpEventQueue();
    expect(host.updates, hasLength(3));
  });

  test('挂载期间完成的状态变化不会被吞掉', () async {
    final host = _FakeHost();
    final bar = TaskbarThumbBar(host: host);
    var plays = 0;
    host.onAttach = () => bar.setPlaybackState(hasTrack: true, isPlaying: true);
    await bar.init(
      labels: labels,
      onTogglePlay: () => plays++,
      onPrevious: () {},
      onNext: () {},
      onToggleFavorite: () {},
    );
    await pumpEventQueue();

    expect(plays, 0);
    expect(host.attached!.every((button) => button.enabled), isFalse);
    expect(host.updates, hasLength(1), reason: '挂载后补发挂载期间的状态');
    expect(
      host.updates.last.map((button) => button.enabled),
      everyElement(isTrue),
    );
    expect(host.updates.last[2].icon, TaskbarButtonIcon.pause);
  });

  test('点击分发到四个动作', () async {
    final host = _FakeHost();
    final bar = TaskbarThumbBar(host: host);
    var plays = 0;
    var previous = 0;
    var next = 0;
    var favorite = 0;
    await bar.init(
      labels: labels,
      onTogglePlay: () => plays++,
      onPrevious: () => previous++,
      onNext: () => next++,
      onToggleFavorite: () => favorite++,
    );

    host.click(TaskbarButtonAction.previous);
    host.click(TaskbarButtonAction.playPause);
    host.click(TaskbarButtonAction.next);
    host.click(TaskbarButtonAction.favorite);
    expect((plays, previous, next, favorite), (1, 1, 1, 1));
  });

  test('进度：未知时长 / 无曲目为 none，超出范围夹到 0–1', () async {
    final host = _FakeHost();
    final bar = TaskbarThumbBar(host: host);
    bar.setPlaybackState(hasTrack: true, isPlaying: true);
    await bar.init(
      labels: labels,
      onTogglePlay: () {},
      onPrevious: () {},
      onNext: () {},
      onToggleFavorite: () {},
    );

    bar.setProgress(
      position: const Duration(seconds: 30),
      duration: Duration.zero,
    );
    await pumpEventQueue();
    expect(host.progresses.last.mode, TaskbarProgressMode.none);

    bar.setProgress(
      position: const Duration(seconds: 120),
      duration: const Duration(seconds: 100),
    );
    await pumpEventQueue();
    expect(host.progresses.last.mode, TaskbarProgressMode.normal);
    expect(host.progresses.last.value, 1.0);

    bar.setProgress(
      position: const Duration(seconds: -5),
      duration: const Duration(seconds: 100),
    );
    await pumpEventQueue();
    expect(host.progresses.last.value, 0.0);

    bar.setPlaybackState(hasTrack: false, isPlaying: true);
    await pumpEventQueue();
    expect(host.progresses.last.mode, TaskbarProgressMode.none);
  });

  test('暂停保留当前进度；1% 内变化不重复调用', () async {
    final host = _FakeHost();
    final bar = TaskbarThumbBar(host: host);
    bar.setPlaybackState(hasTrack: true, isPlaying: true);
    await bar.init(
      labels: labels,
      onTogglePlay: () {},
      onPrevious: () {},
      onNext: () {},
      onToggleFavorite: () {},
    );

    bar.setProgress(
      position: const Duration(seconds: 50),
      duration: const Duration(seconds: 100),
    );
    await pumpEventQueue();
    expect(host.progresses.last.value, 0.5);
    final afterHalf = host.progresses.length;

    bar.setPlaybackState(hasTrack: true, isPlaying: false);
    await pumpEventQueue();
    expect(host.progresses, hasLength(afterHalf), reason: '暂停不改变进度值');
    expect(host.progresses.last.value, 0.5);
    expect(host.progresses.last.mode, TaskbarProgressMode.normal);

    bar.setProgress(
      position: const Duration(milliseconds: 50004),
      duration: const Duration(seconds: 100),
    );
    await pumpEventQueue();
    expect(host.progresses, hasLength(afterHalf), reason: '0.50004 仍量化到 50%');

    bar.setProgress(
      position: const Duration(milliseconds: 50600),
      duration: const Duration(seconds: 100),
    );
    await pumpEventQueue();
    expect(host.progresses, hasLength(afterHalf + 1));
    expect(host.progresses.last.value, closeTo(0.51, 1e-9));
  });

  test('不支持的平台是纯空操作', () async {
    final host = _FakeHost(supported: false);
    final bar = TaskbarThumbBar(host: host);
    expect(bar.isSupported, isFalse);

    bar.setLabels(labels);
    bar.setPlaybackState(hasTrack: true, isPlaying: true);
    bar.setFavorite(true);
    bar.setProgress(
      position: const Duration(seconds: 5),
      duration: const Duration(seconds: 10),
    );
    await bar.init(
      labels: labels,
      onTogglePlay: () {},
      onPrevious: () {},
      onNext: () {},
      onToggleFavorite: () {},
    );
    await pumpEventQueue();

    expect(host.attached, isNull);
    expect(host.updates, isEmpty);
    expect(host.progresses, isEmpty);
  });

  test('dispose 摘掉 host；之后状态变化不再下发', () async {
    final host = _FakeHost();
    final bar = TaskbarThumbBar(host: host);
    await bar.init(
      labels: labels,
      onTogglePlay: () {},
      onPrevious: () {},
      onNext: () {},
      onToggleFavorite: () {},
    );

    bar.dispose();
    await pumpEventQueue();
    expect(host.detachCalls, 1);

    bar.setPlaybackState(hasTrack: true, isPlaying: true);
    await pumpEventQueue();
    expect(host.updates, isEmpty);
  });

  test('图标资产按任务栏明暗主题选择', () {
    expect(
      taskbarIconAssetName(TaskbarButtonIcon.favoriteOn, lightTaskbar: true),
      'assets/icons/taskbar/favorite_on_light.png',
    );
    expect(
      taskbarIconAssetName(TaskbarButtonIcon.play, lightTaskbar: false),
      'assets/icons/taskbar/play_dark.png',
    );
  });

  group('按钮与 spec 配对', () {
    List<TaskbarButtonSpec> specs() => taskbarButtonsFor(
      labels: labels,
      hasTrack: true,
      isPlaying: true,
      isFavorite: false,
    );

    test('数量一致时按顺序配对', () {
      final pairs = pairTaskbarButtons(
        specs: specs(),
        buttons: const ['favorite', 'previous', 'playPause', 'next'],
      );

      expect(pairs, hasLength(4));
      expect(pairs.map((pair) => pair.button), [
        'favorite',
        'previous',
        'playPause',
        'next',
      ]);
      expect(pairs.map((pair) => pair.spec.action), [
        TaskbarButtonAction.favorite,
        TaskbarButtonAction.previous,
        TaskbarButtonAction.playPause,
        TaskbarButtonAction.next,
      ]);
    });

    test('任一按钮创建失败时返回空列表，调用方整体回滚', () {
      final pairs = pairTaskbarButtons(
        specs: specs(),
        buttons: const ['favorite', 'previous', 'playPause'],
      );

      expect(pairs, isEmpty, reason: '缺一个按钮时不能留下错位的部分配对');
    });

    test('主题刷新按配对读取图标，不会串到相邻按钮', () {
      final pairs = pairTaskbarButtons(
        specs: specs(),
        buttons: const ['favorite', 'previous', 'playPause', 'next'],
      );

      expect(taskbarThemeIconAssets(pairs: pairs, lightTaskbar: false), [
        'assets/icons/taskbar/favorite_dark.png',
        'assets/icons/taskbar/previous_dark.png',
        'assets/icons/taskbar/pause_dark.png',
        'assets/icons/taskbar/next_dark.png',
      ]);
      expect(taskbarThemeIconAssets(pairs: pairs, lightTaskbar: true), [
        'assets/icons/taskbar/favorite_light.png',
        'assets/icons/taskbar/previous_light.png',
        'assets/icons/taskbar/pause_light.png',
        'assets/icons/taskbar/next_light.png',
      ]);
    });
  });
}

class _FakeHost implements TaskbarButtonsHost {
  _FakeHost({this.supported = true});

  final bool supported;

  List<TaskbarButtonSpec>? attached;
  final List<List<TaskbarButtonSpec>> updates = <List<TaskbarButtonSpec>>[];
  final List<TaskbarProgress> progresses = <TaskbarProgress>[];
  int detachCalls = 0;

  /// 模拟 attach 期间外部状态变化（真实场景：会话恢复 / 首次播放）。
  void Function()? onAttach;

  void Function(TaskbarButtonAction action)? _onAction;

  @override
  bool get isSupported => supported;

  @override
  Future<void> attach({
    required List<TaskbarButtonSpec> buttons,
    required void Function(TaskbarButtonAction action) onAction,
  }) async {
    attached = buttons;
    _onAction = onAction;
    onAttach?.call();
  }

  @override
  Future<void> update(List<TaskbarButtonSpec> buttons) async {
    updates.add(buttons);
  }

  @override
  Future<void> setProgress(TaskbarProgress progress) async {
    progresses.add(progress);
  }

  @override
  Future<void> detach() async {
    detachCalls++;
  }

  void click(TaskbarButtonAction action) => _onAction?.call(action);
}

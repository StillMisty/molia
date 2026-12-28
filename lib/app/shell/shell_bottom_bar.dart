part of 'app_shell.dart';

/// 底栏滚动隐藏的壳层接线：只消费当前页主纵向滚动的用户拖动增量。
extension _ShellBottomBarScroll on _MyAppState {
  /// 相关交互 / 切页确认 / 回顶后恢复底栏显示（隐藏态是临时 UI 状态）。
  void _showBottomBar() {
    _scrollHideGate.reset();
    if (_bottomBarVisible) return;
    if (!mounted) {
      _bottomBarVisible = true;
      return;
    }
    _bottomBarVisible = true;
    _rebuildShell();
  }

  bool _onShellScrollNotification(ScrollNotification notification) {
    if (_transition != null) {
      _scrollHideGate.reset();
      return false;
    }
    if (!ref.read(navProvider).hideBottomBarOnScroll) return false;

    if (notification is ScrollStartNotification ||
        notification is ScrollEndNotification) {
      _scrollHideGate.reset();
      return false;
    }
    // 惯性 / 程序滚动（dragDetails == null）、过度滚动 / 下拉刷新、
    // 横向滚动与嵌套内层列表全部忽略：只跟随用户拖动的主纵向滚动。
    final double? downward = shellUserScrollDownwardPixels(notification);
    if (downward == null) return false;
    final bool atTop =
        notification.metrics.pixels <=
        notification.metrics.minScrollExtent + 0.5;
    final directive = _scrollHideGate.onUserScroll(
      downwardPixels: downward,
      atTop: atTop,
      currentlyHidden: !_bottomBarVisible,
    );
    if (directive == ShellScrollHideDirective.hide) {
      if (_bottomBarVisible) {
        _bottomBarVisible = false;
        _rebuildShell();
      }
    } else if (directive == ShellScrollHideDirective.show) {
      if (!_bottomBarVisible) {
        _bottomBarVisible = true;
        _rebuildShell();
      }
    }
    return false;
  }
}

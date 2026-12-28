part of 'app_shell.dart';

/// 底栏滚动收起的壳层接线：只把当前页主纵向滚动的增量喂给连续控制器。
extension _ShellBottomBarScroll on _MyAppState {
  /// 立即清空滚动隐藏状态（不播放恢复动画）。
  void _resetBottomBar() {
    _scrollHideSession = false;
    _bottomBarController.reset();
  }

  /// `build` 分支里关闭滚动隐藏 / 切离底栏骨架时延迟清理，避免构建期通知。
  void _scheduleBottomBarReset() {
    if (_bottomBarController.hiddenPixels <= 0 &&
        !_bottomBarController.isSettling) {
      _scrollHideSession = false;
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _resetBottomBar();
    });
  }

  /// 相关交互 / 切页确认 / 回顶后恢复底栏显示（隐藏态是临时 UI 状态）。
  void _showBottomBar() {
    _scrollHideSession = false;
    _bottomBarController.reveal(reduceMotion: reduceMotionOf(context));
  }

  bool _onShellScrollNotification(ScrollNotification notification) {
    if (_transition != null) {
      _scrollHideSession = false;
      return false;
    }
    if (!ref.read(navProvider).hideBottomBarOnScroll) return false;

    if (notification is ScrollStartNotification) {
      if (notification.dragDetails != null) _scrollHideSession = true;
      return false;
    }
    if (notification is ScrollEndNotification) {
      if (_scrollHideSession) {
        _scrollHideSession = false;
        _bottomBarController.endScroll(reduceMotion: reduceMotionOf(context));
      }
      return false;
    }
    if (!_scrollHideSession) return false;
    // 拖动会话内同时接受惯性滚动（dragDetails == null）；程序滚动没有
    // 由拖动打开的会话，不会进入这里。过度滚动 / 下拉刷新、横向滚动与
    // 嵌套内层列表由 shellUserScrollDownwardPixels 过滤。
    final double? downward = shellUserScrollDownwardPixels(
      notification,
      includeMomentum: true,
    );
    if (downward == null) return false;
    _bottomBarController.onScrollPixels(downward);
    return false;
  }
}

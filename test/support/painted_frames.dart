/// 让当前 widget 用例按完整绘制帧推进（含 paint）。
///
/// 默认测试 binding 只推进到 layout 以省掉每帧的 paint / composite / semantics；
/// 依赖像素（`toImage`）或 `CompositedTransformFollower` 命中的用例先调本函数
/// 再 pump（`flutter_test_config.dart` 每个用例开始前重置）。
library;

bool debugTestRequiresPaintedFrames = false;

void usePaintedFrames() {
  debugTestRequiresPaintedFrames = true;
}

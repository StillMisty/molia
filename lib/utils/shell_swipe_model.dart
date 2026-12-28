/// 壳层横向滑动切页的纯逻辑：方向、进度、确认阈值与速度判定。
///
/// 只依赖 Dart 基础库，方便单测直接覆盖；壳层 State 只消费结果。
library;

/// 松手确认所需的位移进度（占页宽的 35%）。
const double shellSwipeConfirmThreshold = 0.35;

/// 快速甩动确认速度（逻辑像素 / 秒）。
const double shellSwipeFlingVelocity = 700;

/// 沿「下一个可见目的地」方向的有符号位移：正 = 想去下一个，负 = 去上一个。
///
/// LTR 下手指左滑去下一个（dx 为负）；RTL 下顺序镜像（手指右滑去下一个）。
double shellSwipeAlongNext(double dx, {required bool isRtl}) =>
    -dx * (isRtl ? -1 : 1);

/// 沿可见顺序的方向：+1 = 下一个，-1 = 上一个。
int shellSwipeDirectionForDelta(double dx, {required bool isRtl}) =>
    shellSwipeAlongNext(dx, isRtl: isRtl) >= 0 ? 1 : -1;

/// 手指位移到过渡进度的换算：整页宽走满 0..1。
double shellSwipeProgressForDistance(
  double distance, {
  required double extent,
}) {
  if (!extent.isFinite || extent <= 0) return 0;
  return (distance.abs() / extent).clamp(0.0, 1.0);
}

/// 指向目标方向的速度（正 = 朝目标，负 = 回退）。
double shellSwipeDirectedVelocity(
  double velocityX, {
  required bool isRtl,
  required int direction,
}) => shellSwipeAlongNext(velocityX, isRtl: isRtl) * direction;

/// 位移 + 速度的确认裁决：高速甩动按方向直接裁决，否则看过半阈值。
bool shellSwipeConfirms({
  required double progress,
  required double directedVelocity,
}) {
  if (directedVelocity >= shellSwipeFlingVelocity) return true;
  if (directedVelocity <= -shellSwipeFlingVelocity) return false;
  return progress >= shellSwipeConfirmThreshold;
}

/// 出发页内容的运动方向：LTR 去下一个时内容向左（-1），RTL 镜像。
double shellSharedAxisTravelSign({
  required int direction,
  required bool isRtl,
}) => (-(isRtl ? -1 : 1) * direction).toDouble();

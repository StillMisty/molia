/// 预测返回登记项（由 [BackOwnership] 统一裁决）。
///
/// Android 的预测返回手势会把同一次 `start` 分发给**所有**返回 true 的
/// `WidgetsBindingObserver`，且框架不提供「只给最上层」的优先级。各页面 /
/// 弹层 / 路由如果各自监听手势，就会出现一次手势退两级、下层跟着播放
/// 退场动画、提交执行两次的问题。
///
/// 全应用只保留 `BackOwnership` 持有的一个共享观察者：页面内状态（资料库
/// 搜索、收藏多选 / 搜索 / 排序、引导步骤、播放页歌词整页）、自建路由预览
/// 与 Page Deck 路由过渡都登记一条 [PredictiveBackClaim]；手势开始时按
/// 「当前能否接管」+ 优先级 + 登记顺序选出唯一拥有者，其余登记方不接收进度、
/// 不提交、不取消。拥有者一旦固定，整轮 start / update / cancel / commit 都
/// 只发给它。
///
/// 弹层宿主（M3E 底部弹层 / 侧边弹层 / 页面路由）的既有预测实现仍由包内或
/// 框架 detector 负责；它们只处理当前路由，与页面内状态通过「当前路由 /
/// 当前可见页」判定互斥：有弹层或压栈页面盖在上面时，底下的登记方
/// `canHandle` 为 false。
library;

import 'package:flutter/services.dart' show PredictiveBackEvent;
import 'package:flutter/widgets.dart' show NavigatorState;

/// 一次预测返回手势的登记项。
///
/// 所有回调都由 [BackOwnership] 在它被选为本次手势拥有者后调用；
/// [canHandle] 在手势开始时现算，隐藏页 / 被上层遮挡的页面必须返回 false。
class PredictiveBackClaim {
  PredictiveBackClaim({
    required this.canHandle,
    required this.onStart,
    required this.onUpdate,
    required this.onCommit,
    required this.onCancel,
    required this.onInterrupted,
    this.navigator,
    this.priority = 0,
  });

  final bool Function() canHandle;
  final void Function(PredictiveBackEvent event) onStart;
  final void Function(PredictiveBackEvent event) onUpdate;
  final void Function() onCommit;
  final void Function() onCancel;

  /// 另一登记项在取消回弹期间接管新手势时调用：立即结束回弹并完成收尾，
  /// 避免旧回弹与新预览同时运行（同登记项重新 start 不走这里）。
  final void Function() onInterrupted;

  /// 登记项所属的路由 Navigator（页面内状态为空）；弹层闸门据此判断
  /// 本次手势是否由内层路由接管。
  final NavigatorState? navigator;

  /// 多个登记方同时可达时的层级优先级（越大越靠上）。
  ///
  /// 就地可变：组件更新优先级时只改这个值，不重新登记，归属顺序不漂移。
  int priority;
}

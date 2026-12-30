import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:molia/services/back_ownership.dart';

/// 为单条用例挂一份独立返回归属登记表，用例结束自动释放观察者。
Widget scopedBackOwnership(Widget child) {
  final ownership = BackOwnership();
  addTearDown(ownership.dispose);
  return BackOwnershipScope(ownership: ownership, child: child);
}

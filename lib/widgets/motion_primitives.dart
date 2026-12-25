/// 灵动交互组件共享的轻量底层原语：
///  - [MutableDoubleAnimation]：零 rebuild 直驱 `FadeTransition` 等标量动画；
///  - [rubberBandDelta]：统一指数阻尼橡皮筋位移；
///  - [triggerSelectionHaptic]：移动端轻量选中震动反馈（桌面端静默）。
library;

import 'dart:async' show unawaited;
import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:flutter/widgets.dart';

/// 轻量可变标量 [Animation]：用于无 `AnimationController` 场景下直驱
/// `FadeTransition` / `RenderAnimatedOpacity` 等组件，零 `setState` / rebuild。
class MutableDoubleAnimation extends Animation<double>
    with
        AnimationEagerListenerMixin,
        AnimationLocalListenersMixin,
        AnimationLocalStatusListenersMixin {
  MutableDoubleAnimation(this._value);

  double _value;

  @override
  double get value => _value;

  set value(double next) => setValue(next);

  @override
  AnimationStatus get status => _value <= 0.0
      ? AnimationStatus.dismissed
      : _value >= 1.0
      ? AnimationStatus.completed
      : AnimationStatus.forward;

  void setValue(double next) {
    if (_value == next) return;
    _value = next;
    notifyListeners();
  }
}

/// 指数渐近阻尼橡皮筋位移：在越界拖拽时提供柔和饱和阻力，上限为 [maxPull]。
double rubberBandDelta(
  double delta,
  double maxPull, {
  double resistance = 36.0,
}) {
  if (delta == 0) return 0;
  return delta.sign * maxPull * (1.0 - math.exp(-delta.abs() / resistance));
}

/// 在移动平台（Android / iOS）触发一次轻量选点触觉反馈，桌面端静默忽略。
void triggerSelectionHaptic({TargetPlatform? platform}) {
  final effective = platform ?? defaultTargetPlatform;
  if (effective == TargetPlatform.android || effective == TargetPlatform.iOS) {
    unawaited(HapticFeedback.selectionClick());
  }
}

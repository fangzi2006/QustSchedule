/// 胶囊刻度滑块轨道与默认值归位触觉反馈工具（供外观抽屉与桌面小组件设置页复用）。
library;

import 'package:flutter/material.dart';

import 'motion_primitives.dart' show triggerSelectionHaptic;

/// 滑块刚刚进入默认值附近时在移动端给一次轻触震动反馈（桌面端静默）。
void maybeSliderDefaultHaptic(
  BuildContext context, {
  required bool atDefault,
  required bool wasAtDefault,
}) {
  if (!atDefault || wasAtDefault) return;
  triggerSelectionHaptic(platform: Theme.of(context).platform);
}

/// 构造统一的胶囊刻度滑块主题（供外观抽屉与小组件设置页共享）。
SliderThemeData buildTickedSliderTheme(
  BuildContext context, {
  required int divisions,
  required double tickFraction,
  required Color activeTrackColor,
  required Color idleTrackColor,
  required Color activeTickColor,
  required Color idleTickColor,
  required Color activeDefaultColor,
  required Color idleDefaultColor,
  double overlayRadius = 18,
  double tickRadius = 1.5,
}) {
  return SliderTheme.of(context).copyWith(
    trackHeight: 10,
    thumbShape: const RoundSliderThumbShape(
      enabledThumbRadius: 10,
      elevation: 2,
      pressedElevation: 4,
    ),
    overlayShape: RoundSliderOverlayShape(overlayRadius: overlayRadius),
    // 统一在轨道里绘制刻度与默认靶点，使默认位置可直接替换为圆环而非叠在圆点上。
    tickMarkShape: SliderTickMarkShape.noTickMark,
    trackShape: TickedSliderTrackShape(
      divisions: divisions,
      tickFraction: tickFraction,
      activeTrackColor: activeTrackColor,
      idleTrackColor: idleTrackColor,
      activeTickColor: activeTickColor,
      idleTickColor: idleTickColor,
      activeDefaultColor: activeDefaultColor,
      idleDefaultColor: idleDefaultColor,
      tickRadius: tickRadius,
    ),
  );
}

/// 胶囊轨道 + 与圆形滑柄中心严格对齐的刻度点与默认值圆环靶点。
///
/// 统一按 `RenderSlider` 的离散/圆角缩进坐标系绘制底轨、填充条、刻度点与默认值圆环，
/// 保证四者严格对齐。
class TickedSliderTrackShape extends RoundedRectSliderTrackShape {
  const TickedSliderTrackShape({
    required this.divisions,
    required this.tickFraction,
    required this.activeTrackColor,
    required this.idleTrackColor,
    required this.activeTickColor,
    required this.idleTickColor,
    required this.activeDefaultColor,
    required this.idleDefaultColor,
    this.tickRadius = 1.5,
  });

  final int divisions;
  final double tickFraction;
  final Color activeTrackColor;
  final Color idleTrackColor;
  final Color activeTickColor;
  final Color idleTickColor;
  final Color activeDefaultColor;
  final Color idleDefaultColor;
  final double tickRadius;

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required TextDirection textDirection,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isDiscrete = false,
    bool isEnabled = false,
    double additionalActiveTrackHeight = 0,
  }) {
    final rect = getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
      isEnabled: isEnabled,
      isDiscrete: isDiscrete,
    );
    if (rect.isEmpty) return;

    final canvas = context.canvas;
    final r = rect.height / 2;
    final radius = Radius.circular(r);
    final thumbX = thumbCenter.dx;

    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, radius),
      Paint()..color = idleTrackColor,
    );

    canvas.drawRRect(
      RRect.fromRectAndCorners(
        Rect.fromLTRB(rect.left, rect.top, thumbX, rect.bottom),
        topLeft: radius,
        bottomLeft: radius,
      ),
      Paint()..color = activeTrackColor,
    );

    final cy = rect.center.dy;
    final trackLeft = rect.left + r;
    final trackWidth = rect.width - rect.height;
    final hasDefault = tickFraction >= 0 && tickFraction <= 1;
    final defaultX = trackLeft + trackWidth * tickFraction;

    if (divisions > 0 && trackWidth > 0) {
      final activePaint = Paint()..color = activeTickColor;
      final idlePaint = Paint()..color = idleTickColor;
      for (var i = 0; i <= divisions; i++) {
        final x = trackLeft + trackWidth * (i / divisions);
        if (hasDefault && (x - defaultX).abs() < 0.5) continue;
        canvas.drawCircle(
          Offset(x, cy),
          tickRadius,
          x <= thumbX ? activePaint : idlePaint,
        );
      }
    }

    if (hasDefault) {
      final onActive = defaultX <= thumbX;
      canvas.drawCircle(
        Offset(defaultX, cy),
        3.0,
        Paint()
          ..color = onActive ? activeDefaultColor : idleDefaultColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6,
      );
    }
  }
}

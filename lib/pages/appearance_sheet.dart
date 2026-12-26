/// 外观面板：从底部弹出，改完立刻能看到课表变化。
///
/// 双页签设计：
///  - 「尺寸」：课表格子高度（支持「自动铺满」一屏或手动滑块）与课程文字大小；
///  - 「显示」：显示教师、显示上课地点、显示课表备注。
///
/// 拖动滑块时进入「透视态」：由单一 [AnimationController] 驱动独立背景层、拖拽条、
/// 顶部栏与非当前滑块同步平滑淡出，避免 `Colors.transparent`（透明黑）逐通道插值与
/// 阴影穿透造成的黑影闪烁；仅保留当前正在拖动的滑块及同色系 Alpha 渐显的轻底衬，
/// 方便直接观察底层课表底端与悬浮 Dock 的对齐位置。
library;

import 'dart:async' show scheduleMicrotask, unawaited;

import 'package:flutter/foundation.dart'
    show ValueListenable, visibleForTesting;
import 'package:flutter/material.dart';

import '../src/app_model.dart';
import '../src/preferences_repository.dart';
import '../widgets/course_editor_sheet.dart' show SchedulePillSwitch;
import '../widgets/tactile_button.dart';
import '../widgets/ticked_slider_track_shape.dart';

/// 弹出外观面板。
Future<void> showAppearanceSheet(
  BuildContext context,
  AppModel model, {
  ValueListenable<double>? effectiveCellHeight,
  ValueChanged<bool>? onDraggingChanged,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: false,
    backgroundColor: Colors.transparent,
    elevation: 0,
    barrierColor: Colors.transparent,
    builder: (_) => _AppearanceSheet(
      model: model,
      effectiveCellHeight: effectiveCellHeight,
      onDraggingChanged: onDraggingChanged,
    ),
  );
}

/// 仅供测试读取背景直绘层的当前不透明度。
@visibleForTesting
double? debugAppearanceSheetSurfaceOpacity(Widget widget) {
  if (widget is CustomPaint && widget.painter is _SheetSurfacePainter) {
    return (widget.painter! as _SheetSurfacePainter).opacity.value;
  }
  return null;
}

enum _AppearanceTab { size, display }

enum _DragTarget { cellHeight, textScale }

class _AppearanceSheet extends StatefulWidget {
  const _AppearanceSheet({
    required this.model,
    this.effectiveCellHeight,
    this.onDraggingChanged,
  });

  final AppModel model;
  final ValueListenable<double>? effectiveCellHeight;
  final ValueChanged<bool>? onDraggingChanged;

  @override
  State<_AppearanceSheet> createState() => _AppearanceSheetState();
}

class _AppearanceSheetState extends State<_AppearanceSheet>
    with SingleTickerProviderStateMixin {
  static const int _heightDivisions = 35; // 50..120，每格 2px
  static const int _scaleDivisions = 12; // 0.8..1.4，每格 0.05

  late final AnimationController _ghostController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
    reverseDuration: const Duration(milliseconds: 240),
  );
  late final CurvedAnimation _ghostProgress = CurvedAnimation(
    parent: _ghostController,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInOutCubic,
  );
  late final Animation<double> _chromeOpacity = Tween<double>(
    begin: 1.0,
    end: 0.0,
  ).animate(_ghostProgress);

  _AppearanceTab _tab = _AppearanceTab.size;
  _DragTarget? _draggingTarget;
  bool _notifiedDragging = false;

  /// 记录最近一次拖动的滑块，在松手淡回期间保持同一条滑块的标题底衬平滑收敛，不瞬间跳变。
  _DragTarget? _lastDraggedTarget;

  /// 上一次是不是停在默认值上：只在"刚刚进入默认值"那一刻震一下。
  late bool _heightAtDefault;
  late bool _scaleAtDefault;

  AppModel get model => widget.model;

  void _attachListeners() {
    model.prefs.appearanceNotifier.addListener(_onAppearanceChanged);
    widget.effectiveCellHeight?.addListener(_onEffectiveCellHeightChanged);
  }

  void _detachListeners(AppModel targetModel, ValueListenable<double>? height) {
    targetModel.prefs.appearanceNotifier.removeListener(_onAppearanceChanged);
    height?.removeListener(_onEffectiveCellHeightChanged);
  }

  void _onAppearanceChanged() {
    if (!mounted) return;
    setState(() {});
  }

  void _onEffectiveCellHeightChanged() {
    // 非「自动铺满」模式下手动拖滑块已由 appearanceNotifier 驱动，
    // 忽略紧随其后的 post-frame 行高回传，避免每格拖动多触发一次 Frame N+1 重建。
    if (!mounted || !model.prefs.autoFitCellHeight) return;
    setState(() {});
  }

  void _setDraggingNotified(bool dragging) {
    if (_notifiedDragging == dragging) return;
    _notifiedDragging = dragging;
    widget.onDraggingChanged?.call(dragging);
  }

  @override
  void initState() {
    super.initState();
    _heightAtDefault = (model.prefs.cellHeight - defaultCellHeight).abs() < 1;
    _scaleAtDefault =
        (model.prefs.courseTextScale - defaultCourseTextScale).abs() < 0.026;
    _attachListeners();
  }

  @override
  void didUpdateWidget(covariant _AppearanceSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.model != widget.model ||
        oldWidget.effectiveCellHeight != widget.effectiveCellHeight) {
      _detachListeners(oldWidget.model, oldWidget.effectiveCellHeight);
      _attachListeners();
    }
  }

  @override
  void dispose() {
    if (_notifiedDragging) {
      _notifiedDragging = false;
      final notify = widget.onDraggingChanged;
      if (notify != null) {
        // 避免在 finalizeTree 锁定阶段同步触发父页 ValueNotifier / setState。
        scheduleMicrotask(() => notify(false));
      }
    }
    _detachListeners(model, widget.effectiveCellHeight);
    _ghostProgress.dispose();
    _ghostController.dispose();
    // 关面板（包括点外面关掉）立即落盘，不等防抖定时器。
    unawaited(model.prefs.flushAppearance());
    super.dispose();
  }

  void _maybeHaptic(bool atDefault, bool wasAtDefault) =>
      maybeSliderDefaultHaptic(
        context,
        atDefault: atDefault,
        wasAtDefault: wasAtDefault,
      );

  void _resetCurrentTab() {
    switch (_tab) {
      case _AppearanceTab.size:
        model.prefs.setAutoFitCellHeight(defaultAutoFitCellHeight);
        model.prefs.setCellHeight(defaultCellHeight);
        model.prefs.setCourseTextScale(defaultCourseTextScale);
        _heightAtDefault = true;
        _scaleAtDefault = true;
      case _AppearanceTab.display:
        unawaited(model.prefs.setShowTeacher(true));
        unawaited(model.prefs.setShowLocation(true));
        unawaited(
          model.prefs.setShowScheduleRemarks(defaultShowScheduleRemarks),
        );
        unawaited(
          model.prefs.setShowExamsInSchedule(defaultShowExamsInSchedule),
        );
    }
  }

  void _startDrag(_DragTarget target) {
    if (_draggingTarget == target) return;
    _setDraggingNotified(true);
    setState(() {
      _draggingTarget = target;
      _lastDraggedTarget = target;
    });
    unawaited(_ghostController.forward());
  }

  void _endDrag(_DragTarget target) {
    if (_draggingTarget != target) return;
    _setDraggingNotified(false);
    setState(() => _draggingTarget = null);
    unawaited(_ghostController.reverse());
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDragging = _draggingTarget != null;
    final surfaceColor =
        theme.bottomSheetTheme.backgroundColor ?? scheme.surfaceContainerLow;

    return Stack(
      children: <Widget>[
        // 背景层使用 CustomPaint 直接按通道乘法淡出，零离屏 OpacityLayer / saveLayer，
        // 避免透视动画每帧分配整块弹窗 GPU 离屏纹理。
        Positioned.fill(
          child: IgnorePointer(
            child: CustomPaint(
              key: const ValueKey<String>('appearance-sheet-surface'),
              painter: _SheetSurfacePainter(
                opacity: _chromeOpacity,
                surfaceColor: surfaceColor,
                borderColor: scheme.outlineVariant.withValues(
                  alpha: scheme.brightness == Brightness.dark ? 0.85 : 0.45,
                ),
                isDark: scheme.brightness == Brightness.dark,
              ),
            ),
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                // 拖拽条与顶部栏合并为单一 FadeTransition，减少透视态离屏合成层数量。
                IgnorePointer(
                  ignoring: isDragging,
                  child: FadeTransition(
                    opacity: _chromeOpacity,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Center(
                          child: Container(
                            width: 34,
                            height: 4,
                            margin: const EdgeInsets.only(bottom: 10),
                            decoration: BoxDecoration(
                              color: scheme.onSurfaceVariant.withValues(
                                alpha: 0.32,
                              ),
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                        ),
                        Row(
                          children: <Widget>[
                            SchedulePillSwitch(
                              leftLabel: '尺寸',
                              rightLabel: '显示',
                              isRightSelected: _tab == _AppearanceTab.display,
                              onChanged: (isDisplay) {
                                final next = isDisplay
                                    ? _AppearanceTab.display
                                    : _AppearanceTab.size;
                                if (_tab == next) return;
                                _setDraggingNotified(false);
                                setState(() {
                                  _tab = next;
                                  _draggingTarget = null;
                                });
                                unawaited(_ghostController.reverse());
                              },
                            ),
                            const Spacer(),
                            TactileActionButton(
                              variant: TactileActionVariant.text,
                              onPressed: _resetCurrentTab,
                              label: const Text('恢复默认'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                AnimatedSize(
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOutCubic,
                  alignment: Alignment.topCenter,
                  child: _tab == _AppearanceTab.size
                      ? _buildSizeTab(context, isDragging)
                      : _buildDisplayTab(context),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildSizeTab(BuildContext context, bool isDragging) {
    final autoFit = model.prefs.autoFitCellHeight;
    final liveHeight =
        widget.effectiveCellHeight?.value ?? model.prefs.cellHeight;
    final shownHeight = autoFit ? liveHeight : model.prefs.cellHeight;
    final sliderHeight = clampCellHeight(shownHeight);

    final activeTarget = _draggingTarget ?? _lastDraggedTarget;
    final hideHeightRow = activeTarget == _DragTarget.textScale;
    final hideScaleRow = activeTarget == _DragTarget.cellHeight;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        IgnorePointer(
          ignoring: isDragging && hideHeightRow,
          child: FadeTransition(
            opacity: hideHeightRow
                ? _chromeOpacity
                : const AlwaysStoppedAnimation<double>(1.0),
            child: _SliderRow(
              label: '课表格子高度',
              valueText: '${shownHeight.round()}',
              min: minCellHeight,
              max: maxCellHeight,
              divisions: _heightDivisions,
              defaultValue: defaultCellHeight,
              value: sliderHeight,
              muted: autoFit,
              ghostProgress: activeTarget == _DragTarget.cellHeight
                  ? _ghostProgress
                  : const AlwaysStoppedAnimation<double>(0.0),
              headerExtra: _AutoFitChip(
                selected: autoFit,
                ghostProgress: activeTarget == _DragTarget.cellHeight
                    ? _ghostProgress
                    : const AlwaysStoppedAnimation<double>(0.0),
                onTap: () => model.prefs.setAutoFitCellHeight(!autoFit),
              ),
              onChangeStart: (_) => _startDrag(_DragTarget.cellHeight),
              onChanged: (value) {
                if (model.prefs.autoFitCellHeight) {
                  model.prefs.setAutoFitCellHeight(false);
                }
                final rounded = value.roundToDouble();
                final atDefault = (rounded - defaultCellHeight).abs() < 1;
                _maybeHaptic(atDefault, _heightAtDefault);
                _heightAtDefault = atDefault;
                model.prefs.setCellHeight(rounded);
              },
              onChangeEnd: (_) => _endDrag(_DragTarget.cellHeight),
            ),
          ),
        ),
        const SizedBox(height: 10),
        IgnorePointer(
          ignoring: isDragging && hideScaleRow,
          child: FadeTransition(
            opacity: hideScaleRow
                ? _chromeOpacity
                : const AlwaysStoppedAnimation<double>(1.0),
            child: _SliderRow(
              label: '课程文字大小',
              valueText: '${(model.prefs.courseTextScale * 100).round()}%',
              min: minCourseTextScale,
              max: maxCourseTextScale,
              divisions: _scaleDivisions,
              defaultValue: defaultCourseTextScale,
              value: model.prefs.courseTextScale,
              ghostProgress: activeTarget == _DragTarget.textScale
                  ? _ghostProgress
                  : const AlwaysStoppedAnimation<double>(0.0),
              onChangeStart: (_) => _startDrag(_DragTarget.textScale),
              onChanged: (value) {
                // 量化到精确 0.05 步进，消除浮点尾数漂移以最大化 _BlockPlan 缓存命中。
                final quantized = (value * 20).round() / 20.0;
                final atDefault =
                    (quantized - defaultCourseTextScale).abs() < 0.026;
                _maybeHaptic(atDefault, _scaleAtDefault);
                _scaleAtDefault = atDefault;
                model.prefs.setCourseTextScale(quantized);
              },
              onChangeEnd: (_) => _endDrag(_DragTarget.textScale),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildDisplayTab(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        _DisplaySwitchRow(
          icon: Icons.person_outline_rounded,
          label: '显示教师',
          value: model.prefs.showTeacher,
          onChanged: (value) => unawaited(model.prefs.setShowTeacher(value)),
        ),
        const Divider(height: 0, indent: 36),
        _DisplaySwitchRow(
          icon: Icons.place_outlined,
          label: '显示上课地点',
          value: model.prefs.showLocation,
          onChanged: (value) => unawaited(model.prefs.setShowLocation(value)),
        ),
        const Divider(height: 0, indent: 36),
        _DisplaySwitchRow(
          icon: Icons.sticky_note_2_outlined,
          label: '显示课表备注',
          value: model.prefs.showScheduleRemarks,
          onChanged: (value) =>
              unawaited(model.prefs.setShowScheduleRemarks(value)),
        ),
        const Divider(height: 0, indent: 36),
        _DisplaySwitchRow(
          icon: Icons.event_note_outlined,
          label: '显示考试',
          value: model.prefs.showExamsInSchedule,
          onChanged: (value) {
            unawaited(model.prefs.setShowExamsInSchedule(value));
            if (value &&
                model.scheduleState.termId.isNotEmpty &&
                model.academic
                    .currentTermExamsFor(model.scheduleState.termId)
                    .isEmpty &&
                !model.academic.academicLoading) {
              unawaited(
                model.academic.loadAcademicData(
                  termId: model.scheduleState.termId,
                ),
              );
            }
          },
        ),
      ],
    );
  }
}

/// 「自动铺满」紧凑切换胶囊，紧贴在「课表格子高度」标题行右侧。
///
/// 透视态直接衰减自身配色 Alpha，避免嵌套 `Opacity` 产生额外离屏 `saveLayer`。
class _AutoFitChip extends StatelessWidget {
  const _AutoFitChip({
    required this.selected,
    required this.ghostProgress,
    required this.onTap,
  });

  final bool selected;
  final Animation<double> ghostProgress;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final baseFg = selected ? scheme.primary : scheme.onSurfaceVariant;
    final baseBg = selected
        ? scheme.primaryContainer.withValues(alpha: 0.75)
        : scheme.surfaceContainerHighest.withValues(alpha: 0.65);
    final baseBorderAlpha = selected ? 0.35 : 0.0;

    return AnimatedBuilder(
      animation: ghostProgress,
      builder: (context, _) {
        final t = ghostProgress.value.clamp(0.0, 1.0);
        final alpha = 1.0 - t;
        final fg = baseFg.withValues(alpha: baseFg.a * alpha);
        final bg = baseBg.withValues(alpha: baseBg.a * alpha);
        return IgnorePointer(
          ignoring: t > 0.05,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: scheme.primary.withValues(
                    alpha: baseBorderAlpha * alpha,
                  ),
                ),
              ),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: selected ? 8 : 9,
                  vertical: 3,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    if (selected) ...<Widget>[
                      Icon(Icons.check_rounded, size: 13, color: fg),
                      const SizedBox(width: 3),
                    ],
                    Text(
                      '自动铺满',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: fg,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 显示页签的一行紧凑开关：图标 + 标题 + 开关，无多余副标题。
class _DisplaySwitchRow extends StatelessWidget {
  const _DisplaySwitchRow({
    required this.icon,
    required this.label,
    required this.value,
    required this.onChanged,
  });

  final IconData icon;
  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => onChanged(!value),
      child: SizedBox(
        height: 46,
        child: Row(
          children: <Widget>[
            Icon(icon, size: 20, color: scheme.onSurfaceVariant),
            const SizedBox(width: 14),
            Expanded(child: Text(label, style: theme.textTheme.bodyMedium)),
            Switch(value: value, onChanged: onChanged),
          ],
        ),
      ),
    );
  }
}

/// 一行滑块：左边标签、右边可选胶囊与当前值、下面圆形滑柄轨道（默认值处有圆环靶点）。
class _SliderRow extends StatelessWidget {
  const _SliderRow({
    required this.label,
    required this.valueText,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.defaultValue,
    required this.onChanged,
    required this.ghostProgress,
    this.onChangeStart,
    this.onChangeEnd,
    this.headerExtra,
    this.muted = false,
  });

  final String label;
  final String valueText;
  final double value;
  final double min;
  final double max;
  final int divisions;
  final double defaultValue;
  final ValueChanged<double> onChanged;
  final Animation<double> ghostProgress;
  final ValueChanged<double>? onChangeStart;
  final ValueChanged<double>? onChangeEnd;
  final Widget? headerExtra;
  final bool muted;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final activeTrack = muted
        ? scheme.primary.withValues(alpha: 0.45)
        : scheme.primary;
    final activeTick = scheme.onPrimary.withValues(alpha: 0.55);
    final idleTick = scheme.onSecondaryContainer.withValues(alpha: 0.35);
    final activeDef = scheme.onPrimary.withValues(alpha: 0.95);
    final idleDef = scheme.primary.withValues(alpha: 0.85);
    final fraction = max > min
        ? ((defaultValue - min) / (max - min)).clamp(0.0, 1.0)
        : 0.0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        // 标题底衬经 CustomPaint(repaint: ghostProgress) 驱动，透视过渡期 0 Widget rebuild。
        CustomPaint(
          painter: _GhostHeaderBackdropPainter(
            progress: ghostProgress,
            fillColor: scheme.surfaceContainerLow,
            borderColor: scheme.outlineVariant,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            child: Row(
              children: <Widget>[
                Text(label, style: theme.textTheme.bodyMedium),
                const Spacer(),
                if (headerExtra != null) ...<Widget>[
                  headerExtra!,
                  const SizedBox(width: 10),
                ],
                Text(
                  valueText,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                    fontFeatures: const <FontFeature>[
                      FontFeature.tabularFigures(),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 6),
        SizedBox(
          height: 32,
          child: SliderTheme(
            data: buildTickedSliderTheme(
              context,
              divisions: divisions,
              tickFraction: fraction,
              activeTrackColor: activeTrack,
              idleTrackColor: scheme.secondaryContainer,
              activeTickColor: activeTick,
              idleTickColor: idleTick,
              activeDefaultColor: activeDef,
              idleDefaultColor: idleDef,
            ),
            child: Slider(
              value: value.clamp(min, max),
              min: min,
              max: max,
              divisions: divisions,
              onChangeStart: onChangeStart,
              onChanged: onChanged,
              onChangeEnd: onChangeEnd,
            ),
          ),
        ),
      ],
    );
  }
}

/// 面板背景直绘层：按 [opacity] 同步缩放背景与顶部细边 Alpha，零离屏缓冲。
class _SheetSurfacePainter extends CustomPainter {
  _SheetSurfacePainter({
    required this.opacity,
    required this.surfaceColor,
    required this.borderColor,
    this.isDark = false,
  }) : super(repaint: opacity);

  final Animation<double> opacity;
  final Color surfaceColor;
  final Color borderColor;
  final bool isDark;

  static const double _radius = 24.0;
  static const Radius _topRadius = Radius.circular(_radius);
  static const double _darkTopShadowHeight = 14.0;

  @override
  void paint(Canvas canvas, Size size) {
    final alpha = opacity.value.clamp(0.0, 1.0);
    if (alpha <= 0.001 || size.isEmpty) return;

    if (isDark) {
      // 透明 barrier 下暗色外观抽屉补一道轻柔上投影，随透视态同步消隐（零 saveLayer）。
      final shadowRect = Rect.fromLTWH(
        0,
        -_darkTopShadowHeight,
        size.width,
        _darkTopShadowHeight + _radius,
      );
      canvas.drawRect(
        shadowRect,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: <Color>[
              const Color(0x00000000),
              Colors.black.withValues(alpha: 0.34 * alpha),
            ],
          ).createShader(shadowRect),
      );
    }

    final rrect = RRect.fromRectAndCorners(
      Offset.zero & size,
      topLeft: _topRadius,
      topRight: _topRadius,
    );
    canvas.drawRRect(
      rrect,
      Paint()..color = surfaceColor.withValues(alpha: surfaceColor.a * alpha),
    );

    final effectiveRadius = size.width < _radius * 2 ? size.width / 2 : _radius;
    final topBorderPath = Path()
      ..moveTo(0, effectiveRadius)
      ..arcToPoint(
        Offset(effectiveRadius, 0),
        radius: Radius.circular(effectiveRadius),
      )
      ..lineTo(size.width - effectiveRadius, 0)
      ..arcToPoint(
        Offset(size.width, effectiveRadius),
        radius: Radius.circular(effectiveRadius),
      );
    canvas.drawPath(
      topBorderPath,
      Paint()
        ..color = borderColor.withValues(alpha: borderColor.a * alpha)
        ..style = PaintingStyle.stroke
        ..strokeWidth = isDark ? 0.8 : 0.5,
    );
  }

  @override
  bool shouldRepaint(covariant _SheetSurfacePainter oldDelegate) =>
      oldDelegate.opacity != opacity ||
      oldDelegate.surfaceColor != surfaceColor ||
      oldDelegate.borderColor != borderColor ||
      oldDelegate.isDark != isDark;
}

/// 滑块标题行透视底衬直绘层：透视动画期间 0 Widget rebuild。
class _GhostHeaderBackdropPainter extends CustomPainter {
  _GhostHeaderBackdropPainter({
    required this.progress,
    required this.fillColor,
    required this.borderColor,
  }) : super(repaint: progress);

  final Animation<double> progress;
  final Color fillColor;
  final Color borderColor;

  static const Radius _radius = Radius.circular(10);

  @override
  void paint(Canvas canvas, Size size) {
    final t = progress.value.clamp(0.0, 1.0);
    if (t <= 0.001 || size.isEmpty) return;
    final rrect = RRect.fromRectAndRadius(Offset.zero & size, _radius);
    canvas.drawRRect(
      rrect,
      Paint()..color = fillColor.withValues(alpha: 0.92 * t),
    );
    canvas.drawRRect(
      rrect.deflate(0.5),
      Paint()
        ..color = borderColor.withValues(alpha: 0.45 * t)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0,
    );
  }

  @override
  bool shouldRepaint(covariant _GhostHeaderBackdropPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.fillColor != fillColor ||
      oldDelegate.borderColor != borderColor;
}

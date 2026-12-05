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

import 'dart:async' show unawaited;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../src/app_model.dart';
import '../src/preferences_repository.dart';
import '../widgets/tactile_button.dart';

/// 弹出外观面板。
Future<void> showAppearanceSheet(
  BuildContext context,
  AppModel model, {
  ValueListenable<double>? effectiveCellHeight,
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
    ),
  );
}

enum _AppearanceTab { size, display }

enum _DragTarget { cellHeight, textScale }

class _AppearanceSheet extends StatefulWidget {
  const _AppearanceSheet({required this.model, this.effectiveCellHeight});

  final AppModel model;
  final ValueListenable<double>? effectiveCellHeight;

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
  late final Animation<double> _ghostProgress = CurvedAnimation(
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

  /// 记录最近一次拖动的滑块，在松手淡回期间保持同一条滑块的标题底衬平滑收敛，不瞬间跳变。
  _DragTarget? _lastDraggedTarget;

  /// 上一次是不是停在默认值上：只在"刚刚进入默认值"那一刻震一下。
  bool _heightAtDefault = true;
  bool _scaleAtDefault = true;

  AppModel get model => widget.model;

  @override
  void dispose() {
    _ghostController.dispose();
    // 关面板（包括点外面关掉）立即落盘，不等防抖定时器。
    unawaited(model.flushAppearance());
    super.dispose();
  }

  /// 拖到默认值附近时给一次短震动。
  ///
  /// 桌面端 `HapticFeedback` 没有实现，硬调也不会有反应，
  /// 所以按平台判断——免得在 Windows 上白跑一次平台通道。
  void _maybeHaptic(bool atDefault, bool wasAtDefault) {
    if (!atDefault || wasAtDefault) return;
    switch (Theme.of(context).platform) {
      case TargetPlatform.android:
      case TargetPlatform.iOS:
        unawaited(HapticFeedback.selectionClick());
      case TargetPlatform.fuchsia:
      case TargetPlatform.linux:
      case TargetPlatform.macOS:
      case TargetPlatform.windows:
        break;
    }
  }

  void _resetCurrentTab() {
    switch (_tab) {
      case _AppearanceTab.size:
        model.prefs.setAutoFitCellHeight(defaultAutoFitCellHeight);
        model.setCellHeight(defaultCellHeight);
        model.setCourseTextScale(defaultCourseTextScale);
        _heightAtDefault = true;
        _scaleAtDefault = true;
      case _AppearanceTab.display:
        unawaited(model.setShowTeacher(true));
        unawaited(model.setShowLocation(true));
        unawaited(model.setShowScheduleRemarks(defaultShowScheduleRemarks));
    }
  }

  void _startDrag(_DragTarget target) {
    if (_draggingTarget == target) return;
    setState(() {
      _draggingTarget = target;
      _lastDraggedTarget = target;
    });
    unawaited(_ghostController.forward());
  }

  void _endDrag(_DragTarget target) {
    if (_draggingTarget != target) return;
    setState(() => _draggingTarget = null);
    unawaited(_ghostController.reverse());
  }

  @override
  Widget build(BuildContext context) {
    final listenables = <Listenable>[
      model.prefsNotifier,
      if (widget.effectiveCellHeight != null) widget.effectiveCellHeight!,
    ];

    // 仅订阅 prefsNotifier 与当前生效行高：避免非外观状态变化引发整张弹窗无谓重建。
    return ListenableBuilder(
      listenable: Listenable.merge(listenables),
      builder: (context, _) {
        final theme = Theme.of(context);
        final scheme = theme.colorScheme;
        final isDragging = _draggingTarget != null;
        final surfaceColor =
            theme.bottomSheetTheme.backgroundColor ??
            scheme.surfaceContainerLow;

        return Stack(
          children: <Widget>[
            // 独立背景层整体做透明度淡出：卡片底色在离屏层中始终 100% 遮住内部阴影，
            // 不会因底色变透明而露出实心阴影黑块，也不会出现透明黑 RGB 脏插值。
            Positioned.fill(
              child: IgnorePointer(
                child: FadeTransition(
                  key: const ValueKey<String>('appearance-sheet-surface'),
                  opacity: _chromeOpacity,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: surfaceColor,
                      borderRadius: const BorderRadius.vertical(
                        top: Radius.circular(24),
                      ),
                      boxShadow: <BoxShadow>[
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.10),
                          blurRadius: 20,
                          offset: const Offset(0, -4),
                        ),
                      ],
                    ),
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
                    // 自定义拖拽条：与背景层共用同一条淡出曲线。
                    IgnorePointer(
                      ignoring: isDragging,
                      child: FadeTransition(
                        opacity: _chromeOpacity,
                        child: Center(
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
                      ),
                    ),
                    // 顶部栏：左侧双页签切换 + 右侧恢复默认。
                    IgnorePointer(
                      ignoring: isDragging,
                      child: FadeTransition(
                        opacity: _chromeOpacity,
                        child: Row(
                          children: <Widget>[
                            _AppearanceTabBar(
                              selected: _tab,
                              onChanged: (next) {
                                if (_tab == next) return;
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
      },
    );
  }

  Widget _buildSizeTab(BuildContext context, bool isDragging) {
    final autoFit = model.prefs.autoFitCellHeight;
    final liveHeight = widget.effectiveCellHeight?.value ?? model.cellHeight;
    final shownHeight = autoFit ? liveHeight : model.cellHeight;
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
                onTap: () => model.prefs.setAutoFitCellHeight(!autoFit),
              ),
              onChangeStart: (_) {
                if (model.prefs.autoFitCellHeight) {
                  model.prefs.setAutoFitCellHeight(false);
                }
                _startDrag(_DragTarget.cellHeight);
              },
              onChanged: (value) {
                if (model.prefs.autoFitCellHeight) {
                  model.prefs.setAutoFitCellHeight(false);
                }
                final atDefault = (value - defaultCellHeight).abs() < 1;
                _maybeHaptic(atDefault, _heightAtDefault);
                _heightAtDefault = atDefault;
                model.setCellHeight(value);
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
              valueText: '${(model.courseTextScale * 100).round()}%',
              min: minCourseTextScale,
              max: maxCourseTextScale,
              divisions: _scaleDivisions,
              defaultValue: defaultCourseTextScale,
              value: model.courseTextScale,
              ghostProgress: activeTarget == _DragTarget.textScale
                  ? _ghostProgress
                  : const AlwaysStoppedAnimation<double>(0.0),
              onChangeStart: (_) => _startDrag(_DragTarget.textScale),
              onChanged: (value) {
                final atDefault =
                    (value - defaultCourseTextScale).abs() < 0.026;
                _maybeHaptic(atDefault, _scaleAtDefault);
                _scaleAtDefault = atDefault;
                model.setCourseTextScale(value);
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
          value: model.showTeacher,
          onChanged: (value) => unawaited(model.setShowTeacher(value)),
        ),
        const Divider(height: 0, indent: 36),
        _DisplaySwitchRow(
          icon: Icons.place_outlined,
          label: '显示上课地点',
          value: model.showLocation,
          onChanged: (value) => unawaited(model.setShowLocation(value)),
        ),
        const Divider(height: 0, indent: 36),
        _DisplaySwitchRow(
          icon: Icons.sticky_note_2_outlined,
          label: '显示课表备注',
          value: model.showScheduleRemarks,
          onChanged: (value) => unawaited(model.setShowScheduleRemarks(value)),
        ),
      ],
    );
  }
}

/// 顶栏左侧轻量胶囊分段控制器：「尺寸」/「显示」。
class _AppearanceTabBar extends StatelessWidget {
  const _AppearanceTabBar({required this.selected, required this.onChanged});

  final _AppearanceTab selected;
  final ValueChanged<_AppearanceTab> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isSize = selected == _AppearanceTab.size;

    return Container(
      height: 36,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          _TabSegment(
            label: '尺寸',
            selected: isSize,
            onTap: () => onChanged(_AppearanceTab.size),
          ),
          _TabSegment(
            label: '显示',
            selected: !isSize,
            onTap: () => onChanged(_AppearanceTab.display),
          ),
        ],
      ),
    );
  }
}

class _TabSegment extends StatelessWidget {
  const _TabSegment({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(15),
        splashFactory: NoSplash.splashFactory,
        highlightColor: Colors.transparent,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
          decoration: BoxDecoration(
            color: selected
                ? scheme.surface
                : scheme.surface.withValues(alpha: 0.0),
            borderRadius: BorderRadius.circular(15),
            boxShadow: selected
                ? <BoxShadow>[
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.06),
                      blurRadius: 4,
                      offset: const Offset(0, 1),
                    ),
                  ]
                : const <BoxShadow>[],
          ),
          child: Text(
            label,
            style: theme.textTheme.labelLarge?.copyWith(
              color: selected ? scheme.onSurface : scheme.onSurfaceVariant,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}

/// 「自动铺满」紧凑切换胶囊，紧贴在「课表格子高度」标题行右侧。
class _AutoFitChip extends StatelessWidget {
  const _AutoFitChip({required this.selected, required this.onTap});

  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final fg = selected ? scheme.primary : scheme.onSurfaceVariant;
    final bg = selected
        ? scheme.primaryContainer.withValues(alpha: 0.75)
        : scheme.surfaceContainerHighest.withValues(alpha: 0.65);

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        splashFactory: NoSplash.splashFactory,
        highlightColor: Colors.transparent,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOutCubic,
          padding: EdgeInsets.symmetric(
            horizontal: selected ? 8 : 9,
            vertical: 3,
          ),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: scheme.primary.withValues(alpha: selected ? 0.35 : 0.0),
            ),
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
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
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
    return InkWell(
      onTap: () => onChanged(!value),
      borderRadius: BorderRadius.circular(12),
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
        AnimatedBuilder(
          animation: ghostProgress,
          builder: (context, _) {
            final t = ghostProgress.value;
            // 固定内边距保持拖动前后滑块 0 像素位移；同色系 Alpha 渐显杜绝灰黑过渡帧。
            return Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerLow.withValues(alpha: 0.92 * t),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: scheme.outlineVariant.withValues(alpha: 0.45 * t),
                ),
              ),
              child: Row(
                children: <Widget>[
                  Text(label, style: theme.textTheme.bodyMedium),
                  const Spacer(),
                  if (headerExtra != null) ...<Widget>[
                    IgnorePointer(
                      ignoring: t > 0.05,
                      child: Opacity(
                        opacity: (1.0 - t).clamp(0.0, 1.0),
                        child: headerExtra,
                      ),
                    ),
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
            );
          },
        ),
        const SizedBox(height: 6),
        SizedBox(
          height: 32,
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 10,
              thumbShape: const RoundSliderThumbShape(
                enabledThumbRadius: 10,
                elevation: 2,
                pressedElevation: 4,
              ),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 18),
              // 统一在轨道里绘制刻度与默认靶点，使默认位置可直接替换为圆环而非叠在圆点上。
              tickMarkShape: SliderTickMarkShape.noTickMark,
              trackShape: _TickedTrackShape(
                divisions: divisions,
                tickFraction: fraction,
                activeTrackColor: activeTrack,
                idleTrackColor: scheme.secondaryContainer,
                activeTickColor: activeTick,
                idleTickColor: idleTick,
                activeDefaultColor: activeDef,
                idleDefaultColor: idleDef,
              ),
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

/// 胶囊轨道 + 与圆形滑柄中心严格对齐的刻度点与默认值圆环标记。
///
/// 为什么自己画轨道和刻度：
///  1. `GappedSliderTrackShape` 会在滑柄两侧留缺口，填充条右端到不了滑柄中心；
///  2. `RenderSlider` 在离散/圆角轨道下会按 `padding = rect.height` 向内缩进：
///     `dx = rect.left + rect.height / 2 + (rect.width - rect.height) * t`，
///     之前默认值白线直接按 `rect.left + rect.width * t` 算才会偏离真实刻度位置。
/// 这里统一按同一缩进坐标系绘制填充条、刻度点与默认值圆环，保证四者完全对齐。
class _TickedTrackShape extends RoundedRectSliderTrackShape {
  const _TickedTrackShape({
    required this.divisions,
    required this.tickFraction,
    required this.activeTrackColor,
    required this.idleTrackColor,
    required this.activeTickColor,
    required this.idleTickColor,
    required this.activeDefaultColor,
    required this.idleDefaultColor,
  });

  final int divisions;
  final double tickFraction;
  final Color activeTrackColor;
  final Color idleTrackColor;
  final Color activeTickColor;
  final Color idleTickColor;
  final Color activeDefaultColor;
  final Color idleDefaultColor;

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
    final left = rect.left;
    final right = rect.right;
    final top = rect.top;
    final bottom = rect.bottom;
    final thumbX = thumbCenter.dx;

    // 1. 完整底轨：两端半圆圆心恰好落在 rect.left + r 与 rect.right - r（首尾刻度点）。
    final idleTrackPaint = Paint()..color = idleTrackColor;
    final fullRect = Rect.fromLTRB(left, top, right, bottom);
    final fullRRect = RRect.fromRectAndRadius(fullRect, radius);
    canvas.drawRRect(fullRRect, idleTrackPaint);

    // 2. 已填充轨道：左端带圆角，右端严格停在圆形滑柄中心 thumbCenter.dx。
    final activeTrackPaint = Paint()..color = activeTrackColor;
    final activeRect = Rect.fromLTRB(left, top, thumbX, bottom);
    final activeRRect = RRect.fromRectAndCorners(
      activeRect,
      topLeft: radius,
      bottomLeft: radius,
    );
    canvas.drawRRect(activeRRect, activeTrackPaint);

    // RenderSlider 在离散/圆角轨道下按 padding = rect.height 向内缩进算 thumbCenter。
    final cy = rect.center.dy;
    final trackLeft = rect.left + r;
    final trackWidth = rect.width - rect.height;
    final hasDefault = tickFraction >= 0 && tickFraction <= 1;
    final defaultX = trackLeft + trackWidth * tickFraction;

    // 3. 分段刻度点：与 RenderSlider 计算真实刻度及 thumbCenter.dx 用同一坐标。
    if (divisions > 0 && trackWidth > 0) {
      final activePaint = Paint()..color = activeTickColor;
      final idlePaint = Paint()..color = idleTickColor;
      for (var i = 0; i <= divisions; i++) {
        final x = trackLeft + trackWidth * (i / divisions);
        if (hasDefault && (x - defaultX).abs() < 0.5) continue;
        final paint = x <= thumbX ? activePaint : idlePaint;
        canvas.drawCircle(Offset(x, cy), 1.5, paint);
      }
    }

    // 4. 默认值标记：同心圆环靶点，严格落在默认刻度坐标上；
    //    滑柄停在默认值时正中覆盖它，滑开后露出圆环提示归位点。
    if (hasDefault) {
      final onActive = defaultX <= thumbX;
      final ringColor = onActive ? activeDefaultColor : idleDefaultColor;
      final ringPaint = Paint()
        ..color = ringColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6;
      canvas.drawCircle(Offset(defaultX, cy), 3.0, ringPaint);
    }
  }
}

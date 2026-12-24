/// 底部悬浮 dock：在各主标签页（课表 / 学业 / 设置）之间切换。
///
/// 渲染与物理架构（Stage 4.1）：
///  - **单 Ticker 物理引擎**（[_DockPhysicsEngine]）：以 [_SpringChannel] 统一驱动
///    中心滑动、透镜鼓起、边缘橡皮筋，叠加拖随滞后与速度拉伸果冻余震五大通道，
///    交互与动画期零 `setState`、零 post-frame `localToGlobal` 轮询；
///  - **静态底板与模糊阴影隔离**：胶囊底板与 `blurRadius: 18` 阴影独立置于
///    `Transform.scale` 外部的 [RepaintBoundary]，杜绝微缩放击穿阴影缓存；
///  - **Q1=A 标准全圆角 RRect 透镜**：单一 [_LensPainter] 通过 `repaint:` 直连
///    物理引擎，以凸全圆角 `RRect` + `canvas.clipRRect` 绘制透镜底色、原地放大主色
///    字形与细描边，彻底移除非凸 `evenOdd` 超椭圆 `ClipPath`；
///  - **显式作用域协作**：实现 [DockHitRegion] 并注册至 [DockRegionScope]，
///    零模块级可变单例；[FloatingDockMetrics] 基于 [InheritedNotifier] 响应式订阅。
library;

import 'dart:async' show unawaited;
import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show
        TargetPlatform,
        ValueListenable,
        defaultTargetPlatform,
        listEquals,
        visibleForTesting;
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart'
    show SpringDescription, SpringSimulation, Tolerance;
import 'package:flutter/scheduler.dart' show Ticker, TickerProvider;
import 'package:flutter/services.dart' show HapticFeedback;

import '../src/route_settled.dart'
    show
        RouteActivitySubscription,
        isRouteInteractive,
        isWidgetInBuildPhase,
        peekModalRoute;
import 'interaction_scope.dart'
    show
        DockHitRegion,
        DockRegionRegistry,
        DockRegionScope,
        PageInteractionController,
        PageInteractionScope;

@immutable
class FloatingDockItem {
  const FloatingDockItem({
    required this.icon,
    required this.activeIcon,
    required this.label,
  });

  final IconData icon;
  final IconData activeIcon;
  final String label;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FloatingDockItem &&
          other.icon == icon &&
          other.activeIcon == activeIcon &&
          other.label == label;

  @override
  int get hashCode => Object.hash(icon, activeIcon, label);
}

/// 向子树响应式提供悬浮 Dock 真实占据的底部高度（Dock 上边缘至屏幕底部）。
class FloatingDockMetrics extends InheritedNotifier<ValueListenable<double>> {
  const FloatingDockMetrics({
    super.key,
    required ValueListenable<double> occupiedHeight,
    required super.child,
  }) : super(notifier: occupiedHeight);

  ValueListenable<double> get occupiedHeight => notifier!;

  static ValueListenable<double>? maybeOf(
    BuildContext context, {
    bool listen = false,
  }) => listen
      ? context
            .dependOnInheritedWidgetOfExactType<FloatingDockMetrics>()
            ?.notifier
      : context.getInheritedWidgetOfExactType<FloatingDockMetrics>()?.notifier;
}

class FloatingDock extends StatefulWidget {
  const FloatingDock({
    super.key,
    required this.items,
    required this.index,
    this.onPillProgress,
    this.onTargetIndexHint,
    this.onIndexSelected,
    this.onPointerActiveChanged,
    this.onOccupiedHeightChanged,
  });

  final List<FloatingDockItem> items;
  final int index;
  final ValueChanged<double>? onPillProgress;
  final ValueChanged<int>? onTargetIndexHint;
  final ValueChanged<int>? onIndexSelected;
  final ValueChanged<bool>? onPointerActiveChanged;
  final ValueChanged<double>? onOccupiedHeightChanged;

  static const double height = 58.0;
  static const double bottomMargin = 16.0;
  static const double scrollBottomGap = bottomMargin;

  static double estimatedOccupiedHeight(BuildContext context) {
    final bottomSafeInset = math.max(
      MediaQuery.paddingOf(context).bottom,
      MediaQuery.viewPaddingOf(context).bottom,
    );
    return height + bottomMargin + bottomSafeInset;
  }

  static double occupiedHeightOf(BuildContext context, {bool listen = true}) {
    final measured =
        FloatingDockMetrics.maybeOf(context, listen: listen)?.value ?? 0.0;
    return measured > 0 ? measured : estimatedOccupiedHeight(context);
  }

  static double contentInset(BuildContext context, {bool listen = true}) =>
      occupiedHeightOf(context, listen: listen) + scrollBottomGap;

  @visibleForTesting
  static RRect buildLensRRectForTest(Rect rect) => _buildLensRRect(rect);

  @override
  State<FloatingDock> createState() => FloatingDockState();
}

class FloatingDockState extends State<FloatingDock>
    with SingleTickerProviderStateMixin
    implements DockHitRegion {
  static const double _idealItemWidth = 74.0;
  static const double _idealGap = 10.0;
  static const double _shellHPad = 6.0;
  static const double _itemHeight = 46.0;

  final GlobalKey _capsuleKey = GlobalKey(debugLabel: 'floating-dock-capsule');
  late final _DockPhysicsEngine _engine = _DockPhysicsEngine(
    vsync: this,
    onProgressChanged: _reportPillProgress,
  );

  DockRegionRegistry? _dockRegistry;
  VoidCallback? _unregisterDockRegion;
  PageInteractionController? _pageScope;
  late final RouteActivitySubscription _fallbackRouteActivity =
      RouteActivitySubscription(_onRouteActivityChanged);
  ModalRoute<dynamic>? _fallbackRoute;

  List<Rect> _rects = const <Rect>[];
  double _dockWidth = 0.0;
  double _itemWidth = _idealItemWidth;
  double _itemGap = _idealGap;

  final _LensGlyphCache _glyphCache = _LensGlyphCache();

  late int _preview = widget.index;
  bool _pressed = false;
  bool _dragging = false;
  bool _hovering = false;
  int _tapCancelGen = 0;
  int? _activePointer;
  bool _reportedPointerActive = false;
  bool _tickersEnabled = true;
  bool _disabledTickerSettleScheduled = false;
  bool _abortPointerScheduled = false;
  bool _reportPillProgressScheduled = false;
  double _lastReportedOccupiedHeight = -1.0;

  ModalRoute<dynamic>? get _modalRoute =>
      _pageScope?.modalRoute ?? _fallbackRoute;

  bool get _isRouteInteractive => _pageScope != null
      ? _pageScope!.isActive
      : isRouteInteractive(_modalRoute);

  bool get canAnimate =>
      _rects.length == widget.items.length && _rects.isNotEmpty;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextRegistry = DockRegionScope.maybeOf(context, listen: true);
    if (!identical(nextRegistry, _dockRegistry)) {
      _unregisterDockRegion?.call();
      _dockRegistry = nextRegistry;
      _unregisterDockRegion = nextRegistry?.register(this);
    }

    final nextScope = PageInteractionScope.maybeOf(context, listen: true);
    if (!identical(nextScope, _pageScope)) {
      _pageScope?.activeListenable.removeListener(_onRouteActivityChanged);
      _pageScope = nextScope;
      _pageScope?.activeListenable.addListener(_onRouteActivityChanged);
    }
    if (_pageScope != null) {
      _fallbackRouteActivity.detach();
      _fallbackRoute = null;
    } else {
      final route = peekModalRoute(context);
      _fallbackRoute = route;
      _fallbackRouteActivity.bind(route);
    }

    _tickersEnabled = TickerMode.valuesOf(context).enabled;
    if (!_isRouteInteractive && (_pressed || _dragging)) {
      _scheduleAbortUncommittedPointer();
    }
    if (!_tickersEnabled &&
        (_pressed || _dragging || _hovering || _engine.hasUnsettledMotion)) {
      _scheduleDisabledTickerSettle();
    }
  }

  @override
  void didUpdateWidget(FloatingDock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.items.length != widget.items.length) {
      _rects = const <Rect>[];
    }
    if (!_dragging &&
        !_pressed &&
        oldWidget.index != widget.index &&
        _preview != widget.index) {
      _preview = widget.index;
      if (canAnimate) {
        _engine.placePill(
          _rects[widget.index],
          notify: !isWidgetInBuildPhase(),
        );
        _reportPillProgress();
      }
    }
  }

  @override
  void dispose() {
    _unregisterDockRegion?.call();
    _pageScope?.activeListenable.removeListener(_onRouteActivityChanged);
    _fallbackRouteActivity.detach();
    _glyphCache.dispose();
    _engine.dispose();
    super.dispose();
  }

  @override
  bool containsGlobalPosition(
    Offset globalPosition, {
    ModalRoute<dynamic>? route,
  }) {
    if (!mounted) return false;
    final dockRoute = _modalRoute;
    if (!identical(dockRoute, route)) return false;
    if (dockRoute != null && !dockRoute.isCurrent) return false;
    final ro = _capsuleKey.currentContext?.findRenderObject();
    if (ro is! RenderBox || !ro.attached || !ro.hasSize) return false;
    return ro.paintBounds.contains(ro.globalToLocal(globalPosition));
  }

  void _onRouteActivityChanged() {
    if (mounted && !_isRouteInteractive && (_pressed || _dragging)) {
      _abortUncommittedPointer();
    }
  }

  void _scheduleAbortUncommittedPointer() {
    _activePointer = null;
    ++_tapCancelGen;
    if (_abortPointerScheduled) return;
    _abortPointerScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _abortPointerScheduled = false;
      if (mounted &&
          (_pressed || _dragging) &&
          (!_isRouteInteractive || _activePointer == null)) {
        _abortUncommittedPointer();
      }
    });
  }

  void _abortUncommittedPointer() {
    if (isWidgetInBuildPhase()) {
      _scheduleAbortUncommittedPointer();
      return;
    }
    _activePointer = null;
    if (!_dragging && !_pressed) return;
    _finishInteraction(
      widget.items.isEmpty ? 0 : widget.index.clamp(0, widget.items.length - 1),
      commit: false,
      from: _engine.livePillRect,
      velocityPx: _engine.currentCenterVelocityPx,
    );
  }

  void _scheduleDisabledTickerSettle() {
    if (_disabledTickerSettleScheduled) return;
    _disabledTickerSettleScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _disabledTickerSettleScheduled = false;
      if (mounted && !_tickersEnabled) _settleForDisabledTickers();
    });
  }

  void _settleForDisabledTickers() {
    final hadUncommitted = _pressed || _dragging;
    _hovering = false;
    final fallback = hadUncommitted ? widget.index : _preview;
    _finishInteraction(
      widget.items.isEmpty ? 0 : fallback.clamp(0, widget.items.length - 1),
      commit: false,
      forceImmediate: true,
    );
  }

  /// 统一收口交互/编程切页：零 `setState`，按「先提交目标 → 再解交互锁」顺序避免脉冲回弹。
  void _finishInteraction(
    int target, {
    required bool commit,
    Rect? from,
    double? velocityPx,
    bool forceImmediate = false,
  }) {
    ++_tapCancelGen;
    _activePointer = null;
    _pressed = false;
    _dragging = false;
    _preview = target;
    _engine.endDrag();
    final immediate = forceImmediate || !_tickersEnabled;
    if (canAnimate) {
      if (immediate) {
        _engine.placePill(_rects[target], notify: false);
      } else {
        _engine.snapTo(
          _rects[target],
          from: from,
          initialVelocityPx: velocityPx,
        );
      }
    }
    if (immediate) _engine.resetMotionImmediately();
    if (commit) {
      widget.onTargetIndexHint?.call(target);
      widget.onIndexSelected?.call(target);
    }
    _syncPointerActive();
    if (!immediate) {
      _engine.releaseEdge();
      _syncLift();
    }
    _reportPillProgress();
  }

  void _syncPointerActive() {
    final active = _pressed || _dragging;
    if (active == _reportedPointerActive) return;
    _reportedPointerActive = active;
    widget.onPointerActiveChanged?.call(active);
  }

  void _syncLift() => _engine.setLiftTarget(
    (_dragging || _pressed) ? 1.0 : (_hovering ? 0.25 : 0.0),
  );

  void _hapticTick() {
    if (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS) {
      unawaited(HapticFeedback.selectionClick());
    }
  }

  void animateToIndex(int target) {
    if (target < 0 || target >= widget.items.length) return;
    final wasDragging = _dragging;
    _finishInteraction(
      target,
      commit: true,
      from: wasDragging ? _engine.livePillRect : null,
      velocityPx: wasDragging ? _engine.currentCenterVelocityPx : null,
    );
  }

  // ───────────────────────── 确定性几何与进度 ─────────────────────────

  void _syncGeometry(BoxConstraints constraints, double occupiedHeight) {
    if (occupiedHeight > 0 &&
        (occupiedHeight - _lastReportedOccupiedHeight).abs() > 0.5) {
      _lastReportedOccupiedHeight = occupiedHeight;
      final cb = widget.onOccupiedHeightChanged;
      if (cb != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) cb(occupiedHeight);
        });
      }
    }

    final count = widget.items.length;
    if (count == 0) {
      _rects = const <Rect>[];
      _dockWidth = 0.0;
      _engine.updateGeometry(rects: _rects, dockWidth: 0.0);
      return;
    }

    final idealTotal =
        _shellHPad * 2 +
        count * _idealItemWidth +
        math.max(0, count - 1) * _idealGap;
    final maxAvail = constraints.maxWidth.isFinite
        ? math.max(120.0, constraints.maxWidth - 24.0)
        : idealTotal;
    final ratio = maxAvail >= idealTotal
        ? 1.0
        : ((maxAvail - _shellHPad * 2) /
                  math.max(1.0, idealTotal - _shellHPad * 2))
              .clamp(0.58, 1.0);
    _itemWidth = _idealItemWidth * ratio;
    _itemGap = maxAvail >= idealTotal
        ? _idealGap
        : math.max(2.0, _idealGap * ratio);
    final nextWidth = count * _itemWidth + math.max(0, count - 1) * _itemGap;
    const top = (FloatingDock.height - _itemHeight) / 2;
    final nextRects = List<Rect>.generate(
      count,
      (i) => Rect.fromLTWH(
        i * (_itemWidth + _itemGap),
        top,
        _itemWidth,
        _itemHeight,
      ),
      growable: false,
    );

    if (!_rectsChanged(nextRects) && (nextWidth - _dockWidth).abs() <= 0.5) {
      return;
    }
    _rects = nextRects;
    _dockWidth = nextWidth;
    _engine.updateGeometry(rects: _rects, dockWidth: _dockWidth);
    if (!_dragging) {
      _engine.placePill(_rects[_preview.clamp(0, count - 1)], notify: false);
    }
    _reportPillProgress();
  }

  bool _rectsChanged(List<Rect> next) {
    if (_rects.length != next.length) return true;
    for (var i = 0; i < next.length; i++) {
      final a = _rects[i];
      final b = next[i];
      if ((a.left - b.left).abs() > 0.5 ||
          (a.top - b.top).abs() > 0.5 ||
          (a.width - b.width).abs() > 0.5 ||
          (a.height - b.height).abs() > 0.5) {
        return true;
      }
    }
    return false;
  }

  double _clampX(double x) =>
      _dockWidth <= 0 ? 0.0 : x.clamp(0.0, _dockWidth).toDouble();

  int _indexAt(double x) {
    final n = _rects.length;
    return (n <= 1 || _dockWidth <= 0)
        ? widget.index
        : (x / (_dockWidth / n)).floor().clamp(0, n - 1);
  }

  void _reportPillProgress() {
    if (isWidgetInBuildPhase()) {
      if (_reportPillProgressScheduled) return;
      _reportPillProgressScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _reportPillProgressScheduled = false;
        if (mounted) _reportPillProgress();
      });
      return;
    }
    final cb = widget.onPillProgress;
    if (cb == null || _rects.length < 2) return;
    final first = _rects.first.center.dx;
    final span = _rects.last.center.dx - first;
    if (span.abs() < 0.001) return;
    cb(((_engine.livePillRect.center.dx - first) / span).clamp(0.0, 1.0));
  }

  // ───────────────────────── 手势处理（0 setState） ─────────────────────────

  void _onDockPointerDown(PointerDownEvent event) {
    if (_isRouteInteractive) _activePointer ??= event.pointer;
  }

  void _onDockPointerUp(PointerUpEvent event) {
    if (_activePointer != event.pointer) return;
    _activePointer = null;
    if (_pressed && !_dragging) _scheduleReleaseFallback();
  }

  void _onDockPointerCancel(PointerCancelEvent event) {
    if (_activePointer != null && event.pointer != _activePointer) return;
    _abortUncommittedPointer();
  }

  void _scheduleReleaseFallback() {
    final gen = ++_tapCancelGen;
    Future<void>.microtask(() {
      if (!mounted ||
          gen != _tapCancelGen ||
          _dragging ||
          !_pressed ||
          _activePointer != null) {
        return;
      }
      if (!_isRouteInteractive) {
        _abortUncommittedPointer();
        return;
      }
      final target = widget.items.isEmpty
          ? 0
          : _preview.clamp(0, widget.items.length - 1);
      _finishInteraction(target, commit: true);
    });
  }

  void _onPressDown(DragDownDetails details) {
    if (!canAnimate || _dragging || _pressed || !_isRouteInteractive) return;
    ++_tapCancelGen;
    final x = _clampX(details.localPosition.dx - _shellHPad);
    final target = _indexAt(x);
    widget.onTargetIndexHint?.call(target);
    if (target != _preview) _hapticTick();
    _pressed = true;
    _preview = target;
    _engine.snapTo(_engine.centeredAt(x));
    _syncPointerActive();
    _syncLift();
    _reportPillProgress();
  }

  void _onDragStart(DragStartDetails details) {
    if (!canAnimate || !_isRouteInteractive) return;
    ++_tapCancelGen;
    final rawX = details.localPosition.dx - _shellHPad;
    final x = _clampX(rawX);
    final nextPreview = _indexAt(x);
    if (nextPreview != _preview) {
      _hapticTick();
      widget.onTargetIndexHint?.call(nextPreview);
    }
    _dragging = true;
    _preview = nextPreview;
    _engine.startDrag(dragX: x, rawDragX: rawX);
    _syncPointerActive();
    _syncLift();
    _reportPillProgress();
  }

  void _onDragUpdate(DragUpdateDetails details) {
    if (!_dragging) return;
    if (!_isRouteInteractive) {
      _abortUncommittedPointer();
      return;
    }
    final rawX = details.localPosition.dx - _shellHPad;
    final x = _clampX(rawX);
    final nextPreview = _indexAt(x);
    if (nextPreview != _preview) {
      _hapticTick();
      widget.onTargetIndexHint?.call(nextPreview);
      _preview = nextPreview;
    }
    _engine.updateDrag(dragX: x, rawDragX: rawX);
  }

  void _onDragEnd(DragEndDetails details) {
    if (!_dragging) return;
    if (!_isRouteInteractive) {
      _abortUncommittedPointer();
      return;
    }
    _finishInteraction(
      _preview.clamp(0, widget.items.length - 1),
      commit: true,
      from: _engine.livePillRect,
      velocityPx: _engine.currentCenterVelocityPx,
    );
  }

  void _onDragCancel() {
    if (_dragging) _abortUncommittedPointer();
  }

  void _onTapUp(TapUpDetails details) {
    if (_dragging) return;
    if (!_isRouteInteractive) {
      _abortUncommittedPointer();
      return;
    }
    if (!canAnimate) {
      _finishInteraction(_preview, commit: false);
      return;
    }
    final target = _indexAt(_clampX(details.localPosition.dx - _shellHPad));
    _finishInteraction(target, commit: true);
  }

  void _onTapCancel() {
    if (_pressed && _activePointer == null) _scheduleReleaseFallback();
  }

  // ───────────────────────── 构建 ─────────────────────────

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final baseTextStyle = DefaultTextStyle.of(context).style;
    final textScaler = MediaQuery.textScalerOf(context);
    final boldText = MediaQuery.boldTextOf(context);
    final bottomSafeInset = math.max(
      MediaQuery.paddingOf(context).bottom,
      MediaQuery.viewPaddingOf(context).bottom,
    );
    final occupiedHeight =
        FloatingDock.height + FloatingDock.bottomMargin + bottomSafeInset;
    final restColor = Color.alphaBlend(
      scheme.primary.withValues(alpha: 0.11),
      scheme.surfaceContainerLowest,
    );
    final lensColor = Color.alphaBlend(
      scheme.primary.withValues(alpha: 0.04),
      scheme.surfaceContainerLowest,
    ).withValues(alpha: 0.95);
    final rimColor = scheme.primary.withValues(alpha: 0.22);
    final labelStyle = baseTextStyle.copyWith(
      fontSize: 11,
      height: 1.15,
      color: scheme.onSurfaceVariant,
      fontWeight: FontWeight.w500,
    );

    return Padding(
      padding: EdgeInsets.only(
        bottom: FloatingDock.bottomMargin + bottomSafeInset,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          _syncGeometry(constraints, occupiedHeight);
          final glyphs = _glyphCache.resolve(
            items: widget.items,
            rects: _rects,
            primaryColor: scheme.primary,
            textScaler: textScaler,
            boldText: boldText,
            baseTextStyle: baseTextStyle,
          );
          final capsuleBackdrop = Positioned.fill(
            child: RepaintBoundary(
              child: Container(
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerLowest,
                  borderRadius: BorderRadius.circular(FloatingDock.height / 2),
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.14),
                      blurRadius: 18,
                      offset: const Offset(0, 8),
                    ),
                  ],
                  border: Border.all(
                    color: scheme.outlineVariant.withValues(alpha: 0.36),
                  ),
                ),
              ),
            ),
          );
          final innerContent = SizedBox(
            width: _dockWidth,
            height: FloatingDock.height,
            child: Stack(
              clipBehavior: Clip.none,
              alignment: Alignment.center,
              children: <Widget>[
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    for (var i = 0; i < widget.items.length; i++) ...<Widget>[
                      if (i > 0) SizedBox(width: _itemGap),
                      _DockButton(
                        item: widget.items[i],
                        width: _itemWidth,
                        labelStyle: labelStyle,
                        selected: i == widget.index,
                        onSemanticTap: () => animateToIndex(i),
                      ),
                    ],
                  ],
                ),
                Positioned.fill(
                  child: IgnorePointer(
                    child: CustomPaint(
                      painter: _LensPainter(
                        engine: _engine,
                        glyphs: glyphs,
                        restColor: restColor,
                        lensColor: lensColor,
                        rimColor: rimColor,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );

          return Center(
            child: RepaintBoundary(
              child: MouseRegion(
                onEnter: (_) {
                  _hovering = true;
                  _syncLift();
                },
                onExit: (_) {
                  _hovering = false;
                  _syncLift();
                },
                child: GestureDetector(
                  key: _capsuleKey,
                  behavior: HitTestBehavior.opaque,
                  onTapUp: _onTapUp,
                  onTapCancel: _onTapCancel,
                  onHorizontalDragDown: _onPressDown,
                  onHorizontalDragStart: _onDragStart,
                  onHorizontalDragUpdate: _onDragUpdate,
                  onHorizontalDragEnd: _onDragEnd,
                  onHorizontalDragCancel: _onDragCancel,
                  child: Listener(
                    behavior: HitTestBehavior.translucent,
                    onPointerDown: _onDockPointerDown,
                    onPointerUp: _onDockPointerUp,
                    onPointerCancel: _onDockPointerCancel,
                    child:
                        ValueListenableBuilder<({double edge, double scale})>(
                          valueListenable: _engine.shellTransform,
                          child: innerContent,
                          builder: (_, transform, child) => Transform.translate(
                            offset: Offset(transform.edge, 0),
                            child: SizedBox(
                              width: _dockWidth + _shellHPad * 2,
                              height: FloatingDock.height,
                              child: Stack(
                                clipBehavior: Clip.none,
                                alignment: Alignment.center,
                                children: <Widget>[
                                  capsuleBackdrop,
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: _shellHPad,
                                    ),
                                    child: Transform.scale(
                                      scale: transform.scale,
                                      child: child,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

// ───────────────────────── 单 Ticker 物理引擎 ─────────────────────────

class _SpringChannel {
  _SpringChannel(this._value) : _target = _value;

  SpringSimulation? _sim;
  double _time = 0.0;
  double _value;
  double _target;
  double _velocity = 0.0;

  double get value => _value;
  double get target => _target;
  double get velocity => _velocity;
  bool get isAnimating => _sim != null;

  void jumpTo(double next) {
    _sim = null;
    _time = 0.0;
    _value = next;
    _target = next;
    _velocity = 0.0;
  }

  void animateTo(
    double next,
    SpringDescription spring, {
    double? initialVelocity,
    Tolerance tolerance = Tolerance.defaultTolerance,
  }) {
    final vel = initialVelocity ?? (_sim?.dx(_time) ?? 0.0);
    _target = next;
    _time = 0.0;
    _velocity = vel;
    _sim = SpringSimulation(spring, _value, next, vel, tolerance: tolerance);
  }

  bool step(double dt, {double? clampMin, double? clampMax}) {
    final sim = _sim;
    if (sim == null) return false;
    _time += dt;
    var next = sim.x(_time);
    if (clampMin != null && clampMax != null) {
      next = next.clamp(clampMin, clampMax);
    }
    _value = next;
    _velocity = sim.dx(_time);
    if (sim.isDone(_time)) {
      _sim = null;
      _value = _target;
      _velocity = 0.0;
    }
    return true;
  }
}

class _DockPhysicsEngine extends ChangeNotifier {
  _DockPhysicsEngine({
    required TickerProvider vsync,
    required this.onProgressChanged,
  }) {
    _ticker = vsync.createTicker(_onTick);
  }

  static const _slideSpring = SpringDescription(
    mass: 1.0,
    stiffness: 1150.0,
    damping: 68.0,
  );
  static const _slideTolerance = Tolerance(distance: 2e-3, velocity: 4e-2);
  static const _liftTolerance = Tolerance(distance: 3e-3, velocity: 2e-2);
  static const _edgeTolerance = Tolerance(distance: 5e-2, velocity: 5e-1);
  static const _liftUpSpring = SpringDescription(
    mass: 1.0,
    stiffness: 520.0,
    damping: 22.0,
  );
  static const _liftDownSpring = SpringDescription(
    mass: 1.0,
    stiffness: 420.0,
    damping: 36.0,
  );
  static const _edgeSpring = SpringDescription(
    mass: 1.0,
    stiffness: 420.0,
    damping: 18.0,
  );
  static const double _maxMonotonicSlideVelocity = 31.5;
  static const double _followRate = 28.0;
  static const double _stretchK = 340.0;
  static const double _stretchC = 15.0;
  static const double _fullStretchSpeed = 1500.0;

  final VoidCallback onProgressChanged;
  late final Ticker _ticker;
  Duration _lastTick = Duration.zero;
  bool _disposed = false;

  List<Rect> _rects = const <Rect>[];
  double _dockWidth = 0.0;
  Rect _from = Rect.zero;
  Rect _to = Rect.zero;

  final _SpringChannel _slide = _SpringChannel(1.0);
  final _SpringChannel _lift = _SpringChannel(0.0);
  final _SpringChannel _edge = _SpringChannel(0.0);

  bool _dragging = false;
  double _dragX = 0.0;
  double _followX = 0.0;
  double _lastCx = 0.0;
  double _lastCenterVelPx = 0.0;
  double _stretch = 0.0;
  double _stretchVel = 0.0;

  final ValueNotifier<({double edge, double scale})> shellTransform =
      ValueNotifier<({double edge, double scale})>((edge: 0.0, scale: 1.0));

  double get lift => _lift.value;

  bool get hasUnsettledMotion =>
      _ticker.isActive ||
      _slide.isAnimating ||
      _lift.isAnimating ||
      _edge.isAnimating ||
      _dragging ||
      _stretch != 0.0 ||
      _lift.value != 0.0 ||
      _edge.value != 0.0;

  Rect get _pillRect => (!_slide.isAnimating || _slide.value >= 1.0)
      ? _to
      : (Rect.lerp(_from, _to, _slide.value.clamp(0.0, 1.0)) ?? _to);

  Rect get livePillRect => _dragging ? centeredAt(_followX) : _pillRect;

  double get currentCenterVelocityPx => _dragging
      ? _lastCenterVelPx
      : (_slide.isAnimating
            ? _slide.velocity * (_to.center.dx - _from.center.dx)
            : 0.0);

  void updateGeometry({required List<Rect> rects, required double dockWidth}) {
    _rects = rects;
    _dockWidth = dockWidth;
  }

  Rect centeredAt(double x) {
    if (_rects.isEmpty) return Rect.zero;
    final n = _rects.length;
    Rect base;
    if (n == 1 || _dockWidth <= 0) {
      base = _rects.first;
    } else {
      final half = _dockWidth / (2 * n);
      final usable = _dockWidth - 2 * half;
      final pos = usable <= 0
          ? 0.0
          : ((x - half) / usable).clamp(0.0, 1.0) * (n - 1);
      final idx = pos.floor().clamp(0, n - 2);
      base = Rect.lerp(_rects[idx], _rects[idx + 1], pos - idx) ?? _rects[idx];
    }
    final halfW = base.width / 2;
    final cx = x.clamp(halfW, math.max(halfW, _dockWidth - halfW)).toDouble();
    return Rect.fromCenter(
      center: Offset(cx, base.center.dy),
      width: base.width,
      height: base.height,
    );
  }

  Rect computeLensRect() {
    final base = livePillRect;
    if (!_isValidLensRect(base)) return Rect.zero;
    final l = _lift.value.clamp(-0.15, 1.3);
    final s = _stretch.clamp(-1.2, 1.2);
    final mag = s.abs();
    final w = base.width * (1.0 + 0.16 * l) * (1.0 + 0.30 * mag);
    final h = base.height * (1.0 + 0.34 * l) * (1.0 - 0.14 * mag);
    return Rect.fromCenter(
      center: base.center.translate(s * base.width * 0.08, 0),
      width: w,
      height: h,
    );
  }

  void placePill(Rect rect, {bool notify = true}) {
    _slide.jumpTo(1.0);
    _from = rect;
    _to = rect;
    _lastCx = rect.center.dx;
    if (notify) notifyListeners();
  }

  void snapTo(Rect rect, {Rect? from, double? initialVelocityPx}) {
    if (_to == rect &&
        from == null &&
        (_slide.isAnimating || _pillRect == rect)) {
      return;
    }
    final inheritedVelPx = initialVelocityPx ?? currentCenterVelocityPx;
    final startRect = from ?? _pillRect;
    final dx = rect.center.dx - startRect.center.dx;
    if (dx.abs() < 0.05 &&
        (rect.width - startRect.width).abs() < 0.05 &&
        (rect.height - startRect.height).abs() < 0.05 &&
        (rect.center.dy - startRect.center.dy).abs() < 0.05) {
      placePill(rect);
      onProgressChanged();
      return;
    }

    final normalizedVel = (dx.abs() >= 0.5 && inheritedVelPx * dx > 0)
        ? (inheritedVelPx / dx).clamp(0.0, _maxMonotonicSlideVelocity)
        : 0.0;
    _from = startRect;
    _to = rect;
    _slide.jumpTo(0.0);
    _slide.animateTo(
      1.0,
      _slideSpring,
      initialVelocity: normalizedVel,
      tolerance: _slideTolerance,
    );
    _lastCx = startRect.center.dx;
    _ensureTicking();
    notifyListeners();
  }

  void startDrag({required double dragX, required double rawDragX}) {
    final startX = livePillRect.center.dx;
    final carryVelPx = currentCenterVelocityPx;
    _dragging = true;
    _dragX = dragX;
    _followX = startX;
    _slide.jumpTo(1.0);
    _lastCx = startX;
    _lastCenterVelPx = carryVelPx;
    _updateEdgePull(rawDragX);
    _ensureTicking();
    notifyListeners();
  }

  void updateDrag({required double dragX, required double rawDragX}) {
    _dragX = dragX;
    _updateEdgePull(rawDragX);
    _ensureTicking();
  }

  void endDrag() => _dragging = false;

  void setLiftTarget(double target) {
    if (_lift.target == target &&
        !_lift.isAnimating &&
        (_lift.value - target).abs() < 1e-4) {
      return;
    }
    _lift.animateTo(
      target,
      target > _lift.value ? _liftUpSpring : _liftDownSpring,
      tolerance: _liftTolerance,
    );
    _ensureTicking();
  }

  void _updateEdgePull(double rawDragX) {
    if (_dockWidth <= 0) return;
    final over = rawDragX < 0
        ? rawDragX
        : (rawDragX > _dockWidth ? rawDragX - _dockWidth : 0.0);
    _edge.jumpTo(
      over == 0 ? 0.0 : over.sign * 10.0 * (1.0 - math.exp(-over.abs() / 60.0)),
    );
    _syncShellTransform();
  }

  void releaseEdge() {
    if (_edge.value.abs() < 0.05) {
      _edge.jumpTo(0.0);
      _syncShellTransform();
      return;
    }
    _edge.animateTo(
      0.0,
      _edgeSpring,
      initialVelocity: 0.0,
      tolerance: _edgeTolerance,
    );
    _ensureTicking();
  }

  void resetMotionImmediately() {
    _slide.jumpTo(1.0);
    _lift.jumpTo(0.0);
    _edge.jumpTo(0.0);
    _stretch = 0.0;
    _stretchVel = 0.0;
    _lastCenterVelPx = 0.0;
    if (_ticker.isActive) _ticker.stop();
    _syncShellTransform();
    notifyListeners();
  }

  void _ensureTicking() {
    if (_disposed || _ticker.isActive) return;
    _lastTick = Duration.zero;
    _lastCx = livePillRect.center.dx;
    _ticker.start();
  }

  void _syncShellTransform() {
    final edge = _edge.value;
    final scale = 1.0 + 0.015 * _lift.value.clamp(0.0, 1.2);
    final cur = shellTransform.value;
    if ((cur.edge - edge).abs() > 1e-4 || (cur.scale - scale).abs() > 1e-5) {
      shellTransform.value = (edge: edge, scale: scale);
    }
  }

  void _onTick(Duration elapsed) {
    if (_disposed) return;
    final rawDt = (elapsed - _lastTick).inMicroseconds / 1e6;
    _lastTick = elapsed;
    if (rawDt <= 0.0) return;

    var progressMoved = _slide.step(rawDt, clampMin: 0.0, clampMax: 1.0);
    if (_dragging) {
      final prevFollow = _followX;
      _followX += (_dragX - _followX) * (1.0 - math.exp(-_followRate * rawDt));
      if ((_dragX - _followX).abs() < 0.05) _followX = _dragX;
      if ((_followX - prevFollow).abs() > 1e-4) progressMoved = true;
    }
    _lift.step(rawDt);
    _edge.step(rawDt);

    final cx = livePillRect.center.dx;
    final v = (cx - _lastCx) / rawDt;
    _lastCx = cx;
    _lastCenterVelPx = v;
    final target = (v / _fullStretchSpeed).clamp(-1.0, 1.0);
    final simDt = rawDt.clamp(0.0, 0.32);
    final steps = math.max(1, (simDt / 0.016).ceil());
    final h = simDt / steps;
    for (var i = 0; i < steps; i++) {
      _stretchVel +=
          (_stretchK * (target - _stretch) - _stretchC * _stretchVel) * h;
      _stretch = (_stretch + _stretchVel * h).clamp(-1.2, 1.2);
    }

    final chasing = _dragging && (_dragX - _followX).abs() > 0.05;
    if (!chasing &&
        !_slide.isAnimating &&
        target.abs() < 1e-3 &&
        _stretch.abs() < 2e-3 &&
        _stretchVel.abs() < 1e-2) {
      _stretch = 0.0;
      _stretchVel = 0.0;
      _lastCenterVelPx = 0.0;
    }

    _syncShellTransform();
    if (progressMoved) onProgressChanged();
    notifyListeners();

    if (!_slide.isAnimating &&
        !_lift.isAnimating &&
        !_edge.isAnimating &&
        !chasing &&
        _stretch == 0.0 &&
        _stretchVel == 0.0) {
      _ticker.stop();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _ticker.dispose();
    shellTransform.dispose();
    super.dispose();
  }
}

// ───────────────────────── Q1=A 标准 RRect 液态透镜 ─────────────────────────

bool _isValidLensRect(Rect rect) =>
    !rect.isEmpty && rect.isFinite && rect.width > 0 && rect.height > 0;

RRect _buildLensRRect(Rect rect) => _isValidLensRect(rect)
    ? RRect.fromRectAndRadius(rect, Radius.circular(rect.shortestSide / 2))
    : RRect.zero;

class _LensGlyphCache {
  List<_LensGlyphEntry> _entries = const <_LensGlyphEntry>[];
  final List<_LensGlyphEntry> _pendingDispose = <_LensGlyphEntry>[];
  Color? _color;
  List<FloatingDockItem>? _items;
  List<Rect>? _rects;
  TextScaler? _scaler;
  bool? _bold;
  String? _font;
  List<String>? _fallback;

  List<_LensGlyphEntry> resolve({
    required List<FloatingDockItem> items,
    required List<Rect> rects,
    required Color primaryColor,
    required TextScaler textScaler,
    required bool boldText,
    required TextStyle baseTextStyle,
  }) {
    final count = math.min(items.length, rects.length);
    final font = baseTextStyle.fontFamily;
    final fallback = baseTextStyle.fontFamilyFallback;
    if (_color == primaryColor &&
        listEquals(_items, items) &&
        identical(_rects, rects) &&
        _scaler == textScaler &&
        _bold == boldText &&
        _font == font &&
        listEquals(_fallback, fallback) &&
        _entries.length == count) {
      return _entries;
    }
    if (_entries.isNotEmpty) {
      final stale = _entries;
      _pendingDispose.addAll(stale);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        for (final entry in stale) {
          entry.dispose();
          _pendingDispose.remove(entry);
        }
      });
    }
    _entries = List<_LensGlyphEntry>.generate(
      count,
      (i) => _LensGlyphEntry.layout(
        item: items[i],
        itemRect: rects[i],
        primaryColor: primaryColor,
        textScaler: textScaler,
        boldText: boldText,
        baseTextStyle: baseTextStyle,
      ),
      growable: false,
    );
    _color = primaryColor;
    _items = List<FloatingDockItem>.of(items, growable: false);
    _rects = rects;
    _scaler = textScaler;
    _bold = boldText;
    _font = font;
    _fallback = fallback == null
        ? null
        : List<String>.of(fallback, growable: false);
    return _entries;
  }

  void dispose() {
    for (final entry in _entries) {
      entry.dispose();
    }
    for (final entry in _pendingDispose) {
      entry.dispose();
    }
    _entries = const <_LensGlyphEntry>[];
    _pendingDispose.clear();
  }
}

class _LensGlyphEntry {
  _LensGlyphEntry._({
    required this.itemRect,
    required this.iconPainter,
    required this.labelPainter,
    required this.iconOffset,
    required this.labelOffset,
  });

  factory _LensGlyphEntry.layout({
    required FloatingDockItem item,
    required Rect itemRect,
    required Color primaryColor,
    required TextScaler textScaler,
    required bool boldText,
    required TextStyle baseTextStyle,
  }) {
    final iconPainter = TextPainter(
      text: TextSpan(
        text: String.fromCharCode(item.activeIcon.codePoint),
        style: TextStyle(
          fontFamily: item.activeIcon.fontFamily,
          package: item.activeIcon.fontPackage,
          fontSize: 20,
          height: 1.0,
          color: primaryColor,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final labelPainter = TextPainter(
      text: TextSpan(
        text: item.label,
        style: baseTextStyle.copyWith(
          fontSize: 11,
          height: 1.15,
          color: primaryColor,
          fontWeight: boldText ? FontWeight.w700 : FontWeight.w600,
        ),
      ),
      textDirection: TextDirection.ltr,
      textScaler: textScaler,
      maxLines: 1,
    )..layout();
    final topY = itemRect.center.dy - (22.0 + labelPainter.height) / 2;
    return _LensGlyphEntry._(
      itemRect: itemRect,
      iconPainter: iconPainter,
      labelPainter: labelPainter,
      iconOffset: Offset(
        itemRect.center.dx - iconPainter.width / 2,
        topY + (20.0 - iconPainter.height) / 2,
      ),
      labelOffset: Offset(
        itemRect.center.dx - labelPainter.width / 2,
        topY + 22.0,
      ),
    );
  }

  final Rect itemRect;
  final TextPainter iconPainter;
  final TextPainter labelPainter;
  final Offset iconOffset;
  final Offset labelOffset;
  bool _disposed = false;

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    iconPainter.dispose();
    labelPainter.dispose();
  }
}

class _LensPainter extends CustomPainter {
  _LensPainter({
    required this.engine,
    required this.glyphs,
    required this.restColor,
    required this.lensColor,
    required this.rimColor,
  }) : super(repaint: engine);

  final _DockPhysicsEngine engine;
  final List<_LensGlyphEntry> glyphs;
  final Color restColor;
  final Color lensColor;
  final Color rimColor;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = engine.computeLensRect();
    if (!_isValidLensRect(rect)) return;
    final rrect = _buildLensRRect(rect);
    final elev = Curves.easeOut.transform(engine.lift.clamp(0.0, 1.0));
    final zoom = 1.0 + 0.28 * elev;

    canvas.drawRRect(
      rrect,
      Paint()..color = Color.lerp(restColor, lensColor, elev) ?? restColor,
    );

    canvas.save();
    canvas.clipRRect(rrect);
    for (final entry in glyphs) {
      final itemRect = entry.itemRect;
      if (!_isValidLensRect(itemRect) ||
          !itemRect.inflate(8.0).overlaps(rect)) {
        continue;
      }
      canvas.save();
      final pivot = itemRect.center;
      canvas.translate(pivot.dx, pivot.dy);
      canvas.scale(zoom, zoom);
      canvas.translate(-pivot.dx, -pivot.dy);
      entry.iconPainter.paint(canvas, entry.iconOffset);
      entry.labelPainter.paint(canvas, entry.labelOffset);
      canvas.restore();
    }
    canvas.restore();

    final rimAlpha = 0.14 + 0.45 * elev;
    canvas.drawRRect(
      rrect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.9 + 0.2 * elev
        ..color = rimColor.withValues(
          alpha: (rimColor.a * rimAlpha).clamp(0.0, 1.0),
        ),
    );
  }

  @override
  bool shouldRepaint(covariant _LensPainter oldDelegate) =>
      !identical(oldDelegate.engine, engine) ||
      !identical(oldDelegate.glyphs, glyphs) ||
      oldDelegate.restColor != restColor ||
      oldDelegate.lensColor != lensColor ||
      oldDelegate.rimColor != rimColor;
}

class _DockButton extends StatelessWidget {
  const _DockButton({
    required this.item,
    required this.width,
    required this.labelStyle,
    required this.selected,
    required this.onSemanticTap,
  });

  final FloatingDockItem item;
  final double width;
  final TextStyle labelStyle;
  final bool selected;
  final VoidCallback onSemanticTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      onTap: onSemanticTap,
      child: ConstrainedBox(
        constraints: BoxConstraints.tightFor(width: width, height: 46),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              Icon(item.icon, size: 20, color: labelStyle.color),
              const SizedBox(height: 2),
              Text(
                item.label,
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.fade,
                style: labelStyle,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

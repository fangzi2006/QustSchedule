/// 课表虚拟轨道翻页组件（`WeekPager` + `WeekPagerController`）。
///
/// 核心架构（逻辑周次与物理轨道解耦）：
///  1. **单 `Ticker` 懒物理引擎**：静止时 0 `Ticker` 运转；`TickerMode` 失活时立即收敛停帧；
///  2. **手势一次一页**：以起手页为锚，快滑严格翻相邻 1 页、慢松 `1/3` 阈值吸附、`170ms`
///     无过冲落页弹簧；`HorizontalDragGestureRecognizer(DragStartBehavior.down)` 起手零死区，
///     按下不拖拽天然不打断在途翻页动画；
///  3. **多页飞掠质感 + 严格 O(1) 真实页**：跨 2 周及以上跳转时仅挂载 1 个真实目标页，
///     中间插入 `1~4` 个超轻 Canvas 掠过页（[flybyBuilder]）配先快后慢阻尼曲线与极轻页缘边影，
///     全程 0 中间重型 Widget 建毁、落地 `ValueKey` 原地复用 0 重建；中途手指拖拽即时升级为真页；
///  4. **离屏严格 `Offstage` 隔离 + 错峰单帧挂邻页**：静止期离屏邻页已完成布局但 0 绘制、
///     0 命中、0 语义泄漏；开启邻周预挂时每帧最多补挂 1 页，消除单帧双页尖峰。
library;

import 'dart:async' show Completer;
import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show ValueListenable, visibleForTesting;
import 'package:flutter/gestures.dart'
    show
        DragEndDetails,
        DragStartBehavior,
        DragStartDetails,
        DragUpdateDetails,
        GestureBinding,
        HorizontalDragGestureRecognizer,
        PointerDeviceKind,
        PointerScrollEvent,
        PointerSignalEvent,
        kMinFlingVelocity,
        kTouchSlop;
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart'
    show SpringDescription, SpringSimulation, Tolerance;
import 'package:flutter/scheduler.dart' show Ticker;

/// 手势落页弹簧：170ms 无过冲，收敛利落。
final SpringDescription _kSnapSpring = SpringDescription.withDurationAndBounce(
  duration: const Duration(milliseconds: 170),
  bounce: 0,
);

const Tolerance _kPosTolerance = Tolerance(distance: 1e-3, velocity: 1e-2);

/// 慢速松手触发翻页的最小拖行比例（1/3 页）。
const double _kFlipFraction = 1 / 3;

/// 单步程序化翻页时长与曲线。
const Duration _kSingleFlipDuration = Duration(milliseconds: 180);
const Curve _kSingleFlipCurve = Curves.easeOut;

/// 跨多周飞掠非对称阻尼曲线：前段高速掠过中间页，后段丝滑制动停靠真实目标页。
const Curve _kFlybyCurve = Cubic(0.16, 0.90, 0.26, 1.0);

/// 支持触控、鼠标拖拽、触控板与手写笔（与 `AppScrollBehavior` 一致）。
const Set<PointerDeviceKind> _kPagerDragDevices = <PointerDeviceKind>{
  PointerDeviceKind.touch,
  PointerDeviceKind.mouse,
  PointerDeviceKind.trackpad,
  PointerDeviceKind.stylus,
  PointerDeviceKind.invertedStylus,
};

typedef _TrackSlot = ({int page, bool isProxy});

/// 课表虚拟轨道翻页控制器。
class WeekPagerController {
  WeekPagerController({this.initialPage = 0});

  final int initialPage;
  _WeekPagerState? _state;

  bool get hasClients => _state != null;

  /// 当前连续逻辑页码（0-based，与 `week - 1` 同口径；未挂载时返回 null）。
  double? get page => _state?._logicalPage;

  /// 是否正处于手势拖拽、弹簧吸附或程序翻页动画中。
  bool get isMoving => _state?._isMoving ?? false;

  @visibleForTesting
  int get debugTrackLength => _state?._track.length ?? 0;

  @visibleForTesting
  int get debugRealSlotCount =>
      _state?._track.where((s) => !s.isProxy).length ?? 0;

  @visibleForTesting
  int get debugProxySlotCount =>
      _state?._track.where((s) => s.isProxy).length ?? 0;

  @visibleForTesting
  bool get debugNeighborPreloadEnabled =>
      _state?._neighborPreloadEnabled ?? false;

  /// 平滑翻至目标页（0-based）。跨多周时自动启用轻量掠过页展现多页飞掠质感。
  Future<void> animateToPage(int page) =>
      _state?._animateToPage(page) ?? Future<void>.value();

  /// 瞬间切至目标页（0-based）。
  void jumpToPage(int page) => _state?._jumpToPage(page);

  void dispose() {
    _state = null;
  }
}

/// 逻辑周次与物理槽位解耦的课表翻页容器。
class WeekPager extends StatefulWidget {
  const WeekPager({
    super.key,
    required this.controller,
    required this.itemCount,
    required this.itemBuilder,
    this.flybyBuilder,
    this.neighborPreloadEnabled = false,
    this.onShownPageChanged,
    this.onSettledPageChanged,
    this.onMotionChanged,
    this.onViewportHeightChanged,
  });

  final WeekPagerController controller;
  final int itemCount;
  final Widget Function(BuildContext context, int page) itemBuilder;

  /// 跨多周跳转时用于绘制中间掠过页的轻量构建器；为 null 时退化为单屏直滑。
  final Widget Function(BuildContext context, int page)? flybyBuilder;

  /// 是否开启静止态相邻 1 周预挂（冷启动首帧传 false，预热完 ±1 周后置 true，错峰单帧挂载）。
  final bool neighborPreloadEnabled;

  /// 视图主导页跨过中点或程序跳转定标时回调（用于实时更新顶栏，不写落定状态）。
  final ValueChanged<int>? onShownPageChanged;

  /// 手势或动画彻底停稳后回调（用于回写落定周次）。
  final ValueChanged<int>? onSettledPageChanged;

  /// 运动态切换回调（`true` 暂停空闲预热，`false` 恢复空闲预热）。
  final ValueChanged<bool>? onMotionChanged;

  /// 视口总高度变化回调（供周视图精确推导表头高度，零硬编码对齐掠过页）。
  final ValueChanged<double>? onViewportHeightChanged;

  @override
  State<WeekPager> createState() => _WeekPagerState();
}

class _WeekPagerState extends State<WeekPager>
    with SingleTickerProviderStateMixin {
  late List<_TrackSlot> _track;
  late final ValueNotifier<double> _trackPos;
  late final ValueNotifier<bool> _movingNotifier = ValueNotifier<bool>(false);
  late final Listenable _slotMotionSignal = Listenable.merge(<Listenable>[
    _trackPos,
    _movingNotifier,
  ]);

  Ticker? _ticker;
  SpringSimulation? _spring;
  Duration? _lastTickElapsed;

  bool _curvedActive = false;
  double _curvedFrom = 0.0;
  double _curvedTo = 0.0;
  Duration _curvedDuration = _kSingleFlipDuration;
  Curve _curvedCurve = _kSingleFlipCurve;
  Completer<void>? _animCompleter;

  bool _dragging = false;
  bool _dragPending = false;
  double _dragPendingDx = 0.0;
  int? _gestureOriginPage;
  int? _headingToPage;
  int? _animatingToPage;
  int _settledPage = 0;
  int _lastReportedShownPage = -1;
  double _viewportWidth = 0.0;
  double _lastReportedViewportHeight = -1.0;

  bool _neighborMountScheduled = false;
  int _neighborMountGen = 0;
  ValueListenable<TickerModeData>? _tickerModeNotifier;
  bool _tickersEnabled = true;

  bool get _neighborPreloadEnabled => widget.neighborPreloadEnabled;

  bool get _isAnimating => _spring != null || _curvedActive;

  bool get _isMoving => _dragging || _isAnimating;

  int get _lastPage => math.max(0, widget.itemCount - 1);

  double get _logicalPage {
    if (_track.isEmpty) return 0.0;
    final pos = _trackPos.value.clamp(0.0, (_track.length - 1).toDouble());
    final lowIdx = pos.floor();
    final highIdx = pos.ceil();
    if (lowIdx == highIdx) return _track[lowIdx].page.toDouble();
    final t = pos - lowIdx;
    final p =
        _track[lowIdx].page + (_track[highIdx].page - _track[lowIdx].page) * t;
    final rounded = p.roundToDouble();
    return (p - rounded).abs() < 1e-4 ? rounded : p;
  }

  @override
  void initState() {
    super.initState();
    final start = widget.controller.initialPage.clamp(0, _lastPage);
    _settledPage = start;
    _lastReportedShownPage = start;
    _track = <_TrackSlot>[(page: start, isProxy: false)];
    _trackPos = ValueNotifier<double>(0.0);
    widget.controller._state = this;
    if (widget.neighborPreloadEnabled) {
      _scheduleStaggeredNeighborMount();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextTicker = TickerMode.getValuesNotifier(context);
    if (!identical(nextTicker, _tickerModeNotifier)) {
      _tickerModeNotifier?.removeListener(_onTickerModeChanged);
      _tickerModeNotifier = nextTicker;
      _tickerModeNotifier!.addListener(_onTickerModeChanged);
      _tickersEnabled = nextTicker.value.enabled;
      if (!_tickersEnabled) {
        _settleImmediatelyForDisabledTickers();
      }
    }
  }

  @override
  void didUpdateWidget(covariant WeekPager oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      if (oldWidget.controller._state == this) {
        oldWidget.controller._state = null;
      }
      widget.controller._state = this;
    }
    if (widget.itemCount != oldWidget.itemCount) {
      _reconcileTrackForItemCount();
    }
    if (widget.neighborPreloadEnabled && !oldWidget.neighborPreloadEnabled) {
      _scheduleStaggeredNeighborMount();
    }
  }

  void _reconcileTrackForItemCount() {
    final clamped = _settledPage.clamp(0, _lastPage);
    final hasOutOfBounds =
        clamped != _settledPage ||
        _track.any((s) => s.page > _lastPage) ||
        (_animatingToPage != null && _animatingToPage! > _lastPage) ||
        (_headingToPage != null && _headingToPage! > _lastPage);
    if (!hasOutOfBounds) {
      if (widget.neighborPreloadEnabled && !_isMoving) {
        _scheduleStaggeredNeighborMount();
      }
      return;
    }
    final wasMoving = _movingNotifier.value;
    _cancelNeighborMount();
    _dragging = false;
    _dragPending = false;
    _dragPendingDx = 0.0;
    _gestureOriginPage = null;
    _animatingToPage = null;
    _headingToPage = null;
    _stopMotion(completeAnim: true);
    _settledPage = clamped;

    final nextTrack = <_TrackSlot>[
      for (final slot in _track)
        if (!slot.isProxy &&
            slot.page >= 0 &&
            slot.page <= _lastPage &&
            (slot.page == clamped ||
                slot.page == clamped - 1 ||
                slot.page == clamped + 1))
          slot,
    ];
    if (!nextTrack.any((s) => s.page == clamped)) {
      nextTrack.add((page: clamped, isProxy: false));
    }
    nextTrack.sort((a, b) => a.page.compareTo(b.page));
    final targetIdx = nextTrack.indexWhere((s) => s.page == clamped);
    _track = nextTrack;
    _trackPos.value = targetIdx.toDouble();
    _movingNotifier.value = false;

    // 避免在 didUpdateWidget（build 期）同步触发父级回调引发重入重建。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _isMoving) return;
      if (wasMoving) widget.onMotionChanged?.call(false);
      _reportShownPage(_settledPage);
      widget.onSettledPageChanged?.call(_settledPage);
      if (widget.neighborPreloadEnabled) {
        _scheduleStaggeredNeighborMount();
      }
    });
  }

  @override
  void dispose() {
    _tickerModeNotifier?.removeListener(_onTickerModeChanged);
    _cancelNeighborMount();
    _stopMotion(completeAnim: true);
    _ticker?.dispose();
    _ticker = null;
    if (widget.controller._state == this) {
      widget.controller._state = null;
    }
    _trackPos.dispose();
    _movingNotifier.dispose();
    super.dispose();
  }

  void _onTickerModeChanged() {
    if (!mounted) return;
    final enabled = _tickerModeNotifier?.value.enabled ?? true;
    if (enabled == _tickersEnabled) return;
    _tickersEnabled = enabled;
    if (!enabled) {
      _cancelNeighborMount();
      _settleImmediatelyForDisabledTickers();
    } else if (widget.neighborPreloadEnabled && !_isMoving) {
      _scheduleStaggeredNeighborMount();
    }
  }

  void _settleImmediatelyForDisabledTickers() {
    if (!_isMoving && !_dragPending) return;
    final target = (_animatingToPage ?? _headingToPage ?? _dominantPage())
        .clamp(0, _lastPage);
    _dragging = false;
    _dragPending = false;
    _dragPendingDx = 0.0;
    _stopMotion(completeAnim: true);
    _finishAtPage(target);
  }

  int _dominantPage() {
    if (_track.isEmpty) return 0;
    final idx = _trackPos.value.round().clamp(0, _track.length - 1);
    return _track[idx].page;
  }

  void _setMoving(bool moving) {
    if (_movingNotifier.value == moving) return;
    _movingNotifier.value = moving;
    widget.onMotionChanged?.call(moving);
  }

  void _reportShownPage(int page) {
    if (page == _lastReportedShownPage) return;
    _lastReportedShownPage = page;
    widget.onShownPageChanged?.call(page);
  }

  void _ensureTickerRunning() {
    _ticker ??= createTicker(_onTick);
    _lastTickElapsed = null;
    if (!_ticker!.isActive) {
      _ticker!.start();
    }
  }

  void _stopMotion({required bool completeAnim}) {
    _spring = null;
    _curvedActive = false;
    _lastTickElapsed = null;
    _ticker?.stop();
    if (completeAnim) {
      final completer = _animCompleter;
      _animCompleter = null;
      if (completer != null && !completer.isCompleted) {
        completer.complete();
      }
    }
  }

  void _onTick(Duration elapsed) {
    if (!mounted) {
      _stopMotion(completeAnim: true);
      return;
    }
    if (_curvedActive) {
      final start = _lastTickElapsed ??= elapsed;
      final dt = elapsed - start;
      final totalUs = _curvedDuration.inMicroseconds;
      final t = totalUs <= 0
          ? 1.0
          : (dt.inMicroseconds / totalUs).clamp(0.0, 1.0);
      final curved = _curvedCurve.transform(t);
      _trackPos.value = _curvedFrom + (_curvedTo - _curvedFrom) * curved;
      if (t >= 1.0) {
        final target = (_animatingToPage ?? _dominantPage()).clamp(
          0,
          _lastPage,
        );
        _stopMotion(completeAnim: true);
        _finishAtPage(target);
      }
      return;
    }

    final spring = _spring;
    if (spring != null) {
      final start = _lastTickElapsed ??= elapsed;
      final seconds = (elapsed - start).inMicroseconds / 1e6;
      final pos = spring.x(seconds);
      _trackPos.value = pos.clamp(0.0, (_track.length - 1).toDouble());
      if (_animatingToPage == null) {
        _reportShownPage(_dominantPage());
      }
      if (spring.isDone(seconds)) {
        final target = (_headingToPage ?? _dominantPage()).clamp(0, _lastPage);
        _stopMotion(completeAnim: true);
        _finishAtPage(target);
      }
    }
  }

  static int _flybyCountForDelta(int absDelta) {
    if (absDelta <= 1) return 0;
    if (absDelta == 2) return 1;
    if (absDelta == 3) return 2;
    if (absDelta <= 6) return 3;
    return 4;
  }

  static Duration _flybyDurationForCount(int proxyCount) =>
      switch (proxyCount) {
        0 => _kSingleFlipDuration,
        1 => const Duration(milliseconds: 230),
        2 => const Duration(milliseconds: 270),
        3 => const Duration(milliseconds: 310),
        _ => const Duration(milliseconds: 340),
      };

  Future<void> _animateToPage(int rawTarget) {
    if (!mounted || widget.itemCount <= 0) return Future<void>.value();
    final target = rawTarget.clamp(0, _lastPage);

    if (!_dragging && !_isAnimating && _settledPage == target) {
      return Future<void>.value();
    }
    if (_animatingToPage == target && _animCompleter != null) {
      return _animCompleter!.future;
    }

    if (!_tickersEnabled) {
      _jumpToPage(target);
      return Future<void>.value();
    }

    _cancelNeighborMount();
    _dragging = false;
    _dragPending = false;
    _dragPendingDx = 0.0;
    _gestureOriginPage = null;

    final prevIdx = _trackPos.value.round().clamp(0, _track.length - 1);
    final prevSlot = _track[prevIdx];
    final prevPage = prevSlot.page;
    final frac = _trackPos.value - prevIdx;
    final absDelta = (target - prevPage).abs();

    // 高频连点单步箭头：全真实槽位、硬封顶 ≤ 3，屏外尾槽原地替换防队列积压。
    final isRapidSingleStep =
        _isAnimating &&
        _track.every((s) => !s.isProxy) &&
        absDelta >= 1 &&
        absDelta <= 2;

    _stopMotion(completeAnim: true);
    final completer = _animCompleter = Completer<void>();
    _animatingToPage = target;
    _headingToPage = target;
    _reportShownPage(target);
    _setMoving(true);

    if (isRapidSingleStep) {
      final nextTrack = List<_TrackSlot>.of(_track);
      var pos = _trackPos.value;
      if (target > prevPage) {
        while (pos >= 1.0 && nextTrack.length > 1) {
          nextTrack.removeAt(0);
          pos -= 1.0;
        }
        var targetIdx = nextTrack.indexWhere((s) => s.page == target);
        if (targetIdx == -1) {
          if (nextTrack.length >= 3 && (nextTrack.length - 1) - pos >= 1.0) {
            nextTrack[nextTrack.length - 1] = (page: target, isProxy: false);
          } else {
            nextTrack.add((page: target, isProxy: false));
          }
          targetIdx = nextTrack.length - 1;
        }
        setState(() {
          _track = nextTrack;
          _trackPos.value = pos.clamp(0.0, (nextTrack.length - 1).toDouble());
        });
        _startCurvedAnimation(
          from: _trackPos.value,
          to: targetIdx.toDouble(),
          duration: _kSingleFlipDuration,
          curve: _kSingleFlipCurve,
        );
      } else {
        while (pos <= nextTrack.length - 2 && nextTrack.length > 1) {
          nextTrack.removeLast();
        }
        var targetIdx = nextTrack.indexWhere((s) => s.page == target);
        if (targetIdx == -1) {
          if (nextTrack.length >= 3 && pos >= 1.0) {
            nextTrack[0] = (page: target, isProxy: false);
          } else {
            nextTrack.insert(0, (page: target, isProxy: false));
            pos += 1.0;
          }
          targetIdx = 0;
        }
        setState(() {
          _track = nextTrack;
          _trackPos.value = pos.clamp(0.0, (nextTrack.length - 1).toDouble());
        });
        _startCurvedAnimation(
          from: _trackPos.value,
          to: targetIdx.toDouble(),
          duration: _kSingleFlipDuration,
          curve: _kSingleFlipCurve,
        );
      }
      return completer.future;
    }

    // 普通单周或跨多周跳转：若目标已在相邻真实槽位，直接滑过去；否则构建首尾真页 + K 掠过页轨道。
    final existingIdx = _track.indexWhere(
      (s) => s.page == target && !s.isProxy,
    );
    if (absDelta <= 1 && existingIdx != -1) {
      _startCurvedAnimation(
        from: _trackPos.value,
        to: existingIdx.toDouble(),
        duration: _kSingleFlipDuration,
        curve: _kSingleFlipCurve,
      );
      return completer.future;
    }

    final proxyCount = widget.flybyBuilder == null
        ? 0
        : _flybyCountForDelta(absDelta);
    final low = math.min(prevPage, target);
    final high = math.max(prevPage, target);
    final sampled = <int>[];
    if (proxyCount > 0) {
      for (var i = 1; i <= proxyCount; i++) {
        final p = (low + (high - low) * i / (proxyCount + 1)).round();
        if (p > low && p < high && (sampled.isEmpty || sampled.last != p)) {
          sampled.add(p);
        }
      }
    }

    final nextTrack = <_TrackSlot>[
      if (low == prevPage) prevSlot else (page: low, isProxy: false),
      for (final p in sampled) (page: p, isProxy: true),
      if (high != low)
        (high == prevPage ? prevSlot : (page: high, isProxy: false)),
    ];
    final startIdx = target > prevPage ? 0 : nextTrack.length - 1;
    final endIdx = target > prevPage ? nextTrack.length - 1 : 0;
    final startPos = (startIdx + frac).clamp(
      0.0,
      (nextTrack.length - 1).toDouble(),
    );

    setState(() {
      _track = nextTrack;
      _trackPos.value = startPos;
    });
    _startCurvedAnimation(
      from: startPos,
      to: endIdx.toDouble(),
      duration: _flybyDurationForCount(sampled.length),
      curve: sampled.isEmpty ? _kSingleFlipCurve : _kFlybyCurve,
    );
    return completer.future;
  }

  void _startCurvedAnimation({
    required double from,
    required double to,
    required Duration duration,
    required Curve curve,
  }) {
    if ((to - from).abs() < 1e-4) {
      final target = (_animatingToPage ?? _dominantPage()).clamp(0, _lastPage);
      _stopMotion(completeAnim: true);
      _finishAtPage(target);
      return;
    }
    _curvedActive = true;
    _curvedFrom = from;
    _curvedTo = to;
    _curvedDuration = duration;
    _curvedCurve = curve;
    _ensureTickerRunning();
  }

  void _jumpToPage(int rawTarget) {
    if (!mounted || widget.itemCount <= 0) return;
    final target = rawTarget.clamp(0, _lastPage);
    _cancelNeighborMount();
    _dragging = false;
    _dragPending = false;
    _dragPendingDx = 0.0;
    _gestureOriginPage = null;
    _stopMotion(completeAnim: true);
    _finishAtPage(target);
  }

  void _finishAtPage(int target) {
    _animatingToPage = null;
    _headingToPage = null;
    _settledPage = target;

    // 原地保留目标真实页与已挂载的紧邻真实页，释放所有临时掠过页与远端旧页。
    final nextTrack = <_TrackSlot>[];
    for (final slot in _track) {
      if (!slot.isProxy &&
          slot.page >= 0 &&
          slot.page <= _lastPage &&
          (slot.page == target ||
              slot.page == target - 1 ||
              slot.page == target + 1)) {
        if (!nextTrack.any((s) => s.page == slot.page)) {
          nextTrack.add(slot);
        }
      }
    }
    if (!nextTrack.any((s) => s.page == target)) {
      nextTrack.add((page: target, isProxy: false));
    }
    nextTrack.sort((a, b) => a.page.compareTo(b.page));
    final targetIdx = nextTrack.indexWhere((s) => s.page == target);

    final trackChanged =
        nextTrack.length != _track.length ||
        !List<int>.generate(
          nextTrack.length,
          (i) => i,
        ).every((i) => nextTrack[i] == _track[i]);
    if (trackChanged) {
      setState(() {
        _track = nextTrack;
        _trackPos.value = targetIdx.toDouble();
      });
    } else {
      _trackPos.value = targetIdx.toDouble();
    }

    _setMoving(false);
    _reportShownPage(target);
    widget.onSettledPageChanged?.call(target);
    if (widget.neighborPreloadEnabled) {
      _scheduleStaggeredNeighborMount();
    }
  }

  // ---------------------------------------------------------------------------
  // 错峰单帧邻页挂载（每帧最多挂 1 页，杜绝冷启动/落稳单帧双页尖峰）
  // ---------------------------------------------------------------------------

  void _cancelNeighborMount() {
    _neighborMountGen++;
    _neighborMountScheduled = false;
  }

  void _scheduleStaggeredNeighborMount() {
    if (!mounted ||
        !_tickersEnabled ||
        !widget.neighborPreloadEnabled ||
        _isMoving ||
        widget.itemCount <= 1 ||
        _neighborMountScheduled) {
      return;
    }
    final missing = _nextMissingNeighbor();
    if (missing == null) return;
    _neighborMountScheduled = true;
    final gen = _neighborMountGen;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (gen != _neighborMountGen) return;
      _neighborMountScheduled = false;
      if (!mounted ||
          !_tickersEnabled ||
          !widget.neighborPreloadEnabled ||
          _isMoving) {
        return;
      }
      final nextPage = _nextMissingNeighbor();
      if (nextPage == null) return;
      final nextTrack = List<_TrackSlot>.of(_track);
      var pos = _trackPos.value;
      if (nextPage < _settledPage) {
        nextTrack.insert(0, (page: nextPage, isProxy: false));
        pos += 1.0;
      } else {
        nextTrack.add((page: nextPage, isProxy: false));
      }
      setState(() {
        _track = nextTrack;
        _trackPos.value = pos;
      });
      // 若另一侧邻页仍未挂载，推迟至下一帧再补挂，严格遵守每帧 ≤ 1 页。
      if (_nextMissingNeighbor() != null) {
        _scheduleStaggeredNeighborMount();
      }
    });
  }

  int? _nextMissingNeighbor() {
    final next = _settledPage + 1;
    if (next <= _lastPage && !_track.any((s) => s.page == next && !s.isProxy)) {
      return next;
    }
    final prev = _settledPage - 1;
    if (prev >= 0 && !_track.any((s) => s.page == prev && !s.isProxy)) {
      return prev;
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  // 横向拖拽手势与中途接管
  // ---------------------------------------------------------------------------

  void _onDragStart(DragStartDetails details) {
    if (!mounted || widget.itemCount <= 1) return;
    // 动画/惯性在途且内容被 IgnorePointer 时，竞技场仅剩横向拖拽会因按下立刻判赢；
    // 先暂存等待真正移动满 kTouchSlop 再接管，避免“按一下就打断翻页并回弹”。
    if (_isAnimating) {
      _dragPending = true;
      _dragPendingDx = 0.0;
      return;
    }
    _dragPending = false;
    _dragPendingDx = 0.0;
    _engageDrag();
  }

  void _engageDrag() {
    _cancelNeighborMount();

    // 以起手页为锚：连滑途中优先继承上一划正在去往的页（落差 ≤ 1.5 页内）。
    final curLogical = _logicalPage;
    final heading = _headingToPage;
    final dominant = _dominantPage();
    _gestureOriginPage = heading != null && (heading - curLogical).abs() <= 1.5
        ? heading
        : dominant;

    _stopMotion(completeAnim: true);
    _animatingToPage = null;
    _headingToPage = null;
    _dragging = true;
    _setMoving(true);

    // 若手指在跨多周飞掠中途接管，把当前在屏的掠过页原地升级为真实交互页，零位置跳变。
    final pos = _trackPos.value.clamp(0.0, (_track.length - 1).toDouble());
    final lowIdx = pos.floor();
    final highIdx = pos.ceil();
    final hasVisibleProxy = _track[lowIdx].isProxy || _track[highIdx].isProxy;
    if (hasVisibleProxy) {
      final promoted = <_TrackSlot>[
        (page: _track[lowIdx].page, isProxy: false),
        if (highIdx != lowIdx) (page: _track[highIdx].page, isProxy: false),
      ];
      setState(() {
        _track = promoted;
        _trackPos.value = pos - lowIdx;
      });
    }
  }

  void _onDragUpdate(DragUpdateDetails details) {
    if (_viewportWidth <= 0) return;
    final primaryDelta = details.primaryDelta ?? 0.0;
    if (primaryDelta == 0.0) return;

    if (_dragPending) {
      _dragPendingDx += primaryDelta;
      if (_dragPendingDx.abs() < kTouchSlop) return;
      final pendingDx = _dragPendingDx;
      _dragPending = false;
      _dragPendingDx = 0.0;
      _engageDrag();
      _applyDragDelta(pendingDx);
      return;
    }
    if (!_dragging) return;
    _applyDragDelta(primaryDelta);
  }

  void _applyDragDelta(double primaryDelta) {
    final deltaPages = -primaryDelta / _viewportWidth;
    final nextPos = _trackPos.value + deltaPages;

    // 按拖拽方向懒补挂相邻真实页（并裁剪相反方向已出屏的远端页，保持槽位 ≤ 3）。
    if (deltaPages > 0) {
      final rightPage = _track.last.page;
      if (nextPos > _track.length - 1 && rightPage < _lastPage) {
        final nextTrack = List<_TrackSlot>.of(_track);
        var adjustedPos = nextPos;
        while (nextTrack.length >= 3 && adjustedPos >= 1.0) {
          nextTrack.removeAt(0);
          adjustedPos -= 1.0;
        }
        nextTrack.add((page: rightPage + 1, isProxy: false));
        setState(() {
          _track = nextTrack;
          _trackPos.value = adjustedPos.clamp(
            0.0,
            (nextTrack.length - 1).toDouble(),
          );
        });
        _reportShownPage(_dominantPage());
        return;
      }
    } else if (deltaPages < 0) {
      final leftPage = _track.first.page;
      if (nextPos < 0.0 && leftPage > 0) {
        final nextTrack = List<_TrackSlot>.of(_track);
        var adjustedPos = nextPos;
        while (nextTrack.length >= 3 && adjustedPos <= nextTrack.length - 2) {
          nextTrack.removeLast();
        }
        nextTrack.insert(0, (page: leftPage - 1, isProxy: false));
        adjustedPos += 1.0;
        setState(() {
          _track = nextTrack;
          _trackPos.value = adjustedPos.clamp(
            0.0,
            (nextTrack.length - 1).toDouble(),
          );
        });
        _reportShownPage(_dominantPage());
        return;
      }
    }

    _trackPos.value = nextPos.clamp(0.0, (_track.length - 1).toDouble());
    _reportShownPage(_dominantPage());
  }

  void _onDragEnd(DragEndDetails details) {
    if (_dragPending) {
      _dragPending = false;
      _dragPendingDx = 0.0;
      return;
    }
    if (!_dragging) return;
    _dragging = false;
    final vx = details.velocity.pixelsPerSecond.dx;
    _snapAfterDrag(vx);
  }

  void _onDragCancel() {
    if (_dragPending) {
      _dragPending = false;
      _dragPendingDx = 0.0;
      return;
    }
    if (!_dragging) return;
    _dragging = false;
    _snapAfterDrag(0.0);
  }

  void _snapAfterDrag(double velocityPxPerSec) {
    final curLogical = _logicalPage;
    final origin = (_gestureOriginPage ?? curLogical.round()).clamp(
      0,
      _lastPage,
    );
    _gestureOriginPage = null;

    // 若手指在跨多周飞掠或连点箭头形成的非连续轨道（如 [4, 7] 或 [0, 1, 3]）中途接管，
    // 直接按当前可见相邻双槽位就近/按速度吸附，避免插入未挂载中间页导致单帧跳变。
    final clampedPos = _trackPos.value.clamp(
      0.0,
      (_track.length - 1).toDouble(),
    );
    final lowIdx = clampedPos.floor();
    final highIdx = clampedPos.ceil();
    final isNonContiguousPair =
        highIdx != lowIdx &&
        (_track[highIdx].page - _track[lowIdx].page).abs() > 1;
    final int targetPage;
    if (isNonContiguousPair) {
      final int pickIdx;
      if (velocityPxPerSec.abs() >= kMinFlingVelocity) {
        pickIdx = velocityPxPerSec < 0 ? highIdx : lowIdx;
      } else {
        pickIdx = (clampedPos - lowIdx) >= 0.5 ? highIdx : lowIdx;
      }
      targetPage = _track[pickIdx].page.clamp(0, _lastPage);
    } else if (velocityPxPerSec.abs() < kMinFlingVelocity) {
      final travel = curLogical - origin;
      final whole = travel.truncate();
      final remainder = (travel - whole).abs();
      final extra = remainder >= _kFlipFraction ? travel.sign.toInt() : 0;
      targetPage = (origin + whole + extra).clamp(0, _lastPage);
    } else {
      final dir = velocityPxPerSec < 0 ? 1 : -1;
      final oneStep = origin + dir;
      targetPage =
          (dir > 0
                  ? math.max(curLogical.round(), oneStep)
                  : math.min(curLogical.round(), oneStep))
              .clamp(0, _lastPage);
    }

    var targetIdx = _track.indexWhere((s) => s.page == targetPage);
    if (targetIdx == -1) {
      final nextTrack = List<_TrackSlot>.of(_track);
      var pos = _trackPos.value;
      var insertIdx = nextTrack.indexWhere((s) => s.page > targetPage);
      if (insertIdx == -1) insertIdx = nextTrack.length;
      nextTrack.insert(insertIdx, (page: targetPage, isProxy: false));
      if (insertIdx <= pos) pos += 1.0;
      targetIdx = insertIdx;
      setState(() {
        _track = nextTrack;
        _trackPos.value = pos;
      });
    }

    final startPos = _trackPos.value;
    final endPos = targetIdx.toDouble();
    if ((endPos - startPos).abs() < _kPosTolerance.distance ||
        !_tickersEnabled) {
      _finishAtPage(targetPage);
      return;
    }

    final vPages = _viewportWidth > 0
        ? -velocityPxPerSec / _viewportWidth
        : 0.0;
    _headingToPage = targetPage;
    _spring = SpringSimulation(
      _kSnapSpring,
      startPos,
      endPos,
      vPages,
      tolerance: _kPosTolerance,
    );
    _ensureTickerRunning();
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent ||
        _dragging ||
        _isAnimating ||
        widget.itemCount <= 1) {
      return;
    }
    final dx = event.scrollDelta.dx;
    if (dx.abs() < 24.0 || dx.abs() <= event.scrollDelta.dy.abs()) return;
    final next = (_settledPage + (dx > 0 ? 1 : -1)).clamp(0, _lastPage);
    if (next == _settledPage) return;
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      if (!mounted || _dragging || _isAnimating) return;
      final target = (_settledPage + (dx > 0 ? 1 : -1)).clamp(0, _lastPage);
      if (target != _settledPage) {
        _animateToPage(target);
      }
    });
  }

  void _reportViewportHeight(double height) {
    if ((height - _lastReportedViewportHeight).abs() < 0.5) return;
    _lastReportedViewportHeight = height;
    widget.onViewportHeightChanged?.call(height);
  }

  Widget _buildTrackSlot(
    BuildContext context,
    int slotIndex,
    _TrackSlot slot,
    double width,
  ) {
    final Widget content = slot.isProxy
        ? ExcludeSemantics(child: widget.flybyBuilder!(context, slot.page))
        : RepaintBoundary(child: widget.itemBuilder(context, slot.page));

    return Positioned.fill(
      key: ValueKey<int>(slot.isProxy ? -slot.page - 1 : slot.page),
      child: AnimatedBuilder(
        animation: _slotMotionSignal,
        child: content,
        builder: (context, child) {
          final delta = slotIndex - _trackPos.value;
          final onstage = delta.abs() < 1.0 - 1e-4;
          final isCurrent = !_isMoving && delta.abs() < 1e-3;
          final showEdgeShadow =
              _isMoving &&
              onstage &&
              slotIndex > 0 &&
              delta > -0.98 &&
              delta < 0.98;
          return Transform.translate(
            offset: Offset(delta * width, 0.0),
            child: Offstage(
              offstage: !onstage,
              child: IgnorePointer(
                ignoring: !isCurrent,
                child: TickerMode(
                  enabled: isCurrent,
                  child: CustomPaint(
                    foregroundPainter: showEdgeShadow
                        ? _PagerEdgeShadowPainter(
                            isDark:
                                Theme.of(context).brightness == Brightness.dark,
                          )
                        : null,
                    child: child,
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ClipRect(
      child: Listener(
        onPointerSignal: _onPointerSignal,
        child: LayoutBuilder(
          builder: (context, constraints) {
            _viewportWidth = constraints.maxWidth;
            _reportViewportHeight(constraints.maxHeight);
            return RawGestureDetector(
              behavior: HitTestBehavior.opaque,
              gestures: <Type, GestureRecognizerFactory>{
                HorizontalDragGestureRecognizer:
                    GestureRecognizerFactoryWithHandlers<
                      HorizontalDragGestureRecognizer
                    >(
                      () => HorizontalDragGestureRecognizer(
                        debugOwner: this,
                        supportedDevices: _kPagerDragDevices,
                      ),
                      (HorizontalDragGestureRecognizer instance) {
                        instance.dragStartBehavior = DragStartBehavior.down;
                        instance.onStart = _onDragStart;
                        instance.onUpdate = _onDragUpdate;
                        instance.onEnd = _onDragEnd;
                        instance.onCancel = _onDragCancel;
                      },
                    ),
              },
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  for (var i = 0; i < _track.length; i++)
                    _buildTrackSlot(
                      context,
                      i,
                      _track[i],
                      constraints.maxWidth,
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

/// 翻页运动期附加于页面左缘的极轻分隔边影（无 `MaskFilter.blur`、无 `saveLayer`）。
class _PagerEdgeShadowPainter extends CustomPainter {
  const _PagerEdgeShadowPainter({required this.isDark});

  final bool isDark;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.height <= 0) return;
    final rect = Rect.fromLTWH(0, 0, 10, size.height);
    final paint = Paint()
      ..shader = LinearGradient(
        colors: <Color>[
          isDark ? const Color(0x2E000000) : const Color(0x0B000000),
          const Color(0x00000000),
        ],
      ).createShader(rect);
    canvas.drawRect(rect, paint);
  }

  @override
  bool shouldRepaint(covariant _PagerEdgeShadowPainter oldDelegate) =>
      oldDelegate.isDark != isDark;
}

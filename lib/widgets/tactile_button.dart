/// 带轻柔阴影与物理手感的灵动触控按钮：支持按压回弹、跟手微拖拽以及"按住下拉直接滑入菜单"。
///
/// 设计要点：
///  - 底层 [Listener] 追踪按压/拖拽形变，不与内嵌 [IconButton] / [BackButton] 抢夺手势竞技场；
///  - 单 [Ticker] 懒创建物理引擎（静止态 0 Ticker、0 AnimationController、0 路由/滚动订阅）；
///  - 仅通过 `interaction_scope.dart` 的 [MenuAnchorHandle] / [PageInteractionScope] 与菜单协作，
///    零模块级全局单例、零 `ModalRoute.of(context)` 订阅泄漏；
///  - 组内相邻 `elevated` 纯白按钮经 [TactileSurfaceScope]（内置于 [TactileAppBar] 等容器）
///    统一四层合绘（底板文字 → 全部阴影 → 全部纯白填充 → 全部前景），消除相邻模糊阴影压盖与分层感。
library;

import 'dart:async' show Timer;
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/gestures.dart'
    show
        GestureDisposition,
        GestureRecognizerState,
        PointerDeviceKind,
        PrimaryPointerGestureRecognizer,
        kPrimaryButton,
        kTouchSlop;
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart'
    show SpringDescription, SpringSimulation, Tolerance;
import 'package:flutter/rendering.dart' show PipelineOwner, RenderProxyBox;
import 'package:flutter/scheduler.dart' show SchedulerBinding, Ticker;

import '../src/route_settled.dart'
    show
        RouteActivitySubscription,
        isRouteInteractive,
        isWidgetInBuildPhase,
        peekModalRoute;
import 'interaction_scope.dart'
    show
        MenuAnchorHandle,
        MenuDragHandoff,
        PageInteractionController,
        PageInteractionScope;
import 'motion_primitives.dart' show MutableDoubleAnimation, rubberBandDelta;

/// 当菜单触发按钮被点击或按住下拉展开时的回调。
///
/// [dragPointer] 不为 null 时，表示用户按住未松手并已长按或下拉，菜单可直接接管这根手指。
typedef TactileMenuTrigger = void Function(
  BuildContext anchorContext,
  int? dragPointer,
);

/// 触控按钮的表面风格：
///  - [elevated]：直接落在画布背景（如顶栏）上的纯白按钮，带一圈轻柔阴影与白色弹出菜单无缝衔接；
///  - [tinted]：落在纯白卡片内部（如卡片操作、设置页步进器）的柔和浅灰底按钮，避免白底融成一片；
///  - [transparent]：外层仅保留触控缩放手感，不绘制额外底色与阴影（如彩色 FAB、[TactileActionButton]）。
enum TactileSurfaceStyle { elevated, tinted, transparent }

const double _kElevatedShadowBlurRadius = 8.0;
// 与 BoxShadow.convertRadiusToSigma(8.0) 一致：8.0 * 0.57735 + 0.5。
const double _kElevatedShadowBlurSigma =
    _kElevatedShadowBlurRadius * 0.57735 + 0.5;
const MaskFilter _kElevatedShadowMaskFilter = MaskFilter.blur(
  BlurStyle.normal,
  _kElevatedShadowBlurSigma,
);
const Offset _kElevatedShadowOffset = Offset(0, 2);

const TextHeightBehavior _kButtonTextHeightBehavior = TextHeightBehavior(
  applyHeightToFirstAscent: false,
  applyHeightToLastDescent: false,
);

const List<BoxShadow> _kElevatedEnabledShadows = <BoxShadow>[
  BoxShadow(
    color: Color.fromRGBO(0, 0, 0, 0.045),
    blurRadius: _kElevatedShadowBlurRadius,
    offset: _kElevatedShadowOffset,
  ),
];

const List<BoxShadow> _kElevatedDisabledShadows = <BoxShadow>[
  BoxShadow(
    color: Color.fromRGBO(0, 0, 0, 0.02),
    blurRadius: _kElevatedShadowBlurRadius,
    offset: _kElevatedShadowOffset,
  ),
];

const List<BoxShadow> _kDarkElevatedEnabledShadows = <BoxShadow>[
  BoxShadow(
    color: Color.fromRGBO(0, 0, 0, 0.24),
    blurRadius: _kElevatedShadowBlurRadius,
    offset: _kElevatedShadowOffset,
  ),
];

const List<BoxShadow> _kDarkElevatedDisabledShadows = <BoxShadow>[
  BoxShadow(
    color: Color.fromRGBO(0, 0, 0, 0.10),
    blurRadius: _kElevatedShadowBlurRadius,
    offset: _kElevatedShadowOffset,
  ),
];

class TactileSurfaceButton extends StatefulWidget {
  const TactileSurfaceButton({
    super.key,
    required this.child,
    this.onTap,
    this.onMenuOpen,
    this.menuAnchorHandle,
    this.borderRadius = const BorderRadius.all(Radius.circular(18)),
    this.padding = EdgeInsets.zero,
    this.minSize = const Size(36, 36),
    this.enabled = true,
    this.filled = true,
    this.surfaceStyle,
    this.tooltip,
    this.selected,
    this.semanticButton,
  });

  final Widget child;
  final VoidCallback? onTap;
  final TactileMenuTrigger? onMenuOpen;

  /// 可选外部提供的菜单锚点句柄；未提供且 [onMenuOpen] 非空时由按钮内部懒创建并托管生命周期。
  final MenuAnchorHandle? menuAnchorHandle;

  final BorderRadius borderRadius;
  final EdgeInsetsGeometry padding;
  final Size? minSize;
  final bool enabled;
  final bool filled;
  final TactileSurfaceStyle? surfaceStyle;
  final String? tooltip;

  /// 可选无障碍选中态（如 [TactileOptionPill]），直接合并进按钮自身单一 [Semantics] 节点。
  final bool? selected;

  /// 是否强制输出单一按钮 [Semantics] 节点；为 null 时仅在自接管 [onTap] 或 [onMenuOpen] 时输出。
  final bool? semanticButton;

  TactileSurfaceStyle get effectiveSurfaceStyle =>
      surfaceStyle ??
      (filled ? TactileSurfaceStyle.elevated : TactileSurfaceStyle.transparent);

  /// 给内嵌 [IconButton] 或 [BackButton] 使用的干净样式：关闭旧式水波纹与灰底叠加层，
  /// 并对齐 36×36 触控盒尺寸，同时保留无障碍与单测句柄兼容性。
  static ButtonStyle cleanIconButtonStyle(
    ColorScheme scheme, {
    Color? foregroundColor,
    double size = 36,
    double iconSize = 20,
  }) {
    final fg = foregroundColor ?? scheme.onSurface;
    return IconButton.styleFrom(
      splashFactory: NoSplash.splashFactory,
      backgroundColor: Colors.transparent,
      disabledBackgroundColor: Colors.transparent,
      shadowColor: Colors.transparent,
      highlightColor: Colors.transparent,
      hoverColor: Colors.transparent,
      focusColor: Colors.transparent,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      minimumSize: Size(size, size),
      fixedSize: Size(size, size),
      padding: EdgeInsets.zero,
      iconSize: iconSize,
      foregroundColor: fg,
      disabledForegroundColor: fg.withValues(alpha: 0.34),
    ).copyWith(
      overlayColor: const WidgetStatePropertyAll<Color>(Colors.transparent),
    );
  }

  /// 从菜单触发器（或其子树）的 [BuildContext] 获取对应的 [MenuAnchorHandle]。
  static MenuAnchorHandle? anchorHandleOf(BuildContext context) {
    if (context is StatefulElement &&
        context.state is _TactileSurfaceButtonState) {
      return (context.state as _TactileSurfaceButtonState)._anchorHandle;
    }
    return context
        .findAncestorStateOfType<_TactileSurfaceButtonState>()
        ?._anchorHandle;
  }

  /// 读取触发按钮当前的菜单形变不透明度（1.0 = 常态完全显示，0.0 = 完全隐退融入菜单）。
  @visibleForTesting
  static double debugMorphOpacityOf(BuildContext context) {
    if (context is StatefulElement &&
        context.state is _TactileSurfaceButtonState) {
      return (context.state as _TactileSurfaceButtonState)._currentMorphOpacity;
    }
    final state = context.findAncestorStateOfType<_TactileSurfaceButtonState>();
    if (state != null) return state._currentMorphOpacity;
    final fade = context.findAncestorWidgetOfExactType<FadeTransition>();
    return fade?.opacity.value ?? 1.0;
  }

  @override
  State<TactileSurfaceButton> createState() => _TactileSurfaceButtonState();
}

/// 单 [Ticker] 懒驱动的触控物理状态：静止态不分配 [Ticker]，
/// 交互开始后在同一帧回调内步进按压缩放与橡皮筋微拖回弹两个弹簧通道，收敛后立即停帧。
class _TactileMotionEngine extends ChangeNotifier {
  _TactileMotionEngine(this._vsync, {required this.onActiveChanged});

  static const SpringDescription _pressSpring = SpringDescription(
    mass: 1.0,
    stiffness: 1100.0,
    damping: 40.0,
  );
  static const SpringDescription _releaseSpring = SpringDescription(
    mass: 1.0,
    stiffness: 760.0,
    damping: 46.0,
  );
  static const SpringDescription _rubberSpring = SpringDescription(
    mass: 1.0,
    stiffness: 740.0,
    damping: 45.0,
  );
  static const Tolerance _springTolerance = Tolerance(
    distance: 3e-3,
    velocity: 2e-2,
  );

  final TickerProvider _vsync;
  final VoidCallback onActiveChanged;

  Ticker? _ticker;
  bool _hasTicked = false;
  Duration _lastElapsed = Duration.zero;
  bool _disposed = false;

  double _press = 0.0;
  double _pressTarget = 0.0;
  SpringSimulation? _pressSim;
  double _pressSimTime = 0.0;

  Offset _dragOffset = Offset.zero;
  Offset _dragFrom = Offset.zero;
  SpringSimulation? _dragSim;
  double _dragSimTime = 0.0;

  double get press => _press;
  Offset get dragOffset => _dragOffset;
  bool get isAnimating => _pressSim != null || _dragSim != null;
  bool get hasDisplacement => _press != 0.0 || _dragOffset != Offset.zero;
  bool get isActive => isAnimating || hasDisplacement;

  void drivePress(double target) {
    if (_disposed) return;
    if ((_press - target).abs() < 1e-4 && _pressSim == null) {
      return;
    }
    final spring = target > _press ? _pressSpring : _releaseSpring;
    _pressTarget = target;
    _pressSim = SpringSimulation(
      spring,
      _press,
      target,
      0.0,
      tolerance: _springTolerance,
    );
    _pressSimTime = 0.0;
    _ensureTickerRunning();
    onActiveChanged();
  }

  void setDragDirect(Offset offset) {
    if (_disposed) return;
    final hadDragSim = _dragSim != null;
    _dragSim = null;
    _dragSimTime = 0.0;
    if (_dragOffset != offset) {
      _dragOffset = offset;
      notifyListeners();
    }
    if (hadDragSim && _pressSim == null) {
      _stopTicker();
    }
    onActiveChanged();
  }

  void springDragHome() {
    if (_disposed) return;
    if (_dragOffset.distance < 0.1) {
      setDragDirect(Offset.zero);
      return;
    }
    _dragFrom = _dragOffset;
    _dragSim = SpringSimulation(
      _rubberSpring,
      0.0,
      1.0,
      0.0,
      tolerance: _springTolerance,
    );
    _dragSimTime = 0.0;
    _ensureTickerRunning();
    onActiveChanged();
  }

  void stopDragAnimation() {
    if (_dragSim == null) return;
    _dragSim = null;
    _dragSimTime = 0.0;
    if (_pressSim == null) {
      _stopTicker();
    }
  }

  void settleImmediately() {
    if (_disposed) return;
    _stopTicker();
    _pressSim = null;
    _dragSim = null;
    final changed = _press != 0.0 || _dragOffset != Offset.zero;
    _press = 0.0;
    _pressTarget = 0.0;
    _dragOffset = Offset.zero;
    if (changed) {
      notifyListeners();
    }
    onActiveChanged();
  }

  void notifyMorphScaleChanged() {
    if (_disposed) return;
    notifyListeners();
  }

  void _ensureTickerRunning() {
    final ticker = _ticker ??= _vsync.createTicker(_onTick);
    if (!ticker.isActive) {
      _hasTicked = false;
      _lastElapsed = Duration.zero;
      ticker.start();
    }
  }

  void _stopTicker() {
    final ticker = _ticker;
    if (ticker != null && ticker.isActive) {
      ticker.stop();
    }
    _hasTicked = false;
    _lastElapsed = Duration.zero;
  }

  void _onTick(Duration elapsed) {
    if (_disposed) return;
    double dt;
    if (!_hasTicked) {
      _hasTicked = true;
      _lastElapsed = elapsed;
      dt = 0.0;
    } else {
      dt = (elapsed - _lastElapsed).inMicroseconds / 1e6;
      _lastElapsed = elapsed;
      if (dt < 0.0) dt = 0.0;
    }

    var changed = false;

    final pressSim = _pressSim;
    if (pressSim != null) {
      _pressSimTime += dt;
      final double nextPress;
      if (pressSim.isDone(_pressSimTime)) {
        nextPress = _pressTarget;
        _pressSim = null;
      } else {
        nextPress = pressSim.x(_pressSimTime);
      }
      if (nextPress != _press) {
        _press = nextPress;
        changed = true;
      }
    }

    final dragSim = _dragSim;
    if (dragSim != null) {
      _dragSimTime += dt;
      final Offset nextOffset;
      if (dragSim.isDone(_dragSimTime)) {
        nextOffset = Offset.zero;
        _dragSim = null;
      } else {
        nextOffset =
            Offset.lerp(_dragFrom, Offset.zero, dragSim.x(_dragSimTime)) ??
            Offset.zero;
      }
      if (nextOffset != _dragOffset) {
        _dragOffset = nextOffset;
        changed = true;
      }
    }

    if (_pressSim == null && _dragSim == null) {
      _stopTicker();
      onActiveChanged();
    }

    if (changed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _ticker?.dispose();
    _ticker = null;
    super.dispose();
  }
}

class _TactileSurfaceButtonState extends State<TactileSurfaceButton>
    with SingleTickerProviderStateMixin {
  static const double _kMorphFadeEnd = 0.32;
  static const double _kMorphPressEnd = 0.14;

  late final _TactileMotionEngine _motion = _TactileMotionEngine(
    this,
    onActiveChanged: _syncTickerModeSubscription,
  );

  // 菜单触发器专属状态（非菜单普通按钮全为 null，0 分配、0 监听）。
  MenuAnchorHandle? _anchorHandle;
  bool _ownsAnchorHandle = false;
  MutableDoubleAnimation? _morphOpacityAnim;
  double _morphProgress = 0.0;
  bool _morphSyncScheduled = false;
  PageInteractionController? _pageInteraction;
  RouteActivitySubscription? _fallbackRouteActivity;

  // 交互期按需态。
  int? _pointer;
  Offset _downPos = Offset.zero;
  Offset _lastPos = Offset.zero;
  bool _hovering = false;
  bool _dragOpenedMenu = false;
  bool _inScrollable = false;
  double _touchSlop = kTouchSlop;
  Timer? _holdTimer;
  _TactileArenaRecognizer? _arenaRecognizer;

  ValueListenable<TickerModeData>? _tickerModeNotifier;
  bool _listeningTickerMode = false;
  bool _elementActive = true;
  bool _disposed = false;

  bool get _interactive => widget.enabled;
  bool get _hasMenuTrigger => widget.onMenuOpen != null;
  double get _currentMorphOpacity => _morphOpacityAnim?.value ?? 1.0;

  bool get _canTriggerMenu {
    if (!_interactive) return false;
    final scope = _pageInteraction;
    if (scope != null) return scope.isActive;
    final route = _fallbackRouteActivity?.route ?? peekModalRoute(context);
    return isRouteInteractive(route);
  }

  RenderBox? _resolveSelfRenderBox() {
    if (_disposed || !mounted || !_elementActive) return null;
    final ro = context.findRenderObject();
    return ro is RenderBox && ro.attached && ro.hasSize ? ro : null;
  }

  double _resolveExtent() {
    final ro = _resolveSelfRenderBox();
    if (ro != null) return ro.size.longestSide;
    return widget.minSize?.longestSide ?? 36.0;
  }

  @override
  void initState() {
    super.initState();
    if (_hasMenuTrigger) {
      _attachMenuTriggerResources();
    }
  }

  void _attachMenuTriggerResources() {
    _morphOpacityAnim ??= MutableDoubleAnimation(1.0);
    final external = widget.menuAnchorHandle;
    if (external != null) {
      _anchorHandle = external;
      _ownsAnchorHandle = false;
    } else {
      _anchorHandle = MenuAnchorHandle(
        resolveAnchorBox: _resolveSelfRenderBox,
        anchorRadius: widget.borderRadius.topLeft.x,
      );
      _ownsAnchorHandle = true;
    }
    _anchorHandle!.morphProgress.addListener(_onAnchorMorphChanged);
    _applyAnchorMorph();
  }

  void _detachMenuTriggerResources() {
    final handle = _anchorHandle;
    if (handle != null) {
      handle.morphProgress.removeListener(_onAnchorMorphChanged);
      if (_ownsAnchorHandle) {
        handle.dispose();
      }
      _anchorHandle = null;
      _ownsAnchorHandle = false;
    }
    _morphProgress = 0.0;
    _morphOpacityAnim?.value = 1.0;
    _morphOpacityAnim = null;
    _pageInteraction?.activeListenable.removeListener(_onPageActivityChanged);
    _pageInteraction = null;
    _fallbackRouteActivity?.detach();
    _fallbackRouteActivity = null;
  }

  MenuAnchorHandle _ensureAnchorHandle() {
    if (_anchorHandle == null) {
      _attachMenuTriggerResources();
    }
    return _anchorHandle!;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();

    final nextTickerNotifier = TickerMode.getValuesNotifier(context);
    if (!identical(nextTickerNotifier, _tickerModeNotifier)) {
      if (_listeningTickerMode) {
        _tickerModeNotifier?.removeListener(_onTickerModeChanged);
        nextTickerNotifier.addListener(_onTickerModeChanged);
      }
      _tickerModeNotifier = nextTickerNotifier;
    }
    if (_listeningTickerMode && _tickerModeNotifier?.value.enabled == false) {
      _onTickerModeChanged();
    }

    if (_hasMenuTrigger) {
      _syncMenuScopeDependencies();
    }
  }

  void _syncMenuScopeDependencies() {
    final nextScope = PageInteractionScope.maybeOf(context, listen: true);
    if (!identical(nextScope, _pageInteraction)) {
      _pageInteraction?.activeListenable.removeListener(_onPageActivityChanged);
      _pageInteraction = nextScope;
      _pageInteraction?.activeListenable.addListener(_onPageActivityChanged);
    }

    if (_pageInteraction == null) {
      final fallback = _fallbackRouteActivity ??= RouteActivitySubscription(
        _onFallbackRouteActivityChanged,
      );
      fallback.bind(peekModalRoute(context));
      if (!isRouteInteractive(fallback.route)) {
        _cancelPendingInteraction();
      }
    } else {
      _fallbackRouteActivity?.detach();
      _fallbackRouteActivity = null;
      if (!_pageInteraction!.isActive) {
        _cancelPendingInteraction();
      }
    }
  }

  void _syncTickerModeSubscription() {
    if (_disposed) return;
    final needListen =
        _pointer != null ||
        _holdTimer != null ||
        _dragOpenedMenu ||
        _motion.isActive;
    if (needListen == _listeningTickerMode) return;
    final notifier = _tickerModeNotifier;
    if (notifier == null) return;
    if (needListen) {
      notifier.addListener(_onTickerModeChanged);
      _listeningTickerMode = true;
      if (!notifier.value.enabled) {
        _onTickerModeChanged();
      }
    } else {
      notifier.removeListener(_onTickerModeChanged);
      _listeningTickerMode = false;
    }
  }

  void _onFallbackRouteActivityChanged() {
    if (_disposed || !mounted || !_elementActive) return;
    if (!isRouteInteractive(_fallbackRouteActivity?.route)) {
      _cancelPendingInteraction();
    }
  }

  void _onPageActivityChanged() {
    if (_disposed || !mounted || !_elementActive) return;
    if (_pageInteraction?.isActive == false) {
      _cancelPendingInteraction();
    }
  }

  void _onTickerModeChanged() {
    if (_disposed || !mounted) return;
    if (_tickerModeNotifier?.value.enabled == false) {
      if (_pointer != null ||
          _holdTimer != null ||
          _dragOpenedMenu ||
          _motion.isActive) {
        _cancelPointer(settleImmediately: true);
      }
    }
  }

  void _cancelPendingInteraction() {
    if (_pointer != null || _holdTimer != null || _dragOpenedMenu) {
      _cancelPointer(
        settleImmediately: _tickerModeNotifier?.value.enabled == false,
      );
    }
  }

  @override
  void activate() {
    super.activate();
    _elementActive = true;
    if (_hasMenuTrigger) {
      _onAnchorMorphChanged();
    }
  }

  @override
  void deactivate() {
    _elementActive = false;
    super.deactivate();
  }

  void _onAnchorMorphChanged() {
    if (_disposed || !mounted || !_elementActive) return;
    if (isWidgetInBuildPhase()) {
      if (!_morphSyncScheduled) {
        _morphSyncScheduled = true;
        SchedulerBinding.instance.addPostFrameCallback((_) {
          _morphSyncScheduled = false;
          _onAnchorMorphChanged();
        });
      }
      return;
    }
    _applyAnchorMorph();
  }

  void _applyAnchorMorph() {
    final handle = _anchorHandle;
    if (handle == null || handle.isDisposed) return;
    final raw = handle.morphProgress.value.clamp(0.0, 1.0);
    final next = raw >= _kMorphFadeEnd ? _kMorphFadeEnd : raw;
    if (next == _morphProgress) return;
    final prev = _morphProgress;
    _morphProgress = next;

    double opacity = 1.0;
    if (next > 0.0) {
      final u = (next / _kMorphFadeEnd).clamp(0.0, 1.0);
      opacity = 1.0 - u * u * (3.0 - 2.0 * u);
    }
    _morphOpacityAnim?.value = opacity;

    // 仅当按钮存在按压缩放或跨越按压退让区间时通知 Transform 更新。
    if (_motion.press != 0.0 &&
        (prev < _kMorphPressEnd || next < _kMorphPressEnd)) {
      _motion.notifyMorphScaleChanged();
    }
  }

  @override
  void didUpdateWidget(TactileSurfaceButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    final hadMenu = oldWidget.onMenuOpen != null;
    final hasMenu = widget.onMenuOpen != null;
    if (hadMenu != hasMenu) {
      if (hasMenu) {
        _attachMenuTriggerResources();
        _syncMenuScopeDependencies();
      } else {
        _detachMenuTriggerResources();
      }
    } else if (hasMenu &&
        !identical(oldWidget.menuAnchorHandle, widget.menuAnchorHandle)) {
      _anchorHandle?.morphProgress.removeListener(_onAnchorMorphChanged);
      if (_ownsAnchorHandle) {
        _anchorHandle?.dispose();
      }
      _anchorHandle = null;
      _ownsAnchorHandle = false;
      _attachMenuTriggerResources();
    }

    if (!widget.enabled ||
        (widget.onTap == null && widget.onMenuOpen == null)) {
      _arenaRecognizer = null;
    }
    if (!widget.enabled && oldWidget.enabled) {
      _cancelPointer();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _holdTimer?.cancel();
    _holdTimer = null;
    if (_listeningTickerMode) {
      _tickerModeNotifier?.removeListener(_onTickerModeChanged);
      _listeningTickerMode = false;
    }
    _detachMenuTriggerResources();
    _motion.dispose();
    super.dispose();
  }

  void _onArenaRejected(int pointer) {
    if (_pointer == pointer && !_dragOpenedMenu) {
      _cancelPointer();
    }
  }

  void _openMenuWithDrag(int pointer) {
    if (_dragOpenedMenu || !_canTriggerMenu || widget.onMenuOpen == null) {
      return;
    }
    _dragOpenedMenu = true;
    _holdTimer?.cancel();
    _holdTimer = null;
    _arenaRecognizer?.claimPointer(pointer);
    _motion.drivePress(_interactive && _hovering ? 0.22 : 0.0);
    _motion.springDragHome();
    _ensureAnchorHandle().setPendingDrag(
      MenuDragHandoff(pointer: pointer, globalPosition: _lastPos),
    );
    widget.onMenuOpen!(context, pointer);
  }

  void _onPointerDown(PointerDownEvent event) {
    if (!_interactive || _pointer != null) return;
    if (_hasMenuTrigger && !_canTriggerMenu) return;
    if (event.kind == PointerDeviceKind.mouse &&
        (event.buttons & kPrimaryButton == 0)) {
      return;
    }
    // 懒查询滚动容器与触控容差，避免静止态对每个按钮挂 MediaQuery / Scrollable 开销。
    if (widget.onTap == null && !_hasMenuTrigger) {
      _inScrollable = Scrollable.maybeOf(context) != null;
    } else {
      _inScrollable = false;
    }
    _touchSlop =
        context
            .getInheritedWidgetOfExactType<MediaQuery>()
            ?.data
            .gestureSettings
            .touchSlop ??
        kTouchSlop;

    _pointer = event.pointer;
    _downPos = event.position;
    _lastPos = event.position;
    _dragOpenedMenu = false;
    _motion.stopDragAnimation();
    _motion.drivePress(1.0);
    _syncTickerModeSubscription();

    _holdTimer?.cancel();
    if (_hasMenuTrigger && event.kind != PointerDeviceKind.mouse) {
      final pointer = event.pointer;
      _holdTimer = Timer(const Duration(milliseconds: 190), () {
        if (mounted && _pointer == pointer && _canTriggerMenu) {
          _openMenuWithDrag(pointer);
        }
      });
    }
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (_pointer != event.pointer) return;
    _lastPos = event.position;
    final delta = event.position - _downPos;
    // 处于可滚动/可移动容器内的内嵌按钮（如设置页加减号、卡片操作按钮），
    // 开始滑动且超过触控容差即取消按压效果，与竞技场接管型按钮（如提醒时间胶囊）保持一致；
    // 固定位置按钮（顶栏、弹窗等）则保留原有的拖拽跟随效果直至松手。
    if (_inScrollable &&
        widget.onTap == null &&
        !_hasMenuTrigger &&
        delta.distance > _touchSlop) {
      _cancelPointer();
      return;
    }
    _motion.setDragDirect(
      Offset(rubberBandDelta(delta.dx, 6.0), rubberBandDelta(delta.dy, 7.0)),
    );
    if (_hasMenuTrigger &&
        !_dragOpenedMenu &&
        _canTriggerMenu &&
        delta.dy > 14.0 &&
        delta.dy > delta.dx.abs() * 0.9) {
      _openMenuWithDrag(event.pointer);
    }
  }

  void _onPointerUp(PointerUpEvent event) {
    if (_pointer != event.pointer) return;
    final wasOpened = _dragOpenedMenu;
    _pointer = null;
    _holdTimer?.cancel();
    _holdTimer = null;
    _motion.drivePress(_interactive && _hovering ? 0.22 : 0.0);
    _motion.springDragHome();
    _syncTickerModeSubscription();

    if (wasOpened) return;
    final renderBox = _resolveSelfRenderBox();
    if (renderBox != null) {
      final local = renderBox.globalToLocal(event.position);
      final hitBounds = renderBox.paintBounds.inflate(6.0);
      final withinSlop = (event.position - _downPos).distance <= _touchSlop;
      if (hitBounds.contains(local) || withinSlop) {
        _arenaRecognizer?.claimPointer(event.pointer);
        if (_hasMenuTrigger) {
          if (_canTriggerMenu) {
            widget.onMenuOpen!(context, null);
          }
        } else {
          widget.onTap?.call();
        }
      }
    }
  }

  void _onPointerCancel(PointerCancelEvent event) {
    if (_pointer != event.pointer) return;
    _cancelPointer();
  }

  void _cancelPointer({bool settleImmediately = false}) {
    _pointer = null;
    _dragOpenedMenu = false;
    _holdTimer?.cancel();
    _holdTimer = null;
    if (settleImmediately) {
      _motion.settleImmediately();
    } else {
      _motion.drivePress(_interactive && _hovering ? 0.22 : 0.0);
      _motion.springDragHome();
    }
    _syncTickerModeSubscription();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final radius = widget.borderRadius;

    final style = widget.effectiveSurfaceStyle;
    Widget content = DefaultTextHeightBehavior(
      textHeightBehavior: _kButtonTextHeightBehavior,
      child: DefaultTextStyle.merge(
        style: const TextStyle(
          leadingDistribution: TextLeadingDistribution.even,
        ),
        child: widget.padding == EdgeInsets.zero
            ? widget.child
            : Padding(padding: widget.padding, child: widget.child),
      ),
    );
    if (style != TactileSurfaceStyle.transparent) {
      content = Center(widthFactor: 1.0, heightFactor: 1.0, child: content);
    }
    if (widget.minSize != null) {
      content = ConstrainedBox(
        constraints: BoxConstraints(
          minWidth: widget.minSize!.width,
          minHeight: widget.minSize!.height,
        ),
        child: content,
      );
    }

    final hasMenuTrigger = _hasMenuTrigger;
    final coordinator = style == TactileSurfaceStyle.elevated
        ? _TactileSurfaceScopeInherited.maybeOf(context)
        : null;
    final morphOpacityAnim = hasMenuTrigger
        ? (_morphOpacityAnim ??= MutableDoubleAnimation(1.0))
        : null;

    final isDark = scheme.brightness == Brightness.dark;
    if (coordinator != null) {
      // 处于 TactileSurfaceScope 内时，将阴影、纯白/深灰填充与前景统一交给外层四层合绘：
      // 1) 避免相邻按钮的模糊阴影压在彼此底面上造成视觉分层；
      // 2) 直接把 morphOpacityAnim 交给 Slot 监听，菜单隐退期间 0 rebuild 且不包裹
      //    FadeTransition（避免 RenderAnimatedOpacity 动态 isRepaintBoundary 引起前景偏移）。
      content = _TactileSurfaceSlotWidget(
        coordinator: coordinator,
        borderRadius: radius,
        textDirection: Directionality.maybeOf(context) ?? TextDirection.ltr,
        surfaceColor: scheme.surfaceContainerLowest,
        isDark: isDark,
        interactive: _interactive,
        morphOpacityListenable: morphOpacityAnim,
        child: content,
      );
    } else if (style != TactileSurfaceStyle.transparent) {
      final BoxDecoration decoration;
      switch (style) {
        case TactileSurfaceStyle.elevated:
          decoration = BoxDecoration(
            color: scheme.surfaceContainerLowest,
            borderRadius: radius,
            boxShadow: isDark
                ? (_interactive
                      ? _kDarkElevatedEnabledShadows
                      : _kDarkElevatedDisabledShadows)
                : (_interactive
                      ? _kElevatedEnabledShadows
                      : _kElevatedDisabledShadows),
          );
        case TactileSurfaceStyle.tinted:
          decoration = BoxDecoration(
            color: scheme.surfaceContainerHigh.withValues(
              alpha: _interactive ? 0.56 : 0.28,
            ),
            borderRadius: radius,
          );
        case TactileSurfaceStyle.transparent:
          decoration = const BoxDecoration();
      }
      content = DecoratedBox(decoration: decoration, child: content);
    }

    // 静态表面与子内容作为 child 透传，动画帧仅更新单一 Transform 矩阵，零内容 rebuild。
    Widget surface = AnimatedBuilder(
      animation: _motion,
      builder: (_, child) {
        final drag = _motion.dragOffset;
        final p = _motion.press;
        final effectiveP = (hasMenuTrigger && _morphProgress > 0.0)
            ? p * (1.0 - (_morphProgress / _kMorphPressEnd).clamp(0.0, 1.0))
            : p;
        var scale = 1.0;
        if (effectiveP != 0.0) {
          final extent = _resolveExtent();
          final pressAmplitude = (0.07 + 8.4 / math.max(24.0, extent)).clamp(
            0.095,
            0.26,
          );
          scale = 1.0 + pressAmplitude * effectiveP;
        }
        final matrix = Matrix4.identity();
        if (drag != Offset.zero) {
          matrix.translateByDouble(drag.dx, drag.dy, 0.0, 1.0);
        }
        if (scale != 1.0) {
          matrix.scaleByDouble(scale, scale, 1.0, 1.0);
        }
        return Transform(
          alignment: Alignment.center,
          transform: matrix,
          child: child,
        );
      },
      child: content,
    );

    if (hasMenuTrigger && coordinator == null) {
      surface = FadeTransition(opacity: morphOpacityAnim!, child: surface);
    }

    final hasSelfHandler = widget.onTap != null || hasMenuTrigger;

    surface = MouseRegion(
      cursor: _interactive
          ? SystemMouseCursors.click
          : SystemMouseCursors.basic,
      onEnter: (_) {
        _hovering = true;
        if (_pointer == null && _interactive) {
          _motion.drivePress(0.22);
        }
      },
      onExit: (_) {
        _hovering = false;
        if (_pointer == null) {
          _motion.drivePress(0.0);
        }
      },
      child: Listener(
        behavior: hasSelfHandler
            ? HitTestBehavior.opaque
            : HitTestBehavior.translucent,
        onPointerDown: _onPointerDown,
        onPointerMove: _onPointerMove,
        onPointerUp: _onPointerUp,
        onPointerCancel: _onPointerCancel,
        child: surface,
      ),
    );

    if (hasSelfHandler) {
      surface = RawGestureDetector(
        behavior: HitTestBehavior.opaque,
        gestures: _interactive
            ? <Type, GestureRecognizerFactory>{
                _TactileArenaRecognizer:
                    GestureRecognizerFactoryWithHandlers<
                      _TactileArenaRecognizer
                    >(
                      () => _TactileArenaRecognizer(
                        debugOwner: this,
                        onArenaRejected: _onArenaRejected,
                      ),
                      (_TactileArenaRecognizer instance) {
                        instance.onArenaRejected = _onArenaRejected;
                        _arenaRecognizer = instance;
                      },
                    ),
              }
            : const <Type, GestureRecognizerFactory>{},
        child: surface,
      );
    }

    if (widget.tooltip != null && widget.tooltip!.isNotEmpty) {
      // 可长按展开菜单的按钮屏蔽触控长按 Tooltip，保留桌面端悬停与无障碍提示。
      surface = Tooltip(
        message: widget.tooltip!,
        triggerMode: hasMenuTrigger ? TooltipTriggerMode.manual : null,
        enableFeedback: !hasMenuTrigger,
        child: surface,
      );
    }

    final emitSemantics = widget.semanticButton ?? hasSelfHandler;
    if (emitSemantics) {
      return Semantics(
        button: true,
        enabled: _interactive,
        selected: widget.selected,
        onTap: _interactive && hasSelfHandler
            ? () {
                if (_hasMenuTrigger) {
                  if (_canTriggerMenu) {
                    widget.onMenuOpen!(context, null);
                  }
                } else {
                  widget.onTap?.call();
                }
              }
            : null,
        child: surface,
      );
    }
    return surface;
  }
}

/// 仅用于参与 Flutter 手势竞技场仲裁，使自接管点击/菜单的 [TactileSurfaceButton]
/// 在嵌套于 [InkWell] / [ListTile] 卡片内时可靠独占点击与长按，不让外层容器同步触发，
/// 同时在未激活菜单前保留超出 slop 后交给外层滚动容器的能力。
class _TactileArenaRecognizer extends PrimaryPointerGestureRecognizer {
  _TactileArenaRecognizer({super.debugOwner, this.onArenaRejected})
    : super(postAcceptSlopTolerance: null);

  ValueChanged<int>? onArenaRejected;

  void claimPointer(int pointer) {
    if (primaryPointer == pointer && state == GestureRecognizerState.possible) {
      resolve(GestureDisposition.accepted);
    }
  }

  @override
  void handlePrimaryPointer(PointerEvent event) {
    if (event is PointerUpEvent) {
      resolve(GestureDisposition.accepted);
      stopTrackingPointer(event.pointer);
    } else if (event is PointerCancelEvent) {
      resolve(GestureDisposition.rejected);
      stopTrackingPointer(event.pointer);
    }
  }

  @override
  void rejectGesture(int pointer) {
    super.rejectGesture(pointer);
    onArenaRejected?.call(pointer);
  }

  @override
  String get debugDescription => 'tactile button arena';
}

/// 统一触控圆形图标按钮：内嵌无波纹 [IconButton] 保证测试与无障碍兼容，
/// 外层由 [TactileSurfaceButton] 提供按压回弹与轻跟随手感。
class TactileIconButton extends StatelessWidget {
  const TactileIconButton({
    super.key,
    this.buttonKey,
    required this.icon,
    this.tooltip,
    this.onPressed,
    this.color,
    this.size = 36,
    this.iconSize = 20,
    this.surfaceStyle,
  });

  final Key? buttonKey;
  final Widget icon;
  final String? tooltip;
  final VoidCallback? onPressed;
  final Color? color;
  final double size;
  final double iconSize;
  final TactileSurfaceStyle? surfaceStyle;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return TactileSurfaceButton(
      minSize: Size(size, size),
      borderRadius: BorderRadius.circular(size / 2),
      enabled: onPressed != null,
      surfaceStyle: surfaceStyle,
      child: SizedBox(
        width: size,
        height: size,
        child: IconButton(
          key: buttonKey,
          icon: icon,
          iconSize: iconSize,
          tooltip: tooltip,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(),
          style: TactileSurfaceButton.cleanIconButtonStyle(
            scheme,
            foregroundColor: color,
            size: size,
            iconSize: iconSize,
          ),
          onPressed: onPressed,
        ),
      ),
    );
  }
}

/// 二级页统一触控返回按钮：内部保留原生 [BackButton] 以完整兼容 `find.byType(BackButton)`
/// 与 `tester.pageBack()`，外观统一为 36×36 柔和圆胶囊并屏蔽 Material 旧水波纹。
class TactileBackButton extends StatelessWidget {
  const TactileBackButton({super.key, this.onPressed});

  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.only(left: 12),
        child: TactileSurfaceButton(
          minSize: const Size(36, 36),
          borderRadius: BorderRadius.circular(18),
          child: SizedBox(
            width: 36,
            height: 36,
            child: BackButton(
              onPressed: onPressed,
              style: TactileSurfaceButton.cleanIconButtonStyle(
                scheme,
                size: 36,
                iconSize: 20,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 统一操作按钮风格变体。
enum TactileActionVariant { filled, tonal, outlined, text }

/// 全应用轻量统一触感操作按钮：直接由单层 [TactileSurfaceButton] 承载点击、语义与弹簧手感，
/// 彻底去除内层双套 Material 按钮（`FilledButton`/`OutlinedButton`/`TextButton`）冗余嵌套。
class TactileActionButton extends StatelessWidget {
  const TactileActionButton({
    super.key,
    required this.onPressed,
    required this.label,
    this.icon,
    this.variant = TactileActionVariant.tonal,
    this.borderRadius = 999.0,
    this.padding,
    this.foregroundColor,
    this.visualDensity,
    this.tapTargetSize,
    this.minimumSize,
    this.textStyle,
  });

  final VoidCallback? onPressed;
  final Widget label;
  final Widget? icon;
  final TactileActionVariant variant;
  final double borderRadius;
  final EdgeInsetsGeometry? padding;
  final Color? foregroundColor;
  final VisualDensity? visualDensity;
  final MaterialTapTargetSize? tapTargetSize;
  final Size? minimumSize;
  final TextStyle? textStyle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final enabled = onPressed != null;
    final radius = BorderRadius.circular(borderRadius);

    final Color? bgColor;
    final Color fgColor;
    final BoxBorder? border;
    switch (variant) {
      case TactileActionVariant.filled:
        bgColor = enabled
            ? scheme.primary
            : scheme.onSurface.withValues(alpha: 0.12);
        fgColor = enabled
            ? (foregroundColor ?? scheme.onPrimary)
            : scheme.onSurface.withValues(alpha: 0.38);
        border = null;
      case TactileActionVariant.tonal:
        bgColor = enabled
            ? scheme.secondaryContainer
            : scheme.onSurface.withValues(alpha: 0.12);
        fgColor = enabled
            ? (foregroundColor ?? scheme.onSecondaryContainer)
            : scheme.onSurface.withValues(alpha: 0.38);
        border = null;
      case TactileActionVariant.outlined:
        bgColor = null;
        fgColor = enabled
            ? (foregroundColor ?? scheme.primary)
            : scheme.onSurface.withValues(alpha: 0.38);
        border = Border.all(
          color: enabled
              ? scheme.outlineVariant.withValues(alpha: 0.78)
              : scheme.onSurface.withValues(alpha: 0.12),
        );
      case TactileActionVariant.text:
        bgColor = null;
        fgColor = enabled
            ? (foregroundColor ?? scheme.primary)
            : scheme.onSurface.withValues(alpha: 0.38);
        border = null;
    }

    final EdgeInsetsGeometry effectivePadding =
        padding ??
        (variant == TactileActionVariant.text
            ? (icon != null
                  ? const EdgeInsetsDirectional.fromSTEB(12, 0, 16, 0)
                  : const EdgeInsets.symmetric(horizontal: 12))
            : (icon != null
                  ? const EdgeInsetsDirectional.fromSTEB(16, 0, 24, 0)
                  : const EdgeInsets.symmetric(horizontal: 24)));

    final density = visualDensity ?? theme.visualDensity;
    final densityAdj = density.baseSizeAdjustment;
    final baseMin = minimumSize ?? const Size(64, 40);
    final minWidth = math.max(0.0, baseMin.width + densityAdj.dx);
    final minHeight = math.max(0.0, baseMin.height + densityAdj.dy);

    final baseStyle =
        theme.textTheme.labelLarge ??
        const TextStyle(fontSize: 14, fontWeight: FontWeight.w500);
    final resolvedTextStyle = baseStyle
        .merge(textStyle)
        .copyWith(color: fgColor);

    Widget content = icon != null
        ? Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[icon!, const SizedBox(width: 8), label],
          )
        : label;

    content = IconTheme.merge(
      data: IconThemeData(color: fgColor, size: 18),
      child: DefaultTextStyle.merge(
        style: resolvedTextStyle,
        child: Center(widthFactor: 1.0, heightFactor: 1.0, child: content),
      ),
    );

    if (effectivePadding != EdgeInsets.zero) {
      content = Padding(padding: effectivePadding, child: content);
    }

    content = ConstrainedBox(
      constraints: BoxConstraints(minWidth: minWidth, minHeight: minHeight),
      child: content,
    );

    if (bgColor != null || border != null) {
      content = DecoratedBox(
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: radius,
          border: border,
        ),
        child: content,
      );
    }

    final Size? effectiveMinTapTarget =
        tapTargetSize == MaterialTapTargetSize.padded
        ? const Size(kMinInteractiveDimension, kMinInteractiveDimension)
        : null;

    return FocusableActionDetector(
      enabled: enabled,
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            onPressed?.call();
            return null;
          },
        ),
      },
      child: TactileSurfaceButton(
        minSize: effectiveMinTapTarget,
        borderRadius: radius,
        filled: false,
        enabled: enabled,
        semanticButton: true,
        onTap: onPressed,
        child: content,
      ),
    );
  }
}

/// 为相邻 `elevated` 纯白按钮统一分四层合绘的局部作用域组件（自带重绘边界）：
///   1. 底层背景与静态标题文字（如顶栏标题）；
///   2. 组内全部 `elevated` 按钮阴影（低于全部白底，彼此永不压到对方表面产生视觉分层）；
///   3. 组内全部 `elevated` 按钮纯白填充（按压放大 / 微拖拽重叠时自然同色融合）；
///   4. 组内全部按钮前景图标与文字（按固定顺序清晰绘制在纯白填充之上）。
class TactileSurfaceScope extends StatefulWidget {
  const TactileSurfaceScope({super.key, required this.child});

  final Widget child;

  @override
  State<TactileSurfaceScope> createState() => _TactileSurfaceScopeState();
}

class _TactileSurfaceScopeState extends State<TactileSurfaceScope> {
  final _TactileSurfaceCoordinator _coordinator = _TactileSurfaceCoordinator();

  @override
  Widget build(BuildContext context) {
    return _TactileSurfaceScopeInherited(
      coordinator: _coordinator,
      child: _TactileSurfaceScopeRenderWidget(
        coordinator: _coordinator,
        child: widget.child,
      ),
    );
  }
}

class _TactileSurfaceCoordinator {
  RenderObject? scopeRenderObject;
  final List<_RenderTactileSurfaceSlot> frameSlots =
      <_RenderTactileSurfaceSlot>[];

  void registerFrameSlot(_RenderTactileSurfaceSlot slot) {
    frameSlots.add(slot);
  }

  void markScopeNeedsPaint() {
    final ro = scopeRenderObject;
    if (ro != null && ro.debugDisposed != true && ro.attached) {
      ro.markNeedsPaint();
    }
  }
}

class _TactileSurfaceScopeInherited extends InheritedWidget {
  const _TactileSurfaceScopeInherited({
    required this.coordinator,
    required super.child,
  });

  final _TactileSurfaceCoordinator coordinator;

  static _TactileSurfaceCoordinator? maybeOf(BuildContext context) {
    return context
        .dependOnInheritedWidgetOfExactType<_TactileSurfaceScopeInherited>()
        ?.coordinator;
  }

  @override
  bool updateShouldNotify(_TactileSurfaceScopeInherited oldWidget) =>
      coordinator != oldWidget.coordinator;
}

class _TactileSurfaceScopeRenderWidget extends SingleChildRenderObjectWidget {
  const _TactileSurfaceScopeRenderWidget({
    required this.coordinator,
    required super.child,
  });

  final _TactileSurfaceCoordinator coordinator;

  @override
  _RenderTactileSurfaceScope createRenderObject(BuildContext context) =>
      _RenderTactileSurfaceScope(coordinator);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderTactileSurfaceScope renderObject,
  ) {
    renderObject.coordinator = coordinator;
  }
}

class _RenderTactileSurfaceScope extends RenderProxyBox {
  _RenderTactileSurfaceScope(this._coordinator);

  _TactileSurfaceCoordinator _coordinator;

  set coordinator(_TactileSurfaceCoordinator value) {
    if (identical(_coordinator, value)) return;
    if (identical(_coordinator.scopeRenderObject, this)) {
      _coordinator.scopeRenderObject = null;
    }
    _coordinator = value;
    _coordinator.scopeRenderObject = this;
    markNeedsPaint();
  }

  @override
  bool get isRepaintBoundary => true;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _coordinator.scopeRenderObject = this;
  }

  @override
  void detach() {
    if (identical(_coordinator.scopeRenderObject, this)) {
      _coordinator.scopeRenderObject = null;
    }
    super.detach();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final slots = _coordinator.frameSlots;
    slots.clear();
    try {
      // 第 1 层：普通背景与静态标题文字（组内按钮在此时仅登记顺序、跳过直接绘制）。
      super.paint(context, offset);
      if (slots.isEmpty) return;

      final entries = <(_RenderTactileSurfaceSlot, Matrix4)>[];
      for (final slot in slots) {
        if (!slot.attached || !slot.hasSize || slot.size.isEmpty) continue;
        if (slot.morphOpacity <= 0.001) continue;
        entries.add((slot, slot.getTransformTo(this)));
      }
      if (entries.isEmpty) return;

      final canvas = context.canvas;
      // 第 2 层：全部按钮的轻柔模糊阴影（低于所有白底，彻底消除相邻阴影压盖）。
      for (final (slot, matrix) in entries) {
        canvas.save();
        canvas.translate(offset.dx, offset.dy);
        canvas.transform(matrix.storage);
        slot.paintShadows(canvas);
        canvas.restore();
      }

      // 第 3 层：全部按钮的纯白底面（同色重叠时无缝融合）。
      for (final (slot, matrix) in entries) {
        canvas.save();
        canvas.translate(offset.dx, offset.dy);
        canvas.transform(matrix.storage);
        slot.paintSurface(canvas);
        canvas.restore();
      }

      // 第 4 层：固定顺序的按钮前景（图标与文字）。
      for (final (slot, matrix) in entries) {
        context.pushTransform(slot.needsCompositing, offset, matrix, (
          PaintingContext innerContext,
          Offset innerOffset,
        ) {
          final opacity = slot.morphOpacity;
          if (opacity < 0.999) {
            innerContext.canvas.saveLayer(
              innerOffset & slot.size,
              Paint()
                ..color = Color.fromARGB(
                  (opacity * 255).round().clamp(0, 255),
                  255,
                  255,
                  255,
                ),
            );
            slot.paintForeground(innerContext, innerOffset);
            innerContext.canvas.restore();
          } else {
            slot.paintForeground(innerContext, innerOffset);
          }
        });
      }
    } finally {
      slots.clear();
    }
  }
}

class _TactileSurfaceSlotWidget extends SingleChildRenderObjectWidget {
  const _TactileSurfaceSlotWidget({
    required this.coordinator,
    required this.borderRadius,
    required this.textDirection,
    required this.surfaceColor,
    required this.isDark,
    required this.interactive,
    required this.morphOpacityListenable,
    required super.child,
  });

  final _TactileSurfaceCoordinator coordinator;
  final BorderRadius borderRadius;
  final TextDirection textDirection;
  final Color surfaceColor;
  final bool isDark;
  final bool interactive;
  final ValueListenable<double>? morphOpacityListenable;

  @override
  _RenderTactileSurfaceSlot createRenderObject(BuildContext context) {
    return _RenderTactileSurfaceSlot(
      coordinator,
      borderRadius,
      textDirection,
      surfaceColor,
      isDark,
      interactive,
      morphOpacityListenable,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderTactileSurfaceSlot renderObject,
  ) {
    renderObject
      ..coordinator = coordinator
      ..borderRadius = borderRadius
      ..textDirection = textDirection
      ..surfaceColor = surfaceColor
      ..isDark = isDark
      ..interactive = interactive
      ..morphOpacityListenable = morphOpacityListenable;
  }
}

class _RenderTactileSurfaceSlot extends RenderProxyBox {
  _RenderTactileSurfaceSlot(
    this._coordinator,
    this._borderRadius,
    this._textDirection,
    this._surfaceColor,
    this._isDark,
    this._interactive,
    this._morphOpacityListenable,
  );

  _TactileSurfaceCoordinator _coordinator;
  set coordinator(_TactileSurfaceCoordinator value) {
    if (identical(_coordinator, value)) return;
    _coordinator = value;
    markNeedsPaint();
  }

  BorderRadius _borderRadius;
  set borderRadius(BorderRadius value) {
    if (_borderRadius == value) return;
    _borderRadius = value;
    markNeedsPaint();
  }

  TextDirection _textDirection;
  set textDirection(TextDirection value) {
    if (_textDirection == value) return;
    _textDirection = value;
    markNeedsPaint();
  }

  Color _surfaceColor;
  set surfaceColor(Color value) {
    if (_surfaceColor == value) return;
    _surfaceColor = value;
    markNeedsPaint();
  }

  bool _isDark;
  set isDark(bool value) {
    if (_isDark == value) return;
    _isDark = value;
    markNeedsPaint();
  }

  bool _interactive;
  set interactive(bool value) {
    if (_interactive == value) return;
    _interactive = value;
    markNeedsPaint();
  }

  ValueListenable<double>? _morphOpacityListenable;
  set morphOpacityListenable(ValueListenable<double>? value) {
    if (identical(_morphOpacityListenable, value)) return;
    if (attached) {
      _morphOpacityListenable?.removeListener(_onMorphOpacityChanged);
    }
    _morphOpacityListenable = value;
    if (attached) {
      _morphOpacityListenable?.addListener(_onMorphOpacityChanged);
    }
    markNeedsPaint();
  }

  double get morphOpacity => _morphOpacityListenable?.value ?? 1.0;

  void _onMorphOpacityChanged() {
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _morphOpacityListenable?.addListener(_onMorphOpacityChanged);
  }

  @override
  void detach() {
    _morphOpacityListenable?.removeListener(_onMorphOpacityChanged);
    _coordinator.markScopeNeedsPaint();
    super.detach();
  }

  @override
  void markNeedsPaint() {
    super.markNeedsPaint();
    _coordinator.markScopeNeedsPaint();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    _coordinator.registerFrameSlot(this);
  }

  RRect _resolvedRRect() =>
      _borderRadius.resolve(_textDirection).toRRect(Offset.zero & size);

  void paintShadows(Canvas canvas) {
    final baseAlpha = _isDark
        ? (_interactive ? 0.24 : 0.10)
        : (_interactive ? 0.045 : 0.02);
    final opacity = morphOpacity;
    final paint = Paint()
      ..color = Color.fromRGBO(0, 0, 0, baseAlpha * opacity)
      ..maskFilter = _kElevatedShadowMaskFilter;
    canvas.drawRRect(_resolvedRRect().shift(_kElevatedShadowOffset), paint);
  }

  void paintSurface(Canvas canvas) {
    final opacity = morphOpacity;
    final paint = Paint()
      ..color = opacity < 0.999
          ? _surfaceColor.withValues(alpha: _surfaceColor.a * opacity)
          : _surfaceColor;
    canvas.drawRRect(_resolvedRRect(), paint);
  }

  void paintForeground(PaintingContext context, Offset offset) {
    super.paint(context, offset);
  }
}

/// 统一带阴影按钮四层合绘且解除默认 56dp 硬裁剪的顶栏容器（内部保留原生 [AppBar]，
/// 并由 [TactileSurfaceScope] 自身作为重绘边界隔离正文重绘）。
class TactileAppBar extends StatelessWidget implements PreferredSizeWidget {
  const TactileAppBar({
    super.key,
    this.leading,
    this.title,
    this.titleSpacing,
    this.actions,
    this.bottom,
    this.toolbarHeight,
    this.automaticallyImplyLeading = true,
    this.backgroundColor,
    this.clipBehavior = Clip.none,
  });

  final Widget? leading;
  final Widget? title;
  final double? titleSpacing;
  final List<Widget>? actions;
  final PreferredSizeWidget? bottom;
  final double? toolbarHeight;
  final bool automaticallyImplyLeading;
  final Color? backgroundColor;
  final Clip clipBehavior;

  @override
  Size get preferredSize => Size.fromHeight(
    (toolbarHeight ?? kToolbarHeight) + (bottom?.preferredSize.height ?? 0.0),
  );

  @override
  Widget build(BuildContext context) {
    return TactileSurfaceScope(
      child: AppBar(
        leading: leading,
        title: title,
        titleSpacing: titleSpacing,
        actions: actions,
        bottom: bottom,
        toolbarHeight: toolbarHeight,
        automaticallyImplyLeading: automaticallyImplyLeading,
        backgroundColor: backgroundColor,
        clipBehavior: clipBehavior,
      ),
    );
  }
}

/// 统一轻量选项胶囊（供提醒提前量与桌面小组件配置页复用）：
/// 单一 [Semantics]（合并 button + selected），零多余动画控制器。
class TactileOptionPill extends StatelessWidget {
  const TactileOptionPill({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.selectedBackgroundColor,
    this.unselectedBackgroundColor,
    this.selectedForegroundColor,
    this.unselectedForegroundColor,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final Color? selectedBackgroundColor;
  final Color? unselectedBackgroundColor;
  final Color? selectedForegroundColor;
  final Color? unselectedForegroundColor;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bgColor = selected
        ? (selectedBackgroundColor ?? scheme.primaryContainer)
        : (unselectedBackgroundColor ??
              scheme.surfaceContainerHighest.withValues(alpha: 0.45));
    final fgColor = selected
        ? (selectedForegroundColor ?? scheme.onPrimaryContainer)
        : (unselectedForegroundColor ?? scheme.onSurface);

    return FocusableActionDetector(
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            onTap();
            return null;
          },
        ),
      },
      child: TactileSurfaceButton(
        minSize: const Size(0, 34),
        borderRadius: BorderRadius.circular(17),
        filled: false,
        selected: selected,
        onTap: onTap,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: bgColor,
            borderRadius: BorderRadius.circular(17),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            child: Center(
              widthFactor: 1.0,
              heightFactor: 1.0,
              child: Text(
                label,
                textAlign: TextAlign.center,
                textHeightBehavior: const TextHeightBehavior(
                  applyHeightToFirstAscent: false,
                  applyHeightToLastDescent: false,
                ),
                style: TextStyle(
                  fontSize: 13,
                  height: 1.15,
                  leadingDistribution: TextLeadingDistribution.even,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  color: fgColor,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 轻量选择性遮罩锚定菜单：支持按钮到菜单的无缝容器形变衔接、按住下拉直选、
/// 短菜单指尖滑选与越界橡皮筋回弹，以及“点菜单外即关闭、唯有 Dock 栏可直达切页”。
///
/// 为什么用自定义 [OverlayEntry] 选择性遮罩而不直接用 `PopupRoute`：
///  1. 传统的 `PopupRoute` `ModalBarrier` 会吃掉全部外部点击，打开菜单后想直接点击或
///     拖动底部 [FloatingDock] 切页时必须先点一次空白关闭菜单，再点一次 Dock；
///  2. 这里在 [OverlayEntry] 底层铺设选择性命中遮罩：菜单外除 [FloatingDock] 之外的
///     一切区域（课表卡片、翻周手势、其它按钮等）一律拦截触控并只关闭菜单，不穿透触发；
///  3. 唯有与当前路由同属一页的 [FloatingDock] 保持最高优先级，在命中测试中放行直达
///     Dock 翻页并同步启动菜单收起动画；同时保留 [LocalHistoryEntry] 支持系统返回键关闭。
library;

import 'dart:async' show Completer, Timer, unawaited;
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/foundation.dart'
    show
        TargetPlatform,
        ValueListenable,
        defaultTargetPlatform,
        visibleForTesting;
import 'package:flutter/gestures.dart'
    show GestureBinding, PointerDeviceKind, kPrimaryButton;
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart'
    show SpringDescription, SpringSimulation, Tolerance;
import 'package:flutter/rendering.dart'
    show
        BoxHitTestEntry,
        BoxHitTestResult,
        ClipRRectLayer,
        LayerHandle,
        OpacityLayer,
        PaintingContext,
        PipelineOwner,
        RenderProxyBox,
        TransformLayer;
import 'package:flutter/services.dart' show HapticFeedback;

import '../src/route_settled.dart'
    show RouteActivitySubscription, isRouteInteractive, isWidgetInBuildPhase;
import 'interaction_scope.dart'
    show
        DockRegionRegistry,
        DockRegionScope,
        MenuAnchorHandle,
        PageInteractionScope;
import 'tactile_button.dart' show TactileSurfaceButton;

/// 一项菜单。
class AppMenuItem<T> {
  const AppMenuItem({
    required this.value,
    required this.label,
    this.icon,
    this.trailing,
    this.enabled = true,
    this.selected = false,
  }) : isDivider = false,
       children = null;

  /// 一条分隔线（点击不会有任何结果，手指滑过时会无缝吸附到上方或下方最近可用项）。
  const AppMenuItem.divider()
    : value = null,
      label = '',
      icon = null,
      trailing = null,
      enabled = true,
      selected = false,
      isDivider = true,
      children = null;

  /// 二级菜单入口：点击后保持当前菜单打开，并由该行原地升起独立的二级菜单卡片。
  const AppMenuItem.submenu({
    required this.label,
    this.icon,
    this.trailing,
    required List<AppMenuItem<T>> this.children,
    this.enabled = true,
  }) : value = null,
       selected = false,
       isDivider = false;

  final T? value;
  final String label;
  final IconData? icon;
  final Widget? trailing;
  final bool enabled;
  final bool isDivider;
  final bool selected;
  final List<AppMenuItem<T>>? children;

  bool get isSubmenu => children != null && children!.isNotEmpty;
}

/// 全局当前激活的菜单会话：同一时刻最多只存在一个锚定菜单，避免叠层打架。
_ActiveMenuSession? _activeSession;

/// 记录当前正在形变展开/收起的菜单触发器及进度（0..1），让原按钮原地渐隐融入变形。
final ValueNotifier<(RenderObject?, double)> activeAppMenuMorph =
    ValueNotifier<(RenderObject?, double)>((null, 0.0));

/// 长按/下拉交接打开菜单那一刻的全局指针坐标，供 [showAppMenu] 测量后直接定位初始胶囊。
(int, Offset)? activeTactileDragStart;

/// 判断 [route] 当前是否处于允许展开/保持锚定菜单的前台活跃状态。
bool isRouteActiveForAppMenu(ModalRoute<dynamic>? route) =>
    isRouteInteractive(route);

/// 判断 [route] 是否正被上层新推入的路由/弹窗覆盖（而非自身退场）。
///
/// 菜单挂载在根 [Overlay] 中；若旧页已被上层新路由覆盖，须立即清理旧页收起中的菜单，
/// 避免其浮在新推入的二级页或弹窗遮罩之上。
bool _isRouteCoveredByAnotherRoute(ModalRoute<dynamic>? route) {
  if (route == null) return false;
  final animStatus = route.animation?.status;
  if (animStatus == AnimationStatus.reverse ||
      animStatus == AnimationStatus.dismissed) {
    return false;
  }
  final secondaryStatus = route.secondaryAnimation?.status;
  if (secondaryStatus == AnimationStatus.forward ||
      secondaryStatus == AnimationStatus.completed) {
    return true;
  }
  return !route.isCurrent && route.isActive;
}

bool _isInBuildPhase() => isWidgetInBuildPhase();

/// 页面级菜单作用域控制器：通过稳定的 [ValueListenable] 广播页面活跃状态，
/// 避免活跃度切换触发子树无关控件（如菜单按钮）重建，并承载当前页面本地坐标参考系与 [LayerLink]。
class AppMenuScopeController {
  AppMenuScopeController._(this._state);

  _AppMenuScopeState? _state;
  final ValueNotifier<bool> _active = ValueNotifier<bool>(true);

  /// 当前页面是否处于可展开并保持菜单的活跃态。
  ValueListenable<bool> get activeListenable => _active;

  bool get isActive => _active.value;

  LayerLink? get layerLink => _state?._layerLink;

  RenderBox? get hostRenderBox => _state?._hostRenderBox;

  bool get tickersEnabled => _state?._tickersEnabled ?? true;

  void _setActive(bool next, {bool deferHostCleanup = false}) {
    if (_active.value == next) return;
    _active.value = next;
    if (!next) {
      _state?._dismissHostedSessions(deferHostCleanup: deferHostCleanup);
    }
  }

  bool _registerSession(_ActiveMenuSession session) {
    final state = _state;
    if (state == null || !_active.value) return false;
    state._sessions.add(session);
    return true;
  }

  void _unregisterSession(_ActiveMenuSession session) {
    _state?._sessions.remove(session);
  }

  void _detach() {
    _state = null;
    if (_active.value) {
      _active.value = false;
    }
    _active.dispose();
  }
}

/// 页面级锚定菜单坐标系与生命周期作用域。
///
/// 统一解决两类跨页菜单问题：
///  1. **页面内空间绑定**：通过 [CompositedTransformTarget] 为子树内的 [showAppMenu] 提供
///     所在页面的本地坐标系与 [LayerLink]（位于翻页平移/路由滑入变换内部），翻页过程中打开菜单会
///     准确锚定在页面内正确位置并随页面一同滑入落位，离开页面时也会随原页面一同划走；
///  2. **活跃度门控与自动收起**：当 [active]、[activeListenable]、外层父级 [AppMenuScope]
///     或所在 [ModalRoute] 任意一项失活（例如切页、按住 Dock 预览、推入二级页/弹窗、页面退场）时，
///     同步取消未完成的按钮长按/按压、立即收起已展开或尚未进入展开动画的菜单，并拒绝在离场页上展开。
class AppMenuScope extends StatefulWidget {
  const AppMenuScope({
    super.key,
    required this.child,
    this.active = true,
    this.activeListenable,
  });

  final Widget child;
  final bool active;
  final ValueListenable<bool>? activeListenable;

  /// 获取最近的页面菜单作用域控制器。
  ///
  /// [listen] 为 true 时仅在控制器对象本身替换（如跨作用域迁移）时触发依赖更新，
  /// 活跃态布尔值变化不会触发调用方 rebuild。
  static AppMenuScopeController? maybeControllerOf(
    BuildContext context, {
    bool listen = false,
  }) {
    final inherited = listen
        ? context.dependOnInheritedWidgetOfExactType<_AppMenuScopeInherited>()
        : context.getInheritedWidgetOfExactType<_AppMenuScopeInherited>();
    return inherited?.controller;
  }

  /// 当前 [context] 所在页面是否允许展开菜单。
  static bool isActiveOf(BuildContext context) {
    final controller = maybeControllerOf(context);
    if (controller != null) {
      return controller.isActive;
    }
    return isRouteActiveForAppMenu(ModalRoute.of(context));
  }

  @override
  State<AppMenuScope> createState() => _AppMenuScopeState();
}

class _AppMenuScopeInherited extends InheritedWidget {
  const _AppMenuScopeInherited({
    required this.controller,
    required super.child,
  });

  final AppMenuScopeController controller;

  @override
  bool updateShouldNotify(covariant _AppMenuScopeInherited oldWidget) =>
      !identical(oldWidget.controller, controller);
}

class _AppMenuScopeState extends State<AppMenuScope> {
  final GlobalKey _hostKey = GlobalKey(debugLabel: 'app-menu-scope-host');
  final LayerLink _layerLink = LayerLink();
  late final AppMenuScopeController _controller = AppMenuScopeController._(
    this,
  );
  final Set<_ActiveMenuSession> _sessions = <_ActiveMenuSession>{};

  AppMenuScopeController? _parentController;
  late final RouteActivitySubscription _routeActivity =
      RouteActivitySubscription(_syncEffectiveActive);
  ModalRoute<dynamic>? get _modalRoute => _routeActivity.route;
  ValueListenable<TickerModeData>? _tickerModeNotifier;
  bool _tickersEnabled = true;
  bool _disposed = false;

  RenderBox? get _hostRenderBox {
    final ro = _hostKey.currentContext?.findRenderObject();
    if (ro is RenderBox && ro.attached && ro.hasSize) {
      return ro;
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    widget.activeListenable?.addListener(_syncEffectiveActive);
    _controller._active.value =
        widget.active && (widget.activeListenable?.value ?? true);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextTickerNotifier = TickerMode.getValuesNotifier(context);
    if (!identical(nextTickerNotifier, _tickerModeNotifier)) {
      _tickerModeNotifier?.removeListener(_onTickerModeChanged);
      _tickerModeNotifier = nextTickerNotifier;
      _tickerModeNotifier!.addListener(_onTickerModeChanged);
    }
    _tickersEnabled = _tickerModeNotifier!.value.enabled;

    final nextParent = AppMenuScope.maybeControllerOf(context, listen: true);
    if (!identical(nextParent, _parentController)) {
      _parentController?.activeListenable.removeListener(_syncEffectiveActive);
      _parentController = nextParent;
      _parentController?.activeListenable.addListener(_syncEffectiveActive);
    }

    _routeActivity.bind(ModalRoute.of(context));
    _syncEffectiveActive(deferHostCleanup: true);
    if (!_tickersEnabled) {
      _cleanupHostedSessionsImmediately(deferHostCleanup: true);
    }
  }

  @override
  void didUpdateWidget(covariant AppMenuScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activeListenable != widget.activeListenable) {
      oldWidget.activeListenable?.removeListener(_syncEffectiveActive);
      widget.activeListenable?.addListener(_syncEffectiveActive);
    }
    _syncEffectiveActive(deferHostCleanup: true);
  }

  void _onTickerModeChanged() {
    if (_disposed || !mounted) return;
    _tickersEnabled = _tickerModeNotifier?.value.enabled ?? true;
    if (!_tickersEnabled) {
      _cleanupHostedSessionsImmediately(deferHostCleanup: _isInBuildPhase());
    }
  }

  void _cleanupHostedSessionsImmediately({bool deferHostCleanup = false}) {
    if (_sessions.isEmpty) return;
    final defer = deferHostCleanup || _isInBuildPhase();
    final snapshot = List<_ActiveMenuSession>.of(_sessions);
    for (final session in snapshot) {
      if (_tickersEnabled && session.closing && session.allowConcurrentClose) {
        continue;
      }
      session.dismiss(immediate: true, deferHostCleanup: defer);
      session.cleanupEntry(deferHostCleanup: defer);
    }
  }

  bool _computeEffectiveActive() {
    if (_disposed || !mounted) return false;
    if (!widget.active) return false;
    if (widget.activeListenable?.value == false) return false;
    if (_parentController?.isActive == false) return false;
    if (!isRouteActiveForAppMenu(_modalRoute)) return false;
    return true;
  }

  void _syncEffectiveActive({bool deferHostCleanup = false}) {
    if (_disposed) return;
    final defer = deferHostCleanup || _isInBuildPhase();
    _controller._setActive(_computeEffectiveActive(), deferHostCleanup: defer);
    if (_isRouteCoveredByAnotherRoute(_modalRoute)) {
      _cleanupHostedSessionsImmediately(deferHostCleanup: defer);
    }
  }

  void _dismissHostedSessions({bool deferHostCleanup = false}) {
    if (_sessions.isEmpty) return;
    final defer = deferHostCleanup || _isInBuildPhase();
    final forceCleanup =
        !_tickersEnabled || _isRouteCoveredByAnotherRoute(_modalRoute);
    final snapshot = List<_ActiveMenuSession>.of(_sessions);
    for (final session in snapshot) {
      if (_tickersEnabled && session.closing && session.allowConcurrentClose) {
        continue;
      }
      if (!session.closing) {
        session.dismiss(immediate: forceCleanup, deferHostCleanup: defer);
      }
      if (forceCleanup) {
        session.cleanupEntry(deferHostCleanup: defer);
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    widget.activeListenable?.removeListener(_syncEffectiveActive);
    _parentController?.activeListenable.removeListener(_syncEffectiveActive);
    _tickerModeNotifier?.removeListener(_onTickerModeChanged);
    _routeActivity.detach();
    final snapshot = List<_ActiveMenuSession>.of(_sessions);
    _sessions.clear();
    for (final session in snapshot) {
      session.dismiss(immediate: true, deferHostCleanup: true);
      session.cleanupEntry(deferHostCleanup: true);
    }
    _controller._detach();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PageInteractionScope(
      active: widget.active,
      activeListenable: _controller.activeListenable,
      child: _AppMenuScopeInherited(
        controller: _controller,
        child: CompositedTransformTarget(
          key: _hostKey,
          link: _layerLink,
          child: widget.child,
        ),
      ),
    );
  }
}

/// 贴着 [context] 对应的控件展开菜单；选中后回调 [onSelected]。
///
/// [anchorRadius] 用于按钮 → 菜单容器形变衔接的起始圆角半径；
/// [dragPointer] 不为 null 时，菜单会直接接管该手指实现“按住按钮不放下滑直选”；
/// [centerHorizontally] 为 true 时，菜单水平方向以触发按钮中轴线对齐并向下展开；
/// [minWidth] 指定菜单最小宽度。
Future<void> showAppMenu<T>({
  required BuildContext context,
  required List<AppMenuItem<T>> items,
  required ValueChanged<T> onSelected,
  MenuAnchorHandle? anchorHandle,
  double maxHeight = 380,
  double anchorRadius = 18,
  double minWidth = 168.0,
  int? dragPointer,
  bool centerHorizontally = false,
  Set<T> concurrentCloseFor = const {},
}) async {
  final resolvedAnchorHandle =
      anchorHandle ?? TactileSurfaceButton.anchorHandleOf(context);

  void clearStaleDragStart() {
    if (dragPointer != null) {
      resolvedAnchorHandle?.clearPendingDrag(pointer: dragPointer);
    }
    if (dragPointer != null && activeTactileDragStart?.$1 == dragPointer) {
      activeTactileDragStart = null;
    }
  }

  final box = context.findRenderObject();
  if (box is! RenderBox || !box.attached || !box.hasSize) {
    clearStaleDragStart();
    return;
  }

  final modalRoute = ModalRoute.of(context);
  final scope = AppMenuScope.maybeControllerOf(context);
  final dockRegions = DockRegionScope.maybeOf(context);
  final isPageActive = scope != null
      ? scope.isActive
      : isRouteActiveForAppMenu(modalRoute);
  if (!isPageActive) {
    clearStaleDragStart();
    return;
  }

  final overlayState = Overlay.maybeOf(context, rootOverlay: true);
  if (overlayState == null) {
    clearStaleDragStart();
    return;
  }
  final overlayRo = overlayState.context.findRenderObject();
  final RenderBox? hostBox;
  if (scope != null) {
    hostBox = scope.hostRenderBox;
  } else {
    hostBox = overlayRo is RenderBox && overlayRo.attached && overlayRo.hasSize
        ? overlayRo
        : null;
  }
  if (hostBox == null) {
    clearStaleDragStart();
    return;
  }

  // 若同一按钮对应的菜单正打开着（例如键盘/无障碍直接触发），直接收起。
  final existing = _activeSession;
  if (existing != null &&
      !existing.closing &&
      identical(existing.triggerRenderObject, box)) {
    clearStaleDragStart();
    existing.dismiss();
    return;
  }
  _ActiveMenuSession? handoffClosingSession;
  if (existing != null) {
    if (existing.closing &&
        identical(existing.triggerRenderObject, box) &&
        existing.state != null &&
        existing.state!.mounted &&
        existing.state!._targetRect != null &&
        identical(existing.scope, scope)) {
      handoffClosingSession = existing;
    } else {
      existing.dismiss(immediate: true);
      existing.cleanupEntry();
    }
  }

  if (scope != null && !scope.isActive) {
    clearStaleDragStart();
    return;
  }

  final anchor = box.localToGlobal(Offset.zero, ancestor: hostBox) & box.size;
  final overlaySize = hostBox.size;
  final layerLink = scope?.layerLink;

  RenderBox? resolveHostRenderBox() {
    if (scope != null) {
      return scope.hostRenderBox;
    }
    final ro = overlayState.context.findRenderObject();
    if (ro is RenderBox && ro.attached && ro.hasSize) {
      return ro;
    }
    return null;
  }

  final completer = Completer<T?>();
  late final _ActiveMenuSession session;
  late final OverlayEntry entry;
  var entryInserted = false;

  final menuKey = GlobalKey<_AppMenuState<T>>();
  Widget? cachedMenu;

  entry = OverlayEntry(
    builder: (_) {
      if (session.cleaned) {
        return const SizedBox.shrink();
      }
      return cachedMenu ??= _AppMenu<T>(
        key: menuKey,
        session: session,
        previousClosingSession: handoffClosingSession,
        items: items,
        maxHeight: maxHeight,
        anchor: anchor,
        anchorRadius: anchorRadius,
        minWidth: minWidth,
        overlaySize: overlaySize,
        layerLink: layerLink,
        resolveHostRenderBox: resolveHostRenderBox,
        dragPointer: dragPointer,
        centerHorizontally: centerHorizontally,
        onDismissed: (T? picked) {
          if (picked != null && concurrentCloseFor.contains(picked)) {
            session.allowConcurrentClose = true;
          }
          if (!completer.isCompleted) {
            completer.complete(picked);
          }
        },
        onEntryDisposeReady: ({bool deferHostCleanup = false}) {
          session.cleanupEntry(deferHostCleanup: deferHostCleanup);
        },
      );
    },
  );

  session = _ActiveMenuSession(
    triggerRenderObject: box,
    anchorHandle: resolvedAnchorHandle,
    scope: scope,
    dockRegions: dockRegions,
    modalRoute: modalRoute,
    pendingDragPointer: dragPointer,
    handoffClosingSession: handoffClosingSession,
    onCleanupHost: (bool defer) {
      scope?._unregisterSession(session);
      if (entryInserted) {
        entryInserted = false;
        void removeAndDispose() {
          entry.remove();
          entry.dispose();
        }

        if (defer) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            removeAndDispose();
          });
        } else {
          removeAndDispose();
        }
      }
    },
    onRequestClose:
        ({
          Object? result,
          bool immediate = false,
          bool deferHostCleanup = false,
        }) {
          final state = menuKey.currentState;
          if (state != null) {
            state.closeWithResult(
              result as T?,
              immediate: immediate,
              deferHostCleanup: deferHostCleanup,
            );
          } else {
            if (!completer.isCompleted) {
              completer.complete(result as T?);
            }
            session.cleanupEntry(deferHostCleanup: deferHostCleanup);
          }
        },
  );

  if (scope != null && !scope._registerSession(session)) {
    entry.dispose();
    clearStaleDragStart();
    return;
  }

  _activeSession = session;
  if (handoffClosingSession == null) {
    activeAppMenuMorph.value = (box, 0.0);
    resolvedAnchorHandle?.setMorphProgress(0.0);
  }
  session.attach();
  entryInserted = true;
  overlayState.insert(entry);

  final picked = await completer.future;
  if (picked != null) {
    onSelected(picked);
  }
}

class _ActiveMenuSession {
  _ActiveMenuSession({
    required this.triggerRenderObject,
    this.anchorHandle,
    required this.scope,
    this.dockRegions,
    required this.modalRoute,
    required this.onCleanupHost,
    required this.onRequestClose,
    this.isSubmenu = false,
    this.pendingDragPointer,
    this.handoffClosingSession,
  });

  final RenderObject? triggerRenderObject;
  final MenuAnchorHandle? anchorHandle;
  final AppMenuScopeController? scope;
  final DockRegionRegistry? dockRegions;
  final ModalRoute<dynamic>? modalRoute;
  final void Function(bool defer) onCleanupHost;
  final void Function({Object? result, bool immediate, bool deferHostCleanup})
  onRequestClose;
  final bool isSubmenu;
  final int? pendingDragPointer;
  _ActiveMenuSession? handoffClosingSession;

  bool closing = false;
  bool cleaned = false;
  bool dragPointerEnded = false;
  bool allowConcurrentClose = false;
  bool _pendingPointerAttached = false;
  late final RouteActivitySubscription _fallbackRouteActivity =
      RouteActivitySubscription(_onFallbackRouteActivityChanged);
  LocalHistoryEntry? _historyEntry;
  bool _removingHistory = false;
  _AppMenuState<dynamic>? state;

  void _clearPendingDragStart() {
    if (pendingDragPointer != null) {
      anchorHandle?.clearPendingDrag(pointer: pendingDragPointer);
    }
    if (pendingDragPointer != null &&
        activeTactileDragStart?.$1 == pendingDragPointer) {
      activeTactileDragStart = null;
    }
  }

  void attach() {
    if (!_pendingPointerAttached) {
      _pendingPointerAttached = true;
      GestureBinding.instance.pointerRouter.addGlobalRoute(
        _handlePendingGlobalPointer,
      );
    }
    if (scope == null && modalRoute != null) {
      _fallbackRouteActivity.bind(modalRoute);
    }
    if (modalRoute != null && modalRoute!.isActive) {
      // impliesAppBarDismissal: false —— 只让系统返回键能收起菜单，
      // 不要让 AppBar 因此自动冒出一个左上角返回按钮。
      final localHistory = LocalHistoryEntry(
        impliesAppBarDismissal: false,
        onRemove: () {
          _historyEntry = null;
          if (_removingHistory || closing) return;
          dismiss();
        },
      );
      _historyEntry = localHistory;
      modalRoute!.addLocalHistoryEntry(localHistory);
    }
  }

  void _onFallbackRouteActivityChanged() {
    if (cleaned) return;
    final defer = _isInBuildPhase();
    final covered = _isRouteCoveredByAnotherRoute(modalRoute);
    if (!isRouteActiveForAppMenu(modalRoute)) {
      dismiss(immediate: covered, deferHostCleanup: defer);
    }
    if (covered) {
      cleanupEntry(deferHostCleanup: defer);
    }
  }

  void _detachFallbackRouteListeners() => _fallbackRouteActivity.detach();

  /// 在 [_AppMenuState.initState] 接管全局指针前的首帧窗口内，
  /// 同步追踪待交接手指松手/取消，并在外部按下（如立即点击 Dock）时取消展开。
  void _handlePendingGlobalPointer(PointerEvent event) {
    if (closing) {
      detachPendingPointerListener();
      return;
    }
    if (pendingDragPointer != null && event.pointer == pendingDragPointer) {
      if (event is PointerUpEvent || event is PointerCancelEvent) {
        dragPointerEnded = true;
      }
      return;
    }
    if (event is PointerDownEvent && pendingDragPointer == null) {
      dismiss();
    }
  }

  void detachPendingPointerListener() {
    if (!_pendingPointerAttached) return;
    _pendingPointerAttached = false;
    GestureBinding.instance.pointerRouter.removeGlobalRoute(
      _handlePendingGlobalPointer,
    );
  }

  void dismiss({
    Object? result,
    bool immediate = false,
    bool deferHostCleanup = false,
  }) {
    if (closing) return;
    closing = true;
    final defer = deferHostCleanup || _isInBuildPhase();
    _clearPendingDragStart();
    detachPendingPointerListener();
    _removeHistoryEntry(defer: defer);
    onRequestClose(
      result: result,
      immediate: immediate,
      deferHostCleanup: defer,
    );
  }

  void _removeHistoryEntry({required bool defer}) {
    final history = _historyEntry;
    _historyEntry = null;
    if (history == null) return;
    void removeNow() {
      if (modalRoute != null && !modalRoute!.isActive) return;
      _removingHistory = true;
      try {
        history.remove();
      } finally {
        _removingHistory = false;
      }
    }

    if (defer) {
      WidgetsBinding.instance.addPostFrameCallback((_) => removeNow());
    } else {
      removeNow();
    }
  }

  void cleanupEntry({bool deferHostCleanup = false}) {
    if (cleaned) return;
    cleaned = true;
    state?._onSessionCleaned();
    final defer = deferHostCleanup || _isInBuildPhase();
    _clearPendingDragStart();
    detachPendingPointerListener();
    _detachFallbackRouteListeners();
    _removeHistoryEntry(defer: defer);
    if (isSubmenu) {
      onCleanupHost(defer);
      return;
    }
    final previous = handoffClosingSession;
    handoffClosingSession = null;
    if (identical(_activeSession, this)) {
      if (previous != null && !previous.cleaned) {
        _activeSession = previous;
        if (defer) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            previous.state?._syncAnchorMorph();
          });
        } else {
          previous.state?._syncAnchorMorph();
        }
      } else {
        _activeSession = null;
        _clearAnchorMorph(defer: defer);
      }
    } else if (_activeSession == null) {
      _clearAnchorMorph(defer: defer);
    }
    onCleanupHost(defer);
  }

  void _clearAnchorMorph({required bool defer}) {
    if (!identical(activeAppMenuMorph.value.$1, triggerRenderObject)) {
      if (_activeSession == null ||
          !identical(_activeSession?.anchorHandle, anchorHandle)) {
        anchorHandle?.setMorphProgress(0.0);
      }
      return;
    }
    if (defer) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_activeSession == null &&
            identical(activeAppMenuMorph.value.$1, triggerRenderObject)) {
          activeAppMenuMorph.value = (null, 0.0);
          anchorHandle?.setMorphProgress(0.0);
        }
      });
    } else {
      activeAppMenuMorph.value = (null, 0.0);
      anchorHandle?.setMorphProgress(0.0);
    }
  }
}

class _AppMenu<T> extends StatefulWidget {
  const _AppMenu({
    super.key,
    required this.session,
    this.previousClosingSession,
    required this.items,
    required this.maxHeight,
    required this.anchor,
    this.openAnchor,
    this.parentAnchor,
    this.openContentScale = 1.0,
    required this.anchorRadius,
    required this.minWidth,
    required this.overlaySize,
    required this.layerLink,
    required this.resolveHostRenderBox,
    required this.dragPointer,
    required this.centerHorizontally,
    this.isSubmenu = false,
    this.openedByDwell = false,
    this.isParentClosing,
    this.onSubmenuReady,
    this.onMorphProgress,
    required this.onDismissed,
    required this.onEntryDisposeReady,
  });

  final _ActiveMenuSession session;
  final _ActiveMenuSession? previousClosingSession;
  final List<AppMenuItem<T>> items;
  final double maxHeight;
  final Rect anchor;
  final Rect? openAnchor;
  final Rect? parentAnchor;
  final double openContentScale;
  final double anchorRadius;
  final double minWidth;
  final Size overlaySize;
  final LayerLink? layerLink;
  final RenderBox? Function() resolveHostRenderBox;
  final int? dragPointer;
  final bool centerHorizontally;
  final bool isSubmenu;
  final bool openedByDwell;
  final bool Function()? isParentClosing;
  final VoidCallback? onSubmenuReady;
  final ValueNotifier<double>? onMorphProgress;
  final ValueChanged<T?> onDismissed;
  final void Function({bool deferHostCleanup}) onEntryDisposeReady;

  @override
  State<_AppMenu<T>> createState() => _AppMenuState<T>();
}

class _AppMenuState<T> extends State<_AppMenu<T>>
    with TickerProviderStateMixin {
  /// 高亮胶囊在菜单项间切换的果冻弹簧：高刚度快响应并保留利落回弹（ζ≈0.68）。
  static const SpringDescription _pillSpring = SpringDescription(
    mass: 1.0,
    stiffness: 1150.0,
    damping: 46.0,
  );

  /// 胶囊出现/隐去及纵向拉伸形变弹簧（ζ≈0.68）。
  static const SpringDescription _presenceSpring = SpringDescription(
    mass: 1.0,
    stiffness: 960.0,
    damping: 42.0,
  );

  /// 容器展开宽度弹簧：略先于高度舒展并带灵动微弹（ζ≈0.66，~325ms 收敛）。
  static const SpringDescription _widthSpring = SpringDescription(
    mass: 1.0,
    stiffness: 960.0,
    damping: 41.0,
  );

  /// 容器展开高度弹簧：带惯性跟进并保留统一微弹（ζ≈0.65，~345ms 收敛）。
  static const SpringDescription _heightSpring = SpringDescription(
    mass: 1.0,
    stiffness: 820.0,
    damping: 37.5,
  );

  static const Tolerance _morphTolerance = Tolerance(
    distance: 4e-3,
    velocity: 4e-2,
  );

  /// 容器收起弹簧：与展开同源的双轴容器形变逻辑，保留余速惯性与轻盈缓冲收敛（ζ≈0.91，~160ms 收敛）。
  static const SpringDescription _widthCloseSpring = SpringDescription(
    mass: 1.0,
    stiffness: 1650.0,
    damping: 74.0,
  );

  static const SpringDescription _heightCloseSpring = SpringDescription(
    mass: 1.0,
    stiffness: 1900.0,
    damping: 80.0,
  );

  static const Tolerance _closeMorphTolerance = Tolerance(
    distance: 8e-3,
    velocity: 1e-1,
  );

  /// 滑出菜单外松手后的整卡橡皮筋回弹弹簧。
  static const SpringDescription _rubberSpring = SpringDescription(
    mass: 1.0,
    stiffness: 880.0,
    damping: 50.0,
  );

  final GlobalKey _morphBoxKey = GlobalKey();
  final GlobalKey _cardHitKey = GlobalKey();
  final GlobalKey _menuStackKey = GlobalKey();
  final ScrollController _scrollController = ScrollController();
  final List<GlobalKey> _itemKeys = <GlobalKey>[];

  late final AnimationController _widthMorph = AnimationController.unbounded(
    vsync: this,
    value: 0.0,
  );
  late final AnimationController _heightMorph = AnimationController.unbounded(
    vsync: this,
    value: 0.0,
  );
  late final AnimationController _pillSlide = AnimationController.unbounded(
    vsync: this,
    value: 1.0,
  );
  late final AnimationController _pillPresence = AnimationController.unbounded(
    vsync: this,
    value: 0.0,
  );
  late final AnimationController _pillStretch = AnimationController.unbounded(
    vsync: this,
    value: 0.0,
  );
  late final AnimationController _pressLift = AnimationController.unbounded(
    vsync: this,
    value: 0.0,
  );
  late final AnimationController _rubberAnim = AnimationController.unbounded(
    vsync: this,
    value: 1.0,
  );
  late final Listenable _pillListenable = Listenable.merge(<Listenable>[
    _pillSlide,
    _pillPresence,
    _pillStretch,
  ]);
  late final Listenable _morphGeometryListenable = Listenable.merge(
    <Listenable>[_widthMorph, _heightMorph],
  );
  late final Listenable _cardMorphListenable = Listenable.merge(<Listenable>[
    _widthMorph,
    _heightMorph,
    _pressLift,
    _rubberOffset,
    _cleanedNotifier,
  ]);

  static const SpringDescription _pressReleaseSpring = SpringDescription(
    mass: 1.0,
    stiffness: 320.0,
    damping: 28.0,
  );

  static const double _submenuExtraWidth = 24.0;
  static const double _submenuRecedeScale = 0.04;
  static const double _submenuRecedeDim = 0.10;
  static const Duration _submenuDwellDuration = Duration(milliseconds: 380);

  Timer? _submenuDwellTimer;
  _ActiveMenuSession? _childSession;
  Widget? _childMenu;
  int? _coveredSubmenuIndex;
  double _coveredSubmenuTop = 0.0;
  bool _suppressPrimaryOutsideDismiss = false;
  late bool _openedByDwell = widget.openedByDwell;
  final ValueNotifier<double> _childMorphProgress = ValueNotifier<double>(0.0);
  late final Animation<double> _submenuArrowTurns = _heightMorph.drive(
    Tween<double>(begin: 0.0, end: 0.25),
  );

  /// 抵消子菜单宽度形变（`dx = finalLocalRect.left`）对首行右侧箭头与尾标产生的水平位移，
  /// 使右对齐子菜单展开/收起及弹簧过冲全程箭头水平锁死，仅原地旋转。
  double _computeSubmenuTrailingShiftX() {
    if (_closingWithParent) return 0.0;
    final target = _targetRect;
    if (target == null) return 0.0;
    final wxRect = math.max(0.0, _widthMorph.value);
    final activeAnchor = _closing
        ? widget.anchor
        : (widget.openAnchor ?? widget.anchor);
    final baseWidth = lerpDouble(activeAnchor.width, target.width, wxRect)!;
    final rawAvg = ((_widthMorph.value + _heightMorph.value) * 0.5).clamp(
      0.0,
      1.0,
    );
    final openScale = _closing
        ? 1.0
        : (lerpDouble(widget.openContentScale, 1.0, rawAvg) ?? 1.0);
    return baseWidth / math.max(0.1, openScale) - target.width;
  }

  bool get _hasOpenChild =>
      _childSession != null &&
      !_childSession!.closing &&
      !_childSession!.cleaned;

  List<Rect> _itemRects = const <Rect>[];
  Size _menuSize = Size.zero;
  Rect? _targetRect;
  bool _openUp = false;
  double _alignX = -1.0;
  bool _isScrollable = false;
  bool _needsMeasure = true;
  final ValueNotifier<int?> _highlightedIndex = ValueNotifier<int?>(null);

  double _closePeakMorph = 1.0;

  double get _rawMorphProgress =>
      ((_widthMorph.value + _heightMorph.value) * 0.5).clamp(0.0, 1.0);

  double _effectiveFadeMorph() {
    final raw = _rawMorphProgress;
    if (!_closing) return raw;
    if (raw < _closePeakMorph) {
      _closePeakMorph = raw;
    }
    return _closePeakMorph;
  }

  void _syncAnchorMorph() {
    if (widget.isSubmenu) {
      widget.onMorphProgress?.value = _rawMorphProgress;
      return;
    }
    if (!mounted || !identical(_activeSession, widget.session)) return;
    final progress = _effectiveFadeMorph();
    activeAppMenuMorph.value = (widget.session.triggerRenderObject, progress);
    widget.session.anchorHandle?.setMorphProgress(progress);
  }

  final ValueNotifier<bool> _cleanedNotifier = ValueNotifier<bool>(false);

  void _onSessionCleaned() {
    if (_disposed) return;
    _widthMorph.stop();
    _heightMorph.stop();
    _pressLift.stop();
    _rubberAnim.stop();
    if (!_cleanedNotifier.value) {
      _cleanedNotifier.value = true;
    }
  }

  int? _activePointer;
  int? _handoffPointer;
  Offset? _handoffPosition;
  bool _suppressInitialHoverHaptic = false;
  bool _suppressNextTileTap = false;
  int? _hoveredIndex;
  int? _pressedScrollableIndex;
  bool _committed = false;
  bool _closing = false;
  bool _closingWithParent = false;
  bool _disposed = false;
  _ActiveMenuSession? _pendingPreviousClosing;
  double _pressLiftTarget = 0.0;

  Rect _pillFrom = Rect.zero;
  Rect _pillTo = Rect.zero;
  Offset _rubberFrom = Offset.zero;
  Offset _rubberTarget = Offset.zero;
  final ValueNotifier<Offset> _rubberOffset = ValueNotifier<Offset>(
    Offset.zero,
  );

  bool _globalRouterAttached = false;
  bool _tickersEnabled = true;

  @override
  void initState() {
    super.initState();
    widget.session.state = this;
    widget.session.detachPendingPointerListener();
    _syncKeys();
    _rubberAnim.addListener(_syncRubberOffset);
    _morphGeometryListenable.addListener(_syncAnchorMorph);

    if (widget.session.closing ||
        widget.session.cleaned ||
        widget.session.scope?.isActive == false) {
      _closing = true;
      _committed = true;
      if (widget.dragPointer != null) {
        widget.session.anchorHandle?.clearPendingDrag(
          pointer: widget.dragPointer,
        );
      }
      if (widget.dragPointer != null &&
          activeTactileDragStart?.$1 == widget.dragPointer) {
        activeTactileDragStart = null;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_disposed && mounted) {
          widget.onEntryDisposeReady();
        }
      });
      return;
    }

    _attachGlobalPointerRouter();

    if (widget.dragPointer != null && !widget.session.dragPointerEnded) {
      _handoffPointer = widget.dragPointer;
      _activePointer = widget.dragPointer;
      final handoff = widget.session.anchorHandle?.takePendingDrag(
        widget.dragPointer,
      );
      if (handoff != null) {
        _handoffPosition = handoff.globalPosition;
      } else if (activeTactileDragStart?.$1 == widget.dragPointer) {
        _handoffPosition = activeTactileDragStart!.$2;
        activeTactileDragStart = null;
      } else {
        final hostBox = widget.resolveHostRenderBox();
        _handoffPosition =
            hostBox != null && hostBox.attached && hostBox.hasSize
            ? hostBox.localToGlobal(widget.anchor.center)
            : widget.anchor.center;
      }
      _suppressInitialHoverHaptic = true;
      // 长按触发瞬间统一下发唯一一次轻触震动，避免后续初次落入菜单项再重复震动。
      _hapticTick();
      _setPressLift(1.0);
    } else if (widget.dragPointer != null) {
      widget.session.anchorHandle?.clearPendingDrag(
        pointer: widget.dragPointer,
      );
      if (activeTactileDragStart?.$1 == widget.dragPointer) {
        activeTactileDragStart = null;
      }
    }

    _pendingPreviousClosing = widget.previousClosingSession;
    if (_pendingPreviousClosing == null) {
      _startOpenSprings(0.0, 0.0, 0.0, 0.0);
    }
  }

  void _startOpenSprings(
    double fromWidth,
    double widthVelocity,
    double fromHeight,
    double heightVelocity,
  ) {
    unawaited(
      _widthMorph
          .animateWith(
            SpringSimulation(
              _widthSpring,
              fromWidth,
              1.0,
              widthVelocity,
              tolerance: _morphTolerance,
            ),
          )
          .whenComplete(() {
            if (mounted &&
                !_closing &&
                !_committed &&
                (_widthMorph.value - 1.0).abs() < 0.02) {
              _widthMorph.value = 1.0;
            }
          }),
    );
    unawaited(
      _heightMorph
          .animateWith(
            SpringSimulation(
              _heightSpring,
              fromHeight,
              1.0,
              heightVelocity,
              tolerance: _morphTolerance,
            ),
          )
          .whenComplete(() {
            if (mounted &&
                !_closing &&
                !_committed &&
                (_heightMorph.value - 1.0).abs() < 0.02) {
              _heightMorph.value = 1.0;
            }
          }),
    );
  }

  void _attachGlobalPointerRouter() {
    if (_globalRouterAttached) return;
    _globalRouterAttached = true;
    GestureBinding.instance.pointerRouter.addGlobalRoute(_handleGlobalPointer);
  }

  void _detachGlobalPointerRouter() {
    if (!_globalRouterAttached) return;
    _globalRouterAttached = false;
    GestureBinding.instance.pointerRouter.removeGlobalRoute(
      _handleGlobalPointer,
    );
  }

  void _handleGlobalPointer(PointerEvent event) {
    if (!mounted) return;

    // 处理从触发按钮"按住不放下滑进入菜单"的接管手指。
    if (_handoffPointer != null && event.pointer == _handoffPointer) {
      if (event is PointerMoveEvent) {
        _handoffPosition = event.position;
        if (_targetRect == null || _itemRects.length != widget.items.length) {
          _measure();
        }
        _onPointerMove(event);
      } else if (event is PointerUpEvent) {
        _handoffPointer = null;
        _handoffPosition = null;
        if (_targetRect == null || _itemRects.length != widget.items.length) {
          _measure();
        }
        _onPointerUp(event);
      } else if (event is PointerCancelEvent) {
        _handoffPointer = null;
        _handoffPosition = null;
        _onPointerCancel(event);
      }
      return;
    }

    // 放行 Dock 栏命中后，仍需在全局指针入口同步收起菜单；非 Dock 外部区域则由底层
    // 选择性遮罩拦截并触发收起，不向底层课表/按钮穿透。
    if (event is PointerDownEvent && !widget.session.closing && !_committed) {
      if (_hasOpenChild || _suppressPrimaryOutsideDismiss) {
        // 子级菜单打开时，点外部区域只收起子级菜单、保留父级菜单；点 Dock 切页则级联收起。
        if (_isDockHit(event.position)) {
          widget.session.dismiss();
        }
        return;
      }
      if (_activePointer != null || _isInsideVisualCard(event.position)) {
        return;
      }
      widget.session.dismiss();
    }
  }

  bool _isInsideVisualCard(Offset globalPosition) {
    if (_targetRect == null) return false;
    final morphRo = _morphBoxKey.currentContext?.findRenderObject();
    if (morphRo is RenderMenuMorphBox && morphRo.attached && morphRo.hasSize) {
      return morphRo.containsGlobalPosition(globalPosition);
    }
    final ro = _cardHitKey.currentContext?.findRenderObject();
    if (ro is! RenderBox || !ro.attached || !ro.hasSize) {
      return false;
    }
    final local = ro.globalToLocal(globalPosition);
    return ro.paintBounds.contains(local);
  }

  void _syncRubberOffset() {
    _rubberOffset.value =
        Offset.lerp(_rubberFrom, _rubberTarget, _rubberAnim.value) ??
        _rubberTarget;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _needsMeasure = true;
    final tickersEnabled = TickerMode.valuesOf(context).enabled;
    _tickersEnabled = tickersEnabled;
    if (widget.session.scope == null && !widget.session.closing) {
      if (!isRouteActiveForAppMenu(widget.session.modalRoute)) {
        Future<void>.microtask(() {
          if (!_disposed && mounted && !widget.session.closing) {
            widget.session.dismiss();
          }
        });
      }
    }
    if (!tickersEnabled && (_closing || widget.session.closing)) {
      _pendingPreviousClosing?.cleanupEntry(deferHostCleanup: true);
      _pendingPreviousClosing = null;
      _widthMorph.stop();
      _heightMorph.stop();
      _pressLift.stop();
      _rubberAnim.stop();
      Future<void>.microtask(() {
        if (!_disposed && mounted && !_tickersEnabled) {
          widget.onEntryDisposeReady();
        }
      });
    }
  }

  @override
  void didUpdateWidget(_AppMenu<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.items.length != widget.items.length) {
      _syncKeys();
      _itemRects = const <Rect>[];
      _targetRect = null;
      _needsMeasure = true;
      if (_hoveredIndex != null && _hoveredIndex! >= widget.items.length) {
        _hoveredIndex = null;
        _highlightedIndex.value = null;
        _hidePill();
      }
      if (_pressedScrollableIndex != null &&
          _pressedScrollableIndex! >= widget.items.length) {
        _pressedScrollableIndex = null;
        _highlightedIndex.value = null;
      }
    } else if (oldWidget.items != widget.items ||
        oldWidget.maxHeight != widget.maxHeight ||
        oldWidget.minWidth != widget.minWidth ||
        oldWidget.overlaySize != widget.overlaySize ||
        oldWidget.centerHorizontally != widget.centerHorizontally) {
      _targetRect = null;
      _needsMeasure = true;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _pendingPreviousClosing?.cleanupEntry(deferHostCleanup: true);
    _pendingPreviousClosing = null;
    _detachGlobalPointerRouter();
    widget.session.detachPendingPointerListener();
    widget.session._detachFallbackRouteListeners();
    if (!_committed && !widget.session.closing) {
      widget.onDismissed(null);
    }
    _morphGeometryListenable.removeListener(_syncAnchorMorph);
    _childSession?.cleanupEntry(deferHostCleanup: true);
    _childSession = null;
    if (!widget.isSubmenu) {
      final triggerRo = widget.session.triggerRenderObject;
      final canClearMorph =
          identical(_activeSession, widget.session) ||
          identical(_activeSession?.state, this) ||
          _activeSession == null;
      if (canClearMorph && identical(activeAppMenuMorph.value.$1, triggerRo)) {
        if (_isInBuildPhase()) {
          Future<void>.microtask(() {
            if ((identical(_activeSession, widget.session) ||
                    _activeSession == null) &&
                identical(activeAppMenuMorph.value.$1, triggerRo)) {
              activeAppMenuMorph.value = (null, 0.0);
              widget.session.anchorHandle?.setMorphProgress(0.0);
            }
          });
        } else {
          activeAppMenuMorph.value = (null, 0.0);
          widget.session.anchorHandle?.setMorphProgress(0.0);
        }
      }
      if (identical(_activeSession?.state, this)) {
        _activeSession?.state = null;
        _activeSession = null;
      }
    }
    if (identical(widget.session.state, this)) {
      widget.session.state = null;
    }
    _rubberAnim.removeListener(_syncRubberOffset);
    _submenuDwellTimer?.cancel();
    _cleanedNotifier.dispose();
    _highlightedIndex.dispose();
    _childMorphProgress.dispose();
    _rubberOffset.dispose();
    _scrollController.dispose();
    _widthMorph.dispose();
    _heightMorph.dispose();
    _pillSlide.dispose();
    _pillPresence.dispose();
    _pillStretch.dispose();
    _pressLift.dispose();
    _rubberAnim.dispose();
    super.dispose();
  }

  void _syncKeys() {
    _itemKeys
      ..clear()
      ..addAll(<GlobalKey>[
        for (var i = 0; i < widget.items.length; i++)
          GlobalKey(debugLabel: 'menu-item-$i'),
      ]);
  }

  void _pushSubmenu(int index, AppMenuItem<T> item, {int? dwellPointer}) {
    if (_committed || _closing || !mounted || _hasOpenChild) return;
    final target = _targetRect;
    if (target == null || index < 0 || index >= _itemRects.length) return;
    final scrollY = _scrollController.hasClients
        ? _scrollController.offset
        : 0.0;
    final rowRect = _itemRects[index];
    final rowTopInCard = rowRect.top - scrollY;
    final restAnchorRect = Rect.fromLTWH(
      target.left,
      math.max(8.0, target.top + rowTopInCard - 4.0),
      target.width,
      rowRect.height + 8.0,
    );
    final rowChildLocal = Rect.fromLTWH(
      0.0,
      rowTopInCard - 4.0,
      target.width,
      rowRect.height + 8.0,
    );
    final morphRo = _morphBoxKey.currentContext?.findRenderObject();
    final visualStart = morphRo is RenderMenuMorphBox
        ? morphRo.visualChildRectInHost(rowChildLocal)
        : (rect: restAnchorRect, scale: 1.0);

    _submenuDwellTimer?.cancel();
    _hoveredIndex = null;
    _pressedScrollableIndex = null;
    _highlightedIndex.value = null;
    _hidePill();

    final childItems = <AppMenuItem<T>>[
      item,
      AppMenuItem<T>.divider(),
      ...item.children!,
    ];
    final childKey = GlobalKey<_AppMenuState<T>>();
    late final _ActiveMenuSession childSession;
    childSession = _ActiveMenuSession(
      triggerRenderObject: null,
      scope: widget.session.scope,
      dockRegions: widget.session.dockRegions,
      modalRoute: widget.session.modalRoute,
      isSubmenu: true,
      pendingDragPointer: dwellPointer,
      onCleanupHost: (bool defer) {
        void clearChild() {
          if (_disposed || !mounted) return;
          if (!identical(_childSession, childSession)) return;
          _childMorphProgress.value = 0.0;
          setState(() {
            _childSession = null;
            _childMenu = null;
            _coveredSubmenuIndex = null;
          });
        }

        if (defer) {
          WidgetsBinding.instance.addPostFrameCallback((_) => clearChild());
        } else {
          clearChild();
        }
      },
      onRequestClose:
          ({
            Object? result,
            bool immediate = false,
            bool deferHostCleanup = false,
          }) {
            if (result == null) {
              _suppressPrimaryOutsideDismiss = true;
              Future<void>.microtask(() {
                _suppressPrimaryOutsideDismiss = false;
              });
            }
            final state = childKey.currentState;
            if (state != null) {
              state.closeWithResult(
                result as T?,
                immediate: immediate,
                deferHostCleanup: deferHostCleanup,
              );
            } else {
              if (result != null && !widget.session.closing) {
                widget.session.dismiss(result: result);
              }
              childSession.cleanupEntry(deferHostCleanup: deferHostCleanup);
            }
          },
    );

    final childWidget = _AppMenu<T>(
      key: childKey,
      session: childSession,
      items: childItems,
      maxHeight: widget.maxHeight,
      anchor: restAnchorRect,
      openAnchor: visualStart.rect,
      parentAnchor: widget.anchor,
      openContentScale: visualStart.scale,
      anchorRadius: 20.0,
      minWidth: target.width + _submenuExtraWidth,
      overlaySize: widget.overlaySize,
      layerLink: widget.layerLink,
      resolveHostRenderBox: widget.resolveHostRenderBox,
      dragPointer: dwellPointer,
      centerHorizontally: false,
      isSubmenu: true,
      openedByDwell: dwellPointer != null,
      isParentClosing: () => _closing || widget.session.closing,
      onSubmenuReady: () {
        if (_disposed || !mounted) return;
        if (!identical(_childSession, childSession)) return;
        if (_coveredSubmenuIndex != index) {
          setState(() {
            _coveredSubmenuIndex = index;
          });
        }
      },
      onMorphProgress: _childMorphProgress,
      onDismissed: (T? picked) {
        if (picked != null && !widget.session.closing) {
          widget.session.dismiss(result: picked);
        }
      },
      onEntryDisposeReady: ({bool deferHostCleanup = false}) {
        childSession.cleanupEntry(deferHostCleanup: deferHostCleanup);
      },
    );

    childSession.attach();
    setState(() {
      _childSession = childSession;
      _childMenu = childWidget;
      _coveredSubmenuTop = rowTopInCard;
    });
  }

  Rect _computeTargetRect(Size menuSize) {
    const margin = 8.0;
    final screen = widget.overlaySize;
    final maxX = math.max(margin, screen.width - menuSize.width - margin);
    final double x;
    if (widget.centerHorizontally) {
      x = (widget.anchor.center.dx - menuSize.width * 0.5).clamp(margin, maxX);
      final focalRatio =
          ((widget.anchor.center.dx - x) / math.max(1.0, menuSize.width)).clamp(
            0.0,
            1.0,
          );
      _alignX = focalRatio * 2.0 - 1.0;
    } else {
      final alignRight = widget.anchor.center.dx > screen.width * 0.5;
      _alignX = alignRight ? 1.0 : -1.0;
      x =
          (alignRight
                  ? widget.anchor.right - menuSize.width
                  : widget.anchor.left)
              .clamp(margin, maxX);
    }

    // 原位覆合生长：卡片与触发按钮角点对齐并原地长出，而非孤立悬在下方。
    var y = widget.anchor.top;
    var openUp = false;
    if (y + menuSize.height > screen.height - margin) {
      final above = widget.anchor.bottom - menuSize.height;
      if (above >= margin) {
        y = above;
        openUp = true;
      } else {
        y = math.max(margin, screen.height - menuSize.height - margin);
      }
    }
    _openUp = openUp;
    return Offset(x, y) & menuSize;
  }

  void _measure() {
    if (!mounted || widget.session.cleaned) return;
    final closing = _closing || _committed || widget.session.closing;
    if (closing && _targetRect != null) return;
    final stackBox = _menuStackKey.currentContext?.findRenderObject();
    if (stackBox is! RenderBox || !stackBox.hasSize) {
      if (_targetRect == null && mounted) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
      }
      return;
    }
    final rects = <Rect>[];
    for (final key in _itemKeys) {
      final itemRender = key.currentContext?.findRenderObject();
      if (itemRender is! RenderBox || !itemRender.hasSize) {
        if (_targetRect == null && mounted) {
          WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
        }
        return;
      }
      rects.add(
        itemRender.localToGlobal(Offset.zero, ancestor: stackBox) &
            itemRender.size,
      );
    }
    final scrollable =
        _scrollController.hasClients &&
        _scrollController.position.maxScrollExtent > 1.0;

    final clampedSize = Size(
      stackBox.size.width.clamp(0.0, widget.overlaySize.width - 16.0),
      stackBox.size.height.clamp(0.0, widget.maxHeight),
    );
    final computedTarget = _computeTargetRect(clampedSize);
    final targetChanged =
        _targetRect == null ||
        (_targetRect!.left - computedTarget.left).abs() > 0.5 ||
        (_targetRect!.top - computedTarget.top).abs() > 0.5 ||
        (_targetRect!.width - computedTarget.width).abs() > 0.5 ||
        (_targetRect!.height - computedTarget.height).abs() > 0.5;

    final sizeChanged =
        (clampedSize.width - _menuSize.width).abs() > 0.5 ||
        (clampedSize.height - _menuSize.height).abs() > 0.5;
    if (!sizeChanged &&
        !targetChanged &&
        scrollable == _isScrollable &&
        _sameRects(rects, _itemRects)) {
      return;
    }
    final firstReady = _targetRect == null;
    final needRebuildForLayout =
        firstReady || targetChanged || scrollable != _isScrollable;
    if (firstReady && !closing) {
      _needsMeasure = true;
    }
    _menuSize = clampedSize;
    _targetRect = computedTarget;
    _itemRects = rects;
    _isScrollable = scrollable;
    if (firstReady && !closing) {
      widget.onSubmenuReady?.call();
    }
    if (_pendingPreviousClosing != null) {
      final prev = _pendingPreviousClosing;
      _pendingPreviousClosing = null;
      widget.session.handoffClosingSession = null;
      var initW = 0.0;
      var initWV = 0.0;
      var initH = 0.0;
      var initHV = 0.0;
      final prevState = prev?.state;
      if (prevState != null &&
          prevState.mounted &&
          prevState._targetRect != null) {
        initW = prevState._widthMorph.value;
        initWV = prevState._widthMorph.velocity;
        initH = prevState._heightMorph.value;
        initHV = prevState._heightMorph.velocity;
      }
      prev?.cleanupEntry();
      _startOpenSprings(initW, initWV, initH, initHV);
      _syncAnchorMorph();
    }
    final hovered = _hoveredIndex;
    if (!closing &&
        hovered != null &&
        hovered >= 0 &&
        hovered < _itemRects.length) {
      final updatedTarget = _itemRects[hovered];
      if (_pillTo != updatedTarget) {
        _pillTo = updatedTarget;
        if (!_pillSlide.isAnimating) {
          _pillFrom = updatedTarget;
        }
      }
    }
    var hoverInitialized = false;
    if (!closing &&
        _handoffPointer != null &&
        _hoveredIndex == null &&
        !_isScrollable &&
        _handoffPosition != null) {
      final local = _toMenuLocal(_handoffPosition!, useVisualTransform: false);
      final initialHit = local != null ? _hitSelectableIndex(local) : null;
      if (initialHit != null) {
        _suppressInitialHoverHaptic = false;
        _hoveredIndex = initialHit;
        _highlightedIndex.value = initialHit;
        _showPillAt(_itemRects[initialHit], immediate: true);
        hoverInitialized = true;
      }
    }
    if (needRebuildForLayout && mounted) {
      setState(() {});
    } else if (hoverInitialized && _isScrollable) {
      _highlightedIndex.value = _hoveredIndex;
    }
  }

  static bool _sameRects(List<Rect> a, List<Rect> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if ((a[i].left - b[i].left).abs() > 0.5 ||
          (a[i].top - b[i].top).abs() > 0.5 ||
          (a[i].width - b[i].width).abs() > 0.5 ||
          (a[i].height - b[i].height).abs() > 0.5) {
        return false;
      }
    }
    return true;
  }

  Rect get _currentPillRect {
    final t = _pillSlide.value;
    if (_pillFrom.isEmpty) return _pillTo;
    return Rect.lerp(_pillFrom, _pillTo, t) ?? _pillTo;
  }

  void _showPillAt(Rect target, {required bool immediate}) {
    if (immediate) {
      _pillSlide.stop();
      _pillSlide.value = 1.0;
      _pillFrom = target;
      _pillTo = target;
    } else {
      final current = _currentPillRect;
      final travel = (target.center.dy - current.center.dy).abs();
      _pillFrom = current;
      _pillTo = target;
      _pillSlide.animateWith(SpringSimulation(_pillSpring, 0.0, 1.0, 0.0));
      final stretchPeak = (travel / 52.0).clamp(0.0, 1.0);
      if (stretchPeak > 0.05) {
        _pillStretch.animateWith(
          SpringSimulation(_presenceSpring, stretchPeak, 0.0, 0.0),
        );
      }
    }
    _pillPresence.animateWith(
      SpringSimulation(_presenceSpring, _pillPresence.value, 1.0, 0.0),
    );
  }

  void _hidePill({bool fast = false}) {
    if (_pillPresence.value <= 0.001 && !_pillPresence.isAnimating) return;
    if (fast) {
      _pillPresence.animateTo(
        0.0,
        duration: const Duration(milliseconds: 55),
        curve: Curves.easeOut,
      );
      return;
    }
    _pillPresence.animateWith(
      SpringSimulation(_presenceSpring, _pillPresence.value, 0.0, 0.0),
    );
  }

  void _setPressLift(double target) {
    final alreadyAtTarget =
        !_pressLift.isAnimating && (target - _pressLift.value).abs() < 0.005;
    final alreadyHeadingToTarget =
        _pressLift.isAnimating && (_pressLiftTarget - target).abs() < 0.001;
    if (alreadyAtTarget || alreadyHeadingToTarget) return;
    _pressLiftTarget = target;
    if ((target - _pressLift.value).abs() < 0.005) {
      _pressLift.stop();
      _pressLift.value = target;
      return;
    }
    final spring = target < _pressLift.value
        ? _pressReleaseSpring
        : _presenceSpring;
    _pressLift.animateWith(
      SpringSimulation(spring, _pressLift.value, target, 0.0),
    );
  }

  void _setRubberDirect(Offset offset) {
    _rubberAnim.stop();
    _rubberOffset.value = offset;
  }

  void _springRubberHome() {
    final current = _rubberOffset.value;
    if (current.distance < 0.1) {
      _setRubberDirect(Offset.zero);
      return;
    }
    _rubberFrom = current;
    _rubberTarget = Offset.zero;
    _rubberAnim.animateWith(SpringSimulation(_rubberSpring, 0.0, 1.0, 0.0));
  }

  void _hapticTick() {
    if (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS) {
      unawaited(HapticFeedback.selectionClick());
    }
  }

  Offset? _toMenuLocal(
    Offset globalPosition, {
    bool useVisualTransform = true,
  }) {
    final target = _targetRect;
    if (target == null) return null;
    final scrollY = _scrollController.hasClients
        ? _scrollController.offset
        : 0.0;
    if (useVisualTransform) {
      final morphRo = _morphBoxKey.currentContext?.findRenderObject();
      if (morphRo is RenderMenuMorphBox &&
          morphRo.attached &&
          morphRo.hasSize) {
        final childLocal = morphRo.globalToChildLocal(globalPosition);
        if (childLocal != null) {
          return childLocal + Offset(0, scrollY);
        }
      }
    }
    // 长按交接初帧期间按未缩放的目标菜单坐标映射，避免静止/微抖动手指误命中下方菜单项后再滑回上方。
    final hostBox = widget.resolveHostRenderBox();
    final inHost = hostBox != null && hostBox.attached && hostBox.hasSize
        ? hostBox.globalToLocal(globalPosition)
        : globalPosition;
    return inHost - target.topLeft - _rubberOffset.value + Offset(0, scrollY);
  }

  int? _nearestSelectable(int around, {required bool preferAbove}) {
    if (preferAbove) {
      for (var i = around - 1; i >= 0; i--) {
        if (!widget.items[i].isDivider && widget.items[i].enabled) return i;
      }
      for (var i = around + 1; i < widget.items.length; i++) {
        if (!widget.items[i].isDivider && widget.items[i].enabled) return i;
      }
    } else {
      for (var i = around + 1; i < widget.items.length; i++) {
        if (!widget.items[i].isDivider && widget.items[i].enabled) return i;
      }
      for (var i = around - 1; i >= 0; i--) {
        if (!widget.items[i].isDivider && widget.items[i].enabled) return i;
      }
    }
    return null;
  }

  int? _hitSelectableIndex(Offset local) {
    if (_menuSize.isEmpty || _itemRects.length != widget.items.length) {
      return null;
    }
    if (local.dx < 0 ||
        local.dx > _menuSize.width ||
        local.dy < 0 ||
        local.dy > _menuSize.height) {
      return null;
    }
    for (var i = 0; i < _itemRects.length; i++) {
      final rect = _itemRects[i];
      if (!rect.contains(local)) continue;
      final item = widget.items[i];
      if (item.isDivider) {
        // 跨分割线时按纵坐标中线无缝吸附上方或下方菜单项，滑动胶囊不闪烁、不中断。
        return _nearestSelectable(i, preferAbove: local.dy < rect.center.dy);
      }
      if (!item.enabled) return null;
      return i;
    }
    return null;
  }

  static double _rubberDelta(double delta, double maxPull) {
    if (delta == 0) return 0;
    return delta.sign * maxPull * (1.0 - math.exp(-delta.abs() / 48.0));
  }

  void _updateHoverState(int? nextIndex, {required bool hapticOnSwitch}) {
    if (nextIndex == _hoveredIndex) return;
    _submenuDwellTimer?.cancel();
    final wasNull = _hoveredIndex == null;
    _hoveredIndex = nextIndex;
    if (nextIndex != 0) {
      _openedByDwell = false;
    }
    if (!_isScrollable) {
      _highlightedIndex.value = nextIndex;
    }
    if (nextIndex != null) {
      final shouldHaptic = hapticOnSwitch && !_suppressInitialHoverHaptic;
      _suppressInitialHoverHaptic = false;
      if (shouldHaptic) _hapticTick();
      _showPillAt(_itemRects[nextIndex], immediate: wasNull);
      final pointer = _activePointer;
      final item = widget.items[nextIndex];
      if (!widget.isSubmenu &&
          pointer != null &&
          item.isSubmenu &&
          !_hasOpenChild) {
        _submenuDwellTimer = Timer(_submenuDwellDuration, () {
          if (_disposed ||
              !mounted ||
              _committed ||
              _closing ||
              _activePointer != pointer ||
              _hoveredIndex != nextIndex ||
              _hasOpenChild) {
            return;
          }
          _activePointer = null;
          _handoffPointer = null;
          _handoffPosition = null;
          _setPressLift(0.0);
          _springRubberHome();
          _pushSubmenu(nextIndex, item, dwellPointer: pointer);
        });
      }
    } else {
      _hidePill();
    }
  }

  void _commitSelection(int index) {
    if (_committed || !mounted || index < 0 || index >= widget.items.length) {
      return;
    }
    final item = widget.items[index];
    if (item.isDivider || !item.enabled) return;
    if (widget.isSubmenu && index == 0) {
      // 长按停留刚把二级菜单展开就立刻在标题上松手：保持展开，不要瞬间又收起，同时清掉按压残留选中框。
      if (_openedByDwell) {
        _openedByDwell = false;
        _updateHoverState(null, hapticOnSwitch: false);
        return;
      }
      widget.session.dismiss();
      return;
    }
    if (item.isSubmenu) {
      _pushSubmenu(index, item);
      return;
    }
    _committed = true;
    widget.session.dismiss(result: item.value);
  }

  void closeWithResult(
    T? picked, {
    bool immediate = false,
    bool deferHostCleanup = false,
  }) {
    final defer = deferHostCleanup || _isInBuildPhase();
    final child = _childSession;
    if (child != null && !child.closing) {
      child.dismiss(immediate: immediate, deferHostCleanup: defer);
    }
    if (!mounted) {
      widget.onDismissed(picked);
      widget.onEntryDisposeReady(deferHostCleanup: defer);
      return;
    }
    if (_closing) {
      widget.onDismissed(picked);
      return;
    }
    _closePeakMorph = _rawMorphProgress;
    _closing = true;
    _closingWithParent =
        widget.isSubmenu &&
        (picked != null || (widget.isParentClosing?.call() ?? false));
    _submenuDwellTimer?.cancel();
    _committed = true;
    _activePointer = null;
    _handoffPointer = null;
    _handoffPosition = null;
    _hoveredIndex = null;
    _pressedScrollableIndex = null;
    _highlightedIndex.value = null;
    _detachGlobalPointerRouter();
    widget.onDismissed(picked);

    final hasStarted =
        _targetRect != null &&
        (_widthMorph.value.abs() > 0.001 || _heightMorph.value.abs() > 0.001);
    if (immediate || !hasStarted || !_tickersEnabled) {
      _pendingPreviousClosing?.cleanupEntry(deferHostCleanup: defer);
      _pendingPreviousClosing = null;
      _pillPresence.stop();
      if (!defer) {
        _pillPresence.value = 0.0;
      }
      _widthMorph.stop();
      _heightMorph.stop();
      _pressLift.stop();
      _rubberAnim.stop();
      widget.onEntryDisposeReady(deferHostCleanup: defer);
      return;
    }

    _hidePill(fast: true);
    _setPressLift(0.0);
    _springRubberHome();

    final widthFuture = _widthMorph.animateWith(
      SpringSimulation(
        _widthCloseSpring,
        _widthMorph.value,
        0.0,
        _widthMorph.velocity,
        tolerance: _closeMorphTolerance,
      ),
    );
    final heightFuture = _heightMorph.animateWith(
      SpringSimulation(
        _heightCloseSpring,
        _heightMorph.value,
        0.0,
        _heightMorph.velocity,
        tolerance: _closeMorphTolerance,
      ),
    );

    var remaining = 2;
    void onClosePartFinished() {
      remaining--;
      if (remaining == 0 && !_disposed && mounted) {
        widget.onEntryDisposeReady();
      }
    }

    widthFuture.whenCompleteOrCancel(onClosePartFinished);
    heightFuture.whenCompleteOrCancel(onClosePartFinished);
  }

  void _onPointerDown(PointerDownEvent event) {
    if (_committed) return;
    if (event.kind == PointerDeviceKind.mouse &&
        (event.buttons & kPrimaryButton == 0)) {
      return;
    }
    _measure();
    final local = _toMenuLocal(event.position);
    if (local == null) return;

    _activePointer = event.pointer;
    _setPressLift(1.0);
    if (_isScrollable || _itemRects.length != widget.items.length) return;
    final hit = _hitSelectableIndex(local);
    _setRubberDirect(Offset.zero);
    _updateHoverState(hit, hapticOnSwitch: hit != null);
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (_activePointer != event.pointer || _committed || _isScrollable) return;
    final local = _toMenuLocal(
      event.position,
      useVisualTransform: _handoffPointer != event.pointer,
    );
    if (local == null || _menuSize.isEmpty) return;

    final inside =
        local.dx >= 0 &&
        local.dx <= _menuSize.width &&
        local.dy >= 0 &&
        local.dy <= _menuSize.height;

    if (inside) {
      _setRubberDirect(Offset.zero);
      _setPressLift(1.0);
      final hit = _hitSelectableIndex(local);
      final isTouch =
          event.kind == PointerDeviceKind.touch ||
          event.kind == PointerDeviceKind.stylus;
      _updateHoverState(hit, hapticOnSwitch: isTouch && hit != null);
      return;
    }

    // 从触发按钮按住下拉/上拉进入菜单途中，手指仍在按钮与菜单之间的缝隙时先不施加上拉橡皮筋，保持展开稳定。
    final inAnchorGap = _openUp
        ? local.dy > _menuSize.height && local.dy <= _menuSize.height + 24
        : local.dy < 0 && local.dy >= -24;
    if (_handoffPointer == event.pointer &&
        _hoveredIndex == null &&
        inAnchorGap &&
        local.dx >= -14 &&
        local.dx <= _menuSize.width + 14) {
      return;
    }

    // 滑出菜单边界：取消任何候选高亮（松手也不选不关），并对整卡施加微橡皮筋张力跟随动效。
    _updateHoverState(null, hapticOnSwitch: false);
    final ox = local.dx < 0
        ? local.dx
        : (local.dx > _menuSize.width ? local.dx - _menuSize.width : 0.0);
    final oy = local.dy < 0
        ? local.dy
        : (local.dy > _menuSize.height ? local.dy - _menuSize.height : 0.0);
    _setRubberDirect(Offset(_rubberDelta(ox, 8.0), _rubberDelta(oy, 10.0)));
    // 移出菜单范围后仍保持按住放大态，松手时再统一回弹。
    _setPressLift(1.0);
  }

  void _onPointerUp(PointerUpEvent event) {
    if (_activePointer != event.pointer) return;
    _submenuDwellTimer?.cancel();
    _activePointer = null;
    final picked = _hoveredIndex;
    _springRubberHome();
    _setPressLift(0.0);
    if (_isScrollable) return;
    if (picked != null) {
      _suppressNextTileTap = true;
      Future<void>.microtask(() => _suppressNextTileTap = false);
      _commitSelection(picked);
      return;
    }
    // 在菜单外部或从触发按钮按住没滑到任何菜单项就松手：保持菜单打开，弹性复位。
    _updateHoverState(null, hapticOnSwitch: false);
  }

  void _onPointerCancel(PointerCancelEvent event) {
    if (_activePointer != event.pointer) return;
    _submenuDwellTimer?.cancel();
    _activePointer = null;
    _springRubberHome();
    _setPressLift(0.0);
    _updateHoverState(null, hapticOnSwitch: false);
  }

  void _onMouseHover(PointerEvent event) {
    if (_activePointer != null || _isScrollable || _committed) return;
    if (_targetRect == null || _itemRects.length != widget.items.length) {
      _measure();
    }
    if (_isScrollable || _itemRects.length != widget.items.length) return;
    final local = _toMenuLocal(event.position);
    if (local == null) return;
    _updateHoverState(_hitSelectableIndex(local), hapticOnSwitch: false);
  }

  bool _isDockHit(Offset globalPosition) =>
      widget.session.dockRegions?.hitTest(
        globalPosition,
        route: widget.session.modalRoute,
      ) ??
      false;

  bool _isClosingSession() => widget.session.closing || _committed || _closing;

  void _dismissFromBarrier() {
    if (widget.session.closing || _committed) return;
    if (_hasOpenChild || _suppressPrimaryOutsideDismiss) return;
    if (_activePointer != null) return;
    widget.session.dismiss();
  }

  @override
  Widget build(BuildContext context) {
    final targetRect = _targetRect;
    if (widget.session.cleaned || (_closing && targetRect == null)) {
      return const SizedBox.shrink();
    }
    final divider = Theme.of(context).dividerTheme;
    final scheme = Theme.of(context).colorScheme;
    if (_needsMeasure) {
      _needsMeasure = false;
      WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
    }
    final menuStack = Stack(
      key: _menuStackKey,
      children: <Widget>[
        Positioned.fill(
          child: IgnorePointer(
            child: RepaintBoundary(
              child: AnimatedBuilder(
                animation: _pillListenable,
                builder: (context, _) {
                  final presence = _pillPresence.value.clamp(0.0, 1.0);
                  if (presence <= 0.001 || _pillTo.isEmpty) {
                    return const SizedBox.shrink();
                  }
                  final rect = _currentPillRect;
                  if (rect.isEmpty) {
                    return const SizedBox.shrink();
                  }
                  final stretch = _pillStretch.value.clamp(0.0, 1.0);
                  final scale = 0.90 + 0.10 * presence;
                  final insetRect = Rect.fromLTRB(
                    rect.left + _kMenuPillHorizontalInset,
                    rect.top + _kMenuPillVerticalInset,
                    rect.right - _kMenuPillHorizontalInset,
                    rect.bottom - _kMenuPillVerticalInset,
                  );
                  final stretched = Rect.fromCenter(
                    center: insetRect.center,
                    width: insetRect.width * scale * (1 - 0.025 * stretch),
                    height: insetRect.height * scale * (1 + 0.12 * stretch),
                  );
                  return CustomPaint(
                    painter: _MenuPillPainter(
                      rect: stretched,
                      color: scheme.primary.withValues(
                        alpha: _kMenuPillFillAlpha * presence,
                      ),
                      rimColor: scheme.primary.withValues(
                        alpha: _kMenuPillRimAlpha * presence,
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
        ConstrainedBox(
          constraints: BoxConstraints(minWidth: widget.minWidth),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: RepaintBoundary(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  for (var i = 0; i < widget.items.length; i++)
                    KeyedSubtree(
                      key: _itemKeys[i],
                      child: Opacity(
                        opacity: _coveredSubmenuIndex == i ? 0.0 : 1.0,
                        child: _buildItemContent(divider, i),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ],
    );

    final Widget scrollChild = targetRect == null
        ? IntrinsicWidth(child: menuStack)
        : SizedBox(width: targetRect.width, child: menuStack);

    final innerContent = RepaintBoundary(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: math.max(widget.minWidth, widget.overlaySize.width - 16.0),
          maxHeight: widget.maxHeight,
        ),
        child: SingleChildScrollView(
          controller: _scrollController,
          child: scrollChild,
        ),
      ),
    );

    // 首次布局前（_targetRect 尚未算好）：放到无边距定位位置透明测出真实尺寸，
    // 第二帧起即可从按钮外框（anchor）精确容器形变展开，且零跳变。
    if (targetRect == null) {
      return Positioned.fill(
        child: Stack(
          children: <Widget>[
            Positioned.fill(
              child: _MenuBarrier(
                excludeHitTest: _isDockHit,
                isClosing: _isClosingSession,
                onDismiss: _dismissFromBarrier,
              ),
            ),
            Positioned.fill(
              child: IgnorePointer(
                child: Opacity(
                  opacity: 0.0,
                  child: CustomSingleChildLayout(
                    delegate: _FallbackMeasureLayout(
                      anchor: widget.anchor,
                      minWidth: widget.minWidth,
                    ),
                    child: Material(
                      color: scheme.surfaceContainerLowest,
                      surfaceTintColor: Colors.transparent,
                      borderRadius: BorderRadius.circular(20),
                      child: innerContent,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }

    final alignY = _openUp ? 1.0 : -1.0;
    // 菜单卡片面积较大，采用克制的按压抬升倍率，既明显可见又不显突兀。
    final liftSpan = (0.025 + 4.0 / math.max(140.0, targetRect.longestSide))
        .clamp(0.032, 0.048);

    final cardMaterial = Material(
      type: MaterialType.transparency,
      child: SizedBox(
        width: targetRect.width,
        height: targetRect.height,
        child: innerContent,
      ),
    );

    final interactiveCard = MouseRegion(
      key: _cardHitKey,
      onHover: _onMouseHover,
      onExit: (_) {
        if (_activePointer == null) {
          _updateHoverState(null, hapticOnSwitch: false);
        }
      },
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: _onPointerDown,
        onPointerMove: _onPointerMove,
        onPointerUp: _onPointerUp,
        onPointerCancel: _onPointerCancel,
        child: cardMaterial,
      ),
    );

    final morphCard = _ClosingIgnorePointer(
      isClosing: _isClosingSession,
      child: _MenuMorphBox(
        key: _morphBoxKey,
        morphListenable: _cardMorphListenable,
        widthMorph: _widthMorph,
        heightMorph: _heightMorph,
        pressLift: _pressLift,
        rubberOffset: _rubberOffset,
        isClosing: () => _closing,
        isClosingWithParent: () => _closingWithParent,
        isCleaned: () => widget.session.cleaned,
        getClosePeakMorph: _effectiveFadeMorph,
        anchor: widget.anchor,
        openAnchor: widget.openAnchor,
        parentAnchor: widget.parentAnchor,
        openContentScale: widget.openContentScale,
        targetRect: targetRect,
        anchorRadius: widget.anchorRadius,
        cardRadius: 20.0,
        alignX: _alignX,
        alignY: alignY,
        liftSpan: liftSpan,
        isScrollable: _isScrollable,
        isSubmenu: widget.isSubmenu,
        cardColor: scheme.surfaceContainerLowest,
        borderColor: scheme.outlineVariant,
        child: interactiveCard,
      ),
    );
    final hasChildMenu = _childMenu != null;
    final Widget primaryCardVisual = !hasChildMenu
        ? morphCard
        : ValueListenableBuilder<double>(
            valueListenable: _childMorphProgress,
            builder: (context, progress, child) {
              final t = progress.clamp(0.0, 1.0);
              final scale = 1.0 - _submenuRecedeScale * t;
              return Transform(
                transform: Matrix4.diagonal3Values(scale, scale, 1.0),
                alignment: _alignX >= 0
                    ? Alignment.topRight
                    : Alignment.topLeft,
                origin: Offset(0, _coveredSubmenuTop),
                child: Stack(
                  children: <Widget>[
                    child!,
                    if (t > 0.001)
                      Positioned.fill(
                        child: IgnorePointer(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: scheme.surface.withValues(
                                alpha: _submenuRecedeDim * t,
                              ),
                              borderRadius: BorderRadius.circular(20),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              );
            },
            child: IgnorePointer(ignoring: true, child: morphCard),
          );

    final layerLink = widget.layerLink;
    final Widget positionedCard = layerLink != null
        ? Positioned(
            left: 0,
            top: 0,
            width: targetRect.width,
            height: targetRect.height,
            child: CompositedTransformFollower(
              link: layerLink,
              showWhenUnlinked: false,
              offset: targetRect.topLeft,
              child: primaryCardVisual,
            ),
          )
        : Positioned(
            left: targetRect.left,
            top: targetRect.top,
            width: targetRect.width,
            height: targetRect.height,
            child: primaryCardVisual,
          );

    return Positioned.fill(
      child: Stack(
        children: <Widget>[
          Positioned.fill(
            child: _MenuBarrier(
              excludeHitTest: _isDockHit,
              isClosing: _isClosingSession,
              onDismiss: _dismissFromBarrier,
            ),
          ),
          positionedCard,
          ?_childMenu,
        ],
      ),
    );
  }

  Widget _buildItemContent(DividerThemeData divider, int index) {
    final item = widget.items[index];
    if (item.isDivider) {
      return Divider(
        height: 1,
        thickness: divider.thickness,
        color: divider.color,
      );
    }
    final isSubmenuHeader = widget.isSubmenu && index == 0;
    return _MenuTile<T>(
      item: item,
      index: index,
      highlightedIndex: _highlightedIndex,
      showCapsule: _isScrollable,
      arrowTurns: isSubmenuHeader ? _submenuArrowTurns : null,
      trailingShiftListenable: isSubmenuHeader
          ? _morphGeometryListenable
          : null,
      resolveTrailingShiftX: isSubmenuHeader
          ? _computeSubmenuTrailingShiftX
          : null,
      onTap: () {
        if (_suppressNextTileTap) {
          _suppressNextTileTap = false;
          return;
        }
        _commitSelection(index);
      },
      onPressChanged: (pressed) {
        if (!_isScrollable || _committed || !mounted) return;
        _pressedScrollableIndex = pressed ? index : null;
        _highlightedIndex.value = _pressedScrollableIndex;
      },
    );
  }
}

class _MenuMorphBox extends SingleChildRenderObjectWidget {
  const _MenuMorphBox({
    super.key,
    required this.morphListenable,
    required this.widthMorph,
    required this.heightMorph,
    required this.pressLift,
    required this.rubberOffset,
    required this.isClosing,
    this.isClosingWithParent = _alwaysFalse,
    required this.isCleaned,
    required this.getClosePeakMorph,
    required this.anchor,
    this.openAnchor,
    this.parentAnchor,
    this.openContentScale = 1.0,
    required this.targetRect,
    required this.anchorRadius,
    required this.cardRadius,
    required this.alignX,
    required this.alignY,
    required this.liftSpan,
    required this.isScrollable,
    this.isSubmenu = false,
    required this.cardColor,
    required this.borderColor,
    required super.child,
  });

  static bool _alwaysFalse() => false;

  final Listenable morphListenable;
  final ValueListenable<double> widthMorph;
  final ValueListenable<double> heightMorph;
  final ValueListenable<double> pressLift;
  final ValueListenable<Offset> rubberOffset;
  final bool Function() isClosing;
  final bool Function() isClosingWithParent;
  final bool Function() isCleaned;
  final double Function() getClosePeakMorph;
  final Rect anchor;
  final Rect? openAnchor;
  final Rect? parentAnchor;
  final double openContentScale;
  final Rect targetRect;
  final double anchorRadius;
  final double cardRadius;
  final double alignX;
  final double alignY;
  final double liftSpan;
  final bool isScrollable;
  final bool isSubmenu;
  final Color cardColor;
  final Color borderColor;

  @override
  RenderObject createRenderObject(BuildContext context) => RenderMenuMorphBox(
    morphListenable: morphListenable,
    widthMorph: widthMorph,
    heightMorph: heightMorph,
    pressLift: pressLift,
    rubberOffset: rubberOffset,
    isClosing: isClosing,
    isClosingWithParent: isClosingWithParent,
    isCleaned: isCleaned,
    getClosePeakMorph: getClosePeakMorph,
    anchor: anchor,
    openAnchor: openAnchor,
    parentAnchor: parentAnchor,
    openContentScale: openContentScale,
    targetRect: targetRect,
    anchorRadius: anchorRadius,
    cardRadius: cardRadius,
    alignX: alignX,
    alignY: alignY,
    liftSpan: liftSpan,
    isScrollable: isScrollable,
    isSubmenu: isSubmenu,
    cardColor: cardColor,
    borderColor: borderColor,
  );

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderMenuMorphBox renderObject,
  ) {
    renderObject.updateProps(
      morphListenable: morphListenable,
      widthMorph: widthMorph,
      heightMorph: heightMorph,
      pressLift: pressLift,
      rubberOffset: rubberOffset,
      isClosing: isClosing,
      isClosingWithParent: isClosingWithParent,
      isCleaned: isCleaned,
      getClosePeakMorph: getClosePeakMorph,
      anchor: anchor,
      openAnchor: openAnchor,
      parentAnchor: parentAnchor,
      openContentScale: openContentScale,
      targetRect: targetRect,
      anchorRadius: anchorRadius,
      cardRadius: cardRadius,
      alignX: alignX,
      alignY: alignY,
      liftSpan: liftSpan,
      isScrollable: isScrollable,
      isSubmenu: isSubmenu,
      cardColor: cardColor,
      borderColor: borderColor,
    );
  }
}

class _MenuMorphFrame {
  const _MenuMorphFrame({
    required this.finalLocalRect,
    required this.rrectLocal,
    required this.morphRadius,
    required this.shellAlpha,
    required this.contentAlpha,
    required this.contentScale,
    required this.childTransform,
    required this.shadowAlpha,
    required this.shadowBlurRadius,
    required this.shadowOffsetY,
    required this.borderAlpha,
    required this.needsClip,
    required this.needsTransform,
    required this.isSettled,
  });

  final Rect finalLocalRect;
  final RRect rrectLocal;
  final double morphRadius;
  final double shellAlpha;
  final double contentAlpha;
  final double contentScale;
  final Matrix4 childTransform;
  final double shadowAlpha;
  final double shadowBlurRadius;
  final double shadowOffsetY;
  final double borderAlpha;
  final bool needsClip;
  final bool needsTransform;
  final bool isSettled;
}

/// 在渲染层直接执行 FlClash 风格容器形变（位置、宽高、圆角、阴影、单层内容淡入与各向同性缩放），
/// 动画全过程零 Widget 重建与零布局重算，并复用合成图层句柄且不产生逐帧 `Path` 阴影分配。
@visibleForTesting
class RenderMenuMorphBox extends RenderProxyBox {
  RenderMenuMorphBox({
    required this._morphListenable,
    required this._widthMorph,
    required this._heightMorph,
    required this._pressLift,
    required this._rubberOffset,
    required this._isClosing,
    this._isClosingWithParent = _MenuMorphBox._alwaysFalse,
    required this._isCleaned,
    required this._getClosePeakMorph,
    required this._anchor,
    this._openAnchor,
    this._parentAnchor,
    this._openContentScale = 1.0,
    required this._targetRect,
    required this._anchorRadius,
    required this._cardRadius,
    required this._alignX,
    required this._alignY,
    required this._liftSpan,
    required this._isScrollable,
    this._isSubmenu = false,
    required this._cardColor,
    required this._borderColor,
  });

  Listenable _morphListenable;
  ValueListenable<double> _widthMorph;
  ValueListenable<double> _heightMorph;
  ValueListenable<double> _pressLift;
  ValueListenable<Offset> _rubberOffset;
  bool Function() _isClosing;
  bool Function() _isClosingWithParent;
  bool Function() _isCleaned;
  double Function() _getClosePeakMorph;
  Rect _anchor;
  Rect? _openAnchor;
  Rect? _parentAnchor;
  double _openContentScale;
  Rect _targetRect;
  double _anchorRadius;
  double _cardRadius;
  double _alignX;
  double _alignY;
  double _liftSpan;
  bool _isScrollable;
  bool _isSubmenu;
  Color _cardColor;
  Color _borderColor;

  final LayerHandle<ClipRRectLayer> _clipLayer = LayerHandle<ClipRRectLayer>();
  final LayerHandle<TransformLayer> _transformLayer =
      LayerHandle<TransformLayer>();
  final LayerHandle<OpacityLayer> _opacityLayer = LayerHandle<OpacityLayer>();

  final Paint _fillPaint = Paint()..style = PaintingStyle.fill;
  final Paint _borderPaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.0;
  final Paint _shadowPaint = Paint()..style = PaintingStyle.fill;
  double _lastShadowSigma = -1.0;

  @override
  bool get isRepaintBoundary => true;

  @override
  Rect get paintBounds {
    final frame = _computeMorphFrame();
    final shadowSpread = frame.shadowBlurRadius * 1.8 + 4.0;
    final shadowRect = frame.finalLocalRect
        .shift(Offset(0.0, frame.shadowOffsetY))
        .inflate(shadowSpread);
    return (Offset.zero & size)
        .expandToInclude(frame.finalLocalRect.inflate(4.0))
        .expandToInclude(shadowRect);
  }

  @visibleForTesting
  Rect get morphRect => _computeMorphFrame().finalLocalRect;

  @visibleForTesting
  double get morphRadius => _computeMorphFrame().morphRadius;

  @visibleForTesting
  double get shellOpacity => _computeMorphFrame().shellAlpha;

  @visibleForTesting
  double get contentOpacity => _computeMorphFrame().contentAlpha;

  @visibleForTesting
  double get contentScale => _computeMorphFrame().contentScale;

  @visibleForTesting
  Offset get currentRubberOffset => _rubberOffset.value;

  @visibleForTesting
  Alignment get alignment => Alignment(_alignX, _alignY);

  @visibleForTesting
  bool get isClipping => _computeMorphFrame().needsClip;

  @visibleForTesting
  bool get isSettled => _computeMorphFrame().isSettled;

  @visibleForTesting
  double get shadowAlpha => _computeMorphFrame().shadowAlpha;

  @visibleForTesting
  double get shadowBlurRadius => _computeMorphFrame().shadowBlurRadius;

  void updateProps({
    required Listenable morphListenable,
    required ValueListenable<double> widthMorph,
    required ValueListenable<double> heightMorph,
    required ValueListenable<double> pressLift,
    required ValueListenable<Offset> rubberOffset,
    required bool Function() isClosing,
    bool Function() isClosingWithParent = _MenuMorphBox._alwaysFalse,
    required bool Function() isCleaned,
    required double Function() getClosePeakMorph,
    required Rect anchor,
    Rect? openAnchor,
    Rect? parentAnchor,
    double openContentScale = 1.0,
    required Rect targetRect,
    required double anchorRadius,
    required double cardRadius,
    required double alignX,
    required double alignY,
    required double liftSpan,
    required bool isScrollable,
    bool isSubmenu = false,
    required Color cardColor,
    required Color borderColor,
  }) {
    final listenableChanged = !identical(_morphListenable, morphListenable);
    if (listenableChanged && attached) {
      _morphListenable.removeListener(markNeedsPaint);
    }
    _morphListenable = morphListenable;
    if (listenableChanged && attached) {
      _morphListenable.addListener(markNeedsPaint);
    }

    final changed =
        listenableChanged ||
        !identical(_widthMorph, widthMorph) ||
        !identical(_heightMorph, heightMorph) ||
        !identical(_pressLift, pressLift) ||
        !identical(_rubberOffset, rubberOffset) ||
        _anchor != anchor ||
        _openAnchor != openAnchor ||
        _parentAnchor != parentAnchor ||
        _openContentScale != openContentScale ||
        _targetRect != targetRect ||
        _anchorRadius != anchorRadius ||
        _cardRadius != cardRadius ||
        _alignX != alignX ||
        _alignY != alignY ||
        _liftSpan != liftSpan ||
        _isScrollable != isScrollable ||
        _isSubmenu != isSubmenu ||
        _cardColor != cardColor ||
        _borderColor != borderColor;

    _widthMorph = widthMorph;
    _heightMorph = heightMorph;
    _pressLift = pressLift;
    _rubberOffset = rubberOffset;
    _isClosing = isClosing;
    _isClosingWithParent = isClosingWithParent;
    _isCleaned = isCleaned;
    _getClosePeakMorph = getClosePeakMorph;
    _anchor = anchor;
    _openAnchor = openAnchor;
    _parentAnchor = parentAnchor;
    _openContentScale = openContentScale;
    _targetRect = targetRect;
    _anchorRadius = anchorRadius;
    _cardRadius = cardRadius;
    _alignX = alignX;
    _alignY = alignY;
    _liftSpan = liftSpan;
    _isScrollable = isScrollable;
    _isSubmenu = isSubmenu;
    _cardColor = cardColor;
    _borderColor = borderColor;

    if (changed) {
      markNeedsPaint();
    }
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _morphListenable.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _morphListenable.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  void dispose() {
    _morphListenable.removeListener(markNeedsPaint);
    _clipLayer.layer = null;
    _transformLayer.layer = null;
    _opacityLayer.layer = null;
    super.dispose();
  }

  bool containsGlobalPosition(Offset globalPosition) {
    if (!attached || !hasSize) return false;
    final local = globalToLocal(globalPosition);
    final frame = _computeMorphFrame();
    if (frame.shellAlpha <= 0.001) return false;
    return frame.rrectLocal.contains(local);
  }

  Offset? globalToChildLocal(Offset globalPosition) {
    if (!attached || !hasSize) return null;
    final local = globalToLocal(globalPosition);
    final frame = _computeMorphFrame();
    final scale = frame.contentScale;
    if (scale <= 0.0) return null;
    final tx = frame.childTransform.storage[12];
    final ty = frame.childTransform.storage[13];
    return Offset((local.dx - tx) / scale, (local.dy - ty) / scale);
  }

  ({Rect rect, double scale}) visualChildRectInHost(Rect childLocalRect) {
    final frame = _computeMorphFrame();
    final scale = frame.contentScale;
    final tx = frame.childTransform.storage[12];
    final ty = frame.childTransform.storage[13];
    return (
      rect: Rect.fromLTWH(
        _targetRect.left + tx + childLocalRect.left * scale,
        _targetRect.top + ty + childLocalRect.top * scale,
        childLocalRect.width * scale,
        childLocalRect.height * scale,
      ),
      scale: scale,
    );
  }

  _MenuMorphFrame _computeMorphFrame() {
    final wx = _widthMorph.value;
    final wy = _heightMorph.value;
    final wxRect = math.max(0.0, wx);
    final wyRect = math.max(0.0, wy);
    final rawAvg = (wx + wy) * 0.5;
    final clampedAvg = rawAvg.clamp(0.0, 1.0);
    final closing = _isClosing();
    final closingWithParent = _isSubmenu && closing && _isClosingWithParent();
    final submenuInline = _isSubmenu && !closingWithParent;
    final fadeMorph = closing
        ? math.min(clampedAvg, _getClosePeakMorph())
        : clampedAvg;

    final cleaned = _isCleaned();
    final shellU = (fadeMorph / 0.18).clamp(0.0, 1.0);
    final shellAlpha = cleaned
        ? 0.0
        : submenuInline
        ? 1.0
        : closingWithParent
        ? Curves.easeOut.transform(fadeMorph)
        : Curves.easeOut.transform(shellU);

    final contentU = ((fadeMorph - 0.06) / 0.42).clamp(0.0, 1.0);
    final contentAlpha = cleaned
        ? 0.0
        : submenuInline
        ? 1.0
        : Curves.easeOutCubic.transform(contentU);

    final targetSize = _targetRect.size;
    final activeAnchor = closingWithParent
        ? (_parentAnchor ?? _anchor)
        : closing
        ? _anchor
        : (_openAnchor ?? _anchor);
    final anchorLocal = activeAnchor.shift(-_targetRect.topLeft);
    final rawLeft = lerpDouble(anchorLocal.left, 0.0, wxRect)!;
    final rawRight = lerpDouble(anchorLocal.right, targetSize.width, wxRect)!;
    final rawTop = lerpDouble(anchorLocal.top, 0.0, wyRect)!;
    final rawBottom = lerpDouble(
      anchorLocal.bottom,
      targetSize.height,
      wyRect,
    )!;

    final baseLeft = math.min(rawLeft, rawRight);
    final baseRight = math.max(rawRight, baseLeft + 1.0);
    final baseTop = math.min(rawTop, rawBottom);
    final baseBottom = math.max(rawBottom, baseTop + 1.0);
    final baseRect = Rect.fromLTRB(baseLeft, baseTop, baseRight, baseBottom);

    final interactiveScale = 1.0 + _liftSpan * _pressLift.value;
    final rubber = _rubberOffset.value;
    final ax = (_alignX + 1.0) * 0.5;
    final ay = (_alignY + 1.0) * 0.5;
    final focal = Offset(
      lerpDouble(baseRect.left, baseRect.right, ax)!,
      lerpDouble(baseRect.top, baseRect.bottom, ay)!,
    );
    final scaledW = math.max(1.0, baseRect.width * interactiveScale);
    final scaledH = math.max(1.0, baseRect.height * interactiveScale);
    final finalLocalRect = Rect.fromLTWH(
      focal.dx - ax * scaledW + rubber.dx,
      focal.dy - ay * scaledH + rubber.dy,
      scaledW,
      scaledH,
    );

    final clampedStartRadius = _anchorRadius.clamp(
      0.0,
      math.min(activeAnchor.width, activeAnchor.height) * 0.5,
    );
    final rawRadius = lerpDouble(clampedStartRadius, _cardRadius, clampedAvg)!;
    final morphRadius = rawRadius.clamp(
      0.0,
      math.min(finalLocalRect.width, finalLocalRect.height) * 0.5,
    );
    final rrectLocal = RRect.fromRectAndRadius(
      finalLocalRect,
      Radius.circular(morphRadius),
    );

    final startContentScale =
        (math.min(
                      activeAnchor.width / math.max(1.0, targetSize.width),
                      activeAnchor.height / math.max(1.0, targetSize.height),
                    ) *
                    0.35 +
                0.58)
            .clamp(0.60, 0.86);
    final scaleMorph = rawAvg.clamp(-0.04, 1.15);
    final openScale = submenuInline
        ? (closing
              ? 1.0
              : (lerpDouble(_openContentScale, 1.0, clampedAvg) ?? 1.0))
        : (lerpDouble(startContentScale, 1.0, scaleMorph) ?? 1.0);
    final contentScale = math.max(0.1, openScale * interactiveScale);

    final childAnchor = Offset(targetSize.width * ax, targetSize.height * ay);
    final rectAnchor = Offset(
      lerpDouble(finalLocalRect.left, finalLocalRect.right, ax)!,
      lerpDouble(finalLocalRect.top, finalLocalRect.bottom, ay)!,
    );
    final dx = submenuInline
        ? finalLocalRect.left
        : rectAnchor.dx - contentScale * childAnchor.dx;
    final dy = submenuInline
        ? (_alignY < 0
              ? finalLocalRect.top
              : finalLocalRect.bottom - contentScale * targetSize.height)
        : rectAnchor.dy - contentScale * childAnchor.dy;
    final childTransform = Matrix4.identity()
      ..translateByDouble(dx, dy, 0.0, 1.0)
      ..scaleByDouble(contentScale, contentScale, 1.0, 1.0);

    final isSettled =
        (wx - 1.0).abs() < 1e-3 &&
        (wy - 1.0).abs() < 1e-3 &&
        (interactiveScale - 1.0).abs() < 1e-4 &&
        rubber.distanceSquared < 1e-4;
    final needsClip = _isScrollable || !isSettled;
    final needsTransform =
        (contentScale - 1.0).abs() > 1e-4 || dx.abs() > 1e-4 || dy.abs() > 1e-4;

    final shadowAlpha = (lerpDouble(0.045, 0.15, clampedAvg)!) * shellAlpha;
    final shadowBlurRadius = lerpDouble(8.0, 18.0, clampedAvg)!;
    final shadowOffsetY = lerpDouble(2.0, 6.0, clampedAvg)!;
    final borderAlpha = 0.22 * shellAlpha * clampedAvg;

    return _MenuMorphFrame(
      finalLocalRect: finalLocalRect,
      rrectLocal: rrectLocal,
      morphRadius: morphRadius,
      shellAlpha: shellAlpha,
      contentAlpha: contentAlpha,
      contentScale: contentScale,
      childTransform: childTransform,
      shadowAlpha: shadowAlpha,
      shadowBlurRadius: shadowBlurRadius,
      shadowOffsetY: shadowOffsetY,
      borderAlpha: borderAlpha,
      needsClip: needsClip,
      needsTransform: needsTransform,
      isSettled: isSettled,
    );
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (!attached || !hasSize) return false;
    final frame = _computeMorphFrame();
    if (frame.shellAlpha <= 0.001 || !frame.rrectLocal.contains(position)) {
      return false;
    }
    if (hitTestChildren(result, position: position) || hitTestSelf(position)) {
      result.add(BoxHitTestEntry(this, position));
      return true;
    }
    return false;
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    final child = this.child;
    if (child == null) return false;
    final frame = _computeMorphFrame();
    if (frame.contentAlpha <= 0.001) return false;
    return result.addWithPaintTransform(
      transform: frame.childTransform,
      position: position,
      hitTest: (BoxHitTestResult result, Offset transformedPosition) {
        return child.hitTest(result, position: transformedPosition);
      },
    );
  }

  @override
  void applyPaintTransform(RenderObject child, Matrix4 transform) {
    final frame = _computeMorphFrame();
    transform.multiply(frame.childTransform);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final frame = _computeMorphFrame();
    if (frame.shellAlpha <= 0.001) {
      _clipLayer.layer = null;
      _transformLayer.layer = null;
      _opacityLayer.layer = null;
      return;
    }

    final rrectPaint = offset == Offset.zero
        ? frame.rrectLocal
        : frame.rrectLocal.shift(offset);

    if (frame.shadowAlpha > 0.001) {
      // 固定高斯模糊半径，仅插值透明度与偏移，避免展开/收起期间每帧重建 MaskFilter 重光栅化。
      const fixedSigma = 9.75; // Shadow.convertRadiusToSigma(16.0)
      if (_lastShadowSigma != fixedSigma) {
        _lastShadowSigma = fixedSigma;
        _shadowPaint.maskFilter = const MaskFilter.blur(
          BlurStyle.normal,
          fixedSigma,
        );
      }
      _shadowPaint.color = Colors.black.withValues(alpha: frame.shadowAlpha);
      context.canvas.drawRRect(
        rrectPaint.shift(Offset(0.0, frame.shadowOffsetY)),
        _shadowPaint,
      );
    }

    _fillPaint.color = _cardColor.withValues(alpha: frame.shellAlpha);
    context.canvas.drawRRect(rrectPaint, _fillPaint);

    final child = this.child;
    final alphaByte = (frame.contentAlpha * 255).round().clamp(0, 255);
    if (child == null || alphaByte <= 0) {
      _clipLayer.layer = null;
      _transformLayer.layer = null;
      _opacityLayer.layer = null;
    } else {
      void paintContent(PaintingContext opCtx, Offset opOffset) {
        if (alphaByte < 255) {
          _opacityLayer.layer = opCtx.pushOpacity(
            opOffset,
            alphaByte,
            (PaintingContext c, Offset o) => c.paintChild(child, o),
            oldLayer: _opacityLayer.layer,
          );
        } else {
          _opacityLayer.layer = null;
          opCtx.paintChild(child, opOffset);
        }
      }

      void paintTransformed(PaintingContext txCtx, Offset txOffset) {
        if (frame.needsTransform) {
          _transformLayer.layer = txCtx.pushTransform(
            needsCompositing,
            txOffset,
            frame.childTransform,
            paintContent,
            oldLayer: _transformLayer.layer,
          );
        } else {
          _transformLayer.layer = null;
          paintContent(txCtx, txOffset);
        }
      }

      if (frame.needsClip) {
        _clipLayer.layer = context.pushClipRRect(
          needsCompositing,
          offset,
          frame.finalLocalRect,
          frame.rrectLocal,
          paintTransformed,
          oldLayer: _clipLayer.layer,
        );
      } else {
        _clipLayer.layer = null;
        paintTransformed(context, offset);
      }
    }

    if (frame.borderAlpha > 0.001) {
      _borderPaint.color = _borderColor.withValues(alpha: frame.borderAlpha);
      context.canvas.drawRRect(rrectPaint.deflate(0.5), _borderPaint);
    }
  }
}

class _FallbackMeasureLayout extends SingleChildLayoutDelegate {
  _FallbackMeasureLayout({required this.anchor, required this.minWidth});
  final Rect anchor;
  final double minWidth;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints(
        maxWidth: math.max(minWidth, constraints.maxWidth - 16),
        maxHeight: math.max(120.0, constraints.maxHeight - 16),
      );

  @override
  Offset getPositionForChild(Size size, Size childSize) => Offset.zero;

  @override
  bool shouldRelayout(covariant _FallbackMeasureLayout oldDelegate) =>
      oldDelegate.anchor != anchor || oldDelegate.minWidth != minWidth;
}

const double _kMenuPillHorizontalInset = 6.0;
const double _kMenuPillVerticalInset = 2.0;
const double _kMenuPillRadius = 14.0;
const double _kMenuPillFillAlpha = 0.11;
const double _kMenuPillRimAlpha = 0.18;
const double _kMenuPillRimWidth = 1.0;

class _MenuPillPainter extends CustomPainter {
  _MenuPillPainter({
    required this.rect,
    required this.color,
    required this.rimColor,
  });

  final Rect rect;
  final Color color;
  final Color rimColor;

  @override
  void paint(Canvas canvas, Size size) {
    // 外层菜单圆角 20dp，胶囊四边统一距外框 6dp，同心圆角取 20 - 6 = 14dp。
    final rrect = RRect.fromRectAndRadius(
      rect,
      const Radius.circular(_kMenuPillRadius),
    );
    canvas.drawRRect(rrect, Paint()..color = color);
    if (rimColor.a > 0) {
      canvas.drawRRect(
        rrect,
        Paint()
          ..color = rimColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = _kMenuPillRimWidth,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _MenuPillPainter oldDelegate) =>
      oldDelegate.rect != rect ||
      oldDelegate.color != color ||
      oldDelegate.rimColor != rimColor;
}

class _MenuTile<T> extends StatefulWidget {
  const _MenuTile({
    super.key,
    required this.item,
    required this.index,
    required this.highlightedIndex,
    required this.showCapsule,
    this.arrowTurns,
    this.trailingShiftListenable,
    this.resolveTrailingShiftX,
    required this.onTap,
    required this.onPressChanged,
  });

  final AppMenuItem<T> item;
  final int index;
  final ValueListenable<int?> highlightedIndex;

  /// 长菜单不可滑动切换，按住/选中条目时直接在条目内绘制与短菜单同源的选择胶囊；
  /// 已选中的常态条目保持自身高亮与对勾指示，无需常驻胶囊。
  final bool showCapsule;
  final Animation<double>? arrowTurns;
  final Listenable? trailingShiftListenable;
  final double Function()? resolveTrailingShiftX;
  final VoidCallback onTap;
  final ValueChanged<bool> onPressChanged;

  @override
  State<_MenuTile<T>> createState() => _MenuTileState<T>();
}

class _MenuTileState<T> extends State<_MenuTile<T>> {
  late bool _hovered = widget.highlightedIndex.value == widget.index;

  @override
  void initState() {
    super.initState();
    widget.highlightedIndex.addListener(_onHighlightChanged);
  }

  @override
  void didUpdateWidget(_MenuTile<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.highlightedIndex != widget.highlightedIndex ||
        oldWidget.index != widget.index) {
      oldWidget.highlightedIndex.removeListener(_onHighlightChanged);
      widget.highlightedIndex.addListener(_onHighlightChanged);
      _hovered = widget.highlightedIndex.value == widget.index;
    }
  }

  @override
  void dispose() {
    widget.highlightedIndex.removeListener(_onHighlightChanged);
    super.dispose();
  }

  void _onHighlightChanged() {
    final next = widget.highlightedIndex.value == widget.index;
    if (next != _hovered) {
      setState(() => _hovered = next);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final item = widget.item;
    final highlighted = item.selected || _hovered;
    final double capsuleStrength = (widget.showCapsule && _hovered) ? 1.0 : 0.0;
    final color = !item.enabled
        ? theme.hintColor
        : highlighted
        ? scheme.primary
        : scheme.onSurface;
    final iconColor = item.enabled
        ? (highlighted ? scheme.primary : scheme.onSurfaceVariant)
        : theme.hintColor;
    final fontWeight = highlighted ? FontWeight.w600 : FontWeight.normal;
    final showChevron = item.isSubmenu || widget.arrowTurns != null;
    final Widget? chevronIcon = showChevron
        ? Icon(Icons.chevron_right_rounded, size: 18, color: iconColor)
        : null;
    final Widget? rotatedChevron = chevronIcon == null
        ? null
        : widget.arrowTurns != null
        ? RotationTransition(turns: widget.arrowTurns!, child: chevronIcon)
        : chevronIcon;
    final Widget? trailingGroup;
    if (item.trailing != null && rotatedChevron != null) {
      trailingGroup = Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          const SizedBox(width: 12),
          item.trailing!,
          const SizedBox(width: 10),
          rotatedChevron,
        ],
      );
    } else if (item.trailing != null) {
      trailingGroup = Padding(
        padding: const EdgeInsets.only(left: 12),
        child: item.trailing!,
      );
    } else if (rotatedChevron != null) {
      trailingGroup = Padding(
        padding: const EdgeInsets.only(left: 10),
        child: rotatedChevron,
      );
    } else {
      trailingGroup = null;
    }
    final Widget? trailingSlot =
        trailingGroup != null &&
            widget.trailingShiftListenable != null &&
            widget.resolveTrailingShiftX != null
        ? AnimatedBuilder(
            animation: widget.trailingShiftListenable!,
            child: trailingGroup,
            builder: (context, child) {
              final dx = widget.resolveTrailingShiftX!();
              return Transform.translate(offset: Offset(dx, 0), child: child);
            },
          )
        : trailingGroup;
    final row = Row(
      mainAxisSize: showChevron ? MainAxisSize.max : MainAxisSize.min,
      children: <Widget>[
        if (item.icon != null) ...<Widget>[
          Transform.scale(
            scale: _hovered ? 1.08 : 1.0,
            child: Icon(item.icon, size: 18, color: iconColor),
          ),
          const SizedBox(width: 12),
        ],
        if (showChevron)
          Expanded(
            child: Text(
              item.label,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 14,
                color: color,
                fontWeight: fontWeight,
              ),
            ),
          )
        else
          Flexible(
            child: Text(
              item.label,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 14,
                color: color,
                fontWeight: fontWeight,
              ),
            ),
          ),
        ?trailingSlot,
      ],
    );
    final tileBody = Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: 18 - _kMenuPillHorizontalInset,
        vertical: 12 - _kMenuPillVerticalInset,
      ),
      child: showChevron
          ? row
          : Align(
              alignment: Alignment.centerLeft,
              widthFactor: 1.0,
              child: row,
            ),
    );
    return InkWell(
      // 彻底屏蔽旧版 Material 水波纹与灰底阴影，仅留无障碍与可测试句柄，高亮全权交给滑动/选择胶囊。
      splashFactory: NoSplash.splashFactory,
      splashColor: Colors.transparent,
      hoverColor: Colors.transparent,
      highlightColor: Colors.transparent,
      focusColor: Colors.transparent,
      overlayColor: const WidgetStatePropertyAll<Color>(Colors.transparent),
      onTapDown: item.enabled ? (_) => widget.onPressChanged(true) : null,
      onTapCancel: item.enabled ? () => widget.onPressChanged(false) : null,
      onTap: item.enabled ? widget.onTap : null,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 46),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: _kMenuPillHorizontalInset,
            vertical: _kMenuPillVerticalInset,
          ),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: capsuleStrength > 0.001
                  ? scheme.primary.withValues(
                      alpha: _kMenuPillFillAlpha * capsuleStrength,
                    )
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(_kMenuPillRadius),
              border: Border.all(
                color: capsuleStrength > 0.001
                    ? scheme.primary.withValues(
                        alpha: _kMenuPillRimAlpha * capsuleStrength,
                      )
                    : Colors.transparent,
                width: _kMenuPillRimWidth,
              ),
            ),
            child: tileBody,
          ),
        ),
      ),
    );
  }
}

/// 选择性命中遮罩：拦截菜单外除 [FloatingDock] 之外的一切触控并在按下时收起菜单；
/// 当 [excludeHitTest] 返回 true（即命中活跃 Dock 胶囊）时直接放行，确保 Dock 栏
/// 保持最高优先级可一指直接切页。
class _MenuBarrier extends SingleChildRenderObjectWidget {
  _MenuBarrier({
    required this.excludeHitTest,
    required this.isClosing,
    required VoidCallback onDismiss,
  }) : super(
         child: Listener(
           behavior: HitTestBehavior.opaque,
           onPointerDown: (_) => onDismiss(),
         ),
       );

  final bool Function(Offset globalPosition) excludeHitTest;
  final bool Function() isClosing;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMenuBarrier(excludeHitTest: excludeHitTest, isClosing: isClosing);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderMenuBarrier renderObject,
  ) {
    renderObject
      ..excludeHitTest = excludeHitTest
      ..isClosing = isClosing;
  }
}

class _RenderMenuBarrier extends RenderProxyBox {
  _RenderMenuBarrier({required this.excludeHitTest, required this.isClosing});

  bool Function(Offset globalPosition) excludeHitTest;
  bool Function() isClosing;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (!size.contains(position) || isClosing()) {
      return false;
    }
    final globalPosition = localToGlobal(position);
    if (excludeHitTest(globalPosition)) {
      return false;
    }
    return super.hitTest(result, position: position);
  }
}

/// 菜单开始收起后即刻退出命中测试，无需触发 widget 重建即可避免遮挡后续手势。
class _ClosingIgnorePointer extends SingleChildRenderObjectWidget {
  const _ClosingIgnorePointer({required this.isClosing, required super.child});

  final bool Function() isClosing;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderClosingIgnorePointer(isClosing: isClosing);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderClosingIgnorePointer renderObject,
  ) {
    renderObject.isClosing = isClosing;
  }
}

class _RenderClosingIgnorePointer extends RenderProxyBox {
  _RenderClosingIgnorePointer({required this.isClosing});

  bool Function() isClosing;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (isClosing()) {
      return false;
    }
    return super.hitTest(result, position: position);
  }
}

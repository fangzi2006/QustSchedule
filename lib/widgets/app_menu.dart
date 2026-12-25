/// 轻量选择性遮罩锚定菜单：支持按钮到菜单的双轴弹簧容器形变、原地二级级联菜单、
/// 按住下拉直选、短菜单指尖滑选与越界橡皮筋回弹，以及“点菜单外即关闭、唯有 Dock 栏可直达切页”。
///
/// 架构契约（Step 4.3）：
///  1. **零模块级可变单例**：通过 [Expando] 将活跃菜单会话绑定到对应 [OverlayState]，
///     跨组件协作仅经 `interaction_scope.dart` 的 [DockRegionScope] / [MenuAnchorHandle] /
///     [PageInteractionScope] 完成；
///  2. **零 `ModalRoute.of(triggerContext)` 订阅泄漏**：[showAppMenu] 与 [AppMenuScope.isActiveOf]
///     仅通过作用域或 [peekModalRoute] 读取路由，路由监听收敛于根 [PageInteractionScope]；
///  3. **单阶段布局定位**：通过 [_MenuPositionLayout] + [_MenuListBox] 在首帧一次 `performLayout`
///     同步算齐宽度、项矩形、滚动态与目标定位，彻底消灭 Frame 0 `Opacity(0)+IntrinsicWidth`
///     与 Frame 1 重建迁移 `GlobalKey`；
///  4. **单 [Ticker] 物理引擎 + 同按钮原地反转**：合并全部 7 条物理通道于单一 [_MenuMotionEngine]；
///     收起中途重点同一按钮直接反转原会话弹簧，彻底淘汰双 Overlay 交接；
///  5. **固定 sigma 解析式 RRect 阴影与单边界**：[RenderMenuMorphBox] 为菜单卡片唯一 [RepaintBoundary]，
///     对等半径 `RRect` 使用常量 `MaskFilter.blur`（Impeller/Skia 单 pass 解析式着色器，零逐帧重光栅化），并最小化 [OpacityLayer]。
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
        BoxParentData,
        ClipRRectLayer,
        ContainerBoxParentData,
        ContainerRenderObjectMixin,
        LayerHandle,
        OpacityLayer,
        PaintingContext,
        PipelineOwner,
        RenderBoxContainerDefaultsMixin,
        RenderProxyBox,
        RenderShiftedBox,
        TransformLayer;
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/services.dart' show HapticFeedback;

import '../src/route_settled.dart'
    show
        RouteActivitySubscription,
        isRouteInteractive,
        isWidgetInBuildPhase,
        peekModalRoute;
import 'interaction_scope.dart'
    show
        DockRegionRegistry,
        DockRegionScope,
        MenuAnchorHandle,
        PageInteractionController,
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

/// 判断 [route] 当前是否处于允许展开/保持锚定菜单的前台活跃状态。
bool isRouteActiveForAppMenu(ModalRoute<dynamic>? route) =>
    isRouteInteractive(route);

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

// ───────────────────── 1. 作用域与 Overlay 会话协调 ─────────────────────

/// 按 [OverlayState] 实例隔离的菜单协调器（零模块级可变单例，随 Overlay 销毁自动回收）。
class _OverlayMenuCoordinator {
  static final Expando<_OverlayMenuCoordinator> _byOverlay =
      Expando<_OverlayMenuCoordinator>('appMenuOverlayCoordinator');

  static _OverlayMenuCoordinator of(OverlayState overlay) =>
      _byOverlay[overlay] ??= _OverlayMenuCoordinator();

  _MenuSession? activeSession;
}

/// 页面级菜单作用域控制器：直接复用 [PageInteractionController] 的坐标系、路由活跃态与停帧信号，
/// 并托管该作用域下打开的菜单会话，失活或覆盖时自动收起或立即清理。
class AppMenuScopeController {
  AppMenuScopeController._(this._state);

  _AppMenuScopeBridgeState? _state;

  PageInteractionController? get _interaction => _state?._interaction;

  ValueListenable<bool> get activeListenable =>
      _interaction?.activeListenable ?? _kAlwaysFalseBool;

  bool get isActive => _interaction?.isActive ?? false;

  LayerLink? get layerLink => _interaction?.layerLink;

  RenderBox? get hostRenderBox => _interaction?.hostRenderBox;

  ModalRoute<dynamic>? get modalRoute => _interaction?.modalRoute;

  bool get tickersEnabled => _interaction?.tickersEnabled ?? true;

  bool get isRouteCovered => _interaction?.isRouteCovered ?? false;

  bool _registerSession(_MenuSession session) {
    final state = _state;
    if (state == null || !isActive) return false;
    state._sessions.add(session);
    return true;
  }

  void _unregisterSession(_MenuSession session) {
    _state?._sessions.remove(session);
  }

  void _detach() {
    _state = null;
  }
}

class _ConstBoolListenable implements ValueListenable<bool> {
  const _ConstBoolListenable(this.value);

  @override
  final bool value;

  @override
  void addListener(VoidCallback listener) {}

  @override
  void removeListener(VoidCallback listener) {}
}

const ValueListenable<bool> _kAlwaysFalseBool = _ConstBoolListenable(false);

/// 页面级锚定菜单坐标系与生命周期作用域。
///
/// 内部委托 [PageInteractionScope] 单点承载 [CompositedTransformTarget]、[LayerLink]、
/// 路由活跃监听与 [TickerMode] 信号，绝不重复创建坐标层或扩散 `ModalRoute.of` 订阅。
class AppMenuScope extends StatelessWidget {
  const AppMenuScope({
    super.key,
    required this.child,
    this.active = true,
    this.activeListenable,
  });

  final Widget child;
  final bool active;
  final ValueListenable<bool>? activeListenable;

  static AppMenuScopeController? maybeControllerOf(
    BuildContext context, {
    bool listen = false,
  }) {
    final inherited = listen
        ? context.dependOnInheritedWidgetOfExactType<_AppMenuScopeInherited>()
        : context.getInheritedWidgetOfExactType<_AppMenuScopeInherited>();
    return inherited?.controller;
  }

  /// 当前 [context] 所在页面是否允许展开菜单（零 `ModalRoute.of` 订阅）。
  static bool isActiveOf(BuildContext context) {
    final controller = maybeControllerOf(context);
    if (controller != null) {
      return controller.isActive;
    }
    final interaction = PageInteractionScope.maybeOf(context);
    if (interaction != null) {
      return interaction.isActive;
    }
    return isRouteActiveForAppMenu(peekModalRoute(context));
  }

  @override
  Widget build(BuildContext context) {
    return PageInteractionScope(
      active: active,
      activeListenable: activeListenable,
      child: _AppMenuScopeBridge(child: child),
    );
  }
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

class _AppMenuScopeBridge extends StatefulWidget {
  const _AppMenuScopeBridge({required this.child});

  final Widget child;

  @override
  State<_AppMenuScopeBridge> createState() => _AppMenuScopeBridgeState();
}

class _AppMenuScopeBridgeState extends State<_AppMenuScopeBridge> {
  late final AppMenuScopeController _controller = AppMenuScopeController._(
    this,
  );
  final Set<_MenuSession> _sessions = <_MenuSession>{};
  PageInteractionController? _interaction;
  bool _disposed = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = PageInteractionScope.maybeOf(context, listen: true);
    if (!identical(next, _interaction)) {
      _detachInteraction();
      _interaction = next;
      _interaction?.activeListenable.addListener(_onActiveChanged);
      _interaction?.tickersEnabledListenable.addListener(_onTickersChanged);
      _interaction?.routeCoveredListenable.addListener(_onRouteCoveredChanged);
    }
    if (_interaction != null) {
      if (!_interaction!.tickersEnabled || _interaction!.isRouteCovered) {
        _cleanupHostedSessionsImmediately(deferHostCleanup: true);
      } else if (!_interaction!.isActive) {
        _dismissHostedSessions(deferHostCleanup: true);
      }
    }
  }

  void _detachInteraction() {
    _interaction?.activeListenable.removeListener(_onActiveChanged);
    _interaction?.tickersEnabledListenable.removeListener(_onTickersChanged);
    _interaction?.routeCoveredListenable.removeListener(_onRouteCoveredChanged);
    _interaction = null;
  }

  void _onActiveChanged() {
    if (_disposed || !mounted) return;
    final interaction = _interaction;
    if (interaction == null || interaction.isActive) return;
    _dismissHostedSessions(deferHostCleanup: _isInBuildPhase());
  }

  void _onTickersChanged() {
    if (_disposed || !mounted) return;
    final interaction = _interaction;
    if (interaction == null || interaction.tickersEnabled) return;
    _cleanupHostedSessionsImmediately(deferHostCleanup: _isInBuildPhase());
  }

  void _onRouteCoveredChanged() {
    if (_disposed || !mounted) return;
    final interaction = _interaction;
    if (interaction == null || !interaction.isRouteCovered) return;
    _cleanupHostedSessionsImmediately(deferHostCleanup: _isInBuildPhase());
  }

  void _cleanupHostedSessionsImmediately({bool deferHostCleanup = false}) {
    if (_sessions.isEmpty) return;
    final defer = deferHostCleanup || _isInBuildPhase();
    final tickersEnabled = _interaction?.tickersEnabled ?? true;
    final snapshot = List<_MenuSession>.of(_sessions);
    for (final session in snapshot) {
      if (tickersEnabled && session.closing && session.allowConcurrentClose) {
        continue;
      }
      session.dismiss(immediate: true, deferHostCleanup: defer);
      session.cleanupEntry(deferHostCleanup: defer);
    }
  }

  void _dismissHostedSessions({bool deferHostCleanup = false}) {
    if (_sessions.isEmpty) return;
    final defer = deferHostCleanup || _isInBuildPhase();
    final tickersEnabled = _interaction?.tickersEnabled ?? true;
    final forceCleanup =
        !tickersEnabled || (_interaction?.isRouteCovered ?? false);
    final snapshot = List<_MenuSession>.of(_sessions);
    for (final session in snapshot) {
      if (tickersEnabled && session.closing && session.allowConcurrentClose) {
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
    _detachInteraction();
    final snapshot = List<_MenuSession>.of(_sessions);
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
    return _AppMenuScopeInherited(controller: _controller, child: widget.child);
  }
}

// ───────────────────────── 2. 公开入口 showAppMenu ─────────────────────────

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
  }

  final box = context.findRenderObject();
  if (box is! RenderBox || !box.attached || !box.hasSize) {
    clearStaleDragStart();
    return;
  }

  final scope = AppMenuScope.maybeControllerOf(context);
  final interaction = scope == null
      ? PageInteractionScope.maybeOf(context)
      : null;
  final modalRoute =
      scope?.modalRoute ?? interaction?.modalRoute ?? peekModalRoute(context);
  final dockRegions = DockRegionScope.maybeOf(context);
  final isPageActive = scope != null
      ? scope.isActive
      : interaction != null
      ? interaction.isActive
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

  RenderBox? resolveHostRenderBox() {
    if (scope != null) return scope.hostRenderBox;
    if (interaction != null) return interaction.hostRenderBox;
    final ro = overlayState.context.findRenderObject();
    if (ro is RenderBox && ro.attached && ro.hasSize) {
      return ro;
    }
    return null;
  }

  final hostBox = resolveHostRenderBox();
  if (hostBox == null) {
    clearStaleDragStart();
    return;
  }

  final coordinator = _OverlayMenuCoordinator.of(overlayState);
  final existing = coordinator.activeSession;

  // 若同一按钮对应的菜单正打开着（例如键盘/无障碍直接触发），直接收起。
  if (existing != null &&
      !existing.closing &&
      identical(existing.triggerRenderObject, box)) {
    clearStaleDragStart();
    existing.dismiss();
    return;
  }

  final anchor = MatrixUtils.transformRect(
    box.getTransformTo(hostBox),
    Offset.zero & box.size,
  );
  final overlaySize = hostBox.size;
  final layerLink = scope?.layerLink ?? interaction?.layerLink;

  // 收起中途重点同一按钮：直接原地反转原会话弹簧控制器，彻底淘汰双 Overlay 交接。
  if (existing != null &&
      existing.closing &&
      !existing.cleaned &&
      identical(existing.triggerRenderObject, box) &&
      identical(existing.scope, scope) &&
      existing.canReverseReopen<T>()) {
    if (scope != null && !scope.isActive) {
      clearStaleDragStart();
      return;
    }
    final completer = Completer<T?>();
    existing.prepareReopen(
      anchorHandle: resolvedAnchorHandle,
      dragPointer: dragPointer,
    );
    (existing.state as _AppMenuState<T>).reverseReopen(
      items: items,
      maxHeight: maxHeight,
      anchor: anchor,
      anchorRadius: anchorRadius,
      minWidth: minWidth,
      overlaySize: overlaySize,
      dragPointer: dragPointer,
      centerHorizontally: centerHorizontally,
      onDismissed: (T? picked) {
        if (picked != null && concurrentCloseFor.contains(picked)) {
          existing.allowConcurrentClose = true;
        }
        if (!completer.isCompleted) {
          completer.complete(picked);
        }
      },
    );
    final picked = await completer.future;
    if (picked != null) {
      onSelected(picked);
    }
    return;
  }

  if (existing != null) {
    existing.dismiss(immediate: true);
    existing.cleanupEntry();
  }

  if (scope != null && !scope.isActive) {
    clearStaleDragStart();
    return;
  }

  final completer = Completer<T?>();
  late final _MenuSession session;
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

  session = _MenuSession(
    coordinator: coordinator,
    triggerRenderObject: box,
    anchorHandle: resolvedAnchorHandle,
    scope: scope,
    dockRegions: dockRegions,
    modalRoute: modalRoute,
    pendingDragPointer: dragPointer,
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

  coordinator.activeSession = session;
  resolvedAnchorHandle?.setMorphProgress(0.0);
  session.attach();
  entryInserted = true;
  overlayState.insert(entry);

  final picked = await completer.future;
  if (picked != null) {
    onSelected(picked);
  }
}

// ───────────────────────── 3. 菜单会话状态机 ─────────────────────────

class _MenuSession {
  _MenuSession({
    required this.coordinator,
    required this.triggerRenderObject,
    this.anchorHandle,
    required this.scope,
    this.dockRegions,
    required this.modalRoute,
    required this.onCleanupHost,
    required this.onRequestClose,
    this.isSubmenu = false,
    this.pendingDragPointer,
  });

  final _OverlayMenuCoordinator? coordinator;
  final RenderObject? triggerRenderObject;
  MenuAnchorHandle? anchorHandle;
  final AppMenuScopeController? scope;
  final DockRegionRegistry? dockRegions;
  final ModalRoute<dynamic>? modalRoute;
  final void Function(bool defer) onCleanupHost;
  final void Function({Object? result, bool immediate, bool deferHostCleanup})
  onRequestClose;
  final bool isSubmenu;
  int? pendingDragPointer;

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

  bool canReverseReopen<T>() {
    final s = state;
    return closing &&
        !cleaned &&
        !isSubmenu &&
        s is _AppMenuState<T> &&
        s.mounted &&
        s._layoutMetrics.hasLayout &&
        s._childMenu == null &&
        s._childSession == null;
  }

  void prepareReopen({
    required MenuAnchorHandle? anchorHandle,
    required int? dragPointer,
  }) {
    this.anchorHandle = anchorHandle;
    pendingDragPointer = dragPointer;
    closing = false;
    allowConcurrentClose = false;
    dragPointerEnded = false;
    _attachHistoryEntryIfNeeded();
  }

  void _clearPendingDragStart() {
    if (pendingDragPointer != null) {
      anchorHandle?.clearPendingDrag(pointer: pendingDragPointer);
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
    _attachHistoryEntryIfNeeded();
  }

  void _attachHistoryEntryIfNeeded() {
    if (_historyEntry != null || modalRoute == null || !modalRoute!.isActive) {
      return;
    }
    // impliesAppBarDismissal: false —— 只让系统返回键能收起菜单，不触发 AppBar 返回键。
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

  void _onFallbackRouteActivityChanged() {
    if (cleaned) return;
    if (closing && allowConcurrentClose) return;
    final defer = _isInBuildPhase();
    final covered = _isRouteCoveredByAnotherRoute(modalRoute);
    if (!isRouteActiveForAppMenu(modalRoute)) {
      dismiss(immediate: covered, deferHostCleanup: defer);
    }
    if (covered) {
      cleanupEntry(deferHostCleanup: defer);
    }
  }

  void detachFallbackRouteListeners() => _fallbackRouteActivity.detach();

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
    detachFallbackRouteListeners();
    _removeHistoryEntry(defer: defer);
    if (isSubmenu) {
      onCleanupHost(defer);
      return;
    }
    final coord = coordinator;
    if (coord != null && identical(coord.activeSession, this)) {
      coord.activeSession = null;
      _clearAnchorMorph(defer: defer);
    } else if (coord?.activeSession == null ||
        !identical(coord!.activeSession!.anchorHandle, anchorHandle)) {
      _clearAnchorMorph(defer: defer);
    }
    onCleanupHost(defer);
  }

  void _clearAnchorMorph({required bool defer}) {
    final handle = anchorHandle;
    if (handle == null) return;
    void resetIfUnowned() {
      final active = coordinator?.activeSession;
      if (active == null || !identical(active.anchorHandle, handle)) {
        handle.setMorphProgress(0.0);
      }
    }

    if (defer) {
      WidgetsBinding.instance.addPostFrameCallback((_) => resetIfUnowned());
    } else {
      resetIfUnowned();
    }
  }
}

// ───────────────────── 4. 单 Ticker 菜单物理引擎 ─────────────────────

class _SimpleChangeNotifier extends ChangeNotifier {
  void notify() => notifyListeners();
}

class _MutableDoubleAnimation extends Animation<double>
    with
        AnimationEagerListenerMixin,
        AnimationLocalListenersMixin,
        AnimationLocalStatusListenersMixin {
  _MutableDoubleAnimation(this._value);

  double _value;

  @override
  double get value => _value;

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

class _SpringChannel {
  _SpringChannel(this._value);

  double _value;
  double _velocity = 0.0;
  double _target = 0.0;
  SpringSimulation? _spring;
  double? _easeFrom;
  double? _easeDurationSec;
  double _simTime = 0.0;

  double get value => _value;
  double get velocity => _velocity;
  bool get isAnimating => _spring != null || _easeDurationSec != null;

  void startSpring(
    SpringDescription spring,
    double from,
    double to,
    double velocity, {
    Tolerance tolerance = Tolerance.defaultTolerance,
  }) {
    _value = from;
    _velocity = velocity;
    _target = to;
    _easeFrom = null;
    _easeDurationSec = null;
    _simTime = 0.0;
    _spring = SpringSimulation(
      spring,
      from,
      to,
      velocity,
      tolerance: tolerance,
    );
  }

  void startEaseOut(double from, double to, Duration duration) {
    _value = from;
    _velocity = 0.0;
    _target = to;
    _spring = null;
    _easeFrom = from;
    _easeDurationSec = math.max(1e-4, duration.inMicroseconds / 1e6);
    _simTime = 0.0;
  }

  void snapTo(double next) {
    _spring = null;
    _easeFrom = null;
    _easeDurationSec = null;
    _simTime = 0.0;
    _value = next;
    _target = next;
    _velocity = 0.0;
  }

  void stop() {
    _spring = null;
    _easeFrom = null;
    _easeDurationSec = null;
    _simTime = 0.0;
    _velocity = 0.0;
  }

  /// 按时间步长 [dt] 步进；若值有变化返回 true。
  bool step(double dt) {
    final spring = _spring;
    if (spring != null) {
      _simTime += dt;
      final double next;
      if (spring.isDone(_simTime)) {
        next = _target;
        _velocity = 0.0;
        _spring = null;
      } else {
        next = spring.x(_simTime);
        _velocity = spring.dx(_simTime);
      }
      if (next != _value) {
        _value = next;
        return true;
      }
      return false;
    }

    final easeDur = _easeDurationSec;
    if (easeDur != null) {
      _simTime += dt;
      final progress = (_simTime / easeDur).clamp(0.0, 1.0);
      final double next;
      if (progress >= 1.0) {
        next = _target;
        _easeFrom = null;
        _easeDurationSec = null;
      } else {
        next = lerpDouble(
          _easeFrom!,
          _target,
          Curves.easeOut.transform(progress),
        )!;
      }
      if (next != _value) {
        _value = next;
        return true;
      }
      return false;
    }

    return false;
  }
}

/// 合并全部 7 条物理通道（宽高形变、按压抬升、越界橡皮筋、胶囊滑动/显隐/拉伸）的
/// 单 [Ticker] 驱动引擎，同帧最多触发一次卡片重绘与一次胶囊重绘。
class _MenuMotionEngine {
  _MenuMotionEngine(
    this._vsync, {
    required this.onCardChanged,
    required this.onCloseSettled,
  });

  /// 高亮胶囊在菜单项间切换的果冻弹簧（ζ≈0.68）。
  static const SpringDescription _pillSpring = SpringDescription(
    mass: 1.0,
    stiffness: 1150.0,
    damping: 46.0,
  );

  /// 胶囊出现/隐去、拉伸及按压抬升弹簧（ζ≈0.68）。
  static const SpringDescription _presenceSpring = SpringDescription(
    mass: 1.0,
    stiffness: 960.0,
    damping: 42.0,
  );

  /// 整卡按压松手回落弹簧。
  static const SpringDescription _pressReleaseSpring = SpringDescription(
    mass: 1.0,
    stiffness: 320.0,
    damping: 28.0,
  );

  /// 容器展开宽度弹簧（ζ≈0.66，~325ms 收敛）。
  static const SpringDescription _widthSpring = SpringDescription(
    mass: 1.0,
    stiffness: 960.0,
    damping: 41.0,
  );

  /// 容器展开高度弹簧（ζ≈0.65，~345ms 收敛）。
  static const SpringDescription _heightSpring = SpringDescription(
    mass: 1.0,
    stiffness: 820.0,
    damping: 37.5,
  );

  static const Tolerance _morphTolerance = Tolerance(
    distance: 4e-3,
    velocity: 4e-2,
  );

  /// 容器收起弹簧（ζ≈0.91 / 0.92，~160ms 收敛，保留余速惯性）。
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

  /// 越界滑出松手后的整卡橡皮筋回弹弹簧（ζ≈0.84）。
  static const SpringDescription _rubberSpring = SpringDescription(
    mass: 1.0,
    stiffness: 880.0,
    damping: 50.0,
  );

  final TickerProvider _vsync;
  final VoidCallback onCardChanged;
  final VoidCallback onCloseSettled;

  final _SpringChannel _width = _SpringChannel(0.0);
  final _SpringChannel _height = _SpringChannel(0.0);
  final _SpringChannel _pressLift = _SpringChannel(0.0);
  final _SpringChannel _rubberAnim = _SpringChannel(1.0);
  final _SpringChannel _pillSlide = _SpringChannel(1.0);
  final _SpringChannel _pillPresence = _SpringChannel(0.0);
  final _SpringChannel _pillStretch = _SpringChannel(0.0);

  final _SimpleChangeNotifier cardSignal = _SimpleChangeNotifier();
  final _SimpleChangeNotifier pillSignal = _SimpleChangeNotifier();
  final ValueNotifier<bool> pillVisible = ValueNotifier<bool>(false);
  final _MutableDoubleAnimation submenuArrowTurns = _MutableDoubleAnimation(
    0.0,
  );

  Ticker? _ticker;
  Duration _lastElapsed = Duration.zero;
  bool _disposed = false;
  bool _awaitingCloseSettle = false;

  double _pressLiftTarget = 0.0;
  Rect _pillFrom = Rect.zero;
  Rect _pillTo = Rect.zero;
  Offset _rubberFrom = Offset.zero;
  Offset _rubberTarget = Offset.zero;
  Offset _rubberOffset = Offset.zero;

  double get widthMorph => _width.value;
  double get heightMorph => _height.value;
  double get pressLift => _pressLift.value;
  Offset get rubberOffset => _rubberOffset;
  double get pillPresence => _pillPresence.value;
  double get pillStretch => _pillStretch.value;
  Rect get pillTo => _pillTo;

  double get rawMorphProgress =>
      ((_width.value + _height.value) * 0.5).clamp(0.0, 1.0);

  Rect get currentPillRect {
    if (_pillFrom.isEmpty) return _pillTo;
    return Rect.lerp(_pillFrom, _pillTo, _pillSlide.value) ?? _pillTo;
  }

  bool get _hasActiveChannels =>
      _width.isAnimating ||
      _height.isAnimating ||
      _pressLift.isAnimating ||
      _rubberAnim.isAnimating ||
      _pillSlide.isAnimating ||
      _pillPresence.isAnimating ||
      _pillStretch.isAnimating;

  void startOpen({
    double? fromWidth,
    double? widthVelocity,
    double? fromHeight,
    double? heightVelocity,
  }) {
    if (_disposed) return;
    _awaitingCloseSettle = false;
    _width.startSpring(
      _widthSpring,
      fromWidth ?? _width.value,
      1.0,
      widthVelocity ?? _width.velocity,
      tolerance: _morphTolerance,
    );
    _height.startSpring(
      _heightSpring,
      fromHeight ?? _height.value,
      1.0,
      heightVelocity ?? _height.velocity,
      tolerance: _morphTolerance,
    );
    _syncSubmenuArrow();
    _ensureTickerRunning();
    _emitCardChanged();
  }

  void startClose() {
    if (_disposed) return;
    _awaitingCloseSettle = true;
    _width.startSpring(
      _widthCloseSpring,
      _width.value,
      0.0,
      _width.velocity,
      tolerance: _closeMorphTolerance,
    );
    _height.startSpring(
      _heightCloseSpring,
      _height.value,
      0.0,
      _height.velocity,
      tolerance: _closeMorphTolerance,
    );
    _ensureTickerRunning();
    _emitCardChanged();
  }

  void setPressLift(double target) {
    if (_disposed) return;
    final alreadyAtTarget =
        !_pressLift.isAnimating && (target - _pressLift.value).abs() < 0.005;
    final alreadyHeading =
        _pressLift.isAnimating && (_pressLiftTarget - target).abs() < 0.001;
    if (alreadyAtTarget || alreadyHeading) return;
    _pressLiftTarget = target;
    if ((target - _pressLift.value).abs() < 0.005) {
      _pressLift.snapTo(target);
      _emitCardChanged();
      _stopTickerIfIdle();
      return;
    }
    final spring = target < _pressLift.value
        ? _pressReleaseSpring
        : _presenceSpring;
    _pressLift.startSpring(spring, _pressLift.value, target, 0.0);
    _ensureTickerRunning();
  }

  void setRubberDirect(Offset offset) {
    if (_disposed) return;
    _rubberAnim.stop();
    if (_rubberOffset != offset) {
      _rubberOffset = offset;
      _emitCardChanged();
    }
    _stopTickerIfIdle();
  }

  void springRubberHome() {
    if (_disposed) return;
    if (_rubberOffset.distance < 0.1) {
      setRubberDirect(Offset.zero);
      return;
    }
    _rubberFrom = _rubberOffset;
    _rubberTarget = Offset.zero;
    _rubberAnim.startSpring(_rubberSpring, 0.0, 1.0, 0.0);
    _ensureTickerRunning();
  }

  void showPillAt(Rect target, {required bool immediate}) {
    if (_disposed) return;
    if (immediate) {
      _pillSlide.snapTo(1.0);
      _pillFrom = target;
      _pillTo = target;
    } else {
      final current = currentPillRect;
      final travel = (target.center.dy - current.center.dy).abs();
      _pillFrom = current;
      _pillTo = target;
      _pillSlide.startSpring(_pillSpring, 0.0, 1.0, 0.0);
      final stretchPeak = (travel / 52.0).clamp(0.0, 1.0);
      if (stretchPeak > 0.05) {
        _pillStretch.startSpring(_presenceSpring, stretchPeak, 0.0, 0.0);
      }
    }
    _pillPresence.startSpring(_presenceSpring, _pillPresence.value, 1.0, 0.0);
    _ensureTickerRunning();
    _syncPillVisible();
    pillSignal.notify();
  }

  void hidePill({bool fast = false}) {
    if (_disposed) return;
    if (_pillPresence.value <= 0.001 && !_pillPresence.isAnimating) return;
    if (fast) {
      _pillPresence.startEaseOut(
        _pillPresence.value,
        0.0,
        const Duration(milliseconds: 55),
      );
    } else {
      _pillPresence.startSpring(_presenceSpring, _pillPresence.value, 0.0, 0.0);
    }
    _ensureTickerRunning();
  }

  void stopAll({bool resetPill = false}) {
    if (_disposed) return;
    _awaitingCloseSettle = false;
    _stopTicker();
    _width.stop();
    _height.stop();
    _pressLift.stop();
    _rubberAnim.stop();
    _pillSlide.stop();
    _pillStretch.stop();
    if (resetPill) {
      _pillPresence.snapTo(0.0);
      _syncPillVisible();
    } else {
      _pillPresence.stop();
    }
  }

  void notifyCleaned() {
    if (_disposed) return;
    stopAll();
    cardSignal.notify();
  }

  void _syncSubmenuArrow() {
    submenuArrowTurns.setValue(_height.value * 0.25);
  }

  void _syncPillVisible() {
    final next = _pillPresence.value > 0.001 && !_pillTo.isEmpty;
    if (pillVisible.value != next) {
      pillVisible.value = next;
    }
  }

  void _emitCardChanged() {
    cardSignal.notify();
    onCardChanged();
  }

  void _ensureTickerRunning() {
    final ticker = _ticker ??= _vsync.createTicker(_onTick);
    if (!ticker.isActive) {
      _lastElapsed = Duration.zero;
      ticker.start();
    }
  }

  void _stopTicker() {
    final ticker = _ticker;
    if (ticker != null && ticker.isActive) {
      ticker.stop();
    }
    _lastElapsed = Duration.zero;
  }

  void _stopTickerIfIdle() {
    if (!_hasActiveChannels) {
      _stopTicker();
    }
  }

  void _onTick(Duration elapsed) {
    if (_disposed) return;
    final delta = (elapsed - _lastElapsed).inMicroseconds / 1e6;
    _lastElapsed = elapsed;
    final dt = delta > 0.0 ? delta : 0.0;

    var cardDirty = false;
    var pillDirty = false;

    if (_width.step(dt)) cardDirty = true;
    if (_height.step(dt)) {
      cardDirty = true;
      _syncSubmenuArrow();
    }
    if (_pressLift.step(dt)) cardDirty = true;
    if (_rubberAnim.step(dt)) {
      final next =
          Offset.lerp(_rubberFrom, _rubberTarget, _rubberAnim.value) ??
          _rubberTarget;
      if (next != _rubberOffset) {
        _rubberOffset = next;
        cardDirty = true;
      }
    }

    if (_pillSlide.step(dt)) pillDirty = true;
    if (_pillPresence.step(dt)) pillDirty = true;
    if (_pillStretch.step(dt)) pillDirty = true;

    final closeFinished =
        _awaitingCloseSettle && !_width.isAnimating && !_height.isAnimating;
    if (closeFinished) {
      _awaitingCloseSettle = false;
    }

    if (!_hasActiveChannels) {
      _stopTicker();
    }

    if (cardDirty) {
      _emitCardChanged();
    }
    if (pillDirty) {
      _syncPillVisible();
      pillSignal.notify();
    }
    if (closeFinished && !_disposed) {
      onCloseSettled();
    }
  }

  void dispose() {
    _disposed = true;
    _awaitingCloseSettle = false;
    _ticker?.dispose();
    _ticker = null;
    cardSignal.dispose();
    pillSignal.dispose();
    pillVisible.dispose();
    submenuArrowTurns.dispose();
  }
}

// ───────────────────── 5. 单阶段布局几何承载 ─────────────────────

/// 在首帧单一布局阶段由 [_RenderMenuListBox] 与 [_RenderMenuPositionBox] 同步填充的几何数据，
/// 供 [RenderMenuMorphBox] 与 [_AppMenuState] 直接读取，消除双阶段测量与 Frame-1 重建。
class _MenuLayoutMetrics {
  Size menuSize = Size.zero;
  double contentHeight = 0.0;
  Rect targetRect = Rect.zero;
  double alignX = -1.0;
  bool openUp = false;
  double liftSpan = 0.04;
  bool isScrollable = false;
  List<Rect> itemRects = const <Rect>[];
  bool hasLayout = false;

  double get alignY => openUp ? 1.0 : -1.0;

  void updatePlacement({
    required Size cardSize,
    required Rect anchor,
    required Size overlaySize,
    required bool centerHorizontally,
  }) {
    const margin = 8.0;
    final maxX = math.max(margin, overlaySize.width - cardSize.width - margin);
    final double x;
    if (centerHorizontally) {
      x = (anchor.center.dx - cardSize.width * 0.5).clamp(margin, maxX);
      final focalRatio =
          ((anchor.center.dx - x) / math.max(1.0, cardSize.width)).clamp(
            0.0,
            1.0,
          );
      alignX = focalRatio * 2.0 - 1.0;
    } else {
      final alignRight = anchor.center.dx > overlaySize.width * 0.5;
      alignX = alignRight ? 1.0 : -1.0;
      x = (alignRight ? anchor.right - cardSize.width : anchor.left).clamp(
        margin,
        maxX,
      );
    }

    var y = anchor.top;
    var nextOpenUp = false;
    if (y + cardSize.height > overlaySize.height - margin) {
      final above = anchor.bottom - cardSize.height;
      if (above >= margin) {
        y = above;
        nextOpenUp = true;
      } else {
        y = math.max(margin, overlaySize.height - cardSize.height - margin);
      }
    }

    menuSize = cardSize;
    openUp = nextOpenUp;
    targetRect = Offset(x, y) & cardSize;
    liftSpan = (0.025 + 4.0 / math.max(140.0, targetRect.longestSide)).clamp(
      0.032,
      0.048,
    );
    isScrollable = contentHeight > cardSize.height + 1.0;
    hasLayout = true;
  }
}

// ───────────────────────── 6. 菜单主控件 ─────────────────────────

class _AppMenu<T> extends StatefulWidget {
  const _AppMenu({
    super.key,
    required this.session,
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
    this.onMorphProgress,
    required this.onDismissed,
    required this.onEntryDisposeReady,
  });

  final _MenuSession session;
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
  final ValueNotifier<double>? onMorphProgress;
  final ValueChanged<T?> onDismissed;
  final void Function({bool deferHostCleanup}) onEntryDisposeReady;

  @override
  State<_AppMenu<T>> createState() => _AppMenuState<T>();
}

class _AppMenuState<T> extends State<_AppMenu<T>>
    with SingleTickerProviderStateMixin {
  static const double _submenuExtraWidth = 24.0;
  static const double _submenuRecedeScale = 0.04;
  static const double _submenuRecedeDim = 0.10;
  static const Duration _submenuDwellDuration = Duration(milliseconds: 380);

  final GlobalKey _morphBoxKey = GlobalKey();
  final GlobalKey _cardHitKey = GlobalKey();
  final ScrollController _scrollController = ScrollController();
  final _MenuLayoutMetrics _layoutMetrics = _MenuLayoutMetrics();
  final ValueNotifier<int?> _highlightedIndex = ValueNotifier<int?>(null);
  final ValueNotifier<int?> _hiddenItemIndex = ValueNotifier<int?>(null);
  final ValueNotifier<double> _childMorphProgress = ValueNotifier<double>(0.0);

  late final _MenuMotionEngine _engine = _MenuMotionEngine(
    this,
    onCardChanged: _syncAnchorMorph,
    onCloseSettled: _onCloseAnimationSettled,
  );

  // 可在原地反转重开时更新的会话配置字段。
  late List<AppMenuItem<T>> _items = widget.items;
  late double _maxHeight = widget.maxHeight;
  late Rect _anchor = widget.anchor;
  late double _anchorRadius = widget.anchorRadius;
  late double _minWidth = widget.minWidth;
  late Size _overlaySize = widget.overlaySize;
  late bool _centerHorizontally = widget.centerHorizontally;
  late ValueChanged<T?> _onDismissed = widget.onDismissed;

  Timer? _submenuDwellTimer;
  _MenuSession? _childSession;
  Widget? _childMenu;
  double _coveredSubmenuTop = 0.0;
  bool _suppressPrimaryOutsideDismiss = false;
  late bool _openedByDwell = widget.openedByDwell;

  double _closePeakMorph = 1.0;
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
  bool _globalRouterAttached = false;
  bool _tickersEnabled = true;

  bool get _hasOpenChild =>
      _childSession != null &&
      !_childSession!.closing &&
      !_childSession!.cleaned;

  double _effectiveFadeMorph() {
    final raw = _engine.rawMorphProgress;
    if (!_closing) return raw;
    if (raw < _closePeakMorph) {
      _closePeakMorph = raw;
    }
    return _closePeakMorph;
  }

  /// 抵消子菜单宽度形变（`dx = finalLocalRect.left`）对首行右侧箭头与尾标产生的水平位移，
  /// 使右对齐子菜单展开/收起及弹簧过冲全程箭头水平锁死，仅原地旋转。
  double _computeSubmenuTrailingShiftX() {
    if (_closingWithParent || !_layoutMetrics.hasLayout) return 0.0;
    final target = _layoutMetrics.targetRect;
    final wxRect = math.max(0.0, _engine.widthMorph);
    final activeAnchor = _closing ? _anchor : (widget.openAnchor ?? _anchor);
    final baseWidth = lerpDouble(activeAnchor.width, target.width, wxRect)!;
    final rawAvg = _engine.rawMorphProgress;
    final openScale = _closing
        ? 1.0
        : (lerpDouble(widget.openContentScale, 1.0, rawAvg) ?? 1.0);
    return baseWidth / math.max(0.1, openScale) - target.width;
  }

  void _syncAnchorMorph() {
    if (widget.isSubmenu) {
      widget.onMorphProgress?.value = _engine.rawMorphProgress;
      return;
    }
    if (!mounted ||
        !identical(widget.session.coordinator?.activeSession, widget.session)) {
      return;
    }
    widget.session.anchorHandle?.setMorphProgress(_effectiveFadeMorph());
  }

  void _onCloseAnimationSettled() {
    if (!_disposed && mounted && _closing) {
      widget.onEntryDisposeReady();
    }
  }

  void _onSessionCleaned() {
    if (_disposed) return;
    _engine.notifyCleaned();
  }

  @override
  void initState() {
    super.initState();
    widget.session.state = this;
    widget.session.detachPendingPointerListener();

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
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_disposed && mounted) {
          widget.onEntryDisposeReady();
        }
      });
      return;
    }

    _attachGlobalPointerRouter();
    _setupDragHandoff(widget.dragPointer);
    _engine.startOpen(
      fromWidth: 0.0,
      widthVelocity: 0.0,
      fromHeight: 0.0,
      heightVelocity: 0.0,
    );
  }

  void _setupDragHandoff(int? dragPointer) {
    if (dragPointer != null && !widget.session.dragPointerEnded) {
      _handoffPointer = dragPointer;
      _activePointer = dragPointer;
      final handoff = widget.session.anchorHandle?.takePendingDrag(dragPointer);
      if (handoff != null) {
        _handoffPosition = handoff.globalPosition;
      } else {
        final hostBox = widget.resolveHostRenderBox();
        _handoffPosition =
            hostBox != null && hostBox.attached && hostBox.hasSize
            ? hostBox.localToGlobal(_anchor.center)
            : _anchor.center;
      }
      _suppressInitialHoverHaptic = true;
      // 长按触发瞬间统一下发唯一一次轻触震动，避免后续初次落入菜单项再重复震动。
      _hapticTick();
      _engine.setPressLift(1.0);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _applyInitialHandoffHover();
      });
    } else if (dragPointer != null) {
      widget.session.anchorHandle?.clearPendingDrag(pointer: dragPointer);
    }
  }

  void _applyInitialHandoffHover() {
    if (_disposed ||
        !mounted ||
        _closing ||
        _committed ||
        _handoffPointer == null ||
        _hoveredIndex != null ||
        !_layoutMetrics.hasLayout ||
        _layoutMetrics.isScrollable ||
        _handoffPosition == null) {
      return;
    }
    final local = _toMenuLocal(_handoffPosition!, useVisualTransform: false);
    final initialHit = local != null ? _hitSelectableIndex(local) : null;
    if (initialHit != null) {
      _suppressInitialHoverHaptic = false;
      _hoveredIndex = initialHit;
      _highlightedIndex.value = initialHit;
      _engine.showPillAt(_layoutMetrics.itemRects[initialHit], immediate: true);
    }
  }

  /// 收起中途重点同一按钮：原地反转当前弹簧控制器，保留连续几何与余速。
  void reverseReopen({
    required List<AppMenuItem<T>> items,
    required double maxHeight,
    required Rect anchor,
    required double anchorRadius,
    required double minWidth,
    required Size overlaySize,
    required int? dragPointer,
    required bool centerHorizontally,
    required ValueChanged<T?> onDismissed,
  }) {
    if (_disposed || !mounted) return;
    final needsWidgetRebuild =
        _items != items ||
        _maxHeight != maxHeight ||
        _anchor != anchor ||
        _anchorRadius != anchorRadius ||
        _minWidth != minWidth ||
        _overlaySize != overlaySize ||
        _centerHorizontally != centerHorizontally;

    _items = items;
    _maxHeight = maxHeight;
    _anchor = anchor;
    _anchorRadius = anchorRadius;
    _minWidth = minWidth;
    _overlaySize = overlaySize;
    _centerHorizontally = centerHorizontally;
    _onDismissed = onDismissed;

    _closing = false;
    _committed = false;
    _closingWithParent = false;
    _closePeakMorph = 1.0;
    _hoveredIndex = null;
    _pressedScrollableIndex = null;
    _highlightedIndex.value = null;

    _attachGlobalPointerRouter();
    _setupDragHandoff(dragPointer);
    _engine.startOpen();

    if (needsWidgetRebuild) {
      setState(() {});
    }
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
        _onPointerMove(event);
      } else if (event is PointerUpEvent) {
        _handoffPointer = null;
        _handoffPosition = null;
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
    if (!_layoutMetrics.hasLayout) return false;
    final morphRo = _morphBoxKey.currentContext?.findRenderObject();
    if (morphRo is RenderMenuMorphBox && morphRo.attached && morphRo.hasSize) {
      return morphRo.containsGlobalPosition(globalPosition);
    }
    final ro = _cardHitKey.currentContext?.findRenderObject();
    if (ro is! RenderBox || !ro.attached || !ro.hasSize) {
      return false;
    }
    return ro.paintBounds.contains(ro.globalToLocal(globalPosition));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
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
      _engine.stopAll();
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
    if (oldWidget.items != widget.items) {
      _items = widget.items;
      if (_hoveredIndex != null && _hoveredIndex! >= _items.length) {
        _hoveredIndex = null;
        _highlightedIndex.value = null;
        _engine.hidePill();
      }
      if (_pressedScrollableIndex != null &&
          _pressedScrollableIndex! >= _items.length) {
        _pressedScrollableIndex = null;
        _highlightedIndex.value = null;
      }
    }
    if (oldWidget.maxHeight != widget.maxHeight) {
      _maxHeight = widget.maxHeight;
    }
    if (oldWidget.anchor != widget.anchor) {
      _anchor = widget.anchor;
    }
    if (oldWidget.anchorRadius != widget.anchorRadius) {
      _anchorRadius = widget.anchorRadius;
    }
    if (oldWidget.minWidth != widget.minWidth) {
      _minWidth = widget.minWidth;
    }
    if (oldWidget.overlaySize != widget.overlaySize) {
      _overlaySize = widget.overlaySize;
    }
    if (oldWidget.centerHorizontally != widget.centerHorizontally) {
      _centerHorizontally = widget.centerHorizontally;
    }
    if (oldWidget.onDismissed != widget.onDismissed) {
      _onDismissed = widget.onDismissed;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _detachGlobalPointerRouter();
    widget.session.detachPendingPointerListener();
    widget.session.detachFallbackRouteListeners();
    widget.session._removeHistoryEntry(defer: true);
    if (!_committed && !widget.session.closing) {
      _onDismissed(null);
    }
    _childSession?.cleanupEntry(deferHostCleanup: true);
    _childSession = null;
    if (!widget.isSubmenu) {
      final coord = widget.session.coordinator;
      final isOwner =
          coord == null ||
          identical(coord.activeSession, widget.session) ||
          identical(coord.activeSession?.state, this) ||
          coord.activeSession == null;
      if (isOwner) {
        final handle = widget.session.anchorHandle;
        if (handle != null) {
          if (_isInBuildPhase()) {
            Future<void>.microtask(() {
              final active = coord?.activeSession;
              if (active == null || !identical(active.anchorHandle, handle)) {
                handle.setMorphProgress(0.0);
              }
            });
          } else {
            handle.setMorphProgress(0.0);
          }
        }
        if (coord != null && identical(coord.activeSession?.state, this)) {
          coord.activeSession?.state = null;
          coord.activeSession = null;
        }
      }
    }
    if (identical(widget.session.state, this)) {
      widget.session.state = null;
    }
    _submenuDwellTimer?.cancel();
    _engine.dispose();
    _highlightedIndex.dispose();
    _hiddenItemIndex.dispose();
    _childMorphProgress.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _pushSubmenu(int index, AppMenuItem<T> item, {int? dwellPointer}) {
    if (_committed || _closing || !mounted || _hasOpenChild) return;
    if (!_layoutMetrics.hasLayout ||
        index < 0 ||
        index >= _layoutMetrics.itemRects.length) {
      return;
    }
    final target = _layoutMetrics.targetRect;
    final scrollY = _scrollController.hasClients
        ? _scrollController.offset
        : 0.0;
    final rowRect = _layoutMetrics.itemRects[index];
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
    _engine.hidePill();

    final childItems = <AppMenuItem<T>>[
      item,
      AppMenuItem<T>.divider(),
      ...item.children!,
    ];
    final childKey = GlobalKey<_AppMenuState<T>>();
    late final _MenuSession childSession;
    childSession = _MenuSession(
      coordinator: null,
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
          _hiddenItemIndex.value = null;
          setState(() {
            _childSession = null;
            _childMenu = null;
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
      maxHeight: _maxHeight,
      anchor: restAnchorRect,
      openAnchor: visualStart.rect,
      parentAnchor: _anchor,
      openContentScale: visualStart.scale,
      anchorRadius: 20.0,
      minWidth: target.width + _submenuExtraWidth,
      overlaySize: _overlaySize,
      layerLink: widget.layerLink,
      resolveHostRenderBox: widget.resolveHostRenderBox,
      dragPointer: dwellPointer,
      centerHorizontally: false,
      isSubmenu: true,
      openedByDwell: dwellPointer != null,
      isParentClosing: () => _closing || widget.session.closing,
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
    _hiddenItemIndex.value = index;
    setState(() {
      _childSession = childSession;
      _childMenu = childWidget;
      _coveredSubmenuTop = rowTopInCard;
    });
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
    bool includeRubber = true,
  }) {
    if (!_layoutMetrics.hasLayout) return null;
    final scrollY = _scrollController.hasClients
        ? _scrollController.offset
        : 0.0;
    if (useVisualTransform) {
      final morphRo = _morphBoxKey.currentContext?.findRenderObject();
      if (morphRo is RenderMenuMorphBox &&
          morphRo.attached &&
          morphRo.hasSize) {
        final childLocal = morphRo.globalToChildLocal(
          globalPosition,
          includeRubber: includeRubber,
        );
        if (childLocal != null) {
          return childLocal + Offset(0, scrollY);
        }
      }
    }
    // 长按交接初帧期间按未缩放的目标菜单坐标映射，避免静止/微抖动手指误命中下方菜单项。
    final hostBox = widget.resolveHostRenderBox();
    final inHost = hostBox != null && hostBox.attached && hostBox.hasSize
        ? hostBox.globalToLocal(globalPosition)
        : globalPosition;
    return inHost -
        _layoutMetrics.targetRect.topLeft -
        (includeRubber ? _engine.rubberOffset : Offset.zero) +
        Offset(0, scrollY);
  }

  int? _nearestSelectable(int around, {required bool preferAbove}) {
    if (preferAbove) {
      for (var i = around - 1; i >= 0; i--) {
        if (!_items[i].isDivider && _items[i].enabled) return i;
      }
      for (var i = around + 1; i < _items.length; i++) {
        if (!_items[i].isDivider && _items[i].enabled) return i;
      }
    } else {
      for (var i = around + 1; i < _items.length; i++) {
        if (!_items[i].isDivider && _items[i].enabled) return i;
      }
      for (var i = around - 1; i >= 0; i--) {
        if (!_items[i].isDivider && _items[i].enabled) return i;
      }
    }
    return null;
  }

  int? _hitSelectableIndex(Offset local) {
    final menuSize = _layoutMetrics.menuSize;
    final itemRects = _layoutMetrics.itemRects;
    if (menuSize.isEmpty || itemRects.length != _items.length) {
      return null;
    }
    if (local.dx < 0 ||
        local.dx > menuSize.width ||
        local.dy < 0 ||
        local.dy > menuSize.height) {
      return null;
    }
    for (var i = 0; i < itemRects.length; i++) {
      final rect = itemRects[i];
      if (!rect.contains(local)) continue;
      final item = _items[i];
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
    if (!_layoutMetrics.isScrollable) {
      _highlightedIndex.value = nextIndex;
    }
    if (nextIndex != null) {
      final shouldHaptic = hapticOnSwitch && !_suppressInitialHoverHaptic;
      _suppressInitialHoverHaptic = false;
      if (shouldHaptic) _hapticTick();
      _engine.showPillAt(
        _layoutMetrics.itemRects[nextIndex],
        immediate: wasNull,
      );
      final pointer = _activePointer;
      final item = _items[nextIndex];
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
          _engine.setPressLift(0.0);
          _engine.springRubberHome();
          _pushSubmenu(nextIndex, item, dwellPointer: pointer);
        });
      }
    } else {
      _engine.hidePill();
    }
  }

  void _commitSelection(int index) {
    if (_committed || !mounted || index < 0 || index >= _items.length) {
      return;
    }
    final item = _items[index];
    if (item.isDivider || !item.enabled) return;
    if (widget.isSubmenu && index == 0) {
      // 长按停留刚把二级菜单展开就立刻在标题上松手：保持展开，同时清掉按压残留选中框。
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
      _onDismissed(picked);
      widget.onEntryDisposeReady(deferHostCleanup: defer);
      return;
    }
    if (_closing) {
      _onDismissed(picked);
      return;
    }
    _closePeakMorph = _engine.rawMorphProgress;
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
    _onDismissed(picked);

    final hasStarted =
        _layoutMetrics.hasLayout &&
        (_engine.widthMorph.abs() > 0.001 || _engine.heightMorph.abs() > 0.001);
    if (immediate || !hasStarted || !_tickersEnabled) {
      _engine.stopAll(resetPill: !defer);
      widget.onEntryDisposeReady(deferHostCleanup: defer);
      return;
    }

    _engine.hidePill(fast: true);
    _engine.setPressLift(0.0);
    _engine.springRubberHome();
    _engine.startClose();
  }

  void _onPointerDown(PointerDownEvent event) {
    if (_committed) return;
    if (event.kind == PointerDeviceKind.mouse &&
        (event.buttons & kPrimaryButton == 0)) {
      return;
    }
    final local = _toMenuLocal(event.position);
    if (local == null) return;

    _activePointer = event.pointer;
    _engine.setPressLift(1.0);
    if (_layoutMetrics.isScrollable ||
        _layoutMetrics.itemRects.length != _items.length) {
      return;
    }
    final hit = _hitSelectableIndex(local);
    _engine.setRubberDirect(Offset.zero);
    _updateHoverState(hit, hapticOnSwitch: hit != null);
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (_activePointer != event.pointer ||
        _committed ||
        _layoutMetrics.isScrollable) {
      return;
    }
    // 用不含橡皮筋偏移的基准坐标计算越界量，避免偏移写回后再反算形成负反馈抖动。
    final local = _toMenuLocal(
      event.position,
      useVisualTransform: _handoffPointer != event.pointer,
      includeRubber: false,
    );
    final menuSize = _layoutMetrics.menuSize;
    if (local == null || menuSize.isEmpty) return;

    final inside =
        local.dx >= 0 &&
        local.dx <= menuSize.width &&
        local.dy >= 0 &&
        local.dy <= menuSize.height;

    if (inside) {
      _engine.setRubberDirect(Offset.zero);
      _engine.setPressLift(1.0);
      final hit = _hitSelectableIndex(local);
      final isTouch =
          event.kind == PointerDeviceKind.touch ||
          event.kind == PointerDeviceKind.stylus;
      _updateHoverState(hit, hapticOnSwitch: isTouch && hit != null);
      return;
    }

    // 从触发按钮按住下拉/上拉进入菜单途中，手指仍在按钮与菜单缝隙时不施加橡皮筋。
    final inAnchorGap = _layoutMetrics.openUp
        ? local.dy > menuSize.height && local.dy <= menuSize.height + 24
        : local.dy < 0 && local.dy >= -24;
    if (_handoffPointer == event.pointer &&
        _hoveredIndex == null &&
        inAnchorGap &&
        local.dx >= -14 &&
        local.dx <= menuSize.width + 14) {
      return;
    }

    // 滑出菜单边界：取消候选高亮，对整卡施加微橡皮筋张力跟随动效。
    _updateHoverState(null, hapticOnSwitch: false);
    final ox = local.dx < 0
        ? local.dx
        : (local.dx > menuSize.width ? local.dx - menuSize.width : 0.0);
    final oy = local.dy < 0
        ? local.dy
        : (local.dy > menuSize.height ? local.dy - menuSize.height : 0.0);
    _engine.setRubberDirect(
      Offset(_rubberDelta(ox, 8.0), _rubberDelta(oy, 10.0)),
    );
    _engine.setPressLift(1.0);
  }

  void _onPointerUp(PointerUpEvent event) {
    if (_activePointer != event.pointer) return;
    _submenuDwellTimer?.cancel();
    _activePointer = null;
    final picked = _hoveredIndex;
    _engine.springRubberHome();
    _engine.setPressLift(0.0);
    if (_layoutMetrics.isScrollable) return;
    if (picked != null) {
      _suppressNextTileTap = true;
      Future<void>.microtask(() => _suppressNextTileTap = false);
      _commitSelection(picked);
      return;
    }
    _updateHoverState(null, hapticOnSwitch: false);
  }

  void _onPointerCancel(PointerCancelEvent event) {
    if (_activePointer != event.pointer) return;
    _submenuDwellTimer?.cancel();
    _activePointer = null;
    _engine.springRubberHome();
    _engine.setPressLift(0.0);
    _updateHoverState(null, hapticOnSwitch: false);
  }

  void _onMouseHover(PointerEvent event) {
    if (_activePointer != null || _layoutMetrics.isScrollable || _committed) {
      return;
    }
    if (!_layoutMetrics.hasLayout ||
        _layoutMetrics.itemRects.length != _items.length) {
      return;
    }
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
    if (widget.session.cleaned || (_closing && !_layoutMetrics.hasLayout)) {
      return const SizedBox.shrink();
    }
    final divider = Theme.of(context).dividerTheme;
    final scheme = Theme.of(context).colorScheme;
    final maxCardWidth = math.max(1.0, _overlaySize.width - 16.0);
    final effectiveMinWidth = math.min(_minWidth, maxCardWidth);
    final effectiveMaxHeight = math.min(
      _maxHeight,
      math.max(96.0, _overlaySize.height - 16.0),
    );

    final menuStack = Stack(
      children: <Widget>[
        Positioned.fill(
          child: IgnorePointer(
            child: ValueListenableBuilder<bool>(
              valueListenable: _engine.pillVisible,
              builder: (context, visible, _) {
                if (!visible) return const SizedBox.shrink();
                return CustomPaint(
                  painter: _MenuPillPainter(
                    engine: _engine,
                    primaryColor: scheme.primary,
                  ),
                );
              },
            ),
          ),
        ),
        _MenuListBox(
          minWidth: effectiveMinWidth,
          metrics: _layoutMetrics,
          hiddenIndexListenable: _hiddenItemIndex,
          children: <Widget>[
            for (var i = 0; i < _items.length; i++)
              _buildItemContent(divider, i),
          ],
        ),
      ],
    );

    final cardMaterial = Material(
      type: MaterialType.transparency,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: maxCardWidth,
          maxHeight: effectiveMaxHeight,
        ),
        child: SingleChildScrollView(
          controller: _scrollController,
          child: menuStack,
        ),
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
        engine: _engine,
        metrics: _layoutMetrics,
        config: _MenuMorphConfig(
          isClosing: () => _closing,
          isClosingWithParent: () => _closingWithParent,
          isCleaned: () => widget.session.cleaned,
          getClosePeakMorph: _effectiveFadeMorph,
          anchor: _anchor,
          openAnchor: widget.openAnchor,
          parentAnchor: widget.parentAnchor,
          openContentScale: widget.openContentScale,
          anchorRadius: _anchorRadius,
          cardRadius: 20.0,
          isSubmenu: widget.isSubmenu,
          cardColor: scheme.surfaceContainerLowest,
          borderColor: scheme.outlineVariant,
        ),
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
                alignment: _layoutMetrics.alignX >= 0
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

    final placedCard = _MenuPositionLayout(
      anchor: _anchor,
      overlaySize: _overlaySize,
      centerHorizontally: _centerHorizontally,
      maxWidth: maxCardWidth,
      maxHeight: effectiveMaxHeight,
      metrics: _layoutMetrics,
      child: primaryCardVisual,
    );

    final layerLink = widget.layerLink;
    final Widget positionedCard = Positioned.fill(
      child: layerLink != null
          ? CompositedTransformFollower(
              link: layerLink,
              showWhenUnlinked: false,
              offset: Offset.zero,
              child: placedCard,
            )
          : placedCard,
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
    final item = _items[index];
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
      isScrollable: () => _layoutMetrics.isScrollable,
      arrowTurns: isSubmenuHeader ? _engine.submenuArrowTurns : null,
      trailingShiftListenable: isSubmenuHeader ? _engine.cardSignal : null,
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
        if (!_layoutMetrics.isScrollable || _committed || !mounted) return;
        _pressedScrollableIndex = pressed ? index : null;
        _highlightedIndex.value = _pressedScrollableIndex;
      },
    );
  }
}

// ───────────────────── 7. 单阶段布局 RenderObject ─────────────────────

class _MenuListParentData extends ContainerBoxParentData<RenderBox> {}

/// 单次布局同时算齐自然宽度、各条目精确 [Rect] 与总高度，彻底替代 `IntrinsicWidth` + N 个 `GlobalKey`。
class _MenuListBox extends MultiChildRenderObjectWidget {
  const _MenuListBox({
    required this.minWidth,
    required this.metrics,
    required this.hiddenIndexListenable,
    required super.children,
  });

  final double minWidth;
  final _MenuLayoutMetrics metrics;
  final ValueListenable<int?> hiddenIndexListenable;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMenuListBox(minWidth, metrics, hiddenIndexListenable);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderMenuListBox renderObject,
  ) {
    renderObject
      ..minWidth = minWidth
      ..metrics = metrics
      ..hiddenIndexListenable = hiddenIndexListenable;
  }
}

class _RenderMenuListBox extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _MenuListParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _MenuListParentData> {
  _RenderMenuListBox(this._minWidth, this.metrics, this._hiddenIndexListenable);

  static const double _verticalPadding = 4.0;

  double _minWidth;
  set minWidth(double value) {
    if (_minWidth == value) return;
    _minWidth = value;
    markNeedsLayout();
  }

  _MenuLayoutMetrics metrics;

  ValueListenable<int?> _hiddenIndexListenable;
  set hiddenIndexListenable(ValueListenable<int?> value) {
    if (identical(_hiddenIndexListenable, value)) return;
    if (attached) {
      _hiddenIndexListenable.removeListener(markNeedsPaint);
    }
    _hiddenIndexListenable = value;
    if (attached) {
      _hiddenIndexListenable.addListener(markNeedsPaint);
    }
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _hiddenIndexListenable.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _hiddenIndexListenable.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _MenuListParentData) {
      child.parentData = _MenuListParentData();
    }
  }

  @override
  void performLayout() {
    final maxW = constraints.maxWidth.isFinite
        ? constraints.maxWidth
        : double.infinity;
    final effectiveMinW = maxW.isFinite ? math.min(_minWidth, maxW) : _minWidth;
    var widest = effectiveMinW;
    var child = firstChild;
    while (child != null) {
      final intrinsicW = child.getMaxIntrinsicWidth(double.infinity);
      if (intrinsicW.isFinite && intrinsicW > widest) {
        widest = intrinsicW;
      }
      child = (child.parentData! as _MenuListParentData).nextSibling;
    }
    final resolvedWidth = maxW.isFinite
        ? widest.clamp(effectiveMinW, maxW)
        : widest;
    final childConstraints = BoxConstraints.tightFor(width: resolvedWidth);

    final rects = <Rect>[];
    var y = _verticalPadding;
    child = firstChild;
    while (child != null) {
      child.layout(childConstraints, parentUsesSize: true);
      final pd = child.parentData! as _MenuListParentData;
      pd.offset = Offset(0.0, y);
      final h = child.size.height;
      rects.add(Rect.fromLTWH(0.0, y, resolvedWidth, h));
      y += h;
      child = pd.nextSibling;
    }

    final totalHeight = y + _verticalPadding;
    metrics.itemRects = rects;
    metrics.contentHeight = totalHeight;
    size = constraints.constrain(Size(resolvedWidth, totalHeight));
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);

  @override
  void paint(PaintingContext context, Offset offset) {
    final hiddenIndex = _hiddenIndexListenable.value;
    var index = 0;
    var child = firstChild;
    while (child != null) {
      final pd = child.parentData! as _MenuListParentData;
      if (index != hiddenIndex) {
        context.paintChild(child, pd.offset + offset);
      }
      index++;
      child = pd.nextSibling;
    }
  }
}

/// 在首帧同趟布局内读取卡片尺寸、计算目标锚定矩形并偏移子卡片，
/// 外部点击不命中自身，直接穿透给底层 [_MenuBarrier]。
class _MenuPositionLayout extends SingleChildRenderObjectWidget {
  const _MenuPositionLayout({
    required this.anchor,
    required this.overlaySize,
    required this.centerHorizontally,
    required this.maxWidth,
    required this.maxHeight,
    required this.metrics,
    required super.child,
  });

  final Rect anchor;
  final Size overlaySize;
  final bool centerHorizontally;
  final double maxWidth;
  final double maxHeight;
  final _MenuLayoutMetrics metrics;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMenuPositionBox(
        anchor,
        overlaySize,
        centerHorizontally,
        maxWidth,
        maxHeight,
        metrics,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderMenuPositionBox renderObject,
  ) {
    renderObject.updateProps(
      anchor: anchor,
      overlaySize: overlaySize,
      centerHorizontally: centerHorizontally,
      maxWidth: maxWidth,
      maxHeight: maxHeight,
      metrics: metrics,
    );
  }
}

class _RenderMenuPositionBox extends RenderShiftedBox {
  _RenderMenuPositionBox(
    this._anchor,
    this._overlaySize,
    this._centerHorizontally,
    this._maxWidth,
    this._maxHeight,
    this._metrics,
  ) : super(null);

  Rect _anchor;
  Size _overlaySize;
  bool _centerHorizontally;
  double _maxWidth;
  double _maxHeight;
  _MenuLayoutMetrics _metrics;

  void updateProps({
    required Rect anchor,
    required Size overlaySize,
    required bool centerHorizontally,
    required double maxWidth,
    required double maxHeight,
    required _MenuLayoutMetrics metrics,
  }) {
    final changed =
        _anchor != anchor ||
        _overlaySize != overlaySize ||
        _centerHorizontally != centerHorizontally ||
        _maxWidth != maxWidth ||
        _maxHeight != maxHeight ||
        !identical(_metrics, metrics);
    _anchor = anchor;
    _overlaySize = overlaySize;
    _centerHorizontally = centerHorizontally;
    _maxWidth = maxWidth;
    _maxHeight = maxHeight;
    _metrics = metrics;
    if (changed) {
      markNeedsLayout();
    }
  }

  @override
  void performLayout() {
    size = constraints.biggest;
    final child = this.child;
    if (child == null) return;
    child.layout(
      BoxConstraints(maxWidth: _maxWidth, maxHeight: _maxHeight),
      parentUsesSize: true,
    );
    _metrics.updatePlacement(
      cardSize: child.size,
      anchor: _anchor,
      overlaySize: _overlaySize,
      centerHorizontally: _centerHorizontally,
    );
    (child.parentData! as BoxParentData).offset = _metrics.targetRect.topLeft;
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      hitTestChildren(result, position: position);
}

// ───────────────────── 8. 渲染层容器形变盒 ─────────────────────

class _MenuMorphConfig {
  const _MenuMorphConfig({
    required this.isClosing,
    required this.isClosingWithParent,
    required this.isCleaned,
    required this.getClosePeakMorph,
    required this.anchor,
    this.openAnchor,
    this.parentAnchor,
    this.openContentScale = 1.0,
    required this.anchorRadius,
    required this.cardRadius,
    this.isSubmenu = false,
    required this.cardColor,
    required this.borderColor,
  });

  final bool Function() isClosing;
  final bool Function() isClosingWithParent;
  final bool Function() isCleaned;
  final double Function() getClosePeakMorph;
  final Rect anchor;
  final Rect? openAnchor;
  final Rect? parentAnchor;
  final double openContentScale;
  final double anchorRadius;
  final double cardRadius;
  final bool isSubmenu;
  final Color cardColor;
  final Color borderColor;

  bool visualPropsDiffer(_MenuMorphConfig other) =>
      anchor != other.anchor ||
      openAnchor != other.openAnchor ||
      parentAnchor != other.parentAnchor ||
      openContentScale != other.openContentScale ||
      anchorRadius != other.anchorRadius ||
      cardRadius != other.cardRadius ||
      isSubmenu != other.isSubmenu ||
      cardColor != other.cardColor ||
      borderColor != other.borderColor;
}

class _MenuMorphBox extends SingleChildRenderObjectWidget {
  const _MenuMorphBox({
    super.key,
    required this.engine,
    required this.metrics,
    required this.config,
    required super.child,
  });

  final _MenuMotionEngine engine;
  final _MenuLayoutMetrics metrics;
  final _MenuMorphConfig config;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      RenderMenuMorphBox._(engine, metrics, config);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderMenuMorphBox renderObject,
  ) {
    renderObject._updateProps(engine, metrics, config);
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
  final double shadowOffsetY;
  final double borderAlpha;
  final bool needsClip;
  final bool needsTransform;
  final bool isSettled;
}

/// 固定常量高斯模糊半径（仅插值透明度与纵向偏移）：
/// 等半径 `RRect` 配合常量 `MaskFilter.blur` 在 Impeller (`RRectBlurContents`) 与
/// Skia (`GrRRectBlurEffect`) 上均走单 pass 解析式 GPU 着色器，无分层色带且零逐帧重光栅化。
const double _kMenuShadowBlurRadius = 16.0;
const double _kMenuShadowSigma = 9.75; // Shadow.convertRadiusToSigma(16.0)

/// 在渲染层直接执行双轴弹簧容器形变（位置、宽高、圆角、固定 sigma 解析式阴影、内容缩放与最小化透明层），
/// 动画全过程零 Widget 重建与零布局重算，并作为菜单卡片唯一的 [RepaintBoundary]。
@visibleForTesting
class RenderMenuMorphBox extends RenderProxyBox {
  RenderMenuMorphBox._(this._engine, this._metrics, this._config);

  _MenuMotionEngine _engine;
  _MenuLayoutMetrics _metrics;
  _MenuMorphConfig _config;

  final LayerHandle<ClipRRectLayer> _clipLayer = LayerHandle<ClipRRectLayer>();
  final LayerHandle<TransformLayer> _transformLayer =
      LayerHandle<TransformLayer>();
  final LayerHandle<OpacityLayer> _opacityLayer = LayerHandle<OpacityLayer>();

  final Paint _fillPaint = Paint()..style = PaintingStyle.fill;
  final Paint _borderPaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.0;
  final Paint _shadowPaint = Paint()
    ..style = PaintingStyle.fill
    ..maskFilter = const MaskFilter.blur(BlurStyle.normal, _kMenuShadowSigma);

  @override
  bool get isRepaintBoundary => true;

  @override
  Rect get paintBounds {
    final frame = _computeMorphFrame();
    const shadowSpread = _kMenuShadowBlurRadius * 1.8 + 4.0;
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
  Offset get currentRubberOffset => _engine.rubberOffset;

  @visibleForTesting
  Alignment get alignment => Alignment(_metrics.alignX, _metrics.alignY);

  @visibleForTesting
  bool get isClipping => _computeMorphFrame().needsClip;

  @visibleForTesting
  bool get isSettled => _computeMorphFrame().isSettled;

  @visibleForTesting
  double get shadowAlpha => _computeMorphFrame().shadowAlpha;

  @visibleForTesting
  double get shadowBlurRadius => _kMenuShadowBlurRadius;

  void _updateProps(
    _MenuMotionEngine engine,
    _MenuLayoutMetrics metrics,
    _MenuMorphConfig config,
  ) {
    final engineChanged = !identical(_engine, engine);
    if (engineChanged && attached) {
      _engine.cardSignal.removeListener(markNeedsPaint);
    }
    _engine = engine;
    if (engineChanged && attached) {
      _engine.cardSignal.addListener(markNeedsPaint);
    }

    final changed =
        engineChanged ||
        !identical(_metrics, metrics) ||
        _config.visualPropsDiffer(config);

    _metrics = metrics;
    _config = config;

    if (changed) {
      markNeedsPaint();
    }
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _engine.cardSignal.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _engine.cardSignal.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  void dispose() {
    _engine.cardSignal.removeListener(markNeedsPaint);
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

  Offset? globalToChildLocal(
    Offset globalPosition, {
    bool includeRubber = true,
  }) {
    if (!attached || !hasSize) return null;
    final local = globalToLocal(globalPosition);
    final frame = _computeMorphFrame();
    final scale = frame.contentScale;
    if (scale <= 0.0) return null;
    final rubber = includeRubber ? Offset.zero : _engine.rubberOffset;
    final tx = frame.childTransform.storage[12] - rubber.dx;
    final ty = frame.childTransform.storage[13] - rubber.dy;
    return Offset((local.dx - tx) / scale, (local.dy - ty) / scale);
  }

  ({Rect rect, double scale}) visualChildRectInHost(Rect childLocalRect) {
    final frame = _computeMorphFrame();
    final scale = frame.contentScale;
    final tx = frame.childTransform.storage[12];
    final ty = frame.childTransform.storage[13];
    final targetRect = _metrics.targetRect;
    return (
      rect: Rect.fromLTWH(
        targetRect.left + tx + childLocalRect.left * scale,
        targetRect.top + ty + childLocalRect.top * scale,
        childLocalRect.width * scale,
        childLocalRect.height * scale,
      ),
      scale: scale,
    );
  }

  _MenuMorphFrame _computeMorphFrame() {
    final cfg = _config;
    final wx = _engine.widthMorph;
    final wy = _engine.heightMorph;
    final wxRect = math.max(0.0, wx);
    final wyRect = math.max(0.0, wy);
    final rawAvg = (wx + wy) * 0.5;
    final clampedAvg = rawAvg.clamp(0.0, 1.0);
    final closing = cfg.isClosing();
    final closingWithParent =
        cfg.isSubmenu && closing && cfg.isClosingWithParent();
    final submenuInline = cfg.isSubmenu && !closingWithParent;
    final fadeMorph = closing
        ? math.min(clampedAvg, cfg.getClosePeakMorph())
        : clampedAvg;

    final cleaned = cfg.isCleaned();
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

    final targetRect = _metrics.hasLayout
        ? _metrics.targetRect
        : (Offset.zero & (hasSize ? size : Size.zero));
    final targetSize = targetRect.size;
    final activeAnchor = closingWithParent
        ? (cfg.parentAnchor ?? cfg.anchor)
        : closing
        ? cfg.anchor
        : (cfg.openAnchor ?? cfg.anchor);
    final anchorLocal = activeAnchor.shift(-targetRect.topLeft);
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

    final interactiveScale = 1.0 + _metrics.liftSpan * _engine.pressLift;
    final rubber = _engine.rubberOffset;
    final alignX = _metrics.alignX;
    final alignY = _metrics.alignY;
    final ax = (alignX + 1.0) * 0.5;
    final ay = (alignY + 1.0) * 0.5;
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

    final clampedStartRadius = cfg.anchorRadius.clamp(
      0.0,
      math.min(activeAnchor.width, activeAnchor.height) * 0.5,
    );
    final rawRadius = lerpDouble(
      clampedStartRadius,
      cfg.cardRadius,
      clampedAvg,
    )!;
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
              : (lerpDouble(cfg.openContentScale, 1.0, clampedAvg) ?? 1.0))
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
        ? (alignY < 0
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
    final needsClip = _metrics.isScrollable || !isSettled;
    final needsTransform =
        (contentScale - 1.0).abs() > 1e-4 || dx.abs() > 1e-4 || dy.abs() > 1e-4;

    final shadowAlpha = lerpDouble(0.045, 0.15, clampedAvg)! * shellAlpha;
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
      _shadowPaint.color = Colors.black.withValues(alpha: frame.shadowAlpha);
      context.canvas.drawRRect(
        rrectPaint.shift(Offset(0.0, frame.shadowOffsetY)),
        _shadowPaint,
      );
    }

    _fillPaint.color = _config.cardColor.withValues(alpha: frame.shellAlpha);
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
      _borderPaint.color = _config.borderColor.withValues(
        alpha: frame.borderAlpha,
      );
      context.canvas.drawRRect(rrectPaint.deflate(0.5), _borderPaint);
    }
  }
}

// ───────────────────── 9. 高亮胶囊、菜单项与选择性遮罩 ─────────────────────

const double _kMenuPillHorizontalInset = 6.0;
const double _kMenuPillVerticalInset = 2.0;
const double _kMenuPillRadius = 14.0;
const double _kMenuPillFillAlpha = 0.11;
const double _kMenuPillRimAlpha = 0.18;
const double _kMenuPillRimWidth = 1.0;

class _MenuPillPainter extends CustomPainter {
  _MenuPillPainter({required this.engine, required this.primaryColor})
    : super(repaint: engine.pillSignal);

  final _MenuMotionEngine engine;
  final Color primaryColor;

  final Paint _fillPaint = Paint()..style = PaintingStyle.fill;
  final Paint _rimPaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = _kMenuPillRimWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final presence = engine.pillPresence.clamp(0.0, 1.0);
    if (presence <= 0.001 || engine.pillTo.isEmpty) return;
    final rect = engine.currentPillRect;
    if (rect.isEmpty) return;

    final stretch = engine.pillStretch.clamp(0.0, 1.0);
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
    // 外层菜单圆角 20dp，胶囊四边统一距外框 6dp，同心圆角取 20 - 6 = 14dp。
    final rrect = RRect.fromRectAndRadius(
      stretched,
      const Radius.circular(_kMenuPillRadius),
    );
    _fillPaint.color = primaryColor.withValues(
      alpha: _kMenuPillFillAlpha * presence,
    );
    canvas.drawRRect(rrect, _fillPaint);
    final rimAlpha = _kMenuPillRimAlpha * presence;
    if (rimAlpha > 0) {
      _rimPaint.color = primaryColor.withValues(alpha: rimAlpha);
      canvas.drawRRect(rrect, _rimPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _MenuPillPainter oldDelegate) =>
      !identical(oldDelegate.engine, engine) ||
      oldDelegate.primaryColor != primaryColor;
}

class _MenuTile<T> extends StatefulWidget {
  const _MenuTile({
    required this.item,
    required this.index,
    required this.highlightedIndex,
    required this.isScrollable,
    this.arrowTurns,
    this.trailingShiftListenable,
    this.resolveTrailingShiftX,
    required this.onTap,
    required this.onPressChanged,
  });

  final AppMenuItem<T> item;
  final int index;
  final ValueListenable<int?> highlightedIndex;
  final bool Function() isScrollable;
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
    final showCapsule = widget.isScrollable() && _hovered;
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
      // 屏蔽旧版 Material 水波纹与灰底阴影，高亮全权交给滑动/选择胶囊。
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
              color: showCapsule
                  ? scheme.primary.withValues(alpha: _kMenuPillFillAlpha)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(_kMenuPillRadius),
              border: Border.all(
                color: showCapsule
                    ? scheme.primary.withValues(alpha: _kMenuPillRimAlpha)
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

/// 选择性命中遮罩：拦截菜单外除 [DockRegionRegistry] 之外的一切触控并在按下时收起菜单；
/// 命中活跃 Dock 区域时直接放行切页。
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

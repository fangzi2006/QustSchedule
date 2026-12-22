/// Dock、触控按钮与锚定菜单三组件间的显式局部协作契约。
///
/// 彻底消灭模块级可变单例（`FloatingDockState._activeInstances`、
/// `activeAppMenuMorph`、`activeTactileDragStart`），所有跨组件协作
/// 仅允许经由本文件定义的局部作用域与句柄完成：
///  1. [DockHitRegion] / [DockRegionRegistry] / [DockRegionScope]：
///     由外壳作用域提供，供菜单遮罩判定 Dock 命中放行切页；
///  2. [MenuDragHandoff] / [MenuAnchorHandle]：
///     封装触发器定位、点对点形变淡出通知与下拉指针交接载荷；
///  3. [PageInteractionController] / [PageInteractionScope]：
///     统一承载页面 [LayerLink]、宿主 [RenderBox] 与页面活跃状态，
///     路由监听仅在 Scope 挂载一次，避免向每个按钮扩散 `ModalRoute.of` 订阅。
library;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';

import '../src/route_settled.dart'
    show RouteActivitySubscription, isRouteInteractive, peekModalRoute;

// ───────────────────────── 1. Dock 命中区域注册表 ─────────────────────────

/// 可被菜单遮罩查询命中的底部 Dock 区域契约。
abstract interface class DockHitRegion {
  /// 判断屏幕全局坐标 [globalPosition] 是否落在与 [route] 同属一页的活跃 Dock 内。
  bool containsGlobalPosition(
    Offset globalPosition, {
    ModalRoute<dynamic>? route,
  });
}

/// 作用域级 Dock 命中区域注册表（零静态全局状态）。
class DockRegionRegistry {
  final Set<DockHitRegion> _regions = <DockHitRegion>{};

  int get length => _regions.length;
  bool get isEmpty => _regions.isEmpty;

  /// 注册一个 [DockHitRegion]，返回幂等注销回调。
  VoidCallback register(DockHitRegion region) {
    _regions.add(region);
    var active = true;
    return () {
      if (!active) return;
      active = false;
      _regions.remove(region);
    };
  }

  /// 显式注销指定 [DockHitRegion]。
  void unregister(DockHitRegion region) {
    _regions.remove(region);
  }

  /// 判断全局坐标 [globalPosition] 是否命中任一与 [route] 同页的注册区域。
  bool hitTest(Offset globalPosition, {ModalRoute<dynamic>? route}) {
    for (final region in _regions) {
      if (region.containsGlobalPosition(globalPosition, route: route)) {
        return true;
      }
    }
    return false;
  }

  void clear() {
    _regions.clear();
  }
}

/// 将 [DockRegionRegistry] 注入外壳子树的无重绘作用域。
class DockRegionScope extends InheritedWidget {
  const DockRegionScope({
    super.key,
    required this.registry,
    required super.child,
  });

  final DockRegionRegistry registry;

  static DockRegionRegistry? maybeOf(
    BuildContext context, {
    bool listen = false,
  }) => listen
      ? context.dependOnInheritedWidgetOfExactType<DockRegionScope>()?.registry
      : context.getInheritedWidgetOfExactType<DockRegionScope>()?.registry;

  @override
  bool updateShouldNotify(covariant DockRegionScope oldWidget) =>
      !identical(oldWidget.registry, registry);
}

// ───────────────────────── 2. 菜单触发器锚点句柄 ─────────────────────────

/// 触控按钮向菜单移交“按住下拉直选”指针时的瞬时载荷。
@immutable
class MenuDragHandoff {
  const MenuDragHandoff({required this.pointer, required this.globalPosition});

  final int pointer;
  final Offset globalPosition;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MenuDragHandoff &&
          other.pointer == pointer &&
          other.globalPosition == globalPosition;

  @override
  int get hashCode => Object.hash(pointer, globalPosition);
}

/// 单个菜单触发按钮与锚定菜单之间的点对点协作句柄。
class MenuAnchorHandle {
  MenuAnchorHandle({required this.resolveAnchorBox, this.anchorRadius = 18.0});

  final RenderBox? Function() resolveAnchorBox;
  final double anchorRadius;

  /// 点对点形变进度（`0.0` 按钮完全可见 → `1.0` 菜单展开、按钮隐退）。
  final ValueNotifier<double> morphProgress = ValueNotifier<double>(0.0);

  MenuDragHandoff? _pendingDrag;
  bool _disposed = false;

  bool get isDisposed => _disposed;

  /// 当前已挂载且尺寸就绪的触发器 [RenderBox]。
  RenderBox? get anchorBox {
    if (_disposed) return null;
    final box = resolveAnchorBox();
    if (box == null || !box.attached || !box.hasSize) return null;
    return box;
  }

  MenuDragHandoff? get pendingDrag => _pendingDrag;

  void setPendingDrag(MenuDragHandoff? handoff) {
    if (_disposed) return;
    _pendingDrag = handoff;
  }

  /// 消费匹配 [pointer] 的下拉交接载荷（若 [pointer] 为 null 则直接取走当前载荷）。
  MenuDragHandoff? takePendingDrag(int? pointer) {
    final current = _pendingDrag;
    if (current == null) return null;
    if (pointer != null && current.pointer != pointer) return null;
    _pendingDrag = null;
    return current;
  }

  /// 清理未消费的下拉交接载荷。
  void clearPendingDrag({int? pointer}) {
    if (pointer == null || _pendingDrag?.pointer == pointer) {
      _pendingDrag = null;
    }
  }

  void setMorphProgress(double progress) {
    if (_disposed) return;
    final clamped = progress.clamp(0.0, 1.0);
    if (morphProgress.value != clamped) {
      morphProgress.value = clamped;
    }
  }

  void reset() {
    _pendingDrag = null;
    if (!_disposed && morphProgress.value != 0.0) {
      morphProgress.value = 0.0;
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _pendingDrag = null;
    morphProgress.dispose();
  }
}

// ───────────────────────── 3. 页面交互作用域 ─────────────────────────

/// 路由与标签页级统一交互控制器。
///
/// 集中承载页面 [LayerLink]、宿主 [RenderBox]、所属 [ModalRoute] 及组合后的活跃态；
/// 下游组件仅监听 [activeListenable] / [tickersEnabledListenable]，
/// 严禁各自调用 `ModalRoute.of(context)` 制造永久 `_ModalScopeStatus` 订阅。
class PageInteractionController {
  PageInteractionController._(this._state);

  _PageInteractionScopeState? _state;
  final ValueNotifier<bool> _active = ValueNotifier<bool>(true);
  final ValueNotifier<bool> _tickersEnabled = ValueNotifier<bool>(true);
  final ValueNotifier<bool> _routeCovered = ValueNotifier<bool>(false);

  LayerLink? get layerLink => _state?._layerLink;
  RenderBox? get hostRenderBox => _state?._hostRenderBox;
  ModalRoute<dynamic>? get modalRoute => _state?._modalRoute;
  ValueListenable<bool> get activeListenable => _active;
  bool get isActive => _active.value;
  ValueListenable<bool> get tickersEnabledListenable => _tickersEnabled;
  bool get tickersEnabled => _tickersEnabled.value;
  ValueListenable<bool> get routeCoveredListenable => _routeCovered;

  /// 当前路由是否已被上层新路由或弹窗覆盖（自身退场 pop 不视为被覆盖）。
  bool get isRouteCovered => _routeCovered.value;

  void _setActive(bool value) {
    if (_active.value != value) {
      _active.value = value;
    }
  }

  void _setTickersEnabled(bool value) {
    if (_tickersEnabled.value != value) {
      _tickersEnabled.value = value;
    }
  }

  void _setRouteCovered(bool value) {
    if (_routeCovered.value != value) {
      _routeCovered.value = value;
    }
  }

  void _detach() {
    _state = null;
    _active.dispose();
    _tickersEnabled.dispose();
    _routeCovered.dispose();
  }
}

/// 页面交互作用域：提供 [CompositedTransformTarget] 坐标系与单点路由活跃门控。
class PageInteractionScope extends StatefulWidget {
  const PageInteractionScope({
    super.key,
    required this.child,
    this.active = true,
    this.activeListenable,
  });

  final Widget child;
  final bool active;
  final ValueListenable<bool>? activeListenable;

  static PageInteractionController? maybeOf(
    BuildContext context, {
    bool listen = false,
  }) => listen
      ? context
            .dependOnInheritedWidgetOfExactType<_PageInteractionInherited>()
            ?.controller
      : context
            .getInheritedWidgetOfExactType<_PageInteractionInherited>()
            ?.controller;

  static bool isActiveOf(BuildContext context) =>
      maybeOf(context)?.isActive ?? true;

  @override
  State<PageInteractionScope> createState() => _PageInteractionScopeState();
}

class _PageInteractionInherited extends InheritedWidget {
  const _PageInteractionInherited({
    required this.controller,
    required super.child,
  });

  final PageInteractionController controller;

  @override
  bool updateShouldNotify(covariant _PageInteractionInherited oldWidget) =>
      !identical(oldWidget.controller, controller);
}

class _PageInteractionScopeState extends State<PageInteractionScope> {
  final GlobalKey _hostKey = GlobalKey(debugLabel: 'page-interaction-host');
  final LayerLink _layerLink = LayerLink();
  late final PageInteractionController _controller =
      PageInteractionController._(this);
  late final RouteActivitySubscription _routeActivity =
      RouteActivitySubscription(_syncEffectiveActive);

  PageInteractionController? _parent;
  ValueListenable<TickerModeData>? _tickerModeNotifier;
  bool _disposed = false;

  ModalRoute<dynamic>? get _modalRoute =>
      _routeActivity.route ?? _parent?.modalRoute;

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
    _controller._setActive(
      widget.active && (widget.activeListenable?.value ?? true),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextTicker = TickerMode.getValuesNotifier(context);
    if (!identical(nextTicker, _tickerModeNotifier)) {
      _tickerModeNotifier?.removeListener(_onTickerModeChanged);
      _tickerModeNotifier = nextTicker;
      _tickerModeNotifier!.addListener(_onTickerModeChanged);
    }
    _controller._setTickersEnabled(_tickerModeNotifier!.value.enabled);

    final nextParent = PageInteractionScope.maybeOf(context, listen: true);
    if (!identical(nextParent, _parent)) {
      _parent?.activeListenable.removeListener(_syncEffectiveActive);
      _parent?.routeCoveredListenable.removeListener(_syncEffectiveActive);
      _parent = nextParent;
      _parent?.activeListenable.addListener(_syncEffectiveActive);
      _parent?.routeCoveredListenable.addListener(_syncEffectiveActive);
    }

    // 路由监听仅在当前路由根 Scope 节点挂载一次；同路由嵌套 Scope 直接复用父级活跃信号，避免重复挂动画监听。
    final peekedRoute = peekModalRoute(context);
    final reuseParentRoute =
        _parent != null && identical(_parent!.modalRoute, peekedRoute);
    if (reuseParentRoute) {
      _routeActivity.detach();
    } else {
      _routeActivity.bind(ModalRoute.of(context));
    }
    _syncEffectiveActive();
  }

  @override
  void didUpdateWidget(covariant PageInteractionScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activeListenable != widget.activeListenable) {
      oldWidget.activeListenable?.removeListener(_syncEffectiveActive);
      widget.activeListenable?.addListener(_syncEffectiveActive);
    }
    _syncEffectiveActive();
  }

  void _onTickerModeChanged() {
    if (_disposed || !mounted) return;
    _controller._setTickersEnabled(_tickerModeNotifier?.value.enabled ?? true);
  }

  bool _computeEffectiveActive() {
    if (_disposed || !mounted) return false;
    if (!widget.active) return false;
    if (widget.activeListenable?.value == false) return false;
    if (_parent?.isActive == false) return false;
    return isRouteInteractive(_modalRoute);
  }

  bool _computeRouteCovered() {
    if (_disposed || !mounted) return false;
    if (_parent?.isRouteCovered == true) return true;
    final route = _modalRoute;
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

  void _syncEffectiveActive() {
    if (_disposed) return;
    _controller._setRouteCovered(_computeRouteCovered());
    _controller._setActive(_computeEffectiveActive());
  }

  @override
  void dispose() {
    _disposed = true;
    widget.activeListenable?.removeListener(_syncEffectiveActive);
    _parent?.activeListenable.removeListener(_syncEffectiveActive);
    _parent?.routeCoveredListenable.removeListener(_syncEffectiveActive);
    _tickerModeNotifier?.removeListener(_onTickerModeChanged);
    _routeActivity.detach();
    _controller._detach();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _PageInteractionInherited(
      controller: _controller,
      child: CompositedTransformTarget(
        key: _hostKey,
        link: _layerLink,
        child: widget.child,
      ),
    );
  }
}

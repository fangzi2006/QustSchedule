/// 已登录后的外壳：三页（课表 / 学业 / 设置）+ 底部悬浮 dock + 全局状态弹窗。
///
/// 切换架构（Stage 4.1）：
///  - **单一运动源横向轨道**（[_ShellPager]：`Stack` + `Transform.translate`）：
///    页面位移完全由 [FloatingDock.onPillProgress] 写入单一 `ValueNotifier<double>` 驱动；
///    外壳不注册横向手势，避免与课表页内部翻周手势冲突；
///  - **零 SnapshotWidget、零交互锁整树 setState**：彻底移除按压期同步光栅化与整树重建，
///    改由细粒度 `ValueNotifier<bool>` 局部更新各页 `Offstage`、`IgnorePointer` 与 `TickerMode`；
///  - **静止期离屏页 Offstage 隔离**：静止时非当前页开启 `Offstage` 隔绝布局、语义与合成，
///    滑动过渡期仅激活视口内及目标页；已构建页面常驻保活不丢滚动位置与状态；
///  - **首帧仅建课表页 + 空闲错峰预建**：首帧仅建课表页零冷启动回归，待首帧落稳且避开课表
///    邻周预热窗口后，在无活跃帧动画（`transientCallbackCount == 0`）的空闲窗口分两步错峰预建
///    学业页与设置页至 `Offstage`（零提前发网、零原生权限 IPC、零 `HomeShell` 整树重建）；若用户在
///    预建完成前先操作底栏，仍由预览提示（`onTargetIndexHint`）与切页提交（`onIndexSelected`）
///    即时兜底挂载。
library;

import 'dart:async' show Timer;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding;

import '../src/app_model.dart';
import '../src/reminder_service.dart';
import '../src/route_settled.dart' show peekModalRoute;
import '../src/widget_service.dart';
import '../widgets/app_menu.dart';
import '../widgets/app_snack_bar.dart';
import '../widgets/floating_dock.dart';
import '../widgets/interaction_scope.dart'
    show DockRegionRegistry, DockRegionScope, PageInteractionScope;
import '../widgets/status_popup.dart';
import 'academic_page.dart';
import 'debug_page.dart';
import 'schedule_page.dart';
import 'settings_page.dart';
import 'update_dialog.dart';

class HomeShell extends StatefulWidget {
  const HomeShell({
    super.key,
    required this.model,
    this.reminders,
    this.desktopWidgets,
  });

  final AppModel model;

  /// 课程提醒编排层（仅 Android 由 main 挂上来；测试里可以为 null）。
  final ReminderService? reminders;

  /// 桌面小组件编排层（仅 Android 由 main 挂上来；测试里可以为 null）。
  final DesktopWidgetService? desktopWidgets;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  static const Duration _kIdlePremountInitialDelay = Duration(
    milliseconds: 450,
  );
  static const Duration _kIdlePremountStepDelay = Duration(milliseconds: 250);
  static const Duration _kIdlePremountRetryDelay = Duration(milliseconds: 300);
  static const int _kMaxIdlePremountRetries = 4;

  static const List<FloatingDockItem> _items = <FloatingDockItem>[
    FloatingDockItem(
      icon: Icons.grid_view_outlined,
      activeIcon: Icons.grid_view_rounded,
      label: '课表',
    ),
    FloatingDockItem(
      icon: Icons.school_outlined,
      activeIcon: Icons.school_rounded,
      label: '学业',
    ),
    FloatingDockItem(
      icon: Icons.settings_outlined,
      activeIcon: Icons.settings_rounded,
      label: '设置',
    ),
  ];

  final ValueNotifier<int> _indexNotifier = ValueNotifier<int>(0);
  final GlobalKey<FloatingDockState> _dockKey = GlobalKey<FloatingDockState>();
  final GlobalKey<_ShellPagerState> _pagerKey = GlobalKey<_ShellPagerState>();
  final ValueNotifier<double> _dockOccupiedHeight = ValueNotifier<double>(0);
  final DockRegionRegistry _dockRegionRegistry = DockRegionRegistry();

  late int _lastUpdateReadyEvent;
  late int _lastUpdateErrorEvent;
  final ValueNotifier<bool> _academicBuiltNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _academicActiveNotifier = ValueNotifier<bool>(
    false,
  );
  final ValueNotifier<bool> _settingsBuiltNotifier = ValueNotifier<bool>(false);
  late Listenable _statusPopupListenable;

  int? _pendingMountIndex;
  bool _mountScheduled = false;
  bool _dockPointerActive = false;
  Timer? _idlePremountTimer;
  int _idlePremountGen = 0;
  int _idlePremountRetries = 0;
  ValueListenable<TickerModeData>? _tickerModeNotifier;

  int get _index => _indexNotifier.value;

  @override
  void initState() {
    super.initState();
    _statusPopupListenable = Listenable.merge(<Listenable>[
      widget.model.hints,
      widget.model.routeNotifier,
    ]);
    final flow = widget.model.updateFlow;
    _lastUpdateReadyEvent = flow.backgroundReadyEvent;
    _lastUpdateErrorEvent = flow.backgroundErrorEvent;
    flow.addListener(_onUpdateFlowChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _scheduleIdlePremount(_kIdlePremountInitialDelay);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _tickerModeNotifier = TickerMode.getValuesNotifier(context);
    if (_dockOccupiedHeight.value <= 0) {
      // 首次挂载前按同源安全区高度预置，消除冷启动 Frame 2 课表二次整表重建。
      _dockOccupiedHeight.value = FloatingDock.estimatedOccupiedHeight(context);
    }
  }

  @override
  void didUpdateWidget(covariant HomeShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.model != widget.model) {
      _statusPopupListenable = Listenable.merge(<Listenable>[
        widget.model.hints,
        widget.model.routeNotifier,
      ]);
    }
    if (oldWidget.model.updateFlow != widget.model.updateFlow) {
      oldWidget.model.updateFlow.removeListener(_onUpdateFlowChanged);
      final flow = widget.model.updateFlow;
      _lastUpdateReadyEvent = flow.backgroundReadyEvent;
      _lastUpdateErrorEvent = flow.backgroundErrorEvent;
      flow.addListener(_onUpdateFlowChanged);
    }
  }

  @override
  void dispose() {
    _cancelIdlePremount();
    _indexNotifier.dispose();
    _academicBuiltNotifier.dispose();
    _academicActiveNotifier.dispose();
    _settingsBuiltNotifier.dispose();
    widget.model.updateFlow.removeListener(_onUpdateFlowChanged);
    _dockOccupiedHeight.dispose();
    _dockRegionRegistry.clear();
    super.dispose();
  }

  void _onUpdateFlowChanged() {
    if (!mounted) return;
    final flow = widget.model.updateFlow;
    final isTopRoute = peekModalRoute(context)?.isCurrent ?? true;

    if (flow.backgroundReadyEvent != _lastUpdateReadyEvent) {
      _lastUpdateReadyEvent = flow.backgroundReadyEvent;
      final version = flow.release?.version ?? '';
      showAppSnackBar(
        context,
        message: version.isNotEmpty ? '新版本 v$version 下载完成' : '新版本安装包下载完成',
        type: AppSnackBarType.success,
        aboveDock: isTopRoute,
        duration: const Duration(seconds: 5),
        action: SnackBarAction(
          label: '立即安装',
          onPressed: () {
            if (!mounted) return;
            showUpdateDialog(context, controller: flow);
          },
        ),
      );
    }

    if (flow.backgroundErrorEvent != _lastUpdateErrorEvent) {
      _lastUpdateErrorEvent = flow.backgroundErrorEvent;
      showAppSnackBar(
        context,
        message: '更新下载失败，可点击查看重试',
        type: AppSnackBarType.error,
        aboveDock: isTopRoute,
        duration: const Duration(seconds: 4),
        action: SnackBarAction(
          label: '查看',
          onPressed: () {
            if (!mounted) return;
            showUpdateDialog(context, controller: flow);
          },
        ),
      );
    }
  }

  /// 课表页实例仅创建一次，避免切页或局部刷新时触发整棵课表子树重建。
  late final Widget _schedulePage = SchedulePage(model: widget.model);

  Widget? _academicPage;
  Widget? _settingsPage;

  void _ensureAcademicPage() {
    if (_academicPage != null) return;
    _academicPage = AcademicPage(
      model: widget.model,
      isActiveListenable: _academicActiveNotifier,
    );
    _academicBuiltNotifier.value = true;
  }

  void _ensureSettingsPage() {
    if (_settingsPage != null) return;
    _settingsPage = SettingsPage(
      model: widget.model,
      reminders: widget.reminders,
      desktopWidgets: widget.desktopWidgets,
    );
    _settingsBuiltNotifier.value = true;
  }

  bool _isPageBuilt(int index) {
    if (index == 1) return _academicPage != null;
    if (index == 2) return _settingsPage != null;
    return true;
  }

  void _ensurePageForIndex(int index) {
    if (index == 1) {
      _ensureAcademicPage();
    } else if (index == 2) {
      _ensureSettingsPage();
    }
    if (_nextUnbuiltIdlePageIndex() == null) {
      _cancelIdlePremount();
    }
  }

  int? _nextUnbuiltIdlePageIndex() {
    if (_academicPage == null) return 1;
    if (_settingsPage == null) return 2;
    return null;
  }

  void _cancelIdlePremount() {
    _idlePremountGen++;
    _idlePremountTimer?.cancel();
    _idlePremountTimer = null;
  }

  bool _canRunIdlePremount() {
    if (!mounted || _dockPointerActive) return false;
    if (!(_tickerModeNotifier?.value.enabled ?? true)) return false;
    if (!(peekModalRoute(context)?.isCurrent ?? true)) return false;
    final pager = _pagerKey.currentState;
    if (pager != null && pager.isMoving) return false;
    if (SchedulerBinding.instance.transientCallbackCount > 0) return false;
    return true;
  }

  /// 首帧之后分两步错峰预建学业页与设置页至 `Offstage`：
  /// 严格避开课表首帧与 90ms 邻周预热窗口，仅在无活跃帧动画时每次预建一页，
  /// 不提前发起学业网络请求，也不触发 Android 设置页原生权限 IPC。
  void _scheduleIdlePremount(Duration delay) {
    if (!mounted || _nextUnbuiltIdlePageIndex() == null) return;
    _idlePremountTimer?.cancel();
    final gen = ++_idlePremountGen;
    _idlePremountTimer = Timer(delay, () {
      _idlePremountTimer = null;
      if (!mounted || gen != _idlePremountGen) return;
      final nextIndex = _nextUnbuiltIdlePageIndex();
      if (nextIndex == null) return;
      if (!_canRunIdlePremount()) {
        if (_idlePremountRetries < _kMaxIdlePremountRetries) {
          _idlePremountRetries++;
          _scheduleIdlePremount(_kIdlePremountRetryDelay);
        }
        return;
      }
      _idlePremountRetries = 0;
      _ensurePageForIndex(nextIndex);
      if (_nextUnbuiltIdlePageIndex() != null) {
        _scheduleIdlePremount(_kIdlePremountStepDelay);
      }
    });
  }

  /// 按下/拖动预览提示：推迟至帧末按需建页，避免与 Dock 按下第 0 帧争抢 UI 预算。
  void _scheduleEnsurePageForIndex(int index) {
    if (_isPageBuilt(index)) return;
    _pendingMountIndex = index;
    if (_mountScheduled) return;
    _mountScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _mountScheduled = false;
      if (!mounted) return;
      final target = _pendingMountIndex;
      _pendingMountIndex = null;
      if (target != null) {
        _ensurePageForIndex(target);
      }
    });
  }

  late final List<Widget> _pages = <Widget>[
    _schedulePage,
    ValueListenableBuilder<bool>(
      valueListenable: _academicBuiltNotifier,
      builder: (_, built, _) => built
          ? (_academicPage ?? const SizedBox.shrink())
          : const SizedBox.shrink(),
    ),
    ValueListenableBuilder<bool>(
      valueListenable: _settingsBuiltNotifier,
      builder: (_, built, _) => built
          ? (_settingsPage ?? const SizedBox.shrink())
          : const SizedBox.shrink(),
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final topInset = MediaQuery.paddingOf(context).top + kToolbarHeight;

    return FloatingDockMetrics(
      occupiedHeight: _dockOccupiedHeight,
      child: DockRegionScope(
        registry: _dockRegionRegistry,
        child: PageInteractionScope(
          child: Scaffold(
            // 主壳三页均无页内输入框，关闭键盘避让防止输入法顶起底部 FloatingDock。
            resizeToAvoidBottomInset: false,
            body: Stack(
              children: <Widget>[
                Positioned.fill(
                  child: _ShellPager(
                    key: _pagerKey,
                    initialIndex: _index,
                    pages: _pages,
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: ValueListenableBuilder<int>(
                    valueListenable: _indexNotifier,
                    builder: (_, activeIndex, _) => FloatingDock(
                      key: _dockKey,
                      index: activeIndex,
                      items: _items,
                      onPillProgress: _onPillProgress,
                      onTargetIndexHint: _scheduleEnsurePageForIndex,
                      onIndexSelected: _onPageChanged,
                      onPointerActiveChanged: _onDockPointerActiveChanged,
                      onOccupiedHeightChanged: _onDockOccupiedHeightChanged,
                    ),
                  ),
                ),
                Positioned(
                  top: topInset + 6,
                  right: 10,
                  child: ListenableBuilder(
                    listenable: _statusPopupListenable,
                    builder: (context, _) => StatusPopup(
                      model: widget.model,
                      scope: HintScope.global,
                      onOpenDebug: _openDebug,
                      onNavigateToAcademic: _navigateToAcademicFromUpdateHint,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _navigateToAcademicFromUpdateHint() {
    final currentTermId = widget.model.scheduleState.termId;
    if (currentTermId.isNotEmpty &&
        widget.model.academic.academicTermId != currentTermId) {
      widget.model.academic.setAcademicTerm(currentTermId);
    }
    _switchToPage(1);
  }

  void _switchToPage(int targetIndex) {
    if (targetIndex < 0 || targetIndex >= _items.length) return;
    if (_index == targetIndex) return;
    _ensurePageForIndex(targetIndex);
    final dockState = _dockKey.currentState;
    if (dockState != null && dockState.canAnimate) {
      dockState.animateToIndex(targetIndex);
    } else {
      _pagerKey.currentState?.setActiveIndex(targetIndex);
      _academicActiveNotifier.value = targetIndex == 1;
      _indexNotifier.value = targetIndex;
      _pagerKey.currentState?.jumpToPage(targetIndex);
    }
  }

  void _onDockOccupiedHeightChanged(double height) {
    if ((_dockOccupiedHeight.value - height).abs() > 0.5) {
      _dockOccupiedHeight.value = height;
    }
  }

  void _onPageChanged(int index) {
    if (index < 0 || index >= _items.length) return;
    _ensurePageForIndex(index);
    if (index == _index) return;
    _pagerKey.currentState?.setActiveIndex(index);
    _academicActiveNotifier.value = index == 1;
    _indexNotifier.value = index;
  }

  void _onDockPointerActiveChanged(bool active) {
    _dockPointerActive = active;
    _pagerKey.currentState?.setInteractionBlocked(active);
  }

  void _onPillProgress(double progress) {
    _pagerKey.currentState?.followPill(progress);
  }

  void _openDebug() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => DebugPage(
          model: widget.model,
          reminders: widget.reminders,
          desktopWidgets: widget.desktopWidgets,
        ),
      ),
    );
  }
}

/// 三页水平平移轨道（零 SnapshotWidget、零交互锁整树 setState、静止期离屏页 Offstage）。
class _ShellPager extends StatefulWidget {
  const _ShellPager({
    super.key,
    required this.initialIndex,
    required this.pages,
  });

  final int initialIndex;
  final List<Widget> pages;

  @override
  State<_ShellPager> createState() => _ShellPagerState();
}

class _ShellPagerState extends State<_ShellPager> {
  static const double _restingDelta = 0.005;

  late final ValueNotifier<double> _positionNotifier = ValueNotifier<double>(
    widget.initialIndex.toDouble(),
  );
  late int _activeIndex = widget.initialIndex;
  bool _interactionBlocked = false;

  late final List<ValueNotifier<bool>> _pageActiveNotifiers =
      List<ValueNotifier<bool>>.generate(
        widget.pages.length,
        (i) => ValueNotifier<bool>(i == widget.initialIndex),
      );
  late final List<ValueNotifier<bool>> _pageSelectedNotifiers =
      List<ValueNotifier<bool>>.generate(
        widget.pages.length,
        (i) => ValueNotifier<bool>(i == widget.initialIndex),
      );
  late final List<ValueNotifier<bool>> _pageOnstageNotifiers =
      List<ValueNotifier<bool>>.generate(
        widget.pages.length,
        (i) => ValueNotifier<bool>(i == widget.initialIndex),
      );

  @override
  void initState() {
    super.initState();
    _positionNotifier.addListener(_syncPageOnstage);
  }

  @override
  void didUpdateWidget(covariant _ShellPager oldWidget) {
    super.didUpdateWidget(oldWidget);
    while (_pageActiveNotifiers.length < widget.pages.length) {
      _pageActiveNotifiers.add(ValueNotifier<bool>(false));
      _pageSelectedNotifiers.add(ValueNotifier<bool>(false));
      _pageOnstageNotifiers.add(ValueNotifier<bool>(false));
    }
    while (_pageActiveNotifiers.length > widget.pages.length) {
      _pageActiveNotifiers.removeLast().dispose();
      _pageSelectedNotifiers.removeLast().dispose();
      _pageOnstageNotifiers.removeLast().dispose();
    }
    _syncPageNotifiers();
  }

  @override
  void dispose() {
    _positionNotifier.removeListener(_syncPageOnstage);
    for (final n in _pageActiveNotifiers) {
      n.dispose();
    }
    for (final n in _pageSelectedNotifiers) {
      n.dispose();
    }
    for (final n in _pageOnstageNotifiers) {
      n.dispose();
    }
    _positionNotifier.dispose();
    super.dispose();
  }

  void _syncPageNotifiers() {
    for (var i = 0; i < _pageActiveNotifiers.length; i++) {
      _pageActiveNotifiers[i].value = !_interactionBlocked && i == _activeIndex;
      _pageSelectedNotifiers[i].value = i == _activeIndex;
    }
    _syncPageOnstage();
  }

  /// 静止期仅当前页保持 onstage，非当前页启用 `Offstage` 隔绝布局、语义与合成；
  /// 滑动/预览过渡期仅激活视口内及目标页。
  void _syncPageOnstage() {
    final pos = _positionNotifier.value;
    final moving = (pos - _activeIndex).abs() > _restingDelta;
    for (var i = 0; i < _pageOnstageNotifiers.length; i++) {
      final onstage = i == _activeIndex || (moving && (i - pos).abs() < 1.0);
      if (_pageOnstageNotifiers[i].value != onstage) {
        _pageOnstageNotifiers[i].value = onstage;
      }
    }
  }

  bool get isMoving =>
      (_positionNotifier.value - _activeIndex).abs() > _restingDelta;

  void setActiveIndex(int index) {
    if (!mounted || _activeIndex == index) return;
    _activeIndex = index;
    _syncPageNotifiers();
  }

  void setInteractionBlocked(bool blocked) {
    if (!mounted || _interactionBlocked == blocked) return;
    _interactionBlocked = blocked;
    for (var i = 0; i < _pageActiveNotifiers.length; i++) {
      _pageActiveNotifiers[i].value = !_interactionBlocked && i == _activeIndex;
    }
  }

  void jumpToPage(int index) {
    if (!mounted) return;
    final maxPage = (widget.pages.length - 1).toDouble();
    _positionNotifier.value = index.toDouble().clamp(0.0, maxPage);
  }

  void followPill(double progress) {
    if (!mounted) return;
    final maxPage = (widget.pages.length - 1).toDouble();
    _positionNotifier.value = (progress * maxPage).clamp(0.0, maxPage);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        return Stack(
          children: <Widget>[
            for (var index = 0; index < widget.pages.length; index++)
              Positioned.fill(
                child: AnimatedBuilder(
                  animation: _positionNotifier,
                  // Transform.translate 与 AppMenuScope 位于 Offstage 之外，
                  // 确保离场页收起中的菜单可随页面坐标平滑滑出视口；
                  // 页面内容位于 Offstage + IgnorePointer + TickerMode + RepaintBoundary 内，
                  // 静止离屏时零布局/绘制/合成开销，滑动期仅改位移不重绘页面内容。
                  child: AppMenuScope(
                    activeListenable: _pageActiveNotifiers[index],
                    child: ValueListenableBuilder<bool>(
                      valueListenable: _pageOnstageNotifiers[index],
                      builder: (_, onstage, child) =>
                          Offstage(offstage: !onstage, child: child),
                      child: ValueListenableBuilder<bool>(
                        valueListenable: _pageActiveNotifiers[index],
                        builder: (_, active, child) =>
                            IgnorePointer(ignoring: !active, child: child),
                        child: ValueListenableBuilder<bool>(
                          valueListenable: _pageSelectedNotifiers[index],
                          builder: (_, selected, child) =>
                              TickerMode(enabled: selected, child: child!),
                          child: RepaintBoundary(child: widget.pages[index]),
                        ),
                      ),
                    ),
                  ),
                  builder: (_, child) => Transform.translate(
                    key: ValueKey<String>('shell-page-$index'),
                    offset: Offset(
                      (index - _positionNotifier.value) * width,
                      0,
                    ),
                    child: child,
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

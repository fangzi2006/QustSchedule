/// 其他学期课表浏览页（独立二级叶页）。
///
/// 能力边界与性能契约：
///  - 支持查看历史、当前与未来新学期的教务原始课表（放行并自动补齐未来 2 个常规学期）；
///  - 完全无日期显示（无周日期范围、无表头月/日、无当日高亮与回本周按钮）；
///  - 支持在「周课表」与「课程清单（按课程号归类 + 考核方式显示与筛选）」两种样式间切换；
///  - 细粒度订阅与懒挂载：翻周仅局部更新 `_shownWeek`（0 整页重建）；课程清单首次切入时
///    按需挂载并计算归类（首帧 0 归类开销）；`prefsNotifier`/`appearanceNotifier` 仅由
///    周课表网格消费；课程卡片使用 `Stack` 左侧色带零 `IntrinsicHeight` 二次测量。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show TargetPlatform, ValueListenable, defaultTargetPlatform;
import 'package:flutter/gestures.dart'
    show DragStartBehavior, HorizontalDragGestureRecognizer, PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:zf_academic/zf_academic.dart';

import '../src/app_model.dart';
import '../src/preferences_repository.dart' show minCellHeight;
import '../src/schedule_engine/projection_engine.dart';
import '../src/term_course_grouper.dart';
import '../src/term_selector_helper.dart';
import '../theme/app_theme.dart';
import '../theme/course_palette.dart';
import '../widgets/app_menu.dart';
import '../widgets/course_detail_sheet.dart';
import '../widgets/course_editor_sheet.dart' show SchedulePillSwitch;
import '../widgets/course_tile.dart';
import '../widgets/schedule_grid_shared.dart';
import '../widgets/tactile_button.dart';
import '../widgets/week_pager.dart';

/// 查看其他学期课表时默认向后开放的未来常规学期数（1 学年 = 2 学期）。
const int kOtherTermFutureSemesters = 2;

enum _TermViewMode { week, courses }

const String _kFilterAll = '__all__';
const String _kFilterUnmarked = '__unmarked__';

class TermSchedulePage extends StatefulWidget {
  const TermSchedulePage({
    super.key,
    required this.model,
    @visibleForTesting this.nowProvider,
    @visibleForTesting this.onAppBarBuiltForTest,
  });

  final AppModel model;

  /// 仅测试注入时钟用；生产环境默认使用 [DateTime.now]。
  @visibleForTesting
  final DateTime Function()? nowProvider;

  /// 仅测试断言顶栏局部重建隔离用。
  @visibleForTesting
  final VoidCallback? onAppBarBuiltForTest;

  @override
  State<TermSchedulePage> createState() => _TermSchedulePageState();
}

class _TermSchedulePageState extends State<TermSchedulePage>
    with SingleTickerProviderStateMixin {
  static const Duration _kViewSlideDuration = Duration(milliseconds: 240);
  static const Curve _kViewSlideCurve = Cubic(0.25, 0.78, 0.35, 1.0);

  AppModel get model => widget.model;
  TermScheduleController get _controller => model.termSchedule;

  /// 当前视图模式（局部通知控制条与双视图切换，不重建顶栏）。
  final ValueNotifier<_TermViewMode> _viewMode = ValueNotifier<_TermViewMode>(
    _TermViewMode.week,
  );

  /// 「课表(0.0) ↔ 课程(1.0)」单一运动源：同时 1:1 驱动胶囊白块与双页平移。
  late final AnimationController _viewProgress = AnimationController(
    vsync: this,
    value: 0.0,
  );

  /// 是否处于手势拖动中（驱动双视图在场渲染，松手收敛后恢复非当前页 Offstage）。
  final ValueNotifier<bool> _viewDragging = ValueNotifier<bool>(false);

  /// 正在显示的周次（仅局部驱动周次控制条，翻页对顶栏/网格/课程清单 0 重建）。
  final ValueNotifier<int> _shownWeek = ValueNotifier<int>(1);

  /// 程序化跳周指令（递增序号确保同周重复点击或中断续接也能响应）。
  final ValueNotifier<({int seq, int week})> _jumpRequest =
      ValueNotifier<({int seq, int week})>((seq: 0, week: 1));

  /// 课程清单的考核方式筛选（仅局部驱动筛选胶囊与课程列表，0 顶栏/概览卡/周课表重建）。
  final ValueNotifier<String> _examFilter = ValueNotifier<String>(_kFilterAll);

  String _lastTermForReset = '';

  DateTime _now() => widget.nowProvider?.call() ?? DateTime.now();

  @override
  void initState() {
    super.initState();
    // 第 0 帧同步命中内存主课表或缓存，避免路由推入时先闪一帧空态。
    final primed = _controller.primeInitialTermSync();
    _lastTermForReset = _controller.selectedTermId;
    _controller.addListener(_onControllerChanged);
    if (!primed || (_controller.knownTerms?.items.isEmpty ?? true)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        unawaited(_controller.openInitialTerm());
      });
    }
  }

  @override
  void didUpdateWidget(covariant TermSchedulePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.model != widget.model) {
      oldWidget.model.termSchedule.removeListener(_onControllerChanged);
      _controller.primeInitialTermSync();
      _lastTermForReset = _controller.selectedTermId;
      _controller.addListener(_onControllerChanged);
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_onControllerChanged);
    _viewMode.dispose();
    _viewProgress.dispose();
    _viewDragging.dispose();
    _shownWeek.dispose();
    _jumpRequest.dispose();
    _examFilter.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    if (!mounted) return;
    final nextTerm = _controller.selectedTermId;
    if (nextTerm.isNotEmpty && nextTerm != _lastTermForReset) {
      _lastTermForReset = nextTerm;
      _shownWeek.value = 1;
      _examFilter.value = _kFilterAll;
    }
  }

  void _onSelectTerm(String termId) {
    if (termId.isEmpty) return;
    if (termId != _lastTermForReset) {
      _lastTermForReset = termId;
      _shownWeek.value = 1;
      _examFilter.value = _kFilterAll;
    }
    unawaited(_controller.selectTerm(termId));
  }

  void _onModeChanged(_TermViewMode next) {
    final target = next == _TermViewMode.courses ? 1.0 : 0.0;
    final modeChanged = _viewMode.value != next;
    if (modeChanged) {
      _viewMode.value = next;
    }
    _viewDragging.value = false;
    if ((_viewProgress.value - target).abs() < 1e-4) {
      _viewProgress.value = target;
      return;
    }
    unawaited(
      _viewProgress.animateTo(
        target,
        duration: _kViewSlideDuration,
        curve: _kViewSlideCurve,
      ),
    );
  }

  void _onViewDragStart() {
    if (!_controller.hasScheduleContent) return;
    _viewProgress.stop();
    _viewDragging.value = true;
  }

  void _onViewDragProgress(double progress) {
    if (!_viewDragging.value) return;
    _viewProgress.value = progress.clamp(0.0, 1.0);
  }

  void _onViewDragDelta(double normalizedDelta) {
    if (!_viewDragging.value) return;
    _viewProgress.value = (_viewProgress.value + normalizedDelta).clamp(
      0.0,
      1.0,
    );
  }

  void _onViewDragEnd({
    double normalizedVelocity = 0.0,
    double? pixelVelocityX,
    bool fromPill = false,
  }) {
    if (!_viewDragging.value) return;
    _viewDragging.value = false;

    final p = _viewProgress.value;
    final _TermViewMode targetMode;
    if (pixelVelocityX != null && pixelVelocityX.abs() > 320.0) {
      // 课程页主体右滑（dx > 0）回课表，左滑保持课程。
      targetMode = pixelVelocityX > 0
          ? _TermViewMode.week
          : _TermViewMode.courses;
    } else if (normalizedVelocity > 1.8) {
      targetMode = _TermViewMode.courses;
    } else if (normalizedVelocity < -1.8) {
      targetMode = _TermViewMode.week;
    } else if (fromPill) {
      targetMode = p >= 0.5 ? _TermViewMode.courses : _TermViewMode.week;
    } else if (_viewMode.value == _TermViewMode.courses) {
      targetMode = p < 0.70 ? _TermViewMode.week : _TermViewMode.courses;
    } else {
      targetMode = p > 0.30 ? _TermViewMode.courses : _TermViewMode.week;
    }

    final target = targetMode == _TermViewMode.courses ? 1.0 : 0.0;
    if (_viewMode.value != targetMode) {
      _viewMode.value = targetMode;
    }
    final remaining = (target - p).abs();
    if (remaining < 1e-4) {
      _viewProgress.value = target;
      return;
    }
    final ms = (140 + 100 * remaining).round();
    unawaited(
      _viewProgress.animateTo(
        target,
        duration: Duration(milliseconds: ms),
        curve: Curves.easeOutCubic,
      ),
    );
  }

  void _requestJumpToWeek(int targetWeek) {
    final clamped = targetWeek.clamp(1, _controller.maxWeek);
    _shownWeek.value = clamped;
    _jumpRequest.value = (seq: _jumpRequest.value.seq + 1, week: clamped);
  }

  void _handleRelogin() {
    Navigator.of(context).pop();
    model.retryAfterSessionLoss();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: PreferredSize(
        preferredSize: const Size.fromHeight(kToolbarHeight),
        child: ListenableBuilder(
          listenable: _controller,
          builder: (context, _) {
            widget.onAppBarBuiltForTest?.call();
            final selectedTermId = _controller.selectedTermId.isNotEmpty
                ? _controller.selectedTermId
                : _controller.currentScheduleTermId;
            final terms =
                _controller.knownTerms?.items ??
                model.scheduleState.terms?.items ??
                const <Term>[];
            final serverCurrentTermId =
                _controller.knownTerms?.currentId ??
                model.scheduleState.terms?.currentId ??
                (_controller.currentScheduleTermId.isNotEmpty
                    ? _controller.currentScheduleTermId
                    : null);
            final now = _now();
            return TactileAppBar(
              leading: const TactileBackButton(),
              title: Center(
                child: _OtherTermSelectorButton(
                  currentTermId: selectedTermId,
                  mainScheduleTermId: _controller.currentScheduleTermId,
                  terms: terms,
                  studentId: model.session.studentId,
                  serverCurrentTermId: serverCurrentTermId,
                  now: now,
                  onSelected: _onSelectTerm,
                ),
              ),
              actions: <Widget>[
                Padding(
                  padding: const EdgeInsets.only(right: 10),
                  child: TactileIconButton(
                    buttonKey: const ValueKey<String>('term-schedule-refresh'),
                    icon: _controller.loading
                        ? SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Theme.of(context).colorScheme.primary,
                            ),
                          )
                        : const Icon(Icons.refresh_rounded),
                    tooltip: '刷新该学期课表',
                    onPressed: _controller.loading
                        ? null
                        : () => unawaited(_controller.refreshCurrentTerm()),
                  ),
                ),
              ],
            );
          },
        ),
      ),
      body: Column(
        children: <Widget>[
          _ControlBar(
            controller: _controller,
            viewMode: _viewMode,
            viewProgress: _viewProgress,
            shownWeek: _shownWeek,
            onModeChanged: _onModeChanged,
            onPillDragStart: _onViewDragStart,
            onPillDragProgress: _onViewDragProgress,
            onPillDragEnd: (v) =>
                _onViewDragEnd(normalizedVelocity: v, fromPill: true),
            onGoToWeek: _requestJumpToWeek,
          ),
          ListenableBuilder(
            listenable: _controller,
            builder: (context, _) {
              final err = _controller.error;
              if (err == null || _controller.schedule == null) {
                return const SizedBox.shrink();
              }
              return _InlineErrorBanner(
                message: err,
                needsRelogin: _controller.needsRelogin,
                onRetry: () => unawaited(_controller.refreshCurrentTerm()),
                onRelogin: _handleRelogin,
              );
            },
          ),
          Expanded(
            child: ListenableBuilder(
              listenable: _controller,
              builder: (context, _) => _buildBodyContent(context),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBodyContent(BuildContext context) {
    final schedule = _controller.schedule;
    final selectedTermId = _controller.selectedTermId.isNotEmpty
        ? _controller.selectedTermId
        : _controller.currentScheduleTermId;
    final serverCurrentTermId =
        _controller.knownTerms?.currentId ??
        model.scheduleState.terms?.currentId ??
        (_controller.currentScheduleTermId.isNotEmpty
            ? _controller.currentScheduleTermId
            : null);
    final isFutureTerm = isFutureTermId(
      selectedTermId,
      serverCurrentTermId: serverCurrentTermId,
      now: _now(),
    );

    if (_controller.loading && schedule == null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const SizedBox(
              width: 26,
              height: 26,
              child: CircularProgressIndicator(strokeWidth: 2.4),
            ),
            const SizedBox(height: 12),
            Text(
              '正在获取学期课表…',
              style: Theme.of(context).textTheme.bodyMedium
                  ?.copyWith(color: Theme.of(context).hintColor),
            ),
          ],
        ),
      );
    }

    if (_controller.error != null && schedule == null) {
      return _TermErrorState(
        message: _controller.error!,
        needsRelogin: _controller.needsRelogin,
        onRetry: () => unawaited(_controller.refreshCurrentTerm()),
        onRelogin: _handleRelogin,
      );
    }

    if (schedule == null) {
      return _TermEmptyState(
        isFutureTerm: isFutureTerm,
        title: '请选择要查看的学期',
        subtitle: '点击顶部学期按钮即可切换并查看历史或新学期课表。',
        onRefresh: selectedTermId.isEmpty
            ? null
            : () => unawaited(_controller.refreshCurrentTerm()),
      );
    }

    if (!_controller.hasScheduleContent) {
      return _TermEmptyState(
        isFutureTerm: isFutureTerm,
        title: isFutureTerm ? '该学期课表暂未公布' : '该学期暂无课程数据',
        subtitle: isFutureTerm
            ? '教务系统尚未开放或排定该学期课表，可稍后点击右上角刷新重试。'
            : '教务系统未返回该学期的课程安排。',
        onRefresh: () => unawaited(_controller.refreshCurrentTerm()),
      );
    }

    final maxWeek = _controller.maxWeek;
    final weekPager = _TermWeekPager(
      key: ValueKey<String>('term-week-pager:${schedule.termId}:$maxWeek'),
      model: model,
      controller: _controller,
      maxWeek: maxWeek,
      shownWeek: _shownWeek,
      jumpRequest: _jumpRequest,
    );

    return _TermDualViewPager(
      viewMode: _viewMode,
      progress: _viewProgress,
      dragging: _viewDragging,
      onCourseDragStart: _onViewDragStart,
      onCourseDragDelta: (dxFraction) => _onViewDragDelta(-dxFraction),
      onCourseDragEnd: (vx) => _onViewDragEnd(pixelVelocityX: vx),
      weekChild: weekPager,
      coursesBuilder: (context) => _TermCourseListView(
        key: ValueKey<String>('term-course-list:${schedule.termId}'),
        summary: _controller.courseSummary,
        examFilter: _examFilter,
      ),
    );
  }
}

/// 课程页主体右滑返回课表仅响应触摸/触控板/手写笔，避免与 Windows 鼠标划选文字冲突。
const Set<PointerDeviceKind> _kNonMouseDragDevices = <PointerDeviceKind>{
  PointerDeviceKind.touch,
  PointerDeviceKind.trackpad,
  PointerDeviceKind.stylus,
  PointerDeviceKind.invertedStylus,
};

/// 「课表 ↔ 课程」单运动源水平滑移容器：
/// - 消费外部单一 [progress]（`0.0` 课表 .. `1.0` 课程），与顶部胶囊白块 1:1 帧同步；
/// - 课程页外层支持非鼠标横向右滑跟手拖回课表，纵向滚动自动交还内部 [CustomScrollView]；
/// - 纯 [FractionalTranslation] + [RepaintBoundary] 零整页 `Opacity` 离屏合成开销；
/// - 保持首帧懒挂载（未切入/拖动至课程视图前 0 归类计算），静止后恢复非当前页 [Offstage] 与 [TickerMode] 隔离。
class _TermDualViewPager extends StatefulWidget {
  const _TermDualViewPager({
    required this.viewMode,
    required this.progress,
    required this.dragging,
    required this.onCourseDragStart,
    required this.onCourseDragDelta,
    required this.onCourseDragEnd,
    required this.weekChild,
    required this.coursesBuilder,
  });

  final ValueListenable<_TermViewMode> viewMode;
  final AnimationController progress;
  final ValueListenable<bool> dragging;
  final VoidCallback onCourseDragStart;
  final ValueChanged<double> onCourseDragDelta;
  final ValueChanged<double> onCourseDragEnd;
  final Widget weekChild;
  final WidgetBuilder coursesBuilder;

  @override
  State<_TermDualViewPager> createState() => _TermDualViewPagerState();
}

class _TermDualViewPagerState extends State<_TermDualViewPager> {
  late bool _coursesMounted;
  bool _isAnimating = false;

  @override
  void initState() {
    super.initState();
    _coursesMounted =
        widget.viewMode.value == _TermViewMode.courses ||
        widget.progress.value > 0.0;
    _isAnimating = widget.progress.isAnimating;
    widget.viewMode.addListener(_onStateChanged);
    widget.dragging.addListener(_onStateChanged);
    widget.progress.addStatusListener(_onAnimationStatusChanged);
  }

  @override
  void didUpdateWidget(covariant _TermDualViewPager oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.viewMode != widget.viewMode) {
      oldWidget.viewMode.removeListener(_onStateChanged);
      widget.viewMode.addListener(_onStateChanged);
    }
    if (oldWidget.dragging != widget.dragging) {
      oldWidget.dragging.removeListener(_onStateChanged);
      widget.dragging.addListener(_onStateChanged);
    }
    if (oldWidget.progress != widget.progress) {
      oldWidget.progress.removeStatusListener(_onAnimationStatusChanged);
      widget.progress.addStatusListener(_onAnimationStatusChanged);
      _isAnimating = widget.progress.isAnimating;
    }
  }

  @override
  void dispose() {
    widget.viewMode.removeListener(_onStateChanged);
    widget.dragging.removeListener(_onStateChanged);
    widget.progress.removeStatusListener(_onAnimationStatusChanged);
    super.dispose();
  }

  void _onStateChanged() {
    if (!mounted) return;
    if (!_coursesMounted &&
        (widget.viewMode.value == _TermViewMode.courses ||
            widget.dragging.value ||
            widget.progress.value > 0.0)) {
      _coursesMounted = true;
    }
    setState(() {});
  }

  void _onAnimationStatusChanged(AnimationStatus status) {
    if (!mounted) return;
    final nextAnimating =
        status == AnimationStatus.forward || status == AnimationStatus.reverse;
    if (nextAnimating != _isAnimating) {
      setState(() => _isAnimating = nextAnimating);
    }
  }

  double _resolveWidth() {
    final ro = context.findRenderObject();
    if (ro is RenderBox && ro.hasSize && ro.size.width > 0) {
      return ro.size.width;
    }
    return MediaQuery.sizeOf(context).width;
  }

  @override
  Widget build(BuildContext context) {
    final showWeek = widget.viewMode.value == _TermViewMode.week;
    final moving =
        _isAnimating || widget.progress.isAnimating || widget.dragging.value;

    final Widget weekLayer = RepaintBoundary(
      child: Offstage(
        offstage: !showWeek && !moving,
        child: IgnorePointer(
          ignoring: !showWeek || moving,
          child: TickerMode(enabled: showWeek, child: widget.weekChild),
        ),
      ),
    );

    Widget? coursesLayer;
    if (_coursesMounted) {
      Widget coursesBody = widget.coursesBuilder(context);
      coursesBody = RawGestureDetector(
        behavior: HitTestBehavior.translucent,
        gestures: <Type, GestureRecognizerFactory>{
          HorizontalDragGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<
                HorizontalDragGestureRecognizer
              >(
                () => HorizontalDragGestureRecognizer(
                  debugOwner: this,
                  supportedDevices: _kNonMouseDragDevices,
                ),
                (HorizontalDragGestureRecognizer instance) {
                  instance.dragStartBehavior = DragStartBehavior.down;
                  instance.onStart = (_) => widget.onCourseDragStart();
                  instance.onUpdate = (details) => widget.onCourseDragDelta(
                    details.delta.dx / _resolveWidth(),
                  );
                  instance.onEnd = (details) => widget.onCourseDragEnd(
                    details.velocity.pixelsPerSecond.dx,
                  );
                  instance.onCancel = () => widget.onCourseDragEnd(0.0);
                },
              ),
        },
        child: coursesBody,
      );
      coursesLayer = RepaintBoundary(
        child: Offstage(
          offstage: showWeek && !moving,
          child: IgnorePointer(
            ignoring: showWeek,
            child: TickerMode(enabled: !showWeek, child: coursesBody),
          ),
        ),
      );
    }

    return ClipRect(
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          AnimatedBuilder(
            animation: widget.progress,
            child: weekLayer,
            builder: (context, child) => FractionalTranslation(
              translation: Offset(-widget.progress.value, 0.0),
              child: child,
            ),
          ),
          if (coursesLayer != null)
            AnimatedBuilder(
              animation: widget.progress,
              child: coursesLayer,
              builder: (context, child) => FractionalTranslation(
                translation: Offset(1.0 - widget.progress.value, 0.0),
                child: child,
              ),
            ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 顶部学期选择器（支持未来学期 + 当前/未来轻徽章）
// ---------------------------------------------------------------------------

class _OtherTermSelectorButton extends StatelessWidget {
  const _OtherTermSelectorButton({
    required this.currentTermId,
    required this.mainScheduleTermId,
    required this.terms,
    required this.studentId,
    required this.serverCurrentTermId,
    required this.now,
    required this.onSelected,
  });

  final String currentTermId;
  final String mainScheduleTermId;
  final List<Term> terms;
  final String studentId;
  final String? serverCurrentTermId;
  final DateTime now;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final enrollmentYear = parseEnrollmentYear(studentId, now: now);
    final displayLabel = _displayLabelOf(currentTermId, enrollmentYear);

    return TactileSurfaceButton(
      key: const ValueKey<String>('term-schedule-selector'),
      minSize: const Size(0, 36),
      borderRadius: BorderRadius.circular(18),
      padding: const EdgeInsetsDirectional.fromSTEB(14, 0, 8, 0),
      onMenuOpen: (anchorContext, dragPointer) =>
          _openMenu(anchorContext, enrollmentYear, dragPointer: dragPointer),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Flexible(
            child: Text(
              displayLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w600,
                color: scheme.primary,
              ),
            ),
          ),
          const SizedBox(width: 2),
          Icon(Icons.arrow_drop_down_rounded, size: 20, color: scheme.primary),
        ],
      ),
    );
  }

  Future<void> _openMenu(
    BuildContext anchorContext,
    int? enrollmentYear, {
    int? dragPointer,
  }) async {
    final theme = Theme.of(anchorContext);
    final scheme = theme.colorScheme;
    final colors = AppColors.of(anchorContext);

    final filtered = filterTerms(
      terms: terms,
      studentId: studentId,
      enrollmentYear: enrollmentYear,
      currentTermId: currentTermId,
      serverCurrentTermId: serverCurrentTermId,
      futureSemesters: kOtherTermFutureSemesters,
      now: now,
    );

    if (filtered.isEmpty) {
      await showAppMenu<String>(
        context: anchorContext,
        anchorRadius: 18,
        centerHorizontally: true,
        dragPointer: dragPointer,
        items: const <AppMenuItem<String>>[
          AppMenuItem<String>(value: '', label: '暂无可选项', enabled: false),
        ],
        onSelected: (_) {},
      );
      return;
    }

    final currentBaselineId =
        (serverCurrentTermId != null && serverCurrentTermId!.isNotEmpty)
        ? serverCurrentTermId!
        : mainScheduleTermId;

    final menuItems = <AppMenuItem<String>>[
      for (final term in filtered)
        _buildMenuItem(
          term: term,
          enrollmentYear: enrollmentYear,
          currentBaselineId: currentBaselineId,
          theme: theme,
          scheme: scheme,
          colors: colors,
        ),
    ];

    await showAppMenu<String>(
      context: anchorContext,
      maxHeight: 300,
      anchorRadius: 18,
      centerHorizontally: true,
      dragPointer: dragPointer,
      items: menuItems,
      onSelected: onSelected,
    );
  }

  AppMenuItem<String> _buildMenuItem({
    required Term term,
    required int? enrollmentYear,
    required String currentBaselineId,
    required ThemeData theme,
    required ColorScheme scheme,
    required AppColors colors,
  }) {
    final selected = term.id == currentTermId;
    final isCurrent =
        currentBaselineId.isNotEmpty && term.id == currentBaselineId;
    final isFuture =
        !isCurrent &&
        isFutureTerm(term, serverCurrentTermId: serverCurrentTermId, now: now);

    Widget? badge;
    if (isCurrent) {
      badge = _TermStatusTag(
        label: '当前',
        background: scheme.primary.withValues(alpha: 0.12),
        foreground: scheme.primary,
      );
    } else if (isFuture) {
      badge = _TermStatusTag(
        label: '未来',
        background: colors.warningStrong.withValues(alpha: 0.12),
        foreground: colors.warningStrong,
      );
    }

    return AppMenuItem<String>(
      value: term.id,
      label: formatTermPrimaryLabel(
        term: term,
        enrollmentYear: enrollmentYear,
        now: now,
      ),
      selected: selected,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (badge != null) ...<Widget>[badge, const SizedBox(width: 6)],
          Text(
            term.id,
            style: TextStyle(
              fontSize: 12,
              color: selected ? scheme.primary : theme.hintColor,
              fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
            ),
          ),
          const SizedBox(width: 8),
          if (selected)
            Icon(Icons.check_rounded, size: 16, color: scheme.primary)
          else
            const SizedBox(width: 16),
        ],
      ),
    );
  }

  String _displayLabelOf(String termId, int? enrollmentYear) {
    if (termId.isEmpty) return '选择学期';
    for (final t in terms) {
      if (t.id == termId) {
        return formatTermPrimaryLabel(
          term: t,
          enrollmentYear: enrollmentYear,
          now: now,
        );
      }
    }
    return formatTermPrimaryLabelById(
      termId: termId,
      studentId: studentId,
      enrollmentYear: enrollmentYear,
      now: now,
    );
  }
}

class _TermStatusTag extends StatelessWidget {
  const _TermStatusTag({
    required this.label,
    required this.background,
    required this.foreground,
  });

  final String label;
  final Color background;
  final Color foreground;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(AppRadius.micro),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10,
          height: 1.15,
          fontWeight: FontWeight.w600,
          color: foreground,
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 二级控制条：左侧周次控制（绑定单一运动源随课表左滑退出/右滑归位），
// 右侧「课表 | 课程」可拖动胶囊切换。
// ---------------------------------------------------------------------------

class _ControlBar extends StatelessWidget {
  const _ControlBar({
    required this.controller,
    required this.viewMode,
    required this.viewProgress,
    required this.shownWeek,
    required this.onModeChanged,
    required this.onPillDragStart,
    required this.onPillDragProgress,
    required this.onPillDragEnd,
    required this.onGoToWeek,
  });

  final TermScheduleController controller;
  final ValueListenable<_TermViewMode> viewMode;
  final ValueListenable<double> viewProgress;
  final ValueListenable<int> shownWeek;
  final ValueChanged<_TermViewMode> onModeChanged;
  final VoidCallback onPillDragStart;
  final ValueChanged<double> onPillDragProgress;
  final ValueChanged<double> onPillDragEnd;
  final ValueChanged<int> onGoToWeek;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        // 与下方 _TermDualViewPager 的 FractionalTranslation(Offset(-p, 0)) 共用同一页宽，
        // 让周次选择器在滑走/滑回全过程相对周课表严格静止（零视差漂移）。
        final pageWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width;
        return Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: ListenableBuilder(
                    listenable: controller,
                    builder: (context, _) {
                      if (!controller.hasScheduleContent) {
                        return const SizedBox.shrink();
                      }
                      final maxWeek = controller.maxWeek;
                      final weekControl = ValueListenableBuilder<int>(
                        valueListenable: shownWeek,
                        builder: (context, week, _) => _CompactWeekControl(
                          week: week.clamp(1, maxWeek),
                          maxWeek: maxWeek,
                          onGoToWeek: onGoToWeek,
                        ),
                      );
                      return AnimatedBuilder(
                        animation: viewProgress,
                        child: weekControl,
                        builder: (context, child) {
                          final p = viewProgress.value.clamp(0.0, 1.0);
                          return Offstage(
                            offstage: p >= 0.999,
                            child: IgnorePointer(
                              ignoring: p > 0.01,
                              child: Transform.translate(
                                offset: Offset(-p * pageWidth, 0.0),
                                child: child,
                              ),
                            ),
                          );
                        },
                      );
                    },
                  ),
                ),
              ),
              const SizedBox(width: 8),
              ValueListenableBuilder<_TermViewMode>(
                valueListenable: viewMode,
                builder: (context, mode, _) => SchedulePillSwitch(
                  key: const ValueKey<String>('term-view-mode-switch'),
                  leftLabel: '课表',
                  rightLabel: '课程',
                  leftIcon: Icons.calendar_view_week_rounded,
                  rightIcon: Icons.menu_book_rounded,
                  isRightSelected: mode == _TermViewMode.courses,
                  progress: viewProgress,
                  onDragStart: onPillDragStart,
                  onDragProgress: onPillDragProgress,
                  onDragEnd: onPillDragEnd,
                  onChanged: (isCourses) => onModeChanged(
                    isCourses ? _TermViewMode.courses : _TermViewMode.week,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _CompactWeekControl extends StatelessWidget {
  const _CompactWeekControl({
    required this.week,
    required this.maxWeek,
    required this.onGoToWeek,
  });

  final int week;
  final int maxWeek;
  final ValueChanged<int> onGoToWeek;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return TactileSurfaceScope(
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerLeft,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            TactileIconButton(
              icon: const Icon(Icons.chevron_left_rounded),
              tooltip: '上一周',
              onPressed: week > 1 ? () => onGoToWeek(week - 1) : null,
            ),
            const SizedBox(width: 2),
            TactileSurfaceButton(
              key: const ValueKey<String>('term-week-picker-button'),
              minSize: const Size(0, 34),
              borderRadius: BorderRadius.circular(17),
              padding: const EdgeInsetsDirectional.fromSTEB(12, 0, 6, 0),
              onMenuOpen: (anchorContext, dragPointer) => showAppMenu<int>(
                context: anchorContext,
                maxHeight: 320,
                anchorRadius: 17,
                minWidth: 0,
                centerHorizontally: true,
                dragPointer: dragPointer,
                items: <AppMenuItem<int>>[
                  for (var w = 1; w <= maxWeek; w++)
                    AppMenuItem<int>(
                      value: w,
                      label: '第 $w 周',
                      selected: w == week,
                      trailing: w == week
                          ? Icon(
                              Icons.check_rounded,
                              size: 16,
                              color: Theme.of(anchorContext)
                                  .colorScheme
                                  .primary,
                            )
                          : null,
                    ),
                ],
                onSelected: onGoToWeek,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    '第 $week 周',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  Text(
                    ' / 共 $maxWeek 周',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.hintColor,
                    ),
                  ),
                  const SizedBox(width: 2),
                  Icon(
                    Icons.arrow_drop_down_rounded,
                    size: 18,
                    color: theme.hintColor,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 2),
            TactileIconButton(
              icon: const Icon(Icons.chevron_right_rounded),
              tooltip: '下一周',
              onPressed: week < maxWeek ? () => onGoToWeek(week + 1) : null,
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 视图一：无日期纯教务周课表（独立持有 WeekPagerController，首帧后开启邻周缓存）
// ---------------------------------------------------------------------------

class _TermWeekPager extends StatefulWidget {
  const _TermWeekPager({
    super.key,
    required this.model,
    required this.controller,
    required this.maxWeek,
    required this.shownWeek,
    required this.jumpRequest,
  });

  final AppModel model;
  final TermScheduleController controller;
  final int maxWeek;
  final ValueNotifier<int> shownWeek;
  final ValueListenable<({int seq, int week})> jumpRequest;

  @override
  State<_TermWeekPager> createState() => _TermWeekPagerState();
}

class _TermWeekPagerState extends State<_TermWeekPager> {
  static const Duration _flipDuration = Duration(milliseconds: 180);

  late final WeekPagerController _pagerController = WeekPagerController(
    initialPage: (widget.shownWeek.value - 1).clamp(0, widget.maxWeek - 1),
  );
  int? _animatingTo;
  bool _dragging = false;
  bool _neighborCacheEnabled = false;
  Timer? _prewarmDelayTimer;
  int _prewarmGen = 0;
  bool _prewarmInFlight = false;
  int? _prewarmAnchorWeek;
  CourseBlockLayoutSnapshot? _layoutSnapshot;
  Schedule? _prewarmedSchedule;
  int _prewarmedMaxWeek = -1;
  CourseBlockLayoutSnapshot? _prewarmedSnapshot;
  final Set<int> _prewarmedWeeks = <int>{};
  bool _postFramePrewarmScheduled = false;
  ValueListenable<TickerModeData>? _tickerModeNotifier;
  bool _tickersEnabled = true;

  @override
  void initState() {
    super.initState();
    widget.jumpRequest.addListener(_onJumpRequested);
    widget.shownWeek.addListener(_onShownWeekChanged);
    // 首帧后启用相邻 1 周预缓存，消除首帧同步建多周开销并保证后续翻周丝滑。
    if (widget.maxWeek > 1) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_neighborCacheEnabled) {
          setState(() => _neighborCacheEnabled = true);
        }
      });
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
        _cancelPrewarm();
      }
    }
  }

  @override
  void didUpdateWidget(covariant _TermWeekPager oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.jumpRequest != widget.jumpRequest) {
      oldWidget.jumpRequest.removeListener(_onJumpRequested);
      widget.jumpRequest.addListener(_onJumpRequested);
    }
    if (oldWidget.shownWeek != widget.shownWeek) {
      oldWidget.shownWeek.removeListener(_onShownWeekChanged);
      widget.shownWeek.addListener(_onShownWeekChanged);
    }
    _schedulePrewarm();
  }

  @override
  void dispose() {
    _tickerModeNotifier?.removeListener(_onTickerModeChanged);
    _cancelPrewarm();
    widget.shownWeek.removeListener(_onShownWeekChanged);
    widget.jumpRequest.removeListener(_onJumpRequested);
    _pagerController.dispose();
    super.dispose();
  }

  void _onTickerModeChanged() {
    if (!mounted) return;
    final enabled = _tickerModeNotifier?.value.enabled ?? true;
    if (enabled == _tickersEnabled) return;
    _tickersEnabled = enabled;
    if (!enabled) {
      _cancelPrewarm();
    } else {
      _schedulePrewarm();
    }
  }

  void _cancelPrewarm() {
    _prewarmGen++;
    _prewarmInFlight = false;
    _prewarmAnchorWeek = null;
    _prewarmDelayTimer?.cancel();
    _prewarmDelayTimer = null;
  }

  void _onShownWeekChanged() {
    _schedulePrewarm();
  }

  void _onLayoutSnapshot(CourseBlockLayoutSnapshot snapshot) {
    final snapshotChanged = _layoutSnapshot != snapshot;
    _layoutSnapshot = snapshot;
    if (!snapshotChanged &&
        identical(_prewarmedSchedule, widget.controller.schedule) &&
        _prewarmedWeeks.length >= widget.maxWeek) {
      return;
    }
    if (_postFramePrewarmScheduled) return;
    _postFramePrewarmScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _postFramePrewarmScheduled = false;
      if (mounted) {
        _schedulePrewarm();
      }
    });
  }

  void _schedulePrewarm() {
    if (!mounted || !_tickersEnabled || _dragging || _animatingTo != null) {
      _cancelPrewarm();
      return;
    }
    final snapshot = _layoutSnapshot;
    final schedule = widget.controller.schedule;
    if (snapshot == null || schedule == null) return;

    final currentWeek = widget.shownWeek.value.clamp(1, widget.maxWeek);
    final maxWeek = widget.maxWeek;
    final scopeChanged =
        !identical(_prewarmedSchedule, schedule) ||
        _prewarmedMaxWeek != maxWeek ||
        _prewarmedSnapshot != snapshot;
    if (scopeChanged) {
      _prewarmedSchedule = schedule;
      _prewarmedMaxWeek = maxWeek;
      _prewarmedSnapshot = snapshot;
      _prewarmedWeeks.clear();
    }
    _prewarmedWeeks.add(currentWeek);

    if (_prewarmedWeeks.length >= maxWeek) {
      _cancelPrewarm();
      return;
    }

    final immediateReady =
        (currentWeek + 1 > maxWeek ||
            _prewarmedWeeks.contains(currentWeek + 1)) &&
        (currentWeek - 1 < 1 || _prewarmedWeeks.contains(currentWeek - 1));
    if (!scopeChanged &&
        _prewarmInFlight &&
        (_prewarmAnchorWeek == currentWeek || immediateReady)) {
      return;
    }

    _cancelPrewarm();

    final targetWeeks = <int>[];
    for (var delta = 1; delta < maxWeek; delta++) {
      final forward = currentWeek + delta;
      if (forward <= maxWeek && !_prewarmedWeeks.contains(forward)) {
        targetWeeks.add(forward);
      }
      final backward = currentWeek - delta;
      if (backward >= 1 && !_prewarmedWeeks.contains(backward)) {
        targetWeeks.add(backward);
      }
    }
    if (targetWeeks.isEmpty) return;

    const chunkSize = 3;
    const frameBudget = Duration(microseconds: 1500);
    var weekCursor = 0;
    var entryCursor = 0;
    List<WeekBlockPlacement>? currentPlacements;
    final gen = _prewarmGen;
    _prewarmInFlight = true;
    _prewarmAnchorWeek = currentWeek;

    void scheduleNextFrameSlice() {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            !_tickersEnabled ||
            gen != _prewarmGen ||
            _dragging ||
            _animatingTo != null ||
            !identical(widget.controller.schedule, schedule)) {
          if (gen == _prewarmGen) {
            _prewarmInFlight = false;
            _prewarmAnchorWeek = null;
          }
          return;
        }
        final stopwatch = Stopwatch()..start();
        while (weekCursor < targetWeeks.length) {
          final targetWeek = targetWeeks[weekCursor];
          currentPlacements ??= computeWeekBlockPlacements(
            widget.controller.rawWeekFor(targetWeek),
            rows: snapshot.rows,
            rowHeight: snapshot.rowHeight,
          );
          final placements = currentPlacements!;
          if (entryCursor >= placements.length) {
            _prewarmedWeeks.add(targetWeek);
            weekCursor++;
            entryCursor = 0;
            currentPlacements = null;
            if (stopwatch.elapsed >= frameBudget) break;
            continue;
          }
          final end = (entryCursor + chunkSize < placements.length)
              ? entryCursor + chunkSize
              : placements.length;
          while (entryCursor < end) {
            final p = placements[entryCursor++];
            CourseBlock.prewarmEntry(
              entry: scheduleBlockEntryFromResolved(p.item),
              slot: const (index: 0, total: 1),
              snapshot: snapshot,
              coveredTopInset: p.tuckTop,
              coveredBottomInset: p.tuckBottom,
              overrideHeight: p.outerHeight,
              hasSyncConflict: p.hasSyncConflict,
              isExam: p.item.isExam,
            );
          }
          if (entryCursor >= placements.length) {
            _prewarmedWeeks.add(targetWeek);
            weekCursor++;
            entryCursor = 0;
            currentPlacements = null;
          }
          if (stopwatch.elapsed >= frameBudget) break;
        }
        if (weekCursor >= targetWeeks.length) {
          _prewarmInFlight = false;
          _prewarmAnchorWeek = null;
          return;
        }
        scheduleNextFrameSlice();
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    }

    _prewarmDelayTimer = Timer(const Duration(milliseconds: 90), () {
      _prewarmDelayTimer = null;
      if (!mounted ||
          !_tickersEnabled ||
          gen != _prewarmGen ||
          _dragging ||
          _animatingTo != null ||
          !identical(widget.controller.schedule, schedule)) {
        if (gen == _prewarmGen) {
          _prewarmInFlight = false;
          _prewarmAnchorWeek = null;
        }
        return;
      }
      scheduleNextFrameSlice();
    });
  }

  void _onJumpRequested() {
    if (!mounted || !_pagerController.hasClients) return;
    final targetPage = (widget.jumpRequest.value.week - 1).clamp(
      0,
      widget.maxWeek - 1,
    );
    if (_animatingTo == targetPage) return;
    final currentPage = _pagerController.page;
    if (!_dragging &&
        _animatingTo == null &&
        currentPage != null &&
        (currentPage - targetPage).abs() < 0.02) {
      return;
    }
    _dragging = false;
    _animatingTo = targetPage;
    _cancelPrewarm();
    final future = _pagerController.animateToPage(
      targetPage,
      duration: _flipDuration,
      curve: Curves.easeOut,
    );
    unawaited(
      future.whenComplete(() {
        if (!mounted || _animatingTo != targetPage) return;
        _animatingTo = null;
        _settleToPage();
        _schedulePrewarm();
      }),
    );
  }

  bool _onScrollNotification(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    if (notification is ScrollStartNotification) {
      _cancelPrewarm();
      if (notification.dragDetails != null) {
        _dragging = true;
        _animatingTo = null;
      }
    } else if (notification is ScrollEndNotification) {
      _dragging = false;
      _settleToPage();
      _schedulePrewarm();
    }
    return false;
  }

  void _onPageChanged(int index) {
    if (_animatingTo != null) return;
    final nextWeek = index + 1;
    if (widget.shownWeek.value != nextWeek) {
      widget.shownWeek.value = nextWeek;
    }
  }

  void _settleToPage() {
    if (!mounted || _dragging || _animatingTo != null) return;
    if (!_pagerController.hasClients) return;
    final page = _pagerController.page;
    if (page == null) return;
    final nextWeek = (page.round() + 1).clamp(1, widget.maxWeek);
    if (widget.shownWeek.value != nextWeek) {
      widget.shownWeek.value = nextWeek;
    }
  }

  @override
  Widget build(BuildContext context) {
    return NotificationListener<ScrollNotification>(
      onNotification: _onScrollNotification,
      child: PageView.builder(
        controller: _pagerController,
        dragStartBehavior: DragStartBehavior.down,
        allowImplicitScrolling: _neighborCacheEnabled,
        itemCount: widget.maxWeek,
        onPageChanged: _onPageChanged,
        itemBuilder: (context, index) {
          final week = index + 1;
          return RepaintBoundary(
            child: _TermWeekView(
              key: ValueKey<int>(week),
              model: widget.model,
              controller: widget.controller,
              week: week,
              onLayoutSnapshot: (snapshot) {
                if (week == widget.shownWeek.value || _layoutSnapshot == null) {
                  _onLayoutSnapshot(snapshot);
                }
              },
            ),
          );
        },
      ),
    );
  }
}

class _TermWeekView extends StatefulWidget {
  const _TermWeekView({
    super.key,
    required this.model,
    required this.controller,
    required this.week,
    this.onLayoutSnapshot,
  });

  final AppModel model;
  final TermScheduleController controller;
  final int week;
  final ValueChanged<CourseBlockLayoutSnapshot>? onLayoutSnapshot;

  @override
  State<_TermWeekView> createState() => _TermWeekViewState();
}

class _TermWeekViewState extends State<_TermWeekView> {
  late Listenable _prefsListenable;

  @override
  void initState() {
    super.initState();
    _prefsListenable = Listenable.merge(<Listenable>[
      widget.model.prefs.prefsNotifier,
      widget.model.prefs.appearanceNotifier,
    ]);
  }

  @override
  void didUpdateWidget(covariant _TermWeekView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.model != widget.model) {
      _prefsListenable = Listenable.merge(<Listenable>[
        widget.model.prefs.prefsNotifier,
        widget.model.prefs.appearanceNotifier,
      ]);
    }
  }

  @override
  Widget build(BuildContext context) {
    final model = widget.model;
    final controller = widget.controller;
    final week = widget.week;
    final resolved = controller.rawWeekFor(week);
    final remarks = controller.schedule?.remarks ?? const <ScheduleRemark>[];
    final bottomSafe = MediaQuery.paddingOf(context).bottom;

    return Column(
      children: <Widget>[
        _NoDateDayHeader(
          resolved: resolved,
          onOpenEntry: (item) => showEntryDetails(
            context,
            scheduleBlockEntryFromResolved(item),
            showEntryId: false,
          ),
        ),
        Expanded(
          child: ListenableBuilder(
            listenable: _prefsListenable,
            builder: (context, _) {
              final rows = math.max(
                controller.dataMaxPeriod,
                model.prefs.sectionCount,
              );
              return LayoutBuilder(
                builder: (context, constraints) {
                  if (resolved.items.isEmpty) {
                    return Center(
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(
                          32,
                          32,
                          32,
                          32 + bottomSafe,
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Icon(
                              Icons.beach_access_outlined,
                              size: 42,
                              color: Theme.of(context).hintColor,
                            ),
                            const SizedBox(height: 12),
                            Text(
                              '第 $week 周没有课',
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            if (remarks.isNotEmpty) ...<Widget>[
                              const SizedBox(height: 6),
                              Text(
                                '本学期另有 ${remarks.length} 项实践/其他课程，可在「课程」视图查看。',
                                textAlign: TextAlign.center,
                                style: Theme.of(context).textTheme.bodySmall
                                    ?.copyWith(
                                      color: Theme.of(context).hintColor,
                                    ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    );
                  }

                  final clearHeight = math.max(
                    0.0,
                    constraints.maxHeight - bottomSafe,
                  );
                  final rowHeight = model.prefs.autoFitCellHeight
                      ? computeAutoFitScheduleRowHeight(
                          clearHeight,
                          rows,
                          minHeight: minCellHeight,
                        )
                      : model.prefs.cellHeight;
                  final dayWidth =
                      (constraints.maxWidth - kScheduleTimeColumnWidth) / 7;
                  final styleSpec = CourseBlockStyleSpec.of(
                    context,
                    textScale: model.prefs.courseTextScale,
                  );
                  final timeAxis = ScheduleTimeAxisSpec.of(
                    context,
                    sections: model.prefs.activeSections,
                    timetableVersion: model.prefs.timetableVersion,
                  );
                  final captureSnapshot = widget.onLayoutSnapshot;
                  if (captureSnapshot != null &&
                      dayWidth > 0 &&
                      rowHeight > 0 &&
                      rows > 0) {
                    captureSnapshot(
                      CourseBlockLayoutSnapshot(
                        baseTextStyle: styleSpec.baseTextStyle,
                        boldText: styleSpec.boldText,
                        textScaler: styleSpec.textScaler,
                        textDirection: styleSpec.textDirection,
                        locale: styleSpec.locale,
                        dayWidth: dayWidth,
                        rowHeight: rowHeight,
                        rows: rows,
                        showTeacher: model.prefs.showTeacher,
                        showLocation: model.prefs.showLocation,
                        textScale: model.prefs.courseTextScale,
                        titleLayoutStyle: styleSpec.titleLayoutStyle,
                        detailLayoutStyle: styleSpec.detailLayoutStyle,
                      ),
                    );
                  }
                  final gridHeight = rows * rowHeight;
                  final hasRemarks = remarks.isNotEmpty;
                  final fitsViewport =
                      !hasRemarks && gridHeight <= clearHeight + 0.5;

                  final blocks = _buildBlocks(
                    context,
                    resolved: resolved,
                    rows: rows,
                    dayWidth: dayWidth,
                    rowHeight: rowHeight,
                    styleSpec: styleSpec,
                  );

                  return SingleChildScrollView(
                    dragStartBehavior: DragStartBehavior.down,
                    physics: fitsViewport
                        ? const NeverScrollableScrollPhysics()
                        : null,
                    padding: EdgeInsets.only(
                      bottom: fitsViewport ? bottomSafe : bottomSafe + 16,
                    ),
                    child: Column(
                      children: <Widget>[
                        SizedBox(
                          height: gridHeight,
                          child: Stack(
                            children: <Widget>[
                              Positioned.fill(
                                child: CustomPaint(
                                  painter: ScheduleGridPainter(
                                    rows: rows,
                                    rowHeight: rowHeight,
                                    lineColor: AppColors.of(context).gridLine,
                                    timeAxis: timeAxis,
                                  ),
                                ),
                              ),
                              ...blocks,
                            ],
                          ),
                        ),
                        if (hasRemarks)
                          ScheduleRemarksSection(remarks: remarks),
                      ],
                    ),
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }

  List<Widget> _buildBlocks(
    BuildContext context, {
    required ResolvedWeekView resolved,
    required int rows,
    required double dayWidth,
    required double rowHeight,
    required CourseBlockStyleSpec styleSpec,
  }) {
    final model = widget.model;
    final cellWidth = math.max(24.0, dayWidth - 4);
    final placements = computeWeekBlockPlacements(
      resolved,
      rows: rows,
      rowHeight: rowHeight,
    );
    return <Widget>[
      for (final p in placements)
        Positioned(
          left: kScheduleTimeColumnWidth + 2 + (p.day - 1) * dayWidth,
          top: p.top,
          width: cellWidth,
          height: p.outerHeight,
          child: CourseBlock(
            entry: scheduleBlockEntryFromResolved(p.item),
            width: cellWidth,
            height: p.outerHeight,
            styleSpec: styleSpec,
            showTeacher: model.prefs.showTeacher,
            showLocation: model.prefs.showLocation,
            textScale: model.prefs.courseTextScale,
            extraOverlapCount: p.coveredBelow.length,
            showBottomStackLip: p.overlapAtBottom,
            coveredTopInset: p.tuckTop,
            coveredBottomInset: p.tuckBottom,
            onTap: () {
              if (p.coveredBelow.isNotEmpty) {
                final scopedItems = <ResolvedCourseItem>[
                  p.item,
                  ...p.coveredBelow,
                ];
                final scopedCluster = OverlapCluster(
                  clusterKey: p.cluster.clusterKey,
                  day: p.cluster.day,
                  startPeriod: scopedItems
                      .map((e) => e.startPeriod)
                      .reduce(math.min),
                  endPeriod: scopedItems
                      .map((e) => e.endPeriod)
                      .reduce(math.max),
                  items: scopedItems,
                  pinnedItem: p.item,
                );
                showReadOnlyOverlapSheet(
                  context,
                  cluster: scopedCluster,
                  onPick: (picked) => showEntryDetails(
                    context,
                    scheduleBlockEntryFromResolved(picked),
                    showEntryId: false,
                  ),
                );
              } else {
                showEntryDetails(
                  context,
                  scheduleBlockEntryFromResolved(p.item),
                  showEntryId: false,
                );
              }
            },
          ),
        ),
    ];
  }
}

/// 纯星期表头：只显示周一至周日（无日期、无今天高亮），存在重叠课程的列保留轻圆点提示。
class _NoDateDayHeader extends StatelessWidget {
  const _NoDateDayHeader({required this.resolved, required this.onOpenEntry});

  final ResolvedWeekView resolved;
  final ValueChanged<ResolvedCourseItem> onOpenEntry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        children: <Widget>[
          const SizedBox(width: kScheduleTimeColumnWidth),
          for (var day = 1; day <= 7; day++)
            Expanded(
              child: Builder(
                builder: (context) {
                  final hasOverlap = resolved.hasOverlapOn(day);
                  final cell = Container(
                    margin: const EdgeInsets.symmetric(horizontal: 1),
                    padding: const EdgeInsets.symmetric(vertical: 5),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Text(
                          '周${kDayLabels[day - 1]}',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w500,
                            color: scheme.onSurface,
                          ),
                        ),
                        if (hasOverlap)
                          Container(
                            margin: const EdgeInsets.only(top: 2),
                            width: 5,
                            height: 5,
                            decoration: BoxDecoration(
                              color: scheme.primary.withValues(alpha: 0.65),
                              shape: BoxShape.circle,
                            ),
                          ),
                      ],
                    ),
                  );
                  if (!hasOverlap) return cell;
                  return InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () {
                      final firstOverlap = resolved.clustersByDay[day]
                          ?.where((c) => c.hasOverlap)
                          .firstOrNull;
                      if (firstOverlap != null) {
                        showReadOnlyOverlapSheet(
                          context,
                          cluster: firstOverlap,
                          onPick: onOpenEntry,
                        );
                      }
                    },
                    child: cell,
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 视图二：按课程号归类的课程清单视图（局部订阅筛选，单趟布局零 IntrinsicHeight）
// ---------------------------------------------------------------------------

class _TermCourseListView extends StatelessWidget {
  const _TermCourseListView({
    super.key,
    required this.summary,
    required this.examFilter,
  });

  final TermCourseSummary summary;
  final ValueNotifier<String> examFilter;

  @override
  Widget build(BuildContext context) {
    final bottomSafe = MediaQuery.paddingOf(context).bottom;
    final filterOptions = _buildFilterOptions(summary);
    final summaryCard = _CourseSummaryCard(summary: summary);
    final remarksSection = summary.remarks.isNotEmpty
        ? ScheduleRemarksSection(
            remarks: summary.remarks,
            title: '实践与其他课程',
            padding: const EdgeInsets.only(top: 4),
          )
        : null;

    final isDesktop =
        defaultTargetPlatform == TargetPlatform.windows ||
        defaultTargetPlatform == TargetPlatform.linux ||
        defaultTargetPlatform == TargetPlatform.macOS;
    final Widget content = ValueListenableBuilder<String>(
      valueListenable: examFilter,
      builder: (context, selectedFilter, _) {
        final activeFilter =
            filterOptions.any((opt) => opt.key == selectedFilter)
            ? selectedFilter
            : _kFilterAll;

        final visibleCourses = activeFilter == _kFilterAll
            ? summary.courses
            : <GroupedTermCourse>[
                for (final c in summary.courses)
                  if ((activeFilter == _kFilterUnmarked &&
                          c.examMethod.isEmpty) ||
                      c.examMethod == activeFilter)
                    c,
              ];

        return CustomScrollView(
          slivers: <Widget>[
            SliverPadding(
              padding: EdgeInsets.fromLTRB(16, 4, 16, 20 + bottomSafe),
              sliver: SliverMainAxisGroup(
                slivers: <Widget>[
                  SliverToBoxAdapter(child: summaryCard),
                  if (filterOptions.length >= 3) ...<Widget>[
                    const SliverToBoxAdapter(child: SizedBox(height: 12)),
                    SliverToBoxAdapter(
                      child: SelectionContainer.disabled(
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: <Widget>[
                            for (final opt in filterOptions)
                              TactileOptionPill(
                                label: '${opt.label} ${opt.count}',
                                selected: activeFilter == opt.key,
                                onTap: () {
                                  if (examFilter.value != opt.key) {
                                    examFilter.value = opt.key;
                                  }
                                },
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                  if (visibleCourses.isNotEmpty) ...<Widget>[
                    const SliverToBoxAdapter(child: SizedBox(height: 12)),
                    SliverList.builder(
                      itemCount: visibleCourses.length,
                      itemBuilder: (context, index) => Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: _GroupedCourseCard(
                          course: visibleCourses[index],
                        ),
                      ),
                    ),
                  ],
                  if (remarksSection != null) ...<Widget>[
                    const SliverToBoxAdapter(child: SizedBox(height: 6)),
                    SliverToBoxAdapter(child: remarksSection),
                  ],
                ],
              ),
            ),
          ],
        );
      },
    );
    return isDesktop ? SelectionArea(child: content) : content;
  }

  static List<({String key, String label, int count})> _buildFilterOptions(
    TermCourseSummary summary,
  ) {
    return <({String key, String label, int count})>[
      (key: _kFilterAll, label: '全部', count: summary.courseCount),
      for (final entry in summary.examMethodCounts.entries)
        (key: entry.key, label: entry.key, count: entry.value),
      if (summary.unmarkedExamCount > 0)
        (key: _kFilterUnmarked, label: '未安排', count: summary.unmarkedExamCount),
    ];
  }
}

class _CourseSummaryCard extends StatelessWidget {
  const _CourseSummaryCard({required this.summary});

  final TermCourseSummary summary;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Card(
      elevation: 0,
      color: scheme.secondaryContainer.withValues(alpha: 0.35),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.card),
        side: BorderSide(color: scheme.secondary.withValues(alpha: 0.22)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    '学期课程',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSecondaryContainer,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: <Widget>[
                      Text(
                        '${summary.courseCount}',
                        style: theme.textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.bold,
                          color: scheme.primary,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '门',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSecondaryContainer,
                        ),
                      ),
                      if (summary.remarkCount > 0) ...<Widget>[
                        const SizedBox(width: 8),
                        Text(
                          '+ ${summary.remarkCount} 项实践/其他',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
            if (summary.hasAnyCredits) ...<Widget>[
              Container(
                height: 36,
                width: 1,
                color: scheme.outlineVariant.withValues(alpha: 0.5),
              ),
              Padding(
                padding: const EdgeInsets.only(left: 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '总学分',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSecondaryContainer,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _formatCredits(summary.totalCredits),
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                        color: scheme.onSurface,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _GroupedCourseCard extends StatelessWidget {
  const _GroupedCourseCard({required this.course});

  final GroupedTermCourse course;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final palette = CoursePalette.of(course.name);
    final weekSummary = course.weekSummary;

    final metaParts = <String>[
      if (course.courseCode.isNotEmpty) '课程号 ${course.courseCode}',
      if (course.creditsText.isNotEmpty) '${course.creditsText} 学分',
      if (course.courseNature.isNotEmpty) course.courseNature,
    ];
    final teacherWeekParts = <String>[
      if (course.teachers.isNotEmpty) course.teachers.join('、'),
      if (weekSummary.isNotEmpty) weekSummary,
    ];

    return Material(
      color: scheme.surfaceContainerLowest,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.card),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.55)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => showGroupedCourseDetails(context, course: course),
        // 紧凑内缩圆头胶囊色条：距左缘 7dp、上下留白 12dp 避开 20dp 卡片大圆角，
        // 既不占过多横宽又无硬裁切毛刺，且保留 Stack 单趟布局零 IntrinsicHeight 开销。
        child: Stack(
          children: <Widget>[
            Positioned(
              left: 7,
              top: 12,
              bottom: 12,
              width: 3.5,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: palette.foreground.withValues(alpha: 0.72),
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(19, 12, 12, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          course.name,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                            color: scheme.onSurface,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      _ExamMethodBadge(examMethod: course.examMethod),
                    ],
                  ),
                  if (metaParts.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 5),
                    Text(
                      metaParts.join(' · '),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                  if (teacherWeekParts.isNotEmpty ||
                      course.slots.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 5),
                    Row(
                      children: <Widget>[
                        if (teacherWeekParts.isNotEmpty) ...<Widget>[
                          Icon(
                            Icons.person_outline_rounded,
                            size: 13.5,
                            color: theme.hintColor,
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Text(
                              teacherWeekParts.join(' · '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.hintColor,
                              ),
                            ),
                          ),
                        ] else
                          const Spacer(),
                        if (course.slots.isNotEmpty) ...<Widget>[
                          const SizedBox(width: 8),
                          SelectionContainer.disabled(
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Text(
                                  '${course.slots.length}段',
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: theme.hintColor,
                                  ),
                                ),
                                Icon(
                                  Icons.chevron_right_rounded,
                                  size: 15,
                                  color: theme.hintColor,
                                ),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ExamMethodBadge extends StatelessWidget {
  const _ExamMethodBadge({required this.examMethod});

  final String examMethod;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final colors = AppColors.of(context);
    final trimmed = examMethod.trim();

    final (String text, Color bg, Color fg) = _styleFor(
      trimmed,
      scheme,
      colors,
    );

    return SelectionContainer.disabled(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(AppRadius.micro),
        ),
        child: Text(
          text,
          style: TextStyle(
            fontSize: 11,
            height: 1.15,
            fontWeight: FontWeight.w600,
            color: fg,
          ),
        ),
      ),
    );
  }

  static (String, Color, Color) _styleFor(
    String value,
    ColorScheme scheme,
    AppColors colors,
  ) {
    if (value.isEmpty) {
      return (
        '未安排',
        scheme.surfaceContainerHighest.withValues(alpha: 0.55),
        scheme.onSurfaceVariant,
      );
    }
    if (value.contains('考试') ||
        value.contains('闭卷') ||
        value.contains('开卷') ||
        value.contains('机试')) {
      return (
        value,
        colors.warningStrong.withValues(alpha: 0.13),
        colors.warningStrong,
      );
    }
    if (value.contains('考查') ||
        value.contains('论文') ||
        value.contains('报告') ||
        value.contains('实践')) {
      return (
        value,
        colors.scoreExcellent.withValues(alpha: 0.13),
        colors.scoreExcellent,
      );
    }
    return (value, scheme.primary.withValues(alpha: 0.12), scheme.primary);
  }
}

// ---------------------------------------------------------------------------
// 空态与错误态
// ---------------------------------------------------------------------------

class _TermEmptyState extends StatelessWidget {
  const _TermEmptyState({
    required this.isFutureTerm,
    required this.title,
    required this.subtitle,
    this.onRefresh,
  });

  final bool isFutureTerm;
  final String title;
  final String subtitle;
  final VoidCallback? onRefresh;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              isFutureTerm ? Icons.event_note_outlined : Icons.inbox_outlined,
              size: 46,
              color: theme.hintColor,
            ),
            const SizedBox(height: 12),
            Text(title, style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.hintColor,
              ),
            ),
            if (onRefresh != null) ...<Widget>[
              const SizedBox(height: 16),
              TactileActionButton(
                variant: TactileActionVariant.outlined,
                onPressed: onRefresh,
                label: const Text('刷新重试'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _TermErrorState extends StatelessWidget {
  const _TermErrorState({
    required this.message,
    required this.needsRelogin,
    required this.onRetry,
    required this.onRelogin,
  });

  final String message;
  final bool needsRelogin;
  final VoidCallback onRetry;
  final VoidCallback onRelogin;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(Icons.error_outline_rounded, size: 44, color: scheme.error),
            const SizedBox(height: 12),
            Text('课表获取失败', style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            Text(
              message,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.hintColor,
              ),
            ),
            const SizedBox(height: 16),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (needsRelogin)
                  TactileActionButton(
                    variant: TactileActionVariant.filled,
                    onPressed: onRelogin,
                    label: const Text('重新登录'),
                  )
                else
                  TactileActionButton(
                    variant: TactileActionVariant.filled,
                    onPressed: onRetry,
                    label: const Text('重试'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _InlineErrorBanner extends StatelessWidget {
  const _InlineErrorBanner({
    required this.message,
    required this.needsRelogin,
    required this.onRetry,
    required this.onRelogin,
  });

  final String message;
  final bool needsRelogin;
  final VoidCallback onRetry;
  final VoidCallback onRelogin;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: scheme.errorContainer.withValues(alpha: 0.45),
          borderRadius: BorderRadius.circular(AppRadius.medium),
          border: Border.all(color: scheme.error.withValues(alpha: 0.25)),
        ),
        child: Row(
          children: <Widget>[
            Icon(Icons.error_outline_rounded, size: 18, color: scheme.error),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '刷新失败：$message',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
              ),
            ),
            const SizedBox(width: 6),
            TextButton(
              onPressed: needsRelogin ? onRelogin : onRetry,
              style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
              child: Text(needsRelogin ? '重新登录' : '重试'),
            ),
          ],
        ),
      ),
    );
  }
}

String _formatCredits(double value) {
  final rounded = value.roundToDouble();
  if ((value - rounded).abs() < 0.001) {
    return rounded.toStringAsFixed(0);
  }
  return value.toStringAsFixed(1);
}

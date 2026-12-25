/// 学业页面：学期考试日程与成绩绩点概览。
///
/// 包含两大模块：
///  1. 近期考试安排：下一场考试倒计时 Hero 焦点卡片、考场座位号、考试列表（排序置顶沉底）；
///  2. 学期成绩与绩点：学期平均学分绩点 (GPA)、总修学分/已获学分统计、评教拦截提醒、课程成绩明细。
///
/// 采用独立状态订阅，滚动底部留足 [FloatingDock.contentInset] 避开悬浮胶囊。
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:zf_academic/zf_academic.dart';

import '../src/academic_service.dart';
import '../src/app_model.dart';
import '../src/term_calendar.dart';
import '../theme/app_theme.dart';
import '../widgets/app_menu.dart';
import '../widgets/floating_dock.dart';
import '../widgets/status_popup.dart';
import '../widgets/tactile_button.dart';
import '../widgets/term_selector_button.dart';

class AcademicPage extends StatefulWidget {
  const AcademicPage({
    super.key,
    required this.model,
    this.isActive = true,
    this.isActiveListenable,
    @visibleForTesting this.nowProvider,
  });

  final AppModel model;

  /// 当前标签页是否处于激活展示态；离屏预挂载时传入 `false`，延迟到真正切入再触发网络加载。
  final bool isActive;

  /// 可选活跃状态通知源：由宿主（如 HomeShell）传入时可缓存页面实例且零重建感知切换。
  final ValueListenable<bool>? isActiveListenable;

  /// 仅测试注入时钟用；生产环境默认使用 [DateTime.now]。
  @visibleForTesting
  final DateTime Function()? nowProvider;

  @override
  State<AcademicPage> createState() => _AcademicPageState();
}

class _AcademicPageState extends State<AcademicPage> {
  AppModel get model => widget.model;
  bool _loadCheckScheduled = false;
  final Set<String> _expandedGradeKeys = <String>{};
  String _expandedGradesTerm = '';
  final ValueNotifier<({GradeSortField field, bool descending})>
  _gradeSortNotifier = ValueNotifier<({GradeSortField field, bool descending})>(
    (field: GradeSortField.original, descending: true),
  );
  ({
    List<GradeItem> source,
    GradeSortField field,
    bool descending,
    List<GradeItem> result,
  })?
  _sortedGradesCache;

  _ExamPresentation? _presentation;
  Timer? _transitionTimer;
  late final AppLifecycleListener _lifecycle;
  ValueListenable<TickerModeData>? _tickerModeNotifier;
  bool _tickersEnabled = true;
  bool _wasEffectivelyActive = false;

  DateTime _now() => widget.nowProvider?.call() ?? DateTime.now();

  bool get _isTabActive => widget.isActiveListenable?.value ?? widget.isActive;

  bool get _isEffectivelyActive => _isTabActive && _tickersEnabled;

  late Listenable _pageListenable;
  late Listenable _popupListenable;

  @override
  void initState() {
    super.initState();
    _pageListenable = Listenable.merge(<Listenable>[
      model.academic,
      model.scheduleState,
    ]);
    _popupListenable = Listenable.merge(<Listenable>[
      model.hints,
      model.routeNotifier,
      model.academic,
    ]);
    _lifecycle = AppLifecycleListener(
      onShow: _onAppForeground,
      onResume: _onAppForeground,
    );
    widget.isActiveListenable?.addListener(_syncEffectiveActivity);
    _wasEffectivelyActive = _isEffectivelyActive;
    if (_wasEffectivelyActive) {
      _scheduleInitialLoadCheck();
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
      _syncEffectiveActivity();
    }
  }

  @override
  void didUpdateWidget(covariant AcademicPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.model != widget.model) {
      _pageListenable = Listenable.merge(<Listenable>[
        model.academic,
        model.scheduleState,
      ]);
      _popupListenable = Listenable.merge(<Listenable>[
        model.hints,
        model.routeNotifier,
        model.academic,
      ]);
    }
    if (oldWidget.isActiveListenable != widget.isActiveListenable) {
      oldWidget.isActiveListenable?.removeListener(_syncEffectiveActivity);
      widget.isActiveListenable?.addListener(_syncEffectiveActivity);
    }
    _syncEffectiveActivity();
  }

  @override
  void dispose() {
    _tickerModeNotifier?.removeListener(_onTickerModeChanged);
    widget.isActiveListenable?.removeListener(_syncEffectiveActivity);
    _transitionTimer?.cancel();
    _gradeSortNotifier.dispose();
    _lifecycle.dispose();
    super.dispose();
  }

  void _onTickerModeChanged() {
    if (!mounted) return;
    _tickersEnabled = _tickerModeNotifier?.value.enabled ?? true;
    _syncEffectiveActivity();
  }

  /// 仿 FlClash ActivePollingMixin：离开当前页或被二级页遮挡时立即停掉跃迁定时器，
  /// 重新回到前台活跃态时恢复检查并重新对齐下一次跃迁时刻。
  void _syncEffectiveActivity() {
    final active = _isEffectivelyActive;
    if (active == _wasEffectivelyActive) return;
    _wasEffectivelyActive = active;
    if (!active) {
      _transitionTimer?.cancel();
      _transitionTimer = null;
      return;
    }
    _scheduleInitialLoadCheck();
    _onAppForeground();
  }

  void _onAppForeground() {
    if (!mounted || !_isEffectivelyActive) return;
    final p = _presentation;
    if (p == null) return;
    final now = _now();
    if (!p.isFresh(model.academic.exams, now)) {
      _transitionTimer?.cancel();
      _transitionTimer = null;
      setState(() => _presentation = null);
    } else if (p.nextTransitionAt != null) {
      // 休眠醒来后重新按当前剩余时长对齐定时器，防止系统挂起导致漂移。
      _armTimer(now, p.nextTransitionAt);
    }
  }

  void _armTimer(DateTime now, DateTime? target) {
    _transitionTimer?.cancel();
    _transitionTimer = null;
    if (target == null || !_isEffectivelyActive) return;
    final raw = target.difference(now);
    final delay = raw > Duration.zero
        ? raw + const Duration(milliseconds: 50)
        : const Duration(milliseconds: 200);
    _transitionTimer = Timer(delay, () {
      _transitionTimer = null;
      if (mounted && _isEffectivelyActive) {
        setState(() => _presentation = null);
      }
    });
  }

  void _scheduleInitialLoadCheck() {
    if (_loadCheckScheduled) return;
    _loadCheckScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadCheckScheduled = false;
      if (!mounted || !_isTabActive) return;
      if (model.academic.exams.isEmpty &&
          model.academic.grades.isEmpty &&
          !model.academic.academicLoading &&
          !model.academic.isNotEvaluated) {
        model.academic.loadAcademicData();
      }
    });
  }

  _ExamPresentation? _resolvePresentation(List<ExamItem> exams, bool loading) {
    if (loading || exams.isEmpty) {
      _presentation = null;
      _transitionTimer?.cancel();
      _transitionTimer = null;
      return null;
    }
    final now = _now();
    final current = _presentation;
    if (current != null && current.isFresh(exams, now)) {
      return current;
    }
    final next = _ExamPresentation.from(exams, now);
    _presentation = next;
    _armTimer(now, next.nextTransitionAt);
    return next;
  }

  List<GradeItem> _resolveSortedGrades(
    List<GradeItem> grades,
    ({GradeSortField field, bool descending}) sort,
  ) {
    final cached = _sortedGradesCache;
    if (cached != null &&
        identical(cached.source, grades) &&
        cached.field == sort.field &&
        cached.descending == sort.descending) {
      return cached.result;
    }
    final result = sortGrades(
      grades,
      field: sort.field,
      descending: sort.descending,
    );
    _sortedGradesCache = (
      source: grades,
      field: sort.field,
      descending: sort.descending,
      result: result,
    );
    return result;
  }

  void _onSelectGradeSort(GradeSortField field) {
    final cur = _gradeSortNotifier.value;
    if (cur.field == field) {
      if (field == GradeSortField.original) return;
      _gradeSortNotifier.value = (field: field, descending: !cur.descending);
      return;
    }
    _gradeSortNotifier.value = (
      field: field,
      descending: field.defaultDescending,
    );
  }

  void _onToggleGradeSortDirection() {
    final cur = _gradeSortNotifier.value;
    if (cur.field == GradeSortField.original) return;
    _gradeSortNotifier.value = (field: cur.field, descending: !cur.descending);
  }

  void _toggleGradeExpanded(GradeItem grade) {
    final key = gradeDetailKey(grade);
    final expanding = !_expandedGradeKeys.contains(key);
    setState(() {
      if (expanding) {
        _expandedGradeKeys.add(key);
      } else {
        _expandedGradeKeys.remove(key);
      }
    });
    if (expanding &&
        grade.components == null &&
        !model.academic.isGradeDetailLoading(grade)) {
      unawaited(model.academic.loadGradeDetails(grade));
    }
  }

  Future<void> _refreshTermAndSyncExpanded() async {
    await model.academic.refreshAcademicData();
    if (!mounted || _expandedGradeKeys.isEmpty) return;
    for (final grade in model.academic.grades) {
      if (_expandedGradeKeys.contains(gradeDetailKey(grade)) &&
          grade.components == null &&
          grade.classSectionId.isNotEmpty &&
          !model.academic.isGradeDetailLoading(grade)) {
        unawaited(model.academic.loadGradeDetails(grade));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _pageListenable,
      builder: (context, _) {
        final currentTermId = model.academic.academicTermId;
        final effectiveGradesTerm = model.academic.loadedAcademicTerm.isNotEmpty
            ? model.academic.loadedAcademicTerm
            : currentTermId;
        if (effectiveGradesTerm.isNotEmpty &&
            _expandedGradesTerm != effectiveGradesTerm) {
          if (_expandedGradesTerm.isNotEmpty) {
            _expandedGradeKeys.clear();
          }
          _expandedGradesTerm = effectiveGradesTerm;
        }
        final terms = model.scheduleState.terms?.items ?? const <Term>[];
        final currentTermStart =
            (currentTermId.isNotEmpty &&
                currentTermId == model.scheduleState.termId &&
                model.academic.loadedAcademicTerm == model.scheduleState.termId)
            ? model.scheduleState.termStart
            : null;

        final bool showExamsLoading =
            model.academic.academicLoading && model.academic.exams.isEmpty;
        final examPresentation = _resolvePresentation(
          model.academic.exams,
          showExamsLoading,
        );

        return Scaffold(
          appBar: TactileAppBar(
            title: const Text('学业概览'),
            actions: <Widget>[
              TermSelectorButton(
                currentTermId: currentTermId,
                terms: terms,
                studentId: model.session.studentId,
                serverCurrentTermId: model.scheduleState.terms?.currentId,
                onSelected: (termId) => model.academic.setAcademicTerm(termId),
              ),
              Padding(
                padding: const EdgeInsets.only(left: 6, right: 10),
                child: TactileIconButton(
                  icon: const Icon(Icons.refresh_rounded),
                  tooltip: '刷新学业数据',
                  onPressed: model.academic.academicLoading
                      ? null
                      : () => unawaited(_refreshTermAndSyncExpanded()),
                ),
              ),
            ],
          ),
          body: Stack(
            children: <Widget>[
              Positioned.fill(
                child: CustomScrollView(
                  slivers: <Widget>[
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(
                        16,
                        8,
                        16,
                        FloatingDock.contentInset(context),
                      ),
                      sliver: SliverMainAxisGroup(
                        slivers: <Widget>[
                          SliverToBoxAdapter(
                            child: _SectionHeader(
                              title: '考试安排',
                              subtitle: model.academic.exams.isNotEmpty
                                  ? '共 ${model.academic.exams.length} 门考试'
                                  : null,
                            ),
                          ),
                          const SliverToBoxAdapter(child: SizedBox(height: 8)),
                          ..._buildExamSectionSlivers(
                            context,
                            exams: model.academic.exams,
                            loading: showExamsLoading,
                            presentation: examPresentation,
                            currentTermStart: currentTermStart,
                          ),
                          const SliverToBoxAdapter(child: SizedBox(height: 20)),
                          ValueListenableBuilder<
                            ({GradeSortField field, bool descending})
                          >(
                            valueListenable: _gradeSortNotifier,
                            builder: (context, sort, _) {
                              final sortedGrades = _resolveSortedGrades(
                                model.academic.grades,
                                sort,
                              );
                              return SliverMainAxisGroup(
                                slivers: <Widget>[
                                  SliverToBoxAdapter(
                                    child: _SectionHeader(
                                      title: '成绩查询',
                                      subtitle: sortedGrades.isNotEmpty
                                          ? '共 ${sortedGrades.length} 门成绩'
                                          : null,
                                      trailing: sortedGrades.length > 1
                                          ? _GradeSortButton(
                                              field: sort.field,
                                              descending: sort.descending,
                                              onSelectField: _onSelectGradeSort,
                                              onToggleDirection:
                                                  _onToggleGradeSortDirection,
                                            )
                                          : null,
                                    ),
                                  ),
                                  const SliverToBoxAdapter(
                                    child: SizedBox(height: 8),
                                  ),
                                  if (model
                                      .academic
                                      .isNotEvaluated) ...<Widget>[
                                    const SliverToBoxAdapter(
                                      child: _EvaluationWarningBanner(),
                                    ),
                                    const SliverToBoxAdapter(
                                      child: SizedBox(height: 12),
                                    ),
                                  ],
                                  ..._buildGradeSectionSlivers(
                                    context,
                                    grades: sortedGrades,
                                    stats: model.academic.gradeStats,
                                    isNotEvaluated:
                                        model.academic.isNotEvaluated,
                                    loading:
                                        model.academic.academicLoading &&
                                        model.academic.grades.isEmpty,
                                    expandedKeys: _expandedGradeKeys,
                                    isDetailLoading:
                                        model.academic.isGradeDetailLoading,
                                    detailErrorOf:
                                        model.academic.gradeDetailError,
                                    onToggleGrade: _toggleGradeExpanded,
                                    onRetryGrade: (grade) => unawaited(
                                      model.academic.loadGradeDetails(
                                        grade,
                                        forceRefresh: true,
                                      ),
                                    ),
                                    onRefreshTerm:
                                        model.academic.academicLoading
                                        ? null
                                        : () => unawaited(
                                            _refreshTermAndSyncExpanded(),
                                          ),
                                  ),
                                ],
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              // 学业专属提示气泡：附着于学业页，随横向平移手势一同滑入/滑出。
              Positioned(
                top: 6,
                right: 10,
                child: ListenableBuilder(
                  listenable: _popupListenable,
                  builder: (context, _) =>
                      StatusPopup(model: model, scope: HintScope.academic),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title, this.subtitle, this.trailing});

  final String title;
  final String? subtitle;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Row(
      children: <Widget>[
        Expanded(
          child: Row(
            children: <Widget>[
              Flexible(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                    color: scheme.onSurface,
                  ),
                ),
              ),
              if (subtitle != null) ...<Widget>[
                const SizedBox(width: 8),
                Text(
                  subtitle!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.outline,
                  ),
                ),
              ],
            ],
          ),
        ),
        if (trailing != null) ...<Widget>[const SizedBox(width: 8), trailing!],
      ],
    );
  }
}

class _GradeSortButton extends StatelessWidget {
  const _GradeSortButton({
    required this.field,
    required this.descending,
    required this.onSelectField,
    required this.onToggleDirection,
  });

  final GradeSortField field;
  final bool descending;
  final ValueChanged<GradeSortField> onSelectField;
  final VoidCallback onToggleDirection;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final active = field != GradeSortField.original;
    final fg = active ? scheme.primary : scheme.outline;
    final activeBg = scheme.primaryContainer.withValues(alpha: 0.45);
    final pillRadius = BorderRadius.circular(16);

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Builder(
          builder: (anchorContext) => Material(
            color: active ? activeBg : Colors.transparent,
            borderRadius: pillRadius,
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              key: const Key('grade-sort-field-button'),
              onTap: () => unawaited(
                showAppMenu<GradeSortField>(
                  context: anchorContext,
                  anchorRadius: 16,
                  items: <AppMenuItem<GradeSortField>>[
                    for (final f in GradeSortField.values)
                      AppMenuItem<GradeSortField>(
                        value: f,
                        label: f.label,
                        selected: f == field,
                        trailing: f == field
                            ? Icon(
                                f == GradeSortField.original
                                    ? Icons.check_rounded
                                    : (descending
                                          ? Icons.arrow_downward_rounded
                                          : Icons.arrow_upward_rounded),
                                size: 17,
                                color: scheme.primary,
                              )
                            : null,
                      ),
                  ],
                  onSelected: onSelectField,
                ),
              ),
              child: SizedBox(
                height: 32,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(Icons.sort_rounded, size: 15, color: fg),
                      const SizedBox(width: 4),
                      Text(
                        active ? field.label : '排序',
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: fg,
                          fontWeight: active
                              ? FontWeight.w600
                              : FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        if (active) ...<Widget>[
          const SizedBox(width: 6),
          Tooltip(
            message: descending ? '降序（点击切换升序）' : '升序（点击切换降序）',
            child: Material(
              color: activeBg,
              borderRadius: pillRadius,
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                key: const Key('grade-sort-direction-button'),
                onTap: onToggleDirection,
                child: SizedBox(
                  width: 32,
                  height: 32,
                  child: Icon(
                    descending
                        ? Icons.arrow_downward_rounded
                        : Icons.arrow_upward_rounded,
                    size: 16,
                    color: scheme.primary,
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// 判断考试是否已结束。
///
/// 判定规则：委托给 [ExamItem.effectiveEndTime] 计算有效结束时刻。
bool isExamPast(ExamItem exam, DateTime now) {
  final end = exam.effectiveEndTime;
  if (end != null) {
    return !end.isAfter(now);
  }
  return false;
}

final RegExp _examTimeOfDayRegex = RegExp(r'\d{1,2}:\d{2}');
final RegExp _examHasWeekOrWeekdayRegex = RegExp(
  r'(第\s*\d+\s*周|周[一二三四五六日天]|星期[一二三四五六日天])',
);

const List<String> _examWeekdayLabels = <String>[
  '周一',
  '周二',
  '周三',
  '周四',
  '周五',
  '周六',
  '周日',
];

/// 格式化考试时间文本：当前学期存在 `currentTermStart` 且考试落在第 1 周及以后时追加 `·第X周 周X`。
@visibleForTesting
String formatExamTimeLabel(ExamItem exam, {DateTime? currentTermStart}) {
  if (exam.rawTimeStr.isEmpty) return '时间未公布';
  final start = exam.startTime;
  if (start == null || currentTermStart == null) {
    return exam.rawTimeStr;
  }
  if (_examHasWeekOrWeekdayRegex.hasMatch(exam.rawTimeStr)) {
    return exam.rawTimeStr;
  }
  final startMonday = mondayOf(currentTermStart);
  final examDay = dayOnly(start);
  if (examDay.isBefore(startMonday)) {
    return exam.rawTimeStr;
  }
  final week = weekOf(startMonday, examDay);
  final weekday = _examWeekdayLabels[start.weekday - 1];
  return '${exam.rawTimeStr}·第$week周 $weekday';
}

class _ExamPresentation {
  const _ExamPresentation({
    required this.source,
    required this.now,
    required this.nextTransitionAt,
    required this.nextUpcoming,
    required this.remainingExams,
    required this.remainingPastFlags,
  });

  factory _ExamPresentation.from(List<ExamItem> exams, DateTime now) {
    final sorted = sortAcademicExams(exams, now: now);
    ExamItem? nextUpcoming;
    DateTime? nextTransitionAt;

    void consider(DateTime? moment) {
      if (moment == null || !moment.isAfter(now)) return;
      if (nextTransitionAt == null || moment.isBefore(nextTransitionAt!)) {
        nextTransitionAt = moment;
      }
    }

    for (final e in sorted) {
      consider(e.effectiveEndTime);
      consider(e.startTime);
      if (nextUpcoming == null && !isExamPast(e, now) && e.startTime != null) {
        nextUpcoming = e;
      }
    }
    if (nextUpcoming != null) {
      // 有未结束且带日期的考试时纳入次日零点，覆盖「还剩 N 天 → 明天考试 → 今天考试」。
      consider(DateTime(now.year, now.month, now.day + 1));
    }

    final remaining = nextUpcoming != null
        ? sorted.where((e) => e != nextUpcoming).toList(growable: false)
        : sorted;
    return _ExamPresentation(
      source: exams,
      now: now,
      nextTransitionAt: nextTransitionAt,
      nextUpcoming: nextUpcoming,
      remainingExams: remaining,
      remainingPastFlags: <bool>[for (final e in remaining) isExamPast(e, now)],
    );
  }

  final List<ExamItem> source;
  final DateTime now;
  final DateTime? nextTransitionAt;
  final ExamItem? nextUpcoming;
  final List<ExamItem> remainingExams;
  final List<bool> remainingPastFlags;

  /// 当数据引用未变、时钟未回拨且尚未到达下一次状态跃迁时刻时，展示快照严格有效。
  bool isFresh(List<ExamItem> exams, DateTime t) =>
      identical(source, exams) &&
      !t.isBefore(now) &&
      (nextTransitionAt == null || t.isBefore(nextTransitionAt!));
}

/// 考试安排列表排序规则：
///  1. 进行中/未来的考试排在最前，按日期与时刻升序排列（确保下一门要考的永远在最顶端）；
///  2. 时间未公布的考试紧随其后；
///  3. 已结束的考试自动下沉到底部（内部同样按时间升序排序）。
List<ExamItem> sortAcademicExams(List<ExamItem> exams, {DateTime? now}) {
  final current = now ?? DateTime.now();
  final list = List<ExamItem>.of(exams);

  int tierOf(ExamItem e) {
    if (isExamPast(e, current)) return 2; // 已结束：挪到底部
    if (e.startTime != null) return 0; // 进行中/未来：置顶
    return 1; // 未定具体时间：居中
  }

  list.sort((a, b) {
    final tierA = tierOf(a);
    final tierB = tierOf(b);
    if (tierA != tierB) {
      return tierA.compareTo(tierB);
    }
    // Tier 0 (进行中/未来)：按日期升序，同日有具体时间的排在仅有日期前，再按时间升序
    if (tierA == 0) {
      final dateA = DateTime(
        a.startTime!.year,
        a.startTime!.month,
        a.startTime!.day,
      );
      final dateB = DateTime(
        b.startTime!.year,
        b.startTime!.month,
        b.startTime!.day,
      );
      final dateCmp = dateA.compareTo(dateB);
      if (dateCmp != 0) return dateCmp;

      final hasTimeA = _examTimeOfDayRegex.hasMatch(a.rawTimeStr);
      final hasTimeB = _examTimeOfDayRegex.hasMatch(b.rawTimeStr);
      if (hasTimeA != hasTimeB) {
        return hasTimeA ? -1 : 1;
      }

      final cmp = a.startTime!.compareTo(b.startTime!);
      if (cmp != 0) return cmp;
      if (a.endTime != null && b.endTime != null) {
        final endCmp = a.endTime!.compareTo(b.endTime!);
        if (endCmp != 0) return endCmp;
      }
      return a.courseName.compareTo(b.courseName);
    }
    // Tier 1 (未定时间)：按课程名
    if (tierA == 1) {
      return a.courseName.compareTo(b.courseName);
    }
    // Tier 2 (已结束)：按 startTime 升序排在底部
    if (a.startTime != null && b.startTime != null) {
      final cmp = a.startTime!.compareTo(b.startTime!);
      if (cmp != 0) return cmp;
    } else if (a.startTime != null) {
      return -1;
    } else if (b.startTime != null) {
      return 1;
    }
    if (a.endTime != null && b.endTime != null) {
      final endCmp = a.endTime!.compareTo(b.endTime!);
      if (endCmp != 0) return endCmp;
    }
    return a.courseName.compareTo(b.courseName);
  });

  return list;
}

List<Widget> _buildExamSectionSlivers(
  BuildContext context, {
  required List<ExamItem> exams,
  required bool loading,
  required _ExamPresentation? presentation,
  DateTime? currentTermStart,
}) {
  final theme = Theme.of(context);
  final scheme = theme.colorScheme;

  if (loading) {
    return <Widget>[
      SliverToBoxAdapter(
        child: Card(
          elevation: 0,
          color: scheme.surfaceContainerHighest.withValues(alpha: 0.4),
          child: const Padding(
            padding: EdgeInsets.all(28.0),
            child: Center(
              child: SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          ),
        ),
      ),
    ];
  }

  if (exams.isEmpty || presentation == null) {
    return <Widget>[
      SliverToBoxAdapter(
        child: Card(
          elevation: 0,
          color: scheme.surfaceContainerHighest.withValues(alpha: 0.3),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 32, horizontal: 16),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Icon(
                    Icons.event_available_outlined,
                    size: 40,
                    color: scheme.outline,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '暂无考试安排数据',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.outline,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ];
  }

  final nextUpcoming = presentation.nextUpcoming;
  final remainingExams = presentation.remainingExams;
  final remainingPastFlags = presentation.remainingPastFlags;
  final cardColor =
      CardTheme.of(context).color ??
      (theme.useMaterial3 ? scheme.surfaceContainerLow : theme.cardColor);
  final borderSide = BorderSide(
    color: scheme.outlineVariant.withValues(alpha: 0.5),
  );

  return <Widget>[
    if (nextUpcoming != null) ...<Widget>[
      SliverToBoxAdapter(
        child: NextExamHeroCard(
          exam: nextUpcoming,
          now: presentation.now,
          currentTermStart: currentTermStart,
        ),
      ),
      if (remainingExams.isNotEmpty)
        const SliverToBoxAdapter(child: SizedBox(height: 12)),
    ],
    if (remainingExams.isNotEmpty)
      SliverMainAxisGroup(
        key: const Key('academic-exam-list-card'),
        slivers: <Widget>[
          SliverList.builder(
            itemCount: remainingExams.length,
            itemBuilder: (context, i) => _LazyCardSegment(
              isFirst: i == 0,
              isLast: i == remainingExams.length - 1,
              color: cardColor,
              side: borderSide,
              showTopDivider: i > 0,
              child: _ExamListTile(
                exam: remainingExams[i],
                isPast: remainingPastFlags[i],
                currentTermStart: currentTermStart,
              ),
            ),
          ),
        ],
      ),
  ];
}

@visibleForTesting
class NextExamHeroCard extends StatelessWidget {
  const NextExamHeroCard({
    super.key,
    required this.exam,
    required this.now,
    this.currentTermStart,
  });

  final ExamItem exam;
  final DateTime now;
  final DateTime? currentTermStart;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final colors = AppColors.of(context);

    final start = exam.startTime;
    String countdownLabel;
    Color badgeColor = scheme.primary;
    Color badgeTextColor = scheme.onPrimary;

    if (start != null) {
      final hasSpecificTime = _examTimeOfDayRegex.hasMatch(exam.rawTimeStr);
      final effectiveEnd =
          exam.effectiveEndTime ??
          DateTime(start.year, start.month, start.day, 23, 59, 59);

      final startDate = DateTime(start.year, start.month, start.day);
      final nowDate = DateTime(now.year, now.month, now.day);
      final dayDiff = startDate.difference(nowDate).inDays;

      if (hasSpecificTime &&
          !now.isBefore(start) &&
          now.isBefore(effectiveEnd)) {
        countdownLabel = '正在进行';
        badgeColor = colors.examOngoingBg;
        badgeTextColor = colors.onExamAccentBadge;
      } else if (dayDiff == 0) {
        countdownLabel = '今天考试';
        badgeColor = colors.examUrgentBg;
        badgeTextColor = colors.onExamAccentBadge;
      } else if (dayDiff == 1) {
        countdownLabel = '明天考试';
        badgeColor = colors.examTomorrowBg;
        badgeTextColor = colors.onExamAccentBadge;
      } else if (dayDiff > 1) {
        countdownLabel = '离下一场还剩 $dayDiff 天';
      } else {
        countdownLabel = '考试预告';
      }
    } else {
      countdownLabel = '考试预告';
    }

    return Card(
      elevation: 0,
      color: scheme.primaryContainer.withValues(alpha: 0.4),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(
          color: scheme.primary.withValues(alpha: 0.3),
          width: 1.5,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: badgeColor,
                    borderRadius: BorderRadius.circular(AppRadius.micro),
                  ),
                  child: Text(
                    countdownLabel,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: badgeTextColor,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                const Spacer(),
                if (exam.seatNumber.isNotEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: scheme.surface,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: scheme.outlineVariant.withValues(alpha: 0.6),
                      ),
                    ),
                    child: Text(
                      '座位号：${exam.seatNumber}',
                      style: theme.textTheme.labelSmall?.copyWith(
                        fontWeight: FontWeight.bold,
                        color: scheme.primary,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              exam.courseName,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: <Widget>[
                Icon(
                  Icons.access_time_rounded,
                  size: 16,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    formatExamTimeLabel(
                      exam,
                      currentTermStart: currentTermStart,
                    ),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Row(
              children: <Widget>[
                Icon(
                  Icons.location_on_outlined,
                  size: 16,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    [
                      if (exam.campus.isNotEmpty) exam.campus,
                      if (exam.classroom.isNotEmpty) exam.classroom,
                    ].join(' '),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
                if (exam.examForm.isNotEmpty)
                  Text(
                    exam.examForm,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.outline,
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ExamListTile extends StatelessWidget {
  const _ExamListTile({
    required this.exam,
    required this.isPast,
    this.currentTermStart,
  });

  final ExamItem exam;
  final bool isPast;
  final DateTime? currentTermStart;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    final primaryText = theme.textTheme.bodyMedium?.copyWith(
      fontWeight: FontWeight.w600,
      color: isPast ? scheme.outline : scheme.onSurface,
    );

    final secondaryText = theme.textTheme.bodySmall?.copyWith(
      color: isPast ? scheme.outline.withValues(alpha: 0.7) : scheme.outline,
    );

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Container(
            margin: const EdgeInsets.only(top: 2),
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: isPast
                  ? scheme.outlineVariant
                  : scheme.outline.withValues(alpha: 0.5),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Expanded(child: Text(exam.courseName, style: primaryText)),
                    if (isPast)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerHighest.withValues(
                            alpha: 0.5,
                          ),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text('已结束', style: secondaryText),
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  formatExamTimeLabel(exam, currentTermStart: currentTermStart),
                  style: secondaryText,
                ),
                const SizedBox(height: 2),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        [
                          if (exam.campus.isNotEmpty) exam.campus,
                          if (exam.classroom.isNotEmpty) exam.classroom,
                          if (exam.seatNumber.isNotEmpty)
                            '座位: ${exam.seatNumber}',
                        ].join(' · '),
                        style: secondaryText,
                      ),
                    ),
                    if (exam.examForm.isNotEmpty)
                      Text(exam.examForm, style: secondaryText),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

List<Widget> _buildGradeSectionSlivers(
  BuildContext context, {
  required List<GradeItem> grades,
  required GradeStats stats,
  required bool isNotEvaluated,
  required bool loading,
  required Set<String> expandedKeys,
  required bool Function(GradeItem grade) isDetailLoading,
  required String? Function(GradeItem grade) detailErrorOf,
  required ValueChanged<GradeItem> onToggleGrade,
  required ValueChanged<GradeItem> onRetryGrade,
  required VoidCallback? onRefreshTerm,
}) {
  final theme = Theme.of(context);
  final scheme = theme.colorScheme;

  if (loading) {
    return <Widget>[
      SliverToBoxAdapter(
        child: Card(
          elevation: 0,
          color: scheme.surfaceContainerHighest.withValues(alpha: 0.4),
          child: const Padding(
            padding: EdgeInsets.all(28.0),
            child: Center(
              child: SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          ),
        ),
      ),
    ];
  }

  if (grades.isEmpty) {
    if (isNotEvaluated) return const <Widget>[];
    return <Widget>[
      SliverToBoxAdapter(
        child: Card(
          elevation: 0,
          color: scheme.surfaceContainerHighest.withValues(alpha: 0.3),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 32, horizontal: 16),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Icon(Icons.school_outlined, size: 40, color: scheme.outline),
                  const SizedBox(height: 8),
                  Text(
                    '暂无成绩数据',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.outline,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ];
  }

  final cardColor =
      CardTheme.of(context).color ??
      (theme.useMaterial3 ? scheme.surfaceContainerLow : theme.cardColor);
  final borderSide = BorderSide(
    color: scheme.outlineVariant.withValues(alpha: 0.5),
  );

  return <Widget>[
    SliverToBoxAdapter(child: _GpaStatsCard(stats: stats)),
    const SliverToBoxAdapter(child: SizedBox(height: 12)),
    SliverList.builder(
      itemCount: grades.length,
      itemBuilder: (context, i) {
        final grade = grades[i];
        final isFirst = i == 0;
        final isLast = i == grades.length - 1;
        final expanded = expandedKeys.contains(gradeDetailKey(grade));
        return _LazyCardSegment(
          isFirst: isFirst,
          isLast: isLast,
          color: cardColor,
          side: borderSide,
          showTopDivider: i > 0,
          child: _GradeListTile(
            grade: grade,
            isFirst: isFirst,
            isLast: isLast,
            expanded: expanded,
            detailLoading: isDetailLoading(grade),
            detailError: detailErrorOf(grade),
            onToggle: () => onToggleGrade(grade),
            onRetry: () => onRetryGrade(grade),
            onRefreshTerm: onRefreshTerm,
          ),
        );
      },
    ),
  ];
}

/// 懒加载分组卡片中的单条分段容器：在 [SliverList] 内复用整卡的圆角描边与内部分割线外观。
class _LazyCardSegment extends StatelessWidget {
  const _LazyCardSegment({
    required this.isFirst,
    required this.isLast,
    required this.color,
    required this.side,
    required this.showTopDivider,
    required this.child,
  });

  final bool isFirst;
  final bool isLast;
  final Color color;
  final BorderSide side;
  final bool showTopDivider;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: color,
        shape: _CardSegmentShape(
          isFirst: isFirst,
          isLast: isLast,
          radius: 20,
          side: side,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (showTopDivider) const Divider(height: 0, indent: 16),
          child,
        ],
      ),
    );
  }
}

class _CardSegmentShape extends OutlinedBorder {
  const _CardSegmentShape({
    required this.isFirst,
    required this.isLast,
    required this.radius,
    super.side,
  });

  final bool isFirst;
  final bool isLast;
  final double radius;

  @override
  OutlinedBorder copyWith({BorderSide? side}) => _CardSegmentShape(
    isFirst: isFirst,
    isLast: isLast,
    radius: radius,
    side: side ?? this.side,
  );

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) {
    final r = Radius.circular(radius);
    if (isFirst && isLast) {
      return Path()..addRRect(RRect.fromRectAndRadius(rect, r));
    }
    if (isFirst) {
      return Path()
        ..addRRect(RRect.fromRectAndCorners(rect, topLeft: r, topRight: r));
    }
    if (isLast) {
      return Path()..addRRect(
        RRect.fromRectAndCorners(rect, bottomLeft: r, bottomRight: r),
      );
    }
    return Path()..addRect(rect);
  }

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) {
    final w = side.style == BorderStyle.none ? 0.0 : side.width;
    final innerRect = Rect.fromLTRB(
      rect.left + w,
      rect.top + (isFirst ? w : 0),
      rect.right - w,
      rect.bottom - (isLast ? w : 0),
    );
    final innerR = (radius - w) > 0 ? radius - w : 0.0;
    final r = Radius.circular(innerR);
    if (isFirst && isLast) {
      return Path()..addRRect(RRect.fromRectAndRadius(innerRect, r));
    }
    if (isFirst) {
      return Path()..addRRect(
        RRect.fromRectAndCorners(innerRect, topLeft: r, topRight: r),
      );
    }
    if (isLast) {
      return Path()..addRRect(
        RRect.fromRectAndCorners(innerRect, bottomLeft: r, bottomRight: r),
      );
    }
    return Path()..addRect(innerRect);
  }

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {
    if (side.style == BorderStyle.none || side.width <= 0) return;
    final paint = side.toPaint();
    final half = side.width / 2;
    final left = rect.left + half;
    final top = rect.top + half;
    final right = rect.right - half;
    final bottom = rect.bottom - half;
    final rVal = (radius - half) > 0 ? radius - half : 0.0;
    final r = Radius.circular(rVal);

    if (isFirst && isLast) {
      canvas.drawRRect(
        RRect.fromLTRBAndCorners(
          left,
          top,
          right,
          bottom,
          topLeft: r,
          topRight: r,
          bottomLeft: r,
          bottomRight: r,
        ),
        paint,
      );
      return;
    }

    if (isFirst) {
      final path = Path()
        ..moveTo(left, rect.bottom)
        ..lineTo(left, top + rVal)
        ..arcToPoint(Offset(left + rVal, top), radius: r, clockwise: true)
        ..lineTo(right - rVal, top)
        ..arcToPoint(Offset(right, top + rVal), radius: r, clockwise: true)
        ..lineTo(right, rect.bottom);
      canvas.drawPath(path, paint);
      return;
    }

    if (isLast) {
      final path = Path()
        ..moveTo(left, rect.top)
        ..lineTo(left, bottom - rVal)
        ..arcToPoint(Offset(left + rVal, bottom), radius: r, clockwise: false)
        ..lineTo(right - rVal, bottom)
        ..arcToPoint(Offset(right, bottom - rVal), radius: r, clockwise: false)
        ..lineTo(right, rect.top);
      canvas.drawPath(path, paint);
      return;
    }

    canvas.drawLine(Offset(left, rect.top), Offset(left, rect.bottom), paint);
    canvas.drawLine(Offset(right, rect.top), Offset(right, rect.bottom), paint);
  }

  @override
  ShapeBorder scale(double t) => _CardSegmentShape(
    isFirst: isFirst,
    isLast: isLast,
    radius: radius * t,
    side: side.scale(t),
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _CardSegmentShape &&
          other.isFirst == isFirst &&
          other.isLast == isLast &&
          other.radius == radius &&
          other.side == side;

  @override
  int get hashCode => Object.hash(isFirst, isLast, radius, side);
}

class _GpaStatsCard extends StatelessWidget {
  const _GpaStatsCard({required this.stats});

  final GradeStats stats;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Card(
      elevation: 0,
      color: scheme.secondaryContainer.withValues(alpha: 0.35),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: scheme.secondary.withValues(alpha: 0.25)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: <Widget>[
            Expanded(
              flex: 3,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    '学期平均学分绩点 (GPA)',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSecondaryContainer,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    stats.averageGpa.toStringAsFixed(2),
                    style: theme.textTheme.headlineMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                      color: scheme.primary,
                    ),
                  ),
                ],
              ),
            ),
            Container(
              height: 40,
              width: 1,
              color: scheme.outlineVariant.withValues(alpha: 0.5),
            ),
            Expanded(
              flex: 2,
              child: Padding(
                padding: const EdgeInsets.only(left: 14.0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '已获 / 总学分',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSecondaryContainer,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${stats.passedCredits.toStringAsFixed(1)} / ${stats.totalCredits.toStringAsFixed(1)}',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Expanded(
              flex: 2,
              child: Padding(
                padding: const EdgeInsets.only(left: 8.0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '成绩门数',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSecondaryContainer,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${stats.totalCourses} 门',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _GradeListTile extends StatelessWidget {
  const _GradeListTile({
    required this.grade,
    required this.isFirst,
    required this.isLast,
    required this.expanded,
    required this.detailLoading,
    required this.detailError,
    required this.onToggle,
    required this.onRetry,
    required this.onRefreshTerm,
  });

  final GradeItem grade;
  final bool isFirst;
  final bool isLast;
  final bool expanded;
  final bool detailLoading;
  final String? detailError;
  final VoidCallback onToggle;
  final VoidCallback onRetry;
  final VoidCallback? onRefreshTerm;

  BorderRadius _segmentBorderRadius() {
    const r = Radius.circular(AppRadius.card);
    return BorderRadius.vertical(
      top: isFirst ? r : Radius.zero,
      bottom: isLast ? r : Radius.zero,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final colors = AppColors.of(context);
    final scoreColor = _gradeScoreColor(grade.rawScore, scheme, colors);
    final borderRadius = _segmentBorderRadius();

    return Material(
      type: MaterialType.transparency,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          InkWell(
            onTap: onToggle,
            borderRadius: expanded
                ? BorderRadius.vertical(
                    top: isFirst
                        ? const Radius.circular(AppRadius.card)
                        : Radius.zero,
                  )
                : borderRadius,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          grade.courseName,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          [
                            if (grade.courseNature.isNotEmpty)
                              grade.courseNature,
                            '${grade.credit} 学分',
                            if (grade.gradePoint != null)
                              '绩点 ${grade.gradePoint}',
                            if (grade.examNature.isNotEmpty &&
                                grade.examNature != '正常考试')
                              grade.examNature,
                          ].join(' · '),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.outline,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: scoreColor.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(AppRadius.small),
                    ),
                    child: Text(
                      grade.rawScore,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.bold,
                        color: scoreColor,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          ClipRect(
            child: AnimatedSize(
              duration: const Duration(milliseconds: 220),
              reverseDuration: const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
              alignment: Alignment.topCenter,
              child: expanded
                  ? TweenAnimationBuilder<double>(
                      tween: Tween<double>(begin: 0.0, end: 1.0),
                      duration: const Duration(milliseconds: 180),
                      curve: Curves.easeOut,
                      builder: (context, opacity, child) =>
                          Opacity(opacity: opacity, child: child),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                        child: _GradeComponentsPanel(
                          grade: grade,
                          loading: detailLoading,
                          error: detailError,
                          onRetry: onRetry,
                          onRefreshTerm: onRefreshTerm,
                        ),
                      ),
                    )
                  : const SizedBox(width: double.infinity, height: 0),
            ),
          ),
        ],
      ),
    );
  }
}

Color _gradeScoreColor(String score, ColorScheme scheme, AppColors colors) {
  final num = double.tryParse(score);
  if (num != null) {
    if (num >= 90) return colors.scoreExcellent;
    if (num >= 60) return scheme.primary;
    return scheme.error;
  }
  final trimmed = score.trim();
  if (trimmed == '优秀') return colors.scoreExcellent;
  if (GradeStats.passingScoreLabels.contains(trimmed)) {
    return scheme.primary;
  }
  if (const ['不及格', '不合格', '不通过', 'F', 'f'].contains(trimmed)) {
    return scheme.error;
  }
  return scheme.onSurface;
}

double? _parseComponentWeightPercent(String weight) {
  final trimmed = weight.trim();
  if (!trimmed.endsWith('%')) return null;
  final value = double.tryParse(trimmed.substring(0, trimmed.length - 1));
  return (value != null && value > 0) ? value : null;
}

/// 过滤掉与头部总分完全重复的「总评」行（仅在存在其他分项时去重，保留补考/差异对照）。
List<GradeComponent> _visibleGradeComponents(GradeItem grade) {
  final raw = grade.components;
  if (raw == null || raw.isEmpty) return const <GradeComponent>[];
  final hasNonTotal = raw.any((c) => c.name != '总评');
  if (!hasNonTotal) return raw;
  final headerScore = grade.rawScore.trim();
  return <GradeComponent>[
    for (final c in raw)
      if (!(c.name == '总评' &&
          (c.score.isEmpty || c.score.trim() == headerScore)))
        c,
  ];
}

class _GradeComponentsPanel extends StatelessWidget {
  const _GradeComponentsPanel({
    required this.grade,
    required this.loading,
    required this.error,
    required this.onRetry,
    required this.onRefreshTerm,
  });

  final GradeItem grade;
  final bool loading;
  final String? error;
  final VoidCallback onRetry;
  final VoidCallback? onRefreshTerm;

  static List<Color> _segmentPalette(ColorScheme scheme, AppColors colors) =>
      <Color>[
        scheme.primary,
        colors.scoreExcellent,
        const Color(0xFFE09F3E),
        const Color(0xFF7C6AE6),
        const Color(0xFFE06D53),
      ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final colors = AppColors.of(context);
    final tileBg = theme.scaffoldBackgroundColor;
    final tileBorder = scheme.outlineVariant.withValues(alpha: 0.35);

    Widget body;
    if (error != null) {
      body = _buildNoticeBar(
        context,
        tileBg: tileBg,
        tileBorder: tileBorder,
        needsTermRefresh: grade.classSectionId.isEmpty,
      );
    } else if (loading || grade.components == null) {
      body = _buildLoadingSkeleton(tileBg, tileBorder);
    } else {
      final items = _visibleGradeComponents(grade);
      if (items.isEmpty) {
        body = Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: tileBg,
            borderRadius: BorderRadius.circular(AppRadius.medium),
            border: Border.all(color: tileBorder),
          ),
          child: Text(
            '教务系统暂未公布该课程分项成绩',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.outline),
          ),
        );
      } else {
        body = _buildBreakdownContent(
          context,
          items: items,
          palette: _segmentPalette(scheme, colors),
          tileBg: tileBg,
          tileBorder: tileBorder,
        );
      }
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Divider(height: 1, color: scheme.outlineVariant.withValues(alpha: 0.3)),
        const SizedBox(height: 12),
        body,
      ],
    );
  }

  Widget _buildLoadingSkeleton(Color tileBg, Color tileBorder) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Container(
          height: 5,
          decoration: BoxDecoration(
            color: tileBg,
            borderRadius: BorderRadius.circular(AppRadius.pill),
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: <Widget>[
            Expanded(child: _skeletonChip(tileBg, tileBorder)),
            const SizedBox(width: 8),
            Expanded(child: _skeletonChip(tileBg, tileBorder)),
          ],
        ),
      ],
    );
  }

  Widget _skeletonChip(Color tileBg, Color tileBorder) {
    return Container(
      height: 58,
      decoration: BoxDecoration(
        color: tileBg,
        borderRadius: BorderRadius.circular(AppRadius.medium),
        border: Border.all(color: tileBorder),
      ),
    );
  }

  Widget _buildNoticeBar(
    BuildContext context, {
    required Color tileBg,
    required Color tileBorder,
    required bool needsTermRefresh,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: tileBg,
        borderRadius: BorderRadius.circular(AppRadius.medium),
        border: Border.all(color: tileBorder),
      ),
      child: Row(
        children: <Widget>[
          Icon(
            needsTermRefresh
                ? Icons.info_outline_rounded
                : Icons.error_outline_rounded,
            size: 16,
            color: needsTermRefresh ? scheme.outline : scheme.error,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              error!,
              style: theme.textTheme.bodySmall?.copyWith(
                color: needsTermRefresh
                    ? scheme.onSurfaceVariant
                    : scheme.error,
              ),
            ),
          ),
          const SizedBox(width: 8),
          TextButton(
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: needsTermRefresh ? onRefreshTerm : onRetry,
            child: Text(needsTermRefresh ? '刷新成绩' : '重试'),
          ),
        ],
      ),
    );
  }

  Widget _buildBreakdownContent(
    BuildContext context, {
    required List<GradeComponent> items,
    required List<Color> palette,
    required Color tileBg,
    required Color tileBorder,
  }) {
    final weights = <double?>[
      for (final c in items) _parseComponentWeightPercent(c.weight),
    ];
    final hasDistributionBar = weights.whereType<double>().isNotEmpty;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (hasDistributionBar) ...<Widget>[
          _WeightDistributionBar(weights: weights, palette: palette),
          const SizedBox(height: 10),
        ],
        LayoutBuilder(
          builder: (context, constraints) {
            const spacing = 8.0;
            final maxWidth = constraints.maxWidth;
            final int columns;
            if (items.length == 1) {
              columns = 1;
            } else if (maxWidth >= 560) {
              columns = items.length.clamp(2, 4);
            } else if (items.length == 3 && maxWidth >= 340) {
              columns = 3;
            } else {
              columns = 2;
            }
            final rowCount = (items.length + columns - 1) ~/ columns;

            return Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                for (var r = 0; r < rowCount; r++) ...<Widget>[
                  if (r > 0) const SizedBox(height: spacing),
                  Row(
                    children: <Widget>[
                      for (var c = 0; c < columns; c++) ...<Widget>[
                        if (c > 0) const SizedBox(width: spacing),
                        if (r * columns + c < items.length)
                          Expanded(
                            child: _GradeComponentChip(
                              component: items[r * columns + c],
                              dotColor: hasDistributionBar
                                  ? palette[(r * columns + c) % palette.length]
                                  : null,
                              backgroundColor: tileBg,
                              borderColor: tileBorder,
                            ),
                          )
                        else
                          const Spacer(),
                      ],
                    ],
                  ),
                ],
              ],
            );
          },
        ),
      ],
    );
  }
}

class _WeightDistributionBar extends StatelessWidget {
  const _WeightDistributionBar({required this.weights, required this.palette});

  final List<double?> weights;
  final List<Color> palette;

  @override
  Widget build(BuildContext context) {
    final segments = <({int index, double weight})>[
      for (var i = 0; i < weights.length; i++)
        if (weights[i] != null) (index: i, weight: weights[i]!),
    ];
    if (segments.isEmpty) return const SizedBox.shrink();

    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.pill),
      child: SizedBox(
        height: 5,
        child: Row(
          children: <Widget>[
            for (var i = 0; i < segments.length; i++) ...<Widget>[
              if (i > 0) const SizedBox(width: 2),
              Expanded(
                flex: (segments[i].weight * 10).round().clamp(1, 1000),
                child: ColoredBox(
                  color: palette[segments[i].index % palette.length].withValues(
                    alpha: 0.78,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _GradeComponentChip extends StatelessWidget {
  const _GradeComponentChip({
    required this.component,
    required this.dotColor,
    required this.backgroundColor,
    required this.borderColor,
  });

  final GradeComponent component;
  final Color? dotColor;
  final Color backgroundColor;
  final Color borderColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final colors = AppColors.of(context);
    final hasScore = component.score.isNotEmpty;
    final displayScore = hasScore ? component.score : '—';
    final scoreColor = !hasScore
        ? scheme.outline
        : _componentValueColor(component.score, scheme, colors);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(AppRadius.medium),
        border: Border.all(color: borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              if (dotColor != null) ...<Widget>[
                Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: dotColor!.withValues(alpha: 0.85),
                  ),
                ),
                const SizedBox(width: 6),
              ],
              Expanded(
                child: Text(
                  component.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    fontSize: 12,
                  ),
                ),
              ),
              if (component.weight.isNotEmpty) ...<Widget>[
                const SizedBox(width: 6),
                Text(
                  component.weight,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.outline,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 5),
          Text(
            displayScore,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
              color: scoreColor,
              fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }

  Color _componentValueColor(
    String score,
    ColorScheme scheme,
    AppColors colors,
  ) {
    final num = double.tryParse(score);
    if (num != null) {
      if (num >= 90) return colors.scoreExcellent;
      if (num >= 60) return scheme.onSurface;
      return scheme.error;
    }
    return _gradeScoreColor(score, scheme, colors);
  }
}

class _EvaluationWarningBanner extends StatelessWidget {
  const _EvaluationWarningBanner();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = AppColors.of(context);

    return Card(
      elevation: 0,
      color: colors.warningBannerBg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: colors.warningBannerBorder),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14.0),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Icon(
              Icons.warning_amber_rounded,
              color: colors.onWarningBanner,
              size: 22,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    '评教尚未完成',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.bold,
                      color: colors.onWarningBanner,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '教务系统提示：本学期教学质量评价未完成，请前往青科教务系统网页端完成学生评教后再查询。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onWarningBanner,
                      height: 1.35,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

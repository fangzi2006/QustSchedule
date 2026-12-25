/// 课表状态、周次翻页、学期校历校准与课表离线缓存控制器。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:zf_academic/zf_academic.dart';

import '../schedule_cache.dart';
import '../schedule_engine/dirty_sync_guard.dart';
import '../schedule_engine/projection_engine.dart';
import '../term_calendar.dart';
import '../timetable.dart';
import 'preferences_controller.dart';
import 'schedule_overlay_controller.dart';

/// 周次通知源：在 [ValueNotifier] 基础上支持同值强制重发。
///
/// 手势翻页途中只改顶栏 `shownWeek`，停稳才回写 `model.scheduleState.week`。
/// 若动画还没停稳（`model.scheduleState.week` 仍等于原周）用户就点「今」或选周切回原周，
/// 目标值与 `_week` 相同；普通 [ValueNotifier] 会忽略同值赋值，这里显式广播。
class WeekNotifier extends ValueNotifier<int> {
  WeekNotifier(super._value);

  /// 强制广播当前周次。
  void notify() => notifyListeners();
}

/// 课表数据与周历状态控制器，继承 [ChangeNotifier] 以便课表顶栏/网格按需监听，
/// 并把高频变更的周次与刷新转圈隔离到独立轻量 [ValueNotifier] 上。
class ScheduleController extends ChangeNotifier {
  ScheduleController({
    required ScheduleCache? scheduleCache,
    required this._prefs,
    ScheduleOverlayController? overlayController,
  }) : _scheduleCache = scheduleCache ?? LateScheduleCache(),
       _overlay = overlayController ?? ScheduleOverlayController(),
       _cachedShowExams = _prefs.showExamsInSchedule {
    _overlay.addListener(_onOverlayChanged);
  }

  ScheduleCache _scheduleCache;
  ScheduleCache get scheduleCache => _scheduleCache;

  final PreferencesController _prefs;
  final ScheduleOverlayController _overlay;
  ScheduleOverlayController get overlayController => _overlay;

  String _currentTermExamsTermId = '';
  List<ExamItem> _currentTermExams = const <ExamItem>[];

  List<ExamItem> get _activeTermExams =>
      (_prefs.showExamsInSchedule &&
          _termId.isNotEmpty &&
          _currentTermExamsTermId == _termId)
      ? _currentTermExams
      : const <ExamItem>[];

  /// 由协调器单向推送当前学期的考试列表（零反向闭包依赖）。
  void setCurrentTermExams(String termId, List<ExamItem> exams) {
    if (_disposed) return;
    final immutable = List<ExamItem>.unmodifiable(exams);
    final unchanged =
        _currentTermExamsTermId == termId &&
        listEquals(_currentTermExams, immutable);
    _currentTermExamsTermId = termId;
    _currentTermExams = immutable;
    if (!unchanged) {
      syncExamWeekBound();
    }
  }

  /// 当前学期考试或「显示考试」开关变动时，同步调整最大周次边界并推进投影缓存版本。
  void syncExamWeekBound() {
    if (_disposed || _schedule == null) return;
    final showExams = _prefs.showExamsInSchedule;
    final exams = _activeTermExams;
    final examInputChanged =
        _cachedShowExams != showExams || !identical(_cachedViewExams, exams);
    final nextMax = _computeEffectiveMaxWeek(_schedule);
    final maxChanged = nextMax != _maxWeek;
    if (!maxChanged && !examInputChanged) return;
    if (maxChanged) {
      _maxWeek = nextMax;
      if (_week > _maxWeek) _setWeek(_maxWeek);
    }
    _cachedShowExams = showExams;
    _cachedViewExams = exams;
    _invalidateWeekCaches();
    if (maxChanged && !_suppressOverlayNotifications) {
      notifyListeners();
    } else if (maxChanged) {
      _pendingBatchNotify = true;
    }
  }

  DirtySyncDecision? _blockedSyncDecision;
  Schedule? _blockedSyncSchedule;
  DirtySyncDecision? get blockedSyncDecision => _blockedSyncDecision;
  Schedule? get blockedSyncSchedule => _blockedSyncSchedule;

  /// 课表后台拉取状态独立监听源（仅驱动刷新按钮与课表气泡转圈，不重建课表网格）。
  final ValueNotifier<bool> refreshingNotifier = ValueNotifier<bool>(false);
  bool get refreshing => refreshingNotifier.value;

  /// 正在查看第几周（1-based）。
  int _week = 1;
  int get week => _week;

  /// 周次单独的通知源：翻页与点「今」不重绘课表网格。
  final WeekNotifier weekNotifier = WeekNotifier(1);

  int _maxWeek = 1;
  int get maxWeek => _maxWeek;

  DateTime? _termStart;
  DateTime? get termStart => _termStart;

  DateTime _lastSeenDay = dayOnly(DateTime.now());
  DateTime? _lastFetchedAt;
  DateTime? get lastFetchedAt => _lastFetchedAt;

  Schedule? _schedule;
  Schedule? get schedule => _schedule;

  Terms? _terms;
  Terms? get terms => _terms;

  String _termId = '';
  String get termId => _termId;

  Future<Schedule>? scheduleLoad;
  bool _disposed = false;
  int _overlayBatchDepth = 0;
  bool get _suppressOverlayNotifications => _overlayBatchDepth > 0;
  bool _pendingBatchNotify = false;

  int _dataRevision = 0;

  /// 当前课表与调课视图缓存版本号（内容或调课规则变动时递增，供空闲预热判定失效）。
  int get dataRevision => _dataRevision;

  Schedule? _cachedViewSchedule;
  DateTime? _cachedViewTermStart;
  int _cachedViewMaxWeek = -1;
  int _cachedOverlayRevision = -1;
  bool _cachedShowExams;
  List<ExamItem> _cachedViewExams = const <ExamItem>[];
  List<SectionTime> _cachedExamSections = const <SectionTime>[];
  int _cachedGridSectionCount = -1;
  int _cachedTimetableVersion = -1;
  final Map<int, ResolvedWeekView> _resolvedWeekCache =
      <int, ResolvedWeekView>{};

  Schedule? _cachedMaxPeriodSchedule;
  int _cachedMaxPeriodOverlayRevision = -1;
  int _cachedDataMaxPeriod = 0;

  @visibleForTesting
  int debugResolvedWeekComputes = 0;

  void _onOverlayChanged() {
    if (_disposed) return;
    if (_overlayBatchDepth > 0) {
      _pendingBatchNotify = true;
      return;
    }
    _maxWeek = _computeEffectiveMaxWeek(_schedule);
    if (_week > _maxWeek) _setWeek(_maxWeek);
    _invalidateWeekCaches();
    notifyListeners();
  }

  /// 批量合并「课表写入 + overlay 分桶激活 + 三方合并」的多次变更，
  /// 待全部依赖状态就绪后仅发送一次 [notifyListeners]，杜绝半成品中间帧与连环重建。
  ///
  /// [resetToTodayOnCommit] 为 true 时，若批内合入 overlay/考试使最大周次增长，
  /// 会重新按今天对齐周次（避免冷启动/首登在考试周被过早钳制在基础周次）。
  Future<T> runOverlayBatch<T>(
    Future<T> Function() action, {
    bool Function()? shouldCommit,
    bool resetToTodayOnCommit = false,
  }) async {
    _overlayBatchDepth++;
    try {
      return await action();
    } finally {
      _overlayBatchDepth--;
      if (_overlayBatchDepth == 0) {
        final shouldNotify =
            _pendingBatchNotify && !_disposed && (shouldCommit?.call() ?? true);
        _pendingBatchNotify = false;
        if (shouldNotify) {
          final prevMaxWeek = _maxWeek;
          _maxWeek = _computeEffectiveMaxWeek(_schedule);
          if (resetToTodayOnCommit &&
              _termStart != null &&
              _maxWeek > prevMaxWeek) {
            _setWeek(weekOf(_termStart!, DateTime.now()).clamp(1, _maxWeek));
          } else if (_week > _maxWeek) {
            _setWeek(_maxWeek);
          }
          _invalidateWeekCaches();
          notifyListeners();
        }
      }
    }
  }

  int _computeEffectiveMaxWeek(Schedule? schedule) {
    var maxW = schedule == null ? 1 : maxWeeksOf(schedule.entries);
    for (final c in _overlay.overlay.customCourses) {
      for (final w in c.weeks) {
        final clamped = w > maxExtendedWeekCap ? maxExtendedWeekCap : w;
        if (clamped > maxW) maxW = clamped;
      }
    }
    for (final lp in _overlay.overlay.lessonPatches) {
      if (lp.hidden) continue;
      final tw = lp.targetWeek;
      if (tw != null) {
        final clamped = tw > maxExtendedWeekCap ? maxExtendedWeekCap : tw;
        if (clamped > maxW) maxW = clamped;
      }
    }
    final termStart = _termStart;
    if (termStart != null) {
      final dayOverrideMax = maxDayOverrideWeekOf(
        _overlay.overlay.dayOverrides,
        termStart,
      );
      if (dayOverrideMax > maxW) maxW = dayOverrideMax;
      final exams = _activeTermExams;
      if (exams.isNotEmpty) {
        final examMax = maxExamWeekOf(exams, termStart);
        if (examMax > maxW) maxW = examMax;
      }
    }
    return maxW;
  }

  void setBlockedSync(DirtySyncDecision decision, Schedule fetched) {
    _blockedSyncDecision = decision;
    _blockedSyncSchedule = fetched;
    notifyListeners();
  }

  void clearBlockedSync({bool notify = true}) {
    if (_blockedSyncDecision == null && _blockedSyncSchedule == null) return;
    _blockedSyncDecision = null;
    _blockedSyncSchedule = null;
    if (notify && !_suppressOverlayNotifications) {
      notifyListeners();
    } else if (_suppressOverlayNotifications) {
      _pendingBatchNotify = true;
    }
  }

  void _invalidateWeekCaches() {
    _resolvedWeekCache.clear();
    _cachedViewSchedule = null;
    _dataRevision++;
  }

  void _ensureWeekViewCacheValid() {
    final schedule = _schedule;
    final termStart = _termStart;
    final overlayRev = _overlay.revision;
    final showExams = _prefs.showExamsInSchedule;
    final exams = _activeTermExams;
    final examSections = exams.isEmpty
        ? const <SectionTime>[]
        : _prefs.activeSections;
    final gridSections = gridSectionCount;
    final timetableVer = _prefs.timetableVersion;
    if (identical(_cachedViewSchedule, schedule) &&
        _cachedViewTermStart == termStart &&
        _cachedViewMaxWeek == _maxWeek &&
        _cachedOverlayRevision == overlayRev &&
        _cachedShowExams == showExams &&
        identical(_cachedViewExams, exams) &&
        identical(_cachedExamSections, examSections) &&
        _cachedGridSectionCount == gridSections &&
        _cachedTimetableVersion == timetableVer) {
      return;
    }
    _resolvedWeekCache.clear();
    _cachedViewSchedule = schedule;
    _cachedViewTermStart = termStart;
    _cachedViewMaxWeek = _maxWeek;
    _cachedOverlayRevision = overlayRev;
    _cachedShowExams = showExams;
    _cachedViewExams = exams;
    _cachedExamSections = examSections;
    _cachedGridSectionCount = gridSections;
    _cachedTimetableVersion = timetableVer;
    _dataRevision++;
  }

  @visibleForTesting
  int get resolvedWeekCacheCountForTest => _resolvedWeekCache.length;

  void rebindCache(ScheduleCache cache) {
    _scheduleCache = cache;
  }

  void markLastSeenToday() {
    _lastSeenDay = dayOnly(DateTime.now());
  }

  void setRefreshing(bool value) {
    if (_disposed) return;
    refreshingNotifier.value = value;
  }

  void setTerms(Terms terms, {bool notify = true}) {
    if (_disposed) return;
    _terms = terms;
    if (notify) notifyListeners();
  }

  void applyFetchedSchedule(
    Schedule schedule, {
    required String baseUrl,
    bool resetToTodayIfNeeded = true,
    bool notify = true,
  }) {
    final previousTermId = _termId;
    _schedule = schedule;
    _termId = schedule.termId;
    if (resetToTodayIfNeeded) {
      applyCalendar(
        schedule,
        resetToToday:
            previousTermId.isEmpty || previousTermId != schedule.termId,
      );
    } else {
      applyCalendar(schedule, resetToToday: false);
    }
    unawaited(saveScheduleCache(schedule, baseUrl: baseUrl));
    _lastFetchedAt = DateTime.now();
    _invalidateWeekCaches();
    if (notify && !_suppressOverlayNotifications) {
      notifyListeners();
    } else {
      _pendingBatchNotify = true;
    }
  }

  void applyCachedSchedule(CachedSchedule cached, {bool notify = true}) {
    _schedule = cached.schedule;
    _termId = cached.schedule.termId;
    _lastFetchedAt = cached.fetchedAt;
    applyCalendar(cached.schedule);
    _invalidateWeekCaches();
    if (notify && !_suppressOverlayNotifications) {
      notifyListeners();
    } else {
      _pendingBatchNotify = true;
    }
  }

  void _resetScheduleState() {
    scheduleLoad = null;
    refreshingNotifier.value = false;
    _blockedSyncDecision = null;
    _blockedSyncSchedule = null;
    _schedule = null;
    _terms = null;
    _termId = '';
    _maxWeek = 1;
    _setWeek(1);
    _invalidateWeekCaches();
    unawaited(_scheduleCache.clear());
    notifyListeners();
  }

  void clearForSchoolReset() => _resetScheduleState();

  void resetOnSignOut() => _resetScheduleState();

  void hydrateForTest({
    required Schedule schedule,
    Terms? terms,
    int? week,
    DateTime? termStart,
  }) {
    _schedule = schedule;
    _terms = terms;
    _termId = schedule.termId;
    applyCalendar(schedule);
    if (termStart != null) {
      _termStart = termStart;
      _maxWeek = _computeEffectiveMaxWeek(schedule);
    }
    if (week != null) _setWeek(week);
    _invalidateWeekCaches();
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // 周次与课表网格计算
  // ---------------------------------------------------------------------------

  String get weekRange =>
      _termStart == null ? '' : weekRangeLabel(_termStart!, _week);

  int get weekEntryCount => resolvedWeekFor(_week).items.length;

  List<ScheduleRemark> get scheduleRemarks =>
      _schedule?.remarks ?? const <ScheduleRemark>[];

  /// 获取某周的统一投影视图（含放假/整天调课/单课与整课补丁/自建课/本学期考试/统一叠卡聚类）。
  ResolvedWeekView resolvedWeekFor(int week) {
    final schedule = _schedule;
    final termStart = _termStart;
    if (schedule == null || termStart == null) {
      return ResolvedWeekView(week: week);
    }
    _ensureWeekViewCacheValid();
    return _resolvedWeekCache.putIfAbsent(week, () {
      debugResolvedWeekComputes++;
      return projectScheduleWeek(
        schedule: schedule,
        overlay: _overlay.overlay,
        termStart: termStart,
        week: week,
        maxWeek: _maxWeek,
        exams: _cachedViewExams,
        examSections: _cachedExamSections,
        examMaxGridSection: _cachedGridSectionCount,
      );
    });
  }

  /// 预览任意日期的课程摘要（复用 [_resolvedWeekCache]，供放假/调课抽屉与日历实时展示）。
  DayPreviewSummary previewDay(DateTime date) {
    final schedule = _schedule;
    final termStart = _termStart;
    final dateUtc = DateTime.utc(date.year, date.month, date.day);
    if (schedule == null || termStart == null) {
      return DayPreviewSummary(
        dateIso: formatIsoDate(dateUtc),
        week: 0,
        weekday: dateUtc.weekday,
        courseNames: const <String>[],
      );
    }
    final startMonday = mondayOf(termStart);
    final startUtc = DateTime.utc(
      startMonday.year,
      startMonday.month,
      startMonday.day,
    );
    final diff = dateUtc.difference(startUtc).inDays;
    final w = diff < 0 ? 0 : diff ~/ 7 + 1;
    if (w < 1 || w > _maxWeek) {
      return DayPreviewSummary(
        dateIso: formatIsoDate(dateUtc),
        week: w,
        weekday: dateUtc.weekday,
        courseNames: const <String>[],
      );
    }
    return summarizeDayFromWeekView(resolvedWeekFor(w), date: dateUtc);
  }

  /// 快速判断某日期是否有非考试课程（复用 [_resolvedWeekCache]，零临时列表分配与排序）。
  bool hasCourseOnDate(DateTime date) {
    final schedule = _schedule;
    final termStart = _termStart;
    if (schedule == null || termStart == null) return false;
    final dateUtc = DateTime.utc(date.year, date.month, date.day);
    final startMonday = mondayOf(termStart);
    final startUtc = DateTime.utc(
      startMonday.year,
      startMonday.month,
      startMonday.day,
    );
    final diff = dateUtc.difference(startUtc).inDays;
    if (diff < 0) return false;
    final w = diff ~/ 7 + 1;
    if (w < 1 || w > _maxWeek) return false;
    final weekday = dateUtc.weekday;
    return resolvedWeekFor(w).items
        .any((it) => it.day == weekday && !it.isExam);
  }

  int get currentWeekOfToday =>
      _termStart == null ? 1 : weekOf(_termStart!, DateTime.now());

  /// 钳制在当前课表 `[1, maxWeek]` 范围内的“本周”页码。
  int get clampedTodayWeek => currentWeekOfToday.clamp(1, _maxWeek);

  int get _dataMaxPeriod {
    final schedule = _schedule;
    final overlayRev = _overlay.revision;
    if (identical(_cachedMaxPeriodSchedule, schedule) &&
        _cachedMaxPeriodOverlayRevision == overlayRev) {
      return _cachedDataMaxPeriod;
    }
    var max = 0;
    for (final entry in schedule?.entries ?? const <ScheduleEntry>[]) {
      if (entry.endPeriod > max) max = entry.endPeriod;
    }
    for (final c in _overlay.overlay.customCourses) {
      if (c.endPeriod > max) max = c.endPeriod;
    }
    for (final lp in _overlay.overlay.lessonPatches) {
      final te = lp.targetEndPeriod;
      if (te != null && te > max) max = te;
    }
    _cachedMaxPeriodSchedule = schedule;
    _cachedMaxPeriodOverlayRevision = overlayRev;
    _cachedDataMaxPeriod = max;
    return max;
  }

  int get dataMaxPeriod => _dataMaxPeriod;

  int get gridSectionCount {
    final dataMax = _dataMaxPeriod;
    return dataMax > _prefs.sectionCount ? dataMax : _prefs.sectionCount;
  }

  bool get hasSectionsBeyondTimetable => _dataMaxPeriod > _prefs.sectionCount;

  String startLabelOf(int period) {
    final section = sectionOfPeriod(_prefs.activeSections, period);
    return section == null ? '' : formatClock(section.startMinutes);
  }

  String endLabelOf(int period) {
    final section = sectionOfPeriod(_prefs.activeSections, period);
    return section == null ? '' : formatClock(section.endMinutes);
  }

  int _clampWeek(int value) =>
      value < 1 ? 1 : (value > _maxWeek ? _maxWeek : value);

  void _setWeek(int week) {
    final int next = _clampWeek(week);
    if (next == _week) return;
    _week = next;
    weekNotifier.value = next;
  }

  void goToWeek(int week) {
    final int next = _clampWeek(week);
    if (next == _week) {
      weekNotifier.notify();
      return;
    }
    _week = next;
    weekNotifier.value = next;
  }

  void goToThisWeek() => goToWeek(currentWeekOfToday);

  void applyCalendar(Schedule schedule, {bool resetToToday = true}) {
    final DateTime? previousStart = _termStart;

    final saved = _prefs.raw.termStartOf(schedule.termId);
    if (saved != null) {
      _termStart = saved;
    } else {
      final term = _termById(schedule.termId);
      _termStart = estimateTermStart(term ?? _fallbackTerm(schedule.termId));
    }
    _maxWeek = _computeEffectiveMaxWeek(schedule);

    if (resetToToday) {
      _setWeek(weekOf(_termStart!, DateTime.now()));
    } else {
      _setWeek(_week);
    }
    if (_termStart != previousStart) _prefs.notifyPrefs();
  }

  Term? _termById(String termId) {
    final terms = _terms;
    if (terms == null) return null;
    for (final term in terms.items) {
      if (term.id == termId) return term;
    }
    return null;
  }

  Term _fallbackTerm(String termId) {
    final match = RegExp(r'^(\d{4})-').firstMatch(termId);
    final year = match == null
        ? DateTime.now().year
        : int.parse(match.group(1)!);
    final semester = termId.endsWith('-2') ? 2 : 1;
    return Term(id: termId, name: termId, year: year, semester: semester);
  }

  Future<void> calibrateCurrentWeek(int week) async {
    final safe = week < 1 ? 1 : week;
    final start = termStartFromWeek(DateTime.now(), safe);
    _termStart = start;
    _maxWeek = _computeEffectiveMaxWeek(_schedule);
    _setWeek(safe);
    final termId = _termId;
    if (termId.isNotEmpty) {
      await _prefs.raw.setTermStart(termId, start);
      if (_disposed) return;
    }
    _invalidateWeekCaches();
    notifyListeners();
    _prefs.notifyPrefs();
  }

  Future<void> resetCalendar() async {
    final termId = _termId;
    if (termId.isEmpty) return;
    final term = _termById(termId) ?? _fallbackTerm(termId);
    _termStart = estimateTermStart(term);
    final currentSchedule = _schedule;
    _maxWeek = _computeEffectiveMaxWeek(currentSchedule);
    _setWeek(weekOf(_termStart!, DateTime.now()));
    await _prefs.raw.setTermStart(termId, _termStart!);
    if (_disposed) return;
    _invalidateWeekCaches();
    notifyListeners();
    _prefs.notifyPrefs();
  }

  // ---------------------------------------------------------------------------
  // 缓存与生命周期刷新判定
  // ---------------------------------------------------------------------------

  bool shouldSilentRefresh(DateTime fetchedAt) =>
      DateTime.now().difference(fetchedAt) >=
      Duration(minutes: _prefs.autoRefreshIntervalMinutes);

  Future<void> saveScheduleCache(
    Schedule schedule, {
    required String baseUrl,
  }) => _scheduleCache.save(
    CachedSchedule(
      baseUrl: baseUrl,
      schedule: schedule,
      fetchedAt: DateTime.now(),
    ),
  );

  bool syncCalendarDay() {
    final today = dayOnly(DateTime.now());
    if (today == _lastSeenDay) return false;

    final start = _termStart;
    if (start != null) {
      final weekWhenLeft = weekOf(start, _lastSeenDay);
      if (_week == weekWhenLeft) _setWeek(weekOf(start, today));
    }
    _lastSeenDay = today;
    notifyListeners();
    return true;
  }

  bool get shouldRefreshWhenShown => shouldRefreshOnShow(
    autoRefresh: _prefs.autoRefresh,
    refreshing: refreshing,
    hasSchedule: _schedule != null,
    lastFetchedAt: _lastFetchedAt,
    intervalMinutes: _prefs.autoRefreshIntervalMinutes,
  );

  static bool shouldRefreshOnShow({
    required bool autoRefresh,
    required bool refreshing,
    required bool hasSchedule,
    required DateTime? lastFetchedAt,
    required int intervalMinutes,
    DateTime? now,
  }) {
    if (!autoRefresh || refreshing || !hasSchedule) return false;
    final last = lastFetchedAt;
    if (last == null) return true;
    return (now ?? DateTime.now()).difference(last) >=
        Duration(minutes: intervalMinutes);
  }

  /// 清除本地课表缓存并重置同步时间戳（调试专用）。
  Future<void> clearCacheForDebug() async {
    _lastFetchedAt = null;
    await _scheduleCache.clear();
    if (_disposed) return;
    notifyListeners();
  }

  void seedLifecycleForTest({DateTime? lastSeenDay, DateTime? lastFetchedAt}) {
    if (lastSeenDay != null) _lastSeenDay = dayOnly(lastSeenDay);
    _lastFetchedAt = lastFetchedAt;
  }

  @override
  void dispose() {
    _disposed = true;
    _overlay.removeListener(_onOverlayChanged);
    weekNotifier.dispose();
    refreshingNotifier.dispose();
    super.dispose();
  }
}

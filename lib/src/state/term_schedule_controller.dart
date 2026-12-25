/// 「其他学期课表」独立页的状态控制器。
///
/// 严格与主课表 [ScheduleController]、[ScheduleOverlayController]、课前提醒及小组件隔离：
///  - 仅用于只读浏览指定学期（含历史、当前与未来新学期）的教务原始课表；
///  - 当前学期默认直接复用主课表内存快照秒开，其他学期按「内存 → 磁盘分桶缓存 → 联网拉取」加载；
///  - 维护 `_loadSeq` 与 `_resetEpoch` 防止快速切学期或退登/切校时旧请求串台。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:zf_academic/zf_academic.dart';

import '../schedule_engine/projection_engine.dart';
import '../schedule_service.dart';
import '../school.dart';
import '../term_course_grouper.dart';
import '../term_schedule_cache.dart';
import 'hint_notice_controller.dart';

class TermScheduleController extends ChangeNotifier {
  TermScheduleController({required this.service, TermScheduleCache? cache})
    : _cache = cache ?? LateTermScheduleCache();

  final ScheduleService service;
  TermScheduleCache _cache;

  /// 当本页在缺少学期目录时自行拉取到 [Terms]，通知协调器单向同步给主课表控制器。
  final ValueNotifier<Terms?> fetchedTermsNotifier = ValueNotifier<Terms?>(
    null,
  );

  String _schoolBaseUrl = '';
  String _currentScheduleTermId = '';
  Schedule? _currentSchedule;
  Terms? _knownTerms;

  String _selectedTermId = '';
  String _loadedTermId = '';
  Schedule? _schedule;
  DateTime? _fetchedAt;
  bool _loading = false;
  String? _error;
  bool _needsRelogin = false;

  int _loadSeq = 0;
  int _resetEpoch = 0;
  Future<void>? _termsFlight;
  bool _disposed = false;

  final Map<String, ({Schedule schedule, DateTime fetchedAt})> _memoryCache =
      <String, ({Schedule schedule, DateTime fetchedAt})>{};

  // 单学期纯投影与课程归类缓存（随 _schedule 引用失效）。
  Schedule? _cachedDerivedSchedule;
  TermCourseSummary? _cachedCourseSummary;
  final Map<int, ResolvedWeekView> _rawWeekViewCache =
      <int, ResolvedWeekView>{};
  int _cachedDataMaxPeriod = 0;
  int _cachedMaxWeek = 1;

  @visibleForTesting
  int debugCourseSummaryComputes = 0;

  String get selectedTermId => _selectedTermId;
  String get loadedTermId => _loadedTermId;
  Schedule? get schedule => _schedule;
  DateTime? get fetchedAt => _fetchedAt;
  bool get loading => _loading;
  String? get error => _error;
  bool get needsRelogin => _needsRelogin;
  Terms? get knownTerms => _knownTerms;
  String get currentScheduleTermId => _currentScheduleTermId;

  /// O(1) 判定当前已加载学期是否存在任何课程或备注（避免为判空提前运行归类聚合）。
  bool get hasScheduleContent {
    final s = _schedule;
    return s != null && (s.entries.isNotEmpty || s.remarks.isNotEmpty);
  }

  int get maxWeek {
    _ensureDerivedCacheValid();
    return _cachedMaxWeek;
  }

  int get dataMaxPeriod {
    _ensureDerivedCacheValid();
    return _cachedDataMaxPeriod;
  }

  /// 当前已加载学期的按课程号归类摘要（按 `_schedule` 引用记忆化，按需计算）。
  TermCourseSummary get courseSummary {
    _ensureDerivedCacheValid();
    final existing = _cachedCourseSummary;
    if (existing != null) return existing;
    final s = _schedule;
    if (s == null) {
      return const TermCourseSummary(
        courses: <GroupedTermCourse>[],
        remarks: <ScheduleRemark>[],
        totalCredits: 0,
        hasAnyCredits: false,
        examMethodCounts: <String, int>{},
        unmarkedExamCount: 0,
      );
    }
    debugCourseSummaryComputes++;
    final computed = groupTermCourses(s);
    _cachedCourseSummary = computed;
    return computed;
  }

  /// 获取当前已加载学期指定周的纯教务投影视图（按周次缓存）。
  ResolvedWeekView rawWeekFor(int week) {
    final s = _schedule;
    if (s == null) return ResolvedWeekView(week: week);
    _ensureDerivedCacheValid();
    return _rawWeekViewCache.putIfAbsent(
      week,
      () => projectRawScheduleWeek(schedule: s, week: week),
    );
  }

  void _ensureDerivedCacheValid() {
    if (identical(_cachedDerivedSchedule, _schedule)) return;
    _cachedDerivedSchedule = _schedule;
    _cachedCourseSummary = null;
    _rawWeekViewCache.clear();
    final s = _schedule;
    if (s == null) {
      _cachedDataMaxPeriod = 0;
      _cachedMaxWeek = 1;
      return;
    }
    var maxP = 0;
    var maxW = 1;
    for (final entry in s.entries) {
      if (entry.endPeriod > maxP) maxP = entry.endPeriod;
      for (final w in entry.weeks) {
        if (w > maxW) maxW = w;
      }
    }
    _cachedDataMaxPeriod = maxP;
    _cachedMaxWeek = maxW;
  }

  void rebindCache(TermScheduleCache cache) {
    _cache = cache;
  }

  /// 由协调器单向同步当前线路、主课表与已知学期目录（零控制器间反向依赖）。
  void syncScheduleContext({
    required String schoolBaseUrl,
    required String currentTermId,
    Schedule? currentSchedule,
    Terms? terms,
  }) {
    if (_disposed) return;
    final schoolChanged =
        _schoolBaseUrl.isNotEmpty && !sameSchool(_schoolBaseUrl, schoolBaseUrl);
    if (schoolChanged) {
      clearForSchoolReset();
    }
    _schoolBaseUrl = schoolBaseUrl;
    _currentScheduleTermId = currentTermId;
    _currentSchedule = currentSchedule;
    if (terms != null) {
      _knownTerms = terms;
    }
    if (schoolChanged) {
      return;
    }
    // 若页面正停在主课表当前学期且之前尚未有数据，顺带同步内存主课表。
    if (_selectedTermId.isNotEmpty &&
        _selectedTermId == currentTermId &&
        currentSchedule != null &&
        _schedule == null &&
        !_loading) {
      _loadedTermId = currentTermId;
      _schedule = currentSchedule;
      _fetchedAt = null;
      _error = null;
      _needsRelogin = false;
      notifyListeners();
    }
  }

  /// 同步预命中初始学期内存快照（供 `initState` 第 0 帧调用，杜绝路由转场首帧闪空态）。
  ///
  /// 仅做纯内存同步赋值且不发通知；返回 `true` 表示首帧数据已就绪。
  bool primeInitialTermSync() {
    if (_disposed) return false;
    final target = _selectedTermId.isNotEmpty
        ? _selectedTermId
        : (_currentScheduleTermId.isNotEmpty
              ? _currentScheduleTermId
              : (_knownTerms?.currentId ?? ''));
    if (target.isEmpty) return false;
    if (_selectedTermId == target && _schedule != null) return true;

    final mainSchedule = _currentSchedule;
    if (mainSchedule != null && mainSchedule.termId == target) {
      _selectedTermId = target;
      _loadedTermId = target;
      _schedule = mainSchedule;
      _fetchedAt = null;
      _loading = false;
      _error = null;
      _needsRelogin = false;
      return true;
    }
    final mem = _memoryCache[target];
    if (mem != null) {
      _selectedTermId = target;
      _loadedTermId = target;
      _schedule = mem.schedule;
      _fetchedAt = mem.fetchedAt;
      _loading = false;
      _error = null;
      _needsRelogin = false;
      return true;
    }
    return false;
  }

  /// 进入「其他学期课表」页面时调用：默认对齐当前主课表学期，并在缺少学期目录时静默拉取。
  Future<void> openInitialTerm() async {
    if (_disposed) return;
    if (_knownTerms == null || _knownTerms!.items.isEmpty) {
      unawaited(ensureTermsLoaded());
    }
    final target = _selectedTermId.isNotEmpty
        ? _selectedTermId
        : (_currentScheduleTermId.isNotEmpty
              ? _currentScheduleTermId
              : (_knownTerms?.currentId ?? ''));
    if (target.isEmpty) {
      await ensureTermsLoaded();
      if (_disposed) return;
      final resolved = _knownTerms?.currentId ?? _currentScheduleTermId;
      if (resolved.isNotEmpty) {
        await selectTerm(resolved);
      }
      return;
    }
    if (_selectedTermId != target || (_schedule == null && !_loading)) {
      await selectTerm(target);
    }
  }

  /// 若尚未拿到学期目录，静默向教务拉取一次并通知协调器共享给主课表。
  Future<void> ensureTermsLoaded() {
    if (_disposed) return Future<void>.value();
    final existing = _termsFlight;
    if (existing != null) return existing;
    final epoch = _resetEpoch;
    final task = () async {
      try {
        final fetched = await service.fetchTerms();
        if (_disposed || epoch != _resetEpoch) return;
        _knownTerms = fetched;
        fetchedTermsNotifier.value = fetched;
        notifyListeners();
      } catch (_) {
        // 拉不到学期列表不阻塞页面，学期筛选会自动按入学年与未来学期兜底生成。
      }
    }();
    late final Future<void> tracked;
    tracked = task.whenComplete(() {
      if (identical(_termsFlight, tracked)) _termsFlight = null;
    });
    _termsFlight = tracked;
    return tracked;
  }

  /// 切换到指定学期并加载课表（优先命中当前主课表 / 内存缓存 / 磁盘缓存，未命中再联网）。
  Future<void> selectTerm(String termId, {bool forceRefresh = false}) async {
    if (_disposed || termId.isEmpty) return;
    if (!forceRefresh && _loading && _selectedTermId == termId) return;
    final seq = ++_loadSeq;
    final epoch = _resetEpoch;
    final termChanged = _selectedTermId != termId;
    _selectedTermId = termId;
    _error = null;
    _needsRelogin = false;

    if (!forceRefresh) {
      // 1. 若目标为当前主课表学期，直接秒用内存主课表，零网络与磁盘开销。
      final mainSchedule = _currentSchedule;
      if (mainSchedule != null && mainSchedule.termId == termId) {
        _loadedTermId = termId;
        _schedule = mainSchedule;
        _fetchedAt = null;
        _loading = false;
        notifyListeners();
        return;
      }

      // 2. 命中本控制器内存缓存。
      final mem = _memoryCache[termId];
      if (mem != null) {
        _loadedTermId = termId;
        _schedule = mem.schedule;
        _fetchedAt = mem.fetchedAt;
        _loading = false;
        notifyListeners();
        return;
      }
    }

    if (termChanged || _loadedTermId != termId) {
      _schedule = null;
      _loadedTermId = '';
      _fetchedAt = null;
    }
    _loading = true;
    notifyListeners();

    // 3. 非强制刷新时查本地按学期落盘缓存。
    if (!forceRefresh && _schoolBaseUrl.isNotEmpty) {
      final disk = await _cache.load(termId, baseUrl: _schoolBaseUrl);
      if (_disposed || epoch != _resetEpoch || seq != _loadSeq) return;
      if (disk != null) {
        _memoryCache[termId] = (
          schedule: disk.schedule,
          fetchedAt: disk.fetchedAt,
        );
        _loadedTermId = termId;
        _schedule = disk.schedule;
        _fetchedAt = disk.fetchedAt;
        _loading = false;
        notifyListeners();
        return;
      }
    }

    // 4. 联网按 termId 拉取指定学期课表。
    try {
      final fetched = await service.getSchedule(termId: termId);
      if (_disposed || epoch != _resetEpoch || seq != _loadSeq) return;
      final now = DateTime.now();
      _memoryCache[termId] = (schedule: fetched, fetchedAt: now);
      _loadedTermId = termId;
      _schedule = fetched;
      _fetchedAt = now;
      _loading = false;
      _error = null;
      _needsRelogin = false;
      if (_schoolBaseUrl.isNotEmpty) {
        unawaited(
          _cache.save(
            CachedTermSchedule(
              baseUrl: _schoolBaseUrl,
              schedule: fetched,
              fetchedAt: now,
            ),
          ),
        );
      }
      final cachedTerms = service.lastTerms;
      if (cachedTerms != null &&
          cachedTerms.items.isNotEmpty &&
          _knownTerms == null) {
        _knownTerms = cachedTerms;
        fetchedTermsNotifier.value = cachedTerms;
      }
      notifyListeners();
    } on AcademicError catch (err) {
      if (_disposed || epoch != _resetEpoch || seq != _loadSeq) return;
      _loading = false;
      _needsRelogin =
          err.code == ErrorCode.sessionExpired ||
          err.code == ErrorCode.invalidCredentials;
      _error = HintNoticeController.humanizeError(err);
      notifyListeners();
    } catch (err) {
      if (_disposed || epoch != _resetEpoch || seq != _loadSeq) return;
      _loading = false;
      _needsRelogin = false;
      _error = '$err';
      notifyListeners();
    }
  }

  /// 强制重新向教务拉取当前选中（或传入）学期的课表。
  Future<void> refreshCurrentTerm() {
    final target = _selectedTermId.isNotEmpty
        ? _selectedTermId
        : _currentScheduleTermId;
    if (target.isEmpty) return openInitialTerm();
    return selectTerm(target, forceRefresh: true);
  }

  /// 切换学校成功时重置内存与磁盘缓存。
  void clearForSchoolReset() {
    _resetEpoch++;
    _loadSeq++;
    _termsFlight = null;
    _schoolBaseUrl = '';
    _selectedTermId = '';
    _loadedTermId = '';
    _schedule = null;
    _fetchedAt = null;
    _loading = false;
    _error = null;
    _needsRelogin = false;
    _knownTerms = null;
    _currentScheduleTermId = '';
    _currentSchedule = null;
    _memoryCache.clear();
    _ensureDerivedCacheValid();
    unawaited(_cache.clear());
    if (!_disposed) notifyListeners();
  }

  /// 退出登录时重置内存与磁盘缓存。
  void resetOnSignOut() {
    clearForSchoolReset();
  }

  @override
  void dispose() {
    _disposed = true;
    fetchedTermsNotifier.dispose();
    super.dispose();
  }
}

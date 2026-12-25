/// 学业状态控制器：管理考试安排、课程成绩、GPA 统计、学期筛选与本地缓存同步。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:zf_academic/zf_academic.dart';

import '../academic_cache.dart';
import '../academic_service.dart';
import '../schedule_service.dart';
import 'hint_notice_controller.dart';

/// 独立管理学业页所需状态，继承 [ChangeNotifier] 以便学业页单独订阅，
/// 不受课表刷新、周次翻页或全局气泡变化影响。
class AcademicController extends ChangeNotifier {
  AcademicController({
    required ScheduleService service,
    required ExamCache examCache,
    required GradesCache gradesCache,
    required this._hints,
    AcademicService? academicService,
  }) : _service = service,
       _examCache = examCache,
       _gradesCache = gradesCache,
       _academicService =
           academicService ??
           AcademicService(
             service: service,
             examCache: examCache,
             gradesCache: gradesCache,
           );

  final ScheduleService _service;
  ExamCache _examCache;
  GradesCache _gradesCache;
  AcademicService _academicService;
  final HintNoticeController _hints;

  String _scheduleTermId = '';
  Terms? _knownTerms;
  bool _sessionBlocked = false;

  /// 当学业页在缺少课表学期上下文时自行拉取到学期列表时发出，供协调器单向同步至课表控制器。
  final ValueNotifier<Terms?> fetchedTermsNotifier = ValueNotifier<Terms?>(
    null,
  );

  AcademicService get academicService => _academicService;
  ExamCache get examCache => _examCache;
  GradesCache get gradesCache => _gradesCache;

  /// 由协调器单向注入当前课表学期与学期列表（零反向闭包依赖）。
  void syncScheduleContext({String? termId, Terms? terms}) {
    if (_disposed) return;
    if (terms != null) {
      _knownTerms = terms;
    }
    if (termId != null && _scheduleTermId != termId) {
      _scheduleTermId = termId;
      if (termId.isEmpty) {
        _clearCurrentTermExams();
      } else if (_loadedAcademicTerm == termId) {
        _syncCurrentTermExams(termId, _exams);
      } else if (_currentTermExamsTermId.isNotEmpty &&
          _currentTermExamsTermId != termId) {
        _clearCurrentTermExams();
      }
    }
  }

  /// 由协调器单向同步登录阻塞态（如进入 `AppStatus.needLogin`），阻止后台静默同步写入缓存或气泡。
  void setSessionBlocked(bool blocked) {
    _sessionBlocked = blocked;
  }

  String _academicTermId = '';
  String _loadedAcademicTerm = '';
  String _loadedAcademicGradesTerm = '';

  /// 当前内存中的 `exams` / `grades` 实际归属的学期 ID。
  String get loadedAcademicTerm => _loadedAcademicTerm;

  String get academicTermId {
    if (_academicTermId.isNotEmpty) return _academicTermId;
    if (_scheduleTermId.isNotEmpty) return _scheduleTermId;
    final terms = _knownTerms;
    if (terms != null && terms.currentId.isNotEmpty) {
      return terms.currentId;
    }
    return '';
  }

  List<ExamItem> _exams = const <ExamItem>[];
  List<ExamItem> get exams => _exams;

  List<ExamItem> _currentTermExams = const <ExamItem>[];
  String _currentTermExamsTermId = '';

  String get currentTermExamsTermId => _currentTermExamsTermId;
  List<ExamItem> get currentTermExams => _currentTermExams;

  /// 仅当当前课表学期的考试列表实际变化时递增，供周课表与小组件细粒度订阅。
  final ValueNotifier<int> currentTermExamsNotifier = ValueNotifier<int>(0);

  /// 读取指定课表学期的考试列表（与学业页当前浏览的历史学期严格隔离）。
  List<ExamItem> currentTermExamsFor(String termId) {
    if (termId.isEmpty) return const <ExamItem>[];
    if (_currentTermExamsTermId == termId) return _currentTermExams;
    if (_loadedAcademicTerm == termId) return _exams;
    return const <ExamItem>[];
  }

  void _syncCurrentTermExams(String termId, List<ExamItem> exams) {
    if (termId.isEmpty) return;
    if (_scheduleTermId.isNotEmpty && _scheduleTermId != termId) return;
    final sameList =
        _currentTermExamsTermId == termId &&
        listEquals(_currentTermExams, exams);
    _currentTermExamsTermId = termId;
    _currentTermExams = List<ExamItem>.unmodifiable(exams);
    if (!sameList && !_disposed) {
      currentTermExamsNotifier.value++;
    }
  }

  void _clearCurrentTermExams() {
    final had =
        _currentTermExams.isNotEmpty || _currentTermExamsTermId.isNotEmpty;
    _currentTermExamsTermId = '';
    _currentTermExams = const <ExamItem>[];
    if (had && !_disposed) {
      currentTermExamsNotifier.value++;
    }
  }

  List<GradeItem> _grades = const <GradeItem>[];
  List<GradeItem> get grades => _grades;

  GradeStats? _cachedGradeStats;
  List<GradeItem>? _cachedGradeStatsSource;

  /// 当前学期成绩与学分绩点统计（按成绩列表引用记忆化，避免每次重建重复遍历统计）。
  GradeStats get gradeStats {
    final cached = _cachedGradeStats;
    if (cached != null && identical(_cachedGradeStatsSource, _grades)) {
      return cached;
    }
    final computed = GradeStats.calculate(_grades);
    _cachedGradeStatsSource = _grades;
    _cachedGradeStats = computed;
    return computed;
  }

  bool _isNotEvaluated = false;
  bool get isNotEvaluated => _isNotEvaluated;

  bool _academicLoading = false;
  bool get academicLoading => _academicLoading;

  final Set<String> _loadingDetailKeys = <String>{};
  final Map<String, String> _detailErrors = <String, String>{};

  bool isGradeDetailLoading(GradeItem grade) =>
      _loadingDetailKeys.contains(gradeDetailKey(grade));

  String? gradeDetailError(GradeItem grade) =>
      _detailErrors[gradeDetailKey(grade)];

  void _clearGradeDetailTransientState() {
    _loadingDetailKeys.clear();
    _detailErrors.clear();
  }

  /// 按需拉取单门课程的成绩分项（备用单科接口，用于补考或批量分项未命中条目）。
  Future<void> loadGradeDetails(
    GradeItem grade, {
    bool forceRefresh = false,
  }) async {
    if (_disposed) return;
    if (!forceRefresh && grade.components != null) return;

    final key = gradeDetailKey(grade);
    if (_loadingDetailKeys.contains(key)) return;

    final termId = grade.termId?.isNotEmpty == true
        ? grade.termId!
        : (_loadedAcademicTerm.isNotEmpty
              ? _loadedAcademicTerm
              : academicTermId);
    if (grade.classSectionId.isEmpty || termId.isEmpty) {
      _detailErrors[key] = '请先刷新本学期成绩后再查看分项';
      notifyListeners();
      return;
    }

    final int resetEpoch = _resetEpoch;
    final String expectedTerm = _loadedAcademicTerm;
    _detailErrors.remove(key);
    _loadingDetailKeys.add(key);
    notifyListeners();

    try {
      final components = await _academicService.fetchGradeDetails(
        termId,
        grade.termId == null ? grade.copyWith(termId: termId) : grade,
        shouldCache: () =>
            !_disposed && resetEpoch == _resetEpoch && !_sessionBlocked,
      );
      if (_disposed ||
          resetEpoch != _resetEpoch ||
          _loadedAcademicTerm != expectedTerm) {
        return;
      }
      final frozen = List<GradeComponent>.unmodifiable(components);
      _grades = List<GradeItem>.unmodifiable(<GradeItem>[
        for (final item in _grades)
          gradeDetailKey(item) == key
              ? item.copyWith(components: frozen)
              : item,
      ]);
      _detailErrors.remove(key);
    } catch (e) {
      if (_disposed ||
          resetEpoch != _resetEpoch ||
          _loadedAcademicTerm != expectedTerm) {
        return;
      }
      _detailErrors[key] =
          e is AcademicError && e.code == ErrorCode.notEvaluated
          ? '该课程尚未完成评教，暂无法查看分项'
          : HintNoticeController.describeError(e, fallback: '获取成绩分项失败，请重试');
    } finally {
      if (_loadingDetailKeys.remove(key) && !_disposed) {
        notifyListeners();
      }
    }
  }

  int _academicLoadSeq = 0;
  int _resetEpoch = 0;
  String? _loadingAcademicTerm;
  String? _activeQuietSyncTerm;

  String? _academicError;
  String? get academicError => _academicError;

  bool _academicNeedsRelogin = false;
  bool get academicNeedsRelogin => _academicNeedsRelogin;

  bool _academicDataClearedForDebug = false;
  int _networkSyncedRevision = 0;
  Future<void>? _academicSync;
  Future<void>? _activeUiLoadFuture;
  bool _disposed = false;

  Future<void>? get academicSyncForTest => _academicSync;

  void rebindCaches({
    ExamCache? examCache,
    GradesCache? gradesCache,
    AcademicService? academicService,
  }) {
    if (examCache != null) _examCache = examCache;
    if (gradesCache != null) _gradesCache = gradesCache;
    if (academicService != null) {
      _academicService = academicService;
    } else {
      _academicService = AcademicService(
        service: _service,
        examCache: _examCache,
        gradesCache: _gradesCache,
      );
    }
  }

  /// 切换学业查看学期（立即同步通知顶栏与页面，再异步加载目标学期数据）。
  void setAcademicTerm(String termId) {
    if (_academicTermId == termId) return;
    _academicTermId = termId;
    if (!_disposed) notifyListeners();
    unawaited(loadAcademicData(termId: termId));
  }

  /// 课表跨到新学期时，若学业页原本正跟随旧课表学期（而非刻意停在历史学期），
  /// 恢复默认跟随新课表学期，避免跨学期首日学业与小组件仍停留在上学期。
  void followScheduleTermIfMatched(String previousTermId) {
    if (previousTermId.isNotEmpty && _academicTermId == previousTermId) {
      _academicTermId = '';
    }
  }

  /// 跨天时提醒学业页重算倒计时。
  void notifyDayChanged() {
    if (_disposed) return;
    notifyListeners();
  }

  /// 恢复学期离线学业缓存（0 延迟展示；若期间已有更新的网络同步落盘则不覆盖）。
  ///
  /// [includeGrades] 为 `false` 时仅恢复当前学期考试缓存（用于冷启动首屏课表关键路径），
  /// 成绩缓存由 [restoreCachedGrades] 在进入 `ready` 后异步补齐。
  Future<void> restoreCachedData(
    String termId, {
    bool includeGrades = true,
  }) async {
    if (termId.isEmpty) return;
    final seq = _academicLoadSeq;
    final syncRev = _networkSyncedRevision;
    try {
      final cachedExamsFuture = _examCache.load(termId);
      final cachedGradesFuture = includeGrades
          ? _gradesCache.load(termId)
          : null;
      final cachedExams = await cachedExamsFuture;
      final cachedGrades = cachedGradesFuture == null
          ? null
          : await cachedGradesFuture;
      if (_disposed ||
          seq != _academicLoadSeq ||
          syncRev != _networkSyncedRevision ||
          _sessionBlocked) {
        return;
      }
      if (cachedExams != null || cachedGrades != null) {
        _applySnapshot(
          termId: termId,
          exams: cachedExams?.items ?? const <ExamItem>[],
          grades: cachedGrades?.items ?? const <GradeItem>[],
          isNotEvaluated: cachedGrades?.isNotEvaluated ?? false,
          gradesLoaded: includeGrades && cachedGrades != null,
        );
        notifyListeners();
      } else if (_loadedAcademicTerm.isNotEmpty &&
          _loadedAcademicTerm != termId &&
          academicTermId == termId) {
        _applySnapshot(
          termId: termId,
          exams: const <ExamItem>[],
          grades: const <GradeItem>[],
          isNotEvaluated: false,
          gradesLoaded: false,
        );
        notifyListeners();
      }
    } catch (_) {}
  }

  /// 异步补齐指定学期的离线成绩缓存（不阻塞冷启动课表首帧）。
  Future<void> restoreCachedGrades(String termId) async {
    if (termId.isEmpty) return;
    final resetEpoch = _resetEpoch;
    final syncRev = _networkSyncedRevision;
    try {
      final cachedGrades = await _gradesCache.load(termId);
      if (_disposed ||
          resetEpoch != _resetEpoch ||
          syncRev != _networkSyncedRevision ||
          _sessionBlocked ||
          cachedGrades == null ||
          _loadedAcademicGradesTerm == termId) {
        return;
      }
      if (academicTermId != termId) {
        return;
      }
      if (_loadedAcademicTerm.isNotEmpty && _loadedAcademicTerm != termId) {
        return;
      }
      final existingExams = _loadedAcademicTerm == termId
          ? _exams
          : const <ExamItem>[];
      _applySnapshot(
        termId: termId,
        exams: existingExams,
        grades: cachedGrades.items,
        isNotEvaluated: cachedGrades.isNotEvaluated,
        gradesLoaded: true,
      );
      notifyListeners();
    } catch (_) {}
  }

  /// 加载学业数据（考试与成绩）。
  ///
  /// 若 [forceRefresh] 为 false，优先使用本地离线缓存；
  /// 若没有缓存或 [forceRefresh] 为 true，发起网络请求并落盘。
  Future<void> loadAcademicData({
    String? termId,
    bool forceRefresh = false,
    bool showHint = false,
  }) {
    late final Future<void> tracked;
    tracked =
        _syncTerm(
          termId: termId,
          forceRefresh: forceRefresh,
          showHint: showHint,
          silentAutoSync: false,
        ).whenComplete(() {
          if (identical(_activeUiLoadFuture, tracked)) {
            _activeUiLoadFuture = null;
          }
        });
    _activeUiLoadFuture = tracked;
    return tracked;
  }

  /// 手动刷新当前学业数据。
  Future<void> refreshAcademicData({bool showHint = true}) => loadAcademicData(
    termId: academicTermId,
    forceRefresh: true,
    showHint: showHint,
  );

  /// 独立静默学业同步线：与 [loadAcademicData] 共用同一套拉取、状态与气泡状态机。
  ///
  /// - 停在目标学期时置 `academicLoading` 并在 `HintScope.academic` 走 `更新中... → 已更新/更新失败`；
  /// - 停在历史学期时仅后台更新目标学期缓存与跨页喜报，不干扰历史学期 UI；
  /// - 遇会话过期重登时与手动更新一致展示全局「正在重新登录...」，重登结束后恢复更新状态，有旧缓存且内容变动时发跨页全局喜报。
  Future<void> syncQuietly(String termId) {
    if (termId.isEmpty || _disposed) return Future<void>.value();
    if (_activeQuietSyncTerm == termId && _academicSync != null) {
      return _academicSync!;
    }
    if (_academicLoading && _loadingAcademicTerm == termId) {
      return _activeUiLoadFuture ?? _academicSync ?? Future<void>.value();
    }
    late final Future<void> tracked;
    tracked =
        _syncTerm(
          termId: termId,
          forceRefresh: true,
          showHint: true,
          silentAutoSync: true,
        ).whenComplete(() {
          if (identical(_academicSync, tracked)) {
            _academicSync = null;
          }
        });
    _academicSync = tracked;
    return tracked;
  }

  Future<void> _syncTerm({
    String? termId,
    required bool forceRefresh,
    required bool showHint,
    required bool silentAutoSync,
  }) async {
    var target = silentAutoSync ? (termId ?? '') : (termId ?? academicTermId);
    if (silentAutoSync && target.isEmpty) return;
    if (!silentAutoSync &&
        !forceRefresh &&
        _academicLoading &&
        target.isNotEmpty &&
        target == _loadingAcademicTerm) {
      return;
    }

    final bool drivesUi = !silentAutoSync || academicTermId == target;
    final int seq = drivesUi ? ++_academicLoadSeq : _academicLoadSeq;
    final int resetEpoch = _resetEpoch;
    if (silentAutoSync) _activeQuietSyncTerm = target;

    bool canCache() =>
        !_disposed && resetEpoch == _resetEpoch && !_sessionBlocked;

    bool canDriveUi() =>
        !_disposed &&
        resetEpoch == _resetEpoch &&
        (!silentAutoSync || !_sessionBlocked) &&
        seq == _academicLoadSeq &&
        (!silentAutoSync || academicTermId == target);

    bool isStillValid() => silentAutoSync ? canCache() : canDriveUi();

    bool startedUiLoading = false;
    try {
      if (!silentAutoSync && target.isEmpty) {
        final existingTerms = _knownTerms;
        if (existingTerms != null && existingTerms.currentId.isNotEmpty) {
          target = existingTerms.currentId;
          _academicTermId = target;
        } else {
          try {
            final fetched = await _service.fetchTerms();
            if (!isStillValid()) return;
            _knownTerms = fetched;
            if (!_disposed) fetchedTermsNotifier.value = fetched;
            target = fetched.currentId;
            _academicTermId = target;
          } catch (_) {}
        }
      }
      if (!isStillValid() || target.isEmpty) return;

      if (silentAutoSync && drivesUi) {
        _loadingAcademicTerm = target;
        _academicLoading = true;
        _academicNeedsRelogin = false;
        startedUiLoading = true;
        notifyListeners();
        _hints.showHint('更新中...', scope: HintScope.academic);
      }

      // 单次加载仅读取一次本地缓存，兼作兜底展示与变更对比基准。
      final existingExamsFuture = _examCache.load(target);
      final existingGradesFuture = _gradesCache.load(target);
      final existingExams = await existingExamsFuture;
      final existingGrades = await existingGradesFuture;
      if (!isStillValid()) return;

      if (!forceRefresh && (existingExams != null || existingGrades != null)) {
        final bool wasLoading = _academicLoading;
        _applySnapshot(
          termId: target,
          exams: existingExams?.items ?? const <ExamItem>[],
          grades: existingGrades?.items ?? const <GradeItem>[],
          isNotEvaluated: existingGrades?.isNotEvaluated ?? false,
        );
        _academicLoading = false;
        _loadingAcademicTerm = null;
        if (wasLoading) _hints.clearAcademicHint();
        notifyListeners();
        return;
      }

      if (silentAutoSync) {
        final needsTermHydration = _loadedAcademicTerm != target;
        final needsGradesHydration =
            existingGrades != null && _loadedAcademicGradesTerm != target;
        if (academicTermId == target &&
            (needsTermHydration || needsGradesHydration) &&
            (existingExams != null || existingGrades != null)) {
          _applySnapshot(
            termId: target,
            exams: needsTermHydration
                ? (existingExams?.items ?? const <ExamItem>[])
                : _exams,
            grades: needsTermHydration
                ? (existingGrades?.items ?? const <GradeItem>[])
                : (existingGrades?.items ?? _grades),
            isNotEvaluated: needsTermHydration
                ? (existingGrades?.isNotEvaluated ?? false)
                : (existingGrades?.isNotEvaluated ?? _isNotEvaluated),
            gradesLoaded:
                existingGrades != null || _loadedAcademicGradesTerm == target,
          );
          notifyListeners();
        }
      } else {
        if (target != _loadedAcademicTerm) {
          _applySnapshot(
            termId: target,
            exams: const <ExamItem>[],
            grades: const <GradeItem>[],
            isNotEvaluated: false,
            gradesLoaded: false,
          );
        }
        final bool wasLoading = _academicLoading;
        _loadingAcademicTerm = target;
        _academicLoading = true;
        startedUiLoading = true;
        _academicError = null;
        _academicNeedsRelogin = false;
        notifyListeners();
        if (showHint) {
          _hints.showHint('更新中...', scope: HintScope.academic);
        } else if (wasLoading) {
          _hints.clearAcademicHint();
        }
      }

      final bool isDebugCleared = _academicDataClearedForDebug;

      final outcome = await _fetchTermBundle(
        target,
        existingGrades: existingGrades,
        shouldCache: canCache,
        silentAutoSync: silentAutoSync,
      );
      if (!isStillValid()) return;
      if (outcome.exams != null ||
          outcome.grades != null ||
          outcome.notEvaluated) {
        _academicDataClearedForDebug = false;
      }

      if (outcome.exams != null) {
        _syncCurrentTermExams(target, outcome.exams!);
      }

      final bool viewingNow = canDriveUi();
      if (viewingNow &&
          (outcome.exams != null ||
              outcome.grades != null ||
              outcome.notEvaluated)) {
        if (outcome.exams != null) _exams = outcome.exams!;
        if (outcome.grades != null) {
          _grades = outcome.grades!;
          _clearGradeDetailTransientState();
        }
        if (outcome.grades != null || outcome.notEvaluated) {
          _isNotEvaluated = outcome.notEvaluated;
          _loadedAcademicGradesTerm = target;
        }
        _loadedAcademicTerm = target;
        _academicError = null;
        _academicNeedsRelogin = false;
        _networkSyncedRevision++;
      }

      final bool hasAnyDataNow =
          _exams.isNotEmpty || _grades.isNotEmpty || _isNotEvaluated;
      if (viewingNow &&
          outcome.error != null &&
          (!silentAutoSync || !hasAnyDataNow)) {
        _academicError = outcome.error;
        _academicNeedsRelogin = !silentAutoSync && outcome.needsRelogin;
      }

      final changeMsg = _diffChangeMessage(
        existingExams: existingExams?.items,
        freshExams: outcome.exams,
        existingGrades: existingGrades?.items,
        freshGrades: outcome.notEvaluated ? null : outcome.grades,
        hasOldExams: existingExams != null,
        hasOldGrades: existingGrades != null,
        isDebugCleared: isDebugCleared,
      );

      if (startedUiLoading) {
        startedUiLoading = false;
        if (viewingNow && seq == _academicLoadSeq) {
          _academicLoading = false;
          _loadingAcademicTerm = null;
        }
      }
      if (viewingNow) notifyListeners();

      if (_sessionBlocked) {
        if (viewingNow) _hints.clearAcademicHint();
      } else if (changeMsg != null &&
          (silentAutoSync || outcome.error == null)) {
        if (viewingNow) _hints.clearAcademicHint();
        _hints.showAcademicUpdateHint(changeMsg);
      } else if (viewingNow) {
        if (outcome.error != null) {
          if (!silentAutoSync && outcome.needsRelogin) {
            // 手动加载遇到认证失效/熔断：常驻右上角气泡并提供「重新登录」入口，与课表页一致。
            _hints.showHint(
              outcome.error!,
              error: true,
              scope: HintScope.academic,
            );
          } else {
            _hints.showHint(
              '更新失败：${outcome.error}',
              error: true,
              clearAfter: const Duration(seconds: 3),
              scope: HintScope.academic,
            );
          }
        } else if (outcome.captchaCanceled) {
          _hints.clearAcademicHint();
        } else if (showHint) {
          _hints.showHint(
            '已更新',
            clearAfter: const Duration(milliseconds: 1500),
            scope: HintScope.academic,
          );
        }
      }
    } catch (e) {
      if (!silentAutoSync && isStillValid()) {
        final needsRelogin = HintNoticeController.isReloginRequired(e);
        if (needsRelogin) _academicNeedsRelogin = true;
        final errMsg = HintNoticeController.describeError(
          e,
          fallback: '学业数据加载失败，请重试',
        );
        _academicError = errMsg;
        if (startedUiLoading) {
          _academicLoading = false;
          _loadingAcademicTerm = null;
          startedUiLoading = false;
        }
        notifyListeners();
        if (needsRelogin) {
          _hints.showHint(errMsg, error: true, scope: HintScope.academic);
        } else {
          _hints.showHint(
            '更新失败：$errMsg',
            error: true,
            clearAfter: const Duration(seconds: 3),
            scope: HintScope.academic,
          );
        }
      }
    } finally {
      if (silentAutoSync && _activeQuietSyncTerm == target) {
        _activeQuietSyncTerm = null;
      }
      if (startedUiLoading &&
          !_disposed &&
          seq == _academicLoadSeq &&
          (!silentAutoSync || academicTermId == target)) {
        _academicLoading = false;
        _loadingAcademicTerm = null;
        notifyListeners();
        _hints.clearAcademicHint();
      }
    }
  }

  void _applySnapshot({
    required String termId,
    required List<ExamItem> exams,
    required List<GradeItem> grades,
    required bool isNotEvaluated,
    bool gradesLoaded = true,
  }) {
    _exams = exams;
    _grades = grades;
    _clearGradeDetailTransientState();
    _isNotEvaluated = isNotEvaluated;
    _loadedAcademicTerm = termId;
    if (gradesLoaded) {
      _loadedAcademicGradesTerm = termId;
    } else if (_loadedAcademicGradesTerm == termId) {
      _loadedAcademicGradesTerm = '';
    }
    _academicError = null;
    _academicNeedsRelogin = false;
    _syncCurrentTermExams(termId, exams);
  }

  Future<
    ({
      List<ExamItem>? exams,
      List<GradeItem>? grades,
      bool notEvaluated,
      String? error,
      bool needsRelogin,
      bool captchaCanceled,
    })
  >
  _fetchTermBundle(
    String termId, {
    required CachedTermGrades? existingGrades,
    required bool Function() shouldCache,
    required bool silentAutoSync,
  }) async {
    Future<Object?> safeRun(Future<Object?> f) async {
      try {
        return await f;
      } catch (e) {
        return e;
      }
    }

    final results = await Future.wait<Object?>(<Future<Object?>>[
      safeRun(_academicService.fetchExams(termId, shouldCache: shouldCache)),
      safeRun(
        _academicService.fetchGrades(
          termId,
          existingGrades: existingGrades?.items,
          shouldCache: shouldCache,
        ),
      ),
    ]);

    final Object? examRes = results[0];
    final Object? gradeRes = results[1];
    List<ExamItem>? exams;
    List<GradeItem>? grades;
    String? error;
    bool needsRelogin = false;
    bool captchaCanceled = false;

    void recordError(Object err) {
      if (silentAutoSync &&
          err is AcademicError &&
          err.code == ErrorCode.captchaRequired) {
        captchaCanceled = true;
        return;
      }
      if (HintNoticeController.isReloginRequired(err)) needsRelogin = true;
      error ??= HintNoticeController.describeError(
        err,
        fallback: '学业数据加载失败，请重试',
      );
    }

    if (examRes is List<ExamItem>) {
      exams = examRes;
    } else if (examRes is AcademicError && examRes.code == ErrorCode.notOpen) {
      // 考试安排未开放属于正常学期周期状态，保持静默
    } else if (examRes != null) {
      recordError(examRes);
    }

    final bool notEvaluated =
        gradeRes is AcademicError && gradeRes.code == ErrorCode.notEvaluated;
    if (gradeRes is List<GradeItem>) {
      grades = gradeRes;
    } else if (notEvaluated) {
      if (existingGrades != null && existingGrades.items.isNotEmpty) {
        grades = existingGrades.items;
      }
    } else if (gradeRes != null) {
      recordError(gradeRes);
    }

    return (
      exams: exams,
      grades: grades,
      notEvaluated: notEvaluated,
      error: error,
      needsRelogin: needsRelogin,
      captchaCanceled: captchaCanceled,
    );
  }

  /// 清除当前学期的学业数据与缓存（调试专用）。
  Future<void> clearDataForDebug() async {
    _exams = const <ExamItem>[];
    _grades = const <GradeItem>[];
    _clearGradeDetailTransientState();
    _isNotEvaluated = false;
    _loadedAcademicTerm = '';
    _loadedAcademicGradesTerm = '';
    _clearCurrentTermExams();
    await _examCache.clear();
    await _gradesCache.clear();
    if (_disposed) return;
    _academicDataClearedForDebug = true;
    _hints.clearAcademicHint();
    notifyListeners();
  }

  void resetOnSignOut() {
    ++_academicLoadSeq;
    ++_resetEpoch;
    _academicLoading = false;
    _loadingAcademicTerm = null;
    _activeQuietSyncTerm = null;
    _scheduleTermId = '';
    _knownTerms = null;
    _academicTermId = '';
    _loadedAcademicTerm = '';
    _loadedAcademicGradesTerm = '';
    _exams = const <ExamItem>[];
    _grades = const <GradeItem>[];
    _clearGradeDetailTransientState();
    _clearCurrentTermExams();
    _isNotEvaluated = false;
    _academicError = null;
    _academicNeedsRelogin = false;
    _academicSync = null;
    _activeUiLoadFuture = null;
    _networkSyncedRevision++;
    _hints.clearAcademicHint();
    _hints.clearAcademicUpdateHint();
    notifyListeners();
    unawaited(_examCache.clear());
    unawaited(_gradesCache.clear());
  }

  void hydrateForTest({
    required String termId,
    List<ExamItem>? exams,
    List<GradeItem>? grades,
    bool isNotEvaluated = false,
  }) {
    if (exams != null) _exams = exams;
    if (grades != null) _grades = grades;
    _isNotEvaluated = isNotEvaluated;
    if (termId.isNotEmpty) {
      _scheduleTermId = termId;
      _academicTermId = termId;
      _loadedAcademicTerm = termId;
      if (grades != null || isNotEvaluated) {
        _loadedAcademicGradesTerm = termId;
      }
      if (exams != null) {
        _syncCurrentTermExams(termId, exams);
      }
    }
    notifyListeners();
  }

  static String? _diffChangeMessage({
    required List<ExamItem>? existingExams,
    required List<ExamItem>? freshExams,
    required List<GradeItem>? existingGrades,
    required List<GradeItem>? freshGrades,
    required bool hasOldExams,
    required bool hasOldGrades,
    required bool isDebugCleared,
  }) {
    final bool examsChanged =
        (hasOldExams || isDebugCleared) &&
        freshExams != null &&
        !listEquals(existingExams ?? const <ExamItem>[], freshExams);
    final bool gradesChanged =
        (hasOldGrades || isDebugCleared) &&
        freshGrades != null &&
        !_coreGradeListsEqual(
          existingGrades ?? const <GradeItem>[],
          freshGrades,
        );

    if (examsChanged && gradesChanged) {
      return '学业数据有更新';
    } else if (examsChanged) {
      return '考试安排有更新';
    } else if (gradesChanged) {
      return '成绩有更新';
    }
    return null;
  }

  static bool _coreGradeListsEqual(List<GradeItem> a, List<GradeItem> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!isSameCoreGrade(a[i], b[i])) return false;
    }
    return true;
  }

  @override
  void dispose() {
    _disposed = true;
    fetchedTermsNotifier.dispose();
    currentTermExamsNotifier.dispose();
    super.dispose();
  }
}

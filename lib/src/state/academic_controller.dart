/// 学业状态控制器：管理考试安排、课程成绩、GPA 统计、学期筛选与本地缓存同步。
library;

import 'dart:async';
import 'dart:io' show SocketException;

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
    required this._fallbackTermIdReader,
    required this._termsReader,
    required this._termsSetter,
    required this._isNeedLoginReader,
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
  final String Function() _fallbackTermIdReader;
  final Terms? Function() _termsReader;
  final void Function(Terms terms) _termsSetter;
  final bool Function() _isNeedLoginReader;

  AcademicService get academicService => _academicService;
  ExamCache get examCache => _examCache;
  GradesCache get gradesCache => _gradesCache;

  String _academicTermId = '';
  String _loadedAcademicTerm = '';

  /// 当前内存中的 `exams` / `grades` 实际归属的学期 ID。
  String get loadedAcademicTerm => _loadedAcademicTerm;

  String get academicTermId {
    if (_academicTermId.isNotEmpty) return _academicTermId;
    final currentScheduleTerm = _fallbackTermIdReader();
    if (currentScheduleTerm.isNotEmpty) return currentScheduleTerm;
    final terms = _termsReader();
    if (terms != null && terms.currentId.isNotEmpty) {
      return terms.currentId;
    }
    return '';
  }

  List<ExamItem> _exams = const <ExamItem>[];
  List<ExamItem> get exams => _exams;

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

  /// 切换学业查看学期。
  void setAcademicTerm(String termId) {
    if (_academicTermId == termId) return;
    _academicTermId = termId;
    loadAcademicData(termId: termId);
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
  Future<void> restoreCachedData(String termId) async {
    if (termId.isEmpty) return;
    final seq = _academicLoadSeq;
    final syncRev = _networkSyncedRevision;
    try {
      final cachedExamsFuture = _examCache.load(termId);
      final cachedGradesFuture = _gradesCache.load(termId);
      final cachedExams = await cachedExamsFuture;
      final cachedGrades = await cachedGradesFuture;
      if (_disposed ||
          seq != _academicLoadSeq ||
          syncRev != _networkSyncedRevision ||
          _isNeedLoginReader()) {
        return;
      }
      if (cachedExams != null || cachedGrades != null) {
        _exams = cachedExams?.items ?? const <ExamItem>[];
        _grades = cachedGrades?.items ?? const <GradeItem>[];
        _isNotEvaluated = cachedGrades?.isNotEvaluated ?? false;
        _loadedAcademicTerm = termId;
        _academicError = null;
        _academicNeedsRelogin = false;
        notifyListeners();
      } else if (_loadedAcademicTerm.isNotEmpty &&
          _loadedAcademicTerm != termId &&
          academicTermId == termId) {
        _exams = const <ExamItem>[];
        _grades = const <GradeItem>[];
        _isNotEvaluated = false;
        _loadedAcademicTerm = termId;
        _academicError = null;
        _academicNeedsRelogin = false;
        notifyListeners();
      }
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
  }) async {
    var target = termId ?? academicTermId;
    if (_academicLoading &&
        !forceRefresh &&
        target.isNotEmpty &&
        target == _loadingAcademicTerm) {
      return;
    }

    final seq = ++_academicLoadSeq;
    try {
      if (target.isEmpty) {
        final existingTerms = _termsReader();
        if (existingTerms != null && existingTerms.currentId.isNotEmpty) {
          target = existingTerms.currentId;
          _academicTermId = target;
        } else {
          try {
            final fetched = await _service.fetchTerms();
            if (_disposed || seq != _academicLoadSeq) return;
            _termsSetter(fetched);
            target = fetched.currentId;
            _academicTermId = target;
          } catch (_) {}
        }
      }
      if (_disposed || seq != _academicLoadSeq || target.isEmpty) return;

      final bool termChanged = target != _loadedAcademicTerm;

      // 单次加载仅读取一次本地缓存，避免未命中或未评教时重复读盘。
      final existingExams = await _examCache.load(target);
      final existingGrades = await _gradesCache.load(target);
      if (_disposed || seq != _academicLoadSeq) return;

      if (!forceRefresh && (existingExams != null || existingGrades != null)) {
        final bool wasLoading = _academicLoading;
        _exams = existingExams?.items ?? const <ExamItem>[];
        _grades = existingGrades?.items ?? const <GradeItem>[];
        _isNotEvaluated = existingGrades?.isNotEvaluated ?? false;
        _loadedAcademicTerm = target;
        _academicError = null;
        _academicNeedsRelogin = false;
        _academicLoading = false;
        _loadingAcademicTerm = null;
        if (wasLoading) _hints.clearAcademicHint();
        notifyListeners();
        return;
      }

      if (termChanged) {
        // 切换到无缓存的新学期：清空上一学期的残留数据，避免画面串台
        _exams = const <ExamItem>[];
        _grades = const <GradeItem>[];
        _isNotEvaluated = false;
        _loadedAcademicTerm = target;
      }

      final bool isDebugCleared = _academicDataClearedForDebug;
      _academicDataClearedForDebug = false;

      final bool wasLoading = _academicLoading;
      _loadingAcademicTerm = target;
      _academicLoading = true;
      _academicError = null;
      _academicNeedsRelogin = false;
      notifyListeners();
      if (showHint) {
        _hints.showHint('更新中...', scope: HintScope.academic);
      } else if (wasLoading) {
        _hints.clearAcademicHint();
      }
      String? changeMsg;

      try {
        Future<dynamic> safeRun(Future<dynamic> f) async {
          try {
            return await f;
          } catch (e) {
            return e;
          }
        }

        bool canCache() =>
            !_disposed && seq == _academicLoadSeq && !_isNeedLoginReader();

        final results = await Future.wait<dynamic>(<Future<dynamic>>[
          safeRun(_academicService.fetchExams(target, shouldCache: canCache)),
          safeRun(_academicService.fetchGrades(target, shouldCache: canCache)),
        ]);
        if (_disposed || seq != _academicLoadSeq) return;

        final examRes = results[0];
        final gradeRes = results[1];

        if (examRes is List<ExamItem>) {
          _exams = examRes;
          _networkSyncedRevision++;
        } else if (examRes is AcademicError &&
            examRes.code == ErrorCode.notOpen) {
          // 考试安排未开放属于正常学期周期状态，保持静默，不提示错误
        } else if (examRes != null) {
          if (_isReloginRequiredError(examRes)) {
            _academicNeedsRelogin = true;
          }
          _academicError ??= _describeAcademicError(examRes);
        }

        if (gradeRes is List<GradeItem>) {
          _grades = gradeRes;
          _isNotEvaluated = false;
          _networkSyncedRevision++;
        } else if (gradeRes is AcademicError &&
            gradeRes.code == ErrorCode.notEvaluated) {
          _isNotEvaluated = true;
          if (existingGrades != null && existingGrades.items.isNotEmpty) {
            _grades = existingGrades.items;
          }
        } else if (gradeRes != null) {
          if (_isReloginRequiredError(gradeRes)) {
            _academicNeedsRelogin = true;
          }
          _academicError ??= _describeAcademicError(gradeRes);
        }

        changeMsg = _diffChangeMessage(
          existingExams: existingExams?.items,
          freshExams: examRes is List<ExamItem> ? examRes : null,
          existingGrades: existingGrades?.items,
          freshGrades: gradeRes is List<GradeItem> ? gradeRes : null,
          hasOldExams: existingExams != null,
          hasOldGrades: existingGrades != null,
          isDebugCleared: isDebugCleared,
        );
      } catch (e) {
        if (!_disposed && seq == _academicLoadSeq) {
          if (_isReloginRequiredError(e)) {
            _academicNeedsRelogin = true;
          }
          _academicError ??= _describeAcademicError(e);
        }
      } finally {
        if (!_disposed && seq == _academicLoadSeq) {
          _academicLoading = false;
          _loadingAcademicTerm = null;
          notifyListeners();
          if (_isNeedLoginReader()) {
            _hints.clearAcademicHint();
          } else if (_academicError != null) {
            // 学业失败统一由页面顶部红底横幅展示，收起进行中气泡避免重复报错。
            _hints.clearAcademicHint();
          } else if (changeMsg != null) {
            _hints.clearAcademicHint();
            _hints.showAcademicUpdateHint(changeMsg);
          } else if (showHint) {
            _hints.showHint(
              '已更新',
              clearAfter: const Duration(milliseconds: 1500),
              scope: HintScope.academic,
            );
          }
        }
      }
    } catch (_) {}
  }

  /// 手动刷新当前学业数据。
  Future<void> refreshAcademicData({bool showHint = true}) => loadAcademicData(
    termId: academicTermId,
    forceRefresh: true,
    showHint: showHint,
  );

  /// 独立静默学业同步线：先读本地缓存兜底并留作对比基准，再并行拉取考试与成绩。
  ///
  /// - 与课表静默线对称：若当前查看的正是目标学期，在学业专属槽 (`HintScope.academic`)
  ///   展示 `更新中... → 已更新 (1.5s)` 或 `更新失败：... (3s)`，且设置 `academicLoading`
  ///   防止切入空态学业页时重复发请求打断在途同步；
  /// - 保持静默重登 (`reportReloginStage: false`)，且不干扰停留在课表页或其他历史学期的 UI；
  /// - 当原有缓存且内容确有变化时，清学业局部提示并发送跨页全局喜报 (`academicUpdateHint`)。
  Future<void> syncQuietly(String termId) {
    if (termId.isEmpty || _disposed) return Future<void>.value();
    if (_activeQuietSyncTerm == termId && _academicSync != null) {
      return _academicSync!;
    }
    if (_academicLoading && _loadingAcademicTerm == termId) {
      return _academicSync ?? Future<void>.value();
    }
    late final Future<void> future;
    future = _runQuietSync(termId);
    _academicSync = future;
    return future;
  }

  Future<void> _runQuietSync(String termId) async {
    final bool drivesUi = academicTermId == termId;
    final int seq = drivesUi ? ++_academicLoadSeq : _academicLoadSeq;
    final int resetEpoch = _resetEpoch;
    _activeQuietSyncTerm = termId;

    bool isStillValid() =>
        !_disposed &&
        resetEpoch == _resetEpoch &&
        !_isNeedLoginReader() &&
        (!drivesUi || seq == _academicLoadSeq);

    bool startedUiLoading = false;
    try {
      if (drivesUi) {
        _loadingAcademicTerm = termId;
        _academicLoading = true;
        startedUiLoading = true;
        notifyListeners();
        _hints.showHint('更新中...', scope: HintScope.academic);
      }

      final existingExamsFuture = _examCache.load(termId);
      final existingGradesFuture = _gradesCache.load(termId);
      final existingExams = await existingExamsFuture;
      final existingGrades = await existingGradesFuture;
      if (!isStillValid()) return;

      // 冷启动先以旧缓存兜底展示（避免空闲缓存恢复与网络静默同步赛跑）。
      final bool restoredFromCache =
          _loadedAcademicTerm != termId &&
          academicTermId == termId &&
          (existingExams != null || existingGrades != null);
      if (restoredFromCache) {
        _exams = existingExams?.items ?? const <ExamItem>[];
        _grades = existingGrades?.items ?? const <GradeItem>[];
        _isNotEvaluated = existingGrades?.isNotEvaluated ?? false;
        _loadedAcademicTerm = termId;
        _academicError = null;
        _academicNeedsRelogin = false;
        notifyListeners();
      }

      final bool isDebugCleared = _academicDataClearedForDebug;
      _academicDataClearedForDebug = false;

      Future<dynamic> safeRun(Future<dynamic> f) async {
        try {
          return await f;
        } catch (e) {
          return e;
        }
      }

      final results = await Future.wait<dynamic>(<Future<dynamic>>[
        safeRun(
          _academicService.fetchExams(
            termId,
            shouldCache: isStillValid,
            reportReloginStage: false,
          ),
        ),
        safeRun(
          _academicService.fetchGrades(
            termId,
            shouldCache: isStillValid,
            reportReloginStage: false,
          ),
        ),
      ]);
      if (!isStillValid()) return;

      final examRes = results[0];
      final gradeRes = results[1];

      List<ExamItem>? freshExams;
      List<GradeItem>? freshGrades;
      String? syncError;
      bool syncNeedsRelogin = false;
      bool captchaCanceled = false;

      if (examRes is List<ExamItem>) {
        freshExams = examRes;
      } else if (examRes is AcademicError &&
          examRes.code == ErrorCode.notOpen) {
        // 考试安排未开放属于正常学期周期状态，保持静默
      } else if (examRes is AcademicError &&
          examRes.code == ErrorCode.captchaRequired) {
        captchaCanceled = true;
      } else if (examRes != null) {
        if (_isReloginRequiredError(examRes)) {
          syncNeedsRelogin = true;
        }
        syncError ??= _describeAcademicError(examRes);
      }

      bool nextIsNotEvaluated = existingGrades?.isNotEvaluated ?? false;
      final bool isNotEvaluatedNow =
          gradeRes is AcademicError && gradeRes.code == ErrorCode.notEvaluated;
      if (gradeRes is List<GradeItem>) {
        freshGrades = gradeRes;
        nextIsNotEvaluated = false;
      } else if (isNotEvaluatedNow) {
        nextIsNotEvaluated = true;
        if (existingGrades != null && existingGrades.items.isNotEmpty) {
          freshGrades = existingGrades.items;
        }
      } else if (gradeRes is AcademicError &&
          gradeRes.code == ErrorCode.captchaRequired) {
        captchaCanceled = true;
      } else if (gradeRes != null) {
        if (_isReloginRequiredError(gradeRes)) {
          syncNeedsRelogin = true;
        }
        syncError ??= _describeAcademicError(gradeRes);
      }

      final bool viewingNow = academicTermId == termId;
      if (viewingNow &&
          (freshExams != null || freshGrades != null || isNotEvaluatedNow)) {
        if (freshExams != null) _exams = freshExams;
        if (freshGrades != null) _grades = freshGrades;
        _isNotEvaluated = nextIsNotEvaluated;
        _loadedAcademicTerm = termId;
        _academicError = null;
        _academicNeedsRelogin = false;
        _networkSyncedRevision++;
      }

      final bool hasAnyDataNow =
          _exams.isNotEmpty || _grades.isNotEmpty || _isNotEvaluated;
      if (viewingNow && syncError != null && !hasAnyDataNow) {
        _academicError = syncError;
        _academicNeedsRelogin = syncNeedsRelogin;
      }

      final changeMsg = _diffChangeMessage(
        existingExams: existingExams?.items,
        freshExams: examRes is List<ExamItem> ? examRes : null,
        existingGrades: existingGrades?.items,
        freshGrades: gradeRes is List<GradeItem> ? gradeRes : null,
        hasOldExams: existingExams != null,
        hasOldGrades: existingGrades != null,
        isDebugCleared: isDebugCleared,
      );

      if (startedUiLoading) {
        _academicLoading = false;
        _loadingAcademicTerm = null;
        startedUiLoading = false;
      }
      if (viewingNow) {
        notifyListeners();
      }

      if (changeMsg != null) {
        if (drivesUi) _hints.clearAcademicHint();
        _hints.showAcademicUpdateHint(changeMsg);
      } else if (drivesUi) {
        if (syncError != null) {
          _hints.showHint(
            '更新失败：$syncError',
            error: true,
            clearAfter: const Duration(seconds: 3),
            scope: HintScope.academic,
          );
        } else if (captchaCanceled) {
          _hints.clearAcademicHint();
        } else {
          _hints.showHint(
            '已更新',
            clearAfter: const Duration(milliseconds: 1500),
            scope: HintScope.academic,
          );
        }
      }
    } catch (_) {
      if (startedUiLoading && isStillValid()) {
        _academicLoading = false;
        _loadingAcademicTerm = null;
        startedUiLoading = false;
        notifyListeners();
        _hints.clearAcademicHint();
      }
    } finally {
      if (_activeQuietSyncTerm == termId) {
        _activeQuietSyncTerm = null;
      }
      if (startedUiLoading && !_disposed && seq == _academicLoadSeq) {
        _academicLoading = false;
        _loadingAcademicTerm = null;
        notifyListeners();
        _hints.clearAcademicHint();
      }
    }
  }

  /// 清除当前学期的学业数据与缓存（调试专用）。
  Future<void> clearDataForDebug() async {
    _exams = const <ExamItem>[];
    _grades = const <GradeItem>[];
    _isNotEvaluated = false;
    _loadedAcademicTerm = '';
    await _examCache.clear();
    await _gradesCache.clear();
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
    _academicTermId = '';
    _loadedAcademicTerm = '';
    _exams = const <ExamItem>[];
    _grades = const <GradeItem>[];
    _isNotEvaluated = false;
    _academicError = null;
    _academicNeedsRelogin = false;
    _academicSync = null;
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
      _academicTermId = termId;
      _loadedAcademicTerm = termId;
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
        !listEquals(existingGrades ?? const <GradeItem>[], freshGrades);

    if (examsChanged && gradesChanged) {
      return '学业数据有更新';
    } else if (examsChanged) {
      return '考试安排有更新';
    } else if (gradesChanged) {
      return '成绩有更新';
    }
    return null;
  }

  static bool _isReloginRequiredError(dynamic err) =>
      err is AcademicError &&
      (err.code == ErrorCode.sessionExpired ||
          err.code == ErrorCode.invalidCredentials);

  /// 归一化学业数据加载错误，与课表页共享 [HintNoticeController.humanizeError] 口径。
  static String _describeAcademicError(dynamic err) {
    if (err is AcademicError) {
      return HintNoticeController.humanizeError(err);
    }
    if (err is TimeoutException) {
      return '网络请求超时，请检查网络后重试';
    }
    if (err is SocketException) {
      return '无法连接教务网，请检查网络或连接校园网后重试';
    }
    final errStr = err.toString();
    if (errStr.contains('SocketException') ||
        errStr.contains('Connection refused') ||
        errStr.contains('Network is unreachable')) {
      return '无法连接教务网，请检查网络或连接校园网后重试';
    }
    if (errStr.contains('TimeoutException') || errStr.contains('timed out')) {
      return '网络请求超时，请检查网络后重试';
    }
    return '学业数据加载失败，请重试';
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

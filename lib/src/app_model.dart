/// 应用状态协调器：纯容器与跨控制器业务编排层（不再继承 [ChangeNotifier]）。
///
/// 各领域状态已完全下沉至专职控制器与细粒度监听源：
/// [routeNotifier]、[hints]、[session]、[scheduleState]（含 `weekNotifier` / `refreshingNotifier`）、
/// [scheduleOverlay]、[academic]（含 `currentTermExamsNotifier`）、
/// [prefs]（含 `prefsNotifier` / `appearanceNotifier` / `showExamsInScheduleNotifier`）、
/// [updateFlow] 与 [diagnostics]。
library;

import 'dart:async';
import 'dart:io' show Directory;

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:zf_academic/zf_academic.dart';

import 'academic_cache.dart';
import 'academic_service.dart';
import 'app_version.dart';
import 'diagnostics/diagnostic_controller.dart';
import 'diagnostics/diagnostic_models.dart';
import 'diagnostics/file_export_gateway.dart';
import 'preferences_repository.dart';
import 'schedule_cache.dart';
import 'schedule_engine/dirty_sync_guard.dart';
import 'schedule_engine/projection_engine.dart';
import 'schedule_engine/schedule_overlay_store.dart';
import 'schedule_engine/sync_reconciler.dart';
import 'schedule_service.dart';
import 'school.dart';
import 'session_repository.dart';
import 'state/academic_controller.dart';
import 'state/auth_session_controller.dart';
import 'state/hint_notice_controller.dart';
import 'state/preferences_controller.dart';
import 'state/schedule_controller.dart';
import 'state/schedule_overlay_controller.dart';
import 'state/term_schedule_controller.dart';
import 'term_schedule_cache.dart';
import 'updater/update_flow_controller.dart';
import 'updater/update_models.dart';
import 'updater/update_service.dart';

export 'state/academic_controller.dart';
export 'state/auth_session_controller.dart';
export 'state/hint_notice_controller.dart' show HintNoticeController, HintScope;
export 'state/preferences_controller.dart';
export 'state/schedule_controller.dart' show ScheduleController, WeekNotifier;
export 'state/schedule_overlay_controller.dart';
export 'state/term_schedule_controller.dart';

enum AppStatus {
  /// 启动中：读快照、试探会话。
  booting,

  /// 需要登录（没有可用会话，或自动重登失败）。
  needLogin,

  /// 手动登录中。
  signingIn,

  /// 等待用户输入验证码。
  needCaptcha,

  /// 正在取课表。
  loading,

  /// 课表就绪。
  ready,

  /// 失败（带文案）。
  failed,
}

class _AppRouteNotifier extends ChangeNotifier {
  void notify() => notifyListeners();
}

class AppModel {
  AppModel({
    ScheduleService? service,
    SessionRepository? repository,
    CredentialStore? credentials,
    Preferences? preferences,
    ScheduleCache? scheduleCache,
    TermScheduleCache? termScheduleCache,
    ScheduleOverlayStore? overlayStore,
    ExamCache? examCache,
    GradesCache? gradesCache,
    AcademicService? academicService,
    UpdateFlowController? updateFlow,
    String? schoolBaseUrl,
    this.supportDirectoryLoader,
    FileExportGateway? fileExportGateway,
  }) : _repositoryReady = repository != null,
       _preferencesReady = preferences != null,
       _cacheReady = scheduleCache != null,
       _termScheduleCacheReady = termScheduleCache != null,
       _overlayStoreReady = overlayStore != null,
       _examCacheReady = examCache != null,
       _gradesCacheReady = gradesCache != null,
       _academicServiceReady = academicService != null,
       hints = HintNoticeController(),
       updateFlow = updateFlow ?? UpdateFlowController() {
    final needsSupportDir =
        !_repositoryReady ||
        !_preferencesReady ||
        !_cacheReady ||
        !_examCacheReady ||
        !_gradesCacheReady;
    diagnostics = DiagnosticController(
      exportDirectoryLoader:
          supportDirectoryLoader ??
          (needsSupportDir ? _loadDefaultDiagnosticExportDirectory : null),
      fileExportGateway:
          fileExportGateway ??
          (needsSupportDir &&
                  supportDirectoryLoader == null &&
                  defaultTargetPlatform == TargetPlatform.android
              ? const MethodChannelFileExportGateway()
              : null),
    );
    prefs = PreferencesController(preferences: preferences, hints: hints);
    session = AuthSessionController(
      prefs: prefs,
      service: service,
      repository: repository,
      credentials: credentials,
      schoolBaseUrl: schoolBaseUrl,
    );
    scheduleOverlay = ScheduleOverlayController(
      store: overlayStore,
      onStorageError: (error) {
        hints.emitStorageNotice(
          error is StateError ? '当前学期尚未就绪，请稍后再试' : '课表本地修改保存失败，请检查存储空间',
        );
      },
    );
    scheduleState = ScheduleController(
      scheduleCache: scheduleCache,
      prefs: prefs,
      overlayController: scheduleOverlay,
    );
    academic = AcademicController(
      service: session.service,
      examCache: examCache ?? LateExamCache(),
      gradesCache: gradesCache ?? LateGradesCache(),
      hints: hints,
      academicService: academicService,
    );
    termSchedule = TermScheduleController(
      service: session.service,
      cache: termScheduleCache ?? LateTermScheduleCache(),
    );

    // 单向数据流协调接线（零控制器间双向闭包依赖）。
    scheduleState.addListener(_syncAcademicFromSchedule);
    academic.currentTermExamsNotifier.addListener(_syncExamsToSchedule);
    academic.fetchedTermsNotifier.addListener(_syncFetchedTermsToSchedule);
    termSchedule.fetchedTermsNotifier.addListener(
      _syncTermScheduleFetchedTermsToSchedule,
    );
    prefs.showExamsInScheduleNotifier.addListener(
      scheduleState.syncExamWeekBound,
    );
    prefs.prefsNotifier.addListener(_syncUpdateProxyFromPrefs);

    session.service.captchaHandler = _handleCaptcha;
    session.service.onStage = _onServiceStage;
    session.service.onDebugEvent = _onServiceDebugEvent;
    this.updateFlow.onDebugEvent = (event, data) {
      final level = event.contains('error') || event.contains('fail')
          ? DiagLevel.error
          : DiagLevel.info;
      diagnostics.record(
        DiagnosticCategory.updater,
        event,
        level: level,
        data: data,
      );
    };
    _syncUpdateProxyFromPrefs();
  }

  final bool _repositoryReady;
  final bool _preferencesReady;
  final bool _cacheReady;
  final bool _termScheduleCacheReady;
  final bool _overlayStoreReady;
  final bool _examCacheReady;
  final bool _gradesCacheReady;
  final bool _academicServiceReady;

  @visibleForTesting
  final Future<Directory> Function()? supportDirectoryLoader;

  /// 全局与页面级提示气泡控制器。
  final HintNoticeController hints;

  /// 应用内更新状态机控制器（所有权统一归属 [AppModel]）。
  final UpdateFlowController updateFlow;

  /// 运行时诊断事件总线与存储体检控制器。
  late final DiagnosticController diagnostics;

  /// 用户偏好与外观防抖控制器。
  late final PreferencesController prefs;

  /// 登录会话、认证世代号与线路控制器。
  late final AuthSessionController session;

  /// 课表与周历控制器。
  late final ScheduleController scheduleState;

  /// 用户课表变更层控制器（放假/调课/补丁/自建课/同步冲突）。
  late final ScheduleOverlayController scheduleOverlay;

  /// 学业考试成绩控制器。
  late final AcademicController academic;

  /// 其他学期课表只读查询控制器。
  late final TermScheduleController termSchedule;

  /// 顶层页面路由监听源：仅在页面切换条件、登录提示、验证码刷新或错误码变化时通知。
  final _AppRouteNotifier _routeNotifier = _AppRouteNotifier();
  ChangeNotifier get routeNotifier => _routeNotifier;

  /// 数据静默同步总调度单飞指针（防弱网或反复切回前台重入）。
  Future<void>? _silentSyncFlight;

  String? _lastSyncedUpdateProxy;
  List<String>? _lastSyncedUpdateBackups;
  String? _lastAuthenticatedAccount;
  bool _disposed = false;

  AppStatus _status = AppStatus.booting;
  AppStatus get status => _status;

  String _message = '';
  String get message => _message;

  String _errorCode = '';
  String get errorCode => _errorCode;

  /// 解析诊断包导出目录：桌面端优先使用系统「下载」目录（子目录 `diagnostics/` 仅清理自身导出文件），
  /// 不可用时回退应用支持目录。
  static Future<Directory> _loadDefaultDiagnosticExportDirectory() async {
    try {
      final downloads = await getDownloadsDirectory();
      if (downloads != null) return downloads;
    } catch (_) {}
    return getApplicationSupportDirectory();
  }

  void _notifyRouteChanged() {
    if (_disposed) return;
    _routeNotifier.notify();
  }

  void _syncAcademicFromSchedule() {
    if (_disposed) return;
    academic.syncScheduleContext(
      termId: scheduleState.termId,
      terms: scheduleState.terms,
    );
    termSchedule.syncScheduleContext(
      schoolBaseUrl: session.schoolBaseUrl,
      currentTermId: scheduleState.termId,
      currentSchedule: scheduleState.schedule,
      terms: scheduleState.terms,
    );
    _syncExamsToSchedule();
  }

  void _syncTermScheduleFetchedTermsToSchedule() {
    if (_disposed) return;
    final terms = termSchedule.fetchedTermsNotifier.value;
    if (terms != null) {
      scheduleState.setTerms(terms, notify: false);
    }
  }

  void _syncExamsToSchedule() {
    if (_disposed) return;
    scheduleState.setCurrentTermExams(
      academic.currentTermExamsTermId,
      academic.currentTermExams,
    );
  }

  void _syncFetchedTermsToSchedule() {
    if (_disposed) return;
    final terms = academic.fetchedTermsNotifier.value;
    if (terms != null) {
      scheduleState.setTerms(terms, notify: false);
    }
  }

  void _syncUpdateProxyFromPrefs() {
    if (_disposed) return;
    final selected = prefs.selectedUpdateProxy;
    final backups = prefs.allUpdateProxies;
    if (_lastSyncedUpdateProxy == selected &&
        _lastSyncedUpdateBackups != null &&
        listEquals(_lastSyncedUpdateBackups, backups)) {
      return;
    }
    _lastSyncedUpdateProxy = selected;
    _lastSyncedUpdateBackups = List<String>.unmodifiable(backups);
    updateFlow.updateProxySelection(
      selectedProxy: selected,
      backupProxies: backups,
    );
  }

  // ---------------------------------------------------------------------------
  // 跨控制器派生状态与组合动作
  // ---------------------------------------------------------------------------

  /// 全局错误弹窗是否提供「重试 / 重新登录」动作（无课表或网页统一认证不支持重试）。
  bool get canRetryError =>
      scheduleState.schedule != null &&
      _errorCode != ErrorCode.webLoginRequired.wire;

  /// 当前全局错误是否属于无法自动恢复的认证失败（熔断 / 会话失效 / 密码错误），
  /// 应引导用户点击「重新登录」跳转登录页，而非无意义重复请求。
  bool get needsReloginError =>
      !session.hasPendingSchoolSwitch &&
      (_errorCode == ErrorCode.sessionExpired.wire ||
          _errorCode == ErrorCode.invalidCredentials.wire);

  /// 当前是否已登录（含内存会话有效、本地已有课表或内存持有 Cookie）。
  bool get signedIn =>
      session.service.sessionInfo?.authenticated == true ||
      scheduleState.schedule != null ||
      session.service.hasCookies;

  /// 顶层全局弹窗（加载/报错/系统全局提示/学业跨页喜报）是否处于活跃态。
  bool get isGlobalPopupActive {
    return hints.isGlobalPopupActive(
      isStatusBusyOrFailed:
          _status == AppStatus.failed ||
          _status == AppStatus.signingIn ||
          _status == AppStatus.loading ||
          _status == AppStatus.booting,
    );
  }

  /// 当前可选教务线路列表（含当前线路与已保存列表去重合并）。
  List<String> get schools {
    return prefs.schoolsWithCurrent(session.schoolBaseUrl);
  }

  /// 是否展示课表底部实践/其他备注区（开关打开且当前课表存在备注）。
  bool get showScheduleRemarksSection =>
      prefs.showScheduleRemarks && scheduleState.scheduleRemarks.isNotEmpty;

  /// 手动检查新版本（注入当前版本号与最新代理配置）。
  Future<UpdateCheckResult> checkForUpdates() {
    return updateFlow.checkForUpdates(
      currentVersion: appVersion,
      selectedProxy: prefs.selectedUpdateProxy,
      backupProxies: prefs.allUpdateProxies,
    );
  }

  /// 应用启动后静默检查一次新版本（结合偏好开关、代理列表与版本号协调 [updateFlow]）。
  void checkAutoUpdate({
    required void Function(UpdateCheckResult result) onHasUpdate,
    UpdateService? updateService,
    Duration initialDelay = const Duration(seconds: 1),
  }) {
    updateFlow.checkAutoUpdate(
      isEnabled: () => prefs.autoCheckUpdate,
      currentVersion: appVersion,
      selectedProxy: () => prefs.selectedUpdateProxy,
      backupProxies: () => prefs.allUpdateProxies,
      onHasUpdate: onHasUpdate,
      updateService: updateService,
      initialDelay: initialDelay,
    );
  }

  // ---------------------------------------------------------------------------
  // 启动编排
  // ---------------------------------------------------------------------------

  Future<void> boot() async {
    _setStatus(AppStatus.booting);
    try {
      final needsSupportDir =
          !_repositoryReady ||
          !_preferencesReady ||
          !_cacheReady ||
          !_examCacheReady ||
          !_gradesCacheReady ||
          ((!_overlayStoreReady || !_termScheduleCacheReady) &&
              supportDirectoryLoader != null);
      final supportDir = needsSupportDir
          ? await (supportDirectoryLoader ?? getApplicationSupportDirectory)()
          : null;
      if (_disposed) return;

      // 先立刻启动 Preferences 读盘（唯一在 open() 内做磁盘 I/O 的组件）。
      final preferencesFuture = _preferencesReady
          ? null
          : Preferences.open(directory: supportDir);

      // 其余仓储在给定 supportDir 时均为纯内存句柄构造，零磁盘等待，
      // 立即绑定后即可与 Preferences 真正三路并行读取磁盘文件。
      final sessionFuture = _repositoryReady
          ? null
          : FileSessionRepository.open(directory: supportDir);
      final cacheFuture = _cacheReady
          ? null
          : FileScheduleCache.open(directory: supportDir);
      final termScheduleCacheFuture =
          _termScheduleCacheReady || !needsSupportDir
          ? null
          : FileTermScheduleCache.open(directory: supportDir);
      final overlayStoreFuture = _overlayStoreReady || !needsSupportDir
          ? null
          : FileScheduleOverlayStore.open(directory: supportDir);
      final examCacheFuture = _examCacheReady
          ? null
          : FileExamCache.open(directory: supportDir);
      final gradesCacheFuture = _gradesCacheReady
          ? null
          : FileGradesCache.open(directory: supportDir);

      if (sessionFuture != null) session.rebindRepository(await sessionFuture);
      if (cacheFuture != null) scheduleState.rebindCache(await cacheFuture);
      if (termScheduleCacheFuture != null) {
        termSchedule.rebindCache(await termScheduleCacheFuture);
      }
      if (overlayStoreFuture != null) {
        scheduleOverlay.rebindStore(await overlayStoreFuture);
      }
      final loadedExamCache = examCacheFuture == null
          ? null
          : await examCacheFuture;
      final loadedGradesCache = gradesCacheFuture == null
          ? null
          : await gradesCacheFuture;
      if (!_academicServiceReady ||
          loadedExamCache != null ||
          loadedGradesCache != null) {
        academic.rebindCaches(
          examCache: loadedExamCache,
          gradesCache: loadedGradesCache,
          academicService: _academicServiceReady
              ? academic.academicService
              : null,
        );
      }

      // 与 Preferences.open 真正并行读 Cookie 快照与课表缓存，消除串行瀑布。
      final rawSnapshotFuture = session.service.cookieStorage.load();
      final cachedFuture = scheduleState.scheduleCache.load();

      if (preferencesFuture != null) {
        prefs.rebindOpened(await preferencesFuture);
      } else {
        prefs.markLoaded();
      }
      if (_disposed) return;
      _syncUpdateProxyFromPrefs();
      scheduleState.markLastSeenToday();

      session.restoreSavedSchoolIfNeeded();
      session.restoreAccount();

      final rawSnapshot = await rawSnapshotFuture;
      final cached = await cachedFuture;
      if (_disposed) return;

      final snapshot = await session.service.bootstrap(
        preloadedSnapshot: rawSnapshot,
        hasPreloadedSnapshot: true,
      );
      if (_disposed) return;

      if (cached != null && sameSchool(cached.baseUrl, session.schoolBaseUrl)) {
        final bootEpoch = session.authEpoch;
        final bool dueForSilentSync =
            prefs.autoRefresh &&
            scheduleState.shouldSilentRefresh(cached.fetchedAt);
        bool willSilentSync = snapshot != null && dueForSilentSync;
        final bool needCredentialCheck = !willSilentSync && dueForSilentSync;

        // 命中本地缓存后并行恢复课表、调课覆盖与离线学业考试缓存，一次性进入 ready，
        // 避免首帧出图后再异步触发考试通知导致课表页二次整页重建。
        await _restoreCachedSchedule(cached);
        if (_disposed || bootEpoch != session.authEpoch) return;

        if (supportDir != null) {
          unawaited(diagnostics.bindDirectory(supportDir));
        }

        if (needCredentialCheck) {
          final saved = await session.service.readSavedCredentials(
            username: session.username,
          );
          if (_disposed || bootEpoch != session.authEpoch) return;
          if (saved != null) {
            if (session.username.isEmpty) {
              session.username = saved.username;
              if (_lastAuthenticatedAccount == null &&
                  saved.username.isNotEmpty) {
                _lastAuthenticatedAccount = saved.username;
              }
              if (scheduleState.termId.isNotEmpty) {
                unawaited(
                  _syncOverlayBucket(
                    scheduleState.termId,
                    preserveIfModified: true,
                  ),
                );
              }
            }
            willSilentSync = true;
          }
        }

        diagnostics.record(
          DiagnosticCategory.app,
          'boot:cache-hit',
          data: <String, Object?>{
            'termId': cached.schedule.termId,
            'willSilentSync': willSilentSync,
            'hasCookies': snapshot != null,
          },
        );
        if (snapshot != null &&
            (session.studentName.isEmpty || session.studentId.isEmpty)) {
          unawaited(_syncIdentityAndOverlayQuietly());
        }
        if (willSilentSync) {
          unawaited(syncSilently());
        }
        return;
      }

      if (supportDir != null) {
        unawaited(diagnostics.bindDirectory(supportDir));
      }

      if (snapshot == null) {
        final saved = await session.service.readSavedCredentials(
          username: session.username,
        );
        if (_disposed) return;
        if (saved != null) {
          session.username = saved.username;
        } else {
          _setStatus(AppStatus.needLogin);
          return;
        }
      }
      await _loadSchedule();
    } catch (error) {
      _fail(error);
    }
  }

  Future<void> _restoreCachedSchedule(CachedSchedule cached) async {
    final restoredAccount = session.studentId.isNotEmpty
        ? session.studentId
        : session.username;
    if (restoredAccount.isNotEmpty) {
      _lastAuthenticatedAccount = restoredAccount;
    }
    final termId = cached.schedule.termId;
    await scheduleState.runOverlayBatch(
      () async {
        scheduleState.applyCachedSchedule(cached, notify: false);
        academic.syncScheduleContext(
          termId: termId,
          terms: scheduleState.terms,
        );
        await Future.wait<void>(<Future<void>>[
          _syncOverlayBucket(termId),
          if (termId.isNotEmpty)
            academic.restoreCachedData(termId, includeGrades: false),
        ]);
      },
      shouldCommit: () => !_disposed,
      resetToTodayOnCommit: true,
    );
    if (_disposed) return;
    _setStatus(AppStatus.ready);
    if (termId.isNotEmpty) {
      unawaited(academic.restoreCachedGrades(termId));
    }
  }

  Future<void> _syncIdentityAndOverlayQuietly() async {
    final epoch = session.authEpoch;
    final keyBefore = session.accountKey();
    await session.syncIdentityQuietly();
    if (_disposed || epoch != session.authEpoch) return;
    if (_lastAuthenticatedAccount == null) {
      final resolvedAccount = session.studentId.isNotEmpty
          ? session.studentId
          : session.username;
      if (resolvedAccount.isNotEmpty) {
        _lastAuthenticatedAccount = resolvedAccount;
      }
    }
    final termId = scheduleState.termId;
    final keyAfter = session.accountKey();
    if (termId.isNotEmpty &&
        keyBefore.endsWith('|') &&
        !keyAfter.endsWith('|') &&
        scheduleOverlay.overlay.totalModificationCount == 0) {
      await _syncOverlayBucket(termId, preserveIfModified: true);
    }
  }

  Future<void> _syncOverlayBucket(
    String termId, {
    bool preserveIfModified = false,
  }) async {
    if (termId.isEmpty || _disposed) return;
    await scheduleOverlay.activateBucket(
      accountKey: session.accountKey(),
      termId: termId,
      preserveIfModified: preserveIfModified,
    );
    if (_disposed) return;
    // 一次性迁移旧 Preferences.legacyReschedules 到新分桶变更层，迁完清空旧列表避免重复生效。
    final legacy = prefs.legacyReschedules;
    final termStart = scheduleState.termStart;
    if (legacy.isNotEmpty && termStart != null) {
      final migrated = migrateLegacyReschedules(
        legacyRules: legacy,
        termStart: termStart,
      );
      final imported = await scheduleOverlay.importMigratedDayOverrides(
        migrated,
      );
      if (imported) {
        await prefs.clearLegacyReschedules();
      }
    }
  }

  // ---------------------------------------------------------------------------
  // 课表与学业静默同步编排
  // ---------------------------------------------------------------------------

  /// 独立的数据静默同步总调度：
  /// 1. 单飞防重入；
  /// 2. 真正并行同时拉起「课表静默线」与「学业静默线（先用本地已知学期直接开跑）」；
  /// 3. 双线失败互不连累；课表返回若检测到跨到新学期，自动通知学业线按新学期补跑一次。
  Future<void> syncSilently() {
    if (_disposed) return Future<void>.value();
    final existing = _silentSyncFlight;
    if (existing != null) return existing;
    final task = _runSilentSync();
    _silentSyncFlight = task;
    return task.whenComplete(() {
      if (_silentSyncFlight == task) _silentSyncFlight = null;
    });
  }

  Future<void> _runSilentSync() async {
    final epoch = session.authEpoch;
    final initialTermId = scheduleState.termId;

    if (initialTermId.isNotEmpty) {
      unawaited(academic.syncQuietly(initialTermId));
    }

    final scheduleSucceeded = await _loadSchedule(
      background: true,
      silentAutoSync: true,
    );
    if (_disposed ||
        !scheduleSucceeded ||
        epoch != session.authEpoch ||
        _status == AppStatus.needLogin) {
      return;
    }

    final fetchedTermId = scheduleState.termId;
    if (fetchedTermId.isNotEmpty && fetchedTermId != initialTermId) {
      academic.followScheduleTermIfMatched(initialTermId);
      unawaited(academic.syncQuietly(fetchedTermId));
    }
  }

  Future<void> refresh() =>
      _loadSchedule(background: true, silentAutoSync: false);

  /// 统一将已获取的教务课表合入主课表、学业上下文与变更层（供正常同步与脏同步强应用共用）。
  Future<({bool committed, SyncReconcileResult? reconcile})>
  _commitFetchedSchedule({
    required Schedule fetched,
    required Schedule? previous,
    required bool resetToToday,
    required bool Function() isStillValid,
    bool resetToTodayOnCommit = false,
  }) async {
    SyncReconcileResult? reconcile;
    var committed = false;
    await scheduleState.runOverlayBatch(
      () async {
        scheduleState.clearBlockedSync(notify: false);
        scheduleState.applyFetchedSchedule(
          fetched,
          baseUrl: session.schoolBaseUrl,
          resetToTodayIfNeeded: resetToToday,
          notify: false,
        );
        academic.syncScheduleContext(
          termId: fetched.termId,
          terms: scheduleState.terms,
        );
        await _syncOverlayBucket(fetched.termId);
        if (!isStillValid()) return;
        reconcile = await scheduleOverlay.reconcileSync(
          previous: previous,
          fetched: fetched,
          maxWeek: scheduleState.maxWeek,
        );
        if (!isStillValid()) return;
        committed = true;
      },
      shouldCommit: () => committed && isStillValid(),
      resetToTodayOnCommit: resetToTodayOnCommit,
    );
    return (committed: committed && isStillValid(), reconcile: reconcile);
  }

  /// 用户在脏同步熔断后显式确认「强制应用本次同步」。
  Future<void> applyBlockedSync() async {
    final blocked = scheduleState.blockedSyncSchedule;
    if (_disposed || blocked == null) return;
    final epoch = session.authEpoch;
    final resetToToday = scheduleState.termId != blocked.termId;
    final result = await _commitFetchedSchedule(
      fetched: blocked,
      previous: scheduleState.schedule,
      resetToToday: resetToToday,
      resetToTodayOnCommit: resetToToday,
      isStillValid: () => !_disposed && epoch == session.authEpoch,
    );
    if (!result.committed) return;
    hints.showHint(
      '已强制应用教务课表',
      clearAfter: const Duration(milliseconds: 1800),
      scope: HintScope.schedule,
    );
  }

  Future<bool> _loadSchedule({
    String? termId,
    bool background = false,
    bool silentAutoSync = false,
    bool forceForeground = false,
    bool skipDirtySyncCheck = false,
    bool showUpdatedHint = false,
  }) async {
    if (_disposed) return false;
    final hasData = scheduleState.schedule != null;
    final bool foreground =
        forceForeground ||
        (!background &&
            (!hasData ||
                _status == AppStatus.loading ||
                _status == AppStatus.failed ||
                _status == AppStatus.signingIn ||
                _status == AppStatus.needCaptcha));
    final silent = !foreground;

    scheduleState.setRefreshing(true);
    if (silent) {
      hints.showHint('更新中...', scope: HintScope.schedule);
    } else {
      final loadingText = hasData ? '更新中...' : '获取中...';
      _setStatus(AppStatus.loading, message: loadingText);
      hints.showHint(loadingText, scope: HintScope.schedule);
    }

    final epoch = session.authEpoch;
    final loadFuture = session.service.getSchedule(termId: termId);
    scheduleState.scheduleLoad = loadFuture;
    try {
      final fetched = await loadFuture;
      if (_disposed ||
          epoch != session.authEpoch ||
          scheduleState.scheduleLoad != loadFuture) {
        return false;
      }
      session.clearReloginCaptchaFlags();
      session.setCaptcha(null);
      final prevSchedule = skipDirtySyncCheck ? null : scheduleState.schedule;
      final guard = evaluateDirtySync(previous: prevSchedule, fetched: fetched);
      if (!guard.allowed) {
        scheduleState.setBlockedSync(guard, fetched);
        scheduleState.setRefreshing(false);
        _setStatus(AppStatus.ready);
        hints.showHint(
          guard.reason,
          error: true,
          clearAfter: const Duration(seconds: 4),
          scope: HintScope.schedule,
        );
        return true;
      }

      final resetToToday = !hasData || scheduleState.termId != fetched.termId;
      final commitResult = await _commitFetchedSchedule(
        fetched: fetched,
        previous: prevSchedule,
        resetToToday: resetToToday,
        resetToTodayOnCommit: resetToToday,
        isStillValid: () =>
            !_disposed &&
            epoch == session.authEpoch &&
            scheduleState.scheduleLoad == loadFuture,
      );
      if (!commitResult.committed) {
        return false;
      }
      final reconcile = commitResult.reconcile;

      scheduleState.setRefreshing(false);
      _setStatus(AppStatus.ready);
      final syncSummary = summarizeScheduleSyncChanges(
        previous: prevSchedule,
        fetched: fetched,
        reconcile: reconcile,
      );
      if (syncSummary != null) {
        hints.showHint(
          syncSummary.title,
          details: syncSummary.details,
          error: syncSummary.isConflict,
          clearAfter: syncSummary.suggestedDuration,
          scope: HintScope.schedule,
        );
      } else if (silent || hasData || showUpdatedHint) {
        hints.showHint(
          '已更新',
          clearAfter: const Duration(milliseconds: 1500),
          scope: HintScope.schedule,
        );
      } else {
        hints.clearScheduleHint();
      }
      final cachedTerms = session.service.lastTerms;
      if (cachedTerms != null && cachedTerms.items.isNotEmpty) {
        scheduleState.setTerms(cachedTerms);
      } else {
        unawaited(_loadTermsQuietly());
      }
      unawaited(_syncIdentityAndOverlayQuietly());
      return true;
    } on AcademicError catch (error) {
      if (_disposed || scheduleState.scheduleLoad != loadFuture) return false;
      final canceledFromSilent =
          session.silentSyncCaptchaCanceled &&
          error.code == ErrorCode.captchaRequired &&
          _status == AppStatus.ready;
      session.clearReloginCaptchaFlags();
      session.setCaptcha(null);
      scheduleState.setRefreshing(false);
      if (_status == AppStatus.needLogin) {
        hints.clearScheduleHint();
        return false;
      }
      if (canceledFromSilent) {
        return false;
      }
      final bool isAuthRecoveryFailure = HintNoticeController.isReloginRequired(
        error,
      );
      if (!silent ||
          _status == AppStatus.signingIn ||
          _status == AppStatus.needCaptcha ||
          (isAuthRecoveryFailure && !silentAutoSync)) {
        _fail(error);
      } else {
        hints.showHint(
          '更新失败：${HintNoticeController.humanizeError(error)}',
          error: true,
          clearAfter: const Duration(seconds: 3),
          scope: HintScope.schedule,
        );
      }
      return false;
    } catch (error) {
      if (_disposed || scheduleState.scheduleLoad != loadFuture) return false;
      session.clearReloginCaptchaFlags();
      session.setCaptcha(null);
      scheduleState.setRefreshing(false);
      if (_status == AppStatus.needLogin) {
        hints.clearScheduleHint();
        return false;
      }
      if (!silent ||
          _status == AppStatus.signingIn ||
          _status == AppStatus.needCaptcha) {
        _fail(error);
      } else {
        hints.showHint(
          '更新失败：${HintNoticeController.describeError(error)}',
          error: true,
          clearAfter: const Duration(seconds: 3),
          scope: HintScope.schedule,
        );
      }
      return false;
    } finally {
      if (scheduleState.scheduleLoad == loadFuture) {
        scheduleState.scheduleLoad = null;
      }
    }
  }

  Future<void> _loadTermsQuietly() async {
    final epoch = session.authEpoch;
    try {
      final fetched = await session.service.fetchTerms();
      if (_disposed || epoch != session.authEpoch) return;
      scheduleState.setTerms(fetched);
    } catch (_) {}
  }

  // ---------------------------------------------------------------------------
  // 回到前台生命周期
  // ---------------------------------------------------------------------------

  Future<void> onAppShown() async {
    if (_disposed) return;
    if (scheduleState.syncCalendarDay()) {
      academic.notifyDayChanged();
    }
    if (_silentSyncFlight == null && scheduleState.shouldRefreshWhenShown) {
      await syncSilently();
    }
  }

  // ---------------------------------------------------------------------------
  // 登录、验证码、切线路、退出
  // ---------------------------------------------------------------------------

  /// 中断当前进行中的登录、验证码与课表刷新上下文，防止新旧会话回调互串。
  void _resetAuthFlight({bool resetSchoolSwitch = true}) {
    session.resetAuthFlight(resetSchoolSwitch: resetSchoolSwitch);
    scheduleState.scheduleLoad = null;
    scheduleState.setRefreshing(false);
  }

  Future<void> signIn(String username, String password) async {
    _resetAuthFlight();
    final epoch = session.authEpoch;
    session.username = username;
    _setStatus(AppStatus.signingIn);
    hints.showHint('登录中...');
    try {
      final state = await session.service.signIn(
        username,
        password,
        remember: true,
      );
      if (_disposed || epoch != session.authEpoch) return;
      await _afterAuth(state);
    } on AcademicError catch (error) {
      if (_disposed || epoch != session.authEpoch) return;
      _fail(error);
    } catch (error) {
      if (_disposed || epoch != session.authEpoch) return;
      _fail(error);
    }
  }

  Future<void> submitCaptcha(String code) async {
    if (session.captcha == null) return;
    if (session.hasPendingReloginCaptcha) {
      final epoch = session.authEpoch;
      final pending = scheduleState.scheduleLoad;
      final reloginFlight = session.service.reloginFlight;
      session.completePendingCaptcha(code);
      _setStatus(AppStatus.signingIn);
      if (pending != null) {
        try {
          await pending;
        } catch (_) {
          // 课表加载中的重登结果与收尾由 _loadSchedule 统一处理，避免重复应用与通知。
        }
        return;
      }

      if (reloginFlight != null) {
        try {
          await reloginFlight;
          if (_disposed || epoch != session.authEpoch) return;
          session.clearReloginCaptchaFlags();
          session.setCaptcha(null);
          if (_status == AppStatus.signingIn) {
            _setStatus(
              scheduleState.schedule != null
                  ? AppStatus.ready
                  : AppStatus.needLogin,
            );
          }
          unawaited(session.syncIdentityQuietly());
        } on AcademicError catch (error) {
          if (_disposed || epoch != session.authEpoch) return;
          session.clearReloginCaptchaFlags();
          session.setCaptcha(null);
          hints.clearGlobalHint();
          if (scheduleState.scheduleLoad == null) {
            scheduleState.setRefreshing(false);
          }
          if (_status != AppStatus.needLogin) {
            _fail(error);
          }
        } catch (error) {
          if (_disposed || epoch != session.authEpoch) return;
          session.clearReloginCaptchaFlags();
          session.setCaptcha(null);
          hints.clearGlobalHint();
          if (scheduleState.scheduleLoad == null) {
            scheduleState.setRefreshing(false);
          }
          if (_status != AppStatus.needLogin) {
            _fail(error);
          }
        }
      } else {
        session.clearReloginCaptchaFlags();
        session.setCaptcha(null);
        if (scheduleState.scheduleLoad == null) {
          scheduleState.setRefreshing(false);
        }
        if (_status == AppStatus.signingIn) {
          _setStatus(
            scheduleState.schedule != null
                ? AppStatus.ready
                : AppStatus.needLogin,
          );
        }
      }
      return;
    }

    final switchedSchool = session.captchaSchoolSwitch != null;
    final epoch = session.authEpoch;
    _setStatus(AppStatus.signingIn);
    try {
      final state = await session.service.submitCaptcha(code);
      if (_disposed || epoch != session.authEpoch) return;
      await _afterAuth(state, switchedSchool: switchedSchool);
    } on AcademicError catch (error) {
      if (_disposed || epoch != session.authEpoch) return;
      _handleManualCaptchaError(error);
    } catch (error) {
      if (_disposed || epoch != session.authEpoch) return;
      _handleManualCaptchaError(error);
    }
  }

  void _handleManualCaptchaError(Object error) {
    final captchaSwitch = session.takeCaptchaSchoolSwitch();
    if (captchaSwitch != null) {
      session.setCaptcha(null);
      session.rollbackSchool(
        captchaSwitch.previousBase,
        account: captchaSwitch.account,
        cookies: captchaSwitch.previousCookies,
      );
      session.setPendingSchoolSwitchUrl(captchaSwitch.targetBase);
      if (error is AcademicError) {
        _setStatus(
          AppStatus.failed,
          message: '切换失败：${HintNoticeController.humanizeError(error)}（仍停留在原线路）',
          code: error.code.wire,
        );
        return;
      }
      _fail(error, keepPendingSchoolSwitch: true);
      return;
    }
    _fail(error);
  }

  Future<void> _afterAuth(
    AuthState state, {
    bool switchedSchool = false,
  }) async {
    // 摘掉 signIn() 自己挂起的「登录中…」系统全局气泡。
    hints.clearGlobalHint();
    switch (state) {
      case AuthenticatedState():
        final epoch = session.authEpoch;
        session.setPendingSchoolSwitchUrl(null);
        session.setCaptchaSchoolSwitch(null);
        session.setCaptcha(null);
        final nextAccount = state.studentId.isNotEmpty
            ? state.studentId
            : session.username;
        final prevAccount = _lastAuthenticatedAccount;
        final accountChanged =
            prevAccount != null &&
            prevAccount.isNotEmpty &&
            nextAccount.isNotEmpty &&
            prevAccount != nextAccount;
        final shouldResetContext = switchedSchool || accountChanged;
        final hadScheduleBeforeReset = scheduleState.schedule != null;
        if (shouldResetContext) {
          academic.resetOnSignOut();
          termSchedule.clearForSchoolReset();
          scheduleState.clearForSchoolReset();
          scheduleOverlay.resetMemoryOnly();
          session.setIdentity(
            studentId: state.studentId,
            studentName: state.studentName,
          );
        } else {
          if (state.studentName.isNotEmpty) {
            session.setIdentity(studentName: state.studentName);
          }
          if (state.studentId.isNotEmpty) {
            session.setIdentity(studentId: state.studentId);
          }
        }
        if (nextAccount.isNotEmpty) {
          _lastAuthenticatedAccount = nextAccount;
        }
        await prefs.raw.setCurrentSchool(session.schoolBaseUrl);
        if (_disposed || epoch != session.authEpoch) return;
        await session.rememberIdentity(
          studentId: session.studentId.isNotEmpty
              ? session.studentId
              : session.username,
          studentName: session.studentName,
        );
        if (_disposed || epoch != session.authEpoch) return;
        await _loadSchedule(
          forceForeground: true,
          skipDirtySyncCheck: shouldResetContext,
          showUpdatedHint: switchedSchool && hadScheduleBeforeReset,
        );
      case CaptchaState():
        session.setCaptcha(state);
        _setStatus(AppStatus.needCaptcha, message: '请输入验证码');
      case WebLoginState():
        session.setPendingSchoolSwitchUrl(null);
        final captchaSwitch = session.takeCaptchaSchoolSwitch();
        if (captchaSwitch != null) {
          session.rollbackSchool(
            captchaSwitch.previousBase,
            account: captchaSwitch.account,
            cookies: captchaSwitch.previousCookies,
          );
          _setStatus(
            AppStatus.failed,
            message: '切换失败：教务系统要求先完成网页统一认证，暂不支持自动登录（仍停留在原线路）',
            code: ErrorCode.webLoginRequired.wire,
          );
        } else {
          _setStatus(
            AppStatus.failed,
            message: '教务系统要求先完成网页统一认证，暂不支持自动登录',
            code: ErrorCode.webLoginRequired.wire,
          );
        }
    }
  }

  Future<void> refreshCaptcha() async {
    final epoch = session.authEpoch;
    try {
      final updated = await session.refreshCaptcha();
      if (updated && !_disposed && epoch == session.authEpoch) {
        _notifyRouteChanged();
      }
    } on AcademicError catch (error) {
      if (_disposed || epoch != session.authEpoch) return;
      _fail(error);
    }
  }

  void cancelCaptcha() {
    final captchaSwitch = session.takeCaptchaSchoolSwitch();
    final fromSilentSync = session.reloginCaptchaFromSilentSync;
    session.reloginCaptchaFromSilentSync = false;
    if (fromSilentSync && scheduleState.schedule != null) {
      session.silentSyncCaptchaCanceled = true;
    }
    session.cancelCaptcha(
      onCanceled: () {
        hints.clearGlobalHint();
        hints.clearScheduleHint();
        scheduleState.setRefreshing(false);
        if (captchaSwitch != null) {
          session.rollbackSchool(
            captchaSwitch.previousBase,
            account: captchaSwitch.account,
            cookies: captchaSwitch.previousCookies,
          );
          if (scheduleState.schedule != null) {
            _setStatus(AppStatus.ready);
            return;
          }
        }
        if (fromSilentSync && scheduleState.schedule != null) {
          _setStatus(AppStatus.ready);
          hints.showHint(
            '已取消自动登录',
            clearAfter: const Duration(seconds: 3),
            scope: HintScope.schedule,
          );
          return;
        }
        hints.clearHint();
        _setStatus(AppStatus.needLogin, message: '已取消登录');
      },
    );
  }

  Future<void> changeSchool(String baseUrl, {bool relogin = true}) async {
    if (sameSchool(session.schoolBaseUrl, baseUrl)) return;
    if (relogin && session.schoolSwitchInFlight) return;

    final String account = session.username;

    if (!relogin) {
      _resetAuthFlight();
      session.switchSchoolTarget(baseUrl);
      scheduleState.clearForSchoolReset();
      scheduleOverlay.resetMemoryOnly();
      academic.resetOnSignOut();
      termSchedule.clearForSchoolReset();
      hints.clearGlobalHint();
      hints.clearScheduleHint();
      unawaited(prefs.raw.setCurrentSchool(baseUrl));
      session.resetIdentityFields();
      session.restoreAccount();
      prefs.notifyPrefs();
      _setStatus(AppStatus.needLogin);
      return;
    }

    final switchToken = session.beginSchoolSwitch();
    if (switchToken == null) return;
    final String previousBase = session.schoolBaseUrl;
    final CookieStoreSnapshot? previousCookies = session.service
        .exportCurrentCookies();

    try {
      final Credentials? saved = account.isEmpty
          ? null
          : await session.service.readSavedCredentials(username: account);
      if (_disposed || switchToken != session.schoolSwitchSeq) return;
      if (saved == null || saved.password.isEmpty || saved.username.isEmpty) {
        session.setPendingSchoolSwitchUrl(null);
        hints.showHint('切换失败：本机没有找到已保存的密码。请在「设置 → 账号」重新登录一次再切换', error: true);
        return;
      }

      session.setPendingSchoolSwitchUrl(null);
      session.setCaptchaSchoolSwitch(null);
      _resetAuthFlight(resetSchoolSwitch: false);
      final int epoch = session.authEpoch;
      hints.clearGlobalHint();
      hints.clearScheduleHint();
      _setStatus(
        AppStatus.loading,
        message: '正在切换到「${schoolLabel(baseUrl)}」...',
      );
      session.switchSchoolTarget(baseUrl);
      session.username = account;
      prefs.notifyPrefs();

      try {
        final AuthState state = await session.service.signIn(
          account,
          saved.password,
          remember: true,
        );
        if (_disposed || epoch != session.authEpoch) return;
        if (state is WebLoginState) {
          session.rollbackSchool(
            previousBase,
            account: account,
            cookies: previousCookies,
          );
          session.setPendingSchoolSwitchUrl(null);
          _setStatus(
            AppStatus.failed,
            message: '切换失败：教务系统要求先完成网页统一认证，暂不支持自动登录（仍停留在原线路）',
            code: ErrorCode.webLoginRequired.wire,
          );
          return;
        }
        if (state is CaptchaState) {
          session.setCaptchaSchoolSwitch((
            previousBase: previousBase,
            targetBase: baseUrl,
            account: account,
            previousCookies: previousCookies,
          ));
          await _afterAuth(state);
          return;
        }
        await _afterAuth(state, switchedSchool: true);
      } on AcademicError catch (error) {
        if (_disposed || epoch != session.authEpoch) return;
        session.rollbackSchool(
          previousBase,
          account: account,
          cookies: previousCookies,
        );
        session.setPendingSchoolSwitchUrl(baseUrl);
        _setStatus(
          AppStatus.failed,
          message: '切换失败：${HintNoticeController.humanizeError(error)}（仍停留在原线路）',
          code: error.code.wire,
        );
      } catch (error) {
        if (_disposed || epoch != session.authEpoch) return;
        session.rollbackSchool(
          previousBase,
          account: account,
          cookies: previousCookies,
        );
        session.setPendingSchoolSwitchUrl(baseUrl);
        _fail(error, keepPendingSchoolSwitch: true);
      }
    } finally {
      session.endSchoolSwitch(switchToken);
    }
  }

  Future<void> changePassword(String newPassword) async {
    final epoch = session.authEpoch;
    final account = session.resolveAccountForPasswordChange();
    if (account.isEmpty) {
      throw AcademicError(ErrorCode.validationFailed, '还不知道账号，请先退出后重新登录一次');
    }
    final state = await session.service.signIn(
      account,
      newPassword,
      remember: true,
      restoreSessionOnFailure: true,
    );
    if (_disposed || epoch != session.authEpoch) return;
    if (state is CaptchaState) {
      throw AcademicError(
        ErrorCode.captchaRequired,
        '这所学校登录需要验证码，请退出登录后用验证码登录',
      );
    }
    if (state is! AuthenticatedState) {
      throw AcademicError(ErrorCode.sessionExpired, '新密码没有通过验证');
    }
    session.username = account;
    if (state.studentName.isNotEmpty) {
      session.setIdentity(studentName: state.studentName);
    }
    if (state.studentId.isNotEmpty) {
      session.setIdentity(studentId: state.studentId);
    }
    unawaited(
      session.rememberIdentity(
        studentId: session.studentId.isNotEmpty ? session.studentId : account,
        studentName: session.studentName,
      ),
    );
    prefs.notifyPrefs();
    await _loadSchedule(background: true);
  }

  /// 重试当前失败的全局操作：优先重试失败的切校，其次不可恢复认证失败跳转登录，其余前台重拉课表。
  Future<void> retry() async {
    if (_disposed ||
        session.schoolSwitchInFlight ||
        _status == AppStatus.loading) {
      return;
    }
    final pendingSchool = session.pendingSchoolSwitchUrl;
    if (pendingSchool != null) {
      await changeSchool(pendingSchool, relogin: true);
      return;
    }
    if (needsReloginError) {
      retryAfterSessionLoss();
      return;
    }
    if (_errorCode == ErrorCode.webLoginRequired.wire) {
      return;
    }
    await _loadSchedule(
      background: false,
      forceForeground: true,
      showUpdatedHint: true,
    );
  }

  void retryAfterSessionLoss() {
    final prompt = _message.isNotEmpty && needsReloginError
        ? _message
        : (academic.academicNeedsRelogin &&
              (academic.academicError?.isNotEmpty ?? false))
        ? academic.academicError!
        : (termSchedule.needsRelogin &&
              (termSchedule.error?.isNotEmpty ?? false))
        ? termSchedule.error!
        : '会话已过期，请重新登录';
    session.setPendingSchoolSwitchUrl(null);
    session.setCaptchaSchoolSwitch(null);
    session.setCaptcha(null);
    hints.clearHint();
    _setStatus(AppStatus.needLogin, message: prompt);
  }

  Future<void> signOut() async {
    _resetAuthFlight();
    _lastAuthenticatedAccount = null;
    hints.clearHint();
    academic.resetOnSignOut();
    termSchedule.resetOnSignOut();
    await session.signOutReset();
    if (_disposed) return;
    scheduleState.resetOnSignOut();
    scheduleOverlay.resetMemoryOnly();
    prefs.notifyPrefs();
    _setStatus(AppStatus.needLogin, message: '已退出登录');
  }

  // ---------------------------------------------------------------------------
  // 测试辅助
  // ---------------------------------------------------------------------------

  @visibleForTesting
  void hydrateForTest({
    required Schedule schedule,
    Terms? terms,
    String studentName = '测试学生',
    String studentId = '20240001',
    int? week,
    DateTime? termStart,
    List<ExamItem>? exams,
    List<GradeItem>? grades,
    bool isNotEvaluated = false,
  }) {
    final currentScheduleTermId = scheduleState.termId;
    session.hydrateForTest(
      termId: schedule.termId,
      currentScheduleTermId: currentScheduleTermId,
      studentName: studentName,
      studentId: studentId,
    );
    academic.hydrateForTest(
      termId: schedule.termId,
      exams: exams,
      grades: grades,
      isNotEvaluated: isNotEvaluated,
    );
    scheduleState.hydrateForTest(
      schedule: schedule,
      terms: terms,
      week: week,
      termStart: termStart,
    );
    scheduleOverlay.hydrateBucketForTest(
      accountKey: session.accountKey(),
      termId: schedule.termId,
    );
    if (studentId.isNotEmpty) {
      _lastAuthenticatedAccount = studentId;
    }
    _status = AppStatus.ready;
    academic.setSessionBlocked(false);
    hints.setSystemStatusBusy(false);
    _notifyRouteChanged();
  }

  @visibleForTesting
  Future<void> loadScheduleForTest() async {
    await _loadSchedule();
    await session.identitySyncForTest;
  }

  @visibleForTesting
  void setStatusForTest(
    AppStatus status, {
    String message = '',
    String code = '',
  }) => _setStatus(status, message: message, code: code);

  // ---------------------------------------------------------------------------
  // 内部回调与状态路由
  // ---------------------------------------------------------------------------

  Future<String?> _handleCaptcha(CaptchaState state) {
    session.reloginCaptchaFromSilentSync =
        _silentSyncFlight != null && scheduleState.schedule != null;
    return session.handleCaptcha(
      state,
      onNeedCaptcha: () =>
          _setStatus(AppStatus.needCaptcha, message: '自动重登需要验证码'),
    );
  }

  void _onServiceStage(String stage) {
    if (_disposed) return;
    if (stage == ScheduleService.stageRelogin) {
      hints.showHint('正在重新登录...', scope: HintScope.global);
    } else if (stage == ScheduleService.stageReloginFinished) {
      hints.clearGlobalHint();
    } else if (stage == ScheduleService.stageFetchingSchedule) {
      hints.clearGlobalHint();
      final hasData = scheduleState.schedule != null;
      hints.showHint(hasData ? '更新中...' : '获取中...', scope: HintScope.schedule);
    }
  }

  void _onServiceDebugEvent(String event, Map<String, Object?> data) {
    if (_disposed) return;
    final DiagnosticCategory category;
    if (event.startsWith('auth:') || event.startsWith('relogin')) {
      category = DiagnosticCategory.auth;
    } else if (event.startsWith('schedule:')) {
      category = DiagnosticCategory.schedule;
    } else if (event.startsWith('exams:') || event.startsWith('grades:')) {
      category = DiagnosticCategory.academic;
    } else {
      category = DiagnosticCategory.network;
    }
    diagnostics.record(category, event, data: data);
  }

  void _setStatus(AppStatus status, {String message = '', String code = ''}) {
    _status = status;
    _message = message;
    _errorCode = code;
    academic.setSessionBlocked(status == AppStatus.needLogin);
    diagnostics.record(
      DiagnosticCategory.app,
      'status:${status.name}',
      level: status == AppStatus.failed ? DiagLevel.error : DiagLevel.info,
      message: message,
      data: <String, Object?>{if (code.isNotEmpty) 'code': code},
    );
    hints.setSystemStatusBusy(
      status == AppStatus.booting ||
          status == AppStatus.loading ||
          status == AppStatus.signingIn ||
          status == AppStatus.failed,
    );
    _notifyRouteChanged();
  }

  void _fail(Object error, {bool keepPendingSchoolSwitch = false}) {
    if (_disposed) return;
    final academicError = asAcademicError(error);
    session.clearReloginCaptchaFlags();
    if (!keepPendingSchoolSwitch) {
      session.setPendingSchoolSwitchUrl(null);
    }
    scheduleState.setRefreshing(false);
    hints.clearHint();
    _setStatus(
      AppStatus.failed,
      message: HintNoticeController.humanizeError(academicError),
      code: academicError.code.wire,
    );
  }

  void dismissError() {
    if (_disposed || _status != AppStatus.failed) return;
    session.setPendingSchoolSwitchUrl(null);
    if (scheduleState.schedule != null) {
      _setStatus(AppStatus.ready);
    } else {
      _setStatus(AppStatus.needLogin);
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    scheduleState.removeListener(_syncAcademicFromSchedule);
    academic.currentTermExamsNotifier.removeListener(_syncExamsToSchedule);
    academic.fetchedTermsNotifier.removeListener(_syncFetchedTermsToSchedule);
    termSchedule.fetchedTermsNotifier.removeListener(
      _syncTermScheduleFetchedTermsToSchedule,
    );
    prefs.showExamsInScheduleNotifier.removeListener(
      scheduleState.syncExamWeekBound,
    );
    prefs.prefsNotifier.removeListener(_syncUpdateProxyFromPrefs);
    hints.dispose();
    academic.dispose();
    termSchedule.dispose();
    scheduleState.dispose();
    scheduleOverlay.dispose();
    prefs.dispose();
    session.dispose();
    updateFlow.dispose();
    diagnostics.dispose();
    _routeNotifier.dispose();
  }
}

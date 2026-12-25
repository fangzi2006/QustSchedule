/// 诊断快照采集器：统一采集状态、自动健康体检与脱敏 JSON 诊断包导出。
library;

import 'dart:convert';

import '../app_model.dart';
import '../app_version.dart';
import '../reminder_gateway.dart';
import '../reminder_planner.dart';
import '../reminder_service.dart';
import '../term_calendar.dart' show formatIsoDate;
import '../widget_service.dart';
import 'diagnostic_models.dart';

class DiagnosticSnapshot {
  const DiagnosticSnapshot({
    required this.model,
    required this.platform,
    required this.healthChecks,
    required this.storageReport,
    required this.reminderPlan,
    required this.reminderStatus,
    required this.widgetPinnedCounts,
    required this.widgetFingerprint,
  });

  final AppModel model;
  final String platform;
  final List<HealthCheckItem> healthChecks;
  final Map<String, Object?>? storageReport;
  final ReminderPlan? reminderPlan;
  final ReminderRuntimeStatus? reminderStatus;
  final Map<String, int>? widgetPinnedCounts;
  final String? widgetFingerprint;

  int get failCount =>
      healthChecks.where((e) => e.status == HealthStatus.fail).length;
  int get warnCount =>
      healthChecks.where((e) => e.status == HealthStatus.warn).length;
  int get okCount =>
      healthChecks.where((e) => e.status == HealthStatus.ok).length;

  /// 生成脱敏 JSON 诊断包（密码、RSA 密文与 Cookie 值始终被剔除或打码）。
  Map<String, Object?> toExportJson({
    bool redactPersonalInfo = true,
    bool includeRawBodies = false,
    bool includePreviousSession = true,
  }) {
    final s = model.session;
    final stats = model.academic.grades.isEmpty
        ? null
        : model.academic.gradeStats;

    final personalIds = <String>{
      if (s.studentId.trim().isNotEmpty) s.studentId.trim(),
      if (s.username.trim().isNotEmpty) s.username.trim(),
    };
    final personalNames = <String>{
      if (s.studentName.trim().isNotEmpty) s.studentName.trim(),
    };
    if (redactPersonalInfo) {
      final rawPrefs = model.prefs.raw.toDebugJson(redact: false);
      final rawAccounts = rawPrefs['lastAccounts'];
      if (rawAccounts is Map) {
        for (final v in rawAccounts.values) {
          if (v is String && v.trim().isNotEmpty) personalIds.add(v.trim());
        }
      }
      final rawNames = rawPrefs['lastStudentNames'];
      if (rawNames is Map) {
        for (final v in rawNames.values) {
          if (v is String && v.trim().isNotEmpty) personalNames.add(v.trim());
        }
      }
    }

    String scrubText(String value) => redactPersonalInfo
        ? redactPersonalIdentifiers(
            value,
            studentIds: personalIds,
            studentNames: personalNames,
          )
        : redactSensitiveText(value);

    Map<String, Object?> scrubEvent(DiagnosticEvent e) {
      final json = e.toJson();
      if (!redactPersonalInfo) return json;
      return redactPersonalInJson(
        json,
        studentIds: personalIds,
        studentNames: personalNames,
      ) as Map<String, Object?>;
    }

    String? rawOrNull(String? v) =>
        (includeRawBodies && v != null) ? scrubText(v) : null;

    return <String, Object?>{
      'exportedAt': DateTime.now().toIso8601String(),
      'appVersion': appVersionFull,
      'platform': platform,
      'environment': <String, Object?>{
        'schoolBaseUrl': model.session.schoolBaseUrl,
        'status': model.status.name,
        'errorCode': model.errorCode,
        'message': scrubText(model.message),
        'studentId': redactPersonalInfo
            ? redactStudentId(model.session.studentId)
            : model.session.studentId,
        'studentName': redactPersonalInfo
            ? redactStudentName(model.session.studentName)
            : model.session.studentName,
        'termId': model.scheduleState.termId,
        'week': model.scheduleState.week,
        'maxWeek': model.scheduleState.maxWeek,
        'termStart': model.scheduleState.termStart == null
            ? null
            : formatIsoDate(model.scheduleState.termStart!),
        'authEpoch': model.session.authEpoch,
        'sessionVersion': s.sessionVersion,
        'reloginEpoch': s.reloginEpoch,
        'breakerOpen': s.breakerOpen,
        'recentAuthFailures': s.autoLoginFailures.length,
      },
      'healthChecks': <Map<String, Object?>>[
        for (final h in healthChecks) h.toJson(),
      ],
      'cookies': s.cookieMeta,
      'academic': <String, Object?>{
        'academicTermId': model.academic.academicTermId,
        'loadedAcademicTerm': model.academic.loadedAcademicTerm,
        'isNotEvaluated': model.academic.isNotEvaluated,
        'academicError': model.academic.academicError,
        'examsCount': model.academic.exams.length,
        'gradesCount': model.academic.grades.length,
        if (stats != null)
          'gradeStats': <String, Object?>{
            'averageGpa': stats.averageGpa,
            'totalCredits': stats.totalCredits,
            'passedCredits': stats.passedCredits,
            'totalCourses': stats.totalCourses,
            'passedCourses': stats.passedCourses,
          },
      },
      if (reminderStatus != null || reminderPlan != null)
        'reminder': <String, Object?>{
          if (reminderPlan != null) ...<String, Object?>{
            'dartFingerprint': reminderPlan!.fingerprint,
            'plannedEvents': reminderPlan!.events.length,
            'skipped': reminderPlan!.skipped,
            'truncated': reminderPlan!.truncated,
          },
          if (reminderStatus != null) ...<String, Object?>{
            'available': reminderStatus!.available,
            'canNotify': reminderStatus!.canNotify,
            'exactAlarmAllowed': reminderStatus!.exactAlarmAllowed,
            'batteryOptOut': reminderStatus!.batteryOptOut,
            'scheduled': reminderStatus!.scheduled,
            'dirty': reminderStatus!.dirty,
            'fluidCasting': reminderStatus!.fluidCasting,
            'nativeFingerprint': reminderStatus!.fingerprint,
            'nextTriggerMs': reminderStatus!.nextTriggerMs,
          },
        },
      if (widgetPinnedCounts != null || widgetFingerprint != null)
        'desktopWidget': <String, Object?>{
          'pinnedCounts': ?widgetPinnedCounts,
          'fingerprint': ?widgetFingerprint,
        },
      'storage': ?storageReport,
      'preferences': model.prefs.raw.toDebugJson(redact: redactPersonalInfo),
      'requestLog': <Map<String, Object?>>[
        for (final r in model.session.requestLog)
          <String, Object?>{
            'timestampMs': ?r.timestampMs,
            'method': r.method,
            'url': scrubText(r.url),
            'status': r.status,
            'purpose': r.purpose.name,
            'durationMs': ?r.durationMs,
            'contentType': ?r.contentType,
            'responseBytes': ?r.responseBytes,
            if (r.redirectTo != null) 'redirectTo': scrubText(r.redirectTo!),
            'issue': ?r.issue,
            'errorCode': ?r.errorCode,
            if (r.errorMessage != null)
              'errorMessage': scrubText(r.errorMessage!),
            if (r.bodyPreview != null) 'bodyPreview': scrubText(r.bodyPreview!),
          },
      ],
      'events': <String, Object?>{
        'currentSession': <Map<String, Object?>>[
          for (final e in model.diagnostics.events) scrubEvent(e),
        ],
        if (includePreviousSession)
          'previousSession': <Map<String, Object?>>[
            for (final e in model.diagnostics.previousSessionEvents)
              scrubEvent(e),
          ],
      },
      if (includeRawBodies)
        'rawBodies': <String, Object?>{
          'schedule': ?rawOrNull(s.rawScheduleBody),
          'terms': ?rawOrNull(s.rawTermsBody),
          'exams': ?rawOrNull(s.rawExamsBody),
          'grades': ?rawOrNull(s.rawGradesBody),
        },
    };
  }
}

DiagnosticSnapshot collectDiagnosticSnapshot({
  required AppModel model,
  required String platform,
  ReminderService? reminders,
  DesktopWidgetService? desktopWidgets,
  Map<String, Object?>? storageReport,
  ReminderRuntimeStatus? reminderStatus,
}) {
  final termId = model.scheduleState.termId;
  final reminderPlan = reminders?.buildPlan();
  final effectiveStatus = reminderStatus ?? reminders?.lastStatus;
  final pinned = desktopWidgets?.livePinnedCounts.value;
  final pinnedMap = pinned == null
      ? null
      : <String, int>{for (final e in pinned.entries) e.key.wireName: e.value};

  return DiagnosticSnapshot(
    model: model,
    platform: platform,
    storageReport: storageReport,
    reminderPlan: reminderPlan,
    reminderStatus: effectiveStatus,
    widgetPinnedCounts: pinnedMap,
    widgetFingerprint:
        desktopWidgets?.lastFingerprint ??
        desktopWidgets?.lastSnapshot?.fingerprint,
    healthChecks: evaluateHealthChecks(
      signedIn: model.signedIn,
      hasCookies: model.session.cookieNames.isNotEmpty,
      breakerOpen: model.session.breakerOpen,
      recentAuthFailures: model.session.autoLoginFailures.length,
      credentialMatchedKind:
          (storageReport?['credentialMatchedKind'] as String?) ?? 'unknown',
      scheduleTermId: termId,
      academicTermId: model.academic.academicTermId,
      loadedAcademicTerm: model.academic.loadedAcademicTerm,
      hasTermStart: model.scheduleState.termStart != null,
      termStartSaved:
          termId.isNotEmpty && model.prefs.raw.hasSavedTermStart(termId),
      hasSectionsBeyondTimetable:
          model.scheduleState.hasSectionsBeyondTimetable,
      preferencesCorrupted: model.prefs.raw.didResetFromCorruption,
      reminderStatus: effectiveStatus,
      reminderEnabled: model.prefs.reminderEnabled,
      reminderDartFingerprint:
          reminderPlan?.fingerprint ?? reminders?.lastFingerprint,
      widgetPinnedCounts: pinnedMap,
      widgetHasExams:
          termId.isNotEmpty &&
          model.academic.loadedAcademicTerm == termId &&
          model.academic.exams.isNotEmpty,
    ),
  );
}

List<HealthCheckItem> evaluateHealthChecks({
  required bool signedIn,
  required bool hasCookies,
  required bool breakerOpen,
  required int recentAuthFailures,
  required String credentialMatchedKind,
  required String scheduleTermId,
  required String academicTermId,
  required String loadedAcademicTerm,
  required bool hasTermStart,
  required bool termStartSaved,
  required bool hasSectionsBeyondTimetable,
  required bool preferencesCorrupted,
  ReminderRuntimeStatus? reminderStatus,
  bool reminderEnabled = false,
  String? reminderDartFingerprint,
  Map<String, int>? widgetPinnedCounts,
  bool widgetHasExams = false,
}) {
  HealthCheckItem item(
    String title,
    HealthStatus status,
    String summary, [
    String detail = '',
  ]) => HealthCheckItem(
    title: title,
    status: status,
    summary: summary,
    detail: detail,
  );

  final items = <HealthCheckItem>[
    if (breakerOpen)
      item(
        '会话与自动登录',
        HealthStatus.fail,
        '自动登录已熔断（10 分钟内失败 $recentAuthFailures 次）',
        '需重新登录或在工具箱解除熔断后再试。',
      )
    else if (!signedIn)
      item('会话与自动登录', HealthStatus.warn, '当前未登录')
    else if (!hasCookies && credentialMatchedKind == 'none')
      item(
        '会话与自动登录',
        HealthStatus.warn,
        '无活动 Cookie 且未找到已存凭据',
        '后台刷新将无法静默续期，建议重新登录。',
      )
    else
      item(
        '会话与自动登录',
        HealthStatus.ok,
        '${hasCookies ? 'Cookie 正常' : 'Cookie 为空（将自动重登）'} · 凭据($credentialMatchedKind)',
      ),
    if (scheduleTermId.isEmpty)
      item('课表与学业学期', HealthStatus.warn, '尚未加载课表学期')
    else if (loadedAcademicTerm.isNotEmpty &&
        loadedAcademicTerm != scheduleTermId)
      item(
        '课表与学业学期',
        HealthStatus.warn,
        '学业停留在 $loadedAcademicTerm（课表 $scheduleTermId）',
        '跨学期隔离生效，小组件暂不混入该学期考试。',
      )
    else
      item(
        '课表与学业学期',
        HealthStatus.ok,
        '当前学期 $scheduleTermId${academicTermId.isEmpty ? '' : '（学业 $academicTermId）'}',
      ),
    if (!hasTermStart)
      item('校历与作息节数', HealthStatus.warn, '第 1 周周一尚未定位')
    else if (hasSectionsBeyondTimetable)
      item('校历与作息节数', HealthStatus.warn, '存在超出当前作息表节数的课程')
    else
      item(
        '校历与作息节数',
        HealthStatus.ok,
        termStartSaved ? '校历已手动校准 · 节数匹配' : '校历使用学期估算 · 节数匹配',
      ),
    item(
      '本地存储健康',
      preferencesCorrupted ? HealthStatus.fail : HealthStatus.ok,
      preferencesCorrupted ? 'app_prefs.json 曾损坏并重置' : '配置与缓存正常',
    ),
  ];

  if (reminderStatus != null && reminderStatus.available) {
    final issues = <String>[
      if (reminderEnabled && !reminderStatus.exactAlarmAllowed) '缺精确闹钟',
      if (reminderEnabled && !reminderStatus.batteryOptOut) '未忽略电池优化',
      if (reminderEnabled && reminderStatus.dirty) '待重排(dirty)',
      if (reminderEnabled &&
          reminderDartFingerprint != null &&
          reminderStatus.fingerprint.isNotEmpty &&
          reminderDartFingerprint != reminderStatus.fingerprint)
        '指纹不一致',
    ];
    items.add(
      reminderEnabled && !reminderStatus.canNotify
          ? item('课前提醒可靠性', HealthStatus.fail, '已开启提醒但通知权限被禁止')
          : item(
              '课前提醒可靠性',
              issues.isEmpty ? HealthStatus.ok : HealthStatus.warn,
              issues.isNotEmpty
                  ? issues.join(' · ')
                  : (reminderEnabled
                        ? '已挂 ${reminderStatus.scheduled} 条闹钟'
                        : '提醒未开启'),
            ),
    );
  }

  if (widgetPinnedCounts != null) {
    final total = widgetPinnedCounts.values.fold<int>(0, (a, b) => a + b);
    items.add(
      item(
        '桌面小组件',
        HealthStatus.ok,
        '桌面已固定 $total 个 · ${widgetHasExams ? '已注入考试' : '仅课表'}',
      ),
    );
  }
  return items;
}

String encodePrettyJson(Map<String, Object?> payload) =>
    const JsonEncoder.withIndent('  ').convert(payload);

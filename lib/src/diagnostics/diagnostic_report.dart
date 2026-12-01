/// 健康体检规则引擎与脱敏诊断报告生成器（纯 Dart，可在 Isolate 运行）。
library;

import 'dart:convert';

import 'package:zf_academic/zf_academic.dart';

import '../academic_service.dart';
import '../reminder_gateway.dart';
import '../reminder_planner.dart';
import '../term_calendar.dart';
import 'diagnostic_models.dart';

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
  final items = <HealthCheckItem>[];

  // 1. 认证与熔断状态
  if (breakerOpen) {
    items.add(
      const HealthCheckItem(
        title: '自动重登与熔断器',
        status: HealthStatus.fail,
        summary: '熔断已开启（已暂停自动重登）',
        detail: '需手动重新登录一次或在调试工具箱解除熔断。',
      ),
    );
  } else if (!hasCookies && credentialMatchedKind == 'none') {
    items.add(
      HealthCheckItem(
        title: '自动重登与熔断器',
        status: signedIn ? HealthStatus.warn : HealthStatus.fail,
        summary: '无可用 Cookie 且未检测到本地凭据',
        detail: '会话过期后将无法静默续登，需重新输入账密。',
      ),
    );
  } else if (recentAuthFailures > 0) {
    items.add(
      HealthCheckItem(
        title: '自动重登与熔断器',
        status: HealthStatus.warn,
        summary: '10 分钟内存在 $recentAuthFailures 次认证失败',
        detail: '凭据命中方式: $credentialMatchedKind',
      ),
    );
  } else {
    items.add(
      HealthCheckItem(
        title: '自动重登与熔断器',
        status: HealthStatus.ok,
        summary: hasCookies ? '会话就绪 · 熔断正常' : '已存凭据 ($credentialMatchedKind)',
      ),
    );
  }

  // 2. 课表与学业学期一致性
  if (scheduleTermId.isEmpty) {
    items.add(
      const HealthCheckItem(
        title: '课表与学业学期',
        status: HealthStatus.warn,
        summary: '尚未加载课表学期',
      ),
    );
  } else if (loadedAcademicTerm.isNotEmpty &&
      loadedAcademicTerm != scheduleTermId) {
    items.add(
      HealthCheckItem(
        title: '课表与学业学期',
        status: HealthStatus.warn,
        summary: '学业停留在 $loadedAcademicTerm（课表为 $scheduleTermId）',
        detail: '跨学期隔离生效，小组件暂不混入该学期考试。',
      ),
    );
  } else {
    items.add(
      HealthCheckItem(
        title: '课表与学业学期',
        status: HealthStatus.ok,
        summary:
            '当前学期 $scheduleTermId'
            '${academicTermId.isEmpty ? '' : '（学业 $academicTermId）'}',
      ),
    );
  }

  // 3. 校历与作息节数
  if (!hasTermStart) {
    items.add(
      const HealthCheckItem(
        title: '校历与作息节数',
        status: HealthStatus.warn,
        summary: '第 1 周周一尚未定位',
      ),
    );
  } else if (hasSectionsBeyondTimetable) {
    items.add(
      HealthCheckItem(
        title: '校历与作息节数',
        status: HealthStatus.warn,
        summary: '存在超出当前作息表节数的课程',
        detail: '网格已自动扩行；建议到作息时间表补充对应节次时间，以免提醒跳过。',
      ),
    );
  } else {
    items.add(
      HealthCheckItem(
        title: '校历与作息节数',
        status: HealthStatus.ok,
        summary: termStartSaved ? '校历已手动校准 · 节数匹配' : '校历使用学期估算 · 节数匹配',
      ),
    );
  }

  // 4. 本地持久化健康
  if (preferencesCorrupted) {
    items.add(
      const HealthCheckItem(
        title: '本地存储健康',
        status: HealthStatus.fail,
        summary: 'app_prefs.json 曾损坏并触发重置',
      ),
    );
  } else {
    items.add(
      const HealthCheckItem(
        title: '本地存储健康',
        status: HealthStatus.ok,
        summary: '配置文件与缓存正常',
      ),
    );
  }

  // 5. Android 提醒状态（可选）
  if (reminderStatus != null && reminderStatus.available) {
    if (reminderEnabled && !reminderStatus.canNotify) {
      items.add(
        const HealthCheckItem(
          title: '课前提醒可靠性',
          status: HealthStatus.fail,
          summary: '已开启提醒但通知权限被禁止',
        ),
      );
    } else if (reminderEnabled &&
        (!reminderStatus.exactAlarmAllowed ||
            !reminderStatus.batteryOptOut ||
            reminderStatus.dirty)) {
      final issues = <String>[
        if (!reminderStatus.exactAlarmAllowed) '缺精确闹钟',
        if (!reminderStatus.batteryOptOut) '未忽略电池优化',
        if (reminderStatus.dirty) '待回前台重排(dirty)',
      ];
      items.add(
        HealthCheckItem(
          title: '课前提醒可靠性',
          status: HealthStatus.warn,
          summary: issues.join(' · '),
        ),
      );
    } else if (reminderEnabled &&
        reminderDartFingerprint != null &&
        reminderStatus.fingerprint.isNotEmpty &&
        reminderDartFingerprint != reminderStatus.fingerprint) {
      items.add(
        HealthCheckItem(
          title: '课前提醒可靠性',
          status: HealthStatus.warn,
          summary: 'Dart 与原生指纹不一致',
          detail:
              'Dart=$reminderDartFingerprint vs Native=${reminderStatus.fingerprint}',
        ),
      );
    } else {
      items.add(
        HealthCheckItem(
          title: '课前提醒可靠性',
          status: HealthStatus.ok,
          summary: reminderEnabled
              ? '已挂 ${reminderStatus.scheduled} 条闹钟'
              : '提醒未开启',
        ),
      );
    }
  }

  // 6. Android 桌面小组件（可选）
  if (widgetPinnedCounts != null) {
    final total = widgetPinnedCounts.values.fold<int>(0, (a, b) => a + b);
    items.add(
      HealthCheckItem(
        title: '桌面小组件',
        status: HealthStatus.ok,
        summary: '桌面已固定 $total 个 · ${widgetHasExams ? '已注入同学期考试' : '仅课表'}',
      ),
    );
  }

  return items;
}

Map<String, Object?> buildDiagnosticJsonPayload({
  required DiagnosticExportOptions options,
  required String appVersion,
  required String platform,
  required String schoolBaseUrl,
  required String appStatus,
  required String errorCode,
  required String message,
  required String studentId,
  required String studentName,
  required String termId,
  required int week,
  required int maxWeek,
  required DateTime? termStart,
  required int authEpoch,
  required int sessionVersion,
  required int reloginEpoch,
  required bool breakerOpen,
  required int recentAuthFailures,
  required List<CookieMeta> cookieMeta,
  required List<HealthCheckItem> healthChecks,
  required List<RequestLog> requestLog,
  required List<DiagnosticEvent> currentEvents,
  required List<DiagnosticEvent> previousEvents,
  required StorageInspectionReport? storageReport,
  required Map<String, Object?> preferencesJson,
  String? academicTermId,
  String? loadedAcademicTerm,
  bool? isNotEvaluated,
  String? academicError,
  int examsCount = 0,
  int gradesCount = 0,
  GradeStats? gradeStats,
  ReminderPlan? reminderPlan,
  ReminderRuntimeStatus? reminderStatus,
  Map<String, int>? widgetPinnedCounts,
  String? widgetFingerprint,
  String? rawScheduleBody,
  String? rawTermsBody,
  String? rawExamsBody,
  String? rawGradesBody,
}) {
  final safeStudentId = options.redactPersonalInfo
      ? redactStudentId(studentId)
      : studentId;
  final safeStudentName = options.redactPersonalInfo
      ? redactStudentName(studentName)
      : studentName;

  return <String, Object?>{
    'exportedAt': DateTime.now().toIso8601String(),
    'appVersion': appVersion,
    'platform': platform,
    'options': <String, Object?>{
      'redactPersonalInfo': options.redactPersonalInfo,
      'includeRawBodies': options.includeRawBodies,
      'includePreviousSession': options.includePreviousSession,
    },
    'environment': <String, Object?>{
      'schoolBaseUrl': schoolBaseUrl,
      'status': appStatus,
      'errorCode': errorCode,
      'message': redactSensitiveText(message),
      'studentId': safeStudentId,
      'studentName': safeStudentName,
      'termId': termId,
      'week': week,
      'maxWeek': maxWeek,
      'termStart': termStart == null ? null : formatIsoDate(termStart),
      'authEpoch': authEpoch,
      'sessionVersion': sessionVersion,
      'reloginEpoch': reloginEpoch,
      'breakerOpen': breakerOpen,
      'recentAuthFailures': recentAuthFailures,
    },
    'healthChecks': healthChecks.map((e) => e.toJson()).toList(growable: false),
    'cookies': cookieMeta.map((c) => c.toJson()).toList(growable: false),
    'academic': <String, Object?>{
      'academicTermId': academicTermId ?? '',
      'loadedAcademicTerm': loadedAcademicTerm ?? '',
      'isNotEvaluated': isNotEvaluated ?? false,
      'academicError': academicError,
      'examsCount': examsCount,
      'gradesCount': gradesCount,
      if (gradeStats != null)
        'gradeStats': <String, Object?>{
          'averageGpa': gradeStats.averageGpa,
          'totalCredits': gradeStats.totalCredits,
          'passedCredits': gradeStats.passedCredits,
          'totalCourses': gradeStats.totalCourses,
          'passedCourses': gradeStats.passedCourses,
        },
    },
    if (reminderStatus != null || reminderPlan != null)
      'reminder': <String, Object?>{
        if (reminderPlan != null) ...<String, Object?>{
          'dartFingerprint': reminderPlan.fingerprint,
          'plannedEvents': reminderPlan.events.length,
          'skipped': reminderPlan.skipped,
          'truncated': reminderPlan.truncated,
        },
        if (reminderStatus != null) ...<String, Object?>{
          'available': reminderStatus.available,
          'canNotify': reminderStatus.canNotify,
          'exactAlarmAllowed': reminderStatus.exactAlarmAllowed,
          'batteryOptOut': reminderStatus.batteryOptOut,
          'scheduled': reminderStatus.scheduled,
          'dirty': reminderStatus.dirty,
          'fluidCasting': reminderStatus.fluidCasting,
          'nativeFingerprint': reminderStatus.fingerprint,
          'style': reminderStatus.style,
        },
      },
    if (widgetPinnedCounts != null || widgetFingerprint != null)
      'widget': <String, Object?>{
        'pinnedCounts': ?widgetPinnedCounts,
        'fingerprint': ?widgetFingerprint,
      },
    if (storageReport != null) 'storage': storageReport.toJson(),
    'preferences': preferencesJson,
    'requests': requestLog
        .map(
          (r) => <String, Object?>{
            'method': r.method,
            'url': r.url,
            'status': r.status,
            'purpose': r.purpose.name,
            if (r.timestampMs != null) 'timestampMs': r.timestampMs,
            if (r.durationMs != null) 'durationMs': r.durationMs,
            if (r.redirectTo != null) 'redirectTo': r.redirectTo,
            if (r.contentType != null) 'contentType': r.contentType,
            if (r.responseBytes != null) 'responseBytes': r.responseBytes,
            if (r.issue != null) 'issue': r.issue,
            if (r.errorCode != null) 'errorCode': r.errorCode,
            if (r.errorMessage != null)
              'errorMessage': redactSensitiveText(r.errorMessage!),
            if (r.bodyPreview != null)
              'bodyPreview': redactSensitiveText(r.bodyPreview!),
          },
        )
        .toList(growable: false),
    'events': currentEvents.map((e) => e.toJson()).toList(growable: false),
    if (options.includePreviousSession)
      'previousSessionEvents': previousEvents
          .map((e) => e.toJson())
          .toList(growable: false),
    if (options.includeRawBodies)
      'rawBodies': <String, Object?>{
        if (rawScheduleBody != null)
          'schedule': redactSensitiveText(rawScheduleBody),
        if (rawTermsBody != null) 'terms': redactSensitiveText(rawTermsBody),
        if (rawExamsBody != null) 'exams': redactSensitiveText(rawExamsBody),
        if (rawGradesBody != null) 'grades': redactSensitiveText(rawGradesBody),
      },
  };
}

String buildDiagnosticMarkdownSummary({
  required Map<String, Object?> jsonPayload,
  required List<HealthCheckItem> healthChecks,
  required List<RequestLog> requestLog,
  required List<DiagnosticEvent> currentEvents,
}) {
  final env =
      jsonPayload['environment'] as Map<String, Object?>? ??
      const <String, Object?>{};
  final buf = StringBuffer()
    ..writeln('# 青科课表通 · 诊断报告')
    ..writeln(
      '- 版本: `${jsonPayload['appVersion']}` · 平台: `${jsonPayload['platform']}`',
    )
    ..writeln('- 教务地址: `${env['schoolBaseUrl'] ?? ''}`')
    ..writeln(
      '- 状态: `${env['status'] ?? ''}`'
      '${(env['errorCode'] as String? ?? '').isEmpty ? '' : ' · 错误码 `${env['errorCode']}`'}'
      '${(env['message'] as String? ?? '').isEmpty ? '' : ' (${env['message']})'}',
    )
    ..writeln(
      '- 学期/周次: `${env['termId'] ?? '-'}` · 第 `${env['week']}`/`${env['maxWeek']}` 周 · 开学 `${env['termStart'] ?? '未定位'}`',
    )
    ..writeln(
      '- 会话计数: `authEpoch=${env['authEpoch']}` `sessionVer=${env['sessionVersion']}` `breaker=${env['breakerOpen']}`',
    )
    ..writeln()
    ..writeln('## 健康体检');
  for (final item in healthChecks) {
    final badge = switch (item.status) {
      HealthStatus.ok => '[OK]',
      HealthStatus.warn => '[WARN]',
      HealthStatus.fail => '[FAIL]',
    };
    buf.writeln('- $badge **${item.title}**: ${item.summary}');
  }

  final recentReqs = requestLog.length > 20
      ? requestLog.sublist(requestLog.length - 20)
      : requestLog;
  buf
    ..writeln()
    ..writeln('## 最近请求 (${recentReqs.length}/${requestLog.length})');
  for (final r in recentReqs.reversed) {
    final ms = r.durationMs == null ? '' : ' ${r.durationMs}ms';
    final err = r.issue ?? r.errorCode ?? '';
    buf.writeln(
      '- `${r.method} ${r.status}$ms` ${r.url}${err.isEmpty ? '' : ' — $err'}',
    );
  }

  final recentEvents = currentEvents.length > 20
      ? currentEvents.sublist(currentEvents.length - 20)
      : currentEvents;
  buf
    ..writeln()
    ..writeln('## 最近事件 (${recentEvents.length}/${currentEvents.length})');
  for (final ev in recentEvents.reversed) {
    buf.writeln(
      '- `[${ev.level.name}/${ev.category.name}] ${ev.event}`'
      '${ev.message.isEmpty ? '' : ' ${ev.message}'}',
    );
  }
  return buf.toString();
}

String encodePrettyJson(Object? value) =>
    const JsonEncoder.withIndent('  ').convert(value);

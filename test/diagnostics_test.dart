import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:qustschedule/src/diagnostics/diagnostic_controller.dart';
import 'package:qustschedule/src/diagnostics/diagnostic_models.dart';
import 'package:qustschedule/src/diagnostics/diagnostic_report.dart';
import 'package:qustschedule/src/schedule_service.dart';
import 'package:zf_academic/zf_academic_io.dart';

import 'support/fake_backend.dart';

void main() {
  group('DiagnosticModels 脱敏红线', () {
    test('redactSensitiveText 与 redactSensitiveMap 遮蔽密码、Cookie 值与 token', () {
      const rawText =
          'Cookie: JSESSIONID=ABC12345; csrftoken=SECRET_CSRF; password=my_pw; mm=HEX';
      final cleanText = redactSensitiveText(rawText);
      expect(cleanText, isNot(contains('ABC12345')));
      expect(cleanText, isNot(contains('SECRET_CSRF')));
      expect(cleanText, isNot(contains('my_pw')));
      expect(cleanText, isNot(contains('HEX')));
      expect(cleanText, contains('[REDACTED]'));

      final cleanMap = redactSensitiveMap(<String, Object?>{
        'username': '20240001',
        'password': 'plain_password',
        'cookieHeader': 'JSESSIONID=xyz',
        'nested': <String, Object?>{'mm': 'cipher', 'ok': true},
      });
      expect(cleanMap['username'], '20240001');
      expect(cleanMap['password'], '[REDACTED]');
      expect(cleanMap['cookieHeader'], '[REDACTED]');
      final nested = cleanMap['nested'] as Map<String, Object?>;
      expect(nested['mm'], '[REDACTED]');
      expect(nested['ok'], isTrue);
    });

    test('buildDiagnosticJsonPayload 默认脱敏学号姓名且不含原始响应', () {
      final payload = buildDiagnosticJsonPayload(
        options: const DiagnosticExportOptions(),
        appVersion: '1.5.5+41',
        platform: 'windows',
        schoolBaseUrl: 'https://jw.example.edu.cn/jwglxt',
        appStatus: 'ready',
        errorCode: '',
        message: 'password=123',
        studentId: '2024010203',
        studentName: '张三丰',
        termId: '2026-2027-1',
        week: 2,
        maxWeek: 18,
        termStart: DateTime.utc(2026, 9, 7),
        authEpoch: 1,
        sessionVersion: 2,
        reloginEpoch: 0,
        breakerOpen: false,
        recentAuthFailures: 0,
        cookieMeta: const <CookieMeta>[
          CookieMeta(
            name: 'JSESSIONID',
            domain: 'jw.example.edu.cn',
            path: '/',
            hostOnly: true,
            secure: true,
            httpOnly: true,
          ),
        ],
        healthChecks: const <HealthCheckItem>[],
        requestLog: const <RequestLog>[],
        currentEvents: const <DiagnosticEvent>[],
        previousEvents: const <DiagnosticEvent>[],
        storageReport: null,
        preferencesJson: const <String, Object?>{},
        rawScheduleBody: 'RAW_SECRET_BODY',
      );
      final encoded = jsonEncode(payload);
      expect(encoded, isNot(contains('2024010203')));
      expect(encoded, isNot(contains('张三丰')));
      expect(encoded, isNot(contains('password=123')));
      expect(encoded, isNot(contains('RAW_SECRET_BODY')));
      expect(encoded, contains('2024****03'));
      expect(encoded, contains('张**'));
    });
  });

  group('DiagnosticController 环形缓冲与跨会话持久化', () {
    test('内存环形截断 250 条并支持跨会话轮转读写与文件导出', () async {
      final dir = await Directory.systemTemp.createTemp('qust_diag_test_');
      addTearDown(() => dir.delete(recursive: true));

      final first = DiagnosticController(sessionId: 's1');
      await first.bindDirectory(dir);
      for (var i = 0; i < 260; i++) {
        first.record(DiagnosticCategory.network, 'evt:$i', message: 'msg $i');
      }
      expect(first.events.length, DiagnosticController.maxMemoryEvents);
      expect(first.events.first.event, 'evt:10');
      await first.flushNow();
      first.dispose();

      final second = DiagnosticController(sessionId: 's2');
      await second.bindDirectory(dir);
      expect(
        second.previousSessionEvents.length,
        DiagnosticController.maxPersistedEventsPerSession,
      );
      expect(second.previousSessionEvents.last.event, 'evt:259');

      final exportPath = await second.exportReportToFile('{"ok":true}');
      expect(File(exportPath).existsSync(), isTrue);
      expect(await File(exportPath).readAsString(), '{"ok":true}');
      second.dispose();
    });
  });

  group('HealthCheckRunner 与 ScheduleService 调试接口', () {
    test('evaluateHealthChecks 准确识别熔断与跨学期隔离', () {
      final items = evaluateHealthChecks(
        signedIn: true,
        hasCookies: false,
        breakerOpen: true,
        recentAuthFailures: 3,
        credentialMatchedKind: 'canonical',
        scheduleTermId: '2026-2027-1',
        academicTermId: '2025-2026-2',
        loadedAcademicTerm: '2025-2026-2',
        hasTermStart: true,
        termStartSaved: false,
        hasSectionsBeyondTimetable: true,
        preferencesCorrupted: true,
      );
      expect(items[0].status, HealthStatus.fail);
      expect(items[1].status, HealthStatus.warn);
      expect(items[2].status, HealthStatus.warn);
      expect(items[3].status, HealthStatus.fail);
    });

    test('clearSessionCookiesForDebug 仅清除 Cookie 且保留凭据', () async {
      final creds = InMemoryCredentialStore();
      await creds.save(
        'https://jw.example.edu.cn/jwglxt|20240001',
        const Credentials('20240001', 'pw'),
      );
      final repo = FakeSessionRepository(
        snapshotOf('https://jw.example.edu.cn/jwglxt'),
      );
      final backend = FakeBackend();
      final service = ScheduleService(
        credentials: creds,
        cookieStorage: repo,
        baseUrl: 'https://jw.example.edu.cn/jwglxt',
        backendFactory: (_) => backend,
      );
      service.accountHint = '20240001';

      await service.getSchedule();
      expect(service.hasCookies, isTrue);

      await service.clearSessionCookiesForDebug();
      expect(service.hasCookies, isFalse);
      expect(repo.snapshot, isNull);
      expect(await service.readSavedCredentials(), isNotNull);

      final probe = await service.probeSchool();
      expect(probe.reachable, isTrue);
      service.dispose();
    });
  });
}

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qustschedule/pages/debug_page.dart';
import 'package:qustschedule/src/academic_cache.dart';
import 'package:qustschedule/src/app_model.dart';
import 'package:qustschedule/src/diagnostics/diagnostic_collector.dart';
import 'package:qustschedule/src/diagnostics/diagnostic_controller.dart';
import 'package:qustschedule/src/diagnostics/diagnostic_models.dart';
import 'package:qustschedule/src/diagnostics/file_export_gateway.dart';
import 'package:qustschedule/src/preferences_repository.dart';
import 'package:qustschedule/src/reminder_service.dart';
import 'package:qustschedule/src/schedule_cache.dart';
import 'package:qustschedule/src/schedule_service.dart';
import 'package:qustschedule/src/widget_service.dart';
import 'package:zf_academic/zf_academic_io.dart';

import 'support/fake_backend.dart';
import 'support/fake_file_export_gateway.dart';
import 'support/fake_reminder_gateway.dart';
import 'support/fake_widget_gateway.dart';
import 'support/widget_test_helpers.dart';

Future<void> _waitUntil(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 3),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  group('DiagnosticModels 脱敏红线与快照采集', () {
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

    test('collectDiagnosticSnapshot 默认脱敏学号姓名且不含原始响应', () {
      final model = buildModel();
      model.hydrateForTest(
        schedule: sparseSchedule(),
        studentId: '2024010203',
        studentName: '张三丰',
      );
      final snap = collectDiagnosticSnapshot(model: model, platform: 'windows');
      final encoded = jsonEncode(snap.toExportJson());
      expect(encoded, isNot(contains('2024010203')));
      expect(encoded, isNot(contains('张三丰')));
      expect(encoded, contains('2024****03'));
      expect(encoded, contains('张**'));
      expect(encoded, isNot(contains('"rawBodies"')));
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

    test('未先调用 bindDirectory 时，exportReportToFile 使用 exportDirectoryLoader 且不覆盖历史会话日志', () async {
      final supportDir = await Directory.systemTemp.createTemp(
        'qust_diag_support_',
      );
      final exportDir = await Directory.systemTemp.createTemp(
        'qust_diag_export_dir_',
      );
      addTearDown(() async {
        await supportDir.delete(recursive: true);
        await exportDir.delete(recursive: true);
      });

      // 先写入一次历史会话事件到 supportDir。
      final prev = DiagnosticController(sessionId: 's_prev');
      await prev.bindDirectory(supportDir);
      prev.record(DiagnosticCategory.app, 'prev_evt', message: 'keep me');
      await prev.flushNow();
      prev.dispose();

      // 新会话在 bindDirectory 之前先导出并记录新事件：不得半初始化 _logFile 导致历史事件被清空。
      final current = DiagnosticController(
        sessionId: 's_curr',
        exportDirectoryLoader: () async => exportDir,
      );
      addTearDown(current.dispose);

      final exportPath = await current.exportReportToFile('{"lazy":true}');
      expect(current.supportDirectory, isNull);
      expect(exportPath.startsWith(exportDir.path), isTrue);
      expect(File(exportPath).existsSync(), isTrue);
      expect(await File(exportPath).readAsString(), '{"lazy":true}');

      current.record(DiagnosticCategory.app, 'before_bind');
      await current.flushNow();

      // 随后 bindDirectory 仍能完整读回上一会话事件。
      await current.bindDirectory(supportDir);
      expect(
        current.previousSessionEvents.any((e) => e.event == 'prev_evt'),
        isTrue,
      );
    });

    test('正式版策略（persistNonErrorEvents=false）仅保留内存缓冲，不因 info/warning 写盘，遇 error 或显式 flush 才落盘', () async {
      final dir = await Directory.systemTemp.createTemp('qust_diag_release_');
      addTearDown(() => dir.delete(recursive: true));
      final logFile = File(
        '${dir.path}${Platform.pathSeparator}debug-events.json',
      );

      final ctrl = DiagnosticController(
        sessionId: 'rel_1',
        persistNonErrorEvents: false,
        flushDelay: const Duration(milliseconds: 20),
      );
      addTearDown(ctrl.dispose);

      // bindDirectory 之前记录 info，不应触发落盘
      ctrl.record(DiagnosticCategory.app, 'boot_info');
      await ctrl.bindDirectory(dir);
      ctrl.record(
        DiagnosticCategory.network,
        'slow_warn',
        level: DiagLevel.warning,
      );
      await Future<void>.delayed(const Duration(milliseconds: 60));

      expect(ctrl.events, hasLength(2));
      expect(ctrl.hasPendingAutoFlush, isFalse);
      expect(logFile.existsSync(), isFalse);

      // flushIfDirty 在无待落盘 error 时保持零写盘
      await ctrl.flushIfDirty();
      expect(logFile.existsSync(), isFalse);

      // 记录 error 级事件后自动防抖落盘，连同前置 info/warning 上下文一并写入
      ctrl.recordError(
        DiagnosticCategory.error,
        'fatal_err',
        StateError('boom'),
      );
      expect(ctrl.hasPendingAutoFlush, isTrue);
      await _waitUntil(() => !ctrl.hasPendingAutoFlush && logFile.existsSync());

      expect(ctrl.hasPendingAutoFlush, isFalse);
      expect(logFile.existsSync(), isTrue);
      final persisted =
          jsonDecode(await logFile.readAsString()) as Map<String, dynamic>;
      final currentEvents = persisted['currentEvents'] as List<dynamic>;
      expect(currentEvents, hasLength(3));
      expect(
        (currentEvents.last as Map<String, dynamic>)['event'],
        'fatal_err',
      );
    });

    test('正式版策略下 bindDirectory 前的 error 事件在绑定目录后仍会自动落盘', () async {
      final dir = await Directory.systemTemp.createTemp('qust_diag_early_err_');
      addTearDown(() => dir.delete(recursive: true));
      final logFile = File(
        '${dir.path}${Platform.pathSeparator}debug-events.json',
      );

      final ctrl = DiagnosticController(
        sessionId: 'rel_early',
        persistNonErrorEvents: false,
        flushDelay: const Duration(milliseconds: 20),
      );
      addTearDown(ctrl.dispose);

      ctrl.recordError(DiagnosticCategory.error, 'early_boot_err', 'fail');
      expect(ctrl.hasPendingAutoFlush, isTrue);

      await ctrl.bindDirectory(dir);
      await _waitUntil(() => !ctrl.hasPendingAutoFlush && logFile.existsSync());

      expect(logFile.existsSync(), isTrue);
      final persisted =
          jsonDecode(await logFile.readAsString()) as Map<String, dynamic>;
      final currentEvents = persisted['currentEvents'] as List<dynamic>;
      expect(currentEvents, hasLength(1));
      expect(
        (currentEvents.single as Map<String, dynamic>)['event'],
        'early_boot_err',
      );
    });

    test('调试模式策略（persistNonErrorEvents=true）仍自动防抖落盘 info 事件', () async {
      final dir = await Directory.systemTemp.createTemp('qust_diag_debug_');
      addTearDown(() => dir.delete(recursive: true));
      final logFile = File(
        '${dir.path}${Platform.pathSeparator}debug-events.json',
      );

      final ctrl = DiagnosticController(
        sessionId: 'dbg_1',
        persistNonErrorEvents: true,
        flushDelay: const Duration(milliseconds: 20),
      );
      addTearDown(ctrl.dispose);

      await ctrl.bindDirectory(dir);
      ctrl.record(DiagnosticCategory.app, 'dbg_info');
      await _waitUntil(() => !ctrl.hasPendingAutoFlush && logFile.existsSync());

      expect(logFile.existsSync(), isTrue);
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

  group('DebugPage 统一时间线、实时闭环与导出弹窗', () {
    testWidgets('导出弹窗展示 3 开关与 2 按钮，点击复制将合法 JSON 写入剪贴板', (tester) async {
      String? copiedText;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') {
              copiedText = (call.arguments as Map<Object?, Object?>)['text']
                  ?.toString();
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });

      final model = buildModel();
      await tester.pumpWidget(wrap(DebugPage(model: model)));
      await tester.pumpAndSettle();

      await tester.tap(find.text('导出'));
      await tester.pumpAndSettle();

      expect(find.text('脱敏学号与姓名'), findsOneWidget);
      expect(find.text('包含上一次会话事件'), findsOneWidget);
      expect(find.text('附带原始教务响应'), findsOneWidget);
      expect(find.text('复制'), findsOneWidget);
      expect(find.text('保存为文件'), findsOneWidget);
      expect(find.text('复制 Markdown 摘要'), findsNothing);

      await tester.tap(find.text('复制'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('导出诊断包'), findsNothing);
      expect(copiedText, isNotNull);
      final decoded = jsonDecode(copiedText!) as Map<String, dynamic>;
      expect(decoded['exportedAt'], isA<String>());
      expect(decoded['environment'], isA<Map<String, dynamic>>());
      expect(decoded['healthChecks'], isA<List<dynamic>>());
    });

    testWidgets('导出弹窗点击保存为文件写入合法 JSON、关闭弹窗并复制路径', (tester) async {
      final dir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('qust_diag_export_'),
      );
      addTearDown(() => dir!.delete(recursive: true));

      String? copiedText;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') {
              copiedText = (call.arguments as Map<Object?, Object?>)['text']
                  ?.toString();
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });

      final model = AppModel(
        service: ScheduleService(
          credentials: InMemoryCredentialStore(),
          cookieStorage: FakeSessionRepository(),
          backendFactory: (_) => FakeBackend(),
          baseUrl: 'https://jw.example.edu.cn/jwglxt',
        ),
        preferences: Preferences.inMemory(),
        schoolBaseUrl: 'https://jw.example.edu.cn/jwglxt',
        supportDirectoryLoader: () async => dir!,
      );
      addTearDown(model.dispose);
      await tester.pumpWidget(wrap(DebugPage(model: model)));
      await tester.pumpAndSettle();

      await tester.tap(find.text('导出'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('保存为文件'));
      await tester.pump();
      // 交替推进真实 OS 文件 I/O 与 FakeAsync 微任务队列，直到导出并复制路径完成。
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (copiedText == null && DateTime.now().isBefore(deadline)) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('导出诊断包'), findsNothing);
      expect(copiedText, isNotNull);
      final exportedFile = File(copiedText!);
      expect(exportedFile.existsSync(), isTrue);
      final decoded =
          jsonDecode(exportedFile.readAsStringSync()) as Map<String, dynamic>;
      expect(decoded['exportedAt'], isA<String>());
      expect(find.textContaining('已保存并复制路径:'), findsOneWidget);
    });

    testWidgets('导出弹窗保存为文件失败时在弹窗内直接展示错误提示而非静默无响应', (tester) async {
      final model = AppModel(
        service: ScheduleService(
          credentials: InMemoryCredentialStore(),
          cookieStorage: FakeSessionRepository(),
          backendFactory: (_) => FakeBackend(),
          baseUrl: 'https://jw.example.edu.cn/jwglxt',
        ),
        preferences: Preferences.inMemory(),
        schoolBaseUrl: 'https://jw.example.edu.cn/jwglxt',
        supportDirectoryLoader: () async =>
            throw const FileSystemException('磁盘不可写'),
      );
      addTearDown(model.dispose);
      await tester.pumpWidget(wrap(DebugPage(model: model)));
      await tester.pumpAndSettle();

      await tester.tap(find.text('导出'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('保存为文件'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('导出诊断包'), findsOneWidget);
      expect(find.textContaining('保存失败:'), findsOneWidget);
      expect(find.textContaining('磁盘不可写'), findsOneWidget);
      expect(
        model.diagnostics.events.any(
          (e) => e.event == 'debug_export_file_failed',
        ),
        isTrue,
      );
    });

    testWidgets('导出弹窗复制失败时在弹窗内直接展示错误提示并记录事件', (tester) async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') {
              throw PlatformException(code: 'CLIPBOARD_BUSY', message: '剪贴板占用');
            }
            return null;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });

      final model = buildModel();
      addTearDown(model.dispose);
      await tester.pumpWidget(wrap(DebugPage(model: model)));
      await tester.pumpAndSettle();

      await tester.tap(find.text('导出'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('复制'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('导出诊断包'), findsOneWidget);
      expect(find.textContaining('复制失败:'), findsOneWidget);
      expect(
        model.diagnostics.events.any(
          (e) => e.event == 'debug_export_copy_failed',
        ),
        isTrue,
      );
    });

    testWidgets('导出弹窗调用系统保存器：保存成功关闭弹窗，用户取消时留在弹窗且不报错', (tester) async {
      final gateway = FakeFileExportGateway(cancelled: true);
      final model = AppModel(
        service: ScheduleService(
          credentials: InMemoryCredentialStore(),
          cookieStorage: FakeSessionRepository(),
          backendFactory: (_) => FakeBackend(),
          baseUrl: 'https://jw.example.edu.cn/jwglxt',
        ),
        preferences: Preferences.inMemory(),
        schoolBaseUrl: 'https://jw.example.edu.cn/jwglxt',
        fileExportGateway: gateway,
      );
      addTearDown(model.dispose);
      await tester.pumpWidget(wrap(DebugPage(model: model)));
      await tester.pumpAndSettle();

      await tester.tap(find.text('导出'));
      await tester.pumpAndSettle();

      // 用户取消：抽屉保持打开，不显示错误也不写错误事件。
      await tester.tap(find.text('保存为文件'));
      await tester.pumpAndSettle();
      expect(gateway.callCount, 1);
      expect(gateway.lastMimeType, 'application/json');
      expect(gateway.lastFileName, endsWith('.json'));
      expect(find.text('导出诊断包'), findsOneWidget);
      expect(find.textContaining('保存失败:'), findsNothing);

      // 用户确认保存（如 Android SAF 返回展示文件名）：关闭抽屉并提示已保存。
      gateway
        ..cancelled = false
        ..nextLocation = 'qustschedule-diag-custom.json';
      await tester.tap(find.text('保存为文件'));
      await tester.pumpAndSettle();
      expect(gateway.callCount, 2);
      expect(find.text('导出诊断包'), findsNothing);
      expect(find.text('已保存: qustschedule-diag-custom.json'), findsOneWidget);
      final decoded = jsonDecode(gateway.lastContent!) as Map<String, dynamic>;
      expect(decoded['exportedAt'], isA<String>());
    });

    test('MethodChannelFileExportGateway 透传参数并区分保存与取消', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      const channel = MethodChannelFileExportGateway.defaultChannel;
      String? reply = 'qustschedule-diag.json';
      Map<Object?, Object?>? lastArgs;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            expect(call.method, 'saveTextFile');
            lastArgs = call.arguments as Map<Object?, Object?>;
            return reply;
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      const gateway = MethodChannelFileExportGateway();
      final saved = await gateway.saveTextFile(
        fileName: 'a.json',
        mimeType: 'application/json',
        content: '{"ok":true}',
      );
      expect(saved.cancelled, isFalse);
      expect(saved.location, 'qustschedule-diag.json');
      expect(lastArgs?['fileName'], 'a.json');
      expect(lastArgs?['mimeType'], 'application/json');
      expect(lastArgs?['content'], '{"ok":true}');

      reply = null;
      final cancelled = await gateway.saveTextFile(
        fileName: 'a.json',
        mimeType: 'application/json',
        content: '{"ok":true}',
      );
      expect(cancelled.cancelled, isTrue);
      expect(cancelled.location, isNull);
    });

    testWidgets('统一时间线合流展示 HTTP 与诊断事件，新增事件实时刷新且支持仅异常过滤', (tester) async {
      final model = buildModel();
      model.session.requestLog.add(
        const RequestLog(
          method: 'GET',
          url: 'https://jw.example.edu.cn/jwglxt/ok',
          status: 200,
          purpose: RequestPurpose.query,
          timestampMs: 1000,
        ),
      );
      model.session.requestLog.add(
        const RequestLog(
          method: 'POST',
          url: 'https://jw.example.edu.cn/jwglxt/fail',
          status: 500,
          purpose: RequestPurpose.auth,
          issue: '服务器异常',
          timestampMs: 2000,
        ),
      );

      await tester.pumpWidget(wrap(DebugPage(model: model)));
      await tester.pumpAndSettle();

      await tester.tap(find.text('请求与事件'));
      await tester.pumpAndSettle();

      expect(find.textContaining('服务器异常'), findsOneWidget);
      expect(find.textContaining('/jwglxt/ok'), findsOneWidget);

      // 运行时新写入事件：无需重新进入页面即可实时出现。
      model.diagnostics.record(
        DiagnosticCategory.auth,
        'live_relogin_failed',
        level: DiagLevel.error,
        message: '实时重登失败',
      );
      await tester.pump();
      expect(find.textContaining('live_relogin_failed'), findsOneWidget);

      // 切换「仅异常」过滤掉正常 200 请求，保留 500 请求与 error 事件。
      await tester.tap(find.text('仅异常'));
      await tester.pumpAndSettle();
      expect(find.textContaining('/jwglxt/ok'), findsNothing);
      expect(find.textContaining('服务器异常'), findsOneWidget);
      expect(find.textContaining('live_relogin_failed'), findsOneWidget);
    });

    testWidgets('DebugPage 原始行折叠态不生成缩进 JSON，展开后才懒格式化', (tester) async {
      const baseUrl = 'https://jw.example.edu.cn/jwglxt';
      final backend = FakeBackend();
      backend.lastScheduleRawBody = '{"kbList":[]}';
      backend.lastScheduleRows = List<Map<String, dynamic>>.generate(
        25,
        (i) => <String, dynamic>{
          'kcmc': '课程_$i',
          'xqj': '1',
          'jcs': '1-2',
          'zcd': '1-16周',
          'uniqueMarker': 'SECRET_INDENT_MARKER_$i',
        },
      );
      final repo = FakeSessionRepository(snapshotOf(baseUrl));
      final creds = InMemoryCredentialStore();
      final model = AppModel(
        service: ScheduleService(
          credentials: creds,
          cookieStorage: repo,
          backendFactory: (_) => backend,
          baseUrl: baseUrl,
        ),
        repository: repo,
        credentials: creds,
        preferences: Preferences.inMemory(),
        scheduleCache: FakeScheduleCache(
          CachedSchedule(
            baseUrl: baseUrl,
            schedule: sampleSchedule(),
            fetchedAt: DateTime.now(),
          ),
        ),
        examCache: InMemoryExamCache(),
        gradesCache: InMemoryGradesCache(),
        schoolBaseUrl: baseUrl,
      );
      addTearDown(model.dispose);
      await model.boot();
      await model.loadScheduleForTest();

      await tester.pumpWidget(wrap(DebugPage(model: model)));
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(Tab, '课表与学业'));
      await tester.pumpAndSettle();

      // 折叠态看不到内部缩进字段名。
      expect(find.textContaining('SECRET_INDENT_MARKER_0'), findsNothing);
      expect(find.text('复制这行 JSON'), findsNothing);

      await tester.tap(find.textContaining('课程_0').first);
      await tester.pumpAndSettle();

      expect(find.textContaining('SECRET_INDENT_MARKER_0'), findsOneWidget);
      expect(find.text('复制这行 JSON'), findsOneWidget);
    });

    testWidgets('Q4=A：正式版隐藏破坏性排障按钮并保留只读诊断与导出，调试版保留全部按钮', (tester) async {
      final model = buildModel();
      final reminders = ReminderService(
        model: model,
        gateway: FakeReminderGateway(),
      );
      final widgets = DesktopWidgetService(
        model: model,
        gateway: FakeDesktopWidgetGateway(),
      );
      addTearDown(() {
        reminders.dispose();
        widgets.dispose();
        model.dispose();
      });

      // 1) 正式版（showDestructiveTools: false）：移除高危破坏性按钮，保留安全诊断与导出
      await tester.pumpWidget(
        wrap(
          DebugPage(
            model: model,
            reminders: reminders,
            desktopWidgets: widgets,
            showDestructiveTools: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final overviewScrollable = find.descendant(
        of: find.byType(ListView),
        matching: find.byType(Scrollable),
      );
      await tester.scrollUntilVisible(
        find.text('快捷调试工具箱'),
        200,
        scrollable: overviewScrollable.first,
      );
      expect(find.text('导出'), findsOneWidget);
      expect(find.text('静默双线同步'), findsOneWidget);
      expect(find.text('校验会话身份'), findsOneWidget);
      expect(find.text('清除学业数据'), findsNothing);
      expect(find.text('清除 Cookie 测重登'), findsNothing);

      await tester.tap(find.widgetWithText(Tab, '提醒与小组件'));
      await tester.pumpAndSettle();
      expect(find.text('强制重排'), findsOneWidget);
      expect(find.text('强停流体云'), findsNothing);
      await tester.scrollUntilVisible(
        find.text('强推快照'),
        200,
        scrollable: overviewScrollable.first,
      );
      expect(find.text('强推快照'), findsOneWidget);
      expect(find.text('清空原生快照'), findsNothing);

      // 2) 调试版（showDestructiveTools: true）：仍保留全部破坏性测试按钮
      await tester.pumpWidget(
        wrap(
          DebugPage(
            model: model,
            reminders: reminders,
            desktopWidgets: widgets,
            showDestructiveTools: true,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(Tab, '概览'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('清除 Cookie 测重登'),
        200,
        scrollable: overviewScrollable.first,
      );
      expect(find.text('清除学业数据'), findsOneWidget);
      expect(find.text('清除 Cookie 测重登'), findsOneWidget);

      await tester.tap(find.widgetWithText(Tab, '提醒与小组件'));
      await tester.pumpAndSettle();
      expect(find.text('强停流体云'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('清空原生快照'),
        200,
        scrollable: overviewScrollable.first,
      );
      expect(find.text('清空原生快照'), findsOneWidget);
    });

    test(
      'redactSensitiveText 脱敏 JSON 敏感键且不误伤 HH:mm:ss；导出轮转仅删本应用前缀文件',
      () async {
        final redacted = redactSensitiveText(
          '{"password":"secret123","csrftoken":"tok_abc","time":"12:mm:34","fmt":"HH:mm:ss"}',
        );
        expect(redacted, contains('"password":"[REDACTED]"'));
        expect(redacted, contains('"csrftoken":"[REDACTED]"'));
        expect(redacted, contains('HH:mm:ss'));

        final dir = await Directory.systemTemp.createTemp('qust_diag_rotate_');
        addTearDown(() async {
          if (dir.existsSync()) await dir.delete(recursive: true);
        });
        final diagDir = Directory('${dir.path}/diagnostics')..createSync();
        final unrelated = File('${diagDir.path}/other-app-config.json')
          ..writeAsStringSync('{"keep":true}');
        for (var i = 0; i < DiagnosticController.maxExportFiles + 1; i++) {
          File('${diagDir.path}/qustschedule-diag-20260101-00000$i.json')
              .writeAsStringSync('{"old":$i}');
        }
        final ctrl = DiagnosticController();
        addTearDown(ctrl.dispose);
        await ctrl.exportReportToFile('{"latest":true}', directory: dir);
        expect(unrelated.existsSync(), isTrue);
        final keptExports = diagDir
            .listSync()
            .whereType<File>()
            .where(
              (f) => f.path
                  .split(Platform.pathSeparator)
                  .last
                  .startsWith('qustschedule-diag-'),
            )
            .toList();
        expect(keptExports.length, DiagnosticController.maxExportFiles);
      },
    );

    test('诊断包导出开启脱敏时同步遮蔽 requestLog 与 events 中的学号与姓名', () async {
      void Function(RequestLog)? emitRequest;
      final backend = FakeBackend();
      final model = AppModel(
        service: ScheduleService(
          credentials: InMemoryCredentialStore(),
          cookieStorage: FakeSessionRepository(),
          backendFactory: (cfg) {
            emitRequest = cfg.onRequest;
            return backend;
          },
          baseUrl: 'https://jw.example.edu.cn/jwglxt',
        ),
        preferences: Preferences.inMemory(),
        examCache: InMemoryExamCache(),
        gradesCache: InMemoryGradesCache(),
        schoolBaseUrl: 'https://jw.example.edu.cn/jwglxt',
      );
      addTearDown(model.dispose);
      model.hydrateForTest(
        schedule: sampleSchedule('2026-2027-1'),
        studentId: '2024012345',
        studentName: '张小明',
      );
      await model.loadScheduleForTest();
      emitRequest?.call(
        const RequestLog(
          method: 'POST',
          url: 'https://jw.example.edu.cn/jwglxt/kbcx?xh=2024012345',
          status: 200,
          purpose: RequestPurpose.query,
          bodyPreview: '{"xsxx":{"XH":"2024012345","XM":"张小明"}}',
        ),
      );
      model.diagnostics.record(
        DiagnosticCategory.auth,
        'identity',
        message: '用户 张小明 (2024012345) 登录成功',
        data: const <String, Object?>{'user': '2024012345', 'name': '张小明'},
      );

      final snap = collectDiagnosticSnapshot(model: model, platform: 'windows');
      final exportedJson = jsonEncode(
        snap.toExportJson(redactPersonalInfo: true),
      );
      expect(exportedJson, isNot(contains('2024012345')));
      expect(exportedJson, isNot(contains('张小明')));
      expect(exportedJson, contains('2024****45'));
      expect(exportedJson, contains('张**'));
    });
  });
}

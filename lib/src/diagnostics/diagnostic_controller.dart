/// 诊断事件总线、跨会话轻量持久化与存储体检控制器。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show ChangeNotifier;

import '../preferences_repository.dart';
import '../safe_json_file.dart';
import '../schedule_service.dart';
import 'diagnostic_models.dart';

class DiagnosticController extends ChangeNotifier {
  DiagnosticController({String? sessionId})
    : sessionId =
          sessionId ?? DateTime.now().millisecondsSinceEpoch.toRadixString(36);

  static const int maxMemoryEvents = 250;
  static const int maxPersistedEventsPerSession = 120;
  static const int maxExportFiles = 5;

  final String sessionId;
  final List<DiagnosticEvent> _events = <DiagnosticEvent>[];
  List<DiagnosticEvent> _previousSessionEvents = const <DiagnosticEvent>[];

  int _nextId = 1;
  Directory? _supportDir;
  SafeJsonFile? _logFile;
  Timer? _flushTimer;
  bool _disposed = false;

  List<DiagnosticEvent> get events =>
      List<DiagnosticEvent>.unmodifiable(_events);

  List<DiagnosticEvent> get previousSessionEvents =>
      List<DiagnosticEvent>.unmodifiable(_previousSessionEvents);

  Directory? get supportDirectory => _supportDir;

  void record(
    DiagnosticCategory category,
    String event, {
    DiagLevel level = DiagLevel.info,
    String message = '',
    Map<String, Object?>? data,
  }) {
    if (_disposed) return;
    final sanitizedMessage = redactSensitiveText(message);
    final sanitizedData = data == null || data.isEmpty
        ? const <String, Object?>{}
        : redactSensitiveMap(data);
    final entry = DiagnosticEvent(
      id: _nextId++,
      sessionId: sessionId,
      timestampMs: DateTime.now().millisecondsSinceEpoch,
      level: level,
      category: category,
      event: event,
      message: sanitizedMessage,
      data: sanitizedData,
    );
    _events.add(entry);
    if (_events.length > maxMemoryEvents) {
      _events.removeRange(0, _events.length - maxMemoryEvents);
    }
    _scheduleFlush();
    notifyListeners();
  }

  Future<void> bindDirectory(Directory directory) async {
    if (_disposed) return;
    _supportDir = directory;
    final file = File(
      '${directory.path}${Platform.pathSeparator}debug-events.json',
    );
    final safeFile = SafeJsonFile(file, keepBackup: false);
    _logFile = safeFile;

    try {
      final res = await safeFile.readJson(isValid: (decoded) => decoded is Map);
      if (_disposed) return;
      final data = res.data;
      if (data is Map) {
        final currentList = data['current'];
        if (currentList is List) {
          final parsed = <DiagnosticEvent>[];
          for (final item in currentList) {
            if (item is Map<String, dynamic>) {
              parsed.add(DiagnosticEvent.fromJson(item));
            } else if (item is Map) {
              parsed.add(
                DiagnosticEvent.fromJson(item.map((k, v) => MapEntry('$k', v))),
              );
            }
          }
          if (parsed.isNotEmpty) {
            _previousSessionEvents = List<DiagnosticEvent>.unmodifiable(
              parsed.length > maxPersistedEventsPerSession
                  ? parsed.sublist(parsed.length - maxPersistedEventsPerSession)
                  : parsed,
            );
            notifyListeners();
          }
        }
      }
    } catch (_) {
      // 读取旧诊断日志失败绝不影响主流程
    }
    _scheduleFlush();
  }

  void _scheduleFlush() {
    if (_disposed || _logFile == null) return;
    _flushTimer?.cancel();
    _flushTimer = Timer(
      const Duration(milliseconds: 1200),
      () => unawaited(flushNow()),
    );
  }

  Future<void> flushNow() async {
    _flushTimer?.cancel();
    _flushTimer = null;
    final safeFile = _logFile;
    if (_disposed || safeFile == null) return;
    try {
      final tailCurrent = _events.length > maxPersistedEventsPerSession
          ? _events.sublist(_events.length - maxPersistedEventsPerSession)
          : List<DiagnosticEvent>.of(_events);
      final tailPrevious =
          _previousSessionEvents.length > maxPersistedEventsPerSession
          ? _previousSessionEvents.sublist(
              _previousSessionEvents.length - maxPersistedEventsPerSession,
            )
          : _previousSessionEvents;
      await safeFile.writeJson(
        () => <String, Object?>{
          'v': 1,
          'sessionId': sessionId,
          'updatedAtMs': DateTime.now().millisecondsSinceEpoch,
          'current': tailCurrent.map((e) => e.toJson()).toList(growable: false),
          'previous': tailPrevious
              .map((e) => e.toJson())
              .toList(growable: false),
        },
      );
    } catch (_) {
      // 落盘失败静默忽略
    }
  }

  void clearMemoryEvents() {
    if (_disposed) return;
    _events.clear();
    _scheduleFlush();
    notifyListeners();
  }

  Future<void> clearPersistedEvents() async {
    if (_disposed) return;
    _events.clear();
    _previousSessionEvents = const <DiagnosticEvent>[];
    _flushTimer?.cancel();
    _flushTimer = null;
    try {
      await _logFile?.clear();
    } catch (_) {}
    if (!_disposed) notifyListeners();
  }

  /// 异步检查持久化文件、备份文件与凭据键存在性（不读取密码明文）。
  Future<StorageInspectionReport> inspectStorage({
    required Preferences prefs,
    required ScheduleService service,
    required String account,
  }) async {
    final dir = _supportDir;
    const fileNames = <String>[
      'app_prefs.json',
      'zf-session.json',
      'zf-schedule-cache.json',
      'zf-exam-cache.json',
      'zf-grades-cache.json',
      'debug-events.json',
    ];

    final files = <StorageFileStatus>[];
    if (dir != null) {
      for (final name in fileNames) {
        final primary = File('${dir.path}${Platform.pathSeparator}$name');
        final backup = File('${primary.path}.bak');
        var exists = false;
        var bytes = 0;
        DateTime? modifiedAt;
        var hasBackup = false;
        var backupBytes = 0;
        try {
          exists = await primary.exists();
          if (exists) {
            final stat = await primary.stat();
            bytes = stat.size;
            modifiedAt = stat.modified;
          }
          hasBackup = await backup.exists();
          if (hasBackup) {
            backupBytes = await backup.length();
          }
        } catch (_) {}
        files.add(
          StorageFileStatus(
            fileName: name,
            exists: exists,
            bytes: bytes,
            modifiedAt: modifiedAt,
            hasBackup: hasBackup,
            backupBytes: backupBytes,
            note: name == 'app_prefs.json' && prefs.didResetFromCorruption
                ? '曾因损坏自动重置'
                : '',
          ),
        );
      }
    }

    var canonicalPresent = false;
    var fallbackPresent = false;
    try {
      final canonicalKey = service.canonicalAccountKeyForDebug(
        username: account,
      );
      canonicalPresent = await service.credentials.has(canonicalKey);
      if (!canonicalPresent) {
        for (final key in service.fallbackAccountKeysForDebug(
          username: account,
        )) {
          if (await service.credentials.has(key)) {
            fallbackPresent = true;
            break;
          }
        }
      }
    } catch (_) {}

    final matchedKind = canonicalPresent
        ? 'canonical'
        : (fallbackPresent ? 'fallback' : 'none');

    return StorageInspectionReport(
      directoryPath: dir?.path ?? '',
      files: List<StorageFileStatus>.unmodifiable(files),
      credentials: CredentialPresenceReport(
        canonicalPresent: canonicalPresent,
        fallbackPresent: fallbackPresent,
        matchedKind: matchedKind,
      ),
      preferencesCorrupted: prefs.didResetFromCorruption,
    );
  }

  /// 将 JSON 诊断包写入本地 `diagnostics/` 目录并保留最近 5 份。
  Future<String> exportReportToFile(
    String content, {
    Directory? directory,
  }) async {
    final baseDir = directory ?? _supportDir;
    if (baseDir == null) {
      throw StateError('应用支持目录尚未就绪');
    }
    final outDir = Directory(
      '${baseDir.path}${Platform.pathSeparator}diagnostics',
    );
    await outDir.create(recursive: true);

    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final stamp =
        '${now.year}${two(now.month)}${two(now.day)}-${two(now.hour)}${two(now.minute)}${two(now.second)}';
    final file = File(
      '${outDir.path}${Platform.pathSeparator}qustschedule-diag-$stamp.json',
    );
    await file.writeAsString(content, encoding: utf8, flush: true);

    try {
      final existing = <File>[];
      await for (final entity in outDir.list(followLinks: false)) {
        if (entity is File && entity.path.endsWith('.json')) {
          existing.add(entity);
        }
      }
      if (existing.length > maxExportFiles) {
        existing.sort((a, b) => a.path.compareTo(b.path));
        for (var i = 0; i < existing.length - maxExportFiles; i++) {
          await existing[i].delete();
        }
      }
    } catch (_) {}

    return file.path;
  }

  @override
  void dispose() {
    _disposed = true;
    _flushTimer?.cancel();
    _flushTimer = null;
    super.dispose();
  }
}

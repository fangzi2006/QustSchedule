/// 诊断事件总线、内存环形缓冲、跨会话持久化、存储体检与诊断包导出。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import '../preferences_repository.dart';
import '../safe_json_file.dart';
import '../schedule_service.dart';
import 'diagnostic_models.dart';
import 'file_export_gateway.dart';

class DiagnosticController extends ChangeNotifier {
  DiagnosticController({
    String? sessionId,
    this.exportDirectoryLoader,
    this.fileExportGateway,
    this.persistNonErrorEvents = kDebugMode,
    this.flushDelay = _defaultFlushDelay,
  }) : sessionId = sessionId ?? _defaultSessionId();

  static const int maxMemoryEvents = 250;
  static const int maxPersistedEventsPerSession = 120;
  static const int maxExportFiles = 5;
  static const Duration _defaultFlushDelay = Duration(seconds: 2);

  final String sessionId;
  final Future<Directory?> Function()? exportDirectoryLoader;
  final FileExportGateway? fileExportGateway;

  /// 是否对非 `error` 级事件（`info` / `warning`）启用 2s 防抖自动写盘。
  ///
  /// 正式版与 Profile 默认 `false`，仅保留 250 条内存环形缓冲供诊断页与导出使用，
  /// 仅在发生 `error` 级异常或显式调用 [flushNow] 时写盘 `debug-events.json`；
  /// 调试模式（`kDebugMode`）默认 `true`。
  final bool persistNonErrorEvents;
  final Duration flushDelay;
  int _seq = 0;
  final List<DiagnosticEvent> _events = <DiagnosticEvent>[];
  List<DiagnosticEvent> _previousSessionEvents = const <DiagnosticEvent>[];
  Directory? _supportDir;
  SafeJsonFile? _logFile;
  Timer? _flushTimer;
  bool _dirtyForAutoFlush = false;
  bool _notifyScheduled = false;
  bool _disposed = false;

  /// 当前是否存在待自动落盘的诊断事件（正式版仅 `error` 级事件触发）。
  bool get hasPendingAutoFlush => _dirtyForAutoFlush;

  static String _defaultSessionId() =>
      DateTime.now().millisecondsSinceEpoch.toRadixString(36);

  List<DiagnosticEvent> get events =>
      List<DiagnosticEvent>.unmodifiable(_events);

  List<DiagnosticEvent> get previousSessionEvents => _previousSessionEvents;

  Directory? get supportDirectory => _supportDir;

  Future<void> bindDirectory(Directory dir) async {
    if (_disposed) return;
    _supportDir = dir;
    final file = SafeJsonFile(
      File('${dir.path}${Platform.pathSeparator}debug-events.json'),
      keepBackup: false,
    );
    await _loadPreviousSession(file);
    if (_disposed) return;
    _logFile = file;
    if (_dirtyForAutoFlush) _scheduleFlush();
  }

  Future<void> _loadPreviousSession(SafeJsonFile file) async {
    if (_disposed) return;
    final res = await file.readJson(isValid: (d) => d is Map);
    if (_disposed || res.data is! Map) return;
    final map = Map<String, dynamic>.from(res.data as Map);
    final savedSessionId = map['currentSessionId'] as String?;
    final raw = savedSessionId != null && savedSessionId != sessionId
        ? map['currentEvents']
        : map['previousEvents'];
    if (raw is List) {
      _previousSessionEvents = raw
          .whereType<Map<Object?, Object?>>()
          .map(
            (e) => DiagnosticEvent.fromJson(
              Map<String, Object?>.from(e.cast<String, Object?>()),
            ),
          )
          .toList(growable: false);
      notifyListeners();
    }
  }

  void record(
    DiagnosticCategory category,
    String event, {
    DiagLevel level = DiagLevel.info,
    String message = '',
    Map<String, Object?> data = const <String, Object?>{},
  }) {
    if (_disposed) return;
    _events.add(
      DiagnosticEvent(
        id: ++_seq,
        sessionId: sessionId,
        timestampMs: DateTime.now().millisecondsSinceEpoch,
        level: level,
        category: category,
        event: event,
        message: redactSensitiveText(message),
        data: data.isEmpty
            ? const <String, Object?>{}
            : redactSensitiveMap(data),
      ),
    );
    if (_events.length > maxMemoryEvents) {
      _events.removeRange(0, _events.length - maxMemoryEvents);
    }
    _notifySafely();
    if (level == DiagLevel.error || persistNonErrorEvents) {
      _dirtyForAutoFlush = true;
      _scheduleFlush();
    }
  }

  void _notifySafely() {
    if (_disposed || !hasListeners) return;
    try {
      if (SchedulerBinding.instance.schedulerPhase ==
          SchedulerPhase.persistentCallbacks) {
        if (_notifyScheduled) return;
        _notifyScheduled = true;
        SchedulerBinding.instance.addPostFrameCallback((_) {
          _notifyScheduled = false;
          if (!_disposed && hasListeners) notifyListeners();
        });
        return;
      }
    } on Error {
      // 纯 Dart 单测未初始化 SchedulerBinding，直接同步通知。
    }
    notifyListeners();
  }

  void recordError(
    DiagnosticCategory category,
    String event,
    Object error, {
    StackTrace? stackTrace,
    String message = '',
  }) {
    final stack = stackTrace?.toString() ?? '';
    final lines = stack.isEmpty
        ? const <String>[]
        : stack.split('\n').take(6).toList(growable: false);
    record(
      category,
      event,
      level: DiagLevel.error,
      message: message.isEmpty ? '$error' : message,
      data: <String, Object?>{
        'error': '$error',
        if (lines.isNotEmpty) 'stack': lines,
      },
    );
  }

  void _scheduleFlush() {
    if (_logFile == null || _disposed) return;
    _flushTimer?.cancel();
    _flushTimer = Timer(flushDelay, () => unawaited(flushNow()));
  }

  /// 若当前存在待自动落盘的事件（如正式版 `error` 级异常或调试模式事件）则立即落盘；
  /// 正式版仅记录 `info` / `warning` 时为零 I/O 空转。
  Future<void> flushIfDirty() {
    if (!_dirtyForAutoFlush || _logFile == null || _disposed) {
      return Future<void>.value();
    }
    return flushNow();
  }

  Future<void> flushNow() async {
    _flushTimer?.cancel();
    _flushTimer = null;
    final file = _logFile;
    if (file == null || _disposed) return;
    _dirtyForAutoFlush = false;
    final currentSlice = _events.length > maxPersistedEventsPerSession
        ? _events.sublist(_events.length - maxPersistedEventsPerSession)
        : List<DiagnosticEvent>.of(_events);
    final prevSlice =
        _previousSessionEvents.length > maxPersistedEventsPerSession
        ? _previousSessionEvents.sublist(
            _previousSessionEvents.length - maxPersistedEventsPerSession,
          )
        : _previousSessionEvents;
    try {
      await file.writeJson(
        () => <String, Object?>{
          'schemaVersion': 1,
          'currentSessionId': sessionId,
          'updatedAtMs': DateTime.now().millisecondsSinceEpoch,
          'currentEvents': currentSlice
              .map((e) => e.toJson())
              .toList(growable: false),
          'previousEvents': prevSlice
              .map((e) => e.toJson())
              .toList(growable: false),
        },
      );
    } catch (_) {}
  }

  void clearMemoryEvents() {
    if (_disposed) return;
    _events.clear();
    _dirtyForAutoFlush = false;
    _flushTimer?.cancel();
    _flushTimer = null;
    notifyListeners();
  }

  Future<void> clearPersistedEvents() async {
    if (_disposed) return;
    _events.clear();
    _previousSessionEvents = const <DiagnosticEvent>[];
    _dirtyForAutoFlush = false;
    _flushTimer?.cancel();
    _flushTimer = null;
    try {
      await _logFile?.clear();
    } catch (_) {}
    if (!_disposed) notifyListeners();
  }

  Future<Directory?> _resolveExportDirectory() async {
    final loader = exportDirectoryLoader;
    if (loader != null) {
      final dir = await loader();
      if (dir != null) return dir;
    }
    return _supportDir;
  }

  /// 轻量扫描本地数据文件与凭据键存在性（绝不读取密码明文）。
  Future<Map<String, Object?>> inspectStorage({
    required Preferences prefs,
    required ScheduleService service,
    required String account,
  }) async {
    final dir = _supportDir;
    const names = <String>[
      'app_prefs.json',
      'zf-session.json',
      'zf-schedule-cache.json',
      'zf-exam-cache.json',
      'zf-grades-cache.json',
      'debug-events.json',
    ];
    final files = <Map<String, Object?>>[];
    if (dir != null) {
      for (final name in names) {
        final f = File('${dir.path}${Platform.pathSeparator}$name');
        final bak = File('${f.path}.bak');
        var exists = false;
        var bytes = 0;
        var hasBak = false;
        try {
          exists = await f.exists();
          if (exists) bytes = await f.length();
          hasBak = await bak.exists();
        } catch (_) {}
        files.add(<String, Object?>{
          'file': name,
          'exists': exists,
          'bytes': bytes,
          'hasBackup': hasBak,
        });
      }
      final overlaysDir = Directory(
        '${dir.path}${Platform.pathSeparator}schedule_overlays',
      );
      try {
        if (await overlaysDir.exists()) {
          await for (final entity in overlaysDir.list()) {
            if (entity is! File || !entity.path.endsWith('.json')) continue;
            final baseName = entity.uri.pathSegments.last;
            final bytes = await entity.length();
            final hasBak = await File('${entity.path}.bak').exists();
            files.add(<String, Object?>{
              'file': 'schedule_overlays/$baseName',
              'exists': true,
              'bytes': bytes,
              'hasBackup': hasBak,
            });
          }
        }
      } catch (_) {}
    }

    var matched = 'none';
    try {
      if (await service.credentials.has(
        service.canonicalAccountKeyForDebug(username: account),
      )) {
        matched = 'canonical';
      } else {
        for (final k in service.fallbackAccountKeysForDebug(
          username: account,
        )) {
          if (await service.credentials.has(k)) {
            matched = 'fallback';
            break;
          }
        }
      }
    } catch (_) {}

    return <String, Object?>{
      'directory': dir?.path ?? '',
      'preferencesCorrupted': prefs.didResetFromCorruption,
      'credentialMatchedKind': matched,
      'files': files,
    };
  }

  /// 生成标准诊断包文件名（如 `qustschedule-diag-20261204-095100.json`）。
  static String buildExportFileName([DateTime? now]) {
    final dt = now ?? DateTime.now();
    String p2(int v) => v.toString().padLeft(2, '0');
    final stamp =
        '${dt.year}${p2(dt.month)}${p2(dt.day)}-${p2(dt.hour)}${p2(dt.minute)}${p2(dt.second)}';
    return 'qustschedule-diag-$stamp.json';
  }

  /// 调用系统「另存为」界面让用户自选保存位置（Android SAF / Windows 原生保存框）。
  ///
  /// 未注入 [fileExportGateway] 时回退到本地目录导出 [exportReportToFile]。
  Future<FileExportResult> exportReportWithPicker(String content) async {
    final gateway = fileExportGateway;
    if (gateway != null) {
      return gateway.saveTextFile(
        fileName: buildExportFileName(),
        mimeType: 'application/json',
        content: content,
      );
    }
    final path = await exportReportToFile(content);
    return FileExportResult.saved(path);
  }

  /// 将诊断 JSON 写入 `diagnostics/` 并保留最近 5 份，返回文件路径。
  Future<String> exportReportToFile(
    String content, {
    Directory? directory,
  }) async {
    final baseDir = directory ?? await _resolveExportDirectory();
    if (baseDir == null) throw StateError('导出目录尚未就绪');
    final outDir = Directory(
      '${baseDir.path}${Platform.pathSeparator}diagnostics',
    );
    await outDir.create(recursive: true);

    final file = File(
      '${outDir.path}${Platform.pathSeparator}${buildExportFileName()}',
    );
    await file.writeAsString(content, encoding: utf8, flush: true);

    try {
      final existing = <File>[
        await for (final e in outDir.list(followLinks: false))
          if (e is File && _isDiagnosticExportFile(e.path)) e,
      ]..sort((a, b) => a.path.compareTo(b.path));
      for (var i = 0; i < existing.length - maxExportFiles; i++) {
        await existing[i].delete();
      }
    } catch (_) {}
    return file.path;
  }

  static bool _isDiagnosticExportFile(String path) {
    final normalized = path.replaceAll('\\', '/');
    final name = normalized.substring(normalized.lastIndexOf('/') + 1);
    return name.startsWith('qustschedule-diag-') && name.endsWith('.json');
  }

  @override
  void dispose() {
    _disposed = true;
    _dirtyForAutoFlush = false;
    _flushTimer?.cancel();
    _flushTimer = null;
    super.dispose();
  }
}

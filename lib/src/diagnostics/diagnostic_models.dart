/// 诊断中心纯 Dart 数据模型与隐私脱敏工具。
///
/// 零 Flutter 与 `dart:io` 依赖，可直接运行于后台 Isolate 与纯 Dart 单测。
library;

enum DiagLevel { info, warning, error }

enum DiagnosticCategory {
  app,
  auth,
  network,
  schedule,
  academic,
  reminder,
  widget,
  updater,
  storage,
  error,
}

final class DiagnosticEvent {
  const DiagnosticEvent({
    required this.id,
    required this.sessionId,
    required this.timestampMs,
    required this.level,
    required this.category,
    required this.event,
    this.message = '',
    this.data = const <String, Object?>{},
  });

  final int id;
  final String sessionId;
  final int timestampMs;
  final DiagLevel level;
  final DiagnosticCategory category;
  final String event;
  final String message;
  final Map<String, Object?> data;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'sessionId': sessionId,
    'timestampMs': timestampMs,
    'level': level.name,
    'category': category.name,
    'event': event,
    if (message.isNotEmpty) 'message': message,
    if (data.isNotEmpty) 'data': data,
  };

  factory DiagnosticEvent.fromJson(Map<String, dynamic> json) {
    final levelName = json['level'] as String? ?? 'info';
    final catName = json['category'] as String? ?? 'app';
    final rawData = json['data'];
    return DiagnosticEvent(
      id: (json['id'] as num?)?.toInt() ?? 0,
      sessionId: json['sessionId'] as String? ?? '',
      timestampMs: (json['timestampMs'] as num?)?.toInt() ?? 0,
      level: DiagLevel.values.firstWhere(
        (e) => e.name == levelName,
        orElse: () => DiagLevel.info,
      ),
      category: DiagnosticCategory.values.firstWhere(
        (e) => e.name == catName,
        orElse: () => DiagnosticCategory.app,
      ),
      event: json['event'] as String? ?? '',
      message: json['message'] as String? ?? '',
      data: rawData is Map
          ? Map<String, Object?>.unmodifiable(
              rawData.map((k, v) => MapEntry('$k', v)),
            )
          : const <String, Object?>{},
    );
  }
}

enum HealthStatus { ok, warn, fail }

final class HealthCheckItem {
  const HealthCheckItem({
    required this.title,
    required this.status,
    required this.summary,
    this.detail = '',
  });

  final String title;
  final HealthStatus status;
  final String summary;
  final String detail;

  Map<String, Object?> toJson() => <String, Object?>{
    'title': title,
    'status': status.name,
    'summary': summary,
    if (detail.isNotEmpty) 'detail': detail,
  };
}

/// Cookie 元数据视图（严禁包含 Cookie 值）。
final class CookieMeta {
  const CookieMeta({
    required this.name,
    required this.domain,
    required this.path,
    required this.hostOnly,
    required this.secure,
    required this.httpOnly,
    this.expiresAt,
  });

  final String name;
  final String domain;
  final String path;
  final bool hostOnly;
  final bool secure;
  final bool httpOnly;
  final int? expiresAt;

  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    'domain': domain,
    'path': path,
    'hostOnly': hostOnly,
    'secure': secure,
    'httpOnly': httpOnly,
    if (expiresAt != null) 'expiresAt': expiresAt,
  };
}

final class StorageFileStatus {
  const StorageFileStatus({
    required this.fileName,
    required this.exists,
    required this.bytes,
    this.modifiedAt,
    this.hasBackup = false,
    this.backupBytes = 0,
    this.note = '',
  });

  final String fileName;
  final bool exists;
  final int bytes;
  final DateTime? modifiedAt;
  final bool hasBackup;
  final int backupBytes;
  final String note;

  Map<String, Object?> toJson() => <String, Object?>{
    'fileName': fileName,
    'exists': exists,
    'bytes': bytes,
    if (modifiedAt != null) 'modifiedAt': modifiedAt!.toIso8601String(),
    'hasBackup': hasBackup,
    if (hasBackup) 'backupBytes': backupBytes,
    if (note.isNotEmpty) 'note': note,
  };
}

final class CredentialPresenceReport {
  const CredentialPresenceReport({
    required this.canonicalPresent,
    required this.fallbackPresent,
    required this.matchedKind,
  });

  final bool canonicalPresent;
  final bool fallbackPresent;

  /// `'canonical'` | `'fallback'` | `'none'`
  final String matchedKind;

  Map<String, Object?> toJson() => <String, Object?>{
    'canonicalPresent': canonicalPresent,
    'fallbackPresent': fallbackPresent,
    'matchedKind': matchedKind,
  };
}

final class StorageInspectionReport {
  const StorageInspectionReport({
    required this.directoryPath,
    required this.files,
    required this.credentials,
    required this.preferencesCorrupted,
  });

  final String directoryPath;
  final List<StorageFileStatus> files;
  final CredentialPresenceReport credentials;
  final bool preferencesCorrupted;

  Map<String, Object?> toJson() => <String, Object?>{
    'directoryPath': directoryPath,
    'preferencesCorrupted': preferencesCorrupted,
    'credentials': credentials.toJson(),
    'files': files.map((f) => f.toJson()).toList(growable: false),
  };
}

final class DiagnosticExportOptions {
  const DiagnosticExportOptions({
    this.redactPersonalInfo = true,
    this.includeRawBodies = false,
    this.includePreviousSession = true,
  });

  final bool redactPersonalInfo;
  final bool includeRawBodies;
  final bool includePreviousSession;
}

// ---------------------------------------------------------------------------
// 隐私脱敏纯函数
// ---------------------------------------------------------------------------

final RegExp _sensitivePairRegex = RegExp(
  r'(password|passwd|pwd|mm|jsessionid|csrftoken|token|secret|cookie|set-cookie)\s*([:=])\s*["\x27]?([^"\x27\s;&,}\]]+)',
  caseSensitive: false,
);

const Set<String> _sensitiveKeys = <String>{
  'password',
  'passwd',
  'pwd',
  'mm',
  'cookie',
  'cookies',
  'set-cookie',
  'jsessionid',
  'csrftoken',
  'token',
  'secret',
  'authorization',
};

String redactStudentId(String value) {
  final trimmed = value.trim();
  if (trimmed.isEmpty) return '';
  if (trimmed.length <= 4) return '****';
  return '${trimmed.substring(0, 4)}****${trimmed.substring(trimmed.length - 2)}';
}

String redactStudentName(String value) {
  final trimmed = value.trim();
  if (trimmed.isEmpty) return '';
  return '${trimmed.substring(0, 1)}**';
}

String redactSensitiveText(String text) {
  if (text.isEmpty) return text;
  return text.replaceAllMapped(_sensitivePairRegex, (m) {
    final key = m.group(1) ?? '';
    final sep = m.group(2) ?? '=';
    return '$key$sep[REDACTED]';
  });
}

Object? _redactValue(String key, Object? value) {
  final lowerKey = key.trim().toLowerCase();
  if (_sensitiveKeys.contains(lowerKey) ||
      lowerKey.contains('password') ||
      lowerKey.contains('cookie') ||
      lowerKey.contains('secret')) {
    return '[REDACTED]';
  }
  if (value is Map) {
    return redactSensitiveMap(value.map((k, v) => MapEntry('$k', v)));
  }
  if (value is List) {
    return value.map((item) => _redactValue(key, item)).toList(growable: false);
  }
  if (value is String) {
    return redactSensitiveText(value);
  }
  return value;
}

Map<String, Object?> redactSensitiveMap(Map<String, Object?> source) {
  final result = <String, Object?>{};
  for (final entry in source.entries) {
    result[entry.key] = _redactValue(entry.key, entry.value);
  }
  return Map<String, Object?>.unmodifiable(result);
}

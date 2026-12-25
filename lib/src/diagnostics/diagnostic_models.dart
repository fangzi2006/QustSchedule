/// 诊断中心纯 Dart 数据模型与隐私脱敏工具。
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
    final rawData = json['data'];
    return DiagnosticEvent(
      id: (json['id'] as num?)?.toInt() ?? 0,
      sessionId: json['sessionId'] as String? ?? '',
      timestampMs: (json['timestampMs'] as num?)?.toInt() ?? 0,
      level: DiagLevel.values.firstWhere(
        (e) => e.name == json['level'],
        orElse: () => DiagLevel.info,
      ),
      category: DiagnosticCategory.values.firstWhere(
        (e) => e.name == json['category'],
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

// ---------------------------------------------------------------------------
// 隐私脱敏纯函数
// ---------------------------------------------------------------------------

final RegExp _sensitivePairRegex = RegExp(
  r'(?<![A-Za-z0-9_:])(password|passwd|pwd|mm|jsessionid|csrftoken|token|secret|cookie|set-cookie)(["\x27]?)\s*([:=])\s*(["\x27]?)([^"\x27\s;&,}\]]+)',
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
  return trimmed.isEmpty ? '' : '${trimmed.substring(0, 1)}**';
}

String redactSensitiveText(String text) {
  if (text.isEmpty) return text;
  return text.replaceAllMapped(
    _sensitivePairRegex,
    (m) =>
        '${m.group(1) ?? ''}${m.group(2) ?? ''}${m.group(3) ?? '='}${m.group(4) ?? ''}[REDACTED]',
  );
}

List<String> _prepareIdentifiers(Iterable<String> raw, int minLength) {
  final result =
      raw
          .map((e) => e.trim())
          .where((e) => e.length >= minLength)
          .toSet()
          .toList()
        ..sort((a, b) => b.length.compareTo(a.length));
  return result;
}

String _redactPreparedPersonalIdentifiers(
  String text,
  List<String> sortedIds,
  List<String> sortedNames,
) {
  var result = redactSensitiveText(text);
  if (result.isEmpty) return result;
  for (final id in sortedIds) {
    result = result.replaceAll(id, redactStudentId(id));
  }
  for (final name in sortedNames) {
    result = result.replaceAll(name, redactStudentName(name));
  }
  return result;
}

/// 在 [redactSensitiveText] 基础上进一步将已知学号与真实姓名替换为脱敏掩码。
String redactPersonalIdentifiers(
  String text, {
  Iterable<String> studentIds = const <String>[],
  Iterable<String> studentNames = const <String>[],
}) {
  return _redactPreparedPersonalIdentifiers(
    text,
    _prepareIdentifiers(studentIds, 3),
    _prepareIdentifiers(studentNames, 2),
  );
}

Object? _redactPersonalInJsonPrepared(
  Object? value,
  List<String> sortedIds,
  List<String> sortedNames,
) {
  if (value is String) {
    return _redactPreparedPersonalIdentifiers(value, sortedIds, sortedNames);
  }
  if (value is Map) {
    return <String, Object?>{
      for (final e in value.entries)
        '${e.key}': _redactPersonalInJsonPrepared(
          e.value,
          sortedIds,
          sortedNames,
        ),
    };
  }
  if (value is List) {
    return <Object?>[
      for (final item in value)
        _redactPersonalInJsonPrepared(item, sortedIds, sortedNames),
    ];
  }
  return value;
}

/// 递归对 JSON 结构中的字符串值应用个人学号/姓名与敏感凭据脱敏。
Object? redactPersonalInJson(
  Object? value, {
  Iterable<String> studentIds = const <String>[],
  Iterable<String> studentNames = const <String>[],
}) {
  return _redactPersonalInJsonPrepared(
    value,
    _prepareIdentifiers(studentIds, 3),
    _prepareIdentifiers(studentNames, 2),
  );
}

Object? _redactValue(String key, Object? value) {
  final k = key.trim().toLowerCase();
  if (_sensitiveKeys.contains(k) ||
      k.contains('password') ||
      k.contains('cookie') ||
      k.contains('secret')) {
    return '[REDACTED]';
  }
  if (value is Map) {
    return redactSensitiveMap(value.map((mk, mv) => MapEntry('$mk', mv)));
  }
  if (value is List) {
    return value.map((item) => _redactValue(key, item)).toList(growable: false);
  }
  return value is String ? redactSensitiveText(value) : value;
}

Map<String, Object?> redactSensitiveMap(Map<String, Object?> source) =>
    Map<String, Object?>.unmodifiable(<String, Object?>{
      for (final e in source.entries) e.key: _redactValue(e.key, e.value),
    });

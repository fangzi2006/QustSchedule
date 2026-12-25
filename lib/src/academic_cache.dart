/// 考试与成绩本地离线缓存。
///
/// 将考试与成绩按学期索引落盘持久化至应用程序私有数据目录：
///  - 考试缓存：`zf-exam-cache.json`
///  - 成绩缓存：`zf-grades-cache.json`
/// 支持按学期多版本持久化与冷启动 0 延迟秒开读取。
library;

import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:zf_academic/zf_academic.dart';

import 'safe_json_file.dart';

/// 按学期分桶持久化学业数据的共享安全文件读写器（委托 [TermJsonFileStore] 读穿缓存）。
class _TermJsonCacheStore<T> {
  _TermJsonCacheStore(File file, {required this.fromJson, required this.toJson})
    : _store = TermJsonFileStore(file);

  final TermJsonFileStore _store;
  final T Function(Map<String, dynamic> json) fromJson;
  final Map<String, dynamic> Function(T value) toJson;

  Future<T?> load(String termId) async {
    if (termId.isEmpty) return null;
    try {
      final hit = await _store.loadRaw(termId);
      final raw = hit.raw;
      if (raw == null) return null;
      return fromJson(raw);
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, T>> loadAll() async {
    try {
      final allRaw = await _store.loadAllRaw();
      final result = <String, T>{};
      allRaw.forEach((key, value) {
        try {
          result[key] = fromJson(value);
        } catch (_) {}
      });
      return result;
    } catch (_) {
      return <String, T>{};
    }
  }

  Future<void> saveTerm(String termId, T item) =>
      _store.updateRawTerm(termId, (_) => toJson(item));

  Future<void> updateTerm(String termId, T Function(T? existing) buildNext) =>
      _store.updateRawTerm(termId, (rawExisting) {
        T? existing;
        if (rawExisting != null) {
          try {
            existing = fromJson(rawExisting);
          } catch (_) {}
        }
        return toJson(buildNext(existing));
      });

  Future<void> clear() => _store.clear();
}

/// 已缓存的单学期考试数据。
class CachedTermExams {
  const CachedTermExams({
    required this.termId,
    required this.items,
    required this.fetchedAt,
  });

  final String termId;
  final List<ExamItem> items;
  final DateTime fetchedAt;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'termId': termId,
    'fetchedAt': fetchedAt.toIso8601String(),
    'items': items.map((e) => e.toJson()).toList(),
  };

  factory CachedTermExams.fromJson(Map<String, dynamic> json) {
    final termId = (json['termId'] as String?) ?? '';
    final fetchedAt =
        DateTime.tryParse((json['fetchedAt'] as String?) ?? '') ??
        DateTime.fromMillisecondsSinceEpoch(0);
    final rawItems = json['items'] as List<dynamic>? ?? const <dynamic>[];
    final items = <ExamItem>[
      for (final raw in rawItems)
        if (raw is Map<String, dynamic>) ExamItem.fromJson(raw),
    ];
    return CachedTermExams(termId: termId, items: items, fetchedAt: fetchedAt);
  }
}

/// 考试缓存存取契约。
abstract class ExamCache {
  Future<CachedTermExams?> load(String termId);

  Future<Map<String, CachedTermExams>> loadAll();

  Future<void> save(String termId, List<ExamItem> items);

  Future<void> clear();
}

/// 文件实现：app 私有目录下的 JSON 文件。
class FileExamCache implements ExamCache {
  FileExamCache._(File file) : this.fromFile(file);

  FileExamCache.fromFile(File file)
    : _store = _TermJsonCacheStore<CachedTermExams>(
        file,
        fromJson: CachedTermExams.fromJson,
        toJson: (item) => item.toJson(),
      );

  final _TermJsonCacheStore<CachedTermExams> _store;

  static Future<FileExamCache> open({
    String fileName = 'zf-exam-cache.json',
    Directory? directory,
  }) async {
    final targetDir = directory ?? await getApplicationSupportDirectory();
    return FileExamCache._(File('${targetDir.path}/$fileName'));
  }

  @override
  Future<CachedTermExams?> load(String termId) => _store.load(termId);

  @override
  Future<Map<String, CachedTermExams>> loadAll() => _store.loadAll();

  @override
  Future<void> save(String termId, List<ExamItem> items) => _store.saveTerm(
    termId,
    CachedTermExams(termId: termId, items: items, fetchedAt: DateTime.now()),
  );

  @override
  Future<void> clear() => _store.clear();
}

/// 占位实现：目录未初始化前使用。
class LateExamCache implements ExamCache {
  @override
  Future<CachedTermExams?> load(String termId) async => null;

  @override
  Future<Map<String, CachedTermExams>> loadAll() async =>
      const <String, CachedTermExams>{};

  @override
  Future<void> save(String termId, List<ExamItem> items) async {}

  @override
  Future<void> clear() async {}
}

/// 内存实现：测试用。
class InMemoryExamCache implements ExamCache {
  final Map<String, CachedTermExams> _data = <String, CachedTermExams>{};

  @override
  Future<CachedTermExams?> load(String termId) async => _data[termId];

  @override
  Future<Map<String, CachedTermExams>> loadAll() async =>
      Map<String, CachedTermExams>.unmodifiable(_data);

  @override
  Future<void> save(String termId, List<ExamItem> items) async {
    _data[termId] = CachedTermExams(
      termId: termId,
      items: items,
      fetchedAt: DateTime.now(),
    );
  }

  @override
  Future<void> clear() async => _data.clear();
}

// ---------------------------------------------------------------------------
// 成绩离线缓存
// ---------------------------------------------------------------------------

/// 已缓存的单学期成绩数据。
class CachedTermGrades {
  const CachedTermGrades({
    required this.termId,
    required this.items,
    required this.fetchedAt,
    this.isNotEvaluated = false,
  });

  final String termId;
  final List<GradeItem> items;
  final DateTime fetchedAt;
  final bool isNotEvaluated;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'termId': termId,
    'fetchedAt': fetchedAt.toIso8601String(),
    'isNotEvaluated': isNotEvaluated,
    'items': items.map((e) => e.toJson()).toList(),
  };

  factory CachedTermGrades.fromJson(Map<String, dynamic> json) {
    final termId = (json['termId'] as String?) ?? '';
    final fetchedAt =
        DateTime.tryParse((json['fetchedAt'] as String?) ?? '') ??
        DateTime.fromMillisecondsSinceEpoch(0);
    final isNotEvaluated = json['isNotEvaluated'] == true;
    final rawItems = json['items'] as List<dynamic>? ?? const <dynamic>[];
    final items = <GradeItem>[
      for (final raw in rawItems)
        if (raw is Map<String, dynamic>) GradeItem.fromJson(raw),
    ];
    return CachedTermGrades(
      termId: termId,
      items: items,
      fetchedAt: fetchedAt,
      isNotEvaluated: isNotEvaluated,
    );
  }
}

/// 成绩缓存存取契约。
abstract class GradesCache {
  Future<CachedTermGrades?> load(String termId);

  Future<Map<String, CachedTermGrades>> loadAll();

  Future<void> save(
    String termId,
    List<GradeItem> items, {
    bool isNotEvaluated = false,
  });

  /// 在保留既有已缓存成绩条目的前提下，原子标记指定学期为未评教状态。
  Future<void> markNotEvaluated(String termId);

  /// 原子更新指定学期中匹配条目的成绩分项缓存。
  Future<void> updateGradeComponents(
    String termId,
    bool Function(GradeItem item) matcher,
    List<GradeComponent> components,
  );

  Future<void> clear();
}

/// 文件实现：app 私有目录下的 JSON 文件。
class FileGradesCache implements GradesCache {
  FileGradesCache._(File file) : this.fromFile(file);

  FileGradesCache.fromFile(File file)
    : _store = _TermJsonCacheStore<CachedTermGrades>(
        file,
        fromJson: CachedTermGrades.fromJson,
        toJson: (item) => item.toJson(),
      );

  final _TermJsonCacheStore<CachedTermGrades> _store;

  static Future<FileGradesCache> open({
    String fileName = 'zf-grades-cache.json',
    Directory? directory,
  }) async {
    final targetDir = directory ?? await getApplicationSupportDirectory();
    return FileGradesCache._(File('${targetDir.path}/$fileName'));
  }

  @override
  Future<CachedTermGrades?> load(String termId) => _store.load(termId);

  @override
  Future<Map<String, CachedTermGrades>> loadAll() => _store.loadAll();

  @override
  Future<void> save(
    String termId,
    List<GradeItem> items, {
    bool isNotEvaluated = false,
  }) => _store.saveTerm(
    termId,
    CachedTermGrades(
      termId: termId,
      items: items,
      fetchedAt: DateTime.now(),
      isNotEvaluated: isNotEvaluated,
    ),
  );

  @override
  Future<void> markNotEvaluated(String termId) => _store.updateTerm(
    termId,
    (existing) => CachedTermGrades(
      termId: termId,
      items: existing?.items ?? const <GradeItem>[],
      fetchedAt: DateTime.now(),
      isNotEvaluated: true,
    ),
  );

  @override
  Future<void> updateGradeComponents(
    String termId,
    bool Function(GradeItem item) matcher,
    List<GradeComponent> components,
  ) => _store.updateTerm(termId, (existing) {
    final prevItems = existing?.items ?? const <GradeItem>[];
    final nextItems = _replaceGradeComponents(prevItems, matcher, components);
    return CachedTermGrades(
      termId: termId,
      items: nextItems,
      fetchedAt: existing?.fetchedAt ?? DateTime.now(),
      isNotEvaluated: existing?.isNotEvaluated ?? false,
    );
  });

  @override
  Future<void> clear() => _store.clear();
}

/// 占位实现：目录未初始化前使用。
class LateGradesCache implements GradesCache {
  @override
  Future<CachedTermGrades?> load(String termId) async => null;

  @override
  Future<Map<String, CachedTermGrades>> loadAll() async =>
      const <String, CachedTermGrades>{};

  @override
  Future<void> save(
    String termId,
    List<GradeItem> items, {
    bool isNotEvaluated = false,
  }) async {}

  @override
  Future<void> markNotEvaluated(String termId) async {}

  @override
  Future<void> updateGradeComponents(
    String termId,
    bool Function(GradeItem item) matcher,
    List<GradeComponent> components,
  ) async {}

  @override
  Future<void> clear() async {}
}

/// 内存实现：测试用。
class InMemoryGradesCache implements GradesCache {
  final Map<String, CachedTermGrades> _data = <String, CachedTermGrades>{};

  @override
  Future<CachedTermGrades?> load(String termId) async => _data[termId];

  @override
  Future<Map<String, CachedTermGrades>> loadAll() async =>
      Map<String, CachedTermGrades>.unmodifiable(_data);

  @override
  Future<void> save(
    String termId,
    List<GradeItem> items, {
    bool isNotEvaluated = false,
  }) async {
    _data[termId] = CachedTermGrades(
      termId: termId,
      items: items,
      fetchedAt: DateTime.now(),
      isNotEvaluated: isNotEvaluated,
    );
  }

  @override
  Future<void> markNotEvaluated(String termId) async {
    final existing = _data[termId];
    _data[termId] = CachedTermGrades(
      termId: termId,
      items: existing?.items ?? const <GradeItem>[],
      fetchedAt: DateTime.now(),
      isNotEvaluated: true,
    );
  }

  @override
  Future<void> updateGradeComponents(
    String termId,
    bool Function(GradeItem item) matcher,
    List<GradeComponent> components,
  ) async {
    final existing = _data[termId];
    if (existing == null) return;
    _data[termId] = CachedTermGrades(
      termId: termId,
      items: _replaceGradeComponents(existing.items, matcher, components),
      fetchedAt: existing.fetchedAt,
      isNotEvaluated: existing.isNotEvaluated,
    );
  }

  @override
  Future<void> clear() async => _data.clear();
}

List<GradeItem> _replaceGradeComponents(
  List<GradeItem> items,
  bool Function(GradeItem item) matcher,
  List<GradeComponent> components,
) {
  final frozen = List<GradeComponent>.unmodifiable(components);
  return <GradeItem>[
    for (final item in items)
      matcher(item) ? item.copyWith(components: frozen) : item,
  ];
}

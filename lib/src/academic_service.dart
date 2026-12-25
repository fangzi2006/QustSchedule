/// 学业服务业务编排层。
///
/// 负责考试查询、成绩查询、未评教状态流转、统计指标计算及离线缓存持久化。
library;

import 'package:zf_academic/zf_academic.dart';

import 'academic_cache.dart';
import 'schedule_service.dart';

/// 成绩与学分统计指标。
class GradeStats {
  final double averageGpa;
  final double totalCredits;
  final double passedCredits;
  final int totalCourses;
  final int passedCourses;

  const GradeStats({
    required this.averageGpa,
    required this.totalCredits,
    required this.passedCredits,
    required this.totalCourses,
    required this.passedCourses,
  });

  /// 等级制成绩中的及格字样（供绩点统计与成绩单着色共用）。
  static const List<String> passingScoreLabels = <String>[
    '通过',
    '合格',
    '优秀',
    '良好',
    '中等',
    '及格',
    '免修',
    '免考',
    'P',
    'p',
  ];

  /// 判断单门课程是否及格。
  static bool isGradePassed(GradeItem grade) {
    final numScore = grade.numericScore ?? double.tryParse(grade.rawScore);
    if (numScore != null && numScore >= 60.0) return true;
    if (passingScoreLabels.contains(grade.rawScore.trim())) return true;
    return grade.gradePoint != null && grade.gradePoint! > 0;
  }

  /// 依据教务原生数据计算加权平均绩点与通过门数。
  ///
  /// 严格遵循教务官方 `jd`（绩点），严禁客户端擅自臆测换算规则。
  static GradeStats calculate(List<GradeItem> grades) {
    if (grades.isEmpty) {
      return const GradeStats(
        averageGpa: 0.0,
        totalCredits: 0.0,
        passedCredits: 0.0,
        totalCourses: 0,
        passedCourses: 0,
      );
    }

    double totalWeightedGpa = 0.0;
    double gpaCredits = 0.0;
    double totalCredits = 0.0;
    double passedCredits = 0.0;
    int passedCount = 0;

    for (final grade in grades) {
      final cr = grade.credit;
      if (grade.gradePoint != null && cr > 0) {
        totalWeightedGpa += grade.gradePoint! * cr;
        gpaCredits += cr;
      }
      totalCredits += cr;

      if (isGradePassed(grade)) {
        passedCount++;
        passedCredits += cr;
      }
    }

    final avgGpa = gpaCredits > 0 ? (totalWeightedGpa / gpaCredits) : 0.0;
    return GradeStats(
      averageGpa: avgGpa,
      totalCredits: totalCredits,
      passedCredits: passedCredits,
      totalCourses: grades.length,
      passedCourses: passedCount,
    );
  }
}

/// 稳定标识单条成绩记录（不含 `classSectionId`，兼顾新旧缓存且隔离同课正常考与补考）。
String gradeDetailKey(GradeItem grade) =>
    '${grade.termId ?? ''}|${grade.courseCode}|'
    '${grade.courseName}|${grade.examNature}';

/// 成绩列表排序字段。
enum GradeSortField {
  original('默认排序', true),
  score('成绩', true),
  gradePoint('绩点', true),
  credit('学分', true),
  courseNature('课程性质', false);

  const GradeSortField(this.label, this.defaultDescending);

  final String label;
  final bool defaultDescending;
}

const Map<String, double> _gradeLabelWeight = <String, double>{
  'A+': 98,
  '优秀': 95,
  '优': 95,
  'A': 95,
  'A-': 90,
  'B+': 87,
  '良好': 85,
  '良': 85,
  'B': 85,
  'B-': 80,
  'C+': 77,
  '中等': 75,
  '中': 75,
  'C': 75,
  'C-': 70,
  '合格': 70,
  '通过': 70,
  '免修': 70,
  '免考': 70,
  'P': 70,
  'D+': 67,
  '及格': 65,
  'D': 65,
  'D-': 60,
  '不及格': 0,
  '不合格': 0,
  '不通过': 0,
  'F': 0,
};

double? _gradeScoreValue(GradeItem grade) {
  final n = grade.numericScore;
  if (n != null && !n.isNaN) return n;
  final s = grade.rawScore.trim();
  if (s.isEmpty) return null;
  final parsed = double.tryParse(s);
  if (parsed != null && !parsed.isNaN) return parsed;
  return _gradeLabelWeight[s] ?? _gradeLabelWeight[s.toUpperCase()];
}

int _cmpNullableNum(double? a, double? b, bool descending) {
  final aNull = a == null || a.isNaN;
  final bNull = b == null || b.isNaN;
  if (aNull && bNull) return 0;
  if (aNull) return 1;
  if (bNull) return -1;
  return descending ? b.compareTo(a) : a.compareTo(b);
}

int _cmpNonEmptyText(String a, String b, bool descending) {
  final ta = a.trim();
  final tb = b.trim();
  if (ta.isEmpty && tb.isEmpty) return 0;
  if (ta.isEmpty) return 1;
  if (tb.isEmpty) return -1;
  return descending ? tb.compareTo(ta) : ta.compareTo(tb);
}

/// 按指定字段对成绩列表排序（缺失值始终沉底；默认序或 `<= 1` 项零拷贝返回）。
List<GradeItem> sortGrades(
  List<GradeItem> grades, {
  required GradeSortField field,
  bool descending = true,
}) {
  if (field == GradeSortField.original || grades.length <= 1) return grades;
  final list = List<GradeItem>.of(grades, growable: false);
  list.sort((a, b) {
    final primary = switch (field) {
      GradeSortField.original => 0,
      GradeSortField.score => _cmpNullableNum(
        _gradeScoreValue(a),
        _gradeScoreValue(b),
        descending,
      ),
      GradeSortField.gradePoint => _cmpNullableNum(
        a.gradePoint,
        b.gradePoint,
        descending,
      ),
      GradeSortField.credit => _cmpNullableNum(a.credit, b.credit, descending),
      GradeSortField.courseNature => _cmpNonEmptyText(
        a.courseNature,
        b.courseNature,
        descending,
      ),
    };
    if (primary != 0) return primary;
    if (field != GradeSortField.score) {
      final byScore = _cmpNullableNum(
        _gradeScoreValue(a),
        _gradeScoreValue(b),
        true,
      );
      if (byScore != 0) return byScore;
    }
    if (field != GradeSortField.gradePoint) {
      final byJd = _cmpNullableNum(a.gradePoint, b.gradePoint, true);
      if (byJd != 0) return byJd;
    }
    if (field != GradeSortField.credit) {
      final byCredit = _cmpNullableNum(a.credit, b.credit, true);
      if (byCredit != 0) return byCredit;
    }
    final byName = a.courseName.compareTo(b.courseName);
    if (byName != 0) return byName;
    return a.examNature.compareTo(b.examNature);
  });
  return list;
}

/// 判断两条成绩的核心展示字段是否一致（忽略分项明细与内部 ID 元数据）。
bool isSameCoreGrade(GradeItem a, GradeItem b) =>
    a.courseName == b.courseName &&
    a.courseCode == b.courseCode &&
    a.credit == b.credit &&
    a.gradePoint == b.gradePoint &&
    a.rawScore == b.rawScore &&
    a.numericScore == b.numericScore &&
    a.courseNature == b.courseNature &&
    a.courseCategory == b.courseCategory &&
    a.examNature == b.examNature &&
    a.termId == b.termId;

/// 将批量分项与旧缓存中未变动课程的既有分项归并到主成绩列表。
///
/// - 优先按 [GradeItem.breakdownKey]（`termId|jxb_id`）匹配 `N305007` 批量分项；
/// - 若批量分项中的「总评」行成绩为空（如作弊/缺考/缓考），自动用主表 [GradeItem.rawScore] 补齐；
/// - 未命中批量分项（如补考或无 `N305007` 权限）时，若旧缓存中同一记录的成绩未变且已有分项，保留旧分项。
List<GradeItem> mergeGradeComponents({
  required List<GradeItem> grades,
  Map<String, List<GradeComponent>>? batchBreakdowns,
  List<GradeItem>? existingGrades,
}) {
  final existingByKey = <String, GradeItem>{
    if (existingGrades != null)
      for (final item in existingGrades) gradeDetailKey(item): item,
  };

  return <GradeItem>[
    for (final grade in grades)
      _attachComponents(
        grade: grade,
        batchBreakdowns: batchBreakdowns,
        existingByKey: existingByKey,
      ),
  ];
}

GradeItem _attachComponents({
  required GradeItem grade,
  required Map<String, List<GradeComponent>>? batchBreakdowns,
  required Map<String, GradeItem> existingByKey,
}) {
  final breakdownKey = grade.breakdownKey;
  final matched = (batchBreakdowns != null && breakdownKey.isNotEmpty)
      ? batchBreakdowns[breakdownKey]
      : null;
  if (matched != null && matched.isNotEmpty) {
    final normalized = List<GradeComponent>.unmodifiable(<GradeComponent>[
      for (final c in matched)
        if (c.name == '总评' && c.score.isEmpty && grade.rawScore.isNotEmpty)
          GradeComponent(name: c.name, weight: c.weight, score: grade.rawScore)
        else
          c,
    ]);
    return grade.copyWith(components: normalized);
  }

  final previous = existingByKey[gradeDetailKey(grade)];
  if (previous != null &&
      previous.components != null &&
      previous.rawScore == grade.rawScore &&
      previous.gradePoint == grade.gradePoint) {
    return grade.copyWith(components: previous.components);
  }
  return grade;
}

class AcademicService {
  final ScheduleService service;
  final ExamCache examCache;
  final GradesCache gradesCache;

  AcademicService({
    required this.service,
    required this.examCache,
    required this.gradesCache,
  });

  /// 抓取并缓存指定学期的考试安排。
  Future<List<ExamItem>> fetchExams(
    String termId, {
    bool Function()? shouldCache,
  }) async {
    final exams = await service.fetchExams(termId);
    if (shouldCache == null || shouldCache()) {
      await examCache.save(termId, exams);
    }
    return exams;
  }

  /// 抓取并缓存指定学期的成绩清单。
  ///
  /// 主成绩列表成功且非空时，静默附带拉取一次 `N305007` 批量分项并按 `termId|jxb_id` 对齐；
  /// 批量分项失败或无权限时静默降级，由单科展开时的 [fetchGradeDetails] 兜底。
  Future<List<GradeItem>> fetchGrades(
    String termId, {
    List<GradeItem>? existingGrades,
    bool Function()? shouldCache,
  }) async {
    try {
      final rawGrades = await service.fetchGrades(termId);
      Map<String, List<GradeComponent>>? breakdowns;
      if (rawGrades.isNotEmpty) {
        try {
          breakdowns = await service.fetchGradeBreakdowns(termId);
        } catch (_) {
          breakdowns = null;
        }
      }
      final grades = mergeGradeComponents(
        grades: rawGrades,
        batchBreakdowns: breakdowns,
        existingGrades: existingGrades,
      );
      if (shouldCache == null || shouldCache()) {
        await gradesCache.save(termId, grades, isNotEvaluated: false);
      }
      return grades;
    } on AcademicError catch (e) {
      if (e.code == ErrorCode.notEvaluated &&
          (shouldCache == null || shouldCache())) {
        await gradesCache.markNotEvaluated(termId);
      }
      rethrow;
    }
  }

  /// 备用单科查询：拉取单门课程的成绩分项（`N305005` `cjcx_cxCjxqGjh.html`）并回写本地缓存。
  Future<List<GradeComponent>> fetchGradeDetails(
    String termId,
    GradeItem grade, {
    bool Function()? shouldCache,
  }) async {
    final components = await service.fetchGradeDetails(grade);
    if (shouldCache == null || shouldCache()) {
      final targetKey = gradeDetailKey(grade);
      await gradesCache.updateGradeComponents(
        termId,
        (item) => gradeDetailKey(item) == targetKey,
        components,
      );
    }
    return components;
  }
}

// ---------------------------------------------------------------------------
// 学业（考试 / 成绩）同步变动摘要（只含科目与变动维度，不含具体分数/考场/时间值）
// ---------------------------------------------------------------------------

/// 学业同步后的精简变动摘要，供全局气泡展示。
class AcademicSyncSummary {
  const AcademicSyncSummary({
    required this.title,
    this.details = const <String>[],
    this.totalChanges = 0,
  });

  final String title;
  final List<String> details;
  final int totalChanges;

  Duration get suggestedDuration => (totalChanges <= 2 && details.length <= 2)
      ? const Duration(milliseconds: 3500)
      : const Duration(milliseconds: 4500);
}

const int _kMaxAcademicLines = 3;

Map<String, T> _indexByKey<T>(List<T> items, String Function(T) keyOf) {
  final map = <String, T>{};
  final counts = <String, int>{};
  for (final item in items) {
    final base = keyOf(item);
    final idx = counts[base] ?? 0;
    counts[base] = idx + 1;
    map[idx == 0 ? base : '$base#$idx'] = item;
  }
  return map;
}

String _joinSubjects(List<String> names) => names.length <= _kMaxAcademicLines
    ? names.join('、')
    : '${names.take(_kMaxAcademicLines).join('、')} 等 ${names.length} 门';

List<String> _capLines(List<String> items) => List<String>.unmodifiable(
  items.length <= _kMaxAcademicLines
      ? items
      : <String>[...items.take(_kMaxAcademicLines), '…等共 ${items.length} 项'],
);

String? _describeExamDiff(ExamItem prev, ExamItem next) {
  if (prev == next) return null;
  final name = next.courseName.trim().isNotEmpty
      ? next.courseName.trim()
      : prev.courseName.trim();
  final dims = <String>[
    if (prev.startTime != next.startTime ||
        prev.endTime != next.endTime ||
        prev.rawTimeStr.trim() != next.rawTimeStr.trim())
      '时间',
    if (prev.campus.trim() != next.campus.trim() ||
        prev.classroom.trim() != next.classroom.trim())
      '考场',
    if (prev.seatNumber.trim() != next.seatNumber.trim()) '座位',
  ];
  return dims.isEmpty ? '$name · 考试信息变动' : '$name · ${dims.join('、')}变动';
}

String _gradeLabel(GradeItem g) {
  final name = g.courseName.trim();
  final nature = g.examNature.trim();
  return nature.isNotEmpty && !nature.contains('正常') ? '$name($nature)' : name;
}

/// 对比新旧考试与成绩清单，生成精简变动摘要；无变动或无对比基准时返回 `null`。
AcademicSyncSummary? summarizeAcademicSyncChanges({
  required List<ExamItem>? existingExams,
  required List<ExamItem>? freshExams,
  required List<GradeItem>? existingGrades,
  required List<GradeItem>? freshGrades,
  required bool hasOldExams,
  required bool hasOldGrades,
  required bool isDebugCleared,
}) {
  final addedExams = <String>[];
  final removedExams = <String>[];
  final modExams = <String>[];
  if ((hasOldExams || isDebugCleared) && freshExams != null) {
    final prev = _indexByKey(
      existingExams ?? const <ExamItem>[],
      (e) => '${e.courseName.trim()}|${e.examType.trim()}',
    );
    final next = _indexByKey(
      freshExams,
      (e) => '${e.courseName.trim()}|${e.examType.trim()}',
    );
    for (final e in next.entries) {
      final old = prev[e.key];
      if (old == null) {
        addedExams.add(e.value.courseName.trim());
      } else {
        final diff = _describeExamDiff(old, e.value);
        if (diff != null) modExams.add(diff);
      }
    }
    for (final e in prev.entries) {
      if (!next.containsKey(e.key)) removedExams.add(e.value.courseName.trim());
    }
  }

  final addedGrades = <String>[];
  final removedGrades = <String>[];
  final modGrades = <String>[];
  if ((hasOldGrades || isDebugCleared) && freshGrades != null) {
    final prev = _indexByKey(
      existingGrades ?? const <GradeItem>[],
      gradeDetailKey,
    );
    final next = _indexByKey(freshGrades, gradeDetailKey);
    for (final e in next.entries) {
      final old = prev[e.key];
      if (old == null) {
        addedGrades.add(_gradeLabel(e.value));
      } else if (!isSameCoreGrade(old, e.value)) {
        final scoreChanged =
            old.rawScore != e.value.rawScore ||
            old.numericScore != e.value.numericScore ||
            old.gradePoint != e.value.gradePoint;
        modGrades.add(
          '${_gradeLabel(e.value)} · ${scoreChanged ? '成绩变动' : '课程信息变动'}',
        );
      }
    }
    for (final e in prev.entries) {
      if (!next.containsKey(e.key)) removedGrades.add(_gradeLabel(e.value));
    }
  }

  final examsChanged =
      addedExams.isNotEmpty || removedExams.isNotEmpty || modExams.isNotEmpty;
  final gradesChanged =
      addedGrades.isNotEmpty ||
      removedGrades.isNotEmpty ||
      modGrades.isNotEmpty;
  if (!examsChanged && !gradesChanged) return null;

  if (examsChanged && gradesChanged) {
    final mixed = <String>[
      ...modExams,
      ...addedExams.map((n) => '$n · 新增考试'),
      ...addedGrades.map((n) => '$n · 新出成绩'),
      ...modGrades,
      ...removedExams.map((n) => '$n · 考试取消'),
      ...removedGrades.map((n) => '$n · 成绩已撤回'),
    ];
    return AcademicSyncSummary(
      title: '学业数据有更新',
      details: _capLines(mixed),
      totalChanges: mixed.length,
    );
  }
  if (examsChanged) {
    if (removedExams.isEmpty && modExams.isEmpty) {
      return AcademicSyncSummary(
        title: '新增 ${addedExams.length} 门考试安排',
        details: <String>[_joinSubjects(addedExams)],
        totalChanges: addedExams.length,
      );
    }
    if (addedExams.isEmpty && modExams.isEmpty) {
      return AcademicSyncSummary(
        title: '${removedExams.length} 门考试安排已取消',
        details: <String>[_joinSubjects(removedExams)],
        totalChanges: removedExams.length,
      );
    }
    final items = <String>[
      ...modExams,
      ...addedExams.map((n) => '$n · 新增考试'),
      ...removedExams.map((n) => '$n · 已取消'),
    ];
    return AcademicSyncSummary(
      title: '考试安排有更新',
      details: _capLines(items),
      totalChanges: items.length,
    );
  }
  if (removedGrades.isEmpty && modGrades.isEmpty) {
    return AcademicSyncSummary(
      title: '新增 ${addedGrades.length} 门成绩',
      details: <String>[_joinSubjects(addedGrades)],
      totalChanges: addedGrades.length,
    );
  }
  final items = <String>[
    ...addedGrades.map((n) => '$n · 新出成绩'),
    ...modGrades,
    ...removedGrades.map((n) => '$n · 成绩已撤回'),
  ];
  return AcademicSyncSummary(
    title: '成绩有更新',
    details: _capLines(items),
    totalChanges: items.length,
  );
}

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

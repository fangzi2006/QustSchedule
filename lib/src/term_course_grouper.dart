/// 按课程号归类的学期课程聚合纯函数（纯 Dart，零 Flutter 依赖）。
///
/// 将正方教务 `kbList` 按节次/周次拆散的多条 [ScheduleEntry] 按课程号（`courseCode`）
/// 合并为课程清单，聚合考核方式、课程性质、学分、任课教师与全部上课时段，
/// 并预计算压缩周次文本、总学分与考核方式分布，避免 UI 构建期重复排序与字符串拼接。
library;

import 'package:zf_academic/zf_academic.dart';

final RegExp _creditsNumberRe = RegExp(r'\d+(?:\.\d+)?');

/// 正方教务未录入考核方式时的占位文案（同课程存在有效考核方式时忽略该占位词）。
const String _unscheduledExamPlaceholder = '未安排';

/// 将升序/无序周次列表压缩为紧凑中文区间（如 `[1,2,3,4,6,8]` → `1-4, 6, 8 周`）。
String formatCompressedWeeks(List<int> weeks) {
  if (weeks.isEmpty) return '';
  final sorted = _isStrictlyOrWeaklySorted(weeks)
      ? weeks
      : (weeks.toList()..sort());
  final parts = <String>[];
  var start = sorted.first;
  var previous = sorted.first;
  for (var i = 1; i < sorted.length; i++) {
    final week = sorted[i];
    if (week == previous) continue;
    if (week == previous + 1) {
      previous = week;
      continue;
    }
    parts.add(start == previous ? '$start' : '$start-$previous');
    start = week;
    previous = week;
  }
  parts.add(start == previous ? '$start' : '$start-$previous');
  return '${parts.join(', ')} 周';
}

bool _isStrictlyOrWeaklySorted(List<int> list) {
  for (var i = 1; i < list.length; i++) {
    if (list[i] < list[i - 1]) return false;
  }
  return true;
}

/// 单条上课时段明细。
class GroupedCourseSlot {
  const GroupedCourseSlot({
    required this.day,
    required this.startPeriod,
    required this.endPeriod,
    required this.weeks,
    required this.rawWeeks,
    required this.weeksLabel,
    required this.teacher,
    required this.location,
    required this.entry,
  });

  final int day;
  final int startPeriod;
  final int endPeriod;
  final List<int> weeks;
  final String rawWeeks;

  /// 预计算好的周次展示文本（优先压缩 [weeks]，为空时回退 [rawWeeks]）。
  final String weeksLabel;

  final String teacher;
  final String location;
  final ScheduleEntry entry;

  int get firstWeek => weeks.isEmpty ? 0 : weeks.first;
}

/// 按课程号聚合后的一门学期课程。
class GroupedTermCourse {
  const GroupedTermCourse({
    required this.groupKey,
    required this.courseCode,
    required this.name,
    required this.aliasNames,
    required this.examMethod,
    required this.courseNature,
    required this.creditsText,
    required this.creditsValue,
    required this.teachers,
    required this.allWeeks,
    required this.rawWeeksFallback,
    required this.weekSummary,
    required this.slots,
    required this.details,
    required this.entries,
  });

  /// 归类主键：优先课程号 (`courseCode`)，缺失时回退 `courseKey` / 课程名。
  final String groupKey;

  /// 课程号（可能为空）。
  final String courseCode;

  /// 主课程名称。
  final String name;

  /// 同课程号下出现的不重复副名称（不含主名称）。
  final List<String> aliasNames;

  /// 考核方式（如「考试」「考查」；多条去重以 ` / ` 拼接，可能为空）。
  final String examMethod;

  /// 课程性质（如「必修」「选修」；多条去重以 ` / ` 拼接，可能为空）。
  final String courseNature;

  /// 原始学分文本（可能为空）。
  final String creditsText;

  /// 解析后的学分数值（不可解析时为 null）。
  final double? creditsValue;

  /// 去重有序的任课教师列表。
  final List<String> teachers;

  /// 合并去重升序后的所有周次。
  final List<int> allWeeks;

  /// 若 [allWeeks] 为空时展示用的原始周次文本。
  final String rawWeeksFallback;

  /// 预计算好的整门课周次展示文本（避免 UI build 期重复排序拼接）。
  final String weekSummary;

  /// 排序后的所有上课时段明细。
  final List<GroupedCourseSlot> slots;

  /// 合并去重后的补充详情字段（去除课程号、学分等已在主字段呈现的重复项）。
  final List<ScheduleDetail> details;

  /// 归属于本门课的所有原始课表条目。
  final List<ScheduleEntry> entries;
}

/// 整学期课程清单聚合摘要。
class TermCourseSummary {
  const TermCourseSummary({
    required this.courses,
    required this.remarks,
    required this.totalCredits,
    required this.hasAnyCredits,
    required this.examMethodCounts,
    required this.unmarkedExamCount,
  });

  final List<GroupedTermCourse> courses;
  final List<ScheduleRemark> remarks;
  final double totalCredits;
  final bool hasAnyCredits;

  /// 各非空考核方式对应的课程门数（按门数降序、名称升序排列）。
  final Map<String, int> examMethodCounts;

  /// 未标注考核方式的课程门数。
  final int unmarkedExamCount;

  int get courseCount => courses.length;
  int get remarkCount => remarks.length;
  bool get isEmpty => courses.isEmpty && remarks.isEmpty;
}

String _detailValue(ScheduleEntry entry, String id) {
  final list = entry.details;
  if (list == null) return '';
  for (final d in list) {
    if (d.id == id && d.value.trim().isNotEmpty) {
      return d.value.trim();
    }
  }
  return '';
}

String _extractCourseCode(ScheduleEntry entry) {
  final direct = entry.courseCode?.trim() ?? '';
  if (direct.isNotEmpty) return direct;
  return _detailValue(entry, 'courseCode');
}

String _resolveGroupKey(ScheduleEntry entry, String courseCode) {
  if (courseCode.isNotEmpty) return 'code:$courseCode';
  final key = entry.courseKey?.trim() ?? '';
  if (key.isNotEmpty) return 'key:$key';
  return 'name:${entry.name.trim()}';
}

double? _parseCredits(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return null;
  final direct = double.tryParse(trimmed);
  if (direct != null) return direct;
  final match = _creditsNumberRe.firstMatch(trimmed);
  return match == null ? null : double.tryParse(match.group(0)!);
}

List<int> _sortedUniqueWeeks(List<int> weeks) {
  if (weeks.isEmpty) return const <int>[];
  if (weeks.length == 1) return List<int>.unmodifiable(weeks);
  var strictlyIncreasing = true;
  for (var i = 1; i < weeks.length; i++) {
    if (weeks[i] <= weeks[i - 1]) {
      strictlyIncreasing = false;
      break;
    }
  }
  if (strictlyIncreasing) return List<int>.unmodifiable(weeks);
  final unique = weeks.toSet().toList()..sort();
  return List<int>.unmodifiable(unique);
}

/// 将 [schedule] 按课程号归类并计算总学分与考核方式分布。
TermCourseSummary groupTermCourses(Schedule schedule) {
  final buckets = <String, List<ScheduleEntry>>{};
  final codeByBucket = <String, String>{};

  for (final entry in schedule.entries) {
    final code = _extractCourseCode(entry);
    final key = _resolveGroupKey(entry, code);
    final list = buckets[key];
    if (list == null) {
      buckets[key] = <ScheduleEntry>[entry];
      codeByBucket[key] = code;
    } else {
      list.add(entry);
      if ((codeByBucket[key] ?? '').isEmpty && code.isNotEmpty) {
        codeByBucket[key] = code;
      }
    }
  }

  final courses = <GroupedTermCourse>[];
  for (final mapEntry in buckets.entries) {
    final key = mapEntry.key;
    final entries = mapEntry.value;
    final courseCode = codeByBucket[key] ?? '';

    // LinkedHashSet 保序且 O(1) 去重。
    final names = <String>{};
    final examMethods = <String>{};
    final courseNatures = <String>{};
    final teachers = <String>{};
    final rawWeeksSet = <String>{};
    final weekSet = <int>{};
    final detailMap = <String, ScheduleDetail>{};
    String creditsText = '';
    double? creditsValue;

    for (final entry in entries) {
      final n = entry.name.trim();
      if (n.isNotEmpty) names.add(n);
      final exam = entry.examMethod?.trim() ?? '';
      if (exam.isNotEmpty && exam != _unscheduledExamPlaceholder) {
        examMethods.add(exam);
      }
      final nature = entry.courseNature?.trim() ?? '';
      if (nature.isNotEmpty) courseNatures.add(nature);
      final teacher = entry.teacher?.trim() ?? '';
      if (teacher.isNotEmpty) teachers.add(teacher);
      if (creditsText.isEmpty) {
        final rawCredits = _detailValue(entry, 'credits');
        if (rawCredits.isNotEmpty) {
          creditsText = rawCredits;
          creditsValue = _parseCredits(rawCredits);
        }
      }
      weekSet.addAll(entry.weeks);
      final rw = entry.rawWeeks?.trim() ?? '';
      if (rw.isNotEmpty) rawWeeksSet.add(rw);
      for (final d in entry.details ?? const <ScheduleDetail>[]) {
        if (d.id == 'courseCode' || d.id == 'credits') continue;
        final val = d.value.trim();
        if (val.isEmpty) continue;
        final dedupKey = '${d.id}:$val';
        detailMap.putIfAbsent(
          dedupKey,
          () => ScheduleDetail(id: d.id, label: d.label, value: val),
        );
      }
    }

    final sortedWeeks = weekSet.toList()..sort();
    final rawWeeksFallback = rawWeeksSet.join(' / ');
    final weekSummary = sortedWeeks.isNotEmpty
        ? formatCompressedWeeks(sortedWeeks)
        : rawWeeksFallback;

    final slots =
        <GroupedCourseSlot>[
          for (final entry in entries)
            () {
              final slotWeeks = _sortedUniqueWeeks(entry.weeks);
              final rw = entry.rawWeeks?.trim() ?? '';
              return GroupedCourseSlot(
                day: entry.day,
                startPeriod: entry.startPeriod,
                endPeriod: entry.endPeriod,
                weeks: slotWeeks,
                rawWeeks: rw,
                weeksLabel: slotWeeks.isNotEmpty
                    ? formatCompressedWeeks(slotWeeks)
                    : rw,
                teacher: entry.teacher?.trim() ?? '',
                location: entry.location?.trim() ?? '',
                entry: entry,
              );
            }(),
        ]..sort((a, b) {
          final dayCmp = a.day.compareTo(b.day);
          if (dayCmp != 0) return dayCmp;
          final startCmp = a.startPeriod.compareTo(b.startPeriod);
          if (startCmp != 0) return startCmp;
          final endCmp = a.endPeriod.compareTo(b.endPeriod);
          if (endCmp != 0) return endCmp;
          return a.firstWeek.compareTo(b.firstWeek);
        });

    final nameList = names.toList(growable: false);
    final primaryName = nameList.isNotEmpty ? nameList.first : '';
    final aliasNames = nameList.length > 1
        ? List<String>.unmodifiable(nameList.sublist(1))
        : const <String>[];

    final sortedExamMethods = examMethods.toList()..sort();

    courses.add(
      GroupedTermCourse(
        groupKey: key,
        courseCode: courseCode,
        name: primaryName,
        aliasNames: aliasNames,
        examMethod: sortedExamMethods.join(' / '),
        courseNature: courseNatures.join(' / '),
        creditsText: creditsText,
        creditsValue: creditsValue,
        teachers: List<String>.unmodifiable(teachers),
        allWeeks: List<int>.unmodifiable(sortedWeeks),
        rawWeeksFallback: rawWeeksFallback,
        weekSummary: weekSummary,
        slots: List<GroupedCourseSlot>.unmodifiable(slots),
        details: List<ScheduleDetail>.unmodifiable(detailMap.values),
        entries: List<ScheduleEntry>.unmodifiable(entries),
      ),
    );
  }

  // 有课程号的按课程号升序排列，缺失课程号的排在后面按课程名升序。
  courses.sort((a, b) {
    final aHasCode = a.courseCode.isNotEmpty;
    final bHasCode = b.courseCode.isNotEmpty;
    if (aHasCode != bHasCode) return aHasCode ? -1 : 1;
    if (aHasCode) {
      final codeCmp = a.courseCode.compareTo(b.courseCode);
      if (codeCmp != 0) return codeCmp;
    }
    return a.name.compareTo(b.name);
  });

  var totalCredits = 0.0;
  var hasAnyCredits = false;
  final rawCounts = <String, int>{};
  var unmarkedExamCount = 0;

  for (final course in courses) {
    if (course.creditsValue != null) {
      totalCredits += course.creditsValue!;
      hasAnyCredits = true;
    }
    if (course.examMethod.isEmpty) {
      unmarkedExamCount++;
    } else {
      rawCounts[course.examMethod] = (rawCounts[course.examMethod] ?? 0) + 1;
    }
  }

  final sortedMethodKeys = rawCounts.keys.toList()
    ..sort((a, b) {
      final countCmp = rawCounts[b]!.compareTo(rawCounts[a]!);
      if (countCmp != 0) return countCmp;
      return a.compareTo(b);
    });
  final examMethodCounts = <String, int>{
    for (final k in sortedMethodKeys) k: rawCounts[k]!,
  };

  return TermCourseSummary(
    courses: List<GroupedTermCourse>.unmodifiable(courses),
    remarks: List<ScheduleRemark>.unmodifiable(schedule.remarks),
    totalCredits: totalCredits,
    hasAnyCredits: hasAnyCredits,
    examMethodCounts: Map<String, int>.unmodifiable(examMethodCounts),
    unmarkedExamCount: unmarkedExamCount,
  );
}

/// 其他学期课程清单排序字段。
enum TermCourseSortField {
  original('默认排序', false),
  credit('学分', true),
  courseNature('课程性质', false),
  examMethod('考核方式', false);

  const TermCourseSortField(this.label, this.defaultDescending);

  final String label;
  final bool defaultDescending;
}

typedef _RankGroup = (int rank, List<String> keywords);
typedef _CategoryKey = ({int primary, int secondary, int composite});

final RegExp _categorySplitRe = RegExp(r'\s*[/、,，;；]\s*');
final RegExp _negationRe = RegExp(
  r'(?:非|不)\s*(?:半开卷|限定选修|指定选修|公共选修|通识选修|任意选修|'
  r'闭卷|开卷|笔试|机试|上机|口试|考试|考查|必修|限选|选修|任选|公选)',
);
final RegExp _pureNatureStripRe = RegExp(
  r'(?:限定选修|指定选修|任意选修|方向选修|模块选修|必修|限选|指选|选修|任选|公选|校选|课程|课|类|\s)+',
);
final RegExp _pureExamStripRe = RegExp(r'(?:考试|统考|联考|笔试|考查|考核|免考|免试|\s)+');

const List<String> _specialProgramKeywords = <String>[
  '辅修',
  '双学位',
  '微专业',
  '第二课堂',
  '素质拓展',
  '重修',
  '免修',
];

const List<_RankGroup> _natureObligationGroups = <_RankGroup>[
  (0, <String>['必修']),
  (1, <String>['限定选修', '指定选修', '方向选修', '模块选修', '限选', '指选']),
  (2, <String>['选修']),
  (3, <String>['任意选修', '公共选修', '通识选修', '任选', '公选', '校选']),
];

const List<_RankGroup> _natureFallbackGroups = <_RankGroup>[
  (0, <String>['核心', '主干', '基础']),
  (3, <String>['通识', '素质', '文化']),
  (4, <String>['实践', '实验', '实训', '实习', '课设', '毕设', '设计']),
];

const List<_RankGroup> _natureDomainGroups = <_RankGroup>[
  (1, <String>['核心', '主干', '学位']),
  (4, <String>['实践', '实验', '实训', '实习', '课设', '毕设', '设计', '创新', '创业']),
  (2, <String>['学科', '专业', '基础', '方向', '平台']),
  (3, <String>['公共', '通识', '思政', '体育', '外语']),
];

const List<_RankGroup> _examTypeGroups = <_RankGroup>[
  (0, <String>['考试', '统考', '联考', '笔试']),
  (1, <String>['考查', '考核']),
  (2, <String>['免考', '免试']),
];

// 次轴考核形式词表：同时推导无显式「考试/考查」时的主轴归属（1..4 归考试系，5..7 归考查系）。
const List<_RankGroup> _examFormatGroups = <_RankGroup>[
  (1, <String>['闭卷']),
  (2, <String>['半开卷', '开卷']),
  (3, <String>['机试', '上机']),
  (4, <String>['口试']),
  (5, <String>['面试', '答辩']),
  (6, <String>['论文', '报告', '大作业', '作业', '作品']),
  (7, <String>['实践', '实验', '操作', '设计', '平时']),
];

/// 右中心最长匹配：中文偏正短语中心语在右，同结束位置时更长的复合词优先。
int? _rightmostRank(String text, List<_RankGroup> groups) {
  int? bestRank;
  var bestEnd = -1;
  var bestLen = -1;
  for (final (rank, keywords) in groups) {
    for (final kw in keywords) {
      final idx = text.lastIndexOf(kw);
      if (idx < 0) continue;
      final end = idx + kw.length;
      if (end > bestEnd || (end == bestEnd && kw.length > bestLen)) {
        bestEnd = end;
        bestLen = kw.length;
        bestRank = rank;
      }
    }
  }
  return bestRank;
}

int? _firstRank(String text, List<_RankGroup> groups) {
  for (final (rank, keywords) in groups) {
    for (final kw in keywords) {
      if (text.contains(kw)) return rank;
    }
  }
  return null;
}

bool _hasCategorySeparator(String s) {
  for (var i = 0; i < s.length; i++) {
    switch (s.codeUnitAt(i)) {
      case 0x2F: // /
      case 0x3001: // 、
      case 0x2C: // ,
      case 0xFF0C: // ，
      case 0x3B: // ;
      case 0xFF1B: // ；
        return true;
    }
  }
  return false;
}

String _stripNegations(String s) => (s.contains('非') || s.contains('不'))
    ? s.replaceAll(_negationRe, '').trim()
    : s;

_CategoryKey _classifyMulti(
  String raw,
  (int, int) Function(String atom, String cleaned) classifyAtom,
) {
  if (!_hasCategorySeparator(raw)) {
    final (p, s) = classifyAtom(raw, _stripNegations(raw));
    return (primary: p, secondary: s, composite: 0);
  }
  final split = raw
      .split(_categorySplitRe)
      .where((p) => p.isNotEmpty)
      .toList(growable: false);
  final parts = split.isEmpty ? <String>[raw] : split;
  var bestPrimary = 1 << 20;
  var bestSecondary = 1 << 20;
  for (final part in parts) {
    final (p, s) = classifyAtom(part, _stripNegations(part));
    if (p < bestPrimary || (p == bestPrimary && s < bestSecondary)) {
      bestPrimary = p;
      bestSecondary = s;
    }
  }
  return (
    primary: bestPrimary,
    secondary: bestSecondary,
    composite: parts.length > 1 ? 1 : 0,
  );
}

(int, int) _classifyCourseNatureAtom(String atom, String cleaned) {
  if (cleaned.isEmpty) return (6, 5);
  var obligation =
      _rightmostRank(cleaned, _natureObligationGroups) ??
      _firstRank(cleaned, _natureFallbackGroups) ??
      6;
  if (obligation == 2 &&
      (cleaned.contains('通识') ||
          cleaned.contains('公共') ||
          cleaned.contains('全校'))) {
    obligation = 3;
  }
  if (_specialProgramKeywords.any(cleaned.contains)) {
    return (5, obligation < 5 ? obligation : 5);
  }
  final matchedDomain = _firstRank(cleaned, _natureDomainGroups);
  final domain =
      matchedDomain ??
      (atom.replaceAll(_pureNatureStripRe, '').isEmpty ? 0 : 5);
  return (obligation, domain);
}

(int, int) _classifyExamMethodAtom(String atom, String cleaned) {
  if (cleaned.isEmpty) return (3, 8);
  final matchedFormat = _firstRank(cleaned, _examFormatGroups);
  final type =
      _rightmostRank(cleaned, _examTypeGroups) ??
      (matchedFormat == null ? 3 : (matchedFormat <= 4 ? 0 : 1));
  final format =
      matchedFormat ?? (atom.replaceAll(_pureExamStripRe, '').isEmpty ? 0 : 8);
  return (type, format);
}

int _compareKeyed(
  String a,
  String b,
  _CategoryKey Function(String trimmed) keyOf,
  bool descending,
) {
  final ta = a.trim();
  final tb = b.trim();
  if (ta.isEmpty || tb.isEmpty) {
    return ta.isEmpty == tb.isEmpty ? 0 : (ta.isEmpty ? 1 : -1);
  }
  if (ta == tb) return 0;
  final ka = keyOf(ta);
  final kb = keyOf(tb);
  final rawCmp = ka.primary != kb.primary
      ? ka.primary.compareTo(kb.primary)
      : ka.secondary != kb.secondary
      ? ka.secondary.compareTo(kb.secondary)
      : ka.composite != kb.composite
      ? ka.composite.compareTo(kb.composite)
      : ta.compareTo(tb);
  return descending ? -rawCmp : rawCmp;
}

Comparator<String> _cachedCategoryComparator(
  (int, int) Function(String atom, String cleaned) classifyAtom,
  bool descending,
) {
  final cache = <String, _CategoryKey>{};
  _CategoryKey keyOf(String trimmed) =>
      cache.putIfAbsent(trimmed, () => _classifyMulti(trimmed, classifyAtom));
  return (a, b) => _compareKeyed(a, b, keyOf, descending);
}

/// 按结构化优先级比较课程性质（主轴修读约束 × 次轴归属层次 + 字符串兜底，空值始终沉底）。
int compareCourseNature(String a, String b, {bool descending = false}) =>
    _compareKeyed(
      a,
      b,
      (t) => _classifyMulti(t, _classifyCourseNatureAtom),
      descending,
    );

/// 按结构化优先级比较考核方式（主轴考核定性 × 次轴考核形式 + 字符串兜底，空值始终沉底）。
int compareExamMethod(String a, String b, {bool descending = false}) =>
    _compareKeyed(
      a,
      b,
      (t) => _classifyMulti(t, _classifyExamMethodAtom),
      descending,
    );

/// 批量排序专用课程性质比较器（单次排序内按原文缓存分类键，避免重复解析）。
Comparator<String> courseNatureComparator({bool descending = false}) =>
    _cachedCategoryComparator(_classifyCourseNatureAtom, descending);

/// 批量排序专用考核方式比较器（单次排序内按原文缓存分类键，避免重复解析）。
Comparator<String> examMethodComparator({bool descending = false}) =>
    _cachedCategoryComparator(_classifyExamMethodAtom, descending);

int _cmpNum(num? a, num? b, bool descending) {
  final aNull = a == null || a.isNaN;
  final bNull = b == null || b.isNaN;
  if (aNull || bNull) return aNull == bNull ? 0 : (aNull ? 1 : -1);
  return descending ? b.compareTo(a) : a.compareTo(b);
}

int _cmpText(String a, String b, bool descending) {
  final ta = a.trim();
  final tb = b.trim();
  if (ta.isEmpty || tb.isEmpty) {
    return ta.isEmpty == tb.isEmpty ? 0 : (ta.isEmpty ? 1 : -1);
  }
  return descending ? tb.compareTo(ta) : ta.compareTo(tb);
}

/// 按指定字段对学期课程清单排序（缺失值始终沉底；默认序或 `<= 1` 项零拷贝返回）。
List<GroupedTermCourse> sortTermCourses(
  List<GroupedTermCourse> courses, {
  required TermCourseSortField field,
  bool descending = false,
}) {
  if (field == TermCourseSortField.original || courses.length <= 1) {
    return courses;
  }
  final cmpNature = field == TermCourseSortField.courseNature
      ? courseNatureComparator(descending: descending)
      : null;
  final cmpExam = field == TermCourseSortField.examMethod
      ? examMethodComparator(descending: descending)
      : null;
  final list = List<GroupedTermCourse>.of(courses, growable: false);
  list.sort((a, b) {
    final primary = switch (field) {
      TermCourseSortField.original => 0,
      TermCourseSortField.credit => _cmpNum(
        a.creditsValue,
        b.creditsValue,
        descending,
      ),
      TermCourseSortField.courseNature => cmpNature!(
        a.courseNature,
        b.courseNature,
      ),
      TermCourseSortField.examMethod => cmpExam!(a.examMethod, b.examMethod),
    };
    if (primary != 0) return primary;
    if (field != TermCourseSortField.credit) {
      final byCredit = _cmpNum(a.creditsValue, b.creditsValue, true);
      if (byCredit != 0) return byCredit;
    }
    final byCode = _cmpText(a.courseCode, b.courseCode, false);
    if (byCode != 0) return byCode;
    final byName = a.name.compareTo(b.name);
    return byName != 0 ? byName : a.groupKey.compareTo(b.groupKey);
  });
  return list;
}

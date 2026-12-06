/// 课表与学期解析。
///
/// 这些函数不是"随手写的正则"：周次格式（`1-4周(单)`、`第3-5周`、`1,3,5周`、`[1-16周]`）、
/// 节次格式（`1-2`、`3-4`、`[1-2节]`）都是按真实教务页面的多种写法收敛出来的。
library;

import 'errors.dart';
import 'html.dart' show allTags, hasClass, innerOf, stripTags;
import 'types.dart' show ScheduleDetail, ScheduleEntry, ScheduleRemark, Term;
import 'urls.dart' show parseTerm, zfCodeToSemester;
import 'util.dart' show field, firstOf, number, rowKey;

const List<String> _yearNames = ['xnm', 'xnd', 'ddlXN', 'xn'];
const List<String> _semesterNames = ['xqm', 'xqd', 'ddlXQ', 'xq'];

final RegExp _semesterDigitRe = RegExp(r'^[123]$');
final RegExp _leadingFourDigitsRe = RegExp(r'^\d{4}');
final RegExp _commaSplitRe = RegExp(r'[,，、]');
final RegExp _trimNonDigitsRe = RegExp(r'^[^\d]+|[^\d]+$');
final RegExp _periodRangeRe = RegExp(r'^\s*(\d+)(?:\s*-\s*(\d+))?\s*$');
final RegExp _weekDashRe = RegExp(r'[—－~～]|至|到');
final RegExp _weekAllRe = RegExp(r'\((?:周|全)\)');
final RegExp _weekBracketsRe = RegExp(r'[\[\]]');
final RegExp _weekTokenRe = RegExp(
  r'(\d+(?:\s*-\s*\d+)?(?:\s*[,，、]\s*\d+(?:\s*-\s*\d+)?)*)\s*(?:\(([单双])(?:周)?\))?\s*周?(?:\(([单双])(?:周)?\))?',
);

/// 学期下拉框里的编码值 → 第几学期。`xqm` 用编码表，其它字段只接受裸的 1/2/3。
int? _semesterPart(String name, String value) {
  if (name.split('\$').last == 'xqm') return zfCodeToSemester[value];
  return _semesterDigitRe.hasMatch(value) ? int.parse(value) : null;
}

List<Term> _uniqueById(List<Term> items) {
  final seen = <String, Term>{};
  for (final item in items) {
    seen[item.id] = item;
  }
  return seen.values.toList();
}

/// 收集页面里所有可选学期。先看能否直接从某个 option 文本解析，再回退到"学年 × 学期"组合。
List<Term> termsFromHtml(String html) {
  final tags = allTags(html);
  final combined = <Term>[];
  for (final node in tags) {
    if (node.tag != 'option' || node.attrs.containsKey('disabled')) continue;
    final parsed = parseTerm(node.attrs['value'] ?? '') ??
        parseTerm(stripTags(innerOf(html, node)));
    if (parsed != null) combined.add(parsed);
  }
  if (combined.isNotEmpty) return _uniqueById(combined);

  final years = <int>[];
  final parts = <int>[];
  for (final element in tags) {
    if (element.tag != 'select') continue;
    final name = (element.attrs['name'] ?? '').split('\$').last;
    if (!_yearNames.contains(name) && !_semesterNames.contains(name)) continue;
    final inner = innerOf(html, element);
    for (final option in allTags(inner)) {
      if (option.tag != 'option' || option.attrs.containsKey('disabled')) {
        continue;
      }
      final value = option.attrs['value'] ?? '';
      if (_yearNames.contains(name) && _leadingFourDigitsRe.hasMatch(value)) {
        years.add(int.parse(value.substring(0, 4)));
      }
      if (_semesterNames.contains(name)) {
        final part = _semesterPart(name, value);
        if (part != null) parts.add(part);
      }
    }
  }
  final result = <Term>[];
  for (final year in years.toSet()) {
    for (final part in parts.toSet()) {
      final parsed = parseTerm('$year-${year + 1}-$part');
      if (parsed != null) result.add(parsed);
    }
  }
  return result;
}

/// 当前页面已经选中的学期。
Term? selectedTermFromHtml(String html) {
  for (final node in allTags(html)) {
    if (node.tag != 'option' || !node.attrs.containsKey('selected')) continue;
    final parsed = parseTerm(node.attrs['value'] ?? '') ??
        parseTerm(stripTags(innerOf(html, node)));
    if (parsed != null) return parsed;
  }
  var year = 0;
  int? semester;
  for (final element in allTags(html)) {
    if (element.tag != 'select' && element.tag != 'input') continue;
    final name = (element.attrs['name'] ?? '').split('\$').last;
    if (!_yearNames.contains(name) && !_semesterNames.contains(name)) continue;
    var value = element.attrs['value'];
    if (value == null && element.tag == 'select') {
      final inner = innerOf(html, element);
      final options =
          allTags(inner).where((node) => node.tag == 'option').toList();
      final chosen =
          firstOf(options.where((node) => node.attrs.containsKey('selected')));
      final first = options.isNotEmpty ? options.first : null;
      final target = chosen ?? first;
      value = target == null
          ? ''
          : (target.attrs['value'] ?? stripTags(innerOf(inner, target)));
    }
    if (_yearNames.contains(name)) {
      final yearText = (value ?? '').trim();
      year = yearText.length >= 4
          ? (int.tryParse(yearText.substring(0, 4)) ?? 0)
          : (int.tryParse(yearText) ?? 0);
    }
    if (_semesterNames.contains(name)) {
      semester = _semesterPart(name, value ?? '');
    }
  }
  if (year > 1900 && semester != null) {
    return parseTerm('$year-${year + 1}-$semester');
  }
  return null;
}

/// `1-2`、`3,4`、`5-6节` → 连续节次区间。非法或越界的分片直接忽略。
///
/// 比 TS 版更宽容：先剥掉首尾的非数字装饰（`[1-2节]`、`5-6节` 这类真实页面写法），
/// 再做区间解析——TS 版的正则遇到 `节` 后缀会直接跳过该行。
List<(int, int)> periods(String value) {
  final numbers = <int>{};
  for (final piece in value.replaceAll('—', '-').split(_commaSplitRe)) {
    final cleaned = piece.replaceAll(_trimNonDigitsRe, '');
    final match = _periodRangeRe.firstMatch(cleaned);
    if (match == null) continue;
    final start = int.parse(match.group(1)!);
    final end = int.parse(match.group(2) ?? match.group(1)!);
    if (start < 1 || end < start || end > 30) continue;
    for (var n = start; n <= end; n++) {
      numbers.add(n);
    }
  }
  final spans = <(int, int)>[];
  for (final n in (numbers.toList()..sort())) {
    if (spans.isNotEmpty && spans.last.$2 + 1 == n) {
      spans[spans.length - 1] = (spans.last.$1, n);
    } else {
      spans.add((n, n));
    }
  }
  return spans;
}

/// 尝试将 `1-4周(单)`、`第3-5周`、`1,3,5周`、`[1-16周]`、`1~16周`、`1至16周` 等文本安全解析为周次数组。
///
/// 若字符串为空或不包含任何可识别周次（如“分散教学”等非常规文本），返回空列表，不抛出异常。
List<int> tryParseWeeks(String value) {
  if (value.trim().isEmpty) return const <int>[];
  final normalized = value
      .replaceAll('（', '(')
      .replaceAll('）', ')')
      .replaceAll(_weekDashRe, '-')
      .replaceAll('第', '')
      .replaceAll(_weekAllRe, '周')
      .replaceAll('(周)', '周')
      .replaceAll(_weekBracketsRe, '');
  final result = <int>{};
  for (final match in _weekTokenRe.allMatches(normalized)) {
    final mode = match.group(2) ?? match.group(3);
    for (final range in (match.group(1) ?? '').split(_commaSplitRe)) {
      final dash = range.indexOf('-');
      final int? start;
      final int? end;
      if (dash < 0) {
        start = int.tryParse(range.trim());
        end = start;
      } else {
        final rest = range.substring(dash + 1);
        if (rest.contains('-')) continue;
        start = int.tryParse(range.substring(0, dash).trim());
        end = int.tryParse(rest.trim());
      }
      if (start == null || end == null) continue;
      if (start < 1 || end < start || end > 60 || (end - start) > 53) continue;
      for (var week = start; week <= end; week++) {
        if (mode == null || week % 2 == (mode == '单' ? 1 : 0)) {
          result.add(week);
        }
      }
    }
  }
  return result.toList()..sort();
}

/// `1-4周(单)`、`第3-5周`、`1,3,5周`、`[1-16周]` → 周次数组。缺少可识别周次时视为页面结构变化。
List<int> weeks(String value) {
  if (value.trim().isEmpty) return const <int>[];
  final list = tryParseWeeks(value);
  if (list.isEmpty) {
    changed('学校课表缺少可识别的周次');
  }
  return list;
}

List<ScheduleDetail> _scheduleDetails(Map<String, dynamic> row) {
  const definitions = <(String, String, List<String>)>[
    ('courseCode', '课程号', ['kch', 'KCH', 'courseCode']),
    ('credits', '学分', ['xf', 'XF', 'credits']),
    ('sectionName', '教学班', ['jxbmc', 'JXBMC', 'sectionName']),
    ('className', '上课班级', ['bjmc', 'BJMC', 'className']),
    ('lessonSequence', '课序号', ['kxh', 'KXH', 'lessonSequence']),
    ('teachingContent', '授课内容', ['sknr', 'SKNR', 'teachingContent']),
    ('notes', '备注', ['bz', 'BZ', 'notes']),
  ];
  final result = <ScheduleDetail>[];
  for (final (id, label, keys) in definitions) {
    final value = field(row, keys);
    if (value.isNotEmpty) {
      result.add(ScheduleDetail(id: id, label: label, value: value));
    }
  }
  return result;
}

/// 新正方 `kbList` 行 → ScheduleEntry。
/// 一门课横跨多段连续节次时会拆成多条，`id` 由课程标识 + 星期 + 节次 + 周次哈希而来，
/// 因此同一份课表重复解析得到的 id 稳定，可以直接做去重和增量更新。
List<ScheduleEntry> jsonSchedule(List<Map<String, dynamic>> rows) {
  final result = <ScheduleEntry>[];
  for (final row in rows) {
    final name = field(row, const ['kcmc', 'KCMC']);
    if (name.isEmpty) continue;
    final day = number(row, const ['xqj', 'XQJ']);
    final spans = periods(field(row, const ['jcs', 'JCS', 'jcor', 'JCOR']));
    if (day == null || day < 1 || day > 7 || spans.isEmpty) {
      // 容错：跳过缺少星期或节次的无规律课程项（如网课、实践阶段），避免整份课表解析崩溃。
      continue;
    }
    final details = _scheduleDetails(row);
    final teacher = field(row, const ['xm', 'XM', 'jsxm']);
    final teacherId = field(row, const ['jgh_id', 'JGH_ID', 'jgh', 'JGH']);
    final campus = field(row, const ['xqmc', 'cdxqmc', 'XQMC']);
    final room = field(row, const ['cdmc', 'CDMC', 'jxcdmc']);
    final location = [campus, room].where((part) => part.isNotEmpty).join(' ');
    final rawWeeks = field(row, const ['zcd', 'ZCD', 'weeks']);
    final weekList = tryParseWeeks(rawWeeks);
    if (weekList.isEmpty && rawWeeks.trim().isNotEmpty) {
      details.add(ScheduleDetail(
        id: 'rawWeeks',
        label: '周次说明',
        value: rawWeeks.trim(),
      ));
    }
    final classSectionId = field(row, const ['jxb_id', 'JXB_ID']);
    final courseCode = field(row, const ['kch', 'KCH', 'kch_id', 'KCH_ID']);
    final courseNature =
        field(row, const ['kcxzmc', 'kcxz', 'KCXZ', 'kclbmc', 'kclb']);
    final examMethod = field(row, const ['khfsmc', 'KHFSMC', 'khfs']);
    final courseKey = field(row, const [
      'jxb_id',
      'JXB_ID',
      'jx0404id',
      'kcb_id',
      'kb_id',
      'schedule_source_id',
      'kch_id',
      'KCH_ID',
    ]);
    for (final (startPeriod, endPeriod) in spans) {
      result.add(ScheduleEntry(
        id: rowKey([
          courseKey,
          name,
          '$day',
          '$startPeriod',
          '$endPeriod',
          rawWeeks,
          teacher,
          room,
        ]),
        name: name,
        details: details.isEmpty ? null : details,
        teacher: teacher.isEmpty ? null : teacher,
        location: location.isEmpty ? null : location,
        day: day,
        startPeriod: startPeriod,
        endPeriod: endPeriod,
        weeks: weekList,
        courseKey: courseKey.isEmpty ? null : courseKey,
        courseCode: courseCode.isEmpty ? null : courseCode,
        classSectionId: classSectionId.isEmpty ? null : classSectionId,
        campus: campus.isEmpty ? null : campus,
        room: room.isEmpty ? null : room,
        rawWeeks: rawWeeks.isEmpty ? null : rawWeeks,
        teacherId: teacherId.isEmpty ? null : teacherId,
        courseNature: courseNature.isEmpty ? null : courseNature,
        examMethod: examMethod.isEmpty ? null : examMethod,
      ));
    }
  }
  final unique = <String, ScheduleEntry>{};
  for (final entry in result) {
    unique[entry.id] = entry;
  }
  return unique.values.toList();
}

/// 课表响应里的 `sjkList`（备注：实践课程 / 其他课程）→ [ScheduleRemark]。
///
/// `sfsjk = 1` 是实践课程、`sfsjk = 0` 是其他课程；`sjkcgs` 是网页显示字段。
/// 行里可能还带课程名 / 教师 / 周次 / 地点，一并取出供 UI 展示。
List<ScheduleRemark> jsonScheduleRemarks(List<Map<String, dynamic>> rows) {
  final result = <ScheduleRemark>[];
  for (final row in rows) {
    final content = field(row, const ['sjkcgs', 'SJKCGS']);
    final courseName = field(row, const ['kcmc', 'KCMC']);
    // 内容和课名都空 → 空行，跳过。
    if (content.isEmpty && courseName.isEmpty) continue;
    final teacher = field(row, const ['xm', 'XM', 'jsxm']);
    final weeks = field(row, const ['zcd', 'ZCD', 'weeks']);
    final campus = field(row, const ['xqmc', 'cdxqmc']);
    final room = field(row, const ['cdmc', 'CDMC', 'jxcdmc']);
    final location = [campus, room].where((part) => part.isNotEmpty).join(' ');
    result.add(
      ScheduleRemark(
        practical: (number(row, const ['sfsjk', 'SFSJK']) ?? 0) == 1,
        content: content,
        courseName: courseName.isEmpty ? null : courseName,
        teacher: teacher.isEmpty ? null : teacher,
        weeks: weeks.isEmpty ? null : weeks,
        location: location.isEmpty ? null : location,
      ),
    );
  }
  return result;
}

/// 学期默认最小最大周次：当课表为空或所有课程周次均不超过该值时，默认显示到第 18 周。
const int defaultMaxWeeks = 18;

int maxWeeksOf(List<ScheduleEntry> entries) {
  var max = defaultMaxWeeks;
  for (final entry in entries) {
    for (final week in entry.weeks) {
      if (week > max) max = week;
    }
  }
  return max;
}

/// 判断页面里是否存在课表控件的痕迹，用于把"没权限"和"格式变了"区分开。
bool looksLikeTimetable(String html) {
  return allTags(html).any((element) => const [
        'courselists-item',
        'kbcontent',
        'kbcontent1'
      ].any((token) => hasClass(element.attrs, token)));
}

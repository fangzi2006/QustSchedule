/// 桌面小组件的离线规划与快照序列化。
///
/// 纯函数——不读时钟、不读文件、不碰平台通道。沿用 `reminder_planner.dart` 的职责划分：
/// 周次 ⇄ 日期、调课覆盖、作息表按生效日切换、冲突分栏、同日考试混排全部在 Dart 算完，
/// Android 原生只消费标准化后的毫秒时间戳、星期/周次标签、样式配置与课表色板索引。
library;

import 'dart:convert';
import 'dart:math' as math;

import 'package:zf_academic/zf_academic.dart';

import 'course_text.dart';
import 'reschedule.dart';
import 'schedule_engine/projection_engine.dart';
import 'schedule_engine/schedule_overlay.dart';
import 'stable_hash.dart';
import 'term_calendar.dart';
import 'timetable.dart';
import 'widget_style.dart';

const int widgetSnapshotVersion = 1;
const int widgetHorizonDays = 14;
const int widgetUpcomingExamWindowDays = 7;
const int widgetExamSnapshotMaxDays = 30;

/// 单条当日日程（普通课程或当天考试）。
class WidgetTimelineItem {
  const WidgetTimelineItem({
    required this.kind,
    required this.id,
    required this.title,
    required this.location,
    required this.teacher,
    required this.seatNumber,
    required this.examForm,
    required this.startPeriod,
    required this.endPeriod,
    required this.startLabel,
    required this.endLabel,
    required this.startMs,
    required this.endMs,
    required this.colorIndex,
    this.rescheduled = false,
  });

  /// `'course'` 或 `'exam'`。
  final String kind;
  final String id;
  final String title;
  final String location;
  final String teacher;
  final String seatNumber;
  final String examForm;
  final int startPeriod;
  final int endPeriod;
  final String startLabel;
  final String endLabel;
  final int startMs;
  final int endMs;
  final int colorIndex;
  final bool rescheduled;

  bool get isExam => kind == 'exam';

  Map<String, Object?> toJson() => <String, Object?>{
    'kind': kind,
    'id': id,
    'title': title,
    'location': location,
    'teacher': teacher,
    'seatNumber': seatNumber,
    'examForm': examForm,
    'startPeriod': startPeriod,
    'endPeriod': endPeriod,
    'startLabel': startLabel,
    'endLabel': endLabel,
    'startMs': startMs,
    'endMs': endMs,
    'colorIndex': colorIndex,
    'rescheduled': rescheduled,
  };
}

/// 某一天的完整日程（含当日课程与当天考试）。
class WidgetDayPlan {
  const WidgetDayPlan({
    required this.dateIso,
    required this.week,
    required this.weekday,
    required this.items,
  });

  final String dateIso;
  final int week;
  final int weekday;
  final List<WidgetTimelineItem> items;

  Map<String, Object?> toJson() => <String, Object?>{
    'dateIso': dateIso,
    'week': week,
    'weekday': weekday,
    'items': <Object?>[for (final item in items) item.toJson()],
  };
}

/// 近期考试摘要（供今日无剩余课时优雅展示考试倒计时）。
class WidgetUpcomingExam {
  const WidgetUpcomingExam({
    required this.id,
    required this.courseName,
    required this.startMs,
    required this.endMs,
    required this.dateIso,
    required this.timeLabel,
    required this.week,
    required this.weekday,
    required this.location,
    required this.seatNumber,
    required this.examForm,
    required this.colorIndex,
  });

  final String id;
  final String courseName;
  final int startMs;
  final int endMs;
  final String dateIso;
  final String timeLabel;
  final int week;
  final int weekday;
  final String location;
  final String seatNumber;
  final String examForm;
  final int colorIndex;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'courseName': courseName,
    'startMs': startMs,
    'endMs': endMs,
    'dateIso': dateIso,
    'timeLabel': timeLabel,
    'week': week,
    'weekday': weekday,
    'location': location,
    'seatNumber': seatNumber,
    'examForm': examForm,
    'colorIndex': colorIndex,
  };
}

/// 周网格中的一块课程色块。
class WidgetWeekBlock {
  const WidgetWeekBlock({
    required this.id,
    required this.name,
    required this.location,
    required this.teacher,
    required this.day,
    required this.startPeriod,
    required this.endPeriod,
    required this.conflictIndex,
    required this.conflictTotal,
    required this.colorIndex,
    this.rescheduled = false,
    this.isExam = false,
  });

  final String id;
  final String name;
  final String location;
  final String teacher;
  final int day;
  final int startPeriod;
  final int endPeriod;
  final int conflictIndex;
  final int conflictTotal;
  final int colorIndex;
  final bool rescheduled;
  final bool isExam;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'name': name,
    'location': location,
    'teacher': teacher,
    'day': day,
    'startPeriod': startPeriod,
    'endPeriod': endPeriod,
    'conflictIndex': conflictIndex,
    'conflictTotal': conflictTotal,
    'colorIndex': colorIndex,
    'rescheduled': rescheduled,
    if (isExam) 'isExam': true,
  };
}

/// 整周课表网格数据（已应用调课与冲突分栏）。
class WidgetWeekPlan {
  const WidgetWeekPlan({
    required this.week,
    required this.startDateIso,
    required this.dayLabels,
    required this.maxSection,
    required this.sectionStarts,
    required this.sectionEnds,
    required this.blocks,
  });

  final int week;
  final String startDateIso;
  final List<String> dayLabels;
  final int maxSection;
  final List<String> sectionStarts;
  final List<String> sectionEnds;
  final List<WidgetWeekBlock> blocks;

  Map<String, Object?> toJson() => <String, Object?>{
    'week': week,
    'startDateIso': startDateIso,
    'dayLabels': dayLabels,
    'maxSection': maxSection,
    'sectionStarts': sectionStarts,
    'sectionEnds': sectionEnds,
    'blocks': <Object?>[for (final block in blocks) block.toJson()],
  };
}

/// 下发到 Android 原生端的完整桌面小组件快照。
class WidgetSnapshot {
  const WidgetSnapshot({
    required this.signedIn,
    required this.termId,
    required this.termStartIso,
    required this.maxWeek,
    required this.generatedAtMs,
    required this.fingerprint,
    required this.days,
    required this.upcomingExams,
    required this.weeks,
    required this.styles,
  }) : _canonicalJson = null;

  const WidgetSnapshot._withCanonical(
    this._canonicalJson, {
    required this.signedIn,
    required this.termId,
    required this.termStartIso,
    required this.maxWeek,
    required this.generatedAtMs,
    required this.fingerprint,
    required this.days,
    required this.upcomingExams,
    required this.weeks,
    required this.styles,
  });

  final bool signedIn;
  final String termId;
  final String termStartIso;
  final int maxWeek;
  final int generatedAtMs;
  final String fingerprint;
  final List<WidgetDayPlan> days;
  final List<WidgetUpcomingExam> upcomingExams;
  final List<WidgetWeekPlan> weeks;
  final DesktopWidgetConfigSet styles;
  final String? _canonicalJson;

  /// 指纹之外的纯内容+样式结构，同时用于生成稳定摘要与序列化。
  Map<String, Object?> _canonicalBody() => <String, Object?>{
    'v': widgetSnapshotVersion,
    'signedIn': signedIn,
    'termId': termId,
    'termStartIso': termStartIso,
    'maxWeek': maxWeek,
    'days': <Object?>[for (final day in days) day.toJson()],
    'upcomingExams': <Object?>[for (final exam in upcomingExams) exam.toJson()],
    'weeks': <Object?>[for (final week in weeks) week.toJson()],
    'styles': styles.toJson(),
  };

  Map<String, Object?> toJson() => <String, Object?>{
    ..._canonicalBody(),
    'generatedAtMs': generatedAtMs,
    'fingerprint': fingerprint,
  };

  String toPayloadJson() {
    final cached = _canonicalJson;
    if (cached != null && cached.length >= 2 && cached.endsWith('}')) {
      return '${cached.substring(0, cached.length - 1)},'
          '"generatedAtMs":$generatedAtMs,'
          '"fingerprint":${jsonEncode(fingerprint)}}';
    }
    return jsonEncode(toJson());
  }
}

/// 构建未登录或无课表时的空态快照（保留用户自定义的样式配置）。
WidgetSnapshot buildSignedOutWidgetSnapshot(
  DesktopWidgetConfigSet styles, {
  required DateTime now,
}) {
  final canonical = _encodeCanonicalSnapshot(
    signedIn: false,
    termId: '',
    termStartIso: '',
    maxWeek: 18,
    days: const <WidgetDayPlan>[],
    upcomingExams: const <WidgetUpcomingExam>[],
    weeks: const <WidgetWeekPlan>[],
    styles: styles,
  );
  final fingerprint = fnv1a32Hex(canonical);
  return WidgetSnapshot._withCanonical(
    canonical,
    signedIn: false,
    termId: '',
    termStartIso: '',
    maxWeek: 18,
    generatedAtMs: now.millisecondsSinceEpoch,
    fingerprint: fingerprint,
    days: const <WidgetDayPlan>[],
    upcomingExams: const <WidgetUpcomingExam>[],
    weeks: const <WidgetWeekPlan>[],
    styles: styles,
  );
}

/// 根据当前课表、调课、作息、考试与小组件样式构建完整离线快照。
///
/// 调用方须保证仅在考试数据实际归属当前学期时传入 [exams]，避免跨学期错配。
WidgetSnapshot buildWidgetSnapshot({
  required String termId,
  required List<ScheduleEntry> entries,
  required List<RescheduleRule> reschedules,
  required DateTime termStart,
  required List<Timetable> timetables,
  required Map<PeriodGroup, int> sectionCounts,
  required int maxWeek,
  required DesktopWidgetConfigSet styles,
  required DateTime now,
  ScheduleOverlay? overlay,
  List<ExamItem> exams = const <ExamItem>[],
  bool showExamsInWeekGrid = true,
  int horizonDays = widgetHorizonDays,
  int examMaxDays = widgetExamSnapshotMaxDays,
}) {
  final safeMaxWeek = maxWeek < 1 ? 1 : maxWeek;
  final daysCount = horizonDays < 1 ? 1 : horizonDays;
  final mondayStart = mondayOf(termStart);
  final mondayStartUtc = DateTime.utc(
    mondayStart.year,
    mondayStart.month,
    mondayStart.day,
  );
  final termStartIso = formatIsoDate(mondayStartUtc);
  final todayUtc = DateTime.utc(now.year, now.month, now.day);

  final hasReschedules = reschedules.isNotEmpty;
  final weekViews = <int, RescheduleWeekView>{};
  final resolvedViews = <int, ResolvedWeekView>{};
  final weekEntriesByDay = <int, Map<int, List<ScheduleEntry>>>{};
  final rawWeekKeys = <int, Set<String>>{};
  final sectionCache = <String, List<SectionTime>>{};
  final dayPlans = <WidgetDayPlan>[];

  ResolvedWeekView? resolvedForWeek(int week) => overlay == null
      ? null
      : resolvedViews[week] ??= projectScheduleWeek(
          schedule: Schedule(
            termId: termId,
            entries: entries,
            maxWeeks: safeMaxWeek,
          ),
          overlay: overlay,
          termStart: termStart,
          week: week,
          maxWeek: safeMaxWeek,
        );

  Set<String> rescheduledIdsForWeek(int week) {
    final resolved = resolvedForWeek(week);
    if (resolved == null) return const <String>{};
    return <String>{
      for (final it in resolved.pinnedItems)
        if (it.isRescheduled) it.instanceId,
    };
  }

  RescheduleWeekView viewForWeek(int week) {
    final resolved = resolvedForWeek(week);
    if (resolved != null) {
      return RescheduleWeekView(
        entries: <ScheduleEntry>[
          for (final it in resolved.pinnedItems)
            ScheduleEntry(
              id: it.instanceId,
              name: it.name,
              teacher: it.teacher.isEmpty ? null : it.teacher,
              location: it.location.isEmpty ? null : it.location,
              day: it.day,
              startPeriod: it.startPeriod,
              endPeriod: it.endPeriod,
              weeks: <int>[week],
            ),
        ],
      );
    }
    return weekViews[week] ??= rescheduleWeekView(
      entries,
      reschedules,
      termStart,
      week,
      maxWeek: safeMaxWeek,
    );
  }

  Map<int, List<ScheduleEntry>> entriesByDayForWeek(int week) =>
      weekEntriesByDay[week] ??= () {
        final grouped = <int, List<ScheduleEntry>>{};
        for (final entry in viewForWeek(week).entries) {
          (grouped[entry.day] ??= <ScheduleEntry>[]).add(entry);
        }
        return grouped;
      }();

  Set<String> rawKeysForWeek(int week) => rawWeekKeys[week] ??= <String>{
    for (final entry in entriesOfWeek(entries, week)) _entryMatchKey(entry),
  };

  List<SectionTime> sectionsForDate(DateTime date) {
    final table = activeTimetableAt(timetables, date);
    if (table == null) {
      return reconcileSections(const <SectionTime>[], sectionCounts);
    }
    return sectionCache[table.id] ??= reconcileSections(
      table.sections,
      sectionCounts,
    );
  }

  // 按日期预分组考试，避免 14 天循环重复扫描全量考试列表。
  final examsByDayKey = <int, List<ExamItem>>{};
  for (final exam in exams) {
    final start = exam.startTime;
    if (start == null) continue;
    final key = start.year * 10000 + start.month * 100 + start.day;
    (examsByDayKey[key] ??= <ExamItem>[]).add(exam);
  }

  for (var offset = 0; offset < daysCount; offset++) {
    final dateUtc = DateTime.utc(
      todayUtc.year,
      todayUtc.month,
      todayUtc.day + offset,
    );
    final dateIso = formatIsoDate(dateUtc);
    final inTerm = !dateUtc.isBefore(mondayStartUtc);
    final week = inTerm ? weekOf(mondayStartUtc, dateUtc) : 0;
    final items = <WidgetTimelineItem>[];

    if (inTerm && week >= 1 && week <= safeMaxWeek) {
      final dayEntries = entriesByDayForWeek(week)[dateUtc.weekday];
      if (dayEntries != null && dayEntries.isNotEmpty) {
        final rawKeys = hasReschedules ? rawKeysForWeek(week) : null;
        final sections = sectionsForDate(dateUtc);
        final dayStartLocal = DateTime(
          dateUtc.year,
          dateUtc.month,
          dateUtc.day,
        );
        final nextDayStartLocal = DateTime(
          dateUtc.year,
          dateUtc.month,
          dateUtc.day + 1,
        );
        final dayStartMs = dayStartLocal.millisecondsSinceEpoch;
        final isStandardDay =
            nextDayStartLocal.millisecondsSinceEpoch - dayStartMs == 86400000;
        for (final entry in dayEntries) {
          if (!occursInWeek(entry, week)) continue;
          final startMinutes = sectionStartMinutes(sections, entry.startPeriod);
          if (startMinutes == null) continue;
          final rawEndMinutes = sectionEndMinutes(sections, entry.endPeriod);
          final endMinutes =
              rawEndMinutes == null || rawEndMinutes < startMinutes
              ? startMinutes
              : rawEndMinutes;
          final startMs = isStandardDay
              ? dayStartMs + startMinutes * 60000
              : dateAtMinutes(
                  dayStartLocal,
                  startMinutes,
                ).millisecondsSinceEpoch;
          final endMs = isStandardDay
              ? dayStartMs + endMinutes * 60000
              : dateAtMinutes(dayStartLocal, endMinutes).millisecondsSinceEpoch;
          final isMoved = overlay != null
              ? rescheduledIdsForWeek(week).contains(entry.id)
              : (rawKeys != null && !rawKeys.contains(_entryMatchKey(entry)));
          final normalizedName = entry.name.trim();
          items.add(
            WidgetTimelineItem(
              kind: 'course',
              id: _stableCourseIdFromIso(entry.id, dateIso, entry.startPeriod),
              title: normalizedName,
              location: roomOnly(entry.location ?? ''),
              teacher: (entry.teacher ?? '').trim(),
              seatNumber: '',
              examForm: '',
              startPeriod: entry.startPeriod,
              endPeriod: entry.endPeriod < entry.startPeriod
                  ? entry.startPeriod
                  : entry.endPeriod,
              startLabel: formatClock(startMinutes),
              endLabel: formatClock(endMinutes),
              startMs: startMs,
              endMs: endMs,
              colorIndex: courseColorIndex(normalizedName),
              rescheduled: isMoved,
            ),
          );
        }
      }
    }

    // 混排当天的考试条目。
    final dayExams =
        examsByDayKey[dateUtc.year * 10000 + dateUtc.month * 100 + dateUtc.day];
    if (dayExams != null) {
      for (final exam in dayExams) {
        final start = exam.startTime!;
        final end = _resolveExamEnd(start, exam.endTime);
        final courseName = exam.courseName.trim();
        items.add(
          WidgetTimelineItem(
            kind: 'exam',
            id: _stableExamId(exam),
            title: courseName,
            location: _examLocationOf(exam),
            teacher: '',
            seatNumber: exam.seatNumber.trim(),
            examForm: exam.examForm.trim(),
            startPeriod: 0,
            endPeriod: 0,
            startLabel: _formatHm(start),
            endLabel: _formatHm(end),
            startMs: start.millisecondsSinceEpoch,
            endMs: end.millisecondsSinceEpoch,
            colorIndex: courseColorIndex(courseName),
          ),
        );
      }
    }

    if (items.length > 1) {
      items.sort((a, b) {
        final byStart = a.startMs.compareTo(b.startMs);
        if (byStart != 0) return byStart;
        final byPeriod = a.startPeriod.compareTo(b.startPeriod);
        if (byPeriod != 0) return byPeriod;
        return a.id.compareTo(b.id);
      });
    }

    dayPlans.add(
      WidgetDayPlan(
        dateIso: dateIso,
        week: week,
        weekday: dateUtc.weekday,
        items: List<WidgetTimelineItem>.unmodifiable(items),
      ),
    );
  }

  // 收集未来 examMaxDays 天内的未结束考试，供「无剩余课时展示近期考试倒计时」。
  final upcomingExams = <WidgetUpcomingExam>[];
  final nowMs = now.millisecondsSinceEpoch;
  for (final exam in exams) {
    final start = exam.startTime;
    if (start == null) continue;
    final end = _resolveExamEnd(start, exam.endTime);
    if (end.millisecondsSinceEpoch <= nowMs) continue;
    final examDayUtc = DateTime.utc(start.year, start.month, start.day);
    final diffDays = examDayUtc.difference(todayUtc).inDays;
    if (diffDays > examMaxDays) continue;

    final inTerm = !examDayUtc.isBefore(mondayStartUtc);
    final week = inTerm ? weekOf(mondayStartUtc, examDayUtc) : 0;
    final courseName = exam.courseName.trim();
    upcomingExams.add(
      WidgetUpcomingExam(
        id: _stableExamId(exam),
        courseName: courseName,
        startMs: start.millisecondsSinceEpoch,
        endMs: end.millisecondsSinceEpoch,
        dateIso: formatIsoDate(examDayUtc),
        timeLabel: '${_formatHm(start)}-${_formatHm(end)}',
        week: week > safeMaxWeek ? 0 : week,
        weekday: examDayUtc.weekday,
        location: _examLocationOf(exam),
        seatNumber: exam.seatNumber.trim(),
        examForm: exam.examForm.trim(),
        colorIndex: courseColorIndex(courseName),
      ),
    );
  }
  upcomingExams.sort((a, b) {
    final byStart = a.startMs.compareTo(b.startMs);
    return byStart != 0 ? byStart : a.courseName.compareTo(b.courseName);
  });

  // 预计算未来 horizonDays 覆盖到的全部学期内周次（周一生成含今下 2 周；周二~周日跨入第 3 周时
  // 一并预计算，确保周课表与今日/下一节共享完整 14 天离线窗口，不在第 8 天提前过期）。
  final currentWeek = todayUtc.isBefore(mondayStartUtc)
      ? 1
      : weekOf(mondayStartUtc, todayUtc).clamp(1, safeMaxWeek);
  final horizonEndUtc = DateTime.utc(
    todayUtc.year,
    todayUtc.month,
    todayUtc.day + daysCount - 1,
  );
  final horizonEndWeek = horizonEndUtc.isBefore(mondayStartUtc)
      ? 1
      : weekOf(mondayStartUtc, horizonEndUtc).clamp(1, safeMaxWeek);
  final targetEndWeek = math.min(
    safeMaxWeek,
    math.max(currentWeek + 1, horizonEndWeek),
  );
  final weekTargets = <int>[
    for (var w = currentWeek; w <= targetEndWeek; w++) w,
  ];
  final weeks = <WidgetWeekPlan>[];
  for (final w in weekTargets) {
    final mondayUtc = DateTime.utc(
      mondayStartUtc.year,
      mondayStartUtc.month,
      mondayStartUtc.day + (w - 1) * 7,
    );
    final view = viewForWeek(w);
    final rawKeys = hasReschedules ? rawKeysForWeek(w) : null;
    final sections = sectionsForDate(mondayUtc);

    var maxEntryPeriod = sections.length;
    for (final entry in view.entries) {
      if (entry.endPeriod > maxEntryPeriod) {
        maxEntryPeriod = entry.endPeriod;
      }
    }
    final maxSection = math.max(sections.length, maxEntryPeriod);
    final placedExams = showExamsInWeekGrid && exams.isNotEmpty
        ? projectExamsForWeek(
            exams: exams,
            termStart: mondayStart,
            week: w,
            sections: sections,
            maxGridSection: maxSection,
          ).where((e) => e.isPlaced).toList()
        : const <ProjectedExam>[];

    final layoutEntries = <ScheduleEntry>[
      ...view.entries,
      for (final placed in placedExams)
        ScheduleEntry(
          id: placed.id,
          name: placed.exam.courseName,
          day: placed.day,
          startPeriod: placed.startPeriod,
          endPeriod: placed.endPeriod,
          weeks: <int>[w],
        ),
    ];
    final conflicts = conflictLayout(layoutEntries);

    final blocks = <WidgetWeekBlock>[];
    final rescheduledIds = overlay != null
        ? rescheduledIdsForWeek(w)
        : const <String>{};
    for (final entry in view.entries) {
      final layout = conflicts[entry.id] ?? (index: 0, total: 1);
      final hasExamOverlap = placedExams.any(
        (e) =>
            e.day == entry.day &&
            e.startPeriod <= entry.endPeriod &&
            e.endPeriod >= entry.startPeriod,
      );
      blocks.add(
        WidgetWeekBlock(
          id: entry.id,
          name: entry.name,
          location: roomOnly(entry.location ?? ''),
          teacher: entry.teacher ?? '',
          day: entry.day,
          startPeriod: entry.startPeriod,
          endPeriod: entry.endPeriod,
          conflictIndex: (overlay != null && !hasExamOverlap)
              ? 0
              : layout.index,
          conflictTotal: (overlay != null && !hasExamOverlap)
              ? 1
              : layout.total,
          colorIndex: courseColorIndex(entry.name),
          rescheduled: overlay != null
              ? rescheduledIds.contains(entry.id)
              : (rawKeys != null && !rawKeys.contains(_entryMatchKey(entry))),
        ),
      );
    }
    for (final placed in placedExams) {
      final layout = conflicts[placed.id] ?? (index: 0, total: 1);
      blocks.add(
        WidgetWeekBlock(
          id: placed.id,
          name: placed.exam.courseName.trim(),
          location: formatExamLocation(placed.exam, showLocation: true),
          teacher: placed.timeLabel,
          day: placed.day,
          startPeriod: placed.startPeriod,
          endPeriod: placed.endPeriod,
          conflictIndex: layout.index,
          conflictTotal: layout.total,
          colorIndex: 0,
          isExam: true,
        ),
      );
    }
    blocks.sort((a, b) {
      final byDay = a.day.compareTo(b.day);
      if (byDay != 0) return byDay;
      final byPeriod = a.startPeriod.compareTo(b.startPeriod);
      if (byPeriod != 0) return byPeriod;
      return a.id.compareTo(b.id);
    });

    final dayLabels = <String>[];
    for (var d = 0; d < 7; d++) {
      final dt = DateTime.utc(
        mondayUtc.year,
        mondayUtc.month,
        mondayUtc.day + d,
      );
      dayLabels.add('${dt.month}/${dt.day}');
    }
    final sectionStarts = <String>[];
    final sectionEnds = <String>[];
    for (var p = 1; p <= maxSection; p++) {
      final s = sectionStartMinutes(sections, p);
      final e = sectionEndMinutes(sections, p);
      sectionStarts.add(s == null ? '' : formatClock(s));
      sectionEnds.add(e == null ? '' : formatClock(e));
    }

    weeks.add(
      WidgetWeekPlan(
        week: w,
        startDateIso: formatIsoDate(mondayUtc),
        dayLabels: dayLabels,
        maxSection: maxSection,
        sectionStarts: sectionStarts,
        sectionEnds: sectionEnds,
        blocks: List<WidgetWeekBlock>.unmodifiable(blocks),
      ),
    );
  }

  final canonical = _encodeCanonicalSnapshot(
    signedIn: true,
    termId: termId,
    termStartIso: termStartIso,
    maxWeek: safeMaxWeek,
    days: dayPlans,
    upcomingExams: upcomingExams,
    weeks: weeks,
    styles: styles,
  );
  final fingerprint = fnv1a32Hex(canonical);

  return WidgetSnapshot._withCanonical(
    canonical,
    signedIn: true,
    termId: termId,
    termStartIso: termStartIso,
    maxWeek: safeMaxWeek,
    generatedAtMs: nowMs,
    fingerprint: fingerprint,
    days: List<WidgetDayPlan>.unmodifiable(dayPlans),
    upcomingExams: List<WidgetUpcomingExam>.unmodifiable(upcomingExams),
    weeks: List<WidgetWeekPlan>.unmodifiable(weeks),
    styles: styles,
  );
}

String _encodeCanonicalSnapshot({
  required bool signedIn,
  required String termId,
  required String termStartIso,
  required int maxWeek,
  required List<WidgetDayPlan> days,
  required List<WidgetUpcomingExam> upcomingExams,
  required List<WidgetWeekPlan> weeks,
  required DesktopWidgetConfigSet styles,
}) {
  return jsonEncode(<String, Object?>{
    'v': widgetSnapshotVersion,
    'signedIn': signedIn,
    'termId': termId,
    'termStartIso': termStartIso,
    'maxWeek': maxWeek,
    'days': <Object?>[for (final day in days) day.toJson()],
    'upcomingExams': <Object?>[for (final exam in upcomingExams) exam.toJson()],
    'weeks': <Object?>[for (final week in weeks) week.toJson()],
    'styles': styles.toJson(),
  });
}

String _entryMatchKey(ScheduleEntry entry) =>
    '${entry.id}|${entry.day}|${entry.startPeriod}|${entry.endPeriod}';

DateTime _resolveExamEnd(DateTime start, DateTime? endTime) {
  if (endTime == null) return start.add(const Duration(hours: 2));
  return endTime.isBefore(start) ? start : endTime;
}

String _examLocationOf(ExamItem exam) {
  final classroom = exam.classroom.trim();
  final campus = exam.campus.trim();
  if (classroom.isNotEmpty) return classroom;
  return campus;
}

String _stableCourseIdFromIso(
  String entryId,
  String dateIso,
  int startPeriod,
) => 'c_${fnv1a32Hex('$entryId|$dateIso|$startPeriod')}';

String _stableExamId(ExamItem exam) {
  final startMs = exam.startTime?.millisecondsSinceEpoch ?? 0;
  return 'x_${fnv1a32Hex('${exam.courseName}|$startMs|${exam.classroom}')}';
}

String _formatHm(DateTime dt) {
  final h = dt.hour.toString().padLeft(2, '0');
  final m = dt.minute.toString().padLeft(2, '0');
  return '$h:$m';
}

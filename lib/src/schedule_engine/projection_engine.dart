/// 课表统一投影与叠卡聚类引擎（纯 Dart，零 Flutter 依赖）。
///
/// 主课表网格、课前提醒规划器、Android 桌面小组件共同消费本模块的
/// [ResolvedWeekView] / [OverlapCluster]，确保三端语义 100% 一致：
///  Stage 1: 教务原始展开
///  Stage 2: 整门课补丁（CoursePatch）
///  Stage 3: 放假与整天调课（DayOverrideRule，含 followDayOverride=true 的自建课）
///  Stage 4: 单次课补丁（LessonPatch）与不跟调休的个人日程（CustomCourse）
///  Stage 5: 同步冲突标记挂载 + 统一叠卡连通分量聚类（无并排分栏）
library;

import 'dart:math' as math;

import 'package:zf_academic/zf_academic.dart';

import '../course_text.dart';
import '../stable_hash.dart';
import '../term_calendar.dart';
import '../timetable.dart';
import 'schedule_overlay.dart';

enum CourseSource { official, custom, exam }

enum CourseOverrideKind {
  none,
  dayRescheduled,
  lessonEdited,
  courseEdited,
  custom,
}

/// 最终投影出的一节具体课程实例（供 UI、详情抽屉、提醒、小组件统一消费）。
class ResolvedCourseItem {
  const ResolvedCourseItem({
    required this.instanceId,
    required this.courseUid,
    required this.source,
    required this.name,
    this.teacher = '',
    this.location = '',
    required this.week,
    required this.day,
    required this.startPeriod,
    required this.endPeriod,
    required this.originalWeeks,
    this.originAnchor,
    this.customCourseId,
    this.lessonPatchId,
    this.coursePatchId,
    this.overrideKind = CourseOverrideKind.none,
    this.overrideSummary = '',
    this.note = '',
    this.colorIndex,
    this.followDayOverride = true,
    this.details,
    this.courseCode = '',
    this.examMethod = '',
    this.courseNature = '',
    this.syncConflict,
    this.exam,
  });

  final String instanceId;
  final String courseUid;
  final CourseSource source;
  final String name;
  final String teacher;
  final String location;
  final int week;
  final int day;
  final int startPeriod;
  final int endPeriod;

  /// 该课原始学期周次（调课后依然保留，便于详情页展示）。
  final List<int> originalWeeks;

  final OriginAnchor? originAnchor;
  final String? customCourseId;
  final String? lessonPatchId;
  final String? coursePatchId;
  final CourseOverrideKind overrideKind;
  final String overrideSummary;
  final String note;
  final int? colorIndex;
  final bool followDayOverride;
  final List<ScheduleDetail>? details;
  final String courseCode;
  final String examMethod;
  final String courseNature;
  final SyncConflictRecord? syncConflict;
  final ExamItem? exam;

  bool get isExam => source == CourseSource.exam;

  bool get isModified =>
      overrideKind != CourseOverrideKind.none &&
      overrideKind != CourseOverrideKind.custom;

  bool get isRescheduled =>
      overrideKind == CourseOverrideKind.dayRescheduled ||
      overrideKind == CourseOverrideKind.lessonEdited;

  bool get hasSyncConflict => syncConflict != null && !syncConflict!.resolved;

  ResolvedCourseItem copyWith({
    int? week,
    int? day,
    int? startPeriod,
    int? endPeriod,
    String? name,
    String? teacher,
    String? location,
    String? lessonPatchId,
    String? coursePatchId,
    CourseOverrideKind? overrideKind,
    String? overrideSummary,
    String? note,
    SyncConflictRecord? syncConflict,
  }) => ResolvedCourseItem(
    instanceId: instanceId,
    courseUid: courseUid,
    source: source,
    name: name ?? this.name,
    teacher: teacher ?? this.teacher,
    location: location ?? this.location,
    week: week ?? this.week,
    day: day ?? this.day,
    startPeriod: startPeriod ?? this.startPeriod,
    endPeriod: endPeriod ?? this.endPeriod,
    originalWeeks: originalWeeks,
    originAnchor: originAnchor,
    customCourseId: customCourseId,
    lessonPatchId: lessonPatchId ?? this.lessonPatchId,
    coursePatchId: coursePatchId ?? this.coursePatchId,
    overrideKind: overrideKind ?? this.overrideKind,
    overrideSummary: overrideSummary ?? this.overrideSummary,
    note: note ?? this.note,
    colorIndex: colorIndex,
    followDayOverride: followDayOverride,
    details: details,
    courseCode: courseCode,
    examMethod: examMethod,
    courseNature: courseNature,
    syncConflict: syncConflict ?? this.syncConflict,
    exam: exam,
  );
}

/// 同一天节次相交的课程连通分量（统一叠卡模型）。
class OverlapCluster {
  const OverlapCluster({
    required this.clusterKey,
    required this.day,
    required this.startPeriod,
    required this.endPeriod,
    required this.items,
    required this.pinnedItem,
  });

  /// 用于持久化置顶记忆的稳定键（`w$week|d$day|p$start-$end`）。
  final String clusterKey;
  final int day;
  final int startPeriod;
  final int endPeriod;

  /// 簇内全部课程（置顶主课排在首位）。
  final List<ResolvedCourseItem> items;

  /// 网格主显 & 提醒触发的置顶课程。
  final ResolvedCourseItem pinnedItem;

  bool get hasOverlap => items.length > 1;
  int get extraCount => items.length - 1;
}

/// 单日表头微标状态（用于「假」「调」微标与表头点击直达管理）。
class DayBannerInfo {
  const DayBannerInfo({
    this.isHoliday = false,
    this.hasMovedIn = false,
    this.hasMovedOut = false,
    this.ruleIds = const <String>[],
    this.summary = '',
  });

  final bool isHoliday;
  final bool hasMovedIn;
  final bool hasMovedOut;
  final List<String> ruleIds;
  final String summary;

  bool get hasBadge => isHoliday || hasMovedIn || hasMovedOut;
}

/// 某一周的完整投影视图。
class ResolvedWeekView {
  const ResolvedWeekView({
    required this.week,
    this.items = const <ResolvedCourseItem>[],
    this.clustersByDay = const <int, List<OverlapCluster>>{},
    this.dayBanners = const <int, DayBannerInfo>{},
    this.unplacedExams = const <ProjectedExam>[],
  });

  final int week;
  final List<ResolvedCourseItem> items;
  final Map<int, List<OverlapCluster>> clustersByDay;
  final Map<int, DayBannerInfo> dayBanners;

  /// 当周落在作息间隙/边界外而无法吸附进节次网格的考试（供表头下方兜底条展示）。
  final List<ProjectedExam> unplacedExams;

  bool hasOverlapOn(int day) =>
      clustersByDay[day]?.any((c) => c.hasOverlap) ?? false;

  /// 供提醒规划器使用：每个重叠簇只取置顶主课。
  List<ResolvedCourseItem> get pinnedItems => <ResolvedCourseItem>[
    for (var day = 1; day <= 7; day++)
      for (final cluster in clustersByDay[day] ?? const <OverlapCluster>[])
        cluster.pinnedItem,
  ];
}

/// 日期预览结果（供调课/放假抽屉实时展示当天真实课程名与数量）。
class DayPreviewSummary {
  const DayPreviewSummary({
    required this.dateIso,
    required this.week,
    required this.weekday,
    required this.courseNames,
  });

  final String dateIso;
  final int week;
  final int weekday;
  final List<String> courseNames;

  int get count => courseNames.length;
}

DateTime? _parseIsoDateUtc(String iso) {
  final parts = iso.split('-');
  if (parts.length != 3) return null;
  final y = int.tryParse(parts[0]);
  final m = int.tryParse(parts[1]);
  final d = int.tryParse(parts[2]);
  if (y == null || m == null || d == null) return null;
  return DateTime.utc(y, m, d);
}

int _weekOfUtc(DateTime termMondayUtc, DateTime dateUtc) {
  final diff = dateUtc.difference(termMondayUtc).inDays;
  if (diff < 0) return 0;
  return diff ~/ 7 + 1;
}

String _shortDateLabel(DateTime date) {
  const weekdays = <String>['一', '二', '三', '四', '五', '六', '日'];
  return '${date.month}/${date.day} 周${weekdays[date.weekday - 1]}';
}

/// 计算指定周的纯教务原始投影视图（无日期/校历依赖、不叠加调课覆盖层与考试）。
///
/// 供「其他学期课表」独立页消费，复用同一套 [_clusterDayItems] 叠卡连通分量算法。
ResolvedWeekView projectRawScheduleWeek({
  required Schedule schedule,
  required int week,
}) {
  if (week < 1) return ResolvedWeekView(week: week);
  final items = <ResolvedCourseItem>[];
  for (final entry in schedule.entries) {
    if (entry.weeks.isNotEmpty && !entry.weeks.contains(week)) continue;
    final uid = courseUidOf(entry, schedule.termId);
    final anchor = OriginAnchor(
      courseUid: uid,
      week: week,
      day: entry.day,
      startPeriod: entry.startPeriod,
      endPeriod: entry.endPeriod,
    );
    items.add(
      ResolvedCourseItem(
        instanceId: '${anchor.key}|${entry.id}',
        courseUid: uid,
        source: CourseSource.official,
        name: entry.name,
        teacher: entry.teacher?.trim() ?? '',
        location: entry.location?.trim() ?? '',
        week: week,
        day: entry.day,
        startPeriod: entry.startPeriod,
        endPeriod: entry.endPeriod,
        originalWeeks: entry.weeks,
        originAnchor: anchor,
        details: entry.details,
        courseCode: entry.courseCode?.trim() ?? '',
        examMethod: entry.examMethod?.trim() ?? '',
        courseNature: entry.courseNature?.trim() ?? '',
      ),
    );
  }

  final clustersByDay = _buildClustersByDay(
    week: week,
    items: items,
    pinnedInstances: const <String, String>{},
  );

  return ResolvedWeekView(
    week: week,
    items: List<ResolvedCourseItem>.unmodifiable(items),
    clustersByDay: clustersByDay,
  );
}

/// 计算指定周的完整投影视图。
///
/// 传入 [exams] 与 [examSections] 时，会在 Stage 5 聚类前自然合入本学期考试
/// （考试不跟放假/调课，默认优先置顶）；未传 [exams] 的调用方（如课前提醒）零侵入。
ResolvedWeekView projectScheduleWeek({
  required Schedule schedule,
  required ScheduleOverlay overlay,
  required DateTime termStart,
  required int week,
  required int maxWeek,
  List<ExamItem> exams = const <ExamItem>[],
  List<SectionTime> examSections = const <SectionTime>[],
  int examMaxGridSection = 0,
}) {
  final startMonday = mondayOf(termStart);
  final startMondayUtc = DateTime.utc(
    startMonday.year,
    startMonday.month,
    startMonday.day,
  );

  // 索引整门课补丁、单次课补丁、未解决同步冲突
  final coursePatchByUid = <String, CoursePatch>{
    for (final cp in overlay.coursePatches) cp.courseUid: cp,
  };
  final lessonPatchByOrigin = <String, LessonPatch>{
    for (final lp in overlay.lessonPatches) lp.origin.key: lp,
  };
  final conflictByPatchId = <String, SyncConflictRecord>{
    for (final c in overlay.unresolvedConflicts)
      if (c.patchId != null) c.patchId!: c,
  };
  final conflictByCustomId = <String, SyncConflictRecord>{
    for (final c in overlay.unresolvedConflicts)
      if (c.customCourseId != null) c.customCourseId!: c,
  };

  // 解析影响当前周的按天规则（放假区间 + 调入/调出）
  final holidayDays = <int, List<String>>{};
  final moveOutByDateIso = <String, DayOverrideRule>{};
  final moveInToTargetDay =
      <
        int,
        List<
          ({DayOverrideRule rule, int srcWeek, int srcDay, DateTime srcDate})
        >
      >{};
  final moveOutDayRuleIds = <int, List<String>>{};
  final moveOutDaySummaries = <int, String>{};
  final moveInDaySummaries = <int, String>{};
  final sourceWeeksNeeded = <int>{week};

  // 本周 7 天的 UTC 日期表（仅放假区间判定使用）
  final weekDateUtcByDay = <int, DateTime>{};
  for (var d = 1; d <= 7; d++) {
    weekDateUtcByDay[d] = DateTime.utc(
      startMondayUtc.year,
      startMondayUtc.month,
      startMondayUtc.day + (week - 1) * 7 + (d - 1),
    );
  }

  for (final rule in overlay.dayOverrides) {
    if (rule.mode == DayOverrideMode.holiday) {
      final s = _parseIsoDateUtc(rule.startDateIso);
      final e = _parseIsoDateUtc(rule.effectiveEndDateIso);
      if (s == null || e == null) continue;
      for (var d = 1; d <= 7; d++) {
        final cur = weekDateUtcByDay[d]!;
        if (!cur.isBefore(s) && !cur.isAfter(e)) {
          (holidayDays[d] ??= <String>[]).add(rule.id);
        }
      }
    } else if (rule.mode == DayOverrideMode.moveDate) {
      final src = _parseIsoDateUtc(rule.startDateIso);
      final dst = _parseIsoDateUtc(rule.targetDateIso ?? '');
      if (src == null || dst == null) continue;
      moveOutByDateIso.putIfAbsent(rule.startDateIso, () => rule);

      final srcW = _weekOfUtc(startMondayUtc, src);
      final dstW = _weekOfUtc(startMondayUtc, dst);
      if (srcW == week) {
        (moveOutDayRuleIds[src.weekday] ??= <String>[]).add(rule.id);
        moveOutDaySummaries[src.weekday] = '本日课程已调至 ${_shortDateLabel(dst)}';
      }
      if (dstW == week && srcW >= 1 && srcW <= maxWeek) {
        sourceWeeksNeeded.add(srcW);
        (moveInToTargetDay[dst.weekday] ??=
                <
                  ({
                    DayOverrideRule rule,
                    int srcWeek,
                    int srcDay,
                    DateTime srcDate,
                  })
                >[])
            .add((
              rule: rule,
              srcWeek: srcW,
              srcDay: src.weekday,
              srcDate: src,
            ));
        moveInDaySummaries[dst.weekday] = '已调入 ${_shortDateLabel(src)} 课程';
      }
    }
  }

  // 跨周单次调课也需要把原周展开进来
  for (final lp in overlay.lessonPatches) {
    if (lp.targetWeek == week && lp.origin.week != week) {
      sourceWeeksNeeded.add(lp.origin.week);
    }
  }

  // Stage 1 + Stage 2：生成候选原始实例（教务课 + followDayOverride 自建课）
  final candidates = <ResolvedCourseItem>[];

  for (final entry in schedule.entries) {
    final uid = courseUidOf(entry, schedule.termId);
    final cp = coursePatchByUid[uid];
    if (cp != null && cp.hidden) continue;

    for (final w in sourceWeeksNeeded) {
      final matchesWeek = entry.weeks.isEmpty
          ? (w >= 1 && w <= maxWeek)
          : entry.weeks.contains(w);
      if (!matchesWeek) continue;
      final anchor = OriginAnchor(
        courseUid: uid,
        week: w,
        day: entry.day,
        startPeriod: entry.startPeriod,
        endPeriod: entry.endPeriod,
      );
      final isCourseEdited = cp != null && !cp.isEmpty;
      candidates.add(
        ResolvedCourseItem(
          instanceId: anchor.key,
          courseUid: uid,
          source: CourseSource.official,
          name: cp?.name ?? entry.name,
          teacher: cp?.teacher ?? (entry.teacher?.trim() ?? ''),
          location: cp?.location ?? (entry.location?.trim() ?? ''),
          week: w,
          day: entry.day,
          startPeriod: entry.startPeriod,
          endPeriod: entry.endPeriod,
          originalWeeks: entry.weeks,
          originAnchor: anchor,
          coursePatchId: cp?.id,
          overrideKind: isCourseEdited
              ? CourseOverrideKind.courseEdited
              : CourseOverrideKind.none,
          overrideSummary: isCourseEdited ? '已修改整门课信息' : '',
          note: cp?.note ?? '',
          details: entry.details,
          courseCode: entry.courseCode?.trim() ?? '',
          examMethod: entry.examMethod?.trim() ?? '',
          courseNature: entry.courseNature?.trim() ?? '',
          syncConflict: cp == null ? null : conflictByPatchId[cp.id],
        ),
      );
    }
  }

  for (final custom in overlay.customCourses) {
    if (!custom.followDayOverride) continue;
    for (final w in sourceWeeksNeeded) {
      if (!custom.weeks.contains(w)) continue;
      candidates.add(
        ResolvedCourseItem(
          instanceId: 'custom:${custom.id}|w$w',
          courseUid: custom.courseUid,
          source: CourseSource.custom,
          name: custom.name,
          teacher: custom.teacher,
          location: custom.location,
          week: w,
          day: custom.day,
          startPeriod: custom.startPeriod,
          endPeriod: custom.endPeriod,
          originalWeeks: custom.weeks,
          customCourseId: custom.id,
          overrideKind: CourseOverrideKind.custom,
          note: custom.note,
          colorIndex: custom.colorIndex,
          followDayOverride: true,
          syncConflict: conflictByCustomId[custom.id],
        ),
      );
    }
  }

  // Stage 3：应用放假与整天调课（只产出落在目标周的实例；目标日原有课共存不抑制）
  final afterDayOverrides = <ResolvedCourseItem>[];
  final hasMoveOutRules = moveOutByDateIso.isNotEmpty;
  for (final item in candidates) {
    final lp = item.originAnchor == null
        ? null
        : lessonPatchByOrigin[item.originAnchor!.key];
    // 显式单次调课优先于整天调课，避免跨周单次补丁被原日期的整天调课吞掉。
    if (lp != null && lp.hasTimeChange) {
      if ((lp.targetWeek ?? item.week) == week) {
        afterDayOverrides.add(item);
      }
      continue;
    }

    if (hasMoveOutRules) {
      final itemDateUtc = DateTime.utc(
        startMondayUtc.year,
        startMondayUtc.month,
        startMondayUtc.day + (item.week - 1) * 7 + (item.day - 1),
      );
      final movedRule = moveOutByDateIso[formatIsoDate(itemDateUtc)];
      if (movedRule != null) {
        // 该日被整天挪走：仅当目标日落在本周时投影进来
        final dstUtc = _parseIsoDateUtc(movedRule.targetDateIso ?? '');
        if (dstUtc != null && _weekOfUtc(startMondayUtc, dstUtc) == week) {
          // 若目标日同时被标为放假，则遵循放假
          if (!holidayDays.containsKey(dstUtc.weekday)) {
            afterDayOverrides.add(
              item.copyWith(
                week: week,
                day: dstUtc.weekday,
                overrideKind: item.source == CourseSource.custom
                    ? CourseOverrideKind.custom
                    : CourseOverrideKind.dayRescheduled,
                overrideSummary: '由 ${_shortDateLabel(itemDateUtc)} 调入',
              ),
            );
          }
        }
        continue;
      }
    }

    // 未被挪走：仅保留原本就在本周、且当天未放假，或有跨周单次补丁指向本周的课
    if (item.week == week) {
      if (holidayDays.containsKey(item.day)) continue;
      afterDayOverrides.add(item);
    } else if (lp != null && lp.targetWeek == week) {
      afterDayOverrides.add(item);
    }
  }

  // Stage 4：应用单次课补丁（LessonPatch）+ 注入不跟调休的个人日程
  final finalItems = <ResolvedCourseItem>[];
  for (final item in afterDayOverrides) {
    final lp = item.originAnchor == null
        ? null
        : lessonPatchByOrigin[item.originAnchor!.key];
    if (lp == null) {
      if (item.week == week) finalItems.add(item);
      continue;
    }
    if (lp.hidden) continue;

    final resolvedWeek = lp.targetWeek ?? item.week;
    if (resolvedWeek != week) continue;

    final resolvedDay = lp.targetDay ?? item.day;
    final resolvedStart = lp.targetStartPeriod ?? item.startPeriod;
    final resolvedEnd = lp.targetEndPeriod ?? item.endPeriod;
    final conflict = conflictByPatchId[lp.id];

    final summaryParts = <String>[
      if (item.overrideSummary.isNotEmpty) item.overrideSummary,
      if (lp.hasTimeChange) '已临时调整时间',
      if (lp.name != null) '已改课名',
      if (lp.location != null) '已改地点',
      if (lp.teacher != null) '已改教师',
    ];

    finalItems.add(
      item.copyWith(
        week: resolvedWeek,
        day: resolvedDay,
        startPeriod: resolvedStart,
        endPeriod: resolvedEnd,
        name: lp.name ?? item.name,
        teacher: lp.teacher ?? item.teacher,
        location: lp.location ?? item.location,
        lessonPatchId: lp.id,
        overrideKind: CourseOverrideKind.lessonEdited,
        overrideSummary: summaryParts.isEmpty
            ? '已修改本次课'
            : summaryParts.join(' · '),
        note: lp.note ?? item.note,
        syncConflict: conflict,
      ),
    );
  }

  // 注入个人日程（followDayOverride == false），免疫放假与整天调课
  for (final custom in overlay.customCourses) {
    if (custom.followDayOverride) continue;
    if (!custom.weeks.contains(week)) continue;
    finalItems.add(
      ResolvedCourseItem(
        instanceId: 'custom:${custom.id}|w$week',
        courseUid: custom.courseUid,
        source: CourseSource.custom,
        name: custom.name,
        teacher: custom.teacher,
        location: custom.location,
        week: week,
        day: custom.day,
        startPeriod: custom.startPeriod,
        endPeriod: custom.endPeriod,
        originalWeeks: custom.weeks,
        customCourseId: custom.id,
        overrideKind: CourseOverrideKind.custom,
        note: custom.note,
        colorIndex: custom.colorIndex,
        followDayOverride: false,
        syncConflict: conflictByCustomId[custom.id],
      ),
    );
  }

  // Stage 4.5：合入本学期周课表考试（免疫放假/调课，无法对齐节次者分流至 unplacedExams）
  final unplacedExams = <ProjectedExam>[];
  if (exams.isNotEmpty) {
    final maxSec = examMaxGridSection > 0
        ? examMaxGridSection
        : examSections.length;
    for (final p in projectExamsForWeek(
      exams: exams,
      termStart: termStart,
      week: week,
      sections: examSections,
      maxGridSection: maxSec,
    )) {
      if (p.isPlaced) {
        finalItems.add(
          ResolvedCourseItem(
            instanceId: p.id,
            courseUid: p.id,
            source: CourseSource.exam,
            name: p.exam.courseName,
            teacher: p.timeLabel,
            location: formatExamLocation(p.exam, showLocation: true),
            week: week,
            day: p.day,
            startPeriod: p.startPeriod,
            endPeriod: p.endPeriod,
            originalWeeks: <int>[week],
            followDayOverride: false,
            exam: p.exam,
          ),
        );
      } else {
        unplacedExams.add(p);
      }
    }
  }

  // Stage 5：单遍按天分桶并聚类为统一叠卡（OverlapCluster），同时生成表头微标
  final clustersByDay = _buildClustersByDay(
    week: week,
    items: finalItems,
    pinnedInstances: overlay.pinnedInstances,
  );

  final dayBanners = <int, DayBannerInfo>{};
  for (var d = 1; d <= 7; d++) {
    final hIds = holidayDays[d] ?? const <String>[];
    final inList = moveInToTargetDay[d] ?? const [];
    final outIds = moveOutDayRuleIds[d] ?? const <String>[];
    if (hIds.isEmpty && inList.isEmpty && outIds.isEmpty) continue;
    final ruleIds = <String>[
      ...hIds,
      for (final m in inList) m.rule.id,
      ...outIds,
    ];
    final parts = <String>[
      if (hIds.isNotEmpty) '放假停课',
      if (moveInDaySummaries[d] != null) moveInDaySummaries[d]!,
      if (moveOutDaySummaries[d] != null) moveOutDaySummaries[d]!,
    ];
    dayBanners[d] = DayBannerInfo(
      isHoliday: hIds.isNotEmpty,
      hasMovedIn: inList.isNotEmpty,
      hasMovedOut: outIds.isNotEmpty,
      ruleIds: ruleIds,
      summary: parts.join(' · '),
    );
  }

  return ResolvedWeekView(
    week: week,
    items: finalItems,
    clustersByDay: clustersByDay,
    dayBanners: dayBanners,
    unplacedExams: List<ProjectedExam>.unmodifiable(unplacedExams),
  );
}

Map<int, List<OverlapCluster>> _buildClustersByDay({
  required int week,
  required List<ResolvedCourseItem> items,
  required Map<String, String> pinnedInstances,
}) {
  if (items.isEmpty) return const <int, List<OverlapCluster>>{};
  final byDay = <int, List<ResolvedCourseItem>>{};
  for (final it in items) {
    if (it.day >= 1 && it.day <= 7) {
      (byDay[it.day] ??= <ResolvedCourseItem>[]).add(it);
    }
  }
  final clustersByDay = <int, List<OverlapCluster>>{};
  for (var d = 1; d <= 7; d++) {
    final dayItems = byDay[d];
    if (dayItems == null || dayItems.isEmpty) continue;
    clustersByDay[d] = _clusterDayItems(
      week: week,
      day: d,
      items: dayItems,
      pinnedInstances: pinnedInstances,
    );
  }
  return clustersByDay;
}

int _defaultPinPriority(ResolvedCourseItem item) {
  if (item.isExam) return -1;
  switch (item.overrideKind) {
    case CourseOverrideKind.lessonEdited:
      return 0;
    case CourseOverrideKind.dayRescheduled:
      return 1;
    case CourseOverrideKind.courseEdited:
      return 2;
    case CourseOverrideKind.none:
      return 3;
    case CourseOverrideKind.custom:
      return 4;
  }
}

List<OverlapCluster> _clusterDayItems({
  required int week,
  required int day,
  required List<ResolvedCourseItem> items,
  required Map<String, String> pinnedInstances,
}) {
  items.sort((a, b) {
    final s = a.startPeriod.compareTo(b.startPeriod);
    if (s != 0) return s;
    final e = b.endPeriod.compareTo(a.endPeriod);
    if (e != 0) return e;
    return a.instanceId.compareTo(b.instanceId);
  });

  final clusters = <OverlapCluster>[];
  var group = <ResolvedCourseItem>[items.first];
  var groupStart = items.first.startPeriod;
  var groupEnd = items.first.endPeriod;

  void flushGroup() {
    final key = 'w$week|d$day|p$groupStart-$groupEnd';
    final pinnedId = pinnedInstances[key];
    group.sort((a, b) {
      if (a.instanceId == pinnedId) return -1;
      if (b.instanceId == pinnedId) return 1;
      final p = _defaultPinPriority(a).compareTo(_defaultPinPriority(b));
      if (p != 0) return p;
      return a.instanceId.compareTo(b.instanceId);
    });
    clusters.add(
      OverlapCluster(
        clusterKey: key,
        day: day,
        startPeriod: groupStart,
        endPeriod: groupEnd,
        items: List<ResolvedCourseItem>.unmodifiable(group),
        pinnedItem: group.first,
      ),
    );
  }

  for (var i = 1; i < items.length; i++) {
    final item = items[i];
    if (item.startPeriod <= groupEnd) {
      group.add(item);
      if (item.endPeriod > groupEnd) groupEnd = item.endPeriod;
    } else {
      flushGroup();
      group = <ResolvedCourseItem>[item];
      groupStart = item.startPeriod;
      groupEnd = item.endPeriod;
    }
  }
  flushGroup();
  return clusters;
}

/// 从已投影的周视图中提取指定日期的真实课程摘要（排除考试，供放假/调课抽屉复用缓存）。
DayPreviewSummary summarizeDayFromWeekView(
  ResolvedWeekView view, {
  required DateTime date,
}) {
  final dateUtc = DateTime.utc(date.year, date.month, date.day);
  final dayItems =
      view.items.where((it) => it.day == dateUtc.weekday && !it.isExam).toList()
        ..sort((a, b) => a.startPeriod.compareTo(b.startPeriod));
  return DayPreviewSummary(
    dateIso: formatIsoDate(dateUtc),
    week: view.week,
    weekday: dateUtc.weekday,
    courseNames: <String>[for (final it in dayItems) it.name],
  );
}

/// 预览任意日期的真实课程摘要（供放假/调课抽屉实时显示课名与节数）。
DayPreviewSummary projectDayPreview({
  required Schedule schedule,
  required ScheduleOverlay overlay,
  required DateTime termStart,
  required DateTime date,
  required int maxWeek,
}) {
  final startMonday = mondayOf(termStart);
  final startUtc = DateTime.utc(
    startMonday.year,
    startMonday.month,
    startMonday.day,
  );
  final dateUtc = DateTime.utc(date.year, date.month, date.day);
  final w = _weekOfUtc(startUtc, dateUtc);
  if (w < 1 || w > maxWeek) {
    return DayPreviewSummary(
      dateIso: formatIsoDate(dateUtc),
      week: w,
      weekday: dateUtc.weekday,
      courseNames: const <String>[],
    );
  }
  final view = projectScheduleWeek(
    schedule: schedule,
    overlay: overlay,
    termStart: termStart,
    week: w,
    maxWeek: maxWeek,
  );
  return summarizeDayFromWeekView(view, date: dateUtc);
}

/// 旧版 `app_prefs.json` `reschedules` 一次性读取迁移结构（仅用于老用户无损迁移）。
class LegacyRescheduleRule {
  const LegacyRescheduleRule({
    required this.id,
    required this.fromMonth,
    required this.fromDay,
    required this.toMonth,
    required this.toDay,
  });

  final String id;
  final int fromMonth;
  final int fromDay;
  final int toMonth;
  final int toDay;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'fromMonth': fromMonth,
    'fromDay': fromDay,
    'toMonth': toMonth,
    'toDay': toDay,
  };

  static LegacyRescheduleRule? fromJson(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;
    final id = (raw['id'] as String?) ?? '';
    final fromMonth = (raw['fromMonth'] as num?)?.toInt();
    final fromDay = (raw['fromDay'] as num?)?.toInt();
    final toMonth = (raw['toMonth'] as num?)?.toInt();
    final toDay = (raw['toDay'] as num?)?.toInt();
    if (id.isEmpty ||
        fromMonth == null ||
        fromDay == null ||
        toMonth == null ||
        toDay == null) {
      return null;
    }
    return LegacyRescheduleRule(
      id: id,
      fromMonth: fromMonth,
      fromDay: fromDay,
      toMonth: toMonth,
      toDay: toDay,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LegacyRescheduleRule &&
          other.id == id &&
          other.fromMonth == fromMonth &&
          other.fromDay == fromDay &&
          other.toMonth == toMonth &&
          other.toDay == toDay;

  @override
  int get hashCode => Object.hash(id, fromMonth, fromDay, toMonth, toDay);
}

/// 将旧版无年份 `LegacyRescheduleRule(fromMonth/fromDay -> toMonth/toDay)` 一次性迁移为
/// 新版明确 ISO 日期的 [DayOverrideRule]，同时修正旧版“节前调休跨到明年”的年份错误。
List<DayOverrideRule> migrateLegacyReschedules({
  required List<LegacyRescheduleRule> legacyRules,
  required DateTime termStart,
}) {
  if (legacyRules.isEmpty) return const <DayOverrideRule>[];
  final startUtc = DateTime.utc(termStart.year, termStart.month, termStart.day);

  DateTime resolveInTerm(int month, int day) {
    var d = DateTime.utc(startUtc.year, month, day);
    if (d.isBefore(startUtc)) {
      d = DateTime.utc(startUtc.year + 1, month, day);
    }
    return d;
  }

  return <DayOverrideRule>[
    for (final rule in legacyRules)
      DayOverrideRule(
        id: 'mig_${rule.id}',
        mode: DayOverrideMode.moveDate,
        startDateIso: formatIsoDate(
          resolveInTerm(rule.fromMonth, rule.fromDay),
        ),
        targetDateIso: formatIsoDate(resolveInTerm(rule.toMonth, rule.toDay)),
      ),
  ];
}

// ---------------------------------------------------------------------------
// 周课表考试投影（过滤不完整时间 + 容差节次吸附 + 无法对齐分流）
// ---------------------------------------------------------------------------

const int maxExamWeekCap = 30;
const int maxExtendedWeekCap = 52;

/// 整天调课（`moveDate`）目标日期覆盖的最大教学周（受 [cap] 保护）。
int maxDayOverrideWeekOf(
  List<DayOverrideRule> rules,
  DateTime termStart, {
  int cap = maxExtendedWeekCap,
}) {
  if (rules.isEmpty) return 0;
  final m = mondayOf(termStart);
  final mUtc = DateTime.utc(m.year, m.month, m.day);
  var maxW = 0;
  for (final r in rules) {
    if (r.mode != DayOverrideMode.moveDate) continue;
    final dst = _parseIsoDateUtc(r.targetDateIso ?? '');
    if (dst != null) maxW = math.max(maxW, _weekOfUtc(mUtc, dst));
  }
  return math.min(maxW, cap);
}

/// 投影后的单场周课表考试（[startPeriod] == 0 表示落在作息间隙外，归入顶部兜底条）。
class ProjectedExam {
  const ProjectedExam({
    required this.id,
    required this.exam,
    required this.day,
    required this.startPeriod,
    required this.endPeriod,
    required this.startMinutes,
    required this.timeLabel,
  });

  final String id;
  final ExamItem exam;
  final int day;
  final int startPeriod;
  final int endPeriod;
  final int startMinutes;
  final String timeLabel;

  bool get isPlaced => startPeriod > 0;
}

/// 考试是否具备完整单日起止时刻（允许精确至次日 00:00）。
bool hasCompleteExamTime(ExamItem exam) {
  final start = exam.startTime;
  final end = exam.endTime;
  if (start == null || end == null || !end.isAfter(start)) return false;
  final sDay = DateTime.utc(start.year, start.month, start.day);
  final eDay = DateTime.utc(end.year, end.month, end.day);
  final diff = eDay.difference(sDay).inDays;
  return diff == 0 ||
      (diff == 1 &&
          end.hour == 0 &&
          end.minute == 0 &&
          end.second == 0 &&
          end.millisecond == 0);
}

/// 格式化考试地点与座号；[showLocation] 为 false 时返回空串。
String formatExamLocation(ExamItem exam, {required bool showLocation}) {
  if (!showLocation) return '';
  final room = roomOnly(exam.classroom);
  final base = room.isNotEmpty ? room : exam.campus.trim();
  final seat = exam.seatNumber.trim();
  if (seat.isEmpty) return base;
  final seatLabel = seat.endsWith('座') ? seat : '$seat座';
  return base.isEmpty ? seatLabel : '$base · $seatLabel';
}

/// 有效完整时刻考试所覆盖的最大教学周（受 [cap] 保护）。
int maxExamWeekOf(
  List<ExamItem> exams,
  DateTime termStart, {
  int cap = maxExamWeekCap,
}) {
  if (exams.isEmpty) return 0;
  final m = mondayOf(termStart);
  final mUtc = DateTime.utc(m.year, m.month, m.day);
  var maxW = 0;
  for (final exam in exams) {
    if (!hasCompleteExamTime(exam)) continue;
    final s = exam.startTime!;
    final dUtc = DateTime.utc(s.year, s.month, s.day);
    if (dUtc.isBefore(mUtc)) continue;
    final w = _weekOfUtc(mUtc, dUtc);
    if (w > maxW) maxW = w;
  }
  return maxW > cap ? cap : maxW;
}

/// 将本学期考试投影至指定周 [week]：按容差重叠吸附节次，无法落入任意节次者置 `startPeriod = 0`。
List<ProjectedExam> projectExamsForWeek({
  required List<ExamItem> exams,
  required DateTime termStart,
  required int week,
  required List<SectionTime> sections,
  required int maxGridSection,
}) {
  if (exams.isEmpty || week < 1) return const <ProjectedExam>[];
  final m = mondayOf(termStart);
  final mUtc = DateTime.utc(m.year, m.month, m.day);
  final validSections = <SectionTime>[];
  var isSorted = true;
  var lastPeriod = -1;
  for (final s in sections) {
    if (s.period >= 1 &&
        s.period <= maxGridSection &&
        s.endMinutes > s.startMinutes) {
      if (s.period < lastPeriod) isSorted = false;
      lastPeriod = s.period;
      validSections.add(s);
    }
  }
  if (!isSorted && validSections.length > 1) {
    validSections.sort((a, b) => a.period.compareTo(b.period));
  }

  final result = <ProjectedExam>[];
  final seen = <String>{};
  for (final exam in exams) {
    if (!hasCompleteExamTime(exam)) continue;
    final start = exam.startTime!;
    final end = exam.endTime!;
    final dUtc = DateTime.utc(start.year, start.month, start.day);
    if (dUtc.isBefore(mUtc) || _weekOfUtc(mUtc, dUtc) != week) continue;

    final id =
        'exam_${fnv1a32Hex('${exam.courseName}|${start.millisecondsSinceEpoch}|${end.millisecondsSinceEpoch}|${exam.classroom}|${exam.seatNumber}')}';
    if (!seen.add(id)) continue;

    final startMin = start.hour * 60 + start.minute;
    final eDay = DateTime.utc(end.year, end.month, end.day);
    final endMin = eDay.isAfter(dUtc) ? 24 * 60 : end.hour * 60 + end.minute;
    final dur = endMin - startMin;

    var pStart = 0;
    var pEnd = 0;
    for (final s in validSections) {
      final overlap =
          math.min(endMin, s.endMinutes) - math.max(startMin, s.startMinutes);
      if (overlap <= 0) continue;
      final threshold = math.min(15, (s.durationMinutes * 0.35).round());
      if (overlap >= threshold || overlap * 2 >= dur) {
        if (pStart == 0) pStart = s.period;
        pEnd = s.period;
      }
    }

    String hm(int mins) =>
        '${(mins ~/ 60).toString().padLeft(2, '0')}:${(mins % 60).toString().padLeft(2, '0')}';

    result.add(
      ProjectedExam(
        id: id,
        exam: exam,
        day: dUtc.weekday,
        startPeriod: pStart,
        endPeriod: pEnd,
        startMinutes: startMin,
        timeLabel: '${hm(startMin)}-${hm(endMin)}',
      ),
    );
  }
  result.sort((a, b) {
    final c = a.day.compareTo(b.day);
    if (c != 0) return c;
    final t = a.startMinutes.compareTo(b.startMinutes);
    return t != 0 ? t : a.exam.courseName.compareTo(b.exam.courseName);
  });
  return List<ProjectedExam>.unmodifiable(result);
}

/// 单日课程实例的精确本地时间戳投影（供课前提醒与桌面小组件共用）。
class ProjectedDayCourse {
  const ProjectedDayCourse({
    required this.item,
    required this.week,
    required this.startPeriod,
    required this.endPeriod,
    required this.startMinutes,
    required this.endMinutes,
    required this.startMs,
    required this.endMs,
  });

  final ResolvedCourseItem item;
  final int week;
  final int startPeriod;
  final int endPeriod;
  final int startMinutes;
  final int endMinutes;
  final int startMs;
  final int endMs;
}

/// 跨多日投影缓存：按周缓存投影视图、按作息表缓存对齐节次、统一 `strictWeekOf`
/// 学期边界校验、`endPeriod` 合法化与夏令时安全本地毫秒换算。
class ScheduleDayProjector {
  ScheduleDayProjector({
    required this.schedule,
    required this.overlay,
    required DateTime termStart,
    required this.timetables,
    required this.sectionCounts,
    required int maxWeek,
  }) : maxWeek = maxWeek < 1 ? 1 : maxWeek,
       termStartMonday = mondayOf(termStart),
       termStartMondayUtc = _utcMondayOf(termStart);

  static DateTime _utcMondayOf(DateTime date) {
    final monday = mondayOf(date);
    return DateTime.utc(monday.year, monday.month, monday.day);
  }

  final Schedule schedule;
  final ScheduleOverlay overlay;
  final DateTime termStartMonday;
  final DateTime termStartMondayUtc;
  final List<Timetable> timetables;
  final Map<PeriodGroup, int> sectionCounts;
  final int maxWeek;

  final Map<int, ResolvedWeekView> _resolvedViews = <int, ResolvedWeekView>{};
  final Map<int, Map<int, List<ResolvedCourseItem>>> _weekItemsByDay =
      <int, Map<int, List<ResolvedCourseItem>>>{};
  final Map<String, List<SectionTime>> _sectionCache =
      <String, List<SectionTime>>{};
  List<SectionTime>? _fallbackSections;

  ResolvedWeekView resolvedForWeek(int week) =>
      _resolvedViews[week] ??= projectScheduleWeek(
        schedule: schedule,
        overlay: overlay,
        termStart: termStartMondayUtc,
        week: week,
        maxWeek: maxWeek,
      );

  Map<int, List<ResolvedCourseItem>> _itemsByDayForWeek(int week) =>
      _weekItemsByDay[week] ??= () {
        final grouped = <int, List<ResolvedCourseItem>>{};
        for (final item in resolvedForWeek(week).pinnedItems) {
          (grouped[item.day] ??= <ResolvedCourseItem>[]).add(item);
        }
        return grouped;
      }();

  List<SectionTime>? sectionsForDate(
    DateTime dateUtc, {
    bool fallbackToReconciledEmpty = false,
  }) {
    final table = activeTimetableAt(timetables, dateUtc);
    if (table == null) {
      if (!fallbackToReconciledEmpty) return null;
      return _fallbackSections ??= reconcileSections(
        const <SectionTime>[],
        sectionCounts,
      );
    }
    return _sectionCache[table.id] ??= reconcileSections(
      table.sections,
      sectionCounts,
    );
  }

  /// 计算 [dateUtc] 当日所有置顶课程实例的精确本地时间戳。
  ///
  /// 仅当 [dateUtc] 落在 `[1, maxWeek]` 学期范围内时返回课程（开学前假期返回空列表）。
  ({int? week, List<ProjectedDayCourse> courses}) projectDay(
    DateTime dateUtc, {
    bool fallbackToReconciledEmpty = false,
    int? maxPeriodClamp,
    void Function()? onSkipped,
  }) {
    final week = strictWeekOf(termStartMondayUtc, dateUtc, maxWeek: maxWeek);
    if (week == null) {
      return (week: null, courses: const <ProjectedDayCourse>[]);
    }
    final dayItems = _itemsByDayForWeek(week)[dateUtc.weekday];
    if (dayItems == null || dayItems.isEmpty) {
      return (week: week, courses: const <ProjectedDayCourse>[]);
    }
    final sections = sectionsForDate(
      dateUtc,
      fallbackToReconciledEmpty: fallbackToReconciledEmpty,
    );
    if (sections == null) {
      return (week: week, courses: const <ProjectedDayCourse>[]);
    }

    final dayStartLocal = DateTime(dateUtc.year, dateUtc.month, dateUtc.day);
    final nextDayStartLocal = DateTime(
      dateUtc.year,
      dateUtc.month,
      dateUtc.day + 1,
    );
    final dayStartMs = dayStartLocal.millisecondsSinceEpoch;
    final isStandardDay =
        nextDayStartLocal.millisecondsSinceEpoch - dayStartMs == 86400000;

    final result = <ProjectedDayCourse>[];
    for (final item in dayItems) {
      if (maxPeriodClamp != null &&
          (item.startPeriod < 1 || item.startPeriod > maxPeriodClamp)) {
        onSkipped?.call();
        continue;
      }
      final startMinutes = sectionStartMinutes(sections, item.startPeriod);
      if (startMinutes == null) {
        onSkipped?.call();
        continue;
      }
      final rawEndPeriod = item.endPeriod < item.startPeriod
          ? item.startPeriod
          : item.endPeriod;
      final clampedEndPeriod =
          maxPeriodClamp != null && rawEndPeriod > maxPeriodClamp
          ? maxPeriodClamp
          : rawEndPeriod;
      final rawEndMinutes = sectionEndMinutes(sections, clampedEndPeriod);
      final endMinutes = rawEndMinutes == null || rawEndMinutes < startMinutes
          ? startMinutes
          : rawEndMinutes;
      final startMs = isStandardDay
          ? dayStartMs + startMinutes * 60000
          : dateAtMinutes(dayStartLocal, startMinutes).millisecondsSinceEpoch;
      final endMs = isStandardDay
          ? dayStartMs + endMinutes * 60000
          : dateAtMinutes(dayStartLocal, endMinutes).millisecondsSinceEpoch;
      result.add(
        ProjectedDayCourse(
          item: item,
          week: week,
          startPeriod: item.startPeriod,
          endPeriod: clampedEndPeriod,
          startMinutes: startMinutes,
          endMinutes: endMinutes,
          startMs: startMs,
          endMs: endMs,
        ),
      );
    }
    return (week: week, courses: result);
  }
}

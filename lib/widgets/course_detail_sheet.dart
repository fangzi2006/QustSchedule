/// 课程详情：把一条记录的全部字段摊开（含原始周次与 details）。
///
/// 从 `pages/schedule_page.dart` 抽出来的：调试页也要用同样的字段说明，
/// 两处各写一份迟早会不一致。
library;

import 'package:flutter/material.dart';
import 'package:zf_academic/zf_academic.dart';

import '../src/app_model.dart';
import '../src/schedule_engine/projection_engine.dart';
import '../src/schedule_engine/schedule_overlay.dart';
import '../src/term_calendar.dart';
import '../theme/app_theme.dart';
import '../theme/course_palette.dart';
import 'app_bottom_sheet.dart';
import 'app_snack_bar.dart';
import 'course_editor_sheet.dart';
import 'overlap_and_conflict_sheets.dart';
import 'tactile_button.dart';

/// 周日 → 周六的短标签（1-based 索引用）。
const List<String> kDayLabels = <String>['一', '二', '三', '四', '五', '六', '日'];

/// 解析教务原课的未叠加基线字段（按锚点精准匹配原条目，防多教室串位与基线污染）。
({String name, String teacher, String location}) resolveOfficialBase(
  AppModel model,
  ResolvedCourseItem item,
) {
  final anchor = item.originAnchor;
  ScheduleEntry? matched;
  ScheduleEntry? slotFallback;
  ScheduleEntry? uidFallback;
  for (final e
      in model.scheduleState.schedule?.entries ?? const <ScheduleEntry>[]) {
    if (courseUidOf(e, model.scheduleState.termId) != item.courseUid) continue;
    uidFallback ??= e;
    if (anchor == null ||
        e.day != anchor.day ||
        e.startPeriod != anchor.startPeriod ||
        e.endPeriod != anchor.endPeriod) {
      continue;
    }
    slotFallback ??= e;
    if (e.weeks.isEmpty || e.weeks.contains(anchor.week)) {
      matched = e;
      break;
    }
  }
  final raw = matched ?? slotFallback ?? uidFallback;
  if (raw == null) {
    return (name: item.name, teacher: item.teacher, location: item.location);
  }
  return (
    name: raw.name,
    teacher: raw.teacher?.trim() ?? '',
    location: raw.location?.trim() ?? '',
  );
}

String _aggregateCourseSlotField(Iterable<String> values) {
  final unique = values.toSet().toList()..sort();
  return unique.join(' / ');
}

/// 解析整门教务课所有时段的聚合基线（与 `sync_reconciler` 多时段聚合口径 1:1 对齐）。
({String name, String teacher, String location}) resolveOfficialCourseBase(
  AppModel model,
  ResolvedCourseItem item,
) {
  final entries = <ScheduleEntry>[
    for (final e
        in model.scheduleState.schedule?.entries ?? const <ScheduleEntry>[])
      if (courseUidOf(e, model.scheduleState.termId) == item.courseUid) e,
  ];
  if (entries.isEmpty) return resolveOfficialBase(model, item);
  return (
    name: _aggregateCourseSlotField(entries.map((e) => e.name)),
    teacher: _aggregateCourseSlotField(
      entries.map((e) => e.teacher?.trim() ?? ''),
    ),
    location: _aggregateCourseSlotField(
      entries.map((e) => e.location?.trim() ?? ''),
    ),
  );
}

/// `[1,2,3,4,6,8]` → `1-4, 6, 8 周`。
String compressWeeks(List<int> weeks) {
  if (weeks.isEmpty) return '';
  final sorted = weeks.toList()..sort();
  final parts = <String>[];
  var start = sorted.first;
  var previous = sorted.first;
  for (final week in sorted.skip(1)) {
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

void showEntryDetails(BuildContext context, ScheduleEntry entry, int week) {
  showAppModalBottomSheet<void>(
    context: context,
    builder: (context) => _CourseDetailSheet(entry: entry, week: week),
  );
}

/// 打开投影后的课程详情抽屉（支持原地编辑、隐藏、一键还原、同步冲突跳转；
/// 若课程当前被其它重叠课遮挡，可通过 [onPinToTop] 一键置顶）。
void showResolvedCourseDetails(
  BuildContext context, {
  required AppModel model,
  required ResolvedCourseItem item,
  VoidCallback? onPinToTop,
}) {
  showAppModalBottomSheet<void>(
    context: context,
    builder: (_) => _ResolvedCourseDetailSheet(
      model: model,
      item: item,
      onPinToTop: onPinToTop,
    ),
  );
}

class _CourseDetailSheet extends StatelessWidget {
  const _CourseDetailSheet({required this.entry, required this.week});

  final ScheduleEntry entry;
  final int week;

  @override
  Widget build(BuildContext context) {
    final color = CoursePalette.of(entry.name);
    final rows = <(String, String)>[
      (
        '时间',
        '周${kDayLabels[entry.day - 1]} 第 ${entry.startPeriod}-${entry.endPeriod} 节',
      ),
      ('周次', entry.weeks.isEmpty ? '每周（未解析到周次）' : compressWeeks(entry.weeks)),
      if (entry.weeks.isNotEmpty)
        ('本周', entry.weeks.contains(week) ? '上（第 $week 周）' : '不上'),
      if (entry.teacher != null) ('教师', entry.teacher!),
      if (entry.location != null) ('地点', entry.location!),
      for (final detail in entry.details ?? const <ScheduleDetail>[])
        (detail.label, detail.value),
      ('课程 ID', entry.id),
    ];

    return SelectionArea(
      child: ScrollableBottomSheetFrame(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            _CourseDetailHeader(
              name: entry.name,
              startPeriod: entry.startPeriod,
              endPeriod: entry.endPeriod,
              color: color,
            ),
            const SizedBox(height: 16),
            _CourseDetailRows(rows: rows, rowBottomGap: 10),
          ],
        ),
      ),
    );
  }
}

class _ResolvedCourseDetailSheet extends StatelessWidget {
  const _ResolvedCourseDetailSheet({
    required this.model,
    required this.item,
    this.onPinToTop,
  });

  final AppModel model;
  final ResolvedCourseItem item;
  final VoidCallback? onPinToTop;

  Future<void> _confirmHideOfficial(BuildContext context) async {
    final anchor = item.originAnchor;
    if (anchor == null) return;
    final choice = await showAppModalBottomSheet<String>(
      context: context,
      builder: (ctx) => ScrollableBottomSheetFrame(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              '隐藏「${item.name}」',
              style: Theme.of(ctx).textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            TactileActionButton(
              variant: TactileActionVariant.tonal,
              onPressed: () => Navigator.of(ctx).pop('single'),
              label: Text('仅隐藏第 ${item.week} 周这一次'),
            ),
            const SizedBox(height: 8),
            TactileActionButton(
              variant: TactileActionVariant.outlined,
              onPressed: () => Navigator.of(ctx).pop('whole'),
              label: const Text('整门课都不显示'),
            ),
          ],
        ),
      ),
    );
    if (choice == null || !context.mounted) return;
    final overlay = model.scheduleOverlay;
    final base = resolveOfficialBase(model, item);

    if (choice == 'single') {
      final existing = overlay.overlay.lessonPatches
          .where((p) => p.origin.key == anchor.key)
          .firstOrNull;
      await overlay.upsertLessonPatch(
        existing != null
            ? existing.copyWith(hidden: true)
            : LessonPatch(
                id: item.lessonPatchId ?? overlay.generatePatchId('lp'),
                origin: anchor,
                hidden: true,
                baseSnapshot: LessonSnapshot(
                  week: anchor.week,
                  day: anchor.day,
                  startPeriod: anchor.startPeriod,
                  endPeriod: anchor.endPeriod,
                  name: base.name,
                  teacher: base.teacher,
                  location: base.location,
                ),
              ),
      );
    } else {
      final existing = overlay.overlay.coursePatches
          .where((p) => p.courseUid == item.courseUid)
          .firstOrNull;
      await overlay.upsertCoursePatch(
        existing != null
            ? existing.copyWith(hidden: true)
            : CoursePatch(
                id: item.coursePatchId ?? overlay.generatePatchId('cp'),
                courseUid: item.courseUid,
                hidden: true,
                baseName: base.name,
                baseTeacher: base.teacher,
                baseLocation: base.location,
              ),
      );
    }
    if (!context.mounted) return;
    final nav = Navigator.of(context);
    showAppSnackBar(
      context,
      message: choice == 'single' ? '已隐藏第 ${item.week} 周本次课' : '已隐藏整门课',
      aboveDock: true,
      action: SnackBarAction(
        label: '撤销',
        onPressed: () => overlay.undoLastChange(),
      ),
    );
    nav.pop();
  }

  Future<void> _restore(BuildContext context) async {
    final overlay = model.scheduleOverlay;
    if (item.lessonPatchId != null) {
      await overlay.removeLessonPatch(item.lessonPatchId!);
    }
    if (item.coursePatchId != null) {
      await overlay.removeCoursePatch(item.courseUid);
    }
    if (!context.mounted) return;
    final nav = Navigator.of(context);
    showAppSnackBar(context, message: '已还原为教务原样', aboveDock: true);
    nav.pop();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = AppColors.of(context);
    final color = CoursePalette.of(item.name);
    final isCustom = item.source == CourseSource.custom;
    final rows = <(String, String)>[
      (
        '时间',
        '周${kDayLabels[item.day - 1]} 第 ${item.startPeriod}-${item.endPeriod} 节',
      ),
      (
        '周次',
        item.originalWeeks.isEmpty ? '每周' : compressWeeks(item.originalWeeks),
      ),
      ('本周', '上（第 ${item.week} 周）'),
      if (item.teacher.isNotEmpty) ('教师', item.teacher),
      if (item.location.isNotEmpty) ('地点', item.location),
      if (item.note.isNotEmpty) ('备注', item.note),
      if (isCustom)
        ('类型', item.followDayOverride ? '补录课程（跟随放假/调课）' : '个人日程（固定日期）'),
      for (final detail in item.details ?? const <ScheduleDetail>[])
        (detail.label, detail.value),
    ];

    return SelectionArea(
      child: ScrollableBottomSheetFrame(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            _CourseDetailHeader(
              name: item.name,
              startPeriod: item.startPeriod,
              endPeriod: item.endPeriod,
              color: color,
            ),
            if (item.hasSyncConflict) ...<Widget>[
              const SizedBox(height: 10),
              SelectionContainer.disabled(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: colors.warningBannerBg,
                    borderRadius: BorderRadius.circular(AppRadius.medium),
                    border: Border.all(color: colors.warningBannerBorder),
                  ),
                  child: Row(
                    children: <Widget>[
                      Icon(
                        Icons.sync_problem_rounded,
                        size: 18,
                        color: colors.onWarningBanner,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          item.syncConflict!.summary,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onWarningBanner,
                          ),
                        ),
                      ),
                      TactileActionButton(
                        variant: TactileActionVariant.text,
                        onPressed: () {
                          Navigator.of(context).pop();
                          showSyncConflictCenterSheet(context, model: model);
                        },
                        label: const Text('处理'),
                      ),
                    ],
                  ),
                ),
              ),
            ],
            if (item.overrideSummary.isNotEmpty) ...<Widget>[
              const SizedBox(height: 10),
              SelectionContainer.disabled(
                child: Row(
                  children: <Widget>[
                    Icon(
                      Icons.edit_note_rounded,
                      size: 16,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        item.overrideSummary,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.primary,
                        ),
                      ),
                    ),
                    if (item.lessonPatchId != null ||
                        item.coursePatchId != null)
                      TextButton(
                        onPressed: () => _restore(context),
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                        ),
                        child: const Text('还原'),
                      ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 14),
            _CourseDetailRows(rows: rows, rowBottomGap: 9),
            const SizedBox(height: 10),
            SelectionContainer.disabled(
              child: Row(
                children: <Widget>[
                  TactileActionButton(
                    variant: TactileActionVariant.outlined,
                    onPressed: () async {
                      if (isCustom && item.customCourseId != null) {
                        await model.scheduleOverlay.removeCustomCourse(
                          item.customCourseId!,
                        );
                        if (context.mounted) {
                          Navigator.of(context).pop();
                          showAppSnackBar(
                            context,
                            message: '已删除「${item.name}」',
                            aboveDock: true,
                            action: SnackBarAction(
                              label: '撤销',
                              onPressed: () =>
                                  model.scheduleOverlay.undoLastChange(),
                            ),
                          );
                        }
                      } else {
                        await _confirmHideOfficial(context);
                      }
                    },
                    label: Text(isCustom ? '删除' : '隐藏'),
                  ),
                  if (onPinToTop != null) ...<Widget>[
                    const SizedBox(width: 10),
                    TactileActionButton(
                      variant: TactileActionVariant.tonal,
                      onPressed: () {
                        Navigator.of(context).pop();
                        onPinToTop!();
                      },
                      label: const Text('置顶显示'),
                    ),
                  ],
                  const SizedBox(width: 10),
                  Expanded(
                    child: TactileActionButton(
                      variant: TactileActionVariant.filled,
                      onPressed: () {
                        Navigator.of(context).pop();
                        if (isCustom) {
                          final custom = model
                              .scheduleOverlay
                              .overlay
                              .customCourses
                              .where((c) => c.id == item.customCourseId)
                              .firstOrNull;
                          if (custom != null) {
                            showCustomCourseEditorSheet(
                              context,
                              model: model,
                              initial: custom,
                            );
                          }
                        } else {
                          showOfficialCourseEditorSheet(
                            context,
                            model: model,
                            item: item,
                          );
                        }
                      },
                      label: const Text('编辑'),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CourseDetailHeader extends StatelessWidget {
  const _CourseDetailHeader({
    required this.name,
    required this.startPeriod,
    required this.endPeriod,
    required this.color,
  });

  final String name;
  final int startPeriod;
  final int endPeriod;
  final CourseColor color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SelectionContainer.disabled(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: color.background,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: color.border),
        ),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Text(
                name,
                style: theme.textTheme.titleMedium?.copyWith(
                  color: color.foreground,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            Text(
              '第 $startPeriod-$endPeriod 节',
              style: theme.textTheme.bodySmall?.copyWith(
                color: color.foreground,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 打开周课表考试详情抽屉（只读展示完整时间、周次、考场与座号）。
void showExamDetails(
  BuildContext context, {
  required ExamItem exam,
  DateTime? termStart,
}) {
  String pad(int v) => v.toString().padLeft(2, '0');
  String timeRow() {
    final s = exam.startTime;
    final e = exam.endTime;
    if (s == null || e == null) return exam.rawTimeStr.trim();
    final date = '${s.year}-${pad(s.month)}-${pad(s.day)}';
    final hm =
        '${pad(s.hour)}:${pad(s.minute)}-${pad(e.hour)}:${pad(e.minute)}';
    final wd = '周${kDayLabels[s.weekday - 1]}';
    if (termStart != null) {
      final m = mondayOf(termStart);
      final mUtc = DateTime.utc(m.year, m.month, m.day);
      final dUtc = DateTime.utc(s.year, s.month, s.day);
      if (!dUtc.isBefore(mUtc)) {
        return '$date · 第${weekOf(mUtc, dUtc)}周 $wd · $hm';
      }
    }
    return '$date $wd · $hm';
  }

  final seat = exam.seatNumber.trim();
  final rows = <(String, String)>[
    if (timeRow().isNotEmpty) ('考试时间', timeRow()),
    if (exam.examType.trim().isNotEmpty) ('考试批次', exam.examType.trim()),
    if (exam.examForm.trim().isNotEmpty) ('考试形式', exam.examForm.trim()),
    if (exam.campus.trim().isNotEmpty) ('校区', exam.campus.trim()),
    if (exam.classroom.trim().isNotEmpty) ('考场', exam.classroom.trim()),
    if (seat.isNotEmpty) ('座位号', seat.endsWith('号') ? seat : '$seat号'),
    if (exam.status.trim().isNotEmpty) ('备注', exam.status.trim()),
  ];

  showAppModalBottomSheet<void>(
    context: context,
    builder: (ctx) => SelectionArea(
      child: ScrollableBottomSheetFrame(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              '考 · ${exam.courseName}',
              style: Theme.of(ctx).textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 16),
            _CourseDetailRows(rows: rows, rowBottomGap: 10),
          ],
        ),
      ),
    ),
  );
}

class _CourseDetailRows extends StatelessWidget {
  const _CourseDetailRows({required this.rows, required this.rowBottomGap});

  final List<(String, String)> rows;
  final double rowBottomGap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        for (final (label, value) in rows)
          Padding(
            padding: EdgeInsets.only(bottom: rowBottomGap),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                SizedBox(
                  width: 68,
                  child: SelectionContainer.disabled(
                    child: Text(
                      label,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.hintColor,
                      ),
                    ),
                  ),
                ),
                Expanded(child: Text(value, style: theme.textTheme.bodyMedium)),
              ],
            ),
          ),
      ],
    );
  }
}

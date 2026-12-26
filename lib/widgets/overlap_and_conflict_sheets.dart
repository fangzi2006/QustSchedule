/// 重叠叠卡选择器、放假/整天调课编辑抽屉、数据同步冲突决策中心抽屉。
library;

import 'package:flutter/material.dart';

import '../src/app_model.dart';
import '../src/schedule_engine/projection_engine.dart';
import '../src/schedule_engine/schedule_overlay.dart';
import '../src/term_calendar.dart';
import '../theme/app_theme.dart';
import '../theme/course_palette.dart';
import 'app_bottom_sheet.dart';
import 'app_snack_bar.dart';
import 'course_detail_sheet.dart' show kDayLabels;
import 'course_editor_sheet.dart' show SchedulePillSwitch, ScheduleSheetActions;
import 'semester_calendar_picker.dart';
import 'tactile_button.dart';

/// 点击叠卡时弹出：列出重叠簇内全部课程，支持一键置顶与点选查看/编辑。
Future<void> showOverlapClusterSheet(
  BuildContext context, {
  required AppModel model,
  required OverlapCluster cluster,
  required void Function(ResolvedCourseItem item) onOpenCourse,
}) {
  var pinning = false;
  return showAppModalBottomSheet<void>(
    context: context,
    builder: (_) => _OverlapClusterSheet(
      model: model,
      cluster: cluster,
      onOpenCourse: (ctx, item) {
        if (pinning) return;
        pinning = true;
        Navigator.of(ctx).pop();
        onOpenCourse(item);
      },
      onPinInstance: (ctx, instanceId) async {
        if (pinning) return;
        pinning = true;
        var popped = false;
        try {
          await model.scheduleOverlay.pinClusterInstance(
            cluster.clusterKey,
            instanceId,
          );
          if (ctx.mounted) {
            popped = true;
            Navigator.of(ctx).pop();
          }
        } finally {
          if (!popped) pinning = false;
        }
      },
    ),
  );
}

/// 放假 / 整天调课编辑抽屉（分段胶囊 + 实时课名预览 + 学期月历）。
Future<void> showDayOverrideEditorSheet(
  BuildContext context, {
  required AppModel model,
  DayOverrideRule? initial,
  DateTime? prefillDate,
}) => showAppModalBottomSheet<void>(
  context: context,
  builder: (_) => _DayOverrideEditorSheet(
    model: model,
    initial: initial,
    prefillDate: prefillDate,
  ),
);

/// 数据同步冲突决策中心抽屉（三方对照 + 一键决策）。
Future<void> showSyncConflictCenterSheet(
  BuildContext context, {
  required AppModel model,
}) => showAppModalBottomSheet<void>(
  context: context,
  builder: (_) => _SyncConflictCenterSheet(model: model),
);

// ---------------------------------------------------------------------------
// 1. 重叠叠卡选择器
// ---------------------------------------------------------------------------

class _OverlapClusterSheet extends StatelessWidget {
  const _OverlapClusterSheet({
    required this.model,
    required this.cluster,
    required this.onOpenCourse,
    required this.onPinInstance,
  });

  final AppModel model;
  final OverlapCluster cluster;
  final void Function(BuildContext context, ResolvedCourseItem item)
  onOpenCourse;
  final Future<void> Function(BuildContext context, String instanceId)
  onPinInstance;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return ScrollableBottomSheetFrame(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Text(
                '周${kDayLabels[cluster.day - 1]} 第 ${cluster.startPeriod}-${cluster.endPeriod} 节',
                style: theme.textTheme.titleMedium,
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: scheme.secondaryContainer,
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                ),
                child: Text(
                  '共 ${cluster.items.length} 门重叠',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSecondaryContainer,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          for (final item in cluster.items) ...<Widget>[
            _OverlapCourseRow(
              item: item,
              showLocation: model.prefs.showLocation,
              isPinned: item.instanceId == cluster.pinnedItem.instanceId,
              onPin: () => onPinInstance(context, item.instanceId),
              onTap: () => onOpenCourse(context, item),
            ),
            const SizedBox(height: 8),
          ],
        ],
      ),
    );
  }
}

class _OverlapCourseRow extends StatelessWidget {
  const _OverlapCourseRow({
    required this.item,
    required this.showLocation,
    required this.isPinned,
    required this.onPin,
    required this.onTap,
  });

  final ResolvedCourseItem item;
  final bool showLocation;
  final bool isPinned;
  final VoidCallback onPin;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = item.isExam
        ? CoursePalette.examOfContext(context)
        : CoursePalette.ofContext(context, item.name);
    final subtitleParts = <String>[
      if (item.isExam) ...<String>[
        if (item.teacher.isNotEmpty) item.teacher,
        if (showLocation && item.location.isNotEmpty) item.location,
      ] else ...<String>[
        '第 ${item.startPeriod}-${item.endPeriod} 节',
        if (item.location.isNotEmpty) item.location,
        if (item.teacher.isNotEmpty) item.teacher,
      ],
    ];
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: color.background,
          borderRadius: BorderRadius.circular(AppRadius.medium),
          border: Border.all(
            color: isPinned ? color.foreground : color.border,
            width: isPinned ? 1.5 : 1,
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Flexible(
                          child: Text(
                            item.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall?.copyWith(
                              color: color.foreground,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (item.isExam) ...<Widget>[
                          const SizedBox(width: 6),
                          _MiniTag(label: '考试', color: color.foreground),
                        ] else if (item.source ==
                            CourseSource.custom) ...<Widget>[
                          const SizedBox(width: 6),
                          _MiniTag(
                            label: item.followDayOverride ? '补录' : '日程',
                            color: color.foreground,
                          ),
                        ] else if (item.isRescheduled) ...<Widget>[
                          const SizedBox(width: 6),
                          _MiniTag(label: '调课', color: color.foreground),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      subtitleParts.join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: color.foreground.withValues(alpha: 0.78),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (isPinned)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: color.foreground.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                  ),
                  child: Text(
                    '置顶中',
                    textHeightBehavior: const TextHeightBehavior(
                      applyHeightToFirstAscent: false,
                      applyHeightToLastDescent: false,
                    ),
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: color.foreground,
                      fontWeight: FontWeight.w600,
                      leadingDistribution: TextLeadingDistribution.even,
                    ),
                  ),
                )
              else
                TactileActionButton(
                  variant: TactileActionVariant.tonal,
                  onPressed: onPin,
                  label: const Text('置顶'),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 2. 放假 / 整天调课编辑抽屉
// ---------------------------------------------------------------------------

class _DayOverrideEditorSheet extends StatefulWidget {
  const _DayOverrideEditorSheet({
    required this.model,
    this.initial,
    this.prefillDate,
  });

  final AppModel model;
  final DayOverrideRule? initial;
  final DateTime? prefillDate;

  @override
  State<_DayOverrideEditorSheet> createState() =>
      _DayOverrideEditorSheetState();
}

class _DayOverrideEditorSheetState extends State<_DayOverrideEditorSheet> {
  late DayOverrideMode _mode;
  late DateTime _startDate;
  late DateTime _endDate;
  late DateTime _targetDate;

  DateTime _parseOr(String? iso, DateTime fallback) =>
      iso == null || iso.isEmpty
      ? fallback
      : (DateTime.tryParse(iso) ?? fallback);

  @override
  void initState() {
    super.initState();
    final today = dayOnly(widget.prefillDate ?? DateTime.now());
    final init = widget.initial;
    if (init != null) {
      _mode = init.mode;
      _startDate = _parseOr(init.startDateIso, today);
      _endDate = _parseOr(init.effectiveEndDateIso, _startDate);
      _targetDate = _parseOr(
        init.targetDateIso,
        _startDate.add(const Duration(days: 1)),
      );
    } else {
      _mode = DayOverrideMode.moveDate;
      _startDate = today;
      _endDate = today;
      _targetDate = today.add(const Duration(days: 1));
    }
  }

  Future<DateTime?> _openCalendar(
    DateTime current,
    String title, {
    bool restrictToTermWeeks = false,
  }) {
    final termStart =
        widget.model.scheduleState.termStart ?? mondayOf(DateTime.now());
    return showSemesterDatePicker(
      context,
      initialDate: current,
      termStart: termStart,
      title: title,
      hasCourseOnDate: widget.model.scheduleState.hasCourseOnDate,
      restrictToTermWeeks: restrictToTermWeeks,
    );
  }

  int _weekNumberOf(DateTime date) {
    final termStart = widget.model.scheduleState.termStart;
    if (termStart == null) return 0;
    return strictWeekOf(termStart, date) ?? 0;
  }

  int _countCoursesInRange(DateTime start, DateTime end) {
    final scheduleState = widget.model.scheduleState;
    final termStart = scheduleState.termStart;
    if (termStart == null) return 0;
    final startMonday = mondayOf(termStart);
    final termStartUtc = DateTime.utc(
      startMonday.year,
      startMonday.month,
      startMonday.day,
    );
    final startUtc = DateTime.utc(start.year, start.month, start.day);
    final endUtc = DateTime.utc(end.year, end.month, end.day);
    final maxOffset = scheduleState.maxWeek * 7 - 1;
    final rawMin = startUtc.difference(termStartUtc).inDays;
    final rawMax = endUtc.difference(termStartUtc).inDays;
    final minOff = rawMin < 0 ? 0 : rawMin;
    final maxOff = rawMax > maxOffset ? maxOffset : rawMax;
    if (minOff > maxOff) return 0;
    final schedule = scheduleState.schedule;
    if (schedule == null) return 0;
    final firstWeek = minOff ~/ 7 + 1;
    final lastWeek = maxOff ~/ 7 + 1;
    final overlay = widget.model.scheduleOverlay.overlay;
    final editingId = widget.initial?.id;
    final hasSavedRule =
        editingId != null && overlay.dayOverrides.any((r) => r.id == editingId);
    final baseOverlay = hasSavedRule
        ? overlay.copyWith(
            dayOverrides: overlay.dayOverrides
                .where((r) => r.id != editingId)
                .toList(),
          )
        : null;
    final timeEditedPatchIds = <String>{
      for (final lp in overlay.lessonPatches)
        if (lp.hasTimeChange) lp.id,
    };
    var count = 0;
    for (var w = firstWeek; w <= lastWeek; w++) {
      final weekBase = (w - 1) * 7;
      final fromDay = (minOff > weekBase ? minOff - weekBase : 0) + 1;
      final toDay = (maxOff < weekBase + 6 ? maxOff - weekBase : 6) + 1;
      final view = baseOverlay == null
          ? scheduleState.resolvedWeekFor(w)
          : projectScheduleWeek(
              schedule: schedule,
              overlay: baseOverlay,
              termStart: termStart,
              week: w,
              maxWeek: scheduleState.maxWeek,
            );
      for (final item in view.items) {
        if (item.isExam || !item.followDayOverride) continue;
        if (item.lessonPatchId != null &&
            timeEditedPatchIds.contains(item.lessonPatchId)) {
          continue;
        }
        if (item.day >= fromDay && item.day <= toDay) {
          count++;
        }
      }
    }
    return count;
  }

  bool _submitting = false;

  Future<void> _save() async {
    if (_submitting) return;
    final overlay = widget.model.scheduleOverlay;
    final startIso = formatIsoDate(_startDate);
    final init = widget.initial;

    if (_mode == DayOverrideMode.moveDate) {
      if (_startDate == _targetDate) return;
      final termStart = widget.model.scheduleState.termStart;
      if (termStart != null &&
          strictWeekOf(termStart, _targetDate, maxWeek: maxExtendedWeekCap) ==
              null) {
        showAppSnackBar(
          context,
          message: '目标日期需在本学期第 1–$maxExtendedWeekCap 周内',
          type: AppSnackBarType.error,
        );
        return;
      }
    }

    _submitting = true;
    var popped = false;
    try {
      if (_mode == DayOverrideMode.moveDate) {
        final targetIso = formatIsoDate(_targetDate);
        if (init != null) {
          await overlay.updateDayOverride(
            DayOverrideRule(
              id: init.id,
              mode: DayOverrideMode.moveDate,
              startDateIso: startIso,
              targetDateIso: targetIso,
            ),
          );
        } else {
          await overlay.addDayOverride(
            mode: DayOverrideMode.moveDate,
            startDateIso: startIso,
            targetDateIso: targetIso,
          );
        }
      } else {
        final actualEnd = _endDate.isBefore(_startDate) ? _startDate : _endDate;
        final endIso = formatIsoDate(actualEnd);
        if (init != null) {
          await overlay.updateDayOverride(
            DayOverrideRule(
              id: init.id,
              mode: DayOverrideMode.holiday,
              startDateIso: startIso,
              endDateIso: endIso,
            ),
          );
        } else {
          await overlay.addDayOverride(
            mode: DayOverrideMode.holiday,
            startDateIso: startIso,
            endDateIso: endIso,
          );
        }
      }

      if (!mounted) return;
      final nav = Navigator.of(context);
      showAppSnackBar(
        context,
        message: _mode == DayOverrideMode.holiday ? '已设置放假停课' : '已保存整天调课',
        aboveDock: true,
        action: SnackBarAction(
          label: '撤销',
          onPressed: () => overlay.undoLastChange(),
        ),
      );
      popped = true;
      nav.pop();
    } finally {
      if (!popped) _submitting = false;
    }
  }

  Future<void> _delete() async {
    if (_submitting) return;
    _submitting = true;
    var popped = false;
    try {
      await widget.model.scheduleOverlay.removeDayOverride(widget.initial!.id);
      if (mounted) {
        popped = true;
        Navigator.of(context).pop();
      }
    } finally {
      if (!popped) _submitting = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isHoliday = _mode == DayOverrideMode.holiday;
    final sameMoveDay = !isHoliday && _startDate == _targetDate;

    DayPreviewSummary? srcPreview;
    DayPreviewSummary? dstPreview;
    var holidayDays = 1;
    var holidayCourses = 0;
    var holidayStartWeek = 0;
    var holidayEndWeek = 0;
    if (isHoliday) {
      final actualEnd = _endDate.isBefore(_startDate) ? _startDate : _endDate;
      holidayDays =
          DateTime.utc(actualEnd.year, actualEnd.month, actualEnd.day)
              .difference(
                DateTime.utc(_startDate.year, _startDate.month, _startDate.day),
              )
              .inDays +
          1;
      holidayStartWeek = _weekNumberOf(_startDate);
      holidayEndWeek = _weekNumberOf(actualEnd);
      holidayCourses = _countCoursesInRange(_startDate, actualEnd);
    } else {
      srcPreview = widget.model.scheduleState.previewDay(_startDate);
      dstPreview = sameMoveDay
          ? srcPreview
          : widget.model.scheduleState.previewDay(_targetDate);
    }

    return ScrollableBottomSheetFrame(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Center(
            child: SchedulePillSwitch(
              leftLabel: '整天调课',
              leftIcon: Icons.swap_horiz_rounded,
              rightLabel: '放假停课',
              rightIcon: Icons.beach_access_rounded,
              isRightSelected: isHoliday,
              onChanged: (holiday) => setState(
                () => _mode = holiday
                    ? DayOverrideMode.holiday
                    : DayOverrideMode.moveDate,
              ),
            ),
          ),
          const SizedBox(height: 16),
          if (!isHoliday) ...<Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: _DatePreviewCard(
                    label: '原上课日',
                    date: _startDate,
                    week: srcPreview!.week,
                    subtext: srcPreview.count == 0
                        ? '当天无课'
                        : '${srcPreview.count} 节课',
                    dimmed: srcPreview.count == 0,
                    onTap: () async {
                      final p = await _openCalendar(_startDate, '选择原上课日');
                      if (p != null && mounted) setState(() => _startDate = p);
                    },
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: TactileIconButton(
                    icon: const Icon(Icons.swap_horiz_rounded),
                    size: 36,
                    iconSize: 20,
                    tooltip: '对调日期',
                    onPressed: () => setState(() {
                      final tmp = _startDate;
                      _startDate = _targetDate;
                      _targetDate = tmp;
                    }),
                  ),
                ),
                Expanded(
                  child: _DatePreviewCard(
                    label: '改到这天',
                    date: _targetDate,
                    week: dstPreview!.week,
                    subtext: dstPreview.count == 0
                        ? '当天空闲'
                        : '已有 ${dstPreview.count} 节课',
                    onTap: () async {
                      final p = await _openCalendar(
                        _targetDate,
                        '选择目标日期',
                        restrictToTermWeeks: true,
                      );
                      if (p != null && mounted) setState(() => _targetDate = p);
                    },
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (srcPreview.courseNames.isNotEmpty)
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 9,
                ),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHigh.withValues(alpha: 0.55),
                  borderRadius: BorderRadius.circular(AppRadius.medium),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '将移动：${srcPreview.courseNames.join('、')}',
                      style: theme.textTheme.bodySmall,
                    ),
                    if (dstPreview.count > 0) ...<Widget>[
                      const SizedBox(height: 4),
                      Text(
                        '${_targetDate.month}月${_targetDate.day}日原有的 ${dstPreview.count} 节课将叠卡共存',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.primary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
          ] else ...<Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: _DatePreviewCard(
                    label: '开始日期',
                    date: _startDate,
                    week: holidayStartWeek,
                    subtext: '含当天',
                    onTap: () async {
                      final p = await _openCalendar(_startDate, '放假开始日期');
                      if (p != null && mounted) {
                        setState(() {
                          _startDate = p;
                          if (_endDate.isBefore(p)) _endDate = p;
                        });
                      }
                    },
                  ),
                ),
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 10),
                  child: Text('—'),
                ),
                Expanded(
                  child: _DatePreviewCard(
                    label: '结束日期',
                    date: _endDate,
                    week: holidayEndWeek,
                    subtext: '含当天',
                    onTap: () async {
                      final p = await _openCalendar(_endDate, '放假结束日期');
                      if (p != null && mounted) {
                        setState(() {
                          _endDate = p.isBefore(_startDate) ? _startDate : p;
                        });
                      }
                    },
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHigh.withValues(alpha: 0.55),
                borderRadius: BorderRadius.circular(AppRadius.medium),
              ),
              child: Text(
                '共 $holidayDays 天 · 停上 $holidayCourses 节课',
                style: theme.textTheme.bodySmall,
              ),
            ),
          ],
          const SizedBox(height: 16),
          ScheduleSheetActions(
            destructiveLabel: widget.initial != null ? '删除' : null,
            onDestructive: _delete,
            onSave: sameMoveDay ? null : _save,
          ),
        ],
      ),
    );
  }
}

class _DatePreviewCard extends StatelessWidget {
  const _DatePreviewCard({
    required this.label,
    required this.date,
    required this.week,
    required this.subtext,
    this.dimmed = false,
    required this.onTap,
  });

  final String label;
  final DateTime date;
  final int week;
  final String subtext;
  final bool dimmed;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLowest,
          borderRadius: BorderRadius.circular(AppRadius.medium),
          border: Border.all(color: scheme.outlineVariant),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                label,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.hintColor,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '${date.month}月${date.day}日 · 周${kDayLabels[date.weekday - 1]}',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                week > 0 ? '第$week周 · $subtext' : subtext,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: dimmed ? theme.hintColor : scheme.primary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 3. 数据同步冲突决策中心抽屉
// ---------------------------------------------------------------------------

class _SyncConflictCenterSheet extends StatelessWidget {
  const _SyncConflictCenterSheet({required this.model});

  final AppModel model;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = AppColors.of(context);
    final maxHeight = MediaQuery.sizeOf(context).height * 0.8;

    return RepaintBoundary(
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                ListenableBuilder(
                  listenable: model.scheduleOverlay,
                  builder: (context, _) => Text(
                    '教务同步变动冲突 (${model.scheduleOverlay.unresolvedConflicts.length})',
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                const SizedBox(height: 12),
                Flexible(
                  child: ListenableBuilder(
                    listenable: model.scheduleOverlay,
                    builder: (context, _) {
                      final conflicts =
                          model.scheduleOverlay.unresolvedConflicts;
                      if (conflicts.isEmpty) {
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 20),
                          child: Center(
                            child: Text(
                              '暂无待处理冲突',
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: theme.hintColor,
                              ),
                            ),
                          ),
                        );
                      }
                      return ListView.builder(
                        shrinkWrap: conflicts.length <= 5,
                        addAutomaticKeepAlives: false,
                        itemCount: conflicts.length,
                        itemBuilder: (context, index) {
                          final c = conflicts[index];
                          return Padding(
                            key: ValueKey<String>(c.id),
                            padding: EdgeInsets.only(
                              bottom: index == conflicts.length - 1 ? 0 : 10,
                            ),
                            child: _SyncConflictCard(
                              conflict: c,
                              model: model,
                              theme: theme,
                              colors: colors,
                            ),
                          );
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SyncConflictCard extends StatelessWidget {
  const _SyncConflictCard({
    required this.conflict,
    required this.model,
    required this.theme,
    required this.colors,
  });

  final SyncConflictRecord conflict;
  final AppModel model;
  final ThemeData theme;
  final AppColors colors;

  String _formatSnap(LessonSnapshot? s) {
    if (s == null) return '已取消 / 无安排';
    final parts = <String>[
      '第${s.week}周 周${kDayLabels[s.day - 1]} ${s.startPeriod}-${s.endPeriod}节',
      if (s.location.isNotEmpty) s.location,
      if (s.teacher.isNotEmpty) s.teacher,
    ];
    return parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final c = conflict;
    final overlay = model.scheduleOverlay;
    final (
      String primaryLabel,
      VoidCallback primaryTap,
      String secondaryLabel,
      VoidCallback secondaryTap,
    ) = switch (c.kind) {
      SyncConflictKind.shadowDuplicate => (
        '保留教务并去重',
        () => overlay.resolveShadow(c.id, removeCustomCourse: true),
        '保持共存',
        () => overlay.resolveShadow(c.id, removeCustomCourse: false),
      ),
      SyncConflictKind.remoteDeleted => (
        '跟随教务删除',
        () => overlay.resolveAcceptRemote(c.id),
        '转为自建课保留',
        () => overlay.resolveConvertToCustom(c.id),
      ),
      SyncConflictKind.fieldConflict => (
        '保留我的调整',
        () => overlay.resolveKeepUser(c.id),
        '采用教务最新',
        () => overlay.resolveAcceptRemote(c.id),
      ),
    };

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.warningBannerBg,
        borderRadius: BorderRadius.circular(AppRadius.medium),
        border: Border.all(color: colors.warningBannerBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            c.title,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 4),
          Text(c.summary, style: theme.textTheme.bodySmall),
          const SizedBox(height: 8),
          if (c.user != null)
            Text(
              '我的修改：${_formatSnap(c.user)}',
              style: theme.textTheme.bodySmall,
            ),
          Text(
            '教务最新：${_formatSnap(c.remote)}',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: <Widget>[
              TactileActionButton(
                variant: TactileActionVariant.filled,
                onPressed: primaryTap,
                label: Text(primaryLabel),
              ),
              TactileActionButton(
                variant: TactileActionVariant.tonal,
                onPressed: secondaryTap,
                label: Text(secondaryLabel),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _MiniTag extends StatelessWidget {
  const _MiniTag({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.14),
      borderRadius: BorderRadius.circular(AppRadius.micro),
    ),
    child: Text(
      label,
      textHeightBehavior: const TextHeightBehavior(
        applyHeightToFirstAscent: false,
        applyHeightToLastDescent: false,
      ),
      style: TextStyle(
        fontSize: 10,
        height: 1.15,
        leadingDistribution: TextLeadingDistribution.even,
        fontWeight: FontWeight.w500,
        color: color,
      ),
    ),
  );
}

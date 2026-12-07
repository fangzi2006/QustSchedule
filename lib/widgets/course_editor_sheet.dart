/// 统一课程编辑抽屉：严格对齐本软件纯白留白 + 细描边圆角 + 双列滚轮视觉体系。
library;

import 'package:flutter/material.dart';

import '../src/app_model.dart';
import '../src/schedule_engine/projection_engine.dart';
import '../src/schedule_engine/schedule_overlay.dart';
import '../src/term_calendar.dart';
import '../theme/app_theme.dart';
import 'app_bottom_sheet.dart';
import 'app_snack_bar.dart';
import 'course_detail_sheet.dart'
    show compressWeeks, kDayLabels, resolveOfficialBase;
import 'semester_calendar_picker.dart';
import 'tactile_button.dart';
import 'time_wheel_picker.dart' show showPeriodRangeWheel;

/// 打开教务课程统一编辑抽屉（顶部两段切换「仅本周 / 整门课」）。
Future<void> showOfficialCourseEditorSheet(
  BuildContext context, {
  required AppModel model,
  required ResolvedCourseItem item,
}) => showAppModalBottomSheet<void>(
  context: context,
  builder: (_) => _OfficialCourseEditorSheet(model: model, item: item),
);

/// 打开添加/编辑自定义课程抽屉。
Future<void> showCustomCourseEditorSheet(
  BuildContext context, {
  required AppModel model,
  CustomCourse? initial,
  int? prefillDay,
  int? prefillStartPeriod,
  int? prefillWeek,
}) => showAppModalBottomSheet<void>(
  context: context,
  builder: (_) => _CustomCourseEditorSheet(
    model: model,
    initial: initial,
    prefillDay: prefillDay,
    prefillStartPeriod: prefillStartPeriod,
    prefillWeek: prefillWeek,
  ),
);

String _periodClockRange(AppModel model, int start, int end) {
  final s = model.scheduleState.startLabelOf(start);
  final e = model.scheduleState.endLabelOf(end);
  if (s.isEmpty || e.isEmpty) return '第 $start – $end 节';
  return '第 $start – $end 节（$s–$e）';
}

// ---------------------------------------------------------------------------
// 1. 教务课程编辑抽屉
// ---------------------------------------------------------------------------

class _OfficialCourseEditorSheet extends StatefulWidget {
  const _OfficialCourseEditorSheet({required this.model, required this.item});

  final AppModel model;
  final ResolvedCourseItem item;

  @override
  State<_OfficialCourseEditorSheet> createState() =>
      _OfficialCourseEditorSheetState();
}

class _OfficialCourseEditorSheetState
    extends State<_OfficialCourseEditorSheet> {
  bool _wholeCourse = false;
  late int _week;
  late int _day;
  late int _startPeriod;
  late int _endPeriod;
  late final TextEditingController _nameCtrl;
  late final TextEditingController _locationCtrl;
  late final TextEditingController _teacherCtrl;
  late final TextEditingController _noteCtrl;
  final ValueNotifier<int> _slotRevision = ValueNotifier<int>(0);

  @override
  void initState() {
    super.initState();
    final it = widget.item;
    _week = it.week;
    _day = it.day;
    _startPeriod = it.startPeriod;
    _endPeriod = it.endPeriod;
    _nameCtrl = TextEditingController(text: it.name);
    _locationCtrl = TextEditingController(text: it.location);
    _teacherCtrl = TextEditingController(text: it.teacher);
    _noteCtrl = TextEditingController(text: it.note);
  }

  @override
  void dispose() {
    _slotRevision.dispose();
    _nameCtrl.dispose();
    _locationCtrl.dispose();
    _teacherCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  List<String> _conflictNamesAtTarget() {
    if (_wholeCourse) return const <String>[];
    final view = widget.model.scheduleState.resolvedWeekFor(_week);
    return <String>[
      for (final other in view.items)
        if (other.instanceId != widget.item.instanceId &&
            other.day == _day &&
            !(other.endPeriod < _startPeriod || other.startPeriod > _endPeriod))
          other.name,
    ];
  }

  Future<void> _pickDate() async {
    final termStart = widget.model.termStart;
    if (termStart == null) return;
    final current = dateOf(termStart, _week, _day);
    final picked = await showSemesterDatePicker(
      context,
      initialDate: current,
      termStart: termStart,
      maxWeek: widget.model.maxWeek,
      title: '选择上课日期',
      hasCourseOnDate: (d) =>
          widget.model.scheduleState.previewDay(d).count > 0,
    );
    if (picked == null || !mounted) return;
    final newWeek = weekOf(termStart, picked);
    _week = newWeek;
    _day = picked.weekday;
    _slotRevision.value++;
  }

  Future<void> _pickPeriod() async {
    final picked = await showPeriodRangeWheel(
      context,
      startPeriod: _startPeriod,
      endPeriod: _endPeriod,
      maxSection: widget.model.gridSectionCount,
    );
    if (picked == null || !mounted) return;
    _startPeriod = picked.start;
    _endPeriod = picked.end;
    _slotRevision.value++;
  }

  Future<void> _save() async {
    final it = widget.item;
    final overlay = widget.model.scheduleOverlay;
    final newName = _nameCtrl.text.trim();
    if (newName.isEmpty) return;
    final newLoc = _locationCtrl.text.trim();
    final newTeacher = _teacherCtrl.text.trim();
    final newNote = _noteCtrl.text.trim();

    final rawBase = resolveOfficialBase(widget.model, it);

    if (_wholeCourse) {
      final existing = overlay.overlay.coursePatches
          .where((p) => p.courseUid == it.courseUid)
          .firstOrNull;
      final baseName = existing?.baseName ?? rawBase.name;
      final baseTeacher = existing?.baseTeacher ?? rawBase.teacher;
      final baseLocation = existing?.baseLocation ?? rawBase.location;
      final patch = CoursePatch(
        id: existing?.id ?? overlay.generatePatchId('cp'),
        courseUid: it.courseUid,
        name: newName != baseName ? newName : null,
        teacher: newTeacher != baseTeacher ? newTeacher : null,
        location: newLoc != baseLocation ? newLoc : null,
        note: newNote.isEmpty ? null : newNote,
        baseName: baseName,
        baseTeacher: baseTeacher,
        baseLocation: baseLocation,
      );
      await overlay.upsertCoursePatch(patch);
    } else {
      final anchor = it.originAnchor;
      if (anchor == null) return;
      final existing = overlay.overlay.lessonPatches
          .where((p) => p.origin.key == anchor.key)
          .firstOrNull;
      final base =
          existing?.baseSnapshot ??
          LessonSnapshot(
            week: anchor.week,
            day: anchor.day,
            startPeriod: anchor.startPeriod,
            endPeriod: anchor.endPeriod,
            name: rawBase.name,
            teacher: rawBase.teacher,
            location: rawBase.location,
          );
      final cp = overlay.overlay.coursePatches
          .where((p) => p.courseUid == it.courseUid)
          .firstOrNull;
      final dateEdited = _week != it.week || _day != it.day;
      final patch = LessonPatch(
        id: existing?.id ?? overlay.generatePatchId('lp'),
        origin: anchor,
        targetWeek: dateEdited
            ? (_week == anchor.week ? null : _week)
            : existing?.targetWeek,
        targetDay: dateEdited
            ? (_day == anchor.day ? null : _day)
            : existing?.targetDay,
        targetStartPeriod: _startPeriod != anchor.startPeriod
            ? _startPeriod
            : null,
        targetEndPeriod: _endPeriod != anchor.endPeriod ? _endPeriod : null,
        name: newName != (cp?.name ?? base.name) ? newName : null,
        teacher: newTeacher != (cp?.teacher ?? base.teacher)
            ? newTeacher
            : null,
        location: newLoc != (cp?.location ?? base.location) ? newLoc : null,
        note: newNote != (cp?.note ?? '') && newNote.isNotEmpty
            ? newNote
            : null,
        baseSnapshot: base,
      );
      await overlay.upsertLessonPatch(patch);
    }

    if (!mounted) return;
    final nav = Navigator.of(context);
    showAppSnackBar(
      context,
      message: _wholeCourse ? '已保存整门课修改' : '已保存第 $_week 周调课',
      aboveDock: true,
      action: SnackBarAction(
        label: '撤销',
        onPressed: () => overlay.undoLastChange(),
      ),
    );
    nav.pop();
  }

  Future<void> _restore() async {
    final it = widget.item;
    final overlay = widget.model.scheduleOverlay;
    if (it.lessonPatchId != null) {
      await overlay.removeLessonPatch(it.lessonPatchId!);
    }
    if (it.coursePatchId != null) {
      await overlay.removeCoursePatch(it.courseUid);
    }
    if (!mounted) return;
    Navigator.of(context).pop();
    showAppSnackBar(context, message: '已还原为教务原样', aboveDock: true);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final termStart = widget.model.termStart;

    return ScrollableBottomSheetFrame(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Text('编辑课程', style: theme.textTheme.titleMedium),
              const Spacer(),
              SchedulePillSwitch(
                leftLabel: '仅第${widget.item.week}周',
                rightLabel: '整门课',
                isRightSelected: _wholeCourse,
                onChanged: (v) => setState(() => _wholeCourse = v),
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (!_wholeCourse)
            ValueListenableBuilder<int>(
              valueListenable: _slotRevision,
              builder: (context, _, _) {
                final targetDate = termStart == null
                    ? null
                    : dateOf(termStart, _week, _day);
                final conflicts = _conflictNamesAtTarget();
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    _FieldTile(
                      label: '日期',
                      value: targetDate == null
                          ? '第$_week周 周${kDayLabels[_day - 1]}'
                          : '${targetDate.month}月${targetDate.day}日 · 第$_week周 周${kDayLabels[_day - 1]}',
                      onTap: _pickDate,
                    ),
                    const SizedBox(height: 10),
                    _FieldTile(
                      label: '节次',
                      value: _periodClockRange(
                        widget.model,
                        _startPeriod,
                        _endPeriod,
                      ),
                      onTap: _pickPeriod,
                    ),
                    const SizedBox(height: 8),
                    _ConflictStatusLine(
                      conflicts: conflicts,
                      idleText: '该时段空闲',
                    ),
                    const SizedBox(height: 14),
                  ],
                );
              },
            ),
          TextField(
            controller: _nameCtrl,
            decoration: const InputDecoration(
              labelText: '课程名称',
              hintText: '输入课程名称',
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: <Widget>[
              Expanded(
                child: TextField(
                  controller: _locationCtrl,
                  decoration: const InputDecoration(
                    labelText: '教室地点',
                    hintText: '选填',
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  controller: _teacherCtrl,
                  decoration: const InputDecoration(
                    labelText: '任课教师',
                    hintText: '选填',
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _noteCtrl,
            decoration: const InputDecoration(labelText: '备注', hintText: '选填'),
          ),
          const SizedBox(height: 18),
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: _nameCtrl,
            builder: (context, value, _) => ScheduleSheetActions(
              destructiveLabel:
                  widget.item.lessonPatchId != null ||
                      widget.item.coursePatchId != null
                  ? '还原原样'
                  : null,
              onDestructive: _restore,
              onSave: value.text.trim().isNotEmpty ? _save : null,
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 2. 添加 / 编辑自定义课程抽屉（支持自由多选星期与周次，未选则禁用保存）
// ---------------------------------------------------------------------------

class _CustomCourseEditorSheet extends StatefulWidget {
  const _CustomCourseEditorSheet({
    required this.model,
    this.initial,
    this.prefillDay,
    this.prefillStartPeriod,
    this.prefillWeek,
  });

  final AppModel model;
  final CustomCourse? initial;
  final int? prefillDay;
  final int? prefillStartPeriod;
  final int? prefillWeek;

  @override
  State<_CustomCourseEditorSheet> createState() =>
      _CustomCourseEditorSheetState();
}

class _CustomCourseEditorSheetState extends State<_CustomCourseEditorSheet> {
  late bool _followDayOverride;
  late Set<int> _days;
  late int _startPeriod;
  late int _endPeriod;
  late Set<int> _weeks;
  late int _displayMaxWeek;
  late final TextEditingController _nameCtrl;
  late final TextEditingController _locationCtrl;
  late final TextEditingController _teacherCtrl;
  late final TextEditingController _noteCtrl;
  final ValueNotifier<int> _slotRevision = ValueNotifier<int>(0);
  late final Listenable _saveListenable = Listenable.merge(<Listenable>[
    _nameCtrl,
    _slotRevision,
  ]);
  Map<int, List<({int day, String name})>> _occupiedByWeek =
      const <int, List<({int day, String name})>>{};
  Set<int> _occupiedWeeks = const <int>{};
  bool _occupiedDirty = true;
  bool _showConflictDetails = false;

  bool get _isEditing => widget.initial != null;

  @override
  void initState() {
    super.initState();
    final init = widget.initial;
    final maxW = widget.model.maxWeek;
    if (init != null) {
      _followDayOverride = init.followDayOverride;
      _days = <int>{init.day};
      _startPeriod = init.startPeriod;
      _endPeriod = init.endPeriod;
      _weeks = Set<int>.of(init.weeks);
      _nameCtrl = TextEditingController(text: init.name);
      _locationCtrl = TextEditingController(text: init.location);
      _teacherCtrl = TextEditingController(text: init.teacher);
      _noteCtrl = TextEditingController(text: init.note);
    } else {
      _followDayOverride = true;
      _days = <int>{widget.prefillDay ?? DateTime.now().weekday};
      final start = widget.prefillStartPeriod ?? 1;
      _startPeriod = start;
      _endPeriod = (start + 1).clamp(start, widget.model.gridSectionCount);
      final curWeek = widget.prefillWeek ?? widget.model.week;
      _weeks = <int>{curWeek.clamp(1, maxW)};
      _nameCtrl = TextEditingController();
      _locationCtrl = TextEditingController();
      _teacherCtrl = TextEditingController();
      _noteCtrl = TextEditingController();
    }
    _displayMaxWeek = _weeks.fold(maxW, (m, w) => w > m ? w : m);
  }

  @override
  void dispose() {
    _slotRevision.dispose();
    _nameCtrl.dispose();
    _locationCtrl.dispose();
    _teacherCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickPeriod() async {
    final picked = await showPeriodRangeWheel(
      context,
      startPeriod: _startPeriod,
      endPeriod: _endPeriod,
      maxSection: widget.model.gridSectionCount,
    );
    if (picked == null || !mounted) return;
    _startPeriod = picked.start;
    _endPeriod = picked.end;
    _occupiedDirty = true;
    _slotRevision.value++;
  }

  void _toggleDay(int d) {
    if (_isEditing) {
      _days = _days.contains(d) ? <int>{} : <int>{d};
    } else if (_days.contains(d)) {
      _days.remove(d);
    } else {
      _days.add(d);
    }
    _occupiedDirty = true;
    _slotRevision.value++;
  }

  void _toggleWeek(int w) {
    if (_weeks.contains(w)) {
      _weeks.remove(w);
    } else {
      _weeks.add(w);
    }
    _slotRevision.value++;
  }

  void _setWeeks(Set<int> next) {
    _weeks = next;
    _slotRevision.value++;
  }

  void _expandWeek() {
    if (_displayMaxWeek >= maxExtendedWeekCap) return;
    _displayMaxWeek++;
    _occupiedDirty = true;
    _slotRevision.value++;
  }

  void _ensureOccupiedCache() {
    if (!_occupiedDirty) return;
    _occupiedDirty = false;
    if (_days.isEmpty) {
      _occupiedByWeek = const <int, List<({int day, String name})>>{};
      _occupiedWeeks = const <int>{};
      return;
    }
    final byWeek = <int, List<({int day, String name})>>{};
    final editId = widget.initial?.id;
    for (var w = 1; w <= _displayMaxWeek; w++) {
      final view = widget.model.scheduleState.resolvedWeekFor(w);
      List<({int day, String name})>? hits;
      for (final other in view.items) {
        if (editId != null && other.customCourseId == editId) continue;
        if (!_days.contains(other.day)) continue;
        if (!(other.endPeriod < _startPeriod ||
            other.startPeriod > _endPeriod)) {
          (hits ??= <({int day, String name})>[]).add((
            day: other.day,
            name: other.name,
          ));
        }
      }
      if (hits != null) {
        byWeek[w] = hits;
      }
    }
    _occupiedByWeek = byWeek;
    _occupiedWeeks = byWeek.keys.toSet();
  }

  _MultiWeekConflictSummary _computeConflictSummary() {
    _ensureOccupiedCache();
    if (_days.isEmpty || _weeks.isEmpty || _occupiedByWeek.isEmpty) {
      return const _MultiWeekConflictSummary.empty();
    }
    final selectedSorted = _weeks.toList()..sort();
    final conflictWeeks = <int>[];
    final courseNames = <String>{};
    final grouped = <(int, String), Set<int>>{};
    for (final w in selectedSorted) {
      final hits = _occupiedByWeek[w];
      if (hits == null || hits.isEmpty) continue;
      conflictWeeks.add(w);
      for (final hit in hits) {
        courseNames.add(hit.name);
        (grouped[(hit.day, hit.name)] ??= <int>{}).add(w);
      }
    }
    if (conflictWeeks.isEmpty) {
      return const _MultiWeekConflictSummary.empty();
    }
    final details = <_ConflictDetailGroup>[
      for (final entry in grouped.entries)
        _ConflictDetailGroup(
          day: entry.key.$1,
          courseName: entry.key.$2,
          weeks: entry.value.toList()..sort(),
        ),
    ]..sort((a, b) {
        final dayCmp = a.day.compareTo(b.day);
        if (dayCmp != 0) return dayCmp;
        final weekCmp = a.weeks.first.compareTo(b.weeks.first);
        if (weekCmp != 0) return weekCmp;
        return a.courseName.compareTo(b.courseName);
      });
    return _MultiWeekConflictSummary(
      conflictWeeks: conflictWeeks,
      courseNames: courseNames.toList(),
      details: details,
    );
  }

  Future<void> _save() async {
    final name = _nameCtrl.text.trim();
    if (name.isEmpty || _weeks.isEmpty || _days.isEmpty) return;
    final overlay = widget.model.scheduleOverlay;
    final sortedWeeks = _weeks.toList()..sort();
    final sortedDays = _days.toList()..sort();

    final teacherText = _followDayOverride ? _teacherCtrl.text.trim() : '';
    final noteText = _followDayOverride ? '' : _noteCtrl.text.trim();
    final init = widget.initial;
    if (init != null) {
      await overlay.updateCustomCourse(
        init.copyWith(
          name: name,
          teacher: teacherText,
          location: _locationCtrl.text.trim(),
          day: sortedDays.first,
          startPeriod: _startPeriod,
          endPeriod: _endPeriod,
          weeks: sortedWeeks,
          followDayOverride: _followDayOverride,
          note: noteText,
        ),
      );
    } else {
      await overlay.addCustomCoursesForDays(
        name: name,
        teacher: teacherText,
        location: _locationCtrl.text.trim(),
        days: sortedDays,
        startPeriod: _startPeriod,
        endPeriod: _endPeriod,
        weeks: sortedWeeks,
        followDayOverride: _followDayOverride,
        note: noteText,
      );
    }
    if (!mounted) return;
    final nav = Navigator.of(context);
    showAppSnackBar(
      context,
      message: init == null
          ? (sortedDays.length > 1
                ? '已添加「$name」（${sortedDays.length} 天）'
                : '已添加「$name」')
          : '已更新「$name」',
      aboveDock: true,
      action: SnackBarAction(
        label: '撤销',
        onPressed: () => overlay.undoLastChange(),
      ),
    );
    nav.pop();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return ScrollableBottomSheetFrame(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Text(
                _isEditing ? '编辑课程' : '添加课程',
                style: theme.textTheme.titleMedium,
              ),
              const Spacer(),
              SchedulePillSwitch(
                leftLabel: '补录课程',
                rightLabel: '个人日程',
                isRightSelected: !_followDayOverride,
                onChanged: (isSchedule) =>
                    setState(() => _followDayOverride = !isSchedule),
              ),
            ],
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _nameCtrl,
            decoration: InputDecoration(
              labelText: _followDayOverride ? '课程名称' : '日程名称',
              hintText: _followDayOverride ? '输入课程名称' : '输入日程名称',
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: <Widget>[
              Expanded(
                child: TextField(
                  controller: _locationCtrl,
                  decoration: const InputDecoration(
                    labelText: '地点',
                    hintText: '选填',
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  controller: _followDayOverride ? _teacherCtrl : _noteCtrl,
                  decoration: InputDecoration(
                    labelText: _followDayOverride ? '教师' : '备注',
                    hintText: '选填',
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          // 星期、节次、冲突状态与周次网格走独立局部监听，点选任意格子时上方 3 个 TextField 零重建。
          ValueListenableBuilder<int>(
            valueListenable: _slotRevision,
            builder: (context, _, _) {
              final displayMaxW = _displayMaxWeek;
              final canExpandWeek = displayMaxW < maxExtendedWeekCap;
              final summary = _computeConflictSummary();
              final showDetails = _showConflictDetails && summary.hasConflict;
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Text(
                    '上课星期',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: theme.hintColor,
                    ),
                  ),
                  const SizedBox(height: 8),
                  _DaySelectorRow(selectedDays: _days, onToggleDay: _toggleDay),
                  const SizedBox(height: 14),
                  _FieldTile(
                    label: '上课节次',
                    value: _periodClockRange(
                      widget.model,
                      _startPeriod,
                      _endPeriod,
                    ),
                    onTap: _pickPeriod,
                  ),
                  const SizedBox(height: 8),
                  _MultiWeekConflictBar(
                    selectedDayCount: _days.length,
                    selectedWeeks: _weeks,
                    summary: summary,
                    expanded: showDetails,
                    onToggleExpanded: summary.hasConflict
                        ? () {
                            _showConflictDetails = !showDetails;
                            _slotRevision.value++;
                          }
                        : null,
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: <Widget>[
                      Text(
                        '上课周次',
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: theme.hintColor,
                        ),
                      ),
                      const Spacer(),
                      _TextQuickAction(
                        label: '本周',
                        onTap: () => _setWeeks(<int>{widget.model.week}),
                      ),
                      _TextQuickAction(
                        label: '全选',
                        onTap: () => _setWeeks(<int>{
                          for (var w = 1; w <= displayMaxW; w++) w,
                        }),
                      ),
                      _TextQuickAction(
                        label: '单周',
                        onTap: () => _setWeeks(<int>{
                          for (var w = 1; w <= displayMaxW; w += 2) w,
                        }),
                      ),
                      _TextQuickAction(
                        label: '双周',
                        onTap: () => _setWeeks(<int>{
                          for (var w = 2; w <= displayMaxW; w += 2) w,
                        }),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  RepaintBoundary(
                    child: _WeekGrid(
                      displayMaxWeek: displayMaxW,
                      canExpandWeek: canExpandWeek,
                      selectedWeeks: _weeks,
                      occupiedWeeks: _occupiedWeeks,
                      onToggleWeek: _toggleWeek,
                      onExpandWeek: _expandWeek,
                    ),
                  ),
                ],
              );
            },
          ),
          const SizedBox(height: 18),
          ListenableBuilder(
            listenable: _saveListenable,
            builder: (context, _) {
              final canSave =
                  _weeks.isNotEmpty &&
                  _days.isNotEmpty &&
                  _nameCtrl.text.trim().isNotEmpty;
              return ScheduleSheetActions(
                destructiveLabel: _isEditing ? '删除' : null,
                onDestructive: () async {
                  await widget.model.scheduleOverlay.removeCustomCourse(
                    widget.initial!.id,
                  );
                  if (!context.mounted) return;
                  final nav = Navigator.of(context);
                  showAppSnackBar(
                    context,
                    message: '已删除「${widget.initial!.name}」',
                    aboveDock: true,
                    action: SnackBarAction(
                      label: '撤销',
                      onPressed: () =>
                          widget.model.scheduleOverlay.undoLastChange(),
                    ),
                  );
                  nav.pop();
                },
                onSave: canSave ? _save : null,
              );
            },
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 统一轻量组件（与 AppTheme 纯白 + outlineVariant 14dp 描边完全同源）
// ---------------------------------------------------------------------------

/// 通用两段胶囊切换器（供课程编辑与放假/调课抽屉复用）。
class SchedulePillSwitch extends StatelessWidget {
  const SchedulePillSwitch({
    super.key,
    required this.leftLabel,
    required this.rightLabel,
    this.leftIcon,
    this.rightIcon,
    required this.isRightSelected,
    required this.onChanged,
  });

  final String leftLabel;
  final String rightLabel;
  final IconData? leftIcon;
  final IconData? rightIcon;
  final bool isRightSelected;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget tab(String label, IconData? icon, bool selected, VoidCallback tap) {
      final fg = selected ? scheme.primary : scheme.onSurfaceVariant;
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: tap,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: selected
                ? scheme.surfaceContainerLowest
                : Colors.transparent,
            borderRadius: BorderRadius.circular(AppRadius.pill),
            border: selected
                ? Border.all(
                    color: scheme.outlineVariant.withValues(alpha: 0.45),
                    width: 0.5,
                  )
                : null,
          ),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: icon == null ? 12 : 14,
              vertical: icon == null ? 5 : 7,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (icon != null) ...<Widget>[
                  Icon(icon, size: 16, color: fg),
                  const SizedBox(width: 5),
                ],
                Text(
                  label,
                  style: TextStyle(
                    fontSize: icon == null ? 12 : 13,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    color: fg,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh.withValues(alpha: 0.68),
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          tab(leftLabel, leftIcon, !isRightSelected, () => onChanged(false)),
          tab(rightLabel, rightIcon, isRightSelected, () => onChanged(true)),
        ],
      ),
    );
  }
}

/// 通用底部抽屉操作栏（可选左侧危险操作 + 右侧取消/保存）。
class ScheduleSheetActions extends StatelessWidget {
  const ScheduleSheetActions({
    super.key,
    this.destructiveLabel,
    this.onDestructive,
    required this.onSave,
  });

  final String? destructiveLabel;
  final VoidCallback? onDestructive;
  final VoidCallback? onSave;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: <Widget>[
        if (destructiveLabel != null && onDestructive != null)
          TactileActionButton(
            variant: TactileActionVariant.text,
            onPressed: onDestructive,
            label: Text(
              destructiveLabel!,
              style: TextStyle(color: scheme.error),
            ),
          ),
        const Spacer(),
        TactileActionButton(
          variant: TactileActionVariant.text,
          onPressed: () => Navigator.of(context).pop(),
          label: const Text('取消'),
        ),
        const SizedBox(width: 8),
        TactileActionButton(
          variant: TactileActionVariant.filled,
          onPressed: onSave,
          label: const Text('保存'),
        ),
      ],
    );
  }
}

/// 纯白细描边选择行，与主题 [InputDecorationTheme] 视觉完全一致。
class _FieldTile extends StatelessWidget {
  const _FieldTile({
    required this.label,
    required this.value,
    required this.onTap,
  });

  final String label;
  final String value;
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
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          child: Row(
            children: <Widget>[
              Text(
                label,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.hintColor,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  value,
                  textAlign: TextAlign.end,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                Icons.chevron_right_rounded,
                size: 18,
                color: theme.hintColor,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 7 天星期选择行：整行共享 1 个手势识别器、1 个 MouseRegion 与预构建样式，
/// 避免 7 个独立 GestureDetector / Theme.of 带来的首帧构建开销。
class _DaySelectorRow extends StatelessWidget {
  const _DaySelectorRow({
    required this.selectedDays,
    required this.onToggleDay,
  });

  final Set<int> selectedDays;
  final ValueChanged<int> onToggleDay;

  static const int _count = 7;
  static const double _gap = 6.0;
  static const double _height = 36.0;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(AppRadius.small);
    final selectedDec = BoxDecoration(
      color: scheme.primary,
      borderRadius: radius,
      border: Border.all(color: scheme.primary),
    );
    final normalDec = BoxDecoration(
      color: scheme.surfaceContainerLowest,
      borderRadius: radius,
      border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.7)),
    );
    final selectedStyle = TextStyle(
      fontSize: 13,
      fontWeight: FontWeight.w600,
      color: scheme.onPrimary,
    );
    final normalStyle = TextStyle(
      fontSize: 13,
      fontWeight: FontWeight.w400,
      color: scheme.onSurface,
    );

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: (details) {
          final box = context.findRenderObject() as RenderBox?;
          final totalWidth = box?.size.width ?? 0;
          final cellWidth = (totalWidth - _gap * (_count - 1)) / _count;
          if (cellWidth <= 0) return;
          final step = cellWidth + _gap;
          final idx = (details.localPosition.dx / step).floor();
          if (idx < 0 || idx >= _count) return;
          final localX = details.localPosition.dx - idx * step;
          if (localX <= cellWidth) {
            onToggleDay(idx + 1);
          }
        },
        child: Row(
          children: <Widget>[
            for (var d = 1; d <= _count; d++) ...<Widget>[
              if (d > 1) const SizedBox(width: _gap),
              Expanded(
                child: DecoratedBox(
                  decoration: selectedDays.contains(d)
                      ? selectedDec
                      : normalDec,
                  child: SizedBox(
                    height: _height,
                    child: Center(
                      child: Text(
                        kDayLabels[d - 1],
                        style: selectedDays.contains(d)
                            ? selectedStyle
                            : normalStyle,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 周次选择网格：整个网格共享 1 个手势识别器、1 个 MouseRegion 与 3 份复用样式，
/// 彻底消除 20+ 格子各自创建 GestureDetector / MouseRegion / Theme.of 的首帧尖峰。
class _WeekGrid extends StatelessWidget {
  const _WeekGrid({
    required this.displayMaxWeek,
    required this.canExpandWeek,
    required this.selectedWeeks,
    required this.occupiedWeeks,
    required this.onToggleWeek,
    required this.onExpandWeek,
  });

  final int displayMaxWeek;
  final bool canExpandWeek;
  final Set<int> selectedWeeks;
  final Set<int> occupiedWeeks;
  final ValueChanged<int> onToggleWeek;
  final VoidCallback onExpandWeek;

  static const int _columns = 6;
  static const double _gap = 6.0;
  static const double _cellHeight = 32.0;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final colors = AppColors.of(context);
    final radius = BorderRadius.circular(AppRadius.small);
    final selectedDec = BoxDecoration(
      color: scheme.primary,
      borderRadius: radius,
      border: Border.all(color: scheme.primary),
    );
    final normalDec = BoxDecoration(
      color: scheme.surfaceContainerLowest,
      borderRadius: radius,
      border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.7)),
    );
    final accentDec = BoxDecoration(
      color: scheme.surfaceContainerHigh.withValues(alpha: 0.45),
      borderRadius: radius,
      border: Border.all(color: scheme.primary.withValues(alpha: 0.35)),
    );
    final selectedStyle = TextStyle(
      fontSize: 12,
      fontWeight: FontWeight.w600,
      color: scheme.onPrimary,
    );
    final normalStyle = TextStyle(
      fontSize: 12,
      fontWeight: FontWeight.w400,
      color: scheme.onSurface,
    );
    final accentStyle = TextStyle(
      fontSize: 11.5,
      fontWeight: FontWeight.w500,
      color: scheme.primary,
    );
    final normalDot = DecoratedBox(
      decoration: BoxDecoration(
        color: colors.conflictDot,
        shape: BoxShape.circle,
      ),
      child: const SizedBox(width: 5, height: 5),
    );
    final selectedDot = DecoratedBox(
      decoration: BoxDecoration(
        color: colors.conflictDot,
        shape: BoxShape.circle,
        border: Border.all(color: scheme.onPrimary, width: 0.9),
      ),
      child: const SizedBox(width: 6, height: 6),
    );

    final total = displayMaxWeek + (canExpandWeek ? 1 : 0);
    final rows = (total + _columns - 1) ~/ _columns;

    Widget buildCell(int index) {
      if (index >= total) return const SizedBox(height: _cellHeight);
      if (index == displayMaxWeek) {
        return DecoratedBox(
          decoration: accentDec,
          child: SizedBox(
            height: _cellHeight,
            child: Center(child: Text('+1周', style: accentStyle)),
          ),
        );
      }
      final w = index + 1;
      final selected = selectedWeeks.contains(w);
      final occupied = occupiedWeeks.contains(w);
      final label = Center(
        child: Text('$w', style: selected ? selectedStyle : normalStyle),
      );
      return DecoratedBox(
        decoration: selected ? selectedDec : normalDec,
        child: SizedBox(
          height: _cellHeight,
          child: occupied
              ? Stack(
                  children: <Widget>[
                    label,
                    Positioned(
                      top: 3,
                      right: 3,
                      child: selected ? selectedDot : normalDot,
                    ),
                  ],
                )
              : label,
        ),
      );
    }

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: (details) {
          final box = context.findRenderObject() as RenderBox?;
          final totalWidth = box?.size.width ?? 0;
          final cellWidth = (totalWidth - _gap * (_columns - 1)) / _columns;
          if (cellWidth <= 0) return;
          final stepX = cellWidth + _gap;
          final stepY = _cellHeight + _gap;
          final col = (details.localPosition.dx / stepX).floor();
          final row = (details.localPosition.dy / stepY).floor();
          if (col < 0 || col >= _columns || row < 0 || row >= rows) return;
          final localX = details.localPosition.dx - col * stepX;
          final localY = details.localPosition.dy - row * stepY;
          if (localX > cellWidth || localY > _cellHeight) return;
          final index = row * _columns + col;
          if (index >= total) return;
          if (index == displayMaxWeek) {
            onExpandWeek();
          } else {
            onToggleWeek(index + 1);
          }
        },
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            for (var r = 0; r < rows; r++) ...<Widget>[
              if (r > 0) const SizedBox(height: _gap),
              Row(
                children: <Widget>[
                  for (var c = 0; c < _columns; c++) ...<Widget>[
                    if (c > 0) const SizedBox(width: _gap),
                    Expanded(child: buildCell(r * _columns + c)),
                  ],
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _TextQuickAction extends StatelessWidget {
  const _TextQuickAction({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: SystemMouseCursors.click,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w500,
            color: Theme.of(context).colorScheme.primary,
          ),
        ),
      ),
    ),
  );
}

class _ConflictDetailGroup {
  const _ConflictDetailGroup({
    required this.day,
    required this.courseName,
    required this.weeks,
  });

  final int day;
  final String courseName;
  final List<int> weeks;
}

class _MultiWeekConflictSummary {
  const _MultiWeekConflictSummary({
    required this.conflictWeeks,
    required this.courseNames,
    required this.details,
  });

  const _MultiWeekConflictSummary.empty()
    : conflictWeeks = const <int>[],
      courseNames = const <String>[],
      details = const <_ConflictDetailGroup>[];

  final List<int> conflictWeeks;
  final List<String> courseNames;
  final List<_ConflictDetailGroup> details;

  bool get hasConflict => conflictWeeks.isNotEmpty;
}

String _clipCourseName(String name, {required int maxChars}) {
  final runes = name.runes;
  if (runes.length <= maxChars) return name;
  return '${String.fromCharCodes(runes.take(maxChars))}…';
}

String _formatMultiWeekConflictLine({
  required Set<int> selectedWeeks,
  required _MultiWeekConflictSummary summary,
}) {
  final count = summary.conflictWeeks.length;
  final names = summary.courseNames;
  if (count == 1) {
    final week = summary.conflictWeeks.first;
    if (names.length == 1) {
      final first = _clipCourseName(names.first, maxChars: 8);
      return '第$week周与「$first」叠卡';
    }
    final first = _clipCourseName(names.first, maxChars: 6);
    return '第$week周与「$first」等${names.length}门叠卡';
  }
  final allConflict = count == selectedWeeks.length;
  if (names.length == 1) {
    final first = _clipCourseName(names.first, maxChars: 8);
    return allConflict ? '所选$count周均与「$first」叠卡' : '共$count周与「$first」叠卡';
  }
  final first = _clipCourseName(names.first, maxChars: 6);
  return allConflict
      ? '所选$count周均有冲突（$first等${names.length}门）'
      : '共$count周有冲突（$first等${names.length}门）';
}

class _MultiWeekConflictBar extends StatelessWidget {
  const _MultiWeekConflictBar({
    required this.selectedDayCount,
    required this.selectedWeeks,
    required this.summary,
    required this.expanded,
    this.onToggleExpanded,
  });

  final int selectedDayCount;
  final Set<int> selectedWeeks;
  final _MultiWeekConflictSummary summary;
  final bool expanded;
  final VoidCallback? onToggleExpanded;

  static const int _maxVisibleDetailRows = 6;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = AppColors.of(context);

    final IconData icon;
    final Color color;
    final String text;
    if (selectedDayCount == 0 || selectedWeeks.isEmpty) {
      icon = Icons.info_outline_rounded;
      color = theme.hintColor;
      text = selectedDayCount == 0 && selectedWeeks.isEmpty
          ? '请选择上课星期与周次'
          : (selectedDayCount == 0 ? '请选择上课星期' : '请选择上课周次');
    } else if (!summary.hasConflict) {
      icon = Icons.check_circle_outline_rounded;
      color = colors.success;
      text = selectedWeeks.length == 1
          ? '第${selectedWeeks.first}周该时段空闲'
          : '所选${selectedWeeks.length}周均空闲';
    } else {
      icon = Icons.layers_outlined;
      color = colors.warning;
      text = _formatMultiWeekConflictLine(
        selectedWeeks: selectedWeeks,
        summary: summary,
      );
    }

    final headerRow = Row(
      children: <Widget>[
        Icon(icon, size: 14, color: color),
        const SizedBox(width: 5),
        Expanded(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(color: color),
          ),
        ),
        if (onToggleExpanded != null) ...<Widget>[
          const SizedBox(width: 6),
          Text(
            expanded ? '收起' : '明细',
            style: theme.textTheme.bodySmall?.copyWith(
              color: color,
              fontWeight: FontWeight.w500,
            ),
          ),
          Icon(
            expanded
                ? Icons.keyboard_arrow_up_rounded
                : Icons.keyboard_arrow_down_rounded,
            size: 16,
            color: color,
          ),
        ],
      ],
    );

    final header = onToggleExpanded == null
        ? headerRow
        : MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onToggleExpanded,
              child: headerRow,
            ),
          );

    if (!expanded || !summary.hasConflict) return header;

    final showDayPrefix = selectedDayCount > 1;
    final visible = summary.details.take(_maxVisibleDetailRows).toList();
    final remaining = summary.details.length - visible.length;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        header,
        const SizedBox(height: 6),
        DecoratedBox(
          decoration: BoxDecoration(
            color: colors.warning.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(AppRadius.small),
            border: Border.all(color: colors.warning.withValues(alpha: 0.25)),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                for (var i = 0; i < visible.length; i++) ...<Widget>[
                  if (i > 0) const SizedBox(height: 4),
                  Text(
                    showDayPrefix
                        ? '周${kDayLabels[visible[i].day - 1]} · ${compressWeeks(visible[i].weeks)} · ${visible[i].courseName}'
                        : '${compressWeeks(visible[i].weeks)} · ${visible[i].courseName}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.warning,
                    ),
                  ),
                ],
                if (remaining > 0) ...<Widget>[
                  const SizedBox(height: 4),
                  Text(
                    '另有 $remaining 项冲突…',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.warning.withValues(alpha: 0.8),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _ConflictStatusLine extends StatelessWidget {
  const _ConflictStatusLine({required this.conflicts, required this.idleText});

  final List<String> conflicts;
  final String idleText;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = AppColors.of(context);
    final isIdle = conflicts.isEmpty;
    return Row(
      children: <Widget>[
        Icon(
          isIdle ? Icons.check_circle_outline_rounded : Icons.layers_outlined,
          size: 14,
          color: isIdle ? colors.success : colors.warning,
        ),
        const SizedBox(width: 5),
        Expanded(
          child: Text(
            isIdle ? idleText : '将与「${conflicts.join('、')}」叠卡显示',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              color: isIdle ? colors.success : colors.warning,
            ),
          ),
        ),
      ],
    );
  }
}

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
import 'course_detail_sheet.dart' show kDayLabels, resolveOfficialBase;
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
    setState(() {
      _week = newWeek;
      _day = picked.weekday;
    });
  }

  Future<void> _pickPeriod() async {
    final picked = await showPeriodRangeWheel(
      context,
      startPeriod: _startPeriod,
      endPeriod: _endPeriod,
      maxSection: widget.model.gridSectionCount,
    );
    if (picked == null || !mounted) return;
    setState(() {
      _startPeriod = picked.start;
      _endPeriod = picked.end;
    });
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
    final targetDate = termStart == null
        ? null
        : dateOf(termStart, _week, _day);
    final conflicts = _conflictNamesAtTarget();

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
          if (!_wholeCourse) ...<Widget>[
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
              value: _periodClockRange(widget.model, _startPeriod, _endPeriod),
              onTap: _pickPeriod,
            ),
            const SizedBox(height: 8),
            _ConflictStatusLine(conflicts: conflicts, idleText: '该时段空闲'),
            const SizedBox(height: 14),
          ],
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
    setState(() {
      _startPeriod = picked.start;
      _endPeriod = picked.end;
    });
  }

  void _toggleDay(int d) {
    setState(() {
      if (_isEditing) {
        _days = _days.contains(d) ? <int>{} : <int>{d};
      } else if (_days.contains(d)) {
        _days.remove(d);
      } else {
        _days.add(d);
      }
    });
  }

  void _toggleWeek(int w) {
    setState(() {
      if (_weeks.contains(w)) {
        _weeks.remove(w);
      } else {
        _weeks.add(w);
      }
    });
  }

  void _expandWeek() {
    if (_displayMaxWeek >= maxExtendedWeekCap) return;
    setState(() => _displayMaxWeek++);
  }

  List<String> _conflictNamesInSampleWeek(int sampleWeek) {
    if (_days.isEmpty || _weeks.isEmpty) return const <String>[];
    final view = widget.model.scheduleState.resolvedWeekFor(sampleWeek);
    final names = <String>{};
    for (final other in view.items) {
      if (other.customCourseId == widget.initial?.id) continue;
      if (!_days.contains(other.day)) continue;
      if (!(other.endPeriod < _startPeriod || other.startPeriod > _endPeriod)) {
        names.add(other.name);
      }
    }
    return names.toList();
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
    final displayMaxW = _displayMaxWeek;
    final canExpandWeek = displayMaxW < maxExtendedWeekCap;
    final hasSelectedSlots = _weeks.isNotEmpty && _days.isNotEmpty;
    final sampleWeek = _weeks.contains(widget.model.week)
        ? widget.model.week
        : (_weeks.isEmpty ? widget.model.week : _weeks.first);
    final conflicts = _conflictNamesInSampleWeek(sampleWeek);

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
          Text(
            '上课星期',
            style: theme.textTheme.labelMedium?.copyWith(
              color: theme.hintColor,
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: <Widget>[
              for (var d = 1; d <= 7; d++) ...<Widget>[
                if (d > 1) const SizedBox(width: 6),
                Expanded(
                  child: _SelectChip(
                    label: kDayLabels[d - 1],
                    selected: _days.contains(d),
                    height: 36,
                    fontSize: 13,
                    onTap: () => _toggleDay(d),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 14),
          _FieldTile(
            label: '上课节次',
            value: _periodClockRange(widget.model, _startPeriod, _endPeriod),
            onTap: _pickPeriod,
          ),
          if (_days.isNotEmpty && _weeks.isNotEmpty) ...<Widget>[
            const SizedBox(height: 8),
            _ConflictStatusLine(
              conflicts: conflicts,
              idleText: '第$sampleWeek周该时段空闲',
            ),
          ],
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
                onTap: () => setState(() => _weeks = <int>{widget.model.week}),
              ),
              _TextQuickAction(
                label: '全选',
                onTap: () => setState(
                  () =>
                      _weeks = <int>{for (var w = 1; w <= displayMaxW; w++) w},
                ),
              ),
              _TextQuickAction(
                label: '单周',
                onTap: () => setState(
                  () => _weeks = <int>{
                    for (var w = 1; w <= displayMaxW; w += 2) w,
                  },
                ),
              ),
              _TextQuickAction(
                label: '双周',
                onTap: () => setState(
                  () => _weeks = <int>{
                    for (var w = 2; w <= displayMaxW; w += 2) w,
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          _WeekGrid(
            displayMaxWeek: displayMaxW,
            canExpandWeek: canExpandWeek,
            selectedWeeks: _weeks,
            onToggleWeek: _toggleWeek,
            onExpandWeek: _expandWeek,
          ),
          const SizedBox(height: 18),
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: _nameCtrl,
            builder: (context, value, _) {
              final canSave = hasSelectedSlots && value.text.trim().isNotEmpty;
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
        onTap: tap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOut,
          padding: EdgeInsets.symmetric(
            horizontal: icon == null ? 12 : 14,
            vertical: icon == null ? 5 : 7,
          ),
          decoration: BoxDecoration(
            color: selected
                ? scheme.surfaceContainerLowest
                : Colors.transparent,
            borderRadius: BorderRadius.circular(AppRadius.pill),
            boxShadow: selected
                ? <BoxShadow>[
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.05),
                      blurRadius: 4,
                      offset: const Offset(0, 1),
                    ),
                  ]
                : null,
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
    return Material(
      color: scheme.surfaceContainerLowest,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.medium),
        side: BorderSide(color: scheme.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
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

class _WeekGrid extends StatelessWidget {
  const _WeekGrid({
    required this.displayMaxWeek,
    required this.canExpandWeek,
    required this.selectedWeeks,
    required this.onToggleWeek,
    required this.onExpandWeek,
  });

  final int displayMaxWeek;
  final bool canExpandWeek;
  final Set<int> selectedWeeks;
  final ValueChanged<int> onToggleWeek;
  final VoidCallback onExpandWeek;

  static const int _columns = 6;

  @override
  Widget build(BuildContext context) {
    final total = displayMaxWeek + (canExpandWeek ? 1 : 0);
    final rows = (total + _columns - 1) ~/ _columns;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        for (var r = 0; r < rows; r++) ...<Widget>[
          if (r > 0) const SizedBox(height: 6),
          Row(
            children: <Widget>[
              for (var c = 0; c < _columns; c++) ...<Widget>[
                if (c > 0) const SizedBox(width: 6),
                Expanded(child: _buildCell(r * _columns + c, total)),
              ],
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildCell(int index, int total) {
    if (index >= total) return const SizedBox(height: 32);
    if (index == displayMaxWeek) {
      return _SelectChip(
        label: '+1周',
        selected: false,
        accent: true,
        fontSize: 11.5,
        height: 32,
        onTap: onExpandWeek,
      );
    }
    final w = index + 1;
    return _SelectChip(
      label: '$w',
      selected: selectedWeeks.contains(w),
      fontSize: 12,
      height: 32,
      onTap: () => onToggleWeek(w),
    );
  }
}

class _SelectChip extends StatelessWidget {
  const _SelectChip({
    required this.label,
    required this.selected,
    this.accent = false,
    required this.fontSize,
    this.height,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final bool accent;
  final double fontSize;
  final double? height;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final content = Center(
      child: Text(
        label,
        style: TextStyle(
          fontSize: fontSize,
          fontWeight: selected
              ? FontWeight.w600
              : (accent ? FontWeight.w500 : FontWeight.w400),
          color: selected
              ? scheme.onPrimary
              : (accent ? scheme.primary : scheme.onSurface),
        ),
      ),
    );
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: selected
                ? scheme.primary
                : (accent
                      ? scheme.surfaceContainerHigh.withValues(alpha: 0.45)
                      : scheme.surfaceContainerLowest),
            borderRadius: BorderRadius.circular(AppRadius.small),
            border: Border.all(
              color: selected
                  ? scheme.primary
                  : (accent
                        ? scheme.primary.withValues(alpha: 0.35)
                        : scheme.outlineVariant.withValues(alpha: 0.7)),
            ),
          ),
          child: height != null
              ? SizedBox(height: height, child: content)
              : content,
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
            style: theme.textTheme.bodySmall?.copyWith(
              color: isIdle ? colors.success : colors.warning,
            ),
          ),
        ),
      ],
    );
  }
}

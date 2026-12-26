/// 统一课程编辑抽屉：严格对齐本软件纯白留白 + 细描边圆角 + 双列滚轮视觉体系。
library;

import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../src/app_model.dart';
import '../src/route_settled.dart';
import '../src/schedule_engine/projection_engine.dart';
import '../src/schedule_engine/schedule_overlay.dart';
import '../src/term_calendar.dart';
import '../theme/app_theme.dart';
import 'app_bottom_sheet.dart';
import 'app_snack_bar.dart';
import 'course_detail_sheet.dart'
    show
        compressWeeks,
        kDayLabels,
        resolveOfficialBase,
        resolveOfficialCourseBase;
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
    final termStart = widget.model.scheduleState.termStart;
    if (termStart == null) return;
    final current = dateOf(termStart, _week, _day);
    final picked = await showSemesterDatePicker(
      context,
      initialDate: current,
      termStart: termStart,
      title: '选择上课日期',
      hasCourseOnDate: widget.model.scheduleState.hasCourseOnDate,
      restrictToTermWeeks: true,
    );
    if (picked == null || !mounted) return;
    final newWeek = strictWeekOf(
      termStart,
      picked,
      maxWeek: maxExtendedWeekCap,
    );
    if (newWeek == null) {
      showAppSnackBar(
        context,
        message: '请选择本学期第 1–$maxExtendedWeekCap 周内的日期',
        type: AppSnackBarType.error,
      );
      return;
    }
    _week = newWeek;
    _day = picked.weekday;
    _slotRevision.value++;
  }

  Future<void> _pickPeriod() async {
    final picked = await showPeriodRangeWheel(
      context,
      startPeriod: _startPeriod,
      endPeriod: _endPeriod,
      maxSection: widget.model.scheduleState.gridSectionCount,
    );
    if (picked == null || !mounted) return;
    _startPeriod = picked.start;
    _endPeriod = picked.end;
    _slotRevision.value++;
  }

  bool _submitting = false;

  Future<void> _save() async {
    if (_submitting) return;
    final it = widget.item;
    final overlay = widget.model.scheduleOverlay;
    final newName = _nameCtrl.text.trim();
    if (newName.isEmpty) return;
    _submitting = true;
    var popped = false;
    try {
      final newLoc = _locationCtrl.text.trim();
      final newTeacher = _teacherCtrl.text.trim();
      final newNote = _noteCtrl.text.trim();

      final rawBase = resolveOfficialBase(widget.model, it);

      if (_wholeCourse) {
        final existing = overlay.overlay.coursePatches
            .where((p) => p.courseUid == it.courseUid)
            .firstOrNull;
        final courseBase = resolveOfficialCourseBase(widget.model, it);
        final baseName = existing?.baseName ?? courseBase.name;
        final baseTeacher = existing?.baseTeacher ?? courseBase.teacher;
        final baseLocation = existing?.baseLocation ?? courseBase.location;
        final nameChanged = existing?.name != null
            ? newName != baseName
            : newName != rawBase.name;
        final teacherChanged = existing?.teacher != null
            ? newTeacher != baseTeacher
            : newTeacher != rawBase.teacher;
        final locationChanged = existing?.location != null
            ? newLoc != baseLocation
            : newLoc != rawBase.location;
        final patch = CoursePatch(
          id: existing?.id ?? overlay.generatePatchId('cp'),
          courseUid: it.courseUid,
          name: nameChanged ? newName : null,
          teacher: teacherChanged ? newTeacher : null,
          location: locationChanged ? newLoc : null,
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
      popped = true;
      nav.pop();
    } finally {
      if (!popped) _submitting = false;
    }
  }

  Future<void> _restore() async {
    if (_submitting) return;
    _submitting = true;
    var popped = false;
    try {
      final it = widget.item;
      final overlay = widget.model.scheduleOverlay;
      if (it.lessonPatchId != null) {
        await overlay.removeLessonPatch(it.lessonPatchId!);
      }
      if (it.coursePatchId != null) {
        await overlay.removeCoursePatch(it.courseUid);
      }
      if (!mounted) return;
      final nav = Navigator.of(context);
      showAppSnackBar(context, message: '已还原为教务原样', aboveDock: true);
      popped = true;
      nav.pop();
    } finally {
      if (!popped) _submitting = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final termStart = widget.model.scheduleState.termStart;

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
                      tone: conflicts.isEmpty
                          ? _SlotTone.idle
                          : _SlotTone.conflict,
                      text: conflicts.isEmpty
                          ? '该时段空闲'
                          : '将与「${conflicts.join('、')}」叠卡显示',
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
  final Map<int, List<({int day, String name})>> _occupiedByWeek =
      <int, List<({int day, String name})>>{};
  final Set<int> _occupiedWeeks = <int>{};
  final Set<int> _computedWeeks = <int>{};
  int _occupiedEpoch = 0;
  int _warmCursor = 1;
  bool _routeSettled = false;
  bool _warmSliceScheduled = false;
  bool _showConflictDetails = false;
  RouteSettledHandle? _settleHandle;

  /// 每帧分片预热周数上限与时间预算：避免落稳或切星期瞬间同步投影 20–52 个冷周。
  static const int _warmChunkWeeks = 4;
  static const int _warmBudgetMicros = 2000;

  bool get _isEditing => widget.initial != null;

  @override
  void initState() {
    super.initState();
    final init = widget.initial;
    final maxW = widget.model.scheduleState.maxWeek;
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
      _endPeriod = (start + 1).clamp(
        start,
        widget.model.scheduleState.gridSectionCount,
      );
      final curWeek = widget.prefillWeek ?? widget.model.scheduleState.week;
      _weeks = <int>{curWeek.clamp(1, maxW)};
      _nameCtrl = TextEditingController();
      _locationCtrl = TextEditingController();
      _teacherCtrl = TextEditingController();
      _noteCtrl = TextEditingController();
    }
    _displayMaxWeek = _weeks.fold(maxW, (m, w) => w > m ? w : m);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _settleHandle ??= scheduleAfterRouteSettled(
      context: context,
      isMounted: () => mounted,
      task: () {
        if (_routeSettled) return;
        _routeSettled = true;
        _scheduleWarmSlice();
      },
    );
  }

  @override
  void dispose() {
    _occupiedEpoch++;
    _settleHandle?.cancel();
    _slotRevision.dispose();
    _nameCtrl.dispose();
    _locationCtrl.dispose();
    _teacherCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  void _invalidateOccupiedCache() {
    _occupiedEpoch++;
    _occupiedByWeek.clear();
    _occupiedWeeks.clear();
    _computedWeeks.clear();
    _warmCursor = 1;
    if (_routeSettled && _days.isNotEmpty) {
      _scheduleWarmSlice();
    }
  }

  /// 计算单个周次在当前 `(_days, _startPeriod, _endPeriod)` 下的冲突命中，返回是否新增占用标记。
  bool _computeWeekOccupied(int week) {
    if (_computedWeeks.contains(week)) return false;
    _computedWeeks.add(week);
    if (_days.isEmpty) return false;
    final editId = widget.initial?.id;
    final hits = <({int day, String name})>[
      for (final other
          in widget.model.scheduleState.resolvedWeekFor(week).items)
        if ((editId == null || other.customCourseId != editId) &&
            _days.contains(other.day) &&
            !(other.endPeriod < _startPeriod || other.startPeriod > _endPeriod))
          (day: other.day, name: other.name),
    ];
    if (hits.isNotEmpty) {
      _occupiedByWeek[week] = hits;
      return _occupiedWeeks.add(week);
    }
    return false;
  }

  /// 仅同步确保当前已选 [_weeks] 完成计算（供冲突状态行即时反馈），未选周交给分帧切片。
  void _ensureSelectedWeeksComputed() {
    if (_days.isEmpty) return;
    for (final w in _weeks) {
      _computeWeekOccupied(w);
    }
  }

  /// 在帧尾以每帧 ≤ [_warmChunkWeeks] 周 / 2ms 预算渐进补全未选周次的占用黄点。
  void _scheduleWarmSlice() {
    if (!_routeSettled || _warmSliceScheduled || !mounted || _days.isEmpty) {
      return;
    }
    if (_warmCursor > _displayMaxWeek) return;
    _warmSliceScheduled = true;
    final epoch = _occupiedEpoch;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _warmSliceScheduled = false;
      if (!mounted || _days.isEmpty) return;
      if (epoch != _occupiedEpoch) {
        if (_routeSettled && _warmCursor <= _displayMaxWeek) {
          _scheduleWarmSlice();
        }
        return;
      }

      final sw = Stopwatch()..start();
      var computedInSlice = 0;
      var foundNewOccupied = false;

      while (_warmCursor <= _displayMaxWeek) {
        final w = _warmCursor++;
        if (_computedWeeks.contains(w)) continue;
        if (_computeWeekOccupied(w)) {
          foundNewOccupied = true;
        }
        computedInSlice++;
        if (computedInSlice >= _warmChunkWeeks ||
            sw.elapsedMicroseconds >= _warmBudgetMicros) {
          break;
        }
      }

      if (foundNewOccupied) {
        _slotRevision.value++;
      }
      if (_warmCursor <= _displayMaxWeek) {
        _scheduleWarmSlice();
      }
    });
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  Future<void> _pickPeriod() async {
    final picked = await showPeriodRangeWheel(
      context,
      startPeriod: _startPeriod,
      endPeriod: _endPeriod,
      maxSection: widget.model.scheduleState.gridSectionCount,
    );
    if (picked == null || !mounted) return;
    _startPeriod = picked.start;
    _endPeriod = picked.end;
    _invalidateOccupiedCache();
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
    _invalidateOccupiedCache();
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
    if (_warmCursor > _displayMaxWeek) {
      _warmCursor = _displayMaxWeek;
    }
    _scheduleWarmSlice();
    _slotRevision.value++;
  }

  ({String text, _SlotTone tone, bool hasConflict, List<String> details})
  _buildConflictFeedback() {
    _ensureSelectedWeeksComputed();
    if (_days.isEmpty || _weeks.isEmpty) {
      return (
        text: _days.isEmpty && _weeks.isEmpty
            ? '请选择上课星期与周次'
            : (_days.isEmpty ? '请选择上课星期' : '请选择上课周次'),
        tone: _SlotTone.hint,
        hasConflict: false,
        details: const <String>[],
      );
    }
    final conflictWeeks = <int>[];
    final names = <String>{};
    final grouped = _showConflictDetails ? <(int, String), List<int>>{} : null;
    for (final w in _weeks.toList()..sort()) {
      final hits = _occupiedByWeek[w];
      if (hits == null) continue;
      conflictWeeks.add(w);
      for (final hit in hits) {
        names.add(hit.name);
        if (grouped != null) {
          final list = grouped[(hit.day, hit.name)] ??= <int>[];
          if (list.isEmpty || list.last != w) list.add(w);
        }
      }
    }
    if (conflictWeeks.isEmpty) {
      return (
        text: _weeks.length == 1
            ? '第${_weeks.first}周该时段空闲'
            : '所选${_weeks.length}周均空闲',
        tone: _SlotTone.idle,
        hasConflict: false,
        details: const <String>[],
      );
    }
    final details = <String>[];
    if (grouped != null) {
      final entries = grouped.entries.toList()
        ..sort((a, b) {
          final d = a.key.$1.compareTo(b.key.$1);
          if (d != 0) return d;
          final w = a.value.first.compareTo(b.value.first);
          return w != 0 ? w : a.key.$2.compareTo(b.key.$2);
        });
      final showDay = _days.length > 1;
      for (final e in entries) {
        details.add(
          showDay
              ? '周${kDayLabels[e.key.$1 - 1]} · ${compressWeeks(e.value)} · ${e.key.$2}'
              : '${compressWeeks(e.value)} · ${e.key.$2}',
        );
      }
    }
    return (
      text: _formatMultiWeekConflict(
        selectedCount: _weeks.length,
        conflictWeeks: conflictWeeks,
        courseNames: names.toList(),
      ),
      tone: _SlotTone.conflict,
      hasConflict: true,
      details: details,
    );
  }

  bool _submitting = false;

  Future<void> _save() async {
    if (_submitting) return;
    final name = _nameCtrl.text.trim();
    if (name.isEmpty || _weeks.isEmpty || _days.isEmpty) return;
    _submitting = true;
    var popped = false;
    try {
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
      await widget.model.scheduleOverlay.removeCustomCourse(widget.initial!.id);
      if (!mounted) return;
      final nav = Navigator.of(context);
      showAppSnackBar(
        context,
        message: '已删除「${widget.initial!.name}」',
        aboveDock: true,
        action: SnackBarAction(
          label: '撤销',
          onPressed: () => widget.model.scheduleOverlay.undoLastChange(),
        ),
      );
      popped = true;
      nav.pop();
    } finally {
      if (!popped) _submitting = false;
    }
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
              final feedback = _buildConflictFeedback();
              final expanded = _showConflictDetails && feedback.hasConflict;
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
                  _ConflictStatusLine(
                    tone: feedback.tone,
                    text: feedback.text,
                    detailLines: feedback.details,
                    expanded: expanded,
                    onToggleExpanded: feedback.hasConflict
                        ? () {
                            _showConflictDetails = !expanded;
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
                        onTap: () =>
                            _setWeeks(<int>{widget.model.scheduleState.week}),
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
                onDestructive: _delete,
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

/// 通用两段胶囊切换器（供课程编辑、放假/调课、外观与他学期课表复用）。
///
/// 传入 [progress]（`0.0` 左段 .. `1.0` 右段）时，白色选中滑块与文字着色直接绑定外部单一运动源
/// 实现 1:1 帧同步；配合 [onDragStart]/[onDragProgress]/[onDragEnd] 可按手指绝对水平位置
/// 实时跟手拖动滑块。
class SchedulePillSwitch extends StatelessWidget {
  const SchedulePillSwitch({
    super.key,
    required this.leftLabel,
    required this.rightLabel,
    this.leftIcon,
    this.rightIcon,
    required this.isRightSelected,
    required this.onChanged,
    this.progress,
    this.onDragStart,
    this.onDragProgress,
    this.onDragEnd,
  });

  final String leftLabel;
  final String rightLabel;
  final IconData? leftIcon;
  final IconData? rightIcon;
  final bool isRightSelected;
  final ValueChanged<bool> onChanged;
  final ValueListenable<double>? progress;
  final VoidCallback? onDragStart;
  final ValueChanged<double>? onDragProgress;
  final ValueChanged<double>? onDragEnd;

  static const Duration _kSlideDuration = Duration(milliseconds: 200);
  static const Curve _kSlideCurve = Cubic(0.25, 0.78, 0.35, 1.0);
  static const TextHeightBehavior _kPillTextHeightBehavior = TextHeightBehavior(
    applyHeightToFirstAscent: false,
    applyHeightToLastDescent: false,
  );

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final externalProgress = progress;

    Widget buildTab({
      required String label,
      required IconData? icon,
      required double activeFactor,
      required VoidCallback tap,
    }) {
      final t = activeFactor.clamp(0.0, 1.0);
      final fg =
          Color.lerp(scheme.onSurfaceVariant, scheme.primary, t) ??
          scheme.onSurfaceVariant;
      final selected = t >= 0.5;
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: tap,
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: icon == null ? 12 : 14,
            vertical: icon == null ? 5 : 7,
          ),
          child: Center(
            widthFactor: 1.0,
            heightFactor: 1.0,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: <Widget>[
                if (icon != null) ...<Widget>[
                  Icon(icon, size: 16, color: fg),
                  const SizedBox(width: 5),
                ],
                Text(
                  label,
                  maxLines: 1,
                  textHeightBehavior: _kPillTextHeightBehavior,
                  style: TextStyle(
                    fontSize: icon == null ? 12 : 13,
                    height: 1.15,
                    leadingDistribution: TextLeadingDistribution.even,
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

    final isDark = scheme.brightness == Brightness.dark;
    final Widget thumb = FractionallySizedBox(
      widthFactor: 0.5,
      heightFactor: 1.0,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: isDark
              ? scheme.surfaceContainerHigh
              : scheme.surfaceContainerLowest,
          borderRadius: BorderRadius.circular(AppRadius.pill),
          border: Border.all(
            color: scheme.outlineVariant.withValues(
              alpha: isDark ? 0.65 : 0.45,
            ),
            width: 0.5,
          ),
        ),
      ),
    );

    Widget buildInner(double? p) {
      final leftActive = p == null ? (isRightSelected ? 0.0 : 1.0) : (1.0 - p);
      final rightActive = p ?? (isRightSelected ? 1.0 : 0.0);
      return Stack(
        children: <Widget>[
          Positioned.fill(
            child: IgnorePointer(
              child: p != null
                  ? Align(
                      alignment: Alignment(p.clamp(0.0, 1.0) * 2.0 - 1.0, 0.0),
                      child: thumb,
                    )
                  : AnimatedAlign(
                      duration: _kSlideDuration,
                      curve: _kSlideCurve,
                      alignment: isRightSelected
                          ? Alignment.centerRight
                          : Alignment.centerLeft,
                      child: thumb,
                    ),
            ),
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Expanded(
                child: buildTab(
                  label: leftLabel,
                  icon: leftIcon,
                  activeFactor: leftActive,
                  tap: () => onChanged(false),
                ),
              ),
              Expanded(
                child: buildTab(
                  label: rightLabel,
                  icon: rightIcon,
                  activeFactor: rightActive,
                  tap: () => onChanged(true),
                ),
              ),
            ],
          ),
        ],
      );
    }

    final Widget stack = externalProgress != null
        ? AnimatedBuilder(
            animation: externalProgress,
            builder: (context, _) => buildInner(externalProgress.value),
          )
        : buildInner(null);

    final Widget basePill = Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: isDark
            ? scheme.surface.withValues(alpha: 0.90)
            : scheme.surfaceContainerHigh.withValues(alpha: 0.68),
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
      child: IntrinsicWidth(child: stack),
    );

    if (onDragProgress == null) {
      return basePill;
    }

    return Builder(
      builder: (pillContext) {
        double resolveHalfWidth() {
          final ro = pillContext.findRenderObject();
          if (ro is RenderBox && ro.hasSize && ro.size.width > 12) {
            return (ro.size.width - 6) / 2;
          }
          return 64.0;
        }

        double progressForLocalX(double localX) {
          final halfW = resolveHalfWidth();
          return ((localX - 3.0 - halfW * 0.5) / halfW).clamp(0.0, 1.0);
        }

        return GestureDetector(
          behavior: HitTestBehavior.translucent,
          dragStartBehavior: DragStartBehavior.down,
          onHorizontalDragStart: (details) {
            onDragStart?.call();
            onDragProgress?.call(progressForLocalX(details.localPosition.dx));
          },
          onHorizontalDragUpdate: (details) =>
              onDragProgress?.call(progressForLocalX(details.localPosition.dx)),
          onHorizontalDragEnd: (details) => onDragEnd?.call(
            details.velocity.pixelsPerSecond.dx / resolveHalfWidth(),
          ),
          onHorizontalDragCancel: () => onDragEnd?.call(0.0),
          child: basePill,
        );
      },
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
  static const double _minHeight = 36.0;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final scaledFont = MediaQuery.textScalerOf(context).scale(13.0);
    final cellHeight = math.max(
      _minHeight,
      (scaledFont * 1.45 + 12.0).ceilToDouble(),
    );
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
                child: Semantics(
                  container: true,
                  button: true,
                  selected: selectedDays.contains(d),
                  label: '周${kDayLabels[d - 1]}',
                  onTap: () => onToggleDay(d),
                  child: ExcludeSemantics(
                    child: DecoratedBox(
                      decoration: selectedDays.contains(d)
                          ? selectedDec
                          : normalDec,
                      child: SizedBox(
                        height: cellHeight,
                        child: Center(
                          child: Text(
                            kDayLabels[d - 1],
                            maxLines: 1,
                            softWrap: false,
                            style: selectedDays.contains(d)
                                ? selectedStyle
                                : normalStyle,
                          ),
                        ),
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
  static const double _minCellHeight = 32.0;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final colors = AppColors.of(context);
    final scaledFont = MediaQuery.textScalerOf(context).scale(12.0);
    final cellHeight = math.max(
      _minCellHeight,
      (scaledFont * 1.45 + 12.0).ceilToDouble(),
    );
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
      if (index >= total) return SizedBox(height: cellHeight);
      if (index == displayMaxWeek) {
        return Semantics(
          container: true,
          button: true,
          label: '增加一周至第${displayMaxWeek + 1}周',
          onTap: onExpandWeek,
          child: ExcludeSemantics(
            child: DecoratedBox(
              decoration: accentDec,
              child: SizedBox(
                height: cellHeight,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  child: Center(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        '+1周',
                        maxLines: 1,
                        softWrap: false,
                        style: accentStyle,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      }
      final w = index + 1;
      final selected = selectedWeeks.contains(w);
      final occupied = occupiedWeeks.contains(w);
      final label = Center(
        child: Text(
          '$w',
          maxLines: 1,
          softWrap: false,
          style: selected ? selectedStyle : normalStyle,
        ),
      );
      return Semantics(
        container: true,
        button: true,
        selected: selected,
        label: occupied ? '第$w周，该时段有课' : '第$w周',
        onTap: () => onToggleWeek(w),
        child: ExcludeSemantics(
          child: DecoratedBox(
            decoration: selected ? selectedDec : normalDec,
            child: SizedBox(
              height: cellHeight,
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
          ),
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
          final stepY = cellHeight + _gap;
          final col = (details.localPosition.dx / stepX).floor();
          final row = (details.localPosition.dy / stepY).floor();
          if (col < 0 || col >= _columns || row < 0 || row >= rows) return;
          final localX = details.localPosition.dx - col * stepX;
          final localY = details.localPosition.dy - row * stepY;
          if (localX > cellWidth || localY > cellHeight) return;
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

enum _SlotTone { hint, idle, conflict }

String _clipName(String s, int max) =>
    s.runes.length <= max ? s : '${String.fromCharCodes(s.runes.take(max))}…';

String _formatMultiWeekConflict({
  required int selectedCount,
  required List<int> conflictWeeks,
  required List<String> courseNames,
}) {
  final n = conflictWeeks.length;
  final single = courseNames.length == 1;
  final first = _clipName(courseNames.first, single ? 8 : 6);
  if (n == 1) {
    final w = conflictWeeks.first;
    return single
        ? '第$w周与「$first」叠卡'
        : '第$w周与「$first」等${courseNames.length}门叠卡';
  }
  final prefix = n == selectedCount ? '所选$n周均' : '共$n周';
  return single
      ? '$prefix与「$first」叠卡'
      : '$prefix有冲突（$first等${courseNames.length}门）';
}

class _ConflictStatusLine extends StatelessWidget {
  const _ConflictStatusLine({
    required this.tone,
    required this.text,
    this.detailLines = const <String>[],
    this.expanded = false,
    this.onToggleExpanded,
  });

  final _SlotTone tone;
  final String text;
  final List<String> detailLines;
  final bool expanded;
  final VoidCallback? onToggleExpanded;

  static const int _maxVisibleDetails = 6;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = AppColors.of(context);
    final (icon, color) = switch (tone) {
      _SlotTone.hint => (Icons.info_outline_rounded, theme.hintColor),
      _SlotTone.idle => (Icons.check_circle_outline_rounded, colors.success),
      _SlotTone.conflict => (Icons.layers_outlined, colors.warning),
    };
    final style = theme.textTheme.bodySmall?.copyWith(color: color);

    Widget header = Row(
      children: <Widget>[
        Icon(icon, size: 14, color: color),
        const SizedBox(width: 5),
        Expanded(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: style,
          ),
        ),
        if (onToggleExpanded != null) ...<Widget>[
          const SizedBox(width: 6),
          Text(
            expanded ? '收起' : '明细',
            style: style?.copyWith(fontWeight: FontWeight.w500),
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
    if (onToggleExpanded != null) {
      header = MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onToggleExpanded,
          child: header,
        ),
      );
    }
    if (!expanded || detailLines.isEmpty) return header;

    final visible = detailLines.take(_maxVisibleDetails).toList();
    final remaining = detailLines.length - visible.length;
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
                    visible[i],
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: style,
                  ),
                ],
                if (remaining > 0) ...<Widget>[
                  const SizedBox(height: 4),
                  Text(
                    '另有 $remaining 项冲突…',
                    style: style?.copyWith(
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

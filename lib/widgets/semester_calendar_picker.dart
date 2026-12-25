/// 带学期周次与有课圆点的月历日期选择抽屉。
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../src/schedule_engine/projection_engine.dart' show maxExtendedWeekCap;
import '../src/term_calendar.dart';
import '../theme/app_theme.dart';
import 'app_bottom_sheet.dart';
import 'course_detail_sheet.dart' show kDayLabels;
import 'tactile_button.dart';

/// 弹出学期月历选择某一天；取消返回 `null`。
///
/// [hasCourseOnDate] 返回该日期是否有课，用于画底部极小有课圆点。
/// [restrictToTermWeeks] 为 `true` 时，开学前及超出第 `maxExtendedWeekCap` 周的日期灰显且不可点击。
Future<DateTime?> showSemesterDatePicker(
  BuildContext context, {
  required DateTime initialDate,
  required DateTime termStart,
  required bool Function(DateTime date) hasCourseOnDate,
  String title = '选择日期',
  bool restrictToTermWeeks = false,
}) => showAppModalBottomSheet<DateTime>(
  context: context,
  builder: (_) => _SemesterDatePickerSheet(
    initialDate: dayOnly(initialDate),
    termStart: termStart,
    hasCourseOnDate: hasCourseOnDate,
    title: title,
    restrictToTermWeeks: restrictToTermWeeks,
  ),
);

class _SemesterDatePickerSheet extends StatefulWidget {
  const _SemesterDatePickerSheet({
    required this.initialDate,
    required this.termStart,
    required this.hasCourseOnDate,
    required this.title,
    required this.restrictToTermWeeks,
  });

  final DateTime initialDate;
  final DateTime termStart;
  final bool Function(DateTime date) hasCourseOnDate;
  final String title;
  final bool restrictToTermWeeks;

  @override
  State<_SemesterDatePickerSheet> createState() =>
      _SemesterDatePickerSheetState();
}

class _SemesterDatePickerSheetState extends State<_SemesterDatePickerSheet> {
  late int _year;
  late int _month;
  late List<List<DateTime?>> _rows;
  late List<int> _rowWeeks;
  late Set<int> _courseDays;

  @override
  void initState() {
    super.initState();
    _year = widget.initialDate.year;
    _month = widget.initialDate.month;
    _rebuildMonthCache();
  }

  @override
  void didUpdateWidget(covariant _SemesterDatePickerSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.termStart != widget.termStart ||
        oldWidget.hasCourseOnDate != widget.hasCourseOnDate) {
      _rebuildMonthCache();
    }
  }

  void _shiftMonth(int delta) {
    final next = DateTime(_year, _month + delta, 1);
    setState(() {
      _year = next.year;
      _month = next.month;
      _rebuildMonthCache();
    });
  }

  void _rebuildMonthCache() {
    final firstDay = DateTime(_year, _month, 1);
    final daysInMonth = DateTime(_year, _month + 1, 0).day;
    final leadingEmpty = firstDay.weekday - DateTime.monday;
    final rows = <List<DateTime?>>[];
    final courseDays = <int>{};
    var row = List<DateTime?>.filled(7, null);
    var col = leadingEmpty;
    for (var day = 1; day <= daysInMonth; day++) {
      final date = DateTime(_year, _month, day);
      row[col] = date;
      if (widget.hasCourseOnDate(date)) {
        courseDays.add(day);
      }
      col++;
      if (col == 7) {
        rows.add(row);
        row = List<DateTime?>.filled(7, null);
        col = 0;
      }
    }
    if (col > 0) rows.add(row);
    _rows = rows;
    _courseDays = courseDays;
    _rowWeeks = <int>[for (final r in rows) _weekNumForRow(r)];
  }

  int _weekNumForRow(List<DateTime?> row) {
    final first = row.firstWhere((d) => d != null, orElse: () => null);
    if (first == null) return 0;
    return strictWeekOf(widget.termStart, first, maxWeek: maxExtendedWeekCap) ??
        0;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final today = dayOnly(DateTime.now());

    return ScrollableBottomSheetFrame(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              Text(widget.title, style: theme.textTheme.titleMedium),
              const Spacer(),
              TactileIconButton(
                icon: const Icon(Icons.chevron_left_rounded),
                size: 32,
                iconSize: 20,
                tooltip: '上个月',
                onPressed: () => _shiftMonth(-1),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Text(
                  '$_year 年 $_month 月',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              TactileIconButton(
                icon: const Icon(Icons.chevron_right_rounded),
                size: 32,
                iconSize: 20,
                tooltip: '下个月',
                onPressed: () => _shiftMonth(1),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: <Widget>[
              const SizedBox(width: 46),
              for (final label in kDayLabels)
                Expanded(
                  child: Center(
                    child: Text(
                      label,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.hintColor,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          RepaintBoundary(
            child: _CalendarMonthGrid(
              rows: _rows,
              rowWeeks: _rowWeeks,
              courseDays: _courseDays,
              initialDate: widget.initialDate,
              today: today,
              scheme: scheme,
              hintColor: theme.hintColor,
              labelSmall: theme.textTheme.labelSmall,
              restrictToTermWeeks: widget.restrictToTermWeeks,
              onSelectDate: (date) => Navigator.of(context).pop(date),
            ),
          ),
        ],
      ),
    );
  }
}

/// 整月日期网格：共享 1 个手势识别器、1 个 MouseRegion 与预构建样式，
/// 消除 35~42 个日期格各自创建 InkWell / BoxDecoration 的首帧开销。
class _CalendarMonthGrid extends StatelessWidget {
  const _CalendarMonthGrid({
    required this.rows,
    required this.rowWeeks,
    required this.courseDays,
    required this.initialDate,
    required this.today,
    required this.scheme,
    required this.hintColor,
    required this.labelSmall,
    required this.restrictToTermWeeks,
    required this.onSelectDate,
  });

  final List<List<DateTime?>> rows;
  final List<int> rowWeeks;
  final Set<int> courseDays;
  final DateTime initialDate;
  final DateTime today;
  final ColorScheme scheme;
  final Color hintColor;
  final TextStyle? labelSmall;
  final bool restrictToTermWeeks;
  final ValueChanged<DateTime> onSelectDate;

  static const double _weekColWidth = 46.0;
  static const double _minCellHeight = 40.0;
  static const double _rowBottomGap = 4.0;
  static const int _columns = 7;
  static const int _fixedRowCount = 6;

  @override
  Widget build(BuildContext context) {
    final scaledDayFont = MediaQuery.textScalerOf(context).scale(13.0);
    final cellHeight = math.max(
      _minCellHeight,
      (scaledDayFont * 1.35 + 16.0).ceilToDouble(),
    );
    final radius = BorderRadius.circular(AppRadius.small);
    final selectedDec = BoxDecoration(
      color: scheme.primary,
      borderRadius: radius,
    );
    final todayDec = BoxDecoration(
      color: scheme.primary.withValues(alpha: 0.14),
      borderRadius: radius,
    );
    final selectedText = TextStyle(
      fontSize: 13,
      fontWeight: FontWeight.w600,
      color: scheme.onPrimary,
    );
    final todayText = TextStyle(
      fontSize: 13,
      fontWeight: FontWeight.w600,
      color: scheme.primary,
    );
    final normalText = TextStyle(
      fontSize: 13,
      fontWeight: FontWeight.w400,
      color: scheme.onSurface,
    );
    final disabledText = TextStyle(
      fontSize: 13,
      fontWeight: FontWeight.w400,
      color: scheme.onSurface.withValues(alpha: 0.30),
    );
    final dotSelected = BoxDecoration(
      shape: BoxShape.circle,
      color: scheme.onPrimary,
    );
    final dotNormal = BoxDecoration(
      shape: BoxShape.circle,
      color: scheme.primary,
    );
    final weekLabelStyle = labelSmall?.copyWith(
      color: hintColor,
      fontSize: 10.5,
    );

    Widget buildDayCell(DateTime date, {required bool disabled}) {
      final selected = !disabled && date == initialDate;
      final isToday = !disabled && date == today;
      final hasCourse = !disabled && courseDays.contains(date.day);
      final content = SizedBox(
        height: cellHeight,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            Text(
              '${date.day}',
              maxLines: 1,
              softWrap: false,
              style: disabled
                  ? disabledText
                  : (selected
                        ? selectedText
                        : (isToday ? todayText : normalText)),
            ),
            const SizedBox(height: 2),
            if (hasCourse)
              DecoratedBox(
                decoration: selected ? dotSelected : dotNormal,
                child: const SizedBox(width: 4, height: 4),
              )
            else
              const SizedBox(width: 4, height: 4),
          ],
        ),
      );
      final visual = (selected || isToday)
          ? DecoratedBox(
              decoration: selected ? selectedDec : todayDec,
              child: content,
            )
          : content;
      return Semantics(
        container: true,
        button: !disabled,
        enabled: !disabled,
        selected: selected,
        label:
            '${date.month}月${date.day}日 周${kDayLabels[date.weekday - 1]}'
            '${hasCourse ? '，有课' : ''}'
            '${disabled ? '，不在本学期可选范围内' : ''}',
        onTap: disabled ? null : () => onSelectDate(date),
        child: ExcludeSemantics(child: visual),
      );
    }

    final rowStride = cellHeight + _rowBottomGap;
    return SizedBox(
      height: _fixedRowCount * rowStride,
      child: Align(
        alignment: Alignment.topCenter,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (details) {
              final box = context.findRenderObject() as RenderBox?;
              final gridWidth = (box?.size.width ?? 0) - _weekColWidth;
              final cellWidth = gridWidth / _columns;
              if (cellWidth <= 0) return;
              final dx = details.localPosition.dx - _weekColWidth;
              if (dx < 0) return;
              final col = (dx / cellWidth).floor();
              final rowIdx = (details.localPosition.dy / rowStride).floor();
              if (col < 0 ||
                  col >= _columns ||
                  rowIdx < 0 ||
                  rowIdx >= rows.length) {
                return;
              }
              final localY = details.localPosition.dy - rowIdx * rowStride;
              if (localY > cellHeight) return;
              final picked = rows[rowIdx][col];
              if (picked != null &&
                  !(restrictToTermWeeks && rowWeeks[rowIdx] == 0)) {
                onSelectDate(picked);
              }
            },
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                for (var r = 0; r < rows.length; r++)
                  Padding(
                    padding: const EdgeInsets.only(bottom: _rowBottomGap),
                    child: Row(
                      children: <Widget>[
                        SizedBox(
                          width: _weekColWidth,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              rowWeeks[r] > 0 ? '第${rowWeeks[r]}周' : '',
                              textAlign: TextAlign.center,
                              maxLines: 1,
                              style: weekLabelStyle,
                            ),
                          ),
                        ),
                        for (final date in rows[r])
                          Expanded(
                            child: date == null
                                ? SizedBox(height: cellHeight)
                                : buildDayCell(
                                    date,
                                    disabled:
                                        restrictToTermWeeks && rowWeeks[r] == 0,
                                  ),
                          ),
                      ],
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

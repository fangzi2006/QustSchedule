/// 带学期周次与有课圆点的月历日期选择抽屉。
library;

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
Future<DateTime?> showSemesterDatePicker(
  BuildContext context, {
  required DateTime initialDate,
  required DateTime termStart,
  required int maxWeek,
  required bool Function(DateTime date) hasCourseOnDate,
  String title = '选择日期',
}) => showAppModalBottomSheet<DateTime>(
  context: context,
  builder: (_) => _SemesterDatePickerSheet(
    initialDate: dayOnly(initialDate),
    termStart: termStart,
    maxWeek: maxWeek,
    hasCourseOnDate: hasCourseOnDate,
    title: title,
  ),
);

class _SemesterDatePickerSheet extends StatefulWidget {
  const _SemesterDatePickerSheet({
    required this.initialDate,
    required this.termStart,
    required this.maxWeek,
    required this.hasCourseOnDate,
    required this.title,
  });

  final DateTime initialDate;
  final DateTime termStart;
  final int maxWeek;
  final bool Function(DateTime date) hasCourseOnDate;
  final String title;

  @override
  State<_SemesterDatePickerSheet> createState() =>
      _SemesterDatePickerSheetState();
}

class _SemesterDatePickerSheetState extends State<_SemesterDatePickerSheet> {
  late int _year;
  late int _month;

  @override
  void initState() {
    super.initState();
    _year = widget.initialDate.year;
    _month = widget.initialDate.month;
  }

  void _shiftMonth(int delta) {
    final next = DateTime(_year, _month + delta, 1);
    setState(() {
      _year = next.year;
      _month = next.month;
    });
  }

  List<List<DateTime?>> _buildWeeks() {
    final firstDay = DateTime(_year, _month, 1);
    final daysInMonth = DateTime(_year, _month + 1, 0).day;
    final leadingEmpty = firstDay.weekday - DateTime.monday;
    final rows = <List<DateTime?>>[];
    var row = List<DateTime?>.filled(7, null);
    var col = leadingEmpty;
    for (var day = 1; day <= daysInMonth; day++) {
      row[col] = DateTime(_year, _month, day);
      col++;
      if (col == 7) {
        rows.add(row);
        row = List<DateTime?>.filled(7, null);
        col = 0;
      }
    }
    if (col > 0) rows.add(row);
    return rows;
  }

  int _weekNumForRow(List<DateTime?> row) {
    final first = row.firstWhere((d) => d != null, orElse: () => null);
    if (first == null) return 0;
    final termMon = mondayOf(widget.termStart);
    final diff = DateTime.utc(
      first.year,
      first.month,
      first.day,
    ).difference(DateTime.utc(termMon.year, termMon.month, termMon.day)).inDays;
    if (diff < 0) return 0;
    final w = diff ~/ 7 + 1;
    return w <= maxExtendedWeekCap ? w : 0;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final today = dayOnly(DateTime.now());
    final rows = _buildWeeks();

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
          for (final row in rows)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Row(
                children: <Widget>[
                  SizedBox(
                    width: 46,
                    child: Builder(
                      builder: (_) {
                        final w = _weekNumForRow(row);
                        return Text(
                          w > 0 ? '第$w周' : '',
                          textAlign: TextAlign.center,
                          maxLines: 1,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.hintColor,
                            fontSize: 10.5,
                          ),
                        );
                      },
                    ),
                  ),
                  for (final date in row)
                    Expanded(
                      child: date == null
                          ? const SizedBox(height: 40)
                          : _DayCell(
                              date: date,
                              selected: date == widget.initialDate,
                              isToday: date == today,
                              hasCourse: widget.hasCourseOnDate(date),
                              scheme: scheme,
                              onTap: () => Navigator.of(context).pop(date),
                            ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _DayCell extends StatelessWidget {
  const _DayCell({
    required this.date,
    required this.selected,
    required this.isToday,
    required this.hasCourse,
    required this.scheme,
    required this.onTap,
  });

  final DateTime date;
  final bool selected;
  final bool isToday;
  final bool hasCourse;
  final ColorScheme scheme;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final bg = selected
        ? scheme.primary
        : isToday
        ? scheme.primary.withValues(alpha: 0.14)
        : Colors.transparent;
    final fg = selected
        ? scheme.onPrimary
        : isToday
        ? scheme.primary
        : scheme.onSurface;
    return InkWell(
      borderRadius: BorderRadius.circular(AppRadius.small),
      onTap: onTap,
      child: Container(
        height: 40,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(AppRadius.small),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            Text(
              '${date.day}',
              style: TextStyle(
                fontSize: 13,
                fontWeight: selected || isToday
                    ? FontWeight.w600
                    : FontWeight.w400,
                color: fg,
              ),
            ),
            const SizedBox(height: 2),
            Container(
              width: 4,
              height: 4,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: hasCourse
                    ? (selected ? scheme.onPrimary : scheme.primary)
                    : Colors.transparent,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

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
          RepaintBoundary(
            child: _CalendarMonthGrid(
              rows: rows,
              initialDate: widget.initialDate,
              today: today,
              scheme: scheme,
              hintColor: theme.hintColor,
              labelSmall: theme.textTheme.labelSmall,
              weekNumForRow: _weekNumForRow,
              hasCourseOnDate: widget.hasCourseOnDate,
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
    required this.initialDate,
    required this.today,
    required this.scheme,
    required this.hintColor,
    required this.labelSmall,
    required this.weekNumForRow,
    required this.hasCourseOnDate,
    required this.onSelectDate,
  });

  final List<List<DateTime?>> rows;
  final DateTime initialDate;
  final DateTime today;
  final ColorScheme scheme;
  final Color hintColor;
  final TextStyle? labelSmall;
  final int Function(List<DateTime?> row) weekNumForRow;
  final bool Function(DateTime date) hasCourseOnDate;
  final ValueChanged<DateTime> onSelectDate;

  static const double _weekColWidth = 46.0;
  static const double _cellHeight = 40.0;
  static const double _rowBottomGap = 4.0;
  static const int _columns = 7;

  @override
  Widget build(BuildContext context) {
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

    Widget buildDayCell(DateTime date) {
      final selected = date == initialDate;
      final isToday = date == today;
      final hasCourse = hasCourseOnDate(date);
      final content = SizedBox(
        height: _cellHeight,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            Text(
              '${date.day}',
              style: selected
                  ? selectedText
                  : (isToday ? todayText : normalText),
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
      if (selected || isToday) {
        return DecoratedBox(
          decoration: selected ? selectedDec : todayDec,
          child: content,
        );
      }
      return content;
    }

    const rowStride = _cellHeight + _rowBottomGap;
    return MouseRegion(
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
          if (localY > _cellHeight) return;
          final picked = rows[rowIdx][col];
          if (picked != null) {
            onSelectDate(picked);
          }
        },
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            for (final row in rows)
              Padding(
                padding: const EdgeInsets.only(bottom: _rowBottomGap),
                child: Row(
                  children: <Widget>[
                    SizedBox(
                      width: _weekColWidth,
                      child: Text(
                        () {
                          final w = weekNumForRow(row);
                          return w > 0 ? '第$w周' : '';
                        }(),
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        style: weekLabelStyle,
                      ),
                    ),
                    for (final date in row)
                      Expanded(
                        child: date == null
                            ? const SizedBox(height: _cellHeight)
                            : buildDayCell(date),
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

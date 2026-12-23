/// 周课表与「其他学期课表」共享的网格几何、时间轴、画笔与实践/其他备注组件。
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:zf_academic/zf_academic.dart';

import '../src/schedule_engine/projection_engine.dart';
import '../theme/app_theme.dart';

/// 左侧时间列固定宽度：刚好容纳 `08:00` 5 字符，并配合 FittedBox 防止大字号折行。
const double kScheduleTimeColumnWidth = 34;

/// 计算「自动铺满一屏」模式下的单节行高：按净空均分并向下取整，极端矮屏保底 [minHeight]。
double computeAutoFitScheduleRowHeight(
  double clearHeight,
  int rows, {
  required double minHeight,
}) {
  if (rows <= 0 || !clearHeight.isFinite || clearHeight <= 0) {
    return minHeight;
  }
  return math.max(minHeight, (clearHeight / rows).floorToDouble());
}

/// 将投影后的 [ResolvedCourseItem] 转换为供 [CourseBlock] 渲染的 [ScheduleEntry]。
ScheduleEntry scheduleBlockEntryFromResolved(ResolvedCourseItem item) =>
    ScheduleEntry(
      id: item.instanceId,
      name: item.name,
      teacher: item.teacher.isEmpty ? null : item.teacher,
      location: item.location.isEmpty ? null : item.location,
      day: item.day,
      startPeriod: item.startPeriod,
      endPeriod: item.endPeriod,
      weeks: item.originalWeeks,
      details: item.details,
      courseCode: item.courseCode.isEmpty ? null : item.courseCode,
      examMethod: item.examMethod.isEmpty ? null : item.examMethod,
      courseNature: item.courseNature.isEmpty ? null : item.courseNature,
    );

/// 单周可见卡片排布结果（供主周课表、邻周预热与其他学期周课表共享）。
class WeekBlockPlacement {
  const WeekBlockPlacement({
    required this.cluster,
    required this.item,
    required this.day,
    required this.top,
    required this.outerHeight,
    required this.tuckTop,
    required this.tuckBottom,
    required this.coveredBelow,
    required this.overlapAtBottom,
    required this.hasSyncConflict,
    required this.isCoveredByAbove,
  });

  final OverlapCluster cluster;
  final ResolvedCourseItem item;
  final int day;
  final double top;
  final double outerHeight;
  final double tuckTop;
  final double tuckBottom;
  final List<ResolvedCourseItem> coveredBelow;
  final bool overlapAtBottom;
  final bool hasSyncConflict;
  final bool isCoveredByAbove;
}

/// 找出升序 [periods] 中最长的连续节次区间 `(start, end)`。
(int, int) _largestContiguousSpan(List<int> periods) {
  var bestStart = periods.first;
  var bestEnd = periods.first;
  var curStart = periods.first;
  var curEnd = periods.first;
  for (var i = 1; i < periods.length; i++) {
    final p = periods[i];
    if (p == curEnd + 1) {
      curEnd = p;
    } else {
      if (curEnd - curStart > bestEnd - bestStart) {
        bestStart = curStart;
        bestEnd = curEnd;
      }
      curStart = p;
      curEnd = p;
    }
  }
  if (curEnd - curStart > bestEnd - bestStart) {
    bestStart = curStart;
    bestEnd = curEnd;
  }
  return (bestStart, bestEnd);
}

/// 单周可见卡片几何求解器：处理链式交错提层、部分遮挡探入与叠卡标记。
List<WeekBlockPlacement> computeWeekBlockPlacements(
  ResolvedWeekView resolved, {
  required int rows,
  required double rowHeight,
}) {
  final placements = <WeekBlockPlacement>[];
  for (var day = 1; day <= 7; day++) {
    final clusters = resolved.clustersByDay[day];
    if (clusters == null) continue;
    for (final cluster in clusters) {
      final List<ResolvedCourseItem> ordered;
      if (cluster.items.length == 1) {
        ordered = cluster.items;
      } else {
        final topLayer = <ResolvedCourseItem>[cluster.pinnedItem];
        final lowerLayer = <ResolvedCourseItem>[];
        for (final item in cluster.items) {
          if (item.instanceId == cluster.pinnedItem.instanceId) continue;
          final hitsTop = topLayer.any(
            (t) =>
                item.startPeriod <= t.endPeriod &&
                item.endPeriod >= t.startPeriod,
          );
          if (!hitsTop) {
            topLayer.add(item);
          } else {
            lowerLayer.add(item);
          }
        }
        ordered = <ResolvedCourseItem>[...lowerLayer.reversed, ...topLayer];
      }

      for (var z = 0; z < ordered.length; z++) {
        final item = ordered[z];
        final start = item.startPeriod < 1 ? 1 : item.startPeriod;
        if (start > rows) continue;
        final end = item.endPeriod > rows ? rows : item.endPeriod;
        if (end < start) continue;

        final single = ordered.length == 1;
        final above = single
            ? const <ResolvedCourseItem>[]
            : ordered.sublist(z + 1);
        final below = single
            ? const <ResolvedCourseItem>[]
            : ordered.sublist(0, z);
        final int visStart;
        final int visEnd;
        final bool isPartiallyCovered;
        if (above.isEmpty) {
          isPartiallyCovered = false;
          visStart = start;
          visEnd = end;
        } else {
          final exposedPeriods = <int>[
            for (var p = start; p <= end; p++)
              if (!above.any((a) => p >= a.startPeriod && p <= a.endPeriod)) p,
          ];
          if (exposedPeriods.isEmpty) continue;
          isPartiallyCovered = exposedPeriods.length < (end - start + 1);
          (visStart, visEnd) = isPartiallyCovered
              ? _largestContiguousSpan(exposedPeriods)
              : (start, end);
        }

        final tuckTop = isPartiallyCovered && visStart > start ? 14.0 : 0.0;
        final tuckBottom = isPartiallyCovered && visEnd < end ? 14.0 : 0.0;
        final top = (visStart - 1) * rowHeight + 2 - tuckTop;
        final rawHeight =
            (visEnd - visStart + 1) * rowHeight - 4 + tuckTop + tuckBottom;
        final outerHeight = rawHeight < 26 ? 26.0 : rawHeight;

        final coveredBelow = <ResolvedCourseItem>[
          for (final b in below)
            if (b.startPeriod <= end && b.endPeriod >= start) b,
        ];
        final overlapAtBottom = coveredBelow.any((b) => b.endPeriod >= end);
        final hasSyncConflict =
            item.hasSyncConflict || coveredBelow.any((b) => b.hasSyncConflict);
        final isCoveredByAbove = above.any(
          (a) => a.startPeriod <= end && a.endPeriod >= start,
        );

        placements.add(
          WeekBlockPlacement(
            cluster: cluster,
            item: item,
            day: day,
            top: top,
            outerHeight: outerHeight,
            tuckTop: tuckTop,
            tuckBottom: tuckBottom,
            coveredBelow: coveredBelow,
            overlapAtBottom: overlapAtBottom,
            hasSyncConflict: hasSyncConflict,
            isCoveredByAbove: isCoveredByAbove,
          ),
        );
      }
    }
  }
  return placements;
}

/// 课表网格线画笔：横线 + 左侧时间轴分界 + 7 列分界。
class ScheduleGridPainter extends CustomPainter {
  ScheduleGridPainter({
    required this.rows,
    required this.rowHeight,
    required this.lineColor,
    this.timeColumnWidth = kScheduleTimeColumnWidth,
  });

  final int rows;
  final double rowHeight;
  final Color lineColor;
  final double timeColumnWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = lineColor
      ..strokeWidth = 0.5;
    for (var row = 0; row <= rows; row++) {
      final y = row * rowHeight;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
    }
    final dayWidth = (size.width - timeColumnWidth) / 7;
    for (var column = 0; column <= 7; column++) {
      final x = timeColumnWidth + column * dayWidth;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), paint);
    }
    canvas.drawLine(
      Offset(timeColumnWidth, 0),
      Offset(timeColumnWidth, size.height),
      paint..strokeWidth = 1,
    );
  }

  @override
  bool shouldRepaint(covariant ScheduleGridPainter oldDelegate) =>
      oldDelegate.rows != rows ||
      oldDelegate.rowHeight != rowHeight ||
      oldDelegate.lineColor != lineColor ||
      oldDelegate.timeColumnWidth != timeColumnWidth;
}

/// 生成左侧节次与起止时刻标签列表。
List<Widget> buildScheduleTimeLabels(
  BuildContext context, {
  required int rows,
  required double rowHeight,
  required String Function(int period) startLabelOf,
  required String Function(int period) endLabelOf,
  double timeColumnWidth = kScheduleTimeColumnWidth,
}) {
  final theme = Theme.of(context);
  final periodStyle = TextStyle(
    fontSize: 14,
    height: 1.1,
    fontWeight: FontWeight.w600,
    color: theme.colorScheme.onSurface,
  );
  final clockStyle = TextStyle(
    fontSize: 10,
    height: 1.25,
    color: AppColors.of(context).timeAxisText,
  );
  final widgets = <Widget>[];
  for (var period = 1; period <= rows; period++) {
    final start = startLabelOf(period);
    final end = endLabelOf(period);
    widgets.add(
      Positioned(
        left: 0,
        top: (period - 1) * rowHeight,
        width: timeColumnWidth,
        height: rowHeight,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              Text('$period', style: periodStyle),
              if (start.isNotEmpty)
                Text(start, maxLines: 1, softWrap: false, style: clockStyle),
              if (end.isNotEmpty)
                Text(end, maxLines: 1, softWrap: false, style: clockStyle),
            ],
          ),
        ),
      ),
    );
  }
  return widgets;
}

/// 实践课程 / 其他课程备注区（来自教务 `sjkList`）。
class ScheduleRemarksSection extends StatelessWidget {
  const ScheduleRemarksSection({
    super.key,
    required this.remarks,
    this.padding = const EdgeInsets.fromLTRB(16, 18, 16, 22),
    this.title = '备注',
  });

  final List<ScheduleRemark> remarks;
  final EdgeInsetsGeometry padding;
  final String title;

  @override
  Widget build(BuildContext context) {
    if (remarks.isEmpty) return const SizedBox.shrink();
    final practical = remarks.where((r) => r.practical).toList();
    final others = remarks.where((r) => !r.practical).toList();
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Container(
      width: double.infinity,
      padding: padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                Icons.sticky_note_2_outlined,
                size: 17,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(width: 6),
              Text(
                title,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface,
                ),
              ),
            ],
          ),
          if (practical.isNotEmpty) ...<Widget>[
            const SizedBox(height: 14),
            _RemarkGroup(
              title: '实践课程',
              remarks: practical,
              accent: scheme.primary,
            ),
          ],
          if (others.isNotEmpty) ...<Widget>[
            const SizedBox(height: 16),
            _RemarkGroup(
              title: '其他课程',
              remarks: others,
              accent: scheme.onSurfaceVariant,
            ),
          ],
        ],
      ),
    );
  }
}

class _RemarkGroup extends StatelessWidget {
  const _RemarkGroup({
    required this.title,
    required this.remarks,
    required this.accent,
  });

  final String title;
  final List<ScheduleRemark> remarks;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            title,
            style: theme.textTheme.labelMedium?.copyWith(
              color: accent,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        const SizedBox(height: 8),
        for (final remark in remarks) _RemarkCard(remark: remark),
      ],
    );
  }
}

class _RemarkCard extends StatelessWidget {
  const _RemarkCard({required this.remark});

  final ScheduleRemark remark;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final main = remark.content.isNotEmpty
        ? remark.content
        : (remark.courseName ?? '');
    final sub = <String>[
      if (remark.courseName != null && remark.courseName != main)
        remark.courseName!,
      if (remark.teacher != null) remark.teacher!,
      if (remark.weeks != null) remark.weeks!,
      if (remark.location != null) remark.location!,
    ];
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(14, 11, 14, 11),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.7)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (main.isNotEmpty)
            Text(
              main,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurface,
              ),
            ),
          if (sub.isNotEmpty) ...<Widget>[
            if (main.isNotEmpty) const SizedBox(height: 5),
            Text(
              sub.join(' · '),
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

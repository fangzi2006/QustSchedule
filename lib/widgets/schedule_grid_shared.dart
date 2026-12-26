/// 周课表与「其他学期课表」共享的网格几何、时间轴、画笔与实践/其他备注组件。
library;

import 'dart:async' show Timer;
import 'dart:collection' show LinkedHashMap;
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show CustomPainterSemantics, SemanticsProperties;
import 'package:zf_academic/zf_academic.dart';

import '../src/schedule_engine/projection_engine.dart';
import '../src/term_calendar.dart' show dateOf;
import '../src/timetable.dart' show SectionTime, formatClock, sectionOfPeriod;
import '../theme/app_theme.dart';
import '../theme/course_palette.dart';
import 'course_tile.dart'
    show CourseBlock, CourseBlockLayoutSnapshot, CourseBlockStyleSpec;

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

  /// 构造仅包含当前置顶卡片及其下方真实重叠卡片的局部叠卡簇，供叠卡选择抽屉使用。
  OverlapCluster buildScopedOverlapCluster() {
    final scopedItems = <ResolvedCourseItem>[item, ...coveredBelow];
    return OverlapCluster(
      clusterKey: cluster.clusterKey,
      day: cluster.day,
      startPeriod: scopedItems.map((e) => e.startPeriod).reduce(math.min),
      endPeriod: scopedItems.map((e) => e.endPeriod).reduce(math.max),
      items: scopedItems,
      pinnedItem: item,
    );
  }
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

/// 左侧时间轴绘制规格（与 [ScheduleGridPainter] 共用缓存，避免每页构建大量 `FittedBox`/`Text`）。
class ScheduleTimeAxisSpec {
  const ScheduleTimeAxisSpec({
    required this.sections,
    required this.timetableVersion,
    required this.periodStyle,
    required this.clockStyle,
    required this.textScaler,
    required this.textDirection,
    required this.locale,
  });

  factory ScheduleTimeAxisSpec.of(
    BuildContext context, {
    required List<SectionTime> sections,
    required int timetableVersion,
  }) {
    final theme = Theme.of(context);
    final baseStyle = DefaultTextStyle.of(context).style;
    final boldText = MediaQuery.boldTextOf(context);
    var periodStyle = baseStyle.merge(
      TextStyle(
        fontSize: 14,
        height: 1.1,
        fontWeight: FontWeight.w600,
        color: theme.colorScheme.onSurface,
      ),
    );
    var clockStyle = baseStyle.merge(
      TextStyle(
        fontSize: 10,
        height: 1.25,
        color: AppColors.of(context).timeAxisText,
      ),
    );
    if (boldText) {
      const boldOverride = TextStyle(fontWeight: FontWeight.bold);
      periodStyle = periodStyle.merge(boldOverride);
      clockStyle = clockStyle.merge(boldOverride);
    }
    return ScheduleTimeAxisSpec(
      sections: sections,
      timetableVersion: timetableVersion,
      periodStyle: periodStyle,
      clockStyle: clockStyle,
      textScaler: MediaQuery.textScalerOf(context),
      textDirection: Directionality.of(context),
      locale: Localizations.maybeLocaleOf(context),
    );
  }

  final List<SectionTime> sections;
  final int timetableVersion;
  final TextStyle periodStyle;
  final TextStyle clockStyle;
  final TextScaler textScaler;
  final TextDirection textDirection;
  final Locale? locale;

  static bool _sectionsEqual(List<SectionTime> a, List<SectionTime> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].period != b[i].period ||
          a[i].startMinutes != b[i].startMinutes ||
          a[i].endMinutes != b[i].endMinutes) {
        return false;
      }
    }
    return true;
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ScheduleTimeAxisSpec &&
          other.timetableVersion == timetableVersion &&
          other.periodStyle == periodStyle &&
          other.clockStyle == clockStyle &&
          other.textScaler == textScaler &&
          other.textDirection == textDirection &&
          other.locale == locale &&
          _sectionsEqual(other.sections, sections);

  @override
  int get hashCode => Object.hash(
    timetableVersion,
    sections.length,
    periodStyle,
    clockStyle,
    textScaler,
    textDirection,
    locale,
  );
}

typedef _TimeAxisRow = ({
  TextPainter period,
  TextPainter? start,
  TextPainter? end,
  double width,
  double height,
});

/// 两级全学期空闲帧排版预热调度器（主周课表与其他学期课表共用）。
///
/// 静止 `90ms` 后优先预热 `±1` 周（完成后回调 [onImmediateNeighborsReady]），
/// 再由近及远以 `<= 1.5ms/帧` 静默扫完全学期；按 `(scopeKey, maxWeek, snapshot)` 去重。
class ScheduleWeekPrewarmer {
  ScheduleWeekPrewarmer({
    required this.resolveWeek,
    required this.canRun,
    required this.currentWeekOf,
    required this.maxWeekOf,
    required this.scopeKeyOf,
    this.onImmediateNeighborsReady,
  });

  final ResolvedWeekView Function(int week) resolveWeek;
  final bool Function() canRun;
  final int Function() currentWeekOf;
  final int Function() maxWeekOf;
  final Object? Function() scopeKeyOf;
  final VoidCallback? onImmediateNeighborsReady;

  Timer? _delayTimer;
  int _gen = 0;
  bool _inFlight = false;
  int? _anchorWeek;
  CourseBlockLayoutSnapshot? _layoutSnapshot;
  Object? _warmedScopeKey;
  int _warmedMaxWeek = -1;
  CourseBlockLayoutSnapshot? _warmedSnapshot;
  final Set<int> _warmedWeeks = <int>{};
  bool _postFrameScheduled = false;

  bool get hasLayoutSnapshot => _layoutSnapshot != null;

  void cancel() {
    _gen++;
    _inFlight = false;
    _anchorWeek = null;
    _delayTimer?.cancel();
    _delayTimer = null;
  }

  void dispose() => cancel();

  void reportLayoutSnapshot(CourseBlockLayoutSnapshot snapshot) {
    final changed = _layoutSnapshot != snapshot;
    _layoutSnapshot = snapshot;
    if (!canRun()) return;
    if (!changed &&
        _warmedScopeKey == scopeKeyOf() &&
        _warmedWeeks.length >= maxWeekOf()) {
      return;
    }
    if (_postFrameScheduled) return;
    _postFrameScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _postFrameScheduled = false;
      schedule();
    });
  }

  bool _immediateReady(int week, int maxWeek) =>
      (week + 1 > maxWeek || _warmedWeeks.contains(week + 1)) &&
      (week - 1 < 1 || _warmedWeeks.contains(week - 1));

  void schedule() {
    if (!canRun()) {
      cancel();
      return;
    }
    final snapshot = _layoutSnapshot;
    final scopeKey = scopeKeyOf();
    final maxWeek = maxWeekOf();
    if (snapshot == null || scopeKey == null || maxWeek <= 0) return;

    final week = currentWeekOf().clamp(1, maxWeek);
    final scopeChanged =
        _warmedMaxWeek != maxWeek ||
        _warmedScopeKey != scopeKey ||
        _warmedSnapshot != snapshot;
    if (scopeChanged) {
      _warmedMaxWeek = maxWeek;
      _warmedScopeKey = scopeKey;
      _warmedSnapshot = snapshot;
      _warmedWeeks.clear();
    }
    _warmedWeeks.add(week);

    if (_immediateReady(week, maxWeek)) {
      onImmediateNeighborsReady?.call();
    }
    if (_warmedWeeks.length >= maxWeek) {
      cancel();
      return;
    }
    if (!scopeChanged &&
        _inFlight &&
        (_anchorWeek == week || _immediateReady(week, maxWeek))) {
      return;
    }

    cancel();

    final targetWeeks = <int>[
      for (var d = 1; d < maxWeek; d++) ...<int>[
        if (week + d <= maxWeek && !_warmedWeeks.contains(week + d)) week + d,
        if (week - d >= 1 && !_warmedWeeks.contains(week - d)) week - d,
      ],
    ];
    if (targetWeeks.isEmpty) {
      onImmediateNeighborsReady?.call();
      return;
    }

    const chunkSize = 3;
    const frameBudget = Duration(microseconds: 1500);
    var weekCursor = 0;
    var entryCursor = 0;
    List<WeekBlockPlacement>? placements;
    final gen = _gen;
    _inFlight = true;
    _anchorWeek = week;

    void nextSlice() {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (gen != _gen || !canRun() || scopeKeyOf() != scopeKey) {
          if (gen == _gen) {
            _inFlight = false;
            _anchorWeek = null;
          }
          return;
        }
        final sw = Stopwatch()..start();
        while (weekCursor < targetWeeks.length) {
          final w = targetWeeks[weekCursor];
          placements ??= computeWeekBlockPlacements(
            resolveWeek(w),
            rows: snapshot.rows,
            rowHeight: snapshot.rowHeight,
          );
          final list = placements!;
          final end = math.min(entryCursor + chunkSize, list.length);
          while (entryCursor < end) {
            final p = list[entryCursor++];
            CourseBlock.prewarmEntry(
              entry: scheduleBlockEntryFromResolved(p.item),
              slot: const (index: 0, total: 1),
              snapshot: snapshot,
              coveredTopInset: p.tuckTop,
              coveredBottomInset: p.tuckBottom,
              overrideHeight: p.outerHeight,
              hasSyncConflict: p.hasSyncConflict,
              isExam: p.item.isExam,
            );
          }
          if (entryCursor >= list.length) {
            _warmedWeeks.add(w);
            weekCursor++;
            entryCursor = 0;
            placements = null;
            if (_immediateReady(week, maxWeek)) {
              onImmediateNeighborsReady?.call();
            }
          }
          if (sw.elapsed >= frameBudget) break;
        }
        if (weekCursor >= targetWeeks.length) {
          _inFlight = false;
          _anchorWeek = null;
          if (_immediateReady(week, maxWeek)) {
            onImmediateNeighborsReady?.call();
          }
          return;
        }
        nextSlice();
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    }

    _delayTimer = Timer(const Duration(milliseconds: 90), () {
      _delayTimer = null;
      if (gen != _gen || !canRun() || scopeKeyOf() != scopeKey) {
        if (gen == _gen) {
          _inFlight = false;
          _anchorWeek = null;
        }
        return;
      }
      nextSlice();
    });
  }
}

/// 课表网格线与左侧时间轴合并画笔：横线 + 时间轴分界 + 7 列分界 + 缓存节次/时刻绘制。
class ScheduleGridPainter extends CustomPainter {
  ScheduleGridPainter({
    required this.rows,
    required this.rowHeight,
    required this.lineColor,
    this.timeColumnWidth = kScheduleTimeColumnWidth,
    this.timeAxis,
  });

  final int rows;
  final double rowHeight;
  final Color lineColor;
  final double timeColumnWidth;
  final ScheduleTimeAxisSpec? timeAxis;

  static const int _maxTimeAxisCacheEntries = 8;
  static final LinkedHashMap<(int, ScheduleTimeAxisSpec), List<_TimeAxisRow>>
  _timeAxisCache =
      LinkedHashMap<(int, ScheduleTimeAxisSpec), List<_TimeAxisRow>>();

  static int _debugTimeAxisBuildCount = 0;

  @visibleForTesting
  static int get debugTimeAxisBuildCountForTest => _debugTimeAxisBuildCount;

  static void _disposeRows(List<_TimeAxisRow> rows) {
    for (final row in rows) {
      row.period.dispose();
      row.start?.dispose();
      row.end?.dispose();
    }
  }

  @visibleForTesting
  static void clearTimeAxisCacheForTest() {
    for (final rows in _timeAxisCache.values) {
      _disposeRows(rows);
    }
    _timeAxisCache.clear();
    _debugTimeAxisBuildCount = 0;
  }

  static List<_TimeAxisRow> _resolveTimeAxis(
    int rows,
    ScheduleTimeAxisSpec spec,
  ) {
    final key = (rows, spec);
    final cached = _timeAxisCache.remove(key);
    if (cached != null) {
      _timeAxisCache[key] = cached;
      return cached;
    }

    _debugTimeAxisBuildCount++;
    TextPainter layoutLine(String text, TextStyle style) => TextPainter(
      text: TextSpan(text: text, style: style),
      textAlign: TextAlign.center,
      textDirection: spec.textDirection,
      textScaler: spec.textScaler,
      locale: spec.locale,
      maxLines: 1,
    )..layout();

    final built = <_TimeAxisRow>[];
    for (var period = 1; period <= rows; period++) {
      final section = sectionOfPeriod(spec.sections, period);
      final start = section == null ? '' : formatClock(section.startMinutes);
      final end = section == null ? '' : formatClock(section.endMinutes);
      final p = layoutLine('$period', spec.periodStyle);
      final s = start.isEmpty ? null : layoutLine(start, spec.clockStyle);
      final e = end.isEmpty ? null : layoutLine(end, spec.clockStyle);
      final w = math.max(p.width, math.max(s?.width ?? 0.0, e?.width ?? 0.0));
      final h = p.height + (s?.height ?? 0.0) + (e?.height ?? 0.0);
      built.add((period: p, start: s, end: e, width: w, height: h));
    }

    if (_timeAxisCache.length >= _maxTimeAxisCacheEntries) {
      final evicted = _timeAxisCache.remove(_timeAxisCache.keys.first);
      if (evicted != null) _disposeRows(evicted);
    }
    _timeAxisCache[key] = built;
    return built;
  }

  static void _paintRow(
    Canvas canvas,
    _TimeAxisRow row,
    double offsetX,
    double offsetY,
  ) {
    var y = offsetY;
    for (final tp in <TextPainter?>[row.period, row.start, row.end]) {
      if (tp == null) continue;
      tp.paint(canvas, Offset(offsetX + (row.width - tp.width) / 2, y));
      y += tp.height;
    }
  }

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

    final spec = timeAxis;
    if (spec == null || rows <= 0 || rowHeight <= 0 || timeColumnWidth <= 0) {
      return;
    }
    final cached = _resolveTimeAxis(rows, spec);
    final rowCount = math.min(rows, cached.length);
    for (var i = 0; i < rowCount; i++) {
      final item = cached[i];
      if (item.width <= 0 || item.height <= 0) continue;
      final rowTop = i * rowHeight;
      final scale = math.min(
        1.0,
        math.min(timeColumnWidth / item.width, rowHeight / item.height),
      );
      if (scale < 1.0) {
        canvas.save();
        canvas.translate(timeColumnWidth / 2, rowTop + rowHeight / 2);
        canvas.scale(scale);
        _paintRow(canvas, item, -item.width / 2, -item.height / 2);
        canvas.restore();
      } else {
        _paintRow(
          canvas,
          item,
          (timeColumnWidth - item.width) / 2,
          rowTop + (rowHeight - item.height) / 2,
        );
      }
    }
  }

  @override
  SemanticsBuilderCallback? get semanticsBuilder => timeAxis == null
      ? null
      : (Size size) {
          final spec = timeAxis!;
          final semantics = <CustomPainterSemantics>[];
          for (var period = 1; period <= rows; period++) {
            final section = sectionOfPeriod(spec.sections, period);
            final start = section == null
                ? ''
                : formatClock(section.startMinutes);
            final end = section == null ? '' : formatClock(section.endMinutes);
            final label = start.isNotEmpty && end.isNotEmpty
                ? '第$period节 $start-$end'
                : '第$period节';
            semantics.add(
              CustomPainterSemantics(
                rect: Rect.fromLTWH(
                  0,
                  (period - 1) * rowHeight,
                  timeColumnWidth,
                  rowHeight,
                ),
                properties: SemanticsProperties(
                  label: label,
                  textDirection: spec.textDirection,
                ),
              ),
            );
          }
          return semantics;
        };

  @override
  bool shouldRebuildSemantics(covariant ScheduleGridPainter oldDelegate) =>
      oldDelegate.rows != rows ||
      oldDelegate.rowHeight != rowHeight ||
      oldDelegate.timeColumnWidth != timeColumnWidth ||
      oldDelegate.timeAxis != timeAxis;

  @override
  bool shouldRepaint(covariant ScheduleGridPainter oldDelegate) =>
      oldDelegate.rows != rows ||
      oldDelegate.rowHeight != rowHeight ||
      oldDelegate.lineColor != lineColor ||
      oldDelegate.timeColumnWidth != timeColumnWidth ||
      oldDelegate.timeAxis != timeAxis;
}

/// 跨多周飞掠专用的超轻 Canvas 掠过页（供主周课表与其他学期课表共用）。
///
/// 仅 1 个 `CustomPaint`、0 `Scrollable` / 0 `GestureDetector` / 0 `RepaintBoundary` 分配；
/// 复用真实周投影、缓存时间轴画笔、精确表头高度与 `CoursePalette`，在 ~0.25ms 内绘出真实数据格局。
class ScheduleFlybyProxy extends StatelessWidget {
  const ScheduleFlybyProxy({
    super.key,
    required this.resolved,
    required this.rows,
    required this.rowHeight,
    required this.headerHeight,
    required this.timeAxis,
    required this.styleSpec,
    this.termStart,
    this.currentWeekOfToday,
  });

  final ResolvedWeekView resolved;
  final int rows;
  final double rowHeight;
  final double headerHeight;
  final ScheduleTimeAxisSpec timeAxis;
  final CourseBlockStyleSpec styleSpec;
  final DateTime? termStart;
  final int? currentWeekOfToday;

  @visibleForTesting
  static void clearFlybyCacheForTest() => _ScheduleFlybyPainter.clearCache();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = AppColors.of(context);
    return CustomPaint(
      painter: _ScheduleFlybyPainter(
        resolved: resolved,
        rows: rows,
        rowHeight: rowHeight,
        headerHeight: headerHeight,
        timeAxis: timeAxis,
        styleSpec: styleSpec,
        backgroundColor: theme.scaffoldBackgroundColor,
        lineColor: colors.gridLine,
        onSurfaceColor: theme.colorScheme.onSurface,
        hintColor: theme.hintColor,
        primaryColor: theme.colorScheme.primary,
        successColor: colors.success,
        termStart: termStart,
        currentWeekOfToday: currentWeekOfToday,
      ),
    );
  }
}

class _ScheduleFlybyPainter extends CustomPainter {
  _ScheduleFlybyPainter({
    required this.resolved,
    required this.rows,
    required this.rowHeight,
    required this.headerHeight,
    required this.timeAxis,
    required this.styleSpec,
    required this.backgroundColor,
    required this.lineColor,
    required this.onSurfaceColor,
    required this.hintColor,
    required this.primaryColor,
    required this.successColor,
    required this.termStart,
    required this.currentWeekOfToday,
  });

  final ResolvedWeekView resolved;
  final int rows;
  final double rowHeight;
  final double headerHeight;
  final ScheduleTimeAxisSpec timeAxis;
  final CourseBlockStyleSpec styleSpec;
  final Color backgroundColor;
  final Color lineColor;
  final Color onSurfaceColor;
  final Color hintColor;
  final Color primaryColor;
  final Color successColor;
  final DateTime? termStart;
  final int? currentWeekOfToday;

  static const List<String> _dayLabels = <String>[
    '周一',
    '周二',
    '周三',
    '周四',
    '周五',
    '周六',
    '周日',
  ];
  static const int _maxTextCacheEntries = 160;
  static final LinkedHashMap<
    (String, int, int, TextStyle, TextScaler, TextDirection, Locale?),
    TextPainter
  >
  _textCache =
      LinkedHashMap<
        (String, int, int, TextStyle, TextScaler, TextDirection, Locale?),
        TextPainter
      >();

  static void clearCache() {
    for (final tp in _textCache.values) {
      tp.dispose();
    }
    _textCache.clear();
  }

  TextPainter _resolveText(
    String text, {
    required TextStyle style,
    required double maxWidth,
    required int maxLines,
  }) {
    final widthMilli = (maxWidth * 100).round();
    final key = (
      text,
      widthMilli,
      maxLines,
      style,
      styleSpec.textScaler,
      styleSpec.textDirection,
      styleSpec.locale,
    );
    final cached = _textCache.remove(key);
    if (cached != null) {
      _textCache[key] = cached;
      return cached;
    }
    final tp = TextPainter(
      text: TextSpan(text: text, style: style),
      textAlign: TextAlign.center,
      textDirection: styleSpec.textDirection,
      textScaler: styleSpec.textScaler,
      locale: styleSpec.locale,
      maxLines: maxLines,
      ellipsis: '…',
    )..layout(maxWidth: maxWidth);
    if (_textCache.length >= _maxTextCacheEntries) {
      _textCache.remove(_textCache.keys.first)?.dispose();
    }
    _textCache[key] = tp;
    return tp;
  }

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = backgroundColor);
    if (size.width <= kScheduleTimeColumnWidth || size.height <= 0) return;

    final dayWidth = (size.width - kScheduleTimeColumnWidth) / 7;
    final effectiveHeaderH = headerHeight > 0
        ? math.min(headerHeight, size.height)
        : (termStart == null ? 30.0 : 38.0);
    _paintHeader(canvas, dayWidth, effectiveHeaderH);

    final gridTop = effectiveHeaderH;
    final viewportGridH = size.height - gridTop;
    if (viewportGridH <= 0 || rows <= 0 || rowHeight <= 0) return;

    canvas.save();
    canvas.clipRect(Rect.fromLTWH(0, gridTop, size.width, viewportGridH));
    canvas.translate(0, gridTop);

    if (resolved.items.isEmpty && resolved.dayBanners.isEmpty) {
      final emptyTp = _resolveText(
        '第 ${resolved.week} 周没有课',
        style: styleSpec.baseTextStyle.merge(
          TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w500,
            color: hintColor,
          ),
        ),
        maxWidth: size.width - 64,
        maxLines: 1,
      );
      emptyTp.paint(
        canvas,
        Offset(
          (size.width - emptyTp.width) / 2,
          (viewportGridH - emptyTp.height) / 2,
        ),
      );
      canvas.restore();
      return;
    }

    ScheduleGridPainter(
      rows: rows,
      rowHeight: rowHeight,
      lineColor: lineColor,
      timeAxis: timeAxis,
    ).paint(canvas, Size(size.width, rows * rowHeight));

    final placements = computeWeekBlockPlacements(
      resolved,
      rows: rows,
      rowHeight: rowHeight,
    );
    final cellWidth = math.max(24.0, dayWidth - 4);
    final fillPaint = Paint()..style = PaintingStyle.fill;
    final borderPaint = Paint()..style = PaintingStyle.stroke;

    for (final p in placements) {
      if (p.top > viewportGridH || p.top + p.outerHeight < 0) continue;
      final item = p.item;
      final color = item.isExam
          ? CoursePalette.examOf(styleSpec.brightness)
          : CoursePalette.of(item.name, brightness: styleSpec.brightness);
      final left = kScheduleTimeColumnWidth + 2 + (p.day - 1) * dayWidth;
      final rect = Rect.fromLTWH(left, p.top, cellWidth, p.outerHeight);
      final rrect = RRect.fromRectAndCorners(
        rect,
        topLeft: p.tuckTop > 0 ? Radius.zero : const Radius.circular(8),
        topRight: p.tuckTop > 0 ? Radius.zero : const Radius.circular(8),
        bottomLeft: p.tuckBottom > 0 ? Radius.zero : const Radius.circular(8),
        bottomRight: p.tuckBottom > 0 ? Radius.zero : const Radius.circular(8),
      );
      final borderWidth = CourseBlock.borderWidthFor(
        hasSyncConflict: p.hasSyncConflict,
        isExam: item.isExam,
      );
      fillPaint.color = color.background;
      canvas.drawRRect(rrect, fillPaint);
      borderPaint
        ..strokeWidth = borderWidth
        ..color = p.hasSyncConflict
            ? styleSpec.warningStrong
            : item.isExam
            ? color.foreground.withValues(alpha: 0.42)
            : color.border;
      canvas.drawRRect(rrect.deflate(borderWidth / 2), borderPaint);

      final innerW = cellWidth - 6 - borderWidth * 2;
      final innerTop = p.top + 3 + borderWidth + p.tuckTop;
      final innerH =
          p.outerHeight - 6 - borderWidth * 2 - p.tuckTop - p.tuckBottom;
      if (innerW > 4 && innerH > 8) {
        final titleTp = _resolveText(
          item.name,
          style: styleSpec.titleBaseStyle.copyWith(color: color.foreground),
          maxWidth: innerW,
          maxLines: innerH >= 36 ? 2 : 1,
        );
        if (titleTp.height <= innerH + 2) {
          titleTp.paint(
            canvas,
            Offset(
              left + (cellWidth - titleTp.width) / 2,
              innerTop + (innerH - titleTp.height) / 2,
            ),
          );
        }
      }
    }

    canvas.restore();
  }

  void _paintHeader(Canvas canvas, double dayWidth, double height) {
    final start = termStart;
    final today = start == null ? null : DateTime.now();
    final showToday =
        start != null &&
        currentWeekOfToday != null &&
        resolved.week == currentWeekOfToday;
    final contentHeight = math.max(0.0, height - 4);
    for (var day = 1; day <= 7; day++) {
      final colLeft = kScheduleTimeColumnWidth + (day - 1) * dayWidth;
      final date = start == null ? null : dateOf(start, resolved.week, day);
      final isToday =
          showToday &&
          date != null &&
          today != null &&
          date.year == today.year &&
          date.month == today.month &&
          date.day == today.day;
      if (isToday && contentHeight > 4) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(colLeft + 1, 0, dayWidth - 2, contentHeight),
            const Radius.circular(10),
          ),
          Paint()..color = primaryColor.withValues(alpha: 0.20),
        );
      }

      final dayTp = _resolveText(
        _dayLabels[day - 1],
        style: styleSpec.baseTextStyle.merge(
          TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w500,
            color: isToday ? primaryColor : onSurfaceColor,
          ),
        ),
        maxWidth: dayWidth - 2,
        maxLines: 1,
      );
      if (date == null) {
        dayTp.paint(
          canvas,
          Offset(
            colLeft + (dayWidth - dayTp.width) / 2,
            (contentHeight - dayTp.height) / 2,
          ),
        );
      } else {
        final dateTp = _resolveText(
          '${date.month}/${date.day}',
          style: styleSpec.baseTextStyle.merge(
            TextStyle(
              fontSize: 9,
              height: 1.3,
              color: isToday ? primaryColor : hintColor,
            ),
          ),
          maxWidth: dayWidth - 2,
          maxLines: 1,
        );
        final blockH = dayTp.height + dateTp.height;
        final top = math.max(2.0, (contentHeight - blockH) / 2);
        dayTp.paint(
          canvas,
          Offset(colLeft + (dayWidth - dayTp.width) / 2, top),
        );
        dateTp.paint(
          canvas,
          Offset(colLeft + (dayWidth - dateTp.width) / 2, top + dayTp.height),
        );
      }

      final banner = resolved.dayBanners[day];
      if (banner != null && banner.hasBadge) {
        canvas.drawCircle(
          Offset(colLeft + dayWidth / 2, contentHeight - 3),
          2.5,
          Paint()
            ..color = banner.isHoliday
                ? successColor
                : primaryColor.withValues(alpha: 0.75),
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _ScheduleFlybyPainter oldDelegate) =>
      !identical(oldDelegate.resolved, resolved) ||
      oldDelegate.rows != rows ||
      oldDelegate.rowHeight != rowHeight ||
      oldDelegate.headerHeight != headerHeight ||
      oldDelegate.timeAxis != timeAxis ||
      oldDelegate.styleSpec.titleBaseStyle != styleSpec.titleBaseStyle ||
      oldDelegate.styleSpec.textScaler != styleSpec.textScaler ||
      oldDelegate.backgroundColor != backgroundColor ||
      oldDelegate.lineColor != lineColor;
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

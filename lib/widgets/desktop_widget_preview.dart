/// 桌面小组件实时预览组件（与 Android 原生布局、语义色、6 档量化圆角与解析规则 100% 同构）。
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:zf_academic/zf_academic.dart';

import '../src/schedule_engine/schedule_overlay.dart';
import '../src/term_calendar.dart';
import '../src/timetable.dart';
import '../src/widget_planner.dart';
import '../src/widget_style.dart';
import '../theme/course_palette.dart';

/// 预览壁纸样式，供配置页模拟不同底图下的透明度与对比度效果。
enum PreviewWallpaper {
  softLight('浅色简约', Color(0xFFEBF0F7), Color(0xFFD6E2F0), Brightness.light),
  colorfulGradient(
    '彩绘渐变',
    Color(0xFF4C6EF5),
    Color(0xFFE64980),
    Brightness.dark,
  ),
  darkNight('深色桌面', Color(0xFF151922), Color(0xFF252D3D), Brightness.dark);

  const PreviewWallpaper(
    this.label,
    this.startColor,
    this.endColor,
    this.brightness,
  );

  final String label;
  final Color startColor;
  final Color endColor;
  final Brightness brightness;
}

/// 与 Android `WidgetBackgroundRenderer` / `WeekGridRemoteViewsBuilder` /
/// `NextClassWidgetProvider` 1:1 对齐的精简共享几何与断点规格。
abstract final class WidgetPreviewSpec {
  static const int minWeekSection = 6;
  static const int maxWeekSpan = 14;
  static const double blockOuterPad = 1.0;
  static const double blockInnerPadH = 2.0;
  static const double blockInnerPadV = 1.5;
  static const double blockFieldGap = 1.0;

  /// 将 `[8, 28]` 圆角量化至 Android 6 档纯矢量 `<shape>`（8/12/16/20/24/28 dp）。
  static double quantizeCardCornerRadius(double cornerRadius) {
    final bucket = ((cornerRadius - 8.0) / 4.0).round().clamp(0, 5);
    return (8 + bucket * 4).toDouble();
  }

  /// 对齐 `WidgetBackgroundRenderer.cornerClearanceDp`。
  static double cornerClearance(DesktopWidgetStyle style) =>
      style.backgroundOpacity <= 0.01 ? 0.0 : style.cornerRadius * 0.30;

  /// 对齐 `WeekGridRemoteViewsBuilder.weekAxisWidthDp`。
  static double weekAxisWidth(bool showTime, double fontScale) =>
      showTime ? math.max(18.0, 12.0 * fontScale + 4.0) : 0.0;

  /// 对齐 `WeekGridRemoteViewsBuilder.buildDayClusters`。
  static List<({int startPeriod, int endPeriod, List<WidgetWeekBlock> blocks})>
  buildWeekDayClusters(List<WidgetWeekBlock> dayBlocks, int maxSection) {
    final sorted = List<WidgetWeekBlock>.of(dayBlocks)
      ..sort((a, b) {
        final s = a.startPeriod.compareTo(b.startPeriod);
        if (s != 0) return s;
        final c = a.conflictIndex.compareTo(b.conflictIndex);
        if (c != 0) return c;
        return a.endPeriod.compareTo(b.endPeriod);
      });
    final clusters =
        <({int startPeriod, int endPeriod, List<WidgetWeekBlock> blocks})>[];
    for (final b in sorted) {
      if (b.startPeriod < 1 || b.startPeriod > maxSection) continue;
      final bEnd = b.endPeriod.clamp(b.startPeriod, maxSection);
      if (clusters.isNotEmpty && b.startPeriod <= clusters.last.endPeriod) {
        final last = clusters.last;
        last.blocks.add(b);
        if (bEnd > last.endPeriod) {
          clusters[clusters.length - 1] = (
            startPeriod: last.startPeriod,
            endPeriod: bEnd,
            blocks: last.blocks,
          );
        }
      } else {
        clusters.add((
          startPeriod: b.startPeriod,
          endPeriod: bEnd,
          blocks: <WidgetWeekBlock>[b],
        ));
      }
    }
    return clusters;
  }

  /// 对齐 `WeekGridRemoteViewsBuilder.buildConflictLanes`（贪心非重叠泳道排布）。
  static List<List<WidgetWeekBlock>> buildConflictLanes(
    List<WidgetWeekBlock> blocks,
    int maxSection,
  ) {
    final lanes = <List<WidgetWeekBlock>>[];
    final laneEnds = <int>[];
    for (final b in blocks) {
      final bEnd = b.endPeriod.clamp(b.startPeriod, maxSection);
      var placed = false;
      for (var i = 0; i < lanes.length; i++) {
        if (b.startPeriod > laneEnds[i]) {
          lanes[i].add(b);
          laneEnds[i] = bEnd;
          placed = true;
          break;
        }
      }
      if (!placed) {
        lanes.add(<WidgetWeekBlock>[b]);
        laneEnds.add(bEnd);
      }
    }
    return lanes;
  }
}

/// 示例预览固定黄金参考时刻（10:40：同时具备已结束、进行中、待上调课与当天考试）。
DateTime samplePreviewClock([DateTime? reference]) {
  final base = reference ?? DateTime.now();
  return DateTime(base.year, base.month, base.day, 10, 40);
}

(int, int, int, int, int)? _cachedSampleSnapshotKey;
WidgetSnapshot? _cachedSampleSnapshotValue;

/// 构建用于预览页「示例课表」模式的黄金快照（周一至周日均 100% 命中调课与明日课表）。
WidgetSnapshot buildSampleWidgetSnapshot({DateTime? reference}) {
  final clock = samplePreviewClock(reference);
  final key = (clock.year, clock.month, clock.day, clock.hour, clock.minute);
  final cached = _cachedSampleSnapshotValue;
  if (cached != null && _cachedSampleSnapshotKey == key) {
    return cached;
  }
  final today = DateTime(clock.year, clock.month, clock.day);
  final monday = today.subtract(
    Duration(days: today.weekday - DateTime.monday),
  );
  final termStart = monday.subtract(const Duration(days: 7));
  final sourceDate = monday.subtract(const Duration(days: 1));
  final d = today.weekday;

  ScheduleEntry mk(
    String id,
    String name,
    String teacher,
    String loc,
    int day,
    int s,
    int e, [
    List<int> weeks = const <int>[2, 3],
  ]) => ScheduleEntry(
    id: id,
    name: name,
    teacher: teacher,
    location: loc,
    day: day,
    startPeriod: s,
    endPeriod: e,
    weeks: weeks,
  );

  final entries = <ScheduleEntry>[
    mk('sample_today_1', '传感器与检测技术', '张老师', '高密校区 M1-115', d, 1, 2),
    mk('sample_today_2', '单片机原理及应用A', '王老师', '高密校区 M1-215', d, 3, 4),
    mk(
      'sample_today_moved',
      '电力电子技术',
      '李老师',
      '高密校区 M1-237',
      7,
      5,
      6,
      const <int>[1],
    ),
  ];

  const extra = <(int, String, String, String, String, int, int)>[
    (1, 'sample_mon_1', '自动控制原理', '刘老师', 'M1-204', 1, 2),
    (1, 'sample_mon_2', '大学英语IV', '赵老师', 'M2-108', 5, 6),
    (2, 'sample_tue_1', '信号与系统', '陈老师', 'M1-308', 3, 4),
    (3, 'sample_wed_1', '数字信号处理', '周老师', 'M1-210', 1, 2),
    (4, 'sample_thu_1', '嵌入式系统设计', '孙老师', 'M1-412', 3, 4),
    (4, 'sample_thu_2', '工程电磁场', '吴老师', 'M1-118', 7, 8),
    (5, 'sample_fri_1', '电机与拖动基础', '郑老师', 'M1-305', 1, 2),
    (6, 'sample_sat_1', '科技创新实践', '林老师', '实验楼 201', 3, 4),
    (7, 'sample_sun_1', '创新创业导论', '高老师', 'M2-302', 3, 4),
  ];
  for (final (day, id, name, teacher, loc, s, e) in extra) {
    if (day == d || (day == 7 && d != 6)) continue;
    entries.add(mk(id, name, teacher, loc, day, s, e));
  }

  final futureExamDay = today.add(const Duration(days: 3));
  final snapshot = buildWidgetSnapshot(
    termId: 'sample-term',
    entries: entries,
    termStart: termStart,
    timetables: <Timetable>[defaultTimetable()],
    sectionCounts: defaultSectionCounts,
    maxWeek: 18,
    styles: DesktopWidgetConfigSet.defaults(),
    now: clock,
    overlay: ScheduleOverlay(
      accountKey: 'sample',
      termId: 'sample-term',
      dayOverrides: <DayOverrideRule>[
        DayOverrideRule(
          id: 'sample_rule_1',
          mode: DayOverrideMode.moveDate,
          startDateIso: formatIsoDate(sourceDate),
          targetDateIso: formatIsoDate(today),
        ),
      ],
    ),
    exams: <ExamItem>[
      ExamItem(
        courseName: '电力系统稳态分析',
        startTime: DateTime(today.year, today.month, today.day, 16, 0),
        endTime: DateTime(today.year, today.month, today.day, 17, 40),
        classroom: 'M1-117',
        seatNumber: '12',
        examForm: '闭卷',
      ),
      ExamItem(
        courseName: '自动控制原理',
        startTime: DateTime(
          futureExamDay.year,
          futureExamDay.month,
          futureExamDay.day,
          14,
          0,
        ),
        endTime: DateTime(
          futureExamDay.year,
          futureExamDay.month,
          futureExamDay.day,
          16,
          0,
        ),
        classroom: 'M1-302',
        seatNumber: '08',
        examForm: '闭卷',
      ),
    ],
  );
  _cachedSampleSnapshotKey = key;
  _cachedSampleSnapshotValue = snapshot;
  return snapshot;
}

class DesktopWidgetPreview extends StatelessWidget {
  const DesktopWidgetPreview({
    super.key,
    required this.kind,
    required this.style,
    this.snapshot,
    this.useSampleData,
    this.allowSyncSampleFallback = true,
    this.todayNarrow = false,
    this.nextWide = false,
    this.previewWidth,
    this.previewHeight,
    this.now,
    this.systemBrightness = Brightness.light,
  });

  final DesktopWidgetKind kind;
  final DesktopWidgetStyle style;
  final WidgetSnapshot? snapshot;

  /// 为 `true` 时使用黄金示例数据与 10:40 黄金时钟；为 `false` 时忠实呈现 [snapshot]
  /// 真实状态（含空态/未登录/过期）；为 `null` 时在无快照时自动回退示例数据。
  final bool? useSampleData;

  /// 当 [snapshot] 尚未由后台计算就绪时，是否允许在 UI 线程同步构建示例快照（配置页传 `false` 杜绝 Frame 0 阻塞）。
  final bool allowSyncSampleFallback;
  final bool todayNarrow;
  final bool nextWide;

  /// 可选显式预览卡片尺寸（dp），省略时按各形态默认桌面栅格比例渲染。
  final double? previewWidth;
  final double? previewHeight;
  final DateTime? now;
  final Brightness systemBrightness;

  @override
  Widget build(BuildContext context) {
    final showSample = useSampleData ?? (snapshot == null);
    final effectiveNow = showSample
        ? (now ?? samplePreviewClock())
        : (now ?? DateTime.now());
    final WidgetSnapshot? data = showSample
        ? (snapshot ??
              (allowSyncSampleFallback
                  ? buildSampleWidgetSnapshot(reference: effectiveNow)
                  : null))
        : snapshot;
    final colors = _PreviewColors.resolve(
      style: style,
      systemBrightness: systemBrightness,
    );

    final Widget card = switch (kind) {
      DesktopWidgetKind.today => _TodayPreviewCard(
        style: style,
        snapshot: data,
        now: effectiveNow,
        colors: colors,
        narrow: todayNarrow,
        width: previewWidth ?? (todayNarrow ? 176 : 336),
        height: previewHeight ?? 176,
      ),
      DesktopWidgetKind.week => _WeekPreviewCard(
        style: style,
        snapshot: data,
        now: effectiveNow,
        colors: colors,
        width: previewWidth ?? 316,
        height: previewHeight ?? 316,
      ),
      DesktopWidgetKind.next => _NextPreviewCard(
        style: style,
        snapshot: data,
        now: effectiveNow,
        colors: colors,
        width: previewWidth ?? (nextWide ? 336 : 176),
        height: previewHeight ?? (nextWide ? 76 : 176),
      ),
    };

    // 与 Android 侧 COMPLEX_UNIT_DIP / density 保持一致，彻底免疫系统超大字体二次放大。
    return MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: TextScaler.noScaling),
      child: card,
    );
  }
}

enum _PreviewPillTone { accent, ongoing, tomorrow, exam, reschedule, neutral }

enum _PreviewNextStatusKind {
  ongoing,
  today,
  tomorrow,
  examOngoing,
  examUpcoming,
  empty,
  signedOut,
  stale,
}

class _PreviewColors {
  const _PreviewColors({
    required this.isDark,
    required this.surface,
    required this.primaryText,
    required this.secondaryText,
    required this.tertiaryText,
    required this.accent,
    required this.accentBg,
    required this.ongoingFg,
    required this.ongoingBg,
    required this.ongoingRowBg,
    required this.tomorrowFg,
    required this.tomorrowBg,
    required this.examFg,
    required this.examBg,
    required this.examCardBg,
    required this.examRowBg,
    required this.rescheduleFg,
    required this.rescheduleBg,
    required this.rescheduleDot,
    required this.neutralFg,
    required this.neutralBg,
    required this.neutralBar,
    required this.todayColumnHighlight,
  });

  final bool isDark;
  final Color surface;
  final Color primaryText;
  final Color secondaryText;
  final Color tertiaryText;
  final Color accent;
  final Color accentBg;
  final Color ongoingFg;
  final Color ongoingBg;
  final Color ongoingRowBg;
  final Color tomorrowFg;
  final Color tomorrowBg;
  final Color examFg;
  final Color examBg;
  final Color examCardBg;
  final Color examRowBg;
  final Color rescheduleFg;
  final Color rescheduleBg;
  final Color rescheduleDot;
  final Color neutralFg;
  final Color neutralBg;
  final Color neutralBar;
  final Color todayColumnHighlight;

  CourseColor chipColor(int index) => isDark
      ? CoursePalette.darkOfIndex(index)
      : CoursePalette.lightOfIndex(index);

  Color pillFg(_PreviewPillTone tone) => switch (tone) {
    _PreviewPillTone.accent => accent,
    _PreviewPillTone.ongoing => ongoingFg,
    _PreviewPillTone.tomorrow => tomorrowFg,
    _PreviewPillTone.exam => examFg,
    _PreviewPillTone.reschedule => rescheduleFg,
    _PreviewPillTone.neutral => neutralFg,
  };

  Color pillBg(_PreviewPillTone tone) => switch (tone) {
    _PreviewPillTone.accent => accentBg,
    _PreviewPillTone.ongoing => ongoingBg,
    _PreviewPillTone.tomorrow => tomorrowBg,
    _PreviewPillTone.exam => examBg,
    _PreviewPillTone.reschedule => rescheduleBg,
    _PreviewPillTone.neutral => neutralBg,
  };

  factory _PreviewColors.resolve({
    required DesktopWidgetStyle style,
    required Brightness systemBrightness,
  }) {
    final isDark = switch (style.themeMode) {
      WidgetThemeMode.light => false,
      WidgetThemeMode.dark => true,
      WidgetThemeMode.system ||
      WidgetThemeMode.dynamic => systemBrightness == Brightness.dark,
    };
    final isDynamic = style.themeMode == WidgetThemeMode.dynamic;
    final baseBg = isDynamic
        ? (isDark ? const Color(0xFF1C2330) : const Color(0xFFF3F6FC))
        : (isDark ? const Color(0xFF1C1F26) : Colors.white);
    final accent = isDynamic
        ? (isDark ? const Color(0xFFAEC6FF) : const Color(0xFF3B66A8))
        : (isDark ? const Color(0xFF9AB4FF) : const Color(0xFF3F5AA6));

    final opacity = style.backgroundOpacity.clamp(0.0, 1.0);
    final low = ((0.35 - opacity) / 0.35).clamp(0.0, 1.0);
    Color pick(int lightHex, int darkHex) => Color(isDark ? darkHex : lightHex);
    Color lerpPair(int lA, int lB, int dA, int dB) =>
        Color.lerp(pick(lA, dA), pick(lB, dB), low)!;
    double alphaOf(int lA, int lB, int dA, int dB) {
      final a = isDark ? dA : lA;
      final b = isDark ? dB : lB;
      return (a + (b - a) * low) / 255.0;
    }

    final ongoingFg = pick(0xFF0F766E, 0xFF6EE7B7);
    final examFg = pick(0xFFE65100, 0xFFFFC175);
    final examBg = pick(0xFFFFF3E0, 0xFF3E2914);

    return _PreviewColors(
      isDark: isDark,
      surface: baseBg.withValues(alpha: opacity),
      primaryText: lerpPair(0xFF1A1D24, 0xFF101218, 0xFFF3F5F8, 0xFFFFFFFF),
      secondaryText: lerpPair(0xFF5F6775, 0xFF3A4150, 0xFFB4BCC8, 0xFFDDE3EC),
      tertiaryText: lerpPair(0xFF868E9C, 0xFF505868, 0xFF8A93A2, 0xFFC2CBD8),
      accent: accent,
      accentBg: accent.withValues(alpha: alphaOf(0x22, 0x3A, 0x36, 0x58)),
      ongoingFg: ongoingFg,
      ongoingBg: pick(0xFFE0F5EE, 0xFF16382C),
      ongoingRowBg: ongoingFg.withValues(
        alpha: alphaOf(0x16, 0x28, 0x22, 0x36),
      ),
      tomorrowFg: pick(0xFF5B4BC4, 0xFFC4B8FF),
      tomorrowBg: pick(0xFFEFEBFD, 0xFF2B2448),
      examFg: examFg,
      examBg: examBg,
      examCardBg: examBg.withValues(alpha: alphaOf(0xFF, 0xE6, 0xFF, 0xE6)),
      examRowBg: examFg.withValues(alpha: alphaOf(0x18, 0x2A, 0x24, 0x38)),
      rescheduleFg: pick(0xFF0369A1, 0xFF7DD3FC),
      rescheduleBg: pick(0xFFE0F2FE, 0xFF172E42),
      rescheduleDot: pick(0xFF0D9488, 0xFF5EEAD4),
      neutralFg: pick(0xFF5A6270, 0xFFB8C0CC),
      neutralBg: pick(0xFFECEFF4, 0xFF2C313C),
      neutralBar: pick(0xFF94A3B8, 0xFF64748B),
      todayColumnHighlight: accent.withValues(
        alpha: (isDark ? 0x10 : 0x0D) / 255.0,
      ),
    );
  }
}

TextStyle _monoTimeStyle({
  required double fontSize,
  required Color color,
  FontWeight fontWeight = FontWeight.w700,
  double? height,
}) => TextStyle(
  fontSize: fontSize,
  fontWeight: fontWeight,
  fontFamily: 'monospace',
  fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
  height: height,
  color: color,
);

/// 对齐 Android `WidgetBackgroundRenderer.applyCardBackground`：6 档量化圆角、无外描边。
class _WidgetShellFrame extends StatelessWidget {
  const _WidgetShellFrame({
    required this.style,
    required this.colors,
    required this.width,
    required this.height,
    required this.padding,
    required this.child,
  });

  final DesktopWidgetStyle style;
  final _PreviewColors colors;
  final double width;
  final double height;
  final EdgeInsets padding;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final hasVisibleCard = style.backgroundOpacity > 0.01;
    final radius = hasVisibleCard
        ? math.min(
            WidgetPreviewSpec.quantizeCardCornerRadius(style.cornerRadius),
            math.min(width, height) * 0.5,
          )
        : 0.0;
    final Widget padded = Padding(padding: padding, child: child);
    return Container(
      width: width,
      height: height,
      decoration: hasVisibleCard
          ? BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(radius),
            )
          : null,
      child: hasVisibleCard
          ? ClipRRect(
              borderRadius: BorderRadius.circular(radius),
              child: padded,
            )
          : padded,
    );
  }
}

class _PreviewPill extends StatelessWidget {
  const _PreviewPill({
    required this.label,
    required this.tone,
    required this.colors,
    required this.fontSize,
    this.padding = const EdgeInsets.symmetric(horizontal: 5.5, vertical: 1.5),
    this.dimmed = false,
  });

  final String label;
  final _PreviewPillTone tone;
  final _PreviewColors colors;
  final double fontSize;
  final EdgeInsets padding;
  final bool dimmed;

  @override
  Widget build(BuildContext context) {
    final rawFg = colors.pillFg(tone);
    final rawBg = colors.pillBg(tone);
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: dimmed ? rawBg.withValues(alpha: rawBg.a * 0.45) : rawBg,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: fontSize,
          fontWeight: FontWeight.w700,
          height: 1.15,
          color: dimmed ? rawFg.withValues(alpha: 0.45) : rawFg,
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 1. 今日课表预览（对齐 TodayWidgetProvider + TodayItemViewBinder）
// ---------------------------------------------------------------------------

class _TodayPreviewCard extends StatelessWidget {
  const _TodayPreviewCard({
    required this.style,
    required this.snapshot,
    required this.now,
    required this.colors,
    required this.narrow,
    required this.width,
    required this.height,
  });

  final DesktopWidgetStyle style;
  final WidgetSnapshot? snapshot;
  final DateTime now;
  final _PreviewColors colors;
  final bool narrow;
  final double width;
  final double height;

  @override
  Widget build(BuildContext context) {
    final compact = style.density == WidgetDensity.compact;
    final scale = style.fontScale;
    final vm = _resolveTodayForPreview(snapshot, style, now);
    final hasVisibleCard = style.backgroundOpacity > 0.01;
    final clearance = WidgetPreviewSpec.cornerClearance(style);
    final sideClearance = hasVisibleCard ? style.cornerRadius * 0.16 : 0.0;
    final baseH = narrow ? (compact ? 4.0 : 4.8) : (compact ? 5.0 : 6.0);
    final baseV = narrow ? (compact ? 5.5 : 7.5) : (compact ? 7.0 : 10.0);
    final padH = math.max(baseH, sideClearance);
    final padTop = math.max(baseV, clearance);
    final listBottomPad = math.max(0.0, padTop - (hasVisibleCard ? 1.0 : 0.0));
    final weekAlignedHeaderStart =
        math.max(compact ? 6.0 : 9.0, clearance) + (hasVisibleCard ? 2.5 : 0.0);
    final headerCornerInset = math.max(0.0, weekAlignedHeaderStart - padH);

    return _WidgetShellFrame(
      style: style,
      colors: colors,
      width: width,
      height: height,
      padding: EdgeInsets.fromLTRB(padH, padTop, padH, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (style.showHeader) ...<Widget>[
            Padding(
              padding: EdgeInsets.symmetric(horizontal: headerCornerInset),
              child: Row(
                children: <Widget>[
                  if (vm.badgeText.isNotEmpty) ...<Widget>[
                    _PreviewPill(
                      label: vm.badgeText,
                      tone: vm.badgeTone,
                      colors: colors,
                      fontSize: (narrow ? 8.5 : 9.2) * scale,
                    ),
                    const SizedBox(width: 5),
                  ],
                  Expanded(
                    child: Text(
                      vm.headerTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: (narrow ? 10.5 : 11.5) * scale,
                        fontWeight: FontWeight.w700,
                        color: vm.isTomorrow
                            ? colors.primaryText
                            : colors.accent,
                      ),
                    ),
                  ),
                  if (vm.headerRight.isNotEmpty) ...<Widget>[
                    const SizedBox(width: 6),
                    Text(
                      vm.headerRight,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: (narrow ? 9.2 : 10.0) * scale,
                        color: colors.secondaryText,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            SizedBox(height: compact ? 3.5 : 5.5),
          ] else if (vm.isTomorrow && vm.compactCue.isNotEmpty) ...<Widget>[
            Padding(
              padding: EdgeInsets.symmetric(horizontal: headerCornerInset),
              child: _PreviewPill(
                label: vm.compactCue,
                tone: _PreviewPillTone.tomorrow,
                colors: colors,
                fontSize: (narrow ? 8.2 : 8.8) * scale,
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              ),
            ),
            const SizedBox(height: 3),
          ],
          Expanded(
            child: vm.items.isNotEmpty
                ? ListView.separated(
                    padding: EdgeInsets.only(bottom: listBottomPad),
                    physics: const NeverScrollableScrollPhysics(),
                    itemCount: vm.items.length,
                    separatorBuilder: (_, _) =>
                        SizedBox(height: compact ? 1.5 : 2.5),
                    itemBuilder: (context, i) => _TodayPreviewItemTile(
                      item: vm.items[i],
                      style: style,
                      colors: colors,
                      nowMs: now.millisecondsSinceEpoch,
                      narrow: narrow,
                    ),
                  )
                : vm.examBanner != null
                ? Center(
                    child: _ExamCountdownRow(
                      exam: vm.examBanner!,
                      style: style,
                      colors: colors,
                      now: now,
                      narrow: narrow,
                    ),
                  )
                : Center(
                    child: Text(
                      vm.emptyMessage,
                      textAlign: TextAlign.center,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: (narrow ? 10.5 : 11.8) * scale,
                        color: colors.secondaryText,
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

class _TodayPreviewItemTile extends StatelessWidget {
  const _TodayPreviewItemTile({
    required this.item,
    required this.style,
    required this.colors,
    required this.nowMs,
    required this.narrow,
  });

  final WidgetTimelineItem item;
  final DesktopWidgetStyle style;
  final _PreviewColors colors;
  final int nowMs;
  final bool narrow;

  @override
  Widget build(BuildContext context) {
    final compact = style.density == WidgetDensity.compact;
    final scale = style.fontScale;
    final finished = item.endMs <= nowMs;
    final ongoing = item.startMs <= nowMs && item.endMs > nowMs;
    final dimmed =
        finished && style.finishedCourseMode == FinishedCourseMode.dim;
    final chip = colors.chipColor(item.colorIndex);
    final meta = _itemSubtitle(item, style);

    final startColor = dimmed
        ? colors.primaryText.withValues(alpha: 0.43)
        : ongoing && item.isExam
        ? colors.examFg
        : ongoing
        ? colors.ongoingFg
        : colors.primaryText;
    final endColor = dimmed
        ? colors.tertiaryText.withValues(alpha: 0.39)
        : colors.tertiaryText;
    final barColor = (item.isExam ? colors.examFg : chip.foreground).withValues(
      alpha: dimmed ? 0.41 : 1.0,
    );
    final titleColor = dimmed
        ? colors.primaryText.withValues(alpha: 0.47)
        : colors.primaryText;
    final metaColor = dimmed
        ? colors.secondaryText.withValues(alpha: 0.43)
        : colors.secondaryText;

    final (
      String? tagLabel,
      _PreviewPillTone? tagTone,
      bool tagDimmed,
    ) = item.isExam && ongoing
        ? ('正在考试', _PreviewPillTone.exam, false)
        : item.isExam
        ? ('考试', _PreviewPillTone.exam, dimmed)
        : ongoing
        ? ('进行中', _PreviewPillTone.ongoing, false)
        : item.rescheduled
        ? ('调课', _PreviewPillTone.reschedule, dimmed)
        : (null, null, false);

    final hasTwoLines =
        (style.showTime &&
            item.startLabel.isNotEmpty &&
            item.endLabel.isNotEmpty) ||
        meta.isNotEmpty;
    final barHeight =
        (hasTwoLines ? (narrow ? 22.0 : 24.0) : (narrow ? 12.5 : 14.0)) * scale;

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: narrow ? 1.5 : 2.0,
        vertical: narrow ? (compact ? 1.5 : 2.5) : (compact ? 2.0 : 3.0),
      ),
      decoration: ongoing
          ? BoxDecoration(
              color: item.isExam ? colors.examRowBg : colors.ongoingRowBg,
              borderRadius: BorderRadius.circular(10),
            )
          : null,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: <Widget>[
          if (style.showTime) ...<Widget>[
            SizedBox(
              width: (narrow ? 34.0 : 37.0) * scale,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: <Widget>[
                  if (item.startLabel.isNotEmpty) ...<Widget>[
                    Text(
                      item.startLabel,
                      maxLines: 1,
                      style: _monoTimeStyle(
                        fontSize: (narrow ? 9.6 : 10.5) * scale,
                        color: startColor,
                        height: 1.15,
                      ),
                    ),
                    if (item.endLabel.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 1),
                      Text(
                        item.endLabel,
                        maxLines: 1,
                        style: _monoTimeStyle(
                          fontSize: (narrow ? 8.4 : 9.0) * scale,
                          fontWeight: FontWeight.w400,
                          color: endColor,
                          height: 1.15,
                        ),
                      ),
                    ],
                  ],
                ],
              ),
            ),
            SizedBox(width: narrow ? 3.5 : 4.0),
          ],
          Container(
            width: 3.0,
            height: barHeight,
            decoration: BoxDecoration(
              color: barColor,
              borderRadius: BorderRadius.circular(1.5),
            ),
          ),
          SizedBox(width: narrow ? 4.0 : 4.5),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    if (tagLabel != null && tagTone != null) ...<Widget>[
                      _PreviewPill(
                        label: tagLabel,
                        tone: tagTone,
                        colors: colors,
                        fontSize: (narrow ? 7.5 : 8.5) * scale,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 4,
                          vertical: 1,
                        ),
                        dimmed: tagDimmed,
                      ),
                      const SizedBox(width: 4),
                    ],
                    Expanded(
                      child: Text(
                        item.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: (narrow ? 10.8 : 12.0) * scale,
                          fontWeight: FontWeight.w700,
                          height: 1.2,
                          color: titleColor,
                        ),
                      ),
                    ),
                  ],
                ),
                if (meta.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 2),
                  Text(
                    meta,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: (narrow ? 9.0 : 10.0) * scale,
                      height: 1.15,
                      color: metaColor,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ExamCountdownRow extends StatelessWidget {
  const _ExamCountdownRow({
    required this.exam,
    required this.style,
    required this.colors,
    required this.now,
    required this.narrow,
  });

  final WidgetUpcomingExam exam;
  final DesktopWidgetStyle style;
  final _PreviewColors colors;
  final DateTime now;
  final bool narrow;

  @override
  Widget build(BuildContext context) {
    final scale = style.fontScale;
    final days = _calendarDayDiff(
      now,
      DateTime.fromMillisecondsSinceEpoch(exam.startMs),
    );
    final countdown = days <= 0 ? '今天考试' : '还有 $days 天';
    final weekPart = exam.week > 0
        ? ' · 第${exam.week}周 ${_weekdayName(exam.weekday)}'
        : '';
    final prefix = style.showHeader ? '' : '近期考试 · ';
    final timePart = '${_shortMonthDay(exam.dateIso)} ${exam.timeLabel}'.trim();
    final meta = <String>[
      if (style.showTime && timePart.isNotEmpty) timePart,
      if (style.showLocation && exam.location.isNotEmpty) exam.location,
      if (style.showLocation && exam.seatNumber.isNotEmpty)
        '${exam.seatNumber}座',
    ].join(' · ');
    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(narrow ? 8 : 10),
      decoration: BoxDecoration(
        color: colors.examCardBg,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            '$prefix$countdown$weekPart',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: (narrow ? 9.2 : 10.0) * scale,
              fontWeight: FontWeight.w700,
              color: colors.examFg,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            exam.courseName,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: (narrow ? 11.5 : 13.0) * scale,
              fontWeight: FontWeight.w700,
              color: colors.primaryText,
            ),
          ),
          if (meta.isNotEmpty) ...<Widget>[
            const SizedBox(height: 3),
            Text(
              meta,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: (narrow ? 9.2 : 10.2) * scale,
                color: colors.secondaryText,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 2. 本周课表预览（对齐 WeekGridRemoteViewsBuilder，零横网格线 / 同构分栏与扣减）
// ---------------------------------------------------------------------------

class _WeekPreviewCard extends StatelessWidget {
  const _WeekPreviewCard({
    required this.style,
    required this.snapshot,
    required this.now,
    required this.colors,
    required this.width,
    required this.height,
  });

  final DesktopWidgetStyle style;
  final WidgetSnapshot? snapshot;
  final DateTime now;
  final _PreviewColors colors;
  final double width;
  final double height;

  @override
  Widget build(BuildContext context) {
    final compact = style.density == WidgetDensity.compact;
    final scale = style.fontScale;
    final hasVisibleCard = style.backgroundOpacity > 0.01;
    final clearance = WidgetPreviewSpec.cornerClearance(style);
    final padX = math.max(compact ? 6.0 : 9.0, clearance);
    final padTop = math.max(compact ? 5.5 : 8.5, clearance);
    final padBottom = hasVisibleCard ? math.max(4.0, clearance * 0.55) : 0.0;
    final vm = _resolveWeekForPreview(snapshot, style, now);

    if (!vm.signedIn || vm.isStale || vm.isTermEnded || vm.weekPlan == null) {
      final titleText = !vm.signedIn
          ? '轻触打开青科课表通登录'
          : vm.isStale
          ? '课表数据已过期'
          : vm.isTermEnded
          ? '本学期课程已结束'
          : '当前周暂无课表';
      final subText = vm.isStale
          ? '轻触打开青科课表通自动刷新'
          : vm.isTermEnded
          ? '切换新学期课表后自动展示'
          : '课表同步后自动展示整周网格';
      return _WidgetShellFrame(
        style: style,
        colors: colors,
        width: width,
        height: height,
        padding: EdgeInsets.fromLTRB(padX, padTop, padX, padBottom),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                titleText,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12 * scale,
                  fontWeight: FontWeight.w700,
                  color: colors.primaryText,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                subText,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 10.5 * scale,
                  color: colors.secondaryText,
                ),
              ),
            ],
          ),
        ),
      );
    }

    final weekPlan = vm.weekPlan!;
    final dayCount = vm.showWeekend ? 7 : 5;
    final maxSection = weekPlan.maxSection.clamp(
      WidgetPreviewSpec.minWeekSection,
      WidgetPreviewSpec.maxWeekSpan,
    );
    final axisWidth = WidgetPreviewSpec.weekAxisWidth(style.showTime, scale);
    final hasVisibleBlock = weekPlan.blocks.any(
      (b) =>
          b.day >= 1 &&
          b.day <= dayCount &&
          b.startPeriod >= 1 &&
          b.startPeriod <= maxSection,
    );

    return _WidgetShellFrame(
      style: style,
      colors: colors,
      width: width,
      height: height,
      padding: EdgeInsets.fromLTRB(padX, padTop, padX, padBottom),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (style.showHeader) ...<Widget>[
            Padding(
              padding: EdgeInsets.only(left: hasVisibleCard ? 2.5 : 0.0),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: <Widget>[
                  Text(
                    '第 ${weekPlan.week} 周',
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: 11 * scale,
                      fontWeight: FontWeight.w700,
                      color: colors.accent,
                    ),
                  ),
                  if (vm.dateRange.isNotEmpty) ...<Widget>[
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        vm.dateRange,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 9.2 * scale,
                          color: colors.secondaryText,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            SizedBox(height: compact ? 2.5 : 4.5),
          ],
          Row(
            children: <Widget>[
              if (style.showTime) SizedBox(width: axisWidth),
              for (var d = 1; d <= dayCount; d++)
                Expanded(
                  child: Center(
                    child: _WeekDayHeaderCell(
                      label: _shortWeekday(d),
                      isToday: vm.isCurrentWeek && d == vm.todayWeekday,
                      scale: scale,
                      colors: colors,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 2.5),
          Expanded(
            child: !hasVisibleBlock
                ? Center(
                    child: Text(
                      weekPlan.blocks.isEmpty ? '本周无课，好好休息' : '工作日无课，周末有安排',
                      style: TextStyle(
                        fontSize: 11.5 * scale,
                        color: colors.secondaryText,
                      ),
                    ),
                  )
                : LayoutBuilder(
                    builder: (context, constraints) => _buildGridBody(
                      constraints: constraints,
                      weekPlan: weekPlan,
                      vm: vm,
                      dayCount: dayCount,
                      maxSection: maxSection,
                      axisWidth: axisWidth,
                      compact: compact,
                      scale: scale,
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildGridBody({
    required BoxConstraints constraints,
    required WidgetWeekPlan weekPlan,
    required _WeekVm vm,
    required int dayCount,
    required int maxSection,
    required double axisWidth,
    required bool compact,
    required double scale,
  }) {
    final colWidth = (constraints.maxWidth - axisWidth) / dayCount;
    final rowHeight = constraints.maxHeight / maxSection;
    const outer = WidgetPreviewSpec.blockOuterPad;

    final byDay = List<List<WidgetWeekBlock>>.generate(
      dayCount + 1,
      (_) => <WidgetWeekBlock>[],
    );
    for (final block in weekPlan.blocks) {
      if (block.day >= 1 &&
          block.day <= dayCount &&
          block.startPeriod >= 1 &&
          block.startPeriod <= maxSection) {
        byDay[block.day].add(block);
      }
    }

    final positionedBlocks = <Widget>[];
    for (var d = 1; d <= dayCount; d++) {
      final clusters = WidgetPreviewSpec.buildWeekDayClusters(
        byDay[d],
        maxSection,
      );
      final dayLeft = axisWidth + (d - 1) * colWidth;
      for (final cluster in clusters) {
        final lanes = cluster.blocks.length == 1
            ? <List<WidgetWeekBlock>>[cluster.blocks]
            : WidgetPreviewSpec.buildConflictLanes(cluster.blocks, maxSection);
        final laneCount = math.max(1, lanes.length);
        final laneWidth = colWidth / laneCount;
        for (var laneIdx = 0; laneIdx < lanes.length; laneIdx++) {
          for (final block in lanes[laneIdx]) {
            final bStart = block.startPeriod.clamp(1, maxSection);
            final bEnd = block.endPeriod.clamp(bStart, maxSection);
            final span = bEnd - bStart + 1;
            positionedBlocks.add(
              Positioned(
                left: dayLeft + laneIdx * laneWidth + outer,
                width: math.max(0.0, laneWidth - outer * 2),
                top: (bStart - 1) * rowHeight + outer,
                height: math.max(0.0, span * rowHeight - outer * 2),
                child: _WeekPreviewBlockTile(
                  block: block,
                  style: style,
                  chip: block.isExam
                      ? CourseColor(colors.examCardBg, colors.examFg)
                      : colors.chipColor(block.colorIndex),
                  compact: compact,
                  rescheduleDotColor: colors.rescheduleDot,
                ),
              ),
            );
          }
        }
      }
    }

    return Stack(
      children: <Widget>[
        if (vm.isCurrentWeek &&
            vm.todayWeekday >= 1 &&
            vm.todayWeekday <= dayCount)
          Positioned(
            left: axisWidth + (vm.todayWeekday - 1) * colWidth,
            width: math.max(0.0, colWidth),
            top: 0,
            bottom: 0,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: colors.todayColumnHighlight,
                borderRadius: BorderRadius.circular(4),
              ),
            ),
          ),
        if (style.showTime)
          for (var p = 1; p <= maxSection; p++)
            Positioned(
              left: 0,
              width: axisWidth,
              top: (p - 1) * rowHeight,
              height: rowHeight,
              child: Center(
                child: Text(
                  '$p',
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: 8.0 * scale,
                    color: colors.secondaryText,
                  ),
                ),
              ),
            ),
        ...positionedBlocks,
      ],
    );
  }
}

class _WeekDayHeaderCell extends StatelessWidget {
  const _WeekDayHeaderCell({
    required this.label,
    required this.isToday,
    required this.scale,
    required this.colors,
  });

  final String label;
  final bool isToday;
  final double scale;
  final _PreviewColors colors;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5.5, vertical: 1.5),
      decoration: isToday
          ? BoxDecoration(
              color: colors.accentBg,
              borderRadius: BorderRadius.circular(4.5),
            )
          : null,
      child: Text(
        label,
        style: TextStyle(
          fontSize: 8.8 * scale,
          fontWeight: isToday ? FontWeight.w700 : FontWeight.w500,
          color: isToday ? colors.accent : colors.secondaryText,
        ),
      ),
    );
  }
}

class _WeekPreviewBlockTile extends StatelessWidget {
  const _WeekPreviewBlockTile({
    required this.block,
    required this.style,
    required this.chip,
    required this.compact,
    required this.rescheduleDotColor,
  });

  final WidgetWeekBlock block;
  final DesktopWidgetStyle style;
  final CourseColor chip;
  final bool compact;
  final Color rescheduleDotColor;

  @override
  Widget build(BuildContext context) {
    final scale = style.fontScale;
    final baseStyle = DefaultTextStyle.of(context).style;
    final titleStyle = baseStyle.merge(
      TextStyle(
        fontSize: (compact ? 8.0 : 8.8) * scale,
        height: 1.12,
        fontWeight: FontWeight.w700,
        letterSpacing: 0,
        color: chip.foreground,
      ),
    );
    final teacherStyle = baseStyle.merge(
      TextStyle(
        fontSize: (compact ? 6.8 : 7.4) * scale,
        height: 1.10,
        letterSpacing: 0,
        color: chip.foreground.withValues(alpha: 0xBD / 255.0),
      ),
    );
    final locationStyle = baseStyle.merge(
      TextStyle(
        fontSize: (compact ? 6.8 : 7.4) * scale,
        height: 1.10,
        letterSpacing: 0,
        color: chip.foreground.withValues(alpha: 0xCB / 255.0),
      ),
    );

    final titleText = block.isExam
        ? '考·${block.name.trim()}'
        : block.name.trim();
    final teacherText = block.isExam
        ? block.teacher.trim()
        : (style.showTeacher ? block.teacher.trim() : '');
    final locationText = style.showLocation ? block.location.trim() : '';
    const fieldGap = WidgetPreviewSpec.blockFieldGap;

    return Stack(
      children: <Widget>[
        Positioned.fill(
          child: Container(
            padding: const EdgeInsets.symmetric(
              horizontal: WidgetPreviewSpec.blockInnerPadH,
              vertical: WidgetPreviewSpec.blockInnerPadV,
            ),
            decoration: BoxDecoration(
              color: chip.background,
              borderRadius: BorderRadius.circular(5.5),
            ),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final plan = _solvePreviewBlockPlan(
                  titleText: titleText,
                  teacherText: teacherText,
                  locationText: locationText,
                  width: constraints.maxWidth,
                  height: constraints.maxHeight,
                  fieldGap: fieldGap,
                  titleStyle: titleStyle,
                  detailStyle: locationStyle,
                  textDirection: Directionality.of(context),
                  scaler: TextScaler.noScaling,
                );
                return ClipRect(
                  child: Center(
                    child: SizedBox(
                      width: constraints.maxWidth,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: <Widget>[
                          if (plan.titleLines > 0)
                            Text(
                              titleText,
                              maxLines: plan.titleLines,
                              textAlign: TextAlign.center,
                              overflow: TextOverflow.ellipsis,
                              style: titleStyle,
                            ),
                          if (plan.teacherLines > 0) ...<Widget>[
                            const SizedBox(height: fieldGap),
                            Text(
                              teacherText,
                              maxLines: plan.teacherLines,
                              textAlign: TextAlign.center,
                              overflow: TextOverflow.ellipsis,
                              style: teacherStyle,
                            ),
                          ],
                          if (plan.locationLines > 0) ...<Widget>[
                            const SizedBox(height: fieldGap),
                            Text(
                              locationText,
                              maxLines: plan.locationLines,
                              textAlign: TextAlign.center,
                              overflow: TextOverflow.ellipsis,
                              style: locationStyle,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
        if (block.rescheduled)
          Positioned(
            top: 2,
            right: 2,
            child: Container(
              width: 4.0,
              height: 4.0,
              decoration: BoxDecoration(
                color: rescheduleDotColor,
                shape: BoxShape.circle,
              ),
            ),
          ),
      ],
    );
  }
}

final _previewPlanCache =
    <Object, ({int titleLines, int teacherLines, int locationLines})>{};

({int titleLines, int teacherLines, int locationLines}) _solvePreviewBlockPlan({
  required String titleText,
  required String teacherText,
  required String locationText,
  required double width,
  required double height,
  required double fieldGap,
  required TextStyle titleStyle,
  required TextStyle detailStyle,
  required TextDirection textDirection,
  required TextScaler scaler,
}) {
  final cacheKey = (
    titleText,
    teacherText,
    locationText,
    (width * 2).round(),
    (height * 2).round(),
    (fieldGap * 10).round(),
    ((titleStyle.fontSize ?? 0) * 10).round(),
    ((detailStyle.fontSize ?? 0) * 10).round(),
    textDirection,
    scaler,
  );
  final cached = _previewPlanCache.remove(cacheKey);
  if (cached != null) {
    _previewPlanCache[cacheKey] = cached;
    return cached;
  }
  if (width <= 0 || height <= 0) {
    return (titleLines: 0, teacherLines: 0, locationLines: 0);
  }

  ({int lines, double lineH, double totalH}) measureAll(
    String text,
    TextStyle style,
  ) {
    if (text.isEmpty) return (lines: 0, lineH: 0, totalH: 0);
    final p = TextPainter(
      text: TextSpan(text: text, style: style),
      textAlign: TextAlign.center,
      textDirection: textDirection,
      textScaler: scaler,
    )..layout(maxWidth: width);
    final lines = math.max(1, p.computeLineMetrics().length);
    final totalH = p.height;
    p.dispose();
    return (lines: lines, lineH: totalH / lines, totalH: totalH);
  }

  final titleM = measureAll(titleText, titleStyle);
  final teacherM = measureAll(teacherText, detailStyle);
  final locationM = measureAll(locationText, detailStyle);

  final titleHCache = <int, double>{};
  final teacherHCache = <int, double>{};
  final locationHCache = <int, double>{};

  double fieldH(
    String text,
    TextStyle style,
    int maxLines,
    int needed,
    double fullH,
    Map<int, double> cache,
  ) {
    if (text.isEmpty || maxLines <= 0) return 0;
    if (maxLines >= needed) return fullH;
    return cache.putIfAbsent(maxLines, () {
      final p = TextPainter(
        text: TextSpan(text: text, style: style),
        textAlign: TextAlign.center,
        textDirection: textDirection,
        textScaler: scaler,
        maxLines: maxLines,
        ellipsis: '…',
      )..layout(maxWidth: width);
      final h = p.height;
      p.dispose();
      return h;
    });
  }

  var titleLines = titleM.lines;
  var teacherLines = teacherM.lines;
  var locationLines = locationM.lines;

  double used() {
    final fields =
        (titleLines > 0 ? 1 : 0) +
        (teacherLines > 0 ? 1 : 0) +
        (locationLines > 0 ? 1 : 0);
    final gaps = fields > 1 ? fields - 1 : 0;
    return fieldH(
          titleText,
          titleStyle,
          titleLines,
          titleM.lines,
          titleM.totalH,
          titleHCache,
        ) +
        fieldH(
          teacherText,
          detailStyle,
          teacherLines,
          teacherM.lines,
          teacherM.totalH,
          teacherHCache,
        ) +
        fieldH(
          locationText,
          detailStyle,
          locationLines,
          locationM.lines,
          locationM.totalH,
          locationHCache,
        ) +
        gaps * fieldGap;
  }

  bool fits() => used() <= height + 1e-4;

  while (!fits()) {
    if (titleLines > 1) {
      titleLines--;
    } else if (teacherLines > 0) {
      teacherLines = 0;
    } else if (locationLines > 1) {
      locationLines--;
    } else if (locationLines > 0) {
      locationLines = 0;
    } else if (titleLines > 0) {
      titleLines = 0;
    } else {
      break;
    }
  }

  var changed = true;
  while (changed) {
    changed = false;
    if (locationLines < locationM.lines) {
      locationLines++;
      if (fits()) {
        changed = true;
        continue;
      }
      locationLines--;
    }
    if (teacherLines < teacherM.lines) {
      final saved = teacherLines;
      teacherLines = teacherM.lines;
      if (fits()) {
        changed = true;
        continue;
      }
      teacherLines = saved;
    }
    if (titleLines < titleM.lines) {
      titleLines++;
      if (fits()) {
        changed = true;
        continue;
      }
      titleLines--;
    }
  }

  if (titleLines > 0 &&
      titleLines >= titleM.lines &&
      titleLines < 12 &&
      titleM.lineH > 0) {
    final rem = height - used();
    if (rem > titleM.lineH) {
      titleLines = math.min(12, titleLines + (rem / titleM.lineH).floor());
    }
  }

  final result = (
    titleLines: titleLines,
    teacherLines: teacherLines,
    locationLines: locationLines,
  );
  _previewPlanCache[cacheKey] = result;
  if (_previewPlanCache.length > 256) {
    _previewPlanCache.remove(_previewPlanCache.keys.first);
  }
  return result;
}

// ---------------------------------------------------------------------------
// 3. 下一节课预览（对齐 NextClassWidgetProvider.resolveLayoutSpec 全部断点）
// ---------------------------------------------------------------------------

class _NextLayoutSpec {
  const _NextLayoutSpec({
    required this.isStrip,
    required this.isUltraCompactStrip,
    required this.padH,
    required this.padV,
    required this.pillHPad,
    required this.pillVPad,
    required this.badgeSize,
    required this.titleSize,
    required this.timeSize,
    required this.subtitleSize,
    required this.badgeText,
    required this.stripTimeText,
  });

  final bool isStrip;
  final bool isUltraCompactStrip;
  final double padH;
  final double padV;
  final double pillHPad;
  final double pillVPad;
  final double badgeSize;
  final double titleSize;
  final double timeSize;
  final double subtitleSize;
  final String badgeText;
  final String stripTimeText;

  factory _NextLayoutSpec.resolve({
    required double width,
    required double height,
    required DesktopWidgetStyle style,
    required _NextVm vm,
  }) {
    final isStrip = height < 100;
    final isUltraCompactStrip = isStrip && width < 195;
    final isSpaciousTall = !isStrip && width >= 220;
    final scale = style.fontScale;
    final clearance = WidgetPreviewSpec.cornerClearance(style);

    final double padH;
    final double padV;
    if (isStrip) {
      final stripCornerH = style.backgroundOpacity <= 0.01
          ? 0.0
          : style.cornerRadius * 0.45;
      padH = math.max(isUltraCompactStrip ? 9.0 : 12.0, stripCornerH);
      padV = height < 60 ? 4.0 : 6.0;
    } else {
      padH = math.max(isSpaciousTall ? 14.0 : 12.0, clearance + 2.0);
      padV = math.max(height < 130 ? 8.5 : 11.0, clearance + 1.0);
    }

    String stripTime = '';
    if (isStrip && style.showTime) {
      if (vm.dateHint.isNotEmpty && vm.timeText.isNotEmpty) {
        final md = vm.dateHint.split(' ').first;
        final startHm = vm.timeText.split('-').first;
        stripTime = isUltraCompactStrip ? md : '$md $startHm';
      } else if (width < 170 && vm.timeText.contains('-')) {
        stripTime = vm.timeText.split('-').first;
      } else {
        stripTime = vm.timeText;
      }
    }

    return _NextLayoutSpec(
      isStrip: isStrip,
      isUltraCompactStrip: isUltraCompactStrip,
      padH: padH,
      padV: padV,
      pillHPad: isUltraCompactStrip ? 5.0 : (isStrip ? 6.0 : 7.0),
      pillVPad: isStrip ? 1.5 : 2.0,
      badgeSize: (isUltraCompactStrip ? 8.5 : (isStrip ? 9.0 : 9.5)) * scale,
      titleSize:
          (isUltraCompactStrip
              ? 11.5
              : isStrip
              ? 13.0
              : isSpaciousTall
              ? 15.0
              : 13.8) *
          scale,
      timeSize:
          (isUltraCompactStrip
              ? 9.5
              : isStrip
              ? 11.0
              : isSpaciousTall
              ? 12.5
              : 11.8) *
          scale,
      subtitleSize: (isUltraCompactStrip ? 9.5 : 10.5) * scale,
      badgeText: isUltraCompactStrip ? vm.shortBadge : vm.badge,
      stripTimeText: stripTime,
    );
  }
}

class _NextPreviewCard extends StatelessWidget {
  const _NextPreviewCard({
    required this.style,
    required this.snapshot,
    required this.now,
    required this.colors,
    required this.width,
    required this.height,
  });

  final DesktopWidgetStyle style;
  final WidgetSnapshot? snapshot;
  final DateTime now;
  final _PreviewColors colors;
  final double width;
  final double height;

  @override
  Widget build(BuildContext context) {
    final vm = _resolveNextForPreview(snapshot, style, now);
    final spec = _NextLayoutSpec.resolve(
      width: width,
      height: height,
      style: style,
      vm: vm,
    );
    final pillTone = switch (vm.statusKind) {
      _PreviewNextStatusKind.ongoing => _PreviewPillTone.ongoing,
      _PreviewNextStatusKind.today => _PreviewPillTone.accent,
      _PreviewNextStatusKind.tomorrow => _PreviewPillTone.tomorrow,
      _PreviewNextStatusKind.examOngoing ||
      _PreviewNextStatusKind.examUpcoming => _PreviewPillTone.exam,
      _PreviewNextStatusKind.empty ||
      _PreviewNextStatusKind.signedOut ||
      _PreviewNextStatusKind.stale => _PreviewPillTone.neutral,
    };
    final barColor = !vm.hasCourseAccent
        ? colors.neutralBar
        : vm.isExam
        ? colors.examFg
        : colors.chipColor(vm.colorIndex).foreground;
    final timeColor = switch (vm.statusKind) {
      _PreviewNextStatusKind.ongoing => colors.ongoingFg,
      _PreviewNextStatusKind.examOngoing ||
      _PreviewNextStatusKind.examUpcoming => colors.examFg,
      _PreviewNextStatusKind.tomorrow => colors.tomorrowFg,
      _ => colors.accent,
    };

    if (spec.isStrip) {
      return _WidgetShellFrame(
        style: style,
        colors: colors,
        width: width,
        height: height,
        padding: EdgeInsets.symmetric(
          horizontal: spec.padH,
          vertical: spec.padV,
        ),
        child: Center(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              Expanded(
                child: IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Container(
                        width: 3.5,
                        margin: const EdgeInsets.symmetric(vertical: 1.5),
                        decoration: BoxDecoration(
                          color: barColor,
                          borderRadius: BorderRadius.circular(1.75),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              vm.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: spec.titleSize,
                                fontWeight: FontWeight.w700,
                                height: 1.2,
                                color: colors.primaryText,
                              ),
                            ),
                            if (vm.subtitle.isNotEmpty) ...<Widget>[
                              const SizedBox(height: 2.5),
                              Text(
                                vm.subtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: spec.subtitleSize,
                                  height: 1.15,
                                  color: colors.secondaryText,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: <Widget>[
                  _PreviewPill(
                    label: spec.badgeText,
                    tone: pillTone,
                    colors: colors,
                    fontSize: spec.badgeSize,
                    padding: EdgeInsets.symmetric(
                      horizontal: spec.pillHPad,
                      vertical: spec.pillVPad,
                    ),
                  ),
                  if (spec.stripTimeText.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 3),
                    Text(
                      spec.stripTimeText,
                      maxLines: 1,
                      style: _monoTimeStyle(
                        fontSize: spec.timeSize,
                        color: timeColor,
                        height: 1.15,
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      );
    }

    return _WidgetShellFrame(
      style: style,
      colors: colors,
      width: width,
      height: height,
      padding: EdgeInsets.symmetric(horizontal: spec.padH, vertical: spec.padV),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              _PreviewPill(
                label: spec.badgeText,
                tone: pillTone,
                colors: colors,
                fontSize: spec.badgeSize,
                padding: EdgeInsets.symmetric(
                  horizontal: spec.pillHPad,
                  vertical: spec.pillVPad,
                ),
              ),
              if (vm.dateHint.isNotEmpty) ...<Widget>[
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    vm.dateHint,
                    maxLines: 1,
                    textAlign: TextAlign.right,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 9.5 * style.fontScale,
                      color: colors.secondaryText,
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 6),
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Container(
                  width: 3.5,
                  margin: const EdgeInsets.symmetric(vertical: 1.5),
                  decoration: BoxDecoration(
                    color: barColor,
                    borderRadius: BorderRadius.circular(1.75),
                  ),
                ),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    vm.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: spec.titleSize,
                      fontWeight: FontWeight.w700,
                      height: 1.15,
                      color: colors.primaryText,
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (style.showTime && vm.timeText.isNotEmpty) ...<Widget>[
            const SizedBox(height: 5),
            Text(
              vm.timeText,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: _monoTimeStyle(fontSize: spec.timeSize, color: timeColor),
            ),
          ],
          if (vm.subtitle.isNotEmpty) ...<Widget>[
            const SizedBox(height: 2.5),
            Text(
              vm.subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: spec.subtitleSize,
                color: colors.secondaryText,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 4. 视图模型解析（与 Android WidgetContentResolver.kt 1:1 同构）
// ---------------------------------------------------------------------------

class _TodayVm {
  const _TodayVm({
    this.signedIn = true,
    this.isStale = false,
    this.isTomorrow = false,
    this.badgeText = '',
    this.badgeTone = _PreviewPillTone.accent,
    this.headerTitle = '',
    this.headerRight = '',
    this.compactCue = '',
    this.items = const <WidgetTimelineItem>[],
    this.examBanner,
    this.emptyMessage = '',
  });

  final bool signedIn;
  final bool isStale;
  final bool isTomorrow;
  final String badgeText;
  final _PreviewPillTone badgeTone;
  final String headerTitle;
  final String headerRight;
  final String compactCue;
  final List<WidgetTimelineItem> items;
  final WidgetUpcomingExam? examBanner;
  final String emptyMessage;
}

class _NextVm {
  const _NextVm({
    required this.statusKind,
    required this.badge,
    required this.shortBadge,
    required this.title,
    this.timeText = '',
    this.dateHint = '',
    this.subtitle = '',
    this.colorIndex = -1,
    this.isExam = false,
    this.hasCourseAccent = false,
  });

  final _PreviewNextStatusKind statusKind;
  final String badge;
  final String shortBadge;
  final String title;
  final String timeText;
  final String dateHint;
  final String subtitle;
  final int colorIndex;
  final bool isExam;
  final bool hasCourseAccent;
}

class _WeekVm {
  const _WeekVm({
    required this.signedIn,
    this.isStale = false,
    this.isTermEnded = false,
    this.weekPlan,
    this.isCurrentWeek = false,
    required this.todayWeekday,
    required this.showWeekend,
    this.dateRange = '',
  });

  final bool signedIn;
  final bool isStale;
  final bool isTermEnded;
  final WidgetWeekPlan? weekPlan;
  final bool isCurrentWeek;
  final int todayWeekday;
  final bool showWeekend;
  final String dateRange;
}

_TodayVm _resolveTodayForPreview(
  WidgetSnapshot? snapshot,
  DesktopWidgetStyle style,
  DateTime now,
) {
  if (snapshot == null || !snapshot.signedIn) {
    return const _TodayVm(
      signedIn: false,
      badgeTone: _PreviewPillTone.neutral,
      headerTitle: '今日课表',
      headerRight: '未登录',
      emptyMessage: '打开青科课表通登录后自动同步课表',
    );
  }
  final today = DateTime(now.year, now.month, now.day);
  final tomorrow = DateTime(now.year, now.month, now.day + 1);
  final todayPlan = _findDayPlan(snapshot.days, formatIsoDate(today));
  final tomorrowPlan = _findDayPlan(snapshot.days, formatIsoDate(tomorrow));

  if (snapshot.days.isNotEmpty && todayPlan == null && tomorrowPlan == null) {
    return const _TodayVm(
      isStale: true,
      badgeText: '需刷新',
      badgeTone: _PreviewPillTone.neutral,
      headerTitle: '今日课表',
      emptyMessage: '课表数据已过期，轻触打开应用刷新',
    );
  }

  final nowMs = now.millisecondsSinceEpoch;
  bool allow(WidgetTimelineItem item) => style.showExams || !item.isExam;
  final todayAll = (todayPlan?.items ?? const <WidgetTimelineItem>[])
      .where(allow)
      .toList();
  final remainingToday = todayAll.where((i) => i.endMs > nowMs).toList();
  final visibleToday = style.finishedCourseMode == FinishedCourseMode.hide
      ? remainingToday
      : todayAll;
  final todayLabel = _weekAndWeekday(
    todayPlan?.week ?? 0,
    todayPlan?.weekday ?? today.weekday,
  );

  if (remainingToday.isNotEmpty) {
    final unit = remainingToday.every((i) => i.isExam) ? '场' : '节';
    return _TodayVm(
      headerTitle: todayLabel,
      headerRight: '剩${remainingToday.length}$unit',
      items: visibleToday,
    );
  }

  _TodayVm? tryExamBanner() {
    if (!style.showExams) return null;
    final nearest = _findNearestExam(snapshot.upcomingExams, now, nowMs);
    if (nearest == null) return null;
    final count = snapshot.upcomingExams.where((e) => e.endMs > nowMs).length;
    return _TodayVm(
      badgeText: '近期考试',
      badgeTone: _PreviewPillTone.exam,
      headerRight: '$count场待考',
      examBanner: nearest,
    );
  }

  if (!style.autoSwitchTomorrow) {
    if (todayAll.isNotEmpty) {
      return _TodayVm(
        headerTitle: todayLabel,
        headerRight: '已结束',
        items: visibleToday,
        emptyMessage: '今日课程已全部结束',
      );
    }
    return tryExamBanner() ??
        _TodayVm(
          headerTitle: todayLabel,
          headerRight: '无课',
          emptyMessage: '今日无课，好好休息',
        );
  }

  final tomorrowItems = (tomorrowPlan?.items ?? const <WidgetTimelineItem>[])
      .where(allow)
      .toList();
  if (tomorrowItems.isNotEmpty) {
    final tomorrowWd = tomorrowPlan?.weekday ?? tomorrow.weekday;
    final unit = tomorrowItems.every((i) => i.isExam) ? '场' : '节';
    return _TodayVm(
      isTomorrow: true,
      badgeText: '明日',
      badgeTone: _PreviewPillTone.tomorrow,
      headerTitle: _weekAndWeekday(tomorrowPlan?.week ?? 0, tomorrowWd),
      headerRight: '共${tomorrowItems.length}$unit',
      compactCue: '明日 · ${_weekdayName(tomorrowWd)}',
      items: tomorrowItems,
    );
  }

  return tryExamBanner() ??
      _TodayVm(
        headerTitle: todayLabel,
        headerRight: todayAll.isNotEmpty ? '已结束' : '无课',
        items: visibleToday,
        emptyMessage: todayAll.isNotEmpty ? '今日课程已全部结束，明日无课' : '今明两日无课，好好休息',
      );
}

_NextVm _resolveNextForPreview(
  WidgetSnapshot? snapshot,
  DesktopWidgetStyle style,
  DateTime now,
) {
  if (snapshot == null || !snapshot.signedIn) {
    return const _NextVm(
      statusKind: _PreviewNextStatusKind.signedOut,
      badge: '青科课表通',
      shortBadge: '未登录',
      title: '轻触登录同步课表',
      subtitle: '登录后自动显示下一节课',
    );
  }

  final today = DateTime(now.year, now.month, now.day);
  final tomorrow = DateTime(now.year, now.month, now.day + 1);
  final todayPlan = _findDayPlan(snapshot.days, formatIsoDate(today));
  final tomorrowPlan = _findDayPlan(snapshot.days, formatIsoDate(tomorrow));
  if (snapshot.days.isNotEmpty && todayPlan == null && tomorrowPlan == null) {
    return const _NextVm(
      statusKind: _PreviewNextStatusKind.stale,
      badge: '需刷新',
      shortBadge: '需刷新',
      title: '课表数据已过期',
      subtitle: '轻触打开青科课表通刷新',
    );
  }

  final nowMs = now.millisecondsSinceEpoch;
  bool allow(WidgetTimelineItem item) => style.showExams || !item.isExam;
  _NextVm fromItem(
    WidgetTimelineItem item, {
    required _PreviewNextStatusKind kind,
    required String badge,
    required String shortBadge,
  }) => _NextVm(
    statusKind: kind,
    badge: badge,
    shortBadge: shortBadge,
    title: item.title,
    timeText: _formatTimeRange(item.startLabel, item.endLabel),
    subtitle: _itemSubtitle(item, style),
    colorIndex: item.colorIndex,
    isExam: item.isExam,
    hasCourseAccent: true,
  );

  final todayItems = (todayPlan?.items ?? const <WidgetTimelineItem>[])
      .where(allow)
      .toList();
  for (final item in todayItems) {
    if (item.startMs <= nowMs && item.endMs > nowMs) {
      return fromItem(
        item,
        kind: item.isExam
            ? _PreviewNextStatusKind.examOngoing
            : _PreviewNextStatusKind.ongoing,
        badge: item.isExam ? '正在考试' : '正在上课',
        shortBadge: item.isExam ? '考试中' : '上课中',
      );
    }
  }
  for (final item in todayItems) {
    if (item.startMs > nowMs) {
      return fromItem(
        item,
        kind: item.isExam
            ? _PreviewNextStatusKind.examUpcoming
            : _PreviewNextStatusKind.today,
        badge: item.isExam ? '下一场考试' : '今日下一节',
        shortBadge: item.isExam ? '考试' : '下一节',
      );
    }
  }

  final tomorrowItems = (tomorrowPlan?.items ?? const <WidgetTimelineItem>[])
      .where(allow)
      .toList();
  if (tomorrowItems.isNotEmpty) {
    final item = tomorrowItems.first;
    return fromItem(
      item,
      kind: item.isExam
          ? _PreviewNextStatusKind.examUpcoming
          : _PreviewNextStatusKind.tomorrow,
      badge: item.isExam ? '明日考试' : '明日第一节',
      shortBadge: item.isExam ? '明考' : '明日',
    );
  }

  if (style.showExams) {
    final exam = _findNearestExam(snapshot.upcomingExams, now, nowMs);
    if (exam != null) {
      final days = _calendarDayDiff(
        now,
        DateTime.fromMillisecondsSinceEpoch(exam.startMs),
      );
      final datePart = _shortMonthDay(exam.dateIso);
      return _NextVm(
        statusKind: _PreviewNextStatusKind.examUpcoming,
        badge: days <= 0 ? '今天考试' : '考试倒计时 $days天',
        shortBadge: days <= 0 ? '今日考' : '$days天后考',
        title: exam.courseName,
        timeText: exam.timeLabel,
        dateHint: <String>[
          if (datePart.isNotEmpty) datePart,
          _weekdayName(exam.weekday),
        ].where((s) => s.isNotEmpty).join(' '),
        subtitle: <String>[
          if (style.showLocation && exam.location.isNotEmpty) exam.location,
          if (style.showLocation && exam.seatNumber.isNotEmpty)
            '${exam.seatNumber}座',
        ].join(' · '),
        colorIndex: exam.colorIndex,
        isExam: true,
        hasCourseAccent: true,
      );
    }
  }

  return const _NextVm(
    statusKind: _PreviewNextStatusKind.empty,
    badge: '日程空闲',
    shortBadge: '空闲',
    title: '近期暂无课程',
    subtitle: '今明两日无课，好好休息',
  );
}

_WeekVm _resolveWeekForPreview(
  WidgetSnapshot? snapshot,
  DesktopWidgetStyle style,
  DateTime now,
) {
  final today = DateTime(now.year, now.month, now.day);
  final todayWeekday = today.weekday;
  final fallbackWeekend = style.weekendMode == WeekendColumnMode.show;
  if (snapshot == null || !snapshot.signedIn || snapshot.weeks.isEmpty) {
    return _WeekVm(
      signedIn: snapshot?.signedIn ?? false,
      todayWeekday: todayWeekday,
      showWeekend: fallbackWeekend,
    );
  }
  final todayPlan = _findDayPlan(snapshot.days, formatIsoDate(today));
  final mondayIso = formatIsoDate(mondayOf(today));
  WidgetWeekPlan? matched;
  for (final w in snapshot.weeks) {
    if (w.startDateIso == mondayIso) {
      matched = w;
      break;
    }
  }
  final lastStart = snapshot.weeks.last.startDateIso;
  if (matched == null &&
      lastStart.isNotEmpty &&
      mondayIso.compareTo(lastStart) > 0) {
    final isFreshPostTerm =
        todayPlan != null && todayPlan.week > snapshot.maxWeek;
    return _WeekVm(
      signedIn: true,
      isStale: !isFreshPostTerm,
      isTermEnded: isFreshPostTerm,
      todayWeekday: todayWeekday,
      showWeekend: fallbackWeekend,
    );
  }
  final weekPlan = matched ?? snapshot.weeks.first;
  final showWeekend = switch (style.weekendMode) {
    WeekendColumnMode.show => true,
    WeekendColumnMode.hide => false,
    WeekendColumnMode.auto => weekPlan.blocks.any((b) => b.day >= 6),
  };
  final first = weekPlan.dayLabels.length >= 2
      ? weekPlan.dayLabels.first.trim()
      : '';
  final last = weekPlan.dayLabels.length >= 2
      ? weekPlan.dayLabels.last.trim()
      : '';
  return _WeekVm(
    signedIn: true,
    weekPlan: weekPlan,
    isCurrentWeek: weekPlan.startDateIso == mondayIso,
    todayWeekday: todayWeekday,
    showWeekend: showWeekend,
    dateRange: first.isNotEmpty && last.isNotEmpty ? '$first–$last' : '',
  );
}

WidgetDayPlan? _findDayPlan(List<WidgetDayPlan> days, String dateIso) {
  for (final day in days) {
    if (day.dateIso == dateIso) return day;
  }
  return null;
}

WidgetUpcomingExam? _findNearestExam(
  List<WidgetUpcomingExam> exams,
  DateTime now,
  int nowMs,
) {
  for (final exam in exams) {
    if (exam.startMs <= 0 || exam.endMs <= nowMs) continue;
    final days = _calendarDayDiff(
      now,
      DateTime.fromMillisecondsSinceEpoch(exam.startMs),
    );
    if (days <= widgetUpcomingExamWindowDays) return exam;
  }
  return null;
}

String _formatTimeRange(String startLabel, String endLabel) {
  final s = startLabel.trim();
  final e = endLabel.trim();
  if (s.isEmpty) return '';
  return e.isEmpty ? s : '$s-$e';
}

String _itemSubtitle(WidgetTimelineItem item, DesktopWidgetStyle style) =>
    <String>[
      if (style.showLocation && item.location.isNotEmpty) item.location,
      if (item.isExam && style.showLocation && item.seatNumber.isNotEmpty)
        '${item.seatNumber}座',
      if (!item.isExam && style.showTeacher && item.teacher.isNotEmpty)
        item.teacher,
    ].join(' · ');

String _weekAndWeekday(int week, int weekday) {
  final wd = _weekdayName(weekday);
  return week > 0 ? '第$week周 $wd' : wd;
}

String _shortMonthDay(String isoDate) {
  final parts = isoDate.split('-');
  if (parts.length != 3) return isoDate;
  final m = int.tryParse(parts[1]);
  final d = int.tryParse(parts[2]);
  return (m == null || d == null) ? isoDate : '$m/$d';
}

int _calendarDayDiff(DateTime from, DateTime to) => DateTime.utc(
  to.year,
  to.month,
  to.day,
).difference(DateTime.utc(from.year, from.month, from.day)).inDays;

String _weekdayName(int weekday) => const <String>[
  '',
  '周一',
  '周二',
  '周三',
  '周四',
  '周五',
  '周六',
  '周日',
][weekday.clamp(1, 7)];

String _shortWeekday(int weekday) =>
    const <String>['', '一', '二', '三', '四', '五', '六', '日'][weekday.clamp(1, 7)];

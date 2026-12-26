/// 课程块：浅底深字的彩色格子。
///
/// 颜色按课程名稳定取（见 [CoursePalette]），同一门课每周同色。
///
/// 排版规则（**高度与字号固定，只调整"各占几行"**）：
///  - 格子高度 = 节数 × 行高，字号固定，不做任何缩放；
///  - 内容水平、垂直居中，超出边界自动换行；
///  - 装不下时按「课程名 → 教师 → 地点」砍，课名最先被压成省略号、地点最后砍；
///  - 地点只显示房间号（`高密校区 M1-239` → `M1-239`）。
///
/// **不变量：预算用的 TextStyle 必须是 `Text` 渲染时实际生效的那一份。**
/// `Text` 会先 merge `DefaultTextStyle`（由此继承 Material 的 `letterSpacing`），
/// 系统开"粗体文字"时再 merge bold；`TextPainter` 两步都不做。漏掉这一步，
/// 测量会比真实渲染少算一行——表现为"有空间却省略"，或把行数用满后溢出。
/// 因此样式里统一显式 `letterSpacing: 0`，并把 merge 后的结果同时交给两边。
library;

import 'dart:collection' show LinkedHashMap;
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:zf_academic/zf_academic.dart';

import '../src/course_text.dart';
import '../theme/app_theme.dart';
import '../theme/course_palette.dart';

/// 单周共享的课程块样式与环境快照，由周视图计算一次并透传给所有 [CourseBlock]，
/// 避免每张卡片重复执行 7 次 InheritedWidget 查找、2 次 `TextStyle.merge` 与缓存键归一化。
class CourseBlockStyleSpec {
  const CourseBlockStyleSpec._({
    required this.baseTextStyle,
    required this.boldText,
    required this.textScaler,
    required this.textDirection,
    required this.locale,
    required this.textScale,
    required this.titleBaseStyle,
    required this.detailBaseStyle,
    required this.titleLayoutStyle,
    required this.detailLayoutStyle,
    required this.brightness,
    required this.surfaceContainerLowest,
    required this.warningStrong,
    required this.conflictBadge,
  });

  factory CourseBlockStyleSpec.of(
    BuildContext context, {
    required double textScale,
  }) {
    final scale = textScale.clamp(0.6, 2.0);
    final baseTextStyle = DefaultTextStyle.of(context).style;
    final boldText = MediaQuery.boldTextOf(context);
    var titleBaseStyle = baseTextStyle.merge(
      CourseBlock.titleStyle.copyWith(
        fontSize: CourseBlock.titleStyle.fontSize! * scale,
      ),
    );
    var detailBaseStyle = baseTextStyle.merge(
      CourseBlock.detailStyle.copyWith(
        fontSize: CourseBlock.detailStyle.fontSize! * scale,
      ),
    );
    if (boldText) {
      const boldOverride = TextStyle(fontWeight: FontWeight.bold);
      titleBaseStyle = titleBaseStyle.merge(boldOverride);
      detailBaseStyle = detailBaseStyle.merge(boldOverride);
    }
    final titleLayoutStyle = titleBaseStyle.copyWith(
      color: _BlockPlan._cacheDummyColor,
    );
    final detailLayoutStyle = detailBaseStyle.copyWith(
      color: _BlockPlan._cacheDummyColor,
    );
    final scheme = Theme.of(context).colorScheme;
    final appColors = AppColors.of(context);
    return CourseBlockStyleSpec._(
      baseTextStyle: baseTextStyle,
      boldText: boldText,
      textScaler: MediaQuery.textScalerOf(context),
      textDirection: Directionality.of(context),
      locale: Localizations.maybeLocaleOf(context),
      textScale: textScale,
      titleBaseStyle: titleBaseStyle,
      detailBaseStyle: detailBaseStyle,
      titleLayoutStyle: titleLayoutStyle,
      detailLayoutStyle: detailLayoutStyle,
      brightness: scheme.brightness,
      surfaceContainerLowest: scheme.surfaceContainerLowest,
      warningStrong: appColors.warningStrong,
      conflictBadge: appColors.conflictBadge,
    );
  }

  final TextStyle baseTextStyle;
  final bool boldText;
  final TextScaler textScaler;
  final TextDirection textDirection;
  final Locale? locale;
  final double textScale;
  final TextStyle titleBaseStyle;
  final TextStyle detailBaseStyle;
  final TextStyle titleLayoutStyle;
  final TextStyle detailLayoutStyle;
  final Brightness brightness;
  final Color surfaceContainerLowest;
  final Color warningStrong;
  final Color conflictBadge;
}

/// 从已渲染周课表收集的真实布局与排版参数快照，用于空闲帧精准预热邻近/全学期周的课程块排版缓存。
class CourseBlockLayoutSnapshot {
  CourseBlockLayoutSnapshot({
    required this.baseTextStyle,
    required this.boldText,
    required this.textScaler,
    required this.textDirection,
    required this.locale,
    required this.dayWidth,
    required this.rowHeight,
    required this.rows,
    required this.showTeacher,
    required this.showLocation,
    required this.textScale,
    TextStyle? titleLayoutStyle,
    TextStyle? detailLayoutStyle,
  }) : titleLayoutStyle =
           titleLayoutStyle ??
           _buildNormalizedStyle(
             baseTextStyle: baseTextStyle,
             template: CourseBlock.titleStyle,
             textScale: textScale,
             boldText: boldText,
           ),
       detailLayoutStyle =
           detailLayoutStyle ??
           _buildNormalizedStyle(
             baseTextStyle: baseTextStyle,
             template: CourseBlock.detailStyle,
             textScale: textScale,
             boldText: boldText,
           );

  /// 直接从已解析的 [CourseBlockStyleSpec] 构造布局快照，消除页面层的重复字段转发。
  factory CourseBlockLayoutSnapshot.fromStyleSpec(
    CourseBlockStyleSpec styleSpec, {
    required double dayWidth,
    required double rowHeight,
    required int rows,
    required bool showTeacher,
    required bool showLocation,
  }) => CourseBlockLayoutSnapshot(
    baseTextStyle: styleSpec.baseTextStyle,
    boldText: styleSpec.boldText,
    textScaler: styleSpec.textScaler,
    textDirection: styleSpec.textDirection,
    locale: styleSpec.locale,
    dayWidth: dayWidth,
    rowHeight: rowHeight,
    rows: rows,
    showTeacher: showTeacher,
    showLocation: showLocation,
    textScale: styleSpec.textScale,
    titleLayoutStyle: styleSpec.titleLayoutStyle,
    detailLayoutStyle: styleSpec.detailLayoutStyle,
  );

  static TextStyle _buildNormalizedStyle({
    required TextStyle baseTextStyle,
    required TextStyle template,
    required double textScale,
    required bool boldText,
  }) {
    final scale = textScale.clamp(0.6, 2.0);
    var merged = baseTextStyle.merge(
      template.copyWith(
        fontSize: template.fontSize! * scale,
        color: _BlockPlan._cacheDummyColor,
      ),
    );
    if (boldText) {
      merged = merged.merge(const TextStyle(fontWeight: FontWeight.bold));
    }
    return merged;
  }

  final TextStyle baseTextStyle;
  final bool boldText;
  final TextScaler textScaler;
  final TextDirection textDirection;
  final Locale? locale;
  final double dayWidth;
  final double rowHeight;
  final int rows;
  final bool showTeacher;
  final bool showLocation;
  final double textScale;
  final TextStyle titleLayoutStyle;
  final TextStyle detailLayoutStyle;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CourseBlockLayoutSnapshot &&
          other.baseTextStyle == baseTextStyle &&
          other.boldText == boldText &&
          other.textScaler == textScaler &&
          other.textDirection == textDirection &&
          other.locale == locale &&
          (other.dayWidth - dayWidth).abs() < 0.01 &&
          (other.rowHeight - rowHeight).abs() < 0.01 &&
          other.rows == rows &&
          other.showTeacher == showTeacher &&
          other.showLocation == showLocation &&
          (other.textScale - textScale).abs() < 0.001;

  @override
  int get hashCode => Object.hash(
    baseTextStyle,
    boldText,
    textScaler,
    textDirection,
    locale,
    (dayWidth * 100).round(),
    (rowHeight * 100).round(),
    rows,
    showTeacher,
    showLocation,
    (textScale * 1000).round(),
  );
}

class CourseBlock extends StatelessWidget {
  const CourseBlock({
    super.key,
    required this.entry,
    required this.onTap,
    this.onLongPress,
    this.showTeacher = true,
    this.showLocation = true,
    this.textScale = 1,
    this.conflict = false,
    this.extraOverlapCount = 0,
    this.showBottomStackLip,
    this.hasSyncConflict = false,
    this.isModified = false,
    this.isExam = false,
    this.coveredTopInset = 0,
    this.coveredBottomInset = 0,
    this.width,
    this.height,
    this.styleSpec,
  });

  final ScheduleEntry entry;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  /// 是否显示教师 / 上课地点（设置页可关，关了以后空间全给课程名）。
  final bool showTeacher;
  final bool showLocation;

  /// 卡片文字缩放：只乘在这几行字上，时间列与别处不受影响。
  final double textScale;

  /// 旧参数保留兼容；新体系请优先使用 [extraOverlapCount] 与 [hasSyncConflict]。
  final bool conflict;

  /// 同一时间重叠簇中其余折叠课程数（`> 0` 时渲染右上角 `+N` 胶囊）。
  final int extraOverlapCount;

  /// 是否在卡片底边绘制层叠阴影条；为 null 时默认随 `extraOverlapCount > 0`。
  final bool? showBottomStackLip;

  /// 是否存在未处理的数据同步冲突（琥珀色描边 + 左上角警示微标）。
  final bool hasSyncConflict;

  /// 是否经过用户手动修改/调课（右上/左上极轻角标）。
  final bool isModified;

  /// 是否为周课表考试卡片（暖橙语义色、左上角「考」徽标，副行常显真实考试时刻）。
  final bool isExam;

  /// 当卡片顶部/底部被上方重叠课程遮挡时，向遮挡卡片下方延伸的内边距：
  /// 被遮挡一侧自动取消圆角并把文字安全区内缩，呈现自然的物理压叠遮挡。
  final double coveredTopInset;
  final double coveredBottomInset;

  /// 可选外部已知尺寸：由课表网格直传时可完全跳过 [LayoutBuilder] 的二次布局构建开销。
  final double? width;
  final double? height;

  /// 可选周级预解析样式快照（缺省时回退到从当前 [BuildContext] 解析）。
  final CourseBlockStyleSpec? styleSpec;

  /// 显式锁定 letterSpacing: 0，避免合并 Material 3 DefaultTextStyle (bodyMedium)
  /// 时继承默认的 0.25 字间距导致测量与渲染宽度不一致。
  static const TextStyle titleStyle = TextStyle(
    fontSize: 11,
    height: 1.25,
    fontWeight: FontWeight.w500,
    letterSpacing: 0,
  );

  @visibleForTesting
  static int get debugBlockPlanSolveCountForTest => _BlockPlan.debugSolveCount;

  @visibleForTesting
  static int get debugTextLayoutCountForTest => _BlockPlan.debugTextLayoutCount;

  @visibleForTesting
  static void clearBlockPlanCacheForTest() {
    _BlockPlan.clearCache();
  }

  /// 统一卡片描边宽度口径（供 [build] 与邻近周预热共同复用，杜绝缓存失配）。
  static double borderWidthFor({
    required bool hasSyncConflict,
    required bool isExam,
  }) => hasSyncConflict ? 1.6 : (isExam ? 1.2 : 1.0);

  /// 按已渲染周视图快照的精确尺寸与文字样式，预先计算单条课程卡片的排版方案并写入缓存。
  static void prewarmEntry({
    required ScheduleEntry entry,
    required ({int index, int total}) slot,
    required CourseBlockLayoutSnapshot snapshot,
    double coveredTopInset = 0,
    double coveredBottomInset = 0,
    double? overrideHeight,
    bool hasSyncConflict = false,
    bool isExam = false,
    double? borderWidth,
  }) {
    if (entry.day < 1 || entry.day > 7) return;
    final start = entry.startPeriod < 1 ? 1 : entry.startPeriod;
    if (start > snapshot.rows) return;
    final end = entry.endPeriod > snapshot.rows
        ? snapshot.rows
        : entry.endPeriod;
    if (end < start) return;

    final effectiveBorderWidth =
        borderWidth ??
        borderWidthFor(hasSyncConflict: hasSyncConflict, isExam: isExam);
    final rawHeight = (end - start + 1) * snapshot.rowHeight - 4;
    const gap = 2.5;
    final cellWidth = snapshot.dayWidth - 4;
    final rawWidth = cellWidth / slot.total - (slot.total > 1 ? gap : 0);
    final outerWidth = rawWidth < 24 ? 24.0 : rawWidth;
    final outerHeight = overrideHeight ?? (rawHeight < 26 ? 26.0 : rawHeight);

    // 与 build() 保持像素同构：扣除内边距、描边以及被上方重叠卡片压住的内缩高度。
    final chromeInsetX = _paddingX * 2 + effectiveBorderWidth * 2;
    final chromeInsetY =
        _paddingY * 2 +
        effectiveBorderWidth * 2 +
        coveredTopInset +
        coveredBottomInset;
    final innerWidth = outerWidth - chromeInsetX;
    final innerHeight = outerHeight - chromeInsetY;
    if (innerWidth <= 0 || innerHeight <= 0) return;

    final location = !snapshot.showLocation || entry.location == null
        ? ''
        : (isExam ? entry.location!.trim() : roomOnly(entry.location!));
    final teacherText = isExam
        ? entry.teacher
        : (snapshot.showTeacher ? entry.teacher : null);

    _BlockPlan.solve(
      title: entry.name,
      teacher: teacherText,
      location: location,
      width: innerWidth,
      height: innerHeight,
      scaler: snapshot.textScaler,
      textDirection: snapshot.textDirection,
      locale: snapshot.locale,
      titleStyle: snapshot.titleLayoutStyle,
      detailStyle: snapshot.detailLayoutStyle,
      stylesNormalized: true,
    );
  }

  // 教师 / 地点比课名再小一号：课名是主信息，教师地点是次信息。
  static const TextStyle detailStyle = TextStyle(
    fontSize: 9,
    height: 1.2,
    letterSpacing: 0,
  );

  /// 水平 / 垂直内边距保持一致：竖着也不白占边，能多给文字一行是一行。
  static const double _paddingX = 3;
  static const double _paddingY = 3;
  static const double _gap = 2;

  @override
  Widget build(BuildContext context) {
    final spec =
        styleSpec ?? CourseBlockStyleSpec.of(context, textScale: textScale);
    final color = isExam
        ? CoursePalette.examOf(spec.brightness)
        : CoursePalette.of(entry.name, brightness: spec.brightness);
    final effectiveTitleStyle = spec.titleBaseStyle.copyWith(
      color: color.foreground,
    );
    final effectiveDetailStyle = spec.detailBaseStyle.copyWith(
      color: color.foreground.withValues(alpha: 0.72),
    );

    final location = !showLocation || entry.location == null
        ? ''
        : (isExam ? entry.location!.trim() : roomOnly(entry.location!));
    final teacherText = isExam
        ? entry.teacher
        : (showTeacher ? entry.teacher : null);
    final conflictColor = conflict ? spec.conflictBadge : null;
    final borderColor = hasSyncConflict
        ? spec.warningStrong
        : isExam
        ? color.foreground.withValues(alpha: 0.42)
        : color.border;
    final borderWidth = borderWidthFor(
      hasSyncConflict: hasSyncConflict,
      isExam: isExam,
    );

    Widget buildContent(double innerWidth, double innerHeight) {
      final plan = _BlockPlan.solve(
        title: entry.name,
        teacher: teacherText,
        location: location,
        width: innerWidth,
        height: innerHeight,
        scaler: spec.textScaler,
        textDirection: spec.textDirection,
        locale: spec.locale,
        titleStyle: spec.titleLayoutStyle,
        detailStyle: spec.detailLayoutStyle,
        stylesNormalized: true,
      );
      return ClipRect(
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              if (plan.titleLines > 0)
                Text(
                  entry.name,
                  maxLines: plan.titleLines,
                  textAlign: TextAlign.center,
                  overflow: TextOverflow.ellipsis,
                  style: effectiveTitleStyle,
                ),
              if (plan.teacherLines > 0 && teacherText != null) ...<Widget>[
                const SizedBox(height: _gap),
                Text(
                  teacherText,
                  maxLines: plan.teacherLines,
                  textAlign: TextAlign.center,
                  overflow: TextOverflow.ellipsis,
                  style: effectiveDetailStyle,
                ),
              ],
              if (plan.locationLines > 0) ...<Widget>[
                const SizedBox(height: _gap),
                Text(
                  location,
                  maxLines: plan.locationLines,
                  textAlign: TextAlign.center,
                  overflow: TextOverflow.ellipsis,
                  style: effectiveDetailStyle,
                ),
              ],
            ],
          ),
        ),
      );
    }

    final chromeInsetX = _paddingX * 2 + borderWidth * 2;
    final chromeInsetY =
        _paddingY * 2 + borderWidth * 2 + coveredTopInset + coveredBottomInset;
    final knownWidth = width;
    final knownHeight = height;
    final cardRadius = BorderRadius.vertical(
      top: coveredTopInset > 0 ? Radius.zero : const Radius.circular(8),
      bottom: coveredBottomInset > 0 ? Radius.zero : const Radius.circular(8),
    );

    final paddedContent = Padding(
      padding: EdgeInsets.fromLTRB(
        _paddingX + borderWidth,
        _paddingY + borderWidth + coveredTopInset,
        _paddingX + borderWidth,
        _paddingY + borderWidth + coveredBottomInset,
      ),
      child: knownWidth != null && knownHeight != null
          ? buildContent(
              math.max(0.0, knownWidth - chromeInsetX),
              math.max(0.0, knownHeight - chromeInsetY),
            )
          : LayoutBuilder(
              builder: (context, constraints) =>
                  buildContent(constraints.maxWidth, constraints.maxHeight),
            ),
    );

    final hasAnyBadge =
        extraOverlapCount > 0 ||
        isExam ||
        hasSyncConflict ||
        conflict ||
        isModified;

    final Widget cardBody = !hasAnyBadge
        ? paddedContent
        : Stack(
            children: <Widget>[
              Positioned.fill(child: paddedContent),
              if (extraOverlapCount > 0)
                Positioned(
                  top: 2,
                  right: 2,
                  child: Container(
                    key: const ValueKey<String>('course-overlap-badge'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: color.foreground.withValues(alpha: 0.85),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      '+$extraOverlapCount',
                      style: TextStyle(
                        fontSize: 8.5,
                        height: 1.1,
                        fontWeight: FontWeight.w700,
                        color: spec.surfaceContainerLowest,
                      ),
                    ),
                  ),
                ),
              if (isExam)
                Positioned(
                  top: 2,
                  left: 2,
                  child: Container(
                    key: const ValueKey<String>('course-exam-badge'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 3.5,
                      vertical: 0.5,
                    ),
                    decoration: BoxDecoration(
                      color: color.foreground.withValues(alpha: 0.90),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      '考',
                      style: TextStyle(
                        fontSize: 8,
                        height: 1.15,
                        fontWeight: FontWeight.w700,
                        color: spec.surfaceContainerLowest,
                      ),
                    ),
                  ),
                )
              else if (hasSyncConflict)
                Positioned(
                  top: 2,
                  left: 2,
                  child: Container(
                    key: const ValueKey<String>('course-sync-badge'),
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: spec.warningStrong,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: spec.surfaceContainerLowest,
                        width: 1,
                      ),
                    ),
                  ),
                )
              else if (conflict)
                Positioned(
                  top: 1,
                  left: 1,
                  child: Container(
                    key: const ValueKey<String>('course-conflict-badge'),
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: conflictColor,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: spec.surfaceContainerLowest,
                        width: 1,
                      ),
                    ),
                  ),
                )
              else if (isModified)
                Positioned(
                  top: 2,
                  left: 2,
                  child: Container(
                    width: 5,
                    height: 5,
                    decoration: BoxDecoration(
                      color: color.foreground.withValues(alpha: 0.55),
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
            ],
          );

    final card = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      onLongPress: onLongPress,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: color.background,
          borderRadius: cardRadius,
          border: Border.all(color: borderColor, width: borderWidth),
          boxShadow: extraOverlapCount > 0
              ? <BoxShadow>[
                  BoxShadow(
                    color: spec.brightness == Brightness.dark
                        ? const Color(0x42000000)
                        : const Color(0x1C000000),
                    blurRadius: 5,
                    offset: const Offset(0, 1.5),
                  ),
                ]
              : const <BoxShadow>[],
        ),
        child: cardBody,
      ),
    );

    final hasBottomLip = showBottomStackLip ?? (extraOverlapCount > 0);
    if (!hasBottomLip) return card;

    return Stack(
      clipBehavior: Clip.none,
      children: <Widget>[
        Positioned(
          left: 3,
          right: 3,
          bottom: -2.5,
          height: 6,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: color.foreground.withValues(alpha: 0.22),
              borderRadius: const BorderRadius.vertical(
                bottom: Radius.circular(6),
              ),
            ),
          ),
        ),
        Positioned.fill(child: card),
      ],
    );
  }
}

/// 每个字段各占几行。
///
/// 格子高度与字号都固定，能调的只有行数，依次做四步：
///  1. 按格宽量出各字段完整显示需要几行；
///  2. 装不下时按「课名 → 教师 → 地点」砍（课名最先被压成省略号，地点最后）；
///  3. 砍完若还有富余，按「地点 → 教师 → 课名」回填；
///  4. 最后把剩余高度还能容纳的行数补给课名，避免"下面有空间却显示省略号"。
///
/// 高度一律用与渲染同参的 `TextPainter` 实测，不用 `fontSize × height` 推算
/// （引擎会给每行 ascent/descent 取整，公式会算小）。
class _BlockPlan {
  const _BlockPlan({
    this.titleLines = 0,
    this.teacherLines = 0,
    this.locationLines = 0,
  });

  final int titleLines;
  final int teacherLines;
  final int locationLines;

  /// 仅用于消除 IEEE 754 双精度浮点加法的尾数误差（如 30.000000000000004 > 30.0）。
  static const double _epsilon = 1e-4;
  static const int _maxCacheEntries = 1536;
  static const int _maxFieldCacheEntries = 1024;
  static const Color _cacheDummyColor = Color(0xFF000000);
  static final LinkedHashMap<_BlockPlanCacheKey, _BlockPlan> _cache =
      LinkedHashMap<_BlockPlanCacheKey, _BlockPlan>();
  static final LinkedHashMap<_FieldMeasureKey, _FieldMetrics> _fieldCache =
      LinkedHashMap<_FieldMeasureKey, _FieldMetrics>();
  static int debugSolveCount = 0;
  static int debugTextLayoutCount = 0;

  static void clearCache() {
    _cache.clear();
    _fieldCache.clear();
    debugSolveCount = 0;
    debugTextLayoutCount = 0;
  }

  factory _BlockPlan.solve({
    required String title,
    required String? teacher,
    required String location,
    required double width,
    required double height,
    required TextScaler scaler,
    required TextDirection textDirection,
    required Locale? locale,
    required TextStyle titleStyle,
    required TextStyle detailStyle,
    bool stylesNormalized = false,
  }) {
    if (width <= 0 || height <= 0) {
      return const _BlockPlan();
    }

    final titleText = title.trim();
    final teacherText = teacher?.trim() ?? '';
    final locationText = location.trim();

    if (!width.isFinite || !height.isFinite) {
      debugSolveCount++;
      return _BlockPlan._compute(
        titleText: titleText,
        teacherText: teacherText,
        locationText: locationText,
        width: width,
        widthMilli: null,
        height: height,
        scaler: scaler,
        textDirection: textDirection,
        locale: locale,
        titleStyle: titleStyle,
        detailStyle: detailStyle,
      );
    }

    final widthMilli = (width * 1000).round();
    final titleLayoutStyle = stylesNormalized
        ? titleStyle
        : titleStyle.copyWith(color: _cacheDummyColor);
    final detailLayoutStyle = stylesNormalized
        ? detailStyle
        : detailStyle.copyWith(color: _cacheDummyColor);
    final key = _BlockPlanCacheKey(
      title: titleText,
      teacher: teacherText,
      location: locationText,
      widthMilli: widthMilli,
      heightMilli: (height * 1000).round(),
      scaler: scaler,
      textDirection: textDirection,
      locale: locale,
      titleLayoutStyle: titleLayoutStyle,
      detailLayoutStyle: detailLayoutStyle,
    );
    final cached = _cache.remove(key);
    if (cached != null) {
      _cache[key] = cached;
      return cached;
    }

    debugSolveCount++;
    final solved = _BlockPlan._compute(
      titleText: titleText,
      teacherText: teacherText,
      locationText: locationText,
      width: width,
      widthMilli: widthMilli,
      height: height,
      scaler: scaler,
      textDirection: textDirection,
      locale: locale,
      titleStyle: titleLayoutStyle,
      detailStyle: detailLayoutStyle,
    );
    if (_cache.length >= _maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
    _cache[key] = solved;
    return solved;
  }

  static _FieldMetrics _resolveFieldMetrics(
    String text,
    TextStyle layoutStyle,
    double width,
    int? widthMilli,
    TextScaler scaler,
    TextDirection textDirection,
    Locale? locale,
  ) {
    if (text.isEmpty) return _FieldMetrics.empty;
    if (widthMilli == null) {
      return _measure(text, layoutStyle, width, scaler, textDirection, locale);
    }
    final key = _FieldMeasureKey(
      text: text,
      widthMilli: widthMilli,
      scaler: scaler,
      textDirection: textDirection,
      locale: locale,
      layoutStyle: layoutStyle,
    );
    final cached = _fieldCache.remove(key);
    if (cached != null) {
      _fieldCache[key] = cached;
      return cached;
    }
    final measured = _measure(
      text,
      layoutStyle,
      width,
      scaler,
      textDirection,
      locale,
    );
    if (_fieldCache.length >= _maxFieldCacheEntries) {
      _fieldCache.remove(_fieldCache.keys.first);
    }
    _fieldCache[key] = measured;
    return measured;
  }

  factory _BlockPlan._compute({
    required String titleText,
    required String teacherText,
    required String locationText,
    required double width,
    required int? widthMilli,
    required double height,
    required TextScaler scaler,
    required TextDirection textDirection,
    required Locale? locale,
    required TextStyle titleStyle,
    required TextStyle detailStyle,
  }) {
    final titleMeasure = _resolveFieldMetrics(
      titleText,
      titleStyle,
      width,
      widthMilli,
      scaler,
      textDirection,
      locale,
    );
    final teacherMeasure = _resolveFieldMetrics(
      teacherText,
      detailStyle,
      width,
      widthMilli,
      scaler,
      textDirection,
      locale,
    );
    final locationMeasure = _resolveFieldMetrics(
      locationText,
      detailStyle,
      width,
      widthMilli,
      scaler,
      textDirection,
      locale,
    );

    var titleLines = titleMeasure.lines;
    var teacherLines = teacherMeasure.lines;
    var locationLines = locationMeasure.lines;

    final titleNeeded = titleLines;
    final teacherNeeded = teacherLines;
    final locationNeeded = locationLines;

    // 复用同宽同字号已测得的自然总高与截断行高（格子高度滑块拖动时不重复执行 TextPainter.layout），
    // 截断高度仍严格由同参 TextPainter 实测，严守四步求解零估算红线。
    double measureTitleHeight(int maxLines) {
      if (titleText.isEmpty || maxLines <= 0) return 0;
      if (maxLines >= titleNeeded) return titleMeasure.fullHeight;
      return titleMeasure.heightForTruncatedLines(
        maxLines,
        () => _fieldHeight(
          titleText,
          titleStyle,
          width,
          scaler,
          textDirection,
          locale,
          maxLines,
        ),
      );
    }

    double measureTeacherHeight(int maxLines) {
      if (teacherText.isEmpty || maxLines <= 0) return 0;
      if (maxLines >= teacherNeeded) return teacherMeasure.fullHeight;
      return teacherMeasure.heightForTruncatedLines(
        maxLines,
        () => _fieldHeight(
          teacherText,
          detailStyle,
          width,
          scaler,
          textDirection,
          locale,
          maxLines,
        ),
      );
    }

    double measureLocationHeight(int maxLines) {
      if (locationText.isEmpty || maxLines <= 0) return 0;
      if (maxLines >= locationNeeded) return locationMeasure.fullHeight;
      return locationMeasure.heightForTruncatedLines(
        maxLines,
        () => _fieldHeight(
          locationText,
          detailStyle,
          width,
          scaler,
          textDirection,
          locale,
          maxLines,
        ),
      );
    }

    double usedHeight() {
      final fields =
          (titleLines > 0 ? 1 : 0) +
          (teacherLines > 0 ? 1 : 0) +
          (locationLines > 0 ? 1 : 0);
      final gaps = fields > 1 ? fields - 1 : 0;
      return measureTitleHeight(titleLines) +
          measureTeacherHeight(teacherLines) +
          measureLocationHeight(locationLines) +
          gaps * CourseBlock._gap;
    }

    bool fits() => usedHeight() <= height + _epsilon;

    // 1) 砍：装不下时按「课程名（保底 1 行）→ 教师（整条让位）→ 地点 → 课程名清零」砍。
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

    // 2) 回填：按「地点 → 教师 → 课名」往回加行。
    var changed = true;
    while (changed) {
      changed = false;
      if (locationLines < locationNeeded) {
        locationLines++;
        if (fits()) {
          changed = true;
          continue;
        }
        locationLines--;
      }
      if (teacherLines < teacherNeeded) {
        final saved = teacherLines;
        teacherLines = teacherNeeded;
        if (fits()) {
          changed = true;
          continue;
        }
        teacherLines = saved;
      }
      if (titleLines < titleNeeded) {
        titleLines++;
        if (fits()) {
          changed = true;
          continue;
        }
        titleLines--;
      }
    }

    // 3) 释放富余纵向空间：如果课名已完整显示（titleLines == titleNeeded）且卡片纵向
    //    还有剩余空间，把剩余高度能容纳的额外行数也赋予 titleLines（作为 maxLines 上限）。
    //    因为 Column 是 MainAxisSize.min，放宽 maxLines 不会改变正常 1 行的渲染高度与居中，
    //    但能彻底兜底任何亚像素临界宽度下的换行需求，防止有空间却出省略号。
    if (titleLines > 0 &&
        titleLines >= titleNeeded &&
        titleMeasure.lineHeight > 0) {
      final remaining = height - usedHeight();
      if (remaining > titleMeasure.lineHeight) {
        final extraLines = (remaining / titleMeasure.lineHeight).floor();
        titleLines += extraLines;
      }
    }

    return _BlockPlan(
      titleLines: titleLines,
      teacherLines: teacherLines,
      locationLines: locationLines,
    );
  }

  static double _fieldHeight(
    String text,
    TextStyle style,
    double width,
    TextScaler scaler,
    TextDirection textDirection,
    Locale? locale,
    int maxLines,
  ) {
    debugTextLayoutCount++;
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textAlign: TextAlign.center,
      textDirection: textDirection,
      textScaler: scaler,
      locale: locale,
      maxLines: maxLines,
      ellipsis: '…',
    )..layout(maxWidth: width);
    final h = painter.height;
    painter.dispose();
    return h;
  }

  static _FieldMetrics _measure(
    String text,
    TextStyle style,
    double width,
    TextScaler scaler,
    TextDirection textDirection,
    Locale? locale,
  ) {
    debugTextLayoutCount++;
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textAlign: TextAlign.center,
      textDirection: textDirection,
      textScaler: scaler,
      locale: locale,
    )..layout(maxWidth: width);
    final fullHeight = painter.height;
    final lines = math.max(1, painter.computeLineMetrics().length);
    final lineHeight = fullHeight / lines;
    painter.dispose();
    return _FieldMetrics(
      lines: lines,
      lineHeight: lineHeight,
      fullHeight: fullHeight,
    );
  }
}

/// 单字段在固定宽度与字号下的精确 `TextPainter` 测量结果（与卡片高度无关）。
final class _FieldMetrics {
  _FieldMetrics({
    required this.lines,
    required this.lineHeight,
    required this.fullHeight,
  });

  static final _FieldMetrics empty = _FieldMetrics(
    lines: 0,
    lineHeight: 0.0,
    fullHeight: 0.0,
  );

  final int lines;
  final double lineHeight;
  final double fullHeight;
  Map<int, double>? _truncatedHeights;

  double heightForTruncatedLines(int maxLines, double Function() measure) {
    final cache = _truncatedHeights ??= <int, double>{};
    return cache.putIfAbsent(maxLines, measure);
  }
}

final class _FieldMeasureKey {
  const _FieldMeasureKey({
    required this.text,
    required this.widthMilli,
    required this.scaler,
    required this.textDirection,
    required this.locale,
    required this.layoutStyle,
  });

  final String text;
  final int widthMilli;
  final TextScaler scaler;
  final TextDirection textDirection;
  final Locale? locale;
  final TextStyle layoutStyle;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _FieldMeasureKey &&
          other.text == text &&
          other.widthMilli == widthMilli &&
          other.scaler == scaler &&
          other.textDirection == textDirection &&
          other.locale == locale &&
          other.layoutStyle == layoutStyle;

  @override
  int get hashCode =>
      Object.hash(text, widthMilli, scaler, textDirection, locale, layoutStyle);
}

final class _BlockPlanCacheKey {
  const _BlockPlanCacheKey({
    required this.title,
    required this.teacher,
    required this.location,
    required this.widthMilli,
    required this.heightMilli,
    required this.scaler,
    required this.textDirection,
    required this.locale,
    required this.titleLayoutStyle,
    required this.detailLayoutStyle,
  });

  final String title;
  final String teacher;
  final String location;
  final int widthMilli;
  final int heightMilli;
  final TextScaler scaler;
  final TextDirection textDirection;
  final Locale? locale;
  final TextStyle titleLayoutStyle;
  final TextStyle detailLayoutStyle;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _BlockPlanCacheKey &&
          other.title == title &&
          other.teacher == teacher &&
          other.location == location &&
          other.widthMilli == widthMilli &&
          other.heightMilli == heightMilli &&
          other.scaler == scaler &&
          other.textDirection == textDirection &&
          other.locale == locale &&
          other.titleLayoutStyle == titleLayoutStyle &&
          other.detailLayoutStyle == detailLayoutStyle;

  @override
  int get hashCode => Object.hash(
    title,
    teacher,
    location,
    widthMilli,
    heightMilli,
    scaler,
    textDirection,
    locale,
    titleLayoutStyle,
    detailLayoutStyle,
  );
}

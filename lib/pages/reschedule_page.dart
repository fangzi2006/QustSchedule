/// 课表改动与调休管理页：集中展示并编辑放假/整天调课、单课与整课修改、自建课程与同步冲突。
library;

import 'package:flutter/material.dart';

import '../src/app_model.dart';
import '../src/route_settled.dart';
import '../src/schedule_engine/schedule_overlay.dart';
import '../theme/app_theme.dart';
import '../widgets/app_snack_bar.dart';
import '../widgets/course_detail_sheet.dart' show compressWeeks, kDayLabels;
import '../widgets/course_editor_sheet.dart';
import '../widgets/overlap_and_conflict_sheets.dart';
import '../widgets/section_title.dart';
import '../widgets/tactile_button.dart';

class ReschedulePage extends StatefulWidget {
  const ReschedulePage({super.key, required this.model});

  final AppModel model;

  @override
  State<ReschedulePage> createState() => _ReschedulePageState();
}

class _ReschedulePageState extends State<ReschedulePage> {
  late Listenable _pageListenable;

  AppModel get model => widget.model;

  @override
  void initState() {
    super.initState();
    _pageListenable = Listenable.merge(<Listenable>[
      model.scheduleOverlay,
      model.scheduleState,
    ]);
  }

  @override
  void didUpdateWidget(covariant ReschedulePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.model != widget.model) {
      _pageListenable = Listenable.merge(<Listenable>[
        model.scheduleOverlay,
        model.scheduleState,
      ]);
    }
  }

  String _shortIso(String iso) {
    final dt = DateTime.tryParse(iso);
    if (dt == null) return iso;
    return '${dt.month}月${dt.day}日 周${kDayLabels[dt.weekday - 1]}';
  }

  Future<void> _removeWithUndo(
    Future<void> Function() action,
    String message,
  ) async {
    await action();
    if (!mounted) return;
    showAppSnackBar(
      context,
      message: message,
      action: SnackBarAction(
        label: '撤销',
        onPressed: () => model.scheduleOverlay.undoLastChange(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final colors = AppColors.of(context);

    return ListenableBuilder(
      listenable: _pageListenable,
      builder: (context, _) {
        final overlay = model.scheduleOverlay.overlay;
        final blockedSync = model.scheduleState.blockedSyncDecision;
        final conflicts = overlay.unresolvedConflicts;
        final dayRules = overlay.dayOverrides;
        final coursePatches = overlay.coursePatches;
        final lessonPatches = overlay.lessonPatches;
        final customCourses = overlay.customCourses;
        final isEmpty =
            blockedSync == null &&
            conflicts.isEmpty &&
            dayRules.isEmpty &&
            coursePatches.isEmpty &&
            lessonPatches.isEmpty &&
            customCourses.isEmpty;

        return Scaffold(
          appBar: TactileAppBar(
            leading: const TactileBackButton(),
            title: const Text('调课与日程'),
            actions: <Widget>[
              if (!isEmpty)
                Padding(
                  padding: const EdgeInsets.only(right: 10),
                  child: TactileIconButton(
                    icon: const Icon(Icons.restore_rounded),
                    tooltip: '清空全部修改',
                    onPressed: () async {
                      final ok = await showDialog<bool>(
                        context: context,
                        builder: (ctx) => AlertDialog(
                          title: const Text('还原全部修改？'),
                          content: const Text(
                            '将清空本学期的放假、调课、单课修改与自建课程，恢复教务原始课表。',
                          ),
                          actions: <Widget>[
                            TactileActionButton(
                              variant: TactileActionVariant.text,
                              onPressed: () => Navigator.of(ctx).pop(false),
                              label: const Text('取消'),
                            ),
                            TactileActionButton(
                              variant: TactileActionVariant.filled,
                              onPressed: () => Navigator.of(ctx).pop(true),
                              label: const Text('还原'),
                            ),
                          ],
                        ),
                      );
                      if (ok != true || !context.mounted) return;
                      await model.scheduleOverlay.clearAllModifications();
                      if (!context.mounted) return;
                      showAppSnackBar(
                        context,
                        message: '已清空本学期全部本地修改',
                        action: SnackBarAction(
                          label: '撤销',
                          onPressed: () =>
                              model.scheduleOverlay.undoLastChange(),
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
          body: isEmpty
              ? const _EmptyState()
              : TransitionCacheExtentBuilder(
                  builder: (context, scrollCacheExtent) => ListView(
                    scrollCacheExtent: scrollCacheExtent,
                    addAutomaticKeepAlives: false,
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 96),
                    children: <Widget>[
                      if (blockedSync != null) ...<Widget>[
                        Card(
                          color: colors.warningBannerBg,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(AppRadius.card),
                            side: BorderSide(color: colors.warningBannerBorder),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.all(14),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Text(
                                  '上次同步已被熔断保护',
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    fontWeight: FontWeight.w600,
                                    color: colors.onWarningBanner,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  blockedSync.reason,
                                  style: theme.textTheme.bodySmall,
                                ),
                                const SizedBox(height: 10),
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.end,
                                  children: <Widget>[
                                    TactileActionButton(
                                      variant: TactileActionVariant.text,
                                      onPressed: () => model.scheduleState
                                          .clearBlockedSync(),
                                      label: const Text('保留本地'),
                                    ),
                                    const SizedBox(width: 8),
                                    TactileActionButton(
                                      variant: TactileActionVariant.filled,
                                      onPressed: () => model.applyBlockedSync(),
                                      label: const Text('强制应用'),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                      ],
                      if (conflicts.isNotEmpty) ...<Widget>[
                        Card(
                          color: colors.warningBannerBg,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(AppRadius.card),
                            side: BorderSide(color: colors.warningBannerBorder),
                          ),
                          child: ListTile(
                            leading: Icon(
                              Icons.sync_problem_rounded,
                              color: colors.onWarningBanner,
                            ),
                            title: Text(
                              '${conflicts.length} 项教务同步变动待处理',
                              style: TextStyle(
                                fontWeight: FontWeight.w600,
                                color: colors.onWarningBanner,
                              ),
                            ),
                            subtitle: const Text('点击对比教务最新安排与你的修改'),
                            trailing: const Icon(Icons.chevron_right_rounded),
                            onTap: () => showSyncConflictCenterSheet(
                              context,
                              model: model,
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                      ],
                      if (dayRules.isNotEmpty) ...<Widget>[
                        const Padding(
                          padding: EdgeInsets.fromLTRB(8, 4, 8, 6),
                          child: SectionTitle('放假与整天调课'),
                        ),
                        for (final rule in dayRules)
                          Card(
                            child: ListTile(
                              leading: _ModeBadge(
                                label: rule.mode == DayOverrideMode.holiday
                                    ? '假'
                                    : '调',
                                color: rule.mode == DayOverrideMode.holiday
                                    ? colors.success
                                    : scheme.primary,
                              ),
                              title: Text(
                                rule.mode == DayOverrideMode.holiday
                                    ? (rule.startDateIso ==
                                              rule.effectiveEndDateIso
                                          ? _shortIso(rule.startDateIso)
                                          : '${_shortIso(rule.startDateIso)} – ${_shortIso(rule.effectiveEndDateIso)}')
                                    : '${_shortIso(rule.startDateIso)}  →  ${_shortIso(rule.targetDateIso ?? '')}',
                              ),
                              subtitle: Text(
                                rule.mode == DayOverrideMode.holiday
                                    ? '放假停课'
                                    : '整天调课',
                              ),
                              trailing: TactileIconButton(
                                icon: const Icon(Icons.delete_outline_rounded),
                                size: 32,
                                iconSize: 18,
                                surfaceStyle: TactileSurfaceStyle.tinted,
                                tooltip: '删除',
                                onPressed: () => _removeWithUndo(
                                  () => model.scheduleOverlay.removeDayOverride(
                                    rule.id,
                                  ),
                                  '已删除放假/调课规则',
                                ),
                              ),
                              onTap: () => showDayOverrideEditorSheet(
                                context,
                                model: model,
                                initial: rule,
                              ),
                            ),
                          ),
                        const SizedBox(height: 12),
                      ],
                      if (lessonPatches.isNotEmpty ||
                          coursePatches.isNotEmpty) ...<Widget>[
                        const Padding(
                          padding: EdgeInsets.fromLTRB(8, 4, 8, 6),
                          child: SectionTitle('单课与整课修改'),
                        ),
                        for (final lp in lessonPatches)
                          Card(
                            child: ListTile(
                              title: Text(
                                '${lp.name ?? lp.baseSnapshot.name} · 第${lp.origin.week}周',
                              ),
                              subtitle: Text(_describeLessonPatch(lp)),
                              trailing: _buildRestoreButton(
                                label: lp.hidden ? '恢复' : '还原',
                                onPressed: () => _removeWithUndo(
                                  () => model.scheduleOverlay.removeLessonPatch(
                                    lp.id,
                                  ),
                                  lp.hidden ? '已恢复该次课程' : '已还原该次课程修改',
                                ),
                              ),
                            ),
                          ),
                        for (final cp in coursePatches)
                          Card(
                            child: ListTile(
                              title: Text(
                                '${cp.name ?? cp.baseName ?? cp.courseUid} · 整门课',
                              ),
                              subtitle: Text(_describeCoursePatch(cp)),
                              trailing: _buildRestoreButton(
                                label: cp.hidden ? '恢复' : '还原',
                                onPressed: () => _removeWithUndo(
                                  () => model.scheduleOverlay.removeCoursePatch(
                                    cp.courseUid,
                                  ),
                                  cp.hidden ? '已恢复整门课程' : '已还原整门课程修改',
                                ),
                              ),
                            ),
                          ),
                        const SizedBox(height: 12),
                      ],
                      if (customCourses.isNotEmpty) ...<Widget>[
                        const Padding(
                          padding: EdgeInsets.fromLTRB(8, 4, 8, 6),
                          child: SectionTitle('自定义课程与日程'),
                        ),
                        for (final c in customCourses)
                          Card(
                            child: ListTile(
                              leading: _ModeBadge(
                                label: c.followDayOverride ? '课' : '日',
                                color: c.followDayOverride
                                    ? scheme.tertiary
                                    : scheme.secondary,
                              ),
                              title: Text(c.name),
                              subtitle: Text(
                                '周${kDayLabels[c.day - 1]} 第${c.startPeriod}-${c.endPeriod}节 · ${compressWeeks(c.weeks)}',
                              ),
                              trailing: TactileIconButton(
                                icon: const Icon(Icons.delete_outline_rounded),
                                size: 32,
                                iconSize: 18,
                                surfaceStyle: TactileSurfaceStyle.tinted,
                                tooltip: '删除',
                                onPressed: () => _removeWithUndo(
                                  () => model.scheduleOverlay
                                      .removeCustomCourse(c.id),
                                  '已删除「${c.name}」',
                                ),
                              ),
                              onTap: () => showCustomCourseEditorSheet(
                                context,
                                model: model,
                                initial: c,
                              ),
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
          floatingActionButton: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              TactileActionButton(
                variant: TactileActionVariant.tonal,
                onPressed: () =>
                    showCustomCourseEditorSheet(context, model: model),
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('加课程'),
              ),
              const SizedBox(width: 10),
              TactileActionButton(
                variant: TactileActionVariant.filled,
                onPressed: () =>
                    showDayOverrideEditorSheet(context, model: model),
                icon: const Icon(Icons.swap_horiz_rounded, size: 18),
                label: const Text('放假 / 调课'),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildRestoreButton({
    required String label,
    required VoidCallback onPressed,
  }) => TactileActionButton(
    variant: TactileActionVariant.text,
    padding: EdgeInsets.zero,
    minimumSize: const Size(32, 32),
    visualDensity: VisualDensity.standard,
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    onPressed: onPressed,
    label: Text(label),
  );

  String _describeCoursePatch(CoursePatch cp) {
    if (cp.hidden) return '已整门隐藏';
    final parts = <String>[
      if (cp.location != null) '地点：${cp.location}',
      if (cp.teacher != null) '教师：${cp.teacher}',
      if (cp.name != null) '改名：${cp.name}',
      if (cp.note != null && cp.note!.isNotEmpty) '备注：${cp.note}',
    ];
    return parts.isEmpty ? '已修改' : parts.join(' · ');
  }

  String _describeLessonPatch(LessonPatch lp) {
    if (lp.hidden) {
      return '已隐藏（原周${kDayLabels[lp.origin.day - 1]} ${lp.origin.startPeriod}-${lp.origin.endPeriod}节）';
    }
    final parts = <String>[];
    if (lp.hasTimeChange) {
      final tw = lp.targetWeek ?? lp.origin.week;
      final td = lp.targetDay ?? lp.origin.day;
      final ts = lp.targetStartPeriod ?? lp.origin.startPeriod;
      final te = lp.targetEndPeriod ?? lp.origin.endPeriod;
      parts.add('改至第$tw周 周${kDayLabels[td - 1]} $ts-$te节');
    }
    if (lp.location != null) parts.add('地点：${lp.location}');
    if (lp.teacher != null) parts.add('教师：${lp.teacher}');
    if (lp.name != null) parts.add('改名：${lp.name}');
    if (lp.note != null && lp.note!.isNotEmpty) parts.add('备注：${lp.note}');
    return parts.isEmpty ? '已修改' : parts.join(' · ');
  }
}

class _ModeBadge extends StatelessWidget {
  const _ModeBadge({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    width: 30,
    height: 30,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.14),
      borderRadius: BorderRadius.circular(AppRadius.small),
    ),
    child: Text(
      label,
      style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: color),
    ),
  );
}

class _EmptyState extends StatelessWidget {
  const _EmptyState();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(Icons.event_note_rounded, size: 44, color: theme.hintColor),
          const SizedBox(height: 12),
          Text('暂无调课与自定义记录', style: theme.textTheme.titleMedium),
          const SizedBox(height: 6),
          Text(
            '可点右下角添加放假/调课，或在课表上直接点课程编辑',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.hintColor),
          ),
        ],
      ),
    );
  }
}

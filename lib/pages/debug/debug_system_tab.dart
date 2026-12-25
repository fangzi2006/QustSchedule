part of '../debug_page.dart';

class _ReminderAndWidgetTab extends StatefulWidget {
  const _ReminderAndWidgetTab({
    required this.snapshot,
    required this.reminders,
    required this.desktopWidgets,
    required this.onResample,
    required this.showDestructiveTools,
  });

  final DiagnosticSnapshot snapshot;
  final ReminderService? reminders;
  final DesktopWidgetService? desktopWidgets;
  final Future<void> Function() onResample;
  final bool showDestructiveTools;

  @override
  State<_ReminderAndWidgetTab> createState() => _ReminderAndWidgetTabState();
}

class _ReminderAndWidgetTabState extends State<_ReminderAndWidgetTab> {
  Object? _memoKey;
  ReminderPlan? _memoReminderPlan;
  WidgetSnapshot? _memoWidgetSnapshot;

  void _syncMemo(AppModel model) {
    final schedule = model.scheduleState.schedule;
    final termStart = model.scheduleState.termStart;
    final currentExams = schedule == null
        ? const <ExamItem>[]
        : model.academic.currentTermExamsFor(schedule.termId);
    final nextKey = Object.hash(
      schedule,
      termStart,
      model.scheduleState.maxWeek,
      model.scheduleOverlay.revision,
      model.prefs.timetableVersion,
      model.prefs.reminderLeadMinutes,
      model.prefs.reminderStyle,
      model.prefs.widgetConfig,
      model.prefs.showExamsInSchedule,
      widget.snapshot.reminderPlan?.fingerprint,
      widget.desktopWidgets?.lastSnapshot?.fingerprint,
      Object.hashAll(currentExams),
    );
    if (nextKey == _memoKey) return;
    _memoKey = nextKey;

    // Android 复用 snapshot.reminderPlan；桌面沙盒无 ReminderService 时就地推演预览（按源键记忆化）。
    _memoReminderPlan =
        widget.snapshot.reminderPlan ??
        ((schedule != null && termStart != null)
            ? planCourseReminders(
                entries: schedule.entries,
                termStart: termStart,
                timetables: model.prefs.timetables,
                sectionCounts: model.prefs.sectionCounts,
                now: DateTime.now(),
                leadMinutes: model.prefs.reminderLeadMinutes,
                maxWeek: model.scheduleState.maxWeek,
                overlay: model.scheduleOverlay.overlay,
                termId: schedule.termId,
                style: model.prefs.reminderStyle,
              )
            : null);

    _memoWidgetSnapshot =
        widget.desktopWidgets?.lastSnapshot ??
        widget.desktopWidgets?.buildSnapshot() ??
        ((schedule != null && termStart != null)
            ? buildWidgetSnapshot(
                termId: schedule.termId,
                entries: schedule.entries,
                termStart: termStart,
                timetables: model.prefs.timetables,
                sectionCounts: model.prefs.sectionCounts,
                maxWeek: model.scheduleState.maxWeek,
                styles: model.prefs.widgetConfig,
                now: DateTime.now(),
                overlay: model.scheduleOverlay.overlay,
                exams: currentExams,
                showExamsInWeekGrid: model.prefs.showExamsInSchedule,
              )
            : null);
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = widget.snapshot;
    final reminders = widget.reminders;
    final desktopWidgets = widget.desktopWidgets;
    final onResample = widget.onResample;
    final showDestructiveTools = widget.showDestructiveTools;
    final model = snapshot.model;
    _syncMemo(model);
    final reminderPlan = _memoReminderPlan;
    final widgetSnapshot = _memoWidgetSnapshot;

    final status = snapshot.reminderStatus;
    final pinnedCounts = snapshot.widgetPinnedCounts;

    return SelectionArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: <Widget>[
          _SectionCard(
            title: reminders == null
                ? '课前提醒（纯 Dart 沙盒预览）'
                : '课前提醒与流体云（Android）',
            trailing: reminderPlan == null
                ? null
                : TactileActionButton(
                    variant: TactileActionVariant.text,
                    icon: const Icon(Icons.copy, size: 16),
                    label: const Text('复制 Payload'),
                    onPressed: () => _copyText(
                      context,
                      reminderPlan.toPayloadJson(),
                      '提醒 Payload 已复制',
                    ),
                  ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                _KeyValueRows(
                  rows: <(String, String)>[
                    (
                      '总开关 / 形态',
                      '${model.prefs.reminderEnabled} · ${model.prefs.reminderStyle.wireName} (提前 ${model.prefs.reminderLeadMinutes}m)',
                    ),
                    (
                      '14 天规划',
                      reminderPlan == null
                          ? '无课表或未校准开学日'
                          : '${reminderPlan.events.length} 条 · 跳过 ${reminderPlan.skipped} · 截断=${reminderPlan.truncated}',
                    ),
                    ('Dart 指纹', reminderPlan?.fingerprint ?? '-'),
                    if (status != null) ...<(String, String)>[
                      (
                        '权限 / 闹钟 / 电池',
                        '通知=${status.notificationPermission}/${status.notificationsEnabled} · '
                            '闹钟=${status.exactAlarmAllowed} · 电池=${status.batteryOptOut}',
                      ),
                      (
                        '原生状态',
                        '已挂 ${status.scheduled} 条 · dirty=${status.dirty} · fluid=${status.fluidCasting}',
                      ),
                      (
                        '原生指纹 / 下次',
                        '${status.fingerprint.isEmpty ? '-' : status.fingerprint} · '
                            '${status.nextTriggerMs == null ? '-' : _formatShortTime(status.nextTriggerMs!)}',
                      ),
                    ],
                  ],
                ),
                if (reminders != null) ...<Widget>[
                  const SizedBox(height: 8),
                  SelectionContainer.disabled(
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: <Widget>[
                        TactileActionButton(
                          variant: TactileActionVariant.tonal,
                          label: const Text('强制重排'),
                          onPressed: () => _runDebugAction(
                            context,
                            model: model,
                            category: DiagnosticCategory.reminder,
                            event: 'debug_reminder_resync',
                            action: () => reminders.syncNow(force: true),
                            successMessage: '已重排课前提醒',
                            onResample: onResample,
                          ),
                        ),
                        TactileActionButton(
                          variant: TactileActionVariant.tonal,
                          label: const Text('立即预览'),
                          onPressed: () => _runDebugAction(
                            context,
                            model: model,
                            category: DiagnosticCategory.reminder,
                            event: 'debug_reminder_preview',
                            action: reminders.previewReminder,
                            successMessage: '已发送立即预览通知',
                          ),
                        ),
                        TactileActionButton(
                          variant: TactileActionVariant.outlined,
                          label: const Text('5 秒测试'),
                          onPressed: () => _runDebugAction(
                            context,
                            model: model,
                            category: DiagnosticCategory.reminder,
                            event: 'debug_reminder_test_5s',
                            action: () =>
                                reminders.sendTestReminder(delaySeconds: 5),
                            successMessage: '已安排 5 秒后测试提醒',
                          ),
                        ),
                        if (showDestructiveTools)
                          TactileActionButton(
                            variant: TactileActionVariant.outlined,
                            label: const Text('强停流体云'),
                            onPressed: () => _runDebugAction(
                              context,
                              model: model,
                              category: DiagnosticCategory.reminder,
                              event: 'debug_stop_fluid',
                              action: reminders.stopFluid,
                              successMessage: '已发送停止流体云指令',
                              onResample: onResample,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
                if (reminderPlan != null &&
                    reminderPlan.events.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 10),
                  Text(
                    '最近规划事件（前 ${reminderPlan.events.length > 8 ? 8 : reminderPlan.events.length} 条）',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 4),
                  for (final ev in reminderPlan.events.take(8))
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(
                        '${_formatShortTime(ev.remindAtMs)} · ${ev.name} (${ev.location}) · id=${ev.id}',
                        style: const TextStyle(fontSize: 11),
                      ),
                    ),
                ],
              ],
            ),
          ),
          _SectionCard(
            title: desktopWidgets == null
                ? '桌面小组件（纯 Dart 快照沙盒）'
                : '桌面小组件（Android）',
            trailing: widgetSnapshot == null
                ? null
                : TactileActionButton(
                    variant: TactileActionVariant.text,
                    icon: const Icon(Icons.copy, size: 16),
                    label: const Text('复制快照'),
                    onPressed: () => _copyText(
                      context,
                      widgetSnapshot.toPayloadJson(),
                      '小组件快照 JSON 已复制',
                    ),
                  ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                _KeyValueRows(
                  rows: <(String, String)>[
                    if (pinnedCounts != null)
                      (
                        '置顶实例数',
                        pinnedCounts.entries
                            .map((e) => '${e.key}=${e.value}')
                            .join(' · '),
                      ),
                    ('快照指纹', widgetSnapshot?.fingerprint ?? '-'),
                    (
                      '快照规模',
                      widgetSnapshot == null
                          ? '无'
                          : '${widgetSnapshot.days.length} 天 · 考试 ${widgetSnapshot.upcomingExams.length} · 周网 ${widgetSnapshot.weeks.length}',
                    ),
                    if (desktopWidgets != null)
                      ('最近载荷体积', '${desktopWidgets.lastPayloadBytes} B'),
                  ],
                ),
                if (desktopWidgets != null) ...<Widget>[
                  const SizedBox(height: 8),
                  SelectionContainer.disabled(
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: <Widget>[
                        TactileActionButton(
                          variant: TactileActionVariant.tonal,
                          label: const Text('强推快照'),
                          onPressed: () => _runDebugAction(
                            context,
                            model: model,
                            category: DiagnosticCategory.widget,
                            event: 'debug_widget_resync',
                            action: () => desktopWidgets.syncNow(force: true),
                            successMessage: '已推送最新小组件快照',
                            onResample: onResample,
                          ),
                        ),
                        if (showDestructiveTools)
                          TactileActionButton(
                            variant: TactileActionVariant.outlined,
                            label: const Text('清空原生快照'),
                            onPressed: () => _runDebugAction(
                              context,
                              model: model,
                              category: DiagnosticCategory.widget,
                              event: 'debug_widget_clear',
                              action: desktopWidgets.clearAll,
                              successMessage: '已清空原生小组件快照',
                              onResample: onResample,
                            ),
                          ),
                      ],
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

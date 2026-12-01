part of '../debug_page.dart';

class _ReminderAndWidgetTab extends StatelessWidget {
  const _ReminderAndWidgetTab({
    required this.model,
    required this.reminders,
    required this.desktopWidgets,
    required this.reminderStatus,
    required this.onResample,
  });

  final AppModel model;
  final ReminderService? reminders;
  final DesktopWidgetService? desktopWidgets;
  final ReminderRuntimeStatus? reminderStatus;
  final Future<void> Function() onResample;

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final schedule = model.schedule;
    final termStart = model.termStart;

    final ReminderPlan? reminderPlan;
    if (schedule != null && termStart != null) {
      reminderPlan = planCourseReminders(
        entries: schedule.entries,
        reschedules: model.reschedules,
        termStart: termStart,
        timetables: model.timetables,
        sectionCounts: model.sectionCounts,
        now: now,
        leadMinutes: model.reminderLeadMinutes,
        maxWeek: model.maxWeek,
        style: model.reminderStyle,
        fluidUntilEnd: model.reminderFluidUntilEnd,
      );
    } else {
      reminderPlan = null;
    }

    final WidgetSnapshot? widgetSnapshot =
        desktopWidgets?.buildSnapshot() ??
        ((schedule != null && termStart != null)
            ? buildWidgetSnapshot(
                termId: schedule.termId,
                entries: schedule.entries,
                reschedules: model.reschedules,
                termStart: termStart,
                timetables: model.timetables,
                sectionCounts: model.sectionCounts,
                maxWeek: model.maxWeek,
                styles: model.widgetConfig,
                now: now,
                exams: model.loadedAcademicTerm == schedule.termId
                    ? model.exams
                    : const <ExamItem>[],
              )
            : null);

    final status = reminderStatus;
    final pinnedCounts = desktopWidgets?.livePinnedCounts.value;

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
                      reminderPlan!.toPayloadJson(),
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
                      '${model.reminderEnabled} · ${model.reminderStyle.wireName} (提前 ${model.reminderLeadMinutes}m)',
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
                        '通知权限/总开关',
                        '${status.notificationPermission} / ${status.notificationsEnabled}',
                      ),
                      (
                        '精确闹钟/电池',
                        '${status.exactAlarmAllowed} / ${status.batteryOptOut}',
                      ),
                      (
                        '原生已挂/dirty',
                        '${status.scheduled} 条 · dirty=${status.dirty} · fluid=${status.fluidCasting}',
                      ),
                      (
                        '原生指纹',
                        status.fingerprint.isEmpty ? '-' : status.fingerprint,
                      ),
                      (
                        '下次触发',
                        status.nextTriggerMs == null
                            ? '-'
                            : _formatShortTime(status.nextTriggerMs!),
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
                          onPressed: () async {
                            await reminders!.syncNow(force: true);
                            await onResample();
                          },
                        ),
                        TactileActionButton(
                          variant: TactileActionVariant.tonal,
                          label: const Text('立即预览'),
                          onPressed: () =>
                              unawaited(reminders!.previewReminder()),
                        ),
                        TactileActionButton(
                          variant: TactileActionVariant.outlined,
                          label: const Text('5 秒测试'),
                          onPressed: () => unawaited(
                            reminders!.sendTestReminder(delaySeconds: 5),
                          ),
                        ),
                        TactileActionButton(
                          variant: TactileActionVariant.outlined,
                          label: const Text('强停流体云'),
                          onPressed: () async {
                            await reminders!.stopFluid();
                            await onResample();
                          },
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
                            .map((e) => '${e.key.wireName}=${e.value}')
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
                      ('最近载荷体积', '${desktopWidgets!.lastPayloadBytes} B'),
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
                          onPressed: () async {
                            await desktopWidgets!.syncNow(force: true);
                            await onResample();
                          },
                        ),
                        TactileActionButton(
                          variant: TactileActionVariant.outlined,
                          label: const Text('清空原生快照'),
                          onPressed: () async {
                            await desktopWidgets!.clearAll();
                            await onResample();
                          },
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

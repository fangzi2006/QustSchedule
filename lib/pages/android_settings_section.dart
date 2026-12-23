/// Android 专属设置区：课程提醒、桌面小组件入口与后台保活权限检查。
///
/// 通过条件导入（`if (qust.no_android_ui)`）在 Windows Release 构建中静态剥离，
/// 避免 `ReminderPage`、`WidgetSettingsPage` 与 `DesktopWidgetPreview` 编入 Windows `app.so`。
library;

import 'dart:async' show unawaited;

import 'package:flutter/material.dart';

import '../src/app_model.dart';
import '../src/reminder_gateway.dart';
import '../src/reminder_service.dart';
import '../src/route_settled.dart' show peekModalRoute;
import '../src/widget_service.dart';
import '../widgets/reminder_permission_tile.dart';
import 'reminder_page.dart';
import 'widget_settings_page.dart';

Widget buildAndroidSettingsSection({
  required AppModel model,
  required ReminderService? reminders,
  required DesktopWidgetService? desktopWidgets,
}) => _ReminderAndWidgetCard(
  model: model,
  reminders: reminders,
  desktopWidgets: desktopWidgets,
);

/// 提醒与小组件卡片：课程提醒、桌面小组件，以及后台保活/闹钟/自启动权限检查。
class _ReminderAndWidgetCard extends StatefulWidget {
  const _ReminderAndWidgetCard({
    required this.model,
    required this.reminders,
    required this.desktopWidgets,
  });

  final AppModel model;
  final ReminderService? reminders;
  final DesktopWidgetService? desktopWidgets;

  @override
  State<_ReminderAndWidgetCard> createState() => _ReminderAndWidgetCardState();
}

class _ReminderAndWidgetCardState extends State<_ReminderAndWidgetCard>
    with WidgetsBindingObserver {
  late final ValueNotifier<ReminderRuntimeStatus?> _statusNotifier =
      ValueNotifier<ReminderRuntimeStatus?>(widget.reminders?.lastStatus);

  bool _running = false;
  int _statusEpoch = 0;
  bool _pendingResumeRefresh = false;

  bool get _isTabActive =>
      mounted &&
      TickerMode.valuesOf(context).enabled &&
      (peekModalRoute(context)?.isCurrent ?? true);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.reminders != null) {
      // 设置页在 HomeShell 中常驻预建：延迟到首次可见（didChangeDependencies）再查原生权限，
      // 避免冷启动仍停留在课表页时在后台提前触发 Android Binder IPC。
      _pendingResumeRefresh = true;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_pendingResumeRefresh && _isTabActive && widget.reminders != null) {
      _pendingResumeRefresh = false;
      unawaited(_refreshStatus());
    }
  }

  @override
  void didUpdateWidget(covariant _ReminderAndWidgetCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.reminders != oldWidget.reminders) {
      _statusEpoch++;
      _pendingResumeRefresh = false;
      _statusNotifier.value = widget.reminders?.lastStatus;
      if (widget.reminders != null) {
        unawaited(_refreshStatus());
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _statusNotifier.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && widget.reminders != null) {
      // 设置页离屏常驻于 HomeShell，仅当前实际停留在设置页时立即查询原生提醒权限状态；
      // 停留在课表/学业页频繁往返桌面小组件时跳过冗余 Binder 查询，切回设置页时再补刷。
      if (_isTabActive) {
        _pendingResumeRefresh = false;
        unawaited(_refreshStatus());
      } else {
        _pendingResumeRefresh = true;
      }
    }
  }

  Future<void> _refreshStatus() async {
    final service = widget.reminders;
    if (service == null) return;
    final epoch = ++_statusEpoch;
    try {
      final status = await service.refreshStatus();
      if (!mounted || epoch != _statusEpoch) return;
      _statusNotifier.value = status;
    } catch (_) {
      // 查询异常时保持上次状态，避免未捕获异步异常。
    }
  }

  Future<void> _run(
    Future<void> Function(ReminderService service) action,
  ) async {
    final service = widget.reminders;
    if (service == null || _running) return;
    _running = true;
    try {
      await action(service);
    } finally {
      _running = false;
    }
  }

  Future<void> _openBattery() => _run((service) async {
    showReminderGuideToast(
      context,
      service,
      '请在「耗电管理」或「省电策略」中允许后台运行',
      aboveDock: true,
    );
    await service.openBatterySettings();
    await _refreshStatus();
  });

  Future<void> _openExactAlarm() => _run((service) async {
    showReminderGuideToast(
      context,
      service,
      '请开启「允许设置闹钟和提醒」以确保准时响铃',
      aboveDock: true,
    );
    await service.openExactAlarmSettings();
    await _refreshStatus();
  });

  Future<void> _openAutostart() => _run((service) async {
    final vendor = await service.openAutostartSettings();
    if (mounted) {
      showReminderGuideToast(
        context,
        service,
        vendor ? '请在列表中找到本应用并允许自启动' : '请在设置顶部搜索「自启动」，开启本应用开关',
        aboveDock: true,
      );
    }
    await _refreshStatus();
  });

  @override
  Widget build(BuildContext context) {
    final reminders = widget.reminders;
    final desktopWidgets = widget.desktopWidgets;
    final model = widget.model;
    return Card(
      child: Column(
        children: <Widget>[
          if (reminders != null)
            ListTile(
              leading: const Icon(
                Icons.notifications_active_outlined,
                size: 20,
              ),
              title: const Text('课程提醒'),
              subtitle: Text(
                model.prefs.reminderEnabled
                    ? '已开启 · 提前 ${model.prefs.reminderLeadMinutes} 分钟'
                    : '未开启',
              ),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => Navigator.of(context)
                  .push(
                    MaterialPageRoute<void>(
                      builder: (_) =>
                          ReminderPage(model: model, service: reminders),
                    ),
                  )
                  .then((_) {
                    if (mounted) unawaited(_refreshStatus());
                  }),
            ),
          if (desktopWidgets != null) ...<Widget>[
            if (reminders != null) const Divider(height: 0, indent: 56),
            ListTile(
              leading: const Icon(Icons.widgets_outlined, size: 20),
              title: const Text('桌面小组件'),
              subtitle: const Text('添加并自定义小组件样式'),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => WidgetSettingsPage(
                    model: model,
                    widgetService: desktopWidgets,
                  ),
                ),
              ),
            ),
          ],
          if (reminders != null)
            ValueListenableBuilder<ReminderRuntimeStatus?>(
              valueListenable: _statusNotifier,
              builder: (context, status, _) {
                return Column(
                  children: <Widget>[
                    const Divider(height: 0, indent: 56),
                    ReminderPermissionTile(
                      icon: Icons.battery_saver_outlined,
                      title: '忽略电池优化',
                      value: status == null
                          ? '查询中...'
                          : (status.batteryOptOut
                                ? '已忽略'
                                : '受省电策略限制 · 后台可能被清理'),
                      ok: status?.batteryOptOut ?? false,
                      actionLabel: '去设置',
                      onAction: _openBattery,
                    ),
                    const Divider(height: 0, indent: 56),
                    ReminderPermissionTile(
                      icon: Icons.alarm_rounded,
                      title: '精确闹钟',
                      value: status == null
                          ? '查询中...'
                          : (status.exactAlarmAllowed
                                ? '已允许'
                                : '未允许 · 息屏时可能推迟数分钟'),
                      ok: status?.exactAlarmAllowed ?? false,
                      actionLabel: '去设置',
                      onAction: _openExactAlarm,
                    ),
                    const Divider(height: 0, indent: 56),
                    ReminderPermissionTile(
                      icon: Icons.power_settings_new_rounded,
                      title: '自启动',
                      value: '该权限不可检测，需自行确认',
                      ok: null,
                      actionLabel: '去设置',
                      onAction: _openAutostart,
                    ),
                  ],
                );
              },
            ),
        ],
      ),
    );
  }
}

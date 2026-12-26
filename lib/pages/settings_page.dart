/// 设置页：课表 / 外观 / 提醒与小组件（仅 Android） / 账号 / 关于与更新。
///
/// - 课表：作息时间表入口、周次校准、静默更新（课表与学业数据同步）；
/// - 外观：应用主题模式（跟随系统 / 浅色 / 深色）；
/// - 提醒与小组件：课程提醒、桌面小组件，以及忽略电池优化、精确闹钟、自启动权限检查；
/// - 账号：身份、教务地址、修改密码、退出登录；
/// - 关于与更新：自动检查新版本（应用安装包）、关于（调试信息、版本号）。
///
/// 账号区只有四行：身份、教务地址、修改密码、退出登录。
/// 退出只有一个入口，且**同时清掉保存的密码**——这个 app 不提供"记住密码"开关，
/// 密码只是为了 Cookie 失效时能自动重登。
library;

import 'dart:async' show unawaited;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:zf_academic/zf_academic.dart' show AcademicError;

import '../src/app_model.dart';
import '../src/app_version.dart';
import '../src/preferences_repository.dart';
import '../src/reminder_service.dart';
import '../src/term_calendar.dart' show formatIsoDate;
import '../src/timetable.dart' show formatMonthDayDate;
import '../src/widget_service.dart';
import '../theme/app_theme.dart';
import '../widgets/app_bottom_sheet.dart';
import '../widgets/app_snack_bar.dart';
import '../widgets/calibrate_sheet.dart';
import '../widgets/floating_dock.dart';
import '../widgets/section_title.dart';
import '../widgets/tactile_button.dart';
import 'about_page.dart';
import 'android_settings_section.dart'
    if (qust.no_android_ui) 'android_settings_section_stub.dart';
import 'school_address_page.dart';
import 'timetable_list_page.dart';

const bool _disableAndroidUi = bool.fromEnvironment('qust.no_android_ui');

class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.model,
    this.reminders,
    this.desktopWidgets,
  });

  final AppModel model;

  /// 课程提醒编排层。null = 当前宿主（桌面 / 测试）没有挂它，入口不显示。
  final ReminderService? reminders;

  /// 桌面小组件编排层。仅 Android 挂上，桌面端 / 测试为 null 时不显示入口。
  final DesktopWidgetService? desktopWidgets;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  bool _accountActionRunning = false;

  AppModel get model => widget.model;
  ReminderService? get reminders => widget.reminders;
  DesktopWidgetService? get desktopWidgets => widget.desktopWidgets;

  @override
  Widget build(BuildContext context) {
    // 只听**偏好**的通知源，不听整个 model。
    //
    // 之前听的是 model：任何通知（后台刷新一次课表、切一次周次……）都会让
    // 整页重建一次（实测 21~26ms）。而这些通知多半与设置页显示的内容无关——
    // 用户在设置页里翻两页，却因为后台刷新了一次课表而白白重建一遍；
    // 点进子页面时那一帧尤其明显。
    //
    // [model.prefs.prefsNotifier] 只在设置页关心的东西真变了时才发通知。
    return ListenableBuilder(
      listenable: model.prefs.prefsNotifier,
      builder: (context, _) {
        final theme = Theme.of(context);
        final active = model.prefs.activeTimetable;
        final showAndroidSection =
            !_disableAndroidUi &&
            defaultTargetPlatform == TargetPlatform.android &&
            (reminders != null || desktopWidgets != null);
        final sections = <WidgetBuilder>[
          (BuildContext context) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              const SectionTitle('课表'),
              Card(
                child: Column(
                  children: <Widget>[
                    ListTile(
                      leading: const Icon(Icons.schedule_rounded, size: 20),
                      title: const Text('作息时间表'),
                      subtitle: Text(
                        active == null
                            ? '未配置'
                            : '${active.name} · ${active.sectionCount} 节 · ${formatMonthDayDate(active.effectiveFrom)} 起',
                      ),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => TimetableListPage(model: model),
                        ),
                      ),
                    ),
                    const Divider(height: 0, indent: 56),
                    ListTile(
                      leading: const Icon(Icons.date_range_rounded, size: 20),
                      title: const Text('学期周次校准'),
                      subtitle: Text(
                        model.scheduleState.termStart == null
                            ? '未定位'
                            : '今天第 ${model.scheduleState.currentWeekOfToday} 周 · 第 1 周 ${formatIsoDate(model.scheduleState.termStart!)} 起',
                      ),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => showCalibrateSheet(context, model),
                    ),
                    const Divider(height: 0, indent: 56),
                    SwitchListTile(
                      secondary: const Icon(Icons.sync_rounded, size: 20),
                      title: const Text('自动同步课表与学业'),
                      subtitle: const Text('打开 App 时自动同步数据'),
                      value: model.prefs.autoRefresh,
                      onChanged: model.prefs.setAutoRefresh,
                    ),
                    if (model.prefs.autoRefresh) ...<Widget>[
                      const Divider(height: 0, indent: 56),
                      ListTile(
                        leading: const Icon(Icons.timer_outlined, size: 20),
                        title: const Text('最小同步间隔'),
                        subtitle: Text(
                          _formatInterval(
                            model.prefs.autoRefreshIntervalMinutes,
                          ),
                        ),
                        trailing: _IntervalStepper(
                          value: model.prefs.autoRefreshIntervalMinutes,
                          onChanged: model.prefs.setAutoRefreshIntervalMinutes,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          (BuildContext context) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              const SizedBox(height: 18),
              const SectionTitle('外观'),
              Card(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          Icon(
                            _themeModeIcon(model.prefs.themeMode),
                            size: 20,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 16),
                          Expanded(
                            child: Text(
                              '主题模式',
                              style: theme.textTheme.bodyLarge,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      _ThemeModeSegmentedSwitch(
                        value: model.prefs.themeMode,
                        onChanged: (mode) =>
                            unawaited(model.prefs.setThemeMode(mode)),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          if (showAndroidSection)
            (BuildContext context) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                const SizedBox(height: 18),
                const SectionTitle('提醒与小组件'),
                buildAndroidSettingsSection(
                  model: model,
                  reminders: reminders,
                  desktopWidgets: desktopWidgets,
                ),
              ],
            ),
          (BuildContext context) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              const SizedBox(height: 18),
              const SectionTitle('账号'),
              Card(
                child: Column(
                  children: <Widget>[
                    ListTile(
                      leading: const Icon(
                        Icons.person_outline_rounded,
                        size: 20,
                      ),
                      title: Text(_accountTitle),
                      subtitle: Text(_accountSubtitle),
                      trailing: model.signedIn
                          ? Icon(
                              Icons.check_circle_rounded,
                              size: 18,
                              color: AppColors.of(context).success,
                            )
                          : null,
                    ),
                    const Divider(height: 0, indent: 56),
                    ListTile(
                      leading: const Icon(Icons.link_rounded, size: 20),
                      title: const Text('教务地址'),
                      subtitle: Text(
                        model.session.schoolBaseUrl,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => SchoolAddressPage(model: model),
                        ),
                      ),
                    ),
                    const Divider(height: 0, indent: 56),
                    ListTile(
                      leading: const Icon(Icons.password_rounded, size: 20),
                      title: const Text('修改密码'),
                      subtitle: const Text('修改教务密码后，在此更新本机保存的密码'),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => _changePassword(context),
                    ),
                    const Divider(height: 0, indent: 56),
                    ListTile(
                      leading: Icon(
                        Icons.logout_rounded,
                        size: 20,
                        color: theme.colorScheme.error,
                      ),
                      title: Text(
                        '退出登录',
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                      subtitle: const Text('同时清除保存的账号密码'),
                      onTap: () => _confirmSignOut(context),
                    ),
                  ],
                ),
              ),
            ],
          ),
          (BuildContext context) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              const SizedBox(height: 18),
              const SectionTitle('关于与更新'),
              Card(
                child: Column(
                  children: <Widget>[
                    SwitchListTile(
                      secondary: const Icon(Icons.autorenew_rounded, size: 20),
                      title: const Text('自动检查新版本'),
                      subtitle: const Text('启动应用时检测是否有新版本安装包'),
                      value: model.prefs.autoCheckUpdate,
                      onChanged: model.prefs.setAutoCheckUpdate,
                    ),
                    const Divider(height: 0, indent: 56),
                    ListTile(
                      leading: const Icon(Icons.info_outline_rounded, size: 20),
                      title: const Text('关于'),
                      subtitle: Text('v$appVersion · 检查更新、代理、协议'),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => AboutPage(
                            model: model,
                            reminders: reminders,
                            desktopWidgets: desktopWidgets,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ];
        return Scaffold(
          appBar: TactileAppBar(title: const Text('设置')),
          body: ListView.builder(
            addAutomaticKeepAlives: false,
            padding: EdgeInsets.fromLTRB(
              16,
              4,
              16,
              FloatingDock.contentInset(context),
            ),
            itemCount: sections.length,
            itemBuilder: (BuildContext context, int index) =>
                sections[index](context),
          ),
        );
      },
    );
  }

  /// 姓名 → "已登录 / 未登录"（学号放在副标题里，避免两行重复）。
  ///
  /// 不能只看姓名：Cookie 免登时姓名可能读不到（课表照样能取）。
  String get _accountTitle {
    if (model.session.studentName.isNotEmpty) return model.session.studentName;
    return model.signedIn ? '已登录' : '未登录';
  }

  String get _accountSubtitle {
    if (model.session.studentId.isNotEmpty) {
      return '学号 ${model.session.studentId}';
    }
    if (model.session.username.isNotEmpty) return model.session.username;
    return model.signedIn ? '已连接教务系统' : '尚未登录';
  }

  Future<void> _confirmSignOut(BuildContext context) async {
    if (_accountActionRunning) return;
    _accountActionRunning = true;
    try {
      final confirmed = await showAppConfirmDialog(
        context: context,
        title: '退出登录？',
        content: '会清除当前会话与保存的学号密码，下次需要重新输入。',
        confirmLabel: '退出',
      );
      if (confirmed) {
        await model.signOut();
        unawaited(reminders?.cancelAll());
        unawaited(desktopWidgets?.syncNow());
      }
    } finally {
      _accountActionRunning = false;
    }
  }

  Future<void> _changePassword(BuildContext context) async {
    if (_accountActionRunning) return;
    _accountActionRunning = true;
    try {
      final password = await showDialog<String>(
        context: context,
        builder: (context) => const _PasswordDialog(),
      );
      if (password == null) return;
      try {
        await model.changePassword(password);
        if (!context.mounted) return;
        showAppSnackBar(
          context,
          message: '密码已更新',
          type: AppSnackBarType.success,
          aboveDock: true,
        );
      } on AcademicError catch (error) {
        if (!context.mounted) return;
        showAppSnackBar(
          context,
          message: '修改失败：${error.message}',
          type: AppSnackBarType.error,
          aboveDock: true,
          duration: const Duration(seconds: 4),
        );
      }
    } finally {
      _accountActionRunning = false;
    }
  }
}

/// 修改密码：两次输入 + 一句"会用新密码登录验证"。
class _PasswordDialog extends StatefulWidget {
  const _PasswordDialog();

  @override
  State<_PasswordDialog> createState() => _PasswordDialogState();
}

class _PasswordDialogState extends State<_PasswordDialog> {
  final _formKey = GlobalKey<FormState>();
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  bool _obscure = true;

  @override
  void dispose() {
    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  void _submit() {
    if (!_formKey.currentState!.validate()) return;
    Navigator.of(context).pop(_password.text);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('修改密码'),
      content: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              '先到教务网页改密码，再在这里填新密码。\n'
              '确定后会先用新密码登录验证，成功才替换本机保存的密码。',
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: Theme.of(context).hintColor),
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _password,
              obscureText: _obscure,
              autofocus: true,
              decoration: InputDecoration(
                labelText: '新密码',
                suffixIcon: IconButton(
                  icon: Icon(
                    _obscure
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                    size: 20,
                  ),
                  onPressed: () => setState(() => _obscure = !_obscure),
                ),
              ),
              validator: (value) =>
                  (value == null || value.isEmpty) ? '请输入新密码' : null,
            ),
            const SizedBox(height: 8),
            TextFormField(
              controller: _confirm,
              obscureText: _obscure,
              decoration: const InputDecoration(labelText: '确认新密码'),
              onFieldSubmitted: (_) => _submit(),
              validator: (value) => value == _password.text ? null : '两次输入不一致',
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TactileActionButton(
          variant: TactileActionVariant.text,
          onPressed: () => Navigator.of(context).pop(),
          label: const Text('取消'),
        ),
        TactileActionButton(
          variant: TactileActionVariant.filled,
          onPressed: _submit,
          label: const Text('确定'),
        ),
      ],
    );
  }
}

IconData _themeModeIcon(AppThemeMode mode) => switch (mode) {
  AppThemeMode.system => Icons.brightness_auto_rounded,
  AppThemeMode.light => Icons.light_mode_rounded,
  AppThemeMode.dark => Icons.dark_mode_rounded,
};

/// 主题模式三段式滑动开关（跟随系统 / 浅色 / 深色）：
/// 与 [SchedulePillSwitch] 共用同一套圆角凹槽与滑动块视觉风格。
class _ThemeModeSegmentedSwitch extends StatelessWidget {
  const _ThemeModeSegmentedSwitch({
    required this.value,
    required this.onChanged,
  });

  final AppThemeMode value;
  final ValueChanged<AppThemeMode> onChanged;

  static const Duration _kSlideDuration = Duration(milliseconds: 200);
  static const Curve _kSlideCurve = Cubic(0.25, 0.78, 0.35, 1.0);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = scheme.brightness == Brightness.dark;
    const modes = AppThemeMode.values;
    final selectedIndex = modes.indexOf(value);
    final alignX = (selectedIndex / (modes.length - 1)) * 2.0 - 1.0;

    return DecoratedBox(
      key: const ValueKey<String>('theme-mode-switch'),
      decoration: BoxDecoration(
        color: isDark
            ? scheme.surface.withValues(alpha: 0.90)
            : scheme.surfaceContainerHigh.withValues(alpha: 0.68),
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: Stack(
          children: <Widget>[
            Positioned.fill(
              child: IgnorePointer(
                child: AnimatedAlign(
                  duration: _kSlideDuration,
                  curve: _kSlideCurve,
                  alignment: Alignment(alignX, 0),
                  child: FractionallySizedBox(
                    widthFactor: 1 / modes.length,
                    heightFactor: 1,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: isDark
                            ? scheme.surfaceContainerHigh
                            : scheme.surfaceContainerLowest,
                        borderRadius: BorderRadius.circular(AppRadius.pill),
                        border: Border.all(
                          color: scheme.outlineVariant.withValues(
                            alpha: isDark ? 0.65 : 0.45,
                          ),
                          width: 0.5,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Row(
              children: <Widget>[
                for (final mode in modes)
                  Expanded(
                    child: Semantics(
                      button: true,
                      selected: mode == value,
                      label: mode.label,
                      child: MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: GestureDetector(
                          key: ValueKey<String>('theme-mode-${mode.wireName}'),
                          behavior: HitTestBehavior.opaque,
                          onTap: () => onChanged(mode),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 8,
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Icon(
                                  _themeModeIcon(mode),
                                  size: 15,
                                  color: mode == value
                                      ? scheme.primary
                                      : scheme.onSurfaceVariant,
                                ),
                                const SizedBox(width: 5),
                                Flexible(
                                  child: Text(
                                    mode.label,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13,
                                      height: 1.15,
                                      fontWeight: mode == value
                                          ? FontWeight.w600
                                          : FontWeight.w400,
                                      color: mode == value
                                          ? scheme.primary
                                          : scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 最小更新间隔的步进器：- / + 各 5 分钟，夹在合法区间内。
String _formatInterval(int minutes) {
  final hours = minutes ~/ 60;
  final rem = minutes % 60;
  if (rem == 0) return '$hours 小时';
  return '$hours 小时 $rem 分钟';
}

class _IntervalStepper extends StatelessWidget {
  const _IntervalStepper({required this.value, required this.onChanged});

  final int value;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final hours = (value / 60).round();
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        TactileIconButton(
          icon: const Icon(Icons.remove_rounded),
          size: 32,
          iconSize: 20,
          surfaceStyle: TactileSurfaceStyle.tinted,
          onPressed: value > minAutoRefreshIntervalMinutes
              ? () => onChanged(((value - 1) ~/ 60) * 60)
              : null,
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Text('$hours', style: const TextStyle(fontSize: 14)),
        ),
        TactileIconButton(
          icon: const Icon(Icons.add_rounded),
          size: 32,
          iconSize: 20,
          surfaceStyle: TactileSurfaceStyle.tinted,
          onPressed: value < maxAutoRefreshIntervalMinutes
              ? () => onChanged(((value ~/ 60) + 1) * 60)
              : null,
        ),
      ],
    );
  }
}

/// 调试中心：覆盖环境体检、网络与事件时间线、课表/调课/学业对照、
/// 提醒/小组件诊断与更新/存储审计，支持一键导出脱敏诊断包。
///
/// 安全：严禁显示或导出任何密码、RSA 密文与 Cookie 值。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:zf_academic/zf_academic.dart';

import '../src/academic_service.dart';
import '../src/app_model.dart';
import '../src/app_version.dart';
import '../src/diagnostics/diagnostic_models.dart';
import '../src/diagnostics/diagnostic_report.dart';
import '../src/reminder_gateway.dart';
import '../src/reminder_planner.dart';
import '../src/reminder_service.dart';
import '../src/reschedule.dart';
import '../src/route_settled.dart';
import '../src/term_calendar.dart'
    show conflictLayout, entriesOfWeek, formatIsoDate;
import '../src/term_selector_helper.dart';
import '../src/widget_planner.dart';
import '../src/widget_service.dart';
import '../theme/app_theme.dart';
import '../widgets/app_bottom_sheet.dart';
import '../widgets/app_snack_bar.dart';
import '../widgets/course_detail_sheet.dart'
    show compressWeeks, showEntryDetails;
import '../widgets/page_skeleton.dart';
import '../widgets/tactile_button.dart';

part 'debug/debug_data_tab.dart';
part 'debug/debug_network_tab.dart';
part 'debug/debug_overview_tab.dart';
part 'debug/debug_system_tab.dart';

class DebugPage extends StatefulWidget {
  const DebugPage({
    super.key,
    required this.model,
    this.reminders,
    this.desktopWidgets,
  });

  final AppModel model;
  final ReminderService? reminders;
  final DesktopWidgetService? desktopWidgets;

  @override
  State<DebugPage> createState() => _DebugPageState();
}

class _DebugPageState extends State<DebugPage> {
  final ValueNotifier<int> _refreshTick = ValueNotifier<int>(0);
  StorageInspectionReport? _storageReport;
  ReminderRuntimeStatus? _reminderStatus;
  bool _sampling = false;

  @override
  void initState() {
    super.initState();
    unawaited(_sampleAsyncDiagnostics());
  }

  @override
  void dispose() {
    _refreshTick.dispose();
    super.dispose();
  }

  Future<void> _sampleAsyncDiagnostics() async {
    if (_sampling) return;
    _sampling = true;
    try {
      final storageFuture = widget.model.diagnostics.inspectStorage(
        prefs: widget.model.prefs.raw,
        service: widget.model.service,
        account: widget.model.username.isNotEmpty
            ? widget.model.username
            : widget.model.studentId,
      );
      final reminderFuture = widget.reminders?.refreshStatus();

      final storage = await storageFuture;
      final reminder = reminderFuture == null ? null : await reminderFuture;
      if (!mounted) return;
      setState(() {
        _storageReport = storage;
        _reminderStatus = reminder;
      });
      _refreshTick.value++;
    } finally {
      _sampling = false;
    }
  }

  List<HealthCheckItem> _computeHealthChecks() {
    final model = widget.model;
    final termId = model.termId;
    final termSaved =
        termId.isNotEmpty && model.prefs.raw.hasSavedTermStart(termId);
    final reminderPlan = widget.reminders?.buildPlan();
    final pinned = widget.desktopWidgets?.livePinnedCounts.value;
    final pinnedMap = pinned == null
        ? null
        : <String, int>{
            for (final e in pinned.entries) e.key.wireName: e.value,
          };
    final widgetHasExams =
        termId.isNotEmpty &&
        model.loadedAcademicTerm == termId &&
        model.exams.isNotEmpty;

    return evaluateHealthChecks(
      signedIn: model.signedIn,
      hasCookies: model.cookieNames.isNotEmpty,
      breakerOpen: model.session.breakerOpen,
      recentAuthFailures: model.session.autoLoginFailures.length,
      credentialMatchedKind:
          _storageReport?.credentials.matchedKind ?? 'unknown',
      scheduleTermId: termId,
      academicTermId: model.academicTermId,
      loadedAcademicTerm: model.loadedAcademicTerm,
      hasTermStart: model.termStart != null,
      termStartSaved: termSaved,
      hasSectionsBeyondTimetable: model.hasSectionsBeyondTimetable,
      preferencesCorrupted: model.prefs.raw.didResetFromCorruption,
      reminderStatus: _reminderStatus ?? widget.reminders?.lastStatus,
      reminderEnabled: model.reminderEnabled,
      reminderDartFingerprint:
          reminderPlan?.fingerprint ?? widget.reminders?.lastFingerprint,
      widgetPinnedCounts: pinnedMap,
      widgetHasExams: widgetHasExams,
    );
  }

  Map<String, Object?> _buildExportPayload(DiagnosticExportOptions options) {
    final model = widget.model;
    final session = model.session;
    final health = _computeHealthChecks();
    final reminderPlan = widget.reminders?.buildPlan();
    final pinned = widget.desktopWidgets?.livePinnedCounts.value;
    final pinnedMap = pinned == null
        ? null
        : <String, int>{
            for (final e in pinned.entries) e.key.wireName: e.value,
          };

    return buildDiagnosticJsonPayload(
      options: options,
      appVersion: appVersionFull,
      platform: Theme.of(context).platform.name,
      schoolBaseUrl: model.schoolBaseUrl,
      appStatus: model.status.name,
      errorCode: model.errorCode,
      message: model.message,
      studentId: model.studentId,
      studentName: model.studentName,
      termId: model.termId,
      week: model.week,
      maxWeek: model.maxWeek,
      termStart: model.termStart,
      authEpoch: model.authEpochForDebug,
      sessionVersion: session.sessionVersion,
      reloginEpoch: session.reloginEpoch,
      breakerOpen: session.breakerOpen,
      recentAuthFailures: session.autoLoginFailures.length,
      cookieMeta: session.cookieMeta,
      healthChecks: health,
      requestLog: model.requestLog,
      currentEvents: model.diagnostics.events,
      previousEvents: model.diagnostics.previousSessionEvents,
      storageReport: _storageReport,
      preferencesJson: model.prefs.raw.toDebugJson(
        redact: options.redactPersonalInfo,
      ),
      academicTermId: model.academicTermId,
      loadedAcademicTerm: model.loadedAcademicTerm,
      isNotEvaluated: model.isNotEvaluated,
      academicError: model.academicError,
      examsCount: model.exams.length,
      gradesCount: model.grades.length,
      gradeStats: model.grades.isEmpty ? null : model.gradeStats,
      reminderPlan: reminderPlan,
      reminderStatus: _reminderStatus ?? widget.reminders?.lastStatus,
      widgetPinnedCounts: pinnedMap,
      widgetFingerprint:
          widget.desktopWidgets?.lastFingerprint ??
          widget.desktopWidgets?.lastSnapshot?.fingerprint,
      rawScheduleBody: options.includeRawBodies
          ? session.rawScheduleBody
          : null,
      rawTermsBody: options.includeRawBodies ? session.rawTermsBody : null,
      rawExamsBody: options.includeRawBodies ? session.rawExamsBody : null,
      rawGradesBody: options.includeRawBodies ? session.rawGradesBody : null,
    );
  }

  Future<void> _showExportSheet() async {
    var redactPersonal = true;
    var includeRaw = false;
    var includePrevious = true;

    await showAppModalBottomSheet<void>(
      context: context,
      builder: (sheetCtx) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            return ScrollableBottomSheetFrame(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Text(
                    '导出诊断包',
                    style: Theme.of(context).textTheme.titleMedium
                        ?.copyWith(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '所有导出均自动过滤密码、RSA 密文与 Cookie 值。',
                    style: Theme.of(context).textTheme.bodySmall
                        ?.copyWith(color: Theme.of(context).hintColor),
                  ),
                  const SizedBox(height: 8),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('脱敏学号与姓名'),
                    subtitle: const Text('对学号/姓名打码后导出（推荐）'),
                    value: redactPersonal,
                    onChanged: (v) => setSheetState(() => redactPersonal = v),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('包含上一次会话事件'),
                    value: includePrevious,
                    onChanged: (v) => setSheetState(() => includePrevious = v),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('附带原始教务响应'),
                    subtitle: const Text('体积较大，仅在排查解析问题时开启'),
                    value: includeRaw,
                    onChanged: (v) => setSheetState(() => includeRaw = v),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: <Widget>[
                      TactileActionButton(
                        variant: TactileActionVariant.filled,
                        icon: const Icon(Icons.description_outlined, size: 16),
                        label: const Text('复制 Markdown 摘要'),
                        onPressed: () async {
                          final options = DiagnosticExportOptions(
                            redactPersonalInfo: redactPersonal,
                            includeRawBodies: includeRaw,
                            includePreviousSession: includePrevious,
                          );
                          final payload = _buildExportPayload(options);
                          final health = _computeHealthChecks();
                          final md = await runInBackground<String>(
                            () => buildDiagnosticMarkdownSummary(
                              jsonPayload: payload,
                              healthChecks: health,
                              requestLog: widget.model.requestLog,
                              currentEvents: widget.model.diagnostics.events,
                            ),
                          );
                          if (!context.mounted) return;
                          Navigator.of(sheetCtx).pop();
                          _copyText(context, md, 'Markdown 诊断摘要已复制');
                        },
                      ),
                      TactileActionButton(
                        variant: TactileActionVariant.tonal,
                        icon: const Icon(Icons.data_object_rounded, size: 16),
                        label: const Text('复制 JSON'),
                        onPressed: () async {
                          final options = DiagnosticExportOptions(
                            redactPersonalInfo: redactPersonal,
                            includeRawBodies: includeRaw,
                            includePreviousSession: includePrevious,
                          );
                          final payload = _buildExportPayload(options);
                          final jsonStr = await runInBackground<String>(
                            () => encodePrettyJson(payload),
                          );
                          if (!context.mounted) return;
                          Navigator.of(sheetCtx).pop();
                          _copyText(context, jsonStr, '完整 JSON 诊断包已复制');
                        },
                      ),
                      TactileActionButton(
                        variant: TactileActionVariant.outlined,
                        icon: const Icon(Icons.save_alt_rounded, size: 16),
                        label: const Text('保存为文件'),
                        onPressed: () async {
                          final options = DiagnosticExportOptions(
                            redactPersonalInfo: redactPersonal,
                            includeRawBodies: includeRaw,
                            includePreviousSession: includePrevious,
                          );
                          final payload = _buildExportPayload(options);
                          final jsonStr = await runInBackground<String>(
                            () => encodePrettyJson(payload),
                          );
                          try {
                            final path = await widget.model.diagnostics
                                .exportReportToFile(jsonStr);
                            if (!context.mounted) return;
                            Navigator.of(sheetCtx).pop();
                            _copyText(context, path, '已保存并复制路径: $path');
                          } catch (e) {
                            if (!context.mounted) return;
                            showAppSnackBar(
                              context,
                              message: '保存失败: $e',
                              type: AppSnackBarType.error,
                            );
                          }
                        },
                      ),
                    ],
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final tabs = <Widget>[
      const Tab(text: '概览'),
      const Tab(text: '请求与事件'),
      const Tab(text: '课表与学业'),
      const Tab(text: '提醒与小组件'),
    ];
    return DefaultTabController(
      length: tabs.length,
      child: Scaffold(
        appBar: TactileAppBar(
          leading: const TactileBackButton(),
          title: const Text('调试信息'),
          actions: <Widget>[
            TactileActionButton(
              variant: TactileActionVariant.text,
              icon: const Icon(Icons.ios_share_rounded, size: 17),
              label: const Text('导出'),
              onPressed: _showExportSheet,
            ),
            const SizedBox(width: 4),
          ],
          bottom: TabBar(isScrollable: true, tabs: tabs),
        ),
        body: RouteSettledGate(
          placeholder: const CardListTransitionPlaceholder(cardCount: 1),
          builder: (_) => ValueListenableBuilder<int>(
            valueListenable: _refreshTick,
            builder: (context, _, _) => TabBarView(
              children: <Widget>[
                _OverviewTab(
                  model: widget.model,
                  reminders: widget.reminders,
                  desktopWidgets: widget.desktopWidgets,
                  healthChecks: _computeHealthChecks(),
                  storageReport: _storageReport,
                  onResample: _sampleAsyncDiagnostics,
                ),
                _NetworkAndEventsTab(model: widget.model),
                _DataTab(model: widget.model),
                _ReminderAndWidgetTab(
                  model: widget.model,
                  reminders: widget.reminders,
                  desktopWidgets: widget.desktopWidgets,
                  reminderStatus:
                      _reminderStatus ?? widget.reminders?.lastStatus,
                  onResample: _sampleAsyncDiagnostics,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 公共小部件
// ---------------------------------------------------------------------------

class _SectionCard extends StatelessWidget {
  const _SectionCard({required this.title, this.trailing, required this.child});

  final String title;
  final Widget? trailing;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            SelectionContainer.disabled(
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      title,
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                  ?trailing,
                ],
              ),
            ),
            const SizedBox(height: 8),
            child,
          ],
        ),
      ),
    );
  }
}

class _KeyValueRows extends StatelessWidget {
  const _KeyValueRows({required this.rows});

  final List<(String, String)> rows;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.bodySmall;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        for (final (label, value) in rows)
          Padding(
            padding: const EdgeInsets.only(bottom: 5),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                SizedBox(
                  width: 98,
                  child: SelectionContainer.disabled(
                    child: Text(
                      label,
                      style: style?.copyWith(
                        color: Theme.of(context).hintColor,
                      ),
                    ),
                  ),
                ),
                Expanded(child: Text(value, style: style)),
              ],
            ),
          ),
      ],
    );
  }
}

/// 长文本：默认只显示前 1200 字符，可展开/折叠，避免一次性排版几十 KB 卡住。
class _CollapsibleText extends StatefulWidget {
  const _CollapsibleText({required this.text});

  final String text;

  @override
  State<_CollapsibleText> createState() => _CollapsibleTextState();
}

class _CollapsibleTextState extends State<_CollapsibleText> {
  bool _expanded = false;

  static const int _previewLength = 1200;

  @override
  Widget build(BuildContext context) {
    final text = widget.text;
    if (text.isEmpty) return const Text('（空）');
    final long = text.length > _previewLength;
    final shown = _expanded || !long
        ? text
        : '${text.substring(0, _previewLength)}\n...';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          shown,
          style: const TextStyle(fontSize: 11, fontFamily: 'monospace'),
        ),
        if (long)
          SelectionContainer.disabled(
            child: Align(
              alignment: Alignment.centerLeft,
              child: TactileActionButton(
                variant: TactileActionVariant.text,
                onPressed: () => setState(() => _expanded = !_expanded),
                label: Text(_expanded ? '收起' : '展开全部（${text.length} 字符）'),
              ),
            ),
          ),
      ],
    );
  }
}

void _copyText(BuildContext context, String text, String message) {
  Clipboard.setData(ClipboardData(text: text));
  showAppSnackBar(context, message: message, type: AppSnackBarType.copy);
}

Future<bool> _confirmAction(
  BuildContext context, {
  required String title,
  required String content,
}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: Text(content),
      actions: <Widget>[
        TactileActionButton(
          variant: TactileActionVariant.text,
          onPressed: () => Navigator.of(ctx).pop(false),
          label: const Text('取消'),
        ),
        TactileActionButton(
          variant: TactileActionVariant.filled,
          onPressed: () => Navigator.of(ctx).pop(true),
          label: const Text('确认'),
        ),
      ],
    ),
  );
  return result == true;
}

String _formatShortTime(int timestampMs) {
  final dt = DateTime.fromMillisecondsSinceEpoch(timestampMs);
  String two(int v) => v.toString().padLeft(2, '0');
  String three(int v) => v.toString().padLeft(3, '0');
  return '${two(dt.hour)}:${two(dt.minute)}:${two(dt.second)}.${three(dt.millisecond)}';
}

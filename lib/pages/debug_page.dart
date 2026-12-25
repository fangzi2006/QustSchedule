/// 调试工作台：单一 `DiagnosticSnapshot` 驱动健康体检、统一时间线（HTTP+事件）、
/// 课表/学业对照、提醒/小组件诊断与脱敏 JSON 诊断包导出；订阅细分通道实现操作闭环。
///
/// 安全：严禁显示或导出任何密码、RSA 密文与 Cookie 值。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:zf_academic/zf_academic.dart';

import '../src/academic_service.dart';
import '../src/app_model.dart';
import '../src/app_version.dart';
import '../src/diagnostics/diagnostic_collector.dart';
import '../src/diagnostics/diagnostic_models.dart';
import '../src/reminder_gateway.dart';
import '../src/reminder_planner.dart';
import '../src/reminder_service.dart';
import '../src/route_settled.dart';
import '../src/term_calendar.dart' show entriesOfWeek, formatIsoDate;
import '../src/term_selector_helper.dart';
import '../src/widget_planner.dart';
import '../src/widget_service.dart';
import '../theme/app_theme.dart';
import '../widgets/app_bottom_sheet.dart';
import '../widgets/app_snack_bar.dart';
import '../widgets/course_detail_sheet.dart'
    show compressWeeks, showEntryDetails;
import '../widgets/tactile_button.dart';

part 'debug/debug_data_tab.dart';
part 'debug/debug_network_tab.dart';
part 'debug/debug_overview_tab.dart';
part 'debug/debug_system_tab.dart';

enum _ExportSheetAction { none, copying, saving }

class DebugPage extends StatefulWidget {
  const DebugPage({
    super.key,
    required this.model,
    this.reminders,
    this.desktopWidgets,
    this.showDestructiveTools = kDebugMode,
  });

  final AppModel model;
  final ReminderService? reminders;
  final DesktopWidgetService? desktopWidgets;

  /// Q4=A：仅在调试构建暴露破坏性排障按钮（清除学业数据、清除 Cookie、
  /// 强停流体云、清空原生小组件快照）；正式版仅保留只读诊断与脱敏导出。
  final bool showDestructiveTools;

  @override
  State<DebugPage> createState() => _DebugPageState();
}

class _DebugPageState extends State<DebugPage> {
  final ValueNotifier<int> _refreshTick = ValueNotifier<int>(0);
  late Listenable _liveSources;
  Map<String, Object?>? _storageReport;
  ReminderRuntimeStatus? _reminderStatus;
  bool _sampling = false;
  RouteSettledHandle? _settledHandle;
  bool _sampleScheduled = false;

  @override
  void initState() {
    super.initState();
    _liveSources = Listenable.merge(<Listenable>[
      widget.model.routeNotifier,
      widget.model.scheduleState,
      widget.model.academic,
      widget.model.diagnostics,
      _refreshTick,
    ]);
  }

  @override
  void didUpdateWidget(covariant DebugPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.model != widget.model) {
      _liveSources = Listenable.merge(<Listenable>[
        widget.model.routeNotifier,
        widget.model.scheduleState,
        widget.model.academic,
        widget.model.diagnostics,
        _refreshTick,
      ]);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_sampleScheduled) {
      _sampleScheduled = true;
      // 磁盘与原生权限探测延后至路由落稳后执行，避免滑入中途触发整页 _refreshTick 重建。
      _settledHandle = scheduleAfterRouteSettled(
        context: context,
        isMounted: () => mounted,
        task: _sampleAsyncDiagnostics,
      );
    }
  }

  @override
  void dispose() {
    _settledHandle?.cancel();
    _settledHandle = null;
    _refreshTick.dispose();
    super.dispose();
  }

  Future<void> _sampleAsyncDiagnostics() async {
    if (_sampling) return;
    _sampling = true;
    try {
      final storageFuture = widget.model.diagnostics.inspectStorage(
        prefs: widget.model.prefs.raw,
        service: widget.model.session.service,
        account: widget.model.session.username.isNotEmpty
            ? widget.model.session.username
            : widget.model.session.studentId,
      );
      final reminderFuture = widget.reminders?.refreshStatus();
      _storageReport = await storageFuture;
      _reminderStatus = reminderFuture == null ? null : await reminderFuture;
      if (mounted) _refreshTick.value++;
    } finally {
      _sampling = false;
    }
  }

  DiagnosticSnapshot _snapshot(BuildContext context) =>
      collectDiagnosticSnapshot(
        model: widget.model,
        platform: Theme.of(context).platform.name,
        reminders: widget.reminders,
        desktopWidgets: widget.desktopWidgets,
        storageReport: _storageReport,
        reminderStatus: _reminderStatus,
      );

  Future<void> _showExportSheet() async {
    var redactPersonal = true;
    var includeRaw = false;
    var includePrevious = true;
    var activeAction = _ExportSheetAction.none;
    String? actionError;

    await showAppModalBottomSheet<void>(
      context: context,
      builder: (sheetCtx) => StatefulBuilder(
        builder: (innerCtx, setSheetState) {
          Future<String> buildJsonAsync() {
            final payload = _snapshot(context).toExportJson(
              redactPersonalInfo: redactPersonal,
              includeRawBodies: includeRaw,
              includePreviousSession: includePrevious,
            );
            return runInBackground(() => encodePrettyJson(payload));
          }

          final reqCount = widget.model.session.requestLog.length;
          final evCount = widget.model.diagnostics.events.length;
          final prevCount =
              widget.model.diagnostics.previousSessionEvents.length;
          final busy = activeAction != _ExportSheetAction.none;
          return ScrollableBottomSheetFrame(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Text(
                  '导出诊断包',
                  style: Theme.of(sheetCtx).textTheme.titleMedium
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 4),
                Text(
                  '自动过滤密码、RSA 密文与 Cookie 值 · '
                  '含 $reqCount 条请求 · $evCount 条事件'
                  '${includePrevious ? ' · $prevCount 条历史' : ''}',
                  style: Theme.of(sheetCtx).textTheme.bodySmall
                      ?.copyWith(color: Theme.of(sheetCtx).hintColor),
                ),
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('脱敏学号与姓名'),
                  subtitle: const Text('对学号/姓名打码后导出（推荐）'),
                  value: redactPersonal,
                  onChanged: (v) {
                    if (busy) return;
                    setSheetState(() => redactPersonal = v);
                  },
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('包含上一次会话事件'),
                  value: includePrevious,
                  onChanged: (v) {
                    if (busy) return;
                    setSheetState(() => includePrevious = v);
                  },
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('附带原始教务响应'),
                  subtitle: const Text('体积较大，仅在排查解析问题时开启'),
                  value: includeRaw,
                  onChanged: (v) {
                    if (busy) return;
                    setSheetState(() => includeRaw = v);
                  },
                ),
                if (actionError != null) ...<Widget>[
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: Theme.of(sheetCtx).colorScheme.errorContainer
                          .withValues(alpha: 0.45),
                      borderRadius: BorderRadius.circular(AppRadius.medium),
                    ),
                    child: Text(
                      actionError!,
                      style: Theme.of(sheetCtx).textTheme.bodySmall?.copyWith(
                        color: Theme.of(sheetCtx).colorScheme.error,
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: <Widget>[
                    TactileActionButton(
                      variant: TactileActionVariant.filled,
                      icon: const Icon(Icons.copy_rounded, size: 16),
                      label: Text(
                        activeAction == _ExportSheetAction.copying
                            ? '复制中...'
                            : '复制',
                      ),
                      onPressed: () async {
                        if (activeAction != _ExportSheetAction.none ||
                            !mounted) {
                          return;
                        }
                        setSheetState(() {
                          activeAction = _ExportSheetAction.copying;
                          actionError = null;
                        });
                        try {
                          final encoded = await buildJsonAsync();
                          await Clipboard.setData(ClipboardData(text: encoded));
                          if (sheetCtx.mounted) Navigator.of(sheetCtx).pop();
                          if (!mounted) return;
                          showAppSnackBar(
                            context,
                            message: '完整 JSON 诊断包已复制',
                            type: AppSnackBarType.copy,
                          );
                        } catch (e) {
                          widget.model.diagnostics.recordError(
                            DiagnosticCategory.app,
                            'debug_export_copy_failed',
                            e,
                          );
                          if (innerCtx.mounted) {
                            setSheetState(() {
                              activeAction = _ExportSheetAction.none;
                              actionError = '复制失败: $e';
                            });
                          } else if (mounted) {
                            showAppSnackBar(
                              context,
                              message: '复制失败: $e',
                              type: AppSnackBarType.error,
                            );
                          }
                        }
                      },
                    ),
                    TactileActionButton(
                      variant: TactileActionVariant.outlined,
                      icon: const Icon(Icons.save_alt_rounded, size: 16),
                      label: Text(
                        activeAction == _ExportSheetAction.saving
                            ? '保存中...'
                            : '保存为文件',
                      ),
                      onPressed: () async {
                        if (activeAction != _ExportSheetAction.none ||
                            !mounted) {
                          return;
                        }
                        setSheetState(() {
                          activeAction = _ExportSheetAction.saving;
                          actionError = null;
                        });
                        try {
                          final encoded = await buildJsonAsync();
                          final res = await widget.model.diagnostics
                              .exportReportWithPicker(encoded);
                          if (res.cancelled) {
                            if (innerCtx.mounted) {
                              setSheetState(() {
                                activeAction = _ExportSheetAction.none;
                              });
                            }
                            return;
                          }
                          final location = res.location ?? '';
                          final isFilePath =
                              location.contains('/') || location.contains('\\');
                          var copiedPath = false;
                          if (isFilePath) {
                            try {
                              await Clipboard.setData(
                                ClipboardData(text: location),
                              );
                              copiedPath = true;
                            } catch (_) {}
                          }
                          if (sheetCtx.mounted) Navigator.of(sheetCtx).pop();
                          if (!mounted) return;
                          showAppSnackBar(
                            context,
                            message: copiedPath
                                ? '已保存并复制路径: $location'
                                : (location.isNotEmpty
                                      ? '已保存: $location'
                                      : '诊断包已保存'),
                            type: copiedPath
                                ? AppSnackBarType.copy
                                : AppSnackBarType.success,
                          );
                        } catch (e) {
                          widget.model.diagnostics.recordError(
                            DiagnosticCategory.storage,
                            'debug_export_file_failed',
                            e,
                          );
                          if (innerCtx.mounted) {
                            setSheetState(() {
                              activeAction = _ExportSheetAction.none;
                              actionError = '保存失败: $e';
                            });
                          } else if (mounted) {
                            showAppSnackBar(
                              context,
                              message: '保存失败: $e',
                              type: AppSnackBarType.error,
                            );
                          }
                        }
                      },
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    const tabs = <Widget>[
      Tab(text: '概览'),
      Tab(text: '请求与事件'),
      Tab(text: '课表与学业'),
      Tab(text: '提醒与小组件'),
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
          bottom: const TabBar(isScrollable: true, tabs: tabs),
        ),
        body: TabBarView(
          children: <Widget>[
            ListenableBuilder(
              listenable: _liveSources,
              builder: (context, _) => _OverviewTab(
                snapshot: _snapshot(context),
                reminders: widget.reminders,
                onResample: _sampleAsyncDiagnostics,
                showDestructiveTools: widget.showDestructiveTools,
              ),
            ),
            ListenableBuilder(
              listenable: _liveSources,
              builder: (context, _) =>
                  _NetworkAndEventsTab(model: widget.model),
            ),
            ListenableBuilder(
              listenable: _liveSources,
              builder: (context, _) => _DataTab(model: widget.model),
            ),
            ListenableBuilder(
              listenable: _liveSources,
              builder: (context, _) => _ReminderAndWidgetTab(
                snapshot: _snapshot(context),
                reminders: widget.reminders,
                desktopWidgets: widget.desktopWidgets,
                onResample: _sampleAsyncDiagnostics,
                showDestructiveTools: widget.showDestructiveTools,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 公共小部件与闭环动作工具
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

class _CopyTextCard extends StatelessWidget {
  const _CopyTextCard({
    required this.title,
    required this.text,
    required this.copyMessage,
  });

  final String title;
  final String? text;
  final String copyMessage;

  @override
  Widget build(BuildContext context) {
    final content = text ?? '';
    return _SectionCard(
      title: '$title（${content.length} 字符）',
      trailing: TactileActionButton(
        variant: TactileActionVariant.text,
        icon: const Icon(Icons.copy, size: 16),
        label: const Text('复制'),
        onPressed: text == null
            ? null
            : () => _copyText(context, content, copyMessage),
      ),
      child: _CollapsibleText(text: content),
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
                  width: 92,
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

class _FilterChipBar<T> extends StatelessWidget {
  const _FilterChipBar({
    required this.items,
    required this.selected,
    required this.onSelected,
  });

  final List<(T, String)> items;
  final T selected;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: <Widget>[
          for (final (value, label) in items)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ChoiceChip(
                label: Text(label),
                selected: selected == value,
                onSelected: (_) => onSelected(value),
              ),
            ),
        ],
      ),
    );
  }
}

/// 懒格式化 JSON 展开项：折叠态零格式化开销，仅展开后才 pretty-print。
class _LazyJsonTile extends StatefulWidget {
  const _LazyJsonTile({
    required this.title,
    required this.subtitle,
    required this.data,
    this.leading,
    this.copyLabel,
    this.copyMessage,
    this.inCard = false,
    this.disableHeaderSelection = false,
  });

  final String title;
  final String subtitle;
  final Map<String, Object?> data;
  final Widget? leading;
  final String? copyLabel;
  final String? copyMessage;
  final bool inCard;
  final bool disableHeaderSelection;

  @override
  State<_LazyJsonTile> createState() => _LazyJsonTileState();
}

class _LazyJsonTileState extends State<_LazyJsonTile> {
  bool _expanded = false;
  String? _formatted;

  @override
  void didUpdateWidget(covariant _LazyJsonTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.data, widget.data)) _formatted = null;
  }

  String _ensureFormatted() =>
      _formatted ??= const JsonEncoder.withIndent('  ').convert(widget.data);

  @override
  Widget build(BuildContext context) {
    Widget header(Widget w) => widget.disableHeaderSelection
        ? SelectionContainer.disabled(child: w)
        : w;

    final tile = ExpansionTile(
      dense: true,
      initiallyExpanded: _expanded,
      onExpansionChanged: (v) {
        if (_expanded != v) setState(() => _expanded = v);
      },
      leading: widget.leading,
      title: header(Text(widget.title, style: const TextStyle(fontSize: 12.5))),
      subtitle: header(
        Text(
          widget.subtitle,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 11),
        ),
      ),
      children: !_expanded || widget.data.isEmpty
          ? const <Widget>[]
          : <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    if (widget.copyLabel != null)
                      SelectionContainer.disabled(
                        child: Align(
                          alignment: Alignment.centerRight,
                          child: TactileActionButton(
                            variant: TactileActionVariant.text,
                            icon: const Icon(Icons.copy, size: 16),
                            label: Text(widget.copyLabel!),
                            onPressed: () => _copyText(
                              context,
                              _ensureFormatted(),
                              widget.copyMessage ?? '已复制',
                            ),
                          ),
                        ),
                      ),
                    Text(
                      _ensureFormatted(),
                      style: const TextStyle(
                        fontSize: 11,
                        fontFamily: 'monospace',
                      ),
                    ),
                  ],
                ),
              ),
            ],
    );

    return widget.inCard
        ? Card(margin: const EdgeInsets.only(bottom: 6), child: tile)
        : tile;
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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          _expanded || !long
              ? text
              : '${text.substring(0, _previewLength)}\n...',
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

/// 统一执行闭环调试动作：可选确认 → 执行 → 记录事件 → 可选重采样 → 弹提示。
Future<void> _runDebugAction(
  BuildContext context, {
  required AppModel model,
  required DiagnosticCategory category,
  required String event,
  required FutureOr<void> Function() action,
  required String successMessage,
  Future<void> Function()? onResample,
  (String title, String content)? confirm,
}) async {
  if (confirm != null) {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(confirm.$1),
        content: Text(confirm.$2),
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
    if (ok != true) return;
  }
  try {
    await action();
    model.diagnostics.record(category, event, message: successMessage);
    if (onResample != null) await onResample();
    if (context.mounted) {
      showAppSnackBar(
        context,
        message: successMessage,
        type: AppSnackBarType.success,
      );
    }
  } catch (error) {
    model.diagnostics.recordError(category, '${event}_failed', error);
    if (context.mounted) {
      showAppSnackBar(
        context,
        message: '操作失败: $error',
        type: AppSnackBarType.error,
      );
    }
  }
}

void _copyText(BuildContext context, String text, String message) {
  unawaited(Clipboard.setData(ClipboardData(text: text)));
  showAppSnackBar(context, message: message, type: AppSnackBarType.copy);
}

String _formatShortTime(int timestampMs) {
  final dt = DateTime.fromMillisecondsSinceEpoch(timestampMs);
  String pad(int v, [int w = 2]) => v.toString().padLeft(w, '0');
  return '${pad(dt.hour)}:${pad(dt.minute)}:${pad(dt.second)}.${pad(dt.millisecond, 3)}';
}

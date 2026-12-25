part of '../debug_page.dart';

enum _TraceFilter { all, issues, http, events, previous }

sealed class _TraceItem {
  const _TraceItem({required this.timestampMs, required this.order});
  final int timestampMs;
  final int order;
  bool get isIssue;
  String get searchHaystack;
  String toCopyLine();
}

final class _HttpTraceItem extends _TraceItem {
  _HttpTraceItem(this.log, {required super.order})
    : super(timestampMs: log.timestampMs ?? 0);

  final RequestLog log;

  @override
  bool get isIssue =>
      log.status < 200 ||
      log.status >= 400 ||
      log.issue != null ||
      log.errorCode != null;

  @override
  String get searchHaystack =>
      '${log.method} ${log.status} ${log.url} ${log.issue ?? ''} ${log.errorCode ?? ''} ${log.purpose.name}'
          .toLowerCase();

  @override
  String toCopyLine() =>
      '${log.timestampMs == null ? '' : '${_formatShortTime(log.timestampMs!)} '}'
      '[HTTP] ${log.method} ${log.url} [${log.status}'
      '${log.durationMs == null ? '' : ' ${log.durationMs}ms'}'
      '${log.issue == null ? '' : ' ${log.issue}'}'
      '${log.errorCode == null ? '' : ' ${log.errorCode}'}] ${log.purpose.name}';
}

final class _EventTraceItem extends _TraceItem {
  _EventTraceItem(this.event, {required super.order})
    : super(timestampMs: event.timestampMs);

  final DiagnosticEvent event;

  @override
  bool get isIssue => event.level != DiagLevel.info;

  @override
  String get searchHaystack =>
      '${event.category.name} ${event.level.name} ${event.event} ${event.message}'
          .toLowerCase();

  @override
  String toCopyLine() =>
      '${_formatShortTime(event.timestampMs)} [${event.level.name}/${event.category.name}] '
      '${event.event}${event.message.isEmpty ? '' : ' · ${event.message}'}'
      '${event.data.isEmpty ? '' : ' ${jsonEncode(event.data)}'}';
}

/// 统一时间线：将 HTTP 请求与诊断事件按时间戳交错合流，一屏追踪完整因果链。
class _NetworkAndEventsTab extends StatefulWidget {
  const _NetworkAndEventsTab({required this.model});

  final AppModel model;

  @override
  State<_NetworkAndEventsTab> createState() => _NetworkAndEventsTabState();
}

class _NetworkAndEventsTabState extends State<_NetworkAndEventsTab> {
  _TraceFilter _filter = _TraceFilter.all;
  String _query = '';
  Object? _sortedKey;
  List<_TraceItem> _sortedBase = const <_TraceItem>[];

  List<_TraceItem> _buildEntries() {
    final model = widget.model;
    final reqLog = model.session.requestLog;
    final events = model.diagnostics.events;
    final prevEvents = model.diagnostics.previousSessionEvents;
    final nextKey = Object.hash(
      _filter,
      reqLog.length,
      reqLog.isEmpty ? null : reqLog.last,
      events.length,
      events.isEmpty ? null : events.last,
      prevEvents.length,
      prevEvents.isEmpty ? null : prevEvents.last,
    );
    if (nextKey != _sortedKey) {
      _sortedKey = nextKey;
      final items = <_TraceItem>[];
      var order = 0;

      if (_filter == _TraceFilter.previous) {
        for (final ev in prevEvents) {
          items.add(_EventTraceItem(ev, order: order++));
        }
      } else {
        if (_filter != _TraceFilter.events) {
          for (final req in reqLog) {
            items.add(_HttpTraceItem(req, order: order++));
          }
        }
        if (_filter != _TraceFilter.http) {
          for (final ev in events) {
            items.add(_EventTraceItem(ev, order: order++));
          }
        }
      }

      // 倒序（最新在前）；同毫秒按插入顺序倒排。
      items.sort((a, b) {
        final ts = b.timestampMs.compareTo(a.timestampMs);
        return ts != 0 ? ts : b.order.compareTo(a.order);
      });
      _sortedBase = _filter == _TraceFilter.issues
          ? items.where((item) => item.isIssue).toList(growable: false)
          : items;
    }

    final kw = _query.trim().toLowerCase();
    if (kw.isEmpty) return _sortedBase;
    return _sortedBase
        .where((item) => item.searchHaystack.contains(kw))
        .toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    final model = widget.model;
    final diag = model.diagnostics;
    final entries = _buildEntries();

    return Column(
      children: <Widget>[
        const SizedBox(height: 8),
        _FilterChipBar<_TraceFilter>(
          items: <(_TraceFilter, String)>[
            (_TraceFilter.all, '全部'),
            (_TraceFilter.issues, '仅异常'),
            (_TraceFilter.http, 'HTTP (${model.session.requestLog.length})'),
            (_TraceFilter.events, '事件 (${diag.events.length})'),
            (
              _TraceFilter.previous,
              '上次会话 (${diag.previousSessionEvents.length})',
            ),
          ],
          selected: _filter,
          onSelected: (v) => setState(() => _filter = v),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 12, 6),
          child: Row(
            children: <Widget>[
              Expanded(
                child: TextField(
                  decoration: const InputDecoration(
                    isDense: true,
                    hintText: '筛选 URL / 事件名 / 错误码',
                    prefixIcon: Icon(Icons.search_rounded, size: 18),
                  ),
                  onChanged: (v) => setState(() => _query = v),
                ),
              ),
              const SizedBox(width: 4),
              TactileIconButton(
                icon: const Icon(Icons.copy_rounded),
                size: 34,
                iconSize: 18,
                surfaceStyle: TactileSurfaceStyle.tinted,
                tooltip: '复制当前列表',
                onPressed: entries.isEmpty
                    ? null
                    : () => _copyText(
                        context,
                        entries.map((e) => e.toCopyLine()).join('\n'),
                        '已复制 ${entries.length} 条记录',
                      ),
              ),
              const SizedBox(width: 4),
              TactileIconButton(
                icon: const Icon(Icons.delete_outline_rounded),
                size: 34,
                iconSize: 18,
                surfaceStyle: TactileSurfaceStyle.tinted,
                tooltip: _filter == _TraceFilter.previous ? '清空历史日志' : '清空本次事件',
                onPressed: () async {
                  if (_filter == _TraceFilter.previous) {
                    await diag.clearPersistedEvents();
                  } else {
                    diag.clearMemoryEvents();
                  }
                  if (context.mounted) {
                    showAppSnackBar(
                      context,
                      message: _filter == _TraceFilter.previous
                          ? '已清空历史日志'
                          : '已清空本次事件',
                      type: AppSnackBarType.success,
                    );
                  }
                },
              ),
            ],
          ),
        ),
        if (model.status == AppStatus.failed)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Icon(
                  Icons.error_outline,
                  size: 16,
                  color: Theme.of(context).colorScheme.error,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '本次失败：${model.errorCode.isEmpty ? '未分类' : model.errorCode}'
                    '${model.message.isEmpty ? '' : ' · ${model.message}'}',
                    style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              ],
            ),
          ),
        Expanded(
          child: entries.isEmpty
              ? Center(
                  child: Text(_query.trim().isNotEmpty ? '无匹配记录' : '暂无请求与诊断事件'),
                )
              : ListView.separated(
                  itemCount: entries.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (context, index) => switch (entries[index]) {
                    _HttpTraceItem(:final log) => _buildHttpTile(context, log),
                    _EventTraceItem(:final event) => _buildEventTile(
                      context,
                      event,
                    ),
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildHttpTile(BuildContext context, RequestLog item) {
    final ok =
        item.status >= 200 &&
        item.status < 400 &&
        item.issue == null &&
        item.errorCode == null;
    final serverSide =
        item.status == 0 ||
        item.status >= 500 ||
        (item.issue != null && !item.issue!.startsWith('HTTP 4'));
    final colors = AppColors.of(context);
    final badgeColor = ok
        ? colors.success
        : (serverSide ? Theme.of(context).colorScheme.error : colors.warning);
    return ListTile(
      dense: true,
      leading: Container(
        width: 40,
        padding: const EdgeInsets.symmetric(vertical: 3),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: badgeColor.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(AppRadius.micro),
        ),
        child: Text(
          item.status == 0 ? 'ERR' : '${item.status}',
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            color: badgeColor,
          ),
        ),
      ),
      title: Text(
        '${item.method}'
        '${item.durationMs == null ? '' : ' · ${item.durationMs}ms'}'
        '${item.issue == null ? '' : ' · ${item.issue}'}'
        '${item.errorCode == null ? '' : ' [${item.errorCode}]'}',
        style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
      ),
      subtitle: Text(
        '${item.timestampMs == null ? '' : '${_formatShortTime(item.timestampMs!)} '}'
        '${item.url}',
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 11),
      ),
      trailing: Text(item.purpose.name, style: const TextStyle(fontSize: 10)),
      onTap: () => _showRequestDetail(item),
    );
  }

  Widget _buildEventTile(BuildContext context, DiagnosticEvent ev) {
    final colors = AppColors.of(context);
    final color = switch (ev.level) {
      DiagLevel.info => colors.success,
      DiagLevel.warning => colors.warning,
      DiagLevel.error => Theme.of(context).colorScheme.error,
    };
    return _LazyJsonTile(
      leading: SizedBox(
        width: 40,
        child: Center(child: Icon(Icons.circle, size: 9, color: color)),
      ),
      title: '[${ev.category.name}] ${ev.event}',
      subtitle:
          '${_formatShortTime(ev.timestampMs)}'
          '${ev.message.isEmpty ? '' : ' · ${ev.message}'}',
      data: ev.data,
    );
  }

  void _showRequestDetail(RequestLog item) {
    unawaited(
      showAppModalBottomSheet<void>(
        context: context,
        builder: (ctx) => ScrollableBottomSheetFrame(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
          child: SelectionArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        '${item.method} ${item.status}',
                        style: Theme.of(ctx).textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w600),
                      ),
                    ),
                    TactileActionButton(
                      variant: TactileActionVariant.text,
                      icon: const Icon(Icons.copy, size: 16),
                      label: const Text('复制'),
                      onPressed: () => _copyText(
                        context,
                        '${item.method} ${item.status}\nURL: ${item.url}\n'
                            '${item.redirectTo == null ? '' : 'Location: ${item.redirectTo}\n'}'
                            '${item.issue == null ? '' : 'Issue: ${item.issue}\n'}'
                            '${item.errorCode == null ? '' : 'ErrorCode: ${item.errorCode}\n'}'
                            '${item.errorMessage == null ? '' : 'Error: ${item.errorMessage}\n'}'
                            '${item.bodyPreview ?? ''}',
                        '请求详情已复制',
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                _KeyValueRows(
                  rows: <(String, String)>[
                    ('URL', item.url),
                    ('用途', item.purpose.name),
                    if (item.timestampMs != null)
                      ('时间', _formatShortTime(item.timestampMs!)),
                    if (item.durationMs != null)
                      ('耗时', '${item.durationMs} ms'),
                    if (item.contentType != null) ('类型', item.contentType!),
                    if (item.responseBytes != null)
                      ('响应大小', '${item.responseBytes} B'),
                    if (item.redirectTo != null) ('重定向至', item.redirectTo!),
                    if (item.issue != null) ('诊断标记', item.issue!),
                    if (item.errorCode != null) ('错误码', item.errorCode!),
                    if (item.errorMessage != null) ('异常信息', item.errorMessage!),
                  ],
                ),
                if (item.bodyPreview != null &&
                    item.bodyPreview!.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 8),
                  const Text(
                    '脱敏响应摘要',
                    style: TextStyle(fontWeight: FontWeight.w600, fontSize: 12),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    item.bodyPreview!,
                    style: const TextStyle(
                      fontSize: 11,
                      fontFamily: 'monospace',
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

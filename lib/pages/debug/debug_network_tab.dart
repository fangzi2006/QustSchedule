part of '../debug_page.dart';

class _NetworkAndEventsTab extends StatefulWidget {
  const _NetworkAndEventsTab({required this.model});

  final AppModel model;

  @override
  State<_NetworkAndEventsTab> createState() => _NetworkAndEventsTabState();
}

class _NetworkAndEventsTabState extends State<_NetworkAndEventsTab> {
  int _mode = 0; // 0 = HTTP 请求, 1 = 事件时间线
  int _reqFilter = 0; // 0=全部, 1=仅异常, 2=auth, 3=query
  String _query = '';
  bool _showPreviousSession = false;
  DiagnosticCategory? _eventCategory;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
          child: Row(
            children: <Widget>[
              Expanded(
                child: SegmentedButton<int>(
                  showSelectedIcon: false,
                  segments: const <ButtonSegment<int>>[
                    ButtonSegment<int>(value: 0, label: Text('HTTP 请求')),
                    ButtonSegment<int>(value: 1, label: Text('事件时间线')),
                  ],
                  selected: <int>{_mode},
                  onSelectionChanged: (v) => setState(() => _mode = v.first),
                ),
              ),
              const SizedBox(width: 8),
              TactileActionButton(
                variant: TactileActionVariant.text,
                icon: const Icon(Icons.copy, size: 16),
                label: const Text('复制'),
                onPressed: _mode == 0 ? _copyRequests : _copyEvents,
              ),
            ],
          ),
        ),
        Expanded(child: _mode == 0 ? _buildRequestsView() : _buildEventsView()),
      ],
    );
  }

  void _copyRequests() {
    final log = widget.model.requestLog;
    final text = log
        .map(
          (item) =>
              '${item.timestampMs == null ? '' : '${_formatShortTime(item.timestampMs!)} '}'
              '${item.method} ${item.url} '
              '[${item.status}${item.durationMs == null ? '' : ' ${item.durationMs}ms'}'
              '${item.issue == null ? '' : ' ${item.issue}'}'
              '${item.errorCode == null ? '' : ' ${item.errorCode}'}] '
              '${item.purpose.name}',
        )
        .join('\n');
    _copyText(context, text, '请求记录已复制');
  }

  void _copyEvents() {
    final list = _showPreviousSession
        ? widget.model.diagnostics.previousSessionEvents
        : widget.model.diagnostics.events;
    final text = list
        .map(
          (e) =>
              '${_formatShortTime(e.timestampMs)} [${e.level.name}/${e.category.name}] '
              '${e.event}${e.message.isEmpty ? '' : ' · ${e.message}'}'
              '${e.data.isEmpty ? '' : ' ${jsonEncode(e.data)}'}',
        )
        .join('\n');
    _copyText(context, text, '事件时间线已复制');
  }

  Widget _buildRequestsView() {
    final model = widget.model;
    final all = model.requestLog;
    if (all.isEmpty) {
      return const Center(child: Text('还没有请求记录'));
    }

    final keyword = _query.trim().toLowerCase();
    final filtered = all
        .where((item) {
          final statusOk = item.status >= 200 && item.status < 400;
          final ok = statusOk && item.issue == null && item.errorCode == null;
          if (_reqFilter == 1 && ok) return false;
          if (_reqFilter == 2 && item.purpose != RequestPurpose.auth) {
            return false;
          }
          if (_reqFilter == 3 && item.purpose != RequestPurpose.query) {
            return false;
          }
          if (keyword.isNotEmpty) {
            final hay =
                '${item.url} ${item.status} ${item.issue ?? ''} ${item.errorCode ?? ''}'
                    .toLowerCase();
            if (!hay.contains(keyword)) return false;
          }
          return true;
        })
        .toList(growable: false);

    return Column(
      children: <Widget>[
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: <Widget>[
              for (final (idx, label) in const <(int, String)>[
                (0, '全部'),
                (1, '仅异常'),
                (2, '认证'),
                (3, '查询'),
              ])
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    label: Text(label),
                    selected: _reqFilter == idx,
                    onSelected: (_) => setState(() => _reqFilter = idx),
                  ),
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
          child: TextField(
            decoration: const InputDecoration(
              isDense: true,
              hintText: '筛选 URL / 状态码 / 错误码',
              prefixIcon: Icon(Icons.search_rounded, size: 18),
            ),
            onChanged: (v) => setState(() => _query = v),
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
          child: filtered.isEmpty
              ? const Center(child: Text('无匹配请求'))
              : ListView.separated(
                  itemCount: filtered.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final item = filtered[filtered.length - 1 - index];
                    final issue = item.issue;
                    final statusOk = item.status >= 200 && item.status < 400;
                    final ok =
                        statusOk && issue == null && item.errorCode == null;
                    final serverSide =
                        item.status == 0 ||
                        item.status >= 500 ||
                        (issue != null && !issue.startsWith('HTTP 4'));
                    final colors = AppColors.of(context);
                    final scheme = Theme.of(context).colorScheme;
                    final dur = item.durationMs == null
                        ? ''
                        : ' · ${item.durationMs}ms';
                    final ts = item.timestampMs == null
                        ? ''
                        : '${_formatShortTime(item.timestampMs!)} ';
                    return ListTile(
                      dense: true,
                      leading: Icon(
                        ok ? Icons.check_circle_outline : Icons.error_outline,
                        size: 18,
                        color: ok
                            ? colors.success
                            : (serverSide ? scheme.error : colors.warning),
                      ),
                      title: Text(
                        '${item.method} ${item.status}$dur'
                        '${issue == null ? '' : ' · $issue'}'
                        '${item.errorCode == null ? '' : ' [${item.errorCode}]'}',
                        style: const TextStyle(fontSize: 13),
                      ),
                      subtitle: Text(
                        '$ts${item.url}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11),
                      ),
                      trailing: Text(
                        item.purpose.name,
                        style: const TextStyle(fontSize: 10),
                      ),
                      onTap: () => _showRequestDetail(item),
                    );
                  },
                ),
        ),
      ],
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
                        style: Theme.of(context).textTheme.titleMedium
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

  Widget _buildEventsView() {
    return ListenableBuilder(
      listenable: widget.model.diagnostics,
      builder: (context, _) {
        final raw = _showPreviousSession
            ? widget.model.diagnostics.previousSessionEvents
            : widget.model.diagnostics.events;
        final filtered = raw
            .where(
              (e) => _eventCategory == null || e.category == _eventCategory,
            )
            .toList(growable: false);

        return Column(
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: <Widget>[
                  ChoiceChip(
                    label: Text(
                      '本次会话 (${widget.model.diagnostics.events.length})',
                    ),
                    selected: !_showPreviousSession,
                    onSelected: (_) =>
                        setState(() => _showPreviousSession = false),
                  ),
                  const SizedBox(width: 8),
                  ChoiceChip(
                    label: Text(
                      '上次会话 (${widget.model.diagnostics.previousSessionEvents.length})',
                    ),
                    selected: _showPreviousSession,
                    onSelected: (_) =>
                        setState(() => _showPreviousSession = true),
                  ),
                  const Spacer(),
                  TactileActionButton(
                    variant: TactileActionVariant.text,
                    icon: const Icon(Icons.delete_outline_rounded, size: 16),
                    label: const Text('清空'),
                    onPressed: () async {
                      if (_showPreviousSession) {
                        await widget.model.diagnostics.clearPersistedEvents();
                      } else {
                        widget.model.diagnostics.clearMemoryEvents();
                      }
                      if (context.mounted) {
                        showAppSnackBar(
                          context,
                          message: _showPreviousSession ? '已清空历史日志' : '已清空本次事件',
                          type: AppSnackBarType.success,
                        );
                      }
                    },
                  ),
                ],
              ),
            ),
            const SizedBox(height: 4),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      label: const Text('全部分类'),
                      selected: _eventCategory == null,
                      onSelected: (_) => setState(() => _eventCategory = null),
                    ),
                  ),
                  for (final cat in DiagnosticCategory.values)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        label: Text(cat.name),
                        selected: _eventCategory == cat,
                        onSelected: (_) => setState(() => _eventCategory = cat),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 4),
            Expanded(
              child: filtered.isEmpty
                  ? const Center(child: Text('暂无诊断事件'))
                  : ListView.separated(
                      itemCount: filtered.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        final ev = filtered[filtered.length - 1 - index];
                        return _DiagnosticEventTile(event: ev);
                      },
                    ),
            ),
          ],
        );
      },
    );
  }
}

class _DiagnosticEventTile extends StatefulWidget {
  const _DiagnosticEventTile({required this.event});

  final DiagnosticEvent event;

  @override
  State<_DiagnosticEventTile> createState() => _DiagnosticEventTileState();
}

class _DiagnosticEventTileState extends State<_DiagnosticEventTile> {
  bool _expanded = false;
  String? _formattedData;

  @override
  void didUpdateWidget(covariant _DiagnosticEventTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.event.data, widget.event.data)) {
      _formattedData = null;
    }
  }

  String _ensureFormattedData() =>
      _formattedData ??= const JsonEncoder.withIndent('  ')
          .convert(widget.event.data);

  @override
  Widget build(BuildContext context) {
    final ev = widget.event;
    final colors = AppColors.of(context);
    final scheme = Theme.of(context).colorScheme;
    final color = switch (ev.level) {
      DiagLevel.info => colors.success,
      DiagLevel.warning => colors.warning,
      DiagLevel.error => scheme.error,
    };
    return ExpansionTile(
      dense: true,
      initiallyExpanded: _expanded,
      onExpansionChanged: (expanded) {
        if (_expanded == expanded) return;
        setState(() => _expanded = expanded);
      },
      leading: Icon(Icons.circle, size: 10, color: color),
      title: Text(
        '[${ev.category.name}] ${ev.event}',
        style: const TextStyle(fontSize: 12.5),
      ),
      subtitle: Text(
        '${_formatShortTime(ev.timestampMs)}'
        '${ev.message.isEmpty ? '' : ' · ${ev.message}'}',
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 11),
      ),
      children: !_expanded || ev.data.isEmpty
          ? const <Widget>[]
          : <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    _ensureFormattedData(),
                    style: const TextStyle(
                      fontSize: 11,
                      fontFamily: 'monospace',
                    ),
                  ),
                ),
              ),
            ],
    );
  }
}

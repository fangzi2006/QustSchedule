part of '../debug_page.dart';

class _DataTab extends StatefulWidget {
  const _DataTab({required this.model});

  final AppModel model;

  @override
  State<_DataTab> createState() => _DataTabState();
}

class _DataTabState extends State<_DataTab> {
  int _mode = 0; // 0=原始课表, 1=解析与调课, 2=学业与GPA
  String _rawSearch = '';
  int? _simWeek;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
          child: SegmentedButton<int>(
            showSelectedIcon: false,
            segments: const <ButtonSegment<int>>[
              ButtonSegment<int>(value: 0, label: Text('原始课表')),
              ButtonSegment<int>(value: 1, label: Text('解析与调课')),
              ButtonSegment<int>(value: 2, label: Text('学业与GPA')),
            ],
            selected: <int>{_mode},
            onSelectionChanged: (v) => setState(() => _mode = v.first),
          ),
        ),
        Expanded(
          child: switch (_mode) {
            0 => _buildRawScheduleView(),
            1 => _buildParsedAndRescheduleView(),
            _ => _buildAcademicView(),
          },
        ),
      ],
    );
  }

  Widget _buildRawScheduleView() {
    final model = widget.model;
    final body = model.rawScheduleBody;
    final rows = model.rawScheduleRows;
    final remarkRows = model.session.rawScheduleRemarkRows;
    final termsRaw = model.session.rawTermsBody;

    if (body == null &&
        rows.isEmpty &&
        remarkRows.isEmpty &&
        termsRaw == null) {
      return const Center(child: Text('还没有获取过课表'));
    }

    final query = _rawSearch.trim().toLowerCase();
    final matchedRows = <({int index, Map<String, dynamic> row})>[];
    for (var i = 0; i < rows.length; i++) {
      final row = rows[i];
      if (query.isEmpty) {
        matchedRows.add((index: i, row: row));
        continue;
      }
      final name = '${row['kcmc'] ?? row['KCMC'] ?? ''}'.toLowerCase();
      final day = '${row['xqj'] ?? row['XQJ'] ?? ''}'.toLowerCase();
      if (name.contains(query) || day == query) {
        matchedRows.add((index: i, row: row));
      }
    }

    final headerItems = <Widget>[
      _SectionCard(
        title: '原始响应（${body?.length ?? 0} 字符）',
        trailing: TactileActionButton(
          variant: TactileActionVariant.text,
          icon: const Icon(Icons.copy, size: 16),
          label: const Text('复制'),
          onPressed: body == null
              ? null
              : () => _copyText(context, body, '原始响应已复制'),
        ),
        child: _CollapsibleText(text: body ?? ''),
      ),
      if (termsRaw != null)
        _SectionCard(
          title: '学期页原文（${termsRaw.length} 字符）',
          trailing: TactileActionButton(
            variant: TactileActionVariant.text,
            icon: const Icon(Icons.copy, size: 16),
            label: const Text('复制'),
            onPressed: () => _copyText(context, termsRaw, '学期原文已复制'),
          ),
          child: _CollapsibleText(text: termsRaw),
        ),
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: SelectionContainer.disabled(
          child: TextField(
            decoration: InputDecoration(
              isDense: true,
              hintText: '搜索 kbList 课程名或星期（${rows.length} 行）',
              prefixIcon: const Icon(Icons.search_rounded, size: 18),
            ),
            onChanged: (v) => setState(() => _rawSearch = v),
          ),
        ),
      ),
    ];

    final hasRemarksHeader = remarkRows.isNotEmpty;
    final headerCount = headerItems.length;
    final kbEnd = headerCount + matchedRows.length;
    final remarkHeaderIndex = kbEnd;
    final totalCount = kbEnd + (hasRemarksHeader ? 1 + remarkRows.length : 0);

    return SelectionArea(
      child: ListView.builder(
        padding: const EdgeInsets.all(12),
        itemCount: totalCount,
        itemBuilder: (context, index) {
          if (index < headerCount) {
            return headerItems[index];
          }
          if (index < kbEnd) {
            final item = matchedRows[index - headerCount];
            return _RawRowTile(index: item.index, row: item.row);
          }
          if (hasRemarksHeader && index == remarkHeaderIndex) {
            return Padding(
              padding: const EdgeInsets.only(top: 12, bottom: 6),
              child: SelectionContainer.disabled(
                child: Text(
                  'sjkList 备注原始行（${remarkRows.length}）',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
            );
          }
          final remarkIndex = index - remarkHeaderIndex - 1;
          return _RawRowTile(index: remarkIndex, row: remarkRows[remarkIndex]);
        },
      ),
    );
  }

  Widget _buildParsedAndRescheduleView() {
    final model = widget.model;
    final entries = model.schedule?.entries ?? const <ScheduleEntry>[];
    final remarks = model.scheduleRemarks;
    final maxWeek = model.maxWeek;
    final selectedWeek = (_simWeek ?? model.week).clamp(1, maxWeek);
    final termStart = model.termStart;
    final weekView = (model.schedule != null && termStart != null)
        ? rescheduleWeekView(
            entries,
            model.reschedules,
            termStart,
            selectedWeek,
            maxWeek: maxWeek,
          )
        : const RescheduleWeekView();
    final conflicts = conflictLayout(weekView.entries);
    final multiSlotCount = conflicts.values
        .where((slot) => slot.total > 1)
        .length;

    final rawTerms = model.terms?.items ?? const <Term>[];
    final enrollmentYear = parseEnrollmentYear(model.studentId);
    final filteredTerms = rawTerms.isEmpty
        ? const <Term>[]
        : filterTerms(
            terms: rawTerms,
            studentId: model.studentId,
            currentTermId: model.termId,
          );
    final rawWeekCount = entriesOfWeek(entries, selectedWeek).length;
    final displacedCount = weekView.conflicts.values.fold<int>(
      0,
      (sum, list) => sum + list.length,
    );
    final activeTable = model.activeTimetable;

    final headerCards = <Widget>[
      _SectionCard(
        title: '调课与冲突模拟（第 $selectedWeek 周）',
        trailing: SelectionContainer.disabled(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              IconButton(
                icon: const Icon(Icons.chevron_left_rounded, size: 20),
                onPressed: selectedWeek > 1
                    ? () => setState(() => _simWeek = selectedWeek - 1)
                    : null,
              ),
              Text('W$selectedWeek', style: const TextStyle(fontSize: 12)),
              IconButton(
                icon: const Icon(Icons.chevron_right_rounded, size: 20),
                onPressed: selectedWeek < maxWeek
                    ? () => setState(() => _simWeek = selectedWeek + 1)
                    : null,
              ),
            ],
          ),
        ),
        child: _KeyValueRows(
          rows: <(String, String)>[
            ('调课规则数', '${model.reschedules.length} 条'),
            ('原始本周课', '$rawWeekCount 条'),
            ('调课后本周课', '${weekView.entries.length} 条'),
            ('被顶原课', '$displacedCount 条'),
            (
              '调课冲突日',
              weekView.conflicts.isEmpty
                  ? '无'
                  : weekView.conflicts.entries
                        .map((e) => '周${e.key}:${e.value.length}')
                        .join(', '),
            ),
            ('网格重叠槽位', '$multiSlotCount 条'),
          ],
        ),
      ),
      _SectionCard(
        title: '作息与学期过滤追踪',
        child: _KeyValueRows(
          rows: <(String, String)>[
            (
              '命中作息表',
              activeTable == null
                  ? '无'
                  : '${activeTable.name} (${activeTable.sectionCount} 节)',
            ),
            (
              '节数对齐',
              '设置=${model.sectionCount} · 数据最大=${model.scheduleState.dataMaxPeriod} · 网格=${model.gridSectionCount}',
            ),
            ('推导入学年', enrollmentYear?.toString() ?? '未知'),
            ('学期过滤', '原始 ${rawTerms.length} 个 → 过滤后 ${filteredTerms.length} 个'),
          ],
        ),
      ),
      Padding(
        padding: const EdgeInsets.only(top: 4, bottom: 6),
        child: SelectionContainer.disabled(
          child: Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  '解析课表条目（${entries.length}）',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
              TactileActionButton(
                variant: TactileActionVariant.text,
                icon: const Icon(Icons.copy, size: 16),
                label: const Text('复制'),
                onPressed: entries.isEmpty
                    ? null
                    : () => _copyText(
                        context,
                        entries.map(_describeEntry).join('\n'),
                        '解析结果已复制',
                      ),
              ),
            ],
          ),
        ),
      ),
    ];

    final headerCount = headerCards.length;
    final entrySlots = entries.isEmpty ? 1 : entries.length;
    final entriesEnd = headerCount + entrySlots;
    final totalCount = entriesEnd + (remarks.isNotEmpty ? 1 : 0);

    return SelectionArea(
      child: ListView.builder(
        padding: const EdgeInsets.all(12),
        itemCount: totalCount,
        itemBuilder: (context, index) {
          if (index < headerCount) {
            return headerCards[index];
          }
          if (index < entriesEnd) {
            if (entries.isEmpty) {
              return const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Text('还没有解析结果'),
              );
            }
            final entry = entries[index - headerCount];
            return Card(
              margin: const EdgeInsets.only(bottom: 6),
              child: ListTile(
                dense: true,
                title: Text(entry.name, style: const TextStyle(fontSize: 13)),
                subtitle: Text(
                  '周${entry.day} 第${entry.startPeriod}-${entry.endPeriod}节 · '
                  '${entry.weeks.isEmpty ? '每周(空周次)' : compressWeeks(entry.weeks)} · '
                  '${entry.location ?? '-'} ${entry.teacher ?? '-'}',
                  style: const TextStyle(fontSize: 11),
                ),
                onTap: () => showEntryDetails(context, entry, selectedWeek),
              ),
            );
          }
          return Padding(
            padding: const EdgeInsets.only(top: 6),
            child: _SectionCard(
              title: '实践 / 其他备注（${remarks.length}）',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  for (final r in remarks)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(
                        '[${r.practical ? '实践' : '其他'}] ${r.courseName ?? ''} ${r.content}',
                        style: const TextStyle(fontSize: 11.5),
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildAcademicView() {
    final model = widget.model;
    final exams = model.exams;
    final grades = model.grades;
    final stats = model.gradeStats;
    final rawExams = model.session.rawExamsBody;
    final rawGrades = model.session.rawGradesBody;

    return SelectionArea(
      child: ListView(
        padding: const EdgeInsets.all(12),
        children: <Widget>[
          _SectionCard(
            title: '学业状态与 GPA 统计',
            trailing: SelectionContainer.disabled(
              child: TactileActionButton(
                variant: TactileActionVariant.tonal,
                icon: const Icon(Icons.refresh_rounded, size: 15),
                label: const Text('强刷学业'),
                onPressed: () => unawaited(model.refreshAcademicData()),
              ),
            ),
            child: _KeyValueRows(
              rows: <(String, String)>[
                (
                  '目标学期',
                  model.academicTermId.isEmpty ? '-' : model.academicTermId,
                ),
                (
                  '已加载学期',
                  model.loadedAcademicTerm.isEmpty
                      ? '-'
                      : model.loadedAcademicTerm,
                ),
                (
                  '跨学期隔离',
                  model.loadedAcademicTerm == model.termId
                      ? '同学期（允许注入小组件）'
                      : '跨学期隔离中',
                ),
                ('未评教拦截', '${model.isNotEvaluated}'),
                ('最近错误', model.academicError ?? '-'),
                ('考试 / 成绩', '${exams.length} 场 · ${grades.length} 门'),
                (
                  'GPA 汇总',
                  '加权=${stats.averageGpa.toStringAsFixed(3)} · 总学分=${stats.totalCredits} · 通过=${stats.passedCourses}/${stats.totalCourses}',
                ),
              ],
            ),
          ),
          _SectionCard(
            title: '考试解析对照（${exams.length}）',
            child: exams.isEmpty
                ? const Text('当前学期暂无考试数据')
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      for (final e in exams)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Text(
                            '${e.courseName} · raw="${e.rawTimeStr}" · '
                            'end=${e.effectiveEndTime?.toIso8601String() ?? '-'} · '
                            '${e.classroom} ${e.seatNumber}',
                            style: const TextStyle(fontSize: 11.5),
                          ),
                        ),
                    ],
                  ),
          ),
          _SectionCard(
            title: '成绩与 GPA 核算明细（${grades.length}）',
            child: grades.isEmpty
                ? const Text('当前学期暂无成绩数据')
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      for (final g in grades)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 5),
                          child: Text(
                            '${g.courseName} · 分=${g.rawScore} (num=${g.numericScore ?? '-'}) · '
                            '学分=${g.credit} · 绩点=${g.gradePoint ?? '-'} · '
                            '${GradeStats.isGradePassed(g) ? '及格' : '未过'}',
                            style: const TextStyle(fontSize: 11.5),
                          ),
                        ),
                    ],
                  ),
          ),
          if (rawExams != null)
            _SectionCard(
              title: '考试原始响应（${rawExams.length} 字符）',
              trailing: TactileActionButton(
                variant: TactileActionVariant.text,
                icon: const Icon(Icons.copy, size: 16),
                label: const Text('复制'),
                onPressed: () => _copyText(context, rawExams, '考试原始响应已复制'),
              ),
              child: _CollapsibleText(text: rawExams),
            ),
          if (rawGrades != null)
            _SectionCard(
              title: '成绩原始响应（${rawGrades.length} 字符）',
              trailing: TactileActionButton(
                variant: TactileActionVariant.text,
                icon: const Icon(Icons.copy, size: 16),
                label: const Text('复制'),
                onPressed: () => _copyText(context, rawGrades, '成绩原始响应已复制'),
              ),
              child: _CollapsibleText(text: rawGrades),
            ),
        ],
      ),
    );
  }

  static String _describeEntry(ScheduleEntry entry) {
    final buffer = StringBuffer()
      ..write(
        '${entry.name} | 周${entry.day} 第${entry.startPeriod}-${entry.endPeriod}节 | ',
      )
      ..write(entry.weeks.isEmpty ? '每周' : compressWeeks(entry.weeks))
      ..write(' | 周次原始: [${entry.weeks.join(",")}]')
      ..write(' | ${entry.teacher ?? "-"} | ${entry.location ?? "-"}')
      ..write(' | id=${entry.id}');
    for (final detail in entry.details ?? const <ScheduleDetail>[]) {
      buffer.write(' | ${detail.label}=${detail.value}');
    }
    return buffer.toString();
  }
}

class _RawRowTile extends StatefulWidget {
  const _RawRowTile({required this.index, required this.row});

  final int index;
  final Map<String, dynamic> row;

  @override
  State<_RawRowTile> createState() => _RawRowTileState();
}

class _RawRowTileState extends State<_RawRowTile> {
  bool _expanded = false;
  String? _formattedJson;

  @override
  void didUpdateWidget(covariant _RawRowTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.row, widget.row)) {
      _formattedJson = null;
    }
  }

  String _ensureFormattedJson() =>
      _formattedJson ??= const JsonEncoder.withIndent('  ').convert(widget.row);

  @override
  Widget build(BuildContext context) {
    final row = widget.row;
    final name = row['kcmc'] ?? row['KCMC'] ?? row['sjkcgs'] ?? '(无课程名)';
    final day = row['xqj'] ?? row['XQJ'] ?? '?';
    final periods =
        row['jcs'] ?? row['JCS'] ?? row['jcor'] ?? row['JCOR'] ?? '?';
    final weeks = row['zcd'] ?? row['ZCD'] ?? '?';
    return Card(
      margin: const EdgeInsets.only(bottom: 6),
      child: ExpansionTile(
        dense: true,
        initiallyExpanded: _expanded,
        onExpansionChanged: (expanded) {
          if (_expanded == expanded) return;
          setState(() => _expanded = expanded);
        },
        title: SelectionContainer.disabled(
          child: Text('$name', style: const TextStyle(fontSize: 13)),
        ),
        subtitle: SelectionContainer.disabled(
          child: Text(
            '#${widget.index}  周$day  第$periods节  $weeks',
            style: const TextStyle(fontSize: 11),
          ),
        ),
        children: !_expanded
            ? const <Widget>[]
            : <Widget>[
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      SelectionContainer.disabled(
                        child: Align(
                          alignment: Alignment.centerRight,
                          child: TactileActionButton(
                            variant: TactileActionVariant.text,
                            icon: const Icon(Icons.copy, size: 16),
                            label: const Text('复制这行 JSON'),
                            onPressed: () => _copyText(
                              context,
                              _ensureFormattedJson(),
                              '已复制第 ${widget.index} 行',
                            ),
                          ),
                        ),
                      ),
                      Text(
                        _ensureFormattedJson(),
                        style: const TextStyle(
                          fontSize: 11,
                          fontFamily: 'monospace',
                        ),
                      ),
                    ],
                  ),
                ),
              ],
      ),
    );
  }
}

part of '../debug_page.dart';

class _DataTab extends StatefulWidget {
  const _DataTab({required this.model});

  final AppModel model;

  @override
  State<_DataTab> createState() => _DataTabState();
}

class _DataTabState extends State<_DataTab> {
  final TextEditingController _rawSearchCtrl = TextEditingController();
  int _mode = 0; // 0=原始课表, 1=解析与调课, 2=学业与GPA
  String _rawSearch = '';
  int? _simWeek;

  @override
  void dispose() {
    _rawSearchCtrl.dispose();
    super.dispose();
  }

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

  Widget _buildRawRowTile(int index, Map<String, dynamic> row) {
    final name = row['kcmc'] ?? row['KCMC'] ?? row['sjkcgs'] ?? '(无课程名)';
    final day = row['xqj'] ?? row['XQJ'] ?? '?';
    final periods =
        row['jcs'] ?? row['JCS'] ?? row['jcor'] ?? row['JCOR'] ?? '?';
    final weeks = row['zcd'] ?? row['ZCD'] ?? '?';
    return _LazyJsonTile(
      title: '$name',
      subtitle: '#$index  周$day  第$periods节  $weeks',
      data: row,
      copyLabel: '复制这行 JSON',
      copyMessage: '已复制第 $index 行',
      inCard: true,
      disableHeaderSelection: true,
    );
  }

  Widget _buildRawScheduleView() {
    final model = widget.model;
    final body = model.session.rawScheduleBody;
    final rows = model.session.rawScheduleRows;
    final remarkRows = model.session.rawScheduleRemarkRows;
    final termsRaw = model.session.rawTermsBody;

    if (body == null &&
        rows.isEmpty &&
        remarkRows.isEmpty &&
        termsRaw == null) {
      return const Center(child: Text('还没有获取过课表'));
    }

    final query = _rawSearch.trim().toLowerCase();
    final matched = <({int index, Map<String, dynamic> row})>[
      for (var i = 0; i < rows.length; i++)
        if (query.isEmpty ||
            '${rows[i]['kcmc'] ?? rows[i]['KCMC'] ?? ''}'
                .toLowerCase()
                .contains(query) ||
            '${rows[i]['xqj'] ?? rows[i]['XQJ'] ?? ''}'.toLowerCase() == query)
          (index: i, row: rows[i]),
    ];

    final headers = <Widget>[
      _CopyTextCard(title: '原始响应', text: body, copyMessage: '原始响应已复制'),
      if (termsRaw != null)
        _CopyTextCard(title: '学期页原文', text: termsRaw, copyMessage: '学期原文已复制'),
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: SelectionContainer.disabled(
          child: TextField(
            controller: _rawSearchCtrl,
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

    final kbEnd = headers.length + matched.length;
    final total = kbEnd + (remarkRows.isNotEmpty ? 1 + remarkRows.length : 0);

    return SelectionArea(
      child: ListView.builder(
        padding: const EdgeInsets.all(12),
        itemCount: total,
        itemBuilder: (context, index) {
          if (index < headers.length) return headers[index];
          if (index < kbEnd) {
            final item = matched[index - headers.length];
            return _buildRawRowTile(item.index, item.row);
          }
          if (index == kbEnd) {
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
          final idx = index - kbEnd - 1;
          return _buildRawRowTile(idx, remarkRows[idx]);
        },
      ),
    );
  }

  Widget _buildParsedAndRescheduleView() {
    final model = widget.model;
    final entries =
        model.scheduleState.schedule?.entries ?? const <ScheduleEntry>[];
    final remarks = model.scheduleState.scheduleRemarks;
    final maxWeek = model.scheduleState.maxWeek;
    final selectedWeek = (_simWeek ?? model.scheduleState.week).clamp(
      1,
      maxWeek,
    );
    final resolvedWeek = model.scheduleState.resolvedWeekFor(selectedWeek);
    final overlapClusterCount = resolvedWeek.clustersByDay.values
        .expand((list) => list)
        .where((c) => c.items.length > 1)
        .length;
    final rawTerms = model.scheduleState.terms?.items ?? const <Term>[];
    final filteredTerms = rawTerms.isEmpty
        ? const <Term>[]
        : filterTerms(
            terms: rawTerms,
            studentId: model.session.studentId,
            currentTermId: model.scheduleState.termId,
          );
    final activeTable = model.prefs.activeTimetable;

    final headers = <Widget>[
      _SectionCard(
        title: '投影与叠卡模拟（第 $selectedWeek 周）',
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
            (
              '变更层规则',
              '放假/调课 ${model.scheduleOverlay.overlay.dayOverrides.length} · '
                  '改课 ${model.scheduleOverlay.overlay.lessonPatches.length + model.scheduleOverlay.overlay.coursePatches.length} · '
                  '自建 ${model.scheduleOverlay.overlay.customCourses.length}',
            ),
            ('待处理同步冲突', '${model.scheduleOverlay.unresolvedConflictCount} 条'),
            ('原始本周课', '${entriesOfWeek(entries, selectedWeek).length} 条'),
            ('投影后本周课', '${resolvedWeek.items.length} 条'),
            (
              '日期横幅',
              resolvedWeek.dayBanners.isEmpty
                  ? '无'
                  : resolvedWeek.dayBanners.entries
                        .map(
                          (e) => '周${e.key}:${e.value.isHoliday ? '假' : '调'}',
                        )
                        .join(', '),
            ),
            ('重叠叠卡簇', '$overlapClusterCount 组'),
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
              '设置=${model.prefs.sectionCount} · 数据最大=${model.scheduleState.dataMaxPeriod} · 网格=${model.scheduleState.gridSectionCount}',
            ),
            (
              '推导入学年',
              parseEnrollmentYear(model.session.studentId)?.toString() ?? '未知',
            ),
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

    final entriesEnd = headers.length + (entries.isEmpty ? 1 : entries.length);
    final total = entriesEnd + (remarks.isNotEmpty ? 1 : 0);

    return SelectionArea(
      child: ListView.builder(
        padding: const EdgeInsets.all(12),
        itemCount: total,
        itemBuilder: (context, index) {
          if (index < headers.length) return headers[index];
          if (index < entriesEnd) {
            if (entries.isEmpty) {
              return const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Text('还没有解析结果'),
              );
            }
            final entry = entries[index - headers.length];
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
                onTap: () => showEntryDetails(context, entry),
              ),
            );
          }
          return Padding(
            padding: const EdgeInsets.only(top: 6),
            child: _SectionCard(
              title: '实践 / 其他备注（${remarks.length}）',
              child: _linesList(<String>[
                for (final r in remarks)
                  '[${r.practical ? '实践' : '其他'}] ${r.courseName ?? ''} ${r.content}',
              ]),
            ),
          );
        },
      ),
    );
  }

  Widget _buildAcademicView() {
    final model = widget.model;
    final exams = model.academic.exams;
    final grades = model.academic.grades;
    final stats = model.academic.gradeStats;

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
                onPressed: () =>
                    unawaited(model.academic.refreshAcademicData()),
              ),
            ),
            child: _KeyValueRows(
              rows: <(String, String)>[
                (
                  '目标 / 已加载',
                  '${model.academic.academicTermId.isEmpty ? '-' : model.academic.academicTermId} / '
                      '${model.academic.loadedAcademicTerm.isEmpty ? '-' : model.academic.loadedAcademicTerm}',
                ),
                (
                  '跨学期隔离',
                  model.academic.loadedAcademicTerm ==
                          model.scheduleState.termId
                      ? '同学期（允许注入小组件）'
                      : '跨学期隔离中',
                ),
                (
                  '评教 / 错误',
                  '未评教=${model.academic.isNotEvaluated} · ${model.academic.academicError ?? '-'}',
                ),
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
                : _linesList(<String>[
                    for (final e in exams)
                      '${e.courseName} · raw="${e.rawTimeStr}" · '
                          'end=${e.effectiveEndTime?.toIso8601String() ?? '-'} · '
                          '${e.classroom} ${e.seatNumber}',
                  ]),
          ),
          _SectionCard(
            title: '成绩与 GPA 核算明细（${grades.length}）',
            child: grades.isEmpty
                ? const Text('当前学期暂无成绩数据')
                : _linesList(<String>[
                    for (final g in grades)
                      '${g.courseName} · 分=${g.rawScore} (num=${g.numericScore ?? '-'}) · '
                          '学分=${g.credit} · 绩点=${g.gradePoint ?? '-'} · '
                          '${GradeStats.isGradePassed(g) ? '及格' : '未过'}',
                  ]),
          ),
          if (model.session.rawExamsBody != null)
            _CopyTextCard(
              title: '考试原始响应',
              text: model.session.rawExamsBody,
              copyMessage: '考试原始响应已复制',
            ),
          if (model.session.rawGradesBody != null)
            _CopyTextCard(
              title: '成绩原始响应',
              text: model.session.rawGradesBody,
              copyMessage: '成绩原始响应已复制',
            ),
        ],
      ),
    );
  }

  static Widget _linesList(List<String> lines) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: <Widget>[
      for (final line in lines)
        Padding(
          padding: const EdgeInsets.only(bottom: 5),
          child: Text(line, style: const TextStyle(fontSize: 11.5)),
        ),
    ],
  );

  static String _describeEntry(ScheduleEntry entry) {
    final buffer = StringBuffer()
      ..write(
        '${entry.name} | 周${entry.day} 第${entry.startPeriod}-${entry.endPeriod}节 | '
        '${entry.weeks.isEmpty ? '每周' : compressWeeks(entry.weeks)} | '
        '周次原始: [${entry.weeks.join(",")}] | '
        '${entry.teacher ?? "-"} | ${entry.location ?? "-"} | id=${entry.id}',
      );
    for (final d in entry.details ?? const <ScheduleDetail>[]) {
      buffer.write(' | ${d.label}=${d.value}');
    }
    return buffer.toString();
  }
}

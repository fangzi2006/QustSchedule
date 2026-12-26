import 'package:flutter_test/flutter_test.dart';
import 'package:qustschedule/src/term_course_grouper.dart';
import 'package:zf_academic/zf_academic.dart';

void main() {
  group('groupTermCourses', () {
    test('按课程号归类多时段条目并汇总考核方式、学分与分布', () {
      const schedule = Schedule(
        termId: '2026-2027-1',
        maxWeeks: 18,
        entries: <ScheduleEntry>[
          ScheduleEntry(
            id: 'e1',
            name: '数据结构',
            teacher: '张老师',
            location: '崂山校区 弘毅楼B201',
            day: 3,
            startPeriod: 3,
            endPeriod: 4,
            weeks: <int>[1, 2, 3, 4],
            courseCode: 'CS201',
            courseNature: '必修',
            examMethod: '考试',
            details: <ScheduleDetail>[
              ScheduleDetail(id: 'courseCode', label: '课程号', value: 'CS201'),
              ScheduleDetail(id: 'credits', label: '学分', value: '4.0'),
              ScheduleDetail(id: 'sectionName', label: '教学班', value: '计科2401'),
            ],
          ),
          ScheduleEntry(
            id: 'e2',
            name: '数据结构',
            teacher: '张老师',
            location: '崂山校区 弘毅楼B201',
            day: 1,
            startPeriod: 1,
            endPeriod: 2,
            weeks: <int>[1, 2, 5, 6],
            courseCode: 'CS201',
            courseNature: '必修',
            examMethod: '考试',
            details: <ScheduleDetail>[
              ScheduleDetail(id: 'courseCode', label: '课程号', value: 'CS201'),
              ScheduleDetail(id: 'credits', label: '学分', value: '4.0'),
              ScheduleDetail(id: 'sectionName', label: '教学班', value: '计科2401'),
            ],
          ),
          ScheduleEntry(
            id: 'e3',
            name: '工程伦理',
            teacher: '李老师',
            location: '崂山校区 弘毅楼A101',
            day: 5,
            startPeriod: 5,
            endPeriod: 6,
            weeks: <int>[1, 2, 3, 4, 5, 6, 7, 8],
            courseCode: 'GE102',
            courseNature: '选修',
            examMethod: '考查',
            details: <ScheduleDetail>[
              ScheduleDetail(id: 'credits', label: '学分', value: '1.5'),
            ],
          ),
          ScheduleEntry(
            id: 'e4',
            name: '形势与政策',
            teacher: '王老师',
            day: 2,
            startPeriod: 7,
            endPeriod: 8,
            weeks: <int>[9, 10],
          ),
        ],
        remarks: <ScheduleRemark>[
          ScheduleRemark(
            practical: true,
            content: '数据结构课程设计 17-18周',
            courseName: '数据结构课程设计',
          ),
        ],
      );

      final summary = groupTermCourses(schedule);
      expect(summary.courseCount, 3);
      expect(summary.remarkCount, 1);
      expect(summary.hasAnyCredits, isTrue);
      expect(summary.totalCredits, closeTo(5.5, 1e-6));
      expect(summary.examMethodCounts, <String, int>{'考查': 1, '考试': 1});
      expect(summary.unmarkedExamCount, 1);

      // 排序：有课程号的按课程号升序，缺失课程号的排后
      expect(summary.courses.map((c) => c.courseCode).toList(), <String>[
        'CS201',
        'GE102',
        '',
      ]);

      final ds = summary.courses.first;
      expect(ds.name, '数据结构');
      expect(ds.examMethod, '考试');
      expect(ds.courseNature, '必修');
      expect(ds.creditsText, '4.0');
      expect(ds.teachers, <String>['张老师']);
      expect(ds.allWeeks, <int>[1, 2, 3, 4, 5, 6]);
      expect(ds.slots.length, 2);
      // 时段按星期升序排列
      expect(ds.slots[0].day, 1);
      expect(ds.slots[1].day, 3);
      // details 剔除了已单独呈现的 courseCode 与 credits，并去重
      expect(ds.details.map((d) => d.id).toList(), <String>['sectionName']);
    });

    test('缺失直接 courseCode 字段时回退读取 details 里的课程号与 courseKey', () {
      const schedule = Schedule(
        termId: '2026-2027-2',
        maxWeeks: 18,
        entries: <ScheduleEntry>[
          ScheduleEntry(
            id: 'a1',
            name: '离散数学',
            day: 1,
            startPeriod: 1,
            endPeriod: 2,
            weeks: <int>[1, 2],
            details: <ScheduleDetail>[
              ScheduleDetail(id: 'courseCode', label: '课程号', value: 'M001'),
            ],
            examMethod: '闭卷考试',
          ),
          ScheduleEntry(
            id: 'a2',
            name: '离散数学(习题)',
            day: 4,
            startPeriod: 3,
            endPeriod: 4,
            weeks: <int>[3, 4],
            details: <ScheduleDetail>[
              ScheduleDetail(id: 'courseCode', label: '课程号', value: 'M001'),
            ],
            examMethod: '闭卷考试',
          ),
        ],
      );

      final summary = groupTermCourses(schedule);
      expect(summary.courseCount, 1);
      expect(summary.courses.single.courseCode, 'M001');
      expect(summary.courses.single.name, '离散数学');
      expect(summary.courses.single.aliasNames, <String>['离散数学(习题)']);
      expect(summary.courses.single.slots.length, 2);
    });

    test('考核方式归一化：过滤「未安排」占位词并固定排序多有效值，杜绝倒序分裂', () {
      const schedule = Schedule(
        termId: '2026-2027-1',
        maxWeeks: 18,
        entries: <ScheduleEntry>[
          // 课程 A：先「未安排」后「考试」 -> 应收敛为「考试」
          ScheduleEntry(
            id: 'a1',
            name: '大学物理',
            day: 1,
            startPeriod: 1,
            endPeriod: 2,
            weeks: <int>[1, 2],
            courseCode: 'P001',
            examMethod: '未安排',
          ),
          ScheduleEntry(
            id: 'a2',
            name: '大学物理',
            day: 3,
            startPeriod: 1,
            endPeriod: 2,
            weeks: <int>[1, 2],
            courseCode: 'P001',
            examMethod: '考试',
          ),
          // 课程 B：先「考试」后「未安排」 -> 应收敛为「考试」
          ScheduleEntry(
            id: 'b1',
            name: '高等数学',
            day: 2,
            startPeriod: 1,
            endPeriod: 2,
            weeks: <int>[1, 2],
            courseCode: 'P002',
            examMethod: '考试',
          ),
          ScheduleEntry(
            id: 'b2',
            name: '高等数学',
            day: 4,
            startPeriod: 1,
            endPeriod: 2,
            weeks: <int>[1, 2],
            courseCode: 'P002',
            examMethod: '未安排',
          ),
          // 课程 C：全部都是「未安排」 -> 归入未安排（examMethod 为空）
          ScheduleEntry(
            id: 'c1',
            name: '体育',
            day: 5,
            startPeriod: 3,
            endPeriod: 4,
            weeks: <int>[1, 2],
            courseCode: 'P003',
            examMethod: '未安排',
          ),
          // 课程 D / E：同时有「考试」「考查」但先后顺序相反 -> 统一固定序不分裂
          ScheduleEntry(
            id: 'd1',
            name: '混合课1',
            day: 1,
            startPeriod: 5,
            endPeriod: 6,
            weeks: <int>[1],
            courseCode: 'P004',
            examMethod: '考试',
          ),
          ScheduleEntry(
            id: 'd2',
            name: '混合课1',
            day: 2,
            startPeriod: 5,
            endPeriod: 6,
            weeks: <int>[1],
            courseCode: 'P004',
            examMethod: '考查',
          ),
          ScheduleEntry(
            id: 'e1',
            name: '混合课2',
            day: 3,
            startPeriod: 5,
            endPeriod: 6,
            weeks: <int>[1],
            courseCode: 'P005',
            examMethod: '考查',
          ),
          ScheduleEntry(
            id: 'e2',
            name: '混合课2',
            day: 4,
            startPeriod: 5,
            endPeriod: 6,
            weeks: <int>[1],
            courseCode: 'P005',
            examMethod: '考试',
          ),
        ],
      );

      final summary = groupTermCourses(schedule);
      expect(summary.courseCount, 5);
      expect(summary.courses[0].examMethod, '考试');
      expect(summary.courses[1].examMethod, '考试');
      expect(summary.courses[2].examMethod, '');
      expect(summary.courses[3].examMethod, summary.courses[4].examMethod);
      expect(summary.unmarkedExamCount, 1);
      expect(summary.examMethodCounts['考试'], 2);
      expect(summary.examMethodCounts[summary.courses[3].examMethod], 2);
      expect(summary.examMethodCounts.length, 2);
    });
  });

  group('sortTermCourses', () {
    ScheduleEntry make(
      String code,
      String name, {
      List<int> weeks = const <int>[],
      String? nature,
      String? exam,
      String? credits,
    }) => ScheduleEntry(
      id: code,
      name: name,
      day: 1,
      startPeriod: 1,
      endPeriod: 2,
      weeks: weeks,
      courseCode: code,
      courseNature: nature,
      examMethod: exam,
      details: credits == null
          ? null
          : <ScheduleDetail>[
              ScheduleDetail(id: 'credits', label: '学分', value: credits),
            ],
    );

    final sample = groupTermCourses(
      Schedule(
        termId: '2026-2027-1',
        maxWeeks: 18,
        entries: <ScheduleEntry>[
          make(
            'A101',
            '大学英语',
            weeks: <int>[1, 8],
            nature: '必修',
            exam: '考试',
            credits: '2.0',
          ),
          make(
            'B201',
            '高等数学',
            weeks: <int>[1, 16],
            nature: '必修',
            exam: '考试',
            credits: '5.0',
          ),
          make(
            'C301',
            '工程伦理',
            weeks: <int>[9, 12],
            nature: '选修',
            exam: '考查',
            credits: '1.5',
          ),
          make('D401', '形势与政策'),
        ],
      ),
    ).courses;

    List<String> names(TermCourseSortField field, {bool desc = false}) =>
        sortTermCourses(
          sample,
          field: field,
          descending: desc,
        ).map((c) => c.name).toList();

    test('默认排序与单项零拷贝；按学分/性质/考核方式排序且缺失值沉底', () {
      expect(
        identical(
          sortTermCourses(sample, field: TermCourseSortField.original),
          sample,
        ),
        isTrue,
      );
      final single = <GroupedTermCourse>[sample.first];
      expect(
        identical(
          sortTermCourses(
            single,
            field: TermCourseSortField.credit,
            descending: true,
          ),
          single,
        ),
        isTrue,
      );

      expect(names(TermCourseSortField.credit, desc: true), <String>[
        '高等数学',
        '大学英语',
        '工程伦理',
        '形势与政策',
      ]);
      expect(names(TermCourseSortField.credit), <String>[
        '工程伦理',
        '大学英语',
        '高等数学',
        '形势与政策',
      ]);

      final byNature = sortTermCourses(
        sample,
        field: TermCourseSortField.courseNature,
      );
      expect(byNature.last.name, '形势与政策');
      expect(
        byNature
            .where((c) => c.courseNature == '必修')
            .map((c) => c.name)
            .toList(),
        <String>['高等数学', '大学英语'],
      );

      final byExamAsc = sortTermCourses(
        sample,
        field: TermCourseSortField.examMethod,
      );
      final byExamDesc = sortTermCourses(
        sample,
        field: TermCourseSortField.examMethod,
        descending: true,
      );
      expect(byExamAsc.map((c) => c.name).toList(), <String>[
        '高等数学',
        '大学英语',
        '工程伦理',
        '形势与政策',
      ]);
      expect(byExamDesc.map((c) => c.name).toList(), <String>[
        '工程伦理',
        '高等数学',
        '大学英语',
        '形势与政策',
      ]);
    });

    test('结构化分类器处理复合多关键词、否定词与多段合并串', () {
      final natures = <String>[
        '',
        '非必修',
        '辅修选修',
        '辅修必修',
        '集中实践教学环节',
        '通识选修',
        '通识核心选修',
        '专业选修',
        '专业核心选修',
        '专业方向限定选修',
        '创新创业实践必修',
        '通识教育必修',
        '专业必修',
        '专业核心必修',
        '必修课',
      ]..sort(compareCourseNature);
      expect(natures, <String>[
        '必修课',
        '专业核心必修',
        '专业必修',
        '通识教育必修',
        '创新创业实践必修',
        '专业方向限定选修',
        '专业核心选修',
        '专业选修',
        '通识核心选修',
        '通识选修',
        '集中实践教学环节',
        '辅修必修',
        '辅修选修',
        '非必修',
        '',
      ]);

      final exams = <String>[
        '',
        '非考试',
        '免考',
        '实践操作',
        '课程论文',
        '机试考查',
        '开卷考查',
        '不闭卷考查',
        '非闭卷考查',
        '考查',
        '上机考试',
        '开卷考试',
        '闭卷考试',
        '考查 / 考试',
        '考试',
      ]..sort(compareExamMethod);
      expect(exams, <String>[
        '考试',
        '考查 / 考试',
        '闭卷考试',
        '开卷考试',
        '上机考试',
        '考查',
        '开卷考查',
        '机试考查',
        '课程论文',
        '实践操作',
        '不闭卷考查',
        '非闭卷考查',
        '免考',
        '非考试',
        '',
      ]);
    });
  });
}

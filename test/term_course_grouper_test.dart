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
  });
}

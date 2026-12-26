/// 界面测试：其他学期课表入口、未来学期切换、无日期周课表与按课程号归类的课程清单。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qustschedule/pages/schedule_page.dart';
import 'package:qustschedule/pages/term_schedule_page.dart';
import 'package:qustschedule/widgets/app_menu.dart' show RenderMenuMorphBox;
import 'package:zf_academic/zf_academic_io.dart';

import 'support/fake_backend.dart';
import 'support/widget_test_helpers.dart';

Schedule _richSchedule(String termId) => Schedule(
  termId: termId,
  maxWeeks: 18,
  entries: const <ScheduleEntry>[
    ScheduleEntry(
      id: 'ds-1',
      name: '数据结构',
      teacher: '张老师',
      location: '崂山校区 弘毅楼B201',
      day: 1,
      startPeriod: 1,
      endPeriod: 2,
      weeks: <int>[1, 2, 3, 4],
      courseCode: 'CS201',
      courseNature: '必修',
      examMethod: '考试',
      details: <ScheduleDetail>[
        ScheduleDetail(id: 'courseCode', label: '课程号', value: 'CS201'),
        ScheduleDetail(id: 'credits', label: '学分', value: '4.0'),
      ],
    ),
    ScheduleEntry(
      id: 'ds-2',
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
      ],
    ),
    ScheduleEntry(
      id: 'ge-1',
      name: '工程伦理',
      teacher: '李老师',
      location: '崂山校区 弘毅楼A101',
      day: 4,
      startPeriod: 5,
      endPeriod: 6,
      weeks: <int>[1, 2],
      courseCode: 'GE102',
      courseNature: '选修',
      examMethod: '考查',
      details: <ScheduleDetail>[
        ScheduleDetail(id: 'credits', label: '学分', value: '1.5'),
      ],
    ),
  ],
  remarks: const <ScheduleRemark>[
    ScheduleRemark(
      practical: true,
      content: '数据结构课程设计 17-18周',
      courseName: '数据结构课程设计',
    ),
  ],
);

void main() {
  group('其他学期课表页', () {
    testWidgets('从周课表菜单进入，展示无日期周课表并支持切换未来学期与课程清单（按课程号归类+考核方式）', (tester) async {
      final futureEmptySchedule = const Schedule(
        termId: '2025-2026-2',
        maxWeeks: 18,
        entries: <ScheduleEntry>[],
      );
      final backend = FakeBackend(
        fetchBehavior: (call, termId) async {
          if (termId == '2025-2026-2') return futureEmptySchedule;
          return _richSchedule(termId ?? '2025-2026-1');
        },
      );
      final model = buildModel(backend: backend);
      addTearDown(model.dispose);

      model.hydrateForTest(
        schedule: _richSchedule('2025-2026-1'),
        studentId: '2412345678',
        terms: const Terms(
          currentId: '2025-2026-1',
          items: <Term>[
            Term(
              id: '2025-2026-1',
              name: '2025-2026 第1学期',
              year: 2025,
              semester: 1,
            ),
            Term(
              id: '2024-2025-2',
              name: '2024-2025 第2学期',
              year: 2024,
              semester: 2,
            ),
          ],
        ),
        week: 1,
      );

      await tester.pumpWidget(wrap(SchedulePage(model: model)));
      await tester.pumpAndSettle();

      // 1. 通过周课表右上角三点菜单进入「其他学期课表」
      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await tester.pumpAndSettle();
      expect(find.text('其他学期课表'), findsOneWidget);
      await tester.tap(find.text('其他学期课表').hitTestable());
      await tester.pumpAndSettle();

      expect(find.byType(TermSchedulePage), findsOneWidget);

      // 2. 周课表视图：周次条在左、课表/课程切换在右；无任何日期或「今」按钮
      expect(find.text('第 1 周'), findsOneWidget);
      expect(find.text('周一'), findsOneWidget);
      expect(find.text('今'), findsNothing);
      expect(find.text('校准周次'), findsNothing);
      expect(find.textContaining('数据结构'), findsWidgets);
      final weekPickerRect = tester.getRect(
        find.byKey(const ValueKey<String>('term-week-picker-button')),
      );
      final coursesSwitchRect = tester.getRect(find.text('课程'));
      expect(weekPickerRect.left, lessThan(coursesSwitchRect.left));

      // 点开课程块只读详情应显示考核方式与课程性质（无编辑/隐藏按钮）
      await tester.tap(find.textContaining('数据结构').first);
      await tester.pumpAndSettle();
      expect(find.text('考核方式'), findsOneWidget);
      expect(find.text('考试'), findsWidgets);
      expect(find.text('编辑'), findsNothing);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      // 3. 切换到「课程」视图：按课程号归类（数据结构 2 段合并为 1 门）+ 精简卡片不摊开具体时段
      await tester.tap(find.text('课程'));
      await tester.pumpAndSettle();

      expect(find.text('学期课程'), findsOneWidget);
      expect(find.textContaining('按课程号归类'), findsNothing);
      expect(find.text('共 2 门 · 5.5 学分'), findsNothing);
      expect(find.text('课程号 CS201 · 4.0 学分 · 必修'), findsOneWidget);
      expect(find.text('课程号 GE102 · 1.5 学分 · 选修'), findsOneWidget);
      expect(find.text('2段'), findsOneWidget);
      expect(find.textContaining('周一 第 1-2 节'), findsNothing);
      expect(find.text('考试'), findsWidgets);
      expect(find.text('考查'), findsWidgets);
      expect(find.textContaining('考核分布'), findsNothing);

      // 按考核方式筛选：仅看「考查」
      await tester.tap(find.text('考查 1'));
      await tester.pumpAndSettle();
      expect(find.text('工程伦理'), findsOneWidget);
      expect(find.text('课程号 CS201 · 4.0 学分 · 必修'), findsNothing);

      // 恢复全部并点击课程卡查看归类完整详情
      await tester.tap(find.text('全部 2'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('课程号 CS201 · 4.0 学分 · 必修'));
      await tester.pumpAndSettle();
      expect(find.text('上课安排（共 2 段）'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      // 4. 打开顶部学期选择器：可见未来学期（带「未来」徽章）并切换至未来空课表
      await tester.tap(
        find.byKey(const ValueKey<String>('term-schedule-selector')),
      );
      await tester.pumpAndSettle();
      expect(find.text('当前'), findsOneWidget);
      expect(find.text('未来'), findsWidgets);
      expect(find.text('2025-2026-2'), findsOneWidget);
      expect(find.text('2026-2027-1'), findsOneWidget);

      await tester.tap(find.text('2025-2026-2').hitTestable());
      await tester.pumpAndSettle();
      expect(find.text('该学期课表暂未公布'), findsOneWidget);
      // 主周课表完全未被污染
      expect(model.scheduleState.termId, '2025-2026-1');
    });

    testWidgets('性能与重建隔离：首帧 0 归类无空态闪屏、翻周与切筛选 0 顶栏重建、无 IntrinsicHeight', (
      tester,
    ) async {
      final model = buildModel();
      addTearDown(model.dispose);
      model.hydrateForTest(
        schedule: _richSchedule('2025-2026-1'),
        studentId: '2412345678',
        terms: const Terms(
          currentId: '2025-2026-1',
          items: <Term>[
            Term(
              id: '2025-2026-1',
              name: '2025-2026 第1学期',
              year: 2025,
              semester: 1,
            ),
          ],
        ),
        week: 1,
      );

      var appBarBuilds = 0;
      await tester.pumpWidget(
        wrap(
          TermSchedulePage(
            model: model,
            onAppBarBuiltForTest: () => appBarBuilds++,
          ),
        ),
      );
      // 第 0 帧即呈现课表，无空态闪屏，且尚未切入「课程」视图时 0 次归类计算。
      expect(find.textContaining('数据结构'), findsWidgets);
      expect(find.text('请选择要查看的学期'), findsNothing);
      expect(model.termSchedule.debugCourseSummaryComputes, 0);
      await tester.pumpAndSettle();

      final baselineAppBarBuilds = appBarBuilds;

      // 翻周：不触发顶栏重建，也不触发课程归类。
      await tester.tap(find.byTooltip('下一周'));
      await tester.pumpAndSettle();
      expect(find.text('第 2 周'), findsOneWidget);
      expect(appBarBuilds, baselineAppBarBuilds);
      expect(model.termSchedule.debugCourseSummaryComputes, 0);

      // 外观开关变化：仅周课表网格订阅，顶栏 0 重建。
      await model.prefs.setShowTeacher(false);
      await tester.pump();
      expect(appBarBuilds, baselineAppBarBuilds);

      // 首次切入「课程」视图：按需执行 1 次归类，顶栏 0 重建，卡片零 IntrinsicHeight。
      await tester.tap(find.text('课程'));
      // 动画中途两视图均在舞台上执行水平滑移。
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.text('周一'), findsOneWidget);
      expect(find.text('学期课程'), findsOneWidget);
      expect(find.textContaining('按课程号归类'), findsNothing);
      expect(find.text('共 2 门 · 5.5 学分'), findsNothing);
      expect(find.text('课程号 CS201 · 4.0 学分 · 必修'), findsOneWidget);
      await tester.pumpAndSettle();
      // 动画收敛后非当前页（周课表）恢复 Offstage 隔离。
      expect(find.text('周一'), findsNothing);
      expect(model.termSchedule.debugCourseSummaryComputes, 1);
      expect(appBarBuilds, baselineAppBarBuilds);
      expect(find.byType(IntrinsicHeight), findsNothing);

      // 切换考核方式筛选胶囊：仅局部刷新列表，顶栏 0 重建、不重算归类。
      await tester.tap(find.text('考查 1'));
      await tester.pumpAndSettle();
      expect(appBarBuilds, baselineAppBarBuilds);
      expect(model.termSchedule.debugCourseSummaryComputes, 1);

      // 切回「课表」视图：动画收敛后课程清单恢复 Offstage，顶栏 0 重建、不重算归类。
      await tester.tap(find.text('课表'));
      await tester.pumpAndSettle();
      expect(find.text('周一'), findsOneWidget);
      expect(find.text('课程号 GE102 · 1.5 学分 · 选修'), findsNothing);
      expect(appBarBuilds, baselineAppBarBuilds);
      expect(model.termSchedule.debugCourseSummaryComputes, 1);

      // 向右拖动胶囊滑块：跟手切入「课程」视图，顶栏 0 重建、不重算归类。
      final switchFinder = find.byKey(
        const ValueKey<String>('term-view-mode-switch'),
      );
      await tester.drag(switchFinder, const Offset(80, 0));
      await tester.pumpAndSettle();
      expect(find.text('课程号 GE102 · 1.5 学分 · 选修'), findsOneWidget);
      expect(find.text('周一'), findsNothing);
      expect(appBarBuilds, baselineAppBarBuilds);
      expect(model.termSchedule.debugCourseSummaryComputes, 1);

      // 在「课程」页主体向右滑动：跟手拖回「课表」视图，收敛后课程清单恢复 Offstage。
      await tester.drag(
        find.text('课程号 GE102 · 1.5 学分 · 选修'),
        const Offset(260, 0),
      );
      await tester.pumpAndSettle();
      expect(find.text('周一'), findsOneWidget);
      expect(find.text('课程号 GE102 · 1.5 学分 · 选修'), findsNothing);
      expect(appBarBuilds, baselineAppBarBuilds);
      expect(model.termSchedule.debugCourseSummaryComputes, 1);
    });

    testWidgets('交互细节回归：滑块跟手绝对定位、周次条随页滑走/滑回、窄屏周次菜单居中对齐、详情行基线对齐', (
      tester,
    ) async {
      // 360dp 窄屏触发周次条 FittedBox 等比缩放，验证展开菜单精确对齐按钮视觉中心。
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final model = buildModel();
      addTearDown(model.dispose);
      model.hydrateForTest(
        schedule: _richSchedule('2025-2026-1'),
        studentId: '2412345678',
        terms: const Terms(
          currentId: '2025-2026-1',
          items: <Term>[
            Term(
              id: '2025-2026-1',
              name: '2025-2026 第1学期',
              year: 2025,
              semester: 1,
            ),
          ],
        ),
        week: 1,
      );

      await tester.pumpWidget(wrap(TermSchedulePage(model: model)));
      await tester.pumpAndSettle();

      // 1. 窄屏 FittedBox 缩放下，周次选择器展开菜单应以缩放后视觉按钮中心水平对齐。
      final weekBtnFinder = find.byKey(
        const ValueKey<String>('term-week-picker-button'),
      );
      final weekBtnRect = tester.getRect(weekBtnFinder);
      await tester.tap(weekBtnFinder);
      await tester.pumpAndSettle();

      final morphRender = tester.allRenderObjects
          .whereType<RenderMenuMorphBox>()
          .first;
      final menuRect =
          morphRender.localToGlobal(Offset.zero) & morphRender.size;
      expect((menuRect.center.dx - weekBtnRect.center.dx).abs(), lessThan(2.0));
      await tester.tapAt(const Offset(350, 790));
      await tester.pumpAndSettle();

      // 2. 胶囊滑块按手指绝对位置跟手移动，且周次条在拖动过程中相对下方周课表严格静止。
      final switchFinder = find.byKey(
        const ValueKey<String>('term-view-mode-switch'),
      );
      final switchRect = tester.getRect(switchFinder);
      final initialWeekLeft = tester.getRect(weekBtnFinder).left;
      final initialGridLeft = tester.getRect(find.text('周一')).left;

      final drag = await tester.startGesture(
        Offset(switchRect.left + switchRect.width * 0.25, switchRect.center.dy),
      );
      await tester.pump();
      // 拖至胶囊中线处：周次条与下方周课表横向位移应完全一致（相对静止）。
      await drag.moveTo(Offset(switchRect.center.dx, switchRect.center.dy));
      await tester.pump();
      final midWeekDelta = tester.getRect(weekBtnFinder).left - initialWeekLeft;
      final midGridDelta =
          tester.getRect(find.text('周一')).left - initialGridLeft;
      expect(midWeekDelta, lessThan(-100.0));
      expect((midWeekDelta - midGridDelta).abs(), lessThan(0.5));

      // 拖到右段（> 0.5）松手：切入课程页且周次条进入 Offstage。
      await drag.moveTo(
        Offset(switchRect.left + switchRect.width * 0.85, switchRect.center.dy),
      );
      await tester.pump();
      await drag.up();
      await tester.pumpAndSettle();
      expect(find.text('课程号 GE102 · 1.5 学分 · 选修'), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('term-week-picker-button')),
        findsNothing,
      );

      // 反向拖至左侧（< 0.5）松手：周次条在拖动途中即滑回并最终复位。
      final dragBack = await tester.startGesture(
        Offset(switchRect.left + switchRect.width * 0.75, switchRect.center.dy),
      );
      await tester.pump();
      await dragBack.moveTo(Offset(switchRect.center.dx, switchRect.center.dy));
      await tester.pump();
      expect(weekBtnFinder, findsOneWidget);
      expect(tester.getRect(weekBtnFinder).left, lessThan(initialWeekLeft));
      await dragBack.moveTo(
        Offset(switchRect.left + switchRect.width * 0.15, switchRect.center.dy),
      );
      await tester.pump();
      await dragBack.up();
      await tester.pumpAndSettle();
      expect(tester.getRect(weekBtnFinder).left, closeTo(initialWeekLeft, 1.0));

      // 3. 课程详情抽屉字段行采用基线对齐（消除 bodySmall 与 bodyMedium 顶对齐错位）。
      await tester.tap(find.textContaining('数据结构').first);
      await tester.pumpAndSettle();
      final detailRow = tester.widget<Row>(
        find.ancestor(of: find.text('考核方式'), matching: find.byType(Row)).first,
      );
      expect(detailRow.crossAxisAlignment, CrossAxisAlignment.baseline);
      expect(detailRow.textBaseline, TextBaseline.alphabetic);
    });

    testWidgets('课程清单支持多字段排序、一键翻转方向、与筛选协作及同考核方式兜底，且顶栏/归类 0 重建', (tester) async {
      ScheduleEntry course(
        String code,
        String name,
        String credits, {
        String exam = '考试',
        String nature = '必修',
        List<int> weeks = const <int>[1, 2],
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
        details: <ScheduleDetail>[
          ScheduleDetail(id: 'credits', label: '学分', value: credits),
        ],
      );

      Future<int Function()> openCourses(
        List<ScheduleEntry> entries, {
        VoidCallback? onAppBarBuilt,
      }) async {
        final model = buildModel();
        addTearDown(model.dispose);
        model.hydrateForTest(
          schedule: Schedule(
            termId: '2025-2026-1',
            maxWeeks: 18,
            entries: entries,
          ),
          studentId: '2412345678',
          terms: const Terms(
            currentId: '2025-2026-1',
            items: <Term>[
              Term(
                id: '2025-2026-1',
                name: '2025-2026 第1学期',
                year: 2025,
                semester: 1,
              ),
            ],
          ),
          week: 1,
        );
        await tester.pumpWidget(
          wrap(
            TermSchedulePage(model: model, onAppBarBuiltForTest: onAppBarBuilt),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('课程'));
        await tester.pumpAndSettle();
        return () => model.termSchedule.debugCourseSummaryComputes;
      }

      final fieldBtn = find.byKey(const Key('term-course-sort-field-button'));
      final dirBtn = find.byKey(const Key('term-course-sort-direction-button'));

      // 1. 单门课程隐藏排序按钮
      await openCourses(<ScheduleEntry>[course('A1', '单门课程', '2.0')]);
      expect(fieldBtn, findsNothing);

      // 2. 同考核方式（无筛选胶囊）展示「课程列表」+ 排序按钮
      await openCourses(<ScheduleEntry>[
        course('A1', '大学英语', '2.0'),
        course('B2', '高等数学', '5.0'),
      ]);
      expect(find.text('课程列表'), findsOneWidget);
      expect(fieldBtn, findsOneWidget);

      // 3. 多考核方式：排序切换、方向翻转、菜单再点翻转、筛选协作与 0 重建（且筛选胶囊不跳行）
      var appBarBuilds = 0;
      final summaryComputes = await openCourses(<ScheduleEntry>[
        course('A1', '大学英语', '2.0'),
        course('B2', '高等数学', '5.0'),
        course('C3', '工程伦理', '1.5', exam: '考查', nature: '选修'),
      ], onAppBarBuilt: () => appBarBuilds++);
      final baseline = appBarBuilds;
      final filterPillRectBefore = tester.getRect(find.text('考查 1'));
      expect(fieldBtn, findsOneWidget);
      expect(dirBtn, findsNothing);

      await tester.tap(fieldBtn);
      await tester.pumpAndSettle();
      await tester.tap(find.text('学分'));
      await tester.pumpAndSettle();
      expect(dirBtn, findsOneWidget);
      expect(tester.getRect(find.text('考查 1')), filterPillRectBefore);
      expect(
        tester.getTopLeft(find.text('高等数学')).dy,
        lessThan(tester.getTopLeft(find.text('大学英语')).dy),
      );

      await tester.tap(dirBtn);
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.text('工程伦理')).dy,
        lessThan(tester.getTopLeft(find.text('高等数学')).dy),
      );

      // 菜单内再点当前字段翻转回降序，并与「考试 2」筛选协作
      await tester.tap(fieldBtn);
      await tester.pumpAndSettle();
      await tester.tap(find.text('学分').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('考试 2'));
      await tester.pumpAndSettle();
      expect(find.text('工程伦理'), findsNothing);
      expect(
        tester.getTopLeft(find.text('高等数学')).dy,
        lessThan(tester.getTopLeft(find.text('大学英语')).dy),
      );

      await tester.tap(find.text('全部 3'));
      await tester.pumpAndSettle();
      await tester.tap(fieldBtn);
      await tester.pumpAndSettle();
      await tester.tap(find.text('默认排序'));
      await tester.pumpAndSettle();
      expect(dirBtn, findsNothing);
      expect(
        tester.getTopLeft(find.text('大学英语')).dy,
        lessThan(tester.getTopLeft(find.text('高等数学')).dy),
      );
      expect(appBarBuilds, baseline);
      expect(summaryComputes(), 1);
    });
  });
}

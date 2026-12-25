/// 界面测试：周视图课表网格、WeekPager 翻页、课程块预排版、气泡提示与「今」按钮。
library;

import 'dart:async';
import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph, SemanticsAction;
import 'package:flutter_test/flutter_test.dart';
import 'package:qustschedule/main.dart' show pageForStatus;
import 'package:qustschedule/pages/home_shell.dart';
import 'package:qustschedule/pages/login_page.dart';
import 'package:qustschedule/pages/schedule_page.dart';
import 'package:qustschedule/src/academic_cache.dart';
import 'package:qustschedule/src/app_model.dart';
import 'package:qustschedule/src/preferences_repository.dart';
import 'package:qustschedule/src/schedule_cache.dart';
import 'package:qustschedule/src/schedule_engine/schedule_overlay.dart';
import 'package:qustschedule/src/schedule_service.dart';
import 'package:qustschedule/src/term_calendar.dart';
import 'package:qustschedule/widgets/course_detail_sheet.dart'
    show resolveOfficialBase;
import 'package:qustschedule/widgets/course_editor_sheet.dart';
import 'package:qustschedule/widgets/course_tile.dart';
import 'package:qustschedule/widgets/floating_dock.dart';
import 'package:qustschedule/widgets/overlap_and_conflict_sheets.dart';
import 'package:qustschedule/widgets/schedule_grid_shared.dart'
    show ScheduleFlybyProxy, ScheduleGridPainter;
import 'package:qustschedule/widgets/semester_calendar_picker.dart';
import 'package:qustschedule/widgets/tactile_button.dart';
import 'package:qustschedule/widgets/week_pager.dart'
    show WeekPager, WeekPagerController;
import 'package:zf_academic/zf_academic_io.dart';

import 'support/fake_backend.dart';
import 'support/widget_test_helpers.dart';

void main() {
  group('周视图课表页', () {
    testWidgets('按周过滤课程、顶栏一行排布与日期范围实时切换、空周给出空态与校准入口', (tester) async {
      Future<void> pumpWeek(int week, {DateTime? termStart}) async {
        final model = buildModel();
        model.hydrateForTest(
          schedule: sparseSchedule(),
          week: week,
          termStart: termStart,
        );
        // 先卸载上一张课表，避免复用旧 State（翻页控制器的初始页）。
        await tester.pumpWidget(const SizedBox());
        await tester.pumpWidget(wrap(SchedulePage(model: model)));
      }

      await pumpWeek(1, termStart: DateTime(2026, 3, 2));
      expect(find.text('期初课'), findsOneWidget);
      expect(find.text('期末课'), findsNothing, reason: '第 1 周不上期末课');
      expect(find.text('第 1 周'), findsOneWidget);
      expect(find.text(' / 共 16 周'), findsOneWidget);
      expect(find.text('3/2 – 3/8'), findsOneWidget);
      expect(find.textContaining('的课表'), findsNothing);
      expect(find.text('我的课表'), findsNothing);

      final weekCenter = tester.getCenter(find.text('第 1 周'));
      final refresh = tester.getCenter(find.byIcon(Icons.refresh_rounded));
      final more = tester.getCenter(find.byIcon(Icons.more_horiz_rounded));
      expect((weekCenter.dy - refresh.dy).abs(), lessThan(12));
      expect((refresh.dy - more.dy).abs(), lessThan(2));
      expect(weekCenter.dx, lessThan(refresh.dx));

      final previous = tester.widget<IconButton>(
        find.widgetWithIcon(IconButton, Icons.chevron_left_rounded),
      );
      expect(previous.onPressed, isNull, reason: '第 1 周上一周按钮禁用');

      // 滑动翻到第 2 周：顶栏周次与日期范围同步更新
      await tester.fling(find.byType(WeekPager), const Offset(-400, 0), 1000);
      await tester.pumpAndSettle();
      expect(find.text('第 2 周'), findsOneWidget);
      expect(find.text('3/9 – 3/15'), findsOneWidget);

      await pumpWeek(16);
      expect(find.text('期末课'), findsOneWidget);
      expect(find.text('期初课'), findsNothing);
      expect(find.text('第 16 周'), findsOneWidget);

      await pumpWeek(8);
      expect(find.text('第 8 周没有课'), findsOneWidget);
      expect(find.widgetWithText(TactileActionButton, '校准周次'), findsOneWidget);
    });

    testWidgets('调课冲突与课表时间冲突：表头冲突标记、详情弹窗与卡片冲突打点', (tester) async {
      final rescheduleModel = buildModel();
      rescheduleModel.hydrateForTest(
        schedule: const Schedule(
          termId: '2026-2027-1',
          maxWeeks: 16,
          entries: <ScheduleEntry>[
            ScheduleEntry(
              id: 'a',
              name: '高等数学',
              day: 1,
              startPeriod: 1,
              endPeriod: 2,
              weeks: <int>[1],
            ),
            ScheduleEntry(
              id: 'b',
              name: '大学英语',
              day: 3,
              startPeriod: 1,
              endPeriod: 2,
              weeks: <int>[1],
            ),
          ],
        ),
        week: 1,
        termStart: DateTime(2026, 3, 2), // 周一
      );
      await rescheduleModel.scheduleOverlay.addDayOverride(
        mode: DayOverrideMode.moveDate,
        startDateIso: '2026-03-02',
        targetDateIso: '2026-03-04',
      );
      await tester.pumpWidget(wrap(SchedulePage(model: rescheduleModel)));
      await tester.pump();

      // 整天调课后与目标日原有课程共存并走统一叠卡（调入课默认置顶，+1 徽标，表头显示「调」）
      expect(find.text('高等数学'), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('course-overlap-badge')),
        findsOneWidget,
      );
      expect(find.text('+1'), findsOneWidget);
      expect(find.text('调'), findsWidgets);

      // 点击叠卡弹出 OverlapClusterSheet，列出全部重叠课程并支持置顶切换
      await tester.tap(find.byType(CourseBlock));
      await tester.pumpAndSettle();
      expect(find.text('共 2 门重叠'), findsOneWidget);
      expect(find.text('大学英语'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      final timeConflictModel = buildModel();
      timeConflictModel.hydrateForTest(
        schedule: const Schedule(
          termId: '2026-2027-1',
          maxWeeks: 16,
          entries: <ScheduleEntry>[
            ScheduleEntry(
              id: 'a',
              name: '高等数学',
              teacher: '张三',
              location: '第一教室',
              day: 3,
              startPeriod: 1,
              endPeriod: 2,
              weeks: <int>[1],
            ),
            ScheduleEntry(
              id: 'b',
              name: '线性代数',
              teacher: '李四',
              location: '第二教室',
              day: 3,
              startPeriod: 2,
              endPeriod: 3,
              weeks: <int>[1],
            ),
          ],
        ),
        week: 1,
      );
      await tester.pumpWidget(wrap(SchedulePage(model: timeConflictModel)));

      // 交错重叠 1-2 与 2-3：顶层卡带 +1 徽标，底层被部分遮挡的课以真实 CourseBlock 露出余下节次
      expect(find.byType(CourseBlock), findsNWidgets(2));
      expect(
        find.byKey(const ValueKey<String>('course-overlap-badge')),
        findsOneWidget,
      );
      expect(find.text('+1'), findsOneWidget);
      expect(find.text('高等数学'), findsOneWidget);
      expect(find.text('线性代数'), findsOneWidget);

      // 直接点击露出的底层课：打开该课自身详情（带「置顶显示」按钮），而非误弹重叠选择器
      final lowerBlock = find.byType(CourseBlock).first;
      final upperBlock = find.byType(CourseBlock).last;
      await tester.tap(lowerBlock);
      await tester.pumpAndSettle();
      expect(find.text('共 2 门重叠'), findsNothing);
      expect(find.text('置顶显示'), findsOneWidget);
      await tester.tap(find.text('置顶显示'));
      await tester.pumpAndSettle();

      // 点击带 +1 的顶层叠卡：弹出重叠选择器并支持置顶切换
      await tester.tap(upperBlock);
      await tester.pumpAndSettle();
      expect(find.text('共 2 门重叠'), findsOneWidget);
      expect(find.text('置顶'), findsOneWidget);
      await tester.tap(find.text('置顶'));
      await tester.pumpAndSettle();

      // 链式三课场景：C(1-2)、B(2-5)、A(3-5)
      await tester.pumpWidget(const SizedBox());
      final chainModel = buildModel();
      chainModel.hydrateForTest(
        schedule: const Schedule(
          termId: '2026-2027-1',
          maxWeeks: 16,
          entries: <ScheduleEntry>[
            ScheduleEntry(
              id: 'c',
              name: '大学物理',
              teacher: '王五',
              location: '物理楼',
              day: 4,
              startPeriod: 1,
              endPeriod: 2,
              weeks: <int>[1],
            ),
            ScheduleEntry(
              id: 'b',
              name: '数据结构',
              teacher: '赵六',
              location: '信控楼',
              day: 4,
              startPeriod: 2,
              endPeriod: 5,
              weeks: <int>[1],
            ),
            ScheduleEntry(
              id: 'a',
              name: '操作系统',
              teacher: '钱七',
              location: '软件楼',
              day: 4,
              startPeriod: 3,
              endPeriod: 5,
              weeks: <int>[1],
            ),
          ],
        ),
        week: 1,
      );
      final chainWeek = chainModel.scheduleState.resolvedWeekFor(1);
      final chainCluster = chainWeek.clustersByDay[4]!.single;
      final itemA = chainCluster.items.firstWhere((e) => e.name == '操作系统');
      final itemB = chainCluster.items.firstWhere((e) => e.name == '数据结构');

      // 置顶 A(3-5) 时：未与 A 重叠的 C(1-2) 保持完整可见，A 与 C 各自显示 +1（对应底下的 B）
      await chainModel.scheduleOverlay.pinClusterInstance(
        chainCluster.clusterKey,
        itemA.instanceId,
      );
      await tester.pumpWidget(wrap(SchedulePage(model: chainModel)));
      expect(find.byType(CourseBlock), findsNWidgets(2));
      expect(find.text('操作系统'), findsOneWidget);
      expect(find.text('大学物理'), findsOneWidget);
      expect(find.text('+1'), findsNWidgets(2));

      // 置顶 B(2-5) 时：B 显示 +2（盖住 C 与 A），C 在第 1 节露出真实卡片且点击直达详情
      await chainModel.scheduleOverlay.pinClusterInstance(
        chainCluster.clusterKey,
        itemB.instanceId,
      );
      await tester.pumpAndSettle();
      expect(find.text('数据结构'), findsOneWidget);
      expect(find.text('+2'), findsOneWidget);
      expect(find.text('大学物理'), findsOneWidget);
      await tester.tap(find.text('大学物理'));
      await tester.pumpAndSettle();
      expect(find.text('置顶显示'), findsOneWidget);
    });

    testWidgets('卡片高度固定且内容垂直居中，课表备注跟随开关显示与隐藏', (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final model = buildModel();
      model.hydrateForTest(
        schedule: const Schedule(
          termId: '2026-2027-1',
          maxWeeks: 16,
          entries: <ScheduleEntry>[
            ScheduleEntry(
              id: 'a',
              name: '传感器与检测技术',
              teacher: '陈丽敏',
              location: '高密校区 高密线上教室4',
              day: 1,
              startPeriod: 1,
              endPeriod: 1,
              weeks: <int>[1],
            ),
          ],
          remarks: <ScheduleRemark>[
            ScheduleRemark(
              practical: true,
              content: '生产实习',
              courseName: '金工实习',
            ),
            ScheduleRemark(practical: false, content: '线上自主学习'),
          ],
        ),
        week: 1,
        termStart: DateTime(2026, 3, 2),
      );
      await tester.pumpWidget(wrap(SchedulePage(model: model)));

      final card = tester.getRect(find.byType(CourseBlock));
      expect(card.height, closeTo(56, 1), reason: '高度固定为一格');

      final title = find.descendant(
        of: find.byType(CourseBlock),
        matching: find.text('传感器与检测技术'),
      );
      final location = find.descendant(
        of: find.byType(CourseBlock),
        matching: find.text('高密线上教室4'),
      );
      final contentMid =
          (tester.getTopLeft(title).dy + tester.getBottomLeft(location).dy) / 2;
      expect(contentMid, closeTo(card.center.dy, 4), reason: '内容垂直居中');

      expect(find.text('备注'), findsNothing);
      expect(find.text('生产实习'), findsNothing);

      await model.prefs.setShowScheduleRemarks(true);
      await tester.pumpAndSettle();
      expect(find.text('备注'), findsOneWidget);
      expect(find.text('实践课程'), findsOneWidget);
      expect(find.text('其他课程'), findsOneWidget);
      expect(find.text('生产实习'), findsOneWidget);
      expect(find.text('线上自主学习'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(SingleChildScrollView),
          matching: find.text('备注'),
        ),
        findsOneWidget,
      );

      await model.prefs.setShowScheduleRemarks(false);
      await tester.pumpAndSettle();
      expect(find.text('备注'), findsNothing);
      expect(find.text('生产实习'), findsNothing);
    });

    testWidgets('加载中与出错都走状态弹窗，课表页不被整屏转圈或错误页替换', (tester) async {
      final loadingModel = buildModel();
      loadingModel.setStatusForTest(AppStatus.loading);
      await tester.pumpWidget(wrap(HomeShell(model: loadingModel)));
      await tester.pump();

      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text('获取中...'), findsOneWidget);
      expect(find.byType(SchedulePage), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      final model = buildModel();
      model.hydrateForTest(schedule: sparseSchedule(), week: 1);
      model.setStatusForTest(
        AppStatus.failed,
        message: '网络不稳定或教务系统暂时无响应，请稍后重试。',
        code: 'NETWORK_RETRYABLE',
      );
      await tester.pumpWidget(wrap(HomeShell(model: model)));
      await tester.pumpAndSettle();

      expect(find.text('网络不稳定或教务系统暂时无响应，请稍后重试。'), findsOneWidget);
      expect(find.widgetWithText(TactileActionButton, '重试'), findsOneWidget);
      expect(find.widgetWithText(TactileActionButton, '关闭'), findsOneWidget);
      expect(find.text('期初课'), findsOneWidget, reason: '课表还在，没被错误页顶掉');
    });

    testWidgets('切校断网失败弹窗点击「重试」：立刻切到加载转圈，恢复网络后成功切换并提示已更新', (tester) async {
      const targetUrl = 'https://jw-target.example.edu.cn/jwglxt';
      final backend = FakeBackend();
      final model = buildModel(backend: backend);
      addTearDown(model.dispose);

      await model.signIn('20240001', 'pw');
      expect(model.status, AppStatus.ready);

      var online = false;
      final loginGate = Completer<void>();
      backend.loginBehavior = (call, creds) async {
        if (!online) {
          throw const AcademicError(ErrorCode.networkRetryable, '网络不可达');
        }
        await loginGate.future;
        backend.cookies = snapshotOf(targetUrl, value: 'retry-ok');
        return const AuthenticatedState(
          studentId: '20240001',
          studentName: '测试学生',
        );
      };

      await model.changeSchool(targetUrl);
      expect(model.status, AppStatus.failed);

      await tester.pumpWidget(wrap(HomeShell(model: model)));
      await tester.pumpAndSettle();

      expect(find.textContaining('切换失败'), findsOneWidget);
      final retryButton = find.widgetWithText(TactileActionButton, '重试');
      expect(retryButton, findsOneWidget);

      // 恢复网络并点击「重试」，应立刻离开红框进入加载转圈态
      online = true;
      await tester.tap(retryButton);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(model.status, AppStatus.loading);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      // 完成登录与课表拉取：切到目标教务，错误弹窗消失并短暂展示「已更新」
      loginGate.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      expect(model.status, AppStatus.ready);
      expect(model.session.schoolBaseUrl, targetUrl);
      expect(find.textContaining('切换失败'), findsNothing);
      expect(find.text('已更新'), findsOneWidget);

      // 推进 1.5s 定时器让「已更新」自动消失，避免测试退出时残留 pending timer
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
    });

    testWidgets('有离线课表且触发熔断/会话失效时留在 HomeShell 展示「重新登录」弹窗，点击后才跳登录页', (
      tester,
    ) async {
      final model = buildModel();
      addTearDown(model.dispose);
      model.hydrateForTest(schedule: sparseSchedule(), week: 1);
      model.setStatusForTest(
        AppStatus.failed,
        message: '自动登录已暂停（多次失败或密码已变更），请重新登录。',
        code: 'SESSION_EXPIRED',
      );

      await tester.pumpWidget(
        wrap(
          ListenableBuilder(
            listenable: model.routeNotifier,
            builder: (context, _) => pageForStatus(model),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(HomeShell), findsOneWidget, reason: '有离线课表时不强踢回登录页');
      expect(find.text('期初课'), findsOneWidget);
      expect(find.text('自动登录已暂停（多次失败或密码已变更），请重新登录。'), findsOneWidget);
      final reloginBtn = find.widgetWithText(TactileActionButton, '重新登录');
      expect(reloginBtn, findsOneWidget);

      await tester.tap(reloginBtn);
      await tester.pumpAndSettle();
      expect(model.status, AppStatus.needLogin);
      expect(find.byType(LoginPage), findsOneWidget);
    });
  });

  group('课表翻页（一次滑动一页）', () {
    WeekPagerController pagerController(WidgetTester tester) =>
        tester.widget<WeekPager>(find.byType(WeekPager)).controller;

    double pagerPage(WidgetTester tester) => pagerController(tester).page!;

    Schedule weeklySchedule() => const Schedule(
      termId: '2026-2027-1',
      maxWeeks: 5,
      entries: <ScheduleEntry>[
        ScheduleEntry(
          id: 'w1',
          name: '第一周课',
          day: 1,
          startPeriod: 1,
          endPeriod: 2,
          weeks: <int>[1],
        ),
        ScheduleEntry(
          id: 'w2',
          name: '第二周课',
          day: 2,
          startPeriod: 3,
          endPeriod: 4,
          weeks: <int>[2],
        ),
        ScheduleEntry(
          id: 'w3',
          name: '第三周课',
          day: 4,
          startPeriod: 5,
          endPeriod: 6,
          weeks: <int>[3],
        ),
      ],
    );

    Future<void> pumpPhone(WidgetTester tester, AppModel model) async {
      tester.view.physicalSize = const Size(400, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      model.hydrateForTest(schedule: weeklySchedule(), week: 1);
      await tester.pumpWidget(wrap(SchedulePage(model: model)));
      await tester.pumpAndSettle();
      expect(pagerPage(tester), 0);
    }

    testWidgets('快速横扫只翻一页、连滑两下各翻一页且落页弹簧在 ~300ms 内停稳', (tester) async {
      final model = buildModel();
      await pumpPhone(tester, model);

      await tester.fling(find.byType(WeekPager), const Offset(-450, 0), 1200);

      var frames = 0;
      var last = -1.0;
      while (frames < 80) {
        await tester.pump(const Duration(milliseconds: 16));
        frames++;
        final cur = pagerPage(tester);
        if ((cur - last).abs() < 1e-4 && !pagerController(tester).isMoving) {
          break;
        }
        last = cur;
      }
      await tester.pumpAndSettle();

      expect(frames, lessThan(24), reason: '落页弹簧调快过');
      expect(pagerPage(tester), 1, reason: '一次滑动只走一页');
      expect(model.scheduleState.week, 2);
      expect(find.text('第 2 周'), findsOneWidget);

      await tester.fling(find.byType(WeekPager), const Offset(450, 0), 1200);
      await tester.pumpAndSettle();
      expect(pagerPage(tester), 0);
      expect(model.scheduleState.week, 1);

      // 连着滑两下，每下各翻一页
      await tester.fling(find.byType(WeekPager), const Offset(-260, 0), 1200);
      await tester.pump(const Duration(milliseconds: 40));
      await tester.fling(find.byType(WeekPager), const Offset(-260, 0), 1200);
      await tester.pumpAndSettle();

      expect(pagerPage(tester), 2, reason: '两下 = 两页');
      expect(model.scheduleState.week, 3);
    });

    testWidgets('缓慢拖动起拖无死区、三分之一阈值翻页、途中只更新顶栏与空态周次且停稳再写状态', (tester) async {
      final model = buildModel();
      await pumpPhone(tester, model);

      // 1. 起拖无死区 + 慢拖不到三分之一回原页
      var gesture = await tester.startGesture(
        tester.getCenter(find.byType(WeekPager)),
        pointer: 6,
      );
      await gesture.moveBy(const Offset(-40, 0));
      await tester.pump();
      expect(pagerPage(tester), greaterThan(0.07));

      await gesture.moveBy(const Offset(-60, 0)); // 共 100px = 0.25 页
      await tester.pump(const Duration(milliseconds: 100));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(pagerPage(tester), 0);
      expect(model.scheduleState.week, 1);

      // 2. 过三分之一翻页，且途中只更新顶栏、停稳再写 model.scheduleState.week
      gesture = await tester.startGesture(
        tester.getCenter(find.byType(WeekPager)),
        pointer: 12,
      );
      for (var i = 0; i < 5; i++) {
        await gesture.moveBy(const Offset(-50, 0)); // 共 250px > 0.5 页
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(pagerPage(tester), greaterThan(0.5));
      expect(find.text('第 2 周'), findsOneWidget, reason: '顶栏跟着手势走');
      expect(model.scheduleState.week, 1, reason: '手势期间不写周次状态');

      await gesture.up();
      await tester.pumpAndSettle();
      expect(pagerPage(tester), 1);
      expect(model.scheduleState.week, 2);

      // 3. 滑到空周时，空态提示写的是那一页自己的周次
      model.hydrateForTest(schedule: sparseSchedule(), week: 15);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(wrap(SchedulePage(model: model)));
      await tester.pumpAndSettle();

      gesture = await tester.startGesture(
        tester.getCenter(find.byType(WeekPager)),
        pointer: 15,
      );
      await gesture.moveBy(const Offset(400, 0)); // 往回滑到第 14 周（空周）
      await tester.pump();
      expect(find.text('第 14 周没有课'), findsOneWidget);
      await gesture.up();
      await tester.pumpAndSettle();
    });

    testWidgets('点箭头翻页在 180ms 内完成，且翻页途中按一下仍翻到下一页', (tester) async {
      final model = buildModel();
      await pumpPhone(tester, model);

      await tester.tap(
        find.widgetWithIcon(IconButton, Icons.chevron_right_rounded),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      final midway = pagerPage(tester);
      expect(midway, greaterThan(0.5));
      expect(midway, lessThan(1));

      await tester.pump(const Duration(milliseconds: 80)); // 累计 180ms
      expect(pagerPage(tester), 1);

      // 翻页途中按一下再抬手，仍然翻到下一页
      await tester.tap(
        find.widgetWithIcon(IconButton, Icons.chevron_right_rounded),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));

      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(WeekPager)),
        pointer: 7,
      );
      await tester.pump(const Duration(milliseconds: 40));
      await gesture.up();
      await tester.pumpAndSettle();

      expect(pagerPage(tester), 2);
      expect(model.scheduleState.week, 3);
    });

    testWidgets('格子的竖向滚动慢拖跟手且竖向拖拽只滚格子不翻周', (tester) async {
      final model = buildModel();
      await pumpPhone(tester, model);

      final grid = tester.state<ScrollableState>(find.byType(Scrollable).first);
      expect(grid.position.pixels, 0);
      final before = tester.getRect(find.text('第一周课'));

      final gesture = await tester.startGesture(
        tester.getCenter(find.text('第一周课')),
        pointer: 14,
      );
      await gesture.moveBy(const Offset(0, -40));
      await tester.pump();
      expect(grid.position.pixels, greaterThan(30));

      await gesture.moveBy(const Offset(0, -140));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();

      expect(tester.getRect(find.text('第一周课')).top, lessThan(before.top));
      expect(pagerPage(tester), 0);
      expect(model.scheduleState.week, 1);
    });

    testWidgets(
      '跨多周跳转（含“今”回本周）仅建 1 个目标真页 + 轻量 Canvas 掠过页，中途拖拽升级真页、连点槽位封顶 ≤ 3',
      (tester) async {
        ScheduleFlybyProxy.clearFlybyCacheForTest();
        final model = buildModel();
        tester.view.physicalSize = const Size(400, 640);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        model.hydrateForTest(
          schedule: sparseSchedule(),
          week: 1,
          termStart: mondayOf(DateTime.now()),
        );
        await tester.pumpWidget(wrap(SchedulePage(model: model)));
        await tester.pumpAndSettle();
        expect(pagerPage(tester), 0);

        // 1. 正向跨多周（第 1 周 -> 第 12 周）：仅保留首尾 2 个真页 + 4 个轻量掠过页
        model.scheduleState.goToWeek(12);
        await tester.pump();
        expect(pagerPage(tester), 0);
        expect(find.text('第 12 周'), findsOneWidget);
        expect(pagerController(tester).debugRealSlotCount, 2);
        expect(pagerController(tester).debugProxySlotCount, 4);
        expect(
          find.byType(ScheduleFlybyProxy, skipOffstage: false),
          findsNWidgets(4),
        );

        await tester.pump(const Duration(milliseconds: 110));
        final forwardMid = pagerPage(tester);
        expect(forwardMid, greaterThan(1.0));
        expect(forwardMid, lessThan(11.0));

        await tester.pumpAndSettle();
        expect(pagerPage(tester), 11);
        expect(model.scheduleState.week, 12);
        expect(pagerController(tester).debugProxySlotCount, 0);

        // 2. 点击右下角“今”按钮跨多周回到本周（第 12 周 -> 第 1 周）
        await tester.tap(find.text('今'));
        await tester.pump();
        expect(pagerPage(tester), 11);
        expect(find.text('第 1 周'), findsOneWidget);
        expect(pagerController(tester).debugRealSlotCount, 2);
        expect(pagerController(tester).debugProxySlotCount, 4);

        await tester.pump(const Duration(milliseconds: 110));
        final backMid = pagerPage(tester);
        expect(backMid, greaterThan(0.0));
        expect(backMid, lessThan(10.0));

        await tester.pumpAndSettle();
        expect(pagerPage(tester), 0);
        expect(model.scheduleState.week, 1);
        expect(pagerController(tester).debugProxySlotCount, 0);

        // 3. 飞掠中途手指接管拖拽：在屏掠过页原地升级为真实交互页，零异常
        model.scheduleState.goToWeek(12);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(pagerController(tester).debugProxySlotCount, greaterThan(0));
        final grab = await tester.startGesture(
          tester.getCenter(find.byType(WeekPager)),
          pointer: 21,
        );
        await grab.moveBy(const Offset(-40, 0));
        await tester.pump();
        expect(pagerController(tester).debugProxySlotCount, 0);
        await grab.up();
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // 4. 高频连点下一周箭头：真实槽位硬封顶 ≤ 3
        model.scheduleState.goToWeek(1);
        await tester.pumpAndSettle();
        final nextBtn = find.widgetWithIcon(
          IconButton,
          Icons.chevron_right_rounded,
        );
        for (var i = 0; i < 5; i++) {
          await tester.tap(nextBtn);
          await tester.pump(const Duration(milliseconds: 35));
          expect(
            pagerController(tester).debugRealSlotCount,
            lessThanOrEqualTo(3),
          );
        }
        await tester.pumpAndSettle();
        expect(model.scheduleState.week, 6);
      },
    );
  });

  group('周次与内容分开通知（性能契约）', () {
    testWidgets('换周只发周次通知，重载相同课表不触发偏好通知，内容或身份变了才通知', (tester) async {
      final model = buildModel();
      model.hydrateForTest(schedule: sparseSchedule(), week: 1);
      var scheduleNotified = 0;
      var weekNotified = 0;
      var prefsNotified = 0;
      model.scheduleState.addListener(() => scheduleNotified++);
      model.scheduleState.weekNotifier.addListener(() => weekNotified++);
      model.prefs.prefsNotifier.addListener(() => prefsNotified++);

      model.scheduleState.goToWeek(2);
      expect(weekNotified, 1);
      expect(scheduleNotified, 0);

      model.hydrateForTest(schedule: sparseSchedule(), week: 2);
      expect(prefsNotified, 0, reason: '内容没变，设置页不该重建');
      expect(scheduleNotified, greaterThan(0));

      model.hydrateForTest(
        schedule: sparseSchedule(),
        week: 2,
        studentName: '另一位同学',
      );
      expect(prefsNotified, greaterThan(0), reason: '身份变了必须刷新设置页');
    });
  });

  group('时间轴与课程块', () {
    testWidgets('左侧时间轴合入缓存网格画笔并输出无障碍语义，跨周与改格高复用缓存，点击课程块弹出详情', (tester) async {
      ScheduleGridPainter.clearTimeAxisCacheForTest();
      final model = buildModel();
      model.hydrateForTest(schedule: sparseSchedule(), week: 1);
      final semanticsHandle = tester.ensureSemantics();
      try {
        await tester.pumpWidget(wrap(SchedulePage(model: model)));

        expect(find.text('节'), findsNothing);
        // 时间轴不再为每节构建独立 FittedBox 节点。
        expect(
          find.descendant(
            of: find.byType(SingleChildScrollView),
            matching: find.byType(FittedBox),
          ),
          findsNothing,
        );

        final gridPainter = tester
            .widgetList<CustomPaint>(find.byType(CustomPaint))
            .map((w) => w.painter)
            .whereType<ScheduleGridPainter>()
            .first;
        final axis = gridPainter.timeAxis!;
        expect(
          axis.periodStyle.fontSize,
          greaterThan(axis.clockStyle.fontSize!),
        );
        expect(axis.clockStyle.color, const Color(0xFF8C929B));
        expect(ScheduleGridPainter.debugTimeAxisBuildCountForTest, 1);

        final p1Node = find.semantics
            .byLabel('第1节 08:30-09:15')
            .evaluate()
            .single;
        final p2Node = find.semantics
            .byLabel('第2节 09:20-10:05')
            .evaluate()
            .single;
        expect(p1Node.rect.center.dy, lessThan(p2Node.rect.center.dy));

        // 调整格高不重建时间轴 TextPainter 缓存。
        model.prefs.setCellHeight(72);
        await tester.pump();
        expect(ScheduleGridPainter.debugTimeAxisBuildCountForTest, 1);

        // 普通无角标无底条课程块已拍平内外冗余 Stack。
        expect(
          find.descendant(
            of: find.byType(CourseBlock).first,
            matching: find.byType(Stack),
          ),
          findsNothing,
        );

        await tester.tap(find.byType(CourseBlock).first);
        await tester.pumpAndSettle();

        expect(find.text('周次'), findsOneWidget);
        expect(find.text('1-2 周'), findsWidgets);
        expect(find.text('张老师'), findsNWidgets(2));
      } finally {
        semanticsHandle.dispose();
      }
    });

    testWidgets('最小格子高度 + 系统字号放大：时间轴不溢出（黄黑条纹回归）', (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final model = AppModel(
        service: ScheduleService(
          credentials: InMemoryCredentialStore(),
          cookieStorage: FakeSessionRepository(),
          backendFactory: (_) => FakeBackend(),
          baseUrl: 'https://jw.example.edu.cn/jwglxt',
        ),
        preferences: Preferences.inMemory(cellHeight: minCellHeight),
        schoolBaseUrl: 'https://jw.example.edu.cn/jwglxt',
      );
      model.hydrateForTest(
        schedule: const Schedule(
          termId: '2026-2027-1',
          maxWeeks: 16,
          entries: <ScheduleEntry>[
            ScheduleEntry(
              id: 'night',
              name: '晚课',
              teacher: '王五',
              location: '高密校区 M1-239',
              day: 1,
              startPeriod: 10,
              endPeriod: 10,
              weeks: <int>[1],
            ),
          ],
        ),
        week: 1,
      );
      final semanticsHandle = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(1.3)),
              child: child!,
            ),
            home: SchedulePage(model: model),
          ),
        );
        await tester.pump(const Duration(milliseconds: 32));

        final p10Node = find.semantics
            .byLabel(RegExp(r'^第10节'))
            .evaluate()
            .single;
        expect(p10Node.rect.height, closeTo(minCellHeight, 0.5));
        expect(tester.takeException(), isNull);
      } finally {
        semanticsHandle.dispose();
      }
    });
  });

  group('课程块显示哪些信息', () {
    const sampleEntry = ScheduleEntry(
      id: 'x',
      name: '高等数学',
      teacher: '张三',
      location: '崂山校区明德楼302教室',
      day: 1,
      startPeriod: 1,
      endPeriod: 2,
      weeks: <int>[1],
    );

    Widget sized({
      required double width,
      required double height,
      bool showTeacher = true,
      bool showLocation = true,
      double textScale = 1,
      ScheduleEntry? entry,
    }) => wrap(
      Center(
        child: SizedBox(
          width: width,
          height: height,
          child: CourseBlock(
            entry: entry ?? sampleEntry,
            showTeacher: showTeacher,
            showLocation: showLocation,
            textScale: textScale,
            onTap: () {},
          ),
        ),
      ),
    );

    Text lineOf(WidgetTester tester, String text) => tester.widget<Text>(
      find.descendant(of: find.byType(CourseBlock), matching: find.text(text)),
    );

    testWidgets('宽格子显示课名/教师/房间号，支持开关隐藏与文字缩放', (tester) async {
      const longEntry = ScheduleEntry(
        id: 'x',
        name: '高等数学',
        teacher: '张三',
        location: '崂山校区明德楼302教室东配楼',
        day: 1,
        startPeriod: 1,
        endPeriod: 2,
        weeks: <int>[1],
      );
      await tester.pumpWidget(sized(width: 120, height: 120, entry: longEntry));

      expect(find.text('高等数学'), findsOneWidget);
      expect(find.text('张三'), findsOneWidget);
      expect(find.text('明德楼302教室东配楼'), findsOneWidget);
      expect(find.textContaining('崂山校区'), findsNothing);
      expect(lineOf(tester, '张三').maxLines, 1);
      expect(lineOf(tester, '高等数学').textAlign, TextAlign.center);

      // 地点只留房间号（高密校区 M1-239 -> M1-239）且支持文字缩放
      await tester.pumpWidget(
        sized(
          width: 140,
          height: 140,
          textScale: 1.3,
          entry: const ScheduleEntry(
            id: 'loc',
            name: '高等数学',
            teacher: '张三',
            location: '高密校区 M1-239',
            day: 1,
            startPeriod: 1,
            endPeriod: 1,
            weeks: <int>[1],
          ),
        ),
      );
      expect(
        find.descendant(
          of: find.byType(CourseBlock),
          matching: find.text('M1-239'),
        ),
        findsOneWidget,
      );
      expect(lineOf(tester, '高等数学').style!.fontSize, closeTo(11 * 1.3, 0.01));

      // 关掉教师与地点：格子里只剩课名
      await tester.pumpWidget(
        sized(width: 120, height: 120, showTeacher: false, showLocation: false),
      );
      expect(find.text('高等数学'), findsOneWidget);
      expect(find.text('张三'), findsNothing);
      expect(find.text('明德楼302教室'), findsNothing);
    });

    testWidgets('窄格子与高格子自适应取舍：窄格先砍教师与优先省略课名，高格不设行数上限', (tester) async {
      await tester.pumpWidget(sized(width: 44, height: 56));
      expect(find.text('高等数学'), findsOneWidget);
      expect(find.text('张三'), findsNothing, reason: '教师优先级低于地点，先让位');
      expect(find.text('明德楼302教室'), findsOneWidget);
      expect(lineOf(tester, '高等数学').maxLines, 1);

      const entry = ScheduleEntry(
        id: 'x',
        name: '创新方法与设计',
        teacher: '刘悦',
        location: '高密校区 高密线上教室6',
        day: 1,
        startPeriod: 1,
        endPeriod: 2,
        weeks: <int>[1],
      );
      await tester.pumpWidget(
        sized(width: 56, height: 60, entry: entry, textScale: 0.95),
      );
      final title = lineOf(tester, '创新方法与设计');
      expect(title.maxLines, 1);
      expect(title.overflow, TextOverflow.ellipsis);
      expect(find.text('高密线上教室6'), findsOneWidget);

      await tester.pumpWidget(sized(width: 34, height: 220, entry: entry));
      expect(lineOf(tester, '创新方法与设计').maxLines, greaterThan(3));
      expect(find.text('刘悦'), findsOneWidget);
      expect(lineOf(tester, '高密线上教室6').maxLines, greaterThanOrEqualTo(2));
    });

    testWidgets('排版扫雷（含 M3 字距与系统粗体临界宽度）：不溢出，也不"有空间却省略"', (tester) async {
      const baseM3 = TextStyle(fontSize: 14, height: 1.43, letterSpacing: 0.25);
      const entries = <ScheduleEntry>[
        ScheduleEntry(
          id: 'a',
          name: '创新方法与设计',
          teacher: '刘悦',
          location: '高密校区 高密线上教室6',
          day: 1,
          startPeriod: 1,
          endPeriod: 2,
          weeks: <int>[1],
        ),
        ScheduleEntry(
          id: 'b',
          name: '高等数学',
          teacher: '张三',
          location: '高密校区 M1-239',
          day: 1,
          startPeriod: 1,
          endPeriod: 2,
          weeks: <int>[1],
        ),
        sampleEntry,
      ];
      final failures = <String>[];
      for (final entry in entries) {
        for (final scale in <double>[0.8, 1.0, 1.4, 1.6]) {
          for (final scaler in <TextScaler>[
            TextScaler.noScaling,
            const TextScaler.linear(1.6),
          ]) {
            for (final width in <double>[30.0, 44.0, 64.0, 100.0]) {
              for (final height in <double>[56.0, 72.0, 100.0, 160.0]) {
                await tester.pumpWidget(
                  MediaQuery(
                    data: MediaQueryData(textScaler: scaler),
                    child: wrap(
                      Center(
                        child: SizedBox(
                          width: width,
                          height: height,
                          child: CourseBlock(
                            entry: entry,
                            textScale: scale,
                            onTap: () {},
                          ),
                        ),
                      ),
                    ),
                  ),
                );
                if (tester.takeException() != null) {
                  failures.add(
                    'OVERFLOW ${entry.name} scale=$scale w=$width h=$height',
                  );
                }
              }
            }
          }
        }
      }

      // 真机 M3 DefaultTextStyle + 系统粗体临界宽度抽样验证
      for (final bold in <bool>[false, true]) {
        for (final width in <double>[
          30.0,
          36.0,
          36.5,
          42.0,
          48.0,
          48.5,
          54.0,
          84.0,
          84.5,
          90.0,
        ]) {
          for (final height in <double>[72, 96, 140]) {
            await tester.pumpWidget(
              MaterialApp(
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context).copyWith(boldText: bold),
                  child: child!,
                ),
                home: Center(
                  child: SizedBox(
                    width: width,
                    height: height,
                    child: DefaultTextStyle(
                      style: baseM3,
                      child: CourseBlock(entry: entries.first, onTap: () {}),
                    ),
                  ),
                ),
              ),
            );
            final exception = tester.takeException();
            if (exception != null) {
              failures.add('M3 OVERFLOW w=$width h=$height bold=$bold');
              continue;
            }
            final colFinder = find.descendant(
              of: find.byType(CourseBlock),
              matching: find.byType(Column),
            );
            if (colFinder.evaluate().isEmpty) continue;
            final unused =
                (height - 6) - tester.getSize(colFinder.first).height;
            var ellipsized = false;
            for (final element
                in find
                    .descendant(
                      of: find.byType(CourseBlock),
                      matching: find.byType(RichText),
                    )
                    .evaluate()) {
              final paragraph = element.renderObject! as RenderParagraph;
              if (paragraph.didExceedMaxLines) ellipsized = true;
            }
            if (ellipsized && unused > 12 * 1.25 + 4) {
              failures.add(
                'SPACE+ELLIPSIS w=$width h=$height bold=$bold '
                'unused=${unused.toStringAsFixed(1)}',
              );
            }
          }
        }
      }
      expect(failures, isEmpty, reason: failures.take(8).join('\n'));
    });
  });

  group('课表页右上角提示', () {
    testWidgets('提示出现时不遮挡课表，且弹窗宽度跟随文字（短提示紧凑、长提示扩展到上限）', (tester) async {
      final rig = buildModel();
      rig.hydrateForTest(
        schedule: sparseSchedule(),
        week: 1,
        termStart: DateTime(2026, 3, 2),
      );
      await tester.pumpWidget(wrap(HomeShell(model: rig)));

      rig.hints.showHint('更新中...');
      await tester.pump();
      expect(find.text('更新中...'), findsOneWidget);
      expect(find.text('期初课'), findsOneWidget);
      expect(find.text('第 1 周'), findsOneWidget);
      rig.hints.clearHint();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('更新中...'), findsNothing);

      Future<double> widthFor(String hint) async {
        rig.hints.showHint(hint, scope: HintScope.schedule);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        return tester
            .getSize(
              find.descendant(
                of: find.byType(SchedulePage),
                matching: find.byType(AnimatedSwitcher),
              ),
            )
            .width;
      }

      final shortW = await widthFor('已更新');
      rig.hints.clearHint();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      final longW = await widthFor('课表更新失败：连接教务系统超时，请检查网络后重试。' * 3);

      expect(shortW, lessThan(120));
      expect(longW, greaterThan(shortW));
      expect(longW, inInclusiveRange(150, 200));
    });

    testWidgets('提示气泡页面作用域隔离与随页面平移，点击学业更新全局气泡自动平移切到学业页并清除提示', (tester) async {
      final rig = buildModel();
      rig.hydrateForTest(
        schedule: sparseSchedule(),
        week: 1,
        termStart: DateTime(2026, 3, 2),
      );
      await tester.pumpWidget(wrap(HomeShell(model: rig)));

      rig.hints.showHint('课表更新中…', scope: HintScope.schedule);
      await tester.pump();
      expect(find.text('课表更新中…'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('课表更新中…')).dx,
        inInclusiveRange(0, 800),
      );

      rig.hints.showHint('学业更新中…', scope: HintScope.academic);
      await tester.pump();
      expect(find.text('学业更新中…'), findsNothing);

      rig.hints.showHint('正在重新登录...', scope: HintScope.global);
      await tester.pump();
      expect(find.text('正在重新登录...'), findsOneWidget);
      rig.hints.clearGlobalHint();
      await tester.pump();
      expect(find.text('正在重新登录...'), findsNothing);

      // 触发学业更新全局气泡并点击：自动切换到学业页并清除全局气泡
      rig.hints.showAcademicUpdateHint('考试安排有更新');
      await tester.pump();
      expect(find.text('考试安排有更新'), findsOneWidget);

      await tester.tap(find.text('考试安排有更新'));
      await tester.pump();
      await tester.pumpAndSettle();

      expect(find.text('考试安排有更新'), findsNothing);
      expect(find.text('学业概览'), findsOneWidget);
      // 落稳学业页后课表页已进入 Offstage 且保留在左侧离屏轨道位置。
      expect(find.text('课表更新中…'), findsNothing);
      expect(
        tester.getTopLeft(find.text('课表更新中…', skipOffstage: false)).dx,
        lessThan(0),
      );
      expect(find.text('学业更新中…'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('学业更新中…')).dx,
        inInclusiveRange(0, 800),
      );
    });

    testWidgets('学业页停在历史学期时，点击跨页学业喜报自动切回当前课表学期并跳转学业页，喜报默认持续 3 秒', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(800, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final model = buildModel();
      addTearDown(model.dispose);
      model.hydrateForTest(
        schedule: sampleSchedule('2026-2027-1'),
        exams: sampleExams('2026-2027-1'),
        grades: sampleGrades('2026-2027-1'),
      );
      model.academic.setAcademicTerm('2025-2026-2');

      await tester.pumpWidget(wrap(HomeShell(model: model)));
      await tester.pumpAndSettle();

      // 喜报在 2.5s 时仍可见（已延长至 3s）
      model.hints.showAcademicUpdateHint('成绩有更新');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 2500));
      expect(find.text('成绩有更新'), findsOneWidget);

      // 点击喜报：切回当前课表学期并跳转学业页
      await tester.tap(find.text('成绩有更新'));
      await tester.pumpAndSettle();
      expect(find.text('成绩有更新'), findsNothing);
      expect(model.academic.academicTermId, '2026-2027-1');
      expect(find.text('学业概览'), findsOneWidget);
    });
  });

  group('"今"按钮与过渡动画打断', () {
    testWidgets('"今"按钮：看本周隐藏、非本周浮出，且翻页动画途中点击能打断并回到本周', (tester) async {
      tester.view.physicalSize = const Size(400, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final model = buildModel();
      final today = DateTime.now();
      model.hydrateForTest(
        schedule: sparseSchedule(),
        week: 1,
        termStart: mondayOf(today),
      );
      await tester.pumpWidget(wrap(SchedulePage(model: model)));
      await tester.pumpAndSettle();

      expect(todayFab(tester).opacity, 0);

      model.scheduleState.goToWeek(2);
      await tester.pumpAndSettle();
      expect(todayFab(tester).opacity, 1);

      await tester.tap(find.text('今'));
      await tester.pumpAndSettle();
      expect(model.scheduleState.week, 1);
      expect(todayFab(tester).opacity, 0);

      // 翻页动画途中点击"今"打断回到本周
      await tester.fling(find.byType(WeekPager), const Offset(-260, 0), 1200);
      await tester.pump(const Duration(milliseconds: 40));
      expect(find.text('第 2 周'), findsOneWidget);
      expect(model.scheduleState.week, 1);

      await tester.tap(find.text('今'));
      await tester.pumpAndSettle();
      expect(model.scheduleState.week, 1);
      expect(find.text('第 1 周'), findsOneWidget);
      expect(todayFab(tester).opacity, 0);
    });

    testWidgets('"今"按钮在今天超出 maxWeek 时按末周夹取：停在末周隐藏，离开末周浮出并可回到末周', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(400, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final model = buildModel();
      final today = DateTime.now();
      // 开学日设为 20 周前，sparseSchedule 仅 16 周 → currentWeekOfToday(21) > maxWeek(16)
      model.hydrateForTest(
        schedule: sparseSchedule(),
        week: 16,
        termStart: termStartFromWeek(today, 21),
      );
      expect(model.scheduleState.maxWeek, 16);
      expect(model.scheduleState.currentWeekOfToday, 21);

      await tester.pumpWidget(wrap(SchedulePage(model: model)));
      await tester.pumpAndSettle();
      expect(todayFab(tester).opacity, 0);

      model.scheduleState.goToWeek(1);
      await tester.pumpAndSettle();
      expect(todayFab(tester).opacity, 1);

      await tester.tap(find.text('今'));
      await tester.pumpAndSettle();
      expect(model.scheduleState.week, 16);
      expect(todayFab(tester).opacity, 0);
    });

    testWidgets('过渡动画可打断：翻周未播完连点下一周生效，切到设置中途点回课表终态正确', (tester) async {
      final model = buildModel();
      model.hydrateForTest(schedule: sparseSchedule(), week: 1);
      await tester.pumpWidget(wrap(HomeShell(model: model)));
      await tester.pumpAndSettle();

      final next = find.widgetWithIcon(IconButton, Icons.chevron_right_rounded);
      await tester.tap(next);
      await tester.pump();
      await tester.tap(next);
      await tester.pump();
      expect(model.scheduleState.week, 3);
      await tester.pumpAndSettle();
      expect(model.scheduleState.week, 3);

      final dock = find.byType(FloatingDock);
      await tester.tap(find.descendant(of: dock, matching: find.text('设置')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tap(find.descendant(of: dock, matching: find.text('课表')));
      await tester.pump();
      await tester.pumpAndSettle();
      expect(shellPagePosition(tester), 0);
    });
  });

  group('课表邻近周空闲帧预热', () {
    const baseUrl = 'https://jw.example.edu.cn/jwglxt';

    AppModel buildCachedModel(Schedule schedule) {
      final repo = FakeSessionRepository(snapshotOf(baseUrl));
      final creds = InMemoryCredentialStore();
      return AppModel(
        service: ScheduleService(
          credentials: creds,
          cookieStorage: repo,
          backendFactory: (_) => FakeBackend(),
          baseUrl: baseUrl,
        ),
        repository: repo,
        credentials: creds,
        preferences: Preferences.inMemory(),
        scheduleCache: FakeScheduleCache(
          CachedSchedule(
            baseUrl: baseUrl,
            schedule: schedule,
            fetchedAt: DateTime.now(),
          ),
        ),
        examCache: InMemoryExamCache(),
        gradesCache: InMemoryGradesCache(),
        schoolBaseUrl: baseUrl,
      );
    }

    tearDown(CourseBlock.clearBlockPlanCacheForTest);

    testWidgets('课表页静止后空闲帧预热第 2 周课程块，左滑翻周直接命中布局缓存', (tester) async {
      const schedule = Schedule(
        termId: '2026-2027-1',
        maxWeeks: 8,
        entries: <ScheduleEntry>[
          ScheduleEntry(
            id: 'c1',
            name: '大学物理A',
            teacher: '赵老师',
            location: '高密校区 M2-105',
            day: 2,
            startPeriod: 3,
            endPeriod: 4,
            weeks: <int>[1],
          ),
          ScheduleEntry(
            id: 'c2',
            name: '数据结构与算法设计实践',
            teacher: '钱老师',
            location: '崂山校区 D3-402',
            day: 3,
            startPeriod: 1,
            endPeriod: 2,
            weeks: <int>[2],
          ),
        ],
      );
      final model = buildCachedModel(schedule);
      addTearDown(model.dispose);
      await model.boot();
      model.scheduleState.goToWeek(1);

      CourseBlock.clearBlockPlanCacheForTest();
      final baseline = CourseBlock.debugBlockPlanSolveCountForTest;
      await tester.pumpWidget(wrap(SchedulePage(model: model)));
      await tester.pump();
      final afterWeek1 = CourseBlock.debugBlockPlanSolveCountForTest;
      expect(afterWeek1, baseline + 1);

      // 等待邻近周空闲帧分片预热完成第 2 周的排版计算。
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      final afterPrewarm = CourseBlock.debugBlockPlanSolveCountForTest;
      expect(afterPrewarm, greaterThanOrEqualTo(baseline + 2));

      // 切到第 2 周并稳定渲染时，不再产生新的 _BlockPlan.solve 计算。
      await tester.tap(find.byIcon(Icons.chevron_right_rounded));
      await tester.pumpAndSettle();
      expect(find.textContaining('数据结构与算法设计实践'), findsOneWidget);
      expect(CourseBlock.debugBlockPlanSolveCountForTest, afterPrewarm);
    });

    testWidgets('邻近周预热被轻滑取消并回弹同一周后仍能恢复完成预热', (tester) async {
      const schedule = Schedule(
        termId: '2026-2027-1',
        maxWeeks: 8,
        entries: <ScheduleEntry>[
          ScheduleEntry(
            id: 'c1',
            name: '高等数学A',
            teacher: '赵老师',
            location: '高密校区 M2-105',
            day: 1,
            startPeriod: 1,
            endPeriod: 2,
            weeks: <int>[1],
          ),
          ScheduleEntry(
            id: 'c2',
            name: '离散数学实验',
            teacher: '孙老师',
            location: '崂山校区 S1-301',
            day: 4,
            startPeriod: 5,
            endPeriod: 6,
            weeks: <int>[2],
          ),
        ],
      );
      final model = buildCachedModel(schedule);
      addTearDown(model.dispose);
      await model.boot();
      model.scheduleState.goToWeek(1);

      CourseBlock.clearBlockPlanCacheForTest();
      final baseline = CourseBlock.debugBlockPlanSolveCountForTest;
      await tester.pumpWidget(wrap(SchedulePage(model: model)));
      await tester.pump();
      expect(CourseBlock.debugBlockPlanSolveCountForTest, baseline + 1);

      // 预热句柄尚未完成时轻微拖动页面后松手回弹停回第 1 周。
      await tester.drag(find.byType(WeekPager), const Offset(-20, 0));
      await tester.pumpAndSettle();
      expect(model.scheduleState.week, 1);
      expect(
        CourseBlock.debugBlockPlanSolveCountForTest,
        greaterThanOrEqualTo(baseline + 2),
      );

      // 再翻到第 2 周应直接命中预热缓存。
      final solvedBeforeFlip = CourseBlock.debugBlockPlanSolveCountForTest;
      await tester.tap(find.byIcon(Icons.chevron_right_rounded));
      await tester.pumpAndSettle();
      expect(find.textContaining('离散数学实验'), findsOneWidget);
      expect(CourseBlock.debugBlockPlanSolveCountForTest, solvedBeforeFlip);
    });

    testWidgets('空闲预热后开启相邻 1 周预缓存，且同步冲突(1.6)、考试(1.2/isExam)与部分遮挡叠卡 100% 命中缓存', (
      tester,
    ) async {
      final termStart = DateTime(2026, 8, 31); // 第 1 周周一
      final baseSchedule = const Schedule(
        termId: '2026-2027-1',
        maxWeeks: 8,
        entries: <ScheduleEntry>[
          ScheduleEntry(
            id: 'w1_c',
            name: '第1周课程',
            teacher: '甲老师',
            location: '高密校区 M1-101',
            day: 1,
            startPeriod: 1,
            endPeriod: 2,
            weeks: <int>[1],
          ),
          // 第 2 周：同步冲突课 + 交错重叠底层课
          ScheduleEntry(
            id: 'w2_conflict',
            name: '信号与系统分析',
            teacher: '乙老师',
            location: '崂山校区 D2-201',
            day: 2,
            startPeriod: 1,
            endPeriod: 2,
            weeks: <int>[2],
          ),
          ScheduleEntry(
            id: 'w2_overlap_top',
            name: '概率论与数理统计',
            teacher: '丙老师',
            location: '崂山校区 D2-202',
            day: 4,
            startPeriod: 1,
            endPeriod: 2,
            weeks: <int>[2],
          ),
          ScheduleEntry(
            id: 'w2_overlap_bottom',
            name: '数字逻辑电路实验',
            teacher: '丁老师',
            location: '崂山校区 D2-203',
            day: 4,
            startPeriod: 2,
            endPeriod: 4,
            weeks: <int>[2],
          ),
        ],
      );
      final model = buildCachedModel(baseSchedule);
      addTearDown(model.dispose);
      await model.boot();
      model.hydrateForTest(
        schedule: baseSchedule,
        termStart: termStart,
        week: 1,
      );
      // 故意关闭「显示教师」，验证考试卡预热仍保留考试时刻且地点不走 roomOnly 失配。
      await model.prefs.setShowTeacher(false);

      // 为第 2 周的「信号与系统分析」制造同步冲突（borderWidth = 1.6）。
      final w2ConflictItem = model.scheduleState
          .resolvedWeekFor(2)
          .items
          .firstWhere((e) => e.name == '信号与系统分析');
      await model.scheduleOverlay.upsertLessonPatch(
        LessonPatch(
          id: 'lp_w2_cf',
          origin: w2ConflictItem.originAnchor!,
          location: '自改教室301',
          baseSnapshot: LessonSnapshot(
            week: 2,
            day: 2,
            startPeriod: 1,
            endPeriod: 2,
            name: '信号与系统分析',
            teacher: '乙老师',
            location: '崂山校区 D2-201',
          ),
        ),
      );
      final remoteUpdated = Schedule(
        termId: '2026-2027-1',
        maxWeeks: 8,
        entries: baseSchedule.entries
            .map(
              (e) => e.id == 'w2_conflict'
                  ? const ScheduleEntry(
                      id: 'w2_conflict',
                      name: '信号与系统分析',
                      teacher: '乙老师',
                      location: '教务新教室505',
                      day: 2,
                      startPeriod: 1,
                      endPeriod: 2,
                      weeks: <int>[2],
                    )
                  : e,
            )
            .toList(),
      );
      await model.scheduleOverlay.reconcileSync(
        previous: baseSchedule,
        fetched: remoteUpdated,
        maxWeek: 8,
      );

      // 在第 2 周周三（2026-09-09）注入一场考试（borderWidth = 1.2, isExam = true）。
      model.academic.hydrateForTest(
        termId: '2026-2027-1',
        exams: <ExamItem>[
          ExamItem(
            courseName: '高等数学期末考试',
            examType: '期末考试',
            startTime: DateTime(2026, 9, 9, 8, 30),
            endTime: DateTime(2026, 9, 9, 10, 30),
            campus: '崂山校区',
            classroom: '崂山校区 弘毅楼201',
            seatNumber: '12',
          ),
        ],
      );

      CourseBlock.clearBlockPlanCacheForTest();
      await tester.pumpWidget(wrap(SchedulePage(model: model)));
      await tester.pump();
      // 冷启动首帧未启用邻周预挂，仅构建第 1 周。
      expect(
        tester.widget<WeekPager>(find.byType(WeekPager)).neighborPreloadEnabled,
        isFalse,
      );

      // 等待空闲预热完成后，自动启用相邻 1 周预挂且第 2 周已错峰挂载在离屏槽位中。
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(
        tester.widget<WeekPager>(find.byType(WeekPager)).neighborPreloadEnabled,
        isTrue,
      );
      expect(
        find.text('信号与系统分析', skipOffstage: false),
        findsOneWidget,
        reason: '第 2 周已提前挂载在 WeekPager 离屏槽位中，翻周第 1 像素零同步建周',
      );

      // 翻到第 2 周：冲突课、考试卡、交错叠卡 100% 命中缓存（0 新增 solve）。
      final solvesBeforeFlip = CourseBlock.debugBlockPlanSolveCountForTest;
      await tester.tap(find.byIcon(Icons.chevron_right_rounded));
      await tester.pumpAndSettle();
      expect(find.text('信号与系统分析'), findsOneWidget);
      expect(find.text('高等数学期末考试'), findsOneWidget);
      expect(find.text('08:30-10:30'), findsOneWidget);
      expect(find.text('数字逻辑电路实验'), findsOneWidget);
      expect(CourseBlock.debugBlockPlanSolveCountForTest, solvesBeforeFlip);
    });

    testWidgets('格子高度连续变化复用字段测量缓存：多档拖动几乎零新增 TextPainter.layout 且结果无退化', (
      tester,
    ) async {
      const entry = ScheduleEntry(
        id: 'slider_perf',
        name: '嵌入式系统原理与应用设计',
        teacher: '王教授',
        location: '崂山校区 弘毅楼C区302',
        day: 1,
        startPeriod: 1,
        endPeriod: 2,
        weeks: <int>[1],
      );

      CourseBlock.clearBlockPlanCacheForTest();
      await tester.pumpWidget(
        wrap(
          Center(
            child: SizedBox(
              width: 54,
              height: 120,
              child: CourseBlock(entry: entry, onTap: () {}),
            ),
          ),
        ),
      );
      final layoutsAfterFirst = CourseBlock.debugTextLayoutCountForTest;
      expect(layoutsAfterFirst, greaterThanOrEqualTo(3));

      // 模拟格子高度滑块连续变化 20 档（120 -> 158，步进 2px）：宽度与字号未变，
      // 复用 _FieldMetrics 缓存，新增 TextPainter.layout 应严格为 0。
      for (var h = 122.0; h <= 160.0; h += 2.0) {
        await tester.pumpWidget(
          wrap(
            Center(
              child: SizedBox(
                width: 54,
                height: h,
                child: CourseBlock(entry: entry, onTap: () {}),
              ),
            ),
          ),
        );
      }
      expect(CourseBlock.debugTextLayoutCountForTest, layoutsAfterFirst);
      expect(tester.takeException(), isNull);
    });

    testWidgets('两级全学期空闲预热覆盖远周：跨 11 周直跳第 12 周零新增排版求解且时间轴零重建', (tester) async {
      ScheduleGridPainter.clearTimeAxisCacheForTest();
      CourseBlock.clearBlockPlanCacheForTest();
      const schedule = Schedule(
        termId: '2026-2027-1',
        maxWeeks: 16,
        entries: <ScheduleEntry>[
          ScheduleEntry(
            id: 'w1_early',
            name: '计算机组成原理',
            teacher: '赵老师',
            location: '崂山校区 D1-101',
            day: 1,
            startPeriod: 1,
            endPeriod: 2,
            weeks: <int>[1, 2],
          ),
          ScheduleEntry(
            id: 'w12_late',
            name: '编译原理课程设计',
            teacher: '钱老师',
            location: '高密校区 M3-402',
            day: 3,
            startPeriod: 3,
            endPeriod: 4,
            weeks: <int>[12],
          ),
        ],
      );
      final model = buildCachedModel(schedule);
      addTearDown(model.dispose);
      await model.boot();
      model.scheduleState.goToWeek(1);

      await tester.pumpWidget(wrap(SchedulePage(model: model)));
      await tester.pump();
      // 推进足够空闲帧让两级全学期预热完成。
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 30));
      }

      final solvesBeforeJump = CourseBlock.debugBlockPlanSolveCountForTest;
      final axisBuildsBeforeJump =
          ScheduleGridPainter.debugTimeAxisBuildCountForTest;
      expect(axisBuildsBeforeJump, 1);

      model.scheduleState.goToWeek(12);
      await tester.pumpAndSettle();

      expect(find.text('编译原理课程设计'), findsOneWidget);
      expect(CourseBlock.debugBlockPlanSolveCountForTest, solvesBeforeJump);
      expect(
        ScheduleGridPainter.debugTimeAxisBuildCountForTest,
        axisBuildsBeforeJump,
      );
    });
  });

  group('课程编辑抽屉：临时扩充周次与精准改名', () {
    testWidgets('整天调课超周自动扩充、+1周临时扩充、多教室改名仅记课名', (tester) async {
      final model = buildModel();
      addTearDown(model.dispose);
      model.hydrateForTest(
        schedule: const Schedule(
          termId: '2026-2027-1',
          maxWeeks: 18,
          entries: <ScheduleEntry>[
            ScheduleEntry(
              id: 'e_mon',
              classSectionId: 'JXB_SAME',
              name: '大学物理',
              teacher: '李老师',
              location: 'A101',
              day: 1,
              startPeriod: 1,
              endPeriod: 2,
              weeks: <int>[1, 18],
            ),
            ScheduleEntry(
              id: 'e_wed',
              classSectionId: 'JXB_SAME',
              name: '大学物理',
              teacher: '李老师',
              location: 'B202',
              day: 3,
              startPeriod: 3,
              endPeriod: 4,
              weeks: <int>[1, 2],
            ),
          ],
        ),
        week: 1,
        termStart: DateTime(2026, 8, 31),
      );

      // 1) 整天调课超 maxWeek 自动扩充，删除后回落
      final rule = await model.scheduleOverlay.addDayOverride(
        mode: DayOverrideMode.moveDate,
        startDateIso: '2026-12-28',
        targetDateIso: '2027-01-12',
      );
      expect(model.scheduleState.maxWeek, 20);
      expect(model.scheduleState.resolvedWeekFor(20).items.single.day, 2);
      await model.scheduleOverlay.removeDayOverride(rule.id);
      expect(model.scheduleState.maxWeek, 18);

      // 2) 多教室同 courseUid 仅改课名：精准命中 B202，摘要显示「已改课名」
      final wedItem = model.scheduleState
          .resolvedWeekFor(1)
          .items
          .firstWhere((it) => it.day == 3);
      expect(resolveOfficialBase(model, wedItem).location, 'B202');

      await tester.pumpWidget(
        wrap(
          Builder(
            builder: (context) => Scaffold(
              body: Column(
                children: <Widget>[
                  ElevatedButton(
                    onPressed: () =>
                        showCustomCourseEditorSheet(context, model: model),
                    child: const Text('add'),
                  ),
                  ElevatedButton(
                    onPressed: () => showOfficialCourseEditorSheet(
                      context,
                      model: model,
                      item: wedItem,
                    ),
                    child: const Text('edit'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('edit'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, '大学物理实验');
      await tester.ensureVisible(find.text('保存'));
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();

      final patch = model.scheduleOverlay.overlay.lessonPatches.single;
      expect(patch.name, '大学物理实验');
      expect(patch.location, isNull);
      expect(
        model.scheduleState
            .resolvedWeekFor(1)
            .items
            .firstWhere((it) => it.day == 3)
            .overrideSummary,
        '已改课名',
      );

      // 3) 添加课程点 +1周：取消不污染 maxWeek，勾选第 19 周保存后自动扩充
      await tester.tap(find.text('add'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('+1周'));
      await tester.tap(find.text('+1周'));
      await tester.pumpAndSettle();
      expect(find.text('19'), findsOneWidget);
      await tester.ensureVisible(find.text('取消'));
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(model.scheduleState.maxWeek, 18);

      await tester.tap(find.text('add'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, '期末辅导');
      await tester.ensureVisible(find.text('+1周'));
      await tester.tap(find.text('+1周'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('19'));
      await tester.tap(find.text('19'));
      await tester.ensureVisible(find.text('保存'));
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(model.scheduleState.maxWeek, 19);
    });

    testWidgets('添加自定义课程抽屉全量检测多周冲突、截断长课名、支持展开明细并防空态跳动', (tester) async {
      final model = buildModel();
      addTearDown(model.dispose);
      model.hydrateForTest(
        schedule: const Schedule(
          termId: '2026-2027-1',
          maxWeeks: 18,
          entries: <ScheduleEntry>[
            ScheduleEntry(
              id: 'e_tue_long',
              name: '高等数学与工程线性代数综合实验',
              teacher: '王老师',
              location: 'A101',
              day: 2,
              startPeriod: 1,
              endPeriod: 2,
              weeks: <int>[2, 3, 4],
            ),
            ScheduleEntry(
              id: 'e_thu_other',
              name: '大学英语',
              teacher: '赵老师',
              location: 'B203',
              day: 4,
              startPeriod: 1,
              endPeriod: 2,
              weeks: <int>[4, 5],
            ),
            ScheduleEntry(
              id: 'e_fri_anchor',
              name: '形势与政策',
              teacher: '孙老师',
              location: 'C105',
              day: 5,
              startPeriod: 5,
              endPeriod: 6,
              weeks: <int>[8],
            ),
          ],
        ),
        week: 1,
        termStart: DateTime(2026, 8, 31),
      );

      await tester.pumpWidget(
        wrap(
          Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () => showCustomCourseEditorSheet(
                  context,
                  model: model,
                  prefillDay: 2,
                  prefillStartPeriod: 1,
                  prefillWeek: 1,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      // 1) 仅选第 1 周且无冲突：显示单周空闲
      expect(find.text('第1周该时段空闲'), findsOneWidget);

      // 2) 全选 1..18 周：第 1 周虽空，但 2-4 周有长课名冲突，不能误报空闲
      await tester.ensureVisible(find.text('全选'));
      await tester.tap(find.text('全选'));
      await tester.pumpAndSettle();
      expect(find.text('共3周与「高等数学与工程线…」叠卡'), findsOneWidget);
      expect(find.text('明细'), findsOneWidget);

      // 3) 点击明细展开：单选星期时不带「周X」前缀
      await tester.tap(find.text('明细'));
      await tester.pumpAndSettle();
      expect(find.text('收起'), findsOneWidget);
      expect(find.text('2-4 周 · 高等数学与工程线性代数综合实验'), findsOneWidget);

      // 4) 追加勾选周四：多门课冲突 + 明细带星期前缀
      await tester.ensureVisible(find.text('四'));
      await tester.tap(find.text('四'));
      await tester.pumpAndSettle();
      expect(find.text('共4周有冲突（高等数学与工…等2门）'), findsOneWidget);
      expect(find.text('周二 · 2-4 周 · 高等数学与工程线性代数综合实验'), findsOneWidget);
      expect(find.text('周四 · 4-5 周 · 大学英语'), findsOneWidget);

      // 5) 切回单选空闲周（第 1 周）与未选周态：状态条不消失（防抖动）
      await tester.tap(find.text('本周'));
      await tester.pumpAndSettle();
      expect(find.text('第1周该时段空闲'), findsOneWidget);

      await tester.ensureVisible(find.text('1'));
      await tester.tap(find.text('1'));
      await tester.pumpAndSettle();
      expect(find.text('请选择上课周次'), findsOneWidget);

      // 6) 选两周且均空闲（第 6、7 周）：正向多周空闲提示
      await tester.tap(find.text('6'));
      await tester.tap(find.text('7'));
      await tester.pumpAndSettle();
      expect(find.text('所选2周均空闲'), findsOneWidget);
    });

    testWidgets('网格轻触：有课格子边缘缝隙不浮现加号，空白格正常浮现且被占用后自动清除', (tester) async {
      final model = buildModel();
      model.hydrateForTest(
        schedule: const Schedule(
          termId: '2026-2027-1',
          maxWeeks: 16,
          entries: <ScheduleEntry>[
            ScheduleEntry(
              id: 'math',
              name: '高等数学',
              day: 1,
              startPeriod: 1,
              endPeriod: 2,
              weeks: <int>[1],
            ),
          ],
        ),
        week: 1,
        termStart: DateTime(2026, 3, 2),
      );

      await tester.pumpWidget(wrap(SchedulePage(model: model)));
      await tester.pumpAndSettle();

      // 找到第 1 天第 1-2 节的课程卡片，其外围 2px 即卡片与网格边框之间的缝隙。
      final blockRect = tester.getRect(find.byType(CourseBlock));
      final gapPoint = Offset(blockRect.left - 1.0, blockRect.top - 1.0);

      // 1) 点击有课格子的缝隙：不应出现加号预选框
      await tester.tapAt(gapPoint);
      await tester.pump();
      expect(find.byIcon(Icons.add_rounded), findsNothing);

      // 2) 点击空白格（同日第 3 节附近）：正常出现加号预选框
      final emptyPoint = Offset(blockRect.center.dx, blockRect.bottom + 20.0);
      await tester.tapAt(emptyPoint);
      await tester.pump();
      expect(find.byIcon(Icons.add_rounded), findsOneWidget);

      // 3) 再次点击有课格子缝隙：顺手收起之前空白格的加号预选框，且不出现在有课格子上
      await tester.tapAt(gapPoint);
      await tester.pump();
      expect(find.byIcon(Icons.add_rounded), findsNothing);

      // 4) 选中空白格（周一第 3 节）后，该格被新课占据时自动清除加号
      await tester.tapAt(emptyPoint);
      await tester.pump();
      expect(find.byIcon(Icons.add_rounded), findsOneWidget);

      await model.scheduleOverlay.addCustomCourse(
        name: '自习',
        day: 1,
        startPeriod: 3,
        endPeriod: 3,
        weeks: const <int>[1],
      );
      await tester.pump();
      expect(find.byIcon(Icons.add_rounded), findsNothing);
    });

    testWidgets('放假抽屉超 14 天精确统计且复用缓存，月历使用 hasCourseOnDate 不触发 28-31 次全周投影', (
      tester,
    ) async {
      final model = buildModel();
      addTearDown(model.dispose);
      model.hydrateForTest(
        schedule: const Schedule(
          termId: '2026-2027-1',
          maxWeeks: 18,
          entries: <ScheduleEntry>[
            ScheduleEntry(
              id: 'c1',
              name: '高等数学',
              day: 1,
              startPeriod: 1,
              endPeriod: 2,
              weeks: <int>[1, 2, 3, 4],
            ),
            ScheduleEntry(
              id: 'c2',
              name: '大学物理',
              day: 4,
              startPeriod: 3,
              endPeriod: 4,
              weeks: <int>[1, 2, 3, 4],
            ),
          ],
        ),
        week: 1,
        termStart: DateTime(2026, 9, 7),
      );

      // 1) 放假 21 天（第 1..3 周，每周 2 节课 -> 共停上 6 节课，不再被 14 天上限截断）
      final rule = DayOverrideRule(
        id: 'h_21d',
        mode: DayOverrideMode.holiday,
        startDateIso: '2026-09-07',
        endDateIso: '2026-09-27',
      );
      model.scheduleState.debugResolvedWeekComputes = 0;

      await tester.pumpWidget(
        wrap(
          Builder(
            builder: (context) => Scaffold(
              body: Column(
                children: <Widget>[
                  ElevatedButton(
                    onPressed: () => showDayOverrideEditorSheet(
                      context,
                      model: model,
                      initial: rule,
                    ),
                    child: const Text('open-holiday'),
                  ),
                  ElevatedButton(
                    onPressed: () => showSemesterDatePicker(
                      context,
                      initialDate: DateTime(2026, 9, 7),
                      termStart: DateTime(2026, 9, 7),
                      hasCourseOnDate: model.scheduleState.hasCourseOnDate,
                    ),
                    child: const Text('open-calendar'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open-holiday'));
      await tester.pumpAndSettle();
      expect(find.text('共 21 天 · 停上 6 节课'), findsOneWidget);
      // 仅投影区间覆盖的 3 个周（而非旧实现 17 次全周投影）。
      expect(model.scheduleState.debugResolvedWeekComputes, 3);
      Navigator.of(tester.element(find.text('共 21 天 · 停上 6 节课'))).pop();
      await tester.pumpAndSettle();

      // 2) 打开学期月历（2026-09，30 天跨越第 1..4 周）：仅新增第 4 周 1 次投影。
      final computesBeforeCal = model.scheduleState.debugResolvedWeekComputes;
      await tester.tap(find.text('open-calendar'));
      await tester.pumpAndSettle();
      expect(find.text('2026 年 9 月'), findsOneWidget);
      expect(
        model.scheduleState.debugResolvedWeekComputes - computesBeforeCal,
        lessThanOrEqualTo(2),
      );
    });

    testWidgets('同步冲突中心采用 ListView.builder 懒构建，解决冲突仅更新计数与条目', (tester) async {
      final model = buildModel();
      addTearDown(model.dispose);
      final baseEntries = <ScheduleEntry>[
        for (var i = 0; i < 12; i++)
          ScheduleEntry(
            id: 'cf_$i',
            name: '冲突课程_$i',
            teacher: '张老师',
            location: 'A10$i',
            day: (i % 5) + 1,
            startPeriod: (i % 4) * 2 + 1,
            endPeriod: (i % 4) * 2 + 2,
            weeks: const <int>[1],
          ),
      ];
      final initialSchedule = Schedule(
        termId: '2026-2027-1',
        maxWeeks: 18,
        entries: baseEntries,
      );
      model.hydrateForTest(
        schedule: initialSchedule,
        week: 1,
        termStart: DateTime(2026, 9, 7),
      );

      for (final item in model.scheduleState.resolvedWeekFor(1).items) {
        await model.scheduleOverlay.upsertLessonPatch(
          LessonPatch(
            id: 'lp_${item.name}',
            origin: item.originAnchor!,
            location: '用户自改_${item.name}',
            baseSnapshot: LessonSnapshot(
              week: item.week,
              day: item.day,
              startPeriod: item.startPeriod,
              endPeriod: item.endPeriod,
              name: item.name,
              teacher: item.teacher,
              location: item.location,
            ),
          ),
        );
      }

      final remoteSchedule = Schedule(
        termId: '2026-2027-1',
        maxWeeks: 18,
        entries: <ScheduleEntry>[
          for (var i = 0; i < 12; i++)
            ScheduleEntry(
              id: 'cf_$i',
              name: '冲突课程_$i',
              teacher: '张老师',
              location: '教务新教室_$i',
              day: (i % 5) + 1,
              startPeriod: (i % 4) * 2 + 1,
              endPeriod: (i % 4) * 2 + 2,
              weeks: const <int>[1],
            ),
        ],
      );
      await model.scheduleOverlay.reconcileSync(
        previous: initialSchedule,
        fetched: remoteSchedule,
        maxWeek: 18,
      );

      await tester.pumpWidget(
        wrap(
          Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () =>
                    showSyncConflictCenterSheet(context, model: model),
                child: const Text('open-conflicts'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open-conflicts'));
      await tester.pumpAndSettle();

      expect(find.text('教务同步变动冲突 (12)'), findsOneWidget);
      final listView = tester.widget<ListView>(find.byType(ListView));
      expect(listView.shrinkWrap, isFalse);
      // 懒构建：屏外尾部第 11 条尚未挂载。
      expect(find.text('冲突课程_11'), findsNothing);

      // 点击第一条解决冲突：计数刷新为 11。
      await tester.tap(find.text('保留我的调整').first);
      await tester.pumpAndSettle();
      expect(find.text('教务同步变动冲突 (11)'), findsOneWidget);
    });

    testWidgets(
      '自定义课程抽屉分帧预热不单帧投影 30 冷周，补齐无障碍 Semantics 与 2.0x 大字号动态行高，还原原样先弹提示再关闭',
      (tester) async {
        final model = buildModel();
        addTearDown(model.dispose);
        model.hydrateForTest(
          schedule: const Schedule(
            termId: '2026-2027-1',
            maxWeeks: 30,
            entries: <ScheduleEntry>[
              ScheduleEntry(
                id: 'e_w1',
                name: '高等数学',
                teacher: '李老师',
                location: 'A101',
                day: 2,
                startPeriod: 1,
                endPeriod: 2,
                weeks: <int>[1, 25, 30],
              ),
            ],
          ),
          week: 1,
          termStart: DateTime(2026, 9, 7),
        );

        // 先给第 1 周课程加一个补丁，用于验证 _OfficialCourseEditorSheet._restore。
        final w1Item = model.scheduleState.resolvedWeekFor(1).items.first;
        await model.scheduleOverlay.upsertLessonPatch(
          LessonPatch(
            id: 'lp_restore_test',
            origin: w1Item.originAnchor!,
            location: 'C303',
            baseSnapshot: LessonSnapshot(
              week: 1,
              day: 2,
              startPeriod: 1,
              endPeriod: 2,
              name: '高等数学',
              teacher: '李老师',
              location: 'A101',
            ),
          ),
        );
        final patchedItem = model.scheduleState.resolvedWeekFor(1).items.first;
        model.scheduleState.debugResolvedWeekComputes = 0;

        await tester.pumpWidget(
          wrap(
            MediaQuery(
              data: const MediaQueryData(
                size: Size(400, 800),
                textScaler: TextScaler.linear(2.0),
              ),
              child: Builder(
                builder: (context) => Scaffold(
                  body: Column(
                    children: <Widget>[
                      ElevatedButton(
                        onPressed: () => showCustomCourseEditorSheet(
                          context,
                          model: model,
                          prefillDay: 2,
                          prefillStartPeriod: 1,
                          prefillWeek: 2,
                        ),
                        child: const Text('open-custom'),
                      ),
                      ElevatedButton(
                        onPressed: () => showOfficialCourseEditorSheet(
                          context,
                          model: model,
                          item: patchedItem,
                        ),
                        child: const Text('open-official'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );

        // 1) 打开自定义课程抽屉（30 周冷缓存）：落稳瞬间单帧不投影全部 30 周。
        final semanticsHandle = tester.ensureSemantics();
        try {
          await tester.tap(find.text('open-custom'));
          await tester.pump();
          // 仅同步计算了当前已选周（第 2 周）。
          expect(model.scheduleState.debugResolvedWeekComputes, 1);
          // 走完抽屉入场动画刚落稳第 1 帧：最多增量预热 1 个分片（4 周），绝非一次 30 周。
          await tester.pump(const Duration(milliseconds: 300));
          expect(
            model.scheduleState.debugResolvedWeekComputes,
            lessThanOrEqualTo(6),
          );

          // 等待全部分帧预热收口，2.0x 大字号下零溢出。
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(model.scheduleState.debugResolvedWeekComputes, 29);

          // 验证 _DaySelectorRow 与 _WeekGrid 无障碍 Semantics（按钮、选中态、冲突提示、可点击）。
          final tueNode = tester.getSemantics(find.bySemanticsLabel('周二'));
          expect(tueNode.flagsCollection.isButton, isTrue);
          expect(tueNode.flagsCollection.isSelected, Tristate.isTrue);
          expect(
            tueNode.getSemanticsData().hasAction(SemanticsAction.tap),
            isTrue,
          );

          final w25Node = tester.getSemantics(
            find.bySemanticsLabel('第25周，该时段有课'),
          );
          expect(w25Node.flagsCollection.isButton, isTrue);
          expect(
            w25Node.getSemanticsData().hasAction(SemanticsAction.tap),
            isTrue,
          );

          // 大字号动态行高下点击第 25 周准确命中并立即报告冲突。
          await tester.ensureVisible(find.text('25'));
          await tester.tap(find.text('25'));
          await tester.pumpAndSettle();
          expect(find.text('第25周与「高等数学」叠卡'), findsOneWidget);

          await tester.ensureVisible(find.text('取消'));
          await tester.tap(find.text('取消'));
          await tester.pumpAndSettle();
        } finally {
          semanticsHandle.dispose();
        }

        // 2) _OfficialCourseEditorSheet._restore：先弹 SnackBar 再关闭抽屉，无异常。
        await tester.tap(find.text('open-official'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('还原原样'));
        await tester.tap(find.text('还原原样'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('已还原为教务原样'), findsOneWidget);
        expect(find.text('编辑课程'), findsNothing);
        expect(model.scheduleOverlay.overlay.lessonPatches, isEmpty);
      },
    );

    testWidgets('同学期 maxWeek 动态扩缩不重建 WeekPager，扩周可续翻、缩周平滑收敛且无越界异常', (
      tester,
    ) async {
      final model = buildModel();
      addTearDown(model.dispose);
      model.hydrateForTest(
        schedule: sparseSchedule(),
        week: 16,
        termStart: DateTime(2026, 3, 2),
      );
      await model.scheduleOverlay.activateBucket(
        accountKey: 'acc',
        termId: sparseSchedule().termId,
      );

      await tester.pumpWidget(wrap(SchedulePage(model: model)));
      await tester.pumpAndSettle();

      expect(model.scheduleState.maxWeek, 16);
      expect(find.text('第 16 周'), findsOneWidget);
      expect(find.text(' / 共 16 周'), findsOneWidget);
      final initialPagerState = tester.state(find.byType(WeekPager));

      // 1) 新增第 18 周自建课使 maxWeek 16 -> 18：WeekPager 原地复用零重建，且可直接切到第 18 周。
      final added = await model.scheduleOverlay.addCustomCourse(
        name: '末周研讨',
        day: 2,
        startPeriod: 1,
        endPeriod: 2,
        weeks: const <int>[18],
      );
      await tester.pumpAndSettle();
      expect(model.scheduleState.maxWeek, 18);
      expect(
        identical(tester.state(find.byType(WeekPager)), initialPagerState),
        isTrue,
      );
      expect(find.text(' / 共 18 周'), findsOneWidget);

      model.scheduleState.goToWeek(18);
      await tester.pumpAndSettle();
      expect(find.text('第 18 周'), findsOneWidget);
      expect(find.text('末周研讨'), findsOneWidget);

      // 2) 停在第 18 周时删除该自建课使 maxWeek 18 -> 16：仍原地复用零重建，平滑收敛回第 16 周无异常。
      await model.scheduleOverlay.removeCustomCourse(added.id);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(model.scheduleState.maxWeek, 16);
      expect(model.scheduleState.week, 16);
      expect(
        identical(tester.state(find.byType(WeekPager)), initialPagerState),
        isTrue,
      );
      expect(find.text('第 16 周'), findsOneWidget);
      expect(find.text(' / 共 16 周'), findsOneWidget);
    });

    testWidgets(
      'showSemesterDatePicker 开启 restrictToTermWeeks 时禁用开学前与超 52 周日期',
      (tester) async {
        final termStart = DateTime(2026, 9, 7); // 2026-09-07 为周一（第 1 周）
        DateTime? picked;

        await tester.pumpWidget(
          wrap(
            Builder(
              builder: (context) => Scaffold(
                body: ElevatedButton(
                  onPressed: () async {
                    picked = await showSemesterDatePicker(
                      context,
                      initialDate: termStart,
                      termStart: termStart,
                      hasCourseOnDate: (_) => false,
                      restrictToTermWeeks: true,
                    );
                  },
                  child: const Text('open-restricted-calendar'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('open-restricted-calendar'));
        await tester.pumpAndSettle();
        expect(find.text('2026 年 9 月'), findsOneWidget);

        // 点击开学前日期（9 月 3 日，属于第 0 周行）：应被忽略，弹窗不关闭。
        await tester.tap(find.text('3'));
        await tester.pumpAndSettle();
        expect(picked, isNull);
        expect(find.text('2026 年 9 月'), findsOneWidget);

        // 点击开学周内日期（9 月 10 日，属于第 1 周）：应正常选中并关闭弹窗。
        await tester.tap(find.text('10'));
        await tester.pumpAndSettle();
        expect(picked, DateTime(2026, 9, 10));
        expect(find.text('2026 年 9 月'), findsNothing);
      },
    );

    testWidgets('showSemesterDatePicker 切换 4/5/6 行月份时高度固定、翻月按钮不跳动', (
      tester,
    ) async {
      // 2026-11 为 6 行，2026-12 为 5 行，2027-02 为 4 行。
      await tester.pumpWidget(
        wrap(
          Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () => showSemesterDatePicker(
                  context,
                  initialDate: DateTime(2026, 11, 15),
                  termStart: DateTime(2026, 9, 7),
                  hasCourseOnDate: (_) => false,
                ),
                child: const Text('open-fixed-height-calendar'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open-fixed-height-calendar'));
      await tester.pumpAndSettle();
      expect(find.text('2026 年 11 月'), findsOneWidget);

      final nextBtn = find.byTooltip('下个月');
      final initialTopY = tester.getTopLeft(nextBtn).dy;

      // 11 月 (6 行) -> 12 月 (5 行)
      await tester.tap(nextBtn);
      await tester.pumpAndSettle();
      expect(find.text('2026 年 12 月'), findsOneWidget);
      expect(tester.getTopLeft(nextBtn).dy, initialTopY);

      // 12 月 (5 行) -> 1 月 (5 行) -> 2 月 (4 行)
      await tester.tap(nextBtn);
      await tester.pumpAndSettle();
      await tester.tap(nextBtn);
      await tester.pumpAndSettle();
      expect(find.text('2027 年 2 月'), findsOneWidget);
      expect(tester.getTopLeft(nextBtn).dy, initialTopY);
    });
  });
}

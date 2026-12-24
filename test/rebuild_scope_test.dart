/// 状态频道隔离与 UI 重建范围验证。
///
/// 确保局部提示、刷新转圈、切周与学业更新只在各自最窄的监听区间内刷新，
/// 不会波及顶层路由外壳、[HomeShell]、[SchedulePage] 或课表格子。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qustschedule/main.dart' show pageForStatus;
import 'package:qustschedule/pages/about_page.dart';
import 'package:qustschedule/pages/academic_page.dart';
import 'package:qustschedule/pages/appearance_sheet.dart';
import 'package:qustschedule/pages/home_shell.dart';
import 'package:qustschedule/pages/reschedule_page.dart';
import 'package:qustschedule/pages/schedule_page.dart';
import 'package:qustschedule/pages/settings_page.dart';
import 'package:qustschedule/src/app_model.dart';
import 'package:qustschedule/src/preferences_repository.dart';
import 'package:qustschedule/src/schedule_engine/schedule_overlay.dart';
import 'package:qustschedule/src/schedule_service.dart';
import 'package:qustschedule/widgets/course_tile.dart';
import 'package:qustschedule/widgets/floating_dock.dart';
import 'package:qustschedule/widgets/status_popup.dart';
import 'package:qustschedule/widgets/tactile_button.dart';
import 'package:zf_academic/zf_academic_io.dart';

import 'support/fake_backend.dart';

AppModel _buildReadyModel() {
  final fake = FakeBackend();
  final model = AppModel(
    service: ScheduleService(
      credentials: InMemoryCredentialStore(),
      cookieStorage: FakeSessionRepository(),
      backendFactory: (_) => fake,
      baseUrl: 'https://jw.example.edu.cn/jwglxt',
    ),
    preferences: Preferences.inMemory(),
    schoolBaseUrl: 'https://jw.example.edu.cn/jwglxt',
  );
  model.hydrateForTest(
    schedule: sampleSchedule(),
    terms: const Terms(
      currentId: '2026-2027-1',
      items: <Term>[
        Term(id: '2026-2027-1', name: '2026-2027-1'),
        Term(id: '2025-2026-2', name: '2025-2026-2'),
      ],
    ),
    week: 1,
    termStart: DateTime(2026, 9, 7),
    exams: sampleExams(),
    grades: sampleGrades(),
  );
  return model;
}

/// 在单次动作与 pump 期间收集重建过的 Widget 类型。
Future<Set<Type>> _captureRebuiltWidgetTypes(
  WidgetTester tester,
  void Function() action,
) async {
  final rebuilt = <Type>{};
  final previous = debugOnRebuildDirtyWidget;
  debugOnRebuildDirtyWidget = (Element element, bool builtOnce) {
    rebuilt.add(element.widget.runtimeType);
    previous?.call(element, builtOnce);
  };
  try {
    action();
    await tester.pump();
  } finally {
    debugOnRebuildDirtyWidget = previous;
  }
  return rebuilt;
}

void main() {
  test('提示、刷新状态、切周与学业通道相互隔离（AppModel 非 Listenable）', () {
    final model = _buildReadyModel();
    addTearDown(model.dispose);

    expect(model, isNot(isA<Listenable>()));

    var routeCount = 0;
    var hintsCount = 0;
    var scheduleCount = 0;
    var academicCount = 0;
    var refreshCount = 0;
    var weekCount = 0;
    var prefsCount = 0;

    model.routeNotifier.addListener(() => routeCount++);
    model.hints.addListener(() => hintsCount++);
    model.scheduleState.addListener(() => scheduleCount++);
    model.academic.addListener(() => academicCount++);
    model.scheduleState.refreshingNotifier.addListener(() => refreshCount++);
    model.scheduleState.weekNotifier.addListener(() => weekCount++);
    model.prefs.prefsNotifier.addListener(() => prefsCount++);

    model.hints.showHint('更新中...', scope: HintScope.schedule);
    expect(hintsCount, 1);
    expect(routeCount, 0);
    expect(scheduleCount, 0);
    expect(academicCount, 0);
    expect(refreshCount, 0);
    expect(weekCount, 0);
    expect(prefsCount, 0);

    model.hints.clearHint();
    expect(hintsCount, 2);
    expect(routeCount, 0);

    model.scheduleState.setRefreshing(true);
    model.scheduleState.setRefreshing(false);
    expect(refreshCount, 2);
    expect(routeCount, 0);
    expect(scheduleCount, 0);

    model.scheduleState.goToWeek(2);
    expect(weekCount, 1);
    expect(routeCount, 0);
    expect(scheduleCount, 0);

    model.academic.notifyDayChanged();
    expect(academicCount, 1);
    expect(routeCount, 0);
    expect(scheduleCount, 0);
  });

  testWidgets('提示气泡、刷新转圈与切周不会重建顶层路由外壳、HomeShell、SchedulePage 或课程卡片', (
    tester,
  ) async {
    final model = _buildReadyModel();
    addTearDown(model.dispose);

    var routeBuildCount = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: ListenableBuilder(
          listenable: model.routeNotifier,
          builder: (_, _) {
            routeBuildCount++;
            return pageForStatus(model);
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    final initialRouteBuilds = routeBuildCount;
    expect(find.byType(HomeShell), findsOneWidget);
    expect(find.byType(CourseBlock), findsWidgets);

    // 1. 课表局部提示显示与清除：只更新弹窗，不重建外壳、课表页及课程卡片。
    final showScheduleHintRebuilt = await _captureRebuiltWidgetTypes(
      tester,
      () => model.hints.showHint('课表已更新', scope: HintScope.schedule),
    );
    expect(find.text('课表已更新'), findsOneWidget);
    expect(showScheduleHintRebuilt.contains(StatusPopup), isTrue);
    expect(showScheduleHintRebuilt.contains(HomeShell), isFalse);
    expect(showScheduleHintRebuilt.contains(SchedulePage), isFalse);
    expect(showScheduleHintRebuilt.contains(CourseBlock), isFalse);
    expect(showScheduleHintRebuilt.contains(AcademicPage), isFalse);
    expect(routeBuildCount, initialRouteBuilds);

    final clearHintRebuilt = await _captureRebuiltWidgetTypes(
      tester,
      model.hints.clearHint,
    );
    expect(find.text('课表已更新'), findsNothing);
    expect(clearHintRebuilt.contains(HomeShell), isFalse);
    expect(clearHintRebuilt.contains(SchedulePage), isFalse);
    expect(clearHintRebuilt.contains(CourseBlock), isFalse);
    expect(routeBuildCount, initialRouteBuilds);

    // 2. 全局提示（如学业更新气泡）：同样不触发课表页、课程卡片及顶层路由重算。
    final showGlobalHintRebuilt = await _captureRebuiltWidgetTypes(
      tester,
      () => model.hints.showAcademicUpdateHint('成绩已更新'),
    );
    expect(find.text('成绩已更新'), findsOneWidget);
    expect(showGlobalHintRebuilt.contains(HomeShell), isFalse);
    expect(showGlobalHintRebuilt.contains(SchedulePage), isFalse);
    expect(showGlobalHintRebuilt.contains(CourseBlock), isFalse);
    expect(routeBuildCount, initialRouteBuilds);
    await tester.pump(const Duration(seconds: 3));

    // 3. 刷新转圈切换：不重建顶层路由外壳、HomeShell 与课表卡片。
    final refreshRebuilt = await _captureRebuiltWidgetTypes(
      tester,
      () => model.scheduleState.setRefreshing(true),
    );
    expect(refreshRebuilt.contains(HomeShell), isFalse);
    expect(refreshRebuilt.contains(SchedulePage), isFalse);
    expect(refreshRebuilt.contains(CourseBlock), isFalse);
    expect(routeBuildCount, initialRouteBuilds);
    model.scheduleState.setRefreshing(false);
    await tester.pump();

    // 4. 切换周次：不触发顶层路由外壳或 HomeShell 重建。
    final weekRebuilt = await _captureRebuiltWidgetTypes(
      tester,
      () => model.scheduleState.goToWeek(2),
    );
    expect(weekRebuilt.contains(HomeShell), isFalse);
    expect(routeBuildCount, initialRouteBuilds);
  });

  testWidgets('打开与关闭右上角菜单、滑选菜单项及点课程看详情期间不重建无关菜单按钮或全量菜单项', (tester) async {
    final model = _buildReadyModel();
    addTearDown(model.dispose);

    await tester.pumpWidget(MaterialApp(home: HomeShell(model: model)));
    await tester.pumpAndSettle();

    final weekTriggerElement = tester.element(
      find.ancestor(
        of: find.text('第 1 周'),
        matching: find.byType(TactileSurfaceButton),
      ),
    );

    bool isInSubtree(Element candidate, Element root) {
      if (identical(candidate, root)) return true;
      var matched = false;
      candidate.visitAncestorElements((ancestor) {
        if (identical(ancestor, root)) {
          matched = true;
          return false;
        }
        return true;
      });
      return matched;
    }

    Future<
      ({Set<Type> types, int weekTriggerRebuilds, Set<String> rebuiltTexts})
    >
    captureFrames(Future<void> Function() action) async {
      final types = <Type>{};
      final rebuiltTexts = <String>{};
      var weekTriggerRebuilds = 0;
      final previous = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (Element element, bool builtOnce) {
        types.add(element.widget.runtimeType);
        final widget = element.widget;
        if (widget is Text && widget.data != null) {
          rebuiltTexts.add(widget.data!);
        }
        if (isInSubtree(element, weekTriggerElement)) {
          weekTriggerRebuilds++;
        }
        previous?.call(element, builtOnce);
      };
      try {
        await action();
      } finally {
        debugOnRebuildDirtyWidget = previous;
      }
      return (
        types: types,
        weekTriggerRebuilds: weekTriggerRebuilds,
        rebuiltTexts: rebuiltTexts,
      );
    }

    // 1. 打开右上角三点菜单并完整跑完展开动画：周次条触发按钮与课程卡片不重建。
    final openCapture = await captureFrames(() async {
      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    });
    await tester.pumpAndSettle();
    expect(find.text('校准当前周次'), findsOneWidget);
    expect(openCapture.weekTriggerRebuilds, 0);
    expect(openCapture.types.contains(HomeShell), isFalse);
    expect(openCapture.types.contains(SchedulePage), isFalse);
    expect(openCapture.types.contains(CourseBlock), isFalse);

    // 2. 在菜单内滑选时，仅切换到的目标菜单项局部刷新，未命中菜单项（如「外观」）不重建。
    final hoverGesture = await tester.startGesture(
      tester.getCenter(find.text('校准当前周次')),
    );
    await tester.pump();
    final hoverCapture = await captureFrames(() async {
      await hoverGesture.moveTo(
        tester.getCenter(find.text('教务地址').hitTestable()),
      );
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    });
    expect(hoverCapture.rebuiltTexts.contains('教务地址'), isTrue);
    expect(hoverCapture.rebuiltTexts.contains('外观'), isFalse);
    expect(hoverCapture.weekTriggerRebuilds, 0);
    // 滑出菜单外松手保持菜单打开以便下一步测试点击课程卡片。
    await hoverGesture.moveTo(const Offset(12, 300));
    await tester.pump();
    await hoverGesture.up();
    await tester.pumpAndSettle();
    expect(find.text('校准当前周次'), findsOneWidget);

    // 3. 菜单打开时直接点击课表页课程卡片：仅关闭菜单且拦截穿透（不弹出详情），
    //    收起动画帧内不重建菜单条目、周次按钮、课表页或课程块。
    final courseBlock = find.byType(CourseBlock).first;
    final courseCenter = tester.getCenter(courseBlock);
    final closeOnlyCapture = await captureFrames(() async {
      await tester.tapAt(courseCenter);
      for (var i = 0; i < 14; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    });
    await tester.pumpAndSettle();

    expect(find.text('校准当前周次'), findsNothing);
    expect(find.byType(BottomSheet), findsNothing);
    expect(closeOnlyCapture.weekTriggerRebuilds, 0);
    expect(closeOnlyCapture.types.contains(HomeShell), isFalse);
    expect(closeOnlyCapture.types.contains(SchedulePage), isFalse);
    expect(closeOnlyCapture.types.contains(CourseBlock), isFalse);
    expect(closeOnlyCapture.rebuiltTexts.contains('校准当前周次'), isFalse);
    expect(closeOnlyCapture.rebuiltTexts.contains('作息时间表'), isFalse);
    expect(closeOnlyCapture.rebuiltTexts.contains('教务地址'), isFalse);
    expect(closeOnlyCapture.rebuiltTexts.contains('外观'), isFalse);

    // 菜单关闭后再次点击课程卡片，正常弹出详情弹窗。
    await tester.tap(courseBlock);
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    Navigator.of(tester.element(find.byType(BottomSheet))).pop();
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);

    // 4. 菜单展开动画中途（60ms）直接点击课程卡片：同样只收起菜单不穿透详情，且不重建无关控件。
    await tester.tap(find.byIcon(Icons.more_horiz_rounded));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));

    final midOpenTapCapture = await captureFrames(() async {
      await tester.tapAt(courseCenter);
      for (var i = 0; i < 14; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    });
    await tester.pumpAndSettle();

    expect(find.text('校准当前周次'), findsNothing);
    expect(find.byType(BottomSheet), findsNothing);
    expect(midOpenTapCapture.weekTriggerRebuilds, 0);
    expect(midOpenTapCapture.types.contains(HomeShell), isFalse);
    expect(midOpenTapCapture.types.contains(SchedulePage), isFalse);
    expect(midOpenTapCapture.types.contains(CourseBlock), isFalse);
    expect(midOpenTapCapture.rebuiltTexts.contains('校准当前周次'), isFalse);
    expect(midOpenTapCapture.rebuiltTexts.contains('外观'), isFalse);

    // 5. 菜单打开时直接点击底部 Dock 栏：最高优先级直达切页并同步收起菜单，不波及周次按钮或课程块。
    await tester.tap(find.byIcon(Icons.more_horiz_rounded));
    await tester.pumpAndSettle();
    expect(find.text('校准当前周次'), findsOneWidget);

    final dockTapCapture = await captureFrames(() async {
      await tester.tap(
        find.descendant(
          of: find.byType(FloatingDock),
          matching: find.text('设置'),
        ),
      );
      for (var i = 0; i < 14; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    });
    await tester.pumpAndSettle();

    expect(find.text('校准当前周次'), findsNothing);
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(dockTapCapture.weekTriggerRebuilds, 0);
    expect(dockTapCapture.types.contains(SchedulePage), isFalse);
    expect(dockTapCapture.types.contains(CourseBlock), isFalse);
    expect(dockTapCapture.rebuiltTexts.contains('校准当前周次'), isFalse);
    expect(dockTapCapture.rebuiltTexts.contains('外观'), isFalse);
  });

  testWidgets('AppearanceSheet 与 ReschedulePage 仅响应 prefsNotifier，隔离无关模型通知', (
    tester,
  ) async {
    final model = _buildReadyModel();
    addTearDown(model.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Column(
              children: <Widget>[
                ElevatedButton(
                  onPressed: () => showAppearanceSheet(context, model),
                  child: const Text('open-sheet'),
                ),
                Expanded(child: ReschedulePage(model: model)),
              ],
            ),
          ),
        ),
      ),
    );

    // 1. 验证 ReschedulePage 对提示与周次通知零重建，对变更层更新正常响应。
    model.hints.showHint('无关提示', error: true);
    model.scheduleState.goToWeek(3);
    await tester.pump();
    expect(find.text('暂无调课与自定义记录'), findsOneWidget);

    await model.scheduleOverlay.addDayOverride(
      mode: DayOverrideMode.moveDate,
      startDateIso: '2026-10-01',
      targetDateIso: '2026-10-08',
    );
    await tester.pump();
    expect(find.text('暂无调课与自定义记录'), findsNothing);
    expect(find.textContaining('10月1日'), findsOneWidget);

    // 2. 打开 AppearanceSheet 后验证 Slider 渲染且可关闭清理。
    await tester.tap(find.text('open-sheet'));
    await tester.pumpAndSettle();
    final sliders = find.byType(Slider);
    expect(sliders, findsNWidgets(2));

    Navigator.of(tester.element(sliders.first)).pop();
    await tester.pumpAndSettle();
  });

  test(
    '外观滑块草稿与 setShow* 开关仅通知 appearanceNotifier（单次），不唤醒 prefsNotifier',
    () async {
      final model = _buildReadyModel();
      addTearDown(model.dispose);

      var prefsNotifies = 0;
      var appearanceNotifies = 0;
      var showExamsNotifies = 0;
      model.prefs.prefsNotifier.addListener(() => prefsNotifies++);
      model.prefs.appearanceNotifier.addListener(() => appearanceNotifies++);
      model.prefs.showExamsInScheduleNotifier.addListener(
        () => showExamsNotifies++,
      );

      model.prefs.setCellHeight(72);
      model.prefs.setCourseTextScale(1.15);
      model.prefs.setAutoFitCellHeight(true);

      expect(appearanceNotifies, 3);
      expect(prefsNotifies, 0);
      expect(showExamsNotifies, 0);

      // 切换显示字段开关：每次严格仅触发 1 次 appearanceNotifier，0 次 prefsNotifier（消除连环重建）。
      await model.prefs.setShowTeacher(false);
      await model.prefs.setShowLocation(false);
      await model.prefs.setShowScheduleRemarks(true);
      expect(appearanceNotifies, 6);
      expect(prefsNotifies, 0);
      expect(showExamsNotifies, 0);

      // 切换显示考试开关：触发 1 次 appearanceNotifier + 1 次 showExamsInScheduleNotifier，0 次 prefsNotifier。
      await model.prefs.setShowExamsInSchedule(false);
      expect(appearanceNotifies, 7);
      expect(prefsNotifies, 0);
      expect(showExamsNotifies, 1);
    },
  );

  testWidgets('在 AboutPage 与 ReschedulePage 上方弹出/关闭抽屉，下层列表页 0 重建', (
    tester,
  ) async {
    final model = _buildReadyModel();
    addTearDown(model.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Column(
              children: <Widget>[
                ElevatedButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => AboutPage(model: model),
                    ),
                  ),
                  child: const Text('open-about'),
                ),
                ElevatedButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => ReschedulePage(model: model),
                    ),
                  ),
                  child: const Text('open-reschedule'),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    // 1. AboutPage 上方弹出抽屉：AboutPage 0 重建。
    await tester.tap(find.text('open-about'));
    await tester.pumpAndSettle();
    final aboutCtx = tester.element(find.byType(AboutPage));

    final aboutRebuiltOnOpen = await _captureRebuiltWidgetTypes(tester, () {
      unawaited(
        showModalBottomSheet<void>(
          context: aboutCtx,
          builder: (_) =>
              const SizedBox(height: 120, child: Text('about-sheet')),
        ),
      );
    });
    await tester.pumpAndSettle();
    expect(aboutRebuiltOnOpen.contains(AboutPage), isFalse);

    final aboutRebuiltOnClose = await _captureRebuiltWidgetTypes(
      tester,
      () => Navigator.of(aboutCtx).pop(),
    );
    await tester.pumpAndSettle();
    expect(aboutRebuiltOnClose.contains(AboutPage), isFalse);

    Navigator.of(aboutCtx).pop();
    await tester.pumpAndSettle();

    // 2. ReschedulePage 上方弹出放假/调课抽屉：ReschedulePage 0 重建。
    await tester.tap(find.text('open-reschedule'));
    await tester.pumpAndSettle();
    final reschedCtx = tester.element(find.byType(ReschedulePage));

    final reschedRebuiltOnOpen = await _captureRebuiltWidgetTypes(tester, () {
      unawaited(
        showModalBottomSheet<void>(
          context: reschedCtx,
          builder: (_) =>
              const SizedBox(height: 120, child: Text('resched-sheet')),
        ),
      );
    });
    await tester.pumpAndSettle();
    expect(reschedRebuiltOnOpen.contains(ReschedulePage), isFalse);

    final reschedRebuiltOnClose = await _captureRebuiltWidgetTypes(
      tester,
      () => Navigator.of(reschedCtx).pop(),
    );
    await tester.pumpAndSettle();
    expect(reschedRebuiltOnClose.contains(ReschedulePage), isFalse);
  });

  testWidgets('冷启动预置 FloatingDockMetrics 消除 Frame 2 课表二次整表重建', (tester) async {
    final model = _buildReadyModel();
    addTearDown(model.dispose);

    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(
          size: Size(412, 915),
          padding: EdgeInsets.only(top: 44, bottom: 24),
          viewPadding: EdgeInsets.only(top: 44, bottom: 24),
        ),
        child: MaterialApp(home: HomeShell(model: model)),
      ),
    );
    expect(find.byType(CourseBlock), findsWidgets);

    // Frame 0 post-frame 中 FloatingDock 完成实测并回传高度：
    // 因为已同步预置同源安全区高度，Frame 1/2 不应再次重建 CourseBlock。
    final frame2Rebuilt = await _captureRebuiltWidgetTypes(tester, () {});
    expect(frame2Rebuilt.contains(CourseBlock), isFalse);
    final frame3Rebuilt = await _captureRebuiltWidgetTypes(tester, () {});
    expect(frame3Rebuilt.contains(CourseBlock), isFalse);
  });

  testWidgets('外观滑块连续拖动仅重排可见周，离屏缓存邻周拖动期 0 重建并在松手后对齐', (tester) async {
    final model = _buildReadyModel();
    addTearDown(model.dispose);
    model.hydrateForTest(
      schedule: const Schedule(
        termId: '2026-2027-1',
        maxWeeks: 8,
        entries: <ScheduleEntry>[
          ScheduleEntry(
            id: 'w1_only',
            name: '第一周专课',
            teacher: '张老师',
            location: 'A101',
            day: 1,
            startPeriod: 1,
            endPeriod: 2,
            weeks: <int>[1],
          ),
          ScheduleEntry(
            id: 'w2_only',
            name: '第二周专课',
            teacher: '李老师',
            location: 'B202',
            day: 2,
            startPeriod: 3,
            endPeriod: 4,
            weeks: <int>[2],
          ),
        ],
      ),
      week: 1,
      termStart: DateTime(2026, 9, 7),
    );

    await tester.pumpWidget(MaterialApp(home: HomeShell(model: model)));
    // 等待邻周空闲预热完成并开启 PageView allowImplicitScrolling，使第 2 周已挂载于 cacheExtent。
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('第二周专课', skipOffstage: false), findsOneWidget);

    // 打开外观面板。
    await tester.tap(find.byIcon(Icons.more_horiz_rounded));
    await tester.pumpAndSettle();
    await tester.tap(find.text('外观'));
    await tester.pumpAndSettle();

    // 拖动「课表格子高度」滑块期间监控 CourseBlock 重建：仅第 1 周重建，第 2 周 0 重建。
    final rebuiltDuringDrag = <String>{};
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (Element element, bool builtOnce) {
      final w = element.widget;
      if (w is CourseBlock) {
        rebuiltDuringDrag.add(w.entry.name);
      }
      previous?.call(element, builtOnce);
    };
    final slider = find.byType(Slider).first;
    final drag = await tester.startGesture(tester.getCenter(slider));
    try {
      await drag.moveBy(const Offset(40, 0));
      await tester.pump();
      await drag.moveBy(const Offset(40, 0));
      await tester.pump();
    } finally {
      debugOnRebuildDirtyWidget = previous;
    }
    expect(rebuiltDuringDrag.contains('第一周专课'), isTrue);
    expect(rebuiltDuringDrag.contains('第二周专课'), isFalse);

    // 松手后第 2 周执行一次补齐同步。
    final rebuiltAfterRelease = <String>{};
    final prev2 = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (Element element, bool builtOnce) {
      final w = element.widget;
      if (w is CourseBlock) {
        rebuiltAfterRelease.add(w.entry.name);
      }
      prev2?.call(element, builtOnce);
    };
    try {
      await drag.up();
      await tester.pump();
    } finally {
      debugOnRebuildDirtyWidget = prev2;
    }
    await tester.pumpAndSettle();
    expect(rebuiltAfterRelease.contains('第二周专课'), isTrue);
  });

  testWidgets('FloatingDock、StatusPopup 与回到本周按钮各自具备独立 RepaintBoundary 隔绝全屏重绘', (
    tester,
  ) async {
    final model = _buildReadyModel();
    addTearDown(model.dispose);

    await tester.pumpWidget(MaterialApp(home: HomeShell(model: model)));
    await tester.pumpAndSettle();

    // FloatingDock 内部交互胶囊区外包独立 RepaintBoundary，悬停/透镜重绘不穿透整页 HomeShell。
    final dockBoundaries = find.descendant(
      of: find.byType(FloatingDock),
      matching: find.byType(RepaintBoundary),
    );
    expect(dockBoundaries, findsAtLeastNWidgets(2));

    // StatusPopup 自带 RepaintBoundary，忙碌转圈与切换动画不穿透整页。
    final popupBoundaries = find.descendant(
      of: find.byType(StatusPopup),
      matching: find.byType(RepaintBoundary),
    );
    expect(popupBoundaries, findsAtLeastNWidgets(1));

    // 回到本周 FAB 外层自带 RepaintBoundary。
    final fabBoundary = find.ancestor(
      of: find.byKey(const ValueKey<String>('today-fab')),
      matching: find.byType(RepaintBoundary),
    );
    expect(fabBoundary, findsAtLeastNWidgets(1));
  });
}

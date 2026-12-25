/// 界面测试：课表页三点菜单、周次校准/切换与外观调节面板。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qustschedule/pages/appearance_sheet.dart'
    show debugAppearanceSheetSurfaceOpacity;
import 'package:qustschedule/pages/home_shell.dart';
import 'package:qustschedule/pages/reschedule_page.dart';
import 'package:qustschedule/pages/schedule_page.dart';
import 'package:qustschedule/pages/school_address_page.dart';
import 'package:qustschedule/pages/timetable_list_page.dart';
import 'package:qustschedule/src/preferences_repository.dart';
import 'package:qustschedule/theme/app_theme.dart';
import 'package:qustschedule/widgets/app_menu.dart';
import 'package:qustschedule/widgets/course_tile.dart';
import 'package:qustschedule/widgets/tactile_button.dart';
import 'package:zf_academic/zf_academic_io.dart';

import 'support/widget_test_helpers.dart';

void main() {
  group('课表页三点菜单', () {
    testWidgets('菜单项精简、原地变形展开几何与触发按钮隐退恢复，关闭旧版水波纹且无多余返回键', (tester) async {
      final model = buildModel();
      model.hydrateForTest(schedule: sparseSchedule(), week: 1);
      await tester.pumpWidget(wrap(SchedulePage(model: model)));
      expect(find.byType(BackButton), findsNothing);

      final triggerFinder = find.byIcon(Icons.more_horiz_rounded);
      final triggerRect = tester.getRect(triggerFinder);

      await tester.tap(triggerFinder);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 370));

      final label = find.text('其他学期课表');
      final morphBox = tester.renderObject<RenderMenuMorphBox>(
        find.byElementPredicate((e) => e.renderObject is RenderMenuMorphBox),
      );
      expect(morphBox.contentOpacity, 1);
      expect(morphBox.shellOpacity, 1);
      expect(morphBox.isSettled, isTrue);
      expect(morphBox.morphRadius, closeTo(20.0, 0.01));

      await tester.pumpAndSettle();
      expect(find.text('其他学期课表'), findsOneWidget);
      expect(find.text('校准当前周次'), findsOneWidget);
      expect(find.text('作息时间表'), findsOneWidget);
      expect(find.text('教务地址'), findsOneWidget);
      expect(find.text('外观'), findsOneWidget);
      expect(find.text('调试信息'), findsNothing);
      expect(find.text('退出登录'), findsNothing);
      expect(find.byType(BackButton), findsNothing);
      expect(find.byType(CloseButton), findsNothing);

      expect(
        TactileSurfaceButton.debugMorphOpacityOf(tester.element(triggerFinder)),
        lessThan(0.05),
      );

      final inkWell = tester.widget<InkWell>(
        find
            .ancestor(of: find.text('教务地址'), matching: find.byType(InkWell))
            .first,
      );
      expect(inkWell.splashFactory, NoSplash.splashFactory);
      expect(inkWell.splashColor, Colors.transparent);
      expect(inkWell.highlightColor, Colors.transparent);
      expect(inkWell.hoverColor, Colors.transparent);

      final card = find
          .ancestor(of: label, matching: find.byType(Material))
          .last;
      final tile = find
          .ancestor(of: label, matching: find.byType(InkWell))
          .first;
      final cardRect = tester.getRect(card);
      final tileRect = tester.getRect(tile);
      expect(tileRect.top - cardRect.top, closeTo(4.0, 0.5));
      expect((tileRect.left - cardRect.left).abs(), lessThan(1));
      expect((cardRect.right - tileRect.right).abs(), lessThan(1));
      expect(cardRect.width, greaterThanOrEqualTo(168));
      expect(tileRect.height, greaterThanOrEqualTo(46));
      expect(cardRect.contains(triggerRect.center), isTrue);

      await tester.tapAt(const Offset(12, 12));
      await tester.pumpAndSettle();
      expect(find.text('校准当前周次'), findsNothing);
      expect(
        TactileSurfaceButton.debugMorphOpacityOf(tester.element(triggerFinder)),
        1.0,
      );
    });

    testWidgets('点击导航、按住上下滑选、滑出边界松手不误选、分割线无缝吸附与长按直滑选中', (tester) async {
      final model = buildModel();
      model.hydrateForTest(schedule: sparseSchedule(), week: 1);
      await tester.pumpWidget(wrap(SchedulePage(model: model)));

      // 1. 点击菜单项进入「作息时间表」
      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.text('作息时间表').hitTestable());
      await tester.pumpAndSettle();
      expect(find.byType(TimetableListPage), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();

      // 2. 滑出边界外松手：既不选中也不关闭，回弹后仍可按住上下滑选
      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await tester.pumpAndSettle();
      final label = find.text('校准当前周次');
      final cardRect = tester.getRect(
        find.ancestor(of: label, matching: find.byType(Material)).last,
      );
      var gesture = await tester.startGesture(tester.getCenter(label));
      await gesture.moveTo(Offset(cardRect.left - 80, cardRect.center.dy));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      expect(find.text('校准当前周次'), findsOneWidget);

      // 按住从「校准当前周次」滑到「教务地址」松手选中
      gesture = await tester.startGesture(tester.getCenter(label));
      await gesture.moveTo(tester.getCenter(find.text('教务地址')));
      await tester.pump();
      expect(find.byType(SchoolAddressPage), findsNothing);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(find.byType(SchoolAddressPage), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();

      // 3. 长按右上角按钮下拉直滑入短菜单选中「教务地址」
      gesture = await tester.startGesture(
        tester.getCenter(find.byIcon(Icons.more_horiz_rounded)),
      );
      await tester.pump(const Duration(milliseconds: 220));
      await tester.pumpAndSettle();
      await gesture.moveTo(tester.getCenter(find.text('教务地址')));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      expect(find.byType(SchoolAddressPage), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();

      // 4. 滑到教务地址与外观之间的分割线上松手无缝吸附选中
      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await tester.pumpAndSettle();
      final dividerRect = tester.getRect(find.byType(Divider).last);
      gesture = await tester.startGesture(tester.getCenter(label));
      await gesture.moveTo(
        Offset(dividerRect.center.dx, dividerRect.center.dy + 0.2),
      );
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);
    });

    testWidgets('可滚动周次长菜单沿中轴线展开、左对齐紧凑窄宽、当前周次对勾常态且滚动不误选', (tester) async {
      final model = buildModel();
      model.hydrateForTest(
        schedule: Schedule(
          termId: '2026-2027-1',
          maxWeeks: 20,
          entries: sparseSchedule().entries,
        ),
        week: 3,
      );
      final lightTheme = buildLightTheme();
      final scheme = lightTheme.colorScheme;
      await tester.pumpWidget(
        MaterialApp(
          theme: lightTheme,
          home: SchedulePage(model: model),
        ),
      );
      await tester.pumpAndSettle();

      final weekTrigger = find.ancestor(
        of: find.text('第 3 周'),
        matching: find.byType(TactileSurfaceButton),
      );
      final triggerRect = tester.getRect(weekTrigger);

      await tester.tap(find.text('第 3 周'));
      await tester.pumpAndSettle();

      final menuMaterial = find
          .ancestor(of: find.text('第 2 周'), matching: find.byType(Material))
          .first;
      final menuRect = tester.getRect(menuMaterial);
      expect(menuRect.center.dx, closeTo(triggerRect.center.dx, 1.0));
      expect(menuRect.top, closeTo(triggerRect.top, 1.0));
      expect(menuRect.width, lessThan(168.0));

      final morphBox = tester.renderObject<RenderMenuMorphBox>(
        find.byElementPredicate((e) => e.renderObject is RenderMenuMorphBox),
      );
      expect(morphBox.alignment, Alignment.topCenter);

      Finder findMenuItemText(String label) =>
          find.descendant(of: menuMaterial, matching: find.text(label));

      BoxDecoration? findMenuTileDecoration(String label) {
        final textFinder = findMenuItemText(label);
        if (textFinder.evaluate().isEmpty) return null;
        final boxes = tester.widgetList<DecoratedBox>(
          find.ancestor(
            of: textFinder.first,
            matching: find.byType(DecoratedBox),
          ),
        );
        for (final box in boxes) {
          final dec = box.decoration;
          if (dec is BoxDecoration &&
              dec.borderRadius == BorderRadius.circular(14)) {
            return dec;
          }
        }
        return null;
      }

      final week3Text = findMenuItemText('第 3 周').first;
      final week5Text = findMenuItemText('第 5 周').first;
      expect(
        tester.getTopLeft(week3Text).dx - menuRect.left,
        closeTo(18.0, 1.0),
      );
      expect(
        find.descendant(
          of: menuMaterial,
          matching: find.byIcon(Icons.check_rounded),
        ),
        findsOneWidget,
      );
      expect(findMenuTileDecoration('第 3 周')!.color, Colors.transparent);
      expect(findMenuTileDecoration('第 5 周')!.color, Colors.transparent);

      // 按住「第 5 周」出现选择胶囊，然后向上滚走取消按住状态且不误切周次
      final holdGesture = await tester.startGesture(
        tester.getCenter(week5Text),
      );
      await tester.pump(const Duration(milliseconds: 150));
      final pressedDec = findMenuTileDecoration('第 5 周');
      expect(pressedDec!.color, scheme.primary.withValues(alpha: 0.11));

      await holdGesture.moveBy(const Offset(0, -140));
      await tester.pump();
      await holdGesture.up();
      await tester.pumpAndSettle();

      expect(model.scheduleState.week, 3);
      final afterScrollDec = findMenuTileDecoration('第 5 周');
      if (afterScrollDec != null) {
        expect(afterScrollDec.color, Colors.transparent);
      }

      await tester.drag(find.text('第 5 周'), const Offset(0, -230));
      await tester.pumpAndSettle();
      expect(find.text('第 12 周'), findsOneWidget);
      await tester.tap(find.text('第 12 周'));
      await tester.pumpAndSettle();
      expect(model.scheduleState.week, 12);
    });
  });

  group('外观面板', () {
    testWidgets('双滑块默认值、圆形滑柄样式、拖动实时放大课表与恢复默认', (tester) async {
      final model = buildModel();
      model.hydrateForTest(schedule: sparseSchedule(), week: 1);
      await tester.pumpWidget(wrap(SchedulePage(model: model)));
      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.text('外观'));
      await tester.pumpAndSettle();

      expect(find.text('课表格子高度'), findsOneWidget);
      expect(find.text('课程文字大小'), findsOneWidget);

      final sliders = tester.widgetList<Slider>(find.byType(Slider)).toList();
      expect(sliders, hasLength(2));
      expect(sliders.first.value, defaultCellHeight);
      expect(sliders.last.value, defaultCourseTextScale);
      expect(find.text('60'), findsOneWidget);
      expect(find.text('100%'), findsOneWidget);

      final theme = tester
          .widget<SliderTheme>(
            find
                .ancestor(
                  of: find.byType(Slider).first,
                  matching: find.byType(SliderTheme),
                )
                .first,
          )
          .data;
      expect(theme.thumbShape, isA<RoundSliderThumbShape>());
      expect(theme.tickMarkShape, SliderTickMarkShape.noTickMark);
      expect(theme.trackShape, isNot(isA<GappedSliderTrackShape>()));

      final before = tester.getSize(find.byType(CourseBlock).first);
      await tester.drag(find.byType(Slider).first, const Offset(80, 0));
      await tester.pumpAndSettle();
      expect(model.prefs.cellHeight, greaterThan(defaultCellHeight));
      expect(
        tester.widget<Slider>(find.byType(Slider).first).value,
        model.prefs.cellHeight,
      );

      await tester.drag(find.byType(Slider).last, const Offset(80, 0));
      await tester.pumpAndSettle();
      expect(model.prefs.courseTextScale, greaterThan(defaultCourseTextScale));
      expect(
        tester.getSize(find.byType(CourseBlock).first).height,
        greaterThan(before.height),
      );

      await tester.tap(find.text('恢复默认'));
      await tester.pumpAndSettle();
      expect(model.prefs.cellHeight, defaultCellHeight);
      expect(model.prefs.courseTextScale, defaultCourseTextScale);
      expect(find.textContaining('只影响课程卡片文字'), findsNothing);
    });

    testWidgets('双页签「显示」实时控制教师/地点/备注，且恢复默认仅重置当前页签', (tester) async {
      final model = buildModel();
      model.hydrateForTest(
        schedule: Schedule(
          termId: '2025-2',
          maxWeeks: 18,
          entries: sparseSchedule().entries,
          remarks: const <ScheduleRemark>[
            ScheduleRemark(
              content: '实践周统一安排',
              courseName: '工程实训',
              practical: true,
            ),
          ],
        ),
        week: 1,
      );
      await tester.pumpWidget(wrap(SchedulePage(model: model)));

      expect(find.text('张老师'), findsOneWidget);
      expect(find.text('M1-101'), findsOneWidget);
      expect(model.prefs.showScheduleRemarks, isFalse);
      expect(find.text('实践周统一安排'), findsNothing);

      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.text('外观'));
      await tester.pumpAndSettle();

      // 先改一下尺寸页签，验证切到显示页签点「恢复默认」不会把尺寸重置掉。
      await tester.drag(find.byType(Slider).first, const Offset(80, 0));
      await tester.pumpAndSettle();
      final customizedHeight = model.prefs.cellHeight;
      expect(customizedHeight, greaterThan(defaultCellHeight));

      await tester.tap(find.text('显示'));
      await tester.pumpAndSettle();

      expect(find.text('显示教师'), findsOneWidget);
      expect(find.text('显示上课地点'), findsOneWidget);
      expect(find.text('显示课表备注'), findsOneWidget);

      await tester.tap(find.text('显示教师'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('显示上课地点'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('显示课表备注'));
      await tester.pumpAndSettle();

      expect(model.prefs.showTeacher, isFalse);
      expect(model.prefs.showLocation, isFalse);
      expect(model.prefs.showScheduleRemarks, isTrue);
      expect(find.text('张老师'), findsNothing);
      expect(find.text('M1-101'), findsNothing);
      expect(find.text('实践周统一安排'), findsOneWidget);

      await tester.tap(find.text('恢复默认'));
      await tester.pumpAndSettle();
      expect(model.prefs.showTeacher, isTrue);
      expect(model.prefs.showLocation, isTrue);
      expect(model.prefs.showScheduleRemarks, isFalse);
      expect(find.text('实践周统一安排'), findsNothing);
      expect(model.prefs.cellHeight, customizedHeight);
    });

    testWidgets('自动铺满一屏、Dock 净空锁滚、矮屏保底降级以及拖动滑块透视与切回自定义', (tester) async {
      // 高屏场景：10 节 × 60px = 600px，在 920px 视口中完全装得进 Dock 上方净空。
      tester.view.physicalSize = const Size(420, 920);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final model = buildModel();
      model.hydrateForTest(schedule: sparseSchedule(), week: 1);
      await tester.pumpWidget(wrap(HomeShell(model: model)));
      await tester.pumpAndSettle();

      SingleChildScrollView scheduleScrollView() =>
          tester.widget<SingleChildScrollView>(
            find.descendant(
              of: find.byType(SchedulePage),
              matching: find.byType(SingleChildScrollView),
            ),
          );

      // 无备注且刚好不触及 Dock：应锁死不可滚动且底部不追加额外滚动留白。
      expect(scheduleScrollView().physics, isA<NeverScrollableScrollPhysics>());
      expect(scheduleScrollView().padding, EdgeInsets.zero);

      // 打开外观面板并开启「自动铺满」
      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.text('外观'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('自动铺满'));
      await tester.pumpAndSettle();
      expect(model.prefs.autoFitCellHeight, isTrue);
      expect(scheduleScrollView().physics, isA<NeverScrollableScrollPhysics>());

      // 按住拖动格子高度滑块：进入透视态（背景层整体平滑淡出至 0）且自动退出「自动铺满」。
      final sliderFinder = find.byType(Slider).first;
      final sliderCenter = tester.getCenter(sliderFinder);
      final drag = await tester.startGesture(sliderCenter);
      await drag.moveBy(const Offset(50, 0));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 110));

      expect(model.prefs.autoFitCellHeight, isFalse);
      double surfaceOpacity() => debugAppearanceSheetSurfaceOpacity(
        tester.widget(
          find.byKey(const ValueKey<String>('appearance-sheet-surface')),
        ),
      )!;
      expect(surfaceOpacity(), inExclusiveRange(0.0, 1.0));

      await tester.pump(const Duration(milliseconds: 180));
      expect(surfaceOpacity(), closeTo(0.0, 0.01));

      await drag.up();
      await tester.pumpAndSettle();
      expect(surfaceOpacity(), closeTo(1.0, 0.01));

      // 极端矮屏开启「自动铺满」：触底 minCellHeight 保底并自然降级为可滚动。
      await tester.tap(find.text('自动铺满'));
      await tester.pumpAndSettle();
      tester.view.physicalSize = const Size(420, 520);
      await tester.pumpAndSettle();
      expect(scheduleScrollView().physics, isNull);
      expect(scheduleScrollView().padding, isNot(EdgeInsets.zero));
    });

    testWidgets('外观滑块拖动中被强制 pop 关闭不触发 widget tree locked 异常', (tester) async {
      final model = buildModel();
      model.hydrateForTest(
        schedule: Schedule(
          termId: '2025-2',
          maxWeeks: 18,
          entries: sparseSchedule().entries,
        ),
        week: 1,
      );
      await tester.pumpWidget(wrap(SchedulePage(model: model)));
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.text('外观'));
      await tester.pumpAndSettle();

      final sliderFinder = find.byType(Slider).first;
      final drag = await tester.startGesture(tester.getCenter(sliderFinder));
      await drag.moveBy(const Offset(45, 0));
      await tester.pump();

      // 拖动尚未松手时直接通过 Navigator 强制关闭抽屉（模拟物理返回键 / 外部 pop）。
      Navigator.of(tester.element(sliderFinder)).pop();
      await tester.pumpAndSettle();
      await drag.up();
      await tester.pump();

      expect(tester.takeException(), isNull);
    });

    testWidgets('调课与日程弹出独立二级菜单窗口：从按钮原地升起、向左变宽、箭头旋转、点外部逐级收起、选子项全关', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final model = buildModel();
      model.hydrateForTest(schedule: sparseSchedule(), week: 1);
      await tester.pumpWidget(wrap(HomeShell(model: model)));
      await tester.pumpAndSettle();

      Finder morphBoxes() => find.byElementPredicate(
        (e) => e is RenderObjectElement && e.renderObject is RenderMenuMorphBox,
      );

      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await tester.pumpAndSettle();

      expect(morphBoxes(), findsOneWidget);
      expect(find.text('调课与日程'), findsOneWidget);
      expect(find.text('添加课程 / 日程'), findsNothing);
      final primaryRect = tester.getRect(morphBoxes().first);
      final primaryLabelLeft = tester.getRect(find.text('调课与日程')).left;
      final primaryArrowCenterX = tester
          .getCenter(find.byIcon(Icons.chevron_right_rounded).last)
          .dx;

      // 1. 点击「调课与日程」：一级菜单微微后退保留，独立二级菜单复用 _AppMenu 原地升起变形
      await tester.tap(find.text('调课与日程'));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));
      expect(morphBoxes(), findsNWidgets(2));
      final midHeight = tester
          .renderObject<RenderMenuMorphBox>(morphBoxes().last)
          .morphRect
          .height;
      // 展开动画中途（含弹簧过冲期）：右侧箭头水平坐标保持固定，仅原地旋转
      for (final stepMs in const <int>[0, 30, 60, 90]) {
        if (stepMs > 0) {
          await tester.pump(Duration(milliseconds: stepMs));
        }
        final midArrowCenterX = tester
            .getCenter(find.byIcon(Icons.chevron_right_rounded).last)
            .dx;
        expect(
          (midArrowCenterX - primaryArrowCenterX).abs(),
          lessThan(0.5),
          reason: '展开途中箭头不应随卡片左右位移 (step=${stepMs}ms)',
        );
      }

      await tester.pumpAndSettle();

      expect(morphBoxes(), findsNWidgets(2));
      expect(find.text('外观'), findsOneWidget);
      expect(find.text('添加课程 / 日程'), findsOneWidget);
      expect(find.text('放假 / 整天调课'), findsOneWidget);
      expect(find.text('管理全部修改'), findsOneWidget);

      final secondaryRect = tester.getRect(morphBoxes().last);
      expect(secondaryRect.height, greaterThan(midHeight));
      // 二级菜单窗口右缘与一级菜单对齐，向左变宽、向下展开
      expect(secondaryRect.width, greaterThan(primaryRect.width));
      expect((secondaryRect.right - primaryRect.right).abs(), lessThan(2.0));
      expect(secondaryRect.left, lessThan(primaryRect.left));
      // 二级菜单顶部的「调课与日程」文字随窗口变宽向左移动，右侧箭头水平固定且旋转 90°（0.25 圈）
      final secondaryLabelLeft = tester.getRect(find.text('调课与日程').last).left;
      expect(secondaryLabelLeft, lessThan(primaryLabelLeft));
      final settledArrowCenterX = tester
          .getCenter(find.byIcon(Icons.chevron_right_rounded).last)
          .dx;
      expect((settledArrowCenterX - primaryArrowCenterX).abs(), lessThan(0.5));
      final arrowTransition = tester.widget<RotationTransition>(
        find.byType(RotationTransition).last,
      );
      expect(arrowTransition.turns.value, closeTo(0.25, 0.01));

      // 2. 点击菜单外空白：只收起二级菜单，一级菜单保持打开！收起途中箭头水平仍保持固定
      await tester.tapAt(const Offset(20, 200));
      await tester.pump(const Duration(milliseconds: 30));
      if (find.byIcon(Icons.chevron_right_rounded).evaluate().length >= 2) {
        final closingArrowCenterX = tester
            .getCenter(find.byIcon(Icons.chevron_right_rounded).last)
            .dx;
        expect(
          (closingArrowCenterX - primaryArrowCenterX).abs(),
          lessThan(0.5),
          reason: '收起途中箭头不应随卡片左右位移',
        );
      }
      await tester.pumpAndSettle();
      expect(morphBoxes(), findsOneWidget);
      expect(find.text('添加课程 / 日程'), findsNothing);
      expect(find.text('外观'), findsOneWidget);

      // 3. 再次展开二级菜单，点击后退的一级菜单区域：同样只收起二级菜单
      await tester.tap(find.text('调课与日程'));
      await tester.pumpAndSettle();
      expect(morphBoxes(), findsNWidgets(2));
      await tester.tapAt(tester.getCenter(find.text('校准当前周次')));
      await tester.pumpAndSettle();
      expect(morphBoxes(), findsOneWidget);

      // 4. 再次展开二级菜单，点击顶部「调课与日程」按钮：只收起二级菜单
      await tester.tap(find.text('调课与日程'));
      await tester.pumpAndSettle();
      expect(morphBoxes(), findsNWidgets(2));
      await tester.tap(find.text('调课与日程').last);
      await tester.pumpAndSettle();
      expect(morphBoxes(), findsOneWidget);

      // 5. 再点菜单外空白：此时才关闭一级菜单
      await tester.tapAt(const Offset(20, 200));
      await tester.pumpAndSettle();
      expect(morphBoxes(), findsNothing);

      // 6. 重新打开两级菜单并点击子项「管理全部修改」：两级菜单同时关闭并跳转管理页
      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.text('调课与日程'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('管理全部修改'));
      await tester.pumpAndSettle();
      expect(morphBoxes(), findsNothing);
      expect(find.byType(ReschedulePage), findsOneWidget);
    });

    testWidgets('周课表显示考试：默认开启、外观开关、地点联动、兜底条与详情抽屉', (tester) async {
      final termStart = DateTime(2026, 8, 31); // 第 1 周周一
      final model = buildModel();
      model.hydrateForTest(
        schedule: const Schedule(
          termId: '2026-2027-1',
          maxWeeks: 18,
          entries: <ScheduleEntry>[],
        ),
        termStart: termStart,
        week: 1,
      );
      model.academic.hydrateForTest(
        termId: '2026-2027-1',
        exams: <ExamItem>[
          // 正常对齐 1-2 节
          ExamItem(
            courseName: '线性代数',
            examType: '期末考试',
            examForm: '闭卷',
            startTime: DateTime(2026, 9, 1, 8, 30),
            endTime: DateTime(2026, 9, 1, 10, 30),
            campus: '崂山校区',
            classroom: '崂山校区 弘毅楼201',
            seatNumber: '15',
          ),
          // 午休时段：无法吸附节次，应进入顶部兜底条
          ExamItem(
            courseName: '口语面试',
            startTime: DateTime(2026, 9, 2, 12, 15),
            endTime: DateTime(2026, 9, 2, 13, 15),
            classroom: '外语楼301',
          ),
          // 缺结束时刻：不完整考试不应显示
          ExamItem(courseName: '待定考试', startTime: DateTime(2026, 9, 3, 8, 30)),
        ],
      );

      await tester.pumpWidget(wrap(SchedulePage(model: model)));
      await tester.pumpAndSettle();

      // 1. 仅考试的空课周不显示「没有课」，且默认显示考试与考场座号
      expect(find.text('第 1 周没有课'), findsNothing);
      expect(find.text('线性代数'), findsOneWidget);
      expect(find.text('08:30-10:30'), findsOneWidget);
      expect(find.text('弘毅楼201 · 15座'), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('unplaced-exams-banner')),
        findsOneWidget,
      );
      expect(find.textContaining('口语面试'), findsOneWidget);
      expect(find.text('待定考试'), findsNothing);

      // 2. 点击考试卡片打开只读考试详情抽屉
      await tester.tap(find.text('线性代数'));
      await tester.pumpAndSettle();
      expect(find.text('考试时间'), findsOneWidget);
      expect(find.text('15号'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      // 3. 关闭「显示上课地点」联动隐藏考试考场与座号
      await model.prefs.setShowLocation(false);
      await tester.pumpAndSettle();
      expect(find.text('弘毅楼201 · 15座'), findsNothing);
      expect(find.text('08:30-10:30'), findsOneWidget);

      // 4. 在外观面板「显示」页签关闭「显示考试」→ 隐藏考试并回归空周占位
      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.text('外观'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('显示'));
      await tester.pumpAndSettle();
      expect(find.text('显示考试'), findsOneWidget);
      await tester.tap(find.text('显示考试'));
      await tester.pumpAndSettle();
      expect(model.prefs.showExamsInSchedule, isFalse);
      expect(find.text('线性代数'), findsNothing);
      expect(
        find.byKey(const ValueKey<String>('unplaced-exams-banner')),
        findsNothing,
      );

      // 5. 恢复默认重新开启「显示考试」
      await tester.tap(find.text('恢复默认'));
      await tester.pumpAndSettle();
      expect(model.prefs.showExamsInSchedule, isTrue);
      expect(find.text('线性代数'), findsOneWidget);
    });
  });
}

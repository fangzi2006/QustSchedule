/// 界面测试：课表页三点菜单、周次校准/切换与外观调节面板。
library;

import 'package:flutter/gestures.dart'
    show PointerDeviceKind, PointerScrollEvent, kSecondaryButton;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qustschedule/pages/academic_page.dart';
import 'package:qustschedule/pages/appearance_sheet.dart'
    show debugAppearanceSheetSurfaceOpacity;
import 'package:qustschedule/pages/home_shell.dart';
import 'package:qustschedule/pages/reschedule_page.dart';
import 'package:qustschedule/pages/schedule_page.dart';
import 'package:qustschedule/pages/school_address_page.dart';
import 'package:qustschedule/pages/settings_page.dart';
import 'package:qustschedule/pages/timetable_list_page.dart';
import 'package:qustschedule/src/preferences_repository.dart';
import 'package:qustschedule/theme/app_theme.dart';
import 'package:qustschedule/widgets/app_menu.dart';
import 'package:qustschedule/widgets/course_tile.dart';
import 'package:qustschedule/widgets/floating_dock.dart';
import 'package:qustschedule/widgets/tactile_button.dart';
import 'package:qustschedule/widgets/week_pager.dart' show WeekPager;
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

    testWidgets(
      '展开中途（60ms / 20ms / 16ms）打断关闭时菜单卡片与触发按钮平滑收起，且未展开到的目标占位框区域点击仅关菜单',
      (tester) async {
        final model = buildModel();
        model.hydrateForTest(schedule: sparseSchedule(), week: 1);
        await tester.pumpWidget(wrap(HomeShell(model: model)));
        await tester.pumpAndSettle();

        final triggerFinder = find.byIcon(Icons.more_horiz_rounded);

        RenderMenuMorphBox menuMorphBox() =>
            tester.renderObject<RenderMenuMorphBox>(
              find.byElementPredicate(
                (e) => e.renderObject is RenderMenuMorphBox,
              ),
            );
        double shellOpacity() => menuMorphBox().shellOpacity;
        double cardScale() => menuMorphBox().contentScale;
        double triggerOpacity() => TactileSurfaceButton.debugMorphOpacityOf(
          tester.element(triggerFinder),
        );

        // 先测完整菜单终态矩形，验证 20ms 展开初期点击视觉卡片外、目标占位框内仅关闭菜单不误触
        await tester.tap(triggerFinder);
        await tester.pumpAndSettle();
        final fullCardRect = tester.getRect(
          find
              .ancestor(of: find.text('调课与日程'), matching: find.byType(Material))
              .last,
        );
        await tester.tapAt(const Offset(20, 200));
        await tester.pumpAndSettle();

        await tester.tap(triggerFinder);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 20));
        final morphedCardRect = tester.getRect(
          find
              .ancestor(of: find.text('调课与日程'), matching: find.byType(Material))
              .last,
        );
        final probePoint = Offset(
          fullCardRect.left + 12,
          fullCardRect.bottom - 12,
        );
        expect(fullCardRect.contains(probePoint), isTrue);
        expect(morphedCardRect.contains(probePoint), isFalse);
        await tester.tapAt(probePoint);
        await tester.pumpAndSettle();
        expect(find.text('调课'), findsNothing);
        expect(find.byType(ReschedulePage), findsNothing);

        // 1. 60ms 中途打断：平滑缩回
        await tester.tap(triggerFinder);
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));

        final scaleAt60 = cardScale();
        final triggerAt60 = triggerOpacity();
        expect(scaleAt60, inInclusiveRange(0.60, 0.95));
        expect(shellOpacity(), closeTo(1.0, 0.01));
        expect(triggerAt60, lessThan(0.30));

        await tester.tapAt(const Offset(20, 200));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 64));
        expect(find.text('校准当前周次'), findsOneWidget);
        expect(cardScale(), lessThan(scaleAt60 - 0.10));
        expect(triggerOpacity(), greaterThan(triggerAt60));

        await tester.pumpAndSettle();
        expect(find.text('校准当前周次'), findsNothing);
        expect(triggerOpacity(), 1.0);

        // 2. 极早期（20ms）打断与系统返回键（50ms）打断
        await tester.tap(triggerFinder);
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 20));
        final opacityAt20 = shellOpacity();
        await tester.tapAt(const Offset(20, 200));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 16));
        expect(shellOpacity(), greaterThan(opacityAt20 * 0.75));
        await tester.pumpAndSettle();

        await tester.tap(triggerFinder);
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        await Navigator.of(tester.element(find.byType(HomeShell))).maybePop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 56));
        expect(find.text('校准当前周次'), findsOneWidget);
        await tester.pumpAndSettle();
        expect(find.text('校准当前周次'), findsNothing);

        // 3. 16ms 打断、关闭途中重开再打断
        await tester.tap(triggerFinder);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 16));
        await tester.tapAt(const Offset(20, 200));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 48));
        expect(find.text('校准当前周次'), findsOneWidget);

        await tester.tap(triggerFinder);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 40));
        await tester.tapAt(const Offset(20, 200));
        await tester.pumpAndSettle();
        expect(find.text('校准当前周次'), findsNothing);
        expect(triggerOpacity(), 1.0);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('长按拖出与可滚动周次长菜单及拖动/点击 Dock 在展开或打开时打断均平滑收起且直接切页', (tester) async {
      final model = buildModel();
      model.hydrateForTest(
        schedule: Schedule(
          termId: '2026-2027-1',
          maxWeeks: 20,
          entries: sparseSchedule().entries,
        ),
        week: 1,
      );
      await tester.pumpWidget(wrap(HomeShell(model: model)));
      await tester.pumpAndSettle();

      final moreTrigger = find.byIcon(Icons.more_horiz_rounded);
      final weekTrigger = find.text('第 1 周');

      double triggerOpacityOf(Finder finder) =>
          TactileSurfaceButton.debugMorphOpacityOf(tester.element(finder));

      // 1. 长按交接展开途中被返回键打断
      final holdPos = tester.getCenter(moreTrigger);
      final dragOpen = await tester.startGesture(holdPos);
      await tester.pump(const Duration(milliseconds: 250));
      await dragOpen.moveTo(const Offset(24, 240));
      await tester.pump(const Duration(milliseconds: 20));
      expect(find.text('校准当前周次'), findsOneWidget);

      await Navigator.of(tester.element(find.byType(HomeShell))).maybePop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 48));
      expect(find.text('校准当前周次'), findsOneWidget);
      await dragOpen.up();
      await tester.pumpAndSettle();
      expect(find.text('校准当前周次'), findsNothing);
      expect(triggerOpacityOf(moreTrigger), 1.0);

      // 2. 下拉交接快速抬起后不卡死 _activePointer
      final quickRelease = await tester.startGesture(holdPos);
      await quickRelease.moveBy(const Offset(0, 18));
      await quickRelease.up();
      await tester.pumpAndSettle();
      expect(find.text('校准当前周次'), findsOneWidget);
      await tester.tapAt(const Offset(20, 200));
      await tester.pumpAndSettle();
      expect(find.text('校准当前周次'), findsNothing);

      // 3. 可滚动 20 周长菜单在 50ms 展开中途点外部打断
      await tester.tap(weekTrigger);
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('第 2 周'), findsOneWidget);
      await tester.tapAt(const Offset(20, 200));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 48));
      expect(find.text('第 2 周'), findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.text('第 2 周'), findsNothing);
      expect(triggerOpacityOf(weekTrigger), 1.0);

      // 4. 菜单展开中途或已打开时直接拖动/点击 FloatingDock 切页并同步收起菜单
      final dock = find.byType(FloatingDock);
      final dockSchedule = tester.getCenter(
        find.descendant(of: dock, matching: find.text('课表')),
      );
      final dockAcademic = tester.getCenter(
        find.descendant(of: dock, matching: find.text('学业')),
      );
      final dockSettings = tester.getCenter(
        find.descendant(of: dock, matching: find.text('设置')),
      );

      await tester.tap(moreTrigger);
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      final dockDrag = await tester.startGesture(dockSchedule);
      await tester.pump(const Duration(milliseconds: 16));
      await dockDrag.moveTo(dockSettings);
      await tester.pump(const Duration(milliseconds: 32));
      expect(find.text('校准当前周次'), findsOneWidget);
      await dockDrag.up();
      await tester.pumpAndSettle();
      expect(find.text('校准当前周次'), findsNothing);
      expect(shellPagePosition(tester), 2);
      expect(find.byType(SettingsPage), findsOneWidget);

      await tester.tapAt(dockSchedule);
      await tester.pumpAndSettle();
      await tester.tap(moreTrigger);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(dockAcademic);
      await tester.pumpAndSettle();
      expect(find.text('校准当前周次'), findsNothing);
      expect(shellPagePosition(tester), 1);
      expect(find.byType(AcademicPage), findsOneWidget);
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

    testWidgets('外部遮罩拦截与二级页/非不透明路由隔离：点卡片或外部仅关菜单，Dock 边缘橡皮筋收起菜单', (
      tester,
    ) async {
      final model = buildModel();
      model.hydrateForTest(schedule: sparseSchedule(), week: 1);
      await tester.pumpWidget(wrap(HomeShell(model: model)));
      await tester.pumpAndSettle();

      // 1. 菜单展开或动画中途点击课程卡片、横向翻周、点翻周箭头：只关闭菜单不穿透触发
      final courseCenter = tester.getCenter(find.byType(CourseBlock).first);
      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await tester.pumpAndSettle();
      await tester.tapAt(courseCenter);
      await tester.pumpAndSettle();
      expect(find.text('校准当前周次'), findsNothing);
      expect(find.byType(BottomSheet), findsNothing);

      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(courseCenter);
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);

      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await tester.pumpAndSettle();
      await tester.flingFrom(
        tester.getCenter(find.byType(WeekPager).first),
        const Offset(-300, 0),
        800,
      );
      await tester.pumpAndSettle();
      expect(model.scheduleState.week, 1);

      // 2. 从 Dock 左侧向外拖动触发边缘橡皮筋：菜单收起且无异常
      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await tester.pumpAndSettle();
      final dockSchedulePos = tester.getCenter(
        find.descendant(
          of: find.byType(FloatingDock),
          matching: find.text('课表'),
        ),
      );
      final dockSettingsPos = tester.getCenter(
        find.descendant(
          of: find.byType(FloatingDock),
          matching: find.text('设置'),
        ),
      );
      final edgeDrag = await tester.startGesture(dockSchedulePos);
      await edgeDrag.moveBy(const Offset(-90, 0));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 180));
      await tester.pump();
      expect(find.text('校准当前周次'), findsNothing);
      await edgeDrag.up();
      await tester.pumpAndSettle();
      expect(shellPagePosition(tester), 0);

      // 3. 二级页面与非不透明浮层路由展开菜单时点击底层 Dock 坐标位置仍拦截
      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.text('作息时间表').hitTestable());
      await tester.pumpAndSettle();
      expect(find.byType(TimetableListPage), findsOneWidget);

      await tester.tap(find.byIcon(Icons.more_vert_rounded).first);
      await tester.pumpAndSettle();
      expect(find.text('至少保留一张'), findsOneWidget);
      await tester.tapAt(dockSettingsPos);
      await tester.pumpAndSettle();
      expect(find.text('至少保留一张'), findsNothing);
      expect(find.byType(TimetableListPage), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(shellPagePosition(tester), 0);

      final nav = Navigator.of(tester.element(find.byType(HomeShell)));
      nav.push<void>(
        PageRouteBuilder<void>(
          opaque: false,
          pageBuilder: (_, _, _) => Scaffold(
            backgroundColor: Colors.transparent,
            appBar: AppBar(
              actions: <Widget>[
                TactileSurfaceButton(
                  minSize: const Size(36, 36),
                  onMenuOpen: (ctx, ptr) {
                    showAppMenu<String>(
                      context: ctx,
                      dragPointer: ptr,
                      items: const <AppMenuItem<String>>[
                        AppMenuItem<String>(value: 'x', label: '浮层菜单项'),
                      ],
                      onSelected: (_) {},
                    );
                  },
                  child: const SizedBox(
                    width: 36,
                    height: 36,
                    child: Icon(Icons.more_vert_rounded),
                  ),
                ),
              ],
            ),
            body: const SizedBox.expand(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.more_vert_rounded));
      await tester.pumpAndSettle();
      expect(find.text('浮层菜单项'), findsOneWidget);
      await tester.tapAt(dockSettingsPos);
      await tester.pumpAndSettle();
      expect(find.text('浮层菜单项'), findsNothing);
      expect(shellPagePosition(tester), 0);
    });

    testWidgets('桌面端悬停、滚轮与右键交互：菜单外拦截悬停与滚动，Dock 悬停与点击仍保持最高优先级', (tester) async {
      final model = buildModel();
      model.hydrateForTest(schedule: sparseSchedule(), week: 1);
      await tester.pumpWidget(wrap(HomeShell(model: model)));
      await tester.pumpAndSettle();

      final scheduleScroll = tester.state<ScrollableState>(
        find.descendant(
          of: find.byType(SchedulePage),
          matching: find.byWidgetPredicate(
            (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
          ),
        ),
      );
      final initialScrollOffset = scheduleScroll.position.pixels;

      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await tester.pumpAndSettle();
      expect(find.text('校准当前周次'), findsOneWidget);

      final mouse = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
        pointer: 41,
      );
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: Offset.zero);
      await tester.pump();

      final gridCenter = tester.getCenter(find.byType(WeekPager).first);
      await mouse.moveTo(gridCenter);
      await tester.pump();
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: gridCenter,
          scrollDelta: const Offset(0, 180),
        ),
      );
      await tester.pumpAndSettle();
      expect(scheduleScroll.position.pixels, initialScrollOffset);
      expect(find.text('校准当前周次'), findsOneWidget);

      double dockScale() => tester
          .widgetList<Transform>(
            find.descendant(
              of: find.byType(FloatingDock),
              matching: find.byType(Transform),
            ),
          )
          .last
          .transform
          .getMaxScaleOnAxis();
      final dockScaleBefore = dockScale();

      final dockSettingsPos = tester.getCenter(
        find.descendant(
          of: find.byType(FloatingDock),
          matching: find.text('设置'),
        ),
      );
      await mouse.moveTo(dockSettingsPos);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expect(dockScale(), greaterThan(dockScaleBefore));
      expect(find.text('校准当前周次'), findsOneWidget);

      final secondaryMouse = TestPointer(42, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(
        secondaryMouse.down(
          tester.getCenter(find.text('校准当前周次')),
          buttons: kSecondaryButton,
        ),
      );
      await tester.sendEventToBinding(secondaryMouse.up());
      await tester.pumpAndSettle();
      expect(find.text('校准当前周次'), findsOneWidget);

      await tester.sendEventToBinding(
        secondaryMouse.down(
          tester.getCenter(find.byType(CourseBlock).first),
          buttons: kSecondaryButton,
        ),
      );
      await tester.sendEventToBinding(secondaryMouse.up());
      await tester.pumpAndSettle();
      expect(find.text('校准当前周次'), findsNothing);
      expect(find.byType(BottomSheet), findsNothing);

      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await tester.pumpAndSettle();
      await mouse.down(dockSettingsPos);
      await tester.pump();
      await mouse.up();
      await tester.pumpAndSettle();
      expect(find.text('校准当前周次'), findsNothing);
      expect(shellPagePosition(tester), 2);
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

    testWidgets('自动铺满下仅按住滑柄不拖动保持自动铺满，且无课空周也能准确上报自动铺满高度', (tester) async {
      // 930px 视口扣除顶栏、表头与 Dock 后，10 节自动铺满行高恰好落到偶数刻度（74px），
      // 便于验证按住滑柄不拖动松手时（只触发 onChangeStart/onChangeEnd）不会退出自动铺满或跳回旧值。
      tester.view.physicalSize = const Size(420, 930);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // 第 18 周为空周（sparseSchedule 仅第 1 周有课），冷启动直接停在空周。
      final model = buildModel();
      model.prefs.setCellHeight(90);
      model.hydrateForTest(schedule: sparseSchedule(), week: 18);
      await tester.pumpWidget(wrap(HomeShell(model: model)));
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.text('外观'));
      await tester.pumpAndSettle();

      // 空周下开启「自动铺满」：应立刻上报视口真实均分高度，而非停留在初始 90。
      await tester.tap(find.text('自动铺满'));
      await tester.pumpAndSettle();
      expect(model.prefs.autoFitCellHeight, isTrue);
      final heightSlider = tester.widget<Slider>(find.byType(Slider).first);
      expect(heightSlider.value, isNot(90.0));
      expect(heightSlider.value, greaterThan(minCellHeight));
      expect(heightSlider.value % 2, 0);

      // 在滑柄当前位置按下后不移动直接松手：不应意外退出「自动铺满」或跳回 90。
      // Slider overlayRadius=18、trackHeight=10，离散轨道左右各缩进 18 + 5 = 23。
      final sliderFinder = find.byType(Slider).first;
      final sliderRect = tester.getRect(sliderFinder);
      final fraction =
          (heightSlider.value - minCellHeight) /
          (maxCellHeight - minCellHeight);
      final thumbCenter = Offset(
        sliderRect.left + 23 + (sliderRect.width - 46) * fraction,
        sliderRect.center.dy,
      );
      final press = await tester.startGesture(thumbCenter);
      await tester.pump(const Duration(milliseconds: 80));
      await press.up();
      await tester.pumpAndSettle();

      expect(model.prefs.autoFitCellHeight, isTrue);
      expect(model.prefs.cellHeight, 90.0);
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

    testWidgets('长按停留自动展开二级菜单并连续滑选子项，滑出边界松手不误选', (tester) async {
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

      // 1. 打开一级菜单后按住「调课与日程」不放停留 400ms → 自动展开二级菜单，
      //    若此时直接松手应保持二级菜单展开（不瞬间又收起）
      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await tester.pumpAndSettle();
      final hold = await tester.startGesture(
        tester.getCenter(find.text('调课与日程')),
      );
      await tester.pump(const Duration(milliseconds: 420));
      await tester.pumpAndSettle();
      expect(morphBoxes(), findsNWidgets(2));
      await hold.up();
      await tester.pumpAndSettle();
      expect(morphBoxes(), findsNWidgets(2));

      // 2. 在二级菜单内按下并滑出菜单外松手：取消选中，保持二级菜单打开
      final slideOut = await tester.startGesture(
        tester.getCenter(find.text('管理全部修改')),
      );
      await tester.pump(const Duration(milliseconds: 20));
      await slideOut.moveTo(const Offset(40, 260));
      await tester.pump(const Duration(milliseconds: 20));
      await slideOut.up();
      await tester.pumpAndSettle();
      expect(morphBoxes(), findsNWidgets(2));
      expect(find.byType(ReschedulePage), findsNothing);

      // 3. 收起二级菜单后，按住「调课与日程」停留自动展开并直接下滑到「管理全部修改」松手直达
      await tester.tap(find.text('调课与日程').last);
      await tester.pumpAndSettle();
      expect(morphBoxes(), findsOneWidget);

      final dwellSlide = await tester.startGesture(
        tester.getCenter(find.text('调课与日程')),
      );
      await tester.pump(const Duration(milliseconds: 420));
      await tester.pumpAndSettle();
      expect(morphBoxes(), findsNWidgets(2));
      await dwellSlide.moveTo(tester.getCenter(find.text('管理全部修改')));
      await tester.pump(const Duration(milliseconds: 20));
      await dwellSlide.up();
      await tester.pumpAndSettle();
      expect(find.byType(ReschedulePage), findsOneWidget);
    });

    testWidgets('按住放大态触发二级菜单：首帧严格对齐一级菜单实时放大行位且继承缩放，收起落回静止行位', (tester) async {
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

      final restRowTop = tester.getRect(find.text('调课与日程')).top;

      // 按住「调课与日程」300ms：一级菜单进入按压放大态，底部行明显下移且变宽
      final hold = await tester.startGesture(
        tester.getCenter(find.text('调课与日程')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      final primaryMorphBefore = tester.renderObject<RenderMenuMorphBox>(
        morphBoxes().first,
      );
      final liftedScale = primaryMorphBefore.contentScale;
      expect(liftedScale, greaterThan(1.02));
      final liftedLabelRect = tester.getRect(find.text('调课与日程'));
      final liftedPrimaryMorphGlobal = primaryMorphBefore.morphRect.shift(
        primaryMorphBefore.localToGlobal(Offset.zero),
      );
      expect(liftedLabelRect.top, greaterThan(restRowTop + 4.0));

      // 再停留 80ms（共 380ms）触发二级菜单，连续 pump 2 帧完成第 0 帧测量并进入首帧可见绘制
      await tester.pump(const Duration(milliseconds: 80));
      await tester.pump();
      await tester.pump();
      expect(morphBoxes(), findsNWidgets(2));

      final secondaryMorph = tester.renderObject<RenderMenuMorphBox>(
        morphBoxes().last,
      );
      final secondaryFirstGlobal = secondaryMorph.morphRect.shift(
        secondaryMorph.localToGlobal(Offset.zero),
      );
      final secondaryFirstLabelRect = tester.getRect(find.text('调课与日程').last);

      // 二级菜单首帧左右缘与一级菜单放大态严格对齐，文字顶缘无向上跳变，且继承放大倍率
      expect(
        (secondaryFirstGlobal.left - liftedPrimaryMorphGlobal.left).abs(),
        lessThan(1.5),
      );
      expect(
        (secondaryFirstGlobal.right - liftedPrimaryMorphGlobal.right).abs(),
        lessThan(1.5),
      );
      expect(
        (secondaryFirstLabelRect.top - liftedLabelRect.top).abs(),
        lessThan(1.5),
      );
      expect(secondaryMorph.contentScale, closeTo(liftedScale, 0.015));

      await tester.pumpAndSettle();
      await hold.up();
      await tester.pumpAndSettle();

      // 落稳后二级菜单回到静止态（1.0×）
      expect(secondaryMorph.contentScale, closeTo(1.0, 0.01));
      final settledLabelTop = tester.getRect(find.text('调课与日程').last).top;
      expect((settledLabelTop - restRowTop).abs(), lessThan(1.5));

      // 点击空白收起二级菜单，最终平滑落回静止一级菜单行位
      await tester.tapAt(const Offset(20, 200));
      await tester.pumpAndSettle();
      expect(morphBoxes(), findsOneWidget);
      final afterCloseRowTop = tester.getRect(find.text('调课与日程')).top;
      expect((afterCloseRowTop - restRowTop).abs(), lessThan(1.0));
    });

    testWidgets('收起菜单、选中选项与长按停留松手时选中胶囊均正常淡出，不滞留也不随卡片移动', (tester) async {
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

      Finder pillPaintsIn(Finder scope) => find.descendant(
        of: scope,
        matching: find.byWidgetPredicate(
          (w) =>
              w is CustomPaint &&
              w.painter != null &&
              w.painter.runtimeType.toString() == '_MenuPillPainter',
        ),
      );

      // 1. 长按停留展开二级菜单后在标题行直接松手：二级菜单保持打开，但按压残留选中框必须淡出消失
      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await tester.pumpAndSettle();
      final hold = await tester.startGesture(
        tester.getCenter(find.text('调课与日程')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 420));
      await tester.pumpAndSettle();
      expect(morphBoxes(), findsNWidgets(2));
      expect(pillPaintsIn(morphBoxes().last), findsOneWidget);
      await hold.up();
      await tester.pumpAndSettle();
      expect(morphBoxes(), findsNWidgets(2));
      expect(pillPaintsIn(morphBoxes().last), findsNothing);

      // 2. 按住二级菜单标题行后松手触发收起：收起动画中途选中胶囊应迅速淡出，不能滞留
      final tapHeader = await tester.startGesture(
        tester.getCenter(find.text('调课与日程').last),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(pillPaintsIn(morphBoxes().last), findsOneWidget);
      await tapHeader.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 90));
      if (morphBoxes().evaluate().length >= 2) {
        expect(pillPaintsIn(morphBoxes().last), findsNothing);
      }
      await tester.pumpAndSettle();
      expect(morphBoxes(), findsOneWidget);

      // 3. 按住并选择一级菜单其他选项（「作息时间表」）：收起动画中途选中胶囊也迅速淡出
      final tapOption = await tester.startGesture(
        tester.getCenter(
          find.descendant(of: morphBoxes().first, matching: find.text('作息时间表')),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(pillPaintsIn(morphBoxes().first), findsOneWidget);
      await tapOption.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 90));
      if (morphBoxes().evaluate().isNotEmpty) {
        expect(pillPaintsIn(morphBoxes().first), findsNothing);
      }
      await tester.pumpAndSettle();
    });

    testWidgets('选中二级菜单子项（同步并发关闭抽屉）：二级菜单随一级菜单一同向上收拢并淡出，不滞留为满不透明浮卡', (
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
      await tester.tap(find.text('调课与日程'));
      await tester.pumpAndSettle();
      expect(morphBoxes(), findsNWidgets(2));

      final submenuBefore = tester.renderObject<RenderMenuMorphBox>(
        morphBoxes().last,
      );
      final beforeTopGlobal =
          submenuBefore.localToGlobal(Offset.zero).dy +
          submenuBefore.morphRect.top;

      // 选中「添加课程 / 日程」（concurrentCloseFor 并发打开底部抽屉）
      await tester.tap(find.text('添加课程 / 日程'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));

      if (morphBoxes().evaluate().length >= 2) {
        final submenuClosing = tester.renderObject<RenderMenuMorphBox>(
          morphBoxes().last,
        );
        final closingTopGlobal =
            submenuClosing.localToGlobal(Offset.zero).dy +
            submenuClosing.morphRect.top;
        // 必须同步淡出且向顶部触发按钮方向收拢，不能在原行位保持 1.0 满不透明度滞留
        expect(submenuClosing.shellOpacity, lessThan(0.92));
        expect(closingTopGlobal, lessThan(beforeTopGlobal - 10.0));
      }

      await tester.pumpAndSettle();
      expect(morphBoxes(), findsNothing);
      expect(find.text('添加课程'), findsOneWidget);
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

/// 界面测试：AppSnackBar、TactileButton、AppMenu、TactileAppBar、单层 SelectionArea 与底部弹窗容器。
library;

import 'dart:ui' show PictureRecorder;

import 'package:flutter/cupertino.dart' show CupertinoLocalizations;
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show OffsetLayer;
import 'package:flutter/services.dart' show SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:qustschedule/pages/about_page.dart';
import 'package:qustschedule/pages/debug_page.dart';
import 'package:qustschedule/pages/reschedule_page.dart';
import 'package:qustschedule/pages/schedule_page.dart';
import 'package:qustschedule/pages/school_address_page.dart';
import 'package:qustschedule/pages/settings_page.dart';
import 'package:qustschedule/pages/timetable_edit_page.dart';
import 'package:qustschedule/pages/timetable_list_page.dart';
import 'package:qustschedule/pages/update_proxy_page.dart';
import 'package:qustschedule/src/app_model.dart';
import 'package:qustschedule/src/schedule_engine/schedule_overlay.dart';
import 'package:qustschedule/src/timetable.dart';
import 'package:qustschedule/theme/app_theme.dart';
import 'package:qustschedule/theme/zh_localizations.dart';
import 'package:qustschedule/widgets/app_bottom_sheet.dart';
import 'package:qustschedule/widgets/app_menu.dart';
import 'package:qustschedule/widgets/app_snack_bar.dart';
import 'package:qustschedule/widgets/course_tile.dart';
import 'package:qustschedule/widgets/interaction_scope.dart';
import 'package:qustschedule/widgets/status_popup.dart';
import 'package:qustschedule/widgets/tactile_button.dart';
import 'package:qustschedule/widgets/time_wheel_picker.dart';
import 'package:zf_academic/zf_academic_io.dart';

import 'support/fake_backend.dart';
import 'support/widget_test_helpers.dart';

void main() {
  group('AppSnackBar 现代悬浮胶囊', () {
    testWidgets('渲染图标/文字/操作按钮、避让 Dock、连续调用替换旧提示且支持左右滑动关闭', (tester) async {
      bool actionPressed = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => Column(
                children: [
                  ElevatedButton(
                    onPressed: () => showAppSnackBar(
                      context,
                      message: '测试轻量胶囊',
                      type: AppSnackBarType.success,
                      action: SnackBarAction(
                        label: '撤销',
                        onPressed: () => actionPressed = true,
                      ),
                    ),
                    child: const Text('触发提示'),
                  ),
                  ElevatedButton(
                    onPressed: () => showAppSnackBar(
                      context,
                      message: 'Dock 避让测试',
                      type: AppSnackBarType.info,
                      aboveDock: true,
                      duration: const Duration(seconds: 10),
                    ),
                    child: const Text('触发避让提示'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('触发提示'));
      await tester.pumpAndSettle();
      expect(find.text('测试轻量胶囊'), findsOneWidget);
      expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);
      await tester.tap(find.text('撤销'));
      await tester.pumpAndSettle();
      expect(actionPressed, isTrue);

      // 连续调用自动清理上一个，并验证 aboveDock 边距与左右滑动关闭
      await tester.tap(find.text('触发提示'));
      await tester.pump();
      await tester.tap(find.text('触发避让提示'));
      await tester.pumpAndSettle();
      expect(find.text('测试轻量胶囊'), findsNothing);
      expect(find.text('Dock 避让测试'), findsOneWidget);

      final SnackBar snackBar = tester.widget(find.byType(SnackBar));
      expect((snackBar.margin as EdgeInsets).bottom, greaterThan(60));
      expect(snackBar.dismissDirection, DismissDirection.horizontal);

      await tester.tap(find.text('Dock 避让测试'));
      await tester.pump();
      expect(find.text('Dock 避让测试'), findsOneWidget);

      await tester.fling(find.text('Dock 避让测试'), const Offset(500, 0), 1000);
      await tester.pumpAndSettle();
      expect(find.text('Dock 避让测试'), findsNothing);
    });

    testWidgets('短文案紧凑圆胶囊且底距舒适，长报错胶囊淡红描边并自动换用 20dp 圆角', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildLightTheme(),
          home: Scaffold(
            body: Builder(
              builder: (context) => Column(
                children: [
                  ElevatedButton(
                    onPressed: () => showAppSnackBar(
                      context,
                      message: '密码已更新',
                      type: AppSnackBarType.success,
                    ),
                    child: const Text('触发短胶囊'),
                  ),
                  ElevatedButton(
                    onPressed: () => showAppSnackBar(
                      context,
                      message: '这是一条非常非常长的错误提示信息，用来验证超出单行宽度限制时会自动换用二十像素圆角且不会发生任何排版溢出',
                      type: AppSnackBarType.error,
                    ),
                    child: const Text('触发长报错'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('触发短胶囊'));
      await tester.pumpAndSettle();
      final SnackBar shortSnack = tester.widget(find.byType(SnackBar));
      expect(
        (shortSnack.margin as EdgeInsets).bottom,
        greaterThanOrEqualTo(40),
      );
      final shortPill = tester.widget<DecoratedBox>(
        find.descendant(
          of: find.byType(SnackBar),
          matching: find.byType(DecoratedBox),
        ),
      );
      expect(tester.getSize(find.byWidget(shortPill)).width, lessThan(220));
      final shortDec = shortPill.decoration as BoxDecoration;
      expect(shortDec.borderRadius, BorderRadius.circular(999));
      expect(shortDec.boxShadow, isNull);

      await tester.tap(find.text('触发长报错'));
      await tester.pumpAndSettle();
      final longPill = tester.widget<DecoratedBox>(
        find.descendant(
          of: find.byType(SnackBar),
          matching: find.byType(DecoratedBox),
        ),
      );
      expect(
        tester.getSize(find.byWidget(longPill)).width,
        lessThanOrEqualTo(420),
      );
      final longDec = longPill.decoration as BoxDecoration;
      expect(longDec.borderRadius, BorderRadius.circular(20));
      expect(
        (longDec.border! as Border).top.color,
        buildLightTheme().colorScheme.error.withValues(alpha: 0.40),
      );
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('StatusPopup 支持标题与多行变动明细渲染，带明细放宽至 240 并可点击关闭', (tester) async {
      final model = buildModel(backend: FakeBackend());
      addTearDown(model.dispose);
      model.hydrateForTest(schedule: sampleSchedule('2026-2027-1'));
      model.hints.showHint(
        '课表有 2 项变动',
        details: const <String>['高等数学 · 地点变动', '数据结构 · 新增课程'],
        scope: HintScope.schedule,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildLightTheme(),
          home: Scaffold(
            body: Align(
              alignment: Alignment.topRight,
              child: ListenableBuilder(
                listenable: model.hints,
                builder: (context, _) =>
                    StatusPopup(model: model, scope: HintScope.schedule),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('课表有 2 项变动'), findsOneWidget);
      expect(find.text('高等数学 · 地点变动'), findsOneWidget);
      expect(find.text('数据结构 · 新增课程'), findsOneWidget);
      final bubbleContainer = tester.widget<Container>(
        find
            .descendant(
              of: find.byType(StatusPopup),
              matching: find.byType(Container),
            )
            .first,
      );
      expect(bubbleContainer.constraints?.maxWidth, 240);

      await tester.tap(find.text('课表有 2 项变动'));
      await tester.pumpAndSettle();
      expect(model.hints.scheduleHint, isEmpty);
      expect(model.hints.scheduleHintDetails, isEmpty);
    });
  });

  group('触控按钮、长按菜单与架构性能回归', () {
    testWidgets('纯白轻柔模糊阴影（无描边）、卡片内无阴影、按下放大反馈、非菜单按钮零 MenuAnchorHandle 且失活卸载安全', (
      tester,
    ) async {
      var childBuilds = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildLightTheme(),
          home: Scaffold(
            body: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  TactileIconButton(
                    icon: const Icon(Icons.refresh_rounded),
                    onPressed: () {},
                  ),
                  TactileIconButton(
                    icon: const Icon(Icons.delete_outline_rounded),
                    surfaceStyle: TactileSurfaceStyle.tinted,
                    onPressed: () {},
                  ),
                  TactileActionButton(
                    variant: TactileActionVariant.tonal,
                    onPressed: () {},
                    label: const Text('检查更新'),
                  ),
                  TactileSurfaceButton(
                    onTap: () {},
                    child: Builder(
                      builder: (_) {
                        childBuilds++;
                        return const Text('普通操作');
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final bgSurface = find.ancestor(
        of: find.byIcon(Icons.refresh_rounded),
        matching: find.byType(TactileSurfaceButton),
      );
      final bgDecor = tester.widget<DecoratedBox>(
        find
            .descendant(of: bgSurface, matching: find.byType(DecoratedBox))
            .first,
      );
      final bgBox = bgDecor.decoration as BoxDecoration;
      expect(bgBox.color, Colors.white);
      expect(bgBox.border, isNull);
      expect(bgBox.boxShadow, isNotEmpty);
      expect(bgBox.boxShadow!.every((s) => s.blurRadius == 8.0), isTrue);

      final cardSurface = find.ancestor(
        of: find.byIcon(Icons.delete_outline_rounded),
        matching: find.byType(TactileSurfaceButton),
      );
      final cardDecor = tester.widget<DecoratedBox>(
        find
            .descendant(of: cardSurface, matching: find.byType(DecoratedBox))
            .first,
      );
      final cardBox = cardDecor.decoration as BoxDecoration;
      expect(cardBox.boxShadow, isNull);
      expect(cardBox.border, isNull);

      // TactileActionButton 去双层 Material 按钮嵌套。
      final actionFinder = find.widgetWithText(TactileActionButton, '检查更新');
      expect(actionFinder, findsOneWidget);
      expect(
        find.descendant(of: actionFinder, matching: find.byType(FilledButton)),
        findsNothing,
      );
      expect(
        find.descendant(
          of: actionFinder,
          matching: find.byType(OutlinedButton),
        ),
        findsNothing,
      );
      expect(
        find.descendant(of: actionFinder, matching: find.byType(TextButton)),
        findsNothing,
      );

      // 非菜单按钮不包 ClipRRect / FadeTransition，不分配 MenuAnchorHandle，且不受全局菜单形变影响。
      final plainSurface = find.ancestor(
        of: find.text('普通操作'),
        matching: find.byType(TactileSurfaceButton),
      );
      expect(
        TactileSurfaceButton.anchorHandleOf(tester.element(plainSurface)),
        isNull,
      );
      expect(
        find.descendant(of: plainSurface, matching: find.byType(ClipRRect)),
        findsNothing,
      );
      expect(
        find.descendant(
          of: plainSurface,
          matching: find.byType(FadeTransition),
        ),
        findsNothing,
      );
      expect(childBuilds, 1);
      await tester.pump();
      expect(childBuilds, 1);

      // 按下放大反馈走单一 Transform 且保持原有底色与轻柔模糊阴影，且动画帧不重建子内容。
      final restTransforms = tester.widgetList<Transform>(
        find.descendant(of: bgSurface, matching: find.byType(Transform)),
      );
      expect(restTransforms.length, 1);
      expect(restTransforms.single.transform.storage[0], closeTo(1.0, 0.001));

      final gesture = await tester.startGesture(tester.getCenter(bgSurface));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));

      final pressedDecor = tester.widget<DecoratedBox>(
        find
            .descendant(of: bgSurface, matching: find.byType(DecoratedBox))
            .first,
      );
      final pressedBox = pressedDecor.decoration as BoxDecoration;
      final pressedScale = tester
          .widget<Transform>(
            find.descendant(of: bgSurface, matching: find.byType(Transform)),
          )
          .transform
          .storage[0];
      expect(pressedScale, greaterThan(1.20));
      expect(pressedBox.color, bgBox.color);
      expect(pressedBox.boxShadow?.first.color, bgBox.boxShadow?.first.color);
      expect(pressedBox.border, isNull);
      await gesture.up();
      await tester.pumpAndSettle();

      // 失活卸载同帧通过 MenuAnchorHandle 触发菜单形变通知不抛出 inactive element 异常。
      var showButton = true;
      late StateSetter setHostState;
      final externalHandle = MenuAnchorHandle(resolveAnchorBox: () => null);
      addTearDown(externalHandle.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                setHostState = setState;
                return Column(
                  children: <Widget>[
                    if (showButton)
                      TactileSurfaceButton(
                        menuAnchorHandle: externalHandle,
                        onMenuOpen: (_, _) {},
                        child: const Text('菜单按钮'),
                      ),
                    if (showButton)
                      _DisposeNotifyHelper(
                        onDispose: () => externalHandle.setMorphProgress(0.5),
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      );
      expect(
        TactileSurfaceButton.anchorHandleOf(tester.element(find.text('菜单按钮'))),
        same(externalHandle),
      );
      setHostState(() => showButton = false);
      await tester.pump();
      externalHandle.setMorphProgress(0.0);
      expect(tester.takeException(), isNull);
    });

    testWidgets('触感按钮在跨帧按压与微抖动后松手仍可靠触发单次点击，可滚动容器内滑出容差取消按压而固定按钮保持拖跟', (
      tester,
    ) async {
      var filledCount = 0;
      var tonalCount = 0;
      var outlinedCount = 0;
      var textCount = 0;
      var iconCount = 0;
      var backCount = 0;
      var directTapCount = 0;
      var menuShortTapCount = 0;

      await tester.pumpWidget(
        MaterialApp(
          theme: buildLightTheme(),
          home: Scaffold(
            body: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  TactileActionButton(
                    variant: TactileActionVariant.filled,
                    onPressed: () => filledCount++,
                    label: const Text('主按钮'),
                  ),
                  TactileActionButton(
                    onPressed: () => tonalCount++,
                    label: const Text('确认操作'),
                  ),
                  TactileActionButton(
                    variant: TactileActionVariant.outlined,
                    onPressed: () => outlinedCount++,
                    label: const Text('次按钮'),
                  ),
                  TactileActionButton(
                    variant: TactileActionVariant.text,
                    onPressed: () => textCount++,
                    label: const Text('取消操作'),
                  ),
                  TactileIconButton(
                    icon: const Icon(Icons.refresh_rounded),
                    onPressed: () => iconCount++,
                  ),
                  TactileBackButton(onPressed: () => backCount++),
                  TactileSurfaceButton(
                    onTap: () => directTapCount++,
                    child: const Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      child: Text('直接触控'),
                    ),
                  ),
                  TactileSurfaceButton(
                    onMenuOpen: (_, _) => menuShortTapCount++,
                    child: const Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      child: Text('菜单短按'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      Future<void> humanTap(Finder target) async {
        final gesture = await tester.startGesture(tester.getCenter(target));
        await tester.pump(const Duration(milliseconds: 24));
        await tester.pump(const Duration(milliseconds: 36));
        await gesture.moveBy(const Offset(1.5, 1.5));
        await tester.pump(const Duration(milliseconds: 30));
        await gesture.up();
        await tester.pumpAndSettle();
      }

      await humanTap(find.text('主按钮'));
      await humanTap(find.text('确认操作'));
      await humanTap(find.text('次按钮'));
      await humanTap(find.text('取消操作'));
      await humanTap(find.byIcon(Icons.refresh_rounded));
      await humanTap(find.byType(BackButton));
      await humanTap(find.text('直接触控'));
      await humanTap(find.text('菜单短按'));
      expect(<int>[
        filledCount,
        tonalCount,
        outlinedCount,
        textCount,
        iconCount,
        backCount,
        directTapCount,
        menuShortTapCount,
      ], everyElement(1));

      double buttonMaxScale(Finder target) {
        final transforms = tester.widgetList<Transform>(
          find.ancestor(of: target, matching: find.byType(Transform)),
        );
        var maxScale = 1.0;
        for (final t in transforms) {
          final s = t.transform.getMaxScaleOnAxis();
          if (s > maxScale) maxScale = s;
        }
        return maxScale;
      }

      // 设置页最小更新间隔加减号（无边框加减号、无阴影、位于可滚动容器内）：按住滑动取消按压态且不触发步进。
      final settingsModel = buildModel();
      await settingsModel.prefs.setAutoRefresh(true);
      final beforeInterval = settingsModel.prefs.autoRefreshIntervalMinutes;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildLightTheme(),
          home: SettingsPage(model: settingsModel, reminders: null),
        ),
      );
      await tester.pumpAndSettle();

      final minusBtn = find.widgetWithIcon(
        TactileIconButton,
        Icons.remove_rounded,
      );
      final minusDecor = tester.widget<DecoratedBox>(
        find
            .descendant(of: minusBtn, matching: find.byType(DecoratedBox))
            .first,
      );
      expect((minusDecor.decoration as BoxDecoration).boxShadow, isNull);

      final addBtn = find.byIcon(Icons.add_rounded);
      final addDownPos = tester.getCenter(addBtn);
      final addGesture = await tester.startGesture(addDownPos);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(buttonMaxScale(addBtn), greaterThan(1.05));

      await addGesture.moveTo(addDownPos + const Offset(-28, 0));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 220));
      expect(buttonMaxScale(addBtn), lessThan(1.03));
      await addGesture.up();
      await tester.pumpAndSettle();
      expect(settingsModel.prefs.autoRefreshIntervalMinutes, beforeInterval);

      // 固定位置按钮：滑走时仍保持原有按住放大效果。
      await tester.pumpWidget(
        MaterialApp(
          theme: buildLightTheme(),
          home: Scaffold(
            appBar: AppBar(
              actions: <Widget>[
                TactileIconButton(
                  icon: const Icon(Icons.refresh_rounded),
                  onPressed: () {},
                ),
              ],
            ),
            body: const SizedBox.expand(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final fixedBtn = find.byIcon(Icons.refresh_rounded);
      final fixedDownPos = tester.getCenter(fixedBtn);
      final fixedGesture = await tester.startGesture(fixedDownPos);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(buttonMaxScale(fixedBtn), greaterThan(1.05));

      await fixedGesture.moveTo(fixedDownPos + const Offset(-28, 0));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(buttonMaxScale(fixedBtn), greaterThan(1.05));
      await fixedGesture.up();
      await tester.pumpAndSettle();
      expect(buttonMaxScale(fixedBtn), closeTo(1.0, 0.005));
    });

    testWidgets('长按触发按钮展开菜单：不弹 Tooltip、初始命中项单次震动、按住及滑出边界保持放大与橡皮筋跟随', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      var hapticCount = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'HapticFeedback.vibrate') {
              hapticCount++;
            }
            return null;
          });

      try {
        String? picked;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildLightTheme(),
            home: Scaffold(
              appBar: AppBar(
                actions: <Widget>[
                  Padding(
                    padding: const EdgeInsets.only(right: 12),
                    child: TactileSurfaceButton(
                      minSize: const Size(36, 36),
                      tooltip: '更多',
                      onMenuOpen: (anchorCtx, dragPointer) {
                        showAppMenu<String>(
                          context: anchorCtx,
                          dragPointer: dragPointer,
                          items: const <AppMenuItem<String>>[
                            AppMenuItem<String>(value: 'a', label: '选项甲'),
                            AppMenuItem<String>(value: 'b', label: '选项乙'),
                            AppMenuItem<String>(value: 'c', label: '选项丙'),
                          ],
                          onSelected: (v) => picked = v,
                        );
                      },
                      child: const SizedBox(
                        width: 36,
                        height: 36,
                        child: Icon(Icons.more_horiz_rounded),
                      ),
                    ),
                  ),
                ],
              ),
              body: const SizedBox.expand(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        (double scale, Offset translation) menuTransformState() {
          final box = tester.renderObject<RenderMenuMorphBox>(
            find.byElementPredicate(
              (e) => e.renderObject is RenderMenuMorphBox,
            ),
          );
          return (box.contentScale, box.currentRubberOffset);
        }

        final trigger = find.byIcon(Icons.more_horiz_rounded);
        final downPos = tester.getCenter(trigger);
        final gesture = await tester.startGesture(downPos);

        // 等待长按触发：此时应立刻且仅有 1 次震动。
        await tester.pump(const Duration(milliseconds: 220));
        expect(hapticCount, 1);

        // 展开前几帧内原地微抖动，不应误判到底部选项「选项丙」或二次震动。
        await gesture.moveTo(downPos + const Offset(0, 2));
        await tester.pump(const Duration(milliseconds: 16));
        await gesture.moveTo(downPos + const Offset(0, 4));
        await tester.pump(const Duration(milliseconds: 16));
        expect(hapticCount, 1);
        expect(
          tester.widget<Text>(find.text('选项甲')).style?.fontWeight,
          FontWeight.w600,
        );
        expect(
          tester.widget<Text>(find.text('选项丙')).style?.fontWeight,
          isNot(FontWeight.w600),
        );

        // 超过 Tooltip 默认长按阈值后仍不弹出「更多」提示，且保持在「选项甲」。
        await tester.pump(const Duration(milliseconds: 520));
        expect(find.text('更多'), findsNothing);
        expect(hapticCount, 1);
        expect(menuTransformState().$1, inInclusiveRange(1.03, 1.06));

        // 滑出菜单边界外仍维持放大效果并带有橡皮筋跟随偏移。
        await gesture.moveTo(const Offset(24, 420));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 180));
        final outsideState = menuTransformState();
        expect(outsideState.$1, inInclusiveRange(1.03, 1.06));
        expect(outsideState.$2.distance, greaterThan(0.5));

        // 滑回「选项乙」应增加 1 次切换震动，再滑到「选项丙」松手提交 'c'。
        await gesture.moveTo(tester.getCenter(find.text('选项乙')));
        await tester.pump(const Duration(milliseconds: 20));
        expect(hapticCount, 2);

        await gesture.moveTo(tester.getCenter(find.text('选项丙')));
        await tester.pump(const Duration(milliseconds: 20));
        expect(hapticCount, 3);

        await gesture.up();
        await tester.pumpAndSettle();
        expect(picked, 'c');
      } finally {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('卡片列表右侧操作按钮（作息表更多菜单、调课/教务地址/代理删除）点击与长按均不穿透触发外层卡片操作', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      var hapticCount = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'HapticFeedback.vibrate') {
              hapticCount++;
            }
            return null;
          });

      try {
        // 1. 作息时间表列表卡片右侧更多按钮：短按与长按均只展开菜单而不跳转编辑页。
        final model = buildModel();
        model.hydrateForTest(schedule: sparseSchedule(), week: 1);
        await model.prefs.upsertTimetable(
          Timetable(
            id: 'extra-winter',
            name: '冬季作息',
            effectiveFrom: DateTime(2026, 10, 1),
            sections: model.prefs.activeTimetable!.sections,
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: buildLightTheme(),
            home: TimetableListPage(model: model),
          ),
        );
        await tester.pumpAndSettle();

        final moreButtons = find.byIcon(Icons.more_vert_rounded);
        await tester.tap(moreButtons.last);
        await tester.pumpAndSettle();
        expect(find.byType(TimetableEditPage), findsNothing);
        await tester.tap(find.text('删除'));
        await tester.pumpAndSettle();
        expect(find.text('删除作息表'), findsOneWidget);
        await tester.tap(find.widgetWithText(TactileActionButton, '取消'));
        await tester.pumpAndSettle();

        hapticCount = 0;
        final hold = await tester.startGesture(
          tester.getCenter(moreButtons.last),
        );
        await tester.pump(const Duration(milliseconds: 220));
        await tester.pump(const Duration(milliseconds: 520));
        expect(find.byType(TimetableEditPage), findsNothing);
        expect(find.text('更多'), findsNothing);
        expect(hapticCount, 1);
        await hold.up();
        await tester.pumpAndSettle();
        expect(find.text('删除作息表'), findsOneWidget);
        await tester.tap(find.widgetWithText(TactileActionButton, '取消'));
        await tester.pumpAndSettle();

        // 2. 调课页右侧删除按钮直接删除，不弹出修改底部弹窗；还原按钮与删除按钮右缘/水平中线对齐。
        final rescheduleModel = buildModel();
        rescheduleModel.hydrateForTest(schedule: sparseSchedule(), week: 1);
        await rescheduleModel.scheduleOverlay.addDayOverride(
          mode: DayOverrideMode.moveDate,
          startDateIso: '2026-10-01',
          targetDateIso: '2026-10-08',
        );
        await rescheduleModel.scheduleOverlay.upsertCoursePatch(
          const CoursePatch(
            id: 'cp-1',
            courseUid: 'uid-math',
            location: '教一 201',
            baseName: '高等数学',
          ),
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: buildLightTheme(),
            home: ReschedulePage(model: rescheduleModel),
          ),
        );
        await tester.pumpAndSettle();

        final deleteBtnFinder = find.ancestor(
          of: find.byIcon(Icons.delete_outline_rounded),
          matching: find.byType(TactileIconButton),
        );
        final restoreBtnFinder = find.ancestor(
          of: find.text('还原'),
          matching: find.byType(TactileActionButton),
        );
        final deleteRect = tester.getRect(deleteBtnFinder.first);
        final restoreRect = tester.getRect(restoreBtnFinder.first);
        expect(restoreRect.right, closeTo(deleteRect.right, 0.5));
        expect(restoreRect.center.dx, closeTo(deleteRect.center.dx, 0.5));

        await tester.tap(find.byIcon(Icons.delete_outline_rounded).first);
        await tester.pumpAndSettle();
        expect(rescheduleModel.scheduleOverlay.overlay.dayOverrides, isEmpty);
        expect(find.byType(BottomSheet), findsNothing);

        await tester.tap(find.text('还原'));
        await tester.pumpAndSettle();
        expect(rescheduleModel.scheduleOverlay.overlay.coursePatches, isEmpty);

        // 3. 教务地址页内置默认地址无删除按钮；自定义地址右侧删除按钮只弹「删除教务地址」，不触发「切换教务地址」。
        final schoolModel = buildModel();
        await schoolModel.prefs.addSchool('https://jw2.example.edu.cn/jwglxt');
        await tester.pumpWidget(
          MaterialApp(
            theme: buildLightTheme(),
            home: SchoolAddressPage(model: schoolModel),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byIcon(Icons.delete_outline_rounded), findsOneWidget);
        await tester.tap(find.byIcon(Icons.delete_outline_rounded).first);
        await tester.pumpAndSettle();
        expect(find.text('删除教务地址'), findsOneWidget);
        expect(find.text('切换教务地址'), findsNothing);
        await tester.tap(find.widgetWithText(TactileActionButton, '取消'));
        await tester.pumpAndSettle();

        // 4. 更新代理页自定义节点右侧删除按钮只弹「删除代理」，不切换所选代理。
        final proxyModel = buildModel();
        await proxyModel.prefs.addCustomUpdateProxy(
          'https://custom-proxy.example.com/',
        );
        final beforeProxy = proxyModel.prefs.selectedUpdateProxy;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildLightTheme(),
            home: UpdateProxyPage(model: proxyModel),
          ),
        );
        await tester.pumpAndSettle();

        final deleteProxyBtn = find.byIcon(Icons.delete_outline_rounded).first;
        await tester.ensureVisible(deleteProxyBtn);
        await tester.pumpAndSettle();
        await tester.tap(deleteProxyBtn);
        await tester.pumpAndSettle();
        expect(find.text('删除代理'), findsOneWidget);
        expect(proxyModel.prefs.selectedUpdateProxy, beforeProxy);
      } finally {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('CourseBlock 布局预算 LRU 缓存命中同一规格课程块，且不创建冗余单卡 RepaintBoundary', (
      tester,
    ) async {
      CourseBlock.clearBlockPlanCacheForTest();
      final baseline = CourseBlock.debugBlockPlanSolveCountForTest;
      const entry = ScheduleEntry(
        id: 'c1',
        name: '高等数学（一）',
        teacher: '李四',
        location: 'M1-101',
        day: 1,
        startPeriod: 1,
        endPeriod: 2,
        weeks: <int>[1, 2],
      );

      Widget buildCell(ScheduleEntry e, Key key) => wrap(
        Center(
          child: SizedBox(
            width: 68,
            height: 112,
            child: CourseBlock(key: key, entry: e, onTap: () {}),
          ),
        ),
      );

      await tester.pumpWidget(buildCell(entry, const ValueKey<int>(1)));
      expect(CourseBlock.debugBlockPlanSolveCountForTest, baseline + 1);
      expect(
        find.descendant(
          of: find.byType(CourseBlock),
          matching: find.byType(RepaintBoundary),
        ),
        findsNothing,
      );

      const sameLayoutEntry = ScheduleEntry(
        id: 'c2',
        name: '高等数学（一）',
        teacher: '李四',
        location: 'M1-101',
        day: 2,
        startPeriod: 3,
        endPeriod: 4,
        weeks: <int>[3],
      );
      await tester.pumpWidget(
        buildCell(sameLayoutEntry, const ValueKey<int>(2)),
      );
      expect(CourseBlock.debugBlockPlanSolveCountForTest, baseline + 1);

      const changedEntry = ScheduleEntry(
        id: 'c3',
        name: '线性代数',
        teacher: '李四',
        location: 'M1-101',
        day: 2,
        startPeriod: 3,
        endPeriod: 4,
        weeks: <int>[3],
      );
      await tester.pumpWidget(buildCell(changedEntry, const ValueKey<int>(3)));
      expect(CourseBlock.debugBlockPlanSolveCountForTest, baseline + 2);
    });

    testWidgets('课程详情弹窗入场零 SelectionArea/ProcessText 开销，落稳后仅字段值可选中复制且可正常滚动', (
      tester,
    ) async {
      final longDetails = <ScheduleDetail>[
        for (var i = 1; i <= 20; i++)
          ScheduleDetail(id: 'ext-$i', label: '扩展项$i', value: '字段值内容-$i'),
      ];
      final schedule = Schedule(
        termId: '2026-2027-1',
        maxWeeks: 18,
        entries: <ScheduleEntry>[
          ScheduleEntry(
            id: 'early',
            name: '期初课',
            day: 1,
            startPeriod: 1,
            endPeriod: 2,
            weeks: const <int>[1, 2],
            teacher: '张老师',
            location: 'A101',
            details: longDetails,
          ),
        ],
      );
      var processTextQueryCount = 0;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.processText,
        (call) async {
          if (call.method == 'ProcessText.queryTextActions') {
            processTextQueryCount++;
          }
          return const <String, String>{};
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.processText,
          null,
        ),
      );

      final model = buildModel();
      model.hydrateForTest(schedule: schedule, week: 1);
      await tester.pumpWidget(wrap(SchedulePage(model: model)));
      await tester.pumpAndSettle();

      await tester.tap(find.byType(CourseBlock).first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      final sheet = find.byType(BottomSheet);
      expect(sheet, findsOneWidget);
      // 滑入动画进行期间不挂载 SelectionArea，也不触发 ProcessText 通道查询。
      expect(
        find.descendant(of: sheet, matching: find.byType(SelectionArea)),
        findsNothing,
      );
      expect(processTextQueryCount, 0);

      await tester.pumpAndSettle();

      expect(
        find.descendant(of: sheet, matching: find.byType(SelectableText)),
        findsNothing,
      );
      expect(
        find.descendant(of: sheet, matching: find.byType(SelectionArea)),
        findsOneWidget,
      );

      final headerTitle = find.descendant(
        of: sheet,
        matching: find.text('期初课'),
      );
      final weekLabel = find.descendant(of: sheet, matching: find.text('周次'));
      final weekValue = find.descendant(
        of: sheet,
        matching: find.text('1-2 周'),
      );

      expect(
        find.ancestor(of: headerTitle, matching: find.byType(SelectionArea)),
        findsNothing,
      );

      SelectionContainer nearestSelectionContainer(Finder target) => tester
          .widgetList<SelectionContainer>(
            find.ancestor(
              of: target,
              matching: find.byType(SelectionContainer),
            ),
          )
          .first;

      expect(nearestSelectionContainer(weekLabel).registrar, isNull);
      expect(nearestSelectionContainer(weekValue).registrar, isNotNull);

      String? copiedText;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copiedText =
                (call.arguments as Map<dynamic, dynamic>)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      await tester.longPress(weekValue);
      await tester.pumpAndSettle();

      final selectableRegion = tester.state<SelectableRegionState>(
        find.descendant(of: sheet, matching: find.byType(SelectableRegion)),
      );
      selectableRegion.selectAll(SelectionChangedCause.toolbar);
      await tester.pump();
      Actions.invoke(weekValue.evaluate().first, CopySelectionTextIntent.copy);
      await tester.pump();

      expect(copiedText, contains('1-2 周'));
      expect(copiedText, contains('张老师'));
      expect(copiedText, isNot(contains('期初课')));
      expect(copiedText, isNot(contains('周次')));

      final scrollView = find.descendant(
        of: sheet,
        matching: find.byType(SingleChildScrollView),
      );
      final scrollable = tester.state<ScrollableState>(
        find.descendant(of: scrollView, matching: find.byType(Scrollable)),
      );
      expect(scrollable.position.maxScrollExtent, greaterThan(0));

      await tester.drag(scrollView, const Offset(0, -600));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('字段值内容-20'));
      await tester.pumpAndSettle();
      await tester.longPress(find.text('字段值内容-20'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('锚定菜单完成测量后退出 IntrinsicWidth，圆形与宽胶囊触发器共享开合变形逻辑且无缩小残影', (
      tester,
    ) async {
      final model = buildModel();
      model.hydrateForTest(
        schedule: Schedule(
          termId: '2026-2027-1',
          maxWeeks: 20,
          entries: sparseSchedule().entries,
        ),
        week: 1,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: buildLightTheme(),
          home: SchedulePage(model: model),
        ),
      );
      await tester.pumpAndSettle();

      final circleIcon = find.byIcon(Icons.more_horiz_rounded);
      final circleTriggerFinder = find.ancestor(
        of: circleIcon,
        matching: find.byType(TactileSurfaceButton),
      );
      final circleTriggerRect = tester.getRect(circleTriggerFinder);

      await tester.tap(circleIcon);
      await tester.pump();

      // 单阶段布局：Frame 0 即就绪 RenderMenuMorphBox，彻底消灭 Opacity(0)+IntrinsicWidth 首帧测绘。
      expect(
        find.descendant(
          of: find.byType(Overlay),
          matching: find.byType(IntrinsicWidth),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byType(Overlay),
          matching: find.byType(Opacity),
        ),
        findsNothing,
      );
      final circleMorphBox = tester.renderObject<RenderMenuMorphBox>(
        find.byElementPredicate((e) => e.renderObject is RenderMenuMorphBox),
      );
      expect(circleMorphBox.morphRadius, closeTo(18.0, 0.3));
      expect(circleMorphBox.contentScale, greaterThanOrEqualTo(0.60));
      // 固定常量 sigma 解析式 RRect 模糊阴影（blurRadius = 16.0，仅插值透明度与偏移）。
      expect(circleMorphBox.shadowBlurRadius, 16.0);
      // 菜单卡片内无嵌套 RepaintBoundary（仅 RenderMenuMorphBox 自身为单一边界）。
      expect(
        find.descendant(
          of: find.byElementPredicate(
            (e) => e.renderObject is RenderMenuMorphBox,
          ),
          matching: find.byType(RepaintBoundary),
        ),
        findsNothing,
      );

      double minTriggerScale = 2.0;
      void recordTriggerScale() {
        final transforms = tester.widgetList<Transform>(
          find.descendant(
            of: circleTriggerFinder,
            matching: find.byType(Transform),
          ),
        );
        for (final t in transforms) {
          final sx = t.transform.storage[0];
          if (sx < minTriggerScale) minTriggerScale = sx;
        }
      }

      await tester.pump(const Duration(milliseconds: 36));
      recordTriggerScale();
      final midOpenRect = circleMorphBox.morphRect;
      expect(midOpenRect.width, greaterThan(circleTriggerRect.width));
      expect(midOpenRect.height, greaterThan(circleTriggerRect.height));

      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(Overlay),
          matching: find.byType(IntrinsicWidth),
        ),
        findsNothing,
      );
      final settledRect = circleMorphBox.morphRect;
      expect(circleMorphBox.morphRadius, closeTo(20.0, 0.01));
      expect(circleMorphBox.isSettled, isTrue);
      expect(circleMorphBox.isClipping, isFalse);
      expect(circleMorphBox.shadowAlpha, greaterThan(0));

      await tester.tapAt(const Offset(16, 200));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 56));
      recordTriggerScale();
      expect(circleMorphBox.morphRect.width, lessThan(settledRect.width));
      expect(minTriggerScale, greaterThanOrEqualTo(1.0 - 1e-6));
      await tester.pumpAndSettle();

      // 宽胶囊（第 1 周）触发器：测量后无 IntrinsicWidth，滚动列表保留裁剪。
      await tester.tap(find.text('第 1 周'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(Overlay),
          matching: find.byType(IntrinsicWidth),
        ),
        findsNothing,
      );
      final weekMorphBox = tester.renderObject<RenderMenuMorphBox>(
        find.byElementPredicate((e) => e.renderObject is RenderMenuMorphBox),
      );
      expect(weekMorphBox.alignment, Alignment.topCenter);
      expect(weekMorphBox.isSettled, isTrue);
      expect(weekMorphBox.isClipping, isTrue);
    });

    testWidgets('展开中途直接点击视觉缩放后的菜单项仍精准命中该项，且收起中途同按钮重开连续接管速度与几何', (tester) async {
      String? picked;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildLightTheme(),
          home: Scaffold(
            appBar: AppBar(
              actions: <Widget>[
                Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: TactileSurfaceButton(
                    minSize: const Size(36, 36),
                    onMenuOpen: (anchorCtx, dragPointer) {
                      showAppMenu<String>(
                        context: anchorCtx,
                        dragPointer: dragPointer,
                        items: const <AppMenuItem<String>>[
                          AppMenuItem<String>(value: 'a', label: '选项甲'),
                          AppMenuItem<String>(value: 'b', label: '选项乙'),
                          AppMenuItem<String>(value: 'c', label: '选项丙'),
                          AppMenuItem<String>(value: 'd', label: '选项丁'),
                        ],
                        onSelected: (v) => picked = v,
                      );
                    },
                    child: const SizedBox(
                      width: 36,
                      height: 36,
                      child: Icon(Icons.more_horiz_rounded),
                    ),
                  ),
                ),
              ],
            ),
            body: const SizedBox.expand(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final triggerFinder = find.byIcon(Icons.more_horiz_rounded);

      await tester.tap(triggerFinder);
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 52));
      final morphOpen = tester.renderObject<RenderMenuMorphBox>(
        find.byElementPredicate((e) => e.renderObject is RenderMenuMorphBox),
      );
      expect(morphOpen.contentScale, lessThan(0.95));
      await tester.tapAt(tester.getCenter(find.text('选项丙')));
      await tester.pumpAndSettle();
      expect(picked, 'c');

      picked = null;
      await tester.tap(triggerFinder);
      await tester.pumpAndSettle();

      await tester.tapAt(const Offset(16, 220));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 48));
      final closingMorph = tester.renderObject<RenderMenuMorphBox>(
        find.byElementPredicate((e) => e.renderObject is RenderMenuMorphBox),
      );
      final heightBeforeReopen = closingMorph.morphRect.height;
      expect(heightBeforeReopen, greaterThan(50.0));

      await tester.tap(triggerFinder);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      final reopenedMorph = tester.renderObject<RenderMenuMorphBox>(
        find.byElementPredicate((e) => e.renderObject is RenderMenuMorphBox),
      );
      // 同按钮收起中途重开：直接原地反转原会话弹簧（复用同一 RenderMenuMorphBox，无双 Overlay 交接）。
      expect(identical(reopenedMorph, closingMorph), isTrue);
      expect(
        reopenedMorph.morphRect.height,
        greaterThan(heightBeforeReopen * 0.65),
      );
      await tester.pumpAndSettle();
      expect(reopenedMorph.isSettled, isTrue);

      await tester.tap(find.text('选项乙'));
      await tester.pumpAndSettle();
      expect(picked, 'b');
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'TactileAppBar 解除硬裁剪且四层合绘消除阴影压盖，TactileOptionPill 单一语义零冗余动画控制器',
      (tester) async {
        // 1. 验证二级页顶栏：解除 56dp 硬裁剪，且三个 elevated 按钮经 TactileSurfaceScope
        // 四层合绘（所有阴影均在所有纯白底面之前绘制，彻底避免相邻阴影压盖造成视觉分层）。
        await tester.pumpWidget(
          MaterialApp(
            theme: buildLightTheme(),
            home: Scaffold(
              appBar: TactileAppBar(
                leading: TactileBackButton(onPressed: () {}),
                title: const Text('测试页面标题'),
                actions: <Widget>[
                  TactileIconButton(
                    icon: const Icon(Icons.speed_rounded),
                    onPressed: () {},
                  ),
                  Padding(
                    padding: const EdgeInsets.only(left: 6, right: 10),
                    child: TactileIconButton(
                      icon: const Icon(Icons.add_rounded),
                      onPressed: () {},
                    ),
                  ),
                ],
              ),
              body: Center(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    TactileOptionPill(
                      label: '10 分钟',
                      selected: true,
                      onTap: () {},
                    ),
                    TactileOptionPill(
                      label: '15 分钟',
                      selected: false,
                      onTap: () {},
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          tester.widget<AppBar>(find.byType(AppBar)).clipBehavior,
          Clip.none,
        );
        expect(
          find.descendant(
            of: find.byType(TactileAppBar),
            matching: find.byType(TactileSurfaceScope),
          ),
          findsOneWidget,
        );

        final appBarButtons = find.descendant(
          of: find.byType(TactileAppBar),
          matching: find.byType(TactileSurfaceButton),
        );
        expect(appBarButtons, findsNWidgets(3));

        // 验证四层合绘实际绘制顺序：全部 3 个按钮阴影均先于全部 3 个纯白圆角填充绘制。
        final scopeRo = tester.renderObject(
          find.descendant(
            of: find.byType(TactileAppBar),
            matching: find.byType(TactileSurfaceScope),
          ),
        );
        expect(scopeRo.isRepaintBoundary, isTrue);

        final drawOrder = <String>[];
        final recorder = _RecordingCanvas(drawOrder);
        final layer = OffsetLayer();
        final ctx = _RecordingPaintingContext(
          layer,
          scopeRo.paintBounds,
          recorder,
        );
        scopeRo.paint(ctx, Offset.zero);
        ctx.finish();
        recorder.finish();
        layer.dispose();

        final shadowIndices = <int>[];
        final surfaceIndices = <int>[];
        for (var i = 0; i < drawOrder.length; i++) {
          if (drawOrder[i] == 'shadow') shadowIndices.add(i);
          if (drawOrder[i] == 'surface') surfaceIndices.add(i);
        }
        expect(shadowIndices, hasLength(3));
        expect(surfaceIndices, hasLength(3));
        expect(shadowIndices.last, lessThan(surfaceIndices.first));

        // 验证 TactileOptionPill 仅输出单层 button+selected Semantics，且不包含 AnimatedContainer。
        final selectedPill = find.widgetWithText(TactileOptionPill, '10 分钟');
        expect(
          find.descendant(
            of: selectedPill,
            matching: find.byType(AnimatedContainer),
          ),
          findsNothing,
        );
        final pillSemantics = tester
            .widgetList<Semantics>(
              find.descendant(
                of: selectedPill,
                matching: find.byType(Semantics),
              ),
            )
            .where((s) => s.properties.button == true)
            .toList();
        expect(pillSemantics, hasLength(1));
        expect(pillSemantics.single.properties.selected, isTrue);

        // 2. 验证课表页顶栏：拖拽微偏与反复开合周次/更多菜单后恢复完整不透明度且零异常，
        // 且 TactileSurfaceScope 内不包裹 FadeTransition（避免前景图层偏移）。
        final model = buildModel();
        model.hydrateForTest(schedule: sparseSchedule(), week: 1);
        await tester.pumpWidget(wrap(SchedulePage(model: model)));
        await tester.pumpAndSettle();

        expect(
          tester.widget<AppBar>(find.byType(AppBar)).clipBehavior,
          Clip.none,
        );
        expect(
          find.descendant(
            of: find.byType(TactileAppBar),
            matching: find.byType(FadeTransition),
          ),
          findsNothing,
        );

        final nextBtn = find.widgetWithIcon(
          TactileIconButton,
          Icons.chevron_right_rounded,
        );
        final gesture = await tester.startGesture(tester.getCenter(nextBtn));
        await tester.pump(const Duration(milliseconds: 40));
        await gesture.moveBy(const Offset(18, 8));
        await tester.pump();
        await gesture.up();
        await tester.pumpAndSettle();

        final weekTrigger = find.descendant(
          of: find.byType(TactileAppBar),
          matching: find.text('第 1 周'),
        );
        await tester.tap(weekTrigger);
        await tester.pumpAndSettle();
        expect(
          TactileSurfaceButton.debugMorphOpacityOf(tester.element(weekTrigger)),
          closeTo(0.0, 0.01),
        );
        await tester.tapAt(const Offset(12, 12));
        await tester.pumpAndSettle();
        expect(
          TactileSurfaceButton.debugMorphOpacityOf(tester.element(weekTrigger)),
          1.0,
        );

        await tester.tap(find.byIcon(Icons.more_horiz_rounded));
        await tester.pumpAndSettle();
        expect(find.text('校准当前周次'), findsOneWidget);
        expect(
          TactileSurfaceButton.debugMorphOpacityOf(
            tester.element(find.byIcon(Icons.more_horiz_rounded)),
          ),
          closeTo(0.0, 0.01),
        );
        await tester.tapAt(const Offset(12, 12));
        await tester.pumpAndSettle();
        expect(
          TactileSurfaceButton.debugMorphOpacityOf(
            tester.element(find.byIcon(Icons.more_horiz_rounded)),
          ),
          1.0,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'MenuAnchorHandle 点对点下拉交接与形变淡出、PageInteractionScope 失活门控、禁用操作按钮语义与 TickerMode 立即收敛',
      (tester) async {
        final active = ValueNotifier<bool>(true);
        final tickers = ValueNotifier<bool>(true);
        addTearDown(active.dispose);
        addTearDown(tickers.dispose);

        MenuDragHandoff? receivedHandoff;
        var menuOpenCount = 0;

        await tester.pumpWidget(
          MaterialApp(
            theme: buildLightTheme(),
            home: ValueListenableBuilder<bool>(
              valueListenable: tickers,
              builder: (_, enabled, child) =>
                  TickerMode(enabled: enabled, child: child!),
              child: PageInteractionScope(
                activeListenable: active,
                child: Scaffold(
                  body: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        TactileSurfaceButton(
                          onMenuOpen: (anchorCtx, dragPointer) {
                            menuOpenCount++;
                            final handle = TactileSurfaceButton.anchorHandleOf(
                              anchorCtx,
                            );
                            receivedHandoff = handle?.takePendingDrag(
                              dragPointer,
                            );
                          },
                          child: const Text('锚点菜单'),
                        ),
                        const TactileActionButton(
                          variant: TactileActionVariant.filled,
                          onPressed: null,
                          label: Text('已禁用操作'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. 禁用态 TactileActionButton 输出单一 disabled button Semantics 且不响应点击。
        final disabledAction = find.widgetWithText(
          TactileActionButton,
          '已禁用操作',
        );
        final disabledSemantics = tester
            .widgetList<Semantics>(
              find.descendant(
                of: disabledAction,
                matching: find.byType(Semantics),
              ),
            )
            .where((s) => s.properties.button == true)
            .toList();
        expect(disabledSemantics, hasLength(1));
        expect(disabledSemantics.single.properties.enabled, isFalse);

        // 2. 下拉菜单按钮通过 MenuAnchorHandle 传递 MenuDragHandoff。
        final trigger = find.text('锚点菜单');
        final downPos = tester.getCenter(trigger);
        final dragGesture = await tester.startGesture(downPos);
        await tester.pump(const Duration(milliseconds: 24));
        await dragGesture.moveBy(const Offset(0, 24));
        await tester.pump();
        expect(menuOpenCount, 1);
        expect(receivedHandoff, isNotNull);
        expect(receivedHandoff!.globalPosition.dy, greaterThan(downPos.dy));
        await dragGesture.up();
        await tester.pumpAndSettle();

        // 3. MenuAnchorHandle.setMorphProgress 点对点驱动按钮不透明度。
        final handle = TactileSurfaceButton.anchorHandleOf(
          tester.element(trigger),
        );
        expect(handle, isNotNull);
        handle!.setMorphProgress(0.32);
        await tester.pump();
        expect(
          TactileSurfaceButton.debugMorphOpacityOf(tester.element(trigger)),
          closeTo(0.0, 0.001),
        );
        handle.setMorphProgress(0.0);
        await tester.pump();
        expect(
          TactileSurfaceButton.debugMorphOpacityOf(tester.element(trigger)),
          closeTo(1.0, 0.001),
        );

        // 4. PageInteractionScope 失活时取消未触发长按定时且阻止展开。
        final holdGesture = await tester.startGesture(downPos);
        await tester.pump(const Duration(milliseconds: 60));
        active.value = false;
        await tester.pump(const Duration(milliseconds: 200));
        expect(menuOpenCount, 1);
        await holdGesture.up();
        await tester.pumpAndSettle();

        // 5. 按压中途关闭 TickerMode，缩放与位移立即归零收敛。
        active.value = true;
        await tester.pump();
        final pressGesture = await tester.startGesture(downPos);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        final triggerButton = find.ancestor(
          of: trigger,
          matching: find.byType(TactileSurfaceButton),
        );
        final beforeScale = tester
            .widget<Transform>(
              find.descendant(
                of: triggerButton,
                matching: find.byType(Transform),
              ),
            )
            .transform
            .storage[0];
        expect(beforeScale, greaterThan(1.05));

        tickers.value = false;
        await tester.pump();
        final settledScale = tester
            .widget<Transform>(
              find.descendant(
                of: triggerButton,
                matching: find.byType(Transform),
              ),
            )
            .transform
            .storage[0];
        expect(settledScale, closeTo(1.0, 0.001));
        await pressGesture.up();
      },
    );
  });

  group('文本可选中统一与底部弹窗公用容器', () {
    testWidgets('调试页概览与原始课表均改用单层 SelectionArea，不再使用 SelectableText', (
      tester,
    ) async {
      final backend = FakeBackend()
        ..lastScheduleRawBody = '{"kbList":[{"kcmc":"高等数学"}]}'
        ..lastScheduleRows = <Map<String, dynamic>>[
          <String, dynamic>{
            'kcmc': '高等数学',
            'xqj': '1',
            'jcs': '1-2',
            'zcd': '1-16周',
          },
        ];
      final model = buildModel(backend: backend);
      await model.signIn('20240001', 'pw');
      await tester.pumpWidget(wrap(DebugPage(model: model)));

      expect(find.byType(SelectableText), findsNothing);
      expect(find.byType(SelectionArea), findsOneWidget);
      expect(
        find.ancestor(
          of: find.text('教务地址'),
          matching: find.byType(SelectionContainer),
        ),
        findsWidgets,
      );

      await tester.tap(find.widgetWithText(Tab, '课表与学业'));
      await tester.pumpAndSettle();

      expect(find.byType(SelectableText), findsNothing);
      expect(find.byType(SelectionArea), findsOneWidget);
      expect(find.text('高等数学'), findsOneWidget);

      // 展开原始行，确认内部的 JSON Text 也不使用 SelectableText
      await tester.tap(find.text('高等数学'));
      await tester.pumpAndSettle();
      expect(find.byType(SelectableText), findsNothing);
      expect(find.textContaining('"kcmc": "高等数学"'), findsOneWidget);
    });

    testWidgets('关于页开源协议页面使用单层 SelectionArea + Text，不再使用 SelectableText', (
      tester,
    ) async {
      final model = buildModel();
      await tester.pumpWidget(wrap(AboutPage(model: model)));
      await tester.pumpAndSettle();

      await tester.drag(find.byType(ListView), const Offset(0, -400));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('开源协议'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('开源协议'));
      await tester.pumpAndSettle();

      expect(find.byType(LicenseTextPage), findsOneWidget);
      expect(find.byType(SelectableText), findsNothing);
      // 移动端不挂载 SelectionArea（避免 SelectableRegion 首帧逐段注册开销），桌面端保留。
      expect(find.byType(SelectionArea), findsNothing);
      expect(find.byType(ListView), findsOneWidget);
    });

    testWidgets('showAppModalBottomSheet 与 ScrollableBottomSheetFrame 统一弹窗结构', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildLightTheme(),
          home: Scaffold(
            body: Builder(
              builder: (context) => Column(
                children: [
                  TextButton(
                    onPressed: () => showAppModalBottomSheet<void>(
                      context: context,
                      builder: (_) => ScrollableBottomSheetFrame(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (var i = 0; i < 40; i++)
                              ListTile(title: Text('弹窗条目 $i')),
                          ],
                        ),
                      ),
                    ),
                    child: const Text('打开弹窗'),
                  ),
                  TextButton(
                    onPressed: () =>
                        showTimeWheel(context, initialMinutes: 8 * 60),
                    child: const Text('打开时间轮'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开弹窗'));
      await tester.pumpAndSettle();

      expect(find.byType(ScrollableBottomSheetFrame), findsOneWidget);
      expect(find.byType(SingleChildScrollView), findsOneWidget);
      final frameSize = tester.getSize(find.byType(ScrollableBottomSheetFrame));
      final screenHeight = tester.getSize(find.byType(MaterialApp)).height;
      expect(frameSize.height, lessThanOrEqualTo(screenHeight * 0.8 + 0.1));

      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      await tester.tap(find.text('打开时间轮'));
      await tester.pumpAndSettle();
      expect(find.text('选择时间'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('kZhLocalizationsDelegates 提供首帧同步简体中文 Material/Cupertino 文案', (
    tester,
  ) async {
    late MaterialLocalizations materialLoc;
    late CupertinoLocalizations cupertinoLoc;

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh', 'CN'),
        supportedLocales: const <Locale>[Locale('zh', 'CN')],
        localizationsDelegates: kZhLocalizationsDelegates,
        home: Builder(
          builder: (context) {
            materialLoc = MaterialLocalizations.of(context);
            cupertinoLoc = CupertinoLocalizations.of(context);
            return const SizedBox.shrink();
          },
        ),
      ),
    );

    expect(materialLoc, isA<ZhMaterialLocalizations>());
    expect(cupertinoLoc, isA<ZhCupertinoLocalizations>());
    expect(materialLoc.copyButtonLabel, '复制');
    expect(materialLoc.pasteButtonLabel, '粘贴');
    expect(materialLoc.cutButtonLabel, '剪切');
    expect(materialLoc.selectAllButtonLabel, '全选');
    expect(materialLoc.backButtonTooltip, '返回');
    expect(materialLoc.licensesPageTitle, '许可');
    expect(materialLoc.licensesPackageDetailText(3), '3 项许可');
    expect(cupertinoLoc.copyButtonLabel, '复制');
    expect(cupertinoLoc.cancelButtonLabel, '取消');
  });

  testWidgets('showAppMenu 与 AppMenuScope.isActiveOf 零 ModalRoute.of 订阅泄漏', (
    tester,
  ) async {
    var triggerBuilds = 0;
    late BuildContext navCtx;

    await tester.pumpWidget(
      MaterialApp(
        theme: buildLightTheme(
          routeWrapper: (context, child) => AppMenuScope(child: child),
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) {
              navCtx = context;
              return Center(
                child: Builder(
                  builder: (triggerCtx) {
                    triggerBuilds++;
                    return TactileSurfaceButton(
                      onMenuOpen: (anchorCtx, dragPointer) {
                        expect(AppMenuScope.isActiveOf(anchorCtx), isTrue);
                        showAppMenu<String>(
                          context: anchorCtx,
                          dragPointer: dragPointer,
                          items: const <AppMenuItem<String>>[
                            AppMenuItem<String>(value: 'a', label: '无泄漏项'),
                          ],
                          onSelected: (_) {},
                        );
                      },
                      child: const Padding(
                        padding: EdgeInsets.all(12),
                        child: Text('无订阅泄漏按钮'),
                      ),
                    );
                  },
                ),
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(triggerBuilds, 1);

    // 打开并关闭一次菜单后，推入并关闭新路由/弹窗，触发按钮宿主绝不应因 _ModalScopeStatus 重建。
    await tester.tap(find.text('无订阅泄漏按钮'));
    await tester.pumpAndSettle();
    expect(find.text('无泄漏项'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(find.text('无泄漏项'), findsNothing);
    expect(triggerBuilds, 1);

    final dialogFuture = showDialog<void>(
      context: navCtx,
      builder: (_) => const AlertDialog(content: Text('测试弹窗')),
    );
    await tester.pumpAndSettle();
    expect(find.text('测试弹窗'), findsOneWidget);
    expect(triggerBuilds, 1);

    Navigator.of(navCtx).pop();
    await dialogFuture;
    await tester.pumpAndSettle();
    expect(triggerBuilds, 1);
  });

  testWidgets('ZhMaterialLocalizations 保持 CJK ScriptCategory.dense 排版基线', (
    tester,
  ) async {
    late ScriptCategory category;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh', 'CN'),
        supportedLocales: const <Locale>[Locale('zh', 'CN')],
        localizationsDelegates: kZhLocalizationsDelegates,
        home: Builder(
          builder: (context) {
            category = MaterialLocalizations.of(context).scriptCategory;
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    expect(category, ScriptCategory.dense);
  });
}

class _DisposeNotifyHelper extends StatefulWidget {
  const _DisposeNotifyHelper({required this.onDispose});
  final VoidCallback onDispose;

  @override
  State<_DisposeNotifyHelper> createState() => _DisposeNotifyHelperState();
}

class _DisposeNotifyHelperState extends State<_DisposeNotifyHelper> {
  @override
  void dispose() {
    widget.onDispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

class _RecordingPaintingContext extends PaintingContext {
  _RecordingPaintingContext(
    super.containerLayer,
    super.estimatedBounds,
    this._canvas,
  );

  final Canvas _canvas;

  @override
  Canvas get canvas => _canvas;

  void finish() => stopRecordingIfNeeded();
}

class _RecordingCanvas implements Canvas {
  _RecordingCanvas._(this._recorder, this._inner, this._events);

  factory _RecordingCanvas(List<String> events) {
    final recorder = PictureRecorder();
    return _RecordingCanvas._(recorder, Canvas(recorder), events);
  }

  final PictureRecorder _recorder;
  final Canvas _inner;
  final List<String> _events;

  void finish() {
    _recorder.endRecording().dispose();
  }

  @override
  void drawRRect(RRect rrect, Paint paint) {
    if (paint.maskFilter != null) {
      _events.add('shadow');
    } else if (paint.color == Colors.white) {
      _events.add('surface');
    }
    _inner.drawRRect(rrect, paint);
  }

  @override
  int getSaveCount() => _inner.getSaveCount();

  @override
  Rect getLocalClipBounds() => _inner.getLocalClipBounds();

  @override
  Rect getDestinationClipBounds() => _inner.getDestinationClipBounds();

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

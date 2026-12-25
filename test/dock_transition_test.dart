/// Dock 栏翻页打断动画与连续衔接测试。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qustschedule/pages/academic_page.dart';
import 'package:qustschedule/pages/home_shell.dart';
import 'package:qustschedule/pages/settings_page.dart';
import 'package:qustschedule/pages/timetable_list_page.dart';
import 'package:qustschedule/src/app_model.dart';
import 'package:qustschedule/src/preferences_repository.dart';
import 'package:qustschedule/src/schedule_service.dart';
import 'package:qustschedule/theme/app_theme.dart';
import 'package:qustschedule/widgets/app_menu.dart';
import 'package:qustschedule/widgets/floating_dock.dart';
import 'package:zf_academic/zf_academic_io.dart';

import 'support/fake_backend.dart';

AppModel _buildModel({FakeBackend? backend}) {
  final fake = backend ?? FakeBackend();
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
    week: 1,
    termStart: DateTime(2026, 9, 7),
  );
  return model;
}

Widget _wrapHome(AppModel model) {
  return MaterialApp(
    theme: buildLightTheme(
      routeWrapper: (BuildContext context, Widget child) =>
          AppMenuScope(child: child),
    ),
    home: HomeShell(model: model),
  );
}

double _shellPosition(WidgetTester tester) {
  final Transform transform = tester.widget<Transform>(
    find.byKey(const ValueKey<String>('shell-page-0')),
  );
  final double width = tester.getSize(find.byType(HomeShell)).width;
  if (width <= 0) return 0;
  return -transform.transform.getTranslation().x / width;
}

Finder _dockLabel(String label) =>
    find.descendant(of: find.byType(FloatingDock), matching: find.text(label));

void main() {
  group('Dock 翻页打断与菜单跟随测试', () {
    testWidgets('滑行中途即可点击目标页开关与滚动列表，底层翻页动画继续平滑落位', (tester) async {
      final model = _buildModel();
      addTearDown(model.dispose);

      await tester.pumpWidget(_wrapHome(model));
      await tester.pumpAndSettle();
      expect(_shellPosition(tester), closeTo(0.0, 0.001));
      expect(model.prefs.showTeacher, isTrue);

      await tester.tap(_dockLabel('设置'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 96));

      final midPos = _shellPosition(tester);
      expect(midPos, greaterThan(1.2));
      expect(midPos, lessThan(1.92));

      await tester.tap(find.text('自动同步课表与学业'));
      await tester.pump();
      expect(model.prefs.autoRefresh, isFalse);

      final afterTapPos = _shellPosition(tester);
      expect(afterTapPos, greaterThanOrEqualTo(midPos));
      expect(afterTapPos, lessThan(1.98));

      final settingsScrollable = find.descendant(
        of: find.byType(SettingsPage),
        matching: find.byType(Scrollable),
      );
      final scrollableState = tester.state<ScrollableState>(settingsScrollable);
      expect(scrollableState.position.pixels, closeTo(0.0, 0.5));

      await tester.drag(settingsScrollable, const Offset(0, -180));
      await tester.pump();
      expect(scrollableState.position.pixels, greaterThan(80.0));

      await tester.pumpAndSettle();
      expect(_shellPosition(tester), closeTo(2.0, 0.001));
      expect(scrollableState.position.pixels, greaterThan(80.0));
    });

    testWidgets('滑行中途直接点进二级页再返回，首页稳稳落在目标页且绝不卡半路', (tester) async {
      final model = _buildModel();
      addTearDown(model.dispose);

      await tester.pumpWidget(_wrapHome(model));
      await tester.pumpAndSettle();

      await tester.tap(_dockLabel('设置'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 96));
      final midPos = _shellPosition(tester);
      expect(midPos, greaterThan(1.2));
      expect(midPos, lessThan(1.92));

      await tester.tap(find.text('作息时间表'));
      await tester.pumpAndSettle();
      expect(find.byType(TimetableListPage), findsOneWidget);

      Navigator.of(tester.element(find.byType(TimetableListPage))).pop();
      await tester.pumpAndSettle();
      expect(find.byType(TimetableListPage), findsNothing);
      expect(_shellPosition(tester), closeTo(2.0, 0.001));
    });

    testWidgets('离场页立刻锁死防误触，按住 Dock 拖拽预览期间屏蔽内容区、松手即解锁', (tester) async {
      final model = _buildModel();
      addTearDown(model.dispose);

      await tester.pumpWidget(_wrapHome(model));
      await tester.pumpAndSettle();

      await tester.tap(_dockLabel('设置'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      expect(_shellPosition(tester), lessThan(1.5));

      final courseFinder = find.text('电力电子技术');
      expect(courseFinder, findsOneWidget);
      await tester.tap(courseFinder, warnIfMissed: false);
      await tester.pump();
      expect(find.text('上课地点'), findsNothing);

      await tester.pumpAndSettle();
      expect(_shellPosition(tester), closeTo(2.0, 0.001));

      final drag = await tester.startGesture(
        tester.getCenter(_dockLabel('设置')),
      );
      await tester.pump(const Duration(milliseconds: 16));
      await drag.moveTo(tester.getCenter(_dockLabel('课表')));
      await tester.pump(const Duration(milliseconds: 48));

      await tester.tap(find.text('自动同步课表与学业'), warnIfMissed: false);
      await tester.pump();
      expect(model.prefs.autoRefresh, isTrue);

      await drag.up();
      await tester.pump();
      await tester.pumpAndSettle();
      expect(_shellPosition(tester), closeTo(0.0, 0.001));

      await tester.tap(find.text('电力电子技术'));
      await tester.pumpAndSettle();
      expect(find.text('高密校区 M1-239'), findsWidgets);
      Navigator.of(tester.element(find.byType(HomeShell))).pop();
      await tester.pumpAndSettle();
    });

    testWidgets('跨页直达（课表↔设置）全程单调不误停学业页，反向折返无反冲，同向续速平滑无跳变', (tester) async {
      final model = _buildModel();
      addTearDown(model.dispose);

      await tester.pumpWidget(_wrapHome(model));
      await tester.pumpAndSettle();

      await tester.tap(_dockLabel('设置'));
      await tester.pump();
      double prev = _shellPosition(tester);
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 12));
        final cur = _shellPosition(tester);
        expect(cur, greaterThanOrEqualTo(prev - 1e-4));
        expect(cur, lessThanOrEqualTo(2.001));
        prev = cur;
      }
      await tester.pumpAndSettle();
      expect(_shellPosition(tester), closeTo(2.0, 0.001));

      await tester.tap(_dockLabel('课表'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 48));
      final turnPos = _shellPosition(tester);
      expect(turnPos, greaterThan(0.2));
      expect(turnPos, lessThan(1.8));

      await tester.tap(_dockLabel('设置'));
      await tester.pump();
      final immediatelyAfterTurn = _shellPosition(tester);
      expect((immediatelyAfterTurn - turnPos).abs(), lessThan(0.08));

      double revPrev = immediatelyAfterTurn;
      for (var i = 0; i < 25; i++) {
        await tester.pump(const Duration(milliseconds: 12));
        final cur = _shellPosition(tester);
        expect(cur, greaterThanOrEqualTo(revPrev - 1e-4));
        expect(cur, lessThanOrEqualTo(2.001));
        revPrev = cur;
      }
      await tester.pumpAndSettle();
      expect(_shellPosition(tester), closeTo(2.0, 0.001));

      await tester.tap(_dockLabel('课表'));
      await tester.pumpAndSettle();
      expect(_shellPosition(tester), closeTo(0.0, 0.001));

      await tester.tap(_dockLabel('学业'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      final beforeRedirect = _shellPosition(tester);
      expect(beforeRedirect, greaterThan(0.1));
      expect(beforeRedirect, lessThan(0.95));

      await tester.tap(_dockLabel('设置'));
      await tester.pump();
      final afterRedirect = _shellPosition(tester);
      expect((afterRedirect - beforeRedirect).abs(), lessThan(0.08));

      await tester.pump(const Duration(milliseconds: 16));
      final firstStep = _shellPosition(tester);
      expect(firstStep - afterRedirect, greaterThan(0.12));

      await tester.pumpAndSettle();
      expect(_shellPosition(tester), closeTo(2.0, 0.001));
      expect(find.byType(AcademicPage, skipOffstage: false), findsOneWidget);
    });

    testWidgets('滑行中途按住 Dock 拖拽接管无跳变，松手平滑落位新目标页', (tester) async {
      final model = _buildModel();
      addTearDown(model.dispose);

      await tester.pumpWidget(_wrapHome(model));
      await tester.pumpAndSettle();

      await tester.tap(_dockLabel('设置'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 48));
      final midPos = _shellPosition(tester);
      expect(midPos, greaterThan(0.3));
      expect(midPos, lessThan(1.8));

      final drag = await tester.startGesture(
        tester.getCenter(_dockLabel('设置')),
      );
      await tester.pump();
      await drag.moveTo(tester.getCenter(_dockLabel('学业')));
      await tester.pump(const Duration(milliseconds: 32));
      await drag.up();
      await tester.pump();
      await tester.pumpAndSettle();

      expect(_shellPosition(tester), closeTo(1.0, 0.001));
      expect(find.byType(AcademicPage), findsOneWidget);
    });

    testWidgets('切页时已展开菜单随原页面一同划走并平滑收起，绝不滞留在新页面上', (tester) async {
      final model = _buildModel();
      addTearDown(model.dispose);

      await tester.pumpWidget(_wrapHome(model));
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await tester.pumpAndSettle();

      final menuMaterial = find
          .ancestor(of: find.text('校准当前周次'), matching: find.byType(Material))
          .first;
      final initialLeft = tester.getRect(menuMaterial).left;

      await tester.tap(_dockLabel('设置'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));

      expect(find.text('校准当前周次'), findsOneWidget);
      final movingLeft = tester.getRect(menuMaterial).left;
      expect(movingLeft, lessThan(initialLeft - 40.0));

      await tester.pumpAndSettle();
      expect(find.text('校准当前周次'), findsNothing);
      expect(_shellPosition(tester), closeTo(2.0, 0.001));
    });

    testWidgets('弹出软键盘（viewInsets.bottom > 0）时底部 FloatingDock 不被顶起也不下沉', (
      tester,
    ) async {
      final model = _buildModel();
      addTearDown(model.dispose);
      tester.view.padding = const FakeViewPadding(bottom: 24);
      tester.view.viewPadding = const FakeViewPadding(bottom: 24);
      tester.view.viewInsets = FakeViewPadding.zero;
      addTearDown(() {
        tester.view.resetPadding();
        tester.view.resetViewPadding();
        tester.view.resetViewInsets();
      });

      await tester.pumpWidget(_wrapHome(model));
      await tester.pumpAndSettle();

      final beforeRect = tester.getRect(find.byType(FloatingDock));

      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      tester.view.padding = FakeViewPadding.zero;
      await tester.pumpAndSettle();

      final duringImeRect = tester.getRect(find.byType(FloatingDock));
      expect(duringImeRect, beforeRect);
    });
  });
}

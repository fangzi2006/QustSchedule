import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qustschedule/pages/about_page.dart';
import 'package:qustschedule/pages/changelog_page.dart';
import 'package:qustschedule/pages/reminder_page.dart';
import 'package:qustschedule/src/academic_cache.dart';
import 'package:qustschedule/src/app_model.dart';
import 'package:qustschedule/src/preferences_repository.dart';
import 'package:qustschedule/src/reminder_gateway.dart';
import 'package:qustschedule/src/reminder_service.dart';
import 'package:qustschedule/src/route_settled.dart';
import 'package:qustschedule/src/schedule_service.dart';
import 'package:qustschedule/theme/app_theme.dart';
import 'package:qustschedule/widgets/app_menu.dart' show AppMenuScope;
import 'package:qustschedule/widgets/page_skeleton.dart';
import 'package:qustschedule/widgets/tactile_button.dart';
import 'package:zf_academic/zf_academic_io.dart';

import 'support/fake_backend.dart';
import 'support/fake_reminder_gateway.dart';

const String _transitionBaseUrl = 'https://jw.example.edu.cn/jwglxt';

AppModel _buildTransitionTestModel() {
  final fake = FakeBackend();
  final repo = FakeSessionRepository();
  final creds = InMemoryCredentialStore();
  return AppModel(
    service: ScheduleService(
      credentials: creds,
      cookieStorage: repo,
      backendFactory: (_) => fake,
      baseUrl: _transitionBaseUrl,
    ),
    repository: repo,
    credentials: creds,
    preferences: Preferences.inMemory(),
    scheduleCache: FakeScheduleCache(),
    examCache: InMemoryExamCache(),
    gradesCache: InMemoryGradesCache(),
    schoolBaseUrl: _transitionBaseUrl,
  );
}

void main() {
  group('二级页平滑转场与交互测试', () {
    setUp(() {
      ChangelogPage.resetCache();
      rootBundle.evict('CHANGELOG.md');
    });

    tearDown(() {
      ChangelogPage.resetCache();
      LicenseTextPage.resetCache();
      rootBundle.evict('CHANGELOG.md');
    });

    Widget buildTestApp({
      required Widget home,
      TargetPlatform platform = TargetPlatform.android,
      bool wrapMenuScope = true,
    }) {
      return MaterialApp(
        theme: buildLightTheme(
          routeWrapper: wrapMenuScope
              ? (BuildContext context, Widget child) =>
                    AppMenuScope(child: child)
              : null,
        ).copyWith(platform: platform),
        scrollBehavior: AppScrollBehavior(),
        home: home,
      );
    }

    testWidgets('完整入场与完整退场连续全屏滑行、背层联动、收尾柔和减速且不使用离屏合成', (tester) async {
      const firstKey = ValueKey<String>('first-page');
      const secondKey = ValueKey<String>('second-page');

      await tester.pumpWidget(
        buildTestApp(
          home: Scaffold(
            key: firstKey,
            body: Builder(
              builder: (context) => Center(
                child: ElevatedButton(
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => Scaffold(
                          key: secondKey,
                          appBar: AppBar(
                            leading: const TactileBackButton(),
                            title: const Text('二级页'),
                          ),
                          body: const Center(child: Text('内容')),
                        ),
                      ),
                    );
                  },
                  child: const Text('打开二级页'),
                ),
              ),
            ),
          ),
        ),
      );

      final width =
          tester.view.physicalSize.width / tester.view.devicePixelRatio;
      expect(tester.getTopLeft(find.byKey(firstKey)).dx, 0.0);

      await tester.tap(find.text('打开二级页'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1));

      final enterX0 = tester.getTopLeft(find.byKey(secondKey)).dx;
      expect(enterX0, greaterThan(width * 0.95));

      final enterPositions = <double>[enterX0];
      final firstExitPositions = <double>[
        tester.getTopLeft(find.byKey(firstKey)).dx,
      ];
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 40));
        if (i == 1) {
          expect(find.byType(SnapshotWidget), findsNothing);
          expect(
            find.ancestor(
              of: find.text('内容'),
              matching: find.byType(FadeTransition),
            ),
            findsNothing,
          );
          expect(
            find.ancestor(of: find.text('内容'), matching: find.byType(Opacity)),
            findsNothing,
          );
          expect(
            find.ancestor(
              of: find.text('内容'),
              matching: find.byType(SlideTransition),
            ),
            findsAtLeastNWidgets(1),
          );
        }
        enterPositions.add(tester.getTopLeft(find.byKey(secondKey)).dx);
        firstExitPositions.add(tester.getTopLeft(find.byKey(firstKey)).dx);
      }
      await tester.pumpAndSettle();

      expect(tester.getTopLeft(find.byKey(secondKey)).dx, 0.0);
      for (var i = 1; i < enterPositions.length; i++) {
        expect(enterPositions[i], lessThanOrEqualTo(enterPositions[i - 1]));
        expect(
          firstExitPositions[i],
          lessThanOrEqualTo(firstExitPositions[i - 1]),
        );
      }
      expect(firstExitPositions[3], lessThan(-10.0));

      final enterFirstStep = enterPositions[0] - enterPositions[1];
      final enterLastStep = enterPositions[5] - enterPositions[6];
      expect(enterFirstStep, greaterThan(enterLastStep * 2));

      await tester.tap(find.byType(BackButton));
      await tester.pump();

      final exitStartX = tester.getTopLeft(find.byKey(secondKey)).dx;
      expect(exitStartX, closeTo(0.0, 0.01));

      final exitPositions = <double>[exitStartX];
      final firstReturnPositions = <double>[
        tester.getTopLeft(find.byKey(firstKey)).dx,
      ];
      const stepMs = 40;
      for (var elapsed = stepMs; elapsed < 240; elapsed += stepMs) {
        await tester.pump(const Duration(milliseconds: stepMs));
        exitPositions.add(tester.getTopLeft(find.byKey(secondKey)).dx);
        firstReturnPositions.add(tester.getTopLeft(find.byKey(firstKey)).dx);
      }
      await tester.pump(const Duration(milliseconds: 35));
      final nearEndX = tester.getTopLeft(find.byKey(secondKey)).dx;
      expect(nearEndX, greaterThan(width * 0.96));

      for (var i = 1; i < exitPositions.length; i++) {
        expect(exitPositions[i], greaterThan(exitPositions[i - 1]));
        expect(
          firstReturnPositions[i],
          greaterThan(firstReturnPositions[i - 1]),
        );
      }

      final exitFirstStep = exitPositions[1] - exitPositions[0];
      final exitLastStep =
          exitPositions.last - exitPositions[exitPositions.length - 2];
      expect(exitFirstStep, greaterThan(exitLastStep * 2));

      await tester.pumpAndSettle();
      expect(find.byKey(secondKey), findsNothing);
      expect(tester.getTopLeft(find.byKey(firstKey)).dx, 0.0);
    });

    testWidgets('入场中途返回、同路由往返折返（forward -> reverse -> forward）及直接拖拽回退均平滑无跳变', (
      tester,
    ) async {
      const firstKey = ValueKey<String>('first-page');
      const secondKey = ValueKey<String>('second-page');
      late _ExposedControllerRoute<void> activeRoute;

      await tester.pumpWidget(
        buildTestApp(
          home: Scaffold(
            key: firstKey,
            body: Builder(
              builder: (context) => Center(
                child: ElevatedButton(
                  onPressed: () {
                    activeRoute = _ExposedControllerRoute<void>(
                      builder: (_) => Scaffold(
                        key: secondKey,
                        appBar: AppBar(
                          leading: const TactileBackButton(),
                          title: const Text('可控二级页'),
                        ),
                        body: const SizedBox.expand(),
                      ),
                    );
                    Navigator.of(context).push(activeRoute);
                  },
                  child: const Text('推入可控页'),
                ),
              ),
            ),
          ),
        ),
      );

      final width =
          tester.view.physicalSize.width / tester.view.devicePixelRatio;
      await tester.tap(find.text('推入可控页'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 90));

      // 1. 半途逆转（forward -> reverse）且折返瞬间零跳变
      final dxBeforeReverse = tester.getTopLeft(find.byKey(secondKey)).dx;
      final firstDxBeforeReverse = tester.getTopLeft(find.byKey(firstKey)).dx;
      expect(dxBeforeReverse, greaterThan(20.0));
      expect(dxBeforeReverse, lessThan(width - 20.0));

      final ctrl = activeRoute.exposedController!;
      ctrl.reverse();
      await tester.pump();
      expect(
        tester.getTopLeft(find.byKey(secondKey)).dx,
        closeTo(dxBeforeReverse, 0.01),
      );
      expect(
        tester.getTopLeft(find.byKey(firstKey)).dx,
        closeTo(firstDxBeforeReverse, 0.01),
      );
      await tester.pump(const Duration(milliseconds: 50));

      final dxBeforeReforward = tester.getTopLeft(find.byKey(secondKey)).dx;
      final firstDxBeforeReforward = tester.getTopLeft(find.byKey(firstKey)).dx;
      expect(dxBeforeReforward, greaterThan(dxBeforeReverse));
      expect(dxBeforeReforward, lessThan(width));

      // 2. 退场半途再次转回入场（reverse -> forward）：折返点零跳变，且单调平滑归零
      ctrl.forward();
      await tester.pump();
      expect(
        tester.getTopLeft(find.byKey(secondKey)).dx,
        closeTo(dxBeforeReforward, 0.01),
      );
      expect(
        tester.getTopLeft(find.byKey(firstKey)).dx,
        closeTo(firstDxBeforeReforward, 0.01),
      );

      var prevDx = tester.getTopLeft(find.byKey(secondKey)).dx;
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 30));
        final dx = tester.getTopLeft(find.byKey(secondKey)).dx;
        expect(dx, lessThanOrEqualTo(prevDx + 0.01));
        prevDx = dx;
      }
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.byKey(secondKey)).dx, 0.0);

      // 3. 完成状态直接向回拖拽（controller.value = 0.8 -> 0.6 -> 0.4 -> 0.2）
      final draggedXs = <double>[];
      for (final raw in <double>[0.8, 0.6, 0.4, 0.2]) {
        ctrl.value = raw;
        await tester.pump();
        draggedXs.add(tester.getTopLeft(find.byKey(secondKey)).dx);
      }
      for (var i = 1; i < draggedXs.length; i++) {
        expect(draggedXs[i], greaterThan(draggedXs[i - 1] + 5.0));
      }

      ctrl.forward();
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.byKey(secondKey)).dx, 0.0);

      // 4. 退回首页后再测一次入场半途直接点击 BackButton 完整退场至屏外
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      await tester.tap(find.text('推入可控页'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 90));
      final midPopStart = tester.getTopLeft(find.byKey(secondKey)).dx;
      await tester.tap(find.byType(BackButton));
      await tester.pump();
      expect(
        tester.getTopLeft(find.byKey(secondKey)).dx,
        closeTo(midPopStart, 0.01),
      );
      await tester.pump(const Duration(milliseconds: 32));
      expect(
        tester.getTopLeft(find.byKey(secondKey)).dx,
        greaterThan(midPopStart),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(secondKey), findsNothing);
      expect(tester.getTopLeft(find.byKey(firstKey)).dx, 0.0);
    });

    testWidgets('动画没播放完但是用户已经在新页面上操作：点击、滚动与连续进下一级均立即响应', (tester) async {
      var actionTapCount = 0;
      final scrollController = ScrollController();
      addTearDown(scrollController.dispose);

      await tester.pumpWidget(
        buildTestApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: ElevatedButton(
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (pageContext) => Scaffold(
                          appBar: AppBar(
                            leading: const TactileBackButton(),
                            title: const Text('列表页'),
                          ),
                          body: ListView(
                            controller: scrollController,
                            children: <Widget>[
                              Padding(
                                padding: const EdgeInsets.all(16),
                                child: TactileActionButton(
                                  onPressed: () => actionTapCount++,
                                  label: const Text('立即操作'),
                                ),
                              ),
                              ListTile(
                                title: const Text('打开三级页'),
                                onTap: () {
                                  Navigator.of(pageContext).push(
                                    MaterialPageRoute<void>(
                                      builder: (_) => Scaffold(
                                        appBar: AppBar(
                                          leading: const TactileBackButton(),
                                          title: const Text('三级页'),
                                        ),
                                        body: const Center(child: Text('三级内容')),
                                      ),
                                    ),
                                  );
                                },
                              ),
                              for (var i = 0; i < 30; i++)
                                ListTile(title: Text('条目 $i')),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                  child: const Text('进入列表页'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('进入列表页'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 70));

      await tester.tap(find.text('立即操作'));
      await tester.pump();
      expect(actionTapCount, 1);

      expect(scrollController.offset, 0.0);
      await tester.drag(find.byType(ListView), const Offset(0, -180));
      await tester.pump();
      final offsetMidTransition = scrollController.offset;
      expect(offsetMidTransition, greaterThan(100.0));

      await tester.pumpAndSettle();
      expect(scrollController.offset, closeTo(offsetMidTransition, 0.5));

      scrollController.jumpTo(0);
      await tester.pump();
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();

      await tester.tap(find.text('进入列表页'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 70));
      await tester.tap(find.text('打开三级页'));
      await tester.pumpAndSettle();
      expect(find.text('三级内容'), findsOneWidget);

      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text('列表页'), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text('进入列表页'), findsOneWidget);
    });

    testWidgets('ChangelogPage 与 LicenseTextPage 入场失败落稳后展示错误与重试，点击重试正常恢复', (
      tester,
    ) async {
      ChangelogPage.resetCache();
      LicenseTextPage.resetCache();
      addTearDown(() {
        ChangelogPage.resetCache();
        LicenseTextPage.resetCache();
        tester.binding.defaultBinaryMessenger.setMockMessageHandler(
          'flutter/assets',
          null,
        );
      });

      var changelogAttempts = 0;
      var licenseAttempts = 0;
      tester.binding.defaultBinaryMessenger.setMockMessageHandler(
        'flutter/assets',
        (message) async {
          final key = utf8.decode(
            message!.buffer.asUint8List(
              message.offsetInBytes,
              message.lengthInBytes,
            ),
          );
          if (key == 'CHANGELOG.md') {
            changelogAttempts++;
            if (changelogAttempts == 1) return null;
            final bytes = utf8.encode(
              '## [9.9.9] - 2026-11-22\n\n### 新增\n\n- 更新日志重试恢复\n',
            );
            return ByteData.sublistView(Uint8List.fromList(bytes));
          }
          if (key == 'LICENSE') {
            licenseAttempts++;
            if (licenseAttempts == 1) return null;
            final bytes = utf8.encode('GPL LICENSE RECOVERED\n\nParagraph 2\n');
            return ByteData.sublistView(Uint8List.fromList(bytes));
          }
          return null;
        },
      );

      await tester.pumpWidget(
        buildTestApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  ElevatedButton(
                    onPressed: () => ChangelogPage.open(context),
                    child: const Text('open-changelog-err'),
                  ),
                  ElevatedButton(
                    onPressed: () => LicenseTextPage.open(context),
                    child: const Text('open-license-err'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      // 1. ChangelogPage 加载失败立即展示错误并支持点击重试恢复（无写死 260ms 等待）
      await tester.tap(find.text('open-changelog-err'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('重试'), findsOneWidget);
      expect(find.textContaining('无法加载更新日志'), findsOneWidget);

      await tester.pumpAndSettle();
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(find.text('重试'), findsNothing);
      expect(find.text('v9.9.9'), findsOneWidget);
      expect(find.text('更新日志重试恢复'), findsOneWidget);

      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();

      // 2. LicenseTextPage 加载失败立即展示错误与重试按钮（无写死 260ms 等待）
      await tester.tap(find.text('open-license-err'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('协议文件读取失败'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);

      await tester.pumpAndSettle();

      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(find.text('重试'), findsNothing);
      expect(find.text('GPL LICENSE RECOVERED'), findsOneWidget);
    });

    testWidgets(
      'scheduleAfterRouteSettled 等待入场转场完成，中途退场取消、取消返回（reverse -> forward）仍正常触发',
      (tester) async {
        late _ExposedControllerRoute<void> controlledRoute;
        await tester.pumpWidget(
          buildTestApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Column(
                  children: <Widget>[
                    ElevatedButton(
                      onPressed: () {
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => const _RouteSettledProbePage(),
                          ),
                        );
                      },
                      child: const Text('push'),
                    ),
                    ElevatedButton(
                      onPressed: () {
                        controlledRoute = _ExposedControllerRoute<void>(
                          builder: (_) => const _RouteSettledProbePage(),
                        );
                        Navigator.of(context).push(controlledRoute);
                      },
                      child: const Text('push-controlled'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        _RouteSettledProbePage.ranCount = 0;
        await tester.tap(find.text('push'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        // 入场动画未结束前绝不抢跑执行。
        expect(_RouteSettledProbePage.ranCount, 0);

        // 在转场中途直接 pop 退场，已注册任务应立即取消，之后也不会补跑。
        Navigator.of(tester.element(find.byType(_RouteSettledProbePage))).pop();
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 300));
        expect(_RouteSettledProbePage.ranCount, 0);

        // 入场中途触发取消返回（forward -> reverse -> forward -> completed），不应作废任务。
        await tester.tap(find.text('push-controlled'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(_RouteSettledProbePage.ranCount, 0);
        controlledRoute.exposedController!.reverse();
        await tester.pump(const Duration(milliseconds: 30));
        controlledRoute.exposedController!.forward();
        await tester.pumpAndSettle();
        expect(_RouteSettledProbePage.ranCount, 1);

        // 若调用方未显式 cancel 但 isMounted 变为 false，回调阶段应安全忽略并不再触发。
        var simulatedMounted = true;
        var orphanRan = false;
        final orphanHandle = scheduleAfterRouteSettled(
          context: tester.element(find.byType(_RouteSettledProbePage)),
          isMounted: () => simulatedMounted,
          task: () => orphanRan = true,
        );
        simulatedMounted = false;
        await tester.pump();
        expect(orphanRan, isFalse);
        expect(orphanHandle.isDone, isTrue);
      },
    );

    testWidgets('LicenseTextPage 分段重排预处理、支持 loadParagraphs 缓存复用与懒列表渲染', (
      tester,
    ) async {
      final paragraphs = LicenseTextPage.reflowParagraphs(
        'Line one\r\ncontinued.\r\n\r\nSecond paragraph\nline two.\n\n  \nThird.\n',
      );
      expect(paragraphs, <String>[
        'Line one continued.',
        'Second paragraph line two.',
        'Third.',
      ]);

      LicenseTextPage.resetCache();
      final first = await tester.runAsync(
        () => LicenseTextPage.loadParagraphs(),
      );
      final second = await tester.runAsync(
        () => LicenseTextPage.loadParagraphs(),
      );
      expect(first, isNotNull);
      expect(first, isNotEmpty);
      expect(identical(first, second), isTrue);

      await tester.pumpWidget(buildTestApp(home: const LicenseTextPage()));
      // 命中缓存后首帧直接渲染文本，不先展示全屏转圈。
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.textContaining('GNU GENERAL PUBLIC LICENSE'), findsOneWidget);
      expect(find.byType(ListView), findsOneWidget);
    });

    test('reflowLicenseBytes 可在真实后台 Isolate 中解码并分段重排协议全文', () async {
      final rawBytes = Uint8List.fromList(
        utf8.encode('First line\r\nwrapped.\r\n\r\nSecond\nparagraph.\n'),
      );
      final paragraphs = await Isolate.run(() => reflowLicenseBytes(rawBytes));
      expect(paragraphs, <String>['First line wrapped.', 'Second paragraph.']);
    });

    testWidgets('ReminderPage 慢速初始查询晚于落稳返回时不丢失，且不会覆盖中途用户触发的新状态', (
      tester,
    ) async {
      final model = _buildTransitionTestModel();
      final firstCompleter = Completer<ReminderRuntimeStatus>();
      final gateway = _SlowFirstStatusGateway(firstCompleter);
      final service = ReminderService(
        model: model,
        gateway: gateway,
        debounce: const Duration(milliseconds: 1),
      );

      await tester.pumpWidget(
        buildTestApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) =>
                          ReminderPage(model: model, service: service),
                    ),
                  );
                },
                child: const Text('open-slow-reminder'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open-slow-reminder'));
      await tester.pumpAndSettle();
      // 初始查询仍未返回，落稳后继续显示查询中。
      expect(gateway.statusCount, 1);
      expect(find.text('查询中...'), findsWidgets);

      // 慢查询在落稳后完成，UI 立即更新（scheduled = 7, exactAlarmAllowed = true）。
      firstCompleter.complete(
        const ReminderRuntimeStatus(
          notificationPermission: true,
          notificationsEnabled: true,
          exactAlarmAllowed: true,
          batteryOptimizationIgnored: true,
          scheduled: 7,
          style: 'banner',
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('查询中...'), findsNothing);
      expect(find.text('7 条'), findsOneWidget);
      expect(find.text('精确闹钟'), findsOneWidget);

      // 退回后再测一次：慢初始查询尚未返回时用户主动切换开关，晚到的旧结果不得覆盖新状态。
      Navigator.of(tester.element(find.byType(ReminderPage))).pop();
      await tester.pumpAndSettle();

      final staleCompleter = Completer<ReminderRuntimeStatus>();
      final gateway2 = _SlowFirstStatusGateway(
        staleCompleter,
        statusValue: const ReminderRuntimeStatus(
          notificationPermission: true,
          notificationsEnabled: true,
          exactAlarmAllowed: false,
          batteryOptimizationIgnored: false,
          scheduled: 2,
          style: 'banner',
        ),
      );
      final service2 = ReminderService(
        model: model,
        gateway: gateway2,
        debounce: const Duration(milliseconds: 1),
      );
      addTearDown(() {
        service2.dispose();
        service.dispose();
        model.dispose();
      });
      await tester.pumpWidget(
        buildTestApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) =>
                          ReminderPage(model: model, service: service2),
                    ),
                  );
                },
                child: const Text('open-race-reminder'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open-race-reminder'));
      await tester.pumpAndSettle();
      expect(gateway2.statusCount, 1);

      // 用户点击开关触发新一次刷新（返回 scheduled = 2, exactAlarmAllowed = false）。
      await tester.tap(find.byType(Switch).first);
      await tester.pumpAndSettle();
      expect(gateway2.statusCount, 2);
      expect(find.text('2 条'), findsOneWidget);
      expect(find.text('精确闹钟'), findsNothing);

      // 此时初始慢查询携带过期 scheduled = 99 / exactAlarmAllowed = true 晚到，应被 epoch 守卫丢弃。
      staleCompleter.complete(
        const ReminderRuntimeStatus(
          notificationPermission: true,
          notificationsEnabled: true,
          exactAlarmAllowed: true,
          batteryOptimizationIgnored: true,
          scheduled: 99,
          style: 'banner',
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('2 条'), findsOneWidget);
      expect(find.text('99 条'), findsNothing);
      expect(find.text('精确闹钟'), findsNothing);
    });

    testWidgets('过渡占位骨架在 200px 极窄分屏下零溢出且屏蔽无障碍语义遍历', (tester) async {
      tester.view.physicalSize = const Size(200, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      for (final placeholder in const <Widget>[
        CardListTransitionPlaceholder(),
        DocumentTransitionPlaceholder(),
      ]) {
        await tester.pumpWidget(
          buildTestApp(home: Scaffold(body: placeholder)),
        );
        expect(tester.takeException(), isNull);
        expect(
          find.descendant(
            of: find.byWidget(placeholder),
            matching: find.byType(ExcludeSemantics),
          ),
          findsOneWidget,
        );
      }
    });

    testWidgets('scheduleAfterRouteSettled 异步任务抛错不再被静默吞掉，统一上报至 FlutterError', (
      tester,
    ) async {
      late BuildContext pageContext;
      await tester.pumpWidget(
        buildTestApp(
          home: Builder(
            builder: (context) {
              pageContext = context;
              return const Scaffold(body: SizedBox.shrink());
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      scheduleAfterRouteSettled(
        context: pageContext,
        isMounted: () => true,
        task: () async {
          throw StateError('route-settled-async-boom');
        },
      );
      await tester.pump();
      final err = tester.takeException();
      expect(err, isA<StateError>());
      expect(err.toString(), contains('route-settled-async-boom'));
    });
  });
}

class _ExposedControllerRoute<T> extends MaterialPageRoute<T> {
  _ExposedControllerRoute({required super.builder});

  AnimationController? exposedController;

  @override
  AnimationController createAnimationController() {
    exposedController = super.createAnimationController();
    return exposedController!;
  }
}

class _SlowFirstStatusGateway extends FakeReminderGateway {
  _SlowFirstStatusGateway(this._firstCompleter, {super.statusValue});

  final Completer<ReminderRuntimeStatus> _firstCompleter;

  @override
  Future<ReminderRuntimeStatus> status() {
    if (statusCount == 0) {
      statusCount++;
      return _firstCompleter.future;
    }
    return super.status();
  }
}

class _RouteSettledProbePage extends StatefulWidget {
  const _RouteSettledProbePage();

  static int ranCount = 0;

  @override
  State<_RouteSettledProbePage> createState() => _RouteSettledProbePageState();
}

class _RouteSettledProbePageState extends State<_RouteSettledProbePage> {
  RouteSettledHandle? _handle;
  bool _scheduled = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_scheduled) return;
    _scheduled = true;
    _handle = scheduleAfterRouteSettled(
      context: context,
      isMounted: () => mounted,
      task: () => _RouteSettledProbePage.ranCount++,
    );
  }

  @override
  void dispose() {
    _handle?.cancel();
    _handle = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return const Scaffold(body: Center(child: Text('probe')));
  }
}

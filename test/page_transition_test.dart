import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qustschedule/pages/about_page.dart';
import 'package:qustschedule/pages/changelog_page.dart';
import 'package:qustschedule/pages/debug_page.dart';
import 'package:qustschedule/pages/reminder_page.dart';
import 'package:qustschedule/pages/widget_settings_page.dart';
import 'package:qustschedule/src/academic_cache.dart';
import 'package:qustschedule/src/app_model.dart';
import 'package:qustschedule/src/preferences_repository.dart';
import 'package:qustschedule/src/reminder_gateway.dart';
import 'package:qustschedule/src/reminder_service.dart';
import 'package:qustschedule/src/route_settled.dart';
import 'package:qustschedule/src/schedule_service.dart';
import 'package:qustschedule/src/widget_planner.dart';
import 'package:qustschedule/src/widget_service.dart';
import 'package:qustschedule/src/widget_style.dart';
import 'package:qustschedule/theme/app_theme.dart';
import 'package:qustschedule/widgets/app_menu.dart'
    show AppMenuItem, AppMenuScope, showAppMenu;
import 'package:qustschedule/widgets/desktop_widget_preview.dart';
import 'package:qustschedule/widgets/page_skeleton.dart';
import 'package:qustschedule/widgets/tactile_button.dart';
import 'package:zf_academic/zf_academic_io.dart';

import 'support/fake_backend.dart';
import 'support/fake_reminder_gateway.dart';
import 'support/fake_widget_gateway.dart';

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

    testWidgets('ChangelogPage 入场动画与并行加载互不干扰：滑入期仅轻量骨架、中途返回零建树、落稳直出且退场内容常驻', (
      tester,
    ) async {
      ChangelogPage.resetCache();
      addTearDown(ChangelogPage.resetCache);

      final manyReleases = <ReleaseLog>[
        for (var v = 12; v >= 1; v--)
          ReleaseLog(
            version: '$v.0.0',
            date: '2026-11-${v.toString().padLeft(2, '0')}',
            description: '版本 **$v** 更新亮点说明，用于验证入场转场与并行加载解耦。\n包含多项体验与性能优化改进。',
            sections: const <LogSection>[
              LogSection(
                title: '优化',
                items: <String>[
                  '性能优化条目一：后台 Isolate 并行解码解析，UI 线程零正则开销',
                  '性能优化条目二：260ms 滑入期仅渲染超轻量静态骨架，杜绝中途重排卡顿',
                ],
              ),
              LogSection(
                title: '修复',
                items: <String>['修复入场中途取消返回（reverse -> forward）状态监听失效的问题'],
              ),
            ],
          ),
      ];

      await tester.pumpWidget(
        buildTestApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    ElevatedButton(
                      onPressed: () {
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) =>
                                ChangelogPage(initialReleases: manyReleases),
                          ),
                        );
                      },
                      child: const Text('打开模拟日志'),
                    ),
                    ElevatedButton(
                      onPressed: () => ChangelogPage.open(context),
                      child: const Text('打开真实日志'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );

      // 1. 冷打开真实 CHANGELOG.md：未就绪时展示骨架，后台就绪后立即展示真内容且中途返回立即响应
      await tester.tap(find.text('打开真实日志'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(find.text('更新日志'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);

      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text('打开模拟日志'), findsOneWidget);

      // 2. 预加载数据推入：数据已就绪时首帧直出真内容，不强制展示 260ms 骨架屏
      await tester.tap(find.text('打开模拟日志'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 90));
      expect(find.byType(CardListTransitionPlaceholder), findsNothing);
      expect(find.byType(ListView), findsOneWidget);
      expect(find.text('v12.0.0'), findsOneWidget);

      await tester.pumpAndSettle();
      expect(find.byType(CardListTransitionPlaceholder), findsNothing);
      expect(find.byType(ListView), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('v12.0.0'), findsOneWidget);

      // 落稳后原生 ListView.separated 可正常滚动至全部版本
      await tester.scrollUntilVisible(
        find.text('v1.0.0'),
        400,
        scrollable: find.byType(Scrollable),
      );
      expect(find.text('v1.0.0'), findsOneWidget);

      // 3. 退场动画期间保持已挂载内容常驻不回退为骨架，且完整滑出屏外销毁
      final width =
          tester.view.physicalSize.width / tester.view.devicePixelRatio;
      final changelogScaffold = find.ancestor(
        of: find.text('更新日志'),
        matching: find.byType(Scaffold),
      );
      await tester.tap(find.byType(BackButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.byType(ListView), findsOneWidget);
      expect(find.byType(CardListTransitionPlaceholder), findsNothing);
      await tester.pump(const Duration(milliseconds: 145));
      expect(
        tester.getTopLeft(changelogScaffold).dx,
        greaterThan(width * 0.95),
      );
      await tester.pumpAndSettle();
      expect(find.text('更新日志'), findsNothing);
    });

    testWidgets(
      'ChangelogPage 与 LicenseTextPage 冷打开并行加载及入场取消返回（reverse -> forward）正常落稳直出',
      (tester) async {
        ChangelogPage.resetCache();
        LicenseTextPage.resetCache();
        addTearDown(() {
          ChangelogPage.resetCache();
          LicenseTextPage.resetCache();
        });

        late _ExposedControllerRoute<void> changelogRoute;

        await tester.pumpWidget(
          buildTestApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      ElevatedButton(
                        onPressed: () {
                          changelogRoute = _ExposedControllerRoute<void>(
                            builder: (_) => const ChangelogPage(),
                          );
                          Navigator.of(context).push(changelogRoute);
                        },
                        child: const Text('冷打开日志'),
                      ),
                      ElevatedButton(
                        onPressed: () {
                          Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => const LicenseTextPage(),
                            ),
                          );
                        },
                        child: const Text('冷打开协议'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );

        // 1. ChangelogPage 冷打开中途触发取消返回（forward -> reverse -> forward -> completed）
        await tester.tap(find.text('冷打开日志'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        final ctrl = changelogRoute.exposedController!;
        ctrl.reverse();
        await tester.pump(const Duration(milliseconds: 20));
        ctrl.forward();
        await tester.pumpAndSettle();

        expect(find.byType(CardListTransitionPlaceholder), findsNothing);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.byType(ListView), findsOneWidget);
        final latestVersion = parseChangelog(
          await rootBundle.loadString('CHANGELOG.md'),
        ).first.version;
        expect(find.text('v$latestVersion'), findsOneWidget);

        await tester.tap(find.byType(BackButton));
        await tester.pumpAndSettle();

        // 2. LicenseTextPage 冷打开：后台并行解码重排，就绪即展示正文（不强等 260ms）
        await tester.tap(find.text('冷打开协议'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        await tester.pumpAndSettle();
        expect(find.byType(DocumentTransitionPlaceholder), findsNothing);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.byType(ListView), findsOneWidget);
        expect(
          find.textContaining('GNU GENERAL PUBLIC LICENSE'),
          findsOneWidget,
        );
      },
    );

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

    testWidgets('推入与退场转场逐帧绘制阴影与背层遮罩期间，RepaintBoundary 隔离页面图层不重复重绘进出双方页面', (
      tester,
    ) async {
      const firstKey = ValueKey<String>('repaint-first-page');
      const secondKey = ValueKey<String>('repaint-second-page');
      const thirdKey = ValueKey<String>('repaint-third-page');

      var firstPaints = 0;
      var secondPaints = 0;
      var thirdPaints = 0;
      late BuildContext firstContext;
      late BuildContext secondContext;
      late BuildContext thirdContext;

      await tester.pumpWidget(
        buildTestApp(
          home: _PaintCounterBox(
            onPaint: () => firstPaints++,
            child: Scaffold(
              key: firstKey,
              body: Builder(
                builder: (context) {
                  firstContext = context;
                  return const Center(child: Text('首页内容'));
                },
              ),
            ),
          ),
        ),
      );

      expect(firstPaints, 1);

      // 1. 推入二级页（1st -> 2nd）：首页有 _RouteScrimPainter + 视差位移，二级页有 _EdgeShadowPainter + 位移
      Navigator.of(firstContext).push(
        MaterialPageRoute<void>(
          builder: (_) => _PaintCounterBox(
            onPaint: () => secondPaints++,
            child: Scaffold(
              key: secondKey,
              body: Builder(
                builder: (context) {
                  secondContext = context;
                  return const Center(child: Text('二级内容'));
                },
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1));
      expect(firstPaints, 1);
      expect(secondPaints, 1);

      var prevSecondDx = tester.getTopLeft(find.byKey(secondKey)).dx;
      var prevFirstDx = tester.getTopLeft(find.byKey(firstKey)).dx;

      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 35));
        final secondDx = tester.getTopLeft(find.byKey(secondKey)).dx;
        final firstDx = tester.getTopLeft(find.byKey(firstKey)).dx;
        expect(secondDx, lessThan(prevSecondDx));
        expect(firstDx, lessThan(prevFirstDx));
        prevSecondDx = secondDx;
        prevFirstDx = firstDx;
      }
      // 整个 260ms 推入动画的每一帧，进出双方页面内容均 0 次重绘。
      expect(firstPaints, 1);
      expect(secondPaints, 1);

      // 结构断言：RepaintBoundary 位于路由 SlideTransition 与 CustomPaint 内部并直接包裹 AppMenuScope，
      // 且无离屏透明/快照（不误匹配 ModalRoute 外部自带的 RepaintBoundary）。
      for (final pageKey in <Key>[firstKey, secondKey]) {
        final scope = find.ancestor(
          of: find.byKey(pageKey),
          matching: find.byType(AppMenuScope),
        );
        expect(scope, findsOneWidget);

        final slide = find.ancestor(
          of: scope,
          matching: find.byType(SlideTransition),
        );
        expect(slide, findsAtLeastNWidgets(1));

        // 路由级 RepaintBoundary 必须是 SlideTransition 的后代且是 AppMenuScope 的祖先。
        final innerBoundary = find.descendant(
          of: slide.first,
          matching: find.ancestor(
            of: scope,
            matching: find.byType(RepaintBoundary),
          ),
        );
        expect(innerBoundary, findsOneWidget);

        // 同时确认该 RepaintBoundary 位于 _RouteScrimPainter 的 CustomPaint 内部。
        final innerCustomPaint = find.descendant(
          of: slide.first,
          matching: find.ancestor(
            of: innerBoundary,
            matching: find.byType(CustomPaint),
          ),
        );
        expect(innerCustomPaint, findsAtLeastNWidgets(1));
      }
      expect(find.byType(SnapshotWidget), findsNothing);
      expect(
        find.ancestor(
          of: find.byKey(secondKey),
          matching: find.byType(FadeTransition),
        ),
        findsNothing,
      );
      expect(
        find.ancestor(
          of: find.byKey(secondKey),
          matching: find.byType(Opacity),
        ),
        findsNothing,
      );

      await tester.pumpAndSettle();
      expect(firstPaints, 1);
      expect(secondPaints, 1);

      // 2. 从二级页再推入三级页（2nd -> 3rd）：二级页同时挂载 _EdgeShadowPainter 与 _RouteScrimPainter
      Navigator.of(secondContext).push(
        MaterialPageRoute<void>(
          builder: (_) => _PaintCounterBox(
            onPaint: () => thirdPaints++,
            child: Scaffold(
              key: thirdKey,
              body: Builder(
                builder: (context) {
                  thirdContext = context;
                  return const Center(child: Text('三级内容'));
                },
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1));
      expect(secondPaints, 1);
      expect(thirdPaints, 1);

      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 35));
      }
      expect(secondPaints, 1);
      expect(thirdPaints, 1);
      await tester.pumpAndSettle();
      expect(secondPaints, 1);
      expect(thirdPaints, 1);

      // 3. 退场三级页（3rd -> 2nd）：三级页全程 0 次重绘，恢复露出的二级页在逐帧滑出期间亦 0 次重绘
      Navigator.of(thirdContext).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1));
      expect(thirdPaints, 1);
      final secondAfterThirdPopStart = secondPaints;
      expect(secondAfterThirdPopStart, lessThanOrEqualTo(2));
      var prevThirdDx = tester.getTopLeft(find.byKey(thirdKey)).dx;
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 35));
        final thirdDx = tester.getTopLeft(find.byKey(thirdKey)).dx;
        expect(thirdDx, greaterThan(prevThirdDx));
        prevThirdDx = thirdDx;
      }
      expect(secondPaints, secondAfterThirdPopStart);
      expect(thirdPaints, 1);
      await tester.pumpAndSettle();

      // 4. 退场二级页回首页（2nd -> 1st）：二级页全程 0 次重绘，首页恢复露出后在逐帧退场期间 0 次重绘
      final secondBeforePop = secondPaints;
      Navigator.of(secondContext).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1));
      expect(secondPaints, secondBeforePop);
      final firstAfterPopStart = firstPaints;
      expect(firstAfterPopStart, lessThanOrEqualTo(2));
      var prevPopSecondDx = tester.getTopLeft(find.byKey(secondKey)).dx;
      var prevPopFirstDx = tester.getTopLeft(find.byKey(firstKey)).dx;
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 35));
        final secondDx = tester.getTopLeft(find.byKey(secondKey)).dx;
        final firstDx = tester.getTopLeft(find.byKey(firstKey)).dx;
        expect(secondDx, greaterThan(prevPopSecondDx));
        expect(firstDx, greaterThan(prevPopFirstDx));
        prevPopSecondDx = secondDx;
        prevPopFirstDx = firstDx;
      }
      expect(firstPaints, firstAfterPopStart);
      expect(secondPaints, secondBeforePop);
      await tester.pumpAndSettle();
      expect(find.byKey(secondKey), findsNothing);
    });

    testWidgets(
      'RepaintBoundary 包裹 AppMenuScope 时，入场滑行中途展开菜单仍逐帧零延迟跟随且不触发页面重绘',
      (tester) async {
        const triggerKey = ValueKey<String>('mid-slide-menu-trigger');
        var staticBodyPaints = 0;
        late BuildContext homeContext;

        await tester.pumpWidget(
          buildTestApp(
            home: Scaffold(
              body: Builder(
                builder: (context) {
                  homeContext = context;
                  return const Center(child: Text('首页'));
                },
              ),
            ),
          ),
        );

        Navigator.of(homeContext).push(
          MaterialPageRoute<void>(
            builder: (_) => Scaffold(
              body: Column(
                children: <Widget>[
                  Align(
                    alignment: Alignment.topLeft,
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Builder(
                        builder: (btnContext) => GestureDetector(
                          key: triggerKey,
                          onTap: () => showAppMenu<String>(
                            context: btnContext,
                            items: const <AppMenuItem<String>>[
                              AppMenuItem<String>(value: 'a', label: '跟随菜单项 A'),
                              AppMenuItem<String>(value: 'b', label: '跟随菜单项 B'),
                            ],
                            onSelected: (_) {},
                          ),
                          child: const SizedBox(
                            width: 80,
                            height: 40,
                            child: Center(child: Text('展开菜单')),
                          ),
                        ),
                      ),
                    ),
                  ),
                  Expanded(
                    child: _PaintCounterBox(
                      onPaint: () => staticBodyPaints++,
                      child: const Center(child: Text('静态内容区域')),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );

        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(staticBodyPaints, 1);

        // 在入场滑行中途打开 AppMenuScope 锚定菜单。
        final triggerCenter = tester.getCenter(find.byKey(triggerKey));
        await tester.tapAt(triggerCenter);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 30));

        final menuItem = find.text('跟随菜单项 A');
        expect(menuItem, findsOneWidget);

        // 等待菜单展开缩放接近稳态后，核对后续多帧滑行期间菜单与触发按钮相对横坐标恒定（无 1 帧滞后）。
        var prevTriggerDx = tester.getTopLeft(find.byKey(triggerKey)).dx;
        var prevMenuDx = tester.getTopLeft(menuItem).dx;
        expect(prevTriggerDx, greaterThan(40));

        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 25));
          final triggerDx = tester.getTopLeft(find.byKey(triggerKey)).dx;
          final menuDx = tester.getTopLeft(menuItem).dx;
          expect(triggerDx, lessThan(prevTriggerDx));
          expect(menuDx, lessThan(prevMenuDx));
          final triggerDelta = triggerDx - prevTriggerDx;
          final menuDelta = menuDx - prevMenuDx;
          // 菜单相对触发器的位移差应与页面滑动步长一致，证明保留图层下 FollowerLayer 实时读取最新 TransformLayer。
          expect((menuDelta - triggerDelta).abs(), lessThan(2.0));
          prevTriggerDx = triggerDx;
          prevMenuDx = menuDx;
        }

        // 整个滑行与菜单跟随期间，页面静态内容区域 0 次重绘。
        expect(staticBodyPaints, 1);

        await tester.pumpAndSettle();
        expect(find.text('跟随菜单项 A'), findsOneWidget);
        expect(staticBodyPaints, 1);
      },
    );

    testWidgets('buildLightTheme 默认不传 routeWrapper 时正常滑行且不插入 AppMenuScope', (
      tester,
    ) async {
      const firstKey = ValueKey<String>('plain-first');
      const secondKey = ValueKey<String>('plain-second');

      await tester.pumpWidget(
        buildTestApp(
          wrapMenuScope: false,
          home: Scaffold(
            key: firstKey,
            body: Builder(
              builder: (context) => Center(
                child: ElevatedButton(
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => const Scaffold(
                          key: secondKey,
                          body: Center(child: Text('无菜单作用域二级页')),
                        ),
                      ),
                    );
                  },
                  child: const Text('PushPlain'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('PushPlain'));
      await tester.pumpAndSettle();

      expect(find.byKey(secondKey), findsOneWidget);
      expect(find.byType(AppMenuScope), findsNothing);
      final slide = find.ancestor(
        of: find.byKey(secondKey),
        matching: find.byType(SlideTransition),
      );
      expect(slide, findsAtLeastNWidgets(1));
      expect(
        find.descendant(
          of: slide.first,
          matching: find.ancestor(
            of: find.byKey(secondKey),
            matching: find.byType(RepaintBoundary),
          ),
        ),
        findsAtLeastNWidgets(1),
      );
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

    testWidgets('ReminderPage 入场动画与原生状态查询并行执行：滑入期不抢跑重绘，落稳瞬间直出结果', (
      tester,
    ) async {
      final model = _buildTransitionTestModel();
      final gateway = FakeReminderGateway();
      final service = ReminderService(
        model: model,
        gateway: gateway,
        debounce: const Duration(milliseconds: 1),
      );
      addTearDown(() {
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
                          ReminderPage(model: model, service: service),
                    ),
                  );
                },
                child: const Text('open-reminder'),
              ),
            ),
          ),
        ),
      );

      expect(gateway.statusCount, 0);
      await tester.tap(find.text('open-reminder'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      // 后台线程状态查询立即启动，返回后立刻提交真实权限状态（不强等 260ms）。
      expect(gateway.statusCount, 1);
      expect(find.text('查询中...'), findsNothing);

      await tester.pumpAndSettle();
      expect(gateway.statusCount, 1);
      expect(find.text('查询中...'), findsNothing);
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

    testWidgets(
      'ChangelogPage、WidgetSettingsPage 与 DebugPage 推入期间保持轻量骨架零重子树干扰，落稳直出完整内容',
      (tester) async {
        final model = _buildTransitionTestModel();
        await model.boot();
        final widgetGateway = FakeDesktopWidgetGateway(
          pinnedCounts: const <DesktopWidgetKind, int>{
            DesktopWidgetKind.today: 2,
          },
        );
        final widgetService = DesktopWidgetService(
          model: model,
          gateway: widgetGateway,
          debounce: const Duration(milliseconds: 1),
        );
        addTearDown(() {
          widgetService.dispose();
          model.dispose();
        });

        final releases = <ReleaseLog>[
          for (var i = 1; i <= 6; i++)
            ReleaseLog(
              version: '1.$i.0',
              date: '2026-0$i-01',
              description: '版本说明_$i',
              sections: <LogSection>[
                LogSection(title: '优化', items: <String>['改进项_$i']),
              ],
            ),
        ];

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
                            builder: (_) =>
                                ChangelogPage(initialReleases: releases),
                          ),
                        );
                      },
                      child: const Text('open-changelog'),
                    ),
                    ElevatedButton(
                      onPressed: () {
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => WidgetSettingsPage(
                              model: model,
                              widgetService: widgetService,
                            ),
                          ),
                        );
                      },
                      child: const Text('open-widget-settings'),
                    ),
                    ElevatedButton(
                      onPressed: () {
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => DebugPage(model: model),
                          ),
                        );
                      },
                      child: const Text('open-debug'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        // 1. ChangelogPage：数据已就绪时直接显示正文，不强等 260ms 灰骨架
        await tester.tap(find.text('open-changelog'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.byType(CardListTransitionPlaceholder), findsNothing);
        expect(find.byType(ListView), findsOneWidget);
        expect(find.text('v1.1.0'), findsOneWidget);

        await tester.pumpAndSettle();
        expect(find.byType(ListView), findsOneWidget);
        expect(find.text('v1.1.0'), findsOneWidget);
        expect(find.text('v1.3.0'), findsOneWidget);

        Navigator.of(tester.element(find.byType(ChangelogPage))).pop();
        await tester.pumpAndSettle();

        // 2. WidgetSettingsPage：首帧直出预览舞台，原生置顶计数查询延后至落稳后避免滑入中途重建
        expect(widgetGateway.pinnedQueryCount, 0);
        await tester.tap(find.text('open-widget-settings'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(widgetGateway.pinnedQueryCount, 0);
        expect(find.byType(PreviewSettingsTransitionPlaceholder), findsNothing);
        expect(find.byType(DesktopWidgetPreview), findsOneWidget);

        await tester.pumpAndSettle();
        expect(widgetGateway.pinnedQueryCount, 1);
        expect(find.byType(DesktopWidgetPreview), findsOneWidget);
        expect(find.textContaining('桌面上已有 2 个'), findsOneWidget);

        Navigator.of(tester.element(find.byType(WidgetSettingsPage))).pop();
        await tester.pumpAndSettle();

        // 3. DebugPage：内存快照已就绪，首帧直出 TabBarView/SelectionArea，零写死 260ms 等待
        await tester.tap(find.text('open-debug'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.byType(CardListTransitionPlaceholder), findsNothing);
        expect(find.byType(TabBarView), findsOneWidget);

        await tester.pumpAndSettle();
        expect(find.byType(TabBarView), findsOneWidget);
        expect(find.byType(SelectionArea), findsOneWidget);
      },
    );

    testWidgets(
      'RouteSettledStateMixin 处于 offstage 时保持未落稳，解除 offstage 后必定触发一次 onRouteSettled 且 ReminderPage 安全提交',
      (tester) async {
        var settledCalls = 0;
        final model = _buildTransitionTestModel();
        final completer = Completer<ReminderRuntimeStatus>();
        final gateway = _SlowFirstStatusGateway(completer);
        final service = ReminderService(
          model: model,
          gateway: gateway,
          debounce: const Duration(milliseconds: 1),
        );
        addTearDown(() {
          service.dispose();
          model.dispose();
        });

        late MaterialPageRoute<void> offstageRoute;
        await tester.pumpWidget(
          buildTestApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: ElevatedButton(
                  onPressed: () {
                    offstageRoute = MaterialPageRoute<void>(
                      builder: (_) => _OffstageSettledSpyPage(
                        onSettled: () => settledCalls++,
                        child: ReminderPage(model: model, service: service),
                      ),
                    );
                    Navigator.of(context).push(offstageRoute);
                  },
                  child: const Text('push-offstage'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('push-offstage'));
        await tester.pump();
        // 模拟 Hero 预测量或外部将路由置为 offstage（此时 animationProxy 切换为 kAlwaysCompleteAnimation）
        offstageRoute.offstage = true;
        await tester.pump(const Duration(milliseconds: 300));
        expect(settledCalls, 0);

        // 路由仍处于 offstage 期间异步查询完成，不得提前提交 UI
        completer.complete(
          const ReminderRuntimeStatus(
            notificationPermission: true,
            notificationsEnabled: true,
            exactAlarmAllowed: true,
            batteryOptimizationIgnored: true,
            scheduled: 5,
            style: 'banner',
          ),
        );
        await tester.pump();
        expect(settledCalls, 0);

        // 解除 offstage 后必须稳定触发一次 onRouteSettled 且 ReminderPage 正常提交状态
        offstageRoute.offstage = false;
        await tester.pumpAndSettle();

        expect(settledCalls, 1);
        expect(find.text('5 条'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'WidgetSettingsPage 首帧直出预览并走后台快照计算（零主线程同步建快照），DebugPage 滑入期间切换 Tab 落稳一致',
      (tester) async {
        final model = _buildTransitionTestModel();
        await model.boot();
        final gateway = FakeDesktopWidgetGateway(
          pinnedCounts: const <DesktopWidgetKind, int>{
            DesktopWidgetKind.today: 2,
          },
        );
        final widgetService = _SpySnapshotWidgetService(
          model: model,
          gateway: gateway,
        );
        addTearDown(() {
          widgetService.dispose();
          model.dispose();
        });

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
                            builder: (_) => WidgetSettingsPage(
                              model: model,
                              widgetService: widgetService,
                            ),
                          ),
                        );
                      },
                      child: const Text('push-widget-bg'),
                    ),
                    ElevatedButton(
                      onPressed: () {
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => DebugPage(model: model),
                          ),
                        );
                      },
                      child: const Text('push-debug-tab'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        // 1. 推入 WidgetSettingsPage：initState 走后台 computeWidgetSettingsSnapshots，
        //    Frame 0 零主线程同步 buildSnapshot 且直接展示预览舞台
        await tester.tap(find.text('push-widget-bg'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        expect(widgetService.syncBuildCalls, 0);
        expect(widgetService.captureInputCalls, 1);
        expect(find.byType(DesktopWidgetPreview), findsOneWidget);

        await tester.pumpAndSettle();
        expect(widgetService.syncBuildCalls, 0);
        expect(widgetService.captureInputCalls, 1);
        expect(find.byType(DesktopWidgetPreview), findsOneWidget);

        Navigator.of(tester.element(find.byType(WidgetSettingsPage))).pop();
        await tester.pumpAndSettle();

        // 2. DebugPage 滑入期间已直接挂载 TabBarView，点击「课表与学业」Tab 落稳后准确落在目标页签
        await tester.tap(find.text('push-debug-tab'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 240));
        await tester.tap(find.widgetWithText(Tab, '课表与学业'));
        await tester.pump(const Duration(milliseconds: 20));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('还没有获取过课表'), findsOneWidget);
      },
    );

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
        PreviewSettingsTransitionPlaceholder(),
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

    testWidgets(
      'scheduleAfterRouteSettled 与 RouteSettledStateMixin 不订阅 _ModalScopeStatus，弹抽屉/弹窗零下层重建',
      (tester) async {
        var settledPageBuilds = 0;
        var mixinPageBuilds = 0;
        var settledTaskRuns = 0;
        late BuildContext settledContext;
        late BuildContext mixinContext;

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
                            builder: (_) => _NoLeakSettledProbePage(
                              onBuild: (ctx) {
                                settledPageBuilds++;
                                settledContext = ctx;
                              },
                              onTaskRan: () => settledTaskRuns++,
                            ),
                          ),
                        );
                      },
                      child: const Text('open-settled-probe'),
                    ),
                    ElevatedButton(
                      onPressed: () {
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => _NoLeakMixinProbePage(
                              onBuild: (ctx) {
                                mixinPageBuilds++;
                                mixinContext = ctx;
                              },
                            ),
                          ),
                        );
                      },
                      child: const Text('open-mixin-probe'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        // 1. scheduleAfterRouteSettled 宿主页落稳后弹出并关闭 BottomSheet 与 Dialog：0 次下层重建。
        await tester.tap(find.text('open-settled-probe'));
        await tester.pumpAndSettle();
        expect(settledTaskRuns, 1);
        final settledBuildsBeforeModal = settledPageBuilds;

        unawaited(
          showModalBottomSheet<void>(
            context: settledContext,
            builder: (_) => const SizedBox(height: 120, child: Text('测试抽屉')),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('测试抽屉'), findsOneWidget);
        Navigator.of(settledContext).pop();
        await tester.pumpAndSettle();

        unawaited(
          showDialog<void>(
            context: settledContext,
            builder: (_) => const AlertDialog(content: Text('测试弹窗')),
          ),
        );
        await tester.pumpAndSettle();
        Navigator.of(settledContext).pop();
        await tester.pumpAndSettle();

        expect(settledPageBuilds, settledBuildsBeforeModal);
        Navigator.of(settledContext).pop();
        await tester.pumpAndSettle();

        // 2. RouteSettledStateMixin 宿主页落稳后弹出并关闭 BottomSheet：0 次下层重建。
        await tester.tap(find.text('open-mixin-probe'));
        await tester.pumpAndSettle();
        final mixinBuildsBeforeModal = mixinPageBuilds;

        unawaited(
          showModalBottomSheet<void>(
            context: mixinContext,
            builder: (_) => const SizedBox(height: 120, child: Text('测试抽屉2')),
          ),
        );
        await tester.pumpAndSettle();
        Navigator.of(mixinContext).pop();
        await tester.pumpAndSettle();

        expect(mixinPageBuilds, mixinBuildsBeforeModal);
      },
    );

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

class _PaintCounterBox extends SingleChildRenderObjectWidget {
  const _PaintCounterBox({required this.onPaint, super.child});

  final VoidCallback onPaint;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderPaintCounterBox(onPaint);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderPaintCounterBox renderObject,
  ) {
    renderObject.onPaint = onPaint;
  }
}

class _RenderPaintCounterBox extends RenderProxyBox {
  _RenderPaintCounterBox(this.onPaint);

  VoidCallback onPaint;

  @override
  void paint(PaintingContext context, Offset offset) {
    onPaint();
    super.paint(context, offset);
  }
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

class _OffstageSettledSpyPage extends StatefulWidget {
  const _OffstageSettledSpyPage({required this.onSettled, required this.child});

  final VoidCallback onSettled;
  final Widget child;

  @override
  State<_OffstageSettledSpyPage> createState() =>
      _OffstageSettledSpyPageState();
}

class _OffstageSettledSpyPageState extends State<_OffstageSettledSpyPage>
    with RouteSettledStateMixin<_OffstageSettledSpyPage> {
  @override
  void onRouteSettled() {
    widget.onSettled();
    super.onRouteSettled();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _SpySnapshotWidgetService extends DesktopWidgetService {
  _SpySnapshotWidgetService({required super.model, required super.gateway});

  int captureInputCalls = 0;
  int syncBuildCalls = 0;

  @override
  WidgetSnapshotInput? captureSnapshotInput() {
    captureInputCalls++;
    return super.captureSnapshotInput();
  }

  @override
  WidgetSnapshot? buildSnapshot() {
    syncBuildCalls++;
    return super.buildSnapshot();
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

class _NoLeakSettledProbePage extends StatefulWidget {
  const _NoLeakSettledProbePage({
    required this.onBuild,
    required this.onTaskRan,
  });

  final ValueChanged<BuildContext> onBuild;
  final VoidCallback onTaskRan;

  @override
  State<_NoLeakSettledProbePage> createState() =>
      _NoLeakSettledProbePageState();
}

class _NoLeakSettledProbePageState extends State<_NoLeakSettledProbePage> {
  RouteSettledHandle? _handle;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _handle ??= scheduleAfterRouteSettled(
      context: context,
      isMounted: () => mounted,
      task: widget.onTaskRan,
    );
  }

  @override
  void dispose() {
    _handle?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    widget.onBuild(context);
    return const Scaffold(body: Center(child: Text('no-leak-settled')));
  }
}

class _NoLeakMixinProbePage extends StatefulWidget {
  const _NoLeakMixinProbePage({required this.onBuild});

  final ValueChanged<BuildContext> onBuild;

  @override
  State<_NoLeakMixinProbePage> createState() => _NoLeakMixinProbePageState();
}

class _NoLeakMixinProbePageState extends State<_NoLeakMixinProbePage>
    with RouteSettledStateMixin<_NoLeakMixinProbePage> {
  @override
  Widget build(BuildContext context) {
    widget.onBuild(context);
    return Scaffold(body: Center(child: Text('settled:$isRouteSettled')));
  }
}

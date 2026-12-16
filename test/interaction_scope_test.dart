/// Step 4.0 跨三组件交互契约单元测试与组件测试（`interaction_scope.dart`）。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qustschedule/widgets/interaction_scope.dart';

class _FakeDockRegion implements DockHitRegion {
  _FakeDockRegion(this.rect, this.route);

  final Rect rect;
  final ModalRoute<dynamic>? route;

  @override
  bool containsGlobalPosition(
    Offset globalPosition, {
    ModalRoute<dynamic>? route,
  }) => identical(this.route, route) && rect.contains(globalPosition);
}

void main() {
  group('DockRegionRegistry & DockRegionScope', () {
    test('注册、命中测试与幂等注销无全局静态污染', () {
      final registryA = DockRegionRegistry();
      final registryB = DockRegionRegistry();
      final routeA = MaterialPageRoute<void>(builder: (_) => const SizedBox());
      final routeB = MaterialPageRoute<void>(builder: (_) => const SizedBox());
      final region = _FakeDockRegion(
        const Rect.fromLTWH(20, 700, 240, 58),
        routeA,
      );

      final unregister = registryA.register(region);
      expect(registryA.length, 1);
      expect(registryB.isEmpty, isTrue);
      expect(registryA.hitTest(const Offset(100, 720), route: routeA), isTrue);
      expect(registryA.hitTest(const Offset(100, 720), route: routeB), isFalse);
      expect(registryA.hitTest(const Offset(10, 10), route: routeA), isFalse);
      expect(registryB.hitTest(const Offset(100, 720), route: routeA), isFalse);

      unregister();
      unregister(); // 幂等
      expect(registryA.isEmpty, isTrue);
      expect(registryA.hitTest(const Offset(100, 720), route: routeA), isFalse);
    });
  });

  group('MenuAnchorHandle & MenuDragHandoff', () {
    test('封装点对点 morphProgress、下拉指针交接与安全 dispose', () {
      final handle = MenuAnchorHandle(
        resolveAnchorBox: () => null,
        anchorRadius: 16.0,
      );
      final morphUpdates = <double>[];
      handle.morphProgress.addListener(() {
        morphUpdates.add(handle.morphProgress.value);
      });

      expect(handle.anchorBox, isNull);
      handle.setMorphProgress(0.45);
      handle.setMorphProgress(1.5); // clamp 至 1.0
      handle.setMorphProgress(1.0); // 相同值不重复通知
      expect(morphUpdates, <double>[0.45, 1.0]);

      const handoff = MenuDragHandoff(
        pointer: 7,
        globalPosition: Offset(120, 48),
      );
      handle.setPendingDrag(handoff);
      expect(handle.takePendingDrag(8), isNull);
      expect(handle.pendingDrag, handoff);
      expect(handle.takePendingDrag(7), handoff);
      expect(handle.pendingDrag, isNull);

      handle.reset();
      expect(handle.morphProgress.value, 0.0);

      handle.dispose();
      expect(handle.isDisposed, isTrue);
      // 销毁后写入与复位均安全静默忽略。
      handle.setMorphProgress(0.8);
      handle.setPendingDrag(handoff);
      handle.reset();
      expect(handle.pendingDrag, isNull);
    });
  });

  group('PageInteractionScope', () {
    testWidgets('统一提供 LayerLink/hostRenderBox，响应局部与嵌套活跃门控及路由覆盖', (
      tester,
    ) async {
      final tabActive = ValueNotifier<bool>(true);
      addTearDown(tabActive.dispose);
      PageInteractionController? innerController;
      PageInteractionController? outerController;

      await tester.pumpWidget(
        MaterialApp(
          home: PageInteractionScope(
            child: Builder(
              builder: (outerCtx) {
                outerController = PageInteractionScope.maybeOf(outerCtx);
                return PageInteractionScope(
                  activeListenable: tabActive,
                  child: Builder(
                    builder: (innerCtx) {
                      innerController = PageInteractionScope.maybeOf(innerCtx);
                      return const Scaffold(body: Center(child: Text('主内容')));
                    },
                  ),
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(outerController, isNotNull);
      expect(innerController, isNotNull);
      expect(innerController!.layerLink, isNotNull);
      expect(innerController!.hostRenderBox, isNotNull);
      expect(innerController!.isActive, isTrue);
      expect(innerController!.isRouteCovered, isFalse);

      // 标签页局部失活仅影响内层作用域。
      tabActive.value = false;
      expect(innerController!.isActive, isFalse);
      expect(outerController!.isActive, isTrue);

      tabActive.value = true;
      expect(innerController!.isActive, isTrue);

      // 推入覆盖路由：外层与内层作用域同步失活并标记 isRouteCovered。
      final nav = Navigator.of(tester.element(find.text('主内容')));
      nav.push(
        PageRouteBuilder<void>(
          opaque: false,
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
          pageBuilder: (_, _, _) => const Center(child: Text('顶层覆盖')),
        ),
      );
      await tester.pump();
      expect(outerController!.isActive, isFalse);
      expect(innerController!.isActive, isFalse);
      expect(innerController!.isRouteCovered, isTrue);

      nav.pop();
      await tester.pump();
      expect(outerController!.isActive, isTrue);
      expect(innerController!.isActive, isTrue);
      expect(innerController!.isRouteCovered, isFalse);
    });
  });
}

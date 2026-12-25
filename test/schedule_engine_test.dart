import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:qustschedule/src/reminder_planner.dart';
import 'package:qustschedule/src/schedule_engine/dirty_sync_guard.dart';
import 'package:qustschedule/src/schedule_engine/projection_engine.dart';
import 'package:qustschedule/src/schedule_engine/schedule_overlay.dart';
import 'package:qustschedule/src/schedule_engine/schedule_overlay_store.dart';
import 'package:qustschedule/src/schedule_engine/sync_reconciler.dart';
import 'package:qustschedule/src/state/schedule_overlay_controller.dart';
import 'package:qustschedule/src/timetable.dart';
import 'package:qustschedule/src/widget_planner.dart';
import 'package:qustschedule/src/widget_style.dart';
import 'package:zf_academic/zf_academic.dart';

ScheduleEntry _entry({
  required String id,
  String? jxbId,
  required String name,
  String teacher = '张老师',
  String location = 'A101',
  required int day,
  required int start,
  required int end,
  required List<int> weeks,
}) => ScheduleEntry(
  id: id,
  classSectionId: jxbId,
  courseKey: jxbId,
  name: name,
  teacher: teacher,
  location: location,
  day: day,
  startPeriod: start,
  endPeriod: end,
  weeks: weeks,
);

void main() {
  const termId = '2026-2027-1';
  // 2026-08-31 为周一（第 1 周周一）
  final termStart = DateTime(2026, 8, 31);

  group('DirtySyncGuard', () {
    test('allows first fetch and term switch, blocks empty and sharp drop', () {
      final prev = Schedule(
        termId: termId,
        maxWeeks: 18,
        entries: <ScheduleEntry>[
          for (var i = 1; i <= 8; i++)
            _entry(
              id: 'e$i',
              name: '课程$i',
              day: (i % 5) + 1,
              start: 1,
              end: 2,
              weeks: const <int>[1, 2],
            ),
        ],
      );

      expect(evaluateDirtySync(previous: null, fetched: prev).allowed, isTrue);
      expect(
        evaluateDirtySync(
          previous: prev,
          fetched: const Schedule(
            termId: '2026-2027-2',
            entries: <ScheduleEntry>[],
            maxWeeks: 18,
          ),
        ).allowed,
        isTrue,
      );

      final empty = evaluateDirtySync(
        previous: prev,
        fetched: const Schedule(
          termId: termId,
          entries: <ScheduleEntry>[],
          maxWeeks: 18,
        ),
      );
      expect(empty.verdict, DirtySyncVerdict.blockEmpty);

      final drop = evaluateDirtySync(
        previous: prev,
        fetched: Schedule(
          termId: termId,
          entries: prev.entries.take(2).toList(),
          maxWeeks: 18,
        ),
      );
      expect(drop.verdict, DirtySyncVerdict.blockSharpDrop);
    });
  });

  group('SyncReconciler (三方合并全场景)', () {
    final mathBase = _entry(
      id: 'm_1_16',
      jxbId: 'JXB_MATH',
      name: '高等数学',
      teacher: '张老师',
      location: 'A101',
      day: 1,
      start: 1,
      end: 2,
      weeks: <int>[1, 2, 3, 4, 5, 6],
    );
    final prevSchedule = Schedule(
      termId: termId,
      maxWeeks: 18,
      entries: <ScheduleEntry>[mathBase],
    );
    final mathUid = courseUidOf(mathBase, termId);
    final w5MonAnchor = OriginAnchor(
      courseUid: mathUid,
      week: 5,
      day: 1,
      startPeriod: 1,
      endPeriod: 2,
    );
    const w5BaseSnap = LessonSnapshot(
      week: 5,
      day: 1,
      startPeriod: 1,
      endPeriod: 2,
      name: '高等数学',
      teacher: '张老师',
      location: 'A101',
    );

    test('场景2：教务周次裂变并做出相同调课 → 自动收敛清理补丁', () {
      final overlay = ScheduleOverlay(
        accountKey: 'acct',
        termId: termId,
        lessonPatches: <LessonPatch>[
          LessonPatch(
            id: 'lp1',
            origin: w5MonAnchor,
            targetDay: 3,
            baseSnapshot: w5BaseSnap,
          ),
        ],
      );

      // 教务把 1-6 周裂变为 1-4、6 与 5周周三
      final fetched = Schedule(
        termId: termId,
        maxWeeks: 18,
        entries: <ScheduleEntry>[
          _entry(
            id: 'm_1_4',
            jxbId: 'JXB_MATH',
            name: '高等数学',
            day: 1,
            start: 1,
            end: 2,
            weeks: const <int>[1, 2, 3, 4],
          ),
          _entry(
            id: 'm_6',
            jxbId: 'JXB_MATH',
            name: '高等数学',
            day: 1,
            start: 1,
            end: 2,
            weeks: const <int>[6],
          ),
          _entry(
            id: 'm_5_wed',
            jxbId: 'JXB_MATH',
            name: '高等数学',
            day: 3,
            start: 1,
            end: 2,
            weeks: const <int>[5],
          ),
        ],
      );

      final res = reconcileScheduleSync(
        previous: prevSchedule,
        fetched: fetched,
        overlay: overlay,
        maxWeek: 18,
      );
      expect(res.convergedCount, 1);
      expect(res.overlay.lessonPatches, isEmpty);
      expect(res.overlay.unresolvedConflicts, isEmpty);
    });

    test('场景3：用户改教室 + 教务改老师 → 无冲突自动合并', () {
      final overlay = ScheduleOverlay(
        accountKey: 'acct',
        termId: termId,
        lessonPatches: <LessonPatch>[
          LessonPatch(
            id: 'lp_room',
            origin: w5MonAnchor,
            location: 'B201',
            baseSnapshot: w5BaseSnap,
          ),
        ],
      );
      final fetched = Schedule(
        termId: termId,
        maxWeeks: 18,
        entries: <ScheduleEntry>[
          _entry(
            id: 'm_teacher',
            jxbId: 'JXB_MATH',
            name: '高等数学',
            teacher: '李老师',
            location: 'A101',
            day: 1,
            start: 1,
            end: 2,
            weeks: const <int>[1, 2, 3, 4, 5, 6],
          ),
        ],
      );

      final res = reconcileScheduleSync(
        previous: prevSchedule,
        fetched: fetched,
        overlay: overlay,
        maxWeek: 18,
      );
      expect(res.autoMergedCount, 1);
      expect(res.overlay.unresolvedConflicts, isEmpty);
      expect(res.overlay.lessonPatches.single.location, 'B201');
      expect(res.overlay.lessonPatches.single.baseSnapshot.teacher, '李老师');

      final view = projectScheduleWeek(
        schedule: fetched,
        overlay: res.overlay,
        termStart: termStart,
        week: 5,
        maxWeek: 18,
      );
      expect(view.items.single.teacher, '李老师');
      expect(view.items.single.location, 'B201');
    });

    test('场景4：用户调周三 + 教务调周四 → 冲突检测；选保留后下次同步不再重复报错', () {
      final overlay = ScheduleOverlay(
        accountKey: 'acct',
        termId: termId,
        lessonPatches: <LessonPatch>[
          LessonPatch(
            id: 'lp_wed',
            origin: w5MonAnchor,
            targetDay: 3,
            baseSnapshot: w5BaseSnap,
          ),
        ],
      );
      final fetchedThu = Schedule(
        termId: termId,
        maxWeeks: 18,
        entries: <ScheduleEntry>[
          _entry(
            id: 'm_other',
            jxbId: 'JXB_MATH',
            name: '高等数学',
            day: 1,
            start: 1,
            end: 2,
            weeks: const <int>[1, 2, 3, 4, 6],
          ),
          _entry(
            id: 'm_thu',
            jxbId: 'JXB_MATH',
            name: '高等数学',
            day: 4,
            start: 1,
            end: 2,
            weeks: const <int>[5],
          ),
        ],
      );

      final res1 = reconcileScheduleSync(
        previous: prevSchedule,
        fetched: fetchedThu,
        overlay: overlay,
        maxWeek: 18,
      );
      expect(res1.newConflicts.length, 1);
      expect(res1.newConflicts.single.kind, SyncConflictKind.fieldConflict);

      // 用户决策「保留我的调整」
      final resolved = resolveConflictKeepUser(
        res1.overlay,
        res1.newConflicts.single.id,
      );
      expect(resolved.unresolvedConflicts, isEmpty);

      // 下次同步拿到同一份教务数据：绝不重复报错
      final res2 = reconcileScheduleSync(
        previous: fetchedThu,
        fetched: fetchedThu,
        overlay: resolved,
        maxWeek: 18,
      );
      expect(res2.newConflicts, isEmpty);
      expect(res2.overlay.unresolvedConflicts, isEmpty);
    });

    test('场景5：教务删课（用户隐藏→自动收敛；用户改地点→删课冲突且可转自建）', () {
      final overlay = ScheduleOverlay(
        accountKey: 'acct',
        termId: termId,
        lessonPatches: <LessonPatch>[
          LessonPatch(
            id: 'lp_hide',
            origin: OriginAnchor(
              courseUid: mathUid,
              week: 4,
              day: 1,
              startPeriod: 1,
              endPeriod: 2,
            ),
            hidden: true,
            baseSnapshot: const LessonSnapshot(
              week: 4,
              day: 1,
              startPeriod: 1,
              endPeriod: 2,
              name: '高等数学',
              teacher: '张老师',
              location: 'A101',
            ),
          ),
          LessonPatch(
            id: 'lp_edit',
            origin: w5MonAnchor,
            location: 'C305',
            baseSnapshot: w5BaseSnap,
          ),
        ],
      );
      final fetched = Schedule(
        termId: termId,
        maxWeeks: 18,
        entries: <ScheduleEntry>[
          _entry(
            id: 'm_1_3',
            jxbId: 'JXB_MATH',
            name: '高等数学',
            day: 1,
            start: 1,
            end: 2,
            weeks: const <int>[1, 2, 3, 6],
          ),
        ],
      );

      final res = reconcileScheduleSync(
        previous: prevSchedule,
        fetched: fetched,
        overlay: overlay,
        maxWeek: 18,
      );
      expect(res.convergedCount, 1); // 隐藏的第4周自动收敛清理
      expect(res.newConflicts.length, 1);
      expect(res.newConflicts.single.kind, SyncConflictKind.remoteDeleted);

      final converted = resolveConflictConvertToCustom(
        res.overlay,
        res.newConflicts.single.id,
        newCustomId: 'cst_from_del',
      );
      expect(converted.customCourses.length, 1);
      expect(converted.customCourses.single.location, 'C305');
      expect(converted.lessonPatches, isEmpty);
    });

    test('场景6：隐藏原课 + 自建同名课，教务同格排入同名课 → 提示去重建议', () {
      final overlay = ScheduleOverlay(
        accountKey: 'acct',
        termId: termId,
        lessonPatches: <LessonPatch>[
          LessonPatch(
            id: 'lp_hide',
            origin: w5MonAnchor,
            hidden: true,
            baseSnapshot: w5BaseSnap,
          ),
        ],
        customCourses: const <CustomCourse>[
          CustomCourse(
            id: 'cst_math',
            name: '高等数学',
            day: 3,
            startPeriod: 1,
            endPeriod: 2,
            weeks: <int>[5],
          ),
        ],
      );
      final fetched = Schedule(
        termId: termId,
        maxWeeks: 18,
        entries: <ScheduleEntry>[
          _entry(
            id: 'm_wed',
            jxbId: 'JXB_MATH',
            name: '高等数学',
            day: 3,
            start: 1,
            end: 2,
            weeks: const <int>[5],
          ),
        ],
      );

      final res = reconcileScheduleSync(
        previous: prevSchedule,
        fetched: fetched,
        overlay: overlay,
        maxWeek: 18,
      );
      expect(
        res.newConflicts.any((c) => c.kind == SyncConflictKind.shadowDuplicate),
        isTrue,
      );
    });

    test('previous == null 时取消第 1 周课程不误把单次补丁迁移到第 2 周', () {
      final entry = _entry(
        id: 'm1',
        jxbId: 'JXB_M',
        name: '高等数学',
        day: 1,
        start: 1,
        end: 2,
        weeks: const <int>[2, 3],
      );
      final uid = courseUidOf(entry, termId);
      final origin = OriginAnchor(
        courseUid: uid,
        week: 1,
        day: 1,
        startPeriod: 1,
        endPeriod: 2,
      );
      final overlay = ScheduleOverlay(
        accountKey: 'acct',
        termId: termId,
        lessonPatches: <LessonPatch>[
          LessonPatch(
            id: 'lp_w1',
            origin: origin,
            location: '改地点',
            baseSnapshot: const LessonSnapshot(
              week: 1,
              day: 1,
              startPeriod: 1,
              endPeriod: 2,
              name: '高等数学',
              teacher: '张老师',
              location: 'A101',
            ),
          ),
        ],
      );

      final res = reconcileScheduleSync(
        previous: null,
        fetched: Schedule(
          termId: termId,
          maxWeeks: 18,
          entries: <ScheduleEntry>[entry],
        ),
        overlay: overlay,
        maxWeek: 18,
      );
      expect(res.overlay.lessonPatches.single.origin.week, 1);
      expect(
        res.newConflicts.any((c) => c.kind == SyncConflictKind.remoteDeleted),
        isTrue,
      );
    });
  });

  group('ProjectionEngine（叠卡聚类 + 节前调休 + 放假 + 多维度叠加）', () {
    test('场景7：交错重叠 1-2 / 2-3 / 3-4 归入同一叠卡簇且置顶生效（提醒仅取置顶）', () {
      final schedule = Schedule(
        termId: termId,
        maxWeeks: 18,
        entries: <ScheduleEntry>[
          _entry(
            id: 'a',
            jxbId: 'A',
            name: '课程A',
            day: 2,
            start: 1,
            end: 2,
            weeks: const <int>[1],
          ),
          _entry(
            id: 'b',
            jxbId: 'B',
            name: '课程B',
            day: 2,
            start: 2,
            end: 3,
            weeks: const <int>[1],
          ),
          _entry(
            id: 'c',
            jxbId: 'C',
            name: '课程C',
            day: 2,
            start: 3,
            end: 4,
            weeks: const <int>[1],
          ),
        ],
      );
      final baseOverlay = ScheduleOverlay.empty(
        accountKey: 'acct',
        termId: termId,
      );
      final view1 = projectScheduleWeek(
        schedule: schedule,
        overlay: baseOverlay,
        termStart: termStart,
        week: 1,
        maxWeek: 18,
      );
      final cluster = view1.clustersByDay[2]!.single;
      expect(cluster.startPeriod, 1);
      expect(cluster.endPeriod, 4);
      expect(cluster.items.length, 3);
      expect(cluster.extraCount, 2);

      // 置顶课程 B
      final bItem = cluster.items.firstWhere((e) => e.name == '课程B');
      final pinnedOverlay = baseOverlay.copyWith(
        pinnedInstances: <String, String>{cluster.clusterKey: bItem.instanceId},
      );
      final view2 = projectScheduleWeek(
        schedule: schedule,
        overlay: pinnedOverlay,
        termStart: termStart,
        week: 1,
        maxWeek: 18,
      );
      expect(view2.clustersByDay[2]!.single.pinnedItem.name, '课程B');
      expect(view2.pinnedItems.single.name, '课程B');
    });

    test('场景9：节前调休（10/1 周四 → 9/27 周日）+ 整课改地点 + 单课取消 + 私事免疫调休', () {
      // termStart = 2026-08-31 (W1 Mon)
      // 2026-09-27 = W4 Sun (day 7)
      // 2026-10-01 = W5 Thu (day 4)
      final math = _entry(
        id: 'math',
        jxbId: 'J_MATH',
        name: '高等数学',
        location: 'A101',
        day: 4,
        start: 1,
        end: 2,
        weeks: const <int>[4, 5],
      );
      final phys = _entry(
        id: 'phys',
        jxbId: 'J_PHYS',
        name: '大学物理',
        location: 'A102',
        day: 4,
        start: 3,
        end: 4,
        weeks: const <int>[4, 5],
      );
      final schedule = Schedule(
        termId: termId,
        maxWeeks: 18,
        entries: <ScheduleEntry>[math, phys],
      );
      final mathUid = courseUidOf(math, termId);
      final physUid = courseUidOf(phys, termId);

      final overlay = ScheduleOverlay(
        accountKey: 'acct',
        termId: termId,
        dayOverrides: const <DayOverrideRule>[
          // 节前调休：把第5周周四(10/1)挪到第4周周日(9/27)
          DayOverrideRule(
            id: 'd1',
            mode: DayOverrideMode.moveDate,
            startDateIso: '2026-10-01',
            targetDateIso: '2026-09-27',
          ),
          // 10/2-10/3 放假
          DayOverrideRule(
            id: 'd2',
            mode: DayOverrideMode.holiday,
            startDateIso: '2026-10-02',
            endDateIso: '2026-10-03',
          ),
        ],
        coursePatches: <CoursePatch>[
          CoursePatch(id: 'cp1', courseUid: mathUid, location: 'B208'),
        ],
        lessonPatches: <LessonPatch>[
          // 物理老师通知周日不补课（单次隐藏原 W5 Thu 物理）
          LessonPatch(
            id: 'lp_cancel_phys',
            origin: OriginAnchor(
              courseUid: physUid,
              week: 5,
              day: 4,
              startPeriod: 3,
              endPeriod: 4,
            ),
            hidden: true,
            baseSnapshot: const LessonSnapshot(
              week: 5,
              day: 4,
              startPeriod: 3,
              endPeriod: 4,
              name: '大学物理',
              location: 'A102',
            ),
          ),
        ],
        customCourses: const <CustomCourse>[
          // 补录课程（跟调休）：原在 10/1 周四 1-2 节，随调休移到 9/27 周日与高数叠卡共存
          CustomCourse(
            id: 'c_makeup',
            name: '实验补录',
            day: 4,
            startPeriod: 1,
            endPeriod: 2,
            weeks: <int>[5],
            followDayOverride: true,
          ),
          // 个人日程（免疫放假与调休）：10/2 放假照常显示
          CustomCourse(
            id: 'c_private',
            name: '雅思口语班',
            day: 5,
            startPeriod: 5,
            endPeriod: 6,
            weeks: <int>[5],
            followDayOverride: false,
          ),
        ],
      );

      // 检查第 4 周周日（9/27）：应有高数(教室已被整课改为B208) + 实验补录(叠卡共存)，无物理(已单次取消)
      final w4 = projectScheduleWeek(
        schedule: schedule,
        overlay: overlay,
        termStart: termStart,
        week: 4,
        maxWeek: 18,
      );
      final sunItems = w4.items.where((it) => it.day == 7).toList();
      expect(sunItems.map((e) => e.name).toSet(), <String>{'高等数学', '实验补录'});
      expect(sunItems.firstWhere((e) => e.name == '高等数学').location, 'B208');
      expect(w4.clustersByDay[7]!.single.items.length, 2);
      expect(w4.dayBanners[7]?.hasMovedIn, isTrue);

      // 检查第 5 周：周四(10/1)已调空，周五(10/2)放假但个人日程照常保留
      final w5 = projectScheduleWeek(
        schedule: schedule,
        overlay: overlay,
        termStart: termStart,
        week: 5,
        maxWeek: 18,
      );
      expect(w5.items.where((it) => it.day == 4), isEmpty);
      expect(w5.dayBanners[4]?.hasMovedOut, isTrue);
      expect(w5.dayBanners[5]?.isHoliday, isTrue);
      expect(
        w5.items.where((it) => it.day == 5).map((e) => e.name).toList(),
        <String>['雅思口语班'],
      );
    });

    test('旧按天调课迁移：修正旧版“节前调休跨到明年”的年份 Bug', () {
      final migrated = migrateLegacyReschedules(
        legacyRules: const <LegacyRescheduleRule>[
          LegacyRescheduleRule(
            id: 'r1',
            fromMonth: 10,
            fromDay: 1,
            toMonth: 9,
            toDay: 27,
          ),
        ],
        termStart: termStart,
      );
      expect(migrated.single.startDateIso, '2026-10-01');
      expect(migrated.single.targetDateIso, '2026-09-27');
    });
  });

  group('FileScheduleOverlayStore & ScheduleOverlayController', () {
    test('按账号+学期分桶持久化往返与撤销', () async {
      final tmp = await Directory.systemTemp.createTemp('overlay_test_');
      addTearDown(() async {
        if (tmp.existsSync()) await tmp.delete(recursive: true);
      });

      final store = FileScheduleOverlayStore.inDirectory(tmp);
      final ctrl = ScheduleOverlayController(store: store);
      addTearDown(ctrl.dispose);

      await ctrl.activateBucket(accountKey: 'qust|20240001', termId: termId);
      await ctrl.addDayOverride(
        mode: DayOverrideMode.holiday,
        startDateIso: '2026-10-01',
        endDateIso: '2026-10-03',
      );
      expect(ctrl.overlay.dayOverrides.length, 1);

      // 重建新实例验证磁盘持久化
      final ctrl2 = ScheduleOverlayController(store: store);
      addTearDown(ctrl2.dispose);
      await ctrl2.activateBucket(accountKey: 'qust|20240001', termId: termId);
      expect(
        ctrl2.overlay.dayOverrides.single.effectiveEndDateIso,
        '2026-10-03',
      );

      // 撤销最近一次变更
      await ctrl.undoLastChange();
      expect(ctrl.overlay.dayOverrides, isEmpty);
    });

    test(
      'ScheduleOverlay.unresolvedConflicts 缓存只读结果；空 termId 与落盘失败安全拦截回滚',
      () async {
        final overlayWithConflict = ScheduleOverlay(
          accountKey: 'acct',
          termId: termId,
          syncConflicts: <SyncConflictRecord>[
            SyncConflictRecord(
              id: 'c1',
              kind: SyncConflictKind.fieldConflict,
              courseUid: 'u1',
              title: '高数',
              summary: '冲突',
              detectedAt: DateTime(2026, 9, 1),
            ),
            SyncConflictRecord(
              id: 'c2',
              kind: SyncConflictKind.fieldConflict,
              courseUid: 'u2',
              title: '线代',
              summary: '已解',
              detectedAt: DateTime(2026, 9, 1),
              resolved: true,
            ),
          ],
        );
        final u1 = overlayWithConflict.unresolvedConflicts;
        final u2 = overlayWithConflict.unresolvedConflicts;
        expect(identical(u1, u2), isTrue);
        expect(u1.map((c) => c.id).toList(), <String>['c1']);

        // 空 termId 拦截：不写入内存且触发 onStorageError
        final errors = <Object>[];
        final failingStore = _FailingOverlayStore();
        final ctrl = ScheduleOverlayController(
          store: failingStore,
          onStorageError: errors.add,
        );
        addTearDown(ctrl.dispose);

        await ctrl.addDayOverride(
          mode: DayOverrideMode.holiday,
          startDateIso: '2026-10-01',
        );
        expect(ctrl.overlay.dayOverrides, isEmpty);
        expect(errors, hasLength(1));
        expect(errors.single, isA<StateError>());

        // 激活分桶后正常落盘成功
        await ctrl.activateBucket(accountKey: 'acct', termId: termId);
        await ctrl.addDayOverride(
          mode: DayOverrideMode.holiday,
          startDateIso: '2026-10-01',
        );
        expect(ctrl.overlay.dayOverrides, hasLength(1));
        expect(ctrl.canUndo, isTrue);

        // 落盘抛异常时回滚内存态、恢复撤销栈并触发统一错误回调
        failingStore.failNextSave = true;
        await ctrl.addDayOverride(
          mode: DayOverrideMode.holiday,
          startDateIso: '2026-10-02',
        );
        expect(ctrl.overlay.dayOverrides, hasLength(1));
        expect(ctrl.overlay.dayOverrides.single.startDateIso, '2026-10-01');
        expect(ctrl.canUndo, isTrue);
        expect(errors, hasLength(2));

        // undoLastChange 落盘失败同样回滚并通知错误
        failingStore.failNextSave = true;
        final undone = await ctrl.undoLastChange();
        expect(undone, isFalse);
        expect(ctrl.overlay.dayOverrides, hasLength(1));
        expect(ctrl.canUndo, isTrue);
        expect(errors, hasLength(3));
      },
    );
  });

  group('CoursePatch 三方合并 & 下游提醒/小组件联动', () {
    test('整门课补丁：教务收敛自动清理；不同地点报冲突，保留后下次同步不再重复报错', () {
      final baseEntry = _entry(
        id: 'c1',
        jxbId: 'JXB_1',
        name: '数据结构',
        teacher: '王老师',
        location: 'A101',
        day: 2,
        start: 3,
        end: 4,
        weeks: const <int>[1, 2, 3],
      );
      final uid = courseUidOf(baseEntry, termId);
      final overlay = ScheduleOverlay(
        accountKey: 'acct',
        termId: termId,
        coursePatches: <CoursePatch>[
          CoursePatch(
            id: 'cp1',
            courseUid: uid,
            location: 'B201',
            baseName: '数据结构',
            baseTeacher: '王老师',
            baseLocation: 'A101',
          ),
        ],
      );

      // 教务同步改成 C303 → 同字段冲突
      final fetchedC = Schedule(
        termId: termId,
        maxWeeks: 18,
        entries: <ScheduleEntry>[
          _entry(
            id: 'c1_new',
            jxbId: 'JXB_1',
            name: '数据结构',
            teacher: '王老师',
            location: 'C303',
            day: 2,
            start: 3,
            end: 4,
            weeks: const <int>[1, 2, 3],
          ),
        ],
      );
      final r1 = reconcileScheduleSync(
        previous: Schedule(
          termId: termId,
          maxWeeks: 18,
          entries: <ScheduleEntry>[baseEntry],
        ),
        fetched: fetchedC,
        overlay: overlay,
        maxWeek: 18,
      );
      expect(r1.newConflicts.length, 1);

      // 选「保留我的调整」后再次同步同份数据 → 不再重复报错
      final kept = resolveConflictKeepUser(
        r1.overlay,
        r1.newConflicts.single.id,
      );
      final r2 = reconcileScheduleSync(
        previous: fetchedC,
        fetched: fetchedC,
        overlay: kept,
        maxWeek: 18,
      );
      expect(r2.newConflicts, isEmpty);

      // 教务最终也改成 B201 → 自动收敛清理补丁
      final fetchedB = Schedule(
        termId: termId,
        maxWeeks: 18,
        entries: <ScheduleEntry>[
          _entry(
            id: 'c1_b',
            jxbId: 'JXB_1',
            name: '数据结构',
            teacher: '王老师',
            location: 'B201',
            day: 2,
            start: 3,
            end: 4,
            weeks: const <int>[1, 2, 3],
          ),
        ],
      );
      final r3 = reconcileScheduleSync(
        previous: fetchedC,
        fetched: fetchedB,
        overlay: r2.overlay,
        maxWeek: 18,
      );
      expect(r3.convergedCount, 1);
      expect(r3.overlay.coursePatches, isEmpty);
    });

    test('提醒仅响置顶主课、放假停响；桌面小组件正确透传调课标记', () {
      final entries = <ScheduleEntry>[
        _entry(
          id: 'e1',
          jxbId: 'J1',
          name: '高数',
          day: 1,
          start: 1,
          end: 2,
          weeks: const <int>[1],
        ),
        _entry(
          id: 'e2',
          jxbId: 'J2',
          name: '大物',
          day: 1,
          start: 1,
          end: 2,
          weeks: const <int>[1],
        ),
        _entry(
          id: 'e3',
          jxbId: 'J3',
          name: '英语',
          day: 2,
          start: 1,
          end: 2,
          weeks: const <int>[1],
        ),
      ];
      // 2026-08-31 为 W1 周一；2026-09-01 为 W1 周二（设为放假）
      final baseOverlay = ScheduleOverlay(
        accountKey: 'acct',
        termId: termId,
        dayOverrides: const <DayOverrideRule>[
          DayOverrideRule(
            id: 'h1',
            mode: DayOverrideMode.holiday,
            startDateIso: '2026-09-01',
          ),
        ],
      );
      final w1 = projectScheduleWeek(
        schedule: Schedule(termId: termId, entries: entries, maxWeeks: 18),
        overlay: baseOverlay,
        termStart: termStart,
        week: 1,
        maxWeek: 18,
      );
      final monCluster = w1.clustersByDay[1]!.single;
      final phys = monCluster.items.firstWhere((e) => e.name == '大物');
      final pinnedOverlay = baseOverlay.copyWith(
        pinnedInstances: <String, String>{
          monCluster.clusterKey: phys.instanceId,
        },
      );

      final plan = planCourseReminders(
        entries: entries,
        termStart: termStart,
        timetables: defaultTimetables(),
        sectionCounts: defaultSectionCounts,
        now: DateTime(2026, 8, 31, 7, 0),
        leadMinutes: 10,
        maxWeek: 18,
        overlay: pinnedOverlay,
        termId: termId,
      );
      // 周一仅提醒置顶的「大物」，周二放假不提醒「英语」
      expect(plan.events.map((e) => e.name).toList(), <String>['大物']);

      final snap = buildWidgetSnapshot(
        termId: termId,
        entries: entries,
        termStart: termStart,
        timetables: defaultTimetables(),
        sectionCounts: defaultSectionCounts,
        maxWeek: 18,
        styles: DesktopWidgetConfigSet.defaults(),
        now: DateTime(2026, 8, 31, 7, 0),
        overlay: pinnedOverlay,
      );
      expect(snap.days.first.items.map((e) => e.title).toList(), <String>[
        '大物',
      ]);
      expect(snap.days[1].items, isEmpty);
    });

    test('远端回滚消除旧冲突时 hasChanges 为 true 且 removedConflictCount 递增', () {
      final baseEntry = _entry(
        id: 'e1',
        jxbId: 'J1',
        name: '高数',
        location: 'A101',
        day: 1,
        start: 1,
        end: 2,
        weeks: const <int>[1],
      );
      final changedEntry = _entry(
        id: 'e1',
        jxbId: 'J1',
        name: '高数',
        location: 'B202',
        day: 1,
        start: 1,
        end: 2,
        weeks: const <int>[1],
      );
      final uid = courseUidOf(baseEntry, termId);
      final anchor = OriginAnchor(
        courseUid: uid,
        week: 1,
        day: 1,
        startPeriod: 1,
        endPeriod: 2,
      );
      final initialOverlay = ScheduleOverlay(
        accountKey: 'acct',
        termId: termId,
        lessonPatches: <LessonPatch>[
          LessonPatch(
            id: 'lp1',
            origin: anchor,
            location: 'C303',
            baseSnapshot: const LessonSnapshot(
              week: 1,
              day: 1,
              startPeriod: 1,
              endPeriod: 2,
              name: '高数',
              teacher: '张老师',
              location: 'A101',
            ),
          ),
        ],
      );

      final step1 = reconcileScheduleSync(
        previous: Schedule(
          termId: termId,
          maxWeeks: 18,
          entries: <ScheduleEntry>[baseEntry],
        ),
        fetched: Schedule(
          termId: termId,
          maxWeeks: 18,
          entries: <ScheduleEntry>[changedEntry],
        ),
        overlay: initialOverlay,
        maxWeek: 18,
      );
      expect(step1.newConflicts.length, 1);
      expect(step1.overlay.unresolvedConflicts.length, 1);

      // 远端回滚为原值 A101：旧冲突应被清除且 hasChanges 为 true
      final step2 = reconcileScheduleSync(
        previous: Schedule(
          termId: termId,
          maxWeeks: 18,
          entries: <ScheduleEntry>[changedEntry],
        ),
        fetched: Schedule(
          termId: termId,
          maxWeeks: 18,
          entries: <ScheduleEntry>[baseEntry],
        ),
        overlay: step1.overlay,
        maxWeek: 18,
      );
      expect(step2.removedConflictCount, 1);
      expect(step2.hasChanges, isTrue);
      expect(step2.overlay.unresolvedConflicts, isEmpty);
    });

    test('整天调课（moveDate）不吞掉同日显式跨周单次课补丁（LessonPatch）', () {
      // termStart = 2026-08-31 (W1 Mon) -> W1 Thu = 2026-09-03
      final entry = _entry(
        id: 'e1',
        jxbId: 'J1',
        name: '高数',
        day: 4,
        start: 1,
        end: 2,
        weeks: const <int>[1],
      );
      final uid = courseUidOf(entry, termId);
      final anchor = OriginAnchor(
        courseUid: uid,
        week: 1,
        day: 4,
        startPeriod: 1,
        endPeriod: 2,
      );
      final overlay = ScheduleOverlay(
        accountKey: 'acct',
        termId: termId,
        dayOverrides: const <DayOverrideRule>[
          DayOverrideRule(
            id: 'd1',
            mode: DayOverrideMode.moveDate,
            startDateIso: '2026-09-03',
            targetDateIso: '2026-09-06',
          ),
        ],
        lessonPatches: <LessonPatch>[
          LessonPatch(
            id: 'lp1',
            origin: anchor,
            targetWeek: 2,
            targetDay: 2,
            baseSnapshot: const LessonSnapshot(
              week: 1,
              day: 4,
              startPeriod: 1,
              endPeriod: 2,
              name: '高数',
              teacher: '张老师',
              location: 'J1-101',
            ),
          ),
        ],
      );

      final week2 = projectScheduleWeek(
        schedule: Schedule(
          termId: termId,
          maxWeeks: 18,
          entries: <ScheduleEntry>[entry],
        ),
        overlay: overlay,
        termStart: termStart,
        week: 2,
        maxWeek: 18,
      );
      expect(week2.items.length, 1);
      expect(week2.items.single.day, 2);
      expect(week2.items.single.name, '高数');
    });

    test('resolveConflictKeepUser 不静默采纳远端未改字段（LessonPatch & CoursePatch）', () {
      // 1) LessonPatch：用户只改星期（1->3），远端改星期（1->4）且顺带改节次/教师/地点
      final baseEntry = _entry(
        id: 'm1',
        jxbId: 'JXB_KEEP',
        name: '高等数学',
        teacher: '张老师',
        location: 'A101',
        day: 1,
        start: 1,
        end: 2,
        weeks: const <int>[5],
      );
      final uid = courseUidOf(baseEntry, termId);
      final anchor = OriginAnchor(
        courseUid: uid,
        week: 5,
        day: 1,
        startPeriod: 1,
        endPeriod: 2,
      );
      const baseSnap = LessonSnapshot(
        week: 5,
        day: 1,
        startPeriod: 1,
        endPeriod: 2,
        name: '高等数学',
        teacher: '张老师',
        location: 'A101',
      );
      final overlay = ScheduleOverlay(
        accountKey: 'acct',
        termId: termId,
        lessonPatches: <LessonPatch>[
          LessonPatch(
            id: 'lp_keep',
            origin: anchor,
            targetDay: 3,
            baseSnapshot: baseSnap,
          ),
        ],
      );
      final fetched = Schedule(
        termId: termId,
        maxWeeks: 18,
        entries: <ScheduleEntry>[
          _entry(
            id: 'm1_r',
            jxbId: 'JXB_KEEP',
            name: '高等数学',
            teacher: '李老师',
            location: 'B202',
            day: 4,
            start: 3,
            end: 4,
            weeks: const <int>[5],
          ),
        ],
      );
      final r1 = reconcileScheduleSync(
        previous: Schedule(
          termId: termId,
          maxWeeks: 18,
          entries: <ScheduleEntry>[baseEntry],
        ),
        fetched: fetched,
        overlay: overlay,
        maxWeek: 18,
      );
      expect(r1.newConflicts, hasLength(1));

      final kept = resolveConflictKeepUser(
        r1.overlay,
        r1.newConflicts.single.id,
      );
      final projected = projectScheduleWeek(
        schedule: fetched,
        overlay: kept,
        termStart: termStart,
        week: 5,
        maxWeek: 18,
      );
      final item = projected.items.single;
      expect(item.day, 3);
      expect(item.startPeriod, 1);
      expect(item.endPeriod, 2);
      expect(item.teacher, '张老师');
      expect(item.location, 'A101');

      // 2) CoursePatch：用户仅改地点（A101->C303），远端改地点（B202）且改教师（李老师）
      final cpOverlay = ScheduleOverlay(
        accountKey: 'acct',
        termId: termId,
        coursePatches: <CoursePatch>[
          CoursePatch(
            id: 'cp_keep',
            courseUid: uid,
            location: 'C303',
            baseName: '高等数学',
            baseTeacher: '张老师',
            baseLocation: 'A101',
          ),
        ],
      );
      final cr1 = reconcileScheduleSync(
        previous: Schedule(
          termId: termId,
          maxWeeks: 18,
          entries: <ScheduleEntry>[baseEntry],
        ),
        fetched: fetched,
        overlay: cpOverlay,
        maxWeek: 18,
      );
      expect(cr1.newConflicts, hasLength(1));
      expect(cr1.newConflicts.single.user!.teacher, '张老师');
      final cpKept = resolveConflictKeepUser(
        cr1.overlay,
        cr1.newConflicts.single.id,
      );
      final cpProjected = projectScheduleWeek(
        schedule: fetched,
        overlay: cpKept,
        termStart: termStart,
        week: 5,
        maxWeek: 18,
      );
      expect(cpProjected.items.single.teacher, '张老师');
      expect(cpProjected.items.single.location, 'C303');
    });

    test('CoursePatch 多时段精确匹配与远端删课冲突（保留 / 采用远端 / 转自建）', () {
      final slot1 = _entry(
        id: 'p1',
        jxbId: 'JXB_MULTI',
        name: '大学物理',
        teacher: '王老师',
        location: 'A101',
        day: 1,
        start: 1,
        end: 2,
        weeks: const <int>[1, 2],
      );
      final slot2 = _entry(
        id: 'p2',
        jxbId: 'JXB_MULTI',
        name: '大学物理',
        teacher: '王老师',
        location: 'A101',
        day: 4,
        start: 3,
        end: 4,
        weeks: const <int>[1, 2],
      );
      final uid = courseUidOf(slot1, termId);
      final overlay = ScheduleOverlay(
        accountKey: 'acct',
        termId: termId,
        coursePatches: <CoursePatch>[
          CoursePatch(
            id: 'cp_multi',
            courseUid: uid,
            location: 'C303',
            baseName: '大学物理',
            baseTeacher: '王老师',
            baseLocation: 'A101',
          ),
        ],
      );

      // 仅第 2 个时段改地点（第 1 个时段仍为 A101）→ 仍应检出冲突，不再漏报
      final fetchedPartial = Schedule(
        termId: termId,
        maxWeeks: 18,
        entries: <ScheduleEntry>[
          slot1,
          _entry(
            id: 'p2_new',
            jxbId: 'JXB_MULTI',
            name: '大学物理',
            teacher: '王老师',
            location: 'B202',
            day: 4,
            start: 3,
            end: 4,
            weeks: const <int>[1, 2],
          ),
        ],
      );
      final multiRes = reconcileScheduleSync(
        previous: Schedule(
          termId: termId,
          maxWeeks: 18,
          entries: <ScheduleEntry>[slot1, slot2],
        ),
        fetched: fetchedPartial,
        overlay: overlay,
        maxWeek: 18,
      );
      expect(multiRes.newConflicts, hasLength(1));
      expect(multiRes.newConflicts.single.remote!.location, 'A101 / B202');

      // 教务删除整门课 → 发出 remoteDeleted 冲突而非静默成孤儿补丁
      final delRes = reconcileScheduleSync(
        previous: Schedule(
          termId: termId,
          maxWeeks: 18,
          entries: <ScheduleEntry>[slot1, slot2],
        ),
        fetched: const Schedule(
          termId: termId,
          maxWeeks: 18,
          entries: <ScheduleEntry>[],
        ),
        overlay: overlay,
        maxWeek: 18,
      );
      expect(delRes.newConflicts, hasLength(1));
      expect(delRes.newConflicts.single.kind, SyncConflictKind.remoteDeleted);

      // 1) KeepUser 后再同步不再重报
      final keepDel = resolveConflictKeepUser(
        delRes.overlay,
        delRes.newConflicts.single.id,
      );
      final delRes2 = reconcileScheduleSync(
        previous: const Schedule(
          termId: termId,
          maxWeeks: 18,
          entries: <ScheduleEntry>[],
        ),
        fetched: const Schedule(
          termId: termId,
          maxWeeks: 18,
          entries: <ScheduleEntry>[],
        ),
        overlay: keepDel,
        maxWeek: 18,
      );
      expect(delRes2.newConflicts, isEmpty);

      // 2) ConvertToCustom 转为自建课并清掉孤儿 CoursePatch
      final converted = resolveConflictConvertToCustom(
        delRes.overlay,
        delRes.newConflicts.single.id,
        newCustomId: 'cst_from_cp',
      );
      expect(converted.coursePatches, isEmpty);
      expect(converted.customCourses.single.location, 'C303');
      expect(converted.syncConflicts, isEmpty);
    });

    test('多时段 CoursePatch 仅改教师时选「保留我的」不串改其他时段教室，且未决冲突挂到投影卡片', () {
      final mon = _entry(
        id: 'm1',
        jxbId: 'JXB_MS',
        name: '数据结构',
        teacher: '张老师',
        location: 'A101',
        day: 1,
        start: 1,
        end: 2,
        weeks: const <int>[1, 2],
      );
      final wed = _entry(
        id: 'm2',
        jxbId: 'JXB_MS',
        name: '数据结构',
        teacher: '张老师',
        location: 'B202',
        day: 3,
        start: 3,
        end: 4,
        weeks: const <int>[1, 2],
      );
      final uid = courseUidOf(mon, termId);
      final overlay = ScheduleOverlay(
        accountKey: 'acct',
        termId: termId,
        coursePatches: <CoursePatch>[
          CoursePatch(
            id: 'cp_teacher_only',
            courseUid: uid,
            teacher: '赵老师',
            baseName: '数据结构',
            baseTeacher: '张老师',
            baseLocation: 'A101',
          ),
        ],
      );
      final fetched = Schedule(
        termId: termId,
        maxWeeks: 18,
        entries: <ScheduleEntry>[
          _entry(
            id: 'm1_r',
            jxbId: 'JXB_MS',
            name: '数据结构',
            teacher: '李老师',
            location: 'A101',
            day: 1,
            start: 1,
            end: 2,
            weeks: const <int>[1, 2],
          ),
          _entry(
            id: 'm2_r',
            jxbId: 'JXB_MS',
            name: '数据结构',
            teacher: '李老师',
            location: 'B202',
            day: 3,
            start: 3,
            end: 4,
            weeks: const <int>[1, 2],
          ),
        ],
      );

      final res = reconcileScheduleSync(
        previous: Schedule(
          termId: termId,
          maxWeeks: 18,
          entries: <ScheduleEntry>[mon, wed],
        ),
        fetched: fetched,
        overlay: overlay,
        maxWeek: 18,
      );
      expect(res.newConflicts, hasLength(1));

      // 未决 CoursePatch 冲突必须传递到周视图卡片上，确保课表网格渲染冲突边框。
      final conflictView = projectScheduleWeek(
        schedule: fetched,
        overlay: res.overlay,
        termStart: termStart,
        week: 1,
        maxWeek: 18,
      );
      expect(conflictView.items, hasLength(2));
      expect(conflictView.items.every((i) => i.hasSyncConflict), isTrue);

      // 选择「保留我的」：仅保留用户改过的教师，不得把 A101 写进 CoursePatch.location 覆盖周三 B202。
      final kept = resolveConflictKeepUser(
        res.overlay,
        res.newConflicts.single.id,
      );
      expect(kept.coursePatches.single.teacher, '赵老师');
      expect(kept.coursePatches.single.location, isNull);
      final afterKeep = projectScheduleWeek(
        schedule: fetched,
        overlay: kept,
        termStart: termStart,
        week: 1,
        maxWeek: 18,
      );
      expect(afterKeep.items.map((i) => i.location).toSet(), <String>{
        'A101',
        'B202',
      });
    });

    test('LessonPatch 用户改星期 + 教务改节次自动合并时更新 origin，投影不丢用户修改', () {
      final baseEntry = _entry(
        id: 'm_base',
        jxbId: 'JXB_MATH',
        name: '高等数学',
        day: 1,
        start: 1,
        end: 2,
        weeks: const <int>[1, 2, 3, 4, 5, 6],
      );
      final baseUid = courseUidOf(baseEntry, termId);
      final anchor = OriginAnchor(
        courseUid: baseUid,
        week: 5,
        day: 1,
        startPeriod: 1,
        endPeriod: 2,
      );
      const baseSnap = LessonSnapshot(
        week: 5,
        day: 1,
        startPeriod: 1,
        endPeriod: 2,
        name: '高等数学',
        teacher: '张老师',
        location: 'A101',
      );
      final previous = Schedule(
        termId: termId,
        maxWeeks: 18,
        entries: <ScheduleEntry>[baseEntry],
      );
      final overlay = ScheduleOverlay(
        accountKey: 'acct',
        termId: termId,
        lessonPatches: <LessonPatch>[
          LessonPatch(
            id: 'lp_day_only',
            origin: anchor,
            targetDay: 3,
            baseSnapshot: baseSnap,
          ),
        ],
      );
      final fetched = Schedule(
        termId: termId,
        maxWeeks: 18,
        entries: <ScheduleEntry>[
          _entry(
            id: 'm_other',
            jxbId: 'JXB_MATH',
            name: '高等数学',
            day: 1,
            start: 1,
            end: 2,
            weeks: const <int>[1, 2, 3, 4, 6],
          ),
          _entry(
            id: 'm_w5_p34',
            jxbId: 'JXB_MATH',
            name: '高等数学',
            day: 1,
            start: 3,
            end: 4,
            weeks: const <int>[5],
          ),
        ],
      );
      final res = reconcileScheduleSync(
        previous: previous,
        fetched: fetched,
        overlay: overlay,
        maxWeek: 18,
      );
      expect(res.autoMergedCount, 1);
      expect(res.overlay.unresolvedConflicts, isEmpty);
      expect(res.overlay.lessonPatches.single.origin.startPeriod, 3);
      expect(res.overlay.lessonPatches.single.origin.endPeriod, 4);

      final view = projectScheduleWeek(
        schedule: fetched,
        overlay: res.overlay,
        termStart: termStart,
        week: 5,
        maxWeek: 18,
      );
      expect(view.items, hasLength(1));
      expect(view.items.single.day, 3);
      expect(view.items.single.startPeriod, 3);
      expect(view.items.single.endPeriod, 4);
    });

    test(
      'ScheduleOverlayController.activateBucket A->B->A 快速切换不被晚归的 B 覆写',
      () async {
        final gateB = Completer<void>();
        final store = _GatedOverlayStore(
          initialBuckets: <String, ScheduleOverlay>{
            'acct|termB': ScheduleOverlay(
              accountKey: 'acct',
              termId: 'termB',
              customCourses: const <CustomCourse>[
                CustomCourse(
                  id: 'c_b',
                  name: 'B学期课',
                  day: 2,
                  startPeriod: 1,
                  endPeriod: 2,
                  weeks: <int>[1],
                ),
              ],
            ),
          },
          gates: <String, Completer<void>>{'acct|termB': gateB},
        );
        final controller = ScheduleOverlayController(store: store);
        addTearDown(controller.dispose);
        await controller.activateBucket(accountKey: 'acct', termId: 'termA');
        expect(controller.overlay.termId, 'termA');

        final loadB = controller.activateBucket(
          accountKey: 'acct',
          termId: 'termB',
        );
        await controller.activateBucket(accountKey: 'acct', termId: 'termA');
        gateB.complete();
        await loadB;

        expect(controller.overlay.termId, 'termA');
        expect(controller.overlay.customCourses, isEmpty);
      },
    );

    test('同步自动清理过期与孤儿已解决冲突，防止 overlay JSON 无限增长', () {
      final now = DateTime(2026, 11, 1);
      final overlay = ScheduleOverlay(
        accountKey: 'acct',
        termId: termId,
        coursePatches: const <CoursePatch>[
          CoursePatch(
            id: 'cp_alive',
            courseUid: 'zf:2026-2027-1:JXB_ALIVE',
            location: 'B201',
            baseName: '高数',
            baseTeacher: '张老师',
            baseLocation: 'A101',
          ),
        ],
        syncConflicts: <SyncConflictRecord>[
          // 1. 孤儿已解决记录（关联补丁已不存在）→ 必须清理
          SyncConflictRecord(
            id: 'old_orphan',
            kind: SyncConflictKind.fieldConflict,
            courseUid: 'zf:2026-2027-1:JXB_GONE',
            patchId: 'cp_deleted',
            title: '旧课',
            summary: '旧冲突',
            detectedAt: now.subtract(const Duration(days: 1)),
            resolved: true,
          ),
          // 2. 超过 30 天保留期的已解决记录 → 必须清理
          SyncConflictRecord(
            id: 'old_expired',
            kind: SyncConflictKind.fieldConflict,
            courseUid: 'zf:2026-2027-1:JXB_ALIVE',
            patchId: 'cp_alive',
            title: '高数',
            summary: '过期冲突',
            detectedAt: now.subtract(const Duration(days: 45)),
            resolved: true,
          ),
          // 3. 30 天内且关联补丁仍活跃的已解决记录 → 保留
          SyncConflictRecord(
            id: 'recent_alive',
            kind: SyncConflictKind.fieldConflict,
            courseUid: 'zf:2026-2027-1:JXB_ALIVE',
            patchId: 'cp_alive',
            title: '高数',
            summary: '近期已决',
            detectedAt: now.subtract(const Duration(days: 5)),
            resolved: true,
          ),
        ],
      );
      final fetched = Schedule(
        termId: termId,
        maxWeeks: 18,
        entries: <ScheduleEntry>[
          _entry(
            id: 'alive',
            jxbId: 'JXB_ALIVE',
            name: '高数',
            teacher: '张老师',
            location: 'A101',
            day: 1,
            start: 1,
            end: 2,
            weeks: const <int>[1],
          ),
        ],
      );

      final res = reconcileScheduleSync(
        previous: fetched,
        fetched: fetched,
        overlay: overlay,
        maxWeek: 18,
        now: now,
      );
      expect(res.prunedResolvedCount, 2);
      expect(res.hasChanges, isTrue);
      expect(res.overlay.syncConflicts.map((c) => c.id).toList(), <String>[
        'recent_alive',
      ]);
    });
  });

  group('ExamProjection (周课表考试投影与容差节次吸附)', () {
    final sections = defaultTimetable().sections; // 08:30-10:05(1-2), 10:25-12:00(3-4), 13:30-15:05(5-6), 15:25-17:00(7-8), 18:00-19:35(9-10)

    test('过滤不完整日期/时刻考试：缺开始、缺结束、倒挂、跨多日均不展示', () {
      final exams = <ExamItem>[
        const ExamItem(courseName: '无时间'),
        ExamItem(courseName: '缺结束', startTime: DateTime(2026, 9, 1, 8, 30)),
        ExamItem(
          courseName: '时间倒挂',
          startTime: DateTime(2026, 9, 1, 10, 30),
          endTime: DateTime(2026, 9, 1, 8, 30),
        ),
        ExamItem(
          courseName: '跨多日',
          startTime: DateTime(2026, 9, 1, 8, 30),
          endTime: DateTime(2026, 9, 2, 10, 30),
        ),
        ExamItem(
          courseName: '开学前补考',
          startTime: DateTime(2026, 8, 28, 8, 30),
          endTime: DateTime(2026, 8, 28, 10, 30),
        ),
      ];
      final proj = projectExamsForWeek(
        exams: exams,
        termStart: termStart,
        week: 1,
        sections: sections,
        maxGridSection: 10,
      );
      expect(proj.isEmpty, isTrue);
      expect(maxExamWeekOf(exams, termStart), 0);
    });

    test('容差节次吸附：08:30-10:30 拖入大课间 5 分钟不误占第 3 节；跨作息错位标 misaligned', () {
      final exams = <ExamItem>[
        // 第 1 周周二 08:30-10:30：P1(45m), P2(45m), P3 仅重叠 5m -> 应吸附 1-2 节
        ExamItem(
          courseName: '高等数学',
          startTime: DateTime(2026, 9, 1, 8, 30),
          endTime: DateTime(2026, 9, 1, 10, 30),
          classroom: '崂山校区 弘毅楼201',
          seatNumber: '12',
        ),
        // 第 1 周周三 14:00-16:00（春夏作息时间落在秋冬表 13:30 下午档）-> 标 isTimeMisaligned
        ExamItem(
          courseName: '大学物理',
          startTime: DateTime(2026, 9, 2, 14, 0),
          endTime: DateTime(2026, 9, 2, 16, 0),
          classroom: '四方校区 2教305',
        ),
      ];
      final proj = projectExamsForWeek(
        exams: exams,
        termStart: termStart,
        week: 1,
        sections: sections,
        maxGridSection: 10,
      );
      expect(proj.where((e) => !e.isPlaced), isEmpty);
      final placed = proj.where((e) => e.isPlaced).toList();
      expect(placed.length, 2);

      final mathExam = placed[0];
      expect(mathExam.day, 2);
      expect(mathExam.startPeriod, 1);
      expect(mathExam.endPeriod, 2);
      expect(mathExam.timeLabel, '08:30-10:30');
      expect(
        formatExamLocation(mathExam.exam, showLocation: true),
        '弘毅楼201 · 12座',
      );
      expect(formatExamLocation(mathExam.exam, showLocation: false), '');

      final physExam = placed[1];
      expect(physExam.day, 3);
      expect(physExam.startPeriod, 5);
      expect(physExam.endPeriod, 7);
    });

    test('无法对齐时段（午休 / 晚课后 / 早课前）不强塞节次，统一归入 unplaced 兜底条', () {
      final exams = <ExamItem>[
        ExamItem(
          courseName: '午间口语',
          startTime: DateTime(2026, 9, 1, 12, 15),
          endTime: DateTime(2026, 9, 1, 13, 15),
          classroom: '语音室 102',
        ),
        ExamItem(
          courseName: '夜间机试',
          startTime: DateTime(2026, 9, 1, 20, 0),
          endTime: DateTime(2026, 9, 1, 22, 0),
          classroom: '机房 401',
        ),
      ];
      final proj = projectExamsForWeek(
        exams: exams,
        termStart: termStart,
        week: 1,
        sections: sections,
        maxGridSection: 10,
      );
      expect(proj.where((e) => e.isPlaced), isEmpty);
      final unplaced = proj.where((e) => !e.isPlaced).toList();
      expect(unplaced.length, 2);
      expect(unplaced[0].exam.courseName, '午间口语');
      expect(unplaced[0].timeLabel, '12:15-13:15');
      expect(unplaced[1].exam.courseName, '夜间机试');
    });

    test('maxExamWeekOf 支持考试周超出正课周且受 maxExamWeekCap 上限保护', () {
      final exams = <ExamItem>[
        ExamItem(
          courseName: '第19周期末',
          startTime: DateTime(
            2026,
            8,
            31,
          ).add(const Duration(days: 18 * 7 + 2, hours: 8, minutes: 30)),
          endTime: DateTime(
            2026,
            8,
            31,
          ).add(const Duration(days: 18 * 7 + 2, hours: 10, minutes: 30)),
        ),
      ];
      expect(maxExamWeekOf(exams, termStart), 19);

      final farFuture = <ExamItem>[
        ExamItem(
          courseName: '异常远期',
          startTime: DateTime(2028, 1, 10, 8, 30),
          endTime: DateTime(2028, 1, 10, 10, 30),
        ),
      ];
      expect(maxExamWeekOf(farFuture, termStart), maxExamWeekCap);
    });

    test('maxDayOverrideWeekOf 统计整天调课目标最大周次并受上限保护', () {
      const rules = <DayOverrideRule>[
        DayOverrideRule(
          id: 'h1',
          mode: DayOverrideMode.holiday,
          startDateIso: '2027-02-01',
          endDateIso: '2027-02-10',
        ),
        DayOverrideRule(
          id: 'm1',
          mode: DayOverrideMode.moveDate,
          startDateIso: '2026-12-28',
          targetDateIso: '2027-01-11',
        ),
      ];
      expect(maxDayOverrideWeekOf(rules, termStart), 20);
      expect(
        maxDayOverrideWeekOf(const <DayOverrideRule>[
          DayOverrideRule(
            id: 'm_far',
            mode: DayOverrideMode.moveDate,
            startDateIso: '2026-12-28',
            targetDateIso: '2029-01-01',
          ),
        ], termStart),
        maxExtendedWeekCap,
      );
    });

    test('仅修改整天调课后某节课的节次时，仍跟随调课目标日且受放假规则约束', () {
      // termStart = 2026-08-31 (W1 Mon); W1 Wed = 2026-09-02, W1 Sun = 2026-09-06
      final entry = _entry(
        id: 'e1',
        jxbId: 'J1',
        name: '高数',
        day: 3,
        start: 1,
        end: 2,
        weeks: const <int>[1, 2],
      );
      final uid = courseUidOf(entry, termId);
      final anchorW1 = OriginAnchor(
        courseUid: uid,
        week: 1,
        day: 3,
        startPeriod: 1,
        endPeriod: 2,
      );
      final anchorW2 = OriginAnchor(
        courseUid: uid,
        week: 2,
        day: 3,
        startPeriod: 1,
        endPeriod: 2,
      );
      final overlay = ScheduleOverlay(
        accountKey: 'acct',
        termId: termId,
        dayOverrides: const <DayOverrideRule>[
          DayOverrideRule(
            id: 'm1',
            mode: DayOverrideMode.moveDate,
            startDateIso: '2026-09-02', // W1 Wed
            targetDateIso: '2026-09-06', // W1 Sun
          ),
          DayOverrideRule(
            id: 'h1',
            mode: DayOverrideMode.holiday,
            startDateIso: '2026-09-09', // W2 Wed 放假
          ),
        ],
        lessonPatches: <LessonPatch>[
          LessonPatch(
            id: 'lp_w1',
            origin: anchorW1,
            targetStartPeriod: 3,
            targetEndPeriod: 4,
            baseSnapshot: const LessonSnapshot(
              week: 1,
              day: 3,
              startPeriod: 1,
              endPeriod: 2,
              name: '高数',
              teacher: '张老师',
              location: 'A101',
            ),
          ),
          LessonPatch(
            id: 'lp_w2',
            origin: anchorW2,
            targetStartPeriod: 5,
            targetEndPeriod: 6,
            baseSnapshot: const LessonSnapshot(
              week: 2,
              day: 3,
              startPeriod: 1,
              endPeriod: 2,
              name: '高数',
              teacher: '张老师',
              location: 'A101',
            ),
          ),
        ],
      );

      final schedule = Schedule(
        termId: termId,
        maxWeeks: 18,
        entries: <ScheduleEntry>[entry],
      );
      final w1 = projectScheduleWeek(
        schedule: schedule,
        overlay: overlay,
        termStart: termStart,
        week: 1,
        maxWeek: 18,
      );
      expect(w1.items, hasLength(1));
      expect(w1.items.single.day, 7); // 留在调入的周日，不得瞬移回周三
      expect(w1.items.single.startPeriod, 3);
      expect(w1.items.single.endPeriod, 4);

      final w2 = projectScheduleWeek(
        schedule: schedule,
        overlay: overlay,
        termStart: termStart,
        week: 2,
        maxWeek: 18,
      );
      expect(w2.items, isEmpty); // W2 周三放假，仅改节次的课仍应放假停课
    });

    test('已隐藏的教务课不触发 shadowDuplicate 冲突', () {
      final entry = _entry(
        id: 'e1',
        jxbId: 'J1',
        name: '高数',
        day: 1,
        start: 1,
        end: 2,
        weeks: const <int>[1, 2],
      );
      final uid = courseUidOf(entry, termId);
      final hiddenOverlay = ScheduleOverlay(
        accountKey: 'acct',
        termId: termId,
        coursePatches: <CoursePatch>[
          CoursePatch(id: 'cp1', courseUid: uid, hidden: true, baseName: '高数'),
        ],
        customCourses: const <CustomCourse>[
          CustomCourse(
            id: 'cc1',
            name: '高数',
            day: 1,
            startPeriod: 1,
            endPeriod: 2,
            weeks: <int>[1, 2],
          ),
        ],
      );

      final schedule = Schedule(
        termId: termId,
        maxWeeks: 18,
        entries: <ScheduleEntry>[entry],
      );
      final res = reconcileScheduleSync(
        previous: schedule,
        fetched: schedule,
        overlay: hiddenOverlay,
        maxWeek: 18,
      );
      expect(
        res.overlay.syncConflicts.where(
          (c) => c.kind == SyncConflictKind.shadowDuplicate,
        ),
        isEmpty,
      );
    });
  });

  group('summarizeScheduleSyncChanges（同步变动气泡摘要）', () {
    test('无基准/跨学期/顺序抖动返回 null；变动仅展示科目与维度且超 3 项折叠', () {
      final e1 = _entry(
        id: 'e1',
        jxbId: 'J1',
        name: '高等数学',
        teacher: '张老师',
        location: 'A101',
        day: 1,
        start: 1,
        end: 2,
        weeks: const <int>[1, 2],
      );
      final e2 = _entry(
        id: 'e2',
        jxbId: 'J2',
        name: '大学物理',
        teacher: '李老师',
        location: 'B202',
        day: 2,
        start: 3,
        end: 4,
        weeks: const <int>[1, 2],
      );
      final e3 = _entry(
        id: 'e3',
        jxbId: 'J3',
        name: '大学体育',
        day: 4,
        start: 5,
        end: 6,
        weeks: const <int>[1],
      );
      const r1 = ScheduleRemark(
        practical: true,
        content: '金工实习 1-2周',
        courseName: '金工实习',
      );
      final prev = Schedule(
        termId: termId,
        maxWeeks: 18,
        entries: <ScheduleEntry>[e1, e2, e3],
        remarks: const <ScheduleRemark>[r1],
      );

      expect(
        summarizeScheduleSyncChanges(previous: null, fetched: prev),
        isNull,
      );
      expect(
        summarizeScheduleSyncChanges(
          previous: prev,
          fetched: Schedule(
            termId: '2026-2027-2',
            maxWeeks: 18,
            entries: <ScheduleEntry>[e1],
          ),
        ),
        isNull,
      );
      expect(
        summarizeScheduleSyncChanges(
          previous: prev,
          fetched: Schedule(
            termId: termId,
            maxWeeks: 18,
            entries: <ScheduleEntry>[e3, e1, e2],
            remarks: const <ScheduleRemark>[r1],
          ),
        ),
        isNull,
      );

      final single = summarizeScheduleSyncChanges(
        previous: prev,
        fetched: Schedule(
          termId: termId,
          maxWeeks: 18,
          entries: <ScheduleEntry>[
            _entry(
              id: 'e1',
              jxbId: 'J1',
              name: '高等数学',
              teacher: '张老师',
              location: 'C303',
              day: 1,
              start: 1,
              end: 2,
              weeks: const <int>[1, 2],
            ),
            e2,
            e3,
          ],
          remarks: const <ScheduleRemark>[r1],
        ),
      )!;
      expect(single.title, '课表有更新');
      expect(single.details, <String>['高等数学 · 地点变动']);

      final multi = summarizeScheduleSyncChanges(
        previous: prev,
        fetched: Schedule(
          termId: termId,
          maxWeeks: 18,
          entries: <ScheduleEntry>[
            _entry(
              id: 'e1',
              jxbId: 'J1',
              name: '高等数学',
              teacher: '王老师',
              location: 'C303',
              day: 1,
              start: 1,
              end: 2,
              weeks: const <int>[1, 2],
            ),
            _entry(
              id: 'e2',
              jxbId: 'J2',
              name: '大学物理',
              teacher: '李老师',
              location: 'B202',
              day: 3,
              start: 1,
              end: 2,
              weeks: const <int>[1, 2, 3],
            ),
            _entry(
              id: 'e4',
              jxbId: 'J4',
              name: '数据结构',
              day: 5,
              start: 1,
              end: 2,
              weeks: const <int>[1],
            ),
          ],
          remarks: const <ScheduleRemark>[
            ScheduleRemark(
              practical: true,
              content: '金工实习 3-4周',
              courseName: '金工实习',
            ),
            ScheduleRemark(
              practical: false,
              content: '形势与政策讲座',
              courseName: '形势与政策',
            ),
          ],
        ),
      )!;
      expect(multi.title, '课表有 6 项变动');
      expect(multi.details, <String>[
        '高等数学 · 地点、教师变动',
        '大学物理 · 时间、周次变动',
        '数据结构 · 新增课程',
        '…等共 6 项',
      ]);
      expect(multi.details.join(' '), isNot(contains('C303')));

      final conflict = SyncConflictRecord(
        id: 'c1',
        kind: SyncConflictKind.fieldConflict,
        courseUid: 'u1',
        title: '高等数学',
        summary: '冲突',
        detectedAt: DateTime(2026, 9, 1),
      );
      final withConflict = summarizeScheduleSyncChanges(
        previous: prev,
        fetched: prev,
        reconcile: SyncReconcileResult(
          overlay: ScheduleOverlay(accountKey: 'a', termId: termId),
          newConflicts: <SyncConflictRecord>[conflict],
        ),
      )!;
      expect(withConflict.isConflict, isTrue);
      expect(withConflict.title, '教务有 1 项变动与你的修改冲突');
      expect(withConflict.details, <String>['点右上角菜单查看']);

      final converged = summarizeScheduleSyncChanges(
        previous: prev,
        fetched: prev,
        reconcile: SyncReconcileResult(
          overlay: ScheduleOverlay(accountKey: 'a', termId: termId),
          convergedCount: 2,
        ),
      )!;
      expect(converged.title, '课表已更新');
      expect(converged.details, <String>['已自动同步你的 2 项修改']);
    });
  });
}

class _FailingOverlayStore extends InMemoryScheduleOverlayStore {
  bool failNextSave = false;

  @override
  Future<void> save(ScheduleOverlay overlay) async {
    if (failNextSave) {
      failNextSave = false;
      throw const FileSystemException('disk full');
    }
    await super.save(overlay);
  }
}

class _GatedOverlayStore extends InMemoryScheduleOverlayStore {
  _GatedOverlayStore({
    this.initialBuckets = const <String, ScheduleOverlay>{},
    required this.gates,
  });

  final Map<String, ScheduleOverlay> initialBuckets;
  final Map<String, Completer<void>> gates;

  @override
  Future<ScheduleOverlay> load({
    required String accountKey,
    required String termId,
  }) async {
    final key = '$accountKey|$termId';
    final gate = gates[key];
    if (gate != null) await gate.future;
    return initialBuckets[key] ??
        await super.load(accountKey: accountKey, termId: termId);
  }
}

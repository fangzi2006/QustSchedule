import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:qustschedule/src/app_model.dart';
import 'package:qustschedule/src/preferences_repository.dart';
import 'package:qustschedule/src/schedule_service.dart';
import 'package:qustschedule/src/term_schedule_cache.dart';
import 'package:zf_academic/zf_academic_io.dart';

import 'support/fake_backend.dart';

Schedule _termSchedule(String termId, String courseName) => Schedule(
  termId: termId,
  maxWeeks: 18,
  entries: <ScheduleEntry>[
    ScheduleEntry(
      id: '${termId}_1',
      name: courseName,
      teacher: '陈老师',
      location: '弘毅楼 301',
      day: 2,
      startPeriod: 1,
      endPeriod: 2,
      weeks: const <int>[1, 2, 3],
      courseCode: 'C-$termId',
      examMethod: '考试',
    ),
  ],
);

void main() {
  group('TermScheduleController', () {
    test('当前学期直接复用主课表零网络开销，切换未来学期联网拉取并写入分桶缓存，与主课表严格隔离', () async {
      final fetchedTermIds = <String?>[];
      final backend = FakeBackend(
        fetchBehavior: (call, termId) async {
          fetchedTermIds.add(termId);
          return _termSchedule(termId ?? '2025-2026-1', '新学期课程($termId)');
        },
      );
      final cache = InMemoryTermScheduleCache();
      final model = AppModel(
        service: ScheduleService(
          credentials: InMemoryCredentialStore(),
          cookieStorage: FakeSessionRepository(),
          backendFactory: (_) => backend,
          baseUrl: 'https://jw.example.edu.cn/jwglxt',
        ),
        preferences: Preferences.inMemory(),
        termScheduleCache: cache,
        schoolBaseUrl: 'https://jw.example.edu.cn/jwglxt',
      );
      addTearDown(model.dispose);

      final mainSchedule = _termSchedule('2025-2026-1', '本学期主课');
      model.hydrateForTest(
        schedule: mainSchedule,
        terms: const Terms(
          currentId: '2025-2026-1',
          items: <Term>[
            Term(
              id: '2025-2026-1',
              name: '2025-2026 第1学期',
              year: 2025,
              semester: 1,
            ),
          ],
        ),
      );

      // 1. 打开默认当前学期：直接秒用内存主课表，0 次网络请求
      await model.termSchedule.openInitialTerm();
      expect(model.termSchedule.selectedTermId, '2025-2026-1');
      expect(model.termSchedule.schedule?.entries.first.name, '本学期主课');
      expect(backend.fetchCount, 0);

      // 2. 切到未来学期：发一次带 termId 的请求，且不影响主课表
      await model.termSchedule.selectTerm('2025-2026-2');
      expect(fetchedTermIds, <String?>['2025-2026-2']);
      expect(model.termSchedule.schedule?.termId, '2025-2026-2');
      expect(
        model.termSchedule.schedule?.entries.first.name,
        '新学期课程(2025-2026-2)',
      );
      expect(model.scheduleState.termId, '2025-2026-1');
      expect(model.scheduleState.schedule?.entries.first.name, '本学期主课');

      // 3. 切回当前学期再切回未来学期：命中内存/磁盘缓存不重拉
      await model.termSchedule.selectTerm('2025-2026-1');
      await model.termSchedule.selectTerm('2025-2026-2');
      expect(backend.fetchCount, 1);

      // 4. 手动强刷：发起新请求
      await model.termSchedule.refreshCurrentTerm();
      expect(backend.fetchCount, 2);

      // 5. 退出登录清空内存与磁盘缓存
      await model.signOut();
      expect(model.termSchedule.schedule, isNull);
      expect(
        await cache.load(
          '2025-2026-2',
          baseUrl: 'https://jw.example.edu.cn/jwglxt',
        ),
        isNull,
      );
    });

    test('快速连续切换学期时旧请求返回不会覆盖新学期（_loadSeq 防串台）', () async {
      final firstCompleter = Completer<Schedule>();
      final secondCompleter = Completer<Schedule>();
      final backend = FakeBackend(
        fetchBehavior: (call, termId) {
          if (termId == '2024-2025-1') return firstCompleter.future;
          return secondCompleter.future;
        },
      );
      final model = AppModel(
        service: ScheduleService(
          credentials: InMemoryCredentialStore(),
          cookieStorage: FakeSessionRepository(),
          backendFactory: (_) => backend,
          baseUrl: 'https://jw.example.edu.cn/jwglxt',
        ),
        preferences: Preferences.inMemory(),
        termScheduleCache: InMemoryTermScheduleCache(),
        schoolBaseUrl: 'https://jw.example.edu.cn/jwglxt',
      );
      addTearDown(model.dispose);
      model.hydrateForTest(schedule: _termSchedule('2025-2026-1', '本学期'));

      final f1 = model.termSchedule.selectTerm('2024-2025-1');
      final f2 = model.termSchedule.selectTerm('2025-2026-2');

      // 新请求先返回，旧请求后返回
      secondCompleter.complete(_termSchedule('2025-2026-2', '新学期目标'));
      await f2;
      firstCompleter.complete(_termSchedule('2024-2025-1', '过期旧学期'));
      await f1;

      expect(model.termSchedule.selectedTermId, '2025-2026-2');
      expect(model.termSchedule.loadedTermId, '2025-2026-2');
      expect(model.termSchedule.schedule?.entries.first.name, '新学期目标');
    });

    test('会话过期时置 needsRelogin 供页内引导重新登录', () async {
      final backend = FakeBackend(
        fetchBehavior: (call, termId) async {
          throw const AcademicError(ErrorCode.sessionExpired, '会话已过期');
        },
      );
      final model = AppModel(
        service: ScheduleService(
          credentials: InMemoryCredentialStore(),
          cookieStorage: FakeSessionRepository(),
          backendFactory: (_) => backend,
          baseUrl: 'https://jw.example.edu.cn/jwglxt',
        ),
        preferences: Preferences.inMemory(),
        termScheduleCache: InMemoryTermScheduleCache(),
        schoolBaseUrl: 'https://jw.example.edu.cn/jwglxt',
      );
      addTearDown(model.dispose);
      model.hydrateForTest(schedule: _termSchedule('2025-2026-1', '本学期'));

      await model.termSchedule.selectTerm('2025-2026-2');
      expect(model.termSchedule.loading, isFalse);
      expect(model.termSchedule.needsRelogin, isTrue);
      expect(model.termSchedule.error, isNotNull);
    });

    test('FileTermScheduleCache 读穿缓存：连续查询多个已落盘学期仅读盘解析 1 次', () async {
      final dir = await Directory.systemTemp.createTemp('term_sched_cache_');
      addTearDown(() async {
        if (dir.existsSync()) await dir.delete(recursive: true);
      });
      final file = File('${dir.path}/zf-term-schedules-cache.json');
      const baseUrl = 'https://jw.example.edu.cn/jwglxt';

      final writer = FileTermScheduleCache.fromFile(file);
      await writer.save(
        CachedTermSchedule(
          baseUrl: baseUrl,
          schedule: _termSchedule('2024-2025-1', '大一上课程'),
          fetchedAt: DateTime(2026, 1, 1),
        ),
      );
      await writer.save(
        CachedTermSchedule(
          baseUrl: baseUrl,
          schedule: _termSchedule('2024-2025-2', '大一下课程'),
          fetchedAt: DateTime(2026, 1, 2),
        ),
      );

      final reader = FileTermScheduleCache.fromFile(file);
      final first = await reader.load('2024-2025-1', baseUrl: baseUrl);
      final second = await reader.load('2024-2025-2', baseUrl: baseUrl);
      final miss = await reader.load('2025-2026-2', baseUrl: baseUrl);

      expect(first?.schedule.entries.first.name, '大一上课程');
      expect(second?.schedule.entries.first.name, '大一下课程');
      expect(miss, isNull);
      expect(reader.debugDiskReadCount, 1);
    });

    test(
      'TermScheduleController.maxWeek 忽略旧缓存 maxWeeks 并按实际课程周次自适应（空表保底 1）',
      () async {
        final backend = FakeBackend(
          fetchBehavior: (call, termId) async {
            if (termId == '2025-2026-2') {
              return const Schedule(
                termId: '2025-2026-2',
                maxWeeks: 18,
                entries: <ScheduleEntry>[],
              );
            }
            return _termSchedule(termId ?? '2025-2026-1', '短学期课');
          },
        );
        final model = AppModel(
          service: ScheduleService(
            credentials: InMemoryCredentialStore(),
            cookieStorage: FakeSessionRepository(),
            backendFactory: (_) => backend,
            baseUrl: 'https://jw.example.edu.cn/jwglxt',
          ),
          preferences: Preferences.inMemory(),
          termScheduleCache: InMemoryTermScheduleCache(),
          schoolBaseUrl: 'https://jw.example.edu.cn/jwglxt',
        );
        addTearDown(model.dispose);

        // 初始无课表保底 1 周
        expect(model.termSchedule.maxWeek, 1);

        // _termSchedule 的 maxWeeks 字段为旧值 18，但课程仅 1..3 周 → 自适应为 3 周
        model.hydrateForTest(schedule: _termSchedule('2025-2026-1', '本学期'));
        await model.termSchedule.openInitialTerm();
        expect(model.termSchedule.maxWeek, 3);

        // 切到空课表学期（即便 JSON 残留 maxWeeks: 18）→ 保底 1 周
        await model.termSchedule.selectTerm('2025-2026-2');
        expect(model.termSchedule.maxWeek, 1);
      },
    );

    test('切校后 syncScheduleContext 先清旧校再写入新校上下文，不擦除刚同步的新校课表', () async {
      final backend = FakeBackend(
        fetchBehavior: (call, termId) async =>
            _termSchedule(termId ?? '2025-2026-2', '新校课程'),
      );
      final model = AppModel(
        service: ScheduleService(
          credentials: InMemoryCredentialStore(),
          cookieStorage: FakeSessionRepository(),
          backendFactory: (_) => backend,
          baseUrl: 'https://school-a.edu.cn/jwglxt',
        ),
        preferences: Preferences.inMemory(),
        termScheduleCache: InMemoryTermScheduleCache(),
        schoolBaseUrl: 'https://school-a.edu.cn/jwglxt',
      );
      addTearDown(model.dispose);

      model.termSchedule.syncScheduleContext(
        schoolBaseUrl: 'https://school-a.edu.cn/jwglxt',
        currentTermId: '2025-2026-1',
        currentSchedule: _termSchedule('2025-2026-1', 'A校课'),
      );
      await model.termSchedule.openInitialTerm();
      expect(model.termSchedule.schedule?.entries.first.name, 'A校课');

      // 切到 B 校：新上下文必须完整保留，首开无需重复联网
      model.termSchedule.syncScheduleContext(
        schoolBaseUrl: 'https://school-b.edu.cn/jwglxt',
        currentTermId: '2025-2026-2',
        currentSchedule: _termSchedule('2025-2026-2', 'B校课'),
      );
      await model.termSchedule.openInitialTerm();
      expect(model.termSchedule.selectedTermId, '2025-2026-2');
      expect(model.termSchedule.schedule?.entries.first.name, 'B校课');
      expect(backend.fetchCount, 0);
    });

    test('FileTermScheduleCache 并发 load/save 与 clear 不复活已删数据', () async {
      final dir = await Directory.systemTemp.createTemp('term_sched_race_');
      addTearDown(() async {
        if (dir.existsSync()) await dir.delete(recursive: true);
      });
      final file = File('${dir.path}/zf-term-schedules-cache.json');
      const baseUrl = 'https://jw.example.edu.cn/jwglxt';

      final writer = FileTermScheduleCache.fromFile(file);
      await writer.save(
        CachedTermSchedule(
          baseUrl: baseUrl,
          schedule: _termSchedule('2024-2025-1', '旧课'),
          fetchedAt: DateTime(2026, 1, 1),
        ),
      );

      final reader = FileTermScheduleCache.fromFile(file);
      final loadFuture = reader.load('2024-2025-1', baseUrl: baseUrl);
      final clearFuture = reader.clear();
      await Future.wait(<Future<Object?>>[loadFuture, clearFuture]);

      expect(await reader.load('2024-2025-1', baseUrl: baseUrl), isNull);
    });
  });
}

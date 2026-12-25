import 'package:flutter_test/flutter_test.dart';
import 'package:qustschedule/src/academic_cache.dart';
import 'package:qustschedule/src/academic_service.dart';
import 'package:qustschedule/src/schedule_service.dart';
import 'package:zf_academic/zf_academic.dart';

import 'support/fake_backend.dart';

void main() {
  group('GradeStats.calculate', () {
    test('returns zeroed stats when list is empty', () {
      final stats = GradeStats.calculate(const []);
      expect(stats.averageGpa, equals(0.0));
      expect(stats.totalCredits, equals(0.0));
      expect(stats.passedCredits, equals(0.0));
      expect(stats.totalCourses, equals(0));
      expect(stats.passedCourses, equals(0));
    });

    test('calculates weighted GPA and passed credits accurately', () {
      final grades = [
        const GradeItem(
          courseName: '高等数学A',
          credit: 4.0,
          gradePoint: 4.0,
          rawScore: '90',
        ),
        const GradeItem(
          courseName: '大学英语',
          credit: 2.0,
          gradePoint: 2.0,
          rawScore: '70',
        ),
        const GradeItem(
          courseName: '大学物理B',
          credit: 3.0,
          gradePoint: 0.0,
          rawScore: '45',
        ),
      ];

      final stats = GradeStats.calculate(grades);
      expect(stats.totalCourses, equals(3));
      expect(stats.passedCourses, equals(2));
      expect(stats.totalCredits, equals(9.0));
      expect(stats.passedCredits, equals(6.0));
      // GPA = (4.0 * 4.0 + 2.0 * 2.0 + 3.0 * 0.0) / (4.0 + 2.0 + 3.0) = 20 / 9 = 2.2222...
      expect(stats.averageGpa, closeTo(20.0 / 9.0, 0.0001));
    });

    test('recognizes qualitative and extended passing scores vs failing', () {
      final grades = [
        const GradeItem(courseName: '形势与政策', credit: 1.0, rawScore: '通过'),
        const GradeItem(courseName: '军事理论', credit: 1.5, rawScore: '优秀'),
        const GradeItem(courseName: '毕业设计', credit: 4.0, rawScore: '中等'),
        const GradeItem(courseName: '大学英语免修', credit: 2.0, rawScore: '免修'),
        const GradeItem(courseName: '体育免考', credit: 1.0, rawScore: '免考'),
        const GradeItem(courseName: '金工实习', credit: 1.5, rawScore: '合格'),
        const GradeItem(courseName: '通识选修1', credit: 1.0, rawScore: 'P'),
        const GradeItem(courseName: '通识选修2', credit: 0.5, rawScore: 'p'),
        const GradeItem(courseName: '高等数学挂科', credit: 4.0, rawScore: '不及格'),
        const GradeItem(courseName: '未通过科目', credit: 1.0, rawScore: '不通过'),
      ];

      final stats = GradeStats.calculate(grades);
      expect(stats.totalCourses, equals(10));
      expect(stats.passedCourses, equals(8));
      expect(stats.passedCredits, equals(12.5));
    });
  });

  group('AcademicService operations', () {
    late FakeBackend backend;
    late ScheduleService scheduleService;
    late InMemoryExamCache examCache;
    late InMemoryGradesCache gradesCache;
    late AcademicService academicService;

    setUp(() {
      backend = FakeBackend();
      scheduleService = ScheduleService(
        credentials: InMemoryCredentialStore(),
        cookieStorage: FakeSessionRepository(),
        captchaHandler: (_) async => null,
        backendFactory: (_) => backend,
      );
      examCache = InMemoryExamCache();
      gradesCache = InMemoryGradesCache();
      academicService = AcademicService(
        service: scheduleService,
        examCache: examCache,
        gradesCache: gradesCache,
      );
    });

    test(
      'fetchExams and fetchGrades query service and cache results',
      () async {
        expect(await examCache.load('2026-2027-1'), isNull);
        final exams = await academicService.fetchExams('2026-2027-1');
        expect(exams, isNotEmpty);
        expect(backend.examsCount, equals(1));
        final cachedExams = await examCache.load('2026-2027-1');
        expect(cachedExams, isNotNull);
        expect(cachedExams!.items.length, equals(exams.length));

        expect(await gradesCache.load('2026-2027-1'), isNull);
        final grades = await academicService.fetchGrades('2026-2027-1');
        expect(grades, isNotEmpty);
        expect(backend.gradesCount, equals(1));
        final cachedGrades = await gradesCache.load('2026-2027-1');
        expect(cachedGrades, isNotNull);
        expect(cachedGrades!.items.length, equals(grades.length));
        expect(cachedGrades.isNotEvaluated, isFalse);
      },
    );

    test(
      'fetchGrades records isNotEvaluated on notEvaluated AcademicError',
      () async {
        backend.gradesBehavior = (_, _) =>
            throw const AcademicError(ErrorCode.notEvaluated, '未评教');

        await expectLater(
          () => academicService.fetchGrades('2026-2027-1'),
          throwsA(isA<AcademicError>()),
        );

        final cached = await gradesCache.load('2026-2027-1');
        expect(cached, isNotNull);
        expect(cached!.isNotEvaluated, isTrue);
        expect(cached.items, isEmpty);
      },
    );

    test(
      'fetchGrades preserves existing cached items when notEvaluated occurs',
      () async {
        const existingGrade = GradeItem(
          courseName: '离散数学',
          credit: 3.0,
          gradePoint: 4.0,
          rawScore: '92',
        );
        await gradesCache.save('2026-2027-1', const [existingGrade]);

        backend.gradesBehavior = (_, _) =>
            throw const AcademicError(ErrorCode.notEvaluated, '未评教');

        await expectLater(
          () => academicService.fetchGrades('2026-2027-1'),
          throwsA(isA<AcademicError>()),
        );

        final cached = await gradesCache.load('2026-2027-1');
        expect(cached, isNotNull);
        expect(cached!.isNotEvaluated, isTrue);
        expect(cached.items, hasLength(1));
        expect(cached.items.first.courseName, equals('离散数学'));
      },
    );

    test(
      'fetchGrades notEvaluated 路径单次调用 markNotEvaluated 不再重复 load + save',
      () async {
        final spyCache = _SpyGradesCache();
        await spyCache.save('2026-2027-1', const [
          GradeItem(
            courseName: '编译原理',
            credit: 3.0,
            gradePoint: 4.0,
            rawScore: '93',
          ),
        ]);
        spyCache.resetCounts();

        final svc = AcademicService(
          service: scheduleService,
          examCache: examCache,
          gradesCache: spyCache,
        );
        backend.gradesBehavior = (_, _) =>
            throw const AcademicError(ErrorCode.notEvaluated, '未评教');

        await expectLater(
          () => svc.fetchGrades('2026-2027-1'),
          throwsA(isA<AcademicError>()),
        );

        expect(spyCache.loadCalls, equals(0));
        expect(spyCache.saveCalls, equals(0));
        expect(spyCache.markNotEvaluatedCalls, equals(1));
        final cached = await spyCache.load('2026-2027-1');
        expect(cached?.isNotEvaluated, isTrue);
        expect(cached?.items.single.courseName, equals('编译原理'));
      },
    );

    test('并发 fetchExams/fetchGrades 会话过期时合并为 1 次自动重登并更新缓存', () async {
      final creds = scheduleService.credentials;
      await creds.save(
        '${scheduleService.baseUrl.toLowerCase()}|20240001',
        const Credentials('20240001', 'pw'),
      );
      scheduleService.accountHint = '20240001';

      var examsCall = 0;
      backend.examsBehavior = (call, termId) async {
        examsCall++;
        if (examsCall == 1) throw expired();
        return sampleExams();
      };
      var gradesCall = 0;
      backend.gradesBehavior = (call, termId) async {
        gradesCall++;
        if (gradesCall == 1) throw expired();
        return sampleGrades();
      };

      await Future.wait(<Future<dynamic>>[
        academicService.fetchExams('2026-2027-1'),
        academicService.fetchGrades('2026-2027-1'),
      ]);

      expect(backend.loginCount, equals(1), reason: '并发查询失效合并为 1 次重登');
      expect(backend.examsCount, equals(2));
      expect(backend.gradesCount, equals(2));

      final cachedExams = await examCache.load('2026-2027-1');
      final cachedGrades = await gradesCache.load('2026-2027-1');
      expect(cachedExams?.items, isNotEmpty);
      expect(cachedGrades?.items, isNotEmpty);
    });

    test('mergeGradeComponents 精准对齐批量分项、补齐特殊总评并保留未变动补考分项', () {
      const normal = GradeItem(
        courseName: '线性代数',
        courseCode: 'MATH201',
        credit: 3.0,
        gradePoint: 0.0,
        rawScore: '作弊',
        examNature: '正常考试',
        termId: '2024-2025-1',
        classSectionId: 'JXB_LA',
      );
      const makeupUnchanged = GradeItem(
        courseName: '军事理论',
        courseCode: 'D108991200',
        credit: 1.0,
        gradePoint: 0.0,
        rawScore: '46',
        examNature: '补考一',
        termId: '2024-2025-2',
        classSectionId: 'JXB_MIL_MK',
      );
      const makeupChanged = GradeItem(
        courseName: '大学物理',
        courseCode: 'PHY101',
        credit: 3.0,
        gradePoint: 1.0,
        rawScore: '60',
        examNature: '补考一',
        termId: '2024-2025-2',
        classSectionId: 'JXB_PHY_MK',
      );

      final merged = mergeGradeComponents(
        grades: const <GradeItem>[normal, makeupUnchanged, makeupChanged],
        batchBreakdowns: const <String, List<GradeComponent>>{
          '2024-2025-1|JXB_LA': <GradeComponent>[
            GradeComponent(name: '平时', weight: '50%', score: '80'),
            GradeComponent(name: '期末', weight: '50%', score: ''),
            GradeComponent(name: '总评', score: ''),
          ],
        },
        existingGrades: <GradeItem>[
          makeupUnchanged.copyWith(
            components: const <GradeComponent>[
              GradeComponent(name: '补考', score: '69'),
              GradeComponent(name: '总评', score: '46'),
            ],
          ),
          const GradeItem(
            courseName: '大学物理',
            courseCode: 'PHY101',
            credit: 3.0,
            gradePoint: 0.0,
            rawScore: '40',
            examNature: '补考一',
            termId: '2024-2025-2',
            classSectionId: 'JXB_PHY_MK',
            components: <GradeComponent>[
              GradeComponent(name: '补考', score: '40'),
            ],
          ),
        ],
      );

      // 特殊总评空值由主列表 rawScore 补齐
      expect(merged[0].components?.last.score, '作弊');
      expect(merged[0].components?[1].score, '');
      // 补考成绩未变：保留旧分项缓存
      expect(merged[1].components, hasLength(2));
      expect(merged[1].components?.first.name, '补考');
      // 补考成绩已变：失效旧分项，等待按需重新拉取
      expect(merged[2].components, isNull);
    });

    test('fetchGrades 批量分项失败时静默降级，fetchGradeDetails 单独拉取并回写缓存', () async {
      const course = GradeItem(
        courseName: '军事理论',
        courseCode: 'D108991200',
        credit: 1.0,
        gradePoint: 0.0,
        rawScore: '46',
        examNature: '补考一',
        termId: '2024-2025-2',
        classSectionId: 'JXB_MIL_MK',
      );
      backend.gradesBehavior = (_, _) async => const <GradeItem>[course];
      backend.gradeBreakdownsBehavior = (_, _) =>
          throw const AcademicError(ErrorCode.accessForbidden, '无 N305007 权限');
      backend.gradeDetailsBehavior = (_, _) async => const <GradeComponent>[
        GradeComponent(name: '补考', score: '69'),
        GradeComponent(name: '总评', score: '46'),
      ];

      final grades = await academicService.fetchGrades('2024-2025-2');
      expect(grades.single.components, isNull);

      final details = await academicService.fetchGradeDetails(
        '2024-2025-2',
        grades.single,
      );
      expect(details, hasLength(2));

      final cached = await gradesCache.load('2024-2025-2');
      expect(cached?.items.single.components, equals(details));
    });
  });

  group('sortGrades', () {
    const sample = <GradeItem>[
      GradeItem(
        courseName: '大学英语',
        credit: 2.0,
        gradePoint: 3.5,
        rawScore: '85',
        numericScore: 85.0,
        courseNature: '必修课',
      ),
      GradeItem(
        courseName: '军事理论',
        credit: 1.0,
        rawScore: '优秀',
        courseNature: '通识课',
      ),
      GradeItem(
        courseName: '高等数学',
        credit: 5.0,
        gradePoint: 4.5,
        rawScore: '95',
        numericScore: 95.0,
        courseNature: '必修课',
      ),
      GradeItem(
        courseName: '体育缓考',
        credit: 1.0,
        rawScore: '缓考',
        courseNature: '',
      ),
      GradeItem(
        courseName: '数据结构',
        credit: 4.0,
        gradePoint: 3.5,
        rawScore: '85',
        courseNature: '专业必修',
      ),
      GradeItem(
        courseName: '形势与政策',
        credit: 1.0,
        gradePoint: 2.0,
        rawScore: '合格',
        courseNature: '通识课',
      ),
    ];

    test('original field or length <= 1 returns identical list', () {
      expect(
        identical(sortGrades(sample, field: GradeSortField.original), sample),
        isTrue,
      );
      const single = <GradeItem>[
        GradeItem(courseName: '单科', credit: 2.0, rawScore: '88'),
      ];
      expect(
        identical(sortGrades(single, field: GradeSortField.score), single),
        isTrue,
      );
    });

    test(
      'sorts by score, gradePoint, credit and courseNature with nulls last',
      () {
        expect(
          sortGrades(
            sample,
            field: GradeSortField.score,
          ).map((e) => e.courseName).toList(),
          <String>['高等数学', '军事理论', '数据结构', '大学英语', '形势与政策', '体育缓考'],
        );
        expect(
          sortGrades(
            sample,
            field: GradeSortField.score,
            descending: false,
          ).map((e) => e.courseName).toList(),
          <String>['形势与政策', '数据结构', '大学英语', '高等数学', '军事理论', '体育缓考'],
        );
        expect(
          sortGrades(
            sample,
            field: GradeSortField.gradePoint,
            descending: false,
          ).map((e) => e.courseName).toList(),
          <String>['形势与政策', '数据结构', '大学英语', '高等数学', '军事理论', '体育缓考'],
        );
        expect(
          sortGrades(
            sample,
            field: GradeSortField.credit,
          ).map((e) => e.courseName).toList(),
          <String>['高等数学', '数据结构', '大学英语', '军事理论', '形势与政策', '体育缓考'],
        );
        final byNature = sortGrades(
          sample,
          field: GradeSortField.courseNature,
          descending: false,
        );
        expect(byNature.last.courseName, '体育缓考');
        expect(
          byNature
              .where((e) => e.courseNature == '必修课')
              .map((e) => e.courseName)
              .toList(),
          <String>['高等数学', '大学英语'],
        );

        const sameCourse = <GradeItem>[
          GradeItem(
            courseName: '电路',
            credit: 3.0,
            rawScore: '60',
            examNature: '补考一',
          ),
          GradeItem(
            courseName: '电路',
            credit: 3.0,
            rawScore: '60',
            examNature: '正常考试',
          ),
        ];
        expect(
          sortGrades(
            sameCourse,
            field: GradeSortField.score,
          ).map((e) => e.examNature).toList(),
          <String>['正常考试', '补考一'],
        );
      },
    );
  });

  group('summarizeAcademicSyncChanges（学业变动气泡摘要）', () {
    AcademicSyncSummary? run({
      List<ExamItem>? oldExams,
      List<ExamItem>? newExams,
      List<GradeItem>? oldGrades,
      List<GradeItem>? newGrades,
      bool hasOldExams = true,
      bool hasOldGrades = true,
    }) => summarizeAcademicSyncChanges(
      existingExams: oldExams,
      freshExams: newExams ?? const <ExamItem>[],
      existingGrades: oldGrades,
      freshGrades: newGrades ?? const <GradeItem>[],
      hasOldExams: hasOldExams,
      hasOldGrades: hasOldGrades,
      isDebugCleared: false,
    );

    test('无基准或仅分项变化返回 null；考试与成绩变动只含科目和维度且零数值泄露', () {
      const e = ExamItem(courseName: '高等数学', classroom: 'A101');
      const g = GradeItem(courseName: '高等数学', credit: 4, rawScore: '90');
      expect(
        run(
          newExams: const <ExamItem>[e],
          newGrades: const <GradeItem>[g],
          hasOldExams: false,
          hasOldGrades: false,
        ),
        isNull,
      );
      expect(
        run(
          oldExams: const <ExamItem>[e],
          newExams: const <ExamItem>[e],
          oldGrades: const <GradeItem>[g],
          newGrades: <GradeItem>[
            g.copyWith(
              components: const <GradeComponent>[
                GradeComponent(name: '总评', score: '90'),
              ],
            ),
          ],
        ),
        isNull,
      );

      final addedExams = run(
        oldExams: const <ExamItem>[],
        newExams: const <ExamItem>[
          ExamItem(courseName: '高数', classroom: 'A101'),
          ExamItem(courseName: '线代'),
          ExamItem(courseName: '大物'),
          ExamItem(courseName: '英语'),
        ],
      )!;
      expect(addedExams.title, '新增 4 门考试安排');
      expect(addedExams.details, <String>['高数、线代、大物 等 4 门']);

      final modExams = run(
        oldExams: <ExamItem>[
          ExamItem(
            courseName: '大物',
            startTime: DateTime(2026, 1, 10, 8, 30),
            classroom: 'A101',
          ),
          const ExamItem(courseName: '概率论', examForm: '闭卷'),
        ],
        newExams: <ExamItem>[
          ExamItem(
            courseName: '大物',
            startTime: DateTime(2026, 1, 12, 14, 0),
            classroom: 'B203',
          ),
          const ExamItem(courseName: '概率论', examForm: '开卷'),
        ],
      )!;
      expect(modExams.title, '考试安排有更新');
      expect(modExams.details, <String>['大物 · 时间、考场变动', '概率论 · 考试信息变动']);

      final addedGrades = run(
        oldGrades: const <GradeItem>[],
        newGrades: const <GradeItem>[
          GradeItem(courseName: '高数', credit: 4, rawScore: '95'),
          GradeItem(
            courseName: '大物',
            credit: 3,
            rawScore: '68',
            examNature: '补考',
          ),
        ],
      )!;
      expect(addedGrades.title, '新增 2 门成绩');
      expect(addedGrades.details, <String>['高数、大物(补考)']);

      final both = run(
        oldExams: const <ExamItem>[ExamItem(courseName: '线代', classroom: 'A1')],
        newExams: const <ExamItem>[
          ExamItem(courseName: '线代', classroom: 'B2'),
          ExamItem(courseName: '数据结构'),
        ],
        oldGrades: const <GradeItem>[
          GradeItem(courseName: '大物', credit: 3, rawScore: '58'),
        ],
        newGrades: const <GradeItem>[
          GradeItem(courseName: '大物', credit: 3, rawScore: '65'),
          GradeItem(courseName: '高数', credit: 4, rawScore: '96'),
        ],
      )!;
      expect(both.title, '学业数据有更新');
      expect(both.details, <String>[
        '线代 · 考场变动',
        '数据结构 · 新增考试',
        '高数 · 新出成绩',
        '…等共 4 项',
      ]);
      expect(both.details.join(' '), isNot(contains('96')));
    });
  });
}

class _SpyGradesCache extends InMemoryGradesCache {
  int loadCalls = 0;
  int saveCalls = 0;
  int markNotEvaluatedCalls = 0;

  void resetCounts() {
    loadCalls = 0;
    saveCalls = 0;
    markNotEvaluatedCalls = 0;
  }

  @override
  Future<CachedTermGrades?> load(String termId) {
    loadCalls++;
    return super.load(termId);
  }

  @override
  Future<void> save(
    String termId,
    List<GradeItem> items, {
    bool isNotEvaluated = false,
  }) {
    saveCalls++;
    return super.save(termId, items, isNotEvaluated: isNotEvaluated);
  }

  @override
  Future<void> markNotEvaluated(String termId) {
    markNotEvaluatedCalls++;
    return super.markNotEvaluated(termId);
  }
}

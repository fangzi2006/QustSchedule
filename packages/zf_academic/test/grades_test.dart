import 'package:test/test.dart';
import 'package:zf_academic/src/academic_query.dart';
import 'package:zf_academic/zf_academic_io.dart';

import 'support/synthetic_zf.dart';

void main() {
  group('成绩数据清洗与模型 (jsonGrades & GradeItem)', () {
    test('完整解析成绩行各字段', () {
      final rows = <Map<String, dynamic>>[
        <String, dynamic>{
          'kcmc': '高等数学A(1)',
          'kch': 'MATH101',
          'xf': '4.5',
          'jd': '4.0',
          'cj': '90',
          'bfzcj': '90.0',
          'kcxzmc': '必修',
          'kclbmc': '通识核心',
          'ksxz': '正常考试',
          'xnm': '2024',
          'xqm': '3',
        },
      ];
      final items = jsonGrades(rows);
      expect(items, hasLength(1));
      final grade = items.first;
      expect(grade.courseName, '高等数学A(1)');
      expect(grade.courseCode, 'MATH101');
      expect(grade.credit, 4.5);
      expect(grade.gradePoint, 4.0);
      expect(grade.rawScore, '90');
      expect(grade.numericScore, 90.0);
      expect(grade.courseNature, '必修');
      expect(grade.courseCategory, '通识核心');
      expect(grade.examNature, '正常考试');
      expect(grade.termId, '2024-2025-1');
    });

    test('过滤掉课程名为空的无效数据', () {
      final rows = <Map<String, dynamic>>[
        <String, dynamic>{'kcmc': '', 'xf': '2.0'},
        <String, dynamic>{'kcmc': '大学体育', 'xf': '1.0', 'cj': '80'},
      ];
      final items = jsonGrades(rows);
      expect(items, hasLength(1));
      expect(items.first.courseName, '大学体育');
    });

    test('GradeItem JSON 往返序列化保真（含分项与向后兼容旧缓存）', () {
      const original = GradeItem(
        courseName: '软件工程',
        courseCode: 'CS301',
        credit: 3.0,
        gradePoint: 4.2,
        rawScore: '92',
        numericScore: 92.0,
        courseNature: '专业必修',
        courseCategory: '专业课',
        examNature: '正常考试',
        termId: '2024-2025-2',
        classSectionId: 'JXB_CS301',
        studentInternalId: 'XH_001',
        components: <GradeComponent>[
          GradeComponent(name: '平时', weight: '30%', score: '95'),
          GradeComponent(name: '期末', weight: '70%', score: '90.7'),
          GradeComponent(name: '总评', score: '92'),
        ],
      );
      final json = original.toJson();
      final restored = GradeItem.fromJson(json);
      expect(restored, equals(original));
      expect(restored.hashCode, equals(original.hashCode));
      expect(restored.toString(), contains('软件工程'));

      // 旧版本缓存无 classSectionId/studentInternalId/components 时安全解析
      final legacy = GradeItem.fromJson(<String, dynamic>{
        'courseName': '旧缓存课程',
        'credit': 2.0,
        'rawScore': '85',
      });
      expect(legacy.classSectionId, isEmpty);
      expect(legacy.studentInternalId, isEmpty);
      expect(legacy.components, isNull);
    });

    test('jsonGradeBreakdowns 解析占比、空值与分组键', () {
      final map = jsonGradeBreakdowns(<Map<String, dynamic>>[
        <String, dynamic>{
          'xnm': '2025',
          'xqm': '12',
          'jxb_id': 'JXB_1',
          'xmblmc': '课堂活动(20%)',
          'xmcj': '90',
        },
        <String, dynamic>{
          'xnm': '2025',
          'xqm': '12',
          'jxb_id': 'JXB_1',
          'xmblmc': '期末(80%)',
          'xmcj': null,
        },
        <String, dynamic>{
          'xnm': '2025',
          'xqm': '12',
          'jxb_id': 'JXB_1',
          'xmblmc': '总评',
          'xmcj': 'null',
        },
      ]);
      final list = map['2025-2026-2|JXB_1'];
      expect(list, isNotNull);
      expect(list, const <GradeComponent>[
        GradeComponent(name: '课堂活动', weight: '20%', score: '90'),
        GradeComponent(name: '期末', weight: '80%', score: ''),
        GradeComponent(name: '总评', weight: '', score: ''),
      ]);
    });

    test('htmlGradeDetails 解析正常考与补考 HTML 分项表格', () {
      const html = '''
      <table>
        <tr><th>成绩分项</th><th>成绩分项比例</th><th>成绩</th></tr>
        <tr><td>【 课堂活动 】</td><td>30%&nbsp;</td><td>88&nbsp;</td></tr>
        <tr><td>【 补考 】</td><td>&nbsp;</td><td>69&nbsp;</td></tr>
        <tr><td>【 总评 】</td><td>&nbsp;</td><td>46&nbsp;</td></tr>
      </table>
      ''';
      final items = htmlGradeDetails(html);
      expect(items, const <GradeComponent>[
        GradeComponent(name: '课堂活动', weight: '30%', score: '88'),
        GradeComponent(name: '补考', weight: '', score: '69'),
        GradeComponent(name: '总评', weight: '', score: '46'),
      ]);
    });
  });

  group('客户端网络查询 (fetchGrades)', () {
    test('登录后成功拉取成绩并验证 showCount=500 参数', () async {
      await withServer((server) async {
        final client =
            vmZhengfangClient(ZfClientConfig(baseUrl: server.baseUrl));
        await client.login(Credentials(server.username, server.password));

        final grades = await client.fetchGrades('2026-2027-1');
        expect(grades, hasLength(2));
        expect(grades[0].courseName, '高等数学A(1)');
        expect(grades[0].gradePoint, 4.0);
        expect(grades[1].courseName, '大学英语(1)');

        // 核对请求参数带 showCount=500
        final req = server.requests.lastWhere(
          (r) => r.path.endsWith('/cjcx/cjcx_cxDgXscj.html'),
        );
        expect(req.form['queryModel.showCount'], '500');
        expect(req.form['xnm'], '2026');
        expect(req.form['xqm'], '3');
        client.dispose();
      });
    });

    test('遇到教务未评教拦截抛出 notEvaluated 错误', () async {
      await withServer((server) async {
        final client =
            vmZhengfangClient(ZfClientConfig(baseUrl: server.baseUrl));
        await client.login(Credentials(server.username, server.password));

        await expectLater(
          client.fetchGrades('2026-2027-1'),
          throwsA(
            isA<AcademicError>().having(
              (e) => e.code,
              'code',
              ErrorCode.notEvaluated,
            ),
          ),
        );
        client.dispose();
      },
          const SyntheticZfOptions(
            gradesBody: '{"message": "请先完成本学期教学质量评价后再查询成绩", "flag": "-1"}',
          ));
    });

    test('课程名称包含"教学质量评价"关键词但返回了成绩列表时正常出分不被误拦截', () async {
      const bodyWithEvaluationCourse = '''
      {
        "items": [
          {
            "kcmc": "教育学前沿：教学质量评价与监控专题",
            "kch": "EDU501",
            "xf": "2.0",
            "jd": "4.5",
            "cj": "95",
            "bfzcj": "95.0",
            "kcxzmc": "选修",
            "kclbmc": "专业选修",
            "ksxz": "正常考试",
            "xnm": "2026",
            "xqm": "3"
          }
        ]
      }
      ''';
      await withServer((server) async {
        final client =
            vmZhengfangClient(ZfClientConfig(baseUrl: server.baseUrl));
        await client.login(Credentials(server.username, server.password));

        final grades = await client.fetchGrades('2026-2027-1');
        expect(grades, hasLength(1));
        expect(grades.first.courseName, '教育学前沿：教学质量评价与监控专题');
        expect(grades.first.numericScore, 95.0);
        client.dispose();
      }, const SyntheticZfOptions(gradesBody: bodyWithEvaluationCourse));
    });

    test('未登录时拉取成绩抛出 SESSION_EXPIRED', () async {
      await withServer((server) async {
        final client =
            vmZhengfangClient(ZfClientConfig(baseUrl: server.baseUrl));
        await expectLater(
          client.fetchGrades('2026-2027-1'),
          throwsA(
            isA<AcademicError>().having(
              (e) => e.code,
              'code',
              ErrorCode.sessionExpired,
            ),
          ),
        );
        client.dispose();
      });
    });

    test('fetchGradeBreakdowns 与 fetchGradeDetails 正常请求并解析', () async {
      await withServer((server) async {
        final client =
            vmZhengfangClient(ZfClientConfig(baseUrl: server.baseUrl));
        await client.login(Credentials(server.username, server.password));

        final grades = await client.fetchGrades('2026-2027-1');
        expect(grades.first.classSectionId, 'JXB_MATH_1');
        expect(grades.first.studentInternalId, 'XH_2026000001');

        final breakdowns = await client.fetchGradeBreakdowns('2026-2027-1');
        expect(breakdowns['2026-2027-1|JXB_MATH_1'], hasLength(3));
        expect(breakdowns['2026-2027-1|JXB_MATH_1']!.first.weight, '20%');

        final details = await client.fetchGradeDetails(grades.first);
        expect(details, const <GradeComponent>[
          GradeComponent(name: '补考', weight: '', score: '69'),
          GradeComponent(name: '总评', weight: '', score: '46'),
        ]);

        // 缺少 classSectionId 抛 validationFailed
        await expectLater(
          client.fetchGradeDetails(
            const GradeItem(
              courseName: '缺ID课',
              credit: 1.0,
              rawScore: '80',
              termId: '2026-2027-1',
            ),
          ),
          throwsA(
            isA<AcademicError>().having(
              (e) => e.code,
              'code',
              ErrorCode.validationFailed,
            ),
          ),
        );
        client.dispose();
      });
    });

    test('fetchGradeDetails 遇到单科未评教提示抛出 notEvaluated', () async {
      await withServer(
        (server) async {
          final client =
              vmZhengfangClient(ZfClientConfig(baseUrl: server.baseUrl));
          await client.login(Credentials(server.username, server.password));

          await expectLater(
            client.fetchGradeDetails(
              const GradeItem(
                courseName: '未评教课',
                credit: 2.0,
                rawScore: '85',
                termId: '2026-2027-1',
                classSectionId: 'JXB_1',
              ),
            ),
            throwsA(
              isA<AcademicError>().having(
                (e) => e.code,
                'code',
                ErrorCode.notEvaluated,
              ),
            ),
          );
          client.dispose();
        },
        const SyntheticZfOptions(
          gradeDetailsBody: '<div>该课程未完成评价，请先评教</div>',
        ),
      );
    });
  });
}

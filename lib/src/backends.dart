/// 客户端门面：把 `ZhengfangClient` 收窄成编排层真正用到的能力。
///
/// 存在的理由只有一个——可测试性。`ZhengfangClient` 用 factory 构造、
/// 内部直接持有 HTTP 客户端，测试里无法替换；编排层的单 flight / 熔断 /
/// 回滚逻辑又必须被确定性验证，所以在这里定义一个窄接口。
///
/// 生产环境用 [ZfBackend] 转发到真客户端；测试注入假实现。
library;

import 'package:zf_academic/zf_academic_io.dart';

abstract class ScheduleBackend {
  Future<Schedule> fetchSchedule([String? termId]);

  Future<Terms> fetchTerms();

  Future<List<ExamItem>> fetchExams([String? termId]);

  Future<List<GradeItem>> fetchGrades([String? termId]);

  Future<Map<String, List<GradeComponent>>> fetchGradeBreakdowns([
    String? termId,
  ]);

  Future<List<GradeComponent>> fetchGradeDetails(GradeItem grade);

  Future<AuthState> login(Credentials credentials);

  Future<AuthState> submitCaptcha(String code);

  Future<CaptchaState> refreshCaptcha();

  /// 读一次会话/身份信息。
  ///
  /// 用 Cookie 免登时客户端不知道"我是谁"，课表能取但设置页会显示未登录；
  /// 这个调用负责补齐。
  Future<SessionState> checkSession();

  CookieStoreSnapshot exportCookies();

  void importCookies(CookieStoreSnapshot snapshot);

  SessionInfo get session;

  String get cookieHeader;

  /// 最近一次课表查询的原始响应文本（调试用，未解析）。
  String? get lastScheduleRawBody;

  /// 最近一次课表查询解析出的 kbList 原始行（字段未归一化）。
  List<Map<String, dynamic>> get lastScheduleRows;

  /// 最近一次课表查询解析出的 sjkList 原始行（实践/其他课程）。
  List<Map<String, dynamic>> get lastScheduleRemarkRows;

  /// 最近一次学期列表查询的原始页面。
  String? get lastTermsRawBody;

  /// 最近一次成功解析出的学期列表（随当前会话有效，供上层避免重复拉取）。
  Terms? get lastTerms;

  /// 最近一次考试查询的原始响应文本与原始行。
  String? get lastExamsRawBody;
  List<Map<String, dynamic>> get lastExamsRows;

  /// 最近一次成绩查询的原始响应文本与原始行。
  String? get lastGradesRawBody;
  List<Map<String, dynamic>> get lastGradesRows;

  /// 探测当前教务地址协议特征（不提交任何账号密码）。
  Future<ZfProbeReport> probe();

  void close();
}

/// 转发到真实的 `ZhengfangClient`（dart:io 传输层）。
class ZfBackend implements ScheduleBackend {
  ZfBackend(this._client);

  final ZhengfangClient _client;

  @override
  Future<Schedule> fetchSchedule([String? termId]) =>
      _client.fetchSchedule(termId);

  @override
  Future<Terms> fetchTerms() => _client.fetchTerms();

  @override
  Future<List<ExamItem>> fetchExams([String? termId]) =>
      _client.fetchExams(termId);

  @override
  Future<List<GradeItem>> fetchGrades([String? termId]) =>
      _client.fetchGrades(termId);

  @override
  Future<Map<String, List<GradeComponent>>> fetchGradeBreakdowns([
    String? termId,
  ]) => _client.fetchGradeBreakdowns(termId);

  @override
  Future<List<GradeComponent>> fetchGradeDetails(GradeItem grade) =>
      _client.fetchGradeDetails(grade);

  @override
  Future<AuthState> login(Credentials credentials) =>
      _client.login(credentials);

  @override
  Future<AuthState> submitCaptcha(String code) => _client.submitCaptcha(code);

  @override
  Future<CaptchaState> refreshCaptcha() => _client.refreshCaptcha();

  @override
  Future<SessionState> checkSession() => _client.checkSession();

  @override
  CookieStoreSnapshot exportCookies() => _client.exportCookies();

  @override
  void importCookies(CookieStoreSnapshot snapshot) =>
      _client.importCookies(snapshot);

  @override
  SessionInfo get session => _client.session;

  @override
  String get cookieHeader => _client.cookieHeader;

  @override
  String? get lastScheduleRawBody => _client.lastScheduleRawBody;

  @override
  List<Map<String, dynamic>> get lastScheduleRows => _client.lastScheduleRows;

  @override
  List<Map<String, dynamic>> get lastScheduleRemarkRows =>
      _client.lastScheduleRemarkRows;

  @override
  String? get lastTermsRawBody => _client.lastTermsRawBody;

  @override
  Terms? get lastTerms => _client.lastTerms;

  @override
  String? get lastExamsRawBody => _client.lastExamsRawBody;

  @override
  List<Map<String, dynamic>> get lastExamsRows => _client.lastExamsRows;

  @override
  String? get lastGradesRawBody => _client.lastGradesRawBody;

  @override
  List<Map<String, dynamic>> get lastGradesRows => _client.lastGradesRows;

  @override
  Future<ZfProbeReport> probe() => _client.probe();

  @override
  void close() => _client.close();
}

/// 生产默认工厂：带 dart:io 传输层的真客户端。
ScheduleBackend defaultBackendFactory(ZfClientConfig config) =>
    ZfBackend(vmZhengfangClient(config));

/// 公共数据契约。
///
/// 登录态、学期、课表与课表备注等对外类型都定义在这里。协议层与 UI 之间只通过
/// 这些类型通信，所以协议层可以脱离 Flutter 单独测试。
library;

import 'cookies.dart';
import 'dart:typed_data';

// ---------------------------------------------------------------------------
// 登录
// ---------------------------------------------------------------------------

/// 登录成功。
final class AuthenticatedState implements AuthState {
  final String studentId;
  final String studentName;

  const AuthenticatedState(
      {required this.studentId, required this.studentName});
}

/// 需要验证码。`imageBase64` 是原始图片字节的 base64（不带 data: 前缀）。
final class CaptchaState implements AuthState {
  final String continuationId;
  final String imageBase64;
  final String mimeType;

  const CaptchaState({
    required this.continuationId,
    required this.imageBase64,
    required this.mimeType,
  });
}

/// 学校要求走统一认证 / 网页端人工验证，调用方需要打开 [url] 并在 [completionUrl] 结束。
final class WebLoginState implements AuthState {
  final String continuationId;
  final String url;
  final String completionUrl;

  const WebLoginState({
    required this.continuationId,
    required this.url,
    required this.completionUrl,
  });
}

sealed class AuthState {}

enum SessionStatus {
  authenticated('authenticated'),
  expired('expired'),

  /// 无法确认（页面 404 / 结构变化 / 读取失败）——不等于失效，不得驱动重新登录。
  unknown('unknown');

  final String wire;
  const SessionStatus(this.wire);
}

/// `checkSession()` 的返回：只可能是已登录或会话失效。
final class SessionState {
  final SessionStatus status;
  final String studentId;
  final String studentName;

  const SessionState({
    required this.status,
    required this.studentId,
    required this.studentName,
  });
}

// ---------------------------------------------------------------------------
// 学期与课表
// ---------------------------------------------------------------------------

final class Term {
  final String id;
  final String name;
  final int? year;
  final int? semester;

  const Term({required this.id, required this.name, this.year, this.semester});
}

final class Terms {
  final List<Term> items;
  final String currentId;

  const Terms({required this.items, required this.currentId});
}

final class ScheduleDetail {
  final String id;
  final String label;
  final String value;

  const ScheduleDetail({
    required this.id,
    required this.label,
    required this.value,
  });
}

/// 与 SDK `ScheduleEntry` 一致：同一门课按连续节次拆成多条，`id` 稳定可去重。
final class ScheduleEntry {
  final List<ScheduleDetail>? details;
  final String id;
  final String name;
  final String? teacher;
  final String? location;
  final int day;
  final int startPeriod;
  final int endPeriod;
  final List<int> weeks;

  /// 教学班/课程级稳定键（优先 `jxb_id` > `jx0404id` > `kcb_id` > `kb_id` > `kch_id`）。
  final String? courseKey;
  final String? courseCode;
  final String? classSectionId;
  final String? campus;
  final String? room;
  final String? rawWeeks;
  final String? teacherId;
  final String? courseNature;
  final String? examMethod;

  const ScheduleEntry({
    this.details,
    required this.id,
    required this.name,
    this.teacher,
    this.location,
    required this.day,
    required this.startPeriod,
    required this.endPeriod,
    required this.weeks,
    this.courseKey,
    this.courseCode,
    this.classSectionId,
    this.campus,
    this.room,
    this.rawWeeks,
    this.teacherId,
    this.courseNature,
    this.examMethod,
  });
}

final class Schedule {
  final String termId;
  final List<ScheduleEntry> entries;

  /// 课表"备注"：教务在课表页底部给出的**实践课程 / 其他课程**（来自响应的 `sjkList`）。
  final List<ScheduleRemark> remarks;
  final int maxWeeks;

  const Schedule({
    required this.termId,
    required this.entries,
    this.remarks = const <ScheduleRemark>[],
    required this.maxWeeks,
  });
}

/// 一条课表"备注"（实践课程 / 其他课程）。
///
/// 教务在课表查询响应里除 `kbList`（有固定时间的课）外，还会给一份 `sjkList`，
/// 对应网页课表最下方"备注"里的**实践课程**与**其他课程**：
///  - `sfsjk = 1` → 实践课程；`sfsjk = 0` → 其他课程；
///  - `sjkcgs` 是教务网页上显示的字段（实践/其他课程的内容）。
class ScheduleRemark {
  const ScheduleRemark({
    required this.practical,
    required this.content,
    this.courseName,
    this.teacher,
    this.weeks,
    this.location,
  });

  /// true = 实践课程（`sfsjk = 1`）；false = 其他课程（`sfsjk = 0`）。
  final bool practical;

  /// 教务网页显示的字段（`sjkcgs`）。
  final String content;

  /// 课程名（`kcmc`），可选。
  final String? courseName;

  /// 教师（`xm`），可选。
  final String? teacher;

  /// 周次（`zcd`），可选。
  final String? weeks;

  /// 地点（校区 + 教室），可选。
  final String? location;
}

// ---------------------------------------------------------------------------
// 考试与成绩
// ---------------------------------------------------------------------------

/// 一场考试安排（来自教务 kwgl/kscx_cxXsksxxIndex.html）。
final class ExamItem {
  final String courseName; // 课程名称 (kcmc)
  final String examType; // 考试批次 (ksmc, 如 "2024-2025-1期末考试")
  final DateTime? startTime; // 考试起始时刻
  final DateTime? endTime; // 考试终止时刻
  final String campus; // 校区 (xqmc, 如 "崂山校区")
  final String classroom; // 考场教室 (cdmc, 如 "弘毅楼 201")
  final String seatNumber; // 座位号 (zwh)
  final String examForm; // 形式 (ksfs/ksxs, 如 "闭卷/笔试")
  final String rawTimeStr; // 原始时间字符串 (如 "2025-01-08 08:30-10:30")
  final String status; // 状态/备注 (kszt/bz)

  const ExamItem({
    required this.courseName,
    this.examType = '',
    this.startTime,
    this.endTime,
    this.campus = '',
    this.classroom = '',
    this.seatNumber = '',
    this.examForm = '',
    this.rawTimeStr = '',
    this.status = '',
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'courseName': courseName,
        'examType': examType,
        if (startTime != null) 'startTime': startTime!.toIso8601String(),
        if (endTime != null) 'endTime': endTime!.toIso8601String(),
        'campus': campus,
        'classroom': classroom,
        'seatNumber': seatNumber,
        'examForm': examForm,
        'rawTimeStr': rawTimeStr,
        'status': status,
      };

  factory ExamItem.fromJson(Map<String, dynamic> json) => ExamItem(
        courseName: (json['courseName'] as String?) ?? '',
        examType: (json['examType'] as String?) ?? '',
        startTime: json['startTime'] != null
            ? DateTime.tryParse(json['startTime'] as String)
            : null,
        endTime: json['endTime'] != null
            ? DateTime.tryParse(json['endTime'] as String)
            : null,
        campus: (json['campus'] as String?) ?? '',
        classroom: (json['classroom'] as String?) ?? '',
        seatNumber: (json['seatNumber'] as String?) ?? '',
        examForm: (json['examForm'] as String?) ?? '',
        rawTimeStr: (json['rawTimeStr'] as String?) ?? '',
        status: (json['status'] as String?) ?? '',
      );

  /// 匹配常见时间写法（如 `08:30` / `8:30`），预编译避免高频计算重复构造正则。
  static final RegExp _timeOfDayRegex = RegExp(r'\d{1,2}:\d{2}');

  /// 有效结束时间：
  ///  1. 若已提供 [endTime]，直接使用；
  ///  2. 若仅有 [startTime] 且包含具体时刻（如 08:30），按标准考程 2 小时估算有效结束时刻；
  ///  3. 若仅有考试日期而无具体时刻，按该自然日终点 (23:59:59) 估算；
  ///  4. 无时间信息时返回 null。
  DateTime? get effectiveEndTime {
    if (endTime != null) return endTime;
    if (startTime == null) return null;
    final hasSpecificTime = _timeOfDayRegex.hasMatch(rawTimeStr);
    if (hasSpecificTime) {
      return startTime!.add(const Duration(hours: 2));
    }
    return DateTime(
      startTime!.year,
      startTime!.month,
      startTime!.day,
      23,
      59,
      59,
      999,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ExamItem &&
          runtimeType == other.runtimeType &&
          courseName == other.courseName &&
          examType == other.examType &&
          startTime == other.startTime &&
          endTime == other.endTime &&
          campus == other.campus &&
          classroom == other.classroom &&
          seatNumber == other.seatNumber &&
          examForm == other.examForm &&
          rawTimeStr == other.rawTimeStr &&
          status == other.status;

  @override
  int get hashCode => Object.hash(
        courseName,
        examType,
        startTime,
        endTime,
        campus,
        classroom,
        seatNumber,
        examForm,
        rawTimeStr,
        status,
      );

  @override
  String toString() =>
      'ExamItem($courseName, $examType, $rawTimeStr, $classroom, $seatNumber)';
}

/// 一门课程的单个成绩分项（如平时/期末/实验/补考/总评）。
final class GradeComponent {
  final String name; // 分项名称（如 "课堂活动"、"期末"、"补考"、"总评"）
  final String weight; // 占比（如 "30%"，无占比时为空串）
  final String score; // 分项成绩原文（未录入时为空串）

  const GradeComponent({
    required this.name,
    this.weight = '',
    required this.score,
  });

  Map<String, dynamic> toJson() => <String, dynamic>{
        'name': name,
        'weight': weight,
        'score': score,
      };

  factory GradeComponent.fromJson(Map<String, dynamic> json) => GradeComponent(
        name: (json['name'] as String?) ?? '',
        weight: (json['weight'] as String?) ?? '',
        score: (json['score'] as String?) ?? '',
      );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is GradeComponent &&
          runtimeType == other.runtimeType &&
          name == other.name &&
          weight == other.weight &&
          score == other.score;

  @override
  int get hashCode => Object.hash(name, weight, score);

  @override
  String toString() => weight.isEmpty
      ? 'GradeComponent($name: $score)'
      : 'GradeComponent($name($weight): $score)';
}

bool _gradeComponentListEquals(
  List<GradeComponent>? a,
  List<GradeComponent>? b,
) {
  if (identical(a, b)) return true;
  if (a == null || b == null || a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// 一门课程成绩（来自教务 cjcx/cjcx_cxDgXscj.html）。
final class GradeItem {
  final String courseName; // 课程名称 (kcmc)
  final String courseCode; // 课程代码 (kch)
  final double credit; // 学分 (xf)
  final double? gradePoint; // 官方绩点 (jd)
  final String rawScore; // 原始分 (cj)
  final double? numericScore; // 百分制折算值 (bfzcj)
  final String courseNature; // 课程性质 (kcxzmc)
  final String courseCategory; // 课程类别 (kclbmc)
  final String examNature; // 考试性质 (ksxz)
  final String? termId; // 学期标识 (如 "2024-2025-1")
  final String classSectionId; // 教学班 ID (jxb_id)
  final String studentInternalId; // 教务内部学号 ID (xh_id)

  /// 成绩分项明细：`null` 表示未拉取；空列表表示已拉取且教务无分项。
  final List<GradeComponent>? components;

  const GradeItem({
    required this.courseName,
    this.courseCode = '',
    required this.credit,
    this.gradePoint,
    required this.rawScore,
    this.numericScore,
    this.courseNature = '',
    this.courseCategory = '',
    this.examNature = '',
    this.termId,
    this.classSectionId = '',
    this.studentInternalId = '',
    this.components,
  });

  /// 用于主成绩与批量分项对齐的稳定键（无 `classSectionId` 时返回空串）。
  String get breakdownKey => buildBreakdownKey(termId, classSectionId);

  static String buildBreakdownKey(String? termId, String classSectionId) {
    final jxb = classSectionId.trim();
    if (jxb.isEmpty) return '';
    return '${termId ?? ''}|$jxb';
  }

  GradeItem copyWith({
    String? termId,
    List<GradeComponent>? components,
    bool clearComponents = false,
  }) =>
      GradeItem(
        courseName: courseName,
        courseCode: courseCode,
        credit: credit,
        gradePoint: gradePoint,
        rawScore: rawScore,
        numericScore: numericScore,
        courseNature: courseNature,
        courseCategory: courseCategory,
        examNature: examNature,
        termId: termId ?? this.termId,
        classSectionId: classSectionId,
        studentInternalId: studentInternalId,
        components: clearComponents ? null : (components ?? this.components),
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'courseName': courseName,
        'courseCode': courseCode,
        'credit': credit,
        'gradePoint': gradePoint,
        'rawScore': rawScore,
        'numericScore': numericScore,
        'courseNature': courseNature,
        'courseCategory': courseCategory,
        'examNature': examNature,
        if (termId != null) 'termId': termId,
        if (classSectionId.isNotEmpty) 'classSectionId': classSectionId,
        if (studentInternalId.isNotEmpty)
          'studentInternalId': studentInternalId,
        if (components != null)
          'components': components!.map((c) => c.toJson()).toList(),
      };

  factory GradeItem.fromJson(Map<String, dynamic> json) {
    final rawComponents = json['components'];
    List<GradeComponent>? parsedComponents;
    if (rawComponents is List) {
      parsedComponents = List<GradeComponent>.unmodifiable(<GradeComponent>[
        for (final raw in rawComponents)
          if (raw is Map<String, dynamic>) GradeComponent.fromJson(raw),
      ]);
    }
    return GradeItem(
      courseName: (json['courseName'] as String?) ?? '',
      courseCode: (json['courseCode'] as String?) ?? '',
      credit: (json['credit'] as num?)?.toDouble() ?? 0.0,
      gradePoint: (json['gradePoint'] as num?)?.toDouble(),
      rawScore: (json['rawScore'] as String?) ?? '',
      numericScore: (json['numericScore'] as num?)?.toDouble(),
      courseNature: (json['courseNature'] as String?) ?? '',
      courseCategory: (json['courseCategory'] as String?) ?? '',
      examNature: (json['examNature'] as String?) ?? '',
      termId: json['termId'] as String?,
      classSectionId: (json['classSectionId'] as String?) ?? '',
      studentInternalId: (json['studentInternalId'] as String?) ?? '',
      components: parsedComponents,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is GradeItem &&
          runtimeType == other.runtimeType &&
          courseName == other.courseName &&
          courseCode == other.courseCode &&
          credit == other.credit &&
          gradePoint == other.gradePoint &&
          rawScore == other.rawScore &&
          numericScore == other.numericScore &&
          courseNature == other.courseNature &&
          courseCategory == other.courseCategory &&
          examNature == other.examNature &&
          termId == other.termId &&
          classSectionId == other.classSectionId &&
          studentInternalId == other.studentInternalId &&
          _gradeComponentListEquals(components, other.components);

  @override
  int get hashCode => Object.hash(
        courseName,
        courseCode,
        credit,
        gradePoint,
        rawScore,
        numericScore,
        courseNature,
        courseCategory,
        examNature,
        termId,
        classSectionId,
        studentInternalId,
        components == null ? null : Object.hashAll(components!),
      );

  @override
  String toString() =>
      'GradeItem($courseName, credit: $credit, jd: $gradePoint, score: $rawScore)';
}

// ---------------------------------------------------------------------------
// 学校配置
// ---------------------------------------------------------------------------

enum SchoolProtocol { http, https }

final class SchoolAddress {
  final SchoolProtocol protocol;

  /// 形如 `jw.example.edu.cn` 或 `jw.example.edu.cn:8080`。
  final String domain;

  /// 应用根路径，形如 `/jwglxt`；没有则传空串。
  final String basePath;

  const SchoolAddress({
    required this.protocol,
    required this.domain,
    required this.basePath,
  });
}

/// 新正方端点与 gnmkdm 默认值，取自原项目 `SchoolConfig.java`。
final class ZfEndpoints {
  final String loginPagePath;
  final String publicKeyPath;
  final String captchaPath;
  final String studentInfoPath;
  final String schedulePath;
  final String? scheduleQueryPath;
  final String scheduleGnmkdm;
  final bool personal;
  final String gradesPath;
  final String gradeGnmkdm;
  final String gradeBreakdownBatchPath;
  final String gradeBreakdownBatchGnmkdm;
  final String gradeDetailPath;
  final String examsPath;
  final String examGnmkdm;

  const ZfEndpoints({
    this.loginPagePath = '/xtgl/login_slogin.html',
    this.publicKeyPath = '/xtgl/login_getPublicKey.html',
    this.captchaPath = '/kaptcha',
    this.studentInfoPath = '/xtgl/index_cxYhxxIndex.html',
    this.schedulePath = '/kbcx/xskbcx_cxXsKb.html',
    this.scheduleQueryPath,
    this.scheduleGnmkdm = 'N253508',
    this.personal = false,
    this.gradesPath = '/cjcx/cjcx_cxDgXscj.html',
    this.gradeGnmkdm = 'N305005',
    this.gradeBreakdownBatchPath = '/cjcx/cjcx_cxXsKccjList.html',
    this.gradeBreakdownBatchGnmkdm = 'N305007',
    this.gradeDetailPath = '/cjcx/cjcx_cxCjxqGjh.html',
    this.examsPath = '/kwgl/kscx_cxXsksxxIndex.html',
    this.examGnmkdm = 'N358105',
  });

  ZfEndpoints copyWith({
    String? loginPagePath,
    String? publicKeyPath,
    String? captchaPath,
    String? studentInfoPath,
    String? schedulePath,
    String? scheduleQueryPath,
    String? scheduleGnmkdm,
    bool? personal,
    String? gradesPath,
    String? gradeGnmkdm,
    String? gradeBreakdownBatchPath,
    String? gradeBreakdownBatchGnmkdm,
    String? gradeDetailPath,
    String? examsPath,
    String? examGnmkdm,
  }) {
    return ZfEndpoints(
      loginPagePath: loginPagePath ?? this.loginPagePath,
      publicKeyPath: publicKeyPath ?? this.publicKeyPath,
      captchaPath: captchaPath ?? this.captchaPath,
      studentInfoPath: studentInfoPath ?? this.studentInfoPath,
      schedulePath: schedulePath ?? this.schedulePath,
      scheduleQueryPath: scheduleQueryPath ?? this.scheduleQueryPath,
      scheduleGnmkdm: scheduleGnmkdm ?? this.scheduleGnmkdm,
      personal: personal ?? this.personal,
      gradesPath: gradesPath ?? this.gradesPath,
      gradeGnmkdm: gradeGnmkdm ?? this.gradeGnmkdm,
      gradeBreakdownBatchPath:
          gradeBreakdownBatchPath ?? this.gradeBreakdownBatchPath,
      gradeBreakdownBatchGnmkdm:
          gradeBreakdownBatchGnmkdm ?? this.gradeBreakdownBatchGnmkdm,
      gradeDetailPath: gradeDetailPath ?? this.gradeDetailPath,
      examsPath: examsPath ?? this.examsPath,
      examGnmkdm: examGnmkdm ?? this.examGnmkdm,
    );
  }
}

/// 青岛科技大学等使用个人课表（N2151）的端点预设。
const ZfEndpoints qustZfEndpoints = ZfEndpoints(
  schedulePath: '/kbcx/xskbcx_cxXskbcxIndex.html',
  scheduleQueryPath: '/kbcx/xskbcx_cxXsgrkb.html',
  scheduleGnmkdm: 'N2151',
  personal: true,
);

enum RequestPurpose { auth, query }

final class RequestLog {
  final String method;
  final String url;
  final int status;
  final RequestPurpose purpose;

  /// 这条响应**看起来**哪里不对；null = 正常。
  ///
  /// 关键：HTTP 200 也可能是坏响应 —— 网关的错误页、运维挂的"系统维护"
  /// 页面都能带着 200 回来。只看 [status] 会给它们打绿勾，于是调试页显示
  /// "请求正常"，右上角却说"页面结构不一致"，两边互相打脸、没法定位。
  /// 这里的值在**收到响应时**就算好，和状态码一起展示。
  final String? issue;

  /// 请求完成时间戳（Unix 毫秒）。
  final int? timestampMs;

  /// 单跳网络耗时（毫秒）。
  final int? durationMs;

  /// 3xx 重定向解析后的绝对目标 URL。
  final String? redirectTo;

  /// 响应 Content-Type（去掉 charset 等参数）。
  final String? contentType;

  /// 响应体字节数。
  final int? responseBytes;

  /// 脱敏后的响应正文前段摘要（仅文本/JSON/HTML，不含密码或凭证）。
  final String? bodyPreview;

  /// 抛出 [AcademicError] 时的错误码 wire 值。
  final String? errorCode;

  /// 异常简述（如超时或网络错误详情）。
  final String? errorMessage;

  const RequestLog({
    required this.method,
    required this.url,
    required this.status,
    required this.purpose,
    this.issue,
    this.timestampMs,
    this.durationMs,
    this.redirectTo,
    this.contentType,
    this.responseBytes,
    this.bodyPreview,
    this.errorCode,
    this.errorMessage,
  });
}

/// 建立一个新正方客户端所需的全部外部事实。只填 [baseUrl] 也能用。
final class ZfClientConfig {
  /// 教务系统地址，可带路径。例：`https://jw.example.edu.cn/jwglxt`。
  final String baseUrl;
  final SchoolAddress? address;
  final List<String>? allowedHosts;
  final String? pageCharset;
  final String? userAgent;
  final String? casLoginUrl;
  final String? casServiceUrl;
  final ZfEndpoints? endpoints;

  /// 已保存的 Cookie 快照，用于免登录恢复会话。
  final CookieStoreSnapshot? cookies;
  final int? requestTimeoutMs;
  final int? maxRedirects;
  final int? maxBodyBytes;
  final Map<String, int>? paceHosts;
  final void Function(RequestLog info)? onRequest;

  /// 调试钩子：登录流程的关键中间产物，不含密码明文与 Cookie 值。
  final void Function(String event, Map<String, Object?> data)? onDebug;

  /// 注入 HTTP 传输层（默认 dart:io 实现见 `zf_academic_io.dart` 的
  /// [vmZhengfangClient]；测试可注入假传输）。为 null 时抛 UnsupportedError。
  final ZfHttpTransport? transport;

  /// 传输层的销毁回调（例如 `DartIoTransport.close`），由 `ZhengfangClient.close()` 调用。
  final void Function()? onDispose;

  const ZfClientConfig({
    required this.baseUrl,
    this.address,
    this.allowedHosts,
    this.pageCharset,
    this.userAgent,
    this.casLoginUrl,
    this.casServiceUrl,
    this.endpoints,
    this.cookies,
    this.requestTimeoutMs,
    this.maxRedirects,
    this.maxBodyBytes,
    this.paceHosts,
    this.onRequest,
    this.onDebug,
    this.transport,
    this.onDispose,
  });
}

// ---------------------------------------------------------------------------
// HTTP 传输层契约（实现见 dart_io_transport.dart；测试可注入假实现）
// ---------------------------------------------------------------------------

/// 一次原始传输的输入。
final class RawHttpRequest {
  final String method;
  final Uri url;
  final Map<String, String> headers;

  /// 已编码的表单体；GET 为 null。
  final String? body;

  const RawHttpRequest({
    required this.method,
    required this.url,
    required this.headers,
    this.body,
  });
}

/// 一次原始传输的输出。`headers` 是小写键，**保留多值**（set-cookie 必须逐条）。
final class RawHttpResponse {
  final int status;

  /// 最终地址（重定向链上的最后一跳由调用方自行跟踪）。
  final String url;
  final Uint8List bytes;
  final Map<String, List<String>> headers;

  const RawHttpResponse({
    required this.status,
    required this.url,
    required this.bytes,
    required this.headers,
  });
}

/// 传输层函数类型。默认实现 `DartIoTransport`；测试可注入假实现。
typedef ZfHttpTransport = Future<RawHttpResponse> Function(
    RawHttpRequest request);

/// `probe()` 的返回：**不提交任何凭据**，只回答"这个地址是不是新正方、
/// 登录页要什么、是否走统一认证"。
final class ZfProbeReport {
  final String baseUrl;
  final String loginPageUrl;
  final bool reachable;
  final int? httpStatus;
  final bool looksLikeZhengfang;
  final bool requiresCas;
  final String? casLoginUrl;
  final bool captchaRequired;
  final bool passwordEncryption;
  final bool hasCookies;
  final List<String> notes;

  const ZfProbeReport({
    required this.baseUrl,
    required this.loginPageUrl,
    required this.reachable,
    this.httpStatus,
    required this.looksLikeZhengfang,
    required this.requiresCas,
    this.casLoginUrl,
    required this.captchaRequired,
    required this.passwordEncryption,
    required this.hasCookies,
    required this.notes,
  });
}

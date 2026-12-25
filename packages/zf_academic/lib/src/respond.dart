/// 教务响应分类。
///
/// 核心约定：**错误不能被当成空数据**。查询失败必须抛出对应状态码，
/// 否则上层会把"没读到"记成"这门课没有"，进而覆盖有效缓存。
library;

import 'dart:convert';

import 'errors.dart';
import 'html.dart' show isLoginPage, stripTags;
import 'util.dart' show str;

final RegExp _titleRe = RegExp(
  r'<title[^>]*>([\s\S]*?)</title>',
  caseSensitive: false,
);
final RegExp _tomcatStatusRe = RegExp(r'\bhttp status\s+([45]\d{2})\b');
final RegExp _stdHttpErrorRe = RegExp(
  r'\b([45]\d{2})\s+(?:bad request|not found|method not allowed|request time-?out|gone|too many requests|internal server error|bad gateway|service (?:temporarily )?unavailable|gateway time-?out)\b',
);
final RegExp _embeddedCodeRe = RegExp(r'\b([45]\d{2})\b');
final RegExp _errorBlockRe = RegExp(
  r'<[^>]*class="[^"]*error_text0?[^"]*"[^>]*>([\s\S]*?)</[a-zA-Z]+>',
  caseSensitive: false,
);
final RegExp _alertRe = RegExp(r"""alert\s*\(\s*['"]([^'"\r\n]+)['"]\s*\)""");
final RegExp _verifyCodeRe = RegExp('verifyCode', caseSensitive: false);
final RegExp _quoteEdgeRe = RegExp(r'^"|"$');
final RegExp _trailingPunctRe = RegExp(r'[!！。]+$');
final RegExp _queryErrorClassRe = RegExp(
  r'class="(?:error_v5|error_con|error_text)"',
);

String _cleanJsonInput(String text) {
  final trimmed = text.trim();
  if (trimmed.isNotEmpty && trimmed.codeUnitAt(0) == 0xFEFF) {
    return trimmed.substring(1).trimLeft();
  }
  return trimmed;
}

/// 尝试将响应体一次解码为 JSON（仅当首字符像 JSON 结构时调用 `jsonDecode`）。
///
/// 返回 `(ok: true, value: ...)` 表示有效 JSON（含 `null`）；`ok: false` 表示非 JSON 文本。
({bool ok, Object? value}) tryDecodeJsonBody(String text) {
  final cleaned = _cleanJsonInput(text);
  if (cleaned.isEmpty) return (ok: false, value: null);
  final first = cleaned.codeUnitAt(0);
  // `{` (123), `[` (91), `n` (110 -> null)
  if (first != 123 && first != 91 && cleaned != 'null') {
    return (ok: false, value: null);
  }
  try {
    return (ok: true, value: jsonDecode(cleaned));
  } catch (_) {
    return (ok: false, value: null);
  }
}

/// 从已解码的 JSON 对象中提取常见人话错误字段，避免重复 `jsonDecode`。
String jsonMessageFromDecoded(Object? decoded) {
  final object = _asObject(decoded);
  if (object == null) return '';
  for (final key in const ['message', 'msg', 'msgContent', 'error']) {
    final value = str(object[key]);
    if (value.isNotEmpty && value != 'null') {
      return value.length > 180 ? value.substring(0, 180) : value;
    }
  }
  return '';
}

Object? _tryParseJson(String text) {
  final res = tryDecodeJsonBody(text);
  return res.ok ? res.value : null;
}

Map<String, dynamic>? _asObject(Object? value) =>
    value is Map<String, dynamic> ? value : null;

/// 从 HTML 源码中提取 <title> 标签内的文本。
String? extractHtmlTitle(String html) {
  if (html.isEmpty) return null;
  final match = _titleRe.firstMatch(html);
  if (match == null) return null;
  final raw = stripTags(match.group(1) ?? '').trim();
  return raw.isEmpty ? null : raw;
}

/// HTTP 响应的健康状态分类。
enum ResponseKind {
  /// 正常业务响应（包括正常的 HTML 页面或 JSON 数据）。
  ok,

  /// 服务端异常（非 2xx 错误页、系统维护、Tomcat/ZFSOFT-SERVER/Nginx 报错）。
  serverError,

  /// 访问策略拦截 / 403（外网访问受限、防火墙或深信服网关策略拦截）。
  accessForbidden,
}

/// 统一响应诊断结果（保留深挖能力，附带诊断原因与状态码）。
final class ResponseDiagnosis {
  final ResponseKind kind;

  /// 提取到的页面标题或错误特征描述，直接供 RequestLog 和调试回溯。
  final String? detail;

  /// 识别到的 HTTP 状态码（优先真实状态码，若网关包成 200 则从错误页提取）。
  final int? httpStatus;

  const ResponseDiagnosis(this.kind, [this.detail, this.httpStatus]);

  bool get isOk => kind == ResponseKind.ok;
  bool get isServerError => kind == ResponseKind.serverError;
  bool get isAccessForbidden => kind == ResponseKind.accessForbidden;

  @override
  String toString() => 'ResponseDiagnosis($kind'
      '${httpStatus != null ? ', status: $httpStatus' : ''}'
      '${detail != null ? ', detail: $detail' : ''})';
}

/// 判定正文与标题是否明确属于服务端故障（500/502/维护/系统崩溃）。
bool _isDefiniteServerError(String lowerBody, String? lowerTitle) {
  if (lowerTitle != null) {
    // 排除明确带 403 的拦截标题（如"访问出错-403"）
    if (!lowerTitle.contains('403')) {
      if (lowerTitle == '访问出错' ||
          lowerTitle.contains('server error') ||
          lowerTitle.contains('bad gateway') ||
          lowerTitle.contains('gateway timeout') ||
          lowerTitle.contains('gateway time-out') ||
          lowerTitle.contains('service temporarily unavailable') ||
          lowerTitle.contains('系统维护') ||
          lowerTitle.contains('系统繁忙') ||
          lowerTitle.contains('服务器错误')) {
        return true;
      }
    }
  }

  const markers = <String>[
    'internal server error',
    'bad gateway',
    'gateway time-out',
    'gateway timeout',
    'service temporarily unavailable',
    'whitelabel error page',
    'application error',
    '<center>nginx',
    '系统维护',
    '系统繁忙',
    '服务器错误',
    '服务暂时不可用',
    '服务暂不可用',
    '数据库连接异常',
  ];
  for (final marker in markers) {
    if (lowerBody.contains(marker)) return true;
  }
  return false;
}

/// 判定正文与标题是否明确属于访问策略拦截（校园网防火墙 / 403 拦截）。
bool _isDefiniteAccessForbidden(String lowerBody, String? lowerTitle) {
  if (lowerTitle != null) {
    if (lowerTitle.contains('访问出错-403') ||
        lowerTitle.contains('403 forbidden') ||
        lowerTitle.contains('access denied') ||
        lowerTitle.contains('request forbidden')) {
      return true;
    }
  }

  // 高置信度的校园网/网关拦截特征（已移除宽泛模糊词：'访问出错' 与单独的 '访问策略'）
  const markers = <String>[
    '访问出错-403',
    '访问策略禁止',
    '禁止您访问',
    '仅限校园网',
    '仅限校内',
    '校园网内访问',
    '非校园网网段',
    '403 forbidden',
    'access denied',
    'request forbidden',
  ];
  for (final marker in markers) {
    if (lowerBody.contains(marker)) return true;
  }

  // 复合特征：包含 403 并且明确提示受限/禁止/未授权
  if (lowerBody.contains('403') &&
      (lowerBody.contains('禁止访问') ||
          lowerBody.contains('拒绝访问') ||
          lowerBody.contains('访问策略') ||
          lowerBody.contains('策略限制') ||
          lowerBody.contains('错误代码'))) {
    return true;
  }

  return false;
}

/// 从通用 HTTP 错误页模板（Tomcat / ZFSOFT-SERVER / Nginx / Apache）中提取内嵌状态码。
///
/// 排除 `401`（由登录态逻辑处理）与 `403`（由访问策略拦截逻辑处理）。
int? _extractEmbeddedHttpErrorStatus(String lowerBody, String? lowerTitle) {
  int? parseCode(String? raw) {
    final code = int.tryParse(raw ?? '');
    if (code == null || code < 400 || code > 599) return null;
    if (code == 401 || code == 403) return null;
    return code;
  }

  // Tomcat / ZFSOFT-SERVER 通用错误模板：HTTP Status 400/404/405/500/503 ...
  if (lowerTitle != null) {
    final code = parseCode(_tomcatStatusRe.firstMatch(lowerTitle)?.group(1));
    if (code != null) return code;
  }
  final bodyTomcatCode =
      parseCode(_tomcatStatusRe.firstMatch(lowerBody)?.group(1));
  if (bodyTomcatCode != null) return bodyTomcatCode;

  // Nginx / Apache / 标准 HTTP 错误标题：404 Not Found / 502 Bad Gateway / 400 Bad Request ...
  if (lowerTitle != null) {
    final code = parseCode(_stdHttpErrorRe.firstMatch(lowerTitle)?.group(1));
    if (code != null) return code;
  }
  final bodyStdCode =
      parseCode(_stdHttpErrorRe.firstMatch(lowerBody)?.group(1));
  if (bodyStdCode != null) return bodyStdCode;

  // Tomcat 9/10 中文/英文 404 状态报告正文兜底
  if (lowerBody.contains('源服务器未能找到目标资源的表示') ||
      lowerBody.contains(
          'the origin server did not find a current representation for the target resource')) {
    return 404;
  }

  // Tomcat / ZFSOFT-SERVER Status Report 泛化匹配
  if ((lowerBody.contains('zfsoft-server') ||
          lowerBody.contains('apache tomcat')) &&
      lowerBody.contains('status report')) {
    final code = parseCode(_embeddedCodeRe.firstMatch(lowerBody)?.group(1));
    if (code != null) return code;
  }

  return null;
}

/// 统一诊断 HTTP 响应的健康状态。
///
/// 具备严格的优先级保证：
/// 1. 显式 HTTP 5xx 状态码优先判定为服务端故障；
/// 2. HTML 语义结构中优先判定服务端故障（解决"正方 500 页面标题也是访问出错"的误判根因）；
/// 3. 基于高置信度指纹判定访问策略拦截（403 校园网限制）；
/// 4. 其余非 2xx（除 401/403）及通用 HTTP 错误页模板（Tomcat/ZFSOFT-SERVER/Nginx 4xx/5xx）统一归入服务端异常并保留真实状态码；
/// 5. 诊断详情 [ResponseDiagnosis.detail] 携带关键标题或特征，供 [RequestLog] 与异常溯源。
ResponseDiagnosis inspectResponse({
  required int statusCode,
  required String body,
  bool isAuth = false,
}) {
  if (statusCode >= 500) {
    return ResponseDiagnosis(
      ResponseKind.serverError,
      'HTTP $statusCode 服务端异常',
      statusCode,
    );
  }

  final trimmed = body.trim();
  if (trimmed.isEmpty) {
    if (statusCode == 403 && isAuth) {
      return const ResponseDiagnosis(
        ResponseKind.accessForbidden,
        'HTTP 403',
        403,
      );
    }
    if (statusCode >= 400 && statusCode != 401 && statusCode != 403) {
      return ResponseDiagnosis(
        ResponseKind.serverError,
        'HTTP $statusCode 服务端异常',
        statusCode,
      );
    }
    return const ResponseDiagnosis(ResponseKind.ok);
  }

  final title = extractHtmlTitle(trimmed);
  final lowerTitle = title?.toLowerCase();
  final lowerBody = trimmed.toLowerCase();
  final embeddedStatus = _extractEmbeddedHttpErrorStatus(lowerBody, lowerTitle);

  // 优先判定服务端故障（正方 500、Nginx 502/504、运维维护等）
  if (_isDefiniteServerError(lowerBody, lowerTitle)) {
    final code = statusCode >= 400 ? statusCode : embeddedStatus;
    return ResponseDiagnosis(
      ResponseKind.serverError,
      title != null ? '返回错误页（$title）' : '返回错误页',
      code,
    );
  }

  // 判定策略拦截（深信服/防火墙阻断、校园网限制）
  if (_isDefiniteAccessForbidden(lowerBody, lowerTitle) ||
      (statusCode == 403 && isAuth)) {
    return ResponseDiagnosis(
      ResponseKind.accessForbidden,
      title != null ? '访问被拦截（403）[标题: $title]' : '访问被拦截（403）',
      403,
    );
  }

  // 泛化兜底：非 2xx（除 401/403）或通用 HTTP 错误页模板（Tomcat/ZFSOFT-SERVER/Nginx 4xx/5xx）
  if ((statusCode >= 400 && statusCode != 401 && statusCode != 403) ||
      embeddedStatus != null) {
    final code = statusCode >= 400 ? statusCode : embeddedStatus;
    return ResponseDiagnosis(
      ResponseKind.serverError,
      title != null ? '返回错误页（$title）' : 'HTTP $code 服务端异常',
      code,
    );
  }

  return const ResponseDiagnosis(ResponseKind.ok);
}

/// 若 [diagnosis] 表示服务端异常或 403 访问拦截，立即抛出对应 [AcademicError]。
void throwIfResponseAbnormal(
  ResponseDiagnosis diagnosis, {
  required int statusCode,
  required String serverErrorMessage,
}) {
  if (diagnosis.isServerError) {
    throw AcademicError(
      ErrorCode.serverError,
      serverErrorMessage,
      httpStatus:
          diagnosis.httpStatus ?? (statusCode >= 400 ? statusCode : null),
      cause: diagnosis.detail,
    );
  }
  if (diagnosis.isAccessForbidden) {
    throw AcademicError(
      ErrorCode.accessForbidden,
      '访问被拒绝（403）：访问策略禁止外网访问，请连接校园网后重试',
      httpStatus: 403,
      cause: diagnosis.detail,
    );
  }
}

/// 这段响应像不像"后端挂了"的页面（而不是正常的教务页）。
///
/// 典型来源：网关/Nginx 的 502/504 页、Spring 的 Whitelabel 错误页、
/// 学校运维挂的"系统维护中"页、正方系统报错页，以及 Tomcat/ZFSOFT-SERVER 的 4xx/5xx 状态报告页。
/// 它们有时会被代理包装成 **HTTP 200**。
bool looksLikeServerError(String body) {
  if (body.isEmpty) return false;
  final title = extractHtmlTitle(body);
  final lowerBody = body.toLowerCase();
  final lowerTitle = title?.toLowerCase();
  return _isDefiniteServerError(lowerBody, lowerTitle) ||
      _extractEmbeddedHttpErrorStatus(lowerBody, lowerTitle) != null;
}

/// 响应正文是否像防火墙 / 网关策略拦截页（如外网被校园网网关拦截时的「访问出错-403」页）。
///
/// 典型来源：深信服 / 校园网防火墙对非校园网 IP 返回的拦截页，标题为「访问出错-403」，
/// 正文提示「访问策略禁止您访问该网站」及「错误代码：403」。与 [looksLikeServerError]
/// 区分开：此类错误并非教务服务器崩溃，而是学校限制了外网直连。
bool looksLikeAccessForbidden(String body) {
  if (body.isEmpty) return false;
  final title = extractHtmlTitle(body);
  return _isDefiniteAccessForbidden(body.toLowerCase(), title?.toLowerCase());
}

/// 从 JSON 字段、`alert()` 或可见文本里取一句人话错误信息（截断 180 字，与原实现一致）。
String messageOf(String body, {Object? decodedJson}) {
  // 新正方的错误页会把原因写在 .error_text / .error_text0 里，优先取它。
  if (body.contains('error_text')) {
    final errorBlocks = _errorBlockRe
        .allMatches(body)
        .map((match) => stripTags(match.group(1) ?? ''))
        .where((text) => text.isNotEmpty)
        .toList();
    if (errorBlocks.isNotEmpty) {
      final joined = errorBlocks.join('；');
      return joined.length > 180 ? joined.substring(0, 180) : joined;
    }
  }

  final object = _asObject(decodedJson ?? _tryParseJson(body));
  if (object != null) {
    final msg = jsonMessageFromDecoded(object);
    if (msg.isNotEmpty) return msg;
  }
  final alerts =
      _alertRe.allMatches(body).map((match) => match.group(1) ?? '').join(' ');
  if (alerts.isNotEmpty) {
    return alerts.length > 180 ? alerts.substring(0, 180) : alerts;
  }
  final text = stripTags(body);
  return text.length > 180 ? text.substring(0, 180) : text;
}

bool hasSuccess(String body, {Object? decodedJson}) {
  final object = _asObject(decodedJson ?? _tryParseJson(body));
  if (object == null) return false;
  if (object.containsKey('success')) return object['success'] == true;
  final flag = str(object['flag']);
  if (flag == '1') return true;
  final code = str(object['code']);
  return code == '0';
}

/// 把响应归到一个状态码。顺序与原实现一致，因为学校的不同失败形态会同时命中多个关键词，
/// 先判定的才是"更具体的原因"。
ErrorCode statusOf(String body, {int httpStatus = 200, Object? decodedJson}) {
  if (httpStatus == 401) return ErrorCode.sessionExpired;
  if (httpStatus == 403) return ErrorCode.accessForbidden;
  if (httpStatus == 429) return ErrorCode.networkRetryable;
  if (httpStatus >= 500) return ErrorCode.resultUnknown;
  final parsedJson = decodedJson ?? _tryParseJson(body);
  if (parsedJson == null && isLoginPage(body)) return ErrorCode.sessionExpired;
  final lower = body.toLowerCase();
  if (const ['请先登录', '登录超时', '会话失效', 'notlogin'].any(lower.contains)) {
    return ErrorCode.sessionExpired;
  }
  final detail = messageOf(body, decodedJson: parsedJson);
  if (const ['密码错误', '用户名或密码', '账号或密码'].any(detail.contains)) {
    return ErrorCode.invalidCredentials;
  }
  if (detail.contains('验证码') || _verifyCodeRe.hasMatch(detail)) {
    return ErrorCode.webLoginRequired;
  }
  if (detail.contains('评价') ||
      detail.contains('评教') ||
      lower.contains('教学质量评价') ||
      lower.contains('请先评教')) {
    return ErrorCode.notEvaluated;
  }
  final conflictId = _asObject(parsedJson)?['yxjx0404id'];
  if (detail.contains('冲突') ||
      (conflictId != null && str(conflictId) != 'null')) {
    return ErrorCode.conflict;
  }
  if (const ['学分上限', '超过学分', '超出学分', '学分限制'].any(detail.contains)) {
    return ErrorCode.creditLimit;
  }
  if (const [
    '未开始',
    '未开放',
    '已结束',
    '选课时间已过',
    '不在选课时间',
    '当前不属于选课阶段',
    '只可退课',
  ].any(detail.contains)) {
    return ErrorCode.notOpen;
  }
  if (const ['已选该', '已经选', '重复选课'].any(detail.contains)) {
    return ErrorCode.alreadySelected;
  }
  if (const ['已满', '无余量', '名额不足', '容量不足'].any(detail.contains)) {
    return ErrorCode.noCapacity;
  }
  if (httpStatus < 200 || httpStatus >= 300) return ErrorCode.validationFailed;
  return hasSuccess(body, decodedJson: parsedJson)
      ? ErrorCode.success
      : ErrorCode.validationFailed;
}

/// 新正方课表/查询页用一句裸文案表示"这个账号没有该功能权限"。
bool isPermissionDenied(String body) {
  final text =
      body.trim().replaceAll(_quoteEdgeRe, '').replaceAll(_trailingPunctRe, '');
  return text == '没有访问权限' || text == '无访问权限';
}

/// 从 JSON 响应里取出列表，顺序与 plugin-sdk-v3 的 `list()` 一致：
/// 先尝试 JSON 解码（成功时跳过对整份 JSON 的 HTML 登录页扫描），
/// 解码失败再回退 HTML 登录页与错误页诊断。
List<Map<String, dynamic>> listRows(
  String body,
  List<String> keys, {
  int statusCode = 200,
  ({bool ok, Object? value})? predecoded,
}) {
  final text = _cleanJsonInput(body);
  final decoded = predecoded ?? tryDecodeJsonBody(text);
  if (!decoded.ok) {
    if (isLoginPage(text)) {
      throw AcademicError(ErrorCode.sessionExpired, '登录已失效，请重新登录');
    }
    // 不是有效 JSON，结构化诊断是否是服务端错误页、403 防火墙拦截或 404 未找到页
    final diagnosis = inspectResponse(statusCode: statusCode, body: text);
    throwIfResponseAbnormal(
      diagnosis,
      statusCode: statusCode,
      serverErrorMessage: '教务返回了错误/维护页面，不是课表数据',
    );
    changed(
      '教务返回了无法识别的列表，请重新进入页面',
      statusCode >= 400 ? statusCode : null,
    );
  }
  return _extractListRowsFromDecoded(
    decoded.value,
    keys,
    statusCode: statusCode,
    rawBody: text,
  );
}

List<Map<String, dynamic>> _extractListRowsFromDecoded(
  Object? root,
  List<String> keys, {
  required int statusCode,
  required String rawBody,
}) {
  if (root == null) {
    if (statusCode >= 400) {
      final diagnosis = inspectResponse(statusCode: statusCode, body: rawBody);
      throwIfResponseAbnormal(
        diagnosis,
        statusCode: statusCode,
        serverErrorMessage: '教务返回了错误/维护页面，不是课表数据',
      );
      if (statusCode == 401) {
        throw AcademicError(ErrorCode.sessionExpired, '登录已失效，请重新登录',
            httpStatus: 401);
      }
      if (statusCode == 403) {
        throw AcademicError(
          ErrorCode.accessForbidden,
          '访问被拒绝（403）：访问策略禁止外网访问，请连接校园网后重试',
          httpStatus: 403,
        );
      }
      changed('教务返回了无法识别的列表，请重新进入页面', statusCode);
    }
    return const <Map<String, dynamic>>[];
  }

  final object = _asObject(root);
  if (object != null) {
    final success = object['success'];
    final code = object['code'] == null ? null : str(object['code']);
    final flag = str(object['flag']);
    final rejected = success == false ||
        (code != null && !const ['0', '200'].contains(code)) ||
        const ['false', '0'].contains(flag);
    if (rejected) {
      final status = statusOf(
        rawBody,
        httpStatus: statusCode,
        decodedJson: root,
      );
      throw AcademicError(
        status == ErrorCode.success || status == ErrorCode.validationFailed
            ? ErrorCode.pageChanged
            : status,
        messageOf(rawBody, decodedJson: root),
        httpStatus: statusCode >= 400 ? statusCode : null,
      );
    }
  }

  final containers = root is List
      ? const <Map<String, dynamic>?>[]
      : <Map<String, dynamic>?>[
          object,
          _asObject(object?['data']),
          _asObject(object?['result']),
        ];
  final searchKeys = <String>[...keys, 'data', 'aaData', 'rows', 'list'];
  List<dynamic>? found;
  if (root is List) {
    found = root;
  } else {
    for (final container in containers) {
      if (container == null) continue;
      for (final key in searchKeys) {
        if (container.containsKey(key)) {
          final candidate = container[key];
          if (candidate == null) {
            found = const <dynamic>[];
            break;
          }
          if (candidate is List) {
            found = candidate;
            break;
          }
        }
      }
      if (found != null) break;
    }
  }

  if (found == null || found.any((row) => row is! Map)) {
    changed(
      '教务返回了无法识别的列表，请重新进入页面',
      statusCode >= 400 ? statusCode : null,
    );
  }
  return found.cast<Map<String, dynamic>>();
}

/// 从已解码 JSON 根对象安全提取可选列表字段（零重复 `jsonDecode`）。
List<Map<String, dynamic>> listRowsOrEmptyFromDecoded(
  Object? root,
  List<String> keys, {
  bool includeDefaultKeys = true,
}) {
  if (root == null) return const <Map<String, dynamic>>[];
  final object = _asObject(root);
  final containers = root is List
      ? const <Map<String, dynamic>?>[]
      : <Map<String, dynamic>?>[
          object,
          _asObject(object?['data']),
          _asObject(object?['result']),
        ];
  final searchKeys = includeDefaultKeys
      ? <String>[...keys, 'data', 'aaData', 'rows', 'list']
      : keys;
  for (final container in containers) {
    if (container == null) continue;
    for (final key in searchKeys) {
      final candidate = container[key];
      if (candidate is List && candidate.every((row) => row is Map)) {
        return candidate.cast<Map<String, dynamic>>();
      }
    }
  }
  return const <Map<String, dynamic>>[];
}

/// 安全地取一个**可选**列表字段：找不到 / 不是列表就返回空，不像 [listRows] 那样抛错。
///
/// 用于课表响应里可能不存在的附加列表（如备注 `sjkList`）——主列表（`kbList`）
/// 已经由 [listRows] 校验过登录态与响应结构，这里只需"有就取、没有就空"。
List<Map<String, dynamic>> listRowsOrEmpty(String body, List<String> keys) {
  final root = _tryParseJson(body);
  return listRowsOrEmptyFromDecoded(root, keys);
}

/// 读查询页前的统一校验，等价 `ZfResponses.requirePage`。
void requireQueryPage(String body, int httpStatus) {
  if (isLoginPage(body)) {
    throw AcademicError(ErrorCode.sessionExpired, '登录已失效，请重新登录');
  }
  final diagnosis = inspectResponse(statusCode: httpStatus, body: body);
  throwIfResponseAbnormal(
    diagnosis,
    statusCode: httpStatus,
    serverErrorMessage: '教务返回了错误/维护页面，无法正常读取页面',
  );
  if (httpStatus < 200 || httpStatus >= 300) {
    final ErrorCode status;
    if (httpStatus >= 500 || httpStatus == 429) {
      status = ErrorCode.networkRetryable;
    } else if (httpStatus == 401) {
      status = ErrorCode.sessionExpired;
    } else if (httpStatus == 403) {
      status = ErrorCode.accessForbidden;
    } else {
      status = ErrorCode.pageChanged;
    }
    throw AcademicError(status, '教务请求失败（HTTP $httpStatus），请稍后重试',
        httpStatus: httpStatus);
  }
  if (_queryErrorClassRe.hasMatch(body)) {
    final status = statusOf(body, httpStatus: httpStatus);
    throw AcademicError(
      status == ErrorCode.notOpen ? ErrorCode.notOpen : ErrorCode.pageChanged,
      messageOf(body),
      httpStatus: httpStatus >= 400 ? httpStatus : null,
    );
  }
}

# 正方协议子包技术契约 (docs/dev/subsystems/ZF_ACADEMIC.md)

> 覆盖纯 Dart 协议包 `packages/zf_academic/`（零 Flutter / `pointycastle` 依赖）。
## 1. `packages/zf_academic` 协议层

### 1.1 双入口、最小导出与 `ZfEndpoints` (`types.dart`)

- `package:zf_academic/zf_academic.dart`：100% 纯 Dart（无 `dart:io`/Flutter/`pointycastle`；`crypto.dart` 以 `Random.secure()` + `BigInt.modPow` 实现 PKCS#1 v1.5 RSA），仅经 8 个 `show` 子句收窄导出 **43 项公开符号**（禁暴露内部 HTML/RSA/HTTP 工具）；`example/secure_storage_flutter.dart` 对齐 `flutter_secure_storage` v11。
- `package:zf_academic/zf_academic_io.dart`：额外导出 `FileCookieStorage`（Windows 路径锁键归一化 + `load()` 封口 `_pendingSaves` 写合并屏障）、`DartIoTransport`（`maxConnectionsPerHost = 1` 单连接复用、连接/读写统一 `requestTimeoutMs`，超时 `abort()`，请求体 UTF-8 编码）、`vmZhengfangClient(ZfClientConfig, {DartIoTransport?})`。

| 字段 | 默认值 | `qustZfEndpoints` | 用途 |
| :--- | :--- | :--- | :--- |
| `loginPagePath` | `'/xtgl/login_slogin.html'` | 同默认 | 表单登录 GET/POST |
| `publicKeyPath` | `'/xtgl/login_getPublicKey.html'` | 同默认 | RSA 公钥 JSON (`modulus`, `exponent`) |
| `captchaPath` | `'/kaptcha'` | 同默认 | 验证码默认路径 |
| `studentInfoPath` | `'/xtgl/index_cxYhxxIndex.html'` | 同默认 | 学号/姓名 (`?gnmkdm=index`)，回退 `/xtgl/index_initMenu.html` |
| `schedulePath` | `'/kbcx/xskbcx_cxXsKb.html'` | **`'/kbcx/xskbcx_cxXskbcxIndex.html'`** | 课表页 HTML 与 Referer |
| `scheduleQueryPath` | `null`（回退 `schedulePath`） | **`'/kbcx/xskbcx_cxXsgrkb.html'`** | 课表 JSON POST |
| `scheduleGnmkdm` | `'N253508'` | **`'N2151'`** | 课表模块码 |
| `personal` | `false` | **`true`** | 为 `true` 时 POST 附加 `kzlx:'ck', xsdm:'', kclbdm:'', kclxdm:''` |
| `gradesPath` | `'/cjcx/cjcx_cxDgXscj.html'` | 同默认 | 成绩页/POST (`doType=query`) |
| `gradeGnmkdm` | `'N305005'` | 同默认 | 成绩模块码 |
| `gradeBreakdownBatchPath` | `'/cjcx/cjcx_cxXsKccjList.html'` | 同默认 | 学期批量成绩分项 JSON POST |
| `gradeBreakdownBatchGnmkdm` | `'N305007'` | 同默认 | 成绩明细模块码 |
| `gradeDetailPath` | `'/cjcx/cjcx_cxCjxqGjh.html'` | 同默认 | 单科成绩分项 HTML POST（含补考，复用 `N305005`） |
| `examsPath` | `'/kwgl/kscx_cxXsksxxIndex.html'` | 同默认 | 考试页/POST (`doType=query`) |
| `examGnmkdm` | `'N358105'` | 同默认 | 考试模块码 |

### 1.2 `ZhengfangClient` (`zhengfang_client.dart`)

1. **生命周期与取消保护**：`invalidate()` 清空 Cookie/身份/`_pending`/`_route`/`_lastTerms`/`_csrfTokenLogout` 及全部 `last*RawBody`/`last*Rows`（`login()` 入口复用 `invalidate()` 防切号串载荷）；`close()` 幂等置 `_closed = true`、调 `invalidate()` 并 `_http.close()`；`dispose() => close()`；公开入口及关键 `await` 后调 `assertActive()`，关闭后抛 `ErrorCode.cancelled`。
2. **表单登录 (`login` -> `_loginViaForm` -> `_submitFormLogin`)**：
   - 入口 `_cookies.invalidate()` 递增 `generation`；仅显式配置 `casLoginUrl` 时抛 `ErrorCode.unsupported`，**不在登录热路径主动探测 `/sso/zfiotlogin`**（`/sso/zfiotlogin` 探测仅归 `probe()` 以 `useCookies: false` 只读执行）；若登录页本身 302 跳转外域 CAS 则转抛 `ErrorCode.webLoginRequired`。
   - GET 登录页提 `input[type=hidden]`（先判缺 `csrftoken` 走 `_guardResponse` 否则 `PAGE_CHANGED`，再校验 `mmsfjm` 须唯一且为 `'0'`/`'1'`）、`csrfTokenLogout`。
   - `detectCaptcha` 扫 `RANDOMCODE`/`yzm`/`authcode`/`captcha`：命中存 `FormPendingLogin`（`_pendingTtlMs = 300000` 5m，绑 `generation`），拉图经 `sniffMimeType` 验 PNG/GIF/JPEG/BMP/WEBP 魔数返 `CaptchaState`。
   - `mmsfjm == '1'` 时每次针对新 `JSESSIONID` 实时 GET `publicKeyPath`（**禁跨登录缓存 RSA 公钥**），`zfFormEncryptPassword` 执行 `RSA/ECB/PKCS1Padding` + base64。
   - 先 POST `/xtgl/login_logoutAccount.html` (`csrfTokenLogout`，忽略异常)；POST `login_slogin.html?time=<ms>` 用 `postPairs` 发双同名 `('mm', mm)`（`#mm` + `#hidMm`）。
   - 仍为 `isLoginPage` 时 `_classifyLoginFailure` 区分 `invalidCredentials` / `captchaRequired`（`submitCaptcha` 错码自动 `refreshCaptcha()`）；非登录页遇 `accessForbidden` 立即抛出，其余一律以 `_readIdentity()` 作为会话生效真源（避免登录后 302 落点 404/维护页误杀已签发会话），身份未通过时再按 `postDiagnosis` 上报 `serverError` 或回退 `validationFailed`。
3. **三态会话 (`checkSession()`)**：返 `SessionState(status, studentId, studentName)`：`authenticated`（读到身份或已登录词）/ `expired`（无 Cookie、`SESSION_EXPIRED` 或 `isLoginPage`）/ `unknown`（非 2xx 或无特征非登录页，**绝不当过期触发重登**）。
4. **课表路由发现 (`_discoverScheduleRoute`)**：遇 `"没有访问权限"`/`"无访问权限"` (`isPermissionDenied`) 查 `/xtgl/index_initMenu.html` 扫 `clickMenu('N...', '/kbcx/...', ...)` 提取 `gnmkdm`/路径重试；`fetchTerms()` 每次刷新 `lastTermsRawBody` 与 `lastTerms`（`invalidate()` 清空，供上层避免重复拉取）。
5. **课表/考试/成绩查询（JSON 优先）**：`fetchSchedule`/`fetchExams`/`fetchGrades` 经 `tryDecodeJsonBody` 先行一次 `jsonDecode`（有效 JSON 跳过 HTML `allTags()` 扫描并复用解码对象提取 `kbList`+`sjkList` 或 `items`+`message`）；`fetchGrades` `rows.isNotEmpty` 直接返回，仅 `rows.isEmpty` 时查未评教关键词抛 `ErrorCode.notEvaluated`；HTML 流程复用单次 `allTags()`，`_nextSiblingElement` 从 `closingIndex` 之后扫。

### 1.3 `AcademicHttpClient` & `respond.dart`

- `DartIoTransport` 固定 `followRedirects = false` 且 `maxConnectionsPerHost = 1`，客户端按规范化主机队列（`_hostQueues`）串行化单跳请求（排队期不消耗单跳 `timeoutMs`，入槽后实时构造最新 `Cookie` 头，`close()` 立即经 `_closedSignal` 唤醒排队请求抛 `ErrorCode.cancelled`），手动逐跳（`_defaultMaxRedirects = 12`），每跳 `_ensureAllowed` 校白名单；`Set-Cookie` 仅在状态码与重定向白名单通过后写回 `CookieStore`（业务查询遇 302 跳 CAS/登录页、401/403/429/5xx 或 200 登录页均不吸收匿名 `Set-Cookie`）；带 Cookie 请求启动时记录 `_cookies.generation`，若在途期间会话被 `invalidate()` 递增世代，则丢弃其 `Set-Cookie`、中止后续重试/重定向并抛 `ErrorCode.sessionExpired`。
- 站点降频表由 `ZfClientConfig.paceHosts` 注入，客户端经 `_paceHostKey()`/`_buildPaceHosts()` 归一化，内部不硬编码学校域名；`close()` 幂等置 `_closed = true` 并调用 `_assertActive()`（触发 `ErrorCode.cancelled`）。
- `_upgradeDowngrade`：同主机默认 80 端口 `http` 302 自动升级回 `https`（沿用原端口）。
- 单跳响应缓存字符集与解码切片避免重复解码；`getImage` 正常图片字节跳过 UTF-8 解码（仅非图/非 2xx 错误回退解码诊断）。
- `_looksLikeAuthRedirect`：302 到白名单外 `cas.`/`sso.`/`auth.`/`idp.` 等认证域、显式 SSO 路径（`/authserver`/`/cas/login`/`/sso/`/`/oauth/`/`/idp/`/`login_slogin`）或含 `service=`/`redirect_uri=`/`ticket=` 直接转 `ErrorCode.sessionExpired`（不访问外域）；排除私网 IP 与常见 Wi-Fi 强制认证门户（`/eportal`/`/portal/`/`/wlan`/`/drcom`/`/srun_portal`）防误扣重登熔断额度。
- `_reclassifyUntrustedRedirect`：非白名单拦截跳发最多 2 跳无 Cookie 纯 GET 探测，重分类为 `accessForbidden` (403) 或 `serverError` (5xx)。
- 读请求 (`write == false`) 网络异常延迟 250ms 重试 1 次；写请求 (`write == true`) 禁重试，遇 3xx/5xx 抛 `resultUnknown`。响应体上限 `_defaultMaxBodyBytes = 5 * 1024 * 1024`（超限 `pageChanged`）。
- `inspectResponse` 优先级：① HTTP `>=500` -> `serverError`；② 标题/正文含服务端崩溃维护词（`访问出错` 且不含 `403`、`bad gateway`、`whitelabel error page`、`系统维护`、`数据库连接异常`）-> `serverError`（**优先于 403**）；③ 防火墙词（`访问出错-403`、`访问策略禁止`、`仅限校园网`、含 `403`+`禁止访问`/`访问策略`）-> `accessForbidden`；④ 其余非 2xx（除 401/403）及通用错误页模板（Tomcat/`ZFSOFT-SERVER`/Nginx 的 `HTTP Status 4xx/5xx`、`4xx/5xx Not Found/Bad Request/...`、`Status Report`）-> `serverError` 并提取/保留真实 `httpStatus`（经 `throwIfResponseAbnormal` / `ZhengfangClient._guardResponse` 统一抛 `ErrorCode.serverError`）；⑤ 其余 `ok`。
- 增强型 `RequestLog`：每跳附带 `timestampMs`/`durationMs`/`redirectTo`/`contentType`/`responseBytes`/脱敏 `bodyPreview`/`errorCode`/`errorMessage`；超时与网络失败记录 `status = 0`；`ZhengfangClient` 同步缓存 `lastScheduleRemarkRows` (`sjkList`) 与 `lastExams*`/`lastGrades*`。

### 1.4 解析器与确定性 ID (`schedule.dart`, `academic_query.dart`, `urls.dart`, `util.dart`)

- `zfSemesterCodes = {1: '3', 2: '12', 3: '16'}`；`calendarTerm`（本地月）：`month >= 8` 当年第 1 学期，`month == 1` 上年第 1 学期，`2..7` 上年第 2 学期。
- `periods(value)`：剥非数字，解析 `1..30` 合并连续 `(startPeriod, endPeriod)`；`tryParseWeeks(value)`：归一化全角/连接符/`(周)`/`(全)`，支持单双周（`1..60`，单段跨度 `<=53`），失败返 `[]` 并记 `details` (`id: 'rawWeeks', label: '周次说明'`)。
- `rowKey([courseKey, name, '$day', '$startPeriod', '$endPeriod', rawWeeks])`：32 位 FNV-1a（初值 `2166136261`，乘数 `16777619`，`\u0000` 分隔）16 进制前缀 + `:` + 非空字段 `|` 串（截断至 `<=96` 字符）。
- `parseExamTime`：支持 `YYYY-MM-DD HH:mm-HH:mm`、括号/`~`/`至`/中文年月日/单点/纯日期；`ExamItem.effectiveEndTime`：有 `endTime` 直返，仅有 `startTime` 含 `HH:mm` 按 `+2h`，纯日期按当日 `23:59:59.999`。

### 1.5 `ErrorCode` 全量枚举 (`packages/zf_academic/lib/src/errors.dart`)

| 枚举 (`ErrorCode.*`) | `wire` | 触发场景 |
| :--- | :--- | :--- |
| `unsupported` | `'UNSUPPORTED'` | CAS 统一认证，或路由发现后仍无权限 |
| `notOpen` | `'NOT_OPEN'` | 未开放 / 未开始 / 已结束（考试查到静默） |
| `invalidCredentials` | `'INVALID_CREDENTIALS'` | 账密错误 |
| `sessionExpired` | `'SESSION_EXPIRED'` | Cookie 失效、登录页、401、302 到外部 CAS（**唯一触发自动重登**；403 不归此码） |
| `captchaRequired` | `'CAPTCHA_REQUIRED'` | 需验证码、空码、错码或重登取消验证码 |
| `webLoginRequired` | `'WEB_LOGIN_REQUIRED'` | 验证码控件残缺或需网页人工验证 |
| `noCapacity` | `'NO_CAPACITY'` | 选课容量满 |
| `conflict` | `'CONFLICT'` | 选课时间冲突 |
| `alreadySelected` | `'ALREADY_SELECTED'` | 重复选课 |
| `creditLimit` | `'CREDIT_LIMIT'` | 超学分上限 |
| `pageChanged` | `'PAGE_CHANGED'` | 缺 `csrftoken`、非法 `mmsfjm`/RSA 公钥、验证码非图、体 `>5MB`、重定向无 `Location`/>12 跳、JSON 结构异常 |
| `networkRetryable` | `'NETWORK_RETRYABLE'` | 套接字/DNS 失败、读重试仍断、`asAcademicError` 兜底 |
| `serverError` | `'SERVER_ERROR'` | 读 429/5xx，或 `inspectResponse` 判非 2xx（除 401/403）及正方/Tomcat/Nginx 错误维护页（保留真实 `httpStatus`） |
| `accessForbidden` | `'ACCESS_FORBIDDEN'` | HTTP 403，或 `inspectResponse`/探测判防火墙 403 拦截 |
| `resultUnknown` | `'RESULT_UNKNOWN'` | 写请求 (`write: true`) 断网、3xx 或 5xx |
| `untrustedUrl` | `'UNTRUSTED_URL'` | 目标不在 `allowedHosts`、端口不匹配或非同主机 80 端口降级 HTTP |
| `validationFailed` | `'VALIDATION_FAILED'` | URL 无主机、Cookie `version != 1`、登录后无身份、改密未知账号 |
| `timeout` | `'TIMEOUT'` | 单次请求超 `requestTimeoutMs` (10000ms) |
| `cancelled` | `'CANCELLED'` | 调用已 `close()`/`dispose()` 的 `ZhengfangClient` |
| `resourceLimit` | `'RESOURCE_LIMIT'` | 资源超限预留 |
| `staleContext` | `'STALE_CONTEXT'` | 验证码挂起超 5m (`_pendingTtlMs`) 或 `generation` 递增 |
| `notEvaluated` | `'NOT_EVALUATED'` | 成绩空列表且提示教学质量评价/请先评教 |
| `success` | `'SUCCESS'` | JSON 显式 `success: true` / `flag: '1'` / `code: '0'` |

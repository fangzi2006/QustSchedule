# 核心状态、业务服务与持久化速查 (docs/dev/core/STATE_AND_SERVICES.md)

## 0. 目录与全局符号速查

[1. 状态架构](#1-状态架构appmodel--libsrcstate) · [2. 并发与互斥不变量](#2-并发与互斥不变量) · [3. 业务服务与缓存](#3-业务服务与缓存) · [4. 排布/校历/调课/工具](#4-排布校历调课与工具库) · [5. 持久化与安全存储](#5-持久化与安全存储)

| 模块域 | 路径（相对 `qustschedule/`） | 核心符号 | 职责摘要 |
| :--- | :--- | :--- | :--- |
| 状态协调器 | `lib/src/app_model.dart` | `AppModel`, `AppStatus` | 纯容器与跨控制器协调器（非 `ChangeNotifier`、零 1:1 透传）；直持 `updateFlow`；单向协调各子控制器；管 `routeNotifier`/`boot()`/`onAppShown()`/`syncSilently()` |
| 认证会话 | `lib/src/state/auth_session_controller.dart` | `AuthSessionController`, `PendingSchoolSwitch` | `ChangeNotifier`：`ScheduleService`/`authEpoch`/切校回滚事务/`schoolBaseUrl`/`username`/`loginPrefillUsername`/`studentId`/`studentName`/验证码 `Completer`/请求日志 |
| 课表周历 | `lib/src/state/schedule_controller.dart` | `ScheduleController`, `WeekNotifier` | `Schedule`/`Terms`/`week`/`weekNotifier`/`refreshingNotifier`/校历/统一投影缓存 (`resolvedWeekFor`、`previewDay`/`hasCourseOnDate` 复用、`_dataMaxPeriod` 缓存、`timetableVersion` 失效、`setCurrentTermExams`、`runOverlayBatch`) |
| 课表变更层 | `lib/src/state/schedule_overlay_controller.dart`, `lib/src/schedule_engine/*.dart` | `ScheduleOverlayController`, `ScheduleOverlay`, `LegacyRescheduleRule`, `evaluateDirtySync()`, `reconcileScheduleSync()`, `projectScheduleWeek()`, `ScheduleDayProjector`, `ProjectedDayCourse`, `summarizeDayFromWeekView()` | 按 `(accountKey, termId)` 分桶持久化；`_commit` 空 `termId` 拦截与失败回滚告警；缓存 `unresolvedConflicts`；`CoursePatch` 多时段精确匹配与删课冲突；`resolveConflictKeepUser` 锁定用户期望态；过期已解决冲突清理；统一叠卡与跨日投影 |
| 学业数据 | `lib/src/state/academic_controller.dart` | `AcademicController` | `exams`/`grades`/`gradeStats`（引用记忆化）/`isNotEvaluated`/`_academicLoadSeq`/单向 `syncScheduleContext` & `setSessionBlocked` & `fetchedTermsNotifier`/静默同步与变更比对 |
| 他期课表 | `lib/src/state/term_schedule_controller.dart`, `lib/src/term_schedule_cache.dart`, `lib/src/term_course_grouper.dart` | `TermScheduleController`, `TermScheduleCache`, `groupTermCourses()` | 其他学期只读课表查询（历史/当前/未来 2 学期）、当前学期零网复用、按 `termId` 分桶落盘 `zf-term-schedules-cache.json`、按课程号归类与考核方式统计 |
| 偏好防抖 | `lib/src/state/preferences_controller.dart` | `PreferencesController` | `Preferences` 读写、`activeSections` 缓存 + `timetableVersion`、旧 `legacyReschedules` 一次性只读迁移、`setShow*` 单次 `appearanceNotifier` + `showExamsInScheduleNotifier`、滑块 300ms 草稿防抖（零 `UpdateFlowController` 依赖） |
| 提示气泡 | `lib/src/state/hint_notice_controller.dart` | `HintNoticeController`, `HintScope`, `describeError()`, `isReloginRequired()` | 四槽隔离（`systemGlobalHint`/`academicUpdateHint`/`scheduleHint`/`academicHint`）、喜报遮挡延后计时、`storageNoticeEvent`、`humanizeError` |
| 课表服务 | `lib/src/schedule_service.dart` | `ScheduleService` | Cookie 优先抓取；按 `termId` 分桶 `_inFlightByTerm`；`_createClient`/`ensureIdentity` 跨 `await` 版本/释放校验；`SESSION_EXPIRED` 单 flight 重登 (`_reloginFlight`) + `_sessionVersion`、达阈值即刻翻 `_breakerOpen` 并埋点、`readSavedCredentials()`/`_fallbackAccountKeys()` |
| 测试门面 | `lib/src/backends.dart` | `ScheduleBackend`, `ZfBackend`, `defaultBackendFactory` | 收窄 `ZhengfangClient` 供 DI 与单测替换 |
| 学业服务 | `lib/src/academic_service.dart` | `AcademicService`, `GradeStats`, `GradeSortField`, `sortGrades()` | 抓取/缓存考试与成绩；`notEvaluated` 保留旧成绩；原生 `jd` 加权 GPA；成绩字段排序 |
| 课表缓存 | `lib/src/schedule_cache.dart` | `CachedSchedule`, `ScheduleCache`, `FileScheduleCache`, `LateScheduleCache` | `zf-schedule-cache.json` (`baseUrl`/`fetchedAt`/`schedule`/`remarks`) |
| 学业缓存 | `lib/src/academic_cache.dart` | `CachedTermExams`, `ExamCache`, `FileExamCache`, `CachedTermGrades`, `GradesCache`, `FileGradesCache`, `InMemory*`, `Late*` | 按 `termId` 分桶持久化 `zf-exam-cache.json` / `zf-grades-cache.json` (`SafeJsonFile.updateJson`) |
| 学期筛选 | `lib/src/term_selector_helper.dart` | `parseEnrollmentYear`, `estimateCurrentAcademicYear`, `filterTerms`, `resolveSemesterCode`, `formatTermPrimaryLabel` | 学号推入学年；过滤入学前/未来/短学期 (`xqm=16`)；映射「大一~大五 上/下学期」 |
| 学校线路 | `lib/src/school.dart` | `SchoolProfile`, `qustProfile`, `qustLines`, `knownSchools`, `presetSchoolUrls`, `defaultSchool`, `defaultAcademicPaceHosts`, `schoolLabel`, `sameSchool`, `normalizeSchoolKeyUrl`, `buildAccountKey` | 青科大默认线路、站点降频配置、URL 规范化与凭据键拼接 |
| 作息表 | `lib/src/timetable.dart` | `PeriodGroup`, `SectionTime`, `BigBreak`, `Timetable`, `QuickSetup`, `buildSections`, `activeTimetableAt`, `reconcileSections`, `sectionOfPeriod`, `sectionStartMinutes`, `sectionEndMinutes` | 多套作息表按月日 (`month*100+day`) 跨年循环切换；三段节数对齐与节次时刻推导 |
| 校历换算 | `lib/src/term_calendar.dart` | `dayOnly`, `dateAtMinutes`, `mondayOf`, `estimateTermStart`, `weekOf`, `dateOf`, `termStartFromWeek`, `weekRangeLabel`, `conflictLayout` | 开学日估算/反推、周次互转、同天重叠课程并列槽位 (`index, total`) |
| 地点短名 | `lib/src/course_text.dart` | `roomOnly` | 取空白分隔末段并剥离 `^.*?校区` 前缀 |
| 轻量分词 | `lib/src/formatted_text.dart` | `FormattedSegmentKind`, `FormattedSegment`, `parseFormattedSegments` | 纯 Dart 解析 `**加粗**` 与 `` `行内代码` ``（供 Isolate 与 `widgets/formatted_text_span.dart` 消费） |
| 稳定哈希 | `lib/src/stable_hash.dart` | `coursePaletteColorCount`, `fnv1a32`, `fnv1a32Hex`, `courseColorIndex` | 纯 Dart FNV-1a 32 位哈希与 9 色板索引（供主题/提醒/小组件共享） |
| 路由落稳 | `lib/src/route_settled.dart` | `runInBackground`, `peekModalRoute`, `isRouteCovered`, `RouteSettledHandle`, `scheduleAfterRouteSettled`, `RouteSettledStateMixin`, `isRouteInteractive`, `isWidgetInBuildPhase`, `RouteActivitySubscription` | 无订阅读取 `ModalRoute` 杜绝 `_ModalScopeStatus` 泄漏；入场与后台 Isolate 并行；重子树在非 `offstage` 且 `completed` 时粘性挂载；异步异常上报 `FlutterError`；统一三路路由活跃度订阅源 |
| 动态版本 | `lib/src/app_version.dart` | `appVersion`, `appVersionFull`, `loadAppVersion` | 从 `pubspec.yaml` 资产解析版本 |
| 偏好存储 | `lib/src/preferences_repository.dart` | `Preferences`, `AppThemeMode`, `preferencesSchema` (18), `defaultThemeMode`, `defaultAutoFitCellHeight`, `defaultUpdateProxyUrl`, `presetUpdateProxies`, `setAppearance` | `app_prefs.json` Schema 18 读写、迁移、合并外观落盘、复用单 `SafeJsonFile`、`didResetFromCorruption` |
| 安全凭据 | `lib/src/credentials_repository.dart` | `SecureCredentialStore` | `flutter_secure_storage` v11 (Keystore/DPAPI)，SHA-256 键名存账密 |
| 会话快照 | `lib/src/session_repository.dart` | `SessionRepository`, `FileSessionRepository`, `LateSessionRepository` | `zf-session.json` Cookie 持久化 |
| 安全 JSON | `lib/src/safe_json_file.dart` | `SafeJsonFile`, `SafeJsonFile.normalizeLockKey`, `SafeJsonReadResult`, `TermJsonFileStore`, `isolateJsonDecodeThreshold` (128KB) | Windows 归一化路径串行队列、写合并、单次 `flush` `.tmp` 原子替换 + 元数据轮转 `.bak` 自愈、`>=128KB` Isolate 解码、多学期分桶缓存共享存储 |
| 防抖队列 | `lib/src/debounced_sync_queue.dart` | `DebouncedSyncQueue` | 提醒/小组件共享的防抖 + 单飞合并 + 串行取消队列（`schedule`/`syncNow`/`cancelAll`/`dispose`） |
| 诊断中心 | `lib/src/diagnostics/*.dart` | `DiagnosticController` (`persistNonErrorEvents`, `flushIfDirty`), `DiagnosticSnapshot`, `collectDiagnosticSnapshot()`, `evaluateHealthChecks()`, `redactPersonalIdentifiers()`, `redactPersonalInJson()`, `encodePrettyJson()` | 250 条内存环形缓冲；正式版仅 `error`/显式刷新/脏态退后台退出写盘 `debug-events.json`；导出脱敏覆盖 `requestLog`/`events` 且轮转仅删 `qustschedule-diag-*.json` |

---

## 1. 状态架构 (`AppModel` & `lib/src/state/*`)

### 1.1 `Listenable` 局部订阅表

`AppModel` 为纯容器与跨控制器协调器（不再继承 `ChangeNotifier`，0 条 1:1 透传，`architecture_guard_test.dart` 守护）；UI 与后台服务直接订阅对应专职控制器的细粒度 `Listenable`：

| 监听源 | 暴露位置 | 触发时机 | 订阅方 | 不触发场景 |
| :--- | :--- | :--- | :--- | :--- |
| `routeNotifier` (`ChangeNotifier`) | `model.routeNotifier` | `AppStatus`/`message`/`errorCode` 变化或 `refreshCaptcha()` 完成 | 顶层路由切换器、`WidgetSettingsPage` | 翻页、转圈、气泡、学业、滑块 |
| `hints` (`HintNoticeController`) | `model.hints` | `globalHint`/`scheduleHint`/`academicHint` 变更；`storageNoticeEvent++` | `StatusPopup`、存储异常 `SnackBar` | 课表/周次/设置变更 |
| `session` (`AuthSessionController`) | `model.session` | 线路/账号/身份/验证码/切校挂起态变更 | 需感知身份或验证码的调用方 | 翻页、课表刷新、滑块 |
| `scheduleState` (`ScheduleController`) | `model.scheduleState` | `schedule`/`terms`/`termStart`/跨天同步/批量合并完成变更 | 课表网格、学期选择器、`ReminderService`、`WidgetService` | 翻页 (`weekNotifier`)、转圈 (`refreshingNotifier`) |
| `weekNotifier` (`WeekNotifier`) | `model.scheduleState.weekNotifier` | `goToWeek`/`goToThisWeek`/校准周次（支持同值 `.notify()`） | `WeekPager`、顶栏周次、回本周 | 静默刷新、学业、气泡 |
| `refreshingNotifier` (`ValueNotifier<bool>`) | `model.scheduleState.refreshingNotifier` | 课表拉取或自动重登起止 | 刷新旋转动画、加载指示器 | 课表网格卡片 |
| `academic` (`AcademicController`) | `model.academic` | `exams`/`grades`/`isNotEvaluated`/`academicLoading`/`academicError`/切学期/跨天倒计时 | `AcademicPage`、`WidgetSettingsPage` | 翻页、课表刷新、滑块 |
| `termSchedule` (`TermScheduleController`) | `model.termSchedule` | 他学期课表选期、加载状态、缓存命中与错误态 | `TermSchedulePage` | 主课表翻页、调课、学业、滑块 |
| `prefsNotifier` (`ValueNotifier<int>`) | `model.prefs.prefsNotifier` | 非外观偏好落盘、身份记忆、开学日（值 `++`） | 设置页、作息、提醒、`WidgetService` | 外观滑块、`setShow*`、`saveQuickSetup` |
| `appearanceNotifier` (`ValueNotifier<int>`) | `model.prefs.appearanceNotifier` | 外观滑块草稿与 `setShowTeacher`/`setShowLocation`/`setShowScheduleRemarks`/`setShowExamsInSchedule`（每次单发） | `SchedulePage`、`AppearanceSheet` | 离屏设置页、`ReminderService` |
| `showExamsInScheduleNotifier` (`ValueNotifier<bool>`) | `model.prefs.showExamsInScheduleNotifier` | 仅「周课表/小组件显示考试」开关变动或重绑 | `DesktopWidgetService`、`WidgetSettingsPage` | 外观滑块、其他显示开关 |
| `themeModeNotifier` (`ValueNotifier<AppThemeMode>`) | `model.prefs.themeModeNotifier` | `setThemeMode()` 或偏好重绑 | 顶层 `CourseApp` (`MaterialApp.themeMode`) | 外观滑块、其他偏好与教务更新 |
| `updateFlow` (`UpdateFlowController`) | `model.updateFlow` | `stage`/`progress`/代理同步/自动检查/后台事件序号变更 | `UpdateDialog`、更新角标 | 教务请求与课表操作 |

### 1.2 `AppStatus` 流转

| 状态 | 进入条件 | UI 行为 |
| :--- | :--- | :--- |
| `booting` | 初始态或 `boot()` | 启动过渡；`isGlobalPopupActive == true` |
| `needLogin` | 冷启动无缓存无凭据；自动重登失败且无旧课表；`signOut()`/`cancelCaptcha()`/`retryAfterSessionLoss()`/`changeSchool(relogin: false)` | 切 `LoginPage`；清空课表与学业气泡 |
| `signingIn` | `signIn()` / `submitCaptcha()` | 锁登录按钮；`isGlobalPopupActive == true` |
| `needCaptcha` | 手动登录返回 `CaptchaState`，或后台重登 `_handleCaptcha` 挂起 | 切 `CaptchaPage`（按 `hasPendingReloginCaptcha` 区分） |
| `loading` | 无缓存 `_loadSchedule()`、`retry()` 前台重拉、`changeSchool(relogin: true)` | 全局加载气泡；`isGlobalPopupActive == true` |
| `ready` | `_restoreCachedSchedule()` 命中同校缓存，或 `_loadSchedule()` 成功 | 常驻 `HomeShell` |
| `failed` | 前台 `_loadSchedule`/`signIn`/`submitCaptcha`/`changeSchool` 抛错，或手动 `refresh()` 遇 `sessionExpired`/`invalidCredentials` | 有缓存留 `HomeShell` 弹常驻错窗，无缓存留 `LoginPage`；`dismissError()` 有课表回 `ready` 否则 `needLogin` |

### 1.3 `AppModel` 核心签名与 `boot()` 流水线

```dart
class AppModel {
  AppModel({ScheduleService? service, SessionRepository? repository, CredentialStore? credentials,
    Preferences? preferences, ScheduleCache? scheduleCache, ScheduleOverlayStore? overlayStore,
    ExamCache? examCache, GradesCache? gradesCache, AcademicService? academicService,
    UpdateFlowController? updateFlow, String? schoolBaseUrl,
    Future<Directory> Function()? supportDirectoryLoader, FileExportGateway? fileExportGateway});
  // 容器持有的专职控制器：hints / updateFlow / diagnostics / prefs / session / scheduleState / scheduleOverlay / academic / routeNotifier
  Future<void> boot();
  Future<void> onAppShown();
  Future<void> syncSilently(); // 独立单飞总调度：并行拉起课表线与学业静默线（跨学期自动补跑）
  Future<void> refresh();      // 仅课表线（不触发学业同步）
  Future<void> applyBlockedSync();
  Future<void> signIn(String username, String password);
  Future<void> submitCaptcha(String code);
  Future<void> refreshCaptcha();
  void cancelCaptcha();
  Future<void> changeSchool(String baseUrl, {bool relogin = true});
  Future<void> changePassword(String newPassword);
  Future<void> retry(); // 失败切校 -> needsReloginError 跳登录 -> 前台重拉课表
  void retryAfterSessionLoss();
  Future<void> signOut();
  void dismissError();
  bool get canRetryError;             // schedule != null && errorCode != 'WEB_LOGIN_REQUIRED'
  bool get needsReloginError;         // 非切校失败且 SESSION_EXPIRED / INVALID_CREDENTIALS
  bool get signedIn;
  bool get isGlobalPopupActive;
  List<String> get schools;
  bool get showScheduleRemarksSection;
  Future<UpdateCheckResult> checkForUpdates();
  void checkAutoUpdate({required void Function(UpdateCheckResult) onHasUpdate, UpdateService? updateService, Duration initialDelay});
  void dispose();
}
```

**`boot()` 流水线**：
1. 置 `AppStatus.booting`（`_BootScreen` 前 120ms 保持纯 `#F6F7F9` 底色防缓存命中时闪现加载转圈）。
2. 拿到 `supportDirectoryLoader ?? getApplicationSupportDirectory()` 后，立刻并行发起 `Preferences.open` (`app_prefs.json`) 与已绑定的 `cookieStorage.load()` (`zf-session.json`)、`scheduleCache.load()` (`zf-schedule-cache.json`) 三路读盘（其余文件仓储 `FileSessionRepository`/`FileScheduleCache`/`FileScheduleOverlayStore`/`FileExamCache`/`FileGradesCache` 传 `directory` 时纯内存绑定零 I/O）。
3. `rebind` `Preferences`；若 `didResetFromCorruption` 调 `hints.emitStorageNotice(...)`；置 `prefs.preferencesLoaded = true`；调用 `session.restoreSavedSchoolIfNeeded()` 与 `session.restoreAccount()`；以预读快照调用 `session.service.bootstrap(preloadedSnapshot: ..., hasPreloadedSnapshot: true)` 校验跨校与空快照。
4. **分支 A（`cached != null && sameSchool(cached.baseUrl, schoolBaseUrl)`）**：优先 `_restoreCachedSchedule(cached)`（并行恢复课表、调课覆盖与离线学业考试缓存，避免首帧后再触发考试通知导致课表二次重建）直达 `ready`（不让安全存储读取或 `diagnostics.bindDirectory()` 阻塞首屏）；随后异步 `diagnostics.bindDirectory(supportDir)`，若到期且无 Cookie 快照再查 `readSavedCredentials()` 决定是否拉起 `syncSilently()`；若 `snapshot != null` 且姓名/学号空则 `unawaited(session.syncIdentityQuietly())`；直接返回。
5. **分支 B（无缓存）**：异步 `diagnostics.bindDirectory(supportDir)`；`snapshot == null` 时调 `session.service.readSavedCredentials()`（含规范化键与兼容键回退），有则恢复 `session.username` 并 `_loadSchedule()`，无则置 `needLogin`；`snapshot != null` 直接 `await _loadSchedule()`。

### 1.4 五大子控制器契约 (`lib/src/state/*`)

- **`AuthSessionController` (`auth_session_controller.dart`)**：
  - `extends ChangeNotifier`；收拢 `authEpoch`、`resetAuthFlight()`、切校事务锁与回滚上下文（`PendingSchoolSwitch`、`beginSchoolSwitch`/`endSchoolSwitch`/`takeCaptchaSchoolSwitch`）、`loginPrefillUsername` 与 `resolveAccountForPasswordChange()`。
  - `accountKey({String? username}) => buildAccountKey(_schoolBaseUrl, username ?? _username)`（`ScheduleService._accountKey` 同调 `buildAccountKey(_baseUrl, account)`，账号回退：`显式 > accountHint > sessionInfo?.username ?? ''`）。
  - **空 `username` 兜底**：免登冷启动必须经 `restoreAccount()` 将 `accountOf` 写入 `service.accountHint`，否则重登时 `accountKey` 缺账号导致取不到密码。
  - **epoch/disposed 保护**：`syncIdentityQuietly()`、`rememberIdentity()` 与 `refreshCaptcha()` 跨 `await` 校验 `epoch == _authEpoch && !_disposed` 且完成后清 `_identitySync`。
  - **重登验证码挂起**：`handleCaptcha` 建 `_captchaCompleter`（旧未完成先 `complete(null)`）切 `needCaptcha`，`hasPendingReloginCaptcha == true`；`submitCaptcha` 走 `completePendingCaptcha` 唤醒原 `_reloginFlight`。
  - **切校事务回滚 (`rollbackSchool`)**：切校前仅从内存取 `previousCookies = service.exportCurrentCookies()`；`service.signIn()` 用 `_ensureClient(loadCookies: false)` 跳过 `bootstrap()` 防误删磁盘原校快照；仅 `AuthenticatedState` 后落盘 `currentSchool` 并清旧缓存（同校重登不清 `scheduleCache`）。失败/遇 `WebLoginState`/取消验证码时 `rollbackSchool` 恢复原校、账号与非空内存 Cookie。
- **`ScheduleController` (`schedule_controller.dart`)**：
  - 与 `AcademicController` 零反向闭包：经 `setCurrentTermExams(termId, exams)` 单向接收当前学期考试；经 `runOverlayBatch(...)` 在 `_loadSchedule`/`applyBlockedSync`/`_restoreCachedSchedule` 期间合并「课表写入 + overlay 激活 + 三方合并」并在全部就绪后一次性通知。
  - `maxWeek` 纯数据自适应（最低保底 `1` 周，由 `maxWeeksOf(entries)` 叠加自建课 / 非隐藏单课调周 / 整天调课（受 `maxExtendedWeekCap = 52` 保护）与开启显示时的当前学期考试（受 `maxExamWeekCap = 30` 保护）计算，增删自动扩缩且 `calibrateCurrentWeek` 不再临时虚撑 `maxWeek`）；`gridSectionCount = max(_dataMaxPeriod, _prefs.sectionCount)`（`_dataMaxPeriod` 按 `(identical(schedule), overlay.revision)` 记忆化，超出时 `hasSectionsBeyondTimetable == true`）。
  - 统一投影缓存 `_resolvedWeekCache` 由 `_ensureWeekViewCacheValid()` 校验 `identical(schedule)` / `_termStart` / `_maxWeek` / `overlay.revision` / `showExams` / `identical(exams)` / `identical(examSections)` / `gridSectionCount` / `prefs.timetableVersion`（与宽泛 `prefsNotifier` 解耦），失效或 `_invalidateWeekCaches()` 清空并 `_dataRevision++`；`previewDay(date)` 复用 `resolvedWeekFor(week)` + `summarizeDayFromWeekView()`，`hasCourseOnDate(date)` 直接查询 `resolvedWeekFor(week)`（零列表分配与排序）；`syncExamWeekBound()` 绑定至精准的 `prefs.showExamsInScheduleNotifier`（外观滑块拖拽零触发），在最大周次或考试输入变化时立即推进 `_dataRevision`。
  - `syncCalendarDay()`：跨天且停在昨日自然周时自动推进 `_week`；`shouldRefreshOnShow`：`autoRefresh && !refreshing && hasSchedule && (lastFetchedAt == null || elapsed >= intervalMinutes)`。
- **`ScheduleOverlayController` (`schedule_overlay_controller.dart`)**：
  - `_commit()` / `undoLastChange()` 拦截 `termId.isEmpty` 防止静默丢数据；落盘失败自动回滚内存态与撤销栈并通过 `onStorageError` 触发 `hints.emitStorageNotice`。
  - `ScheduleOverlay.unresolvedConflicts` 懒计算并缓存只读列表；`reconcileScheduleSync()` 补齐 `CoursePatch` 多时段精确匹配、远端删课 `remoteDeleted` 冲突与过期/孤儿已解决冲突清理（`resolvedConflictRetention = 30d`、`maxRetainedResolvedConflicts = 32`）；`resolveConflictKeepUser()` 相对新远端基准重算增量补丁，杜绝静默采纳远端未改字段。
- **`AcademicController` (`academic_controller.dart`)**：
  - 零反向闭包依赖：由协调器通过 `syncScheduleContext(termId:, terms:)` 与 `setSessionBlocked(bool)` 单向同步上下文；自行拉取学期列表时经 `fetchedTermsNotifier` 通知协调器回填课表。
  - `academicTermId` 优先级：显式选中 `_academicTermId` > `_scheduleTermId` > `_knownTerms?.currentId` > `''`；`setAcademicTerm()` 立即同步 `notifyListeners()` 再异步加载。
  - `loadedAcademicTerm` 防串台：切到无缓存新学期拉取前立即清空 `_exams`/`_grades`、置 `_isNotEvaluated = false`、更新 `_loadedAcademicTerm = target`。
  - 错误处理：考试 `ErrorCode.notOpen` 静默；成绩 `ErrorCode.notEvaluated` 置 `_isNotEvaluated = true`、保留 `existingGrades` 并写回 `GradesCache`、不写 `_academicError`；`catch` 分支直接写最新错误（禁 `??=` 复用脏错误），UI 统一走右上角 `HintScope.academic` 气泡：手动加载遇 `sessionExpired`/`invalidCredentials` 置 `_academicNeedsRelogin = true` 并弹常驻错误气泡（含「关闭 / 重新登录」），其余手动/静默错误均弹 3s `更新失败：...`。
  - `syncQuietly(termId)`：单飞防重入并在完成时清 `_academicSync`，与 `loadAcademicData()` 共享 `_academicLoadSeq`；收尾仅在 `viewingNow && seq == _academicLoadSeq` 时清 `_academicLoading` 与写/清 `HintScope.academic`，杜绝静默同步切学期误清 loading 或覆写新学期气泡；遇会话过期重登与手动更新统一广播全局 `stageRelogin`。
  - `_diffChangeMessage`：原有缓存 (`hasOldExams || hasOldGrades`) 或 `_academicDataClearedForDebug` 且 `!listEquals` 时弹 3s 全局喜报（`isAcademicUpdate: true`，点击切回当前课表学期并跳转学业页）。
- **`PreferencesController` (`preferences_controller.dart`)**：
  - 彻底剥离 `UpdateFlowController`（更新状态机与 `checkAutoUpdate` 统一归属 `UpdateFlowController` / `AppModel`），仅管纯偏好持久化。
  - `activeSections` 按 `(identical(prefs), prefs.timetableRevision, month*100+day)` 记忆化，`timetableVersion` 仅在作息表/节数变更或偏好重绑时递增；仅保留只读 `legacyReschedules` 与 `clearLegacyReschedules()` 供冷启动一次性无损迁移旧调课。
  - 300ms 防抖草稿与细粒度通道：`setCellHeight`/`setAutoFitCellHeight`/`setCourseTextScale` 与 `setShowTeacher`/`setShowLocation`/`setShowScheduleRemarks`/`setShowExamsInSchedule` 仅触发单次 `appearanceNotifier`（零 `prefsNotifier` 误唤醒，消除 2–3 次连环重建）；`setShowExamsInSchedule` 同步更新 `showExamsInScheduleNotifier` 精准通知小组件；`dispose()` 置 `_disposed = true`、取消定时器并清空草稿（**不触发落盘**）。
- **`HintNoticeController` (`hint_notice_controller.dart`)**：
  - 四槽独立隔离与显示优先级：`systemGlobalHint` > `academicUpdateHint` > `scheduleHint` > `academicHint`；`clearGlobalHint()` 仅清系统全局槽、绝不误清 `academicUpdateHint`；`setSystemStatusBusy()` 联动系统忙碌/错误态，使跨页喜报在被系统层遮挡时延后至真正露面才启动 3s 倒计时；`isGlobalPopupActive`：`AppStatus` 为 `booting`/`loading`/`signingIn`/`failed` 或 `_globalHint`/`_academicUpdateHint` 非空。
  - `humanizeError(AcademicError)` 映射：

| `ErrorCode` | 中文文案 |
| :--- | :--- |
| `invalidCredentials` | `'账号或密码错误，请核对后重试。'` |
| `sessionExpired` | 熔断 `'自动登录已暂停（多次失败或密码已变更），请重新登录。'`；无密 `'登录凭证已失效且未保存密码，请重新登录。'`；其余 `'登录凭证已失效，请重新登录。'` |
| `captchaRequired` | `'需要输入验证码，请在验证码页输入后重试。'` |
| `webLoginRequired` | `'教务系统要求先完成网页统一认证，暂不支持自动登录。'` |
| `networkRetryable` | `'网络不稳定或无法连接教务系统，请检查网络后重试。'` |
| `serverError` | `'教务系统异常${httpStatus == null ? "" : "（HTTP $httpStatus）"}：返回错误或维护页面。请稍后重试或切换线路。'` |
| `pageChanged` | `'教务数据格式与预期不符${httpStatus == null ? "" : "（HTTP $httpStatus）"}。若持续出现，请前往「调试信息」查看请求记录。'` |
| `unsupported` | `'该账号无课表查询权限。'` |
| `accessForbidden` | `'访问被拒绝（403）：学校限制了外网访问，请连接校园网后重试。'` |
| `untrustedUrl` | `'检测到未受信跳转，已中止。若在非校园网环境，请连接校园网后重试；若学校更换了入口，请更新教务地址。'` |
| `cancelled` | `'操作已取消。'` |
| `validationFailed` | `'输入不合法：${error.message}'` |
| `staleContext` | `'登录会话已过期，请重新登录。'` |
| `resultUnknown` | `'教务系统未返回明确结果，请刷新后查看。'` |
| `notEvaluated` | `'本学期教学质量评价未完成，教务系统暂不开放成绩查询，请前往教务网完成评教。'` |
| 其余 (`notOpen`/`timeout` 等) | 原样 `error.message` |

---

## 2. 并发与互斥不变量

| 机制 / 变量 | 位置 | 核心不变量 |
| :--- | :--- | :--- |
| `authEpoch` (`int`) | `AuthSessionController` | `resetAuthFlight()`（`signIn`/`changeSchool`/`signOut` 触发）自增 `authEpoch` 并清空挂起 `captcha` 与在途切校；`syncIdentityQuietly`/`refreshCaptcha`/`rememberIdentity` 及课表加载跨 `await` 均校验 `epoch == session.authEpoch`。 |
| `scheduleLoad` (`Future<Schedule>?`) | `ScheduleController` | `_loadSchedule` 登记所有权指针；`await` 返回/异常后须校验 `scheduleLoad == loadFuture` 才写状态；置 `null` 即作废在途请求。 |
| `_reloginFlight` / `_reloginEpoch` / `_sessionVersion` / `_reloginAttemptSeq` | `ScheduleService` | `getSchedule`/`fetchTerms`/`fetchExams`/`fetchGrades` 遇 `sessionExpired` 先比对 `_sessionVersion`（已升级则直接拿新凭证重试 1 次，防并发时间差二次重登），同批次慢请求若检测到 `_reloginAttemptSeq` 已对同版本失败则直接复用该错误不重复重登，否则共享全局单 flight 重登（返回递增 `_reloginEpoch`）；重登起止由网关统一广播 `stageRelogin`/`stageReloginFinished` 摘牌（不区分手动/自动同步，亦不触碰课表 `refreshing`）；同批次并发再过期按 `_reloginEpoch` 去重仅计 1 次，且该世代其余成功请求不清空本世代失败计数；达阈值即刻翻 `_breakerOpen = true` 并触发 `relogin:breaker-opened` 埋点。 |
| `_silentSyncFlight` | `AppModel` | `syncSilently()` 总调度单飞防重入；并行拉起课表与学业同步线（课表失败不连累学业，遇重登统一展示全局「正在重新登录...」后切回「更新中...」），课表刷新复用本次 `lastTerms` 免二次 `fetchTerms()`，跨学期时自动为学业补跑；静默重登遇验证码取消且有本地课表时留 `ready` 轻提示不踢登录页。 |
| `_schoolSwitchInFlight` / `_schoolSwitchSeq` | `AuthSessionController` | 覆盖读安全存储到新校登录完整窗口防连点重入；`resetAuthFlight()` 递增 `_schoolSwitchSeq` 作废在途切校。 |
| `_inFlightByTerm` / `_clientFlight` | `ScheduleService` | `_inFlightByTerm` 按 `termId` 分桶合并同学期并发 `getSchedule()`（不同学期互不串用）；`_clientFlight` 合并 `_ensureClient()` 首次构造与 `bootstrap()`，跨 `await bootstrap()` 校验 `_sessionVersion`/`_disposed`/`_baseUrl`。 |
| `_academicLoadSeq` / `_networkSyncedRevision` | `AcademicController` | `loadAcademicData()` / `resetOnSignOut()` 自增 `_academicLoadSeq`；`restoreCachedData` 额外校验 `_networkSyncedRevision` 防冷启动旧读盘结果覆盖已落盘的新网络同步。 |
| `SafeJsonFile._queues` & `_pendingWrites` | `SafeJsonFile` | 以 `SafeJsonFile.normalizeLockKey(file.absolute.path)`（Windows 统一反斜杠并转小写）为键串行化 `readJson`/`writeJson`/`updateJson`/`clear`；`writeJson(coalesce: true)` 最多保留 1 在写 + 1 待写 `_PendingWrite`（原地替换 `buildPayload`）；读/改/清立即封口或取消待写。 |

---

## 3. 业务服务与缓存

### 3.1 `ScheduleService` (`lib/src/schedule_service.dart`)

- **常量**：`autoLoginLimit = 3`，`autoLoginWindow = Duration(minutes: 10)`，`requestTimeoutMs = 10000`，`_requestLogLimit = 120`，`stageRelogin = 'relogin'`，`stageReloginFinished = 'relogin_finished'`，`stageFetchingSchedule = 'fetching_schedule'`。
- **自动重登与白名单熔断 (`_loginWithSavedCredentials`)**：
  1. 调 `readSavedCredentials()`（先查规范化 `_accountKey()` `buildAccountKey(_baseUrl, account)`，未命中再遍历 `_fallbackAccountKeys()` 兼容 `http↔https` 与历史末尾 `/` 键，均在 `signOut()` 同步清理）；无则抛 `SESSION_EXPIRED`（未保存密码）。
  2. `_breakerOpen || !_autoLoginAllowed()`（10m 内真实认证失败 >= 3）置 `_breakerOpen = true` 并抛 `SESSION_EXPIRED`（自动登录次数过多）。
  3. 备份 `rollback = client.exportCookies()`（`client.login()` 入口会 `_cookies.invalidate()`）；**仅登录动作本身失败时 `_restore(client, rollback)`**，重登成功持久化并递增 `_sessionVersion` 后，后续业务重试失败绝不回滚为过期旧 Cookie。
  4. `client.login(saved)` 严格白名单计次：
     - **立即熔断 (`_breakerOpen = true`)**：`invalidCredentials`（防锁号）；
     - **计入 10m/3次窗口（统一 `_appendAutoLoginFailure`，达阈值当场翻 `_breakerOpen = true` 并埋点 `relogin:breaker-opened`）**：`captchaRequired`（验证码提交失败）/ `webLoginRequired` / 未知非成功态，及重登后紧接业务重试仍报 `sessionExpired`（按 `_reloginEpoch` 去重计 1 次）；
     - **永不计次**：用户在验证码页主动取消（`code == null`），以及一切网络/环境异常（`networkRetryable`/`timeout`/`serverError`/`accessForbidden`/`untrustedUrl`/`pageChanged`/`validationFailed`/`staleContext`/`resultUnknown`/`cancelled`）；
     - **清零/解除**：重登后业务成功（且同 `_reloginEpoch` 未发生 `postRetrySessionExpired`）清空 `_autoLoginFailures`；`_breakerOpen == true` 仅手动 `signIn`/`submitCaptcha` 成功或 `switchSchool` 调 `resetBreaker()` 解除。
  5. 校验 `_client == client` 后 `_persist(client)`、递增 `_sessionVersion` 并返回新 `_reloginEpoch`。
  6. `signIn()` 走 `_ensureClient(loadCookies: restoreSessionOnFailure)`（普通登录/切校跳过 `bootstrap()` 护磁盘原校快照；`changePassword` 传 `restoreSessionOnFailure: true` 加载并在验证失败/遇验证码时自动回滚原内存 Cookie）；`ensureIdentity()` 在缓存命中 `_client == null` 时按需 `_ensureClient()` 并跨 `await` 校验 `_sessionVersion`/`_disposed`/客户端引用；`exportCurrentCookies()` 仅导出当前内存非空快照。

### 3.2 `AcademicService` & `GradeStats` (`lib/src/academic_service.dart`)

- `GradeStats`：`averageGpa` (`sum(gradePoint * credit) / sum(credit where gradePoint != null && credit > 0)`)、`totalCredits`、`passedCredits`、`totalCourses`、`passedCourses`。
- **铁律**：`GradeStats.calculate` 仅用教务原生 `grade.gradePoint` (`jd`)，禁自行按百分制换算。
- **`isGradePassed(grade)`**（满足其一）：① `numericScore ?? double.tryParse(rawScore) >= 60.0`；② `passingScoreLabels` (`['通过','合格','优秀','良好','中等','及格','免修','免考','P','p']`) 命中 `rawScore.trim()`；③ `gradePoint != null && gradePoint! > 0`。
- **成绩分项两级拉取**：`fetchGrades` 在主表 (`N305005`) 非空时静默附带拉取一次 `N305007` 批量分项并经 `mergeGradeComponents` 按 `termId|jxb_id` 对齐（特殊总评空值用 `rawScore` 补齐、未变动课程保留旧缓存分项）；展开未命中条目（如补考或无 `N305007` 权限）时由 `AcademicController.loadGradeDetails` 按需调用 `N305005` 单科 `fetchGradeDetails` 并原子回写缓存。

### 3.3 离线缓存 (`schedule_cache.dart`, `academic_cache.dart`)

| 类 | 文件名 | 顶层 JSON 与校验 | 损坏处理 |
| :--- | :--- | :--- | :--- |
| `FileScheduleCache` | `zf-schedule-cache.json` | `{"baseUrl": 非空, "fetchedAt": ISO8601, "schedule": {"termId": 非空, "maxWeeks": int, "entries": [...], "remarks": [...]}}` | `hadUnrecoverableCorruption` 时 `clear()` 并返 `null` |
| `FileExamCache` | `zf-exam-cache.json` | `{"updatedAt": ISO8601, "terms": {"<termId>": {"termId", "fetchedAt", "items": [ExamItem]}}}` | 同上；共享 `TermJsonFileStore`（`safe_json_file.dart`），单学期写入走 `SafeJsonFile.updateJson` 且无关学期原始 JSON 透传 |
| `FileGradesCache` | `zf-grades-cache.json` | `{"updatedAt": ISO8601, "terms": {"<termId>": {"termId", "fetchedAt", "isNotEvaluated": bool, "items": [GradeItem]}}}` | 同上；`markNotEvaluated(termId)` 在单次 `updateJson` 内保留既有成绩并置 `isNotEvaluated: true` |

### 3.4 学期选择与学校线路 (`term_selector_helper.dart`, `school.dart`)

- **`parseEnrollmentYear(studentId, {now})`**：合法区间 `[currentYear - 15, currentYear + 1]`；取首个连续数字串 `digits`（长 `<2` 或 `==3` 返 `null`）：① 8 位且 `19`/`20` 开头 -> 前 4 位；② 4 位 -> 直接取；③ 10 位本科号 -> 前 2 位 `y2 >= 80 ? 1900+y2 : 2000+y2`；④ 其他 `>=4` 位先试前 4 位再试前 2 位。
- **`filterTerms`**：① 无条件保留/补入 `currentTermId`；② 过滤 `termSemester > 2` (`xqm=16`)；③ 过滤 `< resolvedEnrollmentYear`；④ 过滤 `> maxYear/maxSemester`；⑤ 输入空且已知入学年时逆序生成 `[resolvedEnrollmentYear..maxYear]`。
- **`formatTermPrimaryLabel`**：`offset = termYear - resolvedEnrollmentYear`，`0..4` 映射 `大一..大五 + 上/下/第N学期`，否则 `'$termYear-${termYear+1} 第$semester学期'`。
- **`school.dart`**：`defaultSchool`/`qustProfile`/`qustLines`/`presetSchoolUrls` 仅保留外网可登默认线路 `https://jwglxt.qust.edu.cn/jwglxt`（`青岛科技大学`）；`defaultAcademicPaceHosts = {'jw.cqiivc.com': 1200}` 经 `ScheduleService.paceHosts` 注入协议包。`normalizeSchoolKeyUrl(baseUrl)` 剥首尾空白、转小写并去除末尾 `/`；`buildAccountKey(baseUrl, username)` 构造规范化凭据键；`sameSchool(a, b)` 基于 `normalizeSchoolKeyUrl()` 再剥 `^https?://` 比对。

---

## 4. 排布、校历、调课与工具库

### 4.1 作息表 (`lib/src/timetable.dart`)

- `PeriodGroup`：`morning('上午')` / `afternoon('下午')` / `evening('晚上')`；`defaultSectionCounts = {4, 4, 2}` (`defaultSectionCount = 10`)。
- 约束：`minLessonMinutes = 20`，`maxLessonMinutes = 180`，`maxShortBreakMinutes = 60`，`maxBigBreakMinutes = 120`，`maxTimetables = 20`，`maxSections = 20`。
- 内置 `defaultTimetables()`（均 45m 课 / 5m 小课间 / 上午第 2 节后与下午第 2 节后 20m 大课间）：
  - `'default'`（`'秋冬作息'`，10/1）：`08:30`(510) / `13:30`(810) / `18:00`(1080)
  - `'default-summer'`（`'春夏作息'`，5/1）：`08:30`(510) / `14:00`(840) / `18:30`(1110)
- `activeTimetableAt(tables, today)`：按 `month * 100 + day` 升序取 `<= todayKey` 末项，全大于时回绕取最大月日项（忽略年份）。
- `reconcileSections(sections, counts)`：节数全局生效，按 `PeriodGroup` 逐段裁尾或按「段末节时长 + 5m」补齐。

### 4.2 校历与冲突布局 (`lib/src/term_calendar.dart`)

- `estimateTermStart(term)`：第 1 学期 `mondayOf(year, 9, 1)`，第 2 学期 `mondayOf(year+1, 2, 23)`，第 3 学期 `mondayOf(year+1, 7, 1)`。
- `weekOf(termStart, date)`：`DateTime.utc` 防 DST 误差，早于 `mondayOf(termStart)` 返 `1`。
- `conflictLayout(entries)`：返 `Map<String, ({int index, int total})>`（键 `entry.id`），同天节次相交组按 `id` 字典序分配并列槽位。

### 4.3 路由落稳与后台计算 (`lib/src/route_settled.dart`)

- `runInBackground<T>`：生产 (`WidgetsFlutterBinding`) 与纯 Dart 单测用 `Isolate.run`；Web (`kIsWeb`) 或 `flutter_test` (`is! WidgetsFlutterBinding`) 降级 `Future.microtask`。
- `peekModalRoute(context)`：以无订阅 `BuildContext` 包装调用 `ModalRoute.of()`，走 `getInheritedWidgetOfExactType` O(1) 读取且不注册 `_ModalScopeStatus` 依赖（杜绝弹抽屉/弹窗引发下层整页重建）。
- `RouteSettledStateMixin` / `scheduleAfterRouteSettled`：基于 `peekModalRoute(context)`，条件 `!(route?.offstage ?? false) && (animation == null || animation.status == AnimationStatus.completed)`；粘性落稳（pop 不卸载，手势取消返回不提前作废）；`scheduleAfterRouteSettled` 异步任务异常经 `FlutterError.reportError` 上报不再静默吞掉；`isWidgetInBuildPhase()` debug/release 统一判定 `SchedulerPhase.persistentCallbacks`；`RouteActivitySubscription` + `isRouteInteractive()` + `isWidgetInBuildPhase()` 供 `FloatingDock`/`TactileSurfaceButton`/`AppMenuScope` 共用。

---

## 5. 持久化与安全存储

### 5.1 `Preferences` (`app_prefs.json`) Schema 18 全字段表 (`lib/src/preferences_repository.dart`)

`const int preferencesSchema = 18;`

| JSON 键 | 类型 | 默认值 | 范围 / 归一化 | 迁移与契约 |
| :--- | :--- | :--- | :--- | :--- |
| `schema` | `int` | `18` | 固定写出 `18` | Schema 15 覆写模型 + Schema 16 `autoFitCellHeight` + Schema 17 `showExamsInSchedule` + Schema 18 `themeMode` |
| `termStarts` | `Map<String,String>` | `{}` | `termId -> ISO8601` | 手动校准过的学期第 1 周周一 |
| `sectionCounts` | `Map<String,int>` | `{morning:4, afternoon:4, evening:2}` | `clampCounts`: 单段 `0..20`，总和 `1..20`（全 0 回退 4/4/2） | 兼容旧整数键 `sectionCount` 按 `splitCounts` 迁移 |
| `customSchools` | `List<String>` | `[]` | `_normalizeCustomSchools`: 过滤空串与 `presetSchoolUrls`，`sameSchool` 去重 | `Preferences.schools` 动态拼接 `[...presetSchoolUrls, ...customSchools]` |
| `customSchool` | `String` | `''` | `_normalizeCustomSchool`: 与 `defaultSchool.baseUrl` 同源归为 `''` | 空串时 `currentSchool` 返 `defaultSchool.baseUrl`；删当前自定义校或切回默认归 `''` |
| `lastAccounts` | `Map<String,String>` | `{}` | `baseUrl -> studentId`（`sameSchool` 匹配，`setIdentityOf` 移至末尾） | Schema 7：冷启动 `accountKey` 依据；`latestAccount` 供 `loginPrefillUsername`（`username`→`accountOf`→`latestAccount`）预填学号 |
| `lastStudentNames` | `Map<String,String>` | `{}` | `baseUrl -> studentName`（`sameSchool` 匹配） | Schema 13：冷启动免联网展示姓名 |
| `showTeacher` | `bool` | `true` | `bool` | 格子显示教师 |
| `showLocation` | `bool` | `true` | `bool` | 格子显示地点 |
| `cellHeight` | `double` | `60.0` (`defaultCellHeight`) | `clampCellHeight`: `50.0..120.0` (`minCellHeight..maxCellHeight`) | 单节行高（逻辑像素） |
| `autoFitCellHeight` | `bool` | `false` (`defaultAutoFitCellHeight`) | `bool` | Schema 16：课表格子高度自动铺满一屏（由 `clearHeight / rows` 动态计算并保底 `minCellHeight`） |
| `courseTextScale` | `double` | `1.0` (`defaultCourseTextScale`) | `clampCourseTextScale`: `0.8..1.4` (`minCourseTextScale..maxCourseTextScale`) | 卡片字号倍率 |
| `autoRefresh` | `bool` | `true` | `bool` | Schema 5：冷启动/回前台数据静默同步（并行课表与学业） |
| `autoRefreshIntervalMinutes` | `int` | `180` (`defaultAutoRefreshIntervalMinutes`) | `clampAutoRefreshIntervalMinutes`: `60..1440` | Schema 5：数据静默同步最小间隔（分） |
| `reschedules` | `List<Map>` | 省略（迁移清空后不写出） | `LegacyRescheduleRule.fromJson` | Schema 5 历史只读字段：冷启动一次性无损迁移至分桶 `ScheduleOverlay` 后清空 |
| `showScheduleRemarks` | `bool` | `false` (`defaultShowScheduleRemarks`) | `bool` | Schema 6：底部实践/其他备注（默认关闭） |
| `showExamsInSchedule` | `bool` | `true` (`defaultShowExamsInSchedule`) | `bool` | Schema 17：周课表与本周桌面小组件显示考试（默认开启，变更仅发单次 `appearanceNotifier` + `showExamsInScheduleNotifier`，不触发 `prefsNotifier`） |
| `themeMode` | `String` | `'system'` (`AppThemeMode.system`) | `AppThemeMode.parse`: `'system'`\|`'light'`\|`'dark'` | Schema 18：应用主题模式（默认跟随系统，缺字段/脏值回退 `'system'`；变更同步通知 `themeModeNotifier` 与 `prefsNotifier`） |
| `reminderEnabled` | `bool` | `false` | `bool` | Schema 9：课前提醒开关（默认关） |
| `reminderLeadMinutes` | `int` | `10` (`defaultReminderLeadMinutes`) | `clampReminderLead`: `1..60` | Schema 9：提前提醒分钟 |
| `reminderStyle` | `String` | `'banner'` (`ReminderStyle.banner`) | `ReminderStyle.parse`: `'banner'`\|`'fluid'` | Schema 10：横幅 / 流体云 |
| `selectedUpdateProxy` | `String` | `'https://gh-proxy.org'` (`defaultUpdateProxyUrl`) | 兼容旧键 `updateProxyUrl`；`''` 为直连（真源归 `update_models.dart`，由 `preferences_repository.dart` 再导出） | Schema 12：当前更新代理 |
| `customUpdateProxies` | `List<String>` | `[]` | 过滤空串与 `presetUpdateProxies`（`update_models.dart`） | Schema 12：自定义代理（删当前选中回退默认） |
| `autoCheckUpdate` | `bool` | `true` (`defaultAutoCheckUpdate`) | `bool` | Schema 12：启动自动检查应用新版本 |
| `widgetConfig` | `Map<String,dynamic>` | `DesktopWidgetConfigSet.defaults()` | 按 `DesktopWidgetKind` (`today`/`week`/`next`) 存储 | Schema 14：桌面小组件样式（见 [`WIDGET.md`](../subsystems/WIDGET.md)） |
| `timetables` | `List<Map>` | `[defaultTimetable(), defaultSummerTimetable()]` | `_withBuiltinSummerTable` 自动补春夏表；上限 20，传空抛 `ArgumentError` | 作息时间表列表（至少 1 张） |
| `quickSetup` | `Map<String,dynamic>?` | `null`（未保存不写出） | `QuickSetup.fromJson` | 快捷作息参数记忆 |

### 5.2 `SafeJsonFile` (`lib/src/safe_json_file.dart`)

- `isolateJsonDecodeThreshold = 128 * 1024`（`>= 128KB` 走 `Isolate.run(() => jsonDecode(rawText))`，中小缓存原地解码免冷启动 Isolate 创建开销）。
- **锁键归一化**：`SafeJsonFile.normalizeLockKey()` 在 Windows 下统一反斜杠、折叠冗余分隔符并转小写，防止同文件不同路径写法并发冲突；`Preferences` 在实例生命周期内复用单个 `SafeJsonFile`。
- **单次 fsync 原子写入 (`_writeEncodedLocked`)**：① 仅写 `${path}.tmp` (`flush: true`) 一次；② `keepBackup == true` 且主文件存在时，若匹配进程内已验证签名（`size` + `modifiedMicros`）直接元数据重命名 `file -> .bak`（零重读/零解码/零二次 fsync），否则兜底解析校验（主文件已坏则跳过轮转，保护旧 `.bak`）；③ 原子改名 `${path}.tmp -> file` 并更新已验证签名，若替换失败且已轮转则尝试从 `.bak` 还原，`finally` 清 `.tmp`。
- **读取自愈 (`_readLocked`)**：主文件缺失/解析失败/`isValid == false` 时尝试 `.bak`；`.bak` 完好则经 `.tmp` 覆写修复主文件、记录已验证签名并返 `SafeJsonReadResult(data, recoveredFromBackup: true)`；均坏返 `SafeJsonReadResult(data: null, hadUnrecoverableCorruption: true)`。

### 5.3 凭据与会话仓库 (`credentials_repository.dart`, `session_repository.dart`)

- **`SecureCredentialStore`**：`FlutterSecureStorage` v11（Android `EncryptedSharedPreferences + Tink + Keystore` / Windows `DPAPI`）。`credentialStoreKey(accountKey)` 派生 `'zf_pw_' + sha256(utf8(accountKey)).hex`（密码存该键，用户名存 `#u` 后缀）。解密异常 `get()` 捕获返 `null`。
- **`FileSessionRepository`**：委托 `FileCookieStorage('${supportDir.path}/zf-session.json')`，同具路径串行、写合并、`>=16KB` Isolate 解码、`.tmp` 原子替换，非 Windows 写入后 `chmod 600`。

---

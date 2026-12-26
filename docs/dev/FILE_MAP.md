# 全量文件与符号地图 (`docs/dev/FILE_MAP.md`)

> 基准路径：`qustschedule/`。增删改文件路径同步本表（`test/architecture_guard_test.dart` 双向校验）。

## 一、Flutter 主工程 (`lib/`)

### 1.1 入口与主题
| 文件 | 核心导出 | 职责 |
|---|---|---|
| [`lib/main.dart`](../../lib/main.dart) | `main()`, `CourseApp`, `_AppShell`, `pageForStatus()` | 根入口；并行 `loadAppVersion()`；监听 `themeModeNotifier` 切换浅/深/跟随系统主题并经 `_PlatformChromeSync` 同步 Android 系统栏与 Windows 标题栏；经 `routeWrapper` 注入 `AppMenuScope`；`boot()` 前挂 `ReminderService`/`DesktopWidgetService`（仅 Android）；仅听 `routeNotifier`/`hints`；`onShow` 60s 冷却 + 600ms 延迟兜底同步 |
| [`lib/theme/app_theme.dart`](../../lib/theme/app_theme.dart) | `AppRadius`, `AppColors`, `RouteTransitionWrapper`, `buildLightTheme()`, `buildDarkTheme()`, `buildSystemUiOverlayStyle()`, `AppScrollBehavior` | M3 浅/深双主题（深色柔和炭黑 `#0F1116` + 卡片 `#1A1D24`）；5 级圆角；25 语义色（`light`/`dark`）；系统栏样式；`_SlideTransitionsBuilder` (260ms/240ms + 可注入 `routeWrapper`) |
| [`lib/theme/course_palette.dart`](../../lib/theme/course_palette.dart) | `CourseColor`, `CoursePalette` (`exam`, `darkExam`, `ofContext`, `examOfContext`) | 9 组浅/深课程色板与浅/深考试语义色；委托 `courseColorIndex()` 与 `WidgetThemeResolver.kt` 同构 |
| [`lib/theme/zh_localizations.dart`](../../lib/theme/zh_localizations.dart) | `kZhLocalizationsDelegates`, `ZhMaterialLocalizations`, `ZhCupertinoLocalizations` | 轻量简体中文 Material/Cupertino 本地化代理（替代 `flutter_localizations` 119 语种表，首帧同步） |

### 1.2 状态控制器 (`lib/src/app_model.dart`, `lib/src/state/`)
| 文件 | 核心导出 | 职责 / 通知源 |
|---|---|---|
| [`lib/src/app_model.dart`](../../lib/src/app_model.dart) | `AppModel`, `AppStatus` | 纯容器与跨控制器协调器（非 `ChangeNotifier`、零 1:1 透传）；直持 `updateFlow`；管 `routeNotifier`、`boot()`、登录/切校/登出、`onAppShown()`、`syncSilently()` |
| [`lib/src/state/auth_session_controller.dart`](../../lib/src/state/auth_session_controller.dart) | `AuthSessionController`, `PendingSchoolSwitch` | `ChangeNotifier`：`ScheduleService`、`authEpoch`、切校回滚事务、`schoolBaseUrl`、`loginPrefillUsername`、`buildAccountKey`、身份快照、验证码 `Completer`、脱敏日志 |
| [`lib/src/state/schedule_controller.dart`](../../lib/src/state/schedule_controller.dart) | `ScheduleController`, `WeekNotifier` | `Schedule`/`Terms`/`week`/`maxWeek`/`termStart`、统一投影缓存（`resolvedWeekFor`、`previewDay`/`hasCourseOnDate` 复用、`_dataMaxPeriod` 缓存、`timetableVersion` 失效、`setCurrentTermExams`、`runOverlayBatch`）；`weekNotifier`、`refreshingNotifier` |
| [`lib/src/state/schedule_overlay_controller.dart`](../../lib/src/state/schedule_overlay_controller.dart) | `ScheduleOverlayController` | 按 `(accountKey, termId)` 分桶的用户变更层控制器（空 `termId` 拦截、失败回滚与 `onStorageError` 告警） |
| [`lib/src/state/academic_controller.dart`](../../lib/src/state/academic_controller.dart) | `AcademicController` | `academic`：考试/成绩/记忆化 `gradeStats`/未评教/`_academicLoadSeq`/单向 `syncScheduleContext` & `setSessionBlocked` & `fetchedTermsNotifier`/静默差量 |
| [`lib/src/state/term_schedule_controller.dart`](../../lib/src/state/term_schedule_controller.dart) | `TermScheduleController` | `termSchedule`：其他学期只读课表查询（历史/当前/未来学期、当前学期零网秒显、按 `termId` 分桶缓存、`_loadSeq` 防串台、与主课表严格隔离） |
| [`lib/src/state/preferences_controller.dart`](../../lib/src/state/preferences_controller.dart) | `PreferencesController` | `prefsNotifier` + `appearanceNotifier` + `showExamsInScheduleNotifier` + `themeModeNotifier`：`Preferences`、`activeSections` 缓存 + `timetableVersion`、旧调课一次性只读迁移、`setShow*` 单次外观通知、`setThemeMode` 独立主题通知、滑块 300ms 草稿（`dispose()` 清理不落盘）、`preferencesLoaded` 门控 |
| [`lib/src/state/hint_notice_controller.dart`](../../lib/src/state/hint_notice_controller.dart) | `HintNoticeController`, `HintScope` | `hints`：三通道气泡 (`global`/`schedule`/`academic`)、存储告警与统一 `humanizeError`/`describeError`/`isReloginRequired` |

### 1.3 服务、领域模型与原生桥接 (`lib/src/`)
| 文件 | 核心导出 | 职责 |
|---|---|---|
| [`lib/src/schedule_service.dart`](../../lib/src/schedule_service.dart) | `ScheduleService` | 课表/学期抓取；10s 超时；按 `termId` 分桶 `_inFlightByTerm`；`_createClient`/`ensureIdentity` 跨 `await` 版本校验；`_reloginFlight` 单飞锁；10m×3 达阈值即刻熔断；`readSavedCredentials()`/`_fallbackAccountKeys()` |
| [`lib/src/schedule_cache.dart`](../../lib/src/schedule_cache.dart) | `ScheduleCache`, `File/InMemory/LateScheduleCache`, `CachedSchedule` | `zf-schedule-cache.json` (`SafeJsonFile`) 与共享 `scheduleToJson`/`scheduleFromJson` |
| [`lib/src/term_schedule_cache.dart`](../../lib/src/term_schedule_cache.dart) | `TermScheduleCache`, `File/InMemory/LateTermScheduleCache`, `CachedTermSchedule` | 按 `termId` 分桶的 `zf-term-schedules-cache.json` 多学期课表缓存（按 `baseUrl` 校验学校） |
| [`lib/src/academic_service.dart`](../../lib/src/academic_service.dart) | `AcademicService`, `GradeStats`, `GradeSortField`, `sortGrades()`, `AcademicSyncSummary`, `summarizeAcademicSyncChanges()` | 考试/成绩抓取、未评教保历史成绩、静默同步、加权 GPA、成绩字段排序与学业变动摘要 |
| [`lib/src/academic_cache.dart`](../../lib/src/academic_cache.dart) | `ExamCache`, `GradesCache` (`markNotEvaluated`), `File/InMemory/Late*Cache`, `CachedTerm*` | 按 `termId` 分桶的 `zf-exam-cache.json` / `zf-grades-cache.json`（单次原子更新 + 无关学期原始透传） |
| [`lib/src/term_selector_helper.dart`](../../lib/src/term_selector_helper.dart) | `parseEnrollmentYear()`, `estimateCurrentAcademicYear()`, `advanceRegularTerm()`, `isFutureTerm()`, `isFutureTermId()`, `filterTerms()`, `resolveSemesterCode()`, `formatTermPrimaryLabel()` | 10 位学号推导入学年、学期过滤（支持 `futureSemesters` 未来学期推演）与文案映射 |
| [`lib/src/term_course_grouper.dart`](../../lib/src/term_course_grouper.dart) | `GroupedCourseSlot`, `GroupedTermCourse`, `TermCourseSummary`, `groupTermCourses()`, `TermCourseSortField`, `sortTermCourses()`, `compareCourseNature()`, `compareExamMethod()`, `courseNatureComparator()`, `examMethodComparator()` | 纯 Dart 按课程号归类聚合学期课程、考核方式分布、总学分统计与多字段结构化排序 |
| [`lib/src/backends.dart`](../../lib/src/backends.dart) | `ScheduleBackend`, `ZfBackend`, `defaultBackendFactory` | 教务客户端抽象（供测试替身注入） |
| [`lib/src/school.dart`](../../lib/src/school.dart) | `SchoolProfile`, `qustProfile`, `qustLines`, `presetSchoolUrls`, `defaultSchool`, `defaultAcademicPaceHosts`, `schoolLabel()`, `sameSchool()`, `normalizeSchoolKeyUrl()`, `buildAccountKey()` | 默认教务线路、站点降频配置、URL 规范化与凭据键拼接 |
| [`lib/src/timetable.dart`](../../lib/src/timetable.dart) | `PeriodGroup`, `SectionTime`, `BigBreak`, `Timetable`, `QuickSetup`, `buildSections()`, `activeTimetableAt()`, `reconcileSections()`, `sectionOfPeriod()`, `sectionStartMinutes()`, `sectionEndMinutes()` | 多套作息表按生效日循环切换与节次时间推导 |
| [`lib/src/term_calendar.dart`](../../lib/src/term_calendar.dart) | `dayOnly()`, `dateAtMinutes()`, `mondayOf()`, `strictWeekOf()`, `weekOf()`, `dateOf()`, `termStartFromWeek()`, `estimateTermStart()`, `conflictLayout()` | `DateTime.utc` 校历换算与冲突分栏 |
| [`lib/src/course_text.dart`](../../lib/src/course_text.dart) | `roomOnly()` | 地点短名清洗（剥离校区前缀） |
| [`lib/src/formatted_text.dart`](../../lib/src/formatted_text.dart) | `FormattedSegmentKind`, `FormattedSegment`, `parseFormattedSegments()` | 纯 Dart 行内富文本分词（支持 Isolate） |
| [`lib/src/stable_hash.dart`](../../lib/src/stable_hash.dart) | `coursePaletteColorCount`, `fnv1a32()`, `fnv1a32Hex()`, `courseColorIndex()` | 纯 Dart FNV-1a 32 位哈希与 9 色板索引 |
| [`lib/src/route_settled.dart`](../../lib/src/route_settled.dart) | `runInBackground()`, `peekModalRoute()`, `scheduleAfterRouteSettled()`, `RouteSettledHandle`, `RouteSettledStateMixin`, `isRouteInteractive()`, `isRouteCovered()`, `isWidgetInBuildPhase()`, `RouteActivitySubscription` | 无订阅路由查询（零 `_ModalScopeStatus` 泄漏）、路由落稳协调与异常上报、路由活跃度/覆盖判定唯一源及后台 Isolate 卸载 |
| [`lib/src/background_isolate_io.dart`](../../lib/src/background_isolate_io.dart) | `runIsolateComputation()` | VM `Isolate.run` 实现 |
| [`lib/src/background_isolate_stub.dart`](../../lib/src/background_isolate_stub.dart) | `runIsolateComputation()` | 非 VM 环境 `Future.microtask` 降级 |
| [`lib/src/safe_json_file.dart`](../../lib/src/safe_json_file.dart) | `SafeJsonFile` (`normalizeLockKey`), `SafeJsonReadResult`, `TermJsonFileStore`, `isolateJsonDecodeThreshold` (128KB) | Windows 归一化路径串行锁 + 待写合并 + 单次 `flush` `.tmp`/`.bak` 原子自愈 + `>=128KB` Isolate 解码 + 按学期分桶读穿缓存 |
| [`lib/src/debounced_sync_queue.dart`](../../lib/src/debounced_sync_queue.dart) | `DebouncedSyncQueue` | 通用防抖 + 单飞串行队列 + 取消屏障同步调度器（供提醒与桌面小组件共享） |
| [`lib/src/preferences_repository.dart`](../../lib/src/preferences_repository.dart) | `Preferences`, `AppThemeMode`, `preferencesSchema` (18), `defaultThemeMode`, `LegacyRescheduleRule`, `defaultUpdateProxyUrl`, `presetUpdateProxies`, `setAppearance()` | `app_prefs.json` Schema 18 持久化（含 `themeMode`）、旧 `reschedules` 只读迁移与 `timetableRevision` |
| [`lib/src/credentials_repository.dart`](../../lib/src/credentials_repository.dart) | `SecureCredentialStore` | Keystore / DPAPI 凭据加密存储 |
| [`lib/src/session_repository.dart`](../../lib/src/session_repository.dart) | `SessionRepository`, `File/InMemory/LateSessionRepository` | `zf-session.json` Cookie 快照持久化 |
| [`lib/src/app_version.dart`](../../lib/src/app_version.dart) | `appVersion`, `appVersionFull`, `loadAppVersion()` | 异步解析 `pubspec.yaml` 版本号 |
| [`lib/src/reminder_planner.dart`](../../lib/src/reminder_planner.dart) | `ReminderStyle`, `CourseReminderEvent`, `ReminderPlan`, `planCourseReminders()`, `reminderFingerprint()`, `defaultReminderLeadMinutes` (10) | 14 天课前提醒规划纯函数与 FNV-1a 指纹 |
| [`lib/src/reminder_gateway.dart`](../../lib/src/reminder_gateway.dart) | `ReminderGateway`, `MethodChannelReminderGateway`, `ReminderSyncResult`, `ReminderRuntimeStatus` | `qustschedule/reminder` 通道网关（12 方法 + `dirty` 状态） |
| [`lib/src/reminder_service.dart`](../../lib/src/reminder_service.dart) | `ReminderService` | 监听 `scheduleState`/`routeNotifier`/`prefsNotifier`/`scheduleOverlay`，300ms 防抖 + 单飞队列 + `cancelAll()` 串行同步原生提醒 |
| [`lib/src/widget_style.dart`](../../lib/src/widget_style.dart) | `DesktopWidgetKind`, `WidgetThemeMode`, `WidgetDensity`, `FinishedCourseMode`, `WeekendColumnMode`, `WidgetStylePreset`, `DesktopWidgetStyle`, `DesktopWidgetConfigSet` | 三类小组件样式模型、5 预设与容错 JSON |
| [`lib/src/widget_planner.dart`](../../lib/src/widget_planner.dart) | `WidgetTimelineItem`, `WidgetDayPlan`, `WidgetUpcomingExam`, `WidgetWeekBlock`, `WidgetWeekPlan`, `WidgetSnapshot`, `buildWidgetSnapshot()`, `buildSignedOutWidgetSnapshot()` | 14 天日程/30 天考试/2~3 周网格快照与指纹 |
| [`lib/src/widget_gateway.dart`](../../lib/src/widget_gateway.dart) | `DesktopWidgetGateway`, `MethodChannelDesktopWidgetGateway` | `qustschedule/widget` 通道网关与实例计数监听 |
| [`lib/src/widget_service.dart`](../../lib/src/widget_service.dart) | `WidgetSnapshotInput`, `DesktopWidgetService` | 300ms 防抖 + 单飞队列同步原生小组件与 `livePinnedCounts` |
| [`lib/src/window_theme_gateway.dart`](../../lib/src/window_theme_gateway.dart) | `WindowThemeGateway`, `MethodChannelWindowThemeGateway` | `com.fangzi.qustschedule/window_theme` 通道网关（Windows 标题栏浅/深色动态同步） |

### 1.4 应用内更新（新版本） (`lib/src/updater/`，6 文件)
| 文件 | 核心导出 | 职责 |
|---|---|---|
| [`lib/src/updater/update_flow_controller.dart`](../../lib/src/updater/update_flow_controller.dart) | `UpdateFlowController`, `UpdateFlowStage` | 单弹窗更新状态机、启动自动检查新版本（`checkAutoUpdate`）、后台胶囊、`_downloadEpoch`/`_isTriggeringInstall` 防竞态与注入 `UpdaterGateway` |
| [`lib/src/updater/update_service.dart`](../../lib/src/updater/update_service.dart) | `UpdateService`, `CancelToken` | Releases 检查、代理测速、`>=4MB` 3 线程分片下载与 SHA-256 |
| [`lib/src/updater/update_models.dart`](../../lib/src/updater/update_models.dart) | `UpdateStatus`, `ReleaseInfo`, `ReleaseAsset`, `DownloadProgress`, `ProxyTestResult`, `UpdateCheckResult`, `UpdateProxyPreset`, `defaultUpdateProxyUrl`, `kPresetUpdateProxyEntries`, `presetUpdateProxies`, `normalizeUpdateProxyUrl()`, `displayProxyName()` | 更新数据模型、代理地址归一化与预设代理真源 |
| [`lib/src/updater/updater_gateway.dart`](../../lib/src/updater/updater_gateway.dart) | `UpdaterGateway`, `MethodChannelUpdaterGateway` | 隔离 `AppInstaller` 通道与 `url_launcher` 外部浏览器的网关接口 |
| [`lib/src/updater/app_installer.dart`](../../lib/src/updater/app_installer.dart) | `AppInstaller` | Android APK 安装（`com.fangzi.qustschedule/updater`）；Windows 安装版升级与便携版 `.update_staging` + VBS + `robocopy /E /IS /IT` |
| [`lib/src/updater/version_comparator.dart`](../../lib/src/updater/version_comparator.dart) | `compareSemanticVersions()`, `isVersionNewer()` | 语义化版本与预发布比较 |

### 1.4.1 诊断与存储体检 (`lib/src/diagnostics/`，4 文件)
| 文件 | 核心导出 | 职责 |
|---|---|---|
| [`lib/src/diagnostics/diagnostic_models.dart`](../../lib/src/diagnostics/diagnostic_models.dart) | `DiagnosticEvent`, `DiagLevel`, `DiagnosticCategory`, `HealthStatus`, `HealthCheckItem`, `redactSensitiveText()`, `redactSensitiveMap()`, `redactPersonalIdentifiers()`, `redactPersonalInJson()` | 纯 Dart 诊断数据模型与隐私脱敏纯函数 |
| [`lib/src/diagnostics/diagnostic_controller.dart`](../../lib/src/diagnostics/diagnostic_controller.dart) | `DiagnosticController` (`persistNonErrorEvents`, `flushIfDirty`) | 内存 250 条环形缓冲；正式版仅 `error`/显式刷新/脏态退后台退出写盘 `debug-events.json`；存储体检与文件导出 |
| [`lib/src/diagnostics/diagnostic_collector.dart`](../../lib/src/diagnostics/diagnostic_collector.dart) | `DiagnosticSnapshot`, `collectDiagnosticSnapshot()`, `evaluateHealthChecks()`, `encodePrettyJson()` | 单一真源快照采集器，同时驱动调试页 UI、自动健康体检与脱敏 JSON 诊断包导出 |
| [`lib/src/diagnostics/file_export_gateway.dart`](../../lib/src/diagnostics/file_export_gateway.dart) | `FileExportResult`, `FileExportGateway`, `MethodChannelFileExportGateway` | `qustschedule/file_export` 通道网关（Android SAF 自选保存） |

### 1.4.2 统一课表变更与投影引擎 (`lib/src/schedule_engine/`，5 文件)
| 文件 | 核心导出 | 职责 |
|---|---|---|
| [`lib/src/schedule_engine/schedule_overlay.dart`](../../lib/src/schedule_engine/schedule_overlay.dart) | `ScheduleOverlay`, `CustomCourse`, `DayOverrideRule`, `DayOverrideMode`, `CoursePatch`, `LessonPatch`, `OriginAnchor`, `LessonSnapshot`, `SyncConflictRecord`, `SyncConflictKind`, `courseUidOf()` | 纯 Dart 用户变更层模型、稳定课程身份与三方合并基准快照 |
| [`lib/src/schedule_engine/dirty_sync_guard.dart`](../../lib/src/schedule_engine/dirty_sync_guard.dart) | `DirtySyncVerdict`, `DirtySyncDecision`, `evaluateDirtySync()` | 纯 Dart 脏同步熔断器（空表/骤降保护） |
| [`lib/src/schedule_engine/sync_reconciler.dart`](../../lib/src/schedule_engine/sync_reconciler.dart) | `SyncReconcileResult`, `ScheduleSyncSummary`, `reconcileScheduleSync()`, `summarizeScheduleSyncChanges()`, `resolveConflictKeepUser()`, `resolveConflictAcceptRemote()`, `resolveConflictConvertToCustom()`, `resolveShadowDuplicate()` | 纯 Dart 原子展开三方合并、课表同步变动摘要与冲突决策引擎 |
| [`lib/src/schedule_engine/projection_engine.dart`](../../lib/src/schedule_engine/projection_engine.dart) | `ResolvedWeekView`, `ResolvedCourseItem`, `OverlapCluster`, `DayBannerInfo`, `DayPreviewSummary`, `ProjectedExam`, `ProjectedDayCourse`, `ScheduleDayProjector`, `LegacyRescheduleRule`, `projectScheduleWeek()`, `projectRawScheduleWeek()`, `projectExamsForWeek()`, `summarizeDayFromWeekView()`, `projectDayPreview()`, `migrateLegacyReschedules()` | 纯 Dart 5 阶段统一课表/考试投影、跨日时间戳投影缓存、纯教务原始周投影、叠卡聚类与旧调课一次性迁移引擎 |
| [`lib/src/schedule_engine/schedule_overlay_store.dart`](../../lib/src/schedule_engine/schedule_overlay_store.dart) | `ScheduleOverlayStore`, `FileScheduleOverlayStore`, `InMemoryScheduleOverlayStore`, `LateScheduleOverlayStore` | 按 `(accountKey, termId)` 分桶的 `SafeJsonFile` 变更层仓库 |

### 1.5 页面层 (`lib/pages/`，21 模块 + 4 调试 part)
| 文件 | 核心组件 / 导出 | 职责 |
|---|---|---|
| [`lib/pages/home_shell.dart`](../../lib/pages/home_shell.dart) | `HomeShell` | 课表/学业/设置三页横向轨道外壳（零 `SnapshotWidget`、静止期非当前页 `Offstage`、`DockRegionScope` + `PageInteractionScope` + 页级 `AppMenuScope`） |
| [`lib/pages/schedule_page.dart`](../../lib/pages/schedule_page.dart) | `SchedulePage` | 周视图课表主页、`WeekPagerController`、顶栏菜单与回本周按钮 |
| [`lib/pages/academic_page.dart`](../../lib/pages/academic_page.dart) | `AcademicPage`, `formatExamTimeLabel()`, `sortAcademicExams()` | 学业概览（`SliverList.builder`、考试倒计时、GPA、成绩列表） |
| [`lib/pages/appearance_sheet.dart`](../../lib/pages/appearance_sheet.dart) | `showAppearanceSheet()` | 外观调节抽屉（格高/字号/字段开关） |
| [`lib/pages/reschedule_page.dart`](../../lib/pages/reschedule_page.dart) | `ReschedulePage` | 按日期调课管理 |
| [`lib/pages/settings_page.dart`](../../lib/pages/settings_page.dart) | `SettingsPage` | 课表作息、外观主题模式（跟随系统/浅色/深色）、条件导入 Android 专属设置区、账号、关于与更新 |
| [`lib/pages/android_settings_section.dart`](../../lib/pages/android_settings_section.dart) | `buildAndroidSettingsSection()` | Android 专属设置卡片（课程提醒/桌面小组件入口与电池/闹钟/自启动权限检查，通过 `if (qust.no_android_ui)` 条件导入在 Windows 剥离） |
| [`lib/pages/android_settings_section_stub.dart`](../../lib/pages/android_settings_section_stub.dart) | `buildAndroidSettingsSection()` | 桌面端空桩实现（`--dart-define=qust.no_android_ui=true` 静态裁除 Android 专属 UI） |
| [`lib/pages/timetable_list_page.dart`](../../lib/pages/timetable_list_page.dart) | `TimetableListPage` | 多套作息表管理与快捷生成 |
| [`lib/pages/timetable_edit_page.dart`](../../lib/pages/timetable_edit_page.dart) | `TimetableEditPage` | 单张作息表草稿编辑 |
| [`lib/pages/school_address_page.dart`](../../lib/pages/school_address_page.dart) | `SchoolAddressPage` | 默认线路与自定义教务地址管理 |
| [`lib/pages/term_schedule_page.dart`](../../lib/pages/term_schedule_page.dart) | `TermSchedulePage`, `kOtherTermFutureSemesters` | 其他学期课表只读二级页（支持未来学期选择、无日期周课表与按课程号归类+考核方式筛选+多字段排序课程清单） |
| [`lib/pages/login_page.dart`](../../lib/pages/login_page.dart) | `LoginPage` | 教务登录（支持高级切线） |
| [`lib/pages/captcha_page.dart`](../../lib/pages/captcha_page.dart) | `CaptchaPage` | 验证码输入（固定浅色画布） |
| [`lib/pages/reminder_page.dart`](../../lib/pages/reminder_page.dart) | `ReminderPage` | Android 课程提醒配置、测试与诊断 |
| [`lib/pages/widget_settings_page.dart`](../../lib/pages/widget_settings_page.dart) | `WidgetSettingsPage`, `computeWidgetSettingsSnapshots()` | Android 小组件配置、同构预览、60s 回前台冷却与一键固定 |
| [`lib/pages/debug_page.dart`](../../lib/pages/debug_page.dart) | `DebugPage` | 4 页签诊断中心外壳与脱敏导出抽屉（Q4=A 正式版隐藏破坏性按钮；分 `part`：`lib/pages/debug/debug_overview_tab.dart`, `lib/pages/debug/debug_network_tab.dart`, `lib/pages/debug/debug_data_tab.dart`, `lib/pages/debug/debug_system_tab.dart`） |
| [`lib/pages/about_page.dart`](../../lib/pages/about_page.dart) | `AboutPage`, `LicenseTextPage` | 关于页与 GPL-3.0 协议全文 |
| [`lib/pages/changelog_page.dart`](../../lib/pages/changelog_page.dart) | `ChangelogPage` | 更新日志（后台 Isolate 解析 `CHANGELOG.md`） |
| [`lib/pages/update_dialog.dart`](../../lib/pages/update_dialog.dart) | `showUpdateDialog()`, `showDownloadProgressDialog()` | 单弹窗更新全流程 |
| [`lib/pages/update_proxy_page.dart`](../../lib/pages/update_proxy_page.dart) | `UpdateProxyPage` | 加速代理选择、自定义与并发测速 |

### 1.6 通用组件 (`lib/widgets/`，26 个)
| 文件 | 核心导出 | 职责 |
|---|---|---|
| [`lib/widgets/motion_primitives.dart`](../../lib/widgets/motion_primitives.dart) | `MutableDoubleAnimation`, `rubberBandDelta()`, `triggerSelectionHaptic()` | 灵动交互叶原语（无 rebuild 标量动画、指数阻尼橡皮筋与移动端轻触震动，供 Dock/按钮/菜单/滑块共享） |
| [`lib/widgets/interaction_scope.dart`](../../lib/widgets/interaction_scope.dart) | `DockHitRegion`, `DockRegionRegistry`, `DockRegionScope`, `MenuDragHandoff`, `MenuAnchorHandle`, `PageInteractionController`, `PageInteractionScope` | Dock/按钮/菜单三组件显式局部协作契约（零全局可变单例、单点路由活跃与覆盖 `routeCoveredListenable` 门控） |
| [`lib/widgets/floating_dock.dart`](../../lib/widgets/floating_dock.dart) | `FloatingDock`, `FloatingDockState`, `FloatingDockItem`, `FloatingDockMetrics` | 底部悬浮导航栏（单 `Ticker` 物理引擎、Q1=A 全圆角 `RRect` 透镜、静态底板阴影独立缓存、`DockHitRegion` 与响应式 `InheritedNotifier` 高度） |
| [`lib/widgets/tactile_button.dart`](../../lib/widgets/tactile_button.dart) | `TactileAppBar`, `TactileSurfaceScope`, `TactileSurfaceButton`, `TactileIconButton`, `TactileBackButton`, `TactileActionButton`, `TactileOptionPill` | 单 `Ticker` 懒物理触感体系（无描边轻柔阴影 + `TactileSurfaceScope` 四层合绘消除相邻阴影压盖、`MenuAnchorHandle`/`PageInteractionScope` 接入、去双层 Material 按钮与单一语义选项胶囊） |
| [`lib/widgets/app_menu.dart`](../../lib/widgets/app_menu.dart) | `AppMenuScope`, `AppMenuScopeController`, `AppMenuItem`, `showAppMenu()`, `RenderMenuMorphBox`, `isRouteActiveForAppMenu()` | 单阶段布局、单 `Ticker` 七通道引擎、同按钮原地反转、固定 sigma 解析式 RRect 阴影、单 `RepaintBoundary` 与零全局单例锚定菜单 |
| [`lib/widgets/app_bottom_sheet.dart`](../../lib/widgets/app_bottom_sheet.dart) | `showAppConfirmDialog()`, `showAppModalBottomSheet()`, `ScrollableBottomSheetFrame` | 统一二次确认对话框与圆角底部弹窗容器 |
| [`lib/widgets/app_snack_bar.dart`](../../lib/widgets/app_snack_bar.dart) | `AppSnackBarType`, `buildAppSnackBar()`, `showAppSnackBar()` | 浅色悬浮胶囊提示条 |
| [`lib/widgets/calibrate_sheet.dart`](../../lib/widgets/calibrate_sheet.dart) | `showCalibrateSheet()` | 学期周次校准底部抽屉（供课表页与设置页共享） |
| [`lib/widgets/course_tile.dart`](../../lib/widgets/course_tile.dart) | `CourseBlock`, `CourseBlockStyleSpec`, `CourseBlockLayoutSnapshot` | 课表卡片（周级样式上提 + 常见分支树拍平 + `TextPainter` 求解器 + 1536 方案 LRU / 1024 字段测量缓存 + 空闲预热 + 叠卡与同步冲突徽标） |
| [`lib/widgets/course_detail_sheet.dart`](../../lib/widgets/course_detail_sheet.dart) | `showEntryDetails()`, `showResolvedCourseDetails()`, `showGroupedCourseDetails()`, `showReadOnlyOverlapSheet()`, `showExamDetails()`, `resolveOfficialBase()`, `resolveOfficialCourseBase()`, `compressWeeks()` | 课程/归类课程/只读重叠/考试详情（含考核方式与课程性质）、教务原课单/多时段基线解析与原地编辑/隐藏/还原底部抽屉 |
| [`lib/widgets/course_editor_sheet.dart`](../../lib/widgets/course_editor_sheet.dart) | `showOfficialCourseEditorSheet()`, `showCustomCourseEditorSheet()`, `SchedulePillSwitch` | 统一课程编辑抽屉（单次/整门课切换、节次快捷胶囊、分帧周次冲突预热、无障碍 `Semantics` 与动态行高、自建课/日程） |
| [`lib/widgets/overlap_and_conflict_sheets.dart`](../../lib/widgets/overlap_and_conflict_sheets.dart) | `showOverlapClusterSheet()`, `showDayOverrideEditorSheet()`, `showSyncConflictCenterSheet()` | 重叠叠卡选择器（支持置顶）、放假/整天调课编辑抽屉（复用缓存且无 14 天截断）、数据同步冲突三方对照决策抽屉（窄订阅 + `ListView.builder`） |
| [`lib/widgets/semester_calendar_picker.dart`](../../lib/widgets/semester_calendar_picker.dart) | `showSemesterDatePicker()` | 带学期周次与按月缓存有课圆点的月历选择抽屉（无障碍 `Semantics` 与动态行高） |
| [`lib/widgets/week_pager.dart`](../../lib/widgets/week_pager.dart) | `WeekPager`, `WeekPagerController` | 逻辑周次与物理槽位解耦的虚拟轨道翻页容器（单 `Ticker` 懒物理引擎、手势单页/1/3 阈值/连滑、跨多周轻量掠过页 + 极轻页缘边影、离屏 `Offstage` 隔离与错峰单帧挂邻页） |
| [`lib/widgets/desktop_widget_preview.dart`](../../lib/widgets/desktop_widget_preview.dart) | `DesktopWidgetPreview`, `WidgetPreviewSpec`, `PreviewWallpaper`, `samplePreviewClock()`, `buildSampleWidgetSnapshot()` | 与原生零漂移同构的纯 Flutter 小组件预览（6 档量化圆角无描边、零横网格线、统一轴宽/扣减、1–14 节多栏分泳道与下一节课全断点规格） |
| [`lib/widgets/formatted_text_span.dart`](../../lib/widgets/formatted_text_span.dart) | `buildTextSpanFromSegments()`, `buildFormattedTextSpan()` | 更新日志行内富文本 `TextSpan` 拼装（消费 `formatted_text.dart`） |
| [`lib/widgets/page_skeleton.dart`](../../lib/widgets/page_skeleton.dart) | `CardListTransitionPlaceholder`, `DocumentTransitionPlaceholder` | 260ms 路由入场零 Ticker 静态骨架 |
| [`lib/widgets/reminder_permission_tile.dart`](../../lib/widgets/reminder_permission_tile.dart) | `ReminderPermissionTile`, `showReminderGuideToast()` | 权限状态条目与跳设置指路 Toast |
| [`lib/widgets/schedule_grid_shared.dart`](../../lib/widgets/schedule_grid_shared.dart) | `kScheduleTimeColumnWidth`, `WeekBlockPlacement` (`buildScopedOverlapCluster`), `computeWeekBlockPlacements()`, `computeAutoFitScheduleRowHeight()`, `scheduleBlockEntryFromResolved()`, `ScheduleTimeAxisSpec`, `ScheduleWeekPrewarmer`, `ScheduleGridPainter`, `ScheduleFlybyProxy`, `ScheduleRemarksSection` | 主周课表与其他学期课表共享的网格与缓存时间轴合并画笔、两级全学期预热调度器、跨多周轻量 Canvas 掠过页、叠卡排布求解与实践/其他备注卡片组 |
| [`lib/widgets/section_title.dart`](../../lib/widgets/section_title.dart) | `SectionTitle` | 分组小标题 |
| [`lib/widgets/sort_pill_button.dart`](../../lib/widgets/sort_pill_button.dart) | `SortPillButton` | 列表排序选择胶囊与升降序快捷切换（学业页成绩与其他学期课表课程清单共享） |
| [`lib/widgets/status_popup.dart`](../../lib/widgets/status_popup.dart) | `StatusPopup` | 顶栏右侧状态气泡 |
| [`lib/widgets/term_selector_button.dart`](../../lib/widgets/term_selector_button.dart) | `TermSelectorButton` | 顶部学期选择按钮与锚定菜单（学业页与其他学期课表页共享，支持当前/未来标签） |
| [`lib/widgets/time_wheel_picker.dart`](../../lib/widgets/time_wheel_picker.dart) | `showTimeWheel()`, `showTimeRangeWheel()`, `showWeekCalibrationWheel()` | 时间/节数/周次滚轮选择器 |
| [`lib/widgets/ticked_slider_track_shape.dart`](../../lib/widgets/ticked_slider_track_shape.dart) | `TickedSliderTrackShape`, `buildTickedSliderTheme()`, `maybeSliderDefaultHaptic()` | 胶囊刻度滑块轨道与统一主题工厂（含默认值圆环靶点）及移动端归位触觉辅助 |
| [`lib/widgets/changelog_category_badge.dart`](../../lib/widgets/changelog_category_badge.dart) | `ChangelogCategoryBadge` | 更新日志分类徽章 |

---

## 二、协议子包 (`packages/zf_academic/`，纯 Dart)
| 文件 | 核心导出 | 职责 |
|---|---|---|
| [`packages/zf_academic/lib/zf_academic.dart`](../../packages/zf_academic/lib/zf_academic.dart) | 43 项公开纯 Dart 导出 | 按 8 个 `show` 子句收窄导出模型/客户端/凭据/Cookie/加密/错误/URL |
| [`packages/zf_academic/lib/zf_academic_io.dart`](../../packages/zf_academic/lib/zf_academic_io.dart) | `FileCookieStorage`, `DartIoTransport`, `vmZhengfangClient()` | `dart:io` 传输、文件 Cookie 存储与客户端工厂 |
| [`packages/zf_academic/lib/src/zhengfang_client.dart`](../../packages/zf_academic/lib/src/zhengfang_client.dart) | `ZhengfangClient`, `SessionInfo` | 正方登录/验证码/会话检查、课表/考试/成绩请求、`close()`/`dispose()` 幂等释放 |
| [`packages/zf_academic/lib/src/http_client.dart`](../../packages/zf_academic/lib/src/http_client.dart) | `AcademicHttpClient`, `AcademicHttpOptions`, `HttpRequestOptions`, `HttpResponse`, `ImageResponse`, `sniffMimeType()` | Cookie 管理、HTTP→HTTPS 升级、重定向审计、主机降频、脱敏日志 |
| [`packages/zf_academic/lib/src/dart_io_transport.dart`](../../packages/zf_academic/lib/src/dart_io_transport.dart) | `DartIoTransport` | `dart:io` `HttpClient`（禁自动重定向） |
| [`packages/zf_academic/lib/src/cookies.dart`](../../packages/zf_academic/lib/src/cookies.dart) | `CookieStore`, `CookieRecord`, `CookieStoreSnapshot`, `parseSetCookie()` | RFC 6265 解析与 Domain/Path 隔离 |
| [`packages/zf_academic/lib/src/cookie_storage.dart`](../../packages/zf_academic/lib/src/cookie_storage.dart) | `FileCookieStorage` | Cookie 快照文件持久化存储（含写合并屏障与 Isolate 阈控） |
| [`packages/zf_academic/lib/src/credential_store.dart`](../../packages/zf_academic/lib/src/credential_store.dart) | `CredentialStore`, `Credentials`, `InMemoryCredentialStore`, `credentialStoreKey()` | 凭据存储抽象 |
| [`packages/zf_academic/lib/src/crypto.dart`](../../packages/zf_academic/lib/src/crypto.dart) | `zfFormEncryptPassword()`, `zfCasEncryptPassword()`, `rsaEncryptPkcs1()` | 正方 RSA PKCS#1 v1.5 加密 |
| [`packages/zf_academic/lib/src/schedule.dart`](../../packages/zf_academic/lib/src/schedule.dart) | `jsonSchedule()`, `termsFromHtml()`, `tryParseWeeks()`, `maxWeeksOf()` | 课表/周次解析与学期过滤 |
| [`packages/zf_academic/lib/src/academic_query.dart`](../../packages/zf_academic/lib/src/academic_query.dart) | `jsonExams()`, `jsonGrades()`, `jsonGradeBreakdowns()`, `htmlGradeDetails()`, `parseExamTime()` | 考试、成绩与成绩分项（批量 JSON + 单科 HTML）解析 |
| [`packages/zf_academic/lib/src/html.dart`](../../packages/zf_academic/lib/src/html.dart) | `loginForm()`, `detectCaptcha()`, `identity()`, `selectOptions()` | 零 DOM 依赖 HTML 提取器 |
| [`packages/zf_academic/lib/src/respond.dart`](../../packages/zf_academic/lib/src/respond.dart) | `inspectResponse()`, `ResponseDiagnosis`, `ResponseKind`, `listRows()`, `listRowsOrEmpty()`, `requireQueryPage()` | 响应分类诊断（5xx/403/过期/未评教/JSON）与 HTTP 状态码透传 |
| [`packages/zf_academic/lib/src/urls.dart`](../../packages/zf_academic/lib/src/urls.dart) | `parseAcademicAddress()`, `normalizeEndpoints()`, `isAllowedUrl()`, `zfTermParams()`, `calendarTerm()`, `parseTerm()` | URL 规范化、同源白名单、`xnm`/`xqm` 映射 |
| [`packages/zf_academic/lib/src/errors.dart`](../../packages/zf_academic/lib/src/errors.dart) | `AcademicError`, `ErrorCode`, `asAcademicError()` | 23 项标准错误码 |
| [`packages/zf_academic/lib/src/types.dart`](../../packages/zf_academic/lib/src/types.dart) | `Schedule`, `ScheduleEntry`, `Term`, `Terms`, `ExamItem`, `GradeItem`, `GradeComponent`, `CaptchaState`, `RequestLog`, `qustZfEndpoints` | 不可变数据结构与 `N2151` 端点 |
| [`packages/zf_academic/lib/src/util.dart`](../../packages/zf_academic/lib/src/util.dart) | `str()`, `number()`, `field()`, `firstOf()`, `rowKey()` | JSON 提取与 FNV-1a 去重 |
| [`packages/zf_academic/example/secure_storage_flutter.dart`](../../packages/zf_academic/example/secure_storage_flutter.dart) | `FlutterSecureStorageCredentialStore` | `flutter_secure_storage` v11 示例适配器 |

---

## 三、Android 原生 (`android/app/src/main/kotlin/com/fangzi/qustschedule/`，32 文件)
| 模块 | 文件 | 职责 / 专题 |
|---|---|---|
| 入口、公共基类、更新与导出 (4) | `android/app/src/main/kotlin/com/fangzi/qustschedule/MainActivity.kt`, `android/app/src/main/kotlin/com/fangzi/qustschedule/common/BridgeSupport.kt`, `android/app/src/main/kotlin/com/fangzi/qustschedule/updater/AppUpdaterBridge.kt`, `android/app/src/main/kotlin/com/fangzi/qustschedule/export/FileExportBridge.kt` | 4 条 MethodChannel；共享 `SingleThreadWorker`/`BaseMethodBridge`；`RenderMode.surface` + `setZOrderOnTop(true)` + `popSystemNavigator` 热驻留；`UpdaterWorker` 校验 APK + `FileProvider` 安装；`FileExportWorker` + SAF `ACTION_CREATE_DOCUMENT` 自选保存 |
| 课前提醒 (13) | `android/app/src/main/kotlin/com/fangzi/qustschedule/reminder/ReminderBridge.kt`, `android/app/src/main/kotlin/com/fangzi/qustschedule/reminder/ReminderDailyResyncReceiver.kt`, `android/app/src/main/kotlin/com/fangzi/qustschedule/reminder/ReminderFluidRenderer.kt`, `android/app/src/main/kotlin/com/fangzi/qustschedule/reminder/ReminderFluidService.kt`, `android/app/src/main/kotlin/com/fangzi/qustschedule/reminder/ReminderNotifier.kt`, `android/app/src/main/kotlin/com/fangzi/qustschedule/reminder/ReminderPayload.kt`, `android/app/src/main/kotlin/com/fangzi/qustschedule/reminder/ReminderPermissions.kt`, `android/app/src/main/kotlin/com/fangzi/qustschedule/reminder/ReminderReceiver.kt`, `android/app/src/main/kotlin/com/fangzi/qustschedule/reminder/ReminderRestoreReceiver.kt`, `android/app/src/main/kotlin/com/fangzi/qustschedule/reminder/ReminderSamples.kt`, `android/app/src/main/kotlin/com/fangzi/qustschedule/reminder/ReminderScheduler.kt`, `android/app/src/main/kotlin/com/fangzi/qustschedule/reminder/ReminderStore.kt`, `android/app/src/main/kotlin/com/fangzi/qustschedule/reminder/ReminderWorker.kt` | 见 [`REMINDER.md`](subsystems/REMINDER.md) |
| 桌面小组件 (15) | `android/app/src/main/kotlin/com/fangzi/qustschedule/widget/NextClassWidgetProvider.kt`, `android/app/src/main/kotlin/com/fangzi/qustschedule/widget/TodayItemViewBinder.kt`, `android/app/src/main/kotlin/com/fangzi/qustschedule/widget/TodayWidgetProvider.kt`, `android/app/src/main/kotlin/com/fangzi/qustschedule/widget/TodayWidgetService.kt`, `android/app/src/main/kotlin/com/fangzi/qustschedule/widget/WeekGridRemoteViewsBuilder.kt`, `android/app/src/main/kotlin/com/fangzi/qustschedule/widget/WeekGridWidgetProvider.kt`, `android/app/src/main/kotlin/com/fangzi/qustschedule/widget/WidgetBackgroundRenderer.kt`, `android/app/src/main/kotlin/com/fangzi/qustschedule/widget/WidgetBridge.kt`, `android/app/src/main/kotlin/com/fangzi/qustschedule/widget/WidgetContentResolver.kt`, `android/app/src/main/kotlin/com/fangzi/qustschedule/widget/WidgetCoordinator.kt`, `android/app/src/main/kotlin/com/fangzi/qustschedule/widget/WidgetRefreshReceiver.kt`, `android/app/src/main/kotlin/com/fangzi/qustschedule/widget/WidgetRefreshScheduler.kt`, `android/app/src/main/kotlin/com/fangzi/qustschedule/widget/WidgetStore.kt`, `android/app/src/main/kotlin/com/fangzi/qustschedule/widget/WidgetThemeResolver.kt`, `android/app/src/main/kotlin/com/fangzi/qustschedule/widget/WidgetWorker.kt` | 见 [`WIDGET.md`](subsystems/WIDGET.md) |

---

## 四、Windows 桌面壳 (`windows/`)
| 文件 | 职责 |
|---|---|
| [`windows/runner/main.cpp`](../../windows/runner/main.cpp) | `SingleInstance` 互斥锁、旧窗口唤醒置顶与 `show_command` 透传（纯 ASCII，标题 `\uXXXX`） |
| [`windows/runner/flutter_window.cpp`](../../windows/runner/flutter_window.cpp), [`windows/runner/flutter_window.h`](../../windows/runner/flutter_window.h), [`windows/runner/win32_window.cpp`](../../windows/runner/win32_window.cpp), [`windows/runner/win32_window.h`](../../windows/runner/win32_window.h) | Flutter 宿主、活动屏工作区居中、DPI 感知、最小 `360×520`、冷启动读系统暗色 + `com.fangzi.qustschedule/window_theme` 动态同步 `#F6F7F9`/`#0F1116` 标题栏与首帧防闪（纯 ASCII） |
| [`windows/runner/utils.cpp`](../../windows/runner/utils.cpp), [`windows/runner/utils.h`](../../windows/runner/utils.h), [`windows/runner/resource.h`](../../windows/runner/resource.h) | UTF-16/UTF-8 转换、控制台 `stdout`/`stderr` 重定向与 Win32 资源 ID（纯 ASCII） |
| [`windows/runner/Runner.rc`](../../windows/runner/Runner.rc) | 版本与图标资源（**无 BOM UTF-8 + `#pragma code_page(65001)`**） |
| [`windows/runner/CMakeLists.txt`](../../windows/runner/CMakeLists.txt), [`windows/runner/runner.exe.manifest`](../../windows/runner/runner.exe.manifest), [`windows/runner/resources/app_icon.ico`](../../windows/runner/resources/app_icon.ico) | CMake 构建、DPI/OS 清单与图标 |
| [`windows/packaging/setup.iss`](../../windows/packaging/setup.iss) | Inno Setup 6 脚本（**UTF-8 + BOM**，`/AUTOSTART=1`，VC++ x64 `>= 14.40.33810` 校验） |

---

## 五、测试与工程校验 (`test/`, `packages/zf_academic/test/`, `android/app/src/test/`, `tool/`)
| 目录 | 文件清单 | 详情 |
|---|---|---|
| 主工程 `test/` (32 + 6 替身/辅助) | `test/academic_cache_test.dart`, `test/academic_page_test.dart`, `test/academic_service_test.dart`, `test/app_model_test.dart`, `test/architecture_guard_test.dart`, `test/auth_and_shell_widget_test.dart`, `test/credentials_repository_test.dart`, `test/diagnostics_test.dart`, `test/dock_transition_test.dart`, `test/formatted_text_span_test.dart`, `test/page_transition_test.dart`, `test/rebuild_scope_test.dart`, `test/reminder_planner_test.dart`, `test/reminder_service_test.dart`, `test/safe_json_file_test.dart`, `test/schedule_engine_test.dart`, `test/schedule_grid_widget_test.dart`, `test/schedule_menu_and_appearance_widget_test.dart`, `test/schedule_service_test.dart`, `test/settings_and_features_widget_test.dart`, `test/term_calendar_test.dart`, `test/term_course_grouper_test.dart`, `test/term_schedule_controller_test.dart`, `test/term_schedule_page_test.dart`, `test/term_selector_helper_test.dart`, `test/timetable_test.dart`, `test/ui_components_widget_test.dart`, `test/updater_test.dart`, `test/widget_planner_test.dart`, `test/widget_service_test.dart`, `test/widget_settings_page_test.dart`, `test/widget_style_test.dart`, `test/support/fake_backend.dart`, `test/support/fake_file_export_gateway.dart`, `test/support/fake_reminder_gateway.dart`, `test/support/fake_updater_gateway.dart`, `test/support/fake_widget_gateway.dart`, `test/support/widget_test_helpers.dart` | [`TESTING_AND_CI.md`](subsystems/TESTING_AND_CI.md) §1 |
| 协议包 `packages/zf_academic/test/` (8 + 1 替身) | `packages/zf_academic/test/cookies_test.dart`, `packages/zf_academic/test/credential_store_test.dart`, `packages/zf_academic/test/crypto_test.dart`, `packages/zf_academic/test/exams_test.dart`, `packages/zf_academic/test/grades_test.dart`, `packages/zf_academic/test/html_test.dart`, `packages/zf_academic/test/http_client_test.dart`, `packages/zf_academic/test/login_test.dart`, `packages/zf_academic/test/support/synthetic_zf.dart` | [`ZF_ACADEMIC.md`](subsystems/ZF_ACADEMIC.md) §1 |
| Android JVM 单测 (3) | `android/app/src/test/kotlin/com/fangzi/qustschedule/reminder/ReminderLogicTest.kt`, `android/app/src/test/kotlin/com/fangzi/qustschedule/widget/WidgetContentResolverTest.kt`, `android/app/src/test/kotlin/com/fangzi/qustschedule/widget/WidgetStoreAndWeekBuilderTest.kt` | [`TESTING_AND_CI.md`](subsystems/TESTING_AND_CI.md) §1.4.1 |
| 工程脚本与配置 | [`tool/verify.dart`](../../tool/verify.dart), [`.gitattributes`](../../.gitattributes), [`.github/workflows/build-release.yml`](../../.github/workflows/build-release.yml), [`.github/gradle/ci-mirrors.init.gradle.kts`](../../.github/gradle/ci-mirrors.init.gradle.kts) | 本地与 CI 共用统一验证入口、跨平台换行策略、发布流水线与 CI Gradle 镜像初始化脚本 |

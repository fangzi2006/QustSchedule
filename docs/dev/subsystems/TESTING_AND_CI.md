# 测试矩阵、替身规范与 CI 门禁 (docs/dev/subsystems/TESTING_AND_CI.md)

> 覆盖 `test/*`、`packages/zf_academic/test/*`、`tool/verify.dart` 与 `.github/workflows/build-release.yml`。
## 1. L0–L3 测试矩阵、替身与 CI 门禁

### 1.1 L0–L3 分层与执行铁律

| 层级 | 内容 | 目录 / 命令 |
| :---: | :--- | :--- |
| **L0** | 静态门禁（`<15s`） | `dart run tool/verify.dart --lint-only`（涵盖主工程/`tool/`/`zf_academic` 及 `example` 格式与静态分析）；日常快检用 `dart run tool/verify.dart --quick`（额外跑 `architecture_guard_test.dart`，含 Windows C4819/BOM 校验） |
| **L1** | 协议与纯算法单测 | `packages/zf_academic/test/*_test.dart`（9 文件）+ 主工程纯算法/静态守卫 12 文件 + Android Kotlin JVM 单测 3 文件（`dart run tool/verify.dart --tests-only`，默认按 CPU 自动并发，可用 `-j N` 覆盖） |
| **L2** | 服务编排与状态机 | 注入 `FakeBackend` / `FakeReminderGateway` / `FakeDesktopWidgetGateway` / `FakeUpdaterGateway` 测单 flight 重登、熔断、`_authEpoch`、防抖与指纹去重 |
| **L3** | UI、物理动效与重建隔离 | `flutter_test` 虚拟时钟帧进，断言弹簧单调、`RepaintBoundary` 0 重绘、`debugOnRebuildDirtyWidget` 0 重建、跨屏 0 溢出 |

> 铁律：① 均在 `qustschedule/` 根目录执行；② 单次进程并发跑全量 `flutter test`（禁循环逐文件启动）；③ 新增用例按功能域归入现有测试文件。

### 1.2 主工程测试套件（`test/*.dart`，35 文件）

| 测试文件 | 层 | 守护契约 |
| :--- | :---: | :--- |
| `test/academic_cache_test.dart` | L1 | `CachedTermExams`/`CachedTermGrades` JSON（含 `isNotEvaluated`）、`InMemoryExamCache`/`FileExamCache`/`FileGradesCache` 多学期并发不互覆、损坏容错、`LateExamCache` |
| `test/academic_page_test.dart` | L3 | 空态/刷新/未评教/错误气泡、定性及免修成绩、大量成绩 Sliver 懒加载、学期人性化标签与过滤、`sortAcademicExams`/`isExamPast`、`NextExamHeroCard`、`formatExamTimeLabel` 隔离、后台学业差异触发全局气泡 |
| `test/academic_service_test.dart` | L2 | `GradeStats.calculate` 加权 GPA 与扩展及格词表、`AcademicService` 拉取/缓存、`notEvaluated` 保留旧缓存、并发 `fetchExams`/`fetchGrades` 共享单次重登 |
| `test/app_model_test.dart` | L2 | 冷启动恢复（单次目录查询、免重复 `credentials.has()`、并行恢复学业与身份补齐）、登录/退登清理、周次/校历/`gridSectionCount` 动态托底、`ScheduleController`/`AcademicController` 记忆化失效与 `runOverlayBatch` 单次合并通知、后台刷新与重登流转、改密、切校原地加载与回滚、静默间隔与串联学业、调课 overlay、`authEpoch`/`_academicLoadSeq` 防写脏与 `syncIdentityQuietly`/`refreshCaptcha`/静默切学期竞态、代理自动同步 `updateFlow` |
| `test/app_version_test.dart` | L1 | `loadAppVersion()` 的 `appVersionFull`/`appVersion` 严格等于 `pubspec.yaml` `version` |
| `test/architecture_guard_test.dart` | L1 | `zf_academic` 隔离与 43 符号桶、零 `flutter_localizations`/`intl`/`pointycastle` 依赖瘦身、`lib/` Import DAG/纯 Dart 边界/`tactile_button` 零 `app_menu` 引用/禁回退 `reschedule.dart` 与控制器无环、`test/support/fake_*.dart` 全量网关替身集中、`CoursePalette` 9 色与小组件 token/4 通道名/Android 零 Bitmap/零 `java.time`/1–14 节布局/同步 `.commit()`/零 `fluidUntilEnd` 跨端契约、Windows C4819/BOM/安装包 VC++ 14.40+/Q7 浅色标题栏/剔除 `dartjni.dll`、`docs/dev/FILE_MAP.md` 全量双向同步与 `docs/dev/**/*.md` 断链校验、`AppModel` 纯容器守卫（禁 `ChangeNotifier`/`Listenable` 且 0 条 1:1 透传）、零全局交互单例与 Stage 3/4 渲染红线（禁 `SnapshotWidget`/`evenOdd`/`TransitionCacheExtentBuilder`、禁 `app_menu.dart` 非常量 `MaskFilter.blur` 与直调 `ModalRoute.of`）、`.gitattributes` 换行规则、SDK/AGP/`example` v11 对齐 |
| `test/auth_and_shell_widget_test.dart` | L3 | 登录页、验证码页容错与 Base64 字节缓存、顶层状态路由、`HomeShell` 冷启动懒建与静止期 `Offstage`/零 `SnapshotWidget`、Dock Q1=A 全圆角 `RRect` 透镜与 `FloatingDockMetrics` 响应式订阅、调试页 |
| `test/credentials_repository_test.dart` | L1/L2 | `SecureCredentialStore` `credentialStoreKey` 哈希键名、多账号隔离、`get` 双 Key 并发读取、`save`/`remove` 与异常降级 |
| `test/diagnostics_test.dart` | L1/L2/L3 | 脱敏红线（密码/`mm`/Cookie/`csrftoken`/学号姓名）、`DiagnosticController` 250 条环形截断与跨会话轮转持久化、文件导出、`evaluateHealthChecks`、`ScheduleService.clearSessionCookiesForDebug` 与 `probeSchool`、`DebugPage` 原始行折叠态懒格式化与 Q4=A 正式版破坏性按钮隐藏 |
| `test/dock_transition_test.dart` | L3 | 滑行中途抢跑交互、零时长不透明路由静默收敛、离场锁死、按住 Dock 锁内容、`0<->2` 单调不误停、反向零反冲、同向续速无跳变、`AppMenuScope` 随页滑入/划走收起、190ms 长按切页不误弹、交互与滑行期零整树重建 |
| `test/formatted_text_span_test.dart` | L1/L3 | `parseFormattedSegments`（`formatted_text.dart`）与 `buildFormattedTextSpan`（`widgets/formatted_text_span.dart`）`加粗`/`` `代码` `` 容错、`parseChangelogBytes` 真实 Isolate、`ChangelogPage` 渲染、当前版描边、`ListView.separated` 懒建 |
| `test/interaction_scope_test.dart` | L1/L3 | `DockRegionRegistry`/`DockRegionScope` 注册与命中测试、`MenuAnchorHandle`/`MenuDragHandoff` 点对点形变与交接、`PageInteractionScope` 嵌套活跃与路由覆盖门控 |
| `test/page_transition_test.dart` | L3 | `_SlideTransitionsBuilder` 全宽位移 + `-0.24` 视差、`_ContinuousCurveAnimation` 正反减速与折返零跳变、入场抢跑交互、`scheduleAfterRouteSettled`（退场取消与 `reverse->forward` 恢复）、`RouteSettledStateMixin` `offstage` 门控、`ChangelogPage`/`LicenseTextPage`（含 `reflowLicenseBytes` Isolate 与缓存复用）/`DebugPage` 入场并行查询与骨架占位（含 200px 窄屏与 `ExcludeSemantics`）、`RepaintBoundary` 0 重绘、路由切走自动收 `AppMenu` |
| `test/rebuild_scope_test.dart` | L3 | 细分通道互不串联且断言 `AppModel` 非 `Listenable`；外观滑块与 `setShow*` 严格单次通知 `appearanceNotifier`（0 次 `prefsNotifier`）；`debugOnRebuildDirtyWidget` 证气泡/转圈/切周/菜单操作时 `HomeShell`/`SchedulePage`/`CourseBlock`/无关按钮 0 重建 |
| `test/reminder_planner_test.dart` | L1 | `planCourseReminders`：1~60 分提前量、按日匹配夏冬表、超节跳过、单双周与调课覆盖、过期不补、`reminderMaxEvents` 截断、跨年、指纹与 payload、`reminderEventId` |
| `test/reminder_service_test.dart` | L2 | `ReminderService`：指纹去重与 `force: true`、`prefsNotifier` 监听重同步、改提前量/形态重发、失败重试、`cancelAll()` 等在途同步并串行续跑、关开关/无课表幂等取消、`preferencesLoaded==false` 守卫、防抖、`ReminderRuntimeStatus.dirty`/`unavailable()`/`==`/`hashCode`、`MethodChannelReminderGateway` 往返与异常降级 |
| `test/safe_json_file_test.dart` | L1 | `.tmp` 原子写 + `.bak` 轮转、`>=128KB` 阈值 Isolate 解码与大 `.bak` 自愈、双坏 `hadUnrecoverableCorruption`、高并发 `updateJson` 排队、连续 `writeJson` 合并、`Preferences`/`FileScheduleCache` 抗损与写失败节流 |
| `test/schedule_engine_test.dart` | L1 | `ScheduleOverlay` 持久化与缓存 `unresolvedConflicts`、`evaluateDirtySync` 空表/骤降熔断、`reconcileScheduleSync` 三方合并（含 `CoursePatch` 删课/多时段匹配、`resolveConflictKeepUser` 不采纳远端未改字段与已解决冲突过期清理）、`projectScheduleWeek`/`projectExamsForWeek`/`migrateLegacyReschedules` |
| `test/schedule_grid_widget_test.dart` | L3 | 周视图课表、冲突打点/抽屉、备注开关、`WeekPager` 全手势与借位、邻近周空闲帧预热（含轻滑取消回弹恢复与 `CourseBlock.debugBlockPlanSolveCountForTest` 缓存命中）、周次/内容通知分离、时间轴 `FittedBox`、`CourseBlock` M3/粗体预排版、右上角气泡与「今」按钮打断 |
| `test/schedule_menu_and_appearance_widget_test.dart` | L3 | 课表页三点菜单（形变/滑选/Dock 直达/校准周次/作息/调课入口）与外观调节面板 |
| `test/schedule_service_test.dart` | L2 | Cookie 优先免密/10s 超时/`bootstrap` 同源、`getSchedule(termId:)` 分桶单 flight、`_createClient` 与 `ensureIdentity` 跨 `await` 版本/释放校验、`SESSION_EXPIRED` 自动重登、跨接口单 flight、10 分钟 3 次达阈值即刻熔断与手动解除、失败回滚旧 Cookie、重登遇验证码、重登互斥阻塞新查询、中途 `signOut` 防复活、`buildAccountKey` 大小写与 `http↔https`/尾 `/` 回退 |
| `test/settings_and_features_widget_test.dart` | L3 | 作息表草稿编辑与新建、三段节数与起止时间滚轮、设置页账号区与教务地址簿、课程提醒 UI（入口/`_leadDraft`/流体云/诊断）与桌面小组件入口 |
| `test/stable_hash_test.dart` | L1 | `fnv1a32`/`fnv1a32Hex`/`courseColorIndex` 确定性、空串/越界防御与 9 色板边界 |
| `test/term_calendar_test.dart` | L1 | `mondayOf`、`estimateTermStart`（秋 9/1、春 2/23 周一）、`weekOf`/`dateOf` 互逆、`termStartFromWeek`、`occursInWeek`/`entriesOfWeek`、`weekRangeLabel`、`compressWeeks`、`formatIsoDate` |
| `test/term_selector_helper_test.dart` | L1 | `parseEnrollmentYear`（10 位学号前 2 位，修 `2021010101` 误判）、`estimateCurrentAcademicYear`、`filterTerms`（滤入学前/未来/第 3 小学期，保当前）、`formatTermPrimaryLabel` |
| `test/timetable_test.dart` | L1 | `buildSections` 三段累加+大课间、月日生效与跨年回绕、`reconcileSections`、`roomOnly`、`Preferences` schema 1..17 迁移、边界夹取 |
| `test/ui_components_widget_test.dart` | L3 | `AppSnackBar` 悬浮胶囊、触控按钮/长按菜单与 `TactileAppBar`（纯白无描边轻柔阴影 + `TactileSurfaceScope` 四层合绘顺序验证）、单层 `SelectionArea`、底部弹窗公用容器与 `kZhLocalizationsDelegates` 首帧同步中文文案 |
| `test/updater_test.dart` | L2/L3 | `isVersionNewer`/SemVer 2.0 预发布排序、`buildProxiedUrl`、`ReleaseInfo.cleanReleaseBody`、`cleanOldUpdateFiles`（含活跃 `.part` 引用计数保护）、`sanitizeAssetFileName`/`escapeWindowsCmdArg`、Win 安装/便携匹配、`UpdateFlowController`（`UpdaterGateway` 注入、Android 权限/安装/取消 `_downloadEpoch` 与 `_isTriggeringInstall` 防竞态、单次出口通知）单弹窗流转、顶栏更新图标与 SnackBar、`SHA256SUMS`、Win 便携 `robocopy /E /IS /IT` + VBS、分片下载异常/取消即时中止清句柄 |
| `test/widget_planner_test.dart` | L1 | `buildWidgetSnapshot` 14 天日程+双周网格、课/考混排、`rescheduled: true`、近期考试周次、指纹稳定、`conflictIndex/conflictTotal`、未登录空快照与异常节次防御 |
| `test/widget_service_test.dart` | L2 | `DesktopWidgetService`：`preferencesLoaded==false` 守卫、指纹去重/`force: true`、改样式防抖、跨学期考试隔离、退登下发空快照、`clearAll` 等在途 `syncSnapshot` 防竞态回写 |
| `test/widget_settings_page_test.dart` | L3 | 今日 4×2/2×2 混排、周日衔接下周一、课后切明日、关地点隐座位、14 天过期不误报、本周周末列智能显隐与 Q6=A 4 处漂移对齐（6 档圆角零描边、零横网格线、轴宽与 6dp/5dp 扣减、1–14 节多栏泳道与下一节超窄条）、拖滑块 10 帧 `buildSnapshotCalls==0` 抬手仅同步 1 次、恢复默认撤销、`360×640` + `2.0×` 字体 0 溢出 |
| `test/widget_style_test.dart` | L1 | `DesktopWidgetStyle` 5 预设（解耦密度/字号/开关）、透明度/圆角/字号(`75%..120%`)夹取、畸形/旧 JSON 迁移、`DesktopWidgetConfigSet` 三类独立持久化（schema 14） |

### 1.3 协议包测试套件（`packages/zf_academic/test/*.dart`，9 文件）

| 测试文件 | 守护契约 |
| :--- | :--- |
| `cookies_test.dart` | RFC 6265 `CookieStore`：host-only/Domain、Path 边界（`/jwglxt` 不泄 `/jwglxtx`）、过期/`Max-Age<=0`、`Expires` 逗号、Secure、CAS `adopt`、快照往返、`invalidate` 世代 |
| `cookie_isolate_test.dart` | `FileCookieStorage` 超阈值 Isolate 往返、`ExamItem.effectiveEndTime` 推算 |
| `credential_store_test.dart` | `InMemoryCredentialStore` CRUD、多账号隔离、`credentialStoreKey` 哈希稳定不含明文 |
| `crypto_test.dart` | 正方 CAS 无填充裸 RSA + UTF-16 逆序分块、表单 PKCS#1 v1.5 RSA（base64 公钥校验、畸形拒绝） |
| `exams_test.dart` | `parseExamTime`、`jsonExams` 别名（`cdxqmc`/`xqmc`, `cdmc`/`jxcdmc`）、空课过滤与去重、`effectiveEndTime`（显式/+2h/当日终）、`fetchExams`(`showCount=500`)、`calendarTerm` 东八区防回退 |
| `grades_test.dart` | `jsonGrades`/`GradeItem` 往返、`fetchGrades`(`showCount=500`)、`ErrorCode.notEvaluated` 识别（不误伤含“教学质量评价”的正常列表） |
| `html_test.dart` | 零依赖 HTML 解析器：`closingIndex`/`innerOf` 同名嵌套、自闭合/void、属性引号及 `script`/`style`/注释抗干扰、姓名学号提取 |
| `http_client_test.dart` | `AcademicHttpClient`：Cookie、表单空格 `+`、双 `name=mm`、302 POST→GET、`UNTRUSTED_URL`、统一认证归 `SESSION_EXPIRED`、同主机 http 升 https、`inspectResponse` 区分 200 下 `SERVER_ERROR`/`ACCESS_FORBIDDEN`/`PAGE_CHANGED`、读重试 1 次/写不重试 `RESULT_UNKNOWN`、GBK/latin1、可注入 `paceHosts`、真实 `dart:io`、`close()` 幂等与关闭后拦截、增强 `RequestLog`（耗时/重定向/大小与断网 `status=0`） |
| `login_test.dart` | `ZhengfangClient`：URL 推导、`probe()`、表单 RSA 登录（`?time=`/双 `mm`/复用公钥/密码错优先）、验证码、Cookie 免登与 `0600`、`checkSession` 三态、`fetchTerms`/`lastTermsRawBody` 刷新/`fetchSchedule`（`kbList`+`sjkList`+`cxXsgrkb`）、`dispose()`/`close()` 取消在途请求、`httpStatus` 透传、`FileCookieStorage` 合并与容错 |

### 1.4 测试替身与公共辅助（`test/support/*`，6 文件）

- **`test/support/fake_backend.dart`**：样本 `sampleSchedule([termId])`（含 `'电力电子技术'`）、`snapshotOf(baseUrl, {value})`、`sampleExams([termId])`（2 门）、`sampleGrades([termId])`（2 门）；`FakeBackend implements ScheduleBackend`；`FakeSessionRepository` & `FakeScheduleCache`；快捷异常 `expired()`、`pageChanged()`、`badCredentials()`。
- **`test/support/fake_file_export_gateway.dart`**：`FakeFileExportGateway implements FileExportGateway`（记录导出文件请求并可控返回结果，供诊断包导出单测注入）。
- **`test/support/fake_reminder_gateway.dart`**：`FakeReminderGateway implements ReminderGateway`（记录 `syncedPayloads`/`syncedForceFlags`/`testRequests`/`previewRequests`/`toasts`/权限打开计数；`Completer<void>? syncGate` 挂起 `sync()` 测在途并发合并）。
- **`test/support/fake_updater_gateway.dart`**：`FakeUpdaterGateway implements UpdaterGateway`（可控 `canInstall`/`installError`/`externalUrlResult` 与调用计数，供 `UpdateFlowController` 与弹窗测试注入）。
- **`test/support/fake_widget_gateway.dart`**：`FakeDesktopWidgetGateway implements DesktopWidgetGateway`（记录 `syncedPayloads`/`clearCount`/`pinRequests`、支持 `syncGate`/`livePinnedCounts` 实时推送）。
- **`test/support/widget_test_helpers.dart`**：UI 回归公共构造器与断言辅助（`buildModel`、`wrap`、`shellPagePosition`、`shellCurrentPage`、`todayFab`、`pushEditor`、`sparseSchedule`）。

### 1.4.1 Android Kotlin JVM 单测（`android/app/src/test/kotlin/`，3 文件）

| 测试文件 | 守护契约 |
| :--- | :--- |
| `reminder/ReminderLogicTest.kt` | `ReminderScheduler.requestCodeFor`/`computeSyncPlan`（指纹/权限/dirty/forceRearm 差分与 `MIN_EVENT_REQUEST_CODE = 10_000`）、`ReminderPayload.parse` 严格校验与 `endMs` 夹紧 |
| `widget/WidgetContentResolverTest.kt` | `resolveToday`/`resolveNext`/`resolveWeek` 离线解析、课考混排、跨日回退与刷新计划 |
| `widget/WidgetStoreAndWeekBuilderTest.kt` | `WidgetStore` 冷热双路径字符串判等、`WidgetBackgroundRenderer` 6 档量化圆角、`WeekGridRemoteViewsBuilder` 轴宽/扣减/1–14 节贪心泳道与 `NextClassWidgetProvider` 全断点 |

### 1.5 CI/CD 流水线（`.github/workflows/build-release.yml`）

- **触发**：全部分支（`**`）`push` 与 `main`/`master` `pull_request`（路径过滤 `lib/**`, `test/**`, `tool/**`, `packages/**`, `assets/**`, `android/**`, `windows/**`, `pubspec.*`, `analysis_options.yaml`, `.gitattributes`, `.github/**`，排除 `**.md`；同源 PR 跳过重复测试、仅外部 Fork PR 走 `pull_request`）、`v*` Tag、`workflow_dispatch`。
- **并发与权限**：分支 `cancel-in-progress: true`，`refs/tags/v*` `false`；顶层 `contents: read`，按需下放 `test` (`actions: write`) 与 `create-release` (`contents: write`)。
- **环境**：Flutter `3.47.7`；Node 24 Actions（`actions/checkout@v7`、`actions/setup-java@v6`、`gradle/actions/setup-gradle@v6`、`actions/upload-artifact@v7`、`actions/download-artifact@v8`、`softprops/action-gh-release@v3`）。
- **五 Job（四路并行）**：
  1. **`test` (`ubuntu-latest`)**：`v*` 校验 Tag == `pubspec.yaml` `v${VERSION}` → `dart run tool/verify.dart --lint-only`（主工程/`tool/`/`zf_academic` 及 `example` 格式与静态分析）→ `dart run tool/verify.dart --tests-only`（`zf_academic` 全量 `dart test` + 主工程全量 `flutter test`，含 `architecture_guard_test.dart` 与 Windows C4819/BOM 校验，默认按 CPU 核数并发）；非 PR 失败时 `gh run cancel ${{ github.run_id }}` Fail-Fast 中止双端打包。
  2. **`test-android` (`ubuntu-latest`，与 `test` 及打包并行)**：JDK 21 + Gradle (`cache-cleanup: never`) + 注入 [`.github/gradle/ci-mirrors.init.gradle.kts`](../../../.github/gradle/ci-mirrors.init.gradle.kts)（全局将 Maven Central 重定向至 Google GCS 镜像，规避 429）+ `flutter build apk --debug --config-only` → `dart run tool/verify.dart --android`（`:app:processDebugManifest` + `:app:compileDebugKotlin` + `:app:testDebugUnitTest`）；非 PR 失败时同样 `gh run cancel` Fail-Fast。
  3. **`build-android` (`ubuntu-latest`，非 PR)**：JDK 21 + Gradle (`cache-cleanup: never`) + 注入 [`.github/gradle/ci-mirrors.init.gradle.kts`](../../../.github/gradle/ci-mirrors.init.gradle.kts)；`v*` 强校验 `KEYSTORE_BASE64`/`KEY_STORE_PASSWORD`/`KEY_ALIAS`/`KEY_PASSWORD`（非 Tag 缺则退 debug）；`flutter build apk --release --split-per-abi --target-platform android-arm,android-arm64 --obfuscate --split-debug-info=build/debug-info/android` → 产出 `QustSchedule_v${VERSION}-arm64-v8a.apk` & `armeabi-v7a.apk`（`archive: false`，产物名即文件名，`retention-days: 14`）并归档 `debug-info-android`（90 天）。
  4. **`build-windows` (`windows-latest`，非 PR)**：关闭 Defender 实时扫描 → Flutter SDK 与 `PUB_CACHE` 迁移至 `runner.temp`（`D:\` 盘）并缓存 `build/windows/x64`（构建前清 `runner/Release` 防残留）→ `CMAKE_BUILD_PARALLEL_LEVEL` 单层 MSBuild 并行 `flutter build windows --release --dart-define=qust.no_android_ui=true --obfuscate --split-debug-info=build/debug-info/windows`（剥离 Android 专属 UI 并校验无冗余 `dartjni.dll`）→ Inno Setup (`windows\packaging\setup.iss`) 与 `7z`（回退 `Compress-Archive`）串行产 `QustSchedule_v${VERSION}-windows-x64-setup.exe` 与 `QustSchedule_v${VERSION}-windows-x64.zip`（`archive: false`，产物名即文件名，`retention-days: 14`）并归档 `debug-info-windows`（90 天）。
  5. **`create-release` (`needs: [test, test-android, build-android, build-windows]`，仅 `v*`)**：仅拉取 `pattern: QustSchedule_v*` 4 个安装包、生成 `SHA256SUMS`（无 `./`）、`git describe --tags --abbrev=0 "${TAG}^"` 生成对比链、提 `CHANGELOG.md` 当前节并拼直连与 `${RELEASE_PROXY}` 表格，经 `softprops/action-gh-release@v3` 发布。

# UI、物理动效与页面订阅契约 (docs/dev/core/UI_AND_PAGES.md)

> 覆盖 lib/main.dart、lib/theme/*、lib/widgets/*、lib/pages/*。测试矩阵与 CI 见 [TESTING_AND_CI.md](../subsystems/TESTING_AND_CI.md)。

## 目录
1. [文件速查路由](#1-文件速查路由)
2. [应用入口与顶层路由（`main.dart`）](#2-应用入口与顶层路由maindart)
3. [主题、圆角、配色与转场（`lib/theme/*`）](#3-主题圆角配色与转场libtheme)
4. [核心自定义物理组件与渲染契约（`lib/widgets/*`）](#4-核心自定义物理组件与渲染契约libwidgets)
5. [页面级 `Listenable` 订阅隔离与交互契约（`lib/pages/*`）](#5-页面级-listenable-订阅隔离与交互契约libpages)

---

## 1. 文件速查路由

### 1.1 入口、主题与组件（相对 `qustschedule/`）

| 路径 | 核心导出 | 职责关键字 | 守护测试 |
| :--- | :--- | :--- | :--- |
| `lib/main.dart` | `main()`, `CourseApp`, `_AppShell`, `pageForStatus()` | 异步版本、听 `themeModeNotifier` 切换浅/深/跟随系统主题与 `_PlatformChromeSync` 同步系统栏/Windows 标题栏、经 `routeWrapper` 注入 `AppMenuScope`、Android 提醒/小组件挂载、`onShow` 强制同步、顶层状态路由 | `auth_and_shell_widget_test`, `rebuild_scope_test` |
| `lib/theme/app_theme.dart` | `AppRadius`, `AppColors`, `RouteTransitionWrapper`, `buildLightTheme()`, `buildDarkTheme()`, `buildSystemUiOverlayStyle()`, `AppScrollBehavior`, `_SlideTransitionsBuilder`, `_ContinuousCurveAnimation`, `_EdgeShadowPainter`, `_RouteScrimPainter` | 5 级圆角、25 语义色（`light`/`dark`）、M3 浅/深主题（深色 `#0F1116` 画布 + `#1A1D24` 卡片）、系统栏样式、全指针拖拽、260/240ms 全宽滑动转场（可注入 `routeWrapper`） | `page_transition_test`, `ui_components_widget_test`, `auth_and_shell_widget_test` |
| `lib/theme/course_palette.dart` | `CourseColor`, `CoursePalette` (`exam`, `darkExam`, `ofContext`, `examOfContext`) | 9 组浅/深色板与浅/深考试语义色；`indexOf(courseName)` 委托 `courseColorIndex()` (`stable_hash.dart`) 与原生小组件同构 | `schedule_grid_widget_test`, `widget_settings_page_test`, `stable_hash_test`, `auth_and_shell_widget_test` |
| `lib/theme/zh_localizations.dart` | `kZhLocalizationsDelegates`, `ZhMaterialLocalizations`, `ZhCupertinoLocalizations` | 轻量简体中文 Material/Cupertino 本地化代理（替代 `flutter_localizations`/`intl` 119 语种表，首帧 `SynchronousFuture` 同步） | `ui_components_widget_test`, `architecture_guard_test` |
| `lib/widgets/interaction_scope.dart` | `DockHitRegion`, `DockRegionRegistry`, `DockRegionScope`, `MenuDragHandoff`, `MenuAnchorHandle`, `PageInteractionController`, `PageInteractionScope` | Dock/按钮/菜单跨三组件显式局部契约、零全局单例、单点路由活跃与覆盖 (`routeCoveredListenable`) 门控 | `interaction_scope_test`, `dock_transition_test` |
| `lib/widgets/floating_dock.dart` | `FloatingDockItem`, `FloatingDockMetrics`, `FloatingDock`, `FloatingDockState` | 58dp 胶囊、单 `Ticker` 五通道物理引擎、Q1=A 全圆角 `RRect` 单层透镜、`InheritedNotifier` 高度订阅、`DockHitRegion` | `dock_transition_test`, `auth_and_shell_widget_test`, `rebuild_scope_test` |
| `lib/widgets/tactile_button.dart` | `TactileSurfaceStyle`, `TactileSurfaceScope`, `TactileSurfaceButton`, `TactileIconButton`, `TactileBackButton`, `TactileActionVariant`, `TactileActionButton`, `TactileAppBar`, `TactileOptionPill` | 单 `Ticker` 懒物理引擎、纯白无描边轻柔阴影与 `TactileSurfaceScope` 四层合绘、`MenuAnchorHandle` 点对点交互、轻量操作按钮、单一语义选项胶囊 | `ui_components_widget_test`, `dock_transition_test` |
| `lib/widgets/app_menu.dart` | `AppMenuItem`, `AppMenuScopeController`, `AppMenuScope`, `showAppMenu()`, `RenderMenuMorphBox`, `isRouteActiveForAppMenu()` | 单阶段布局定位、单 `Ticker` 七通道引擎、同按钮原地反转、固定 sigma 解析式 RRect 阴影、单 `RepaintBoundary`、零全局单例、`OverlayState` `Expando` 隔离 | `dock_transition_test`, `rebuild_scope_test`, `ui_components_widget_test`, `schedule_menu_and_appearance_widget_test` |
| `lib/widgets/week_pager.dart` | `WeekPager`, `WeekPagerController` | 虚拟物理轨道、单 `Ticker` 懒物理引擎、锚点单页/`1/3` 阈值、跨多周轻量掠过页 + 轻页缘边影、`Offstage` 离屏隔离与错峰单帧挂邻页 | `schedule_grid_widget_test` |
| `lib/widgets/course_tile.dart` | `CourseBlockStyleSpec`, `CourseBlockLayoutSnapshot`, `CourseBlock`, `_BlockPlan` | `letterSpacing: 0` + 周级样式上提与常见分支树拍平、4 步预算求解、`1e-4` 容差、1536 方案 LRU + 1024 字段测量缓存、`borderWidthFor()`、`prewarmEntry()` | `schedule_grid_widget_test`, `rebuild_scope_test` |
| `lib/widgets/course_detail_sheet.dart` | `kDayLabels`, `compressWeeks()`, `showEntryDetails()`, `showResolvedCourseDetails()`, `showGroupedCourseDetails()`, `showReadOnlyOverlapSheet()` | 课程/归类/只读重叠/考试详情抽屉（含考核方式与课程性质）、周次压缩、落稳延迟单层 `SelectionArea`（仅覆盖正文/字段区，入场零 `SelectableRegion`/`ProcessText` 开销） | `schedule_grid_widget_test`, `term_calendar_test`, `term_schedule_page_test`, `ui_components_widget_test` |
| `lib/widgets/schedule_grid_shared.dart` | `kScheduleTimeColumnWidth`, `WeekBlockPlacement`, `computeWeekBlockPlacements()`, `ScheduleTimeAxisSpec`, `ScheduleWeekPrewarmer`, `ScheduleGridPainter`, `ScheduleFlybyProxy`, `ScheduleRemarksSection` | 主周课表与其他学期课表共享的网格与缓存时间轴合并画笔、两级全学期预热调度器、跨多周轻量 Canvas 掠过页、叠卡排布与实践/其他备注组件 | `schedule_grid_widget_test`, `term_schedule_page_test` |
| `lib/widgets/app_bottom_sheet.dart` | `showAppModalBottomSheet()`, `showAppConfirmDialog()`, `ScrollableBottomSheetFrame` | `showDragHandle: true` 底部弹窗、统一确认弹窗、80% 屏高上限安全区滚动容器 | `ui_components_widget_test` |
| `lib/widgets/app_snack_bar.dart` | `AppSnackBarType`, `buildAppSnackBar()`, `showAppSnackBar()` | 单行 `999dp`/多行 `20dp` 悬浮胶囊、`aboveDock` 避让、清前条防排队 | `ui_components_widget_test` |
| `lib/widgets/status_popup.dart` | `StatusPopup` | 右上角非阻塞气泡、三作用域退避、重试/重登/调试栏 | `schedule_grid_widget_test`, `rebuild_scope_test` |
| `lib/widgets/time_wheel_picker.dart` | `showTimeWheel()`, `showTimeRangeWheel()`, `showDurationWheel()`, `showMonthDayWheel()`, `showBigBreakWheel()`, `showSectionCountWheel()`, `showWeekCalibrationWheel()` | 7 类 `CupertinoPicker`、鼠标滚轮单格抢占、起止校验 | `settings_and_features_widget_test`, `schedule_menu_and_appearance_widget_test` |
| `lib/widgets/desktop_widget_preview.dart` | `PreviewWallpaper`, `WidgetPreviewSpec`, `samplePreviewClock()`, `buildSampleWidgetSnapshot()`, `DesktopWidgetPreview` | 与原生小组件零漂移同构预览（6 档圆角零描边、零横网格线、贪心泳道与下一节全断点）、10:40 黄金快照、`TextScaler.noScaling` | `widget_settings_page_test` |
| `lib/widgets/page_skeleton.dart` | `CardListTransitionPlaceholder`, `DocumentTransitionPlaceholder` | 260ms 转场纯色骨架（零 Ticker/排版、`ExcludeSemantics`） | `page_transition_test` |
| `lib/widgets/motion_primitives.dart` | `MutableDoubleAnimation`, `rubberBandDelta()`, `triggerSelectionHaptic()` | 动效叶原语（无重绘重建动画句柄、指数橡皮筋阻尼、平台触觉） | `dock_transition_test`, `ui_components_widget_test` |
| `lib/widgets/term_selector_button.dart` | `TermSelectorButton` | 学期下拉选择按钮（供 `AcademicPage` 与 `TermSchedulePage` 共用） | `academic_page_test`, `term_schedule_page_test` |
| `lib/widgets/ticked_slider_track_shape.dart` | `TickedSliderTrackShape`, `buildTickedSliderTheme()` | 刻度滑块轨道与统一样式主题构造器 | `widget_settings_page_test` |
| `lib/widgets/reminder_permission_tile.dart` | `ReminderPermissionTile`, `showReminderGuideToast()` | 权限项（`ok`: `true` 绿/`false` 红/`null` 橙）、跳系统设置 Toast/SnackBar 指路 | `settings_and_features_widget_test` |
| `lib/widgets/section_title.dart` | `SectionTitle` | 分组标题（`12sp`、`w500`、`hintColor`、`letterSpacing: 0.3`） | `ui_components_widget_test` |
| `lib/widgets/sort_pill_button.dart` | `SortPillButton` | 列表排序字段菜单胶囊与升降序快捷切换（供 `AcademicPage` 与 `TermSchedulePage` 共用） | `academic_page_test`, `term_schedule_page_test` |
| `lib/widgets/changelog_category_badge.dart` | `ChangelogCategoryBadge` | 新增/优化/修复/碎碎念徽章（`AppColors.category*`） | `formatted_text_span_test`, `updater_test` |
| `lib/widgets/calibrate_sheet.dart` | `showCalibrateSheet()` | 学期周次校准底部抽屉（供 `SchedulePage` 与 `SettingsPage` 共享，避免页面互引） | `schedule_menu_and_appearance_widget_test`, `settings_and_features_widget_test` |
| `lib/widgets/formatted_text_span.dart` | `buildTextSpanFromSegments()`, `buildFormattedTextSpan()` | 将 `formatted_text.dart` 分词结果拼装为 `TextSpan` | `formatted_text_span_test` |

### 1.2 页面索引（`lib/pages/*` 20 模块 + 4 调试 part）
> 全量文件与导出见 [`FILE_MAP.md`](../FILE_MAP.md) §1.5；各页 `Listenable` 订阅与交互契约见下方 §5。

---

## 2. 应用入口与顶层路由（`main.dart`）

- **启动**：`WidgetsFlutterBinding.ensureInitialized()` → `unawaited(loadAppVersion())`（禁 `await` 阻塞首帧，未就绪前 `appVersion == '-'`）→ `CourseApp`（`StatefulWidget` 仅持轻量 `_themeMode` 并由 `_AppShell` 镜像 `_model.prefs.themeModeNotifier`；缓存 `static final ThemeData _lightTheme = buildLightTheme(...)` / `_darkTheme = buildDarkTheme(...)`、`themeAnimationDuration: Duration.zero` 防逐帧 lerp 缓存雪崩与冷启动变色、`scrollBehavior: AppScrollBehavior()`、`locale: Locale('zh', 'CN')`、`supportedLocales: [Locale('zh', 'CN')]`、`localizationsDelegates: kZhLocalizationsDelegates`，`MaterialApp.builder` 外层包裹 `_PlatformChromeSync`（同步 `AnnotatedRegion<SystemUiOverlayStyle>` 与 Windows `WindowThemeGateway`）与根级 `RepaintBoundary` 隔绝转场重绘）。
- **`_AppShellState` 生命周期**：
  - `initState`（先挂监听再 `boot`）：① 仅 `TargetPlatform.android` 创建错峰防抖的 `ReminderService(debounce: 600ms)` 与 `DesktopWidgetService(debounce: 1100ms)`（桌面为 `null`），并初始化 `_lastForegroundForceSyncAt = DateTime.now()` 防止冷启动 `onResume` 重复强刷；② 订阅 `_model.hints` 与 `_model.routeNotifier` (`_onModelChanged`)；③ `_model.boot()`；④ `AppLifecycleListener(onShow: _onShown)`。
  - `_onShown()` / 生命周期：`onShow` 调 `await _model.onAppShown()`；`onResume`（或已处 `resumed`）且满足 60s 同日冷却（`_foregroundForceSyncCooldown`）或跨天后，经 `_foregroundSyncTimer` 延迟 `600ms` 触发 `_reminders?.syncNow(force: true)` 与 `_desktopWidgets?.syncNow(force: true)`；进入 `onInactive` / `onHide` 立即 `_cancelForegroundSyncTimer()` 取消未触发定时器，杜绝退回桌面动画中途强刷。
  - 存储异常：`_model.hints.storageNoticeEvent != _lastStorageNoticeEvent` 且非 `booting` 时，post-frame 弹 `showAppSnackBar(type: error, aboveDock: status == ready, duration: 4s)`。
  - `dispose` 顺序：`_cancelForegroundSyncTimer()` → `_lifecycle` → 移除监听器 → `_reminders?.dispose()` / `_desktopWidgets?.dispose()` → 最后 `_model.dispose()`。
- **顶层状态路由 `pageForStatus`**（`_AppShell.build` **仅**监听 `model.routeNotifier`）：

| `AppModel.status` | 条件 | 目标页面 | 说明 |
| :--- | :--- | :--- | :--- |
| `booting` | — | `_BootScreen` | 冷启动过渡 |
| `needLogin` | — | `LoginPage` | 无 Dock 全屏登录 |
| `needCaptcha` | — | `CaptchaPage` | 验证码挑战 |
| `signingIn` | `captcha != null` / `== null` | `CaptchaPage` / `LoginPage` | 留在对应提交页 |
| `failed` | `schedule == null` | `LoginPage` | 无缓存回登录页，错误由右上角 `StatusPopup` 展示 |
| `failed` | `schedule != null` | `HomeShell` | 保留离线课表，`StatusPopup` 提供「重试 / 重新登录」，仅主动进 `needLogin` 才跳登录 |
| `loading` / `ready` | — | `HomeShell` | 铺开网格/主界面 |

---

## 3. 主题、圆角、配色与转场（`lib/theme/*`）

### 3.1 `AppRadius` 圆角令牌

| 令牌 | 值 (dp) | 适用场景 |
| :--- | :---: | :--- |
| `AppRadius.card` | `20.0` | 主卡片、BottomSheet 顶角、菜单外框、多行 SnackBar、Hero 卡 |
| `AppRadius.medium` | `14.0` | 输入框（`hintStyle`: `onSurfaceVariant` 40% alpha、`14sp` 常规）、块级按钮、横幅、子卡片 |
| `AppRadius.small` | `8.0` | `CourseBlock`、成绩徽章、小色块、内嵌列表块 |
| `AppRadius.micro` | `6.0` | 极小状态徽章（「使用中」「未显示」、考试倒计时、`ChangelogCategoryBadge`） |
| `AppRadius.pill` | `999.0` | 单行 `AppSnackBar`、触控操作按钮默认圆角、分段胶囊 |

> 同心圆角：菜单外框 `20dp` - 内边距 `6dp` = `_kMenuPillRadius = 14.0`；顶栏 `36×36` 圆按钮半径 `18.0`。

### 3.2 `AppColors` 语义色令牌全表（25 项，`AppColors.of(context)` 无扩展按亮度回退 `light`/`dark`）

| 令牌 | 浅色 (`light`) | 深色 (`dark`) | 语义 |
| :--- | :--- | :--- | :--- |
| `success` / `successContainer` | `0xFF2E7D32` / `0xFFE8F5E9` | `0xFF66BB6A` / `0xFF1A3322` | 成功/已登录/正常权限/代理 `<600ms` 前景与背景 Chip |
| `warning` / `warningStrong` / `warningChipBg` | `0xFFB26A00` / `0xFFE65100` / `0xFFFFF3E0` | `0xFFFFB74D` / `0xFFFFA726` / `0xFF3A2812` | 未知权限 / 4xx / 代理 `600..1499ms` |
| `warningBannerBg` / `warningBannerBorder` / `onWarningBanner` | `0x26FFC107` / `0x66FFA000` / `0xFFFF6F00` | `0x24FFB300` / `0x59FFB300` / `0xFFFFCA62` | 学业「评教尚未完成」与警告横幅 |
| `danger` / `dangerContainer` | `0xFFC62828` / `0xFFFFEBEE` | `0xFFEF7A7A` / `0xFF3B1B1E` | 代理不可用/`>=1500ms` 前景与背景 Chip |
| `scoreExcellent` | `0xFF009688` | `0xFF4DB6AC` | 学业优秀成绩 (`>=90` 或 `'优秀'`) |
| `gridLine` / `timeAxisText` | `0xFFE4E6EB` / `0xFF8C929B` | `0xFF232732` / `0xFF7B8394` | 课表网格线与左侧时间轴起止时刻小字 |
| `conflictCardBg` / `conflictDot` / `conflictBadge` | `0xFFFFE9A8` / `0xFFE6A700` / `0xFFE53935` | `0xFF3E3114` / `0xFFF5BC33` / `0xFFEF5350` | 冲突提示底、黄点与课块左上冲突红点 (`'course-conflict-badge'`) |
| `examOngoingBg` / `examUrgentBg` / `examTomorrowBg` / `onExamAccentBadge` | `0xFFFF9800` / `0xFFFF5252` / `0xFFFFAB40` / `Colors.white` | `0xFFE67E00` / `0xFFD93838` / `0xFFCC7A14` / `Colors.white` | `NextExamHeroCard` 正在进行/今天/明天考试紧急徽章 |
| `categoryAdd` / `Improve` / `Fix` / `Note` | `0xFF2E7D32` / `0xFF1976D2` / `0xFFE65100` / `0xFF7B1FA2` | `0xFF66BB6A` / `0xFF64B5F6` / `0xFFFFA726` / `0xFFCE93D8` | `ChangelogCategoryBadge` 新增/优化/修复/碎碎念 |
| `captchaSurface` | `Colors.white` | `Colors.white` | 验证码固定纯白画布（深色下保可读性） |

### 3.3 `CoursePalette` 色板与 FNV-1a 哈希
- `indexOf(courseName)`：委托 [`lib/src/stable_hash.dart`](../../../lib/src/stable_hash.dart) `courseColorIndex(courseName, colorCount: colors.length)`（空串返 `0`；否则 `hash = 2166136261`，遍历 `codeUnits` 执行 `hash = (hash ^ unit) * 16777619 & 0x7fffffff`，返回 `hash % 9`，与 Android 原生小组件同构）。
- `CourseColor.border` 恒为 `foreground.withValues(alpha: 0.18)`；`CoursePalette.of(name, brightness:)` / `ofContext(context, name)` 与 `examOf(brightness)` / `examOfContext(context)`（浅 `exam`: `0xFFFFF1E6`/`0xFF9A3412`，深 `darkExam`: `0xFF3E2914`/`0xFFFFC175`）按亮度自动取色。

| # | 色相 | `colors[i]` (`bg` / `fg`) | `darkColors[i]` (`bg` / `fg`) | # | 色相 | `colors[i]` (`bg` / `fg`) | `darkColors[i]` (`bg` / `fg`) |
| :---: | :---: | :--- | :--- | :---: | :---: | :--- | :--- |
| `0` | 蓝 | `0xFFE6F1FB` / `0xFF0C447C` | `0xFF15293E` / `0xFF9ECAFF` | `5` | 粉 | `0xFFFBEAF0` / `0xFF72243E` | `0xFF361D29` / `0xFFF6B2CE` |
| `1` | 青 | `0xFFE1F5EE` / `0xFF085041` | `0xFF122C26` / `0xFF8BE2CC` | `6` | 紫 | `0xFFEEEDFE` / `0xFF3C3489` | `0xFF25203E` / `0xFFC5BFFF` |
| `2` | 绿 | `0xFFEAF3DE` / `0xFF27500A` | `0xFF1B2E17` / `0xFFA9DF9A` | `7` | 红 | `0xFFFCEBEB` / `0xFF791F1F` | `0xFF381C1E` / `0xFFF6B0B0` |
| `3` | 琥珀 | `0xFFFAEEDA` / `0xFF633806` | `0xFF332613` / `0xFFF3C87D` | `8` | 灰 | `0xFFF1EFE8` / `0xFF444441` | `0xFF272624` / `0xFFD0CEC6` |
| `4` | 珊瑚 | `0xFFFAECE7` / `0xFF712B13` | `0xFF352019` / `0xFFF5B7A3` | | | | |

### 3.4 M3 浅/深双主题、`AppScrollBehavior` 与 `_SlideTransitionsBuilder`
- **基础主题**：`_seed = 0xFF3F5AA6`；浅色 `_lightCanvas = 0xFFF6F7F9`、`surfaceContainerLowest = Colors.white`；深色柔和炭黑 `_darkCanvas = 0xFF0F1116`、`surfaceContainerLowest = 0xFF1A1D24`（保持卡片/浮层高一阶浮起语义）、`surfaceContainerHigh = 0xFF252A35`、`surfaceContainerHighest = 0xFF2E3442`、`outlineVariant = 0xFF323846`；共享 `splashFactory = NoSplash.splashFactory`、`AppBarTheme.systemOverlayStyle = buildSystemUiOverlayStyle(brightness)`、`CardThemeData.clipBehavior = Clip.antiAlias`（纯展示长列表如 `ChangelogPage` 单卡显式 `Clip.none`）、`BottomSheetThemeData(elevation: 0, modalElevation: 0, clipBehavior: Clip.none)`。
- **`AppScrollBehavior`**：放行 `touch`/`mouse`/`trackpad`/`stylus`/`invertedStylus`。
- **`_SlideTransitionsBuilder`**（零 `Opacity`/零 `SnapshotWidget`/无离屏 `saveLayer`）：
  - 时长：正向 `260ms`、反向 `240ms`，曲线 `Cubic(0.25, 0.78, 0.35, 1.0)`（柔和起步 + 顺滑减速）。
  - 位移：新页 `Offset(1,0) -> zero`（`fullscreenDialog` 为 `(0,1) -> zero`）；旧页（含 `route.isFirst`）视差 `Offset(-0.24, 0)`（`_exitParallaxDistance = 0.24`）。
  - `_ContinuousCurveAnimation`：正反向均采用上述曲线；半途折返以 `_evaluate(raw)` 为 `_fromVisual` 重映射至 `1.0`/`0.0` 零跳变。
  - `_EdgeShadowPainter`：左缘 `-16dp..0` 分 8 条竖带（`_shadowWidth = 16.0, _bandCount = 8`）二次递增，峰值 alpha 浅 `0.08` / 深 `0.24`，末尾 `edgeFade = ((1 - p) * 6).clamp(0, 1)` 消隐。
  - `_RouteScrimPainter`：旧页前景单矩形暗遮罩，峰值 alpha 浅 `0.06 * p` / 深 `0.18 * p`。
  - 子树：`SlideTransition(_primaryOffset) -> SlideTransition(_secondaryOffset) -> CustomPaint(_EdgeShadowPainter) -> CustomPaint(fg: _RouteScrimPainter) -> RepaintBoundary -> (routeWrapper?.call(context, child) ?? child)`（转场期页面内容 0 重绘；`main.dart` 经 `routeWrapper` 注入路由级 `AppMenuScope` 使菜单随页滑入/退场自动收起，同时保持 `theme/` 零 `widgets/` 依赖）。

---

## 4. 核心自定义物理组件与渲染契约（`lib/widgets/*`）

### 4.1 `HomeShell` + `FloatingDock` + `interaction_scope.dart`

- **跨三组件显式契约（`lib/widgets/interaction_scope.dart`）**：
  - `DockHitRegion` / `DockRegionRegistry` / `DockRegionScope`：由 `HomeShell` 提供实例级注册表，供 `AppMenu` 遮罩判定 Dock 命中放行切页（已消灭静态 `FloatingDockState._activeInstances` 与 `FloatingDock.hitTestGlobalPosition`）。
  - `MenuDragHandoff` / `MenuAnchorHandle`：封装触发器 `RenderBox`、点对点 `morphProgress` 通知与下拉指针交接载荷，替代全局单例实现按钮形变隐退与下拉直选交接。
  - `PageInteractionController` / `PageInteractionScope`：集中承载页面 `LayerLink`、宿主 `RenderBox`、`ModalRoute` 与组合活跃信号 `activeListenable`（同路由嵌套 Scope 复用父级信号，避免重复 `ModalRoute.of` 订阅）。
- **单一运动源 `_ShellPager`**（`Stack` + `Transform.translate`，零 `SnapshotWidget`、零交互锁整树 `setState`）：
  - `_positionNotifier`（`0.0` 课表 / `1.0` 学业 / `2.0` 设置）仅由 `FloatingDock.onPillProgress` 经 `followPill(progress)` 写入；`_indexNotifier`（`ValueNotifier<int>`）仅局部驱动 `FloatingDock`，`HomeShell` 切页全程 0 整树重建；`_onUpdateFlowChanged` 改用 `peekModalRoute(context)` 消除 `_ModalScopeStatus` 订阅。
  - **首帧仅建课表页 + 空闲错峰预建**：首帧仅建 `_schedulePage`（零冷启动回归），首帧后分别在 `450ms`、`+250ms` 且无活跃帧动画（`transientCallbackCount == 0`）的空闲窗口依次预建学业页与设置页至 `Offstage`（零 `HomeShell` 重建、零提前发网、零 Android 权限 IPC）；若用户在预建完成前操作底栏，仍由预览提示（`onTargetIndexHint`）与切页提交（`onIndexSelected` / `_switchToPage`）即时兜底挂载，建后常驻保活不丢状态。
  - **静止期 `Offstage` 隔离与细粒度局部刷新**：每页包裹 `Transform.translate(key: ValueKey('shell-page-$index')) -> AppMenuScope(activeListenable: _pageActiveNotifiers[index]) -> Offstage(!onstage) -> IgnorePointer(!active) -> TickerMode(selected) -> RepaintBoundary`。三项状态各由独立 `ValueNotifier<bool>` 局部更新；静止期非当前页启用 `Offstage` 隔绝布局/语义/合成，过渡期仅激活 `i == _activeIndex || (moving && |i - pos| < 1.0)` 参与滑动的页面。
- **`FloatingDock` 几何、单 `Ticker` 引擎与键盘免疫**：`height = 58.0`、`bottomMargin = 16.0`、`scrollBottomGap = 16.0`；`LayoutBuilder` 内采用确定性等宽分段几何（零 `GlobalKey` 测量、零 post-frame `localToGlobal`、零交互期 `setState`）。胶囊交互区外包独立 `RepaintBoundary`（隔绝悬停/透镜重绘穿透整页 `HomeShell`），静态胶囊底板与 `blurRadius: 18` 阴影独立置于 `Transform.scale` 外部的 `RepaintBoundary` 缓存；`FloatingDockMetrics` 改继承 `InheritedNotifier<ValueListenable<double>>`，`occupiedHeightOf(context, {listen: true})` 与 `contentInset(context, {listen: true})` 自动订阅高度变更（事件回调如 `AppSnackBar` 传 `listen: false`），`HomeShell.didChangeDependencies` 预置同源安全区估算高度消除冷启动 Frame 2 二次整表重建；`HomeShell` 固定 `resizeToAvoidBottomInset: false` 且底边距取 `max(padding.bottom, viewPadding.bottom)` 免疫软键盘；`FloatingDockItem` 实现值相等性并与 `_LensGlyphEntry` 共享 `DefaultTextStyle`（含 Windows `fontFamilyFallback`）。
- **单 `Ticker` 五大物理通道（`_DockPhysicsEngine`）**：

| 通道 | 参数 | 契约 |
| :--- | :--- | :--- |
| `_slideSim`（中心滑动） | `SpringDescription(1, 1150, 68)`（过阻尼 $\zeta\approx 1.002$），`_slideTolerance(2e-3, 4e-2)` | 同向续速上限 `_maxMonotonicSlideVelocity = 31.5`（$< |r_1| \approx 31.55$）保证严格单调零过冲；反向折返初速归零无反冲 |
| `_followX`（拖随） | `_followRate = 28.0`（`k = 1 - exp(-28*dt)`） | 帧率无关指数追随 `_dragX`，差 `<0.05px` 对齐 |
| `_liftSim`（鼓起） | 上 `(1, 520, 22)` / 下 `(1, 420, 36)`，`_liftTolerance(3e-3, 2e-2)` | 常态 `0`、悬停 `0.25`、按下/拖动 `1.0`；宽 `+16%`、高 `+34%`（`46 -> ~62dp`），仅内部内容微呼吸 `1 + 0.015*t`（不击穿外层静态阴影 `RepaintBoundary`） |
| `_stretch`（速度拉伸） | 二阶欠阻尼 `_stretchK = 340, _stretchC = 15`（$\zeta\approx 0.4$，子步积分稳定），`_fullStretchSpeed = 1500 px/s` | `target = (v/1500).clamp(-1,1)`；`w *= 1+0.30*|s|`、`h *= 1-0.14*|s|`、前缘偏移 `s*w*0.08`；纯视觉不影响 `livePillRect.center.dx` |
| `_edgeSim`（橡皮筋） | `(1, 420, 18)`，`_edgeTolerance(5e-2, 5e-1)` | 拖出边界位移 `sign * 10 * (1 - exp(-|over|/60))` |

- **Q1=A 单层全圆角 `RRect` 透镜（`_LensPainter(repaint: _engine)`）**：彻底移除非凸 `evenOdd` 超椭圆 `ClipPath`；底层静态灰按钮 `Row` 零裁剪、零动画重建；上层单一 `_LensPainter` 由 `_DockPhysicsEngine` 直驱重绘（水平滑动期 0 Widget rebuild），按凸全圆角 `RRect.fromRectAndRadius(rect, shortestSide/2)` 先绘胶囊底色（常态不透明 `restColor` 完全覆盖底层灰标，鼓起态微透白透镜 `alpha: 0.95`），再经 `canvas.clipRRect` 原地放大绘制预排版主色字形（`zoom = 1 + 0.28*elev`）并叠加细描边。
- **后台停帧收敛**：`TickerMode` 变 `false` 时 post-frame 调用 `_settleImmediatelyForDisabledTickers()` 停单 `Ticker` 并收敛（未松手回 `widget.index`，已提交直达 `_preview`）。

### 4.2 `TactileButton`、`TactileAppBar` 与 `_ZOrderedRow`

- **`TactileSurfaceStyle` 与 `TactileSurfaceScope` 四层合绘**：`elevated`（`surfaceContainerLowest` 无描边 + 轻柔模糊阴影 `BoxShadow(rgba(0,0,0,0.045), blur:8, offset:(0,2))`，禁用态 alpha `0.02`）、`tinted`（`surfaceContainerHigh` alpha `0.56`/禁用 `0.28`，无阴影无描边）、`transparent`（无底无阴影）。位于 `TactileSurfaceScope`（自带 `isRepaintBoundary = true`）内的相邻 `elevated` 按钮统一按「底板文字 → 全部阴影（复用常量 `MaskFilter.blur`）→ 全部纯白填充 → 全部前景」四层合绘，消除相邻模糊阴影压盖造成的视觉分层，且在按压放大/微拖拽重叠时自然同色融合；菜单触发按钮在作用域内不包 `FadeTransition`，直接由 `_RenderTactileSurfaceSlot` 监听 `morphOpacity` 零重建重绘。
- **单 `Ticker` 懒物理引擎（`_TactileMotionEngine`）**：
  - 静止态 **0 `Ticker`、0 `AnimationController`、0 `RouteActivitySubscription`、0 `PageInteractionScope` 依赖、0 `Scrollable` 祖先扫描、0 `MediaQuery` 依赖、0 `TickerMode` 活跃监听**；首次悬停/按下懒建单一 `Ticker` 同帧步进按压与微拖回弹，收敛即停帧并退订 `TickerMode`。
  - 按压 `_pressSpring(1, 1100, 40)`、释放 `_releaseSpring(1, 760, 46)`；按下 `1.0`、悬停 `0.22`；`pressAmplitude = (0.07 + 8.4 / max(24, extent)).clamp(0.095, 0.26)`，`scale = 1 + pressAmplitude * effectiveP`（36dp 约 `+26%`）。
  - 拖拽回弹 `_rubberSpring(1, 740, 45)`；`rubberBandDelta(delta, maxPull, 36.0)`（`motion_primitives.dart`），横上限 `6dp` / 纵 `7dp`；合并为单一 `Transform(alignment: Alignment.center, transform: matrix)`，静态 `DecoratedBox` 与子内容透传 `AnimatedBuilder.child` 零内容重建。
  - `_TactileArenaRecognizer`（继承 `PrimaryPointerGestureRecognizer`）：自带 `onTap`/`onMenuOpen` 时独占竞技场，不穿透外层 `ListTile`/`InkWell`；内嵌原生按钮位于滚动容器内超 `_touchSlop` 懒检测退让取消按压。
- **`onMenuOpen` 契约与三触发**：仅当 `onMenuOpen != null` 时懒分配 `MenuAnchorHandle`（支持外部注入或 `TactileSurfaceButton.anchorHandleOf(context)` 获取）并监听 `PageInteractionScope`（无外层 Scope 时降级 `peekModalRoute` + `RouteActivitySubscription`，零 `ModalRoute.of(context)`）。三触发：① 短按抬起（`paintBounds.inflate(6)` 或 `_touchSlop` 内）→ `onMenuOpen(ctx, null)`；② 非鼠标长按 `190ms`（`_holdTimer`）；③ 下拉 `delta.dy > 14 && delta.dy > |delta.dx| * 0.9` → 写 `MenuAnchorHandle.setPendingDrag(MenuDragHandoff(pointer, _lastPos))` 并调 `onMenuOpen(ctx, pointer)`。
- **点对点形变隐退（`MenuAnchorHandle.morphProgress`）**：前 `14%`（`_kMorphPressEnd`）退按压放大，前 `32%`（`_kMorphFadeEnd`）用 Hermite `u*u*(3-2*u)` 经稳定 `MutableDoubleAnimation`（`motion_primitives.dart`）直驱 `FadeTransition`（`RenderAnimatedOpacity` 零重建）降 `morphOpacity` 至 `0`；非菜单按钮不包 `FadeTransition`。
- **`TactileAppBar`**：`TactileSurfaceScope` 包裹 `AppBar(clipBehavior: Clip.none)`，解除默认 56dp 硬裁剪、自带重绘边界隔离正文重绘，并对顶栏相邻 `elevated` 按钮统一四层合绘（其他学期课表页 `_CompactWeekControl` 同样包裹 `TactileSurfaceScope`）。
- **派生按钮与轻量化**：`TactileIconButton`（`36×36`/r`18` + 内层无波纹 `IconButton`）、`TactileBackButton`（左偏 `12dp` `36×36` + 原生 `BackButton`）、`TactileActionButton`（`TactileActionVariant { filled, tonal, outlined, text }`，直接由单层 `TactileSurfaceButton(onTap:, semanticButton: true)` 承载，去除双层 Material 按钮嵌套）、`TactileOptionPill`（经 `TactileSurfaceButton(selected:)` 合并单一 `Semantics` 并移除冗余 `AnimatedContainer`）。
- **`_ZOrderedRow` / `_ZOrderedItem`**（`widget_settings_page.dart`，`_RenderZOrderedFlex`）：`PointerDown`/`Enter`/`Hover` 置 `elevatedChild`，`paint` 最后绘、`hitTestChildren` 最先测，防紧凑横排胶囊放大被右侧兄弟遮挡。

### 4.3 `AppMenu` 与 `AppMenuScope`

- **两层挂载与单点委托**：路由级（`_SmoothSlidePageTransition` `SlideTransition` 内）+ 标签页级（`_ShellPager` `Transform.translate` 内、`TickerMode` 外）。`AppMenuScope` 全量委托 `PageInteractionScope` 承载单一 `CompositedTransformTarget`/`LayerLink`/`hostRenderBox` 与路由活跃/覆盖（`routeCoveredListenable`）及 `TickerMode` 信号，无重复坐标层与 `ModalRoute.of` 订阅扩散；`showAppMenu` 与 `AppMenuScope.isActiveOf` 仅经作用域或 `peekModalRoute(context)` 查询路由，零 `ModalRoute.of(triggerContext)` 订阅泄漏。
- **零全局可变单例**：彻底清除 `_activeSession`、`activeAppMenuMorph`、`activeTactileDragStart`；活跃会话通过 `_OverlayMenuCoordinator` 的 `Expando<OverlayState>` 按 `OverlayState` 实例隔离，按钮隐退与下拉指针交接点对点经 `MenuAnchorHandle`（`morphProgress`/`takePendingDrag`）完成。
- **单阶段布局定位（零 Frame-0 `Opacity(0)+IntrinsicWidth`、零 Frame-1 重建）**：`showAppMenu` 经 `MatrixUtils.transformRect(box.getTransformTo(hostBox), Offset.zero & box.size)` 计算变换感知锚点矩形（兼容 `FittedBox` 等比缩放）；首帧单趟 `performLayout` 由 `_MenuListBox`（算齐自然宽度、精确 `itemRects`、总高度，并原生跳过被二级菜单覆盖行的绘制，零逐项 `Opacity`）与 `_MenuPositionLayout`（计算 `targetRect`/`alignX`/`openUp`/`liftSpan`/`isScrollable` 并偏移子卡片，外部点击不命中自身）同步填充 `_MenuLayoutMetrics`，外包 `CompositedTransformFollower(link, offset: Offset.zero)` 随页同步移动。
- **固定 sigma 解析式 RRect 阴影、单边界与最小化 `OpacityLayer`**：`RenderMenuMorphBox`（`isRepaintBoundary: true`）为菜单卡片唯一 `RepaintBoundary`；对等半径 `RRect` 使用常量 `const MaskFilter.blur(BlurStyle.normal, 9.75)`（`shadowBlurRadius == 16.0`，仅插值透明度 `0.045..0.15` 与纵向偏移 `2..6dp`，走 Impeller `RRectBlurContents` / Skia `GrRRectBlurEffect` 单 pass 解析式 GPU 着色器，无分层色带且稳态缓存 0 重绘）；仅在初段淡入/末段淡出 `0 < alphaByte < 255` 时使用 `_opacityLayer`，稳态与二级菜单内联展开零 `OpacityLayer`。
- **单 `Ticker` 七通道物理引擎（`_MenuMotionEngine`）**：合并宽高形变、按压抬升、越界橡皮筋与胶囊滑动/显隐/拉伸于单一 `Ticker`，按 `cardSignal` 与 `pillSignal` 分离通知（`_MenuPillPainter(repaint: engine.pillSignal)` 滑动零重建，仅显隐边界经 `ValueNotifier<bool> pillVisible` 挂载/卸载）；二级菜单首行箭头经 `MutableDoubleAnimation` 直驱 `RotationTransition`。

| 通道 | `SpringDescription(m, k, c)` | 特征 / 作用 |
| :--- | :--- | :--- |
| `_width` 展开 / 收起 | `(1, 960, 41)` / `(1, 1650, 74)` | $\zeta\approx 0.66$ `~325ms` / $\zeta\approx 0.91$ `~160ms`（收起继承速度） |
| `_height` 展开 / 收起 | `(1, 820, 37.5)` / `(1, 1900, 80)` | $\zeta\approx 0.65$ `~345ms` / $\zeta\approx 0.92$ `~160ms` |
| `_pillSlide` | `(1, 1150, 46)` | $\zeta\approx 0.68$，短菜单高亮胶囊滑动 |
| `_pillPresence`/`_pillStretch`/`_pressLift` | `(1, 960, 42)` / 回落 `(1, 320, 28)` | $\zeta\approx 0.68$，浮现（快隐 55ms easeOut）/拉伸/整卡按压放大（`liftSpan 3.2%..4.8%`） |
| `_rubberAnim` | `(1, 880, 50)` | $\zeta\approx 0.84$，出界整卡橡皮筋（横 `8dp`/纵 `10dp`）回弹 |

- **交互契约**：
  - **同按钮原地反转重开（`reverseReopen`）**：收起中途重点同按钮，直接复用同一 `_MenuSession` / `OverlayEntry` / `RenderMenuMorphBox`，重挂 `LocalHistoryEntry` 与 `Completer` 并将 `_width`/`_height` 弹簧从当前值与余速原地反向至 `1.0`（彻底淘汰双 Overlay `handoffClosingSession`）。
  - **二级级联菜单**：点击或按住停留 `380ms` 原地升起独立 `_AppMenu`（继承按压放大行位与倍率，右对齐展开/过冲全程锁死箭头水平仅原地旋转 `0.25` 圈，父菜单微退微暗并跳过覆盖行绘制）；并发关闭（`concurrentCloseFor`）时随父菜单向顶部触发按钮同步收拢淡出。
  - 短菜单（`!isScrollable`）：一指滑选、跨分割线按中线吸附 `_nearestSelectable`、滑出边界取消高亮（松手保持打开并复位）；长菜单（`isScrollable`）：交给 `SingleChildScrollView`，按住 `_MenuTile` 内部绘同源胶囊。
  - `_MenuBarrier`：`_RenderMenuBarrier.hitTest` 调 `DockRegionRegistry.hitTest(pos, route: modalRoute)`（经 `DockRegionScope` 注入）——落在 Dock 内返回 `false` 放行切页，同时 `_handleGlobalPointer` 同步收起菜单；其余菜单外区域全部拦截并 `onDismiss()`。
  - **失活与覆盖即刻清理**：`active` 失活、路由被上层覆盖（`isRouteCovered`）或 `TickerMode` 停帧时同步清理（构帧期自动延迟 `OverlayEntry`/`LocalHistoryEntry` 宿主卸载且首帧 `shellOpacity == 0` 零闪烁）；`allowConcurrentClose` 且 `tickersEnabled` 时允许伴随底部抽屉并发收起。

### 4.4 `WeekPager` 虚拟物理轨道与两级全学期预热

- **`WeekPager` / `WeekPagerController`**（`lib/widgets/week_pager.dart`）：
  1. **逻辑周次与物理轨道解耦**：以有序槽位 `_track` + 归一化 `_trackPos` + `ValueKey<int>(page)` 原地复用真页，单 `Ticker` 懒物理引擎（静止 0 `Ticker`，`TickerMode` 失活即收敛停帧）；窗口缩放自动保页居中。
  2. **手势一次一页**：`HorizontalDragGestureRecognizer(DragStartBehavior.down)` 起手零死区，按下不拖天然不打断在途动画；快滑以起手页为锚严格翻 1 页（连滑无缝追加、槽位硬封顶 `<= 3`），慢松 `1/3` 阈值吸附，`170ms` 无过冲落页弹簧；支持横向滚轮。
  3. **跨多周轻量飞掠**：单周 `180ms easeOut`；跨 2/3/4~6/7+ 周分别采样 `1/2/3/4` 个轻量 `ScheduleFlybyProxy` Canvas 掠过页（`230/270/310/340ms`，先快后慢 `Cubic(0.16, 0.90, 0.26, 1.0)` + 运动期 `10dp` 轻页缘边影），全程仅挂载 1 个目标真页、0 中间重型 Widget 建毁、落地 0 重建；飞掠中途手指拖拽自动将在屏掠过页原地升级为真页。
  4. **离屏隔离与错峰预挂**：非在屏槽位由 `Offstage` 严格隔离绘制/命中/语义（兼享 `RenderOffstage` 紧约束预布局）；开启 `neighborPreloadEnabled` 后每空闲帧最多补挂 1 个邻页。
- **双轨周次 + 两级全学期空闲预热**（`schedule_page.dart` / `term_schedule_page.dart`）：
  - `onShownPageChanged` 仅改 `_shownWeek`（局部刷新 `_WeekBar` & `_TodayFab`），停稳 `onSettledPageChanged` 才置 `_syncingFromPage = true` 写 `model.scheduleState.goToWeek(week)`。
  - `ScheduleWeekPrewarmer`（`schedule_grid_shared.dart` 共用调度器）：`_WeekView` / `_TermWeekView` 采集 `CourseBlockLayoutSnapshot`（复用周级 `CourseBlockStyleSpec` 预归一化样式），仅在 `TickerMode` 活跃且非外观拖动期静止 `90ms` 后按由近及远（`±1` 优先，继而全学期 `1..maxWeek`）每帧 post-frame 切片预热（`chunkSize = 3` 门或 `1.5ms` 即让出帧并 `ensureVisualUpdate()`）；按 `(scopeKey, maxWeek, layoutSnapshot)` 记录已热集合避免重复预热；`±1` 周预热完成后自动开启 `WeekPager(neighborPreloadEnabled: true)` 错峰挂邻页；网格画笔合并缓存时间轴 `ScheduleTimeAxisSpec`（LRU 驱逐显式 `.dispose()`）并去除内层冗余全屏 `RepaintBoundary`；`ScheduleFlybyProxy` 复用实测表头高度、缓存时间轴与 160 槽位文本 LRU（淘汰显式 `.dispose()`）；拖拽/翻页/外观滑块拖动或离屏立即取消预热。
  - **单周槽位 `_WeekPageSlot`**：局部监听 `appearanceNotifier` 与 `appearanceDragging`，外观滑块拖动期仅重排可见周，离屏缓存邻周推迟至松手或切入时一次性对齐。

### 4.5 `CourseBlock` 排版预算求解器（`lib/widgets/course_tile.dart`）

1. **样式对齐**：`titleStyle`（`11sp, h:1.25, w500, letterSpacing: 0`）与 `detailStyle`（`9sp, h:1.2, letterSpacing: 0`）显式锁 `letterSpacing: 0`，在 `build` 与 `prewarmEntry` 预合并 `DefaultTextStyle` 与 `boldText`，同一份 `effective*Style` 喂给 `_BlockPlan.solve` 与 `Text`。
2. **几何扣除**：外框 `top = (start-1)*rowHeight + 2`、`height = max(26, (end-start+1)*rowHeight - 4)`；冲突分栏 `gap = 2.5`、`width = max(24, (dayWidth-4)/slot.total - (slot.total>1 ? 2.5 : 0))`；内框扣 `_paddingX=3`/`_paddingY=3`（6dp）+ `borderWidth * 2`（普通 `1.0` / 考试 `1.2` / 同步冲突 `1.6`，由 `CourseBlock.borderWidthFor()` 统一计算）。
3. **`_BlockPlan.solve` 四步**：
   - Step 0：`TextPainter.computeLineMetrics().length` 测自然行数（常规课地点经 `roomOnly()` 剥校区；考试卡 `isExam == true` 保留完整地点 `.trim()` 且不受 `showTeacher` 开关影响）。
   - Step 1（超 `height + 1e-4` 砍行）：课程名压至 1 行 → 教师清零 → 地点逐行清零 → 课程名清零。
   - Step 2（回填）：地点 → 教师 → 课程名，满足 `fits()` 即保留。
   - Step 3（释余）：`titleLines >= titleNeeded` 且 `remaining > lineHeight` 时追加 `(remaining / lineHeight).floor()` 行兜底亚像素换行。
4. **容差与两级 LRU**：`fits()` 用 `_epsilon = 1e-4`；`_BlockPlan._cache` 为 `LinkedHashMap` LRU（`_maxCacheEntries = 1536`，宽高按 `(v * 1000).round()` 索引、颜色归一化为 `_cacheDummyColor`）；`_BlockPlan._fieldCache` 按 `(text, widthMilli, scaler, textDirection, locale, layoutStyle)` 缓存精确 `TextPainter` 自然/截断行高（`_maxFieldCacheEntries = 1024`，格子高度滑块拖动复用实测结果、零估算）。

### 4.6 其余公共组件契约

- **`StatusPopup`**（`status_popup.dart`）：三作用域 `HintScope.global`（`HomeShell`/`LoginPage` 顶层不动）、`schedule`/`academic`（随页平移）。`isGlobalPopupActive == true` 时局部气泡返 `null` 退避；`needLogin`/`needCaptcha` 下 `global` 返 `null`。`failed` 时只要 `onOpenDebug != null` 即显「调试」（含 `LoginPage` 与 `WEB_LOGIN_REQUIRED`）；`canRetry`（`academic` 恒 `true`；`global` 绑 `model.canRetryError`，即 `schedule != null && errorCode != 'WEB_LOGIN_REQUIRED'`）控制主按钮（`academic` 在 `error && model.academic.academicNeedsRelogin` 时开 `showActions`，显 `'重新登录'` 调 `clearAcademicHint` + `retryAfterSessionLoss`；`global` 按 `model.needsReloginError` 显 `'重新登录'` 否则 `'重试'`，统一调 `model.retry()`：先重试 `_pendingSchoolSwitchUrl` → `retryAfterSessionLoss()` → `_loadSchedule(forceForeground: true)` 成功保 1.5s `'已更新'`）。`isAcademicUpdateHint` 点击清提示并 `onNavigateToAcademic`（若停在历史学期先切回当前课表学期，再 `FloatingDock.animateToIndex(1)`）。
- **`AppSnackBar`**（`app_snack_bar.dart`）：弹前 `hideCurrentSnackBar()`；`_AppSnackBarPill`（最大宽 `420dp`，纯白描边无阴影）用 `TextPainter(maxLines: 1)` 测宽，单行 `999dp` 胶囊、多行 `20dp` 圆角卡；`aboveDock: true` 底距 `FloatingDock.contentInset(ctx) + 4`，否则 `40 + padding.bottom`。
- **`TimeWheelPicker`**（`time_wheel_picker.dart`）：`_Wheel` 每项 `Listener` 经 `pointerSignalResolver.register` 抢占鼠标滚轮实现单格滚动（`120ms easeOut`）。7 选择器：`showTimeWheel`（分钟数 `snapToFiveMinutes`）、`showTimeRangeWheel`（`_end <= _start` 禁确定并提示 `'结束时间要晚于开始时间'`）、`showDurationWheel`（5 分步进默认 `5..180`）、`showMonthDayWheel`（`ValueKey<int>(_month)` 换月夹取天数）、`showBigBreakWheel`、`showSectionCountWheel`（校验 `1 <= total <= maxSections(20)`）、`showWeekCalibrationWheel`（`1..maxWeek`，恢复默认返 `0`，取消返 `null`）。
- **`DesktopWidgetPreview`**（`desktop_widget_preview.dart`）：外包 `TextScaler.noScaling` 免疫系统大字；经 `WidgetPreviewSpec` 与 Android 原生 1:1 共享 6 档量化圆角无描边、零横网格线、轴宽 `max(18, 12*scale+4)` 与 `6dp/5dp` 块扣减、1–14 节贪心冲突泳道及下一节课超窄条（`<195dp`/`<170dp`）断点；`_PreviewColors.resolve` 与 `WidgetThemeResolver.kt` 同构（`opacity <= 0.01` 透明无框 `cornerClearance = 0`；`< 0.35` 用 `lowOpacityFactor` 提纯色对比度，无文字阴影）。标准尺寸：今日 4×2 `336×176` / 2×2 `176×176`；本周 4×4 `316×316`；下一节 2×2 `176×176` / 4×1 `336×76`。`buildSampleWidgetSnapshot` 固定 `10:40` 第 2 周。

---

## 5. 页面级 `Listenable` 订阅隔离与交互契约（`lib/pages/*`）

> **铁律**：`AppModel` 为纯容器（非 `ChangeNotifier`），所有页面必须按最小职责订阅细分控制器通道（`test/rebuild_scope_test.dart` 与 `test/architecture_guard_test.dart` 守护）。

### 5.1 全量页面订阅隔离总表

| 页面 / 区域 | 订阅的 `Listenable` | 触发重建事件 | 严格隔离（0 重建） |
| :--- | :--- | :--- | :--- |
| `_AppShell` (`main.dart`) | `routeNotifier` | `AppStatus`/错误码/课表有无/验证码切换 | 提示气泡、刷新转圈、切周、学业、偏好 |
| `HomeShell` | State 听 `updateFlow`；顶层气泡 `hints + routeNotifier` | 下载完成/失败（弹 SnackBar）；全局提示（仅气泡） | 切周、局部提示、偏好（`HomeShell` 自身 0 重建） |
| `SchedulePage` `_WeekBar` | `scheduleState + routeNotifier + currentTermExamsNotifier` + `_shownWeek` | 手势跨页、切周、课表加载完成、考试周次边界变动 | 气泡、刷新转圈、成绩/历史学期、设置 |
| `SchedulePage` 刷新键 | `routeNotifier + refreshingNotifier` | `status == ready`、`refreshing` 切换 | 切周、气泡、外观滑块 |
| `SchedulePage` `_UpdateStatusButton` | `updateFlow` | 发现更新、下载进度/完成/失败 | 课表与学业一切变化 |
| `SchedulePage` `_WeekPager` | 外：`routeNotifier + scheduleState + prefsNotifier + currentTermExamsNotifier`（三点 `_MoreMenu` 另听 `scheduleOverlay`）；页槽 `_WeekPageSlot`：`appearanceNotifier + appearanceDragging + _shownWeek`；翻页：`weekNotifier` | 课表/学期/偏好/本学期考试重建翻页器；外观变动仅经 `_WeekPageSlot` 重排可见周（拖动期推迟离屏邻周）；`weekNotifier` 仅滚 PageController | 滑周中不写 `model.scheduleState.week`；气泡/`refreshing`/成绩与历史学期不重建网格；外观滑块拖动不重建 `_WeekPager` 与离屏邻周 |
| `SchedulePage` `_TodayFab` | `_shownWeek + routeNotifier + scheduleState` | 显示周是否等于 `currentWeekOfToday` | 气泡、刷新转圈、学业 |
| `SchedulePage` `StatusPopup` | `hints + routeNotifier + refreshingNotifier` | `scheduleHint` / 全局退避 | 切周、偏好 |
| `AcademicPage` 主体 / 气泡 | 主体：`academic + scheduleState`；气泡：`hints + routeNotifier + academic` | 考试/成绩/评教/学业学期/`termStart`；`academicHint` | 课表切周、课表提示、偏好 |
| `TermSchedulePage` | 顶栏/主体：`termSchedule`；周次条：`_shownWeek`；清单：`examFilter + courseSort`；周网格局部：`prefsNotifier + appearanceNotifier` | 他学期切期、加载/刷新、翻周局部刷新、筛选/排序局部刷新、网格作息与外观变动 | 翻周/筛选/排序/外观变化对顶栏 0 重建；首帧未切课程视图 0 归类计算；主课表/学业/调课 0 干扰 |
| `SettingsPage` | 主体：`prefsNotifier`；权限卡：`_statusNotifier` | 偏好开关/作息/调课/校准/代理、账号身份 | 后台刷新无内容与身份变更（`hydrate` 不发 `prefsNotifier`）、切周、气泡、学业 |
| `AppearanceSheet` / `ReschedulePage` / `TimetableListPage` / `SchoolAddressPage` | `AppearanceSheet`：`appearanceNotifier + effectiveCellHeight`；`ReschedulePage`：`scheduleOverlay + scheduleState`；`TimetableListPage`/`SchoolAddressPage`：`prefsNotifier` | 对应外观/调课变更层/作息与节数/地址簿与线路 | 气泡、切周、后台刷新、学业 |
| `AboutPage` / `UpdateProxyPage` | `prefsNotifier` | `selectedUpdateProxy` / `customUpdateProxies` | 课表、周次、学业 |
| `LoginPage` / `CaptchaPage` | `LoginPage` 横幅 `routeNotifier`、气泡 `hints + routeNotifier`；`CaptchaPage` `routeNotifier` | 登录态/验证码/全局错误提示 | 偏好、切周、学业 |
| `TimetableEditPage` / `ChangelogPage` / `DebugPage` | `TimetableEditPage` 本地 `_draft`；`ChangelogPage` 本地 `_releases`（`open()` 24ms 竞速直出 + 行级懒切片）；`DebugPage` `Listenable.merge`（`routeNotifier` + `scheduleState` + `academic` + `diagnostics` + `_refreshTick`） | 仅局部交互 / 零写死等待直出 / 调试闭环实时刷新 | 不订阅根 `AppModel` 通道 |
| `ReminderPage` | 设置卡：`prefsNotifier + _statusNotifier`；权限/诊断卡：仅 `_statusNotifier` | 提前量拖动仅局部 `_leadDraft`；原生状态仅刷权限/诊断卡 | 三卡互不波及，不整页 rebuild |
| `WidgetSettingsPage` | 主体：`prefsNotifier`（State 合并听 `scheduleState + scheduleOverlay + prefsNotifier + showExamsInScheduleNotifier + academic + currentTermExamsNotifier + routeNotifier` 仅源 key 变才后台重建 `_cachedRealSnapshot`）；计数：`_pinnedCounts` | 滑块拖动仅改局部草稿（**0 次 `buildSnapshot()`**），`onChangeEnd` 持久化 | 滑块拖动不重算 14 天快照 |

### 5.2 各页面核心交互与特例明细

- **`SchedulePage`**：首帧 `model.checkAutoUpdate`（同会话一次），`dispose` 调 `model.updateFlow.cancelAutoUpdate()`；三点 `_MoreMenu` 含其他学期课表（跳独立叶页 `TermSchedulePage`）/分隔线/校准周次（调共享 `showCalibrateSheet`）/作息表/教务地址/分隔线/外观（双页签 `尺寸` | `显示` 复用 `SchedulePillSwitch` + 拖动滑块透视，仅触发 `appearanceNotifier`，按当前页签重置）/调课；周次条 `showWeekPicker(centerHorizontally: true, maxHeight: 340)`；表头 `_DayHeader` 当天 `primary 20%` 高亮、调休/放假微标点击弹 `_showDayBannerSheet`；网格订阅 `FloatingDockMetrics` 实测净空 `clearHeight = maxHeight - occupiedHeightOf`，开启 `autoFitCellHeight` 时按 `max(minCellHeight, floor(clearHeight / rows))` 动态铺满一屏，无备注且 `gridHeight <= clearHeight + 0.5` 时不追加底部滚动留白并锁死滚动（`NeverScrollableScrollPhysics`），超出净空或开启 `showScheduleRemarksSection` 时恢复滚动与底部呼吸留白。
- **`AcademicPage`**：支持 `isActiveListenable`（`HomeShell` 单次实例化常驻缓存）并叠加 `TickerMode` 活跃门控，离屏或被二级页遮挡时立即取消考试跃迁 `Timer`，回到活跃态后恢复检查；`isActive && exams.isEmpty && grades.isEmpty && !academicLoading && !isNotEvaluated` 才 post-frame 调 `loadAcademicData()`。`sortAcademicExams(exams, now)` 三级排序：Tier 0（`!isExamPast && startTime != null`：日期 → 有 `\d{1,2}:\d{2}` 优先 → `startTime` → `endTime` → 课名，**首条提取为 `NextExamHeroCard` 不在列表重复**）、Tier 1（`startTime == null`，课名升序）、Tier 2（`isExamPast`，沉底标「已结束」，`startTime` 升序）。状态区间严格按半开切分：`isExamPast` 为 `!end.isAfter(now)`（`now >= effectiveEndTime`），`NextExamHeroCard`「正在进行」为 `!now.isBefore(start) && now.isBefore(effectiveEnd)`（`start <= now < effectiveEnd`）。页内挂单次跃迁 `Timer`（取未来最早 `startTime`/`effectiveEndTime`/次日零点，全结束或空态自动取消）并经 `AppLifecycleListener`（`onShow`/`onResume`）校验过期即刷新，杜绝同日回前台或停留跨点停留在「正在进行」。`formatExamTimeLabel(exam, currentTermStart)` 仅当前学期（`currentTermId == model.scheduleState.termId && loadedAcademicTerm == model.scheduleState.termId`）且不早于开学周一且原串无周次/星期时追加 `'·第X周 周X'`。`_LazyCardSegment` + `_CardSegmentShape` 在 `SliverList.builder` 实现整卡外观 + Sliver 懒建；成绩标题右侧在多于 1 门成绩时展示共享 `SortPillButton`（页内态，不持久化、不触发 `AcademicController` 通知，复用 `showAppMenu` 切字段并一键翻方向）；成绩项点击展开分项明细（`_GradeComponentsPanel` 仅在展开态按需建树，顶部 `_WeightDistributionBar` 胶囊分段占比条 + `Row`/`Expanded` 自适应分项指标卡网格，智能去重与头部一致的「总评」行；未命中批量分项时自动走单科备用接口并缓存，老缓存缺 `jxb_id` 时行内引导刷新并保持展开态）。
- **`SettingsPage`**：按分组以 `ListView.builder(addAutomaticKeepAlives: false)` 懒构建；课表分组「自动同步课表与学业」（副标题「打开 App 时自动同步数据」）展开「最小同步间隔」`_IntervalStepper`（按小时 `minAutoRefreshIntervalMinutes` 60 .. `maxAutoRefreshIntervalMinutes` 1440），与关于区「自动检查新版本」语义区分；校准周次复用 `widgets/calibrate_sheet.dart`；Android 专属设置区经 `if (qust.no_android_ui)` 条件导入 `android_settings_section.dart`（Windows 静态切 `android_settings_section_stub.dart`），其中 `_ReminderAndWidgetCard` 延迟至首次可见（`_isTabActive`）再查原生权限状态，且 `AppLifecycleState.resumed` 按可见态刷新；`_PasswordDialog` 先 `model.changePassword` 真登录验证通过再覆盖存储；`_confirmSignOut` 调 `signOut()` + `reminders?.cancelAll()` + `desktopWidgets?.syncNow()`。
- **`AppearanceSheet`**：透视背景 `_SheetSurfacePainter` 与滑块标题底衬 `_GhostHeaderBackdropPainter` 走零 `saveLayer` `CustomPaint(repaint:)`、合并拖拽条与顶栏为单 `FadeTransition`、`_AutoFitChip` 改直调颜色 Alpha 去 `Opacity`；格子高度 `50..120`（2px 步进）与字号 `80%..140%`（量化 `0.05` 步进）、共享 `TickedSliderTrackShape` 默认值靶点与归位震动；滑块仅走 `appearanceNotifier` 并经 `onDraggingChanged` 通知 `SchedulePage` 暂停离屏邻周重排与预热，非自动铺满态忽略 `effectiveCellHeight` 回传防双重建，关闭 `flushAppearance()`。
- **`ReschedulePage`**：以 `ListView.builder(addAutomaticKeepAlives: false)` 懒构建放假/整天调课、单课/整课补丁与自建课条目，入口关联 `showDayOverrideEditorSheet` / `showCustomCourseEditorSheet` / `showSyncConflictCenterSheet`。
- **`TimetableListPage` & `TimetableEditPage`**：三段节数入口 `showSectionCountWheel`；多作息表上限 `maxTimetables = 20`，新建草稿不落盘直传 `initial`；编辑页 `PopScope(canPop: !_dirty)` 拦未保存改动、快捷生成 `buildSections` 预览确认、点对勾 `upsertTimetable`。
- **`SchoolAddressPage`**：内置 `presetSchoolUrls` 与当前线路隐藏删除；`knownSchools` 快捷 Chip；`MediaQuery.removeViewInsets` 防软键盘挤压；切换地址 `popUntil(isFirst)` + `changeSchool`。
- **`LoginPage` & `CaptchaPage`**：`LoginPage` 学号经 `model.session.loginPrefillUsername` 预填最近历史账号、可折叠高级教务地址面板（`changeSchool(address, relogin: false)` + `signIn`），并接受 `main.dart` 注入的 `onOpenDebug` 供报错气泡与高级面板直达调试页；`CaptchaPage` `_cachedImageBase64` 记忆化防重复 `base64Decode`、固定 `captchaSurface`、输入框派生淡化提示色并锁 `letterSpacing: 0`。
- **`DebugPage`**：由 `collectDiagnosticSnapshot()` 单一快照驱动的四页签诊断中心（概览含体检状态徽章与行内修复动作 / 统一时间线按时间戳合流 HTTP 请求与诊断事件 / 课表与学业 / 提醒与小组件），`_LazyJsonTile` 展开懒格式化 JSON，顶栏一键导出脱敏 JSON 诊断包（复制/存文件）。按 **Q4=A** 经 `showDestructiveTools = kDebugMode` 在正式版隐藏高危破坏性按钮（清除学业数据 / 清除 Cookie / 强停流体云 / 清空原生快照）。`LoginPage` 报错与高级展开区可直达。
- **`AboutPage` / `ChangelogPage` / `LicenseTextPage`**：`AboutPage` 经 `model.updateFlow.cleanOldUpdateFiles()`/`model.checkForUpdates()`/`model.updateFlow.openExternalUrl()` 查更与开链（用 `Theme.of(context).platform` 判平台，禁引 `dart:io`/`url_launcher`/`UpdateService()`，不做二级页预热）；`ChangelogPage.open()`（行级懒切片 `_ChangelogRow` + `_ChangelogSliceShape` + `ListView.builder`）与 `LicenseTextPage.open()`（按段 `ListView.builder`）推入路由前给予 24ms 极短竞速窗口（`< 64KB` 直接解析约 1~2ms 即就绪），命中时携带数据在 Frame 0 一次性构建并缓存进路由 `RepaintBoundary`（260ms 滑入全程 0 骨架、0 `setState`、0 写死等待、满帧滑入）；仅真正慢加载超 24ms 时才先推入骨架并在数据返回后 140ms 淡入。
- **`UpdateDialog`**：`barrierDismissible: false`；四阶段：`available`（清洗 CI 表 `_ReleaseNotesView`，Android 先检 `canInstallPackages()` 并在 `resumed` 调 `refreshInstallPermissionAndAutoInstall()`）→ `downloading`（后台下载仅收起、顶栏 `_UpdateStatusButton` 显进度；「取消下载」调 `cancelDownload()`）→ `readyToInstall`（Android「立即安装」/ Windows「立即重启更新」）→ `error`（经 `controller.openExternalUrl(fallbackDownloadUrl)` 浏览器下载 / 重试）。
- **`UpdateProxyPage`**：经 `model.updateFlow.testProxy()` 并发测速，顶栏「测速全部节点」测速期间转圈禁用防连点并复用在途单节点测速任务，全部完成后恢复；预设节点源自 `update_models.dart`（延迟着色 + API 诊断 Chip）。
- **`ReminderPage`**：分组 `ListView.builder(addAutomaticKeepAlives: false)` 懒构建；提前量滑块 `_leadDraft` 松手提交 + `_queuedLeadMinutes` 串行合并、流体云开关、立即重排/预览/5s/60s 测试提醒；`AboutPage`/`LicenseTextPage`/`ChangelogPage`/`ReschedulePage`/`TimetableListPage`/`TimetableEditPage`/`SchoolAddressPage`/`UpdateProxyPage` 均直接采用 `ListView`/`ListView.builder(addAutomaticKeepAlives: false)`（已移除 `TransitionCacheExtentBuilder` 消除尾帧 `0→250dp` 突刺与 `_ModalScopeStatus` 订阅泄漏）。
- **`WidgetSettingsPage`**：混入 `RouteSettledStateMixin`，经 `widgetService.ensureLivePinnedUpdates()` 与 `widgetService.livePinnedCounts` 订阅置顶数（禁直接引 `MethodChannelDesktopWidgetGateway`）；Frame 0 O(1) 复用 `widgetService.lastSnapshot` 直出吸顶 `SliverPersistentHeader` 预览舞台（零主线程同步 `buildSnapshot()`），并在 `initState` 立即走 `runInBackground(() => computeWidgetSettingsSnapshots(...))`，待 `onRouteSettled()` 统一提交并触发置顶数查询；`_ZOrderedRow` 精选预设条、恢复默认支持撤销。

/// 应用设置持久化。
///
/// 存这几类东西：
///  1. 每个学期的"第 1 周周一"（用户校准过才有）；
///  2. 作息时间表列表（多张、按生效日切换）+ 上次的快捷设置参数；
///  3. 课表节数（上午 / 下午 / 晚上各几节，全局设置，所有作息表共用）；
///  4. 课表格子里显不显示教师 / 上课地点；
///  5. 外观：格子高度与课程卡片文字缩放；
///  6. 数据静默同步（课表与学业）开关与最小间隔、调课规则；
///  7. 课前提醒开关与提前量（schema 9）。
///
/// 为什么不复用 Cookie 快照文件：那个是会话资产（可清可重建），
/// 这里是用户资产（清 Cookie 不该丢），分开存。
///
/// 版本迁移（当前 schema 18）：读到旧版的单个 `sectionCount` 整数时按 4/4/其余
/// 拆成三段，避免升级后节数被重置；教务地址采用覆盖式模型（仅持久化
/// `customSchools` / `customSchool`，空值动态跟随 `defaultSchool.baseUrl`）；
/// schema 18 新增 `themeMode`（`system` / `light` / `dark`，默认跟随系统）；
/// 任何缺失字段一律回落到默认值。
library;

// 命名参数不允许以下划线开头，所以构造函数里只能显式赋值给私有字段。
// ignore_for_file: prefer_initializing_formals

import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'diagnostics/diagnostic_models.dart'
    show redactStudentId, redactStudentName;
import 'reminder_planner.dart';
import 'safe_json_file.dart';
import 'schedule_engine/projection_engine.dart' show LegacyRescheduleRule;
import 'school.dart';
import 'timetable.dart';
import 'updater/update_models.dart';
import 'widget_style.dart';

export 'schedule_engine/projection_engine.dart' show LegacyRescheduleRule;
export 'updater/update_models.dart'
    show defaultUpdateProxyUrl, presetUpdateProxies;

const int preferencesSchema = 18;

/// 应用主题模式（纯 Dart 枚举，避免 `lib/src/` 依赖 `flutter/material.dart`）。
enum AppThemeMode {
  system('system', '跟随系统'),
  light('light', '浅色'),
  dark('dark', '深色');

  const AppThemeMode(this.wireName, this.label);

  final String wireName;
  final String label;

  static AppThemeMode parse(String? raw) {
    if (raw == null) return defaultThemeMode;
    for (final mode in values) {
      if (mode.wireName == raw) return mode;
    }
    return defaultThemeMode;
  }
}

/// 默认主题模式：跟随系统深浅色。
const AppThemeMode defaultThemeMode = AppThemeMode.system;

/// 启动时是否自动检查应用新版本（默认开启，区别于课表/学业数据静默同步）。
const bool defaultAutoCheckUpdate = true;

/// 课表格子高度是否自动铺满一屏（默认关闭，使用固定格子高度）。
const bool defaultAutoFitCellHeight = false;

/// 课表页下方是否显示课表备注（默认关闭）。
const bool defaultShowScheduleRemarks = false;

/// 周课表（及本周桌面小组件）是否显示考试（默认开启）。
const bool defaultShowExamsInSchedule = true;

/// 课表格子（一节那一行）的高度，逻辑像素。
///
/// 下限保证三行字（课名 / 教师 / 地点）还是放得下，上限是"再高就太浪费屏幕"。
const double minCellHeight = 50;
const double maxCellHeight = 120;
const double defaultCellHeight = 60;

/// 课程卡片里的文字缩放（只影响卡片，不影响时间列等其他文字）。
const double minCourseTextScale = 0.8;
const double maxCourseTextScale = 1.4;
const double defaultCourseTextScale = 1.0;

/// 把格子高度夹进合法区间。
double clampCellHeight(double value) {
  if (value.isNaN) return defaultCellHeight;
  return value.clamp(minCellHeight, maxCellHeight).toDouble();
}

/// 把文字缩放夹进合法区间。
double clampCourseTextScale(double value) {
  if (value.isNaN) return defaultCourseTextScale;
  return value.clamp(minCourseTextScale, maxCourseTextScale).toDouble();
}

/// 数据静默同步（课表与学业）的最小间隔（分钟）范围与默认值。
const int minAutoRefreshIntervalMinutes = 60;
const int maxAutoRefreshIntervalMinutes = 1440;
const int defaultAutoRefreshIntervalMinutes = 180;

int clampAutoRefreshIntervalMinutes(int value) =>
    value.clamp(minAutoRefreshIntervalMinutes, maxAutoRefreshIntervalMinutes);

class Preferences {
  Preferences._({
    required Map<String, String> termStarts,
    required List<Timetable> timetables,
    QuickSetup? quickSetup,
    Map<PeriodGroup, int>? sectionCounts,
    List<String>? customSchools,
    String customSchool = '',
    Map<String, String>? lastAccounts,
    Map<String, String>? lastStudentNames,
    bool showTeacher = true,
    bool showLocation = true,
    double cellHeight = defaultCellHeight,
    bool autoFitCellHeight = defaultAutoFitCellHeight,
    double courseTextScale = defaultCourseTextScale,
    bool autoRefresh = true,
    int autoRefreshIntervalMinutes = defaultAutoRefreshIntervalMinutes,
    List<LegacyRescheduleRule> legacyReschedules =
        const <LegacyRescheduleRule>[],
    bool showScheduleRemarks = defaultShowScheduleRemarks,
    bool showExamsInSchedule = defaultShowExamsInSchedule,
    AppThemeMode themeMode = defaultThemeMode,
    bool reminderEnabled = false,
    int reminderLeadMinutes = defaultReminderLeadMinutes,
    ReminderStyle reminderStyle = defaultReminderStyle,
    String selectedUpdateProxy = defaultUpdateProxyUrl,
    List<String>? customUpdateProxies,
    bool autoCheckUpdate = defaultAutoCheckUpdate,
    DesktopWidgetConfigSet? widgetConfig,
    SafeJsonFile? store,
    bool didResetFromCorruption = false,
  }) : _termStarts = termStarts,
       _timetables = timetables,
       _quickSetup = quickSetup,
       _sectionCounts = clampCounts(sectionCounts ?? defaultSectionCounts),
       _customSchool = _normalizeCustomSchool(customSchool),
       _customSchools = _normalizeCustomSchools(
         customSchools ?? const <String>[],
         extra: _normalizeCustomSchool(customSchool),
       ),
       _lastAccounts = lastAccounts ?? <String, String>{},
       _lastStudentNames = lastStudentNames ?? <String, String>{},
       _showTeacher = showTeacher,
       _showLocation = showLocation,
       _cellHeight = clampCellHeight(cellHeight),
       _autoFitCellHeight = autoFitCellHeight,
       _courseTextScale = clampCourseTextScale(courseTextScale),
       _autoRefresh = autoRefresh,
       _autoRefreshIntervalMinutes = clampAutoRefreshIntervalMinutes(
         autoRefreshIntervalMinutes,
       ),
       _legacyReschedules = legacyReschedules,
       _showScheduleRemarks = showScheduleRemarks,
       _showExamsInSchedule = showExamsInSchedule,
       _themeMode = themeMode,
       _reminderEnabled = reminderEnabled,
       _reminderLeadMinutes = clampReminderLead(reminderLeadMinutes),
       _reminderStyle = reminderStyle,
       _selectedUpdateProxy = normalizeUpdateProxyUrl(selectedUpdateProxy),
       _customUpdateProxies = customUpdateProxies != null
           ? List<String>.from(customUpdateProxies)
           : <String>[],
       _autoCheckUpdate = autoCheckUpdate,
       _widgetConfig = widgetConfig ?? DesktopWidgetConfigSet.defaults(),
       didResetFromCorruption = didResetFromCorruption,
       _store = store;

  /// 本地文件与备份均损坏、被迫恢复为出厂默认值时为 `true`。
  final bool didResetFromCorruption;

  /// 持久化落盘失败回调（供状态层温和提示用户）。
  void Function(Object error)? onWriteError;

  /// 持久化落盘成功回调。
  void Function()? onWriteSuccess;

  final Map<String, String> _termStarts;
  List<Timetable> _timetables;
  QuickSetup? _quickSetup;

  /// 课表显示多少节。**全局设置**（不属于某一张作息表）：
  /// 每张表只是"这些节分别几点上"，节数由这里统一决定。
  Map<PeriodGroup, int> _sectionCounts;

  /// 用户自定义的教务地址列表与当前显式覆盖地址（为空表示动态跟随 `defaultSchool.baseUrl`）。
  List<String> _customSchools;
  String _customSchool;

  /// 每个学校上次登录用的账号（`baseUrl → 账号`）。
  ///
  /// 必须本地存：凭据是按「地址|账号」存进安全存储的，账号为空就取不到密码，
  /// Cookie 失效后也就无法自动重登。不能指望从 Cookie 里读身份——
  /// 免登冷启动时协议层拿不到用户名。
  Map<String, String> _lastAccounts;

  /// 每个学校上次登录记录的学生姓名（`baseUrl → 姓名`）。
  ///
  /// 本地持久化：冷启动时与学号一同直接展示在设置页与调试页，避免阻塞主课表流程。
  Map<String, String> _lastStudentNames;

  /// 课表格子里是否显示教师 / 上课地点。
  ///
  /// 格子小的时候三行文字挤不下，有人只想看"什么课、在哪上"，
  /// 所以做成开关而不是一律全显示。
  bool _showTeacher;
  bool _showLocation;

  /// 外观：课表格子高度、是否自动铺满一屏与课程卡片文字缩放。
  double _cellHeight;
  bool _autoFitCellHeight;
  double _courseTextScale;

  /// 静默更新：是否开启 + 最小间隔（分钟）。
  bool _autoRefresh;
  int _autoRefreshIntervalMinutes;

  /// 旧版 `reschedules` 一次性迁移队列（迁移至变更层后清空，不再提供运行时写入口）。
  List<LegacyRescheduleRule> _legacyReschedules;

  /// 作息表与全局节数修改版本号（仅在 `setSectionCounts` / `saveTimetables` 时递增）。
  int _timetableRevision = 0;
  int get timetableRevision => _timetableRevision;

  /// 是否在课表页下方显示"备注"（实践课程 / 其他课程）。
  bool _showScheduleRemarks;

  /// 是否在周课表（及本周桌面小组件）中显示考试（schema 17，默认开启）。
  bool _showExamsInSchedule;

  /// 应用主题模式（schema 18，默认跟随系统）。
  AppThemeMode _themeMode;

  /// 课前提醒：总开关与提前量（分钟）。
  ///
  /// 默认关闭：通知权限、精确闹钟权限都要用户自己点，静默打开只会
  /// "开了也不响"。提前量是 1~60 分钟的任意整数（界面上是滑块）。
  bool _reminderEnabled;
  int _reminderLeadMinutes;

  /// 提醒形态：横幅 or 流体云（schema 10）。
  ReminderStyle _reminderStyle;
  String _selectedUpdateProxy;
  List<String> _customUpdateProxies;
  bool _autoCheckUpdate;
  DesktopWidgetConfigSet _widgetConfig;

  final SafeJsonFile? _store;

  /// 内存实例（测试用；不落盘）。可预置学期起始日、时间表与节数。
  factory Preferences.inMemory({
    Map<String, String>? termStarts,
    List<Timetable>? timetables,
    QuickSetup? quickSetup,
    Map<PeriodGroup, int>? sectionCounts,
    List<String>? customSchools,
    String customSchool = '',
    Map<String, String>? lastAccounts,
    Map<String, String>? lastStudentNames,
    bool showTeacher = true,
    bool showLocation = true,
    double cellHeight = defaultCellHeight,
    bool autoFitCellHeight = defaultAutoFitCellHeight,
    double courseTextScale = defaultCourseTextScale,
    bool autoRefresh = true,
    int autoRefreshIntervalMinutes = defaultAutoRefreshIntervalMinutes,
    List<LegacyRescheduleRule> legacyReschedules =
        const <LegacyRescheduleRule>[],
    bool showScheduleRemarks = defaultShowScheduleRemarks,
    bool showExamsInSchedule = defaultShowExamsInSchedule,
    AppThemeMode themeMode = defaultThemeMode,
    bool reminderEnabled = false,
    int reminderLeadMinutes = defaultReminderLeadMinutes,
    ReminderStyle reminderStyle = defaultReminderStyle,
    String selectedUpdateProxy = defaultUpdateProxyUrl,
    List<String>? customUpdateProxies,
    bool autoCheckUpdate = defaultAutoCheckUpdate,
    DesktopWidgetConfigSet? widgetConfig,
  }) => Preferences._(
    termStarts: termStarts ?? <String, String>{},
    timetables: timetables ?? <Timetable>[defaultTimetable()],
    quickSetup: quickSetup,
    sectionCounts: sectionCounts,
    customSchools: customSchools,
    customSchool: customSchool,
    lastAccounts: lastAccounts,
    lastStudentNames: lastStudentNames,
    showTeacher: showTeacher,
    showLocation: showLocation,
    cellHeight: cellHeight,
    autoFitCellHeight: autoFitCellHeight,
    courseTextScale: courseTextScale,
    autoRefresh: autoRefresh,
    autoRefreshIntervalMinutes: autoRefreshIntervalMinutes,
    legacyReschedules: legacyReschedules,
    showScheduleRemarks: showScheduleRemarks,
    showExamsInSchedule: showExamsInSchedule,
    themeMode: themeMode,
    reminderEnabled: reminderEnabled,
    reminderLeadMinutes: reminderLeadMinutes,
    reminderStyle: reminderStyle,
    selectedUpdateProxy: selectedUpdateProxy,
    customUpdateProxies: customUpdateProxies,
    autoCheckUpdate: autoCheckUpdate,
    widgetConfig: widgetConfig,
    store: null,
  );

  static Future<Preferences> open({
    String fileName = 'app_prefs.json',
    Directory? directory,
  }) async {
    final targetDir = directory ?? await getApplicationSupportDirectory();
    return openFile(File('${targetDir.path}/$fileName'));
  }

  /// 从指定设置文件安全打开设置（支持 `.bak` 自动恢复与损坏检测）。
  static Future<Preferences> openFile(File file) async {
    final store = SafeJsonFile(file);
    final readResult = await store.readJson(
      isValid: (decoded) => decoded is Map<String, dynamic>,
    );
    final data = readResult.data;
    if (data is Map<String, dynamic>) {
      return _fromDecodedMap(data, store: store);
    }
    return _fromDecodedMap(
      const <String, dynamic>{},
      store: store,
      didResetFromCorruption: readResult.hadUnrecoverableCorruption,
    );
  }

  static bool _isPresetSchool(String url) =>
      presetSchoolUrls.any((String preset) => sameSchool(preset, url));

  static String _normalizeCustomSchool(String raw) {
    final text = raw.trim();
    if (text.isEmpty || sameSchool(text, defaultSchool.baseUrl)) return '';
    return text;
  }

  static List<String> _normalizeCustomSchools(
    Iterable<String> raw, {
    String extra = '',
  }) {
    final result = <String>[];
    void addIfCustom(String url) {
      final text = url.trim();
      if (text.isEmpty || _isPresetSchool(text)) return;
      if (result.any((String item) => sameSchool(item, text))) return;
      result.add(text);
    }

    for (final String url in raw) {
      addIfCustom(url);
    }
    if (extra.isNotEmpty) addIfCustom(extra);
    return result;
  }

  /// 从 JSON 文本恢复设置（[open] 的核心逻辑）。
  ///
  /// 单独抽出来是为了能测迁移：schema 1 只有 `termStarts`，
  /// 读到没有 `timetables` 的旧文件时必须自动补一张默认表，
  /// 否则用户升级后课表没有作息可读。
  static Preferences decode(String text, {File? file}) {
    final store = file == null ? null : SafeJsonFile(file);
    if (text.trim().isEmpty) {
      return _fromDecodedMap(const <String, dynamic>{}, store: store);
    }
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map<String, dynamic>) {
        return _fromDecodedMap(decoded, store: store);
      }
      return _fromDecodedMap(
        const <String, dynamic>{},
        store: store,
        didResetFromCorruption: true,
      );
    } catch (_) {
      return _fromDecodedMap(
        const <String, dynamic>{},
        store: store,
        didResetFromCorruption: true,
      );
    }
  }

  static Preferences _fromDecodedMap(
    Map<String, dynamic> decoded, {
    SafeJsonFile? store,
    bool didResetFromCorruption = false,
  }) {
    var termStarts = <String, String>{};
    final timetables = <Timetable>[];
    QuickSetup? quickSetup;
    var sectionCounts = <PeriodGroup, int>{...defaultSectionCounts};
    var customSchools = <String>[];
    var customSchool = '';
    var lastAccounts = <String, String>{};
    var lastStudentNames = <String, String>{};
    var showTeacher = true;
    var showLocation = true;
    var cellHeight = defaultCellHeight;
    var autoFitCellHeight = defaultAutoFitCellHeight;
    var courseTextScale = defaultCourseTextScale;
    var autoRefresh = true;
    var autoRefreshIntervalMinutes = defaultAutoRefreshIntervalMinutes;
    final legacyReschedules = <LegacyRescheduleRule>[];
    var showScheduleRemarks = defaultShowScheduleRemarks;
    var showExamsInSchedule = defaultShowExamsInSchedule;
    var themeMode = defaultThemeMode;
    var reminderEnabled = false;
    var reminderLeadMinutes = defaultReminderLeadMinutes;
    var reminderStyle = defaultReminderStyle;
    var selectedUpdateProxy = defaultUpdateProxyUrl;
    var customUpdateProxies = <String>[];
    var autoCheckUpdate = defaultAutoCheckUpdate;
    var widgetConfig = DesktopWidgetConfigSet.defaults();

    if (decoded.isNotEmpty) {
      final rawStarts = decoded['termStarts'];
      if (rawStarts is Map<String, dynamic>) {
        termStarts = rawStarts.map(
          (key, value) => MapEntry(key, value.toString()),
        );
      }
      final rawTables = decoded['timetables'];
      if (rawTables is List<dynamic>) {
        for (final item in rawTables.whereType<Map<String, dynamic>>()) {
          try {
            final table = Timetable.fromJson(item);
            if (table.sections.isNotEmpty) timetables.add(table);
          } catch (_) {}
        }
      }
      final rawQuick = decoded['quickSetup'];
      if (rawQuick is Map<String, dynamic>) {
        try {
          quickSetup = QuickSetup.fromJson(rawQuick);
        } catch (_) {}
      }
      // 新格式：三段节数。旧格式只有总数，按 4/4/其余 迁移。
      final rawCounts = decoded['sectionCounts'];
      if (rawCounts is Map<String, dynamic>) {
        final parsed = <PeriodGroup, int>{};
        for (final group in PeriodGroup.values) {
          final value = (rawCounts[group.name] as num?)?.toInt();
          if (value != null) parsed[group] = value;
        }
        if (parsed.isNotEmpty) sectionCounts = clampCounts(parsed);
      } else {
        final legacy = (decoded['sectionCount'] as num?)?.toInt();
        if (legacy != null) {
          sectionCounts = clampCounts(splitCounts(legacy));
        }
      }
      // schema 15：教务地址改用覆盖式模型，仅读取用户显式添加/覆盖的
      // `customSchools` / `customSchool`；旧版的 `schools` / `currentSchool`
      // 不作为覆盖项读取，升级后自动跟随当前版本内置默认地址。
      final rawCustomSchool = decoded['customSchool'];
      if (rawCustomSchool is String) {
        customSchool = _normalizeCustomSchool(rawCustomSchool);
      }
      final rawCustomSchools = decoded['customSchools'];
      if (rawCustomSchools is List<dynamic>) {
        customSchools = _normalizeCustomSchools(
          rawCustomSchools.whereType<String>(),
          extra: customSchool,
        );
      } else if (customSchool.isNotEmpty) {
        customSchools = _normalizeCustomSchools(
          const <String>[],
          extra: customSchool,
        );
      }
      // schema 7：每个学校上次登录的账号（用于拼凭据的 key）。
      final rawAccounts = decoded['lastAccounts'];
      if (rawAccounts is Map<String, dynamic>) {
        lastAccounts = <String, String>{
          for (final entry in rawAccounts.entries)
            if (entry.value is String && (entry.value as String).isNotEmpty)
              entry.key: entry.value as String,
        };
      }
      // schema 13：每个学校上次登录记录的学生姓名（冷启动免等网络）。
      final rawStudentNames = decoded['lastStudentNames'];
      if (rawStudentNames is Map<String, dynamic>) {
        lastStudentNames = <String, String>{
          for (final entry in rawStudentNames.entries)
            if (entry.value is String && (entry.value as String).isNotEmpty)
              entry.key: entry.value as String,
        };
      }
      // 缺字段 = 旧版本存的设置，按"都显示"处理。
      final rawTeacher = decoded['showTeacher'];
      if (rawTeacher is bool) showTeacher = rawTeacher;
      final rawLocation = decoded['showLocation'];
      if (rawLocation is bool) showLocation = rawLocation;
      final rawCell = (decoded['cellHeight'] as num?)?.toDouble();
      if (rawCell != null) cellHeight = clampCellHeight(rawCell);
      final rawAutoFit = decoded['autoFitCellHeight'];
      if (rawAutoFit is bool) autoFitCellHeight = rawAutoFit;
      final rawScale = (decoded['courseTextScale'] as num?)?.toDouble();
      if (rawScale != null) {
        courseTextScale = clampCourseTextScale(rawScale);
      }
      // schema 5：静默更新开关 / 间隔 / 调课规则。
      final rawAutoRefresh = decoded['autoRefresh'];
      if (rawAutoRefresh is bool) autoRefresh = rawAutoRefresh;
      final rawInterval = (decoded['autoRefreshIntervalMinutes'] as num?)
          ?.toInt();
      if (rawInterval != null) {
        autoRefreshIntervalMinutes = clampAutoRefreshIntervalMinutes(
          rawInterval,
        );
      }
      final rawReschedules = decoded['reschedules'];
      if (rawReschedules is List<dynamic>) {
        for (final item in rawReschedules) {
          try {
            final rule = LegacyRescheduleRule.fromJson(item);
            if (rule != null) legacyReschedules.add(rule);
          } catch (_) {}
        }
      }
      // schema 6：是否显示课表备注。缺字段按默认值（关闭）处理。
      final rawRemarks = decoded['showScheduleRemarks'];
      if (rawRemarks is bool) showScheduleRemarks = rawRemarks;
      // schema 17：周课表是否显示考试。缺字段按默认值（开启）处理。
      final rawShowExams = decoded['showExamsInSchedule'];
      if (rawShowExams is bool) showExamsInSchedule = rawShowExams;
      // schema 18：应用主题模式。缺字段 / 脏值回退跟随系统。
      final rawThemeMode = decoded['themeMode'];
      if (rawThemeMode is String) themeMode = AppThemeMode.parse(rawThemeMode);
      // schema 9：课前提醒。缺字段 = 旧版本，按"关闭 + 默认提前量"。
      final rawReminder = decoded['reminderEnabled'];
      if (rawReminder is bool) reminderEnabled = rawReminder;
      final rawLead = (decoded['reminderLeadMinutes'] as num?)?.toInt();
      if (rawLead != null) reminderLeadMinutes = clampReminderLead(rawLead);
      // schema 10：提醒形态。缺字段 / 脏值一律按横幅。
      reminderStyle = ReminderStyle.parse(decoded['reminderStyle'] as String?);
      // schema 12：软件更新设置。
      final rawSelectedProxy = decoded['selectedUpdateProxy'];
      final rawUpdateProxy = rawSelectedProxy is String
          ? rawSelectedProxy
          : decoded['updateProxyUrl'];
      if (rawUpdateProxy is String) {
        selectedUpdateProxy = normalizeUpdateProxyUrl(rawUpdateProxy);
      }
      final rawCustomList = decoded['customUpdateProxies'];
      if (rawCustomList is List<dynamic>) {
        final seen = <String>{...presetUpdateProxies};
        customUpdateProxies = <String>[];
        for (final item in rawCustomList) {
          if (item is! String) continue;
          final normalized = normalizeUpdateProxyUrl(item);
          if (normalized.isNotEmpty && seen.add(normalized)) {
            customUpdateProxies.add(normalized);
          }
        }
      }
      final rawAutoCheck = decoded['autoCheckUpdate'];
      if (rawAutoCheck is bool) autoCheckUpdate = rawAutoCheck;
      // schema 14：桌面小组件样式配置。缺字段 = 旧版本，回退各类型默认样式。
      if (decoded.containsKey('widgetConfig')) {
        widgetConfig = DesktopWidgetConfigSet.fromJson(decoded['widgetConfig']);
      }
    }

    return Preferences._(
      termStarts: termStarts,
      timetables: _withBuiltinSummerTable(timetables),
      quickSetup: quickSetup,
      sectionCounts: sectionCounts,
      customSchools: customSchools,
      customSchool: customSchool,
      lastAccounts: lastAccounts,
      lastStudentNames: lastStudentNames,
      showTeacher: showTeacher,
      showLocation: showLocation,
      cellHeight: cellHeight,
      autoFitCellHeight: autoFitCellHeight,
      courseTextScale: courseTextScale,
      autoRefresh: autoRefresh,
      autoRefreshIntervalMinutes: autoRefreshIntervalMinutes,
      legacyReschedules: legacyReschedules,
      showScheduleRemarks: showScheduleRemarks,
      showExamsInSchedule: showExamsInSchedule,
      themeMode: themeMode,
      reminderEnabled: reminderEnabled,
      reminderLeadMinutes: reminderLeadMinutes,
      reminderStyle: reminderStyle,
      selectedUpdateProxy: selectedUpdateProxy,
      customUpdateProxies: customUpdateProxies,
      autoCheckUpdate: autoCheckUpdate,
      widgetConfig: widgetConfig,
      store: store,
      didResetFromCorruption: didResetFromCorruption,
    );
  }

  // ---------------------------------------------------------------------------
  // 学期起始日（周次校准）
  // ---------------------------------------------------------------------------

  /// 第 1 周周一的日期；没校准过返回 null。
  DateTime? termStartOf(String termId) {
    final raw = _termStarts[termId];
    if (raw == null) return null;
    return DateTime.tryParse(raw);
  }

  bool hasSavedTermStart(String termId) => _termStarts.containsKey(termId);

  Future<void> setTermStart(String termId, DateTime value) async {
    _termStarts[termId] = DateTime(
      value.year,
      value.month,
      value.day,
    ).toIso8601String();
    await _flush();
  }

  // ---------------------------------------------------------------------------
  // 全局节数（上午 / 下午 / 晚上）
  // ---------------------------------------------------------------------------

  Map<PeriodGroup, int> get sectionCounts =>
      Map<PeriodGroup, int>.from(_sectionCounts);

  /// 总节数 = 三段之和。
  int get sectionCount => countsSum(_sectionCounts);

  Future<void> setSectionCounts(Map<PeriodGroup, int> value) async {
    final safe = clampCounts(value);
    if (countsSum(safe) == sectionCount &&
        PeriodGroup.values.every((g) => safe[g] == _sectionCounts[g])) {
      return;
    }
    _sectionCounts = safe;
    _timetableRevision++;
    await _flush();
  }

  // ---------------------------------------------------------------------------
  // 教务地址簿（覆盖式：内置默认随版本更新，仅持久化用户自定义项与覆盖项）
  // ---------------------------------------------------------------------------

  /// 用户自定义添加的教务地址（不含内置预设）。
  List<String> get customSchools => List<String>.unmodifiable(_customSchools);

  /// 用户显式覆盖的教务地址；空串表示动态跟随 `defaultSchool.baseUrl`。
  String get customSchool => _customSchool;

  /// 地址簿完整展示列表：内置预设在前，用户自定义项在后。
  List<String> get schools => List<String>.unmodifiable(<String>[
    ...presetSchoolUrls,
    ..._customSchools,
  ]);

  /// 当前生效的教务地址：有自定义覆盖时返回覆盖值，否则动态返回 `defaultSchool.baseUrl`。
  String get currentSchool =>
      _customSchool.isNotEmpty ? _customSchool : defaultSchool.baseUrl;

  Future<void> addSchool(String url) async {
    final text = url.trim();
    if (text.isEmpty || _isPresetSchool(text)) return;
    if (_customSchools.any((item) => sameSchool(item, text))) return;
    _customSchools = <String>[..._customSchools, text];
    await _flush();
  }

  Future<void> removeSchool(String url) async {
    if (_isPresetSchool(url)) return;
    final rest = _customSchools
        .where((item) => !sameSchool(item, url))
        .toList();
    final removedActive =
        _customSchool.isNotEmpty && sameSchool(_customSchool, url);
    if (rest.length == _customSchools.length && !removedActive) return;
    _customSchools = rest;
    if (removedActive) _customSchool = '';
    await _flush();
  }

  Future<void> setCurrentSchool(String url) async {
    final text = url.trim();
    if (text.isEmpty) return;
    final nextCustom = _normalizeCustomSchool(text);
    final nextCustomSchools = nextCustom.isEmpty
        ? _customSchools
        : _normalizeCustomSchools(_customSchools, extra: nextCustom);
    final listChanged = nextCustomSchools.length != _customSchools.length;
    final currentChanged = nextCustom.isEmpty
        ? _customSchool.isNotEmpty
        : (_customSchool.isEmpty || !sameSchool(_customSchool, nextCustom));
    if (!listChanged && !currentChanged) return;
    _customSchools = nextCustomSchools;
    _customSchool = nextCustom;
    await _flush();
  }

  // ---------------------------------------------------------------------------
  // 上次登录的账号与身份（每个学校各记一份）
  // ---------------------------------------------------------------------------

  /// 某个学校上次登录用的账号；没登录过返回空串。
  ///
  /// 冷启动要靠它拼凭据的 key（`地址|账号`），否则取不到保存的密码，
  /// Cookie 失效后就无法自动重登。
  String accountOf(String url) {
    for (final entry in _lastAccounts.entries) {
      if (sameSchool(entry.key, url)) return entry.value;
    }
    return '';
  }

  /// 最近一次记录的非空登录账号（跨线路通用回退，供登录页预填）；无记录返回空串。
  String get latestAccount {
    var latest = '';
    for (final value in _lastAccounts.values) {
      final trimmed = value.trim();
      if (trimmed.isNotEmpty) latest = trimmed;
    }
    return latest;
  }

  /// 某个学校上次登录记录的学生姓名；没记录返回空串。
  ///
  /// 冷启动直接恢复并展示在设置页与调试页，避免阻塞主课表流程。
  String studentNameOf(String url) {
    for (final entry in _lastStudentNames.entries) {
      if (sameSchool(entry.key, url)) return entry.value;
    }
    return '';
  }

  /// 记录某个学校上次登录的身份信息（学号与姓名）。
  Future<void> setIdentityOf(
    String url, {
    String studentId = '',
    String studentName = '',
  }) async {
    final text = url.trim();
    final id = studentId.trim();
    final name = studentName.trim();
    if (text.isEmpty) return;

    var changed = false;
    if (id.isNotEmpty) {
      final alreadyLatest =
          _lastAccounts.isNotEmpty &&
          sameSchool(_lastAccounts.keys.last, text) &&
          _lastAccounts.values.last == id;
      if (!alreadyLatest) {
        _lastAccounts = _mapExcept(_lastAccounts, text)..[text] = id;
        changed = true;
      }
    }
    if (name.isNotEmpty && studentNameOf(text) != name) {
      _lastStudentNames = _mapExcept(_lastStudentNames, text)..[text] = name;
      changed = true;
    }
    if (changed) {
      await _flush();
    }
  }

  Future<void> setAccountOf(String url, String account) =>
      setIdentityOf(url, studentId: account);

  /// 退出登录时清掉本校的账号与姓名记录（凭据本身也一并删除）。
  Future<void> clearIdentityOf(String url) async {
    final text = url.trim();
    if (text.isEmpty) return;
    final hadAccount = accountOf(text).isNotEmpty;
    final hadName = studentNameOf(text).isNotEmpty;
    if (!hadAccount && !hadName) return;
    _lastAccounts = _mapExcept(_lastAccounts, text);
    _lastStudentNames = _mapExcept(_lastStudentNames, text);
    await _flush();
  }

  /// 退出登录时清掉本校的账号记录（兼容旧接口）。
  Future<void> clearAccountOf(String url) => clearIdentityOf(url);

  /// 复制一份"去掉某个学校"的映射表（Map 没有 where，用循环重建）。
  Map<String, String> _mapExcept(Map<String, String> source, String url) {
    final next = <String, String>{};
    for (final entry in source.entries) {
      if (!sameSchool(entry.key, url)) next[entry.key] = entry.value;
    }
    return next;
  }

  // ---------------------------------------------------------------------------
  // 课表格子显示哪些信息
  // ---------------------------------------------------------------------------

  /// 课格里是否显示教师名。
  bool get showTeacher => _showTeacher;

  /// 课格里是否显示上课地点。
  bool get showLocation => _showLocation;

  Future<void> setShowTeacher(bool value) async {
    if (_showTeacher == value) return;
    _showTeacher = value;
    await _flush();
  }

  Future<void> setShowLocation(bool value) async {
    if (_showLocation == value) return;
    _showLocation = value;
    await _flush();
  }

  // ---------------------------------------------------------------------------
  // 外观
  // ---------------------------------------------------------------------------

  /// 课表格子高度（逻辑像素）。
  double get cellHeight => _cellHeight;

  /// 是否开启「自动铺满一屏」动态计算课表格子高度（schema 16）。
  bool get autoFitCellHeight => _autoFitCellHeight;

  /// 课程卡片文字缩放。
  double get courseTextScale => _courseTextScale;

  Future<void> setCellHeight(double value) async {
    final safe = clampCellHeight(value);
    if (safe == _cellHeight) return;
    _cellHeight = safe;
    await _flush();
  }

  Future<void> setAutoFitCellHeight(bool value) async {
    if (value == _autoFitCellHeight) return;
    _autoFitCellHeight = value;
    await _flush();
  }

  Future<void> setCourseTextScale(double value) async {
    final safe = clampCourseTextScale(value);
    if (safe == _courseTextScale) return;
    _courseTextScale = safe;
    await _flush();
  }

  /// 合并保存外观草稿（格子高度、自动铺满与课程字号缩放），有变更时只执行一次落盘。
  Future<void> setAppearance({
    double? cellHeight,
    bool? autoFitCellHeight,
    double? courseTextScale,
  }) async {
    var changed = false;
    if (cellHeight != null) {
      final safeHeight = clampCellHeight(cellHeight);
      if (safeHeight != _cellHeight) {
        _cellHeight = safeHeight;
        changed = true;
      }
    }
    if (autoFitCellHeight != null && autoFitCellHeight != _autoFitCellHeight) {
      _autoFitCellHeight = autoFitCellHeight;
      changed = true;
    }
    if (courseTextScale != null) {
      final safeScale = clampCourseTextScale(courseTextScale);
      if (safeScale != _courseTextScale) {
        _courseTextScale = safeScale;
        changed = true;
      }
    }
    if (!changed) return;
    await _flush();
  }

  // ---------------------------------------------------------------------------
  // 数据静默同步 + 调课
  // ---------------------------------------------------------------------------

  /// 是否开启冷启动/回前台的数据静默同步（并行同步课表与学业）。
  bool get autoRefresh => _autoRefresh;

  /// 数据静默同步的最小间隔（分钟）。
  int get autoRefreshIntervalMinutes => _autoRefreshIntervalMinutes;

  /// 待一次性迁移到分桶变更层的旧版调课规则（只读）。
  List<LegacyRescheduleRule> get legacyReschedules =>
      List<LegacyRescheduleRule>.unmodifiable(_legacyReschedules);

  Future<void> setAutoRefresh(bool value) async {
    if (_autoRefresh == value) return;
    _autoRefresh = value;
    await _flush();
  }

  Future<void> setAutoRefreshIntervalMinutes(int value) async {
    final safe = clampAutoRefreshIntervalMinutes(value);
    if (safe == _autoRefreshIntervalMinutes) return;
    _autoRefreshIntervalMinutes = safe;
    await _flush();
  }

  /// 迁移完成后清空旧版 `reschedules` 字段并原子落盘。
  Future<void> clearLegacyReschedules() async {
    if (_legacyReschedules.isEmpty) return;
    _legacyReschedules = const <LegacyRescheduleRule>[];
    await _flush();
  }

  // ---------------------------------------------------------------------------
  // 课表备注（实践课程 / 其他课程）
  // ---------------------------------------------------------------------------

  /// 是否在课表页下方显示"备注"（实践课程 / 其他课程）。
  bool get showScheduleRemarks => _showScheduleRemarks;

  Future<void> setShowScheduleRemarks(bool value) async {
    if (_showScheduleRemarks == value) return;
    _showScheduleRemarks = value;
    await _flush();
  }

  /// 是否在周课表（及本周桌面小组件）中显示考试。
  bool get showExamsInSchedule => _showExamsInSchedule;

  Future<void> setShowExamsInSchedule(bool value) async {
    if (_showExamsInSchedule == value) return;
    _showExamsInSchedule = value;
    await _flush();
  }

  /// 应用主题模式（跟随系统 / 浅色 / 深色）。
  AppThemeMode get themeMode => _themeMode;

  Future<void> setThemeMode(AppThemeMode value) async {
    if (_themeMode == value) return;
    _themeMode = value;
    await _flush();
  }

  // ---------------------------------------------------------------------------
  // 课前提醒
  // ---------------------------------------------------------------------------

  /// 是否开启课前提醒（默认关闭）。
  bool get reminderEnabled => _reminderEnabled;

  /// 提前多少分钟（1~60 的任意整数）。
  int get reminderLeadMinutes => _reminderLeadMinutes;

  Future<void> setReminderEnabled(bool value) async {
    if (_reminderEnabled == value) return;
    _reminderEnabled = value;
    await _flush();
  }

  Future<void> setReminderLeadMinutes(int value) async {
    final safe = clampReminderLead(value);
    if (safe == _reminderLeadMinutes) return;
    _reminderLeadMinutes = safe;
    await _flush();
  }

  /// 提醒形态（横幅 / 流体云）。
  ReminderStyle get reminderStyle => _reminderStyle;

  Future<void> setReminderStyle(ReminderStyle value) async {
    if (_reminderStyle == value) return;
    _reminderStyle = value;
    await _flush();
  }

  // ---------------------------------------------------------------------------
  // 内置作息表补齐
  // ---------------------------------------------------------------------------

  /// 老用户的设置里只有一张内置默认表时，自动补上第二套预设，
  /// 让升级后也能看到两套作息；只要用户动过（改名/加表），就不碰。
  static List<Timetable> _withBuiltinSummerTable(List<Timetable> tables) {
    if (tables.isEmpty) return defaultTimetables();
    final hasSummer = tables.any((table) => table.id == 'default-summer');
    final onlyBuiltinDefault =
        tables.length == 1 &&
        tables.single.id == 'default' &&
        tables.single.name == defaultTimetable().name;
    if (!hasSummer && onlyBuiltinDefault) {
      return <Timetable>[...tables, defaultSummerTimetable()];
    }
    return tables;
  }

  // ---------------------------------------------------------------------------
  // 作息时间表
  // ---------------------------------------------------------------------------

  /// 全部时间表（按生效日倒序，列表页直接用）。
  List<Timetable> get timetables => sortedTimetables(_timetables);

  /// 今天该用哪张表。
  Timetable? activeTimetable({DateTime? today}) =>
      activeTimetableAt(_timetables, today ?? DateTime.now());

  /// 整体覆盖保存（增删改都走这里，写完立刻落盘）。
  Future<void> saveTimetables(List<Timetable> tables) async {
    if (tables.isEmpty) {
      throw ArgumentError('至少要保留一张作息时间表');
    }
    _timetables = tables.take(maxTimetables).toList();
    _timetableRevision++;
    await _flush();
  }

  // ---------------------------------------------------------------------------
  // 快捷设置（记住上次填的参数，下次打开面板不用重填）
  // ---------------------------------------------------------------------------

  QuickSetup? get quickSetup => _quickSetup;

  Future<void> setQuickSetup(QuickSetup setup) async {
    _quickSetup = setup;
    await _flush();
  }

  // ---------------------------------------------------------------------------
  // ---------------------------------------------------------------------------
  // 软件更新设置（加速代理 / 自动检查 / 忽略版本，schema 12）
  // ---------------------------------------------------------------------------

  String get selectedUpdateProxy => _selectedUpdateProxy;

  Future<void> setSelectedUpdateProxy(String value) async {
    final normalized = normalizeUpdateProxyUrl(value);
    if (_selectedUpdateProxy == normalized) return;
    _selectedUpdateProxy = normalized;
    await _flush();
  }

  List<String> get customUpdateProxies =>
      List<String>.unmodifiable(_customUpdateProxies);

  /// 包含预设代理与自定义代理的所有可用代理列表。
  List<String> get allUpdateProxies {
    final list = <String>[...presetUpdateProxies];
    for (final p in _customUpdateProxies) {
      if (!list.contains(p)) list.add(p);
    }
    return list;
  }

  Future<void> addCustomUpdateProxy(String url) async {
    final normalized = normalizeUpdateProxyUrl(url);
    if (normalized.isEmpty || presetUpdateProxies.contains(normalized)) return;
    if (_customUpdateProxies.contains(normalized)) return;
    _customUpdateProxies.add(normalized);
    await _flush();
  }

  Future<void> removeCustomUpdateProxy(String url) async {
    final normalized = normalizeUpdateProxyUrl(url);
    if (_customUpdateProxies.remove(normalized)) {
      if (_selectedUpdateProxy == normalized) {
        _selectedUpdateProxy = defaultUpdateProxyUrl;
      }
      await _flush();
    }
  }

  bool get autoCheckUpdate => _autoCheckUpdate;

  Future<void> setAutoCheckUpdate(bool value) async {
    if (_autoCheckUpdate == value) return;
    _autoCheckUpdate = value;
    await _flush();
  }

  // ---------------------------------------------------------------------------
  // 桌面小组件样式（按类型独立存储，schema 14）
  // ---------------------------------------------------------------------------

  DesktopWidgetConfigSet get widgetConfig => _widgetConfig;

  DesktopWidgetStyle widgetStyleOf(DesktopWidgetKind kind) =>
      _widgetConfig.styleOf(kind);

  Future<void> setWidgetStyle(
    DesktopWidgetKind kind,
    DesktopWidgetStyle style,
  ) async {
    if (_widgetConfig.styleOf(kind) == style) return;
    _widgetConfig = _widgetConfig.withStyle(kind, style);
    await _flush();
  }

  Future<void> resetWidgetStyle(DesktopWidgetKind kind) async {
    await setWidgetStyle(kind, DesktopWidgetStyle.defaultsFor(kind));
  }

  /// 导出当前偏好设置 JSON 供调试面板与诊断包使用；默认对学号与姓名进行脱敏。
  Map<String, Object?> toDebugJson({bool redact = true}) {
    final json = _toJson();
    if (!redact) return json;
    json['lastAccounts'] = <String, String>{
      for (final e in _lastAccounts.entries) e.key: redactStudentId(e.value),
    };
    json['lastStudentNames'] = <String, String>{
      for (final e in _lastStudentNames.entries)
        e.key: redactStudentName(e.value),
    };
    return json;
  }

  // ---------------------------------------------------------------------------
  // 落盘
  // ---------------------------------------------------------------------------

  Map<String, Object?> _toJson() => <String, Object?>{
    'schema': preferencesSchema,
    'termStarts': _termStarts,
    'sectionCounts': <String, int>{
      for (final entry in _sectionCounts.entries) entry.key.name: entry.value,
    },
    'customSchools': _customSchools,
    'customSchool': _customSchool,
    'lastAccounts': _lastAccounts,
    'lastStudentNames': _lastStudentNames,
    'showTeacher': _showTeacher,
    'showLocation': _showLocation,
    'cellHeight': _cellHeight,
    'autoFitCellHeight': _autoFitCellHeight,
    'courseTextScale': _courseTextScale,
    'autoRefresh': _autoRefresh,
    'autoRefreshIntervalMinutes': _autoRefreshIntervalMinutes,
    if (_legacyReschedules.isNotEmpty)
      'reschedules': _legacyReschedules.map((rule) => rule.toJson()).toList(),
    'showScheduleRemarks': _showScheduleRemarks,
    'showExamsInSchedule': _showExamsInSchedule,
    'themeMode': _themeMode.wireName,
    'reminderEnabled': _reminderEnabled,
    'reminderLeadMinutes': _reminderLeadMinutes,
    'reminderStyle': _reminderStyle.wireName,
    'selectedUpdateProxy': _selectedUpdateProxy,
    'customUpdateProxies': _customUpdateProxies,
    'autoCheckUpdate': _autoCheckUpdate,
    'widgetConfig': _widgetConfig.toJson(),
    'timetables': _timetables.map((table) => table.toJson()).toList(),
    if (_quickSetup != null) 'quickSetup': _quickSetup!.toJson(),
  };

  Future<void> _flush() async {
    final store = _store;
    if (store == null) return;
    try {
      await store.writeJson(_toJson);
      onWriteSuccess?.call();
    } catch (error) {
      onWriteError?.call(error);
    }
  }
}

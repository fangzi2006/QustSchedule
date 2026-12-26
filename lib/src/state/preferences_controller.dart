/// 偏好设置、外观调节防抖、课前提醒偏好与应用新版本检查配置控制器。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../preferences_repository.dart';
import '../reminder_planner.dart';
import '../school.dart';
import '../timetable.dart';
import '../widget_style.dart';
import 'hint_notice_controller.dart';

/// 管理用户设置持久化、外观滑块草稿防抖、存储故障温和提示以及更新代理配置。
class PreferencesController {
  PreferencesController({
    required Preferences? preferences,
    required this._hints,
  }) : _preferences = preferences ?? Preferences.inMemory(),
       _preferencesLoaded = preferences != null {
    showExamsInScheduleNotifier = ValueNotifier<bool>(
      _preferences.showExamsInSchedule,
    );
    themeModeNotifier = ValueNotifier<AppThemeMode>(_preferences.themeMode);
    attachStorageMonitor();
  }

  Preferences _preferences;
  Preferences get raw => _preferences;

  final HintNoticeController _hints;

  bool _preferencesLoaded;

  /// 偏好是否已经从磁盘读到（冷启动未读到前，提醒服务禁止用默认值清空闹钟）。
  bool get preferencesLoaded => _preferencesLoaded;

  /// 偏好设置独立通知源，仅供设置页/课表网格/提醒服务按需监听。
  final ValueNotifier<int> prefsNotifier = ValueNotifier<int>(0);

  /// 课表外观（格高/自动铺满/字号/字段开关）专用细粒度通知源。
  ///
  /// 与 [prefsNotifier] 解耦，避免拖动外观滑块或切换显示开关时触发离屏设置页与提醒重算。
  final ValueNotifier<int> appearanceNotifier = ValueNotifier<int>(0);

  /// 「在课表/小组件显示考试」开关独立监听源，供小组件服务与预览页精确响应而不受滑块干扰。
  late final ValueNotifier<bool> showExamsInScheduleNotifier;

  /// 应用主题模式独立监听源，仅供顶层 [MaterialApp] 精确切换亮暗主题。
  late final ValueNotifier<AppThemeMode> themeModeNotifier;

  bool _reportedWriteFailure = false;
  bool _disposed = false;

  double? _cellHeightDraft;
  bool? _autoFitCellHeightDraft;
  double? _courseTextScaleDraft;
  Timer? _appearanceTimer;

  int _timetableRebindEpoch = 0;
  Preferences? _cachedSectionsPrefs;
  int _cachedSectionsTimetableRev = -1;
  int _cachedSectionsDayKey = -1;
  List<SectionTime> _cachedActiveSections = const <SectionTime>[];

  void notifyPrefs() {
    if (_disposed) return;
    prefsNotifier.value++;
  }

  void notifyAppearance() {
    if (_disposed) return;
    appearanceNotifier.value++;
  }

  void attachStorageMonitor() {
    if (_disposed) return;
    _preferences.onWriteSuccess = () {
      if (_disposed) return;
      _reportedWriteFailure = false;
    };
    _preferences.onWriteError = (_) {
      if (_disposed || _reportedWriteFailure) return;
      _reportedWriteFailure = true;
      _hints.emitStorageNotice('本地设置保存失败，请检查存储空间');
    };
  }

  void _detachStorageMonitor(Preferences preferences) {
    preferences.onWriteSuccess = null;
    preferences.onWriteError = null;
  }

  void rebindOpened(Preferences loaded) {
    if (_disposed) return;
    _appearanceTimer?.cancel();
    _appearanceTimer = null;
    _cellHeightDraft = null;
    _autoFitCellHeightDraft = null;
    _courseTextScaleDraft = null;
    _detachStorageMonitor(_preferences);
    _preferences = loaded;
    _timetableRebindEpoch++;
    _cachedSectionsPrefs = null;
    showExamsInScheduleNotifier.value = _preferences.showExamsInSchedule;
    themeModeNotifier.value = _preferences.themeMode;
    attachStorageMonitor();
    if (_preferences.didResetFromCorruption) {
      _hints.emitStorageNotice('本地设置文件已损坏且无法恢复，已重置为默认设置');
    }
    _preferencesLoaded = true;
  }

  void markLoaded() {
    if (_disposed) return;
    _preferencesLoaded = true;
  }

  Future<void> _commitPref(
    Future<void> Function() write, {
    bool notifyPrefsChanged = true,
    bool notifyAppearanceChanged = false,
  }) async {
    if (_disposed) return;
    final flushing = write();
    if (notifyPrefsChanged) notifyPrefs();
    if (notifyAppearanceChanged) notifyAppearance();
    await flushing;
  }

  // ---------------------------------------------------------------------------
  // 作息时间表与节数
  // ---------------------------------------------------------------------------

  List<Timetable> get timetables => _preferences.timetables;

  Timetable? get activeTimetable => _preferences.activeTimetable();

  Map<PeriodGroup, int> get sectionCounts => _preferences.sectionCounts;

  int get sectionCount => _preferences.sectionCount;

  Future<void> setSectionCounts(Map<PeriodGroup, int> value) =>
      _commitPref(() => _preferences.setSectionCounts(value));

  /// 作息表与全局节数的精细版本号（仅在作息/节数变化或偏好重绑时变化）。
  int get timetableVersion =>
      (_timetableRebindEpoch << 24) + _preferences.timetableRevision;

  List<SectionTime> get activeSections {
    final prefs = _preferences;
    final rev = prefs.timetableRevision;
    final now = DateTime.now();
    final dayKey = now.month * 100 + now.day;
    if (identical(_cachedSectionsPrefs, prefs) &&
        _cachedSectionsTimetableRev == rev &&
        _cachedSectionsDayKey == dayKey) {
      return _cachedActiveSections;
    }
    final sections = List<SectionTime>.unmodifiable(
      reconcileSections(
        activeTimetable?.sections ?? const <SectionTime>[],
        sectionCounts,
      ),
    );
    _cachedSectionsPrefs = prefs;
    _cachedSectionsTimetableRev = rev;
    _cachedSectionsDayKey = dayKey;
    _cachedActiveSections = sections;
    return sections;
  }

  Future<void> saveTimetables(List<Timetable> tables) =>
      _commitPref(() => _preferences.saveTimetables(tables));

  Future<void> upsertTimetable(Timetable table) async {
    final list = _preferences.timetables;
    final index = list.indexWhere((item) => item.id == table.id);
    if (index >= 0) {
      list[index] = table;
    } else {
      list.add(table);
    }
    await saveTimetables(list);
  }

  Future<void> deleteTimetable(String id) async {
    final rest = _preferences.timetables
        .where((item) => item.id != id)
        .toList();
    if (rest.isEmpty) return;
    await saveTimetables(rest);
  }

  QuickSetup? get quickSetup => _preferences.quickSetup;

  Future<void> saveQuickSetup(QuickSetup setup) => _commitPref(
    () => _preferences.setQuickSetup(setup),
    notifyPrefsChanged: false,
  );

  // ---------------------------------------------------------------------------
  // 课表显示开关与数据静默同步
  // ---------------------------------------------------------------------------

  bool get showTeacher => _preferences.showTeacher;
  bool get showLocation => _preferences.showLocation;
  bool get showScheduleRemarks => _preferences.showScheduleRemarks;
  bool get showExamsInSchedule => _preferences.showExamsInSchedule;
  AppThemeMode get themeMode => _preferences.themeMode;
  bool get autoRefresh => _preferences.autoRefresh;
  int get autoRefreshIntervalMinutes => _preferences.autoRefreshIntervalMinutes;

  Future<void> setShowTeacher(bool value) async {
    if (_preferences.showTeacher == value) return;
    await _commitPref(
      () => _preferences.setShowTeacher(value),
      notifyPrefsChanged: false,
      notifyAppearanceChanged: true,
    );
  }

  Future<void> setShowLocation(bool value) async {
    if (_preferences.showLocation == value) return;
    await _commitPref(
      () => _preferences.setShowLocation(value),
      notifyPrefsChanged: false,
      notifyAppearanceChanged: true,
    );
  }

  Future<void> setShowScheduleRemarks(bool value) async {
    if (_preferences.showScheduleRemarks == value) return;
    await _commitPref(
      () => _preferences.setShowScheduleRemarks(value),
      notifyPrefsChanged: false,
      notifyAppearanceChanged: true,
    );
  }

  Future<void> setShowExamsInSchedule(bool value) async {
    if (_preferences.showExamsInSchedule == value) return;
    await _commitPref(
      () {
        final flushing = _preferences.setShowExamsInSchedule(value);
        showExamsInScheduleNotifier.value = value;
        return flushing;
      },
      notifyPrefsChanged: false,
      notifyAppearanceChanged: true,
    );
  }

  Future<void> setThemeMode(AppThemeMode value) async {
    if (_preferences.themeMode == value) return;
    await _commitPref(() {
      final flushing = _preferences.setThemeMode(value);
      themeModeNotifier.value = value;
      return flushing;
    });
  }

  Future<void> setAutoRefresh(bool value) async {
    if (_preferences.autoRefresh == value) return;
    await _commitPref(() => _preferences.setAutoRefresh(value));
  }

  Future<void> setAutoRefreshIntervalMinutes(int value) async {
    final safe = clampAutoRefreshIntervalMinutes(value);
    if (_preferences.autoRefreshIntervalMinutes == safe) return;
    await _commitPref(() => _preferences.setAutoRefreshIntervalMinutes(safe));
  }

  // ---------------------------------------------------------------------------
  // 课前提醒偏好
  // ---------------------------------------------------------------------------

  bool get reminderEnabled => _preferences.reminderEnabled;
  int get reminderLeadMinutes => _preferences.reminderLeadMinutes;
  ReminderStyle get reminderStyle => _preferences.reminderStyle;

  Future<void> setReminderEnabled(bool value) async {
    if (_preferences.reminderEnabled == value) return;
    await _commitPref(() => _preferences.setReminderEnabled(value));
  }

  Future<void> setReminderLeadMinutes(int value) async {
    final safe = clampReminderLead(value);
    if (_preferences.reminderLeadMinutes == safe) return;
    await _commitPref(() => _preferences.setReminderLeadMinutes(safe));
  }

  Future<void> setReminderStyle(ReminderStyle value) async {
    if (_preferences.reminderStyle == value) return;
    await _commitPref(() => _preferences.setReminderStyle(value));
  }

  // ---------------------------------------------------------------------------
  // 桌面小组件样式（按类型独立存储）
  // ---------------------------------------------------------------------------

  DesktopWidgetConfigSet get widgetConfig => _preferences.widgetConfig;

  DesktopWidgetStyle widgetStyleOf(DesktopWidgetKind kind) =>
      _preferences.widgetStyleOf(kind);

  Future<void> setWidgetStyle(
    DesktopWidgetKind kind,
    DesktopWidgetStyle style,
  ) async {
    if (_preferences.widgetStyleOf(kind) == style) return;
    await _commitPref(() => _preferences.setWidgetStyle(kind, style));
  }

  Future<void> resetWidgetStyle(DesktopWidgetKind kind) =>
      setWidgetStyle(kind, DesktopWidgetStyle.defaultsFor(kind));

  // ---------------------------------------------------------------------------
  // 旧版调课规则一次性迁移只读入口
  // ---------------------------------------------------------------------------

  List<LegacyRescheduleRule> get legacyReschedules =>
      _preferences.legacyReschedules;

  /// 一次性清空已迁移至变更层的旧调课规则（单次原子落盘）。
  Future<void> clearLegacyReschedules() async {
    if (_preferences.legacyReschedules.isEmpty) return;
    await _commitPref(() => _preferences.clearLegacyReschedules());
  }

  // ---------------------------------------------------------------------------
  // 外观草稿与防抖落盘
  // ---------------------------------------------------------------------------

  double get cellHeight => _cellHeightDraft ?? _preferences.cellHeight;
  bool get autoFitCellHeight =>
      _autoFitCellHeightDraft ?? _preferences.autoFitCellHeight;
  double get courseTextScale =>
      _courseTextScaleDraft ?? _preferences.courseTextScale;

  void setCellHeight(double value) {
    if (_disposed) return;
    final safe = clampCellHeight(value);
    if (safe == cellHeight) return;
    _cellHeightDraft = safe;
    notifyAppearance();
    _flushAppearanceSoon();
  }

  void setAutoFitCellHeight(bool value) {
    if (_disposed) return;
    if (value == autoFitCellHeight) return;
    _autoFitCellHeightDraft = value;
    notifyAppearance();
    _flushAppearanceSoon();
  }

  void setCourseTextScale(double value) {
    if (_disposed) return;
    final safe = clampCourseTextScale(value);
    if (safe == courseTextScale) return;
    _courseTextScaleDraft = safe;
    notifyAppearance();
    _flushAppearanceSoon();
  }

  Future<void> flushAppearance() async {
    _appearanceTimer?.cancel();
    _appearanceTimer = null;
    if (_disposed) {
      _cellHeightDraft = null;
      _autoFitCellHeightDraft = null;
      _courseTextScaleDraft = null;
      return;
    }
    final height = _cellHeightDraft;
    final autoFit = _autoFitCellHeightDraft;
    final textScale = _courseTextScaleDraft;
    if (height == null && autoFit == null && textScale == null) return;
    final prefs = _preferences;
    _cellHeightDraft = null;
    _autoFitCellHeightDraft = null;
    _courseTextScaleDraft = null;
    await prefs.setAppearance(
      cellHeight: height,
      autoFitCellHeight: autoFit,
      courseTextScale: textScale,
    );
  }

  void _flushAppearanceSoon() {
    if (_disposed) return;
    _appearanceTimer?.cancel();
    _appearanceTimer = Timer(const Duration(milliseconds: 300), () {
      _appearanceTimer = null;
      if (_disposed) return;
      unawaited(flushAppearance());
    });
  }

  // ---------------------------------------------------------------------------
  // 更新代理与自动检查偏好（纯持久化；执行状态机归属 UpdateFlowController）
  // ---------------------------------------------------------------------------

  String get selectedUpdateProxy => _preferences.selectedUpdateProxy;
  List<String> get customUpdateProxies => _preferences.customUpdateProxies;
  List<String> get allUpdateProxies => _preferences.allUpdateProxies;
  bool get autoCheckUpdate => _preferences.autoCheckUpdate;

  Future<void> setSelectedUpdateProxy(String value) async {
    if (_preferences.selectedUpdateProxy == value.trim()) return;
    await _commitPref(() => _preferences.setSelectedUpdateProxy(value));
  }

  Future<void> addCustomUpdateProxy(String url) =>
      _commitPref(() => _preferences.addCustomUpdateProxy(url));

  Future<void> removeCustomUpdateProxy(String url) =>
      _commitPref(() => _preferences.removeCustomUpdateProxy(url));

  Future<void> setAutoCheckUpdate(bool value) async {
    if (_preferences.autoCheckUpdate == value) return;
    await _commitPref(() => _preferences.setAutoCheckUpdate(value));
  }

  // ---------------------------------------------------------------------------
  // 教务地址簿转发
  // ---------------------------------------------------------------------------

  List<String> schoolsWithCurrent(String currentBaseUrl) {
    final saved = _preferences.schools;
    if (saved.any((item) => sameSchool(item, currentBaseUrl))) return saved;
    return <String>[currentBaseUrl, ...saved];
  }

  Future<void> addSchool(String url) =>
      _commitPref(() => _preferences.addSchool(url));

  Future<void> removeSchool(String url) =>
      _commitPref(() => _preferences.removeSchool(url));

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _appearanceTimer?.cancel();
    _appearanceTimer = null;
    _cellHeightDraft = null;
    _autoFitCellHeightDraft = null;
    _courseTextScaleDraft = null;
    _detachStorageMonitor(_preferences);
    prefsNotifier.dispose();
    appearanceNotifier.dispose();
    showExamsInScheduleNotifier.dispose();
    themeModeNotifier.dispose();
  }
}

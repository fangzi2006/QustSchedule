/// 用户课表变更层状态控制器（按账号 + 学期分桶加载与持久化）。
///
/// 独立挂在 `AppModel.scheduleOverlay` 上，不向 `AppModel` 新增 1:1 透传。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:zf_academic/zf_academic.dart';

import '../schedule_engine/schedule_overlay.dart';
import '../schedule_engine/schedule_overlay_store.dart';
import '../schedule_engine/sync_reconciler.dart';

class ScheduleOverlayController extends ChangeNotifier {
  ScheduleOverlayController({ScheduleOverlayStore? store, this.onStorageError})
    : _store = store ?? LateScheduleOverlayStore();

  ScheduleOverlayStore _store;
  final void Function(Object error)? onStorageError;
  ScheduleOverlay _overlay = ScheduleOverlay.empty(accountKey: '', termId: '');
  ScheduleOverlay? _lastUndoSnapshot;
  int _revision = 0;
  int _idSeq = 0;
  int _bucketSeq = 0;
  bool _disposed = false;

  ScheduleOverlay get overlay => _overlay;
  int get revision => _revision;
  bool get canUndo => _lastUndoSnapshot != null;
  List<SyncConflictRecord> get unresolvedConflicts =>
      _overlay.unresolvedConflicts;
  int get unresolvedConflictCount => _overlay.unresolvedConflicts.length;

  void rebindStore(ScheduleOverlayStore store) {
    _store = store;
  }

  String _nextId(String prefix) {
    _idSeq++;
    final ts = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    return '${prefix}_${ts}_$_idSeq';
  }

  /// 切换到指定 `(accountKey, termId)` 的变更层桶（退出登录时不删磁盘数据）。
  ///
  /// [preserveIfModified] 为 true 时（后台静默补全身份切桶），若读盘前或读盘期间
  /// 当前内存已发生用户修改，则放弃覆盖，防止冲掉在途编辑。
  Future<void> activateBucket({
    required String accountKey,
    required String termId,
    bool preserveIfModified = false,
  }) async {
    if (preserveIfModified && _overlay.totalModificationCount > 0) {
      return;
    }
    final seq = ++_bucketSeq;
    final revAtStart = _revision;
    if (_overlay.accountKey == accountKey && _overlay.termId == termId) {
      return;
    }
    final loaded = await _store.load(accountKey: accountKey, termId: termId);
    if (_disposed || seq != _bucketSeq) return;
    if (preserveIfModified &&
        (_revision != revAtStart || _overlay.totalModificationCount > 0)) {
      return;
    }
    _overlay = loaded;
    _lastUndoSnapshot = null;
    _revision++;
    notifyListeners();
  }

  /// 同步注入测试分桶（不触发磁盘读盘，供 `AppModel.hydrateForTest` 与组件测使用）。
  void hydrateBucketForTest({
    required String accountKey,
    required String termId,
  }) {
    if (_disposed) return;
    _bucketSeq++;
    if (_overlay.accountKey == accountKey && _overlay.termId == termId) {
      return;
    }
    _overlay = ScheduleOverlay.empty(accountKey: accountKey, termId: termId);
    _lastUndoSnapshot = null;
    _revision++;
    notifyListeners();
  }

  /// 退出登录时仅重置内存视图，保留磁盘上按账号分桶的变更层。
  void resetMemoryOnly() {
    _bucketSeq++;
    _overlay = ScheduleOverlay.empty(accountKey: '', termId: '');
    _lastUndoSnapshot = null;
    _revision++;
    notifyListeners();
  }

  Future<bool> _commit(ScheduleOverlay next, {bool recordUndo = true}) async {
    if (_disposed) return false;
    if (next.termId.isEmpty) {
      onStorageError?.call(
        StateError('ScheduleOverlayController: termId is empty'),
      );
      return false;
    }
    final prevOverlay = _overlay;
    final prevUndo = _lastUndoSnapshot;
    if (recordUndo) _lastUndoSnapshot = prevOverlay;
    _overlay = next;
    _revision++;
    notifyListeners();
    try {
      await _store.save(next);
      return true;
    } catch (error) {
      if (_disposed) return false;
      if (identical(_overlay, next)) {
        _overlay = prevOverlay;
        _lastUndoSnapshot = prevUndo;
        _revision++;
        notifyListeners();
      }
      onStorageError?.call(error);
      return false;
    }
  }

  /// 撤销最近一次用户变更（供 SnackBar 4 秒内一键撤销）。
  Future<bool> undoLastChange() async {
    final prev = _lastUndoSnapshot;
    if (prev == null || _disposed) return false;
    if (prev.termId.isEmpty) {
      onStorageError?.call(
        StateError('ScheduleOverlayController: termId is empty'),
      );
      return false;
    }
    final current = _overlay;
    _lastUndoSnapshot = null;
    _overlay = prev;
    _revision++;
    notifyListeners();
    try {
      await _store.save(prev);
      return true;
    } catch (error) {
      if (_disposed) return false;
      if (identical(_overlay, prev)) {
        _overlay = current;
        _lastUndoSnapshot = prev;
        _revision++;
        notifyListeners();
      }
      onStorageError?.call(error);
      return false;
    }
  }

  // ---------------------------------------------------------------------------
  // 1) 放假与整天调课（DayOverrideRule）
  // ---------------------------------------------------------------------------

  Future<DayOverrideRule> addDayOverride({
    required DayOverrideMode mode,
    required String startDateIso,
    String? endDateIso,
    String? targetDateIso,
    String note = '',
  }) async {
    final rule = DayOverrideRule(
      id: _nextId('day'),
      mode: mode,
      startDateIso: startDateIso,
      endDateIso: endDateIso,
      targetDateIso: targetDateIso,
      note: note,
    );
    await _commit(
      _overlay.copyWith(
        dayOverrides: <DayOverrideRule>[..._overlay.dayOverrides, rule],
      ),
    );
    return rule;
  }

  Future<void> updateDayOverride(DayOverrideRule updated) async {
    await _commit(
      _overlay.copyWith(
        dayOverrides: <DayOverrideRule>[
          for (final r in _overlay.dayOverrides)
            if (r.id == updated.id) updated else r,
        ],
      ),
    );
  }

  Future<void> removeDayOverride(String id) async {
    await _commit(
      _overlay.copyWith(
        dayOverrides: _overlay.dayOverrides.where((r) => r.id != id).toList(),
      ),
    );
  }

  /// 批量导入迁移来的旧按天调课规则（不覆盖已有规则）；落盘成功返回 `true`。
  Future<bool> importMigratedDayOverrides(List<DayOverrideRule> rules) async {
    if (rules.isEmpty) return true;
    final existingIds = <String>{for (final r in _overlay.dayOverrides) r.id};
    final toAdd = <DayOverrideRule>[
      for (final r in rules)
        if (!existingIds.contains(r.id)) r,
    ];
    if (toAdd.isEmpty) return true;
    return _commit(
      _overlay.copyWith(
        dayOverrides: <DayOverrideRule>[..._overlay.dayOverrides, ...toAdd],
      ),
      recordUndo: false,
    );
  }

  // ---------------------------------------------------------------------------
  // 2) 自建课 / 个人日程（CustomCourse）
  // ---------------------------------------------------------------------------

  Future<CustomCourse> addCustomCourse({
    required String name,
    String teacher = '',
    String location = '',
    required int day,
    required int startPeriod,
    required int endPeriod,
    required List<int> weeks,
    bool followDayOverride = true,
    String note = '',
    int? colorIndex,
  }) async {
    final course = CustomCourse(
      id: _nextId('cst'),
      name: name.trim(),
      teacher: teacher.trim(),
      location: location.trim(),
      day: day,
      startPeriod: startPeriod,
      endPeriod: endPeriod,
      weeks: (weeks.toSet().toList()..sort()),
      followDayOverride: followDayOverride,
      note: note.trim(),
      colorIndex: colorIndex,
    );
    await _commit(
      _overlay.copyWith(
        customCourses: <CustomCourse>[..._overlay.customCourses, course],
      ),
    );
    return course;
  }

  Future<List<CustomCourse>> addCustomCoursesForDays({
    required String name,
    String teacher = '',
    String location = '',
    required List<int> days,
    required int startPeriod,
    required int endPeriod,
    required List<int> weeks,
    bool followDayOverride = true,
    String note = '',
    int? colorIndex,
  }) async {
    final sortedWeeks = weeks.toSet().toList()..sort();
    final sortedDays = days.toSet().toList()..sort();
    final created = <CustomCourse>[
      for (final day in sortedDays)
        CustomCourse(
          id: _nextId('cst'),
          name: name.trim(),
          teacher: teacher.trim(),
          location: location.trim(),
          day: day,
          startPeriod: startPeriod,
          endPeriod: endPeriod,
          weeks: sortedWeeks,
          followDayOverride: followDayOverride,
          note: note.trim(),
          colorIndex: colorIndex,
        ),
    ];
    if (created.isEmpty) return created;
    await _commit(
      _overlay.copyWith(
        customCourses: <CustomCourse>[..._overlay.customCourses, ...created],
      ),
    );
    return created;
  }

  Future<void> updateCustomCourse(CustomCourse updated) async {
    await _commit(
      _overlay.copyWith(
        customCourses: <CustomCourse>[
          for (final c in _overlay.customCourses)
            if (c.id == updated.id) updated else c,
        ],
      ),
    );
  }

  Future<void> removeCustomCourse(String id) async {
    await _commit(
      _overlay.copyWith(
        customCourses: _overlay.customCourses.where((c) => c.id != id).toList(),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // 3) 整门课补丁（CoursePatch）与单次课补丁（LessonPatch）
  // ---------------------------------------------------------------------------

  Future<void> upsertCoursePatch(CoursePatch patch) async {
    final list = _overlay.coursePatches
        .where((p) => p.courseUid != patch.courseUid)
        .toList();
    if (!patch.isEmpty) list.add(patch);
    await _commit(_overlay.copyWith(coursePatches: list));
  }

  Future<void> removeCoursePatch(String courseUid) async {
    await _commit(
      _overlay.copyWith(
        coursePatches: _overlay.coursePatches
            .where((p) => p.courseUid != courseUid)
            .toList(),
      ),
    );
  }

  Future<void> upsertLessonPatch(LessonPatch patch) async {
    final list = _overlay.lessonPatches
        .where((p) => p.origin.key != patch.origin.key)
        .toList();
    if (!patch.isEmpty) list.add(patch);
    await _commit(_overlay.copyWith(lessonPatches: list));
  }

  Future<void> removeLessonPatch(String patchId) async {
    await _commit(
      _overlay.copyWith(
        lessonPatches: _overlay.lessonPatches
            .where((p) => p.id != patchId)
            .toList(),
      ),
    );
  }

  /// 生成新补丁 ID（供 UI 编辑抽屉构造补丁时使用）。
  String generatePatchId(String prefix) => _nextId(prefix);

  // ---------------------------------------------------------------------------
  // 4) 重叠簇置顶与同步冲突决策
  // ---------------------------------------------------------------------------

  Future<void> pinClusterInstance(String clusterKey, String instanceId) async {
    if (_overlay.pinnedInstances[clusterKey] == instanceId) return;
    final nextPins = Map<String, String>.of(_overlay.pinnedInstances)
      ..[clusterKey] = instanceId;
    await _commit(
      _overlay.copyWith(pinnedInstances: nextPins),
      recordUndo: false,
    );
  }

  /// 教务同步完成后执行三方合并，仅在结果有变更时落盘并通知监听者。
  Future<SyncReconcileResult> reconcileSync({
    required Schedule? previous,
    required Schedule fetched,
    required int maxWeek,
  }) async {
    final result = reconcileScheduleSync(
      previous: previous,
      fetched: fetched,
      overlay: _overlay,
      maxWeek: maxWeek,
    );
    if (result.hasChanges) {
      await _commit(result.overlay, recordUndo: false);
    }
    return result;
  }

  Future<void> resolveKeepUser(String conflictId) async {
    await _commit(
      resolveConflictKeepUser(_overlay, conflictId),
      recordUndo: false,
    );
  }

  Future<void> resolveAcceptRemote(String conflictId) async {
    await _commit(
      resolveConflictAcceptRemote(_overlay, conflictId),
      recordUndo: false,
    );
  }

  Future<void> resolveConvertToCustom(String conflictId) async {
    await _commit(
      resolveConflictConvertToCustom(
        _overlay,
        conflictId,
        newCustomId: _nextId('cst'),
      ),
      recordUndo: false,
    );
  }

  Future<void> resolveShadow(
    String conflictId, {
    required bool removeCustomCourse,
  }) async {
    await _commit(
      resolveShadowDuplicate(
        _overlay,
        conflictId,
        removeCustomCourse: removeCustomCourse,
      ),
      recordUndo: false,
    );
  }

  /// 一键还原当前学期的全部本地修改（保留分桶元信息）。
  Future<void> clearAllModifications() async {
    await _commit(
      ScheduleOverlay.empty(
        accountKey: _overlay.accountKey,
        termId: _overlay.termId,
      ),
    );
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

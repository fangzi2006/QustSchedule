/// 桌面小组件的编排服务：监听课表、学业考试与偏好变动，防抖计算快照并同步给原生。
///
/// 遵循与 [ReminderService] 同等级的稳定性纪律：
///  1. `model.prefs.preferencesLoaded == false` 前绝不下发，防止冷启动默认值覆盖用户自定义样式；
///  2. 300ms 防抖 + 单飞串行队列 + FNV-1a 指纹去重（滑动/切页零冗余通信）；
///  3. 退出登录时下发未登录空态快照（保留样式，清空课表与考试数据防隐私残留）。
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:zf_academic/zf_academic.dart';

import 'app_model.dart';
import 'debounced_sync_queue.dart';
import 'diagnostics/diagnostic_models.dart';
import 'route_settled.dart';
import 'schedule_engine/schedule_overlay.dart';
import 'timetable.dart';
import 'widget_gateway.dart';
import 'widget_planner.dart';
import 'widget_style.dart';

/// 纯 Dart 可跨 Isolate 传递的小组件快照计算入参。
class WidgetSnapshotInput {
  const WidgetSnapshotInput.signedOut({required this.styles, required this.now})
    : signedIn = false,
      termId = '',
      entries = const <ScheduleEntry>[],
      termStart = null,
      timetables = const <Timetable>[],
      sectionCounts = const <PeriodGroup, int>{},
      maxWeek = 0,
      overlay = null,
      exams = const <ExamItem>[],
      showExamsInWeekGrid = true;

  const WidgetSnapshotInput.signedIn({
    required this.termId,
    required this.entries,
    required this.termStart,
    required this.timetables,
    required this.sectionCounts,
    required this.maxWeek,
    required this.styles,
    required this.now,
    required this.exams,
    this.showExamsInWeekGrid = true,
    this.overlay,
  }) : signedIn = true;

  final bool signedIn;
  final String termId;
  final List<ScheduleEntry> entries;
  final DateTime? termStart;
  final List<Timetable> timetables;
  final Map<PeriodGroup, int> sectionCounts;
  final int maxWeek;
  final DesktopWidgetConfigSet styles;
  final DateTime now;
  final List<ExamItem> exams;
  final bool showExamsInWeekGrid;
  final ScheduleOverlay? overlay;

  /// 纯函数执行快照计算（无 UI/I/O 依赖，可直接在后台 Isolate 调用）。
  WidgetSnapshot compute() {
    if (!signedIn || termStart == null) {
      return buildSignedOutWidgetSnapshot(styles, now: now);
    }
    return buildWidgetSnapshot(
      termId: termId,
      entries: entries,
      termStart: termStart!,
      timetables: timetables,
      sectionCounts: sectionCounts,
      maxWeek: maxWeek,
      styles: styles,
      now: now,
      overlay: overlay,
      exams: exams,
      showExamsInWeekGrid: showExamsInWeekGrid,
    );
  }
}

class DesktopWidgetService {
  DesktopWidgetService({
    required this.model,
    DesktopWidgetGateway? gateway,
    Duration debounce = const Duration(milliseconds: 300),
    DateTime Function()? now,
  }) : _ownsGateway = gateway == null,
       _gateway = gateway ?? MethodChannelDesktopWidgetGateway(),
       _nowOverride = now {
    _queue = DebouncedSyncQueue<bool>(
      debounce: debounce,
      fallbackResult: false,
      onSync: _syncOnce,
      onCancel: _gateway.clearSnapshot,
    );
    model.scheduleState.addListener(_onChanged);
    model.routeNotifier.addListener(_onChanged);
    model.academic.currentTermExamsNotifier.addListener(_onChanged);
    model.prefs.prefsNotifier.addListener(_onChanged);
    model.prefs.showExamsInScheduleNotifier.addListener(_onChanged);
    model.scheduleOverlay.addListener(_onChanged);
  }

  final AppModel model;
  final bool _ownsGateway;
  final DesktopWidgetGateway _gateway;
  final DateTime Function()? _nowOverride;
  late final DebouncedSyncQueue<bool> _queue;

  DateTime _now() => (_nowOverride ?? DateTime.now)();

  String? _lastFingerprint;
  String? _lastPayloadJson;
  WidgetSnapshot? _lastSnapshot;

  WidgetSnapshot? get lastSnapshot => _lastSnapshot;
  String? get lastFingerprint => _lastFingerprint;
  int get lastPayloadBytes => _lastPayloadJson?.length ?? 0;

  void _onChanged() => _queue.schedule();

  /// 立即同步一次桌面小组件快照。
  ///
  /// [force] 为 `true` 时忽略指纹去重（如回到前台、覆盖安装后兜底刷新）。
  Future<bool> syncNow({bool force = false}) => _queue.syncNow(force: force);

  Future<bool> _syncOnce(bool force, int epoch) async {
    if (_queue.isDisposed || !model.prefs.preferencesLoaded) return false;
    final prevFingerprint = _lastFingerprint;

    // 生产环境将 18-20 周投影与 ~50KB JSON 编码卸载至后台 Isolate；测试替身直调 buildSnapshot 保持可观测。
    final ({WidgetSnapshot snapshot, String? payloadJson, bool sameFingerprint})
    computed;
    if (_ownsGateway) {
      final input = captureSnapshotInput();
      if (input == null) return false;
      computed = await runInBackground(
        () => _buildWidgetPayload(
          input.compute(),
          prevFingerprint: prevFingerprint,
        ),
      );
      if (_queue.isDisposed || epoch != _queue.epoch) return false;
    } else {
      final snap = buildSnapshot();
      if (snap == null) return false;
      computed = _buildWidgetPayload(snap, prevFingerprint: prevFingerprint);
    }

    final String payloadJson;
    if (computed.sameFingerprint) {
      if (!force) return true;
      payloadJson = _lastPayloadJson ?? computed.snapshot.toPayloadJson();
    } else {
      payloadJson = computed.payloadJson!;
    }
    final snapshot = computed.snapshot;
    final ok = await _gateway.syncSnapshot(payloadJson);
    if (_queue.isDisposed || epoch != _queue.epoch) return ok;
    _lastSnapshot = snapshot;
    if (ok) {
      _lastFingerprint = snapshot.fingerprint;
      _lastPayloadJson = payloadJson;
    }
    model.diagnostics.record(
      DiagnosticCategory.widget,
      ok ? 'widget:synced' : 'widget:sync-failed',
      level: ok ? DiagLevel.info : DiagLevel.warning,
      data: <String, Object?>{
        'signedIn': snapshot.signedIn,
        'days': snapshot.days.length,
        'exams': snapshot.upcomingExams.length,
        'weeks': snapshot.weeks.length,
        'bytes': payloadJson.length,
        'fingerprint': snapshot.fingerprint,
        'force': force,
      },
    );
    return ok;
  }

  /// 采集当前不可变快照计算入参（UI 线程 O(1)），供页面在后台 Isolate 并行计算快照；
  /// `preferencesLoaded == false` 时返回 null。
  WidgetSnapshotInput? captureSnapshotInput() {
    if (!model.prefs.preferencesLoaded) return null;
    final now = _now();
    final schedule = model.scheduleState.schedule;
    final termStart = model.scheduleState.termStart;
    if (schedule == null || termStart == null) {
      return WidgetSnapshotInput.signedOut(
        styles: model.prefs.widgetConfig,
        now: now,
      );
    }

    // 严格遵守跨学期隔离契约：仅当考试实际归属当前课表学期时纳入小组件。
    final exams = List<ExamItem>.unmodifiable(
      model.academic.currentTermExamsFor(schedule.termId),
    );

    return WidgetSnapshotInput.signedIn(
      termId: schedule.termId,
      entries: List<ScheduleEntry>.unmodifiable(schedule.entries),
      termStart: termStart,
      timetables: List<Timetable>.unmodifiable(model.prefs.timetables),
      sectionCounts: Map<PeriodGroup, int>.unmodifiable(
        model.prefs.sectionCounts,
      ),
      maxWeek: model.scheduleState.maxWeek,
      styles: model.prefs.widgetConfig,
      now: now,
      overlay: model.scheduleOverlay.overlay,
      exams: exams,
      showExamsInWeekGrid: model.prefs.showExamsInSchedule,
    );
  }

  /// 基于当前 [AppModel] 构造桌面小组件快照；`preferencesLoaded == false` 时返回 null。
  WidgetSnapshot? buildSnapshot() => captureSnapshotInput()?.compute();

  /// 强制清空原生快照并复位指纹记忆。
  Future<void> clearAll() => _queue.cancelAll(
    onResetState: () {
      _lastFingerprint = null;
      _lastPayloadJson = null;
      _lastSnapshot = null;
    },
  );

  Future<bool> requestPinWidget(DesktopWidgetKind kind) =>
      _gateway.requestPinWidget(kind);

  Future<Map<DesktopWidgetKind, int>> getPinnedCounts() =>
      _gateway.getPinnedCounts();

  /// 原生广播/Pin 成功回调实时推送的最新桌面实例数量。
  ValueListenable<Map<DesktopWidgetKind, int>?> get livePinnedCounts =>
      _gateway.livePinnedCounts;

  /// 确保已挂载桌面实例变更推送处理器。
  Future<void> ensureLivePinnedUpdates() => _queue.isDisposed
      ? Future<void>.value()
      : _gateway.ensureLivePinnedUpdates();

  void dispose() {
    _queue.dispose();
    model.scheduleState.removeListener(_onChanged);
    model.routeNotifier.removeListener(_onChanged);
    model.academic.currentTermExamsNotifier.removeListener(_onChanged);
    model.prefs.prefsNotifier.removeListener(_onChanged);
    model.prefs.showExamsInScheduleNotifier.removeListener(_onChanged);
    model.scheduleOverlay.removeListener(_onChanged);
    if (_ownsGateway) {
      final gateway = _gateway;
      if (gateway is MethodChannelDesktopWidgetGateway) {
        gateway.dispose();
      }
    }
  }
}

({WidgetSnapshot snapshot, String? payloadJson, bool sameFingerprint})
_buildWidgetPayload(
  WidgetSnapshot snapshot, {
  required String? prevFingerprint,
}) {
  final same = snapshot.fingerprint == prevFingerprint;
  return (
    snapshot: snapshot,
    payloadJson: same ? null : snapshot.toPayloadJson(),
    sameFingerprint: same,
  );
}

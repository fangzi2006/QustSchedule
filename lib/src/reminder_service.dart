/// 提醒的编排层：什么时候重算、什么时候下发、什么时候取消。
///
/// 三条纪律：
///  1. **偏好没读到之前不动手**——冷启动时 `reminderEnabled` 还是默认的
///     `false`，此时同步会把用户真正开着的提醒当成"关掉了"而清空闹钟；
///  2. **指纹没变就不重排**——否则每次回到前台都要跟原生来回一趟；
///  3. **原生失败不清数据**——保留旧 payload（旧闹钟还能响），下次再试。
library;

import 'dart:async';

import 'package:zf_academic/zf_academic.dart';

import 'app_model.dart';
import 'debounced_sync_queue.dart';
import 'diagnostics/diagnostic_models.dart';
import 'reminder_gateway.dart';
import 'reminder_planner.dart';
import 'route_settled.dart';
import 'schedule_engine/schedule_overlay.dart';
import 'timetable.dart';

class ReminderService {
  ReminderService({
    required this.model,
    ReminderGateway? gateway,
    Duration debounce = const Duration(milliseconds: 300),
    DateTime Function()? now,
  }) : _ownsGateway = gateway == null,
       _gateway = gateway ?? const MethodChannelReminderGateway(),
       _now = now ?? DateTime.now {
    _queue = DebouncedSyncQueue<ReminderSyncResult?>(
      debounce: debounce,
      fallbackResult: null,
      onSync: _syncOnce,
      onCancel: _gateway.cancel,
    );
    model.scheduleState.addListener(_onModelChanged);
    model.routeNotifier.addListener(_onModelChanged);
    model.prefs.prefsNotifier.addListener(_onModelChanged);
    model.scheduleOverlay.addListener(_onModelChanged);
  }

  final AppModel model;
  final bool _ownsGateway;
  final ReminderGateway _gateway;
  final DateTime Function() _now;
  late final DebouncedSyncQueue<ReminderSyncResult?> _queue;

  /// 已经"取消过"一次：课表没了 / 开关关着时不必每次通知都再调一次原生。
  bool _cancelled = false;

  String? _lastFingerprint;
  ReminderPlan? _lastPlan;
  ReminderSyncResult? _lastResult;
  ReminderRuntimeStatus? _lastStatus;

  /// 最近一次规划结果（诊断页展示覆盖范围）。
  ReminderPlan? get lastPlan => _lastPlan;

  /// 最近一次下发结果。
  ReminderSyncResult? get lastResult => _lastResult;

  /// 最近一次查到的原生状态（页面打开时刷新）。
  ReminderRuntimeStatus? get lastStatus => _lastStatus;

  /// 最近一次成功同步的指纹。
  String? get lastFingerprint => _lastFingerprint;

  /// 模型变了：防抖后排一次。
  ///
  /// 课表刷新、改作息、改调课、改开关都会走到这里；300ms 足够把
  /// "连续调整提前量"合并成一次下发（与参考实现一致）。
  void _onModelChanged() => _queue.schedule();

  /// 立即同步一次。
  ///
  /// [force] 为 true 时忽略指纹（回到前台、覆盖安装后恢复用）——系统可能在
  /// App 不在时清掉闹钟（force-stop、清后台），指纹相同也必须重排一遍。
  ///
  /// 若前一次原生同步仍在进行，本次请求合并排队并串行跟进执行，确保最后一次
  /// 参数（如刚刚调好的提前量）必定落地且返回值与状态快照顺序一致。
  ///
  /// 返回 null 表示这次什么都没做（偏好未加载 / 没开提醒 / 没有课表）。
  Future<ReminderSyncResult?> syncNow({bool force = false}) =>
      _queue.syncNow(force: force);

  Future<ReminderSyncResult?> _syncOnce(bool force, int epoch) async {
    if (_queue.isDisposed) return null;
    // 冷启动保护：偏好还没读到，默认的 false 不代表用户关掉了提醒。
    if (!model.prefs.preferencesLoaded) return null;

    final input = _capturePlanInput();
    if (input == null) {
      await _cancelIfNeeded();
      return null;
    }

    final prevFingerprint = _lastFingerprint;
    final ({ReminderPlan plan, String? payloadJson}) computed;
    if (_ownsGateway) {
      computed = await runInBackground(
        () => _buildReminderPayload(
          input.compute(),
          force: force,
          prevFingerprint: prevFingerprint,
        ),
      );
      if (_queue.isDisposed || epoch != _queue.epoch) return null;
    } else {
      computed = _buildReminderPayload(
        input.compute(),
        force: force,
        prevFingerprint: prevFingerprint,
      );
    }

    final payloadJson = computed.payloadJson;
    if (payloadJson == null) return _lastResult;
    final plan = computed.plan;
    final result = await _gateway.sync(payloadJson, forceRearm: force);
    if (_queue.isDisposed || epoch != _queue.epoch) return result;
    _cancelled = false;
    _lastResult = result;
    _lastPlan = plan;
    // 只有真的排上了才记住指纹：失败了下次还得重试。
    if (result.ok) _lastFingerprint = plan.fingerprint;
    model.diagnostics.record(
      DiagnosticCategory.reminder,
      result.ok ? 'reminder:synced' : 'reminder:sync-failed',
      level: result.ok ? DiagLevel.info : DiagLevel.warning,
      message: result.error ?? '',
      data: <String, Object?>{
        'scheduled': result.scheduled,
        'events': plan.events.length,
        'skipped': plan.skipped,
        'fingerprint': plan.fingerprint,
        'force': force,
      },
    );
    return result;
  }

  _ReminderPlanInput? _capturePlanInput() {
    if (!model.prefs.preferencesLoaded || !model.prefs.reminderEnabled) {
      return null;
    }
    final schedule = model.scheduleState.schedule;
    final termStart = model.scheduleState.termStart;
    if (schedule == null || termStart == null) return null;
    return _ReminderPlanInput(
      entries: List<ScheduleEntry>.unmodifiable(schedule.entries),
      termStart: termStart,
      timetables: List<Timetable>.unmodifiable(model.prefs.timetables),
      sectionCounts: Map<PeriodGroup, int>.unmodifiable(
        model.prefs.sectionCounts,
      ),
      now: _now(),
      leadMinutes: model.prefs.reminderLeadMinutes,
      maxWeek: model.scheduleState.maxWeek,
      overlay: model.scheduleOverlay.overlay,
      termId: schedule.termId,
      style: model.prefs.reminderStyle,
    );
  }

  /// 按当前课表与设置规划一次；条件不足时返回 null（表示应当取消）。
  ///
  /// 抽成公开方法是为了让单测能只验规划、不碰平台通道。
  ReminderPlan? buildPlan() => _capturePlanInput()?.compute();

  Future<void> _cancelIfNeeded() async {
    if (_cancelled) return;
    _cancelled = true;
    _lastFingerprint = null;
    _lastPlan = null;
    _lastResult = null;
    await _gateway.cancel();
  }

  /// 强制取消（退出登录、换账号时用）：无论指纹如何都清一遍。
  Future<void> cancelAll() => _queue.cancelAll(
    onResetState: () {
      _cancelled = true;
      _lastFingerprint = null;
      _lastPlan = null;
      _lastResult = null;
    },
  );

  /// 查一次原生状态（诊断/权限卡片打开时调用，不进 build 热路径）。
  Future<ReminderRuntimeStatus> refreshStatus() async {
    final status = await _gateway.status();
    if (_queue.isDisposed) return status;
    _lastStatus = status;
    return status;
  }

  /// 申请通知权限，返回授权结果。
  Future<bool> requestNotificationPermission() async {
    final granted = await _gateway.requestNotificationPermission();
    await refreshStatus();
    return granted;
  }

  /// 打开应用通知管理页，供用户手动配置横幅与锁屏总开关。
  Future<void> openNotificationSettings() async {
    await _gateway.openNotificationSettings();
    await refreshStatus();
  }

  /// 跳到精确闹钟授权页，返回"当前是否已授权"。
  Future<bool> openExactAlarmSettings() async {
    final allowed = await _gateway.openExactAlarmSettings();
    await refreshStatus();
    return allowed;
  }

  /// 跳到电池优化设置页（没有返回值，用户自己决定）。
  Future<void> openBatterySettings() async {
    await _gateway.openBatterySettings();
    await refreshStatus();
  }

  /// 打开自启动设置；返回是否真的落到厂商自启动页（false = 系统设置主页）。
  Future<bool> openAutostartSettings() async {
    final vendor = await _gateway.openAutostartSettings();
    await refreshStatus();
    return vendor;
  }

  /// 延迟发一条测试提醒，验证"闹钟 → 通知"这条链路本身是通的。
  ///
  /// 形态取用户当前设置：开了流体云就测卡片，否则测横幅。
  Future<bool> sendTestReminder({int delaySeconds = 60}) async {
    return _gateway.sendTestReminder(
      style: model.prefs.reminderStyle.wireName,
      delaySeconds: delaySeconds,
    );
  }

  /// 立刻显示一条示例提醒，不挂闹钟（诊断页预览形态用）。
  Future<bool> previewReminder() {
    return _gateway.previewReminder(
      style: model.prefs.reminderStyle.wireName,
      leadMinutes: model.prefs.reminderLeadMinutes,
    );
  }

  /// 立刻收起流体云卡片（用户手动停止，或切回横幅后兜底）。
  Future<void> stopFluid() async {
    await _gateway.stopFluid();
    await refreshStatus();
  }

  /// 显示系统级 Toast 提示。
  Future<void> showToast(String message, {bool longDuration = false}) =>
      _gateway.showToast(message, longDuration: longDuration);

  void dispose() {
    _queue.dispose();
    model.scheduleState.removeListener(_onModelChanged);
    model.routeNotifier.removeListener(_onModelChanged);
    model.prefs.prefsNotifier.removeListener(_onModelChanged);
    model.scheduleOverlay.removeListener(_onModelChanged);
  }
}

class _ReminderPlanInput {
  const _ReminderPlanInput({
    required this.entries,
    required this.termStart,
    required this.timetables,
    required this.sectionCounts,
    required this.now,
    required this.leadMinutes,
    required this.maxWeek,
    required this.overlay,
    required this.termId,
    required this.style,
  });

  final List<ScheduleEntry> entries;
  final DateTime termStart;
  final List<Timetable> timetables;
  final Map<PeriodGroup, int> sectionCounts;
  final DateTime now;
  final int leadMinutes;
  final int maxWeek;
  final ScheduleOverlay overlay;
  final String termId;
  final ReminderStyle style;

  ReminderPlan compute() => planCourseReminders(
    entries: entries,
    termStart: termStart,
    timetables: timetables,
    sectionCounts: sectionCounts,
    now: now,
    leadMinutes: leadMinutes,
    maxWeek: maxWeek,
    overlay: overlay,
    termId: termId,
    style: style,
  );
}

({ReminderPlan plan, String? payloadJson}) _buildReminderPayload(
  ReminderPlan plan, {
  required bool force,
  required String? prevFingerprint,
}) {
  if (!force && plan.fingerprint == prevFingerprint) {
    return (plan: plan, payloadJson: null);
  }
  return (plan: plan, payloadJson: plan.toPayloadJson());
}

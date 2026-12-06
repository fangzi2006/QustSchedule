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
import 'diagnostics/diagnostic_models.dart';
import 'reminder_gateway.dart';
import 'reminder_planner.dart';
import 'reschedule.dart';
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
       // 命名参数不能以下划线开头，只能显式赋值（不是能写成 this._debounce）。
       // ignore: prefer_initializing_formals
       _debounce = debounce,
       _now = now ?? DateTime.now {
    model.scheduleState.addListener(_onModelChanged);
    model.routeNotifier.addListener(_onModelChanged);
    model.prefsNotifier.addListener(_onModelChanged);
    model.scheduleOverlay.addListener(_onModelChanged);
  }

  final AppModel model;
  final bool _ownsGateway;
  final ReminderGateway _gateway;
  final Duration _debounce;
  final DateTime Function() _now;

  Timer? _timer;
  bool _disposed = false;
  Future<void>? _syncInFlight;
  Future<void>? _cancelInFlight;
  Completer<ReminderSyncResult?>? _queuedSyncCompleter;
  bool _queuedForce = false;
  Completer<ReminderSyncResult?>? _postCancelSyncCompleter;
  bool _postCancelForce = false;
  int _syncEpoch = 0;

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
  void _onModelChanged() {
    if (_disposed) return;
    _timer?.cancel();
    _timer = Timer(_debounce, () => unawaited(syncNow()));
  }

  /// 立即同步一次。
  ///
  /// [force] 为 true 时忽略指纹（回到前台、覆盖安装后恢复用）——系统可能在
  /// App 不在时清掉闹钟（force-stop、清后台），指纹相同也必须重排一遍。
  ///
  /// 若前一次原生同步仍在进行，本次请求合并排队并串行跟进执行，确保最后一次
  /// 参数（如刚刚调好的提前量）必定落地且返回值与状态快照顺序一致。
  ///
  /// 返回 null 表示这次什么都没做（偏好未加载 / 没开提醒 / 没有课表）。
  Future<ReminderSyncResult?> syncNow({bool force = false}) {
    if (_disposed) return Future<ReminderSyncResult?>.value(null);
    _timer?.cancel();
    _timer = null;

    final cancelFlight = _cancelInFlight;
    if (cancelFlight != null) {
      final existing = _postCancelSyncCompleter;
      _postCancelForce = _postCancelForce || force;
      if (existing != null) return existing.future;
      final completer = Completer<ReminderSyncResult?>();
      _postCancelSyncCompleter = completer;
      unawaited(
        cancelFlight.whenComplete(() {
          final pending = _postCancelSyncCompleter;
          final pendingForce = _postCancelForce;
          _postCancelSyncCompleter = null;
          _postCancelForce = false;
          if (pending == null || pending.isCompleted) return;
          if (_disposed) {
            pending.complete(null);
            return;
          }
          syncNow(force: pendingForce)
              .then(pending.complete, onError: pending.completeError);
        }),
      );
      return completer.future;
    }

    if (_syncInFlight != null) {
      _queuedForce = _queuedForce || force;
      final existing = _queuedSyncCompleter;
      if (existing != null) return existing.future;
      final completer = Completer<ReminderSyncResult?>();
      _queuedSyncCompleter = completer;
      return completer.future;
    }

    final completer = Completer<ReminderSyncResult?>();
    _syncInFlight = _runSyncLoop(
      initialForce: force,
      initialCompleter: completer,
    );
    return completer.future;
  }

  Future<void> _runSyncLoop({
    required bool initialForce,
    required Completer<ReminderSyncResult?> initialCompleter,
  }) async {
    var force = initialForce;
    var completer = initialCompleter;
    try {
      while (true) {
        if (_disposed) {
          if (!completer.isCompleted) completer.complete(null);
          break;
        }
        final epochAtStart = _syncEpoch;
        try {
          final result = await _syncOnce(force: force);
          if (!completer.isCompleted) {
            completer.complete(result);
          }
        } catch (error, stackTrace) {
          if (!completer.isCompleted) {
            completer.completeError(error, stackTrace);
          }
        }

        final nextCompleter = _queuedSyncCompleter;
        final nextForce = _queuedForce;
        _queuedSyncCompleter = null;
        _queuedForce = false;

        if (nextCompleter == null) break;
        if (_disposed ||
            _cancelInFlight != null ||
            epochAtStart != _syncEpoch) {
          if (!nextCompleter.isCompleted) {
            nextCompleter.complete(null);
          }
          break;
        }
        force = nextForce;
        completer = nextCompleter;
      }
    } finally {
      _syncInFlight = null;
      final leftover = _queuedSyncCompleter;
      _queuedSyncCompleter = null;
      _queuedForce = false;
      if (leftover != null && !leftover.isCompleted) {
        leftover.complete(null);
      }
    }
  }

  Future<ReminderSyncResult?> _syncOnce({required bool force}) async {
    if (_disposed) return null;
    // 冷启动保护：偏好还没读到，默认的 false 不代表用户关掉了提醒。
    if (!model.preferencesLoaded) return null;

    final epoch = _syncEpoch;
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
      if (_disposed || epoch != _syncEpoch) return null;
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
    final result = await _gateway.sync(payloadJson);
    if (_disposed || epoch != _syncEpoch) return result;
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
    if (!model.preferencesLoaded || !model.reminderEnabled) return null;
    final schedule = model.schedule;
    final termStart = model.termStart;
    if (schedule == null || termStart == null) return null;
    return _ReminderPlanInput(
      entries: List<ScheduleEntry>.unmodifiable(schedule.entries),
      reschedules: List<RescheduleRule>.unmodifiable(model.reschedules),
      termStart: termStart,
      timetables: List<Timetable>.unmodifiable(model.timetables),
      sectionCounts: Map<PeriodGroup, int>.unmodifiable(model.sectionCounts),
      now: _now(),
      leadMinutes: model.reminderLeadMinutes,
      maxWeek: model.maxWeek,
      overlay: model.scheduleOverlay.overlay,
      termId: schedule.termId,
      style: model.reminderStyle,
      fluidUntilEnd: model.reminderFluidUntilEnd,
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
  Future<void> cancelAll() {
    if (_disposed) return Future<void>.value();
    final existingCancel = _cancelInFlight;
    if (existingCancel != null) {
      final postCancel = _postCancelSyncCompleter;
      _postCancelSyncCompleter = null;
      _postCancelForce = false;
      if (postCancel != null && !postCancel.isCompleted) {
        postCancel.complete(null);
      }
      return existingCancel;
    }

    _syncEpoch++;
    _timer?.cancel();
    _timer = null;
    _cancelled = true;
    _lastFingerprint = null;
    _lastPlan = null;
    _lastResult = null;
    final preCancelQueued = _queuedSyncCompleter;
    _queuedSyncCompleter = null;
    _queuedForce = false;
    if (preCancelQueued != null && !preCancelQueued.isCompleted) {
      preCancelQueued.complete(null);
    }

    final flight = _runCancelAll();
    _cancelInFlight = flight;
    return flight;
  }

  Future<void> _runCancelAll() async {
    try {
      while (_syncInFlight != null) {
        try {
          await _syncInFlight;
        } catch (_) {}
      }
      if (_disposed) return;
      await _gateway.cancel();
    } finally {
      _cancelInFlight = null;
    }
  }

  /// 查一次原生状态（诊断/权限卡片打开时调用，不进 build 热路径）。
  Future<ReminderRuntimeStatus> refreshStatus() async {
    final status = await _gateway.status();
    if (_disposed) return status;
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
      style: model.reminderStyle.wireName,
      delaySeconds: delaySeconds,
    );
  }

  /// 立刻显示一条示例提醒，不挂闹钟（诊断页预览形态用）。
  Future<bool> previewReminder() {
    return _gateway.previewReminder(
      style: model.reminderStyle.wireName,
      leadMinutes: model.reminderLeadMinutes,
      untilEnd: model.reminderFluidUntilEnd,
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
    _disposed = true;
    _syncEpoch++;
    _timer?.cancel();
    _timer = null;
    model.scheduleState.removeListener(_onModelChanged);
    model.routeNotifier.removeListener(_onModelChanged);
    model.prefsNotifier.removeListener(_onModelChanged);
    model.scheduleOverlay.removeListener(_onModelChanged);
    final queued = _queuedSyncCompleter;
    _queuedSyncCompleter = null;
    _queuedForce = false;
    if (queued != null && !queued.isCompleted) {
      queued.complete(null);
    }
    final postCancel = _postCancelSyncCompleter;
    _postCancelSyncCompleter = null;
    _postCancelForce = false;
    if (postCancel != null && !postCancel.isCompleted) {
      postCancel.complete(null);
    }
  }
}

class _ReminderPlanInput {
  const _ReminderPlanInput({
    required this.entries,
    required this.reschedules,
    required this.termStart,
    required this.timetables,
    required this.sectionCounts,
    required this.now,
    required this.leadMinutes,
    required this.maxWeek,
    required this.overlay,
    required this.termId,
    required this.style,
    required this.fluidUntilEnd,
  });

  final List<ScheduleEntry> entries;
  final List<RescheduleRule> reschedules;
  final DateTime termStart;
  final List<Timetable> timetables;
  final Map<PeriodGroup, int> sectionCounts;
  final DateTime now;
  final int leadMinutes;
  final int maxWeek;
  final ScheduleOverlay overlay;
  final String termId;
  final ReminderStyle style;
  final bool fluidUntilEnd;

  ReminderPlan compute() => planCourseReminders(
    entries: entries,
    reschedules: reschedules,
    termStart: termStart,
    timetables: timetables,
    sectionCounts: sectionCounts,
    now: now,
    leadMinutes: leadMinutes,
    maxWeek: maxWeek,
    overlay: overlay,
    termId: termId,
    style: style,
    fluidUntilEnd: fluidUntilEnd,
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

part of '../debug_page.dart';

class _OverviewTab extends StatefulWidget {
  const _OverviewTab({
    required this.snapshot,
    required this.reminders,
    required this.onResample,
  });

  final DiagnosticSnapshot snapshot;
  final ReminderService? reminders;
  final Future<void> Function() onResample;

  @override
  State<_OverviewTab> createState() => _OverviewTabState();
}

class _OverviewTabState extends State<_OverviewTab> {
  bool _probing = false;
  ZfProbeReport? _probeReport;
  String? _probeError;
  bool _checkingSession = false;
  SessionState? _sessionCheckResult;

  Future<void> _runProbe() async {
    if (_probing) return;
    setState(() {
      _probing = true;
      _probeError = null;
    });
    final model = widget.snapshot.model;
    try {
      final report = await model.session.probeSchool();
      model.diagnostics.record(
        DiagnosticCategory.network,
        'debug_probe_done',
        message: 'reachable=${report.reachable} http=${report.httpStatus}',
      );
      if (mounted) setState(() => _probeReport = report);
    } catch (e) {
      model.diagnostics.recordError(
        DiagnosticCategory.network,
        'debug_probe_error',
        e,
      );
      if (mounted) setState(() => _probeError = '$e');
    } finally {
      if (mounted) setState(() => _probing = false);
    }
  }

  Future<void> _runCheckSession() async {
    if (_checkingSession) return;
    setState(() => _checkingSession = true);
    final model = widget.snapshot.model;
    try {
      final state = await model.session.checkSessionForDebug();
      model.diagnostics.record(
        DiagnosticCategory.auth,
        'debug_check_session',
        message: state.status.name,
      );
      if (!mounted) return;
      setState(() => _sessionCheckResult = state);
      showAppSnackBar(
        context,
        message: '会话校验: ${state.status.name}',
        type: state.status == SessionStatus.authenticated
            ? AppSnackBarType.success
            : AppSnackBarType.error,
      );
    } catch (e) {
      model.diagnostics.recordError(
        DiagnosticCategory.auth,
        'debug_check_session_error',
        e,
      );
      if (mounted) {
        showAppSnackBar(
          context,
          message: '会话校验失败: $e',
          type: AppSnackBarType.error,
        );
      }
    } finally {
      if (mounted) setState(() => _checkingSession = false);
    }
  }

  Future<void> _resetBreaker() => _runDebugAction(
    context,
    model: widget.snapshot.model,
    category: DiagnosticCategory.auth,
    event: 'debug_reset_breaker',
    action: widget.snapshot.model.session.resetBreakerForDebug,
    successMessage: '已解除自动登录熔断',
    onResample: widget.onResample,
  );

  Widget? _inlineFixFor(HealthCheckItem item) {
    final snap = widget.snapshot;
    if (item.title == '会话与自动登录' && snap.model.session.breakerOpen) {
      return TactileActionButton(
        variant: TactileActionVariant.text,
        label: const Text('解除熔断'),
        onPressed: _resetBreaker,
      );
    }
    if (item.title == '课前提醒可靠性' &&
        widget.reminders != null &&
        snap.reminderStatus?.dirty == true) {
      return TactileActionButton(
        variant: TactileActionVariant.text,
        label: const Text('立即重排'),
        onPressed: () => _runDebugAction(
          context,
          model: snap.model,
          category: DiagnosticCategory.reminder,
          event: 'debug_reminder_resync',
          action: () => widget.reminders!.syncNow(force: true),
          successMessage: '已重排课前提醒',
          onResample: widget.onResample,
        ),
      );
    }
    return null;
  }

  static String _cookieSummary(List<Map<String, Object?>> meta) {
    if (meta.isEmpty) return '无';
    return meta
        .map((c) {
          final flags = <String>[
            if (c['httpOnly'] == true) 'HttpOnly',
            if (c['secure'] == true) 'Secure',
          ];
          final name = '${c['name'] ?? ''}';
          return flags.isEmpty ? name : '$name (${flags.join('/')})';
        })
        .join(', ');
  }

  @override
  Widget build(BuildContext context) {
    final snap = widget.snapshot;
    final model = snap.model;
    final session = model.session;
    final colors = AppColors.of(context);
    final scheme = Theme.of(context).colorScheme;
    final mq = MediaQuery.of(context);
    final lastFetched = model.scheduleState.lastFetchedAt;

    final envRows = <(String, String)>[
      (
        '版本 / 平台',
        'v$appVersionFull · ${snap.platform} (${mq.size.width.round()}×${mq.size.height.round()} @${mq.devicePixelRatio.toStringAsFixed(1)}x)',
      ),
      ('教务地址', model.session.schoolBaseUrl),
      (
        '运行状态',
        <String>[
          model.status.name,
          if (model.errorCode.isNotEmpty) model.errorCode,
          if (model.message.isNotEmpty) model.message,
        ].join(' · '),
      ),
      (
        '当前账号',
        model.session.studentId.isEmpty && model.session.studentName.isEmpty
            ? '-'
            : '${model.session.studentId.isEmpty ? '-' : model.session.studentId} ${model.session.studentName}'
                  .trim(),
      ),
      (
        '会话 / 熔断',
        'epoch=${model.session.authEpoch} · ver=${session.sessionVersion} · relogin=${session.reloginEpoch} · '
            '${session.breakerOpen ? '已熔断' : '正常'}(${session.autoLoginFailures.length})',
      ),
      (
        '学期 / 课程',
        '${model.scheduleState.termId.isEmpty ? '-' : model.scheduleState.termId} · '
            '${model.scheduleState.terms == null ? '未加载学期' : '${model.scheduleState.terms!.items.length}学期'} · '
            '${model.scheduleState.schedule == null ? '未加载课表' : '${model.scheduleState.schedule!.entries.length}门课'}',
      ),
      (
        '周次 / 校历',
        '第 ${model.scheduleState.week}/${model.scheduleState.maxWeek} 周(今W${model.scheduleState.currentWeekOfToday}·本周${model.scheduleState.weekEntryCount}节) · '
            '${model.scheduleState.termStart == null ? '未定位' : '${formatIsoDate(model.scheduleState.termStart!)}(${model.prefs.raw.hasSavedTermStart(model.scheduleState.termId) ? '已校准' : '估算'})'}',
      ),
      (
        '上次同步',
        lastFetched == null
            ? '未同步'
            : _formatShortTime(lastFetched.millisecondsSinceEpoch),
      ),
      ('Cookie', _cookieSummary(session.cookieMeta)),
      (
        '动态统计',
        'HTTP ${model.session.requestLog.length} 条 · 事件 ${model.diagnostics.events.length} 条 (上次 ${model.diagnostics.previousSessionEvents.length})',
      ),
    ];

    final badgeColor = snap.failCount > 0
        ? scheme.error
        : (snap.warnCount > 0 ? colors.warning : colors.success);
    final badgeText = snap.failCount > 0
        ? '${snap.failCount} 异常${snap.warnCount > 0 ? ' · ${snap.warnCount} 警告' : ''}'
        : (snap.warnCount > 0
              ? '${snap.warnCount} 项警告'
              : '全部正常 ${snap.okCount}/${snap.healthChecks.length}');

    return SelectionArea(
      child: TransitionCacheExtentBuilder(
        builder: (context, scrollCacheExtent) => ListView(
          scrollCacheExtent: scrollCacheExtent,
          padding: const EdgeInsets.all(16),
          children: <Widget>[
            _SectionCard(
              title: '自动健康体检',
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: badgeColor.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(AppRadius.pill),
                    ),
                    child: Text(
                      badgeText,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: badgeColor,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  TactileIconButton(
                    icon: const Icon(Icons.refresh_rounded),
                    size: 30,
                    iconSize: 18,
                    surfaceStyle: TactileSurfaceStyle.tinted,
                    tooltip: '重新体检',
                    onPressed: () => unawaited(widget.onResample()),
                  ),
                ],
              ),
              child: Column(
                children: <Widget>[
                  for (final item in snap.healthChecks)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Padding(
                            padding: const EdgeInsets.only(top: 1),
                            child: Icon(
                              switch (item.status) {
                                HealthStatus.ok => Icons.check_circle_rounded,
                                HealthStatus.warn =>
                                  Icons.warning_amber_rounded,
                                HealthStatus.fail => Icons.error_rounded,
                              },
                              size: 17,
                              color: switch (item.status) {
                                HealthStatus.ok => colors.success,
                                HealthStatus.warn => colors.warning,
                                HealthStatus.fail => scheme.error,
                              },
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Text(
                                  '${item.title} · ${item.summary}',
                                  style: const TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                                if (item.detail.isNotEmpty)
                                  Text(
                                    item.detail,
                                    style: Theme.of(context).textTheme.bodySmall
                                        ?.copyWith(
                                          fontSize: 11,
                                          color: Theme.of(context).hintColor,
                                        ),
                                  ),
                              ],
                            ),
                          ),
                          if (_inlineFixFor(item) case final fixBtn?)
                            SelectionContainer.disabled(child: fixBtn),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            _SectionCard(
              title: '环境与状态',
              trailing: TactileIconButton(
                icon: const Icon(Icons.copy_all),
                size: 32,
                iconSize: 18,
                surfaceStyle: TactileSurfaceStyle.tinted,
                tooltip: '复制全部',
                onPressed: () => _copyText(
                  context,
                  envRows.map((row) => '${row.$1}: ${row.$2}').join('\n'),
                  '概览已复制',
                ),
              ),
              child: _KeyValueRows(rows: envRows),
            ),
            _SectionCard(
              title: '线路协议探测（不提交账密）',
              trailing: TactileActionButton(
                variant: TactileActionVariant.tonal,
                onPressed: _probing ? null : _runProbe,
                icon: _probing
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.radar_rounded, size: 16),
                label: Text(_probing ? '探测中...' : '立即探测'),
              ),
              child: _probeError != null
                  ? Text(
                      '探测失败: $_probeError',
                      style: TextStyle(fontSize: 12, color: scheme.error),
                    )
                  : _probeReport == null
                  ? Text(
                      '检测目标地址可达性、是否新正方、是否走 CAS 统一认证、是否需要验证码与 RSA 加密。',
                      style: Theme.of(context).textTheme.bodySmall,
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        _KeyValueRows(
                          rows: <(String, String)>[
                            (
                              '可达',
                              '${_probeReport!.reachable} (HTTP ${_probeReport!.httpStatus ?? '-'})',
                            ),
                            ('像新正方', '${_probeReport!.looksLikeZhengfang}'),
                            (
                              '统一认证',
                              _probeReport!.requiresCas
                                  ? '是 (${_probeReport!.casLoginUrl ?? ''})'
                                  : '否',
                            ),
                            ('需要验证码', '${_probeReport!.captchaRequired}'),
                            ('RSA 加密', '${_probeReport!.passwordEncryption}'),
                          ],
                        ),
                        if (_probeReport!.notes.isNotEmpty)
                          Text(
                            _probeReport!.notes.join('\n'),
                            style: const TextStyle(
                              fontSize: 11,
                              fontFamily: 'monospace',
                            ),
                          ),
                      ],
                    ),
            ),
            _SectionCard(
              title: '快捷调试工具箱',
              child: SelectionContainer.disabled(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: <Widget>[
                        TactileActionButton(
                          variant: TactileActionVariant.tonal,
                          icon: const Icon(Icons.sync_rounded, size: 16),
                          label: const Text('静默双线同步'),
                          onPressed: () => _runDebugAction(
                            context,
                            model: model,
                            category: DiagnosticCategory.schedule,
                            event: 'debug_sync_silently',
                            action: model.syncSilently,
                            successMessage: '已触发静默双线同步',
                            onResample: widget.onResample,
                          ),
                        ),
                        TactileActionButton(
                          variant: TactileActionVariant.tonal,
                          icon: const Icon(
                            Icons.verified_user_outlined,
                            size: 16,
                          ),
                          label: Text(_checkingSession ? '校验中...' : '校验会话身份'),
                          onPressed: _checkingSession ? null : _runCheckSession,
                        ),
                        if (session.breakerOpen)
                          TactileActionButton(
                            variant: TactileActionVariant.tonal,
                            icon: const Icon(Icons.lock_open_rounded, size: 16),
                            label: const Text('解除熔断'),
                            onPressed: _resetBreaker,
                          ),
                        TactileActionButton(
                          variant: TactileActionVariant.tonal,
                          icon: const Icon(
                            Icons.cleaning_services_rounded,
                            size: 16,
                          ),
                          label: const Text('清除学业数据'),
                          onPressed: () => _runDebugAction(
                            context,
                            model: model,
                            category: DiagnosticCategory.academic,
                            event: 'debug_clear_academic',
                            action: model.academic.clearDataForDebug,
                            successMessage: '已清除学业缓存与内存数据，更新学业数据可查看通知',
                          ),
                        ),
                        TactileActionButton(
                          variant: TactileActionVariant.outlined,
                          icon: const Icon(Icons.cookie_outlined, size: 16),
                          label: const Text('清除 Cookie 测重登'),
                          onPressed: () => _runDebugAction(
                            context,
                            model: model,
                            category: DiagnosticCategory.auth,
                            event: 'debug_clear_cookies',
                            action: session.clearCookiesForDebug,
                            successMessage: '已清除会话 Cookie',
                            onResample: widget.onResample,
                            confirm: (
                              '清除会话 Cookie？',
                              '仅清空内存与磁盘 Cookie（保留已存账密），之后刷新课表可实测自动重登链路。',
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (_sessionCheckResult != null) ...<Widget>[
                      const SizedBox(height: 8),
                      Text(
                        '最近会话校验: ${_sessionCheckResult!.status.name}'
                        ' (${_sessionCheckResult!.studentId} ${_sessionCheckResult!.studentName})',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

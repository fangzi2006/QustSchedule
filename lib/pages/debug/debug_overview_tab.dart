part of '../debug_page.dart';

class _OverviewTab extends StatefulWidget {
  const _OverviewTab({
    required this.model,
    required this.reminders,
    required this.desktopWidgets,
    required this.healthChecks,
    required this.storageReport,
    required this.onResample,
  });

  final AppModel model;
  final ReminderService? reminders;
  final DesktopWidgetService? desktopWidgets;
  final List<HealthCheckItem> healthChecks;
  final StorageInspectionReport? storageReport;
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
    try {
      final report = await widget.model.session.probeSchool();
      if (!mounted) return;
      setState(() => _probeReport = report);
    } catch (e) {
      if (!mounted) return;
      setState(() => _probeError = '$e');
    } finally {
      if (mounted) setState(() => _probing = false);
    }
  }

  Future<void> _runCheckSession() async {
    if (_checkingSession) return;
    setState(() => _checkingSession = true);
    try {
      final state = await widget.model.session.checkSessionForDebug();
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
      if (!mounted) return;
      showAppSnackBar(
        context,
        message: '会话校验失败: $e',
        type: AppSnackBarType.error,
      );
    } finally {
      if (mounted) setState(() => _checkingSession = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final model = widget.model;
    final session = model.session;
    final colors = AppColors.of(context);
    final scheme = Theme.of(context).colorScheme;
    final mq = MediaQuery.of(context);
    final lastFetched = model.scheduleState.lastFetchedAt;
    final cookieMeta = session.cookieMeta;

    final envRows = <(String, String)>[
      ('应用版本', 'v$appVersionFull'),
      (
        '运行平台',
        '${Theme.of(context).platform.name} · ${mq.size.width.round()}×${mq.size.height.round()} @${mq.devicePixelRatio.toStringAsFixed(1)}x',
      ),
      ('教务地址', model.schoolBaseUrl),
      ('状态', model.status.name),
      ('错误码', model.errorCode.isEmpty ? '-' : model.errorCode),
      ('提示', model.message.isEmpty ? '-' : model.message),
      ('学号', model.studentId.isEmpty ? '-' : model.studentId),
      ('姓名', model.studentName.isEmpty ? '-' : model.studentName),
      (
        '会话计数',
        'authEpoch=${model.authEpochForDebug} · sessionVer=${session.sessionVersion} · relogin=${session.reloginEpoch}',
      ),
      (
        '熔断器',
        session.breakerOpen
            ? '已熔断 (10m失败 ${session.autoLoginFailures.length} 次)'
            : '正常 (10m失败 ${session.autoLoginFailures.length} 次)',
      ),
      ('当前学期', model.termId.isEmpty ? '-' : model.termId),
      ('学期总数', model.terms == null ? '未加载' : '${model.terms!.items.length}'),
      (
        '课程条数',
        model.schedule == null ? '未加载' : '${model.schedule!.entries.length}',
      ),
      (
        '周次',
        '第 ${model.week}/${model.maxWeek} 周（今日第 ${model.currentWeekOfToday} 周 · 本周 ${model.weekEntryCount} 条）',
      ),
      (
        '第 1 周周一',
        model.termStart == null
            ? '未定位'
            : '${formatIsoDate(model.termStart!)} (${model.prefs.raw.hasSavedTermStart(model.termId) ? '已校准' : '估算'})',
      ),
      (
        '上次同步',
        lastFetched == null
            ? '未知 / 未同步'
            : _formatShortTime(lastFetched.millisecondsSinceEpoch),
      ),
      (
        'Cookie 名',
        model.cookieNames.isEmpty ? '无' : model.cookieNames.join(', '),
      ),
      (
        '请求 / 事件',
        'HTTP ${model.requestLog.length} 条 · 事件 ${model.diagnostics.events.length} 条 (上次 ${model.diagnostics.previousSessionEvents.length})',
      ),
    ];

    return SelectionArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: <Widget>[
          _SectionCard(
            title: '自动健康体检',
            trailing: TactileIconButton(
              icon: const Icon(Icons.refresh_rounded),
              size: 30,
              iconSize: 18,
              surfaceStyle: TactileSurfaceStyle.tinted,
              tooltip: '重新体检',
              onPressed: () => unawaited(widget.onResample()),
            ),
            child: Column(
              children: <Widget>[
                for (final item in widget.healthChecks)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Icon(
                          switch (item.status) {
                            HealthStatus.ok => Icons.check_circle_rounded,
                            HealthStatus.warn => Icons.warning_amber_rounded,
                            HealthStatus.fail => Icons.error_rounded,
                          },
                          size: 17,
                          color: switch (item.status) {
                            HealthStatus.ok => colors.success,
                            HealthStatus.warn => colors.warning,
                            HealthStatus.fail => scheme.error,
                          },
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
          if (cookieMeta.isNotEmpty)
            _SectionCard(
              title: 'Cookie 元数据（不含值）',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  for (final c in cookieMeta)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(
                        '${c.name}  ·  ${c.domain}${c.path}  ·  '
                        '${c.httpOnly ? 'HttpOnly ' : ''}'
                        '${c.secure ? 'Secure ' : ''}'
                        '${c.expiresAt == null ? '会话Cookie' : '过期=${_formatShortTime(c.expiresAt!)}'}',
                        style: const TextStyle(
                          fontSize: 11,
                          fontFamily: 'monospace',
                        ),
                      ),
                    ),
                ],
              ),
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
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                if (_probeError != null)
                  Text(
                    '探测失败: $_probeError',
                    style: TextStyle(fontSize: 12, color: scheme.error),
                  )
                else if (_probeReport == null)
                  Text(
                    '检测目标地址可达性、是否新正方、是否走 CAS 统一认证、是否需要验证码与 RSA 加密。',
                    style: Theme.of(context).textTheme.bodySmall,
                  )
                else ...<Widget>[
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
                        onPressed: () async {
                          await model.syncSilently();
                          if (context.mounted) {
                            showAppSnackBar(
                              context,
                              message: '已触发静默双线同步',
                              type: AppSnackBarType.success,
                            );
                          }
                        },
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
                          onPressed: () {
                            session.resetBreakerForDebug();
                            unawaited(widget.onResample());
                            showAppSnackBar(
                              context,
                              message: '已解除自动登录熔断',
                              type: AppSnackBarType.success,
                            );
                          },
                        ),
                      TactileActionButton(
                        variant: TactileActionVariant.tonal,
                        icon: const Icon(
                          Icons.cleaning_services_rounded,
                          size: 16,
                        ),
                        label: const Text('清除学业数据'),
                        onPressed: () async {
                          await model.clearAcademicDataForDebug();
                          if (context.mounted) {
                            showAppSnackBar(
                              context,
                              message: '已清除学业缓存与内存数据，更新学业数据可查看通知',
                              type: AppSnackBarType.success,
                            );
                          }
                        },
                      ),
                      TactileActionButton(
                        variant: TactileActionVariant.outlined,
                        icon: const Icon(Icons.delete_sweep_outlined, size: 16),
                        label: const Text('清除课表缓存'),
                        onPressed: () async {
                          final ok = await _confirmAction(
                            context,
                            title: '清除课表缓存？',
                            content: '仅删除磁盘课表缓存文件，下次启动将重新从教务拉取。',
                          );
                          if (!ok) return;
                          await model.scheduleState.clearCacheForDebug();
                          await widget.onResample();
                          if (context.mounted) {
                            showAppSnackBar(
                              context,
                              message: '已清除磁盘课表缓存',
                              type: AppSnackBarType.success,
                            );
                          }
                        },
                      ),
                      TactileActionButton(
                        variant: TactileActionVariant.outlined,
                        icon: const Icon(Icons.cookie_outlined, size: 16),
                        label: const Text('清除 Cookie 测重登'),
                        onPressed: () async {
                          final ok = await _confirmAction(
                            context,
                            title: '清除会话 Cookie？',
                            content: '仅清空内存与磁盘 Cookie（保留已存账密），之后刷新课表可实测自动重登链路。',
                          );
                          if (!ok) return;
                          await session.clearCookiesForDebug();
                          await widget.onResample();
                          if (context.mounted) {
                            showAppSnackBar(
                              context,
                              message: '已清除会话 Cookie',
                              type: AppSnackBarType.success,
                            );
                          }
                        },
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
    );
  }
}

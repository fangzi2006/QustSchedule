/// 状态弹窗：登录 / 取课表 / 重新登录 / 报错，统一从这里出。
///
/// 为什么不做整屏 loading：课表是常驻页面，切走再切回、后台刷新时都不该
/// 被一屏转圈打断。所以进度与错误都收进这个右上角的小卡片：
///  - 进行中：转圈 + 一句话（"正在登录…" / "正在获取课表…" / "正在重新登录…"）；
///  - 成功：打勾，1~2 秒后自动消失；
///  - 失败：红框 + 动作按钮（重试 / 重新登录 / 调试 / 关闭），需用户处理后才消失；
///    没有课表时不提供"重试"——那会去查课表而不是重新登录。
library;

import 'package:flutter/material.dart';

import '../src/app_model.dart';
import '../theme/app_theme.dart';
import 'tactile_button.dart';

class StatusPopup extends StatelessWidget {
  const StatusPopup({
    super.key,
    required this.model,
    this.scope = HintScope.global,
    this.onOpenDebug,
    this.onNavigateToAcademic,
  });

  final AppModel model;
  final HintScope scope;
  final VoidCallback? onOpenDebug;
  final VoidCallback? onNavigateToAcademic;

  @override
  Widget build(BuildContext context) {
    final data = _resolve();
    return RepaintBoundary(
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 200),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        layoutBuilder: (currentChild, previousChildren) {
          return Stack(
            alignment: Alignment.topRight,
            children: <Widget>[...previousChildren, ?currentChild],
          );
        },
        transitionBuilder: (child, animation) => FadeTransition(
          opacity: animation,
          child: SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(0, -0.10),
              end: Offset.zero,
            ).animate(animation),
            child: child,
          ),
        ),
        child: data == null
            ? const SizedBox.shrink(key: ValueKey<String>('status-none'))
            : _Bubble(
                key: ValueKey<String>(
                  'status-${scope.name}-${data.text}-'
                  '${data.details.join('|')}-${data.error}',
                ),
                data: data,
                canRetry: scope == HintScope.academic
                    ? true
                    : model.canRetryError,
                onDismiss: () {
                  switch (scope) {
                    case HintScope.global:
                      if (model.status == AppStatus.failed) {
                        model.dismissError();
                      } else if (model.hints.systemGlobalHint.isNotEmpty) {
                        model.hints.clearGlobalHint();
                      } else if (model.hints.academicUpdateHint.isNotEmpty) {
                        model.hints.clearAcademicUpdateHint();
                        onNavigateToAcademic?.call();
                      }
                      break;
                    case HintScope.schedule:
                      model.hints.clearScheduleHint();
                      break;
                    case HintScope.academic:
                      model.hints.clearAcademicHint();
                      break;
                  }
                },
                onRetry: () {
                  if (scope == HintScope.academic) {
                    if (model.academic.academicNeedsRelogin) {
                      model.hints.clearAcademicHint();
                      model.retryAfterSessionLoss();
                    } else {
                      model.academic.refreshAcademicData();
                    }
                  } else {
                    model.retry();
                  }
                },
                retryLabel:
                    (scope == HintScope.academic
                        ? model.academic.academicNeedsRelogin
                        : model.needsReloginError)
                    ? '重新登录'
                    : '重试',
                onOpenDebug: onOpenDebug,
              ),
      ),
    );
  }

  /// 依据作用域解析当前弹窗数据：
  /// - 全局作用域 (global)：处理应用级状态（failed、signingIn、loading、booting、globalHint）；
  /// - 课表作用域 (schedule)：附着课表页。若全局正在忙碌或报错则退避隐藏，否则显示 scheduleHint；
  /// - 学业作用域 (academic)：附着学业页。若全局正在忙碌或报错则退避隐藏，否则显示 academicHint。
  _PopupData? _resolve() {
    switch (scope) {
      case HintScope.global:
        if (model.status == AppStatus.failed) {
          return _PopupData(
            text: model.message.isEmpty ? '加载失败' : model.message,
            error: true,
            showActions: true,
          );
        }
        // 登录页与验证码页自己就是"当前任务"，弹窗只会挡住表单。
        // 而且这几页的状态切换很频繁，残留的 hint 容易变成一个永远转的圈。
        if (model.status == AppStatus.needLogin ||
            model.status == AppStatus.needCaptcha) {
          return null;
        }
        if (model.status == AppStatus.signingIn) {
          return const _PopupData(text: '登录中...', busy: true);
        }
        if (model.hints.systemGlobalHint.isNotEmpty) {
          final error = model.hints.systemGlobalHintIsError;
          return _PopupData(
            text: model.hints.systemGlobalHint,
            details: model.hints.systemGlobalHintDetails,
            busy: !error,
            error: error,
          );
        }
        if (model.status == AppStatus.loading) {
          // 有具体文案就用它（例如"正在切换到「青岛科技大学」..."），没写才退回通用文案。
          return _PopupData(
            text: model.message.isEmpty ? '获取中...' : model.message,
            busy: true,
          );
        }
        if (model.status == AppStatus.booting) {
          return const _PopupData(text: '连接中...', busy: true);
        }
        if (model.hints.academicUpdateHint.isNotEmpty) {
          return _PopupData(
            text: model.hints.academicUpdateHint,
            details: model.hints.academicUpdateHintDetails,
          );
        }
        return null;

      case HintScope.schedule:
        // 全局弹窗优先：若当前有全局忙碌或错误状态，局部气泡退避隐藏，避免右上角叠字冲突
        if (model.isGlobalPopupActive) {
          return null;
        }
        if (model.hints.scheduleHint.isNotEmpty) {
          final error = model.hints.scheduleHintIsError;
          return _PopupData(
            text: model.hints.scheduleHint,
            details: model.hints.scheduleHintDetails,
            busy: model.scheduleState.refreshing && !error,
            error: error,
          );
        }
        return null;

      case HintScope.academic:
        // 全局弹窗优先：若当前有全局忙碌或错误状态，局部气泡退避隐藏，避免右上角叠字冲突
        if (model.isGlobalPopupActive) {
          return null;
        }
        if (model.hints.academicHint.isNotEmpty) {
          final error = model.hints.academicHintIsError;
          return _PopupData(
            text: model.hints.academicHint,
            details: model.hints.academicHintDetails,
            busy: model.academic.academicLoading && !error,
            error: error,
            showActions: error && model.academic.academicNeedsRelogin,
          );
        }
        return null;
    }
  }
}

class _PopupData {
  const _PopupData({
    required this.text,
    this.details = const <String>[],
    this.busy = false,
    this.error = false,
    this.showActions = false,
  });

  final String text;
  final List<String> details;
  final bool busy;
  final bool error;
  final bool showActions;
}

class _Bubble extends StatelessWidget {
  const _Bubble({
    super.key,
    required this.data,
    required this.canRetry,
    required this.onDismiss,
    required this.onRetry,
    required this.retryLabel,
    this.onOpenDebug,
  });

  final _PopupData data;
  final bool canRetry;
  final VoidCallback onDismiss;
  final VoidCallback onRetry;
  final String retryLabel;
  final VoidCallback? onOpenDebug;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final colors = AppColors.of(context);
    final error = data.error;
    final hasDetails = data.details.isNotEmpty;
    final accent = error ? scheme.error : colors.success;

    return Container(
      constraints: BoxConstraints(
        minWidth: 0,
        maxWidth: hasDetails ? 240 : 200,
      ),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: error
              ? scheme.error.withValues(alpha: 0.40)
              : scheme.outlineVariant.withValues(alpha: 0.80),
        ),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: Colors.black.withValues(
              alpha: scheme.brightness == Brightness.dark ? 0.34 : 0.11,
            ),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          InkWell(
            borderRadius: BorderRadius.circular(18),
            onTap: data.showActions ? null : onDismiss,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 9, 10, 9),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Padding(
                    padding: EdgeInsets.only(top: hasDetails ? 1 : 0),
                    child: data.busy
                        ? const SizedBox(
                            width: 13,
                            height: 13,
                            child: CircularProgressIndicator(strokeWidth: 1.7),
                          )
                        : Icon(
                            error
                                ? Icons.error_outline_rounded
                                : Icons.check_circle_outline_rounded,
                            size: 15,
                            color: accent,
                          ),
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: hasDetails
                        ? Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                data.text,
                                softWrap: true,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  height: 1.35,
                                  color: error
                                      ? scheme.error
                                      : scheme.onSurface,
                                ),
                              ),
                              const SizedBox(height: 3),
                              for (var i = 0; i < data.details.length; i++)
                                Padding(
                                  padding: EdgeInsets.only(top: i == 0 ? 0 : 2),
                                  child: Text(
                                    data.details[i],
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 11,
                                      height: 1.35,
                                      color: error
                                          ? scheme.error.withValues(alpha: 0.85)
                                          : scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                            ],
                          )
                        : Text(
                            data.text,
                            softWrap: true,
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.35,
                              color: error ? scheme.error : scheme.onSurface,
                            ),
                          ),
                  ),
                ],
              ),
            ),
          ),
          if (data.showActions)
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.end,
                children: <Widget>[
                  if (onOpenDebug != null)
                    _TinyAction(label: '调试', onTap: onOpenDebug!),
                  _TinyAction(label: '关闭', onTap: onDismiss),
                  if (canRetry) ...<Widget>[
                    const SizedBox(width: 4),
                    TactileActionButton(
                      variant: TactileActionVariant.filled,
                      onPressed: onRetry,
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      minimumSize: const Size(0, 30),
                      textStyle: const TextStyle(fontSize: 12),
                      label: Text(retryLabel),
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _TinyAction extends StatelessWidget {
  const _TinyAction({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return TactileActionButton(
      variant: TactileActionVariant.text,
      onPressed: onTap,
      visualDensity: VisualDensity.compact,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      minimumSize: const Size(0, 30),
      textStyle: const TextStyle(fontSize: 12),
      label: Text(label),
    );
  }
}

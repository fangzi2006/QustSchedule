/// 课表页：周视图。
///
/// 结构：
///   AppBar（周次条 + 刷新 + 菜单）
///   ├─ 周次条：← 第 N 周 / 共 M 周 → + 该周日期范围（回本周由右下角"今"按钮负责）
///   ├─ PageView：每页一周，左右滑切换
///   │    ├─ 表头（周几 + 日期，今天高亮；有课程冲突的那天黄底）
///   │    ├─ 网格：左侧时间轴（等高格子）+ 7 天 × N 节，课程块绝对定位
///   │    └─ 备注区：实践课程 / 其他课程，跟着网格一起滚
///   └─ 右下角"今"：看非本周时浮出，点一下回本周
///
/// 加载/刷新/报错都不在页面里画：进度与错误统一由外壳的状态弹窗负责。
///
/// 时间轴的"格"是等高的：一节课一行，左侧标开始时间与节次号。
/// 之所以不做"按真实分钟数拉伸"，是因为跨节课会被课间切断成碎块，
/// 且换作息表时全表高度跳变。
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';
import 'package:zf_academic/zf_academic.dart';

import '../src/app_model.dart';
import '../src/preferences_repository.dart' show minCellHeight;
import '../src/schedule_engine/projection_engine.dart';
import '../src/term_calendar.dart';
import '../src/updater/update_flow_controller.dart';
import '../theme/app_theme.dart';
import '../widgets/app_bottom_sheet.dart';
import '../widgets/app_menu.dart';
import '../widgets/calibrate_sheet.dart';
import '../widgets/course_detail_sheet.dart';
import '../widgets/course_editor_sheet.dart';
import '../widgets/course_tile.dart';
import '../widgets/floating_dock.dart';
import '../widgets/overlap_and_conflict_sheets.dart';
import '../widgets/status_popup.dart';
import '../widgets/tactile_button.dart';
import '../widgets/week_pager.dart';
import 'appearance_sheet.dart';
import 'reschedule_page.dart';
import 'school_address_page.dart';
import 'timetable_list_page.dart';
import 'update_dialog.dart';

class SchedulePage extends StatefulWidget {
  const SchedulePage({super.key, required this.model});

  final AppModel model;

  @override
  State<SchedulePage> createState() => _SchedulePageState();
}

class _SchedulePageState extends State<SchedulePage> {
  AppModel get model => widget.model;

  /// 顶栏"第 N 周"此刻该显示哪一周 —— **只负责显示**。
  ///
  /// 为什么不直接读 `model.scheduleState.week`：`week` 是"落定"的结果，而滑动时画面翻过
  /// 半页就已经换了一周。翻到一半就 `goToWeek()`，整个课表页（已建页面的网格
  /// 布局、AppBar、右下角按钮）都要在同一帧里重建一遍 —— 实测这正是快速连滑
  /// 时最大的一次掉帧（同一帧正常 3~5ms，带上整页重建是 100ms 量级）。
  ///
  /// 所以拆成两件事：
  ///  - 显示：跟着手势走的轻量值，只在**跨过一页**那一刻变一次，
  ///    只重建顶栏与右下角按钮这两个小部件；
  ///  - 状态：`model.scheduleState.week` 留到停稳后再写（见 `_WeekPagerState._settleToPage`）。
  final ValueNotifier<int> _shownWeek = ValueNotifier<int>(1);

  /// 当前可见课表网格实际使用的单节行高（自动铺满模式下为动态计算值）。
  late final ValueNotifier<double> _effectiveCellHeight = ValueNotifier<double>(
    widget.model.prefs.cellHeight,
  );

  /// 外观面板滑块是否处于连续拖动中（拖动期仅重排可见周并暂缓离屏邻周与预热）。
  final ValueNotifier<bool> _appearanceDragging = ValueNotifier<bool>(false);

  bool _effectiveHeightUpdateScheduled = false;
  double? _pendingEffectiveCellHeight;
  late Listenable _titleListenable;
  late Listenable _refreshListenable;
  late Listenable _bodyListenable;
  late Listenable _popupListenable;

  void _initListenables() {
    _titleListenable = Listenable.merge(<Listenable>[
      model.scheduleState,
      model.routeNotifier,
      model.academic.currentTermExamsNotifier,
    ]);
    _refreshListenable = Listenable.merge(<Listenable>[
      model.routeNotifier,
      model.scheduleState.refreshingNotifier,
    ]);
    _bodyListenable = Listenable.merge(<Listenable>[
      model.routeNotifier,
      model.scheduleState,
      model.prefs.prefsNotifier,
      model.academic.currentTermExamsNotifier,
    ]);
    _popupListenable = Listenable.merge(<Listenable>[
      model.hints,
      model.routeNotifier,
      model.scheduleState.refreshingNotifier,
    ]);
  }

  void _reportEffectiveCellHeight(double height) {
    if ((_effectiveCellHeight.value - height).abs() < 0.05) return;
    _pendingEffectiveCellHeight = height;
    if (_effectiveHeightUpdateScheduled) return;
    _effectiveHeightUpdateScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _effectiveHeightUpdateScheduled = false;
      final next = _pendingEffectiveCellHeight;
      _pendingEffectiveCellHeight = null;
      if (!mounted || next == null) return;
      if ((_effectiveCellHeight.value - next).abs() >= 0.05) {
        _effectiveCellHeight.value = next;
      }
    });
  }

  @override
  void initState() {
    super.initState();
    _initListenables();
    _shownWeek.value = model.scheduleState.week;
    // 只听周次通知：换周不该让整张课表重建（内容没变）。
    model.scheduleState.weekNotifier.addListener(_syncShownWeek);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      widget.model.checkAutoUpdate(
        onHasUpdate: (_) {
          if (!mounted) return;
          showUpdateDialog(context, controller: widget.model.updateFlow);
        },
      );
    });
  }

  @override
  void didUpdateWidget(covariant SchedulePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.model != widget.model) {
      oldWidget.model.scheduleState.weekNotifier.removeListener(_syncShownWeek);
      _initListenables();
      _shownWeek.value = model.scheduleState.week;
      model.scheduleState.weekNotifier.addListener(_syncShownWeek);
    }
  }

  @override
  void dispose() {
    widget.model.updateFlow.cancelAutoUpdate();
    model.scheduleState.weekNotifier.removeListener(_syncShownWeek);
    _shownWeek.dispose();
    _effectiveCellHeight.dispose();
    _appearanceDragging.dispose();
    super.dispose();
  }

  /// 外部改了周次（刷新 / 校准 / 回到前台 / 点箭头 / 选周）→ 顶栏跟上。
  /// 手势期间的跨页由 pager 直接写 `_shownWeek`，不走这里。
  void _syncShownWeek() {
    if (_shownWeek.value != model.scheduleState.week) {
      _shownWeek.value = model.scheduleState.week;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      // 这一行不写"某某的课表"：AppBar 左边留给周次选择，右边是刷新与更多。
      // 之前是"标题一行 + 周次条一行"，两行占了近百像素，格子反而更挤。
      appBar: TactileAppBar(
        titleSpacing: 4,
        title: ListenableBuilder(
          listenable: _titleListenable,
          builder: (BuildContext context, _) =>
              model.scheduleState.schedule == null
              ? const SizedBox.shrink()
              : _WeekBar(model: model, week: _shownWeek),
        ),
        actions: <Widget>[
          _UpdateStatusButton(model: model),
          ListenableBuilder(
            listenable: _refreshListenable,
            builder: (BuildContext context, _) {
              final canRefresh =
                  model.status == AppStatus.ready &&
                  !model.scheduleState.refreshing;
              return Padding(
                padding: const EdgeInsets.only(right: 6),
                child: TactileIconButton(
                  icon: const Icon(Icons.refresh_rounded),
                  tooltip: '刷新课表',
                  onPressed: canRefresh ? model.refresh : null,
                ),
              );
            },
          ),
          Padding(
            padding: const EdgeInsets.only(right: 10),
            child: _MoreMenu(
              model: model,
              effectiveCellHeight: _effectiveCellHeight,
              appearanceDragging: _appearanceDragging,
            ),
          ),
        ],
      ),
      // 备注不固定在这里：它跟着周网格一起滚（放在 _WeekView 的滚动内容底部）。
      body: Stack(
        children: <Widget>[
          Positioned.fill(
            child: ListenableBuilder(
              listenable: _bodyListenable,
              builder: (BuildContext context, _) => _body(context),
            ),
          ),
          // "今"：只在看非本周时浮出来（替代原来占位置的"回到本周"按钮）。
          _TodayFab(model: model, week: _shownWeek),
          // 课表专属提示气泡：附着于课表页，随横向平移手势一同滑入/滑出。
          Positioned(
            top: 6,
            right: 10,
            child: ListenableBuilder(
              listenable: _popupListenable,
              builder: (BuildContext context, _) =>
                  StatusPopup(model: model, scope: HintScope.schedule),
            ),
          ),
        ],
      ),
    );
  }

  /// 加载中不再整屏转圈：网格照常铺开，进度与错误由外壳的状态弹窗负责。
  Widget _body(BuildContext context) {
    switch (model.status) {
      case AppStatus.needLogin:
      case AppStatus.needCaptcha:
        return const SizedBox.shrink();
      case AppStatus.booting:
      case AppStatus.loading:
      case AppStatus.signingIn:
      case AppStatus.failed:
      case AppStatus.ready:
        return _WeekPager(
          // 换学期 / 节数变化时整体重建：PageController 的 initialPage
          // 只在创建时有效，重建比手动纠正页码可靠。
          key: ValueKey<String>(
            '${model.scheduleState.termId}:${model.scheduleState.maxWeek}',
          ),
          model: model,
          shownWeek: _shownWeek,
          appearanceDragging: _appearanceDragging,
          onEffectiveCellHeightChanged: _reportEffectiveCellHeight,
        );
    }
  }
}

/// 右下角"今"按钮：看非本周时出现，点一下回到今天所在周。
///
/// 跟着 [week]（当前显示的那一周）走而不是 `model.scheduleState.week`：滑动跨过一页它就该
/// 跟着浮出/收起，不必等停稳后整页重建。
class _TodayFab extends StatelessWidget {
  const _TodayFab({required this.model, required this.week});

  final AppModel model;
  final ValueListenable<int> week;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[
        week,
        model.routeNotifier,
        model.scheduleState,
      ]),
      builder: (BuildContext context, _) => _build(context, week.value),
    );
  }

  Widget _build(BuildContext context, int shown) {
    final show =
        model.status == AppStatus.ready &&
        shown != model.scheduleState.currentWeekOfToday;
    final scheme = Theme.of(context).colorScheme;
    return Positioned(
      right: 16,
      bottom: FloatingDock.contentInset(context),
      child: IgnorePointer(
        ignoring: !show,
        child: AnimatedScale(
          scale: show ? 1 : 0.55,
          duration: const Duration(milliseconds: 190),
          curve: Curves.easeOutBack,
          child: AnimatedOpacity(
            key: const ValueKey<String>('today-fab'),
            opacity: show ? 1 : 0,
            duration: const Duration(milliseconds: 150),
            child: TactileSurfaceButton(
              minSize: const Size(46, 46),
              borderRadius: BorderRadius.circular(23),
              filled: false,
              tooltip: '回到本周',
              enabled: show,
              onTap: model.scheduleState.goToThisWeek,
              child: Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  color: scheme.primary,
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(
                      color: scheme.primary.withValues(alpha: 0.26),
                      blurRadius: 14,
                      offset: const Offset(0, 5),
                    ),
                  ],
                ),
                alignment: Alignment.center,
                child: Text(
                  '今',
                  style: TextStyle(
                    color: scheme.onPrimary,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 课表页顶栏更新入口图标：检测到新版本或后台下载/待安装时显示，点击恢复弹窗。
class _UpdateStatusButton extends StatelessWidget {
  const _UpdateStatusButton({required this.model});

  final AppModel model;

  @override
  Widget build(BuildContext context) {
    final flow = model.updateFlow;
    final scheme = Theme.of(context).colorScheme;

    return ListenableBuilder(
      listenable: flow,
      builder: (context, _) {
        if (!flow.hasUpdate) {
          return const SizedBox.shrink();
        }

        final version = flow.release?.version ?? '';
        final (Widget icon, String tooltip) = switch (flow.stage) {
          UpdateFlowStage.idle => (const SizedBox.shrink(), ''),
          UpdateFlowStage.available => (
            _BadgedActionIcon(
              icon: Icon(Icons.system_update_rounded, color: scheme.primary),
            ),
            version.isNotEmpty ? '发现新版本 v$version' : '发现新版本',
          ),
          UpdateFlowStage.downloading => (
            SizedBox(
              width: 22,
              height: 22,
              child: Stack(
                alignment: Alignment.center,
                children: <Widget>[
                  CircularProgressIndicator(
                    value: flow.progress?.progress,
                    strokeWidth: 2.2,
                  ),
                  Icon(
                    Icons.arrow_downward_rounded,
                    size: 12,
                    color: scheme.primary,
                  ),
                ],
              ),
            ),
            flow.progress == null
                ? '正在下载更新...'
                : '正在下载更新 ${flow.progress!.percentage}%',
          ),
          UpdateFlowStage.readyToInstall => (
            _BadgedActionIcon(
              icon: Icon(
                Icons.download_done_rounded,
                color: AppColors.of(context).success,
              ),
            ),
            '新版本已就绪，点击安装',
          ),
          UpdateFlowStage.error => (
            Icon(Icons.error_outline_rounded, color: scheme.error),
            '更新下载失败，点击查看',
          ),
        };

        return Padding(
          padding: const EdgeInsets.only(right: 6),
          child: TactileIconButton(
            buttonKey: const ValueKey<String>('schedule-update-button'),
            icon: icon,
            tooltip: tooltip,
            onPressed: () => showUpdateDialog(context, controller: flow),
          ),
        );
      },
    );
  }
}

/// 顶栏更新图标右上角统一红色角标（向外微移并用顶栏底色描边，避免压住图标）。
class _BadgedActionIcon extends StatelessWidget {
  const _BadgedActionIcon({required this.icon});

  final Icon icon;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ringColor =
        theme.appBarTheme.backgroundColor ?? theme.scaffoldBackgroundColor;
    return Stack(
      clipBehavior: Clip.none,
      children: <Widget>[
        icon,
        Positioned(
          top: -2,
          right: -3,
          child: Container(
            width: 9,
            height: 9,
            decoration: BoxDecoration(
              color: theme.colorScheme.error,
              shape: BoxShape.circle,
              border: Border.all(color: ringColor, width: 1.5),
            ),
          ),
        ),
      ],
    );
  }
}

/// 右上角三点菜单：校准周次 / 作息时间表 / 教务地址 / 外观。
///
/// 「调试信息」和「退出登录」不在这里——那两个是低频且危险的操作，
/// 统一收在设置页；这里放的是"看课表时顺手想改一下"的东西。
class _MoreMenu extends StatelessWidget {
  const _MoreMenu({
    required this.model,
    required this.effectiveCellHeight,
    required this.appearanceDragging,
  });

  final AppModel model;
  final ValueListenable<double> effectiveCellHeight;
  final ValueNotifier<bool> appearanceDragging;

  void _open(
    BuildContext pageContext,
    BuildContext anchorContext,
    int? dragPointer,
  ) {
    final conflictCount = model.scheduleOverlay.unresolvedConflictCount;
    final modCount = model.scheduleOverlay.overlay.totalModificationCount;
    final colors = AppColors.of(pageContext);
    showAppMenu<String>(
      context: anchorContext,
      anchorRadius: 18,
      dragPointer: dragPointer,
      concurrentCloseFor: const <String>{
        'calibrate',
        'appearance',
        'add_custom',
        'day_override',
        'sync_conflicts',
      },
      items: <AppMenuItem<String>>[
        const AppMenuItem<String>(
          value: 'calibrate',
          label: '校准当前周次',
          icon: Icons.event_repeat_rounded,
        ),
        const AppMenuItem<String>(
          value: 'timetables',
          label: '作息时间表',
          icon: Icons.schedule_rounded,
        ),
        const AppMenuItem<String>(
          value: 'school',
          label: '教务地址',
          icon: Icons.link_rounded,
        ),
        const AppMenuItem<String>.divider(),
        const AppMenuItem<String>(
          value: 'appearance',
          label: '外观',
          icon: Icons.palette_outlined,
        ),
        AppMenuItem<String>.submenu(
          label: '调课与日程',
          icon: Icons.swap_horiz_rounded,
          trailing: conflictCount > 0
              ? Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 1.5,
                  ),
                  decoration: BoxDecoration(
                    color: colors.warningStrong.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '$conflictCount',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: colors.warningStrong,
                    ),
                  ),
                )
              : null,
          children: <AppMenuItem<String>>[
            const AppMenuItem<String>(
              value: 'add_custom',
              label: '添加课程 / 日程',
              icon: Icons.add_circle_outline_rounded,
            ),
            const AppMenuItem<String>(
              value: 'day_override',
              label: '放假 / 整天调课',
              icon: Icons.event_busy_rounded,
            ),
            if (conflictCount > 0)
              AppMenuItem<String>(
                value: 'sync_conflicts',
                label: '处理同步冲突 ($conflictCount)',
                icon: Icons.sync_problem_rounded,
              ),
            AppMenuItem<String>(
              value: 'manage',
              label: modCount > 0 ? '管理全部修改 ($modCount)' : '管理全部修改',
              icon: Icons.tune_rounded,
            ),
          ],
        ),
      ],
      onSelected: (value) {
        if (!pageContext.mounted) return;
        switch (value) {
          case 'calibrate':
            showCalibrateSheet(pageContext, model);
          case 'timetables':
            Navigator.of(pageContext).push(
              MaterialPageRoute<void>(
                builder: (_) => TimetableListPage(model: model),
              ),
            );
          case 'school':
            Navigator.of(pageContext).push(
              MaterialPageRoute<void>(
                builder: (_) => SchoolAddressPage(model: model),
              ),
            );
          case 'appearance':
            showAppearanceSheet(
              pageContext,
              model,
              effectiveCellHeight: effectiveCellHeight,
              onDraggingChanged: (dragging) {
                if (!pageContext.mounted) return;
                if (appearanceDragging.value != dragging) {
                  appearanceDragging.value = dragging;
                }
              },
            );
          case 'add_custom':
            unawaited(showCustomCourseEditorSheet(pageContext, model: model));
          case 'day_override':
            unawaited(showDayOverrideEditorSheet(pageContext, model: model));
          case 'sync_conflicts':
            unawaited(showSyncConflictCenterSheet(pageContext, model: model));
          case 'manage':
            unawaited(
              Navigator.of(pageContext).push(
                MaterialPageRoute<void>(
                  builder: (_) => ReschedulePage(model: model),
                ),
              ),
            );
        }
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final colors = AppColors.of(context);
    return ListenableBuilder(
      listenable: model.scheduleOverlay,
      builder: (context, _) {
        final hasConflict = model.scheduleOverlay.unresolvedConflictCount > 0;
        return Stack(
          clipBehavior: Clip.none,
          children: <Widget>[
            TactileSurfaceButton(
              minSize: const Size(36, 36),
              borderRadius: BorderRadius.circular(18),
              tooltip: '更多',
              onMenuOpen: (anchorContext, dragPointer) =>
                  _open(context, anchorContext, dragPointer),
              child: SizedBox(
                width: 36,
                height: 36,
                child: Center(
                  child: Icon(
                    Icons.more_horiz_rounded,
                    size: 20,
                    color: scheme.onSurface,
                  ),
                ),
              ),
            ),
            if (hasConflict)
              Positioned(
                top: 4,
                right: 4,
                child: IgnorePointer(
                  child: Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: colors.warningStrong,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// 周次选择：「← 第 N 周 / 共 M 周 →」，中间那块点了从**下方**弹周次菜单。
///
/// 现在是 AppBar 的 title，和右边的刷新/更多挤在同一行：
/// 箭头贴着文字而不是撑到两边，手机上左右扫视距离短，两个换周操作落在同一视觉区域里。
class _WeekBar extends StatelessWidget {
  const _WeekBar({required this.model, required this.week});

  final AppModel model;

  /// 正在显示的那一周：跟着手势走，滑动跨页时只重建这一条。
  final ValueListenable<int> week;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: week,
      builder: (BuildContext context, int shown, _) =>
          _buildBar(context, shown),
    );
  }

  Widget _buildBar(BuildContext context, int shownWeek) {
    final theme = Theme.of(context);
    // 日期范围按"显示的那一周"算，而不是 model.scheduleState.week：滑动跨页时它要跟着变。
    final start = model.scheduleState.termStart;
    final range = start == null ? '' : weekRangeLabel(start, shownWeek);
    // 三个东西整体当成一块：[←][第 N 周][→]，靠左排。
    // 外面套 FittedBox：小屏 + 大字号（或等宽字体）下这块可能比标题栏还宽，
    // 整体缩一点总比溢出成黄黑条纹好；放得下时它就是 1:1，完全不动。
    return Align(
      alignment: Alignment.centerLeft,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerLeft,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            TactileIconButton(
              icon: const Icon(Icons.chevron_left_rounded),
              tooltip: '上一周',
              onPressed: shownWeek > 1
                  ? () => model.scheduleState.goToWeek(shownWeek - 1)
                  : null,
            ),
            const SizedBox(width: 4),
            TactileSurfaceButton(
              minSize: const Size(0, 36),
              borderRadius: BorderRadius.circular(18),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
              onMenuOpen: (anchorContext, dragPointer) => showWeekPicker(
                anchorContext,
                model,
                current: shownWeek,
                dragPointer: dragPointer,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        '第 $shownWeek 周',
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      Text(
                        ' / 共 ${model.scheduleState.maxWeek} 周',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.hintColor,
                        ),
                      ),
                      const SizedBox(width: 3),
                      Icon(
                        Icons.arrow_drop_down_rounded,
                        size: 18,
                        color: theme.hintColor,
                      ),
                    ],
                  ),
                  if (range.isNotEmpty)
                    Text(
                      range,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.hintColor,
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 4),
            TactileIconButton(
              icon: const Icon(Icons.chevron_right_rounded),
              tooltip: '下一周',
              onPressed: shownWeek < model.scheduleState.maxWeek
                  ? () => model.scheduleState.goToWeek(shownWeek + 1)
                  : null,
            ),
          ],
        ),
      ),
    );
  }
}

/// 每周一页。PageController 的生命周期交给这个 State：
/// 外层用 key 触发重建，重建时旧 State 先 dispose，controller 不会带着
/// 错误的 initialPage 继续用。
///
/// 翻页规则（实现在 [WeekPagerController]）：
///  - **一次滑动 = 一页**：松手时以"起手页"为锚，快速滑动固定翻到相邻一页。
///    框架默认按"当前位置 + 半页"取整，手把页面拖过一页就会跳过一页。
///  - **慢慢松开就近吸附**：拖过半页才翻，没到半页回原页。
///  - **按住不打断**：按下 / 抬起不改位置，只有真的拖起来才接管。
///  - **手势期间不写 model**：跨过一页只更新 [shownWeek]（只重建顶栏），
///    周次停稳后才写回 `model.scheduleState.week` —— 否则每翻一页都要整页重建一次。
class _WeekPager extends StatefulWidget {
  const _WeekPager({
    super.key,
    required this.model,
    required this.shownWeek,
    required this.appearanceDragging,
    required this.onEffectiveCellHeightChanged,
  });

  final AppModel model;

  /// 顶栏正在显示的那一周：跟着翻页走，不等到停稳。
  final ValueNotifier<int> shownWeek;

  /// 外观滑块拖动状态：拖动期间暂停邻周预热并推迟离屏缓存周外观同步。
  final ValueListenable<bool> appearanceDragging;

  /// 当前显示周实际生效的单节行高变化回调。
  final ValueChanged<double> onEffectiveCellHeightChanged;

  @override
  State<_WeekPager> createState() => _WeekPagerState();
}

/// 翻页动画时长。比原来（220ms）更利落，同时为 1~3 周与跨多周借位滑入提供统一节奏。
const Duration _flipDuration = Duration(milliseconds: 180);

class _WeekPagerState extends State<_WeekPager> {
  late final WeekPagerController _controller = WeekPagerController(
    initialPage: (widget.model.scheduleState.week - 1).clamp(
      0,
      widget.model.scheduleState.maxWeek - 1,
    ),
  );

  /// 正在程序化滚向的页；null = 没有程序动画在跑。
  ///
  /// 用途有二：
  ///  ① 连点箭头时，新目标会打断旧动画，但**同一目标**不再重复启动
  ///     （重复 `animateToPage` 会让动画从头再演一次，看着一卡一卡）；
  ///  ② 动画途中 `onPageChanged` 报的中间页不是用户意图，不能写进顶栏。
  int? _animatingTo;

  /// 正在把页码回写成周次：此时 model 的通知来自我们自己，不是"外部要换周"。
  bool _syncingFromPage = false;

  /// 手指正按着拖（含松手后的惯性直到完全停下）。
  bool _dragging = false;

  Timer? _prewarmDelayTimer;
  int _prewarmGen = 0;
  bool _prewarmInFlight = false;
  CourseBlockLayoutSnapshot? _layoutSnapshot;
  int? _lastPrewarmedWeek;
  int _lastPrewarmedMaxWeek = -1;
  int _lastPrewarmedRevision = -1;
  CourseBlockLayoutSnapshot? _lastPrewarmedSnapshot;
  bool _prewarmCompleted = false;
  bool _postFramePrewarmScheduled = false;

  /// 是否已开启相邻 1 周预缓存（首帧保持 false 避免冷启动同步建三周，
  /// 空闲预热完 ±1 周排版缓存后立即开启并常驻，消除后续翻周第 1 像素同步建周掉帧）。
  bool _neighborCacheEnabled = false;
  ValueListenable<TickerModeData>? _tickerModeNotifier;
  bool _tickersEnabled = true;

  AppModel get model => widget.model;

  @override
  void initState() {
    super.initState();
    // 外部改了周次（点箭头 / 选周 / 回到本周）→ 动画翻过去。
    // 订阅的是**周次通知源**而不是整个 model：内容变化与翻页无关，
    // 而周次变化也不该拖着整张课表重建。
    model.scheduleState.weekNotifier.addListener(_onWeekChanged);
    widget.shownWeek.addListener(_onShownWeekChanged);
    widget.appearanceDragging.addListener(_onAppearanceDraggingChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextTicker = TickerMode.getValuesNotifier(context);
    if (!identical(nextTicker, _tickerModeNotifier)) {
      _tickerModeNotifier?.removeListener(_onTickerModeChanged);
      _tickerModeNotifier = nextTicker;
      _tickerModeNotifier!.addListener(_onTickerModeChanged);
      _tickersEnabled = nextTicker.value.enabled;
      if (!_tickersEnabled) {
        _cancelNeighborPrewarm();
      }
    }
  }

  @override
  void didUpdateWidget(covariant _WeekPager oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.model != widget.model) {
      oldWidget.model.scheduleState.weekNotifier.removeListener(_onWeekChanged);
      widget.model.scheduleState.weekNotifier.addListener(_onWeekChanged);
    }
    if (oldWidget.shownWeek != widget.shownWeek) {
      oldWidget.shownWeek.removeListener(_onShownWeekChanged);
      widget.shownWeek.addListener(_onShownWeekChanged);
    }
    if (oldWidget.appearanceDragging != widget.appearanceDragging) {
      oldWidget.appearanceDragging.removeListener(_onAppearanceDraggingChanged);
      widget.appearanceDragging.addListener(_onAppearanceDraggingChanged);
    }
    _scheduleNeighborPrewarm();
  }

  @override
  void dispose() {
    _tickerModeNotifier?.removeListener(_onTickerModeChanged);
    _cancelNeighborPrewarm();
    widget.appearanceDragging.removeListener(_onAppearanceDraggingChanged);
    widget.shownWeek.removeListener(_onShownWeekChanged);
    model.scheduleState.weekNotifier.removeListener(_onWeekChanged);
    _controller.dispose();
    super.dispose();
  }

  void _onAppearanceDraggingChanged() {
    if (!mounted) return;
    if (widget.appearanceDragging.value) {
      _cancelNeighborPrewarm();
    } else {
      _scheduleNeighborPrewarm();
    }
  }

  void _onTickerModeChanged() {
    if (!mounted) return;
    final enabled = _tickerModeNotifier?.value.enabled ?? true;
    if (enabled == _tickersEnabled) return;
    _tickersEnabled = enabled;
    if (!enabled) {
      // 切去其他 Tab 或推入二级页时立即停止邻周预热，避免离屏后台拉帧。
      _cancelNeighborPrewarm();
    } else {
      _scheduleNeighborPrewarm();
    }
  }

  void _cancelNeighborPrewarm() {
    _prewarmGen++;
    _prewarmInFlight = false;
    _prewarmDelayTimer?.cancel();
    _prewarmDelayTimer = null;
  }

  void _onShownWeekChanged() {
    _scheduleNeighborPrewarm();
  }

  void _onLayoutSnapshot(CourseBlockLayoutSnapshot snapshot) {
    final snapshotChanged = _layoutSnapshot != snapshot;
    _layoutSnapshot = snapshot;
    if (widget.appearanceDragging.value) return;
    if (!snapshotChanged &&
        _lastPrewarmedRevision == model.scheduleState.dataRevision) {
      return;
    }
    if (_postFramePrewarmScheduled) return;
    _postFramePrewarmScheduled = true;
    // 推迟到布局阶段结束后的 post-frame 再入队邻近周分片预热，保持 LayoutBuilder 阶段纯净。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _postFramePrewarmScheduled = false;
      if (mounted) {
        _scheduleNeighborPrewarm();
      }
    });
  }

  void _enableNeighborCacheIfReady() {
    if (_neighborCacheEnabled ||
        !mounted ||
        !_tickersEnabled ||
        _dragging ||
        _animatingTo != null ||
        widget.appearanceDragging.value ||
        model.scheduleState.maxWeek <= 1) {
      return;
    }
    setState(() => _neighborCacheEnabled = true);
  }

  void _scheduleNeighborPrewarm() {
    if (!mounted ||
        !_tickersEnabled ||
        _dragging ||
        _animatingTo != null ||
        widget.appearanceDragging.value) {
      _cancelNeighborPrewarm();
      return;
    }
    final snapshot = _layoutSnapshot;
    if (snapshot == null || model.scheduleState.schedule == null) return;

    final currentWeek = widget.shownWeek.value;
    final maxWeek = model.scheduleState.maxWeek;
    final revision = model.scheduleState.dataRevision;
    final samePrewarmTarget =
        _lastPrewarmedWeek == currentWeek &&
        _lastPrewarmedMaxWeek == maxWeek &&
        _lastPrewarmedRevision == revision &&
        _lastPrewarmedSnapshot == snapshot;
    if (samePrewarmTarget && (_prewarmCompleted || _prewarmInFlight)) {
      if (_prewarmCompleted) _enableNeighborCacheIfReady();
      return;
    }

    _lastPrewarmedWeek = currentWeek;
    _lastPrewarmedMaxWeek = maxWeek;
    _lastPrewarmedRevision = revision;
    _lastPrewarmedSnapshot = snapshot;
    _prewarmCompleted = false;

    _cancelNeighborPrewarm();

    final neighborWeeks = <int>[];
    var immediateNeighborCount = 0;
    for (var delta = 1; delta <= 2; delta++) {
      if (currentWeek + delta <= maxWeek) {
        neighborWeeks.add(currentWeek + delta);
        if (delta == 1) immediateNeighborCount++;
      }
      if (currentWeek - delta >= 1) {
        neighborWeeks.add(currentWeek - delta);
        if (delta == 1) immediateNeighborCount++;
      }
    }
    if (neighborWeeks.isEmpty) {
      _prewarmCompleted = true;
      return;
    }

    const chunkSize = 3;
    var weekCursor = 0;
    var entryCursor = 0;
    List<_PrewarmBlockSpec>? currentWeekSpecs;
    final gen = _prewarmGen;
    _prewarmInFlight = true;

    void scheduleNextFrameSlice() {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            !_tickersEnabled ||
            gen != _prewarmGen ||
            _dragging ||
            _animatingTo != null ||
            widget.appearanceDragging.value ||
            model.scheduleState.schedule == null) {
          if (gen == _prewarmGen) {
            _prewarmInFlight = false;
          }
          return;
        }
        final stopwatch = Stopwatch()..start();
        while (weekCursor < neighborWeeks.length) {
          final targetWeek = neighborWeeks[weekCursor];
          currentWeekSpecs ??= _collectPrewarmSpecsForWeek(
            model.scheduleState.resolvedWeekFor(targetWeek),
            snapshot,
          );
          final specs = currentWeekSpecs!;
          if (entryCursor >= specs.length) {
            weekCursor++;
            entryCursor = 0;
            currentWeekSpecs = null;
            continue;
          }
          final end = (entryCursor + chunkSize < specs.length)
              ? entryCursor + chunkSize
              : specs.length;
          while (entryCursor < end) {
            final spec = specs[entryCursor++];
            CourseBlock.prewarmEntry(
              entry: spec.entry,
              slot: const (index: 0, total: 1),
              snapshot: snapshot,
              coveredTopInset: spec.coveredTopInset,
              coveredBottomInset: spec.coveredBottomInset,
              overrideHeight: spec.outerHeight,
              hasSyncConflict: spec.hasSyncConflict,
              isExam: spec.isExam,
              borderWidth: spec.borderWidth,
            );
          }
          if (stopwatch.elapsed >= const Duration(milliseconds: 2)) {
            break;
          }
        }
        if (weekCursor >= immediateNeighborCount) {
          _enableNeighborCacheIfReady();
        }
        if (weekCursor >= neighborWeeks.length) {
          _prewarmInFlight = false;
          if (mounted &&
              gen == _prewarmGen &&
              _lastPrewarmedWeek == currentWeek &&
              _lastPrewarmedMaxWeek == maxWeek &&
              _lastPrewarmedRevision == revision &&
              _lastPrewarmedSnapshot == snapshot) {
            _prewarmCompleted = true;
          }
          return;
        }
        scheduleNextFrameSlice();
      });
      // Timer 回调里可能处于无脏标记的静止状态，必须显式请求一帧，
      // 否则 postFrameCallback 会在屏幕完全静止时得不到调度。
      WidgetsBinding.instance.ensureVisualUpdate();
    }

    _prewarmDelayTimer = Timer(const Duration(milliseconds: 90), () {
      _prewarmDelayTimer = null;
      if (!mounted ||
          !_tickersEnabled ||
          gen != _prewarmGen ||
          _dragging ||
          _animatingTo != null ||
          widget.appearanceDragging.value ||
          model.scheduleState.schedule == null) {
        if (gen == _prewarmGen) {
          _prewarmInFlight = false;
        }
        return;
      }
      scheduleNextFrameSlice();
    });
  }

  /// 与 `_WeekView._buildClusterBlocks` 共用同一套排布计算，确保预热与真实渲染
  /// 的可见卡片集合、高度、遮挡内缩、描边宽度（含冲突 `1.6` / 考试 `1.2`）及 `isExam` 100% 一致。
  static List<_PrewarmBlockSpec> _collectPrewarmSpecsForWeek(
    ResolvedWeekView resolved,
    CourseBlockLayoutSnapshot snapshot,
  ) {
    final placements = _computeWeekBlockPlacements(
      resolved,
      rows: snapshot.rows,
      rowHeight: snapshot.rowHeight,
    );
    return <_PrewarmBlockSpec>[
      for (final p in placements)
        _PrewarmBlockSpec(
          entry: _asBlockEntry(p.item),
          outerHeight: p.outerHeight,
          coveredTopInset: p.tuckTop,
          coveredBottomInset: p.tuckBottom,
          hasSyncConflict: p.hasSyncConflict,
          isExam: p.item.isExam,
          borderWidth: CourseBlock.borderWidthFor(
            hasSyncConflict: p.hasSyncConflict,
            isExam: p.item.isExam,
          ),
        ),
    ];
  }

  /// 外部改了周次（点箭头 / 选周 / 回到本周 / 校准）→ 动画滚到对应页。
  ///
  /// 刻意不用"动画进行中"的布尔锁（连点两下会被吞掉），靠 [_animatingTo]
  /// 判断"是不是已经在去同一页的路上"：可打断、可续接，但不会重复启动。
  void _onWeekChanged() {
    // 这条通知是我们自己从页码回写的：没有新的翻页意图，别再反向驱动动画。
    if (_syncingFromPage) return;
    if (!mounted || !_controller.hasClients) return;

    final target = (model.scheduleState.week - 1).clamp(
      0,
      model.scheduleState.maxWeek - 1,
    );
    if (_animatingTo == target) return;

    final page = _controller.page;
    final settled = !_dragging && _animatingTo == null;
    // 已经停在那页上（位置比 round() 可信），不为半个像素再动一次。
    if (settled && page != null && (page - target).abs() < 0.02) {
      return;
    }

    _dragging = false;
    _animatingTo = target;
    _cancelNeighborPrewarm();

    final absDelta = page == null ? 0.0 : (target - page).abs();
    final animation = (absDelta > 3.0 && model.scheduleState.maxWeek > 1)
        // 跨 4 周及以上：与 1~3 周保持完全一致的 _flipDuration 与 Curves.easeOut 节奏，
        // 视觉上等长滑过 3 页（前 2 页滑出 → 无缝跳过中间页 → 滑入目标页）。
        ? _controller.animateToPageWithSkip(
            target,
            duration: _flipDuration,
            curve: Curves.easeOut,
          )
        : _controller.animateToPage(
            target,
            duration: _flipDuration,
            curve: Curves.easeOut,
          );

    animation.whenComplete(() {
      if (!mounted || _animatingTo != target) return;
      _animatingTo = null;
      // 动画被打断（拖拽接管）时，落点由手决定：以实际停下的页为准。
      _settleToPage();
      _scheduleNeighborPrewarm();
    });
  }

  /// 只处理翻页这一层的通知；`depth != 0` 是每页里那个竖向滚动（网格），
  /// 跟翻页无关，交给它自己。
  bool _onScrollNotification(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    if (notification is ScrollStartNotification) {
      _cancelNeighborPrewarm();
      if (notification.dragDetails != null) {
        _dragging = true;
        // 真拖拽接管：程序动画的目标作废，否则拖到一半会被"拉回"原目标。
        _animatingTo = null;
      }
    } else if (notification is ScrollEndNotification) {
      // 拖拽 + 惯性彻底停下（按住不会走到这里，因为 hold 已被忽略）。
      _dragging = false;
      _settleToPage();
      _scheduleNeighborPrewarm();
    }
    return false;
  }

  /// 页面翻过一半时触发（`PageView.onPageChanged` 的口径是 round(page)）。
  ///
  /// 这里**只更新顶栏**，不碰 model：跨页是滑动过程中最密集的时刻，
  /// 此时整页重建最容易掉帧。真正写回 `model.scheduleState.week` 的时机在 [_settleToPage]。
  void _onPageChanged(int index) {
    // 程序动画途中的中间页不代表用户意图：目标周早已写进顶栏了。
    if (_animatingTo != null) return;
    final week = index + 1;
    if (widget.shownWeek.value != week) widget.shownWeek.value = week;
  }

  /// 一切停下之后，以**实际页码**为准回写周次。
  ///
  /// 覆盖两种"手动手势压过程序意图"的结果：拖拽打断翻页动画、
  /// 惯性落在相邻页。不回写的话周次会停在旧值，画面却在另一页。
  void _settleToPage() {
    if (!mounted || _dragging || _animatingTo != null) return;
    final page = _controller.page;
    if (page == null) return;
    final week = page.round() + 1;
    if (widget.shownWeek.value != week) widget.shownWeek.value = week;
    if (week != model.scheduleState.week) _writeWeek(week);
  }

  /// 把页码写成周次；期间 model 的通知要认成"自己发的"，
  /// 否则 [_onModelChanged] 会为了跟上这次回写再启动一次动画，正好和手打架。
  void _writeWeek(int week) {
    _syncingFromPage = true;
    try {
      model.scheduleState.goToWeek(week);
    } finally {
      _syncingFromPage = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return NotificationListener<ScrollNotification>(
      onNotification: _onScrollNotification,
      child: PageView.builder(
        controller: _controller,
        // 起拖位移从"手指按下那一点"算起。框架默认（start）会丢掉起拖阈值
        // 那 ~18dp：慢慢拖时手已经走了一截页面才动，而且这段永远补不回来。
        dragStartBehavior: DragStartBehavior.down,
        // 相邻 1 周预缓存：首帧后启用，消除翻周第 1 像素同步建周掉帧。
        allowImplicitScrolling: _neighborCacheEnabled,
        itemCount: model.scheduleState.maxWeek,
        onPageChanged: _onPageChanged,
        itemBuilder: (context, index) {
          final week = index + 1;
          return RepaintBoundary(
            child: _WeekPageSlot(
              key: ValueKey<int>(week),
              model: model,
              week: week,
              shownWeek: widget.shownWeek,
              appearanceDragging: widget.appearanceDragging,
              onLayoutSnapshot: (snapshot) {
                if (week == widget.shownWeek.value || _layoutSnapshot == null) {
                  _onLayoutSnapshot(snapshot);
                }
              },
              onEffectiveCellHeightChanged: (height) {
                if (week == widget.shownWeek.value) {
                  widget.onEffectiveCellHeightChanged(height);
                }
              },
            ),
          );
        },
      ),
    );
  }
}

/// 单周页面槽位：局部订阅外观通道，在外观滑块连续拖动期间仅重排可见周，
/// 推迟 `cacheExtent` 内离屏邻周的外观更新至松手或切入时一次性对齐。
class _WeekPageSlot extends StatefulWidget {
  const _WeekPageSlot({
    super.key,
    required this.model,
    required this.week,
    required this.shownWeek,
    required this.appearanceDragging,
    required this.onLayoutSnapshot,
    required this.onEffectiveCellHeightChanged,
  });

  final AppModel model;
  final int week;
  final ValueListenable<int> shownWeek;
  final ValueListenable<bool> appearanceDragging;
  final ValueChanged<CourseBlockLayoutSnapshot> onLayoutSnapshot;
  final ValueChanged<double> onEffectiveCellHeightChanged;

  @override
  State<_WeekPageSlot> createState() => _WeekPageSlotState();
}

class _WeekPageSlotState extends State<_WeekPageSlot> {
  bool _deferredAppearanceSync = false;

  @override
  void initState() {
    super.initState();
    widget.model.prefs.appearanceNotifier.addListener(_onAppearanceChanged);
    widget.appearanceDragging.addListener(_onDraggingChanged);
    widget.shownWeek.addListener(_onShownWeekChanged);
  }

  @override
  void didUpdateWidget(covariant _WeekPageSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.model.prefs.appearanceNotifier !=
        widget.model.prefs.appearanceNotifier) {
      oldWidget.model.prefs.appearanceNotifier.removeListener(
        _onAppearanceChanged,
      );
      widget.model.prefs.appearanceNotifier.addListener(_onAppearanceChanged);
    }
    if (oldWidget.appearanceDragging != widget.appearanceDragging) {
      oldWidget.appearanceDragging.removeListener(_onDraggingChanged);
      widget.appearanceDragging.addListener(_onDraggingChanged);
    }
    if (oldWidget.shownWeek != widget.shownWeek) {
      oldWidget.shownWeek.removeListener(_onShownWeekChanged);
      widget.shownWeek.addListener(_onShownWeekChanged);
    }
    _deferredAppearanceSync = false;
  }

  @override
  void dispose() {
    widget.model.prefs.appearanceNotifier.removeListener(_onAppearanceChanged);
    widget.appearanceDragging.removeListener(_onDraggingChanged);
    widget.shownWeek.removeListener(_onShownWeekChanged);
    super.dispose();
  }

  void _onAppearanceChanged() {
    if (!mounted) return;
    if (widget.week == widget.shownWeek.value ||
        !widget.appearanceDragging.value) {
      _deferredAppearanceSync = false;
      setState(() {});
    } else {
      _deferredAppearanceSync = true;
    }
  }

  void _onDraggingChanged() {
    if (!mounted ||
        widget.appearanceDragging.value ||
        !_deferredAppearanceSync) {
      return;
    }
    _deferredAppearanceSync = false;
    setState(() {});
  }

  void _onShownWeekChanged() {
    if (!mounted ||
        widget.week != widget.shownWeek.value ||
        !_deferredAppearanceSync) {
      return;
    }
    _deferredAppearanceSync = false;
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return _WeekView(
      model: widget.model,
      week: widget.week,
      onLayoutSnapshot: widget.onLayoutSnapshot,
      onEffectiveCellHeightChanged: widget.onEffectiveCellHeightChanged,
    );
  }
}

/// 一周的内容：表头 + 网格。
class _WeekView extends StatelessWidget {
  const _WeekView({
    required this.model,
    required this.week,
    this.onLayoutSnapshot,
    this.onEffectiveCellHeightChanged,
  });

  final AppModel model;
  final int week;
  final ValueChanged<CourseBlockLayoutSnapshot>? onLayoutSnapshot;
  final ValueChanged<double>? onEffectiveCellHeightChanged;

  /// 时间列宽度：只放 `08:00` 这种 5 个字符，34 刚好。
  /// 整列套 `FittedBox(scaleDown)` 兜底：窄了或系统字号放大时整体缩小，不会折行。
  static const double timeColumnWidth = 34;

  /// 计算「自动铺满一屏」模式下的单节行高：
  /// 按 Dock 上边缘以上的真实可用净空均分并向下取整，避免亚像素溢出触发滚动；
  /// 极端矮屏下保底为 [minCellHeight]，自然降级为可滚动视图。
  static double _computeAutoFitRowHeight(double clearHeight, int rows) {
    if (rows <= 0 || !clearHeight.isFinite || clearHeight <= 0) {
      return minCellHeight;
    }
    return math.max(minCellHeight, (clearHeight / rows).floorToDouble());
  }

  @override
  Widget build(BuildContext context) {
    final resolved = model.scheduleState.resolvedWeekFor(week);
    final hasAnyItem =
        resolved.items.isNotEmpty || resolved.unplacedExams.isNotEmpty;
    final dockMetrics = FloatingDockMetrics.maybeOf(context);

    Widget buildGridArea(BuildContext context) {
      final dockOccupied = FloatingDock.occupiedHeightOf(
        context,
        listen: false,
      );
      final scrollBottomInset = dockOccupied + FloatingDock.scrollBottomGap;
      return LayoutBuilder(
        builder: (context, constraints) {
          final rows = model.scheduleState.gridSectionCount;
          final clearHeight = math.max(
            0.0,
            constraints.maxHeight - dockOccupied,
          );
          final autoFit = model.prefs.autoFitCellHeight;
          final rowHeight = autoFit
              ? _computeAutoFitRowHeight(clearHeight, rows)
              : model.prefs.cellHeight;
          onEffectiveCellHeightChanged?.call(rowHeight);

          if (!hasAnyItem &&
              resolved.dayBanners.isEmpty &&
              model.status == AppStatus.ready) {
            return _EmptyWeek(
              model: model,
              week: week,
              bottomInset: scrollBottomInset,
            );
          }

          final dayWidth = (constraints.maxWidth - timeColumnWidth) / 7;

          final captureSnapshot = onLayoutSnapshot;
          if (captureSnapshot != null &&
              dayWidth > 0 &&
              rowHeight > 0 &&
              rows > 0) {
            captureSnapshot(
              CourseBlockLayoutSnapshot(
                baseTextStyle: DefaultTextStyle.of(context).style,
                boldText: MediaQuery.boldTextOf(context),
                textScaler: MediaQuery.textScalerOf(context),
                textDirection: Directionality.of(context),
                locale: Localizations.maybeLocaleOf(context),
                dayWidth: dayWidth,
                rowHeight: rowHeight,
                rows: rows,
                showTeacher: model.prefs.showTeacher,
                showLocation: model.prefs.showLocation,
                textScale: model.prefs.courseTextScale,
              ),
            );
          }

          final gridHeight = rows * rowHeight;
          final hasRemarks = model.showScheduleRemarksSection;
          // 课表本体完全装得进 Dock 上方真实净空且无备注区时，不追加额外滚动留白并锁死滚动，
          // 保证“肉眼刚好不被 Dock 遮挡 = 刚好完全不可滑动”。
          final fitsAboveDock = !hasRemarks && gridHeight <= clearHeight + 0.5;
          final padding = fitsAboveDock
              ? EdgeInsets.zero
              : EdgeInsets.only(bottom: scrollBottomInset);

          return SingleChildScrollView(
            // 同上：竖向滚动也从按下那一点开始算，慢拖才跟手。
            dragStartBehavior: DragStartBehavior.down,
            physics: fitsAboveDock
                ? const NeverScrollableScrollPhysics()
                : null,
            padding: padding,
            child: Column(
              children: <Widget>[
                _InteractiveGridBody(
                  model: model,
                  week: week,
                  rows: rows,
                  dayWidth: dayWidth,
                  rowHeight: rowHeight,
                  gridHeight: gridHeight,
                  timeColumnWidth: timeColumnWidth,
                  resolved: resolved,
                  timeLabels: _buildTimeLabels(context, rows, rowHeight),
                  courseBlocks: _buildClusterBlocks(
                    context,
                    resolved,
                    rows,
                    dayWidth,
                    rowHeight,
                  ),
                ),
                // 备注放在网格下面、跟着一起滚，不固定在屏幕上。
                _ScheduleRemarks(model: model),
              ],
            ),
          );
        },
      );
    }

    return Column(
      children: <Widget>[
        _DayHeader(
          model: model,
          week: week,
          timeColumnWidth: timeColumnWidth,
          resolved: resolved,
        ),
        if (resolved.unplacedExams.isNotEmpty)
          _UnplacedExamsBanner(
            exams: resolved.unplacedExams,
            showLocation: model.prefs.showLocation,
            termStart: model.scheduleState.termStart,
          ),
        Expanded(
          // 课表已就绪、这一周确实没课 → 给解释；还在加载 / 出错 → 只铺空网格
          // （进度和错误都由状态弹窗说，这里不该再显示"第 N 周没有课"）。
          child: dockMetrics == null
              ? buildGridArea(context)
              : ValueListenableBuilder<double>(
                  valueListenable: dockMetrics,
                  builder: (context, _, _) => buildGridArea(context),
                ),
        ),
      ],
    );
  }

  /// 左侧时间轴：一节一行，三行居中——节数（大字）、开始时间、结束时间。
  ///
  /// 表头不写"节"字：第一列的意思从这三行字里一眼就能看出来，
  /// 多一个标签只是占掉一行高度。
  List<Widget> _buildTimeLabels(
    BuildContext context,
    int rows,
    double rowHeight,
  ) {
    final theme = Theme.of(context);
    final periodStyle = TextStyle(
      fontSize: 14,
      height: 1.1,
      fontWeight: FontWeight.w600,
      color: theme.colorScheme.onSurface,
    );
    final clockStyle = TextStyle(
      fontSize: 10,
      height: 1.25,
      color: AppColors.of(context).timeAxisText,
    );
    final widgets = <Widget>[];
    for (var period = 1; period <= rows; period++) {
      final start = model.scheduleState.startLabelOf(period);
      final end = model.scheduleState.endLabelOf(period);
      widgets.add(
        Positioned(
          left: 0,
          top: (period - 1) * rowHeight,
          width: timeColumnWidth,
          height: rowHeight,
          // 整列套 scaleDown 兜底：格子高度调到最小（56）又赶上系统字号放大时，
          // 节数会在这个 34px 宽的列里折成两行（实测 40px 高），三行加起来
          // 就比行高高出零点几像素——调试模式下就是一条黄黑溢出条纹。
          // 缩放而不是折行：时间轴的每一节必须正好占一行。
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: <Widget>[
                Text('$period', style: periodStyle),
                if (start.isNotEmpty) _clock(start, clockStyle),
                if (end.isNotEmpty) _clock(end, clockStyle),
              ],
            ),
          ),
        ),
      );
    }
    return widgets;
  }

  /// 时刻一行放得下就原样，放不下（超大系统字号 / 等宽字体）就整体缩一点。
  ///
  /// 整列已经套了 `FittedBox`，这里的子项拿到的宽度无界、不会折行，
  /// 所以只需保持单行，具体缩放交给外层统一处理。
  static Widget _clock(String text, TextStyle style) =>
      Text(text, maxLines: 1, softWrap: false, style: style);

  /// 找出 [periods]（已升序）中最长的连续节次区间 `(start, end)`，
  /// 用于部分被遮挡的底层课程在露出的空间内清晰展示真实课程卡与标题。
  static (int, int) _largestContiguousSpan(List<int> periods) {
    var bestStart = periods.first;
    var bestEnd = periods.first;
    var curStart = periods.first;
    var curEnd = periods.first;
    for (var i = 1; i < periods.length; i++) {
      final p = periods[i];
      if (p == curEnd + 1) {
        curEnd = p;
      } else {
        if (curEnd - curStart > bestEnd - bestStart) {
          bestStart = curStart;
          bestEnd = curEnd;
        }
        curStart = p;
        curEnd = p;
      }
    }
    if (curEnd - curStart > bestEnd - bestStart) {
      bestStart = curStart;
      bestEnd = curEnd;
    }
    return (bestStart, bestEnd);
  }

  List<Widget> _buildClusterBlocks(
    BuildContext context,
    ResolvedWeekView resolved,
    int rows,
    double dayWidth,
    double rowHeight,
  ) {
    final blocks = <Widget>[];
    final cellWidth = math.max(24.0, dayWidth - 4);
    final placements = _computeWeekBlockPlacements(
      resolved,
      rows: rows,
      rowHeight: rowHeight,
    );
    for (final p in placements) {
      final item = p.item;
      final cluster = p.cluster;
      final coveredBelow = p.coveredBelow;
      final left = timeColumnWidth + 2 + (p.day - 1) * dayWidth;
      blocks.add(
        Positioned(
          left: left,
          top: p.top,
          width: cellWidth,
          height: p.outerHeight,
          child: CourseBlock(
            entry: _asBlockEntry(item),
            width: cellWidth,
            height: p.outerHeight,
            showTeacher: model.prefs.showTeacher,
            showLocation: model.prefs.showLocation,
            textScale: model.prefs.courseTextScale,
            extraOverlapCount: coveredBelow.length,
            showBottomStackLip: p.overlapAtBottom,
            hasSyncConflict: p.hasSyncConflict,
            isModified: item.isModified,
            isExam: item.isExam,
            coveredTopInset: p.tuckTop,
            coveredBottomInset: p.tuckBottom,
            onTap: () {
              void openPicked(
                ResolvedCourseItem picked, {
                VoidCallback? onPinToTop,
              }) {
                if (picked.isExam && picked.exam != null) {
                  showExamDetails(
                    context,
                    exam: picked.exam!,
                    termStart: model.scheduleState.termStart,
                  );
                } else {
                  showResolvedCourseDetails(
                    context,
                    model: model,
                    item: picked,
                    onPinToTop: onPinToTop,
                  );
                }
              }

              if (coveredBelow.isNotEmpty) {
                final scopedItems = <ResolvedCourseItem>[item, ...coveredBelow];
                final scopedCluster = OverlapCluster(
                  clusterKey: cluster.clusterKey,
                  day: cluster.day,
                  startPeriod: scopedItems
                      .map((e) => e.startPeriod)
                      .reduce(math.min),
                  endPeriod: scopedItems
                      .map((e) => e.endPeriod)
                      .reduce(math.max),
                  items: scopedItems,
                  pinnedItem: item,
                );
                showOverlapClusterSheet(
                  context,
                  model: model,
                  cluster: scopedCluster,
                  onOpenCourse: openPicked,
                );
              } else {
                openPicked(
                  item,
                  onPinToTop: p.isCoveredByAbove && !item.isExam
                      ? () => unawaited(
                          model.scheduleOverlay.pinClusterInstance(
                            cluster.clusterKey,
                            item.instanceId,
                          ),
                        )
                      : null,
                );
              }
            },
            onLongPress: item.isExam
                ? null
                : () {
                    if (item.source == CourseSource.custom) {
                      final custom = model.scheduleOverlay.overlay.customCourses
                          .where((c) => c.id == item.customCourseId)
                          .firstOrNull;
                      if (custom != null) {
                        showCustomCourseEditorSheet(
                          context,
                          model: model,
                          initial: custom,
                        );
                      }
                    } else {
                      showOfficialCourseEditorSheet(
                        context,
                        model: model,
                        item: item,
                      );
                    }
                  },
          ),
        ),
      );
    }
    return blocks;
  }
}

/// 当周落在作息间隙/边界外而无法吸附进网格的考试兜底条。
class _UnplacedExamsBanner extends StatelessWidget {
  const _UnplacedExamsBanner({
    required this.exams,
    required this.showLocation,
    this.termStart,
  });

  final List<ProjectedExam> exams;
  final bool showLocation;
  final DateTime? termStart;

  @override
  Widget build(BuildContext context) {
    final textStyle = Theme.of(context).textTheme.labelSmall
        ?.copyWith(color: const Color(0xFF9A3412), fontWeight: FontWeight.w500);
    return Container(
      key: const ValueKey<String>('unplaced-exams-banner'),
      width: double.infinity,
      color: const Color(0xFFFFF7F0),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: <Widget>[
            for (var i = 0; i < exams.length; i++) ...<Widget>[
              if (i > 0) const SizedBox(width: 6),
              ActionChip(
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                visualDensity: VisualDensity.compact,
                backgroundColor: const Color(0xFFFFF1E6),
                side: BorderSide(
                  color: const Color(0xFF9A3412).withValues(alpha: 0.28),
                ),
                label: Text(
                  <String>[
                    '考 周${kDayLabels[exams[i].day - 1]} ${exams[i].timeLabel}',
                    exams[i].exam.courseName,
                    formatExamLocation(
                      exams[i].exam,
                      showLocation: showLocation,
                    ),
                  ].where((s) => s.isNotEmpty).join(' · '),
                  style: textStyle,
                ),
                onPressed: () => showExamDetails(
                  context,
                  exam: exams[i].exam,
                  termStart: termStart,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

ScheduleEntry _asBlockEntry(ResolvedCourseItem item) => ScheduleEntry(
  id: item.instanceId,
  name: item.name,
  teacher: item.teacher.isEmpty ? null : item.teacher,
  location: item.location.isEmpty ? null : item.location,
  day: item.day,
  startPeriod: item.startPeriod,
  endPeriod: item.endPeriod,
  weeks: item.originalWeeks,
  details: item.details,
);

/// 网格交互层：支持轻触空白格浮现虚线 `+` 预选框，再次点击即带坐标打开添加课程。
class _InteractiveGridBody extends StatefulWidget {
  const _InteractiveGridBody({
    required this.model,
    required this.week,
    required this.rows,
    required this.dayWidth,
    required this.rowHeight,
    required this.gridHeight,
    required this.timeColumnWidth,
    required this.resolved,
    required this.timeLabels,
    required this.courseBlocks,
  });

  final AppModel model;
  final int week;
  final int rows;
  final double dayWidth;
  final double rowHeight;
  final double gridHeight;
  final double timeColumnWidth;
  final ResolvedWeekView resolved;
  final List<Widget> timeLabels;
  final List<Widget> courseBlocks;

  @override
  State<_InteractiveGridBody> createState() => _InteractiveGridBodyState();
}

class _InteractiveGridBodyState extends State<_InteractiveGridBody> {
  (int day, int period)? _selectedEmptyCell;

  bool _isCellOccupied(int day, int period) {
    final clusters = widget.resolved.clustersByDay[day];
    if (clusters == null) return false;
    for (final c in clusters) {
      if (period >= c.startPeriod && period <= c.endPeriod) return true;
    }
    return false;
  }

  @override
  void didUpdateWidget(covariant _InteractiveGridBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    final selected = _selectedEmptyCell;
    if (selected != null &&
        (oldWidget.week != widget.week ||
            _isCellOccupied(selected.$1, selected.$2))) {
      _selectedEmptyCell = null;
    }
  }

  void _onGridTapUp(TapUpDetails details) {
    final pos = details.localPosition;
    if (pos.dx < widget.timeColumnWidth || widget.dayWidth <= 0) return;
    final day =
        ((pos.dx - widget.timeColumnWidth) / widget.dayWidth).floor() + 1;
    final period = (pos.dy / widget.rowHeight).floor() + 1;
    if (day < 1 || day > 7 || period < 1 || period > widget.rows) return;
    if (_isCellOccupied(day, period)) {
      if (_selectedEmptyCell != null) {
        setState(() => _selectedEmptyCell = null);
      }
      return;
    }
    setState(() {
      if (_selectedEmptyCell == (day, period)) {
        _selectedEmptyCell = null;
      } else {
        _selectedEmptyCell = (day, period);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final selected = _selectedEmptyCell;
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      height: widget.gridHeight,
      child: Stack(
        children: <Widget>[
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTapUp: _onGridTapUp,
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: _GridPainter(
                    rows: widget.rows,
                    rowHeight: widget.rowHeight,
                    lineColor: AppColors.of(context).gridLine,
                  ),
                ),
              ),
            ),
          ),
          ...widget.timeLabels,
          if (selected != null)
            Positioned(
              left:
                  widget.timeColumnWidth +
                  2 +
                  (selected.$1 - 1) * widget.dayWidth,
              top: (selected.$2 - 1) * widget.rowHeight + 2,
              width: math.max(24.0, widget.dayWidth - 4),
              height: math.max(26.0, widget.rowHeight - 4),
              child: Material(
                color: scheme.primary.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(8),
                child: InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () {
                    final target = selected;
                    setState(() => _selectedEmptyCell = null);
                    showCustomCourseEditorSheet(
                      context,
                      model: widget.model,
                      prefillDay: target.$1,
                      prefillStartPeriod: target.$2,
                      prefillWeek: widget.week,
                    );
                  },
                  child: Container(
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: scheme.primary.withValues(alpha: 0.55),
                        width: 1.2,
                      ),
                    ),
                    child: Icon(
                      Icons.add_rounded,
                      size: 18,
                      color: scheme.primary,
                    ),
                  ),
                ),
              ),
            ),
          ...widget.courseBlocks,
        ],
      ),
    );
  }
}

/// 表头：周几 + 日期，今天高亮；有放假/调课/重叠的列显示清晰微标并支持点击直达。
class _DayHeader extends StatelessWidget {
  const _DayHeader({
    required this.model,
    required this.week,
    required this.timeColumnWidth,
    required this.resolved,
  });

  final AppModel model;
  final int week;
  final double timeColumnWidth;
  final ResolvedWeekView resolved;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final colors = AppColors.of(context);
    final termStart = model.scheduleState.termStart;
    final today = DateTime.now();
    final showToday = week == model.scheduleState.currentWeekOfToday;

    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        children: <Widget>[
          SizedBox(width: timeColumnWidth),
          for (var day = 1; day <= 7; day++)
            Expanded(
              child: Builder(
                builder: (context) {
                  final date = termStart == null
                      ? null
                      : dateOf(termStart, week, day);
                  final isToday =
                      showToday && date != null && _isSameDay(date, today);
                  final banner = resolved.dayBanners[day];
                  final hasBanner = banner != null && banner.hasBadge;
                  final hasOverlap = resolved.hasOverlapOn(day);

                  final Color? background = isToday
                      ? scheme.primary.withValues(alpha: 0.20)
                      : null;
                  final Color textColor = isToday
                      ? scheme.primary
                      : scheme.onSurface;
                  final Color dateColor = isToday
                      ? scheme.primary
                      : theme.hintColor;

                  final cell = Container(
                    margin: const EdgeInsets.symmetric(horizontal: 1),
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    decoration: BoxDecoration(
                      color: background,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Column(
                      children: <Widget>[
                        Text(
                          '周${kDayLabels[day - 1]}',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w500,
                            color: textColor,
                          ),
                        ),
                        Text(
                          date == null ? '' : '${date.month}/${date.day}',
                          style: TextStyle(
                            fontSize: 9,
                            height: 1.3,
                            color: dateColor,
                          ),
                        ),
                        if (hasBanner)
                          Container(
                            margin: const EdgeInsets.only(top: 2),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 0.5,
                            ),
                            decoration: BoxDecoration(
                              color: banner.isHoliday
                                  ? colors.success.withValues(alpha: 0.16)
                                  : scheme.primary.withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              banner.isHoliday ? '假' : '调',
                              style: TextStyle(
                                fontSize: 8.5,
                                height: 1.1,
                                fontWeight: FontWeight.w700,
                                color: banner.isHoliday
                                    ? colors.success
                                    : scheme.primary,
                              ),
                            ),
                          )
                        else if (hasOverlap)
                          Container(
                            margin: const EdgeInsets.only(top: 2),
                            width: 5,
                            height: 5,
                            decoration: BoxDecoration(
                              color: scheme.primary.withValues(alpha: 0.65),
                              shape: BoxShape.circle,
                            ),
                          ),
                      ],
                    ),
                  );

                  if (!hasBanner && !hasOverlap) return cell;
                  return InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () {
                      if (hasBanner) {
                        _showDayBannerSheet(context, banner, date);
                      } else {
                        final firstOverlap = resolved.clustersByDay[day]
                            ?.where((c) => c.hasOverlap)
                            .firstOrNull;
                        if (firstOverlap != null) {
                          showOverlapClusterSheet(
                            context,
                            model: model,
                            cluster: firstOverlap,
                            onOpenCourse: (picked) {
                              if (picked.isExam && picked.exam != null) {
                                showExamDetails(
                                  context,
                                  exam: picked.exam!,
                                  termStart: model.scheduleState.termStart,
                                );
                              } else {
                                showResolvedCourseDetails(
                                  context,
                                  model: model,
                                  item: picked,
                                );
                              }
                            },
                          );
                        }
                      }
                    },
                    child: cell,
                  );
                },
              ),
            ),
        ],
      ),
    );
  }

  void _showDayBannerSheet(
    BuildContext context,
    DayBannerInfo banner,
    DateTime? date,
  ) {
    showAppModalBottomSheet<void>(
      context: context,
      builder: (ctx) => ScrollableBottomSheetFrame(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              date == null
                  ? '当日调休'
                  : '${date.month}月${date.day}日 · ${banner.summary}',
              style: Theme.of(ctx).textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: <Widget>[
                TactileActionButton(
                  variant: TactileActionVariant.outlined,
                  onPressed: () async {
                    for (final id in banner.ruleIds) {
                      await model.scheduleOverlay.removeDayOverride(id);
                    }
                    if (ctx.mounted) Navigator.of(ctx).pop();
                  },
                  label: const Text('取消当日规则'),
                ),
                const SizedBox(width: 8),
                TactileActionButton(
                  variant: TactileActionVariant.filled,
                  onPressed: () {
                    Navigator.of(ctx).pop();
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => ReschedulePage(model: model),
                      ),
                    );
                  },
                  label: const Text('管理全部'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  static bool _isSameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;
}

class _GridPainter extends CustomPainter {
  _GridPainter({
    required this.rows,
    required this.rowHeight,
    required this.lineColor,
  });

  final int rows;
  final double rowHeight;
  final Color lineColor;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = lineColor
      ..strokeWidth = 0.5;
    for (var row = 0; row <= rows; row++) {
      final y = row * rowHeight;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
    }
    // 时间列右侧 + 7 天分界
    final dayWidth = (size.width - _WeekView.timeColumnWidth) / 7;
    for (var column = 0; column <= 7; column++) {
      final x = _WeekView.timeColumnWidth + column * dayWidth;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), paint);
    }
    canvas.drawLine(
      Offset(_WeekView.timeColumnWidth, 0),
      Offset(_WeekView.timeColumnWidth, size.height),
      paint..strokeWidth = 1,
    );
  }

  @override
  bool shouldRepaint(covariant _GridPainter oldDelegate) =>
      oldDelegate.rows != rows ||
      oldDelegate.rowHeight != rowHeight ||
      oldDelegate.lineColor != lineColor;
}

class _EmptyWeek extends StatelessWidget {
  const _EmptyWeek({
    required this.model,
    required this.week,
    required this.bottomInset,
  });

  final AppModel model;

  /// 这一页自己的周次。**不能读 `model.scheduleState.week`**：滑动中 model 的周次会落后
  /// 半页（状态等停稳才落定），照着它写会显示出"第 1 周没有课"却停在第 2 周。
  final int week;

  final double bottomInset;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.beach_access_outlined,
                size: 44,
                color: theme.hintColor,
              ),
              const SizedBox(height: 12),
              Text('第 $week 周没有课', style: theme.textTheme.titleMedium),
              const SizedBox(height: 8),
              Text(
                '这周可以爽玩了，芜湖~~\n'
                '若周次不正确，可通过「校准当前周次」进行调整。',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.hintColor,
                ),
              ),
              const SizedBox(height: 16),
              TactileActionButton(
                variant: TactileActionVariant.outlined,
                onPressed: () => showCalibrateSheet(context, model),
                label: const Text('校准周次'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 选周：从周次文字**下方**弹出菜单，点哪周跳哪周。
///
/// 用锚定菜单而不是底部弹窗：周次条就在屏幕上方，菜单从那里展开时
/// 眼睛不用来回跳；菜单自带滚动与"点外面关闭"。
Future<void> showWeekPicker(
  BuildContext context,
  AppModel model, {
  int? current,
  int? dragPointer,
}) async {
  final selected = current ?? model.scheduleState.week;
  await showAppMenu<int>(
    context: context,
    maxHeight: 340,
    anchorRadius: 18,
    minWidth: 0,
    dragPointer: dragPointer,
    centerHorizontally: true,
    items: <AppMenuItem<int>>[
      for (var week = 1; week <= model.scheduleState.maxWeek; week++)
        AppMenuItem<int>(
          value: week,
          label: '第 $week 周',
          selected: week == selected,
          trailing: week == selected
              ? Icon(
                  Icons.check_rounded,
                  size: 16,
                  color: Theme.of(context).colorScheme.primary,
                )
              : null,
        ),
    ],
    onSelected: model.scheduleState.goToWeek,
  );
}

/// 课表页下方的"备注"区：实践课程 / 其他课程（来自课表响应的 `sjkList`）。
///
/// 它放在周网格的滚动内容里（网格下面），跟着课表一起滚；没有备注时不占地方。
class _ScheduleRemarks extends StatelessWidget {
  const _ScheduleRemarks({required this.model});

  final AppModel model;

  @override
  Widget build(BuildContext context) {
    if (!model.showScheduleRemarksSection) return const SizedBox.shrink();
    final remarks = model.scheduleState.scheduleRemarks;
    final practical = remarks.where((r) => r.practical).toList();
    final others = remarks.where((r) => !r.practical).toList();
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 18, 16, 22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                Icons.sticky_note_2_outlined,
                size: 17,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(width: 6),
              Text(
                '备注',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface,
                ),
              ),
            ],
          ),
          if (practical.isNotEmpty) ...<Widget>[
            const SizedBox(height: 14),
            _RemarkGroup(
              title: '实践课程',
              remarks: practical,
              accent: scheme.primary,
            ),
          ],
          if (others.isNotEmpty) ...<Widget>[
            const SizedBox(height: 16),
            _RemarkGroup(
              title: '其他课程',
              remarks: others,
              accent: scheme.onSurfaceVariant,
            ),
          ],
        ],
      ),
    );
  }
}

class _RemarkGroup extends StatelessWidget {
  const _RemarkGroup({
    required this.title,
    required this.remarks,
    required this.accent,
  });

  final String title;
  final List<ScheduleRemark> remarks;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        // 分组小标签：淡色底 + 同色字，比一行灰字清楚。
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            title,
            style: theme.textTheme.labelMedium?.copyWith(
              color: accent,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        const SizedBox(height: 8),
        for (final remark in remarks) _RemarkCard(remark: remark),
      ],
    );
  }
}

class _RemarkCard extends StatelessWidget {
  const _RemarkCard({required this.remark});

  final ScheduleRemark remark;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    // 主行：sjkcgs（教务网页显示的字段）；为空则退回课程名。
    final main = remark.content.isNotEmpty
        ? remark.content
        : (remark.courseName ?? '');
    // 次行：课程名（与主行不重复时）/ 教师 / 周次 / 地点。
    final sub = <String>[
      if (remark.courseName != null && remark.courseName != main)
        remark.courseName!,
      if (remark.teacher != null) remark.teacher!,
      if (remark.weeks != null) remark.weeks!,
      if (remark.location != null) remark.location!,
    ];
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(14, 11, 14, 11),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.7)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (main.isNotEmpty)
            Text(
              main,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurface,
              ),
            ),
          if (sub.isNotEmpty) ...<Widget>[
            if (main.isNotEmpty) const SizedBox(height: 5),
            Text(
              sub.join(' · '),
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _WeekBlockPlacement {
  const _WeekBlockPlacement({
    required this.cluster,
    required this.item,
    required this.day,
    required this.top,
    required this.outerHeight,
    required this.tuckTop,
    required this.tuckBottom,
    required this.coveredBelow,
    required this.overlapAtBottom,
    required this.hasSyncConflict,
    required this.isCoveredByAbove,
  });

  final OverlapCluster cluster;
  final ResolvedCourseItem item;
  final int day;
  final double top;
  final double outerHeight;
  final double tuckTop;
  final double tuckBottom;
  final List<ResolvedCourseItem> coveredBelow;
  final bool overlapAtBottom;
  final bool hasSyncConflict;
  final bool isCoveredByAbove;
}

/// 课表渲染与邻周预热共用的单周可见卡片几何求解器，保证两者 100% 同构。
List<_WeekBlockPlacement> _computeWeekBlockPlacements(
  ResolvedWeekView resolved, {
  required int rows,
  required double rowHeight,
}) {
  final placements = <_WeekBlockPlacement>[];
  for (var day = 1; day <= 7; day++) {
    final clusters = resolved.clustersByDay[day];
    if (clusters == null) continue;
    for (final cluster in clusters) {
      final List<ResolvedCourseItem> ordered;
      if (cluster.items.length == 1) {
        ordered = cluster.items;
      } else {
        // 将与置顶课互不重叠的课程自动提升到顶层，避免链式交错（如 C:1-2、B:2-5、A:3-5
        // 置顶 A 时）把完全没被 A 遮挡的 C 误藏到阴影底卡里。
        final topLayer = <ResolvedCourseItem>[cluster.pinnedItem];
        final lowerLayer = <ResolvedCourseItem>[];
        for (final item in cluster.items) {
          if (item.instanceId == cluster.pinnedItem.instanceId) continue;
          final hitsTop = topLayer.any(
            (t) =>
                item.startPeriod <= t.endPeriod &&
                item.endPeriod >= t.startPeriod,
          );
          if (!hitsTop) {
            topLayer.add(item);
          } else {
            lowerLayer.add(item);
          }
        }
        // Z 序自底向上绘制：底层先画，顶层最后画并自然盖在底层上方。
        ordered = <ResolvedCourseItem>[...lowerLayer.reversed, ...topLayer];
      }

      for (var z = 0; z < ordered.length; z++) {
        final item = ordered[z];
        final start = item.startPeriod < 1 ? 1 : item.startPeriod;
        if (start > rows) continue;
        final end = item.endPeriod > rows ? rows : item.endPeriod;
        if (end < start) continue;

        final single = ordered.length == 1;
        final above = single
            ? const <ResolvedCourseItem>[]
            : ordered.sublist(z + 1);
        final below = single
            ? const <ResolvedCourseItem>[]
            : ordered.sublist(0, z);
        final int visStart;
        final int visEnd;
        final bool isPartiallyCovered;
        if (above.isEmpty) {
          isPartiallyCovered = false;
          visStart = start;
          visEnd = end;
        } else {
          final exposedPeriods = <int>[
            for (var p = start; p <= end; p++)
              if (!above.any((a) => p >= a.startPeriod && p <= a.endPeriod)) p,
          ];
          if (exposedPeriods.isEmpty) continue;
          isPartiallyCovered = exposedPeriods.length < (end - start + 1);
          (visStart, visEnd) = isPartiallyCovered
              ? _WeekView._largestContiguousSpan(exposedPeriods)
              : (start, end);
        }

        // 部分被盖住的底层课：以课程本身真实色彩渲染在露出节次里，
        // 被遮挡一侧向盖住它的卡片下方探入 14dp（越过上方卡片 8dp 圆角）并展平圆角，
        // 同时内缩文字区域，消除衔接处双圆角夹缝且保证文字完整可读。
        final tuckTop = isPartiallyCovered && visStart > start ? 14.0 : 0.0;
        final tuckBottom = isPartiallyCovered && visEnd < end ? 14.0 : 0.0;
        final top = (visStart - 1) * rowHeight + 2 - tuckTop;
        final rawHeight =
            (visEnd - visStart + 1) * rowHeight - 4 + tuckTop + tuckBottom;
        final outerHeight = rawHeight < 26 ? 26.0 : rawHeight;

        final coveredBelow = <ResolvedCourseItem>[
          for (final b in below)
            if (b.startPeriod <= end && b.endPeriod >= start) b,
        ];
        final overlapAtBottom = coveredBelow.any((b) => b.endPeriod >= end);
        final hasSyncConflict =
            item.hasSyncConflict || coveredBelow.any((b) => b.hasSyncConflict);
        final isCoveredByAbove = above.any(
          (a) => a.startPeriod <= end && a.endPeriod >= start,
        );

        placements.add(
          _WeekBlockPlacement(
            cluster: cluster,
            item: item,
            day: day,
            top: top,
            outerHeight: outerHeight,
            tuckTop: tuckTop,
            tuckBottom: tuckBottom,
            coveredBelow: coveredBelow,
            overlapAtBottom: overlapAtBottom,
            hasSyncConflict: hasSyncConflict,
            isCoveredByAbove: isCoveredByAbove,
          ),
        );
      }
    }
  }
  return placements;
}

class _PrewarmBlockSpec {
  const _PrewarmBlockSpec({
    required this.entry,
    required this.outerHeight,
    required this.coveredTopInset,
    required this.coveredBottomInset,
    required this.hasSyncConflict,
    required this.isExam,
    required this.borderWidth,
  });

  final ScheduleEntry entry;
  final double outerHeight;
  final double coveredTopInset;
  final double coveredBottomInset;
  final bool hasSyncConflict;
  final bool isExam;
  final double borderWidth;
}

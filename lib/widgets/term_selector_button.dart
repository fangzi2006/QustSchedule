/// 顶部学期选择按钮（学业页与「其他学期课表」页共用）。
///
/// 按入学年份智能筛选历史/当前/未来学期，并以锚定菜单展示主标签、学期编码、
/// 可选「当前/未来」状态标签与选中勾标。
library;

import 'package:flutter/material.dart';
import 'package:zf_academic/zf_academic.dart';

import '../src/term_selector_helper.dart';
import '../theme/app_theme.dart';
import 'app_menu.dart';
import 'tactile_button.dart';

class TermSelectorButton extends StatelessWidget {
  const TermSelectorButton({
    super.key,
    this.buttonKey,
    required this.currentTermId,
    required this.terms,
    required this.studentId,
    this.serverCurrentTermId,
    this.mainScheduleTermId = '',
    this.futureSemesters = 0,
    this.showStatusTags = false,
    this.centerHorizontally = false,
    this.maxMenuHeight = 260,
    this.ellipsisOverflow = false,
    this.now,
    required this.onSelected,
  });

  final Key? buttonKey;
  final String currentTermId;
  final List<Term> terms;
  final String studentId;
  final String? serverCurrentTermId;
  final String mainScheduleTermId;
  final int futureSemesters;
  final bool showStatusTags;
  final bool centerHorizontally;
  final double maxMenuHeight;
  final bool ellipsisOverflow;
  final DateTime? now;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final enrollmentYear = parseEnrollmentYear(studentId, now: now);
    final displayLabel = _displayLabelOf(currentTermId, enrollmentYear);

    final labelWidget = Text(
      displayLabel,
      maxLines: ellipsisOverflow ? 1 : null,
      overflow: ellipsisOverflow ? TextOverflow.ellipsis : null,
      style: theme.textTheme.bodyMedium?.copyWith(
        fontWeight: FontWeight.w600,
        color: scheme.primary,
      ),
    );

    return TactileSurfaceButton(
      key: buttonKey,
      minSize: const Size(0, 36),
      borderRadius: BorderRadius.circular(18),
      padding: const EdgeInsetsDirectional.fromSTEB(14, 0, 8, 0),
      onMenuOpen: (anchorContext, dragPointer) =>
          _openMenu(anchorContext, enrollmentYear, dragPointer: dragPointer),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (ellipsisOverflow) Flexible(child: labelWidget) else labelWidget,
          const SizedBox(width: 2),
          Icon(Icons.arrow_drop_down_rounded, size: 20, color: scheme.primary),
        ],
      ),
    );
  }

  Future<void> _openMenu(
    BuildContext anchorContext,
    int? enrollmentYear, {
    int? dragPointer,
  }) async {
    final theme = Theme.of(anchorContext);
    final scheme = theme.colorScheme;
    final colors = AppColors.of(anchorContext);

    final filtered = filterTerms(
      terms: terms,
      studentId: studentId,
      enrollmentYear: enrollmentYear,
      currentTermId: currentTermId,
      serverCurrentTermId: serverCurrentTermId,
      futureSemesters: futureSemesters,
      now: now,
    );

    if (filtered.isEmpty) {
      await showAppMenu<String>(
        context: anchorContext,
        anchorRadius: 18,
        centerHorizontally: centerHorizontally,
        dragPointer: dragPointer,
        items: const <AppMenuItem<String>>[
          AppMenuItem<String>(value: '', label: '暂无可选项', enabled: false),
        ],
        onSelected: (_) {},
      );
      return;
    }

    final currentBaselineId =
        (serverCurrentTermId != null && serverCurrentTermId!.isNotEmpty)
        ? serverCurrentTermId!
        : mainScheduleTermId;

    final menuItems = <AppMenuItem<String>>[
      for (final term in filtered)
        _buildMenuItem(
          term: term,
          enrollmentYear: enrollmentYear,
          currentBaselineId: currentBaselineId,
          theme: theme,
          scheme: scheme,
          colors: colors,
        ),
    ];

    await showAppMenu<String>(
      context: anchorContext,
      maxHeight: maxMenuHeight,
      anchorRadius: 18,
      centerHorizontally: centerHorizontally,
      dragPointer: dragPointer,
      items: menuItems,
      onSelected: onSelected,
    );
  }

  AppMenuItem<String> _buildMenuItem({
    required Term term,
    required int? enrollmentYear,
    required String currentBaselineId,
    required ThemeData theme,
    required ColorScheme scheme,
    required AppColors colors,
  }) {
    final selected = term.id == currentTermId;
    Widget? badge;
    if (showStatusTags) {
      final isCurrent =
          currentBaselineId.isNotEmpty && term.id == currentBaselineId;
      final isFuture =
          !isCurrent &&
          isFutureTerm(
            term,
            serverCurrentTermId: serverCurrentTermId,
            now: now,
          );
      if (isCurrent) {
        badge = _TermStatusTag(
          label: '当前',
          background: scheme.primary.withValues(alpha: 0.12),
          foreground: scheme.primary,
        );
      } else if (isFuture) {
        badge = _TermStatusTag(
          label: '未来',
          background: colors.warningStrong.withValues(alpha: 0.12),
          foreground: colors.warningStrong,
        );
      }
    }

    return AppMenuItem<String>(
      value: term.id,
      label: formatTermPrimaryLabel(
        term: term,
        enrollmentYear: enrollmentYear,
        now: now,
      ),
      selected: selected,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (badge != null) ...<Widget>[badge, const SizedBox(width: 6)],
          Text(
            term.id,
            style: TextStyle(
              fontSize: 12,
              color: selected ? scheme.primary : theme.hintColor,
              fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
            ),
          ),
          const SizedBox(width: 8),
          if (selected)
            Icon(Icons.check_rounded, size: 16, color: scheme.primary)
          else
            const SizedBox(width: 16),
        ],
      ),
    );
  }

  String _displayLabelOf(String termId, int? enrollmentYear) {
    if (termId.isEmpty) return '选择学期';
    for (final t in terms) {
      if (t.id == termId) {
        return formatTermPrimaryLabel(
          term: t,
          enrollmentYear: enrollmentYear,
          now: now,
        );
      }
    }
    return formatTermPrimaryLabelById(
      termId: termId,
      studentId: studentId,
      enrollmentYear: enrollmentYear,
      now: now,
    );
  }
}

class _TermStatusTag extends StatelessWidget {
  const _TermStatusTag({
    required this.label,
    required this.background,
    required this.foreground,
  });

  final String label;
  final Color background;
  final Color foreground;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(AppRadius.micro),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10,
          height: 1.15,
          fontWeight: FontWeight.w600,
          color: foreground,
        ),
      ),
    );
  }
}

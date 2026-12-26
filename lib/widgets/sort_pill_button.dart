/// 列表排序胶囊按钮（字段菜单 + 升/降序快捷切换）。
///
/// 供学业页成绩清单与其他学期课表课程清单共用，复用 [showAppMenu] 锚定菜单，
/// 保持两页一致的视觉风格与交互语义。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import 'app_menu.dart';

/// 通用排序选择胶囊：默认态显示「排序」，选中排序字段后高亮并展开升降序翻转按钮。
class SortPillButton<T> extends StatelessWidget {
  const SortPillButton({
    super.key,
    required this.values,
    required this.field,
    required this.defaultField,
    required this.labelOf,
    required this.descending,
    required this.onSelectField,
    required this.onToggleDirection,
    this.fieldButtonKey,
    this.directionButtonKey,
  });

  final List<T> values;
  final T field;
  final T defaultField;
  final String Function(T value) labelOf;
  final bool descending;
  final ValueChanged<T> onSelectField;
  final VoidCallback onToggleDirection;
  final Key? fieldButtonKey;
  final Key? directionButtonKey;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final active = field != defaultField;
    final fg = active ? scheme.primary : scheme.outline;
    final activeBg = scheme.primaryContainer.withValues(alpha: 0.45);
    final pillRadius = BorderRadius.circular(16);

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Builder(
          builder: (anchorContext) => Material(
            color: active ? activeBg : Colors.transparent,
            borderRadius: pillRadius,
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              key: fieldButtonKey,
              onTap: () => unawaited(
                showAppMenu<T>(
                  context: anchorContext,
                  anchorRadius: 16,
                  minWidth: 0,
                  items: <AppMenuItem<T>>[
                    for (final f in values)
                      AppMenuItem<T>(
                        value: f,
                        label: labelOf(f),
                        selected: f == field,
                        trailing: f == field
                            ? Icon(
                                f == defaultField
                                    ? Icons.check_rounded
                                    : (descending
                                          ? Icons.arrow_downward_rounded
                                          : Icons.arrow_upward_rounded),
                                size: 17,
                                color: scheme.primary,
                              )
                            : const SizedBox(width: 17),
                      ),
                  ],
                  onSelected: onSelectField,
                ),
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 32),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(Icons.sort_rounded, size: 15, color: fg),
                      const SizedBox(width: 4),
                      Text(
                        active ? labelOf(field) : '排序',
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: fg,
                          fontWeight: active
                              ? FontWeight.w600
                              : FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        if (active) ...<Widget>[
          const SizedBox(width: 6),
          Tooltip(
            message: descending ? '降序（点击切换升序）' : '升序（点击切换降序）',
            child: Material(
              color: activeBg,
              borderRadius: pillRadius,
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                key: directionButtonKey,
                onTap: onToggleDirection,
                child: SizedBox(
                  width: 32,
                  height: 32,
                  child: Icon(
                    descending
                        ? Icons.arrow_downward_rounded
                        : Icons.arrow_upward_rounded,
                    size: 16,
                    color: scheme.primary,
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

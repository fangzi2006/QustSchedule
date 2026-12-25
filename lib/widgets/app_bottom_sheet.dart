/// 应用底部弹窗与标准确认对话框公共容器封装。
///
/// 统一底部弹窗手势句柄（[showDragHandle]）、可滚动安全区外框
/// [ScrollableBottomSheetFrame]，以及二次确认对话框 [showAppConfirmDialog]。
library;

import 'package:flutter/material.dart';

import 'tactile_button.dart' show TactileActionButton, TactileActionVariant;

/// 按全应用默认视觉规格呼出二次确认对话框，用户点确认时返回 `true`。
Future<bool> showAppConfirmDialog({
  required BuildContext context,
  required String title,
  required String content,
  String cancelLabel = '取消',
  String confirmLabel = '确认',
}) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: Text(content),
      actions: <Widget>[
        TactileActionButton(
          variant: TactileActionVariant.text,
          onPressed: () => Navigator.of(ctx).pop(false),
          label: Text(cancelLabel),
        ),
        TactileActionButton(
          variant: TactileActionVariant.filled,
          onPressed: () => Navigator.of(ctx).pop(true),
          label: Text(confirmLabel),
        ),
      ],
    ),
  );
  return confirmed == true;
}

/// 按全应用默认视觉规格呼出底部弹窗。
Future<T?> showAppModalBottomSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool isScrollControlled = true,
  bool showDragHandle = true,
  Color? barrierColor,
}) {
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: isScrollControlled,
    showDragHandle: showDragHandle,
    barrierColor: barrierColor,
    builder: builder,
  );
}

/// 底部弹窗的标准可滚动内容框架：带底部安全区，并在屏高 [maxHeightFactor] 内自适应高度。
class ScrollableBottomSheetFrame extends StatelessWidget {
  const ScrollableBottomSheetFrame({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.fromLTRB(20, 0, 20, 24),
    this.maxHeightFactor = 0.8,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final double maxHeightFactor;

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * maxHeightFactor,
          ),
          child: SingleChildScrollView(padding: padding, child: child),
        ),
      ),
    );
  }
}

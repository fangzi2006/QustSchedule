/// 桌面端空桩实现：在 `--dart-define=qust.no_android_ui=true` 构建时替换
/// `android_settings_section.dart`，确保 Android 专属 UI 不编入 Windows `app.so`。
library;

import 'package:flutter/widgets.dart';

import '../src/app_model.dart';
import '../src/reminder_service.dart';
import '../src/widget_service.dart';

Widget buildAndroidSettingsSection({
  required AppModel model,
  required ReminderService? reminders,
  required DesktopWidgetService? desktopWidgets,
}) => const SizedBox.shrink();

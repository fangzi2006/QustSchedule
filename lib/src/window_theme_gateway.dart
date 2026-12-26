/// Windows 桌面窗口标题栏暗色同步网关（隔离原生 MethodChannel）。
library;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/services.dart';

/// 窗口主题同步网关抽象（便于单测替换）。
abstract class WindowThemeGateway {
  /// 同步原生窗口标题栏深浅色及是否跟随系统主题。
  Future<void> setDarkMode({required bool isDark, required bool followSystem});
}

/// 基于 `com.fangzi.qustschedule/window_theme` 的 Windows 标题栏网关实现。
class MethodChannelWindowThemeGateway implements WindowThemeGateway {
  const MethodChannelWindowThemeGateway({
    this.channel = const MethodChannel(channelName),
  });

  static const String channelName = 'com.fangzi.qustschedule/window_theme';

  final MethodChannel channel;

  @override
  Future<void> setDarkMode({
    required bool isDark,
    required bool followSystem,
  }) async {
    if (defaultTargetPlatform != TargetPlatform.windows) return;
    try {
      await channel.invokeMethod<void>('setDarkMode', <String, Object>{
        'dark': isDark,
        'followSystem': followSystem,
      });
    } on MissingPluginException {
      // 测试环境或非 Windows 宿主无此原生通道时静默忽略。
    } on PlatformException {
      // 平台调用异常不影响 Dart 端主题切换。
    }
  }
}

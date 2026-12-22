/// 轻量级简体中文 Material / Cupertino 本地化代理。
///
/// 替代 `flutter_localizations` + `intl`（会向双端 `libapp.so`/`app.so` 静态编入
/// 119 套 Material + 118 套 Cupertino 语种表），仅覆盖本应用实际用到的中文交互文案，
/// 并以 [SynchronousFuture] 首帧同步就绪。
library;

import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/material.dart';

/// 应用级本地化代理列表（首帧同步，零 `intl` 语种表体积开销）。
const List<LocalizationsDelegate<dynamic>> kZhLocalizationsDelegates =
    <LocalizationsDelegate<dynamic>>[
      ZhMaterialLocalizations.delegate,
      DefaultWidgetsLocalizations.delegate,
      ZhCupertinoLocalizations.delegate,
    ];

/// 轻量级简体中文 [MaterialLocalizations]。
class ZhMaterialLocalizations extends DefaultMaterialLocalizations {
  const ZhMaterialLocalizations();

  static const LocalizationsDelegate<MaterialLocalizations> delegate =
      _ZhMaterialLocalizationsDelegate();

  @override
  ScriptCategory get scriptCategory => ScriptCategory.dense;

  @override
  String get openAppDrawerTooltip => '打开导航菜单';

  @override
  String get backButtonTooltip => '返回';

  @override
  String get clearButtonTooltip => '清除';

  @override
  String get closeButtonTooltip => '关闭';

  @override
  String get deleteButtonTooltip => '删除';

  @override
  String get moreButtonTooltip => '更多';

  @override
  String get nextPageTooltip => '下一页';

  @override
  String get previousPageTooltip => '上一页';

  @override
  String get firstPageTooltip => '第一页';

  @override
  String get lastPageTooltip => '最后一页';

  @override
  String get showMenuTooltip => '显示菜单';

  @override
  String aboutListTileTitle(String applicationName) => '关于 $applicationName';

  @override
  String get licensesPageTitle => '许可';

  @override
  String licensesPackageDetailText(int licenseCount) =>
      licenseCount == 0 ? '无许可' : '$licenseCount 项许可';

  @override
  String get closeButtonLabel => '关闭';

  @override
  String get continueButtonLabel => '继续';

  @override
  String get copyButtonLabel => '复制';

  @override
  String get cutButtonLabel => '剪切';

  @override
  String get pasteButtonLabel => '粘贴';

  @override
  String get selectAllButtonLabel => '全选';

  @override
  String get lookUpButtonLabel => '查询';

  @override
  String get searchWebButtonLabel => '搜索网页';

  @override
  String get shareButtonLabel => '分享';

  @override
  String get okButtonLabel => '确定';

  @override
  String get cancelButtonLabel => '取消';

  @override
  String get saveButtonLabel => '保存';

  @override
  String get viewLicensesButtonLabel => '查看许可';

  @override
  String get alertDialogLabel => '提醒';

  @override
  String get dialogLabel => '对话框';

  @override
  String get drawerLabel => '导航菜单';

  @override
  String get popupMenuLabel => '弹出菜单';

  @override
  String get menuDismissLabel => '关闭菜单';

  @override
  String get bottomSheetLabel => '底部弹窗';

  @override
  String get modalBarrierDismissLabel => '关闭';

  @override
  String get scrimLabel => '遮罩';

  @override
  String scrimOnTapHint(String modalRouteContentName) =>
      '关闭 $modalRouteContentName';

  @override
  String get searchFieldLabel => '搜索';

  @override
  String get refreshIndicatorSemanticLabel => '刷新';

  @override
  String get collapsedHint => '已折叠';

  @override
  String get expandedHint => '已展开';

  @override
  String get expansionTileExpandedHint => '双击折叠';

  @override
  String get expansionTileCollapsedHint => '双击展开';

  @override
  String get expansionTileExpandedTapHint => '折叠';

  @override
  String get expansionTileCollapsedTapHint => '展开';
}

class _ZhMaterialLocalizationsDelegate
    extends LocalizationsDelegate<MaterialLocalizations> {
  const _ZhMaterialLocalizationsDelegate();

  @override
  bool isSupported(Locale locale) => locale.languageCode == 'zh';

  @override
  Future<MaterialLocalizations> load(Locale locale) =>
      SynchronousFuture<MaterialLocalizations>(const ZhMaterialLocalizations());

  @override
  bool shouldReload(_ZhMaterialLocalizationsDelegate old) => false;
}

/// 轻量级简体中文 [CupertinoLocalizations]。
class ZhCupertinoLocalizations extends DefaultCupertinoLocalizations {
  const ZhCupertinoLocalizations();

  static const LocalizationsDelegate<CupertinoLocalizations> delegate =
      _ZhCupertinoLocalizationsDelegate();

  @override
  String get cutButtonLabel => '剪切';

  @override
  String get copyButtonLabel => '复制';

  @override
  String get pasteButtonLabel => '粘贴';

  @override
  String get selectAllButtonLabel => '全选';

  @override
  String get lookUpButtonLabel => '查询';

  @override
  String get searchWebButtonLabel => '搜索网页';

  @override
  String get shareButtonLabel => '分享';

  @override
  String get modalBarrierDismissLabel => '关闭';

  @override
  String get searchTextFieldPlaceholderLabel => '搜索';

  @override
  String get clearButtonLabel => '清除';

  @override
  String get backButtonLabel => '返回';

  @override
  String get cancelButtonLabel => '取消';

  @override
  String get noSpellCheckReplacementsLabel => '无替换建议';
}

class _ZhCupertinoLocalizationsDelegate
    extends LocalizationsDelegate<CupertinoLocalizations> {
  const _ZhCupertinoLocalizationsDelegate();

  @override
  bool isSupported(Locale locale) => locale.languageCode == 'zh';

  @override
  Future<CupertinoLocalizations> load(Locale locale) =>
      SynchronousFuture<CupertinoLocalizations>(
        const ZhCupertinoLocalizations(),
      );

  @override
  bool shouldReload(_ZhCupertinoLocalizationsDelegate old) => false;
}

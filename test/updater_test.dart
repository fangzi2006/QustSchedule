import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qustschedule/pages/about_page.dart';
import 'package:qustschedule/pages/home_shell.dart';
import 'package:qustschedule/pages/timetable_edit_page.dart';
import 'package:qustschedule/pages/update_dialog.dart';
import 'package:qustschedule/pages/update_proxy_page.dart';
import 'package:qustschedule/src/app_model.dart';
import 'package:qustschedule/src/app_version.dart';
import 'package:qustschedule/src/preferences_repository.dart';
import 'package:qustschedule/src/updater/app_installer.dart';
import 'package:qustschedule/src/updater/update_flow_controller.dart';
import 'package:qustschedule/src/updater/update_models.dart';
import 'package:qustschedule/src/updater/update_service.dart';
import 'package:qustschedule/src/updater/version_comparator.dart';
import 'package:qustschedule/widgets/tactile_button.dart';

import 'support/fake_backend.dart';
import 'support/fake_updater_gateway.dart';

void main() {
  group('版本号比对与加速代理 URL 拼装', () {
    test('loadAppVersion 读取的版本号严格等于 pubspec.yaml version', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final text = File('pubspec.yaml').readAsStringSync();
      final expected =
          RegExp(
            r'^version:\s*(\S+)',
            multiLine: true,
          ).firstMatch(text)?.group(1) ??
          '';
      expect(expected, isNotEmpty);

      await loadAppVersion();

      expect(appVersionFull, expected);
      expect(appVersion, expected.split('+').first);
      expect(appVersion, isNot('-'));
    });

    test('isVersionNewer 处理语义化版本、v 前缀、构建号与不同长度', () {
      expect(isVersionNewer('1.2.3', '1.2.2'), isTrue);
      expect(isVersionNewer('1.3.0', '1.2.9'), isTrue);
      expect(isVersionNewer('2.0.0', '1.9.9'), isTrue);
      expect(isVersionNewer('1.2.2', '1.2.2'), isFalse);
      expect(isVersionNewer('1.2.1', '1.2.2'), isFalse);

      expect(isVersionNewer('v1.2.3', '1.2.2'), isTrue);
      expect(isVersionNewer('V1.2.3', 'v1.2.2'), isTrue);
      expect(isVersionNewer('  v1.2.3  ', '1.2.3'), isFalse);

      expect(isVersionNewer('1.2.2+32', '1.2.2+31'), isTrue);
      expect(isVersionNewer('1.2.3+1', '1.2.2+35'), isTrue);
      expect(isVersionNewer('1.2.2', '1.2.2+31'), isFalse);

      expect(isVersionNewer('1.2.1', '1.2'), isTrue);
      expect(isVersionNewer('1.3', '1.2.5'), isTrue);
      expect(isVersionNewer('1.2.0', '1.2'), isFalse);
    });

    test('compareSemanticVersions 遵循 SemVer 2.0 预发布优先于构建号及预发布段排序', () {
      // 正式版 > 预发布版，即使预发布构建号更大
      expect(isVersionNewer('1.2.3+1', '1.2.3-beta.1+99'), isTrue);
      expect(isVersionNewer('1.2.3-beta.1+99', '1.2.3+1'), isFalse);
      expect(isVersionNewer('1.2.3', '1.2.3-rc.1'), isTrue);

      // 预发布段逐段比较：alpha < beta < rc；数值段按数值而非字典序
      expect(isVersionNewer('1.2.3-beta.1', '1.2.3-alpha.9'), isTrue);
      expect(isVersionNewer('1.2.3-beta.10', '1.2.3-beta.2'), isTrue);
      expect(isVersionNewer('1.2.3-rc.1', '1.2.3-beta.10'), isTrue);
      expect(isVersionNewer('1.0.0-alpha', '1.0.0-1'), isTrue);
      expect(isVersionNewer('1.0.0-alpha.1', '1.0.0-alpha'), isTrue);

      // 同主版本且同预发布段时，按构建号比较
      expect(isVersionNewer('1.2.3-beta.1+2', '1.2.3-beta.1+1'), isTrue);
      expect(compareSemanticVersions('1.2.3-beta.1+2', '1.2.3-beta.1+2'), 0);
    });

    test('UpdateService.buildProxiedUrl 处理空直连、斜杠与缺省协议头', () {
      const api =
          'https://api.github.com/repos/fangzi2006/QustSchedule/releases/latest';
      expect(UpdateService.buildProxiedUrl(api, ''), equals(api));
      expect(UpdateService.buildProxiedUrl(api, '   '), equals(api));

      const assetUrl =
          'https://github.com/fangzi2006/QustSchedule/releases/download/v1.2.2/app.apk';
      expect(
        UpdateService.buildProxiedUrl(assetUrl, 'https://gh-proxy.com'),
        equals('https://gh-proxy.com/$assetUrl'),
      );
      expect(
        UpdateService.buildProxiedUrl(assetUrl, 'https://gh-proxy.com/'),
        equals('https://gh-proxy.com/$assetUrl'),
      );
      expect(
        UpdateService.buildProxiedUrl(assetUrl, 'gh-proxy.com'),
        equals('https://gh-proxy.com/$assetUrl'),
      );
    });
  });

  group('Release 日志清洗、文件清理与产物匹配', () {
    test('cleanReleaseBody 过滤 GitHub CI 下载表格与比较链接，空白返回空串', () {
      const raw = '''
### 新增
- 增加关于页面与 FlClash 风格检查更新
- 增加自定义加速代理配置

### 修复
- 修复下载断流重试问题

## 📥 根据你的操作系统下载

| OS | 下载 | 使用加速代理下载 |
|:--:|:--|:--|
| **安卓** | [![APK ARMv8](https://img.shields.io/badge/APK-ARMv8-3DDC84)](https://example.com/app.apk) |
| **Windows** | [![Setup x64](https://img.shields.io/badge/Setup-x64-0078D6)](https://example.com/setup.exe) |

所有变更列表：[ChangeLog](https://github.com/fangzi2006/QustSchedule/compare/v1.2.2...v1.2.3)
''';

      final cleaned = ReleaseInfo.cleanReleaseBody(raw);
      expect(cleaned, contains('### 新增'));
      expect(cleaned, contains('- 增加关于页面与 FlClash 风格检查更新'));
      expect(cleaned, contains('### 修复'));
      expect(cleaned, contains('- 修复下载断流重试问题'));
      expect(cleaned, isNot(contains('根据你的操作系统下载')));
      expect(cleaned, isNot(contains('| OS |')));
      expect(cleaned, isNot(contains('img.shields.io')));
      expect(cleaned, isNot(contains('所有变更列表：')));

      expect(ReleaseInfo.cleanReleaseBody(''), isEmpty);
      expect(ReleaseInfo.cleanReleaseBody('   \n  \r\n  '), isEmpty);
    });

    test('cleanOldUpdateFiles 自动静默清理历史旧版本安装包与未完成的临时分片文件', () async {
      final tempDir = Directory.systemTemp.createTempSync('qust_update_test_');
      try {
        final oldApk = File('${tempDir.path}/QustSchedule_v1.0.0-arm64-v8a.apk')
          ..writeAsStringSync('test-old-content');
        final sameApk = File(
          '${tempDir.path}/QustSchedule_v1.2.2-arm64-v8a.apk',
        )..writeAsStringSync('test-same-content');
        final newerApk = File(
          '${tempDir.path}/QustSchedule_v9.9.9-arm64-v8a.apk',
        )..writeAsStringSync('test-newer-content');
        final partFile = File('${tempDir.path}/QustSchedule_v1.2.3.apk.part0')
          ..writeAsStringSync('test-part');
        final unrelated = File('${tempDir.path}/other_app.apk')
          ..writeAsStringSync('unrelated');

        final deleted = await UpdateService.cleanOldUpdateFiles(
          currentVersion: '1.2.2',
          targetDirectory: tempDir,
        );
        expect(deleted, equals(3));
        expect(await oldApk.exists(), isFalse);
        expect(await sameApk.exists(), isFalse);
        expect(await partFile.exists(), isFalse);
        expect(await newerApk.exists(), isTrue);
        expect(await unrelated.exists(), isTrue);
      } finally {
        tempDir.deleteSync(recursive: true);
      }
    });

    test(
      'UpdateService.cleanOldUpdateFiles 异步清理过期产物与 .part 碎片并保留当前版本',
      () async {
        final dir = await Directory.systemTemp.createTemp(
          'boost_update_clean_',
        );
        try {
          final oldApk = File('${dir.path}/QustSchedule_1.4.0.apk')
            ..writeAsStringSync('old');
          final currentExe = File('${dir.path}/QustSchedule_1.5.0.exe')
            ..writeAsStringSync('cur');
          final newerExe = File('${dir.path}/QustSchedule_1.6.0.exe')
            ..writeAsStringSync('new');
          final partFile = File('${dir.path}/QustSchedule_1.6.0.exe.part')
            ..writeAsStringSync('part');

          final deleted = await UpdateService.cleanOldUpdateFiles(
            currentVersion: '1.5.0',
            targetDirectory: dir,
          );

          expect(deleted, 3);
          expect(oldApk.existsSync(), isFalse);
          expect(currentExe.existsSync(), isFalse);
          expect(partFile.existsSync(), isFalse);
          expect(newerExe.existsSync(), isTrue);
        } finally {
          if (dir.existsSync()) {
            await dir.delete(recursive: true);
          }
        }
      },
    );

    test('产物大小、下载进度格式化与 Windows 架构产物智能匹配（安装版 vs 便携版）', () {
      const a1 = ReleaseAsset(
        name: 'a',
        downloadUrl: '',
        size: 1024,
        contentType: '',
      );
      expect(a1.formattedSize, equals('1.0 KB'));

      const a2 = ReleaseAsset(
        name: 'b',
        downloadUrl: '',
        size: 18 * 1024 * 1024 + 512 * 1024,
        contentType: '',
      );
      expect(a2.formattedSize, equals('18.5 MB'));

      const p = DownloadProgress(
        receivedBytes: 5 * 1024 * 1024,
        totalBytes: 10 * 1024 * 1024,
        speedBytesPerSec: 2.5 * 1024 * 1024,
      );
      expect(p.percentage, equals(50));
      expect(p.formattedSpeed, equals('2.5 MB/s'));
      expect(p.formattedReceived, equals('5.0 MB'));
      expect(p.formattedTotal, equals('10.0 MB'));

      const setupAsset = ReleaseAsset(
        name: 'QustSchedule_v1.3.0-windows-x64-setup.exe',
        downloadUrl: 'https://example.com/setup.exe',
        size: 20 * 1024 * 1024,
        contentType: '',
      );
      const zipAsset = ReleaseAsset(
        name: 'QustSchedule_v1.3.0-windows-x64.zip',
        downloadUrl: 'https://example.com/portable.zip',
        size: 22 * 1024 * 1024,
        contentType: '',
      );
      final assets = [setupAsset, zipAsset];
      expect(
        UpdateService.findTargetAsset(assets, isPortable: true),
        equals(zipAsset),
      );
      expect(
        UpdateService.findTargetAsset(assets, isPortable: false),
        equals(setupAsset),
      );
    });
  });

  group('更新偏好设置与自动重试', () {
    test('默认代理配置、旧字段反序列化兼容与自定义代理增删持久化', () async {
      final prefs = Preferences.inMemory();
      expect(prefs.selectedUpdateProxy, equals('https://gh-proxy.org'));
      expect(prefs.customUpdateProxies, isEmpty);
      expect(
        prefs.allUpdateProxies,
        equals([
          'https://gh-proxy.org',
          'https://axisnow.gh-proxy.org',
          'https://gh-proxy.com',
        ]),
      );
      expect(prefs.autoCheckUpdate, isTrue);
      expect(
        Preferences.decode('{"ignoredUpdateVersion": "1.3.0"}').autoCheckUpdate,
        isTrue,
      );
      expect(
        Preferences.decode('{"selectedUpdateProxy": ""}').selectedUpdateProxy,
        isEmpty,
      );
      expect(
        Preferences.decode(
          '{"updateProxyUrl": " https://legacy-proxy.example "}',
        ).selectedUpdateProxy,
        equals('https://legacy-proxy.example'),
      );
      expect(
        Preferences.decode(
          '{"selectedUpdateProxy": "https://new-proxy.example", "updateProxyUrl": "https://legacy-proxy.example"}',
        ).selectedUpdateProxy,
        equals('https://new-proxy.example'),
      );
      expect(
        Preferences.decode(
          '{"selectedUpdateProxy": "", "updateProxyUrl": "https://legacy-proxy.example"}',
        ).selectedUpdateProxy,
        isEmpty,
      );
      expect(
        Preferences.decode(
          '{"selectedUpdateProxy": 123, "updateProxyUrl": " https://legacy-proxy.example "}',
        ).selectedUpdateProxy,
        equals('https://legacy-proxy.example'),
      );

      final model = AppModel(preferences: prefs);
      addTearDown(model.dispose);
      int prefsNotified = 0;
      model.prefs.prefsNotifier.addListener(() => prefsNotified++);

      await model.prefs.addCustomUpdateProxy('https://ghproxy.net');
      expect(model.prefs.customUpdateProxies, equals(['https://ghproxy.net']));
      expect(prefsNotified, greaterThan(0));

      await model.prefs.setSelectedUpdateProxy('https://ghproxy.net');
      expect(model.prefs.selectedUpdateProxy, equals('https://ghproxy.net'));

      await model.prefs.removeCustomUpdateProxy('https://ghproxy.net');
      expect(model.prefs.customUpdateProxies, isEmpty);

      await model.prefs.setAutoCheckUpdate(false);
      expect(model.prefs.autoCheckUpdate, isFalse);
    });
  });

  group('更新界面交互 (Update UI Widgets)', () {
    testWidgets('更新对话框渲染版本、大小、过滤 CI 表格的 Markdown 日志与操作按钮并支持关闭', (tester) async {
      const asset = ReleaseAsset(
        name: 'QustSchedule_v1.2.3-arm64-v8a.apk',
        downloadUrl: 'https://example.com/app.apk',
        size: 19 * 1024 * 1024,
        contentType: 'application/vnd.android.package-archive',
      );

      const release = ReleaseInfo(
        tagName: 'v1.2.3',
        version: '1.2.3',
        name: '青科课表通 v1.2.3',
        body: '''
### 新增
- 增加关于页面与**全新**检查更新

### 优化
- 提升下载速度

## 📥 根据你的操作系统下载
| OS | 下载 | 使用加速代理下载 |
|:--|:--|:--|
| **安卓** | [下载](https://example.com) |
''',
        publishedAt: null,
        assets: [asset],
        htmlUrl:
            'https://github.com/fangzi2006/QustSchedule/releases/tag/v1.2.3',
      );

      const updateResult = UpdateCheckResult(
        status: UpdateStatus.hasUpdate,
        release: release,
        targetAsset: asset,
        currentArchName: 'Android (arm64-v8a)',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showUpdateDialog(
                context,
                updateResult: updateResult,
                proxyPrefix: 'https://gh-proxy.com',
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      expect(find.text('发现新版本 v1.2.3'), findsOneWidget);
      expect(find.textContaining('19.0 MB'), findsOneWidget);
      expect(find.textContaining('Android (arm64-v8a)'), findsOneWidget);
      expect(find.text('新增'), findsOneWidget);
      expect(find.text('优化'), findsOneWidget);
      expect(find.textContaining('增加关于页面与全新检查更新'), findsOneWidget);
      expect(find.textContaining('提升下载速度'), findsOneWidget);

      expect(find.textContaining('根据你的操作系统下载'), findsNothing);
      expect(find.textContaining('| OS |'), findsNothing);
      expect(find.textContaining('历史版本'), findsNothing);
      expect(find.text('忽略此版'), findsNothing);

      expect(find.text('稍后再说'), findsNothing);
      expect(find.byTooltip('稍后再说'), findsOneWidget);
      expect(find.byIcon(Icons.close_rounded), findsOneWidget);
      expect(find.text('浏览器下载'), findsOneWidget);
      expect(find.text('立即更新'), findsOneWidget);

      final browserRect = tester.getRect(
        find.widgetWithText(TactileActionButton, '浏览器下载'),
      );
      final updateRect = tester.getRect(
        find.widgetWithText(TactileActionButton, '立即更新'),
      );
      expect(browserRect.right, lessThan(updateRect.left));

      await tester.tap(find.byTooltip('稍后再说'));
      await tester.pumpAndSettle();
      expect(find.text('发现新版本 v1.2.3'), findsNothing);
    });

    testWidgets('极窄屏与超大字体下更新弹窗操作按钮自动换行不溢出，无对应架构产物时展示友好提示', (tester) async {
      tester.view.physicalSize = const Size(300, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const asset = ReleaseAsset(
        name: 'qustschedule-arm64-v8a-release.apk',
        downloadUrl: 'https://example.com/app.apk',
        size: 1024 * 1024 * 10,
        contentType: 'application/vnd.android.package-archive',
      );
      const release = ReleaseInfo(
        tagName: 'v1.2.3',
        version: '1.2.3',
        name: '青科课表通 v1.2.3',
        body: '测试更新日志',
        publishedAt: null,
        assets: [asset],
        htmlUrl: 'https://example.com/release',
      );

      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(1.8)),
            child: child!,
          ),
          home: Builder(
            builder: (context) => Column(
              children: <Widget>[
                ElevatedButton(
                  onPressed: () => showUpdateDialog(
                    context,
                    updateResult: const UpdateCheckResult(
                      status: UpdateStatus.hasUpdate,
                      release: release,
                      targetAsset: asset,
                      currentArchName: 'Android (arm64-v8a)',
                    ),
                    proxyPrefix: 'https://gh-proxy.com',
                  ),
                  child: const Text('OpenWithAsset'),
                ),
                ElevatedButton(
                  onPressed: () => showUpdateDialog(
                    context,
                    updateResult: const UpdateCheckResult(
                      status: UpdateStatus.hasUpdate,
                      release: release,
                      targetAsset: null,
                      currentArchName: 'Windows (x64)',
                    ),
                    proxyPrefix: '',
                  ),
                  child: const Text('OpenNoAsset'),
                ),
              ],
            ),
          ),
        ),
      );

      await tester.tap(find.text('OpenWithAsset'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final browserRect = tester.getRect(
        find.widgetWithText(TactileActionButton, '浏览器下载'),
      );
      final updateRect = tester.getRect(
        find.widgetWithText(TactileActionButton, '立即更新'),
      );
      expect(browserRect.bottom, lessThanOrEqualTo(updateRect.top));
      await tester.tap(find.byTooltip('稍后再说'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('OpenNoAsset'));
      await tester.pumpAndSettle();
      expect(find.textContaining('暂未匹配到直接升级安装包'), findsOneWidget);
      expect(find.text('前往 Release 页面'), findsOneWidget);
      await tester.tap(find.text('知道了'));
      await tester.pumpAndSettle();
    });

    testWidgets('下载进度弹窗生命周期安全，取消后关闭弹窗', (tester) async {
      const asset = ReleaseAsset(
        name: 'test_app.apk',
        downloadUrl: 'https://example.com/test_app.apk',
        size: 10 * 1024 * 1024,
        contentType: '',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showDownloadProgressDialog(
                context,
                asset: asset,
                selectedProxy: 'https://gh-proxy.com',
              ),
              child: const Text('Download'),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Download'));
      await tester.pump();

      expect(find.text('正在下载更新'), findsOneWidget);
      expect(find.text('test_app.apk'), findsOneWidget);
      expect(find.text('取消下载'), findsOneWidget);

      await tester.tap(find.text('取消下载'));
      await tester.pumpAndSettle();
      expect(find.text('正在下载更新'), findsNothing);
    });

    testWidgets('更新代理管理页与关于页面呈现并支持选择节点、新增自定义代理', (tester) async {
      tester.view.physicalSize = const Size(800, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final model = AppModel(preferences: Preferences.inMemory());
      addTearDown(model.dispose);

      await tester.pumpWidget(MaterialApp(home: AboutPage(model: model)));
      expect(find.text('关于青科课表通'), findsOneWidget);
      expect(find.text('检查更新'), findsOneWidget);
      expect(find.text('更新日志'), findsOneWidget);
      expect(find.text('更新代理设置'), findsOneWidget);
      expect(find.text('调试信息'), findsOneWidget);
      expect(find.text('开源许可'), findsOneWidget);
      expect(find.text('开源协议'), findsOneWidget);
      expect(find.text('项目主页与源码'), findsOneWidget);

      await tester.pumpWidget(MaterialApp(home: UpdateProxyPage(model: model)));
      expect(find.text('更新代理设置'), findsOneWidget);
      expect(find.text('主加速节点(默认推荐)'), findsOneWidget);
      expect(find.text('直连'), findsOneWidget);

      await tester.tap(find.text('直连'));
      await tester.pumpAndSettle();
      expect(model.prefs.selectedUpdateProxy, isEmpty);

      await tester.tap(find.text('新增自定义代理'));
      await tester.pumpAndSettle();
      expect(find.text('新增加速代理'), findsOneWidget);
      await tester.enterText(
        find.byType(TextField),
        'https://mirror.ghproxy.com',
      );
      await tester.tap(find.text('添加'));
      await tester.pumpAndSettle();

      expect(
        model.prefs.customUpdateProxies,
        contains('https://mirror.ghproxy.com'),
      );
      expect(find.text('https://mirror.ghproxy.com'), findsOneWidget);
    });
  });

  group('统一更新流程与后台下载 (UpdateFlowController & 课表顶栏)', () {
    testWidgets('单弹窗禁止点空白关闭，支持后台下载收起/重开恢复、取消回到预览与失败重试恢复', (tester) async {
      final service = _MockDownloadUpdateService();
      final tempDir = Directory.systemTemp.createTempSync('update_flow_test');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final fakeApk = File('${tempDir.path}/app.apk')..writeAsStringSync('apk');

      final controller = UpdateFlowController(
        updateService: service,
        gateway: FakeUpdaterGateway(),
      );
      addTearDown(controller.dispose);

      const asset = ReleaseAsset(
        name: 'qustschedule-setup.exe',
        downloadUrl: 'https://example.com/setup.exe',
        size: 1024 * 1024 * 12,
        contentType: 'application/octet-stream',
      );
      const release = ReleaseInfo(
        tagName: 'v1.6.0',
        version: '1.6.0',
        name: 'v1.6.0',
        body: '新功能',
        publishedAt: null,
        assets: [asset],
        htmlUrl: 'https://example.com/release',
      );
      controller.setAvailableUpdate(
        result: const UpdateCheckResult(
          status: UpdateStatus.hasUpdate,
          release: release,
          targetAsset: asset,
          currentArchName: 'Windows (x64)',
        ),
        selectedProxy: 'https://gh-proxy.com',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () =>
                    showUpdateDialog(context, controller: controller),
                child: const Text('OpenUpdate'),
              ),
            ),
          ),
        ),
      );

      // 1. 打开弹窗，点击空白不关闭
      await tester.tap(find.text('OpenUpdate'));
      await tester.pumpAndSettle();
      expect(find.text('发现新版本 v1.6.0'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(find.text('发现新版本 v1.6.0'), findsOneWidget);

      // 2. 点击「立即更新」进入下载，再点「后台下载」收起弹窗但任务继续
      await tester.tap(find.text('立即更新'));
      await tester.pump();
      expect(controller.stage, UpdateFlowStage.downloading);
      await tester.tap(find.text('后台下载'));
      await tester.pumpAndSettle();
      expect(find.text('正在下载更新'), findsNothing);
      expect(service.lastToken?.isCancelled, isFalse);

      // 3. 重开弹窗恢复进度，点击「取消下载」回到预览
      await tester.tap(find.text('OpenUpdate'));
      await tester.pump();
      service.emitProgress(500, 1000);
      await tester.pump();
      expect(find.text('50%'), findsOneWidget);

      await tester.tap(find.text('取消下载'));
      await tester.pumpAndSettle();
      expect(service.lastToken?.isCancelled, isTrue);
      expect(controller.stage, UpdateFlowStage.available);
      expect(find.text('发现新版本 v1.6.0'), findsOneWidget);

      // 4. 再次启动下载，模拟出错后点「重试下载」并完成
      await tester.tap(find.text('立即更新'));
      await tester.pump();
      service.completeError(Exception('network timeout'));
      await tester.pumpAndSettle();
      expect(controller.stage, UpdateFlowStage.error);
      expect(find.text('下载出错'), findsOneWidget);

      await tester.tap(find.text('重试下载'));
      await tester.pump();
      expect(controller.stage, UpdateFlowStage.downloading);
      service.completeSuccess(fakeApk);
      await tester.pumpAndSettle();
      expect(controller.stage, UpdateFlowStage.readyToInstall);
      expect(find.text('下载完成'), findsOneWidget);
    });

    testWidgets('课表页顶栏更新入口随状态展示，且后台下载完成触发悬浮提示', (tester) async {
      final service = _MockDownloadUpdateService();
      final tempDir = Directory.systemTemp.createTempSync('update_bar_test');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final fakeApk = File('${tempDir.path}/app.apk')..writeAsStringSync('apk');

      final flow = UpdateFlowController(
        updateService: service,
        gateway: FakeUpdaterGateway(),
      );
      final model = AppModel(
        preferences: Preferences.inMemory(),
        updateFlow: flow,
      );
      addTearDown(model.dispose);
      model.hydrateForTest(schedule: sampleSchedule('2026-2027-1'));

      await tester.pumpWidget(MaterialApp(home: HomeShell(model: model)));
      await tester.pump();

      const updateButtonKey = ValueKey<String>('schedule-update-button');
      expect(find.byKey(updateButtonKey), findsNothing);

      const asset = ReleaseAsset(
        name: 'app.apk',
        downloadUrl: 'https://example.com/app.apk',
        size: 1024,
        contentType: 'application/vnd.android.package-archive',
      );
      const release = ReleaseInfo(
        tagName: 'v1.6.0',
        version: '1.6.0',
        name: 'v1.6.0',
        body: '新版本说明',
        publishedAt: null,
        assets: [asset],
        htmlUrl: '',
      );
      flow.setAvailableUpdate(
        result: const UpdateCheckResult(
          status: UpdateStatus.hasUpdate,
          release: release,
          targetAsset: asset,
        ),
        selectedProxy: '',
      );
      await tester.pump();

      expect(find.byKey(updateButtonKey), findsOneWidget);
      final updateRect = tester.getRect(find.byKey(updateButtonKey));
      final refreshRect = tester.getRect(
        find.widgetWithIcon(IconButton, Icons.refresh_rounded),
      );
      expect(updateRect.right, lessThanOrEqualTo(refreshRect.left));

      await tester.tap(find.byKey(updateButtonKey));
      await tester.pumpAndSettle();
      await tester.tap(find.text('立即更新'));
      await tester.pump();
      await tester.tap(find.text('后台下载'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('正在下载更新'), findsNothing);
      expect(find.byKey(updateButtonKey), findsOneWidget);
      expect(find.byIcon(Icons.arrow_downward_rounded), findsOneWidget);

      service.completeSuccess(fakeApk);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(flow.stage, UpdateFlowStage.readyToInstall);
      expect(find.text('新版本 v1.6.0 下载完成'), findsOneWidget);
      expect(find.text('立即安装'), findsOneWidget);
      expect(find.byIcon(Icons.download_done_rounded), findsOneWidget);
    });
  });

  group('SHA256 校验与 Windows 更新脚本', () {
    test('parseSha256Sums 解析与 fetchExpectedSha256 远端拉取及下载透传', () async {
      const sumA =
          '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
      const sumB =
          'ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789';
      const content =
          '# comment\n'
          '$sumA  ./QustSchedule-v1.0.0-arm64-v8a.apk\n'
          '$sumB *QustSchedule-v1.0.0-windows.zip\n'
          'invalid-line\n';

      final parsed = UpdateService.parseSha256Sums(content);
      expect(parsed['QustSchedule-v1.0.0-arm64-v8a.apk'], sumA);
      expect(parsed['QustSchedule-v1.0.0-windows.zip'], sumB.toLowerCase());
      expect(parsed.length, 2);

      final prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = prevOverrides);

      const digest =
          '2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824';
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((req) async {
        if (req.uri.path == '/SHA256SUMS') {
          req.response.statusCode = HttpStatus.ok;
          req.response.write('$digest  ./target.apk\n');
        } else {
          req.response.statusCode = HttpStatus.notFound;
        }
        await req.response.close();
      });

      final baseUrl = 'http://127.0.0.1:${server.port}';
      final service = UpdateService();
      addTearDown(service.dispose);

      const targetAsset = ReleaseAsset(
        name: 'target.apk',
        downloadUrl: 'https://example.com/target.apk',
        size: 5,
        contentType: 'application/vnd.android.package-archive',
      );
      final release = ReleaseInfo(
        tagName: 'v1.0.0',
        version: '1.0.0',
        name: 'v1.0.0',
        body: '',
        publishedAt: null,
        assets: [
          targetAsset,
          ReleaseAsset(
            name: 'SHA256SUMS',
            downloadUrl: '$baseUrl/SHA256SUMS',
            size: 80,
            contentType: 'text/plain',
          ),
        ],
        htmlUrl: '',
      );

      final actual = await service.fetchExpectedSha256(
        release: release,
        targetAsset: targetAsset,
      );
      expect(actual, digest);

      // UpdateFlowController 下载时向服务传递预期 SHA256
      final mockService = _MockDownloadUpdateService(resolvedSha256: digest);
      final flow = UpdateFlowController(
        updateService: mockService,
        gateway: FakeUpdaterGateway(),
      );
      addTearDown(flow.dispose);
      flow.setAvailableUpdate(
        result: const UpdateCheckResult(
          status: UpdateStatus.hasUpdate,
          release: ReleaseInfo(
            tagName: 'v1.6.0',
            version: '1.6.0',
            name: 'v1.6.0',
            body: '',
            publishedAt: null,
            assets: [targetAsset],
            htmlUrl: '',
          ),
          targetAsset: targetAsset,
        ),
        selectedProxy: '',
      );

      final future = flow.startDownload();
      await Future<void>.delayed(Duration.zero);
      expect(mockService.lastExpectedSha256, digest);

      final tmpFile = File('${Directory.systemTemp.path}/dummy_sha_test.apk')
        ..writeAsBytesSync(const <int>[1, 2, 3]);
      addTearDown(() {
        if (tmpFile.existsSync()) tmpFile.deleteSync();
      });
      mockService.completeSuccess(tmpFile);
      await future;
    });

    test('Windows 便携版/安装版更新脚本、隐藏 VBS 启动器生成与遗留文件清理', () async {
      final portable = AppInstaller.buildWindowsPortableScript(
        exeName: 'qustschedule.exe',
        processId: 4321,
      );
      expect(portable.codeUnits.every((c) => c < 128), isTrue);
      expect(portable, contains('tasklist /FI "PID eq 4321" /FO CSV /NH'));
      expect(portable, contains('if not errorlevel 8'));
      expect(portable, contains('rd /s /q ".update_staging"'));
      expect(portable, contains('start "" "qustschedule.exe"'));
      expect(portable, contains(AppInstaller.portableVbsFileName));
      expect(portable, contains('del /f /q "%~f0"'));

      final setup = AppInstaller.buildWindowsSetupLauncherScript(
        setupFileName: 'QustSchedule_v1.6.0-windows-x64-setup.exe',
        processId: 9876,
      );
      expect(setup.codeUnits.every((c) => c < 128), isTrue);
      expect(setup, contains('tasklist /FI "PID eq 9876" /FO CSV /NH'));
      expect(setup, contains('/VERYSILENT'));
      expect(setup, contains('/AUTOSTART=1'));
      expect(setup, contains(AppInstaller.setupVbsFileName));

      final vbs = AppInstaller.buildHiddenVbsLauncher(
        AppInstaller.portableCmdFileName,
      );
      expect(vbs, contains(r'cmd.exe /c """""'));
      expect(vbs, contains(r'"\qustschedule_updater.cmd"'));
      expect(vbs, isNot(contains(r'\\qustschedule_updater.cmd')));
      expect(vbs, endsWith('0, False'));

      final sandbox = Directory.systemTemp.createTempSync('qust_cleanup_test_');
      addTearDown(() {
        if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
      });
      final appDir = Directory('${sandbox.path}/app')..createSync();
      final tempDir = Directory('${sandbox.path}/temp')..createSync();

      final files = <File>[
        File('${appDir.path}/${AppInstaller.portableCmdFileName}'),
        File('${appDir.path}/${AppInstaller.portableVbsFileName}'),
        File('${tempDir.path}/${AppInstaller.setupCmdFileName}'),
        File('${tempDir.path}/${AppInstaller.setupVbsFileName}'),
      ];
      for (final f in files) {
        f.writeAsStringSync('stub');
      }
      final staging = Directory('${appDir.path}/.update_staging')..createSync();
      File('${staging.path}/qustschedule.exe').writeAsStringSync('bin');

      await AppInstaller.cleanLegacyUpdaterScriptAsync(
        appDir: appDir,
        tempDir: tempDir,
      );

      for (final f in files) {
        expect(f.existsSync(), isFalse);
      }
      expect(staging.existsSync(), isFalse);
    });

    test('cleanOldUpdateFiles 保护活跃下载中的 .part 分片，并清洗路径穿越与 .cmd 特殊字符', () async {
      final sandbox = Directory.systemTemp.createTempSync('qust_active_part_');
      addTearDown(() {
        if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
      });
      final activeTarget = '${sandbox.path}/QustSchedule_v2.0.0-arm64-v8a.apk';
      final activePart = File('$activeTarget.part0')..writeAsStringSync('busy');
      final stalePart = File(
        '${sandbox.path}/QustSchedule_v1.5.0-arm64-v8a.apk.part0',
      )..writeAsStringSync('stale');

      UpdateService.debugRegisterActiveDownloadForTest(activeTarget);
      try {
        final deleted = await UpdateService.cleanOldUpdateFiles(
          currentVersion: '1.6.1',
          targetDirectory: sandbox,
        );
        expect(deleted, 1);
        expect(activePart.existsSync(), isTrue);
        expect(stalePart.existsSync(), isFalse);
      } finally {
        UpdateService.debugUnregisterActiveDownloadForTest(activeTarget);
      }

      // asset.name 路径穿越清洗
      expect(
        UpdateService.sanitizeAssetFileName('../../QustSchedule_v2.0.0.apk'),
        'QustSchedule_v2.0.0.apk',
      );
      expect(
        () => UpdateService.sanitizeAssetFileName('..'),
        throwsArgumentError,
      );

      // Windows .cmd 参数转义与命令注入拦截
      expect(AppInstaller.escapeWindowsCmdArg('setup%1.exe'), 'setup%%1.exe');
      expect(
        () => AppInstaller.escapeWindowsCmdArg('a.exe & calc.exe'),
        throwsArgumentError,
      );
      expect(
        () => AppInstaller.escapeWindowsCmdArg(r'..\evil.exe'),
        throwsArgumentError,
      );
    });
  });

  group('并发分片取消、句柄关闭与流超时回归', () {
    test('任一分片异常时立即取消其余挂起分片、关闭句柄清理 .part 并安全回退单流下载', () async {
      final prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = prevOverrides);

      const totalSize = 64 * 1024;
      final payload = Uint8List.fromList(
        List<int>.generate(totalSize, (i) => i & 0xff),
      );
      final expectedSha = sha256.convert(payload).toString();

      final tempDir = Directory.systemTemp.createTempSync('qust_chunk_fb_');
      final openStalledResponses = <HttpResponse>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        await server.close(force: true);
        for (final res in openStalledResponses) {
          try {
            await res.close().timeout(const Duration(milliseconds: 100));
          } catch (_) {}
        }
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });

      var rangeRequestCount = 0;
      var singleStreamCount = 0;
      server.listen((req) async {
        final range = req.headers.value(HttpHeaders.rangeHeader);
        if (range == 'bytes=0-0') {
          req.response.statusCode = HttpStatus.partialContent;
          req.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes 0-0/$totalSize',
          );
          req.response.add(<int>[payload[0]]);
          await req.response.close();
          return;
        }
        if (range != null) {
          final index = rangeRequestCount++;
          if (index == 0) {
            // 第一个分片写入少量数据后返回 500 失败（或连接失败），触发快速失败
            req.response.statusCode = HttpStatus.internalServerError;
            await req.response.close();
            return;
          }
          // 其余分片返回 206 并回传匹配的 Content-Range 后挂起不关闭，模拟慢连接阻塞
          req.response.statusCode = HttpStatus.partialContent;
          req.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes ${range.substring('bytes='.length)}/$totalSize',
          );
          req.response.add(<int>[1, 2, 3]);
          await req.response.flush();
          openStalledResponses.add(req.response);
          return;
        }

        // 回退到单线程全量下载
        singleStreamCount++;
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.contentLength = totalSize;
        req.response.add(payload);
        await req.response.close();
      });

      final service = UpdateService(
        downloadConnectTimeoutOverride: const Duration(seconds: 3),
        downloadIdleTimeoutOverride: const Duration(seconds: 3),
        minChunkingBytesOverride: totalSize,
      );
      addTearDown(service.dispose);
      final asset = ReleaseAsset(
        name: 'QustSchedule_test.apk',
        downloadUrl: 'http://${server.address.address}:${server.port}/pkg.apk',
        size: totalSize,
        contentType: 'application/vnd.android.package-archive',
      );

      final sw = Stopwatch()..start();
      final out = await service.downloadAssetWithFallback(
        asset: asset,
        selectedProxy: '',
        expectedSha256: expectedSha,
        targetDirectory: tempDir,
        onProgress: (_) {},
      );
      sw.stop();

      expect(sw.elapsed, lessThan(const Duration(seconds: 5)));
      expect(singleStreamCount, 1);
      expect(await out.readAsBytes(), payload);
      final leftoverParts = tempDir
          .listSync()
          .where((e) => e.path.contains('.part'))
          .toList();
      expect(leftoverParts, isEmpty);
    });

    test('外部取消并发分片下载时立即终止所有挂起分片并清理 .part 文件', () async {
      final prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = prevOverrides);

      const totalSize = 64 * 1024;
      final tempDir = Directory.systemTemp.createTempSync('qust_chunk_cancel_');
      final openStalledResponses = <HttpResponse>[];
      final chunkStarted = Completer<void>();
      var chunkWorkers = 0;
      var fallbackSingleCount = 0;

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        await server.close(force: true);
        for (final res in openStalledResponses) {
          try {
            await res.close().timeout(const Duration(milliseconds: 100));
          } catch (_) {}
        }
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });

      server.listen((req) async {
        final range = req.headers.value(HttpHeaders.rangeHeader);
        if (range == 'bytes=0-0') {
          req.response.statusCode = HttpStatus.partialContent;
          req.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes 0-0/$totalSize',
          );
          req.response.add(<int>[0]);
          await req.response.close();
          return;
        }
        if (range != null) {
          chunkWorkers++;
          req.response.statusCode = HttpStatus.partialContent;
          req.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes ${range.substring('bytes='.length)}/$totalSize',
          );
          req.response.add(List<int>.filled(64, 7));
          await req.response.flush();
          openStalledResponses.add(req.response);
          if (chunkWorkers == UpdateService.maxConcurrentChunks &&
              !chunkStarted.isCompleted) {
            chunkStarted.complete();
          }
          return;
        }
        fallbackSingleCount++;
        req.response.statusCode = HttpStatus.ok;
        await req.response.close();
      });

      final service = UpdateService(
        downloadConnectTimeoutOverride: const Duration(seconds: 3),
        downloadIdleTimeoutOverride: const Duration(seconds: 3),
        minChunkingBytesOverride: totalSize,
      );
      addTearDown(service.dispose);
      final token = CancelToken();
      final asset = ReleaseAsset(
        name: 'QustSchedule_cancel.apk',
        downloadUrl: 'http://${server.address.address}:${server.port}/pkg.apk',
        size: totalSize,
        contentType: 'application/vnd.android.package-archive',
      );

      final future = service.downloadAssetWithFallback(
        asset: asset,
        selectedProxy: '',
        cancelToken: token,
        targetDirectory: tempDir,
        onProgress: (_) {},
      );

      await chunkStarted.future.timeout(const Duration(seconds: 5));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      token.cancel();

      await expectLater(future, throwsException);
      expect(fallbackSingleCount, 0);
      final leftoverParts = tempDir
          .listSync()
          .where((e) => e.path.contains('.part'))
          .toList();
      expect(leftoverParts, isEmpty);
    });

    test('分片 Content-Range 错位回退单连接；代理返回 200 HTML 拦截页时拒绝落盘', () async {
      final prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = prevOverrides);

      const totalSize = 64 * 1024;
      final payload = Uint8List.fromList(
        List<int>.generate(totalSize, (i) => (i * 19 + 5) & 0xFF),
      );
      final tempDir = Directory.systemTemp.createTempSync('qust_cr_guard_');
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        await server.close(force: true);
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });

      var fallbackSingleCount = 0;
      server.listen((req) async {
        if (req.uri.path == '/html.apk') {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType.html;
          req.response.write('<html><body>Blocked by proxy</body></html>');
          await req.response.close();
          return;
        }
        final range = req.headers.value(HttpHeaders.rangeHeader);
        if (range == 'bytes=0-0') {
          req.response.statusCode = HttpStatus.partialContent;
          req.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes 0-0/$totalSize',
          );
          req.response.add(<int>[payload[0]]);
          await req.response.close();
          return;
        }
        if (range != null) {
          // 故意返回错位 Content-Range（长度与切片无关），必须触发单连接回退而非合并损坏包
          req.response.statusCode = HttpStatus.partialContent;
          req.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes 0-10/$totalSize',
          );
          req.response.add(List<int>.filled(11, 0));
          await req.response.close();
          return;
        }
        fallbackSingleCount++;
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.contentLength = totalSize;
        req.response.add(payload);
        await req.response.close();
      });

      final service = UpdateService(
        downloadConnectTimeoutOverride: const Duration(seconds: 3),
        downloadIdleTimeoutOverride: const Duration(seconds: 3),
        minChunkingBytesOverride: totalSize,
      );
      addTearDown(service.dispose);

      // 1. 分片 Content-Range 错位 → 自动回退单线程拿到完整有效包
      final okOut = await service.downloadAssetWithFallback(
        asset: ReleaseAsset(
          name: 'QustSchedule_cr.apk',
          downloadUrl:
              'http://${server.address.address}:${server.port}/pkg.apk',
          size: totalSize,
          contentType: 'application/vnd.android.package-archive',
        ),
        selectedProxy: '',
        targetDirectory: tempDir,
        onProgress: (_) {},
      );
      expect(fallbackSingleCount, 1);
      expect(await okOut.readAsBytes(), payload);

      // 2. 代理返回 200 HTML 拦截页（即便无 SHA-256）→ 拒绝接收并抛错
      await expectLater(
        service.downloadAssetWithFallback(
          asset: ReleaseAsset(
            name: 'QustSchedule_html.apk',
            downloadUrl:
                'http://${server.address.address}:${server.port}/html.apk',
            size: totalSize,
            contentType: 'application/vnd.android.package-archive',
          ),
          selectedProxy: '',
          targetDirectory: tempDir,
          onProgress: (_) {},
        ),
        throwsException,
      );
    });

    test('checkForUpdatesWithFallback 在 200 响应体读取挂起时触发 .join().timeout 并回退下一节点', () async {
      final prevOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = prevOverrides);

      final openResponses = <HttpResponse>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        for (final res in openResponses) {
          try {
            await res.close();
          } catch (_) {}
        }
        await server.close(force: true);
      });

      final releaseJson = jsonEncode(<String, Object?>{
        'tag_name': 'v9.9.9',
        'name': 'v9.9.9',
        'body': 'update',
        'assets': <Map<String, Object?>>[
          <String, Object?>{
            'name': 'QustSchedule-windows-x64.zip',
            'browser_download_url':
                'http://${server.address.address}:${server.port}/good/pkg.zip',
            'size': 128,
            'content_type': 'application/zip',
          },
        ],
        'html_url': 'https://github.com/fangzi2006/QustSchedule',
      });

      var attempts = 0;
      server.listen((req) async {
        attempts++;
        if (req.uri.path.startsWith('/hang/')) {
          req.response.statusCode = HttpStatus.ok;
          req.response.write('{"tag_name":');
          await req.response.flush();
          openResponses.add(req.response);
          return;
        }
        req.response.statusCode = HttpStatus.ok;
        req.response.write(releaseJson);
        await req.response.close();
      });

      final baseRoot = 'http://${server.address.address}:${server.port}';
      final service = UpdateService(
        apiTimeoutOverride: const Duration(milliseconds: 120),
        platformSupportedOverride: true,
      );
      addTearDown(service.dispose);

      // 注意 checkForUpdatesWithFallback 内部会把 api.github.com 拼到 proxy 后
      final result = await service.checkForUpdatesWithFallback(
        currentVersion: '1.0.0',
        selectedProxy: '$baseRoot/hang',
        backupProxies: <String>['$baseRoot/good'],
      );

      expect(attempts, 2);
      expect(result.status, UpdateStatus.hasUpdate);
      expect(result.release?.version, '9.9.9');
    });

    test(
      'fetchExpectedSha256 在 drain/join 超时时回退，且支持 CancelToken 立即中止挂起响应',
      () async {
        final prevOverrides = HttpOverrides.current;
        HttpOverrides.global = null;
        addTearDown(() => HttpOverrides.global = prevOverrides);

        final openResponses = <HttpResponse>[];
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() async {
          for (final res in openResponses) {
            try {
              await res.close();
            } catch (_) {}
          }
          await server.close(force: true);
        });

        final validSha = List<String>.filled(64, 'b').join();
        final bodyStarted = Completer<void>();
        server.listen((req) async {
          final path = req.uri.path;
          if (path.startsWith('/drain_hang/')) {
            req.response.statusCode = HttpStatus.serviceUnavailable;
            req.response.write('busy');
            await req.response.flush();
            openResponses.add(req.response);
            return;
          }
          if (path.startsWith('/join_hang/')) {
            req.response.statusCode = HttpStatus.ok;
            req.response.write('dead');
            await req.response.flush();
            if (!bodyStarted.isCompleted) bodyStarted.complete();
            openResponses.add(req.response);
            return;
          }
          req.response.statusCode = HttpStatus.ok;
          req.response.write('$validSha  QustSchedule.apk\n');
          await req.response.close();
        });

        final baseRoot = 'http://${server.address.address}:${server.port}';
        final service = UpdateService(
          apiTimeoutOverride: const Duration(milliseconds: 120),
        );
        addTearDown(service.dispose);

        const asset = ReleaseAsset(
          name: 'QustSchedule.apk',
          downloadUrl: 'https://example.com/QustSchedule.apk',
          size: 100,
          contentType: 'application/vnd.android.package-archive',
        );
        const release = ReleaseInfo(
          tagName: 'v2.0.0',
          version: '2.0.0',
          name: 'v2.0.0',
          body: '',
          publishedAt: null,
          assets: <ReleaseAsset>[
            asset,
            ReleaseAsset(
              name: 'SHA256SUMS',
              downloadUrl: 'https://example.com/SHA256SUMS',
              size: 64,
              contentType: 'text/plain',
            ),
          ],
          htmlUrl: '',
        );

        // 1. 非 200 drain 超时 + 200 join 超时均能自动回退至健康节点
        final resolved = await service.fetchExpectedSha256(
          release: release,
          targetAsset: asset,
          selectedProxy: '$baseRoot/drain_hang',
          backupProxies: <String>['$baseRoot/join_hang', '$baseRoot/ok'],
        );
        expect(resolved, validSha);

        // 2. CancelToken 可立即打断挂起的 200 流，无需等待长超时
        final slowService = UpdateService(
          apiTimeoutOverride: const Duration(seconds: 10),
        );
        addTearDown(slowService.dispose);
        final token = CancelToken();
        final sw = Stopwatch()..start();
        final cancelledFuture = slowService.fetchExpectedSha256(
          release: release,
          targetAsset: asset,
          selectedProxy: '$baseRoot/join_hang',
          cancelToken: token,
        );
        await bodyStarted.future.timeout(const Duration(seconds: 2));
        token.cancel();
        expect(await cancelledFuture, isNull);
        expect(sw.elapsedMilliseconds, lessThan(2000));
      },
    );

    test(
      'downloadAssetWithFallback 在 probeRes.drain 超时后回退，单流挂起被取消立即退出并删碎片',
      () async {
        final prevOverrides = HttpOverrides.current;
        HttpOverrides.global = null;
        addTearDown(() => HttpOverrides.global = prevOverrides);

        final tempDir = Directory.systemTemp.createTempSync(
          'qust_probe_cancel_',
        );
        addTearDown(() {
          if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
        });

        final openResponses = <HttpResponse>[];
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() async {
          for (final res in openResponses) {
            try {
              await res.close();
            } catch (_) {}
          }
          await server.close(force: true);
        });

        final payload = Uint8List.fromList(
          List<int>.generate(256, (i) => i & 0xff),
        );
        final streamStarted = Completer<void>();

        server.listen((req) async {
          final path = req.uri.path;
          if (path.startsWith('/probe_drain_hang/')) {
            req.response.statusCode = HttpStatus.partialContent;
            req.response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes 0-0/${payload.length}',
            );
            req.response.add(<int>[0]);
            await req.response.flush();
            openResponses.add(req.response);
            return;
          }
          if (path.startsWith('/stream_hang/')) {
            req.response.statusCode = HttpStatus.ok;
            req.response.headers.contentLength = 4096;
            req.response.add(Uint8List(64));
            await req.response.flush();
            if (!streamStarted.isCompleted) streamStarted.complete();
            openResponses.add(req.response);
            return;
          }
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentLength = payload.length;
          req.response.add(payload);
          await req.response.close();
        });

        final baseRoot = 'http://${server.address.address}:${server.port}';

        // 1. probeRes.drain().timeout(...) 触发后正确回退到健康节点下载
        final timeoutService = UpdateService(
          downloadConnectTimeoutOverride: const Duration(milliseconds: 120),
        );
        addTearDown(timeoutService.dispose);
        final downloaded = await timeoutService.downloadAssetWithFallback(
          asset: const ReleaseAsset(
            name: 'QustSchedule_probe.zip',
            downloadUrl: 'https://example.com/pkg.zip',
            size: 256,
            contentType: 'application/zip',
          ),
          selectedProxy: '$baseRoot/probe_drain_hang',
          backupProxies: <String>['$baseRoot/ok'],
          targetDirectory: tempDir,
          onProgress: (_) {},
        );
        expect(downloaded.existsSync(), isTrue);
        expect(downloaded.readAsBytesSync(), orderedEquals(payload));

        // 2. 单流读取挂起时 CancelToken 立即中止（无需等 idle timeout），并清理部分文件
        final idleService = UpdateService(
          downloadIdleTimeoutOverride: const Duration(seconds: 20),
        );
        addTearDown(idleService.dispose);
        final token = CancelToken();
        final sw = Stopwatch()..start();
        final cancelFuture = idleService.downloadAssetWithFallback(
          asset: const ReleaseAsset(
            name: 'QustSchedule_single_cancel.zip',
            downloadUrl: 'https://example.com/pkg.zip',
            size: 4096,
            contentType: 'application/zip',
          ),
          selectedProxy: '$baseRoot/stream_hang',
          cancelToken: token,
          targetDirectory: tempDir,
          onProgress: (_) {},
        );
        await streamStarted.future.timeout(const Duration(seconds: 2));
        await Future<void>.delayed(const Duration(milliseconds: 30));
        token.cancel();
        await expectLater(cancelFuture, throwsException);
        expect(sw.elapsedMilliseconds, lessThan(2000));
        expect(
          File('${tempDir.path}/QustSchedule_single_cancel.zip').existsSync(),
          isFalse,
        );
      },
    );

    testWidgets('UpdateProxyPage 与 TimetableEditPage 弹窗期间页面卸载不触发 setState 异常', (
      tester,
    ) async {
      final model = AppModel(preferences: Preferences.inMemory());
      addTearDown(model.dispose);
      await model.prefs.addCustomUpdateProxy('https://custom-proxy.example');

      final navKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navKey,
          home: const Scaffold(body: SizedBox.shrink()),
        ),
      );

      // 1. UpdateProxyPage._removeProxy 弹窗期间卸载页面后点删除
      final proxyRoute = MaterialPageRoute<void>(
        builder: (_) => UpdateProxyPage(model: model),
      );
      navKey.currentState!.push(proxyRoute);
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('删除'));
      await tester.pumpAndSettle();
      expect(find.text('删除代理'), findsOneWidget);

      navKey.currentState!.removeRoute(proxyRoute);
      await tester.pump();
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(model.prefs.customUpdateProxies, isEmpty);

      // 2. TimetableEditPage 弹出时间轮期间卸载页面后点确定
      final editRoute = MaterialPageRoute<void>(
        builder: (_) => TimetableEditPage(
          model: model,
          timetableId: model.prefs.timetables.first.id,
        ),
      );
      navKey.currentState!.push(editRoute);
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('第 1 节'));
      await tester.tap(find.text('第 1 节'));
      await tester.pumpAndSettle();
      expect(find.text('确定'), findsOneWidget);

      navKey.currentState!.removeRoute(editRoute);
      await tester.pump();
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('UpdateProxyPage 顶栏「测速全部节点」按钮在测速期间转圈防连点，全部完成后恢复', (
      tester,
    ) async {
      final gates = <String, Completer<ProxyTestResult>>{};
      final callCounts = <String, int>{};
      final proxyService = _GatedProxyTestUpdateService(
        onTest: (proxyUrl) {
          callCounts[proxyUrl] = (callCounts[proxyUrl] ?? 0) + 1;
          return gates
              .putIfAbsent(proxyUrl, Completer<ProxyTestResult>.new)
              .future;
        },
      );
      final model = AppModel(
        preferences: Preferences.inMemory(),
        updateFlow: UpdateFlowController(updateService: proxyService),
      );
      addTearDown(model.dispose);

      await tester.pumpWidget(MaterialApp(home: UpdateProxyPage(model: model)));
      await tester.pumpAndSettle();

      final testAllBtn = find.byTooltip('测速全部节点');
      expect(testAllBtn, findsOneWidget);
      await tester.tap(testAllBtn);
      await tester.pump();

      // 测速期间：顶栏显示转圈且按钮禁用防连点，所有节点仅各发起一次测速
      expect(find.byTooltip('正在测速...'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.byType(CircularProgressIndicator),
        ),
        findsOneWidget,
      );
      final appBarBusyBtn = tester.widget<IconButton>(
        find
            .descendant(
              of: find.byType(AppBar),
              matching: find.byType(IconButton),
            )
            .at(1),
      );
      expect(appBarBusyBtn.onPressed, isNull);

      final allUrls = <String>[...model.prefs.allUpdateProxies, ''];
      expect(gates.keys.toSet(), allUrls.toSet());

      // 先完成除最后一个外的所有节点：顶栏仍保持转圈防连点
      for (final url in allUrls.take(allUrls.length - 1)) {
        gates[url]!.complete(
          ProxyTestResult(
            proxyUrl: url,
            isUsable: true,
            latencyMs: 50,
            supportsApi: true,
          ),
        );
      }
      await tester.pump();
      expect(find.byTooltip('正在测速...'), findsOneWidget);

      // 最后一个节点也完成后：顶栏恢复测速图标与可点击态
      final lastUrl = allUrls.last;
      gates[lastUrl]!.complete(
        ProxyTestResult(
          proxyUrl: lastUrl,
          isUsable: true,
          latencyMs: 80,
          supportsApi: true,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byTooltip('测速全部节点'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.byType(CircularProgressIndicator),
        ),
        findsNothing,
      );
      for (final url in allUrls) {
        expect(callCounts[url], 1);
      }
    });
  });

  group('Android 安装分支、平台弹窗差异与代理主机精确匹配', () {
    test('displayProxyName 通过规范 HTTPS 根地址精确匹配预设节点，拒绝伪造端口/协议/路径/用户信息', () {
      expect(displayProxyName(''), '直连');
      expect(displayProxyName('   '), '直连');
      expect(displayProxyName('https://gh-proxy.org'), '主加速节点(默认推荐)');
      expect(displayProxyName('https://gh-proxy.org/'), '主加速节点(默认推荐)');
      expect(displayProxyName('HTTPS://GH-PROXY.ORG'), '主加速节点(默认推荐)');
      expect(displayProxyName('https://gh-proxy.org:443'), '主加速节点(默认推荐)');
      expect(displayProxyName('gh-proxy.org'), '主加速节点(默认推荐)');
      expect(displayProxyName('https://axisnow.gh-proxy.org'), '副加速节点');
      expect(
        displayProxyName('https://gh-proxy.com'),
        '加速主站（最稳定但是部分网络环境下速度较慢）',
      );
      expect(
        displayProxyName('https://evil-gh-proxy.org'),
        'https://evil-gh-proxy.org',
      );
      expect(
        displayProxyName('https://mirror.example.com/gh-proxy.org'),
        'https://mirror.example.com/gh-proxy.org',
      );
      expect(
        displayProxyName('https://gh-proxy.org:8443'),
        'https://gh-proxy.org:8443',
      );
      expect(displayProxyName('http://gh-proxy.org'), 'http://gh-proxy.org');
      expect(
        displayProxyName('https://gh-proxy.org/evil'),
        'https://gh-proxy.org/evil',
      );
      expect(
        displayProxyName('https://evil.com@gh-proxy.org'),
        'https://evil.com@gh-proxy.org',
      );
      expect(
        displayProxyName('https://gh-proxy.org?x=1'),
        'https://gh-proxy.org?x=1',
      );
    });

    test(
      'Android canRequestPackageInstalls 等待期间调用 cancelDownload 不会继续唤起安装',
      () async {
        final tempDir = Directory.systemTemp.createTempSync('cancel_perm_test');
        addTearDown(() {
          if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
        });
        final fakeApk = File('${tempDir.path}/app.apk')
          ..writeAsStringSync('apk');

        const asset = ReleaseAsset(
          name: 'qustschedule-arm64-v8a-release.apk',
          downloadUrl: 'https://example.com/app.apk',
          size: 1024,
          contentType: 'application/vnd.android.package-archive',
        );
        const release = ReleaseInfo(
          tagName: 'v1.6.0',
          version: '1.6.0',
          name: 'v1.6.0',
          body: '',
          publishedAt: null,
          assets: [asset],
          htmlUrl: 'https://example.com/release',
        );

        final permGate = Completer<bool>();
        final gw = _GatedPermissionUpdaterGateway(permGate.future);
        final mock = _MockDownloadUpdateService();
        final flow = UpdateFlowController(
          updateService: mock,
          gateway: gw,
          isAndroid: () => true,
        );
        addTearDown(flow.dispose);

        flow.attachDialog();
        flow.setAvailableUpdate(
          result: const UpdateCheckResult(
            status: UpdateStatus.hasUpdate,
            release: release,
            targetAsset: asset,
          ),
          selectedProxy: '',
        );

        final downloadFuture = flow.startDownload();
        await Future<void>.delayed(Duration.zero);
        mock.completeSuccess(fakeApk);
        await Future<void>.delayed(Duration.zero);

        // 此时正等待 canRequestPackageInstalls()，立即取消下载。
        flow.cancelDownload();
        expect(flow.stage, UpdateFlowStage.available);

        permGate.complete(true);
        await downloadFuture;

        expect(gw.installedFiles, isEmpty);
        expect(flow.stage, UpdateFlowStage.available);
        expect(flow.requestCloseEvent, 0);
      },
    );

    test(
      'executeInstall 旧世代 finally 不得复位新世代的 isTriggeringInstall 并发锁',
      () async {
        final tempDir = Directory.systemTemp.createTempSync('epoch_lock_test');
        addTearDown(() {
          if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
        });
        final fileV1 = File('${tempDir.path}/v1.apk')..writeAsStringSync('v1');
        final fileV2 = File('${tempDir.path}/v2.apk')..writeAsStringSync('v2');

        const assetV1 = ReleaseAsset(
          name: 'app-v1.apk',
          downloadUrl: 'https://example.com/v1.apk',
          size: 1024,
          contentType: 'application/vnd.android.package-archive',
        );
        const releaseV1 = ReleaseInfo(
          tagName: 'v1.6.0',
          version: '1.6.0',
          name: 'v1.6.0',
          body: '',
          publishedAt: null,
          assets: [assetV1],
          htmlUrl: 'https://example.com/v1',
        );
        const assetV2 = ReleaseAsset(
          name: 'app-v2.apk',
          downloadUrl: 'https://example.com/v2.apk',
          size: 1024,
          contentType: 'application/vnd.android.package-archive',
        );
        const releaseV2 = ReleaseInfo(
          tagName: 'v1.7.0',
          version: '1.7.0',
          name: 'v1.7.0',
          body: '',
          publishedAt: null,
          assets: [assetV2],
          htmlUrl: 'https://example.com/v2',
        );

        final permV1Gate = Completer<bool>();
        final installV2Gate = Completer<void>();
        final gw = _StagedUpdaterGateway(
          permissionFutures: <Future<bool>>[
            Future<bool>.value(true), // v1 startDownload
            permV1Gate.future, // v1 executeInstall (epoch 1)
            Future<bool>.value(true), // v2 startDownload
            Future<bool>.value(true), // v2 executeInstall (epoch 2)
          ],
          installFutures: <Future<void>>[installV2Gate.future],
        );
        final mock = _MockDownloadUpdateService();
        final flow = UpdateFlowController(
          updateService: mock,
          gateway: gw,
          isAndroid: () => true,
        );
        addTearDown(flow.dispose);

        // 1. 下载 v1 后进入 executeInstall()（epoch 1 挂起在权限检查）。
        flow.setAvailableUpdate(
          result: const UpdateCheckResult(
            status: UpdateStatus.hasUpdate,
            release: releaseV1,
            targetAsset: assetV1,
          ),
          selectedProxy: '',
        );
        final dl1 = flow.startDownload();
        await Future<void>.delayed(Duration.zero);
        mock.completeSuccess(fileV1);
        await dl1;

        final exec1 = flow.executeInstall();
        await Future<void>.delayed(Duration.zero);
        expect(flow.isTriggeringInstall, isTrue);

        // 2. 切到 v2（epoch 2）并下载完成，发起 v2 的 executeInstall()（挂起在 install）。
        flow.setAvailableUpdate(
          result: const UpdateCheckResult(
            status: UpdateStatus.hasUpdate,
            release: releaseV2,
            targetAsset: assetV2,
          ),
          selectedProxy: '',
        );
        final dl2 = flow.startDownload();
        await Future<void>.delayed(Duration.zero);
        mock.completeSuccess(fileV2);
        await dl2;

        final exec2 = flow.executeInstall();
        await Future<void>.delayed(Duration.zero);
        expect(flow.isTriggeringInstall, isTrue);
        expect(gw.installAttemptFiles, <File>[fileV2]);

        // 3. epoch 1 权限检查此刻才返回：不得把 epoch 2 的 isTriggeringInstall 复位成 false。
        permV1Gate.complete(true);
        expect(await exec1, isFalse);
        expect(flow.isTriggeringInstall, isTrue);

        // 并发再次触发 executeInstall() 仍应被锁拦截，不会重复拉起 install(v2)。
        expect(await flow.executeInstall(), isFalse);
        expect(gw.installAttemptFiles, <File>[fileV2]);

        // 4. epoch 2 正常完成后才释放锁。
        installV2Gate.complete();
        expect(await exec2, isTrue);
        expect(flow.isTriggeringInstall, isFalse);
        expect(gw.installedFiles, <File>[fileV2]);
      },
    );

    test(
      'executeInstall 挂起期间 cancelDownload 后旧权限检查抛错不得污染 errorMessage',
      () async {
        final tempDir = Directory.systemTemp.createTempSync('epoch_err_test');
        addTearDown(() {
          if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
        });
        final fakeApk = File('${tempDir.path}/app.apk')
          ..writeAsStringSync('apk');

        const asset = ReleaseAsset(
          name: 'qustschedule-arm64-v8a-release.apk',
          downloadUrl: 'https://example.com/app.apk',
          size: 1024,
          contentType: 'application/vnd.android.package-archive',
        );
        const release = ReleaseInfo(
          tagName: 'v1.6.0',
          version: '1.6.0',
          name: 'v1.6.0',
          body: '',
          publishedAt: null,
          assets: [asset],
          htmlUrl: 'https://example.com/release',
        );

        final permGate = Completer<bool>();
        final gw = _StagedUpdaterGateway(
          permissionFutures: <Future<bool>>[
            Future<bool>.value(true), // startDownload
            permGate.future, // executeInstall
          ],
        );
        final mock = _MockDownloadUpdateService();
        final flow = UpdateFlowController(
          updateService: mock,
          gateway: gw,
          isAndroid: () => true,
        );
        addTearDown(flow.dispose);

        flow.setAvailableUpdate(
          result: const UpdateCheckResult(
            status: UpdateStatus.hasUpdate,
            release: release,
            targetAsset: asset,
          ),
          selectedProxy: '',
        );
        final dl = flow.startDownload();
        await Future<void>.delayed(Duration.zero);
        mock.completeSuccess(fakeApk);
        await dl;

        final execFuture = flow.executeInstall();
        await Future<void>.delayed(Duration.zero);
        expect(flow.isTriggeringInstall, isTrue);

        flow.cancelDownload();
        expect(flow.stage, UpdateFlowStage.available);
        expect(flow.errorMessage, isNull);
        expect(flow.isTriggeringInstall, isFalse);

        permGate.completeError(StateError('stale perm error'));
        expect(await execFuture, isFalse);
        expect(flow.errorMessage, isNull);
        expect(flow.stage, UpdateFlowStage.available);
        expect(flow.isTriggeringInstall, isFalse);
      },
    );

    test('UpdateFlowController Android 权限/安装/缓存命中/外部链接完整分支', () async {
      final tempDir = Directory.systemTemp.createTempSync('android_flow_test');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });
      final fakeApk = File('${tempDir.path}/app.apk')..writeAsStringSync('apk');

      const asset = ReleaseAsset(
        name: 'qustschedule-arm64-v8a-release.apk',
        downloadUrl: 'https://example.com/app.apk',
        size: 1024,
        contentType: 'application/vnd.android.package-archive',
      );
      const release = ReleaseInfo(
        tagName: 'v1.6.0',
        version: '1.6.0',
        name: 'v1.6.0',
        body: '',
        publishedAt: null,
        assets: [asset],
        htmlUrl:
            'https://github.com/fangzi2006/QustSchedule/releases/tag/v1.6.0',
      );

      // 1. 弹窗打开 + canInstall == true：下载完成后自动执行 install 并发出关闭事件。
      final mockAuto = _MockDownloadUpdateService();
      final gwAuto = FakeUpdaterGateway(canInstall: true);
      final flowAuto = UpdateFlowController(
        updateService: mockAuto,
        gateway: gwAuto,
        isAndroid: () => true,
      );
      addTearDown(flowAuto.dispose);
      flowAuto.attachDialog();
      flowAuto.setAvailableUpdate(
        result: const UpdateCheckResult(
          status: UpdateStatus.hasUpdate,
          release: release,
          targetAsset: asset,
        ),
        selectedProxy: '',
      );
      final downloadAuto = flowAuto.startDownload();
      await Future<void>.delayed(Duration.zero);
      mockAuto.completeSuccess(fakeApk);
      await downloadAuto;
      expect(flowAuto.stage, UpdateFlowStage.readyToInstall);
      expect(flowAuto.needsPermission, isFalse);
      expect(gwAuto.installedFiles, <File>[fakeApk]);
      expect(flowAuto.requestCloseEvent, 1);

      // 再次 startDownload 命中已下载本地包且弹窗打开时，直接走 executeInstall。
      await flowAuto.startDownload();
      expect(gwAuto.installedFiles.length, 2);

      // 2. 弹窗打开 + canInstall == false：标记 needsPermission 而不自动安装；
      //    授权后调用 refreshInstallPermissionAndAutoInstall 自动拉起安装。
      final mockPerm = _MockDownloadUpdateService();
      final gwPerm = FakeUpdaterGateway(canInstall: false);
      final flowPerm = UpdateFlowController(
        updateService: mockPerm,
        gateway: gwPerm,
        isAndroid: () => true,
      );
      addTearDown(flowPerm.dispose);
      flowPerm.attachDialog();
      flowPerm.setAvailableUpdate(
        result: const UpdateCheckResult(
          status: UpdateStatus.hasUpdate,
          release: release,
          targetAsset: asset,
        ),
        selectedProxy: '',
      );
      final downloadPerm = flowPerm.startDownload();
      await Future<void>.delayed(Duration.zero);
      mockPerm.completeSuccess(fakeApk);
      await downloadPerm;
      expect(flowPerm.needsPermission, isTrue);
      expect(gwPerm.installedFiles, isEmpty);

      // 未授权时手动 executeInstall 返回 false 并保持 needsPermission == true。
      expect(await flowPerm.executeInstall(), isFalse);
      expect(flowPerm.needsPermission, isTrue);

      // 模拟用户在系统设置开启权限后回到前台。
      gwPerm.canInstall = true;
      await flowPerm.refreshInstallPermissionAndAutoInstall();
      expect(flowPerm.needsPermission, isFalse);
      expect(gwPerm.installedFiles, <File>[fakeApk]);

      // 3. 后台下载完成（isDialogOpen == false）+ canInstall == false：
      //    只递增 backgroundReadyEvent，不直接调用 install。
      final mockBg = _MockDownloadUpdateService();
      final gwBg = FakeUpdaterGateway(canInstall: false);
      final flowBg = UpdateFlowController(
        updateService: mockBg,
        gateway: gwBg,
        isAndroid: () => true,
      );
      addTearDown(flowBg.dispose);
      flowBg.setAvailableUpdate(
        result: const UpdateCheckResult(
          status: UpdateStatus.hasUpdate,
          release: release,
          targetAsset: asset,
        ),
        selectedProxy: '',
      );
      final downloadBg = flowBg.startDownload();
      await Future<void>.delayed(Duration.zero);
      mockBg.completeSuccess(fakeApk);
      await downloadBg;
      expect(flowBg.backgroundReadyEvent, 1);
      expect(flowBg.needsPermission, isTrue);
      expect(gwBg.installedFiles, isEmpty);

      // 4. executeInstall 抛出异常时记录 errorMessage 且复位 isTriggeringInstall；
      //    openExternalUrl 仅放行合法 http/https 链接。
      final mockErr = _MockDownloadUpdateService();
      final gwErr = FakeUpdaterGateway(
        canInstall: true,
        installError: StateError('apk parse error'),
      );
      final flowErr = UpdateFlowController(
        updateService: mockErr,
        gateway: gwErr,
        isAndroid: () => true,
      );
      addTearDown(flowErr.dispose);
      flowErr.setAvailableUpdate(
        result: const UpdateCheckResult(
          status: UpdateStatus.hasUpdate,
          release: release,
          targetAsset: asset,
        ),
        selectedProxy: '',
      );
      final downloadErr = flowErr.startDownload();
      await Future<void>.delayed(Duration.zero);
      mockErr.completeSuccess(fakeApk);
      await downloadErr;
      var notifyCount = 0;
      flowErr.addListener(() => notifyCount++);
      expect(await flowErr.executeInstall(), isFalse);
      expect(flowErr.isTriggeringInstall, isFalse);
      expect(flowErr.errorMessage, contains('apk parse error'));
      // 仅启动一次 + finally 出口合并通知一次（禁出口双次 notifyListeners）
      expect(notifyCount, 2);

      expect(await flowErr.openExternalUrl(''), isFalse);
      expect(await flowErr.openExternalUrl('ftp://example.com/a'), isFalse);
      expect(
        await flowErr.openExternalUrl(
          'https://github.com/fangzi2006/QustSchedule',
        ),
        isTrue,
      );
      expect(
        gwErr.launchedUrls.single.toString(),
        'https://github.com/fangzi2006/QustSchedule',
      );
    });

    testWidgets(
      'update_dialog 按 TargetPlatform 展示 Android 权限弹窗与 Windows 重启更新文案',
      (tester) async {
        final tempDir = Directory.systemTemp.createTempSync('dialog_plat_test');
        addTearDown(() {
          if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
        });
        final fakePkg = File('${tempDir.path}/pkg.bin')
          ..writeAsStringSync('pkg');

        const asset = ReleaseAsset(
          name: 'qustschedule-pkg',
          downloadUrl: 'https://example.com/pkg',
          size: 1024,
          contentType: 'application/octet-stream',
        );
        const release = ReleaseInfo(
          tagName: 'v1.6.0',
          version: '1.6.0',
          name: 'v1.6.0',
          body: '说明',
          publishedAt: null,
          assets: [asset],
          htmlUrl: 'https://example.com/release',
        );

        // 1. TargetPlatform.android + canInstall == false：点「立即更新」先弹权限引导。
        final gwAndroid = FakeUpdaterGateway(canInstall: false);
        final mockAndroid = _MockDownloadUpdateService();
        final flowAndroid = UpdateFlowController(
          updateService: mockAndroid,
          gateway: gwAndroid,
          isAndroid: () => true,
        );
        addTearDown(flowAndroid.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(platform: TargetPlatform.android),
            home: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => showUpdateDialog(
                  context,
                  controller: flowAndroid,
                  updateResult: const UpdateCheckResult(
                    status: UpdateStatus.hasUpdate,
                    release: release,
                    targetAsset: asset,
                  ),
                ),
                child: const Text('OpenAndroid'),
              ),
            ),
          ),
        );
        await tester.tap(find.text('OpenAndroid'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('立即更新'));
        await tester.pumpAndSettle();

        expect(find.text('需要安装权限'), findsOneWidget);
        expect(find.text('去开启权限'), findsOneWidget);
        expect(find.text('直接下载'), findsOneWidget);

        await tester.tap(find.text('去开启权限'));
        await tester.pumpAndSettle();
        expect(gwAndroid.openInstallSettingsCount, 1);

        // 直接下载完成后切至 readyToInstall 且可展示「去开启权限」卡片；
        // 授权后变为「立即安装」。
        await tester.tap(find.text('立即更新'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('直接下载'));
        await tester.pump();
        mockAndroid.completeSuccess(fakePkg);
        await tester.pumpAndSettle();
        expect(find.text('去开启权限'), findsOneWidget);

        gwAndroid.canInstall = true;
        await flowAndroid.refreshInstallPermissionAndAutoInstall();
        await tester.pumpAndSettle();
        expect(gwAndroid.installedFiles, <File>[fakePkg]);

        // 2. TargetPlatform.windows：下载就绪后按钮为「立即重启更新」。
        final gwWindows = FakeUpdaterGateway(canInstall: true);
        final mockWindows = _MockDownloadUpdateService();
        final flowWindows = UpdateFlowController(
          updateService: mockWindows,
          gateway: gwWindows,
          isAndroid: () => false,
        );
        addTearDown(flowWindows.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(platform: TargetPlatform.windows),
            home: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => showUpdateDialog(
                  context,
                  controller: flowWindows,
                  updateResult: const UpdateCheckResult(
                    status: UpdateStatus.hasUpdate,
                    release: release,
                    targetAsset: asset,
                  ),
                ),
                child: const Text('OpenWindows'),
              ),
            ),
          ),
        );
        await tester.tap(find.text('OpenWindows'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('立即更新'));
        await tester.pump();
        mockWindows.completeSuccess(fakePkg);
        await tester.pumpAndSettle();

        expect(find.text('立即重启更新'), findsOneWidget);
        expect(find.text('立即安装'), findsNothing);
      },
    );

    test('H3-5: executeInstall 挂起期间直接调用 startDownload 不推进 epoch 也不锁死 isTriggeringInstall', () async {
      final tempDir = Directory.systemTemp.createTempSync('h3_5_guard_test');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });
      final fakeApk = File('${tempDir.path}/app.apk')..writeAsStringSync('apk');

      const asset = ReleaseAsset(
        name: 'app.apk',
        downloadUrl: 'https://example.com/app.apk',
        size: 1024,
        contentType: 'application/vnd.android.package-archive',
      );
      const release = ReleaseInfo(
        tagName: 'v1.6.0',
        version: '1.6.0',
        name: 'v1.6.0',
        body: '',
        publishedAt: null,
        assets: [asset],
        htmlUrl: '',
      );

      final installGate = Completer<void>();
      final gw = _StagedUpdaterGateway(
        installFutures: <Future<void>>[installGate.future],
      );
      final mockService = _MockDownloadUpdateService();
      final flow = UpdateFlowController(
        updateService: mockService,
        gateway: gw,
        isAndroid: () => true,
      );
      addTearDown(flow.dispose);

      flow.setAvailableUpdate(
        result: const UpdateCheckResult(
          status: UpdateStatus.hasUpdate,
          release: release,
          targetAsset: asset,
        ),
        selectedProxy: '',
      );

      final dlFuture = flow.startDownload();
      await Future<void>.delayed(Duration.zero);
      mockService.completeSuccess(fakeApk);
      await dlFuture;
      expect(flow.stage, UpdateFlowStage.readyToInstall);

      // 挂起在 gw.install(fakeApk)
      final firstToken = mockService.lastToken;
      final installFuture = flow.executeInstall();
      await Future<void>.delayed(Duration.zero);
      expect(flow.isTriggeringInstall, isTrue);
      expect(gw.installAttemptFiles.length, 1);

      // 1) 安装文件仍存在时调用 startDownload()：必须直接返回，不能破坏 epoch。
      await flow.startDownload();
      expect(flow.isTriggeringInstall, isTrue);
      expect(flow.stage, UpdateFlowStage.readyToInstall);
      expect(mockService.lastToken, same(firstToken));

      // 2) 安装文件被外部删除时调用 startDownload()：同样必须直接返回，不能开启新下载。
      fakeApk.deleteSync();
      await flow.startDownload();
      expect(flow.isTriggeringInstall, isTrue);
      expect(flow.stage, UpdateFlowStage.readyToInstall);
      expect(mockService.lastToken, same(firstToken));

      // 放行 install：finally 必须正常复位 isTriggeringInstall，且后续可重新安装。
      installGate.complete();
      expect(await installFuture, isTrue);
      expect(flow.isTriggeringInstall, isFalse);

      fakeApk.writeAsStringSync('apk2');
      expect(await flow.executeInstall(), isTrue);
      expect(gw.installedFiles.length, 2);
    });

    test('AppInstaller Android MethodChannel 契约与异常收窄验证', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(
        () => messenger.setMockMethodCallHandler(
          AppInstaller.defaultChannel,
          null,
        ),
      );

      final tempDir = Directory.systemTemp.createTempSync('installer_mc_test');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });
      final apk = File('${tempDir.path}/app.apk')..writeAsStringSync('apk');

      // 1. 正常通道往返
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(AppInstaller.defaultChannel, (
        call,
      ) async {
        calls.add(call);
        return switch (call.method) {
          'canRequestPackageInstalls' => false,
          'openInstallSettings' => true,
          'installApk' => true,
          _ => null,
        };
      });

      expect(
        await AppInstaller.canRequestPackageInstalls(isAndroid: true),
        isFalse,
      );
      await AppInstaller.openInstallSettings(isAndroid: true);
      await AppInstaller.install(apk, isAndroid: true);

      expect(calls.map((c) => c.method).toList(), <String>[
        'canRequestPackageInstalls',
        'openInstallSettings',
        'installApk',
      ]);
      expect(calls[2].arguments, <String, dynamic>{'filePath': apk.path});

      // 2. MissingPluginException -> 权限检查返回 true、openInstallSettings 静默忽略
      messenger.setMockMethodCallHandler(AppInstaller.defaultChannel, null);
      expect(
        await AppInstaller.canRequestPackageInstalls(isAndroid: true),
        isTrue,
      );
      await AppInstaller.openInstallSettings(isAndroid: true);

      // 3. PlatformException -> 权限检查 fail-open true、openInstallSettings 吞掉日志、install 向上抛出
      messenger.setMockMethodCallHandler(AppInstaller.defaultChannel, (
        call,
      ) async {
        throw PlatformException(code: 'INSTALL_FAILED', message: 'bad apk');
      });
      expect(
        await AppInstaller.canRequestPackageInstalls(isAndroid: true),
        isTrue,
      );
      await AppInstaller.openInstallSettings(isAndroid: true);
      await expectLater(
        AppInstaller.install(apk, isAndroid: true),
        throwsA(isA<PlatformException>()),
      );
    });

    test('活跃下载引用计数保护 .part、预发布无架构后缀 APK 清理与 Windows 保留设备名拦截', () async {
      final tempDir = Directory.systemTemp.createTempSync('updater_hardening_');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });

      final targetApk = File('${tempDir.path}/QustSchedule_v2.0.0.apk');
      final partFile = File('${targetApk.path}.part0')..writeAsStringSync('p');
      final preReleaseApk = File(
        '${tempDir.path}/QustSchedule_v1.6.1-beta.1.apk',
      )..writeAsStringSync('old');

      // 模拟取消后立即重试：两次注册、一次释放后仍保持活跃保护。
      UpdateService.debugRegisterActiveDownloadForTest(targetApk.path);
      UpdateService.debugRegisterActiveDownloadForTest(targetApk.path);
      UpdateService.debugUnregisterActiveDownloadForTest(targetApk.path);
      try {
        final deleted = await UpdateService.cleanOldUpdateFiles(
          currentVersion: '1.6.1-beta.1',
          targetDirectory: tempDir,
        );
        expect(deleted, 1);
        expect(preReleaseApk.existsSync(), isFalse);
        expect(partFile.existsSync(), isTrue);
      } finally {
        UpdateService.debugUnregisterActiveDownloadForTest(targetApk.path);
      }

      // 全部释放后残留 .part0 可正常被清理。
      final cleaned = await UpdateService.cleanOldUpdateFiles(
        currentVersion: '1.6.1',
        targetDirectory: tempDir,
      );
      expect(cleaned, 1);
      expect(partFile.existsSync(), isFalse);

      // Windows 保留设备名必须拒绝；shell 控制字符应被清洗。
      for (final bad in const <String>[
        'CON',
        'con.apk',
        'NUL.exe',
        'COM1',
        'LPT9.zip',
      ]) {
        expect(
          () => UpdateService.sanitizeAssetFileName(bad),
          throwsArgumentError,
        );
      }
      expect(
        UpdateService.sanitizeAssetFileName('Qust&Schedule^v1!.apk'),
        'Qust_Schedule_v1_.apk',
      );
    });

    test(
      'normalizeUpdateProxyUrl 拒绝裸协议头；executeInstall 区分目录权限失败与安装包缺失',
      () async {
        expect(normalizeUpdateProxyUrl('https://'), '');
        expect(normalizeUpdateProxyUrl('http:///'), '');
        expect(normalizeUpdateProxyUrl('///'), '');
        expect(
          normalizeUpdateProxyUrl('HTTPS://gh-proxy.org/'),
          'HTTPS://gh-proxy.org',
        );

        final fakeService = _MockDownloadUpdateService();
        final pkgFile = File('${Directory.systemTemp.path}/pkg_test_1.zip');
        final gateway = FakeUpdaterGateway()
          ..installError = const FileSystemException(
            '当前便携版目录受系统保护，无写入权限',
            r'C:\Program Files\QustSchedule',
          );
        const asset = ReleaseAsset(
          name: 'QustSchedule_v2.0.0-windows-x64.zip',
          downloadUrl: 'https://example.com/pkg.zip',
          size: 1024,
          contentType: 'application/zip',
        );
        const release = ReleaseInfo(
          tagName: 'v2.0.0',
          version: '2.0.0',
          name: 'v2.0.0',
          body: '',
          publishedAt: null,
          assets: <ReleaseAsset>[asset],
          htmlUrl: '',
        );
        final controller = UpdateFlowController(
          updateService: fakeService,
          gateway: gateway,
          isAndroid: () => false,
        );
        addTearDown(controller.dispose);

        controller.setAvailableUpdate(
          result: const UpdateCheckResult(
            status: UpdateStatus.hasUpdate,
            release: release,
            targetAsset: asset,
          ),
          selectedProxy: '',
        );
        final dl = controller.startDownload();
        await Future<void>.delayed(Duration.zero);
        fakeService.completeSuccess(pkgFile);
        await dl;

        final ok = await controller.executeInstall();
        expect(ok, isFalse);
        // 目录无权限时不得清空 _downloadedFile，且必须保留真实报错文案
        expect(controller.downloadedFile, pkgFile);
        expect(controller.stage, UpdateFlowStage.readyToInstall);
        expect(controller.errorMessage, contains('无写入权限'));

        // 当异常路径指向安装包本身时，才判定为安装包被系统清理
        gateway.installError = FileSystemException('安装文件不存在', pkgFile.path);
        final okMissing = await controller.executeInstall();
        expect(okMissing, isFalse);
        expect(controller.downloadedFile, isNull);
        expect(controller.stage, UpdateFlowStage.error);
        expect(controller.errorMessage, contains('已被系统清理'));
      },
    );
  });
}

class _MockDownloadUpdateService extends UpdateService {
  _MockDownloadUpdateService({this.resolvedSha256});

  final String? resolvedSha256;
  Completer<File>? _completer;
  void Function(DownloadProgress)? _onProgress;
  CancelToken? lastToken;
  String? lastExpectedSha256;

  @override
  Future<String?> fetchExpectedSha256({
    required ReleaseInfo release,
    required ReleaseAsset targetAsset,
    String selectedProxy = '',
    List<String> backupProxies = const <String>[],
    CancelToken? cancelToken,
  }) async => resolvedSha256;

  @override
  Future<File> downloadAssetWithFallback({
    required ReleaseAsset asset,
    required String selectedProxy,
    List<String> backupProxies = const <String>[],
    required void Function(DownloadProgress progress) onProgress,
    void Function(String currentProxy)? onProxySwitched,
    CancelToken? cancelToken,
    String? expectedSha256,
    Directory? targetDirectory,
  }) {
    _completer = Completer<File>();
    _onProgress = onProgress;
    lastToken = cancelToken;
    lastExpectedSha256 = expectedSha256;
    return _completer!.future;
  }

  void emitProgress(int received, int total) {
    _onProgress?.call(
      DownloadProgress(
        receivedBytes: received,
        totalBytes: total,
        speedBytesPerSec: 102400,
      ),
    );
  }

  void completeSuccess(File file) {
    if (_completer != null && !_completer!.isCompleted) {
      _completer!.complete(file);
    }
  }

  void completeError(Object error) {
    if (_completer != null && !_completer!.isCompleted) {
      _completer!.completeError(error);
    }
  }
}

class _GatedPermissionUpdaterGateway extends FakeUpdaterGateway {
  _GatedPermissionUpdaterGateway(this._permissionFuture);

  final Future<bool> _permissionFuture;

  @override
  Future<bool> canRequestPackageInstalls() {
    canInstallCheckCount++;
    return _permissionFuture;
  }
}

class _StagedUpdaterGateway extends FakeUpdaterGateway {
  _StagedUpdaterGateway({
    List<Future<bool>> permissionFutures = const <Future<bool>>[],
    List<Future<void>> installFutures = const <Future<void>>[],
  }) : _permissionFutures = List<Future<bool>>.of(permissionFutures),
       _installFutures = List<Future<void>>.of(installFutures);

  final List<Future<bool>> _permissionFutures;
  final List<Future<void>> _installFutures;
  final List<File> installAttemptFiles = <File>[];

  @override
  Future<bool> canRequestPackageInstalls() {
    canInstallCheckCount++;
    if (_permissionFutures.isNotEmpty) {
      return _permissionFutures.removeAt(0);
    }
    return super.canRequestPackageInstalls();
  }

  @override
  Future<void> install(File file) async {
    installAttemptFiles.add(file);
    if (_installFutures.isNotEmpty) {
      await _installFutures.removeAt(0);
      installedFiles.add(file);
      return;
    }
    await super.install(file);
  }
}

class _GatedProxyTestUpdateService extends UpdateService {
  _GatedProxyTestUpdateService({required this.onTest});

  final Future<ProxyTestResult> Function(String proxyUrl) onTest;

  @override
  Future<ProxyTestResult> testProxy(String proxyUrl) => onTest(proxyUrl);
}

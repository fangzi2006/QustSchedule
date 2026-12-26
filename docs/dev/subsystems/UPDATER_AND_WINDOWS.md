# 应用内更新、安装器与 Windows 原生壳 (docs/dev/subsystems/UPDATER_AND_WINDOWS.md)

> 覆盖 `lib/src/updater/*`、`android/.../updater/AppUpdaterBridge.kt`、`windows/runner/*`、`windows/packaging/setup.iss`。
## 1. 应用内更新与跨平台安装器

### 1.1 `UpdateFlowController` (`lib/src/updater/update_flow_controller.dart`) & `UpdaterGateway`

- **依赖注入与对外能力**：构造注入 `UpdaterGateway? gateway`（默认 `MethodChannelUpdaterGateway`）与 `@visibleForTesting bool Function()? isAndroid`，并向 `AppModel`/UI 暴露 `checkForUpdates`、`testProxy`、`cleanOldUpdateFiles`、`openExternalUrl`（页面层禁直建 `UpdateService()` 或 `MethodChannel`）。
- `UpdateFlowStage`：`idle` -> `available` -> `downloading` -> `readyToInstall` / `error`。
- 事件计数器：`backgroundReadyEvent` / `backgroundErrorEvent`（`!isDialogOpen` 后台终态时 `++`）；`requestCloseEvent`（`executeInstall()` 成功且 `isDialogOpen` 时 `++`）。
- 同版本保持：`setAvailableUpdate` 若 `release.version` + `targetAsset.name` 相同且处于 `downloading`/`readyToInstall`，保留进度/文件不重置。
- **竞态与权限防线**：`startDownload()` 在 `_isTriggeringInstall == true` 时直接拦截；`cancelDownload()` 重置 `_isTriggeringInstall = false` 并递增 `_downloadEpoch`；已有 `_downloadedFile` 直接 `readyToInstall`；下载前经 `_service.fetchExpectedSha256` 拉取 `SHA256SUMS`（需 `release != null && _allowAvailableFallback`）。**Android**：下载完查 `_gateway.canRequestPackageInstalls()`（异常按 `true` 降级放行，不阻断安装）置 `_needsPermission`，弹窗打开且已授权立即 `executeInstall()`，未授权则切回前台经 `refreshInstallPermissionAndAutoInstall()` 续装；`executeInstall()` 仅在 `FileSystemException` 的 `e.path == null || e.path == file.path` 时清空 `_downloadedFile` 报「已被系统清理」（目录权限/解压失败保留已下载包与真实错误），且 `catch`/`finally` 严格校验 `epoch == _downloadEpoch && !_disposed`，全部出口状态变更在 `finally` 合并为单次 `notifyListeners()`。**Windows**：进 `readyToInstall` 绝不自动退出，须用户点击触发 `executeInstall()`。

### 1.2 `UpdateService` (`lib/src/updater/update_service.dart`) & `update_models.dart`

- 常量：`repoOwner = 'fangzi2006'`，`repoName = 'QustSchedule'`；`probeTimeout = 5s`，`apiTimeout = 6s`，`downloadConnectTimeout = 15s`，`downloadIdleTimeout = 30s`；`maxConcurrentChunks = 3`，`minChunkingBytes = 4 * 1024 * 1024`；`browserUserAgent`（Chrome 130 + `QustSchedule/App` 防限流）。
- 预设代理真源（`update_models.dart` `kPresetUpdateProxyEntries` / `presetUpdateProxies`）：① `'https://gh-proxy.org'` (`主加速节点(默认推荐)`)；② `'https://axisnow.gh-proxy.org'` (`副加速节点`)；③ `'https://gh-proxy.com'` (`加速主站（最稳定但是部分网络环境下速度较慢）`)。`displayProxyName()` 按规范 HTTPS 根地址（无端口/无路径/无用户info）精确匹配 `matchHost`。`_buildCandidates` 构造 `[selectedProxy, ...其余 backupProxies, '']`（末项直连）。
- 产物匹配 (`findTargetAsset` & `isWindowsPortableAsync`)：`isWindowsPortableAsync()` 异步检查 `File(Platform.resolvedExecutable).parent` 下无 `unins000.exe` 并缓存；`normalizeUpdateProxyUrl()` 拒绝裸协议头；`sanitizeAssetFileName` 清洗远端 `asset.name` 防路径穿越；`version_comparator.dart` 按 SemVer 2.0 排序（主版本 → 预发布段 → `+build`）。Windows 便携：`windows-x64` `.zip` -> 任意 `.zip` -> `.exe`/`.zip`；Windows 安装：`setup` `.exe` -> 任意 `.exe` -> `.exe`/`.zip`；Android：`Abi.current()` 精确匹配架构 `.apk`（32 位 `armeabi-v7a` 不再回退 `arm64`）-> 通用 `.apk`。
- `downloadAssetWithFallback`：API 响应体上限 `512KB`、`SHA256SUMS` 上限 `256KB`；① 本地同名文件 `length == asset.size > 0` 且 SHA-256 通过直接复用；② Range `bytes=0-0` 探测：`206` 且 `totalBytes >= 4MB` 走 `_downloadMultiChunk`（3 切片 `.part0`~`.part2`，严格校验分片 `Content-Range` 与拒收 `200` HTML 拦截页，`RandomAccessFile` + `pause()`/`resume()` 背压落盘，独立 30s 空闲看门狗，350ms 测速 EMA `0.7*instant + 0.3*prev`，非取消失败同节点回退 `_downloadSingleUrl`，完后流式合并删片）；`200` 零额外握手直接将 `probeRes` 传 `_downloadSingleStream`（同背压与 HTML 拦截检测）；③ 落盘后若 `expectedSha256` 非空校验不通过删文件抛 `StateError`。
- `cleanOldUpdateFiles`：查更启动时异步清理非活跃下载的 `QustSchedule_*.part*`（`_activeDownloadKeys` 保护活跃下载目标及分片）、版本 `<= currentVersion` 旧包及 `AppInstaller.cleanLegacyUpdaterScriptAsync`；`testProxy` `apiResp.drain()` 具 4s 超时。

### 1.3 `AppInstaller` & `AppUpdaterBridge.kt`

- **Android MethodChannel**：`"com.fangzi.qustschedule/updater"`（`AppInstaller.defaultChannel`，支持 `@visibleForTesting bool? isAndroid`，仅捕获 `MissingPluginException`/`PlatformException`）。
- **`AppUpdaterBridge.kt` 线程契约**：继承 `BaseMethodBridge`（`common/BridgeSupport.kt`），`installApk` 经 `UpdaterWorker`（继承 `SingleThreadWorker("qust-updater-worker")`）异步校验 `File.exists()` 与 `FileProvider.getUriForFile`，`appContext` + `@Volatile disposed` + `postReply` 回主线程 `startActivity`（防 Flutter 3.29+ 主线程 I/O 阻塞与分离后空回调）。

| Method | 参数 | 返回 / 错误码 | 原生行为 (`AppUpdaterBridge.kt`) |
| :--- | :--- | :--- | :--- |
| `canRequestPackageInstalls` | 无 | `bool` | Android 8.0 (`O`) 及以上 `canRequestPackageInstalls()`；低版本 `true` |
| `openInstallSettings` | 无 | `true` / `OPEN_SETTINGS_FAILED` | `Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES` (`package:${context.packageName}`, `FLAG_ACTIVITY_NEW_TASK`) |
| `installApk` | `{"filePath": String}` | `true` / `INVALID_PATH`, `FILE_NOT_FOUND`, `INSTALL_FAILED` | Android 7.0 (`N`) 及以上 `FileProvider` (`${packageName}.fileprovider`) `content://` URI + `FLAG_GRANT_READ_URI_PERMISSION \| FLAG_ACTIVITY_NEW_TASK` |

- **Windows 自替换重启 (`app_installer.dart`，全异步 I/O，`escapeWindowsCmdArg` 转义 `%` 并拦截注入/路径穿越字符)**：

| 维度 | 便携版 (`.zip` 热更新) | 安装版 (`setup.exe` 静默升级) |
| :--- | :--- | :--- |
| 前置准备 | ① `appDir` 创建/删 `.write_test_<ts>.tmp` 验写权限（无权限抛 `FileSystemException`）；② 清空建 `${appDir}\.update_staging`；③ `tar.exe -xf <zip> -C <.update_staging>`；④ 校验 `.update_staging\qustschedule.exe` 非空 | 在 `setupDir`（临时目录）生成脚本 |
| 脚本名 | `qustschedule_updater.cmd` + `qustschedule_launcher.vbs` (`appDir`) | `qustschedule_setup_updater.cmd` + `qustschedule_setup_launcher.vbs` (`tempDir`) |
| 隐窗启动 | `wscript.exe` `ProcessStartMode.detached` 跑纯 ASCII VBS `WScript.Shell.Run "cmd.exe /c """"...""""", 0, False`（双层引号防路径含空格/特殊字符，失败回退 `cmd.exe /c`），主进程立即 `exit(0)` | 同左 |
| PID 轮询 | `buildWindowsPidWaitBlock(pid)`：`tasklist /FI "PID eq <pid>" /FO CSV /NH \| find ",""<pid>"","` + `ping 127.0.0.1 -n 2 >nul`，最多 20 次（约 20s） | 同左 |
| 替换命令 | `robocopy ".update_staging" "." /E /IS /IT /NFL /NDL /NP /NJH /NJS /R:5 /W:1 >nul 2>nul`；`not errorlevel 8` 删 `.update_staging`；`start "" "qustschedule.exe"` 并自删 `.vbs`/`.cmd` | `start "" "<setupFileName>" /VERYSILENT /SUPPRESSMSGBOXES /NORESTART /CLOSEAPPLICATIONS /AUTOSTART=1` 并自删 `.vbs`/`.cmd` |

---

## 2. Windows 原生壳与安装包

- **单实例、引擎开关与启动参数 (`windows/runner/main.cpp`, `utils.cpp`)**：互斥量 `Local\com.fangzi.qustschedule.SingleInstance`；类名 `kWindowClassName = L"FLUTTER_RUNNER_WIN32_WINDOW"`，标题 `kAppWindowTitle = L"\u9752\u79D1\u8bfe\u8868\u901a"`（`\u` 转义防 MSVC CP936 C4819）。`AcquireSingleInstanceMutex` 遇 `ERROR_ALREADY_EXISTS` 循环最多 30 次 × 100ms：① `FindWindowW` 命中则 `ActivateExistingWindow` (`SW_RESTORE`/`SW_SHOW` + `SetForegroundWindow` + `BringWindowToTop`) 并 `EXIT_SUCCESS`；② 未找到则 `WaitForSingleObject(mutex, 100)`，获 `WAIT_OBJECT_0` 或 `WAIT_ABANDONED` 接管启动。`DartProject` 显式设置 `ImpellerSwitch::Disabled`（规避 `flutter/flutter#191860` Windows Impeller 冷启动 ~1.2s 回归，回退成熟 Skia），并保持 `GpuPreference::NoPreference`（**禁设 `LowPowerPreference`**：双显卡笔记本独显直连/驱动主屏时强制核显会引发跨 GPU 适配器同步与随机多秒卡死）。`wWinMain` 将 `show_command` 透传给 `FlutterWindow::Create(title, Size(1280, 720), show_command)`；`CreateAndAttachConsole` 以 `freopen_s(...) == 0` 分别将 `stdout`/`stderr` 绑定至 fd `1`/`2`。
- **窗口居中、动态浅/深标题栏与首帧防闪 (`win32_window.cpp`, `flutter_window.cpp`, `lib/src/window_theme_gateway.dart`)**：`Win32Window::Create` 取光标所在显示器（回退主屏）`rcWork` 与 DPI，将逻辑 `1280×720` 按 `dpi / 96.0` 缩放并钳制至工作区尺寸后居中创建；`NormalizeShowCommand` 保留常规/最大化/最小化等启动态并把 `SW_HIDE` 归一为 `SW_SHOWNORMAL`。冷启动通过 `QuerySystemUsesDarkTheme()` 读取 `HKCU\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize\AppsUseLightTheme` 匹配窗口类画刷（浅 `#F6F7F9` / 深 `#0F1116`）；`ApplyTitleBarTheme` 设置 `DWMWA_USE_IMMERSIVE_DARK_MODE`（旧 Win10 回退属性 `19`）与 Win11 `DWMWA_CAPTION_COLOR`（响应 `WM_DWMCOLORIZATIONCOLORCHANGED`/`WM_SETTINGCHANGE`/`WM_THEMECHANGED`，高对比度模式自动还原 `DWMWA_COLOR_DEFAULT`）。`FlutterWindow::OnCreate` 注册 `com.fangzi.qustschedule/window_theme` MethodChannel（`setDarkMode(dark, followSystem)`）实时与 Flutter 主题同步；在顶层窗口隐藏态下直接构造 `FlutterViewController`（`0×0` 回退 `1280×720`）、注册插件并以 `SetChildContent` 挂载可见子窗口；最小化启动（`IsInitialShowMinimized()`）直接 `ShowWindowOnce()`，常规启动经 `SetNextFrameCallback`（`callback_alive_` 护航）+ `ForceRedraw()` 在首帧到达后一次性 `Show()`，并配单段 `2000ms` 兜底定时器防极端驱动丢回调（杜绝提前弹窗导致的 UI 线程假死转圈与 `SW_HIDE` 子窗口吞首帧）；`WM_GETMINMAXINFO` 最小尺寸 `360×520` 逻辑像素，`WM_ACTIVATE` (`!= WA_INACTIVE`) 与 `WM_SETFOCUS` 将焦点路由至可见子窗口。
- **安装包 (`windows/packaging/setup.iss`)**：`AppId={{A7F3E2D1-6B4C-4E8A-9D52-1C3B5E7F9A24}`，`AppMutex=Local\com.fangzi.qustschedule.SingleInstance`，`MyAppExeName="qustschedule.exe"`（**严禁改名**，防 `path_provider`/DPAPI 路径变化丢数据）；`PrivilegesRequired=lowest`，默认 `{localappdata}\Programs\青科课表通`；`[Run]` `Check: ShouldAutoStart` 支持 `/AUTOSTART=1` 静默升级重启；`ssPostInstall` 经 `IsVCRedistInstalled` / `IsVCRedistSatisfiedInRoot` 在 64/32 位视图校验 `SOFTWARE\Microsoft\VisualStudio\14.0\VC\Runtimes\x64` 的 `Installed == 1` 且 `(Major, Minor, Bld) >= (14, 40, 33810)`（适配 VS2022 17.10+ STL ABI），缺失或过旧时引导下载 `vc_redist.x64.exe`。
- **跨端裁剪与死库剔除 (`windows/CMakeLists.txt`, `settings_page.dart`)**：Windows 构建传 `--dart-define=qust.no_android_ui=true` 经条件导入切换至 `android_settings_section_stub.dart`（彻底剥离 `WidgetSettingsPage`/`DesktopWidgetPreview`/`ReminderPage`/`ReminderPermissionTile`）；`windows/CMakeLists.txt` 跳过并从 `PLUGIN_BUNDLED_LIBRARIES` 过滤 `path_provider_android` 传递拉入的无用 `jni` 目标（`dartjni.dll`）。

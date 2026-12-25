/// 软件更新服务：负责检查更新、匹配架构、测速以及多节点故障自动回退下载。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path_provider/path_provider.dart';

import '../app_version.dart';
import 'app_installer.dart';
import 'update_models.dart';
import 'version_comparator.dart';

/// 下载取消令牌。
class CancelToken {
  bool _cancelled = false;
  final List<void Function()> _listeners = <void Function()>[];

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final snapshot = List<void Function()>.of(_listeners);
    _listeners.clear();
    for (final listener in snapshot) {
      try {
        listener();
      } catch (_) {}
    }
  }

  void addListener(void Function() listener) {
    if (_cancelled) {
      listener();
      return;
    }
    _listeners.add(listener);
  }

  void removeListener(void Function() listener) {
    _listeners.remove(listener);
  }
}

class UpdateService {
  UpdateService({
    this.repoOwner = 'fangzi2006',
    this.repoName = 'QustSchedule',
    HttpClient? httpClient,
    @visibleForTesting Duration? probeTimeoutOverride,
    @visibleForTesting Duration? apiTimeoutOverride,
    @visibleForTesting Duration? downloadConnectTimeoutOverride,
    @visibleForTesting Duration? downloadIdleTimeoutOverride,
    @visibleForTesting int? minChunkingBytesOverride,
    this.platformSupportedOverride,
  }) : _ownsClient = httpClient == null,
       _client = httpClient ?? HttpClient(),
       _probeTimeout = probeTimeoutOverride ?? probeTimeout,
       _apiTimeout = apiTimeoutOverride ?? apiTimeout,
       _downloadConnectTimeout =
           downloadConnectTimeoutOverride ?? downloadConnectTimeout,
       _downloadIdleTimeout =
           downloadIdleTimeoutOverride ?? downloadIdleTimeout,
       _minChunkingBytes = minChunkingBytesOverride ?? minChunkingBytes;

  final String repoOwner;
  final String repoName;
  final bool _ownsClient;
  final HttpClient _client;
  final Duration _probeTimeout;
  final Duration _apiTimeout;
  final Duration _downloadConnectTimeout;
  final Duration _downloadIdleTimeout;
  final int _minChunkingBytes;
  @visibleForTesting
  final bool? platformSupportedOverride;

  /// 释放底层网络连接资源（仅销毁内部自建的 HttpClient）。
  void dispose() {
    if (_ownsClient) {
      _client.close(force: true);
    }
  }

  /// 超时策略定义
  static const Duration probeTimeout = Duration(seconds: 5);
  static const Duration apiTimeout = Duration(seconds: 6);
  static const Duration downloadConnectTimeout = Duration(seconds: 15);
  static const Duration downloadIdleTimeout = Duration(seconds: 30);

  /// 伪装现代浏览器 User-Agent，规避公共反代与 CDN 针对非浏览器爬虫施加的低带宽 QoS 限流队列（防 500KB~1MB/s 限制）
  static const String browserUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36 QustSchedule/App';

  /// 多线程分块并发切片数（3 个并发切片为最佳吞吐与反爬平衡点）
  static const int maxConcurrentChunks = 3;

  /// 启用多线程并发分块的最小体积阈值（小于 4MB 的小文件单线程开销更小）
  static const int minChunkingBytes = 4 * 1024 * 1024;

  static final RegExp _updateArtifactExtRe = RegExp(
    r'\.(?:apk|exe|zip|msi|msix|dmg|pkg|deb|rpm|tar\.gz|part\d*)$',
    caseSensitive: false,
  );
  static final RegExp _updateArtifactVerRegex = RegExp(
    r'^QustSchedule_v?(\d+(?:\.\d+)*(?:-(?:alpha|beta|rc|pre|dev)[0-9A-Za-z\.]*)?(?:\+[0-9A-Za-z\.]+)?)(?=-|\.|$)',
    caseSensitive: false,
  );
  static final RegExp _illegalFileNameCharsRe = RegExp(
    r'[<>:"|?&^!%\x00-\x1F]',
  );
  static final RegExp _windowsReservedNameRe = RegExp(
    r'^(?:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\.|$)',
    caseSensitive: false,
  );
  static final RegExp _pathSplitRe = RegExp(r'[/\\]');
  static final RegExp _sha256LineRe = RegExp(r'^([a-fA-F0-9]{64})\s+[*]?(.+)$');
  static final RegExp _contentRangeRe = RegExp(
    r'^bytes\s+(\d+)-(\d+)/(\d+|\*)$',
    caseSensitive: false,
  );

  static const int _maxApiResponseBytes = 512 * 1024;
  static const int _maxSha256SumsBytes = 256 * 1024;

  static Future<String> _readResponseTextBounded(
    HttpClientResponse response, {
    required int maxBytes,
    required Duration timeout,
  }) async {
    final builder = BytesBuilder(copy: false);
    final done = Completer<String>();
    late final StreamSubscription<List<int>> sub;
    sub = response.listen(
      (chunk) {
        if (done.isCompleted) return;
        if (builder.length + chunk.length > maxBytes) {
          unawaited(sub.cancel());
          done.completeError(const FormatException('响应体体积超出上限'));
          return;
        }
        builder.add(chunk);
      },
      onError: (Object error, StackTrace st) {
        if (!done.isCompleted) done.completeError(error, st);
      },
      onDone: () {
        if (!done.isCompleted) {
          done.complete(utf8.decode(builder.takeBytes(), allowMalformed: true));
        }
      },
      cancelOnError: true,
    );
    try {
      return await done.future.timeout(timeout);
    } catch (_) {
      unawaited(sub.cancel());
      rethrow;
    }
  }

  static ({int start, int end, int? total})? _parseContentRange(String? raw) {
    if (raw == null) return null;
    final match = _contentRangeRe.firstMatch(raw.trim());
    if (match == null) return null;
    final start = int.tryParse(match.group(1)!);
    final end = int.tryParse(match.group(2)!);
    final totalRaw = match.group(3)!;
    final total = totalRaw == '*' ? null : int.tryParse(totalRaw);
    if (start == null || end == null || end < start) return null;
    if (totalRaw != '*' && (total == null || total <= end)) return null;
    return (start: start, end: end, total: total);
  }

  static bool _isUnexpectedHtmlForBinaryAsset(
    HttpClientResponse response,
    String assetName,
  ) {
    if (!_updateArtifactExtRe.hasMatch(assetName)) return false;
    final mime = response.headers.contentType?.mimeType.toLowerCase() ?? '';
    return mime == 'text/html' || mime == 'application/xhtml+xml';
  }

  /// 当前正在进行中的下载目标路径引用计数（归一化后），防止取消后立即重试时
  /// 旧任务 `finally` 误解保护，从而让 `cleanOldUpdateFiles` 删掉新任务的 `.part*` 分片。
  static final Map<String, int> _activeDownloadRefCounts = <String, int>{};

  static bool? _cachedWindowsPortable;

  static String _normalizePathKey(String rawPath) {
    final abs = File(rawPath).absolute.path;
    return Platform.isWindows ? abs.replaceAll('/', '\\').toLowerCase() : abs;
  }

  static void _acquireActiveDownloadKey(String key) {
    _activeDownloadRefCounts[key] = (_activeDownloadRefCounts[key] ?? 0) + 1;
  }

  static void _releaseActiveDownloadKey(String key) {
    final count = _activeDownloadRefCounts[key];
    if (count == null || count <= 1) {
      _activeDownloadRefCounts.remove(key);
    } else {
      _activeDownloadRefCounts[key] = count - 1;
    }
  }

  static bool _isProtectedActiveDownloadFile(String filePath) {
    if (_activeDownloadRefCounts.isEmpty) return false;
    final key = _normalizePathKey(filePath);
    for (final activeKey in _activeDownloadRefCounts.keys) {
      if (key == activeKey || key.startsWith('$activeKey.part')) {
        return true;
      }
    }
    return false;
  }

  /// 仅用于单测模拟活跃下载保护窗口。
  @visibleForTesting
  static void debugRegisterActiveDownloadForTest(String targetPath) {
    _acquireActiveDownloadKey(_normalizePathKey(targetPath));
  }

  @visibleForTesting
  static void debugUnregisterActiveDownloadForTest(String targetPath) {
    _releaseActiveDownloadKey(_normalizePathKey(targetPath));
  }

  /// 清洗远端 `asset.name` 为安全的单段文件名，阻断路径穿越、保留设备名与非法控制字符。
  @visibleForTesting
  static String sanitizeAssetFileName(String rawName) {
    final trimmed = rawName.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError.value(rawName, 'rawName', '更新包文件名为空');
    }
    final segments = trimmed
        .split(_pathSplitRe)
        .where((s) => s.isNotEmpty)
        .toList();
    if (segments.isEmpty) {
      throw ArgumentError.value(rawName, 'rawName', '更新包文件名无效');
    }
    final base = segments.last.replaceAll(_illegalFileNameCharsRe, '_').trim();
    if (base.isEmpty ||
        base == '.' ||
        base == '..' ||
        base.contains('..') ||
        base.endsWith('.') ||
        _windowsReservedNameRe.hasMatch(base)) {
      throw ArgumentError.value(rawName, 'rawName', '更新包文件名包含非法路径穿越或保留设备名');
    }
    return base;
  }

  /// 静默清理临时目录中残留的历史安装包（版本号 <= 当前应用运行版本）以及未完成的临时切片文件。
  static Future<int> cleanOldUpdateFiles({
    String? currentVersion,
    Directory? targetDirectory,
  }) async {
    try {
      final curVer = currentVersion ?? appVersion;
      if (curVer.isEmpty || curVer == '-') return 0;
      final tempDir = targetDirectory ?? await getTemporaryDirectory();
      await AppInstaller.cleanLegacyUpdaterScriptAsync(tempDir: tempDir);

      int deletedCount = 0;
      await for (final entity in tempDir.list(followLinks: false)) {
        if (entity is! File) continue;
        final filename = entity.uri.pathSegments.last;
        if (!filename.startsWith('QustSchedule_')) continue;
        if (_isProtectedActiveDownloadFile(entity.path)) continue;

        // 清理非活跃下载的残留切片碎片
        if (filename.contains('.part')) {
          try {
            await entity.delete();
            deletedCount++;
          } catch (_) {}
          continue;
        }

        final stem = filename.replaceFirst(_updateArtifactExtRe, '');
        final match = _updateArtifactVerRegex.firstMatch(stem);
        if (match != null) {
          final fileVer = match.group(1)!;
          if (compareSemanticVersions(fileVer, curVer) <= 0) {
            try {
              await entity.delete();
              deletedCount++;
            } catch (_) {}
          }
        }
      }
      return deletedCount;
    } catch (_) {
      return 0;
    }
  }

  /// 根据加速代理前缀拼装最终请求/下载链接。
  static String buildProxiedUrl(String rawUrl, String proxyPrefix) {
    final normalized = normalizeUpdateProxyUrl(proxyPrefix);
    if (normalized.isEmpty) return rawUrl;
    return '$normalized/$rawUrl';
  }

  /// 获取当前软件运行平台的架构标识与可读名称。
  static (String archKey, String archDisplay) currentArchitecture() {
    if (Platform.isWindows) {
      return ('windows-x64', 'Windows (64位)');
    }
    if (Platform.isAndroid) {
      try {
        final abi = Abi.current();
        if (abi == Abi.androidArm64) {
          return ('arm64-v8a', 'Android (arm64-v8a 64位)');
        }
        if (abi == Abi.androidArm) {
          return ('armeabi-v7a', 'Android (armeabi-v7a 32位)');
        }
      } catch (_) {}
      return ('arm64-v8a', 'Android (arm64-v8a)');
    }
    return ('unknown', '未知平台');
  }

  /// 异步判定当前 Windows 客户端是否为便携版（绿色免安装解压版），并缓存结果。
  ///
  /// 原理：Inno Setup 安装版在安装时必然于可执行文件同级目录生成 `unins000.exe` 卸载程序；
  /// CI 生成的便携版 zip 解压目录则不存在该文件。
  static Future<bool> isWindowsPortableAsync() async {
    if (!Platform.isWindows) return false;
    final cached = _cachedWindowsPortable;
    if (cached != null) return cached;
    try {
      final exeFile = File(Platform.resolvedExecutable);
      final uninstaller = File(
        '${exeFile.parent.path}${Platform.pathSeparator}unins000.exe',
      );
      final portable = !await uninstaller.exists();
      _cachedWindowsPortable = portable;
      return portable;
    } catch (_) {
      return false;
    }
  }

  /// 匹配适合当前软件自身架构与形态（安装版 / 便携版）的 Release 安装包文件。
  static ReleaseAsset? findTargetAsset(
    List<ReleaseAsset> assets, {
    bool? isPortable,
    bool? isWindows,
    bool? isAndroid,
    String? androidArch,
  }) {
    final onWindows =
        isWindows ?? (isPortable != null ? true : Platform.isWindows);
    if (onWindows) {
      final portable = isPortable ?? (_cachedWindowsPortable ?? false);
      if (portable) {
        // 便携版优先匹配 x64 的 .zip 绿色压缩包
        for (final a in assets) {
          final name = a.name.toLowerCase();
          if (name.endsWith('.zip') && name.contains('windows-x64')) return a;
        }
        for (final a in assets) {
          if (a.name.toLowerCase().endsWith('.zip')) return a;
        }
      } else {
        // 安装版优先匹配 setup.exe 安装向导
        for (final a in assets) {
          final name = a.name.toLowerCase();
          if (name.endsWith('.exe') && name.contains('setup')) return a;
        }
        for (final a in assets) {
          if (a.name.toLowerCase().endsWith('.exe')) return a;
        }
      }
      // 容错兜底：若线上 Release 缺失对应形态，回退匹配另一种 Windows 产物
      for (final a in assets) {
        final name = a.name.toLowerCase();
        if (name.endsWith('.exe') || name.endsWith('.zip')) return a;
      }
      return null;
    }

    final onAndroid = isAndroid ?? Platform.isAndroid;
    if (onAndroid) {
      final archKey = (androidArch ?? currentArchitecture().$1).toLowerCase();
      for (final a in assets) {
        final name = a.name.toLowerCase();
        if (name.endsWith('.apk') && name.contains(archKey)) {
          return a;
        }
      }
      // 仅 64 位架构回退匹配 arm64 变体；32 位设备优先匹配未带架构后缀的通用包，避免误下 64 位包。
      if (archKey.contains('arm64')) {
        for (final a in assets) {
          final name = a.name.toLowerCase();
          if (name.endsWith('.apk') && name.contains('arm64')) return a;
        }
      } else {
        for (final a in assets) {
          final name = a.name.toLowerCase();
          if (name.endsWith('.apk') &&
              !name.contains('arm64') &&
              !name.contains('x86')) {
            return a;
          }
        }
      }
      for (final a in assets) {
        if (a.name.toLowerCase().endsWith('.apk')) return a;
      }
      return null;
    }

    return null;
  }

  /// 探测代理节点的连通性与延迟，并测试是否支持 api.github.com。
  Future<ProxyTestResult> testProxy(String proxyUrl) async {
    final cleanProxy = proxyUrl.trim();
    final stopwatch = Stopwatch()..start();

    // 1. 测试静态下载连通性
    final probeTarget =
        'https://raw.githubusercontent.com/$repoOwner/$repoName/main/pubspec.yaml';
    final targetUrl = buildProxiedUrl(probeTarget, cleanProxy);

    bool isUsable = false;
    int latency = 0;
    HttpClientRequest? probeReq;
    try {
      probeReq = await _client
          .getUrl(Uri.parse(targetUrl))
          .timeout(_probeTimeout);
      probeReq.headers.set('User-Agent', 'QustSchedule-App');
      final response = await probeReq.close().timeout(_probeTimeout);
      stopwatch.stop();
      latency = stopwatch.elapsedMilliseconds;
      isUsable = (response.statusCode >= 200 && response.statusCode < 400);
      await response.drain<void>().timeout(_probeTimeout);
    } catch (_) {
      try {
        probeReq?.abort();
      } catch (_) {}
      return ProxyTestResult(
        proxyUrl: cleanProxy,
        isUsable: false,
        latencyMs: 0,
        supportsApi: false,
        errorMessage: '连接超时或握手失败',
      );
    }

    if (!isUsable) {
      return ProxyTestResult(
        proxyUrl: cleanProxy,
        isUsable: false,
        latencyMs: latency,
        supportsApi: false,
      );
    }

    // 2. 测试是否支持代理 api.github.com
    bool supportsApi = false;
    if (cleanProxy.isEmpty) {
      supportsApi = true;
    } else {
      HttpClientRequest? apiReq;
      try {
        final apiTarget =
            'https://api.github.com/repos/$repoOwner/$repoName/releases/latest';
        final apiUrl = buildProxiedUrl(apiTarget, cleanProxy);
        apiReq = await _client
            .getUrl(Uri.parse(apiUrl))
            .timeout(const Duration(seconds: 4));
        apiReq.headers.set('User-Agent', 'QustSchedule-App');
        final apiResp = await apiReq.close().timeout(
          const Duration(seconds: 4),
        );
        supportsApi = (apiResp.statusCode == 200 || apiResp.statusCode == 403);
        await apiResp.drain<void>().timeout(const Duration(seconds: 4));
      } catch (_) {
        try {
          apiReq?.abort();
        } catch (_) {}
        supportsApi = false;
      }
    }

    return ProxyTestResult(
      proxyUrl: cleanProxy,
      isUsable: true,
      latencyMs: latency,
      supportsApi: supportsApi,
    );
  }

  /// 带多节点轮询回退与 API 针对性降级的更新检查。
  ///
  /// 优先使用用户选中的首选代理；若不支持 API 或连接失败，自动轮询备选代理；
  /// 若所有代理都不支持 API 代理，最终自动降级为直连官方 `api.github.com`。
  Future<UpdateCheckResult> checkForUpdatesWithFallback({
    required String currentVersion,
    required String selectedProxy,
    List<String> backupProxies = const <String>[],
  }) async {
    // 异步清理历史旧版安装包与碎片，不阻塞检查流程
    unawaited(cleanOldUpdateFiles(currentVersion: currentVersion));
    final platformSupported =
        platformSupportedOverride ?? (Platform.isAndroid || Platform.isWindows);
    if (!platformSupported) {
      return const UpdateCheckResult(
        status: UpdateStatus.unsupportedPlatform,
        errorMessage: '当前平台暂不支持应用内更新',
      );
    }

    // 构造候选队列：选中的代理 -> 其余备选代理 -> 官方直连 (空字符串)
    final candidates = _buildCandidates(selectedProxy, backupProxies);

    final rawApiUrl =
        'https://api.github.com/repos/$repoOwner/$repoName/releases/latest';

    String? lastError;
    bool hadRateLimit = false;

    for (final candidate in candidates) {
      final targetUrl = buildProxiedUrl(rawApiUrl, candidate);
      HttpClientRequest? request;
      Future<HttpClientRequest>? pendingReq;
      try {
        pendingReq = _client.getUrl(Uri.parse(targetUrl));
        request = await pendingReq.timeout(_apiTimeout);
        request.headers.set('User-Agent', 'QustSchedule-App');
        request.headers.set('Accept', 'application/vnd.github.v3+json');

        final response = await request.close().timeout(_apiTimeout);
        if (response.statusCode == 403) {
          await response.drain<void>().timeout(_apiTimeout);
          hadRateLimit = true;
          // 若通过直连仍报 403，说明 IP 确实超限
          if (candidate.isEmpty) {
            return const UpdateCheckResult(
              status: UpdateStatus.rateLimited,
              errorMessage: '检查更新过于频繁，已达访问上限，请稍后重试',
            );
          }
          // 代理报 403 时尝试下一个节点
          continue;
        }

        if (response.statusCode == 200) {
          final responseBody = await _readResponseTextBounded(
            response,
            maxBytes: _maxApiResponseBytes,
            timeout: _apiTimeout,
          );
          final json = jsonDecode(responseBody) as Map<String, dynamic>;
          final release = ReleaseInfo.fromJson(json);
          final (_, archDisplay) = currentArchitecture();
          final portable = Platform.isWindows
              ? await isWindowsPortableAsync()
              : null;
          final targetAsset = findTargetAsset(
            release.assets,
            isPortable: portable,
          );

          final hasNew = isVersionNewer(release.version, currentVersion);
          return UpdateCheckResult(
            status: hasNew ? UpdateStatus.hasUpdate : UpdateStatus.noUpdate,
            release: release,
            targetAsset: targetAsset,
            currentArchName: archDisplay,
          );
        }

        await response.drain<void>().timeout(_apiTimeout);
        // 400（很多只代理文件的 gh-proxy 遇到 api 会报 400）或 502：继续尝试下一节点
        lastError = 'HTTP ${response.statusCode}';
      } catch (e) {
        if (request != null) {
          _abortLateRequest(request);
        } else if (pendingReq != null) {
          unawaited(pendingReq.then(_abortLateRequest, onError: (Object _) {}));
        }
        lastError = e.toString();
        continue;
      }
    }

    if (hadRateLimit) {
      return const UpdateCheckResult(
        status: UpdateStatus.rateLimited,
        errorMessage: '检查更新过于频繁，已达到访问上限，请稍后再试',
      );
    }

    return UpdateCheckResult(
      status: UpdateStatus.networkError,
      errorMessage: '网络连接超时或所有代理节点不可用 ($lastError)',
    );
  }

  List<String> _buildCandidates(
    String selectedProxy,
    List<String> backupProxies,
  ) {
    final candidates = <String>[selectedProxy.trim()];
    for (final p in backupProxies) {
      final clean = p.trim();
      if (!candidates.contains(clean)) candidates.add(clean);
    }
    if (!candidates.contains('')) {
      candidates.add(''); // 确保最后总有直连兜底
    }
    return candidates;
  }

  /// 解析标准 `sha256sum` 生成的校验清单（支持 `./` 或 `*` 前缀）。
  static Map<String, String> parseSha256Sums(String content) {
    final result = <String, String>{};
    for (final rawLine in LineSplitter.split(content)) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      final match = _sha256LineRe.firstMatch(line);
      if (match == null) continue;
      final digest = match.group(1)!.toLowerCase();
      var filePath = match.group(2)!.trim();
      if (filePath.startsWith('./') || filePath.startsWith(r'.\')) {
        filePath = filePath.substring(2);
      }
      final fileName = filePath.split(_pathSplitRe).last;
      if (fileName.isNotEmpty) {
        result[fileName] = digest;
      }
    }
    return result;
  }

  /// 从 Release 的 `SHA256SUMS` 产物中查询目标安装包对应的 SHA-256 摘要。
  Future<String?> fetchExpectedSha256({
    required ReleaseInfo release,
    required ReleaseAsset targetAsset,
    String selectedProxy = '',
    List<String> backupProxies = const <String>[],
    CancelToken? cancelToken,
  }) async {
    if (cancelToken?.isCancelled == true) return null;
    ReleaseAsset? sumAsset;
    for (final asset in release.assets) {
      if (asset.name.toUpperCase() == 'SHA256SUMS') {
        sumAsset = asset;
        break;
      }
    }
    if (sumAsset == null || sumAsset.downloadUrl.isEmpty) return null;

    final candidates = _buildCandidates(selectedProxy, backupProxies);
    for (final candidate in candidates) {
      if (cancelToken?.isCancelled == true) return null;
      final url = buildProxiedUrl(sumAsset.downloadUrl, candidate);
      HttpClientRequest? activeReq;
      final cancelSignal = Completer<void>();
      void onCancelled() {
        try {
          activeReq?.abort();
        } catch (_) {}
        if (!cancelSignal.isCompleted) {
          cancelSignal.complete();
        }
      }

      cancelToken?.addListener(onCancelled);
      try {
        final req = await _raceWithCancel(
          _client.getUrl(Uri.parse(url)).timeout(_apiTimeout),
          cancelSignal,
          onLateValue: _abortLateRequest,
        );
        activeReq = req;
        if (cancelToken?.isCancelled == true) {
          _abortLateRequest(req);
          return null;
        }
        req.headers.set('User-Agent', browserUserAgent);
        final res = await _raceWithCancel(
          req.close().timeout(_apiTimeout),
          cancelSignal,
          onLateValue: _cancelLateResponse,
        );
        if (res.statusCode != HttpStatus.ok) {
          await _raceWithCancel(
            res.drain<void>().timeout(_apiTimeout),
            cancelSignal,
          );
          continue;
        }
        final body = await _raceWithCancel(
          _readResponseTextBounded(
            res,
            maxBytes: _maxSha256SumsBytes,
            timeout: _apiTimeout,
          ),
          cancelSignal,
        );
        final digest = parseSha256Sums(body)[targetAsset.name];
        if (digest != null && digest.isNotEmpty) {
          return digest;
        }
      } catch (_) {
        if (cancelToken?.isCancelled == true) return null;
        continue;
      } finally {
        cancelToken?.removeListener(onCancelled);
      }
    }
    return null;
  }

  /// 带多节点轮询回退与 3 线程并发分块加速的安装包下载方法。
  Future<File> downloadAssetWithFallback({
    required ReleaseAsset asset,
    required String selectedProxy,
    List<String> backupProxies = const <String>[],
    required void Function(DownloadProgress progress) onProgress,
    void Function(String proxyUrl)? onProxySwitched,
    CancelToken? cancelToken,
    String? expectedSha256,
    Directory? targetDirectory,
  }) async {
    final candidates = _buildCandidates(selectedProxy, backupProxies);

    final tempDir = targetDirectory ?? await getTemporaryDirectory();
    final safeName = sanitizeAssetFileName(asset.name);
    final file = File('${tempDir.path}${Platform.pathSeparator}$safeName');
    final activeKey = _normalizePathKey(file.path);
    _acquireActiveDownloadKey(activeKey);

    try {
      // 1. 本地完整性嗅探与复用：若本地已存在同名且大小完全匹配的文件，直接跳过网络下载（0秒秒进安装）
      if (await file.exists()) {
        try {
          final localLen = await file.length();
          if (localLen == asset.size && asset.size > 0) {
            bool valid = true;
            if (expectedSha256 != null && expectedSha256.isNotEmpty) {
              final digestHex = await _computeFileSha256(file.path);
              valid = digestHex == expectedSha256.trim().toLowerCase();
            }
            if (valid) {
              onProgress(
                DownloadProgress(
                  receivedBytes: localLen,
                  totalBytes: localLen,
                  speedBytesPerSec: 0,
                ),
              );
              return file;
            }
          }
        } catch (_) {}

        // 本地文件不完整或校验未通过，清理后重新下载
        try {
          await file.delete();
        } catch (_) {}
      }

      Object? lastError;

      for (final candidate in candidates) {
        if (cancelToken?.isCancelled == true) {
          throw Exception('下载已取消');
        }

        if (await file.exists()) {
          try {
            await file.delete();
          } catch (_) {}
        }

        onProxySwitched?.call(candidate);

        final downloadUrl = buildProxiedUrl(asset.downloadUrl, candidate);

        HttpClientRequest? activeProbeReq;
        final probeCancelSignal = Completer<void>();
        void onProbeCancelled() {
          try {
            activeProbeReq?.abort();
          } catch (_) {}
          if (!probeCancelSignal.isCompleted) {
            probeCancelSignal.complete();
          }
        }

        cancelToken?.addListener(onProbeCancelled);
        try {
          // 先发送 Range 探测请求：检查服务端是否支持 206 Partial Content，并读取精准文件总长
          final probeReq = await _raceWithCancel(
            _client
                .getUrl(Uri.parse(downloadUrl))
                .timeout(_downloadConnectTimeout),
            probeCancelSignal,
            onLateValue: _abortLateRequest,
          );
          activeProbeReq = probeReq;
          if (cancelToken?.isCancelled == true) {
            _abortLateRequest(probeReq);
            throw Exception('下载已取消');
          }

          probeReq.headers.set('User-Agent', browserUserAgent);
          probeReq.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
          probeReq.headers.set(HttpHeaders.rangeHeader, 'bytes=0-0');
          probeReq.headers.set(HttpHeaders.acceptHeader, '*/*');
          probeReq.headers.set(HttpHeaders.connectionHeader, 'keep-alive');

          final probeRes = await _raceWithCancel(
            probeReq.close().timeout(_downloadConnectTimeout),
            probeCancelSignal,
            onLateValue: _cancelLateResponse,
          );

          if (probeRes.statusCode == HttpStatus.partialContent) {
            if (_isUnexpectedHtmlForBinaryAsset(probeRes, asset.name)) {
              await _raceWithCancel(
                probeRes.drain<void>().timeout(_downloadConnectTimeout),
                probeCancelSignal,
              );
              lastError = HttpException(
                '代理返回了网页内容而非安装包',
                uri: Uri.parse(downloadUrl),
              );
              continue;
            }
            // 服务端支持 Range (206)：严格校验 Content-Range 起止与权威体积
            final parsedRange = _parseContentRange(
              probeRes.headers.value(HttpHeaders.contentRangeHeader),
            );
            await _raceWithCancel(
              probeRes.drain<void>().timeout(_downloadConnectTimeout),
              probeCancelSignal,
            );
            if (parsedRange == null ||
                parsedRange.start != 0 ||
                parsedRange.end != 0) {
              lastError = HttpException(
                '206 响应 Content-Range 异常',
                uri: Uri.parse(downloadUrl),
              );
              continue;
            }
            if (asset.size > 0 &&
                parsedRange.total != null &&
                parsedRange.total != asset.size) {
              lastError = HttpException(
                '文件大小不匹配（期望 ${asset.size}，实际 ${parsedRange.total}）',
                uri: Uri.parse(downloadUrl),
              );
              continue;
            }
            final totalBytes = parsedRange.total ?? asset.size;

            if (totalBytes >= _minChunkingBytes) {
              try {
                // 文件大于 4MB 且支持 Range：优先开启 3 线程并发分块极速下载
                await _downloadMultiChunk(
                  downloadUrl: downloadUrl,
                  targetFile: file,
                  totalBytes: totalBytes,
                  onProgress: onProgress,
                  cancelToken: cancelToken,
                );
              } catch (chunkError) {
                if (cancelToken?.isCancelled == true) rethrow;
                // 若该节点对并发切片限流或连接中断，立即在该节点内平滑回退单线程直通流
                await _downloadSingleUrl(
                  downloadUrl: downloadUrl,
                  assetName: asset.name,
                  targetFile: file,
                  totalBytes: totalBytes,
                  expectedSize: asset.size,
                  onProgress: onProgress,
                  cancelToken: cancelToken,
                );
              }
            } else {
              // 小文件开销不大，走单连接直通
              await _downloadSingleUrl(
                downloadUrl: downloadUrl,
                assetName: asset.name,
                targetFile: file,
                totalBytes: totalBytes,
                expectedSize: asset.size,
                onProgress: onProgress,
                cancelToken: cancelToken,
              );
            }
          } else if (probeRes.statusCode == HttpStatus.ok) {
            if (_isUnexpectedHtmlForBinaryAsset(probeRes, asset.name)) {
              await _raceWithCancel(
                probeRes.drain<void>().timeout(_downloadConnectTimeout),
                probeCancelSignal,
              );
              lastError = HttpException(
                '代理返回了网页内容而非安装包',
                uri: Uri.parse(downloadUrl),
              );
              continue;
            }
            if (asset.size > 0 &&
                probeRes.contentLength > 0 &&
                probeRes.contentLength != asset.size) {
              await _raceWithCancel(
                probeRes.drain<void>().timeout(_downloadConnectTimeout),
                probeCancelSignal,
              );
              lastError = HttpException(
                '文件大小不匹配（期望 ${asset.size}，实际 ${probeRes.contentLength}）',
                uri: Uri.parse(downloadUrl),
              );
              continue;
            }
            // 服务端忽略了 Range 返回了 200，说明不支持 Range，但此时流已就绪！
            // 零额外网络握手，直接复用当前响应流作为单线程下载
            final totalBytes = asset.size > 0
                ? asset.size
                : (probeRes.contentLength > 0 ? probeRes.contentLength : 0);
            await _downloadSingleStream(
              response: probeRes,
              targetFile: file,
              totalBytes: totalBytes,
              onProgress: onProgress,
              cancelToken: cancelToken,
            );
          } else {
            await _raceWithCancel(
              probeRes.drain<void>().timeout(_downloadConnectTimeout),
              probeCancelSignal,
            );
            lastError = HttpException(
              'HTTP ${probeRes.statusCode}',
              uri: Uri.parse(downloadUrl),
            );
            continue;
          }

          // SHA256 校验（卸载至后台 Isolate 避免大安装包哈希阻塞 UI 线程）
          if (expectedSha256 != null && expectedSha256.isNotEmpty) {
            final digestHex = await _computeFileSha256(file.path);
            if (cancelToken?.isCancelled == true) {
              try {
                if (await file.exists()) await file.delete();
              } catch (_) {}
              throw Exception('下载已取消');
            }
            if (digestHex != expectedSha256.trim().toLowerCase()) {
              await file.delete();
              throw StateError('文件校验不匹配，安装包可能已损坏或被篡改');
            }
          }

          return file;
        } catch (e) {
          if (cancelToken?.isCancelled == true) {
            try {
              if (await file.exists()) await file.delete();
            } catch (_) {}
            rethrow;
          }
          lastError = e;
          continue;
        } finally {
          cancelToken?.removeListener(onProbeCancelled);
        }
      }

      throw Exception('所有加速节点与直连下载均尝试失败: $lastError');
    } finally {
      _releaseActiveDownloadKey(activeKey);
    }
  }

  /// 3 线程并发分块下载并在完成后自动组装。
  Future<void> _downloadMultiChunk({
    required String downloadUrl,
    required File targetFile,
    required int totalBytes,
    required void Function(DownloadProgress progress) onProgress,
    CancelToken? cancelToken,
  }) async {
    const numChunks = maxConcurrentChunks;
    final chunkSize = totalBytes ~/ numChunks;

    final workerReceived = List<int>.filled(numChunks, 0);
    var lastReportTime = DateTime.now();
    var lastTotalBytes = 0;
    var currentSpeed = 0.0;

    void reportProgress() {
      final now = DateTime.now();
      final elapsedMs = now.difference(lastReportTime).inMilliseconds;
      final currentTotal = workerReceived.fold<int>(0, (sum, val) => sum + val);

      if (elapsedMs >= 350 || currentTotal >= totalBytes) {
        if (elapsedMs > 0) {
          final instantSpeed =
              (currentTotal - lastTotalBytes) / (elapsedMs / 1000.0);
          currentSpeed = currentSpeed == 0.0
              ? instantSpeed
              : 0.7 * instantSpeed + 0.3 * currentSpeed;
        }
        lastReportTime = now;
        lastTotalBytes = currentTotal;

        onProgress(
          DownloadProgress(
            receivedBytes: currentTotal.clamp(0, totalBytes),
            totalBytes: totalBytes,
            speedBytesPerSec: currentSpeed,
          ),
        );
      }
    }

    final chunkCancel = CancelToken();
    void propagateCancel() => chunkCancel.cancel();
    cancelToken?.addListener(propagateCancel);

    final futures = <Future<void>>[];
    final partFiles = <File>[];

    for (int i = 0; i < numChunks; i++) {
      final start = i * chunkSize;
      final end = (i == numChunks - 1)
          ? (totalBytes - 1)
          : ((i + 1) * chunkSize - 1);
      final partFile = File('${targetFile.path}.part$i');
      partFiles.add(partFile);

      futures.add(
        _downloadSingleChunk(
          downloadUrl: downloadUrl,
          partFile: partFile,
          start: start,
          end: end,
          totalBytes: totalBytes,
          workerIndex: i,
          onBytes: (receivedInChunk) {
            workerReceived[i] = receivedInChunk;
            reportProgress();
          },
          cancelToken: chunkCancel,
        ).catchError((Object e, StackTrace st) {
          chunkCancel.cancel();
          Error.throwWithStackTrace(e, st);
        }),
      );
    }

    try {
      await Future.wait(futures, eagerError: true);

      if (cancelToken?.isCancelled == true || chunkCancel.isCancelled) {
        throw Exception('下载已取消');
      }

      // 所有切片下载成功，合并分片文件
      final outSink = targetFile.openWrite();
      try {
        for (final part in partFiles) {
          await outSink.addStream(part.openRead());
          try {
            await part.delete();
          } catch (_) {}
        }
        await outSink.flush();
      } finally {
        try {
          await outSink.close();
        } catch (_) {}
      }
    } catch (e) {
      // 发生异常或取消时先通知其余分片取消，待所有文件句柄关闭后再清理碎片。
      chunkCancel.cancel();
      await Future.wait(futures.map((f) => f.catchError((Object _) {})));
      for (final part in partFiles) {
        try {
          if (await part.exists()) await part.delete();
        } catch (_) {}
      }
      try {
        if (await targetFile.exists()) await targetFile.delete();
      } catch (_) {}
      rethrow;
    } finally {
      cancelToken?.removeListener(propagateCancel);
    }
  }

  void _abortLateRequest(HttpClientRequest request) {
    try {
      request.abort();
    } catch (_) {}
  }

  void _cancelLateResponse(HttpClientResponse response) {
    try {
      response
          .listen((_) {}, onError: (Object _) {}, cancelOnError: true)
          .cancel();
    } catch (_) {}
  }

  Future<T> _raceWithCancel<T>(
    Future<T> future,
    Completer<void> cancelSignal, {
    void Function(T value)? onLateValue,
  }) {
    if (cancelSignal.isCompleted) {
      if (onLateValue != null) {
        future.then((value) {
          try {
            onLateValue(value);
          } catch (_) {}
        }, onError: (Object _) {});
      } else {
        future.ignore();
      }
      return Future<T>.error(Exception('下载已取消'));
    }
    final out = Completer<T>();
    future.then(
      (value) {
        if (!out.isCompleted) {
          out.complete(value);
        } else if (onLateValue != null) {
          try {
            onLateValue(value);
          } catch (_) {}
        }
      },
      onError: (Object error, StackTrace st) {
        if (!out.isCompleted) out.completeError(error, st);
      },
    );
    cancelSignal.future.then((_) {
      if (!out.isCompleted) out.completeError(Exception('下载已取消'));
    });
    return out.future;
  }

  /// 单个切片的工作线程下载流。
  Future<void> _downloadSingleChunk({
    required String downloadUrl,
    required File partFile,
    required int start,
    required int end,
    required int totalBytes,
    required int workerIndex,
    required void Function(int receivedInChunk) onBytes,
    CancelToken? cancelToken,
  }) async {
    if (cancelToken?.isCancelled == true) {
      throw Exception('下载已取消');
    }
    if (await partFile.exists()) {
      try {
        await partFile.delete();
      } catch (_) {}
    }

    HttpClientRequest? activeReq;
    final cancelSignal = Completer<void>();
    void onCancelled() {
      try {
        activeReq?.abort();
      } catch (_) {}
      if (!cancelSignal.isCompleted) {
        cancelSignal.complete();
      }
    }

    cancelToken?.addListener(onCancelled);
    try {
      final request = await _raceWithCancel(
        _client.getUrl(Uri.parse(downloadUrl)).timeout(_downloadConnectTimeout),
        cancelSignal,
        onLateValue: _abortLateRequest,
      );
      activeReq = request;
      if (cancelToken?.isCancelled == true) {
        _abortLateRequest(request);
        throw Exception('下载已取消');
      }

      request.headers.set('User-Agent', browserUserAgent);
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      request.headers.set(HttpHeaders.rangeHeader, 'bytes=$start-$end');
      request.headers.set(HttpHeaders.acceptHeader, '*/*');
      request.headers.set(HttpHeaders.connectionHeader, 'keep-alive');

      final response = await _raceWithCancel(
        request.close().timeout(_downloadConnectTimeout),
        cancelSignal,
        onLateValue: _cancelLateResponse,
      );

      if (response.statusCode != HttpStatus.partialContent) {
        try {
          await _raceWithCancel(
            response.drain<void>().timeout(_downloadConnectTimeout),
            cancelSignal,
          );
        } catch (e) {
          if (cancelSignal.isCompleted) {
            _cancelLateResponse(response);
          }
          rethrow;
        }
        throw HttpException(
          'Chunk $workerIndex HTTP ${response.statusCode}',
          uri: Uri.parse(downloadUrl),
        );
      }

      final parsedRange = _parseContentRange(
        response.headers.value(HttpHeaders.contentRangeHeader),
      );
      if (parsedRange == null ||
          parsedRange.start != start ||
          parsedRange.end != end ||
          (parsedRange.total != null &&
              totalBytes > 0 &&
              parsedRange.total != totalBytes)) {
        try {
          await _raceWithCancel(
            response.drain<void>().timeout(_downloadConnectTimeout),
            cancelSignal,
          );
        } catch (e) {
          if (cancelSignal.isCompleted) {
            _cancelLateResponse(response);
          }
          rethrow;
        }
        throw HttpException(
          'Chunk $workerIndex Content-Range 不匹配',
          uri: Uri.parse(downloadUrl),
        );
      }

      final expectedBytes = end - start + 1;
      final raf = await partFile.open(mode: FileMode.write);
      var received = 0;
      StreamSubscription<List<int>>? subscription;
      Timer? idleTimer;
      final streamDone = Completer<void>();
      var streamFailed = false;
      Future<void> writeChain = Future<void>.value();

      void failStream(Object error, [StackTrace? st]) {
        streamFailed = true;
        idleTimer?.cancel();
        if (!streamDone.isCompleted) {
          streamDone.completeError(error, st);
        }
      }

      void resetIdleTimer() {
        idleTimer?.cancel();
        idleTimer = Timer(_downloadIdleTimeout, () {
          try {
            activeReq?.abort();
          } catch (_) {}
          failStream(
            TimeoutException('Chunk $workerIndex stream idle timeout'),
          );
        });
      }

      try {
        resetIdleTimer();
        subscription = response.listen(
          (chunk) {
            if (streamFailed || cancelToken?.isCancelled == true) {
              if (cancelToken?.isCancelled == true) {
                failStream(Exception('下载已取消'));
              }
              return;
            }
            resetIdleTimer();
            if (received + chunk.length > expectedBytes) {
              failStream(
                HttpException(
                  'Chunk $workerIndex 超出预期长度: 预期 $expectedBytes 字节',
                  uri: Uri.parse(downloadUrl),
                ),
              );
              return;
            }
            // 背压控制：暂停读流直至本次磁盘写入完成，防止快网慢盘导致内存无限堆积。
            final sub = subscription;
            sub?.pause();
            writeChain = writeChain.then((_) async {
              if (streamFailed || cancelToken?.isCancelled == true) return;
              try {
                await raf.writeFrom(chunk);
                received += chunk.length;
                onBytes(received);
              } catch (err, st) {
                failStream(err, st);
                return;
              }
              if (!streamFailed && cancelToken?.isCancelled != true) {
                sub?.resume();
              }
            });
          },
          onError: (Object error, StackTrace st) {
            failStream(error, st);
          },
          onDone: () {
            idleTimer?.cancel();
            unawaited(
              writeChain.whenComplete(() {
                if (streamDone.isCompleted) return;
                if (received != expectedBytes) {
                  streamDone.completeError(
                    HttpException(
                      'Chunk $workerIndex 传输未完成: 接收 $received 字节，预期 $expectedBytes 字节',
                      uri: Uri.parse(downloadUrl),
                    ),
                  );
                } else {
                  streamDone.complete();
                }
              }),
            );
          },
          cancelOnError: true,
        );

        await _raceWithCancel(streamDone.future, cancelSignal);
        await writeChain;
        await raf.flush();
      } finally {
        idleTimer?.cancel();
        try {
          await subscription?.cancel();
        } catch (_) {}
        try {
          await writeChain;
        } catch (_) {}
        try {
          await raf.close();
        } catch (_) {}
      }
    } finally {
      cancelToken?.removeListener(onCancelled);
    }
  }

  /// 发起单连接 GET 请求并验证 HTTP 200 后交由直通流处理器落盘。
  Future<void> _downloadSingleUrl({
    required String downloadUrl,
    required String assetName,
    required File targetFile,
    required int totalBytes,
    required int expectedSize,
    required void Function(DownloadProgress progress) onProgress,
    CancelToken? cancelToken,
  }) async {
    if (cancelToken?.isCancelled == true) {
      throw Exception('下载已取消');
    }

    HttpClientRequest? activeReq;
    final cancelSignal = Completer<void>();
    void onCancelled() {
      try {
        activeReq?.abort();
      } catch (_) {}
      if (!cancelSignal.isCompleted) {
        cancelSignal.complete();
      }
    }

    cancelToken?.addListener(onCancelled);
    try {
      final singleReq = await _raceWithCancel(
        _client.getUrl(Uri.parse(downloadUrl)).timeout(_downloadConnectTimeout),
        cancelSignal,
        onLateValue: _abortLateRequest,
      );
      activeReq = singleReq;
      if (cancelToken?.isCancelled == true) {
        _abortLateRequest(singleReq);
        throw Exception('下载已取消');
      }
      singleReq.headers.set('User-Agent', browserUserAgent);
      singleReq.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      singleReq.headers.set(HttpHeaders.acceptHeader, '*/*');
      singleReq.headers.set(HttpHeaders.connectionHeader, 'keep-alive');
      final singleRes = await _raceWithCancel(
        singleReq.close().timeout(_downloadConnectTimeout),
        cancelSignal,
        onLateValue: _cancelLateResponse,
      );
      if (singleRes.statusCode != HttpStatus.ok) {
        try {
          await _raceWithCancel(
            singleRes.drain<void>().timeout(_downloadConnectTimeout),
            cancelSignal,
          );
        } catch (e) {
          if (cancelSignal.isCompleted) {
            _cancelLateResponse(singleRes);
          }
          rethrow;
        }
        throw HttpException(
          'HTTP ${singleRes.statusCode}',
          uri: Uri.parse(downloadUrl),
        );
      }
      if (_isUnexpectedHtmlForBinaryAsset(singleRes, assetName)) {
        try {
          await _raceWithCancel(
            singleRes.drain<void>().timeout(_downloadConnectTimeout),
            cancelSignal,
          );
        } catch (_) {
          if (cancelSignal.isCompleted) _cancelLateResponse(singleRes);
          rethrow;
        }
        throw HttpException('代理返回了网页内容而非安装包', uri: Uri.parse(downloadUrl));
      }
      if (expectedSize > 0 &&
          singleRes.contentLength > 0 &&
          singleRes.contentLength != expectedSize) {
        try {
          await _raceWithCancel(
            singleRes.drain<void>().timeout(_downloadConnectTimeout),
            cancelSignal,
          );
        } catch (_) {
          if (cancelSignal.isCompleted) _cancelLateResponse(singleRes);
          rethrow;
        }
        throw HttpException(
          '文件大小不匹配（期望 $expectedSize，实际 ${singleRes.contentLength}）',
          uri: Uri.parse(downloadUrl),
        );
      }
      await _downloadSingleStream(
        response: singleRes,
        targetFile: targetFile,
        totalBytes: totalBytes,
        onProgress: onProgress,
        cancelToken: cancelToken,
      );
    } finally {
      cancelToken?.removeListener(onCancelled);
    }
  }

  /// 单线程直通下载流处理（带零额外网络握手与平滑限频更新）。
  Future<void> _downloadSingleStream({
    required HttpClientResponse response,
    required File targetFile,
    required int totalBytes,
    required void Function(DownloadProgress progress) onProgress,
    CancelToken? cancelToken,
  }) async {
    if (cancelToken?.isCancelled == true) {
      _cancelLateResponse(response);
      throw Exception('下载已取消');
    }

    final raf = await targetFile.open(mode: FileMode.write);
    var receivedBytes = 0;
    var lastTime = DateTime.now();
    var lastBytes = 0;
    var currentSpeed = 0.0;

    StreamSubscription<List<int>>? subscription;
    Timer? idleTimer;
    final streamDone = Completer<void>();
    final cancelSignal = Completer<void>();
    var streamFailed = false;
    Future<void> writeChain = Future<void>.value();

    void failStream(Object error, [StackTrace? st]) {
      streamFailed = true;
      idleTimer?.cancel();
      if (!streamDone.isCompleted) {
        streamDone.completeError(error, st);
      }
    }

    void resetIdleTimer() {
      idleTimer?.cancel();
      idleTimer = Timer(_downloadIdleTimeout, () {
        failStream(TimeoutException('Download stream idle timeout'));
      });
    }

    void onCancelled() {
      if (!cancelSignal.isCompleted) {
        cancelSignal.complete();
      }
    }

    cancelToken?.addListener(onCancelled);
    var shouldDeleteTarget = false;

    try {
      resetIdleTimer();
      subscription = response.listen(
        (chunk) {
          if (streamFailed || cancelToken?.isCancelled == true) {
            if (cancelToken?.isCancelled == true) {
              failStream(Exception('下载已取消'));
            }
            return;
          }
          resetIdleTimer();
          // 背压控制：单帧落盘完成后恢复读流，防快网慢盘 OOM。
          final sub = subscription;
          sub?.pause();
          writeChain = writeChain.then((_) async {
            if (streamFailed || cancelToken?.isCancelled == true) return;
            try {
              await raf.writeFrom(chunk);
              receivedBytes += chunk.length;
            } catch (err, st) {
              failStream(err, st);
              return;
            }

            final now = DateTime.now();
            final elapsedMs = now.difference(lastTime).inMilliseconds;
            if (elapsedMs >= 350 || receivedBytes == totalBytes) {
              if (elapsedMs > 0) {
                final instantSpeed =
                    (receivedBytes - lastBytes) / (elapsedMs / 1000.0);
                currentSpeed = currentSpeed == 0.0
                    ? instantSpeed
                    : 0.7 * instantSpeed + 0.3 * currentSpeed;
              }
              lastTime = now;
              lastBytes = receivedBytes;
              onProgress(
                DownloadProgress(
                  receivedBytes: receivedBytes,
                  totalBytes: totalBytes,
                  speedBytesPerSec: currentSpeed,
                ),
              );
            }
            if (!streamFailed && cancelToken?.isCancelled != true) {
              sub?.resume();
            }
          });
        },
        onError: (Object error, StackTrace st) {
          failStream(error, st);
        },
        onDone: () {
          idleTimer?.cancel();
          unawaited(
            writeChain.whenComplete(() {
              if (streamDone.isCompleted) return;
              if (totalBytes > 0 && receivedBytes != totalBytes) {
                streamDone.completeError(
                  HttpException(
                    '下载流传输长度异常: 实际接收 $receivedBytes 字节，预期 $totalBytes 字节',
                  ),
                );
              } else {
                streamDone.complete();
              }
            }),
          );
        },
        cancelOnError: true,
      );

      await _raceWithCancel(streamDone.future, cancelSignal);
      await writeChain;
      await raf.flush();
    } catch (_) {
      shouldDeleteTarget = true;
      rethrow;
    } finally {
      cancelToken?.removeListener(onCancelled);
      idleTimer?.cancel();
      try {
        await subscription?.cancel();
      } catch (_) {}
      try {
        await writeChain;
      } catch (_) {}
      try {
        await raf.close();
      } catch (_) {}
      if (shouldDeleteTarget) {
        try {
          if (await targetFile.exists()) await targetFile.delete();
        } catch (_) {}
      }
    }
  }
}

Future<String> _computeFileSha256(String filePath) {
  return Isolate.run(() async {
    final digest = await sha256.bind(File(filePath).openRead()).first;
    return digest.toString().toLowerCase();
  });
}

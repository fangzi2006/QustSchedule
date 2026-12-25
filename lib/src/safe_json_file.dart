/// 具备「路径级串行队列 + 临时文件原子替换 + `.bak` 自动自愈备份」的安全 JSON 文件管家。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

/// 触发后台 Isolate 解析的 JSON 文本长度阈值（128KB 字符），
/// 中小文件（如 20KB~60KB 课表缓存）在主线程原地 `jsonDecode` 仅耗时 ~1ms，
/// 避免冷启动期间 spawn Isolate 与跨 Isolate 对象拷贝带来数十毫秒额外延迟。
const int isolateJsonDecodeThreshold = 128 * 1024;

/// 单个安全 JSON 文件的读取结果。
class SafeJsonReadResult {
  const SafeJsonReadResult({
    required this.data,
    this.recoveredFromBackup = false,
    this.hadUnrecoverableCorruption = false,
  });

  /// 解析并校验通过的 JSON 对象；若无可用文件或均损坏则为 `null`。
  final Object? data;

  /// 主文件异常后是否从 `.bak` 自动恢复成功。
  final bool recoveredFromBackup;

  /// 是否检测到磁盘上存在文件但主文件与备份均已损坏、无法恢复。
  final bool hadUnrecoverableCorruption;
}

class _FileSignature {
  const _FileSignature({required this.size, required this.modifiedMicros});

  factory _FileSignature.fromStat(FileStat stat) => _FileSignature(
    size: stat.size,
    modifiedMicros: stat.modified.microsecondsSinceEpoch,
  );

  final int size;
  final int modifiedMicros;

  bool matches(FileStat stat) =>
      stat.size == size &&
      stat.modified.microsecondsSinceEpoch == modifiedMicros;
}

class _PendingWrite {
  _PendingWrite(this.buildPayload);

  Object? Function() buildPayload;
  final Completer<void> completer = Completer<void>();
  bool canceled = false;
}

/// 统一保障本地设置与离线缓存读/改/写安全的文件操作工具：
/// 1. 同一文件路径下的读取、修改、写入、清空共享同一条串行异步队列（Windows 归一化大小写与路径分隔符），杜绝并发覆写冲突；
/// 2. 连续全量写入自动合并为最新一份（最多 1 个写入中 + 1 个最新待写），防止连点堆积长队列；
/// 3. 写入先落 `.tmp` 并强制单次 `flush: true`，确认完好后将已知健康的旧主文件元数据级重命名为 `.bak`，再原子替换主文件；
/// 4. 开启备份时保留最后一份确认完好的 `.bak` 副本；主文件破损或丢失时自动救回并自愈。
class SafeJsonFile {
  SafeJsonFile(this.file, {this.keepBackup = true})
    : _lockKey = normalizeLockKey(file.absolute.path);

  final File file;
  final bool keepBackup;
  final String _lockKey;

  File get backupFile => File('${file.path}.bak');
  File get _tempFile => File('${file.path}.tmp');
  File get _backupTempFile => File('${file.path}.bak.tmp');

  static final RegExp _multiBackslash = RegExp(r'\\+');
  static final Map<String, Future<void>> _queues = <String, Future<void>>{};
  static final Map<String, _PendingWrite> _pendingWrites =
      <String, _PendingWrite>{};
  static final Map<String, _FileSignature> _verifiedPrimaries =
      <String, _FileSignature>{};

  /// 归一化串行锁键：Windows 下统一分隔符、折叠多余反斜杠并转小写，
  /// 避免同文件因 `/` 与 `\` 或大小写不同落入两条并发队列。
  static String normalizeLockKey(String path, {bool? isWindows}) {
    final windows = isWindows ?? Platform.isWindows;
    if (!windows) return path;
    var normalized = path.replaceAll('/', '\\');
    final isUnc = normalized.startsWith(r'\\');
    normalized = normalized.replaceAll(_multiBackslash, '\\');
    if (isUnc) normalized = '\\$normalized';
    return normalized.toLowerCase();
  }

  Future<T> _synchronized<T>(Future<T> Function() action) {
    final prev = _queues[_lockKey] ?? Future<void>.value();
    final completer = Completer<T>();
    final next = prev.whenComplete(() async {
      try {
        completer.complete(await action());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    _queues[_lockKey] = next;
    next.whenComplete(() {
      if (identical(_queues[_lockKey], next)) {
        _queues.remove(_lockKey);
      }
    });
    return completer.future;
  }

  /// 安全读取并校验 JSON；若主文件损坏或丢失则尝试从 `.bak` 自动自愈恢复。
  Future<SafeJsonReadResult> readJson({
    bool Function(Object? decoded)? isValid,
  }) {
    // 封口之前的待合并写入批次，避免后续写入越过当前读取重排。
    _pendingWrites.remove(_lockKey);
    return _synchronized(() => _readLocked(isValid: isValid));
  }

  /// 排队并以原子替换方式写入最新内容；默认合并待写队列中的过期中间快照。
  Future<void> writeJson(
    Object? Function() buildPayload, {
    bool coalesce = true,
  }) {
    if (!coalesce) {
      _pendingWrites.remove(_lockKey);
      return _synchronized(() async {
        final payload = buildPayload();
        await _writeEncodedLocked(jsonEncode(payload));
      });
    }

    final existing = _pendingWrites[_lockKey];
    if (existing != null) {
      existing.buildPayload = buildPayload;
      return existing.completer.future;
    }

    final pending = _PendingWrite(buildPayload);
    _pendingWrites[_lockKey] = pending;
    unawaited(
      _synchronized(() async {
        if (identical(_pendingWrites[_lockKey], pending)) {
          _pendingWrites.remove(_lockKey);
        }
        if (pending.canceled) {
          if (!pending.completer.isCompleted) {
            pending.completer.complete();
          }
          return;
        }
        try {
          final payload = pending.buildPayload();
          await _writeEncodedLocked(jsonEncode(payload));
          if (!pending.completer.isCompleted) {
            pending.completer.complete();
          }
        } catch (error, stackTrace) {
          if (!pending.completer.isCompleted) {
            pending.completer.completeError(error, stackTrace);
          }
        }
      }),
    );
    return pending.completer.future;
  }

  /// 在同一串行锁内完成「安全读取 -> 变更合并 -> 原子写回」，防止多方并发修改互相覆盖。
  Future<void> updateJson({
    bool Function(Object? decoded)? isValid,
    required Object? Function(Object? current) transform,
  }) {
    _pendingWrites.remove(_lockKey);
    return _synchronized(() async {
      final readResult = await _readLocked(isValid: isValid);
      final updated = transform(readResult.data);
      await _writeEncodedLocked(jsonEncode(updated));
    });
  }

  /// 清理主文件及其 `.bak` 备份与 `.tmp` 残留临时文件，并取消尚未落盘的待写快照。
  Future<void> clear() {
    final pending = _pendingWrites.remove(_lockKey);
    if (pending != null) {
      pending.canceled = true;
    }
    return _synchronized(() async {
      _verifiedPrimaries.remove(_lockKey);
      await _deleteIfExists(file);
      await _deleteIfExists(backupFile);
      await _deleteIfExists(_tempFile);
      await _deleteIfExists(_backupTempFile);
    });
  }

  Future<SafeJsonReadResult> _readLocked({
    bool Function(Object? decoded)? isValid,
  }) async {
    final primary = await _tryParseFile(file, isValid: isValid);
    if (primary.parsed != null) {
      if (primary.signature != null) {
        _verifiedPrimaries[_lockKey] = primary.signature!;
      }
      return SafeJsonReadResult(data: primary.parsed);
    }
    _verifiedPrimaries.remove(_lockKey);

    var backupExisted = false;
    if (keepBackup) {
      final backup = await _tryParseFile(backupFile, isValid: isValid);
      backupExisted = backup.existed;
      if (backup.parsed != null && backup.rawText != null) {
        // 用完好的 `.bak` 自动修复破损或缺失的主文件
        try {
          await _writeTextAtomic(file, _tempFile, backup.rawText!);
          final healedStat = await file.stat();
          if (healedStat.type == FileSystemEntityType.file) {
            _verifiedPrimaries[_lockKey] = _FileSignature.fromStat(healedStat);
          }
        } catch (_) {}
        return SafeJsonReadResult(
          data: backup.parsed,
          recoveredFromBackup: true,
        );
      }
    }

    final hadCorruption = primary.existed || backupExisted;
    return SafeJsonReadResult(
      data: null,
      hadUnrecoverableCorruption: hadCorruption,
    );
  }

  Future<void> _writeEncodedLocked(String encoded) async {
    await file.parent.create(recursive: true);
    final temp = _tempFile;
    var rotatedToBackup = false;
    try {
      // 仅执行 1 次写盘 + flush，待新内容完整落盘后再轮转旧主文件为 .bak。
      await temp.writeAsString(encoded, flush: true);

      if (keepBackup) {
        final primaryStat = await file.stat();
        if (primaryStat.type == FileSystemEntityType.file &&
            await _isPrimarySafeToBackup(primaryStat)) {
          try {
            await file.rename(backupFile.path);
            rotatedToBackup = true;
          } catch (_) {
            // 极少数外部文件占用导致备份重命名失败时，跳过本次轮转仍保证主文件原子更新。
          }
        }
      }

      await temp.rename(file.path);
      final newStat = await file.stat();
      if (newStat.type == FileSystemEntityType.file) {
        _verifiedPrimaries[_lockKey] = _FileSignature.fromStat(newStat);
      } else {
        _verifiedPrimaries.remove(_lockKey);
      }
    } catch (_) {
      _verifiedPrimaries.remove(_lockKey);
      // 若旧主文件已挪至 .bak 但新 .tmp 替换主文件失败，尽量从 .bak 还原主文件。
      if (rotatedToBackup && !await file.exists()) {
        try {
          await backupFile.copy(file.path);
        } catch (_) {}
      }
      rethrow;
    } finally {
      await _deleteIfExists(temp);
    }
  }

  Future<bool> _isPrimarySafeToBackup(FileStat primaryStat) async {
    if (primaryStat.size <= 0) return false;
    final verified = _verifiedPrimaries[_lockKey];
    if (verified != null && verified.matches(primaryStat)) {
      return true;
    }
    try {
      final existingText = await file.readAsString();
      if (existingText.trim().isEmpty) return false;
      await _decodeJsonMaybeOffload(existingText);
      return true;
    } catch (_) {
      // 主文件若已破损，保留旧 `.bak` 不被坏数据覆盖。
      return false;
    }
  }

  static Future<Object?> _decodeJsonMaybeOffload(String rawText) {
    if (rawText.length >= isolateJsonDecodeThreshold) {
      return Isolate.run<Object?>(() => jsonDecode(rawText));
    }
    return Future<Object?>.value(jsonDecode(rawText));
  }

  static Future<
    ({bool existed, String? rawText, Object? parsed, _FileSignature? signature})
  >
  _tryParseFile(File target, {bool Function(Object? decoded)? isValid}) async {
    try {
      final stat = await target.stat();
      if (stat.type != FileSystemEntityType.file) {
        return (existed: false, rawText: null, parsed: null, signature: null);
      }
      final rawText = await target.readAsString();
      if (rawText.trim().isEmpty) {
        return (existed: true, rawText: rawText, parsed: null, signature: null);
      }
      final decoded = await _decodeJsonMaybeOffload(rawText);
      if (isValid != null && !isValid(decoded)) {
        return (existed: true, rawText: rawText, parsed: null, signature: null);
      }
      return (
        existed: true,
        rawText: rawText,
        parsed: decoded,
        signature: _FileSignature.fromStat(stat),
      );
    } catch (_) {
      return (existed: true, rawText: null, parsed: null, signature: null);
    }
  }

  static Future<void> _writeTextAtomic(
    File target,
    File temp,
    String text,
  ) async {
    await target.parent.create(recursive: true);
    try {
      await temp.writeAsString(text, flush: true);
      await temp.rename(target.path);
    } finally {
      await _deleteIfExists(temp);
    }
  }

  static Future<void> _deleteIfExists(File target) async {
    try {
      if (await target.exists()) {
        await target.delete();
      }
    } catch (_) {}
  }
}

/// 按学期分桶持久化 JSON 的共享读穿缓存存储（带 epoch 防清空复活与单飞读盘去重）。
///
/// 供 `FileExamCache`、`FileGradesCache` 与 `FileTermScheduleCache` 共用：
/// - 同会话内多次按学期读取最多 1 次读盘 + `jsonDecode`；
/// - 并发 `load()` 共享同一次 `_loadFlight`；
/// - `clear()` 递增 `_cacheEpoch`，阻断在途 `load()`/`updateRawTerm()` 回填已删数据；
/// - 可选按 [scopeField] + [scopeMatcher] 校验学校归属。
class TermJsonFileStore {
  TermJsonFileStore(File file, {this.scopeField, this.scopeMatcher})
    : _store = SafeJsonFile(file);

  final SafeJsonFile _store;
  final String? scopeField;
  final bool Function(String savedScope, String requestedScope)? scopeMatcher;

  int _cacheEpoch = 0;
  int _writeSeq = 0;
  bool _loadedRoot = false;
  Future<void>? _loadFlight;
  String _cachedScope = '';
  Map<String, Map<String, dynamic>> _cachedRawTerms =
      <String, Map<String, dynamic>>{};

  /// 仅供测试观测真实磁盘读取次数。
  int debugDiskReadCount = 0;

  bool _isValidRoot(Object? decoded) {
    if (decoded is! Map<String, dynamic>) return false;
    if (decoded['terms'] is! Map<String, dynamic>) return false;
    final field = scopeField;
    if (field != null && decoded[field] is! String) return false;
    return true;
  }

  bool _scopeMatches(String saved, String requested) {
    if (saved.isEmpty || requested.isEmpty) return false;
    return scopeMatcher?.call(saved, requested) ?? saved == requested;
  }

  Future<void> _ensureRootLoaded() {
    if (_loadedRoot) return Future<void>.value();
    final active = _loadFlight;
    if (active != null) return active;
    final epoch = _cacheEpoch;
    debugDiskReadCount++;
    late final Future<void> flight;
    flight = _loadRoot(epoch).whenComplete(() {
      if (identical(_loadFlight, flight)) {
        _loadFlight = null;
      }
    });
    _loadFlight = flight;
    return flight;
  }

  Future<void> _loadRoot(int epoch) async {
    final writeSeqAtStart = _writeSeq;
    final res = await _store.readJson(isValid: _isValidRoot);
    if (epoch != _cacheEpoch) return;
    final decoded = res.data;
    if (decoded is! Map<String, dynamic>) {
      if (res.hadUnrecoverableCorruption) {
        if (writeSeqAtStart != _writeSeq) return;
        await clear();
      } else if (!_loadedRoot && writeSeqAtStart == _writeSeq) {
        _cachedScope = '';
        _cachedRawTerms = <String, Map<String, dynamic>>{};
        _loadedRoot = true;
      }
      return;
    }
    if (_loadedRoot) return;
    final field = scopeField;
    final savedScope = field == null ? '' : ((decoded[field] as String?) ?? '');
    final rawTerms = decoded['terms'];
    final nextTerms = <String, Map<String, dynamic>>{};
    if (rawTerms is Map<String, dynamic>) {
      rawTerms.forEach((key, value) {
        if (value is Map<String, dynamic>) {
          nextTerms[key] = value;
        }
      });
    }
    _cachedScope = savedScope;
    _cachedRawTerms = nextTerms;
    _loadedRoot = true;
  }

  Future<({String scope, Map<String, dynamic>? raw})> loadRaw(
    String termId, {
    String? scope,
  }) async {
    if (termId.isEmpty) return (scope: '', raw: null);
    try {
      await _ensureRootLoaded();
      if (scope != null && !_scopeMatches(_cachedScope, scope)) {
        return (scope: '', raw: null);
      }
      return (scope: _cachedScope, raw: _cachedRawTerms[termId]);
    } catch (_) {
      return (scope: '', raw: null);
    }
  }

  Future<Map<String, Map<String, dynamic>>> loadAllRaw({String? scope}) async {
    try {
      await _ensureRootLoaded();
      if (scope != null && !_scopeMatches(_cachedScope, scope)) {
        return const <String, Map<String, dynamic>>{};
      }
      return Map<String, Map<String, dynamic>>.of(_cachedRawTerms);
    } catch (_) {
      return const <String, Map<String, dynamic>>{};
    }
  }

  Future<void> updateRawTerm(
    String termId,
    Map<String, dynamic> Function(Map<String, dynamic>? existing) buildNext, {
    String? scope,
  }) async {
    if (termId.isEmpty) return;
    final epoch = _cacheEpoch;
    // 在进入磁盘队列前即推进 _writeSeq，阻止并行的损坏读盘分支事后调用 clear() 误删新写入数据。
    var writeSeq = ++_writeSeq;
    Map<String, Map<String, dynamic>>? writtenTerms;
    final writtenScope = scope ?? '';
    try {
      await _store.updateJson(
        isValid: _isValidRoot,
        transform: (current) {
          final terms = <String, Map<String, dynamic>>{};
          if (current is Map<String, dynamic>) {
            final field = scopeField;
            final savedScope = field == null
                ? ''
                : ((current[field] as String?) ?? '');
            final keepExisting =
                field == null ||
                scope == null ||
                _scopeMatches(savedScope, scope);
            final rawTerms = current['terms'];
            if (keepExisting && rawTerms is Map<String, dynamic>) {
              rawTerms.forEach((key, value) {
                if (value is Map<String, dynamic>) {
                  terms[key] = value;
                }
              });
            }
          }
          terms[termId] = buildNext(terms[termId]);
          writeSeq = ++_writeSeq;
          writtenTerms = terms;
          return <String, Object?>{
            ?scopeField: writtenScope,
            'updatedAt': DateTime.now().toIso8601String(),
            'terms': terms,
          };
        },
      );
      if (writtenTerms != null &&
          epoch == _cacheEpoch &&
          writeSeq == _writeSeq) {
        _cachedScope = writtenScope;
        _cachedRawTerms = writtenTerms!;
        _loadedRoot = true;
      }
    } catch (_) {}
  }

  Future<void> clear() async {
    _cacheEpoch++;
    _loadFlight = null;
    _loadedRoot = true;
    _cachedScope = '';
    _cachedRawTerms = <String, Map<String, dynamic>>{};
    await _store.clear();
  }
}

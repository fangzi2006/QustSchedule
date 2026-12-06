/// 用户课表变更层持久化仓库：按 `(accountKey, termId)` 独立分桶落盘。
library;

import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../safe_json_file.dart';
import '../stable_hash.dart';
import 'schedule_overlay.dart';

abstract class ScheduleOverlayStore {
  Future<ScheduleOverlay> load({
    required String accountKey,
    required String termId,
  });

  Future<void> save(ScheduleOverlay overlay);

  Future<void> delete({required String accountKey, required String termId});
}

/// 基于 [SafeJsonFile] 的文件实现：每个 `(accountKey, termId)` 对应独立 JSON 文件。
class FileScheduleOverlayStore implements ScheduleOverlayStore {
  FileScheduleOverlayStore._(this._directory);

  FileScheduleOverlayStore.inDirectory(Directory directory)
    : _directory = directory;

  final Directory _directory;
  final Map<String, SafeJsonFile> _files = <String, SafeJsonFile>{};

  static Future<FileScheduleOverlayStore> open({Directory? directory}) async {
    final base = directory ?? await getApplicationSupportDirectory();
    final dir = Directory('${base.path}/schedule_overlays');
    return FileScheduleOverlayStore._(dir);
  }

  String _bucketFileName(String accountKey, String termId) {
    final acctHash = fnv1a32Hex(accountKey.trim().toLowerCase());
    final safeTerm = termId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    return 'overlay_${acctHash}_$safeTerm.json';
  }

  SafeJsonFile _fileFor(String accountKey, String termId) {
    final name = _bucketFileName(accountKey, termId);
    return _files.putIfAbsent(
      name,
      () => SafeJsonFile(File('${_directory.path}/$name')),
    );
  }

  @override
  Future<ScheduleOverlay> load({
    required String accountKey,
    required String termId,
  }) async {
    if (termId.isEmpty) {
      return ScheduleOverlay.empty(accountKey: accountKey, termId: termId);
    }
    try {
      final res = await _fileFor(accountKey, termId).readJson(
        isValid: (decoded) => ScheduleOverlay.fromJson(decoded) != null,
      );
      final parsed = ScheduleOverlay.fromJson(res.data);
      if (parsed != null) return parsed;
    } catch (_) {}
    return ScheduleOverlay.empty(accountKey: accountKey, termId: termId);
  }

  @override
  Future<void> save(ScheduleOverlay overlay) async {
    if (overlay.termId.isEmpty) return;
    if (!_directory.existsSync()) {
      await _directory.create(recursive: true);
    }
    await _fileFor(
      overlay.accountKey,
      overlay.termId,
    ).writeJson(() => overlay.toJson());
  }

  @override
  Future<void> delete({
    required String accountKey,
    required String termId,
  }) async {
    if (termId.isEmpty) return;
    await _fileFor(accountKey, termId).clear();
  }
}

/// 内存实现（供单测使用）。
class InMemoryScheduleOverlayStore implements ScheduleOverlayStore {
  final Map<String, ScheduleOverlay> _buckets = <String, ScheduleOverlay>{};

  String _key(String accountKey, String termId) => '$accountKey|$termId';

  @override
  Future<ScheduleOverlay> load({
    required String accountKey,
    required String termId,
  }) async =>
      _buckets[_key(accountKey, termId)] ??
      ScheduleOverlay.empty(accountKey: accountKey, termId: termId);

  @override
  Future<void> save(ScheduleOverlay overlay) async {
    _buckets[_key(overlay.accountKey, overlay.termId)] = overlay;
  }

  @override
  Future<void> delete({
    required String accountKey,
    required String termId,
  }) async {
    _buckets.remove(_key(accountKey, termId));
  }
}

/// 占位实现：目录尚未就绪前安全空转。
class LateScheduleOverlayStore implements ScheduleOverlayStore {
  @override
  Future<ScheduleOverlay> load({
    required String accountKey,
    required String termId,
  }) async => ScheduleOverlay.empty(accountKey: accountKey, termId: termId);

  @override
  Future<void> save(ScheduleOverlay overlay) async {}

  @override
  Future<void> delete({
    required String accountKey,
    required String termId,
  }) async {}
}

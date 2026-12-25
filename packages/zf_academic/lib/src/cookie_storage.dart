/// Cookie 快照的文件持久化（VM / Flutter 移动与桌面可用，Web 不可用）。
///
/// 会话凭据（JSESSIONID 等）属于 bearer token，落盘时：
///  - POSIX 上显式 `chmod 600`；
///  - Windows 上文件位于应用私有目录，由 ACL 兜底（Dart 没有跨平台 chmod API）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'cookies.dart';

/// Cookie JSON 文本达到该长度后切换后台 Isolate 解码，避免大体积快照阻塞 UI 线程。
const int _isolateJsonDecodeThreshold = 16 * 1024;

class _PendingCookieSave {
  _PendingCookieSave(this.snapshot);

  CookieStoreSnapshot snapshot;
  final Completer<void> completer = Completer<void>();
  bool canceled = false;
}

class FileCookieStorage {
  final String path;

  const FileCookieStorage(this.path);

  static final RegExp _multiBackslash = RegExp(r'\\+');
  static final Map<String, Future<void>> _queues = <String, Future<void>>{};
  static final Map<String, _PendingCookieSave> _pendingSaves =
      <String, _PendingCookieSave>{};

  String get _lockKey {
    final abs = File(path).absolute.path;
    if (!Platform.isWindows) return abs;
    var normalized = abs.replaceAll('/', '\\');
    final isUnc = normalized.startsWith(r'\\');
    normalized = normalized.replaceAll(_multiBackslash, '\\');
    if (isUnc) normalized = '\\$normalized';
    return normalized.toLowerCase();
  }

  Future<T> _synchronized<T>(Future<T> Function() action) {
    final key = _lockKey;
    final prev = _queues[key] ?? Future<void>.value();
    final completer = Completer<T>();
    final next = prev.whenComplete(() async {
      try {
        completer.complete(await action());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    _queues[key] = next;
    next.whenComplete(() {
      if (identical(_queues[key], next)) {
        _queues.remove(key);
      }
    });
    return completer.future;
  }

  /// 文件不存在或内容损坏时返回 null。
  Future<CookieStoreSnapshot?> load() {
    // 封口读之前的写合并槽：已入队的 save 仍会按 FIFO 先落盘，后续新的 save
    // 不会借道并入读之前的槽位破坏读写时序。
    _pendingSaves.remove(_lockKey);
    return _synchronized(() async {
      final file = File(path);
      if (!await file.exists()) return null;
      try {
        final text = await file.readAsString();
        final decoded = text.length >= _isolateJsonDecodeThreshold
            ? await Isolate.run<Object?>(() => jsonDecode(text))
            : jsonDecode(text);
        if (decoded is! Map<String, dynamic>) return null;
        return CookieStoreSnapshot.fromJson(decoded);
      } catch (_) {
        return null;
      }
    });
  }

  Future<void> save(CookieStoreSnapshot snapshot) {
    final key = _lockKey;
    final existing = _pendingSaves[key];
    if (existing != null) {
      existing.snapshot = snapshot;
      return existing.completer.future;
    }

    final pending = _PendingCookieSave(snapshot);
    _pendingSaves[key] = pending;
    unawaited(
      _synchronized(() async {
        if (identical(_pendingSaves[key], pending)) {
          _pendingSaves.remove(key);
        }
        if (pending.canceled) {
          if (!pending.completer.isCompleted) {
            pending.completer.complete();
          }
          return;
        }
        try {
          await _writeSnapshotLocked(pending.snapshot);
          if (!pending.completer.isCompleted) {
            pending.completer.complete();
          }
        } catch (e, st) {
          if (!pending.completer.isCompleted) {
            pending.completer.completeError(e, st);
          }
        }
      }),
    );
    return pending.completer.future;
  }

  Future<void> _writeSnapshotLocked(CookieStoreSnapshot snapshot) async {
    final file = File(path);
    await file.parent.create(recursive: true);
    final tmpFile = File('$path.tmp');
    try {
      await tmpFile.writeAsString(
        jsonEncode(snapshot.toJson()),
        flush: true,
      );
      if (!Platform.isWindows && !Platform.isAndroid) {
        try {
          await Process.run('chmod', ['600', tmpFile.path]);
        } catch (_) {}
      }
      await tmpFile.rename(path);
    } finally {
      if (await tmpFile.exists()) {
        try {
          await tmpFile.delete();
        } catch (_) {}
      }
    }
  }

  Future<void> clear() {
    final pending = _pendingSaves.remove(_lockKey);
    if (pending != null) {
      pending.canceled = true;
    }
    return _synchronized(() async {
      final file = File(path);
      if (await file.exists()) await file.delete();
      final tmpFile = File('$path.tmp');
      if (await tmpFile.exists()) {
        try {
          await tmpFile.delete();
        } catch (_) {}
      }
    });
  }
}

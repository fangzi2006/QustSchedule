/// 通用「防抖 + 单飞串行队列 + 取消屏障」异步同步调度器（纯 Dart）。
///
/// 供 `ReminderService` 与 `DesktopWidgetService` 共享，保证两端具备同等并发纪律：
///  1. 高频触发经 [debounce] 合并为一次同步；
///  2. 同步在途时新触发合并为单个排队任务（保留 sticky `force`），避免并发乱序；
///  3. `cancelAll()` 递增 [epoch]、截断取消前排队、等待在途同步收尾后执行原生清理，
///     并把取消期间到达的新同步顺延到清理完成后串行补跑。
library;

import 'dart:async';

class DebouncedSyncQueue<T> {
  DebouncedSyncQueue({
    required this.debounce,
    required this.fallbackResult,
    required this.onSync,
    required this.onCancel,
  });

  final Duration debounce;
  final T fallbackResult;
  final Future<T> Function(bool force, int epoch) onSync;
  final Future<void> Function() onCancel;

  Timer? _timer;
  bool _disposed = false;
  Future<void>? _syncInFlight;
  Future<void>? _cancelInFlight;
  Completer<T>? _queuedSyncCompleter;
  bool _queuedForce = false;
  Completer<T>? _postCancelSyncCompleter;
  bool _postCancelForce = false;
  int _syncEpoch = 0;

  int get epoch => _syncEpoch;
  bool get isDisposed => _disposed;

  /// 防抖排程一次同步（连续触发合并为最后一次）。
  void schedule() {
    if (_disposed) return;
    _timer?.cancel();
    _timer = Timer(debounce, () => unawaited(syncNow()));
  }

  /// 立即同步一次；若已有同步或取消在途，自动排队并在完成后串行跟进。
  Future<T> syncNow({bool force = false}) {
    if (_disposed) return Future<T>.value(fallbackResult);
    _timer?.cancel();
    _timer = null;

    final cancelFlight = _cancelInFlight;
    if (cancelFlight != null) {
      final existing = _postCancelSyncCompleter;
      _postCancelForce = _postCancelForce || force;
      if (existing != null) return existing.future;
      final completer = Completer<T>();
      _postCancelSyncCompleter = completer;
      unawaited(
        cancelFlight
            .then<void>((_) {}, onError: (Object _, StackTrace _) {})
            .whenComplete(() {
              final pending = _postCancelSyncCompleter;
              final pendingForce = _postCancelForce;
              _postCancelSyncCompleter = null;
              _postCancelForce = false;
              if (pending == null || pending.isCompleted) return;
              if (_disposed) {
                pending.complete(fallbackResult);
                return;
              }
              syncNow(force: pendingForce)
                  .then(pending.complete, onError: pending.completeError);
            }),
      );
      return completer.future;
    }

    if (_syncInFlight != null) {
      _queuedForce = _queuedForce || force;
      final existing = _queuedSyncCompleter;
      if (existing != null) return existing.future;
      final completer = Completer<T>();
      _queuedSyncCompleter = completer;
      return completer.future;
    }

    final completer = Completer<T>();
    _syncInFlight = _runSyncLoop(
      initialForce: force,
      initialCompleter: completer,
    );
    return completer.future;
  }

  Future<void> _runSyncLoop({
    required bool initialForce,
    required Completer<T> initialCompleter,
  }) async {
    var force = initialForce;
    var completer = initialCompleter;
    try {
      while (true) {
        if (_disposed) {
          if (!completer.isCompleted) completer.complete(fallbackResult);
          break;
        }
        final epochAtStart = _syncEpoch;
        try {
          final result = await onSync(force, epochAtStart);
          if (!completer.isCompleted) {
            completer.complete(result);
          }
        } catch (error, stackTrace) {
          if (!completer.isCompleted) {
            completer.completeError(error, stackTrace);
          }
        }

        final nextCompleter = _queuedSyncCompleter;
        final nextForce = _queuedForce;
        _queuedSyncCompleter = null;
        _queuedForce = false;

        if (nextCompleter == null) break;
        if (_disposed ||
            _cancelInFlight != null ||
            epochAtStart != _syncEpoch) {
          if (!nextCompleter.isCompleted) {
            nextCompleter.complete(fallbackResult);
          }
          break;
        }
        force = nextForce;
        completer = nextCompleter;
      }
    } finally {
      _syncInFlight = null;
      final leftover = _queuedSyncCompleter;
      _queuedSyncCompleter = null;
      _queuedForce = false;
      if (leftover != null && !leftover.isCompleted) {
        leftover.complete(fallbackResult);
      }
    }
  }

  /// 强制串行取消：先通过 [onResetState] 复位内存态、等待在途同步收尾，再执行 `onCancel`。
  Future<void> cancelAll({void Function()? onResetState}) {
    if (_disposed) return Future<void>.value();
    final existingCancel = _cancelInFlight;
    if (existingCancel != null) {
      _syncEpoch++;
      _timer?.cancel();
      _timer = null;
      onResetState?.call();
      final postCancel = _postCancelSyncCompleter;
      _postCancelSyncCompleter = null;
      _postCancelForce = false;
      if (postCancel != null && !postCancel.isCompleted) {
        postCancel.complete(fallbackResult);
      }
      return existingCancel;
    }

    _syncEpoch++;
    _timer?.cancel();
    _timer = null;
    onResetState?.call();
    final preCancelQueued = _queuedSyncCompleter;
    _queuedSyncCompleter = null;
    _queuedForce = false;
    if (preCancelQueued != null && !preCancelQueued.isCompleted) {
      preCancelQueued.complete(fallbackResult);
    }

    final flight = _runCancelAll();
    _cancelInFlight = flight;
    return flight;
  }

  Future<void> _runCancelAll() async {
    try {
      while (_syncInFlight != null) {
        try {
          await _syncInFlight;
        } catch (_) {}
      }
      if (_disposed) return;
      await onCancel();
    } finally {
      _cancelInFlight = null;
    }
  }

  void dispose() {
    _disposed = true;
    _syncEpoch++;
    _timer?.cancel();
    _timer = null;
    final queued = _queuedSyncCompleter;
    _queuedSyncCompleter = null;
    _queuedForce = false;
    if (queued != null && !queued.isCompleted) {
      queued.complete(fallbackResult);
    }
    final postCancel = _postCancelSyncCompleter;
    _postCancelSyncCompleter = null;
    _postCancelForce = false;
    if (postCancel != null && !postCancel.isCompleted) {
      postCancel.complete(fallbackResult);
    }
  }
}

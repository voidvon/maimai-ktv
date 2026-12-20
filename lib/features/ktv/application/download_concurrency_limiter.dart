import 'dart:async';
import 'dart:collection';

/// FIFO concurrency limiter for cloud song downloads.
class DownloadConcurrencyLimiter {
  DownloadConcurrencyLimiter({int maxConcurrent = 2})
    : maxConcurrent = maxConcurrent < 1
          ? throw ArgumentError.value(
              maxConcurrent,
              'maxConcurrent',
              'must be at least 1',
            )
          : maxConcurrent;

  final int maxConcurrent;
  int _activeCount = 0;
  final Queue<_PendingDownloadSlot> _waitingQueue =
      Queue<_PendingDownloadSlot>();

  int get activeCount => _activeCount;
  int get waitingCount => _waitingQueue.length;
  bool get isWaiting => _activeCount >= maxConcurrent;

  /// Acquires a download slot in FIFO order.
  ///
  /// Returns `true` when a slot is granted and the caller must later invoke
  /// [release]. Returns `false` if cancelled via [cancelWaiting] or
  /// [cancelAllWaiting] before a slot became available.
  Future<bool> acquire(String key) {
    if (_activeCount < maxConcurrent) {
      _activeCount += 1;
      return Future<bool>.value(true);
    }
    final _PendingDownloadSlot slot = _PendingDownloadSlot(key: key);
    _waitingQueue.addLast(slot);
    return slot.completer.future;
  }

  /// Removes a pending download waiting for [key].
  ///
  /// Returns `true` if a waiting entry was found and cancelled.
  bool cancelWaiting(String key) {
    for (final _PendingDownloadSlot slot in _waitingQueue) {
      if (slot.key == key && !slot.completer.isCompleted) {
        _waitingQueue.remove(slot);
        slot.completer.complete(false);
        return true;
      }
    }
    return false;
  }

  /// Releases an active slot and immediately grants it to the next waiter.
  void release() {
    if (_activeCount > 0) {
      _activeCount -= 1;
    }
    while (_activeCount < maxConcurrent && _waitingQueue.isNotEmpty) {
      final _PendingDownloadSlot next = _waitingQueue.removeFirst();
      if (!next.completer.isCompleted) {
        _activeCount += 1;
        next.completer.complete(true);
      }
    }
  }

  /// Cancels all downloads currently waiting for a slot.
  void cancelAllWaiting() {
    while (_waitingQueue.isNotEmpty) {
      final _PendingDownloadSlot slot = _waitingQueue.removeFirst();
      if (!slot.completer.isCompleted) {
        slot.completer.complete(false);
      }
    }
  }
}

class _PendingDownloadSlot {
  _PendingDownloadSlot({required this.key});

  final String key;
  final Completer<bool> completer = Completer<bool>();
}
